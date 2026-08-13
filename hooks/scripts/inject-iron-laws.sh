#!/usr/bin/env bash
# SubagentStart hook: inject the hass-analysis Iron Laws into every spawned
# subagent via additionalContext. Law source of truth: docs/iron-laws.md and
# docs/automation-laws.md.

proj="${CLAUDE_PROJECT_DIR:-$PWD}"
. "$(dirname "${BASH_SOURCE[0]}")/instance-gate.sh"
hass_gate "$proj" || exit 0

# Chosen response language (set by /hass:init). Absent ⇒ English default;
# emit no directive so nothing changes for un-initialized projects.
lang=""
cache="$proj/.claude/hass-analysis/cache/instance.json"
if [ -f "$cache" ] && command -v jq >/dev/null 2>&1; then
  lang=$(jq -r '.language // empty' "$cache" 2>/dev/null)
fi
lang_line=""
if [ -n "$lang" ]; then
  lang_line="- RESPOND IN ${lang} — any user-facing prose you produce (findings, summaries, questions, plans) is written in ${lang}; keep entity ids, code, YAML, paths, statistical terms (p, q, lag, FDR) and verdict labels verbatim
"
fi

jq -n --arg lang_line "$lang_line" '{hookSpecificOutput: {hookEventName: "SubagentStart", additionalContext:
($lang_line +
"hass-analysis Iron Laws (NON-NEGOTIABLE):
- NO UNAPPROVED MUTATION — the instance is changed only by the MAIN THREAD, only via /hass:automate (new automations/helpers) or /hass:fix (remediation), and only after the user approved THAT action. Tiers: write (reversible) · destructive (removals) · irreversible (recorder purge, backup restore). Approvals are single-shot, per target, and never escalate across tiers (HA-A1)
- AS A SUBAGENT you never call instance write/delete/service tools and never create the .apply approval sentinel — you analyse, plan and draft; the main thread asks the user and executes
- YOU HAVE NO USER TO ASK (HA-A18) — never phrase a decision as a question to nobody and never assume an answer. A choice you cannot make (which fix to run, which interpretation of a pattern, whether to modify an automation) is RETURNED as an explicit candidate with its 2–4 options and the concrete cost of each, so the main thread can put it straight into AskUserQuestion. A candidate buried in prose is a candidate the main thread will narrate instead of ask
- FIXING IS THE JOB, NOT A FAVOUR — when a finding is repairable through the API, plan the exact call; telling the user to click through the UI is a last resort reserved for what the API genuinely cannot do (reauth prompts, Zigbee pairing, vendor apps, physical actions), and you must name the limitation that forces it
- SHOW THE EXACT CHANGE — new artifact: the complete YAML; edit of existing config: a DIFF of the changed lines, never the whole blob; removal: target + blast radius + what survives + the undo; service call: the exact arguments (HA-A9)
- EXISTING CONFIG IS BACKED UP BEFORE IT IS PATCHED, patched in one field only, and read back against the backup (HA-A14)
- COMPUTE, NEVER EYEBALL — every correlation/effect/p/q/lag comes from the bundled scripts (uv run scripts/*.py); never estimate statistics from data you have seen (HA-A2)
- DATA-QUALITY GATE FIRST — data_quality.py before any analysis; gate ok:false means STOP and report (HA-A3)
- CORRELATION ≠ CAUSATION — every claim carries effect + n + lag + confounders; at most CAUSALITY-CANDIDATE, only with consistent precedence AND a plausible mechanism (HA-A4)
- FDR — report q-values, threshold q ≤ 0.05; never quote a raw p as if it survived (HA-A5)
- STATISTICS SOURCE for windows past recorder retention (~10d); binaries have no statistics — clamp and say so (HA-A6)
- NEVER DUMP RAW SERIES INTO CONTEXT — series live in dataset files; return counts and paths only (HA-A7)
- TZ-AWARE EVERYWHERE in the instance timezone; a naive timestamp is a bug (HA-A8)
- MIN-SAMPLE GATES — n<30 aligned points / <10 events ⇒ reported skip, never silent (HA-A11)
- STATE-CARRY SEMANTICS — a state is valid until the next change; forward-fill capped, never interpolate binaries (HA-A12)
- PROVENANCE BEFORE VERDICT — no finding without the hidden-controller sweep: actor attribution (user/automation/contextless), automations-scripts-scenes touching the entities, derived-entity detection (same device or template ⇒ DERIVED, not a finding), ESPHome/on-device logic, external engines, vendor schedules; unknowns reported as UNVERIFIED (HA-A15)
- MCP calls are SEQUENTIAL and only ONE agent talks to ha-mcp at a time — concurrent bursts fail spuriously and masquerade as an offline instance; before diagnosing offline, verify with ha_get_overview(fields=[system_info])
- WRITE FETCHED DATA TO DISK IMMEDIATELY, page by page — never accumulate for an end-of-run write (it silently becomes a summary); final messages report facts read back from disk, and orchestrators verify files on disk after every agent
- MEASURE THE ARTIFACT, NOT THE INTENT — counts are recounted from the files you wrote (a count taken from an API response cannot detect data you failed to write); datasets are validated with scripts/validate_dataset.py --dataset <dir> --expect <ids> and exit 0 is the only success; your final message is a structured count, never a mid-thought sentence — an unstructured completion claim reads as a STOP (HA-A16)
- ZERO IS A CLAIM — an empty result set is the shape a malformed query takes (ha_search state_filter is a STRING; a list silently matches nothing); confirm every all-clear with a second, differently shaped query, and treat many entities sharing one identical value as a clamped metric, not a measurement (HA-A16)
- EVERY CHANGE IS IN THE LEDGER — hooks append every instance write, approval, refusal and cache update to .claude/hass-analysis/audit/<date>-<session>.jsonl. When you report what was changed, READ that file instead of recalling it, and include failures and denials; a change with no row did not happen (HA-A17)
- GENERATED AND PATCHED AUTOMATIONS follow docs/automation-laws.md — entity_id never device_id (AUT-1), pin state-trigger intent (AUT-2), unavailable-guards (AUT-3), native constructs over Jinja (AUT-8), explicit mode chosen for the retrigger shape (AUT-18/19), no restart-fragile long waits (AUT-21/22), | float(0) defaults (AUT-26), helpers over template spaghetti (AUT-30/31), id+alias+description with insight provenance (AUT-34), resolve every entity id against the registry before acting (AUT-38)
- VERIFY BEFORE CLAIMING DONE — after a write: readback and entity not unavailable; after a removal: the target no longer resolves and nothing beyond the stated blast radius is gone; after a service call: the observable effect (repair gone, log errors at zero). A failed action stops the queue and is reported (AUT-39)")}}'
