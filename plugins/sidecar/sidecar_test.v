module sidecar

import encoding.utf8
import os
import sync
import time
import vulpi.capabilities
import vulpi.ipc
import vulpi.plugins.confinement

$if linux || macos {
	fn C.signal(sig i32, handler voidptr) voidptr
	fn C.pipe(pipefd &i32) i32
}

$if linux {
	fn C.pthread_sigmask(how i32, set &C.sigset_t, oldset &C.sigset_t) i32
}

const helper_c_src = '
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <windows.h>
#include <io.h>
#include <fcntl.h>
#else
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <signal.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/utsname.h>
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
	if (strcmp(mode, "spawn-bg-exit") == 0 && argc >= 3) {
#ifdef _WIN32
		return 0;
#else
		pid_t gc = fork();
		if (gc == 0) {
			close(STDIN_FILENO);
			close(STDOUT_FILENO);
			close(STDERR_FILENO);
			for (int i = 0; i < 300; i++) usleep(100000);
			_exit(0);
		}
		FILE *pf = fopen(argv[2], "wb");
		if (pf) {
			fprintf(pf, "%d", (int)gc);
			fclose(pf);
		}
		return 0;
#endif
	}
	if (strcmp(mode, "hold-pipes-exit") == 0 && argc >= 3) {
#ifdef _WIN32
		return 0;
#else
		pid_t gc = fork();
		if (gc == 0) {
			for (int i = 0; i < 40; i++) usleep(100000);
			_exit(0);
		}
		FILE *pf = fopen(argv[2], "wb");
		if (pf) {
			fprintf(pf, "%d", (int)gc);
			fclose(pf);
		}
		return 0;
#endif
	}
	if (strcmp(mode, "close-stdin") == 0) {
		fclose(stdin);
#ifdef _WIN32
		Sleep(150);
#else
		usleep(150000);
#endif
		return 0;
	}
	if (strcmp(mode, "sig-check") == 0) {
#ifdef _WIN32
		return 0;
#else
		sigset_t cur;
		sigemptyset(&cur);
		sigprocmask(SIG_SETMASK, NULL, &cur);
		int usr1_blocked = sigismember(&cur, SIGUSR1);
		struct sigaction sa;
		sigaction(SIGPIPE, NULL, &sa);
		int pipe_dfl = (sa.sa_handler == SIG_DFL) ? 1 : 0;
		printf("usr1_blocked=%d pipe_dfl=%d\\n", usr1_blocked, pipe_dfl);
		fflush(stdout);
		return 0;
#endif
	}
	if (strcmp(mode, "sys-runtime-check") == 0) {
#ifdef __linux__
		DIR *d = opendir("/usr/lib");
		if (d != NULL) {
			closedir(d);
			return 61;
		}
		int dn = open("/dev/null", O_RDWR);
		if (dn < 0) return 62;
		close(dn);
		int du = open("/dev/urandom", O_RDONLY);
		if (du < 0) return 63;
		close(du);
		int dz = open("/dev/zero", O_RDONLY);
		if (dz >= 0) {
			close(dz);
			return 64;
		}
		int smc = socket(43 /* AF_SMC */, SOCK_STREAM, 0);
		if (smc >= 0) {
			close(smc);
			return 65;
		}
#endif
		return 0;
	}
	if (strcmp(mode, "unix-socket-check") == 0) {
#ifdef __linux__
		int ufd = socket(AF_UNIX, SOCK_STREAM, 0);
		if (ufd >= 0) {
			close(ufd);
			return 66;
		}
#endif
		return 0;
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
	if (strcmp(mode, "life4-sig-check") == 0) {
#ifdef _WIN32
		return 0;
#else
		struct sigaction sa_int, sa_term;
		sigaction(SIGINT, NULL, &sa_int);
		sigaction(SIGTERM, NULL, &sa_term);
		int int_dfl = (sa_int.sa_handler == SIG_DFL) ? 1 : 0;
		int term_dfl = (sa_term.sa_handler == SIG_DFL) ? 1 : 0;
		printf("int_dfl=%d term_dfl=%d\\n", int_dfl, term_dfl);
		fflush(stdout);
		if (!int_dfl || !term_dfl) {
			return 71;
		}
		if (argc >= 3 && strcmp(argv[2], "once") == 0) {
			return 0;
		}
		for (int i = 0; i < 300; i++) {
			usleep(50000);
		}
		return 0;
#endif
	}
	if (strcmp(mode, "fd-leak-check") == 0 && argc >= 3) {
#ifdef _WIN32
		return 0;
#else
		int leak_fd = atoi(argv[2]);
		if (leak_fd < 3) return 72;
		if (fcntl(leak_fd, F_GETFD) != -1) {
			return 73;
		}
		return 0;
#endif
	}
	if (strcmp(mode, "conf4-uname") == 0) {
#ifdef __linux__
		struct utsname u;
		if (uname(&u) == 0) {
			return 74;
		}
		if (errno != ENOSYS) {
			return 75;
		}
#endif
		return 0;
	}
	if (strcmp(mode, "utf8-split") == 0) {
		const unsigned char p1[] = { 0x41, 0xE2 }; /* "A" + start of euro */
		const unsigned char p2[] = { 0x82, 0xAC, 0xF0, 0x9F }; /* rest of euro + start of emoji */
		const unsigned char p3[] = { 0x98, 0x80, 0xE6 }; /* rest of emoji + start of kanji */
		const unsigned char p4[] = { 0x97, 0xA5, 0x5A }; /* rest of kanji + "Z" */
		const unsigned char bad_tail[] = { 0x45, 0xF0, 0x9F }; /* "E" + truncated emoji */
		fwrite(p1, 1, sizeof(p1), stdout);
		fflush(stdout);
#ifdef _WIN32
		Sleep(15);
#else
		usleep(15000);
#endif
		fwrite(p2, 1, sizeof(p2), stdout);
		fflush(stdout);
#ifdef _WIN32
		Sleep(15);
#else
		usleep(15000);
#endif
		fwrite(p3, 1, sizeof(p3), stdout);
		fflush(stdout);
#ifdef _WIN32
		Sleep(15);
#else
		usleep(15000);
#endif
		fwrite(p4, 1, sizeof(p4), stdout);
		fflush(stdout);
		fwrite(bad_tail, 1, sizeof(bad_tail), stderr);
		fflush(stderr);
		return 0;
	}
	if (strcmp(mode, "arg-len-check") == 0 && argc >= 3) {
		size_t n = strlen(argv[2]);
		size_t nl = 0;
		for (size_t i = 0; i < n; i++) {
			if (argv[2][i] == 10) nl++;
		}
		printf("len=%zu nl=%zu\\n", n, nl);
		fflush(stdout);
		return 0;
	}
	if (strcmp(mode, "write-loop") == 0 && argc >= 3) {
		const char *path = argv[2];
		char blk[2048];
		memset(blk, 88, sizeof(blk));
		for (int i = 0; i < 400; i++) {
			FILE *f = fopen(path, "ab");
			if (f) {
				fwrite("W", 1, 1, f);
				fclose(f);
			}
			fwrite(blk, 1, sizeof(blk), stdout);
			fflush(stdout);
#ifdef _WIN32
			Sleep(5);
#else
			usleep(5000);
#endif
		}
		return 0;
	}
	if (strcmp(mode, "quick-echo") == 0) {
		printf("QUICK_OK\\n");
		fflush(stdout);
		return 0;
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

fn test_conf_4_through_14_sidecar_lifecycle_and_hardening() {
	$if linux || macos {
		base := os.join_path(os.temp_dir(), 'vulpi_sidecar_conf_gaps_${os.getpid()}')
		os.rmdir_all(base) or {}
		defer { os.rmdir_all(base) or {} }
		os.mkdir_all(base)!
		allowed_dir := os.join_path(base, 'allowed')
		forbidden_dir := os.join_path(base, 'forbidden')
		os.mkdir_all(allowed_dir)!
		os.mkdir_all(forbidden_dir)!
		os.write_file(os.join_path(forbidden_dir, 'secret.txt'), 'secret')!

		helper := build_sidecar_test_helper(base, 'gap-probe')!
		caps := confinement.capabilities()
		can_enforce := $if linux {
			caps.landlock_fs && caps.seccomp_bpf
		} $else {
			caps.seatbelt_exec
		}

		// CONF-13: Seatbelt profile omits broad /Library /usr/bin /bin /private/etc and unconditional env exec.
		sb := build_sidecar_seatbelt_profile(confinement.ConfinementPolicy{
			write_paths: [allowed_dir]
		})
		assert !sb.contains('(allow process-exec (literal "/usr/bin/env"))')
		assert !sb.contains('(subpath "/Library")')
		assert !sb.contains('(subpath "/usr/bin")')
		assert sb.contains('(allow file-read* file-write* (literal "/dev/null"))')

		mut reg := Registry{}
		reg.register_profile(SidecarProfile{
			name:               'gap-tool'
			executable:         helper
			allow_dynamic_args: true
			arg_rules:          [
				ArgRule{
					kind:           .enum_value
					allowed_values: ['spawn-bg-exit', 'hold-pipes-exit', 'close-stdin', 'sleep',
						'sig-check', 'sys-runtime-check', 'read-file']
					required:       true
				},
				ArgRule{
					kind:       .regex
					pattern:    r'^.+$'
					required:   false
					repeatable: true
					max_repeat: 4
				},
			]
		})!

		mut mgr := new_sidecar_manager(reg)
		defer { mgr.shutdown() }

		// CONF-4: Child resets blocked signal mask and SIGPIPE disposition.
		$if linux {
			mut block_set := C.sigset_t{}
			mut old_set := C.sigset_t{}
			C.sigemptyset(&block_set)
			assert C.sigaddset(&block_set, C.SIGUSR1) == 0
			assert C.pthread_sigmask(C.SIG_BLOCK, &block_set, &old_set) == 0
			defer {
				C.pthread_sigmask(C.SIG_SETMASK, &old_set, unsafe { nil })
			}
			sig_col := &StreamCollector{}
			sig_id := mgr.spawn_streaming('gap-tool', SidecarRunOptions{
				args: ['sig-check']
			}, fn [sig_col] (ev SidecarStreamEvent) {
				if ev.kind == .stdout {
					mut c := unsafe { sig_col }
					c.mu.lock()
					defer { c.mu.unlock() }
					c.stdout_buf << ev.chunk
				}
			})!
			sig_res := mgr.wait_run(sig_id)!
			assert sig_res.exit_code == 0
			assert sig_col.stdout_buf.bytestr().contains('usr1_blocked=0 pipe_dfl=1')
		}

		// CONF-5: kill_pgid_on_exit (default true) kills detached grandchild after normal exit.
		bg_pid_file := os.join_path(allowed_dir, 'bg.pid')
		bg_id := mgr.spawn_streaming('gap-tool', SidecarRunOptions{
			args: ['spawn-bg-exit', bg_pid_file]
		}, unsafe { nil })!
		bg_res := mgr.wait_run(bg_id)!
		assert bg_res.exit_code == 0
		bg_pid := os.read_file(bg_pid_file)!.trim_space().int()
		assert bg_pid > 0
		mut bg_dead := false
		for _ in 0 .. 30 {
			if C.kill(i32(bg_pid), 0) != 0 {
				bg_dead = true
				break
			}
			time.sleep(15 * time.millisecond)
		}
		assert bg_dead, 'background grandchild ${bg_pid} survived normal exit'

		// CONF-6: timeout_ms covers pipe wait when grandchild holds stdout/stderr after child exits.
		hp_pid_file := os.join_path(allowed_dir, 'hp.pid')
		t0 := time.now()
		hp_id := mgr.spawn_streaming('gap-tool', SidecarRunOptions{
			args:       ['hold-pipes-exit', hp_pid_file]
			timeout_ms: 200
		}, unsafe { nil })!
		hp_res := mgr.wait_run(hp_id)!
		elapsed_ms := (time.now() - t0).milliseconds()
		assert hp_res.timed_out
		assert elapsed_ms < 2000, 'hold-pipes exceeded timeout: ${elapsed_ms}ms'
		hp_pid := os.read_file(hp_pid_file)!.trim_space().int()
		if hp_pid > 0 {
			mut hp_dead := false
			for _ in 0 .. 30 {
				if C.kill(i32(hp_pid), 0) != 0 {
					hp_dead = true
					break
				}
				time.sleep(10 * time.millisecond)
			}
			assert hp_dead, 'hold-pipes grandchild ${hp_pid} survived timeout kill'
		}

		// CONF-7: Writing to closed stdin returns clean error instead of killing host with SIGPIPE.
		cs_id := mgr.spawn_streaming('gap-tool', SidecarRunOptions{
			args: ['close-stdin']
		}, unsafe { nil })!
		time.sleep(40 * time.millisecond)
		mut write_failed := false
		for _ in 0 .. 10 {
			mgr.write_stdin(cs_id, 'hello\n'.bytes()) or {
				write_failed = true
				break
			}
			time.sleep(20 * time.millisecond)
		}
		assert write_failed
		_ = mgr.wait_run(cs_id)!

		// CONF-8: cancel_run does not deadlock behind a blocked stdin write.
		sl_id := mgr.spawn_streaming('gap-tool', SidecarRunOptions{
			args: ['sleep']
		}, unsafe { nil })!
		write_done := chan bool{cap: 1}
		spawn fn (mut m SidecarManager, id string, done chan bool) {
			defer { done <- true }
			big := []u8{len: 262144, init: u8(`A`)}
			for _ in 0 .. 4 {
				m.write_stdin(id, big) or { break }
			}
		}(mut mgr, sl_id, write_done)
		time.sleep(30 * time.millisecond)
		ct0 := time.now()
		assert mgr.cancel_run(sl_id)
		cancel_ms := (time.now() - ct0).milliseconds()
		assert cancel_ms < 500, 'cancel_run blocked behind write_stdin for ${cancel_ms}ms'
		_ = <-write_done
		sl_res := mgr.wait_run(sl_id)!
		assert sl_res.cancelled

		// CONF-9 & CONF-10: Linux Landlock mandatory path error, non-mandatory partial rule enforcement, and device/lib rights.
		$if linux {
			if can_enforce {
				missing_path := os.join_path(base, 'does-not-exist-landlock-rule')
				mut m_err := ''
				mgr.spawn_streaming('gap-tool', SidecarRunOptions{
					args:                 ['sys-runtime-check']
					confinement_override: confinement.ConfinementPolicy{
						mandatory:  true
						read_paths: [missing_path]
					}
				}, unsafe { nil }) or { m_err = err.msg() }
				assert m_err.contains(missing_path), 'mandatory error omitted path: ${m_err}'

				// Non-mandatory missing rule skips only that rule and still confines valid paths.
				nm_id := mgr.spawn_streaming('gap-tool', SidecarRunOptions{
					args:                 ['read-file', os.join_path(forbidden_dir, 'secret.txt')]
					confinement_override: confinement.ConfinementPolicy{
						mandatory:  false
						read_paths: [missing_path, allowed_dir]
					}
				}, unsafe { nil })!
				nm_res := mgr.wait_run(nm_id)!
				assert nm_res.exit_code == 42

				// CONF-10: /usr/lib opendir denied, /dev/null RW allowed, /dev/urandom RO allowed, /dev/zero denied, AF_SMC denied.
				sr_id := mgr.spawn_streaming('gap-tool', SidecarRunOptions{
					args:                 ['sys-runtime-check']
					confinement_override: confinement.ConfinementPolicy{
						mandatory:      true
						read_paths:     [allowed_dir]
						strict_seccomp: true
					}
				}, unsafe { nil })!
				sr_res := mgr.wait_run(sr_id)!
				assert sr_res.exit_code == 0, 'sys-runtime-check failed with exit_code=${sr_res.exit_code}'
			}
		}

		// CONF-11: shutdown_with_timeout completes cleanly within deadline.
		_ = mgr.spawn_streaming('gap-tool', SidecarRunOptions{
			args: ['sleep']
		}, unsafe { nil })!
		mgr.shutdown_with_timeout(1500)!
		assert mgr.active_runs().len == 0

		// Shard 2 #2: confinement_override rejects weakening deny_unix_sockets, isolate_ipc, or allow_read_dir_on_lib,
		// and deny_unix_sockets alone triggers seccomp enforcement on Linux.
		mut hard_reg := Registry{}
		hard_reg.register_profile(SidecarProfile{
			name:        'hard-unix'
			executable:  helper
			fixed_args:  ['sig-check']
			confinement: confinement.ConfinementPolicy{
				deny_unix_sockets:     true
				isolate_ipc:           true
				allow_read_dir_on_lib: false
				allow_network:         true
			}
		})!
		mut hard_mgr := new_sidecar_manager(hard_reg)
		defer { hard_mgr.shutdown() }

		mut weaken_unix := false
		hard_mgr.spawn_streaming('hard-unix', SidecarRunOptions{
			confinement_override: confinement.ConfinementPolicy{
				deny_unix_sockets: false
				isolate_ipc:       true
				allow_network:     true
			}
		}, unsafe { nil }) or { weaken_unix = true }
		assert weaken_unix, 'confinement_override must reject clearing deny_unix_sockets'

		mut weaken_ipc := false
		hard_mgr.spawn_streaming('hard-unix', SidecarRunOptions{
			confinement_override: confinement.ConfinementPolicy{
				deny_unix_sockets: true
				isolate_ipc:       false
				allow_network:     true
			}
		}, unsafe { nil }) or { weaken_ipc = true }
		assert weaken_ipc, 'confinement_override must reject clearing isolate_ipc'

		mut weaken_libdir := false
		hard_mgr.spawn_streaming('hard-unix', SidecarRunOptions{
			confinement_override: confinement.ConfinementPolicy{
				deny_unix_sockets:     true
				isolate_ipc:           true
				allow_read_dir_on_lib: true
				allow_network:         true
			}
		}, unsafe { nil }) or { weaken_libdir = true }
		assert weaken_libdir, 'confinement_override must reject enabling allow_read_dir_on_lib'

		$if linux {
			if can_enforce {
				// With deny_unix_sockets: true (and mandatory=false, strict_seccomp=false, allow_network=true),
				// seccomp must still be enabled and block socket(AF_UNIX, SOCK_STREAM, 0) inside child.
				mut unix_reg := Registry{}
				unix_reg.register_profile(SidecarProfile{
					name:        'unix-deny-check'
					executable:  helper
					fixed_args:  ['unix-socket-check']
					confinement: confinement.ConfinementPolicy{
						deny_unix_sockets: true
						allow_network:     true
					}
				})!
				mut unix_mgr := new_sidecar_manager(unix_reg)
				defer { unix_mgr.shutdown() }
				u_id := unix_mgr.spawn_streaming('unix-deny-check', SidecarRunOptions{}, unsafe { nil })!
				u_res := unix_mgr.wait_run(u_id)!
				assert u_res.exit_code == 0, 'deny_unix_sockets did not block AF_UNIX (exit_code=${u_res.exit_code})'
			}
		}
	}
}

fn test_life4_resets_sigint_sigterm_to_dfl() {
	$if linux || macos {
		base := os.join_path(os.temp_dir(), 'vulpi_sidecar_life4_${os.getpid()}')
		os.rmdir_all(base) or {}
		defer { os.rmdir_all(base) or {} }
		helper := build_sidecar_test_helper(base, 'life4-probe')!

		// Simulate macOS webview shim setting SIGINT and SIGTERM to SIG_IGN process-wide.
		prev_int := C.signal(i32(C.SIGINT), voidptr(1))
		prev_term := C.signal(i32(C.SIGTERM), voidptr(1))
		defer {
			C.signal(i32(C.SIGINT), prev_int)
			C.signal(i32(C.SIGTERM), prev_term)
		}

		// 1. Registry.run resets SIGINT/SIGTERM to SIG_DFL.
		mut sync_reg := Registry{}
		sync_reg.register(Command{
			name:       'life4-once'
			executable: helper
			args:       ['life4-sig-check', 'once']
		})!
		assert sync_reg.run('life4-once')! == 0

		// 2. SidecarManager.spawn_streaming resets SIGINT/SIGTERM to SIG_DFL so SIGTERM kills the child.
		mut reg := Registry{}
		reg.register_profile(SidecarProfile{
			name:       'life4-wait'
			executable: helper
			fixed_args: ['life4-sig-check']
		})!
		mut mgr := new_sidecar_manager(reg)
		defer { mgr.shutdown() }

		col := &StreamCollector{}
		rid := mgr.spawn_streaming('life4-wait', SidecarRunOptions{}, fn [col] (ev SidecarStreamEvent) {
			if ev.kind == .stdout {
				mut c := unsafe { col }
				c.mu.lock()
				defer { c.mu.unlock() }
				c.stdout_buf << ev.chunk
			}
		})!
		mut ready := false
		for _ in 0 .. 100 {
			col.mu.lock()
			txt := col.stdout_buf.bytestr()
			col.mu.unlock()
			if txt.contains('int_dfl=1 term_dfl=1') {
				ready = true
				break
			}
			time.sleep(10 * time.millisecond)
		}
		assert ready, 'child did not report SIG_DFL for SIGINT/SIGTERM'
		runs := mgr.active_runs()
		assert runs.len == 1
		assert C.kill(i32(runs[0].pid), i32(C.SIGTERM)) == 0
		res := mgr.wait_run(rid)!
		assert res.signal == C.SIGTERM
		assert res.end_reason == .exited
	}
}

fn test_sidecar_v4_cloexec_conf1_conf4_conf6() {
	// CONF-6: Sidecar Seatbelt args support custom_seatbelt_profile + -D KEY=VAL params.
	$if linux || macos {
		custom_sb := '(version 1)\n(allow default)\n(deny file-write* (subpath (param "WORK_DIR")))'
		sb_args := build_sidecar_sandbox_exec_args(confinement.ConfinementPolicy{
			custom_seatbelt_profile: custom_sb
			seatbelt_params:         {
				'WORK_DIR': '/tmp/work'
				'BIN_DIR':  '/tmp/bin'
			}
		}, '/tmp/tool', ['--ok'])
		assert sb_args == [
			'/usr/bin/sandbox-exec',
			'-D',
			'BIN_DIR=/tmp/bin',
			'-D',
			'WORK_DIR=/tmp/work',
			'-p',
			custom_sb,
			'/tmp/tool',
			'--ok',
		]
	}

	$if linux || macos {
		base := os.join_path(os.temp_dir(), 'vulpi_sidecar_m5_${os.getpid()}')
		os.rmdir_all(base) or {}
		defer { os.rmdir_all(base) or {} }
		helper := build_sidecar_test_helper(base, 'm5-probe')!

		// V-4 + CONF-3: Leaked non-CLOEXEC pipe FD >= 3 must NOT survive execve in child.
		mut leak_pipe := [2]i32{}
		assert C.pipe(&leak_pipe[0]) == 0
		defer {
			C.close(leak_pipe[0])
			C.close(leak_pipe[1])
		}
		mut reg := Registry{}
		reg.register_profile(SidecarProfile{
			name:               'fd-leak'
			executable:         helper
			fixed_args:         ['fd-leak-check']
			allow_dynamic_args: true
			arg_rules:          [
				ArgRule{
					kind:    .regex
					pattern: r'^[0-9]+$'
				},
			]
			confinement:        confinement.ConfinementPolicy{
				mandatory:           false
				close_inherited_fds: true
			}
		})!
		reg.register(Command{
			name:       'fd-leak-sync'
			executable: helper
			args:       ['fd-leak-check', '${leak_pipe[1]}']
		})!
		assert reg.run('fd-leak-sync')! == 0

		mut mgr := new_sidecar_manager(reg)
		defer { mgr.shutdown() }
		fid := mgr.spawn_streaming('fd-leak', SidecarRunOptions{
			args: ['${leak_pipe[1]}']
		}, unsafe { nil })!
		fres := mgr.wait_run(fid)!
		assert fres.exit_code == 0, 'V-4 leaked FD was inherited by sidecar child (exit=${fres.exit_code})'

		// CONF-1 + CONF-4: Parent-built PathRule + extra_denied_syscalls in SidecarManager.
		$if linux {
			caps := confinement.capabilities()
			if caps.landlock_fs && caps.seccomp_bpf {
				mgr.register_profile(SidecarProfile{
					name:                  'conf4-uname'
					executable:            helper
					fixed_args:            ['conf4-uname']
					mandatory_confinement: true
					confinement:           confinement.ConfinementPolicy{
						mandatory:             true
						path_rules:            [
							confinement.PathRule{
								path:     '/dev/urandom'
								rights:   confinement.LandlockRights{
									read_file: true
								}
								required: true
							},
						]
						extra_denied_syscalls: [
							confinement.SyscallDenyRule{
								syscall_nr: int(C.SYS_uname)
								name:       'uname'
								err_no:     int(C.ENOSYS)
							},
						]
					}
				})!
				uid := mgr.spawn_streaming('conf4-uname', SidecarRunOptions{}, unsafe { nil })!
				ures := mgr.wait_run(uid)!
				assert ures.exit_code == 0, 'CONF-4 sidecar uname deny failed (exit=${ures.exit_code})'
			}
		}
	}
}

@[heap]
struct Conf7Collector {
mut:
	mu           &sync.Mutex = sync.new_mutex()
	stdout_texts []string
	stderr_texts []string
	stdout_bytes []u8
	stderr_bytes []u8
	term_events  []SidecarStreamEvent
}

fn test_conf7_end_reasons_and_utf8_boundary_buffering() {
	// 1. Direct unit tests for Utf8StreamDecoder across 2/3/4-byte split boundaries and EOF flush.
	mut dec := Utf8StreamDecoder{}
	// "A€😀日Z" = [0x41, 0xE2,0x82,0xAC, 0xF0,0x9F,0x98,0x80, 0xE6,0x97,0xA5, 0x5A]
	full_bytes := 'A€😀日Z'.bytes()
	mut combined := ''
	for b in full_bytes {
		part := dec.decode_chunk([b])
		assert utf8.validate_str(part)
		combined += part
	}
	assert dec.flush() == ''
	assert combined == 'A€😀日Z'

	// Incomplete trailing bytes flushed as U+FFFD at EOF.
	mut trunc_dec := Utf8StreamDecoder{}
	p_a := trunc_dec.decode_chunk([u8(`E`), 0xf0, 0x9f])
	assert p_a == 'E'
	assert trunc_dec.flush() == '\ufffd'
	assert trunc_dec.flush() == ''

	// Invalid bytes + surrogate/overlong emit U+FFFD cleanly without corrupting following valid UTF-8.
	mut bad_dec := Utf8StreamDecoder{}
	p_bad := bad_dec.decode_chunk([u8(0xff), 0xed, 0xa0, 0x80, 0xe2, 0x82, 0xac])
	assert utf8.validate_str(p_bad)
	assert p_bad.ends_with('€')

	// 2. End-to-end piped sidecar tests for UTF-8 boundary buffering and all 5 SidecarEndReason values.
	base := os.join_path(os.temp_dir(), 'vulpi_sidecar_conf7_${os.getpid()}')
	os.rmdir_all(base) or {}
	defer { os.rmdir_all(base) or {} }
	helper := build_sidecar_test_helper(base, 'conf7-probe')!

	mut reg := Registry{}
	reg.register_profile(SidecarProfile{
		name:       'utf8-split'
		executable: helper
		fixed_args: ['utf8-split']
	})!
	reg.register_profile(SidecarProfile{
		name:       'sleeper'
		executable: helper
		fixed_args: ['sleep']
	})!
	reg.register_profile(SidecarProfile{
		name:             'flood'
		executable:       helper
		fixed_args:       ['flood']
		max_output_bytes: 512
	})!

	mut mgr := new_sidecar_manager(reg)
	defer { mgr.shutdown() }

	// a) .exited + split UTF-8 across stdout/stderr pipe reads
	ucol := &Conf7Collector{}
	uid := mgr.spawn_streaming('utf8-split', SidecarRunOptions{}, fn [ucol] (ev SidecarStreamEvent) {
		mut c := unsafe { ucol }
		c.mu.lock()
		defer { c.mu.unlock() }
		match ev.kind {
			.stdout {
				assert utf8.validate_str(ev.text)
				c.stdout_texts << ev.text
				c.stdout_bytes << ev.chunk
			}
			.stderr {
				assert utf8.validate_str(ev.text)
				c.stderr_texts << ev.text
				c.stderr_bytes << ev.chunk
			}
			.exit, .error {
				c.term_events << ev
			}
		}
	})!
	ures := mgr.wait_run(uid)!
	assert ures.end_reason == .exited
	assert ures.exit_code == 0
	assert ucol.stdout_texts.join('') == 'A€😀日Z'
	assert ucol.stdout_bytes == 'A€😀日Z'.bytes()
	assert ucol.stderr_texts.join('') == 'E\ufffd'
	assert ucol.stderr_bytes == [u8(0x45), 0xf0, 0x9f]
	assert ucol.term_events.len == 1
	assert ucol.term_events[0].kind == .exit
	assert ucol.term_events[0].end_reason == .exited

	// b) .timed_out
	tcol := &Conf7Collector{}
	tid := mgr.spawn_streaming('sleeper', SidecarRunOptions{
		timeout_ms: 80
	}, fn [tcol] (ev SidecarStreamEvent) {
		if ev.kind == .exit || ev.kind == .error {
			mut c := unsafe { tcol }
			c.mu.lock()
			defer { c.mu.unlock() }
			c.term_events << ev
		}
	})!
	tres := mgr.wait_run(tid)!
	assert tres.timed_out
	assert tres.end_reason == .timed_out
	assert tcol.term_events.len == 1
	assert tcol.term_events[0].kind == .error
	assert tcol.term_events[0].end_reason == .timed_out

	// c) .output_exceeded
	ocol := &Conf7Collector{}
	oid := mgr.spawn_streaming('flood', SidecarRunOptions{}, fn [ocol] (ev SidecarStreamEvent) {
		if ev.kind == .exit || ev.kind == .error {
			mut c := unsafe { ocol }
			c.mu.lock()
			defer { c.mu.unlock() }
			c.term_events << ev
		}
	})!
	ores := mgr.wait_run(oid)!
	assert ores.output_exceeded
	assert ores.end_reason == .output_exceeded
	assert ocol.term_events.len == 1
	assert ocol.term_events[0].kind == .error
	assert ocol.term_events[0].end_reason == .output_exceeded

	// d) .cancelled
	ccol := &Conf7Collector{}
	cid := mgr.spawn_streaming('sleeper', SidecarRunOptions{}, fn [ccol] (ev SidecarStreamEvent) {
		if ev.kind == .exit || ev.kind == .error {
			mut c := unsafe { ccol }
			c.mu.lock()
			defer { c.mu.unlock() }
			c.term_events << ev
		}
	})!
	time.sleep(30 * time.millisecond)
	assert mgr.cancel_run(cid)
	cres := mgr.wait_run(cid)!
	assert cres.cancelled
	assert cres.end_reason == .cancelled
	assert ccol.term_events.len == 1
	assert ccol.term_events[0].kind == .error
	assert ccol.term_events[0].end_reason == .cancelled

	// e) .spawn_failed (trigger pre_exec_fn or missing mandatory rule)
	scol := &Conf7Collector{}
	mut spawn_err := false
	mgr.spawn_streaming('sleeper', SidecarRunOptions{
		working_dir:          ''
		confinement_override: confinement.ConfinementPolicy{
			mandatory:  true
			path_rules: [
				confinement.PathRule{
					path:     os.join_path(base, 'does_not_exist_spawn_fail')
					rights:   confinement.LandlockRights{
						read_file: true
					}
					required: true
				},
			]
		}
	}, fn [scol] (ev SidecarStreamEvent) {
		if ev.kind == .exit || ev.kind == .error {
			mut c := unsafe { scol }
			c.mu.lock()
			defer { c.mu.unlock() }
			c.term_events << ev
		}
	}) or { spawn_err = true }
	$if linux {
		if confinement.capabilities().landlock_fs {
			assert spawn_err
			assert scol.term_events.len == 1
			assert scol.term_events[0].kind == .error
			assert scol.term_events[0].end_reason == .spawn_failed
		}
	}
}

fn test_issue_255_configurable_argument_limits() {
	base := os.join_path(os.temp_dir(), 'vulpi_sidecar_255_${os.getpid()}')
	os.rmdir_all(base) or {}
	defer { os.rmdir_all(base) or {} }
	helper := build_sidecar_test_helper(base, 'arglimits')!

	// 1. Defaults are unchanged (128 args, 8192 bytes, newlines rejected by default).
	assert max_sidecar_args == 128
	assert max_sidecar_arg_len == 8192
	default_prof := SidecarProfile{
		name:               'def'
		executable:         helper
		allow_dynamic_args: true
		arg_rules:          [
			ArgRule{
				kind:       .regex
				pattern:    r'^[A-Za-z0-9_\s]+$'
				repeatable: true
				max_repeat: 200
			},
		]
	}
	mut too_long_def := false
	validate_dynamic_args(default_prof, ['a'.repeat(8193)], ArgValidationOptions{}) or {
		too_long_def = true
	}
	assert too_long_def
	mut nl_denied_def := false
	validate_dynamic_args(default_prof, ['line1\nline2'], ArgValidationOptions{}) or {
		nl_denied_def = true
	}
	assert nl_denied_def
	mut too_many_def := false
	validate_dynamic_args(default_prof, []string{len: 129, init: 'x'}, ArgValidationOptions{}) or {
		too_many_def = true
	}
	assert too_many_def

	// 2. Bounds validation on register_profile.
	mut reg := Registry{}
	mut bad_max_args := false
	reg.register_profile(SidecarProfile{
		name:       'bad-args'
		executable: helper
		max_args:   hard_max_sidecar_args + 1
	}) or { bad_max_args = true }
	assert bad_max_args
	mut bad_max_len := false
	reg.register_profile(SidecarProfile{
		name:        'bad-len'
		executable:  helper
		max_arg_len: hard_max_sidecar_arg_len + 1
	}) or { bad_max_len = true }
	assert bad_max_len

	// 3. Profile allowing a 64 KiB multi-line argument (and >128 args), still forbidding NUL.
	reg.register_profile(SidecarProfile{
		name:               'filter-graph'
		executable:         helper
		fixed_args:         ['arg-len-check']
		allow_dynamic_args: true
		max_args:           256
		max_arg_len:        65536
		arg_rules:          [
			ArgRule{
				kind:           .regex
				pattern:        r'^[A-Za-z0-9_=:;\[\]\s]+$'
				allow_newlines: true
				required:       true
			},
		]
	})!
	prof := reg.profile('filter-graph')!
	mut lines := []string{cap: 1024}
	for i in 0 .. 1024 {
		lines << 'filter_${i:04d}=scale=1920:1080;overlay=0:0;pad=1920:1080:0:0:black'
	}
	big_graph := lines.join('\n')
	assert big_graph.len > 60_000 && big_graph.len <= 65536

	// NUL remains strictly forbidden even when allow_newlines is true.
	mut nul_denied := false
	validate_dynamic_args(prof, ['ok\n\0bad'], ArgValidationOptions{}) or { nul_denied = true }
	assert nul_denied

	// Validated 64 KiB multi-line argument succeeds end-to-end (POSIX where argv limit > 64 KiB).
	validated := validate_dynamic_args(prof, [big_graph], ArgValidationOptions{})!
	assert validated.len == 2 && validated[1] == big_graph

	$if !windows {
		mut mgr := new_sidecar_manager(reg)
		defer { mgr.shutdown() }
		col := &StreamCollector{}
		rid := mgr.spawn_streaming('filter-graph', SidecarRunOptions{
			args: [big_graph]
		}, fn [col] (ev SidecarStreamEvent) {
			if ev.kind == .stdout {
				mut c := unsafe { col }
				c.mu.lock()
				defer { c.mu.unlock() }
				c.stdout_buf << ev.chunk
			}
		})!
		res := mgr.wait_run(rid)!
		assert res.exit_code == 0
		out_txt := col.stdout_buf.bytestr().trim_space()
		assert out_txt == 'len=${big_graph.len} nl=1023', 'unexpected child output: ${out_txt}'
	}

	// 4. Exceeding the Windows CreateProcessW command-line limit gives a clear error.
	_ = validate_windows_command_line('C:\\app\\ffmpeg.exe', ['-version'])!
	mut win_limit_err := ''
	validate_windows_command_line('C:\\app\\ffmpeg.exe', [big_graph]) or {
		win_limit_err = err.msg()
	}
	assert win_limit_err.contains('CreateProcessW') && win_limit_err.contains('32766'), 'expected clear Windows command-line error, got: ${win_limit_err}'
}

@[heap]
struct PostTermWatcher {
mut:
	mu          &sync.Mutex = sync.new_mutex()
	term_seen   bool
	post_events int
	work_dir    string
	delete_ok   bool
	target_file string
}

fn test_issue_256_lifecycle_races_end_events_reaping_run_ids_pipes_pdeathsig() {
	base := os.join_path(os.temp_dir(), 'vulpi_sidecar_256_${os.getpid()}')
	os.rmdir_all(base) or {}
	defer { os.rmdir_all(base) or {} }
	os.mkdir_all(base)!
	helper := build_sidecar_test_helper(base, 'race-probe')!

	mut reg := Registry{}
	reg.register_profile(SidecarProfile{
		name:               'write-loop'
		executable:         helper
		fixed_args:         ['write-loop']
		allow_dynamic_args: true
		arg_rules:          [
			ArgRule{
				kind:              .path_arg
				allow_nonexistent: true
				required:          true
			},
		]
	})!
	reg.register_profile(SidecarProfile{
		name:       'sleeper'
		executable: helper
		fixed_args: ['sleep']
	})!
	reg.register_profile(SidecarProfile{
		name:       'quick'
		executable: helper
		fixed_args: ['quick-echo']
	})!
	reg.register_profile(SidecarProfile{
		name:               'bg-exit'
		executable:         helper
		fixed_args:         ['spawn-bg-exit']
		allow_dynamic_args: true
		arg_rules:          [
			ArgRule{
				kind:              .path_arg
				allow_nonexistent: true
				required:          true
			},
		]
	})!

	// 1. No output events or file writes from child after terminal event (output_exceeded & timed_out).
	{
		mut mgr := new_sidecar_manager(reg)
		defer { mgr.shutdown() }

		// 1a) output_exceeded: delete working folder immediately inside terminal event callback.
		out_dir := os.join_path(base, 'out_cap_work')
		os.mkdir_all(out_dir)!
		out_file := os.join_path(out_dir, 'writes.log')
		w1 := &PostTermWatcher{
			work_dir:    out_dir
			target_file: out_file
		}
		rid1 := mgr.spawn_streaming('write-loop', SidecarRunOptions{
			args:             [out_file]
			max_output_bytes: 2048
		}, fn [w1] (ev SidecarStreamEvent) {
			mut w := unsafe { w1 }
			w.mu.lock()
			defer { w.mu.unlock() }
			if w.term_seen {
				w.post_events++
				return
			}
			if ev.kind == .exit || ev.kind == .error {
				w.term_seen = true
				os.rmdir_all(w.work_dir) or {}
				w.delete_ok = !os.exists(w.work_dir)
			}
		})!
		res1 := mgr.wait_run(rid1)!
		assert res1.output_exceeded
		time.sleep(80 * time.millisecond)
		w1.mu.lock()
		assert w1.term_seen
		assert w1.post_events == 0, 'received ${w1.post_events} events after terminal output_exceeded'
		assert w1.delete_ok
		w1.mu.unlock()
		assert !os.exists(out_file), 'child wrote file after output_exceeded terminal event'

		// 1b) timed_out: delete working folder immediately inside terminal event callback.
		to_dir := os.join_path(base, 'timeout_work')
		os.mkdir_all(to_dir)!
		to_file := os.join_path(to_dir, 'writes.log')
		w2 := &PostTermWatcher{
			work_dir:    to_dir
			target_file: to_file
		}
		rid2 := mgr.spawn_streaming('write-loop', SidecarRunOptions{
			args:       [to_file]
			timeout_ms: 80
		}, fn [w2] (ev SidecarStreamEvent) {
			mut w := unsafe { w2 }
			w.mu.lock()
			defer { w.mu.unlock() }
			if w.term_seen {
				w.post_events++
				return
			}
			if ev.kind == .exit || ev.kind == .error {
				w.term_seen = true
				os.rmdir_all(w.work_dir) or {}
				w.delete_ok = !os.exists(w.work_dir)
			}
		})!
		res2 := mgr.wait_run(rid2)!
		assert res2.timed_out
		time.sleep(80 * time.millisecond)
		w2.mu.lock()
		assert w2.term_seen
		assert w2.post_events == 0, 'received ${w2.post_events} events after terminal timed_out'
		assert w2.delete_ok
		w2.mu.unlock()
		assert !os.exists(to_file), 'child wrote file after timed_out terminal event'
	}

	// 2. Prove the process group is signaled BEFORE the child PID is reaped (POSIX).
	$if linux || macos {
		gc_pid_file := os.join_path(base, 'pre_reap_gc.pid')
		child := platform_spawn_confined(SpawnProcessConfig{
			executable:  helper
			args:        ['spawn-bg-exit', gc_pid_file]
			confinement: confinement.ConfinementPolicy{
				mandatory:             false
				isolate_process_group: true
			}
		})!
		mut run := &ActiveRun{
			run_id: 'pre-reap-probe'
			child:  child
		}
		// waitid(P_PID, pid, WEXITED|WNOWAIT) returns when child exits WITHOUT reaping it.
		platform_wait_child_nowait(&run.child)!
		// Child is still an un-reaped zombie so its PID/PGID cannot be recycled yet.
		assert C.kill(i32(run.child.pid), 0) == 0, 'child PID was already reaped before group signal'
		gc_pid := os.read_file(gc_pid_file)!.trim_space().int()
		assert gc_pid > 0
		assert C.kill(i32(gc_pid), 0) == 0, 'grandchild should still be alive before group signal'
		// reap_run_child signals the process group BEFORE calling waitpid().
		outcome := reap_run_child(mut run, true)
		assert outcome.exit_code == 0
		assert run.reaped
		// After reaping, child PID is gone and grandchild is dead; further terminate_run_tree is a no-op.
		assert C.kill(i32(run.child.pid), 0) != 0
		mut gc_dead := false
		for _ in 0 .. 40 {
			if C.kill(i32(gc_pid), 0) != 0 {
				gc_dead = true
				break
			}
			time.sleep(10 * time.millisecond)
		}
		assert gc_dead, 'grandchild survived pre-reap group kill'
		terminate_run_tree(mut run)
		platform_release_child(mut run.child)
	}

	// 3. 100 concurrent starts with one run_id yield exactly one run.
	{
		mut mgr := new_sidecar_manager(reg)
		defer { mgr.shutdown() }
		results := chan bool{cap: 100}
		for _ in 0 .. 100 {
			spawn fn (mut m SidecarManager, out chan bool) {
				if _ := m.spawn_streaming('sleeper', SidecarRunOptions{
					run_id: 'shared-id'
				}, unsafe { nil })
				{
					out <- true
				} else {
					out <- false
				}
			}(mut mgr, results)
		}
		mut succeeded := 0
		for _ in 0 .. 100 {
			if <-results {
				succeeded++
			}
		}
		assert succeeded == 1, 'expected exactly 1 run from 100 concurrent starts, got ${succeeded}'
		assert mgr.active_runs().len == 1
		assert mgr.cancel_run('shared-id')
		_ = mgr.wait_run('shared-id')!
	}

	// 4. Starts are refused once shutdown has begun.
	{
		mut mgr := new_sidecar_manager(reg)
		mgr.shutdown()
		mut refused := false
		mgr.spawn_streaming('quick', SidecarRunOptions{}, unsafe { nil }) or { refused = true }
		assert refused
	}

	// 5. Parallel spawns do not leak pipes or delay each other's EOF.
	{
		mut mgr := new_sidecar_manager(reg)
		defer { mgr.shutdown() }
		t0 := time.now()
		mut long_ids := []string{}
		for i in 0 .. 4 {
			long_ids << mgr.spawn_streaming('sleeper', SidecarRunOptions{
				run_id: 'long-${i}'
			}, unsafe { nil })!
		}
		quick_done := chan i64{cap: 16}
		for i in 0 .. 16 {
			spawn fn (mut m SidecarManager, idx int, done chan i64) {
				st := time.now()
				rid := m.spawn_streaming('quick', SidecarRunOptions{
					run_id: 'quick-${idx}'
				}, unsafe { nil }) or {
					done <- -1
					return
				}
				res := m.wait_run(rid) or {
					done <- -1
					return
				}
				if res.exit_code != 0 {
					done <- -1
					return
				}
				done <- (time.now() - st).milliseconds()
			}(mut mgr, i, quick_done)
		}
		for _ in 0 .. 16 {
			ms := <-quick_done
			assert ms >= 0 && ms < 3000, 'parallel quick spawn delayed or failed: ${ms}ms'
		}
		assert (time.now() - t0).milliseconds() < 5000
		for lid in long_ids {
			mgr.cancel_run(lid)
			_ = mgr.wait_run(lid) or { SidecarExitResult{} }
		}
	}

	// 6. A sidecar started with kill_on_parent_exit from a finished worker thread keeps running on Linux.
	$if linux {
		mut mgr := new_sidecar_manager(reg)
		defer { mgr.shutdown() }
		started_ch := chan string{cap: 1}
		spawn fn (mut m SidecarManager, out chan string) {
			rid := m.spawn_streaming('sleeper', SidecarRunOptions{
				run_id:              'pdeath-worker'
				kill_on_parent_exit: true
			}, unsafe { nil }) or {
				out <- ''
				return
			}
			out <- rid
			// Worker thread exits immediately right here!
		}(mut mgr, started_ch)
		rid := <-started_ch
		assert rid == 'pdeath-worker'
		// Wait long enough for the spawning worker thread to have fully exited.
		time.sleep(150 * time.millisecond)
		runs := mgr.active_runs()
		assert runs.len == 1 && runs[0].run_id == 'pdeath-worker', 'sidecar died when spawning worker thread exited'
		assert C.kill(i32(runs[0].pid), 0) == 0, 'sidecar PID died when spawning worker thread exited'
		assert mgr.cancel_run(rid)
		res := mgr.wait_run(rid)!
		assert res.cancelled
	}
	$if macos {
		mut mgr := new_sidecar_manager(reg)
		defer { mgr.shutdown() }
		mut macos_rejected := false
		mgr.spawn_streaming('quick', SidecarRunOptions{
			kill_on_parent_exit: true
		}, unsafe { nil }) or { macos_rejected = true }
		assert macos_rejected
	}
}

// test_sidecar_bounded_nonblocking_stdin_writes verifies #257 on POSIX and Windows:
// FIFO order + graceful EOF on close_stdin, bounded queue limit (StdinQueueFullError),
// write_stdin_with_timeout (StdinWriteTimeoutError), close_stdin_immediate, cancel_run,
// and non-blocking concurrent commands while a child never reads stdin.
fn test_sidecar_bounded_nonblocking_stdin_writes() ! {
	base := os.join_path(os.temp_dir(), 'vulpi_sidecar_stdin_257_${os.getpid()}')
	os.rmdir_all(base) or {}
	defer { os.rmdir_all(base) or {} }
	helper := build_sidecar_test_helper(base, 'stdin-257-helper')!

	mut reg := Registry{}
	reg.register_profile(SidecarProfile{
		name:       'echo'
		executable: helper
		fixed_args: ['echo-stdin']
	})!
	reg.register_profile(SidecarProfile{
		name:       'sleeper'
		executable: helper
		fixed_args: ['sleep']
	})!
	mut mgr := new_sidecar_manager(reg)
	defer { mgr.shutdown() }

	// 1. Order and EOF are preserved across queued chunks + graceful close_stdin.
	echo_col := &StreamCollector{}
	echo_id := mgr.spawn_streaming('echo', SidecarRunOptions{
		max_stdin_queue_bytes: 65536
	}, fn [echo_col] (ev SidecarStreamEvent) {
		if ev.kind == .stdout {
			mut c := unsafe { echo_col }
			c.mu.lock()
			defer { c.mu.unlock() }
			c.stdout_buf << ev.chunk
		}
	})!
	mut expected := ''
	for i in 0 .. 12 {
		piece := 'chunk-${i:02d}|'
		expected += piece
		assert mgr.write_stdin(echo_id, piece.bytes())! == piece.len
	}
	mgr.close_stdin(echo_id)!
	// Writes after close_stdin are rejected immediately.
	mut after_close_err := false
	mgr.write_stdin(echo_id, 'late'.bytes()) or { after_close_err = true }
	assert after_close_err

	echo_res := mgr.wait_run(echo_id)!
	assert echo_res.exit_code == 0
	assert echo_col.stdout_buf.bytestr() == 'OUT:' + expected

	// 2. Child that never reads stdin hits StdinQueueFullError without blocking,
	//    timeout fails with StdinWriteTimeoutError, unrelated commands still run,
	//    and close_stdin_immediate + cancel_run complete promptly.
	stalled_id := mgr.spawn_streaming('sleeper', SidecarRunOptions{
		max_stdin_queue_bytes: 32768
	}, unsafe { nil })!

	// Fill OS pipe buffer + 32 KiB per-run queue until StdinQueueFullError triggers.
	chunk_16k := []u8{len: 16384, init: u8(`X`)}
	mut hit_queue_full := false
	t_fill := time.now()
	for _ in 0 .. 128 {
		mgr.write_stdin(stalled_id, chunk_16k) or {
			if err is StdinQueueFullError {
				hit_queue_full = true
				break
			}
			assert false, 'unexpected stdin write error: ${err.msg()}'
		}
		time.sleep(2 * time.millisecond)
	}
	assert hit_queue_full, 'expected StdinQueueFullError when child never reads stdin'
	assert (time.now() - t_fill).milliseconds() < 3000

	// write_stdin_with_timeout returns StdinWriteTimeoutError after deadline.
	t_to := time.now()
	mut hit_timeout := false
	mgr.write_stdin_with_timeout(stalled_id, chunk_16k, 75) or {
		if err is StdinWriteTimeoutError {
			hit_timeout = true
		}
	}
	to_ms := (time.now() - t_to).milliseconds()
	assert hit_timeout, 'expected StdinWriteTimeoutError on full queue'
	assert to_ms >= 50 && to_ms < 2000, 'unexpected timeout elapsed: ${to_ms}ms'

	// Unrelated sidecar command executes cleanly while stalled_id has a full stdin queue.
	other_col := &StreamCollector{}
	other_id := mgr.spawn_streaming('echo', SidecarRunOptions{}, fn [other_col] (ev SidecarStreamEvent) {
		if ev.kind == .stdout {
			mut c := unsafe { other_col }
			c.mu.lock()
			defer { c.mu.unlock() }
			c.stdout_buf << ev.chunk
		}
	})!
	assert mgr.write_stdin(other_id, 'unrelated-ok'.bytes())! == 12
	mgr.close_stdin(other_id)!
	other_res := mgr.wait_run(other_id)!
	assert other_res.exit_code == 0
	assert other_col.stdout_buf.bytestr() == 'OUT:unrelated-ok'

	// close_stdin_immediate does not block even while writer is stalled on pipe.
	t_imm := time.now()
	mgr.close_stdin_immediate(stalled_id)!
	assert (time.now() - t_imm).milliseconds() < 500
	assert mgr.cancel_run(stalled_id)
	stalled_res := mgr.wait_run(stalled_id)!
	assert stalled_res.cancelled

	// 3. cancel_run cancels a second stalled run with a full queue promptly.
	stalled2 := mgr.spawn_streaming('sleeper', SidecarRunOptions{
		max_stdin_queue_bytes: 32768
	}, unsafe { nil })!
	for _ in 0 .. 128 {
		mgr.write_stdin(stalled2, chunk_16k) or { break }
		time.sleep(2 * time.millisecond)
	}
	t_can := time.now()
	assert mgr.cancel_run(stalled2)
	assert (time.now() - t_can).milliseconds() < 500
	stalled2_res := mgr.wait_run(stalled2)!
	assert stalled2_res.cancelled
}
