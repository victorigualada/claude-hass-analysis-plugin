#!/usr/bin/env bash
# StopFailure hook: log the failure into the scratchpad Handoff section so the
# next session starts with the blocker instead of rediscovering it.

proj="${CLAUDE_PROJECT_DIR:-$PWD}"
. "$(dirname "${BASH_SOURCE[0]}")/instance-gate.sh"
hass_gate "$proj" || exit 0

PAD="$proj/.claude/hass-analysis/scratchpad.md"
[[ -f "$PAD" ]] || exit 0

INPUT=$(cat)
ERR=$(echo "$INPUT" | jq -r '.error // .message // "unknown failure"' 2>/dev/null | head -c 300)
printf '\n- [%s] session ended on failure: %s\n' "$(date '+%Y-%m-%d %H:%M')" "$ERR" >> "$PAD"
exit 0
