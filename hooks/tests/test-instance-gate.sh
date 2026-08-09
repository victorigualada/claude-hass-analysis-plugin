# Sourced by run-tests.sh — instance-gate.sh cases.

# Banner runs when MCP configured; must never print the secret; prints host at most.
run_hook instance-gate.sh <<< ''
check "banner emitted when configured" '[[ "$LAST_RC" -eq 0 && "$LAST_OUT" == *"hass-analysis"* ]]'
check "banner does not leak the secret" '[[ "$LAST_OUT" != *"$FAKE_SECRET"* && "$LAST_ERR" != *"$FAKE_SECRET"* ]]'

# Gate as sourced function: passes here, fails in a clean env.
( . "$SCRIPTS/instance-gate.sh"; hass_gate "$CLAUDE_PROJECT_DIR" )
check "hass_gate passes with MCP configured" '[[ $? -eq 0 ]]'

OLD_HOME="$HOME"; export HOME="$SANDBOX/nohome"; mkdir -p "$HOME"
( . "$SCRIPTS/instance-gate.sh"; hass_gate "$SANDBOX/emptyproj" )
rc=$?
check "hass_gate fails without MCP config or project state" '[[ '"$rc"' -ne 0 ]]'

# Banner silent when gate fails.
OLD_PROJ="$CLAUDE_PROJECT_DIR"; export CLAUDE_PROJECT_DIR="$SANDBOX/emptyproj"; mkdir -p "$CLAUDE_PROJECT_DIR"
run_hook instance-gate.sh <<< ''
check "banner silent outside HA projects" '[[ -z "$LAST_OUT" ]]'
export CLAUDE_PROJECT_DIR="$OLD_PROJ"; export HOME="$OLD_HOME"

# Project-state-only gate (no MCP config) passes.
export HOME="$SANDBOX/nohome2"; mkdir -p "$HOME"
( . "$SCRIPTS/instance-gate.sh"; hass_gate "$CLAUDE_PROJECT_DIR" )
rc=$?
check "hass_gate passes on project state alone" '[[ '"$rc"' -eq 0 ]]'
export HOME="$OLD_HOME"
