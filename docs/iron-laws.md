# Iron Laws — hass-analysis

Non-negotiable rules for analyzing and remediating a running Home Assistant
installation. Each law
carries a **Mechanical check** line telling hook/script authors what is enforced
programmatically (`yes`), what is partially enforced (`partial`), and what is pure
doctrine carried by prompts and skills (`no`).

## Provenance

These laws are derived from the semantics of the ha-mcp v8 tool surface, Home
Assistant's recorder architecture (raw-history purge vs. permanent long-term
statistics), and standard statistical practice (Benjamini–Hochberg 1995). Unlike
the sibling `home-assistant-plugin` (development), they are **not** mined from
maintainer review comments — there is no equivalent review corpus for
installation analysis, and this document says so rather than invent one.
Automation-specific laws live in [automation-laws.md](automation-laws.md) and
**are** sourced from the vendored ha-mcp best-practices skill plus official docs
and community consensus, with per-law citations.

## The Laws

### HA-A1 — NO UNAPPROVED MUTATION (three tiers)
The plugin analyzes *and* remediates. Analysis commands (`map`, `health`,
`correlate`, `when`, `investigate`, `audit-automations`, `report`) never
change the instance. Mutation happens in `/hass:automate` (new artifacts) and
`/hass:fix` (remediation), and only after the user approved THAT action in
THAT tier. The approval is a single-shot `.claude/hass-analysis/.apply`
sentinel, consumed by the PreToolUse hook on the first matching call.

| Tier | Covers | Sentinel token |
|---|---|---|
| **write** (reversible) | config and registry writes, service calls, reloads, restart, surgical patches | `<slug>` |
| **destructive** (undone by re-adding) | removals: dead devices, orphaned entities, stale config entries, broken automations | `delete:<target-id>` |
| **irreversible** (nothing recreates it) | recorder purge, backup restore | `irreversible:<scope>` |

Rules across all tiers:
- **Approvals never escalate.** A write approval cannot authorize a removal,
  a removal approval cannot authorize a purge, and neither works backwards.
- **One approval, one action, one target.** A two-call repair (patch, then
  reload) is one plan and two approvals. N removals are N approvals; `--all`
  never batches destructive, surgical or irreversible items.
- **Prefer the reversible cousin.** Disabling a device, entity or config
  entry beats removing it; propose the removal only when disabling does not
  solve the finding.
- **Surgical edits are write-tier** with an extra protocol (backup, patch one
  field, diff, readback — HA-A14), not a tier of their own.
- **Irreversible actions are never proposed by the plugin.** They happen only
  when the user asks for them, after being told exactly what is destroyed and
  that no undo exists.
- Reads are free: `ha_get_*`, `ha_config_get_*`, `ha_search`,
  `ha_eval_template`, `ha_call_read_tool` and friends need no approval.
**Mechanical check**: yes — `hooks/scripts/block-instance-writes.sh`
allowlists reads and tiers everything else by its *effective* operation
(proxy calls are unwrapped, so a write approval cannot smuggle a removal),
matches the token against identifying arguments only, refuses cross-tier
reuse, expires stale and malformed sentinels, denies minting a sentinel with
an editor tool, and denies write-verb HTTP to the instance from Bash.

### HA-A2 — COMPUTE, NEVER EYEBALL
Every correlation coefficient, effect size, p/q value, lag, rate, and count in a
finding comes from a bundled script's output. The LLM interprets numbers; it
never estimates statistics from data it has seen.
**Mechanical check**: no — doctrine, enforced by the pipeline shape (data lives
in files the main context never reads raw) and the hypothesis-verifier.

### HA-A3 — DATA-QUALITY GATE FIRST
`data_quality.py` runs before any analysis script. F-graded series are excluded
from analysis or the finding is explicitly caveated. A gate verdict of
`ok: false` stops the analysis with an explanation instead of producing numbers
from broken data.
**Mechanical check**: partial — skill step ordering plus the script's `gate`
verdict; nothing prevents a caller from skipping the step.

### HA-A4 — CORRELATION ≠ CAUSATION
Every reported relationship carries effect size, sample size, lag, and candidate
confounders. The word "causes" appears only for event-anchored findings with a
consistent lead/lag direction and a plausible mechanism, and then only labeled
CAUSALITY-CANDIDATE. Default language is "associated with".
**Mechanical check**: no — enforced by the hypothesis-verifier agent and the
report template's verdict badges.

### HA-A5 — FDR CORRECTION
When more than 5 pairs/entities are tested in one run, Benjamini–Hochberg
q-values are computed across all tests in the run; the default reporting
threshold is q ≤ 0.05.
**Mechanical check**: yes — `correlate.py` and `event_window.py` always apply
BH-FDR and emit q-values.

### HA-A6 — STATISTICS SOURCE FOR LONG WINDOWS
Analysis windows longer than the recorder retention (~10 days by default) use
`source="statistics"` (permanent hourly aggregates). Raw history is purged;
claims about "last month" from raw history are claims about missing data.
**Mechanical check**: yes — fetcher rule in `hass-data-apis`, recorded in the
dataset manifest's `source` field; scripts warn when a manifest window exceeds
retention with `source="history"`.

### HA-A7 — NEVER DUMP RAW SERIES INTO CONTEXT
Time series live in dataset files. Fetching agents return entity counts, row
counts, and file paths — never series content. Analysis scripts print compact
summaries (≤8 KB) to stdout; full results go to files.
**Mechanical check**: no — data-fetcher prompt contract plus script output caps.

### HA-A8 — INSTANCE TIMEZONE, TZ-AWARE EVERYWHERE
All timestamps are interpreted in the instance timezone recorded in the dataset
manifest. Every datetime in the scripts is tz-aware; a naive datetime is a bug.
**Mechanical check**: yes — `hass_analysis_lib.py` rejects naive timestamps.

### HA-A9 — SHOW THE EXACT CHANGE, THEN ACT
Nothing is changed that the user has not seen in its final form:
- **New artifact** (automation, helper, blueprint): the complete YAML.
- **Edit of existing config**: a diff of the changed lines — never the whole
  blob, which hides the change among everything it preserves.
- **Removal**: the target, its blast radius (entities that vanish, configs
  referencing it), what survives (orphaned recorder history), and the undo.
- **Service call, reload, restart**: the exact call and what the user will
  observe.
`ha_get_skill_guide` (the instance's vendored best-practices skill) is
consumed before drafting or patching any YAML.
**Mechanical check**: partial — HA-A1's sentinel makes an unapproved action
impossible; showing the change is skill doctrine.

### HA-A10 — NEVER LEAK THE MCP SECRET
The ha-mcp server URL contains a bearer-equivalent secret path. It never appears
in output, files, reports, or shell commands. Gate scripts check for the
server's *existence* only and print at most the host.
**Mechanical check**: partial — gate scripts never echo the URL;
`block-instance-writes.sh` denies Bash commands containing the secret path;
hook tests grep banners and denials for leakage.

### HA-A11 — MIN-SAMPLE GATES
No claim from fewer than 30 aligned samples (numeric methods) or fewer than 10
anchor events (event methods). Skipped pairs are reported as skipped with a
reason — never silently absent.
**Mechanical check**: yes — script gates with skip counters in every summary.

### HA-A12 — STATE-CARRY SEMANTICS
An HA state is valid until the next change: series are aligned by forward-fill,
capped at `--max-carry` (default 2h) beyond which values become NaN. Binary and
categorical states are never interpolated.
**Mechanical check**: yes — `hass_analysis_lib.py` implements exactly this.

### HA-A13 — GENERATED AND PATCHED CONFIG COMPLIES WITH THE AUT BODY
Everything the plugin generates *or patches* on the instance (automations,
helpers, alerts, blueprints, dashboard cards) complies with the automation law
catalogue in [automation-laws.md](automation-laws.md). A patch never
introduces a new violation; pre-existing violations elsewhere in the blob are
reported, not silently rewritten.
**Mechanical check**: partial — the mechanical subset is enforced by
`hooks/scripts/automation-yaml-verifier.sh`; the rest by the
`automation-authoring` skill and `/hass:automate`'s validation steps.

### HA-A14 — NEVER TOUCH EXISTING CONFIG UNSEEN
User config (automations, scripts, scenes, helpers, dashboards) is never
modified or removed sight-unseen.
- **Modify**: read the blob, back it up verbatim to
  `.claude/hass-analysis/backups/` *before* any write, patch only the target
  field (everything else stays byte-identical — custom cards and unknown keys
  are preserved by construction, not by hand-copying), show the diff, get
  approval, write, then read back and compare the untouched keys against the
  backup. An unexpected difference is a failed fix: restore and report. The
  restore is itself a write and takes its own approval — ask immediately,
  with the backup path in hand.
- **Remove**: allowed after the blast-radius report and a per-target
  `delete:<id>` approval. Disabling is offered first whenever it solves the
  finding. Artifacts the plugin created itself get no shortcut.
**Mechanical check**: partial — the hook enforces the per-target token and
refuses cross-tier reuse; backup-first, diff-before-modify and blast-radius
reporting are skill doctrine.

### HA-A15 — PROVENANCE BEFORE VERDICT
No finding reaches the user without the hidden-controller sweep (the
`hidden-controllers` catalogue via the provenance-scout agent): actor
attribution (user vs automation vs contextless), HA controllers touching the
entities, derived-entity detection, on-device logic (ESPHome/Tasmota/Shelly),
external engines (Node-RED/AppDaemon/Pyscript), vendor-cloud schedules,
Zigbee bindings, and integration/recorder artifacts. Unknown layers are
reported as UNVERIFIED — an unknown downgrades confidence, silence fakes it.
A pair explained by a shared automation is a mechanical link, not a
correlation finding; a pair where one side is computed from the other is
DERIVED, not a discovery.
**Mechanical check**: no — flow doctrine (correlate/when step ordering) +
verifier refusal to issue verdicts without packs.

### HA-A16 — MEASURE THE ARTIFACT, NOT THE INTENT
A component's report on its own work is not evidence about that work. Counts
come from re-reading what was written; completion comes from diffing the
artifact against the checklist; an all-clear comes from a second, differently
shaped query.

Three specific forms, each of which has shipped a confidently wrong result:

1. **Self-reported reconciliation.** A producer that derives its totals from
   API responses cannot detect data it failed to write. Manifest counts are
   recounted from the files; `zero_rows` is measured, never asserted.
2. **Unstructured completion claims.** An agent can stop between reasoning and
   acting, leaving a cheerful mid-thought sentence as its final message. A
   completion claim that is not a structured count is a STOP, not a success —
   orchestrators diff expected against actual on disk after every worker
   notification and resume the same agent with the explicit remaining list.
3. **Empty results and clamped metrics.** Zero matches is the shape a
   malformed query takes, and a rate divided by a nominal window is the shape
   a truncated series takes. Confirm negatives with a differently shaped
   query; treat many entities sharing one identical value as a ceiling, not a
   measurement. Any statistic derived from possibly-incomplete inputs must
   know whether its inputs were complete.

Corollary for turn boundaries: verification is work, not a plan. A turn ends
with work done or an explicit blocker — never with scheduled intentions
("this will run once the fetcher finishes"). Nothing fires on its own.
**Mechanical check**: partial — `scripts/validate_dataset.py` enforces (1) and
(2) for datasets (contract shape, recounted rows, measured `zero_rows`,
expected-vs-actual entity diff); `data_quality.py` computes rates over the
captured span and reports the gate population; the rest is orchestration
doctrine in the skills.

### HA-A17 — EVERY CHANGE IS IN THE LEDGER
Nothing the plugin changes is knowable only from the conversation. Every
instance mutation, every approval minted, every refused mutation and every
update to a cache artifact is appended to the session ledger
(`.claude/hass-analysis/audit/<date>-<session>.jsonl`, format in
[data-contract.md](data-contract.md)) — written by hooks, not by the agent
that acted, because a component's account of its own work is not evidence
about that work (HA-A16).

Consequences:
- **Summaries are read, not remembered.** The "what was done" table at the end
  of `/hass:fix` and `/hass:automate`, and any later "what changed on this
  instance", comes from the ledger. A change absent from the ledger did not
  happen; a change present in it is reported even if it failed or was
  reverted.
- **Failures and denials stay in.** A write that errored and an action the
  gate refused are both part of the record. A ledger that only shows successes
  answers the wrong question.
- **The ledger is safe to read out.** It carries identifying arguments
  (`entity_id`, `device_id`, alias, path) and measured facts (bytes, entity
  counts) — never config blobs, never URLs (HA-A10). Config bodies live in
  `backups/`, diffs are shown to the user, and neither goes to the log.
- **Reads are not logged.** An audit trail of everything is an audit trail of
  nothing.
**Mechanical check**: yes — `hooks/scripts/audit-log.sh` records outcomes on
PostToolUse/PostToolUseFailure and `block-instance-writes.sh` records denials;
both tier calls through the shared `ha-call-classify.sh`, so the gate and the
ledger cannot disagree about what counts as a mutation. Deriving user-facing
summaries from the ledger is skill doctrine.

### HA-A18 — DECISIONS ARE ASKED, NOT NARRATED
Every point where the user's answer changes what happens next is presented
with `AskUserQuestion`. Not described in a sentence, not listed as bullets,
not phrased as "if you want, I can…" / "the next thing I would look at…". A
decision left in prose is a decision the user has to re-type, and one the
plugin cannot act on.

This law exists because HA-A1 has a blind side. HA-A1 gates the *exit* — the
moment a mutation reaches a write tool it needs an approval in its tier. It
says nothing about the *entrance*: a repair or modification the plugin has
already identified can be mentioned in a closing paragraph and thereby never
reach the gate at all. HA-A18 closes that: a mutation candidate is surfaced
as a question or it is not surfaced. Naming a fixable defect and then
offering it in prose is a HA-A18 violation even though no write occurred.

**What is a decision point** (ask):
- A mutation candidate — anything `/hass:fix` or `/hass:automate` could
  perform: a repairable root cause, a patchable automation key, a dead
  device, a proposed change to an automation just generated.
- The follow-up menu that ends every command. Each command's closing options
  are a menu, not a paragraph.
- A fork in the analysis the plugin cannot resolve alone: an ambiguous
  entity, a candidate interpretation of a pattern, which of several findings
  to pursue.

**What is not** (just say it):
- Findings, causal chains, verdicts, counts, quality grades — reporting is
  not a decision.
- Rhetorical check-ins ("sound good?", "shall I continue?") and narration. If the
  answer does not change the next action, there is no question to ask.
- A blocker. A missing prerequisite is stated and the turn ends; it is not
  dressed as a choice between options that do not exist.

**Discipline**:
- **Max 4 options** — the tool's hard limit. "Other" is auto-added; never
  spend an option on it or on "nothing".
- **Every option states its concrete impact** — what happens, what it costs,
  what is lost. `"Fix now — patches the trigger, needs a reload"` beats
  `"Fix"`. An option the user must ask about has failed.
- **`multiSelect: true`** when the items are independent (per-finding menus,
  per-pattern actions); single-select when they are exclusive routes.
- **Recommended option first**, marked, when one genuinely dominates.
- The question is asked from the **main thread**. Subagents have no user;
  an agent that needs a decision returns it as a candidate and the main
  thread asks (same boundary as HA-A1).
- A turn that ends with an un-asked decision is incomplete, exactly as a
  turn that ends with scheduled intentions is (HA-A16).
**Mechanical check**: partial — `hooks/scripts/decision-point.sh` fires on
the artifacts that always precede a decision (a proposal YAML, a fix plan, a
results JSON) and returns the reminder as blocking feedback;
`precompact-rules.sh` re-injects the law so it survives compaction. Whether a
given closing paragraph should have been a question is skill doctrine,
carried by each skill's explicit closing menu.
