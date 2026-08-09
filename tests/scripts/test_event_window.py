"""Golden tests for event_window.py: planted before/after effects and lead/lag."""

from datetime import timedelta

import numpy as np

from conftest import START, numeric_points, rng, run_script, write_dataset

STEP = timedelta(minutes=5)
DAYS = 14
N = DAYS * 24 * 12


def _event_dataset(tmp_path):
    g = rng()
    # Anchor: door opens once a day at ~08:00.
    anchors = [START + timedelta(days=d, hours=8, minutes=int(g.integers(0, 10)))
               for d in range(DAYS)]
    door = [(START, "off")]
    for t in anchors:
        door += [(t, "on"), (t + timedelta(minutes=2), "off")]

    # Numeric responder: temperature jumps +3 °C for 30 min after each anchor.
    temp = np.full(N, 20.0) + g.normal(0, 0.1, N)
    for t in anchors:
        i0 = int((t - START) / STEP)
        temp[i0 + 1: i0 + 7] += 3.0

    # Binary responder that LEADS: motion fires 3 min BEFORE each door open.
    motion = [(START, "off")]
    for t in anchors:
        tm = t - timedelta(minutes=3)
        motion += [(tm, "on"), (tm + timedelta(seconds=40), "off")]

    # Unrelated numeric.
    noise = list(g.normal(50, 5, N))

    return write_dataset(tmp_path, {
        "binary_sensor.front_door": {"kind": "binary", "points": sorted(door)},
        "sensor.hall_temp": {"kind": "numeric", "points": numeric_points(list(temp))},
        "binary_sensor.hall_motion": {"kind": "binary", "points": sorted(motion)},
        "sensor.unrelated": {"kind": "numeric", "points": numeric_points(noise)},
    }, end=START + timedelta(days=DAYS))


def _by_entity(out: dict) -> dict:
    import json
    from pathlib import Path
    full = json.loads(Path(out["results_file"]).read_text())
    return {r["entity_id"]: r for r in full["results"]}


def test_numeric_responder_detected(tmp_path):
    ds = _event_dataset(tmp_path)
    rc, out = run_script("event_window", "--dataset", str(ds),
                         "--anchor", "binary_sensor.front_door",
                         "--anchor-state", "on", "--before", "30min", "--after", "30min")
    assert rc == 0
    assert out["anchor_events"] == DAYS
    r = _by_entity(out)["sensor.hall_temp"]
    assert r["effect"] > 1.0            # mean delta clearly positive
    assert r["q"] < 0.05


def test_leading_binary_responder(tmp_path):
    ds = _event_dataset(tmp_path)
    rc, out = run_script("event_window", "--dataset", str(ds),
                         "--anchor", "binary_sensor.front_door",
                         "--anchor-state", "on", "--window", "10min",
                         "--min-events", "10")
    assert rc == 0
    r = _by_entity(out)["binary_sensor.hall_motion"]
    assert r["direction"] == "leads"
    assert abs(r["median_offset_s"] + 180.0) < 10   # ≈ -3 min
    assert r["q"] < 0.05


def test_insufficient_anchor_events(tmp_path):
    g = rng()
    door = [(START, "off"), (START + timedelta(hours=1), "on"),
            (START + timedelta(hours=1, minutes=1), "off")]
    ds = write_dataset(tmp_path, {
        "binary_sensor.front_door": {"kind": "binary", "points": door},
        "sensor.t": {"kind": "numeric",
                     "points": numeric_points(list(g.normal(20, 1, 200)))},
    }, end=START + timedelta(days=2))
    rc, out = run_script("event_window", "--dataset", str(ds),
                         "--anchor", "binary_sensor.front_door")
    assert rc == 3
    assert out["error"] == "insufficient_anchor_events"
    assert out["anchor_events"] == 1


def test_unrelated_not_significant(tmp_path):
    ds = _event_dataset(tmp_path)
    rc, out = run_script("event_window", "--dataset", str(ds),
                         "--anchor", "binary_sensor.front_door")
    r = _by_entity(out).get("sensor.unrelated")
    if r is not None and r.get("q") is not None:
        assert r["q"] > 0.05
