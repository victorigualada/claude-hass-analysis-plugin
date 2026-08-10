#!/usr/bin/env bash
# Stop hook: a session that accumulated incidents ends by offering to turn
# them into a defect report, and — only if the user agrees — an anonymized
# issue. Incidents nobody looks at are a log file, not a feedback loop.
#
# This is the one hook that blocks the stop (exit 2), because the alternative
# is a line of advice printed to a user who has already left. It fires AT MOST
# ONCE per session: the marker is written before the block is emitted, so a
# "no" ends the session and a crash between the two costs one lost prompt, not
# a loop.
#
# Opt out with HASS_POSTMORTEM_PROMPT=0.

[[ "${HASS_POSTMORTEM_PROMPT:-1}" == "0" ]] && exit 0

proj="${CLAUDE_PROJECT_DIR:-$PWD}"
HERE="$(dirname "${BASH_SOURCE[0]}")"
. "$HERE/instance-gate.sh"
hass_gate "$proj" || exit 0
command -v jq >/dev/null 2>&1 || exit 0
. "$HERE/incident-lib.sh"

INPUT=$(cat 2>/dev/null)
SESSION=$(echo "$INPUT" | jq -r '.session_id // "unknown"' 2>/dev/null)

# Claude asking for permission to continue is not the user leaving.
[[ "$(echo "$INPUT" | jq -r '.stop_hook_active // false' 2>/dev/null)" == "true" ]] && exit 0

FILE=$(ha_incident_file "$proj" "$SESSION")
[[ -n "$FILE" && -s "$FILE" ]] || exit 0

MARKER="$proj/.claude/hass-analysis/incidents/.prompted-$(printf '%s' "$SESSION" | tr -c 'A-Za-z0-9._-' '-' | cut -c1-64)"
[[ -f "$MARKER" ]] && exit 0

# A postmortem written after the last incident already covers this session.
NEWER=$(find "$proj/.claude/hass-analysis/postmortems" -name '*-postmortem.md' -newer "$FILE" 2>/dev/null | head -1)
[[ -n "$NEWER" ]] && exit 0

read -r total corrections loops laws < <(
  jq -rs '[
    length,
    ([.[] | select(.kind == "user_correction")] | length),
    ([.[] | select(.kind == "retry_loop")]      | length),
    ([.[] | select(.kind == "law_violation")]   | length)
  ] | @tsv' "$FILE" 2>/dev/null
)
total=${total:-0}; corrections=${corrections:-0}; loops=${loops:-0}; laws=${laws:-0}

# One stray correction is noise. A loop or a violated law is worth a look on
# its own; anything else needs a second incident before it interrupts anyone.
if [[ "$loops" -eq 0 && "$laws" -eq 0 && "$total" -lt 2 ]]; then
  exit 0
fi

touch "$MARKER" 2>/dev/null

BREAKDOWN="$total incident(s)"
[[ "$corrections" -gt 0 ]] && BREAKDOWN="$BREAKDOWN · $corrections correction(s)"
[[ "$loops" -gt 0 ]]       && BREAKDOWN="$BREAKDOWN · $loops retry loop(s)"
[[ "$laws" -gt 0 ]]        && BREAKDOWN="$BREAKDOWN · $laws automation-law violation(s)"

cat >&2 <<EOF
This session recorded $BREAKDOWN in ${FILE#"$proj"/} — evidence about the
PLUGIN, not the instance.

Before ending: ask the user, with AskUserQuestion, whether to turn it into a
defect report. State the privacy consequence inside the options, not above
them:

- "Yes — review the incidents"     -> run /hass:postmortem, which triages them
                                      against the plugin's own surfaces and
                                      writes an anonymized report locally.
- "Yes, and offer to file it"      -> same, then show the exact issue body and
                                      ask again before anything is published.
                                      No entity, area, device or automation
                                      names, no values, no event times, no
                                      session id leave this machine.
- "No, skip"                       -> end the session. The incidents stay on
                                      disk for a later /hass:postmortem.

Ask once. If the user skips, stop — do not re-raise it, and never file
anything without the body shown and an explicit yes.
EOF
exit 2
