// GTK3 and WebKitGTK 4.1 native helpers for vulpi.webview (Linux).
#ifndef VULPI_WEBVIEW_LINUX_NATIVE_H
#define VULPI_WEBVIEW_LINUX_NATIVE_H

#include <dlfcn.h>
#include <gio/gio.h>
#include <glib-unix.h>
#include <gtk/gtk.h>
#include <signal.h>
#include <string.h>
#include <webkit2/webkit2.h>
#include "window_options_native.h"

static gboolean vulpi_gtk_supports_reply(void) {
    guint maj = webkit_get_major_version();
    guint min = webkit_get_minor_version();
    if (maj < 2 || (maj == 2 && min < 40)) {
        return FALSE;
    }
    void *self = dlopen(NULL, RTLD_LAZY);
    if (self == NULL) {
        self = dlopen("libwebkit2gtk-4.1.so.0", RTLD_LAZY | RTLD_LOCAL);
    }
    if (self == NULL) return FALSE;
    if (dlsym(self, "webkit_user_content_manager_register_script_message_handler_with_reply") == NULL) {
        void *lib = dlopen("libwebkit2gtk-4.1.so.0", RTLD_LAZY | RTLD_LOCAL);
        if (lib == NULL || dlsym(lib, "webkit_user_content_manager_register_script_message_handler_with_reply") == NULL) {
            return FALSE;
        }
        self = lib;
    }
    return dlsym(self, "webkit_script_message_reply_return_value") != NULL;
}

static gboolean vulpi_gtk_register_bridge(WebKitUserContentManager *manager, const char *name) {
    if (vulpi_gtk_supports_reply()) {
        typedef gboolean (*RegWithReplyFn)(WebKitUserContentManager *, const char *, const char *);
        RegWithReplyFn reg_fn = NULL;
        void *self = dlopen(NULL, RTLD_LAZY);
        if (self != NULL) {
            *(void **)(&reg_fn) = dlsym(self, "webkit_user_content_manager_register_script_message_handler_with_reply");
        }
        if (reg_fn == NULL) {
            void *lib = dlopen("libwebkit2gtk-4.1.so.0", RTLD_LAZY | RTLD_LOCAL);
            if (lib != NULL) {
                *(void **)(&reg_fn) = dlsym(lib, "webkit_user_content_manager_register_script_message_handler_with_reply");
            }
        }
        if (reg_fn != NULL) {
            return reg_fn(manager, name, NULL);
        }
    }
    return webkit_user_content_manager_register_script_message_handler(manager, name);
}

// Avoid a V allocation for the status prefix. For small replies GLib can
// store a copy inline. Transfer larger buffers without a second copy.
static GBytes *vulpi_gtk_reply_bytes(gboolean ok, const char *text, gsize len) {
    // V string lengths fit in a signed int. Reserve one more byte for status.
    if (len > G_MAXINT || (len && !text)) {
        static const char invalid[] = "-vulpi: invalid reply length";
        return g_bytes_new_static(invalid, sizeof invalid - 1);
    }
    char small[64];
    char *data = len < sizeof small ? small : g_malloc(len + 1);
    data[0] = ok ? '+' : '-';
    for (gsize i = 0; i < len; ++i) data[i + 1] = text[i];
    if (data == small) return g_bytes_new(small, len + 1);
    return g_bytes_new_take(data, len + 1);
}

static void vulpi_gtk_reply_string(JSCValue *value, void *reply, gboolean ok, const char *text, gsize len) {
    if (value == NULL || reply == NULL) return;
    typedef JSCValue *(*NewStrFromBytesFn)(JSCContext *, GBytes *);
    typedef void (*ReplyRetValFn)(void *, JSCValue *);
    typedef void (*ReplyRetErrFn)(void *, const char *);
    void *self = dlopen(NULL, RTLD_LAZY);
    NewStrFromBytesFn new_str = NULL;
    ReplyRetValFn ret_val = NULL;
    ReplyRetErrFn ret_err = NULL;
    if (self != NULL) {
        *(void **)(&new_str) = dlsym(self, "jsc_value_new_string_from_bytes");
        *(void **)(&ret_val) = dlsym(self, "webkit_script_message_reply_return_value");
        *(void **)(&ret_err) = dlsym(self, "webkit_script_message_reply_return_error_message");
    }
    if (ret_val == NULL) {
        void *lib = dlopen("libwebkit2gtk-4.1.so.0", RTLD_LAZY | RTLD_LOCAL);
        if (lib != NULL) {
            if (new_str == NULL) *(void **)(&new_str) = dlsym(lib, "jsc_value_new_string_from_bytes");
            *(void **)(&ret_val) = dlsym(lib, "webkit_script_message_reply_return_value");
            if (ret_err == NULL) *(void **)(&ret_err) = dlsym(lib, "webkit_script_message_reply_return_error_message");
        }
    }
    if (new_str == NULL) {
        void *jsc = dlopen("libjavascriptcoregtk-4.1.so.0", RTLD_LAZY | RTLD_LOCAL);
        if (jsc != NULL) {
            *(void **)(&new_str) = dlsym(jsc, "jsc_value_new_string_from_bytes");
        }
    }
    if (new_str != NULL && ret_val != NULL) {
        // Use an explicit length so embedded NULs survive the round trip.
        GBytes *bytes = vulpi_gtk_reply_bytes(ok, text, len);
        JSCValue *result = new_str(jsc_value_get_context(value), bytes);
        g_bytes_unref(bytes);
        if (result != NULL) {
            ret_val(reply, result);
            g_object_unref(result);
            return;
        }
    }
    if (!ok && ret_err != NULL) {
        ret_err(reply, text != NULL ? text : "vulpi: bridge error");
    }
}

static void vulpi_gtk_reply_undefined(JSCValue *value, void *reply) {
    if (value == NULL || reply == NULL) return;
    typedef void (*ReplyRetValFn)(void *, JSCValue *);
    ReplyRetValFn ret_val = NULL;
    void *self = dlopen(NULL, RTLD_LAZY);
    if (self != NULL) {
        *(void **)(&ret_val) = dlsym(self, "webkit_script_message_reply_return_value");
    }
    if (ret_val == NULL) {
        void *lib = dlopen("libwebkit2gtk-4.1.so.0", RTLD_LAZY | RTLD_LOCAL);
        if (lib != NULL) {
            *(void **)(&ret_val) = dlsym(lib, "webkit_script_message_reply_return_value");
        }
    }
    if (ret_val != NULL) {
        JSCContext *ctx = jsc_value_get_context(value);
        if (ctx != NULL) {
            JSCValue *undef = jsc_value_new_undefined(ctx);
            if (undef != NULL) {
                ret_val(reply, undef);
                g_object_unref(undef);
            }
        }
    }
}

typedef void (*VulpiLinuxFilterReadyFn)(void *user_data, int ok, const char *err_msg);
typedef void (*VulpiLinuxGeometryFn)(void *user_data, int is_resize, int a, int b);
typedef void (*VulpiLinuxDndFn)(void *user_data, int kind, const char * const *paths, int count, double x, double y);
typedef void (*VulpiLinuxHeaderFn)(void *user_data, const char *name, const char *value);
typedef void (*VulpiLinuxLoadFn)(void *user_data, int phase, const char *uri);
typedef void (*VulpiLinuxLoadFailedFn)(void *user_data, int provisional, const char *uri, const char *err_msg);
typedef void (*VulpiLinuxProcessTermFn)(void *user_data, const char *reason);
typedef int (*VulpiLinuxIdleFn)(void *user_data);
typedef void (*VulpiLinuxVoidFn)(void *user_data);

// --- Bounded GInputStream for O(1)-memory ranged file streaming ---
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

typedef struct _VulpiBoundedStream {
    GInputStream parent_instance;
    int fd;
    guint64 offset;
    guint64 remaining;
} VulpiBoundedStream;

typedef struct _VulpiBoundedStreamClass {
    GInputStreamClass parent_class;
} VulpiBoundedStreamClass;

G_DEFINE_TYPE(VulpiBoundedStream, vulpi_bounded_stream, G_TYPE_INPUT_STREAM)

static gssize vulpi_bounded_stream_read(GInputStream *stream, void *buffer, gsize count,
    GCancellable *cancellable, GError **error) {
    VulpiBoundedStream *self = (VulpiBoundedStream *)stream;
    if (self->remaining == 0 || count == 0) return 0;
    gsize to_read = (gsize)MIN(self->remaining, count);
    ssize_t n;
    do {
        if (g_cancellable_set_error_if_cancelled(cancellable, error)) return -1;
        n = pread(self->fd, buffer, to_read, (off_t)self->offset);
    } while (n < 0 && errno == EINTR);
    if (n < 0) {
        int code = errno;
        g_set_error_literal(error, G_IO_ERROR, g_io_error_from_errno(code), g_strerror(code));
        return -1;
    }
    self->offset += (guint64)n;
    self->remaining -= (guint64)n;
    return n;
}

static gboolean vulpi_bounded_stream_close(GInputStream *stream, GCancellable *cancellable,
    GError **error) {
    (void)cancellable;
    VulpiBoundedStream *self = (VulpiBoundedStream *)stream;
    int fd = self->fd;
    self->fd = -1;
    if (fd < 0 || close(fd) == 0) return TRUE;
    int code = errno;
    g_set_error_literal(error, G_IO_ERROR, g_io_error_from_errno(code), g_strerror(code));
    return FALSE;
}

static void vulpi_bounded_stream_init(VulpiBoundedStream *self) {
    self->fd = -1;
}

static void vulpi_bounded_stream_class_init(VulpiBoundedStreamClass *klass) {
    GInputStreamClass *istream_class = G_INPUT_STREAM_CLASS(klass);
    istream_class->read_fn = vulpi_bounded_stream_read;
    // GInputStream also invokes close_fn on disposal.
    istream_class->close_fn = vulpi_bounded_stream_close;
}

static void *vulpi_gtk_open_bounded_fd_stream(int fd, guint64 start, guint64 length) {
    if (fd < 0) return NULL;
    if (length == 0) {
        close(fd);
        return g_memory_input_stream_new_from_data(NULL, 0, NULL);
    }
    const guint64 max_offset = sizeof(off_t) >= 8 ? G_MAXINT64 : G_MAXINT32;
    if (start > max_offset || length - 1 > max_offset - start) {
        close(fd);
        return NULL;
    }
    struct stat info;
    if (fstat(fd, &info) != 0 || !S_ISREG(info.st_mode)) {
        close(fd);
        return NULL;
    }
    VulpiBoundedStream *wrapped = (VulpiBoundedStream *)g_object_new(vulpi_bounded_stream_get_type(), NULL);
    wrapped->fd = fd;
    wrapped->offset = start;
    wrapped->remaining = length;
    return (void *)wrapped;
}

static void *vulpi_gtk_open_bounded_file_stream_ex(const char *file_path, guint64 start,
    guint64 length, int nofollow, guint64 expected_dev, guint64 expected_ino) {
    if (file_path == NULL || file_path[0] == '\0') {
        return g_memory_input_stream_new_from_data(NULL, 0, NULL);
    }
    if (length == 0) {
        return g_memory_input_stream_new_from_data(NULL, 0, NULL);
    }
    // Every requested byte must have a representable positional offset.
    const guint64 max_offset = sizeof(off_t) >= 8 ? G_MAXINT64 : G_MAXINT32;
    if (start > max_offset || length - 1 > max_offset - start) return NULL;
    int flags = O_RDONLY | O_CLOEXEC | O_NONBLOCK;
    if (nofollow != 0) {
        flags |= O_NOFOLLOW;
    }
    int fd;
    do {
        fd = open(file_path, flags);
    } while (fd < 0 && errno == EINTR);
    if (fd < 0) return NULL;
    struct stat info;
    if (fstat(fd, &info) != 0 || !S_ISREG(info.st_mode)) {
        close(fd);
        return NULL;
    }
    if (nofollow != 0 && (expected_dev != 0 || expected_ino != 0)) {
        if ((guint64)info.st_dev != expected_dev || (guint64)info.st_ino != expected_ino) {
            close(fd);
            return NULL;
        }
    }
    VulpiBoundedStream *wrapped = (VulpiBoundedStream *)g_object_new(vulpi_bounded_stream_get_type(), NULL);
    wrapped->fd = fd;
    wrapped->offset = start;
    wrapped->remaining = length;
    return (void *)wrapped;
}

static void *vulpi_gtk_open_bounded_file_stream(const char *file_path, guint64 start, guint64 length) {
    return vulpi_gtk_open_bounded_file_stream_ex(file_path, start, length, 0, 0, 0);
}

// --- Pollable GInputStream for non-script native-to-JS event delivery ---
#define VULPI_EVENT_STREAM_MAX_BUFFERED (8U * 1024U * 1024U)

typedef struct _VulpiEventStream {
    GInputStream parent_instance;
    GMutex lock;
    GCond cond;
    GByteArray *buf;
    GList *sources;
    gboolean closed;
} VulpiEventStream;

typedef struct _VulpiEventStreamClass {
    GInputStreamClass parent_class;
} VulpiEventStreamClass;

typedef struct _VulpiEventPollSource {
    GSource base;
    VulpiEventStream *stream;
} VulpiEventPollSource;

static void vulpi_event_stream_pollable_iface_init(GPollableInputStreamInterface *iface);

G_DEFINE_TYPE_WITH_CODE(VulpiEventStream, vulpi_event_stream, G_TYPE_INPUT_STREAM,
    G_IMPLEMENT_INTERFACE(G_TYPE_POLLABLE_INPUT_STREAM, vulpi_event_stream_pollable_iface_init))

static gboolean vulpi_event_poll_prepare(GSource *source, gint *timeout) {
    VulpiEventPollSource *ps = (VulpiEventPollSource *)source;
    VulpiEventStream *s = ps->stream;
    g_mutex_lock(&s->lock);
    gboolean ready = (s->buf != NULL && s->buf->len > 0) || s->closed;
    g_mutex_unlock(&s->lock);
    if (timeout != NULL) *timeout = ready ? 0 : -1;
    return ready;
}

static gboolean vulpi_event_poll_check(GSource *source) {
    VulpiEventPollSource *ps = (VulpiEventPollSource *)source;
    VulpiEventStream *s = ps->stream;
    g_mutex_lock(&s->lock);
    gboolean ready = (s->buf != NULL && s->buf->len > 0) || s->closed;
    g_mutex_unlock(&s->lock);
    return ready;
}

static gboolean vulpi_event_poll_dispatch(GSource *source, GSourceFunc callback, gpointer user_data) {
    (void)source;
    if (callback != NULL) {
        return callback(user_data);
    }
    return G_SOURCE_CONTINUE;
}

static void vulpi_event_poll_finalize(GSource *source) {
    VulpiEventPollSource *ps = (VulpiEventPollSource *)source;
    VulpiEventStream *s = ps->stream;
    if (s != NULL) {
        g_mutex_lock(&s->lock);
        s->sources = g_list_remove(s->sources, source);
        g_mutex_unlock(&s->lock);
        g_object_unref(s);
        ps->stream = NULL;
    }
}

static GSourceFuncs g_vulpi_event_poll_funcs = {
    vulpi_event_poll_prepare,
    vulpi_event_poll_check,
    vulpi_event_poll_dispatch,
    vulpi_event_poll_finalize,
    NULL,
    NULL
};

static gboolean vulpi_event_stream_can_poll(GPollableInputStream *stream) {
    (void)stream;
    return TRUE;
}

static gboolean vulpi_event_stream_is_readable(GPollableInputStream *stream) {
    VulpiEventStream *self = (VulpiEventStream *)stream;
    g_mutex_lock(&self->lock);
    gboolean ready = (self->buf != NULL && self->buf->len > 0) || self->closed;
    g_mutex_unlock(&self->lock);
    return ready;
}

static GSource *vulpi_event_stream_create_source(GPollableInputStream *stream,
    GCancellable *cancellable) {
    VulpiEventStream *self = (VulpiEventStream *)stream;
    VulpiEventPollSource *ps = (VulpiEventPollSource *)g_source_new(&g_vulpi_event_poll_funcs,
        sizeof(VulpiEventPollSource));
    ps->stream = (VulpiEventStream *)g_object_ref(self);
    g_mutex_lock(&self->lock);
    self->sources = g_list_prepend(self->sources, (GSource *)ps);
    gboolean ready = (self->buf != NULL && self->buf->len > 0) || self->closed;
    g_source_set_ready_time((GSource *)ps, ready ? 0 : -1);
    g_mutex_unlock(&self->lock);
    GSource *base = g_pollable_source_new_full(stream, (GSource *)ps, cancellable);
    g_source_unref((GSource *)ps);
    return base;
}

static gssize vulpi_event_stream_read_nonblocking(GPollableInputStream *stream, void *buffer,
    gsize count, GError **error) {
    VulpiEventStream *self = (VulpiEventStream *)stream;
    g_mutex_lock(&self->lock);
    if (self->buf != NULL && self->buf->len > 0) {
        gsize n = (gsize)MIN(count, (gsize)self->buf->len);
        if (n > 0 && buffer != NULL) {
            memcpy(buffer, self->buf->data, n); // DevSkim: ignore DS121708 (n <= count and n <= self->buf->len)
            g_byte_array_remove_range(self->buf, 0, (guint)n);
        }
        if (self->buf->len == 0 && !self->closed) {
            for (GList *l = self->sources; l != NULL; l = l->next) {
                g_source_set_ready_time((GSource *)l->data, -1);
            }
        }
        g_mutex_unlock(&self->lock);
        return (gssize)n;
    }
    if (self->closed) {
        g_mutex_unlock(&self->lock);
        return 0;
    }
    g_mutex_unlock(&self->lock);
    g_set_error_literal(error, G_IO_ERROR, G_IO_ERROR_WOULD_BLOCK, "would block");
    return -1;
}

static void vulpi_event_stream_pollable_iface_init(GPollableInputStreamInterface *iface) {
    iface->can_poll = vulpi_event_stream_can_poll;
    iface->is_readable = vulpi_event_stream_is_readable;
    iface->create_source = vulpi_event_stream_create_source;
    iface->read_nonblocking = vulpi_event_stream_read_nonblocking;
}

static gssize vulpi_event_stream_read(GInputStream *stream, void *buffer, gsize count,
    GCancellable *cancellable, GError **error) {
    VulpiEventStream *self = (VulpiEventStream *)stream;
    g_mutex_lock(&self->lock);
    while (!self->closed && (self->buf == NULL || self->buf->len == 0)) {
        if (g_cancellable_set_error_if_cancelled(cancellable, error)) {
            g_mutex_unlock(&self->lock);
            return -1;
        }
        g_cond_wait_until(&self->cond, &self->lock, g_get_monotonic_time() + 50 * G_TIME_SPAN_MILLISECOND);
    }
    if (self->buf != NULL && self->buf->len > 0) {
        gsize n = (gsize)MIN(count, (gsize)self->buf->len);
        if (n > 0 && buffer != NULL) {
            memcpy(buffer, self->buf->data, n); // DevSkim: ignore DS121708 (n <= count and n <= self->buf->len)
            g_byte_array_remove_range(self->buf, 0, (guint)n);
        }
        g_mutex_unlock(&self->lock);
        return (gssize)n;
    }
    g_mutex_unlock(&self->lock);
    return 0;
}

static gboolean vulpi_event_stream_close(GInputStream *stream, GCancellable *cancellable,
    GError **error) {
    (void)cancellable;
    (void)error;
    VulpiEventStream *self = (VulpiEventStream *)stream;
    g_mutex_lock(&self->lock);
    self->closed = TRUE;
    for (GList *l = self->sources; l != NULL; l = l->next) {
        g_source_set_ready_time((GSource *)l->data, 0);
    }
    g_cond_broadcast(&self->cond);
    g_mutex_unlock(&self->lock);
    return TRUE;
}

static void vulpi_event_stream_finalize(GObject *obj) {
    VulpiEventStream *self = (VulpiEventStream *)obj;
    g_mutex_lock(&self->lock);
    if (self->buf != NULL) {
        g_byte_array_free(self->buf, TRUE);
        self->buf = NULL;
    }
    g_mutex_unlock(&self->lock);
    g_cond_clear(&self->cond);
    g_mutex_clear(&self->lock);
    G_OBJECT_CLASS(vulpi_event_stream_parent_class)->finalize(obj);
}

static void vulpi_event_stream_init(VulpiEventStream *self) {
    g_mutex_init(&self->lock);
    g_cond_init(&self->cond);
    self->buf = g_byte_array_new();
    self->sources = NULL;
    self->closed = FALSE;
}

static void vulpi_event_stream_class_init(VulpiEventStreamClass *klass) {
    GObjectClass *obj_class = G_OBJECT_CLASS(klass);
    obj_class->finalize = vulpi_event_stream_finalize;
    GInputStreamClass *istream_class = G_INPUT_STREAM_CLASS(klass);
    istream_class->read_fn = vulpi_event_stream_read;
    istream_class->close_fn = vulpi_event_stream_close;
}

static void *vulpi_gtk_event_stream_new(void) {
    return g_object_new(vulpi_event_stream_get_type(), NULL);
}

static int vulpi_gtk_event_stream_push(void *stream_ptr, const char *data, gsize len) {
    if (stream_ptr == NULL || data == NULL || len == 0) return 0;
    VulpiEventStream *self = (VulpiEventStream *)stream_ptr;
    g_mutex_lock(&self->lock);
    if (self->closed || self->buf == NULL || self->buf->len + len > VULPI_EVENT_STREAM_MAX_BUFFERED) {
        g_mutex_unlock(&self->lock);
        return 0;
    }
    g_byte_array_append(self->buf, (const guint8 *)data, (guint)len);
    for (GList *l = self->sources; l != NULL; l = l->next) {
        g_source_set_ready_time((GSource *)l->data, 0);
    }
    g_cond_broadcast(&self->cond);
    g_mutex_unlock(&self->lock);
    return 1;
}

static void vulpi_gtk_event_stream_close_and_unref(void *stream_ptr) {
    if (stream_ptr == NULL) return;
    VulpiEventStream *self = (VulpiEventStream *)stream_ptr;
    g_mutex_lock(&self->lock);
    self->closed = TRUE;
    for (GList *l = self->sources; l != NULL; l = l->next) {
        g_source_set_ready_time((GSource *)l->data, 0);
    }
    g_cond_broadcast(&self->cond);
    g_mutex_unlock(&self->lock);
    g_object_unref(self);
}

// --- Web content permission requests ---
//
// Codes: 1 geolocation, 2 notifications, 3 pointer lock, 4 device info,
// 5 media key system, 6 website data access, 100 + bitmask for user media
// (1 audio, 2 video, 4 display capture). 0 means unrecognised (deny).
static int vulpi_gtk_permission_kind(void *request) {
    if (request == NULL) return 0;
    if (WEBKIT_IS_GEOLOCATION_PERMISSION_REQUEST(request)) return 1;
    if (WEBKIT_IS_NOTIFICATION_PERMISSION_REQUEST(request)) return 2;
    if (WEBKIT_IS_USER_MEDIA_PERMISSION_REQUEST(request)) {
        WebKitUserMediaPermissionRequest *um = WEBKIT_USER_MEDIA_PERMISSION_REQUEST(request);
        int mask = 0;
        if (webkit_user_media_permission_is_for_audio_device(um)) mask |= 1;
        if (webkit_user_media_permission_is_for_video_device(um)) mask |= 2;
#if WEBKIT_CHECK_VERSION(2, 34, 0)
        if (webkit_user_media_permission_is_for_display_device(um)) mask |= 4;
#endif
        return mask == 0 ? 0 : 100 + mask;
    }
#if WEBKIT_CHECK_VERSION(2, 28, 0)
    if (WEBKIT_IS_POINTER_LOCK_PERMISSION_REQUEST(request)) return 3;
#endif
#if WEBKIT_CHECK_VERSION(2, 30, 0)
    if (WEBKIT_IS_DEVICE_INFO_PERMISSION_REQUEST(request)) return 4;
    if (WEBKIT_IS_WEBSITE_DATA_ACCESS_PERMISSION_REQUEST(request)) return 6;
#endif
#if WEBKIT_CHECK_VERSION(2, 32, 0)
    if (WEBKIT_IS_MEDIA_KEY_SYSTEM_PERMISSION_REQUEST(request)) return 5;
#endif
    return 0;
}

static void vulpi_gtk_permission_respond(void *request, int allow) {
    if (request == NULL) return;
    if (allow) {
        webkit_permission_request_allow(WEBKIT_PERMISSION_REQUEST(request));
    } else {
        webkit_permission_request_deny(WEBKIT_PERMISSION_REQUEST(request));
    }
}

// --- WebKitURIRequest inspection & settings hardening ---

static const char *vulpi_gtk_scheme_request_method(void *request) {
    if (request == NULL) return "GET";
#if WEBKIT_CHECK_VERSION(2, 36, 0)
    const char *m = webkit_uri_scheme_request_get_http_method(WEBKIT_URI_SCHEME_REQUEST(request));
    return (m != NULL && m[0] != '\0') ? m : "GET";
#else
    return "GET";
#endif
}

static const char *vulpi_gtk_scheme_request_header(void *request, const char *name) {
    if (request == NULL || name == NULL) return "";
#if WEBKIT_CHECK_VERSION(2, 36, 0)
    SoupMessageHeaders *hdrs = webkit_uri_scheme_request_get_http_headers(WEBKIT_URI_SCHEME_REQUEST(request));
    if (hdrs == NULL) return "";
    const char *val = soup_message_headers_get_one(hdrs, name);
    return val != NULL ? val : "";
#else
    (void)name;
    return "";
#endif
}

typedef struct VulpiHeaderForeachCtx {
    VulpiLinuxHeaderFn fn;
    void *user_data;
} VulpiHeaderForeachCtx;

#if WEBKIT_CHECK_VERSION(2, 36, 0)
static void vulpi_gtk_soup_header_cb(const char *name, const char *value, gpointer data) {
    VulpiHeaderForeachCtx *ctx = (VulpiHeaderForeachCtx *)data;
    if (ctx != NULL && ctx->fn != NULL && name != NULL) {
        ctx->fn(ctx->user_data, name, value != NULL ? value : "");
    }
}
#endif

static void vulpi_gtk_scheme_request_headers(void *request, VulpiLinuxHeaderFn fn, void *user_data) {
    if (request == NULL || fn == NULL) return;
#if WEBKIT_CHECK_VERSION(2, 36, 0)
    SoupMessageHeaders *hdrs = webkit_uri_scheme_request_get_http_headers(WEBKIT_URI_SCHEME_REQUEST(request));
    if (hdrs == NULL) return;
    VulpiHeaderForeachCtx ctx = { fn, user_data };
    soup_message_headers_foreach(hdrs, vulpi_gtk_soup_header_cb, &ctx);
#else
    (void)user_data;
#endif
}

static void *vulpi_gtk_scheme_request_view(void *request) {
    if (request == NULL) return NULL;
    return (void *)webkit_uri_scheme_request_get_web_view(WEBKIT_URI_SCHEME_REQUEST(request));
}

static int vulpi_gtk_scheme_request_frame_kind(void *request) {
    if (request == NULL) return 0;
    const char *dest = vulpi_gtk_scheme_request_header(request, "Sec-Fetch-Dest");
    if (dest != NULL && dest[0] != '\0') {
        if (g_ascii_strcasecmp(dest, "iframe") == 0 || g_ascii_strcasecmp(dest, "frame") == 0) {
            return 2;
        }
        if (g_ascii_strcasecmp(dest, "document") == 0) {
            return 1;
        }
    }
    return 0;
}

static const char *vulpi_gtk_gerror_message(void *err_ptr) {
    GError *err = (GError *)err_ptr;
    if (err == NULL) return NULL;
    if (g_error_matches(err, G_IO_ERROR, G_IO_ERROR_CANCELLED)) {
        return NULL;
    }
    return err->message != NULL ? err->message : "unknown error";
}

static void vulpi_gtk_set_prgname(const char *app_id) {
    if (app_id == NULL || app_id[0] == '\0') return;
    g_set_prgname(app_id);
}

static void *vulpi_gtk_create_web_context(const char *data_dir, const char *cache_dir) {
    gboolean has_data = (data_dir != NULL && data_dir[0] != '\0');
    gboolean has_cache = (cache_dir != NULL && cache_dir[0] != '\0');
    if (!has_data && !has_cache) {
        return NULL;
    }
    WebKitWebsiteDataManager *mgr = NULL;
    if (has_data && has_cache) {
        mgr = webkit_website_data_manager_new(
            "base-data-directory", data_dir,
            "base-cache-directory", cache_dir,
            NULL);
    } else if (has_data) {
        mgr = webkit_website_data_manager_new(
            "base-data-directory", data_dir,
            NULL);
    } else {
        mgr = webkit_website_data_manager_new(
            "base-cache-directory", cache_dir,
            NULL);
    }
    if (mgr == NULL) {
        return NULL;
    }
    WebKitWebContext *ctx = webkit_web_context_new_with_website_data_manager(mgr);
    g_object_unref(mgr);
    return (void *)ctx;
}

static void *vulpi_gtk_new_view_with_options(void *ctx_ptr, int controlled_by_automation,
    int autoplay) {
#if WEBKIT_CHECK_VERSION(2, 30, 0)
    WebKitWebsitePolicies *policies = webkit_website_policies_new_with_policies(
        "autoplay",
        autoplay != 0 ? WEBKIT_AUTOPLAY_ALLOW : WEBKIT_AUTOPLAY_ALLOW_WITHOUT_SOUND,
        NULL);
    void *view = NULL;
    if (ctx_ptr != NULL && controlled_by_automation) {
        view = g_object_new(WEBKIT_TYPE_WEB_VIEW,
            "web-context", WEBKIT_WEB_CONTEXT(ctx_ptr),
            "is-controlled-by-automation", TRUE,
            "website-policies", policies,
            NULL);
    } else if (ctx_ptr != NULL) {
        view = g_object_new(WEBKIT_TYPE_WEB_VIEW,
            "web-context", WEBKIT_WEB_CONTEXT(ctx_ptr),
            "website-policies", policies,
            NULL);
    } else if (controlled_by_automation) {
        view = g_object_new(WEBKIT_TYPE_WEB_VIEW,
            "is-controlled-by-automation", TRUE,
            "website-policies", policies,
            NULL);
    } else {
        view = g_object_new(WEBKIT_TYPE_WEB_VIEW,
            "website-policies", policies,
            NULL);
    }
    if (policies != NULL) {
        g_object_unref(policies);
    }
    return view;
#else
    (void)autoplay;
    if (ctx_ptr == NULL && !controlled_by_automation) {
        return (void *)webkit_web_view_new();
    }
    if (ctx_ptr != NULL && controlled_by_automation) {
        return g_object_new(WEBKIT_TYPE_WEB_VIEW,
            "web-context", WEBKIT_WEB_CONTEXT(ctx_ptr),
            "is-controlled-by-automation", TRUE,
            NULL);
    }
    if (ctx_ptr != NULL) {
        return (void *)webkit_web_view_new_with_context(WEBKIT_WEB_CONTEXT(ctx_ptr));
    }
    return g_object_new(WEBKIT_TYPE_WEB_VIEW,
        "is-controlled-by-automation", TRUE,
        NULL);
#endif
}

static void *vulpi_gtk_new_view_with_context(void *ctx_ptr, int controlled_by_automation) {
    return vulpi_gtk_new_view_with_options(ctx_ptr, controlled_by_automation, 0);
}

static void vulpi_gtk_settings_set_element_fullscreen(void *settings_ptr, int enabled) {
    if (settings_ptr == NULL) return;
    webkit_settings_set_enable_fullscreen(WEBKIT_SETTINGS(settings_ptr),
        enabled != 0 ? TRUE : FALSE);
}

static int vulpi_gtk_view_autoplay_policy(void *view_ptr) {
    if (view_ptr == NULL) return -1;
#if WEBKIT_CHECK_VERSION(2, 30, 0)
    WebKitWebsitePolicies *policies = webkit_web_view_get_website_policies(WEBKIT_WEB_VIEW(view_ptr));
    if (policies == NULL) return -1;
    return (int)webkit_website_policies_get_autoplay_policy(policies);
#else
    return -1;
#endif
}

static int vulpi_gtk_settings_element_fullscreen_enabled(void *settings_ptr) {
    if (settings_ptr == NULL) return -1;
    return webkit_settings_get_enable_fullscreen(WEBKIT_SETTINGS(settings_ptr)) ? 1 : 0;
}

static gboolean vulpi_gtk_idle_trampoline(gpointer data) {
    void **pair = (void **)data;
    if (pair == NULL) return G_SOURCE_REMOVE;
    VulpiLinuxIdleFn fn = (VulpiLinuxIdleFn)pair[0];
    void *user_data = pair[1];
    g_free(pair);
    if (fn != NULL) {
        return fn(user_data) ? G_SOURCE_CONTINUE : G_SOURCE_REMOVE;
    }
    return G_SOURCE_REMOVE;
}

static guint vulpi_gtk_idle_add(VulpiLinuxIdleFn fn, void *user_data) {
    if (fn == NULL) return 0;
    void **pair = g_new0(void *, 2);
    pair[0] = (void *)fn;
    pair[1] = user_data;
    return g_idle_add(vulpi_gtk_idle_trampoline, pair);
}

static void vulpi_gtk_on_automation_view_destroy(GtkWidget *widget, gpointer user_data) {
    WebKitWebContext *ctx = WEBKIT_WEB_CONTEXT(user_data);
    if (ctx == NULL) return;
    if (g_object_get_data(G_OBJECT(ctx), "vulpi-automation-view") == (gpointer)widget) {
        g_object_set_data(G_OBJECT(ctx), "vulpi-automation-view", NULL);
    }
}

static WebKitWebView *vulpi_gtk_on_create_web_view(WebKitAutomationSession *session,
    gpointer user_data) {
    (void)session;
    WebKitWebContext *ctx = WEBKIT_WEB_CONTEXT(user_data);
    if (ctx == NULL) return NULL;
    gpointer view = g_object_get_data(G_OBJECT(ctx), "vulpi-automation-view");
    if (view == NULL) return NULL;
    return WEBKIT_WEB_VIEW(view);
}

static void vulpi_gtk_on_automation_will_close(WebKitAutomationSession *session, gpointer user_data) {
    (void)session;
    WebKitWebContext *ctx = WEBKIT_WEB_CONTEXT(user_data);
    if (ctx == NULL) return;
    gpointer win = g_object_get_data(G_OBJECT(ctx), "vulpi-automation-window");
    if (win != NULL && GTK_IS_WINDOW(win)) {
        gtk_window_close(GTK_WINDOW(win));
    }
}

static void vulpi_gtk_on_view_close(WebKitWebView *view, gpointer user_data) {
    (void)view;
    GtkWindow *win = GTK_WINDOW(user_data);
    if (win != NULL && GTK_IS_WINDOW(win)) {
        gtk_window_close(win);
    }
}

static gulong vulpi_gtk_connect_view_close(void *view_ptr, void *win_ptr) {
    if (view_ptr == NULL || win_ptr == NULL) return 0;
    return g_signal_connect_data(view_ptr, "close",
        G_CALLBACK(vulpi_gtk_on_view_close), win_ptr, NULL, (GConnectFlags)0);
}

static void vulpi_gtk_on_automation_started(WebKitWebContext *ctx,
    WebKitAutomationSession *session, gpointer user_data) {
    (void)user_data;
    if (ctx == NULL || session == NULL) return;
    WebKitApplicationInfo *info = webkit_application_info_new();
    if (info != NULL) {
        const char *app_name = (const char *)g_object_get_data(G_OBJECT(ctx), "vulpi-automation-app");
        webkit_application_info_set_name(info,
            (app_name != NULL && app_name[0] != '\0') ? app_name : "Vulpi");
        webkit_application_info_set_version(info, 1, 0, 0);
        webkit_automation_session_set_application_info(session, info);
        webkit_application_info_unref(info);
    }
    g_signal_connect_data(session, "create-web-view",
        G_CALLBACK(vulpi_gtk_on_create_web_view), ctx, NULL, (GConnectFlags)0);
    if (g_object_get_data(G_OBJECT(ctx), "vulpi-automation-graceful-quit") != NULL &&
        g_signal_lookup("will-close", G_OBJECT_TYPE(session)) != 0) {
        g_signal_connect_data(session, "will-close",
            G_CALLBACK(vulpi_gtk_on_automation_will_close), ctx, NULL, (GConnectFlags)0);
    }
}

static void vulpi_gtk_set_automation_graceful_quit(void *ctx_ptr, int enabled) {
    if (ctx_ptr == NULL) return;
    g_object_set_data(G_OBJECT(ctx_ptr), "vulpi-automation-graceful-quit",
        enabled != 0 ? GINT_TO_POINTER(1) : NULL);
}

static void vulpi_gtk_set_automation_allowed(void *ctx, int allowed) {
    if (ctx == NULL) return;
    WebKitWebContext *wctx = WEBKIT_WEB_CONTEXT(ctx);
    webkit_web_context_set_automation_allowed(wctx, allowed != 0 ? TRUE : FALSE);
    if (allowed != 0 && g_object_get_data(G_OBJECT(wctx), "vulpi-automation-hooked") == NULL) {
        g_object_set_data(G_OBJECT(wctx), "vulpi-automation-hooked", GINT_TO_POINTER(1));
        g_signal_connect_data(wctx, "automation-started",
            G_CALLBACK(vulpi_gtk_on_automation_started), NULL, NULL, (GConnectFlags)0);
    }
}

static void *vulpi_gtk_new_automation_view(void *ctx_ptr) {
    if (ctx_ptr == NULL) {
        return g_object_new(WEBKIT_TYPE_WEB_VIEW,
            "is-controlled-by-automation", TRUE, NULL);
    }
    return g_object_new(WEBKIT_TYPE_WEB_VIEW,
        "web-context", WEBKIT_WEB_CONTEXT(ctx_ptr),
        "is-controlled-by-automation", TRUE, NULL);
}

static void vulpi_gtk_register_automation_view(void *ctx_ptr, void *view_ptr, const char *app_name) {
    if (ctx_ptr == NULL || view_ptr == NULL) return;
    GObject *ctx_obj = G_OBJECT(ctx_ptr);
    g_object_set_data(ctx_obj, "vulpi-automation-view", view_ptr);
    if (app_name != NULL && app_name[0] != '\0') {
        g_object_set_data_full(ctx_obj, "vulpi-automation-app", g_strdup(app_name), g_free);
    }
    if (g_object_get_data(G_OBJECT(view_ptr), "vulpi-automation-destroy-hooked") == NULL) {
        g_object_set_data(G_OBJECT(view_ptr), "vulpi-automation-destroy-hooked", GINT_TO_POINTER(1));
        g_signal_connect_data(view_ptr, "destroy",
            G_CALLBACK(vulpi_gtk_on_automation_view_destroy), ctx_ptr, NULL, (GConnectFlags)0);
    }
}

static void vulpi_gtk_register_automation_window(void *ctx_ptr, void *win_ptr) {
    if (ctx_ptr == NULL || win_ptr == NULL) return;
    g_object_set_data(G_OBJECT(ctx_ptr), "vulpi-automation-window", win_ptr);
}

static int vulpi_gtk_is_controlled_by_automation(void *view_ptr) {
    if (view_ptr == NULL) return 0;
    return webkit_web_view_is_controlled_by_automation(WEBKIT_WEB_VIEW(view_ptr)) ? 1 : 0;
}

static void *vulpi_gtk_webkit_dl_handle(void) {
    static void *cached = NULL;
    if (cached != NULL) return cached;
    void *self = dlopen(NULL, RTLD_LAZY);
    if (self != NULL &&
        (dlsym(self, "webkit_settings_get_all_features") != NULL ||
         dlsym(self, "webkit_settings_set_enable_webrtc") != NULL)) {
        cached = self;
        return cached;
    }
    void *lib = dlopen("libwebkit2gtk-4.1.so.0", RTLD_LAZY | RTLD_LOCAL);
    if (lib != NULL) {
        cached = lib;
        return cached;
    }
    return self;
}

static void *vulpi_gtk_find_feature_in_list(void *wk, void *all, const char *identifier) {
    if (wk == NULL || all == NULL || identifier == NULL || identifier[0] == '\0') return NULL;
    typedef gsize (*FeatureListGetLengthFn)(void *);
    typedef void *(*FeatureListGetFn)(void *, gsize);
    typedef const char *(*FeatureGetIdentifierFn)(void *);
    FeatureListGetLengthFn list_len = NULL;
    FeatureListGetFn list_get = NULL;
    FeatureGetIdentifierFn feat_id = NULL;
    *(void **)(&list_len) = dlsym(wk, "webkit_feature_list_get_length");
    *(void **)(&list_get) = dlsym(wk, "webkit_feature_list_get");
    *(void **)(&feat_id) = dlsym(wk, "webkit_feature_get_identifier");
    if (list_len == NULL || list_get == NULL || feat_id == NULL) return NULL;
    gsize n = list_len(all);
    for (gsize i = 0; i < n; i++) {
        void *f = list_get(all, i);
        if (f == NULL) continue;
        const char *id = feat_id(f);
        if (id != NULL && strcmp(id, identifier) == 0) {
            return f;
        }
    }
    return NULL;
}

static int vulpi_gtk_feature_enabled(void *settings_ptr, const char *feature_name) {
    if (settings_ptr == NULL || feature_name == NULL || feature_name[0] == '\0') return -1;
    typedef void *(*GetAllFeaturesFn)(void);
    typedef void (*FeatureListUnrefFn)(void *);
    typedef gboolean (*GetFeatureEnabledFn)(void *, void *);
    void *wk = vulpi_gtk_webkit_dl_handle();
    if (wk == NULL) return -1;
    GetAllFeaturesFn get_all = NULL;
    FeatureListUnrefFn list_unref = NULL;
    GetFeatureEnabledFn get_feat = NULL;
    *(void **)(&get_all) = dlsym(wk, "webkit_settings_get_all_features");
    *(void **)(&list_unref) = dlsym(wk, "webkit_feature_list_unref");
    *(void **)(&get_feat) = dlsym(wk, "webkit_settings_get_feature_enabled");
    if (get_all == NULL || list_unref == NULL || get_feat == NULL) {
        return -1;
    }
    void *all = get_all();
    if (all == NULL) return -1;
    int res = -1;
    void *f = vulpi_gtk_find_feature_in_list(wk, all, feature_name);
    if (f != NULL) {
        res = get_feat(settings_ptr, f) ? 1 : 0;
    }
    list_unref(all);
    return res;
}

static gboolean vulpi_gtk_dns_prefetch_deprecated(void) {
    guint maj = webkit_get_major_version();
    guint min = webkit_get_minor_version();
    return (maj > 2 || (maj == 2 && min >= 38)) ? TRUE : FALSE;
}

static int vulpi_gtk_dns_prefetch_enabled(void *settings_ptr) {
    if (settings_ptr == NULL) return -1;
    if (vulpi_gtk_dns_prefetch_deprecated()) return 0;
    typedef gboolean (*GetEnableDnsPrefetchFn)(void *);
    void *wk = vulpi_gtk_webkit_dl_handle();
    if (wk == NULL) return -1;
    GetEnableDnsPrefetchFn get_dns = NULL;
    *(void **)(&get_dns) = dlsym(wk, "webkit_settings_get_enable_dns_prefetching");
    if (get_dns == NULL) return -1;
    return get_dns(settings_ptr) ? 1 : 0;
}

static int vulpi_gtk_settings_harden_with_features(void *settings_ptr, int disable_preconnect,
    int disable_webrtc, const char *preconnect_feature, const char *webrtc_feature) {
    if (settings_ptr == NULL) return 0;
    typedef void (*SetEnableWebrtcFn)(void *, gboolean);
    typedef gboolean (*GetEnableWebrtcFn)(void *);
    typedef void (*SetEnableDnsPrefetchFn)(void *, gboolean);
    typedef gboolean (*GetEnableDnsPrefetchFn)(void *);
    typedef void *(*GetAllFeaturesFn)(void);
    typedef gsize (*FeatureListGetLengthFn)(void *);
    typedef void *(*FeatureListGetFn)(void *, gsize);
    typedef const char *(*FeatureGetIdentifierFn)(void *);
    typedef void (*FeatureListUnrefFn)(void *);
    typedef void (*SetFeatureEnabledFn)(void *, void *, gboolean);
    typedef gboolean (*GetFeatureEnabledFn)(void *, void *);
    void *wk = vulpi_gtk_webkit_dl_handle();
    if (wk == NULL) return 0;
    const char *req_preconnect = (preconnect_feature != NULL && preconnect_feature[0] != '\0')
        ? preconnect_feature
        : "LinkPreconnect";
    const char *req_webrtc = (webrtc_feature != NULL && webrtc_feature[0] != '\0')
        ? webrtc_feature
        : "PeerConnectionEnabled";
    int dns_ok = 0;
    int webrtc_setting_found = 0;
    int webrtc_setting_ok = 0;
    if (disable_preconnect) {
        if (vulpi_gtk_dns_prefetch_deprecated()) {
            dns_ok = 1;
        } else {
            SetEnableDnsPrefetchFn set_dns = NULL;
            GetEnableDnsPrefetchFn get_dns = NULL;
            *(void **)(&set_dns) = dlsym(wk, "webkit_settings_set_enable_dns_prefetching");
            *(void **)(&get_dns) = dlsym(wk, "webkit_settings_get_enable_dns_prefetching");
            if (set_dns != NULL && get_dns != NULL) {
                set_dns(settings_ptr, FALSE);
                dns_ok = !get_dns(settings_ptr) ? 1 : 0;
            }
        }
    }
    if (disable_webrtc) {
        SetEnableWebrtcFn set_webrtc = NULL;
        GetEnableWebrtcFn get_webrtc = NULL;
        *(void **)(&set_webrtc) = dlsym(wk, "webkit_settings_set_enable_webrtc");
        *(void **)(&get_webrtc) = dlsym(wk, "webkit_settings_get_enable_webrtc");
        if (set_webrtc != NULL && get_webrtc != NULL) {
            webrtc_setting_found = 1;
            set_webrtc(settings_ptr, FALSE);
            webrtc_setting_ok = !get_webrtc(settings_ptr) ? 1 : 0;
        }
    }
    int preconnect_feat_found = 0;
    int preconnect_feats_all_off = 1;
    int webrtc_feat_found = 0;
    int webrtc_feats_all_off = 1;
    int has_feature_api = 0;
    GetAllFeaturesFn get_all = NULL;
    FeatureListGetLengthFn list_len = NULL;
    FeatureListGetFn list_get = NULL;
    FeatureGetIdentifierFn feat_id = NULL;
    FeatureListUnrefFn list_unref = NULL;
    SetFeatureEnabledFn set_feat = NULL;
    GetFeatureEnabledFn get_feat = NULL;
    *(void **)(&get_all) = dlsym(wk, "webkit_settings_get_all_features");
    *(void **)(&list_len) = dlsym(wk, "webkit_feature_list_get_length");
    *(void **)(&list_get) = dlsym(wk, "webkit_feature_list_get");
    *(void **)(&feat_id) = dlsym(wk, "webkit_feature_get_identifier");
    *(void **)(&list_unref) = dlsym(wk, "webkit_feature_list_unref");
    *(void **)(&set_feat) = dlsym(wk, "webkit_settings_set_feature_enabled");
    *(void **)(&get_feat) = dlsym(wk, "webkit_settings_get_feature_enabled");
    if (get_all != NULL && list_len != NULL && list_get != NULL &&
        feat_id != NULL && list_unref != NULL && set_feat != NULL && get_feat != NULL) {
        void *all = get_all();
        if (all != NULL) {
            has_feature_api = 1;
            gsize n = list_len(all);
            for (gsize i = 0; i < n; i++) {
                void *f = list_get(all, i);
                if (f == NULL) continue;
                const char *id = feat_id(f);
                if (id == NULL) continue;
                if (disable_preconnect) {
                    int is_primary = (strcmp(id, req_preconnect) == 0);
                    int is_secondary = (strcmp(id, "LinkPreconnectEarlyHints") == 0 ||
                        strcmp(id, "LinkPreconnectEarlyHintsEnabled") == 0);
                    if (is_primary || is_secondary) {
                        set_feat(settings_ptr, f, FALSE);
                        if (get_feat(settings_ptr, f)) {
                            preconnect_feats_all_off = 0;
                        } else if (is_primary) {
                            preconnect_feat_found = 1;
                        }
                    }
                }
                if (disable_webrtc) {
                    int is_primary = (strcmp(id, req_webrtc) == 0);
                    int is_secondary = (strcmp(id, "WebRTCEncodedTransformEnabled") == 0);
                    if (is_primary || is_secondary) {
                        set_feat(settings_ptr, f, FALSE);
                        if (get_feat(settings_ptr, f)) {
                            webrtc_feats_all_off = 0;
                        } else if (is_primary) {
                            webrtc_feat_found = 1;
                        }
                    }
                }
            }
            list_unref(all);
        }
    }
    int preconnect_ok = 0;
    if (disable_preconnect && dns_ok && has_feature_api &&
        preconnect_feat_found && preconnect_feats_all_off) {
        preconnect_ok = 1;
    }
    int webrtc_ok = 0;
    if (disable_webrtc) {
        int setting_pass = !webrtc_setting_found || webrtc_setting_ok;
        if ((webrtc_setting_ok || webrtc_feat_found) && setting_pass && webrtc_feats_all_off) {
            webrtc_ok = 1;
        }
    }
    return (preconnect_ok ? 1 : 0) | (webrtc_ok ? 2 : 0);
}

static int vulpi_gtk_settings_harden(void *settings_ptr, int disable_preconnect, int disable_webrtc) {
    return vulpi_gtk_settings_harden_with_features(settings_ptr, disable_preconnect,
        disable_webrtc, "LinkPreconnect", "PeerConnectionEnabled");
}

static void *vulpi_gtk_read_bounded_stream(GInputStream *stream, guint64 max_body_bytes,
    int *out_len, int *out_too_large, int *out_read_error) {
    if (out_len != NULL) *out_len = 0;
    if (out_too_large != NULL) *out_too_large = 0;
    if (out_read_error != NULL) *out_read_error = 0;
    if (stream == NULL || out_len == NULL) return NULL;
    gsize max_body = max_body_bytes > 0 ? (gsize)max_body_bytes : (16U * 1024U * 1024U);
    if (max_body > (gsize)G_MAXINT - 1U) {
        max_body = (gsize)G_MAXINT - 1U;
    }
    GByteArray *buf = g_byte_array_new();
    guint8 tmp[8192];
    GError *err = NULL;
    gboolean too_large = FALSE;
    gboolean read_err = FALSE;
    while (buf->len <= max_body) {
        gsize remaining = (max_body + 1U) - buf->len;
        gsize cap = MIN(sizeof(tmp), remaining);
        gssize n = g_input_stream_read(stream, tmp, cap, NULL, &err);
        if (err != NULL) {
            g_error_free(err);
            err = NULL;
            read_err = TRUE;
            break;
        }
        if (n < 0) {
            read_err = TRUE;
            break;
        }
        if (n == 0) break;
        g_byte_array_append(buf, tmp, (guint)n);
        if (buf->len > max_body) {
            too_large = TRUE;
            break;
        }
    }
    if (read_err) {
        if (out_read_error != NULL) *out_read_error = 1;
        g_byte_array_free(buf, TRUE);
        return NULL;
    }
    if (too_large) {
        if (out_too_large != NULL) *out_too_large = 1;
        g_byte_array_free(buf, TRUE);
        return NULL;
    }
    if (buf->len == 0) {
        g_byte_array_free(buf, TRUE);
        return NULL;
    }
    *out_len = (int)buf->len;
    return (void *)g_byte_array_free(buf, FALSE);
}

static void *vulpi_gtk_scheme_request_body(void *request, guint64 max_body_bytes,
    int *out_len, int *out_too_large, int *out_read_error) {
    if (out_len != NULL) *out_len = 0;
    if (out_too_large != NULL) *out_too_large = 0;
    if (out_read_error != NULL) *out_read_error = 0;
    if (request == NULL || out_len == NULL) return NULL;
    typedef GInputStream *(*GetHttpBodyFn)(WebKitURISchemeRequest *);
    void *wk = vulpi_gtk_webkit_dl_handle();
    if (wk == NULL) return NULL;
    GetHttpBodyFn get_body = NULL;
    *(void **)(&get_body) = dlsym(wk, "webkit_uri_scheme_request_get_http_body");
    if (get_body == NULL) return NULL;
    GInputStream *stream = get_body(WEBKIT_URI_SCHEME_REQUEST(request));
    if (stream == NULL) return NULL;
    void *res = vulpi_gtk_read_bounded_stream(stream, max_body_bytes, out_len,
        out_too_large, out_read_error);
    g_object_unref(stream);
    return res;
}

static gboolean vulpi_gtk_on_devtools_key_press(GtkWidget *widget, GdkEventKey *ev, gpointer user_data) {
    (void)user_data;
#ifdef VULPI_RELEASE
    (void)widget;
    (void)ev;
    return FALSE;
#else
    if (widget == NULL || ev == NULL) return FALSE;
    GdkModifierType mods = (GdkModifierType)(ev->state & gtk_accelerator_get_default_mod_mask());
    if ((mods & (GDK_CONTROL_MASK | GDK_SHIFT_MASK)) == (GDK_CONTROL_MASK | GDK_SHIFT_MASK) &&
        !(mods & GDK_MOD1_MASK) &&
        (ev->keyval == GDK_KEY_I || ev->keyval == GDK_KEY_i)) {
        WebKitWebView *view = WEBKIT_WEB_VIEW(widget);
        WebKitSettings *settings = webkit_web_view_get_settings(view);
        if (settings != NULL) {
            webkit_settings_set_enable_developer_extras(settings, TRUE);
        }
        WebKitWebInspector *inspector = webkit_web_view_get_inspector(view);
        if (inspector != NULL) {
            webkit_web_inspector_show(inspector);
        }
        return TRUE;
    }
    return FALSE;
#endif
}

static gulong vulpi_gtk_connect_devtools_shortcut(void *view_ptr) {
#ifdef VULPI_RELEASE
    (void)view_ptr;
    return 0;
#else
    if (view_ptr == NULL) return 0;
    return g_signal_connect_data(view_ptr, "key-press-event",
        G_CALLBACK(vulpi_gtk_on_devtools_key_press), NULL, NULL, (GConnectFlags)0);
#endif
}

static void vulpi_gtk_open_devtools_ex(void *view_ptr, int allow_in_release) {
    (void)allow_in_release;
    if (view_ptr == NULL) return;
    WebKitWebView *view = WEBKIT_WEB_VIEW(view_ptr);
    WebKitSettings *settings = webkit_web_view_get_settings(view);
#ifdef VULPI_RELEASE
    (void)settings;
    return;
#else
    if (settings != NULL) {
        webkit_settings_set_enable_developer_extras(settings, TRUE);
    }
    WebKitWebInspector *inspector = webkit_web_view_get_inspector(view);
    if (inspector != NULL) {
        webkit_web_inspector_show(inspector);
    }
#endif
}

static void vulpi_gtk_open_devtools(void *view_ptr) {
    vulpi_gtk_open_devtools_ex(view_ptr, 0);
}

static void vulpi_gtk_on_load_changed(WebKitWebView *view, WebKitLoadEvent ev, gpointer user_data) {
    VulpiLinuxLoadFn fn = (VulpiLinuxLoadFn)g_object_get_data(G_OBJECT(view), "vulpi-load-fn");
    if (fn == NULL) return;
    const char *uri = webkit_web_view_get_uri(view);
    fn(user_data, (int)ev, uri != NULL ? uri : "");
}

static gulong vulpi_gtk_connect_load_changed(void *view_ptr, VulpiLinuxLoadFn fn, void *user_data) {
    if (view_ptr == NULL || fn == NULL) return 0;
    g_object_set_data(G_OBJECT(view_ptr), "vulpi-load-fn", (gpointer)fn);
    return g_signal_connect_data(view_ptr, "load-changed",
        G_CALLBACK(vulpi_gtk_on_load_changed), user_data, NULL, (GConnectFlags)0);
}

static gboolean vulpi_gtk_on_load_failed(WebKitWebView *view, WebKitLoadEvent ev,
    gchar *failing_uri, GError *error, gpointer user_data) {
    VulpiLinuxLoadFailedFn fn = (VulpiLinuxLoadFailedFn)g_object_get_data(G_OBJECT(view), "vulpi-load-failed-fn");
    if (fn != NULL) {
        int provisional = (ev != WEBKIT_LOAD_COMMITTED) ? 1 : 0;
        const char *msg = (error != NULL && error->message != NULL) ? error->message : "load failed";
        fn(user_data, provisional, failing_uri != NULL ? failing_uri : "", msg);
    }
    return FALSE;
}

static gulong vulpi_gtk_connect_load_failed(void *view_ptr, VulpiLinuxLoadFailedFn fn, void *user_data) {
    if (view_ptr == NULL || fn == NULL) return 0;
    g_object_set_data(G_OBJECT(view_ptr), "vulpi-load-failed-fn", (gpointer)fn);
    return g_signal_connect_data(view_ptr, "load-failed",
        G_CALLBACK(vulpi_gtk_on_load_failed), user_data, NULL, (GConnectFlags)0);
}

static void vulpi_gtk_on_web_process_terminated(WebKitWebView *view,
    WebKitWebProcessTerminationReason reason, gpointer user_data) {
    VulpiLinuxProcessTermFn fn = (VulpiLinuxProcessTermFn)g_object_get_data(G_OBJECT(view), "vulpi-proc-term-fn");
    if (fn == NULL) return;
    const char *label = "unknown";
    switch ((int)reason) {
        case WEBKIT_WEB_PROCESS_CRASHED:
            label = "crash";
            break;
        case WEBKIT_WEB_PROCESS_EXCEEDED_MEMORY_LIMIT:
            label = "exceeded_memory";
            break;
        case 2:
            label = "terminated_by_api";
            break;
        default:
            label = "unknown";
            break;
    }
    fn(user_data, label);
}

static gulong vulpi_gtk_connect_web_process_terminated(void *view_ptr, VulpiLinuxProcessTermFn fn, void *user_data) {
    if (view_ptr == NULL || fn == NULL) return 0;
    g_object_set_data(G_OBJECT(view_ptr), "vulpi-proc-term-fn", (gpointer)fn);
    return g_signal_connect_data(view_ptr, "web-process-terminated",
        G_CALLBACK(vulpi_gtk_on_web_process_terminated), user_data, NULL, (GConnectFlags)0);
}

typedef struct VulpiShowFallbackCtx {
    GtkWidget *win;
    int timeout_ms;
} VulpiShowFallbackCtx;

static void vulpi_gtk_show_fallback_free(gpointer data) {
    VulpiShowFallbackCtx *ctx = (VulpiShowFallbackCtx *)data;
    if (ctx == NULL) return;
    if (ctx->win != NULL) {
        g_object_remove_weak_pointer(G_OBJECT(ctx->win), (gpointer *)&ctx->win);
        ctx->win = NULL;
    }
    g_free(ctx);
}

static gboolean vulpi_gtk_show_fallback_cb(gpointer data) {
    VulpiShowFallbackCtx *ctx = (VulpiShowFallbackCtx *)data;
    if (ctx != NULL && ctx->win != NULL && GTK_IS_WINDOW(ctx->win) &&
        !gtk_widget_in_destruction(ctx->win) && !gtk_widget_get_visible(ctx->win)) {
        fprintf(stderr, "vulpi.webview: show_fallback_timeout_ms (%d ms) elapsed while window hidden; showing window\n", // DevSkim: ignore DS154189 (static format string to stderr)
            ctx->timeout_ms);
        gtk_widget_show_all(ctx->win);
    }
    return G_SOURCE_REMOVE;
}

static guint vulpi_gtk_schedule_show_fallback(void *win_ptr, int timeout_ms) {
    if (win_ptr == NULL || timeout_ms <= 0 || !GTK_IS_WINDOW(win_ptr)) return 0;
    VulpiShowFallbackCtx *ctx = g_new0(VulpiShowFallbackCtx, 1);
    ctx->win = GTK_WIDGET(win_ptr);
    ctx->timeout_ms = timeout_ms;
    g_object_add_weak_pointer(G_OBJECT(ctx->win), (gpointer *)&ctx->win);
    return g_timeout_add_full(G_PRIORITY_DEFAULT, (guint)timeout_ms,
        vulpi_gtk_show_fallback_cb, ctx, vulpi_gtk_show_fallback_free);
}

static void vulpi_gtk_cancel_source(guint source_id) {
    if (source_id != 0) {
        g_source_remove(source_id);
    }
}

static void vulpi_gtk_on_dbus_closed(GDBusConnection *connection,
    gboolean remote_peer_vanished, GError *error, gpointer user_data) {
    (void)connection;
    (void)user_data;
    const char *msg = (error != NULL && error->message != NULL)
        ? error->message
        : (remote_peer_vanished ? "remote peer vanished" : "connection closed");
    fprintf(stderr, "vulpi.webview: session D-Bus connection closed (%s)\n", msg); // DevSkim: ignore DS154189 (static format string to stderr)
}

static int vulpi_gtk_setup_dbus_close_handler(int exit_on_close) {
    GError *err = NULL;
    GDBusConnection *conn = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, &err);
    if (conn == NULL) {
        if (err != NULL) g_error_free(err);
        return 0;
    }
    g_dbus_connection_set_exit_on_close(conn, exit_on_close ? TRUE : FALSE);
    if (g_object_get_data(G_OBJECT(conn), "vulpi-dbus-closed-hooked") == NULL) {
        g_object_set_data(G_OBJECT(conn), "vulpi-dbus-closed-hooked", GINT_TO_POINTER(1));
        g_signal_connect(conn, "closed", G_CALLBACK(vulpi_gtk_on_dbus_closed), NULL);
    }
    g_object_unref(conn);
    return 1;
}

typedef struct VulpiUnixSigCtx {
    VulpiLinuxVoidFn fn;
    void *user_data;
} VulpiUnixSigCtx;

static volatile sig_atomic_t g_vulpi_unix_sig_count = 0;

static void vulpi_gtk_reset_unix_signal_quit_state(void) {
    g_vulpi_unix_sig_count = 0;
}

static gboolean vulpi_gtk_on_unix_sig(gpointer data) {
    VulpiUnixSigCtx *sctx = (VulpiUnixSigCtx *)data;
    if (g_vulpi_unix_sig_count == 0) {
        g_vulpi_unix_sig_count = 1;
        if (sctx != NULL && sctx->fn != NULL) {
            sctx->fn(sctx->user_data);
        }
        return G_SOURCE_CONTINUE;
    }
    if (gtk_main_level() > 0) {
        gtk_main_quit();
    } else {
        _exit(130);
    }
    return G_SOURCE_REMOVE;
}

static void vulpi_gtk_install_unix_signal_quit(VulpiLinuxVoidFn fn, void *user_data) {
    static gboolean installed = FALSE;
    g_vulpi_unix_sig_count = 0;
    if (installed || fn == NULL) return;
    installed = TRUE;
    VulpiUnixSigCtx *sctx = g_new0(VulpiUnixSigCtx, 1);
    sctx->fn = fn;
    sctx->user_data = user_data;
    g_unix_signal_add(SIGINT, vulpi_gtk_on_unix_sig, sctx);
    g_unix_signal_add(SIGTERM, vulpi_gtk_on_unix_sig, sctx);
    g_unix_signal_add(SIGHUP, vulpi_gtk_on_unix_sig, sctx);
}

static int vulpi_gtk_is_visible(void *win_ptr) {
    if (win_ptr == NULL) return 0;
    return gtk_widget_get_visible(GTK_WIDGET(win_ptr)) ? 1 : 0;
}

static void vulpi_gtk_window_close_now(void *win_ptr) {
    if (win_ptr != NULL && GTK_IS_WINDOW(win_ptr)) {
        if (gtk_widget_get_realized(GTK_WIDGET(win_ptr))) {
            gtk_window_close(GTK_WINDOW(win_ptr));
        } else {
            gtk_widget_destroy(GTK_WIDGET(win_ptr));
        }
    }
}

static int vulpi_gtk_set_window_icon_file(void *win_ptr, const char *path) {
    if (win_ptr == NULL || path == NULL || path[0] == '\0') return 0;
    GError *err = NULL;
    gboolean ok = gtk_window_set_icon_from_file(GTK_WINDOW(win_ptr), path, &err);
    if (err != NULL) {
        g_error_free(err);
    }
    return ok ? 1 : 0;
}

static void vulpi_gtk_free_pixbuf_pixels(guchar *pixels, gpointer data) {
    (void)data;
    g_free(pixels);
}

static int vulpi_gtk_set_window_icon_rgba(void *win_ptr, const unsigned char *rgba, int w, int h) {
    if (win_ptr == NULL || rgba == NULL || w <= 0 || h <= 0) return 0;
    gsize sz = (gsize)w * (gsize)h * 4U;
    guchar *copy = (guchar *)g_malloc(sz);
    if (copy == NULL) return 0;
    memcpy(copy, rgba, sz); // DevSkim: ignore DS121708 (exact-size RGBA buffer copy)
    GdkPixbuf *pb = gdk_pixbuf_new_from_data(copy, GDK_COLORSPACE_RGB, TRUE, 8,
        w, h, w * 4, vulpi_gtk_free_pixbuf_pixels, NULL);
    if (pb == NULL) {
        g_free(copy);
        return 0;
    }
    gtk_window_set_icon(GTK_WINDOW(win_ptr), pb);
    g_object_unref(pb);
    return 1;
}

// Leave WebKitGTK's own drag destination intact when `drag_drop_enabled` is
// false so standard HTML5 dragover/drop events with files still reach the page
// (#228). Native OS file-drop interception is controlled solely by whether
// `vulpi_gtk_connect_dnd` is attached.
static void vulpi_gtk_drag_drop_set(void *view_ptr, int enabled) {
    (void)view_ptr;
    (void)enabled;
}

static void vulpi_gtk_add_user_script_allowlist(void *manager_ptr, const char *source,
    int all_frames, const char *allow_lines) {
    if (manager_ptr == NULL || source == NULL) return;
    WebKitUserContentManager *manager = WEBKIT_USER_CONTENT_MANAGER(manager_ptr);
    WebKitUserContentInjectedFrames frames = all_frames
        ? WEBKIT_USER_CONTENT_INJECT_ALL_FRAMES
        : WEBKIT_USER_CONTENT_INJECT_TOP_FRAME;
    gchar **allow_list = NULL;
    if (allow_lines != NULL && allow_lines[0] != '\0') {
        allow_list = g_strsplit(allow_lines, "\n", -1);
    }
    WebKitUserScript *script = webkit_user_script_new(
        source,
        frames,
        WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START,
        (const gchar * const *)allow_list,
        NULL);
    if (allow_list != NULL) {
        g_strfreev(allow_list);
    }
    if (script != NULL) {
        webkit_user_content_manager_add_script(manager, script);
        webkit_user_script_unref(script);
    }
}

typedef struct VulpiFilterSaveCtx {
    WebKitUserContentManager *manager;
    WebKitUserContentFilterStore *store;
    VulpiLinuxFilterReadyFn ready_cb;
    void *user_data;
} VulpiFilterSaveCtx;

static void on_vulpi_filter_saved(GObject *source, GAsyncResult *res, gpointer data) {
    (void)source;
    VulpiFilterSaveCtx *fctx = (VulpiFilterSaveCtx *)data;
    if (fctx == NULL) return;
    GError *err = NULL;
    WebKitUserContentFilter *filter = webkit_user_content_filter_store_save_finish(
        fctx->store, res, &err);
    int ok = 0;
    const char *err_msg = "";
    if (filter != NULL && fctx->manager != NULL) {
        webkit_user_content_manager_add_filter(fctx->manager, filter);
        webkit_user_content_filter_unref(filter);
        ok = 1;
    } else if (err != NULL && err->message != NULL) {
        err_msg = err->message;
    } else if (!ok) {
        err_msg = "content rule compilation failed";
    }
    if (fctx->ready_cb != NULL) {
        fctx->ready_cb(fctx->user_data, ok, err_msg);
    }
    if (err != NULL) {
        g_error_free(err);
    }
    if (fctx->manager != NULL) g_object_unref(fctx->manager);
    if (fctx->store != NULL) g_object_unref(fctx->store);
    g_free(fctx);
}

static void vulpi_gtk_install_content_rules(void *manager_ptr, const char *store_dir,
    const char *identifier, const char *rules_json, VulpiLinuxFilterReadyFn ready_cb,
    void *user_data) {
    if (manager_ptr == NULL || store_dir == NULL || identifier == NULL || rules_json == NULL) {
        if (ready_cb != NULL) ready_cb(user_data, 0, "invalid content rules arguments");
        return;
    }
    WebKitUserContentManager *manager = WEBKIT_USER_CONTENT_MANAGER(manager_ptr);
    WebKitUserContentFilterStore *store = webkit_user_content_filter_store_new(store_dir);
    if (store == NULL) {
        if (ready_cb != NULL) ready_cb(user_data, 0, "failed to create content filter store");
        return;
    }
    GBytes *bytes = g_bytes_new(rules_json, strnlen(rules_json, 4194304));
    VulpiFilterSaveCtx *fctx = g_new0(VulpiFilterSaveCtx, 1);
    fctx->manager = (WebKitUserContentManager *)g_object_ref(manager);
    fctx->store = store;
    fctx->ready_cb = ready_cb;
    fctx->user_data = user_data;
    webkit_user_content_filter_store_save(store, identifier, bytes, NULL,
        on_vulpi_filter_saved, fctx);
    g_bytes_unref(bytes);
}

// --- Window control, multi-monitor, DPI scale, and GDK backend helpers ---

static int vulpi_gtk_is_wayland_window(void *win_ptr) {
    GdkDisplay *display = win_ptr != NULL
        ? gtk_widget_get_display(GTK_WIDGET(win_ptr))
        : gdk_display_get_default();
    if (display == NULL) return 0;
    const char *type_name = G_OBJECT_TYPE_NAME(display);
    return (type_name != NULL && strstr(type_name, "Wayland") != NULL) ? 1 : 0;
}

static gboolean vulpi_gtk_on_transparent_draw(GtkWidget *widget, cairo_t *cr, gpointer data) {
    (void)widget;
    (void)data;
    cairo_save(cr);
    cairo_set_operator(cr, CAIRO_OPERATOR_SOURCE);
    cairo_set_source_rgba(cr, 0.0, 0.0, 0.0, 0.0);
    cairo_paint(cr);
    cairo_restore(cr);
    return FALSE;
}

static void vulpi_gtk_apply_wm_functions_now(GtkWidget *widget, gpointer data) {
    (void)data;
    if (widget == NULL) return;
    GdkWindow *gdk_win = gtk_widget_get_window(widget);
    if (gdk_win == NULL) return;
    gpointer raw = g_object_get_data(G_OBJECT(widget), "vulpi-wm-funcs");
    GdkWMFunction funcs = (GdkWMFunction)(guintptr)raw;
    if (funcs != 0) {
        gdk_window_set_functions(gdk_win, funcs);
    }
}

static int vulpi_gtk_set_wm_functions(void *win_ptr, int resizable, int minimizable,
    int maximizable, int closable) {
    if (win_ptr == NULL) return 0;
    if (vulpi_gtk_is_wayland_window(win_ptr)) return 0;
    GtkWidget *widget = GTK_WIDGET(win_ptr);
    GdkWMFunction funcs = GDK_FUNC_MOVE;
    if (resizable) funcs = (GdkWMFunction)(funcs | GDK_FUNC_RESIZE);
    if (minimizable) funcs = (GdkWMFunction)(funcs | GDK_FUNC_MINIMIZE);
    if (maximizable) funcs = (GdkWMFunction)(funcs | GDK_FUNC_MAXIMIZE);
    if (closable) funcs = (GdkWMFunction)(funcs | GDK_FUNC_CLOSE);
    g_object_set_data(G_OBJECT(widget), "vulpi-wm-funcs", (gpointer)(guintptr)funcs);
    if (gtk_widget_get_realized(widget)) {
        vulpi_gtk_apply_wm_functions_now(widget, NULL);
    } else if (g_object_get_data(G_OBJECT(widget), "vulpi-wm-funcs-hooked") == NULL) {
        g_object_set_data(G_OBJECT(widget), "vulpi-wm-funcs-hooked", GINT_TO_POINTER(1));
        g_signal_connect(widget, "realize", G_CALLBACK(vulpi_gtk_apply_wm_functions_now), NULL);
    }
    return 1;
}

static void vulpi_gtk_set_size_constraints(void *win_ptr, int min_w, int min_h,
    int max_w, int max_h) {
    if (win_ptr == NULL) return;
    GtkWindow *window = GTK_WINDOW(win_ptr);
    GdkGeometry geom;
    memset(&geom, 0, sizeof(geom));
    GdkWindowHints mask = (GdkWindowHints)0;
    if (min_w > 0 || min_h > 0) {
        geom.min_width = min_w > 0 ? min_w : 1;
        geom.min_height = min_h > 0 ? min_h : 1;
        mask = (GdkWindowHints)(mask | GDK_HINT_MIN_SIZE);
    }
    if (max_w > 0 || max_h > 0) {
        geom.max_width = max_w > 0 ? max_w : 32767;
        geom.max_height = max_h > 0 ? max_h : 32767;
        mask = (GdkWindowHints)(mask | GDK_HINT_MAX_SIZE);
    }
    gtk_window_set_geometry_hints(window, NULL, &geom, mask);
}

static void vulpi_gtk_set_window_constraints(void *win_ptr, int min_w, int min_h, int resizable) {
    if (win_ptr == NULL) return;
    GtkWindow *window = GTK_WINDOW(win_ptr);
    gtk_window_set_resizable(window, resizable != 0 ? TRUE : FALSE);
    if (min_w > 0 || min_h > 0) {
        vulpi_gtk_set_size_constraints(win_ptr, min_w, min_h, 0, 0);
    }
}

static void vulpi_gtk_set_decorations(void *win_ptr, int enabled) {
    if (win_ptr == NULL) return;
    gtk_window_set_decorated(GTK_WINDOW(win_ptr), enabled != 0 ? TRUE : FALSE);
}

static int vulpi_gtk_set_always_on_top(void *win_ptr, int enabled) {
    if (win_ptr == NULL || vulpi_gtk_is_wayland_window(win_ptr)) return 0;
    if (enabled) {
        gtk_window_set_keep_below(GTK_WINDOW(win_ptr), FALSE);
    }
    gtk_window_set_keep_above(GTK_WINDOW(win_ptr), enabled != 0 ? TRUE : FALSE);
    return 1;
}

static int vulpi_gtk_set_always_on_bottom(void *win_ptr, int enabled) {
    if (win_ptr == NULL || vulpi_gtk_is_wayland_window(win_ptr)) return 0;
    if (enabled) {
        gtk_window_set_keep_above(GTK_WINDOW(win_ptr), FALSE);
    }
    gtk_window_set_keep_below(GTK_WINDOW(win_ptr), enabled != 0 ? TRUE : FALSE);
    return 1;
}

static void vulpi_gtk_set_resizable(void *win_ptr, int enabled) {
    if (win_ptr == NULL) return;
    gtk_window_set_resizable(GTK_WINDOW(win_ptr), enabled != 0 ? TRUE : FALSE);
}

static void vulpi_gtk_set_closable(void *win_ptr, int enabled) {
    if (win_ptr == NULL) return;
    gtk_window_set_deletable(GTK_WINDOW(win_ptr), enabled != 0 ? TRUE : FALSE);
}

static int vulpi_gtk_center(void *win_ptr) {
    if (win_ptr == NULL || vulpi_gtk_is_wayland_window(win_ptr)) return 0;
    GtkWindow *window = GTK_WINDOW(win_ptr);
    GtkWidget *widget = GTK_WIDGET(win_ptr);
    GdkDisplay *display = gtk_widget_get_display(widget);
    GdkMonitor *mon = NULL;
    if (display != NULL) {
        GdkWindow *gdk_win = gtk_widget_get_window(widget);
        if (gdk_win != NULL) {
            mon = gdk_display_get_monitor_at_window(display, gdk_win);
        }
        if (mon == NULL) {
            mon = gdk_display_get_primary_monitor(display);
        }
        if (mon == NULL && gdk_display_get_n_monitors(display) > 0) {
            mon = gdk_display_get_monitor(display, 0);
        }
    }
    if (mon != NULL) {
        GdkRectangle work;
        gdk_monitor_get_workarea(mon, &work);
        int w = 0, h = 0;
        gtk_window_get_size(window, &w, &h);
        if (w <= 0 || h <= 0) {
            gtk_window_get_default_size(window, &w, &h);
        }
        int cx = work.x + (work.width - w) / 2;
        int cy = work.y + (work.height - h) / 2;
        gtk_window_move(window, cx, cy);
        return 1;
    }
    gtk_window_set_position(window, GTK_WIN_POS_CENTER);
    return 1;
}

static void vulpi_gtk_apply_window_options(void *win_ptr, void *view_ptr,
    const VulpiWindowOptions *opts) {
    if (win_ptr == NULL || opts == NULL) return;
    GtkWindow *window = GTK_WINDOW(win_ptr);
    GtkWidget *widget = GTK_WIDGET(win_ptr);

    if (opts->transparent) {
        GdkScreen *screen = gtk_widget_get_screen(widget);
        GdkVisual *visual = screen != NULL ? gdk_screen_get_rgba_visual(screen) : NULL;
        if (visual != NULL) {
            gtk_widget_set_visual(widget, visual);
        }
        gtk_widget_set_app_paintable(widget, TRUE);
        g_signal_connect(widget, "draw", G_CALLBACK(vulpi_gtk_on_transparent_draw), NULL);
        if (view_ptr != NULL) {
            GdkRGBA clear_bg = { 0.0, 0.0, 0.0, 0.0 };
            webkit_web_view_set_background_color(WEBKIT_WEB_VIEW(view_ptr), &clear_bg);
        }
    }

    int effective_decorations = (opts->decorations && !opts->custom_titlebar) ? 1 : 0;
    gtk_window_set_decorated(window, effective_decorations != 0 ? TRUE : FALSE);
    gtk_window_set_resizable(window, opts->resizable != 0 ? TRUE : FALSE);
    gtk_window_set_deletable(window, opts->closable != 0 ? TRUE : FALSE);
    gtk_window_set_focus_on_map(window, opts->focused != 0 ? TRUE : FALSE);

    if (opts->min_width > 0 || opts->min_height > 0 || opts->max_width > 0 || opts->max_height > 0) {
        vulpi_gtk_set_size_constraints(win_ptr, opts->min_width, opts->min_height,
            opts->max_width, opts->max_height);
    }

    if (!opts->minimizable || !opts->maximizable || !opts->closable || !opts->resizable) {
        vulpi_gtk_set_wm_functions(win_ptr, opts->resizable, opts->minimizable,
            opts->maximizable, opts->closable);
    }

    if (opts->parent_window != NULL && GTK_IS_WINDOW(opts->parent_window)) {
        gtk_window_set_transient_for(window, GTK_WINDOW(opts->parent_window));
        gtk_window_set_destroy_with_parent(window, TRUE);
    }

    if (opts->always_on_top) {
        vulpi_gtk_set_always_on_top(win_ptr, 1);
    } else if (opts->always_on_bottom) {
        vulpi_gtk_set_always_on_bottom(win_ptr, 1);
    }

    if (opts->has_position) {
        gtk_window_move(window, opts->x, opts->y);
    } else if (opts->center) {
        vulpi_gtk_center(win_ptr);
    }

    if (opts->has_background_color) {
        GdkRGBA bg = {
            (double)opts->bg_r / 255.0,
            (double)opts->bg_g / 255.0,
            (double)opts->bg_b / 255.0,
            (double)opts->bg_a / 255.0
        };
        if (opts->bg_a < 255 && !opts->transparent) {
            GdkScreen *screen = gtk_widget_get_screen(widget);
            GdkVisual *visual = screen != NULL ? gdk_screen_get_rgba_visual(screen) : NULL;
            if (visual != NULL) {
                gtk_widget_set_visual(widget, visual);
            }
        }
        if (view_ptr != NULL) {
            webkit_web_view_set_background_color(WEBKIT_WEB_VIEW(view_ptr), &bg);
        }
        GtkCssProvider *prov = gtk_css_provider_new();
        char css[128];
        snprintf(css, sizeof css, "window { background-color: rgba(%d, %d, %d, %.4f); }",
            opts->bg_r, opts->bg_g, opts->bg_b, (double)opts->bg_a / 255.0);
        gtk_css_provider_load_from_data(prov, css, -1, NULL);
        gtk_style_context_add_provider(gtk_widget_get_style_context(widget),
            GTK_STYLE_PROVIDER(prov), GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
        g_object_set_data_full(G_OBJECT(widget), "vulpi-bg-css", prov, g_object_unref);
    }

    if (opts->skip_taskbar) {
        gtk_window_set_skip_taskbar_hint(window, TRUE);
    }
    if (opts->visible_on_all_workspaces) {
        gtk_window_stick(window);
    }
    if (opts->theme == 1 || opts->theme == 2) {
        GtkSettings *settings = gtk_settings_get_default();
        if (settings != NULL) {
            g_object_set(settings, "gtk-application-prefer-dark-theme",
                opts->theme == 2 ? TRUE : FALSE, NULL);
        }
    }

    if (opts->maximized) {
        gtk_window_maximize(window);
    }
    if (opts->fullscreen) {
        gtk_window_fullscreen(window);
    }
}

static int vulpi_gtk_is_focused(void *win_ptr) {
    if (win_ptr == NULL) return 0;
    return gtk_window_is_active(GTK_WINDOW(win_ptr)) ? 1 : 0;
}

static void vulpi_gtk_window_states(void *win_ptr, int *is_max, int *is_min, int *is_fs) {
    *is_max = 0;
    *is_min = 0;
    *is_fs = 0;
    if (win_ptr == NULL) return;
    GdkWindow *surface = gtk_widget_get_window(GTK_WIDGET(win_ptr));
    if (surface == NULL) {
        *is_max = gtk_window_is_maximized(GTK_WINDOW(win_ptr)) ? 1 : 0;
        return;
    }
    GdkWindowState st = gdk_window_get_state(surface);
    *is_max = (st & GDK_WINDOW_STATE_MAXIMIZED) ? 1 : 0;
    *is_min = (st & GDK_WINDOW_STATE_ICONIFIED) ? 1 : 0;
    *is_fs = (st & GDK_WINDOW_STATE_FULLSCREEN) ? 1 : 0;
}

static void vulpi_gtk_maximize(void *win_ptr) {
    if (win_ptr != NULL) gtk_window_maximize(GTK_WINDOW(win_ptr));
}

static void vulpi_gtk_unmaximize(void *win_ptr) {
    if (win_ptr != NULL) gtk_window_unmaximize(GTK_WINDOW(win_ptr));
}

static void vulpi_gtk_minimize(void *win_ptr) {
    if (win_ptr != NULL) gtk_window_iconify(GTK_WINDOW(win_ptr));
}

static void vulpi_gtk_unminimize(void *win_ptr) {
    if (win_ptr != NULL) gtk_window_deiconify(GTK_WINDOW(win_ptr));
}

static void vulpi_gtk_set_fullscreen(void *win_ptr, int enabled) {
    if (win_ptr == NULL) return;
    if (enabled) gtk_window_fullscreen(GTK_WINDOW(win_ptr));
    else gtk_window_unfullscreen(GTK_WINDOW(win_ptr));
}

static double vulpi_gtk_scale_factor(void *win_ptr) {
    if (win_ptr == NULL) return 1.0;
    gint s = gtk_widget_get_scale_factor(GTK_WIDGET(win_ptr));
    return s > 0 ? (double)s : 1.0;
}

static void vulpi_gtk_set_size(void *win_ptr, int w, int h, int logical) {
    if (win_ptr == NULL || w <= 0 || h <= 0) return;
    double scale = logical ? 1.0 : vulpi_gtk_scale_factor(win_ptr);
    int lw = (int)((double)w / scale);
    int lh = (int)((double)h / scale);
    if (lw < 1) lw = 1;
    if (lh < 1) lh = 1;
    gtk_window_resize(GTK_WINDOW(win_ptr), lw, lh);
}

static void vulpi_gtk_set_position(void *win_ptr, int x, int y, int logical) {
    if (win_ptr == NULL) return;
    double scale = logical ? 1.0 : vulpi_gtk_scale_factor(win_ptr);
    int lx = (int)((double)x / scale);
    int ly = (int)((double)y / scale);
    gtk_window_move(GTK_WINDOW(win_ptr), lx, ly);
}

static void vulpi_gtk_get_geometry(void *win_ptr, void *view_ptr, int *inner_w, int *inner_h,
    int *outer_w, int *outer_h, int *outer_x, int *outer_y, double *out_scale) {
    (void)view_ptr;
    *inner_w = 0;
    *inner_h = 0;
    *outer_w = 0;
    *outer_h = 0;
    *outer_x = 0;
    *outer_y = 0;
    *out_scale = 1.0;
    if (win_ptr == NULL) return;
    GtkWindow *win = GTK_WINDOW(win_ptr);
    GtkWidget *win_widget = GTK_WIDGET(win_ptr);
    double scale = vulpi_gtk_scale_factor(win_ptr);
    *out_scale = scale;
    int ow = 0, oh = 0, ox = 0, oy = 0;
    gtk_window_get_size(win, &ow, &oh);
    gtk_window_get_position(win, &ox, &oy);
    int iw = ow, ih = oh;
    if (gtk_widget_get_realized(win_widget) && gtk_widget_get_visible(win_widget)) {
        GdkWindow *gw = gtk_widget_get_window(win_widget);
        if (gw != NULL) {
            GdkRectangle ext;
            gdk_window_get_frame_extents(gw, &ext);
            if (ext.width > 0 && ext.height > 0) {
                ow = ext.width;
                oh = ext.height;
                ox = ext.x;
                oy = ext.y;
            }
        }
    }
    *inner_w = (int)((double)iw * scale);
    *inner_h = (int)((double)ih * scale);
    *outer_w = (int)((double)ow * scale);
    *outer_h = (int)((double)oh * scale);
    *outer_x = (int)((double)ox * scale);
    *outer_y = (int)((double)oy * scale);
}

static void vulpi_gtk_get_content_size(void *win_ptr, void *view_ptr, int *cw, int *ch) {
    *cw = 0;
    *ch = 0;
    if (win_ptr == NULL) return;
    double scale = vulpi_gtk_scale_factor(win_ptr);
    int w = 0, h = 0;
    gtk_window_get_size(GTK_WINDOW(win_ptr), &w, &h);
    GtkWidget *win_widget = GTK_WIDGET(win_ptr);
    if (gtk_widget_get_realized(win_widget) && gtk_widget_get_visible(win_widget) &&
        view_ptr != NULL && gtk_widget_get_realized(GTK_WIDGET(view_ptr))) {
        GtkAllocation alloc;
        gtk_widget_get_allocation(GTK_WIDGET(view_ptr), &alloc);
        if (alloc.width > 1 && alloc.height > 1) {
            w = alloc.width;
            h = alloc.height;
        }
    }
    *cw = (int)((double)w * scale);
    *ch = (int)((double)h * scale);
}

static int vulpi_gtk_monitor_count(void *win_ptr) {
    GdkDisplay *display = win_ptr != NULL
        ? gtk_widget_get_display(GTK_WIDGET(win_ptr))
        : gdk_display_get_default();
    if (display == NULL) return 0;
    return gdk_display_get_n_monitors(display);
}

static int vulpi_gtk_monitor_at(void *win_ptr, int idx, int *x, int *y, int *w, int *h,
    int *wx, int *wy, int *ww, int *wh, double *scale, int *is_primary,
    char *name_buf, int name_cap) {
    GdkDisplay *display = win_ptr != NULL
        ? gtk_widget_get_display(GTK_WIDGET(win_ptr))
        : gdk_display_get_default();
    if (display == NULL) return 0;
    int count = gdk_display_get_n_monitors(display);
    if (idx < 0 || idx >= count) return 0;
    GdkMonitor *mon = gdk_display_get_monitor(display, idx);
    if (mon == NULL) return 0;
    GdkRectangle geo;
    gdk_monitor_get_geometry(mon, &geo);
    GdkRectangle work;
    gdk_monitor_get_workarea(mon, &work);
    gint sf = gdk_monitor_get_scale_factor(mon);
    double dsf = sf > 0 ? (double)sf : 1.0;
    *x = (int)((double)geo.x * dsf);
    *y = (int)((double)geo.y * dsf);
    *w = (int)((double)geo.width * dsf);
    *h = (int)((double)geo.height * dsf);
    *wx = (int)((double)work.x * dsf);
    *wy = (int)((double)work.y * dsf);
    *ww = (int)((double)work.width * dsf);
    *wh = (int)((double)work.height * dsf);
    *scale = dsf;
    *is_primary = gdk_monitor_is_primary(mon) ? 1 : 0;
    if (name_buf != NULL && name_cap > 0) {
        const char *model = gdk_monitor_get_model(mon);
        if (model == NULL || model[0] == '\0') model = "Monitor";
        snprintf(name_buf, (size_t)name_cap, "%s", model);
    }
    return 1;
}

static const char *vulpi_gtk_gdk_backend_name(void *win_ptr) {
    GdkDisplay *display = win_ptr != NULL
        ? gtk_widget_get_display(GTK_WIDGET(win_ptr))
        : gdk_display_get_default();
    if (display == NULL) return "";
    const char *type_name = G_OBJECT_TYPE_NAME(display);
    if (type_name == NULL) return "";
    if (strstr(type_name, "Wayland") != NULL) return "wayland";
    if (strstr(type_name, "X11") != NULL) return "x11";
    return "";
}

static gboolean vulpi_gtk_configure_callback(GtkWidget *widget, GdkEventConfigure *ev,
    gpointer user_data) {
    (void)widget;
    (void)ev;
    // Actual throttling and deduplication is performed by the caller in V.
    VulpiLinuxGeometryFn fn = (VulpiLinuxGeometryFn)g_object_get_data(G_OBJECT(widget), "vulpi-geo-fn");
    if (fn != NULL && ev != NULL) {
        int last_x = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(widget), "vulpi-last-x"));
        int last_y = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(widget), "vulpi-last-y"));
        int last_w = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(widget), "vulpi-last-w"));
        int last_h = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(widget), "vulpi-last-h"));
        int has_prev = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(widget), "vulpi-has-geo"));
        double s = vulpi_gtk_scale_factor(widget);
        int px = (int)((double)ev->x * s);
        int py = (int)((double)ev->y * s);
        int pw = (int)((double)ev->width * s);
        int ph = (int)((double)ev->height * s);
        if (!has_prev || px != last_x || py != last_y) {
            g_object_set_data(G_OBJECT(widget), "vulpi-last-x", GINT_TO_POINTER(px));
            g_object_set_data(G_OBJECT(widget), "vulpi-last-y", GINT_TO_POINTER(py));
            if (has_prev) fn(user_data, 0, px, py);
        }
        if (!has_prev || pw != last_w || ph != last_h) {
            g_object_set_data(G_OBJECT(widget), "vulpi-last-w", GINT_TO_POINTER(pw));
            g_object_set_data(G_OBJECT(widget), "vulpi-last-h", GINT_TO_POINTER(ph));
            if (has_prev) fn(user_data, 1, pw, ph);
        }
        g_object_set_data(G_OBJECT(widget), "vulpi-has-geo", GINT_TO_POINTER(1));
    }
    return FALSE;
}

static gulong vulpi_gtk_connect_configure(void *win_ptr, VulpiLinuxGeometryFn fn, void *user_data) {
    if (win_ptr == NULL || fn == NULL) return 0;
    int ix = 0, iy = 0, iw = 0, ih = 0;
    gtk_window_get_position(GTK_WINDOW(win_ptr), &ix, &iy);
    gtk_window_get_size(GTK_WINDOW(win_ptr), &iw, &ih);
    double s = vulpi_gtk_scale_factor(win_ptr);
    g_object_set_data(G_OBJECT(win_ptr), "vulpi-last-x", GINT_TO_POINTER((int)((double)ix * s)));
    g_object_set_data(G_OBJECT(win_ptr), "vulpi-last-y", GINT_TO_POINTER((int)((double)iy * s)));
    g_object_set_data(G_OBJECT(win_ptr), "vulpi-last-w", GINT_TO_POINTER((int)((double)iw * s)));
    g_object_set_data(G_OBJECT(win_ptr), "vulpi-last-h", GINT_TO_POINTER((int)((double)ih * s)));
    g_object_set_data(G_OBJECT(win_ptr), "vulpi-has-geo", GINT_TO_POINTER(1));
    g_object_set_data(G_OBJECT(win_ptr), "vulpi-geo-fn", (gpointer)fn);
    return g_signal_connect_data(win_ptr, "configure-event",
        G_CALLBACK(vulpi_gtk_configure_callback), user_data, NULL, (GConnectFlags)0);
}

static gboolean vulpi_gtk_dnd_has_uri_target(GdkDragContext *ctx) {
    if (ctx == NULL) return FALSE;
    GdkAtom uri_atom = gdk_atom_intern_static_string("text/uri-list");
    GList *targets = gdk_drag_context_list_targets(ctx);
    for (GList *l = targets; l != NULL; l = l->next) {
        if (l->data == (gpointer)uri_atom) {
            return TRUE;
        }
    }
    return FALSE;
}

static GPtrArray *vulpi_gtk_dnd_extract_paths(GtkSelectionData *sel) {
    GPtrArray *arr = g_ptr_array_new_with_free_func(g_free);
    if (sel == NULL) return arr;
    gchar **uris = gtk_selection_data_get_uris(sel);
    if (uris != NULL) {
        for (guint i = 0; uris[i] != NULL; ++i) {
            gchar *host = NULL;
            gchar *path = g_filename_from_uri(uris[i], &host, NULL);
            if (path != NULL &&
                (host == NULL || host[0] == '\0' || g_ascii_strcasecmp(host, "localhost") == 0) && // DevSkim: ignore DS162092 (file://localhost URI host check)
                g_path_is_absolute(path)) {
                gchar *utf8 = g_filename_to_utf8(path, -1, NULL, NULL, NULL);
                if (utf8 != NULL && utf8[0] != '\0') {
                    g_ptr_array_add(arr, utf8);
                } else {
                    g_free(utf8);
                }
            }
            g_free(host);
            g_free(path);
        }
        g_strfreev(uris);
    }
    return arr;
}

static gboolean vulpi_gtk_dnd_motion_cb(GtkWidget *widget, GdkDragContext *ctx,
    gint x, gint y, guint time, gpointer user_data) {
    if (!vulpi_gtk_dnd_has_uri_target(ctx)) {
        return FALSE;
    }
    VulpiLinuxDndFn fn = (VulpiLinuxDndFn)g_object_get_data(G_OBJECT(widget), "vulpi-dnd-fn");
    if (fn == NULL) return FALSE;
    g_object_set_data(G_OBJECT(widget), "vulpi-dnd-x", GINT_TO_POINTER(x));
    g_object_set_data(G_OBJECT(widget), "vulpi-dnd-y", GINT_TO_POINTER(y));
    int active = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(widget), "vulpi-dnd-active"));
    int has_files = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(widget), "vulpi-dnd-has-files"));
    if (!active) {
        g_object_set_data(G_OBJECT(widget), "vulpi-dnd-active", GINT_TO_POINTER(1));
        g_object_set_data(G_OBJECT(widget), "vulpi-dnd-entered", GINT_TO_POINTER(0));
        g_object_set_data(G_OBJECT(widget), "vulpi-dnd-probing", GINT_TO_POINTER(1));
        g_object_set_data(G_OBJECT(widget), "vulpi-dnd-has-files", GINT_TO_POINTER(-1));
        GdkAtom uri_atom = gdk_atom_intern_static_string("text/uri-list");
        gtk_drag_get_data(widget, ctx, uri_atom, time);
        has_files = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(widget), "vulpi-dnd-has-files"));
        if (has_files != 1) {
            return FALSE;
        }
    } else {
        if (has_files != 1) {
            return FALSE;
        }
        int entered = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(widget), "vulpi-dnd-entered"));
        if (!entered) {
            g_object_set_data(G_OBJECT(widget), "vulpi-dnd-entered", GINT_TO_POINTER(1));
            g_object_set_data(G_OBJECT(widget), "vulpi-dnd-probing", GINT_TO_POINTER(0));
            fn(user_data, 0, NULL, 0, (double)x, (double)y);
        }
        fn(user_data, 1, NULL, 0, (double)x, (double)y);
    }
    gdk_drag_status(ctx, GDK_ACTION_COPY, time);
    return TRUE;
}

static gboolean vulpi_gtk_dnd_drop_cb(GtkWidget *widget, GdkDragContext *ctx,
    gint x, gint y, guint time, gpointer user_data) {
    (void)user_data;
    if (!vulpi_gtk_dnd_has_uri_target(ctx)) {
        return FALSE;
    }
    if (g_object_get_data(G_OBJECT(widget), "vulpi-dnd-fn") == NULL) return FALSE;
    int has_files = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(widget), "vulpi-dnd-has-files"));
    if (has_files == 0) {
        g_object_set_data(G_OBJECT(widget), "vulpi-dnd-active", GINT_TO_POINTER(0));
        g_object_set_data(G_OBJECT(widget), "vulpi-dnd-entered", GINT_TO_POINTER(0));
        g_object_set_data(G_OBJECT(widget), "vulpi-dnd-probing", GINT_TO_POINTER(0));
        g_object_set_data(G_OBJECT(widget), "vulpi-dnd-has-files", GINT_TO_POINTER(-1));
        return FALSE;
    }
    g_object_set_data(G_OBJECT(widget), "vulpi-dnd-x", GINT_TO_POINTER(x));
    g_object_set_data(G_OBJECT(widget), "vulpi-dnd-y", GINT_TO_POINTER(y));
    g_object_set_data(G_OBJECT(widget), "vulpi-dnd-drop", GINT_TO_POINTER(1));
    GdkAtom uri_atom = gdk_atom_intern_static_string("text/uri-list");
    gtk_drag_get_data(widget, ctx, uri_atom, time);
    return TRUE;
}

static void vulpi_gtk_dnd_data_cb(GtkWidget *widget, GdkDragContext *ctx,
    gint x, gint y, GtkSelectionData *sel, guint info, guint time, gpointer user_data) {
    (void)info;
    VulpiLinuxDndFn fn = (VulpiLinuxDndFn)g_object_get_data(G_OBJECT(widget), "vulpi-dnd-fn");
    int is_drop = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(widget), "vulpi-dnd-drop"));
    int probing = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(widget), "vulpi-dnd-probing"));
    if (fn == NULL || (!is_drop && !probing)) {
        return;
    }
    int px = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(widget), "vulpi-dnd-x"));
    int py = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(widget), "vulpi-dnd-y"));
    if (x > 0 || y > 0) {
        px = x;
        py = y;
    }
    GPtrArray *arr = vulpi_gtk_dnd_extract_paths(sel);
    const char * const *ptrs = arr->len > 0 ? (const char * const *)arr->pdata : NULL;
    gboolean intercepted = FALSE;
    if (is_drop) {
        g_object_set_data(G_OBJECT(widget), "vulpi-dnd-drop", GINT_TO_POINTER(0));
        g_object_set_data(G_OBJECT(widget), "vulpi-dnd-probing", GINT_TO_POINTER(0));
        g_object_set_data(G_OBJECT(widget), "vulpi-dnd-active", GINT_TO_POINTER(0));
        g_object_set_data(G_OBJECT(widget), "vulpi-dnd-entered", GINT_TO_POINTER(0));
        g_object_set_data(G_OBJECT(widget), "vulpi-dnd-has-files", GINT_TO_POINTER(-1));
        if (arr->len > 0) {
            fn(user_data, 2, ptrs, (int)arr->len, (double)px, (double)py);
            gtk_drag_finish(ctx, TRUE, FALSE, time);
            intercepted = TRUE;
        } else {
            gtk_drag_finish(ctx, FALSE, FALSE, time);
        }
    } else if (probing) {
        g_object_set_data(G_OBJECT(widget), "vulpi-dnd-probing", GINT_TO_POINTER(0));
        if (arr->len > 0) {
            g_object_set_data(G_OBJECT(widget), "vulpi-dnd-has-files", GINT_TO_POINTER(1));
            g_object_set_data(G_OBJECT(widget), "vulpi-dnd-entered", GINT_TO_POINTER(1));
            fn(user_data, 0, ptrs, (int)arr->len, (double)px, (double)py);
            intercepted = TRUE;
        } else {
            g_object_set_data(G_OBJECT(widget), "vulpi-dnd-has-files", GINT_TO_POINTER(0));
        }
    }
    g_ptr_array_free(arr, TRUE);
    if (intercepted) {
        g_signal_stop_emission_by_name(widget, "drag-data-received");
    }
}

static void vulpi_gtk_dnd_leave_cb(GtkWidget *widget, GdkDragContext *ctx,
    guint time, gpointer user_data) {
    (void)ctx;
    (void)time;
    int active = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(widget), "vulpi-dnd-active"));
    int has_files = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(widget), "vulpi-dnd-has-files"));
    if (!active) return;
    g_object_set_data(G_OBJECT(widget), "vulpi-dnd-active", GINT_TO_POINTER(0));
    g_object_set_data(G_OBJECT(widget), "vulpi-dnd-entered", GINT_TO_POINTER(0));
    g_object_set_data(G_OBJECT(widget), "vulpi-dnd-probing", GINT_TO_POINTER(0));
    g_object_set_data(G_OBJECT(widget), "vulpi-dnd-drop", GINT_TO_POINTER(0));
    if (has_files == 1) {
        VulpiLinuxDndFn fn = (VulpiLinuxDndFn)g_object_get_data(G_OBJECT(widget), "vulpi-dnd-fn");
        if (fn != NULL) {
            fn(user_data, 3, NULL, 0, 0.0, 0.0);
        }
    }
}

static void vulpi_gtk_connect_dnd(void *view_ptr, VulpiLinuxDndFn fn, void *user_data) {
    if (view_ptr == NULL || fn == NULL) return;
    GObject *obj = G_OBJECT(view_ptr);
    g_object_set_data(obj, "vulpi-dnd-fn", (gpointer)fn);
    g_signal_connect_data(view_ptr, "drag-motion",
        G_CALLBACK(vulpi_gtk_dnd_motion_cb), user_data, NULL, (GConnectFlags)0);
    g_signal_connect_data(view_ptr, "drag-drop",
        G_CALLBACK(vulpi_gtk_dnd_drop_cb), user_data, NULL, (GConnectFlags)0);
    g_signal_connect_data(view_ptr, "drag-data-received",
        G_CALLBACK(vulpi_gtk_dnd_data_cb), user_data, NULL, (GConnectFlags)0);
    g_signal_connect_data(view_ptr, "drag-leave",
        G_CALLBACK(vulpi_gtk_dnd_leave_cb), user_data, NULL, (GConnectFlags)0);
}

static void vulpi_gtk_disconnect_dnd(void *view_ptr, void *user_data) {
    if (view_ptr == NULL) return;
    g_object_set_data(G_OBJECT(view_ptr), "vulpi-dnd-fn", NULL);
    if (user_data != NULL) {
        g_signal_handlers_disconnect_by_data(view_ptr, user_data);
    }
}

/*
 * WebKitGTK 4.1 does not expose the target frame of a navigation action to the
 * UI process. `frame-name` is only filled for navigations that target a named
 * frame, so an empty name is NOT evidence of the main frame: plain
 * <iframe src> loads and script-driven sub-frame navigations also carry an
 * empty name. This helper therefore only reports what it can prove:
 *
 *    1  main frame     (the action targets "_top")
 *    0  sub-frame      (the action targets a named frame other than "_top",
 *                       including "_blank"-style names, treated fail-closed)
 *   -1  unknown        (empty, "_self" or "_parent": could be either frame)
 *
 * Unknown actions are resolved on the V side (`navigation_frame_decision`) and,
 * when the host policy differs between frame kinds, finally enforced in the
 * response phase where WebKit does report `is_main_frame_main_resource`.
 */
static int vulpi_gtk_decision_frame_kind(void *decision_ptr) {
    if (decision_ptr == NULL) return -1;
    WebKitNavigationPolicyDecision *nav_dec = WEBKIT_NAVIGATION_POLICY_DECISION(decision_ptr);
    const char *frame_name = NULL;
#if WEBKIT_CHECK_VERSION(2, 40, 0)
    WebKitNavigationAction *action = webkit_navigation_policy_decision_get_navigation_action(nav_dec);
    if (action != NULL) {
        frame_name = webkit_navigation_action_get_frame_name(action);
    }
#else
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wdeprecated-declarations"
    frame_name = webkit_navigation_policy_decision_get_frame_name(nav_dec);
#pragma GCC diagnostic pop
#endif
    if (frame_name == NULL || frame_name[0] == '\0' ||
        strcmp(frame_name, "_self") == 0 || strcmp(frame_name, "_parent") == 0) {
        return -1;
    }
    if (strcmp(frame_name, "_top") == 0) return 1;
    return 0;
}

/* Reports 1 when a response policy decision belongs to the main frame's main
 * resource, 0 for sub-frame resources. Writes the request URI (borrowed) to
 * *uri_out. Returns -1 when the decision is not a usable response decision. */
static int vulpi_gtk_response_frame_info(void *decision_ptr, const char **uri_out) {
    if (uri_out != NULL) *uri_out = NULL;
    if (decision_ptr == NULL || !WEBKIT_IS_RESPONSE_POLICY_DECISION(decision_ptr)) return -1;
    WebKitResponsePolicyDecision *rd = WEBKIT_RESPONSE_POLICY_DECISION(decision_ptr);
    WebKitURIRequest *req = webkit_response_policy_decision_get_request(rd);
    if (req == NULL) return -1;
    const char *uri = webkit_uri_request_get_uri(req);
    if (uri == NULL) return -1;
    if (uri_out != NULL) *uri_out = uri;
    return webkit_response_policy_decision_is_main_frame_main_resource(rd) ? 1 : 0;
}

typedef struct VulpiGtkSnapshotState {
    int done;
    int ok;
    int format_code; /* 0 = png, 1 = jpeg */
    int quality;
    int target_w;
    int target_h;
    gchar *out_buf;
    gsize out_len;
} VulpiGtkSnapshotState;

static void vulpi_gtk_snapshot_ready_cb(GObject *source, GAsyncResult *res, gpointer user_data) {
    VulpiGtkSnapshotState *st = (VulpiGtkSnapshotState *)user_data;
    if (st == NULL) return;
    GError *err = NULL;
    cairo_surface_t *surf = webkit_web_view_get_snapshot_finish(WEBKIT_WEB_VIEW(source), res, &err);
    if (err != NULL) {
        g_error_free(err);
    }
    if (surf != NULL) {
        int sw = cairo_image_surface_get_width(surf);
        int sh = cairo_image_surface_get_height(surf);
        if (sw > 0 && sh > 0) {
            GdkPixbuf *pix = gdk_pixbuf_get_from_surface(surf, 0, 0, sw, sh);
            if (pix != NULL) {
                GdkPixbuf *scaled = pix;
                if (st->target_w > 0 || st->target_h > 0) {
                    int dw = st->target_w > 0 ? st->target_w : sw;
                    int dh = st->target_h > 0 ? st->target_h : sh;
                    if (dw != sw || dh != sh) {
                        GdkPixbuf *tmp = gdk_pixbuf_scale_simple(pix, dw, dh, GDK_INTERP_BILINEAR);
                        if (tmp != NULL) {
                            scaled = tmp;
                        }
                    }
                }
                gboolean saved = FALSE;
                GError *save_err = NULL;
                if (st->format_code == 1) {
                    char qbuf[16];
                    snprintf(qbuf, sizeof qbuf, "%d", st->quality > 0 && st->quality <= 100 ? st->quality : 90);
                    saved = gdk_pixbuf_save_to_buffer(scaled, &st->out_buf, &st->out_len, "jpeg", &save_err, "quality", qbuf, NULL);
                } else {
                    saved = gdk_pixbuf_save_to_buffer(scaled, &st->out_buf, &st->out_len, "png", &save_err, NULL);
                }
                if (save_err != NULL) g_error_free(save_err);
                if (saved && st->out_buf != NULL && st->out_len > 0) {
                    st->ok = 1;
                }
                if (scaled != pix) g_object_unref(scaled);
                g_object_unref(pix);
            }
        }
        cairo_surface_destroy(surf);
    }
    st->done = 1;
}

static int vulpi_gtk_capture_snapshot(void *view_ptr, int format_code, int quality,
    int target_w, int target_h, void **out_ptr, int *out_len) {
    if (out_ptr != NULL) *out_ptr = NULL;
    if (out_len != NULL) *out_len = 0;
    if (view_ptr == NULL || out_ptr == NULL || out_len == NULL) return 0;
    VulpiGtkSnapshotState st;
    memset(&st, 0, sizeof st);
    st.format_code = format_code;
    st.quality = quality;
    st.target_w = target_w;
    st.target_h = target_h;
    webkit_web_view_get_snapshot(WEBKIT_WEB_VIEW(view_ptr),
        WEBKIT_SNAPSHOT_REGION_VISIBLE, WEBKIT_SNAPSHOT_OPTIONS_NONE,
        NULL, vulpi_gtk_snapshot_ready_cb, &st);
    gint64 deadline = g_get_monotonic_time() + 10 * G_TIME_SPAN_SECOND;
    while (!st.done && g_get_monotonic_time() < deadline) {
        g_main_context_iteration(NULL, FALSE);
        if (!st.done) g_usleep(1000);
    }
    if (!st.done || !st.ok || st.out_buf == NULL || st.out_len == 0) {
        if (st.out_buf != NULL) g_free(st.out_buf);
        return 0;
    }
    *out_ptr = (void *)st.out_buf;
    *out_len = (int)st.out_len;
    return 1;
}

// --- Wave 4 Track 1: Dragging, Events, Theme, Taskbar, and Attributes ---

typedef void (*VulpiLinuxFocusFn)(void *user_data, int focused);
typedef void (*VulpiLinuxScaleFn)(void *user_data, double scale, int w, int h);
typedef void (*VulpiLinuxThemeFn)(void *user_data, int is_dark);

static int vulpi_gtk_start_dragging(void *win_ptr) {
    if (win_ptr == NULL) return 0;
    GtkWindow *window = GTK_WINDOW(win_ptr);
    GtkWidget *widget = GTK_WIDGET(win_ptr);
    GdkWindow *gdk_win = gtk_widget_get_window(widget);
    if (gdk_win == NULL) return 0;
    GdkDisplay *display = gtk_widget_get_display(widget);
    GdkSeat *seat = display != NULL ? gdk_display_get_default_seat(display) : NULL;
    GdkDevice *pointer = seat != NULL ? gdk_seat_get_pointer(seat) : NULL;
    gint rx = 0, ry = 0;
    if (pointer != NULL) {
        gdk_device_get_position(pointer, NULL, &rx, &ry);
        gdk_window_begin_move_drag_for_device(gdk_win, pointer, 1, rx, ry,
            gtk_get_current_event_time());
        return 1;
    }
    gtk_window_begin_move_drag(window, 1, rx, ry, gtk_get_current_event_time());
    return 1;
}

static int vulpi_gtk_start_resize_dragging(void *win_ptr, int dir) {
    if (win_ptr == NULL) return 0;
    GtkWindow *window = GTK_WINDOW(win_ptr);
    GtkWidget *widget = GTK_WIDGET(win_ptr);
    GdkWindow *gdk_win = gtk_widget_get_window(widget);
    if (gdk_win == NULL) return 0;
    GdkWindowEdge edge = GDK_WINDOW_EDGE_SOUTH_EAST;
    switch (dir) {
        case 0: edge = GDK_WINDOW_EDGE_EAST; break;
        case 1: edge = GDK_WINDOW_EDGE_NORTH; break;
        case 2: edge = GDK_WINDOW_EDGE_NORTH_EAST; break;
        case 3: edge = GDK_WINDOW_EDGE_NORTH_WEST; break;
        case 4: edge = GDK_WINDOW_EDGE_SOUTH; break;
        case 5: edge = GDK_WINDOW_EDGE_SOUTH_EAST; break;
        case 6: edge = GDK_WINDOW_EDGE_SOUTH_WEST; break;
        case 7: edge = GDK_WINDOW_EDGE_WEST; break;
        default: return 0;
    }
    GdkDisplay *display = gtk_widget_get_display(widget);
    GdkSeat *seat = display != NULL ? gdk_display_get_default_seat(display) : NULL;
    GdkDevice *pointer = seat != NULL ? gdk_seat_get_pointer(seat) : NULL;
    gint rx = 0, ry = 0;
    if (pointer != NULL) {
        gdk_device_get_position(pointer, NULL, &rx, &ry);
        gdk_window_begin_resize_drag_for_device(gdk_win, edge, pointer, 1, rx, ry,
            gtk_get_current_event_time());
        return 1;
    }
    gtk_window_begin_resize_drag(window, edge, 1, rx, ry, gtk_get_current_event_time());
    return 1;
}

static void vulpi_gtk_focus_notify_cb(GObject *obj, GParamSpec *pspec, gpointer user_data) {
    (void)pspec;
    VulpiLinuxFocusFn fn = (VulpiLinuxFocusFn)g_object_get_data(obj, "vulpi-focus-fn");
    if (fn != NULL) {
        int active = gtk_window_is_active(GTK_WINDOW(obj)) ? 1 : 0;
        fn(user_data, active);
    }
}

static gulong vulpi_gtk_connect_focus(void *win_ptr, VulpiLinuxFocusFn fn, void *user_data) {
    if (win_ptr == NULL || fn == NULL) return 0;
    g_object_set_data(G_OBJECT(win_ptr), "vulpi-focus-fn", (gpointer)fn);
    return g_signal_connect_data(win_ptr, "notify::is-active",
        G_CALLBACK(vulpi_gtk_focus_notify_cb), user_data, NULL, (GConnectFlags)0);
}

static void vulpi_gtk_scale_notify_cb(GObject *obj, GParamSpec *pspec, gpointer user_data) {
    (void)pspec;
    VulpiLinuxScaleFn fn = (VulpiLinuxScaleFn)g_object_get_data(obj, "vulpi-scale-fn");
    if (fn != NULL) {
        double s = vulpi_gtk_scale_factor(obj);
        int w = 0, h = 0;
        gtk_window_get_size(GTK_WINDOW(obj), &w, &h);
        fn(user_data, s, (int)((double)w * s), (int)((double)h * s));
    }
}

static gulong vulpi_gtk_connect_scale(void *win_ptr, VulpiLinuxScaleFn fn, void *user_data) {
    if (win_ptr == NULL || fn == NULL) return 0;
    g_object_set_data(G_OBJECT(win_ptr), "vulpi-scale-fn", (gpointer)fn);
    return g_signal_connect_data(win_ptr, "notify::scale-factor",
        G_CALLBACK(vulpi_gtk_scale_notify_cb), user_data, NULL, (GConnectFlags)0);
}

static int vulpi_gtk_get_theme(void *win_ptr) {
    (void)win_ptr;
    GtkSettings *settings = gtk_settings_get_default();
    if (settings == NULL) return 1;
    gboolean prefer_dark = FALSE;
    gchar *theme_name = NULL;
    g_object_get(settings,
        "gtk-application-prefer-dark-theme", &prefer_dark,
        "gtk-theme-name", &theme_name,
        NULL);
    int is_dark = prefer_dark ? 1 : 0;
    if (!is_dark && theme_name != NULL) {
        gchar *lower = g_ascii_strdown(theme_name, -1);
        if (lower != NULL) {
            if (strstr(lower, "-dark") != NULL || strstr(lower, ":dark") != NULL ||
                strcmp(lower, "dark") == 0) {
                is_dark = 1;
            }
            g_free(lower);
        }
    }
    if (theme_name != NULL) g_free(theme_name);
    return is_dark ? 2 : 1;
}

static void vulpi_gtk_set_theme(void *win_ptr, int theme_code) {
    (void)win_ptr;
    GtkSettings *settings = gtk_settings_get_default();
    if (settings == NULL) return;
    if (theme_code == 0) {
        gtk_settings_reset_property(settings, "gtk-application-prefer-dark-theme");
    } else {
        g_object_set(settings, "gtk-application-prefer-dark-theme",
            theme_code == 2 ? TRUE : FALSE, NULL);
    }
}

typedef struct {
    VulpiLinuxThemeFn fn;
    void *user_data;
    int last_theme;
    gulong dark_sig;
    gulong name_sig;
} VulpiGtkThemeWatch;

static void vulpi_gtk_theme_watch_cb(GObject *obj, GParamSpec *pspec, gpointer user_data) {
    (void)obj;
    (void)pspec;
    VulpiGtkThemeWatch *w = (VulpiGtkThemeWatch *)user_data;
    if (w == NULL || w->fn == NULL) return;
    int current = vulpi_gtk_get_theme(NULL);
    if (current != w->last_theme) {
        w->last_theme = current;
        w->fn(w->user_data, current == 2 ? 1 : 0);
    }
}

static void vulpi_gtk_theme_watch_free(gpointer data) {
    VulpiGtkThemeWatch *w = (VulpiGtkThemeWatch *)data;
    if (w == NULL) return;
    GtkSettings *settings = gtk_settings_get_default();
    if (settings != NULL) {
        if (w->dark_sig != 0) g_signal_handler_disconnect(settings, w->dark_sig);
        if (w->name_sig != 0) g_signal_handler_disconnect(settings, w->name_sig);
    }
    g_free(w);
}

static void vulpi_gtk_connect_theme(void *win_ptr, VulpiLinuxThemeFn fn, void *user_data) {
    if (win_ptr == NULL || fn == NULL) return;
    GtkSettings *settings = gtk_settings_get_default();
    if (settings == NULL) return;
    VulpiGtkThemeWatch *w = g_new0(VulpiGtkThemeWatch, 1);
    w->fn = fn;
    w->user_data = user_data;
    w->last_theme = vulpi_gtk_get_theme(win_ptr);
    w->dark_sig = g_signal_connect(settings, "notify::gtk-application-prefer-dark-theme",
        G_CALLBACK(vulpi_gtk_theme_watch_cb), w);
    w->name_sig = g_signal_connect(settings, "notify::gtk-theme-name",
        G_CALLBACK(vulpi_gtk_theme_watch_cb), w);
    g_object_set_data_full(G_OBJECT(win_ptr), "vulpi-theme-watch", w, vulpi_gtk_theme_watch_free);
}

static int vulpi_gtk_unity_launcher_update(const char *app_id, int has_progress, double progress,
    int progress_visible, int has_count, long long count, int count_visible) {
    GDBusConnection *bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    if (bus == NULL) return 0;
    const char *id = (app_id != NULL && app_id[0] != '\0') ? app_id : "vulpi";
    char uri[256];
    snprintf(uri, sizeof uri, "application://%s.desktop", id);
    GVariantBuilder props;
    g_variant_builder_init(&props, G_VARIANT_TYPE_VARDICT);
    if (has_progress) {
        g_variant_builder_add(&props, "{sv}", "progress", g_variant_new_double(progress));
        g_variant_builder_add(&props, "{sv}", "progress-visible",
            g_variant_new_boolean(progress_visible != 0 ? TRUE : FALSE));
    }
    if (has_count) {
        g_variant_builder_add(&props, "{sv}", "count", g_variant_new_int64((gint64)count));
        g_variant_builder_add(&props, "{sv}", "count-visible",
            g_variant_new_boolean(count_visible != 0 ? TRUE : FALSE));
    }
    gboolean ok = g_dbus_connection_emit_signal(
        bus, NULL, "/com/canonical/unity/launcherentry/vulpi",
        "com.canonical.Unity.LauncherEntry", "Update",
        g_variant_new("(s@a{sv})", uri, g_variant_builder_end(&props)), NULL);
    g_object_unref(bus);
    return ok ? 1 : 0;
}

static void vulpi_gtk_request_user_attention(void *win_ptr, int kind) {
    if (win_ptr == NULL) return;
    gtk_window_set_urgency_hint(GTK_WINDOW(win_ptr), kind != 0 ? TRUE : FALSE);
}

static void vulpi_gtk_set_skip_taskbar(void *win_ptr, int skip) {
    if (win_ptr == NULL) return;
    gtk_window_set_skip_taskbar_hint(GTK_WINDOW(win_ptr), skip != 0 ? TRUE : FALSE);
}

static void vulpi_gtk_set_background_color(void *win_ptr, void *view_ptr, int r, int g, int b, int a) {
    if (win_ptr == NULL) return;
    GtkWidget *widget = GTK_WIDGET(win_ptr);
    GdkRGBA bg = { (double)r / 255.0, (double)g / 255.0, (double)b / 255.0, (double)a / 255.0 };
    if (view_ptr != NULL) {
        webkit_web_view_set_background_color(WEBKIT_WEB_VIEW(view_ptr), &bg);
    }
    GtkCssProvider *prev = (GtkCssProvider *)g_object_get_data(G_OBJECT(widget), "vulpi-bg-css");
    if (prev != NULL) {
        gtk_style_context_remove_provider(gtk_widget_get_style_context(widget),
            GTK_STYLE_PROVIDER(prev));
    }
    GtkCssProvider *prov = gtk_css_provider_new();
    char css[128];
    snprintf(css, sizeof css, "window { background-color: rgba(%d, %d, %d, %.4f); }",
        r, g, b, (double)a / 255.0);
    gtk_css_provider_load_from_data(prov, css, -1, NULL);
    gtk_style_context_add_provider(gtk_widget_get_style_context(widget),
        GTK_STYLE_PROVIDER(prov), GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
    g_object_set_data_full(G_OBJECT(widget), "vulpi-bg-css", prov, g_object_unref);
}

static const char *vulpi_gtk_css_cursor_name(const char *icon) {
    if (icon == NULL || strcmp(icon, "default") == 0 || strcmp(icon, "arrow") == 0) return "default";
    if (strcmp(icon, "hand") == 0 || strcmp(icon, "pointer") == 0) return "pointer";
    if (strcmp(icon, "crosshair") == 0) return "crosshair";
    if (strcmp(icon, "move") == 0) return "move";
    if (strcmp(icon, "text") == 0) return "text";
    if (strcmp(icon, "wait") == 0) return "wait";
    if (strcmp(icon, "help") == 0) return "help";
    if (strcmp(icon, "progress") == 0) return "progress";
    if (strcmp(icon, "not_allowed") == 0) return "not-allowed";
    if (strcmp(icon, "context_menu") == 0) return "context-menu";
    if (strcmp(icon, "cell") == 0) return "cell";
    if (strcmp(icon, "vertical_text") == 0) return "vertical-text";
    if (strcmp(icon, "alias") == 0) return "alias";
    if (strcmp(icon, "copy") == 0) return "copy";
    if (strcmp(icon, "no_drop") == 0) return "no-drop";
    if (strcmp(icon, "grab") == 0) return "grab";
    if (strcmp(icon, "grabbing") == 0) return "grabbing";
    if (strcmp(icon, "all_scroll") == 0) return "all-scroll";
    if (strcmp(icon, "zoom_in") == 0) return "zoom-in";
    if (strcmp(icon, "zoom_out") == 0) return "zoom-out";
    if (strcmp(icon, "e_resize") == 0) return "e-resize";
    if (strcmp(icon, "n_resize") == 0) return "n-resize";
    if (strcmp(icon, "ne_resize") == 0) return "ne-resize";
    if (strcmp(icon, "nw_resize") == 0) return "nw-resize";
    if (strcmp(icon, "s_resize") == 0) return "s-resize";
    if (strcmp(icon, "se_resize") == 0) return "se-resize";
    if (strcmp(icon, "sw_resize") == 0) return "sw-resize";
    if (strcmp(icon, "w_resize") == 0) return "w-resize";
    if (strcmp(icon, "ew_resize") == 0) return "ew-resize";
    if (strcmp(icon, "ns_resize") == 0) return "ns-resize";
    if (strcmp(icon, "nesw_resize") == 0) return "nesw-resize";
    if (strcmp(icon, "nwse_resize") == 0) return "nwse-resize";
    if (strcmp(icon, "col_resize") == 0) return "col-resize";
    if (strcmp(icon, "row_resize") == 0) return "row-resize";
    return "default";
}

static void vulpi_gtk_set_cursor_icon(void *win_ptr, const char *icon) {
    if (win_ptr == NULL) return;
    GtkWidget *widget = GTK_WIDGET(win_ptr);
    GdkWindow *gdk_win = gtk_widget_get_window(widget);
    if (gdk_win == NULL) return;
    GdkDisplay *display = gtk_widget_get_display(widget);
    if (display == NULL) return;
    GdkCursor *cursor = gdk_cursor_new_from_name(display, vulpi_gtk_css_cursor_name(icon));
    gdk_window_set_cursor(gdk_win, cursor);
    if (cursor != NULL) g_object_unref(cursor);
}

static void vulpi_gtk_set_cursor_visible(void *win_ptr, int visible) {
    if (win_ptr == NULL) return;
    GtkWidget *widget = GTK_WIDGET(win_ptr);
    GdkWindow *gdk_win = gtk_widget_get_window(widget);
    if (gdk_win == NULL) return;
    if (visible) {
        gdk_window_set_cursor(gdk_win, NULL);
        return;
    }
    GdkDisplay *display = gtk_widget_get_display(widget);
    if (display == NULL) return;
    GdkCursor *blank = gdk_cursor_new_for_display(display, GDK_BLANK_CURSOR);
    gdk_window_set_cursor(gdk_win, blank);
    if (blank != NULL) g_object_unref(blank);
}

static int vulpi_gtk_set_cursor_position(void *win_ptr, double x, double y, int logical) {
    if (win_ptr == NULL || vulpi_gtk_is_wayland_window(win_ptr)) return 0;
    GtkWidget *widget = GTK_WIDGET(win_ptr);
    GdkDisplay *display = gtk_widget_get_display(widget);
    GdkScreen *screen = gtk_widget_get_screen(widget);
    if (display == NULL || screen == NULL) return 0;
    GdkSeat *seat = gdk_display_get_default_seat(display);
    GdkDevice *pointer = seat != NULL ? gdk_seat_get_pointer(seat) : NULL;
    if (pointer == NULL) return 0;
    double scale = logical ? 1.0 : vulpi_gtk_scale_factor(win_ptr);
    int wx = 0, wy = 0;
    gtk_window_get_position(GTK_WINDOW(win_ptr), &wx, &wy);
    int tx = wx + (int)(x / scale);
    int ty = wy + (int)(y / scale);
    gdk_device_warp(pointer, screen, tx, ty);
    return 1;
}

static int vulpi_gtk_set_cursor_grab(void *win_ptr, int grab) {
    if (win_ptr == NULL) return 0;
    GtkWidget *widget = GTK_WIDGET(win_ptr);
    GdkWindow *gdk_win = gtk_widget_get_window(widget);
    GdkDisplay *display = gtk_widget_get_display(widget);
    if (gdk_win == NULL || display == NULL) return 0;
    GdkSeat *seat = gdk_display_get_default_seat(display);
    if (seat == NULL) return 0;
    if (grab) {
        GdkGrabStatus st = gdk_seat_grab(seat, gdk_win, GDK_SEAT_CAPABILITY_ALL_POINTING,
            TRUE, NULL, NULL, NULL, NULL);
        return st == GDK_GRAB_SUCCESS ? 1 : 0;
    }
    gdk_seat_ungrab(seat);
    return 1;
}

static void vulpi_gtk_set_ignore_cursor_events(void *win_ptr, int ignore) {
    if (win_ptr == NULL) return;
    GtkWidget *widget = GTK_WIDGET(win_ptr);
    if (ignore) {
        cairo_region_t *empty = cairo_region_create();
        gtk_widget_input_shape_combine_region(widget, empty);
        cairo_region_destroy(empty);
    } else {
        gtk_widget_input_shape_combine_region(widget, NULL);
    }
}

static void vulpi_gtk_set_visible_on_all_workspaces(void *win_ptr, int visible) {
    if (win_ptr == NULL) return;
    if (visible) gtk_window_stick(GTK_WINDOW(win_ptr));
    else gtk_window_unstick(GTK_WINDOW(win_ptr));
}

#endif
