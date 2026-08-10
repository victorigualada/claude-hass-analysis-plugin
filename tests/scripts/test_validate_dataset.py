"""Golden tests for validate_dataset.py — the on-disk contract check (HA-A16).

Every case here is a failure the validator exists to catch: a manifest that
asserts counts the files do not have, a producer that invented its own schema,
and a worker that stopped before finishing its checklist.
"""

from __future__ import annotations

import json
from datetime import timedelta
from pathlib import Path

from conftest import START, numeric_points, rng, run_script, write_dataset

STEP = timedelta(minutes=5)
N = 24 * 12  # 1 day


def _dataset(tmp_path: Path, n_entities: int = 2) -> Path:
    g = rng()
    entities = {
        f"sensor.s{i}": {"kind": "numeric",
                         "points": numeric_points(list(20 + g.normal(0, 0.5, N)))}
        for i in range(n_entities)
    }
    return write_dataset(tmp_path, entities, end=START + N * STEP)


def _manifest(ds: Path) -> dict:
    return json.loads((ds / "manifest.json").read_text())


def _write_manifest(ds: Path, manifest: dict) -> None:
    (ds / "manifest.json").write_text(json.dumps(manifest))


def _codes(out: dict) -> set[str]:
    full = json.loads(Path(out["results_file"]).read_text())
    return {e["code"] for e in full["errors"]}


def test_clean_dataset_passes(tmp_path):
    ds = _dataset(tmp_path)
    rc, out = run_script("validate_dataset", "--dataset", str(ds))
    assert rc == 0
    assert out["ok"] is True
    assert out["measured"]["entities_readable"] == 2
    assert out["measured"]["rows_total"] == 2 * N
    assert out["measured"]["zero_row_entities"] == 0


def test_phantom_row_counts_and_empty_series_are_measured(tmp_path):
    """The worst incident: a manifest asserting rows for files that hold none."""
    ds = _dataset(tmp_path)
    body = json.loads((ds / "series/sensor.s0.json").read_text())
    body["points"] = []
    (ds / "series/sensor.s0.json").write_text(json.dumps(body))
    manifest = _manifest(ds)
    manifest["entities"][0]["rows"] = 15  # the phantom count
    _write_manifest(ds, manifest)

    rc, out = run_script("validate_dataset", "--dataset", str(ds))
    assert rc == 1
    assert {"row_count_mismatch", "zero_rows"} <= _codes(out)
    # Totals come from the files, so the phantom rows never enter the count.
    assert out["measured"]["rows_total"] == N
    assert out["measured"]["zero_row_entities"] == 1


def test_off_contract_payload_is_rejected(tmp_path):
    """A fetcher that writes states[] instead of points[] fails here, not three
    agent-runs later inside the auditor."""
    ds = _dataset(tmp_path)
    (ds / "series/sensor.s0.json").write_text(json.dumps({
        "entity_id": "sensor.s0", "rows": 3, "truncated": False,
        "states": [{"state": "21.0", "last_changed": START.isoformat()}],
    }))
    rc, out = run_script("validate_dataset", "--dataset", str(ds))
    assert rc == 1
    assert "off_contract_payload" in _codes(out)


def test_naive_timestamps_are_rejected(tmp_path):
    ds = _dataset(tmp_path)
    (ds / "series/sensor.s0.json").write_text(json.dumps({
        "entity_id": "sensor.s0", "kind": "numeric", "unit": None,
        "points": [["2026-08-01T00:00:00", "21.0"]],  # no offset (HA-A8)
    }))
    manifest = _manifest(ds)
    manifest["entities"][0]["rows"] = 1
    _write_manifest(ds, manifest)
    rc, out = run_script("validate_dataset", "--dataset", str(ds))
    assert rc == 1
    assert "unparsable_series" in _codes(out)


def test_missing_entities_against_expected_checklist(tmp_path):
    """A worker that stopped mid-checklist and reported success."""
    ds = _dataset(tmp_path)
    rc, out = run_script("validate_dataset", "--dataset", str(ds),
                         "--expect", "sensor.s0,sensor.s1,sensor.s2")
    assert rc == 1
    full = json.loads(Path(out["results_file"]).read_text())
    missing = next(e for e in full["errors"] if e["code"] == "missing_entities")
    assert missing["entity_ids"] == ["sensor.s2"]


def test_expect_file_and_unexpected_entities(tmp_path):
    ds = _dataset(tmp_path)
    checklist = tmp_path / "expected.txt"
    checklist.write_text("sensor.s0\n")
    rc, out = run_script("validate_dataset", "--dataset", str(ds),
                         "--expect-file", str(checklist))
    assert rc == 0  # extras are a warning, not a blocker
    full = json.loads(Path(out["results_file"]).read_text())
    assert any(w["code"] == "unexpected_entities" for w in full["warnings"])


def test_fix_counts_repairs_the_manifest(tmp_path):
    ds = _dataset(tmp_path)
    manifest = _manifest(ds)
    manifest["entities"][0]["rows"] = 7
    _write_manifest(ds, manifest)

    rc, out = run_script("validate_dataset", "--dataset", str(ds), "--fix-counts")
    assert rc == 0
    assert out["fixed_row_count_total"] == 1
    assert _manifest(ds)["entities"][0]["rows"] == N


def test_undeclared_truncation(tmp_path):
    """rows_available is ha_get_history's total_count. Holding fewer rows than
    that without setting `truncated` is data loss the manifest hides."""
    ds = _dataset(tmp_path)
    manifest = _manifest(ds)
    manifest["entities"][0]["rows_available"] = N * 4
    manifest["entities"][0]["truncated"] = False
    _write_manifest(ds, manifest)
    rc, out = run_script("validate_dataset", "--dataset", str(ds))
    assert rc == 1
    assert "undeclared_truncation" in _codes(out)

    # Same shortfall, honestly declared: no error.
    manifest["entities"][0]["truncated"] = True
    _write_manifest(ds, manifest)
    rc, _ = run_script("validate_dataset", "--dataset", str(ds))
    assert rc == 0


def test_missing_series_file(tmp_path):
    ds = _dataset(tmp_path)
    (ds / "series/sensor.s0.json").unlink()
    rc, out = run_script("validate_dataset", "--dataset", str(ds))
    assert rc == 1
    assert "missing_file" in _codes(out)


def test_wrong_contract_version_fails_fast(tmp_path):
    ds = _dataset(tmp_path)
    manifest = _manifest(ds)
    manifest["contract"] = 99
    _write_manifest(ds, manifest)
    rc, out = run_script("validate_dataset", "--dataset", str(ds))
    assert rc == 1
    assert out["ok"] is False
    assert "contract" in _codes(out)
