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

# The objects a call's arguments can live in, normalized.
#
# The proxy tools (ha_call_{read,write,delete}_tool) declare `arguments` with an
# EMPTY schema, so nothing coerces it: the client forwards whatever the model
# emitted, in practice a JSON *string* far more often than an object. Both
# shapes must classify identically. Reading only the object shape made a write
# to one specific device look like an unidentified call to "ha_set_device" —
# the real device_id never reached the matcher, and the only token that would
# then pass was the tool name itself, downgrading a per-target gate to a
# per-tool one. A string that is not valid JSON yields no arguments at all, so
# the call falls through to a deny.
#
# `.name` is dropped from the outer object when it holds a TOOL name (proxy
# calls) for the same reason: there it is the operation, not a target, and
# `name` is otherwise an identifying field. A `name` that is not tool-shaped —
# `ha_set_area_or_floor(name: "Kitchen")` — stays a target.
HA_JQ_ARGS='
  def ha_op_name: (.name? // null) | (type == "string") and test("^ha_[a-z0-9_]+$");
  def ha_objs:
    [ (.tool_input | if (type == "object") and ha_op_name then del(.name) else . end),
      (.tool_input.arguments
       | if type == "string" then (fromjson? // {}) else . end) ]
    | map(select(type == "object"));
  # ha_config_set_* / the write proxy wrap the real identity of the artifact —
  # its `alias`, `description` and `id` — inside a `config` object. to_entries
  # on the outer object alone would only ever see the key `config` and miss the
  # slug the approval names, so a legitimate authoring write could never match.
  # Descend ONE level into `config`, still filtering by the key whitelist below:
  # a secret in the blob lives under a non-whitelisted key (token/access_token)
  # and stays opaque, but the identity fields become visible again.
  def ha_pick($re):
    [ ha_objs[] | ., (.config? | select(type == "object")) ]
    | map(to_entries[] | select(.key | test($re)));
'

# Identifier-shaped fields: matched EXACTLY (see ha_target_matches).
HA_ID_RE='^(device_id|entity_id|entry_id|config_entry_id|subentry_id|target|identifier|slug|id|unique_id|area_id|helper_id|automation_id|script_id)$'
# Human-text fields: matched as substrings — the authoring flow puts the
# approved slug inside a generated alias or description.
HA_TEXT_RE='^(alias|name|description|title)$'

# Effective operation: the proxied tool name when present, else the tool's own.
# Only a TOOL-shaped `.name` counts. Taking any `.name` made a direct call
# carrying a name argument classify as an operation called "Kitchen", which
# fails a read check and would block a plain read.
ha_effective_op() {
  local input="$1" tool="$2" inner
  inner=$(echo "$input" | jq -r '(.tool_input.name // empty)
    | select(type == "string" and test("^ha_[a-z0-9_]+$"))' 2>/dev/null)
  echo "${inner:-${tool##*__}}"
}

# The verb-carrying fields (action/mode/operation/service/ws_command), joined.
ha_action_field() {
  echo "$1" | jq -r "$HA_JQ_ARGS"'
    ha_objs
    | map(.action // .mode // .operation // .service // .ws_command // empty)
    | join(" ")' 2>/dev/null
}

# Identifier values, one per line, as leaf scalars: `target` arrives as a bare
# string, a list, or {entity_id: [...]} depending on the tool, and each id in it
# is a target in its own right.
ha_id_scalars() {
  echo "$1" | jq -r "$HA_JQ_ARGS"'
    ha_pick("'"$HA_ID_RE"'")
    | map(.value | [.. | scalars | select(. != null) | tostring])
    | flatten | join("\n")' 2>/dev/null
}

# Human-text values, one per line.
ha_text_values() {
  echo "$1" | jq -r "$HA_JQ_ARGS"'
    ha_pick("'"$HA_TEXT_RE"'") | map(.value | tostring) | flatten | join("\n")' 2>/dev/null
}

# Identifying argument values only — never the whole payload. A token (or a
# target) appearing in a free-text field must not authorize anything. Only the
# whitelisted identity keys are read — one level into `config` too — so the
# config blob itself never reaches the ledger (HA-A10: dashboards carry tokens,
# but under non-whitelisted keys).
ha_id_values() {
  { ha_id_scalars "$1"; ha_text_values "$1"; } | grep -v '^$'
}

# ha_target_matches <input-json> <token> — does the approval name a target of
# THIS call?
#
# Identifier fields match exactly. Home Assistant ids nest by prefix
# (sensor.kitchen_temp is a prefix of sensor.kitchen_temp_battery, and every
# `_battery`/`_linkquality` companion works this way), so a substring test would
# let an approval for one entity authorize its neighbours — silently widening
# every removal the user approved.
ha_target_matches() {
  local input="$1" token="$2"
  [[ -n "$token" ]] || return 1
  ha_id_scalars "$input" | grep -qxF -- "$token" && return 0
  ha_text_values "$input" | grep -qF -- "$token" && return 0
  return 1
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
