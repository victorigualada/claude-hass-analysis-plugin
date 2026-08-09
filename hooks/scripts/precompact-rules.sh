#!/usr/bin/env bash
# PreCompact hook: re-inject the analysis state that must survive compaction —
# active dataset, pending approval, and the Iron Laws digest.

proj="${CLAUDE_PROJECT_DIR:-$PWD}"
. "$(dirname "${BASH_SOURCE[0]}")/instance-gate.sh"
hass_gate "$proj" || exit 0

root="$proj/.claude/hass-analysis"
latest_ds=$(ls -1t "$root/data" 2>/dev/null | head -1)
pending=""
[[ -f "$root/.apply" ]] && pending="A WRITE APPROVAL SENTINEL IS PENDING (proposal: $(head -c 100 "$root/.apply" | tr -d '[:space:]')) — complete or discard the /hass:automate flow before anything else."
proposals=$(ls -1t "$root/proposals" 2>/dev/null | head -3 | tr '\n' ' ')

msg="hass-analysis state to preserve across compaction:
- Active dataset: ${latest_ds:-none} (re-read its manifest.json before further analysis — do not trust compacted memory of its contents)
- Recent proposals: ${proposals:-none}
- ${pending:-No write approval pending.}
- Iron Laws remain in force: read-only default (HA-A1), compute-never-eyeball (HA-A2), quality gate first (HA-A3), correlation ≠ causation (HA-A4), never leak the MCP secret (HA-A10).
- Dead ends live in .claude/hass-analysis/scratchpad.md — re-read before re-running analyses."

jq -nc --arg m "$msg" '{systemMessage: $m}'
exit 0
