# Sourced by run-tests.sh — block-instance-writes.sh cases.
# Policy: every instance mutation is permitted once the user approved THAT
# action, expressed as a single-shot sentinel token. Three tiers, and an
# approval never reaches a tier above its own.

# ---------------------------------------------------------------------------
# WRITE tier — plain slug
#
# ha_config_set_automation wraps the artifact's identity — alias, description,
# id — inside a `config` object; the top level carries only `identifier`,
# `config`, `python_transform`. Every authoring case below uses that real
# nested shape. Hand-writing a flat {"alias":...} (the shape the MCP client
# never sends) is exactly what once let the slug-in-config blindness ship.
# ---------------------------------------------------------------------------
rm -f "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_config_set_automation '{"config":{"alias":"x"}}')"
check "write denied without sentinel" denied
check "deny cites HA-A1" '[[ "$LAST_OUT" == *"HA-A1"* ]]'
check "deny points at the approval flow" '[[ "$LAST_OUT" == *"/hass:fix"* || "$LAST_OUT" == *"/hass:automate"* ]]'

run_hook block-instance-writes.sh <<< "$(mcp_call ha_call_write_tool '{"name":"ha_config_set_helper","arguments":{}}')"
check "write proxy denied without sentinel" denied

echo "routine-going-to-bed" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_config_set_automation '{"config":{"alias":"Bedroom","description":"proposal routine-going-to-bed from dataset x"}}')"
check "write allowed with matching slug nested in config" allowed
check "sentinel consumed after allow" '[[ ! -f "$SENTINEL" ]]'

echo "routine-going-to-bed" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_config_set_automation '{"config":{"alias":"unrelated automation"}}')"
check "write denied on slug mismatch" denied
check "sentinel survives mismatch" '[[ -f "$SENTINEL" ]]'

# The authoring identity — nested alias, nested config.id, and the top-level
# identifier — are each an approvable target of the same create.
echo "hass_analysis_welcome_20260810" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_config_set_automation '{"identifier":"automation.welcome","config":{"id":"hass_analysis_welcome_20260810","alias":"Bienvenida"}}')"
check "config.id (nested) authorizes the create" allowed
echo "automation.welcome" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_config_set_automation '{"identifier":"automation.welcome","config":{"id":"hass_analysis_welcome_20260810","alias":"Bienvenida"}}')"
check "top-level identifier authorizes the create" allowed
rm -f "$SENTINEL"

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

# The token must sit in a whitelisted identifying field, not in free text —
# and the whitelist holds one level down into `config` too.
echo "routine-going-to-bed" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_config_set_automation '{"config":{"alias":"other","note":"routine-going-to-bed"}}')"
check "token in a non-whitelisted config field authorizes nothing" denied
rm -f "$SENTINEL"

# HA-A10: descending into `config` must not turn its secrets into approvable
# targets. A token living under a non-whitelisted key (access_token) stays
# opaque — it authorizes nothing and never reaches the ledger.
echo "eyJSECRETtokenABC123" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_call_write_tool '{"name":"ha_set_dashboard","arguments":{"dashboard_id":"lovelace.home","config":{"title":"Home","access_token":"eyJSECRETtokenABC123"}}}')"
check "a secret under a non-whitelisted config key is not an approvable target" denied
rm -f "$SENTINEL"

# The write proxy carrying a nested-config write (script_id + config.alias):
# the id and the nested alias are both approvable, in both argument shapes.
echo "welcome-script" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_call_write_tool '{"name":"ha_config_set_script","arguments":"{\"script_id\":\"welcome-script\",\"config\":{\"alias\":\"Bienvenida\"}}"}')"
check "proxy script write: script_id authorizes (string args)" allowed
echo "Bienvenida" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_call_write_tool '{"name":"ha_config_set_script","arguments":{"script_id":"welcome-script","config":{"alias":"Bienvenida"}}}')"
check "proxy script write: nested alias authorizes (object args)" allowed
rm -f "$SENTINEL"

# Proxies are tiered by the tool they carry, not by the proxy name.
echo "some-write-slug" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_call_write_tool '{"name":"ha_remove_device","arguments":{"device_id":"some-write-slug"}}')"
check "write proxy carrying a removal needs a delete approval" denied
echo "some-write-slug" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_manage_backup '{"action":"delete","slug":"some-write-slug"}')"
check "backup delete is destructive, not write" denied
rm -f "$SENTINEL"

# ---------------------------------------------------------------------------
# Proxy arguments as a JSON STRING — the shape the client actually sends.
# `arguments` has an empty schema, so it arrives unparsed. A gate that reads
# only the object shape sees no target at all and blocks every approved call,
# and the one token that still matches is the proxied tool name — which would
# authorize every call to that tool instead of the one the user approved.
# ---------------------------------------------------------------------------
echo "delete:a247afd4c712" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_call_delete_tool '{"name":"ha_remove_device","arguments":"{\"device_id\": \"a247afd4c712\"}"}')"
check "string arguments: target found, removal allowed" allowed

echo "kitchen-move" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_call_write_tool '{"name":"ha_set_device","arguments":"{\"device_id\": \"kitchen-move\", \"area_id\": \"kitchen\"}"}')"
check "string arguments: write allowed with matching target" allowed

echo "kitchen-move" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_call_write_tool '{"name":"ha_set_device","arguments":"{\"device_id\": \"other-device\"}"}')"
check "string arguments: denied on target mismatch" denied
rm -f "$SENTINEL"

# The proxied tool name is not a target: approving it must not open the tool.
echo "ha_set_device" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_call_write_tool '{"name":"ha_set_device","arguments":"{\"device_id\": \"unapproved-device\"}"}')"
check "proxied tool name is not an approvable target (string args)" denied
echo "ha_set_device" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_call_write_tool '{"name":"ha_set_device","arguments":{"device_id":"unapproved-device"}}')"
check "proxied tool name is not an approvable target (object args)" denied
rm -f "$SENTINEL"

# Tiering must read the verb through the string too, or a removal slips
# through on a write approval.
echo "some-write-slug" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_call_write_tool '{"name":"ha_manage_backup","arguments":"{\"action\": \"delete\", \"slug\": \"some-write-slug\"}"}')"
check "string arguments: backup delete still tiers destructive" denied
check "  ...and denied for the tier, not the target" '[[ "$LAST_OUT" == *"'"'"'destructive'"'"' action"* ]]'
rm -f "$SENTINEL"

# Arguments that are not parseable JSON identify nothing → deny, never allow.
echo "kitchen-move" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_call_write_tool '{"name":"ha_set_device","arguments":"kitchen-move device_id"}')"
check "unparseable string arguments fail closed" denied
rm -f "$SENTINEL"

# Reads through the proxy carry string arguments too, and must stay free.
run_hook block-instance-writes.sh <<< "$(mcp_call ha_call_read_tool '{"name":"ha_get_history","arguments":"{\"entity_ids\": \"sensor.x\", \"start_time\": \"24h\"}"}')"
check "string arguments: read proxy still allowed" allowed

# A direct tool whose `name` argument is a target, not an operation.
echo "Kitchen Island" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_set_area_or_floor '{"kind":"area","name":"Kitchen Island"}')"
check "a non-tool-shaped name is still an approvable target" allowed

# ---------------------------------------------------------------------------
# Identifier targets match EXACTLY — HA ids nest by prefix, so a substring
# test would let one approval carry its neighbours along.
# ---------------------------------------------------------------------------
echo "delete:sensor.kitchen_temp" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_remove_entity '{"entity_id":"sensor.kitchen_temp_battery"}')"
check "an approval for an entity does not cover its prefix-siblings" denied
check "prefix-sibling attempt leaves the approval unspent" '[[ -f "$SENTINEL" ]]'

echo "delete:sensor.kitchen_temp" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_remove_entity '{"entity_id":"sensor.kitchen_temp"}')"
check "the exact entity is still allowed" allowed

# Targets arrive as bare strings, lists, or {entity_id: [...]} — each id inside
# is a target in its own right.
echo "reload-light.hallway" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_call_service '{"domain":"light","service":"turn_on","target":{"entity_id":["light.hallway","reload-light.hallway"]}}')"
check "nested target ids are matched" allowed

# The authoring flow puts the slug in alias/description (nested in config) —
# substring matching on human-text fields stays.
echo "routine-going-to-bed" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_config_set_automation '{"config":{"alias":"Bedtime (routine-going-to-bed)","description":"generated"}}')"
check "slug inside a nested human-text field still authorizes the write" allowed
rm -f "$SENTINEL"

# The sentinel is not editable under ANY spelling of its path.
printf -v FORGE '{"tool_name":"Write","tool_input":{"file_path":".claude/hass-analysis/.apply","content":"delete:x"}}'
run_hook block-instance-writes.sh <<< "$FORGE"
check "relative sentinel path cannot be minted with Write" denied
printf -v FORGE '{"tool_name":"Edit","tool_input":{"file_path":"%s/.claude/hass-analysis/../hass-analysis/.apply","old_string":"a","new_string":"b"}}' "$CLAUDE_PROJECT_DIR"
run_hook block-instance-writes.sh <<< "$FORGE"
check "traversal sentinel path cannot be minted with Edit" denied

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
run_hook block-instance-writes.sh <<< "$(mcp_call ha_config_set_automation '{"config":{"alias":"dev9"}}')"
check "removal approval cannot authorize a write" denied

echo "delete:sensor.noisy" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_call_service '{"service":"recorder.purge_entities","entity_id":"sensor.noisy"}')"
check "removal approval cannot authorize a purge" denied

echo "irreversible:sensor.noisy" > "$SENTINEL"
run_hook block-instance-writes.sh <<< "$(mcp_call ha_remove_device '{"device_id":"sensor.noisy"}')"
check "irreversible approval cannot authorize a removal" denied
rm -f "$SENTINEL"

# ---------------------------------------------------------------------------
# SHAPE PARITY — the contract, not a case list.
#
# `arguments` has an empty schema, so the client sends whichever shape the model
# produced. Every classification must therefore be shape-blind. The original
# defect survived because every test above hand-wrote the object shape, which is
# the shape the client sends least often. This loop asserts the property.
# ---------------------------------------------------------------------------
parity() {   # parity <label> <inner-tool> <args-json> <sentinel-or-empty>
  local label="$1" inner="$2" args="$3" token="${4:-}" obj str proxy
  case "$inner" in ha_remove_*|ha_config_remove_*) proxy=ha_call_delete_tool ;;
                   ha_get_*|ha_config_get_*)       proxy=ha_call_read_tool ;;
                   *)                              proxy=ha_call_write_tool ;; esac
  [[ -n "$token" ]] && echo "$token" > "$SENTINEL" || rm -f "$SENTINEL"
  run_hook block-instance-writes.sh \
    <<< "$(mcp_call "$proxy" "$(jq -nc --arg n "$inner" --argjson a "$args" '{name:$n,arguments:$a}')")"
  obj="$LAST_OUT"
  [[ -n "$token" ]] && echo "$token" > "$SENTINEL" || rm -f "$SENTINEL"
  run_hook block-instance-writes.sh \
    <<< "$(mcp_call "$proxy" "$(jq -nc --arg n "$inner" --arg a "$args" '{name:$n,arguments:$a}')")"
  str="$LAST_OUT"
  rm -f "$SENTINEL"
  # Compare the decision, not the prose: both must allow, or both must deny.
  local od sd
  od=$([[ "$obj" == *'"deny"'* ]] && echo deny || echo allow)
  sd=$([[ "$str" == *'"deny"'* ]] && echo deny || echo allow)
  check "shape parity: $label ($od)" "[[ '$od' == '$sd' ]]"
}

parity "write, no approval"        ha_set_device        '{"device_id":"dev-alpha-1","area_id":"kitchen"}' ""
parity "write, matching approval"  ha_set_device        '{"device_id":"dev-alpha-1","area_id":"kitchen"}' "dev-alpha-1"
parity "write, wrong approval"     ha_set_device        '{"device_id":"dev-alpha-1"}'                     "dev-beta-2"
parity "removal, delete token"     ha_remove_device     '{"device_id":"dev-alpha-1"}'                     "delete:dev-alpha-1"
parity "removal, write token"      ha_remove_device     '{"device_id":"dev-alpha-1"}'                     "dev-alpha-1"
parity "backup delete tiering"     ha_manage_backup     '{"action":"delete","slug":"snap-2026-08"}'       "snap-2026-08"
parity "purge tiering"             ha_call_service      '{"service":"recorder.purge_entities","entity_id":"sensor.noisy"}' "irreversible:sensor.noisy"
parity "read proxy"                ha_get_history       '{"entity_ids":"sensor.x","start_time":"24h"}'    ""
parity "nested target"             ha_call_service      '{"service":"light.turn_on","target":{"entity_id":["light.hall"]}}' "light.hall"
parity "nested config alias"       ha_config_set_automation '{"config":{"alias":"Bedtime bienvenida-slug"}}'        "bienvenida-slug"
parity "nested config id"          ha_config_set_script     '{"script_id":"welcome-script","config":{"alias":"x"}}' "welcome-script"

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
run_hook block-instance-writes.sh <<< "$(mcp_call ha_config_set_automation '{"config":{"alias":"x"}}')"
check "gate closed => no blocking outside HA projects" allowed
export CLAUDE_PROJECT_DIR="$OLD_PROJ"; export HOME="$OLD_HOME"
