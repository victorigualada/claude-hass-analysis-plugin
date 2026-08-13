# Sourced by run-tests.sh — route-intent.sh cases.

RUN_ID="$$-$RANDOM"
prompt_json() { printf '{"prompt":%s,"session_id":"t-%s-%s"}' "$(printf '%s' "$1" | jq -Rs .)" "$RUN_ID" "$2"; }

run_hook route-intent.sh <<< "$(prompt_json 'why did the heating turn on at 3am?' en1)"
check "EN why-did routes to investigate" '[[ "$LAST_OUT" == *"hass:investigate"* ]]'

run_hook route-intent.sh <<< "$(prompt_json 'what happened to the hallway light last night?' en1b)"
check "what-happened routes to investigate" '[[ "$LAST_OUT" == *"hass:investigate"* ]]'

run_hook route-intent.sh <<< "$(prompt_json 'is the bathroom humidity related to the shower?' en2)"
check "related-to routes to correlate" '[[ "$LAST_OUT" == *"hass:correlate"* ]]'

run_hook route-intent.sh <<< "$(prompt_json 'what happens when the front door opens' en2b)"
check "what-happens-when routes to when" '[[ "$LAST_OUT" == *"hass:when"* ]]'

run_hook route-intent.sh <<< "$(prompt_json 'every time the boiler fires the lights dim' en2c)"
check "every-time routes to when" '[[ "$LAST_OUT" == *"hass:when"* ]]'

run_hook route-intent.sh <<< "$(prompt_json 'remove the dead screek device' en2d)"
check "remove routes to fix" '[[ "$LAST_OUT" == *"hass:fix"* ]]'

# The plugin is English-only. Triggers are English phrases; a prompt carrying
# none of them gets no hint, whatever language it is written in. Guard against
# non-English patterns creeping back into the script itself:
check "triggers are ASCII-only (no non-English patterns)" '! grep -qP "[^\x00-\x7F]" "$SCRIPTS/route-intent.sh"'

run_hook route-intent.sh <<< "$(prompt_json 'warum ging die heizung um 3 uhr an' xx1)"
check "prompt without English triggers routes nowhere" '[[ -z "$LAST_OUT" ]]'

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
