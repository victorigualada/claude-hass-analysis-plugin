"""Snapshot-ish tests for render_charts.py — structure and data fidelity."""

import json
from datetime import timedelta

from conftest import START, numeric_points, rng, run_script, write_dataset


def test_bars_from_results(tmp_path):
    results = {"results": [
        {"a": "sensor.x", "b": "sensor.y", "effect": 0.91, "q": 0.001},
        {"a": "sensor.x", "b": "sensor.z", "effect": -0.40, "q": 0.20},
    ]}
    f = tmp_path / "correlate.json"
    f.write_text(json.dumps(results))
    rc, out = run_script("render_charts", "--chart", "bars", "--results", str(f),
                         "--out-dir", str(tmp_path / "charts"))
    assert rc == 0
    svg = (tmp_path / "charts" / "bars.svg").read_text()
    assert svg.startswith("<svg")
    assert 'role="img"' in svg and "aria-label=" in svg
    assert "sensor.x × sensor.y" in svg
    assert "0.91" in svg
    assert "var(--accent)" in svg     # significant bar
    assert "var(--faint)" in svg      # non-significant bar


def test_leadlag_from_event_results(tmp_path):
    results = {"results": [
        {"entity_id": "binary_sensor.motion", "median_offset_s": -180.0, "q": 0.01},
        {"entity_id": "light.hall", "median_offset_s": 45.0, "q": 0.02},
    ]}
    f = tmp_path / "event_window.json"
    f.write_text(json.dumps(results))
    rc, out = run_script("render_charts", "--chart", "leadlag", "--results", str(f),
                         "--out-dir", str(tmp_path / "charts"))
    assert rc == 0
    svg = (tmp_path / "charts" / "leadlag.svg").read_text()
    assert "-3.0m" in svg and "+0.8m" in svg
    assert "leads (before anchor)" in svg


def test_hourly_and_scatter_from_dataset(tmp_path):
    g = rng()
    n = 2 * 24 * 12
    x = list(20 + g.normal(0, 0.5, n))
    y = [v * 2 for v in x]
    ds = write_dataset(tmp_path, {
        "sensor.a": {"kind": "numeric", "points": numeric_points(x)},
        "sensor.b": {"kind": "numeric", "points": numeric_points(y)},
    }, end=START + n * timedelta(minutes=5))
    rc, _ = run_script("render_charts", "--chart", "hourly", "--dataset", str(ds),
                       "--entity", "sensor.a", "--out-dir", str(tmp_path / "c"))
    assert rc == 0
    assert (tmp_path / "c" / "hourly_sensor.a.svg").read_text().count("polyline") == 1
    rc, _ = run_script("render_charts", "--chart", "scatter", "--dataset", str(ds),
                       "--pair", "sensor.a:sensor.b", "--out-dir", str(tmp_path / "c"))
    assert rc == 0
    svg = (tmp_path / "c" / "scatter_sensor.a__sensor.b.svg").read_text()
    assert svg.count("<circle") > 100
