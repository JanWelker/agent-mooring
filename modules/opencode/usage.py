"""Prometheus readings from OpenCode v2. No provider requests or credentials."""

import argparse
import contextlib
import datetime
import json
import math
import os
import re
import sqlite3
import tempfile
import time
from collections import defaultdict
from dataclasses import dataclass
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

HOUR = 3600
WINDOWS = {"5h": 5 * HOUR, "7d": 168 * HOUR}
PERIODS = {"1h": HOUR, "5h": WINDOWS["5h"], "24h": 24 * HOUR, "7d": WINDOWS["7d"]}
PROVIDERS = {"claude-agent": "Claude", "openai": "OpenAI"}


@dataclass(frozen=True)
class Reading:
    used: float  # fraction of allowance
    observed: int
    reset: int
    source: str

    def valid(self, now, span):
        return (
            type(self.used) in (float, int)
            and 0 <= self.used <= 1
            and type(self.observed) is int
            and type(self.reset) is int
            and self.reset - span <= self.observed <= now < self.reset
        )

    def forecast(self, now, span):
        # Freeze the rate at observation time. Scraping the same reading
        # repeatedly is not evidence of a slowdown.
        elapsed = self.observed - (self.reset - span)
        if self.used >= 1:
            return "Limit reached", None
        if now - self.observed > min(span // 5, 24 * HOUR):
            return "Update needed", None
        if elapsed < 300:
            return "Too early", None
        if self.used <= elapsed / span:
            return "Resets first", None
        hit = self.reset - span + math.ceil(elapsed / self.used)
        if hit <= now:
            return "Update needed", None
        return "Before reset", hit


# Like OpenCode's session/stats, exclude messages copied from the parent
# when forking. Only select aggregate inputs, never text, tool calls or IDs.
MESSAGES = """
    SELECT m.time_created, json_extract(m.data,'$.model.providerID'),
           json_extract(m.data,'$.model.id'), json_extract(m.data,'$.tokens.output'),
           json_extract(m.data,'$.native.rateLimit.unifiedWindows'),
           json_extract(m.data,'$.time.completed')
    FROM session_message AS m JOIN session_v2 AS s ON s.id = m.session_id
    WHERE m.type = 'assistant' AND m.time_created BETWEEN ? AND ?
      AND (s.fork_session_id IS NULL OR m.time_created >= s.time_created)
      AND json_valid(m.data)
"""


def opencode(db, now):
    models = defaultdict(lambda: [0, 0])
    readings = {}
    # mode=ro sees active WAL commits, and never creates a missing database.
    with contextlib.closing(sqlite3.connect(db.as_uri() + "?mode=ro", uri=True, timeout=1)) as conn:
        conn.execute("PRAGMA trusted_schema=OFF")
        start = (now - max(PERIODS.values())) * 1000
        for created, key, model, output, limits, completed in conn.execute(MESSAGES, (start, now * 1000)):
            if key not in PROVIDERS:
                continue
            provider = PROVIDERS[key]
            if provider == "Claude" and limits:
                observed = (completed if type(completed) is int else created) // 1000
                try:
                    windows = json.loads(limits)
                except (TypeError, ValueError):
                    windows = {}
                for name, window in (("five_hour", "5h"), ("seven_day", "7d")):
                    try:
                        data = windows[name]
                        reading = Reading(data["utilization"], observed, data["resetsAt"], "OpenCode")
                    except (TypeError, KeyError):
                        continue
                    pair = provider, window
                    if reading.valid(now, WINDOWS[window]) and (
                        pair not in readings or observed > readings[pair].observed
                    ):
                        readings[pair] = reading
            if not isinstance(model, str) or not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9._-]{0,79}", model):
                continue
            # OpenCode counts a step even before there is a token report.
            tokens = output if type(output) is int and output >= 0 else 0
            for period, seconds in PERIODS.items():
                if created > (now - seconds) * 1000:
                    values = models[provider, model, period]
                    values[0] += 1
                    values[1] += tokens
    return models, readings


def reading_path(home, provider, window):
    return home / ".mooring" / "usage" / f"{provider.lower()}-{window}.json"


def save(home, provider, window, reading, now):
    if not reading.valid(now, WINDOWS[window]):
        raise ValueError("Use 0–100% and a future reset within the selected window.")
    dest = reading_path(home, provider, window)
    dest.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=dest.parent, mode="w", delete=False) as f:
        json.dump([reading.used, reading.observed, reading.reset], f)
    os.replace(f.name, dest)


def collect(home, now):
    lines = []

    def gauge(name, help_text):
        lines.extend([f"# HELP mooring_{name} {help_text}", f"# TYPE mooring_{name} gauge"])

    try:
        models, readings = opencode(home / ".local/share/opencode/opencode.db", now)
        success = 1
    except sqlite3.Error:
        models, readings, success = {}, {}, 0
    gauge("opencode_read_success", "Whether the local OpenCode usage query succeeded.")
    lines.append(f"mooring_opencode_read_success {success}")
    for index, metric in enumerate(("steps", "output_tokens")):
        name = "opencode_model_" + metric
        gauge(name, "Assistant " + metric.replace("_", " ") + " during the trailing period.")
        for (provider, model, period), values in sorted(models.items()):
            labels = f'provider="{provider}",model="{model}",period="{period}"'
            lines.append(f"mooring_{name}{{{labels}}} {values[index]}")

    metrics = {
        "observed_timestamp_seconds": "Last report, or 0 if no reading in the current window.",
        "used_ratio": "Fraction of the subscription limit used at the report.",
        "elapsed_ratio": "Fraction of the window elapsed at the report.",
        "reset_timestamp_seconds": "Provider reset time.",
        "forecast_timestamp_seconds": "Projected exhaustion, only when expected before reset.",
    }
    samples = defaultdict(list)
    for provider in PROVIDERS.values():
        for window, span in WINDOWS.items():
            latest = readings.get((provider, window))
            try:
                with reading_path(home, provider, window).open() as f:
                    manual = Reading(*json.loads(f.read(256)), source="Manual")
                if manual.valid(now, span) and (not latest or manual.observed > latest.observed):
                    latest = manual
            except (OSError, TypeError, ValueError):
                pass
            labels = f'provider="{provider}",window="{window}"'
            outlook, hit = latest.forecast(now, span) if latest else ("No reading", None)
            origin = latest.source if latest else "None"
            info = f'{labels},outlook="{outlook}",source="{origin}"'
            samples["observed_timestamp_seconds"].append((info, latest.observed if latest else 0))
            if latest:
                samples["used_ratio"].append((labels, latest.used))
                samples["elapsed_ratio"].append((labels, 1 - (latest.reset - latest.observed) / span))
                samples["reset_timestamp_seconds"].append((labels, latest.reset))
                if hit:
                    samples["forecast_timestamp_seconds"].append((labels, hit))
    for metric, description in metrics.items():
        name = "subscription_" + metric
        gauge(name, description)
        for labels, value in samples[metric]:
            lines.append(f"mooring_{name}{{{labels}}} {value}")
    return ("\n".join(lines) + "\n").encode()


class Metrics(BaseHTTPRequestHandler):
    # One bounded listener, a fixed path, no request data in the logs.
    timeout = 5

    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path != "/metrics":
            self.send_error(404)
            return
        if time.monotonic() >= self.server.refresh:
            self.server.body = collect(Path.home(), int(time.time()))
            self.server.refresh = time.monotonic() + 30
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; version=0.0.4; charset=utf-8")
        self.send_header("Content-Length", str(len(self.server.body)))
        self.end_headers()
        self.wfile.write(self.server.body)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    serve = commands.add_parser("serve")
    serve.add_argument("--bind", default="0.0.0.0", choices=["127.0.0.1", "0.0.0.0"])
    commands.add_parser("show", help="print one Prometheus snapshot")
    record = commands.add_parser("record", help="save a provider reading in the home volume")
    record.add_argument("provider", choices=["claude", "openai"])
    record.add_argument("window", choices=WINDOWS)
    record.add_argument("percent", type=float)
    record.add_argument("reset", help="ISO 8601 date and time with UTC offset")
    args = parser.parse_args()
    now = int(time.time())
    if args.command == "serve":
        with HTTPServer((args.bind, 9464), Metrics) as server:
            server.refresh = 0
            server.serve_forever()
    elif args.command == "show":
        print(collect(Path.home(), now).decode(), end="")
    else:
        try:
            reset = datetime.datetime.fromisoformat(args.reset)
            if reset.tzinfo is None:
                raise ValueError("Include a time zone, e.g. +01:00 or Z.")
            reading = Reading(args.percent / 100, now, int(reset.timestamp()), "Manual")
            save(Path.home(), args.provider, args.window, reading, now)
        except ValueError as exc:
            parser.error(str(exc))


if __name__ == "__main__":
    main()
