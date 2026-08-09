"""Golden tests for data_quality.py grades and the gate verdict."""

from datetime import timedelta

from conftest import START, numeric_points, rng, run_script, write_dataset

STEP = timedelta(minutes=5)
N = 3 * 24 * 12  # 3 days


def _grades(out: dict) -> dict:
    import json
    from pathlib import Path
    full = json.loads(Path(out["results_file"]).read_text())
    return {e["entity_id"]: e for e in full["entities"]}


def test_grades_and_gate(tmp_path):
    g = rng()
    good = list(20 + g.normal(0, 0.5, N))
    # Gappy: only the first third has data.
    gappy = numeric_points(list(20 + g.normal(0, 0.5, N // 3)))
    constant = [42.0] * N
    ds = write_dataset(tmp_path, {
        "sensor.good": {"kind": "numeric", "points": numeric_points(good)},
        "sensor.gappy": {"kind": "numeric", "points": gappy},
        "sensor.constant": {"kind": "numeric", "points": numeric_points(constant)},
        "sensor.dead": {"kind": "numeric",
                        "points": [(START + i * STEP, "unavailable") for i in range(50)]},
    }, end=START + N * STEP)
    rc, out = run_script("data_quality", "--dataset", str(ds))
    assert rc == 0
    e = _grades(out)
    assert e["sensor.good"]["grade"] == "A"
    assert e["sensor.gappy"]["grade"] == "F"          # 1/3 coverage < 0.4
    assert e["sensor.constant"]["grade"] == "F"
    assert e["sensor.constant"]["reason"] == "constant"
    assert e["sensor.dead"]["grade"] == "F"
    assert e["sensor.dead"]["reason"] == "always_unavailable"
    gate = out["gate"]
    assert gate["ok"] is False                        # 3 of 4 F-graded
    assert "majority_f_graded" in gate["blockers"]
    assert set(gate["excluded"]) == {"sensor.gappy", "sensor.constant", "sensor.dead"}


def test_gate_ok_with_healthy_majority(tmp_path):
    g = rng()
    entities = {
        f"sensor.s{i}": {"kind": "numeric",
                         "points": numeric_points(list(20 + g.normal(0, 0.5, N)))}
        for i in range(3)
    }
    ds = write_dataset(tmp_path, entities, end=START + N * STEP)
    rc, out = run_script("data_quality", "--dataset", str(ds))
    assert rc == 0
    assert out["gate"]["ok"] is True
    assert out["gate"]["blockers"] == []


def test_truncated_flag_surfaces_as_warning(tmp_path):
    g = rng()
    ds = write_dataset(tmp_path, {
        "sensor.trunc": {"kind": "numeric", "truncated": True,
                         "points": numeric_points(list(20 + g.normal(0, 0.5, N)))},
        "sensor.ok": {"kind": "numeric",
                      "points": numeric_points(list(21 + g.normal(0, 0.5, N)))},
    }, end=START + N * STEP)
    rc, out = run_script("data_quality", "--dataset", str(ds))
    assert rc == 0
    e = _grades(out)
    assert "truncated_fetch" in e["sensor.trunc"]["warnings"]
    assert e["sensor.trunc"]["grade"] == "B"  # warning demotes from A
