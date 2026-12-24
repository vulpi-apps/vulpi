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
	fn C.waitpid(pid i32, wstatus &i32, options i32) i32
	fn C._exit(status i32)
	fn C.pipe(pipefd &i32) i32
	fn C.socket(domain i32, typ i32, protocol i32) i32
	fn C.socketpair(domain i32, typ i32, protocol i32, sv &i32) i32
	fn C.symlink(target &char, linkpath &char) i32
	fn C.rename(oldpath &char, newpath &char) i32
	fn C.unlink(pathname &char) i32
	fn C.mkdir(pathname &char, mode u32) i32
	fn C.truncate(path &char, length i64) i32
	fn C.setsid() i32
	fn C.opendir(name &char) voidptr
	fn C.closedir(dirp voidptr) i32
	fn C.bind(sockfd i32, addr voidptr, addrlen u32) i32
	fn C.sendto(sockfd i32, buf voidptr, len uint, flags i32, dest_addr voidptr, addrlen u32) i32
	fn C.uname(buf voidptr) i32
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
			// 1. Leaked fd >= 3 must now be marked FD_CLOEXEC (or closed).
			fd_flags := C.fcntl(leak_write_fd, C.F_GETFD, 0)
			if fd_flags != -1 && (fd_flags & C.FD_CLOEXEC) == 0 {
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
		mut status := i32(0)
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
		mut status := i32(0)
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
		mut status := i32(0)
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
		mut status := i32(0)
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
		mut status := i32(0)
		assert C.waitpid(pid, &status, 0) == pid
		assert status == 0, 'conf gaps child failed with raw status ${status} (exit=${status >> 8})'
	}
}

fn test_conf_1_path_rules_device_and_write_exec() {
	// Verify LandlockRights bitmask conversion and Seatbelt generation across platforms.
	full := LandlockRights{
		read_file:    true
		read_dir:     true
		write_file:   true
		remove_dir:   true
		remove_file:  true
		make_dir:     true
		make_reg:     true
		make_sym:     true
		make_fifo:    true
		make_sock:    true
		make_char:    true
		make_block:   true
		truncate:     true
		refer:        true
		execute:      true
		ioctl_dev:    true
		resolve_unix: true
	}
	assert full.any()
	assert !LandlockRights{}.any()

	sb := build_seatbelt_profile(ConfinementPolicy{
		path_rules: [
			PathRule{
				path:   '/tmp/wx-dir'
				rights: LandlockRights{
					read_file:  true
					write_file: true
					execute:    true
				}
			},
			PathRule{
				path:   '/dev/urandom'
				rights: LandlockRights{
					read_file: true
					ioctl_dev: true
				}
			},
		]
	})
	assert sb.contains('(allow process-exec file-read* file-write*')
	assert sb.contains('/tmp/wx-dir')
	assert sb.contains('(allow file-ioctl')
	assert sb.contains('/dev/urandom')

	$if linux {
		mask := landlock_rights_to_mask(full)
		assert (mask & landlock_fs_execute) != 0
		assert (mask & landlock_fs_write_file) != 0
		assert (mask & landlock_fs_read_file) != 0
		assert (mask & landlock_fs_ioctl_dev) != 0
		assert (mask & landlock_fs_truncate) != 0
		assert (mask & landlock_fs_refer) != 0
		assert (mask & landlock_fs_resolve_unix) != 0

		caps := capabilities()
		if !caps.landlock_fs {
			return
		}
		base := os.join_path(os.temp_dir(), 'vulpi_conf1_${os.getpid()}')
		wx_dir := os.join_path(base, 'wx')
		ro_dir := os.join_path(base, 'ro')
		os.rmdir_all(base) or {}
		defer { os.rmdir_all(base) or {} }
		os.mkdir_all(wx_dir)!
		os.mkdir_all(ro_dir)!
		os.write_file(os.join_path(ro_dir, 'ro.txt'), 'readonly')!

		pid := C.fork()
		assert pid >= 0
		if pid == 0 {
			report := apply_current_process(ConfinementPolicy{
				mandatory:           true
				read_paths:          [ro_dir]
				close_inherited_fds: false
				path_rules:          [
					PathRule{
						path:     '/dev/urandom'
						rights:   LandlockRights{
							read_file: true
						}
						required: true
					},
					PathRule{
						path:     wx_dir
						rights:   LandlockRights{
							read_file:  true
							read_dir:   true
							write_file: true
							make_reg:   true
							truncate:   true
							execute:    true
						}
						required: true
					},
					PathRule{
						path:     os.join_path(base, 'optional_nonexistent')
						rights:   LandlockRights{
							read_file: true
						}
						required: false
					},
				]
			}) or {
				C._exit(2)
				return
			}
			if !report.enforced_landlock {
				C._exit(3)
			}
			// /dev/urandom readable, not writable.
			ufd := C.open(c'/dev/urandom', C.O_RDONLY)
			if ufd < 0 {
				C._exit(4)
			}
			C.close(ufd)
			// wx_dir is writable AND allows execute right; /dev/zero stays blocked.
			wx_file := os.join_path(wx_dir, 'test.txt')
			wfd := C.open(&char(wx_file.str), C.O_RDWR | C.O_CREAT | C.O_TRUNC, 0o700)
			if wfd < 0 {
				C._exit(5)
			}
			C.close(wfd)
			zfd := C.open(c'/dev/zero', C.O_RDONLY)
			if zfd >= 0 {
				C.close(zfd)
				C._exit(6)
			}
			C._exit(0)
		}
		mut status := i32(0)
		assert C.waitpid(pid, &status, 0) == pid
		assert status == 0, 'CONF-1 child failed with raw status ${status} (exit=${status >> 8})'
	}
}

fn test_conf_2_parent_prepare_before_fork_noalloc_child() {
	$if linux {
		caps := capabilities()
		if !caps.landlock_fs || !caps.seccomp_bpf {
			return
		}
		base := os.join_path(os.temp_dir(), 'vulpi_conf2_${os.getpid()}')
		allowed := os.join_path(base, 'allowed')
		denied := os.join_path(base, 'denied')
		os.rmdir_all(base) or {}
		defer { os.rmdir_all(base) or {} }
		os.mkdir_all(allowed)!
		os.mkdir_all(denied)!
		ok_file := os.join_path(allowed, 'ok.txt')
		bad_file := os.join_path(denied, 'bad.txt')
		os.write_file(ok_file, 'ok')!
		os.write_file(bad_file, 'bad')!

		policy := ConfinementPolicy{
			mandatory:        true
			read_paths:       [allowed]
			allow_network:    false
			deny_raw_sockets: true
			deny_ptrace:      true
		}
		// CONF-2: Build Landlock ruleset FD and Seccomp BPF array in parent BEFORE fork().
		prep := prepare_landlock_ruleset(policy)!
		assert prep.ruleset_fd >= 0
		c_insns := prepare_seccomp_c_filter(policy)
		assert c_insns.len > 0

		pid := C.fork()
		assert pid >= 0
		if pid == 0 {
			// Child performs strictly async-signal-safe, zero-allocation enforcement.
			if enforce_landlock_ruleset_noalloc(prep.ruleset_fd) != 0 {
				C._exit(2)
			}
			C.close(prep.ruleset_fd)
			if enforce_seccomp_noalloc(unsafe { &C.sock_filter(c_insns.data) }, i32(c_insns.len)) != 0 {
				C._exit(3)
			}
			ok_fd := C.open(&char(ok_file.str), C.O_RDONLY)
			if ok_fd < 0 {
				C._exit(4)
			}
			C.close(ok_fd)
			bad_fd := C.open(&char(bad_file.str), C.O_RDONLY)
			if bad_fd >= 0 {
				C.close(bad_fd)
				C._exit(5)
			}
			sock := C.socket(C.AF_INET, C.SOCK_STREAM, 0)
			if sock >= 0 {
				C.close(sock)
				C._exit(6)
			}
			C._exit(0)
		}
		// Close ruleset FD in parent immediately after fork().
		close_landlock_ruleset(prep.ruleset_fd)
		assert C.fcntl(prep.ruleset_fd, C.F_GETFD, 0) == -1
		mut status := i32(0)
		assert C.waitpid(pid, &status, 0) == pid
		assert status == 0, 'CONF-2 child failed with raw status ${status} (exit=${status >> 8})'
	}
}

fn test_conf_3_cloexec_and_close_range_error_fallbacks() {
	$if linux {
		// Verify direct fallback marks open pipe FDs >= 3 with FD_CLOEXEC and keeps pipe open.
		mut p := [2]i32{}
		assert C.pipe(&p[0]) == 0
		defer {
			C.close(p[0])
			C.close(p[1])
		}
		assert (C.fcntl(p[1], C.F_GETFD, 0) & C.FD_CLOEXEC) == 0

		pid_fb := C.fork()
		assert pid_fb >= 0
		if pid_fb == 0 {
			mark_fds_cloexec_fallback(3) or { C._exit(2) }
			flags := C.fcntl(p[1], C.F_GETFD, 0)
			if flags < 0 || (flags & C.FD_CLOEXEC) == 0 {
				C._exit(3)
			}
			C._exit(0)
		}
		mut st_fb := i32(0)
		assert C.waitpid(pid_fb, &st_fb, 0) == pid_fb
		assert st_fb == 0

		// Verify close_inherited_fds falls back cleanly when close_range returns EINVAL or EPERM.
		caps := capabilities()
		if !caps.seccomp_bpf {
			return
		}
		for sim_err in [int(C.EINVAL), int(C.EPERM)] {
			pid := C.fork()
			assert pid >= 0
			if pid == 0 {
				apply_seccomp(ConfinementPolicy{
					mandatory:             false
					allow_network:         true
					deny_raw_sockets:      false
					deny_ptrace:           false
					extra_denied_syscalls: [
						SyscallDenyRule{
							syscall_nr: int(nr_close_range)
							name:       'close_range'
							err_no:     sim_err
						},
					]
				}) or { C._exit(2) }
				// Confirm close_range indeed returns sim_err here.
				if C.syscall(nr_close_range, u64(3), u64(0xffffffff), close_range_cloexec) == 0
					|| int(C.errno) != sim_err {
					C._exit(3)
				}
				// close_inherited_fds must fall back cleanly instead of failing.
				close_inherited_fds() or { C._exit(4) }
				flags := C.fcntl(p[1], C.F_GETFD, 0)
				if flags < 0 || (flags & C.FD_CLOEXEC) == 0 {
					C._exit(5)
				}
				C._exit(0)
			}
			mut status := i32(0)
			assert C.waitpid(pid, &status, 0) == pid
			assert status == 0, 'CONF-3 fallback test (errno=${sim_err}) failed with status ${status} (exit=${status >> 8})'
		}
	}
}

fn test_conf_4_extra_denied_syscalls_custom_errno() {
	$if linux {
		insns := build_seccomp_filter(ConfinementPolicy{
			extra_denied_syscalls: [
				SyscallDenyRule{
					syscall_nr: int(C.SYS_uname)
					name:       'uname'
					err_no:     int(C.ENOSYS)
				},
				SyscallDenyRule{
					syscall_nr: int(C.SYS_getuid)
					name:       'getuid'
					err_no:     int(C.EACCES)
				},
			]
		})
		assert insns.any(it.k == u32(C.SYS_uname))
		assert insns.any(it.k == (seccomp_ret_errno | u32(C.ENOSYS)))
		assert insns.any(it.k == (seccomp_ret_errno | u32(C.EACCES)))

		caps := capabilities()
		if !caps.seccomp_bpf {
			return
		}
		pid := C.fork()
		assert pid >= 0
		if pid == 0 {
			apply_seccomp(ConfinementPolicy{
				mandatory:             false
				allow_network:         true
				deny_raw_sockets:      false
				deny_ptrace:           false
				extra_denied_syscalls: [
					SyscallDenyRule{
						syscall_nr: int(C.SYS_uname)
						name:       'uname'
						err_no:     int(C.ENOSYS)
					},
				]
			}) or { C._exit(2) }
			mut ubuf := [512]u8{}
			if C.uname(&ubuf[0]) == 0 || int(C.errno) != C.ENOSYS {
				C._exit(3)
			}
			C._exit(0)
		}
		mut status := i32(0)
		assert C.waitpid(pid, &status, 0) == pid
		assert status == 0, 'CONF-4 child failed with status ${status} (exit=${status >> 8})'
	}
}

fn test_conf_5_typed_confinement_error_and_check_policy_support() {
	// Valid policy succeeds.
	tmp_ok := os.temp_dir()
	caps := check_policy_support(ConfinementPolicy{
		mandatory:  false
		path_rules: [
			PathRule{
				path:     tmp_ok
				rights:   LandlockRights{
					read_file: true
					read_dir:  true
				}
				required: true
			},
			PathRule{
				path:     os.join_path(tmp_ok, 'missing_optional_conf5_${os.getpid()}')
				rights:   LandlockRights{
					read_file: true
				}
				required: false
			},
		]
	})!
	assert caps.os != ''

	// Invalid policy returns typed ConfinementError with .invalid_policy.
	mut got_invalid := false
	check_policy_support(ConfinementPolicy{
		extra_denied_syscalls: [
			SyscallDenyRule{
				syscall_nr: -1
			},
		]
	}) or {
		if err is ConfinementError {
			got_invalid = err.reason == .invalid_policy
		}
	}
	assert got_invalid

	// Missing required PathRule returns typed ConfinementError with .rule_path_missing and path.
	$if linux || macos {
		missing_path := os.join_path(tmp_ok, 'missing_required_conf5_${os.getpid()}')
		mut got_missing := false
		mut captured_path := ''
		check_policy_support(ConfinementPolicy{
			mandatory:  false
			path_rules: [
				PathRule{
					path:     missing_path
					rights:   LandlockRights{
						read_file: true
					}
					required: true
				},
			]
		}) or {
			if err is ConfinementError {
				got_missing = err.reason == .rule_path_missing
				captured_path = err.path
			}
		}
		assert got_missing
		assert captured_path == missing_path
	}
}

fn test_conf_6_custom_seatbelt_profile_and_params() {
	custom_sb := '(version 1)\n(allow default)\n(deny file-write* (subpath (param "WORK_DIR")))'
	policy := ConfinementPolicy{
		custom_seatbelt_profile: custom_sb
		seatbelt_params:         {
			'WORK_DIR': '/tmp/work'
			'APP_DIR':  '/Applications/App'
		}
	}
	validate_policy(policy)!
	assert build_seatbelt_profile(policy) == custom_sb

	argv := build_sandbox_exec_args(policy, '/usr/bin/tool', ['--arg'])
	assert argv == [
		'/usr/bin/sandbox-exec',
		'-D',
		'APP_DIR=/Applications/App',
		'-D',
		'WORK_DIR=/tmp/work',
		'-p',
		custom_sb,
		'/usr/bin/tool',
		'--arg',
	]

	for bad_key in ['', 'BAD=KEY', 'BAD KEY', 'BAD\nKEY'] {
		mut rejected := false
		validate_policy(ConfinementPolicy{
			seatbelt_params: {
				bad_key: 'val'
			}
		}) or {
			if err is ConfinementError {
				rejected = err.reason == .invalid_policy
			}
		}
		assert rejected, 'expected invalid_policy for seatbelt_params key "${bad_key}"'
	}
}

fn test_seccomp_fail_closed_on_unsupported_architecture() {
	$if linux {
		// Capabilities helper must report seccomp unavailable for unknown arch (0).
		assert !detect_seccomp_support_for_arch(0)

		// validate_seccomp_arch must fail closed with .seccomp_unsupported on arch 0.
		mut val_err := false
		validate_seccomp_arch(0) or {
			if err is ConfinementError {
				val_err = err.reason == .seccomp_unsupported
			}
		}
		assert val_err

		// build_seccomp_filter_for_arch must refuse to construct a filter without an arch check.
		mut build_err := false
		build_seccomp_filter_for_arch(ConfinementPolicy{}, 0) or {
			if err is ConfinementError {
				build_err = err.reason == .seccomp_unsupported
			}
			[]SeccompInstruction{}
		}
		assert build_err

		// Supported architectures always start with the 3-instruction audit arch guard.
		arch := seccomp_audit_arch()
		$if amd64 || arm64 {
			assert arch != 0
			prog := build_seccomp_filter_for_arch(ConfinementPolicy{}, arch)!
			assert prog.len >= 3
			assert prog[0].code == (bpf_ld | bpf_w | bpf_abs)
			assert prog[0].k == seccomp_data_arch_offset
			assert prog[1].code == (bpf_jmp | bpf_jeq | bpf_k)
			assert prog[1].k == arch
			assert prog[2].code == (bpf_ret | bpf_k)
			assert prog[2].k == seccomp_ret_kill_process
		}
	}
}
