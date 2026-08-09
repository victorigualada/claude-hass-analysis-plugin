"""fixture_export.py against a real recorder DB (skipped when absent) and the
committed golden dataset (always runs) — both piped through the full pipeline."""

import json
import os
from pathlib import Path

import pytest

from conftest import run_script

FIXTURE_DB = Path(
    os.environ.get("HASS_FIXTURE_DB", "/Users/victor/git/homeassistant/core/config/home-assistant_v2.db")
)
GOLDEN = Path(__file__).resolve().parents[1] / "fixtures" / "dataset-golden"


@pytest.mark.skipif(not FIXTURE_DB.exists(),
                    reason=f"recorder fixture DB not present at {FIXTURE_DB} "
                           "(set HASS_FIXTURE_DB to point at one)")
def test_export_statistics_and_run_pipeline(tmp_path):
    out = tmp_path / "fixture_stats"
    rc, res = run_script("fixture_export", "--db", str(FIXTURE_DB),
                         "--out", str(out), "--source", "statistics",
                         "--limit-entities", "8")
    assert rc == 0, res
    assert res["entities"] > 0
    manifest = json.loads((out / "manifest.json").read_text())
    assert manifest["contract"] == 1
    assert manifest["source"] == "statistics"

    rc, dq = run_script("data_quality", "--dataset", str(out))
    assert rc == 0
    rc, corr = run_script("correlate", "--dataset", str(out))
    assert rc == 0
    assert "pairs_tested" in corr


def test_golden_dataset_through_pipeline(tmp_path):
    assert (GOLDEN / "manifest.json").exists(), (
        "committed golden dataset missing — regenerate with fixture_export.py"
    )
    rc, dq = run_script("data_quality", "--dataset", str(GOLDEN),
                        "--out", str(tmp_path / "dq.json"))
    assert rc == 0
    assert "gate" in dq
    rc, corr = run_script("correlate", "--dataset", str(GOLDEN),
                          "--out", str(tmp_path / "corr.json"))
    assert rc == 0
    assert corr["pairs_tested"] >= 1
    assert corr["pairs_significant_q"] >= 1  # the fixture DB has real relationships
