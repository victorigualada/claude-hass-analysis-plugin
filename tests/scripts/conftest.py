"""Shared fixtures: synthetic dataset builders following docs/data-contract.md."""

from __future__ import annotations

import json
import sys
from datetime import datetime, timedelta
from pathlib import Path
from zoneinfo import ZoneInfo

import numpy as np
import pytest

SCRIPTS = Path(__file__).resolve().parents[2] / "scripts"
sys.path.insert(0, str(SCRIPTS))

TZ = "Europe/Madrid"
START = datetime(2026, 8, 1, 0, 0, tzinfo=ZoneInfo(TZ))
END = datetime(2026, 8, 8, 0, 0, tzinfo=ZoneInfo(TZ))


def write_dataset(root: Path, entities: dict[str, dict], source: str = "history",
                  start: datetime = START, end: datetime = END, tz: str = TZ) -> Path:
    """entities: {entity_id: {"kind": ..., "points": [(dt, state_str), ...]}}
    (or {"stats": [...]} for statistics datasets)."""
    ds = root / "ds"
    (ds / "series").mkdir(parents=True, exist_ok=True)
    manifest_entities = []
    for eid, spec in entities.items():
        fname = f"series/{eid}.json"
        body: dict = {"entity_id": eid, "kind": spec["kind"], "unit": spec.get("unit")}
        if source == "history":
            body["points"] = [[t.isoformat() if hasattr(t, "isoformat") else t, s]
                              for t, s in spec["points"]]
            rows = len(body["points"])
        else:
            body["stats"] = spec["stats"]
            rows = len(body["stats"])
        (ds / fname).write_text(json.dumps(body))
        manifest_entities.append({
            "entity_id": eid, "domain": eid.split(".", 1)[0],
            "device_class": spec.get("device_class"), "unit": spec.get("unit"),
            "kind": spec["kind"], "area": spec.get("area"), "rows": rows,
            "truncated": spec.get("truncated", False), "file": fname,
        })
    manifest = {
        "contract": 1, "dataset_id": "test_ds", "created": start.isoformat(),
        "source": source, "period": "hour" if source == "statistics" else None,
        "start_time": start.isoformat(), "end_time": end.isoformat(),
        "timezone": tz, "entities": manifest_entities,
    }
    (ds / "manifest.json").write_text(json.dumps(manifest))
    return ds


def numeric_points(values_by_step: list[float], step: timedelta = timedelta(minutes=5),
                   start: datetime = START) -> list[tuple[datetime, str]]:
    return [(start + i * step, f"{v:.4f}") for i, v in enumerate(values_by_step)]


def rng() -> np.random.Generator:
    return np.random.default_rng(42)


@pytest.fixture
def make_dataset(tmp_path):
    def _make(entities: dict, source: str = "history", **kw) -> Path:
        return write_dataset(tmp_path, entities, source=source, **kw)
    return _make


def run_script(script: str, *args: str) -> tuple[int, dict]:
    """Run a scripts/*.py main() in-process with patched argv; return (rc, parsed stdout)."""
    import contextlib
    import importlib
    import io

    mod = importlib.import_module(script)
    buf = io.StringIO()
    old_argv = sys.argv
    sys.argv = [script] + list(args)
    try:
        with contextlib.redirect_stdout(buf):
            try:
                rc = mod.main()
            except SystemExit as e:  # argparse errors
                rc = int(e.code or 0)
    finally:
        sys.argv = old_argv
    out = buf.getvalue().strip()
    payload = json.loads(out) if out else {}
    return rc, payload
