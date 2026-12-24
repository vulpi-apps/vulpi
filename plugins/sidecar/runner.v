// Platform-agnostic process runner contract for `vulpi.plugins.sidecar`.
module sidecar

import vulpi.plugins.confinement

// SpawnProcessConfig configures a low-level confined child launch.
struct SpawnProcessConfig {
	executable            string
	args                  []string
	env                   []string
	working_dir           string
	confinement           confinement.ConfinementPolicy
	mandatory_confinement bool
	allow_system_runtime  bool = true
}

// SpawnedChild holds OS process/group/pipe handles for an active sidecar.
struct SpawnedChild {
mut:
	pid           int
	pgid          int
	stdin_fd      int     = -1
	stdout_fd     int     = -1
	stderr_fd     int     = -1
	proc_handle   voidptr = unsafe { nil }
	job_handle    voidptr = unsafe { nil }
	stdin_handle  voidptr = unsafe { nil }
	stdout_handle voidptr = unsafe { nil }
	stderr_handle voidptr = unsafe { nil }
}

// ChildWaitOutcome carries the resolved exit code and POSIX signal of a reaped child.
struct ChildWaitOutcome {
	exit_code int
	signal    int
}

$if !linux && !macos && !windows {
	fn platform_spawn_confined(_cfg SpawnProcessConfig) !SpawnedChild {
		return error('vulpi.plugins.sidecar: unsupported host OS for sidecar spawn')
	}

	fn platform_write_pipe(_child &SpawnedChild, _data []u8) !int {
		return error('vulpi.plugins.sidecar: unsupported host OS')
	}

	fn platform_read_stdout(_child &SpawnedChild, mut _buf []u8) int {
		return 0
	}

	fn platform_read_stderr(_child &SpawnedChild, mut _buf []u8) int {
		return 0
	}

	fn platform_close_stdin(mut _child SpawnedChild) {}

	fn platform_close_stdout(mut _child SpawnedChild) {}

	fn platform_close_stderr(mut _child SpawnedChild) {}

	fn platform_wait_child(_child &SpawnedChild) !ChildWaitOutcome {
		return error('vulpi.plugins.sidecar: unsupported host OS')
	}

	fn platform_wait_child_nowait(_child &SpawnedChild) ! {
		return error('vulpi.plugins.sidecar: unsupported host OS')
	}

	fn platform_reap_child(_child &SpawnedChild) !ChildWaitOutcome {
		return error('vulpi.plugins.sidecar: unsupported host OS')
	}

	fn platform_terminate_tree(_child &SpawnedChild) ! {}

	fn platform_release_child(mut _child SpawnedChild) {}
}
