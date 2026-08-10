#!/usr/bin/env bash
# Hook entry for the incident stream (incident-lib.sh). The kind comes from
# argv, because the two events worth recording arrive on different hooks:
#
#   incident-log.sh tool_failure     — PostToolUseFailure
#   incident-log.sh user_correction  — UserPromptSubmit
#
# Silent by construction: this hook observes, it never injects context and
# never blocks. On UserPromptSubmit anything on stdout would be prepended to
# the user's own prompt, so every path here ends at exit 0 with no output.

KIND="${1:-}"
[[ -n "$KIND" ]] || exit 0

INPUT=$(cat)
command -v jq >/dev/null 2>&1 || exit 0

proj="${CLAUDE_PROJECT_DIR:-$PWD}"
HERE="$(dirname "${BASH_SOURCE[0]}")"
. "$HERE/instance-gate.sh"
hass_gate "$proj" || exit 0
. "$HERE/incident-lib.sh"

SESSION=$(echo "$INPUT" | jq -r '.session_id // "unknown"' 2>/dev/null)

case "$KIND" in

  # -------------------------------------------------------------------------
  # A tool call that failed. What the plugin *did* about it is the defect; the
  # failure itself is only the symptom, which is why the record keeps the
  # error text and the identifying arguments rather than a classification.
  # -------------------------------------------------------------------------
  tool_failure)
    TOOL=$(echo "$INPUT" | jq -r '.tool_name // empty' 2>/dev/null)
    [[ -n "$TOOL" ]] || exit 0

    ERRTEXT=$(echo "$INPUT" | jq -r '(.error // .tool_response // empty) | tostring' 2>/dev/null | ha_incident_scrub)

    # A refusal by the gate is already a `denied` line in the ledger, with the
    # reason the gate itself gave. Recording the failure echo here would make
    # one policy decision look like two independent defects.
    if echo "$ERRTEXT" | grep -qiE 'BLOCKED \(HA-A|permissionDecision'; then
      exit 0
    fi

    KEY=$(ha_incident_key "$INPUT" "$TOOL")
    EXTRA=$(jq -nc --arg tool "$TOOL" --arg key "$KEY" --arg error "$ERRTEXT" \
      '{tool: $tool, key: $key, error: $error}')

    if [[ "$TOOL" == mcp__*ha_* || "$TOOL" == mcp__home-assistant__* ]]; then
      . "$HERE/ha-call-classify.sh"
      OP=$(ha_effective_op "$INPUT" "$TOOL")
      TARGETS=$(ha_id_values "$INPUT" | grep -v '^$' | head -6 | jq -Rn '[inputs | .[0:120]]' 2>/dev/null || echo '[]')
      EXTRA=$(jq -nc --argjson e "$EXTRA" --arg op "$OP" --argjson t "$TARGETS" \
        '$e + {op: $op, targets: $t}' 2>/dev/null || echo "$EXTRA")
    elif [[ "$TOOL" == "Bash" ]]; then
      # The command line, scrubbed — flags and script names are the evidence
      # for "the skill documents an interface the script does not have".
      CMD=$(echo "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null | head -c 300 | ha_incident_scrub)
      EXTRA=$(jq -nc --argjson e "$EXTRA" --arg cmd "$CMD" '$e + {command: $cmd}' 2>/dev/null || echo "$EXTRA")
    else
      FILE=$(echo "$INPUT" | jq -r '.tool_input.file_path // empty' 2>/dev/null)
      [[ -n "$FILE" ]] && EXTRA=$(jq -nc --argjson e "$EXTRA" --arg f "${FILE#"$proj"/}" \
        '$e + {path: $f}' 2>/dev/null || echo "$EXTRA")
    fi

    ha_incident_append "$proj" "$SESSION" "tool_failure" "$EXTRA"
    exit 0
    ;;

  # -------------------------------------------------------------------------
  # The user correcting the agent. The highest-value signal in the stream and
  # the only one no log holds: by the time a correction has been absorbed it
  # looks like an ordinary instruction, and after a compaction it is gone.
  #
  # Heuristic on purpose — /hass:postmortem re-reads the surrounding turns
  # before calling anything a defect, so a false positive costs a line and a
  # miss costs a lesson.
  # -------------------------------------------------------------------------
  user_correction)
    PROMPT=$(echo "$INPUT" | jq -r '.prompt // empty' 2>/dev/null | head -c 4000)
    [[ -n "$PROMPT" ]] || exit 0
    [[ "$PROMPT" == /* ]] && exit 0   # a command invocation is not a correction

    P=$(echo "$PROMPT" | tr '[:upper:]' '[:lower:]')
    SIGNAL=""
    # Most specific phrase first. A bare negation is only read as one when it
    # OPENS the prompt: mid-sentence "no" is how Spanish forms every ordinary
    # instruction ("no uses device_id"), and matching it here would swallow the
    # repetition and prohibition signals, which are the ones worth a law.
    if echo "$P" | grep -qE "\b(cancel|cancela|revert|revierte|undo|deshaz|rollback|descarta|no apliques|don'?t apply)\b"; then
      SIGNAL="rejection"          # a proposal the plugin should not have made
    elif echo "$P" | grep -qE "\b(why (did|are) you|por qué (has|estás|estas)|porque has|qué has hecho|que has hecho|who (told|asked) you|quién te|quien te)\b"; then
      SIGNAL="challenge"          # an action the user could not account for
    elif echo "$P" | grep -qE "\b(i (already )?told you|ya te (lo )?dije|te dije|como te dije|as i said|otra vez|de nuevo|repito|again)\b"; then
      SIGNAL="repetition"         # the rule did not stick — a doctrine gap
    elif echo "$P" | grep -qE "^(no|nope|not quite|eso no|mal)([,.! ]|$)|that'?s not|thats not|no es eso|no era eso|est[áa] mal|is wrong|est[áa]s equivocad|incorrect"; then
      SIGNAL="contradiction"      # the output was wrong
    elif echo "$P" | grep -qE "\b(don'?t|do not|never|nunca|jam[áa]s|deja de|stop (doing|using)|no (hagas|uses|vuelvas|pongas))\b"; then
      SIGNAL="prohibition"        # a rule being taught that is written nowhere
    fi
    [[ -n "$SIGNAL" ]] || exit 0

    EXCERPT=$(printf '%s' "$PROMPT" | ha_incident_scrub)
    ha_incident_append "$proj" "$SESSION" "user_correction" \
      "$(jq -nc --arg signal "$SIGNAL" --arg prompt "$EXCERPT" \
          '{signal: $signal, prompt: $prompt}')"
    exit 0
    ;;

esac

exit 0
