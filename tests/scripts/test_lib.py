"""Golden tests for hass_analysis_lib: state-carry, naive rejection, events, BH."""

from datetime import timedelta

import numpy as np
import pandas as pd
import pytest

from conftest import START, TZ, numeric_points, write_dataset
from hass_analysis_lib import (
    ContractError,
    bh_qvalues,
    binary_series,
    grid_index,
    load_dataset,
    numeric_series,
    to_grid,
    transitions,
)


def test_naive_timestamp_rejected(tmp_path):
    ds_path = write_dataset(tmp_path, {
        "sensor.t": {"kind": "numeric",
                     "points": [("2026-08-01T00:00:00", "21.0")]},  # naive!
    })
    ds = load_dataset(ds_path)
    with pytest.raises(ContractError, match="naive"):
        numeric_series(ds, "sensor.t")


def test_wrong_contract_version_rejected(tmp_path):
    ds_path = write_dataset(tmp_path, {"sensor.t": {"kind": "numeric", "points": []}})
    manifest = (ds_path / "manifest.json").read_text().replace('"contract": 1', '"contract": 99')
    (ds_path / "manifest.json").write_text(manifest)
    with pytest.raises(ContractError, match="contract"):
        load_dataset(ds_path)


def test_state_carry_capped_at_max_carry(tmp_path):
    # One reading, then a 6h silence, then another. max_carry=2h ⇒ the middle
    # of the gap must be NaN, not a carried value (HA-A12).
    pts = [(START, "20.0"), (START + timedelta(hours=6), "25.0")]
    ds_path = write_dataset(tmp_path, {"sensor.t": {"kind": "numeric", "points": pts}},
                            end=START + timedelta(hours=7))
    ds = load_dataset(ds_path)
    gidx = grid_index(ds, "5min")
    aligned = to_grid(numeric_series(ds, "sensor.t"), gidx, timedelta(hours=2))
    at = lambda h, m=0: aligned[aligned.index == START + timedelta(hours=h, minutes=m)].iloc[0]
    assert at(1) == 20.0            # within carry
    assert np.isnan(at(3))          # beyond 2h carry — no fabricated data
    assert np.isnan(at(5, 55))      # still in the gap
    assert at(6, 5) == 25.0         # new observation carries again


def test_carry_broken_by_unavailable(tmp_path):
    pts = [(START, "20.0"),
           (START + timedelta(minutes=30), "unavailable"),
           (START + timedelta(hours=1), "22.0")]
    ds_path = write_dataset(tmp_path, {"sensor.t": {"kind": "numeric", "points": pts}},
                            end=START + timedelta(hours=2))
    ds = load_dataset(ds_path)
    gidx = grid_index(ds, "5min")
    aligned = to_grid(numeric_series(ds, "sensor.t"), gidx, timedelta(hours=2))
    val = aligned[aligned.index == START + timedelta(minutes=45)].iloc[0]
    assert np.isnan(val)  # last observation is unavailable ⇒ NaN, not stale 20.0


def test_transitions_debounce_and_nan_guard(tmp_path):
    pts = [
        (START, "off"),
        (START + timedelta(minutes=10), "on"),                     # real event
        (START + timedelta(minutes=10, seconds=2), "off"),
        (START + timedelta(minutes=10, seconds=3), "on"),          # flap — debounced
        (START + timedelta(minutes=20), "off"),
        (START + timedelta(minutes=30), "unavailable"),
        (START + timedelta(minutes=40), "on"),                     # unavailable→on: NOT an event
        (START + timedelta(minutes=50), "off"),
        (START + timedelta(minutes=60), "on"),                     # real event
    ]
    ds_path = write_dataset(tmp_path, {"binary_sensor.d": {"kind": "binary", "points": pts}},
                            end=START + timedelta(hours=2))
    ds = load_dataset(ds_path)
    ev = transitions(binary_series(ds, "binary_sensor.d"), 1.0, timedelta(seconds=5))
    assert len(ev) == 2
    assert ev[0] == pd.Timestamp(START + timedelta(minutes=10))
    assert ev[1] == pd.Timestamp(START + timedelta(minutes=60))


def test_bh_qvalues_monotone_and_bounded():
    p = [0.001, 0.01, 0.02, 0.8, np.nan, 0.04]
    q = bh_qvalues(p)
    assert np.isnan(q[4])
    valid = [q[i] for i in (0, 1, 2, 5, 3)]
    assert all(0 <= v <= 1 for v in valid)
    assert q[0] <= q[1] <= q[3]
    # BH: q for the smallest p over 5 valid tests = 0.001 * 5 / 1
    assert q[0] == pytest.approx(0.005)
