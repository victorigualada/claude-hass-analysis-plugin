#!/usr/bin/env bash
# PostCompact hook: after compaction, ground the session in files, not memory.

proj="${CLAUDE_PROJECT_DIR:-$PWD}"
. "$(dirname "${BASH_SOURCE[0]}")/instance-gate.sh"
hass_gate "$proj" || exit 0

root="$proj/.claude/hass-analysis"
latest_ds=$(ls -1t "$root/data" 2>/dev/null | head -1)
[[ -n "$latest_ds" ]] || exit 0

echo "Context was compacted. Before continuing hass-analysis work: re-read $root/data/$latest_ds/manifest.json and the latest results under $root/reports/ — compacted summaries of datasets/results are NOT trustworthy substitutes for the files (HA-A2)."
exit 0
