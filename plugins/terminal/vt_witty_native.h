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
 * Matches witty-terminal/witty 0.0.17 include/witty/vt headers and
 * cmd/libwitty_vt/lib_vt_c.v C11 ABI.
 *
 * Tier 1 (required): SGR parser, OSC parser, paste safety check.
 * Tier 2 (optional, auto-enabled): full witty_vt_terminal_*, render_state_*,
 *   formatter_*, memory_usage, version_string.
 * Tier 3 (optional, header ABI pending runtime export in Witty #211):
 *   search_*, selection_*, grid_ref_*, kitty_image/placement, render begin/end_update.
 */
typedef int32_t VulpiWittyResult;
#define VULPI_WITTY_SUCCESS 0
#define VULPI_WITTY_OUT_OF_MEMORY (-1)
#define VULPI_WITTY_INVALID_VALUE (-2)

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

typedef struct {
    uint16_t cols;
    uint16_t rows;
    uint32_t flags;
    size_t max_scrollback_bytes;
    size_t max_scrollback_lines;
    VulpiWittyRgb fg_rgb;
    VulpiWittyRgb bg_rgb;
    VulpiWittyRgb cursor_rgb;
    uint8_t reserved[7];
} VulpiWittyTerminalOptions;

typedef struct {
    uint16_t x;
    uint16_t y;
    int32_t style;
    bool visible;
    bool blinking;
    bool wide_tail;
    bool password_input;
    bool in_viewport;
    uint8_t reserved[3];
} VulpiWittyTerminalCursor;

typedef struct {
    bool cursor_keys;
    bool keypad_keys;
    bool ignore_keypad_with_numlock;
    bool alt_esc_prefix;
    bool modify_other_keys_2;
    bool bracketed_paste;
    bool alt_screen;
    bool focus_event;
    bool synchronized_output;
    bool wraparound;
    bool origin;
    bool insert_mode;
    bool reverse_colors;
    bool cursor_visible;
    bool cursor_blinking;
    bool grapheme_cluster;
    int32_t mouse_event;
    int32_t mouse_format;
} VulpiWittyTerminalModes;

typedef struct {
    uint32_t codepoint;
    VulpiWittyRgb fg;
    uint8_t fg_kind;
    VulpiWittyRgb bg;
    uint8_t bg_kind;
    VulpiWittyRgb underline_rgb;
    uint8_t underline_kind;
    uint8_t fg_palette;
    uint8_t bg_palette;
    uint8_t underline_palette;
    uint8_t wide;
    uint8_t underline_style;
    uint8_t semantic_content;
    uint16_t style_flags;
} VulpiWittyCell;

typedef struct {
    uint16_t cols;
    uint16_t rows;
    int32_t dirty;
    uint16_t dirty_row_min;
    uint16_t dirty_row_max;
    int32_t screen;
    VulpiWittyTerminalCursor cursor;
    VulpiWittyRgb fg_rgb;
    bool has_dirty_rows;
    VulpiWittyRgb bg_rgb;
    bool has_cursor_rgb;
    VulpiWittyRgb cursor_rgb;
    uint8_t reserved;
} VulpiWittyRenderInfo;

typedef struct {
    uint16_t cell_count;
    uint16_t selection_start;
    uint16_t selection_end;
    bool dirty;
    bool wrap;
    bool wrap_continuation;
    bool has_selection;
    uint8_t semantic_prompt;
    uint8_t reserved;
} VulpiWittyRenderRowInfo;

typedef struct {
    int32_t format;
    bool unwrap;
    bool trim;
    bool emit_palette;
    bool emit_modes;
    bool emit_scrolling_region;
    bool emit_tabstops;
    bool emit_pwd;
    bool emit_keyboard;
    bool emit_cursor;
    bool emit_style;
    bool emit_hyperlink;
    uint8_t reserved;
} VulpiWittyFormatterOptions;

typedef struct {
    size_t size;
    uint64_t total_bytes;
    uint64_t primary_bytes;
    uint64_t primary_grid_bytes;
    uint64_t primary_scrollback_bytes;
    uint64_t primary_cold_bytes;
    uint64_t alternate_bytes;
    uint64_t placement_bytes;
    uint64_t page_count;
    uint64_t cold_page_count;
    uint64_t scrollback_rows;
    uint32_t kitty_image_count;
    uint32_t kitty_placement_count;
} VulpiWittyMemoryUsage;

typedef struct {
    size_t size;
    bool case_sensitive;
    bool use_regex;
    bool wrap;
    uint8_t reserved[5];
} VulpiWittySearchOptions;

typedef struct {
    size_t size;
    uint32_t row;
    uint16_t start_col;
    uint16_t end_col;
    bool valid;
    uint8_t reserved[7];
} VulpiWittySearchMatch;

typedef struct {
    size_t size;
    uint32_t start_row;
    uint32_t end_row;
    uint16_t start_col;
    uint16_t end_col;
    int32_t mode;
    bool active;
    uint8_t reserved[3];
} VulpiWittySelectionRange;

typedef struct {
    size_t size;
    uint32_t row;
    uint16_t col;
    bool valid;
    uint8_t reserved;
} VulpiWittyGridCoord;

typedef struct {
    size_t size;
    uint32_t image_id;
    uint32_t width;
    uint32_t height;
    uint64_t transmit_time;
    uint64_t pixel_revision;
    bool anonymous;
    uint8_t reserved[7];
} VulpiWittyImageInfo;

typedef struct {
    size_t size;
    uint32_t image_id;
    int32_t x;
    int32_t y;
    int32_t z;
    uint32_t width;
    uint32_t height;
    uint32_t source_x;
    uint32_t source_y;
    uint32_t source_width;
    uint32_t source_height;
} VulpiWittyImagePlacement;

/* Tier 1 function pointers */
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

/* Tier 2 function pointers */
typedef VulpiWittyResult (*vulpi_witty_term_new_fn)(
    const void *allocator, const VulpiWittyTerminalOptions *opts, void **out);
typedef void (*vulpi_witty_term_free_fn)(void *term);
typedef void (*vulpi_witty_term_reset_fn)(void *term);
typedef VulpiWittyResult (*vulpi_witty_term_feed_fn)(void *term, const uint8_t *bytes, size_t len);
typedef VulpiWittyResult (*vulpi_witty_term_resize_fn)(void *term, uint16_t cols, uint16_t rows);
typedef void (*vulpi_witty_term_get_size_fn)(void *term, uint16_t *cols, uint16_t *rows);
typedef int32_t (*vulpi_witty_term_active_screen_fn)(void *term);
typedef VulpiWittyResult (*vulpi_witty_term_get_cursor_fn)(void *term, VulpiWittyTerminalCursor *out);
typedef const char *(*vulpi_witty_term_get_str_fn)(void *term, size_t *out_len);
typedef VulpiWittyResult (*vulpi_witty_term_get_modes_fn)(void *term, VulpiWittyTerminalModes *out);
typedef size_t (*vulpi_witty_term_scrollback_rows_fn)(void *term);
typedef VulpiWittyResult (*vulpi_witty_term_scrollback_text_fn)(
    void *term, size_t row_index, char *out_buf, size_t out_buf_size, size_t *out_len);
typedef VulpiWittyResult (*vulpi_witty_term_dirty_rows_fn)(void *term, bool *flags, size_t len);
typedef void (*vulpi_witty_term_clear_dirty_fn)(void *term);
typedef uint64_t (*vulpi_witty_term_bell_count_fn)(void *term);
typedef size_t (*vulpi_witty_term_reply_pending_fn)(void *term);
typedef VulpiWittyResult (*vulpi_witty_term_drain_replies_fn)(
    void *term, uint8_t *out_buf, size_t out_buf_size, size_t *out_len);
typedef VulpiWittyResult (*vulpi_witty_term_memory_usage_fn)(void *term, VulpiWittyMemoryUsage *out);

typedef VulpiWittyResult (*vulpi_witty_rs_new_fn)(const void *allocator, void **out);
typedef void (*vulpi_witty_rs_free_fn)(void *state);
typedef VulpiWittyResult (*vulpi_witty_rs_update_fn)(void *state, void *term);
typedef VulpiWittyResult (*vulpi_witty_rs_begin_update_fn)(void *state, void *term);
typedef VulpiWittyResult (*vulpi_witty_rs_end_update_fn)(void *state);
typedef VulpiWittyResult (*vulpi_witty_rs_get_info_fn)(void *state, VulpiWittyRenderInfo *out);
typedef VulpiWittyResult (*vulpi_witty_rs_get_dirty_rows_fn)(void *state, bool *flags, size_t len);
typedef void (*vulpi_witty_rs_clear_dirty_fn)(void *state);
typedef VulpiWittyResult (*vulpi_witty_rs_get_row_fn)(void *state, uint16_t y, VulpiWittyRenderRowInfo *out);
typedef VulpiWittyResult (*vulpi_witty_rs_get_row_cells_fn)(
    void *state, uint16_t y, VulpiWittyCell *out_cells, size_t max_cells, size_t *out_count);
typedef VulpiWittyResult (*vulpi_witty_rs_get_cell_grapheme_fn)(
    void *state, uint16_t x, uint16_t y, uint32_t *out_cps, size_t max_cps, size_t *out_count);

typedef VulpiWittyResult (*vulpi_witty_fmt_new_fn)(
    const void *allocator, void *term, const VulpiWittyFormatterOptions *opts, void **out);
typedef void (*vulpi_witty_fmt_free_fn)(void *fmt);
typedef VulpiWittyResult (*vulpi_witty_fmt_buf_fn)(
    void *fmt, char *out_buf, size_t out_buf_size, size_t *out_len);

/* Tier 3 function pointers */
typedef VulpiWittyResult (*vulpi_witty_search_new_fn)(const void *allocator, void *term, void **out);
typedef void (*vulpi_witty_search_free_fn)(void *search);
typedef VulpiWittyResult (*vulpi_witty_search_set_query_fn)(
    void *search, const char *needle, size_t needle_len, const VulpiWittySearchOptions *opts);
typedef size_t (*vulpi_witty_search_match_count_fn)(void *search);
typedef bool (*vulpi_witty_search_get_match_fn)(void *search, size_t index, VulpiWittySearchMatch *out);

typedef VulpiWittyResult (*vulpi_witty_sel_set_fn)(void *term, const VulpiWittySelectionRange *range);
typedef VulpiWittyResult (*vulpi_witty_sel_get_fn)(void *term, VulpiWittySelectionRange *out);
typedef void (*vulpi_witty_sel_clear_fn)(void *term);

typedef VulpiWittyResult (*vulpi_witty_grid_ref_track_fn)(void *term, uint32_t row, uint16_t col, void **out);
typedef VulpiWittyResult (*vulpi_witty_grid_ref_resolve_fn)(void *ref, VulpiWittyGridCoord *out);
typedef void (*vulpi_witty_grid_ref_untrack_fn)(void *ref);

typedef size_t (*vulpi_witty_kitty_image_count_fn)(void *term);
typedef VulpiWittyResult (*vulpi_witty_kitty_image_get_fn)(
    void *term, uint32_t image_id, VulpiWittyImageInfo *out);
typedef bool (*vulpi_witty_kitty_next_placement_fn)(
    void *term, size_t *cursor, VulpiWittyImagePlacement *out);

typedef struct {
    void *dl_handle;
    void *sgr_parser;
    void *osc_parser;
    void *terminal;
    void *render_state;
    uint32_t abi_version;
    uint8_t has_full_engine;
    uint8_t has_search_abi;
    uint8_t has_selection_abi;
    uint8_t has_grid_ref_abi;
    uint8_t has_kitty_graphics_abi;
    uint8_t has_render_lock_split;
    uint8_t has_formatter_abi;
    uint8_t has_memory_usage_abi;
    char library_version[64];
    char library_path[256];

    /* Tier 1 */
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

    /* Tier 2 */
    vulpi_witty_term_new_fn term_new;
    vulpi_witty_term_free_fn term_free;
    vulpi_witty_term_reset_fn term_reset;
    vulpi_witty_term_feed_fn term_feed;
    vulpi_witty_term_resize_fn term_resize;
    vulpi_witty_term_get_size_fn term_get_size;
    vulpi_witty_term_active_screen_fn term_active_screen;
    vulpi_witty_term_get_cursor_fn term_get_cursor;
    vulpi_witty_term_get_str_fn term_get_title;
    vulpi_witty_term_get_str_fn term_get_cwd;
    vulpi_witty_term_get_modes_fn term_get_modes;
    vulpi_witty_term_scrollback_rows_fn term_scrollback_rows;
    vulpi_witty_term_scrollback_text_fn term_scrollback_text;
    vulpi_witty_term_dirty_rows_fn term_dirty_rows;
    vulpi_witty_term_clear_dirty_fn term_clear_dirty;
    vulpi_witty_term_bell_count_fn term_bell_count;
    vulpi_witty_term_reply_pending_fn term_reply_pending;
    vulpi_witty_term_drain_replies_fn term_drain_replies;
    vulpi_witty_term_memory_usage_fn term_memory_usage;

    vulpi_witty_rs_new_fn rs_new;
    vulpi_witty_rs_free_fn rs_free;
    vulpi_witty_rs_update_fn rs_update;
    vulpi_witty_rs_begin_update_fn rs_begin_update;
    vulpi_witty_rs_end_update_fn rs_end_update;
    vulpi_witty_rs_get_info_fn rs_get_info;
    vulpi_witty_rs_get_dirty_rows_fn rs_get_dirty_rows;
    vulpi_witty_rs_clear_dirty_fn rs_clear_dirty;
    vulpi_witty_rs_get_row_fn rs_get_row;
    vulpi_witty_rs_get_row_cells_fn rs_get_row_cells;
    vulpi_witty_rs_get_cell_grapheme_fn rs_get_cell_grapheme;

    vulpi_witty_fmt_new_fn fmt_new;
    vulpi_witty_fmt_free_fn fmt_free;
    vulpi_witty_fmt_buf_fn fmt_buf;

    /* Tier 3 */
    vulpi_witty_search_new_fn search_new;
    vulpi_witty_search_free_fn search_free;
    vulpi_witty_search_set_query_fn search_set_query;
    vulpi_witty_search_match_count_fn search_match_count;
    vulpi_witty_search_get_match_fn search_get_match;

    vulpi_witty_sel_set_fn sel_set;
    vulpi_witty_sel_get_fn sel_get;
    vulpi_witty_sel_clear_fn sel_clear;

    vulpi_witty_grid_ref_track_fn grid_ref_track;
    vulpi_witty_grid_ref_resolve_fn grid_ref_resolve;
    vulpi_witty_grid_ref_untrack_fn grid_ref_untrack;

    vulpi_witty_kitty_image_count_fn kitty_image_count;
    vulpi_witty_kitty_image_get_fn kitty_image_get;
    vulpi_witty_kitty_next_placement_fn kitty_next_placement;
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

static void *vulpi_witty_dlsym_pair(void *handle, const char *primary, const char *fallback) {
    void *fn = vulpi_witty_dlsym(handle, primary);
    if (fn) {
        return fn;
    }
    return vulpi_witty_dlsym(handle, fallback);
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
    if (h->render_state && h->rs_free) {
        h->rs_free(h->render_state);
        h->render_state = NULL;
    }
    if (h->terminal && h->term_free) {
        h->term_free(h->terminal);
        h->terminal = NULL;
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

static int vulpi_witty_bind_symbols(VulpiWittyVtHandle *h) {
    /* Tier 1: prefer witty_* exports, fall back to ghostty_* compatibility aliases. */
    h->sgr_new = (vulpi_witty_sgr_new_fn)vulpi_witty_dlsym_pair(h->dl_handle, "witty_sgr_new", "ghostty_sgr_new");
    h->sgr_free = (vulpi_witty_sgr_free_fn)vulpi_witty_dlsym_pair(h->dl_handle, "witty_sgr_free", "ghostty_sgr_free");
    h->sgr_reset = (vulpi_witty_sgr_reset_fn)vulpi_witty_dlsym_pair(h->dl_handle, "witty_sgr_reset", "ghostty_sgr_reset");
    h->sgr_set_params = (vulpi_witty_sgr_set_params_fn)vulpi_witty_dlsym_pair(h->dl_handle, "witty_sgr_set_params", "ghostty_sgr_set_params");
    h->sgr_next = (vulpi_witty_sgr_next_fn)vulpi_witty_dlsym_pair(h->dl_handle, "witty_sgr_next", "ghostty_sgr_next");

    h->osc_new = (vulpi_witty_osc_new_fn)vulpi_witty_dlsym_pair(h->dl_handle, "witty_osc_new", "ghostty_osc_new");
    h->osc_free = (vulpi_witty_osc_free_fn)vulpi_witty_dlsym_pair(h->dl_handle, "witty_osc_free", "ghostty_osc_free");
    h->osc_reset = (vulpi_witty_osc_reset_fn)vulpi_witty_dlsym_pair(h->dl_handle, "witty_osc_reset", "ghostty_osc_reset");
    h->osc_next = (vulpi_witty_osc_next_fn)vulpi_witty_dlsym_pair(h->dl_handle, "witty_osc_next", "ghostty_osc_next");
    h->osc_end = (vulpi_witty_osc_end_fn)vulpi_witty_dlsym_pair(h->dl_handle, "witty_osc_end", "ghostty_osc_end");
    h->osc_command_type = (vulpi_witty_osc_command_type_fn)vulpi_witty_dlsym_pair(h->dl_handle, "witty_osc_command_type", "ghostty_osc_command_type");
    h->osc_command_data = (vulpi_witty_osc_command_data_fn)vulpi_witty_dlsym_pair(h->dl_handle, "witty_osc_command_data", "ghostty_osc_command_data");

    h->paste_is_safe = (vulpi_witty_paste_is_safe_fn)vulpi_witty_dlsym_pair(h->dl_handle, "witty_paste_is_safe", "ghostty_paste_is_safe");
    h->abi_version_fn = (vulpi_witty_abi_version_fn)vulpi_witty_dlsym_pair(h->dl_handle, "witty_vt_abi_version", "ghostty_vt_abi_version");
    h->version_string_fn = (vulpi_witty_version_string_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_version_string");

    if (!h->sgr_new || !h->sgr_free || !h->sgr_set_params || !h->sgr_next ||
        !h->osc_new || !h->osc_free || !h->osc_reset || !h->osc_next ||
        !h->osc_end || !h->osc_command_type || !h->osc_command_data ||
        !h->paste_is_safe) {
        return 0;
    }

    /* Tier 2: full Witty 0.0.17 terminal/render/formatter/memory engine. */
    h->term_new = (vulpi_witty_term_new_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_terminal_new");
    h->term_free = (vulpi_witty_term_free_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_terminal_free");
    h->term_reset = (vulpi_witty_term_reset_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_terminal_reset");
    h->term_feed = (vulpi_witty_term_feed_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_terminal_feed");
    h->term_resize = (vulpi_witty_term_resize_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_terminal_resize");
    h->term_get_size = (vulpi_witty_term_get_size_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_terminal_get_size");
    h->term_active_screen = (vulpi_witty_term_active_screen_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_terminal_active_screen");
    h->term_get_cursor = (vulpi_witty_term_get_cursor_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_terminal_get_cursor");
    h->term_get_title = (vulpi_witty_term_get_str_fn)vulpi_witty_dlsym_pair(h->dl_handle, "witty_vt_terminal_get_title", "witty_vt_terminal_title");
    h->term_get_cwd = (vulpi_witty_term_get_str_fn)vulpi_witty_dlsym_pair(h->dl_handle, "witty_vt_terminal_get_cwd", "witty_vt_terminal_cwd");
    h->term_get_modes = (vulpi_witty_term_get_modes_fn)vulpi_witty_dlsym_pair(h->dl_handle, "witty_vt_terminal_get_modes", "witty_vt_terminal_modes");
    h->term_scrollback_rows = (vulpi_witty_term_scrollback_rows_fn)vulpi_witty_dlsym_pair(h->dl_handle, "witty_vt_terminal_scrollback_rows", "witty_vt_terminal_scrollback");
    h->term_scrollback_text = (vulpi_witty_term_scrollback_text_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_terminal_scrollback_text");
    h->term_dirty_rows = (vulpi_witty_term_dirty_rows_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_terminal_dirty_rows");
    h->term_clear_dirty = (vulpi_witty_term_clear_dirty_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_terminal_clear_dirty");
    h->term_bell_count = (vulpi_witty_term_bell_count_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_terminal_bell_count");
    h->term_reply_pending = (vulpi_witty_term_reply_pending_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_terminal_reply_pending");
    h->term_drain_replies = (vulpi_witty_term_drain_replies_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_terminal_drain_replies");
    h->term_memory_usage = (vulpi_witty_term_memory_usage_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_memory_usage");

    h->rs_new = (vulpi_witty_rs_new_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_render_state_new");
    h->rs_free = (vulpi_witty_rs_free_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_render_state_free");
    h->rs_update = (vulpi_witty_rs_update_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_render_state_update");
    h->rs_begin_update = (vulpi_witty_rs_begin_update_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_render_state_begin_update");
    h->rs_end_update = (vulpi_witty_rs_end_update_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_render_state_end_update");
    h->rs_get_info = (vulpi_witty_rs_get_info_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_render_state_get_info");
    h->rs_get_dirty_rows = (vulpi_witty_rs_get_dirty_rows_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_render_state_get_dirty_rows");
    h->rs_clear_dirty = (vulpi_witty_rs_clear_dirty_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_render_state_clear_dirty");
    h->rs_get_row = (vulpi_witty_rs_get_row_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_render_state_get_row");
    h->rs_get_row_cells = (vulpi_witty_rs_get_row_cells_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_render_state_get_row_cells");
    h->rs_get_cell_grapheme = (vulpi_witty_rs_get_cell_grapheme_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_render_state_get_cell_grapheme");

    h->fmt_new = (vulpi_witty_fmt_new_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_formatter_new");
    h->fmt_free = (vulpi_witty_fmt_free_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_formatter_free");
    h->fmt_buf = (vulpi_witty_fmt_buf_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_formatter_format_buf");

    if (h->term_new && h->term_free && h->term_feed && h->term_resize &&
        h->term_get_size && h->term_active_screen && h->term_get_cursor &&
        h->rs_new && h->rs_free && h->rs_update && h->rs_get_info &&
        h->rs_get_row_cells) {
        h->has_full_engine = 1;
    }
    if (h->rs_begin_update && h->rs_end_update) {
        h->has_render_lock_split = 1;
    }
    if (h->fmt_new && h->fmt_free && h->fmt_buf) {
        h->has_formatter_abi = 1;
    }
    if (h->term_memory_usage) {
        h->has_memory_usage_abi = 1;
    }

    /* Tier 3: optional 0.0.17 header extensions (Witty #211). */
    h->search_new = (vulpi_witty_search_new_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_search_new");
    h->search_free = (vulpi_witty_search_free_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_search_free");
    h->search_set_query = (vulpi_witty_search_set_query_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_search_set_query");
    h->search_match_count = (vulpi_witty_search_match_count_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_search_match_count");
    h->search_get_match = (vulpi_witty_search_get_match_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_search_get_match");
    if (h->search_new && h->search_free && h->search_set_query &&
        h->search_match_count && h->search_get_match) {
        h->has_search_abi = 1;
    }

    h->sel_set = (vulpi_witty_sel_set_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_selection_set");
    h->sel_get = (vulpi_witty_sel_get_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_selection_get");
    h->sel_clear = (vulpi_witty_sel_clear_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_selection_clear");
    if (h->sel_set && h->sel_get && h->sel_clear) {
        h->has_selection_abi = 1;
    }

    h->grid_ref_track = (vulpi_witty_grid_ref_track_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_grid_ref_track");
    h->grid_ref_resolve = (vulpi_witty_grid_ref_resolve_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_grid_ref_resolve");
    h->grid_ref_untrack = (vulpi_witty_grid_ref_untrack_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_grid_ref_untrack");
    if (h->grid_ref_track && h->grid_ref_resolve && h->grid_ref_untrack) {
        h->has_grid_ref_abi = 1;
    }

    h->kitty_image_count = (vulpi_witty_kitty_image_count_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_kitty_image_count");
    h->kitty_image_get = (vulpi_witty_kitty_image_get_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_kitty_image_get");
    h->kitty_next_placement = (vulpi_witty_kitty_next_placement_fn)vulpi_witty_dlsym(h->dl_handle, "witty_vt_kitty_next_placement");
    if (h->kitty_image_count && h->kitty_image_get && h->kitty_next_placement) {
        h->has_kitty_graphics_abi = 1;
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
    candidates[count++] = "libwitty-vt.0.1.0.dylib";
    candidates[count++] = "libwitty-vt.0.dylib";
    candidates[count++] = "libwitty-vt.dylib";
    candidates[count++] = "libwitty_vt.dylib";
#elif defined(__linux__)
    candidates[count++] = "libwitty-vt.so.0.1.0";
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
            if (ver) {
                snprintf(h->library_version, sizeof(h->library_version), "%s", ver);
            }
        }
        snprintf(h->library_path, sizeof(h->library_path), "%s", candidates[i]);
        return h;
    }
    return NULL;
}

static int vulpi_witty_term_init(VulpiWittyVtHandle *h, uint16_t cols, uint16_t rows, size_t max_scrollback_lines) {
    if (!h || !h->has_full_engine) {
        return -1;
    }
    VulpiWittyTerminalOptions opts;
    memset(&opts, 0, sizeof(opts));
    opts.cols = cols;
    opts.rows = rows;
    opts.max_scrollback_lines = max_scrollback_lines;
    if (max_scrollback_lines == 0) {
        opts.flags = (1u << 3); /* WITTY_TERMINAL_OPT_NO_SCROLLBACK */
    }
    if (h->term_new(NULL, &opts, &h->terminal) != VULPI_WITTY_SUCCESS || !h->terminal) {
        return -1;
    }
    if (h->rs_new(NULL, &h->render_state) != VULPI_WITTY_SUCCESS || !h->render_state) {
        h->term_free(h->terminal);
        h->terminal = NULL;
        return -1;
    }
    return 0;
}

static int vulpi_witty_term_feed_bytes(VulpiWittyVtHandle *h, const uint8_t *data, size_t len) {
    if (!h || !h->terminal || !h->term_feed) {
        return -1;
    }
    if (len == 0) {
        return 0;
    }
    return h->term_feed(h->terminal, data, len) == VULPI_WITTY_SUCCESS ? 0 : -1;
}

static int vulpi_witty_term_do_resize(VulpiWittyVtHandle *h, uint16_t cols, uint16_t rows) {
    if (!h || !h->terminal || !h->term_resize) {
        return -1;
    }
    return h->term_resize(h->terminal, cols, rows) == VULPI_WITTY_SUCCESS ? 0 : -1;
}

static int vulpi_witty_term_sync_render(VulpiWittyVtHandle *h) {
    if (!h || !h->terminal || !h->render_state) {
        return -1;
    }
    if (h->has_render_lock_split && h->rs_begin_update && h->rs_end_update) {
        if (h->rs_begin_update(h->render_state, h->terminal) != VULPI_WITTY_SUCCESS) {
            return -1;
        }
        return h->rs_end_update(h->render_state) == VULPI_WITTY_SUCCESS ? 0 : -1;
    }
    return h->rs_update(h->render_state, h->terminal) == VULPI_WITTY_SUCCESS ? 0 : -1;
}

static int vulpi_witty_term_read_state(
    VulpiWittyVtHandle *h,
    uint16_t *out_cols,
    uint16_t *out_rows,
    uint16_t *out_cursor_x,
    uint16_t *out_cursor_y,
    uint8_t *out_cursor_visible,
    uint8_t *out_alt_screen,
    uint8_t *out_bracketed_paste,
    uint8_t *out_app_cursor_keys,
    uint64_t *out_scrollback_rows,
    uint64_t *out_bell_count) {
    if (!h || !h->terminal) {
        return -1;
    }
    uint16_t cols = 0;
    uint16_t rows = 0;
    h->term_get_size(h->terminal, &cols, &rows);
    if (out_cols) *out_cols = cols;
    if (out_rows) *out_rows = rows;

    VulpiWittyTerminalCursor cur;
    memset(&cur, 0, sizeof(cur));
    if (h->term_get_cursor(h->terminal, &cur) == VULPI_WITTY_SUCCESS) {
        if (out_cursor_x) *out_cursor_x = cur.x;
        if (out_cursor_y) *out_cursor_y = cur.y;
        if (out_cursor_visible) *out_cursor_visible = cur.visible ? 1 : 0;
    }

    int32_t screen = h->term_active_screen(h->terminal);
    if (out_alt_screen) *out_alt_screen = (screen == 1) ? 1 : 0;

    VulpiWittyTerminalModes modes;
    memset(&modes, 0, sizeof(modes));
    if (h->term_get_modes && h->term_get_modes(h->terminal, &modes) == VULPI_WITTY_SUCCESS) {
        if (out_bracketed_paste) *out_bracketed_paste = modes.bracketed_paste ? 1 : 0;
        if (out_app_cursor_keys) *out_app_cursor_keys = modes.cursor_keys ? 1 : 0;
        if (out_alt_screen && modes.alt_screen) *out_alt_screen = 1;
        if (out_cursor_visible && !modes.cursor_visible) *out_cursor_visible = 0;
    }

    if (out_scrollback_rows) {
        *out_scrollback_rows = h->term_scrollback_rows ? (uint64_t)h->term_scrollback_rows(h->terminal) : 0;
    }
    if (out_bell_count) {
        *out_bell_count = h->term_bell_count ? h->term_bell_count(h->terminal) : 0;
    }
    return 0;
}

static size_t vulpi_witty_term_copy_title(VulpiWittyVtHandle *h, char *out_buf, size_t out_cap) {
    if (!h || !h->terminal || !h->term_get_title || !out_buf || out_cap == 0) {
        return 0;
    }
    size_t len = 0;
    const char *ptr = h->term_get_title(h->terminal, &len);
    if (!ptr || len == 0) {
        out_buf[0] = '\0';
        return 0;
    }
    size_t n = len < (out_cap - 1) ? len : (out_cap - 1);
    for (size_t i = 0; i < n; i++) {
        out_buf[i] = ptr[i];
    }
    out_buf[n] = '\0';
    return n;
}

static size_t vulpi_witty_term_copy_cwd(VulpiWittyVtHandle *h, char *out_buf, size_t out_cap) {
    if (!h || !h->terminal || !h->term_get_cwd || !out_buf || out_cap == 0) {
        return 0;
    }
    size_t len = 0;
    const char *ptr = h->term_get_cwd(h->terminal, &len);
    if (!ptr || len == 0) {
        out_buf[0] = '\0';
        return 0;
    }
    size_t n = len < (out_cap - 1) ? len : (out_cap - 1);
    for (size_t i = 0; i < n; i++) {
        out_buf[i] = ptr[i];
    }
    out_buf[n] = '\0';
    return n;
}

static int vulpi_witty_term_copy_dirty(VulpiWittyVtHandle *h, uint8_t *out_flags, size_t len) {
    if (!h || !h->terminal || !out_flags || len == 0) {
        return -1;
    }
    bool *tmp = (bool *)calloc(len, sizeof(bool));
    if (!tmp) {
        return -1;
    }
    VulpiWittyResult rc = VULPI_WITTY_INVALID_VALUE;
    if (h->render_state && h->rs_get_dirty_rows) {
        rc = h->rs_get_dirty_rows(h->render_state, tmp, len);
    } else if (h->term_dirty_rows) {
        rc = h->term_dirty_rows(h->terminal, tmp, len);
    }
    if (rc == VULPI_WITTY_SUCCESS) {
        for (size_t i = 0; i < len; i++) {
            out_flags[i] = tmp[i] ? 1 : 0;
        }
    }
    free(tmp);
    return rc == VULPI_WITTY_SUCCESS ? 0 : -1;
}

static void vulpi_witty_term_clear_all_dirty(VulpiWittyVtHandle *h) {
    if (!h) {
        return;
    }
    if (h->render_state && h->rs_clear_dirty) {
        h->rs_clear_dirty(h->render_state);
    }
    if (h->terminal && h->term_clear_dirty) {
        h->term_clear_dirty(h->terminal);
    }
}

static int vulpi_witty_term_copy_row_cells(
    VulpiWittyVtHandle *h,
    uint16_t y,
    uint32_t *out_cp,
    uint8_t *out_wide,
    uint8_t *out_fg_kind,
    uint8_t *out_fg_r,
    uint8_t *out_fg_g,
    uint8_t *out_fg_b,
    uint8_t *out_fg_pal,
    uint8_t *out_bg_kind,
    uint8_t *out_bg_r,
    uint8_t *out_bg_g,
    uint8_t *out_bg_b,
    uint8_t *out_bg_pal,
    uint8_t *out_ul_style,
    uint16_t *out_flags,
    size_t max_cells,
    size_t *out_count) {
    if (!h || !h->render_state || !h->rs_get_row_cells || max_cells == 0) {
        return -1;
    }
    VulpiWittyCell *cells = (VulpiWittyCell *)calloc(max_cells, sizeof(VulpiWittyCell));
    if (!cells) {
        return -1;
    }
    size_t count = 0;
    VulpiWittyResult rc = h->rs_get_row_cells(h->render_state, y, cells, max_cells, &count);
    if (rc != VULPI_WITTY_SUCCESS) {
        free(cells);
        return -1;
    }
    if (count > max_cells) {
        count = max_cells;
    }
    for (size_t i = 0; i < count; i++) {
        out_cp[i] = cells[i].codepoint;
        out_wide[i] = cells[i].wide;
        out_fg_kind[i] = cells[i].fg_kind;
        out_fg_r[i] = cells[i].fg.r;
        out_fg_g[i] = cells[i].fg.g;
        out_fg_b[i] = cells[i].fg.b;
        out_fg_pal[i] = cells[i].fg_palette;
        out_bg_kind[i] = cells[i].bg_kind;
        out_bg_r[i] = cells[i].bg.r;
        out_bg_g[i] = cells[i].bg.g;
        out_bg_b[i] = cells[i].bg.b;
        out_bg_pal[i] = cells[i].bg_palette;
        out_ul_style[i] = cells[i].underline_style;
        out_flags[i] = cells[i].style_flags;
    }
    if (out_count) {
        *out_count = count;
    }
    free(cells);
    return 0;
}

static size_t vulpi_witty_term_copy_scrollback_line(
    VulpiWittyVtHandle *h, size_t row_index, char *out_buf, size_t out_cap) {
    if (!h || !h->terminal || !h->term_scrollback_text || !out_buf || out_cap == 0) {
        return 0;
    }
    size_t len = 0;
    VulpiWittyResult rc = h->term_scrollback_text(h->terminal, row_index, out_buf, out_cap - 1, &len);
    if (rc != VULPI_WITTY_SUCCESS) {
        out_buf[0] = '\0';
        return 0;
    }
    if (len >= out_cap) {
        len = out_cap - 1;
    }
    out_buf[len] = '\0';
    return len;
}

static int vulpi_witty_term_read_memory(
    VulpiWittyVtHandle *h,
    uint64_t *out_vals,
    uint32_t *out_kitty_counts) {
    if (!h || !h->terminal || !h->has_memory_usage_abi || !h->term_memory_usage || !out_vals || !out_kitty_counts) {
        return -1;
    }
    VulpiWittyMemoryUsage mu;
    memset(&mu, 0, sizeof(mu));
    mu.size = sizeof(mu);
    if (h->term_memory_usage(h->terminal, &mu) != VULPI_WITTY_SUCCESS) {
        return -1;
    }
    out_vals[0] = mu.total_bytes;
    out_vals[1] = mu.primary_bytes;
    out_vals[2] = mu.primary_grid_bytes;
    out_vals[3] = mu.primary_scrollback_bytes;
    out_vals[4] = mu.primary_cold_bytes;
    out_vals[5] = mu.alternate_bytes;
    out_vals[6] = mu.placement_bytes;
    out_vals[7] = mu.page_count;
    out_vals[8] = mu.cold_page_count;
    out_vals[9] = mu.scrollback_rows;
    out_kitty_counts[0] = mu.kitty_image_count;
    out_kitty_counts[1] = mu.kitty_placement_count;
    return 0;
}

static int vulpi_witty_term_format(
    VulpiWittyVtHandle *h,
    int32_t format_kind,
    uint8_t unwrap,
    uint8_t trim,
    uint8_t emit_style,
    uint8_t emit_cursor,
    uint8_t emit_palette,
    char **out_ptr,
    size_t *out_len) {
    if (!h || !h->terminal || !h->has_formatter_abi || !out_ptr || !out_len) {
        return -1;
    }
    *out_ptr = NULL;
    *out_len = 0;
    VulpiWittyFormatterOptions opts;
    memset(&opts, 0, sizeof(opts));
    opts.format = format_kind;
    opts.unwrap = unwrap != 0;
    opts.trim = trim != 0;
    opts.emit_style = emit_style != 0;
    opts.emit_cursor = emit_cursor != 0;
    opts.emit_palette = emit_palette != 0;
    void *fmt = NULL;
    if (h->fmt_new(NULL, h->terminal, &opts, &fmt) != VULPI_WITTY_SUCCESS || !fmt) {
        return -1;
    }
    size_t needed = 0;
    VulpiWittyResult rc = h->fmt_buf(fmt, NULL, 0, &needed);
    if (rc == VULPI_WITTY_SUCCESS && needed == 0) {
        h->fmt_free(fmt);
        char *empty = (char *)calloc(1, 1);
        if (!empty) return -1;
        *out_ptr = empty;
        *out_len = 0;
        return 0;
    }
    if (needed == SIZE_MAX) {
        h->fmt_free(fmt);
        return -1;
    }
    size_t cap = needed + 1;
    char *buf = (char *)calloc(cap, 1);
    if (!buf) {
        h->fmt_free(fmt);
        return -1;
    }
    size_t written = 0;
    rc = h->fmt_buf(fmt, buf, cap, &written);
    h->fmt_free(fmt);
    if (rc != VULPI_WITTY_SUCCESS) {
        free(buf);
        return -1;
    }
    if (written >= cap) {
        written = cap - 1;
    }
    buf[written] = '\0';
    *out_ptr = buf;
    *out_len = written;
    return 0;
}

static size_t vulpi_witty_term_drain_reply_bytes(VulpiWittyVtHandle *h, uint8_t *out_buf, size_t out_cap) {
    if (!h || !h->terminal || !h->term_reply_pending || !h->term_drain_replies || !out_buf || out_cap == 0) {
        return 0;
    }
    size_t pending = h->term_reply_pending(h->terminal);
    if (pending == 0) {
        return 0;
    }
    size_t out_len = 0;
    if (h->term_drain_replies(h->terminal, out_buf, out_cap, &out_len) != VULPI_WITTY_SUCCESS) {
        return 0;
    }
    return out_len;
}

static int vulpi_witty_term_search_run(
    VulpiWittyVtHandle *h,
    const char *needle,
    size_t needle_len,
    uint8_t case_sensitive,
    uint8_t use_regex,
    uint8_t wrap,
    uint32_t *out_rows,
    uint16_t *out_start_cols,
    uint16_t *out_end_cols,
    size_t max_matches,
    size_t *out_total) {
    if (!h || !h->terminal || !h->has_search_abi || !needle || !out_total) {
        return -1;
    }
    void *search = NULL;
    if (h->search_new(NULL, h->terminal, &search) != VULPI_WITTY_SUCCESS || !search) {
        return -1;
    }
    VulpiWittySearchOptions opts;
    memset(&opts, 0, sizeof(opts));
    opts.size = sizeof(opts);
    opts.case_sensitive = case_sensitive != 0;
    opts.use_regex = use_regex != 0;
    opts.wrap = wrap != 0;
    if (h->search_set_query(search, needle, needle_len, &opts) != VULPI_WITTY_SUCCESS) {
        h->search_free(search);
        return -1;
    }
    size_t total = h->search_match_count(search);
    *out_total = total;
    size_t limit = total < max_matches ? total : max_matches;
    for (size_t i = 0; i < limit; i++) {
        VulpiWittySearchMatch m;
        memset(&m, 0, sizeof(m));
        m.size = sizeof(m);
        if (h->search_get_match(search, i, &m) && m.valid) {
            out_rows[i] = m.row;
            out_start_cols[i] = m.start_col;
            out_end_cols[i] = m.end_col;
        }
    }
    h->search_free(search);
    return 0;
}

static int vulpi_witty_term_sel_set(
    VulpiWittyVtHandle *h,
    uint8_t active,
    uint32_t start_row,
    uint16_t start_col,
    uint32_t end_row,
    uint16_t end_col,
    int32_t mode) {
    if (!h || !h->terminal || !h->has_selection_abi) {
        return -1;
    }
    VulpiWittySelectionRange r;
    memset(&r, 0, sizeof(r));
    r.size = sizeof(r);
    r.active = active != 0;
    r.start_row = start_row;
    r.start_col = start_col;
    r.end_row = end_row;
    r.end_col = end_col;
    r.mode = mode;
    return h->sel_set(h->terminal, &r) == VULPI_WITTY_SUCCESS ? 0 : -1;
}

static int vulpi_witty_term_sel_get(
    VulpiWittyVtHandle *h,
    uint8_t *out_active,
    uint32_t *out_start_row,
    uint16_t *out_start_col,
    uint32_t *out_end_row,
    uint16_t *out_end_col,
    int32_t *out_mode) {
    if (!h || !h->terminal || !h->has_selection_abi) {
        return -1;
    }
    VulpiWittySelectionRange r;
    memset(&r, 0, sizeof(r));
    r.size = sizeof(r);
    if (h->sel_get(h->terminal, &r) != VULPI_WITTY_SUCCESS) {
        return -1;
    }
    if (out_active) *out_active = r.active ? 1 : 0;
    if (out_start_row) *out_start_row = r.start_row;
    if (out_start_col) *out_start_col = r.start_col;
    if (out_end_row) *out_end_row = r.end_row;
    if (out_end_col) *out_end_col = r.end_col;
    if (out_mode) *out_mode = r.mode;
    return 0;
}

static void vulpi_witty_term_sel_clear(VulpiWittyVtHandle *h) {
    if (h && h->terminal && h->has_selection_abi && h->sel_clear) {
        h->sel_clear(h->terminal);
    }
}

static int vulpi_witty_term_kitty_placements(
    VulpiWittyVtHandle *h,
    size_t *out_image_count,
    uint32_t *out_img_ids,
    int32_t *out_xy_z,
    uint32_t *out_wh_src,
    size_t max_placements,
    size_t *out_placement_count) {
    if (!h || !h->terminal || !h->has_kitty_graphics_abi) {
        return -1;
    }
    if (out_image_count) {
        *out_image_count = h->kitty_image_count(h->terminal);
    }
    size_t cursor = 0;
    size_t n = 0;
    VulpiWittyImagePlacement p;
    while (n < max_placements) {
        memset(&p, 0, sizeof(p));
        p.size = sizeof(p);
        if (!h->kitty_next_placement(h->terminal, &cursor, &p)) {
            break;
        }
        out_img_ids[n] = p.image_id;
        out_xy_z[n * 3 + 0] = p.x;
        out_xy_z[n * 3 + 1] = p.y;
        out_xy_z[n * 3 + 2] = p.z;
        out_wh_src[n * 6 + 0] = p.width;
        out_wh_src[n * 6 + 1] = p.height;
        out_wh_src[n * 6 + 2] = p.source_x;
        out_wh_src[n * 6 + 3] = p.source_y;
        out_wh_src[n * 6 + 4] = p.source_width;
        out_wh_src[n * 6 + 5] = p.source_height;
        n++;
    }
    if (out_placement_count) {
        *out_placement_count = n;
    }
    return 0;
}

static int vulpi_witty_term_kitty_image_meta(
    VulpiWittyVtHandle *h,
    uint32_t image_id,
    uint32_t *out_w,
    uint32_t *out_h,
    uint64_t *out_transmit_time,
    uint64_t *out_pixel_revision,
    uint8_t *out_anonymous) {
    if (!h || !h->terminal || !h->has_kitty_graphics_abi) {
        return -1;
    }
    VulpiWittyImageInfo info;
    memset(&info, 0, sizeof(info));
    info.size = sizeof(info);
    if (h->kitty_image_get(h->terminal, image_id, &info) != VULPI_WITTY_SUCCESS) {
        return -1;
    }
    if (out_w) *out_w = info.width;
    if (out_h) *out_h = info.height;
    if (out_transmit_time) *out_transmit_time = info.transmit_time;
    if (out_pixel_revision) *out_pixel_revision = info.pixel_revision;
    if (out_anonymous) *out_anonymous = info.anonymous ? 1 : 0;
    return 0;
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
