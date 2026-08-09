# /// script
# requires-python = ">=3.11"
# dependencies = ["pandas>=2.2", "scipy>=1.13", "numpy>=1.26"]
# ///
"""Pairwise correlation discovery over a hass-analysis dataset.

Method dispatch by kind pair (Iron Law HA-A2 — this script IS the computation):

- numeric × numeric  → Pearson AND Spearman on the aligned grid (disagreement
                       flagged: nonlinearity/outliers), plus lagged
                       cross-correlation up to --max-lag.
- binary  × numeric  → point-biserial on the grid.
- binary  × binary   → event-based (never Pearson): windowed co-occurrence →
                       Jaccard, lift, Fisher exact on window bins.
- categorical        → skipped, counted.

Gates (HA-A11): pairs with < --min-samples aligned points or < --min-events
events are skipped WITH a reason. Benjamini–Hochberg FDR across every p-value
in the run (HA-A5).

Full results → --out (default reports/<dataset_id>/correlate.json).
stdout → compact JSON summary, ≤8 KB (HA-A7).
"""

from __future__ import annotations

import argparse
import itertools
import json
import sys
from datetime import timedelta
from pathlib import Path

import numpy as np
import pandas as pd

sys.path.insert(0, str(Path(__file__).resolve().parent))
from hass_analysis_lib import (  # noqa: E402
    Dataset,
    bh_qvalues,
    binary_series,
    coverage,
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


def numeric_pair(a: pd.Series, b: pd.Series, max_lag_steps: int, min_samples: int) -> dict | None:
    df = pd.concat([a, b], axis=1).dropna()
    n = len(df)
    if n < min_samples:
        return {"skip": "low_n", "n": n}
    x, y = df.iloc[:, 0], df.iloc[:, 1]
    if x.nunique() < 2 or y.nunique() < 2:
        return {"skip": "constant", "n": n}
    pear = stats.pearsonr(x, y)
    spear = stats.spearmanr(x, y)
    best_lag, best_r = 0, float(pear.statistic)
    for lag in range(1, max_lag_steps + 1):
        for sign in (1, -1):
            shifted = pd.concat([a, b.shift(sign * lag)], axis=1).dropna()
            if len(shifted) < min_samples:
                continue
            sx, sy = shifted.iloc[:, 0], shifted.iloc[:, 1]
            if sx.nunique() < 2 or sy.nunique() < 2:
                continue
            r = float(stats.pearsonr(sx, sy).statistic)
            if abs(r) > abs(best_r):
                best_lag, best_r = sign * lag, r
    return {
        "method": "pearson+spearman",
        "effect": float(pear.statistic),
        "effect_type": "pearson_r",
        "spearman_r": float(spear.statistic),
        "disagreement": bool(abs(float(pear.statistic) - float(spear.statistic)) > 0.25),
        "n": n,
        "p": float(pear.pvalue),
        "best_lag_steps": best_lag,
        "r_at_best_lag": best_r,
    }


def point_biserial(binary: pd.Series, numeric: pd.Series, min_samples: int) -> dict | None:
    df = pd.concat([binary, numeric], axis=1).dropna()
    n = len(df)
    if n < min_samples:
        return {"skip": "low_n", "n": n}
    b, x = df.iloc[:, 0], df.iloc[:, 1]
    if b.nunique() < 2 or x.nunique() < 2:
        return {"skip": "constant", "n": n}
    res = stats.pointbiserialr(b, x)
    return {
        "method": "point_biserial",
        "effect": float(res.statistic),
        "effect_type": "pb_r",
        "n": n,
        "p": float(res.pvalue),
    }


def binary_pair(
    ev_a: list[pd.Timestamp],
    ev_b: list[pd.Timestamp],
    ds: Dataset,
    window: timedelta,
    min_events: int,
) -> dict | None:
    na, nb = len(ev_a), len(ev_b)
    if na < min_events or nb < min_events:
        return {"skip": "low_events", "n": min(na, nb)}
    # Windowed co-occurrence: greedy one-to-one matching within ±window.
    matched = 0
    used: set[int] = set()
    b_arr = ev_b
    offsets: list[float] = []
    for ta in ev_a:
        best_j, best_d = None, None
        for j, tb in enumerate(b_arr):
            if j in used:
                continue
            d = (tb - ta).total_seconds()
            if abs(d) <= window.total_seconds() and (best_d is None or abs(d) < abs(best_d)):
                best_j, best_d = j, d
        if best_j is not None:
            used.add(best_j)
            matched += 1
            offsets.append(best_d)
    jaccard = matched / (na + nb - matched) if (na + nb - matched) else 0.0
    # Fisher exact over window-sized bins of the whole range.
    bin_width = max(window.total_seconds() * 2, 1.0)
    n_bins = max(int((ds.end - ds.start).total_seconds() / bin_width), 1)

    def bins_of(events: list[pd.Timestamp]) -> set[int]:
        out = set()
        for t in events:
            idx = int((t - ds.start).total_seconds() // bin_width)
            if 0 <= idx < n_bins:
                out.add(idx)
        return out

    a_bins = bins_of(ev_a)
    b_bins = bins_of(ev_b)
    both = len(a_bins & b_bins)
    only_a = len(a_bins - b_bins)
    only_b = len(b_bins - a_bins)
    neither = n_bins - both - only_a - only_b
    table = [[both, only_a], [only_b, max(neither, 0)]]
    fisher = stats.fisher_exact(table, alternative="greater")
    p_b_bin = len(b_bins) / n_bins if n_bins else 0.0
    p_b_given_a = both / len(a_bins) if a_bins else 0.0
    lift = (p_b_given_a / p_b_bin) if p_b_bin > 0 else float("inf")
    return {
        "method": "event_cooccurrence",
        "effect": float(jaccard),
        "effect_type": "jaccard",
        "lift": float(lift) if np.isfinite(lift) else None,
        "matched": matched,
        "n": min(na, nb),
        "events_a": na,
        "events_b": nb,
        "p": float(fisher.pvalue),
        "median_offset_s": float(np.median(offsets)) if offsets else None,
    }


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--dataset", required=True)
    ap.add_argument("--grid", default=None, help="grid step, e.g. 5min (default by source)")
    ap.add_argument("--max-lag", default="60min")
    ap.add_argument("--max-carry", default="2h")
    ap.add_argument("--min-samples", type=int, default=30)
    ap.add_argument("--min-events", type=int, default=10)
    ap.add_argument("--fdr", type=float, default=0.05)
    ap.add_argument("--window", default="5min", help="binary co-occurrence window")
    ap.add_argument("--debounce", default="5s")
    ap.add_argument("--pairs", default=None, help="restrict to a:b,c:d ...")
    ap.add_argument("--top", type=int, default=25)
    ap.add_argument("--out", default=None)
    args = ap.parse_args()

    ds = load_dataset(args.dataset)
    grid = args.grid or default_grid(ds)
    gidx = grid_index(ds, grid)
    max_carry = parse_timedelta(args.max_carry)
    window = parse_timedelta(args.window)
    debounce = parse_timedelta(args.debounce)
    grid_step = pd.Timedelta(gidx.freq) if gidx.freq is not None else pd.Timedelta(grid)
    max_lag_steps = max(int(parse_timedelta(args.max_lag) / grid_step.to_pytimedelta()), 0)

    aligned: dict[str, pd.Series] = {}
    events: dict[str, list[pd.Timestamp]] = {}
    kinds: dict[str, str] = {}
    cov: dict[str, float] = {}
    for eid in ds.entity_ids():
        kind = ds.entity(eid).get("kind", "categorical")
        kinds[eid] = kind
        if kind == "numeric":
            aligned[eid] = to_grid(numeric_series(ds, eid), gidx, max_carry)
            cov[eid] = coverage(aligned[eid])
        elif kind == "binary" and ds.source == "history":
            s = binary_series(ds, eid)
            aligned[eid] = to_grid(s, gidx, max_carry)
            events[eid] = transitions(s, 1.0, debounce)
            cov[eid] = coverage(aligned[eid])

    if args.pairs:
        pair_list = []
        for chunk in args.pairs.split(","):
            a, _, b = chunk.partition(":")
            pair_list.append((a.strip(), b.strip()))
    else:
        # Categorical entities stay in the pair space so their skips are COUNTED
        # (HA-A11: skipped means reported-skipped, never silently absent).
        candidates = [e for e in ds.entity_ids() if e in aligned or kinds[e] == "categorical"]
        pair_list = list(itertools.combinations(candidates, 2))

    results: list[dict] = []
    skipped = {"low_n": 0, "low_events": 0, "constant": 0, "categorical": 0, "missing": 0}
    for a, b in pair_list:
        if a not in kinds or b not in kinds:
            skipped["missing"] += 1
            continue
        ka, kb = kinds[a], kinds[b]
        if "categorical" in (ka, kb):
            skipped["categorical"] += 1
            continue
        if ka == "numeric" and kb == "numeric":
            r = numeric_pair(aligned[a], aligned[b], max_lag_steps, args.min_samples)
        elif ka == "binary" and kb == "binary":
            r = binary_pair(events.get(a, []), events.get(b, []), ds, window, args.min_events)
        else:
            bin_e, num_e = (a, b) if ka == "binary" else (b, a)
            r = point_biserial(aligned[bin_e], aligned[num_e], args.min_samples)
        if r is None:
            continue
        if "skip" in r:
            skipped[r["skip"]] = skipped.get(r["skip"], 0) + 1
            continue
        r.update({
            "a": a,
            "b": b,
            "coverage": [round(cov.get(a, 0.0), 3), round(cov.get(b, 0.0), 3)],
        })
        if "best_lag_steps" in r:
            r["best_lag_s"] = r.pop("best_lag_steps") * grid_step.total_seconds()
        results.append(r)

    qvals = bh_qvalues([r["p"] for r in results])
    for r, q in zip(results, qvals):
        r["q"] = q
    results.sort(key=lambda r: (r["q"] if r["q"] is not None else 1.0, -abs(r.get("effect", 0.0))))

    out_path = Path(args.out) if args.out else (
        ds.path.parent.parent / "reports" / ds.manifest["dataset_id"] / "correlate.json"
    )
    out_path.parent.mkdir(parents=True, exist_ok=True)
    full = {
        "dataset_id": ds.manifest["dataset_id"],
        "grid": grid,
        "params": {
            "max_lag": args.max_lag, "max_carry": args.max_carry,
            "min_samples": args.min_samples, "min_events": args.min_events,
            "fdr": args.fdr, "window": args.window,
        },
        "pairs_tested": len(results),
        "pairs_skipped": skipped,
        "results": results,
    }
    out_path.write_text(json.dumps(full, default=str, indent=1))

    significant = [r for r in results if r["q"] is not None and r["q"] <= args.fdr]
    summary = {
        "dataset_id": ds.manifest["dataset_id"],
        "pairs_tested": len(results),
        "pairs_significant_q": len(significant),
        "fdr_threshold": args.fdr,
        "pairs_skipped": skipped,
        "results_file": str(out_path),
        "top": [
            {k: r.get(k) for k in (
                "a", "b", "method", "effect", "effect_type", "spearman_r", "lift",
                "n", "best_lag_s", "median_offset_s", "p", "q", "coverage", "disagreement",
            ) if r.get(k) is not None}
            for r in results[: args.top]
        ],
    }
    print(summarize_json(summary))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
