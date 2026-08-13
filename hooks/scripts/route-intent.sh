#!/usr/bin/env bash
# UserPromptSubmit hook: suggest the right /hass: command for recognizable
# intents. Suggestion only — NEVER exits 2 (that would erase the prompt).
# English triggers, English output. Per-session, per-category dedup.
#
# The plugin is English-only, source and output alike. A user who prompts in
# another language gets no routing hint here — that is a known, accepted
# limit, not an oversight; the response-language setting (/hass:init) governs
# what the plugin WRITES, not what these patterns match.

proj="${CLAUDE_PROJECT_DIR:-$PWD}"
. "$(dirname "${BASH_SOURCE[0]}")/instance-gate.sh"
hass_gate "$proj" || exit 0

INPUT=$(cat)
PROMPT=$(echo "$INPUT" | jq -r '.prompt // empty' 2>/dev/null | head -c 4000)
[[ -n "$PROMPT" ]] || exit 0
[[ "$PROMPT" == /* ]] && exit 0   # explicit commands are never second-guessed

SESSION=$(echo "$INPUT" | jq -r '.session_id // "default"' 2>/dev/null)
DEDUP="/tmp/.claude-hass-routing/${SESSION}"
mkdir -p "$DEDUP" 2>/dev/null || exit 0

suggest() {
  local category="$1" text="$2"
  [[ -f "$DEDUP/$category" ]] && exit 0
  touch "$DEDUP/$category"
  jq -nc --arg ctx "$text" \
    '{hookSpecificOutput: {hookEventName: "UserPromptSubmit", additionalContext: $ctx}}'
  exit 0
}

P=$(echo "$PROMPT" | tr '[:upper:]' '[:lower:]')

if echo "$P" | grep -qE 'why (did|is|was)|what happened (to|with)|how come'; then
  suggest investigate "The user seems to be asking about the root cause of a concrete occurrence in their Home Assistant instance. Consider /hass:investigate — it correlates logbook, automation traces, and history windows into a causal chain."
fi

if echo "$P" | grep -qE 'correlat|related to|linked to|depends on|connected to|goes with'; then
  suggest correlate "The user seems to be asking about relationships between sensors/entities. Consider /hass:correlate — computed correlations with FDR correction and adversarial verification, not eyeballed ones."
fi

if echo "$P" | grep -qE 'what happens (when|before|after)|every time|each time|right (before|after)|just (before|after)'; then
  suggest when "The user seems to be asking an event-anchored question. Consider /hass:when \"<event>\" — before/after windows with lead/lag direction (the causality-candidate tool)."
fi

if echo "$P" | grep -qE 'remove|delete|get rid of|clean ?up|fix|repair|dead device|orphan|log spam|dismiss'; then
  suggest fix "The user wants a finding acted on, not just diagnosed. Consider /hass:fix — it resolves targets, classifies each item (write / destructive / surgical / ui-only / upstream), shows blast radius and undo, and performs the fix itself under a per-action approval."
fi

if echo "$P" | grep -qE 'unavailable|not respond|unresponsive|battery|stopped working|broken sensor|went offline'; then
  suggest health "The user seems to be describing instance health symptoms. Consider /hass:health — unavailable roster, battery sweep, noisy/stuck sensor detection — and /hass:fix to act on what it finds."
fi

exit 0
