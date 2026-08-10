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
HERE="$(dirname "${BASH_SOURCE[0]}")"
. "$HERE/instance-gate.sh"
hass_gate "$proj" || exit 0
. "$HERE/ha-call-classify.sh"
. "$HERE/audit-lib.sh"

SESSION=$(echo "$INPUT" | jq -r '.session_id // "unknown"' 2>/dev/null)
SENTINEL="$proj/.claude/hass-analysis/.apply"
MIN_TOKEN_LEN=6
MAX_SENTINEL_BYTES=200

# A refused mutation belongs in the ledger too: an attempt that never reached
# the instance is still something the user is entitled to see afterwards.
audit_denied() {   # audit_denied <reason-slug>
  local tier=""
  [[ "$TOOL" == mcp__*ha_* || "$TOOL" == mcp__home-assistant__* ]] && tier=$(ha_tier "$INPUT" "$TOOL")
  ha_audit_append "$proj" "$SESSION" "denied" \
    "$(jq -nc --arg tool "$TOOL" --arg reason "$1" --arg tier "$tier" \
        --arg op "$(ha_effective_op "$INPUT" "$TOOL")" \
        --argjson targets "$(ha_id_values "$INPUT" | grep -v '^$' | head -8 | jq -Rn '[inputs | .[0:120]]' 2>/dev/null || echo '[]')" \
        '{tool: $tool, op: $op, targets: $targets, reason: $reason}
         + (if $tier == "" then {} else {tier: $tier} end)')"
}

emit_block() {
  local reason="$1"
  local ctx="$2"
  audit_denied "${3:-blocked}"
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

# Target matching lives in ha-call-classify.sh, shared with the ledger: ids are
# matched exactly, human text by substring, and nothing else is looked at.

approve_or_block() {   # approve_or_block <required_tier> <human_action>
  local need="$1" action="$2"
  if read_sentinel; then
    if [[ "$SENT_TIER" != "$need" ]]; then
      emit_block \
"BLOCKED (HA-A1): the pending approval is a '$SENT_TIER' approval; this is a '$need' action.
Approvals are per-action and never escalate between tiers." \
"The call was blocked: the pending .apply approval belongs to the '$SENT_TIER' tier and this call needs a '$need' approval. Ask the user for THIS action specifically — stating what changes, what is lost and how to undo it — then write the correctly-tiered sentinel. Never reuse an approval across tiers." \
"tier-mismatch"
    fi
    if ha_target_matches "$INPUT" "$SENT_TARGET"; then
      rm -f "$SENTINEL"   # single-shot: consumed by the action it approved
      exit 0
    fi
    emit_block \
"BLOCKED (HA-A1): the approval names a different target ('$SENT_TARGET') than this call.
Targets are matched against identifying arguments, not free text." \
"The call was blocked: the approved target is absent from this call's identifying arguments (device_id, entity_id, entry_id, target, alias, ...). Each target is approved individually — run the approval for THIS target. Do not restate the token in an unrelated field to satisfy the check." \
"target-mismatch"
  fi
  emit_block \
"BLOCKED (HA-A1): $action requires an explicit user approval first.
Show exactly what changes (and for removals: the blast radius and the undo),
get a yes, then write the single-shot sentinel." \
"The call was blocked (Iron Law HA-A1). It IS permitted once the user approves THIS action: /hass:automate authors new automations and helpers, /hass:fix performs remediations including removals. Show the exact change, get an explicit yes, write the sentinel ('<slug>' for a write, 'delete:<target>' for a removal, 'irreversible:<scope>' for a purge or restore), then repeat the call. Do not retry without the approval." \
"no-approval"
}

# ---------------------------------------------------------------------------
# Home Assistant MCP tools
# ---------------------------------------------------------------------------
if [[ "$TOOL" == mcp__*ha_* || "$TOOL" == mcp__home-assistant__* ]]; then
  # Tiering lives in ha-call-classify.sh, shared with the ledger: the gate and
  # the audit log must never disagree about what counts as a mutation.
  case "$(ha_tier "$INPUT" "$TOOL")" in
    read)         exit 0 ;;
    irreversible)
      # Name the specific destruction — "irreversible" alone tells the user nothing.
      if [[ "$(ha_action_field "$INPUT")$(ha_effective_op "$INPUT" "$TOOL")" == *recorder.purge* ]]; then
        approve_or_block irreversible "a recorder purge (permanently destroys recorded history)"
      else
        approve_or_block irreversible "a backup restore (rolls the whole instance back)"
      fi ;;
    destructive)  approve_or_block destructive "a removal" ;;
    *)            approve_or_block write "an instance write" ;;
  esac
fi

# ---------------------------------------------------------------------------
# Sentinel forgery: agents that hold Write/Edit must not mint approvals.
# The approval is written by the main thread with Bash, deliberately.
# ---------------------------------------------------------------------------
if [[ "$TOOL" == "Write" || "$TOOL" == "Edit" || "$TOOL" == "NotebookEdit" ]]; then
  FILE=$(echo "$INPUT" | jq -r '.tool_input.file_path // empty' 2>/dev/null)
  # Absolute, relative and traversal spellings all name the same sentinel.
  # Matching one spelling is matching none.
  if [[ "$FILE" == *".claude/hass-analysis/"*".apply" || "$FILE" == *"/.apply" || "$FILE" == ".apply" ]]; then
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
