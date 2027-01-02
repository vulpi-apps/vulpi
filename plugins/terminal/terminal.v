// Module vulpi.plugins.terminal provides a first-party, capability-gated
// cross-platform PTY terminal session manager with a pluggable VT state engine
// (`libwitty-vt` C-ABI primary backend with automatic built-in pure-V fallback).
module terminal

import vulpi.plugins

// default_cols is the default terminal column width when unspecified.
pub const default_cols = 80

// default_rows is the default terminal row height when unspecified.
pub const default_rows = 24

// min_cols is the minimum valid terminal column count.
pub const min_cols = 2

// min_rows is the minimum valid terminal row count.
pub const min_rows = 1

// max_cols is the hard upper bound on terminal columns.
pub const max_cols = 512

// max_rows is the hard upper bound on terminal rows.
pub const max_rows = 256

// default_max_sessions is the default concurrent session limit per manager.
pub const default_max_sessions = 16

// hard_max_sessions is the absolute upper bound on concurrent sessions.
pub const hard_max_sessions = 64

// default_max_scrollback is the default scrollback line retention per session.
pub const default_max_scrollback = 1000

// hard_max_scrollback is the hard upper bound on scrollback lines per session.
pub const hard_max_scrollback = 20000

// default_max_write_bytes is the default cap on a single terminal write payload.
pub const default_max_write_bytes = 65536

// hard_max_write_bytes is the hard upper bound on a single write payload (1 MiB).
pub const hard_max_write_bytes = 1048576

// default_max_output_chunk_bytes bounds each streamed output event chunk (16 KiB).
pub const default_max_output_chunk_bytes = 16384

// default_max_pending_chunks bounds buffered output chunks per session for backpressure.
pub const default_max_pending_chunks = 256

// TerminalColorKind classifies how a terminal cell color is encoded.
pub enum TerminalColorKind {
	default_color
	palette
	rgb
}

// TerminalColor represents a foreground or background color on a terminal cell.
pub struct TerminalColor {
pub:
	kind  string = 'default'
	index u8
	r     u8
	g     u8
	b     u8
}

// TerminalStyle holds SGR visual styling attributes for a terminal cell.
pub struct TerminalStyle {
pub:
	fg            TerminalColor
	bg            TerminalColor
	bold          bool
	faint         bool
	italic        bool
	underline     u8
	blink         bool
	inverse       bool
	invisible     bool
	strikethrough bool
	overline      bool
}

// TerminalCell represents one character cell in the structured VT screen grid.
pub struct TerminalCell {
pub:
	ch            string = ' '
	width         u8     = 1
	fg            TerminalColor
	bg            TerminalColor
	bold          bool
	faint         bool
	italic        bool
	underline     u8
	blink         bool
	inverse       bool
	invisible     bool
	strikethrough bool
	overline      bool
}

// TerminalSnapshot captures the structured VT screen state of a terminal session.
pub struct TerminalSnapshot {
pub:
	session_id            string
	cols                  int
	rows                  int
	cursor_row            int
	cursor_col            int
	cursor_visible        bool
	title                 string
	cwd                   string
	alt_screen            bool
	bracketed_paste       bool
	app_cursor_keys       bool
	scrollback_len        int
	dirty_rows            []int
	lines                 []string
	scrollback_lines      []string
	cells                 [][]TerminalCell
	bell_count            u64
	kitty_image_count     u32
	kitty_placement_count u32
	selection             SelectionRange
}

// SearchOptions configures scrollback and viewport search matching.
pub struct SearchOptions {
pub:
	case_sensitive bool
	use_regex      bool
	wrap           bool
	max_matches    int = 256
}

// SearchMatch identifies a single text match across scrollback and active viewport rows.
pub struct SearchMatch {
pub:
	row       int
	start_col int
	end_col   int
	text      string
}

// SearchResult aggregates search matches and truncation metadata.
pub struct SearchResult {
pub:
	session_id    string
	query         string
	total_matches int
	truncated     bool
	matches       []SearchMatch
}

// SelectionRange describes an active or cleared terminal text selection.
pub struct SelectionRange {
pub:
	active    bool
	start_row int
	start_col int
	end_row   int
	end_col   int
	mode      string = 'none'
}

// TerminalMemoryUsage reports resident, scrollback, cold-page, and graphics memory accounting.
pub struct TerminalMemoryUsage {
pub:
	session_id               string
	backend                  string
	total_bytes              u64
	primary_bytes            u64
	primary_grid_bytes       u64
	primary_scrollback_bytes u64
	primary_cold_bytes       u64
	alternate_bytes          u64
	placement_bytes          u64
	page_count               u64
	cold_page_count          u64
	scrollback_rows          u64
	kitty_image_count        u32
	kitty_placement_count    u32
}

// FormatOptions configures screen formatting output (`plain`, `vt`, or `html`).
pub struct FormatOptions {
pub:
	format       string = 'plain'
	unwrap       bool
	trim         bool = true
	emit_style   bool
	emit_cursor  bool
	emit_palette bool
}

// KittyImageInfo describes metadata for a Kitty or Sixel graphics image stored by the VT engine.
pub struct KittyImageInfo {
pub:
	image_id       u32
	width          u32
	height         u32
	transmit_time  u64
	pixel_revision u64
	anonymous      bool
}

// KittyImagePlacement describes one rendered placement of a Kitty or Sixel graphics image.
pub struct KittyImagePlacement {
pub:
	image_id      u32
	x             int
	y             int
	z             int
	width         u32
	height        u32
	source_x      u32
	source_y      u32
	source_width  u32
	source_height u32
}

// KittyGraphicsInfo summarizes image metadata and placements exposed by the active VT backend.
pub struct KittyGraphicsInfo {
pub:
	session_id      string
	abi_available   bool
	image_count     int
	placement_count int
	images          []KittyImageInfo
	placements      []KittyImagePlacement
}

// EngineInfo describes the active VT engine backend, ABI version, and capabilities.
pub struct EngineInfo {
pub:
	backend                string
	abi_version            string
	library_version        string
	witty_vt_available     bool
	full_engine            bool
	has_search_abi         bool
	has_selection_abi      bool
	has_grid_ref_abi       bool
	has_kitty_graphics_abi bool
	has_render_lock_split  bool
	library_path           string
	capabilities           []string
	max_cols               int = max_cols
	max_rows               int = max_rows
	max_scrollback         int = hard_max_scrollback
}

// TerminalEventKind identifies the type of real-time terminal session event.
pub enum TerminalEventKind {
	output
	title
	exit
}

// TerminalEvent carries a real-time output, title, or exit event from a PTY session.
pub struct TerminalEvent {
pub:
	kind           TerminalEventKind
	session_id     string
	channel_id     string
	window         string
	chunk          []u8
	text           string
	seq            u64
	dropped_chunks u64
	title          string
	exit_code      int
	signal         int
}

// TerminalEventCallback receives real-time streaming events from a terminal session.
pub type TerminalEventCallback = fn (ev TerminalEvent)

// TerminalPolicy enforces deny-by-default security and resource caps for `TerminalManager`.
pub struct TerminalPolicy {
pub:
	// allowed_commands lists executable names or absolute paths permitted for spawn.
	// When empty and `allow_default_shells` is false, all spawns are denied.
	allowed_commands []string
	// allow_default_shells explicitly permits resolving standard login shells when
	// `allowed_commands` is empty. False by default (deny-by-default).
	allow_default_shells bool
	// allowed_cwd_roots restricts session working directories to resolved paths inside
	// at least one root. Empty allows the manager default or process working directory.
	allowed_cwd_roots []string
	// allow_env_keys optionally allowlists extra sensitive env variable names.
	allow_env_keys []string
	// max_sessions caps concurrent active terminal sessions (clamped to hard_max_sessions).
	max_sessions int = default_max_sessions
	// max_scrollback caps per-session scrollback lines (clamped to hard_max_scrollback).
	max_scrollback int = default_max_scrollback
	// max_write_bytes caps each write payload in bytes (clamped to hard_max_write_bytes).
	max_write_bytes int = default_max_write_bytes
	// max_output_chunk_bytes caps each streamed output chunk in bytes.
	max_output_chunk_bytes int = default_max_output_chunk_bytes
	// max_pending_chunks caps queued output events per session for backpressure.
	max_pending_chunks int = default_max_pending_chunks
	// prefer_witty_vt attempts to use `libwitty-vt` when installed before falling back to builtin-v.
	prefer_witty_vt bool = true
}

// SpawnOptions configures a newly spawned PTY terminal session.
pub struct SpawnOptions {
pub:
	session_id     string
	channel_id     string
	window         string = 'main'
	command        string
	args           []string
	cwd            string
	env            map[string]string
	cols           int    = default_cols
	rows           int    = default_rows
	max_scrollback int    = default_max_scrollback
	term           string = 'xterm-256color'
}

// SnapshotOptions configures structured VT snapshot extraction.
pub struct SnapshotOptions {
pub:
	include_cells     bool
	scrollback_offset int
	scrollback_limit  int
	clear_dirty       bool
}

// TerminalSessionInfo summarizes a managed terminal session for `terminal.list`.
pub struct TerminalSessionInfo {
pub:
	session_id     string
	channel_id     string
	window         string
	command        string
	cwd            string
	pid            int
	cols           int
	rows           int
	running        bool
	exited         bool
	exit_code      int
	signal         int
	title          string
	backend        string
	created_at_ms  i64
	dropped_chunks u64
}

// VtEngine defines the pluggable virtual terminal parser and state backend interface.
pub interface VtEngine {
	scrollback_lines(offset int, limit int) []string
	dirty_rows() []int
	title() string
	cwd() string
	alt_screen() bool
	is_paste_safe(data string) bool
	engine_info() EngineInfo
	get_selection() SelectionRange
	memory_usage() TerminalMemoryUsage
	kitty_graphics_info() KittyGraphicsInfo
mut:
	feed(data []u8)
	resize(cols int, rows int)
	snapshot(session_id string, opts SnapshotOptions) TerminalSnapshot
	clear_dirty()
	search(query string, opts SearchOptions) []SearchMatch
	set_selection(sel SelectionRange)
	clear_selection()
	selection_text(sel SelectionRange) string
	format_text(opts FormatOptions) string
	drain_replies() []u8
	close()
}

// new_vt_engine constructs the best available `VtEngine` implementation:
// `libwitty-vt` when `prefer_witty_vt` is true and the native library is installed,
// or the built-in pure-V `BuiltinVtEngine` otherwise.
pub fn new_vt_engine(cols int, rows int, max_scrollback int, prefer_witty_vt bool) VtEngine {
	c := clamp_cols(cols)
	r := clamp_rows(rows)
	sb := clamp_scrollback(max_scrollback)
	if prefer_witty_vt {
		if engine := new_witty_vt_engine(c, r, sb) {
			return engine
		}
	}
	return new_builtin_vt_engine(c, r, sb)
}

// active_engine_info probes and returns `EngineInfo` for the currently active
// VT backend without spawning a PTY session.
pub fn active_engine_info(prefer_witty_vt bool) EngineInfo {
	mut engine := new_vt_engine(default_cols, default_rows, 16, prefer_witty_vt)
	defer {
		engine.close()
	}
	return engine.engine_info()
}

// clamp_cols clamps column counts into `[min_cols, max_cols]`.
pub fn clamp_cols(cols int) int {
	if cols <= 0 {
		return default_cols
	}
	if cols < min_cols {
		return min_cols
	}
	if cols > max_cols {
		return max_cols
	}
	return cols
}

// clamp_rows clamps row counts into `[min_rows, max_rows]`.
pub fn clamp_rows(rows int) int {
	if rows <= 0 {
		return default_rows
	}
	if rows < min_rows {
		return min_rows
	}
	if rows > max_rows {
		return max_rows
	}
	return rows
}

// clamp_scrollback clamps scrollback capacity into `[0, hard_max_scrollback]`.
pub fn clamp_scrollback(limit int) int {
	if limit < 0 {
		return 0
	}
	if limit > hard_max_scrollback {
		return hard_max_scrollback
	}
	return limit
}

// manifest returns the capability manifest for `vulpi.plugins.terminal`.
pub fn manifest() plugins.Manifest {
	return plugins.Manifest{
		name:         'terminal'
		version:      '0.1.0'
		capabilities: [
			'terminal.spawn',
			'terminal.write',
			'terminal.resize',
			'terminal.snapshot',
			'terminal.kill',
			'terminal.list',
			'terminal.engine_info',
			'terminal.search',
			'terminal.selection',
			'terminal.memory_usage',
			'terminal.format',
			'terminal.kitty_graphics',
		]
		trusted:      true
		description:  'First-party cross-platform PTY terminal plugin with libwitty-vt and built-in V VT engine.'
	}
}
