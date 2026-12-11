// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#include "deck_agent.h"

#include <errno.h>
#include <fcntl.h>
#include <malloc/malloc.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/ucred.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

const char *deck_owner_name(deck_owner_t owner) {
    switch (owner) {
        case DECK_OWNER_AGENT: return "agent";
        case DECK_OWNER_UI: return "ui";
        case DECK_OWNER_NONE: return "none";
    }
    return "unknown";
}

const char *deck_hotkey_owner_name(deck_hotkey_owner_t owner) {
    switch (owner) {
        case DECK_HK_OWNER_AGENT: return "agent";
        case DECK_HK_OWNER_UI: return "ui";
    }
    return "unknown";
}

const char *deck_ui_state_name(deck_ui_state_t state) {
    switch (state) {
        case DECK_UI_EXITED: return "exited";
        case DECK_UI_SPAWNING: return "spawning";
        case DECK_UI_RUNNING: return "running";
        case DECK_UI_HANDING_BACK: return "handing_back";
    }
    return "unknown";
}

void deck_handover_format_status(deck_agent_t *agent, char *buf, size_t buf_size) {
    uint64_t db_gen = deck_store_read_committed_gen(agent->db);
    snprintf(
        buf,
        buf_size,
        "OK owner=%s hk=%s ui=%s ui_pid=%d tracked=%llu handoff=%llu db_gen=%llu "
        "xpc=%d poll=%d captured=%llu skipped=%llu handovers=%llu handbacks=%llu crashes=%llu\n",
        deck_owner_name(agent->owner),
        deck_hotkey_owner_name(agent->hotkey_owner),
        deck_ui_state_name(agent->ui_state),
        (int)agent->ui_pid,
        (unsigned long long)agent->agent_tracked,
        (unsigned long long)agent->handoff_gen,
        (unsigned long long)db_gen,
        agent->agent_xpc_healthy ? 1 : 0,
        agent->agent_poll_armed ? 1 : 0,
        (unsigned long long)agent->captured_count,
        (unsigned long long)agent->skipped_privacy_count,
        (unsigned long long)agent->handovers_to_ui,
        (unsigned long long)agent->handbacks_from_ui,
        (unsigned long long)agent->crash_recoveries
    );
}

static void deck_cancel_spawn_timeout(deck_agent_t *agent) {
    if (agent->spawn_timeout) {
        dispatch_source_cancel(agent->spawn_timeout);
        dispatch_release(agent->spawn_timeout);
        agent->spawn_timeout = NULL;
    }
}

static void deck_cancel_proc_watch(deck_agent_t *agent) {
    if (agent->proc_src) {
        dispatch_source_cancel(agent->proc_src);
        dispatch_release(agent->proc_src);
        agent->proc_src = NULL;
    }
}

// AgentRecoverFromUICrash (ProcessSplitHandover.tla):
// Reclaim capture and hotkey ownership strictly from SQLite WAL dbCommittedGen (never stale handoffGen).
static void deck_recover_from_ui_crash(deck_agent_t *agent, pid_t dead_pid) {
    deck_cancel_spawn_timeout(agent);
    deck_cancel_proc_watch(agent);

    if (dead_pid > 0) {
        int status = 0;
        (void)waitpid(dead_pid, &status, WNOHANG);
    }

    uint64_t db_gen = deck_store_read_committed_gen(agent->db);
    uint64_t resumed_gen = (agent->owner == DECK_OWNER_AGENT) ? agent->agent_tracked : db_gen;

    agent->ui_state = DECK_UI_EXITED;
    agent->ui_pid = 0;
    agent->owner = DECK_OWNER_AGENT;
    agent->hotkey_owner = DECK_HK_OWNER_AGENT;
    agent->agent_tracked = resumed_gen;
    agent->crash_recoveries++;

    deck_hotkey_set_enabled(agent, true);
    if (!agent->agent_xpc_healthy) {
        deck_pboard_start(agent);
    }
    // One-shot reconcile for any generation copied during the UI crash gap.
    deck_pboard_reconcile_once(agent);
    malloc_zone_pressure_relief(NULL, 0);

    if (agent->cfg.verbose) {
        fprintf(stderr, "[DeckAgent] recovered from UI exit pid=%d resumed_gen=%llu\n",
                (int)dead_pid, (unsigned long long)resumed_gen);
    }
}

static void deck_watch_ui_pid(deck_agent_t *agent, pid_t pid) {
    deck_cancel_proc_watch(agent);
    if (pid <= 0) {
        return;
    }

    dispatch_source_t src = dispatch_source_create(
        DISPATCH_SOURCE_TYPE_PROC,
        (uintptr_t)pid,
        DISPATCH_PROC_EXIT,
        agent->queue
    );
    if (!src) {
        // Process may already have exited before we could attach.
        if (kill(pid, 0) != 0 && errno == ESRCH) {
            deck_recover_from_ui_crash(agent, pid);
        }
        return;
    }

    dispatch_source_set_event_handler(src, ^{
        // Ignore exit if clean RELEASE_LEASE already completed handback for this PID.
        if (agent->ui_pid != pid) {
            int status = 0;
            (void)waitpid(pid, &status, WNOHANG);
            return;
        }
        deck_recover_from_ui_crash(agent, pid);
    });
    dispatch_resume(src);
    agent->proc_src = src;

    // Close the tiny race where `pid` exited between spawn/acquire and dispatch_resume.
    if (kill(pid, 0) != 0 && errno == ESRCH) {
        deck_recover_from_ui_crash(agent, pid);
    }
}

void deck_handover_init_leased(deck_agent_t *agent, pid_t ui_pid, uint64_t initial_gen) {
    if (!agent || ui_pid <= 0) {
        return;
    }
    agent->owner = DECK_OWNER_UI;
    agent->hotkey_owner = DECK_HK_OWNER_UI;
    agent->ui_state = DECK_UI_RUNNING;
    agent->ui_pid = ui_pid;
    agent->agent_tracked = initial_gen;
    agent->handoff_gen = initial_gen;
    agent->agent_xpc_healthy = false;
    agent->agent_poll_armed = false;
    deck_store_advance_committed_gen(agent->db, initial_gen);
    deck_watch_ui_pid(agent, ui_pid);
}

// AgentSpawnUI / AgentCoalesceHotkey (ProcessSplitHandover.tla):
// SingleUIInstance guarantees rapid hotkeys never launch >1 concurrent DeckUI process.
void deck_handover_on_hotkey(deck_agent_t *agent) {
    if (!agent) {
        return;
    }
    if (agent->ui_state == DECK_UI_SPAWNING || agent->ui_pid > 0) {
        // AgentCoalesceHotkey: UI is already spawning or running.
        agent->hotkey_pending = false;
        return;
    }
    if (!agent->cfg.ui_app_path || agent->cfg.ui_app_path[0] == '\0') {
        agent->hotkey_pending = false;
        return;
    }

    agent->hotkey_pending = false;
    agent->ui_state = DECK_UI_SPAWNING;

    const char *argv[6];
    int argc = 0;
    argv[argc++] = agent->cfg.ui_app_path;
    if (agent->cfg.socket_path && agent->cfg.socket_path[0] != '\0') {
        argv[argc++] = "--agent-socket";
        argv[argc++] = agent->cfg.socket_path;
    }
    argv[argc++] = "--open-panel";
    argv[argc] = NULL;

    pid_t child = 0;
    int rc = posix_spawn(&child, agent->cfg.ui_app_path, NULL, NULL, (char *const *)argv, environ);
    if (rc != 0 || child <= 0) {
        agent->ui_state = DECK_UI_EXITED;
        agent->ui_pid = 0;
        if (agent->cfg.verbose) {
            fprintf(stderr, "[DeckAgent] posix_spawn(%s) failed: %d\n", agent->cfg.ui_app_path, rc);
        }
        return;
    }

    agent->ui_pid = child;
    deck_watch_ui_pid(agent, child);

    // Bounded spawn deadline: if DeckUI never acquires lease within 15s, reclaim cleanly.
    deck_cancel_spawn_timeout(agent);
    dispatch_source_t timeout = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, agent->queue);
    if (timeout) {
        dispatch_source_set_timer(
            timeout,
            dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC),
            DISPATCH_TIME_FOREVER,
            500 * NSEC_PER_MSEC
        );
        dispatch_source_set_event_handler(timeout, ^{
            if (agent->ui_state == DECK_UI_SPAWNING && agent->ui_pid == child) {
                kill(child, SIGTERM);
                deck_recover_from_ui_crash(agent, child);
            }
        });
        dispatch_resume(timeout);
        agent->spawn_timeout = timeout;
    }
}

static void deck_write_all(int fd, const char *buf, size_t len) {
    size_t off = 0;
    while (off < len) {
        ssize_t n = write(fd, buf + off, len - off);
        if (n < 0 && errno == EINTR) {
            continue;
        }
        if (n <= 0) {
            break;
        }
        off += (size_t)n;
    }
}

static pid_t deck_client_peer_pid(int client_fd) {
    uid_t peer_uid = (uid_t)-1;
    gid_t peer_gid = (gid_t)-1;
    if (getpeereid(client_fd, &peer_uid, &peer_gid) != 0 || peer_uid != geteuid()) {
        return 0;
    }
    pid_t peer_pid = 0;
    socklen_t len = sizeof(peer_pid);
    if (getsockopt(client_fd, SOL_LOCAL, LOCAL_PEERPID, &peer_pid, &len) == 0 && peer_pid > 0) {
        return peer_pid;
    }
    return 0;
}

static void deck_handle_command(deck_agent_t *agent, int client_fd, const char *line) {
    char reply[512];
    reply[0] = '\0';
    pid_t peer_pid = deck_client_peer_pid(client_fd);

    if (peer_pid <= 0) {
        snprintf(reply, sizeof(reply), "ERR unauthorized_peer\n");
        deck_write_all(client_fd, reply, strlen(reply));
        return;
    }

    if (strcmp(line, "PING") == 0) {
        snprintf(reply, sizeof(reply), "PONG\n");
    } else if (strcmp(line, "STATUS") == 0) {
        deck_handover_format_status(agent, reply, sizeof(reply));
    } else if (strcmp(line, "TRIGGER_HOTKEY") == 0) {
        deck_handover_on_hotkey(agent);
        snprintf(reply, sizeof(reply), "OK ui=%s ui_pid=%d\n",
                 deck_ui_state_name(agent->ui_state), (int)agent->ui_pid);
    } else if (strncmp(line, "ACQUIRE_LEASE ", 14) == 0) {
        // HandoverAgentToUI (ProcessSplitHandover.tla): authenticate caller via LOCAL_PEERPID.
        long parsed_pid = strtol(line + 14, NULL, 10);
        if (parsed_pid <= 0) {
            snprintf(reply, sizeof(reply), "ERR invalid_pid\n");
        } else if ((pid_t)parsed_pid != peer_pid) {
            snprintf(reply, sizeof(reply), "ERR peer_pid_mismatch\n");
        } else if (agent->owner != DECK_OWNER_AGENT || agent->agent_in_flight != 0) {
            snprintf(reply, sizeof(reply), "ERR busy owner=%s\n", deck_owner_name(agent->owner));
        } else if (agent->ui_pid > 0 && agent->ui_pid != (pid_t)parsed_pid) {
            snprintf(reply, sizeof(reply), "ERR ui_already_active pid=%d\n", (int)agent->ui_pid);
        } else {
            pid_t ui_pid = peer_pid;
            deck_cancel_spawn_timeout(agent);
            // Stop Agent recording BEFORE granting lease to UI (SingleActiveRecorder).
            deck_pboard_suspend(agent);
            deck_hotkey_set_enabled(agent, false);

            agent->ui_pid = ui_pid;
            agent->ui_state = DECK_UI_RUNNING;
            agent->owner = DECK_OWNER_UI;
            agent->hotkey_owner = DECK_HK_OWNER_UI;
            agent->handoff_gen = agent->agent_tracked;
            agent->handovers_to_ui++;

            // Persist current watermark in WAL before UI runs.
            deck_store_advance_committed_gen(agent->db, agent->handoff_gen);
            deck_watch_ui_pid(agent, ui_pid);
            snprintf(reply, sizeof(reply), "LEASE_GRANTED %llu\n", (unsigned long long)agent->handoff_gen);
        }
    } else if (strncmp(line, "COMMIT ", 7) == 0) {
        // UIFinishCapture durable WAL watermark update (authenticated to active UI PID).
        unsigned long long gen = strtoull(line + 7, NULL, 10);
        if (agent->owner != DECK_OWNER_UI) {
            snprintf(reply, sizeof(reply), "ERR not_ui_owner\n");
        } else if (agent->ui_pid > 0 && peer_pid != agent->ui_pid) {
            snprintf(reply, sizeof(reply), "ERR peer_pid_mismatch\n");
        } else {
            deck_store_advance_committed_gen(agent->db, (uint64_t)gen);
            uint64_t committed = deck_store_read_committed_gen(agent->db);
            snprintf(reply, sizeof(reply), "OK %llu\n", (unsigned long long)committed);
        }
    } else if (strncmp(line, "RELEASE_LEASE ", 14) == 0) {
        // UIStartHandBack + AgentCompleteHandBack (ProcessSplitHandover.tla):
        // Authenticate active UI PID and clamp tracked_gen to durable WAL dbCommittedGen
        // so agent_tracked can never regress and violate NoDuplicateCapture.
        unsigned long long tracked_gen = strtoull(line + 14, NULL, 10);
        if (agent->owner != DECK_OWNER_UI) {
            snprintf(reply, sizeof(reply), "ERR not_ui_owner\n");
        } else if (agent->ui_pid > 0 && peer_pid != agent->ui_pid) {
            snprintf(reply, sizeof(reply), "ERR peer_pid_mismatch\n");
        } else {
            uint64_t committed = deck_store_read_committed_gen(agent->db);
            uint64_t final_gen = ((uint64_t)tracked_gen > committed) ? (uint64_t)tracked_gen : committed;

            agent->ui_state = DECK_UI_HANDING_BACK;
            agent->owner = DECK_OWNER_NONE;
            agent->handoff_gen = final_gen;
            deck_store_advance_committed_gen(agent->db, final_gen);

            // Detach crash monitor cleanly before UI terminates.
            pid_t retiring_pid = agent->ui_pid;
            agent->ui_pid = 0;
            deck_cancel_proc_watch(agent);
            deck_cancel_spawn_timeout(agent);
            if (retiring_pid > 0) {
                int status = 0;
                (void)waitpid(retiring_pid, &status, WNOHANG);
            }

            agent->ui_state = DECK_UI_EXITED;
            agent->owner = DECK_OWNER_AGENT;
            agent->hotkey_owner = DECK_HK_OWNER_AGENT;
            agent->agent_tracked = final_gen;
            agent->handbacks_from_ui++;

            deck_hotkey_set_enabled(agent, true);
            deck_pboard_start(agent);
            // One-shot reconcile closes the exit gap (NoLostCopy).
            deck_pboard_reconcile_once(agent);
            malloc_zone_pressure_relief(NULL, 0);

            snprintf(reply, sizeof(reply), "LEASE_RELEASED %llu\n", (unsigned long long)agent->agent_tracked);
        }
    } else if (strcmp(line, "SHUTDOWN") == 0) {
        snprintf(reply, sizeof(reply), "BYE\n");
        deck_write_all(client_fd, reply, strlen(reply));
        close(client_fd);
        deck_pboard_suspend(agent);
        deck_hotkey_stop(agent);
        deck_handover_stop_server(agent);
        deck_store_close(agent);
        exit(0);
    } else {
        snprintf(reply, sizeof(reply), "ERR unknown_command\n");
    }

    if (reply[0] != '\0') {
        deck_write_all(client_fd, reply, strlen(reply));
    }
}

static void deck_accept_clients(deck_agent_t *agent) {
    while (true) {
        int client_fd = accept(agent->listen_fd, NULL, NULL);
        if (client_fd < 0) {
            if (errno == EINTR) {
                continue;
            }
            break;
        }

        // BSD accept() inherits O_NONBLOCK from listen_fd; clear it so SO_RCVTIMEO applies cleanly.
        int cflags = fcntl(client_fd, F_GETFL, 0);
        if (cflags >= 0) {
            (void)fcntl(client_fd, F_SETFL, cflags & ~O_NONBLOCK);
        }

        // Bound client read to 250ms so a stalled peer can never wedge the daemon queue.
        struct timeval tv;
        tv.tv_sec = 0;
        tv.tv_usec = 250000;
        setsockopt(client_fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
        setsockopt(client_fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

        char buf[256];
        ssize_t n = read(client_fd, buf, sizeof(buf) - 1);
        if (n > 0) {
            buf[n] = '\0';
            while (n > 0 && (buf[n - 1] == '\n' || buf[n - 1] == '\r')) {
                buf[--n] = '\0';
            }
            deck_handle_command(agent, client_fd, buf);
        }
        close(client_fd);
    }
}

bool deck_handover_start_server(deck_agent_t *agent) {
    if (!agent || !agent->cfg.socket_path || agent->cfg.socket_path[0] == '\0') {
        return true;
    }

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    if (strlen(agent->cfg.socket_path) >= sizeof(addr.sun_path)) {
        return false;
    }
    strncpy(addr.sun_path, agent->cfg.socket_path, sizeof(addr.sun_path) - 1);

    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) {
        return false;
    }

    int flags = fcntl(fd, F_GETFL, 0);
    if (flags >= 0) {
        (void)fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    }

    unlink(agent->cfg.socket_path);
    mode_t old_mask = umask(0077);
    int bind_rc = bind(fd, (struct sockaddr *)&addr, sizeof(addr));
    umask(old_mask);
    if (bind_rc != 0) {
        close(fd);
        return false;
    }
    (void)chmod(agent->cfg.socket_path, 0600);

    if (listen(fd, 16) != 0) {
        close(fd);
        unlink(agent->cfg.socket_path);
        return false;
    }

    dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0, agent->queue);
    if (!src) {
        close(fd);
        unlink(agent->cfg.socket_path);
        return false;
    }
    dispatch_source_set_event_handler(src, ^{
        deck_accept_clients(agent);
    });
    dispatch_resume(src);

    agent->listen_fd = fd;
    agent->listen_src = src;
    return true;
}

void deck_handover_stop_server(deck_agent_t *agent) {
    if (!agent) {
        return;
    }
    deck_cancel_spawn_timeout(agent);
    deck_cancel_proc_watch(agent);
    if (agent->listen_src) {
        dispatch_source_cancel(agent->listen_src);
        dispatch_release(agent->listen_src);
        agent->listen_src = NULL;
    }
    if (agent->listen_fd >= 0) {
        close(agent->listen_fd);
        agent->listen_fd = -1;
    }
    if (agent->cfg.socket_path && agent->cfg.socket_path[0] != '\0') {
        unlink(agent->cfg.socket_path);
    }
}
