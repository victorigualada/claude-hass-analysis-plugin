"""Tests for build_automation_refs.py — the entity->controllers reverse index."""

import json
from pathlib import Path

from conftest import run_script


def write_config(configs: Path, kind: str, ref: str, cfg: dict) -> None:
    d = configs / kind
    d.mkdir(parents=True, exist_ok=True)
    (d / f"{ref}.json").write_text(json.dumps(cfg))


def build(root: Path) -> dict:
    """Populate a configs dir covering every reference shape, then build."""
    configs = root / "configs"

    # Automation: entity trigger, device trigger, area+entity action targets,
    # a condition entity, and a dynamic template in an action.
    write_config(configs, "automation", "automation.evening_lights", {
        "id": "1699",
        "alias": "Evening lights",
        "triggers": [
            {"trigger": "state", "entity_id": "binary_sensor.living_motion"},
            {"trigger": "device", "device_id": "dev_motion_abc", "domain": "binary_sensor"},
            {"trigger": "sun", "event": "sunset"},
        ],
        "conditions": [
            {"condition": "state", "entity_id": "input_boolean.guest_mode", "state": "off"},
        ],
        "actions": [
            {"action": "light.turn_on",
             "target": {"entity_id": ["light.living_main"], "area_id": "living_room"}},
            {"action": "switch.turn_on", "target": {"device_id": "dev_relay_def"}},
            {"action": "notify.mobile",
             "data": {"message": "temp is {{ states('sensor.living_temp') }}"}},
        ],
    })

    # Legacy singular keys + a state.attr template + a truly dynamic template.
    write_config(configs, "automation", "automation.legacy", {
        "id": "42",
        "trigger": {"platform": "state", "entity_id": "sensor.kitchen_humidity"},
        "action": [
            {"service": "light.turn_on",
             "data_template": {"brightness": "{{ states.sensor.living_temp.state | int }}"}},
            {"service": "light.turn_off",
             "target": {"entity_id": "{{ expand(trigger.entity_id) }}"}},
        ],
    })

    # Script: sequence only, all actions.
    write_config(configs, "script", "script.goodnight", {
        "alias": "Goodnight",
        "sequence": [
            {"action": "lock.lock", "target": {"entity_id": "lock.front_door"}},
        ],
    })

    # Scene: entities mapping = writes.
    write_config(configs, "scene", "scene.movie", {
        "id": "movie1",
        "name": "Movie",
        "entities": {"light.living_main": {"state": "on", "brightness": 40},
                     "cover.living_blinds": "closed"},
    })

    out = root / "automation_refs.json"
    rc, summary = run_script("build_automation_refs",
                             "--configs", str(configs), "--out", str(out),
                             "--now", "2026-08-10T00:00:00+00:00")
    assert rc == 0, summary
    return json.loads(out.read_text())


def test_direct_entity_reference_with_role(tmp_path):
    idx = build(tmp_path)
    # binary_sensor.living_motion is a trigger of the evening automation.
    entry = idx["by_entity"]["binary_sensor.living_motion"]
    assert entry == [{"ref": "automation.evening_lights", "roles": ["trigger"], "via": "direct"}]


def test_action_target_entity_is_write_role(tmp_path):
    idx = build(tmp_path)
    refs = {e["ref"]: e for e in idx["by_entity"]["light.living_main"]}
    # Referenced by the automation action target AND set by the scene.
    assert refs["automation.evening_lights"]["roles"] == ["action"]
    assert refs["scene.movie"]["roles"] == ["action"]
    assert refs["scene.movie"]["via"] == "direct"


def test_device_and_area_are_separate_buckets(tmp_path):
    idx = build(tmp_path)
    # Device trigger + device action target land in by_device, not by_entity.
    assert idx["by_device"]["dev_motion_abc"] == [
        {"ref": "automation.evening_lights", "roles": ["trigger"]}]
    assert idx["by_device"]["dev_relay_def"] == [
        {"ref": "automation.evening_lights", "roles": ["action"]}]
    assert idx["by_area"]["living_room"] == [
        {"ref": "automation.evening_lights", "roles": ["action"]}]
    # device/area entries carry no `via` (the bucket name is the via).
    assert "via" not in idx["by_device"]["dev_motion_abc"][0]


def test_template_static_entity_extraction(tmp_path):
    idx = build(tmp_path)
    # states('sensor.living_temp') inside an action message -> template-static.
    entry = {e["ref"]: e for e in idx["by_entity"]["sensor.living_temp"]}
    assert entry["automation.evening_lights"]["via"] == "template-static"
    assert entry["automation.evening_lights"]["roles"] == ["action"]
    # states.sensor.living_temp.state form is also captured (from the legacy one).
    assert entry["automation.legacy"]["via"] == "template-static"


def test_legacy_singular_trigger_key(tmp_path):
    idx = build(tmp_path)
    assert idx["by_entity"]["sensor.kitchen_humidity"] == [
        {"ref": "automation.legacy", "roles": ["trigger"], "via": "direct"}]


def test_unresolved_templates_counted(tmp_path):
    idx = build(tmp_path)
    # The `{{ expand(trigger.entity_id) }}` target is dynamic and uncounted as
    # an entity — it must bump the honesty marker instead.
    assert idx["unresolved_templates"] >= 1
    # And it did NOT invent an entity for trigger.entity_id.
    assert "trigger.entity_id" not in idx["by_entity"]


def test_service_names_are_not_mistaken_for_entities(tmp_path):
    idx = build(tmp_path)
    # `light.turn_on` etc. are service ids, never entities — outside templates
    # they must never appear in by_entity.
    assert "light.turn_on" not in idx["by_entity"]
    assert "switch.turn_on" not in idx["by_entity"]
    assert "lock.lock" not in idx["by_entity"]


def test_script_sequence_and_source_counts(tmp_path):
    idx = build(tmp_path)
    assert idx["by_entity"]["lock.front_door"] == [
        {"ref": "script.goodnight", "roles": ["action"], "via": "direct"}]
    assert idx["source"] == {"automation": 2, "script": 1, "scene": 1}


def test_refs_echo_id_and_alias(tmp_path):
    idx = build(tmp_path)
    assert idx["refs"]["automation.evening_lights"] == {
        "kind": "automation", "id": "1699", "alias": "Evening lights"}


def test_direct_wins_over_template_static_via(tmp_path):
    root = tmp_path
    configs = root / "configs"
    write_config(configs, "automation", "automation.mixed", {
        "triggers": [{"trigger": "state", "entity_id": "sensor.x"}],
        "actions": [{"action": "notify.x", "data": {"m": "{{ states('sensor.x') }}"}}],
    })
    out = root / "refs.json"
    rc, _ = run_script("build_automation_refs", "--configs", str(configs),
                       "--out", str(out), "--now", "2026-08-10T00:00:00+00:00")
    assert rc == 0
    idx = json.loads(out.read_text())
    entry = idx["by_entity"]["sensor.x"][0]
    assert entry["via"] == "direct"          # direct reference wins
    assert entry["roles"] == ["action", "trigger"]


def test_missing_configs_dir_is_input_error(tmp_path):
    rc, res = run_script("build_automation_refs",
                         "--configs", str(tmp_path / "nope"),
                         "--out", str(tmp_path / "o.json"))
    assert rc == 2
    assert res["error"] == "configs_dir_missing"


def test_unparseable_config_recorded_not_fatal(tmp_path):
    configs = tmp_path / "configs"
    (configs / "automation").mkdir(parents=True)
    (configs / "automation" / "automation.broken.json").write_text("{not json")
    (configs / "automation" / "automation.ok.json").write_text(
        json.dumps({"trigger": {"platform": "state", "entity_id": "sensor.ok"}}))
    out = tmp_path / "refs.json"
    rc, summary = run_script("build_automation_refs", "--configs", str(configs),
                             "--out", str(out), "--now", "2026-08-10T00:00:00+00:00")
    assert rc == 0
    idx = json.loads(out.read_text())
    assert idx["unparseable"] == ["automation/automation.broken.json"]
    assert "sensor.ok" in idx["by_entity"]
