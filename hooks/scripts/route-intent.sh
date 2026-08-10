#!/usr/bin/env bash
# UserPromptSubmit hook: suggest the right /hass: command for recognizable
# intents. Suggestion only — NEVER exits 2 (that would erase the prompt).
# Bilingual triggers (EN/ES), English output. Per-session, per-category dedup.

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

if echo "$P" | grep -qE 'why (did|is|was)|por qué|porqué|qué pasó|que paso|what happened (to|with)'; then
  suggest investigate "The user seems to be asking about the root cause of a concrete occurrence in their Home Assistant instance. Consider /hass:investigate — it correlates logbook, automation traces, and history windows into a causal chain."
fi

if echo "$P" | grep -qE 'correlat|relacionad|related to|linked to|depends on|depende de|conectado con'; then
  suggest correlate "The user seems to be asking about relationships between sensors/entities. Consider /hass:correlate — computed correlations with FDR correction and adversarial verification, not eyeballed ones."
fi

if echo "$P" | grep -qE 'what happens (when|before|after)|qué (pasa|ocurre) (cuando|antes|después)|antes de que|después de que|cada vez que'; then
  suggest when "The user seems to be asking an event-anchored question. Consider /hass:when \"<event>\" — before/after windows with lead/lag direction (the causality-candidate tool)."
fi

if echo "$P" | grep -qE 'remove|delete|get rid of|clean ?up|borrar|elimina|quitar|limpiar|fix|repair|arregla|repara|soluciona|dead device|orphan|huérfan|log spam|dismiss'; then
  suggest fix "The user wants a finding acted on, not just diagnosed. Consider /hass:fix — it resolves targets, classifies each item (write / destructive / surgical / ui-only / upstream), shows blast radius and undo, and performs the fix itself under a per-action approval."
fi

if echo "$P" | grep -qE 'unavailable|not respond|no responde|battery|batería|bateria|stopped working|dejó de funcionar|dejo de funcionar|broken sensor'; then
  suggest health "The user seems to be describing instance health symptoms. Consider /hass:health — unavailable roster, battery sweep, noisy/stuck sensor detection — and /hass:fix to act on what it finds."
fi

exit 0
