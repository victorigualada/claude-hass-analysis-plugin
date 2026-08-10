#!/usr/bin/env bash
# The incident stream: append-only JSONL, one line per thing that went wrong
# with the PLUGIN — not with the instance.
#
#   .claude/hass-analysis/incidents/<YYYYMMDD>-<session_id>.jsonl
#
# The ledger (audit-lib.sh) answers "what did you change on my instance".
# This answers a different question with a different consumer: where did the
# plugin itself behave badly, so /hass:postmortem can turn the evidence into a
# defect report against the plugin's own source.
#
# Written by hooks, never by the agent (HA-A16): a component's account of its
# own failure is not evidence about that failure. The interesting incidents are
# precisely the ones the agent did not notice — a correction it read as a new
# request, a retry loop it experienced as progress.
#
# HA-A10 applies unchanged: scrubbed of URLs and secret-shaped tokens, capped,
# safe to paste into an issue. That matters more here than in the ledger — the
# report generated from these lines is meant to leave the machine.

# Strip URLs and secret-shaped tokens from free text, then cap it. User prompts
# reach this function, so the cap is a privacy control as much as a size one.
ha_incident_scrub() {
  # No \b anywhere: BSD sed (macOS) does not implement it and fails OPEN,
  # substituting nothing while looking like a working redaction.
  sed -E \
    -e 's#https?://[^[:space:]"]*#<url-redacted>#g' \
    -e 's#[A-Fa-f0-9]{32,}#<token-redacted>#g' \
    -e 's#(ey[A-Za-z0-9_-]{16,}|sk-[A-Za-z0-9_-]{12,})#<token-redacted>#g' \
    | tr -d '\000-\010\013\014\016-\037' | head -c 400
}

ha_incident_now() {
  date +%Y-%m-%dT%H:%M:%S%z 2>/dev/null | sed -E 's/([0-9]{2})([0-9]{2})$/\1:\2/'
}

# ha_incident_file <proj> <session> -> path (empty on failure; never fatal)
ha_incident_file() {
  local proj="$1" session="${2:-unknown}" dir existing
  dir="$proj/.claude/hass-analysis/incidents"
  mkdir -p "$dir" 2>/dev/null || return 1
  session=$(printf '%s' "$session" | tr -c 'A-Za-z0-9._-' '-' | cut -c1-64)
  existing=$(ls "$dir"/*-"$session".jsonl 2>/dev/null | head -1)
  if [[ -n "$existing" ]]; then
    echo "$existing"
  else
    echo "$dir/$(date +%Y%m%d)-$session.jsonl"
  fi
}

# The same failure key error-critic.sh strikes on, so the two streams join on
# it: `retry_loop` says how often a class recurred, `tool_failure` says what it
# actually was each time.
# ha_incident_key <hook-json> <tool> -> key
ha_incident_key() {
  local input="$1" tool="$2" errtext cmd key
  if [[ "$tool" == mcp__home-assistant__* ]]; then
    errtext=$(echo "$input" | jq -r '(.error // .tool_response // {}) | tostring' 2>/dev/null | head -c 500)
    if echo "$errtext" | grep -qiE 'BLOCKED \(HA-A|permissionDecision|approval'; then
      echo "approval"
    elif echo "$errtext" | grep -qiE 'SERVICE_CALL_FAILED|template|jinja|invalid.*(argument|param)|VALIDATION_FAILED|schema'; then
      echo "mcp-input"
    else
      echo "mcp"
    fi
    return 0
  fi
  cmd=$(echo "$input" | jq -r '.tool_input.command // empty' 2>/dev/null)
  # The script before the runner: `uv run scripts/correlate.py` is a correlate
  # failure, and keying it on `uv` buries every analysis script under one
  # counter whose recovery advice is about installing uv.
  key=$(echo "$cmd" | grep -oE '(correlate|event_window|data_quality|render_charts|fixture_export|validate_dataset|merge_topology)\.py' | head -1)
  [[ -z "$key" ]] && key=$(echo "$cmd" | grep -oE '(pytest|uv)' | head -1)
  echo "${key:-bash}"
}

# ha_incident_append <proj> <session> <kind> <extra-json-object>
# Never fails the caller. Capped per session: a loop that fires a thousand
# identical failures is one defect, and a file nobody can read is no evidence.
ha_incident_append() {
  local proj="$1" session="$2" kind="$3" extra="${4:-{\}}" file line lines
  command -v jq >/dev/null 2>&1 || return 0
  file=$(ha_incident_file "$proj" "$session") || return 0
  [[ -n "$file" ]] || return 0
  if [[ -f "$file" ]]; then
    lines=$(wc -l < "$file" 2>/dev/null | tr -d ' ')
    [[ "${lines:-0}" -ge 500 ]] && return 0
  fi
  echo "$extra" | jq empty 2>/dev/null || extra='{}'
  line=$(jq -nc \
    --arg ts "$(ha_incident_now)" \
    --arg session "$session" \
    --arg kind "$kind" \
    --argjson extra "$extra" \
    '{ts: $ts, session: $session, kind: $kind} + $extra' 2>/dev/null) || return 0
  printf '%s\n' "$line" >> "$file" 2>/dev/null
  return 0
}
