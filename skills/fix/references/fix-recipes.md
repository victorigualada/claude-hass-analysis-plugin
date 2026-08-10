# Fix recipes — what the API can do (and the honest boundary)

The default is to perform the fix. This file is the map of what that means
per finding type. If a fix is not here, check `ha_search_tools` before
concluding it needs the UI — the tool surface is large and grows.

## API-doable (do it; do NOT send the user to the UI)

| Finding | Action | Class |
|---|---|---|
| Dead device, all entities unavailable | `ha_remove_device(device_id)` — or better first: `ha_set_device(device_id, disabled_by="user")` | destructive / write |
| Orphaned entities (registry entry, no provider) | find with `ha_get_system_health(include="dead_entities")` → `ha_remove_entity` | destructive |
| Stale/duplicate config entry (ESPHome device gone, old integration) | `ha_remove_helpers_integrations(target=<entry_id>, confirm=True)` | destructive |
| Integration erroring in a loop (SessionTimeout etc.) | disable the config entry: `ha_set_integration`/config-entry disable — reversible, stops the log flood instantly | write |
| Integration needs a reload after a config change | `ha_call_service` → `homeassistant.reload_config_entry` (or the integration's own reload) | write |
| Repair item that is noise | `ha_call_service(ws_command="repairs/ignore_issue", data={domain, issue_id, ignore: true})` | write |
| Pending restart (HACS/add-on update) | `ha_restart` (run `ha_get_system_health(include="config_check")` first) | write |
| Automation referencing a missing service/entity | `ha_config_get_automation` → patch → `ha_config_set_automation` (diff first, HA-A14) | surgical |
| Broken template in an automation/helper | same patch flow; for helpers `ha_config_set_helper` | surgical |
| Broken template in a dashboard card | `ha_get_dashboard` → backup → patch that card's field → `ha_config_set_dashboard` → readback | surgical |
| Entity spamming the recorder | exclude it from recorder (config change) or hide/disable it: `ha_set_entity(hidden_by/disabled_by)` | write |
| Noisy sensor needing smoothing | create a `filter`/`threshold` helper via `ha_config_set_helper` | write |
| Entity without area / bad name | `ha_set_entity(area_id=..., name=...)` | write |
| Battery low | no API fix — but DO create the low-battery alert automation if wanted | write |

## Genuinely UI-only (say which limitation forces it)

- **Reauth flows** (SmartThings, cloud integrations): the credential prompt is
  an interactive config flow; the plugin must never handle credentials
  anyway. Click path: Settings → Devices & services → the integration →
  Reconfigure.
- **Adding/reconfiguring integrations** that need secrets or OAuth consent.
- **Zigbee/Z-Wave bindings, pairing, network operations** (Z2M frontend / ZHA
  panel) — outside HA's config API.
- **Vendor-cloud schedules** (thermostat app, robot vacuum app, Alexa/Google
  routines) — different system entirely.
- **Physical actions**: replace batteries, power-cycle a device, move a
  gateway.
- **Editing YAML-configured helpers/integrations**: no storage backend to
  write; give the file + the reload action.

## Irreversible (API-doable, strongest confirmation, never your idea)

`recorder.purge_entities` (via `ha_call_service`) and backup restore (via
`ha_manage_backup`) both work through the API. They are irreversible: a purge
destroys the substrate of every future analysis, a restore rolls the whole
instance back. Rules: never propose one — only execute when the user asked;
name the exact scope (which entities, which date range, which backup), state
plainly that no undo exists, offer a backup first where that helps; approve
with `irreversible:<scope>`; never inside an `--all` sweep.

## Blast-radius checks before a removal

1. `ha_search` config-body for the device/entity ids → automations, scripts,
   scenes, dashboards referencing them (a removal that breaks three
   automations must be reported BEFORE the approval, not after).
2. `ha_get_device` → how many entities disappear with it.
3. State it plainly: recorder history survives the removal but becomes
   orphaned (no entity to attach it to); re-adding the device recreates
   entities with new ids unless the integration restores the unique_id.

## Surgical edit protocol (dashboards, automations, helper configs)

Whole-blob writes are how config gets destroyed. Always:

1. Read the current blob and write it verbatim to
   `.claude/hass-analysis/backups/<kind>-<id>-<ts>.json`.
2. Patch **only** the target field in memory; every other key stays
   byte-identical (custom cards, wallpanel/navbar blocks and any unknown keys
   are preserved by construction, not by hand-copying).
3. Show a diff of just the changed lines — never dump the whole config.
4. Approval → sentinel → write → readback and compare the untouched keys
   against the backup. Any unexpected difference is a failed fix: restore
   from the backup and report.

## Template-hardening cheatsheet (the usual culprits)

An `unavailable`/`unknown` state reaching a filter is the most common log
flood:

```jinja
{{ states('sensor.x') | round(1) }}                  {# raises on unavailable #}
{{ states('sensor.x') | float(0) | round(1) }}       {# safe, numeric default #}
{{ states('sensor.x') if has_value('sensor.x') else '—' }}   {# safe, display #}
```

For a card's `secondary`/`state` field prefer the `has_value()` guard (shows
a placeholder); for numeric comparisons prefer `| float(default)` chosen so
the comparison fails safe (AUT-26). Fix the template, and the log-error
counter drops to zero — verify with `ha_get_logs(source="system", search=<entity>)`.
