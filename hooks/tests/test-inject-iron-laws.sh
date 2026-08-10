# Sourced by run-tests.sh — inject-iron-laws.sh cases.
# The SubagentStart hook must always emit valid JSON, and prepend the chosen
# response-language directive when one is cached (set by /hass:init).

CACHE="$CLAUDE_PROJECT_DIR/.claude/hass-analysis/cache/instance.json"

# With a cached language: valid JSON, directive present, laws still there.
echo '{"version":"2026.8","language":"Español"}' > "$CACHE"
run_hook inject-iron-laws.sh <<< ''
check "inject emits valid JSON with language" 'jq -e . <<<"$LAST_OUT" >/dev/null'
check "inject prepends the language directive" '[[ "$LAST_OUT" == *"RESPOND IN Español"* ]]'
check "inject still carries the Iron Laws" '[[ "$LAST_OUT" == *"NO UNAPPROVED MUTATION"* ]]'

# Without a cached language: valid JSON, no directive (English default).
echo '{"version":"2026.8"}' > "$CACHE"
run_hook inject-iron-laws.sh <<< ''
check "inject emits valid JSON without language" 'jq -e . <<<"$LAST_OUT" >/dev/null'
check "inject omits the directive when no language cached" '[[ "$LAST_OUT" != *"RESPOND IN"* ]]'

rm -f "$CACHE"
