#!/usr/bin/env bash
# PostToolUse / PostToolUseFailure hook: append what actually happened to the
# session ledger (Iron Law HA-A17).
#
# Logged: instance mutations (every HA MCP call the gate does not classify as
# a read), approvals minted, and updates to the cache artifacts. Reads are not
# logged — an audit trail of everything is an audit trail of nothing.
#
# It runs AFTER the call, on purpose (HA-A16): a PreToolUse record would log
# intentions, including the ones that failed. The ledger records outcomes, and
# for cache files it measures the file on disk rather than trusting the command
# that claimed to write it.

INPUT=$(cat)
command -v jq >/dev/null 2>&1 || exit 0
TOOL=$(echo "$INPUT" | jq -r '.tool_name // empty' 2>/dev/null)
[[ -n "$TOOL" ]] || exit 0

proj="${CLAUDE_PROJECT_DIR:-$PWD}"
HERE="$(dirname "${BASH_SOURCE[0]}")"
. "$HERE/instance-gate.sh"
hass_gate "$proj" || exit 0
. "$HERE/ha-call-classify.sh"
. "$HERE/audit-lib.sh"

SESSION=$(echo "$INPUT" | jq -r '.session_id // "unknown"' 2>/dev/null)
EVENT_NAME=$(echo "$INPUT" | jq -r '.hook_event_name // empty' 2>/dev/null)
ERRTEXT=$(echo "$INPUT" | jq -r '(.error // empty) | tostring' 2>/dev/null | ha_audit_scrub)

# A call the gate refused already produced a `denied` record in PreToolUse;
# its failure echo would double-count the same event.
if echo "$ERRTEXT" | grep -qiE 'BLOCKED \(HA-A|permissionDecision'; then
  exit 0
fi

RESULT="ok"
if [[ "$EVENT_NAME" == "PostToolUseFailure" || -n "$ERRTEXT" ]]; then
  RESULT="error"
elif [[ $(echo "$INPUT" | jq -r '.tool_response.isError // .tool_response.is_error // false' 2>/dev/null) == "true" ]]; then
  RESULT="error"
  ERRTEXT=$(echo "$INPUT" | jq -r '.tool_response | tostring' 2>/dev/null | ha_audit_scrub)
fi

# Facts measured from the artifact, not claimed by the writer.
cache_facts() {   # cache_facts <path> -> JSON object
  local path="$1" bytes="" facts='{}'
  if [[ -f "$path" ]]; then
    bytes=$(wc -c < "$path" 2>/dev/null | tr -d ' ')
    facts=$(jq -nc --arg b "${bytes:-0}" '{bytes: ($b | tonumber)}' 2>/dev/null || echo '{}')
    if [[ "$(basename "$path")" == "topology.json" ]]; then
      local extra
      extra=$(jq -c '{
        built: (.built // null),
        areas: ((.areas // {}) | length),
        entities: (.counts.entities // ((.areas // {}) | [.[] | (.entities // []) | length] | add) // 0),
        partial: (.partial // false)
      }' "$path" 2>/dev/null)
      [[ -n "$extra" ]] && facts=$(jq -nc --argjson a "$facts" --argjson b "$extra" '$a + $b' 2>/dev/null || echo "$facts")
    fi
  else
    facts='{"bytes":0,"removed":true}'
  fi
  echo "$facts"
}

log_cache() {   # log_cache <path> <tool>
  local path="$1" tool="$2" rel facts
  rel="${path#"$proj"/}"
  facts=$(cache_facts "$path")
  ha_audit_append "$proj" "$SESSION" "cache_write" \
    "$(jq -nc --arg tool "$tool" --arg path "$rel" --arg result "$RESULT" \
        --arg note "$ERRTEXT" --argjson facts "$facts" \
        '{tool: $tool, path: $path, result: $result} + $facts
         + (if $note == "" then {} else {note: $note} end)')"
}

# ---------------------------------------------------------------------------
# Home Assistant MCP calls — everything the gate does not call a read
# ---------------------------------------------------------------------------
if [[ "$TOOL" == mcp__*ha_* || "$TOOL" == mcp__home-assistant__* ]]; then
  TIER=$(ha_tier "$INPUT" "$TOOL")
  [[ "$TIER" == "read" ]] && exit 0

  OP=$(ha_effective_op "$INPUT" "$TOOL")
  ACTION=$(ha_action_field "$INPUT")
  TARGETS=$(ha_id_values "$INPUT" | grep -v '^$' | head -8 | jq -Rn '[inputs | .[0:120]]' 2>/dev/null || echo '[]')

  ha_audit_append "$proj" "$SESSION" "instance_write" \
    "$(jq -nc --arg tool "$TOOL" --arg op "$OP" --arg tier "$TIER" \
        --arg action "$ACTION" --arg result "$RESULT" --arg note "$ERRTEXT" \
        --argjson targets "$TARGETS" \
        '{tool: $tool, op: $op, tier: $tier, targets: $targets, result: $result}
         + (if $action == "" then {} else {action: $action} end)
         + (if $note == "" then {} else {note: $note} end)')"
  exit 0
fi

# ---------------------------------------------------------------------------
# Editor writes into the cache
# ---------------------------------------------------------------------------
if [[ "$TOOL" == "Write" || "$TOOL" == "Edit" || "$TOOL" == "NotebookEdit" ]]; then
  FILE=$(echo "$INPUT" | jq -r '.tool_input.file_path // empty' 2>/dev/null)
  [[ -n "$FILE" ]] || exit 0
  case "$FILE" in
    */.claude/hass-analysis/cache/registry/*) exit 0 ;;   # worker scratch — see HA-A17
    */.claude/hass-analysis/cache/*) log_cache "$FILE" "$TOOL" ;;
  esac
  exit 0
fi

# ---------------------------------------------------------------------------
# Bash: sentinel mints, and cache files that actually changed
# ---------------------------------------------------------------------------
if [[ "$TOOL" == "Bash" ]]; then
  COMMAND=$(echo "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null)
  [[ -n "$COMMAND" ]] || exit 0

  # Approval minted: record the token that was granted, so the write that
  # follows it in the ledger can be read against what the user said yes to.
  if [[ "$COMMAND" == *".claude/hass-analysis/.apply"* ]] \
     && echo "$COMMAND" | grep -qE '(>|>>|tee)' ; then
    SENT="$proj/.claude/hass-analysis/.apply"
    if [[ -f "$SENT" ]]; then
      RAW=$(head -1 "$SENT" 2>/dev/null | cut -c1-80)
      case "$RAW" in
        delete:*)       TIER=destructive ;;
        irreversible:*) TIER=irreversible ;;
        *)              TIER=write ;;
      esac
      ha_audit_append "$proj" "$SESSION" "approval" \
        "$(jq -nc --arg token "$RAW" --arg tier "$TIER" '{tier: $tier, token: $token}')"
    fi
    exit 0
  fi

  # Cache paths named by the command. Whether one was WRITTEN is measured on
  # disk (mtime inside the call's own window), never inferred from the verbs
  # in the command line — `jq cache/topology.json > /tmp/x` mentions both a
  # cache file and a redirect and writes neither.
  echo "$COMMAND" | grep -oE "[^[:space:]\"';|)]*\.claude/hass-analysis/cache/[^[:space:]\"';|)]*" 2>/dev/null \
    | grep -v '/cache/registry/' | sort -u | head -5 | while read -r p; do
      [[ -n "$p" ]] || continue
      [[ "$p" = /* ]] || p="$proj/${p#./}"
      if [[ -f "$p" ]]; then
        [[ -n $(find "$p" -mmin -2 2>/dev/null) ]] && log_cache "$p" "Bash"
      elif echo "$COMMAND" | grep -qE '\brm\b|\bmv\b'; then
        log_cache "$p" "Bash"
      fi
    done
  exit 0
fi

exit 0
