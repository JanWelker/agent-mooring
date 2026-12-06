#!/usr/bin/env bash
# Claude Code status line:
#   Model: Opus 5.5 | Context: 36% | Session: 17% (resets 19:50) | Week: 9% (resets Thu 18:00) | Cost: $3.22
# Reads the status JSON from stdin. A part whose data is absent is left out:
# the rate limits exist only for subscription logins, after the first reply.
exec jq -r '
  def pct: round | tostring + "%";
  [
    "Model: \(.model.display_name // "?")",
    (.context_window.used_percentage // empty | "Context: \(pct)"),
    (.rate_limits.five_hour // empty
      | "Session: \(.used_percentage | pct) (resets \(.resets_at | strflocaltime("%H:%M")))"),
    (.rate_limits.seven_day // empty
      | "Week: \(.used_percentage | pct) (resets \(.resets_at | strflocaltime("%a %H:%M")))"),
    "Cost: $\((.cost.total_cost_usd // 0) * 100 | round | . / 100 | tostring
      | if test("\\.") then (. + "0")[0:(index(".") + 3)] else . + ".00" end)"
  ] | join(" | ")
'
