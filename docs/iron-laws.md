# Iron Laws — hass-analysis

Non-negotiable rules for analyzing a running Home Assistant installation. Each law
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

### HA-A1 — READ-ONLY BY DEFAULT
No instance write or delete tool is ever called without the `.apply` approval
sentinel written by the `/hass:automate` approval flow. Delete tools are never
called, sentinel or not. Analysis never mutates the installation.
**Mechanical check**: yes — `hooks/scripts/block-instance-writes.sh` denies
`ha_call_write_tool`, `ha_config_set_automation`, `ha_config_set_helper` without
a matching sentinel, and denies `ha_call_delete_tool` unconditionally.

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

### HA-A9 — AUTOMATIONS: SHOW, THEN WRITE
The full YAML of any proposed automation/helper is shown to the user and
explicitly approved before any write. `ha_get_skill_guide` (the instance's
vendored best-practices skill) is consumed before drafting.
**Mechanical check**: partial — the HA-A1 sentinel flow makes an unapproved
write impossible; showing the YAML is skill doctrine.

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

### HA-A13 — GENERATED AUTOMATIONS COMPLY WITH THE AUT BODY
Everything the plugin generates for the instance (automations, helpers, alerts,
blueprints) complies with the automation law catalogue in
[automation-laws.md](automation-laws.md).
**Mechanical check**: partial — the mechanical subset is enforced by
`hooks/scripts/automation-yaml-verifier.sh`; the rest by the
`automation-authoring` skill and `/hass:automate`'s validation steps.

### HA-A14 — NEVER MODIFY OR DELETE EXISTING AUTOMATIONS UNSEEN
Modifying an existing automation requires showing a full diff and getting
approval (same sentinel flow). The plugin never deletes automations — deletion
is vetoed by HA-A1 with no override.
**Mechanical check**: partial — flow + `block-instance-writes.sh` (deletes);
diff-before-modify is skill doctrine.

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
