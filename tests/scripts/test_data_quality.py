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


def test_rate_uses_captured_span_not_the_nominal_window(tmp_path):
    """A capped fetch covers the first hours of the window. Dividing changes by
    the nominal window turns the row cap into a fake churn rate — every capped
    entity lands on the same number."""
    minute = timedelta(minutes=1)
    week = timedelta(days=7)
    # 1000 rows, alternating, over the first ~16.6 hours of a 7-day window.
    chatty = [(START + i * minute, f"{20 + i % 2}") for i in range(1000)]
    steady = numeric_points(list(20 + rng().normal(0, 0.5, 7 * 24 * 12)))
    ds = write_dataset(tmp_path, {
        "sensor.chatty": {"kind": "numeric", "points": chatty},
        "sensor.steady": {"kind": "numeric", "points": steady},
    }, end=START + week)
    rc, out = run_script("data_quality", "--dataset", str(ds))
    assert rc == 0
    e = _grades(out)

    chat = e["sensor.chatty"]
    assert chat["rate_basis"] == "captured_span"
    assert chat["captured_span_h"] == 16.65
    # Real churn is ~60/h; over the 168 h window it would read as ~5.9/h.
    assert chat["changes_per_hour"] > 50
    assert chat["cap_exhaustion_h"] < 24
    assert "overflows_fetch_cap" in chat["warnings"]
    assert "partial_capture" in chat["warnings"]

    # A series that spans the window keeps the window basis and stays clean.
    assert e["sensor.steady"]["rate_basis"] == "window"
    assert "overflows_fetch_cap" not in e["sensor.steady"]["warnings"]
    assert e["sensor.steady"]["grade"] == "A"


def test_rows_available_gives_churn_for_an_unmeasurable_series(tmp_path):
    """A 10s-interval sensor capped at a few rows has no measurable rate, but
    total_count still knows the truth. Verified live: 8640 rows/24h = 360/h,
    one 1000-row page every 2.78 h."""
    second = timedelta(seconds=10)
    ds = write_dataset(tmp_path, {
        "sensor.chatty": {"kind": "numeric", "truncated": True,
                          "points": [(START + i * second, f"{20 + i % 2}")
                                     for i in range(30)]},
        "sensor.calm": {"kind": "numeric",
                        "points": numeric_points(list(20 + rng().normal(0, 0.5, N)))},
    }, end=START + timedelta(days=1))
    manifest_path = ds / "manifest.json"
    manifest = __import__("json").loads(manifest_path.read_text())
    for e in manifest["entities"]:
        e["rows_available"] = 8640 if e["entity_id"] == "sensor.chatty" else 288
    manifest_path.write_text(__import__("json").dumps(manifest))

    rc, out = run_script("data_quality", "--dataset", str(ds))
    assert rc == 0
    e = _grades(out)
    chat = e["sensor.chatty"]
    # The captured sliver cannot yield a rate...
    assert chat["rate_basis"] == "unmeasurable"
    assert chat["changes_per_hour"] is None
    # ...but churn is still exact, and the warning fires.
    assert chat["churn_basis"] == "rows_available"
    assert chat["window_rows_per_hour"] == 360.0
    assert chat["cap_exhaustion_h"] == 2.78
    assert "overflows_fetch_cap" in chat["warnings"]
    # A calm sensor with the same treatment is not flagged.
    assert e["sensor.calm"]["cap_exhaustion_h"] > 72
    assert "overflows_fetch_cap" not in e["sensor.calm"]["warnings"]


def test_gate_reports_its_population_and_scope_hint(tmp_path):
    """A majority-F gate on a mis-scoped list is a scoping fact, not a data fact."""
    g = rng()
    entities = {
        f"number.setpoint{i}": {"kind": "numeric", "points": numeric_points([21.0] * N)}
        for i in range(4)
    }
    entities["sensor.real"] = {"kind": "numeric",
                               "points": numeric_points(list(20 + g.normal(0, 0.5, N)))}
    ds = write_dataset(tmp_path, entities, end=START + N * STEP)
    rc, out = run_script("data_quality", "--dataset", str(ds))
    assert rc == 0
    assert "majority_f_graded" in out["gate"]["blockers"]
    assert out["gate"]["population"]["by_domain"] == {"number": 4, "sensor": 1}
    assert "number" in out["gate"]["scope_hint"]
    assert out["grades_by_domain"]["number"] == {"F": 4}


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
