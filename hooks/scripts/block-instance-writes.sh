#!/usr/bin/env bash
# PreToolUse hook: the approval gate for every Home Assistant mutation
# (Iron Law HA-A1).
#
# Model: READS are allowlisted and free. Everything else needs a single-shot
# approval sentinel whose token names the tier AND the exact target, so an
# approval can only ever authorize the one action the user said yes to:
#
#   write         <slug>                 reversible changes (config set, disable,
#                                        hide, reload, service call, restart)
#   destructive   delete:<target>        removals (device, entity, config entry,
#                                        automation) — undone by re-adding
#   irreversible  irreversible:<scope>   recorder purge, backup restore — no undo
#
# Tiering uses the EFFECTIVE operation: proxy tools carry the real tool name in
# tool_input.name, so a write approval cannot smuggle a removal through
# ha_call_write_tool. The token is matched against identifying argument fields
# only, never the whole payload, so a token mentioned in a comment field
# authorizes nothing.
#
# FAIL-OPEN CONTRACT: every intentional deny goes through emit_block (JSON
# permissionDecision + exit 0). A non-zero exit is always an error, so
# hooks.json appends `|| exit 0`. Never add a deny path that relies on a
# non-zero exit code.

INPUT=$(cat)
TOOL=$(echo "$INPUT" | jq -r '.tool_name // empty' 2>/dev/null)
[[ -n "$TOOL" ]] || exit 0

proj="${CLAUDE_PROJECT_DIR:-$PWD}"
. "$(dirname "${BASH_SOURCE[0]}")/instance-gate.sh"
hass_gate "$proj" || exit 0

SENTINEL="$proj/.claude/hass-analysis/.apply"
MIN_TOKEN_LEN=6
MAX_SENTINEL_BYTES=200

emit_block() {
  local reason="$1"
  local ctx="$2"
  jq -nc \
    --arg reason "$reason" \
    --arg ctx "$ctx" \
    '{
      hookSpecificOutput: {
        hookEventName: "PreToolUse",
        permissionDecision: "deny",
        permissionDecisionReason: $reason,
        additionalContext: $ctx
      }
    }'
  exit 0
}

# --- sentinel ---------------------------------------------------------------
# Reads the sentinel into SENT_TIER + SENT_TARGET. A malformed, oversized or
# expired sentinel is destroyed rather than interpreted: an approval whose
# meaning is unclear is not an approval.
SENT_TIER=""; SENT_TARGET=""
read_sentinel() {
  [[ -f "$SENTINEL" ]] || return 1
  if [[ $(wc -c < "$SENTINEL" 2>/dev/null || echo 0) -gt $MAX_SENTINEL_BYTES ]]; then
    rm -f "$SENTINEL"; return 1
  fi
  if [[ -n $(find "$SENTINEL" -mmin +10 2>/dev/null) ]]; then
    rm -f "$SENTINEL"; return 1
  fi
  local raw
  raw=$(head -1 "$SENTINEL" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
  case "$raw" in
    delete:*)       SENT_TIER="destructive"; SENT_TARGET="${raw#delete:}" ;;
    irreversible:*) SENT_TIER="irreversible"; SENT_TARGET="${raw#irreversible:}" ;;
    *)              SENT_TIER="write";        SENT_TARGET="$raw" ;;
  esac
  if [[ ${#SENT_TARGET} -lt $MIN_TOKEN_LEN ]]; then
    rm -f "$SENTINEL"; SENT_TIER=""; SENT_TARGET=""; return 1
  fi
  return 0
}

# Identifying argument values only — a token appearing in a free-text field
# (comment, message, note) must not authorize anything.
id_values() {
  echo "$INPUT" | jq -r '
    [ .tool_input, (.tool_input.arguments // {}) ]
    | map(select(type == "object"))
    | map(to_entries[] | select(.key | test(
        "^(device_id|entity_id|entry_id|config_entry_id|subentry_id|target|identifier|slug|id|unique_id|alias|name|description|area_id|helper_id|automation_id|title)$"
      )) | .value | tostring)
    | flatten | join("\n")' 2>/dev/null
}

approve_or_block() {   # approve_or_block <required_tier> <human_action>
  local need="$1" action="$2"
  if read_sentinel; then
    if [[ "$SENT_TIER" != "$need" ]]; then
      emit_block \
"BLOCKED (HA-A1): the pending approval is a '$SENT_TIER' approval; this is a '$need' action.
Approvals are per-action and never escalate between tiers." \
"The call was blocked: the pending .apply approval belongs to the '$SENT_TIER' tier and this call needs a '$need' approval. Ask the user for THIS action specifically — stating what changes, what is lost and how to undo it — then write the correctly-tiered sentinel. Never reuse an approval across tiers."
    fi
    if [[ -n "$SENT_TARGET" ]] && id_values | grep -qF -- "$SENT_TARGET"; then
      rm -f "$SENTINEL"   # single-shot: consumed by the action it approved
      exit 0
    fi
    emit_block \
"BLOCKED (HA-A1): the approval names a different target ('$SENT_TARGET') than this call.
Targets are matched against identifying arguments, not free text." \
"The call was blocked: the approved target is absent from this call's identifying arguments (device_id, entity_id, entry_id, target, alias, ...). Each target is approved individually — run the approval for THIS target. Do not restate the token in an unrelated field to satisfy the check."
  fi
  emit_block \
"BLOCKED (HA-A1): $action requires an explicit user approval first.
Show exactly what changes (and for removals: the blast radius and the undo),
get a yes, then write the single-shot sentinel." \
"The call was blocked (Iron Law HA-A1). It IS permitted once the user approves THIS action: /hass:automate authors new automations and helpers, /hass:fix performs remediations including removals. Show the exact change, get an explicit yes, write the sentinel ('<slug>' for a write, 'delete:<target>' for a removal, 'irreversible:<scope>' for a purge or restore), then repeat the call. Do not retry without the approval."
}

# ---------------------------------------------------------------------------
# Home Assistant MCP tools
# ---------------------------------------------------------------------------
if [[ "$TOOL" == mcp__*ha_* || "$TOOL" == mcp__home-assistant__* ]]; then
  short="${TOOL##*__}"
  # Effective operation: proxies name the real tool in tool_input.name.
  inner=$(echo "$INPUT" | jq -r '.tool_input.name // empty' 2>/dev/null)
  op="${inner:-$short}"
  action_field=$(echo "$INPUT" | jq -r '
    [ .tool_input, (.tool_input.arguments // {}) ]
    | map(select(type == "object"))
    | map(.action // .mode // .operation // .service // .ws_command // empty)
    | join(" ")' 2>/dev/null)

  is_read() {   # a call is a read only if BOTH the outer tool and the
                # effective op are reads
    [[ "$1" =~ ^(ha_get_|ha_config_get_|ha_list_|ha_search$|ha_search_tools$|ha_eval_template$|ha_call_read_tool$|ha_get_skill_guide$) ]]
  }

  if is_read "$short" && is_read "$op"; then
    exit 0
  fi

  # --- irreversible ---------------------------------------------------------
  if [[ "$action_field" == *recorder.purge* || "$op" == *recorder.purge* ]]; then
    approve_or_block irreversible "a recorder purge (permanently destroys recorded history)"
  fi
  if [[ "$op" == *backup* && "$action_field" == *restore* ]]; then
    approve_or_block irreversible "a backup restore (rolls the whole instance back)"
  fi

  # --- destructive ----------------------------------------------------------
  if [[ "$op" == ha_remove_* || "$op" == ha_config_remove_* || "$op" == ha_delete_* \
        || "$op" == "ha_call_delete_tool" \
        || ( "$op" == ha_manage_* && "$action_field" =~ (delete|remove) ) ]]; then
    approve_or_block destructive "a removal"
  fi

  # --- write (default for anything not allowlisted as a read) ---------------
  approve_or_block write "an instance write"
fi

# ---------------------------------------------------------------------------
# Sentinel forgery: agents that hold Write/Edit must not mint approvals.
# The approval is written by the main thread with Bash, deliberately.
# ---------------------------------------------------------------------------
if [[ "$TOOL" == "Write" || "$TOOL" == "Edit" || "$TOOL" == "NotebookEdit" ]]; then
  FILE=$(echo "$INPUT" | jq -r '.tool_input.file_path // empty' 2>/dev/null)
  if [[ "$FILE" == */.claude/hass-analysis/.apply ]]; then
    emit_block \
"BLOCKED (HA-A1): the approval sentinel is not an editable file.
It is written by the approval flow after the user says yes." \
"Writing the .apply sentinel with an editor tool was blocked. The sentinel represents a user decision, not content: it is created by the approval flow in the main thread once the user has approved a specific action. Subagents never create it."
  fi
  exit 0
fi

# ---------------------------------------------------------------------------
# Bash
# ---------------------------------------------------------------------------
if [[ "$TOOL" == "Bash" ]]; then
  COMMAND=$(echo "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null)
  [[ -n "$COMMAND" ]] || exit 0

  # HA-A10 backstop: any command containing the MCP secret path segment.
  # The secret is compared, never echoed.
  if command -v jq >/dev/null 2>&1 && [[ -f "$HOME/.claude.json" ]]; then
    secret_path=$(jq -r '.mcpServers["home-assistant"] as $s
      | ($s.url // ($s.args // [] | map(select(startswith("http"))) | .[0]) // empty)' \
      "$HOME/.claude.json" 2>/dev/null | sed -E 's#^https?://[^/]+/##')
    if [[ -n "$secret_path" && "$secret_path" != http* && ${#secret_path} -ge 8 && "$COMMAND" == *"$secret_path"* ]]; then
      emit_block \
"BLOCKED (HA-A10): this command contains the ha-mcp secret URL path.
The MCP secret must never appear in shell commands, files, or output." \
"The Bash call was blocked because it embedded the ha-mcp server's secret URL path (Iron Law HA-A10). All instance access goes through the MCP tools, which hold the credential server-side. Do not place the URL in commands or files."
    fi
  fi

  # HTTP writes aimed at the instance bypass the approval flow entirely.
  # Read-only GETs stay allowed.
  if echo "$COMMAND" | grep -qiE '(^|[;&|]+[[:space:]]*)(curl|wget|http|httpie|xh)[^;|&]*(-X[[:space:]]*(POST|PUT|DELETE|PATCH)|--method[[:space:]]*=?[[:space:]]*(POST|PUT|DELETE|PATCH)|--data|--data-raw|--data-binary|--json|--form|--upload-file|-F[[:space:]]|-T[[:space:]]|-d[[:space:]'"'"'"]|--post-data)' \
    && echo "$COMMAND" | grep -qiE '192\.168\.|10\.[0-9]+\.|172\.(1[6-9]|2[0-9]|3[01])\.|127\.0\.0\.1|localhost|\[::1\]|\.local[:/]|:8123|homeassistant|hassio|supervisor/|\.ui\.nabu\.casa'; then
    emit_block \
"BLOCKED (HA-A1): direct HTTP write to the Home Assistant instance.
Instance changes go through the MCP tools and the approval flow, which record
what was approved and verify the result." \
"The Bash HTTP write to the HA instance was blocked (Iron Law HA-A1). Raw HTTP bypasses the approval sentinel, the blast-radius check and the readback. Use the MCP tools via /hass:fix or /hass:automate instead. Do not retry."
  fi

  exit 0
fi

exit 0
