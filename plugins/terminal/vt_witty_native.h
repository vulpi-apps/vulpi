#ifndef VULPI_TERMINAL_VT_WITTY_NATIVE_H
#define VULPI_TERMINAL_VT_WITTY_NATIVE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#include <windows.h>
#elif (defined(__linux__) && !defined(__ANDROID__)) || defined(__APPLE__)
#if defined(__APPLE__)
#include <TargetConditionals.h>
#endif
#if !defined(__APPLE__) || (!defined(TARGET_OS_IPHONE) || !TARGET_OS_IPHONE)
#define VULPI_WITTY_HAS_DLOPEN 1
#include <dlfcn.h>
#endif
#endif

/*
 * Matches witty-terminal/witty include/witty/vt/*.h and lib_vt_c.v C ABI.
 */
typedef int32_t VulpiWittyResult;
#define VULPI_WITTY_SUCCESS 0

typedef struct {
    uint8_t r;
    uint8_t g;
    uint8_t b;
} VulpiWittyRgb;

typedef struct {
    const uint16_t *full_ptr;
    size_t full_len;
    const uint16_t *partial_ptr;
    size_t partial_len;
} VulpiWittySgrUnknown;

typedef union {
    VulpiWittySgrUnknown unknown;
    int32_t underline;
    VulpiWittyRgb underline_color;
    uint8_t underline_color_256;
    VulpiWittyRgb direct_color_fg;
    VulpiWittyRgb direct_color_bg;
    uint8_t bg_8;
    uint8_t fg_8;
    uint8_t bright_bg_8;
    uint8_t bright_fg_8;
    uint8_t bg_256;
    uint8_t fg_256;
    uint64_t _padding[8];
} VulpiWittySgrAttrValue;

typedef struct {
    int32_t tag;
    VulpiWittySgrAttrValue value;
} VulpiWittySgrAttr;

typedef VulpiWittyResult (*vulpi_witty_sgr_new_fn)(const void *allocator, void **out);
typedef void (*vulpi_witty_sgr_free_fn)(void *parser);
typedef void (*vulpi_witty_sgr_reset_fn)(void *parser);
typedef VulpiWittyResult (*vulpi_witty_sgr_set_params_fn)(
    void *parser, const uint16_t *params, const char *seps, size_t len);
typedef bool (*vulpi_witty_sgr_next_fn)(void *parser, VulpiWittySgrAttr *attr);

typedef VulpiWittyResult (*vulpi_witty_osc_new_fn)(const void *allocator, void **out);
typedef void (*vulpi_witty_osc_free_fn)(void *parser);
typedef void (*vulpi_witty_osc_reset_fn)(void *parser);
typedef void (*vulpi_witty_osc_next_fn)(void *parser, uint8_t byte);
typedef void *(*vulpi_witty_osc_end_fn)(void *parser, uint8_t terminator);
typedef int32_t (*vulpi_witty_osc_command_type_fn)(void *cmd);
typedef bool (*vulpi_witty_osc_command_data_fn)(void *cmd, int32_t data_kind, void *out);

typedef bool (*vulpi_witty_paste_is_safe_fn)(const char *data, size_t len);
typedef uint32_t (*vulpi_witty_abi_version_fn)(void);
typedef const char *(*vulpi_witty_version_string_fn)(void);

typedef struct {
    void *dl_handle;
    void *sgr_parser;
    void *osc_parser;
    uint32_t abi_version;
    char library_path[256];
    char version_string[64];

    vulpi_witty_sgr_new_fn sgr_new;
    vulpi_witty_sgr_free_fn sgr_free;
    vulpi_witty_sgr_reset_fn sgr_reset;
    vulpi_witty_sgr_set_params_fn sgr_set_params;
    vulpi_witty_sgr_next_fn sgr_next;

    vulpi_witty_osc_new_fn osc_new;
    vulpi_witty_osc_free_fn osc_free;
    vulpi_witty_osc_reset_fn osc_reset;
    vulpi_witty_osc_next_fn osc_next;
    vulpi_witty_osc_end_fn osc_end;
    vulpi_witty_osc_command_type_fn osc_command_type;
    vulpi_witty_osc_command_data_fn osc_command_data;

    vulpi_witty_paste_is_safe_fn paste_is_safe;
    vulpi_witty_abi_version_fn abi_version_fn;
    vulpi_witty_version_string_fn version_string_fn;
} VulpiWittyVtHandle;

static void *vulpi_witty_dlopen_one(const char *path) {
    if (!path || path[0] == '\0') {
        return NULL;
    }
#if defined(_WIN32)
    return (void *)LoadLibraryA(path);
#elif defined(VULPI_WITTY_HAS_DLOPEN)
    /* Use RTLD_NOW so any unresolved symbol in an installed libwitty-vt fails
     * safely at probe time instead of terminating the host lazily on first call. */
    return dlopen(path, RTLD_NOW | RTLD_LOCAL);
#else
    (void)path;
    return NULL;
#endif
}

static void *vulpi_witty_dlsym(void *handle, const char *sym) {
    if (!handle || !sym) {
        return NULL;
    }
#if defined(_WIN32)
    return (void *)GetProcAddress((HMODULE)handle, sym);
#elif defined(VULPI_WITTY_HAS_DLOPEN)
    return dlsym(handle, sym);
#else
    (void)sym;
    return NULL;
#endif
}

static void vulpi_witty_dlclose(void *handle) {
    if (!handle) {
        return;
    }
#if defined(_WIN32)
    FreeLibrary((HMODULE)handle);
#elif defined(VULPI_WITTY_HAS_DLOPEN)
    dlclose(handle);
#endif
}

static void vulpi_witty_vt_close(VulpiWittyVtHandle *h) {
    if (!h) {
        return;
    }
    if (h->sgr_parser && h->sgr_free) {
        h->sgr_free(h->sgr_parser);
        h->sgr_parser = NULL;
    }
    if (h->osc_parser && h->osc_free) {
        h->osc_free(h->osc_parser);
        h->osc_parser = NULL;
    }
    if (h->dl_handle) {
        vulpi_witty_dlclose(h->dl_handle);
        h->dl_handle = NULL;
    }
    free(h);
}

static void *vulpi_witty_dlsym_any(void *handle, const char *primary, const char *fallback) {
    void *sym = vulpi_witty_dlsym(handle, primary);
    if (!sym && fallback) {
        sym = vulpi_witty_dlsym(handle, fallback);
    }
    return sym;
}

static int vulpi_witty_bind_symbols(VulpiWittyVtHandle *h) {
    /* Support both witty-terminal/witty native `witty_*` symbols and Ghostty-compatible `ghostty_*` aliases. */
    h->sgr_new = (vulpi_witty_sgr_new_fn)vulpi_witty_dlsym_any(h->dl_handle, "witty_sgr_new", "ghostty_sgr_new");
    h->sgr_free = (vulpi_witty_sgr_free_fn)vulpi_witty_dlsym_any(h->dl_handle, "witty_sgr_free", "ghostty_sgr_free");
    h->sgr_reset = (vulpi_witty_sgr_reset_fn)vulpi_witty_dlsym_any(h->dl_handle, "witty_sgr_reset", "ghostty_sgr_reset");
    h->sgr_set_params = (vulpi_witty_sgr_set_params_fn)vulpi_witty_dlsym_any(h->dl_handle, "witty_sgr_set_params", "ghostty_sgr_set_params");
    h->sgr_next = (vulpi_witty_sgr_next_fn)vulpi_witty_dlsym_any(h->dl_handle, "witty_sgr_next", "ghostty_sgr_next");

    h->osc_new = (vulpi_witty_osc_new_fn)vulpi_witty_dlsym_any(h->dl_handle, "witty_osc_new", "ghostty_osc_new");
    h->osc_free = (vulpi_witty_osc_free_fn)vulpi_witty_dlsym_any(h->dl_handle, "witty_osc_free", "ghostty_osc_free");
    h->osc_reset = (vulpi_witty_osc_reset_fn)vulpi_witty_dlsym_any(h->dl_handle, "witty_osc_reset", "ghostty_osc_reset");
    h->osc_next = (vulpi_witty_osc_next_fn)vulpi_witty_dlsym_any(h->dl_handle, "witty_osc_next", "ghostty_osc_next");
    h->osc_end = (vulpi_witty_osc_end_fn)vulpi_witty_dlsym_any(h->dl_handle, "witty_osc_end", "ghostty_osc_end");
    h->osc_command_type = (vulpi_witty_osc_command_type_fn)vulpi_witty_dlsym_any(h->dl_handle, "witty_osc_command_type", "ghostty_osc_command_type");
    h->osc_command_data = (vulpi_witty_osc_command_data_fn)vulpi_witty_dlsym_any(h->dl_handle, "witty_osc_command_data", "ghostty_osc_command_data");

    h->paste_is_safe = (vulpi_witty_paste_is_safe_fn)vulpi_witty_dlsym_any(h->dl_handle, "witty_paste_is_safe", "ghostty_paste_is_safe");
    h->abi_version_fn = (vulpi_witty_abi_version_fn)vulpi_witty_dlsym_any(h->dl_handle, "witty_vt_abi_version", "ghostty_vt_abi_version");
    h->version_string_fn = (vulpi_witty_version_string_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_version_string");

    if (!h->sgr_new || !h->sgr_free || !h->sgr_set_params || !h->sgr_next ||
        !h->osc_new || !h->osc_free || !h->osc_reset || !h->osc_next ||
        !h->osc_end || !h->osc_command_type || !h->osc_command_data ||
        !h->paste_is_safe) {
        return 0;
    }
    return 1;
}

static VulpiWittyVtHandle *vulpi_witty_vt_open(const char *override_path) {
    const char *candidates[8];
    int count = 0;
    if (override_path && override_path[0] != '\0') {
        candidates[count++] = override_path;
    }
#if defined(_WIN32)
    candidates[count++] = "witty-vt.dll";
    candidates[count++] = "libwitty-vt.dll";
    candidates[count++] = "witty_vt.dll";
    candidates[count++] = "libwitty_vt.dll";
#elif defined(__APPLE__)
    candidates[count++] = "libwitty-vt.0.dylib";
    candidates[count++] = "libwitty-vt.dylib";
    candidates[count++] = "libwitty_vt.dylib";
#elif defined(__linux__)
    candidates[count++] = "libwitty-vt.so.0";
    candidates[count++] = "libwitty-vt.so";
    candidates[count++] = "libwitty_vt.so";
#endif

    for (int i = 0; i < count; i++) {
        void *dl = vulpi_witty_dlopen_one(candidates[i]);
        if (!dl) {
            continue;
        }
        VulpiWittyVtHandle *h = (VulpiWittyVtHandle *)calloc(1, sizeof(VulpiWittyVtHandle));
        if (!h) {
            vulpi_witty_dlclose(dl);
            return NULL;
        }
        h->dl_handle = dl;
        if (!vulpi_witty_bind_symbols(h)) {
            vulpi_witty_vt_close(h);
            continue;
        }
        if (h->sgr_new(NULL, &h->sgr_parser) != VULPI_WITTY_SUCCESS ||
            h->osc_new(NULL, &h->osc_parser) != VULPI_WITTY_SUCCESS) {
            vulpi_witty_vt_close(h);
            continue;
        }
        h->abi_version = h->abi_version_fn ? h->abi_version_fn() : 1;
        if (h->version_string_fn) {
            const char *ver = h->version_string_fn();
            if (ver && ver[0] != '\0') {
                snprintf(h->version_string, sizeof(h->version_string), "%s", ver);
            }
        }
        snprintf(h->library_path, sizeof(h->library_path), "%s", candidates[i]);
        return h;
    }
    return NULL;
}

static int vulpi_witty_sgr_set(VulpiWittyVtHandle *h, const uint16_t *params, const char *seps, size_t len) {
    if (!h || !h->sgr_parser || !h->sgr_set_params) {
        return -1;
    }
    return h->sgr_set_params(h->sgr_parser, params, seps, len) == VULPI_WITTY_SUCCESS ? 0 : -1;
}

static int vulpi_witty_sgr_next_attr(
    VulpiWittyVtHandle *h,
    int32_t *out_tag,
    uint8_t *out_a,
    uint8_t *out_b,
    uint8_t *out_c) {
    if (!h || !h->sgr_parser || !h->sgr_next || !out_tag) {
        return 0;
    }
    VulpiWittySgrAttr attr;
    memset(&attr, 0, sizeof(attr));
    if (!h->sgr_next(h->sgr_parser, &attr)) {
        return 0;
    }
    *out_tag = attr.tag;
    *out_a = 0;
    *out_b = 0;
    *out_c = 0;
    switch (attr.tag) {
        case 7: /* GHOSTTY_SGR_ATTR_UNDERLINE */
            *out_a = (uint8_t)attr.value.underline;
            break;
        case 22: /* GHOSTTY_SGR_ATTR_DIRECT_COLOR_FG */
            *out_a = attr.value.direct_color_fg.r;
            *out_b = attr.value.direct_color_fg.g;
            *out_c = attr.value.direct_color_fg.b;
            break;
        case 23: /* GHOSTTY_SGR_ATTR_DIRECT_COLOR_BG */
            *out_a = attr.value.direct_color_bg.r;
            *out_b = attr.value.direct_color_bg.g;
            *out_c = attr.value.direct_color_bg.b;
            break;
        case 24: /* GHOSTTY_SGR_ATTR_BG_8 */
            *out_a = attr.value.bg_8;
            break;
        case 25: /* GHOSTTY_SGR_ATTR_FG_8 */
            *out_a = attr.value.fg_8;
            break;
        case 28: /* GHOSTTY_SGR_ATTR_BRIGHT_BG_8 */
            *out_a = attr.value.bright_bg_8;
            break;
        case 29: /* GHOSTTY_SGR_ATTR_BRIGHT_FG_8 */
            *out_a = attr.value.bright_fg_8;
            break;
        case 30: /* GHOSTTY_SGR_ATTR_BG_256 */
            *out_a = attr.value.bg_256;
            break;
        case 31: /* GHOSTTY_SGR_ATTR_FG_256 */
            *out_a = attr.value.fg_256;
            break;
        default:
            break;
    }
    return 1;
}

static int vulpi_witty_osc_parse_title(
    VulpiWittyVtHandle *h,
    const uint8_t *payload,
    size_t len,
    uint8_t terminator,
    char *out_buf,
    size_t out_cap) {
    if (!h || !h->osc_parser || !payload || !out_buf || out_cap == 0) {
        return 0;
    }
    h->osc_reset(h->osc_parser);
    for (size_t i = 0; i < len; i++) {
        h->osc_next(h->osc_parser, payload[i]);
    }
    void *cmd = h->osc_end(h->osc_parser, terminator);
    if (!cmd) {
        return 0;
    }
    /* GHOSTTY_OSC_COMMAND_CHANGE_WINDOW_TITLE == 1 */
    if (h->osc_command_type(cmd) != 1) {
        return 0;
    }
    const char *title = NULL;
    /* GHOSTTY_OSC_DATA_CHANGE_WINDOW_TITLE_STR == 1 */
    if (!h->osc_command_data(cmd, 1, (void *)&title) || !title) {
        return 0;
    }
    snprintf(out_buf, out_cap, "%s", title);
    return 1;
}

static int vulpi_witty_paste_safe(VulpiWittyVtHandle *h, const char *data, size_t len) {
    if (!h || !h->paste_is_safe || !data) {
        return -1;
    }
    return h->paste_is_safe(data, len) ? 1 : 0;
}

#endif /* VULPI_TERMINAL_VT_WITTY_NATIVE_H */
