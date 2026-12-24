module adapters

import json2
import os
import vulpi.capabilities
import vulpi.ipc
import vulpi.plugins.cli as cli_plugin
import vulpi.plugins.fs
import vulpi.plugins.log
import vulpi.plugins.process as process_plugin

fn test_process_exit_and_relaunch_are_denied_by_default_and_separately_gated() {
	root := os.join_path(os.temp_dir(), 'vulpi_w3t3_deny_${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)

	// Deny-by-default: neither process.exit, process.relaunch, nor cli.matches is allowed.
	denied_ads := new_adapters(scoped, mut logger, capabilities.new_permission_set(), 'main', '')
	mut denied_rt := ipc.new_router()
	denied_ads.register(mut denied_rt)
	for cmd in [command_process_exit, command_process_relaunch, command_cli_matches] {
		mut blocked := false
		denied_rt.dispatch(ipc.new_message('d', cmd, '')) or {
			blocked = err.msg().contains('capability denied')
		}
		assert blocked, 'expected ${cmd} to be denied by default'
	}

	// Granting process.exit must NOT grant process.relaunch.
	mut exit_only := capabilities.new_permission_set()
	exit_only.grant(capabilities.Capability{
		window:  'main'
		command: command_process_exit
	})
	exit_ads := new_adapters(scoped, mut logger, exit_only, 'main', '')
	mut pm := exit_ads.process_manager()
	mut got_code := -1
	code_ptr := &got_code
	pm.set_exit_handler(fn [code_ptr] (code int) {
		unsafe {
			*code_ptr = code
		}
	})
	mut exit_rt := ipc.new_router()
	exit_ads.register(mut exit_rt)

	exit_raw := exit_rt.dispatch(ipc.new_message('e1', command_process_exit, '{"code":3}'))!
	exit_res := json2.decode[ProcessExitResult](exit_raw)!
	assert exit_res.ok
	assert exit_res.code == 3
	assert got_code == 3

	mut relaunch_blocked := false
	exit_rt.dispatch(ipc.new_message('r1', command_process_relaunch, '{}')) or {
		relaunch_blocked = err.msg().contains('capability denied')
	}
	assert relaunch_blocked
}

fn test_process_relaunch_adapter_runs_cleanup_and_spawns() {
	root := os.join_path(os.temp_dir(), 'vulpi_w3t3_relaunch_${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)

	mut perms := capabilities.new_permission_set()
	perms.grant(capabilities.Capability{
		window:  'main'
		command: command_process_relaunch
	})
	ads := new_adapters(scoped, mut logger, perms, 'main', '')
	mut pm := ads.process_manager()
	mut hook_ran := false
	hook_ptr := &hook_ran
	mut exited := false
	exited_ptr := &exited
	mut spawned_argv := []string{}
	sp_ptr := &spawned_argv

	pm.register_cleanup_hook('flush', fn [hook_ptr] () {
		unsafe {
			*hook_ptr = true
		}
	})
	pm.set_spawn_handler(fn [sp_ptr] (cmd process_plugin.RelaunchCommand) ! {
		unsafe {
			*sp_ptr = cmd.argv.clone()
		}
	})
	pm.set_exit_handler(fn [exited_ptr] (code int) {
		if code == 0 {
			unsafe {
				*exited_ptr = true
			}
		}
	})

	mut rt := ipc.new_router()
	ads.register(mut rt)

	raw := rt.dispatch(ipc.new_message('r1', command_process_relaunch, '{"args":["--updated"]}'))!
	res := json2.decode[ProcessRelaunchResult](raw)!
	assert res.ok
	assert hook_ran
	assert exited
	assert res.args == ['--updated']
	assert spawned_argv.len >= 2
	assert spawned_argv[spawned_argv.len - 1] == '--updated'
}

fn test_cli_matches_adapter_returns_initial_and_second_launch_matches() {
	root := os.join_path(os.temp_dir(), 'vulpi_w3t3_cli_${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)

	mut perms := capabilities.new_permission_set()
	perms.grant(capabilities.Capability{
		window:  'main'
		command: command_cli_matches
	})
	ads := new_adapters(scoped, mut logger, perms, 'main', '')

	cfg := cli_plugin.load_config_from_json('{"name":"demo","version":"1.0.0","cli":{"args":[{"name":"minimized","short":"m"},{"name":"file","index":1}]}}')!
	mut cm := cli_plugin.new_manager(cfg)
	_ = cm.parse_and_store(['--minimized', 'first.txt'])!
	ads.set_cli_manager(cm)

	mut rt := ipc.new_router()
	ads.register(mut rt)

	initial_raw := rt.dispatch(ipc.new_message('c1', command_cli_matches, ''))!
	assert initial_raw.contains('"minimized":{"value":true,"occurrences":1}')
	assert initial_raw.contains('"file":{"value":"first.txt","occurrences":1}')

	second_raw := rt.dispatch(ipc.new_message('c2', command_cli_matches, '{"args":["second.txt"]}'))!
	assert second_raw.contains('"minimized":{"value":false,"occurrences":0}')
	assert second_raw.contains('"file":{"value":"second.txt","occurrences":1}')
}
