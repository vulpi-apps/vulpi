// Native desktop clipboard ABI: plain text, HTML (with text fallback),
// images (PNG/RGBA with pre-decode dimension bounds), and clear (`#279`).
// Returned strings and byte buffers belong to the caller.
#ifndef VULPI_CLIPBOARD_NATIVE_H
#define VULPI_CLIPBOARD_NATIVE_H

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

static char *vulpi_clipboard_copy(const char *text, int limit, int *status) {
    if (!text || limit < 0) return NULL;
    size_t max_len = (size_t)limit;
    size_t len = strnlen(text, max_len + 1);
    if (len > max_len) return NULL;
    char *out = (char *)calloc(len + 1, 1);
    if (out) {
        for (size_t i = 0; i <= len; ++i) out[i] = text[i];
        *status = 1;
    }
    return out;
}

static void vulpi_clipboard_free(char *text) { free(text); }
static void vulpi_clipboard_free_bytes(unsigned char *buf) { free(buf); }

static void vulpi_copy_bytes(unsigned char *dst, const unsigned char *src, size_t n) {
    for (size_t i = 0; i < n; ++i) {
        dst[i] = src[i];
    }
}

static unsigned char *vulpi_alloc_copy_bytes(const unsigned char *src, size_t n) {
    if (!src || n == 0) return NULL;
    unsigned char *out = (unsigned char *)calloc(n, 1);
    if (!out) return NULL;
    vulpi_copy_bytes(out, src, n);
    return out;
}

static uint32_t vulpi_be32(const unsigned char *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
           ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

// Validate PNG signature + IHDR dimensions BEFORE allocating/decoding.
static int vulpi_validate_png_ihdr(const unsigned char *data, size_t len,
                                   int max_bytes, int max_w, int max_h,
                                   uint64_t max_pixels, int *out_w, int *out_h) {
    if (!data || len < 24 || len > (size_t)max_bytes) return 0;
    static const unsigned char sig[8] = {0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A};
    if (memcmp(data, sig, 8) != 0) return 0;
    if (vulpi_be32(data + 8) != 13) return 0;
    if (data[12] != 'I' || data[13] != 'H' || data[14] != 'D' || data[15] != 'R') return 0;
    uint32_t w = vulpi_be32(data + 16);
    uint32_t h = vulpi_be32(data + 20);
    if (w == 0 || h == 0 || w > (uint32_t)max_w || h > (uint32_t)max_h) return 0;
    uint64_t px = (uint64_t)w * (uint64_t)h;
    if (px > max_pixels || px * 4ULL > (uint64_t)max_bytes) return 0;
    if (out_w) *out_w = (int)w;
    if (out_h) *out_h = (int)h;
    return 1;
}

#if defined(_WIN32)
#include <windows.h>
#include <wchar.h>

static HWND vulpi_win_clip_owner(void) {
    return CreateWindowExW(0, L"STATIC", L"", 0, 0, 0, 0, 0,
        HWND_MESSAGE, NULL, GetModuleHandleW(NULL), NULL);
}

static char *vulpi_clipboard_read(int limit, int *status) {
    *status = -1;
    if (!OpenClipboard(NULL)) return NULL;
    char *out = NULL;
    if (!IsClipboardFormatAvailable(CF_UNICODETEXT)) {
        *status = 0;
        CloseClipboard();
        return NULL;
    }
    HANDLE data = GetClipboardData(CF_UNICODETEXT);
    if (data) {
        SIZE_T bytes = GlobalSize(data);
        const wchar_t *wide = (const wchar_t *)GlobalLock(data);
        if (wide) {
            size_t units = bytes / sizeof(wchar_t);
            if (units > (size_t)limit + 1) units = (size_t)limit + 1;
            if (wmemchr(wide, L'\0', units)) {
                int n = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS,
                    wide, -1, NULL, 0, NULL, NULL);
                if (n > 0 && n - 1 <= limit) {
                    out = (char *)calloc((size_t)n, 1);
                    if (out && !WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS,
                        wide, -1, out, n, NULL, NULL)) {
                        free(out); out = NULL;
                    }
                    if (out) *status = 1;
                }
            }
            GlobalUnlock(data);
        }
    }
    CloseClipboard();
    return out;
}

static int vulpi_clipboard_write(const char *text) {
    int n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text, -1, NULL, 0);
    if (n <= 0) return 0;
    HGLOBAL data = GlobalAlloc(GMEM_MOVEABLE, (SIZE_T)n * sizeof(wchar_t));
    if (!data) return 0;
    wchar_t *wide = (wchar_t *)GlobalLock(data);
    if (!wide) { GlobalFree(data); return 0; }
    int converted = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text, -1, wide, n);
    GlobalUnlock(data);
    if (!converted) { GlobalFree(data); return 0; }
    HWND owner = vulpi_win_clip_owner();
    if (!owner) { GlobalFree(data); return 0; }
    int ok = 0;
    if (OpenClipboard(owner)) {
        if (EmptyClipboard() && SetClipboardData(CF_UNICODETEXT, data)) {
            ok = 1;
            data = NULL;
        }
        CloseClipboard();
    }
    DestroyWindow(owner);
    if (data) GlobalFree(data);
    return ok;
}

static int vulpi_clipboard_clear(void) {
    HWND owner = vulpi_win_clip_owner();
    if (!owner) return 0;
    int ok = 0;
    if (OpenClipboard(owner)) {
        ok = EmptyClipboard() ? 1 : 0;
        CloseClipboard();
    }
    DestroyWindow(owner);
    return ok;
}

static char *vulpi_clipboard_read_html(int limit, int *status) {
    *status = -1;
    UINT fmt = RegisterClipboardFormatW(L"HTML Format");
    if (!fmt || !OpenClipboard(NULL)) return NULL;
    char *out = NULL;
    if (!IsClipboardFormatAvailable(fmt)) {
        *status = 0;
        CloseClipboard();
        return NULL;
    }
    HANDLE data = GetClipboardData(fmt);
    if (data) {
        SIZE_T bytes = GlobalSize(data);
        const char *raw = (const char *)GlobalLock(data);
        if (raw) {
            size_t len = strnlen(raw, bytes);
            if (len <= (size_t)limit) {
                out = (char *)calloc(len + 1, 1);
                if (out) {
                    vulpi_copy_bytes((unsigned char *)out, (const unsigned char *)raw, len);
                    *status = 1;
                }
            }
            GlobalUnlock(data);
        }
    }
    CloseClipboard();
    return out;
}

static int vulpi_clipboard_write_html(const char *cf_html, const char *alt_text) {
    if (!cf_html || !alt_text) return 0;
    UINT fmt = RegisterClipboardFormatW(L"HTML Format");
    if (!fmt) return 0;

    size_t html_len = strnlen(cf_html, 16 * 1024 * 1024 + 1024);
    HGLOBAL h_html = GlobalAlloc(GMEM_MOVEABLE, html_len + 1);
    if (!h_html) return 0;
    char *dst = (char *)GlobalLock(h_html);
    if (!dst) { GlobalFree(h_html); return 0; }
    vulpi_copy_bytes((unsigned char *)dst, (const unsigned char *)cf_html, html_len + 1);
    GlobalUnlock(h_html);

    int wn = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, alt_text, -1, NULL, 0);
    if (wn <= 0) { GlobalFree(h_html); return 0; }
    HGLOBAL h_txt = GlobalAlloc(GMEM_MOVEABLE, (SIZE_T)wn * sizeof(wchar_t));
    if (!h_txt) { GlobalFree(h_html); return 0; }
    wchar_t *wdst = (wchar_t *)GlobalLock(h_txt);
    if (!wdst) { GlobalFree(h_html); GlobalFree(h_txt); return 0; }
    int conv = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, alt_text, -1, wdst, wn);
    GlobalUnlock(h_txt);
    if (!conv) { GlobalFree(h_html); GlobalFree(h_txt); return 0; }

    HWND owner = vulpi_win_clip_owner();
    if (!owner) { GlobalFree(h_html); GlobalFree(h_txt); return 0; }
    int ok = 0;
    if (OpenClipboard(owner)) {
        if (EmptyClipboard()) {
            if (SetClipboardData(fmt, h_html)) h_html = NULL;
            if (SetClipboardData(CF_UNICODETEXT, h_txt)) h_txt = NULL;
            if (!h_html && !h_txt) ok = 1;
        }
        CloseClipboard();
    }
    DestroyWindow(owner);
    if (h_html) GlobalFree(h_html);
    if (h_txt) GlobalFree(h_txt);
    return ok;
}

static unsigned char *vulpi_clipboard_read_image(int max_bytes, int max_w, int max_h,
                                                 uint64_t max_pixels, int *out_len,
                                                 int *out_w, int *out_h, int *status) {
    *status = -1;
    *out_len = 0;
    *out_w = 0;
    *out_h = 0;
    UINT png_fmt = RegisterClipboardFormatW(L"PNG");
    if (!OpenClipboard(NULL)) return NULL;
    unsigned char *out = NULL;
    if (png_fmt && IsClipboardFormatAvailable(png_fmt)) {
        HANDLE data = GetClipboardData(png_fmt);
        if (data) {
            SIZE_T bytes = GlobalSize(data);
            const unsigned char *raw = (const unsigned char *)GlobalLock(data);
            if (raw) {
                int w = 0, h = 0;
                if (vulpi_validate_png_ihdr(raw, (size_t)bytes, max_bytes, max_w, max_h,
                                            max_pixels, &w, &h)) {
                    out = vulpi_alloc_copy_bytes(raw, (size_t)bytes);
                    if (out) {
                        *out_len = (int)bytes;
                        *out_w = w;
                        *out_h = h;
                        *status = 1;
                    }
                }
                GlobalUnlock(data);
            }
        }
        CloseClipboard();
        return out;
    }
    *status = 0;
    CloseClipboard();
    return NULL;
}

static int vulpi_clipboard_write_image_png(const unsigned char *png, int png_len,
                                           int max_bytes, int max_w, int max_h,
                                           uint64_t max_pixels) {
    int w = 0, h = 0;
    if (!vulpi_validate_png_ihdr(png, (size_t)png_len, max_bytes, max_w, max_h,
                                 max_pixels, &w, &h)) {
        return 0;
    }
    UINT png_fmt = RegisterClipboardFormatW(L"PNG");
    if (!png_fmt) return 0;
    HGLOBAL h_png = GlobalAlloc(GMEM_MOVEABLE, (SIZE_T)png_len);
    if (!h_png) return 0;
    unsigned char *dst = (unsigned char *)GlobalLock(h_png);
    if (!dst) { GlobalFree(h_png); return 0; }
    vulpi_copy_bytes(dst, png, (size_t)png_len);
    GlobalUnlock(h_png);

    HWND owner = vulpi_win_clip_owner();
    if (!owner) { GlobalFree(h_png); return 0; }
    int ok = 0;
    if (OpenClipboard(owner)) {
        if (EmptyClipboard() && SetClipboardData(png_fmt, h_png)) {
            h_png = NULL;
            ok = 1;
        }
        CloseClipboard();
    }
    DestroyWindow(owner);
    if (h_png) GlobalFree(h_png);
    return ok;
}

#elif defined(__APPLE__)
#import <Cocoa/Cocoa.h>

static char *vulpi_clipboard_read(int limit, int *status) {
    *status = -1;
    if (![NSThread isMainThread] || CGMainDisplayID() == 0) return NULL;
    @autoreleasepool {
        NSPasteboard *board = [NSPasteboard generalPasteboard];
        if (!board) return NULL;
        NSString *text = [board stringForType:NSPasteboardTypeString];
        if (!text) { *status = 0; return NULL; }
        NSData *bytes = [text dataUsingEncoding:NSUTF8StringEncoding];
        if (!bytes || bytes.length > (NSUInteger)limit) return NULL;
        if (bytes.length && memchr(bytes.bytes, 0, bytes.length)) return NULL;
        return vulpi_clipboard_copy(text.UTF8String, limit, status);
    }
}

static int vulpi_clipboard_write(const char *text) {
    if (![NSThread isMainThread] || CGMainDisplayID() == 0) return 0;
    @autoreleasepool {
        NSString *value = [NSString stringWithUTF8String:text];
        NSPasteboard *board = [NSPasteboard generalPasteboard];
        if (!value || !board) return 0;
        [board clearContents];
        return [board setString:value forType:NSPasteboardTypeString] ? 1 : 0;
    }
}

static int vulpi_clipboard_clear(void) {
    if (![NSThread isMainThread] || CGMainDisplayID() == 0) return 0;
    @autoreleasepool {
        NSPasteboard *board = [NSPasteboard generalPasteboard];
        if (!board) return 0;
        [board clearContents];
        return 1;
    }
}

static char *vulpi_clipboard_read_html(int limit, int *status) {
    *status = -1;
    if (![NSThread isMainThread] || CGMainDisplayID() == 0) return NULL;
    @autoreleasepool {
        NSPasteboard *board = [NSPasteboard generalPasteboard];
        if (!board) return NULL;
        NSString *html = [board stringForType:NSPasteboardTypeHTML];
        if (!html) { *status = 0; return NULL; }
        NSData *bytes = [html dataUsingEncoding:NSUTF8StringEncoding];
        if (!bytes || bytes.length > (NSUInteger)limit) return NULL;
        if (bytes.length && memchr(bytes.bytes, 0, bytes.length)) return NULL;
        return vulpi_clipboard_copy(html.UTF8String, limit, status);
    }
}

static int vulpi_clipboard_write_html(const char *html, const char *alt_text) {
    if (!html || !alt_text || ![NSThread isMainThread] || CGMainDisplayID() == 0) return 0;
    @autoreleasepool {
        NSString *hval = [NSString stringWithUTF8String:html];
        NSString *tval = [NSString stringWithUTF8String:alt_text];
        NSPasteboard *board = [NSPasteboard generalPasteboard];
        if (!hval || !tval || !board) return 0;
        [board clearContents];
        [board declareTypes:@[NSPasteboardTypeHTML, NSPasteboardTypeString] owner:nil];
        BOOL ok1 = [board setString:hval forType:NSPasteboardTypeHTML];
        BOOL ok2 = [board setString:tval forType:NSPasteboardTypeString];
        return (ok1 && ok2) ? 1 : 0;
    }
}

static unsigned char *vulpi_clipboard_read_image(int max_bytes, int max_w, int max_h,
                                                 uint64_t max_pixels, int *out_len,
                                                 int *out_w, int *out_h, int *status) {
    *status = -1;
    *out_len = 0;
    *out_w = 0;
    *out_h = 0;
    if (![NSThread isMainThread] || CGMainDisplayID() == 0) return NULL;
    @autoreleasepool {
        NSPasteboard *board = [NSPasteboard generalPasteboard];
        if (!board) return NULL;
        NSData *png_data = [board dataForType:NSPasteboardTypePNG];
        if (png_data && png_data.length > 0) {
            int w = 0, h = 0;
            if (!vulpi_validate_png_ihdr((const unsigned char *)png_data.bytes,
                                         (size_t)png_data.length, max_bytes, max_w, max_h,
                                         max_pixels, &w, &h)) {
                return NULL;
            }
            unsigned char *out = vulpi_alloc_copy_bytes((const unsigned char *)png_data.bytes, (size_t)png_data.length);
            if (!out) return NULL;
            *out_len = (int)png_data.length;
            *out_w = w;
            *out_h = h;
            *status = 1;
            return out;
        }
        NSData *tiff_data = [board dataForType:NSPasteboardTypeTIFF];
        if (!tiff_data || tiff_data.length == 0) {
            *status = 0;
            return NULL;
        }
        NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:tiff_data];
        if (!rep) return NULL;
        NSInteger pw = rep.pixelsWide;
        NSInteger ph = rep.pixelsHigh;
        if (pw <= 0 || ph <= 0 || pw > max_w || ph > max_h ||
            (uint64_t)pw * (uint64_t)ph > max_pixels) {
            return NULL;
        }
        NSData *converted = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        if (!converted || converted.length == 0 || converted.length > (NSUInteger)max_bytes) {
            return NULL;
        }
        unsigned char *out = vulpi_alloc_copy_bytes((const unsigned char *)converted.bytes, (size_t)converted.length);
        if (!out) return NULL;
        *out_len = (int)converted.length;
        *out_w = (int)pw;
        *out_h = (int)ph;
        *status = 1;
        return out;
    }
}

static int vulpi_clipboard_write_image_png(const unsigned char *png, int png_len,
                                           int max_bytes, int max_w, int max_h,
                                           uint64_t max_pixels) {
    if (![NSThread isMainThread] || CGMainDisplayID() == 0) return 0;
    int w = 0, h = 0;
    if (!vulpi_validate_png_ihdr(png, (size_t)png_len, max_bytes, max_w, max_h,
                                 max_pixels, &w, &h)) {
        return 0;
    }
    @autoreleasepool {
        NSPasteboard *board = [NSPasteboard generalPasteboard];
        if (!board) return 0;
        NSData *data = [NSData dataWithBytes:png length:(NSUInteger)png_len];
        if (!data) return 0;
        [board clearContents];
        [board declareTypes:@[NSPasteboardTypePNG] owner:nil];
        return [board setData:data forType:NSPasteboardTypePNG] ? 1 : 0;
    }
}

#elif defined(__linux__)
#include <gtk/gtk.h>

typedef struct VulpiGtkHtmlPayload {
    char *html;
    size_t html_len;
    char *alt_text;
    size_t alt_len;
} VulpiGtkHtmlPayload;

static void vulpi_gtk_html_get_cb(GtkClipboard *clipboard, GtkSelectionData *selection,
                                  guint info, gpointer user_data) {
    (void)clipboard;
    VulpiGtkHtmlPayload *p = (VulpiGtkHtmlPayload *)user_data;
    if (!p) return;
    if (info == 1) {
        GdkAtom html_atom = gdk_atom_intern("text/html", FALSE);
        gtk_selection_data_set(selection, html_atom, 8,
                               (const guchar *)p->html, (gint)p->html_len);
    } else {
        gtk_selection_data_set_text(selection, p->alt_text, (gint)p->alt_len);
    }
}

static void vulpi_gtk_html_clear_cb(GtkClipboard *clipboard, gpointer user_data) {
    (void)clipboard;
    VulpiGtkHtmlPayload *p = (VulpiGtkHtmlPayload *)user_data;
    if (!p) return;
    free(p->html);
    free(p->alt_text);
    free(p);
}

static char *vulpi_clipboard_read(int limit, int *status) {
    *status = -1;
    if (!gtk_init_check(NULL, NULL)) return NULL;
    GtkClipboard *board = gtk_clipboard_get(GDK_SELECTION_CLIPBOARD);
    if (!board) return NULL;
    if (!gtk_clipboard_wait_is_text_available(board)) {
        *status = 0;
        return NULL;
    }
    char *text = gtk_clipboard_wait_for_text(board);
    char *out = NULL;
    if (text && g_utf8_validate(text, -1, NULL))
        out = vulpi_clipboard_copy(text, limit, status);
    g_free(text);
    return out;
}

static int vulpi_clipboard_write(const char *text) {
    if (!g_utf8_validate(text, -1, NULL) || !gtk_init_check(NULL, NULL)) return 0;
    GtkClipboard *board = gtk_clipboard_get(GDK_SELECTION_CLIPBOARD);
    if (!board) return 0;
    gtk_clipboard_set_text(board, text, -1);
    gtk_clipboard_set_can_store(board, NULL, 0);
    gtk_clipboard_store(board);
    return 1;
}

static int vulpi_clipboard_clear(void) {
    if (!gtk_init_check(NULL, NULL)) return 0;
    GtkClipboard *board = gtk_clipboard_get(GDK_SELECTION_CLIPBOARD);
    if (!board) return 0;
    gtk_clipboard_clear(board);
    return 1;
}

static char *vulpi_clipboard_read_html(int limit, int *status) {
    *status = -1;
    if (!gtk_init_check(NULL, NULL)) return NULL;
    GtkClipboard *board = gtk_clipboard_get(GDK_SELECTION_CLIPBOARD);
    if (!board) return NULL;
    GdkAtom html_atom = gdk_atom_intern("text/html", FALSE);
    GtkSelectionData *sel = gtk_clipboard_wait_for_contents(board, html_atom);
    if (!sel) {
        *status = 0;
        return NULL;
    }
    gint len = 0;
    const guchar *raw = gtk_selection_data_get_data_with_length(sel, &len);
    char *out = NULL;
    if (raw && len >= 0 && len <= limit) {
        if (len >= 2 && raw[0] == 0xFF && raw[1] == 0xFE) {
            gsize bytes_written = 0;
            gchar *conv = g_convert((const gchar *)(raw + 2), (gssize)(len - 2),
                                    "UTF-8", "UTF-16LE", NULL, &bytes_written, NULL);
            if (conv && bytes_written <= (gsize)limit) {
                out = vulpi_clipboard_copy(conv, limit, status);
            }
            if (conv) g_free(conv);
        } else if (g_utf8_validate((const gchar *)raw, (gssize)len, NULL)) {
            out = (char *)calloc((size_t)len + 1, 1);
            if (out) {
                vulpi_copy_bytes((unsigned char *)out, (const unsigned char *)raw, (size_t)len);
                *status = 1;
            }
        }
    }
    gtk_selection_data_free(sel);
    return out;
}

static int vulpi_clipboard_write_html(const char *html, const char *alt_text) {
    if (!html || !alt_text) return 0;
    if (!g_utf8_validate(html, -1, NULL) || !g_utf8_validate(alt_text, -1, NULL)) return 0;
    if (!gtk_init_check(NULL, NULL)) return 0;
    GtkClipboard *board = gtk_clipboard_get(GDK_SELECTION_CLIPBOARD);
    if (!board) return 0;
    VulpiGtkHtmlPayload *payload = (VulpiGtkHtmlPayload *)calloc(1, sizeof(VulpiGtkHtmlPayload));
    if (!payload) return 0;
    payload->html_len = strnlen(html, 16 * 1024 * 1024 + 1);
    payload->alt_len = strnlen(alt_text, 16 * 1024 * 1024 + 1);
    payload->html = (char *)calloc(payload->html_len + 1, 1);
    payload->alt_text = (char *)calloc(payload->alt_len + 1, 1);
    if (!payload->html || !payload->alt_text) {
        free(payload->html);
        free(payload->alt_text);
        free(payload);
        return 0;
    }
    vulpi_copy_bytes((unsigned char *)payload->html, (const unsigned char *)html, payload->html_len);
    vulpi_copy_bytes((unsigned char *)payload->alt_text, (const unsigned char *)alt_text, payload->alt_len);

    GtkTargetEntry targets[4] = {
        { (gchar *)"text/html", 0, 1 },
        { (gchar *)"UTF8_STRING", 0, 2 },
        { (gchar *)"text/plain;charset=utf-8", 0, 2 },
        { (gchar *)"STRING", 0, 2 },
    };
    gboolean ok = gtk_clipboard_set_with_data(board, targets, 4,
                                              vulpi_gtk_html_get_cb,
                                              vulpi_gtk_html_clear_cb,
                                              payload);
    if (!ok) {
        vulpi_gtk_html_clear_cb(board, payload);
        return 0;
    }
    gtk_clipboard_set_can_store(board, targets, 4);
    gtk_clipboard_store(board);
    return 1;
}

static unsigned char *vulpi_clipboard_read_image(int max_bytes, int max_w, int max_h,
                                                 uint64_t max_pixels, int *out_len,
                                                 int *out_w, int *out_h, int *status) {
    *status = -1;
    *out_len = 0;
    *out_w = 0;
    *out_h = 0;
    if (!gtk_init_check(NULL, NULL)) return NULL;
    GtkClipboard *board = gtk_clipboard_get(GDK_SELECTION_CLIPBOARD);
    if (!board) return NULL;

    // Prefer raw image/png target so IHDR dimensions are verified BEFORE decoding.
    GdkAtom png_atom = gdk_atom_intern("image/png", FALSE);
    GtkSelectionData *sel = gtk_clipboard_wait_for_contents(board, png_atom);
    if (sel) {
        gint len = 0;
        const guchar *raw = gtk_selection_data_get_data_with_length(sel, &len);
        unsigned char *out = NULL;
        int w = 0, h = 0;
        if (raw && len > 0 && vulpi_validate_png_ihdr(raw, (size_t)len, max_bytes,
                                                      max_w, max_h, max_pixels, &w, &h)) {
            out = vulpi_alloc_copy_bytes(raw, (size_t)len);
            if (out) {
                *out_len = (int)len;
                *out_w = w;
                *out_h = h;
                *status = 1;
            }
        }
        gtk_selection_data_free(sel);
        return out;
    }

    if (!gtk_clipboard_wait_is_image_available(board)) {
        *status = 0;
        return NULL;
    }
    GdkPixbuf *pixbuf = gtk_clipboard_wait_for_image(board);
    if (!pixbuf) return NULL;
    int pw = gdk_pixbuf_get_width(pixbuf);
    int ph = gdk_pixbuf_get_height(pixbuf);
    if (pw <= 0 || ph <= 0 || pw > max_w || ph > max_h ||
        (uint64_t)pw * (uint64_t)ph > max_pixels) {
        g_object_unref(pixbuf);
        return NULL;
    }
    gchar *png_buf = NULL;
    gsize png_len = 0;
    unsigned char *out = NULL;
    if (gdk_pixbuf_save_to_buffer(pixbuf, &png_buf, &png_len, "png", NULL, NULL)) {
        if (png_buf && png_len > 0 && png_len <= (gsize)max_bytes) {
            out = vulpi_alloc_copy_bytes((const unsigned char *)png_buf, (size_t)png_len);
            if (out) {
                *out_len = (int)png_len;
                *out_w = pw;
                *out_h = ph;
                *status = 1;
            }
        }
        if (png_buf) g_free(png_buf);
    }
    g_object_unref(pixbuf);
    return out;
}

static int vulpi_clipboard_write_image_png(const unsigned char *png, int png_len,
                                           int max_bytes, int max_w, int max_h,
                                           uint64_t max_pixels) {
    int w = 0, h = 0;
    if (!vulpi_validate_png_ihdr(png, (size_t)png_len, max_bytes, max_w, max_h,
                                 max_pixels, &w, &h)) {
        return 0;
    }
    if (!gtk_init_check(NULL, NULL)) return 0;
    GtkClipboard *board = gtk_clipboard_get(GDK_SELECTION_CLIPBOARD);
    if (!board) return 0;

    GdkPixbufLoader *loader = gdk_pixbuf_loader_new_with_type("png", NULL);
    if (!loader) return 0;
    gboolean wrote = gdk_pixbuf_loader_write(loader, png, (gsize)png_len, NULL);
    gboolean closed = gdk_pixbuf_loader_close(loader, NULL);
    if (!wrote || !closed) {
        g_object_unref(loader);
        return 0;
    }
    GdkPixbuf *pixbuf = gdk_pixbuf_loader_get_pixbuf(loader);
    if (!pixbuf) {
        g_object_unref(loader);
        return 0;
    }
    gtk_clipboard_set_image(board, pixbuf);
    gtk_clipboard_set_can_store(board, NULL, 0);
    gtk_clipboard_store(board);
    g_object_unref(loader);
    return 1;
}
#endif
#endif
