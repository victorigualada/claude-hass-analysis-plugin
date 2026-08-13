#!/usr/bin/env bash
# PostToolUse hook: HA-A18 — decisions are asked, not narrated.
#
# Fires on the artifacts that ALWAYS precede a user decision (a proposal YAML,
# a fix plan, an analysis results file) and reminds the main thread to close
# with AskUserQuestion instead of a paragraph of suggestions. Blocking-shaped
# (exit 2 + stderr) so the reminder reaches Claude as feedback rather than
# scrolling past in the terminal — it never denies the write itself.
#
# Per-session, per-kind dedup: report-generator writes many files per run and
# a reminder repeated on each of them is a reminder ignored.

INPUT=$(cat)
TOOL=$(echo "$INPUT" | jq -r '.tool_name // empty' 2>/dev/null)
[[ "$TOOL" == "Write" || "$TOOL" == "Edit" ]] || exit 0

FILE=$(echo "$INPUT" | jq -r '.tool_input.file_path // empty' 2>/dev/null)
[[ -n "$FILE" ]] || exit 0

proj="${CLAUDE_PROJECT_DIR:-$PWD}"
. "$(dirname "${BASH_SOURCE[0]}")/instance-gate.sh"
hass_gate "$proj" || exit 0

# Subagents have no user to ask (HA-A1/HA-A18: the main thread asks).
# NOTE: `is_subagent` is not a field we have confirmed in the PostToolUse
# payload — no other hook here reads it. Absent, this is a no-op and the
# reminder also reaches agents; that fails OPEN by design, because the
# trailing note below tells an agent the right thing to do with it (return
# the candidate). Do not make anything load-bearing depend on this line.
[[ "$(echo "$INPUT" | jq -r '.is_subagent // false' 2>/dev/null)" == "true" ]] && exit 0

KIND=""
case "$FILE" in
  */.claude/hass-analysis/proposals/*.yaml|*/.claude/hass-analysis/proposals/*.yml)
    KIND="proposal" ;;
  */.claude/hass-analysis/*fix-plan*|*/.claude/hass-analysis/plans/*)
    KIND="fixplan" ;;
  */.claude/hass-analysis/reports/*.json)
    KIND="results" ;;
  *) exit 0 ;;
esac

SESSION=$(echo "$INPUT" | jq -r '.session_id // "default"' 2>/dev/null)
DEDUP="/tmp/.claude-hass-decision/${SESSION}"
mkdir -p "$DEDUP" 2>/dev/null || exit 0
[[ -f "$DEDUP/$KIND" ]] && exit 0
touch "$DEDUP/$KIND"

case "$KIND" in
  proposal)
    BODY="A proposal YAML was written. It is not a suggestion until the user
can answer it. Show the COMPLETE YAML, then call AskUserQuestion:
  - Apply it — names the artifact and that it takes a write-tier approval
  - Change it — the one knob most likely wrong (target, schedule, mode)
  - Discard
Do NOT end the turn with \"if you want, I can apply it\" or an equivalent.
An unapplied proposal described in prose never reaches the HA-A1 gate."
    ;;
  fixplan)
    BODY="A fix plan was written. Per /hass:fix step 3: AskUserQuestion,
multiSelect, grouped by class, ordered by severity — per item what changes,
what is lost, how to undo, whether HA restarts. Removals are never bundled
behind one yes; the approval is per target."
    ;;
  results)
    BODY="Analysis results were written. What follows the report is a
decision, not a paragraph. Close with AskUserQuestion (multiSelect), max 4
options built from THESE results with their concrete targets filled in:
  - a repairable defect the results exposed -> /hass:fix  (first when present)
  - automate / helper / alert -> /hass:automate
  - capture the finding -> /hass:compound
Reporting the findings themselves is not a decision — state those plainly."
    ;;
esac

{
  echo "HA-A18 — decisions are asked, not narrated (${FILE#"$proj"/}):"
  echo "$BODY"
  echo "(If you are a subagent: you have no user. Return the decision and its"
  echo "options to the main thread as a candidate — do not ask, do not act.)"
} >&2
exit 2
