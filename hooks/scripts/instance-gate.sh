#!/usr/bin/env bash
# Shared Home Assistant *analysis* project gate.
#
# Two roles:
#   1. Sourced by every other hook script as the cross-project bleed guard:
#        . "$(dirname "${BASH_SOURCE[0]}")/instance-gate.sh"
#        hass_gate || exit 0
#   2. Executed directly as the SessionStart hook: prints an instance banner
#      (silent when the gate fails).
#
# Gate passes when either:
#   a) a `home-assistant` MCP server is configured (~/.claude.json mcpServers,
#      or a project .mcp.json), or
#   b) the project already has `.claude/hass-analysis/` state.
#
# IRON LAW HA-A10: the ha-mcp server URL embeds a bearer-equivalent secret
# path. This script performs EXISTENCE checks only and prints at most the
# host. Never echo the URL, never pass it to another command's argv.

_hass_mcp_configured() {
  local proj="${1:-${CLAUDE_PROJECT_DIR:-$PWD}}"
  if command -v jq >/dev/null 2>&1; then
    if [ -f "$HOME/.claude.json" ] && \
       jq -e '.mcpServers["home-assistant"] // empty' "$HOME/.claude.json" >/dev/null 2>&1; then
      return 0
    fi
    if [ -f "$proj/.mcp.json" ] && \
       jq -e '.mcpServers["home-assistant"] // empty' "$proj/.mcp.json" >/dev/null 2>&1; then
      return 0
    fi
  else
    # Fallback: cheap grep for the server key (existence only, output discarded).
    grep -q '"home-assistant"' "$HOME/.claude.json" 2>/dev/null && return 0
    grep -q '"home-assistant"' "$proj/.mcp.json" 2>/dev/null && return 0
  fi
  return 1
}

hass_gate() {
  local proj="${1:-${CLAUDE_PROJECT_DIR:-$PWD}}"
  _hass_mcp_configured "$proj" && return 0
  [ -d "$proj/.claude/hass-analysis" ] && return 0
  return 1
}

# Extract host (and only the host) from the configured server for a
# reachability probe. Returns empty on any parse trouble — fail quiet.
_hass_mcp_host_port() {
  command -v jq >/dev/null 2>&1 || return 0
  local args url
  url=$(jq -r '.mcpServers["home-assistant"].url // empty' "$HOME/.claude.json" 2>/dev/null)
  if [ -z "$url" ]; then
    # stdio bridge form: args contain the URL (e.g. fastmcp-remote http://host:port/<secret>)
    url=$(jq -r '.mcpServers["home-assistant"].args // [] | map(select(startswith("http"))) | .[0] // empty' \
      "$HOME/.claude.json" 2>/dev/null)
  fi
  [ -n "$url" ] || return 0
  # host:port only — the path (the secret) is deliberately discarded here.
  echo "$url" | sed -E 's#^https?://([^/]+)/.*$#\1#; s#^https?://([^/]+)$#\1#'
}

# Executed directly => SessionStart hook: announce instance status.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  proj="${CLAUDE_PROJECT_DIR:-$PWD}"
  hass_gate "$proj" || exit 0

  if _hass_mcp_configured "$proj"; then
    hostport=$(_hass_mcp_host_port)
    reach="unknown"
    if [ -n "$hostport" ]; then
      host="${hostport%%:*}"
      port="${hostport##*:}"
      [ "$port" = "$host" ] && port=80
      if nc -z -w 1 "$host" "$port" >/dev/null 2>&1; then reach="online"; else reach="offline"; fi
    fi
    echo "✓ hass-analysis: home-assistant MCP server configured (instance: $reach)"
    if [ "$reach" = "offline" ]; then
      echo "  Instance unreachable — analysis of existing datasets and fixture workflows still available"
      echo "  (fixture_export.py turns any recorder SQLite DB into a dataset)"
    fi
  else
    echo "✓ hass-analysis: project state found (.claude/hass-analysis/) — MCP server not configured; offline workflows only"
  fi

  cache="$proj/.claude/hass-analysis/cache/instance.json"
  if [ -f "$cache" ] && command -v jq >/dev/null 2>&1; then
    summary=$(jq -r '"  Instance: HA \(.version // "?") · tz \(.timezone // "?") · retention ~\(.retention_days // "?")d · statistics \(if .statistics_ok then "available" else "unprobed" end)\(if .language then " · replies in \(.language)" else "" end)"' \
      "$cache" 2>/dev/null)
    [ -n "$summary" ] && echo "$summary"
  else
    echo "  Run /hass:init to probe the instance (version, timezone, retention) and install project rules"
  fi
  echo "  Iron Laws: nothing changes without your per-action yes · compute-never-eyeball · correlation ≠ causation · quality gate first"
fi
