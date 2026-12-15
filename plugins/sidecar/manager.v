// Concurrent streaming sidecar runner, interactive stdin, bounded cancellation
// tombstones, timeout deadlines, output caps, and shutdown lifecycle cleanup
// for `vulpi.plugins.sidecar`.
module sidecar

import sync
import time
import vulpi.capabilities
import vulpi.ipc
import vulpi.plugins.confinement

// default_max_output_bytes caps cumulative stdout+stderr bytes when omitted (16 MiB).
pub const default_max_output_bytes = u64(16 * 1024 * 1024)

// max_cancel_tombstones bounds the pre-spawn cancellation ring buffer (`KEPT_CANCELS`).
pub const max_cancel_tombstones = 16

// max_completed_history bounds retained exit records so memory remains bounded.
const max_completed_history = 64

// stream_read_chunk_bytes sets the per-read pipe chunk size (16 KiB).
const stream_read_chunk_bytes = 16384

// SidecarEventKind classifies a streaming event from an active sidecar process.
pub enum SidecarEventKind {
	// stdout delivers a chunk of standard output bytes.
	stdout
	// stderr delivers a chunk of standard error bytes.
	stderr
	// exit signals process termination with exit code and signal.
	exit
	// error signals launch failure, timeout, output cap, or cancellation.
	error
}

// SidecarStreamEvent carries one streamed frame from a running sidecar.
pub struct SidecarStreamEvent {
pub:
	// run_id identifies the sidecar execution instance.
	run_id string
	// channel_id identifies the target IPC/streaming channel.
	channel_id string
	// command is the registered sidecar command name.
	command string
	// kind classifies the event (`stdout`, `stderr`, `exit`, `error`).
	kind SidecarEventKind
	// chunk holds raw binary payload bytes for `.stdout` / `.stderr`.
	chunk []u8
	// text holds UTF-8 text when applicable.
	text string
	// exit_code carries the child exit code for `.exit`.
	exit_code int
	// signal carries the terminating POSIX signal (0 when exited normally).
	signal int
	// message carries the error description for `.error`.
	message string
	// code carries a machine-readable error code (`cancelled`, `timeout`, etc.).
	code string
}

// SidecarEmitFn receives asynchronous `SidecarStreamEvent` notifications.
pub type SidecarEmitFn = fn (ev SidecarStreamEvent)

// SidecarRunOptions configures one `SidecarManager.spawn_streaming` execution.
pub struct SidecarRunOptions {
pub:
	// run_id optionally specifies a caller correlation ID (auto-generated when empty).
	run_id string
	// channel_id optionally specifies the target channel ID (defaults to `run_id`).
	channel_id string
	// args supplies dynamic arguments validated against the profile's `arg_rules`.
	args []string
	// working_dir optionally overrides the profile working directory.
	working_dir string
	// timeout_ms applies an execution deadline in milliseconds (0 uses profile default).
	timeout_ms int
	// max_output_bytes caps cumulative stdout+stderr bytes (0 uses profile/default cap).
	max_output_bytes u64
	// grants optionally verifies `.path_arg` dynamic grants.
	grants &capabilities.GrantRegistry = unsafe { nil }
	// window_id identifies the requesting window when querying `grants`.
	window_id string = 'main'
	// channel optionally tracks backpressure credits on an `ipc.Channel`.
	channel &ipc.Channel = unsafe { nil }
	// confinement_override optionally overrides the profile `ConfinementPolicy` for
	// this run (e.g. dynamic per-run work/assets directories). Cannot weaken
	// `mandatory_confinement`, `allow_network`, or Seccomp/symlink protections.
	confinement_override ?confinement.ConfinementPolicy
	// env_override optionally adds or overrides environment variables merged onto
	// `build_clean_env(profile)` for this execution.
	env_override map[string]string
	// close_stdin_on_spawn closes the child stdin pipe immediately after launch
	// to deliver immediate EOF for non-interactive commands.
	close_stdin_on_spawn bool
}

// SidecarExitResult summarizes a completed, cancelled, or timed-out sidecar run.
pub struct SidecarExitResult {
pub:
	// run_id identifies the completed sidecar execution.
	run_id string
	// command is the registered sidecar command name.
	command string
	// pid is the OS process ID assigned during execution.
	pid int
	// exit_code is the process exit status (`-1` on internal error).
	exit_code int
	// signal is the terminating POSIX signal if signaled.
	signal int
	// cancelled reports whether `cancel_run` terminated the process.
	cancelled bool
	// timed_out reports whether `timeout_ms` expired and killed the process tree.
	timed_out bool
	// output_exceeded reports whether `max_output_bytes` truncated and killed the process.
	output_exceeded bool
	// bytes_stdout counts total streamed stdout bytes.
	bytes_stdout u64
	// bytes_stderr counts total streamed stderr bytes.
	bytes_stderr u64
	// error_msg holds any terminal failure description.
	error_msg string
}

// SidecarRunInfo describes a currently active sidecar run (`sidecar.list`).
pub struct SidecarRunInfo {
pub:
	// run_id is the unique run identifier.
	run_id string
	// command is the registered sidecar name.
	command string
	// channel_id is the associated channel ID.
	channel_id string
	// pid is the child OS process ID.
	pid int
}

@[heap]
struct ActiveRun {
	run_id     string
	channel_id string
	command    string
mut:
	child           SpawnedChild
	max_output      u64
	stdin_mu        &sync.Mutex = sync.new_mutex()
	io_mu           &sync.Mutex = sync.new_mutex()
	stdin_closed    bool
	exited          bool
	cancelled       bool
	timed_out       bool
	output_exceeded bool
	bytes_stdout    u64
	bytes_stderr    u64
	done_ch         chan SidecarExitResult = chan SidecarExitResult{cap: 1}
}

// SidecarManager supervises concurrent, confined, streaming sidecar processes
// with interactive stdin, backpressure/output caps, pre-spawn cancellation
// tombstones, process-tree kills, and unified shutdown cleanup.
@[heap]
pub struct SidecarManager {
mut:
	mu                &sync.Mutex = sync.new_mutex()
	reg               Registry
	next_seq          u64 = 1
	active            map[string]&ActiveRun
	completed         map[string]SidecarExitResult
	completed_order   []string
	cancel_tombstones []string
}

// new_sidecar_manager constructs a `SidecarManager` backed by `reg`.
pub fn new_sidecar_manager(reg Registry) &SidecarManager {
	return &SidecarManager{
		mu:  sync.new_mutex()
		reg: reg.clone()
	}
}

// registry returns a snapshot copy of the manager's registered sidecar profiles.
pub fn (mut m SidecarManager) registry() Registry {
	m.mu.lock()
	defer { m.mu.unlock() }
	return m.reg.clone()
}

// set_registry replaces the manager's sidecar `Registry`.
pub fn (mut m SidecarManager) set_registry(reg Registry) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.reg = reg.clone()
}

// register_profile registers an additional `SidecarProfile` on `m`.
pub fn (mut m SidecarManager) register_profile(profile SidecarProfile) ! {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.reg.register_profile(profile)!
}

fn (mut m SidecarManager) push_tombstone_locked(id string) {
	if id in m.cancel_tombstones {
		return
	}
	m.cancel_tombstones << id
	for m.cancel_tombstones.len > max_cancel_tombstones {
		m.cancel_tombstones.delete(0)
	}
}

fn (mut m SidecarManager) consume_tombstone_locked(id string) bool {
	for idx, item in m.cancel_tombstones {
		if item == id {
			m.cancel_tombstones.delete(idx)
			return true
		}
	}
	return false
}

fn (mut m SidecarManager) record_completed_locked(res SidecarExitResult) {
	m.completed[res.run_id] = res
	m.completed_order << res.run_id
	for m.completed_order.len > max_completed_history {
		oldest := m.completed_order[0]
		m.completed_order.delete(0)
		m.completed.delete(oldest)
	}
}

// cancel_tombstone_count returns the number of queued pre-spawn cancellations
// (bounded by `max_cancel_tombstones`).
pub fn (mut m SidecarManager) cancel_tombstone_count() int {
	m.mu.lock()
	defer { m.mu.unlock() }
	return m.cancel_tombstones.len
}

// spawn_streaming launches registered sidecar `name` asynchronously under OS
// confinement, streaming `.stdout`, `.stderr`, `.exit`, and `.error` events
// to `emit`, and returns the assigned `run_id`.
pub fn (mut m SidecarManager) spawn_streaming(name string, opts SidecarRunOptions, emit SidecarEmitFn) !string {
	m.mu.lock()
	mut run_id := opts.run_id.trim_space()
	if run_id == '' {
		run_id = 'sidecar-${m.next_seq}'
		m.next_seq++
	}
	if run_id in m.active {
		m.mu.unlock()
		return error('vulpi.plugins.sidecar: duplicate active run_id "${run_id}"')
	}
	if m.consume_tombstone_locked(run_id) {
		m.mu.unlock()
		if emit != unsafe { nil } {
			emit(SidecarStreamEvent{
				run_id:     run_id
				channel_id: if opts.channel_id != '' { opts.channel_id } else { run_id }
				command:    name
				kind:       .error
				message:    'sidecar run "${run_id}" cancelled before spawn'
				code:       'cancelled'
			})
		}
		return error('vulpi.plugins.sidecar: run "${run_id}" was cancelled before spawn')
	}
	prof := m.reg.profile(name) or {
		m.mu.unlock()
		return err
	}
	m.mu.unlock()

	channel_id := if opts.channel_id.trim_space() != '' {
		opts.channel_id.trim_space()
	} else {
		run_id
	}

	if prof.expected_sha256.trim_space() != '' {
		verify_file_sha256(prof.executable, prof.expected_sha256)!
	}
	if prof.payload_dir != '' {
		verify_payload(prof, prof.payload_dir)!
	}

	argv := validate_dynamic_args(prof, opts.args, ArgValidationOptions{
		grants:    opts.grants
		window_id: opts.window_id
	})!

	mut working_dir := prof.working_dir
	if opts.working_dir.trim_space() != '' {
		raw_wd := opts.working_dir.trim_space()
		if raw_wd.contains('\0') {
			return error('vulpi.plugins.sidecar: invalid working_dir')
		}
		cleaned_wd := capabilities.clean_grant_path(raw_wd)!
		if prof.working_dir != '' && cleaned_wd != prof.working_dir {
			return error('vulpi.plugins.sidecar: working_dir override denied by profile')
		}
		if prof.working_dir == '' {
			if isnil(opts.grants) {
				return error('vulpi.plugins.sidecar: working_dir override requires GrantRegistry')
			}
			mut gr := unsafe { opts.grants }
			if !gr.check(cleaned_wd, .read, opts.window_id) {
				return error('vulpi.plugins.sidecar: working_dir denied by grant registry: "${cleaned_wd}"')
			}
		}
		working_dir = cleaned_wd
	}

	env := build_clean_env_with_overrides(prof, opts.env_override)!
	max_out := if opts.max_output_bytes > 0 {
		opts.max_output_bytes
	} else if prof.max_output_bytes > 0 {
		prof.max_output_bytes
	} else {
		default_max_output_bytes
	}
	timeout_ms := if opts.timeout_ms > 0 { opts.timeout_ms } else { prof.default_timeout_ms }

	mut policy := prof.confinement
	if ov := opts.confinement_override {
		confinement.validate_policy(ov)!
		if prof.mandatory_confinement && !ov.mandatory {
			return error('vulpi.plugins.sidecar: confinement_override cannot disable mandatory confinement')
		}
		if ov.allow_network != prof.confinement.allow_network {
			return error('vulpi.plugins.sidecar: confinement_override cannot change allow_network')
		}
		if (prof.confinement.deny_raw_sockets && !ov.deny_raw_sockets)
			|| (prof.confinement.deny_ptrace && !ov.deny_ptrace)
			|| (prof.confinement.deny_symlinks && !ov.deny_symlinks)
			|| (prof.confinement.strict_seccomp && !ov.strict_seccomp) {
			return error('vulpi.plugins.sidecar: confinement_override cannot weaken profile confinement protections')
		}
		policy = ov
	}
	if prof.mandatory_confinement && !policy.mandatory {
		policy = confinement.ConfinementPolicy{
			...policy
			mandatory: true
		}
	}

	child := platform_spawn_confined(SpawnProcessConfig{
		executable:            prof.executable
		args:                  argv
		env:                   env
		working_dir:           working_dir
		confinement:           policy
		mandatory_confinement: prof.mandatory_confinement
		allow_system_runtime:  prof.allow_system_runtime
	})!

	mut run := &ActiveRun{
		run_id:       run_id
		channel_id:   channel_id
		command:      name
		child:        child
		max_output:   max_out
		stdin_closed: opts.close_stdin_on_spawn
	}
	if opts.close_stdin_on_spawn {
		platform_close_stdin(mut run.child)
	}

	m.mu.lock()
	if m.consume_tombstone_locked(run_id) {
		m.mu.unlock()
		platform_terminate_tree(&run.child) or {}
		_ = platform_wait_child(&run.child) or { ChildWaitOutcome{} }
		platform_release_child(mut run.child)
		return error('vulpi.plugins.sidecar: run "${run_id}" was cancelled')
	}
	m.active[run_id] = run
	m.mu.unlock()

	out_done := chan bool{cap: 1}
	err_done := chan bool{cap: 1}
	spawn read_sidecar_pipe(mut run, true, emit, opts.channel, out_done)
	spawn read_sidecar_pipe(mut run, false, emit, opts.channel, err_done)
	spawn supervise_sidecar_run(mut m, mut run, timeout_ms, emit, out_done, err_done)

	return run_id
}

fn build_clean_env_with_overrides(profile SidecarProfile, env_override map[string]string) ![]string {
	base := build_clean_env(profile)
	if env_override.len == 0 {
		return base
	}
	mut env_map := map[string]string{}
	for entry in base {
		if eq := entry.index('=') {
			env_map[entry[..eq]] = entry[eq + 1..]
		}
	}
	for k, v in env_override {
		key := k.trim_space()
		if key == '' || k != key || k.contains('=') || k.contains('\0') || v.contains('\0') {
			return error('vulpi.plugins.sidecar: invalid env_override entry "${k}"')
		}
		upper := key.to_upper()
		if upper in ['LD_PRELOAD', 'LD_AUDIT', 'DYLD_INSERT_LIBRARIES'] {
			return error('vulpi.plugins.sidecar: disallowed env_override key "${key}"')
		}
		env_map[key] = v
	}
	mut keys := env_map.keys()
	keys.sort()
	mut out := []string{cap: keys.len}
	for k in keys {
		out << '${k}=${env_map[k]}'
	}
	return out
}

fn read_sidecar_pipe(mut run ActiveRun, is_stdout bool, emit SidecarEmitFn, ch &ipc.Channel, done_ch chan bool) {
	defer { done_ch <- true }
	mut buf := []u8{len: stream_read_chunk_bytes}
	kind := if is_stdout { SidecarEventKind.stdout } else { SidecarEventKind.stderr }
	for {
		n := if is_stdout {
			platform_read_stdout(&run.child, mut buf)
		} else {
			platform_read_stderr(&run.child, mut buf)
		}
		if n <= 0 {
			break
		}
		mut chunk := buf[..n].clone()
		mut hit_cap := false
		mut emit_cap_err := false

		run.io_mu.lock()
		if run.output_exceeded {
			run.io_mu.unlock()
			continue
		}
		used := run.bytes_stdout + run.bytes_stderr
		if used >= run.max_output {
			chunk = []u8{}
			run.output_exceeded = true
			hit_cap = true
			emit_cap_err = true
		} else {
			rem := run.max_output - used
			if u64(chunk.len) > rem {
				chunk = chunk[..int(rem)].clone()
				run.output_exceeded = true
				hit_cap = true
				emit_cap_err = true
			}
			if is_stdout {
				run.bytes_stdout += u64(chunk.len)
			} else {
				run.bytes_stderr += u64(chunk.len)
			}
		}
		run.io_mu.unlock()

		if chunk.len > 0 {
			if !isnil(ch) {
				mut mut_ch := unsafe { ch }
				if mut_ch.is_cancelled() {
					run.io_mu.lock()
					run.cancelled = true
					run.io_mu.unlock()
					platform_terminate_tree(&run.child) or {}
					break
				}
				// Wait briefly if channel credits are temporarily exhausted (backpressure).
				mut waits := 0
				for mut_ch.available_credits() <= 0 && !mut_ch.is_closed() && waits < 50 {
					run.io_mu.lock()
					stop := run.cancelled || run.timed_out || run.output_exceeded
					run.io_mu.unlock()
					if stop {
						break
					}
					time.sleep(2 * time.millisecond)
					waits++
				}
				mut_ch.send_data(chunk.bytestr()) or {}
			}
			if emit != unsafe { nil } {
				emit(SidecarStreamEvent{
					run_id:     run.run_id
					channel_id: run.channel_id
					command:    run.command
					kind:       kind
					chunk:      chunk
					text:       chunk.bytestr()
				})
			}
		}
		if hit_cap {
			if emit_cap_err && emit != unsafe { nil } {
				emit(SidecarStreamEvent{
					run_id:     run.run_id
					channel_id: run.channel_id
					command:    run.command
					kind:       .error
					message:    'sidecar output exceeded max_output_bytes (${run.max_output})'
					code:       'output_limit'
				})
			}
			platform_terminate_tree(&run.child) or {}
			break
		}
	}
}

fn supervise_sidecar_run(mut m SidecarManager, mut run ActiveRun, timeout_ms int, emit SidecarEmitFn, out_done chan bool, err_done chan bool) {
	wait_ch := chan ChildWaitOutcome{cap: 1}
	spawn fn (child SpawnedChild, out chan ChildWaitOutcome) {
		outcome := platform_wait_child(&child) or {
			out <- ChildWaitOutcome{
				exit_code: -1
			}
			return
		}
		out <- outcome
	}(run.child, wait_ch)

	mut outcome := ChildWaitOutcome{}
	mut timed_out := false
	if timeout_ms > 0 {
		select {
			res := <-wait_ch {
				outcome = res
			}
			timeout_ms * time.millisecond {
				timed_out = true
				run.io_mu.lock()
				run.timed_out = true
				run.io_mu.unlock()
				platform_terminate_tree(&run.child) or {}
				if emit != unsafe { nil } {
					emit(SidecarStreamEvent{
						run_id:     run.run_id
						channel_id: run.channel_id
						command:    run.command
						kind:       .error
						message:    'sidecar timed out after ${timeout_ms}ms'
						code:       'timeout'
					})
				}
				outcome = <-wait_ch
			}
		}
	} else {
		outcome = <-wait_ch
	}

	_ = <-out_done
	_ = <-err_done

	run.stdin_mu.lock()
	run.exited = true
	platform_close_stdin(mut run.child)
	run.stdin_mu.unlock()

	run.io_mu.lock()
	was_cancelled := run.cancelled
	was_output_exceeded := run.output_exceeded
	b_out := run.bytes_stdout
	b_err := run.bytes_stderr
	run.io_mu.unlock()

	mut err_msg := ''
	if timed_out {
		err_msg = 'sidecar timed out after ${timeout_ms}ms'
	} else if was_output_exceeded {
		err_msg = 'sidecar output exceeded max_output_bytes (${run.max_output})'
	} else if was_cancelled {
		err_msg = 'sidecar run "${run.run_id}" cancelled'
	}

	final_res := SidecarExitResult{
		run_id:          run.run_id
		command:         run.command
		pid:             run.child.pid
		exit_code:       outcome.exit_code
		signal:          outcome.signal
		cancelled:       was_cancelled
		timed_out:       timed_out
		output_exceeded: was_output_exceeded
		bytes_stdout:    b_out
		bytes_stderr:    b_err
		error_msg:       err_msg
	}

	m.mu.lock()
	m.active.delete(run.run_id)
	m.record_completed_locked(final_res)
	m.mu.unlock()

	platform_release_child(mut run.child)

	if emit != unsafe { nil } {
		if !timed_out && !was_output_exceeded && !was_cancelled {
			emit(SidecarStreamEvent{
				run_id:     run.run_id
				channel_id: run.channel_id
				command:    run.command
				kind:       .exit
				exit_code:  outcome.exit_code
				signal:     outcome.signal
			})
		} else if was_cancelled {
			emit(SidecarStreamEvent{
				run_id:     run.run_id
				channel_id: run.channel_id
				command:    run.command
				kind:       .error
				message:    err_msg
				code:       'cancelled'
			})
		}
	}

	run.done_ch <- final_res
}

// write_stdin writes raw bytes to an active sidecar's standard input pipe.
pub fn (mut m SidecarManager) write_stdin(run_id string, data []u8) !int {
	m.mu.lock()
	mut run := m.active[run_id] or {
		m.mu.unlock()
		return error('vulpi.plugins.sidecar: unknown or finished run_id "${run_id}"')
	}
	m.mu.unlock()

	run.stdin_mu.lock()
	defer { run.stdin_mu.unlock() }
	if run.exited || run.stdin_closed {
		return error('vulpi.plugins.sidecar: stdin is already closed for "${run_id}"')
	}
	return platform_write_pipe(&run.child, data)
}

// close_stdin closes an active sidecar's standard input pipe so EOF is delivered.
pub fn (mut m SidecarManager) close_stdin(run_id string) ! {
	m.mu.lock()
	mut run := m.active[run_id] or {
		m.mu.unlock()
		return error('vulpi.plugins.sidecar: unknown or finished run_id "${run_id}"')
	}
	m.mu.unlock()

	run.stdin_mu.lock()
	defer { run.stdin_mu.unlock() }
	run.stdin_closed = true
	platform_close_stdin(mut run.child)
}

// cancel_run terminates an active sidecar process tree (pgid / Job Object) or
// records a pre-spawn tombstone in the bounded `max_cancel_tombstones` ring buffer.
pub fn (mut m SidecarManager) cancel_run(run_id string) bool {
	id := run_id.trim_space()
	if id == '' {
		return false
	}
	m.mu.lock()
	if mut run := m.active[id] {
		m.mu.unlock()
		run.io_mu.lock()
		run.cancelled = true
		run.io_mu.unlock()

		run.stdin_mu.lock()
		run.stdin_closed = true
		platform_close_stdin(mut run.child)
		run.stdin_mu.unlock()

		platform_terminate_tree(&run.child) or {}
		return true
	}
	if id in m.completed {
		m.mu.unlock()
		return false
	}
	m.push_tombstone_locked(id)
	m.mu.unlock()
	return true
}

// wait_run blocks until `run_id` exits (returning its `SidecarExitResult`).
pub fn (mut m SidecarManager) wait_run(run_id string) !SidecarExitResult {
	m.mu.lock()
	if res := m.completed[run_id] {
		m.mu.unlock()
		return res
	}
	mut run := m.active[run_id] or {
		m.mu.unlock()
		return error('vulpi.plugins.sidecar: unknown run_id "${run_id}"')
	}
	m.mu.unlock()

	res := <-run.done_ch
	// Re-queue if another waiter shares `done_ch` before seeing `m.completed`.
	select {
		run.done_ch <- res {
		}
		else {
		}
	}
	return res
}

// active_runs returns snapshots of all currently running sidecar processes.
pub fn (mut m SidecarManager) active_runs() []SidecarRunInfo {
	m.mu.lock()
	defer { m.mu.unlock() }
	mut out := []SidecarRunInfo{cap: m.active.len}
	for _, run in m.active {
		out << SidecarRunInfo{
			run_id:     run.run_id
			command:    run.command
			channel_id: run.channel_id
			pid:        run.child.pid
		}
	}
	return out
}

// cancel_all terminates every active sidecar process tree without blocking.
pub fn (mut m SidecarManager) cancel_all() {
	m.mu.lock()
	mut ids := []string{cap: m.active.len}
	for id, _ in m.active {
		ids << id
	}
	m.mu.unlock()
	for id in ids {
		m.cancel_run(id)
	}
}

// shutdown cancels all active sidecar process trees and waits for their
// supervisor/reader goroutines to finish releasing OS handles.
pub fn (mut m SidecarManager) shutdown() {
	m.mu.lock()
	mut runs := []&ActiveRun{cap: m.active.len}
	for _, run in m.active {
		runs << run
	}
	m.mu.unlock()
	for run in runs {
		m.cancel_run(run.run_id)
	}
	for run in runs {
		_ = m.wait_run(run.run_id) or { SidecarExitResult{} }
	}
}

// cleanup_hook returns a zero-argument callback suitable for registering with
// `runtime.WebviewBackend.on_cleanup` / `runtime.App.on_shutdown`.
pub fn (mut m SidecarManager) cleanup_hook() fn () {
	mut mgr_ptr := m
	return fn [mut mgr_ptr] () {
		mgr_ptr.shutdown()
	}
}
