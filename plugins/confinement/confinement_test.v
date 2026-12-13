module confinement

import os

$if linux {
	#include <errno.h>
	#include <fcntl.h>
	#include <signal.h>
	#include <sys/socket.h>
	#include <sys/wait.h>
	#include <unistd.h>

	fn C.fork() i32
	fn C.waitpid(pid i32, wstatus &int, options int) i32
	fn C._exit(status int)
	fn C.pipe(pipefd &i32) int
	fn C.socket(domain i32, typ i32, protocol i32) i32
}

// test_capabilities_discovery verifies OS confinement probe fields.
fn test_capabilities_discovery() {
	caps := capabilities()
	assert caps.os != ''
	$if linux {
		assert caps.os == 'linux'
		assert caps.process_groups
		assert caps.rlimits
		assert caps.close_range_supported
	}
	$if macos {
		assert caps.os == 'macos'
		assert caps.process_groups
		assert caps.fd_cloexec
	}
	$if windows {
		assert caps.os == 'windows'
		assert caps.process_groups
		assert caps.job_objects
		assert caps.restricted_token
		assert caps.app_container_strategy == 'win32_job_kill_on_close+restricted_token'
	}
}

// test_policy_validation_and_seatbelt_generation checks fail-closed validation and SBPL output.
fn test_policy_validation_and_seatbelt_generation() {
	mut bad_path := false
	validate_policy(ConfinementPolicy{
		read_paths: ['  ']
	}) or { bad_path = true }
	assert bad_path

	mut bad_ports := false
	validate_policy(ConfinementPolicy{
		allow_network:     false
		allowed_tcp_ports: [u16(443)]
	}) or { bad_ports = true }
	assert bad_ports

	profile := build_seatbelt_profile(ConfinementPolicy{
		read_paths:    ['/tmp/read-only']
		write_paths:   ['/tmp/scratch']
		allow_network: false
	})
	assert profile.contains('(version 1)')
	assert profile.contains('(deny default)')
	assert profile.contains('(deny network*)')
	assert profile.contains('(allow file-read* (subpath "/tmp/read-only"))')
	assert profile.contains('(allow file-read* file-write* (subpath "/tmp/scratch"))')

	net_profile := build_seatbelt_profile(ConfinementPolicy{
		allow_network:     true
		allowed_tcp_ports: [u16(443)]
	})
	assert net_profile.contains('(allow network-outbound (remote tcp "*:443"))')

	wrapped := build_sandbox_exec_args(ConfinementPolicy{}, '/usr/bin/true', ['--flag'])
	assert wrapped.len == 5
	assert wrapped[0] == '/usr/bin/sandbox-exec'
	assert wrapped[1] == '-p'
	assert wrapped[3] == '/usr/bin/true'
	assert wrapped[4] == '--flag'
}

// test_seccomp_bpf_filter_and_kernel_enforcement verifies BPF program generation
// and real kernel-enforced Landlock + Seccomp + close_range + killpg inside a forked child.
fn test_seccomp_bpf_filter_and_kernel_enforcement() {
	$if linux {
		deny_net := build_seccomp_filter(ConfinementPolicy{
			allow_network:    false
			deny_raw_sockets: true
			deny_ptrace:      true
		})
		allow_net := build_seccomp_filter(ConfinementPolicy{
			allow_network:    true
			deny_raw_sockets: false
			deny_ptrace:      true
		})
		assert deny_net.len > allow_net.len

		caps := capabilities()
		base := os.join_path(os.temp_dir(), 'vulpi_confinement_${os.getpid()}')
		allowed_dir := os.join_path(base, 'allowed')
		forbidden_dir := os.join_path(base, 'forbidden')
		os.rmdir_all(base) or {}
		defer { os.rmdir_all(base) or {} }
		os.mkdir_all(allowed_dir)!
		os.mkdir_all(forbidden_dir)!
		allowed_file := os.join_path(allowed_dir, 'ok.txt')
		forbidden_file := os.join_path(forbidden_dir, 'secret.txt')
		os.write_file(allowed_file, 'visible')!
		os.write_file(forbidden_file, 'hidden')!

		// Create a pipe fd (>= 3) to verify close_inherited_fds closes leaked fds.
		mut fds := [2]i32{}
		assert C.pipe(&fds[0]) == 0
		leak_read_fd := fds[0]
		leak_write_fd := fds[1]
		defer {
			C.close(leak_read_fd)
			C.close(leak_write_fd)
		}

		pid := C.fork()
		assert pid >= 0
		if pid == 0 {
			enforce_mandatory := caps.landlock_fs && caps.seccomp_bpf
			report := apply_current_process(ConfinementPolicy{
				mandatory:             enforce_mandatory
				read_paths:            [allowed_dir]
				write_paths:           []
				allow_network:         false
				deny_raw_sockets:      true
				deny_ptrace:           true
				isolate_process_group: true
				close_inherited_fds:   true
				max_open_files:        64
			}) or {
				C._exit(2)
				return
			}
			// 1. Leaked fd >= 3 must now be closed.
			if C.fcntl(leak_write_fd, C.F_GETFD, 0) != -1 {
				C._exit(3)
			}
			// 2. Landlock enforcement verification (when active on kernel).
			if report.enforced_landlock {
				ok_fd := C.open(&char(allowed_file.str), C.O_RDONLY)
				if ok_fd < 0 {
					C._exit(4)
				}
				C.close(ok_fd)
				bad_fd := C.open(&char(forbidden_file.str), C.O_RDONLY)
				if bad_fd >= 0 {
					C.close(bad_fd)
					C._exit(5)
				}
				ro_write := os.join_path(allowed_dir, 'nope.txt')
				wr_fd := C.open(&char(ro_write.str), C.O_WRONLY | C.O_CREAT, 0o600)
				if wr_fd >= 0 {
					C.close(wr_fd)
					C._exit(6)
				}
			}
			// 3. Seccomp enforcement verification (blocks IPv4 + raw packet sockets).
			if report.enforced_seccomp {
				sock_inet := C.socket(C.AF_INET, C.SOCK_STREAM, 0)
				if sock_inet >= 0 {
					C.close(sock_inet)
					C._exit(7)
				}
				sock_pkt := C.socket(C.AF_PACKET, C.SOCK_RAW, 0)
				if sock_pkt >= 0 {
					C.close(sock_pkt)
					C._exit(8)
				}
			}
			C._exit(0)
		}
		mut status := 0
		assert C.waitpid(pid, &status, 0) == pid
		assert status == 0, 'forked confinement child failed with raw status ${status}'
	}
}

// test_linux_process_group_tree_kill verifies `setpgid` + `terminate_process_group`.
fn test_linux_process_group_tree_kill() {
	$if linux {
		mut p := [2]i32{}
		assert C.pipe(&p[0]) == 0
		pid := C.fork()
		assert pid >= 0
		if pid == 0 {
			C.setpgid(0, 0)
			C.close(p[0])
			// Signal parent that setpgid is active.
			msg := u8(1)
			C.write(p[1], &msg, 1)
			C.close(p[1])
			for {
				C.sleep(1)
			}
			C._exit(0)
		}
		C.close(p[1])
		mut ack := u8(0)
		_ = C.read(p[0], &ack, 1)
		C.close(p[0])
		terminate_process_group(int(pid))!
		mut status := 0
		assert C.waitpid(pid, &status, 0) == pid
		// Killed by signal 9 (SIGKILL) -> status & 0x7f == 9.
		assert (status & 0x7f) == C.SIGKILL
	}
}

fn test_non_mandatory_rlimit_failure_reports_false() {
	$if linux {
		pid := C.fork()
		assert pid >= 0
		if pid == 0 {
			// Invalid resource id -1 should fail setrlimit without aborting when mandatory == false.
			mut ok := true
			apply_clamp_rlimit(-1, 1024) or { ok = false }
			if ok {
				C._exit(2)
			}
			C._exit(0)
		}
		mut status := 0
		assert C.waitpid(pid, &status, 0) == pid
		assert status == 0
	}
}
