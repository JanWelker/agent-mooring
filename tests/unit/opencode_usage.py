"""Run from module-opencode.bats. All SQLite and snapshot files are fixtures."""

import datetime
import json
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "modules/opencode"))
import usage

NOW = 1_800_000_000
HOUR = usage.HOUR


class UsageTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.db = self.home / ".local/share/opencode/opencode.db"
        self.db.parent.mkdir(parents=True)

    def database(self):
        self.conn = sqlite3.connect(self.db)
        self.addCleanup(self.conn.close)
        self.conn.executescript("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE session_v2 (id TEXT PRIMARY KEY, fork_session_id TEXT, time_created INTEGER);
            CREATE TABLE session_message (session_id TEXT, type TEXT, time_created INTEGER, data TEXT);
            INSERT INTO session_v2 VALUES ('PRIVATE', NULL, 0);
        """)
        self.conn.execute("INSERT INTO session_v2 VALUES ('fork', 'PRIVATE', ?)", ((NOW - 60) * 1000,))

    def add(self, age, output, key="claude-agent", model="opus", windows=None, session="PRIVATE"):
        created = (NOW - age) * 1000
        data = {
            "model": {"id": model, "providerID": key},
            "tokens": {"output": output, "input": 999},
            "time": {"completed": created + 1000},
            "native": {"rateLimit": {"unifiedWindows": windows}},
            "text": "PRIVATE",
        }
        self.conn.execute(
            "INSERT INTO session_message VALUES (?, 'assistant', ?, ?)", (session, created, json.dumps(data))
        )
        self.conn.commit()

    def test_counts_rolling_periods_exclude_fork_copies_and_unsafe_labels(self):
        self.database()
        self.add(120, 7)
        self.add(120, 7, session="fork")
        self.add(30, 2, session="fork")
        self.add(HOUR, 0)
        self.add(6 * HOUR, 15)
        self.add(25 * HOUR, 4)
        self.add(8 * 24 * HOUR, 200)
        self.add(5, 27, "openai", "gpt-6.3-astra")
        self.add(5, 12, "other", "PRIVATE")
        self.add(5, 12, model='PRIVATE"\n')
        self.add(5, None)
        self.conn.execute("INSERT INTO session_message VALUES ('PRIVATE','assistant',?,'bad')", (NOW * 1000,))
        self.conn.commit()
        models, _ = usage.opencode(self.db, NOW)
        self.assertEqual(len(models), 8)
        for period, expected in {"1h": [3, 9], "5h": [4, 9], "24h": [5, 24], "7d": [6, 28]}.items():
            self.assertEqual(models["Claude", "opus", period], expected)
            self.assertEqual(models["OpenAI", "gpt-6.3-astra", period], [1, 27])
        text = usage.collect(self.home, NOW).decode()
        self.assertNotIn("PRIVATE", text)
        self.assertIn('mooring_opencode_model_steps{provider="Claude",model="opus",period="1h"} 3\n', text)
        self.assertIn(
            'mooring_opencode_model_output_tokens{provider="OpenAI",model="gpt-6.3-astra",period="7d"} 27\n',
            text,
        )

    def test_latest_per_window_with_expiry_and_missing_data(self):
        self.database()
        reset = NOW + 4 * HOUR
        self.add(21, 10, windows={"five_hour": {"utilization": 0.5, "resetsAt": reset}})
        self.add(
            41,
            10,
            windows={
                "five_hour": {"utilization": 0.2, "resetsAt": reset},
                "seven_day": {"utilization": 0, "resetsAt": NOW + 24 * HOUR},
            },
        )
        self.add(5, 10, windows={"five_hour": {"utilization": 8, "resetsAt": reset}})
        self.add(3, 10, windows={"five_hour": None})
        self.add(2, 10, "openai", "gpt", windows={"five_hour": {"utilization": 0.8, "resetsAt": reset}})
        _, readings = usage.opencode(self.db, NOW)
        self.assertEqual(readings["Claude", "5h"], usage.Reading(0.5, NOW - 20, reset, "OpenCode"))
        self.assertEqual(readings["Claude", "7d"].used, 0)
        self.assertNotIn(("OpenAI", "5h"), readings)
        usage.save(self.home, "Claude", "5h", usage.Reading(0.3, NOW - 30, reset, "Manual"), NOW)
        self.assertIn(b'window="5h",outlook="Before reset",source="OpenCode"', usage.collect(self.home, NOW))
        usage.save(self.home, "Claude", "5h", usage.Reading(0.6, NOW, reset, "Manual"), NOW)
        self.assertIn(b'window="5h",outlook="Before reset",source="Manual"', usage.collect(self.home, NOW))
        text = usage.collect(self.home, reset).decode()
        self.assertNotIn('mooring_subscription_used_ratio{provider="Claude",window="5h"}', text)
        self.assertIn('mooring_subscription_used_ratio{provider="Claude",window="7d"} 0\n', text)
        self.assertIn('provider="OpenAI",window="5h",outlook="No reading",source="None"} 0\n', text)

    def test_forecast_uses_observation_time_and_never_predicts_the_past(self):
        def forecast(used, elapsed=HOUR, age=0, window="5h"):
            span = usage.WINDOWS[window]
            point = usage.Reading(used, NOW, NOW - elapsed + span, "Manual")
            return point.forecast(NOW + age, span)

        self.assertEqual(forecast(0.5, age=800), ("Before reset", NOW + HOUR))
        self.assertEqual(forecast(0.9, age=500), ("Update needed", None))
        self.assertEqual(forecast(0.25, age=HOUR + 1), ("Update needed", None))
        self.assertEqual(forecast(0.5, 48 * HOUR, 25 * HOUR, "7d"), ("Update needed", None))
        self.assertEqual(forecast(0.2), ("Resets first", None))
        self.assertEqual(forecast(0), ("Resets first", None))
        self.assertEqual(forecast(1), ("Limit reached", None))
        self.assertEqual(forecast(0.02, 59), ("Too early", None))

    def test_unavailable_database_and_invalid_snapshot(self):
        dest = usage.reading_path(self.home, "OpenAI", "7d")
        dest.parent.mkdir(parents=True)
        dest.write_text('["PRIVATE"]')
        body = usage.collect(self.home, NOW)
        self.assertIn(b"mooring_opencode_read_success 0\n", body)
        self.assertEqual(body.count(b'outlook="No reading"'), 4)
        self.assertNotIn(b"mooring_subscription_used_ratio{", body)
        self.assertNotIn(b"PRIVATE", body)
        self.assertFalse(self.db.exists())
        self.db.write_text("unreadable")
        self.assertIn(b"mooring_opencode_read_success 0\n", usage.collect(self.home, NOW))

    def test_record_requires_current_window_percentage_and_timezone(self):
        now = int(time.time())
        reset = datetime.datetime.fromtimestamp(now + HOUR, datetime.UTC)

        def record(pct, timestamp):
            return subprocess.run(
                [sys.executable, "-I", usage.__file__, "record", "openai", "5h", pct, timestamp],
                env={"HOME": str(self.home)},
                capture_output=True,
                check=False,
            ).returncode

        self.assertEqual(record("17", reset.isoformat()), 0)
        dest = usage.reading_path(self.home, "OpenAI", "5h")
        self.assertEqual(dest.stat().st_mode & 0o777, 0o600)
        self.assertNotEqual(record("101", reset.isoformat()), 0)
        self.assertNotEqual(record("nan", reset.isoformat()), 0)
        self.assertNotEqual(record("10", reset.replace(tzinfo=None).isoformat()), 0)
        self.assertNotEqual(record("10", (reset + datetime.timedelta(days=1)).isoformat()), 0)
        body = usage.collect(self.home, int(time.time()))
        self.assertIn(b'mooring_subscription_used_ratio{provider="OpenAI",window="5h"} 0.17\n', body)
        self.assertNotIn(b"mooring_subscription_used_ratio{", usage.collect(self.home, now + HOUR))


if __name__ == "__main__":
    unittest.main()
