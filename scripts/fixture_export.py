# /// script
# requires-python = ">=3.11"
# dependencies = ["pandas>=2.2", "numpy>=1.26"]
# ///
"""Export a Home Assistant recorder SQLite DB into the dataset contract.

Dev/test bridge: makes every analysis script runnable offline against a real
recorder schema (states/states_meta for history, statistics/statistics_meta
for long-term statistics) without a live instance or MCP.

The DB is opened READ-ONLY via a sqlite3 URI — the sqlite3 CLI may fail under
sandboxes where the Python URI form works.

Example:
    uv run scripts/fixture_export.py --db home-assistant_v2.db \
        --out .claude/hass-analysis/data/fixture_stats --source statistics --limit-entities 20
"""

from __future__ import annotations

import argparse
import json
import sqlite3
from datetime import datetime, timezone
from pathlib import Path
from zoneinfo import ZoneInfo

BINARY_DOMAINS = {"binary_sensor", "switch", "lock", "input_boolean", "cover", "light"}
BINARY_STATES = {"on", "off", "home", "not_home", "open", "closed", "locked", "unlocked",
                 "true", "false", "detected", "clear"}
NANISH = {"unavailable", "unknown", "none", ""}


def infer_kind(entity_id: str, sample_states: list[str]) -> str:
    domain = entity_id.split(".", 1)[0]
    values = [s for s in sample_states if s and s.lower() not in NANISH]
    if domain in BINARY_DOMAINS or (values and all(v.lower() in BINARY_STATES for v in values)):
        return "binary"
    numeric = 0
    for v in values:
        try:
            float(v)
            numeric += 1
        except ValueError:
            pass
    if values and numeric >= len(values) * 0.9:
        return "numeric"
    return "categorical"


def iso(ts_epoch: float, tz: ZoneInfo) -> str:
    return datetime.fromtimestamp(ts_epoch, tz=timezone.utc).astimezone(tz).isoformat()


def export_history(con, out: Path, tz: ZoneInfo, entities: list[str] | None,
                   limit_entities: int) -> list[dict]:
    q_meta = "SELECT metadata_id, entity_id FROM states_meta"
    metas = {row[1]: row[0] for row in con.execute(q_meta)}
    chosen = entities or sorted(metas)[:limit_entities]
    manifest_entities = []
    for eid in chosen:
        mid = metas.get(eid)
        if mid is None:
            continue
        rows = con.execute(
            "SELECT last_updated_ts, state FROM states "
            "WHERE metadata_id = ? AND last_updated_ts IS NOT NULL ORDER BY last_updated_ts",
            (mid,),
        ).fetchall()
        if not rows:
            continue
        states = [r[1] if r[1] is not None else "unknown" for r in rows]
        kind = infer_kind(eid, states[:200])
        series = {"entity_id": eid, "kind": kind, "unit": None,
                  "points": [[iso(r[0], tz), s] for r, s in zip(rows, states)]}
        fname = f"series/{eid}.json"
        (out / fname).parent.mkdir(parents=True, exist_ok=True)
        (out / fname).write_text(json.dumps(series))
        manifest_entities.append({
            "entity_id": eid, "domain": eid.split(".", 1)[0], "device_class": None,
            "unit": None, "kind": kind, "area": None, "rows": len(rows),
            "truncated": False, "file": fname,
        })
    return manifest_entities


def export_statistics(con, out: Path, tz: ZoneInfo, entities: list[str] | None,
                      limit_entities: int) -> list[dict]:
    metas = {
        row[1]: (row[0], row[2], bool(row[3]))
        for row in con.execute(
            "SELECT id, statistic_id, unit_of_measurement, has_mean FROM statistics_meta"
        )
    }
    if entities:
        chosen = entities
    else:
        # Prefer real sensor entities with mean statistics — external statistic
        # ids (edata:*, energy:*) are sum-only and useless for correlation.
        ranked = sorted(metas, key=lambda s: (not s.startswith("sensor."), not metas[s][2], s))
        chosen = ranked[:limit_entities]
    manifest_entities = []
    for eid in chosen:
        if eid not in metas:
            continue
        mid, unit, _has_mean = metas[eid]
        rows = con.execute(
            "SELECT start_ts, mean, min, max, sum, state FROM statistics "
            "WHERE metadata_id = ? AND start_ts IS NOT NULL ORDER BY start_ts",
            (mid,),
        ).fetchall()
        if not rows:
            continue
        series = {"entity_id": eid, "kind": "numeric", "unit": unit, "stats": [
            {"start": iso(r[0], tz), "mean": r[1], "min": r[2], "max": r[3],
             "sum": r[4], "state": r[5]}
            for r in rows
        ]}
        fname = f"series/{eid}.json"
        (out / fname).parent.mkdir(parents=True, exist_ok=True)
        (out / fname).write_text(json.dumps(series))
        manifest_entities.append({
            "entity_id": eid, "domain": eid.split(".", 1)[0], "device_class": None,
            "unit": unit, "kind": "numeric", "area": None, "rows": len(rows),
            "truncated": False, "file": fname,
        })
    return manifest_entities


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--db", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--source", choices=["history", "statistics"], default="statistics")
    ap.add_argument("--entities", default=None, help="comma-separated entity_ids (default: first N)")
    ap.add_argument("--limit-entities", type=int, default=20)
    ap.add_argument("--tz", default="UTC", help="IANA timezone for the manifest")
    args = ap.parse_args()

    db = Path(args.db)
    if not db.exists():
        print(json.dumps({"error": "db_not_found", "db": str(db)}))
        return 2
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    tz = ZoneInfo(args.tz)
    entities = [e.strip() for e in args.entities.split(",")] if args.entities else None

    con = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
    try:
        if args.source == "history":
            manifest_entities = export_history(con, out, tz, entities, args.limit_entities)
        else:
            manifest_entities = export_statistics(con, out, tz, entities, args.limit_entities)
    finally:
        con.close()

    if not manifest_entities:
        print(json.dumps({"error": "no_entities_exported", "source": args.source}))
        return 3

    all_ts: list[str] = []
    for e in manifest_entities:
        data = json.loads((out / e["file"]).read_text())
        pts = data.get("points") or [[r["start"], None] for r in data.get("stats", [])]
        if pts:
            all_ts.append(pts[0][0])
            all_ts.append(pts[-1][0])
    manifest = {
        "contract": 1,
        "dataset_id": out.name,
        "created": datetime.now(tz).isoformat(),
        "source": args.source,
        "period": "hour" if args.source == "statistics" else None,
        "start_time": min(all_ts),
        "end_time": max(all_ts),
        "timezone": args.tz,
        "entities": manifest_entities,
    }
    (out / "manifest.json").write_text(json.dumps(manifest, indent=1))
    print(json.dumps({
        "dataset": str(out),
        "source": args.source,
        "entities": len(manifest_entities),
        "rows_total": sum(e["rows"] for e in manifest_entities),
        "window": [manifest["start_time"], manifest["end_time"]],
    }))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
