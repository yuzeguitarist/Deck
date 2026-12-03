#!/usr/bin/env python3
from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import csv
import glob
import hashlib
import json
import math
import os
import platform
import random
import re
import shutil
import sqlite3
import statistics
import subprocess
import sys
import time
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable, Iterable


REPO_ROOT = Path(__file__).resolve().parents[2]
SCHEMA_VERSION = 9
RESULT_SCHEMA = "deck-sqlite-benchmark/v1"

SCALES = {
    "smoke": 500,
    "small": 5_000,
    "medium": 25_000,
    "large": 100_000,
    "extreme": 500_000,
}

DEFAULT_ITERATIONS = 20
DEFAULT_WARMUPS = 3
DEFAULT_SEED = 202601
DEFAULT_BATCH_SIZE = 250
DEFAULT_TIMEOUT_MS = 2_000.0

LIST_INLINE_BYTES_FOR_NON_IMAGE = 32 * 1024
LIST_INLINE_BYTES_FOR_FILE = 256 * 1024
LIST_INLINE_BYTES_FOR_IMAGE_WITHOUT_PREVIEW = 256 * 1024

CLIPBOARD_COLUMNS = [
    "unique_id",
    "type",
    "item_type",
    "data",
    "preview_data",
    "timestamp",
    "app_path",
    "app_name",
    "custom_title",
    "source_anchor",
    "search_text",
    "content_length",
    "tag_id",
    "blob_path",
    "is_temporary",
    "is_encrypted",
    "received_from_lan",
]

INSERT_SQL = f"""
INSERT INTO ClipboardHistory ({",".join(CLIPBOARD_COLUMNS)})
VALUES ({",".join(["?"] * len(CLIPBOARD_COLUMNS))})
"""

UPSERT_SQL = f"""
INSERT INTO ClipboardHistory (
    unique_id,
    type,
    item_type,
    data,
    preview_data,
    timestamp,
    app_path,
    app_name,
    custom_title,
    source_anchor,
    search_text,
    content_length,
    tag_id,
    blob_path,
    is_temporary,
    is_encrypted,
    received_from_lan
) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
ON CONFLICT(unique_id) WHERE unique_id <> '' DO UPDATE SET
    type = excluded.type,
    item_type = excluded.item_type,
    data = excluded.data,
    preview_data = excluded.preview_data,
    timestamp = excluded.timestamp,
    app_path = excluded.app_path,
    app_name = excluded.app_name,
    custom_title = excluded.custom_title,
    source_anchor = excluded.source_anchor,
    search_text = excluded.search_text,
    content_length = excluded.content_length,
    tag_id = CASE
        WHEN excluded.tag_id = -1 AND ClipboardHistory.tag_id != -1
        THEN ClipboardHistory.tag_id
        ELSE excluded.tag_id
    END,
    blob_path = excluded.blob_path,
    is_temporary = excluded.is_temporary,
    is_encrypted = excluded.is_encrypted,
    received_from_lan = MAX(ClipboardHistory.received_from_lan, excluded.received_from_lan)
RETURNING id
"""

LIST_SELECT = f"""
SELECT
    id,
    unique_id,
    type,
    item_type,
    CASE
        WHEN blob_path IS NOT NULL THEN X''
        WHEN item_type = 'image' AND type != 'public.file-url'
             AND preview_data IS NOT NULL AND length(preview_data) > 0 THEN X''
        WHEN item_type = 'file' AND content_length > {LIST_INLINE_BYTES_FOR_FILE} THEN X''
        WHEN item_type != 'file' AND item_type != 'image'
             AND content_length > {LIST_INLINE_BYTES_FOR_NON_IMAGE} THEN X''
        WHEN item_type = 'image' AND (preview_data IS NULL OR length(preview_data) = 0)
             AND content_length > {LIST_INLINE_BYTES_FOR_IMAGE_WITHOUT_PREVIEW} THEN X''
        ELSE data
    END AS data,
    preview_data,
    timestamp,
    app_path,
    app_name,
    custom_title,
    source_anchor,
    search_text,
    content_length,
    tag_id,
    blob_path,
    is_temporary,
    is_encrypted,
    received_from_lan
FROM ClipboardHistory
"""

APP_SOURCES = [
    ("/Applications/Safari.app", "Safari"),
    ("/Applications/Xcode.app", "Xcode"),
    ("/System/Applications/Finder.app", "Finder"),
    ("/System/Applications/Notes.app", "Notes"),
    ("/Applications/Visual Studio Code.app", "Code"),
    ("/Applications/WeChat.app", "WeChat"),
    ("/Applications/Slack.app", "Slack"),
    ("/System/Applications/Preview.app", "Preview"),
    ("/Applications/Terminal.app", "Terminal"),
]


@dataclass
class OperationOutcome:
    returned_rows: int = 0
    returned_bytes: int = 0
    extra: dict[str, Any] = field(default_factory=dict)


@dataclass(frozen=True)
class QueryOperationSpec:
    scenario: str
    name: str
    operation_type: str
    sql: str
    params: tuple[Any, ...] = ()
    iterations: int | None = None
    warmups: int | None = None
    notes: str | None = None


@dataclass
class QueryPlan:
    details: list[str]
    uses_index: bool
    full_scan: bool
    uses_temp_btree: bool
    raw_rows: list[dict[str, Any]]


class BenchmarkFailure(RuntimeError):
    pass


def utc_now() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def safe_run(command: list[str], cwd: Path = REPO_ROOT) -> str | None:
    try:
        completed = subprocess.run(
            command,
            cwd=str(cwd),
            check=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=5,
        )
        return completed.stdout.strip()
    except Exception:
        return None


def git_metadata() -> dict[str, Any]:
    status = safe_run(["git", "status", "--porcelain"]) or ""
    return {
        "commit": safe_run(["git", "rev-parse", "HEAD"]),
        "branch": safe_run(["git", "rev-parse", "--abbrev-ref", "HEAD"]),
        "dirty": bool(status),
        "dirty_file_count": len([line for line in status.splitlines() if line.strip()]),
    }


def sysctl_value(name: str) -> str | None:
    return safe_run(["sysctl", "-n", name], cwd=Path("/"))


def app_version() -> str | None:
    pbxproj = REPO_ROOT.parent / "Deck.xcodeproj" / "project.pbxproj"
    if not pbxproj.exists():
        return None
    try:
        text = pbxproj.read_text(encoding="utf-8", errors="ignore")
    except OSError:
        return None
    match = re.search(r"MARKETING_VERSION\s*=\s*([^;]+);", text)
    return match.group(1).strip().strip('"') if match else None


def collect_environment(build_config: str) -> dict[str, Any]:
    return {
        "result_schema": RESULT_SCHEMA,
        "app": {
            "name": "Deck",
            "version": app_version(),
            "build_config": build_config,
        },
        "git": git_metadata(),
        "device": {
            "model": sysctl_value("hw.model"),
            "cpu": sysctl_value("machdep.cpu.brand_string"),
            "memory_bytes": int(sysctl_value("hw.memsize") or 0),
        },
        "os": {
            "platform": platform.platform(),
            "macos": platform.mac_ver()[0],
            "release": platform.release(),
        },
        "python": {
            "version": platform.python_version(),
            "executable": sys.executable,
        },
        "sqlite": {
            "python_module_version": sqlite3.sqlite_version,
            "sqlite3_module_version": getattr(sqlite3, "version", None),
        },
    }


def percentile(values: list[float], p: float) -> float | None:
    if not values:
        return None
    ordered = sorted(values)
    if len(ordered) == 1:
        return ordered[0]
    rank = (len(ordered) - 1) * (p / 100.0)
    lo = math.floor(rank)
    hi = math.ceil(rank)
    if lo == hi:
        return ordered[int(rank)]
    weight = rank - lo
    return ordered[lo] * (1.0 - weight) + ordered[hi] * weight


def stats(values: list[float]) -> dict[str, Any]:
    clean = [float(v) for v in values]
    if not clean:
        return {
            "sample_count": 0,
            "mean": None,
            "p50": None,
            "p95": None,
            "p99": None,
            "min": None,
            "max": None,
            "stddev": None,
        }
    return {
        "sample_count": len(clean),
        "mean": statistics.fmean(clean),
        "p50": percentile(clean, 50),
        "p95": percentile(clean, 95),
        "p99": percentile(clean, 99),
        "min": min(clean),
        "max": max(clean),
        "stddev": statistics.pstdev(clean) if len(clean) > 1 else 0.0,
    }


def deterministic_bytes(seed: str, size: int) -> bytes:
    if size <= 0:
        return b""
    digest = hashlib.sha256(seed.encode("utf-8")).digest()
    repeats = (size // len(digest)) + 1
    return (digest * repeats)[:size]


def value_size(value: Any) -> int:
    if value is None:
        return 0
    if isinstance(value, bytes):
        return len(value)
    if isinstance(value, str):
        return len(value.encode("utf-8"))
    if isinstance(value, (int, float)):
        return 8
    return len(str(value).encode("utf-8"))


def rows_size(rows: Iterable[Iterable[Any]]) -> int:
    total = 0
    for row in rows:
        total += sum(value_size(value) for value in row)
    return total


def path_size(path: Path) -> int:
    try:
        return path.stat().st_size
    except OSError:
        return 0


def allocated_size(path: Path) -> int:
    try:
        stat = path.stat()
    except OSError:
        return 0
    return int(getattr(stat, "st_blocks", 0)) * 512


def remove_sqlite_files(db_path: Path) -> None:
    for suffix in ("", "-wal", "-shm"):
        path = Path(str(db_path) + suffix)
        try:
            path.unlink()
        except FileNotFoundError:
            pass


def directory_sizes(path: Path) -> tuple[int, int, int, int]:
    logical = 0
    allocated = 0
    file_count = 0
    missing_count = 0
    if not path.exists():
        return logical, allocated, file_count, missing_count
    for item in path.rglob("*"):
        if item.is_file():
            file_count += 1
            logical += path_size(item)
            allocated += allocated_size(item)
    return logical, allocated, file_count, missing_count


def storage_snapshot(conn: sqlite3.Connection | None, db_path: Path, blob_dir: Path) -> dict[str, Any]:
    wal_path = Path(str(db_path) + "-wal")
    shm_path = Path(str(db_path) + "-shm")
    blob_logical, blob_allocated, blob_count, _ = directory_sizes(blob_dir)

    page_count = freelist_count = page_size = None
    sqlite_version = sqlite3.sqlite_version
    if conn is not None:
        try:
            page_count = int(conn.execute("PRAGMA page_count").fetchone()[0])
            freelist_count = int(conn.execute("PRAGMA freelist_count").fetchone()[0])
            page_size = int(conn.execute("PRAGMA page_size").fetchone()[0])
            sqlite_version = str(conn.execute("SELECT sqlite_version()").fetchone()[0])
        except sqlite3.Error:
            pass

    db_bytes = path_size(db_path)
    wal_bytes = path_size(wal_path)
    shm_bytes = path_size(shm_path)
    return {
        "db_bytes": db_bytes,
        "wal_bytes": wal_bytes,
        "shm_bytes": shm_bytes,
        "blob_logical_bytes": blob_logical,
        "blob_allocated_bytes": blob_allocated,
        "blob_file_count": blob_count,
        "total_logical_bytes": db_bytes + wal_bytes + shm_bytes + blob_logical,
        "total_allocated_bytes": allocated_size(db_path) + allocated_size(wal_path) + allocated_size(shm_path) + blob_allocated,
        "page_count": page_count,
        "freelist_count": freelist_count,
        "page_size": page_size,
        "freelist_bytes": (freelist_count * page_size) if freelist_count is not None and page_size is not None else None,
        "sqlite_version": sqlite_version,
    }


def configure_connection(conn: sqlite3.Connection, writer: bool = True) -> dict[str, Any]:
    conn.execute("PRAGMA busy_timeout = 5000")
    conn.execute("PRAGMA mmap_size = 134217728")
    conn.execute("PRAGMA temp_store = MEMORY")
    conn.execute("PRAGMA cache_size = -20000")
    if writer:
        conn.execute("PRAGMA journal_mode = WAL")
        conn.execute("PRAGMA synchronous = NORMAL")
        conn.execute("PRAGMA wal_autocheckpoint = 1000")
        conn.execute("PRAGMA journal_size_limit = 16777216")
    else:
        conn.execute("PRAGMA query_only = ON")
    register_regexp(conn)
    return {
        "journal_mode": conn.execute("PRAGMA journal_mode").fetchone()[0],
        "synchronous": conn.execute("PRAGMA synchronous").fetchone()[0],
        "wal_autocheckpoint": conn.execute("PRAGMA wal_autocheckpoint").fetchone()[0],
        "cache_size": conn.execute("PRAGMA cache_size").fetchone()[0],
        "mmap_size": conn.execute("PRAGMA mmap_size").fetchone()[0],
        "temp_store": conn.execute("PRAGMA temp_store").fetchone()[0],
    }


def register_regexp(conn: sqlite3.Connection) -> None:
    def regexp(pattern: str | None, value: str | None) -> int:
        if not pattern or value is None:
            return 0
        try:
            return 1 if re.search(pattern, value) else 0
        except re.error:
            return 0

    conn.create_function("REGEXP", 2, regexp)


def open_database(path: Path, writer: bool = True) -> tuple[sqlite3.Connection, dict[str, Any]]:
    path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(str(path), timeout=5.0, isolation_level=None)
    conn.execute("PRAGMA foreign_keys = ON")
    settings = configure_connection(conn, writer=writer)
    return conn, settings


def open_readonly_database(path: Path) -> tuple[sqlite3.Connection, dict[str, Any]]:
    uri = path.resolve().as_uri() + "?mode=ro"
    conn = sqlite3.connect(uri, timeout=5.0, isolation_level=None, uri=True)
    conn.execute("PRAGMA foreign_keys = ON")
    settings = configure_connection(conn, writer=False)
    return conn, settings


def create_schema(conn: sqlite3.Connection) -> dict[str, Any]:
    conn.executescript(
        """
        CREATE TABLE IF NOT EXISTS ClipboardHistory (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            unique_id TEXT NOT NULL,
            type TEXT NOT NULL,
            item_type TEXT NOT NULL,
            data BLOB NOT NULL,
            preview_data BLOB,
            timestamp INTEGER NOT NULL,
            app_path TEXT NOT NULL,
            app_name TEXT NOT NULL,
            custom_title TEXT,
            source_anchor TEXT,
            search_text TEXT NOT NULL,
            content_length INTEGER NOT NULL,
            tag_id INTEGER NOT NULL DEFAULT -1,
            blob_path TEXT,
            is_temporary INTEGER NOT NULL DEFAULT 0,
            is_encrypted INTEGER NOT NULL DEFAULT 0,
            received_from_lan INTEGER NOT NULL DEFAULT 0
        );

        CREATE INDEX IF NOT EXISTS idx_clipboardhistory_timestamp
            ON ClipboardHistory(timestamp);
        CREATE INDEX IF NOT EXISTS idx_clipboardhistory_ts_id
            ON ClipboardHistory(timestamp DESC, id DESC);
        CREATE INDEX IF NOT EXISTS idx_clipboardhistory_item_type_ts_id
            ON ClipboardHistory(item_type, timestamp DESC, id DESC);
        CREATE INDEX IF NOT EXISTS idx_clipboardhistory_tag_ts_id
            ON ClipboardHistory(tag_id, timestamp DESC, id DESC);
        CREATE UNIQUE INDEX IF NOT EXISTS idx_clipboardhistory_unique_id
            ON ClipboardHistory(unique_id)
            WHERE unique_id <> '';
        CREATE INDEX IF NOT EXISTS idx_clipboardhistory_tag_id
            ON ClipboardHistory(tag_id);
        CREATE INDEX IF NOT EXISTS idx_clipboardhistory_item_type
            ON ClipboardHistory(item_type);

        CREATE TABLE IF NOT EXISTS ClipboardHistory_embedding (
            id INTEGER PRIMARY KEY,
            text_hash TEXT NOT NULL,
            embedding BLOB NOT NULL
        );
        CREATE TRIGGER IF NOT EXISTS ClipboardHistory_embedding_ad
            AFTER DELETE ON ClipboardHistory BEGIN
                DELETE FROM ClipboardHistory_embedding WHERE id = old.id;
            END;
        """
    )

    fts_tokenizer = "none"
    try:
        conn.execute(
            """
            CREATE VIRTUAL TABLE IF NOT EXISTS ClipboardHistory_fts USING fts5(
                search_text,
                app_name,
                custom_title,
                content='ClipboardHistory',
                content_rowid='id',
                tokenize='trigram'
            )
            """
        )
        fts_tokenizer = "trigram"
    except sqlite3.Error:
        conn.execute(
            """
            CREATE VIRTUAL TABLE IF NOT EXISTS ClipboardHistory_fts USING fts5(
                search_text,
                app_name,
                custom_title,
                content='ClipboardHistory',
                content_rowid='id'
            )
            """
        )
        fts_tokenizer = "default"

    conn.executescript(
        """
        DROP TRIGGER IF EXISTS ClipboardHistory_ai;
        DROP TRIGGER IF EXISTS ClipboardHistory_ad;
        DROP TRIGGER IF EXISTS ClipboardHistory_au;

        CREATE TRIGGER ClipboardHistory_ai
        AFTER INSERT ON ClipboardHistory
        WHEN new.is_encrypted = 0
        BEGIN
            INSERT INTO ClipboardHistory_fts(rowid, search_text, app_name, custom_title)
            VALUES (new.id, new.search_text, new.app_name, new.custom_title);
        END;

        CREATE TRIGGER ClipboardHistory_ad
        AFTER DELETE ON ClipboardHistory
        WHEN old.is_encrypted = 0
        BEGIN
            INSERT INTO ClipboardHistory_fts(ClipboardHistory_fts, rowid, search_text, app_name, custom_title)
            VALUES ('delete', old.id, old.search_text, old.app_name, old.custom_title);
        END;

        CREATE TRIGGER ClipboardHistory_au
        AFTER UPDATE OF search_text, app_name, custom_title, is_encrypted ON ClipboardHistory
        WHEN old.search_text IS NOT new.search_text
          OR old.app_name IS NOT new.app_name
          OR old.custom_title IS NOT new.custom_title
          OR old.is_encrypted IS NOT new.is_encrypted
        BEGIN
            INSERT INTO ClipboardHistory_fts(ClipboardHistory_fts, rowid, search_text, app_name, custom_title)
            SELECT 'delete', old.id, old.search_text, old.app_name, old.custom_title
            WHERE old.is_encrypted = 0;
            INSERT INTO ClipboardHistory_fts(rowid, search_text, app_name, custom_title)
            SELECT new.id, new.search_text, new.app_name, new.custom_title
            WHERE new.is_encrypted = 0;
        END;
        """
    )
    conn.execute(f"PRAGMA user_version = {SCHEMA_VERSION}")
    return {"schema_version": SCHEMA_VERSION, "fts_tokenizer": fts_tokenizer}


def explain_query_plan(conn: sqlite3.Connection, sql: str, params: tuple[Any, ...] = ()) -> QueryPlan:
    try:
        rows = conn.execute("EXPLAIN QUERY PLAN " + sql, params).fetchall()
    except sqlite3.Error as error:
        return QueryPlan(
            details=[f"EXPLAIN failed: {error}"],
            uses_index=False,
            full_scan=False,
            uses_temp_btree=False,
            raw_rows=[],
        )

    raw_rows = [
        {"id": row[0], "parent": row[1], "notused": row[2], "detail": row[3]}
        for row in rows
    ]
    details = [str(row["detail"]) for row in raw_rows]
    upper_details = [detail.upper() for detail in details]
    uses_index = any("USING INDEX" in detail or "USING COVERING INDEX" in detail for detail in upper_details)
    uses_temp_btree = any("USE TEMP B-TREE" in detail for detail in upper_details)
    full_scan = False
    for detail in upper_details:
        if "VIRTUAL TABLE" in detail:
            continue
        if detail.startswith("SCAN CLIPBOARDHISTORY") and "USING" not in detail:
            full_scan = True
        if detail.startswith("SCAN H") and "USING" not in detail:
            full_scan = True
    return QueryPlan(details, uses_index, full_scan, uses_temp_btree, raw_rows)


def query_rows(conn: sqlite3.Connection, sql: str, params: tuple[Any, ...] = ()) -> OperationOutcome:
    rows = conn.execute(sql, params).fetchall()
    return OperationOutcome(returned_rows=len(rows), returned_bytes=rows_size(rows))


def query_rows_from_database(db_path: Path, sql: str, params: tuple[Any, ...] = ()) -> OperationOutcome:
    conn, _ = open_readonly_database(db_path)
    try:
        return query_rows(conn, sql, params)
    finally:
        conn.close()


def build_fts_query(keyword: str, use_trigram: bool) -> str | None:
    terms = []
    for term in keyword.split():
        if use_trigram and len(term) < 3:
            continue
        escaped = term.replace('"', '""').replace("*", "")
        terms.append(f'"{escaped}"' if use_trigram else f'"{escaped}"*')
    return " OR ".join(terms) if terms else None


def like_pattern(keyword: str) -> str:
    escaped = keyword.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")
    return f"%{escaped}%"


def simple_fuzzy_score(query: str, text: str) -> int:
    q = query.lower()
    t = text.lower()
    pos = 0
    score = 0
    for ch in q:
        found = t.find(ch, pos)
        if found < 0:
            return 0
        score += max(1, 20 - (found - pos))
        pos = found + 1
    return score


class DatasetGenerator:
    def __init__(self, seed: int, blob_mode: str, max_materialized_blobs: int):
        self.seed = seed
        self.blob_mode = blob_mode
        self.max_materialized_blobs = max_materialized_blobs
        self.materialized_blobs = 0

    def make_row(self, index: int, base_timestamp: int, blob_dir: Path) -> tuple[tuple[Any, ...], tuple[int, str, bytes] | None]:
        app_path, app_name = APP_SOURCES[index % len(APP_SOURCES)]
        case = (index * 37 + self.seed) % 100
        duplicate_bucket = index % 97 if index % 17 == 0 else index
        timestamp = base_timestamp - (index * 1000) - (index % 11)
        tag_id = 1 if index % 19 == 0 else (2 if index % 23 == 0 else (3 if index % 41 == 0 else -1))
        is_temporary = 1 if index % 29 == 0 else 0
        received_from_lan = 1 if index % 31 == 0 else 0
        custom_title = f"Deck Bench {duplicate_bucket}" if index % 13 == 0 else None
        source_anchor = None

        pasteboard_type = "public.utf8-plain-text"
        item_type = "text"
        blob_path = None
        preview_data = None

        if case < 26:
            text = f"Deck benchmark alpha clipboard note {duplicate_bucket} from {app_name}. SQLite search panel history."
        elif case < 40:
            text = f"Deck SQLite 性能 基准 搜索 数据库 剪贴板 第 {duplicate_bucket} 条，来源 {app_name}。"
        elif case < 52:
            item_type = "code"
            text = (
                "func deckBenchmarkInsert(_ row: Int) async throws -> Int64 {\n"
                f"    let payload = \"sqlite benchmark row {duplicate_bucket}\"\n"
                "    return try await database.insert(payload)\n"
                "}\n"
            )
            source_anchor = json.dumps({"file": "DeckSQLManager.swift", "line": 5184 + (index % 80)}, separators=(",", ":"))
        elif case < 62:
            item_type = "url"
            pasteboard_type = "public.url"
            text = f"https://example.com/deck/benchmark/{duplicate_bucket}?q=sqlite&source={app_name.lower()}"
        elif case < 70:
            text = json.dumps(
                {"app": "Deck", "benchmark": True, "row": duplicate_bucket, "keywords": ["sqlite", "wal", "fts"]},
                separators=(",", ":"),
            )
        elif case < 78:
            text = (
                f"# Deck SQLite Benchmark {duplicate_bucket}\n\n"
                "- panel first page\n- fts search\n- wal checkpoint\n\n"
                "```swift\nlet mode = \"benchmark\"\n```\n"
            )
        elif case < 83:
            paragraph = f"Long Deck clipboard history payload {duplicate_bucket} with SQLite benchmark keywords. "
            text = paragraph * 620
        elif case < 88:
            item_type = "richText"
            pasteboard_type = "public.rtf"
            text = r"{\rtf1\ansi\b Deck rich text benchmark\b0  SQLite FTS search panel " + str(duplicate_bucket) + "}"
        elif case < 93:
            item_type = "image"
            pasteboard_type = "public.png"
            text = f"Image screenshot Deck benchmark OCR 搜索 性能 row {duplicate_bucket} from {app_name}"
            content_length = 768 * 1024 + (index % 7) * 64 * 1024
            preview_data = deterministic_bytes(f"preview-{index}-{self.seed}", 6 * 1024)
            data = b""
            blob_path = self.materialize_blob(blob_dir, index, content_length)
            return self.finish_row(index, pasteboard_type, item_type, data, preview_data, timestamp, app_path, app_name, custom_title, source_anchor, text, content_length, tag_id, blob_path, is_temporary, received_from_lan)
        elif case < 97:
            item_type = "file"
            pasteboard_type = "public.file-url"
            text = f"/Users/example/Documents/Deck Benchmark/file-{duplicate_bucket}.pdf\n/Users/example/Desktop/sqlite-{duplicate_bucket}.txt"
        else:
            item_type = "color"
            text = f"🎨 Deck color #A1B2C3 benchmark emoji 🚀 row {duplicate_bucket}"

        data = text.encode("utf-8")
        content_length = len(data)
        return self.finish_row(index, pasteboard_type, item_type, data, preview_data, timestamp, app_path, app_name, custom_title, source_anchor, text, content_length, tag_id, blob_path, is_temporary, received_from_lan)

    def finish_row(
        self,
        index: int,
        pasteboard_type: str,
        item_type: str,
        data: bytes,
        preview_data: bytes | None,
        timestamp: int,
        app_path: str,
        app_name: str,
        custom_title: str | None,
        source_anchor: str | None,
        search_text: str,
        content_length: int,
        tag_id: int,
        blob_path: str | None,
        is_temporary: int,
        received_from_lan: int,
    ) -> tuple[tuple[Any, ...], tuple[int, str, bytes] | None]:
        unique_id = f"deck-bench-{self.seed}-{index}"
        row = (
            unique_id,
            pasteboard_type,
            item_type,
            data,
            preview_data,
            timestamp,
            app_path,
            app_name,
            custom_title,
            source_anchor,
            search_text,
            content_length,
            tag_id,
            blob_path,
            is_temporary,
            0,
            received_from_lan,
        )
        embedding = None
        if item_type in {"text", "code", "url", "richText"} and index % 5 == 0:
            text_hash = hashlib.sha256(search_text.encode("utf-8")).hexdigest()
            embedding = (index + 1, text_hash, deterministic_bytes(f"embedding-{index}-{self.seed}", 256))
        return row, embedding

    def materialize_blob(self, blob_dir: Path, index: int, size: int) -> str:
        blob_dir.mkdir(parents=True, exist_ok=True)
        path = blob_dir / f"deck-bench-blob-{self.seed}-{index}.bin"
        if self.blob_mode == "none" or self.materialized_blobs >= self.max_materialized_blobs:
            return str(path)
        self.materialized_blobs += 1
        if self.blob_mode == "sparse":
            with path.open("wb") as handle:
                handle.truncate(size)
        elif self.blob_mode == "materialized":
            with path.open("wb") as handle:
                chunk = deterministic_bytes(f"blob-{index}-{self.seed}", 64 * 1024)
                remaining = size
                while remaining > 0:
                    part = chunk[: min(len(chunk), remaining)]
                    handle.write(part)
                    remaining -= len(part)
        return str(path)


def load_dataset(conn: sqlite3.Connection, rows: int, generator: DatasetGenerator, blob_dir: Path, base_timestamp: int) -> dict[str, Any]:
    started = time.perf_counter_ns()
    batch: list[tuple[Any, ...]] = []
    embeddings: list[tuple[int, str, bytes]] = []
    type_counts: dict[str, int] = {}
    batch_size = 1_000

    conn.execute("BEGIN")
    for index in range(rows):
        row, embedding = generator.make_row(index, base_timestamp, blob_dir)
        batch.append(row)
        type_counts[row[2]] = type_counts.get(row[2], 0) + 1
        if embedding:
            embeddings.append(embedding)
        if len(batch) >= batch_size:
            conn.executemany(INSERT_SQL, batch)
            batch.clear()
        if len(embeddings) >= batch_size:
            conn.executemany(
                "INSERT OR REPLACE INTO ClipboardHistory_embedding(id, text_hash, embedding) VALUES (?,?,?)",
                embeddings,
            )
            embeddings.clear()
    if batch:
        conn.executemany(INSERT_SQL, batch)
    if embeddings:
        conn.executemany(
            "INSERT OR REPLACE INTO ClipboardHistory_embedding(id, text_hash, embedding) VALUES (?,?,?)",
            embeddings,
        )
    conn.execute("COMMIT")
    conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    elapsed_ms = (time.perf_counter_ns() - started) / 1_000_000.0
    return {
        "rows": rows,
        "build_ms": elapsed_ms,
        "type_counts": type_counts,
        "materialized_blob_count": generator.materialized_blobs,
    }


class BenchmarkRunner:
    def __init__(self, args: argparse.Namespace):
        self.args = args
        self.output_dir = Path(args.output_dir).resolve()
        base_work_dir = Path(args.work_dir).resolve()
        self.run_id = args.resume or f"{datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%SZ')}-{random.randrange(1_000_000):06d}"
        self.started_at = utc_now()
        self.work_root = base_work_dir / self.run_id
        self.state_path = self.work_root / "run-state.json"
        self.operations_path = self.work_root / "operations.jsonl"
        self.operations: list[dict[str, Any]] = []
        self.datasets: list[dict[str, Any]] = []
        self.environment = collect_environment(args.build_config)
        self.parallelism = self.resolve_parallelism(args.parallelism)
        self.completed_operation_keys: set[tuple[str, str, str]] = set()
        if args.resume:
            self.load_resume_state()

    def run(self) -> dict[str, Any]:
        run_started = time.perf_counter_ns()
        self.output_dir.mkdir(parents=True, exist_ok=True)
        self.work_root.mkdir(parents=True, exist_ok=True)

        scales = self.resolve_scales()
        self.write_run_state(scales, status="running")
        for scale_name, rows in scales:
            print(
                f"[Deck SQLite Benchmark] preparing scale={scale_name} rows={rows} parallelism={self.parallelism}",
                file=sys.stderr,
            )
            conn, db_path, blob_dir, dataset_meta, schema_meta, pragma_meta = self.prepare_dataset(scale_name, rows)
            try:
                self.upsert_dataset_metadata(
                    {
                        "scale": scale_name,
                        "rows": rows,
                        "database_path": str(db_path),
                        "blob_dir": str(blob_dir),
                        "dataset": dataset_meta,
                        "schema": schema_meta,
                        "pragmas": pragma_meta,
                        "storage_after_load": storage_snapshot(conn, db_path, blob_dir),
                    }
                )
                self.write_run_state(scales, status="running")
                print(f"[Deck SQLite Benchmark] running startup scenarios for scale={scale_name}", file=sys.stderr)
                self.run_startup_scenarios(scale_name, rows, db_path, blob_dir)
                print(f"[Deck SQLite Benchmark] running panel scenarios for scale={scale_name}", file=sys.stderr)
                self.run_panel_scenarios(scale_name, rows, conn, db_path, blob_dir)
                print(f"[Deck SQLite Benchmark] running search scenarios for scale={scale_name}", file=sys.stderr)
                self.run_search_scenarios(scale_name, rows, conn, db_path, blob_dir, schema_meta)
                print(f"[Deck SQLite Benchmark] running write scenarios for scale={scale_name}", file=sys.stderr)
                self.run_write_scenarios(scale_name, rows, conn, db_path, blob_dir)
                print(f"[Deck SQLite Benchmark] running maintenance scenarios for scale={scale_name}", file=sys.stderr)
                self.run_maintenance_scenarios(scale_name, rows, conn, db_path, blob_dir)
            finally:
                conn.close()

        elapsed_ms = (time.perf_counter_ns() - run_started) / 1_000_000.0
        result = {
            "schema": RESULT_SCHEMA,
            "run_id": self.run_id,
            "started_at": self.started_at,
            "duration_ms": elapsed_ms,
            "environment": self.environment,
            "config": {
                "scales": [{"name": name, "rows": rows} for name, rows in scales],
                "iterations": self.args.iterations,
                "warmups": self.args.warmups,
                "maintenance_iterations": self.args.maintenance_iterations,
                "timeout_ms": self.args.timeout_ms,
                "seed": self.args.seed,
                "blob_mode": self.args.blob_mode,
                "max_materialized_blobs": self.args.max_materialized_blobs,
                "build_config": self.args.build_config,
                "parallelism": self.parallelism,
            },
            "datasets": self.datasets,
            "operations": self.operations,
        }
        json_path = self.output_dir / f"{self.run_id}.json"
        csv_path = self.output_dir / f"{self.run_id}.csv"
        json_path.write_text(json.dumps(result, ensure_ascii=False, indent=2), encoding="utf-8")
        write_operations_csv(result, csv_path)
        self.write_run_state(scales, status="completed")
        print(f"[Deck SQLite Benchmark] wrote {json_path}", file=sys.stderr)
        print(f"[Deck SQLite Benchmark] wrote {csv_path}", file=sys.stderr)
        if not self.args.keep_work and not self.args.resume:
            shutil.rmtree(self.work_root, ignore_errors=True)
        return result

    def operation_key(self, op: dict[str, Any]) -> tuple[str, str, str]:
        return str(op.get("scale")), str(op.get("scenario")), str(op.get("name"))

    def load_resume_state(self) -> None:
        if not self.state_path.exists():
            raise BenchmarkFailure(f"Cannot resume; state file not found: {self.state_path}")
        state = load_result(self.state_path)
        self.started_at = state.get("started_at") or self.started_at
        self.datasets = list(state.get("datasets") or [])
        if self.operations_path.exists():
            with self.operations_path.open("r", encoding="utf-8") as handle:
                for line in handle:
                    if not line.strip():
                        continue
                    op = json.loads(line)
                    self.operations.append(op)
                    self.completed_operation_keys.add(self.operation_key(op))
        print(
            f"[Deck SQLite Benchmark] resuming run_id={self.run_id}; loaded {len(self.operations)} completed operations",
            file=sys.stderr,
        )

    def write_run_state(self, scales: list[tuple[str, int]], status: str) -> None:
        self.work_root.mkdir(parents=True, exist_ok=True)
        state = {
            "schema": RESULT_SCHEMA,
            "run_id": self.run_id,
            "started_at": self.started_at,
            "updated_at": utc_now(),
            "status": status,
            "environment": self.environment,
            "config": {
                "scales": [{"name": name, "rows": rows} for name, rows in scales],
                "iterations": self.args.iterations,
                "warmups": self.args.warmups,
                "maintenance_iterations": self.args.maintenance_iterations,
                "timeout_ms": self.args.timeout_ms,
                "seed": self.args.seed,
                "blob_mode": self.args.blob_mode,
                "max_materialized_blobs": self.args.max_materialized_blobs,
                "build_config": self.args.build_config,
                "parallelism": self.parallelism,
            },
            "datasets": self.datasets,
            "operation_count": len(self.operations),
            "operations_jsonl": str(self.operations_path),
        }
        tmp = self.state_path.with_suffix(".tmp")
        tmp.write_text(json.dumps(state, ensure_ascii=False, indent=2), encoding="utf-8")
        tmp.replace(self.state_path)

    def upsert_dataset_metadata(self, metadata: dict[str, Any]) -> None:
        scale = metadata.get("scale")
        self.datasets = [item for item in self.datasets if item.get("scale") != scale]
        self.datasets.append(metadata)

    def append_operation_checkpoint(self, op: dict[str, Any]) -> None:
        key = self.operation_key(op)
        if key in self.completed_operation_keys:
            return
        self.operations_path.parent.mkdir(parents=True, exist_ok=True)
        with self.operations_path.open("a", encoding="utf-8") as handle:
            handle.write(json.dumps(op, ensure_ascii=False) + "\n")
        self.completed_operation_keys.add(key)

    def is_operation_completed(self, scale: str, scenario: str, name: str) -> bool:
        return (scale, scenario, name) in self.completed_operation_keys

    def resolve_parallelism(self, value: str) -> int:
        if value == "auto":
            return max(1, os.cpu_count() or 1)
        try:
            parsed = int(value)
        except ValueError as error:
            raise BenchmarkFailure("--parallelism must be 'auto' or a positive integer.") from error
        if parsed < 1:
            raise BenchmarkFailure("--parallelism must be at least 1.")
        return parsed

    def resolve_scales(self) -> list[tuple[str, int]]:
        if self.args.rows is not None:
            return [(self.args.scale[-1] if self.args.scale else "custom", self.args.rows)]
        resolved = []
        for name in self.args.scale:
            if name not in SCALES:
                raise BenchmarkFailure(f"Unknown scale '{name}'. Expected one of: {', '.join(SCALES)}")
            resolved.append((name, SCALES[name]))
        return resolved

    def prepare_dataset(self, scale_name: str, rows: int) -> tuple[sqlite3.Connection, Path, Path, dict[str, Any], dict[str, Any], dict[str, Any]]:
        scale_dir = self.work_root / scale_name
        db_path = scale_dir / "Deck.sqlite3"
        blob_dir = scale_dir / "Blobs"
        conn, pragmas = open_database(db_path, writer=True)
        if self.args.resume and db_path.exists():
            count = int(conn.execute("SELECT COUNT(*) FROM ClipboardHistory").fetchone()[0])
            if count >= rows:
                schema_meta = {
                    "schema_version": int(conn.execute("PRAGMA user_version").fetchone()[0]),
                    "fts_tokenizer": self.detect_fts_tokenizer(conn),
                }
                dataset_meta = self.dataset_metadata_for_scale(scale_name) or {
                    "rows": count,
                    "build_ms": 0.0,
                    "resumed_existing_database": True,
                }
                return conn, db_path, blob_dir, dataset_meta, schema_meta, pragmas

        schema_meta = create_schema(conn)
        generator = DatasetGenerator(self.args.seed, self.args.blob_mode, self.args.max_materialized_blobs)
        base_timestamp = int(time.time() * 1000)
        dataset_meta = load_dataset(conn, rows, generator, blob_dir, base_timestamp)
        return conn, db_path, blob_dir, dataset_meta, schema_meta, pragmas

    def dataset_metadata_for_scale(self, scale_name: str) -> dict[str, Any] | None:
        for item in self.datasets:
            if item.get("scale") == scale_name:
                return item.get("dataset")
        return None

    def detect_fts_tokenizer(self, conn: sqlite3.Connection) -> str:
        sql = conn.execute(
            "SELECT sql FROM sqlite_master WHERE type='table' AND name='ClipboardHistory_fts' LIMIT 1"
        ).fetchone()
        normalized = (sql[0] if sql else "").lower().replace(" ", "")
        if "tokenize='trigram'" in normalized or 'tokenize="trigram"' in normalized:
            return "trigram"
        return "default"

    def record_operation(
        self,
        *,
        scale: str,
        database_rows: int,
        scenario: str,
        name: str,
        operation_type: str,
        conn: sqlite3.Connection | None,
        db_path: Path,
        blob_dir: Path,
        func: Callable[[], OperationOutcome],
        iterations: int | None = None,
        warmups: int | None = None,
        plan_sql: str | None = None,
        plan_params: tuple[Any, ...] = (),
        notes: str | None = None,
    ) -> None:
        if self.is_operation_completed(scale, scenario, name):
            print(f"[Deck SQLite Benchmark] skipping completed operation {scale}/{scenario}/{name}", file=sys.stderr)
            return

        iterations = iterations if iterations is not None else self.args.iterations
        warmups = warmups if warmups is not None else self.args.warmups
        errors: list[str] = []

        for _ in range(warmups):
            try:
                func()
            except Exception as error:
                errors.append(f"warmup: {error}")

        plan = explain_query_plan(conn, plan_sql, plan_params) if conn is not None and plan_sql else None
        before = storage_snapshot(conn, db_path, blob_dir)
        durations: list[float] = []
        row_counts: list[float] = []
        byte_counts: list[float] = []
        throughputs: list[float] = []
        timeout_count = 0
        sample_extras: list[dict[str, Any]] = []

        for _ in range(iterations):
            started = time.perf_counter_ns()
            try:
                outcome = func()
            except Exception as error:
                errors.append(str(error))
                continue
            elapsed_ms = (time.perf_counter_ns() - started) / 1_000_000.0
            durations.append(elapsed_ms)
            row_counts.append(float(outcome.returned_rows))
            byte_counts.append(float(outcome.returned_bytes))
            if outcome.returned_bytes > 0 and elapsed_ms > 0:
                throughputs.append(outcome.returned_bytes / (elapsed_ms / 1000.0))
            if outcome.extra:
                sample_extras.append(outcome.extra)
            if elapsed_ms > self.args.timeout_ms:
                timeout_count += 1

        after = storage_snapshot(conn, db_path, blob_dir)
        op = {
            "scale": scale,
            "database_rows": database_rows,
            "scenario": scenario,
            "name": name,
            "operation_type": operation_type,
            "iterations": iterations,
            "warmups": warmups,
            "duration_ms": stats(durations),
            "returned_rows": stats(row_counts),
            "returned_bytes": stats(byte_counts),
            "throughput_bytes_per_second": stats(throughputs),
            "storage_before": before,
            "storage_after": after,
            "storage_delta": {
                key: after.get(key) - before.get(key)
                for key in after
                if isinstance(after.get(key), (int, float)) and isinstance(before.get(key), (int, float))
            },
            "query_plan": plan.__dict__ if plan else None,
            "timeout_count": timeout_count,
            "errors": errors,
            "sample_extras": sample_extras[:5],
        }
        if notes:
            op["notes"] = notes
        self.operations.append(op)
        self.append_operation_checkpoint(op)

    def record_query_operations(
        self,
        *,
        scale: str,
        database_rows: int,
        conn: sqlite3.Connection,
        db_path: Path,
        blob_dir: Path,
        specs: list[QueryOperationSpec],
    ) -> None:
        pending_specs = [
            spec for spec in specs
            if not self.is_operation_completed(scale, spec.scenario, spec.name)
        ]
        skipped = len(specs) - len(pending_specs)
        if skipped:
            print(f"[Deck SQLite Benchmark] skipping {skipped} completed query operations for scale={scale}", file=sys.stderr)
        specs = pending_specs
        if not specs:
            return

        if self.parallelism <= 1:
            for spec in specs:
                self.record_operation(
                    scale=scale,
                    database_rows=database_rows,
                    scenario=spec.scenario,
                    name=spec.name,
                    operation_type=spec.operation_type,
                    conn=conn,
                    db_path=db_path,
                    blob_dir=blob_dir,
                    func=lambda spec=spec: query_rows(conn, spec.sql, spec.params),
                    iterations=spec.iterations,
                    warmups=spec.warmups,
                    plan_sql=spec.sql,
                    plan_params=spec.params,
                    notes=spec.notes,
                )
            return

        print(
            f"[Deck SQLite Benchmark] running {len(specs)} query operations with {self.parallelism} read-only workers",
            file=sys.stderr,
        )

        plans = [explain_query_plan(conn, spec.sql, spec.params) for spec in specs]
        before = storage_snapshot(conn, db_path, blob_dir)
        durations_by_index: dict[int, list[float]] = {idx: [] for idx in range(len(specs))}
        rows_by_index: dict[int, list[float]] = {idx: [] for idx in range(len(specs))}
        bytes_by_index: dict[int, list[float]] = {idx: [] for idx in range(len(specs))}
        throughputs_by_index: dict[int, list[float]] = {idx: [] for idx in range(len(specs))}
        errors_by_index: dict[int, list[str]] = {idx: [] for idx in range(len(specs))}
        extras_by_index: dict[int, list[dict[str, Any]]] = {idx: [] for idx in range(len(specs))}
        timeout_by_index: dict[int, int] = {idx: 0 for idx in range(len(specs))}

        def run_sample(index: int) -> tuple[int, float, OperationOutcome]:
            spec = specs[index]
            started = time.perf_counter_ns()
            outcome = query_rows_from_database(db_path, spec.sql, spec.params)
            elapsed_ms = (time.perf_counter_ns() - started) / 1_000_000.0
            return index, elapsed_ms, outcome

        with ThreadPoolExecutor(max_workers=self.parallelism) as executor:
            warmup_futures = {}
            for index, spec in enumerate(specs):
                warmups = spec.warmups if spec.warmups is not None else self.args.warmups
                for _ in range(warmups):
                    warmup_futures[executor.submit(run_sample, index)] = index
            for future in as_completed(warmup_futures):
                index = warmup_futures[future]
                try:
                    future.result()
                except Exception as error:
                    errors_by_index[index].append(f"warmup: {error}")

            measured_futures = {}
            for index, spec in enumerate(specs):
                iterations = spec.iterations if spec.iterations is not None else self.args.iterations
                for _ in range(iterations):
                    measured_futures[executor.submit(run_sample, index)] = index

            for future in as_completed(measured_futures):
                index = measured_futures[future]
                try:
                    index, elapsed_ms, outcome = future.result()
                except Exception as error:
                    errors_by_index[index].append(str(error))
                    continue
                durations_by_index[index].append(elapsed_ms)
                rows_by_index[index].append(float(outcome.returned_rows))
                bytes_by_index[index].append(float(outcome.returned_bytes))
                if outcome.returned_bytes > 0 and elapsed_ms > 0:
                    throughputs_by_index[index].append(outcome.returned_bytes / (elapsed_ms / 1000.0))
                if outcome.extra:
                    extras_by_index[index].append(outcome.extra)
                if elapsed_ms > self.args.timeout_ms:
                    timeout_by_index[index] += 1

        after = storage_snapshot(conn, db_path, blob_dir)
        parallel_note = (
            f"Query samples were scheduled across {self.parallelism} independent read-only SQLite connections; "
            "wall-clock benchmark runtime is optimized for multi-core machines, while per-sample durations include concurrent read contention."
        )

        for index, spec in enumerate(specs):
            iterations = spec.iterations if spec.iterations is not None else self.args.iterations
            warmups = spec.warmups if spec.warmups is not None else self.args.warmups
            notes = f"{spec.notes} {parallel_note}" if spec.notes else parallel_note
            op = {
                "scale": scale,
                "database_rows": database_rows,
                "scenario": spec.scenario,
                "name": spec.name,
                "operation_type": spec.operation_type,
                "iterations": iterations,
                "warmups": warmups,
                "duration_ms": stats(durations_by_index[index]),
                "returned_rows": stats(rows_by_index[index]),
                "returned_bytes": stats(bytes_by_index[index]),
                "throughput_bytes_per_second": stats(throughputs_by_index[index]),
                "storage_before": before,
                "storage_after": after,
                "storage_delta": {
                    key: after.get(key) - before.get(key)
                    for key in after
                    if isinstance(after.get(key), (int, float)) and isinstance(before.get(key), (int, float))
                },
                "query_plan": plans[index].__dict__,
                "timeout_count": timeout_by_index[index],
                "errors": errors_by_index[index],
                "sample_extras": extras_by_index[index][:5],
                "notes": notes,
            }
            self.operations.append(op)
            self.append_operation_checkpoint(op)

    def run_startup_scenarios(self, scale: str, rows: int, db_path: Path, blob_dir: Path) -> None:
        def startup_open_writer_first_read() -> OperationOutcome:
            conn, _ = open_database(db_path, writer=True)
            try:
                version = conn.execute("PRAGMA user_version").fetchone()[0]
                quick = conn.execute("PRAGMA quick_check(1)").fetchone()[0]
                fetched = conn.execute(LIST_SELECT + " ORDER BY timestamp DESC, id DESC LIMIT 50").fetchall()
                return OperationOutcome(len(fetched), rows_size(fetched), {"user_version": version, "quick_check": quick})
            finally:
                conn.close()

        def startup_open_readonly_first_read() -> OperationOutcome:
            conn, _ = open_readonly_database(db_path)
            try:
                version = conn.execute("PRAGMA user_version").fetchone()[0]
                fetched = conn.execute(LIST_SELECT + " ORDER BY timestamp DESC, id DESC LIMIT 50").fetchall()
                return OperationOutcome(len(fetched), rows_size(fetched), {"user_version": version, "query_only": 1})
            finally:
                conn.close()

        self.record_operation(
            scale=scale,
            database_rows=rows,
            scenario="startup",
            name="open_writer_configure_quick_check_first_page",
            operation_type="startup",
            conn=None,
            db_path=db_path,
            blob_dir=blob_dir,
            func=startup_open_writer_first_read,
            iterations=max(3, min(self.args.iterations, 10)),
            warmups=1,
            notes="Open a fresh writer-capable connection, apply Deck writer PRAGMAs, read user_version, quick_check(1), and first list page.",
        )
        self.record_operation(
            scale=scale,
            database_rows=rows,
            scenario="startup",
            name="open_readonly_configure_first_page",
            operation_type="startup",
            conn=None,
            db_path=db_path,
            blob_dir=blob_dir,
            func=startup_open_readonly_first_read,
            iterations=max(3, min(self.args.iterations, 10)),
            warmups=1,
            notes="Open a fresh SQLite read-only connection with query_only enabled, then read user_version and first list page.",
        )

    def run_panel_scenarios(self, scale: str, rows: int, conn: sqlite3.Connection, db_path: Path, blob_dir: Path) -> None:
        first_page_sql = LIST_SELECT + " ORDER BY timestamp DESC, id DESC LIMIT ?"
        cursor_row = conn.execute(
            "SELECT timestamp, id FROM ClipboardHistory ORDER BY timestamp DESC, id DESC LIMIT 1 OFFSET 49"
        ).fetchone()
        cursor_ts, cursor_id = cursor_row if cursor_row else (0, 0)
        next_page_sql = LIST_SELECT + """
            WHERE (timestamp < ? OR (timestamp = ? AND id < ?))
            ORDER BY timestamp DESC, id DESC
            LIMIT ?
        """
        tail_sql = LIST_SELECT + " ORDER BY timestamp ASC, id ASC LIMIT ?"
        type_sql = LIST_SELECT + """
            WHERE item_type = ?
            ORDER BY timestamp DESC, id DESC
            LIMIT ?
        """
        full_row_sql = "SELECT * FROM ClipboardHistory WHERE item_type = 'image' ORDER BY timestamp DESC, id DESC LIMIT 1"

        self.record_query_operations(
            scale=scale,
            database_rows=rows,
            conn=conn,
            db_path=db_path,
            blob_dir=blob_dir,
            specs=[
                QueryOperationSpec("panel", "first_page_recent_history", "read", first_page_sql, (50,)),
                QueryOperationSpec("panel", "next_page_keyset", "read", next_page_sql, (cursor_ts, cursor_ts, cursor_id, 50)),
                QueryOperationSpec("panel", "tail_page_oldest_history", "read", tail_sql, (50,)),
                QueryOperationSpec("panel", "image_type_filtered_page", "read", type_sql, ("image", 50)),
                QueryOperationSpec(
                    "panel",
                    "single_full_image_row_fetch",
                    "read",
                    full_row_sql,
                    notes="Contrasts list-mode projection with a full row fetch for large image-like records.",
                ),
            ],
        )

    def run_search_scenarios(self, scale: str, rows: int, conn: sqlite3.Connection, db_path: Path, blob_dir: Path, schema_meta: dict[str, Any]) -> None:
        use_trigram = schema_meta.get("fts_tokenizer") == "trigram"
        filtered_fts_candidate_limit = 5_000
        fts_keyword_sql = """
            SELECT rowid
            FROM ClipboardHistory_fts
            WHERE ClipboardHistory_fts MATCH ?
            ORDER BY rowid DESC
            LIMIT ?
        """
        fts_filter_sql = """
            WITH fts_ids(rowid) AS (
                SELECT rowid
                FROM ClipboardHistory_fts
                WHERE ClipboardHistory_fts MATCH ?
                ORDER BY rowid DESC
                LIMIT ?
            )
            SELECT h.id
            FROM fts_ids
            JOIN ClipboardHistory h ON h.id = fts_ids.rowid
            WHERE h.is_encrypted = 0 AND h.item_type IN (?)
            ORDER BY h.timestamp DESC, h.id DESC
            LIMIT ?
        """
        app_filter_sql = """
            WITH fts_ids(rowid) AS (
                SELECT rowid
                FROM ClipboardHistory_fts
                WHERE ClipboardHistory_fts MATCH ?
                ORDER BY rowid DESC
                LIMIT ?
            )
            SELECT h.id
            FROM fts_ids
            JOIN ClipboardHistory h ON h.id = fts_ids.rowid
            WHERE h.is_encrypted = 0 AND h.app_name = ?
            ORDER BY h.timestamp DESC, h.id DESC
            LIMIT ?
        """
        max_ts = int(conn.execute("SELECT MAX(timestamp) FROM ClipboardHistory").fetchone()[0] or 0)
        min_date = max_ts - 14 * 24 * 60 * 60 * 1000
        date_filter_sql = """
            WITH fts_ids(rowid) AS (
                SELECT rowid
                FROM ClipboardHistory_fts
                WHERE ClipboardHistory_fts MATCH ?
                ORDER BY rowid DESC
                LIMIT ?
            )
            SELECT h.id
            FROM fts_ids
            JOIN ClipboardHistory h ON h.id = fts_ids.rowid
            WHERE h.is_encrypted = 0
              AND h.timestamp BETWEEN ? AND ?
            ORDER BY h.timestamp DESC, h.id DESC
            LIMIT ?
        """
        combo_sql = """
            WITH fts_ids(rowid) AS (
                SELECT rowid
                FROM ClipboardHistory_fts
                WHERE ClipboardHistory_fts MATCH ?
                ORDER BY rowid DESC
                LIMIT ?
            )
            SELECT h.id
            FROM fts_ids
            JOIN ClipboardHistory h ON h.id = fts_ids.rowid
            WHERE h.is_encrypted = 0
              AND h.item_type IN (?, ?)
              AND h.tag_id = ?
              AND h.timestamp BETWEEN ? AND ?
            ORDER BY h.timestamp DESC, h.id DESC
            LIMIT ?
        """
        like_sql = """
            SELECT id FROM ClipboardHistory
            WHERE (search_text LIKE ? ESCAPE '\\'
                OR app_name LIKE ? ESCAPE '\\'
                OR IFNULL(custom_title, '') LIKE ? ESCAPE '\\')
            ORDER BY timestamp DESC, id DESC
            LIMIT ?
        """
        regex_sql = """
            SELECT id FROM ClipboardHistory
            WHERE REGEXP(?, search_text)
            ORDER BY timestamp DESC, id DESC
            LIMIT ?
        """
        semantic_sql = """
            SELECT h.id, e.text_hash, length(e.embedding)
            FROM ClipboardHistory_embedding e
            JOIN ClipboardHistory h ON h.id = e.id
            WHERE e.text_hash NOT LIKE 'skip:%'
            ORDER BY h.timestamp DESC, h.id DESC
            LIMIT ?
        """

        keyword_query = build_fts_query("benchmark", use_trigram)
        cjk_query = build_fts_query("数据库性能", use_trigram)
        code_query = build_fts_query("deckBenchmarkInsert", use_trigram)
        if keyword_query is None or cjk_query is None or code_query is None:
            raise BenchmarkFailure("Internal benchmark FTS query unexpectedly became empty.")

        query_specs = [
            QueryOperationSpec("search", "fts_keyword_benchmark", "search", fts_keyword_sql, (keyword_query, 50)),
            QueryOperationSpec("search", "fts_cjk_trigram", "search", fts_keyword_sql, (cjk_query, 50)),
        ]
        short_cjk_query = build_fts_query("性能", use_trigram)
        if short_cjk_query is None:
            cjk_like = like_pattern("性能")
            query_specs.append(
                QueryOperationSpec(
                    "search",
                    "short_cjk_like_fallback",
                    "search",
                    like_sql,
                    (cjk_like, cjk_like, cjk_like, 50),
                    notes="Trigram FTS drops terms shorter than 3 characters; this operation intentionally routes the short CJK query through LIKE fallback.",
                )
            )
        else:
            query_specs.append(
                QueryOperationSpec(
                    "search",
                    "short_cjk_fts",
                    "search",
                    fts_keyword_sql,
                    (short_cjk_query, 50),
                    notes="Short CJK query remained valid because the active FTS tokenizer is not trigram.",
                )
            )
        query_specs.extend([
            QueryOperationSpec("search", "fts_type_filter_code", "search", fts_filter_sql, (code_query, 100, "code", 50)),
            QueryOperationSpec("search", "fts_app_filter_xcode", "search", app_filter_sql, (keyword_query, filtered_fts_candidate_limit, "Xcode", 50)),
            QueryOperationSpec("search", "fts_date_filter_recent", "search", date_filter_sql, (keyword_query, 50, min_date, max_ts, 50)),
            QueryOperationSpec(
                "search",
                "fts_multi_condition_combo",
                "search",
                combo_sql,
                (keyword_query, filtered_fts_candidate_limit, "text", "code", 1, min_date, max_ts, 50),
            ),
            QueryOperationSpec("search", "regex_code_search", "search", regex_sql, (r"func\s+deckBenchmarkInsert", 50)),
            QueryOperationSpec("search", "semantic_embedding_cache_join", "search", semantic_sql, (50,)),
        ])
        self.record_query_operations(
            scale=scale,
            database_rows=rows,
            conn=conn,
            db_path=db_path,
            blob_dir=blob_dir,
            specs=query_specs,
        )
        self.record_operation(
            scale=scale,
            database_rows=rows,
            scenario="search",
            name="fuzzy_fallback_scan",
            operation_type="search",
            conn=conn,
            db_path=db_path,
            blob_dir=blob_dir,
            func=lambda: self.fuzzy_fallback(conn, "dckbnchmrk", 50),
            plan_sql="SELECT id, timestamp, search_text, app_name, custom_title FROM ClipboardHistory ORDER BY timestamp DESC, id DESC LIMIT ?",
            plan_params=(500,),
            iterations=max(3, min(self.args.iterations, 10)),
        )

    def fuzzy_fallback(self, conn: sqlite3.Connection, query: str, limit: int) -> OperationOutcome:
        cursor: tuple[int, int] | None = None
        scanned = 0
        matches: list[tuple[int, int]] = []
        total_bytes = 0
        batch_size = 500
        while len(matches) < limit:
            if cursor:
                sql = """
                    SELECT id, timestamp, search_text, app_name, custom_title
                    FROM ClipboardHistory
                    WHERE timestamp < ? OR (timestamp = ? AND id < ?)
                    ORDER BY timestamp DESC, id DESC
                    LIMIT ?
                """
                params = (cursor[0], cursor[0], cursor[1], batch_size)
            else:
                sql = """
                    SELECT id, timestamp, search_text, app_name, custom_title
                    FROM ClipboardHistory
                    ORDER BY timestamp DESC, id DESC
                    LIMIT ?
                """
                params = (batch_size,)
            rows = conn.execute(sql, params).fetchall()
            if not rows:
                break
            scanned += len(rows)
            total_bytes += rows_size(rows)
            cursor = (int(rows[-1][1]), int(rows[-1][0]))
            for row in rows:
                text = " ".join(str(part or "") for part in row[2:5])
                score = simple_fuzzy_score(query, text)
                if score > 0:
                    matches.append((int(row[0]), score))
                    if len(matches) >= limit:
                        break
            if len(rows) < batch_size:
                break
        matches.sort(key=lambda item: item[1], reverse=True)
        return OperationOutcome(len(matches[:limit]), total_bytes, {"scanned_rows": scanned})

    def run_write_scenarios(self, scale: str, rows: int, source_conn: sqlite3.Connection, source_db: Path, source_blobs: Path) -> None:
        write_dir = self.work_root / scale / "write-scenarios"
        write_db = write_dir / "Deck-write.sqlite3"
        write_blobs = write_dir / "Blobs"
        conn = self.clone_database(source_conn, write_db)
        generator = DatasetGenerator(self.args.seed + 1000, "none", 0)
        base_ts = int(time.time() * 1000) + 10_000_000
        state = {"offset": rows + 1}
        cumulative_write_note = (
            "Warmups and measured samples run against the same cloned database and mutate it cumulatively; "
            "interpret this as sustained write-path throughput under growing state, not fixed initial-state latency."
        )

        def upsert_one() -> OperationOutcome:
            index = state["offset"]
            state["offset"] += 1
            row, _ = generator.make_row(index, base_ts, write_blobs)
            rowid = conn.execute(UPSERT_SQL, row).fetchone()[0]
            return OperationOutcome(1, 8, {"row_id": rowid})

        def upsert_batch() -> OperationOutcome:
            batch_rows = []
            for _ in range(DEFAULT_BATCH_SIZE):
                index = state["offset"]
                state["offset"] += 1
                row, _ = generator.make_row(index, base_ts, write_blobs)
                batch_rows.append(row)
            conn.execute("BEGIN")
            try:
                for row in batch_rows:
                    conn.execute(UPSERT_SQL, row).fetchone()
                conn.execute("COMMIT")
            except Exception:
                conn.execute("ROLLBACK")
                raise
            return OperationOutcome(DEFAULT_BATCH_SIZE, sum(value_size(v) for row in batch_rows for v in row))

        duplicate_indices = [i for i in range(min(rows, 500)) if i % 7 == 0] or [0]
        duplicate_state = {"pos": 0}
        duplicate_generator = DatasetGenerator(self.args.seed, "none", 0)

        def duplicate_upsert() -> OperationOutcome:
            source_index = duplicate_indices[duplicate_state["pos"] % len(duplicate_indices)]
            duplicate_state["pos"] += 1
            row, _ = duplicate_generator.make_row(source_index, base_ts + duplicate_state["pos"], write_blobs)
            row = list(row)
            row[10] = str(row[10]) + " updated duplicate upsert"
            rowid = conn.execute(UPSERT_SQL, tuple(row)).fetchone()[0]
            return OperationOutcome(1, 8, {"row_id": rowid})

        def external_blob_write() -> OperationOutcome:
            index = state["offset"]
            state["offset"] += 1
            blob_size = 512 * 1024
            write_blobs.mkdir(parents=True, exist_ok=True)
            path = write_blobs / f"measured-blob-{index}.bin"
            with path.open("wb") as handle:
                handle.write(deterministic_bytes(f"measured-blob-{index}", blob_size))
            row, _ = generator.make_row(index, base_ts, write_blobs)
            mutable = list(row)
            mutable[2] = "image"
            mutable[1] = "public.png"
            mutable[3] = b""
            mutable[4] = deterministic_bytes(f"measured-preview-{index}", 6 * 1024)
            mutable[10] = f"Measured external blob image benchmark row {index}"
            mutable[11] = blob_size
            mutable[13] = str(path)
            conn.execute(UPSERT_SQL, tuple(mutable)).fetchone()
            return OperationOutcome(1, blob_size + 6 * 1024)

        try:
            self.record_operation(
                scale=scale,
                database_rows=rows,
                scenario="write",
                name="single_mixed_upsert",
                operation_type="write",
                conn=conn,
                db_path=write_db,
                blob_dir=write_blobs,
                func=upsert_one,
                notes=cumulative_write_note,
            )
            self.record_operation(
                scale=scale,
                database_rows=rows,
                scenario="write",
                name="batch_mixed_upsert_transaction",
                operation_type="write",
                conn=conn,
                db_path=write_db,
                blob_dir=write_blobs,
                func=upsert_batch,
                iterations=max(3, min(self.args.iterations, 8)),
                notes=f"Each sample writes {DEFAULT_BATCH_SIZE} rows in one transaction. {cumulative_write_note}",
            )
            self.record_operation(
                scale=scale,
                database_rows=rows,
                scenario="write",
                name="duplicate_unique_id_upsert",
                operation_type="write",
                conn=conn,
                db_path=write_db,
                blob_dir=write_blobs,
                func=duplicate_upsert,
                notes="Repeatedly updates existing unique_id rows in the same cloned database. " + cumulative_write_note,
            )
            self.record_operation(
                scale=scale,
                database_rows=rows,
                scenario="write",
                name="external_blob_file_plus_sql",
                operation_type="write",
                conn=conn,
                db_path=write_db,
                blob_dir=write_blobs,
                func=external_blob_write,
                iterations=max(3, min(self.args.iterations, 8)),
                notes="Includes actual file write plus SQLite metadata UPSERT. " + cumulative_write_note,
            )
        finally:
            conn.close()

    def run_maintenance_scenarios(self, scale: str, rows: int, source_conn: sqlite3.Connection, source_db: Path, source_blobs: Path) -> None:
        iterations = max(1, self.args.maintenance_iterations)

        def measure_clone_operation(name: str, operation: Callable[[sqlite3.Connection, Path, Path], OperationOutcome], notes: str | None = None) -> None:
            db_path = self.work_root / scale / "maintenance" / name / "storage-proxy.sqlite3"
            blob_dir = db_path.parent / "Blobs"

            def func() -> OperationOutcome:
                remove_sqlite_files(db_path)
                if blob_dir.exists():
                    shutil.rmtree(blob_dir)
                conn = self.clone_database(source_conn, db_path)
                if source_blobs.exists():
                    shutil.copytree(source_blobs, blob_dir, dirs_exist_ok=True)
                try:
                    return operation(conn, db_path, blob_dir)
                finally:
                    conn.close()

            self.record_operation(
                scale=scale,
                database_rows=rows,
                scenario="maintenance",
                name=name,
                operation_type="maintenance",
                conn=None,
                db_path=db_path,
                blob_dir=blob_dir,
                func=func,
                iterations=iterations,
                warmups=0,
                notes=notes,
            )

        def batch_delete(conn: sqlite3.Connection, _: Path, __: Path) -> OperationOutcome:
            ids = [row[0] for row in conn.execute(
                "SELECT id FROM ClipboardHistory WHERE is_temporary = 1 ORDER BY timestamp ASC, id ASC LIMIT 1000"
            ).fetchall()]
            if not ids:
                return OperationOutcome(0, 0)
            placeholders = ",".join(["?"] * len(ids))
            conn.execute("BEGIN")
            conn.execute(f"DELETE FROM ClipboardHistory WHERE id IN ({placeholders})", ids)
            conn.execute("COMMIT")
            return OperationOutcome(len(ids), len(ids) * 8)

        def checkpoint(conn: sqlite3.Connection, db_path: Path, blob_dir: Path) -> OperationOutcome:
            generator = DatasetGenerator(self.args.seed + 2000, "none", 0)
            base_ts = int(time.time() * 1000) + 20_000_000
            conn.execute("BEGIN")
            for i in range(500):
                row, embedding = generator.make_row(rows + i + 1, base_ts, blob_dir)
                rowid = conn.execute(UPSERT_SQL, row).fetchone()[0]
                if embedding:
                    conn.execute(
                        "INSERT OR REPLACE INTO ClipboardHistory_embedding(id, text_hash, embedding) VALUES (?,?,?)",
                        (rowid, embedding[1], embedding[2]),
                    )
            conn.execute("COMMIT")
            wal_before = path_size(Path(str(db_path.resolve()) + "-wal"))
            result = conn.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchall()
            return OperationOutcome(len(result), 0, {"wal_bytes_before_checkpoint": wal_before, "checkpoint_result": result})

        def vacuum(conn: sqlite3.Connection, _: Path, __: Path) -> OperationOutcome:
            conn.execute("DELETE FROM ClipboardHistory WHERE id IN (SELECT id FROM ClipboardHistory ORDER BY timestamp ASC LIMIT 1000)")
            before = int(conn.execute("PRAGMA freelist_count").fetchone()[0])
            conn.execute("VACUUM")
            after = int(conn.execute("PRAGMA freelist_count").fetchone()[0])
            return OperationOutcome(1, 0, {"freelist_before": before, "freelist_after": after})

        def optimize(conn: sqlite3.Connection, _: Path, __: Path) -> OperationOutcome:
            rows = conn.execute("PRAGMA optimize").fetchall()
            return OperationOutcome(len(rows), rows_size(rows))

        def quick_check(conn: sqlite3.Connection, _: Path, __: Path) -> OperationOutcome:
            rows = conn.execute("PRAGMA quick_check").fetchall()
            return OperationOutcome(len(rows), rows_size(rows), {"result": rows[0][0] if rows else None})

        def blob_reference_scan(conn: sqlite3.Connection, _: Path, __: Path) -> OperationOutcome:
            rows = conn.execute(
                "SELECT id, blob_path FROM ClipboardHistory WHERE blob_path IS NOT NULL ORDER BY id ASC"
            ).fetchall()
            missing = 0
            for _, path in rows:
                if path and not Path(path).exists():
                    missing += 1
            return OperationOutcome(len(rows), rows_size(rows), {"missing_blob_paths": missing})

        measure_clone_operation("batch_delete_temporary_rows", batch_delete)
        measure_clone_operation("wal_checkpoint_truncate_after_writes", checkpoint)
        measure_clone_operation("vacuum_after_delete", vacuum)
        measure_clone_operation("pragma_optimize", optimize)
        measure_clone_operation("quick_check_full", quick_check)
        measure_clone_operation("external_blob_reference_scan", blob_reference_scan)

    def clone_database(self, source_conn: sqlite3.Connection, dest_path: Path) -> sqlite3.Connection:
        dest_path.parent.mkdir(parents=True, exist_ok=True)
        if dest_path.exists():
            dest_path.unlink()
        dest_conn, _ = open_database(dest_path, writer=True)
        source_conn.backup(dest_conn)
        return dest_conn


def write_operations_csv(result: dict[str, Any], path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fields = [
        "run_id",
        "git_commit",
        "app_version",
        "scale",
        "database_rows",
        "scenario",
        "name",
        "operation_type",
        "sample_count",
        "mean_ms",
        "p50_ms",
        "p95_ms",
        "p99_ms",
        "min_ms",
        "max_ms",
        "stddev_ms",
        "returned_rows_p50",
        "returned_bytes_p50",
        "throughput_bytes_per_second_p50",
        "db_bytes",
        "wal_bytes",
        "blob_logical_bytes",
        "page_count",
        "freelist_bytes",
        "uses_index",
        "full_scan",
        "uses_temp_btree",
        "timeout_count",
        "error_count",
    ]
    with path.open("w", newline="", encoding="utf-8") as handle:
        writer = csv.DictWriter(handle, fieldnames=fields)
        writer.writeheader()
        for op in result.get("operations", []):
            duration = op.get("duration_ms") or {}
            storage = op.get("storage_after") or {}
            plan = op.get("query_plan") or {}
            writer.writerow(
                {
                    "run_id": result.get("run_id"),
                    "git_commit": ((result.get("environment") or {}).get("git") or {}).get("commit"),
                    "app_version": ((result.get("environment") or {}).get("app") or {}).get("version"),
                    "scale": op.get("scale"),
                    "database_rows": op.get("database_rows"),
                    "scenario": op.get("scenario"),
                    "name": op.get("name"),
                    "operation_type": op.get("operation_type"),
                    "sample_count": duration.get("sample_count"),
                    "mean_ms": duration.get("mean"),
                    "p50_ms": duration.get("p50"),
                    "p95_ms": duration.get("p95"),
                    "p99_ms": duration.get("p99"),
                    "min_ms": duration.get("min"),
                    "max_ms": duration.get("max"),
                    "stddev_ms": duration.get("stddev"),
                    "returned_rows_p50": (op.get("returned_rows") or {}).get("p50"),
                    "returned_bytes_p50": (op.get("returned_bytes") or {}).get("p50"),
                    "throughput_bytes_per_second_p50": (op.get("throughput_bytes_per_second") or {}).get("p50"),
                    "db_bytes": storage.get("db_bytes"),
                    "wal_bytes": storage.get("wal_bytes"),
                    "blob_logical_bytes": storage.get("blob_logical_bytes"),
                    "page_count": storage.get("page_count"),
                    "freelist_bytes": storage.get("freelist_bytes"),
                    "uses_index": plan.get("uses_index"),
                    "full_scan": plan.get("full_scan"),
                    "uses_temp_btree": plan.get("uses_temp_btree"),
                    "timeout_count": op.get("timeout_count"),
                    "error_count": len(op.get("errors") or []),
                }
            )


def load_result(path: Path) -> dict[str, Any]:
    with path.open("r", encoding="utf-8") as handle:
        return json.load(handle)


def op_key(op: dict[str, Any]) -> tuple[str, str, str]:
    return str(op.get("scale")), str(op.get("scenario")), str(op.get("name"))


def compare_results(args: argparse.Namespace) -> int:
    baseline = load_result(Path(args.baseline))
    candidate = load_result(Path(args.candidate))
    base_ops = {op_key(op): op for op in baseline.get("operations", [])}
    cand_ops = {op_key(op): op for op in candidate.get("operations", [])}
    regressions: list[dict[str, Any]] = []
    improvements: list[dict[str, Any]] = []
    warnings: list[dict[str, Any]] = []

    for key, cand in sorted(cand_ops.items()):
        base = base_ops.get(key)
        if not base:
            warnings.append({"key": key, "type": "missing_baseline"})
            continue
        for metric in ("mean", "p95", "p99"):
            base_value = (base.get("duration_ms") or {}).get(metric)
            cand_value = (cand.get("duration_ms") or {}).get(metric)
            if base_value in (None, 0) or cand_value is None:
                continue
            delta = cand_value - base_value
            ratio = delta / base_value
            item = {
                "key": key,
                "metric": f"duration_ms.{metric}",
                "baseline": base_value,
                "candidate": cand_value,
                "delta": delta,
                "ratio": ratio,
            }
            if ratio > args.duration_threshold and delta > args.absolute_ms:
                regressions.append(item)
            elif ratio < -args.improvement_threshold and abs(delta) > args.absolute_ms:
                improvements.append(item)

        for metric in ("db_bytes", "wal_bytes", "blob_logical_bytes", "total_logical_bytes"):
            base_value = (base.get("storage_after") or {}).get(metric)
            cand_value = (cand.get("storage_after") or {}).get(metric)
            if base_value in (None, 0) or cand_value is None:
                continue
            delta = cand_value - base_value
            ratio = delta / base_value
            if ratio > args.storage_threshold:
                regressions.append(
                    {
                        "key": key,
                        "metric": f"storage_after.{metric}",
                        "baseline": base_value,
                        "candidate": cand_value,
                        "delta": delta,
                        "ratio": ratio,
                    }
                )

        base_plan = base.get("query_plan") or {}
        cand_plan = cand.get("query_plan") or {}
        if base_plan and cand_plan:
            if not base_plan.get("full_scan") and cand_plan.get("full_scan"):
                regressions.append({"key": key, "metric": "query_plan.full_scan", "baseline": False, "candidate": True})
            if not base_plan.get("uses_temp_btree") and cand_plan.get("uses_temp_btree"):
                regressions.append({"key": key, "metric": "query_plan.uses_temp_btree", "baseline": False, "candidate": True})
            if base_plan.get("uses_index") and not cand_plan.get("uses_index"):
                warnings.append({"key": key, "metric": "query_plan.uses_index", "baseline": True, "candidate": False})

    report = {
        "baseline": str(args.baseline),
        "candidate": str(args.candidate),
        "summary": {
            "regression_count": len(regressions),
            "improvement_count": len(improvements),
            "warning_count": len(warnings),
        },
        "regressions": regressions,
        "improvements": improvements,
        "warnings": warnings,
    }
    if args.output:
        Path(args.output).write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")

    print(json.dumps(report["summary"], ensure_ascii=False, indent=2))
    for item in regressions[:20]:
        print(f"REGRESSION {item['key']} {item['metric']}: {item.get('baseline')} -> {item.get('candidate')} ({item.get('ratio', 0):+.1%})")
    for item in improvements[:10]:
        print(f"IMPROVEMENT {item['key']} {item['metric']}: {item.get('baseline')} -> {item.get('candidate')} ({item.get('ratio', 0):+.1%})")
    for item in warnings[:10]:
        print(f"WARNING {item}")

    return 2 if args.fail_on_regression and regressions else 0


def trend_results(args: argparse.Namespace) -> int:
    input_paths: list[Path] = []
    for pattern in args.inputs:
        matches = glob.glob(pattern)
        input_paths.extend(Path(match) for match in matches)
    input_paths = sorted(set(input_paths))
    if not input_paths:
        raise BenchmarkFailure("No input result files matched.")

    rows: list[dict[str, Any]] = []
    for path in input_paths:
        result = load_result(path)
        env = result.get("environment") or {}
        for op in result.get("operations", []):
            if args.scale and op.get("scale") != args.scale:
                continue
            if args.scenario and op.get("scenario") != args.scenario:
                continue
            duration = op.get("duration_ms") or {}
            storage = op.get("storage_after") or {}
            plan = op.get("query_plan") or {}
            rows.append(
                {
                    "source_file": str(path),
                    "run_id": result.get("run_id"),
                    "started_at": result.get("started_at"),
                    "git_commit": ((env.get("git") or {}).get("commit")),
                    "git_branch": ((env.get("git") or {}).get("branch")),
                    "git_dirty": ((env.get("git") or {}).get("dirty")),
                    "app_version": ((env.get("app") or {}).get("version")),
                    "scale": op.get("scale"),
                    "database_rows": op.get("database_rows"),
                    "scenario": op.get("scenario"),
                    "name": op.get("name"),
                    "operation_type": op.get("operation_type"),
                    "mean_ms": duration.get("mean"),
                    "p50_ms": duration.get("p50"),
                    "p95_ms": duration.get("p95"),
                    "p99_ms": duration.get("p99"),
                    "throughput_bytes_per_second_p50": (op.get("throughput_bytes_per_second") or {}).get("p50"),
                    "db_bytes": storage.get("db_bytes"),
                    "wal_bytes": storage.get("wal_bytes"),
                    "blob_logical_bytes": storage.get("blob_logical_bytes"),
                    "total_logical_bytes": storage.get("total_logical_bytes"),
                    "page_count": storage.get("page_count"),
                    "freelist_bytes": storage.get("freelist_bytes"),
                    "uses_index": plan.get("uses_index"),
                    "full_scan": plan.get("full_scan"),
                    "uses_temp_btree": plan.get("uses_temp_btree"),
                    "timeout_count": op.get("timeout_count"),
                    "error_count": len(op.get("errors") or []),
                }
            )

    if not rows:
        raise BenchmarkFailure("No operations matched the requested filters.")

    output = Path(args.output_csv)
    output.parent.mkdir(parents=True, exist_ok=True)
    with output.open("w", newline="", encoding="utf-8") as handle:
        writer = csv.DictWriter(handle, fieldnames=list(rows[0].keys()))
        writer.writeheader()
        writer.writerows(rows)
    print(f"Wrote trend CSV: {output}")
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Deck SQLite performance benchmark and analysis tool.")
    subparsers = parser.add_subparsers(dest="command", required=True)

    run_parser = subparsers.add_parser("run", help="Run SQLite benchmarks.")
    run_parser.add_argument("--scale", action="append", default=None, help="Scale name. Repeatable. Defaults to smoke.")
    run_parser.add_argument("--rows", type=int, help="Override row count for a custom scale.")
    run_parser.add_argument("--iterations", type=int, default=DEFAULT_ITERATIONS)
    run_parser.add_argument("--warmups", type=int, default=DEFAULT_WARMUPS)
    run_parser.add_argument("--maintenance-iterations", type=int, default=3)
    run_parser.add_argument("--timeout-ms", type=float, default=DEFAULT_TIMEOUT_MS)
    run_parser.add_argument("--seed", type=int, default=DEFAULT_SEED)
    run_parser.add_argument("--output-dir", default=str(REPO_ROOT / ".benchmarks/sqlite/results"))
    run_parser.add_argument("--work-dir", default=str(REPO_ROOT / ".benchmarks/sqlite/work"))
    run_parser.add_argument("--keep-work", action="store_true", help="Keep generated benchmark databases.")
    run_parser.add_argument("--resume", help="Resume a run id from --work-dir using run-state.json and operations.jsonl checkpoints.")
    run_parser.add_argument("--build-config", default="ExternalBenchmark")
    run_parser.add_argument("--blob-mode", choices=["none", "sparse", "materialized"], default="sparse")
    run_parser.add_argument("--max-materialized-blobs", type=int, default=512)
    run_parser.add_argument(
        "--parallelism",
        default="auto",
        help="Number of read-only workers for panel/search SQL samples. Use 'auto' for os.cpu_count(), or 1 for isolated sequential sampling.",
    )

    compare_parser = subparsers.add_parser("compare", help="Compare a candidate result against a baseline.")
    compare_parser.add_argument("baseline")
    compare_parser.add_argument("candidate")
    compare_parser.add_argument("--duration-threshold", type=float, default=0.20)
    compare_parser.add_argument("--storage-threshold", type=float, default=0.15)
    compare_parser.add_argument("--improvement-threshold", type=float, default=0.15)
    compare_parser.add_argument("--absolute-ms", type=float, default=5.0)
    compare_parser.add_argument("--fail-on-regression", action="store_true")
    compare_parser.add_argument("--output")

    trend_parser = subparsers.add_parser("trend", help="Export benchmark JSON files into a trend CSV.")
    trend_parser.add_argument("inputs", nargs="+", help="Result JSON file paths or glob patterns.")
    trend_parser.add_argument("--output-csv", default=str(REPO_ROOT / ".benchmarks/sqlite/trends/deck_sqlite_trend.csv"))
    trend_parser.add_argument("--scale")
    trend_parser.add_argument("--scenario")

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    if args.command == "run":
        if args.scale is None:
            args.scale = ["smoke"]
        runner = BenchmarkRunner(args)
        runner.run()
        return 0
    if args.command == "compare":
        return compare_results(args)
    if args.command == "trend":
        return trend_results(args)
    parser.print_help()
    return 1


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except BenchmarkFailure as error:
        print(f"error: {error}", file=sys.stderr)
        raise SystemExit(1)
