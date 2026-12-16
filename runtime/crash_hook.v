// Panic and fatal-signal crash-hook primitive writing sanitized JSON crash
// envelopes and invoking registered `on_crash` handlers without leaking PII or
// credentials.
module runtime

import json2
import os
import sync
import time

$if !windows {
	#include <signal.h>

	fn C.signal(sig int, handler voidptr) voidptr
	fn C.raise(sig int) int
}

// CrashKind identifies the source of a captured crash report.
pub enum CrashKind {
	// panic marks a V runtime panic or explicit `record_crash` report.
	panic
	// fatal_signal marks an OS fatal signal (`SIGSEGV`, `SIGABRT`, `SIGILL`, `SIGFPE`, `SIGBUS`).
	fatal_signal
	// unhandled_error marks an explicit unhandled application error report.
	unhandled_error
}

// CrashReport is the sanitized crash envelope emitted to disk and `on_crash` handlers.
pub struct CrashReport {
pub:
	// schema_version identifies the crash envelope format (`vulpi.crash@1`).
	schema_version string = 'vulpi.crash@1'
	// kind classifies whether the crash was a panic, fatal signal, or unhandled error.
	kind CrashKind
	// signal_name holds the POSIX/OS signal name (e.g. `SIGSEGV`) when `kind == .fatal_signal`.
	signal_name string
	// signal_code holds the numeric OS signal code (`0` when not a signal).
	signal_code int
	// message holds the sanitized diagnostic summary (PII and secrets stripped).
	message string
	// app_name identifies the running application when configured.
	app_name string
	// app_version identifies the running application version when configured.
	app_version string
	// os_name identifies the host operating system (`linux`, `macos`, `windows`, etc.).
	os_name string
	// arch identifies the host CPU architecture (`amd64`, `arm64`, etc.).
	arch string
	// timestamp_unix is the UTC Unix timestamp in seconds when the crash occurred.
	timestamp_unix i64
	// pid is the operating system process identifier.
	pid int
}

// CrashHandler receives sanitized `CrashReport` envelopes when a crash is recorded.
pub type CrashHandler = fn (report CrashReport)

// CrashHookConfig configures crash envelope metadata and optional disk persistence.
pub struct CrashHookConfig {
pub:
	// app_name identifies the application in emitted `CrashReport` envelopes.
	app_name string = 'vulpi'
	// app_version identifies the application version in emitted `CrashReport` envelopes.
	app_version string
	// crash_dir optionally sets a directory where sanitized `.json` crash envelopes are persisted.
	crash_dir string
	// max_reports bounds retained crash envelope files inside `crash_dir` (`<= 0` disables pruning).
	max_reports int = 20
	// install_signal_handlers attaches fatal POSIX signal handlers when true.
	install_signal_handlers bool = true
}

struct CrashHookState {
mut:
	mu             sync.Mutex
	cfg            CrashHookConfig
	handlers       []CrashHandler
	signals_active bool
	report_seq     u64
}

const g_crash_state = &CrashHookState{}

// on_crash registers a crash callback invoked synchronously when a panic or
// fatal crash report is captured.
pub fn on_crash(handler CrashHandler) {
	mut st := unsafe { g_crash_state }
	st.mu.lock()
	st.handlers << handler
	st.mu.unlock()
}

// clear_crash_handlers removes all registered `on_crash` callbacks and disables
// native fatal-signal hooks.
pub fn clear_crash_handlers() {
	mut st := unsafe { g_crash_state }
	st.mu.lock()
	st.handlers.clear()
	signals_was_active := st.signals_active
	st.signals_active = false
	st.mu.unlock()
	if signals_was_active {
		restore_default_crash_signals()
	}
}

// configure_crash_hook applies `cfg` and, when `cfg.install_signal_handlers`
// is true, installs OS fatal-signal handlers (`SIGSEGV`, `SIGABRT`, `SIGILL`,
// `SIGFPE`, `SIGBUS` on POSIX platforms).
pub fn configure_crash_hook(cfg CrashHookConfig) ! {
	if cfg.crash_dir.trim_space() != '' {
		os.mkdir_all(cfg.crash_dir)!
	}
	mut st := unsafe { g_crash_state }
	st.mu.lock()
	st.cfg = cfg
	want_signals := cfg.install_signal_handlers
	already_active := st.signals_active
	if want_signals && !already_active {
		st.signals_active = true
	}
	st.mu.unlock()
	if want_signals && !already_active {
		install_crash_signal_handlers()
	}
}

// sanitize_crash_message strips local home paths, bearer tokens, and common
// secret key=value pairs from diagnostic text before persisting or emitting it.
pub fn sanitize_crash_message(raw string) string {
	mut out := raw.trim_space()
	if out == '' {
		return ''
	}
	home := os.home_dir()
	if home != '' {
		out = out.replace(home, '<HOME>')
	}
	// Redact `/home/<user>` or `/Users/<user>` or `C:\Users\<user>` segments.
	for prefix in ['/home/', '/Users/', 'C:\\Users\\', 'C:/Users/'] {
		for {
			idx := out.index(prefix) or { break }
			rest_start := idx + prefix.len
			mut end := rest_start
			for end < out.len {
				ch := out[end]
				if ch == `/` || ch == `\\` || ch == ` ` || ch == `\t` || ch == `\n`
					|| ch == `"` || ch == `'` || ch == `:` {
					break
				}
				end++
			}
			if end == rest_start {
				break
			}
			out = out[..idx] + '<USER_DIR>' + out[end..]
		}
	}
	// Redact common credential patterns (`Bearer <tok>`, `token=...`, `api_key=...`, `password=...`).
	for marker in ['Bearer ', 'bearer '] {
		mut scan := 0
		for scan < out.len {
			rel := out[scan..].index(marker) or { break }
			idx := scan + rel
			val_start := idx + marker.len
			mut end := val_start
			for end < out.len && out[end] !in [` `, `\t`, `\n`, `\r`, `"`, `'`, `;`, `,`] {
				end++
			}
			if end > val_start && out[val_start..end] != '<REDACTED>' {
				out = out[..idx] + 'Bearer <REDACTED>' + out[end..]
			}
			scan = idx + 'Bearer <REDACTED>'.len
		}
	}
	for key in ['token=', 'api_key=', 'apikey=', 'secret=', 'password='] {
		mut scan := 0
		for scan < out.len {
			lower := out.to_lower()
			rel := lower[scan..].index(key) or { break }
			idx := scan + rel
			val_start := idx + key.len
			mut end := val_start
			for end < out.len && out[end] !in [` `, `\t`, `\n`, `\r`, `"`, `'`, `&`, `;`, `,`] {
				end++
			}
			if end > val_start && out[val_start..end] != '<REDACTED>' {
				out = out[..val_start] + '<REDACTED>' + out[end..]
			}
			scan = val_start + '<REDACTED>'.len
		}
	}
	if out.len > 4096 {
		return out[..4096]
	}
	return out
}

// record_crash builds a sanitized `CrashReport`, optionally writes it to
// `cfg.crash_dir` (enforcing `cfg.max_reports`), and notifies registered
// `on_crash` handlers.
pub fn record_crash(kind CrashKind, signal_code int, message string) CrashReport {
	mut st := unsafe { g_crash_state }
	st.mu.lock()
	cfg := st.cfg
	handlers := st.handlers.clone()
	st.report_seq++
	seq := st.report_seq
	st.mu.unlock()

	now_ts := time.now().unix()
	pid := os.getpid()
	report := CrashReport{
		schema_version: 'vulpi.crash@1'
		kind:           kind
		signal_name:    if kind == .fatal_signal { crash_signal_name(signal_code) } else { '' }
		signal_code:    if kind == .fatal_signal { signal_code } else { 0 }
		message:        sanitize_crash_message(message)
		app_name:       cfg.app_name
		app_version:    cfg.app_version
		os_name:        os.user_os()
		arch:           current_crash_arch()
		timestamp_unix: now_ts
		pid:            pid
	}

	if cfg.crash_dir.trim_space() != '' {
		write_crash_envelope(cfg.crash_dir, seq, report, cfg.max_reports) or {}
	}
	for h in handlers {
		h(report)
	}
	return report
}

// list_crash_reports reads and decodes valid `CrashReport` JSON envelopes inside `crash_dir`.
pub fn list_crash_reports(crash_dir string) ![]CrashReport {
	if !os.is_dir(crash_dir) {
		return []CrashReport{}
	}
	mut names := os.ls(crash_dir)!
	names.sort()
	mut out := []CrashReport{}
	for name in names {
		if !name.starts_with('crash-') || !name.ends_with('.json') {
			continue
		}
		raw := os.read_file(os.join_path(crash_dir, name)) or { continue }
		if rep := json2.decode[CrashReport](raw) {
			out << rep
		}
	}
	return out
}

fn write_crash_envelope(crash_dir string, seq u64, report CrashReport, max_reports int) !string {
	os.mkdir_all(crash_dir)!
	fname := 'crash-${report.timestamp_unix}-${report.pid}-${seq:06}.json'
	full := os.join_path(crash_dir, fname)
	os.write_file(full, json2.encode(report, prettify: true, indent_string: '  '))!
	if max_reports > 0 {
		mut existing := os.ls(crash_dir) or { []string{} }
		mut envelopes := existing.filter(it.starts_with('crash-') && it.ends_with('.json'))
		envelopes.sort()
		for envelopes.len > max_reports {
			oldest := envelopes[0]
			envelopes.delete(0)
			os.rm(os.join_path(crash_dir, oldest)) or {}
		}
	}
	return full
}

fn crash_signal_name(sig int) string {
	return match sig {
		11 { 'SIGSEGV' }
		6 { 'SIGABRT' }
		4 { 'SIGILL' }
		8 { 'SIGFPE' }
		7, 10 { 'SIGBUS' }
		else { 'SIG(${sig})' }
	}
}

fn current_crash_arch() string {
	$if amd64 {
		return 'x86_64'
	} $else $if arm64 {
		return 'aarch64'
	} $else {
		return 'unknown'
	}
}

fn posix_crash_signal_handler(sig int) {
	_ = record_crash(.fatal_signal, sig, 'fatal signal ${crash_signal_name(sig)} received')
	$if !windows {
		unsafe {
			C.signal(sig, C.SIG_DFL)
			C.raise(sig)
		}
	}
}

fn install_crash_signal_handlers() {
	$if !windows {
		unsafe {
			C.signal(C.SIGSEGV, posix_crash_signal_handler)
			C.signal(C.SIGABRT, posix_crash_signal_handler)
			C.signal(C.SIGILL, posix_crash_signal_handler)
			C.signal(C.SIGFPE, posix_crash_signal_handler)
			C.signal(C.SIGBUS, posix_crash_signal_handler)
		}
	}
}

fn restore_default_crash_signals() {
	$if !windows {
		unsafe {
			C.signal(C.SIGSEGV, C.SIG_DFL)
			C.signal(C.SIGABRT, C.SIG_DFL)
			C.signal(C.SIGILL, C.SIG_DFL)
			C.signal(C.SIGFPE, C.SIG_DFL)
			C.signal(C.SIGBUS, C.SIG_DFL)
		}
	}
}
