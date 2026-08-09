#!/usr/bin/env bash
# Hook test harness: builds an isolated fake HOME + project, feeds JSON stdin
# to each hook script, and asserts on stdout/stderr/exit code.
# Run: bash hooks/tests/run-tests.sh
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS="$HERE/../scripts"
PASS=0; FAIL=0

# --- isolated environment ---------------------------------------------------
SANDBOX=$(mktemp -d)
trap 'rm -rf "$SANDBOX"' EXIT
export HOME="$SANDBOX/home"
export CLAUDE_PROJECT_DIR="$SANDBOX/proj"
mkdir -p "$HOME" "$CLAUDE_PROJECT_DIR/.claude/hass-analysis"/{data,insights,reports,cache,proposals}

FAKE_SECRET="deadbeefsecretpath1234"
cat > "$HOME/.claude.json" <<EOF
{"mcpServers": {"home-assistant": {"type": "stdio", "command": "uvx",
  "args": ["fastmcp-remote", "http://192.0.2.10:9583/${FAKE_SECRET}"]}}}
EOF

SENTINEL="$CLAUDE_PROJECT_DIR/.claude/hass-analysis/.apply"

# --- assertion helpers ------------------------------------------------------
LAST_OUT=""; LAST_ERR=""; LAST_RC=0

run_hook() {  # run_hook <script> <<< stdin-json
  local script="$1"; shift
  local errf="$SANDBOX/err"
  LAST_OUT=$(bash "$SCRIPTS/$script" "$@" 2>"$errf"); LAST_RC=$?
  LAST_ERR=$(cat "$errf")
}

check() {  # check <name> <condition...>
  local name="$1"; shift
  if eval "$@"; then PASS=$((PASS+1)); echo "  ok  $name"
  else FAIL=$((FAIL+1)); echo "FAIL  $name"
    echo "      rc=$LAST_RC out=${LAST_OUT:0:200} err=${LAST_ERR:0:200}"
  fi
}

denied()  { [[ "$LAST_RC" -eq 0 && "$LAST_OUT" == *'"permissionDecision":"deny"'* ]] || [[ "$LAST_RC" -eq 0 && "$LAST_OUT" == *'"permissionDecision": "deny"'* ]]; }
allowed() { [[ "$LAST_RC" -eq 0 && "$LAST_OUT" != *permissionDecision* ]]; }

mcp_call() {  # mcp_call <tool-short-name> <input-json>
  printf '{"tool_name":"mcp__home-assistant__%s","tool_input":%s}' "$1" "$2"
}
bash_call() { printf '{"tool_name":"Bash","tool_input":{"command":%s}}' "$(printf '%s' "$1" | jq -Rs .)"; }

for t in "$HERE"/test-*.sh; do
  echo "== $(basename "$t")"
  . "$t"
done

echo
echo "hooks tests: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
