// Native global hotkey registration only. No keyboard hooks or raw
// keyboard-event monitoring. All state is confined to the owner thread.
#ifndef VULPI_GLOBAL_SHORTCUTS_NATIVE_H
#define VULPI_GLOBAL_SHORTCUTS_NATIVE_H
#include <stdlib.h>
#include <string.h>

// VulpiShortcutCallback is invoked on the UI/main thread when a registered
// global shortcut is pressed (`state == 0`) or released (`state == 1`).
typedef void (*VulpiShortcutCallback)(void *user_data, const char *id, int state);

static int vulpi_shortcut_fn_index(const char *key) {
    long n = strtol(key + 1, NULL, 10);
    if (n < 1 || n > 11) return 0;
    return (int)(n - 1);
}

#if defined(_WIN32)
#include <windows.h>
typedef struct {
    HWND window;
    int activated;
    char id[128];
    VulpiShortcutCallback cb;
    void *cb_ctx;
} VulpiShortcut;
static LRESULT CALLBACK vulpi_shortcut_wndproc(HWND window, UINT msg,
    WPARAM wparam, LPARAM lparam) {
    VulpiShortcut *shortcut = (VulpiShortcut *)GetWindowLongPtrW(window, GWLP_USERDATA);
    if (shortcut && msg == WM_HOTKEY && wparam == 1) {
        shortcut->activated = 1;
        if (shortcut->cb != NULL) {
            shortcut->cb(shortcut->cb_ctx, shortcut->id, 0);
        }
        return 0;
    }
    return DefWindowProcW(window, msg, wparam, lparam);
}
static void *vulpi_shortcut_register_ex(const char *key, int mask,
    const char *id, const char *description, VulpiShortcutCallback cb, void *cb_ctx) {
    (void)description;
    UINT vk = key[1] ? VK_F1 + (UINT)vulpi_shortcut_fn_index(key) : (UINT)key[0];
    UINT mods = MOD_NOREPEAT | (mask & 1 ? MOD_CONTROL : 0) |
        (mask & 2 ? MOD_ALT : 0) | (mask & 4 ? MOD_SHIFT : 0) |
        (mask & 8 ? MOD_WIN : 0);
    HINSTANCE instance = GetModuleHandleW(NULL);
    WNDCLASSW wc = {0};
    wc.lpfnWndProc = vulpi_shortcut_wndproc;
    wc.hInstance = instance;
    wc.lpszClassName = L"VulpiGlobalShortcutWindow";
    if (!RegisterClassW(&wc) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) return NULL;
    VulpiShortcut *shortcut = (VulpiShortcut *)calloc(1, sizeof(*shortcut));
    if (!shortcut) return NULL;
    if (id != NULL) {
        size_t n = strlen(id);
        if (n >= sizeof(shortcut->id)) n = sizeof(shortcut->id) - 1;
        memcpy(shortcut->id, id, n);
        shortcut->id[n] = '\0';
    }
    shortcut->cb = cb;
    shortcut->cb_ctx = cb_ctx;
    shortcut->window = CreateWindowExW(0, wc.lpszClassName, L"", 0,
        0, 0, 0, 0, HWND_MESSAGE, NULL, instance, NULL);
    if (!shortcut->window) { free(shortcut); return NULL; }
    SetWindowLongPtrW(shortcut->window, GWLP_USERDATA, (LONG_PTR)shortcut);
    if (!RegisterHotKey(shortcut->window, 1, mods, vk)) {
        DestroyWindow(shortcut->window);
        free(shortcut);
        return NULL;
    }
    return shortcut;
}
static void *vulpi_shortcut_register(const char *key, int mask,
    const char *id, const char *description) {
    return vulpi_shortcut_register_ex(key, mask, id, description, NULL, NULL);
}
static int vulpi_shortcut_state(void *handle) {
    return IsWindow(((VulpiShortcut *)handle)->window) ? 1 : -1;
}
static int vulpi_shortcut_take(void *handle) {
    VulpiShortcut *shortcut = (VulpiShortcut *)handle;
    int activated = shortcut->activated;
    shortcut->activated = 0;
    return activated;
}
static void vulpi_shortcut_close(void *handle) {
    VulpiShortcut *shortcut = (VulpiShortcut *)handle;
    if (!shortcut) return;
    shortcut->cb = NULL;
    UnregisterHotKey(shortcut->window, 1);
    SetWindowLongPtrW(shortcut->window, GWLP_USERDATA, 0);
    DestroyWindow(shortcut->window);
    free(shortcut);
}
#elif defined(__APPLE__)
#import <Cocoa/Cocoa.h>
#include <Carbon/Carbon.h>
typedef struct {
    EventHotKeyRef hotkey;
    EventHandlerRef handler;
    EventHotKeyID id;
    int activated;
    char shortcut_id[128];
    VulpiShortcutCallback cb;
    void *cb_ctx;
} VulpiShortcut;

static UInt32 vulpi_shortcut_keycode(const char *key) {
    static const UInt32 letters[] = {
        kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E,
        kVK_ANSI_F, kVK_ANSI_G, kVK_ANSI_H, kVK_ANSI_I, kVK_ANSI_J,
        kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_M, kVK_ANSI_N, kVK_ANSI_O,
        kVK_ANSI_P, kVK_ANSI_Q, kVK_ANSI_R, kVK_ANSI_S, kVK_ANSI_T,
        kVK_ANSI_U, kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X, kVK_ANSI_Y, kVK_ANSI_Z
    };
    static const UInt32 digits[] = {
        kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4,
        kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9
    };
    static const UInt32 functions[] = {
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6,
        kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11
    };
    if (key[1]) return functions[vulpi_shortcut_fn_index(key)];
    if (key[0] >= '0' && key[0] <= '9') return digits[key[0] - '0'];
    return letters[key[0] - 'A'];
}
static OSStatus vulpi_shortcut_event(EventHandlerCallRef next, EventRef event, void *ctx) {
    (void)next;
    VulpiShortcut *shortcut = (VulpiShortcut *)ctx;
    EventHotKeyID id;
    if (GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID,
        NULL, sizeof(id), NULL, &id) != noErr ||
        id.signature != shortcut->id.signature || id.id != shortcut->id.id)
        return eventNotHandledErr;
    UInt32 kind = GetEventKind(event);
    if (kind == kEventHotKeyPressed) {
        shortcut->activated = 1;
        if (shortcut->cb != NULL) {
            shortcut->cb(shortcut->cb_ctx, shortcut->shortcut_id, 0);
        }
    } else if (kind == kEventHotKeyReleased) {
        if (shortcut->cb != NULL) {
            shortcut->cb(shortcut->cb_ctx, shortcut->shortcut_id, 1);
        }
    }
    return noErr;
}
static void *vulpi_shortcut_register_ex(const char *key, int mask,
    const char *id, const char *description, VulpiShortcutCallback cb, void *cb_ctx) {
    (void)description;
    if (![NSThread isMainThread] || CGMainDisplayID() == 0) return NULL;
    if ([NSApplication sharedApplication] == nil) return NULL;
    static UInt32 next_id = 0;
    if (next_id == UINT32_MAX) return NULL;
    VulpiShortcut *shortcut = (VulpiShortcut *)calloc(1, sizeof(*shortcut));
    if (!shortcut) return NULL;
    if (id != NULL) {
        size_t n = strlen(id);
        if (n >= sizeof(shortcut->shortcut_id)) n = sizeof(shortcut->shortcut_id) - 1;
        memcpy(shortcut->shortcut_id, id, n);
        shortcut->shortcut_id[n] = '\0';
    }
    shortcut->cb = cb;
    shortcut->cb_ctx = cb_ctx;
    shortcut->id.signature = 0x564c5048; // VLPH
    shortcut->id.id = ++next_id;
    EventTypeSpec events[2] = {
        { kEventClassKeyboard, kEventHotKeyPressed },
        { kEventClassKeyboard, kEventHotKeyReleased }
    };
    EventTargetRef target = GetApplicationEventTarget();
    if (InstallEventHandler(target, vulpi_shortcut_event, 2, events,
        shortcut, &shortcut->handler) != noErr) {
        free(shortcut); return NULL;
    }
    UInt32 mods = (mask & 1 ? controlKey : 0) | (mask & 2 ? optionKey : 0) |
        (mask & 4 ? shiftKey : 0) | (mask & 8 ? cmdKey : 0);
    if (RegisterEventHotKey(vulpi_shortcut_keycode(key), mods, shortcut->id,
        target, 0, &shortcut->hotkey) != noErr) {
        RemoveEventHandler(shortcut->handler);
        free(shortcut); return NULL;
    }
    return shortcut;
}
static void *vulpi_shortcut_register(const char *key, int mask,
    const char *id, const char *description) {
    return vulpi_shortcut_register_ex(key, mask, id, description, NULL, NULL);
}
static int vulpi_shortcut_state(void *handle) { (void)handle; return 1; }
static int vulpi_shortcut_take(void *handle) {
    VulpiShortcut *shortcut = (VulpiShortcut *)handle;
    int activated = shortcut->activated;
    shortcut->activated = 0;
    return activated;
}
static void vulpi_shortcut_close(void *handle) {
    VulpiShortcut *shortcut = (VulpiShortcut *)handle;
    if (!shortcut) return;
    shortcut->cb = NULL;
    UnregisterEventHotKey(shortcut->hotkey);
    RemoveEventHandler(shortcut->handler);
    free(shortcut);
}
#elif defined(__linux__)
#include <gio/gio.h>
#define VULPI_PORTAL "org.freedesktop.portal.Desktop"
#define VULPI_PORTAL_PATH "/org/freedesktop/portal/desktop"
#define VULPI_SHORTCUTS_IFACE "org.freedesktop.portal.GlobalShortcuts"
#define VULPI_REQUEST_IFACE "org.freedesktop.portal.Request"
#define VULPI_SESSION_IFACE "org.freedesktop.portal.Session"

// A private session-bus connection isolates the consent flow and its
// callbacks from other app D-Bus activity. When a callback is attached,
// signals dispatch directly on the default GLib main context without polling.
typedef struct {
    GDBusConnection *bus;
    GMainContext *context;
    int use_default_ctx;
    guint subscriptions[6];
    char *request;
    char *session;
    char *id;
    char *description;
    char *trigger;
    int phase; // 0 CreateSession, 1 BindShortcuts
    int state; // pending 0, registered 1, failed -1
    int activated;
    VulpiShortcutCallback cb;
    void *cb_ctx;
} VulpiShortcut;

static char *vulpi_shortcut_token(void) {
    char *uuid = g_uuid_string_random();
    for (char *p = uuid; *p; ++p) if (*p == '-') *p = '_';
    char *token = g_strconcat("vulpi_", uuid, NULL);
    g_free(uuid);
    return token;
}
static GVariant *vulpi_shortcut_call(VulpiShortcut *s, const char *method, GVariant *args) {
    return g_dbus_connection_call_sync(s->bus, VULPI_PORTAL, VULPI_PORTAL_PATH,
        VULPI_SHORTCUTS_IFACE, method, args, G_VARIANT_TYPE("(o)"),
        G_DBUS_CALL_FLAGS_NONE, 5000, NULL, NULL);
}
static int vulpi_shortcut_request(VulpiShortcut *s, const char *method, GVariant *args) {
    GVariant *reply = vulpi_shortcut_call(s, method, args);
    if (!reply) return 0;
    const char *path;
    g_variant_get(reply, "(&o)", &path);
    g_free(s->request);
    s->request = g_strdup(path);
    g_variant_unref(reply);
    return 1;
}
static int vulpi_shortcut_bind(VulpiShortcut *s) {
    GVariantBuilder props, list, opts;
    g_variant_builder_init(&props, G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&props, "{sv}", "description", g_variant_new_string(s->description));
    g_variant_builder_add(&props, "{sv}", "preferred_trigger", g_variant_new_string(s->trigger));
    g_variant_builder_init(&list, G_VARIANT_TYPE("a(sa{sv})"));
    g_variant_builder_add(&list, "(s@a{sv})", s->id, g_variant_builder_end(&props));
    g_variant_builder_init(&opts, G_VARIANT_TYPE_VARDICT);
    char *token = vulpi_shortcut_token();
    g_variant_builder_add(&opts, "{sv}", "handle_token", g_variant_new_string(token));
    g_free(token);
    s->phase = 1;
    return vulpi_shortcut_request(s, "BindShortcuts",
        g_variant_new("(o@a(sa{sv})s@a{sv})", s->session,
            g_variant_builder_end(&list), "", g_variant_builder_end(&opts)));
}
static int vulpi_shortcut_contains(VulpiShortcut *s, GVariant *list) {
    if (!list) return 0;
    GVariantIter iter;
    g_variant_iter_init(&iter, list);
    const char *id;
    GVariant *props;
    while (g_variant_iter_next(&iter, "(&s@a{sv})", &id, &props)) {
        int match = strcmp(id, s->id) == 0;
        g_variant_unref(props);
        if (match) return 1;
    }
    return 0;
}
static void vulpi_shortcut_response(GDBusConnection *bus, const char *sender,
    const char *path, const char *iface, const char *signal, GVariant *params, gpointer ctx) {
    (void)bus; (void)sender; (void)iface; (void)signal;
    VulpiShortcut *s = (VulpiShortcut *)ctx;
    if (s->state != 0 || !s->request || strcmp(path, s->request)) return;
    if (!g_variant_is_of_type(params, G_VARIANT_TYPE("(ua{sv})"))) { s->state = -1; return; }
    guint32 response;
    GVariant *results;
    g_variant_get(params, "(u@a{sv})", &response, &results);
    g_clear_pointer(&s->request, g_free);
    if (response != 0) {
        s->state = -1;
    } else if (s->phase == 0) {
        const char *session;
        if (g_variant_lookup(results, "session_handle", "&s", &session) &&
            g_variant_is_object_path(session)) {
            s->session = g_strdup(session);
            if (!vulpi_shortcut_bind(s)) s->state = -1;
        } else s->state = -1;
    } else {
        GVariant *list = g_variant_lookup_value(results, "shortcuts", G_VARIANT_TYPE("a(sa{sv})"));
        s->state = vulpi_shortcut_contains(s, list) ? 1 : -1;
        if (list) g_variant_unref(list);
    }
    g_variant_unref(results);
}
static void vulpi_shortcut_activated(GDBusConnection *bus, const char *sender,
    const char *path, const char *iface, const char *signal, GVariant *params, gpointer ctx) {
    (void)bus; (void)sender; (void)path; (void)iface; (void)signal;
    VulpiShortcut *s = (VulpiShortcut *)ctx;
    if (s->state != 1 || !s->session ||
        !g_variant_is_of_type(params, G_VARIANT_TYPE("(osta{sv})"))) return;
    const char *session, *id;
    guint64 stamp;
    GVariant *options;
    g_variant_get(params, "(&o&st@a{sv})", &session, &id, &stamp, &options);
    (void)stamp;
    if (!strcmp(session, s->session) && !strcmp(id, s->id)) {
        s->activated = 1;
        if (s->cb != NULL) {
            s->cb(s->cb_ctx, s->id, 0);
        }
    }
    g_variant_unref(options);
}
static void vulpi_shortcut_deactivated(GDBusConnection *bus, const char *sender,
    const char *path, const char *iface, const char *signal, GVariant *params, gpointer ctx) {
    (void)bus; (void)sender; (void)path; (void)iface; (void)signal;
    VulpiShortcut *s = (VulpiShortcut *)ctx;
    if (s->state != 1 || !s->session ||
        !g_variant_is_of_type(params, G_VARIANT_TYPE("(osta{sv})"))) return;
    const char *session, *id;
    guint64 stamp;
    GVariant *options;
    g_variant_get(params, "(&o&st@a{sv})", &session, &id, &stamp, &options);
    (void)stamp;
    if (!strcmp(session, s->session) && !strcmp(id, s->id)) {
        if (s->cb != NULL) {
            s->cb(s->cb_ctx, s->id, 1);
        }
    }
    g_variant_unref(options);
}
static void vulpi_shortcut_changed(GDBusConnection *bus, const char *sender,
    const char *path, const char *iface, const char *signal, GVariant *params, gpointer ctx) {
    (void)bus; (void)sender; (void)path; (void)iface; (void)signal;
    VulpiShortcut *s = (VulpiShortcut *)ctx;
    if (s->state != 1 || !s->session ||
        !g_variant_is_of_type(params, G_VARIANT_TYPE("(oa(sa{sv}))"))) return;
    const char *session;
    GVariant *list;
    g_variant_get(params, "(&o@a(sa{sv}))", &session, &list);
    if (!strcmp(session, s->session) && !vulpi_shortcut_contains(s, list)) {
        s->state = -1; s->activated = 0;
    }
    g_variant_unref(list);
}
static void vulpi_shortcut_closed(GDBusConnection *bus, const char *sender,
    const char *path, const char *iface, const char *signal, GVariant *params, gpointer ctx) {
    (void)bus; (void)sender; (void)iface; (void)signal; (void)params;
    VulpiShortcut *s = (VulpiShortcut *)ctx;
    if (s->session && !strcmp(path, s->session)) {
        s->state = -1; s->activated = 0;
    }
}
static void vulpi_shortcut_owner_changed(GDBusConnection *bus, const char *sender,
    const char *path, const char *iface, const char *signal, GVariant *params, gpointer ctx) {
    (void)bus; (void)sender; (void)path; (void)iface; (void)signal;
    VulpiShortcut *s = (VulpiShortcut *)ctx;
    const char *name, *old_owner, *new_owner;
    if (!g_variant_is_of_type(params, G_VARIANT_TYPE("(sss)"))) return;
    g_variant_get(params, "(&s&s&s)", &name, &old_owner, &new_owner);
    if (!strcmp(name, VULPI_PORTAL) && *old_owner && strcmp(old_owner, new_owner)) {
        s->state = -1; s->activated = 0;
    }
}
static void vulpi_shortcut_close(void *handle) {
    VulpiShortcut *s = (VulpiShortcut *)handle;
    if (!s) return;
    s->cb = NULL;
    if (s->bus) {
        for (int i = 0; i < 6; ++i) if (s->subscriptions[i])
            g_dbus_connection_signal_unsubscribe(s->bus, s->subscriptions[i]);
        // The dedicated connection owns the request and session. Closing
        // it also ends both, including consent still waiting for a reply.
        g_dbus_connection_close_sync(s->bus, NULL, NULL);
        g_object_unref(s->bus);
    }
    if (s->context && !s->use_default_ctx) g_main_context_unref(s->context);
    g_free(s->request); g_free(s->session); g_free(s->id);
    g_free(s->description); g_free(s->trigger); g_free(s);
}
static void *vulpi_shortcut_register_ex(const char *key, int mask,
    const char *id, const char *description, VulpiShortcutCallback cb, void *cb_ctx) {
    if (!g_utf8_validate(description, -1, NULL)) return NULL;
    VulpiShortcut *s = g_new0(VulpiShortcut, 1);
    s->id = g_strdup(id);
    s->description = g_strdup(description);
    s->cb = cb;
    s->cb_ctx = cb_ctx;
    GString *trigger = g_string_new("");
    if (mask & 1) g_string_append(trigger, "CTRL+");
    if (mask & 2) g_string_append(trigger, "ALT+");
    if (mask & 4) g_string_append(trigger, "SHIFT+");
    if (mask & 8) g_string_append(trigger, "LOGO+");
    if (!key[1]) g_string_append_c(trigger, g_ascii_tolower(key[0]));
    else g_string_append(trigger, key);
    s->trigger = g_string_free(trigger, FALSE);
    if (cb != NULL) {
        s->context = g_main_context_default();
        s->use_default_ctx = 1;
    } else {
        s->context = g_main_context_new();
        s->use_default_ctx = 0;
    }
    char *address = g_dbus_address_get_for_bus_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    if (!address) { vulpi_shortcut_close(s); return NULL; }
    s->bus = g_dbus_connection_new_for_address_sync(address,
        G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT | G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION,
        NULL, NULL, NULL);
    g_free(address);
    if (!s->bus) { vulpi_shortcut_close(s); return NULL; }
    g_dbus_connection_set_exit_on_close(s->bus, FALSE);
    if (!s->use_default_ctx) {
        g_main_context_push_thread_default(s->context);
    }
    s->subscriptions[0] = g_dbus_connection_signal_subscribe(s->bus, VULPI_PORTAL,
        VULPI_REQUEST_IFACE, "Response", NULL, NULL, G_DBUS_SIGNAL_FLAGS_NONE,
        vulpi_shortcut_response, s, NULL);
    s->subscriptions[1] = g_dbus_connection_signal_subscribe(s->bus, VULPI_PORTAL,
        VULPI_SHORTCUTS_IFACE, "Activated", VULPI_PORTAL_PATH, NULL, G_DBUS_SIGNAL_FLAGS_NONE,
        vulpi_shortcut_activated, s, NULL);
    s->subscriptions[2] = g_dbus_connection_signal_subscribe(s->bus, VULPI_PORTAL,
        VULPI_SHORTCUTS_IFACE, "ShortcutsChanged", VULPI_PORTAL_PATH, NULL, G_DBUS_SIGNAL_FLAGS_NONE,
        vulpi_shortcut_changed, s, NULL);
    s->subscriptions[3] = g_dbus_connection_signal_subscribe(s->bus, VULPI_PORTAL,
        VULPI_SESSION_IFACE, "Closed", NULL, NULL, G_DBUS_SIGNAL_FLAGS_NONE,
        vulpi_shortcut_closed, s, NULL);
    s->subscriptions[4] = g_dbus_connection_signal_subscribe(s->bus, "org.freedesktop.DBus",
        "org.freedesktop.DBus", "NameOwnerChanged", "/org/freedesktop/DBus", VULPI_PORTAL,
        G_DBUS_SIGNAL_FLAGS_NONE, vulpi_shortcut_owner_changed, s, NULL);
    s->subscriptions[5] = g_dbus_connection_signal_subscribe(s->bus, VULPI_PORTAL,
        VULPI_SHORTCUTS_IFACE, "Deactivated", VULPI_PORTAL_PATH, NULL, G_DBUS_SIGNAL_FLAGS_NONE,
        vulpi_shortcut_deactivated, s, NULL);
    if (!s->use_default_ctx) {
        g_main_context_pop_thread_default(s->context);
    }
    GVariantBuilder opts;
    g_variant_builder_init(&opts, G_VARIANT_TYPE_VARDICT);
    char *token = vulpi_shortcut_token();
    char *session = vulpi_shortcut_token();
    g_variant_builder_add(&opts, "{sv}", "handle_token", g_variant_new_string(token));
    g_variant_builder_add(&opts, "{sv}", "session_handle_token", g_variant_new_string(session));
    g_free(token); g_free(session);
    if (!vulpi_shortcut_request(s, "CreateSession", g_variant_new("(@a{sv})",
        g_variant_builder_end(&opts)))) {
        vulpi_shortcut_close(s); return NULL;
    }
    return s;
}
static void *vulpi_shortcut_register(const char *key, int mask,
    const char *id, const char *description) {
    return vulpi_shortcut_register_ex(key, mask, id, description, NULL, NULL);
}
static int vulpi_shortcut_state(void *handle) {
    VulpiShortcut *s = (VulpiShortcut *)handle;
    if (!s->use_default_ctx) {
        for (int i = 0; i < 32 && g_main_context_pending(s->context); ++i)
            g_main_context_iteration(s->context, FALSE);
    }
    if (g_dbus_connection_is_closed(s->bus)) s->state = -1;
    return s->state;
}
static int vulpi_shortcut_take(void *handle) {
    VulpiShortcut *s = (VulpiShortcut *)handle;
    if (s->state != 1) return 0;
    int activated = s->activated;
    s->activated = 0;
    return activated;
}
#endif
#endif
