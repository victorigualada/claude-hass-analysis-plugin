#!/usr/bin/env bash
# The session ledger (Iron Law HA-A17): append-only JSONL, one line per event
# that changed the instance or the cache.
#
#   .claude/hass-analysis/audit/<YYYYMMDD>-<session_id>.jsonl
#
# Sourced by audit-log.sh (records what happened) and block-instance-writes.sh
# (records what was refused). Appends are single short lines opened O_APPEND,
# which is atomic on POSIX — parallel subagents interleave lines, never
# fragments of one.
#
# HA-A10: the ledger holds identifying arguments only (entity_id, device_id,
# alias, ...) — never a config blob, never a URL. Dashboard and helper payloads
# routinely carry tokens and coordinates; a log that is unsafe to paste into an
# issue is a log nobody reads.

# Strip anything URL-shaped from free text before it reaches the ledger.
ha_audit_scrub() {
  sed -E 's#https?://[^[:space:]"]*#<url-redacted>#g' | tr -d '\000-\010\013\014\016-\037' | head -c 400
}

ha_audit_now() {
  date +%Y-%m-%dT%H:%M:%S%z 2>/dev/null | sed -E 's/([0-9]{2})([0-9]{2})$/\1:\2/'
}

# ha_audit_file <proj> <session> -> path (empty on failure; never fatal)
ha_audit_file() {
  local proj="$1" session="${2:-unknown}" dir existing
  dir="$proj/.claude/hass-analysis/audit"
  mkdir -p "$dir" 2>/dev/null || return 1
  session=$(printf '%s' "$session" | tr -c 'A-Za-z0-9._-' '-' | cut -c1-64)
  existing=$(ls "$dir"/*-"$session".jsonl 2>/dev/null | head -1)
  if [[ -n "$existing" ]]; then
    echo "$existing"
  else
    echo "$dir/$(date +%Y%m%d)-$session.jsonl"
  fi
}

# ha_audit_append <proj> <session> <event> <extra-json-object>
# Never fails the caller: a hook that cannot log must not block the tool call
# it was observing (the gate's own deny path runs after this).
ha_audit_append() {
  local proj="$1" session="$2" event="$3" extra="${4:-{\}}" file line
  command -v jq >/dev/null 2>&1 || return 0
  file=$(ha_audit_file "$proj" "$session") || return 0
  [[ -n "$file" ]] || return 0
  echo "$extra" | jq empty 2>/dev/null || extra='{}'
  line=$(jq -nc \
    --arg ts "$(ha_audit_now)" \
    --arg session "$session" \
    --arg event "$event" \
    --argjson extra "$extra" \
    '{ts: $ts, session: $session, event: $event} + $extra' 2>/dev/null) || return 0
  printf '%s\n' "$line" >> "$file" 2>/dev/null
  return 0
}
