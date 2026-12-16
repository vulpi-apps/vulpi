// Web process sandbox status for vulpi.webview.
//
// WebKitGTK confines its web processes with bubblewrap (`bwrap`) and
// Linux user namespaces. The sandbox is silently skipped when the
// `WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS` environment variable is set,
// and it cannot work when `bwrap` is missing or unusable. Without this
// check an application can run with an unconfined renderer and never
// know. `sandbox_status` reports the state so applications can log it,
// show it, or refuse to start (`Config.require_sandbox`).
//
// The decision logic in `evaluate_sandbox` is pure and takes an explicit
// `SandboxProbe`, so it is unit-tested without touching the host.
module webview

import os

// sandbox_disable_env is the WebKitGTK environment variable that turns the
// web process sandbox off. Never set it in a shipped application.
pub const sandbox_disable_env = 'WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS'

// SandboxState is the detected state of the web process sandbox.
pub enum SandboxState {
	// enabled means no condition that disables the sandbox was detected.
	enabled
	// disabled means the sandbox is off or cannot be created.
	disabled
	// not_applicable means the platform engine is always sandboxed by the
	// operating system and Vulpi has nothing to check.
	not_applicable
}

// str returns the lowercase state name.
pub fn (s SandboxState) str() string {
	return match s {
		.enabled { 'enabled' }
		.disabled { 'disabled' }
		.not_applicable { 'not_applicable' }
	}
}

// SandboxProbe holds the host facts that decide the sandbox state.
pub struct SandboxProbe {
pub:
	// disable_env is the value of `WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS`
	// and `has_disable_env` tells whether it is set at all.
	disable_env     string
	has_disable_env bool
	// bwrap_path is the resolved `bwrap` binary, or empty when not found.
	bwrap_path string
	// bwrap_usable is true when a trial `bwrap` run created a user
	// namespace successfully. It is ignored when `bwrap_path` is empty.
	bwrap_usable bool
}

// SandboxStatus is the result of the sandbox check.
pub struct SandboxStatus {
pub:
	// state is the overall sandbox state.
	state SandboxState
	// reasons lists every condition that disables the sandbox.
	reasons []string
}

// is_enabled reports whether the sandbox is active or not applicable.
pub fn (s SandboxStatus) is_enabled() bool {
	return s.state != .disabled
}

// summary returns a one-line description suitable for logs.
pub fn (s SandboxStatus) summary() string {
	if s.reasons.len == 0 {
		return 'web process sandbox: ${s.state}'
	}
	return 'web process sandbox: ${s.state} (${s.reasons.join('; ')})'
}

// evaluate_sandbox maps a probe to a status. The WebKit sandbox is off
// when the disable variable is set to anything other than `0`, or when
// `bwrap` is missing or cannot create a user namespace.
pub fn evaluate_sandbox(p SandboxProbe) SandboxStatus {
	mut reasons := []string{}
	if p.has_disable_env && p.disable_env.trim_space() != '0' {
		reasons << '${sandbox_disable_env} is set'
	}
	if p.bwrap_path == '' {
		reasons << 'bwrap was not found in PATH'
	} else if !p.bwrap_usable {
		reasons << 'bwrap cannot create a user namespace (unprivileged user namespaces may be disabled)'
	}
	return SandboxStatus{
		state:   if reasons.len == 0 { SandboxState.enabled } else { SandboxState.disabled }
		reasons: reasons
	}
}

// probe_sandbox_host inspects the current process and host. It reads the
// environment, locates `bwrap`, and runs a short trial that unshares a
// user namespace.
pub fn probe_sandbox_host() SandboxProbe {
	disable := os.getenv_opt(sandbox_disable_env)
	path := os.find_abs_path_of_executable('bwrap') or { '' }
	return SandboxProbe{
		disable_env:     disable or { '' }
		has_disable_env: disable != none
		bwrap_path:      path
		bwrap_usable:    path != '' && bwrap_can_unshare(path)
	}
}

// bwrap_can_unshare runs `bwrap` with a throwaway user namespace.
fn bwrap_can_unshare(path string) bool {
	res := os.exec([path, '--unshare-user', '--ro-bind', '/', '/', 'true'])
	return res.exit_code == 0
}

// sandbox_status returns the web process sandbox status for this host.
// On Linux it probes the environment and `bwrap`; on macOS and Windows
// the system engine is always sandboxed and the state is `not_applicable`.
pub fn sandbox_status() SandboxStatus {
	$if linux {
		return evaluate_sandbox(probe_sandbox_host())
	} $else {
		return SandboxStatus{
			state: .not_applicable
		}
	}
}

// SandboxError is returned by `create` when `Config.require_sandbox` is
// set and the web process sandbox is disabled.
pub struct SandboxError {
pub:
	// message is the human-readable error message.
	message string
}

// msg returns the SandboxError message (IError).
pub fn (e SandboxError) msg() string {
	return e.message
}

// code returns 5 for SandboxError (IError).
pub fn (e SandboxError) code() int {
	return 5
}

// sandbox_bypass_env_detected reports whether `status` recorded an explicit
// `WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS` bypass.
fn sandbox_bypass_env_detected(status SandboxStatus) bool {
	for reason in status.reasons {
		if reason.contains(sandbox_disable_env) {
			return true
		}
	}
	return false
}

// enforce_sandbox_policy_for_build logs a warning to stderr when the sandbox
// is disabled and returns `SandboxError` when `require` is set or when an
// explicit `WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS` bypass is detected in a
// release build (`is_release == true`).
fn enforce_sandbox_policy_for_build(status SandboxStatus, require bool, is_release bool) ! {
	if status.state != .disabled {
		return
	}
	eprintln('vulpi: warning: ${status.summary()}')
	if require || (is_release && sandbox_bypass_env_detected(status)) {
		return SandboxError{
			message: 'webview: refusing to start: ${status.summary()}'
		}
	}
}

// enforce_sandbox_policy logs a warning to stderr when the sandbox is
// disabled and returns SandboxError when `require` is set or when an explicit
// sandbox bypass environment variable is set in a release build.
fn enforce_sandbox_policy(status SandboxStatus, require bool) ! {
	enforce_sandbox_policy_for_build(status, require, release_build())!
}
