// Native notification ABI with click activation and Wayland xdg-activation.
// A successful call owns a submission ticket; no backend guarantees
// presentation (OS permissions and settings apply).
#ifndef VULPI_NOTIFICATIONS_NATIVE_H
#define VULPI_NOTIFICATIONS_NATIVE_H
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef void (*VulpiNotificationActivatedFn)(const char *id, const char *action, const char *token);

static VulpiNotificationActivatedFn g_vulpi_notif_activated_cb = NULL;
static void *g_vulpi_notif_focus_window = NULL;
static char g_vulpi_notif_app_name[128] = "Vulpi";

static void vulpi_notification_set_activated_cb(void *cb) {
    g_vulpi_notif_activated_cb = (VulpiNotificationActivatedFn)cb;
}

static void vulpi_notification_set_focus_window(void *win) {
    g_vulpi_notif_focus_window = win;
}

#if defined(_WIN32)
#include <windows.h>
#include <shellapi.h>
#define VULPI_NOTIFICATION_MESSAGE (WM_APP + 42)
typedef struct {
    HWND window;
    NOTIFYICONDATAW icon;
    char id[256];
} VulpiNotificationTicket;

static void vulpi_notification_remove(VulpiNotificationTicket *ticket) {
    HWND window = ticket->window;
    if (!window) return;
    ticket->window = NULL;
    KillTimer(window, 1);
    Shell_NotifyIconW(NIM_DELETE, &ticket->icon);
    SetWindowLongPtrW(window, GWLP_USERDATA, 0);
    DestroyWindow(window);
}

static void vulpi_notification_focus_win32(void) {
    HWND target = (HWND)g_vulpi_notif_focus_window;
    if (!target || !IsWindow(target)) {
        target = FindWindowW(L"VulpiWebView2Window", NULL);
    }
    if (target && IsWindow(target)) {
        if (IsIconic(target)) ShowWindow(target, SW_RESTORE);
        SetForegroundWindow(target);
    }
}

static LRESULT CALLBACK vulpi_notification_wndproc(HWND window, UINT msg,
    WPARAM wparam, LPARAM lparam) {
    VulpiNotificationTicket *ticket =
        (VulpiNotificationTicket *)GetWindowLongPtrW(window, GWLP_USERDATA);
    if (ticket && msg == VULPI_NOTIFICATION_MESSAGE && lparam == NIN_BALLOONUSERCLICK) {
        char id_copy[256] = {0};
        snprintf(id_copy, sizeof(id_copy), "%s", ticket->id);
        vulpi_notification_focus_win32();
        if (g_vulpi_notif_activated_cb) {
            g_vulpi_notif_activated_cb(id_copy, "default", "");
        }
        vulpi_notification_remove(ticket);
        return 0;
    }
    if (ticket && ((msg == WM_TIMER && wparam == 1) ||
        (msg == VULPI_NOTIFICATION_MESSAGE && (lparam == NIN_BALLOONHIDE ||
        lparam == NIN_BALLOONTIMEOUT)))) {
        vulpi_notification_remove(ticket);
        return 0;
    }
    return DefWindowProcW(window, msg, wparam, lparam);
}

static void *vulpi_notification_show_ex(const char *id, const char *title,
    const char *body, const char *action_label) {
    (void)action_label;
    VulpiNotificationTicket *ticket =
        (VulpiNotificationTicket *)calloc(1, sizeof(*ticket));
    if (!ticket) return NULL;
    if (id && *id) snprintf(ticket->id, sizeof(ticket->id), "%s", id);
    NOTIFYICONDATAW *icon = &ticket->icon;
    // Fail rather than truncate text at the shell's UTF-16 field limits.
    if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, title, -1,
        icon->szInfoTitle, (int)(sizeof(icon->szInfoTitle) / sizeof(wchar_t))) ||
        !MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, body, -1,
        icon->szInfo, (int)(sizeof(icon->szInfo) / sizeof(wchar_t)))) {
        free(ticket); return NULL;
    }
    HINSTANCE instance = GetModuleHandleW(NULL);
    WNDCLASSW wc = {0};
    wc.lpfnWndProc = vulpi_notification_wndproc;
    wc.hInstance = instance;
    wc.lpszClassName = L"VulpiNotificationWindow";
    if (!RegisterClassW(&wc) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) {
        free(ticket); return NULL;
    }
    HWND window = CreateWindowExW(0, wc.lpszClassName, L"", 0,
        0, 0, 0, 0, NULL, NULL, instance, NULL);
    if (!window) { free(ticket); return NULL; }
    ticket->window = window;
    SetWindowLongPtrW(window, GWLP_USERDATA, (LONG_PTR)ticket);
    icon->cbSize = sizeof(*icon);
    icon->hWnd = window;
    icon->uID = 1;
    icon->uFlags = NIF_ICON | NIF_MESSAGE;
    icon->uCallbackMessage = VULPI_NOTIFICATION_MESSAGE;
    icon->hIcon = LoadIconW(NULL, MAKEINTRESOURCEW(32512));
    if (!icon->hIcon || !Shell_NotifyIconW(NIM_ADD, icon)) {
        vulpi_notification_remove(ticket); free(ticket); return NULL;
    }
    icon->uFlags = NIF_INFO;
    icon->dwInfoFlags = NIIF_INFO | NIIF_RESPECT_QUIET_TIME;
    if (!Shell_NotifyIconW(NIM_MODIFY, icon) || !SetTimer(window, 1, 30000, NULL)) {
        vulpi_notification_remove(ticket); free(ticket); return NULL;
    }
    return ticket;
}

static void vulpi_notification_set_app_name(const char *app_name) {
    const char *val = (app_name != NULL && app_name[0] != '\0') ? app_name : "Vulpi";
    snprintf(g_vulpi_notif_app_name, sizeof(g_vulpi_notif_app_name), "%s", val);
}
static void vulpi_notification_get_app_name(char *buf, int cap) {
    if (!buf || cap <= 0) return;
    snprintf(buf, (size_t)cap, "%s",
        g_vulpi_notif_app_name[0] != '\0' ? g_vulpi_notif_app_name : "Vulpi");
}
static void *vulpi_notification_show_with_app(const char *id, const char *title,
    const char *body, const char *action_label, const char *app_name) {
    (void)app_name;
    return vulpi_notification_show_ex(id, title, body, action_label);
}
static void *vulpi_notification_show(const char *title, const char *body) {
    return vulpi_notification_show_ex("", title, body, "");
}
static int vulpi_notification_state(void *handle) { (void)handle; return 1; }
static void vulpi_notification_close(void *handle) {
    VulpiNotificationTicket *ticket = (VulpiNotificationTicket *)handle;
    if (!ticket) return;
    vulpi_notification_remove(ticket);
    free(ticket);
}
#elif defined(__linux__)
#include <dlfcn.h>
#include <gio/gio.h>

typedef struct {
    guint32 dbus_id;
    char *app_id;
    char *activation_token;
} VulpiLinuxNotifEntry;

static GMutex g_vulpi_notif_mu;
static GHashTable *g_vulpi_notif_map = NULL;
static GDBusConnection *g_vulpi_notif_bus = NULL;
static guint g_vulpi_notif_action_sub = 0;
static guint g_vulpi_notif_token_sub = 0;

static void vulpi_linux_notif_entry_free(gpointer ptr) {
    VulpiLinuxNotifEntry *e = (VulpiLinuxNotifEntry *)ptr;
    if (!e) return;
    g_free(e->app_id);
    g_free(e->activation_token);
    g_free(e);
}

static void vulpi_linux_apply_startup_and_present(const char *token) {
    if (!g_vulpi_notif_focus_window) return;
    void *handle = dlopen(NULL, RTLD_LAZY);
    if (!handle) return;
    typedef void (*SetStartupFn)(void *, const char *);
    typedef void (*PresentFn)(void *);
    if (token && *token) {
        SetStartupFn set_startup = (SetStartupFn)dlsym(handle, "gtk_window_set_startup_id");
        if (set_startup) set_startup(g_vulpi_notif_focus_window, token);
    }
    PresentFn present = (PresentFn)dlsym(handle, "gtk_window_present");
    if (present) present(g_vulpi_notif_focus_window);
}

static void on_vulpi_notif_dbus_signal(GDBusConnection *conn, const gchar *sender_name,
    const gchar *object_path, const gchar *interface_name, const gchar *signal_name,
    GVariant *parameters, gpointer user_data) {
    (void)conn; (void)sender_name; (void)object_path; (void)interface_name; (void)user_data;
    if (!parameters) return;
    guint32 nid = 0;
    const gchar *arg = NULL;
    g_variant_get(parameters, "(u&s)", &nid, &arg);
    if (!arg) arg = "";
    if (g_strcmp0(signal_name, "ActivationToken") == 0) {
        g_mutex_lock(&g_vulpi_notif_mu);
        if (g_vulpi_notif_map) {
            VulpiLinuxNotifEntry *e = (VulpiLinuxNotifEntry *)g_hash_table_lookup(
                g_vulpi_notif_map, GUINT_TO_POINTER(nid));
            if (e) {
                g_free(e->activation_token);
                e->activation_token = g_strdup(arg);
            }
        }
        g_mutex_unlock(&g_vulpi_notif_mu);
        vulpi_linux_apply_startup_and_present(arg);
    } else if (g_strcmp0(signal_name, "ActionInvoked") == 0) {
        char *app_id = NULL;
        char *tok = NULL;
        g_mutex_lock(&g_vulpi_notif_mu);
        if (g_vulpi_notif_map) {
            VulpiLinuxNotifEntry *e = (VulpiLinuxNotifEntry *)g_hash_table_lookup(
                g_vulpi_notif_map, GUINT_TO_POINTER(nid));
            if (e) {
                app_id = g_strdup(e->app_id ? e->app_id : "");
                tok = g_strdup(e->activation_token ? e->activation_token : "");
                g_hash_table_remove(g_vulpi_notif_map, GUINT_TO_POINTER(nid));
            }
        }
        g_mutex_unlock(&g_vulpi_notif_mu);
        if (app_id != NULL) {
            vulpi_linux_apply_startup_and_present(tok);
            if (g_vulpi_notif_activated_cb) {
                g_vulpi_notif_activated_cb(app_id, arg, tok ? tok : "");
            }
        }
        g_free(app_id);
        g_free(tok);
    }
}

static GDBusConnection *vulpi_linux_ensure_notif_bus(void) {
    g_mutex_lock(&g_vulpi_notif_mu);
    if (!g_vulpi_notif_map) {
        g_vulpi_notif_map = g_hash_table_new_full(g_direct_hash, g_direct_equal,
            NULL, vulpi_linux_notif_entry_free);
    }
    if (!g_vulpi_notif_bus) {
        g_vulpi_notif_bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
        if (g_vulpi_notif_bus) {
            g_vulpi_notif_action_sub = g_dbus_connection_signal_subscribe(
                g_vulpi_notif_bus, "org.freedesktop.Notifications",
                "org.freedesktop.Notifications", "ActionInvoked",
                "/org/freedesktop/Notifications", NULL, G_DBUS_SIGNAL_FLAGS_NONE,
                on_vulpi_notif_dbus_signal, NULL, NULL);
            g_vulpi_notif_token_sub = g_dbus_connection_signal_subscribe(
                g_vulpi_notif_bus, "org.freedesktop.Notifications",
                "org.freedesktop.Notifications", "ActivationToken",
                "/org/freedesktop/Notifications", NULL, G_DBUS_SIGNAL_FLAGS_NONE,
                on_vulpi_notif_dbus_signal, NULL, NULL);
        }
    }
    GDBusConnection *bus = g_vulpi_notif_bus ? (GDBusConnection *)g_object_ref(g_vulpi_notif_bus) : NULL;
    g_mutex_unlock(&g_vulpi_notif_mu);
    return bus;
}

static void vulpi_notification_set_app_name(const char *app_name) {
    const char *val = (app_name != NULL && app_name[0] != '\0') ? app_name : "Vulpi";
    g_mutex_lock(&g_vulpi_notif_mu);
    snprintf(g_vulpi_notif_app_name, sizeof(g_vulpi_notif_app_name), "%s", val);
    g_mutex_unlock(&g_vulpi_notif_mu);
}

static void vulpi_notification_get_app_name(char *buf, int cap) {
    if (!buf || cap <= 0) return;
    g_mutex_lock(&g_vulpi_notif_mu);
    snprintf(buf, (size_t)cap, "%s",
        g_vulpi_notif_app_name[0] != '\0' ? g_vulpi_notif_app_name : "Vulpi");
    g_mutex_unlock(&g_vulpi_notif_mu);
}

static void *vulpi_notification_show_with_app(const char *id, const char *title,
    const char *body, const char *action_label, const char *app_name) {
    if (!g_utf8_validate(title, -1, NULL) || !g_utf8_validate(body, -1, NULL)) return NULL;
    char resolved_app[128] = {0};
    if (app_name != NULL && app_name[0] != '\0') {
        snprintf(resolved_app, sizeof(resolved_app), "%s", app_name);
    } else {
        vulpi_notification_get_app_name(resolved_app, (int)sizeof(resolved_app));
    }
    if (!g_utf8_validate(resolved_app, -1, NULL)) return NULL;
    // Allocate the ticket before asking the desktop service to submit.
    int *ticket = (int *)calloc(1, sizeof(int));
    if (!ticket) return NULL;
    GDBusConnection *bus = vulpi_linux_ensure_notif_bus();
    if (!bus) { free(ticket); return NULL; }
    char *escaped = g_markup_escape_text(body, -1);
    const char *act_label = (action_label && *action_label) ? action_label : "Open";
    const char *actions[] = {"default", act_label, NULL};
    GVariant *reply = g_dbus_connection_call_sync(bus,
        "org.freedesktop.Notifications", "/org/freedesktop/Notifications",
        "org.freedesktop.Notifications", "Notify",
        g_variant_new("(susss@as@a{sv}i)", resolved_app, (guint32)0, "", title, escaped,
            g_variant_new_strv(actions, 2),
            g_variant_new_array(G_VARIANT_TYPE("{sv}"), NULL, 0), -1),
        G_VARIANT_TYPE("(u)"), G_DBUS_CALL_FLAGS_NONE, 5000, NULL, NULL);
    g_free(escaped);
    g_object_unref(bus);
    if (!reply) { free(ticket); return NULL; }
    guint32 nid = 0;
    g_variant_get(reply, "(u)", &nid);
    g_variant_unref(reply);
    if (nid != 0) {
        g_mutex_lock(&g_vulpi_notif_mu);
        if (g_vulpi_notif_map) {
            VulpiLinuxNotifEntry *entry = g_new0(VulpiLinuxNotifEntry, 1);
            entry->dbus_id = nid;
            entry->app_id = g_strdup((id && *id) ? id : "");
            if (g_hash_table_size(g_vulpi_notif_map) > 256) {
                g_hash_table_remove_all(g_vulpi_notif_map);
            }
            g_hash_table_insert(g_vulpi_notif_map, GUINT_TO_POINTER(nid), entry);
        }
        g_mutex_unlock(&g_vulpi_notif_mu);
    }
    *ticket = 1;
    return ticket;
}

static void *vulpi_notification_show_ex(const char *id, const char *title,
    const char *body, const char *action_label) {
    return vulpi_notification_show_with_app(id, title, body, action_label, NULL);
}

static void *vulpi_notification_show(const char *title, const char *body) {
    return vulpi_notification_show_ex("", title, body, "");
}
static int vulpi_notification_state(void *handle) { return *(int *)handle; }
static void vulpi_notification_close(void *handle) { free(handle); }
#endif
#endif
