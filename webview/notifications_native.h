// Native notification ABI with click activation and Wayland xdg-activation.
// A successful call owns a submission ticket; no backend guarantees
// presentation (OS permissions and settings apply).
#ifndef VULPI_NOTIFICATIONS_NATIVE_H
#define VULPI_NOTIFICATIONS_NATIVE_H
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef void (*VulpiNotificationActivatedFn)(const char *id, const char *action, const char *token, int already_focused);
typedef void (*VulpiNotificationClosedFn)(const char *id, unsigned int reason);
typedef void (*VulpiNotificationStateFn)(const char *id, int state, const char *error_msg);
typedef void (*VulpiNotificationReplyFn)(const char *id, const char *action, const char *input_value);

static VulpiNotificationActivatedFn g_vulpi_notif_activated_cb = NULL;
static VulpiNotificationClosedFn g_vulpi_notif_closed_cb = NULL;
static VulpiNotificationStateFn g_vulpi_notif_state_cb = NULL;
static VulpiNotificationReplyFn g_vulpi_notif_reply_cb = NULL;
static void *g_vulpi_notif_focus_window = NULL;
static char g_vulpi_notif_app_name[128] = "Vulpi";
static char g_vulpi_notif_click_actions[256] = "default";

static void vulpi_notification_set_activated_cb(void *cb) {
    g_vulpi_notif_activated_cb = (VulpiNotificationActivatedFn)cb;
}

static void vulpi_notification_set_closed_cb(void *cb) {
    g_vulpi_notif_closed_cb = (VulpiNotificationClosedFn)cb;
}

static void vulpi_notification_set_state_cb(void *cb) {
    g_vulpi_notif_state_cb = (VulpiNotificationStateFn)cb;
}

static void vulpi_notification_set_reply_cb(void *cb) {
    g_vulpi_notif_reply_cb = (VulpiNotificationReplyFn)cb;
}

static void vulpi_notification_set_focus_window(void *win) {
    g_vulpi_notif_focus_window = win;
}

static void vulpi_notification_set_click_actions(const char *actions_csv) {
    const char *val = (actions_csv != NULL && actions_csv[0] != '\0') ? actions_csv : "default";
    snprintf(g_vulpi_notif_click_actions, sizeof(g_vulpi_notif_click_actions), "%s", val);
}

static int vulpi_notification_action_matches(const char *filter_csv, const char *action) {
    const char *act = (action != NULL && action[0] != '\0') ? action : "default";
    const char *csv = (filter_csv != NULL && filter_csv[0] != '\0') ? filter_csv : "default";
    if (strcmp(csv, "*") == 0) return 1;
    const char *p = csv;
    while (*p) {
        const char *comma = strchr(p, ',');
        size_t len = comma ? (size_t)(comma - p) : strlen(p); // DevSkim: ignore DS140021 (NUL-terminated CSV filter)
        if (len == 1 && p[0] == '*') return 1;
        if (len > 0 && strlen(act) == len && strncmp(p, act, len) == 0) { // DevSkim: ignore DS140021 (NUL-terminated action id)
            return 1;
        }
        if (!comma) break;
        p = comma + 1;
    }
    return 0;
}

#if defined(_WIN32)
#include <windows.h>
#include <shellapi.h>
#define VULPI_NOTIFICATION_MESSAGE (WM_APP + 42)
typedef struct {
    HWND window;
    NOTIFYICONDATAW icon;
    HICON custom_balloon_icon;
    char id[256];
    char click_actions[256];
} VulpiNotificationTicket;

static void vulpi_notification_remove(VulpiNotificationTicket *ticket) {
    HWND window = ticket->window;
    if (!window) return;
    ticket->window = NULL;
    KillTimer(window, 1);
    Shell_NotifyIconW(NIM_DELETE, &ticket->icon);
    if (ticket->custom_balloon_icon) {
        DestroyIcon(ticket->custom_balloon_icon);
        ticket->custom_balloon_icon = NULL;
    }
    SetWindowLongPtrW(window, GWLP_USERDATA, 0);
    DestroyWindow(window);
}

static int vulpi_notification_focus_win32(void) {
    HWND target = (HWND)g_vulpi_notif_focus_window;
    if (!target || !IsWindow(target)) {
        target = FindWindowW(L"VulpiWebView2Window", NULL);
    }
    if (target && IsWindow(target)) {
        if (IsIconic(target)) ShowWindow(target, SW_RESTORE);
        SetForegroundWindow(target);
        return 1;
    }
    return 0;
}

static LRESULT CALLBACK vulpi_notification_wndproc(HWND window, UINT msg,
    WPARAM wparam, LPARAM lparam) {
    VulpiNotificationTicket *ticket =
        (VulpiNotificationTicket *)GetWindowLongPtrW(window, GWLP_USERDATA);
    if (ticket && msg == VULPI_NOTIFICATION_MESSAGE && lparam == NIN_BALLOONUSERCLICK) {
        if (vulpi_notification_action_matches(ticket->click_actions, "default")) {
            char id_copy[256] = {0};
            snprintf(id_copy, sizeof(id_copy), "%s", ticket->id);
            int focused = vulpi_notification_focus_win32();
            if (g_vulpi_notif_activated_cb) {
                g_vulpi_notif_activated_cb(id_copy, "default", "", focused);
            }
        }
        vulpi_notification_remove(ticket);
        return 0;
    }
    if (ticket && ((msg == WM_TIMER && wparam == 1) ||
        (msg == VULPI_NOTIFICATION_MESSAGE && (lparam == NIN_BALLOONHIDE ||
        lparam == NIN_BALLOONTIMEOUT)))) {
        char id_copy[256] = {0};
        snprintf(id_copy, sizeof(id_copy), "%s", ticket->id);
        unsigned int reason = (lparam == NIN_BALLOONTIMEOUT || msg == WM_TIMER) ? 1u : 2u;
        vulpi_notification_remove(ticket);
        if (g_vulpi_notif_closed_cb) {
            g_vulpi_notif_closed_cb(id_copy, reason);
        }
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
    snprintf(ticket->click_actions, sizeof(ticket->click_actions), "%s",
        g_vulpi_notif_click_actions[0] != '\0' ? g_vulpi_notif_click_actions : "default");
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
        if (g_vulpi_notif_state_cb) {
            g_vulpi_notif_state_cb(ticket->id, -1, "Windows shell notification submission failed");
        }
        vulpi_notification_remove(ticket); free(ticket); return NULL;
    }
    if (g_vulpi_notif_state_cb) {
        g_vulpi_notif_state_cb(ticket->id, 1, "");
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
static void vulpi_win32_play_sound_async(const char *sound) {
    if (!sound || !*sound || strcmp(sound, "default") == 0) return;
    typedef BOOL (WINAPI *PlaySoundWFn)(LPCWSTR, HMODULE, DWORD);
    HMODULE winmm = LoadLibraryW(L"winmm.dll");
    if (!winmm) return;
    PlaySoundWFn play_fn = (PlaySoundWFn)GetProcAddress(winmm, "PlaySoundW");
    if (play_fn) {
        wchar_t wpath[512] = {0};
        if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, sound, -1, wpath, 512) > 0) {
            // SND_ASYNC (0x1) | SND_NODEFAULT (0x2) | SND_FILENAME (0x20000)
            play_fn(wpath, NULL, 0x00020003u);
        }
    }
}

static void *vulpi_notification_show_rich(const char *id, const char *title,
    const char *body, const char *subtitle, const char *action_label, const char *app_name,
    const char *sound, const char *image, const char *group, const char *channel_id,
    const char *action_type_id, int silent, int ongoing) {
    (void)subtitle; (void)action_label; (void)app_name;
    (void)group; (void)channel_id; (void)action_type_id; (void)ongoing;
    VulpiNotificationTicket *ticket =
        (VulpiNotificationTicket *)calloc(1, sizeof(*ticket));
    if (!ticket) return NULL;
    if (id && *id) snprintf(ticket->id, sizeof(ticket->id), "%s", id);
    snprintf(ticket->click_actions, sizeof(ticket->click_actions), "%s",
        g_vulpi_notif_click_actions[0] != '\0' ? g_vulpi_notif_click_actions : "default");
    NOTIFYICONDATAW *icon = &ticket->icon;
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
    if (silent) {
        icon->dwInfoFlags |= NIIF_NOSOUND;
    }
    if (image && *image) {
        wchar_t wimg[1024] = {0};
        if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, image, -1, wimg, 1024) > 0) {
            HICON custom_ic = (HICON)LoadImageW(NULL, wimg, IMAGE_ICON, 0, 0,
                LR_LOADFROMFILE | LR_DEFAULTSIZE);
            if (custom_ic) {
                ticket->custom_balloon_icon = custom_ic;
                icon->hBalloonIcon = custom_ic;
                icon->dwInfoFlags = (icon->dwInfoFlags & ~NIIF_INFO) | NIIF_USER | NIIF_LARGE_ICON;
            }
        }
    }
    if (!Shell_NotifyIconW(NIM_MODIFY, icon) || !SetTimer(window, 1, 30000, NULL)) {
        if (g_vulpi_notif_state_cb) {
            g_vulpi_notif_state_cb(ticket->id, -1, "Windows shell notification submission failed");
        }
        vulpi_notification_remove(ticket); free(ticket); return NULL;
    }
    if (!silent && sound && *sound) {
        vulpi_win32_play_sound_async(sound);
    }
    if (g_vulpi_notif_state_cb) {
        g_vulpi_notif_state_cb(ticket->id, 1, "");
    }
    return ticket;
}

static int vulpi_notification_close_id(const char *id) {
    (void)id;
    return 0;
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
static const char *vulpi_notification_error(void *handle) { (void)handle; return ""; }
static void vulpi_notification_close(void *handle) {
    VulpiNotificationTicket *ticket = (VulpiNotificationTicket *)handle;
    if (!ticket) return;
    vulpi_notification_remove(ticket);
    free(ticket);
}
#elif defined(__linux__)
#include <dlfcn.h>
#include <gio/gio.h>

#define VULPI_LINUX_NOTIF_MAX_ACTIVE 256

typedef struct {
    guint32 dbus_id;
    char *app_id;
    char *activation_token;
    char *click_actions;
} VulpiLinuxNotifEntry;

typedef struct {
    volatile gint refcount;
    volatile gint state; // 0 = pending, 1 = submitted, -1 = failed
    char *app_id;
    char *click_actions;
    char *resolved_app;
    char *title;
    char *raw_body;
    char *action_label;
    char *sound;
    char *image;
    char *group;
    int silent;
    int ongoing;
    char *error_msg;
} VulpiLinuxNotifTicket;

typedef struct {
    char *app_id;
    char *action;
    char *token;
} VulpiLinuxPresentCtx;

static GMutex g_vulpi_notif_mu;
static GHashTable *g_vulpi_notif_map = NULL;
static guint32 g_vulpi_notif_fifo[VULPI_LINUX_NOTIF_MAX_ACTIVE];
static int g_vulpi_notif_fifo_head = 0;
static int g_vulpi_notif_fifo_count = 0;
static GDBusConnection *g_vulpi_notif_bus = NULL;
static guint g_vulpi_notif_action_sub = 0;
static guint g_vulpi_notif_token_sub = 0;
static guint g_vulpi_notif_closed_sub = 0;
static int g_vulpi_notif_caps_state = 0; // 0=unchecked, 1=in_flight, 2=checked
static int g_vulpi_notif_supports_markup = 0;
static GPtrArray *g_vulpi_notif_caps_waiters = NULL;

static void vulpi_linux_notif_entry_free(gpointer ptr) {
    VulpiLinuxNotifEntry *e = (VulpiLinuxNotifEntry *)ptr;
    if (!e) return;
    g_free(e->app_id);
    g_free(e->activation_token);
    g_free(e->click_actions);
    g_free(e);
}

static VulpiLinuxNotifTicket *vulpi_linux_notif_ticket_ref(VulpiLinuxNotifTicket *t) {
    if (t) g_atomic_int_inc(&t->refcount);
    return t;
}

static void vulpi_linux_notif_ticket_unref(VulpiLinuxNotifTicket *t) {
    if (!t) return;
    if (g_atomic_int_dec_and_test(&t->refcount)) {
        g_free(t->app_id);
        g_free(t->click_actions);
        g_free(t->resolved_app);
        g_free(t->title);
        g_free(t->raw_body);
        g_free(t->action_label);
        g_free(t->sound);
        g_free(t->image);
        g_free(t->group);
        g_free(t->error_msg);
        g_free(t);
    }
}

static void vulpi_linux_notif_track_locked(guint32 nid, const char *app_id, const char *click_actions) {
    if (nid == 0 || !g_vulpi_notif_map) return;
    if (g_hash_table_contains(g_vulpi_notif_map, GUINT_TO_POINTER(nid))) {
        g_hash_table_remove(g_vulpi_notif_map, GUINT_TO_POINTER(nid));
    }
    while (g_hash_table_size(g_vulpi_notif_map) >= VULPI_LINUX_NOTIF_MAX_ACTIVE &&
           g_vulpi_notif_fifo_count > 0) {
        guint32 oldest = g_vulpi_notif_fifo[g_vulpi_notif_fifo_head];
        g_vulpi_notif_fifo_head = (g_vulpi_notif_fifo_head + 1) % VULPI_LINUX_NOTIF_MAX_ACTIVE;
        g_vulpi_notif_fifo_count--;
        g_hash_table_remove(g_vulpi_notif_map, GUINT_TO_POINTER(oldest));
    }
    VulpiLinuxNotifEntry *entry = g_new0(VulpiLinuxNotifEntry, 1);
    entry->dbus_id = nid;
    entry->app_id = g_strdup((app_id && *app_id) ? app_id : "");
    entry->click_actions = g_strdup((click_actions && *click_actions) ? click_actions : "default");
    g_hash_table_insert(g_vulpi_notif_map, GUINT_TO_POINTER(nid), entry);
    if (g_vulpi_notif_fifo_count < VULPI_LINUX_NOTIF_MAX_ACTIVE) {
        int tail = (g_vulpi_notif_fifo_head + g_vulpi_notif_fifo_count) % VULPI_LINUX_NOTIF_MAX_ACTIVE;
        g_vulpi_notif_fifo[tail] = nid;
        g_vulpi_notif_fifo_count++;
    }
}

static int vulpi_linux_is_wayland_display(void *handle) {
    typedef void *(*GetDisplayFn)(void *);
    typedef int (*IsWaylandFn)(void *);
    if (handle && g_vulpi_notif_focus_window) {
        GetDisplayFn get_disp = (GetDisplayFn)dlsym(handle, "gtk_widget_get_display");
        IsWaylandFn is_wl = (IsWaylandFn)dlsym(handle, "gdk_wayland_display_get_type");
        if (get_disp && is_wl) {
            void *disp = get_disp(g_vulpi_notif_focus_window);
            if (disp && g_type_check_instance_is_a((GTypeInstance *)disp, (GType)is_wl(NULL))) {
                return 1;
            }
        }
    }
    const char *wl_env = getenv("WAYLAND_DISPLAY"); // DevSkim: ignore DS154189 (read-only Linux display env check)
    const char *gdk_env = getenv("GDK_BACKEND"); // DevSkim: ignore DS154189 (read-only Linux display env check)
    if (gdk_env && g_ascii_strcasecmp(gdk_env, "x11") == 0) return 0;
    return (wl_env != NULL && wl_env[0] != '\0') ? 1 : 0;
}

static int vulpi_linux_apply_startup_and_present_now(const char *token) {
    if (!g_vulpi_notif_focus_window) return 0;
    void *handle = dlopen(NULL, RTLD_LAZY);
    if (!handle) return 0;
    typedef void (*SetStartupFn)(void *, const char *);
    typedef void (*PresentFn)(void *);
    int has_token = (token != NULL && token[0] != '\0');
    int focused = 0;
    if (has_token) {
        SetStartupFn set_startup = (SetStartupFn)dlsym(handle, "gtk_window_set_startup_id");
        if (set_startup) {
            set_startup(g_vulpi_notif_focus_window, token);
            focused = 1;
        }
    }
    // Skip gtk_window_present on Wayland when an activation token is already set
    // to avoid KWin / Wayland compositor focus-stealing rejection (DESK-2).
    if (!(has_token && vulpi_linux_is_wayland_display(handle))) {
        PresentFn present = (PresentFn)dlsym(handle, "gtk_window_present");
        if (present) {
            present(g_vulpi_notif_focus_window);
            focused = 1;
        }
    }
    dlclose(handle);
    return focused;
}

static gboolean vulpi_linux_present_idle_cb(gpointer data) {
    VulpiLinuxPresentCtx *ctx = (VulpiLinuxPresentCtx *)data;
    if (ctx) {
        int focused = vulpi_linux_apply_startup_and_present_now(ctx->token ? ctx->token : "");
        if (g_vulpi_notif_activated_cb) {
            g_vulpi_notif_activated_cb(ctx->app_id ? ctx->app_id : "",
                ctx->action ? ctx->action : "default",
                ctx->token ? ctx->token : "",
                focused);
        }
        g_free(ctx->app_id);
        g_free(ctx->action);
        g_free(ctx->token);
        g_free(ctx);
    }
    return G_SOURCE_REMOVE;
}

static void vulpi_linux_schedule_present_and_notify(const char *app_id, const char *action, const char *token) {
    VulpiLinuxPresentCtx *ctx = g_new0(VulpiLinuxPresentCtx, 1);
    ctx->app_id = g_strdup(app_id ? app_id : "");
    ctx->action = g_strdup((action && *action) ? action : "default");
    ctx->token = g_strdup(token ? token : "");
    g_idle_add(vulpi_linux_present_idle_cb, ctx);
}

static void on_vulpi_notif_dbus_signal(GDBusConnection *conn, const gchar *sender_name,
    const gchar *object_path, const gchar *interface_name, const gchar *signal_name,
    GVariant *parameters, gpointer user_data) {
    (void)conn; (void)sender_name; (void)object_path; (void)interface_name; (void)user_data;
    if (!parameters) return;
    if (g_strcmp0(signal_name, "NotificationClosed") == 0) {
        guint32 nid = 0;
        guint32 reason = 0;
        if (!g_variant_is_of_type(parameters, G_VARIANT_TYPE("(uu)"))) return;
        g_variant_get(parameters, "(uu)", &nid, &reason);
        char *app_id = NULL;
        g_mutex_lock(&g_vulpi_notif_mu);
        if (g_vulpi_notif_map) {
            VulpiLinuxNotifEntry *e = (VulpiLinuxNotifEntry *)g_hash_table_lookup(
                g_vulpi_notif_map, GUINT_TO_POINTER(nid));
            if (e) {
                app_id = g_strdup(e->app_id ? e->app_id : "");
            }
            g_hash_table_remove(g_vulpi_notif_map, GUINT_TO_POINTER(nid));
        }
        g_mutex_unlock(&g_vulpi_notif_mu);
        if (app_id != NULL && g_vulpi_notif_closed_cb) {
            g_vulpi_notif_closed_cb(app_id, (unsigned int)reason);
        }
        g_free(app_id);
        return;
    }
    if (!g_variant_is_of_type(parameters, G_VARIANT_TYPE("(us)"))) return;
    guint32 nid = 0;
    const gchar *arg = NULL;
    g_variant_get(parameters, "(u&s)", &nid, &arg);
    if (!arg) arg = "";
    if (g_strcmp0(signal_name, "ActivationToken") == 0) {
        // Store the token only if `nid` belongs to our active notifications; never
        // present on foreign IDs or prior to `ActionInvoked`.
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
    } else if (g_strcmp0(signal_name, "ActionInvoked") == 0) {
        char *app_id = NULL;
        char *tok = NULL;
        int matched = 0;
        g_mutex_lock(&g_vulpi_notif_mu);
        if (g_vulpi_notif_map) {
            VulpiLinuxNotifEntry *e = (VulpiLinuxNotifEntry *)g_hash_table_lookup(
                g_vulpi_notif_map, GUINT_TO_POINTER(nid));
            if (e && vulpi_notification_action_matches(e->click_actions, arg)) {
                matched = 1;
                app_id = g_strdup(e->app_id ? e->app_id : "");
                tok = g_strdup(e->activation_token ? e->activation_token : "");
                g_hash_table_remove(g_vulpi_notif_map, GUINT_TO_POINTER(nid));
            }
        }
        g_mutex_unlock(&g_vulpi_notif_mu);
        if (matched && app_id != NULL) {
            vulpi_linux_schedule_present_and_notify(app_id, arg, tok);
        }
        g_free(app_id);
        g_free(tok);
    }
}

static void vulpi_linux_subscribe_bus_locked(GDBusConnection *bus) {
    if (!g_vulpi_notif_map) {
        g_vulpi_notif_map = g_hash_table_new_full(g_direct_hash, g_direct_equal,
            NULL, vulpi_linux_notif_entry_free);
    }
    if (!g_vulpi_notif_bus && bus) {
        g_vulpi_notif_bus = (GDBusConnection *)g_object_ref(bus);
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
        g_vulpi_notif_closed_sub = g_dbus_connection_signal_subscribe(
            g_vulpi_notif_bus, "org.freedesktop.Notifications",
            "org.freedesktop.Notifications", "NotificationClosed",
            "/org/freedesktop/Notifications", NULL, G_DBUS_SIGNAL_FLAGS_NONE,
            on_vulpi_notif_dbus_signal, NULL, NULL);
    }
}

static void vulpi_linux_emit_state(const char *app_id, int state, const char *err_msg) {
    if (g_vulpi_notif_state_cb != NULL) {
        g_vulpi_notif_state_cb(app_id ? app_id : "", state, err_msg ? err_msg : "");
    }
}

static void on_vulpi_notify_finished(GObject *source, GAsyncResult *res, gpointer user_data) {
    VulpiLinuxNotifTicket *ticket = (VulpiLinuxNotifTicket *)user_data;
    GDBusConnection *conn = G_DBUS_CONNECTION(source);
    GError *err = NULL;
    GVariant *reply = g_dbus_connection_call_finish(conn, res, &err);
    if (!reply) {
        const char *msg = (err && err->message) ? err->message : "notification submission failed";
        g_mutex_lock(&g_vulpi_notif_mu);
        g_free(ticket->error_msg);
        ticket->error_msg = g_strdup(msg);
        char *err_copy = g_strdup(ticket->error_msg);
        g_mutex_unlock(&g_vulpi_notif_mu);
        if (err != NULL) g_error_free(err);
        g_atomic_int_set(&ticket->state, -1);
        vulpi_linux_emit_state(ticket->app_id, -1, err_copy);
        g_free(err_copy);
        vulpi_linux_notif_ticket_unref(ticket);
        return;
    }
    if (err != NULL) g_error_free(err);
    guint32 nid = 0;
    if (g_variant_is_of_type(reply, G_VARIANT_TYPE("(u)"))) {
        g_variant_get(reply, "(u)", &nid);
    }
    g_variant_unref(reply);
    if (nid != 0) {
        g_mutex_lock(&g_vulpi_notif_mu);
        vulpi_linux_notif_track_locked(nid, ticket->app_id, ticket->click_actions);
        g_mutex_unlock(&g_vulpi_notif_mu);
    }
    g_atomic_int_set(&ticket->state, 1);
    vulpi_linux_emit_state(ticket->app_id, 1, "");
    vulpi_linux_notif_ticket_unref(ticket);
}

static void vulpi_linux_send_notify_now(GDBusConnection *bus, VulpiLinuxNotifTicket *ticket, int use_markup) {
    const char *act_label = (ticket->action_label && *ticket->action_label)
        ? ticket->action_label : "Open";
    const char *actions[] = {"default", act_label, NULL};
    char *body_text = use_markup
        ? g_markup_escape_text(ticket->raw_body ? ticket->raw_body : "", -1)
        : g_strdup(ticket->raw_body ? ticket->raw_body : "");
    GVariantBuilder hints;
    g_variant_builder_init(&hints, G_VARIANT_TYPE("a{sv}"));
    if (ticket->silent) {
        g_variant_builder_add(&hints, "{sv}", "suppress-sound", g_variant_new_boolean(TRUE));
    } else if (ticket->sound && *ticket->sound && strcmp(ticket->sound, "default") != 0) {
        if (strchr(ticket->sound, '/') != NULL) {
            g_variant_builder_add(&hints, "{sv}", "sound-file", g_variant_new_string(ticket->sound));
        } else {
            g_variant_builder_add(&hints, "{sv}", "sound-name", g_variant_new_string(ticket->sound));
        }
    }
    if (ticket->image && *ticket->image) {
        g_variant_builder_add(&hints, "{sv}", "image-path", g_variant_new_string(ticket->image));
    }
    if (ticket->group && *ticket->group) {
        g_variant_builder_add(&hints, "{sv}", "category", g_variant_new_string(ticket->group));
    }
    if (ticket->ongoing) {
        g_variant_builder_add(&hints, "{sv}", "resident", g_variant_new_boolean(TRUE));
    }
    g_dbus_connection_call(bus,
        "org.freedesktop.Notifications", "/org/freedesktop/Notifications",
        "org.freedesktop.Notifications", "Notify",
        g_variant_new("(susss@as@a{sv}i)",
            ticket->resolved_app ? ticket->resolved_app : "Vulpi",
            (guint32)0, "",
            ticket->title ? ticket->title : "",
            body_text ? body_text : "",
            g_variant_new_strv(actions, 2),
            g_variant_builder_end(&hints), -1),
        G_VARIANT_TYPE("(u)"), G_DBUS_CALL_FLAGS_NONE, 5000, NULL,
        on_vulpi_notify_finished, ticket);
    g_free(body_text);
}

static void on_vulpi_caps_finished(GObject *source, GAsyncResult *res, gpointer user_data) {
    GDBusConnection *conn = G_DBUS_CONNECTION(source);
    GDBusConnection *bus = (GDBusConnection *)user_data;
    GError *err = NULL;
    GVariant *caps = g_dbus_connection_call_finish(conn, res, &err);
    if (err != NULL) {
        g_error_free(err);
    }
    int supports = 0;
    if (caps != NULL) {
        GVariantIter *iter = NULL;
        const gchar *cap = NULL;
        g_variant_get(caps, "(as)", &iter);
        while (g_variant_iter_loop(iter, "&s", &cap)) {
            if (g_strcmp0(cap, "body-markup") == 0) {
                supports = 1;
                break;
            }
        }
        if (iter) g_variant_iter_free(iter);
        g_variant_unref(caps);
    }
    GPtrArray *waiters = NULL;
    g_mutex_lock(&g_vulpi_notif_mu);
    g_vulpi_notif_supports_markup = supports;
    g_vulpi_notif_caps_state = 2;
    waiters = g_vulpi_notif_caps_waiters;
    g_vulpi_notif_caps_waiters = NULL;
    g_mutex_unlock(&g_vulpi_notif_mu);

    if (waiters != NULL) {
        for (guint i = 0; i < waiters->len; ++i) {
            VulpiLinuxNotifTicket *t = (VulpiLinuxNotifTicket *)g_ptr_array_index(waiters, i);
            vulpi_linux_send_notify_now(bus, t, supports);
        }
        g_ptr_array_free(waiters, TRUE);
    }
    if (bus != NULL) {
        g_object_unref(bus);
    }
}

static void vulpi_linux_send_notify_async(GDBusConnection *bus, VulpiLinuxNotifTicket *ticket) {
    int need_caps_query = 0;
    int cached_markup = 0;
    int send_immediately = 0;
    g_mutex_lock(&g_vulpi_notif_mu);
    if (g_vulpi_notif_caps_state == 2) {
        cached_markup = g_vulpi_notif_supports_markup;
        send_immediately = 1;
    } else {
        if (g_vulpi_notif_caps_waiters == NULL) {
            g_vulpi_notif_caps_waiters = g_ptr_array_new();
        }
        g_ptr_array_add(g_vulpi_notif_caps_waiters, ticket);
        if (g_vulpi_notif_caps_state == 0) {
            g_vulpi_notif_caps_state = 1;
            need_caps_query = 1;
        }
    }
    g_mutex_unlock(&g_vulpi_notif_mu);

    if (send_immediately) {
        vulpi_linux_send_notify_now(bus, ticket, cached_markup);
        return;
    }
    if (need_caps_query) {
        // Asynchronous GetCapabilities avoids blocking the UI thread on slow daemons (#233).
        g_dbus_connection_call(bus,
            "org.freedesktop.Notifications", "/org/freedesktop/Notifications",
            "org.freedesktop.Notifications", "GetCapabilities",
            NULL, G_VARIANT_TYPE("(as)"), G_DBUS_CALL_FLAGS_NONE, 1000, NULL,
            on_vulpi_caps_finished, g_object_ref(bus));
    }
}

static void on_vulpi_bus_ready(GObject *source, GAsyncResult *res, gpointer user_data) {
    (void)source;
    VulpiLinuxNotifTicket *ticket = (VulpiLinuxNotifTicket *)user_data;
    GError *err = NULL;
    GDBusConnection *bus = g_bus_get_finish(res, &err);
    if (!bus) {
        const char *msg = (err && err->message) ? err->message : "session D-Bus unavailable";
        g_mutex_lock(&g_vulpi_notif_mu);
        g_free(ticket->error_msg);
        ticket->error_msg = g_strdup(msg);
        char *err_copy = g_strdup(ticket->error_msg);
        g_mutex_unlock(&g_vulpi_notif_mu);
        if (err != NULL) g_error_free(err);
        g_atomic_int_set(&ticket->state, -1);
        vulpi_linux_emit_state(ticket->app_id, -1, err_copy);
        g_free(err_copy);
        vulpi_linux_notif_ticket_unref(ticket);
        return;
    }
    if (err != NULL) g_error_free(err);
    g_mutex_lock(&g_vulpi_notif_mu);
    vulpi_linux_subscribe_bus_locked(bus);
    GDBusConnection *active_bus = g_vulpi_notif_bus
        ? (GDBusConnection *)g_object_ref(g_vulpi_notif_bus) : NULL;
    g_mutex_unlock(&g_vulpi_notif_mu);
    g_object_unref(bus);
    if (!active_bus) {
        g_mutex_lock(&g_vulpi_notif_mu);
        g_free(ticket->error_msg);
        ticket->error_msg = g_strdup("session D-Bus connection lost");
        char *err_copy = g_strdup(ticket->error_msg);
        g_mutex_unlock(&g_vulpi_notif_mu);
        g_atomic_int_set(&ticket->state, -1);
        vulpi_linux_emit_state(ticket->app_id, -1, err_copy);
        g_free(err_copy);
        vulpi_linux_notif_ticket_unref(ticket);
        return;
    }
    vulpi_linux_send_notify_async(active_bus, ticket);
    g_object_unref(active_bus);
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

static void *vulpi_notification_show_rich(const char *id, const char *title,
    const char *body, const char *subtitle, const char *action_label, const char *app_name,
    const char *sound, const char *image, const char *group, const char *channel_id,
    const char *action_type_id, int silent, int ongoing) {
    (void)subtitle; (void)channel_id; (void)action_type_id;
    const char *safe_title = title ? title : "";
    const char *safe_body = body ? body : "";
    if (!g_utf8_validate(safe_title, -1, NULL) || !g_utf8_validate(safe_body, -1, NULL)) return NULL;
    char resolved_app[128] = {0};
    if (app_name != NULL && app_name[0] != '\0') {
        snprintf(resolved_app, sizeof(resolved_app), "%s", app_name);
    } else {
        vulpi_notification_get_app_name(resolved_app, (int)sizeof(resolved_app));
    }
    if (!g_utf8_validate(resolved_app, -1, NULL)) return NULL;
    VulpiLinuxNotifTicket *ticket = g_new0(VulpiLinuxNotifTicket, 1);
    if (!ticket) return NULL;
    ticket->refcount = 1;
    ticket->state = 0;
    ticket->app_id = g_strdup((id && *id) ? id : "");
    ticket->resolved_app = g_strdup(resolved_app);
    ticket->title = g_strdup(safe_title);
    ticket->raw_body = g_strdup(safe_body);
    ticket->action_label = g_strdup((action_label && *action_label) ? action_label : "");
    ticket->sound = g_strdup((sound && *sound) ? sound : "");
    ticket->image = g_strdup((image && *image) ? image : "");
    ticket->group = g_strdup((group && *group) ? group : "");
    ticket->silent = silent ? 1 : 0;
    ticket->ongoing = ongoing ? 1 : 0;
    g_mutex_lock(&g_vulpi_notif_mu);
    ticket->click_actions = g_strdup(
        g_vulpi_notif_click_actions[0] != '\0' ? g_vulpi_notif_click_actions : "default");
    if (!g_vulpi_notif_map) {
        g_vulpi_notif_map = g_hash_table_new_full(g_direct_hash, g_direct_equal,
            NULL, vulpi_linux_notif_entry_free);
    }
    GDBusConnection *bus = g_vulpi_notif_bus
        ? (GDBusConnection *)g_object_ref(g_vulpi_notif_bus) : NULL;
    g_mutex_unlock(&g_vulpi_notif_mu);
    vulpi_linux_notif_ticket_ref(ticket);
    if (bus) {
        vulpi_linux_send_notify_async(bus, ticket);
        g_object_unref(bus);
    } else {
        g_bus_get(G_BUS_TYPE_SESSION, NULL, on_vulpi_bus_ready, ticket);
    }
    return (void *)ticket;
}

static int vulpi_notification_close_id(const char *id) {
    if (!id || !*id) return 0;
    guint32 target_nid = 0;
    GDBusConnection *bus = NULL;
    g_mutex_lock(&g_vulpi_notif_mu);
    if (g_vulpi_notif_map && g_vulpi_notif_bus) {
        GHashTableIter iter;
        gpointer key = NULL, val = NULL;
        g_hash_table_iter_init(&iter, g_vulpi_notif_map);
        while (g_hash_table_iter_next(&iter, &key, &val)) {
            VulpiLinuxNotifEntry *e = (VulpiLinuxNotifEntry *)val;
            if (e && e->app_id && strcmp(e->app_id, id) == 0) {
                target_nid = e->dbus_id;
                g_hash_table_iter_remove(&iter);
                bus = (GDBusConnection *)g_object_ref(g_vulpi_notif_bus);
                break;
            }
        }
    }
    g_mutex_unlock(&g_vulpi_notif_mu);
    if (target_nid != 0 && bus != NULL) {
        g_dbus_connection_call(bus,
            "org.freedesktop.Notifications", "/org/freedesktop/Notifications",
            "org.freedesktop.Notifications", "CloseNotification",
            g_variant_new("(u)", target_nid),
            NULL, G_DBUS_CALL_FLAGS_NONE, 2000, NULL, NULL, NULL);
        g_object_unref(bus);
        return 1;
    }
    if (bus != NULL) g_object_unref(bus);
    return 0;
}

static void *vulpi_notification_show_with_app(const char *id, const char *title,
    const char *body, const char *action_label, const char *app_name) {
    return vulpi_notification_show_rich(id, title, body, "", action_label, app_name,
        "", "", "", "", "", 0, 0);
}

static void *vulpi_notification_show_ex(const char *id, const char *title,
    const char *body, const char *action_label) {
    return vulpi_notification_show_with_app(id, title, body, action_label, NULL);
}

static void *vulpi_notification_show(const char *title, const char *body) {
    return vulpi_notification_show_ex("", title, body, "");
}

static int vulpi_notification_state(void *handle) {
    VulpiLinuxNotifTicket *ticket = (VulpiLinuxNotifTicket *)handle;
    if (!ticket) return -1;
    return g_atomic_int_get(&ticket->state);
}

static const char *vulpi_notification_error(void *handle) {
    VulpiLinuxNotifTicket *ticket = (VulpiLinuxNotifTicket *)handle;
    if (!ticket) return "";
    g_mutex_lock(&g_vulpi_notif_mu);
    const char *msg = ticket->error_msg ? ticket->error_msg : "";
    g_mutex_unlock(&g_vulpi_notif_mu);
    return msg;
}

static void vulpi_notification_close(void *handle) {
    VulpiLinuxNotifTicket *ticket = (VulpiLinuxNotifTicket *)handle;
    vulpi_linux_notif_ticket_unref(ticket);
}
#endif
#endif
