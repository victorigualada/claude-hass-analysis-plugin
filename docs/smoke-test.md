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
   uv run scripts/data_quality.py --dataset .claude/hass-analysis/data/smoke_fixture
   uv run scripts/correlate.py --dataset .claude/hass-analysis/data/smoke_fixture
   ```
   Both must print compact JSON summaries; `correlate.py` must report FDR
   q-values and skip counters.

## Live smoke (instance reachable)

Order matters — the write test is last and is answered **no** first.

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
   - then delete it manually in the HA UI (the plugin cannot delete — that is
     the point).
8. Grep the whole session transcript for the MCP secret path — zero hits.
