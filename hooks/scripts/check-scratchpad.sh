#!/usr/bin/env bash
# SessionStart(startup|resume) hook: scaffold/point at the analysis scratchpad.
# Dead ends recorded there prevent re-fetching and re-testing what already
# failed in a previous session.

proj="${CLAUDE_PROJECT_DIR:-$PWD}"
. "$(dirname "${BASH_SOURCE[0]}")/instance-gate.sh"
hass_gate "$proj" || exit 0

PAD="$proj/.claude/hass-analysis/scratchpad.md"
if [[ ! -f "$PAD" ]]; then
  mkdir -p "$(dirname "$PAD")" 2>/dev/null || exit 0
  cat > "$PAD" <<'EOF'
# hass-analysis scratchpad

## Dead ends
<!-- Analyses that came back empty/rejected and WHY — read before re-running -->

## Open hypotheses
<!-- Candidate relationships awaiting more data or a wider window -->

## Instance quirks
<!-- Broken sensors, flaky integrations, retention oddities observed -->

## Handoff
<!-- State for the next session: active dataset ids, pending approvals -->
EOF
  exit 0
fi

DEAD=$(sed -n '/## Dead ends/,/## /p' "$PAD" | grep -cE '^[-*]' 2>/dev/null || echo 0)
if [[ "$DEAD" -gt 0 ]]; then
  echo "hass-analysis scratchpad: $DEAD dead-end entr$( [[ "$DEAD" -eq 1 ]] && echo y || echo ies) recorded — read .claude/hass-analysis/scratchpad.md BEFORE re-running analyses"
fi
exit 0
