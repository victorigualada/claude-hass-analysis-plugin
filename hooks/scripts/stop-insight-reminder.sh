#!/usr/bin/env bash
# Stop hook: if this session produced analysis results but captured no
# insights, remind about /hass:compound (findings not captured are findings
# re-computed next month).

proj="${CLAUDE_PROJECT_DIR:-$PWD}"
. "$(dirname "${BASH_SOURCE[0]}")/instance-gate.sh"
hass_gate "$proj" || exit 0

root="$proj/.claude/hass-analysis"

# An approval must never outlive the conversation that produced it.
if [ -f "$root/.apply" ]; then
  token=$(head -1 "$root/.apply" 2>/dev/null | cut -c1-60)
  rm -f "$root/.apply"
  echo "hass-analysis: discarded an unconsumed approval at session end ($token). Approvals are per-action and per-conversation — ask again next time."
fi

recent_reports=$(find "$root/reports" -name '*.json' -mmin -240 2>/dev/null | head -1)
[[ -n "$recent_reports" ]] || exit 0
recent_insights=$(find "$root/insights" -name '*.md' -mmin -240 2>/dev/null | head -1)
[[ -n "$recent_insights" ]] && exit 0

echo "This session produced analysis results but no captured insights. Confirmed findings worth keeping? /hass:compound stores them searchably (and /hass:recall finds them before the next re-analysis)."
exit 0
