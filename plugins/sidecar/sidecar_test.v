module sidecar

import os
import sync
import time
import vulpi.capabilities
import vulpi.ipc
import vulpi.plugins.confinement

const helper_c_src = '
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <windows.h>
#include <io.h>
#include <fcntl.h>
#else
#include <errno.h>
#include <netinet/in.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <unistd.h>
#endif

int main(int argc, char **argv) {
#ifdef _WIN32
	_setmode(_fileno(stdin), _O_BINARY);
	_setmode(_fileno(stdout), _O_BINARY);
	_setmode(_fileno(stderr), _O_BINARY);
#endif
	if (argc < 2) {
		fprintf(stderr, "missing mode\\n");
		return 2;
	}
	const char *mode = argv[1];
	if (strcmp(mode, "echo-stdin") == 0) {
		char buf[1024];
		for (;;) {
			size_t n = fread(buf, 1, sizeof(buf), stdin);
			if (n == 0) break;
			fwrite("OUT:", 1, 4, stdout);
			fwrite(buf, 1, n, stdout);
			fflush(stdout);
			fwrite("ERR:", 1, 4, stderr);
			fwrite(buf, 1, n, stderr);
			fflush(stderr);
		}
		return 0;
	}
	if (strcmp(mode, "binary") == 0) {
		unsigned char raw[4] = { 0x00, 0x01, 0xfe, 0xff };
		fwrite(raw, 1, 4, stdout);
		fflush(stdout);
		return 0;
	}
	if (strcmp(mode, "flood") == 0) {
		char blk[4096];
		memset(blk, 65, sizeof(blk));
		for (int i = 0; i < 64; i++) {
			fwrite(blk, 1, sizeof(blk), stdout);
			fflush(stdout);
		}
		return 0;
	}
	if (strcmp(mode, "flood-exact") == 0) {
		char blk[16384];
		memset(blk, 66, sizeof(blk));
		fwrite(blk, 1, sizeof(blk), stdout);
		fflush(stdout);
#ifdef _WIN32
		Sleep(25);
#else
		usleep(25000);
#endif
		fwrite(blk, 1, 4096, stdout);
		fflush(stdout);
		return 0;
	}
	if (strcmp(mode, "sleep") == 0) {
		fprintf(stdout, "READY\\n");
		fflush(stdout);
		for (int i = 0; i < 300; i++) {
#ifdef _WIN32
			Sleep(100);
#else
			usleep(100000);
#endif
		}
		return 0;
	}
	if (strcmp(mode, "spawn-grandchild") == 0) {
#ifdef _WIN32
		fprintf(stdout, "0\\n");
		fflush(stdout);
		for (int i = 0; i < 300; i++) Sleep(100);
		return 0;
#else
		pid_t gc = fork();
		if (gc == 0) {
			for (int i = 0; i < 300; i++) usleep(100000);
			_exit(0);
		}
		fprintf(stdout, "%d\\n", (int)gc);
		fflush(stdout);
		for (int i = 0; i < 300; i++) usleep(100000);
		return 0;
#endif
	}
	if (strcmp(mode, "args-dump") == 0) {
		for (int i = 2; i < argc; i++) {
			printf("%s\\n", argv[i]);
		}
		fflush(stdout);
		return 0;
	}
	if (strcmp(mode, "env-check") == 0) {
		for (int i = 2; i < argc; i++) {
			const char *v = getenv(argv[i]);
			printf("%s=%s\\n", argv[i], v ? v : "<unset>");
		}
		fflush(stdout);
		return 0;
	}
	if (strcmp(mode, "read-file") == 0 && argc >= 3) {
		FILE *f = fopen(argv[2], "rb");
		if (!f) {
			fprintf(stderr, "DENIED\\n");
			return 42;
		}
		char b[256];
		size_t n = fread(b, 1, sizeof(b) - 1, f);
		fclose(f);
		b[n] = 0;
		printf("%s", b);
		return 0;
	}
	if (strcmp(mode, "net-check") == 0) {
#ifdef _WIN32
		return 0;
#else
		int s = socket(AF_INET, SOCK_STREAM, 0);
		if (s < 0) {
			fprintf(stderr, "NET_DENIED\\n");
			return 43;
		}
		struct sockaddr_in addr;
		memset(&addr, 0, sizeof(addr));
		addr.sin_family = AF_INET;
		addr.sin_port = htons(1);
		addr.sin_addr.s_addr = htonl(0x7f000001);
		int rc = connect(s, (struct sockaddr *)&addr, sizeof(addr));
		int e = errno;
		close(s);
		if (rc < 0 && (e == EPERM || e == EACCES)) {
			fprintf(stderr, "NET_DENIED\\n");
			return 43;
		}
		return 0;
#endif
	}
	if (strcmp(mode, "dez-confinement") == 0 && argc >= 6) {
#ifdef _WIN32
		return 0;
#else
		const char *owned_file = argv[2];
		const char *append_new = argv[3];
		const char *append_existing = argv[4];
		const char *sym_path = argv[5];
		FILE *f1 = fopen(owned_file, "wb");
		if (!f1) return 51;
		fwrite("ok", 1, 2, f1);
		fclose(f1);

		FILE *f2 = fopen(append_new, "wb");
		if (!f2) return 52;
		fwrite("asset", 1, 5, f2);
		fclose(f2);

		if (remove(append_existing) == 0) return 53;
		if (symlink(owned_file, sym_path) == 0) return 54;
#ifdef __linux__
		int us = socket(AF_UNIX, SOCK_STREAM, 0);
		if (us >= 0) {
			close(us);
			return 55;
		}
		if (errno != EPERM) return 56;
		struct rlimit rl;
		if (getrlimit(RLIMIT_DATA, &rl) != 0 || rl.rlim_cur > (rlim_t)(512ULL * 1024ULL * 1024ULL)) {
			return 57;
		}
#endif
		return 0;
#endif
	}
	return 3;
}
'

fn build_sidecar_test_helper(dir string, name string) !string {
	os.mkdir_all(dir)!
	src_path := os.join_path(dir, 'helper.c')
	os.write_file(src_path, helper_c_src)!
	exe_ext := $if windows { '.exe' } $else { '' }
	out_path := os.join_path(dir, '${name}${exe_ext}')
	cc := $if macos {
		os.find_abs_path_of_executable('clang') or {
			os.find_abs_path_of_executable('gcc') or {
				os.find_abs_path_of_executable('cc') or {
					return error('no C compiler found for sidecar helper')
				}
			}
		}
	} $else {
		os.find_abs_path_of_executable('gcc') or {
			os.find_abs_path_of_executable('clang') or {
				os.find_abs_path_of_executable('cc') or {
					return error('no C compiler found for sidecar helper')
				}
			}
		}
	}
	res := os.exec([cc, '-O2', '-o', out_path, src_path])
	if res.exit_code != 0 {
		return error('failed to compile sidecar helper: ${res.output}')
	}
	return os.real_path(out_path)
}

// Keep all original @medvednikov backwards-compatible unit tests intact:
fn test_unregistered_command_denied() {
	r := Registry{}
	r.run('missing') or {
		assert err.msg().contains('not registered')
		return
	}
	assert false
}

fn test_relative_executable_rejected() {
	mut r := Registry{}
	r.register(Command{
		name:       'test'
		executable: 'relative'
	}) or {
		assert err.msg().contains('absolute')
		return
	}
	assert false
}

fn test_registered_command_cannot_be_replaced() {
	mut r := Registry{}
	cmd := Command{
		name:       'test'
		executable: os.executable()
	}
	r.register(cmd)!
	r.register(cmd) or {
		assert err.msg().contains('duplicate')
		return
	}
	assert false
}

fn test_nul_argument_rejected() {
	mut r := Registry{}
	r.register(Command{
		name:       'test'
		executable: os.executable()
		args:       ['a\0b']
	}) or {
		assert err.msg().contains('argument')
		return
	}
	assert false
}

@[heap]
struct StreamCollector {
mut:
	mu         &sync.Mutex = sync.new_mutex()
	stdout_buf []u8
	stderr_buf []u8
	exits      []int
	errors     []string
}

fn test_external_bin_sha256_dynamic_args_and_env_clear() {
	base := os.join_path(os.temp_dir(), 'vulpi_sidecar_c2_cfg_${os.getpid()}')
	os.rmdir_all(base) or {}
	defer { os.rmdir_all(base) or {} }

	bin_dir := os.join_path(base, 'bin')
	triple := host_target_triple()
	helper := build_sidecar_test_helper(bin_dir, 'dez-tool-${triple}')!
	digest := compute_file_sha256(helper)!

	in_file := os.join_path(base, 'input.mov')
	os.write_file(in_file, 'video-data')!
	out_file := os.join_path(base, 'output.mp4')

	mut gr := capabilities.new_grant_registry()
	gr.grant(capabilities.GrantRequest{
		path:       in_file
		mode:       .read
		webview_id: 'main'
	})!
	gr.grant(capabilities.GrantRequest{
		path:       out_file
		mode:       .write
		webview_id: 'main'
	})!

	// Tampered SHA-256 must fail closed on registration.
	mut bad_reg := Registry{}
	mut sha_failed := false
	bad_reg.register_profile(SidecarProfile{
		name:             'bad-sha'
		external_bin:     'dez-tool'
		external_bin_dir: base
		expected_sha256:  '0'.repeat(64)
	}) or { sha_failed = true }
	assert sha_failed

	mut reg := Registry{}
	reg.register_profile(SidecarProfile{
		name:               'dez-ffmpeg'
		external_bin:       'dez-tool'
		external_bin_dir:   base
		expected_sha256:    digest
		fixed_args:         ['args-dump']
		allow_dynamic_args: true
		arg_rules:          [
			ArgRule{
				name:     'overwrite'
				flag:     '-y'
				kind:     .literal
				required: false
			},
			ArgRule{
				name:          'input'
				flag:          '-i'
				kind:          .path_arg
				grant_mode:    .read
				require_grant: true
				required:      true
			},
			ArgRule{
				name:           'codec'
				flag:           '-c:v'
				kind:           .enum_value
				allowed_values: ['libx264', 'copy']
				required:       false
			},
			ArgRule{
				name:     'preset'
				flag:     '--preset'
				kind:     .regex
				pattern:  r'^[a-z0-9_-]+$'
				required: false
			},
			ArgRule{
				name:              'output'
				kind:              .path_arg
				grant_mode:        .write
				require_grant:     true
				allow_nonexistent: true
				required:          true
			},
		]
		clear_env:          true
		allowed_env:        ['VULPI_ALLOWED_VAR']
		fixed_env:          {
			'VULPI_FIXED_VAR': 'fixed-val'
		}
	})!

	prof := reg.profile('dez-ffmpeg')!
	assert prof.executable == os.real_path(helper)
	validated := validate_dynamic_args(prof, ['-y', '-i', in_file, '-c:v', 'libx264', '--preset=fast-1',
		out_file], ArgValidationOptions{
		grants:    gr
		window_id: 'main'
	})!
	assert validated[0] == 'args-dump'
	assert validated[1] == '-y'
	assert validated[2] == '-i'
	assert validated[4] == '-c:v'
	assert validated[6] == '--preset=fast-1'

	// Unknown flag, disallowed enum, ungranted path, and regex injection must fail closed.
	for bad_args in [
		['-i', in_file, '--unknown-flag', out_file],
		['-i', in_file, '-c:v', 'evilcodec', out_file],
		['-i', in_file, '--preset=bad;rm', out_file],
		['-i', '/etc/passwd', out_file],
	] {
		mut rejected := false
		validate_dynamic_args(prof, bad_args, ArgValidationOptions{
			grants:    gr
			window_id: 'main'
		}) or { rejected = true }
		assert rejected, 'expected dynamic args rejection for ${bad_args}'
	}

	// Verify env_clear() strips ambient secrets while preserving allowed/fixed vars & sanitized PATH.
	old_secret := os.getenv('VULPI_SECRET_TOKEN')
	old_allowed := os.getenv('VULPI_ALLOWED_VAR')
	defer {
		if old_secret == '' {
			os.unsetenv('VULPI_SECRET_TOKEN')
		} else {
			os.setenv('VULPI_SECRET_TOKEN', old_secret, true)
		}
		if old_allowed == '' {
			os.unsetenv('VULPI_ALLOWED_VAR')
		} else {
			os.setenv('VULPI_ALLOWED_VAR', old_allowed, true)
		}
	}
	os.setenv('VULPI_SECRET_TOKEN', 'super-secret-leak', true)
	os.setenv('VULPI_ALLOWED_VAR', 'ok-value', true)

	reg.register_profile(SidecarProfile{
		name:               'env-probe'
		executable:         helper
		fixed_args:         ['env-check']
		allow_dynamic_args: true
		arg_rules:          [
			ArgRule{
				name:       'vars'
				kind:       .regex
				pattern:    r'^[A-Z0-9_]+$'
				repeatable: true
			},
		]
		clear_env:          true
		allowed_env:        ['VULPI_ALLOWED_VAR']
		fixed_env:          {
			'VULPI_FIXED_VAR': 'fixed-ok'
		}
	})!

	mut mgr := new_sidecar_manager(reg)
	col := &StreamCollector{}
	env_id := mgr.spawn_streaming('env-probe', SidecarRunOptions{
		args: ['VULPI_SECRET_TOKEN', 'VULPI_ALLOWED_VAR', 'VULPI_FIXED_VAR']
	}, fn [col] (ev SidecarStreamEvent) {
		mut c := unsafe { col }
		c.mu.lock()
		defer { c.mu.unlock() }
		if ev.kind == .stdout {
			c.stdout_buf << ev.chunk
		}
	})!
	env_res := mgr.wait_run(env_id)!
	assert env_res.exit_code == 0
	env_out := col.stdout_buf.bytestr()
	assert env_out.contains('VULPI_SECRET_TOKEN=<unset>')
	assert env_out.contains('VULPI_ALLOWED_VAR=ok-value')
	assert env_out.contains('VULPI_FIXED_VAR=fixed-ok')

	sep := $if windows { ';' } $else { ':' }
	san := sanitize_path_env(['.', '../rel', bin_dir, bin_dir, '/nonexistent_vulpi_dir'].join(sep),
		[])
	assert san == os.real_path(bin_dir)
}

fn test_streaming_binary_interactive_stdin_cap_tombstone_and_timeout() {
	base := os.join_path(os.temp_dir(), 'vulpi_sidecar_c2_stream_${os.getpid()}')
	os.rmdir_all(base) or {}
	defer { os.rmdir_all(base) or {} }
	helper := build_sidecar_test_helper(base, 'probe')!

	mut reg := Registry{}
	reg.register_profile(SidecarProfile{
		name:       'echo-stdin'
		executable: helper
		fixed_args: ['echo-stdin']
	})!
	reg.register_profile(SidecarProfile{
		name:       'binary-out'
		executable: helper
		fixed_args: ['binary']
	})!
	reg.register_profile(SidecarProfile{
		name:             'flood'
		executable:       helper
		fixed_args:       ['flood']
		max_output_bytes: 1024
	})!
	reg.register_profile(SidecarProfile{
		name:       'sleeper'
		executable: helper
		fixed_args: ['sleep']
	})!

	mut mgr := new_sidecar_manager(reg)
	defer { mgr.shutdown() }

	// 1. Binary non-UTF-8 stdout streaming
	bin_col := &StreamCollector{}
	bin_id := mgr.spawn_streaming('binary-out', SidecarRunOptions{}, fn [bin_col] (ev SidecarStreamEvent) {
		mut c := unsafe { bin_col }
		c.mu.lock()
		defer { c.mu.unlock() }
		if ev.kind == .stdout {
			c.stdout_buf << ev.chunk
		} else if ev.kind == .exit {
			c.exits << ev.exit_code
		}
	})!
	bin_res := mgr.wait_run(bin_id)!
	assert bin_res.exit_code == 0
	assert bin_col.stdout_buf == [u8(0x00), 0x01, 0xfe, 0xff]
	assert bin_col.exits == [0]

	// 2. Interactive stdin + concurrent stdout/stderr + close_stdin EOF
	echo_col := &StreamCollector{}
	mut ch := ipc.new_channel('echo-ch', 32)!
	echo_id := mgr.spawn_streaming('echo-stdin', SidecarRunOptions{
		channel: ch
	}, fn [echo_col] (ev SidecarStreamEvent) {
		mut c := unsafe { echo_col }
		c.mu.lock()
		defer { c.mu.unlock() }
		match ev.kind {
			.stdout { c.stdout_buf << ev.chunk }
			.stderr { c.stderr_buf << ev.chunk }
			.exit { c.exits << ev.exit_code }
			.error { c.errors << ev.code }
		}
	})!
	assert mgr.write_stdin(echo_id, 'hello-'.bytes())! == 6
	assert mgr.write_stdin(echo_id, 'vulpi'.bytes())! == 5
	mgr.close_stdin(echo_id)!
	echo_res := mgr.wait_run(echo_id)!
	assert echo_res.exit_code == 0
	assert echo_col.stdout_buf.bytestr().contains('hello-')
	assert echo_col.stdout_buf.bytestr().contains('vulpi')
	assert echo_col.stderr_buf.bytestr().contains('ERR:')
	assert ch.buffered_frames().len >= 1

	// 3. max_output_bytes cap terminates flood child safely
	flood_col := &StreamCollector{}
	flood_id := mgr.spawn_streaming('flood', SidecarRunOptions{}, fn [flood_col] (ev SidecarStreamEvent) {
		mut c := unsafe { flood_col }
		c.mu.lock()
		defer { c.mu.unlock() }
		match ev.kind {
			.stdout { c.stdout_buf << ev.chunk }
			.stderr { c.stderr_buf << ev.chunk }
			.error { c.errors << ev.code }
			else {}
		}
	})!
	flood_res := mgr.wait_run(flood_id)!
	assert flood_res.output_exceeded
	assert flood_res.bytes_stdout + flood_res.bytes_stderr <= 1024
	assert flood_col.stdout_buf.len + flood_col.stderr_buf.len <= 1024
	assert 'output_limit' in flood_col.errors

	// 4. Pre-spawn tombstone cancellation ring buffer (KEPT_CANCELS = 16)
	assert mgr.cancel_run('pre-cancelled-1')
	mut pre_failed := false
	mgr.spawn_streaming('echo-stdin', SidecarRunOptions{
		run_id: 'pre-cancelled-1'
	}, unsafe { nil }) or { pre_failed = true }
	assert pre_failed
	for i in 0 .. (max_cancel_tombstones + 4) {
		assert mgr.cancel_run('ring-${i}')
	}
	assert mgr.cancel_tombstone_count() == max_cancel_tombstones

	// 5. Active cancellation + tree kill
	sl_id := mgr.spawn_streaming('sleeper', SidecarRunOptions{}, unsafe { nil })!
	time.sleep(50 * time.millisecond)
	assert mgr.active_runs().any(it.run_id == sl_id)
	assert mgr.cancel_run(sl_id)
	sl_res := mgr.wait_run(sl_id)!
	assert sl_res.cancelled
	assert mgr.active_runs().len == 0

	// 6. Timeout deadline tree kill
	to_col := &StreamCollector{}
	to_id := mgr.spawn_streaming('sleeper', SidecarRunOptions{
		timeout_ms: 80
	}, fn [to_col] (ev SidecarStreamEvent) {
		mut c := unsafe { to_col }
		c.mu.lock()
		defer { c.mu.unlock() }
		if ev.kind == .error {
			c.errors << ev.code
		}
	})!
	// 7. shutdown() + cleanup_hook() kills active process trees cleanly (zero orphans)
	mut clean_reg := Registry{}
	clean_reg.register_profile(SidecarProfile{
		name:       'tree-sleeper'
		executable: helper
		fixed_args: ['spawn-grandchild']
	})!
	mut tree_mgr := new_sidecar_manager(clean_reg)
	gc_col := &StreamCollector{}
	_ = tree_mgr.spawn_streaming('tree-sleeper', SidecarRunOptions{}, fn [gc_col] (ev SidecarStreamEvent) {
		mut c := unsafe { gc_col }
		c.mu.lock()
		defer { c.mu.unlock() }
		if ev.kind == .stdout {
			c.stdout_buf << ev.chunk
		}
	})!
	mut gc_pid := 0
	for _ in 0 .. 40 {
		gc_col.mu.lock()
		txt := gc_col.stdout_buf.bytestr().trim_space()
		gc_col.mu.unlock()
		if txt != '' {
			gc_pid = txt.int()
			break
		}
		time.sleep(15 * time.millisecond)
	}
	hook := tree_mgr.cleanup_hook()
	hook()
	assert tree_mgr.active_runs().len == 0
	$if linux || macos {
		if gc_pid > 0 {
			// Verify grandchild in process group was also killed by killpg(SIGKILL)!
			mut alive := true
			for _ in 0 .. 20 {
				if C.kill(i32(gc_pid), 0) != 0 {
					alive = false
					break
				}
				time.sleep(10 * time.millisecond)
			}
			assert !alive
		}
	}
}

fn test_sidecar_mandatory_os_confinement() {
	$if linux || macos {
		base := os.join_path(os.temp_dir(), 'vulpi_sidecar_c2_conf_${os.getpid()}')
		os.rmdir_all(base) or {}
		defer { os.rmdir_all(base) or {} }
		allowed_dir := os.join_path(base, 'allowed')
		forbidden_dir := os.join_path(base, 'forbidden')
		os.mkdir_all(allowed_dir)!
		os.mkdir_all(forbidden_dir)!
		allowed_file := os.join_path(allowed_dir, 'ok.txt')
		forbidden_file := os.join_path(forbidden_dir, 'secret.txt')
		os.write_file(allowed_file, 'allowed-content')!
		os.write_file(forbidden_file, 'secret-content')!

		helper := build_sidecar_test_helper(base, 'confined-probe')!
		caps := confinement.capabilities()
		can_enforce := $if linux {
			caps.landlock_fs && caps.seccomp_bpf
		} $else {
			caps.seatbelt_exec
		}

		mut reg := Registry{}
		reg.register_profile(SidecarProfile{
			name:                  'probe-read'
			executable:            helper
			allow_dynamic_args:    true
			mandatory_confinement: can_enforce
			confinement:           confinement.ConfinementPolicy{
				mandatory:             can_enforce
				read_paths:            [allowed_dir, base]
				write_paths:           []
				allow_network:         false
				deny_raw_sockets:      true
				deny_ptrace:           true
				isolate_process_group: true
				close_inherited_fds:   true
				max_open_files:        64
			}
			arg_rules:             [
				ArgRule{
					name:           'mode'
					kind:           .enum_value
					allowed_values: ['read-file', 'net-check']
				},
				ArgRule{
					name:     'target'
					kind:     .path_arg
					required: false
				},
			]
		})!

		// Re-register with strict read_paths excluding forbidden_dir!
		mut strict_reg := Registry{}
		strict_reg.register_profile(SidecarProfile{
			name:                  'strict-probe'
			executable:            helper
			allow_dynamic_args:    true
			mandatory_confinement: can_enforce
			confinement:           confinement.ConfinementPolicy{
				mandatory:             can_enforce
				read_paths:            [allowed_dir]
				write_paths:           []
				allow_network:         false
				deny_raw_sockets:      true
				deny_ptrace:           true
				isolate_process_group: true
				close_inherited_fds:   true
				max_open_files:        64
			}
			arg_rules:             [
				ArgRule{
					name:           'mode'
					kind:           .enum_value
					allowed_values: ['read-file', 'net-check']
				},
				ArgRule{
					name:     'target'
					kind:     .path_arg
					required: false
				},
			]
		})!

		mut mgr := new_sidecar_manager(strict_reg)
		defer { mgr.shutdown() }

		ok_col := &StreamCollector{}
		ok_id := mgr.spawn_streaming('strict-probe', SidecarRunOptions{
			args: ['read-file', allowed_file]
		}, fn [ok_col] (ev SidecarStreamEvent) {
			mut c := unsafe { ok_col }
			c.mu.lock()
			defer { c.mu.unlock() }
			if ev.kind == .stdout {
				c.stdout_buf << ev.chunk
			} else if ev.kind == .stderr {
				c.stderr_buf << ev.chunk
			}
		})!
		ok_res := mgr.wait_run(ok_id)!
		assert ok_res.exit_code == 0, 'strict-probe stderr=${ok_col.stderr_buf.bytestr()}'
		assert ok_col.stdout_buf.bytestr() == 'allowed-content'

		if can_enforce {
			deny_id := mgr.spawn_streaming('strict-probe', SidecarRunOptions{
				args: ['read-file', forbidden_file]
			}, unsafe { nil })!
			deny_res := mgr.wait_run(deny_id)!
			assert deny_res.exit_code == 42

			net_id := mgr.spawn_streaming('strict-probe', SidecarRunOptions{
				args: ['net-check']
			}, unsafe { nil })!
			net_res := mgr.wait_run(net_id)!
			assert net_res.exit_code == 43
		}

		// Fail-closed: mandatory_confinement with invalid/contradictory policy fails cleanly.
		mut bad_reg := Registry{}
		mut reg_rejected := false
		bad_reg.register_profile(SidecarProfile{
			name:                  'bad-policy'
			executable:            helper
			mandatory_confinement: true
			confinement:           confinement.ConfinementPolicy{
				mandatory:         true
				allow_network:     false
				allowed_tcp_ports: [u16(443)]
			}
		}) or { reg_rejected = true }
		assert reg_rejected

		$if linux {
			if caps.landlock_fs {
				mut missing_reg := Registry{}
				missing_reg.register_profile(SidecarProfile{
					name:                  'missing-landlock-path'
					executable:            helper
					allow_dynamic_args:    true
					mandatory_confinement: true
					confinement:           confinement.ConfinementPolicy{
						mandatory:  true
						read_paths: [os.join_path(base, 'does-not-exist-landlock')]
					}
				})!
				mut miss_mgr := new_sidecar_manager(missing_reg)
				defer { miss_mgr.shutdown() }
				mut pre_exec_failed := false
				miss_mgr.spawn_streaming('missing-landlock-path', SidecarRunOptions{
					args: ['read-file', allowed_file]
				}, unsafe { nil }) or { pre_exec_failed = true }
				assert pre_exec_failed
			}
		}
	}
}

fn test_sidecar_dez_confinement_parity() {
	$if linux || macos {
		// Verify Seatbelt profile generation includes owned, append-create, and symlink denial.
		sb := build_sidecar_seatbelt_profile(confinement.ConfinementPolicy{
			owned_write_paths:   ['/tmp/dez-work']
			append_create_paths: ['/tmp/dez-assets']
			deny_symlinks:       true
			allow_network:       false
		})
		assert sb.contains('(allow file-read* file-write* (subpath "/tmp/dez-work"))')
		assert sb.contains('(allow file-read-data file-write-data (subpath "/tmp/dez-assets"))')
		assert sb.contains('(allow file-write-create (require-all (subpath "/tmp/dez-assets") (vnode-type REGULAR-FILE)))')
		deny_idx := sb.index('(deny file-write-create (vnode-type SYMLINK))') or { -1 }
		app_idx := sb.index('(allow file-write-create (require-all (subpath "/tmp/dez-assets") (vnode-type REGULAR-FILE)))') or {
			-1
		}
		assert deny_idx > app_idx && app_idx > 0
		assert !sb.contains('/bin/bash')
		sb_sh := build_sidecar_seatbelt_profile(confinement.ConfinementPolicy{
			exec_paths: ['/bin/sh']
		})
		assert sb_sh.contains('process-exec file-read*') && sb_sh.contains('/bin/bash')
		sb_bin := build_sidecar_seatbelt_profile(confinement.ConfinementPolicy{
			exec_paths: ['/usr/local/bin/dez-deno']
		})
		assert !sb_bin.contains('/bin/bash')

		caps := confinement.capabilities()
		can_enforce := $if linux {
			caps.landlock_fs && caps.seccomp_bpf
		} $else {
			caps.seatbelt_exec
		}
		if !can_enforce {
			return
		}

		base := os.join_path(os.temp_dir(), 'vulpi_sidecar_dez_parity_${os.getpid()}')
		os.rmdir_all(base) or {}
		defer { os.rmdir_all(base) or {} }
		owned_dir := os.join_path(base, 'work')
		assets_dir := os.join_path(base, 'assets')
		os.mkdir_all(owned_dir)!
		os.mkdir_all(assets_dir)!

		owned_file := os.join_path(owned_dir, 'out.txt')
		append_new := os.join_path(assets_dir, 'new_asset.txt')
		append_existing := os.join_path(assets_dir, 'existing_asset.txt')
		sym_path := os.join_path(owned_dir, 'bad_sym')
		os.write_file(append_existing, 'keep')!

		helper := build_sidecar_test_helper(base, 'dez-probe')!

		mut reg := Registry{}
		reg.register_profile(SidecarProfile{
			name:                  'dez-parity'
			executable:            helper
			fixed_args:            ['dez-confinement', owned_file, append_new, append_existing,
				sym_path]
			mandatory_confinement: true
			confinement:           confinement.ConfinementPolicy{
				mandatory:             true
				owned_write_paths:     [owned_dir]
				append_create_paths:   [assets_dir]
				deny_symlinks:         true
				strict_seccomp:        true
				allow_network:         false
				deny_raw_sockets:      true
				deny_ptrace:           true
				isolate_process_group: true
				close_inherited_fds:   true
				max_data_bytes:        512 * 1024 * 1024
			}
		})!

		mut mgr := new_sidecar_manager(reg)
		defer { mgr.shutdown() }
		rid := mgr.spawn_streaming('dez-parity', SidecarRunOptions{}, unsafe { nil })!
		res := mgr.wait_run(rid)!
		assert res.exit_code == 0, 'dez-parity helper failed with exit_code=${res.exit_code}'
		assert os.read_file(owned_file)! == 'ok'
		assert os.read_file(append_new)! == 'asset'
		assert os.is_file(append_existing)
	}
}

fn test_sidecar_per_run_confinement_env_override_and_stdin_eof() {
	$if linux || macos {
		caps := confinement.capabilities()
		can_enforce := $if linux {
			caps.landlock_fs && caps.seccomp_bpf
		} $else {
			caps.seatbelt_exec
		}
		if !can_enforce {
			return
		}

		base := os.join_path(os.temp_dir(), 'vulpi_sidecar_override_${os.getpid()}')
		os.rmdir_all(base) or {}
		defer { os.rmdir_all(base) or {} }
		run1_dir := os.join_path(base, 'work-1')
		assets_dir := os.join_path(base, 'assets')
		os.mkdir_all(run1_dir)!
		os.mkdir_all(assets_dir)!

		helper := build_sidecar_test_helper(base, 'override-probe')!

		mut reg := Registry{}
		reg.register_profile(SidecarProfile{
			name:                  'dynamic-tool'
			executable:            helper
			allow_dynamic_args:    true
			clear_env:             true
			fixed_env:             {
				'DEZ_TOOL': 'base'
			}
			arg_rules:             [
				ArgRule{
					kind:           .enum_value
					allowed_values: ['dez-confinement', 'env-check', 'echo-stdin', 'spawn-grandchild']
					required:       true
				},
				ArgRule{
					kind:       .regex
					pattern:    r'^.+$'
					required:   false
					repeatable: true
					max_repeat: 8
				},
			]
			mandatory_confinement: true
			confinement:           confinement.ConfinementPolicy{
				mandatory:             true
				deny_symlinks:         true
				strict_seccomp:        true
				allow_network:         false
				deny_raw_sockets:      true
				deny_ptrace:           true
				isolate_process_group: true
				close_inherited_fds:   true
			}
		})!

		mut mgr := new_sidecar_manager(reg)
		defer { mgr.shutdown() }

		// 1. Per-run confinement_override cannot weaken mandatory or allow_network.
		mut weak_failed := false
		mgr.spawn_streaming('dynamic-tool', SidecarRunOptions{
			args:                 ['env-check', 'DEZ_TOOL']
			confinement_override: confinement.ConfinementPolicy{
				mandatory: false
			}
		}, unsafe { nil }) or { weak_failed = true }
		assert weak_failed

		mut net_failed := false
		mgr.spawn_streaming('dynamic-tool', SidecarRunOptions{
			args:                 ['env-check', 'DEZ_TOOL']
			confinement_override: confinement.ConfinementPolicy{
				mandatory:     true
				allow_network: true
			}
		}, unsafe { nil }) or { net_failed = true }
		assert net_failed

		mut preload_failed := false
		mgr.spawn_streaming('dynamic-tool', SidecarRunOptions{
			args:         ['env-check', 'DEZ_TOOL']
			env_override: {
				'LD_PRELOAD': '/tmp/evil.so'
			}
		}, unsafe { nil }) or { preload_failed = true }
		assert preload_failed

		// 2. Dynamic confinement_override enforces Landlock + Seccomp + RLIMIT_DATA.
		owned_file := os.join_path(run1_dir, 'out.txt')
		append_new := os.join_path(assets_dir, 'new_asset.txt')
		append_existing := os.join_path(assets_dir, 'keep.txt')
		sym_path := os.join_path(run1_dir, 'bad_sym')
		os.write_file(append_existing, 'keep')!

		ov_policy := confinement.ConfinementPolicy{
			mandatory:             true
			owned_write_paths:     [run1_dir]
			append_create_paths:   [assets_dir]
			deny_symlinks:         true
			strict_seccomp:        true
			allow_network:         false
			deny_raw_sockets:      true
			deny_ptrace:           true
			isolate_process_group: true
			close_inherited_fds:   true
			max_data_bytes:        512 * 1024 * 1024
		}
		r1 := mgr.spawn_streaming('dynamic-tool', SidecarRunOptions{
			args:                 ['dez-confinement', owned_file, append_new, append_existing,
				sym_path]
			confinement_override: ov_policy
			close_stdin_on_spawn: true
		}, unsafe { nil })!
		res1 := mgr.wait_run(r1)!
		assert res1.exit_code == 0, 'confinement_override helper failed with exit_code=${res1.exit_code}'
		assert os.read_file(owned_file)! == 'ok'
		assert os.read_file(append_new)! == 'asset'
		assert os.is_file(append_existing)

		// 3. env_override merges dynamic DENO_DIR/FONTCONFIG_FILE/DEZ_WORK_DIR/TZ onto fixed_env.
		collector := &StreamCollector{}
		r2 := mgr.spawn_streaming('dynamic-tool', SidecarRunOptions{
			args:                 ['env-check', 'DEZ_TOOL', 'DENO_DIR', 'FONTCONFIG_FILE',
				'DEZ_WORK_DIR', 'TZ']
			env_override:         {
				'DENO_DIR':        '/tmp/deno-1'
				'FONTCONFIG_FILE': '/tmp/fonts.conf'
				'DEZ_WORK_DIR':    run1_dir
				'TZ':              'UTC'
			}
			confinement_override: ov_policy
			close_stdin_on_spawn: true
		}, fn [collector] (ev SidecarStreamEvent) {
			if ev.kind == .stdout {
				mut c := unsafe { collector }
				c.mu.lock()
				defer { c.mu.unlock() }
				c.stdout_buf << ev.chunk
			}
		})!
		res2 := mgr.wait_run(r2)!
		assert res2.exit_code == 0
		out2 := collector.stdout_buf.bytestr()
		assert out2.contains('DEZ_TOOL=base')
		assert out2.contains('DENO_DIR=/tmp/deno-1')
		assert out2.contains('FONTCONFIG_FILE=/tmp/fonts.conf')
		assert out2.contains('DEZ_WORK_DIR=${run1_dir}')
		assert out2.contains('TZ=UTC')

		// 4. close_stdin_on_spawn delivers immediate EOF to stdin-reading process.
		r3 := mgr.spawn_streaming('dynamic-tool', SidecarRunOptions{
			args:                 ['echo-stdin']
			confinement_override: ov_policy
			close_stdin_on_spawn: true
		}, unsafe { nil })!
		res3 := mgr.wait_run(r3)!
		assert res3.exit_code == 0

		// 5. Process-group cancel_run kills child and grandchild cleanly under confinement_override.
		gc_col := &StreamCollector{}
		r4 := mgr.spawn_streaming('dynamic-tool', SidecarRunOptions{
			args:                 ['spawn-grandchild']
			confinement_override: ov_policy
			close_stdin_on_spawn: true
		}, fn [gc_col] (ev SidecarStreamEvent) {
			if ev.kind == .stdout {
				mut c := unsafe { gc_col }
				c.mu.lock()
				defer { c.mu.unlock() }
				c.stdout_buf << ev.chunk
			}
		})!
		mut gc_pid := 0
		for _ in 0 .. 100 {
			mut c := unsafe { gc_col }
			c.mu.lock()
			line := c.stdout_buf.bytestr().trim_space()
			c.mu.unlock()
			if line != '' {
				gc_pid = line.int()
				if gc_pid > 0 {
					break
				}
			}
			time.sleep(20 * time.millisecond)
		}
		assert gc_pid > 0
		assert mgr.cancel_run(r4)
		res4 := mgr.wait_run(r4)!
		assert res4.cancelled
		time.sleep(50 * time.millisecond)
		assert C.kill(i32(gc_pid), 0) != 0
	}
}

fn test_streaming_max_output_exact_boundary_does_not_leak_extra_chunk() {
	base := os.join_path(os.temp_dir(), 'vulpi_sidecar_exact_cap_${os.getpid()}')
	os.rmdir_all(base) or {}
	defer { os.rmdir_all(base) or {} }
	helper := build_sidecar_test_helper(base, 'exactcap')!

	mut reg := Registry{}
	reg.register_profile(SidecarProfile{
		name:             'flood-exact'
		executable:       helper
		fixed_args:       ['flood-exact']
		max_output_bytes: u64(stream_read_chunk_bytes)
	})!

	mut mgr := new_sidecar_manager(reg)
	defer { mgr.shutdown() }

	col := &StreamCollector{}
	mut ch := ipc.new_channel('exact-cap-ch', 64)!
	run_id := mgr.spawn_streaming('flood-exact', SidecarRunOptions{
		channel: ch
	}, fn [col] (ev SidecarStreamEvent) {
		mut c := unsafe { col }
		c.mu.lock()
		defer { c.mu.unlock() }
		match ev.kind {
			.stdout { c.stdout_buf << ev.chunk }
			.stderr { c.stderr_buf << ev.chunk }
			.error { c.errors << ev.code }
			else {}
		}
	})!
	res := mgr.wait_run(run_id)!
	assert res.output_exceeded
	assert res.bytes_stdout + res.bytes_stderr == u64(stream_read_chunk_bytes)
	assert col.stdout_buf.len + col.stderr_buf.len == stream_read_chunk_bytes
	mut total_channel_bytes := 0
	for frame in ch.buffered_frames() {
		total_channel_bytes += frame.payload.len
	}
	assert total_channel_bytes == stream_read_chunk_bytes
	assert 'output_limit' in col.errors
}

fn test_resolve_bundled_binary_from() {
	root := os.join_path(os.temp_dir(), 'vulpi_sidecar_bundled_bin_${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	exe_ext := $if windows { '.exe' } $else { '' }
	triple := host_target_triple()

	// 1. Canonical stripped binary next to main executable (macOS Contents/MacOS, Linux usr/bin, Windows root)
	bin_dir := os.join_path(root, 'usr', 'bin')
	os.mkdir_all(bin_dir)!
	app_exe := os.join_path(bin_dir, 'dez${exe_ext}')
	ffmpeg_bin := os.join_path(bin_dir, 'ffmpeg${exe_ext}')
	os.write_file(app_exe, 'app')!
	os.write_file(ffmpeg_bin, 'ffmpeg')!
	found := resolve_bundled_binary_from(app_exe, 'ffmpeg', '')!
	assert found == os.real_path(ffmpeg_bin)

	// 2. Target-triple-suffixed binary in dev mode
	ffprobe_bin := os.join_path(bin_dir, 'ffprobe-${triple}${exe_ext}')
	os.write_file(ffprobe_bin, 'ffprobe')!
	found_triple := resolve_bundled_binary_from(app_exe, 'ffprobe', '')!
	assert found_triple == os.real_path(ffprobe_bin)

	// 3. Binary inside resources dir
	res_dir := os.join_path(root, 'usr', 'lib', 'dez', 'resources')
	os.mkdir_all(res_dir)!
	deno_bin := os.join_path(res_dir, 'deno${exe_ext}')
	os.write_file(deno_bin, 'deno')!
	found_res := resolve_bundled_binary_from(app_exe, 'deno', '')!
	assert found_res == os.real_path(deno_bin)

	// 4. Never falls back to ambient $PATH (even for `sh`/`cmd`)
	mut missing := false
	resolve_bundled_binary_from(app_exe, 'sh', '') or { missing = true }
	assert missing

	// 5. Rejects traversal / absolute / empty names
	for bad in ['', '../ffmpeg', '/usr/bin/sh', 'a\x00b'] {
		mut denied := false
		resolve_bundled_binary_from(app_exe, bad, '') or { denied = true }
		assert denied, 'expected denial for "${bad}"'
	}
}
