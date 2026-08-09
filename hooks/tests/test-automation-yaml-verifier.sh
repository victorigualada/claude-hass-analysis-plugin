# Sourced by run-tests.sh — automation-yaml-verifier.sh cases.
# Verifier contract: findings via stderr + exit 2; clean YAML exits 0 silent.

verifier_call() {  # verifier_call <yaml-content>
  printf '{"tool_name":"Write","tool_input":{"file_path":"%s","content":%s}}' \
    "$CLAUDE_PROJECT_DIR/.claude/hass-analysis/proposals/test.yaml" \
    "$(printf '%s' "$1" | jq -Rs .)"
}

flagged() { [[ "$LAST_RC" -eq 2 && "$LAST_ERR" == *"$1"* ]]; }

GOOD_YAML='id: hass_analysis_bedroom_routine
alias: Bedroom · Lights · Off on routine
description: From dataset 20260810_bedroom_7d (q=0.003)
mode: restart
triggers:
  - trigger: state
    entity_id: binary_sensor.bedroom_door
    to: "on"
    not_from: ["unknown", "unavailable"]
    id: door_open
conditions:
  - condition: time
    after: "22:00:00"
    before: "01:00:00"
actions:
  - action: light.turn_off
    target:
      entity_id: light.bedroom'

run_hook automation-yaml-verifier.sh <<< "$(verifier_call "$GOOD_YAML")"
check "clean proposal passes silently" '[[ "$LAST_RC" -eq 0 && -z "$LAST_ERR" ]]'

run_hook automation-yaml-verifier.sh <<< "$(verifier_call 'id: x
alias: y
description: z
mode: single
triggers:
  - trigger: device
    device_id: abc123def
actions:
  - action: light.turn_on
    target:
      entity_id: light.x')"
check "AUT-1 device_id flagged" 'flagged AUT-1'

run_hook automation-yaml-verifier.sh <<< "$(verifier_call 'id: x
alias: y
description: z
mode: single
triggers:
  - trigger: state
    entity_id: sensor.power
actions:
  - action: notify.mobile
    data:
      message: hi')"
check "AUT-2 unpinned state trigger flagged" 'flagged AUT-2'
check "AUT-3 missing unavailable-guard flagged" 'flagged AUT-3'

run_hook automation-yaml-verifier.sh <<< "$(verifier_call 'id: x
alias: y
description: z
mode: single
triggers:
  - platform: state
    entity_id: sensor.a
    to: "on"
    not_from: ["unavailable"]
actions:
  - service: light.turn_on
    target:
      entity_id: light.x')"
check "AUT-5 platform:/service: flagged" 'flagged AUT-5'

run_hook automation-yaml-verifier.sh <<< "$(verifier_call 'id: x
alias: y
description: z
mode: single
triggers:
  - trigger: state
    entity_id: binary_sensor.a
    to: "on"
    not_from: ["unavailable"]
actions:
  - action: light.turn_on
    target:
      entity_id: light.x
    data:
      color_temp: 300')"
check "AUT-6 mireds flagged" 'flagged AUT-6'

run_hook automation-yaml-verifier.sh <<< "$(verifier_call 'id: x
alias: y
description: z
triggers:
  - trigger: state
    entity_id: binary_sensor.motion
    to: "on"
    not_from: ["unavailable"]
actions:
  - action: light.turn_on
    target:
      entity_id: light.x')"
check "AUT-18 missing mode flagged" 'flagged AUT-18'

run_hook automation-yaml-verifier.sh <<< "$(verifier_call 'id: x
alias: y
description: z
mode: single
triggers:
  - trigger: state
    entity_id: binary_sensor.motion
    to: "on"
    not_from: ["unavailable"]
actions:
  - delay: "00:05:00"
  - action: light.turn_off
    target:
      entity_id: light.x')"
check "AUT-19 mode single + delay flagged" 'flagged AUT-19'

run_hook automation-yaml-verifier.sh <<< "$(verifier_call 'id: x
alias: y
description: z
mode: restart
triggers:
  - trigger: state
    entity_id: binary_sensor.door
    to: "on"
    not_from: ["unavailable"]
actions:
  - delay: "02:30:00"
  - action: notify.mobile
    data:
      message: still open')"
check "AUT-21 long delay flagged" 'flagged AUT-21'

run_hook automation-yaml-verifier.sh <<< "$(verifier_call 'id: x
alias: y
description: z
mode: restart
triggers:
  - trigger: state
    entity_id: binary_sensor.door
    to: "on"
    not_from: ["unavailable"]
conditions:
  - condition: template
    value_template: "{{ states.sensor.temp.state | float > 21 }}"
actions:
  - action: light.turn_on
    target:
      entity_id: light.x')"
check "AUT-25 dot-notation flagged" 'flagged AUT-25'
check "AUT-26 bare float flagged" 'flagged AUT-26'

# Non-proposal paths are ignored.
printf -v OTHER '{"tool_name":"Write","tool_input":{"file_path":"%s","content":"device_id: abc"}}' "$CLAUDE_PROJECT_DIR/notes.yaml"
run_hook automation-yaml-verifier.sh <<< "$OTHER"
check "non-proposal yaml ignored" '[[ "$LAST_RC" -eq 0 && -z "$LAST_ERR" ]]'
