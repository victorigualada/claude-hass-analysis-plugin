# Postmortem report template

The emitted document is the only thing that crosses from the project where the
failure happened to the repo where the fix lands. It travels alone: no
conversation, no context, no ability to ask a follow-up question. Everything an
ingesting session needs is in the file, or the defect is not actionable.

Written to `.claude/hass-analysis/postmortems/<YYYYMMDD-HHMM>-postmortem.md`,
already anonymized per the table in `SKILL.md` — including the examples below,
which is the point: if a template can carry a real `entity_id`, so can a
report.

---

````markdown
---
kind: hass-analysis-postmortem
contract: 1
generated: 2026-08-10T19:12:44+02:00
plugin_version: 1.0.0
sessions: ["a1b2c3d4"]
window_hours: 10
incidents_reviewed: 23
defects: 3
classes: {gate: 1, skill-flow: 1, doctrine: 1}
---

# hass-analysis postmortem — 2026-08-10

**To ingest**: open a Claude Code session in the `hass-analysis` plugin repo
with this file attached and ask:

> Read this postmortem and fix the defects it names. One defect at a time:
> confirm the cited surface still behaves as described, apply the smallest
> change that satisfies the acceptance check, then run
> `bash hooks/tests/run-tests.sh`. Report which defects you fixed, which you
> deferred, and which you rejected as wrong — rejecting one is a valid outcome.

Anonymized: entity, area, device and automation names are aliases, values and
event times are omitted, offsets are relative to the window start. Integration
names, tool names and error text are kept — they are the diagnostic payload.

## D1 — Reload after a surgical patch is refused as a second unapproved write

- **Class**: `gate` · **Confidence**: high · **Occurrences**: 3 (2 sessions)
- **Surface**: `skills/fix/SKILL.md` — the patch-and-reload plan
- **Symptom**: `/hass:fix` patched a template sensor, the user approved the
  patch, and the follow-up reload was blocked. The run ended with the instance
  holding a patched-but-unreloaded config, which is worse than not patching.
- **Evidence**:
  ```
  T+02:19  denied      op=ha_call_service  reason=target-mismatch  targets=[<entity_a>]
  T+02:21  retry_loop  key=approval  strike=3
  ```
- **Root cause**: the sentinel is matched against identifying arguments. The
  reload's argument is the config entry id; the approval was minted for the
  entity id, so the tokens cannot match. HA-A1's "one approval, one action" is
  satisfied — the defect is that the skill mints one token for a two-call
  repair, which the law already forbids.
- **Proposed change**: in `skills/fix/SKILL.md`, the patch-and-reload plan
  presents both actions up front and mints one sentinel per call, in order.
  No change to `block-instance-writes.sh` or `ha-call-classify.sh`: the gate
  refused correctly.
- **Acceptance check**: a case in `hooks/tests/test-block-instance-writes.sh`
  asserting a token minted for an `entity_id` does not authorize a
  `reload_config_entry` on the owning entry — it should pass today and must
  keep passing after the skill change.
- **Risk if wrong**: loosening the target match to "fix" this would let one
  approval authorize any call touching the same device. Do not take that path.

<!-- hass-analysis-defect: gate/fix-SKILL.md/patch-reload-single-token -->

## D2 — …

## Rejected — incidents that are not plugin defects

| Incident | Verdict | Why |
|---|---|---|
| `mcp` failures ×7, T+05:00–T+05:07 | ENVIRONMENT | Instance unreachable; `ha_get_overview` confirmed it. The critic's offline guidance fired correctly on strike 3. |
| `event_window.py` exit 3 | RESULT | 6 anchor events against a floor of 10 (HA-A11). A refusal to compute is the correct output. |
| `contradiction` correction at T+01:12 | USER-SCOPE | Ambiguous target in the request, resolved on the first ask. No rule to encode. |

## Not actionable here

- Two `contradiction` corrections about report wording, both on the same
  section, with no reproducible trigger. Worth watching; not a defect until it
  recurs with a nameable surface.
````

---

## The issue rendering

**One issue per defect** — a report is a session, an issue is a bug — and every
issue uses the **one canonical shape**:
`.github/ISSUE_TEMPLATE/postmortem.md`. Do not invent a body here; render each
defect into that template's headings so a person opening the issue with zero
context reads the same structure every time. The mapping from the report
section above to the template is one-to-one:

| Report field (D-block) | Template heading |
|---|---|
| the D-title, condensed to a line | **Summary** |
| Symptom | **Symptom** |
| Evidence (aliases, `T+HH:MM`) | **Evidence** |
| Root cause | **Root cause** |
| Surface | **Affected surface** |
| Proposed change | **Proposed fix** |
| Acceptance check | **How to verify the fix** |
| Risk if wrong | **Risk if applied wrong** |
| Class / Confidence / Occurrences / version | **Classification** table |

Two fields are added at render time and exist nowhere in the local report: the
**provenance blockquote** at the top (plugin version, occurrence and session
counts) and the **fingerprint comment** at the bottom. The report's session id
and any wall-clock time are dropped — offsets only.

The fingerprint is the deduplication key: search it with
`gh issue list --search "in:body <fingerprint>" --state all` before opening
anything. A hit means the defect is known — comment the new occurrence count on
that issue instead of filing a duplicate. It is stable across reports because
it is built from the class, the surface basename, and a slug of the mechanism,
none of which change when the same bug recurs.

The `postmortem` label is applied by the template's front matter and passed
with `--label postmortem`; if the label does not exist in the repo, `gh` errors
— create it once (`gh label create postmortem`) or drop the flag, do not let
the file fail silently.

## Rules the template encodes

- **Ordered by cost.** A gate defect that lets a write through outranks three
  routing annoyances, whatever their frequency.
- **Evidence is quoted, not summarized** — a line with its offset, verbatim
  from the incident stream or the ledger, aliases substituted. A defect whose
  evidence is "I remember it doing this" is not written.
- **Root cause is a mechanism**, in terms of the code.
- **The proposed change names the smallest edit** — including "no change to
  this surface" when the surface behaved correctly, as D1 does. Reports that
  propose rewrites get ignored.
- **The acceptance check is executable** wherever the surface is a hook or a
  script. For doctrine changes it is the observation that would prove the rule
  stuck.
- **Risk if wrong** exists because the ingesting session has no context. A fix
  that would trade a routing annoyance for a hole in the approval gate must
  carry that warning next to the proposal.
- **Rejected incidents are listed**, with their verdict and reason.
