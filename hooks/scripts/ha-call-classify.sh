#!/usr/bin/env bash
# Shared classification of a Home Assistant MCP call, sourced by the two
# scripts that must agree about it:
#
#   block-instance-writes.sh  (PreToolUse gate — what needs an approval)
#   audit-log.sh              (Post* ledger    — what gets recorded)
#
# ONE definition on purpose. If the gate tiered a call as a mutation and the
# ledger classified the same call as a read, the write would happen and leave
# no trace — the exact failure an audit trail exists to make impossible.
#
# Every function takes the raw hook JSON on $1 so both callers can classify
# without re-reading stdin.

# A tool NAME that only reads. Both the outer tool and the effective op must
# pass for a call to be a read (proxies carry the real tool in .name).
ha_is_read_name() {
  [[ "$1" =~ ^(ha_get_|ha_config_get_|ha_list_|ha_search$|ha_search_tools$|ha_eval_template$|ha_call_read_tool$|ha_get_skill_guide$) ]]
}

# Effective operation: the proxied tool name when present, else the tool's own.
ha_effective_op() {
  local input="$1" tool="$2" inner
  inner=$(echo "$input" | jq -r '.tool_input.name // empty' 2>/dev/null)
  echo "${inner:-${tool##*__}}"
}

# The verb-carrying fields (action/mode/operation/service/ws_command), joined.
ha_action_field() {
  echo "$1" | jq -r '
    [ .tool_input, (.tool_input.arguments // {}) ]
    | map(select(type == "object"))
    | map(.action // .mode // .operation // .service // .ws_command // empty)
    | join(" ")' 2>/dev/null
}

# Identifying argument values only — never the whole payload. A token (or a
# target) appearing in a free-text field must not authorize anything, and a
# config blob must not reach the ledger (HA-A10: dashboards carry tokens).
ha_id_values() {
  echo "$1" | jq -r '
    [ .tool_input, (.tool_input.arguments // {}) ]
    | map(select(type == "object"))
    | map(to_entries[] | select(.key | test(
        "^(device_id|entity_id|entry_id|config_entry_id|subentry_id|target|identifier|slug|id|unique_id|alias|name|description|area_id|helper_id|automation_id|title)$"
      )) | .value | tostring)
    | flatten | join("\n")' 2>/dev/null
}

# ha_tier <input-json> <tool-name> -> read | write | destructive | irreversible
# Same order of tests as the gate: irreversible, then destructive, then write
# as the default for anything not allowlisted as a read.
ha_tier() {
  local input="$1" tool="$2" short op action
  short="${tool##*__}"
  op=$(ha_effective_op "$input" "$tool")
  action=$(ha_action_field "$input")

  if ha_is_read_name "$short" && ha_is_read_name "$op"; then
    echo read; return 0
  fi
  if [[ "$action" == *recorder.purge* || "$op" == *recorder.purge* ]]; then
    echo irreversible; return 0
  fi
  if [[ "$op" == *backup* && "$action" == *restore* ]]; then
    echo irreversible; return 0
  fi
  if [[ "$op" == ha_remove_* || "$op" == ha_config_remove_* || "$op" == ha_delete_* \
        || "$op" == "ha_call_delete_tool" \
        || ( "$op" == ha_manage_* && "$action" =~ (delete|remove) ) ]]; then
    echo destructive; return 0
  fi
  echo write
}
