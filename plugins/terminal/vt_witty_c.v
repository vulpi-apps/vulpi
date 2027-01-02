// Dynamic and compile-time `libwitty-vt` C11-ABI adapter for `vulpi.plugins.terminal`.
//
// Probes installed `libwitty-vt.so.0.1.0` / `libwitty-vt.so.0` / `libwitty-vt.so`
// (or `.dylib` / `.dll`) via `dlopen` / `LoadLibraryA` (or links `-lwitty-vt` under
// `-d witty_vt`), verifies Tier 1 SGR/OSC/paste symbols, and automatically promotes
// to the full `WittyVtEngine` (`witty_vt_terminal_*`, `witty_vt_render_state_*`,
// `witty_vt_formatter_*`, `witty_vt_memory_usage`, plus optional Tier 3
// `search`/`selection`/`grid_ref`/`kitty_graphics`/`begin_update` extensions).
module terminal

import os
import strings

$if witty_vt {
	#flag -lwitty-vt
}

$if linux {
	#flag -ldl
}

#include "@VMODROOT/terminal/vt_witty_native.h"

@[typedef]
struct C.VulpiWittyVtHandle {
mut:
	abi_version            u32
	has_full_engine        u8
	has_search_abi         u8
	has_selection_abi      u8
	has_grid_ref_abi       u8
	has_kitty_graphics_abi u8
	has_render_lock_split  u8
	has_formatter_abi      u8
	has_memory_usage_abi   u8
	library_version        [64]u8
	library_path           [256]u8
}

fn C.vulpi_witty_vt_open(override_path &char) &C.VulpiWittyVtHandle
fn C.vulpi_witty_vt_close(h &C.VulpiWittyVtHandle)
fn C.vulpi_witty_sgr_set(h &C.VulpiWittyVtHandle, params &u16, seps &char, len uint) i32
fn C.vulpi_witty_sgr_next_attr(h &C.VulpiWittyVtHandle, out_tag &i32, out_a &u8, out_b &u8, out_c &u8) i32
fn C.vulpi_witty_osc_parse_title(h &C.VulpiWittyVtHandle, payload &u8, len uint, terminator u8, out_buf &char, out_cap uint) i32
fn C.vulpi_witty_paste_safe(h &C.VulpiWittyVtHandle, data &char, len uint) i32

fn C.vulpi_witty_term_init(h &C.VulpiWittyVtHandle, cols u16, rows u16, max_scrollback_lines uint) i32
fn C.vulpi_witty_term_feed_bytes(h &C.VulpiWittyVtHandle, data &u8, len uint) i32
fn C.vulpi_witty_term_do_resize(h &C.VulpiWittyVtHandle, cols u16, rows u16) i32
fn C.vulpi_witty_term_sync_render(h &C.VulpiWittyVtHandle) i32
fn C.vulpi_witty_term_read_state(h &C.VulpiWittyVtHandle, out_cols &u16, out_rows &u16, out_cursor_x &u16, out_cursor_y &u16, out_cursor_visible &u8, out_alt_screen &u8, out_bracketed_paste &u8, out_app_cursor_keys &u8, out_scrollback_rows &u64, out_bell_count &u64) i32
fn C.vulpi_witty_term_copy_title(h &C.VulpiWittyVtHandle, out_buf &char, out_cap uint) uint
fn C.vulpi_witty_term_copy_cwd(h &C.VulpiWittyVtHandle, out_buf &char, out_cap uint) uint
fn C.vulpi_witty_term_copy_dirty(h &C.VulpiWittyVtHandle, out_flags &u8, len uint) i32
fn C.vulpi_witty_term_clear_all_dirty(h &C.VulpiWittyVtHandle)
fn C.vulpi_witty_term_copy_row_cells(h &C.VulpiWittyVtHandle, y u16, out_cp &u32, out_wide &u8, out_fg_kind &u8, out_fg_r &u8, out_fg_g &u8, out_fg_b &u8, out_fg_pal &u8, out_bg_kind &u8, out_bg_r &u8, out_bg_g &u8, out_bg_b &u8, out_bg_pal &u8, out_ul_style &u8, out_flags &u16, max_cells uint, out_count &uint) i32
fn C.vulpi_witty_term_copy_scrollback_line(h &C.VulpiWittyVtHandle, row_index uint, out_buf &char, out_cap uint) uint
fn C.vulpi_witty_term_read_memory(h &C.VulpiWittyVtHandle, out_vals &u64, out_kitty_counts &u32) i32
fn C.vulpi_witty_term_format(h &C.VulpiWittyVtHandle, format_kind i32, unwrap u8, trim u8, emit_style u8, emit_cursor u8, emit_palette u8, out_ptr &&char, out_len &uint) i32
fn C.vulpi_witty_term_drain_reply_bytes(h &C.VulpiWittyVtHandle, out_buf &u8, out_cap uint) uint
fn C.vulpi_witty_term_search_run(h &C.VulpiWittyVtHandle, needle &char, needle_len uint, case_sensitive u8, use_regex u8, wrap u8, out_rows &u32, out_start_cols &u16, out_end_cols &u16, max_matches uint, out_total &uint) i32
fn C.vulpi_witty_term_sel_set(h &C.VulpiWittyVtHandle, active u8, start_row u32, start_col u16, end_row u32, end_col u16, mode i32) i32
fn C.vulpi_witty_term_sel_get(h &C.VulpiWittyVtHandle, out_active &u8, out_start_row &u32, out_start_col &u16, out_end_row &u32, out_end_col &u16, out_mode &i32) i32
fn C.vulpi_witty_term_sel_clear(h &C.VulpiWittyVtHandle)
fn C.vulpi_witty_term_kitty_placements(h &C.VulpiWittyVtHandle, out_image_count &uint, out_img_ids &u32, out_xy_z &i32, out_wh_src &u32, max_placements uint, out_placement_count &uint) i32
fn C.vulpi_witty_term_kitty_image_meta(h &C.VulpiWittyVtHandle, image_id u32, out_w &u32, out_h &u32, out_transmit_time &u64, out_pixel_revision &u64, out_anonymous &u8) i32
fn C.free(ptr voidptr)

// probe_witty_vt_library attempts to dynamically load `libwitty-vt` and verify its
// C ABI symbols, returning `EngineInfo` when available or `none` when not installed.
pub fn probe_witty_vt_library() ?EngineInfo {
	mut engine := new_witty_vt_engine(default_cols, default_rows, 16) or { return none }
	defer {
		engine.close()
	}
	return engine.engine_info()
}

fn resolve_witty_vt_override_path() string {
	raw := os.getenv('VULPI_WITTY_VT_LIB').trim_space()
	if raw == '' || raw.contains('\0') {
		return ''
	}
	// Reject relative traversal in env overrides.
	if !os.is_abs_path(raw) {
		return ''
	}
	return raw
}

fn format_witty_abi_version(abi_raw u32, version_str string) string {
	// witty-terminal/witty >= 0.0.17 packs ABI version as (major << 16) | (minor << 8) | patch.
	if abi_raw >= 0x10000 {
		major := (abi_raw >> 16) & 0xff
		minor := (abi_raw >> 8) & 0xff
		patch := abi_raw & 0xff
		if version_str != '' {
			return 'witty-vt-${version_str} (abi ${major}.${minor}.${patch})'
		}
		return 'ghostty-vt-c-${major}.${minor}.${patch}'
	}
	if version_str != '' {
		return 'witty-vt-${version_str} (abi ${abi_raw})'
	}
	return 'ghostty-vt-c-${abi_raw}'
}

// WittyVtEngine wraps the full native Witty 0.0.17 `libwitty-vt` C11 terminal engine
// (`witty_vt_terminal_*`, `witty_vt_render_state_*`, `witty_vt_formatter_*`,
// `witty_vt_memory_usage`, and optional Tier 3 extensions).
@[heap]
pub struct WittyVtEngine {
mut:
	handle                 &C.VulpiWittyVtHandle
	cols                   int
	rows                   int
	max_scrollback         int
	abi_version            string
	library_version        string
	library_path           string
	has_search_abi         bool
	has_selection_abi      bool
	has_grid_ref_abi       bool
	has_kitty_graphics_abi bool
	has_render_lock_split  bool
	has_formatter_abi      bool
	has_memory_usage_abi   bool
	selection              SelectionRange
	closed                 bool
}

fn new_witty_vt_engine(cols int, rows int, max_scrollback int) ?VtEngine {
	override_path := resolve_witty_vt_override_path()
	c_override := if override_path != '' { override_path.str } else { unsafe { &char(nil) } }
	handle := unsafe { C.vulpi_witty_vt_open(c_override) }
	if isnil(handle) {
		return none
	}

	lib_ver := unsafe { cstring_to_vstring(&char(&handle.library_version[0])) }
	abi_ver := format_witty_abi_version(handle.abi_version, lib_ver)
	lib_path := unsafe { cstring_to_vstring(&char(&handle.library_path[0])) }

	// Promote to the full native WittyVtEngine when Tier 2 exports are present.
	if handle.has_full_engine == 1 {
		rc := unsafe { C.vulpi_witty_term_init(handle, u16(cols), u16(rows), uint(max_scrollback)) }
		if rc == 0 {
			return &WittyVtEngine{
				handle:                 handle
				cols:                   cols
				rows:                   rows
				max_scrollback:         max_scrollback
				abi_version:            abi_ver
				library_version:        lib_ver
				library_path:           lib_path
				has_search_abi:         handle.has_search_abi == 1
				has_selection_abi:      handle.has_selection_abi == 1
				has_grid_ref_abi:       handle.has_grid_ref_abi == 1
				has_kitty_graphics_abi: handle.has_kitty_graphics_abi == 1
				has_render_lock_split:  handle.has_render_lock_split == 1
				has_formatter_abi:      handle.has_formatter_abi == 1
				has_memory_usage_abi:   handle.has_memory_usage_abi == 1
			}
		}
	}

	// Backward-compatible Tier 1 fallback: BuiltinVtEngine with native SGR/OSC/paste hooks.
	mut engine := new_builtin_vt_engine(cols, rows, max_scrollback)
	engine.hooks = ExternalSgrOscHooks{
		backend_name: 'libwitty-vt'
		abi_version:  abi_ver
		library_path: lib_path
		apply_sgr:    fn [handle] (params []u16, seps []u8, mut style TerminalStyle) bool {
			if params.len == 0 {
				style = TerminalStyle{}
				return true
			}
			rc := unsafe {
				C.vulpi_witty_sgr_set(handle, &params[0], &char(seps.data), uint(params.len))
			}
			if rc != 0 {
				return false
			}
			mut tag := i32(0)
			mut a := u8(0)
			mut b := u8(0)
			mut c := u8(0)
			for unsafe { C.vulpi_witty_sgr_next_attr(handle, &tag, &a, &b, &c) } != 0 {
				apply_witty_sgr_attr(tag, a, b, c, mut style)
			}
			return true
		}
		parse_osc:    fn [handle] (payload []u8, terminator u8) ?string {
			if payload.len == 0 {
				return none
			}
			mut out := [512]u8{}
			ok := unsafe {
				C.vulpi_witty_osc_parse_title(handle, &payload[0], uint(payload.len), terminator,
					&char(&out[0]), uint(512))
			}
			if ok == 0 {
				return none
			}
			return unsafe { cstring_to_vstring(&char(&out[0])) }
		}
		paste_safe:   fn [handle] (data string) bool {
			res := unsafe { C.vulpi_witty_paste_safe(handle, data.str, uint(data.len)) }
			if res < 0 {
				return builtin_paste_is_safe(data)
			}
			return res == 1
		}
		close_fn:     fn [handle] () {
			unsafe { C.vulpi_witty_vt_close(handle) }
		}
	}
	return engine
}

// feed feeds raw VT/UTF-8 bytes directly into the native `libwitty-vt` terminal engine.
pub fn (mut e WittyVtEngine) feed(data []u8) {
	if e.closed || data.len == 0 {
		return
	}
	unsafe {
		_ = C.vulpi_witty_term_feed_bytes(e.handle, &data[0], uint(data.len))
	}
}

// resize resizes the native `libwitty-vt` terminal grid with full scrollback reflow.
pub fn (mut e WittyVtEngine) resize(cols int, rows int) {
	if e.closed {
		return
	}
	c := clamp_cols(cols)
	r := clamp_rows(rows)
	if unsafe { C.vulpi_witty_term_do_resize(e.handle, u16(c), u16(r)) } == 0 {
		e.cols = c
		e.rows = r
	}
}

fn (e &WittyVtEngine) read_row_cells_and_text(y int, cols int, include_cells bool) (string, []TerminalCell) {
	if cols <= 0 {
		return '', []TerminalCell{}
	}
	mut cp := []u32{len: cols}
	mut wide := []u8{len: cols}
	mut fg_kind := []u8{len: cols}
	mut fg_r := []u8{len: cols}
	mut fg_g := []u8{len: cols}
	mut fg_b := []u8{len: cols}
	mut fg_pal := []u8{len: cols}
	mut bg_kind := []u8{len: cols}
	mut bg_r := []u8{len: cols}
	mut bg_g := []u8{len: cols}
	mut bg_b := []u8{len: cols}
	mut bg_pal := []u8{len: cols}
	mut ul_style := []u8{len: cols}
	mut flags := []u16{len: cols}
	mut count := uint(0)

	rc := unsafe {
		C.vulpi_witty_term_copy_row_cells(e.handle, u16(y), &cp[0], &wide[0], &fg_kind[0],
			&fg_r[0], &fg_g[0], &fg_b[0], &fg_pal[0], &bg_kind[0], &bg_r[0], &bg_g[0], &bg_b[0],
			&bg_pal[0], &ul_style[0], &flags[0], uint(cols), &count)
	}
	if rc != 0 {
		return '', []TerminalCell{}
	}
	n := if int(count) < cols { int(count) } else { cols }
	mut line_buf := strings.new_builder(n)
	mut out_cells := if include_cells { []TerminalCell{cap: cols} } else { []TerminalCell{} }
	for i in 0 .. n {
		w := wide[i]
		// 2 = SPACER_TAIL, 3 = SPACER_HEAD
		is_spacer := w == 2 || w == 3
		ch_str := if cp[i] == 0 {
			if is_spacer { '' } else { ' ' }
		} else {
			rune(cp[i]).str()
		}
		if !is_spacer {
			line_buf.write_string(ch_str)
		}
		if include_cells {
			fg := decode_witty_color(fg_kind[i], fg_pal[i], fg_r[i], fg_g[i], fg_b[i])
			bg := decode_witty_color(bg_kind[i], bg_pal[i], bg_r[i], bg_g[i], bg_b[i])
			fl := flags[i]
			out_cells << TerminalCell{
				ch:            ch_str
				width:         if is_spacer {
					u8(0)
				} else if w == 1 {
					u8(2)
				} else {
					u8(1)
				}
				fg:            fg
				bg:            bg
				bold:          (fl & (1 << 0)) != 0
				italic:        (fl & (1 << 1)) != 0
				faint:         (fl & (1 << 2)) != 0
				blink:         (fl & (1 << 3)) != 0
				inverse:       (fl & (1 << 4)) != 0
				invisible:     (fl & (1 << 5)) != 0
				strikethrough: (fl & (1 << 6)) != 0
				overline:      (fl & (1 << 7)) != 0
				underline:     ul_style[i]
			}
		}
	}
	if include_cells {
		for out_cells.len < cols {
			out_cells << TerminalCell{}
		}
	}
	return line_buf.str().trim_right(' '), out_cells
}

fn decode_witty_color(kind u8, palette u8, r u8, g u8, b u8) TerminalColor {
	return match kind {
		1 {
			TerminalColor{
				kind:  'palette'
				index: palette
			}
		}
		2 {
			TerminalColor{
				kind: 'rgb'
				r:    r
				g:    g
				b:    b
			}
		}
		else {
			TerminalColor{}
		}
	}
}

// snapshot extracts a structured `TerminalSnapshot` from `libwitty-vt`.
pub fn (mut e WittyVtEngine) snapshot(session_id string, opts SnapshotOptions) TerminalSnapshot {
	if e.closed {
		return TerminalSnapshot{
			session_id: session_id
		}
	}
	unsafe {
		_ = C.vulpi_witty_term_sync_render(e.handle)
	}
	mut cols := u16(e.cols)
	mut rows := u16(e.rows)
	mut cx := u16(0)
	mut cy := u16(0)
	mut cvis := u8(1)
	mut alt := u8(0)
	mut bp := u8(0)
	mut ack := u8(0)
	mut sb_rows := u64(0)
	mut bell := u64(0)
	unsafe {
		_ = C.vulpi_witty_term_read_state(e.handle, &cols, &rows, &cx, &cy, &cvis, &alt, &bp,
			&ack, &sb_rows, &bell)
	}
	e.cols = int(cols)
	e.rows = int(rows)

	mut lines := []string{cap: e.rows}
	mut cells := [][]TerminalCell{}
	if opts.include_cells {
		cells = [][]TerminalCell{cap: e.rows}
	}
	for r in 0 .. e.rows {
		line, row_cells := e.read_row_cells_and_text(r, e.cols, opts.include_cells)
		lines << line
		if opts.include_cells {
			cells << row_cells
		}
	}
	dirty := e.dirty_rows()
	if opts.clear_dirty {
		e.clear_dirty()
	}
	sb_lines := if opts.scrollback_limit > 0 {
		e.scrollback_lines(opts.scrollback_offset, opts.scrollback_limit)
	} else {
		[]string{}
	}
	mut kitty_imgs := u32(0)
	mut kitty_pls := u32(0)
	if e.has_memory_usage_abi {
		mu := e.memory_usage()
		kitty_imgs = mu.kitty_image_count
		kitty_pls = mu.kitty_placement_count
	}
	return TerminalSnapshot{
		session_id:            session_id
		cols:                  e.cols
		rows:                  e.rows
		cursor_row:            int(cy)
		cursor_col:            int(cx)
		cursor_visible:        cvis != 0
		title:                 e.title()
		cwd:                   e.cwd()
		alt_screen:            alt != 0
		bracketed_paste:       bp != 0
		app_cursor_keys:       ack != 0
		scrollback_len:        int(sb_rows)
		dirty_rows:            dirty
		lines:                 lines
		scrollback_lines:      sb_lines
		cells:                 cells
		bell_count:            bell
		kitty_image_count:     kitty_imgs
		kitty_placement_count: kitty_pls
		selection:             e.get_selection()
	}
}

// scrollback_lines reads retained scrollback lines from `libwitty-vt`.
pub fn (e &WittyVtEngine) scrollback_lines(offset int, limit int) []string {
	if e.closed || limit <= 0 {
		return []string{}
	}
	mut cols := u16(0)
	mut rows := u16(0)
	mut cx := u16(0)
	mut cy := u16(0)
	mut cvis := u8(0)
	mut alt := u8(0)
	mut bp := u8(0)
	mut ack := u8(0)
	mut sb_rows := u64(0)
	mut bell := u64(0)
	unsafe {
		_ = C.vulpi_witty_term_read_state(e.handle, &cols, &rows, &cx, &cy, &cvis, &alt, &bp,
			&ack, &sb_rows, &bell)
	}
	total := int(sb_rows)
	if total <= 0 {
		return []string{}
	}
	start := clamp_int(offset, 0, total)
	end := clamp_int(start + limit, start, total)
	mut out := []string{cap: end - start}
	mut buf := [4096]u8{}
	for idx in start .. end {
		n := unsafe { C.vulpi_witty_term_copy_scrollback_line(e.handle, uint(idx), &char(&buf[0]), uint(4096)) }
		if n == 0 {
			out << ''
		} else {
			out << unsafe { tos(&buf[0], int(n)).clone() }.trim_right(' ')
		}
	}
	return out
}

// dirty_rows returns sorted row indices marked dirty by `libwitty-vt`.
pub fn (e &WittyVtEngine) dirty_rows() []int {
	if e.closed || e.rows <= 0 {
		return []int{}
	}
	mut flags := []u8{len: e.rows}
	if unsafe { C.vulpi_witty_term_copy_dirty(e.handle, &flags[0], uint(e.rows)) } != 0 {
		return []int{}
	}
	mut out := []int{}
	for i, f in flags {
		if f != 0 {
			out << i
		}
	}
	return out
}

// clear_dirty clears dirty-row tracking in both the render state and terminal.
pub fn (mut e WittyVtEngine) clear_dirty() {
	if e.closed {
		return
	}
	unsafe {
		C.vulpi_witty_term_clear_all_dirty(e.handle)
	}
}

// title returns the current OSC 0/2 window title from `libwitty-vt`.
pub fn (e &WittyVtEngine) title() string {
	if e.closed {
		return ''
	}
	mut buf := [1024]u8{}
	n := unsafe { C.vulpi_witty_term_copy_title(e.handle, &char(&buf[0]), uint(1024)) }
	if n == 0 {
		return ''
	}
	return unsafe { tos(&buf[0], int(n)).clone() }
}

// cwd returns the current OSC 7 working directory reported to `libwitty-vt`.
pub fn (e &WittyVtEngine) cwd() string {
	if e.closed {
		return ''
	}
	mut buf := [1024]u8{}
	n := unsafe { C.vulpi_witty_term_copy_cwd(e.handle, &char(&buf[0]), uint(1024)) }
	if n == 0 {
		return ''
	}
	return unsafe { tos(&buf[0], int(n)).clone() }
}

// alt_screen reports whether the alternate screen buffer is active.
pub fn (e &WittyVtEngine) alt_screen() bool {
	if e.closed {
		return false
	}
	mut cols := u16(0)
	mut rows := u16(0)
	mut cx := u16(0)
	mut cy := u16(0)
	mut cvis := u8(0)
	mut alt := u8(0)
	mut bp := u8(0)
	mut ack := u8(0)
	mut sb_rows := u64(0)
	mut bell := u64(0)
	unsafe {
		_ = C.vulpi_witty_term_read_state(e.handle, &cols, &rows, &cx, &cy, &cvis, &alt, &bp,
			&ack, &sb_rows, &bell)
	}
	return alt != 0
}

// is_paste_safe checks paste safety via `libwitty-vt`'s native validator.
pub fn (e &WittyVtEngine) is_paste_safe(data string) bool {
	if e.closed {
		return builtin_paste_is_safe(data)
	}
	res := unsafe { C.vulpi_witty_paste_safe(e.handle, data.str, uint(data.len)) }
	if res < 0 {
		return builtin_paste_is_safe(data)
	}
	return res == 1
}

// engine_info returns native `libwitty-vt` ABI version and feature flags.
pub fn (e &WittyVtEngine) engine_info() EngineInfo {
	mut caps := [
		'vt100',
		'xterm-256color',
		'truecolor',
		'alt-screen',
		'scrollback',
		'dirty-rows',
		'osc-title',
		'osc-cwd',
		'unicode-width',
		'bracketed-paste',
		'search',
		'selection',
		'memory-usage',
		'format',
		'libwitty-vt-sgr',
		'libwitty-vt-osc',
		'libwitty-vt-paste',
		'libwitty-vt-terminal',
		'libwitty-vt-render-state',
		'kitty-graphics-parser',
		'sixel-parser',
		'bidi',
		'smooth-scroll',
		'osc-99',
		'osc-5522',
		'osc-66',
		'osc-7501',
		'osc-133',
	]
	if e.has_formatter_abi {
		caps << 'libwitty-vt-formatter'
	}
	if e.has_memory_usage_abi {
		caps << 'libwitty-vt-memory-usage'
	}
	if e.has_render_lock_split {
		caps << 'libwitty-vt-render-lock-split'
	}
	if e.has_search_abi {
		caps << 'libwitty-vt-search'
	}
	if e.has_selection_abi {
		caps << 'libwitty-vt-selection'
	}
	if e.has_grid_ref_abi {
		caps << 'libwitty-vt-grid-ref'
	}
	if e.has_kitty_graphics_abi {
		caps << 'libwitty-vt-kitty-graphics'
	}
	return EngineInfo{
		backend:                'libwitty-vt'
		abi_version:            e.abi_version
		library_version:        e.library_version
		witty_vt_available:     true
		full_engine:            true
		has_search_abi:         e.has_search_abi
		has_selection_abi:      e.has_selection_abi
		has_grid_ref_abi:       e.has_grid_ref_abi
		has_kitty_graphics_abi: e.has_kitty_graphics_abi
		has_render_lock_split:  e.has_render_lock_split
		library_path:           e.library_path
		capabilities:           caps
		max_cols:               max_cols
		max_rows:               max_rows
		max_scrollback:         hard_max_scrollback
	}
}

fn (mut e WittyVtEngine) combined_lines() []string {
	unsafe {
		_ = C.vulpi_witty_term_sync_render(e.handle)
	}
	sb := e.scrollback_lines(0, hard_max_scrollback)
	mut all := []string{cap: sb.len + e.rows}
	all << sb
	for r in 0 .. e.rows {
		line, _ := e.read_row_cells_and_text(r, e.cols, false)
		all << line
	}
	return all
}

// search uses Tier 3 `witty_vt_search_*` when exported, falling back to pure-V search.
pub fn (mut e WittyVtEngine) search(query string, opts SearchOptions) []SearchMatch {
	if e.closed || query == '' {
		return []SearchMatch{}
	}
	all := e.combined_lines()
	if e.has_search_abi {
		max_out := clamp_search_max_matches(opts.max_matches)
		mut rows_out := []u32{len: max_out}
		mut s_cols := []u16{len: max_out}
		mut e_cols := []u16{len: max_out}
		mut total := uint(0)
		rc := unsafe {
			C.vulpi_witty_term_search_run(e.handle, query.str, uint(query.len),
				u8(if opts.case_sensitive { 1 } else { 0 }),
				u8(if opts.use_regex { 1 } else { 0 }),
				u8(if opts.wrap { 1 } else { 0 }), &rows_out[0], &s_cols[0], &e_cols[0],
				uint(max_out), &total)
		}
		if rc == 0 {
			n := if int(total) < max_out { int(total) } else { max_out }
			mut matches := []SearchMatch{cap: n}
			for i in 0 .. n {
				r := int(rows_out[i])
				sc := int(s_cols[i])
				ec := int(e_cols[i])
				mut snippet := ''
				if r >= 0 && r < all.len {
					runes := all[r].runes()
					lo := clamp_int(sc, 0, runes.len)
					hi := clamp_int(ec, lo, runes.len)
					snippet = runes[lo..hi].string()
				}
				matches << SearchMatch{
					row:       r
					start_col: sc
					end_col:   ec
					text:      snippet
				}
			}
			return matches
		}
	}
	return search_lines(all, query, opts)
}

// set_selection forwards selection updates to Tier 3 `witty_vt_selection_set` when exported.
pub fn (mut e WittyVtEngine) set_selection(sel SelectionRange) {
	mode := normalize_selection_mode(sel.mode)
	norm := SelectionRange{
		active:    sel.active && mode != 'none'
		start_row: sel.start_row
		start_col: sel.start_col
		end_row:   sel.end_row
		end_col:   sel.end_col
		mode:      mode
	}
	e.selection = norm
	if e.closed || !e.has_selection_abi {
		return
	}
	unsafe {
		_ = C.vulpi_witty_term_sel_set(e.handle, u8(if norm.active { 1 } else { 0 }),
			u32(norm.start_row), u16(norm.start_col), u32(norm.end_row), u16(norm.end_col),
			selection_mode_to_c(norm.mode))
	}
}

// get_selection returns the selection from Tier 3 `witty_vt_selection_get` when exported.
pub fn (e &WittyVtEngine) get_selection() SelectionRange {
	if !e.closed && e.has_selection_abi {
		mut active := u8(0)
		mut sr := u32(0)
		mut sc := u16(0)
		mut er := u32(0)
		mut ec := u16(0)
		mut mode := i32(0)
		if unsafe { C.vulpi_witty_term_sel_get(e.handle, &active, &sr, &sc, &er, &ec, &mode) } == 0 {
			return SelectionRange{
				active:    active != 0
				start_row: int(sr)
				start_col: int(sc)
				end_row:   int(er)
				end_col:   int(ec)
				mode:      selection_mode_from_c(mode)
			}
		}
	}
	return e.selection
}

// clear_selection clears any active selection via Tier 3 ABI and local state.
pub fn (mut e WittyVtEngine) clear_selection() {
	e.selection = SelectionRange{}
	if !e.closed && e.has_selection_abi {
		unsafe {
			C.vulpi_witty_term_sel_clear(e.handle)
		}
	}
}

// selection_text extracts text covered by `sel` across scrollback and viewport rows.
pub fn (mut e WittyVtEngine) selection_text(sel SelectionRange) string {
	return extract_selection_text(e.combined_lines(), sel)
}

// memory_usage queries `witty_vt_memory_usage` directly when exported.
pub fn (e &WittyVtEngine) memory_usage() TerminalMemoryUsage {
	if !e.closed && e.has_memory_usage_abi {
		mut vals := [10]u64{}
		mut kitty := [2]u32{}
		if unsafe { C.vulpi_witty_term_read_memory(e.handle, &vals[0], &kitty[0]) } == 0 {
			return TerminalMemoryUsage{
				backend:                  'libwitty-vt'
				total_bytes:              vals[0]
				primary_bytes:            vals[1]
				primary_grid_bytes:       vals[2]
				primary_scrollback_bytes: vals[3]
				primary_cold_bytes:       vals[4]
				alternate_bytes:          vals[5]
				placement_bytes:          vals[6]
				page_count:               vals[7]
				cold_page_count:          vals[8]
				scrollback_rows:          vals[9]
				kitty_image_count:        kitty[0]
				kitty_placement_count:    kitty[1]
			}
		}
	}
	return estimate_builtin_memory_usage(e.cols, e.rows, e.scrollback_lines(0, hard_max_scrollback))
}

// format_text formats the active screen via `witty_vt_formatter_*` when exported.
pub fn (mut e WittyVtEngine) format_text(opts FormatOptions) string {
	if !e.closed && e.has_formatter_abi {
		mut ptr := unsafe { &char(nil) }
		mut out_len := uint(0)
		rc := unsafe {
			C.vulpi_witty_term_format(e.handle, format_kind_to_c(opts.format),
				u8(if opts.unwrap { 1 } else { 0 }), u8(if opts.trim { 1 } else { 0 }),
				u8(if opts.emit_style { 1 } else { 0 }),
				u8(if opts.emit_cursor { 1 } else { 0 }),
				u8(if opts.emit_palette { 1 } else { 0 }), &ptr, &out_len)
		}
		if rc == 0 && !isnil(ptr) {
			res := unsafe { tos(&u8(ptr), int(out_len)).clone() }
			unsafe { C.free(voidptr(ptr)) }
			return res
		}
	}
	unsafe {
		_ = C.vulpi_witty_term_sync_render(e.handle)
	}
	mut lines := []string{cap: e.rows}
	for r in 0 .. e.rows {
		line, _ := e.read_row_cells_and_text(r, e.cols, false)
		lines << line
	}
	return format_lines_fallback(lines, opts)
}

// kitty_graphics_info retrieves image metadata and placements via Tier 3 ABI when exported.
pub fn (e &WittyVtEngine) kitty_graphics_info() KittyGraphicsInfo {
	if e.closed || !e.has_kitty_graphics_abi {
		return KittyGraphicsInfo{
			abi_available: false
		}
	}
	max_pl := 256
	mut img_count := uint(0)
	mut pl_count := uint(0)
	mut img_ids := []u32{len: max_pl}
	mut xy_z := []i32{len: max_pl * 3}
	mut wh_src := []u32{len: max_pl * 6}
	if unsafe {
		C.vulpi_witty_term_kitty_placements(e.handle, &img_count, &img_ids[0], &xy_z[0],
			&wh_src[0], uint(max_pl), &pl_count)
	} != 0 {
		return KittyGraphicsInfo{
			abi_available: true
		}
	}
	mut placements := []KittyImagePlacement{cap: int(pl_count)}
	mut seen := map[u32]bool{}
	mut images := []KittyImageInfo{}
	for i in 0 .. int(pl_count) {
		id := img_ids[i]
		placements << KittyImagePlacement{
			image_id:      id
			x:             int(xy_z[i * 3 + 0])
			y:             int(xy_z[i * 3 + 1])
			z:             int(xy_z[i * 3 + 2])
			width:         wh_src[i * 6 + 0]
			height:        wh_src[i * 6 + 1]
			source_x:      wh_src[i * 6 + 2]
			source_y:      wh_src[i * 6 + 3]
			source_width:  wh_src[i * 6 + 4]
			source_height: wh_src[i * 6 + 5]
		}
		if id !in seen {
			seen[id] = true
			mut iw := u32(0)
			mut ih := u32(0)
			mut tx := u64(0)
			mut rev := u64(0)
			mut anon := u8(0)
			if unsafe { C.vulpi_witty_term_kitty_image_meta(e.handle, id, &iw, &ih, &tx, &rev, &anon) } == 0 {
				images << KittyImageInfo{
					image_id:       id
					width:          iw
					height:         ih
					transmit_time:  tx
					pixel_revision: rev
					anonymous:      anon != 0
				}
			}
		}
	}
	return KittyGraphicsInfo{
		abi_available:   true
		image_count:     int(img_count)
		placement_count: int(pl_count)
		images:          images
		placements:      placements
	}
}

// drain_replies drains buffered VT query response bytes from `libwitty-vt`.
pub fn (mut e WittyVtEngine) drain_replies() []u8 {
	if e.closed {
		return []u8{}
	}
	mut buf := [4096]u8{}
	n := unsafe { C.vulpi_witty_term_drain_reply_bytes(e.handle, &buf[0], uint(4096)) }
	if n == 0 {
		return []u8{}
	}
	return buf[..int(n)].clone()
}

// close frees the native render state, terminal engine, parsers, and library handle.
pub fn (mut e WittyVtEngine) close() {
	if e.closed {
		return
	}
	e.closed = true
	unsafe {
		C.vulpi_witty_vt_close(e.handle)
	}
}

fn apply_witty_sgr_attr(tag i32, a u8, b u8, c u8, mut style TerminalStyle) {
	match tag {
		0 {
			style = TerminalStyle{}
		}
		2 {
			style = TerminalStyle{
				...style
				bold: true
			}
		}
		3 {
			style = TerminalStyle{
				...style
				bold:  false
				faint: false
			}
		}
		4 {
			style = TerminalStyle{
				...style
				italic: true
			}
		}
		5 {
			style = TerminalStyle{
				...style
				italic: false
			}
		}
		6 {
			style = TerminalStyle{
				...style
				faint: true
			}
		}
		7 {
			style = TerminalStyle{
				...style
				underline: a
			}
		}
		8 {
			style = TerminalStyle{
				...style
				underline: 0
			}
		}
		12 {
			style = TerminalStyle{
				...style
				overline: true
			}
		}
		13 {
			style = TerminalStyle{
				...style
				overline: false
			}
		}
		14 {
			style = TerminalStyle{
				...style
				blink: true
			}
		}
		15 {
			style = TerminalStyle{
				...style
				blink: false
			}
		}
		16 {
			style = TerminalStyle{
				...style
				inverse: true
			}
		}
		17 {
			style = TerminalStyle{
				...style
				inverse: false
			}
		}
		18 {
			style = TerminalStyle{
				...style
				invisible: true
			}
		}
		19 {
			style = TerminalStyle{
				...style
				invisible: false
			}
		}
		20 {
			style = TerminalStyle{
				...style
				strikethrough: true
			}
		}
		21 {
			style = TerminalStyle{
				...style
				strikethrough: false
			}
		}
		22 {
			style = TerminalStyle{
				...style
				fg: TerminalColor{
					kind: 'rgb'
					r:    a
					g:    b
					b:    c
				}
			}
		}
		23 {
			style = TerminalStyle{
				...style
				bg: TerminalColor{
					kind: 'rgb'
					r:    a
					g:    b
					b:    c
				}
			}
		}
		24 {
			style = TerminalStyle{
				...style
				bg: TerminalColor{
					kind:  'palette'
					index: a
				}
			}
		}
		25 {
			style = TerminalStyle{
				...style
				fg: TerminalColor{
					kind:  'palette'
					index: a
				}
			}
		}
		26 {
			style = TerminalStyle{
				...style
				fg: TerminalColor{}
			}
		}
		27 {
			style = TerminalStyle{
				...style
				bg: TerminalColor{}
			}
		}
		28 {
			style = TerminalStyle{
				...style
				bg: TerminalColor{
					kind:  'palette'
					index: u8(8 + a)
				}
			}
		}
		29 {
			style = TerminalStyle{
				...style
				fg: TerminalColor{
					kind:  'palette'
					index: u8(8 + a)
				}
			}
		}
		30 {
			style = TerminalStyle{
				...style
				bg: TerminalColor{
					kind:  'palette'
					index: a
				}
			}
		}
		31 {
			style = TerminalStyle{
				...style
				fg: TerminalColor{
					kind:  'palette'
					index: a
				}
			}
		}
		else {}
	}
}
