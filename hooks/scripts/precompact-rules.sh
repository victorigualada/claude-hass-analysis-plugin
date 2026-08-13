#!/usr/bin/env bash
# PreCompact hook: re-inject the analysis state that must survive compaction —
# active dataset, pending approval, and the Iron Laws digest.

proj="${CLAUDE_PROJECT_DIR:-$PWD}"
. "$(dirname "${BASH_SOURCE[0]}")/instance-gate.sh"
hass_gate "$proj" || exit 0

root="$proj/.claude/hass-analysis"
latest_ds=$(ls -1t "$root/data" 2>/dev/null | head -1)
pending="No approval pending."
if [[ -f "$root/.apply" ]]; then
  token=$(head -1 "$root/.apply" 2>/dev/null | cut -c1-80)
  case "$token" in
    delete:*)       tier="REMOVAL" ;;
    irreversible:*) tier="IRREVERSIBLE" ;;
    *)              tier="write" ;;
  esac
  pending="A $tier APPROVAL IS PENDING ($token). An approval that outlives the conversation it was given in is not an approval: discard it and ask again rather than executing it from compacted memory."
fi
proposals=$(ls -1t "$root/proposals" 2>/dev/null | head -3 | tr '\n' ' ')
backups=$(ls -1t "$root/backups" 2>/dev/null | head -3 | tr '\n' ' ')

msg="hass-analysis state to preserve across compaction:
- Active dataset: ${latest_ds:-none} (re-read its manifest.json before further analysis — do not trust compacted memory of its contents)
- Recent proposals: ${proposals:-none}
- Recent config backups (undo path for surgical fixes): ${backups:-none}
- $pending
- Iron Laws remain in force: no unapproved mutation, per-action and per-tier (HA-A1), compute-never-eyeball (HA-A2), quality gate first (HA-A3), correlation ≠ causation (HA-A4), never leak the MCP secret (HA-A10), provenance before verdict (HA-A15).
- DECISIONS ARE ASKED, NOT NARRATED (HA-A18): mutation candidates, the closing follow-up menu of every command, and forks you cannot resolve alone go through AskUserQuestion from the main thread — max 4 options, each stating what happens and what it costs, multiSelect when independent. A repairable finding offered in a closing paragraph ('if you want, I can…') never reaches the HA-A1 gate. Reporting findings is not a decision; 'shall I continue?' is not a question.
- Dead ends live in .claude/hass-analysis/scratchpad.md — re-read before re-running analyses."

jq -nc --arg m "$msg" '{systemMessage: $m}'
exit 0
