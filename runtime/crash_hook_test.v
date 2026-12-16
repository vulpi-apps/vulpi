module runtime

import os

struct CrashCaptureState {
mut:
	reports []CrashReport
}

fn test_crash_hook_sanitizes_persists_rotates_and_notifies() ! {
	crash_dir := os.join_path(os.temp_dir(), 'vulpi-crash-hook-test-${os.getpid()}')
	os.rmdir_all(crash_dir) or {}
	defer { os.rmdir_all(crash_dir) or {} }
	defer { clear_crash_handlers() }

	configure_crash_hook(CrashHookConfig{
		app_name:                'vulpi-test'
		app_version:             '0.18.0'
		crash_dir:               crash_dir
		max_reports:             2
		install_signal_handlers: false
	})!

	mut captured := &CrashCaptureState{}
	on_crash(fn [mut captured] (rep CrashReport) {
		captured.reports << rep
	})

	rep1 := record_crash(.panic, 0, 'panic at /home/alice/secret/app.v with Bearer tok123 and token=secret99')
	assert rep1.schema_version == 'vulpi.crash@1'
	assert rep1.kind == .panic
	assert !rep1.message.contains('alice')
	assert !rep1.message.contains('tok123')
	assert !rep1.message.contains('secret99')
	assert rep1.message.contains('<USER_DIR>')
	assert rep1.message.contains('Bearer <REDACTED>')
	assert rep1.message.contains('token=<REDACTED>')
	assert captured.reports.len == 1

	_ = record_crash(.fatal_signal, 11, 'SIGSEGV api_key=abcxyz')
	_ = record_crash(.unhandled_error, 0, 'unhandled rejection in C:\\Users\\bob\\proj')

	// Bounded disk retention (`max_reports: 2`)
	on_disk := list_crash_reports(crash_dir)!
	assert on_disk.len == 2
	assert on_disk[0].kind == .fatal_signal
	assert on_disk[0].signal_name == 'SIGSEGV'
	assert on_disk[1].kind == .unhandled_error
	assert !on_disk[1].message.contains('bob')
}

fn test_crash_hook_signal_install_and_restore() ! {
	defer { clear_crash_handlers() }
	configure_crash_hook(CrashHookConfig{
		app_name:                'sig-test'
		install_signal_handlers: true
	})!
	clear_crash_handlers()
}
