module adapters

import json2
import os
import sync
import time
import vulpi.capabilities
import vulpi.ipc
import vulpi.plugins.fs
import vulpi.plugins.log
import vulpi.plugins.terminal as term_plugin

fn make_terminal_adapter_test_root(name string) string {
	root := os.join_path(os.temp_dir(), 'vulpi_term_adapter_${name}_${os.getpid()}')
	os.rmdir_all(root) or {}
	return root
}

fn test_terminal_adapters_deny_by_default() {
	root := make_terminal_adapter_test_root('deny')
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)
	ads := new_adapters(scoped, mut logger, capabilities.new_permission_set(), 'main', '')
	defer { ads.close_resources() }
	mut router := ipc.new_router()
	ads.register(mut router)

	cmds := [
		command_terminal_spawn,
		command_terminal_write,
		command_terminal_resize,
		command_terminal_snapshot,
		command_terminal_kill,
		command_terminal_list,
		command_terminal_engine_info,
	]
	for cmd in cmds {
		mut blocked := false
		router.dispatch(ipc.new_message('t-deny', cmd, '{}')) or {
			blocked = err.msg().contains('capability denied')
		}
		assert blocked, 'expected capability denied for ${cmd}'
	}
}

fn test_terminal_adapters_engine_info_and_pty_ipc_flow() {
	root := make_terminal_adapter_test_root('flow')
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)

	mut perms := capabilities.new_permission_set()
	for spec in terminal_command_specs() {
		perms.grant(capabilities.Capability{
			window:  'main'
			command: spec.command
		})
	}

	ads := new_adapters(scoped, mut logger, perms, 'main', '')
	defer { ads.close_resources() }

	mut mu := sync.new_mutex()
	mut events := []string{}
	ev_ptr := &events
	ads.set_window_event_forwarder(fn [mut mu, ev_ptr] (_src string, _target string, event string, payload string) int {
		mu.lock()
		defer { mu.unlock() }
		unsafe {
			*ev_ptr << '${event}|${payload}'
		}
		return 1
	})

	mut router := ipc.new_router()
	ads.register_with_all_specs(mut router)!

	// Query engine_info.
	eng_raw := router.dispatch(ipc.new_message('e1', command_terminal_engine_info, ''))!
	eng := json2.decode[term_plugin.EngineInfo](eng_raw)!
	assert eng.backend in ['libwitty-vt', 'builtin-v']
	assert eng.abi_version != ''
	assert 'vt100' in eng.capabilities

	// Empty list before spawn.
	list0_raw := router.dispatch(ipc.new_message('l0', command_terminal_list, ''))!
	list0 := json2.decode[[]term_plugin.TerminalSessionInfo](list0_raw)!
	assert list0.len == 0

	$if (linux && !android) || macos {
		ads.set_terminal_policy(term_plugin.TerminalPolicy{
			allowed_commands:  ['/bin/sh']
			allowed_cwd_roots: [root]
			max_sessions:      4
		})

		spawn_raw := router.dispatch(ipc.new_message('s1', command_terminal_spawn,
			'{"session_id":"ipc-term","command":"/bin/sh","cols":80,"rows":24}'))!
		spawned := json2.decode[term_plugin.TerminalSessionInfo](spawn_raw)!
		assert spawned.session_id == 'ipc-term'
		assert spawned.pid > 0

		res_raw := router.dispatch(ipc.new_message('r1', command_terminal_resize,
			'{"session_id":"ipc-term","cols":90,"rows":28}'))!
		resized := json2.decode[TerminalResizeOutput](res_raw)!
		assert resized.ok
		assert resized.cols == 90

		wr_raw := router.dispatch(ipc.new_message('w1', command_terminal_write,
			'{"session_id":"ipc-term","data":"printf \\"IPC_TERM_OK\\\\n\\"; exit 0\\n"}'))!
		wr := json2.decode[TerminalWriteOutput](wr_raw)!
		assert wr.written > 0

		for _ in 0 .. 100 {
			mu.lock()
			has_exit := events.any(it.starts_with('terminal:exit|'))
			mu.unlock()
			if has_exit {
				break
			}
			time.sleep(25 * time.millisecond)
		}

		snap_raw := router.dispatch(ipc.new_message('sn1', command_terminal_snapshot,
			'{"session_id":"ipc-term","include_cells":false}'))!
		snap := json2.decode[term_plugin.TerminalSnapshot](snap_raw)!
		assert snap.cols == 90
		assert snap.rows == 28
		assert snap.lines.join('\n').contains('IPC_TERM_OK')

		kill_raw := router.dispatch(ipc.new_message('k1', command_terminal_kill,
			'{"session_id":"ipc-term","signal":"SIGTERM","close":true}'))!
		killed := json2.decode[TerminalKillOutput](kill_raw)!
		assert killed.killed
		assert killed.closed

		mu.lock()
		assert events.any(it.starts_with('terminal:output|'))
		assert events.any(it.starts_with('terminal:exit|'))
		mu.unlock()
	}
}
