"""Golden tests for correlate.py: known-truth pairs, FDR behavior, gates."""

from datetime import timedelta

import numpy as np

from conftest import START, numeric_points, rng, run_script, write_dataset

STEP = timedelta(minutes=5)
N = 7 * 24 * 12  # 7 days at 5min


def _corr_dataset(tmp_path):
    g = rng()
    base = np.sin(np.linspace(0, 20 * np.pi, N)) * 5 + 21
    x = base + g.normal(0, 0.3, N)
    y = 0.9 * base + g.normal(0, 0.3, N)          # strongly correlated with x
    lagged = np.roll(x, 2)                         # y follows x by 2 steps = 10 min
    indep = g.normal(10, 2, N)                     # independent
    return write_dataset(tmp_path, {
        "sensor.x": {"kind": "numeric", "points": numeric_points(list(x))},
        "sensor.y": {"kind": "numeric", "points": numeric_points(list(y))},
        "sensor.lagged": {"kind": "numeric", "points": numeric_points(list(lagged))},
        "sensor.indep": {"kind": "numeric", "points": numeric_points(list(indep))},
    }, end=START + N * STEP)


def _result_for(payload_file: dict, a: str, b: str) -> dict:
    import json
    from pathlib import Path
    full = json.loads(Path(payload_file["results_file"]).read_text())
    for r in full["results"]:
        if {r["a"], r["b"]} == {a, b}:
            return r
    raise AssertionError(f"pair {a},{b} not in results")


def test_strong_pair_detected(tmp_path):
    ds = _corr_dataset(tmp_path)
    rc, out = run_script("correlate", "--dataset", str(ds))
    assert rc == 0
    r = _result_for(out, "sensor.x", "sensor.y")
    assert r["effect"] > 0.9
    assert r["q"] < 0.001
    assert not r["disagreement"]


def test_lagged_pair_best_lag(tmp_path):
    ds = _corr_dataset(tmp_path)
    rc, out = run_script("correlate", "--dataset", str(ds), "--max-lag", "30min")
    assert rc == 0
    r = _result_for(out, "sensor.x", "sensor.lagged")
    assert abs(r["best_lag_s"]) == 600.0  # 10 minutes, 2 grid steps
    assert abs(r["r_at_best_lag"]) > abs(r["effect"])


def test_independent_pair_not_significant(tmp_path):
    ds = _corr_dataset(tmp_path)
    rc, out = run_script("correlate", "--dataset", str(ds),
                         "--pairs", "sensor.x:sensor.indep")
    assert rc == 0
    r = _result_for(out, "sensor.x", "sensor.indep")
    assert abs(r["effect"]) < 0.1


def test_fdr_kills_noise_pairs(tmp_path):
    # 12 mutually independent series → 66 pairs, all null. With BH at q≤0.05
    # and this seed, no pair may survive.
    g = rng()
    entities = {
        f"sensor.n{i}": {"kind": "numeric",
                         "points": numeric_points(list(g.normal(0, 1, N)))}
        for i in range(12)
    }
    ds = write_dataset(tmp_path, entities, end=START + N * STEP)
    rc, out = run_script("correlate", "--dataset", str(ds))
    assert rc == 0
    assert out["pairs_tested"] == 66
    assert out["pairs_significant_q"] == 0


def test_low_n_gate(tmp_path):
    x = list(rng().normal(0, 1, 12))
    ds = write_dataset(tmp_path, {
        "sensor.a": {"kind": "numeric", "points": numeric_points(x)},
        "sensor.b": {"kind": "numeric", "points": numeric_points(x)},
    }, end=START + 12 * STEP)
    rc, out = run_script("correlate", "--dataset", str(ds))
    assert rc == 0
    assert out["pairs_tested"] == 0
    assert out["pairs_skipped"]["low_n"] == 1


def test_binary_cooccurrence(tmp_path):
    g = rng()
    # Anchor events roughly hourly; B follows A by 60s in 80% of cases.
    a_times = [START + timedelta(hours=int(h), minutes=int(g.integers(0, 50)))
               for h in range(0, 7 * 24, 1)]
    a_pts, b_pts = [(START, "off")], [(START, "off")]
    for i, t in enumerate(a_times):
        a_pts += [(t, "on"), (t + timedelta(seconds=30), "off")]
        if i % 5 != 0:  # 80%
            tb = t + timedelta(seconds=60)
            b_pts += [(tb, "on"), (tb + timedelta(seconds=30), "off")]
    ds = write_dataset(tmp_path, {
        "binary_sensor.a": {"kind": "binary", "points": sorted(a_pts)},
        "binary_sensor.b": {"kind": "binary", "points": sorted(b_pts)},
    }, end=START + timedelta(days=7))
    rc, out = run_script("correlate", "--dataset", str(ds), "--window", "5min")
    assert rc == 0
    r = _result_for(out, "binary_sensor.a", "binary_sensor.b")
    assert r["method"] == "event_cooccurrence"
    assert r["effect"] > 0.6          # jaccard
    assert r["q"] < 0.01
    assert abs(r["median_offset_s"] - 60.0) < 5


def test_categorical_skipped(tmp_path):
    x = list(rng().normal(0, 1, N))
    ds = write_dataset(tmp_path, {
        "sensor.a": {"kind": "numeric", "points": numeric_points(x)},
        "sensor.mode": {"kind": "categorical",
                        "points": [(START, "eco"), (START + timedelta(hours=1), "comfort")]},
    }, end=START + N * STEP)
    rc, out = run_script("correlate", "--dataset", str(ds))
    assert rc == 0
    assert out["pairs_skipped"]["categorical"] == 1


def test_summary_size_cap(tmp_path):
    ds = _corr_dataset(tmp_path)
    rc, out = run_script("correlate", "--dataset", str(ds))
    import json
    assert len(json.dumps(out).encode()) <= 8_500  # ≤8KB cap plus slack (HA-A7)
