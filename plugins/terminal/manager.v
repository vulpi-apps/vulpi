// Cross-platform PTY session lifecycle manager (`TerminalManager`) with
// deny-by-default command allowlisting, cwd containment, env sanitization,
// bounded backpressure streaming, and clean process-group teardown.
module terminal

import os
import sync
import time

const blocked_env_keys = [
	'LD_PRELOAD',
	'LD_LIBRARY_PATH',
	'LD_AUDIT',
	'DYLD_INSERT_LIBRARIES',
	'DYLD_LIBRARY_PATH',
	'DYLD_FRAMEWORK_PATH',
	'BASH_ENV',
	'ENV',
	'IFS',
	'PROMPT_COMMAND',
]

@[heap]
struct TerminalSession {
mut:
	id             string
	channel_id     string
	window         string
	command        string
	cwd            string
	cols           int
	rows           int
	created_at_ms  i64
	mu             &sync.Mutex = sync.new_mutex()
	proc           PtyProcess
	vt             VtEngine
	running        bool = true
	exited         bool
	exit_code      int
	exit_signal    int
	stop_flag      i32
	closed         bool
	seq            u64
	pending_chunks int
	dropped_chunks u64
	last_title     string
	reader_done    bool
	callback       ?TerminalEventCallback
	max_chunk      int = default_max_output_chunk_bytes
	max_pending    int = default_max_pending_chunks
}

// TerminalManager manages active PTY terminal sessions, security policy checks,
// VT state engines, streaming output/title/exit events, and teardown.
@[heap]
pub struct TerminalManager {
mut:
	mu       &sync.Mutex = sync.new_mutex()
	policy   TerminalPolicy
	sessions map[string]&TerminalSession
	next_seq u64
	shutdown bool
}

// new_terminal_manager creates a `TerminalManager` enforcing `policy` (deny-by-default).
pub fn new_terminal_manager(policy TerminalPolicy) &TerminalManager {
	return &TerminalManager{
		policy:   normalize_policy(policy)
		sessions: map[string]&TerminalSession{}
	}
}

fn normalize_policy(p TerminalPolicy) TerminalPolicy {
	max_sess := if p.max_sessions <= 0 {
		default_max_sessions
	} else if p.max_sessions > hard_max_sessions {
		hard_max_sessions
	} else {
		p.max_sessions
	}
	max_sb := if p.max_scrollback < 0 {
		0
	} else if p.max_scrollback == 0 {
		default_max_scrollback
	} else if p.max_scrollback > hard_max_scrollback {
		hard_max_scrollback
	} else {
		p.max_scrollback
	}
	max_wr := if p.max_write_bytes <= 0 {
		default_max_write_bytes
	} else if p.max_write_bytes > hard_max_write_bytes {
		hard_max_write_bytes
	} else {
		p.max_write_bytes
	}
	max_chunk := if p.max_output_chunk_bytes <= 0 {
		default_max_output_chunk_bytes
	} else if p.max_output_chunk_bytes > 262144 {
		262144
	} else {
		p.max_output_chunk_bytes
	}
	max_pend := if p.max_pending_chunks <= 0 {
		default_max_pending_chunks
	} else if p.max_pending_chunks > 4096 {
		4096
	} else {
		p.max_pending_chunks
	}
	return TerminalPolicy{
		allowed_commands:       p.allowed_commands.clone()
		allow_default_shells:   p.allow_default_shells
		allowed_cwd_roots:      p.allowed_cwd_roots.clone()
		allow_env_keys:         p.allow_env_keys.clone()
		max_sessions:           max_sess
		max_scrollback:         max_sb
		max_write_bytes:        max_wr
		max_output_chunk_bytes: max_chunk
		max_pending_chunks:     max_pend
		prefer_witty_vt:        p.prefer_witty_vt
	}
}

// set_policy replaces the active `TerminalPolicy` on `m`.
pub fn (mut m TerminalManager) set_policy(policy TerminalPolicy) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.policy = normalize_policy(policy)
}

// policy returns a copy of the active `TerminalPolicy` on `m`.
pub fn (mut m TerminalManager) policy() TerminalPolicy {
	m.mu.lock()
	defer { m.mu.unlock() }
	return m.policy
}

// engine_info returns backend metadata (`libwitty-vt` vs `builtin-v`), ABI version,
// and capabilities for this manager's configured VT engine preference.
pub fn (mut m TerminalManager) engine_info() EngineInfo {
	m.mu.lock()
	prefer := m.policy.prefer_witty_vt
	m.mu.unlock()
	return active_engine_info(prefer)
}

// spawn validates command allowlist, arguments, working directory scope, and resource
// limits, launches a real PTY child process, attaches a `VtEngine`, and starts the
// bounded streaming reader thread.
pub fn (mut m TerminalManager) spawn(opts SpawnOptions, on_event ?TerminalEventCallback) !TerminalSessionInfo {
	if !pty_platform_supported() {
		return error('vulpi.plugins.terminal: interactive PTY spawning is unsupported on this platform')
	}

	m.mu.lock()
	if m.shutdown {
		m.mu.unlock()
		return error('vulpi.plugins.terminal: manager has been shut down')
	}
	policy := m.policy
	mut active_count := 0
	for _, s in m.sessions {
		s.mu.lock()
		if s.running {
			active_count++
		}
		s.mu.unlock()
	}
	if active_count >= policy.max_sessions {
		m.mu.unlock()
		return error('vulpi.plugins.terminal: max concurrent sessions reached (${policy.max_sessions})')
	}
	m.next_seq++
	seq := m.next_seq
	m.mu.unlock()

	cols := validate_cols(opts.cols)!
	rows := validate_rows(opts.rows)!
	sb := if opts.max_scrollback > 0 {
		if opts.max_scrollback > policy.max_scrollback {
			policy.max_scrollback
		} else {
			opts.max_scrollback
		}
	} else {
		policy.max_scrollback
	}

	exec_path := resolve_allowed_command(opts.command, policy)!
	validate_args(opts.args)!
	cwd := resolve_allowed_cwd(opts.cwd, policy)!
	env_list := build_sanitized_env(opts.env, opts.term, policy)!

	sess_id := if opts.session_id.trim_space() != '' {
		validate_session_id(opts.session_id.trim_space())!
	} else {
		'term-${seq}'
	}

	m.mu.lock()
	if sess_id in m.sessions {
		m.mu.unlock()
		return error('vulpi.plugins.terminal: session "${sess_id}" already exists')
	}
	m.mu.unlock()

	proc := pty_spawn(PtySpawnConfig{
		executable:  exec_path
		args:        opts.args
		env:         env_list
		working_dir: cwd
		cols:        cols
		rows:        rows
	})!

	mut vt := new_vt_engine(cols, rows, sb, policy.prefer_witty_vt)
	now_ms := time.now().unix_milli()
	window := if opts.window.trim_space() != '' { opts.window.trim_space() } else { 'main' }

	mut sess := &TerminalSession{
		id:            sess_id
		channel_id:    opts.channel_id.trim_space()
		window:        window
		command:       exec_path
		cwd:           cwd
		cols:          cols
		rows:          rows
		created_at_ms: now_ms
		proc:          proc
		vt:            vt
		running:       true
		callback:      on_event
		max_chunk:     policy.max_output_chunk_bytes
		max_pending:   policy.max_pending_chunks
	}

	m.mu.lock()
	if m.shutdown || sess_id in m.sessions {
		m.mu.unlock()
		mut p := proc
		pty_signal(&p, 9) or {}
		_ = pty_wait(&p, true)
		pty_close(mut p)
		vt.close()
		return error('vulpi.plugins.terminal: session registration aborted')
	}
	m.sessions[sess_id] = sess
	m.mu.unlock()

	info := session_info_snapshot(sess)
	spawn terminal_reader_loop(sess)
	return info
}

// write writes raw bytes to the PTY stdin of session `session_id`, enforcing window
// ownership and `max_write_bytes`.
pub fn (mut m TerminalManager) write(session_id string, window string, data []u8) !int {
	m.mu.lock()
	max_wr := m.policy.max_write_bytes
	m.mu.unlock()
	if data.len > max_wr {
		return error('vulpi.plugins.terminal: write payload (${data.len} bytes) exceeds limit (${max_wr} bytes)')
	}
	mut sess := m.get_owned_session(session_id, window)!
	sess.mu.lock()
	if !sess.running || sess.closed {
		sess.mu.unlock()
		return error('vulpi.plugins.terminal: session "${session_id}" is not running')
	}
	proc := sess.proc
	sess.mu.unlock()
	return pty_write(&proc, data)
}

// resize updates both the native PTY window size (`TIOCSWINSZ` / ConPTY) and the
// structured VT grid dimensions for `session_id`.
pub fn (mut m TerminalManager) resize(session_id string, window string, cols int, rows int) ! {
	c := validate_cols(cols)!
	r := validate_rows(rows)!
	mut sess := m.get_owned_session(session_id, window)!
	sess.mu.lock()
	defer { sess.mu.unlock() }
	if sess.closed {
		return error('vulpi.plugins.terminal: session "${session_id}" is closed')
	}
	if sess.running {
		pty_resize(&sess.proc, c, r)!
	}
	sess.cols = c
	sess.rows = r
	sess.vt.resize(c, r)
}

// snapshot returns a structured `TerminalSnapshot` for `session_id`.
pub fn (mut m TerminalManager) snapshot(session_id string, window string, opts SnapshotOptions) !TerminalSnapshot {
	mut sess := m.get_owned_session(session_id, window)!
	sess.mu.lock()
	defer { sess.mu.unlock() }
	if sess.closed {
		return error('vulpi.plugins.terminal: session "${session_id}" is closed')
	}
	return sess.vt.snapshot(sess.id, opts)
}

// scrollback_lines returns retained scrollback lines from `session_id`.
pub fn (mut m TerminalManager) scrollback_lines(session_id string, window string, offset int, limit int) ![]string {
	mut sess := m.get_owned_session(session_id, window)!
	sess.mu.lock()
	defer { sess.mu.unlock() }
	if sess.closed {
		return error('vulpi.plugins.terminal: session "${session_id}" is closed')
	}
	return sess.vt.scrollback_lines(offset, limit)
}

// search finds literal or regex matches across scrollback and active viewport rows.
pub fn (mut m TerminalManager) search(session_id string, window string, query string, opts SearchOptions) !SearchResult {
	mut sess := m.get_owned_session(session_id, window)!
	sess.mu.lock()
	defer { sess.mu.unlock() }
	if sess.closed {
		return error('vulpi.plugins.terminal: session "${session_id}" is closed')
	}
	cap_limit := clamp_search_max_matches(opts.max_matches)
	probe_opts := SearchOptions{
		...opts
		max_matches: if cap_limit < hard_max_search_matches {
			cap_limit + 1
		} else {
			hard_max_search_matches
		}
	}
	mut matches := sess.vt.search(query, probe_opts)
	truncated := matches.len > cap_limit
	if truncated {
		matches = matches[..cap_limit].clone()
	}
	return SearchResult{
		session_id:    sess.id
		query:         query
		total_matches: matches.len
		truncated:     truncated
		matches:       matches
	}
}

// selection_get returns the active selection range and extracted text for `session_id`.
pub fn (mut m TerminalManager) selection_get(session_id string, window string) !(SelectionRange, string) {
	mut sess := m.get_owned_session(session_id, window)!
	sess.mu.lock()
	defer { sess.mu.unlock() }
	if sess.closed {
		return error('vulpi.plugins.terminal: session "${session_id}" is closed')
	}
	sel := sess.vt.get_selection()
	text := if sel.active { sess.vt.selection_text(sel) } else { '' }
	return sel, text
}

// selection_set sets the selection range on `session_id` and returns the normalized range and text.
pub fn (mut m TerminalManager) selection_set(session_id string, window string, sel SelectionRange) !(SelectionRange, string) {
	mut sess := m.get_owned_session(session_id, window)!
	sess.mu.lock()
	defer { sess.mu.unlock() }
	if sess.closed {
		return error('vulpi.plugins.terminal: session "${session_id}" is closed')
	}
	sess.vt.set_selection(sel)
	norm := sess.vt.get_selection()
	text := if norm.active { sess.vt.selection_text(norm) } else { '' }
	return norm, text
}

// selection_clear clears any active selection on `session_id`.
pub fn (mut m TerminalManager) selection_clear(session_id string, window string) !SelectionRange {
	mut sess := m.get_owned_session(session_id, window)!
	sess.mu.lock()
	defer { sess.mu.unlock() }
	if sess.closed {
		return error('vulpi.plugins.terminal: session "${session_id}" is closed')
	}
	sess.vt.clear_selection()
	return sess.vt.get_selection()
}

// memory_usage reports resident, scrollback, cold-page, and graphics memory accounting for `session_id`.
pub fn (mut m TerminalManager) memory_usage(session_id string, window string) !TerminalMemoryUsage {
	mut sess := m.get_owned_session(session_id, window)!
	sess.mu.lock()
	defer { sess.mu.unlock() }
	if sess.closed {
		return error('vulpi.plugins.terminal: session "${session_id}" is closed')
	}
	usage := sess.vt.memory_usage()
	return TerminalMemoryUsage{
		...usage
		session_id: sess.id
	}
}

// format formats the active viewport of `session_id` as `plain`, `vt`, or `html`.
pub fn (mut m TerminalManager) format(session_id string, window string, opts FormatOptions) !(string, string) {
	mut sess := m.get_owned_session(session_id, window)!
	sess.mu.lock()
	defer { sess.mu.unlock() }
	if sess.closed {
		return error('vulpi.plugins.terminal: session "${session_id}" is closed')
	}
	norm := format_kind_normalize(opts.format)
	content := sess.vt.format_text(FormatOptions{
		...opts
		format: norm
	})
	return norm, content
}

// kitty_graphics returns Kitty/Sixel image metadata and placements for `session_id`.
pub fn (mut m TerminalManager) kitty_graphics(session_id string, window string) !KittyGraphicsInfo {
	mut sess := m.get_owned_session(session_id, window)!
	sess.mu.lock()
	defer { sess.mu.unlock() }
	if sess.closed {
		return error('vulpi.plugins.terminal: session "${session_id}" is closed')
	}
	info := sess.vt.kitty_graphics_info()
	return KittyGraphicsInfo{
		...info
		session_id: sess.id
	}
}

// signal sends a named signal (`SIGINT`, `SIGTERM`, `SIGKILL`, `SIGHUP`, `SIGQUIT`)
// to the process group of `session_id`.
pub fn (mut m TerminalManager) signal(session_id string, window string, sig_name string) ! {
	sig := pty_signal_number(sig_name)!
	mut sess := m.get_owned_session(session_id, window)!
	sess.mu.lock()
	if !sess.running || sess.closed {
		sess.mu.unlock()
		return error('vulpi.plugins.terminal: session "${session_id}" is not running')
	}
	proc := sess.proc
	sess.mu.unlock()
	pty_signal(&proc, sig)!
}

// kill terminates the process group of `session_id` (optionally with a specific signal)
// and, when `close_session` is true, waits for teardown and removes the session.
pub fn (mut m TerminalManager) kill(session_id string, window string, sig_name string, close_session bool) !bool {
	sig := pty_signal_number(sig_name)!
	mut sess := m.get_owned_session(session_id, window)!
	sess.mu.lock()
	was_running := sess.running
	proc := sess.proc
	sess.mu.unlock()

	if was_running {
		pty_signal(&proc, sig) or {}
	}
	if close_session {
		m.close(session_id, window)!
	}
	return true
}

// close cleanly terminates and reaps the PTY child process group, waits for the
// reader thread to stop, releases the `VtEngine`, and removes `session_id`.
pub fn (mut m TerminalManager) close(session_id string, window string) ! {
	mut sess := m.get_owned_session(session_id, window)!
	m.mu.lock()
	m.sessions.delete(session_id)
	m.mu.unlock()
	teardown_session(mut sess)
}

// list returns summary metadata for all sessions owned by `window` (or all sessions
// when `window` is empty).
pub fn (mut m TerminalManager) list(window string) []TerminalSessionInfo {
	m.mu.lock()
	mut list := []&TerminalSession{}
	for _, s in m.sessions {
		if window == '' || s.window == window {
			list << s
		}
	}
	m.mu.unlock()
	mut out := []TerminalSessionInfo{cap: list.len}
	for s in list {
		out << session_info_snapshot(s)
	}
	out.sort(a.session_id < b.session_id)
	return out
}

// shutdown terminates and reaps every active session managed by `m`.
pub fn (mut m TerminalManager) shutdown() {
	m.mu.lock()
	m.shutdown = true
	mut all := []&TerminalSession{}
	for _, s in m.sessions {
		all << s
	}
	m.sessions.clear()
	m.mu.unlock()
	for mut s in all {
		teardown_session(mut s)
	}
}

fn (mut m TerminalManager) get_owned_session(session_id string, window string) !&TerminalSession {
	id := session_id.trim_space()
	if id == '' {
		return error('vulpi.plugins.terminal: session_id is required')
	}
	m.mu.lock()
	sess := m.sessions[id] or {
		m.mu.unlock()
		return error('vulpi.plugins.terminal: unknown session "${id}"')
	}
	m.mu.unlock()
	if window != '' && sess.window != window {
		return error('vulpi.plugins.terminal: session "${id}" is owned by another window')
	}
	return sess
}

fn session_info_snapshot(sess &TerminalSession) TerminalSessionInfo {
	mut s := unsafe { sess }
	s.mu.lock()
	defer { s.mu.unlock() }
	info := s.vt.engine_info()
	return TerminalSessionInfo{
		session_id:     s.id
		channel_id:     s.channel_id
		window:         s.window
		command:        s.command
		cwd:            s.cwd
		pid:            s.proc.pid
		cols:           s.cols
		rows:           s.rows
		running:        s.running
		exited:         s.exited
		exit_code:      s.exit_code
		signal:         s.exit_signal
		title:          s.vt.title()
		backend:        info.backend
		created_at_ms:  s.created_at_ms
		dropped_chunks: s.dropped_chunks
	}
}

fn teardown_session(mut sess TerminalSession) {
	sess.mu.lock()
	if sess.closed {
		sess.mu.unlock()
		return
	}
	sess.stop_flag = 1
	running := sess.running
	proc := sess.proc
	sess.mu.unlock()

	if running {
		pty_signal(&proc, 15) or {}
		// Brief grace wait before SIGKILL so child exits cleanly if it handles SIGTERM.
		for _ in 0 .. 15 {
			w := pty_wait(&proc, false)
			if w.exited {
				break
			}
			time.sleep(10 * time.millisecond)
		}
		w2 := pty_wait(&proc, false)
		if !w2.exited {
			pty_signal(&proc, 9) or {}
			_ = pty_wait(&proc, true)
		}
	}

	// Wait briefly for the reader thread to exit before freeing VT resources.
	for _ in 0 .. 50 {
		sess.mu.lock()
		done := sess.reader_done
		sess.mu.unlock()
		if done {
			break
		}
		time.sleep(10 * time.millisecond)
	}

	sess.mu.lock()
	if !sess.closed {
		sess.running = false
		sess.exited = true
		sess.closed = true
		pty_close(mut sess.proc)
		sess.vt.close()
	}
	sess.mu.unlock()
}

fn terminal_reader_loop(sess_ptr &TerminalSession) {
	mut sess := unsafe { sess_ptr }
	mut buf := []u8{len: 8192}
	for {
		sess.mu.lock()
		if sess.stop_flag != 0 || sess.closed {
			sess.mu.unlock()
			break
		}
		proc := sess.proc
		sess.mu.unlock()

		n := pty_read(&proc, mut buf, 25, &sess.stop_flag)
		if n > 0 {
			chunk := buf[..n].clone()
			dispatch_output_chunk(mut sess, chunk)
			continue
		}
		if n == 0 {
			w := pty_wait(&proc, false)
			if w.exited {
				// Drain any final buffered PTY/ConPTY bytes before reporting exit.
				mut idle := 0
				for idle < 15 {
					dn := pty_read(&proc, mut buf, 10, &sess.stop_flag)
					if dn > 0 {
						dispatch_output_chunk(mut sess, buf[..dn].clone())
						idle = 0
					} else if dn < 0 {
						break
					} else {
						idle++
					}
				}
				finish_session_exit(mut sess, w.exit_code, w.signal)
				return
			}
			continue
		}
		// EOF or read error: reap child and emit exit event.
		w := pty_wait(&proc, true)
		finish_session_exit(mut sess, w.exit_code, w.signal)
		return
	}
	sess.mu.lock()
	sess.reader_done = true
	sess.mu.unlock()
}

fn dispatch_output_chunk(mut sess TerminalSession, chunk []u8) {
	sess.mu.lock()
	if sess.closed {
		sess.mu.unlock()
		return
	}
	sess.vt.feed(chunk)
	new_title := sess.vt.title()
	title_changed := new_title != sess.last_title
	if title_changed {
		sess.last_title = new_title
	}
	cb := sess.callback
	max_chunk := sess.max_chunk
	max_pending := sess.max_pending
	sess_id := sess.id
	ch_id := sess.channel_id
	win := sess.window
	sess.mu.unlock()

	if f := cb {
		// Split oversized reads into bounded chunks and apply pending backpressure accounting.
		mut off := 0
		for off < chunk.len {
			end := if off + max_chunk < chunk.len { off + max_chunk } else { chunk.len }
			sub := chunk[off..end]
			off = end

			sess.mu.lock()
			if sess.pending_chunks >= max_pending {
				sess.dropped_chunks++
				sess.mu.unlock()
				continue
			}
			sess.pending_chunks++
			sess.seq++
			ev_seq := sess.seq
			dropped := sess.dropped_chunks
			sess.mu.unlock()

			f(TerminalEvent{
				kind:           .output
				session_id:     sess_id
				channel_id:     ch_id
				window:         win
				chunk:          sub
				text:           sub.bytestr()
				seq:            ev_seq
				dropped_chunks: dropped
			})

			sess.mu.lock()
			if sess.pending_chunks > 0 {
				sess.pending_chunks--
			}
			sess.mu.unlock()
		}
		if title_changed {
			f(TerminalEvent{
				kind:       .title
				session_id: sess_id
				channel_id: ch_id
				window:     win
				title:      new_title
			})
		}
	}
}

fn finish_session_exit(mut sess TerminalSession, exit_code int, sig int) {
	sess.mu.lock()
	was_running := sess.running
	sess.running = false
	sess.exited = true
	sess.exit_code = exit_code
	sess.exit_signal = sig
	sess.reader_done = true
	cb := sess.callback
	sess_id := sess.id
	ch_id := sess.channel_id
	win := sess.window
	sess.mu.unlock()

	if was_running {
		if f := cb {
			f(TerminalEvent{
				kind:       .exit
				session_id: sess_id
				channel_id: ch_id
				window:     win
				exit_code:  exit_code
				signal:     sig
			})
		}
	}
}

fn validate_cols(cols int) !int {
	if cols == 0 {
		return default_cols
	}
	if cols < min_cols || cols > max_cols {
		return error('vulpi.plugins.terminal: cols (${cols}) out of bounds [${min_cols}, ${max_cols}]')
	}
	return cols
}

fn validate_rows(rows int) !int {
	if rows == 0 {
		return default_rows
	}
	if rows < min_rows || rows > max_rows {
		return error('vulpi.plugins.terminal: rows (${rows}) out of bounds [${min_rows}, ${max_rows}]')
	}
	return rows
}

fn validate_session_id(id string) !string {
	if id.len > 64 {
		return error('vulpi.plugins.terminal: session_id exceeds 64 characters')
	}
	for b in id {
		ok := (b >= `a` && b <= `z`) || (b >= `A` && b <= `Z`) || (b >= `0` && b <= `9`)
			|| b == `-` || b == `_` || b == `.`
		if !ok {
			return error('vulpi.plugins.terminal: session_id contains invalid character')
		}
	}
	return id
}

fn validate_args(args []string) ! {
	if args.len > 128 {
		return error('vulpi.plugins.terminal: too many arguments (max 128)')
	}
	for a in args {
		if a.contains('\0') {
			return error('vulpi.plugins.terminal: argument contains NUL byte')
		}
		if a.len > 16384 {
			return error('vulpi.plugins.terminal: argument exceeds 16 KiB limit')
		}
	}
}

fn default_shell_candidates() []string {
	$if windows {
		return ['cmd.exe', 'powershell.exe', 'pwsh.exe']
	} $else {
		return ['/bin/sh', '/bin/bash', '/bin/zsh', '/usr/bin/bash', '/usr/bin/zsh', '/usr/bin/fish']
	}
}

fn resolve_allowed_command(requested string, policy TerminalPolicy) !string {
	req := requested.trim_space()
	if req.contains('\0') || req.contains('\n') || req.contains('\r') {
		return error('vulpi.plugins.terminal: command contains forbidden control characters')
	}
	if policy.allowed_commands.len == 0 && !policy.allow_default_shells {
		return error('vulpi.plugins.terminal: command denied (no allowed_commands configured in TerminalPolicy)')
	}

	mut effective := req
	if effective == '' {
		if policy.allowed_commands.len > 0 {
			effective = policy.allowed_commands[0].trim_space()
		} else if policy.allow_default_shells {
			env_shell := os.getenv('SHELL').trim_space()
			if env_shell != '' && env_shell in default_shell_candidates() && os.exists(env_shell) {
				effective = env_shell
			} else {
				for cand in default_shell_candidates() {
					if p := os.find_abs_path_of_executable(cand) {
						effective = p
						break
					}
				}
			}
		}
	}
	if effective == '' {
		return error('vulpi.plugins.terminal: no executable specified or resolved')
	}
	// Reject shell metacharacters in command name (arguments must be passed in `args`).
	if effective.contains_any(';|&`$><') {
		return error('vulpi.plugins.terminal: command "${effective}" contains forbidden shell metacharacters')
	}

	resolved := os.find_abs_path_of_executable(effective) or {
		if os.is_abs_path(effective) && os.is_file(effective) {
			effective
		} else {
			return error('vulpi.plugins.terminal: executable "${effective}" not found')
		}
	}
	real_exec := os.real_path(resolved)

	if policy.allowed_commands.len > 0 {
		mut allowed := false
		for entry in policy.allowed_commands {
			trimmed := entry.trim_space()
			if trimmed == '' {
				continue
			}
			if trimmed == effective || trimmed == resolved || trimmed == real_exec
				|| os.base(real_exec) == trimmed {
				allowed = true
				break
			}
			if entry_abs := os.find_abs_path_of_executable(trimmed) {
				if os.real_path(entry_abs) == real_exec {
					allowed = true
					break
				}
			}
		}
		if !allowed {
			return error('vulpi.plugins.terminal: command "${effective}" is not in allowed_commands')
		}
		return real_exec
	}

	// `allow_default_shells` is true and `allowed_commands` is empty: allow only known system shells.
	mut shell_ok := false
	for cand in default_shell_candidates() {
		if cand == effective || cand == resolved || cand == real_exec
			|| os.base(real_exec) == os.base(cand) {
			shell_ok = true
			break
		}
	}
	if !shell_ok {
		return error('vulpi.plugins.terminal: command "${effective}" is not an allowed system shell')
	}
	return real_exec
}

fn resolve_allowed_cwd(requested string, policy TerminalPolicy) !string {
	req := requested.trim_space()
	if req.contains('\0') {
		return error('vulpi.plugins.terminal: cwd contains NUL byte')
	}
	mut candidate := req
	if candidate == '' {
		if policy.allowed_cwd_roots.len > 0 {
			candidate = policy.allowed_cwd_roots[0]
		} else {
			candidate = os.getwd()
		}
	}
	if !os.is_abs_path(candidate) {
		if policy.allowed_cwd_roots.len > 0 {
			candidate = os.join_path(policy.allowed_cwd_roots[0], candidate)
		} else {
			candidate = os.abs_path(candidate)
		}
	}
	if !os.is_dir(candidate) {
		return error('vulpi.plugins.terminal: working directory does not exist: "${candidate}"')
	}
	real_cwd := os.real_path(candidate)
	if policy.allowed_cwd_roots.len > 0 {
		mut within_root := false
		for root in policy.allowed_cwd_roots {
			if root.trim_space() == '' || !os.is_dir(root) {
				continue
			}
			real_root := os.real_path(root)
			if path_is_within(real_cwd, real_root) {
				within_root = true
				break
			}
		}
		if !within_root {
			return error('vulpi.plugins.terminal: cwd "${real_cwd}" escapes allowed_cwd_roots')
		}
	}
	return real_cwd
}

fn path_is_within(path string, root string) bool {
	p := path.replace('\\', '/').trim_right('/')
	r := root.replace('\\', '/').trim_right('/')
	if p == r {
		return true
	}
	if r == '' {
		return p.starts_with('/')
	}
	return p.starts_with(r + '/')
}

fn build_sanitized_env(extra map[string]string, term_name string, policy TerminalPolicy) ![]string {
	mut env_map := map[string]string{}
	for k, v in os.environ() {
		if is_blocked_env_key(k, policy.allow_env_keys) {
			continue
		}
		env_map[k] = v
	}
	eff_term := if term_name.trim_space() != '' {
		term_name.trim_space()
	} else {
		'xterm-256color'
	}
	if eff_term.contains('\0') || eff_term.contains('\n') {
		return error('vulpi.plugins.terminal: invalid TERM value')
	}
	env_map['TERM'] = eff_term
	env_map['COLORTERM'] = 'truecolor'

	for k, v in extra {
		if k.trim_space() == '' || k.contains('=') || k.contains('\0') || v.contains('\0') {
			return error('vulpi.plugins.terminal: invalid environment variable "${k}"')
		}
		if is_blocked_env_key(k, policy.allow_env_keys) {
			return error('vulpi.plugins.terminal: environment variable "${k}" is blocked by security policy')
		}
		env_map[k] = v
	}

	mut out := []string{cap: env_map.len}
	for k, v in env_map {
		out << '${k}=${v}'
	}
	return out
}

fn is_blocked_env_key(key string, allowlist []string) bool {
	upper := key.to_upper()
	for ok in allowlist {
		if ok.to_upper() == upper {
			return false
		}
	}
	return upper in blocked_env_keys
}
