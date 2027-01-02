module terminal

import os
import sync
import time

fn test_vt_engine_basic_text_and_cursor_movement() {
	mut vt := new_builtin_vt_engine(20, 5, 100)
	defer { vt.close() }

	vt.feed('Hello, Vulpi!\r\nLine 2'.bytes())
	snap := vt.snapshot('s1', SnapshotOptions{
		clear_dirty: true
	})
	assert snap.cols == 20
	assert snap.rows == 5
	assert snap.lines[0] == 'Hello, Vulpi!'
	assert snap.lines[1] == 'Line 2'
	assert snap.cursor_row == 1
	assert snap.cursor_col == 6
	assert snap.cursor_visible
	assert snap.dirty_rows.len == 5

	// Dirty rows should be cleared now until another write occurs.
	assert vt.dirty_rows().len == 0

	// Move cursor to row 1, col 8 (1-based) and overwrite.
	vt.feed('\x1b[1;8HWorld!'.bytes())
	assert vt.dirty_rows() == [0]
	snap2 := vt.snapshot('s1', SnapshotOptions{})
	assert snap2.lines[0] == 'Hello, World!'
	assert snap2.lines[1] == 'Line 2'
}

fn test_vt_engine_sgr_colors_and_styles() {
	mut vt := new_builtin_vt_engine(40, 4, 50)
	defer { vt.close() }

	// Bold red fg, 256-color bg, italic, curly underline (4:3), then 24-bit RGB, then reset.
	vt.feed('\x1b[1;3;4:3;31;48;5;235mA\x1b[38;2;12;34;56mB\x1b[0mC'.bytes())
	snap := vt.snapshot('sgr', SnapshotOptions{
		include_cells: true
	})
	assert snap.lines[0] == 'ABC'
	assert snap.cells.len == 4

	cell_a := snap.cells[0][0]
	assert cell_a.ch == 'A'
	assert cell_a.bold
	assert cell_a.italic
	assert cell_a.underline == 3
	assert cell_a.fg.kind == 'palette'
	assert cell_a.fg.index == 1
	assert cell_a.bg.kind == 'palette'
	assert cell_a.bg.index == 235

	cell_b := snap.cells[0][1]
	assert cell_b.ch == 'B'
	assert cell_b.fg.kind == 'rgb'
	assert cell_b.fg.r == 12
	assert cell_b.fg.g == 34
	assert cell_b.fg.b == 56

	cell_c := snap.cells[0][2]
	assert cell_c.ch == 'C'
	assert !cell_c.bold
	assert !cell_c.italic
	assert cell_c.underline == 0
	assert cell_c.fg.kind == 'default'
	assert cell_c.bg.kind == 'default'
}

fn test_vt_engine_alt_screen_osc_and_modes() {
	mut vt := new_builtin_vt_engine(30, 4, 50)
	defer { vt.close() }

	vt.feed('Main line\r\nPrompt> '.bytes())
	vt.feed('\x1b]0;Vulpi Terminal\x07'.bytes())
	vt.feed('\x1b]7;file://localhost/tmp/my%20proj\x1b\\'.bytes())
	vt.feed('\x1b[?2004h\x1b[?25l'.bytes())

	assert vt.title() == 'Vulpi Terminal'
	assert vt.cwd() == '/tmp/my proj'
	assert !vt.alt_screen()

	// Switch to alternate screen buffer (?1049h).
	vt.feed('\x1b[?1049hAlt screen content'.bytes())
	assert vt.alt_screen()
	alt_snap := vt.snapshot('alt', SnapshotOptions{})
	assert alt_snap.alt_screen
	assert alt_snap.bracketed_paste
	assert !alt_snap.cursor_visible
	assert alt_snap.lines[0] == 'Alt screen content'

	// Return to primary screen buffer (?1049l) and verify main content & cursor restored.
	vt.feed('\x1b[?1049l\x1b[?25h'.bytes())
	assert !vt.alt_screen()
	main_snap := vt.snapshot('alt', SnapshotOptions{})
	assert !main_snap.alt_screen
	assert main_snap.cursor_visible
	assert main_snap.lines[0] == 'Main line'
	assert main_snap.lines[1] == 'Prompt>'
	assert main_snap.cursor_row == 1
	assert main_snap.cursor_col == 8
}

fn test_vt_engine_scrollback_cap_and_unicode_chunks() {
	mut vt := new_builtin_vt_engine(12, 3, 5)
	defer { vt.close() }

	for i in 0 .. 12 {
		vt.feed('line-${i}\r\n'.bytes())
	}
	snap := vt.snapshot('sb', SnapshotOptions{
		scrollback_offset: 0
		scrollback_limit:  10
	})
	// Scrollback must stay strictly bounded by max_scrollback (5).
	assert snap.scrollback_len == 5
	assert snap.scrollback_lines.len == 5
	assert snap.scrollback_lines[0] == 'line-5'
	assert snap.scrollback_lines[4] == 'line-9'

	// Feed multi-byte UTF-8 wide character split across 1-byte chunks.
	mut vt2 := new_builtin_vt_engine(10, 2, 10)
	defer { vt2.close() }
	wide := '界A'
	for b in wide.bytes() {
		vt2.feed([b])
	}
	snap2 := vt2.snapshot('u8', SnapshotOptions{
		include_cells: true
	})
	assert snap2.lines[0] == '界A'
	assert snap2.cells[0][0].ch == '界'
	assert snap2.cells[0][0].width == 2
	assert snap2.cells[0][1].width == 0
	assert snap2.cells[0][2].ch == 'A'
}

fn test_vt_engine_erase_scroll_region_and_resize() {
	mut vt := new_builtin_vt_engine(16, 4, 20)
	defer { vt.close() }

	vt.feed('Row0\r\nRow1\r\nRow2\r\nRow3'.bytes())
	// Set scroll region to rows 2..3 (1-based) and scroll up 1 line inside region.
	vt.feed('\x1b[2;3r\x1b[3;1H\nMidNew'.bytes())
	snap := vt.snapshot('sr', SnapshotOptions{})
	assert snap.lines[0] == 'Row0'
	assert snap.lines[1] == 'Row2'
	assert snap.lines[2] == 'MidNew'
	assert snap.lines[3] == 'Row3'

	// Erase from cursor to end of line and resize.
	vt.feed('\x1b[1;3H\x1b[K'.bytes())
	vt.resize(10, 6)
	snap2 := vt.snapshot('sr', SnapshotOptions{})
	assert snap2.cols == 10
	assert snap2.rows == 6
	assert snap2.lines[0] == 'Ro'
}

fn test_vt_engine_paste_safety_and_engine_info() {
	info := active_engine_info(true)
	assert info.backend in ['libwitty-vt', 'builtin-v']
	assert info.abi_version != ''
	assert 'vt100' in info.capabilities
	assert 'truecolor' in info.capabilities
	assert info.max_cols == max_cols
	assert info.max_rows == max_rows

	mut vt := new_vt_engine(80, 24, 100, true)
	defer { vt.close() }
	assert vt.is_paste_safe('echo hello world')
	assert !vt.is_paste_safe('rm -rf /\n')
	assert !vt.is_paste_safe('safe\x1b[201~injected')
}

fn test_manager_security_policy_deny_by_default_and_guards() {
	// Default policy denies every spawn.
	mut deny_mgr := new_terminal_manager(TerminalPolicy{})
	defer { deny_mgr.shutdown() }

	mut denied := false
	deny_mgr.spawn(SpawnOptions{
		command: '/bin/sh'
	}, none) or { denied = err.msg().contains('command denied') }
	assert denied

	// Disallowed command rejected even when allowlist is non-empty.
	tmp_dir := os.join_path(os.temp_dir(), 'vulpi_term_sec_${os.getpid()}')
	os.mkdir_all(tmp_dir)!
	defer { os.rmdir_all(tmp_dir) or {} }

	mut mgr := new_terminal_manager(TerminalPolicy{
		allowed_commands:  ['sh', 'cmd.exe']
		allowed_cwd_roots: [tmp_dir]
		max_sessions:      1
		max_write_bytes:   8
	})
	defer { mgr.shutdown() }

	// Shell metacharacters rejected.
	mut meta_rejected := false
	mgr.spawn(SpawnOptions{
		command: 'sh;id'
		cwd:     tmp_dir
	}, none) or { meta_rejected = err.msg().contains('metacharacters') }
	assert meta_rejected

	// CWD escape rejected.
	mut cwd_rejected := false
	mgr.spawn(SpawnOptions{
		command: 'sh'
		cwd:     os.temp_dir()
	}, none) or { cwd_rejected = err.msg().contains('escapes') || err.msg().contains('not found') }
	assert cwd_rejected

	// Blocked environment variable rejected.
	mut env_rejected := false
	mgr.spawn(SpawnOptions{
		command: $if windows { 'cmd.exe' } $else { '/bin/sh' }
		cwd:     tmp_dir
		env:     {
			'LD_PRELOAD': '/tmp/evil.so'
		}
	}, none) or { env_rejected = err.msg().contains('blocked by security policy') }
	assert env_rejected

	// Invalid dimensions rejected.
	mut dim_rejected := false
	mgr.spawn(SpawnOptions{
		command: $if windows { 'cmd.exe' } $else { '/bin/sh' }
		cwd:     tmp_dir
		cols:    9999
		rows:    24
	}, none) or { dim_rejected = err.msg().contains('out of bounds') }
	assert dim_rejected
}

fn test_real_pty_lifecycle_echo_resize_title_and_exit() {
	$if (linux && !android) || macos {
		tmp_dir := os.join_path(os.temp_dir(), 'vulpi_term_pty_${os.getpid()}')
		os.mkdir_all(tmp_dir)!
		defer { os.rmdir_all(tmp_dir) or {} }

		mut mgr := new_terminal_manager(TerminalPolicy{
			allowed_commands:  ['/bin/sh']
			allowed_cwd_roots: [tmp_dir]
			max_sessions:      4
			max_scrollback:    200
		})
		defer { mgr.shutdown() }

		mut ev_mu := sync.new_mutex()
		mut seen_output := ''
		mut seen_title := ''
		mut exited := false
		mut exit_code := -1

		out_ptr := &seen_output
		title_ptr := &seen_title
		exit_ptr := &exited
		code_ptr := &exit_code

		info := mgr.spawn(SpawnOptions{
			session_id: 'pty-e2e'
			window:     'main'
			command:    '/bin/sh'
			cwd:        tmp_dir
			cols:       80
			rows:       24
		}, fn [mut ev_mu, out_ptr, title_ptr, exit_ptr, code_ptr] (ev TerminalEvent) {
			ev_mu.lock()
			defer { ev_mu.unlock() }
			match ev.kind {
				.output {
					unsafe {
						*out_ptr += ev.text
					}
				}
				.title {
					unsafe {
						*title_ptr = ev.title
					}
				}
				.exit {
					unsafe {
						*exit_ptr = true
						*code_ptr = ev.exit_code
					}
				}
			}
		})!
		assert info.session_id == 'pty-e2e'
		assert info.pid > 0
		assert info.running

		// Resize PTY + VT grid and verify window ownership check.
		mgr.resize('pty-e2e', 'main', 100, 30)!
		mut cross_win_denied := false
		mgr.write('pty-e2e', 'other-window', 'nope\n'.bytes()) or {
			cross_win_denied = err.msg().contains('owned by another window')
		}
		assert cross_win_denied

		// Emit OSC title, styled marker, and exit 0 cleanly.
		cmd := 'printf "\\033]0;VulpiLiveTitle\\007\\033[1;32mVULPI_PTY_OK\\033[0m\\n"; exit 0\n'
		written := mgr.write('pty-e2e', 'main', cmd.bytes())!
		assert written == cmd.len

		for _ in 0 .. 120 {
			ev_mu.lock()
			done := exited
			ev_mu.unlock()
			if done {
				break
			}
			time.sleep(25 * time.millisecond)
		}

		ev_mu.lock()
		final_out := seen_output
		final_title := seen_title
		final_exit := exited
		final_code := exit_code
		ev_mu.unlock()

		assert final_exit, 'expected PTY child to exit cleanly'
		assert final_code == 0
		assert final_out.contains('VULPI_PTY_OK')
		assert final_title == 'VulpiLiveTitle'

		snap := mgr.snapshot('pty-e2e', 'main', SnapshotOptions{})!
		assert snap.cols == 100
		assert snap.rows == 30
		assert snap.title == 'VulpiLiveTitle'
		assert snap.lines.join('\n').contains('VULPI_PTY_OK')

		sessions := mgr.list('main')
		assert sessions.len == 1
		assert sessions[0].session_id == 'pty-e2e'

		mgr.close('pty-e2e', 'main')!
		after_close := mgr.list('main')
		assert after_close.len == 0
	} $else $if windows {
		tmp_dir := os.join_path(os.temp_dir(), 'vulpi_term_win_${os.getpid()}')
		os.mkdir_all(tmp_dir)!
		defer { os.rmdir_all(tmp_dir) or {} }

		mut mgr := new_terminal_manager(TerminalPolicy{
			allowed_commands:  ['cmd.exe']
			allowed_cwd_roots: [tmp_dir]
			max_sessions:      2
		})
		defer { mgr.shutdown() }

		info := mgr.spawn(SpawnOptions{
			session_id: 'win-pty'
			window:     'main'
			command:    'cmd.exe'
			args:       ['/C', 'echo VULPI_WIN_PTY_OK']
			cwd:        tmp_dir
			cols:       80
			rows:       24
		}, none)!
		assert info.pid > 0

		for _ in 0 .. 160 {
			snap_poll := mgr.snapshot('win-pty', 'main', SnapshotOptions{}) or {
				TerminalSnapshot{}
			}
			if snap_poll.lines.join('\n').contains('VULPI_WIN_PTY_OK') {
				break
			}
			list := mgr.list('main')
			if list.len > 0 && list[0].exited {
				break
			}
			time.sleep(25 * time.millisecond)
		}
		snap := mgr.snapshot('win-pty', 'main', SnapshotOptions{})!
		assert snap.lines.join('\n').contains('VULPI_WIN_PTY_OK')
		mgr.close('win-pty', 'main')!
	}
}

fn test_real_pty_signal_kill_teardown() {
	$if (linux && !android) || macos {
		tmp_dir := os.join_path(os.temp_dir(), 'vulpi_term_kill_${os.getpid()}')
		os.mkdir_all(tmp_dir)!
		defer { os.rmdir_all(tmp_dir) or {} }

		mut mgr := new_terminal_manager(TerminalPolicy{
			allowed_commands:  ['/bin/sh']
			allowed_cwd_roots: [tmp_dir]
			max_sessions:      2
		})
		defer { mgr.shutdown() }

		_ = mgr.spawn(SpawnOptions{
			session_id: 'sleep-sess'
			window:     'main'
			command:    '/bin/sh'
			args:       ['-c', 'sleep 30']
			cwd:        tmp_dir
		}, none)!

		ok := mgr.kill('sleep-sess', 'main', 'SIGTERM', true)!
		assert ok
		after_kill := mgr.list('main')
		assert after_kill.len == 0
	}
}

fn test_vt_throughput_benchmark() {
	mut vt := new_builtin_vt_engine(120, 40, 1000)
	defer { vt.close() }

	line := '\x1b[1;36m[INFO]\x1b[0m \x1b[38;2;120;200;255mvulpi.terminal\x1b[0m throughput benchmark payload 0123456789abcdef\r\n'
	mut payload := []u8{cap: line.len * 4000}
	for _ in 0 .. 4000 {
		payload << line.bytes()
	}

	sw := time.new_stopwatch()
	vt.feed(payload)
	elapsed_ns := sw.elapsed().nanoseconds()
	elapsed_ms := f64(elapsed_ns) / 1_000_000.0
	mb := f64(payload.len) / (1024.0 * 1024.0)
	mb_per_sec := if elapsed_ms > 0.0 { mb / (elapsed_ms / 1000.0) } else { 0.0 }
	println('vt_benchmark: bytes=${payload.len} elapsed_ms=${elapsed_ms:.2f} throughput_mb_s=${mb_per_sec:.2f}')

	snap := vt.snapshot('bench', SnapshotOptions{})
	assert snap.scrollback_len == 1000
	assert payload.len > 300_000
}

fn test_witty_vt_dynamic_c_abi_probe_and_upgrade() {
	// Relative override paths must be rejected cleanly.
	os.setenv('VULPI_WITTY_VT_LIB', '../relative/libwitty-vt.so', true)
	assert resolve_witty_vt_override_path() == ''
	os.unsetenv('VULPI_WITTY_VT_LIB')

	$if (linux && !android) || macos {
		cc := os.find_abs_path_of_executable('cc') or { return }
		tmp_dir := os.join_path(os.temp_dir(), 'vulpi_witty_abi_${os.getpid()}')
		os.mkdir_all(tmp_dir)!
		defer { os.rmdir_all(tmp_dir) or {} }

		c_path := os.join_path(tmp_dir, 'mock_witty_vt.c')
		lib_ext := $if macos { 'dylib' } $else { 'so' }
		so_path := os.join_path(tmp_dir, 'libmock_witty_vt.${lib_ext}')

		c_src := '#include <stdbool.h>\n' + '#include <stddef.h>\n' + '#include <stdint.h>\n' +
			'#include <stdio.h>\n' + '#include <stdlib.h>\n' + '#include <string.h>\n' +
			'typedef struct { uint8_t r, g, b; } Rgb;\n' +
			'typedef struct { const uint16_t *a; size_t b; const uint16_t *c; size_t d; } Unk;\n' +
			'typedef union { Unk u; int32_t ul; Rgb uc; uint8_t uc256; Rgb fg; Rgb bg; uint8_t b8; uint8_t f8; uint8_t bb8; uint8_t bf8; uint8_t b256; uint8_t f256; uint64_t pad[8]; } Val;\n' +
			'typedef struct { int32_t tag; Val val; } Attr;\n' +
			'typedef struct { uint16_t p[16]; size_t len; size_t idx; } Sgr;\n' +
			'typedef struct { char buf[256]; size_t len; char title[256]; int valid; } Osc;\n' +
			'uint32_t witty_vt_abi_version(void) { return 2; }\n' +
			'int32_t ghostty_sgr_new(const void *a, void **out) { (void)a; *out = calloc(1, sizeof(Sgr)); return 0; }\n' +
			'void ghostty_sgr_free(void *p) { free(p); }\n' +
			'void ghostty_sgr_reset(void *p) { if (p) ((Sgr*)p)->idx = 0; }\n' +
			'int32_t ghostty_sgr_set_params(void *p, const uint16_t *params, const char *seps, size_t len) {\n' +
			'  (void)seps; Sgr *s = (Sgr*)p; if (len > 16) len = 16;\n' +
			'  for (size_t i = 0; i < len; i++) s->p[i] = params[i];\n' +
			'  s->len = len; s->idx = 0; return 0;\n' + '}\n' +
			'bool ghostty_sgr_next(void *p, Attr *out) {\n' +
			'  Sgr *s = (Sgr*)p; if (s->idx >= s->len) return false;\n' +
			'  uint16_t v = s->p[s->idx++]; memset(out, 0, sizeof(*out));\n' +
			'  if (v == 0) { out->tag = 0; return true; }\n' +
			'  if (v == 1) { out->tag = 2; return true; }\n' +
			'  if (v >= 30 && v <= 37) { out->tag = 25; out->val.f8 = (uint8_t)(v - 30); return true; }\n' +
			'  out->tag = 1; return true;\n' + '}\n' +
			'int32_t ghostty_osc_new(const void *a, void **out) { (void)a; *out = calloc(1, sizeof(Osc)); return 0; }\n' +
			'void ghostty_osc_free(void *p) { free(p); }\n' +
			'void ghostty_osc_reset(void *p) { Osc *o = (Osc*)p; o->len = 0; o->valid = 0; }\n' +
			'void ghostty_osc_next(void *p, uint8_t b) { Osc *o = (Osc*)p; if (o->len + 1 < sizeof(o->buf)) o->buf[o->len++] = (char)b; }\n' +
			'void *ghostty_osc_end(void *p, uint8_t term) {\n' +
			'  (void)term; Osc *o = (Osc*)p; o->buf[o->len] = 0;\n' +
			"  if (o->len > 2 && (o->buf[0] == '0' || o->buf[0] == '2') && o->buf[1] == ';') {\n" +
			'    snprintf(o->title, sizeof(o->title), "%s", o->buf + 2); o->valid = 1;\n' +
			'  }\n' + '  return o;\n' + '}\n' +
			'int32_t ghostty_osc_command_type(void *cmd) { return ((Osc*)cmd)->valid ? 1 : 0; }\n' +
			'bool ghostty_osc_command_data(void *cmd, int32_t k, void *out) {\n' +
			'  Osc *o = (Osc*)cmd; if (k != 1 || !o->valid) return false;\n' +
			'  *(const char**)out = o->title; return true;\n' + '}\n' +
			'bool ghostty_paste_is_safe(const char *data, size_t len) {\n' +
			"  for (size_t i = 0; i < len; i++) if (data[i] == '\\n') return false;\n" +
			'  return true;\n' + '}\n'
		os.write_file(c_path, c_src)!

		mut proc := os.new_process(cc)
		proc.set_args(['-shared', '-fPIC', '-o', so_path, c_path])
		proc.wait()
		code := proc.code
		proc.close()
		if code != 0 {
			return
		}

		os.setenv('VULPI_WITTY_VT_LIB', so_path, true)
		defer { os.unsetenv('VULPI_WITTY_VT_LIB') }

		mut vt := new_vt_engine(40, 6, 32, true)
		defer { vt.close() }
		info := vt.engine_info()
		assert info.backend == 'libwitty-vt'
		assert info.witty_vt_available
		assert info.abi_version == 'ghostty-vt-c-2'
		assert info.library_path == so_path
		assert 'libwitty-vt-sgr' in info.capabilities

		vt.feed('\x1b]0;WittyNativeTitle\x07\x1b[1;32mHI\x1b[0m'.bytes())
		snap := vt.snapshot('witty', SnapshotOptions{
			include_cells: true
		})
		assert snap.title == 'WittyNativeTitle'
		assert snap.lines[0] == 'HI'
		assert snap.cells[0][0].bold
		assert snap.cells[0][0].fg.kind == 'palette'
		assert snap.cells[0][0].fg.index == 2
		assert vt.is_paste_safe('safe')
		assert !vt.is_paste_safe('bad\n')
	}
}

fn test_vt_query_search_selection_memory_format_kitty() {
	mut vt := new_builtin_vt_engine(20, 4, 10)
	defer { vt.close() }

	vt.feed('hist alpha one\r\nhist beta two\r\nhist alpha three\r\nhist four\r\n'.bytes())
	vt.feed('view <Alpha> end\r\nsecond line\x07'.bytes())

	// Scrollback has 2 lines ("hist alpha one", "hist beta two"), viewport starts at row 2.
	snap := vt.snapshot('q1', SnapshotOptions{})
	assert snap.scrollback_len == 2
	assert snap.bell_count == 1

	// Case-insensitive literal search across scrollback + viewport.
	m_ci := vt.search('alpha', SearchOptions{
		case_sensitive: false
	})
	assert m_ci.len == 3
	assert m_ci[0].row == 0
	assert m_ci[0].start_col == 5
	assert m_ci[0].end_col == 10
	assert m_ci[0].text == 'alpha'
	assert m_ci[2].row == 4
	assert m_ci[2].text == 'Alpha'

	// Case-sensitive search narrows to lowercase only.
	m_cs := vt.search('alpha', SearchOptions{
		case_sensitive: true
	})
	assert m_cs.len == 2

	// Regex search matches digits/words.
	m_re := vt.search('t[a-z]+', SearchOptions{
		use_regex:      true
		case_sensitive: true
		max_matches:    2
	})
	assert m_re.len == 2

	// Selection set/get/text/clear across char, line, and block modes.
	vt.set_selection(SelectionRange{
		active:    true
		start_row: 4
		start_col: 5
		end_row:   4
		end_col:   12
		mode:      'char'
	})
	sel := vt.get_selection()
	assert sel.active
	assert sel.mode == 'char'
	assert vt.selection_text(sel) == '<Alpha>'

	line_sel := SelectionRange{
		active:    true
		start_row: 0
		end_row:   1
		mode:      'line'
	}
	assert vt.selection_text(line_sel) == 'hist alpha one\nhist beta two'

	block_sel := SelectionRange{
		active:    true
		start_row: 0
		start_col: 5
		end_row:   1
		end_col:   9
		mode:      'block'
	}
	assert vt.selection_text(block_sel) == 'alph\nbeta'

	vt.clear_selection()
	assert !vt.get_selection().active

	// Memory accounting and HTML escaping format.
	mu := vt.memory_usage()
	assert mu.backend == 'builtin-v'
	assert mu.total_bytes > 0
	assert mu.scrollback_rows == 2

	html := vt.format_text(FormatOptions{
		format: 'html'
		trim:   true
	})
	assert html.contains('&lt;Alpha&gt;')
	assert html.starts_with('<pre>')
	assert html.ends_with('</pre>')

	plain := vt.format_text(FormatOptions{
		format: 'plain'
		trim:   true
	})
	assert plain.contains('view <Alpha> end')

	kg := vt.kitty_graphics_info()
	assert !kg.abi_available
	assert kg.image_count == 0
}

fn test_witty_vt_full_0_0_17_tier2_tier3_c11_abi() {
	$if (linux && !android) || macos {
		cc := os.find_abs_path_of_executable('cc') or { return }
		tmp_dir := os.join_path(os.temp_dir(), 'vulpi_witty_full_${os.getpid()}')
		os.mkdir_all(tmp_dir)!
		defer { os.rmdir_all(tmp_dir) or {} }

		c_path := os.join_path(tmp_dir, 'mock_witty_full.c')
		lib_ext := $if macos { 'dylib' } $else { 'so' }
		so_path := os.join_path(tmp_dir, 'libmock_witty_full.${lib_ext}')

		c_src := '#include <stdbool.h>\n#include <stddef.h>\n#include <stdint.h>\n#include <stdio.h>\n#include <stdlib.h>\n#include <string.h>\n' +
			'typedef struct { uint8_t r, g, b; } Rgb;\n' +
			'typedef struct { uint16_t cols, rows; uint32_t flags; size_t sb_b, sb_l; Rgb fg, bg, cur; uint8_t res[7]; } Opts;\n' +
			'typedef struct { uint16_t x, y; int32_t style; bool vis, blink, wt, pw, in_vp; uint8_t res[3]; } Cur;\n' +
			'typedef struct { bool a[16]; int32_t me, mf; } Modes;\n' +
			'typedef struct { uint32_t cp; Rgb fg; uint8_t fgk; Rgb bg; uint8_t bgk; Rgb ul; uint8_t ulk; uint8_t fp, bp, up, wide, uls, sc; uint16_t sf; } Cell;\n' +
			'typedef struct { uint16_t cols, rows; int32_t dirty; uint16_t dmin, dmax; int32_t scr; Cur cur; Rgb fg; bool hd; Rgb bg; bool hc; Rgb crgb; uint8_t res; } RInfo;\n' +
			'typedef struct { int32_t fmt; bool b[11]; uint8_t res; } FOpts;\n' +
			'typedef struct { size_t sz; uint64_t v[10]; uint32_t ki, kp; } Mem;\n' +
			'typedef struct { size_t sz; bool cs, re, wrap; uint8_t res[5]; } SOpts;\n' +
			'typedef struct { size_t sz; uint32_t row; uint16_t sc, ec; bool valid; uint8_t res[7]; } SMatch;\n' +
			'typedef struct { size_t sz; uint32_t sr, er; uint16_t sc, ec; int32_t mode; bool active; uint8_t res[3]; } Sel;\n' +
			'typedef struct { size_t sz; uint32_t id, w, h; uint64_t tx, rev; bool anon; uint8_t res[7]; } Img;\n' +
			'typedef struct { size_t sz; uint32_t id; int32_t x, y, z; uint32_t w, h, sx, sy, sw, sh; } Plac;\n' +
			'typedef struct { uint16_t cols, rows; char line[64]; size_t llen; Sel sel; int begin_called, end_called; } Term;\n' +
			'typedef struct { Term *t; } RS;\n' +
			'typedef struct { Term *t; int32_t fmt; } Fmt;\n' +
			'typedef struct { Term *t; size_t count; } Srch;\n' +
			'uint32_t witty_vt_abi_version(void) { return (1u << 16); }\n' +
			'const char *witty_vt_version_string(void) { return "0.1.0"; }\n' +
			'int32_t ghostty_sgr_new(const void *a, void **out) { (void)a; *out = calloc(1, 8); return 0; }\n' +
			'void ghostty_sgr_free(void *p) { free(p); }\n' +
			'void ghostty_sgr_reset(void *p) { (void)p; }\n' +
			'int32_t ghostty_sgr_set_params(void *p, const uint16_t *pr, const char *s, size_t l) { (void)p;(void)pr;(void)s;(void)l; return 0; }\n' +
			'bool ghostty_sgr_next(void *p, void *o) { (void)p;(void)o; return false; }\n' +
			'int32_t ghostty_osc_new(const void *a, void **out) { (void)a; *out = calloc(1, 8); return 0; }\n' +
			'void ghostty_osc_free(void *p) { free(p); }\n' +
			'void ghostty_osc_reset(void *p) { (void)p; }\n' +
			'void ghostty_osc_next(void *p, uint8_t b) { (void)p;(void)b; }\n' +
			'void *ghostty_osc_end(void *p, uint8_t t) { (void)t; return p; }\n' +
			'int32_t ghostty_osc_command_type(void *c) { (void)c; return 0; }\n' +
			'bool ghostty_osc_command_data(void *c, int32_t k, void *o) { (void)c;(void)k;(void)o; return false; }\n' +
			'bool ghostty_paste_is_safe(const char *d, size_t l) { (void)d;(void)l; return true; }\n' +
			'int32_t witty_vt_terminal_new(const void *a, const Opts *o, void **out) { (void)a; Term *t = calloc(1, sizeof(Term)); t->cols = o ? o->cols : 80; t->rows = o ? o->rows : 24; *out = t; return 0; }\n' +
			'void witty_vt_terminal_free(void *t) { free(t); }\n' +
			'int32_t witty_vt_terminal_feed(void *tp, const uint8_t *b, size_t l) { Term *t = tp; size_t n = l < 63 ? l : 63; memcpy(t->line, b, n); t->line[n] = 0; t->llen = n; return 0; }\n' +
			'int32_t witty_vt_terminal_resize(void *tp, uint16_t c, uint16_t r) { Term *t = tp; t->cols = c; t->rows = r; return 0; }\n' +
			'void witty_vt_terminal_get_size(void *tp, uint16_t *c, uint16_t *r) { Term *t = tp; *c = t->cols; *r = t->rows; }\n' +
			'int32_t witty_vt_terminal_active_screen(void *t) { (void)t; return 0; }\n' +
			'int32_t witty_vt_terminal_get_cursor(void *t, Cur *o) { (void)t; memset(o, 0, sizeof(*o)); o->x = 3; o->y = 0; o->vis = true; return 0; }\n' +
			'const char *witty_vt_terminal_get_title(void *t, size_t *l) { (void)t; *l = 11; return "Witty017Hdr"; }\n' +
			'const char *witty_vt_terminal_get_cwd(void *t, size_t *l) { (void)t; *l = 4; return "/tmp"; }\n' +
			'int32_t witty_vt_terminal_get_modes(void *t, Modes *o) { (void)t; memset(o, 0, sizeof(*o)); o->a[13] = true; return 0; }\n' +
			'size_t witty_vt_terminal_scrollback_rows(void *t) { (void)t; return 0; }\n' +
			'uint64_t witty_vt_terminal_bell_count(void *t) { (void)t; return 7; }\n' +
			'int32_t witty_vt_memory_usage(void *t, Mem *o) { (void)t; o->v[0] = 4096; o->v[1] = 2048; o->ki = 1; o->kp = 1; return 0; }\n' +
			'int32_t witty_vt_render_state_new(const void *a, void **out) { (void)a; *out = calloc(1, sizeof(RS)); return 0; }\n' +
			'void witty_vt_render_state_free(void *p) { free(p); }\n' +
			'int32_t witty_vt_render_state_update(void *rs, void *t) { ((RS*)rs)->t = t; return 0; }\n' +
			'int32_t witty_vt_render_state_begin_update(void *rs, void *t) { ((RS*)rs)->t = t; ((Term*)t)->begin_called++; return 0; }\n' +
			'int32_t witty_vt_render_state_end_update(void *rs) { ((RS*)rs)->t->end_called++; return 0; }\n' +
			'int32_t witty_vt_render_state_get_info(void *rs, RInfo *o) { Term *t = ((RS*)rs)->t; memset(o, 0, sizeof(*o)); o->cols = t->cols; o->rows = t->rows; return 0; }\n' +
			'int32_t witty_vt_render_state_get_row_cells(void *rs, uint16_t y, Cell *o, size_t max, size_t *cnt) { Term *t = ((RS*)rs)->t; if (y > 0) { *cnt = 0; return 0; } size_t n = t->llen < max ? t->llen : max; for (size_t i = 0; i < n; i++) { memset(&o[i], 0, sizeof(Cell)); o[i].cp = (uint8_t)t->line[i]; o[i].sf = 1; o[i].fgk = 2; o[i].fg.r = 10; o[i].fg.g = 20; o[i].fg.b = 30; } *cnt = n; return 0; }\n' +
			'int32_t witty_vt_formatter_new(const void *a, void *t, const FOpts *o, void **out) { (void)a; Fmt *f = calloc(1, sizeof(Fmt)); f->t = t; f->fmt = o ? o->fmt : 0; *out = f; return 0; }\n' +
			'void witty_vt_formatter_free(void *f) { free(f); }\n' +
			'int32_t witty_vt_formatter_format_buf(void *fp, char *buf, size_t sz, size_t *ol) { Fmt *f = fp; const char *s = f->fmt == 2 ? "<pre>native</pre>" : "native"; size_t l = strlen(s); *ol = l; if (!buf || sz < l) return -1; memcpy(buf, s, l); return 0; }\n' +
			'int32_t witty_vt_search_new(const void *a, void *t, void **out) { (void)a; Srch *s = calloc(1, sizeof(Srch)); s->t = t; *out = s; return 0; }\n' +
			'void witty_vt_search_free(void *s) { free(s); }\n' +
			'int32_t witty_vt_search_set_query(void *sp, const char *n, size_t l, const SOpts *o) { (void)o; Srch *s = sp; s->count = (l > 0 && strncmp(s->t->line, n, l) == 0) ? 1 : 0; return 0; }\n' +
			'size_t witty_vt_search_match_count(void *sp) { return ((Srch*)sp)->count; }\n' +
			'bool witty_vt_search_get_match(void *sp, size_t i, SMatch *o) { (void)sp; if (i != 0) return false; o->row = 0; o->sc = 0; o->ec = 5; o->valid = true; return true; }\n' +
			'int32_t witty_vt_selection_set(void *t, const Sel *r) { ((Term*)t)->sel = *r; return 0; }\n' +
			'int32_t witty_vt_selection_get(void *t, Sel *o) { *o = ((Term*)t)->sel; return 0; }\n' +
			'void witty_vt_selection_clear(void *t) { memset(&((Term*)t)->sel, 0, sizeof(Sel)); }\n' +
			'size_t witty_vt_kitty_image_count(void *t) { (void)t; return 1; }\n' +
			'int32_t witty_vt_kitty_image_get(void *t, uint32_t id, Img *o) { (void)t; o->id = id; o->w = 320; o->h = 200; o->tx = 42; o->rev = 3; o->anon = false; return 0; }\n' +
			'bool witty_vt_kitty_next_placement(void *t, size_t *c, Plac *o) { (void)t; if (*c > 0) return false; *c = 1; o->id = 99; o->x = 1; o->y = 2; o->z = -1; o->w = 10; o->h = 5; o->sx = 0; o->sy = 0; o->sw = 320; o->sh = 200; return true; }\n'
		os.write_file(c_path, c_src)!

		mut proc := os.new_process(cc)
		proc.set_args(['-shared', '-fPIC', '-o', so_path, c_path])
		proc.wait()
		code := proc.code
		proc.close()
		if code != 0 {
			return
		}

		os.setenv('VULPI_WITTY_VT_LIB', so_path, true)
		defer { os.unsetenv('VULPI_WITTY_VT_LIB') }

		mut vt := new_vt_engine(40, 6, 32, true)
		defer { vt.close() }
		info := vt.engine_info()
		assert info.backend == 'libwitty-vt'
		assert info.full_engine
		assert info.abi_version == 'witty-vt-0.1.0 (abi 1.0.0)'
		assert info.library_version == '0.1.0'
		assert info.has_search_abi
		assert info.has_selection_abi
		assert info.has_kitty_graphics_abi
		assert info.has_render_lock_split
		assert 'libwitty-vt-terminal' in info.capabilities
		assert 'libwitty-vt-render-lock-split' in info.capabilities

		vt.feed('hello witty'.bytes())
		snap := vt.snapshot('full', SnapshotOptions{
			include_cells: true
		})
		assert snap.title == 'Witty017Hdr'
		assert snap.cwd == '/tmp'
		assert snap.bell_count == 7
		assert snap.kitty_image_count == 1
		assert snap.kitty_placement_count == 1
		assert snap.lines[0] == 'hello witty'
		assert snap.cells[0][0].bold
		assert snap.cells[0][0].fg.kind == 'rgb'
		assert snap.cells[0][0].fg.r == 10

		hits := vt.search('hello', SearchOptions{})
		assert hits.len == 1
		assert hits[0].start_col == 0
		assert hits[0].end_col == 5
		assert hits[0].text == 'hello'

		vt.set_selection(SelectionRange{
			active:    true
			start_row: 0
			start_col: 0
			end_row:   0
			end_col:   5
			mode:      'char'
		})
		assert vt.get_selection().active
		assert vt.selection_text(vt.get_selection()) == 'hello'
		vt.clear_selection()
		assert !vt.get_selection().active

		mu := vt.memory_usage()
		assert mu.backend == 'libwitty-vt'
		assert mu.total_bytes == 4096
		assert mu.kitty_image_count == 1

		assert vt.format_text(FormatOptions{ format: 'html' }) == '<pre>native</pre>'

		kg := vt.kitty_graphics_info()
		assert kg.abi_available
		assert kg.image_count == 1
		assert kg.placement_count == 1
		assert kg.images[0].image_id == 99
		assert kg.images[0].width == 320
		assert kg.placements[0].z == -1
	}
}

fn test_witty_vt_0_0_17_native_symbols_and_packed_abi() {
	assert format_witty_abi_version(0x00010000, '0.1.0') == 'witty-vt-0.1.0 (abi 1.0.0)'
	assert format_witty_abi_version(0x00010203, '') == 'ghostty-vt-c-1.2.3'
	assert format_witty_abi_version(2, '') == 'ghostty-vt-c-2'

	$if (linux && !android) || macos {
		cc := os.find_abs_path_of_executable('cc') or { return }
		tmp_dir := os.join_path(os.temp_dir(), 'vulpi_witty_0017_${os.getpid()}')
		os.mkdir_all(tmp_dir)!
		defer { os.rmdir_all(tmp_dir) or {} }

		c_path := os.join_path(tmp_dir, 'mock_witty_0017.c')
		lib_ext := $if macos { 'dylib' } $else { 'so' }
		so_path := os.join_path(tmp_dir, 'libwitty_vt.${lib_ext}')

		c_src := '#include <stdbool.h>\n' + '#include <stddef.h>\n' + '#include <stdint.h>\n' +
			'#include <stdio.h>\n' + '#include <stdlib.h>\n' + '#include <string.h>\n' +
			'typedef struct { uint8_t r, g, b; } Rgb;\n' +
			'typedef struct { const uint16_t *a; size_t b; const uint16_t *c; size_t d; } Unk;\n' +
			'typedef union { Unk u; int32_t ul; Rgb uc; uint8_t uc256; Rgb fg; Rgb bg; uint8_t b8; uint8_t f8; uint8_t bb8; uint8_t bf8; uint8_t b256; uint8_t f256; uint64_t pad[8]; } Val;\n' +
			'typedef struct { int32_t tag; Val val; } Attr;\n' +
			'typedef struct { uint16_t p[16]; size_t len; size_t idx; } Sgr;\n' +
			'typedef struct { char buf[256]; size_t len; char title[256]; int valid; } Osc;\n' +
			'uint32_t witty_vt_abi_version(void) { return (1u << 16); }\n' +
			'const char *witty_vt_version_string(void) { return "0.1.0"; }\n' +
			'int32_t witty_sgr_new(const void *a, void **out) { (void)a; *out = calloc(1, sizeof(Sgr)); return 0; }\n' +
			'void witty_sgr_free(void *p) { free(p); }\n' +
			'void witty_sgr_reset(void *p) { if (p) ((Sgr*)p)->idx = 0; }\n' +
			'int32_t witty_sgr_set_params(void *p, const uint16_t *params, const char *seps, size_t len) {\n' +
			'  (void)seps; Sgr *s = (Sgr*)p; if (len > 16) len = 16;\n' +
			'  for (size_t i = 0; i < len; i++) s->p[i] = params[i];\n' +
			'  s->len = len; s->idx = 0; return 0;\n' + '}\n' +
			'bool witty_sgr_next(void *p, Attr *out) {\n' +
			'  Sgr *s = (Sgr*)p; if (s->idx >= s->len) return false;\n' +
			'  uint16_t v = s->p[s->idx++]; memset(out, 0, sizeof(*out));\n' +
			'  if (v == 0) { out->tag = 0; return true; }\n' +
			'  if (v == 1) { out->tag = 2; return true; }\n' +
			'  out->tag = 1; return true;\n' + '}\n' +
			'int32_t witty_osc_new(const void *a, void **out) { (void)a; *out = calloc(1, sizeof(Osc)); return 0; }\n' +
			'void witty_osc_free(void *p) { free(p); }\n' +
			'void witty_osc_reset(void *p) { Osc *o = (Osc*)p; o->len = 0; o->valid = 0; }\n' +
			'void witty_osc_next(void *p, uint8_t b) { Osc *o = (Osc*)p; if (o->len + 1 < sizeof(o->buf)) o->buf[o->len++] = (char)b; }\n' +
			'void *witty_osc_end(void *p, uint8_t term) {\n' +
			'  (void)term; Osc *o = (Osc*)p; o->buf[o->len] = 0;\n' +
			"  if (o->len > 2 && (o->buf[0] == '0' || o->buf[0] == '2') && o->buf[1] == ';') {\n" +
			'    snprintf(o->title, sizeof(o->title), "%s", o->buf + 2); o->valid = 1;\n' +
			'  }\n' + '  return o;\n' + '}\n' +
			'int32_t witty_osc_command_type(void *cmd) { return ((Osc*)cmd)->valid ? 1 : 0; }\n' +
			'bool witty_osc_command_data(void *cmd, int32_t k, void *out) {\n' +
			'  Osc *o = (Osc*)cmd; if (k != 1 || !o->valid) return false;\n' +
			'  *(const char**)out = o->title; return true;\n' + '}\n' +
			'bool witty_paste_is_safe(const char *data, size_t len) {\n' +
			"  for (size_t i = 0; i < len; i++) if (data[i] == '\\n') return false;\n" +
			'  return true;\n' + '}\n'
		os.write_file(c_path, c_src)!

		mut proc := os.new_process(cc)
		proc.set_args(['-shared', '-fPIC', '-o', so_path, c_path])
		proc.wait()
		code := proc.code
		proc.close()
		if code != 0 {
			return
		}

		os.setenv('VULPI_WITTY_VT_LIB', so_path, true)
		defer { os.unsetenv('VULPI_WITTY_VT_LIB') }

		mut vt := new_vt_engine(40, 6, 32, true)
		defer { vt.close() }
		info := vt.engine_info()
		assert info.backend == 'libwitty-vt'
		assert info.witty_vt_available
		assert info.abi_version == 'witty-vt-0.1.0 (abi 1.0.0)'
		assert info.library_path == so_path
		vt.feed('\x1b]0;Witty0017\x07\x1b[1mOK\x1b[0m'.bytes())
		snap := vt.snapshot('witty17', SnapshotOptions{
			include_cells: true
		})
		assert snap.title == 'Witty0017'
		assert snap.cells[0][0].bold
	}
}
