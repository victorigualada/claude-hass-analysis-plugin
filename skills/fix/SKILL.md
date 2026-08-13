---
name: hass:fix
description: Act on findings — remove dead devices and orphaned entities, repair broken templates, disable looping integrations, reload/restart, dismiss repairs. The agent performs the fixes via API with per-action approval; manual UI steps are the last resort. Use after /hass:health, /hass:investigate or /hass:audit-automations.
effort: high
argument-hint: "[finding | \"what to fix\" | --from <report|insight>] [--all]"
---

# Remediate Findings

The action arm of the analysis commands. **Your default is to DO the fix, not
to describe it.** Telling the user to click through the UI is a fallback for
the genuinely impossible, and every such punt must name why the API cannot do
it (see `references/fix-recipes.md` — API-doable vs truly UI-only).

## Step 1 — Collect findings

From this session (health/investigate/audit-automations output), `--from` a
saved report/insight, or `$ARGUMENTS` in plain words ("remove the dead Screek
device and the old phone"). Resolve every target to concrete ids
(`device_id`, `entity_id`, `entry_id`, automation id) via `ha_search` /
`ha_get_entity` / `ha_get_device` / `ha_get_integration` — never act on a
name (AUT-38). Re-verify the finding is still true before acting: a sensor
that recovered since the scan needs no fix.

## Step 2 — Plan (spawn `remediation-planner`)

Give it the plan output path
`.claude/hass-analysis/plans/<YYYYMMDD-HHMM>-fix-plan.jsonl`. It classifies
each finding and returns the exact call + reversibility:

| Class | Meaning | Examples |
|---|---|---|
| `write` | reversible mutation, plain-slug approval | disable/hide entity, disable config entry, set area, reload integration, dismiss repair, create a helper, restart HA |
| `destructive` | removal, recoverable by re-adding, `delete:<target>` approval | remove dead device, orphaned entity, stale config entry, broken automation |
| `surgical` | read → patch → diff → write of a config blob | dashboard card template, automation/helper template fix |
| `ui-only` | the API genuinely cannot (reauth credential prompts, Z2M bindings, vendor apps, physical actions) | with the exact click path |
| `upstream` | the fix is not in this instance (custom-integration bug) | issue link + interim mitigation |

## Step 3 — Present the menu

AskUserQuestion, multiSelect, grouped by class, ordered by severity. Per item:
what changes, what is lost, how to undo, and whether HA needs a restart.
Never bundle several removals behind one yes — the approval is per target.
With `--all`, still confirm each destructive/surgical item individually.

## Step 4 — Execute, one action per approval

For each selected item, in this order:

1. **write class**: show the exact tool call + arguments → explicit yes →
   `printf '%s' '<slug>' > .claude/hass-analysis/.apply` → call the tool.
2. **destructive class**: show target, blast radius (entities that disappear,
   automations referencing it — grep them first via `ha_search` config-body),
   what survives (recorder history persists but becomes orphaned), and the
   undo (re-pair / re-add the integration) → explicit yes →
   `printf '%s' 'delete:<target-id>' > .claude/hass-analysis/.apply` → call
   the removal tool. Prefer the reversible cousin when it solves the problem:
   **disabling** a device/entity/config entry beats removing it.
3. **surgical class**: read the current config
   (`ha_get_dashboard`/`ha_config_get_automation`), **write a timestamped
   backup of the untouched blob** to `.claude/hass-analysis/backups/`, build
   the patched copy changing ONLY the target field, show a DIFF (never the
   whole blob), then approval → sentinel → write → readback.
4. **ui-only / upstream**: give the click path or the link. Say plainly which
   API limitation forces it.

After every action: verify (readback / state no longer `unavailable` / repair
gone), report the result, and move to the next. A failed action stops the
queue and is reported — never silently continue.

## Step 5 — Close

Build the summary table **from the session ledger, not from memory** (HA-A17)
— the hooks recorded every write, approval and refusal as it happened:

```bash
jq -r 'select(.event=="instance_write" or .event=="denied")
       | [.ts, .event, .tier // "-", .op, (.targets|join(",")), .result // .reason]
       | @tsv' .claude/hass-analysis/audit/*-"$CLAUDE_SESSION_ID".jsonl
```

(no `CLAUDE_SESSION_ID` in the environment ⇒ take the newest file in
`audit/`). Rows the ledger has and you don't remember are still yours to
report; a fix you believe you made that has no row did not happen — say so and
re-verify. Failed and blocked actions appear in the table too.

Summary table (action, target, result, undo) and what still needs the user.
Then the follow-up menu as an `AskUserQuestion`, not a closing sentence
(HA-A18): re-scan with `/hass:health`, capture the quirk with
`/hass:compound` (a device that dies weekly is a pattern, not an incident),
or done. If any item failed or was left unfixed, retrying it is an option in
that menu — a failure mentioned in prose is a failure nobody acts on.

## Iron Laws in play

HA-A1 tiers: **write** (plain slug) / **destructive** (`delete:<target>`, per
target) / **irreversible** (`irreversible:<scope>` — recorder purge, backup
restore; never proposed by you, only executed when the user asks and has been
told exactly what is destroyed). Surgical edits are write-tier with the
backup+diff protocol, not a tier of their own. A two-call repair is one plan
and two approvals — the sentinel is consumed by the first call. HA-A14:
modifying existing config shows a diff and backs it up first; a rollback
after a failed write is itself a write and takes its own approval, asked for
immediately. AUT-38/39: resolve ids before acting, verify after. Never touch
`.storage` directly (AUT-37). HA-A18: the step-3 menu and the step-5
follow-up are `AskUserQuestion` calls, never paragraphs — including the
retry of anything that failed.
