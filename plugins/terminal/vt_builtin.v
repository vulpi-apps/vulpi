// Built-in pure-V VT100/xterm state engine (`BuiltinVtEngine`) used as an
// always-available backend across Linux, macOS, Windows, Android, and iOS,
// and as the structured cell-grid/scrollback layer beneath `libwitty-vt`.
module terminal

import strings

const max_osc_buf_len = 4096
const max_csi_params_len = 64

// ascii_glyphs avoids per-character heap allocation on the hot ASCII VT feed path.
const ascii_glyphs = [
	'\x00',
	'\x01',
	'\x02',
	'\x03',
	'\x04',
	'\x05',
	'\x06',
	'\x07',
	'\x08',
	'\x09',
	'\x0a',
	'\x0b',
	'\x0c',
	'\x0d',
	'\x0e',
	'\x0f',
	'\x10',
	'\x11',
	'\x12',
	'\x13',
	'\x14',
	'\x15',
	'\x16',
	'\x17',
	'\x18',
	'\x19',
	'\x1a',
	'\x1b',
	'\x1c',
	'\x1d',
	'\x1e',
	'\x1f',
	' ',
	'!',
	'"',
	'#',
	'$',
	'%',
	'&',
	"'",
	'(',
	')',
	'*',
	'+',
	',',
	'-',
	'.',
	'/',
	'0',
	'1',
	'2',
	'3',
	'4',
	'5',
	'6',
	'7',
	'8',
	'9',
	':',
	';',
	'<',
	'=',
	'>',
	'?',
	'@',
	'A',
	'B',
	'C',
	'D',
	'E',
	'F',
	'G',
	'H',
	'I',
	'J',
	'K',
	'L',
	'M',
	'N',
	'O',
	'P',
	'Q',
	'R',
	'S',
	'T',
	'U',
	'V',
	'W',
	'X',
	'Y',
	'Z',
	'[',
	'\\',
	']',
	'^',
	'_',
	'`',
	'a',
	'b',
	'c',
	'd',
	'e',
	'f',
	'g',
	'h',
	'i',
	'j',
	'k',
	'l',
	'm',
	'n',
	'o',
	'p',
	'q',
	'r',
	's',
	't',
	'u',
	'v',
	'w',
	'x',
	'y',
	'z',
	'{',
	'|',
	'}',
	'~',
	'\x7f',
]

enum VtParseState {
	ground
	escape
	escape_intermediate
	csi_entry
	csi_param
	osc_string
	osc_esc
	dcs_passthrough
	dcs_esc
}

// ExternalSgrOscHooks allows the native `libwitty-vt` adapter to delegate SGR
// parameter parsing, OSC parsing, and paste safety validation to `libwitty-vt`
// while sharing the structured cell grid, alt-screen, and scrollback engine.
struct ExternalSgrOscHooks {
mut:
	backend_name string
	abi_version  string
	library_path string
	apply_sgr    ?fn (params []u16, seps []u8, mut style TerminalStyle) bool
	parse_osc    ?fn (payload []u8, terminator u8) ?string
	paste_safe   ?fn (data string) bool
	close_fn     ?fn ()
}

// BuiltinVtEngine implements a self-contained pure-V virtual terminal state machine
// supporting UTF-8, CSI cursor/erase/scroll operations, SGR styling (8/16/256/RGB),
// OSC title/cwd updates, alternate screen buffers, dirty-row tracking, and bounded scrollback.
@[heap]
pub struct BuiltinVtEngine {
mut:
	cols            int
	rows            int
	max_scrollback  int
	grid            [][]TerminalCell
	alt_grid        [][]TerminalCell
	dirty           []bool
	scrollback      []string
	scroll_top      int
	scroll_bottom   int
	cursor_row      int
	cursor_col      int
	saved_row       int
	saved_col       int
	main_saved_row  int
	main_saved_col  int
	pending_wrap    bool
	cursor_visible  bool = true
	alt_screen_on   bool
	bracketed_paste bool
	app_cursor_keys bool
	auto_wrap       bool = true
	style           TerminalStyle
	title_str       string
	cwd_str         string
	state           VtParseState = .ground
	csi_private     u8
	csi_buf         []u8
	osc_buf         []u8
	utf8_buf        [4]u8
	utf8_len        int
	utf8_expected   int
	bell_count      u64
	selection       SelectionRange
	hooks           ExternalSgrOscHooks
}

// new_builtin_vt_engine creates a pure-V `BuiltinVtEngine` initialized with
// `cols` x `rows` blank cells and a bounded `max_scrollback` ring buffer.
pub fn new_builtin_vt_engine(cols int, rows int, max_scrollback int) &BuiltinVtEngine {
	c := clamp_cols(cols)
	r := clamp_rows(rows)
	sb := clamp_scrollback(max_scrollback)
	mut e := &BuiltinVtEngine{
		cols:           c
		rows:           r
		max_scrollback: sb
		scroll_top:     0
		scroll_bottom:  r - 1
	}
	e.grid = make_blank_grid(c, r)
	e.alt_grid = make_blank_grid(c, r)
	e.dirty = []bool{len: r, init: true}
	return e
}

fn make_blank_row(cols int) []TerminalCell {
	return []TerminalCell{len: cols, init: TerminalCell{}}
}

fn make_blank_grid(cols int, rows int) [][]TerminalCell {
	mut g := [][]TerminalCell{cap: rows}
	for _ in 0 .. rows {
		g << make_blank_row(cols)
	}
	return g
}

fn (e &BuiltinVtEngine) active_grid() [][]TerminalCell {
	return if e.alt_screen_on { e.alt_grid } else { e.grid }
}

fn (mut e BuiltinVtEngine) mark_dirty(row int) {
	if row >= 0 && row < e.dirty.len {
		e.dirty[row] = true
	}
}

fn (mut e BuiltinVtEngine) mark_all_dirty() {
	for i in 0 .. e.dirty.len {
		e.dirty[i] = true
	}
}

// feed parses a chunk of raw VT/UTF-8 bytes emitted by a PTY into terminal state.
pub fn (mut e BuiltinVtEngine) feed(data []u8) {
	for b in data {
		e.feed_byte(b)
	}
}

fn (mut e BuiltinVtEngine) feed_byte(b u8) {
	match e.state {
		.ground {
			e.handle_ground_byte(b)
		}
		.escape {
			e.handle_escape_byte(b)
		}
		.escape_intermediate {
			if b >= 0x30 && b <= 0x7e {
				e.state = .ground
			} else if b == 0x1b {
				e.state = .escape
			} else if b < 0x20 {
				e.handle_c0(b)
			}
		}
		.csi_entry {
			if b == `?` || b == `>` || b == `<` || b == `=` {
				e.csi_private = b
				e.state = .csi_param
			} else if b == 0x1b {
				e.state = .escape
			} else if b < 0x20 {
				e.handle_c0(b)
			} else if b >= 0x40 && b <= 0x7e {
				e.dispatch_csi(b)
				e.state = .ground
			} else {
				e.csi_buf << b
				e.state = .csi_param
			}
		}
		.csi_param {
			if b == 0x1b {
				e.state = .escape
			} else if b < 0x20 {
				e.handle_c0(b)
			} else if b >= 0x40 && b <= 0x7e {
				e.dispatch_csi(b)
				e.state = .ground
			} else if e.csi_buf.len < max_csi_params_len * 4 {
				e.csi_buf << b
			}
		}
		.osc_string {
			if b == 0x07 {
				e.dispatch_osc(0x07)
				e.state = .ground
			} else if b == 0x1b {
				e.state = .osc_esc
			} else if e.osc_buf.len < max_osc_buf_len {
				e.osc_buf << b
			}
		}
		.osc_esc {
			if b == `\\` {
				e.dispatch_osc(`\\`)
				e.state = .ground
			} else {
				e.state = .escape
				e.handle_escape_byte(b)
			}
		}
		.dcs_passthrough {
			if b == 0x1b {
				e.state = .dcs_esc
			}
		}
		.dcs_esc {
			if b == `\\` {
				e.state = .ground
			} else if b != 0x1b {
				e.state = .dcs_passthrough
			}
		}
	}
}

fn (mut e BuiltinVtEngine) handle_ground_byte(b u8) {
	if e.utf8_expected > 0 {
		if (b & 0xc0) == 0x80 {
			e.utf8_buf[e.utf8_len] = b
			e.utf8_len++
			if e.utf8_len == e.utf8_expected {
				s := unsafe { tos(&e.utf8_buf[0], e.utf8_len) }.clone()
				e.utf8_len = 0
				e.utf8_expected = 0
				e.put_utf8_glyph(s)
			}
			return
		}
		// Invalid continuation byte: reset decoder and process current byte normally.
		e.utf8_len = 0
		e.utf8_expected = 0
	}

	if b == 0x1b {
		e.state = .escape
		return
	}
	if b < 0x20 {
		e.handle_c0(b)
		return
	}
	if b == 0x7f {
		return
	}
	if b < 0x80 {
		e.put_ascii(b)
		return
	}
	// Leading UTF-8 byte.
	if (b & 0xe0) == 0xc0 {
		e.utf8_buf[0] = b
		e.utf8_len = 1
		e.utf8_expected = 2
	} else if (b & 0xf0) == 0xe0 {
		e.utf8_buf[0] = b
		e.utf8_len = 1
		e.utf8_expected = 3
	} else if (b & 0xf8) == 0xf0 {
		e.utf8_buf[0] = b
		e.utf8_len = 1
		e.utf8_expected = 4
	}
}

fn (mut e BuiltinVtEngine) handle_c0(b u8) {
	match b {
		`\r` {
			e.cursor_col = 0
			e.pending_wrap = false
		}
		`\n`, 0x0b, 0x0c {
			e.line_feed()
		}
		`\b` {
			e.pending_wrap = false
			if e.cursor_col > 0 {
				e.cursor_col--
			}
		}
		`\t` {
			e.pending_wrap = false
			next_tab := ((e.cursor_col / 8) + 1) * 8
			if next_tab >= e.cols {
				e.cursor_col = e.cols - 1
			} else {
				e.cursor_col = next_tab
			}
		}
		0x07 {
			e.bell_count++
		}
		else {}
	}
}

fn (mut e BuiltinVtEngine) handle_escape_byte(b u8) {
	match b {
		`[` {
			e.csi_private = 0
			e.csi_buf.clear()
			e.state = .csi_entry
		}
		`]` {
			e.osc_buf.clear()
			e.state = .osc_string
		}
		`P`, `_`, `^`, `X` {
			e.state = .dcs_passthrough
		}
		`7` {
			e.saved_row = e.cursor_row
			e.saved_col = e.cursor_col
			e.state = .ground
		}
		`8` {
			e.cursor_row = clamp_int(e.saved_row, 0, e.rows - 1)
			e.cursor_col = clamp_int(e.saved_col, 0, e.cols - 1)
			e.pending_wrap = false
			e.state = .ground
		}
		`D` {
			e.line_feed()
			e.state = .ground
		}
		`E` {
			e.cursor_col = 0
			e.line_feed()
			e.state = .ground
		}
		`M` {
			e.reverse_index()
			e.state = .ground
		}
		`c` {
			e.reset_state()
			e.state = .ground
		}
		`(`, `)`, `*`, `+`, `#`, `%`, ` ` {
			e.state = .escape_intermediate
		}
		else {
			e.state = .ground
		}
	}
}

fn (mut e BuiltinVtEngine) reset_state() {
	e.grid = make_blank_grid(e.cols, e.rows)
	e.alt_grid = make_blank_grid(e.cols, e.rows)
	e.alt_screen_on = false
	e.cursor_row = 0
	e.cursor_col = 0
	e.pending_wrap = false
	e.cursor_visible = true
	e.bracketed_paste = false
	e.app_cursor_keys = false
	e.auto_wrap = true
	e.scroll_top = 0
	e.scroll_bottom = e.rows - 1
	e.style = TerminalStyle{}
	e.mark_all_dirty()
}

fn (mut e BuiltinVtEngine) put_ascii(b u8) {
	e.put_cell(ascii_glyphs[b], 1)
}

fn (mut e BuiltinVtEngine) put_utf8_glyph(s string) {
	runes := s.runes()
	if runes.len == 0 {
		return
	}
	w := rune_display_width(runes[0])
	if w == 0 {
		// Combining mark: attach to previous cell if available.
		prev_col := if e.pending_wrap { e.cols - 1 } else { e.cursor_col - 1 }
		if prev_col >= 0 && prev_col < e.cols && e.cursor_row >= 0 && e.cursor_row < e.rows {
			if e.alt_screen_on {
				cur := e.alt_grid[e.cursor_row][prev_col]
				if cur.ch.len < 32 {
					e.alt_grid[e.cursor_row][prev_col] = TerminalCell{
						...cur
						ch: cur.ch + s
					}
					e.mark_dirty(e.cursor_row)
				}
			} else {
				cur := e.grid[e.cursor_row][prev_col]
				if cur.ch.len < 32 {
					e.grid[e.cursor_row][prev_col] = TerminalCell{
						...cur
						ch: cur.ch + s
					}
					e.mark_dirty(e.cursor_row)
				}
			}
		}
		return
	}
	e.put_cell(s, w)
}

fn (mut e BuiltinVtEngine) put_cell(ch string, width u8) {
	w := if width == 2 && e.cols >= 2 { u8(2) } else { u8(1) }
	if e.pending_wrap {
		if e.auto_wrap {
			e.cursor_col = 0
			e.line_feed()
		}
		e.pending_wrap = false
	}
	if w == 2 && e.cursor_col >= e.cols - 1 {
		if e.auto_wrap {
			e.cursor_col = 0
			e.line_feed()
		} else {
			return
		}
	}
	cell := TerminalCell{
		ch:            ch
		width:         w
		fg:            e.style.fg
		bg:            e.style.bg
		bold:          e.style.bold
		faint:         e.style.faint
		italic:        e.style.italic
		underline:     e.style.underline
		blink:         e.style.blink
		inverse:       e.style.inverse
		invisible:     e.style.invisible
		strikethrough: e.style.strikethrough
		overline:      e.style.overline
	}
	if e.alt_screen_on {
		e.alt_grid[e.cursor_row][e.cursor_col] = cell
		if w == 2 && e.cursor_col + 1 < e.cols {
			e.alt_grid[e.cursor_row][e.cursor_col + 1] = TerminalCell{
				ch:    ''
				width: 0
				fg:    e.style.fg
				bg:    e.style.bg
			}
		}
	} else {
		e.grid[e.cursor_row][e.cursor_col] = cell
		if w == 2 && e.cursor_col + 1 < e.cols {
			e.grid[e.cursor_row][e.cursor_col + 1] = TerminalCell{
				ch:    ''
				width: 0
				fg:    e.style.fg
				bg:    e.style.bg
			}
		}
	}
	e.mark_dirty(e.cursor_row)
	if e.cursor_col + int(w) >= e.cols {
		e.cursor_col = e.cols - 1
		e.pending_wrap = true
	} else {
		e.cursor_col += int(w)
	}
}

fn (mut e BuiltinVtEngine) line_feed() {
	e.pending_wrap = false
	if e.cursor_row == e.scroll_bottom {
		e.scroll_up(1)
	} else if e.cursor_row < e.rows - 1 {
		e.cursor_row++
	}
}

fn (mut e BuiltinVtEngine) reverse_index() {
	e.pending_wrap = false
	if e.cursor_row == e.scroll_top {
		e.scroll_down(1)
	} else if e.cursor_row > 0 {
		e.cursor_row--
	}
}

fn (mut e BuiltinVtEngine) push_scrollback(row []TerminalCell) {
	if e.max_scrollback <= 0 || e.alt_screen_on {
		return
	}
	e.scrollback << row_to_plain_text(row)
	if e.scrollback.len > e.max_scrollback {
		excess := e.scrollback.len - e.max_scrollback
		e.scrollback = e.scrollback[excess..].clone()
	}
}

fn (mut e BuiltinVtEngine) scroll_up(count int) {
	top := clamp_int(e.scroll_top, 0, e.rows - 1)
	bottom := clamp_int(e.scroll_bottom, top, e.rows - 1)
	n := clamp_int(count, 1, bottom - top + 1)
	for _ in 0 .. n {
		if top == 0 && bottom == e.rows - 1 && !e.alt_screen_on {
			e.push_scrollback(e.grid[0])
		}
		if e.alt_screen_on {
			for r in top .. bottom {
				e.alt_grid[r] = e.alt_grid[r + 1]
			}
			e.alt_grid[bottom] = make_blank_row(e.cols)
		} else {
			for r in top .. bottom {
				e.grid[r] = e.grid[r + 1]
			}
			e.grid[bottom] = make_blank_row(e.cols)
		}
	}
	for r in top .. bottom + 1 {
		e.mark_dirty(r)
	}
}

fn (mut e BuiltinVtEngine) scroll_down(count int) {
	top := clamp_int(e.scroll_top, 0, e.rows - 1)
	bottom := clamp_int(e.scroll_bottom, top, e.rows - 1)
	n := clamp_int(count, 1, bottom - top + 1)
	for _ in 0 .. n {
		if e.alt_screen_on {
			for r := bottom; r > top; r-- {
				e.alt_grid[r] = e.alt_grid[r - 1]
			}
			e.alt_grid[top] = make_blank_row(e.cols)
		} else {
			for r := bottom; r > top; r-- {
				e.grid[r] = e.grid[r - 1]
			}
			e.grid[top] = make_blank_row(e.cols)
		}
	}
	for r in top .. bottom + 1 {
		e.mark_dirty(r)
	}
}

fn parse_csi_params(buf []u8) ([]u16, []u8) {
	if buf.len == 0 {
		return []u16{}, []u8{}
	}
	mut params := []u16{}
	mut seps := []u8{}
	mut cur := u32(0)
	for b in buf {
		if b >= `0` && b <= `9` {
			cur = cur * 10 + u32(b - `0`)
			if cur > 65535 {
				cur = 65535
			}
		} else if b == `;` || b == `:` {
			if params.len < max_csi_params_len {
				params << u16(cur)
				seps << b
			}
			cur = 0
		}
	}
	if params.len < max_csi_params_len {
		params << u16(cur)
		seps << `;`
	}
	return params, seps
}

fn csi_param_or(params []u16, idx int, def int) int {
	if idx >= params.len || params[idx] == 0 {
		return def
	}
	return int(params[idx])
}

fn (mut e BuiltinVtEngine) dispatch_csi(final_byte u8) {
	params, seps := parse_csi_params(e.csi_buf)
	if e.csi_private == `?` {
		e.dispatch_dec_private_mode(params, final_byte)
		return
	}
	if e.csi_private != 0 {
		return
	}
	match final_byte {
		`A` {
			n := csi_param_or(params, 0, 1)
			e.cursor_row = clamp_int(e.cursor_row - n, 0, e.rows - 1)
			e.pending_wrap = false
		}
		`B` {
			n := csi_param_or(params, 0, 1)
			e.cursor_row = clamp_int(e.cursor_row + n, 0, e.rows - 1)
			e.pending_wrap = false
		}
		`C` {
			n := csi_param_or(params, 0, 1)
			e.cursor_col = clamp_int(e.cursor_col + n, 0, e.cols - 1)
			e.pending_wrap = false
		}
		`D` {
			n := csi_param_or(params, 0, 1)
			e.cursor_col = clamp_int(e.cursor_col - n, 0, e.cols - 1)
			e.pending_wrap = false
		}
		`E` {
			n := csi_param_or(params, 0, 1)
			e.cursor_row = clamp_int(e.cursor_row + n, 0, e.rows - 1)
			e.cursor_col = 0
			e.pending_wrap = false
		}
		`F` {
			n := csi_param_or(params, 0, 1)
			e.cursor_row = clamp_int(e.cursor_row - n, 0, e.rows - 1)
			e.cursor_col = 0
			e.pending_wrap = false
		}
		`G`, `\`` {
			col := csi_param_or(params, 0, 1) - 1
			e.cursor_col = clamp_int(col, 0, e.cols - 1)
			e.pending_wrap = false
		}
		`d` {
			row := csi_param_or(params, 0, 1) - 1
			e.cursor_row = clamp_int(row, 0, e.rows - 1)
			e.pending_wrap = false
		}
		`H`, `f` {
			row := csi_param_or(params, 0, 1) - 1
			col := csi_param_or(params, 1, 1) - 1
			e.cursor_row = clamp_int(row, 0, e.rows - 1)
			e.cursor_col = clamp_int(col, 0, e.cols - 1)
			e.pending_wrap = false
		}
		`J` {
			mode := if params.len > 0 { int(params[0]) } else { 0 }
			e.erase_display(mode)
		}
		`K` {
			mode := if params.len > 0 { int(params[0]) } else { 0 }
			e.erase_line(mode)
		}
		`X` {
			n := csi_param_or(params, 0, 1)
			end := clamp_int(e.cursor_col + n, 0, e.cols)
			for c in e.cursor_col .. end {
				if e.alt_screen_on {
					e.alt_grid[e.cursor_row][c] = TerminalCell{}
				} else {
					e.grid[e.cursor_row][c] = TerminalCell{}
				}
			}
			e.mark_dirty(e.cursor_row)
		}
		`L` {
			n := csi_param_or(params, 0, 1)
			old_top := e.scroll_top
			if e.cursor_row >= e.scroll_top && e.cursor_row <= e.scroll_bottom {
				e.scroll_top = e.cursor_row
				e.scroll_down(n)
				e.scroll_top = old_top
			}
		}
		`M` {
			n := csi_param_or(params, 0, 1)
			old_top := e.scroll_top
			if e.cursor_row >= e.scroll_top && e.cursor_row <= e.scroll_bottom {
				e.scroll_top = e.cursor_row
				e.scroll_up(n)
				e.scroll_top = old_top
			}
		}
		`@` {
			n := clamp_int(csi_param_or(params, 0, 1), 1, e.cols - e.cursor_col)
			for c := e.cols - 1; c >= e.cursor_col + n; c-- {
				if e.alt_screen_on {
					e.alt_grid[e.cursor_row][c] = e.alt_grid[e.cursor_row][c - n]
				} else {
					e.grid[e.cursor_row][c] = e.grid[e.cursor_row][c - n]
				}
			}
			for c in e.cursor_col .. clamp_int(e.cursor_col + n, 0, e.cols) {
				if e.alt_screen_on {
					e.alt_grid[e.cursor_row][c] = TerminalCell{}
				} else {
					e.grid[e.cursor_row][c] = TerminalCell{}
				}
			}
			e.mark_dirty(e.cursor_row)
		}
		`P` {
			n := clamp_int(csi_param_or(params, 0, 1), 1, e.cols - e.cursor_col)
			for c := e.cursor_col; c < e.cols - n; c++ {
				if e.alt_screen_on {
					e.alt_grid[e.cursor_row][c] = e.alt_grid[e.cursor_row][c + n]
				} else {
					e.grid[e.cursor_row][c] = e.grid[e.cursor_row][c + n]
				}
			}
			for c := e.cols - n; c < e.cols; c++ {
				if e.alt_screen_on {
					e.alt_grid[e.cursor_row][c] = TerminalCell{}
				} else {
					e.grid[e.cursor_row][c] = TerminalCell{}
				}
			}
			e.mark_dirty(e.cursor_row)
		}
		`S` {
			e.scroll_up(csi_param_or(params, 0, 1))
		}
		`T` {
			e.scroll_down(csi_param_or(params, 0, 1))
		}
		`r` {
			top := csi_param_or(params, 0, 1) - 1
			bottom := csi_param_or(params, 1, e.rows) - 1
			if top >= 0 && bottom < e.rows && top < bottom {
				e.scroll_top = top
				e.scroll_bottom = bottom
			} else {
				e.scroll_top = 0
				e.scroll_bottom = e.rows - 1
			}
			e.cursor_row = 0
			e.cursor_col = 0
			e.pending_wrap = false
		}
		`s` {
			e.saved_row = e.cursor_row
			e.saved_col = e.cursor_col
		}
		`u` {
			e.cursor_row = clamp_int(e.saved_row, 0, e.rows - 1)
			e.cursor_col = clamp_int(e.saved_col, 0, e.cols - 1)
			e.pending_wrap = false
		}
		`m` {
			e.apply_sgr(params, seps)
		}
		else {}
	}
}

fn (mut e BuiltinVtEngine) dispatch_dec_private_mode(params []u16, final_byte u8) {
	enable := final_byte == `h`
	if !enable && final_byte != `l` {
		return
	}
	for p in params {
		match p {
			1 {
				e.app_cursor_keys = enable
			}
			7 {
				e.auto_wrap = enable
			}
			25 {
				e.cursor_visible = enable
			}
			47, 1047 {
				if enable && !e.alt_screen_on {
					e.alt_screen_on = true
					e.alt_grid = make_blank_grid(e.cols, e.rows)
					e.mark_all_dirty()
				} else if !enable && e.alt_screen_on {
					e.alt_screen_on = false
					e.mark_all_dirty()
				}
			}
			1049 {
				if enable && !e.alt_screen_on {
					e.main_saved_row = e.cursor_row
					e.main_saved_col = e.cursor_col
					e.alt_screen_on = true
					e.alt_grid = make_blank_grid(e.cols, e.rows)
					e.cursor_row = 0
					e.cursor_col = 0
					e.pending_wrap = false
					e.mark_all_dirty()
				} else if !enable && e.alt_screen_on {
					e.alt_screen_on = false
					e.cursor_row = clamp_int(e.main_saved_row, 0, e.rows - 1)
					e.cursor_col = clamp_int(e.main_saved_col, 0, e.cols - 1)
					e.pending_wrap = false
					e.mark_all_dirty()
				}
			}
			2004 {
				e.bracketed_paste = enable
			}
			else {}
		}
	}
}

fn (mut e BuiltinVtEngine) erase_display(mode int) {
	match mode {
		0 {
			e.erase_line(0)
			for r in e.cursor_row + 1 .. e.rows {
				if e.alt_screen_on {
					e.alt_grid[r] = make_blank_row(e.cols)
				} else {
					e.grid[r] = make_blank_row(e.cols)
				}
				e.mark_dirty(r)
			}
		}
		1 {
			for r in 0 .. e.cursor_row {
				if e.alt_screen_on {
					e.alt_grid[r] = make_blank_row(e.cols)
				} else {
					e.grid[r] = make_blank_row(e.cols)
				}
				e.mark_dirty(r)
			}
			e.erase_line(1)
		}
		2 {
			if e.alt_screen_on {
				e.alt_grid = make_blank_grid(e.cols, e.rows)
			} else {
				e.grid = make_blank_grid(e.cols, e.rows)
			}
			e.mark_all_dirty()
		}
		3 {
			if !e.alt_screen_on {
				e.scrollback.clear()
				e.grid = make_blank_grid(e.cols, e.rows)
			} else {
				e.alt_grid = make_blank_grid(e.cols, e.rows)
			}
			e.mark_all_dirty()
		}
		else {}
	}
}

fn (mut e BuiltinVtEngine) erase_line(mode int) {
	match mode {
		0 {
			for c in e.cursor_col .. e.cols {
				if e.alt_screen_on {
					e.alt_grid[e.cursor_row][c] = TerminalCell{}
				} else {
					e.grid[e.cursor_row][c] = TerminalCell{}
				}
			}
		}
		1 {
			for c in 0 .. clamp_int(e.cursor_col + 1, 0, e.cols) {
				if e.alt_screen_on {
					e.alt_grid[e.cursor_row][c] = TerminalCell{}
				} else {
					e.grid[e.cursor_row][c] = TerminalCell{}
				}
			}
		}
		2 {
			if e.alt_screen_on {
				e.alt_grid[e.cursor_row] = make_blank_row(e.cols)
			} else {
				e.grid[e.cursor_row] = make_blank_row(e.cols)
			}
		}
		else {}
	}
	e.mark_dirty(e.cursor_row)
}

fn (mut e BuiltinVtEngine) apply_sgr(params []u16, seps []u8) {
	if params.len == 0 {
		e.style = TerminalStyle{}
		return
	}
	if hook := e.hooks.apply_sgr {
		if hook(params, seps, mut e.style) {
			return
		}
	}
	mut i := 0
	for i < params.len {
		p := params[i]
		match p {
			0 {
				e.style = TerminalStyle{}
			}
			1 {
				e.style = TerminalStyle{
					...e.style
					bold: true
				}
			}
			2 {
				e.style = TerminalStyle{
					...e.style
					faint: true
				}
			}
			3 {
				e.style = TerminalStyle{
					...e.style
					italic: true
				}
			}
			4 {
				mut ul := u8(1)
				if i < seps.len && seps[i] == `:` && i + 1 < params.len {
					i++
					ul = u8(clamp_int(int(params[i]), 0, 5))
				}
				e.style = TerminalStyle{
					...e.style
					underline: ul
				}
			}
			5, 6 {
				e.style = TerminalStyle{
					...e.style
					blink: true
				}
			}
			7 {
				e.style = TerminalStyle{
					...e.style
					inverse: true
				}
			}
			8 {
				e.style = TerminalStyle{
					...e.style
					invisible: true
				}
			}
			9 {
				e.style = TerminalStyle{
					...e.style
					strikethrough: true
				}
			}
			21 {
				e.style = TerminalStyle{
					...e.style
					underline: 2
				}
			}
			22 {
				e.style = TerminalStyle{
					...e.style
					bold:  false
					faint: false
				}
			}
			23 {
				e.style = TerminalStyle{
					...e.style
					italic: false
				}
			}
			24 {
				e.style = TerminalStyle{
					...e.style
					underline: 0
				}
			}
			25 {
				e.style = TerminalStyle{
					...e.style
					blink: false
				}
			}
			27 {
				e.style = TerminalStyle{
					...e.style
					inverse: false
				}
			}
			28 {
				e.style = TerminalStyle{
					...e.style
					invisible: false
				}
			}
			29 {
				e.style = TerminalStyle{
					...e.style
					strikethrough: false
				}
			}
			30...37 {
				e.style = TerminalStyle{
					...e.style
					fg: TerminalColor{
						kind:  'palette'
						index: u8(p - 30)
					}
				}
			}
			38 {
				color, consumed := parse_extended_sgr_color(params, seps, i)
				if consumed > 0 {
					e.style = TerminalStyle{
						...e.style
						fg: color
					}
					i += consumed
				}
			}
			39 {
				e.style = TerminalStyle{
					...e.style
					fg: TerminalColor{}
				}
			}
			40...47 {
				e.style = TerminalStyle{
					...e.style
					bg: TerminalColor{
						kind:  'palette'
						index: u8(p - 40)
					}
				}
			}
			48 {
				color, consumed := parse_extended_sgr_color(params, seps, i)
				if consumed > 0 {
					e.style = TerminalStyle{
						...e.style
						bg: color
					}
					i += consumed
				}
			}
			49 {
				e.style = TerminalStyle{
					...e.style
					bg: TerminalColor{}
				}
			}
			53 {
				e.style = TerminalStyle{
					...e.style
					overline: true
				}
			}
			55 {
				e.style = TerminalStyle{
					...e.style
					overline: false
				}
			}
			90...97 {
				e.style = TerminalStyle{
					...e.style
					fg: TerminalColor{
						kind:  'palette'
						index: u8(8 + (p - 90))
					}
				}
			}
			100...107 {
				e.style = TerminalStyle{
					...e.style
					bg: TerminalColor{
						kind:  'palette'
						index: u8(8 + (p - 100))
					}
				}
			}
			else {}
		}
		i++
	}
}

fn parse_extended_sgr_color(params []u16, seps []u8, idx int) (TerminalColor, int) {
	if idx + 1 >= params.len {
		return TerminalColor{}, 0
	}
	mode := params[idx + 1]
	if mode == 5 && idx + 2 < params.len {
		return TerminalColor{
			kind:  'palette'
			index: u8(params[idx + 2] & 0xff)
		}, 2
	}
	if mode == 2 {
		// Handle ITU T.416 colon form `38:2::r:g:b` as well as `38;2;r;g;b`.
		if idx + 1 < seps.len && seps[idx] == `:` && seps[idx + 1] == `:` && idx + 5 < params.len {
			return TerminalColor{
				kind: 'rgb'
				r:    u8(params[idx + 3] & 0xff)
				g:    u8(params[idx + 4] & 0xff)
				b:    u8(params[idx + 5] & 0xff)
			}, 5
		}
		if idx + 4 < params.len {
			return TerminalColor{
				kind: 'rgb'
				r:    u8(params[idx + 2] & 0xff)
				g:    u8(params[idx + 3] & 0xff)
				b:    u8(params[idx + 4] & 0xff)
			}, 4
		}
	}
	return TerminalColor{}, 0
}

fn (mut e BuiltinVtEngine) dispatch_osc(terminator u8) {
	if e.osc_buf.len == 0 {
		return
	}
	if hook := e.hooks.parse_osc {
		if title := hook(e.osc_buf, terminator) {
			e.title_str = title
			return
		}
	}
	raw := e.osc_buf.bytestr()
	semi := raw.index_u8(`;`)
	if semi <= 0 {
		return
	}
	code := raw[..semi]
	val := raw[semi + 1..]
	match code {
		'0', '2' {
			e.title_str = val
		}
		'7' {
			if val.starts_with('file://') {
				rest := val.all_after('file://')
				slash := rest.index_u8(`/`)
				if slash >= 0 {
					e.cwd_str = decode_percent_path(rest[slash..])
				}
			}
		}
		else {}
	}
}

fn decode_percent_path(s string) string {
	mut out := strings.new_builder(s.len)
	mut i := 0
	for i < s.len {
		if s[i] == `%` && i + 2 < s.len {
			hi := hex_nibble(s[i + 1])
			lo := hex_nibble(s[i + 2])
			if hi >= 0 && lo >= 0 {
				out.write_u8(u8((hi << 4) | lo))
				i += 3
				continue
			}
		}
		out.write_u8(s[i])
		i++
	}
	return out.str()
}

fn hex_nibble(b u8) int {
	if b >= `0` && b <= `9` {
		return int(b - `0`)
	}
	if b >= `a` && b <= `f` {
		return int(b - `a` + 10)
	}
	if b >= `A` && b <= `F` {
		return int(b - `A` + 10)
	}
	return -1
}

// resize updates the terminal grid dimensions while preserving visible content.
pub fn (mut e BuiltinVtEngine) resize(cols int, rows int) {
	new_cols := clamp_cols(cols)
	new_rows := clamp_rows(rows)
	if new_cols == e.cols && new_rows == e.rows {
		return
	}
	e.grid = resize_grid(e.grid, new_cols, new_rows)
	e.alt_grid = resize_grid(e.alt_grid, new_cols, new_rows)
	e.cols = new_cols
	e.rows = new_rows
	e.scroll_top = 0
	e.scroll_bottom = new_rows - 1
	e.cursor_row = clamp_int(e.cursor_row, 0, new_rows - 1)
	e.cursor_col = clamp_int(e.cursor_col, 0, new_cols - 1)
	e.pending_wrap = false
	e.dirty = []bool{len: new_rows, init: true}
}

fn resize_grid(old [][]TerminalCell, new_cols int, new_rows int) [][]TerminalCell {
	mut next := make_blank_grid(new_cols, new_rows)
	copy_rows := if old.len < new_rows { old.len } else { new_rows }
	for r in 0 .. copy_rows {
		copy_cols := if old[r].len < new_cols { old[r].len } else { new_cols }
		for c in 0 .. copy_cols {
			next[r][c] = old[r][c]
		}
	}
	return next
}

// snapshot produces a structured `TerminalSnapshot` of the current VT state.
pub fn (mut e BuiltinVtEngine) snapshot(session_id string, opts SnapshotOptions) TerminalSnapshot {
	grid := e.active_grid()
	mut lines := []string{cap: e.rows}
	for r in 0 .. e.rows {
		lines << row_to_plain_text(grid[r])
	}
	dirty := e.dirty_rows()
	if opts.clear_dirty {
		e.clear_dirty()
	}
	mut cells := [][]TerminalCell{}
	if opts.include_cells {
		cells = [][]TerminalCell{cap: e.rows}
		for r in 0 .. e.rows {
			cells << grid[r].clone()
		}
	}
	sb_lines := if opts.scrollback_limit > 0 {
		e.scrollback_lines(opts.scrollback_offset, opts.scrollback_limit)
	} else {
		[]string{}
	}
	return TerminalSnapshot{
		session_id:       session_id
		cols:             e.cols
		rows:             e.rows
		cursor_row:       e.cursor_row
		cursor_col:       e.cursor_col
		cursor_visible:   e.cursor_visible
		title:            e.title_str
		cwd:              e.cwd_str
		alt_screen:       e.alt_screen_on
		bracketed_paste:  e.bracketed_paste
		app_cursor_keys:  e.app_cursor_keys
		scrollback_len:   e.scrollback.len
		dirty_rows:       dirty
		lines:            lines
		scrollback_lines: sb_lines
		cells:            cells
		bell_count:       e.bell_count
		selection:        e.selection
	}
}

// scrollback_lines returns a slice of retained scrollback lines starting at `offset`.
pub fn (e &BuiltinVtEngine) scrollback_lines(offset int, limit int) []string {
	if e.scrollback.len == 0 || limit <= 0 {
		return []string{}
	}
	start := clamp_int(offset, 0, e.scrollback.len)
	end := clamp_int(start + limit, start, e.scrollback.len)
	return e.scrollback[start..end].clone()
}

// dirty_rows returns the sorted row indices modified since the last `clear_dirty()`.
pub fn (e &BuiltinVtEngine) dirty_rows() []int {
	mut out := []int{}
	for i, d in e.dirty {
		if d {
			out << i
		}
	}
	return out
}

// clear_dirty resets all row dirty flags.
pub fn (mut e BuiltinVtEngine) clear_dirty() {
	for i in 0 .. e.dirty.len {
		e.dirty[i] = false
	}
}

// title returns the most recent OSC 0/2 window title.
pub fn (e &BuiltinVtEngine) title() string {
	return e.title_str
}

// cwd returns the most recent OSC 7 working directory reported by the shell.
pub fn (e &BuiltinVtEngine) cwd() string {
	return e.cwd_str
}

// alt_screen reports whether the alternate screen buffer (`?1049h`/`?47h`) is active.
pub fn (e &BuiltinVtEngine) alt_screen() bool {
	return e.alt_screen_on
}

// is_paste_safe checks whether `data` is safe to paste without injecting newlines
// or bracketed-paste end markers (`ESC [ 201 ~`), delegating to `libwitty-vt` when loaded.
pub fn (e &BuiltinVtEngine) is_paste_safe(data string) bool {
	if hook := e.hooks.paste_safe {
		return hook(data)
	}
	return builtin_paste_is_safe(data)
}

// engine_info returns backend metadata for this VT engine instance.
pub fn (e &BuiltinVtEngine) engine_info() EngineInfo {
	if e.hooks.backend_name != '' {
		return EngineInfo{
			backend:            e.hooks.backend_name
			abi_version:        e.hooks.abi_version
			witty_vt_available: true
			library_path:       e.hooks.library_path
			capabilities:       [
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
			]
			max_cols:           max_cols
			max_rows:           max_rows
			max_scrollback:     hard_max_scrollback
		}
	}
	return EngineInfo{
		backend:            'builtin-v'
		abi_version:        'builtin-1'
		witty_vt_available: false
		library_path:       ''
		capabilities:       [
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
		]
		max_cols:           max_cols
		max_rows:           max_rows
		max_scrollback:     hard_max_scrollback
	}
}

fn (e &BuiltinVtEngine) combined_lines() []string {
	grid := e.active_grid()
	mut all := []string{cap: e.scrollback.len + e.rows}
	all << e.scrollback
	for r in 0 .. e.rows {
		all << row_to_plain_text(grid[r])
	}
	return all
}

// search finds literal or regex matches across scrollback and active viewport rows.
pub fn (mut e BuiltinVtEngine) search(query string, opts SearchOptions) []SearchMatch {
	return search_lines(e.combined_lines(), query, opts)
}

// set_selection stores the active selection range on this engine.
pub fn (mut e BuiltinVtEngine) set_selection(sel SelectionRange) {
	mode := normalize_selection_mode(sel.mode)
	e.selection = SelectionRange{
		active:    sel.active && mode != 'none'
		start_row: sel.start_row
		start_col: sel.start_col
		end_row:   sel.end_row
		end_col:   sel.end_col
		mode:      mode
	}
}

// get_selection returns the current selection range.
pub fn (e &BuiltinVtEngine) get_selection() SelectionRange {
	return e.selection
}

// clear_selection clears any active selection range.
pub fn (mut e BuiltinVtEngine) clear_selection() {
	e.selection = SelectionRange{}
}

// selection_text extracts plain text covered by `sel` across scrollback and viewport rows.
pub fn (mut e BuiltinVtEngine) selection_text(sel SelectionRange) string {
	return extract_selection_text(e.combined_lines(), sel)
}

// memory_usage returns estimated resident/scrollback memory accounting for the built-in engine.
pub fn (e &BuiltinVtEngine) memory_usage() TerminalMemoryUsage {
	return estimate_builtin_memory_usage(e.cols, e.rows, e.scrollback)
}

// format_text formats the active viewport as `plain`, `vt` (plain fallback), or `html`.
pub fn (mut e BuiltinVtEngine) format_text(opts FormatOptions) string {
	grid := e.active_grid()
	mut lines := []string{cap: e.rows}
	for r in 0 .. e.rows {
		lines << row_to_plain_text(grid[r])
	}
	return format_lines_fallback(lines, opts)
}

// kitty_graphics_info reports unavailable graphics ABI metadata for `BuiltinVtEngine`.
pub fn (e &BuiltinVtEngine) kitty_graphics_info() KittyGraphicsInfo {
	return KittyGraphicsInfo{
		abi_available: false
	}
}

// drain_replies returns no buffered VT query replies on `BuiltinVtEngine`.
pub fn (mut e BuiltinVtEngine) drain_replies() []u8 {
	return []u8{}
}

// close releases any external native parser handles attached to the VT engine.
pub fn (mut e BuiltinVtEngine) close() {
	if close_fn := e.hooks.close_fn {
		close_fn()
		e.hooks.close_fn = none
		e.hooks.apply_sgr = none
		e.hooks.parse_osc = none
		e.hooks.paste_safe = none
	}
}

fn builtin_paste_is_safe(data string) bool {
	if data.contains('\n') || data.contains('\r') || data.contains('\x1b[201~') {
		return false
	}
	return true
}

fn row_to_plain_text(row []TerminalCell) string {
	mut b := strings.new_builder(row.len)
	for cell in row {
		if cell.width == 0 {
			continue
		}
		if cell.ch == '' {
			b.write_u8(` `)
		} else {
			b.write_string(cell.ch)
		}
	}
	return b.str().trim_right(' ')
}

fn clamp_int(v int, lo int, hi int) int {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

// rune_display_width estimates East Asian wide / combining / narrow column width.
fn rune_display_width(r rune) u8 {
	cp := u32(r)
	if cp == 0 {
		return 0
	}
	// Combining diacritical marks and variation selectors.
	if (cp >= 0x0300 && cp <= 0x036f) || (cp >= 0x1ab0 && cp <= 0x1aff)
		|| (cp >= 0x1dc0 && cp <= 0x1dff) || (cp >= 0x20d0 && cp <= 0x20ff)
		|| (cp >= 0xfe00 && cp <= 0xfe0f) || (cp >= 0xfe20 && cp <= 0xfe2f) {
		return 0
	}
	// CJK unified ideographs, Hangul, Katakana/Hiragana, Fullwidth forms, and common emoji blocks.
	if (cp >= 0x1100 && cp <= 0x115f) || (cp >= 0x2e80 && cp <= 0x303e)
		|| (cp >= 0x3041 && cp <= 0x33ff) || (cp >= 0x3400 && cp <= 0x4dbf)
		|| (cp >= 0x4e00 && cp <= 0x9fff) || (cp >= 0xac00 && cp <= 0xd7a3)
		|| (cp >= 0xf900 && cp <= 0xfaff) || (cp >= 0xfe10 && cp <= 0xfe19)
		|| (cp >= 0xfe30 && cp <= 0xfe6f) || (cp >= 0xff01 && cp <= 0xff60)
		|| (cp >= 0xffe0 && cp <= 0xffe6) || (cp >= 0x1f300 && cp <= 0x1faff)
		|| (cp >= 0x20000 && cp <= 0x2fffd) {
		return 2
	}
	return 1
}
