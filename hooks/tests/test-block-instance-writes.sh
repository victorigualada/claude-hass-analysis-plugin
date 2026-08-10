# Sourced by run-tests.sh — block-instance-writes.sh cases.
# Policy: every instance mutation is permitted once the user approved THAT
# action, expressed as a single-shot sentinel token. Three tiers, and an
# approval never reaches a tier above its own.

# ---------------------------------------------------------------------------
# WRITE tier — plain slug
# ---------------------------------------------------------------------------
rm -f "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_config_set_automation '{"alias":"x"}')"
check "write denied without sentinel" denied
check "deny cites HA-A1" '[[ "$LAST_OUT" == *"HA-A1"* ]]'
check "deny points at the approval flow" '[[ "$LAST_OUT" == *"/hass:fix"* || "$LAST_OUT" == *"/hass:automate"* ]]'

run_hook block-instance-writes.sh <<< "$(mcp_call ha_call_write_tool '{"name":"ha_config_set_helper","arguments":{}}')"
check "write proxy denied without sentinel" denied

echo "routine-going-to-bed" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_config_set_automation '{"alias":"Bedroom","description":"proposal routine-going-to-bed from dataset x"}')"
check "write allowed with matching slug" allowed
check "sentinel consumed after allow" '[[ ! -f "$SENTINEL" ]]'

echo "routine-going-to-bed" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_config_set_automation '{"alias":"unrelated automation"}')"
check "write denied on slug mismatch" denied
check "sentinel survives mismatch" '[[ -f "$SENTINEL" ]]'

# Service calls and restarts mutate the instance and are gated the same way.
rm -f "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_call_service '{"domain":"light","service":"turn_on","entity_id":"light.x"}')"
check "service call denied without sentinel" denied
echo "reload-zte-entry" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_call_service '{"ws_command":"config_entries/reload","entry_id":"reload-zte-entry"}')"
check "service call allowed with matching slug" allowed

rm -f "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_restart '{}')"
check "restart denied without sentinel" denied

# ---------------------------------------------------------------------------
# DESTRUCTIVE tier — delete:<target>
# ---------------------------------------------------------------------------
rm -f "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_remove_device '{"device_id":"abc123"}')"
check "removal denied without sentinel" denied
check "removal deny explains the fix flow" '[[ "$LAST_OUT" == *"/hass:fix"* ]]'

echo "delete:abc123" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_remove_device '{"device_id":"abc123"}')"
check "removal allowed with matching delete token" allowed
check "delete sentinel consumed" '[[ ! -f "$SENTINEL" ]]'

echo "delete:abc123" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_remove_device '{"device_id":"other999"}')"
check "removal denied on target mismatch" denied
check "delete sentinel survives mismatch" '[[ -f "$SENTINEL" ]]'

echo "delete:sensor.dead" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_remove_entity '{"entity_id":"sensor.dead"}')"
check "entity removal allowed with matching token" allowed
echo "delete:01HXYZ" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_remove_helpers_integrations '{"target":"01HXYZ","confirm":true}')"
check "config entry removal allowed with matching token" allowed
echo "delete:automation.broken" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_config_remove_automation '{"identifier":"automation.broken"}')"
check "automation removal allowed with matching token" allowed
echo "delete:e4b06322b60c" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_call_delete_tool '{"name":"ha_remove_device","arguments":{"device_id":"e4b06322b60c"}}')"
check "delete proxy allowed with matching token" allowed

# Token hygiene: a token short enough to collide authorizes nothing.
echo "delete:ab" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_remove_device '{"device_id":"ab"}')"
check "too-short token rejected" denied
check "too-short sentinel destroyed" '[[ ! -f "$SENTINEL" ]]'

# The token must sit in an identifying field, not in free text.
echo "routine-going-to-bed" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_config_set_automation '{"alias":"other","note":"routine-going-to-bed"}')"
check "token in a free-text field authorizes nothing" denied
rm -f "$SENTINEL"

# Proxies are tiered by the tool they carry, not by the proxy name.
echo "some-write-slug" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_call_write_tool '{"name":"ha_remove_device","arguments":{"device_id":"some-write-slug"}}')"
check "write proxy carrying a removal needs a delete approval" denied
echo "some-write-slug" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_manage_backup '{"action":"delete","slug":"some-write-slug"}')"
check "backup delete is destructive, not write" denied
rm -f "$SENTINEL"

# Unknown/new tools default to needing an approval, never to allow.
run_hook block-instance-writes.sh <<< "$(mcp_call ha_frobnicate_thing '{"x":1}')"
check "unknown tool denied without sentinel" denied
run_hook block-instance-writes.sh <<< "$(mcp_call ha_event '{"event_type":"x"}')"
check "event firing denied without sentinel" denied

# Sentinel forgery through an editor tool.
printf -v FORGE '{"tool_name":"Write","tool_input":{"file_path":"%s","content":"delete:whatever"}}' "$SENTINEL"
run_hook block-instance-writes.sh <<< "$FORGE"
check "sentinel cannot be minted with Write" denied

# ---------------------------------------------------------------------------
# IRREVERSIBLE tier — irreversible:<scope>
# ---------------------------------------------------------------------------
rm -f "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_call_service '{"domain":"recorder","service":"recorder.purge_entities","entity_id":"sensor.noisy"}')"
check "recorder purge denied without sentinel" denied
check "purge deny states it is permitted with approval" '[[ "$LAST_OUT" == *"irreversible"* ]]'

echo "irreversible:sensor.noisy" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_call_service '{"domain":"recorder","service":"recorder.purge_entities","entity_id":"sensor.noisy"}')"
check "recorder purge allowed with irreversible token" allowed
check "irreversible sentinel consumed" '[[ ! -f "$SENTINEL" ]]'

echo "irreversible:backup-2026-08-01" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_manage_backup '{"mode":"restore","slug":"backup-2026-08-01"}')"
check "backup restore allowed with irreversible token" allowed

# ---------------------------------------------------------------------------
# No cross-tier escalation
# ---------------------------------------------------------------------------
echo "some-write-slug" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_remove_device '{"device_id":"some-write-slug"}')"
check "write approval cannot authorize a removal" denied
check "write approval survives the removal attempt" '[[ -f "$SENTINEL" ]]'

echo "delete:dev9" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_config_set_automation '{"alias":"dev9"}')"
check "removal approval cannot authorize a write" denied

echo "delete:sensor.noisy" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_call_service '{"service":"recorder.purge_entities","entity_id":"sensor.noisy"}')"
check "removal approval cannot authorize a purge" denied

echo "irreversible:sensor.noisy" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_remove_device '{"device_id":"sensor.noisy"}')"
check "irreversible approval cannot authorize a removal" denied
rm -f "$SENTINEL"

# ---------------------------------------------------------------------------
# Reads stay free
# ---------------------------------------------------------------------------
run_hook block-instance-writes.sh <<< "$(mcp_call ha_call_read_tool '{"name":"ha_get_history","arguments":{}}')"
check "read proxy allowed" allowed
run_hook block-instance-writes.sh <<< "$(mcp_call ha_search '{"query":"temp"}')"
check "ha_search allowed" allowed
run_hook block-instance-writes.sh <<< "$(mcp_call ha_config_get_automation '{"identifier":"automation.x"}')"
check "config get allowed" allowed
run_hook block-instance-writes.sh <<< "$(mcp_call ha_get_system_health '{"include":"dead_entities"}')"
check "system health allowed" allowed

# ---------------------------------------------------------------------------
# Bash surface
# ---------------------------------------------------------------------------
run_hook block-instance-writes.sh <<< "$(bash_call 'curl -X POST http://192.168.1.50:8123/api/services/light/turn_on -d "{}"')"
check "curl POST to instance denied" denied
run_hook block-instance-writes.sh <<< "$(bash_call 'curl http://192.168.1.50:8123/api/states')"
check "curl GET to instance allowed" allowed
run_hook block-instance-writes.sh <<< "$(bash_call 'curl -X POST https://api.github.com/repos -d "{}"')"
check "curl POST elsewhere allowed" allowed

run_hook block-instance-writes.sh <<< "$(bash_call "curl http://192.0.2.10:9583/${FAKE_SECRET}/mcp")"
check "bash with secret path denied" denied
check "deny output does not leak the secret" '[[ "$LAST_OUT" != *"$FAKE_SECRET"* && "$LAST_ERR" != *"$FAKE_SECRET"* ]]'

run_hook block-instance-writes.sh <<< 'this is not json'
check "malformed input fails open" allowed

# Non-HA project (gate closed) → everything passes.
OLD_PROJ="$CLAUDE_PROJECT_DIR"; OLD_HOME="$HOME"
export CLAUDE_PROJECT_DIR="$SANDBOX/other"; mkdir -p "$CLAUDE_PROJECT_DIR"
export HOME="$SANDBOX/otherhome"; mkdir -p "$HOME"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_config_set_automation '{"alias":"x"}')"
check "gate closed => no blocking outside HA projects" allowed
export CLAUDE_PROJECT_DIR="$OLD_PROJ"; export HOME="$OLD_HOME"
