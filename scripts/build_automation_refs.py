# /// script
# requires-python = ">=3.11"
# dependencies = []
# ///
"""Deterministic reverse index: entity/device/area -> the automations, scripts
and scenes that reference it. Writes cache/automation_refs.json.

Why this exists
---------------
Home Assistant computes this graph itself (the `search` integration, powering
the device page's "automations that use this device"), but ha-mcp does not
expose that WS command. So the plugin reconstructs it from configs — the same
way HA does internally: parse each automation's triggers/conditions/actions
into referenced entities, devices and areas, then invert.

Persistence-inversion contract (same as merge_topology.py): a subagent dumps
each config body to disk, and THIS script — run by the main session — parses
and inverts them. No MCP access here; input is files on disk.

topology.json carries NO device_id per entity (attrs render is
eid|device_class|unit|state_class), so this script cannot resolve a
device_id/area_id reference back to entity_ids. It doesn't try. It emits three
independent reverse maps mirroring HA's own helpers —
`automations_with_entity`, `automations_with_device`, `automations_with_area` —
and the CONSUMER unions them: for entity X with device D and area A, the
controllers touching X are by_entity[X] + by_device[D] + by_area[A]. The
provenance-scout already fetches D (ha_get_entity) and has A (topology).

Input layout (written by a config-dump worker):

  <configs>/automation/<ref>.json   # one config body per file, `ref` = filename stem
  <configs>/script/<ref>.json       # (ideally the entity_id, e.g. automation.evening.json)
  <configs>/scene/<ref>.json        # content = the raw config dict

`ref` (the filename stem) is the canonical id echoed into every entry, so name
the file after the entity_id when you have it. `id`/`alias` from the body are
echoed too for cross-matching against traces/logbook.

Role and direction
-------------------
Every reference carries the section it appeared in: `trigger`, `condition` or
`action` (script `sequence` and scene `entities` -> `action`). That is the
causal-direction signal the verifier needs: pair member A in a `trigger` and B
in an `action` of ONE automation is A-drives-B — a mechanical link, not a
finding (hidden-controllers COMMON-CAUSE-AUTOMATION). Granularity is the
top-level section: an entity read inside an action-block condition still lands
under `action`. The index is a fast pre-filter; provenance-scout re-reads the
flagged config body for exact role.

Honesty marker
--------------
`unresolved_templates` counts template strings that build or select entity_ids
dynamically (expand() over a variable, states[...], trigger.entity_id, string
concatenation, ...). Their targets are NOT in by_entity — absence of an entity
from this index is not proof no automation touches it. Consumers must surface
this, per the plugin's UNVERIFIED-not-silence rule.

Scope: automations, scripts, scenes — the controllers that actuate. Template
and threshold *helpers* (Layer-3 derivation) are a separate concern the
provenance-scout still searches live; they are not parsed here.

Exit codes: 0 = built; 2 = usage/input error (no configs dir).
"""

from __future__ import annotations

import argparse
import json
import re
from datetime import datetime, timezone
from pathlib import Path

# Config sections -> role. HA accepts singular and plural spellings.
TRIGGER_KEYS = ("triggers", "trigger")
CONDITION_KEYS = ("conditions", "condition")
ACTION_KEYS = ("actions", "action")

# Keys whose values are literal id references (str or list of str).
ID_KEYS = {
    "entity_id": "entity",
    "device_id": "device",
    "area_id": "area",
    "label_id": "label",
}

ENTITY_SHAPE = re.compile(r"^[a-z_]+\.[a-z0-9_]+$")

# Literal entity_ids inside a template string: states('x'), is_state('x',..),
# state_attr('x',..), expand('x'), has_value('x'), and states.domain.object.
_TPL_FUNC = re.compile(
    r"(?:states|is_state|is_state_attr|state_attr|expand|has_value)\(\s*"
    r"['\"]([a-z_]+\.[a-z0-9_]+)['\"]"
)
_TPL_ATTR = re.compile(r"states\.([a-z_]+\.[a-z0-9_]+)")

# Signals that a template resolves entities dynamically — we cannot follow
# these statically, so each occurrence bumps unresolved_templates.
_DYNAMIC_MARKERS = (
    "states[",
    "expand(",  # counted only when no literal was extracted (see scan_template)
    "device_entities(",
    "area_entities(",
    "integration_entities(",
    "label_entities(",
    "floor_entities(",
    "trigger.entity_id",
    "trigger.to_state",
    "trigger.from_state",
    " ~ ",
    "namespace(",
)


def _is_template(s: str) -> bool:
    return "{{" in s or "{%" in s


def scan_template(text: str, entities: set[str]) -> int:
    """Add literal entity_ids found in a template to `entities`.
    Return 1 if the template also selects entities dynamically, else 0."""
    literals = set(_TPL_FUNC.findall(text)) | set(_TPL_ATTR.findall(text))
    entities |= literals
    # `expand(` with a literal arg is already captured; only count it dynamic
    # when it wraps a non-literal (variable/group-of-groups) — approximated as
    # "expand( appears but contributed no literal here".
    dynamic = any(
        m in text for m in _DYNAMIC_MARKERS if m != "expand("
    ) or ("expand(" in text and not literals)
    return 1 if dynamic else 0


class Refs:
    """Accumulator: bucket -> id -> ref -> set(roles), plus a per-entity via map."""

    def __init__(self) -> None:
        self.buckets: dict[str, dict[str, dict[str, set[str]]]] = {
            "entity": {},
            "device": {},
            "area": {},
            "label": {},
        }
        # (entity-id, ref) -> "direct" | "template-static" (direct wins if a
        # config references the same entity both ways).
        self.entity_via: dict[tuple[str, str], str] = {}
        self.unresolved_templates = 0

    def add(self, bucket: str, ref: str, role: str, ids, via: str | None = None) -> None:
        if isinstance(ids, str):
            ids = [ids]
        for raw in ids:
            if not isinstance(raw, str):
                continue
            eid = raw.strip()
            # entity ids must look like domain.object; device/area/label ids are
            # opaque registry strings — accept any non-empty token.
            if bucket == "entity":
                if not ENTITY_SHAPE.match(eid):
                    continue
            elif not eid:
                continue
            self.buckets[bucket].setdefault(eid, {}).setdefault(ref, set()).add(role)
            if bucket == "entity" and via:
                key = (eid, ref)
                if via == "direct" or key not in self.entity_via:
                    self.entity_via[key] = via

    def emit_bucket(self, bucket: str) -> dict:
        out: dict[str, list[dict]] = {}
        for eid, by_ref in sorted(self.buckets[bucket].items()):
            entries = []
            for ref, roles in sorted(by_ref.items()):
                entry = {"ref": ref, "roles": sorted(roles)}
                if bucket == "entity":
                    entry["via"] = self.entity_via.get((eid, ref), "direct")
                entries.append(entry)
            out[eid] = entries
        return out


def harvest(node, role: str, refs: Refs, ref: str) -> None:
    """Recursively walk a config subtree under a known role, collecting ids
    and scanning template strings."""
    if isinstance(node, dict):
        for key, val in node.items():
            bucket = ID_KEYS.get(key)
            if bucket is not None:
                _harvest_id_value(val, bucket, role, refs, ref)
                continue
            if isinstance(val, str) and _is_template(val):
                _harvest_template_string(val, role, refs, ref)
            else:
                harvest(val, role, refs, ref)
    elif isinstance(node, list):
        for item in node:
            harvest(item, role, refs, ref)
    elif isinstance(node, str) and _is_template(node):
        _harvest_template_string(node, role, refs, ref)


def _harvest_id_value(val, bucket: str, role: str, refs: Refs, ref: str) -> None:
    """A value under entity_id/device_id/area_id/label_id — may be a str, a
    list, or itself a template (e.g. entity_id: '{{ trigger.entity_id }}')."""
    if isinstance(val, str) and _is_template(val):
        _harvest_template_string(val, role, refs, ref)
        return
    if isinstance(val, list):
        for v in val:
            if isinstance(v, str) and _is_template(v):
                _harvest_template_string(v, role, refs, ref)
            else:
                refs.add(bucket, ref, role, v, via="direct" if bucket == "entity" else None)
        return
    refs.add(bucket, ref, role, val, via="direct" if bucket == "entity" else None)


def _harvest_template_string(text: str, role: str, refs: Refs, ref: str) -> None:
    found: set[str] = set()
    refs.unresolved_templates += scan_template(text, found)
    for eid in found:
        refs.add("entity", ref, role, eid, via="template-static")


def parse_config(kind: str, ref: str, cfg: dict, refs: Refs) -> None:
    if kind == "scene":
        # scene: entities is a mapping entity_id -> desired state (all writes).
        ents = cfg.get("entities")
        if isinstance(ents, dict):
            for eid in ents:
                refs.add("entity", ref, "action", eid, via="direct")
        return
    if kind == "script":
        for key in ACTION_KEYS + ("sequence",):
            if key in cfg:
                harvest(cfg[key], "action", refs, ref)
        return
    # automation
    for keys, role in (
        (TRIGGER_KEYS, "trigger"),
        (CONDITION_KEYS, "condition"),
        (ACTION_KEYS, "action"),
    ):
        for key in keys:
            if key in cfg:
                harvest(cfg[key], role, refs, ref)


def load_configs(configs: Path):
    """Yield (kind, ref, cfg) for every config file; collect unparseable."""
    unparseable: list[str] = []
    counts = {"automation": 0, "script": 0, "scene": 0}
    for kind in ("automation", "script", "scene"):
        kdir = configs / kind
        if not kdir.is_dir():
            continue
        for f in sorted(kdir.glob("*.json")):
            try:
                cfg = json.loads(f.read_text())
            except (json.JSONDecodeError, OSError):
                unparseable.append(f"{kind}/{f.name}")
                continue
            if not isinstance(cfg, dict):
                unparseable.append(f"{kind}/{f.name}")
                continue
            counts[kind] += 1
            yield kind, f.stem, cfg
    load_configs.unparseable = unparseable  # type: ignore[attr-defined]
    load_configs.counts = counts  # type: ignore[attr-defined]


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--configs", required=True,
                    help="dir with automation/ script/ scene/ subdirs of *.json config bodies")
    ap.add_argument("--out", required=True, help="automation_refs.json path to write")
    ap.add_argument("--now", default=None, help="ISO timestamp override (tests)")
    args = ap.parse_args()

    configs = Path(args.configs)
    if not configs.is_dir():
        print(json.dumps({"error": "configs_dir_missing", "path": str(configs)}))
        return 2

    refs = Refs()
    loader = load_configs(configs)
    echo: dict[str, dict] = {}  # ref -> {id, alias, kind}
    for kind, ref, cfg in loader:
        parse_config(kind, ref, cfg, refs)
        meta = {"kind": kind}
        if isinstance(cfg.get("id"), (str, int)):
            meta["id"] = cfg["id"]
        if isinstance(cfg.get("alias"), str):
            meta["alias"] = cfg["alias"]
        echo[ref] = meta

    built = args.now or datetime.now(timezone.utc).isoformat()
    result = {
        "contract": 1,
        "built": built,
        "source": load_configs.counts,  # type: ignore[attr-defined]
        "unresolved_templates": refs.unresolved_templates,
        "unparseable": load_configs.unparseable,  # type: ignore[attr-defined]
        "refs": echo,
        "by_entity": refs.emit_bucket("entity"),
        "by_device": refs.emit_bucket("device"),
        "by_area": refs.emit_bucket("area"),
        "by_label": refs.emit_bucket("label"),
    }
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(result, indent=1))

    print(json.dumps({
        "out": str(out),
        "source": result["source"],
        "indexed": {
            "entities": len(result["by_entity"]),
            "devices": len(result["by_device"]),
            "areas": len(result["by_area"]),
            "labels": len(result["by_label"]),
        },
        "unresolved_templates": result["unresolved_templates"],
        "unparseable": result["unparseable"][:10],
    }))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
