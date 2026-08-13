<!-- HASS-ANALYSIS-PLUGIN:START -->
# hass-analysis — project rules (installed {DATE})

Instance: HA {HA_VERSION} · timezone {TIMEZONE} · raw-history retention
~{RETENTION_DAYS} days · long-term statistics: {STATS_AVAILABLE}.
Instance facts cached in `.claude/hass-analysis/cache/instance.json`; topology
in `cache/topology.json` (refresh with `/hass:map --refresh`).

## Response language

**Reply in {LANGUAGE}.** Every `/hass:` command and all user-facing prose
uses {LANGUAGE} — reports, findings, questions, summaries, approval prompts.
Keep verbatim and untranslated: entity ids, code, YAML, file paths,
statistical terms of art (p, q, lag, FDR) and the finding verdicts
(`CONFIRMED-ASSOCIATION`, `CAUSALITY-CANDIDATE`, `REJECTED`). Change it by
re-running `/hass:init --update`. Source of truth: `language` in
`cache/instance.json`.

## Iron Laws (full text: plugin docs/iron-laws.md + docs/automation-laws.md)

1. **NO UNAPPROVED MUTATION** — analysis commands never touch the instance.
   `/hass:automate` (new artifacts) and `/hass:fix` (remediation) mutate it,
   each action gated by a single-shot `.apply` sentinel in one of three
   tiers: **write** (reversible: config/registry/service/reload/restart,
   plain slug), **destructive** (removals — dead devices, orphaned entities,
   stale config entries, broken automations; `delete:<target>`, one target
   per approval, blast radius and undo shown first), **irreversible**
   (recorder purge, backup restore; `irreversible:<scope>`, never proposed by
   the agent). Approvals never escalate and are never batched. Default to
   DOING the fix via the API; manual UI steps only when the API genuinely
   cannot, naming the limitation.
2. **COMPUTE, NEVER EYEBALL** — correlations/p/q/lags come from
   `uv run <plugin>/scripts/*.py`, not estimation.
3. **QUALITY GATE FIRST** — `data_quality.py` before any analysis.
4. **CORRELATION ≠ CAUSATION** — effect + n + lag + confounders on every
   claim; at most CAUSALITY-CANDIDATE.
5. **FDR** q ≤ 0.05; skips reported, never silent.
6. **Data-source rule**: windows ≤ {RETENTION_DAYS}d → history (5-min grid);
   longer → statistics (hourly, numeric only; binaries clamp to retention).
7. **No raw series in context** — datasets live in
   `.claude/hass-analysis/data/<id>/` per the plugin's docs/data-contract.md.
8. **Never leak the MCP secret URL** or home coordinates into files/output.
8b. **Provenance before verdict** — no finding without the hidden-controller
   sweep (actor attribution, touching automations, derived entities, ESPHome
   on-device logic, external engines, vendor schedules); unknowns reported
   as UNVERIFIED. Control-plane sources cached in `cache/sources.json`.
9. Generated automations follow the AUT law body (entity_id never device_id,
   unavailable-guards, deliberate `mode:`, no restart-fragile waits,
   `| float(0)`, helper-first, id+alias+provenance description).
10. **MEASURE THE ARTIFACT, NOT THE INTENT** — counts are recounted from the
   files that were written; datasets pass
   `uv run <plugin>/scripts/validate_dataset.py --dataset <dir> --expect <ids>`
   (exit 0) before anything is computed from them; an agent's completion claim
   that isn't a structured count is a STOP, so diff on disk; and a zero-result
   all-clear is confirmed with a second, differently shaped query
   (`ha_search`'s `state_filter` is a STRING — a list silently matches
   nothing and reports success).
11. **EVERY CHANGE IS IN THE LEDGER** — the hooks append every instance write,
   approval, refused mutation and cache update to
   `.claude/hass-analysis/audit/<date>-<session>.jsonl`. "What did you change"
   is answered by reading that file — including failures and denials — never
   by recalling the conversation.
12. **DECISIONS ARE ASKED, NOT NARRATED** — every point where the answer
   changes what happens next goes through `AskUserQuestion`: mutation
   candidates (anything `/hass:fix` or `/hass:automate` could perform), the
   follow-up menu that closes every command, and forks the plugin cannot
   resolve alone. Never "if you want, I can…" in a closing paragraph — that is
   how a repairable finding escapes the law-1 gate without ever reaching it.
   Max 4 options ("Other" is automatic); each option states what happens and
   what it costs; `multiSelect` when the items are independent; asked from the
   main thread only. Reporting findings is not a decision, and "shall I
   continue?" is not a question — if the answer changes nothing, don't ask.

## Commands

| | |
|---|---|
| `/hass:map` · `/hass:health` | inventory · instance health |
| `/hass:fix` | act on findings — remove/disable/patch/reload, one approval per action |
| `/hass:correlate` · `/hass:when` | correlation discovery · event-anchored analysis |
| `/hass:investigate` | root-cause a concrete occurrence |
| `/hass:automate` · `/hass:audit-automations` | insight → automation/helper/alert · audit existing |
| `/hass:report` · `/hass:compound` · `/hass:recall` | visual report · capture insight · search insights |

## Session habits

- `/hass:recall` before re-analyzing anything; the scratchpad
  (`.claude/hass-analysis/scratchpad.md`) records dead ends.
- Confirmed findings → `/hass:compound`; user-labeled routines accumulate in
  `cache/semantics.json` and improve future verification.
- Findings from `/hass:health`, `/hass:investigate` and
  `/hass:audit-automations` are actionable: hand them to `/hass:fix` through
  an `AskUserQuestion` menu (law 12) — never a list of UI instructions, and
  never a closing paragraph of suggestions.
- `.claude/hass-analysis/backups/` (pre-patch config blobs), `audit/` (the
  session ledger), `incidents/` (the plugin's own failures, including
  correction-shaped prompts), `plans/` (fix plans) and `.apply` belong in the
  project `.gitignore`.
- Verification is work, not a plan: wait for the agent inside the turn and act
  on the result. A turn ends with work done or a named blocker — never with
  "this will run once the fetch finishes". Nothing fires on its own.
<!-- HASS-ANALYSIS-PLUGIN:END -->
