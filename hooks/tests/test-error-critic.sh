# Sourced by run-tests.sh — error-critic.sh cases: input-shaped MCP errors
# must never produce an "instance unreachable" diagnosis.

EC_RUN="ec-$$-$RANDOM"
ec_call() {  # ec_call <tool> <session-suffix> <error-json-string>
  printf '{"tool_name":"%s","session_id":"%s-%s","error":%s}' \
    "$1" "$EC_RUN" "$2" "$(printf '%s' "$3" | jq -Rs .)"
}

# Template error 3x → mcp-input recovery, NOT offline.
for i in 1 2 3; do
  run_hook error-critic.sh <<< "$(ec_call mcp__home-assistant__ha_call_read_tool tmpl 'SERVICE_CALL_FAILED: Command failed: {} - Check template syntax')"
done
check "3x template error => input recovery" '[[ "$LAST_OUT" == *state_attr* ]]'
check "3x template error => no unreachable diagnosis" '[[ "$LAST_OUT" != *unreachable* && "$LAST_OUT" != *"fall back to existing datasets"* ]]'

# Generic/connection error 3x → verify-first offline guidance.
for i in 1 2 3; do
  run_hook error-critic.sh <<< "$(ec_call mcp__home-assistant__ha_search conn 'connection refused: fetch failed')"
done
check "3x connection error => verify-first guidance" '[[ "$LAST_OUT" == *ha_get_overview* ]]'

# Template and connection failures track SEPARATE counters.
run_hook error-critic.sh <<< "$(ec_call mcp__home-assistant__ha_call_read_tool mix 'Check template syntax')"
run_hook error-critic.sh <<< "$(ec_call mcp__home-assistant__ha_call_read_tool mix 'connection refused')"
run_hook error-critic.sh <<< "$(ec_call mcp__home-assistant__ha_call_read_tool mix 'Check template syntax')"
check "mixed errors do not cross-trip counters" '[[ "$LAST_OUT" != *"Third consecutive"* ]]'

# First failure: silent.
run_hook error-critic.sh <<< "$(ec_call mcp__home-assistant__ha_search single 'connection refused')"
check "first failure silent" '[[ -z "$LAST_OUT" ]]'
