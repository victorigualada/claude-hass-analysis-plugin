---
name: hidden-controllers
description: The catalogue of control layers invisible or semi-visible to the recorder — actor attribution, HA automations/scripts/scenes, derived entities, ESPHome on-device logic, external engines, vendor-cloud schedules, Zigbee bindings, integration artifacts — and how to check each. Auto-loaded into provenance and verification agents.
user-invocable: false
---

# Hidden Controllers & Provenance

The recorder shows WHAT changed; the cause frequently lives outside it. No
finding reaches the user without sweeping these layers (Iron Law HA-A15).
Output of a sweep = the **provenance pack** (format at the bottom).

## Layer 1 — Actor attribution (who did it)

Every logbook entry carries context: `context_user_id` (human via UI/app —
resolve WHICH user), a parent automation/script context (which one, chained
from what), or **no context** (physical control, device-initiated,
integration push). Check: `ha_get_logs` `source="logbook"` entity-scoped,
non-compact.

For repeated events, compute the **actor mix**: % human (per user), %
automation (per automation), % contextless. Interpretation shifts entirely:
80% manual = human routine (elicit, don't automate against it); 95% one
automation = mechanical link (the automation IS the correlation); high
contextless on a switch = physical use or an on-device/vendor layer below.

## Layer 2 — HA-side controllers

- **Automations/scripts/scenes touching the entity**: read the prebuilt
  reverse index `cache/automation_refs.json` when present — union
  `by_entity[eid]` + `by_device[device_id]` + `by_area[area]` (HA's own
  device-page resolution; the builder can't fold device/area into by_entity
  because topology.json has no device_id). No file ⇒ fall back to a live
  `ha_search` config-body search (`search_types: ["automation", "script",
  "scene"]`). Either way, an automation touching BOTH sides of a candidate
  pair — A in a `trigger`, B in an `action` of one `ref` — is a common cause
  (verifier kills the pair as a statistical finding; reports it as a
  mechanical link instead). **Honesty**: if the index reports
  `unresolved_templates > 0`, "no controller found" is UNVERIFIED, not
  "none" — dynamic `entity_id` templates are unindexed. The index covers
  automations/scripts/scenes only; search helpers live (next bullet).
- **Helpers deriving from it**: template/derivative/threshold/trend/
  utility_meter helpers referencing the entity (`ha_search` helpers).
- **Schedule/tod helpers** gating automations that touch it.

## Layer 3 — Derived entities (the r≈0.99 trap)

A pair where B is COMPUTED from A is a definition, not a finding
(feels-like ← outdoor temp; power ← current×voltage; any template sensor).
Checks, cheap→deep:
1. **Same device**: `ha_get_entity` → both entities share `device_id` ⇒ flag
   "same physical device — internally derived or shared sensor". Near-perfect
   r (>0.97) between same-device entities is derivation until shown otherwise.
2. **Template/helper config references** the partner entity (Layer-2 search).
3. **Integration semantics**: weather/climate integrations publish derived
   members (apparent_temperature, dew point); name-pattern + same integration.
Verdict for these: **DERIVED** — excluded from findings, noted once.

## Layer 4 — On-device logic (ESPHome and friends)

ESPHome devices run control HA never sees: `on_press:`/`on_value:`/
`on_boot:` automations, `interval:`, `climate:` (on-device PID thermostat!),
`output` inversions, lambdas. ALSO data-shape distortion: sensor `filters:`
(`throttle`, `delta:`, `sliding_window_moving_average`, `debounce`) change
event density and timing — a "quiet" series may be a throttled one, and lag
estimates inherit the filter delay.

How to check:
1. Is the entity ESPHome? `ha_get_entity` → `platform: esphome` (also
   `tasmota`, `shelly` — Shelly relays have on-device schedules and detached
   mode; Tasmota has Rules/Timers).
2. Find the device config: `cache/sources.json` → `esphome_config_dir`
   (asked once by /hass:init; typically a local git repo or the HA
   `config/esphome/` dir if mounted). Grep the device's YAML (filename ≈
   device name) for: `on_`, `interval:`, `climate:`, `filters:`, `lambda`.
3. No config available ⇒ say so explicitly in the pack: "ESPHome device,
   on-device logic UNVERIFIED" — an honest unknown, not a pass.

## Layer 5 — External automation engines

Node-RED, AppDaemon, Pyscript act via API; their actions are NOT HA
automations (contexts don't resolve to automation entities). Check presence
once per instance: `ha_get_addon` list (cached in `sources.json.engines`).
If present and a candidate pair has contextless-but-patterned actuation:
flag "external engine present — flows not inspectable via MCP; ask the user
to check <engine> for flows touching <entities>".

## Layer 6 — Vendor-cloud & in-device schedules

Thermostat schedules (Tado/Nest/Ecobee), vacuum schedules, water-heater
anti-legionella cycles, Tuya scenes, **Alexa/Google routines** — state
changes with no HA-side cause at all. Signals: cloud-polling integration
(`ha_get_entity` platform + `ha_get_integration`), rigid clock-time
regularity in the events (same minute daily — check anchor-time dispersion),
contextless actuation. Not machine-checkable beyond the signals ⇒ the pack
carries "vendor-schedule candidate — confirm in the <vendor> app", and
elicitation asks the user directly.

## Layer 7 — Zigbee direct bindings

Z2M/ZHA devices can be bound switch→light directly: actuation bypasses HA
entirely (contextless, instant, no automation). Signal: contextless light
changes within <1s of a Zigbee switch event. Not inspectable via MCP —
direct the user to Z2M frontend (device → Bind tab) / ZHA cluster bindings.

## Layer 8 — Integration & recorder artifacts

- **MQTT retained messages** replay on HA restart → fake "events" at boot.
  Cross-check event timestamps against HA start times (`ha_get_logs`
  system/logbook for Home Assistant start) — events clustering at boots are
  artifacts (`transitions()` already drops unavailable→X, this catches the
  rest).
- **Reconnect dumps**: cloud/hub integrations replay stale states on
  reconnect — bursts after an unavailable gap are suspect.
- **Recorder filters**: entity in the registry with ZERO recorder rows ⇒
  possibly `recorder:` excluded, NOT dead — report as "unrecorded
  (possibly filtered)", distinct from `always_unavailable`.
- **Polling cadence**: `scan_interval`-driven integrations quantize event
  times — lags below the polling period are unresolvable; say so instead of
  reporting a spurious "lag".

## The provenance pack (per entity or pair)

```
entity: <id>  platform: <esphome|mqtt|tuya|...>  device: <device_id> (shared with: [...])
actor_mix (last Nd): human 12% (victor 10%, guest 2%) · automation 71% (automation.x 71%) · contextless 17%
ha_controllers: [automation.x (trigger), script.y (action), template sensor.z derives from it]
derived: <none | DERIVED-from sensor.a (same device + template ref)>
on_device: <n/a | esphome: on_value→relay + throttle 60s filter | UNVERIFIED (no config access)>
engines: <none present | node-red present (flows uninspected)>
vendor_schedule: <no signal | candidate: daily 07:30±1min, cloud platform>
artifacts: <none | 3 events coincide with HA restarts | unrecorded-possibly-filtered>
```

Unknowns are stated as unknowns — "UNVERIFIED" is a valid, honest value that
downgrades confidence; silence is not.
