# /// script
# requires-python = ">=3.11"
# dependencies = ["pandas>=2.2", "scipy>=1.13", "numpy>=1.26"]
# ///
"""Shared library for hass-analysis compute scripts.

Implements the dataset contract (docs/data-contract.md) and the two load-bearing
Iron Laws of the compute layer:

- HA-A8:  every timestamp is tz-aware; a naive timestamp is rejected, not coerced.
- HA-A12: an HA state is valid until the next change (state-carry / forward-fill),
          capped at ``max_carry`` — beyond the cap the value is NaN, never invented.
          Binary/categorical states are never interpolated.
"""

from __future__ import annotations

import json
import math
from dataclasses import dataclass, field
from datetime import datetime, timedelta
from pathlib import Path

import numpy as np
import pandas as pd

CONTRACT_VERSION = 1

# States that mean "no data" regardless of entity kind.
NAN_STATES = {"unavailable", "unknown", "none", ""}

# Binary state vocabulary → 1/0. Applied case-insensitively.
BINARY_TRUE = {"on", "home", "open", "unlocked", "true", "detected", "wet", "active", "1"}
BINARY_FALSE = {"off", "not_home", "away", "closed", "locked", "false", "clear", "dry", "idle", "0"}


class ContractError(ValueError):
    """Dataset violates the contract (wrong version, naive timestamps, ...)."""


# ---------------------------------------------------------------------------
# Parsing
# ---------------------------------------------------------------------------

def parse_ts(value: str | float | int, tz: str) -> pd.Timestamp:
    """Parse a timestamp; reject naive ones (HA-A8). Epoch numbers are UTC."""
    if isinstance(value, (int, float)):
        return pd.Timestamp(value, unit="s", tz="UTC").tz_convert(tz)
    ts = pd.Timestamp(value)
    if ts.tzinfo is None:
        raise ContractError(
            f"naive timestamp {value!r} — the contract requires tz-aware timestamps (HA-A8)"
        )
    return ts.tz_convert(tz)


def parse_numeric_state(state: str) -> float:
    if state is None or str(state).strip().lower() in NAN_STATES:
        return math.nan
    try:
        return float(state)
    except (TypeError, ValueError):
        return math.nan


def parse_binary_state(state: str) -> float:
    if state is None:
        return math.nan
    s = str(state).strip().lower()
    if s in NAN_STATES:
        return math.nan
    if s in BINARY_TRUE:
        return 1.0
    if s in BINARY_FALSE:
        return 0.0
    return math.nan


# ---------------------------------------------------------------------------
# Dataset loading
# ---------------------------------------------------------------------------

@dataclass
class Dataset:
    path: Path
    manifest: dict
    tz: str
    source: str
    start: pd.Timestamp
    end: pd.Timestamp
    entities: dict[str, dict] = field(default_factory=dict)

    def entity_ids(self, kinds: set[str] | None = None) -> list[str]:
        return [
            e["entity_id"]
            for e in self.manifest["entities"]
            if kinds is None or e.get("kind") in kinds
        ]

    def entity(self, entity_id: str) -> dict:
        return self.entities[entity_id]


def load_dataset(path: str | Path) -> Dataset:
    path = Path(path)
    manifest_file = path / "manifest.json"
    if not manifest_file.exists():
        raise ContractError(f"no manifest.json in {path}")
    manifest = json.loads(manifest_file.read_text())
    if manifest.get("contract") != CONTRACT_VERSION:
        raise ContractError(
            f"unsupported contract version {manifest.get('contract')!r} (expected {CONTRACT_VERSION})"
        )
    tz = manifest.get("timezone")
    if not tz:
        raise ContractError("manifest missing 'timezone'")
    source = manifest.get("source")
    if source not in ("history", "statistics"):
        raise ContractError(f"manifest source must be history|statistics, got {source!r}")
    ds = Dataset(
        path=path,
        manifest=manifest,
        tz=tz,
        source=source,
        start=parse_ts(manifest["start_time"], tz),
        end=parse_ts(manifest["end_time"], tz),
        entities={e["entity_id"]: e for e in manifest["entities"]},
    )
    return ds


def load_raw_series(ds: Dataset, entity_id: str) -> pd.Series:
    """Load one entity's series as a tz-aware, time-indexed Series of RAW string
    states (history) or float means (statistics). Sorted, de-duplicated index."""
    meta = ds.entity(entity_id)
    file = ds.path / meta["file"]
    data = json.loads(file.read_text())
    if ds.source == "history":
        points = data.get("points", [])
        idx = [parse_ts(t, ds.tz) for t, _ in points]
        values = [v for _, v in points]
    else:
        rows = data.get("stats", [])
        idx = [parse_ts(r["start"], ds.tz) for r in rows]
        values = [r.get("mean") if r.get("mean") is not None else np.nan for r in rows]
    s = pd.Series(values, index=pd.DatetimeIndex(idx), name=entity_id)
    s = s[~s.index.duplicated(keep="last")].sort_index()
    return s


def numeric_series(ds: Dataset, entity_id: str) -> pd.Series:
    s = load_raw_series(ds, entity_id)
    if ds.source == "statistics":
        return s.astype(float)
    return s.map(parse_numeric_state).astype(float)


def binary_series(ds: Dataset, entity_id: str) -> pd.Series:
    if ds.source != "history":
        raise ContractError("binary entities only exist in history datasets")
    return load_raw_series(ds, entity_id).map(parse_binary_state).astype(float)


# ---------------------------------------------------------------------------
# Grid alignment (HA-A12)
# ---------------------------------------------------------------------------

def default_grid(ds: Dataset) -> str:
    if ds.source == "statistics":
        period = ds.manifest.get("period") or "hour"
        return {"5minute": "5min", "hour": "1h", "day": "1D", "week": "7D",
                "month": "30D", "year": "365D"}.get(period, "1h")
    return "5min"


def grid_index(ds: Dataset, grid: str) -> pd.DatetimeIndex:
    return pd.date_range(ds.start.ceil(grid), ds.end, freq=grid, tz=ds.tz)


def to_grid(
    series: pd.Series,
    grid_idx: pd.DatetimeIndex,
    max_carry: timedelta = timedelta(hours=2),
) -> pd.Series:
    """State-carry alignment: each grid point takes the last observation at or
    before it, but only if that observation is within ``max_carry`` (HA-A12).

    NaN observations (unavailable/unknown) BREAK the carry: a grid point whose
    most recent observation is NaN is NaN, even if an older real value exists —
    carrying across an unavailability window would fabricate data.
    """
    if series.empty:
        return pd.Series(np.nan, index=grid_idx, name=series.name)
    left = pd.DataFrame({"t": grid_idx})
    right = pd.DataFrame({"t": series.index, "v": series.values, "obs_t": series.index})
    merged = pd.merge_asof(left, right, on="t", direction="backward", tolerance=max_carry)
    out = pd.Series(merged["v"].values, index=grid_idx, name=series.name, dtype=float)
    return out


# ---------------------------------------------------------------------------
# Event extraction
# ---------------------------------------------------------------------------

def transitions(
    series: pd.Series,
    into_value: float = 1.0,
    debounce: timedelta = timedelta(seconds=5),
) -> list[pd.Timestamp]:
    """Timestamps of transitions INTO ``into_value`` on a parsed binary series.

    NaN gaps do not count as transitions (unavailable → on is a reconnect, not
    an event — the analysis-side cousin of automation law AUT-3). Transitions
    closer than ``debounce`` to the previous accepted one are dropped
    (contact-sensor flapping).
    """
    if series.empty:
        return []
    prev = series.shift(1)
    # prev.notna() computed BEFORE dropping NaN: unavailable→on is a reconnect,
    # not an event.
    mask = (series == into_value) & (prev != into_value) & prev.notna()
    out: list[pd.Timestamp] = []
    for ts in series.index[mask]:
        if out and (ts - out[-1]) < debounce:
            continue
        out.append(ts)
    return out


# ---------------------------------------------------------------------------
# Statistics helpers
# ---------------------------------------------------------------------------

def bh_qvalues(pvals: list[float]) -> list[float]:
    """Benjamini–Hochberg q-values (HA-A5). Preserves input order; NaN → NaN."""
    p = np.asarray(pvals, dtype=float)
    q = np.full_like(p, np.nan)
    valid = ~np.isnan(p)
    pv = p[valid]
    m = pv.size
    if m == 0:
        return q.tolist()
    order = np.argsort(pv)
    ranked = pv[order] * m / (np.arange(m) + 1)
    # enforce monotonicity from the largest p down
    ranked = np.minimum.accumulate(ranked[::-1])[::-1]
    qv = np.empty(m)
    qv[order] = np.clip(ranked, 0, 1)
    q[valid] = qv
    return q.tolist()


def coverage(aligned: pd.Series) -> float:
    if len(aligned) == 0:
        return 0.0
    return float(aligned.notna().mean())


def summarize_json(obj: dict, cap_bytes: int = 8_000) -> str:
    """Serialize a summary for stdout, hard-capped (HA-A7). If the payload is
    too big, progressively truncate list fields named 'top'."""
    def dump(o: dict) -> str:
        return json.dumps(o, default=_json_default, ensure_ascii=False)

    out = dump(obj)
    top = obj.get("top")
    while len(out.encode()) > cap_bytes and isinstance(top, list) and top:
        obj["top"] = top = top[: max(len(top) - 5, 0)]
        obj["truncated_summary"] = True
        out = dump(obj)
    return out


def _json_default(o):
    if isinstance(o, (pd.Timestamp, datetime)):
        return o.isoformat()
    if isinstance(o, (np.floating, np.integer)):
        return o.item()
    if isinstance(o, np.bool_):
        return bool(o)
    raise TypeError(f"not JSON serializable: {type(o)}")


def parse_timedelta(text: str) -> timedelta:
    """Parse '5min', '30s', '2h', '90m', '1d' style durations."""
    text = text.strip().lower()
    units = {"s": 1, "sec": 1, "m": 60, "min": 60, "h": 3600, "d": 86400}
    for suffix in sorted(units, key=len, reverse=True):
        if text.endswith(suffix):
            return timedelta(seconds=float(text[: -len(suffix)]) * units[suffix])
    return timedelta(seconds=float(text))
