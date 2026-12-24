// Module vulpi.plugins.updater provides the managed in-app updater plugin
// layer that wraps `vulpi.updater` for runtime and IPC adapter integration.
// Public keys and trusted key maps are strictly supplied at build/host setup
// time and can never be overridden by web page payloads.
module updater

import sync
import vulpi.updater as core

// Manager coordinates check, download, cancel, install, relaunch, and health
// confirmation state for an application's in-app updater.
@[heap]
pub struct Manager {
mut:
	mu          sync.Mutex
	inner       &core.Updater = unsafe { nil }
	last_update ?core.AvailableUpdate
	last_staged ?core.StagedUpdate
	on_progress ?core.UpdateProgressCallback
	relaunch_fn ?fn () !
}

// new_manager creates a `Manager` wrapping an initialized `vulpi.updater.Updater`.
pub fn new_manager(inner &core.Updater) &Manager {
	return &Manager{
		inner: unsafe { inner }
	}
}

// new_manager_from_config creates a `Manager` from an `updater.UpdaterConfig`.
pub fn new_manager_from_config(cfg core.UpdaterConfig) !&Manager {
	u := core.new_updater(cfg)!
	return new_manager(u)
}

// new_manager_from_vulpi_json creates a `Manager` from a `vulpi.config.json`
// document and `current_version`.
pub fn new_manager_from_vulpi_json(raw_json string, current_version string) !&Manager {
	cfg := core.config_from_vulpi_json(raw_json, current_version)!
	return new_manager_from_config(cfg)
}

// set_progress_callback registers a listener receiving download lifecycle events.
pub fn (mut m Manager) set_progress_callback(cb core.UpdateProgressCallback) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.on_progress = cb
}

// set_relaunch_handler installs a custom relaunch callback (used by runtimes and tests).
pub fn (mut m Manager) set_relaunch_handler(cb fn () !) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.relaunch_fn = cb
}

// is_configured reports whether a build-time updater instance is attached.
pub fn (mut m Manager) is_configured() bool {
	m.mu.lock()
	defer { m.mu.unlock() }
	return m.inner != unsafe { nil }
}

// check queries the configured endpoints using build-time trusted keys and
// stores the verified `AvailableUpdate` for subsequent `download()` calls.
pub fn (mut m Manager) check(opts core.CheckOptions) !core.AvailableUpdate {
	m.mu.lock()
	mut u := m.inner
	m.mu.unlock()
	if u == unsafe { nil } {
		return error('plugins.updater: updater is not configured with build-time keys and endpoints')
	}
	avail := u.check(opts)!
	m.mu.lock()
	m.last_update = avail
	m.last_staged = none
	m.mu.unlock()
	return avail
}

// download streams, verifies, and stages the most recently checked update.
pub fn (mut m Manager) download(extra_progress ?core.UpdateProgressCallback) !core.StagedUpdate {
	m.mu.lock()
	mut u := m.inner
	avail := m.last_update
	base_cb := m.on_progress
	m.mu.unlock()
	if u == unsafe { nil } {
		return error('plugins.updater: updater is not configured')
	}
	upd := avail or { return error('plugins.updater: run check() before download()') }
	if !upd.available {
		return error('plugins.updater: no update available to download')
	}
	cb := fn [base_cb, extra_progress] (ev core.UpdateProgressEvent) {
		if f1 := base_cb {
			f1(ev)
		}
		if f2 := extra_progress {
			f2(ev)
		}
	}
	staged := u.download(upd, cb)!
	m.mu.lock()
	m.last_staged = staged
	m.mu.unlock()
	return staged
}

// install applies the staged update according to the detected install format.
pub fn (mut m Manager) install() !core.InstallResult {
	m.mu.lock()
	mut u := m.inner
	staged_opt := m.last_staged
	m.mu.unlock()
	if u == unsafe { nil } {
		return error('plugins.updater: updater is not configured')
	}
	staged := staged_opt or { return error('plugins.updater: run download() before install()') }
	return u.install(staged)
}

// cancel aborts any active download.
pub fn (mut m Manager) cancel() bool {
	m.mu.lock()
	mut u := m.inner
	m.mu.unlock()
	if u == unsafe { nil } {
		return false
	}
	u.cancel()
	return true
}

// confirm_healthy marks the newly launched version healthy and clears rollback state.
pub fn (mut m Manager) confirm_healthy() ! {
	m.mu.lock()
	u := m.inner
	m.mu.unlock()
	if u == unsafe { nil } {
		return error('plugins.updater: updater is not configured')
	}
	u.confirm_healthy()!
}

// check_startup_rollback inspects startup rollback state and restores the
// previous build if the last update failed health confirmation.
pub fn (mut m Manager) check_startup_rollback() !core.RollbackRecoveryResult {
	m.mu.lock()
	u := m.inner
	m.mu.unlock()
	if u == unsafe { nil } {
		return error('plugins.updater: updater is not configured')
	}
	return u.check_startup_rollback()
}

// relaunch triggers the relaunch handler or spawns the updated executable.
pub fn (mut m Manager) relaunch() ![]string {
	m.mu.lock()
	u := m.inner
	custom := m.relaunch_fn
	m.mu.unlock()
	if u == unsafe { nil } {
		return error('plugins.updater: updater is not configured')
	}
	cmd := u.build_relaunch_command()!
	if cb := custom {
		cb()!
		return cmd
	}
	u.relaunch()!
	return cmd
}
