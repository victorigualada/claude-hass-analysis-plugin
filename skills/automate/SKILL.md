---
name: hass:automate
description: Turn a validated insight into a Home Assistant automation, a routine helper sensor, or a deviation alert — full YAML shown, explicitly approved, then written via the sentinel-gated pipeline. The authoring write path (see /hass:fix for repairs and removals).
effort: high
argument-hint: "<insight or description> [--from <insight-doc>] [--type automation|helper|alert]"
---

# Insight → Instance (the authoring write path)

Scope: this command CREATES new artifacts from insights. Repairing,
disabling or removing existing objects is `/hass:fix` — same sentinel
machinery, its own approval token per action.

Everything here is governed by the approval protocol in
`automation-authoring` (references/identity-blueprints.md) and Iron Laws
HA-A1/A9/A13/A14. No step may be skipped or reordered.

## Step 1 — Ground the insight

From `$ARGUMENTS`: a fresh finding (this session), `--from` an insight doc in
`insights/`, or a free-text request. Load the pattern's context from
`cache/semantics.json` when labeled — the label names the artifact
("Routine · Going to bed"), and the dataset id/effect/date go into the
description (AUT-34 provenance).

## Step 2 — Consume the live best-practices guide (HA-A9)

Call `ha_get_skill_guide` for the best-practices skill BEFORE drafting — it is
versioned with the instance's ha-mcp and wins on current key names.

## Step 3 — Draft

Spawn **`automation-architect`** with the insight, the `--type`
(automation | helper | alert; default automation), the topology cache path,
and the proposals dir. It writes `proposals/<slug>.yaml` (the
`automation-yaml-verifier` hook fires on that write — the architect fixes any
findings before returning) and returns the slug + a 2-line rationale.

## Step 4 — Validate (AUT-38/39)

- Every entity_id in the proposal resolved against `cache/topology.json`;
  unknowns re-checked via `ha_search`; still unknown ⇒ back to the architect.
- **Then confirm every entity_id LIVE** — one render, before any approval is
  requested. The cache check alone can't protect a write: an entity deleted
  in HA still sits in a stale `topology.json`, passes resolution, and ships
  an automation that silently never fires.

  ```jinja2
  {% for e in ['<EID_1>', '<EID_2>'] %}{{ e }}|{{ 'MISSING' if states[e] is none else states(e) }}
  {% endfor %}
  ```

  `states[e] is none` is the existence test — `has_value()` conflates a
  deleted entity with a merely unavailable one, and unavailable is a normal
  state for a battery device. Any `MISSING` ⇒ back to the architect, and
  refresh the map.
- Every template dry-run via `ha_eval_template`.

## Step 5 — Show and ask

Show the user the **complete YAML** (or the full diff, when modifying an
existing automation — HA-A14), plus: what it does in one sentence, the insight
provenance, and the mode rationale. Ask with AskUserQuestion: **Create it /
Modify the draft / Discard**. No is a full answer — on Discard, delete or park
the proposal and stop. N artifacts require N approvals; there is no batch yes.

## Step 6 — Sentinel + write (only after an explicit yes)

```bash
printf '%s' '<slug>' > .claude/hass-analysis/.apply
```

Immediately call `ha_config_set_automation` (or `ha_config_set_helper` for
`--type helper`) with the slug present in the payload (alias/description).
The PreToolUse hook verifies and consumes the sentinel — one approval, one
write. If the hook denies (slug mismatch): fix the payload; never work around
the hook.

## Step 7 — Readback and label

- `ha_config_get_automation` readback; new entity state ≠ `unavailable`
  (AUT-39 — that state means an invalid key).
- Add the `generated` label + category via the registry (AUT-36).
- Report the created entity_id, and confirm it against the session ledger
  (HA-A17): the `instance_write` row for this slug is the record of what the
  instance received — `.claude/hass-analysis/audit/` holds it, and a
  `result: "error"` row means the readback above is describing something that
  did not land. For `--type helper`, note that future
  analyses now see the routine as a first-class signal.
- Close with the follow-up as an `AskUserQuestion`, not a sentence (HA-A18):
  a routine helper after an automation, an alert after a helper (`--type
  alert` triggers on the helper going off-schedule), or done. Each option
  names what it would create and what it would trigger on. The same applies
  to any modification of the artifact just created — a change of target,
  window or notified device is a mutation, and mentioning it in prose puts it
  outside the HA-A1 gate instead of in front of it.
