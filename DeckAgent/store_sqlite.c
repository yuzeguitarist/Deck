// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#include "deck_agent.h"

#include <CommonCrypto/CommonDigest.h>
#include <malloc/malloc.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static void deck_sha256_hex(const uint8_t *data, size_t len, char out_hex[65]) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data ? data : (const uint8_t *)"", (CC_LONG)len, digest);
    static const char hex[] = "0123456789abcdef";
    for (size_t i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        out_hex[i * 2] = hex[(digest[i] >> 4) & 0x0F];
        out_hex[i * 2 + 1] = hex[digest[i] & 0x0F];
    }
    out_hex[64] = '\0';
}

// Truncate UTF-8 text to at most `max_chars` Unicode scalar values (matching Deck's 250-char preview).
static size_t deck_utf8_prefix_bytes(const char *utf8, size_t len, size_t max_chars) {
    size_t i = 0;
    size_t chars = 0;
    while (i < len && chars < max_chars) {
        unsigned char c = (unsigned char)utf8[i];
        size_t step = 1;
        if ((c & 0x80) == 0x00) {
            step = 1;
        } else if ((c & 0xE0) == 0xC0) {
            step = 2;
        } else if ((c & 0xF0) == 0xE0) {
            step = 3;
        } else if ((c & 0xF8) == 0xF0) {
            step = 4;
        }
        if (i + step > len) {
            break;
        }
        i += step;
        chars++;
    }
    return i;
}

static bool deck_exec_sql(sqlite3 *db, const char *sql) {
    char *errmsg = NULL;
    int rc = sqlite3_exec(db, sql, NULL, NULL, &errmsg);
    if (errmsg) {
        sqlite3_free(errmsg);
    }
    return rc == SQLITE_OK;
}

bool deck_store_open(deck_agent_t *agent) {
    if (!agent || !agent->cfg.db_path) {
        return false;
    }
    if (agent->db) {
        return true;
    }

    sqlite3 *db = NULL;
    int flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX;
    if (sqlite3_open_v2(agent->cfg.db_path, &db, flags, NULL) != SQLITE_OK) {
        if (db) {
            sqlite3_close(db);
        }
        return false;
    }

    // Minimal dirty-memory SQLite profile: disable lookaside, cap page cache to 16 KiB, no mmap.
    sqlite3_db_config(db, SQLITE_DBCONFIG_LOOKASIDE, NULL, 0, 0);
    sqlite3_busy_timeout(db, 3000);

    static const char *init_sql =
        "PRAGMA journal_mode = WAL;"
        "PRAGMA synchronous = NORMAL;"
        "PRAGMA cache_size = -16;"
        "PRAGMA mmap_size = 0;"
        "PRAGMA temp_store = MEMORY;"
        "CREATE TABLE IF NOT EXISTS DeckAgentWatermark ("
        "    id INTEGER PRIMARY KEY CHECK (id = 1),"
        "    committed_gen INTEGER NOT NULL DEFAULT 0,"
        "    updated_at INTEGER NOT NULL DEFAULT 0"
        ");"
        "INSERT OR IGNORE INTO DeckAgentWatermark(id, committed_gen, updated_at) VALUES (1, 0, 0);"
        "CREATE TABLE IF NOT EXISTS ClipboardHistory ("
        "    id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "    unique_id TEXT NOT NULL DEFAULT '',"
        "    type TEXT NOT NULL,"
        "    item_type TEXT NOT NULL,"
        "    data BLOB NOT NULL,"
        "    preview_data BLOB,"
        "    timestamp INTEGER NOT NULL,"
        "    app_path TEXT NOT NULL DEFAULT '',"
        "    app_name TEXT NOT NULL DEFAULT '',"
        "    custom_title TEXT,"
        "    source_anchor TEXT,"
        "    search_text TEXT NOT NULL DEFAULT '',"
        "    content_length INTEGER NOT NULL DEFAULT 0,"
        "    tag_id INTEGER NOT NULL DEFAULT -1,"
        "    blob_path TEXT,"
        "    is_temporary INTEGER NOT NULL DEFAULT 0,"
        "    is_encrypted INTEGER NOT NULL DEFAULT 0,"
        "    received_from_lan INTEGER NOT NULL DEFAULT 0,"
        "    clipboard_representations BLOB"
        ");"
        "CREATE UNIQUE INDEX IF NOT EXISTS idx_clipboardhistory_unique_id "
        "    ON ClipboardHistory(unique_id) WHERE unique_id <> '';";

    if (!deck_exec_sql(db, init_sql)) {
        sqlite3_close(db);
        return false;
    }

    sqlite3_db_release_memory(db);
    agent->db = db;
    return true;
}

void deck_store_close(deck_agent_t *agent) {
    if (!agent || !agent->db) {
        return;
    }
    sqlite3_db_release_memory(agent->db);
    sqlite3_close(agent->db);
    agent->db = NULL;
}

uint64_t deck_store_read_committed_gen(sqlite3 *db) {
    if (!db) {
        return 0;
    }
    sqlite3_stmt *stmt = NULL;
    uint64_t gen = 0;
    if (sqlite3_prepare_v2(db, "SELECT committed_gen FROM DeckAgentWatermark WHERE id = 1;", -1, &stmt, NULL) == SQLITE_OK) {
        if (sqlite3_step(stmt) == SQLITE_ROW) {
            int64_t val = sqlite3_column_int64(stmt, 0);
            if (val > 0) {
                gen = (uint64_t)val;
            }
        }
        sqlite3_finalize(stmt);
    }
    sqlite3_db_release_memory(db);
    return gen;
}

bool deck_store_advance_committed_gen(sqlite3 *db, uint64_t gen) {
    if (!db) {
        return false;
    }
    sqlite3_stmt *stmt = NULL;
    const char *sql =
        "UPDATE DeckAgentWatermark "
        "SET committed_gen = CASE WHEN committed_gen < ?1 THEN ?1 ELSE committed_gen END, "
        "    updated_at = ?2 "
        "WHERE id = 1;";
    if (sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        return false;
    }
    sqlite3_bind_int64(stmt, 1, (sqlite3_int64)gen);
    sqlite3_bind_int64(stmt, 2, (sqlite3_int64)time(NULL));
    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    sqlite3_db_release_memory(db);
    return rc == SQLITE_DONE;
}

bool deck_store_commit_clip(
    sqlite3 *db,
    uint64_t generation,
    const char *pasteboard_type,
    const char *item_type,
    const uint8_t *data,
    size_t data_len,
    const char *search_text,
    size_t search_text_len,
    int64_t content_length
) {
    if (!db || !pasteboard_type || !item_type || !data || data_len == 0) {
        return false;
    }

    char unique_id[65];
    deck_sha256_hex(data, data_len, unique_id);
    int64_t now_ts = (int64_t)time(NULL);

    if (!deck_exec_sql(db, "BEGIN IMMEDIATE;")) {
        return false;
    }

    static const char *upsert_sql =
        "INSERT INTO ClipboardHistory ("
        "    unique_id, type, item_type, data, preview_data, timestamp,"
        "    app_path, app_name, custom_title, source_anchor, search_text,"
        "    content_length, tag_id, blob_path, is_temporary, is_encrypted,"
        "    received_from_lan, clipboard_representations"
        ") VALUES (?1, ?2, ?3, ?4, ?5, ?6, '', '', NULL, NULL, ?7, ?8, -1, NULL, 0, 0, 0, NULL)"
        " ON CONFLICT(unique_id) WHERE unique_id <> '' DO UPDATE SET"
        "    timestamp = excluded.timestamp,"
        "    type = excluded.type,"
        "    item_type = excluded.item_type,"
        "    data = excluded.data,"
        "    preview_data = excluded.preview_data,"
        "    search_text = excluded.search_text,"
        "    content_length = excluded.content_length;";

    sqlite3_stmt *stmt = NULL;
    bool ok = false;
    if (sqlite3_prepare_v2(db, upsert_sql, -1, &stmt, NULL) == SQLITE_OK) {
        sqlite3_bind_text(stmt, 1, unique_id, 64, SQLITE_STATIC);
        sqlite3_bind_text(stmt, 2, pasteboard_type, -1, SQLITE_STATIC);
        sqlite3_bind_text(stmt, 3, item_type, -1, SQLITE_STATIC);
        sqlite3_bind_blob64(stmt, 4, data, (sqlite3_uint64)data_len, SQLITE_STATIC);

        if (search_text && search_text_len > 0) {
            size_t preview_bytes = deck_utf8_prefix_bytes(search_text, search_text_len, 250);
            sqlite3_bind_blob64(stmt, 5, search_text, (sqlite3_uint64)preview_bytes, SQLITE_STATIC);
        } else {
            sqlite3_bind_null(stmt, 5);
        }

        sqlite3_bind_int64(stmt, 6, (sqlite3_int64)now_ts);
        if (search_text && search_text_len > 0) {
            sqlite3_bind_text64(stmt, 7, search_text, (sqlite3_uint64)search_text_len, SQLITE_STATIC, SQLITE_UTF8);
        } else {
            sqlite3_bind_text(stmt, 7, "", 0, SQLITE_STATIC);
        }
        sqlite3_bind_int64(stmt, 8, (sqlite3_int64)content_length);

        if (sqlite3_step(stmt) == SQLITE_DONE) {
            ok = true;
        }
        sqlite3_finalize(stmt);
    }

    if (ok) {
        sqlite3_stmt *wm = NULL;
        const char *wm_sql =
            "UPDATE DeckAgentWatermark "
            "SET committed_gen = CASE WHEN committed_gen < ?1 THEN ?1 ELSE committed_gen END, "
            "    updated_at = ?2 "
            "WHERE id = 1;";
        if (sqlite3_prepare_v2(db, wm_sql, -1, &wm, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(wm, 1, (sqlite3_int64)generation);
            sqlite3_bind_int64(wm, 2, (sqlite3_int64)now_ts);
            ok = (sqlite3_step(wm) == SQLITE_DONE);
            sqlite3_finalize(wm);
        } else {
            ok = false;
        }
    }

    if (ok) {
        ok = deck_exec_sql(db, "COMMIT;");
    }
    if (!ok) {
        deck_exec_sql(db, "ROLLBACK;");
    }

    // Reclaim SQLite scratch/page-cache pages immediately so steady idle stays at 1.6 MiB.
    sqlite3_db_release_memory(db);
    malloc_zone_pressure_relief(NULL, 0);
    return ok;
}
