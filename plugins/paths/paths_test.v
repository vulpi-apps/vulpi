module paths

import os
import vulpi.plugins.fs

// test_path_resolver_and_resource_containment verifies all standard dirs and traversal denial.
fn test_path_resolver_and_resource_containment() {
	mut res := new_path_resolver('vulpi-test-app')
	assert res.app_data_dir().contains('vulpi-test-app')
	assert res.app_config_dir().contains('vulpi-test-app')
	assert res.app_cache_dir().contains('vulpi-test-app')
	assert res.app_log_dir().contains('vulpi-test-app')
	assert res.home_dir() != ''
	assert res.temp_dir() != ''
	assert res.executable_dir() != ''
	assert res.resource_dir() != ''

	custom := PathResolver{
		root_config:    fs.RootConfig{
			app_id:       'demo'
			resource_dir: '/opt/demo/resources'
		}
		executable_dir: '/opt/demo/bin'
	}
	assert custom.resolve_resource('icons/app.png')! == os.join_path('/opt/demo/resources',
		'icons/app.png')

	for bad in ['../secret', '/etc/passwd', 'a\x00b'] {
		mut denied := false
		custom.resolve_resource(bad) or { denied = true }
		assert denied, 'expected resource traversal denial for "${bad}"'
	}
}

// test_discover_resource_dir_layouts verifies resource discovery across
// macOS `.app`, Linux `.deb`/AppImage, portable, Windows/dev, and env override.
fn test_discover_resource_dir_layouts() {
	root := os.join_path(os.temp_dir(), 'vulpi-paths-res-test-${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }

	// 1. Env override takes precedence
	env_dir := os.join_path(root, 'env-res')
	os.mkdir_all(env_dir)!
	assert discover_resource_dir(os.join_path(root, 'bin', 'dez'), 'dez', env_dir) == env_dir

	// 2. macOS `.app/Contents/MacOS/<bin>` -> `.app/Contents/Resources`
	mac_bin_dir := os.join_path(root, 'Dez.app', 'Contents', 'MacOS')
	mac_res_dir := os.join_path(root, 'Dez.app', 'Contents', 'Resources')
	os.mkdir_all(mac_bin_dir)!
	os.mkdir_all(mac_res_dir)!
	assert discover_resource_dir(os.join_path(mac_bin_dir, 'dez'), 'com.taoeffect.dez', '') == mac_res_dir

	// 3. Linux `.deb` / AppImage `usr/bin/<app>` -> `usr/lib/<app>/resources`
	deb_bin_dir := os.join_path(root, 'deb', 'usr', 'bin')
	deb_res_dir := os.join_path(root, 'deb', 'usr', 'lib', 'dez', 'resources')
	os.mkdir_all(deb_bin_dir)!
	os.mkdir_all(deb_res_dir)!
	assert discover_resource_dir(os.join_path(deb_bin_dir, 'dez'), 'com.taoeffect.dez', '') == deb_res_dir

	// 4. Windows / dev `<exe_dir>/resources`
	win_dir := os.join_path(root, 'win')
	win_res_dir := os.join_path(win_dir, 'resources')
	os.mkdir_all(win_res_dir)!
	assert discover_resource_dir(os.join_path(win_dir, 'dez.exe'), 'dez', '') == win_res_dir

	// 5. Portable Unix `bin/<app>` -> `resources/`
	port_bin_dir := os.join_path(root, 'portable', 'bin')
	port_res_dir := os.join_path(root, 'portable', 'resources')
	os.mkdir_all(port_bin_dir)!
	os.mkdir_all(port_res_dir)!
	assert discover_resource_dir(os.join_path(port_bin_dir, 'dez'), 'dez', '') == port_res_dir
}

fn test_trusted_resource_override_is_restricted_in_release() {
	base := os.join_path(os.temp_dir(), 'vulpi_paths_override_${os.getpid()}')
	os.rmdir_all(base) or {}
	defer { os.rmdir_all(base) or {} }
	inside := os.join_path(base, 'app', 'lib', 'resources')
	outside := os.join_path(base, 'elsewhere')
	os.mkdir_all(inside) or { panic(err) }
	os.mkdir_all(os.join_path(base, 'app', 'bin')) or { panic(err) }
	os.mkdir_all(outside) or { panic(err) }
	exe := os.join_path(base, 'app', 'bin', 'my-app')

	// Release: only overrides inside the install root are honored.
	assert trusted_resource_override_with(exe, inside, false) == inside
	assert trusted_resource_override_with(exe, outside, false) == ''
	assert trusted_resource_override_with(exe, os.join_path(inside, '..', '..', '..', '..',
		'elsewhere'), false) == ''
	assert trusted_resource_override_with(exe, '', false) == ''
	assert trusted_resource_override_with(exe, os.join_path(base, 'missing'), false) == ''
	// Debug: any non-empty override is accepted.
	assert trusted_resource_override_with(exe, outside, true) == outside
	assert trusted_resource_override_with(exe, '  ', true) == ''
}

fn test_path_resolver_discovers_resource_dir_when_empty() ! {
	base := os.join_path(os.temp_dir(), 'vulpi_paths_resolver_${os.getpid()}')
	os.rmdir_all(base) or {}
	defer {
		os.rmdir_all(base) or {}
	}
	bin_dir := os.join_path(base, 'usr', 'bin')
	res_dir := os.join_path(base, 'usr', 'lib', 'dez', 'resources')
	os.mkdir_all(bin_dir)!
	os.mkdir_all(res_dir)!

	resolver := PathResolver{
		root_config:    fs.RootConfig{
			app_id: 'dez'
		}
		executable_dir: bin_dir
	}
	assert resolver.resource_dir() == res_dir
	assert resolver.resolve_resource('models/a.bin')! == os.join_path(res_dir, 'models', 'a.bin')
}

// test_discover_resource_dir_empty_and_symlink verifies CLI-12: empty exe_path
// fails cleanly without falling back to CWD, and symlinked executables resolve
// to their target installation resources.
fn test_discover_resource_dir_empty_and_symlink() ! {
	assert discover_resource_dir('', 'dez', '') == ''
	assert discover_resource_dir('   ', 'dez', '') == ''
	for empty in ['', '   '] {
		mut got_err := false
		discover_resource_dir_checked(empty, 'dez', '') or { got_err = true }
		assert got_err, 'expected error for empty executable path'
	}

	$if !windows {
		base := os.join_path(os.temp_dir(), 'vulpi_paths_symlink_${os.getpid()}')
		os.rmdir_all(base) or {}
		defer { os.rmdir_all(base) or {} }

		real_bin_dir := os.join_path(base, 'opt', 'my-app', 'bin')
		real_res_dir := os.join_path(base, 'opt', 'my-app', 'resources')
		link_dir := os.join_path(base, 'usr_local_bin')
		os.mkdir_all(real_bin_dir)!
		os.mkdir_all(real_res_dir)!
		os.mkdir_all(link_dir)!

		real_bin := os.join_path(real_bin_dir, 'my-app')
		os.write_file(real_bin, '#!/bin/sh\n')!
		link_bin := os.join_path(link_dir, 'my-app')
		os.symlink(real_bin, link_bin)!

		resolved := discover_resource_dir_checked(link_bin, 'my-app', '')!
		assert resolved == os.real_path(real_res_dir)
		assert discover_resource_dir(link_bin, 'my-app', '') == os.real_path(real_res_dir)
	}
}
