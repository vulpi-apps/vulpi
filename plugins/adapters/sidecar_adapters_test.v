module adapters

import encoding.base64
import os
import sync
import time
import vulpi.capabilities
import vulpi.ipc
import vulpi.plugins.fs
import vulpi.plugins.log
import vulpi.plugins.sidecar

const adapter_helper_c = '
#include <stdio.h>
#include <string.h>
#ifdef _WIN32
#include <windows.h>
#include <io.h>
#include <fcntl.h>
#else
#include <unistd.h>
#endif

int main(int argc, char **argv) {
#ifdef _WIN32
	_setmode(_fileno(stdin), _O_BINARY);
	_setmode(_fileno(stdout), _O_BINARY);
#endif
	if (argc >= 2 && strcmp(argv[1], "args") == 0) {
		for (int i = 2; i < argc; i++) {
			fwrite(argv[i], 1, strlen(argv[i]), stdout);
			fwrite("\\n", 1, 1, stdout);
		}
		fflush(stdout);
		return 0;
	}
	if (argc >= 2 && strcmp(argv[1], "sleep") == 0) {
		for (int i = 0; i < 200; i++) {
#ifdef _WIN32
			Sleep(100);
#else
			usleep(100000);
#endif
		}
		return 0;
	}
	char buf[512];
	for (;;) {
		size_t n = fread(buf, 1, sizeof(buf), stdin);
		if (n == 0) break;
		fwrite("ECHO:", 1, 5, stdout);
		fwrite(buf, 1, n, stdout);
		fflush(stdout);
	}
	return 0;
}
'

fn compile_adapter_sidecar_helper(dir string) !string {
	os.mkdir_all(dir)!
	src := os.join_path(dir, 'adapter_helper.c')
	os.write_file(src, adapter_helper_c)!
	exe_ext := $if windows { '.exe' } $else { '' }
	out := os.join_path(dir, 'adapter-sidecar${exe_ext}')
	cc := $if macos {
		os.find_abs_path_of_executable('clang') or {
			os.find_abs_path_of_executable('gcc') or {
				os.find_abs_path_of_executable('cc') or {
					return error('no C compiler found')
				}
			}
		}
	} $else {
		os.find_abs_path_of_executable('gcc') or {
			os.find_abs_path_of_executable('clang') or {
				os.find_abs_path_of_executable('cc') or {
					return error('no C compiler found')
				}
			}
		}
	}
	res := os.exec([cc, '-O2', '-o', out, src])
	if res.exit_code != 0 {
		return error('compile failed: ${res.output}')
	}
	return os.real_path(out)
}

@[heap]
struct AdapterEventCapture {
mut:
	mu     &sync.Mutex = sync.new_mutex()
	events []string
}

fn test_sidecar_adapters_capability_gating_and_specs() {
	root := os.join_path(os.temp_dir(), 'vulpi_sidecar_adapters_denied_${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)

	// Deny by default when capability set is empty.
	ads := new_adapters(scoped, mut logger, capabilities.new_permission_set(), 'main',
		'')
	defer { ads.close_sidecar_resources() }
	mut router := ipc.new_router()
	register_sidecar_commands_with_specs(mut router, ads)!

	for cmd, payload in {
		command_sidecar_run:         '{"name":"demo"}'
		command_sidecar_write_stdin: '{"run_id":"r1","data":"hi"}'
		command_sidecar_cancel:      '{"run_id":"r1"}'
		command_sidecar_list:        ''
	} {
		mut denied := false
		router.dispatch(ipc.new_message('d1', cmd, payload)) or {
			assert err.msg().contains('capability denied')
			denied = true
		}
		assert denied, 'expected capability denied for ${cmd}'
	}

	specs := sidecar_command_specs()
	assert specs.len == 4
	ts := ipc.generate_typescript_bindings(specs)
	assert ts.contains('sidecarRun') && ts.contains('sidecarWriteStdin')
		&& ts.contains('sidecarCancel') && ts.contains('sidecarList')
}

fn test_sidecar_adapters_streaming_interactive_and_cancel() {
	root := os.join_path(os.temp_dir(), 'vulpi_sidecar_adapters_ok_${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	helper := compile_adapter_sidecar_helper(root)!

	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)
	mut perms := capabilities.new_permission_set()
	for cmd in [command_sidecar_run, command_sidecar_write_stdin, command_sidecar_cancel,
		command_sidecar_list] {
		perms.grant(capabilities.Capability{
			window:  'main'
			command: cmd
		})
	}
	ads := new_adapters(scoped, mut logger, perms, 'main', '')
	defer { ads.close_sidecar_resources() }

	cap := &AdapterEventCapture{}
	ads.set_channel_emitter(fn [cap] (channel_id string, kind ipc.ChannelEventKind, payload_json string) {
		mut c := unsafe { cap }
		c.mu.lock()
		defer { c.mu.unlock() }
		c.events << '${channel_id}:${kind}:${payload_json}'
	})

	ads.register_sidecar_profile(sidecar.SidecarProfile{
		name:       'echo'
		executable: helper
		clear_env:  true
	})!
	ads.register_sidecar_profile(sidecar.SidecarProfile{
		name:       'sleeper'
		executable: helper
		fixed_args: ['sleep']
		clear_env:  true
	})!

	mut router := ipc.new_router()
	register_sidecar_commands_with_specs(mut router, ads)!

	list_json := router.dispatch(ipc.new_message('l1', command_sidecar_list, ''))!
	assert list_json.contains('"name":"echo"')
	assert list_json.contains('"name":"sleeper"')

	// Synchronous wait mode via sidecar.run
	ads.register_sidecar_profile(sidecar.SidecarProfile{
		name:       'sync-args'
		executable: helper
		fixed_args: ['args', 'hello-sync']
		clear_env:  true
	})!
	sync_json := router.dispatch(ipc.new_message('sync1', command_sidecar_run, '{"name":"sync-args","wait":true}'))!
	assert sync_json.contains('"exit_code":0')
	assert sync_json.contains('"end_reason":"exited"')
	assert sync_json.contains('"stdout_b64":"${base64.encode('hello-sync\n'.bytes())}"')
	assert !sync_json.contains('"timed_out":true')

	// Streaming interactive run + write_stdin + close
	start_json := router.dispatch(ipc.new_message('s1', command_sidecar_run, '{"name":"echo","run_id":"run-echo-1","channel_id":"ch-echo-1","stream":true}'))!
	assert start_json.contains('"run_id":"run-echo-1"')

	b64_in := base64.encode('ping-sidecar'.bytes())
	wr_json := router.dispatch(ipc.new_message('w1', command_sidecar_write_stdin, '{"run_id":"run-echo-1","data_b64":"${b64_in}","close":true}'))!
	assert wr_json.contains('"closed":true')

	exit_res := ads.sidecar_manager().wait_run('run-echo-1')!
	assert exit_res.exit_code == 0

	// Wait briefly for channel events to settle.
	time.sleep(30 * time.millisecond)
	cap.mu.lock()
	evs := cap.events.clone()
	cap.mu.unlock()
	assert evs.any(it.contains('ch-echo-1:data:') && it.contains('"kind":"stdout"')
		&& it.contains('ECHO:ping-sidecar'))
	assert evs.any(it.contains('ch-echo-1:data:') && it.contains('"kind":"exit"')
		&& it.contains('"end_reason":"exited"'))
	assert evs.any(it.contains('ch-echo-1:end:'))

	// Active sleeper cancel via sidecar.cancel
	_ = router.dispatch(ipc.new_message('s2', command_sidecar_run, '{"name":"sleeper","run_id":"run-sleep-1","channel_id":"ch-sleep","stream":true}'))!
	assert router.dispatch(ipc.new_message('c1', command_sidecar_cancel, '{"run_id":"run-sleep-1"}'))! == 'true'
	sl_res := ads.sidecar_manager().wait_run('run-sleep-1')!
	assert sl_res.cancelled

	// Pre-spawn tombstone cancel via sidecar.cancel before sidecar.run
	assert router.dispatch(ipc.new_message('c2', command_sidecar_cancel, 'run-tombstone-1'))! == 'true'
	mut tomb_denied := false
	router.dispatch(ipc.new_message('s3', command_sidecar_run, '{"name":"echo","run_id":"run-tombstone-1","wait":true}')) or {
		assert err.msg().contains('cancelled')
		tomb_denied = true
	}
	assert tomb_denied
}
