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

// default_max_stdin_queue_bytes caps queued per-run stdin bytes when omitted (1 MiB).
pub const default_max_stdin_queue_bytes = u64(1024 * 1024)

// StdinQueueFullError is returned when a non-blocking `write_stdin` call would
// exceed the run's bounded `max_stdin_queue_bytes` limit.
pub struct StdinQueueFullError {
	Error
pub:
	run_id       string
	queued_bytes u64
	limit_bytes  u64
	message      string
}

// msg returns the human-readable stdin queue full error message.
pub fn (e StdinQueueFullError) msg() string {
	return e.message
}

// StdinWriteTimeoutError is returned when `write_stdin_with_timeout` expires
// before sufficient queue capacity becomes available.
pub struct StdinWriteTimeoutError {
	Error
pub:
	run_id     string
	timeout_ms int
	message    string
}

// msg returns the human-readable stdin write timeout error message.
pub fn (e StdinWriteTimeoutError) msg() string {
	return e.message
}

// max_cancel_tombstones bounds the pre-spawn cancellation ring buffer (`KEPT_CANCELS`).
pub const max_cancel_tombstones = 16

// max_completed_history bounds retained exit records so memory remains bounded.
const max_completed_history = 64

// default_drain_timeout_ms bounds pipe draining after child exit, timeout, or cancel.
const default_drain_timeout_ms = 250

// default_shutdown_timeout_ms bounds `SidecarManager.shutdown()` wait time.
const default_shutdown_timeout_ms = 3000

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

// SidecarEndReason classifies the terminal outcome of a sidecar execution.
pub enum SidecarEndReason {
	exited
	timed_out
	output_exceeded
	cancelled
	spawn_failed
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
	// end_reason classifies terminal `.exit` / `.error` events.
	end_reason SidecarEndReason = .exited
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
	// code carries a machine-readable error code (`cancelled`, `timeout`, `output_limit`, `spawn_failed`, etc.).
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
	// max_stdin_queue_bytes caps queued interactive stdin bytes per run
	// (0 uses `default_max_stdin_queue_bytes`, 1 MiB). Writes that would exceed
	// this limit fail immediately with `StdinQueueFullError` unless a timeout is supplied.
	max_stdin_queue_bytes u64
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
	// kill_pgid_on_exit terminates the child's process group after normal exit
	// (default true) so detached grandchildren cannot outlive the run.
	kill_pgid_on_exit bool = true
	// kill_on_parent_exit installs Linux `PR_SET_PDEATHSIG` (`SIGKILL`) on the child.
	kill_on_parent_exit bool
	// drain_timeout_ms bounds pipe draining after exit, timeout, or cancel (default 250ms).
	drain_timeout_ms int = default_drain_timeout_ms
	// pre_exec_fn optionally specifies an async-signal-safe C hook (`int fn(void *ctx)`)
	// invoked in the POSIX child before Landlock/Seccomp/execve.
	pre_exec_fn voidptr = unsafe { nil }
	// pre_exec_ctx is passed as the opaque context pointer to `pre_exec_fn`.
	pre_exec_ctx voidptr = unsafe { nil }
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
	// end_reason classifies why the sidecar run terminated.
	end_reason SidecarEndReason = .exited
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
	run_id                string
	channel_id            string
	command               string
	kill_pgid_on_exit     bool = true
	drain_timeout_ms      int  = default_drain_timeout_ms
	max_stdin_queue_bytes u64  = default_max_stdin_queue_bytes
mut:
	child                SpawnedChild
	max_output           u64
	stdin_mu             &sync.Mutex = sync.new_mutex()
	io_mu                &sync.Mutex = sync.new_mutex()
	reap_mu              &sync.Mutex = sync.new_mutex()
	stdin_queue          [][]u8
	stdin_queued_bytes   u64
	stdin_closing        bool
	stdin_closed         bool
	stdin_writer_started bool
	stdin_abort_flag     i32
	stdin_err            string
	stdin_wake           chan bool = chan bool{cap: 1}
	stdin_space_ch       chan bool = chan bool{cap: 1}
	stdin_writer_done    chan bool = chan bool{cap: 1}
	exited               bool
	reaped               bool
	wait_outcome         ChildWaitOutcome
	cancelled            bool
	cancel_flag          i32
	stop_read_flag       i32
	timed_out            bool
	output_exceeded      bool
	bytes_stdout         u64
	bytes_stderr         u64
	done_ch              chan SidecarExitResult = chan SidecarExitResult{cap: 1}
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
	reserved          map[string]bool
	shutting_down     bool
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

// terminate_run_tree signals the child process tree only while the child has not
// yet been reaped, preventing any signal delivery to a recycled PID/PGID.
fn terminate_run_tree(mut run ActiveRun) {
	run.reap_mu.lock()
	defer { run.reap_mu.unlock() }
	if run.reaped {
		return
	}
	platform_terminate_tree(&run.child) or {}
}

// reap_run_child optionally terminates the child's process group while the child
// is still un-reaped (pinned in the process table), then reaps it exactly once.
fn reap_run_child(mut run ActiveRun, signal_group_before_reap bool) ChildWaitOutcome {
	run.reap_mu.lock()
	defer { run.reap_mu.unlock() }
	if run.reaped {
		return run.wait_outcome
	}
	if signal_group_before_reap {
		platform_terminate_tree(&run.child) or {}
	}
	outcome := platform_reap_child(&run.child) or {
		ChildWaitOutcome{
			exit_code: -1
		}
	}
	run.reaped = true
	run.wait_outcome = outcome
	return outcome
}

// spawn_streaming launches registered sidecar `name` asynchronously under OS
// confinement, streaming `.stdout`, `.stderr`, `.exit`, and `.error` events
// to `emit`, and returns the assigned `run_id`.
pub fn (mut m SidecarManager) spawn_streaming(name string, opts SidecarRunOptions, emit SidecarEmitFn) !string {
	m.mu.lock()
	if m.shutting_down {
		m.mu.unlock()
		return error('vulpi.plugins.sidecar: manager is shutting down')
	}
	mut run_id := opts.run_id.trim_space()
	if run_id == '' {
		run_id = 'sidecar-${m.next_seq}'
		m.next_seq++
	}
	if run_id in m.active || run_id in m.reserved {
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
				end_reason: .cancelled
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
	m.reserved[run_id] = true
	m.mu.unlock()

	mut committed := false
	defer {
		if !committed {
			m.mu.lock()
			m.reserved.delete(run_id)
			m.mu.unlock()
		}
	}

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
			|| (prof.confinement.deny_unix_sockets && !ov.deny_unix_sockets)
			|| (prof.confinement.deny_ptrace && !ov.deny_ptrace)
			|| (prof.confinement.deny_symlinks && !ov.deny_symlinks)
			|| (prof.confinement.isolate_ipc && !ov.isolate_ipc)
			|| (!prof.confinement.allow_read_dir_on_lib && ov.allow_read_dir_on_lib)
			|| (prof.confinement.strict_seccomp && !ov.strict_seccomp) {
			return error('vulpi.plugins.sidecar: confinement_override cannot weaken profile confinement protections')
		}
		for sc in prof.confinement.extra_denied_syscalls {
			if sc !in ov.extra_denied_syscalls {
				return error('vulpi.plugins.sidecar: confinement_override cannot remove extra_denied_syscalls')
			}
		}
		policy = ov
	}
	if prof.mandatory_confinement && !policy.mandatory {
		policy = confinement.ConfinementPolicy{
			...policy
			mandatory: true
		}
	}

	spawn_cfg := SpawnProcessConfig{
		executable:            prof.executable
		args:                  argv
		env:                   env
		working_dir:           working_dir
		confinement:           policy
		mandatory_confinement: prof.mandatory_confinement
		allow_system_runtime:  prof.allow_system_runtime
	}
	child := $if linux || macos {
		platform_spawn_confined_nix(spawn_cfg, opts.kill_on_parent_exit, opts.pre_exec_fn,
			opts.pre_exec_ctx) or {
			if emit != unsafe { nil } {
				emit(SidecarStreamEvent{
					run_id:     run_id
					channel_id: channel_id
					command:    name
					kind:       .error
					end_reason: .spawn_failed
					message:    err.msg()
					code:       'spawn_failed'
				})
			}
			return err
		}
	} $else {
		platform_spawn_confined(spawn_cfg) or {
			if emit != unsafe { nil } {
				emit(SidecarStreamEvent{
					run_id:     run_id
					channel_id: channel_id
					command:    name
					kind:       .error
					end_reason: .spawn_failed
					message:    err.msg()
					code:       'spawn_failed'
				})
			}
			return err
		}
	}

	drain_ms := if opts.drain_timeout_ms > 0 {
		opts.drain_timeout_ms
	} else {
		default_drain_timeout_ms
	}
	max_stdin_q := if opts.max_stdin_queue_bytes > 0 {
		opts.max_stdin_queue_bytes
	} else {
		default_max_stdin_queue_bytes
	}
	mut run := &ActiveRun{
		run_id:                run_id
		channel_id:            channel_id
		command:               name
		kill_pgid_on_exit:     opts.kill_pgid_on_exit
		drain_timeout_ms:      drain_ms
		max_stdin_queue_bytes: max_stdin_q
		child:                 child
		max_output:            max_out
		stdin_closing:         opts.close_stdin_on_spawn
		stdin_closed:          opts.close_stdin_on_spawn
	}
	if opts.close_stdin_on_spawn {
		platform_close_stdin(mut run.child)
	}

	m.mu.lock()
	if m.shutting_down || m.consume_tombstone_locked(run_id) {
		was_shutdown := m.shutting_down
		m.reserved.delete(run_id)
		committed = true
		m.mu.unlock()
		terminate_run_tree(mut run)
		_ = reap_run_child(mut run, true)
		platform_release_child(mut run.child)
		if emit != unsafe { nil } {
			emit(SidecarStreamEvent{
				run_id:     run_id
				channel_id: channel_id
				command:    name
				kind:       .error
				end_reason: .cancelled
				message:    if was_shutdown {
					'sidecar run "${run_id}" cancelled during manager shutdown'
				} else {
					'sidecar run "${run_id}" was cancelled'
				}
				code:       'cancelled'
			})
		}
		return error(if was_shutdown {
			'vulpi.plugins.sidecar: manager is shutting down'
		} else {
			'vulpi.plugins.sidecar: run "${run_id}" was cancelled'
		})
	}
	m.reserved.delete(run_id)
	m.active[run_id] = run
	committed = true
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

fn write_pipe_cancellable(child &SpawnedChild, data []u8, cancelled &i32) !int {
	$if linux || macos || windows {
		return platform_write_pipe_cancellable(child, data, cancelled)
	} $else {
		return platform_write_pipe(child, data)
	}
}

fn signal_chan_nb(ch chan bool) {
	select {
		ch <- true {
		}
		else {
		}
	}
}

// stdin_writer_loop drains a run's bounded stdin queue in FIFO order onto the
// child's non-blocking/overlapped stdin pipe and closes the pipe once drained
// (after `close_stdin`) or immediately on abort/cancel/exit.
fn stdin_writer_loop(mut run ActiveRun) {
	defer {
		run.stdin_mu.lock()
		if !run.stdin_closed {
			run.stdin_closed = true
			platform_close_stdin(mut run.child)
		}
		run.stdin_queue.clear()
		run.stdin_queued_bytes = 0
		run.stdin_mu.unlock()
		signal_chan_nb(run.stdin_space_ch)
		run.stdin_writer_done <- true
	}
	for {
		run.stdin_mu.lock()
		if run.stdin_abort_flag != 0 || run.cancel_flag != 0 || run.exited {
			run.stdin_mu.unlock()
			return
		}
		if run.stdin_queue.len == 0 {
			if run.stdin_closing {
				run.stdin_mu.unlock()
				return
			}
			run.stdin_mu.unlock()
			_ = <-run.stdin_wake
			continue
		}
		chunk := run.stdin_queue[0]
		run.stdin_queue.delete(0)
		run.stdin_mu.unlock()

		mut off := 0
		for off < chunk.len {
			if run.stdin_abort_flag != 0 || run.cancel_flag != 0 {
				return
			}
			end := if off + 16384 < chunk.len { off + 16384 } else { chunk.len }
			slice := chunk[off..end]
			written := write_pipe_cancellable(&run.child, slice, &run.stdin_abort_flag) or {
				run.stdin_mu.lock()
				if run.stdin_err == '' {
					run.stdin_err = err.msg()
				}
				run.stdin_mu.unlock()
				return
			}
			if written <= 0 {
				break
			}
			off += written
			run.stdin_mu.lock()
			if run.stdin_queued_bytes >= u64(written) {
				run.stdin_queued_bytes -= u64(written)
			} else {
				run.stdin_queued_bytes = 0
			}
			run.stdin_mu.unlock()
			signal_chan_nb(run.stdin_space_ch)
		}
	}
}

fn read_stdout_cancellable(child &SpawnedChild, mut buf []u8, stop_flag &i32) int {
	$if linux || macos {
		return platform_read_stdout_cancellable(child, mut buf, stop_flag)
	} $else {
		return platform_read_stdout(child, mut buf)
	}
}

fn read_stderr_cancellable(child &SpawnedChild, mut buf []u8, stop_flag &i32) int {
	$if linux || macos {
		return platform_read_stderr_cancellable(child, mut buf, stop_flag)
	} $else {
		return platform_read_stderr(child, mut buf)
	}
}

// Utf8StreamDecoder incrementally decodes arbitrary byte chunks into valid UTF-8
// strings while buffering incomplete trailing multi-byte sequences across
// pipe read boundaries until the next chunk arrives (or `flush()` at EOF).
pub struct Utf8StreamDecoder {
mut:
	pending []u8
}

fn is_utf8_cont(b u8) bool {
	return b >= 0x80 && b <= 0xbf
}

fn utf8_seq_expected_len(b0 u8) int {
	if b0 <= 0x7f {
		return 1
	}
	if b0 >= 0xc2 && b0 <= 0xdf {
		return 2
	}
	if b0 >= 0xe0 && b0 <= 0xef {
		return 3
	}
	if b0 >= 0xf0 && b0 <= 0xf4 {
		return 4
	}
	return 0
}

fn utf8_valid_2nd_byte(b0 u8, b1 u8) bool {
	if b0 == 0xe0 {
		return b1 >= 0xa0 && b1 <= 0xbf
	}
	if b0 == 0xed {
		return b1 >= 0x80 && b1 <= 0x9f
	}
	if b0 == 0xf0 {
		return b1 >= 0x90 && b1 <= 0xbf
	}
	if b0 == 0xf4 {
		return b1 >= 0x80 && b1 <= 0x8f
	}
	return is_utf8_cont(b1)
}

// decode_chunk decodes `chunk` together with any buffered trailing prefix bytes,
// returning valid UTF-8 text and buffering any incomplete trailing sequence.
pub fn (mut d Utf8StreamDecoder) decode_chunk(chunk []u8) string {
	if chunk.len == 0 && d.pending.len == 0 {
		return ''
	}
	data := if d.pending.len > 0 {
		mut buf := []u8{cap: d.pending.len + chunk.len}
		buf << d.pending
		buf << chunk
		d.pending.clear()
		buf
	} else {
		chunk
	}
	mut out := []u8{cap: data.len}
	mut i := 0
	for i < data.len {
		b0 := data[i]
		if b0 <= 0x7f {
			out << b0
			i++
			continue
		}
		seq_len := utf8_seq_expected_len(b0)
		if seq_len == 0 {
			out << u8(0xef)
			out << u8(0xbf)
			out << u8(0xbd)
			i++
			continue
		}
		avail := data.len - i
		if avail == 1 {
			d.pending << b0
			break
		}
		b1 := data[i + 1]
		if !utf8_valid_2nd_byte(b0, b1) {
			out << u8(0xef)
			out << u8(0xbf)
			out << u8(0xbd)
			i++
			continue
		}
		if seq_len == 2 {
			out << b0
			out << b1
			i += 2
			continue
		}
		if avail == 2 {
			d.pending << b0
			d.pending << b1
			break
		}
		b2 := data[i + 2]
		if !is_utf8_cont(b2) {
			out << u8(0xef)
			out << u8(0xbf)
			out << u8(0xbd)
			i += 2
			continue
		}
		if seq_len == 3 {
			out << b0
			out << b1
			out << b2
			i += 3
			continue
		}
		if avail == 3 {
			d.pending << b0
			d.pending << b1
			d.pending << b2
			break
		}
		b3 := data[i + 3]
		if !is_utf8_cont(b3) {
			out << u8(0xef)
			out << u8(0xbf)
			out << u8(0xbd)
			i += 3
			continue
		}
		out << b0
		out << b1
		out << b2
		out << b3
		i += 4
	}
	return out.bytestr()
}

// flush emits a U+FFFD replacement character if any incomplete sequence remains at EOF.
pub fn (mut d Utf8StreamDecoder) flush() string {
	if d.pending.len == 0 {
		return ''
	}
	d.pending.clear()
	return '\ufffd'
}

fn read_sidecar_pipe(mut run ActiveRun, is_stdout bool, emit SidecarEmitFn, ch &ipc.Channel, done_ch chan bool) {
	defer { done_ch <- true }
	mut buf := []u8{len: stream_read_chunk_bytes}
	mut utf8_dec := Utf8StreamDecoder{}
	kind := if is_stdout { SidecarEventKind.stdout } else { SidecarEventKind.stderr }
	for {
		n := if is_stdout {
			read_stdout_cancellable(&run.child, mut buf, &run.stop_read_flag)
		} else {
			read_stderr_cancellable(&run.child, mut buf, &run.stop_read_flag)
		}
		if n <= 0 {
			break
		}
		mut chunk := buf[..n].clone()
		mut hit_cap := false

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
		} else {
			rem := run.max_output - used
			if u64(chunk.len) > rem {
				chunk = chunk[..int(rem)].clone()
				run.output_exceeded = true
				hit_cap = true
			}
			if is_stdout {
				run.bytes_stdout += u64(chunk.len)
			} else {
				run.bytes_stderr += u64(chunk.len)
			}
		}
		run.io_mu.unlock()

		if chunk.len > 0 {
			decoded_text := utf8_dec.decode_chunk(chunk)
			if !isnil(ch) {
				mut mut_ch := unsafe { ch }
				if mut_ch.is_cancelled() {
					run.io_mu.lock()
					run.cancelled = true
					run.io_mu.unlock()
					terminate_run_tree(mut run)
					break
				}
				if decoded_text.len > 0 {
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
					mut_ch.send_data(decoded_text) or {}
				}
			}
			if emit != unsafe { nil } {
				emit(SidecarStreamEvent{
					run_id:     run.run_id
					channel_id: run.channel_id
					command:    run.command
					kind:       kind
					chunk:      chunk
					text:       decoded_text
				})
			}
		}
		if hit_cap {
			flushed := utf8_dec.flush()
			if flushed != '' {
				if !isnil(ch) {
					mut mut_ch := unsafe { ch }
					mut_ch.send_data(flushed) or {}
				}
				if emit != unsafe { nil } {
					emit(SidecarStreamEvent{
						run_id:     run.run_id
						channel_id: run.channel_id
						command:    run.command
						kind:       kind
						chunk:      []u8{}
						text:       flushed
					})
				}
			}
			terminate_run_tree(mut run)
			break
		}
	}
	eof_flushed := utf8_dec.flush()
	if eof_flushed != '' {
		if !isnil(ch) {
			mut mut_ch := unsafe { ch }
			if !mut_ch.is_cancelled() && !mut_ch.is_closed() {
				mut_ch.send_data(eof_flushed) or {}
			}
		}
		if emit != unsafe { nil } {
			emit(SidecarStreamEvent{
				run_id:     run.run_id
				channel_id: run.channel_id
				command:    run.command
				kind:       kind
				chunk:      []u8{}
				text:       eof_flushed
			})
		}
	}
}

fn wait_pipe_done_until(ch chan bool, deadline time.Time) bool {
	rem := deadline - time.now()
	if rem <= 0 {
		select {
			_ := <-ch {
				return true
			}
			else {
				return false
			}
		}
		return false
	}
	select {
		_ := <-ch {
			return true
		}
		rem {
			return false
		}
	}
	return false
}

fn supervise_sidecar_run(mut m SidecarManager, mut run ActiveRun, timeout_ms int, emit SidecarEmitFn, out_done chan bool, err_done chan bool) {
	exited_ch := chan bool{cap: 1}
	spawn fn (child SpawnedChild, out chan bool) {
		platform_wait_child_nowait(&child) or {}
		out <- true
	}(run.child, exited_ch)

	drain_dur := i64(if run.drain_timeout_ms > 0 {
		run.drain_timeout_ms
	} else {
		default_drain_timeout_ms
	}) * time.millisecond
	mut outcome := ChildWaitOutcome{}
	mut timed_out := false
	mut child_exited := false
	mut out_finished := false
	mut err_finished := false

	if timeout_ms > 0 {
		deadline := time.now().add(i64(timeout_ms) * time.millisecond)
		select {
			_ := <-exited_ch {
				child_exited = true
			}
			timeout_ms * time.millisecond {
				timed_out = true
			}
		}
		if !timed_out {
			// Wait for both pipes within the overall timeout deadline.
			out_finished = wait_pipe_done_until(out_done, deadline)
			if out_finished {
				err_finished = wait_pipe_done_until(err_done, deadline)
			}
			if !out_finished || !err_finished {
				timed_out = true
			}
		}
		if timed_out {
			run.io_mu.lock()
			run.timed_out = true
			run.io_mu.unlock()
			run.cancel_flag = 1
			terminate_run_tree(mut run)
			// Always wait until the killed child reaches zombie state, signal its
			// process group before reaping, and reap it completely.
			if !child_exited {
				_ = <-exited_ch
			}
			outcome = reap_run_child(mut run, true)
			drain_deadline := time.now().add(drain_dur)
			if !out_finished {
				out_finished = wait_pipe_done_until(out_done, drain_deadline)
			}
			if !err_finished {
				err_finished = wait_pipe_done_until(err_done, drain_deadline)
			}
			if !out_finished || !err_finished {
				run.stop_read_flag = 1
				if !out_finished {
					_ = <-out_done
				}
				if !err_finished {
					_ = <-err_done
				}
			}
		} else {
			// Signal any background grandchildren in the process group BEFORE reaping.
			outcome = reap_run_child(mut run, run.kill_pgid_on_exit)
		}
	} else {
		_ = <-exited_ch
		if run.kill_pgid_on_exit {
			// Bounded pipe drain after child exit before terminating lingering grandchildren.
			drain_deadline := time.now().add(drain_dur)
			out_finished = wait_pipe_done_until(out_done, drain_deadline)
			if out_finished {
				err_finished = wait_pipe_done_until(err_done, drain_deadline)
			}
			// Signal the process group BEFORE reaping the child PID.
			outcome = reap_run_child(mut run, true)
			if !out_finished || !err_finished {
				final_drain := time.now().add(drain_dur)
				if !out_finished {
					out_finished = wait_pipe_done_until(out_done, final_drain)
				}
				if !err_finished {
					err_finished = wait_pipe_done_until(err_done, final_drain)
				}
				if !out_finished || !err_finished {
					run.stop_read_flag = 1
					if !out_finished {
						_ = <-out_done
					}
					if !err_finished {
						_ = <-err_done
					}
				}
			}
		} else {
			outcome = reap_run_child(mut run, false)
			_ = <-out_done
			_ = <-err_done
		}
	}

	run.stdin_abort_flag = 1
	run.stdin_mu.lock()
	run.exited = true
	run.stdin_closing = true
	writer_running := run.stdin_writer_started
	if !writer_running && !run.stdin_closed {
		run.stdin_closed = true
		platform_close_stdin(mut run.child)
	}
	run.stdin_mu.unlock()
	signal_chan_nb(run.stdin_wake)
	signal_chan_nb(run.stdin_space_ch)
	if writer_running {
		_ = <-run.stdin_writer_done
	}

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
	end_reason := if timed_out {
		SidecarEndReason.timed_out
	} else if was_output_exceeded {
		SidecarEndReason.output_exceeded
	} else if was_cancelled {
		SidecarEndReason.cancelled
	} else {
		SidecarEndReason.exited
	}

	final_res := SidecarExitResult{
		run_id:          run.run_id
		command:         run.command
		pid:             run.child.pid
		exit_code:       outcome.exit_code
		signal:          outcome.signal
		end_reason:      end_reason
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

	// Emit the terminal event strictly last: after kill, reap, both reader
	// goroutines finished, and all pipes closed.
	if emit != unsafe { nil } {
		match end_reason {
			.exited {
				emit(SidecarStreamEvent{
					run_id:     run.run_id
					channel_id: run.channel_id
					command:    run.command
					kind:       .exit
					end_reason: .exited
					exit_code:  outcome.exit_code
					signal:     outcome.signal
				})
			}
			.timed_out {
				emit(SidecarStreamEvent{
					run_id:     run.run_id
					channel_id: run.channel_id
					command:    run.command
					kind:       .error
					end_reason: .timed_out
					message:    err_msg
					code:       'timeout'
				})
			}
			.output_exceeded {
				emit(SidecarStreamEvent{
					run_id:     run.run_id
					channel_id: run.channel_id
					command:    run.command
					kind:       .error
					end_reason: .output_exceeded
					message:    err_msg
					code:       'output_limit'
				})
			}
			.cancelled {
				emit(SidecarStreamEvent{
					run_id:     run.run_id
					channel_id: run.channel_id
					command:    run.command
					kind:       .error
					end_reason: .cancelled
					message:    err_msg
					code:       'cancelled'
				})
			}
			.spawn_failed {}
		}
	}

	run.done_ch <- final_res
}

// write_stdin enqueues raw bytes into an active sidecar's bounded stdin queue
// without blocking the caller on pipe backpressure. Returns `StdinQueueFullError`
// immediately when adding `data` would exceed `max_stdin_queue_bytes`.
// Queued chunks are delivered strictly in FIFO order by the run's writer goroutine.
pub fn (mut m SidecarManager) write_stdin(run_id string, data []u8) !int {
	return m.write_stdin_with_timeout(run_id, data, 0)
}

// write_stdin_with_timeout enqueues raw bytes into an active sidecar's bounded
// stdin queue, waiting up to `timeout_ms` milliseconds for queue space when full
// (`timeout_ms <= 0` fails immediately with `StdinQueueFullError`).
// Returns `StdinWriteTimeoutError` if the deadline expires before space frees.
pub fn (mut m SidecarManager) write_stdin_with_timeout(run_id string, data []u8, timeout_ms int) !int {
	m.mu.lock()
	mut run := m.active[run_id] or {
		m.mu.unlock()
		return error('vulpi.plugins.sidecar: unknown or finished run_id "${run_id}"')
	}
	m.mu.unlock()

	if data.len == 0 {
		run.stdin_mu.lock()
		defer { run.stdin_mu.unlock() }
		if run.exited || run.stdin_closing || run.stdin_closed || run.cancel_flag != 0
			|| run.stdin_abort_flag != 0 {
			return error('vulpi.plugins.sidecar: stdin is already closed for "${run_id}"')
		}
		if run.stdin_err != '' {
			return error(run.stdin_err)
		}
		return 0
	}

	need := u64(data.len)
	deadline := if timeout_ms > 0 {
		time.now().add(i64(timeout_ms) * time.millisecond)
	} else {
		time.Time{}
	}

	for {
		run.stdin_mu.lock()
		if run.exited || run.stdin_closing || run.stdin_closed || run.cancel_flag != 0
			|| run.stdin_abort_flag != 0 {
			err_detail := run.stdin_err
			run.stdin_mu.unlock()
			if err_detail != '' {
				return error(err_detail)
			}
			return error('vulpi.plugins.sidecar: stdin is already closed for "${run_id}"')
		}
		if run.stdin_err != '' {
			err_detail := run.stdin_err
			run.stdin_mu.unlock()
			return error(err_detail)
		}
		if need > run.max_stdin_queue_bytes {
			queued := run.stdin_queued_bytes
			limit := run.max_stdin_queue_bytes
			run.stdin_mu.unlock()
			return StdinQueueFullError{
				run_id:       run_id
				queued_bytes: queued
				limit_bytes:  limit
				message:      'vulpi.plugins.sidecar: stdin queue full for "${run_id}" (${need} bytes exceeds limit ${limit})'
			}
		}
		if run.stdin_queued_bytes + need <= run.max_stdin_queue_bytes {
			run.stdin_queue << data.clone()
			run.stdin_queued_bytes += need
			need_start := !run.stdin_writer_started
			if need_start {
				run.stdin_writer_started = true
			}
			run.stdin_mu.unlock()
			if need_start {
				spawn stdin_writer_loop(mut run)
			}
			signal_chan_nb(run.stdin_wake)
			return data.len
		}
		queued := run.stdin_queued_bytes
		limit := run.max_stdin_queue_bytes
		run.stdin_mu.unlock()

		if timeout_ms <= 0 {
			return StdinQueueFullError{
				run_id:       run_id
				queued_bytes: queued
				limit_bytes:  limit
				message:      'vulpi.plugins.sidecar: stdin queue full for "${run_id}" (${queued}/${limit} bytes queued)'
			}
		}
		rem := deadline - time.now()
		if rem <= 0 {
			return StdinWriteTimeoutError{
				run_id:     run_id
				timeout_ms: timeout_ms
				message:    'vulpi.plugins.sidecar: stdin write timed out after ${timeout_ms}ms for "${run_id}"'
			}
		}
		wait_slice := if rem < 15 * time.millisecond { rem } else { 15 * time.millisecond }
		select {
			_ := <-run.stdin_space_ch {
			}
			wait_slice {
			}
		}
	}
	return data.len
}

// close_stdin marks an active sidecar's stdin for graceful EOF: any bytes
// already accepted into the stdin queue are flushed in order before the pipe
// is closed, while future `write_stdin` calls are rejected immediately.
pub fn (mut m SidecarManager) close_stdin(run_id string) ! {
	m.mu.lock()
	mut run := m.active[run_id] or {
		m.mu.unlock()
		return error('vulpi.plugins.sidecar: unknown or finished run_id "${run_id}"')
	}
	m.mu.unlock()

	run.stdin_mu.lock()
	run.stdin_closing = true
	writer_running := run.stdin_writer_started
	if !writer_running && !run.stdin_closed {
		run.stdin_closed = true
		platform_close_stdin(mut run.child)
	}
	run.stdin_mu.unlock()
	signal_chan_nb(run.stdin_wake)
	signal_chan_nb(run.stdin_space_ch)
}

// close_stdin_immediate discards any queued stdin bytes, interrupts an
// in-progress blocked pipe write, and closes the child's stdin pipe promptly.
pub fn (mut m SidecarManager) close_stdin_immediate(run_id string) ! {
	m.mu.lock()
	mut run := m.active[run_id] or {
		m.mu.unlock()
		return error('vulpi.plugins.sidecar: unknown or finished run_id "${run_id}"')
	}
	m.mu.unlock()

	run.stdin_abort_flag = 1
	run.stdin_mu.lock()
	run.stdin_closing = true
	run.stdin_queue.clear()
	run.stdin_queued_bytes = 0
	writer_running := run.stdin_writer_started
	if !writer_running && !run.stdin_closed {
		run.stdin_closed = true
		platform_close_stdin(mut run.child)
	}
	run.stdin_mu.unlock()
	signal_chan_nb(run.stdin_wake)
	signal_chan_nb(run.stdin_space_ch)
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
		// CONF-8: Signal cancellation and terminate the child tree BEFORE acquiring
		// `stdin_mu`, so any blocked stdin writer or timeout waiter wakes immediately.
		run.cancel_flag = 1
		run.stdin_abort_flag = 1
		terminate_run_tree(mut run)

		run.stdin_mu.lock()
		run.stdin_closing = true
		run.stdin_queue.clear()
		run.stdin_queued_bytes = 0
		if !run.stdin_writer_started && !run.stdin_closed {
			run.stdin_closed = true
			platform_close_stdin(mut run.child)
		}
		run.stdin_mu.unlock()
		signal_chan_nb(run.stdin_wake)
		signal_chan_nb(run.stdin_space_ch)
		return true
	}
	if id in m.reserved {
		m.push_tombstone_locked(id)
		m.mu.unlock()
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

// shutdown cancels all active sidecar process trees and waits up to 3000ms
// for their supervisor/reader goroutines to finish releasing OS handles.
pub fn (mut m SidecarManager) shutdown() {
	m.shutdown_with_timeout(default_shutdown_timeout_ms) or {}
}

// shutdown_with_timeout cancels all active sidecar process trees and waits up
// to `timeout_ms` milliseconds across all active runs before returning an error
// if any runs fail to drain in time.
pub fn (mut m SidecarManager) shutdown_with_timeout(timeout_ms int) ! {
	limit_ms := if timeout_ms > 0 { timeout_ms } else { default_shutdown_timeout_ms }
	m.mu.lock()
	m.shutting_down = true
	for rid, _ in m.reserved {
		m.push_tombstone_locked(rid)
	}
	mut runs := []&ActiveRun{cap: m.active.len}
	for _, run in m.active {
		runs << run
	}
	m.mu.unlock()
	for run in runs {
		m.cancel_run(run.run_id)
	}
	deadline := time.now().add(i64(limit_ms) * time.millisecond)
	mut timed_out_ids := []string{}
	for run in runs {
		rem := deadline - time.now()
		if rem <= 0 {
			timed_out_ids << run.run_id
			continue
		}
		select {
			res := <-run.done_ch {
				select {
					run.done_ch <- res {
					}
					else {
					}
				}
			}
			rem {
				timed_out_ids << run.run_id
			}
		}
	}
	// Wait for any in-flight reserved spawns to observe shutdown and exit cleanly.
	for time.now() < deadline {
		m.mu.lock()
		rem_res := m.reserved.len
		m.mu.unlock()
		if rem_res == 0 {
			break
		}
		time.sleep(5 * time.millisecond)
	}
	if timed_out_ids.len > 0 {
		return error('vulpi.plugins.sidecar: shutdown timed out after ${limit_ms}ms waiting for: ${timed_out_ids.join(', ')}')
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
