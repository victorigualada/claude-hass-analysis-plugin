#!/usr/bin/env bash
# SessionStart hook: create the plugin's runtime state directories and clean
# up stale approval sentinels.
#
# The `.apply` sentinel is single-shot write approval (Iron Law HA-A1). One
# older than 10 minutes is stale — an approval that was never consumed — and
# must not linger as a latent write pass.

. "$(dirname "${BASH_SOURCE[0]}")/instance-gate.sh"
proj="${CLAUDE_PROJECT_DIR:-$PWD}"
hass_gate "$proj" || exit 0

root="$proj/.claude/hass-analysis"
mkdir -p "$root/data" "$root/insights" "$root/reports" "$root/cache" "$root/proposals" 2>/dev/null

sentinel="$root/.apply"
if [ -f "$sentinel" ]; then
  if command -v find >/dev/null 2>&1; then
    stale=$(find "$sentinel" -mmin +10 2>/dev/null)
    if [ -n "$stale" ]; then
      rm -f "$sentinel"
      echo "hass-analysis: removed stale .apply approval sentinel (>10 min old, never consumed)"
    fi
  fi
fi

exit 0
