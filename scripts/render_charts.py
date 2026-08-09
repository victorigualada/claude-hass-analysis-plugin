# /// script
# requires-python = ">=3.11"
# dependencies = ["pandas>=2.2", "numpy>=1.26"]
# ///
"""Deterministic inline-SVG chart snippets for report artifacts.

Compute-never-eyeball (HA-A2) applied to visuals: numbers and geometry come
from script results, not from the LLM. Emits self-contained ``<svg>`` snippets
styled with the report template's CSS variables (var(--accent) etc.), each with
``role="img"`` and an ``aria-label``. Claude pastes them into
``templates/artifact-report.html`` chart cards verbatim.

Chart families:
  bars     --results correlate.json|event_window.json   → ranked |effect| bars
  leadlag  --results event_window.json                  → signed median-offset bars
  hourly   --dataset DIR --entity E                     → mean-by-hour profile (numeric)
                                                          or events-by-hour bars (binary)
  scatter  --dataset DIR --pair a:b                     → grid-aligned scatter

Outputs to --out-dir (default: charts/ next to the results file), prints a JSON
map {chart_name: path}.
"""

from __future__ import annotations

import argparse
import html
import json
import sys
from pathlib import Path

import numpy as np
import pandas as pd

sys.path.insert(0, str(Path(__file__).resolve().parent))
from hass_analysis_lib import (  # noqa: E402
    binary_series,
    default_grid,
    grid_index,
    load_dataset,
    numeric_series,
    parse_timedelta,
    to_grid,
    transitions,
)

W, PAD_L = 400, 8
MONO = 'font-family="var(--mono)"'


def esc(s: str) -> str:
    return html.escape(str(s), quote=True)


def svg_wrap(body: str, height: int, label: str) -> str:
    return (
        f'<svg viewBox="0 0 {W} {height}" role="img" aria-label="{esc(label)}" '
        f'xmlns="http://www.w3.org/2000/svg">\n<g {MONO} font-size="10">\n{body}\n</g>\n</svg>\n'
    )


def color_for(value: float, positive: str = "var(--good)", negative: str = "var(--crit)") -> str:
    return positive if value >= 0 else negative


def chart_bars(results: dict, top: int) -> tuple[str, str]:
    rows = results.get("results") or results.get("top") or []
    rows = [r for r in rows if "effect" in r][:top]
    if not rows:
        return "bars", svg_wrap('<text x="8" y="20" fill="var(--muted)">no results</text>', 40, "empty chart")
    label_of = lambda r: r.get("entity_id") or f"{r.get('a', '?')} × {r.get('b', '?')}"
    max_eff = max(abs(float(r["effect"])) for r in rows) or 1.0
    row_h, gap, x0, bar_max = 16, 10, 150, W - 160
    body = []
    for i, r in enumerate(rows):
        y = 8 + i * (row_h + gap)
        eff = float(r["effect"])
        w = max(abs(eff) / max_eff * bar_max, 1.5)
        q = r.get("q")
        col = "var(--accent)" if (q is not None and q <= 0.05) else "var(--faint)"
        name = label_of(r)
        name = name if len(name) <= 26 else name[:25] + "…"
        body.append(f'<text x="{x0 - 6}" y="{y + 11}" fill="var(--muted)" text-anchor="end" font-size="9">{esc(name)}</text>')
        body.append(f'<rect x="{x0}" y="{y}" width="{bar_max}" height="{row_h}" rx="3" fill="var(--line-soft)"/>')
        body.append(f'<rect x="{x0}" y="{y}" width="{w:.1f}" height="{row_h}" rx="3" fill="{col}"/>')
        val = f'{eff:.2f}' + (f' · q={q:.3f}' if q is not None else "")
        body.append(f'<text x="{x0 + bar_max}" y="{y + 11}" fill="var(--ink)" text-anchor="end" font-size="9">{esc(val)}</text>')
    height = 8 + len(rows) * (row_h + gap) + 8
    label = f"Ranked effect sizes for top {len(rows)} findings; amber bars pass the FDR threshold"
    return "bars", svg_wrap("\n".join(body), height, label)


def chart_leadlag(results: dict, top: int) -> tuple[str, str]:
    rows = [r for r in (results.get("results") or results.get("top") or [])
            if r.get("median_offset_s") is not None][:top]
    if not rows:
        return "leadlag", svg_wrap('<text x="8" y="20" fill="var(--muted)">no lead/lag data</text>', 40, "empty chart")
    max_off = max(abs(float(r["median_offset_s"])) for r in rows) or 1.0
    row_h, gap, mid, half = 16, 10, W // 2 + 40, (W // 2) - 60
    body = [
        f'<line x1="{mid}" y1="2" x2="{mid}" y2="{8 + len(rows) * (row_h + gap)}" stroke="var(--line)"/>',
        f'<text x="{mid - 6}" y="{8 + len(rows) * (row_h + gap) + 12}" fill="var(--faint)" text-anchor="end" font-size="9">leads (before anchor)</text>',
        f'<text x="{mid + 6}" y="{8 + len(rows) * (row_h + gap) + 12}" fill="var(--faint)" font-size="9">lags (after anchor)</text>',
    ]
    for i, r in enumerate(rows):
        y = 8 + i * (row_h + gap)
        off = float(r["median_offset_s"])
        w = abs(off) / max_off * half
        x = mid - w if off < 0 else mid
        col = "var(--cool)" if off < 0 else "var(--good)"
        name = r.get("entity_id", "?")
        name = name if len(name) <= 24 else name[:23] + "…"
        body.append(f'<text x="6" y="{y + 11}" fill="var(--muted)" font-size="9">{esc(name)}</text>')
        body.append(f'<rect x="{x:.1f}" y="{y}" width="{max(w, 1.5):.1f}" height="{row_h}" rx="3" fill="{col}"/>')
        mins = off / 60.0
        tx = mid - w - 4 if off < 0 else mid + w + 4
        anchor = "end" if off < 0 else "start"
        body.append(f'<text x="{tx:.1f}" y="{y + 11}" fill="var(--ink)" text-anchor="{anchor}" font-size="9">{mins:+.1f}m</text>')
    height = 8 + len(rows) * (row_h + gap) + 20
    label = "Signed median offsets: bars left of the axis precede the anchor (causality candidates), right follow it"
    return "leadlag", svg_wrap("\n".join(body), height, label)


def chart_hourly(ds, entity: str, max_carry) -> tuple[str, str]:
    kind = ds.entity(entity).get("kind")
    if kind == "binary":
        ev = transitions(binary_series(ds, entity), 1.0, parse_timedelta("5s"))
        counts = pd.Series([t.hour for t in ev]).value_counts().reindex(range(24), fill_value=0)
        vmax = max(int(counts.max()), 1)
        x0, base, hmax, bw = 30, 150, 120, 13
        body = [f'<line x1="{x0}" y1="{base}" x2="{W - 8}" y2="{base}" stroke="var(--line)"/>']
        for h in range(24):
            v = int(counts[h])
            bh = v / vmax * hmax
            body.append(f'<rect x="{x0 + h * 15}" y="{base - bh:.1f}" width="{bw}" height="{bh:.1f}" rx="1.5" fill="var(--good)"/>')
        body += [f'<text x="{x0}" y="{base + 14}" fill="var(--faint)" font-size="9">0h</text>',
                 f'<text x="{x0 + 23 * 15}" y="{base + 14}" fill="var(--faint)" font-size="9">23h</text>',
                 f'<text x="8" y="16" fill="var(--muted)" font-size="9">events/h · peak {vmax}</text>']
        return f"hourly_{entity}", svg_wrap("\n".join(body), 170, f"Events by hour of day for {entity}")
    gidx = grid_index(ds, default_grid(ds))
    aligned = to_grid(numeric_series(ds, entity), gidx, max_carry)
    prof = aligned.groupby(aligned.index.hour).mean().reindex(range(24))
    valid = prof.dropna()
    if valid.empty:
        return f"hourly_{entity}", svg_wrap('<text x="8" y="20" fill="var(--muted)">no data</text>', 40, "empty chart")
    vmin, vmax = float(valid.min()), float(valid.max())
    rng = (vmax - vmin) or 1.0
    x0, y0, y1 = 34, 24, 150
    pts = []
    for h in range(24):
        v = prof[h]
        if pd.isna(v):
            continue
        x = x0 + h * (W - x0 - 12) / 23
        y = y1 - (float(v) - vmin) / rng * (y1 - y0)
        pts.append(f"{x:.1f},{y:.1f}")
    body = [
        f'<line x1="{x0}" y1="{y1}" x2="{W - 8}" y2="{y1}" stroke="var(--line)"/>',
        f'<text x="{x0 - 4}" y="{y0 + 4}" fill="var(--faint)" text-anchor="end" font-size="8.5">{vmax:.1f}</text>',
        f'<text x="{x0 - 4}" y="{y1 + 3}" fill="var(--faint)" text-anchor="end" font-size="8.5">{vmin:.1f}</text>',
        f'<polyline fill="none" stroke="var(--good)" stroke-width="2.2" stroke-linejoin="round" points="{" ".join(pts)}"/>',
        f'<text x="{x0}" y="{y1 + 14}" fill="var(--faint)" font-size="9">0h</text>',
        f'<text x="{W - 12}" y="{y1 + 14}" fill="var(--faint)" text-anchor="end" font-size="9">23h</text>',
    ]
    return f"hourly_{entity}", svg_wrap("\n".join(body), 170, f"Mean by hour of day for {entity}")


def chart_scatter(ds, a: str, b: str, max_carry) -> tuple[str, str]:
    gidx = grid_index(ds, default_grid(ds))
    sa = to_grid(numeric_series(ds, a), gidx, max_carry)
    sb = to_grid(numeric_series(ds, b), gidx, max_carry)
    df = pd.concat([sa, sb], axis=1).dropna()
    name = f"scatter_{a}__{b}"
    if len(df) < 3:
        return name, svg_wrap('<text x="8" y="20" fill="var(--muted)">insufficient overlap</text>', 40, "empty chart")
    if len(df) > 400:
        df = df.iloc[np.linspace(0, len(df) - 1, 400).astype(int)]
    x, y = df.iloc[:, 0].astype(float), df.iloc[:, 1].astype(float)
    x0, y0, y1, x1 = 40, 16, 164, W - 12
    xr = (x.max() - x.min()) or 1.0
    yr = (y.max() - y.min()) or 1.0
    body = [
        f'<line x1="{x0}" y1="{y1}" x2="{x1}" y2="{y1}" stroke="var(--line)"/>',
        f'<line x1="{x0}" y1="{y0}" x2="{x0}" y2="{y1}" stroke="var(--line)"/>',
    ]
    for xv, yv in zip(x, y):
        px = x0 + (xv - x.min()) / xr * (x1 - x0)
        py = y1 - (yv - y.min()) / yr * (y1 - y0)
        body.append(f'<circle cx="{px:.1f}" cy="{py:.1f}" r="1.8" fill="var(--cool)" opacity="0.55"/>')
    body += [
        f'<text x="{(x0 + x1) / 2:.0f}" y="{y1 + 14}" fill="var(--faint)" text-anchor="middle" font-size="9">{esc(a)} →</text>',
        f'<text x="12" y="{(y0 + y1) / 2:.0f}" fill="var(--faint)" text-anchor="middle" font-size="9" transform="rotate(-90 12 {(y0 + y1) / 2:.0f})">{esc(b)} →</text>',
    ]
    return name, svg_wrap("\n".join(body), 184, f"Scatter of {a} vs {b} on the aligned grid ({len(df)} points)")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--chart", required=True, choices=["bars", "leadlag", "hourly", "scatter"])
    ap.add_argument("--results", default=None, help="results JSON (bars, leadlag)")
    ap.add_argument("--dataset", default=None, help="dataset dir (hourly, scatter)")
    ap.add_argument("--entity", default=None, help="entity for hourly")
    ap.add_argument("--pair", default=None, help="a:b for scatter")
    ap.add_argument("--top", type=int, default=10)
    ap.add_argument("--max-carry", default="2h")
    ap.add_argument("--out-dir", default=None)
    args = ap.parse_args()

    max_carry = parse_timedelta(args.max_carry)
    if args.chart in ("bars", "leadlag"):
        if not args.results:
            print(json.dumps({"error": "--results required"}))
            return 2
        results = json.loads(Path(args.results).read_text())
        name, svg = (chart_bars if args.chart == "bars" else chart_leadlag)(results, args.top)
        out_dir = Path(args.out_dir) if args.out_dir else Path(args.results).parent / "charts"
    else:
        if not args.dataset:
            print(json.dumps({"error": "--dataset required"}))
            return 2
        ds = load_dataset(args.dataset)
        if args.chart == "hourly":
            if not args.entity:
                print(json.dumps({"error": "--entity required"}))
                return 2
            name, svg = chart_hourly(ds, args.entity, max_carry)
        else:
            if not args.pair or ":" not in args.pair:
                print(json.dumps({"error": "--pair a:b required"}))
                return 2
            a, _, b = args.pair.partition(":")
            name, svg = chart_scatter(ds, a.strip(), b.strip(), max_carry)
        out_dir = Path(args.out_dir) if args.out_dir else (
            ds.path.parent.parent / "reports" / ds.manifest["dataset_id"] / "charts"
        )

    out_dir.mkdir(parents=True, exist_ok=True)
    out_file = out_dir / f"{name}.svg"
    out_file.write_text(svg)
    print(json.dumps({name: str(out_file)}))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
