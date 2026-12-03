#!/usr/bin/env python3
from __future__ import annotations

import argparse
import base64
import csv
import json
import math
import re
import shutil
import subprocess
import tempfile
from dataclasses import dataclass
from datetime import datetime, timezone
from html import escape
from io import BytesIO
from pathlib import Path
from typing import Any


BLACK = "#000000"
GRAY_900 = "#1A1A1A"
GRAY_700 = "#454545"
GRAY_500 = "#777777"
GRID = "#D8D8D8"
BLUE = "#5477c4"
LIGHT_BLUE = "#cedffe"
ORANGE = "#cc6f47"
PEACH = "#ffbda1"
GREEN = "#71b436"
RED = "#b84d45"
BACKGROUND = "#FFFFFF"

FONT = 'Inter, "OpenAI Sans", "SF Pro Display", "SF Pro Text", "Helvetica Neue", Arial, sans-serif'
MONO = '"JetBrains Mono", Menlo, "SF Mono", Consolas, monospace'
CORNER_MARK_PATH = "M59.7325 56.1915V41.6219C59.7325 40.3948 60.1929 39.4741 61.266 38.8613L90.5592 21.9915C94.5469 19.6912 99.3013 18.6181 104.208 18.6181C122.612 18.6181 134.268 32.8813 134.268 48.0637C134.268 49.1369 134.268 50.364 134.114 51.5911L103.748 33.8005C101.908 32.7274 100.067 32.7274 98.2267 33.8005L59.7325 56.1915ZM128.133 112.937V78.1222C128.133 75.9745 127.212 74.441 125.372 73.3678L86.878 50.9768L99.4538 43.7682C100.527 43.1554 101.448 43.1554 102.521 43.7682L131.814 60.6381C140.25 65.5464 145.923 75.9745 145.923 86.0961C145.923 97.7512 139.023 108.487 128.133 112.935V112.937ZM50.6841 82.2638L38.1083 74.9028C37.0351 74.29 36.5748 73.3693 36.5748 72.1422V38.4025C36.5748 21.9929 49.1506 9.5696 66.1744 9.5696C72.6162 9.5696 78.5962 11.7174 83.6585 15.5511L53.4461 33.0352C51.6062 34.1084 50.6855 35.6419 50.6855 37.7897V82.2653L50.6841 82.2638ZM77.7533 97.9066L59.7325 87.785V66.3146L77.7533 56.193L95.7725 66.3146V87.785L77.7533 97.9066ZM89.3321 144.53C82.8903 144.53 76.9103 142.382 71.848 138.549L102.06 121.064C103.9 119.991 104.821 118.458 104.821 116.31V71.8343L117.551 79.1954C118.624 79.8082 119.084 80.7289 119.084 81.956V115.696C119.084 132.105 106.354 144.529 89.3321 144.529V144.53ZM52.9843 110.33L23.6911 93.4601C15.2554 88.5517 9.58181 78.1237 9.58181 68.0021C9.58181 56.193 16.6365 45.611 27.5248 41.163V76.1299C27.5248 78.2776 28.4455 79.8111 30.2854 80.8843L68.6271 103.121L56.0513 110.33C54.9781 110.943 54.0574 110.943 52.9843 110.33ZM51.2983 135.482C33.9681 135.482 21.2384 122.445 21.2384 106.342C21.2384 105.115 21.3923 103.888 21.5448 102.661L51.7572 120.145C53.5971 121.218 55.4385 121.218 57.2784 120.145L95.7725 97.9081V112.478C95.7725 113.705 95.3122 114.625 94.239 115.238L64.9458 132.108C60.9582 134.408 56.2037 135.482 51.2969 135.482H51.2983ZM89.3321 153.731C107.889 153.731 123.378 140.542 126.907 123.058C144.083 118.61 155.126 102.507 155.126 86.0976C155.126 75.3617 150.525 64.9336 142.243 57.4186C143.01 54.1977 143.471 50.9768 143.471 47.7573C143.471 25.8267 125.68 9.41567 105.129 9.41567C100.989 9.41567 97.0011 10.0285 93.0134 11.4095C86.1112 4.66126 76.6024 0.367188 66.1744 0.367188C47.6171 0.367188 32.1282 13.5558 28.5994 31.0399C11.4232 35.4879 0.380859 51.5911 0.380859 68.0006C0.380859 78.7365 4.98133 89.1645 13.2631 96.6795C12.4963 99.9004 12.036 103.121 12.036 106.341C12.036 128.271 29.8265 144.682 50.3777 144.682C54.5178 144.682 58.5055 144.07 62.4931 142.689C69.3938 149.437 78.9026 153.731 89.3321 153.731Z"

OPERATION_LABELS = {
    "open_writer_configure_quick_check_first_page": "Writer startup",
    "open_readonly_configure_first_page": "Readonly startup",
    "first_page_recent_history": "First page",
    "next_page_keyset": "Keyset page",
    "tail_page_oldest_history": "Tail page",
    "image_type_filtered_page": "Image filter",
    "single_full_image_row_fetch": "Image row fetch",
    "fts_keyword_benchmark": "FTS keyword",
    "fts_cjk_trigram": "CJK trigram",
    "short_cjk_like_fallback": "Short CJK LIKE",
    "fts_type_filter_code": "Type filter",
    "fts_app_filter_xcode": "App filter",
    "fts_date_filter_recent": "Date filter",
    "fts_multi_condition_combo": "Multi-condition",
    "regex_code_search": "Regex code",
    "semantic_embedding_cache_join": "Semantic cache",
    "fuzzy_fallback_scan": "Fuzzy fallback",
    "single_mixed_upsert": "Single upsert",
    "batch_mixed_upsert_transaction": "Batch upsert",
    "duplicate_unique_id_upsert": "Duplicate upsert",
    "external_blob_file_plus_sql": "Blob + SQL",
    "batch_delete_temporary_rows": "Delete temp rows",
    "wal_checkpoint_truncate_after_writes": "WAL checkpoint",
    "vacuum_after_delete": "VACUUM",
    "pragma_optimize": "PRAGMA optimize",
    "quick_check_full": "Quick check",
    "external_blob_reference_scan": "Blob reference scan",
}

SCENARIO_COLORS = {
    "startup": GRAY_900,
    "panel": BLUE,
    "search": ORANGE,
    "write": GREEN,
    "maintenance": "#8A6FDF",
}


@dataclass(frozen=True)
class Operation:
    run_id: str
    app_version: str
    scale: str
    database_rows: int | None
    scenario: str
    name: str
    operation_type: str
    sample_count: int
    mean_ms: float
    p50_ms: float | None
    p95_ms: float | None
    p99_ms: float | None
    timeout_count: int
    error_count: int
    uses_index: bool | None
    full_scan: bool | None
    uses_temp_btree: bool | None


@dataclass(frozen=True)
class BenchmarkResult:
    path: Path
    run_id: str
    started_at: str
    app_version: str
    scale: str
    database_rows: int | None
    duration_ms: float | None
    operations: list[Operation]


class SVG:
    def __init__(self, width: int, height: int) -> None:
        self.width = width
        self.height = height
        self.parts: list[str] = [
            f'<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="{width}" height="{height}" viewBox="0 0 {width} {height}" role="img">',
            f'<rect width="{width}" height="{height}" fill="{BACKGROUND}"/>',
        ]

    def line(self, x1: float, y1: float, x2: float, y2: float, color: str = BLACK, width: float = 1, dash: str | None = None, opacity: float = 1) -> None:
        attrs = f'x1="{x1:.2f}" y1="{y1:.2f}" x2="{x2:.2f}" y2="{y2:.2f}" stroke="{color}" stroke-width="{width}" opacity="{opacity}"'
        if dash:
            attrs += f' stroke-dasharray="{dash}"'
        self.parts.append(f"<line {attrs}/>")

    def rect(self, x: float, y: float, w: float, h: float, fill: str = "none", stroke: str | None = None, width: float = 1, rx: float = 0, opacity: float = 1) -> None:
        attrs = f'x="{x:.2f}" y="{y:.2f}" width="{max(0, w):.2f}" height="{max(0, h):.2f}" fill="{fill}" opacity="{opacity}"'
        if stroke:
            attrs += f' stroke="{stroke}" stroke-width="{width}"'
        if rx:
            attrs += f' rx="{rx:.2f}"'
        self.parts.append(f"<rect {attrs}/>")

    def circle(self, x: float, y: float, r: float, fill: str, stroke: str | None = None, width: float = 1, opacity: float = 1) -> None:
        attrs = f'cx="{x:.2f}" cy="{y:.2f}" r="{r:.2f}" fill="{fill}" opacity="{opacity}"'
        if stroke:
            attrs += f' stroke="{stroke}" stroke-width="{width}"'
        self.parts.append(f"<circle {attrs}/>")

    def polyline(self, points: list[tuple[float, float]], color: str, width: float = 3, opacity: float = 1) -> None:
        if len(points) < 2:
            return
        data = " ".join(f"{x:.2f},{y:.2f}" for x, y in points)
        self.parts.append(f'<polyline points="{data}" fill="none" stroke="{color}" stroke-width="{width}" stroke-linecap="round" stroke-linejoin="round" opacity="{opacity}"/>')

    def path(self, d: str, fill: str = "none", stroke: str = BLACK, width: float = 1, opacity: float = 1, transform: str | None = None) -> None:
        transform_attr = f' transform="{escape(transform, quote=True)}"' if transform else ""
        self.parts.append(f'<path d="{d}" fill="{fill}" stroke="{stroke}" stroke-width="{width}" stroke-linecap="round" stroke-linejoin="round" opacity="{opacity}"{transform_attr}/>')

    def image(self, x: float, y: float, w: float, h: float, href: str, opacity: float = 1) -> None:
        href = escape(href, quote=True)
        self.parts.append(f'<image x="{x:.2f}" y="{y:.2f}" width="{w:.2f}" height="{h:.2f}" href="{href}" xlink:href="{href}" opacity="{opacity}"/>')

    def text(
        self,
        x: float,
        y: float,
        value: str,
        size: float = 16,
        color: str = BLACK,
        weight: int | str = 400,
        anchor: str = "start",
        family: str = FONT,
        rotate: float | None = None,
        opacity: float = 1,
        letter_spacing: float | None = None,
    ) -> None:
        transform = f' transform="rotate({rotate:.2f} {x:.2f} {y:.2f})"' if rotate is not None else ""
        spacing = f' letter-spacing="{letter_spacing}"' if letter_spacing is not None else ""
        font_family = escape(family, quote=True)
        self.parts.append(
            f'<text x="{x:.2f}" y="{y:.2f}" fill="{color}" font-family="{font_family}" font-size="{size}" '
            f'font-weight="{weight}" text-anchor="{anchor}" opacity="{opacity}"{spacing}{transform}>{escape(value)}</text>'
        )

    def finish(self) -> str:
        self.parts.append("</svg>")
        return "\n".join(self.parts) + "\n"


def to_float(value: Any) -> float | None:
    if value is None or value == "":
        return None
    try:
        v = float(value)
    except (TypeError, ValueError):
        return None
    if math.isnan(v) or math.isinf(v):
        return None
    return v


def to_int(value: Any) -> int:
    v = to_float(value)
    return int(v) if v is not None else 0


def to_bool(value: Any) -> bool | None:
    if value is None or value == "":
        return None
    if isinstance(value, bool):
        return value
    text = str(value).strip().lower()
    if text in {"1", "true", "yes", "y"}:
        return True
    if text in {"0", "false", "no", "n"}:
        return False
    return None


def metric_value(metric: Any, key: str) -> float | None:
    if isinstance(metric, dict):
        return to_float(metric.get(key))
    return None


def clean_label(name: str) -> str:
    return OPERATION_LABELS.get(name, re.sub(r"[_-]+", " ", name).strip().title())


def scenario_label(scenario: str) -> str:
    normalized = scenario.strip().lower()
    if not normalized or normalized == "all":
        return "All Operations"
    return normalized.replace("_", " ").title()


def short_run_label(result: BenchmarkResult, fallback: str) -> str:
    if result.app_version:
        return f"{fallback} · v{result.app_version}"
    if result.run_id:
        return f"{fallback} · {result.run_id[-6:]}"
    return fallback


def load_result(path: Path) -> BenchmarkResult:
    suffix = path.suffix.lower()
    if suffix == ".json":
        return load_json_result(path)
    if suffix == ".csv":
        return load_csv_result(path)
    raise ValueError(f"Unsupported result file type: {path}")


def load_json_result(path: Path) -> BenchmarkResult:
    data = json.loads(path.read_text(encoding="utf-8"))
    env = data.get("environment") or {}
    app = env.get("app") or {}
    config = data.get("config") or {}
    datasets = data.get("datasets") or []
    first_dataset = datasets[0] if datasets else {}
    run_id = str(data.get("run_id") or path.stem)
    app_version = str(app.get("version") or "")
    scale = ""
    rows: int | None = None
    scales = config.get("scales") or []
    if scales:
        scale = str(scales[0].get("name") or "")
        rows = to_int(scales[0].get("rows"))
    if not scale:
        scale = str(first_dataset.get("scale") or "")
    if rows is None and first_dataset:
        rows = to_int(first_dataset.get("rows"))
    operations: list[Operation] = []
    for raw in data.get("operations") or []:
        duration = raw.get("duration_ms") or {}
        mean = metric_value(duration, "mean")
        if mean is None:
            continue
        plan = raw.get("query_plan") if isinstance(raw.get("query_plan"), dict) else {}
        operations.append(
            Operation(
                run_id=run_id,
                app_version=app_version,
                scale=str(raw.get("scale") or scale),
                database_rows=to_int(raw.get("database_rows")) or rows,
                scenario=str(raw.get("scenario") or ""),
                name=str(raw.get("name") or ""),
                operation_type=str(raw.get("operation_type") or ""),
                sample_count=to_int(duration.get("sample_count") or raw.get("iterations")),
                mean_ms=mean,
                p50_ms=metric_value(duration, "p50"),
                p95_ms=metric_value(duration, "p95"),
                p99_ms=metric_value(duration, "p99"),
                timeout_count=to_int(raw.get("timeout_count")),
                error_count=len(raw.get("errors") or []),
                uses_index=to_bool(plan.get("uses_index")),
                full_scan=to_bool(plan.get("full_scan")),
                uses_temp_btree=to_bool(plan.get("uses_temp_btree")),
            )
        )
    return BenchmarkResult(
        path=path,
        run_id=run_id,
        started_at=str(data.get("started_at") or ""),
        app_version=app_version,
        scale=scale,
        database_rows=rows,
        duration_ms=to_float(data.get("duration_ms")),
        operations=operations,
    )


def load_csv_result(path: Path) -> BenchmarkResult:
    rows = list(csv.DictReader(path.open(newline="", encoding="utf-8")))
    operations: list[Operation] = []
    run_id = path.stem
    app_version = ""
    scale = ""
    database_rows: int | None = None
    for raw in rows:
        run_id = raw.get("run_id") or run_id
        app_version = raw.get("app_version") or app_version
        scale = raw.get("scale") or scale
        database_rows = to_int(raw.get("database_rows")) or database_rows
        mean = to_float(raw.get("mean_ms"))
        if mean is None:
            continue
        operations.append(
            Operation(
                run_id=run_id,
                app_version=app_version,
                scale=raw.get("scale") or "",
                database_rows=to_int(raw.get("database_rows")) or database_rows,
                scenario=raw.get("scenario") or "",
                name=raw.get("name") or "",
                operation_type=raw.get("operation_type") or "",
                sample_count=to_int(raw.get("sample_count")),
                mean_ms=mean,
                p50_ms=to_float(raw.get("p50_ms")),
                p95_ms=to_float(raw.get("p95_ms")),
                p99_ms=to_float(raw.get("p99_ms")),
                timeout_count=to_int(raw.get("timeout_count")),
                error_count=to_int(raw.get("error_count")),
                uses_index=to_bool(raw.get("uses_index")),
                full_scan=to_bool(raw.get("full_scan")),
                uses_temp_btree=to_bool(raw.get("uses_temp_btree")),
            )
        )
    return BenchmarkResult(
        path=path,
        run_id=run_id,
        started_at="",
        app_version=app_version,
        scale=scale,
        database_rows=database_rows,
        duration_ms=None,
        operations=operations,
    )


def filter_operations(result: BenchmarkResult, scenario: str | None) -> list[Operation]:
    ops = result.operations
    if scenario and scenario != "all":
        ops = [op for op in ops if op.scenario == scenario]
    return ops


def operation_map(result: BenchmarkResult, scenario: str | None) -> dict[str, Operation]:
    return {op.name: op for op in filter_operations(result, scenario)}


def ms_label(value: float | None) -> str:
    if value is None:
        return "—"
    if value >= 1000:
        return f"{value / 1000:.1f}s"
    if value >= 100:
        return f"{value:.0f}ms"
    if value >= 10:
        return f"{value:.1f}ms"
    return f"{value:.2f}ms"


def number_label(value: float) -> str:
    if abs(value) >= 1000:
        return f"{value:,.0f}"
    if abs(value) >= 100:
        return f"{value:.0f}"
    if abs(value) >= 10:
        return f"{value:.1f}"
    return f"{value:.2f}".rstrip("0").rstrip(".")


def speedup_label(value: float) -> str:
    if value >= 100:
        return f"{value:.0f}×"
    if value >= 10:
        return f"{value:.1f}×"
    return f"{value:.2f}×"


def wrap_text(text: str, limit: int) -> list[str]:
    pieces = text.split()
    lines: list[str] = []
    current = ""
    for piece in pieces:
        candidate = piece if not current else f"{current} {piece}"
        if len(candidate) <= limit:
            current = candidate
        else:
            if current:
                lines.append(current)
            current = piece
    if current:
        lines.append(current)
    return lines


def add_header(svg: SVG, title: str, icon_path: Path | None = None, subtitle: str = "", kicker: str | None = None) -> None:
    svg.text(32, 41, title, 16, BLACK, 500)
    add_deck_icon(svg, icon_path)


def add_deck_icon(svg: SVG, icon_path: Path | None) -> None:
    if icon_path and icon_path.exists():
        svg.image(svg.width - 58, 20, 28, 28, image_data_uri(icon_path))
    else:
        scale = 0.1282051282051282
        x = svg.width - 52
        svg.path(CORNER_MARK_PATH, fill=BLACK, stroke="none", width=0, transform=f"translate({x}, 24) scale({scale})")


def image_data_uri(path: Path) -> str:
    try:
        from PIL import Image

        with Image.open(path) as image:
            image.thumbnail((128, 128))
            buffer = BytesIO()
            image.save(buffer, format="PNG", optimize=True)
            raw = buffer.getvalue()
    except Exception:
        raw = path.read_bytes()
    encoded = base64.b64encode(raw).decode("ascii")
    return f"data:image/png;base64,{encoded}"


def add_legend(svg: SVG, items: list[tuple[str, str]], x: float, y: float) -> None:
    cx = x
    for label, color in items:
        svg.circle(cx, y - 5, 6.5, color)
        svg.text(cx + 13, y, label, 13, BLACK, 400)
        cx += 18 + max(58, len(label) * 7.5)


def nice_linear_ticks(max_value: float, count: int = 5) -> list[float]:
    if max_value <= 0:
        return [0, 1]
    raw = max_value / max(1, count - 1)
    exponent = math.floor(math.log10(raw))
    base = raw / (10**exponent)
    if base <= 1:
        step = 1
    elif base <= 2:
        step = 2
    elif base <= 5:
        step = 5
    else:
        step = 10
    step *= 10**exponent
    top = math.ceil(max_value / step) * step
    ticks = []
    value = 0.0
    while value <= top + step * 0.1:
        ticks.append(value)
        value += step
    return ticks


def log_ticks(min_value: float, max_value: float) -> list[float]:
    seeds = [0.01, 0.03, 0.1, 0.3, 1, 3, 10, 30, 100, 300, 1_000, 3_000, 10_000, 30_000, 100_000]
    return [v for v in seeds if min_value <= v <= max_value]


def write_svg(path: Path, svg: SVG) -> None:
    path.write_text(svg.finish(), encoding="utf-8")


def comparison_rows(baseline: BenchmarkResult, candidate: BenchmarkResult, scenario: str, max_items: int) -> list[dict[str, Any]]:
    old_map = operation_map(baseline, scenario)
    new_map = operation_map(candidate, scenario)
    rows: list[dict[str, Any]] = []
    for name in old_map.keys() & new_map.keys():
        old = old_map[name]
        new = new_map[name]
        if old.mean_ms <= 0 or new.mean_ms <= 0:
            continue
        rows.append(
            {
                "name": name,
                "label": clean_label(name),
                "baseline_ms": old.mean_ms,
                "candidate_ms": new.mean_ms,
                "speedup": old.mean_ms / new.mean_ms,
                "baseline_timeout_count": old.timeout_count,
                "candidate_timeout_count": new.timeout_count,
                "baseline_uses_temp_btree": old.uses_temp_btree,
                "candidate_uses_temp_btree": new.uses_temp_btree,
            }
        )
    rows.sort(key=lambda row: row["baseline_ms"], reverse=True)
    return rows[:max_items]


def render_latency_comparison(path: Path, baseline: BenchmarkResult, candidate: BenchmarkResult, rows: list[dict[str, Any]], title_prefix: str, scenario: str, icon_path: Path | None) -> None:
    width, height = 980, 620
    svg = SVG(width, height)
    title = f"{title_prefix} {scenario_label(scenario)} Latency"
    add_header(svg, title, icon_path)
    add_legend(svg, [("After", BLUE), ("Before", LIGHT_BLUE)], 128, 86)

    left, right, top, bottom = 128, 52, 126, 86
    plot_w = width - left - right
    plot_h = height - top - bottom
    values = [row["baseline_ms"] for row in rows] + [row["candidate_ms"] for row in rows]
    min_v = max(0.1, 10 ** math.floor(math.log10(max(0.1, min(values) * 0.85))))
    max_v = 10 ** math.ceil(math.log10(max(values) * 1.12))
    min_log = math.log10(min_v)
    max_log = math.log10(max_v)

    def y_scale(value: float) -> float:
        return top + (max_log - math.log10(max(value, 0.01))) / (max_log - min_log) * plot_h

    n = len(rows)
    x_positions = [left + (plot_w * i / max(1, n - 1)) for i in range(n)]
    ticks = log_ticks(min_v, max_v)
    for tick in ticks:
        y = y_scale(tick)
        svg.line(left - 5, y, left, y, BLACK, 1)
        svg.text(left - 14, y + 4, ms_label(tick), 12, BLACK, 400, anchor="end", family=MONO)
    svg.line(left, top, left, top + plot_h, BLACK, 1)
    svg.line(left, top + plot_h, width - right, top + plot_h, BLACK, 1)
    for index, x in enumerate(x_positions, start=1):
        svg.line(x, top + plot_h, x, top + plot_h + 5, BLACK, 1)
        svg.text(x, top + plot_h + 24, str(index), 12, BLACK, 400, anchor="middle", family=MONO)
    svg.text(38, top + plot_h / 2, "Mean latency (ms, log scale)", 14, BLACK, 400, anchor="middle", rotate=-90)
    svg.text(left + plot_w / 2, height - 28, "Operation rank (by baseline latency)", 14, BLACK, 400, anchor="middle")

    baseline_points: list[tuple[float, float]] = []
    candidate_points: list[tuple[float, float]] = []
    for x, row in zip(x_positions, rows):
        baseline_points.append((x, y_scale(row["baseline_ms"])))
        candidate_points.append((x, y_scale(row["candidate_ms"])))
    svg.polyline(baseline_points, LIGHT_BLUE, 2)
    svg.polyline(candidate_points, BLUE, 2)

    for x, row, (bx, by), (cx, cy) in zip(x_positions, rows, baseline_points, candidate_points):
        svg.circle(bx, by, 4.7, LIGHT_BLUE)
        svg.circle(cx, cy, 4.7, BLUE)

    if rows:
        first = rows[0]
        svg.text(width - right, top - 16, f"1 = {clean_label(first['name'])}", 11, GRAY_500, 400, anchor="end")

    write_svg(path, svg)


def render_speedup_bars(path: Path, rows: list[dict[str, Any]], title_prefix: str, scenario: str, icon_path: Path | None) -> None:
    row_count = max(1, len(rows))
    slot_min = 76 if row_count > 18 else 48
    width, height = max(980, 184 + row_count * slot_min), 620
    svg = SVG(width, height)
    title = f"{title_prefix} {scenario_label(scenario)} Speedup"
    add_header(svg, title, icon_path)
    add_legend(svg, [("Faster", BLUE), ("Slower", ORANGE)], 128, 86)
    left, right, top, bottom = 128, 56, 142, 170 if row_count > 18 else 130
    plot_w = width - left - right
    plot_h = height - top - bottom
    sorted_rows = sorted(rows, key=lambda row: row["speedup"], reverse=True)
    max_speedup = max([row["speedup"] for row in rows] + [1.0])
    min_speedup = min([row["speedup"] for row in rows] + [1.0])
    y_min = min(0.1, max(0.03, min_speedup * 0.85))
    y_max = max(3.0, max_speedup * 1.18)
    min_log = math.log10(y_min)
    max_log = math.log10(y_max)

    def y_scale(value: float) -> float:
        return top + (max_log - math.log10(max(value, 0.01))) / (max_log - min_log) * plot_h

    ticks = [0.1, 0.3, 1, 3, 10, 30, 100, 300]
    for tick in ticks:
        if tick < y_min or tick > y_max:
            continue
        y = y_scale(tick)
        svg.line(left - 5, y, left, y, BLACK, 1)
        svg.text(left - 18, y + 4, f"{number_label(tick)}×", 12, BLACK, 400, anchor="end", family=MONO)
    y_base = y_scale(1)
    svg.line(left, top, left, top + plot_h, BLACK, 1)
    svg.line(left, top + plot_h, width - right, top + plot_h, BLACK, 1)
    svg.line(left, y_base, width - right, y_base, BLACK, 1, dash="4 5")
    svg.text(42, top + plot_h / 2, "Speedup vs baseline (log scale)", 14, BLACK, 400, anchor="middle", rotate=-90)
    slot_w = plot_w / max(1, len(sorted_rows))
    bar_w = min(42, slot_w * 0.55)
    for index, row in enumerate(sorted_rows):
        x = left + slot_w * index + slot_w / 2
        y_value = y_scale(row["speedup"])
        bar_y = min(y_value, y_base)
        bar_h = max(2, abs(y_value - y_base))
        color = BLUE if row["speedup"] >= 1 else RED
        svg.rect(x - bar_w / 2, bar_y, bar_w, bar_h, color, stroke=BLUE if row["speedup"] >= 1 else ORANGE, width=1, rx=2)
        label_y = bar_y - 8 if row["speedup"] >= 1 else bar_y + bar_h + 16
        value_size = 10.5 if row_count > 18 else 11.5
        label_size = 9.5 if row_count > 18 else 11
        label_angle = -55 if row_count > 18 else -45
        svg.text(x, label_y, speedup_label(row["speedup"]), value_size, BLACK, 400, anchor="middle", family=MONO)
        label = row["label"]
        svg.text(x, top + plot_h + 42, label, label_size, BLACK, 400, anchor="end", rotate=label_angle)
        if row["baseline_timeout_count"] or row["candidate_timeout_count"]:
            svg.text(x, label_y - 14, f"{row['baseline_timeout_count']}→{row['candidate_timeout_count']} TO", 9, GRAY_500, 400, anchor="middle", family=MONO)

    write_svg(path, svg)


def render_run_profile(path: Path, candidate: BenchmarkResult, title_prefix: str, max_items: int, icon_path: Path | None) -> list[dict[str, Any]]:
    ops = sorted(candidate.operations, key=lambda op: op.mean_ms, reverse=True)[:max_items]
    rows = [
        {
            "name": op.name,
            "label": clean_label(op.name),
            "scenario": op.scenario,
            "mean_ms": op.mean_ms,
            "p95_ms": op.p95_ms,
            "timeout_count": op.timeout_count,
            "uses_temp_btree": op.uses_temp_btree,
        }
        for op in ops
    ]
    width = 920 if len(rows) > 18 else 860
    left, right, top, bottom = 240, 46, 112, 76
    default_plot_h = 560 - top - bottom
    row_h = min(56, max(24, default_plot_h / max(1, len(rows))))
    height = max(560, int(top + bottom + row_h * max(1, len(rows))))
    svg = SVG(width, height)
    title = f"{title_prefix} Run Profile"
    add_header(svg, title, icon_path)
    plot_w = width - left - right
    max_ms = max([row["mean_ms"] for row in rows] + [1])
    ticks = nice_linear_ticks(max_ms, 6)
    top_tick = max(ticks)

    def x_scale(value: float) -> float:
        return left + value / top_tick * plot_w

    for tick in ticks:
        x = x_scale(tick)
        svg.line(x, top + row_h * len(rows), x, top + row_h * len(rows) + 5, BLACK, 1)
        svg.text(x, top + row_h * len(rows) + 23, ms_label(tick), 11, BLACK, 400, anchor="middle", family=MONO)
    svg.line(left, top, left, top + row_h * len(rows), BLACK, 1)
    svg.line(left, top + row_h * len(rows), width - right, top + row_h * len(rows), BLACK, 1)
    svg.text(left + plot_w / 2, height - 26, "Mean latency", 14, BLACK, 400, anchor="middle")

    legend_items = [(name, color) for name, color in SCENARIO_COLORS.items() if any(row["scenario"] == name for row in rows)]
    add_legend(svg, legend_items, left, 86)
    for index, row in enumerate(rows):
        y = top + index * row_h
        center_y = y + row_h * 0.46
        color = SCENARIO_COLORS.get(row["scenario"], GRAY_700)
        label = row["label"]
        svg.text(left - 12, center_y + 4, label, 11.5, BLACK, 500, anchor="end")
        bar_h = min(18, max(10, row_h * 0.62))
        svg.rect(left, center_y - bar_h / 2, max(2, x_scale(row["mean_ms"]) - left), bar_h, color, rx=2, opacity=0.95)
        suffix = ""
        if row["timeout_count"]:
            suffix += f" · timeout {row['timeout_count']}"
        if row["uses_temp_btree"]:
            suffix += " · temp sort"
        svg.text(x_scale(row["mean_ms"]) + 6, center_y + 4, f"{ms_label(row['mean_ms'])}{suffix}", 10.5, BLACK, 400, family=MONO)

    write_svg(path, svg)
    return rows


def render_query_health(path: Path, rows: list[dict[str, Any]], title_prefix: str, scenario: str, icon_path: Path | None) -> None:
    width, height = 980, 620
    svg = SVG(width, height)
    title = f"{title_prefix} Query Plan"
    add_header(svg, title, icon_path)
    left, top = 64, 106
    col_w = [300, 138, 138, 138, 138]
    headers = ["Operation", "Before TO", "After TO", "Before sort", "After sort"]
    x = left
    for i, header in enumerate(headers):
        svg.text(x, top, header, 12, BLACK, 800)
        x += col_w[i]
    svg.line(left, top + 18, width - 54, top + 18, BLACK, 1)
    y = top + 49
    for row in rows[:9]:
        x = left
        label = row["label"]
        svg.text(x, y, label, 12, BLACK, 600)
        x += col_w[0]
        cells = [
            row["baseline_timeout_count"],
            row["candidate_timeout_count"],
            row["baseline_uses_temp_btree"],
            row["candidate_uses_temp_btree"],
        ]
        for index, cell in enumerate(cells):
            if isinstance(cell, bool):
                text = "yes" if cell else "no"
                color = ORANGE if cell else GRAY_500
            else:
                text = str(cell)
                color = ORANGE if cell else GRAY_500
            fill = LIGHT_BLUE if index in {0, 2} else BLUE
            if (isinstance(cell, bool) and cell) or (isinstance(cell, int) and cell > 0):
                svg.circle(x + 10, y - 4, 5, fill)
            svg.text(x + 22, y, text, 11.5, color, 400, family=MONO)
            x += col_w[index + 1]
        y += 38
    write_svg(path, svg)


def write_data_files(out_dir: Path, baseline: BenchmarkResult | None, candidate: BenchmarkResult, comparison: list[dict[str, Any]], profile: list[dict[str, Any]]) -> None:
    data = {
        "schema": "deck-benchmark-chart-data/v1",
        "generated_at": datetime.now(timezone.utc).isoformat(),
        "baseline": result_summary(baseline) if baseline else None,
        "candidate": result_summary(candidate),
        "comparison": comparison,
        "profile": profile,
    }
    (out_dir / "chart-data.json").write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
    if comparison:
        with (out_dir / "search-comparison.csv").open("w", newline="", encoding="utf-8") as f:
            fieldnames = list(comparison[0].keys())
            writer = csv.DictWriter(f, fieldnames=fieldnames)
            writer.writeheader()
            writer.writerows(comparison)


def result_summary(result: BenchmarkResult | None) -> dict[str, Any] | None:
    if result is None:
        return None
    return {
        "path": display_path(result.path),
        "run_id": result.run_id,
        "started_at": result.started_at,
        "app_version": result.app_version,
        "scale": result.scale,
        "database_rows": result.database_rows,
        "duration_ms": result.duration_ms,
        "operation_count": len(result.operations),
    }


def display_path(path: Path) -> str:
    root = Path(__file__).resolve().parents[2]
    try:
        return str(path.resolve().relative_to(root))
    except ValueError:
        return str(path)


def resolve_icon_path(icon: str | None) -> Path | None:
    if icon:
        path = Path(icon).expanduser()
        return path if path.exists() else None
    here = Path(__file__).resolve()
    candidates = [
        here.parents[3] / "photos" / "deck-macOS-Default-1024x1024@1x.png",
        here.parents[2] / "photos" / "deck-macOS-Default-1024x1024@1x.png",
    ]
    return next((path for path in candidates if path.exists()), None)


def export_png(svg_paths: list[Path], png_size: int) -> list[Path]:
    png_paths = [path.with_suffix(".png") for path in svg_paths]
    if shutil.which("rsvg-convert"):
        for svg_path, png_path in zip(svg_paths, png_paths):
            subprocess.run(["rsvg-convert", "-f", "png", "-w", str(png_size), "-o", str(png_path), str(svg_path)], check=True)
        return png_paths
    try:
        import cairosvg  # type: ignore[import-not-found]

        for svg_path, png_path in zip(svg_paths, png_paths):
            cairosvg.svg2png(url=str(svg_path), write_to=str(png_path), output_width=png_size)
        return png_paths
    except Exception:
        pass
    if shutil.which("uv"):
        script = (
            "from pathlib import Path\n"
            "import sys\n"
            "import cairosvg\n"
            "width=int(sys.argv[1])\n"
            "for src in sys.argv[2:]:\n"
            "    p=Path(src)\n"
            "    cairosvg.svg2png(url=str(p), write_to=str(p.with_suffix('.png')), output_width=width)\n"
        )
        try:
            subprocess.run(["uv", "run", "--with", "cairosvg", "python", "-c", script, str(png_size), *[str(path) for path in svg_paths]], check=True)
            return png_paths
        except subprocess.CalledProcessError:
            pass
    if not shutil.which("qlmanage"):
        print("Skip PNG export: install cairosvg or uv for high-resolution PNG export.")
        return []
    print("Warning: falling back to Quick Look thumbnail export; install cairosvg or uv for sharper PNGs.")
    with tempfile.TemporaryDirectory(prefix="deck-chart-png-") as tmp:
        tmp_dir = Path(tmp)
        for svg_path in svg_paths:
            subprocess.run(["qlmanage", "-t", "-s", str(png_size), "-o", str(tmp_dir), str(svg_path)], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            generated = tmp_dir / f"{svg_path.name}.png"
            if generated.exists():
                shutil.copyfile(generated, svg_path.with_suffix(".png"))
    return png_paths


def resolve_inputs(args: argparse.Namespace) -> tuple[Path | None, Path]:
    baseline = Path(args.baseline).expanduser() if args.baseline else None
    candidate = Path(args.candidate).expanduser() if args.candidate else None
    positional = [Path(item).expanduser() for item in args.results]
    if candidate is None:
        if len(positional) == 1:
            candidate = positional[0]
        elif len(positional) >= 2:
            baseline = baseline or positional[0]
            candidate = positional[1]
    if candidate is None:
        raise SystemExit("Provide a candidate result file, for example: generate_charts.py baseline.json candidate.json")
    return baseline, candidate


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Generate Deck benchmark SVG charts from SQLite benchmark JSON/CSV results.")
    parser.add_argument("results", nargs="*", help="One candidate result, or baseline followed by candidate.")
    parser.add_argument("--baseline", help="Baseline JSON/CSV result.")
    parser.add_argument("--candidate", help="Candidate JSON/CSV result.")
    parser.add_argument("--out", help="Output directory. Defaults to .benchmarks/charts/<candidate-run-id>.")
    parser.add_argument("--scenario", default="search", help="Scenario for comparison charts. Use 'all' for all operations.")
    parser.add_argument("--max-items", type=int, default=12, help="Maximum operations shown per chart.")
    parser.add_argument("--title-prefix", default="Deck SQLite", help="Title prefix used in generated charts.")
    parser.add_argument("--icon", help="PNG icon to embed in the top-right corner.")
    parser.add_argument("--png", action="store_true", help="Also export high-resolution PNG previews.")
    parser.add_argument("--png-size", type=int, default=2400, help="PNG output width in pixels when using CairoSVG/uv.")
    return parser


def main() -> None:
    args = build_arg_parser().parse_args()
    baseline_path, candidate_path = resolve_inputs(args)
    candidate = load_result(candidate_path)
    baseline = load_result(baseline_path) if baseline_path else None
    root = Path(__file__).resolve().parents[2]
    out_dir = Path(args.out).expanduser() if args.out else root / ".benchmarks" / "charts" / candidate.run_id
    out_dir.mkdir(parents=True, exist_ok=True)
    icon_path = resolve_icon_path(args.icon)

    comparison: list[dict[str, Any]] = []
    svg_paths: list[Path] = []
    if baseline:
        comparison = comparison_rows(baseline, candidate, args.scenario, args.max_items)
        if comparison:
            latency_path = out_dir / "sqlite-search-latency.svg"
            speedup_path = out_dir / "sqlite-search-speedup.svg"
            health_path = out_dir / "sqlite-query-health.svg"
            render_latency_comparison(latency_path, baseline, candidate, comparison, args.title_prefix, args.scenario, icon_path)
            render_speedup_bars(speedup_path, comparison, args.title_prefix, args.scenario, icon_path)
            render_query_health(health_path, comparison, args.title_prefix, args.scenario, icon_path)
            svg_paths.extend([latency_path, speedup_path, health_path])
    profile_path = out_dir / "sqlite-run-profile.svg"
    profile = render_run_profile(profile_path, candidate, args.title_prefix, args.max_items, icon_path)
    svg_paths.append(profile_path)
    write_data_files(out_dir, baseline, candidate, comparison, profile)
    if args.png:
        export_png(svg_paths, args.png_size)
    generated = sorted(path.name for path in out_dir.iterdir() if path.is_file())
    print(f"Generated {len(generated)} files in {out_dir}")
    for name in generated:
        print(f"- {name}")


if __name__ == "__main__":
    main()
