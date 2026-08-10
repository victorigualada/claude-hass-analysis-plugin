# /// script
# requires-python = ">=3.11"
# dependencies = ["pandas>=2.2", "scipy>=1.13", "numpy>=1.26"]
# ///
"""Dataset contract validator — measures what is ON DISK (Iron Law HA-A16).

Every number this script prints is read back from the written files. Nothing is
carried over from a fetch response, a manifest assertion, or an agent's memory,
because that is exactly how a producer fails to detect its own data loss.

Checks, in order:

1. ``manifest.json`` loads under contract v1 (version, timezone, source,
   tz-aware window) — the same ``load_dataset`` every consumer script uses, so
   "the validator passed" means "the pipeline can read this".
2. Every manifest entity has a series file that parses into the contract shape
   (``points`` for history, ``stats`` for statistics) with tz-aware timestamps.
3. Row counts are RECOUNTED from the files and compared with the manifest.
   ``zero_rows`` is measured, never asserted.
4. Expected-vs-actual entity diff (``--expect``/``--expect-file``) — a worker
   that stopped mid-checklist shows up here as ``missing_entities``.

Exit 0 = dataset is usable and the manifest tells the truth.
Exit 1 = at least one error; the JSON summary names every one of them.

``--fix-counts`` rewrites the manifest's per-entity ``rows`` from the measured
values (and re-validates), turning a count mismatch into a repair instead of a
refetch.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import pandas as pd

sys.path.insert(0, str(Path(__file__).resolve().parent))
from hass_analysis_lib import (  # noqa: E402
    CONTRACT_VERSION,
    ContractError,
    load_dataset,
    load_raw_series,
    summarize_json,
)

# Points outside [start, end] by more than this are reported; recorder rows can
# legitimately sit a hair outside a rounded window.
WINDOW_SLACK = pd.Timedelta(minutes=5)

# Lists in the compact summary are capped; the full report goes to --out.
LIST_CAP = 20

PAYLOAD_KEY = {"history": "points", "statistics": "stats"}


def _cap(items: list) -> list:
    return items[:LIST_CAP]


def _read_payload(path: Path, source: str) -> tuple[list, str | None]:
    """Return (rows, error_code) for one series file, without interpreting it."""
    try:
        data = json.loads(path.read_text())
    except FileNotFoundError:
        return [], "missing_file"
    except json.JSONDecodeError:
        return [], "unparsable_json"
    if not isinstance(data, dict):
        return [], "not_an_object"
    key = PAYLOAD_KEY[source]
    if key not in data:
        # The classic off-contract shape: a fetcher that invented its own schema.
        other = next((k for k in ("states", "history", "values", "data") if k in data), None)
        return [], f"off_contract_payload:{other or 'no_' + key}"
    rows = data[key]
    if not isinstance(rows, list):
        return [], "payload_not_a_list"
    return rows, None


def validate(ds_path: Path, expected: list[str] | None, fix_counts: bool) -> dict:
    report: dict = {"dataset": str(ds_path), "errors": [], "warnings": [], "entities": []}

    try:
        ds = load_dataset(ds_path)
    except ContractError as exc:
        report["errors"].append({"code": "contract", "detail": str(exc)})
        report["ok"] = False
        return report
    except (OSError, json.JSONDecodeError) as exc:
        report["errors"].append({"code": "manifest_unreadable", "detail": str(exc)})
        report["ok"] = False
        return report

    report.update({
        "contract": CONTRACT_VERSION,
        "dataset_id": ds.manifest.get("dataset_id"),
        "source": ds.source,
        "timezone": ds.tz,
        "window": {"start": ds.start.isoformat(), "end": ds.end.isoformat()},
    })

    series_dir = ds_path / "series"
    on_disk = {p.name for p in series_dir.glob("*.json")} if series_dir.is_dir() else set()
    referenced: set[str] = set()
    fixed: list[str] = []

    for meta in ds.manifest["entities"]:
        eid = meta.get("entity_id")
        rel = meta.get("file") or f"series/{eid}.json"
        referenced.add(Path(rel).name)
        ent: dict = {"entity_id": eid, "file": rel}

        rows, code = _read_payload(ds_path / rel, ds.source)
        if code:
            ent.update({"rows_measured": 0, "error": code})
            report["errors"].append({"code": code.split(":")[0], "entity_id": eid,
                                     "detail": code})
            report["entities"].append(ent)
            continue

        measured = len(rows)
        ent["rows_measured"] = measured

        # Parse through the real loader: naive timestamps, malformed points and
        # unreadable stats rows all surface here, exactly as a consumer sees them.
        try:
            series = load_raw_series(ds, eid)
        except ContractError as exc:
            ent["error"] = "unparsable_series"
            report["errors"].append({"code": "unparsable_series", "entity_id": eid,
                                     "detail": str(exc)})
            report["entities"].append(ent)
            continue
        except Exception as exc:  # malformed rows: bad shapes, missing keys
            ent["error"] = "malformed_rows"
            report["errors"].append({"code": "malformed_rows", "entity_id": eid,
                                     "detail": f"{type(exc).__name__}: {exc}"})
            report["entities"].append(ent)
            continue

        ent["rows_unique"] = int(len(series))
        if len(series) < measured:
            report["warnings"].append({"code": "duplicate_timestamps", "entity_id": eid,
                                       "detail": f"{measured - len(series)} duplicate rows"})

        claimed = meta.get("rows")
        if claimed is not None and int(claimed) != measured:
            ent["rows_claimed"] = int(claimed)
            if fix_counts:
                meta["rows"] = measured
                fixed.append(eid)
            else:
                report["errors"].append({
                    "code": "row_count_mismatch", "entity_id": eid,
                    "detail": f"manifest says {claimed}, file holds {measured}"})

        if measured == 0:
            report["errors"].append({"code": "zero_rows", "entity_id": eid,
                                     "detail": "series file has no rows"})
        elif len(series):
            first, last = series.index[0], series.index[-1]
            ent["first"] = first.isoformat()
            ent["last"] = last.isoformat()
            if first < ds.start - WINDOW_SLACK or last > ds.end + WINDOW_SLACK:
                report["warnings"].append({
                    "code": "out_of_window", "entity_id": eid,
                    "detail": f"{first.isoformat()}..{last.isoformat()} vs manifest window"})

        if meta.get("truncated"):
            ent["truncated"] = True

        # `rows_available` is ha_get_history's total_count: how many rows exist
        # in the window, independent of the fetch cap. Holding fewer rows than
        # that without saying `truncated` is undeclared data loss — the manifest
        # would read as a complete fetch.
        available = meta.get("rows_available")
        if available is not None:
            ent["rows_available"] = int(available)
            if measured > int(available):
                report["warnings"].append({
                    "code": "rows_exceed_available", "entity_id": eid,
                    "detail": f"{measured} rows on disk vs total_count {available}"})
            elif measured < int(available) and not meta.get("truncated"):
                report["errors"].append({
                    "code": "undeclared_truncation", "entity_id": eid,
                    "detail": f"{measured} of {available} rows fetched, "
                              "manifest does not set truncated"})
        report["entities"].append(ent)

    orphans = sorted(on_disk - referenced)
    if orphans:
        report["warnings"].append({"code": "orphan_series_files",
                                   "detail": f"{len(orphans)} file(s) not in the manifest",
                                   "files": _cap(orphans)})

    if expected is not None:
        have = {e["entity_id"] for e in ds.manifest["entities"]}
        missing = sorted(set(expected) - have)
        unexpected = sorted(have - set(expected))
        if missing:
            report["errors"].append({"code": "missing_entities",
                                     "detail": f"{len(missing)} expected entities absent "
                                               "from the manifest",
                                     "entity_ids": _cap(missing)})
        if unexpected:
            report["warnings"].append({"code": "unexpected_entities",
                                       "detail": f"{len(unexpected)} entities not requested",
                                       "entity_ids": _cap(unexpected)})

    if fixed:
        (ds_path / "manifest.json").write_text(json.dumps(ds.manifest, indent=1))
        report["fixed_row_counts"] = _cap(fixed)
        report["fixed_row_count_total"] = len(fixed)

    ok_entities = [e for e in report["entities"] if not e.get("error")]
    report["measured"] = {
        "entities_in_manifest": len(ds.manifest["entities"]),
        "series_files_on_disk": len(on_disk),
        "entities_readable": len(ok_entities),
        "rows_total": sum(e["rows_measured"] for e in ok_entities),
        "zero_row_entities": sum(1 for e in ok_entities if e["rows_measured"] == 0),
        "truncated_entities": sum(1 for e in report["entities"] if e.get("truncated")),
    }
    report["ok"] = not report["errors"]
    return report


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--dataset", required=True)
    ap.add_argument("--expect", default=None,
                    help="comma-separated entity_ids the dataset must contain")
    ap.add_argument("--expect-file", default=None,
                    help="file with one expected entity_id per line")
    ap.add_argument("--fix-counts", action="store_true",
                    help="rewrite manifest 'rows' from the measured values")
    ap.add_argument("--out", default=None, help="write the full report JSON here")
    args = ap.parse_args()

    expected: list[str] | None = None
    if args.expect:
        expected = [e.strip() for e in args.expect.split(",") if e.strip()]
    if args.expect_file:
        lines = Path(args.expect_file).read_text().splitlines()
        expected = (expected or []) + [ln.strip() for ln in lines if ln.strip()]

    ds_path = Path(args.dataset)
    report = validate(ds_path, expected, args.fix_counts)

    out_path = Path(args.out) if args.out else ds_path / "validation.json"
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(report, default=str, indent=1))

    summary = {
        "ok": report["ok"],
        "dataset": report["dataset"],
        "dataset_id": report.get("dataset_id"),
        "source": report.get("source"),
        "window": report.get("window"),
        "measured": report.get("measured"),
        "error_count": len(report["errors"]),
        "warning_count": len(report["warnings"]),
        "results_file": str(out_path),
        # 'top' is the field summarize_json truncates under the 8 KB cap.
        "top": _cap(report["errors"]) + _cap(report["warnings"]),
    }
    for key in ("fixed_row_count_total",):
        if key in report:
            summary[key] = report[key]
    print(summarize_json(summary))
    return 0 if report["ok"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
