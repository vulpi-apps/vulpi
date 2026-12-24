// Module vulpi.plugins.single_instance provides per-user authenticated single-
// instance enforcement with automatic second-launch argument/cwd forwarding,
// main-window activation (X11, Wayland XDG activation token, macOS, Windows),
// and push-based deep-link integration without polling.
module single_instance

import crypto.sha256
import json2
import os
import sync
import time
import vulpi.plugins.deep_link
import vulpi.plugins.hosts

// single_instance_event_name is the bridge event pushed on second launch.
pub const single_instance_event_name = 'single-instance'

// max_payload_bytes caps a single forwarded second-instance message at 64 KiB.
pub const max_payload_bytes = 65536

// max_forwarded_args caps the number of forwarded arguments per launch.
pub const max_forwarded_args = 128

// max_arg_len caps each forwarded argument at 8 KiB.
pub const max_arg_len = 8192

// max_cwd_len caps the forwarded working directory string at 4 KiB.
pub const max_cwd_len = 4096

// SecondInstancePayload carries launch arguments, working directory, and
// optional Wayland activation token from a secondary process to the primary.
pub struct SecondInstancePayload {
pub:
	// args holds the CLI arguments passed to the secondary launch (excluding argv[0]).
	args []string
	// cwd holds the working directory of the secondary launch.
	cwd string
	// activation_token optionally carries `XDG_ACTIVATION_TOKEN` on Wayland.
	activation_token string
	// pid is the OS process ID of the secondary launch.
	pid int
}

// SecondInstanceCallback is invoked in the primary process when a second
// launch forwards its arguments and working directory.
pub type SecondInstanceCallback = fn (args []string, cwd string)

// PayloadCallback receives the full `SecondInstancePayload` (used by bridges/tests).
pub type PayloadCallback = fn (payload SecondInstancePayload)

// RejectedCallback is invoked when an oversize, malformed, or foreign-user message is dropped.
pub type RejectedCallback = fn (reason string)

// Config configures single-instance startup and forwarding behavior.
@[params]
pub struct Config {
pub:
	// app_id is the reverse-domain application identifier (e.g. `dev.vulpi.notes`).
	app_id string
	// args overrides the launch arguments to forward or inspect at cold start (defaults to `os.args[1..]`).
	args []string
	// has_explicit_args indicates `args` was explicitly provided (even if empty).
	has_explicit_args bool
	// cwd overrides the working directory to forward (defaults to `os.getwd()`).
	cwd string
	// focus_main_window focuses and restores the main window automatically on second launch.
	focus_main_window bool = true
	// on_second_instance is invoked when another instance forwards arguments and cwd.
	on_second_instance ?SecondInstanceCallback
	// deep_links optionally connects a `deep_link.Manager` so cold-start and forwarded
	// deep links are validated and pushed as `deep-link` events without polling.
	deep_links ?&deep_link.Manager
	// window_host optionally binds a `hosts.WindowHost` (such as `runtime.WebviewBackend`)
	// to restore and focus the primary window automatically.
	window_host ?hosts.WindowHost
	// socket_dir_override overrides the per-user socket directory (primarily for tests).
	socket_dir_override string
}

// Status describes the active single-instance state of this process.
pub struct Status {
pub:
	// active is true when single-instance mode has been started.
	active bool
	// is_primary is true when this process owns the per-user endpoint.
	is_primary bool
	// forwarded is true when this secondary process forwarded its launch to the primary.
	forwarded bool
	// app_id is the configured reverse-domain identifier.
	app_id string
}

// validate_app_id verifies a reverse-domain application identifier.
pub fn validate_app_id(app_id string) ! {
	if app_id.len < 3 || app_id.len > 128 || !app_id.contains('.') {
		return error('single_instance: expected a reverse-domain application identifier')
	}
	for part in app_id.split('.') {
		if part == '' {
			return error('single_instance: empty application identifier segment')
		}
		for ch in part {
			is_ok := (ch >= `a` && ch <= `z`) || (ch >= `0` && ch <= `9`) || ch == `_` || ch == `-`
			if !is_ok {
				return error('single_instance: invalid character in application identifier')
			}
		}
	}
}

// validate_payload enforces strict size, count, and NUL-byte limits before
// sending or delivering a `SecondInstancePayload`.
pub fn validate_payload(p SecondInstancePayload) ! {
	if p.args.len > max_forwarded_args {
		return error('single_instance: too many forwarded arguments (max ${max_forwarded_args})')
	}
	if p.cwd.len > max_cwd_len || p.cwd.contains('\x00') {
		return error('single_instance: invalid working directory')
	}
	if p.activation_token.len > 512 || p.activation_token.contains('\x00') {
		return error('single_instance: invalid activation token')
	}
	for arg in p.args {
		if arg.len > max_arg_len || arg.contains('\x00') {
			return error('single_instance: argument exceeds ${max_arg_len} bytes or contains NUL')
		}
	}
}

// encode_payload serializes and bounds-checks a `SecondInstancePayload`.
pub fn encode_payload(p SecondInstancePayload) !string {
	validate_payload(p)!
	wire := json2.encode(p) + '\n'
	if wire.len > max_payload_bytes {
		return error('single_instance: encoded payload exceeds ${max_payload_bytes} bytes')
	}
	return wire
}

// decode_payload parses and validates a framed wire message from a peer.
pub fn decode_payload(raw string, truncated bool) !SecondInstancePayload {
	if truncated {
		return error('oversize')
	}
	trimmed := raw.trim_space()
	if trimmed == '' {
		return error('empty')
	}
	if raw.len > max_payload_bytes {
		return error('oversize')
	}
	p := json2.decode[SecondInstancePayload](trimmed) or { return error('malformed') }
	validate_payload(p) or { return error('invalid_payload') }
	return p
}

// channel_dir returns the per-user directory for Unix sockets (0700).
pub fn channel_dir(override string) string {
	if override.trim_space() != '' {
		return override.trim_space()
	}
	$if linux {
		xdg := os.getenv('XDG_RUNTIME_DIR').trim_right('/')
		if xdg.len > 1 && xdg[0] == `/` {
			return '${xdg}/vulpi'
		}
	}
	$if darwin {
		tmp := os.getenv('TMPDIR').trim_right('/')
		if tmp.len > 1 && tmp[0] == `/` {
			return '${tmp}/vulpi-si-${os.getuid()}'
		}
	}
	$if !windows {
		return '/tmp/vulpi-si-${os.getuid()}'
	}
	return ''
}

// channel_name hashes `app_id` into a fixed-length socket/pipe name.
pub fn channel_name(app_id string) string {
	return 'si-' + sha256.hexhash(app_id)[..32]
}

// Manager owns the primary per-user listener thread (pushing events with zero
// polling) or forwards secondary launches to the running primary instance.
@[heap]
pub struct Manager {
mut:
	mu                sync.Mutex
	active            bool
	is_primary        bool
	forwarded         bool
	app_id            string
	focus_main_window bool = true
	handle            voidptr
	stop_flag         bool
	worker_running    bool
	worker_done       bool
	window_host       ?hosts.WindowHost
	deep_links        ?&deep_link.Manager
	callbacks         []SecondInstanceCallback
	payload_sinks     []PayloadCallback
	rejected_cbs      []RejectedCallback
	rejected_cnt      int
	last_activation   string
}

// new_manager creates an idle `Manager`. Call `start(cfg)` to claim ownership
// or forward to a running primary instance.
pub fn new_manager() &Manager {
	return &Manager{}
}

// attach_window_host binds a `hosts.WindowHost` so second launches restore and
// focus the main window automatically.
pub fn (mut m Manager) attach_window_host(host hosts.WindowHost) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.window_host = host
}

// attach_deep_links connects a `deep_link.Manager` so cold-start and forwarded
// deep links are validated and pushed automatically.
pub fn (mut m Manager) attach_deep_links(dl &deep_link.Manager) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.deep_links = unsafe { dl }
}

// on_second_instance registers a callback invoked with `(args, cwd)` when a
// second launch forwards to this primary instance.
pub fn (mut m Manager) on_second_instance(cb SecondInstanceCallback) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.callbacks << cb
}

// on_payload registers a full-payload sink (used by IPC adapters to push
// `single-instance` events to the webview).
pub fn (mut m Manager) on_payload(cb PayloadCallback) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.payload_sinks << cb
}

// on_rejected registers a callback notified when a foreign or oversize message is dropped.
pub fn (mut m Manager) on_rejected(cb RejectedCallback) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.rejected_cbs << cb
}

// status returns the current single-instance status snapshot.
pub fn (mut m Manager) status() Status {
	m.mu.lock()
	defer { m.mu.unlock() }
	return Status{
		active:     m.active
		is_primary: m.is_primary
		forwarded:  m.forwarded
		app_id:     m.app_id
	}
}

// last_activation_token returns the most recent Wayland `XDG_ACTIVATION_TOKEN`
// forwarded by a secondary launch.
pub fn (mut m Manager) last_activation_token() string {
	m.mu.lock()
	defer { m.mu.unlock() }
	return m.last_activation
}

// rejected_count returns how many malformed, oversize, or foreign-user messages were rejected.
pub fn (mut m Manager) rejected_count() int {
	m.mu.lock()
	defer { m.mu.unlock() }
	return m.rejected_cnt
}

// start attempts to claim primary instance ownership for `cfg.app_id`.
// - If primary: records cold-start deep links (if `deep_links` is connected)
//   and spawns the background listener thread so incoming launches are pushed
//   immediately without polling.
// - If secondary: forwards `(args, cwd, activation_token)` over the per-user
//   authenticated socket/pipe to the primary instance and returns
//   `Status{ active: true, is_primary: false, forwarded: true }`.
pub fn (mut m Manager) start(cfg Config) !Status {
	validate_app_id(cfg.app_id)!
	eff_args := if cfg.has_explicit_args { cfg.args.clone() } else { os.args[1..].clone() }
	eff_cwd := if cfg.cwd.trim_space() != '' { cfg.cwd } else { os.getwd() }
	dir := channel_dir(cfg.socket_dir_override)
	name := channel_name(cfg.app_id)

	m.mu.lock()
	m.app_id = cfg.app_id
	m.focus_main_window = cfg.focus_main_window
	if wh := cfg.window_host {
		m.window_host = wh
	}
	if dl := cfg.deep_links {
		m.deep_links = dl
	}
	if cb := cfg.on_second_instance {
		m.callbacks << cb
	}
	m.mu.unlock()

	handle, primary := native_si_listen(dir, name)!
	if primary {
		m.mu.lock()
		m.active = true
		m.is_primary = true
		m.forwarded = false
		m.handle = handle
		m.stop_flag = false
		m.worker_running = true
		m.worker_done = false
		dl_opt := m.deep_links
		m.mu.unlock()

		if mut dl := dl_opt {
			_ = dl.record_cold_start(eff_args)
		}
		spawn m.listener_loop()
		return m.status()
	}

	// Secondary instance: forward launch payload to running primary instance.
	payload := SecondInstancePayload{
		args:             eff_args
		cwd:              eff_cwd
		activation_token: os.getenv('XDG_ACTIVATION_TOKEN')
		pid:              os.getpid()
	}
	wire := encode_payload(payload)!
	native_si_send(dir, name, wire)!

	m.mu.lock()
	m.active = true
	m.is_primary = false
	m.forwarded = true
	m.mu.unlock()
	return m.status()
}

// close stops the background listener thread and releases the per-user endpoint.
pub fn (mut m Manager) close() {
	m.mu.lock()
	m.stop_flag = true
	was_running := m.worker_running
	m.mu.unlock()

	if was_running {
		for _ in 0 .. 100 {
			m.mu.lock()
			done := m.worker_done
			m.mu.unlock()
			if done {
				break
			}
			time.sleep(10 * time.millisecond)
		}
	}

	m.mu.lock()
	h := m.handle
	m.handle = unsafe { nil }
	m.active = false
	m.worker_running = false
	m.mu.unlock()
	if h != unsafe { nil } {
		native_si_close(h)
	}
}

fn (mut m Manager) listener_loop() {
	for {
		m.mu.lock()
		stop := m.stop_flag
		h := m.handle
		m.mu.unlock()
		if stop || h == unsafe { nil } {
			break
		}
		raw, flags, got := native_si_poll_take(h, 40)
		if !got {
			continue
		}
		if flags & 2 != 0 {
			m.record_rejected('foreign_peer')
			continue
		}
		payload := decode_payload(raw, flags & 1 != 0) or {
			m.record_rejected(err.msg())
			continue
		}
		m.deliver_second_instance(payload)
	}
	m.mu.lock()
	m.worker_done = true
	m.mu.unlock()
}

fn (mut m Manager) record_rejected(reason string) {
	m.mu.lock()
	m.rejected_cnt++
	cbs := m.rejected_cbs.clone()
	dl_opt := m.deep_links
	m.mu.unlock()
	if reason == 'foreign_peer' {
		if mut dl := dl_opt {
			dl.record_rejected('foreign_peer')
		}
	}
	for cb in cbs {
		cb(reason)
	}
}

// deliver_second_instance focuses the primary window (if enabled), pushes any
// declared deep links to `deep_links`, and invokes callbacks/sinks.
pub fn (mut m Manager) deliver_second_instance(payload SecondInstancePayload) {
	m.mu.lock()
	focus := m.focus_main_window
	wh_opt := m.window_host
	dl_opt := m.deep_links
	cbs := m.callbacks.clone()
	sinks := m.payload_sinks.clone()
	if payload.activation_token != '' {
		m.last_activation = payload.activation_token
	}
	m.mu.unlock()

	// Propagate Wayland XDG activation token before focusing the window.
	if payload.activation_token != '' {
		os.setenv('XDG_ACTIVATION_TOKEN', payload.activation_token, true)
	}
	if focus {
		if mut wh := wh_opt {
			wh.show_window(0) or {}
			wh.focus_window(0) or {}
		}
	}
	if mut dl := dl_opt {
		_ = dl.deliver_from_args(payload.args)
	}
	for cb in cbs {
		cb(payload.args, payload.cwd)
	}
	for sink in sinks {
		sink(payload)
	}
}
