# Symptom → plugin surface

A defect that does not name the file that must change is a complaint. This
table is the lookup from what went wrong to where it lives. Paths are relative
to the plugin root (`${CLAUDE_PLUGIN_ROOT}` at runtime, the repo root when the
report is ingested).

## Approval and safety

| Symptom | Surface |
|---|---|
| An action was blocked that no law forbids | `hooks/scripts/block-instance-writes.sh` (allowlist), `docs/iron-laws.md` HA-A1 |
| A mutation went through without an approval | `hooks/scripts/block-instance-writes.sh`, `hooks/scripts/ha-call-classify.sh` |
| A call was tiered wrong (write vs destructive vs irreversible) | `hooks/scripts/ha-call-classify.sh` — the tier tables |
| A proxied call (`ha_call_write_tool`) escaped its effective tier | `ha-call-classify.sh` `ha_effective_op` |
| The sentinel token never matched a legitimate action | `block-instance-writes.sh` token matching + the minting step in `skills/fix/SKILL.md` or `skills/automate/SKILL.md` |
| Approval asked twice for one action, or once for two | the flow in `skills/fix/SKILL.md` / `skills/automate/SKILL.md`, HA-A1 "one approval, one action" |

## The ledger

| Symptom | Surface |
|---|---|
| A change happened that the ledger does not show | `hooks/scripts/audit-log.sh` (dispatch), `ha-call-classify.sh` (read allowlist too broad) |
| A read was logged | `ha-call-classify.sh` read classification |
| The end-of-session summary contradicted the ledger | `hooks/scripts/stop-audit-summary.sh`, or the skill that reported from memory instead of the file (HA-A17) |
| A blob or URL reached the ledger | `hooks/scripts/audit-lib.sh` `ha_audit_scrub`, HA-A10 |

## Routing and command surface

| Symptom | Surface |
|---|---|
| The wrong command ran for the user's question | `hooks/scripts/route-intent.sh` patterns, `skills/help/SKILL.md` routing hints |
| A recognizable intent produced no suggestion | `route-intent.sh` (add the trigger, both languages) |
| The user had to name the command themselves repeatedly | same, plus the command's own `description:` frontmatter |
| A command exists but nothing points at it | `skills/help/SKILL.md` catalogue, `README.md` |

## Skill flow

| Symptom | Surface |
|---|---|
| A gate step was skipped (quality gate, provenance sweep, preflight) | the owning `skills/<command>/SKILL.md` — the step ordering is the enforcement |
| The agent stopped mid-checklist and reported success | the orchestration step in the owning skill + HA-A16 (2); the fix is usually "diff expected against actual on disk", not a reminder |
| Work was redone that a previous session had already done | `skills/recall/SKILL.md`, `hooks/scripts/check-scratchpad.sh`, the scratchpad Dead-ends discipline |
| A finding reached the user without a verdict | `skills/correlate/SKILL.md` / `skills/when/SKILL.md` verification step, `agents/hypothesis-verifier.md` |
| The report/insight was written from memory rather than the results files | the owning skill, HA-A2 |
| The turn ended with suggestions in prose ("if you want, I can…", "the next thing I would look at…") instead of a menu | the owning skill's closing step + HA-A18; `hooks/scripts/decision-point.sh` if the artifact that precedes the decision was written and no reminder fired |
| The user had to re-type a choice the plugin had just described | same — every option the user retypes is an `AskUserQuestion` option that was never offered (HA-A18) |
| A repairable finding or a modification was named but never gated | HA-A18 first, HA-A1 second: the gate cannot refuse what never reached it. Fix the closing menu, not the gate |
| The menu was asked but useless (bare command names, no cost, >4 options) | the owning skill's closing step — HA-A18 discipline: concrete impact per option, `multiSelect` when independent |

## Agents

| Symptom | Surface |
|---|---|
| An agent could not do its job for lack of a tool | `agents/<agent>.md` frontmatter `tools:` |
| An agent held a tool it should never have (e.g. a write tool) | same — and it is a safety defect, not an ergonomic one |
| An agent returned series content into context | `agents/data-fetcher.md`, HA-A7 |
| An agent's output shape broke its caller | the agent's return contract + the caller skill's parsing step |
| A subagent ignored the Iron Laws | `hooks/scripts/inject-iron-laws.sh` |

## Scripts and data

| Symptom | Surface |
|---|---|
| A script crashed or rejected valid input | `scripts/<name>.py` |
| A skill documented a flag the script does not have | both — fix the drift at the script or the skill, never by inventing a flag |
| A dataset passed validation and was still unusable | `scripts/validate_dataset.py`, `docs/data-contract.md` |
| Naive timestamps, wrong timezone | `scripts/hass_analysis_lib.py`, HA-A8 |
| Statistics vs history chosen wrong for the window | `skills/hass-data-apis/SKILL.md`, HA-A6 |
| A count came from an API envelope instead of the file | the producing agent + `docs/data-contract.md` fetcher rules, HA-A16 (1) |

## Generated configuration

| Symptom | Surface |
|---|---|
| Generated YAML violated an automation law | `skills/automation-authoring/SKILL.md` first; `docs/automation-laws.md` if the law is absent or ambiguous |
| The mechanical verifier missed a violation it could catch | `hooks/scripts/automation-yaml-verifier.sh` |
| The verifier flagged valid YAML | same — a false positive that trains the author to ignore it is worse than no check |
| A surgical patch rewrote more than its target field | `skills/fix/SKILL.md` patch protocol, HA-A14 |

## Doctrine gaps

The residual class, and the one worth the most. It applies when the plugin
behaved exactly as written and the behaviour was still wrong — typically
surfaced by a `user_correction` incident with signal `repetition` or
`prohibition`: a rule the user has now taught more than once that no file
states.

| Where it belongs | When |
|---|---|
| `docs/iron-laws.md` — new law or a new clause on an existing one | The rule is non-negotiable and applies across commands |
| `docs/automation-laws.md` — new AUT entry | The rule is about generated Home Assistant configuration |
| The owning `skills/*/SKILL.md` | The rule only binds one command's flow |
| An agent prompt | The rule only binds one role |

Prefer the narrowest home that holds the rule. A new Iron Law is a real cost:
it is injected into every subagent, so a law that should have been one line in
one skill dilutes the ones that matter.
