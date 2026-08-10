#!/usr/bin/env bash
# PostToolUseFailure hook: 3-strike error critic. Tracks consecutive failures
# per failure key; on the 3rd, injects a structured recovery instead of letting
# the loop continue.

proj="${CLAUDE_PROJECT_DIR:-$PWD}"
. "$(dirname "${BASH_SOURCE[0]}")/instance-gate.sh"
hass_gate "$proj" || exit 0

INPUT=$(cat)
TOOL=$(echo "$INPUT" | jq -r '.tool_name // empty' 2>/dev/null)
[[ -n "$TOOL" ]] || exit 0

SESSION=$(echo "$INPUT" | jq -r '.session_id // "default"' 2>/dev/null)
DIR="/tmp/.claude-hass-failures/${SESSION}"
mkdir -p "$DIR" 2>/dev/null || exit 0

if [[ "$TOOL" == mcp__home-assistant__* ]]; then
  # Tool-INPUT errors (template syntax, bad arguments) are NOT connectivity
  # failures — three of them must not produce an "instance offline" diagnosis.
  ERRTEXT=$(echo "$INPUT" | jq -r '(.error // .tool_response // {}) | tostring' 2>/dev/null | head -c 500)
  if echo "$ERRTEXT" | grep -qiE 'BLOCKED \(HA-A|permissionDecision|approval'; then
    KEY="approval"
  elif echo "$ERRTEXT" | grep -qiE 'SERVICE_CALL_FAILED|template|jinja|invalid.*(argument|param)|VALIDATION_FAILED|schema'; then
    KEY="mcp-input"
  else
    KEY="mcp"
  fi
else
  CMD=$(echo "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null)
  KEY=$(echo "$CMD" | grep -oE '(pytest|uv|correlate\.py|event_window\.py|data_quality\.py|render_charts\.py|fixture_export\.py)' | head -1)
  KEY="${KEY:-bash}"
fi

COUNT_FILE="$DIR/$KEY"
COUNT=$(($(cat "$COUNT_FILE" 2>/dev/null || echo 0) + 1))
echo "$COUNT" > "$COUNT_FILE"

emit() {
  jq -nc --arg ctx "$1" \
    '{hookSpecificOutput: {hookEventName: "PostToolUseFailure", additionalContext: $ctx}}'
  exit 0
}

if [[ "$COUNT" -eq 2 ]]; then
  emit "Second consecutive '$KEY' failure. Before retrying: read the error literally and change something — do not repeat the identical call."
fi

if [[ "$COUNT" -ge 3 ]]; then
  case "$KEY" in
    approval)
      emit "Third consecutive approval block — this is a POLICY decision, not a failure, and retrying the same call will never succeed. The action needs the user's yes for THIS action, in the right tier: a write takes a plain-slug sentinel, a removal takes 'delete:<target>', a purge or restore takes 'irreversible:<scope>', and approvals never cross tiers. Run the /hass:fix (remediation) or /hass:automate (new artifact) flow: show the exact change, ask, write the sentinel, then call once. If the user already said yes, the token likely does not match this call's identifying arguments — check the target."
      ;;
    mcp-input)
      emit "Third consecutive HA MCP failure with an INPUT-shaped error (template syntax / bad arguments) — this is NOT the instance being offline. Recovery: (1) if a template is involved, replace attribute-style access (s.attributes.x — raises on missing attrs) with state_attr(eid,'x') or ''; (2) bisect: test connectivity+functions with a trivial render ({{ states.light | list | count }}), then your loop with a plain body, then with the attr body; (3) whole-instance loops truncate — chunk per domain. Do not conclude the instance is down without ha_get_overview(fields=[\"system_info\"]) saying so."
      ;;
    mcp)
      emit "Third consecutive Home Assistant MCP failure. Before concluding anything: verify with ONE ha_get_overview(detail_level=\"minimal\", fields=[\"system_info\"]) call — state RUNNING means the instance is UP and the failures are your inputs or concurrent-call bursts (only ONE agent may talk to ha-mcp at a time). If it truly does not respond: (1) tell the user the instance seems unreachable; (2) fall back to existing datasets under .claude/hass-analysis/data/ or a fixture export; (3) analysis of already-fetched data works offline. Do not loop on MCP calls."
      ;;
    uv|pytest)
      emit "Third consecutive '$KEY' failure. Recovery checklist: (1) is uv installed? (uv --version; install: curl -LsSf https://astral.sh/uv/install.sh | sh); (2) run from the plugin/project root so pyproject or PEP 723 headers resolve; (3) read the FIRST error line, not the last; (4) if a dependency download failed, the network may be the problem — say so instead of retrying."
      ;;
    *.py|correlate.py|event_window.py|data_quality.py|render_charts.py|fixture_export.py)
      emit "Third consecutive analysis-script failure. Recovery: (1) rerun with --help and check flags; (2) validate the dataset: does manifest.json exist, contract==1, tz-aware timestamps (naive ones are rejected by design, HA-A8)? (3) exit 3 from event_window means insufficient anchor events — that is a RESULT, report it, do not retry; (4) check the results dir is writable."
      ;;
    *)
      emit "Third consecutive '$KEY' failure. Stop retrying the same approach: re-read the error, state your hypothesis for the cause, and change the approach or report the blocker to the user."
      ;;
  esac
fi

exit 0
