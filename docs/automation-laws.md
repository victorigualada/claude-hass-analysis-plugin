# Automation Laws — the AUT body

Rules every automation, helper, alert, or blueprint generated *or patched* by
this plugin must follow. Referenced by Iron Law HA-A13. A surgical patch is
held to these laws in the region it touches: it never introduces a new
violation, and pre-existing violations elsewhere in the blob are reported
rather than silently rewritten.

## Provenance

Two cross-checked investigations:

- **[VENDORED]** — the `home-assistant-best-practices` skill vendored inside
  ha-mcp v8 (served live by `ha_get_skill_guide`; on-disk copy under the uv
  cache: `.../ha_mcp/resources/skills-vendor/skills/home-assistant-best-practices/`
  with SKILL.md, 13 reference files, and `evals/evals.json`).
- **[OFFICIAL]** — home-assistant.io documentation (trigger/condition/script/
  mode/templating/troubleshooting/timer/blueprint/organizing pages).
- **[COMMUNITY]** — community.home-assistant.io consensus threads, notably
  "Why and how to avoid device_ids in automations and scripts" (t/605517), the
  numeric_state-unavailable WTH (t/471458), timer-restart threads (t/219481,
  t/595017), and the template render-rate guide (t/710162).

Each law carries a **Mechanical check** status: `yes` = grep/parseable on
generated YAML, `partial` = heuristic, `no` = knowledge the generator must hold.
The mechanical subset is implemented in
`hooks/scripts/automation-yaml-verifier.sh`; the full doctrine (with worked
examples) lives in `skills/automation-authoring/references/`.

## Version-removal lint table

| Removed / renamed | Version | Replacement |
|---|---|---|
| `color_temp` (mireds), `kelvin`, `min_mireds`, `max_mireds` | 2026.3 | `color_temp_kelvin` |
| `entered_home`/`left_home` device triggers, `is_home`/`is_not_home` device conditions | 2026.5 | `state` trigger/condition with `to: home` / `to: not_home` |
| Legacy per-domain template platform (`- platform: template` + `sensors:` + `value_template:`) | 2026.6 | Template helper via config flow |
| Pre-2026.7 purpose-specific trigger keys (`battery.low`, `vacuum.docked`, `timer.time_remaining`, …) and trigger `behavior: any\|last` | 2026.7 | Renamed keys; `behavior: each\|first\|all` |

## Triggers

- **AUT-1** — `entity_id` always, `device_id` never (triggers, conditions,
  targets). Allowlist exception: entity-less remotes (ZHA via `device_ieee`
  event trigger, Zigbee2MQTT device triggers). Device IDs are opaque and change
  when a device is re-paired — automations break silently. [COMMUNITY t/605517]
  **Mechanical check**: yes — `device_id:` / `platform: device` / `- trigger: device`.
- **AUT-2** — Every `trigger: state` pins intent with at least one of `to:`,
  `from:`, `not_to:`, `not_from:`, `attribute:`. Without them the trigger also
  fires on attribute-only changes (e.g. `last_seen`). [OFFICIAL /triggers/state/]
  **Mechanical check**: yes.
- **AUT-3** — Unavailable-guard on every numeric/state trigger:
  `unavailable → value` counts as a threshold crossing and fires falsely on
  every restart/reconnect. Use `not_from: ["unknown", "unavailable"]` or a
  `trigger.from_state` guard condition. [COMMUNITY t/471458]
  **Mechanical check**: yes.
- **AUT-4** — Multi-trigger automations give each trigger a readable `id:` and
  branch via `condition: trigger` / `choose` with a `default:` (unhandled-id
  fallthrough is silent). [OFFICIAL trigger docs; VENDORED automation-patterns]
  **Mechanical check**: yes.
- **AUT-5** — Modern vocabulary: plural `triggers:`/`conditions:`/`actions:`,
  in-item `trigger:` (not `platform:`), `action:` (not `service:`);
  purpose-specific triggers (2026.7) over generic ones where they exist.
  [VENDORED SKILL.md]
  **Mechanical check**: yes.
- **AUT-6** — No version-dead keys (table above). [VENDORED; dated removals]
  **Mechanical check**: yes — versioned lint table.
- **AUT-7** — No `time_pattern` polling where a state change can trigger the
  same thing; if used, no leading zeroes (`minutes: "01"` is invalid).
  [OFFICIAL /triggers/time_pattern/]
  **Mechanical check**: yes (zeroes) / partial (polling judgement).

## Conditions

- **AUT-8** — Native constructs over Jinja: `numeric_state`/`state`/`time`/`sun`
  conditions instead of templates. Native validates at load; a non-truthy
  template fails silently at runtime. When a template is unavoidable, use the
  shorthand string form. [VENDORED template-guidelines; OFFICIAL conditions]
  **Mechanical check**: yes — `| float >`-style comparisons, `now().hour`,
  `sun.sun`, `is_state(... and ...)` inside condition blocks.
- **AUT-9** — Time windows carry BOTH bounds. A one-sided `condition: time`
  anchors at midnight (`before: "21:00"` alone is true from 00:00). A night
  window is `after` + `before` in ONE time condition (spans midnight natively)
  — never "after sunset AND before sunrise" (never true on the same day).
  [OFFICIAL conditions; VENDORED automation-patterns]
  **Mechanical check**: yes.
- **AUT-10** — Explicit and/or wrappers. Conditions AND by default, triggers OR
  by default — the generator always emits explicit `condition: and`/`or` so the
  logic is visible. [OFFICIAL conditions]
  **Mechanical check**: yes (presence of explicit wrappers in generated output).

## Actions

- **AUT-11** — Entities under `target:`, parameters under `data:` — never
  `entity_id` inside `data:` (deprecated), never stray keys next to `action:`,
  never `device_id` in a service target. [VENDORED device-control]
  **Mechanical check**: yes.
- **AUT-12** — Every `wait_for_trigger`/`wait_template` has a `timeout:` and an
  explicit `continue_on_timeout` decision. The default `true` silently
  continues into actions that assumed success; when continuing, branch on
  `wait.completed`. [OFFICIAL script docs]
  **Mechanical check**: yes.
- **AUT-13** — `wait_template` only re-evaluates when a referenced entity
  changes — `now()` inside a wait_template sleeps forever. Time-based waits use
  `wait_for_trigger` with a time trigger. [OFFICIAL script docs]
  **Mechanical check**: yes — `now()`/`utcnow()`/`today_at(` inside `wait_template`.
- **AUT-14** — `wait_for_trigger` waits for a CHANGE and blocks if the state is
  already true; `wait_template` returns immediately if already true. Choose by
  semantics, not style. [VENDORED safe-refactoring]
  **Mechanical check**: no — knowledge.
- **AUT-15** — Response-returning actions (`weather.get_forecasts`,
  `calendar.get_events`, `todo.get_items`) carry `response_variable`.
  [VENDORED automation-patterns]
  **Mechanical check**: yes.
- **AUT-16** — `continue_on_error: true` only on genuinely optional
  side-effects (notifications), never on state-changing steps later steps
  depend on. [OFFICIAL script docs; VENDORED]
  **Mechanical check**: partial.
- **AUT-17** — `if/then` for binary branches, `choose` for ≥3 (first match
  wins; most specific first). [VENDORED automation-patterns]
  **Mechanical check**: partial.

## Mode & concurrency

- **AUT-18** — Explicit, deliberate `mode:` on every generated automation —
  never a silent default. [OFFICIAL /docs/automation/modes/]
  **Mechanical check**: yes — missing `mode:` key.
- **AUT-19** — The inverse mode-trap pair (joint heuristic): actions holding a
  `delay`/`wait` with a re-firable trigger and `mode: single` ⇒ the
  motion-light bug (run dropped mid-occupancy; must be `restart`). Inversely, a
  must-complete sequence (notify → lock) with `mode: restart` ⇒ a retrigger
  kills the in-flight run (must be `queued`/`single`). [OFFICIAL 0.113 release
  notes / motion_light blueprint; COMMUNITY t/541851]
  **Mechanical check**: yes — shape heuristic.
- **AUT-20** — `queued`/`parallel` always set a conscious `max:` (default 10
  silently drops runs). Intentional throttling is `single` +
  `max_exceeded: silent`. [OFFICIAL modes]
  **Mechanical check**: yes.

## Restart resilience

- **AUT-21** — No long waits (>10 min) encoded as `delay:`/`wait_*`/trigger
  `for:` — all die on HA restart or automation reload, and a long `for:` also
  resets on any momentary `unavailable` blip. [OFFICIAL trigger docs; VENDORED]
  **Mechanical check**: yes — parse durations against the threshold.
- **AUT-22** — Durable-delay pattern: a `timer` helper with `restore: true` plus
  a second automation triggered by `timer.finished`. Caveat: a timer expiring
  while HA is down never fires at startup ⇒ critical actions add a
  reconciliation trigger on `homeassistant: start`. Alternative: stamped
  `input_datetime` + elapsed-time gate. [OFFICIAL /integrations/timer/;
  COMMUNITY t/219481, t/595017]
  **Mechanical check**: yes — generated timers must carry `restore: true`.
- **AUT-23** — No `{{ now() - x.last_changed }}` duration math — same restart
  flaw as `for:` (`last_changed` is re-stamped at startup). [VENDORED]
  **Mechanical check**: yes.
- **AUT-24** — Don't recompute user-settable values on a
  `homeassistant: start` trigger — it overwrites manual overrides on every
  boot; let the helper restore. [VENDORED automation-patterns]
  **Mechanical check**: partial.

## Templates (when unavoidable)

- **AUT-25** — `states('x')` / `is_state()` / `has_value()`, never
  `states.sensor.x.state` dot-notation (raises when the entity isn't ready at
  startup). [OFFICIAL /docs/templating/states/]
  **Mechanical check**: yes.
- **AUT-26** — Numeric coercion always carries a default: `| float(0)` /
  `| int(0)`, never bare — the single most common runtime failure. Pick a
  default that fails safe for the comparison direction. [OFFICIAL templating]
  **Mechanical check**: yes.
- **AUT-27** — `variables:` renders sequentially: declare before reading. A
  forward read can be COMPLETELY silent (`x|length`, `x == y` → False with no
  log, no trace entry). [VENDORED automation-patterns]
  **Mechanical check**: yes — order parse within the block.
- **AUT-28** — Never iterate bare `states` / `states.domain` in templates — it
  listens to ALL state changes or gets rate-limited to one render per minute.
  Use `expand()` over an explicit group/list. [COMMUNITY t/710162]
  **Mechanical check**: yes.
- **AUT-29** — In multi-trigger automations, guard `trigger.event` with
  `trigger.platform == 'event'` — on non-event triggers, `in` on
  LoggingUndefined silently returns False. [VENDORED automation-patterns]
  **Mechanical check**: yes.

## Helpers

- **AUT-30** — Before writing any template sensor, check for a native helper:
  min_max, group, derivative, threshold (built-in hysteresis), trend,
  utility_meter, history_stats, integration, filter, statistics, schedule, tod,
  counter, timer, bayesian, mold_indicator. Decision matrix in
  `skills/automation-authoring/references/helpers.md`. [VENDORED helper-selection]
  **Mechanical check**: partial — high-signal greps (summed `states()` → min_max,
  OR'd `is_state()` → group, `now().weekday()` → schedule/tod).
- **AUT-31** — If no native helper fits: Template Helper via config flow
  (`ha_config_set_helper`), NEVER a `template:` YAML block, never the legacy
  per-domain platform (removed 2026.6). [VENDORED SKILL.md + evals]
  **Mechanical check**: yes.
- **AUT-32** — Never set `initial:` on `input_*` helpers — it forces that value
  on EVERY restart, wiping the user's state. Set `restore: true` on counters
  and timers that must survive restarts. [VENDORED helper-selection]
  **Mechanical check**: yes.
- **AUT-33** — Generated template entities carry `unique_id`, an
  `availability:` template, and a coherent `device_class`/`unit_of_measurement`
  trio, plus `state_class` when long-term statistics are wanted — without it
  the recorder writes no LTS and this plugin's own analysis wouldn't see them.
  [VENDORED template-guidelines]
  **Mechanical check**: yes.

## Identity, organization & validation

- **AUT-34** — Every generated automation carries: a stable unique `id:`
  (without it debug traces are NOT stored and on/off state doesn't survive
  restarts reliably), an `alias:` following `<Area> · <Subject> · <Behavior>`,
  and a `description:` citing the data insight that produced it (dataset id,
  effect, date). [OFFICIAL troubleshooting; VENDORED]
  **Mechanical check**: yes.
- **AUT-35** — `enabled: false` is NOT a valid top-level automation key — the
  automation loads as `unavailable`. To create disabled, use the registry path
  after creation. Per-trigger/condition/action `enabled:` is valid but
  evaluated once at load and cannot call `states()`. [VENDORED]
  **Mechanical check**: yes.
- **AUT-36** — A `generated` label plus a registry category on everything the
  plugin creates, so both the user and `/hass:fix` can find, audit or remove
  the plugin's own artifacts as a set. The label marks authorship, not
  ownership: a user automation that gets patched is never relabelled, and
  removing a `generated` artifact is destructive-tier like any other.
  [OFFICIAL /docs/organizing/]
  **Mechanical check**: partial — post-creation verification.
- **AUT-37** — Create, modify and remove through the config/registry API
  (`ha_config_set_*`, `ha_set_*`, `ha_remove_*`), never by writing
  `automations.yaml` or any config file, and never by touching `.storage/` —
  editing files on disk bypasses HA's validation and reload entirely.
  YAML-configured helpers have no storage backend: name the file and the
  reload action and stop. [VENDORED SKILL.md]
  **Mechanical check**: process — covered by both write pipelines.
- **AUT-38** — Every referenced entity is validated against the cached topology
  or `ha_search` before proposing — never guess an entity_id. [VENDORED
  dev-instance: "a guessed-entity_id failure costs more than the lookup"]
  **Mechanical check**: yes — topology.json cross-check.
- **AUT-39** — Post-action validation, by class: **created/patched automation
  or helper** → readback AND entity state ≠ `unavailable` (exactly how an
  invalid key manifests); **patched dashboard** → readback and diff the
  untouched keys against the pre-write backup, byte-identical; **removal** →
  the target no longer resolves and nothing beyond the stated blast radius is
  gone; **service call / reload / restart** → the observable effect (repair
  gone, log-error counter at zero, entity no longer `unavailable`). Templates
  are dry-run via `ha_eval_template` before persisting. The editor's "Run
  actions" SKIPS triggers and conditions — not a valid test of `trigger.id`
  branches. A failed verification stops the queue and is reported.
  [OFFICIAL troubleshooting]
  **Mechanical check**: yes.
- **AUT-40** — When the same automation shape is emitted ≥2–3 times with
  different entities: one blueprint + N configs. Blueprint rules: typed
  selectors on every input (never `text` for an entity), `!input` bound via
  `variables:` (never inside `{{ }}`), `default:` on tuning inputs but not on
  the controlled entity, `source_url` set, `homeassistant.min_version` set when
  using modern syntax (plural keys ≥2024.10.0, `action:` ≥2024.8.0, input
  sections ≥2024.6.0). [OFFICIAL blueprint schema; VENDORED blueprint-guide]
  **Mechanical check**: yes — blueprint lint.

## Hook subset

`hooks/scripts/automation-yaml-verifier.sh` enforces the cheap, unambiguous,
high-failure-cost subset: **AUT-1, 2, 3, 5, 6, 11, 12, 13, 18, 20, 21, 25, 26,
27, 28, 31, 32, 34, 35** (including the version-removal table). The remainder
is enforced by the `automation-authoring` skill (doctrine) and by the
validation steps of both write commands — `/hass:automate` (AUT-38/39 on
generated YAML) and `/hass:fix` (AUT-38 id resolution before acting, AUT-39
per-class verification after, and this subset re-checked on any patched
automation body before it is written). The vendored skill's
`evals/evals.json` cases are reused as generator regression fixtures in
`hooks/tests/`.
