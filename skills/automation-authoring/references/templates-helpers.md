# Templates & helpers (AUT-25..33) — worked examples

## Template safety (when a template is genuinely unavoidable)

```jinja
{{ states('sensor.temp') | float(0) > 21 }}     {# function form + default #}
```

- `states('x')`, `is_state()`, `state_attr()`, `has_value()` — NEVER
  `states.sensor.x.state` dot-notation (raises at startup before the entity
  exists, AUT-25).
- Every `| float` / `| int` carries a default (AUT-26). Pick it to FAIL SAFE
  for the comparison direction: for `> 21` turning heating OFF, default 0
  keeps heating off on bad data; for a freeze alarm `< 5`, default 99.
- `variables:` render sequentially top-down (AUT-27). A key reading a
  later-declared key can fail COMPLETELY silently (`x == y` → False, no log,
  no trace entry — `| int(0)` does not save an undefined NAME).
- Never iterate bare `states`/`states.domain` (AUT-28) — it listens to every
  state change in the house or gets rate-limited to one render per minute.
  `expand('group.bedroom_sensors')` or explicit lists.
- Multi-trigger templates touching `trigger.event` guard with
  `{{ trigger.platform == 'event' and ... }}` (AUT-29) — on other platforms
  `'x' in trigger.event.data` silently returns False.

## AUT-30 — helper-first decision matrix

Before ANY template sensor, check this table (from the vendored
best-practices skill):

| Need | Helper (config flow) |
|---|---|
| sum / mean / min / max of sensors | `min_max` |
| any-on / all-on of binaries | `group` |
| rate of change | `derivative` |
| threshold crossing WITH hysteresis | `threshold` (raw numeric_state triggers have none) |
| trending up/down | `trend` (min_gradient is per SECOND: 0.001°/s ≈ 3.6°/h) |
| consumption per period | `utility_meter` |
| time-in-state ("heating ran 3h today") | `history_stats` |
| power → energy | `integration` |
| smoothing / spike rejection | `filter` |
| average over a time window | `statistics` |
| weekly schedule | `schedule` |
| time-of-day band (cross-midnight OK) | `tod` |
| count events | `counter` |
| countdown | `timer` (`restore: true`) |
| multi-signal probabilistic inference | `bayesian` (YAML probs 0–1; UI uses %) |

`history_stats` is also the fix for chatty sensors that overflow the
1000-row fetch cap — it summarizes on the instance side.

## AUT-31/33 — the routine-sensor pattern (insight → entity)

Materialize a user-labeled pattern as a first-class entity via
`ha_config_set_helper` (config flow — NEVER `template:` YAML, never the
legacy per-domain platform, removed 2026.6):

```python
ha_config_set_helper(
  helper_type="template", name="Routine · Going to bed",
  config={
    "next_step_id": "binary_sensor",
    "state": "{{ is_state('binary_sensor.bedroom_motion', 'on')
                 and now().hour >= 22
                 and is_state('light.living_room', 'off') }}",
    "availability": "{{ has_value('binary_sensor.bedroom_motion') }}",
  })
```

Requirements (AUT-33): the helper flow supplies `unique_id`; you supply
`availability:` (without it, unknown states propagate as errors), a coherent
`device_class`/`unit` pair when numeric, and `state_class: measurement` when
long-term statistics are wanted — without `state_class` the recorder writes
NO statistics and this plugin's own long-window analysis cannot see the
routine sensor.

For pure time-band routines prefer the purpose-built `tod` helper over a
template (cross-midnight native):

```python
ha_config_set_helper(helper_type="tod", name="Routine window · Night",
  config={"after_time": "22:00:00", "before_time": "07:00:00"})
```

## AUT-32 — restart behavior of helpers

- NEVER `initial:` on `input_*` — it forces that value on EVERY restart,
  silently wiping the user's state.
- `counter`/`timer` that must survive restarts: `restore: true`.
