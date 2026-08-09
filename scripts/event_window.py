# /// script
# requires-python = ">=3.11"
# dependencies = ["pandas>=2.2", "scipy>=1.13", "numpy>=1.26"]
# ///
"""Event-anchored before/after analysis — the engine of /hass:when.

Given an anchor entity + target state ("binary_sensor.front_door → on"), for
every other entity in the dataset:

- numeric responders: paired before-window vs after-window means per anchor
  event → mean delta, Cohen's d, Wilcoxon signed-rank p.
- binary responders: probability of a transition within ±window of an anchor
  event vs the baseline transition rate → lift + binomial test, plus a
  lead/lag distribution: signed median offset of the nearest transition
  (NEGATIVE = responder precedes the anchor ⇒ causality candidate).

Gates: < --min-events anchor events aborts; per-responder gates are reported
as skips (HA-A11). BH-FDR across all responders (HA-A5). Compact summary to
stdout (HA-A7); full results to --out.
"""

from __future__ import annotations

import argparse
import json
import sys
from datetime import timedelta
from pathlib import Path

import numpy as np
import pandas as pd

sys.path.insert(0, str(Path(__file__).resolve().parent))
from hass_analysis_lib import (  # noqa: E402
    bh_qvalues,
    binary_series,
    default_grid,
    grid_index,
    load_dataset,
    numeric_series,
    parse_timedelta,
    summarize_json,
    to_grid,
    transitions,
)

from scipy import stats  # noqa: E402


def numeric_responder(
    aligned: pd.Series,
    anchors: list[pd.Timestamp],
    before: timedelta,
    after: timedelta,
) -> dict | None:
    deltas = []
    for t in anchors:
        pre = aligned[(aligned.index >= t - before) & (aligned.index < t)].mean()
        post = aligned[(aligned.index > t) & (aligned.index <= t + after)].mean()
        if np.isnan(pre) or np.isnan(post):
            continue
        deltas.append(post - pre)
    n = len(deltas)
    if n < 5:
        return {"skip": "low_paired_windows", "n": n}
    deltas_arr = np.asarray(deltas)
    sd = deltas_arr.std(ddof=1) if n > 1 else 0.0
    cohens_d = float(deltas_arr.mean() / sd) if sd > 0 else 0.0
    nonzero = deltas_arr[deltas_arr != 0]
    if nonzero.size < 5:
        return {"skip": "no_change", "n": n}
    w = stats.wilcoxon(nonzero)
    return {
        "method": "before_after_delta",
        "effect": float(deltas_arr.mean()),
        "effect_type": "mean_delta",
        "cohens_d": cohens_d,
        "n_events": n,
        "p": float(w.pvalue),
    }


def binary_responder(
    ev: list[pd.Timestamp],
    anchors: list[pd.Timestamp],
    window: timedelta,
    total_span: timedelta,
    min_events: int,
) -> dict | None:
    if len(ev) < min_events:
        return {"skip": "low_events", "n": len(ev)}
    hits = 0
    offsets: list[float] = []
    for t in anchors:
        best = None
        for te in ev:
            d = (te - t).total_seconds()
            if abs(d) <= window.total_seconds() and (best is None or abs(d) < abs(best)):
                best = d
        if best is not None:
            hits += 1
            offsets.append(best)
    n = len(anchors)
    # Baseline: expected P(≥1 responder transition in a ±window interval)
    rate = len(ev) / max(total_span.total_seconds(), 1.0)
    p_base = min(rate * 2 * window.total_seconds(), 1.0)
    p_base = max(p_base, 1e-12)
    binom = stats.binomtest(hits, n, p_base, alternative="greater")
    p_hit = hits / n if n else 0.0
    med = float(np.median(offsets)) if offsets else None
    return {
        "method": "event_response",
        "effect": float(p_hit / p_base) if p_base > 0 else None,
        "effect_type": "lift",
        "hit_rate": p_hit,
        "baseline_rate": p_base,
        "n_events": n,
        "hits": hits,
        "p": float(binom.pvalue),
        "median_offset_s": med,
        "direction": None if med is None else ("leads" if med < 0 else "lags"),
    }


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--dataset", required=True)
    ap.add_argument("--anchor", required=True, help="anchor entity_id")
    ap.add_argument("--anchor-state", default="on", help="state whose ONSET anchors the analysis")
    ap.add_argument("--before", default="30min")
    ap.add_argument("--after", default="30min")
    ap.add_argument("--window", default="10min", help="binary responder match window (±)")
    ap.add_argument("--grid", default=None)
    ap.add_argument("--max-carry", default="2h")
    ap.add_argument("--min-events", type=int, default=10)
    ap.add_argument("--fdr", type=float, default=0.05)
    ap.add_argument("--debounce", default="5s")
    ap.add_argument("--top", type=int, default=25)
    ap.add_argument("--out", default=None)
    args = ap.parse_args()

    ds = load_dataset(args.dataset)
    if ds.source != "history":
        print(json.dumps({"error": "event analysis requires a history dataset (event timestamps)"}))
        return 2
    before = parse_timedelta(args.before)
    after = parse_timedelta(args.after)
    window = parse_timedelta(args.window)
    debounce = parse_timedelta(args.debounce)
    max_carry = parse_timedelta(args.max_carry)
    grid = args.grid or default_grid(ds)
    gidx = grid_index(ds, grid)
    total_span = (ds.end - ds.start).to_pytimedelta()

    anchor_kind = ds.entity(args.anchor).get("kind")
    if anchor_kind == "binary":
        anchor_raw = binary_series(ds, args.anchor)
        target = 1.0 if str(args.anchor_state).lower() in ("on", "open", "home", "true", "1", "unlocked", "detected") else 0.0
        anchors = transitions(anchor_raw, target, debounce)
    else:
        print(json.dumps({"error": f"anchor {args.anchor} is {anchor_kind}; v1 anchors must be binary"}))
        return 2

    if len(anchors) < args.min_events:
        print(json.dumps({
            "error": "insufficient_anchor_events",
            "anchor": args.anchor,
            "anchor_events": len(anchors),
            "min_events": args.min_events,
            "hint": "widen the time window (--days at fetch time) or lower --min-events consciously",
        }))
        return 3

    results: list[dict] = []
    skipped: dict[str, int] = {"categorical": 0}
    for eid in ds.entity_ids():
        if eid == args.anchor:
            continue
        kind = ds.entity(eid).get("kind")
        if kind == "numeric":
            aligned = to_grid(numeric_series(ds, eid), gidx, max_carry)
            r = numeric_responder(aligned, anchors, before, after)
        elif kind == "binary":
            ev = transitions(binary_series(ds, eid), 1.0, debounce)
            r = binary_responder(ev, anchors, window, total_span, args.min_events)
        else:
            skipped["categorical"] += 1
            continue
        if r is None:
            continue
        if "skip" in r:
            skipped[r["skip"]] = skipped.get(r["skip"], 0) + 1
            continue
        r["entity_id"] = eid
        results.append(r)

    qvals = bh_qvalues([r["p"] for r in results])
    for r, q in zip(results, qvals):
        r["q"] = q
    results.sort(key=lambda r: (r["q"] if r["q"] is not None else 1.0))

    out_path = Path(args.out) if args.out else (
        ds.path.parent.parent / "reports" / ds.manifest["dataset_id"] / "event_window.json"
    )
    out_path.parent.mkdir(parents=True, exist_ok=True)
    full = {
        "dataset_id": ds.manifest["dataset_id"],
        "anchor": args.anchor,
        "anchor_state": args.anchor_state,
        "anchor_events": len(anchors),
        "anchor_event_times": [t.isoformat() for t in anchors],
        "params": {"before": args.before, "after": args.after, "window": args.window,
                   "min_events": args.min_events, "fdr": args.fdr},
        "responders_tested": len(results),
        "skipped": skipped,
        "results": results,
    }
    out_path.write_text(json.dumps(full, default=str, indent=1))

    significant = [r for r in results if r["q"] is not None and r["q"] <= args.fdr]
    summary = {
        "dataset_id": ds.manifest["dataset_id"],
        "anchor": args.anchor,
        "anchor_events": len(anchors),
        "responders_tested": len(results),
        "responders_significant_q": len(significant),
        "fdr_threshold": args.fdr,
        "skipped": skipped,
        "results_file": str(out_path),
        "top": [
            {k: r.get(k) for k in (
                "entity_id", "method", "effect", "effect_type", "cohens_d", "hit_rate",
                "n_events", "hits", "median_offset_s", "direction", "p", "q",
            ) if r.get(k) is not None}
            for r in results[: args.top]
        ],
    }
    print(summarize_json(summary))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
