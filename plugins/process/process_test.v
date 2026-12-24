module process

import os

fn test_00_real_child_exit_code_and_cleanup_hook() {
	if os.getenv('VULPI_PROCESS_EXIT_TEST_CHILD') == '1' {
		marker := os.getenv('VULPI_PROCESS_EXIT_MARKER')
		mut mgr := new_manager()
		mgr.register_cleanup_hook('write_marker', fn [marker] () {
			os.write_file(marker, 'cleaned-once') or {}
		})
		mgr.exit(42) or { exit(99) }
		return
	}

	marker := os.join_path(os.temp_dir(), 'vulpi_process_exit_marker_${os.getpid()}.txt')
	os.rm(marker) or {}
	defer { os.rm(marker) or {} }

	mut p := os.new_process(os.executable())
	mut env := os.environ()
	env['VULPI_PROCESS_EXIT_TEST_CHILD'] = '1'
	env['VULPI_PROCESS_EXIT_MARKER'] = marker
	p.set_environment(env)
	p.wait()
	assert p.code == 42
	assert os.read_file(marker)! == 'cleaned-once'
}

fn test_exit_runs_cleanup_once_stops_sidecars_and_passes_exit_code() {
	mut mgr := new_manager()
	mut events := []string{}
	ev_ptr := &events
	mut exit_codes := []int{}
	code_ptr := &exit_codes

	mgr.register_cleanup_hook('flush_db', fn [ev_ptr] () {
		unsafe {
			(*ev_ptr) << 'hook:flush_db'
		}
	})
	mgr.register_cleanup_hook('save_state', fn [ev_ptr] () {
		unsafe {
			(*ev_ptr) << 'hook:save_state'
		}
	})
	mgr.set_sidecar_stopper(fn [ev_ptr] () {
		unsafe {
			(*ev_ptr) << 'sidecar:stop'
		}
	})
	mgr.set_single_instance_releaser(fn [ev_ptr] () {
		unsafe {
			(*ev_ptr) << 'single_instance:release'
		}
	})
	mgr.set_exit_handler(fn [code_ptr] (code int) {
		unsafe {
			(*code_ptr) << code
		}
	})

	mgr.exit(42)!
	assert mgr.cleanup_ran()
	assert events == ['hook:flush_db', 'hook:save_state', 'sidecar:stop', 'single_instance:release']
	assert exit_codes == [42]

	// Repeated exit calls must NOT run cleanup hooks or single-instance release a second time.
	mgr.exit(7)!
	assert events.len == 4
	assert exit_codes == [42, 7]
}

fn test_relaunch_releases_single_instance_before_spawning() {
	mut mgr := new_manager()
	mut order := []string{}
	ord_ptr := &order
	mut spawned := []RelaunchCommand{}
	sp_ptr := &spawned

	mgr.register_cleanup_hook('cleanup', fn [ord_ptr] () {
		unsafe {
			(*ord_ptr) << 'cleanup'
		}
	})
	mgr.set_sidecar_stopper(fn [ord_ptr] () {
		unsafe {
			(*ord_ptr) << 'sidecar_stop'
		}
	})
	mgr.set_single_instance_releaser(fn [ord_ptr] () {
		unsafe {
			(*ord_ptr) << 'si_release'
		}
	})
	mgr.set_spawn_handler(fn [ord_ptr, sp_ptr] (cmd RelaunchCommand) ! {
		unsafe {
			(*ord_ptr) << 'spawn'
			(*sp_ptr) << cmd
		}
	})
	mgr.set_exit_handler(fn [ord_ptr] (code int) {
		unsafe {
			(*ord_ptr) << 'exit:${code}'
		}
	})

	cmd := mgr.relaunch(
		exe_override:          '/opt/myapp/myapp'
		appimage_env_override: ''
		platform_override:     'linux'
		args:                  ['--restarted']
	)!
	assert cmd.kind == .plain_binary
	assert cmd.argv == ['/opt/myapp/myapp', '--restarted']
	assert spawned.len == 1
	assert order == ['cleanup', 'sidecar_stop', 'si_release', 'spawn', 'exit:0']
}

fn test_resolve_relaunch_command_all_packaging_targets() {
	// 1. Plain Linux binary (with deleted suffix stripped).
	plain := resolve_relaunch_command(
		exe_override:          '/usr/local/bin/notes (deleted)'
		appimage_env_override: ''
		platform_override:     'linux'
	)!
	assert plain.kind == .plain_binary
	assert plain.executable == '/usr/local/bin/notes'
	assert plain.argv == ['/usr/local/bin/notes']

	// 2. Linux AppImage via $APPIMAGE.
	appimg := resolve_relaunch_command(
		exe_override:          '/tmp/.mount_NotesXYZ/usr/bin/notes'
		appimage_env_override: '/home/user/Applications/Notes.AppImage'
		platform_override:     'linux'
		args:                  ['--minimized']
	)!
	assert appimg.kind == .linux_appimage
	assert appimg.executable == '/home/user/Applications/Notes.AppImage'
	assert appimg.argv == ['/home/user/Applications/Notes.AppImage', '--minimized']

	// 3. macOS .app bundle uses `/usr/bin/open -n <bundle>.app [--args ...]`.
	mac := resolve_relaunch_command(
		exe_override:      '/Applications/Vulpi Notes.app/Contents/MacOS/vulpi-notes'
		platform_override: 'macos'
		args:              ['--open', 'doc.md']
	)!
	assert mac.kind == .macos_app_bundle
	assert mac.executable == '/usr/bin/open'
	assert mac.argv == ['/usr/bin/open', '-n', '/Applications/Vulpi Notes.app', '--args', '--open',
		'doc.md']

	mac_no_args := resolve_relaunch_command(
		exe_override:      '/Applications/Vulpi Notes.app/Contents/MacOS/vulpi-notes'
		platform_override: 'macos'
	)!
	assert mac_no_args.argv == ['/usr/bin/open', '-n', '/Applications/Vulpi Notes.app']

	// 4. Installed Windows application.
	win := resolve_relaunch_command(
		exe_override:      r'C:\Program Files\Vulpi Notes\vulpi-notes.exe'
		platform_override: 'windows'
		args:              ['--minimized']
	)!
	assert win.kind == .windows_executable
	assert win.executable == r'C:\Program Files\Vulpi Notes\vulpi-notes.exe'
	assert win.argv == [r'C:\Program Files\Vulpi Notes\vulpi-notes.exe', '--minimized']
}

fn test_resolve_relaunch_rejects_nul_bytes() {
	mut failed := false
	_ = resolve_relaunch_command(
		exe_override:      '/usr/bin/app'
		platform_override: 'linux'
		args:              ['bad\x00arg']
	) or {
		failed = err.msg().contains('NUL')
		RelaunchCommand{}
	}
	assert failed
}

fn test_relaunch_does_not_run_cleanup_when_target_resolution_fails() {
	mut mgr := new_manager()
	mut ran := false
	ran_ptr := &ran
	mgr.register_cleanup_hook('guard', fn [ran_ptr] () {
		unsafe {
			*ran_ptr = true
		}
	})
	mut failed := false
	_ = mgr.relaunch(
		exe_override:      '/usr/bin/app'
		platform_override: 'linux'
		args:              ['bad\x00arg']
	) or {
		failed = true
		RelaunchCommand{}
	}
	assert failed
	assert !ran
	assert !mgr.cleanup_ran()
}

fn test_spawn_detached_fails_on_missing_executable() {
	mut failed := false
	spawn_detached(RelaunchCommand{
		executable: os.join_path(os.temp_dir(), 'definitely-does-not-exist-vulpi-bin')
		kind:       .plain_binary
	}) or { failed = err.msg().contains('not found') }
	assert failed
}
