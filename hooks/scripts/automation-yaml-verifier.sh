#!/usr/bin/env bash
# PostToolUse hook: mechanical subset of the automation laws (AUT body,
# docs/automation-laws.md) on proposal YAML written under
# .claude/hass-analysis/proposals/.
#
# Blame-aware: scans ONLY the written content (tool_input.new_string /
# content), never the whole file. Non-blocking: findings surface via stderr +
# exit 2 (additionalContext for Claude), they never deny the write.

INPUT=$(cat)
TOOL=$(echo "$INPUT" | jq -r '.tool_name // empty' 2>/dev/null)
[[ "$TOOL" == "Write" || "$TOOL" == "Edit" ]] || exit 0

FILE=$(echo "$INPUT" | jq -r '.tool_input.file_path // empty' 2>/dev/null)
case "$FILE" in
  */.claude/hass-analysis/proposals/*.yaml|*/.claude/hass-analysis/proposals/*.yml) ;;
  *) exit 0 ;;
esac

proj="${CLAUDE_PROJECT_DIR:-$PWD}"
. "$(dirname "${BASH_SOURCE[0]}")/instance-gate.sh"
hass_gate "$proj" || exit 0

CONTENT=$(echo "$INPUT" | jq -r '.tool_input.new_string // .tool_input.content // empty' 2>/dev/null)
[[ -n "$CONTENT" ]] || exit 0

TMP=$(mktemp)
trap 'rm -f "$TMP"' EXIT
printf '%s\n' "$CONTENT" > "$TMP"

findings=()
add() { findings+=("$1"); }

grepq() { grep -nE "$1" "$TMP" | head -3; }

# AUT-1: device_id anywhere (allowlist: device_ieee lines are fine).
hits=$(grep -nE '(^|[^_a-z])device_id:|platform:[[:space:]]*device|trigger:[[:space:]]*device([[:space:]]|$)' "$TMP" | grep -v device_ieee | head -3)
[[ -n "$hits" ]] && add "AUT-1 device_id/device trigger — use entity_id (device ids change on re-pairing):
$hits"

# AUT-2: state trigger without to/from/not_to/not_from/attribute.
if grep -qE 'trigger:[[:space:]]*state([[:space:]]|$)' "$TMP"; then
  if ! grep -qE '^[[:space:]]*(to|from|not_to|not_from|attribute):' "$TMP"; then
    add "AUT-2 state trigger without to:/from:/not_to:/not_from:/attribute: — it will also fire on attribute-only changes"
  fi
fi

# AUT-3: numeric_state/state trigger without an unavailable guard.
if grep -qE 'trigger:[[:space:]]*(numeric_state|state)([[:space:]]|$)' "$TMP"; then
  if ! grep -qE 'not_from:|from_state\.state[[:space:]]+not[[:space:]]+in|unavailable' "$TMP"; then
    add "AUT-3 no unavailable-guard — 'unavailable → value' fires falsely on every restart; add not_from: [\"unknown\", \"unavailable\"] or a trigger.from_state condition"
  fi
fi

# AUT-5: legacy vocabulary.
hits=$(grepq '^[[:space:]]*-?[[:space:]]*(platform|service):[[:space:]]')
[[ -n "$hits" ]] && add "AUT-5 legacy keys (platform:/service:) — use in-item trigger:/action: and plural triggers:/conditions:/actions::
$hits"

# AUT-6: version-dead keys.
hits=$(grepq '^[[:space:]]*(color_temp|kelvin|min_mireds|max_mireds):')
[[ -n "$hits" ]] && add "AUT-6 mireds removed 2026.3 — use color_temp_kelvin:
$hits"
hits=$(grepq 'type:[[:space:]]*(entered_home|left_home|is_home|is_not_home)')
[[ -n "$hits" ]] && add "AUT-6 entered_home/left_home/is_home removed 2026.5 — use a state trigger with to: home / not_home:
$hits"
hits=$(grep -nE '^[[:space:]]*behavior:[[:space:]]*(any|last)[[:space:]]*$' "$TMP" | head -3)
[[ -n "$hits" ]] && add "AUT-6 trigger behavior: any|last removed 2026.7 — use each/first/all:
$hits"
if grep -qE 'platform:[[:space:]]*template' "$TMP" && grep -qE '^[[:space:]]*sensors:' "$TMP"; then
  add "AUT-6/31 legacy per-domain template platform removed 2026.6 — create a Template Helper via ha_config_set_helper instead"
fi

# AUT-11: entity_id inside data:, or device_id in target.
hits=$(grep -nA3 '^[[:space:]]*data:' "$TMP" | grep -nE 'entity_id:' | head -3)
[[ -n "$hits" ]] && add "AUT-11 entity_id inside data: is deprecated — put entities under target:"

# AUT-12: wait without timeout.
if grep -qE '^[[:space:]]*-?[[:space:]]*(wait_template|wait_for_trigger):' "$TMP" && ! grep -qE '^[[:space:]]*timeout:' "$TMP"; then
  add "AUT-12 wait_* without timeout: — a never-arriving trigger hangs the run forever; add timeout: and decide continue_on_timeout (default true silently continues)"
fi

# AUT-13: now() inside wait_template.
hits=$(grep -nE 'wait_template:.*\{\{[^}]*(now\(\)|utcnow\(\)|today_at\()' "$TMP" | head -3)
[[ -n "$hits" ]] && add "AUT-13 now() in wait_template never re-evaluates — the wait sleeps forever; use wait_for_trigger with a time trigger:
$hits"

# AUT-18: missing mode.
if grep -qE '^[[:space:]]*(triggers|trigger):' "$TMP" && ! grep -qE '^[[:space:]]*mode:' "$TMP"; then
  add "AUT-18 no explicit mode: — choose single/restart/queued/parallel deliberately (motion-light shapes need restart)"
fi

# AUT-19: delay/wait + mode single (motion-light trap).
if grep -qE '^[[:space:]]*mode:[[:space:]]*single' "$TMP" && grep -qE '^[[:space:]]*-?[[:space:]]*(delay|wait_for_trigger|wait_template):' "$TMP"; then
  add "AUT-19 mode: single with an in-action delay/wait — a retrigger is DROPPED mid-run (the classic motion-light bug); this shape usually needs mode: restart"
fi

# AUT-20: queued/parallel without max.
if grep -qE '^[[:space:]]*mode:[[:space:]]*(queued|parallel)' "$TMP" && ! grep -qE '^[[:space:]]*max:' "$TMP"; then
  add "AUT-20 mode queued/parallel without max: — default 10 silently drops runs; set it consciously"
fi

# AUT-21: long delay/for/timeout (>10 min) — restart-fragile.
hits=$(grep -nE '^[[:space:]]*(-[[:space:]]*)?(delay|for|timeout):[[:space:]]*["'"'"']?([0-9]+:[1-9][0-9]:[0-9]{2}|[1-9][0-9]*:[0-9]{2}:[0-9]{2})' "$TMP" | head -3)
[[ -n "$hits" ]] && add "AUT-21 long delay/for/timeout dies on HA restart or reload (and 'for:' resets on unavailable blips) — use a timer helper with restore: true + a timer.finished automation:
$hits"

# AUT-25: dot-notation state access.
hits=$(grepq 'states\.[a-z_]+\.[a-z0-9_]+\.(state|attributes)')
[[ -n "$hits" ]] && add "AUT-25 states.x.y.state dot-notation errors at startup — use states('entity'), is_state(), state_attr(), has_value():
$hits"

# AUT-26: bare float/int coercion.
hits=$(grep -nE '\|[[:space:]]*(float|int)([^(a-zA-Z0-9_]|$)' "$TMP" | head -3)
[[ -n "$hits" ]] && add "AUT-26 bare | float / | int raises on unavailable — always give a default: | float(0):
$hits"

# AUT-28: bare states iteration.
hits=$(grep -nE '\{\%[[:space:]]*for[[:space:]]+[a-z_]+[[:space:]]+in[[:space:]]+states([[:space:]]|\.|%)' "$TMP" | head -3)
[[ -n "$hits" ]] && add "AUT-28 iterating bare states/states.domain listens to ALL state changes (or is rate-limited to 1/min) — use expand() over an explicit list:
$hits"

# AUT-32: initial on input_* helper.
if grep -qE '^[[:space:]]*(input_boolean|input_number|input_select|input_text|input_datetime):' "$TMP" && grep -qE '^[[:space:]]*initial:' "$TMP"; then
  add "AUT-32 initial: on an input_* helper forces that value on EVERY restart, wiping user state — omit it"
fi

# AUT-34: missing id/alias/description.
for key in id alias description; do
  if grep -qE '^[[:space:]]*(triggers|trigger):' "$TMP" && ! grep -qE "^[[:space:]]*${key}:" "$TMP"; then
    add "AUT-34 missing ${key}: — id enables traces + registry control; alias/description carry the insight provenance"
  fi
done

# AUT-35: top-level enabled: false.
hits=$(grep -nE '^enabled:[[:space:]]*false' "$TMP" | head -1)
[[ -n "$hits" ]] && add "AUT-35 top-level enabled: is not a valid automation key — the automation loads as unavailable; create enabled, then disable via the registry"

# AUT-27: variables read before declaration (single-block heuristic).
if grep -qE '^[[:space:]]*variables:' "$TMP"; then
  vars_order=$(sed -n '/^[[:space:]]*variables:/,/^[[:space:]]*[a-z_]*:[[:space:]]*$/p' "$TMP" | grep -oE '^[[:space:]]{2,}[a-z_][a-z0-9_]*:' | tr -d ' :')
  seen=""
  while IFS= read -r v; do
    [[ -z "$v" ]] && continue
    line=$(grep -E "^[[:space:]]{2,}$v:" "$TMP" | head -1)
    for later in $vars_order; do
      if [[ "$later" != "$v" ]] && ! echo "$seen" | grep -qw "$later" && echo "$line" | grep -qE "\{\{[^}]*\b$later\b"; then
        add "AUT-27 variable '$v' reads '$later' before it is declared — variables render sequentially; a forward read can be COMPLETELY silent (x == y → False, no log)"
      fi
    done
    seen="$seen $v"
  done <<< "$vars_order"
fi

[[ ${#findings[@]} -eq 0 ]] && exit 0

# A law the author had to be caught on is a law the author did not carry. That
# is a defect in the AUT body or in the authoring skill, not just in this YAML,
# so the violated law ids go to the incident stream for /hass:postmortem.
if command -v jq >/dev/null 2>&1; then
  . "$(dirname "${BASH_SOURCE[0]}")/incident-lib.sh"
  LAWS=$(printf '%s\n' "${findings[@]}" | grep -oE '^AUT-[0-9]+' | sort -u | jq -Rn '[inputs]' 2>/dev/null || echo '[]')
  ha_incident_append "$proj" \
    "$(echo "$INPUT" | jq -r '.session_id // "unknown"' 2>/dev/null)" \
    "law_violation" \
    "$(jq -nc --argjson laws "$LAWS" --arg file "${FILE#"$proj"/}" \
        '{laws: $laws, path: $file}')"
fi

{
  echo "Automation-law findings (docs/automation-laws.md) in $FILE — fix before showing the proposal for approval:"
  for f in "${findings[@]}"; do
    echo "- $f"
  done
} >&2
exit 2
