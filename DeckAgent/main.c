// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#include "deck_agent.h"

#include <malloc/malloc.h>
#include <pthread/qos.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static deck_agent_t g_agent;

static void deck_print_usage(const char *prog) {
    fprintf(stderr,
            "Usage: %s [options]\n"
            "  --db <path>           SQLite database path (required unless --self-test)\n"
            "  --socket <path>       Unix domain control socket path (mode 0600)\n"
            "  --pasteboard <name>   Pasteboard name (default: Apple CFPasteboard general)\n"
            "  --ui-app <path>       Path to Deck.app/Contents/MacOS/Deck binary for hotkey spawn\n"
            "  --hotkey <mode>       none (default, 1.6 MiB) | tap | carbon\n"
            "  --hotkey-code <u32>   Virtual keycode (default: 9 = V)\n"
            "  --hotkey-mods <u32>   Bitmask: 1=Cmd 2=Shift 4=Opt 8=Ctrl (default: 3 = Cmd+Shift)\n"
            "  --start-leased-to <pid> <gen>  Start with lease held by live DeckUI PID until RELEASE_LEASE\n"
            "  --self-test           Run built-in SQLite WAL + ProcessSplitHandover self-tests\n"
            "  --verbose             Print diagnostic events to stderr\n",
            prog);
}

static int deck_run_self_test(void) {
    char db_path[128];
    snprintf(db_path, sizeof(db_path), "/tmp/deck_agent_selftest_%d.sqlite3", (int)getpid());
    unlink(db_path);

    deck_agent_t test_agent;
    memset(&test_agent, 0, sizeof(test_agent));
    test_agent.cfg.db_path = db_path;
    test_agent.listen_fd = -1;

    if (!deck_store_open(&test_agent)) {
        fprintf(stderr, "SELF_TEST_FAIL: deck_store_open failed\n");
        return 1;
    }

    // 1. Privacy / exclusion flavor checks (including case-insensitive matches).
    if (!deck_pboard_is_excluded_flavor("org.nspasteboard.ConcealedType") ||
        !deck_pboard_is_excluded_flavor("org.nspasteboard.concealedtype") ||
        !deck_pboard_is_excluded_flavor("org.nspasteboard.TransientType") ||
        !deck_pboard_is_excluded_flavor("com.vendor.PasswordManager") ||
        !deck_pboard_is_excluded_flavor("com.deck.source") ||
        !deck_pboard_is_excluded_flavor("com.apple.is-remote-clipboard") ||
        deck_pboard_is_excluded_flavor("public.utf8-plain-text")) {
        fprintf(stderr, "SELF_TEST_FAIL: privacy flavor classification mismatch\n");
        deck_store_close(&test_agent);
        unlink(db_path);
        return 1;
    }

    // 2. Atomic clip + watermark WAL commit and crash-recovery watermark check.
    const char *sample = "DeckAgent pure-C WAL test";
    if (!deck_store_commit_clip(
            test_agent.db,
            10,
            "public.utf8-plain-text",
            "text",
            (const uint8_t *)sample,
            strlen(sample),
            sample,
            strlen(sample),
            (int64_t)strlen(sample))) {
        fprintf(stderr, "SELF_TEST_FAIL: deck_store_commit_clip failed\n");
        deck_store_close(&test_agent);
        unlink(db_path);
        return 1;
    }
    if (deck_store_read_committed_gen(test_agent.db) != 10) {
        fprintf(stderr, "SELF_TEST_FAIL: expected committed_gen=10\n");
        deck_store_close(&test_agent);
        unlink(db_path);
        return 1;
    }

    // 3. Monotonic watermark (simulating UI commits advancing past stale handoffGen=10 to 14).
    if (!deck_store_advance_committed_gen(test_agent.db, 14) ||
        !deck_store_advance_committed_gen(test_agent.db, 12) ||
        deck_store_read_committed_gen(test_agent.db) != 14) {
        fprintf(stderr, "SELF_TEST_FAIL: monotonic dbCommittedGen invariant failed\n");
        deck_store_close(&test_agent);
        unlink(db_path);
        return 1;
    }

    // Verify ClipboardHistory row was durably written with exact 64-char SHA-256 unique_id.
    sqlite3_stmt *stmt = NULL;
    int rows = 0;
    size_t uid_len = 0;
    if (sqlite3_prepare_v2(test_agent.db, "SELECT unique_id, item_type, search_text FROM ClipboardHistory;", -1, &stmt, NULL) == SQLITE_OK) {
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            rows++;
            const char *uid = (const char *)sqlite3_column_text(stmt, 0);
            uid_len = uid ? strlen(uid) : 0;
        }
        sqlite3_finalize(stmt);
    }
    deck_store_close(&test_agent);
    unlink(db_path);

    char wal_path[144], shm_path[144];
    snprintf(wal_path, sizeof(wal_path), "%s-wal", db_path);
    snprintf(shm_path, sizeof(shm_path), "%s-shm", db_path);
    unlink(wal_path);
    unlink(shm_path);

    if (rows != 1 || uid_len != 64) {
        fprintf(stderr, "SELF_TEST_FAIL: expected 1 row with 64-char sha256 unique_id (got rows=%d uid_len=%zu)\n",
                rows, uid_len);
        return 1;
    }

    printf("DECK_AGENT_SELF_TEST_OK\n");
    return 0;
}

static void deck_install_shutdown_signal(int sig) {
    signal(sig, SIG_IGN);
    dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, (uintptr_t)sig, 0, g_agent.queue);
    if (!src) {
        return;
    }
    dispatch_source_set_event_handler(src, ^{
        deck_pboard_suspend(&g_agent);
        deck_hotkey_stop(&g_agent);
        deck_handover_stop_server(&g_agent);
        deck_store_close(&g_agent);
        exit(0);
    });
    dispatch_resume(src);
}

int main(int argc, char **argv) {
    memset(&g_agent, 0, sizeof(g_agent));
    g_agent.listen_fd = -1;
    g_agent.owner = DECK_OWNER_AGENT;
    g_agent.hotkey_owner = DECK_HK_OWNER_AGENT;
    g_agent.ui_state = DECK_UI_EXITED;
    g_agent.cfg.hotkey_mode = DECK_HOTKEY_NONE;
    g_agent.cfg.hotkey_keycode = 9u;    // kVK_ANSI_V
    g_agent.cfg.hotkey_modifiers = 3u;  // Cmd+Shift

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--db") == 0 && i + 1 < argc) {
            g_agent.cfg.db_path = argv[++i];
        } else if (strcmp(argv[i], "--socket") == 0 && i + 1 < argc) {
            g_agent.cfg.socket_path = argv[++i];
        } else if (strcmp(argv[i], "--pasteboard") == 0 && i + 1 < argc) {
            g_agent.cfg.pasteboard_name = argv[++i];
        } else if (strcmp(argv[i], "--ui-app") == 0 && i + 1 < argc) {
            g_agent.cfg.ui_app_path = argv[++i];
        } else if (strcmp(argv[i], "--hotkey") == 0 && i + 1 < argc) {
            const char *mode = argv[++i];
            if (strcmp(mode, "none") == 0) {
                g_agent.cfg.hotkey_mode = DECK_HOTKEY_NONE;
            } else if (strcmp(mode, "tap") == 0) {
                g_agent.cfg.hotkey_mode = DECK_HOTKEY_TAP;
            } else if (strcmp(mode, "carbon") == 0) {
                g_agent.cfg.hotkey_mode = DECK_HOTKEY_CARBON;
            } else {
                deck_print_usage(argv[0]);
                return 2;
            }
        } else if (strcmp(argv[i], "--hotkey-code") == 0 && i + 1 < argc) {
            g_agent.cfg.hotkey_keycode = (uint32_t)strtoul(argv[++i], NULL, 10);
        } else if (strcmp(argv[i], "--hotkey-mods") == 0 && i + 1 < argc) {
            g_agent.cfg.hotkey_modifiers = (uint32_t)strtoul(argv[++i], NULL, 10);
        } else if (strcmp(argv[i], "--start-leased-to") == 0 && i + 2 < argc) {
            g_agent.cfg.initial_ui_pid = (pid_t)strtol(argv[++i], NULL, 10);
            g_agent.cfg.initial_gen = (uint64_t)strtoull(argv[++i], NULL, 10);
        } else if (strcmp(argv[i], "--self-test") == 0) {
            g_agent.cfg.self_test = true;
        } else if (strcmp(argv[i], "--verbose") == 0) {
            g_agent.cfg.verbose = true;
        } else if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            deck_print_usage(argv[0]);
            return 0;
        } else {
            deck_print_usage(argv[0]);
            return 2;
        }
    }

    if (g_agent.cfg.self_test) {
        return deck_run_self_test();
    }

    if (!g_agent.cfg.db_path || g_agent.cfg.db_path[0] == '\0') {
        deck_print_usage(argv[0]);
        return 2;
    }

    // Main thread sleeps at Background QoS; event queue runs User-Initiated so hotkey/copy latency stays <15ms.
    pthread_set_qos_class_self_np(QOS_CLASS_BACKGROUND, 0);
    signal(SIGPIPE, SIG_IGN);

    dispatch_queue_attr_t qa = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0);
    g_agent.queue = dispatch_queue_create("com.deck.agent.core", qa);

    if (!deck_store_open(&g_agent)) {
        fprintf(stderr, "DECK_AGENT_ERR failed_open_db path=%s\n", g_agent.cfg.db_path);
        return 1;
    }

    dispatch_sync(g_agent.queue, ^{
        bool pb_ok = false;
        if (g_agent.cfg.initial_ui_pid > 0) {
            // Start leased to live DeckUI with zero dual-recorder overlap (SingleActiveRecorder).
            // DeckUI completes handoff by sending RELEASE_LEASE <gen>, or crash-watch reclaims if UI dies.
            deck_handover_init_leased(&g_agent, g_agent.cfg.initial_ui_pid, g_agent.cfg.initial_gen);
        } else {
            pb_ok = deck_pboard_start(&g_agent);
            // Align initial tracked generation with current pasteboard so pre-launch items are not re-captured.
            uint64_t db_gen = deck_store_read_committed_gen(g_agent.db);
            if (g_agent.pb_generation > db_gen) {
                g_agent.agent_tracked = g_agent.pb_generation;
                deck_store_advance_committed_gen(g_agent.db, g_agent.pb_generation);
            } else {
                g_agent.agent_tracked = db_gen;
            }
        }

        if (!deck_handover_start_server(&g_agent)) {
            fprintf(stderr, "DECK_AGENT_ERR failed_socket path=%s\n",
                    g_agent.cfg.socket_path ? g_agent.cfg.socket_path : "<none>");
            exit(1);
        }

        bool hk_ok = deck_hotkey_start(&g_agent);
        if (g_agent.owner != DECK_OWNER_AGENT) {
            deck_hotkey_set_enabled(&g_agent, false);
        }
        deck_install_shutdown_signal(SIGTERM);
        deck_install_shutdown_signal(SIGINT);

        malloc_zone_pressure_relief(NULL, 0);
        printf("DECK_AGENT_READY pid=%d pb_xpc=%d hk_ok=%d tracked=%llu owner=%s\n",
               (int)getpid(),
               pb_ok ? 1 : 0,
               hk_ok ? 1 : 0,
               (unsigned long long)g_agent.agent_tracked,
               deck_owner_name(g_agent.owner));
        fflush(stdout);
    });

    // True zero-timer event-driven idle sleep via libdispatch.
    dispatch_main();
    return 0;
}
