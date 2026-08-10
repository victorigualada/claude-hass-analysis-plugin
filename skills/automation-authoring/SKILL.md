---
name: automation-authoring
description: The AUT law body and the write-approval protocol for generating Home Assistant automations, helpers, alerts, and blueprints from insights. Auto-loaded into automation agents.
user-invocable: false
---

# Automation Authoring

Doctrine for everything the plugin writes into the instance. Full catalogue
with sources: `docs/automation-laws.md` (AUT-1..40). Theme references in
`references/` beside this file. Non-negotiable meta-rules:

1. **Consume `ha_get_skill_guide` first** (Iron Law HA-A9) — the instance's
   vendored best-practices skill is live and versioned with ha-mcp; it wins on
   conflicts about current key names.
2. **No write without the sentinel** (HA-A1). For authored artifacts: draft →
   `proposals/<slug>.yaml` (the verifier hook fires) → validate entities →
   show FULL YAML → explicit user yes → write `.apply` sentinel containing the
   slug → call the write tool with the slug present in the payload → readback.
   Remediation writes (`/hass:fix`) use the same sentinel — a plain slug for
   a change, `delete:<target>` for a removal — and approvals never escalate
   between the two.
3. **Never guess an entity_id** (AUT-38) — every referenced entity checked
   against `cache/topology.json` or `ha_search`.

## The laws you will violate if you don't think (top traps)

- **AUT-1** entity_id, never device_id (device ids change on re-pairing).
- **AUT-2/3** pin state-trigger intent (`to:`/`not_from:`) AND guard
  unavailable — `unavailable → value` fires falsely on every restart.
- **AUT-8/9** native conditions over Jinja; time windows with BOTH bounds
  (one-sided `before:` anchors at midnight; "after sunset AND before sunrise"
  is never true the same day).
- **AUT-18/19** choose `mode:` for the retrigger shape: delay/wait in actions
  + re-firable trigger ⇒ `restart` (motion-light); must-complete sequence ⇒
  `queued`/`single` (restart kills in-flight runs).
- **AUT-21/22** no waits >10 min via delay/for/wait — they die on restart;
  durable pattern = timer helper (`restore: true`) + `timer.finished`
  automation + `homeassistant: start` reconciliation for critical actions.
- **AUT-26/27** `| float(0)` always; `variables:` declare-before-read (forward
  reads can fail COMPLETELY silently).
- **AUT-30/31** helper-first: threshold (hysteresis!), derivative, trend,
  history_stats, tod, bayesian... before any template sensor; template
  helpers via `ha_config_set_helper` config flow, never `template:` YAML.
- **AUT-34** id + `alias: <Area> · <Subject> · <Behavior>` + description
  citing the insight (dataset id, effect, date) — provenance is the user's
  audit trail.
- **AUT-6** version-dead keys table (mireds 2026.3, entered_home 2026.5,
  legacy template platform 2026.6, behavior any|last 2026.7).

## Insight → artifact shapes

| `--type` | Shape | Write tool |
|---|---|---|
| `automation` | trigger/condition/action from the verified pattern; name and description from the user's label | `ha_config_set_automation` |
| `helper` | the pattern materialized as an entity — template `binary_sensor` (with `unique_id`, `availability:`, AUT-33) or a native helper (`tod` for time bands, `threshold`, `history_stats`) | `ha_config_set_helper` |
| `alert` | deviation guardian: an automation that notifies when the labeled routine breaks (didn't happen by its usual band's end / fired at an unusual time). Prefer triggering on the routine helper sensor if one exists | `ha_config_set_automation` |

## Post-write validation (AUT-39)

Readback with `ha_config_get_automation` (or helper get), AND check the new
entity's state is not `unavailable` (exactly how an invalid key manifests).
Dry-run any template via `ha_eval_template` BEFORE persisting. Remember the
editor's "Run actions" skips triggers/conditions — never claim a
`trigger.id` branch was tested that way.

## References

- `references/triggers-conditions.md` — AUT-1..10 with worked YAML
- `references/actions-mode-resilience.md` — AUT-11..24
- `references/templates-helpers.md` — AUT-25..33 + helper decision matrix
- `references/identity-blueprints.md` — AUT-34..40 + approval protocol detail
