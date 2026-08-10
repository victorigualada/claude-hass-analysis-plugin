# /// script
# requires-python = ">=3.11"
# dependencies = []
# ///
"""Deterministic merge of topology worker dumps into cache/topology.json.

Persistence-inversion contract: subagents cannot reliably serialize a large
merged JSON from end-of-run memory — they fetch fine, then summarize instead
of persisting. So workers write small files immediately after every fetch,
and THIS script — run by the main session — does the merge, classification,
and reconciliation.

Expected registry layout (written by topology workers):

  <registry>/attrs/<area>.txt                     # single-area render:
                                                  # eid|device_class|unit|state_class
                                                  # (LIVE state machine = active)
  <registry>/attrs/batch<N>.txt                   # multi-area render:
                                                  # area|eid|device_class|unit|state_class
                                                  # (empty area field = no-area)
  <registry>/attrs/_no_area.<domain>.txt          # per-domain no-area renders
  <registry>/entities/<area>.part<offset>.jsonl   # OPTIONAL ha_search page dumps
                                                  # (registry membership incl.
                                                  # DISABLED entities)
  <registry>/floors.json                          # optional ha_list_floors_areas dump

Rules:
- attrs files are the AUTHORITATIVE active membership + metadata (ha_search
  results carry no device_class/unit).
- entities-minus-attrs per area = registry-but-not-live ⇒ `inactive_entities`
  (disabled in the registry). Not data loss, not analyzable.
- `_`-prefixed filenames are never parsed as areas.
- statistics availability = the `state_class` attribute (no probe fetches).
- `digests` mirror what a one-call template probe can recompute against the
  live instance (see the /hass:map cache check), so membership staleness is
  detectable — and localizable to an area — without a full re-dump.

Exit codes: 0 = merged + reconciliation exact; 1 = reconciliation mismatch
(topology.json still written, `partial` forced true); 2 = usage/input error.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
from datetime import datetime, timezone
from pathlib import Path

BINARY_DOMAINS = {"binary_sensor", "switch", "lock", "input_boolean", "cover", "light"}
PRESENCE_DOMAINS = {"person", "device_tracker"}


def infer_kind(domain: str, device_class: str, unit: str, state_class: str) -> str:
    if domain in BINARY_DOMAINS or domain in PRESENCE_DOMAINS:
        return "binary"
    if domain in ("sensor", "number", "input_number", "counter"):
        if unit or state_class:
            return "numeric"
        # device classes that are numeric even unitless
        if device_class in ("battery", "humidity", "temperature", "power", "energy",
                            "illuminance", "pressure", "co2", "pm25", "signal_strength"):
            return "numeric"
        return "categorical"
    return "categorical"


def digest_ids(ids) -> str:
    """md5 over a sorted, comma-joined id list.

    Mirrors exactly what one template render can compute against the live
    instance (`area_entities(a) | sort | join(',') | md5`), so a probe result
    and the cached value never disagree for formatting reasons. A change
    detector, not a security primitive — hence usedforsecurity=False, which
    also keeps it working on FIPS-enabled hosts.
    """
    return hashlib.md5(",".join(sorted(ids)).encode(), usedforsecurity=False).hexdigest()


def parse_attr_line(line: str) -> tuple[str | None, dict] | None:
    """Parse one render line. Two formats:

    4 fields — ``eid|device_class|unit|state_class`` → area comes from the
    filename (single-area render).
    5 fields — ``area|eid|device_class|unit|state_class`` → area is inline
    (batched multi-area render; empty area field = no-area entity).

    Returns (area_or_None, record); None for non-data lines.
    """
    line = line.strip()
    if not line or line in ("TRUNCATED",) or "|" not in line:
        return None
    raw = line.split("|")
    if len(raw) >= 5 and "." in raw[1]:
        area = raw[0].strip() or None
        eid = raw[1].strip()
        rest = raw[2:5]
    else:
        area = None
        parts = (raw + ["", "", ""])[:4]
        eid = parts[0].strip()
        rest = parts[1:4]
        if "." not in eid:
            return None
    domain = eid.split(".", 1)[0]
    device_class, unit, state_class = ((p.strip() for p in (rest + ["", "", ""])[:3]))
    rec = {
        "entity_id": eid,
        "domain": domain,
        "device_class": device_class or None,
        "unit": unit or None,
        "state_class": state_class or None,
        "kind": infer_kind(domain, device_class, unit, state_class),
        "has_statistics": bool(state_class),
    }
    return (area, rec)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--registry", required=True, help="cache/registry dir with entities/ and attrs/")
    ap.add_argument("--out", required=True, help="topology.json path to write")
    ap.add_argument("--instance", default=None, help="optional cache/instance.json for version/tz")
    ap.add_argument("--expected-areas", default=None,
                    help="comma-separated area list; missing attrs files are reported")
    args = ap.parse_args()

    reg = Path(args.registry)
    attrs_dir = reg / "attrs"
    ent_dir = reg / "entities"
    if not attrs_dir.is_dir():
        print(json.dumps({"error": "attrs_dir_missing", "path": str(attrs_dir)}))
        return 2

    problems: list[str] = []

    # --- active membership + metadata from attrs (authoritative) -------------
    areas: dict[str, dict] = {}
    no_area: dict[str, dict] = {}
    seen: dict[str, str] = {}  # eid -> first location (dupe detection)
    dupes: list[str] = []

    for f in sorted(attrs_dir.glob("*.txt")):
        stem = f.stem
        # `_`-prefixed files (no-area renders) and `batch*` files (multi-area
        # renders with an inline area column) are never area names themselves.
        is_no_area_file = stem.startswith("_")
        is_batch_file = stem.startswith("batch")
        if not is_no_area_file and not is_batch_file:
            areas.setdefault(stem, {"entities": [], "inactive_entities": []})
        truncated = False
        for line in f.read_text().splitlines():
            if line.strip() == "TRUNCATED":
                truncated = True
                continue
            parsed = parse_attr_line(line)
            if parsed is None:
                continue
            inline_area, rec = parsed
            if inline_area is not None:
                bucket_name = inline_area
            elif is_no_area_file or is_batch_file:
                bucket_name = "no_area"
            else:
                bucket_name = stem
            eid = rec["entity_id"]
            if eid in seen:
                if seen[eid] != bucket_name:
                    dupes.append(f"{eid} ({seen[eid]} + {bucket_name})")
                continue
            seen[eid] = bucket_name
            if bucket_name == "no_area":
                no_area[eid] = rec
            else:
                areas.setdefault(bucket_name, {"entities": [], "inactive_entities": []})
                areas[bucket_name]["entities"].append(rec)
        if truncated:
            problems.append(f"attrs/{f.name} contains TRUNCATED — re-render in smaller batches (fewer areas/domains per render, alphabetical split)")

    # --- registry membership from search dumps (inactive detection) ----------
    inactive_total = 0
    attrs_only_violations: list[str] = []
    if ent_dir.is_dir():
        for f in sorted(ent_dir.glob("*.jsonl")):
            area = f.name.split(".part")[0]
            if area.startswith("_"):
                continue
            registry_ids: set[str] = set()
            for line in f.read_text().splitlines():
                line = line.strip()
                if not line:
                    continue
                try:
                    registry_ids.add(json.loads(line)["entity_id"])
                except (json.JSONDecodeError, KeyError):
                    problems.append(f"entities/{f.name}: unparseable line skipped")
            if area not in areas:
                problems.append(f"entities for area '{area}' have no attrs/{area}.txt (worker stopped mid-checklist?)")
                continue
            active_ids = {e["entity_id"] for e in areas[area]["entities"]}
            inactive = sorted(registry_ids - active_ids)
            extra = sorted(active_ids - registry_ids)
            existing = set(areas[area]["inactive_entities"])
            areas[area]["inactive_entities"].extend(e for e in inactive if e not in existing)
            if extra:
                attrs_only_violations.append(f"{area}: {len(extra)} attrs-only entities (template saw what search didn't): {extra[:3]}")
        inactive_total = sum(len(a["inactive_entities"]) for a in areas.values())

    # --- expected-areas checklist -------------------------------------------
    if args.expected_areas:
        expected = {a.strip() for a in args.expected_areas.split(",") if a.strip()}
        missing = sorted(expected - set(areas))
        if missing:
            problems.append(f"missing attrs for expected areas: {missing}")

    # --- floors (optional) ---------------------------------------------------
    floors = None
    floors_file = reg / "floors.json"
    if floors_file.exists():
        try:
            floors = json.loads(floors_file.read_text())
        except json.JSONDecodeError:
            problems.append("floors.json unparseable — omitted")

    # --- instance info (optional) -------------------------------------------
    ha_version = tz = None
    if args.instance and Path(args.instance).exists():
        try:
            inst = json.loads(Path(args.instance).read_text())
            ha_version, tz = inst.get("version"), inst.get("timezone")
        except json.JSONDecodeError:
            problems.append("instance.json unparseable — version/tz omitted")

    # --- counts + reconciliation --------------------------------------------
    all_active = [e for a in areas.values() for e in a["entities"]] + list(no_area.values())
    counts = {
        "entities": len(all_active),
        "numeric": sum(1 for e in all_active if e["kind"] == "numeric"),
        "binary": sum(1 for e in all_active if e["kind"] == "binary"),
        "categorical": sum(1 for e in all_active if e["kind"] == "categorical"),
        "with_statistics": sum(1 for e in all_active if e["has_statistics"]),
        "inactive": inactive_total,
    }
    per_area_sum = sum(len(a["entities"]) for a in areas.values())
    recon_ok = per_area_sum + len(no_area) == counts["entities"] and not dupes
    partial = bool(problems) or not recon_ok

    # --- membership digests (freshness-probe targets) ------------------------
    # The /hass:map cache check re-computes these live and compares. A
    # mismatch localizes the stale level — the area SET (rebuild: the batch
    # plan derives from it), one area (scoped --areas refresh), or the
    # no-area bucket (Phase C only). Counts ride along as the degraded
    # comparison when the md5 template filter is unavailable.
    # Zero-entity areas are excluded on BOTH sides: HA's `areas()` lists every
    # registry area including empty ones, but a batched render emits no line
    # for an empty area so it never reaches `areas` here. Counting them one
    # side only would mismatch the area digest on every run and force a
    # pointless rebuild. Nothing is lost — an empty area is unanalyzable.
    live_areas = {name: a for name, a in areas.items() if a["entities"]}
    digests = {
        "algorithm": "md5(sorted ids joined with ','), zero-entity areas excluded",
        "areas": digest_ids(live_areas),
        "per_area": {
            name: {
                "count": len(a["entities"]),
                "digest": digest_ids(e["entity_id"] for e in a["entities"]),
            }
            for name, a in sorted(live_areas.items())
        },
        "no_area": {"count": len(no_area), "digest": digest_ids(no_area)},
    }

    topology = {
        "built": datetime.now(timezone.utc).isoformat(),
        "ha_version": ha_version,
        "timezone": tz,
        "partial": partial,
        "problems": problems,
        "floors": floors,
        "areas": {name: a for name, a in sorted(areas.items())},
        "no_area": sorted(no_area.values(), key=lambda e: e["entity_id"]),
        "counts": counts,
        "digests": digests,
    }
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(topology, indent=1))

    print(json.dumps({
        "out": str(out),
        "counts": counts,
        "areas": len(areas),
        "reconciliation": {
            "per_area_sum": per_area_sum,
            "no_area": len(no_area),
            "total": counts["entities"],
            "exact": recon_ok,
            "dupes": dupes[:10],
        },
        "attrs_only_violations": attrs_only_violations[:5],
        "partial": partial,
        "problems": problems[:10],
    }))
    return 0 if (recon_ok and not problems) else 1


if __name__ == "__main__":
    raise SystemExit(main())
