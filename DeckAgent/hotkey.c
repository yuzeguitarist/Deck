// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#include "deck_agent.h"

#include <dlfcn.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

// Zero-linkage dynamic hotkey backend.
// DeckAgent links ONLY libSystem + libsqlite3 (1.64 MiB in --hotkey none mode).
// When --hotkey tap or --hotkey carbon is explicitly selected, CoreFoundation /
// CoreGraphics / Carbon are loaded via dlopen() on demand.

typedef void *cf_ref_t;
typedef cf_ref_t cf_runloop_t;
typedef cf_ref_t cf_runloop_source_t;
typedef cf_ref_t cf_mach_port_t;
typedef cf_ref_t cg_event_t;
typedef cf_ref_t cg_event_tap_proxy_t;

typedef cg_event_t (*cg_event_tap_cb_t)(cg_event_tap_proxy_t, uint32_t, cg_event_t, void *);
typedef cf_mach_port_t (*cg_event_tap_create_fn)(uint32_t, uint32_t, uint32_t, uint64_t, cg_event_tap_cb_t, void *);
typedef void (*cg_event_tap_enable_fn)(cf_mach_port_t, bool);
typedef int64_t (*cg_event_get_int_fn)(cg_event_t, uint32_t);
typedef uint64_t (*cg_event_get_flags_fn)(cg_event_t);

typedef cf_runloop_source_t (*cf_mach_port_src_fn)(cf_ref_t, cf_mach_port_t, long);
typedef cf_runloop_t (*cf_runloop_current_fn)(void);
typedef void (*cf_runloop_add_src_fn)(cf_runloop_t, cf_runloop_source_t, cf_ref_t);
typedef void (*cf_runloop_run_fn)(void);
typedef void (*cf_runloop_stop_fn)(cf_runloop_t);
typedef void (*cf_release_fn)(cf_ref_t);

// Carbon EventHotKey ABI types (macOS arm64 / x86_64).
typedef struct {
    uint32_t signature;
    uint32_t id;
} deck_event_hotkey_id_t;

typedef struct {
    uint32_t eventClass;
    uint32_t eventKind;
} deck_event_type_spec_t;

typedef int32_t (*carbon_handler_cb_t)(void *, void *, void *);
typedef void *(*carbon_get_target_fn)(void);
typedef int32_t (*carbon_install_handler_fn)(void *, carbon_handler_cb_t, uint32_t, const deck_event_type_spec_t *, void *, void **);
typedef int32_t (*carbon_register_hk_fn)(uint32_t, uint32_t, deck_event_hotkey_id_t, void *, uint32_t, void **);
typedef int32_t (*carbon_unregister_hk_fn)(void *);
typedef void (*carbon_run_loop_fn)(void);
typedef void (*carbon_quit_loop_fn)(void);

struct deck_hotkey_ctx {
    deck_agent_t *agent;
    deck_hotkey_mode_t mode;
    pthread_mutex_t lock;
    bool stopping;
    atomic_bool enabled;
    atomic_bool running;
    pthread_t thread;
    bool thread_started;

    void *cf_handle;
    void *cg_handle;
    void *carbon_handle;

    cf_runloop_t runloop;
    cf_mach_port_t tap_port;
    cg_event_tap_enable_fn tap_enable_fn;
    cg_event_get_int_fn get_int_fn;
    cg_event_get_flags_fn get_flags_fn;
    cf_runloop_stop_fn runloop_stop_fn;
    cf_release_fn cf_release_fn;

    void *carbon_hk_ref;
    carbon_unregister_hk_fn carbon_unregister_fn;
};

static uint64_t deck_cg_modifier_mask(uint32_t bits) {
    uint64_t mask = 0;
    if (bits & 1u) mask |= (1ULL << 20); // kCGEventFlagMaskCommand
    if (bits & 2u) mask |= (1ULL << 17); // kCGEventFlagMaskShift
    if (bits & 4u) mask |= (1ULL << 19); // kCGEventFlagMaskAlternate
    if (bits & 8u) mask |= (1ULL << 18); // kCGEventFlagMaskControl
    return mask;
}

static uint32_t deck_carbon_modifier_mask(uint32_t bits) {
    uint32_t mask = 0;
    if (bits & 1u) mask |= 0x0100u; // cmdKey
    if (bits & 2u) mask |= 0x0200u; // shiftKey
    if (bits & 4u) mask |= 0x0800u; // optionKey
    if (bits & 8u) mask |= 0x1000u; // controlKey
    return mask;
}

static cg_event_t deck_cg_tap_callback(
    cg_event_tap_proxy_t proxy,
    uint32_t type,
    cg_event_t event,
    void *user_info
) {
    (void)proxy;
    deck_hotkey_ctx_t *ctx = (deck_hotkey_ctx_t *)user_info;
    if (!ctx || !atomic_load(&ctx->enabled)) {
        return event;
    }
    // kCGEventTapDisabledByTimeout (0xFFFFFFFE)
    if (type == 0xFFFFFFFEu && ctx->tap_enable_fn && ctx->tap_port) {
        ctx->tap_enable_fn(ctx->tap_port, true);
        return event;
    }
    // kCGEventKeyDown == 10, kCGKeyboardEventKeycode == 9
    if (type == 10u && ctx->get_int_fn && ctx->get_flags_fn) {
        int64_t keycode = ctx->get_int_fn(event, 9u);
        uint64_t flags = ctx->get_flags_fn(event);
        uint64_t want = deck_cg_modifier_mask(ctx->agent->cfg.hotkey_modifiers);
        uint64_t relevant = (1ULL << 20) | (1ULL << 17) | (1ULL << 19) | (1ULL << 18);
        if ((uint32_t)keycode == ctx->agent->cfg.hotkey_keycode && (flags & relevant) == want) {
            deck_agent_t *agent = ctx->agent;
            dispatch_async(agent->queue, ^{
                deck_handover_on_hotkey(agent);
            });
        }
    }
    return event;
}

static void *deck_tap_thread_main(void *arg) {
    deck_hotkey_ctx_t *ctx = (deck_hotkey_ctx_t *)arg;
    pthread_set_qos_class_self_np(QOS_CLASS_BACKGROUND, 0);

    cg_event_tap_create_fn tap_create = (cg_event_tap_create_fn)dlsym(ctx->cg_handle, "CGEventTapCreate");
    cf_mach_port_src_fn mk_src = (cf_mach_port_src_fn)dlsym(ctx->cf_handle, "CFMachPortCreateRunLoopSource");
    cf_runloop_current_fn get_rl = (cf_runloop_current_fn)dlsym(ctx->cf_handle, "CFRunLoopGetCurrent");
    cf_runloop_add_src_fn add_src = (cf_runloop_add_src_fn)dlsym(ctx->cf_handle, "CFRunLoopAddSource");
    cf_runloop_run_fn run_rl = (cf_runloop_run_fn)dlsym(ctx->cf_handle, "CFRunLoopRun");
    cf_ref_t *common_modes_ptr = (cf_ref_t *)dlsym(ctx->cf_handle, "kCFRunLoopCommonModes");

    if (!tap_create || !mk_src || !get_rl || !add_src || !run_rl || !common_modes_ptr) {
        atomic_store(&ctx->running, false);
        return NULL;
    }

    // kCGSessionEventTap = 1, kCGHeadInsertEventTap = 0, kCGEventTapOptionListenOnly = 1, KeyDown mask = (1 << 10)
    cf_mach_port_t tap = tap_create(1u, 0u, 1u, (1ULL << 10), deck_cg_tap_callback, ctx);
    if (!tap) {
        atomic_store(&ctx->running, false);
        return NULL;
    }

    cf_runloop_source_t src = mk_src(NULL, tap, 0);
    if (!src) {
        if (ctx->cf_release_fn) {
            ctx->cf_release_fn(tap);
        }
        atomic_store(&ctx->running, false);
        return NULL;
    }

    pthread_mutex_lock(&ctx->lock);
    if (ctx->stopping) {
        pthread_mutex_unlock(&ctx->lock);
        if (ctx->cf_release_fn) {
            ctx->cf_release_fn(src);
            ctx->cf_release_fn(tap);
        }
        atomic_store(&ctx->running, false);
        return NULL;
    }
    ctx->tap_port = tap;
    ctx->runloop = get_rl();
    add_src(ctx->runloop, src, *common_modes_ptr);
    if (ctx->tap_enable_fn) {
        ctx->tap_enable_fn(tap, atomic_load(&ctx->enabled));
    }
    pthread_mutex_unlock(&ctx->lock);

    run_rl();

    pthread_mutex_lock(&ctx->lock);
    ctx->runloop = NULL;
    ctx->tap_port = NULL;
    pthread_mutex_unlock(&ctx->lock);

    if (ctx->cf_release_fn) {
        ctx->cf_release_fn(src);
        ctx->cf_release_fn(tap);
    }
    atomic_store(&ctx->running, false);
    return NULL;
}

static int32_t deck_carbon_hk_callback(void *next_handler, void *event, void *user_data) {
    (void)next_handler;
    (void)event;
    deck_hotkey_ctx_t *ctx = (deck_hotkey_ctx_t *)user_data;
    if (ctx && atomic_load(&ctx->enabled)) {
        deck_agent_t *agent = ctx->agent;
        dispatch_async(agent->queue, ^{
            deck_handover_on_hotkey(agent);
        });
    }
    return 0; // noErr
}

static void *deck_carbon_thread_main(void *arg) {
    deck_hotkey_ctx_t *ctx = (deck_hotkey_ctx_t *)arg;
    pthread_set_qos_class_self_np(QOS_CLASS_BACKGROUND, 0);

    carbon_get_target_fn get_target = (carbon_get_target_fn)dlsym(ctx->carbon_handle, "GetApplicationEventTarget");
    carbon_install_handler_fn install_fn = (carbon_install_handler_fn)dlsym(ctx->carbon_handle, "InstallEventHandler");
    carbon_register_hk_fn reg_fn = (carbon_register_hk_fn)dlsym(ctx->carbon_handle, "RegisterEventHotKey");
    cf_runloop_current_fn get_rl = (cf_runloop_current_fn)dlsym(ctx->cf_handle, "CFRunLoopGetCurrent");
    cf_runloop_run_fn run_rl = (cf_runloop_run_fn)dlsym(ctx->cf_handle, "CFRunLoopRun");

    if (!get_target || !install_fn || !reg_fn || !get_rl || !run_rl) {
        atomic_store(&ctx->running, false);
        return NULL;
    }

    // kEventClassKeyboard = 'keyb' (0x6B657962), kEventHotKeyPressed = 5
    deck_event_type_spec_t spec = { 0x6B657962u, 5u };
    void *target = get_target();
    void *handler_ref = NULL;
    if (install_fn(target, deck_carbon_hk_callback, 1u, &spec, ctx, &handler_ref) != 0) {
        atomic_store(&ctx->running, false);
        return NULL;
    }

    deck_event_hotkey_id_t hk_id = { 0x4445434Bu, 1u }; // 'DECK'
    uint32_t mods = deck_carbon_modifier_mask(ctx->agent->cfg.hotkey_modifiers);
    if (reg_fn(ctx->agent->cfg.hotkey_keycode, mods, hk_id, target, 0u, &ctx->carbon_hk_ref) != 0) {
        atomic_store(&ctx->running, false);
        return NULL;
    }

    pthread_mutex_lock(&ctx->lock);
    if (ctx->stopping) {
        pthread_mutex_unlock(&ctx->lock);
        if (ctx->carbon_hk_ref && ctx->carbon_unregister_fn) {
            ctx->carbon_unregister_fn(ctx->carbon_hk_ref);
            ctx->carbon_hk_ref = NULL;
        }
        atomic_store(&ctx->running, false);
        return NULL;
    }
    ctx->runloop = get_rl();
    pthread_mutex_unlock(&ctx->lock);

    run_rl();

    pthread_mutex_lock(&ctx->lock);
    ctx->runloop = NULL;
    pthread_mutex_unlock(&ctx->lock);

    if (ctx->carbon_hk_ref && ctx->carbon_unregister_fn) {
        ctx->carbon_unregister_fn(ctx->carbon_hk_ref);
        ctx->carbon_hk_ref = NULL;
    }
    atomic_store(&ctx->running, false);
    return NULL;
}

bool deck_hotkey_start(deck_agent_t *agent) {
    if (!agent || agent->cfg.hotkey_mode == DECK_HOTKEY_NONE) {
        return true;
    }
    if (agent->hotkey_ctx) {
        return true;
    }

    deck_hotkey_ctx_t *ctx = (deck_hotkey_ctx_t *)calloc(1, sizeof(*ctx));
    if (!ctx) {
        return false;
    }
    ctx->agent = agent;
    ctx->mode = agent->cfg.hotkey_mode;
    if (pthread_mutex_init(&ctx->lock, NULL) != 0) {
        free(ctx);
        return false;
    }
    ctx->stopping = false;
    atomic_init(&ctx->enabled, agent->owner == DECK_OWNER_AGENT);
    atomic_init(&ctx->running, true);

    if (ctx->mode == DECK_HOTKEY_TAP) {
        ctx->cf_handle = dlopen("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation", RTLD_LAZY);
        ctx->cg_handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY);
        if (!ctx->cf_handle || !ctx->cg_handle) {
            pthread_mutex_destroy(&ctx->lock);
            free(ctx);
            return false;
        }
        ctx->tap_enable_fn = (cg_event_tap_enable_fn)dlsym(ctx->cg_handle, "CGEventTapEnable");
        ctx->get_int_fn = (cg_event_get_int_fn)dlsym(ctx->cg_handle, "CGEventGetIntegerValueField");
        ctx->get_flags_fn = (cg_event_get_flags_fn)dlsym(ctx->cg_handle, "CGEventGetFlags");
        ctx->runloop_stop_fn = (cf_runloop_stop_fn)dlsym(ctx->cf_handle, "CFRunLoopStop");
        ctx->cf_release_fn = (cf_release_fn)dlsym(ctx->cf_handle, "CFRelease");

        if (pthread_create(&ctx->thread, NULL, deck_tap_thread_main, ctx) != 0) {
            pthread_mutex_destroy(&ctx->lock);
            free(ctx);
            return false;
        }
        ctx->thread_started = true;
    } else if (ctx->mode == DECK_HOTKEY_CARBON) {
        ctx->cf_handle = dlopen("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation", RTLD_LAZY);
        ctx->carbon_handle = dlopen(
            "/System/Library/Frameworks/Carbon.framework/Versions/A/Frameworks/HIToolbox.framework/HIToolbox",
            RTLD_LAZY
        );
        if (!ctx->cf_handle || !ctx->carbon_handle) {
            pthread_mutex_destroy(&ctx->lock);
            free(ctx);
            return false;
        }
        ctx->runloop_stop_fn = (cf_runloop_stop_fn)dlsym(ctx->cf_handle, "CFRunLoopStop");
        ctx->carbon_unregister_fn = (carbon_unregister_hk_fn)dlsym(ctx->carbon_handle, "UnregisterEventHotKey");
        if (pthread_create(&ctx->thread, NULL, deck_carbon_thread_main, ctx) != 0) {
            pthread_mutex_destroy(&ctx->lock);
            free(ctx);
            return false;
        }
        ctx->thread_started = true;
    }

    agent->hotkey_ctx = ctx;
    return true;
}

void deck_hotkey_set_enabled(deck_agent_t *agent, bool enabled) {
    if (!agent || !agent->hotkey_ctx) {
        return;
    }
    deck_hotkey_ctx_t *ctx = agent->hotkey_ctx;
    atomic_store(&ctx->enabled, enabled);
    pthread_mutex_lock(&ctx->lock);
    if (ctx->mode == DECK_HOTKEY_TAP && ctx->tap_port && ctx->tap_enable_fn) {
        ctx->tap_enable_fn(ctx->tap_port, enabled);
    }
    pthread_mutex_unlock(&ctx->lock);
}

void deck_hotkey_stop(deck_agent_t *agent) {
    if (!agent || !agent->hotkey_ctx) {
        return;
    }
    deck_hotkey_ctx_t *ctx = agent->hotkey_ctx;
    atomic_store(&ctx->enabled, false);
    pthread_mutex_lock(&ctx->lock);
    ctx->stopping = true;
    if (ctx->runloop && ctx->runloop_stop_fn) {
        ctx->runloop_stop_fn(ctx->runloop);
    }
    pthread_mutex_unlock(&ctx->lock);
    if (ctx->thread_started) {
        pthread_join(ctx->thread, NULL);
    }
    pthread_mutex_destroy(&ctx->lock);
    free(ctx);
    agent->hotkey_ctx = NULL;
}
