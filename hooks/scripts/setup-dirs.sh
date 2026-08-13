#!/usr/bin/env bash
# SessionStart hook: create the plugin's runtime state directories and clean
# up stale approval sentinels.
#
# The `.apply` sentinel is a single-shot approval for one action (Iron Law
# HA-A1). One older than 10 minutes is stale — an approval that was never
# consumed — and must not linger as a latent pass, least of all a removal.

. "$(dirname "${BASH_SOURCE[0]}")/instance-gate.sh"
proj="${CLAUDE_PROJECT_DIR:-$PWD}"
hass_gate "$proj" || exit 0

root="$proj/.claude/hass-analysis"
mkdir -p "$root/data" "$root/insights" "$root/reports" "$root/cache" \
         "$root/proposals" "$root/plans" "$root/backups" "$root/audit" \
         "$root/incidents" "$root/postmortems" 2>/dev/null

sentinel="$root/.apply"
if [ -f "$sentinel" ]; then
  if command -v find >/dev/null 2>&1; then
    stale=$(find "$sentinel" -mmin +10 2>/dev/null)
    if [ -n "$stale" ]; then
      tier=$(head -1 "$sentinel" 2>/dev/null | cut -c1-40)
      rm -f "$sentinel"
      echo "hass-analysis: removed stale approval sentinel (>10 min, never consumed): ${tier:-empty}"
    fi
  fi
fi

exit 0
