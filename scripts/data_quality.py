# /// script
# requires-python = ">=3.11"
# dependencies = ["pandas>=2.2", "scipy>=1.13", "numpy>=1.26"]
# ///
"""Data-quality gate for a hass-analysis dataset (Iron Law HA-A3).

Per entity: coverage %, longest gap, unavailable/unknown runs, flapping rate,
stuck detection, unit consistency → grade A/B/C/F. Emits a gate verdict the
analysis skills MUST respect: ``ok: false`` means "do not compute correlations
on this dataset as-is".

Grades:
  A — coverage ≥ 0.90, no warnings
  B — coverage ≥ 0.70, or minor warnings (some flapping / short gaps)
  C — coverage ≥ 0.40 — usable with caveats
  F — below that, constant, or effectively all-unavailable — excluded

Gate: ok when ≥2 non-F entities exist and F entities are < half the dataset.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import numpy as np
import pandas as pd

sys.path.insert(0, str(Path(__file__).resolve().parent))
from hass_analysis_lib import (  # noqa: E402
    NAN_STATES,
    binary_series,
    coverage,
    default_grid,
    grid_index,
    load_dataset,
    load_raw_series,
    numeric_series,
    parse_timedelta,
    summarize_json,
    to_grid,
)

FLAP_WARN_PER_HOUR = {"binary": 30.0, "numeric": 120.0}


def analyze_entity(ds, eid: str, gidx, max_carry) -> dict:
    meta = ds.entity(eid)
    kind = meta.get("kind", "categorical")
    raw = load_raw_series(ds, eid)
    out: dict = {"entity_id": eid, "kind": kind, "rows": len(raw),
                 "truncated": bool(meta.get("truncated", False)), "warnings": []}
    if len(raw) == 0:
        out.update({"grade": "F", "reason": "empty_series", "coverage": 0.0})
        return out

    span_h = max((ds.end - ds.start).total_seconds() / 3600.0, 1e-9)

    if ds.source == "history":
        states = raw.astype(str).str.strip().str.lower()
        unav_mask = states.isin(NAN_STATES)
        unav_runs = int(((unav_mask) & (~unav_mask.shift(1, fill_value=False))).sum())
        out["unavailable_runs"] = unav_runs
        out["unavailable_points"] = int(unav_mask.sum())
        if unav_mask.all():
            out.update({"grade": "F", "reason": "always_unavailable", "coverage": 0.0})
            return out
    else:
        out["unavailable_runs"] = 0

    if kind == "numeric":
        parsed = numeric_series(ds, eid)
    elif kind == "binary" and ds.source == "history":
        parsed = binary_series(ds, eid)
    else:
        out.update({"grade": "C", "reason": "categorical_unscored",
                    "coverage": None})
        return out

    aligned = to_grid(parsed, gidx, max_carry)
    cov = coverage(aligned)
    out["coverage"] = round(cov, 3)

    # Longest gap between observations (raw, real values only).
    obs = parsed.dropna()
    if len(obs) >= 2:
        gaps = obs.index.to_series().diff().dropna()
        out["longest_gap_h"] = round(float(gaps.max().total_seconds() / 3600.0), 2)
    else:
        out["longest_gap_h"] = round(span_h, 2)

    # Flapping: state changes per hour vs domain norm.
    changes = int((obs != obs.shift(1)).sum())
    rate = changes / span_h
    out["changes_per_hour"] = round(rate, 2)
    if rate > FLAP_WARN_PER_HOUR.get(kind, 120.0):
        out["warnings"].append("flapping")
    if out.get("truncated"):
        out["warnings"].append("truncated_fetch")

    # Stuck: no change across the whole window while having many observations.
    if len(obs) >= 10 and obs.nunique() == 1:
        out["warnings"].append("stuck_or_constant")

    # Unit consistency: file unit vs manifest unit.
    file_unit = json.loads((ds.path / meta["file"]).read_text()).get("unit")
    if file_unit is not None and meta.get("unit") is not None and file_unit != meta.get("unit"):
        out["warnings"].append("unit_mismatch")

    if obs.nunique() == 1 and kind == "numeric":
        grade = "F"
        out["reason"] = "constant"
    elif cov >= 0.90 and not out["warnings"]:
        grade = "A"
    elif cov >= 0.70:
        grade = "B"
    elif cov >= 0.40:
        grade = "C"
    else:
        grade = "F"
        out.setdefault("reason", "low_coverage")
    out["grade"] = grade
    return out


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--dataset", required=True)
    ap.add_argument("--grid", default=None)
    ap.add_argument("--max-carry", default="2h")
    ap.add_argument("--out", default=None)
    args = ap.parse_args()

    ds = load_dataset(args.dataset)
    grid = args.grid or default_grid(ds)
    gidx = grid_index(ds, grid)
    max_carry = parse_timedelta(args.max_carry)

    entities = [analyze_entity(ds, eid, gidx, max_carry) for eid in ds.entity_ids()]
    grades = pd.Series([e["grade"] for e in entities])
    f_entities = [e["entity_id"] for e in entities if e["grade"] == "F"]
    non_f = int((grades != "F").sum())

    blockers = []
    if non_f < 2:
        blockers.append("fewer_than_two_usable_series")
    if len(f_entities) > len(entities) / 2:
        blockers.append("majority_f_graded")
    warnings = sorted({w for e in entities for w in e.get("warnings", [])})

    out_path = Path(args.out) if args.out else (
        ds.path.parent.parent / "reports" / ds.manifest["dataset_id"] / "data_quality.json"
    )
    out_path.parent.mkdir(parents=True, exist_ok=True)
    full = {
        "dataset_id": ds.manifest["dataset_id"],
        "grid": grid,
        "entities": entities,
        "gate": {"ok": not blockers, "blockers": blockers, "warnings": warnings,
                 "excluded": f_entities},
    }
    out_path.write_text(json.dumps(full, default=str, indent=1))

    summary = {
        "dataset_id": ds.manifest["dataset_id"],
        "grades": grades.value_counts().to_dict(),
        "gate": full["gate"],
        "results_file": str(out_path),
        "top": [
            {k: e.get(k) for k in ("entity_id", "grade", "coverage", "longest_gap_h",
                                   "changes_per_hour", "warnings", "reason")
             if e.get(k) not in (None, [])}
            for e in sorted(entities, key=lambda e: e["grade"], reverse=True)[:25]
        ],
    }
    print(summarize_json(summary))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
