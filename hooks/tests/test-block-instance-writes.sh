# Sourced by run-tests.sh — block-instance-writes.sh cases.

# Write tool without sentinel → denied.
rm -f "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_config_set_automation '{"alias":"x"}')"
check "write denied without sentinel" denied
[[ "$LAST_OUT" == *"HA-A1"* ]] && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); echo "FAIL  deny cites HA-A1"; }

# Write proxy without sentinel → denied.
run_hook block-instance-writes.sh <<< "$(mcp_call ha_call_write_tool '{"name":"ha_config_set_helper","arguments":{}}')"
check "write proxy denied without sentinel" denied

# Sentinel with matching slug → allowed AND consumed.
echo "routine-going-to-bed" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_config_set_automation '{"alias":"Bedroom","description":"proposal routine-going-to-bed from dataset x"}')"
check "write allowed with matching slug" allowed
check "sentinel consumed after allow" '[[ ! -f "$SENTINEL" ]]'

# Sentinel with NON-matching slug → denied, sentinel kept.
echo "routine-going-to-bed" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_config_set_automation '{"alias":"unrelated automation"}')"
check "write denied on slug mismatch" denied
check "sentinel survives mismatch" '[[ -f "$SENTINEL" ]]'

# Delete tool → denied EVEN WITH a sentinel.
echo "routine-going-to-bed" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_call_delete_tool '{"name":"ha_config_del_automation","arguments":{"slug":"routine-going-to-bed"}}')"
check "delete denied even with sentinel" denied
rm -f "$SENTINEL"

# Read tools untouched.
run_hook block-instance-writes.sh <<< "$(mcp_call ha_call_read_tool '{"name":"ha_get_history","arguments":{}}')"
check "read proxy allowed" allowed
run_hook block-instance-writes.sh <<< "$(mcp_call ha_search '{"query":"temp"}')"
check "ha_search allowed" allowed

# Bash: curl POST to LAN HA → denied; GET allowed; POST elsewhere allowed.
run_hook block-instance-writes.sh <<< "$(bash_call 'curl -X POST http://192.168.1.50:8123/api/services/light/turn_on -d "{}"')"
check "curl POST to instance denied" denied
run_hook block-instance-writes.sh <<< "$(bash_call 'curl http://192.168.1.50:8123/api/states')"
check "curl GET to instance allowed" allowed
run_hook block-instance-writes.sh <<< "$(bash_call 'curl -X POST https://api.github.com/repos -d "{}"')"
check "curl POST elsewhere allowed" allowed

# Bash containing the MCP secret path → denied, and the deny output must NOT echo the secret.
run_hook block-instance-writes.sh <<< "$(bash_call "curl http://192.0.2.10:9583/${FAKE_SECRET}/mcp")"
check "bash with secret path denied" denied
check "deny output does not leak the secret" '[[ "$LAST_OUT" != *"$FAKE_SECRET"* && "$LAST_ERR" != *"$FAKE_SECRET"* ]]'

# Malformed input → fail-open (exit 0, no deny).
run_hook block-instance-writes.sh <<< 'this is not json'
check "malformed input fails open" allowed

# Non-HA project (gate closed) → everything passes.
OLD_PROJ="$CLAUDE_PROJECT_DIR"; OLD_HOME="$HOME"
export CLAUDE_PROJECT_DIR="$SANDBOX/other"; mkdir -p "$CLAUDE_PROJECT_DIR"
export HOME="$SANDBOX/otherhome"; mkdir -p "$HOME"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_config_set_automation '{"alias":"x"}')"
check "gate closed => no blocking outside HA projects" allowed
export CLAUDE_PROJECT_DIR="$OLD_PROJ"; export HOME="$OLD_HOME"
