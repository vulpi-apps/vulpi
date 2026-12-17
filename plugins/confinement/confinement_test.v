module confinement

import os

$if linux {
	#include <errno.h>
	#include <fcntl.h>
	#include <signal.h>
	#include <sys/socket.h>
	#include <sys/stat.h>
	#include <sys/syscall.h>
	#include <sys/wait.h>
	#include <unistd.h>

	fn C.fork() i32
	fn C.waitpid(pid i32, wstatus &int, options int) i32
	fn C._exit(status int)
	fn C.pipe(pipefd &i32) int
	fn C.socket(domain i32, typ i32, protocol i32) i32
	fn C.socketpair(domain i32, typ i32, protocol i32, sv &i32) int
	fn C.symlink(target &char, linkpath &char) int
	fn C.rename(oldpath &char, newpath &char) int
	fn C.unlink(pathname &char) int
	fn C.mkdir(pathname &char, mode u32) int
	fn C.truncate(path &char, length i64) int
	fn C.setsid() i32
	fn C.opendir(name &char) voidptr
	fn C.closedir(dirp voidptr) int
	fn C.bind(sockfd i32, addr voidptr, addrlen u32) int
	fn C.sendto(sockfd i32, buf voidptr, len uint, flags int, dest_addr voidptr, addrlen u32) int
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

	mut bad_owned := false
	validate_policy(ConfinementPolicy{
		owned_write_paths: ['']
	}) or { bad_owned = true }
	assert bad_owned

	mut bad_append := false
	validate_policy(ConfinementPolicy{
		append_create_paths: ['a\0b']
	}) or { bad_append = true }
	assert bad_append

	profile := build_seatbelt_profile(ConfinementPolicy{
		read_paths:          ['/tmp/read-only']
		write_paths:         ['/tmp/scratch']
		owned_write_paths:   ['/tmp/owned']
		append_create_paths: ['/tmp/assets']
		deny_symlinks:       true
		allow_network:       false
	})
	assert profile.contains('(version 1)')
	assert profile.contains('(deny default)')
	assert profile.contains('(deny network*)')
	assert profile.contains('(allow file-read* (subpath "/tmp/read-only"))')
	assert profile.contains('(allow file-read* file-write* (subpath "/tmp/scratch"))')
	assert profile.contains('(allow file-read* file-write* (subpath "/tmp/owned"))')
	assert profile.contains('(allow file-read-data file-write-data (subpath "/tmp/assets"))')
	assert profile.contains('(allow file-write-create (require-all (subpath "/tmp/assets") (vnode-type REGULAR-FILE)))')
	deny_sym_idx := profile.index('(deny file-write-create (vnode-type SYMLINK))') or { -1 }
	append_idx := profile.index('(allow file-write-create (require-all (subpath "/tmp/assets") (vnode-type REGULAR-FILE)))') or {
		-1
	}
	assert deny_sym_idx > append_idx && append_idx > 0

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

// test_strict_seccomp_owned_append_and_rlimit_data verifies Dez parity confinement:
// RLIMIT_DATA, owned_write_paths (no Refer/MakeSym), append_create_paths (no unlink/mkdir),
// and strict_seccomp (AF_UNIX, io_uring_setup ENOSYS, fchmodat/truncate/setsid/setpgid/prlimit64).
fn test_strict_seccomp_owned_append_and_rlimit_data() {
	$if linux {
		base_bpf := build_seccomp_filter(ConfinementPolicy{
			strict_seccomp: false
		})
		strict_bpf := build_seccomp_filter(ConfinementPolicy{
			strict_seccomp: true
		})
		assert strict_bpf.len > base_bpf.len + 30

		caps := capabilities()
		base := os.join_path(os.temp_dir(), 'vulpi_strict_conf_${os.getpid()}')
		owned_a := os.join_path(base, 'owned_a')
		owned_b := os.join_path(base, 'owned_b')
		append_dir := os.join_path(base, 'assets')
		os.rmdir_all(base) or {}
		defer { os.rmdir_all(base) or {} }
		os.mkdir_all(owned_a)!
		os.mkdir_all(owned_b)!
		os.mkdir_all(append_dir)!
		src_in_a := os.join_path(owned_a, 'src.txt')
		dst_in_b := os.join_path(owned_b, 'dst.txt')
		existing_asset := os.join_path(append_dir, 'existing.txt')
		new_asset := os.join_path(append_dir, 'created.txt')
		os.write_file(src_in_a, 'owned-data')!
		os.write_file(existing_asset, 'keep-me')!

		pid := C.fork()
		assert pid >= 0
		if pid == 0 {
			enforce_mandatory := caps.landlock_fs && caps.seccomp_bpf
			data_cap := u64(512 * 1024 * 1024)
			report := apply_current_process(ConfinementPolicy{
				mandatory:             enforce_mandatory
				owned_write_paths:     [owned_a, owned_b]
				append_create_paths:   [append_dir]
				deny_symlinks:         true
				strict_seccomp:        true
				allow_network:         false
				deny_raw_sockets:      true
				deny_ptrace:           true
				isolate_process_group: true
				close_inherited_fds:   true
				max_data_bytes:        data_cap
			}) or {
				C._exit(2)
				return
			}
			// 1. Verify RLIMIT_DATA was clamped to <= 512 MiB.
			mut rl := C.rlimit{}
			if C.getrlimit(C.RLIMIT_DATA, &rl) != 0 || rl.rlim_cur > data_cap {
				C._exit(3)
			}
			// 2. Verify Landlock owned_write_paths + append_create_paths + deny_symlinks.
			if report.enforced_landlock {
				created_a := os.join_path(owned_a, 'created.txt')
				cfd := C.open(&char(created_a.str), C.O_WRONLY | C.O_CREAT | C.O_TRUNC,
					0o600)
				if cfd < 0 {
					C._exit(4)
				}
				C.close(cfd)
				if C.unlink(&char(created_a.str)) != 0 {
					C._exit(5)
				}
				sym_a := os.join_path(owned_a, 'sym.txt')
				if C.symlink(&char(src_in_a.str), &char(sym_a.str)) == 0 {
					C._exit(6)
				}
				if report.landlock_abi >= 2 {
					if C.rename(&char(src_in_a.str), &char(dst_in_b.str)) == 0 {
						C._exit(7)
					}
				}
				afd := C.open(&char(new_asset.str), C.O_WRONLY | C.O_CREAT | C.O_TRUNC,
					0o600)
				if afd < 0 {
					C._exit(8)
				}
				C.close(afd)
				if C.unlink(&char(existing_asset.str)) == 0 {
					C._exit(9)
				}
				sub_dir := os.join_path(append_dir, 'subdir')
				if C.mkdir(&char(sub_dir.str), 0o700) == 0 {
					C._exit(10)
				}
				sym_asset := os.join_path(append_dir, 'sym.txt')
				if C.symlink(&char(existing_asset.str), &char(sym_asset.str)) == 0 {
					C._exit(11)
				}
			}
			// 3. Verify strict_seccomp rules.
			if report.enforced_seccomp {
				unix_s := C.socket(C.AF_UNIX, C.SOCK_STREAM, 0)
				if unix_s >= 0 || int(C.errno) != C.EPERM {
					if unix_s >= 0 {
						C.close(unix_s)
					}
					C._exit(12)
				}
				mut sv := [2]i32{}
				if C.socketpair(C.AF_UNIX, C.SOCK_STREAM, 0, &sv[0]) != 0 {
					C._exit(13)
				}
				C.close(sv[0])
				C.close(sv[1])

				if C.syscall(i64(425), voidptr(0), voidptr(0)) >= 0
					|| int(C.errno) != C.ENOSYS {
					C._exit(14)
				}
				if C.truncate(&char(src_in_a.str), 0) == 0 || int(C.errno) != C.EPERM {
					C._exit(15)
				}
				if C.setsid() >= 0 || int(C.errno) != C.EPERM {
					C._exit(16)
				}
				if C.setpgid(0, 0) == 0 || int(C.errno) != C.EPERM {
					C._exit(17)
				}
				if C.syscall(i64(C.SYS_fchmodat), voidptr(C.AT_FDCWD), voidptr(src_in_a.str),
					voidptr(0o600), voidptr(0)) == 0 || int(C.errno) != C.EPERM {
					C._exit(18)
				}
				// prlimit64 with pid != 0 must fail EPERM; pid == 0 must succeed.
				if C.syscall(i64(C.SYS_prlimit64), voidptr(1), voidptr(C.RLIMIT_NOFILE),
					voidptr(0), voidptr(&rl)) == 0 || int(C.errno) != C.EPERM {
					C._exit(19)
				}
				if C.syscall(i64(C.SYS_prlimit64), voidptr(0), voidptr(C.RLIMIT_NOFILE),
					voidptr(0), voidptr(&rl)) != 0 {
					C._exit(20)
				}
			}
			C._exit(0)
		}
		mut status := 0
		assert C.waitpid(pid, &status, 0) == pid
		assert status == 0, 'strict confinement child failed with raw status ${status} (exit=${status >> 8})'
	}
}

fn test_seatbelt_sh_allows_bash_variant_without_loosening_binaries() {
	sb_sh := build_seatbelt_profile(ConfinementPolicy{
		exec_paths: ['/bin/sh']
	})
	assert sb_sh.contains('(allow process-exec file-read* (subpath "/bin/sh"))')
	assert sb_sh.contains('(allow process-exec file-read* (subpath "/bin/bash"))')

	sb_bin := build_seatbelt_profile(ConfinementPolicy{
		exec_paths: ['/usr/local/bin/dez-deno']
	})
	assert sb_bin.contains('(allow process-exec file-read* (subpath "/usr/local/bin/dez-deno"))')
	assert !sb_bin.contains('/bin/bash')
}

fn test_conf_socket_allowlist_x32_resolve_unix_and_exec_no_readdir() {
	$if linux {
		caps := capabilities()
		base := os.join_path(os.temp_dir(), 'vulpi_conf_gaps_${os.getpid()}')
		exec_dir := os.join_path(base, 'execdir')
		outside_dir := os.join_path(base, 'outside')
		os.rmdir_all(base) or {}
		defer { os.rmdir_all(base) or {} }
		os.mkdir_all(exec_dir)!
		os.mkdir_all(outside_dir)!
		os.write_file(os.join_path(exec_dir, 'lib.so'), 'ok')!
		os.write_file(os.join_path(outside_dir, 'secret.txt'), 'nope')!

		// CONF-2: ABI 9 mask includes RESOLVE_UNIX.
		assert (landlock_fs_mask_for_abi(9) & landlock_fs_resolve_unix) != 0
		assert (landlock_fs_mask_for_abi(8) & landlock_fs_resolve_unix) == 0

		// CONF-3: On amd64, filter includes x32 check for 0x40000000.
		$if amd64 {
			insns := build_seccomp_filter(ConfinementPolicy{})
			assert insns.any(it.k == u32(0x40000000))
		}

		// CONF-1 & CONF-2 & CONF-9 & CONF-10: Fork child to test kernel enforcement.
		sock_path := os.join_path(outside_dir, 'test.sock')
		mut host_sock := i32(-1)
		mut sun := [110]u8{}
		if sock_path.len < 100 {
			host_sock = C.socket(C.AF_UNIX, C.SOCK_DGRAM, 0)
			if host_sock >= 0 {
				unsafe {
					*(&u16(&sun[0])) = u16(C.AF_UNIX)
					C.memcpy(&sun[2], sock_path.str, sock_path.len)
				}
				if C.bind(host_sock, voidptr(&sun[0]), u32(2 + sock_path.len + 1)) != 0 {
					C.close(host_sock)
					host_sock = -1
				}
			}
		}
		defer {
			if host_sock >= 0 {
				C.close(host_sock)
			}
		}

		pid := C.fork()
		assert pid >= 0
		if pid == 0 {
			report := apply_current_process(ConfinementPolicy{
				mandatory:           false
				exec_paths:          [exec_dir]
				read_paths:          [os.join_path(base, 'nonexistent_optional_rule')]
				allow_network:       false
				deny_raw_sockets:    true
				strict_seccomp:      true
				close_inherited_fds: false
			}) or {
				C._exit(2)
				return
			}
			// CONF-9: Non-mandatory missing rule must NOT disable Landlock for valid rules!
			if caps.landlock_fs && !report.enforced_landlock {
				C._exit(3)
			}
			if report.enforced_landlock {
				// Outside dir must still be blocked despite missing optional read rule.
				bad_fd := C.open(&char(os.join_path(outside_dir, 'secret.txt').str), C.O_RDONLY)
				if bad_fd >= 0 {
					C.close(bad_fd)
					C._exit(4)
				}
				// CONF-10: exec_paths allows reading file, denies opendir (READ_DIR stripped).
				lib_fd := C.open(&char(os.join_path(exec_dir, 'lib.so').str), C.O_RDONLY)
				if lib_fd < 0 {
					C._exit(5)
				}
				C.close(lib_fd)
				d := C.opendir(&char(exec_dir.str))
				if !isnil(d) {
					C.closedir(d)
					C._exit(6)
				}
				// CONF-2: ABI >= 9 RESOLVE_UNIX blocks sendto() on outside path Unix socket.
				if report.landlock_abi >= 9 && host_sock >= 0 {
					mut dg := [2]i32{}
					if C.socketpair(C.AF_UNIX, C.SOCK_DGRAM, 0, &dg[0]) == 0 {
						ping := 'hi'
						sent := C.sendto(dg[0], ping.str, uint(2), 0, voidptr(&sun[0]),
							u32(2 + sock_path.len + 1))
						C.close(dg[0])
						C.close(dg[1])
						if sent >= 0 || int(C.errno) != C.EACCES {
							C._exit(10)
						}
					}
				}
			}
			// CONF-1: Unlisted socket families (e.g. AF_SMC=43, AF_VSOCK=40, AF_ALG=38) must return EPERM.
			if report.enforced_seccomp {
				for fam in [43, 40, 38] {
					s := C.socket(i32(fam), C.SOCK_STREAM, 0)
					if s >= 0 {
						C.close(s)
						C._exit(7)
					}
					if int(C.errno) != C.EPERM {
						C._exit(8)
					}
				}
				// socketpair(AF_UNIX, ...) must still succeed!
				mut sv := [2]i32{}
				if C.socketpair(C.AF_UNIX, C.SOCK_DGRAM, 0, &sv[0]) != 0 {
					C._exit(9)
				}
				C.close(sv[0])
				C.close(sv[1])
			}
			C._exit(0)
		}
		mut status := 0
		assert C.waitpid(pid, &status, 0) == pid
		assert status == 0, 'conf gaps child failed with raw status ${status} (exit=${status >> 8})'
	}
}
