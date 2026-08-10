"""Tests for merge_topology.py — the persistence-inversion merge."""

import hashlib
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


def probe_digest(*ids: str) -> str:
    """What ONE `| sort | join(',') | md5` template render produces.

    Computed independently of the script so these tests pin the wire format
    the /hass:map freshness probe depends on — if the merge ever changes how
    it digests, the probe stops agreeing with the cache and every check
    reports a false change.
    """
    return hashlib.md5(",".join(sorted(ids)).encode()).hexdigest()


def test_digests_match_probe_format(tmp_path):
    reg = build_registry(tmp_path)
    out = tmp_path / "topology.json"
    rc, _ = run_script("merge_topology", "--registry", str(reg), "--out", str(out))
    assert rc == 0
    digests = json.loads(out.read_text())["digests"]

    assert digests["areas"] == probe_digest("kitchen", "living_room")
    assert digests["per_area"]["kitchen"] == {
        "count": 3,
        "digest": probe_digest("sensor.kitchen_humidity", "switch.kitchen_kettle",
                               "sensor.kitchen_mode"),
    }
    # Disabled entities are NOT live membership — a template probe can't see
    # them, so they must not leak into the digest.
    assert "sensor.kitchen_old_disabled" not in json.dumps(digests)
    assert digests["no_area"] == {
        "count": 2,
        "digest": probe_digest("sensor.orphan_pressure", "device_tracker.phone_victor"),
    }


def test_digest_detects_rename_that_counts_miss(tmp_path):
    """The case that motivates digests: same counts, different entities."""
    before = tmp_path / "before.json"
    reg = build_registry(tmp_path)
    run_script("merge_topology", "--registry", str(reg), "--out", str(before))

    # One entity renamed in HA — every count is identical.
    reg2 = build_registry(tmp_path / "after")
    (reg2 / "attrs" / "kitchen.txt").write_text(
        "sensor.kitchen_humidity|humidity|%|measurement\n"
        "switch.kitchen_boiler|||\n"          # was switch.kitchen_kettle
        "sensor.kitchen_mode|||\n"
    )
    after = tmp_path / "after.json"
    run_script("merge_topology", "--registry", str(reg2), "--out", str(after))

    d1 = json.loads(before.read_text())["digests"]
    d2 = json.loads(after.read_text())["digests"]
    assert d1["per_area"]["kitchen"]["count"] == d2["per_area"]["kitchen"]["count"]
    assert d1["per_area"]["kitchen"]["digest"] != d2["per_area"]["kitchen"]["digest"]
    assert d1["areas"] == d2["areas"]          # area set unchanged → scoped refresh
    assert d1["per_area"]["living_room"] == d2["per_area"]["living_room"]


def test_zero_entity_areas_excluded_from_digests(tmp_path):
    """HA's areas() lists empty registry areas; batched renders never emit
    them. Counting them here would mismatch the probe on every run."""
    reg = build_registry(tmp_path)
    (reg / "attrs" / "sala_de_estar.txt").write_text("")   # area exists, no entities
    out = tmp_path / "t.json"
    run_script("merge_topology", "--registry", str(reg), "--out", str(out))
    topo = json.loads(out.read_text())

    assert "sala_de_estar" in topo["areas"]                # still inventoried
    assert "sala_de_estar" not in topo["digests"]["per_area"]
    assert topo["digests"]["areas"] == probe_digest("kitchen", "living_room")


def test_area_set_change_shows_in_areas_digest(tmp_path):
    reg = build_registry(tmp_path)
    (reg / "attrs" / "garage.txt").write_text("cover.garage_door|garage||\n")
    out = tmp_path / "t.json"
    run_script("merge_topology", "--registry", str(reg), "--out", str(out))
    digests = json.loads(out.read_text())["digests"]
    assert digests["areas"] == probe_digest("kitchen", "living_room", "garage")


def test_entities_without_attrs_area_reported(tmp_path):
    reg = build_registry(tmp_path)
    (reg / "entities" / "garage.part0.jsonl").write_text(
        '{"entity_id": "cover.garage_door", "domain": "cover"}\n'
    )
    rc, res = run_script("merge_topology", "--registry", str(reg),
                         "--out", str(tmp_path / "t.json"))
    assert rc == 1
    assert any("garage" in p and "attrs" in p for p in res["problems"])
