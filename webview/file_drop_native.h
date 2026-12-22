// Native file-only drop panel. Paths are queued for the trusted host;
// no path is opened, executed, or sent to JS here.
#ifndef VULPI_FILE_DROP_NATIVE_H
#define VULPI_FILE_DROP_NATIVE_H
#include <stdlib.h>
#include <string.h>

#define VULPI_DROP_INITIAL_CAPACITY 64
#define VULPI_DROP_MAX_CAPACITY 4096
#define VULPI_DROP_PATH_LIMIT 32768

typedef struct {
    char **paths;
    unsigned head, count, capacity, overflow_count;
} VulpiDropQueue;

static int vulpi_drop_grow(VulpiDropQueue *queue) {
    unsigned new_cap = queue->capacity == 0 ? VULPI_DROP_INITIAL_CAPACITY : queue->capacity * 2;
    if (new_cap > VULPI_DROP_MAX_CAPACITY) new_cap = VULPI_DROP_MAX_CAPACITY;
    if (new_cap <= queue->capacity) return 0;
    char **next = (char **)calloc(new_cap, sizeof(char *));
    if (!next) return 0;
    for (unsigned i = 0; i < queue->count; ++i) {
        next[i] = queue->paths[(queue->head + i) % queue->capacity];
    }
    free(queue->paths);
    queue->paths = next;
    queue->head = 0;
    queue->capacity = new_cap;
    return 1;
}

static int vulpi_drop_push(VulpiDropQueue *queue, const char *path) {
    if (!path || !*path) return 0;
    if (queue->count >= VULPI_DROP_MAX_CAPACITY) {
        ++queue->overflow_count;
        return 0;
    }
    size_t n = strnlen(path, VULPI_DROP_PATH_LIMIT + 1);
    if (n > VULPI_DROP_PATH_LIMIT) return 0;
    if (queue->count >= queue->capacity && !vulpi_drop_grow(queue)) {
        ++queue->overflow_count;
        return 0;
    }
    char *copy = (char *)calloc(n + 1, 1);
    if (!copy) return 0;
    for (size_t i = 0; i <= n; ++i) copy[i] = path[i];
    queue->paths[(queue->head + queue->count) % queue->capacity] = copy;
    ++queue->count;
    return 1;
}
static char *vulpi_drop_pop(VulpiDropQueue *queue) {
    if (!queue->count || !queue->paths) return NULL;
    char *path = queue->paths[queue->head];
    queue->paths[queue->head] = NULL;
    queue->head = (queue->head + 1) % queue->capacity;
    --queue->count;
    return path;
}
static void vulpi_drop_clear(VulpiDropQueue *queue) {
    while (queue->count) free(vulpi_drop_pop(queue));
    free(queue->paths);
    queue->paths = NULL;
    queue->head = 0;
    queue->capacity = 0;
    queue->overflow_count = 0;
}
static void vulpi_drop_free(char *path) { free(path); }

static void vulpi_dragged_file_paths_free(char **paths, int count) {
    if (!paths) return;
    for (int i = 0; i < count; ++i) {
        free(paths[i]);
    }
    free(paths);
}

#if defined(__APPLE__)
#import <Cocoa/Cocoa.h>
static char **vulpi_dragged_file_paths(int *out_count) {
    if (out_count) *out_count = 0;
    if (![NSThread isMainThread]) return NULL;
    @autoreleasepool {
        NSPasteboard *pb = [NSPasteboard pasteboardWithName:NSPasteboardNameDrag];
        if (!pb) return NULL;
        NSArray *urls = [pb readObjectsForClasses:@[[NSURL class]]
            options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}];
        if (!urls || urls.count == 0) return NULL;
        NSUInteger cap = urls.count;
        if (cap > VULPI_DROP_MAX_CAPACITY) cap = VULPI_DROP_MAX_CAPACITY;
        char **list = (char **)calloc(cap, sizeof(char *));
        if (!list) return NULL;
        int n = 0;
        for (NSURL *url in urls) {
            if (n >= (int)cap) break;
            if (!url.isFileURL || (url.host.length && ![url.host isEqualToString:@"localhost"])) continue; // DevSkim: ignore DS162092 (file://localhost URI host check)
            NSString *path = url.path;
            if (!path.isAbsolutePath) continue;
            const char *utf8 = path.UTF8String;
            if (!utf8 || !*utf8) continue;
            size_t len = strnlen(utf8, VULPI_DROP_PATH_LIMIT + 1);
            if (len > VULPI_DROP_PATH_LIMIT) continue;
            char *copy = (char *)calloc(len + 1, 1);
            if (!copy) continue;
            for (size_t j = 0; j <= len; ++j) copy[j] = utf8[j];
            list[n++] = copy;
        }
        if (n == 0) {
            free(list);
            return NULL;
        }
        if (out_count) *out_count = n;
        return list;
    }
}
#elif defined(__linux__)
#include <gtk/gtk.h>

static GMutex g_vulpi_linux_drag_mu;
static char **g_vulpi_linux_drag_paths = NULL;
static int g_vulpi_linux_drag_count = 0;
static int g_vulpi_linux_drag_cap = 0;

static void vulpi_linux_clear_dragged_paths(void) {
    g_mutex_lock(&g_vulpi_linux_drag_mu);
    for (int i = 0; i < g_vulpi_linux_drag_count; ++i) {
        free(g_vulpi_linux_drag_paths[i]);
        g_vulpi_linux_drag_paths[i] = NULL;
    }
    g_vulpi_linux_drag_count = 0;
    g_mutex_unlock(&g_vulpi_linux_drag_mu);
}

static void vulpi_linux_set_dragged_paths(const char * const *paths, int count) {
    g_mutex_lock(&g_vulpi_linux_drag_mu);
    for (int i = 0; i < g_vulpi_linux_drag_count; ++i) {
        free(g_vulpi_linux_drag_paths[i]);
        g_vulpi_linux_drag_paths[i] = NULL;
    }
    g_vulpi_linux_drag_count = 0;
    if (paths != NULL && count > 0) {
        int limit = count > VULPI_DROP_MAX_CAPACITY ? VULPI_DROP_MAX_CAPACITY : count;
        if (limit > g_vulpi_linux_drag_cap) {
            char **next = (char **)realloc(g_vulpi_linux_drag_paths, (size_t)limit * sizeof(char *));
            if (next) {
                g_vulpi_linux_drag_paths = next;
                g_vulpi_linux_drag_cap = limit;
            }
        }
        for (int i = 0; i < count && g_vulpi_linux_drag_count < g_vulpi_linux_drag_cap; ++i) {
            const char *p = paths[i];
            if (!p || !*p) continue;
            size_t len = strnlen(p, VULPI_DROP_PATH_LIMIT + 1);
            if (len > VULPI_DROP_PATH_LIMIT) continue;
            char *copy = (char *)calloc(len + 1, 1);
            if (!copy) continue;
            memcpy(copy, p, len); // DevSkim: ignore DS121708 (len bounded by strnlen <= VULPI_DROP_PATH_LIMIT)
            copy[len] = '\0';
            g_vulpi_linux_drag_paths[g_vulpi_linux_drag_count++] = copy;
        }
    }
    g_mutex_unlock(&g_vulpi_linux_drag_mu);
}

static char **vulpi_dragged_file_paths(int *out_count) {
    if (out_count) *out_count = 0;
    g_mutex_lock(&g_vulpi_linux_drag_mu);
    int n = g_vulpi_linux_drag_count;
    if (n <= 0) {
        g_mutex_unlock(&g_vulpi_linux_drag_mu);
        return NULL;
    }
    char **list = (char **)calloc((size_t)n, sizeof(char *));
    if (!list) {
        g_mutex_unlock(&g_vulpi_linux_drag_mu);
        return NULL;
    }
    int out_n = 0;
    for (int i = 0; i < n; ++i) {
        const char *src = g_vulpi_linux_drag_paths[i];
        if (!src || !*src) continue;
        size_t len = strnlen(src, VULPI_DROP_PATH_LIMIT + 1);
        if (len > VULPI_DROP_PATH_LIMIT) continue;
        char *copy = (char *)calloc(len + 1, 1);
        if (!copy) continue;
        memcpy(copy, src, len); // DevSkim: ignore DS121708 (len bounded by strnlen <= VULPI_DROP_PATH_LIMIT)
        copy[len] = '\0';
        list[out_n++] = copy;
    }
    g_mutex_unlock(&g_vulpi_linux_drag_mu);
    if (out_n == 0) {
        free(list);
        return NULL;
    }
    if (out_count) *out_count = out_n;
    return list;
}
#else
static char **vulpi_dragged_file_paths(int *out_count) {
    if (out_count) *out_count = 0;
    return NULL;
}
#endif

#if defined(_WIN32)
#include <windows.h>
#include <shellapi.h>
typedef struct {
    HWND window;
    VulpiDropQueue queue;
} VulpiDropPanel;

static void vulpi_drop_windows_files(VulpiDropPanel *panel, HDROP drop) {
    UINT count = DragQueryFileW(drop, 0xffffffff, NULL, 0);
    for (UINT i = 0; i < count; ++i) {
        if (panel->queue.count >= VULPI_DROP_MAX_CAPACITY) {
            panel->queue.overflow_count += (count - i);
            break;
        }
        UINT n = DragQueryFileW(drop, i, NULL, 0);
        if (!n || n > VULPI_DROP_PATH_LIMIT) continue;
        wchar_t *wide = (wchar_t *)calloc((size_t)n + 1, sizeof(wchar_t));
        if (!wide) break;
        if (DragQueryFileW(drop, i, wide, n + 1) == n) {
            // Accept local drive paths only, not UNC or device names.
            if (n >= 3 && ((wide[0] >= L'A' && wide[0] <= L'Z') ||
                (wide[0] >= L'a' && wide[0] <= L'z')) && wide[1] == L':' && wide[2] == L'\\') {
                int len = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS,
                    wide, -1, NULL, 0, NULL, NULL);
                if (len > 0 && len <= VULPI_DROP_PATH_LIMIT + 1) {
                    char *utf8 = (char *)calloc((size_t)len, 1);
                    if (utf8) {
                        if (WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS,
                            wide, -1, utf8, len, NULL, NULL)) vulpi_drop_push(&panel->queue, utf8);
                        free(utf8);
                    }
                }
            }
        }
        free(wide);
    }
    DragFinish(drop);
}
static LRESULT CALLBACK vulpi_drop_wndproc(HWND window, UINT msg, WPARAM wp, LPARAM lp) {
    VulpiDropPanel *panel = (VulpiDropPanel *)GetWindowLongPtrW(window, GWLP_USERDATA);
    if (msg == WM_DROPFILES) {
        if (panel) vulpi_drop_windows_files(panel, (HDROP)wp);
        else DragFinish((HDROP)wp);
        return 0;
    }
    if (msg == WM_CLOSE) { ShowWindow(window, SW_HIDE); return 0; }
    if (msg == WM_PAINT) {
        PAINTSTRUCT ps;
        HDC dc = BeginPaint(window, &ps);
        RECT rect;
        GetClientRect(window, &rect);
        DrawTextW(dc, L"Drop local files or folders here", -1, &rect,
            DT_CENTER | DT_VCENTER | DT_SINGLELINE);
        EndPaint(window, &ps);
        return 0;
    }
    return DefWindowProcW(window, msg, wp, lp);
}
static void *vulpi_drop_open(const char *title) {
    wchar_t caption[257];
    if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, title, -1, caption, 257))
        return NULL;
    HINSTANCE instance = GetModuleHandleW(NULL);
    WNDCLASSW wc = {0};
    wc.lpfnWndProc = vulpi_drop_wndproc;
    wc.hInstance = instance;
    wc.hbrBackground = (HBRUSH)(COLOR_WINDOW + 1);
    wc.hCursor = LoadCursorW(NULL, MAKEINTRESOURCEW(32512));
    wc.lpszClassName = L"VulpiFileDropPanel";
    if (!RegisterClassW(&wc) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) return NULL;
    VulpiDropPanel *panel = (VulpiDropPanel *)calloc(1, sizeof(*panel));
    if (!panel) return NULL;
    panel->window = CreateWindowExW(WS_EX_TOOLWINDOW, wc.lpszClassName, caption,
        WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU, CW_USEDEFAULT, CW_USEDEFAULT,
        420, 180, GetActiveWindow(), NULL, instance, NULL);
    if (!panel->window) { free(panel); return NULL; }
    SetWindowLongPtrW(panel->window, GWLP_USERDATA, (LONG_PTR)panel);
    DragAcceptFiles(panel->window, TRUE);
    ShowWindow(panel->window, SW_SHOW);
    return panel;
}
static char *vulpi_drop_take(void *handle) {
    return vulpi_drop_pop(&((VulpiDropPanel *)handle)->queue);
}
static int vulpi_drop_overflow_count(void *handle) {
    return handle ? (int)(((VulpiDropPanel *)handle)->queue.overflow_count) : 0;
}
static void vulpi_drop_close(void *handle) {
    VulpiDropPanel *panel = (VulpiDropPanel *)handle;
    if (IsWindow(panel->window)) {
        DragAcceptFiles(panel->window, FALSE);
        SetWindowLongPtrW(panel->window, GWLP_USERDATA, 0);
        DestroyWindow(panel->window);
    }
    vulpi_drop_clear(&panel->queue);
    free(panel);
}
#elif defined(__APPLE__)
#import <Cocoa/Cocoa.h>
@interface VulpiNativeDropView : NSView
@property(nonatomic, assign) VulpiDropQueue *queue;
@end
@implementation VulpiNativeDropView
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    if (!self.queue || self.queue->count >= VULPI_DROP_MAX_CAPACITY) return NSDragOperationNone;
    if ([sender.draggingPasteboard canReadObjectForClasses:@[[NSURL class]]
        options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}])
        return NSDragOperationCopy & sender.draggingSourceOperationMask;
    return NSDragOperationNone;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    if (!self.queue) return NO;
    NSArray *urls = [sender.draggingPasteboard readObjectsForClasses:@[[NSURL class]]
        options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}];
    BOOL accepted = NO;
    for (NSURL *url in urls) {
        if (self.queue->count >= VULPI_DROP_MAX_CAPACITY) {
            ++self.queue->overflow_count;
            continue;
        }
        if (!url.isFileURL || (url.host.length && ![url.host isEqualToString:@"localhost"])) continue; // DevSkim: ignore DS162092 (file://localhost URI host check)
        NSString *path = url.path;
        if (!path.isAbsolutePath) continue;
        const char *utf8 = path.UTF8String;
        if (utf8 && strnlen(utf8, VULPI_DROP_PATH_LIMIT + 1) == [path lengthOfBytesUsingEncoding:NSUTF8StringEncoding] &&
            vulpi_drop_push(self.queue, utf8)) accepted = YES;
    }
    return accepted;
}
@end

typedef struct {
    NSPanel *window;
    VulpiNativeDropView *view;
    VulpiDropQueue queue;
} VulpiDropPanel;

static void *vulpi_drop_open(const char *title) {
    if (![NSThread isMainThread] || CGMainDisplayID() == 0) return NULL;
    @autoreleasepool {
        [NSApplication sharedApplication];
        NSString *caption = [NSString stringWithUTF8String:title];
        if (!caption) return NULL;
        VulpiDropPanel *panel = (VulpiDropPanel *)calloc(1, sizeof(*panel));
        if (!panel) return NULL;
        NSRect frame = NSMakeRect(0, 0, 420, 150);
        panel->window = [[NSPanel alloc] initWithContentRect:frame
            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
            backing:NSBackingStoreBuffered defer:NO];
        panel->view = [[VulpiNativeDropView alloc] initWithFrame:frame];
        if (!panel->window || !panel->view) {
            [panel->window release]; [panel->view release]; free(panel); return NULL;
        }
        [panel->window setReleasedWhenClosed:NO];
        panel->window.title = caption;
        panel->view.queue = &panel->queue;
        [panel->view registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
        NSTextField *label = [NSTextField labelWithString:@"Drop local files or folders here"];
        label.frame = NSMakeRect(10, 60, 400, 25);
        label.alignment = NSTextAlignmentCenter;
        [panel->view addSubview:label];
        panel->window.contentView = panel->view;
        [panel->window center];
        [panel->window makeKeyAndOrderFront:nil];
        return panel;
    }
}
static char *vulpi_drop_take(void *handle) {
    return vulpi_drop_pop(&((VulpiDropPanel *)handle)->queue);
}
static int vulpi_drop_overflow_count(void *handle) {
    return handle ? (int)(((VulpiDropPanel *)handle)->queue.overflow_count) : 0;
}
static void vulpi_drop_close(void *handle) {
    VulpiDropPanel *panel = (VulpiDropPanel *)handle;
    panel->view.queue = NULL;
    [panel->view unregisterDraggedTypes];
    [panel->window close];
    [panel->window setContentView:nil];
    [panel->view release]; [panel->window release];
    vulpi_drop_clear(&panel->queue);
    free(panel);
}
#elif defined(__linux__)
#include <gtk/gtk.h>
typedef struct {
    GtkWidget *window;
    VulpiDropQueue queue;
} VulpiDropPanel;

static void vulpi_drop_received(GtkWidget *widget, GdkDragContext *context,
    gint x, gint y, GtkSelectionData *selection, guint info, guint time, gpointer data) {
    (void)x; (void)y; (void)info;
    VulpiDropPanel *panel = (VulpiDropPanel *)data;
    int probing = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(widget), "vulpi-panel-probing"));
    gchar **uris = gtk_selection_data_get_uris(selection);
    gboolean accepted = FALSE;
    if (uris) {
        if (probing) {
            unsigned uri_count = 0;
            while (uris[uri_count] && uri_count < VULPI_DROP_MAX_CAPACITY) ++uri_count;
            const char **tmp_paths = uri_count > 0 ? (const char **)calloc(uri_count, sizeof(char *)) : NULL;
            char **owned = uri_count > 0 ? (char **)calloc(uri_count, sizeof(char *)) : NULL;
            int n = 0;
            if (tmp_paths && owned) {
                for (unsigned i = 0; i < uri_count; ++i) {
                    gchar *host = NULL;
                    gchar *path = g_filename_from_uri(uris[i], &host, NULL);
                    if (path && (!host || !*host || !g_ascii_strcasecmp(host, "localhost")) && // DevSkim: ignore DS162092 (file://localhost URI host check)
                        g_path_is_absolute(path)) {
                        gchar *utf8 = g_filename_to_utf8(path, -1, NULL, NULL, NULL);
                        if (utf8 && *utf8) {
                            owned[n] = utf8;
                            tmp_paths[n] = utf8;
                            n++;
                        } else {
                            g_free(utf8);
                        }
                    }
                    g_free(host); g_free(path);
                }
            }
            vulpi_linux_set_dragged_paths(tmp_paths, n);
            for (int i = 0; i < n; ++i) g_free(owned[i]);
            free(owned);
            free((void *)tmp_paths);
            g_object_set_data(G_OBJECT(widget), "vulpi-panel-probing", GINT_TO_POINTER(0));
            g_strfreev(uris);
            return;
        }
        for (unsigned i = 0; uris[i]; ++i) {
            if (panel->queue.count >= VULPI_DROP_MAX_CAPACITY) {
                ++panel->queue.overflow_count;
                continue;
            }
            gchar *host = NULL;
            gchar *path = g_filename_from_uri(uris[i], &host, NULL);
            if (path && (!host || !*host || !g_ascii_strcasecmp(host, "localhost")) && // DevSkim: ignore DS162092 (file://localhost URI host check)
                g_path_is_absolute(path)) {
                gchar *utf8 = g_filename_to_utf8(path, -1, NULL, NULL, NULL);
                if (utf8 && vulpi_drop_push(&panel->queue, utf8)) accepted = TRUE;
                g_free(utf8);
            }
            g_free(host); g_free(path);
        }
        g_strfreev(uris);
    }
    vulpi_linux_clear_dragged_paths();
    g_object_set_data(G_OBJECT(widget), "vulpi-panel-active", GINT_TO_POINTER(0));
    gtk_drag_finish(context, accepted, FALSE, time);
}
static gboolean vulpi_drop_motion_cb(GtkWidget *widget, GdkDragContext *context,
    gint x, gint y, guint time, gpointer data) {
    (void)x; (void)y; (void)data;
    int active = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(widget), "vulpi-panel-active"));
    if (!active) {
        g_object_set_data(G_OBJECT(widget), "vulpi-panel-active", GINT_TO_POINTER(1));
        g_object_set_data(G_OBJECT(widget), "vulpi-panel-probing", GINT_TO_POINTER(1));
        GdkAtom uri_atom = gdk_atom_intern_static_string("text/uri-list");
        gtk_drag_get_data(widget, context, uri_atom, time);
    }
    return FALSE;
}
static void vulpi_drop_leave_cb(GtkWidget *widget, GdkDragContext *context,
    guint time, gpointer data) {
    (void)context; (void)time; (void)data;
    g_object_set_data(G_OBJECT(widget), "vulpi-panel-active", GINT_TO_POINTER(0));
    g_object_set_data(G_OBJECT(widget), "vulpi-panel-probing", GINT_TO_POINTER(0));
    vulpi_linux_clear_dragged_paths();
}
static gboolean vulpi_drop_hide(GtkWidget *window, GdkEvent *event, gpointer data) {
    (void)event; (void)data;
    gtk_widget_hide(window);
    return TRUE;
}
static void *vulpi_drop_open(const char *title) {
    if (!g_utf8_validate(title, -1, NULL) || !gtk_init_check(NULL, NULL)) return NULL;
    VulpiDropPanel *panel = (VulpiDropPanel *)calloc(1, sizeof(*panel));
    if (!panel) return NULL;
    panel->window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
    if (!panel->window) { free(panel); return NULL; }
    gtk_window_set_title(GTK_WINDOW(panel->window), title);
    gtk_window_set_default_size(GTK_WINDOW(panel->window), 420, 150);
    GtkWidget *label = gtk_label_new("Drop local files or folders here");
    gtk_container_add(GTK_CONTAINER(panel->window), label);
    GtkTargetEntry targets[] = {{(gchar *)"text/uri-list", 0, 0}};
    gtk_drag_dest_set(panel->window, GTK_DEST_DEFAULT_MOTION | GTK_DEST_DEFAULT_HIGHLIGHT |
        GTK_DEST_DEFAULT_DROP, targets, 1, GDK_ACTION_COPY);
    g_signal_connect(panel->window, "drag-motion", G_CALLBACK(vulpi_drop_motion_cb), panel);
    g_signal_connect(panel->window, "drag-leave", G_CALLBACK(vulpi_drop_leave_cb), panel);
    g_signal_connect(panel->window, "drag-data-received", G_CALLBACK(vulpi_drop_received), panel);
    g_signal_connect(panel->window, "delete-event", G_CALLBACK(vulpi_drop_hide), panel);
    gtk_widget_show_all(panel->window);
    return panel;
}
static char *vulpi_drop_take(void *handle) {
    return vulpi_drop_pop(&((VulpiDropPanel *)handle)->queue);
}
static int vulpi_drop_overflow_count(void *handle) {
    return handle ? (int)(((VulpiDropPanel *)handle)->queue.overflow_count) : 0;
}
static void vulpi_drop_close(void *handle) {
    VulpiDropPanel *panel = (VulpiDropPanel *)handle;
    gtk_drag_dest_unset(panel->window);
    gtk_widget_destroy(panel->window);
    vulpi_drop_clear(&panel->queue);
    free(panel);
}
#endif
#endif
