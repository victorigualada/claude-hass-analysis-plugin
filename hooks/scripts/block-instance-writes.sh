#!/usr/bin/env bash
# PreToolUse hook: the read-only-by-default enforcement (Iron Law HA-A1).
#
# - Delete-capable MCP tools: ALWAYS denied. An analysis plugin never deletes.
# - Write-capable MCP tools (ha_call_write_tool, ha_config_set_*): denied
#   UNLESS the .apply approval sentinel exists AND its slug appears in the
#   tool input. On allow, the sentinel is consumed — single-shot, per-approval.
# - Bash: denies write-verb HTTP calls aimed at the HA instance, and any
#   command containing the MCP secret path (Iron Law HA-A10 backstop).
#
# FAIL-OPEN CONTRACT (inherited from block-dangerous-ops.sh): every intentional
# deny goes through emit_block (JSON permissionDecision + exit 0). A non-zero
# exit is always an error, so hooks.json appends `|| exit 0`. Never add a deny
# path that relies on a non-zero exit code.

INPUT=$(cat)
TOOL=$(echo "$INPUT" | jq -r '.tool_name // empty' 2>/dev/null)
[[ -n "$TOOL" ]] || exit 0

proj="${CLAUDE_PROJECT_DIR:-$PWD}"
. "$(dirname "${BASH_SOURCE[0]}")/instance-gate.sh"
hass_gate "$proj" || exit 0

SENTINEL="$proj/.claude/hass-analysis/.apply"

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

# ---------------------------------------------------------------------------
# MCP tools
# ---------------------------------------------------------------------------
if [[ "$TOOL" == mcp__home-assistant__* ]]; then
  short="${TOOL#mcp__home-assistant__}"

  # Deletes and backup restore: no sentinel, no override.
  if [[ "$short" == "ha_call_delete_tool" || "$short" == "ha_manage_backup" ]]; then
    emit_block \
"BLOCKED (HA-A1): hass-analysis never deletes or restores instance data.
Deleting entities/automations/backups is done by the user in the HA UI." \
"The delete/backup tool call was blocked by the hass-analysis plugin — deletes are vetoed unconditionally (Iron Law HA-A1). If something must be removed, tell the user to do it in the Home Assistant UI. Do not retry."
  fi

  # Write-capable tools: the write proxy and every direct ha_config_set_* /
  # ha_set_* / ha_manage_* tool. Reads pass untouched.
  if [[ "$short" == "ha_call_write_tool" || "$short" == ha_config_set_* || "$short" == ha_set_* || "$short" == ha_manage_* ]]; then
    if [[ -f "$SENTINEL" ]]; then
      slug=$(head -c 200 "$SENTINEL" | tr -d '[:space:]')
      input_str=$(echo "$INPUT" | jq -r '.tool_input | tostring' 2>/dev/null)
      if [[ -n "$slug" && "$input_str" == *"$slug"* ]]; then
        rm -f "$SENTINEL"   # single-shot: consumed on first allowed write
        exit 0
      fi
      emit_block \
"BLOCKED (HA-A1): approval sentinel exists but its slug does not match this tool call.
The sentinel authorizes exactly one write for proposal '$slug'." \
"The instance write was blocked: the .apply sentinel's proposal slug was not found in the tool input. Writes are approved per-proposal — include the approved proposal slug (e.g. in the automation alias/description) or re-run the /hass:automate approval flow. Do not bypass."
    fi
    emit_block \
"BLOCKED (HA-A1): hass-analysis is read-only by default.
Instance writes require the /hass:automate approval flow: show the full YAML,
get an explicit user yes, write the .apply sentinel, then call the write tool." \
"The instance write was blocked by the hass-analysis plugin (read-only by default, Iron Law HA-A1). Only /hass:automate may write, and only after the user explicitly approved the shown YAML (which writes the single-shot .claude/hass-analysis/.apply sentinel containing the proposal slug). Do not retry the write without that flow."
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

  # Write-verb HTTP calls aimed at the instance (curl/wget POST/PUT/DELETE to
  # LAN/HA-looking hosts). Read-only GETs are allowed.
  if echo "$COMMAND" | grep -qiE '(^|[;&|]+[[:space:]]*)(curl|wget)[^;|&]*(-X[[:space:]]*(POST|PUT|DELETE|PATCH)|--method[[:space:]]*=?[[:space:]]*(POST|PUT|DELETE|PATCH)|--data|--data-raw|--data-binary|-d[[:space:]]|--post-data)' \
    && echo "$COMMAND" | grep -qiE '192\.168\.|10\.[0-9]+\.|172\.(1[6-9]|2[0-9]|3[01])\.|\.local[:/]|:8123|homeassistant|hassio|supervisor/'; then
    emit_block \
"BLOCKED (HA-A1): direct write-verb HTTP call to the Home Assistant instance.
All instance writes go through the /hass:automate approval flow and MCP tools." \
"The Bash HTTP write to the HA instance was blocked (read-only by default, Iron Law HA-A1). Use the MCP tools via the /hass:automate approval flow instead of raw HTTP. Do not retry."
  fi

  exit 0
fi

exit 0
