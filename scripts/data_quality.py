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
The verdict is reported together with the POPULATION it was computed on — a
majority-F gate on a mis-scoped entity list is a scoping fact, not a data fact.

Rates (``changes_per_hour``, ``rows_per_hour``) are computed over the span the
fetch actually captured whenever that is shorter than the manifest window. A
rate divided by a nominal window is a truncation artifact: every capped series
lands on the same value (1000 rows ÷ the window) and reads like a measurement.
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

# A rate needs a span to divide by. Below this, the captured span is too short
# for the quotient to mean anything — suppress the metric rather than print a
# number that reads like churn but is arithmetic on a sliver.
MIN_RATE_SPAN_H = 0.25

# Captured span below this fraction of the manifest window ⇒ rates are computed
# over what was actually captured, not over the window that was asked for.
PARTIAL_CAPTURE_RATIO = 0.9

# ha-mcp returns at most this many rows per entity per call (hass-data-apis).
# Pagination buys 10 pages, so filling one page fast is a churn signal rather
# than a hard failure — the /hass:health criterion is "one page in < 3 days".
FETCH_ROW_CAP = 1000
FETCH_CAP_WARN_H = 72.0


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
    out["window_span_h"] = round(span_h, 2)

    # The span the fetch ACTUALLY captured, first row to last. A truncated fetch
    # stops early, so dividing by the nominal window turns the row cap into a
    # fake churn rate — identical for every capped entity.
    captured_h = (
        (raw.index[-1] - raw.index[0]).total_seconds() / 3600.0 if len(raw) >= 2 else 0.0
    )
    out["captured_span_h"] = round(captured_h, 2)
    partial_capture = captured_h < PARTIAL_CAPTURE_RATIO * span_h
    rate_span_h = captured_h if partial_capture else span_h
    out["rate_basis"] = "captured_span" if partial_capture else "window"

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

    # Flapping: state changes per hour vs domain norm — over the captured span
    # when the series does not span the window (truncation, late arrival).
    changes = int((obs != obs.shift(1)).sum())
    if rate_span_h < MIN_RATE_SPAN_H:
        out["changes_per_hour"] = None
        out["rate_basis"] = "unmeasurable"
        out["warnings"].append("rate_unmeasurable")
    else:
        rate = changes / rate_span_h
        out["changes_per_hour"] = round(rate, 2)
        out["rows_per_hour"] = round(len(raw) / rate_span_h, 2)
        if rate > FLAP_WARN_PER_HOUR.get(kind, 120.0):
            out["warnings"].append("flapping")

    # Recorder churn: hours for this entity to fill one 1000-row fetch page.
    # `rows_available` (ha_get_history's total_count) is the true row count for
    # the whole window regardless of what the fetch capped at, so it beats any
    # rate derived from a capped sample — and it is the ONLY way to get this
    # number for a series too truncated to measure a rate from.
    if ds.source == "history":
        available = meta.get("rows_available")
        if available:
            rows_h = float(available) / span_h
            out["rows_available"] = int(available)
            out["churn_basis"] = "rows_available"
        else:
            rows_h = out.get("rows_per_hour") or 0.0
            out["churn_basis"] = "captured_sample" if rows_h else "unmeasurable"
        if rows_h > 0:
            out["window_rows_per_hour"] = round(rows_h, 2)
            cap_h = FETCH_ROW_CAP / rows_h
            out["cap_exhaustion_h"] = round(cap_h, 2)
            if cap_h < FETCH_CAP_WARN_H:
                out["warnings"].append("overflows_fetch_cap")
    if out.get("truncated"):
        out["warnings"].append("truncated_fetch")
    elif partial_capture:
        out["warnings"].append("partial_capture")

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


def _domain(entity_id: str) -> str:
    return entity_id.split(".", 1)[0]


def population_breakdown(entities: list[dict]) -> dict:
    by_domain: dict[str, int] = {}
    by_kind: dict[str, int] = {}
    for e in entities:
        by_domain[_domain(e["entity_id"])] = by_domain.get(_domain(e["entity_id"]), 0) + 1
        by_kind[e.get("kind", "unknown")] = by_kind.get(e.get("kind", "unknown"), 0) + 1
    return {"entities": len(entities), "by_domain": dict(sorted(by_domain.items())),
            "by_kind": dict(sorted(by_kind.items()))}


def grades_by_domain(entities: list[dict]) -> dict:
    out: dict[str, dict[str, int]] = {}
    for e in entities:
        row = out.setdefault(_domain(e["entity_id"]), {})
        row[e["grade"]] = row.get(e["grade"], 0) + 1
    return dict(sorted(out.items()))


def f_domain_concentration(entities: list[dict], f_entities: list[str],
                           threshold: float = 0.6) -> str | None:
    """When one domain of a MIXED population carries the F-grades, the gate is
    more likely reporting a scoping mistake than a broken instance — `number.*`
    setpoints pulled in as "numeric sensors" grade F by design. Silent when the
    dataset is single-domain: there is no scope to blame there."""
    if not f_entities or len(entities) < 5:
        return None
    counts: dict[str, int] = {}
    for eid in f_entities:
        counts[_domain(eid)] = counts.get(_domain(eid), 0) + 1
    domain, n = max(counts.items(), key=lambda kv: kv[1])
    if n / len(f_entities) < threshold or n < 3:
        return None
    inside = [e for e in entities if _domain(e["entity_id"]) == domain]
    outside = [e for e in entities if _domain(e["entity_id"]) != domain]
    if not outside:
        return None
    f_out = sum(1 for e in outside if e["grade"] == "F") / len(outside)
    if f_out >= n / len(inside):
        return None  # the rest of the dataset is just as bad — not a scope story
    return (f"{n}/{len(f_entities)} F-graded entities are domain '{domain}' "
            f"({n}/{len(inside)} of that domain, vs {f_out:.0%} elsewhere) — "
            "check the scope before reading this as an instance problem")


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

    # A gate verdict is a verdict about the population it was computed on. Carry
    # that population so a scoping mistake reads as a scoping mistake instead of
    # a broken instance.
    population = population_breakdown(entities)
    scope_hint = f_domain_concentration(entities, f_entities)

    out_path = Path(args.out) if args.out else (
        ds.path.parent.parent / "reports" / ds.manifest["dataset_id"] / "data_quality.json"
    )
    out_path.parent.mkdir(parents=True, exist_ok=True)
    gate = {"ok": not blockers, "blockers": blockers, "warnings": warnings,
            "excluded": f_entities, "population": population}
    if scope_hint:
        gate["scope_hint"] = scope_hint
    full = {
        "dataset_id": ds.manifest["dataset_id"],
        "grid": grid,
        "entities": entities,
        "gate": gate,
    }
    out_path.write_text(json.dumps(full, default=str, indent=1))

    summary_gate = dict(gate, excluded=f_entities[:25],
                        excluded_total=len(f_entities))
    summary = {
        "dataset_id": ds.manifest["dataset_id"],
        "grades": grades.value_counts().to_dict(),
        "grades_by_domain": grades_by_domain(entities),
        "gate": summary_gate,
        "results_file": str(out_path),
        "top": [
            {k: e.get(k) for k in ("entity_id", "grade", "coverage", "longest_gap_h",
                                   "changes_per_hour", "rate_basis", "captured_span_h",
                                   "window_rows_per_hour", "cap_exhaustion_h",
                                   "churn_basis", "warnings", "reason")
             if e.get(k) not in (None, [])}
            for e in sorted(entities, key=lambda e: e["grade"], reverse=True)[:25]
        ],
    }
    print(summarize_json(summary))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
