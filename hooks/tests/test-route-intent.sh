# Sourced by run-tests.sh — route-intent.sh cases.

RUN_ID="$$-$RANDOM"
prompt_json() { printf '{"prompt":%s,"session_id":"t-%s-%s"}' "$(printf '%s' "$1" | jq -Rs .)" "$RUN_ID" "$2"; }

run_hook route-intent.sh <<< "$(prompt_json 'why did the heating turn on at 3am?' en1)"
check "EN why-did routes to investigate" '[[ "$LAST_OUT" == *"hass:investigate"* ]]'

run_hook route-intent.sh <<< "$(prompt_json 'por qué se encendió la calefacción a las 3am?' es1)"
check "ES por-qué routes to investigate" '[[ "$LAST_OUT" == *"hass:investigate"* ]]'

run_hook route-intent.sh <<< "$(prompt_json 'is the bathroom humidity related to the shower?' en2)"
check "related-to routes to correlate" '[[ "$LAST_OUT" == *"hass:correlate"* ]]'

run_hook route-intent.sh <<< "$(prompt_json 'qué pasa cuando se abre la puerta principal' es2)"
check "ES qué-pasa-cuando routes to when" '[[ "$LAST_OUT" == *"hass:when"* ]]'

run_hook route-intent.sh <<< "$(prompt_json 'half my zigbee sensors are unavailable' en3)"
check "unavailable routes to health" '[[ "$LAST_OUT" == *"hass:health"* ]]'

# Dedup: same category twice in one session → second time silent.
run_hook route-intent.sh <<< "$(prompt_json 'why did the light turn off?' dedup)"
run_hook route-intent.sh <<< "$(prompt_json 'why did the light turn on?' dedup)"
check "second suggestion in same session deduped" '[[ -z "$LAST_OUT" ]]'

# Slash-prefixed prompts are never second-guessed.
run_hook route-intent.sh <<< "$(prompt_json '/hass:help why did this' slash)"
check "slash prompts silent" '[[ -z "$LAST_OUT" ]]'

# Never exits non-zero (would erase the user prompt).
run_hook route-intent.sh <<< 'garbage not json'
check "malformed prompt input exits 0" '[[ "$LAST_RC" -eq 0 ]]'
