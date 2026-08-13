# Sourced by run-tests.sh — decision-point.sh (HA-A18) cases.
# Contract: reminder via stderr + exit 2 on decision-shaped artifacts;
# silent exit 0 on everything else. Per-session, per-kind dedup.
#
# Payloads use the REAL PostToolUse shape (tool_name + tool_input.file_path +
# session_id at the top level) — a hand-simplified shape would pass here and
# miss in production.

dp_call() {  # dp_call <session> <path-under-project> [tool]
  printf '{"session_id":"%s","tool_name":"%s","tool_input":{"file_path":"%s","content":"x"}}' \
    "$1" "${3:-Write}" "$CLAUDE_PROJECT_DIR/$2"
}

dp_reminded() { [[ "$LAST_RC" -eq 2 && "$LAST_ERR" == *"HA-A18"* ]]; }
dp_silent()   { [[ "$LAST_RC" -eq 0 && -z "$LAST_ERR" ]]; }

HA=".claude/hass-analysis"

run_hook decision-point.sh <<< "$(dp_call s-prop "$HA/proposals/bedroom.yaml")"
check "proposal YAML triggers the reminder" 'dp_reminded'
check "proposal reminder demands the full YAML first" '[[ "$LAST_ERR" == *"COMPLETE YAML"* ]]'
check "proposal reminder names the HA-A1 link" '[[ "$LAST_ERR" == *"HA-A1"* ]]'

run_hook decision-point.sh <<< "$(dp_call s-prop "$HA/proposals/bedroom.yaml")"
check "second proposal write is deduped" 'dp_silent'

run_hook decision-point.sh <<< "$(dp_call s-prop2 "$HA/proposals/other.yml")"
check "dedup is per session, not global" 'dp_reminded'

run_hook decision-point.sh <<< "$(dp_call s-res "$HA/reports/20260813_bedroom/correlate.json")"
check "results JSON triggers the reminder" 'dp_reminded'
check "results reminder puts /hass:fix first" '[[ "$LAST_ERR" == *"/hass:fix"* ]]'
check "results reminder exempts plain reporting" '[[ "$LAST_ERR" == *"not a decision"* ]]'

run_hook decision-point.sh <<< "$(dp_call s-plan "$HA/plans/20260813-fix-plan.jsonl")"
check "fix plan triggers the reminder" 'dp_reminded'
check "fix plan reminder forbids bundled removals" '[[ "$LAST_ERR" == *"per target"* ]]'

run_hook decision-point.sh <<< "$(dp_call s-edit "$HA/proposals/edited.yaml" Edit)"
check "Edit is covered, not just Write" 'dp_reminded'

# --- non-decision artifacts stay silent ------------------------------------
run_hook decision-point.sh <<< "$(dp_call s-q "$HA/cache/topology.json")"
check "cache write is silent" 'dp_silent'

run_hook decision-point.sh <<< "$(dp_call s-q "$HA/audit/20260813-abc.jsonl")"
check "ledger write is silent (not a decision)" 'dp_silent'

run_hook decision-point.sh <<< "$(dp_call s-q "$HA/insights/bedroom-routine.md")"
check "insight write is silent" 'dp_silent'

run_hook decision-point.sh <<< "$(dp_call s-q "$HA/data/20260813_bedroom/manifest.json")"
check "dataset write is silent" 'dp_silent'

run_hook decision-point.sh <<< "$(dp_call s-q "src/app.py")"
check "unrelated project file is silent" 'dp_silent'

run_hook decision-point.sh <<< '{"session_id":"s-q","tool_name":"Read","tool_input":{"file_path":"'"$CLAUDE_PROJECT_DIR/$HA"'/proposals/x.yaml"}}'
check "reads are never decision points" 'dp_silent'

# --- subagents have no user to ask -----------------------------------------
run_hook decision-point.sh <<< "$(printf '{"session_id":"s-sub","is_subagent":true,"tool_name":"Write","tool_input":{"file_path":"%s","content":"x"}}' "$CLAUDE_PROJECT_DIR/$HA/proposals/agent.yaml")"
check "subagent write does not get the reminder" 'dp_silent'

# --- cross-project bleed guard ---------------------------------------------
_dp_saved_proj="$CLAUDE_PROJECT_DIR"
export CLAUDE_PROJECT_DIR="$SANDBOX/not-a-hass-proj"
mkdir -p "$CLAUDE_PROJECT_DIR"
_dp_saved_home="$HOME"; export HOME="$SANDBOX/empty-home"; mkdir -p "$HOME"
run_hook decision-point.sh <<< "$(dp_call s-bleed "$HA/proposals/x.yaml")"
check "gate blocks non-hass projects" 'dp_silent'
export CLAUDE_PROJECT_DIR="$_dp_saved_proj"; export HOME="$_dp_saved_home"

rm -rf /tmp/.claude-hass-decision/s-prop /tmp/.claude-hass-decision/s-prop2 \
       /tmp/.claude-hass-decision/s-res /tmp/.claude-hass-decision/s-plan \
       /tmp/.claude-hass-decision/s-edit /tmp/.claude-hass-decision/s-q \
       /tmp/.claude-hass-decision/s-sub /tmp/.claude-hass-decision/s-bleed 2>/dev/null
