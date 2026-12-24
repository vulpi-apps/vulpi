// Module vulpi.plugins.process provides controlled application termination
// (`exit`) and self-relaunch (`relaunch`) across plain binaries, Linux
// AppImages, macOS `.app` bundles, and installed Windows executables.
//
// Cleanup hooks and sidecar shutdown callbacks are guaranteed to run at most
// once, and single-instance locks are released before spawning the replacement
// process on relaunch.
module process

import os
import sync

// CleanupHook is a teardown callback executed once before process exit or relaunch.
pub type CleanupHook = fn ()

// ExitHandler terminates the current process with `code` (overridable for tests/runtimes).
pub type ExitHandler = fn (code int)

// SpawnHandler launches the resolved replacement executable (overridable for tests/runtimes).
pub type SpawnHandler = fn (cmd RelaunchCommand) !

// RelaunchKind classifies how the running application is packaged.
pub enum RelaunchKind {
	plain_binary
	linux_appimage
	macos_app_bundle
	windows_executable
}

// RelaunchCommand describes the resolved executable and arguments used to relaunch the app.
pub struct RelaunchCommand {
pub:
	// executable is the binary or launcher path passed to `os.new_process`.
	executable string
	// args lists arguments passed after `executable`.
	args []string
	// kind identifies the detected packaging target.
	kind RelaunchKind
	// argv is the full command vector (`[executable, ...args]`).
	argv []string
}

// RelaunchOptions configures target resolution and exit behavior for `relaunch`.
@[params]
pub struct RelaunchOptions {
pub:
	// args passes optional command-line arguments to the relaunched instance.
	args []string
	// exe_override overrides `os.executable()` (primarily for tests or custom launchers).
	exe_override string
	// appimage_env_override overrides `$APPIMAGE` when present (primarily for tests).
	appimage_env_override ?string
	// platform_override overrides host OS detection (`linux`, `macos`, `windows`) for tests.
	platform_override string
	// exit_after_spawn exits the current process with code `0` after spawning when true.
	exit_after_spawn bool = true
}

struct NamedHook {
	name string
	hook CleanupHook @[required]
}

// ProcessManager coordinates once-only cleanup hooks, sidecar shutdown,
// single-instance lock release, `exit(code)`, and `relaunch()`.
@[heap]
pub struct ProcessManager {
mut:
	mu                       sync.Mutex
	cleanup_hooks            []NamedHook
	sidecar_stopper          ?CleanupHook
	single_instance_releaser ?CleanupHook
	exit_handler             ?ExitHandler
	spawn_handler            ?SpawnHandler
	cleanup_done             bool
	single_instance_released bool
}

// new_manager creates a new `ProcessManager` with default OS exit and spawn handlers.
pub fn new_manager() &ProcessManager {
	return &ProcessManager{}
}

// register_cleanup_hook registers a named teardown callback invoked at most once
// before process termination or relaunch.
pub fn (mut m ProcessManager) register_cleanup_hook(name string, hook CleanupHook) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.cleanup_hooks << NamedHook{
		name: name
		hook: hook
	}
}

// set_sidecar_stopper attaches a callback that terminates active sidecars during cleanup.
pub fn (mut m ProcessManager) set_sidecar_stopper(cb CleanupHook) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.sidecar_stopper = cb
}

// set_single_instance_releaser attaches a callback that releases the single-instance
// lock before a relaunched process is spawned.
pub fn (mut m ProcessManager) set_single_instance_releaser(cb CleanupHook) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.single_instance_releaser = cb
}

// set_exit_handler overrides process termination (defaults to `exit(code)`).
pub fn (mut m ProcessManager) set_exit_handler(cb ExitHandler) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.exit_handler = cb
}

// set_spawn_handler overrides how `relaunch` spawns the replacement process.
pub fn (mut m ProcessManager) set_spawn_handler(cb SpawnHandler) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.spawn_handler = cb
}

// cleanup_ran reports whether cleanup hooks have already executed.
pub fn (mut m ProcessManager) cleanup_ran() bool {
	m.mu.lock()
	defer { m.mu.unlock() }
	return m.cleanup_done
}

// run_cleanup_once executes all registered cleanup hooks and stops sidecars
// exactly once, even under concurrent or repeated calls.
pub fn (mut m ProcessManager) run_cleanup_once() {
	m.mu.lock()
	if m.cleanup_done {
		m.mu.unlock()
		return
	}
	m.cleanup_done = true
	hooks := m.cleanup_hooks.clone()
	sidecar_cb := m.sidecar_stopper
	m.mu.unlock()

	for item in hooks {
		item.hook()
	}
	if cb := sidecar_cb {
		cb()
	}
}

// release_single_instance_once invokes the single-instance lock releaser at most once.
pub fn (mut m ProcessManager) release_single_instance_once() {
	m.mu.lock()
	if m.single_instance_released {
		m.mu.unlock()
		return
	}
	m.single_instance_released = true
	si_cb := m.single_instance_releaser
	m.mu.unlock()

	if cb := si_cb {
		cb()
	}
}

// exit runs cleanup hooks once, stops sidecars, releases the single-instance
// lock, and terminates the process with `code`.
pub fn (mut m ProcessManager) exit(code int) ! {
	m.run_cleanup_once()
	m.release_single_instance_once()
	m.mu.lock()
	handler := m.exit_handler
	m.mu.unlock()
	if cb := handler {
		cb(code)
		return
	}
	exit(code)
}

// relaunch resolves the target executable, runs cleanup hooks once, stops
// sidecars, releases the single-instance lock first, spawns a detached new
// instance, and exits the current process with status `0` (when `exit_after_spawn`
// is true).
pub fn (mut m ProcessManager) relaunch(opts RelaunchOptions) !RelaunchCommand {
	cmd := resolve_relaunch_command(opts)!
	m.run_cleanup_once()
	// Release the single-instance lock BEFORE spawning so the new instance
	// can claim primary ownership immediately without forwarding back to us.
	m.release_single_instance_once()

	m.mu.lock()
	spawn_cb := m.spawn_handler
	exit_cb := m.exit_handler
	m.mu.unlock()

	if cb := spawn_cb {
		cb(cmd)!
	} else {
		spawn_detached(cmd)!
	}

	if opts.exit_after_spawn {
		if cb := exit_cb {
			cb(0)
		} else {
			exit(0)
		}
	}
	return cmd
}

// current_platform returns `'linux'`, `'macos'`, or `'windows'` for the host OS.
pub fn current_platform() string {
	$if windows {
		return 'windows'
	} $else $if macos {
		return 'macos'
	}
	return 'linux'
}

// macos_app_bundle_root extracts the enclosing `*.app` bundle path when `exe_path`
// points inside `<Bundle>.app/Contents/MacOS/<binary>` (or directly to `<Bundle>.app`).
pub fn macos_app_bundle_root(exe_path string) string {
	norm := exe_path.replace('\\', '/').trim_right('/')
	if norm.to_lower().ends_with('.app') {
		return norm
	}
	lower := norm.to_lower()
	marker := '.app/contents/macos/'
	if idx := lower.index(marker) {
		return norm[..idx + 4]
	}
	return ''
}

// resolve_relaunch_command computes the OS-appropriate relaunch command for a
// plain binary, Linux AppImage (`$APPIMAGE`), macOS `.app` bundle, or Windows
// executable.
pub fn resolve_relaunch_command(opts RelaunchOptions) !RelaunchCommand {
	for a in opts.args {
		if a.contains('\x00') {
			return error('process.relaunch: argument contains NUL byte')
		}
	}
	plat := if opts.platform_override.trim_space() != '' {
		opts.platform_override.trim_space().to_lower()
	} else {
		current_platform()
	}

	if plat == 'linux' {
		appimage := if ov := opts.appimage_env_override {
			ov.trim_space()
		} else {
			os.getenv('APPIMAGE').trim_space()
		}
		if appimage != '' {
			if appimage.contains('\x00') {
				return error('process.relaunch: APPIMAGE path contains NUL byte')
			}
			mut argv := [appimage]
			argv << opts.args
			return RelaunchCommand{
				executable: appimage
				args:       opts.args.clone()
				kind:       .linux_appimage
				argv:       argv
			}
		}
	}

	mut exe := if opts.exe_override.trim_space() != '' {
		opts.exe_override.trim_space()
	} else {
		os.executable()
	}
	if exe == '' {
		return error('process.relaunch: cannot determine current executable path')
	}
	if exe.contains('\x00') {
		return error('process.relaunch: executable path contains NUL byte')
	}
	if plat == 'linux' && exe.ends_with(' (deleted)') {
		exe = exe[..exe.len - ' (deleted)'.len]
	}

	if plat == 'macos' {
		bundle := macos_app_bundle_root(exe)
		if bundle != '' {
			mut open_args := ['-n', bundle]
			if opts.args.len > 0 {
				open_args << '--args'
				open_args << opts.args
			}
			mut argv := ['/usr/bin/open']
			argv << open_args
			return RelaunchCommand{
				executable: '/usr/bin/open'
				args:       open_args
				kind:       .macos_app_bundle
				argv:       argv
			}
		}
	}

	kind := if plat == 'windows' {
		RelaunchKind.windows_executable
	} else {
		RelaunchKind.plain_binary
	}
	mut argv := [exe]
	argv << opts.args
	return RelaunchCommand{
		executable: exe
		args:       opts.args.clone()
		kind:       kind
		argv:       argv
	}
}

// spawn_detached launches `cmd` as an independent child process that outlives
// the current process.
pub fn spawn_detached(cmd RelaunchCommand) ! {
	if cmd.executable.trim_space() == '' {
		return error('process.relaunch: empty executable path')
	}
	if !os.exists(cmd.executable) {
		return error('process.relaunch: target executable not found: ${cmd.executable}')
	}
	mut p := os.new_process(cmd.executable)
	if cmd.args.len > 0 {
		p.set_args(cmd.args)
	}
	p.run()
	if p.err != '' {
		return error('process.relaunch: failed to spawn "${cmd.executable}": ${p.err}')
	}
}
