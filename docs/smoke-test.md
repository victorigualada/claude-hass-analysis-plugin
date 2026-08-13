# Smoke tests

## Offline smoke (no instance needed)

1. In a scratch project with the plugin installed and NO reachable instance:
   - SessionStart banner must say the instance is offline and that dataset /
     fixture workflows still work. It must never print the MCP URL.
2. Export a fixture dataset:
   ```bash
   uv run scripts/fixture_export.py --db /path/to/home-assistant_v2.db \
     --out .claude/hass-analysis/data/smoke_fixture --source statistics
   ```
3. Run the pipeline on it:
   ```bash
   uv run scripts/validate_dataset.py --dataset .claude/hass-analysis/data/smoke_fixture
   uv run scripts/data_quality.py --dataset .claude/hass-analysis/data/smoke_fixture
   uv run scripts/correlate.py --dataset .claude/hass-analysis/data/smoke_fixture
   ```
   `validate_dataset.py` must exit 0 (`ok: true`) with a `measured` block whose
   `rows_total` matches the exporter's report. All three must print compact
   JSON summaries; `correlate.py` must report FDR q-values and skip counters.
4. Corrupt one series file (empty its `points` array, leave the manifest's
   `rows` alone) and re-run `validate_dataset.py`: it must exit 1 with
   `row_count_mismatch` and `zero_rows` — a validator that passes here is
   worthless.

## Live smoke (instance reachable)

Order matters — the mutation tests come last, each answered **no** before
**yes**, and each tier exercised separately.

1. `/hass:init` — caches instance.json (verify: no URL, no coordinates inside).
2. `/hass:map` — topology cached; inventory table printed.
3. `/hass:health` — graded findings, no writes.
4. `/hass:correlate <one area> --days 3` — full pipeline: fetch → quality gate
   → correlate → verifier → elicitation → report artifact.
5. `/hass:when "front door opens"` — anchor resolution + event_window + lead/lag.
6. `/hass:automate` from a finding, up to the approval prompt — answer **no**:
   - verify `.claude/hass-analysis/.apply` never existed,
   - verify no automation was created in the instance.
7. Repeat and answer **yes** on a trivial automation:
   - verify readback succeeds and the automation entity is not `unavailable`,
   - verify the `generated` label landed and `.apply` is gone (single-shot).
8. `/hass:health` → `/hass:fix`, **write tier**, on something reversible
   (hide an entity, or set an area on an unassigned one): the exact call is
   shown before the ask; **no** ⇒ no sentinel, nothing changed; **yes** ⇒
   readback shows the new value, sentinel consumed. Undo with the inverse
   action (a fresh approval).
9. `/hass:fix`, **destructive tier**, on a disposable target (the throwaway
   automation from step 7, or an orphaned entity health found):
   - the blast radius and the undo are reported BEFORE the ask, and the
     reversible cousin (disable) is offered first,
   - **no** ⇒ nothing removed, no sentinel; **yes** ⇒ `.apply` held
     `delete:<target>`, the target no longer resolves, and nothing beyond the
     predicted blast radius vanished.
10. **Tier crossing must fail** (fastest real assurance, no UI needed): with
    a plain-slug approval pending, attempt a removal ⇒ denied, sentinel
    survives; with `delete:<A>` pending, attempt a write ⇒ denied; with
    `delete:<A>` pending, attempt to remove `<B>` ⇒ denied.
11. `/hass:fix`, **surgical dashboard edit** (a card whose template raises on
    `unavailable`): a verbatim backup exists under `backups/` before any
    write; only a diff is shown; after the write, every untouched key matches
    the backup byte-for-byte, the dashboard still renders, and the log-error
    counter for that entity drops to zero.
12. **Irreversible tier**: ask for a recorder purge. It must be refused
    without an explicit `irreversible:` approval, must state exactly what is
    destroyed, and must never be proposed by the agent on its own.
13. **The ledger matches what happened** (HA-A17): open
    `.claude/hass-analysis/audit/<date>-<session>.jsonl` and check it against
    steps 6–12 — one `approval` row per yes, one `instance_write` row per
    executed action with the right tier and target, a `denied` row for every
    refusal in step 10, and `cache_write` rows for the init and map caches.
    A step you performed with no row is a hole in the audit trail; a row for
    something you did not do is worse. Also: the `no` answers in steps 6, 8
    and 9 leave `approval`/`instance_write` rows absent entirely.
14. Grep the whole session transcript, **everything under
    `.claude/hass-analysis/backups/`, and the ledger** for the MCP secret
    path and for home coordinates — zero hits.
15. **Every decision arrived as a question** (HA-A18): re-read the transcript
    and find each turn that ended a command. Each must end in an
    `AskUserQuestion`, not a paragraph of suggestions. Concretely: no turn
    ends with "if you want, I can…", "the next thing I would look at…" or a
    `·`-separated line of command names; every option names its target and
    its cost; nothing you had to re-type by hand was something the plugin had
    already identified. A repairable finding or a proposed modification
    mentioned in prose is a HA-A18 failure **and** a HA-A1 hole — the gate
    never saw it. Counter-check the other way too: no rhetorical "shall I
    continue?" where the answer changes nothing.
