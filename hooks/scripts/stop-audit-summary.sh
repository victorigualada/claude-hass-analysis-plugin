#!/usr/bin/env bash
# Stop hook: if this session changed anything, say what and where the ledger is
# (Iron Law HA-A17). Silent when the session only read.

proj="${CLAUDE_PROJECT_DIR:-$PWD}"
HERE="$(dirname "${BASH_SOURCE[0]}")"
. "$HERE/instance-gate.sh"
hass_gate "$proj" || exit 0
command -v jq >/dev/null 2>&1 || exit 0
. "$HERE/audit-lib.sh"

INPUT=$(cat 2>/dev/null)
SESSION=$(echo "$INPUT" | jq -r '.session_id // "unknown"' 2>/dev/null)
FILE=$(ha_audit_file "$proj" "$SESSION")
[[ -n "$FILE" && -s "$FILE" ]] || exit 0

read -r writes destructive irreversible cache denied < <(
  jq -rs '[
    ([.[] | select(.event == "instance_write")] | length),
    ([.[] | select(.event == "instance_write" and .tier == "destructive")] | length),
    ([.[] | select(.event == "instance_write" and .tier == "irreversible")] | length),
    ([.[] | select(.event == "cache_write")] | length),
    ([.[] | select(.event == "denied")] | length)
  ] | @tsv' "$FILE" 2>/dev/null
)
writes=${writes:-0}; cache=${cache:-0}; denied=${denied:-0}
[[ "$writes" -eq 0 && "$cache" -eq 0 && "$denied" -eq 0 ]] && exit 0

parts="$writes instance write(s)"
[[ "${destructive:-0}" -gt 0 ]] && parts="$parts (${destructive} removal(s))"
[[ "${irreversible:-0}" -gt 0 ]] && parts="$parts (${irreversible} irreversible)"
parts="$parts · $cache cache update(s)"
[[ "$denied" -gt 0 ]] && parts="$parts · $denied blocked attempt(s)"

echo "hass-analysis ledger: $parts — ${FILE#"$proj"/}"
exit 0
