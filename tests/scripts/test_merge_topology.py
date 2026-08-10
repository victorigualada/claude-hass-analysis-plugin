"""Tests for merge_topology.py — the persistence-inversion merge."""

import json
from pathlib import Path

from conftest import run_script


def build_registry(root: Path) -> Path:
    reg = root / "registry"
    (reg / "attrs").mkdir(parents=True)
    (reg / "entities").mkdir(parents=True)

    # Active membership + metadata (authoritative).
    (reg / "attrs" / "living_room.txt").write_text(
        "sensor.living_temp|temperature|°C|measurement\n"
        "sensor.living_co2|carbon_dioxide|ppm|\n"
        "binary_sensor.living_motion|motion||\n"
        "light.living_main|||\n"
    )
    (reg / "attrs" / "kitchen.txt").write_text(
        "sensor.kitchen_humidity|humidity|%|measurement\n"
        "switch.kitchen_kettle|||\n"
        "sensor.kitchen_mode|||\n"          # unitless, no state_class → categorical
    )
    # Per-domain no-area renders — must NOT be parsed as an area.
    (reg / "attrs" / "_no_area.sensor.txt").write_text(
        "sensor.orphan_pressure|pressure|hPa|measurement\n"
    )
    (reg / "attrs" / "_no_area.device_tracker.txt").write_text(
        "device_tracker.phone_victor|||\n"
    )
    # Registry dumps: kitchen has one DISABLED entity (in search, not in template).
    (reg / "entities" / "kitchen.part0.jsonl").write_text(
        '{"entity_id": "sensor.kitchen_humidity", "domain": "sensor"}\n'
        '{"entity_id": "switch.kitchen_kettle", "domain": "switch"}\n'
        '{"entity_id": "sensor.kitchen_mode", "domain": "sensor"}\n'
        '{"entity_id": "sensor.kitchen_old_disabled", "domain": "sensor"}\n'
    )
    (reg / "entities" / "living_room.part0.jsonl").write_text(
        '{"entity_id": "sensor.living_temp", "domain": "sensor"}\n'
        '{"entity_id": "sensor.living_co2", "domain": "sensor"}\n'
        '{"entity_id": "binary_sensor.living_motion", "domain": "binary_sensor"}\n'
        '{"entity_id": "light.living_main", "domain": "light"}\n'
    )
    return reg


def test_merge_reconciles_and_classifies(tmp_path):
    reg = build_registry(tmp_path)
    out = tmp_path / "topology.json"
    rc, res = run_script("merge_topology", "--registry", str(reg), "--out", str(out))
    assert rc == 0, res
    topo = json.loads(out.read_text())

    assert set(topo["areas"]) == {"living_room", "kitchen"}          # no "_no_area.sensor" area
    assert topo["counts"]["entities"] == 9                            # 7 in areas + 2 no-area
    assert res["reconciliation"]["exact"] is True

    kitchen = {e["entity_id"]: e for e in topo["areas"]["kitchen"]["entities"]}
    assert kitchen["sensor.kitchen_humidity"]["kind"] == "numeric"
    assert kitchen["sensor.kitchen_humidity"]["has_statistics"] is True
    assert kitchen["sensor.kitchen_mode"]["kind"] == "categorical"
    assert kitchen["switch.kitchen_kettle"]["kind"] == "binary"

    # Disabled entity → inactive, not lost, not counted as active.
    assert topo["areas"]["kitchen"]["inactive_entities"] == ["sensor.kitchen_old_disabled"]
    assert topo["counts"]["inactive"] == 1

    # No-area actives present with kinds.
    no_area = {e["entity_id"]: e for e in topo["no_area"]}
    assert no_area["sensor.orphan_pressure"]["has_statistics"] is True
    assert no_area["device_tracker.phone_victor"]["kind"] == "binary"

    assert topo["partial"] is False


def test_truncated_render_flags_partial(tmp_path):
    reg = build_registry(tmp_path)
    (reg / "attrs" / "_no_area.sensor.txt").write_text("TRUNCATED\n")
    rc, res = run_script("merge_topology", "--registry", str(reg),
                         "--out", str(tmp_path / "t.json"))
    assert rc == 1
    assert res["partial"] is True
    assert any("TRUNCATED" in p for p in res["problems"])


def test_missing_expected_area_reported(tmp_path):
    reg = build_registry(tmp_path)
    rc, res = run_script("merge_topology", "--registry", str(reg),
                         "--out", str(tmp_path / "t.json"),
                         "--expected-areas", "living_room,kitchen,bedroom")
    assert rc == 1
    assert any("bedroom" in p for p in res["problems"])


def test_dupes_detected_across_buckets(tmp_path):
    reg = build_registry(tmp_path)
    # Same entity in an area file AND a no-area file.
    (reg / "attrs" / "_no_area.sensor.txt").write_text(
        "sensor.living_temp|temperature|°C|measurement\n"
    )
    rc, res = run_script("merge_topology", "--registry", str(reg),
                         "--out", str(tmp_path / "t.json"))
    assert res["reconciliation"]["dupes"], "cross-bucket dupe must be reported"


def test_batched_multi_area_render(tmp_path):
    reg = tmp_path / "registry"
    (reg / "attrs").mkdir(parents=True)
    (reg / "attrs" / "batch1.txt").write_text(
        "salon|sensor.salon_temp|temperature|°C|measurement\n"
        "salon|light.salon_main|||\n"
        "cocina|sensor.cocina_humidity|humidity|%|measurement\n"
        "|sensor.orphan_power|power|W|measurement\n"   # empty area → no_area
    )
    out = tmp_path / "t.json"
    rc, res = run_script("merge_topology", "--registry", str(reg), "--out", str(out))
    assert rc == 0, res
    topo = json.loads(out.read_text())
    assert set(topo["areas"]) == {"salon", "cocina"}   # batch1 is not an area
    assert len(topo["areas"]["salon"]["entities"]) == 2
    assert [e["entity_id"] for e in topo["no_area"]] == ["sensor.orphan_power"]
    assert res["reconciliation"]["exact"] is True


def test_batched_and_single_area_files_mix(tmp_path):
    reg = build_registry(tmp_path)
    (reg / "attrs" / "batch1.txt").write_text(
        "garage|cover.garage_door|garage||\n"
    )
    rc, res = run_script("merge_topology", "--registry", str(reg),
                         "--out", str(tmp_path / "t.json"))
    assert rc == 0, res
    topo = json.loads((tmp_path / "t.json").read_text())
    assert "garage" in topo["areas"]
    assert topo["counts"]["entities"] == 10


def test_entities_without_attrs_area_reported(tmp_path):
    reg = build_registry(tmp_path)
    (reg / "entities" / "garage.part0.jsonl").write_text(
        '{"entity_id": "cover.garage_door", "domain": "cover"}\n'
    )
    rc, res = run_script("merge_topology", "--registry", str(reg),
                         "--out", str(tmp_path / "t.json"))
    assert rc == 1
    assert any("garage" in p and "attrs" in p for p in res["problems"])
