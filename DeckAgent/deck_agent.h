// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#ifndef DECK_AGENT_H
#define DECK_AGENT_H

#include <dispatch/dispatch.h>
#include <sqlite3.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>
#include <xpc/xpc.h>

// Ownership and lifecycle state machine matching verification/tla/ProcessSplitHandover.tla.
typedef enum {
    DECK_OWNER_AGENT = 0,
    DECK_OWNER_UI = 1,
    DECK_OWNER_NONE = 2,
} deck_owner_t;

typedef enum {
    DECK_HK_OWNER_AGENT = 0,
    DECK_HK_OWNER_UI = 1,
} deck_hotkey_owner_t;

typedef enum {
    DECK_UI_EXITED = 0,
    DECK_UI_SPAWNING = 1,
    DECK_UI_RUNNING = 2,
    DECK_UI_HANDING_BACK = 3,
} deck_ui_state_t;

typedef enum {
    DECK_HOTKEY_NONE = 0,
    DECK_HOTKEY_TAP = 1,
    DECK_HOTKEY_CARBON = 2,
} deck_hotkey_mode_t;

typedef struct {
    const char *db_path;
    const char *socket_path;
    const char *pasteboard_name;
    const char *ui_app_path;
    deck_hotkey_mode_t hotkey_mode;
    uint32_t hotkey_keycode;    // Default: 9 (kVK_ANSI_V)
    uint32_t hotkey_modifiers;  // Bitmask: 1=Cmd, 2=Shift, 4=Option, 8=Ctrl
    pid_t initial_ui_pid;       // If > 0, start leased to this live DeckUI PID (zero dual-recorder window)
    uint64_t initial_gen;
    bool self_test;
    bool verbose;
} deck_agent_config_t;

typedef struct deck_hotkey_ctx deck_hotkey_ctx_t;

typedef struct {
    deck_agent_config_t cfg;
    dispatch_queue_t queue;

    // Protocol state variables (confined strictly to `queue`).
    deck_owner_t owner;
    deck_hotkey_owner_t hotkey_owner;
    deck_ui_state_t ui_state;
    pid_t ui_pid;
    uint64_t agent_tracked;
    uint64_t handoff_gen;
    uint64_t agent_in_flight;
    bool agent_xpc_healthy;
    bool agent_poll_armed;
    bool hotkey_pending;

    // Zero-CF XPC push state for com.apple.pasteboard.1.
    xpc_connection_t pb_conn;
    xpc_object_t pb_uuid;
    uint64_t pb_generation;
    uint64_t pb_change;
    bool reconcile_scheduled;
    dispatch_source_t poll_timer;

    // Unix domain control socket and UI process monitoring.
    int listen_fd;
    dispatch_source_t listen_src;
    dispatch_source_t proc_src;
    dispatch_source_t spawn_timeout;

    // Minimal-footprint SQLite WAL writer connection.
    sqlite3 *db;

    // Optional dynamically-loaded global hotkey backend.
    deck_hotkey_ctx_t *hotkey_ctx;

    // Counters for diagnostics and verification.
    uint64_t captured_count;
    uint64_t skipped_privacy_count;
    uint64_t handovers_to_ui;
    uint64_t handbacks_from_ui;
    uint64_t crash_recoveries;
} deck_agent_t;

// store_sqlite.c
bool deck_store_open(deck_agent_t *agent);
void deck_store_close(deck_agent_t *agent);
uint64_t deck_store_read_committed_gen(sqlite3 *db);
bool deck_store_advance_committed_gen(sqlite3 *db, uint64_t gen);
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
);

// pboard_xpc.c
bool deck_pboard_start(deck_agent_t *agent);
void deck_pboard_suspend(deck_agent_t *agent);
void deck_pboard_reconcile_once(deck_agent_t *agent);
bool deck_pboard_is_excluded_flavor(const char *flavor);

// handover.c
bool deck_handover_start_server(deck_agent_t *agent);
void deck_handover_stop_server(deck_agent_t *agent);
void deck_handover_init_leased(deck_agent_t *agent, pid_t ui_pid, uint64_t initial_gen);
void deck_handover_on_hotkey(deck_agent_t *agent);
void deck_handover_format_status(deck_agent_t *agent, char *buf, size_t buf_size);

// hotkey.c
bool deck_hotkey_start(deck_agent_t *agent);
void deck_hotkey_set_enabled(deck_agent_t *agent, bool enabled);
void deck_hotkey_stop(deck_agent_t *agent);

// String helpers for status formatting.
const char *deck_owner_name(deck_owner_t owner);
const char *deck_hotkey_owner_name(deck_hotkey_owner_t owner);
const char *deck_ui_state_name(deck_ui_state_t state);

#endif // DECK_AGENT_H
