# Sourced by run-tests.sh — audit-log.sh + the ledger side of the gate.
# Policy (HA-A17): every instance mutation and every cache update lands in the
# session ledger; reads never do; no blob or URL reaches it.

AUDIT_DIR="$CLAUDE_PROJECT_DIR/.claude/hass-analysis/audit"
CACHE="$CLAUDE_PROJECT_DIR/.claude/hass-analysis/cache"
SID="testsession"

ledger()       { ls "$AUDIT_DIR"/*-"$SID".jsonl 2>/dev/null | head -1; }
ledger_reset() { rm -rf "$AUDIT_DIR"; mkdir -p "$AUDIT_DIR"; }
ledger_text()  { cat "$(ledger)" 2>/dev/null; }
ledger_has()   { ledger_text | grep -qF "$1"; }
ledger_empty() { [[ -z "$(ledger_text)" ]]; }
ledger_valid() { local f; f=$(ledger); [[ -s "$f" ]] && jq -e . "$f" >/dev/null 2>&1; }
ledger_count() { ledger_text | grep -cF "$1"; }

post_mcp() {   # post_mcp <tool-short-name> <input-json>
  printf '{"hook_event_name":"PostToolUse","session_id":"%s","tool_name":"mcp__home-assistant__%s","tool_input":%s}' \
    "$SID" "$1" "$2"
}
fail_mcp() {   # fail_mcp <tool-short-name> <input-json> <error-text>
  jq -nc --arg s "$SID" --arg t "mcp__home-assistant__$1" --argjson i "$2" --arg e "$3" \
    '{hook_event_name:"PostToolUseFailure", session_id:$s, tool_name:$t, tool_input:$i, error:$e}'
}
post_bash() {  # post_bash <command>
  jq -nc --arg s "$SID" --arg c "$1" \
    '{hook_event_name:"PostToolUse", session_id:$s, tool_name:"Bash", tool_input:{command:$c}}'
}
post_write() { # post_write <file_path>
  jq -nc --arg s "$SID" --arg f "$1" \
    '{hook_event_name:"PostToolUse", session_id:$s, tool_name:"Write", tool_input:{file_path:$f}}'
}
pre_mcp() {    # pre_mcp <tool-short-name> <input-json>  (gate input, carries a session)
  printf '{"session_id":"%s","tool_name":"mcp__home-assistant__%s","tool_input":%s}' "$SID" "$1" "$2"
}

# --- instance writes --------------------------------------------------------
ledger_reset
run_hook audit-log.sh <<< "$(post_mcp ha_config_set_automation '{"alias":"Bedroom night","description":"routine"}')"
check "instance write recorded" 'ledger_has "\"event\":\"instance_write\""'
check "write tier recorded" 'ledger_has "\"tier\":\"write\""'
check "identifying target recorded" 'ledger_has "Bedroom night"'
check "outcome recorded" 'ledger_has "\"result\":\"ok\""'
check "record is valid json" ledger_valid

run_hook audit-log.sh <<< "$(post_mcp ha_remove_device '{"device_id":"abc123"}')"
check "removal recorded as destructive" 'ledger_has "\"tier\":\"destructive\""'

run_hook audit-log.sh <<< "$(post_mcp ha_call_write_tool '{"name":"ha_remove_device","arguments":{"device_id":"proxied9"}}')"
check "proxy recorded by its effective op" 'ledger_has "\"op\":\"ha_remove_device\""'
check "proxy tiered as destructive, not write" '[[ $(ledger_count "\"tier\":\"destructive\"") -eq 2 ]]'

run_hook audit-log.sh <<< "$(post_mcp ha_call_service '{"service":"recorder.purge_entities","entity_id":"sensor.noisy"}')"
check "purge recorded as irreversible" 'ledger_has "\"tier\":\"irreversible\""'

# --- reads stay out of the ledger ------------------------------------------
BEFORE=$(ledger_text | wc -l)
run_hook audit-log.sh <<< "$(post_mcp ha_search '{"query":"temperature"}')"
run_hook audit-log.sh <<< "$(post_mcp ha_call_read_tool '{"name":"ha_get_history","arguments":{"entity_id":"sensor.x"}}')"
run_hook audit-log.sh <<< "$(post_mcp ha_get_overview '{}')"
check "reads are not logged" '[[ $(ledger_text | wc -l) -eq '"$BEFORE"' ]]'

# --- failures are outcomes too ---------------------------------------------
ledger_reset
run_hook audit-log.sh <<< "$(fail_mcp ha_config_set_automation '{"alias":"x-fails"}' 'SERVICE_CALL_FAILED: bad template')"
check "failed write recorded as error" 'ledger_has "\"result\":\"error\""'

ledger_reset
run_hook audit-log.sh <<< "$(fail_mcp ha_remove_device '{"device_id":"abc"}' 'BLOCKED (HA-A1): approval required')"
check "gate-blocked echo not double-counted" ledger_empty

# --- HA-A10: no blobs, no URLs ---------------------------------------------
ledger_reset
run_hook audit-log.sh <<< "$(post_mcp ha_set_dashboard '{"title":"Home","config":{"cards":[{"token":"sk-supersecret-123"}]}}')"
check "config blob is not logged" '! ledger_has "sk-supersecret-123"'
check "identifying title is logged" 'ledger_has "Home"'

ledger_reset
run_hook audit-log.sh <<< "$(fail_mcp ha_restart '{}' "connect failed http://192.0.2.10:9583/$FAKE_SECRET/mcp")"
check "url in an error is redacted" '! ledger_has "$FAKE_SECRET"'

# --- cache updates ----------------------------------------------------------
ledger_reset
echo '{"version":"2026.8.0"}' > "$CACHE/instance.json"
run_hook audit-log.sh <<< "$(post_write "$CACHE/instance.json")"
check "cache write recorded" 'ledger_has "\"event\":\"cache_write\""'
check "cache path is project-relative" 'ledger_has ".claude/hass-analysis/cache/instance.json"'
check "cache path is not absolute" '! ledger_has "\"path\":\"/"'
check "cache bytes measured on disk" '[[ $(ledger_text | jq -r .bytes) -eq $(wc -c < "$CACHE/instance.json" | tr -d " ") ]]'

ledger_reset
mkdir -p "$CACHE/registry"
echo 'x' > "$CACHE/registry/floors.json"
run_hook audit-log.sh <<< "$(post_write "$CACHE/registry/floors.json")"
check "worker scratch under registry/ is not logged" ledger_empty

ledger_reset
printf '{"built":"2026-08-10T00:00:00+00:00","partial":false,"areas":{"kitchen":{"entities":[1,2]}},"counts":{"entities":2}}' > "$CACHE/topology.json"
run_hook audit-log.sh <<< "$(post_bash 'uv run scripts/merge_topology.py --out .claude/hass-analysis/cache/topology.json')"
check "bash cache write recorded" 'ledger_has "cache/topology.json"'
check "topology facts measured from the file" 'ledger_has "\"entities\":2"'
check "partial flag recorded" 'ledger_has "\"partial\":false"'

ledger_reset
touch -t 202601010000 "$CACHE/topology.json"
run_hook audit-log.sh <<< "$(post_bash 'jq .counts .claude/hass-analysis/cache/topology.json > /tmp/out.json')"
check "reading a cache file is not a cache write" ledger_empty

# --- approvals --------------------------------------------------------------
ledger_reset
printf 'delete:abc123' > "$SENTINEL"
run_hook audit-log.sh <<< "$(post_bash "printf '%s' 'delete:abc123' > .claude/hass-analysis/.apply")"
check "approval recorded with its token" 'ledger_has "\"event\":\"approval\""'
check "approval token recorded" 'ledger_has "delete:abc123"'
check "approval tier derived from the token" 'ledger_has "\"tier\":\"destructive\""'
rm -f "$SENTINEL"

# --- the gate records what it refuses ---------------------------------------
ledger_reset
run_hook block-instance-writes.sh <<< "$(pre_mcp ha_remove_device '{"device_id":"unapproved1"}')"
check "blocked call still denied" denied
check "blocked call recorded as denied" 'ledger_has "\"event\":\"denied\""'
check "denial names the target" 'ledger_has "unapproved1"'
check "denial names the reason" 'ledger_has "no-approval"'
check "denial names the tier it needed" 'ledger_has "\"tier\":\"destructive\""'

# --- nothing is written outside HA projects ---------------------------------
ledger_reset
OLD_PROJ="$CLAUDE_PROJECT_DIR"; OLD_HOME="$HOME"
export CLAUDE_PROJECT_DIR="$SANDBOX/other"; mkdir -p "$CLAUDE_PROJECT_DIR"
export HOME="$SANDBOX/otherhome"; mkdir -p "$HOME"
run_hook audit-log.sh <<< "$(post_mcp ha_config_set_automation '{"alias":"x"}')"
check "gate closed => nothing logged outside HA projects" '[[ ! -d "$CLAUDE_PROJECT_DIR/.claude/hass-analysis/audit" ]]'
export CLAUDE_PROJECT_DIR="$OLD_PROJ"; export HOME="$OLD_HOME"
ledger_reset
