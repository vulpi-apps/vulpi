// Dynamic and compile-time `libwitty-vt` C-ABI adapter for `vulpi.plugins.terminal`.
//
// Probes installed `libwitty-vt.so` / `libwitty-vt.dylib` / `witty-vt.dll` via
// `dlopen` / `LoadLibraryA` (or links `-lwitty-vt` under `-d witty_vt`), verifies
// the Ghostty-compatible `libwitty-vt` C ABI symbols (`ghostty_sgr_*`,
// `ghostty_osc_*`, `ghostty_paste_is_safe`), and upgrades the VT engine cleanly
// with full resource teardown on `close()`.
module terminal

import os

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
	abi_version    u32
	library_path   [256]u8
	version_string [64]u8
}

fn C.vulpi_witty_vt_open(override_path &char) &C.VulpiWittyVtHandle
fn C.vulpi_witty_vt_close(h &C.VulpiWittyVtHandle)
fn C.vulpi_witty_sgr_set(h &C.VulpiWittyVtHandle, params &u16, seps &char, len uint) i32
fn C.vulpi_witty_sgr_next_attr(h &C.VulpiWittyVtHandle, out_tag &i32, out_a &u8, out_b &u8, out_c &u8) i32
fn C.vulpi_witty_osc_parse_title(h &C.VulpiWittyVtHandle, payload &u8, len uint, terminator u8, out_buf &char, out_cap uint) i32
fn C.vulpi_witty_paste_safe(h &C.VulpiWittyVtHandle, data &char, len uint) i32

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

fn new_witty_vt_engine(cols int, rows int, max_scrollback int) ?&BuiltinVtEngine {
	override_path := resolve_witty_vt_override_path()
	c_override := if override_path != '' { override_path.str } else { unsafe { &char(nil) } }
	handle := unsafe { C.vulpi_witty_vt_open(c_override) }
	if isnil(handle) {
		return none
	}

	version_str := unsafe { cstring_to_vstring(&char(&handle.version_string[0])) }
	abi_ver := format_witty_abi_version(handle.abi_version, version_str)
	lib_path := unsafe { cstring_to_vstring(&char(&handle.library_path[0])) }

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
