# Sourced by run-tests.sh — the incident stream and the end-of-session prompt.
# Policy: the plugin's own failures are recorded by hooks, anonymizable, capped,
# and never double-counted against the ledger. The Stop prompt fires once.

INC_DIR="$CLAUDE_PROJECT_DIR/.claude/hass-analysis/incidents"
PM_DIR="$CLAUDE_PROJECT_DIR/.claude/hass-analysis/postmortems"
ISID="incsession"

inc()       { ls "$INC_DIR"/*-"$ISID".jsonl 2>/dev/null | head -1; }
inc_reset() { rm -rf "$INC_DIR" "$PM_DIR"; mkdir -p "$INC_DIR" "$PM_DIR"; }
inc_text()  { cat "$(inc)" 2>/dev/null; }
inc_has()   { inc_text | grep -qF "$1"; }
inc_empty() { [[ -z "$(inc_text)" ]]; }
inc_valid() { local f; f=$(inc); [[ -s "$f" ]] && jq -e . "$f" >/dev/null 2>&1; }
inc_lines() { inc_text | grep -c . ; }

fail_call() {  # fail_call <tool> <tool_input-json> <error-text>
  jq -nc --arg s "$ISID" --arg t "$1" --argjson i "$2" --arg e "$3" \
    '{hook_event_name:"PostToolUseFailure", session_id:$s, tool_name:$t, tool_input:$i, error:$e}'
}
prompt_call() { jq -nc --arg s "$ISID" --arg p "$1" '{session_id:$s, prompt:$p}'; }
stop_call()   { jq -nc --arg s "$ISID" '{hook_event_name:"Stop", session_id:$s}'; }

# --- tool failures ----------------------------------------------------------
inc_reset
run_hook incident-log.sh tool_failure <<< "$(fail_call mcp__home-assistant__ha_call_read_tool '{"name":"ha_eval_template","arguments":{"template":"{{ x }}"}}' 'SERVICE_CALL_FAILED: Check template syntax')"
check "tool failure recorded" 'inc_has "\"kind\":\"tool_failure\""'
check "input-shaped error keyed as mcp-input" 'inc_has "\"key\":\"mcp-input\""'
check "effective op recorded through the proxy" 'inc_has "\"op\":\"ha_eval_template\""'
check "record is valid json" inc_valid
check "hook stays silent" '[[ -z "$LAST_OUT" && "$LAST_RC" -eq 0 ]]'

run_hook incident-log.sh tool_failure <<< "$(fail_call Bash '{"command":"uv run scripts/correlate.py --nope"}' 'error: unrecognized arguments: --nope')"
check "script failure keyed by the script, not the runner" 'inc_has "\"key\":\"correlate.py\""'
check "command line kept as evidence" 'inc_has "correlate.py --nope"'
run_hook incident-log.sh tool_failure <<< "$(fail_call Bash '{"command":"uv sync"}' 'uv: command not found')"
check "runner failure still keyed by the runner" 'inc_has "\"key\":\"uv\""'

# --- no double counting against the ledger ---------------------------------
inc_reset
run_hook incident-log.sh tool_failure <<< "$(fail_call mcp__home-assistant__ha_remove_device '{"device_id":"abc"}' 'BLOCKED (HA-A1): approval required')"
check "gate refusal not double-counted (it is a ledger denial)" inc_empty

# --- HA-A10: nothing that is unsafe to publish -----------------------------
inc_reset
run_hook incident-log.sh tool_failure <<< "$(fail_call mcp__home-assistant__ha_restart '{}' "connect failed http://192.0.2.10:9583/$FAKE_SECRET/mcp")"
check "url in an error is redacted" '! inc_has "$FAKE_SECRET"'
check "the failure itself is still recorded" 'inc_has "\"kind\":\"tool_failure\""'

inc_reset
run_hook incident-log.sh tool_failure <<< "$(fail_call Bash '{"command":"curl -H auth:deadbeefdeadbeefdeadbeefdeadbeef01 http://x"}' 'auth failed')"
check "hex token redacted" '! inc_has "deadbeefdeadbeefdeadbeefdeadbeef01"'

# --- user corrections -------------------------------------------------------
inc_reset
run_hook incident-log.sh user_correction <<< "$(prompt_call "No, that's not what I asked for")"
check "EN contradiction captured" 'inc_has "\"signal\":\"contradiction\""'

run_hook incident-log.sh user_correction <<< "$(prompt_call "I already told you never to use device_id")"
check "repetition captured" 'inc_has "\"signal\":\"repetition\""'

run_hook incident-log.sh user_correction <<< "$(prompt_call "cancel that, don't apply the change")"
check "rejection captured" 'inc_has "\"signal\":\"rejection\""'

run_hook incident-log.sh user_correction <<< "$(prompt_call "why did you restart the instance?")"
check "challenge captured" 'inc_has "\"signal\":\"challenge\""'

BEFORE=$(inc_lines)
run_hook incident-log.sh user_correction <<< "$(prompt_call "correlate the office sensors for the last week")"
check "ordinary request is not a correction" '[[ $(inc_lines) -eq '"$BEFORE"' ]]'
run_hook incident-log.sh user_correction <<< "$(prompt_call "/hass:map --refresh")"
check "slash command is not a correction" '[[ $(inc_lines) -eq '"$BEFORE"' ]]'
run_hook incident-log.sh user_correction <<< '{"session_id":"'"$ISID"'"}'
check "missing prompt exits 0 quietly" '[[ "$LAST_RC" -eq 0 && -z "$LAST_OUT" ]]'

# --- retry loops come from the critic, on the same key ----------------------
# The critic's counters live in /tmp, outside the sandbox, so this case needs a
# session id unique per run — reusing one would carry strikes across runs and
# make the assertion depend on how often the suite has been executed.
inc_reset
RL_SID="rl-$$-$RANDOM"
rl_text() { cat "$INC_DIR"/*-"$RL_SID".jsonl 2>/dev/null; }
rl_has()  { rl_text | grep -qF "$1"; }
for i in 1 2; do
  run_hook error-critic.sh <<< "$(jq -nc --arg s "$RL_SID" '{tool_name:"mcp__home-assistant__ha_search", session_id:$s, error:"connection refused"}')"
done
check "second strike recorded as a retry loop" 'rl_has "\"kind\":\"retry_loop\""'
check "retry loop carries the strike count" 'rl_has "\"strike\":2"'
check "retry loop shares the critic key" 'rl_has "\"key\":\"mcp\""'
check "first strike alone is not a loop" '[[ $(rl_text | grep -c retry_loop) -eq 1 ]]'

# --- law violations come from the yaml verifier -----------------------------
inc_reset
run_hook automation-yaml-verifier.sh <<< "$(jq -nc --arg s "$ISID" --arg f "$CLAUDE_PROJECT_DIR/.claude/hass-analysis/proposals/bad.yaml" --arg c 'alias: x
triggers:
  - trigger: state
    device_id: abc123
' '{tool_name:"Write", session_id:$s, tool_input:{file_path:$f, content:$c}}')"
check "violated law ids recorded" 'inc_has "\"kind\":\"law_violation\""'
check "the law id itself is recorded" 'inc_has "AUT-1"'
check "path is project-relative (no username)" '! inc_has "$CLAUDE_PROJECT_DIR"'
check "verifier still blocks as before" '[[ "$LAST_RC" -eq 2 ]]'

# --- end-of-session prompt --------------------------------------------------
inc_reset
run_hook stop-incident-prompt.sh <<< "$(stop_call)"
check "no incidents => session ends quietly" '[[ "$LAST_RC" -eq 0 && -z "$LAST_ERR" ]]'

inc_reset
run_hook incident-log.sh user_correction <<< "$(prompt_call "no, that's wrong")"
run_hook stop-incident-prompt.sh <<< "$(stop_call)"
check "a single stray correction does not interrupt" '[[ "$LAST_RC" -eq 0 ]]'

run_hook incident-log.sh user_correction <<< "$(prompt_call "cancel that")"
run_hook stop-incident-prompt.sh <<< "$(stop_call)"
check "two incidents => prompt blocks the stop" '[[ "$LAST_RC" -eq 2 ]]'
check "prompt names AskUserQuestion" '[[ "$LAST_ERR" == *AskUserQuestion* ]]'
check "prompt states nothing is published without a yes" '[[ "$LAST_ERR" == *"explicit yes"* ]]'
check "prompt offers the local-only path" '[[ "$LAST_ERR" == *"No, skip"* ]]'

run_hook stop-incident-prompt.sh <<< "$(stop_call)"
check "prompt fires at most once per session" '[[ "$LAST_RC" -eq 0 && -z "$LAST_ERR" ]]'

inc_reset
run_hook incident-log.sh tool_failure <<< "$(fail_call Bash '{"command":"pytest"}' 'boom')"
run_hook incident-log.sh tool_failure <<< "$(fail_call Bash '{"command":"pytest"}' 'boom')"
HASS_POSTMORTEM_PROMPT=0 run_hook stop-incident-prompt.sh <<< "$(stop_call)"
check "opt-out env silences the prompt" '[[ "$LAST_RC" -eq 0 && -z "$LAST_ERR" ]]'

inc_reset
run_hook incident-log.sh tool_failure <<< "$(fail_call Bash '{"command":"pytest"}' 'boom')"
run_hook incident-log.sh tool_failure <<< "$(fail_call Bash '{"command":"pytest"}' 'boom')"
run_hook stop-incident-prompt.sh <<< "$(jq -nc --arg s "$ISID" '{hook_event_name:"Stop", session_id:$s, stop_hook_active:true}')"
check "already-blocked stop is not re-blocked" '[[ "$LAST_RC" -eq 0 ]]'

inc_reset
run_hook incident-log.sh tool_failure <<< "$(fail_call Bash '{"command":"pytest"}' 'boom')"
run_hook incident-log.sh tool_failure <<< "$(fail_call Bash '{"command":"pytest"}' 'boom')"
touch "$PM_DIR/20260810-1900-postmortem.md"
run_hook stop-incident-prompt.sh <<< "$(stop_call)"
check "an existing postmortem covers the session" '[[ "$LAST_RC" -eq 0 ]]'

# --- the stream is per project ---------------------------------------------
# Evidence follows the project it came from: a correction recorded while
# CLAUDE_PROJECT_DIR points elsewhere must not land in this project's stream.
inc_reset
OTHER="$SANDBOX/other-proj"
mkdir -p "$OTHER/.claude/hass-analysis"
CLAUDE_PROJECT_DIR="$OTHER" run_hook incident-log.sh user_correction <<< "$(prompt_call "no, that is wrong")"
check "another project's incident stays out of this stream" inc_empty
check "and lands in that project" '[[ -n "$(cat "$OTHER"/.claude/hass-analysis/incidents/*.jsonl 2>/dev/null)" ]]'
