module bundler

import os

fn make_bundler_test_dir(tag string) !string {
	root := os.join_path(os.temp_dir(), 'vulpi-bundler-v01611-${tag}-${os.getpid()}')
	os.rmdir_all(root) or {}
	os.mkdir_all(root)!
	return root
}

// test_resource_packaging_filters_mapping_and_exec covers files, recursive dirs,
// explicit src->dst mappings, OS/arch filters, and executable mode preservation.
fn test_resource_packaging_filters_mapping_and_exec() {
	root := make_bundler_test_dir('res-happy')!
	defer { os.rmdir_all(root) or {} }
	src := os.join_path(root, 'src')
	out := os.join_path(root, 'out')
	os.mkdir_all(os.join_path(src, 'build'))!
	os.mkdir_all(os.join_path(src, 'assets', 'prompts', 'nested'))!
	os.mkdir_all(os.join_path(src, 'scripts'))!
	os.write_file(os.join_path(src, 'build', 'dez'), 'main-bin')!
	os.write_file(os.join_path(src, 'assets', 'prompts', 'default.txt'), 'hello')!
	os.write_file(os.join_path(src, 'assets', 'prompts', 'nested', 'deep.json'), '{}')!
	os.write_file(os.join_path(src, 'scripts', 'helper.sh'), '#!/bin/sh\necho ok\n')!
	os.write_file(os.join_path(src, 'mac_only.dat'), 'mac')!
	os.write_file(os.join_path(src, 'arm64_only.dat'), 'arm')!

	cfg := PackageConfig{
		name:         'dez'
		version:      '1.0.0'
		binary:       'build/dez'
		architecture: 'amd64'
		resources:    [
			ResourceEntry{
				src: 'assets/prompts'
				dst: 'prompts'
			},
			ResourceEntry{
				src:        'scripts/helper.sh'
				dst:        'bin/helper.sh'
				executable: true
			},
			ResourceEntry{
				src: 'mac_only.dat'
				os:  ['macos']
			},
			ResourceEntry{
				src:  'arm64_only.dat'
				arch: ['aarch64']
			},
		]
	}

	// Linux .deb staging -> usr/lib/dez/resources/
	deb_out := os.join_path(out, 'deb')
	written_deb := cfg.materialize_deb_staging(src, deb_out)!
	assert 'usr/lib/dez/resources/prompts/default.txt' in written_deb
	assert 'usr/lib/dez/resources/prompts/nested/deep.json' in written_deb
	assert 'usr/lib/dez/resources/bin/helper.sh' in written_deb
	assert !os.exists(os.join_path(deb_out, 'usr', 'lib', 'dez', 'resources', 'mac_only.dat'))
	assert !os.exists(os.join_path(deb_out, 'usr', 'lib', 'dez', 'resources', 'arm64_only.dat'))
	$if !windows {
		assert os.is_executable(os.join_path(deb_out, 'usr', 'lib', 'dez', 'resources',
			'bin', 'helper.sh'))
	}

	// Linux AppDir staging -> usr/lib/dez/resources/ and VULPI_RESOURCES_DIR in AppRun
	appdir_out := os.join_path(out, 'appdir')
	written_appdir := cfg.materialize_appdir(src, appdir_out)!
	assert 'usr/lib/dez/resources/prompts/default.txt' in written_appdir
	apprun := os.read_file(os.join_path(appdir_out, 'AppRun'))!
	assert apprun.contains('VULPI_RESOURCES_DIR="\$HERE/usr/lib/dez/resources"')

	// Windows staging -> resources/
	win_out := os.join_path(out, 'win')
	written_win := cfg.materialize_windows_bundle(src, win_out)!
	assert 'resources/prompts/default.txt' in written_win
	assert os.read_file(os.join_path(win_out, 'resources', 'prompts', 'nested', 'deep.json'))! == '{}'

	// macOS arm64 staging -> Dez.app/Contents/Resources/ (includes mac_only & arm64_only!)
	mac_cfg := PackageConfig{
		...cfg
		architecture: 'arm64'
	}
	mac_out := os.join_path(out, 'mac')
	written_mac := mac_cfg.materialize_macos_bundle(src, mac_out)!
	assert 'Dez.app/Contents/Resources/mac_only.dat' in written_mac
	assert 'Dez.app/Contents/Resources/arm64_only.dat' in written_mac
	assert os.read_file(os.join_path(mac_out, 'Dez.app', 'Contents', 'Resources', 'prompts',
		'default.txt'))! == 'hello'
}

// test_resource_packaging_rejects_missing_collision_lfs_and_escaping_symlink
// covers fail-closed negative cases.
fn test_resource_packaging_rejects_missing_collision_lfs_and_escaping_symlink() {
	root := make_bundler_test_dir('res-neg')!
	defer { os.rmdir_all(root) or {} }
	src := os.join_path(root, 'src')
	outside := os.join_path(root, 'outside')
	os.mkdir_all(src)!
	os.mkdir_all(outside)!
	os.write_file(os.join_path(src, 'a.txt'), 'alpha')!
	os.write_file(os.join_path(src, 'b.txt'), 'beta')!
	os.write_file(os.join_path(src, 'lfs.bin'), 'version https://git-lfs.github.com/spec/v1\noid sha256:4d7a214614ab2935c943f9e0ff69d22eadbb8f32b1258daaa5e2ca24d17e2393\nsize 12345\n')!
	os.write_file(os.join_path(outside, 'secret.txt'), 'top-secret')!

	// 1. Missing resource fails closed
	mut missing_err := ''
	resolve_resources(src, [ResourceEntry{
		src: 'does-not-exist.dat'
	}], 'linux', 'x86_64') or { missing_err = err.msg() }
	assert missing_err.contains('does not exist')

	// 2. Collision fails closed
	mut collision_err := ''
	resolve_resources(src, [
		ResourceEntry{
			src: 'a.txt'
			dst: 'same.txt'
		},
		ResourceEntry{
			src: 'b.txt'
			dst: 'same.txt'
		},
	], 'linux', 'x86_64') or { collision_err = err.msg() }
	assert collision_err.contains('collision')

	// 3. Unresolved Git LFS pointer fails closed
	assert is_git_lfs_pointer(os.join_path(src, 'lfs.bin'))!
	assert !is_git_lfs_pointer(os.join_path(src, 'a.txt'))!
	mut lfs_err := ''
	resolve_resources(src, [ResourceEntry{
		src: 'lfs.bin'
	}], 'linux', 'x86_64') or { lfs_err = err.msg() }
	assert lfs_err.contains('Git LFS pointer')

	// 4. Escaping symlink fails closed on POSIX
	$if !windows {
		os.symlink(os.join_path(outside, 'secret.txt'), os.join_path(src, 'escape.txt'))!
		mut sym_err := ''
		resolve_resources(src, [ResourceEntry{
			src: 'escape.txt'
		}], 'linux', 'x86_64') or { sym_err = err.msg() }
		assert sym_err.contains('escapes source directory')
	}
}

// test_target_aware_external_bin_resolution covers Linux, macOS, and Windows
// target-triple stripping, resolution, ambiguity, LFS rejection, and collisions.
fn test_target_aware_external_bin_resolution() {
	assert strip_target_triple('binaries/ffmpeg-x86_64-unknown-linux-gnu') == 'ffmpeg'
	assert strip_target_triple('binaries/ffprobe-aarch64-apple-darwin') == 'ffprobe'
	assert strip_target_triple('binaries/deno-x86_64-pc-windows-msvc.exe') == 'deno'
	assert canonical_external_bin_name('binaries/ffmpeg-x86_64-unknown-linux-gnu', 'linux') == 'ffmpeg'
	assert canonical_external_bin_name('binaries/deno-x86_64-pc-windows-msvc.exe', 'windows') == 'deno.exe'
	assert canonical_external_bin_name('binaries/ffmpeg', 'windows') == 'ffmpeg.exe'

	root := make_bundler_test_dir('ext-bins')!
	defer { os.rmdir_all(root) or {} }
	src := os.join_path(root, 'src')
	os.mkdir_all(os.join_path(src, 'binaries'))!
	os.write_file(os.join_path(src, 'binaries', 'ffmpeg-x86_64-unknown-linux-gnu'), 'lin-x64')!
	os.write_file(os.join_path(src, 'binaries', 'ffmpeg-aarch64-apple-darwin'), 'mac-arm64')!
	os.write_file(os.join_path(src, 'binaries', 'ffmpeg-x86_64-pc-windows-msvc.exe'), 'win-x64')!
	os.write_file(os.join_path(src, 'binaries', 'deno-x86_64-unknown-linux-gnu'), 'deno-lin')!
	os.write_file(os.join_path(src, 'binaries', 'deno-x86_64-unknown-linux-musl'), 'deno-musl')!
	os.write_file(os.join_path(src, 'binaries', 'lfsbin-x86_64-unknown-linux-gnu'), 'version https://git-lfs.github.com/spec/v1\noid sha256:0123456789abcdef\nsize 99\n')!

	// Resolves correct binary per target OS/arch
	lin := resolve_external_bin_for_target(src, 'binaries/ffmpeg', 'linux', 'amd64')!
	assert lin.canonical_name == 'ffmpeg'
	assert os.read_file(lin.src_abs)! == 'lin-x64'

	mac := resolve_external_bin_for_target(src, 'binaries/ffmpeg', 'macos', 'arm64')!
	assert mac.canonical_name == 'ffmpeg'
	assert os.read_file(mac.src_abs)! == 'mac-arm64'

	win := resolve_external_bin_for_target(src, 'binaries/ffmpeg', 'windows', 'x86_64')!
	assert win.canonical_name == 'ffmpeg.exe'
	assert os.read_file(win.src_abs)! == 'win-x64'

	// Ambiguous gnu + musl fails closed
	mut ambig_err := ''
	resolve_external_bin_for_target(src, 'binaries/deno', 'linux', 'x86_64') or {
		ambig_err = err.msg()
	}
	assert ambig_err.contains('ambiguous')

	// LFS pointer sidecar fails closed
	mut lfs_err := ''
	resolve_external_bin_for_target(src, 'binaries/lfsbin', 'linux', 'x86_64') or {
		lfs_err = err.msg()
	}
	assert lfs_err.contains('Git LFS pointer')

	// Collision with main binary fails closed
	mut col_err := ''
	resolve_external_bins_for_target(src, ['binaries/ffmpeg'], 'ffmpeg', 'linux', 'x86_64') or {
		col_err = err.msg()
	}
	assert col_err.contains('collision')
}

// test_macos_plist_merge_and_codesign_args covers Info.plist merging,
// identifier preservation, Assets.car, and ad-hoc vs identity codesign args.
fn test_macos_plist_merge_and_codesign_args() {
	root := make_bundler_test_dir('mac-parity')!
	defer { os.rmdir_all(root) or {} }
	src := os.join_path(root, 'src')
	out := os.join_path(root, 'out')
	os.mkdir_all(os.join_path(src, 'build'))!
	os.mkdir_all(os.join_path(src, 'macos'))!
	os.write_file(os.join_path(src, 'build', 'dez'), 'macho-bin')!
	os.write_file(os.join_path(src, 'macos', 'Assets.car'), 'compiled-car')!
	os.write_file(os.join_path(src, 'macos', 'extra.plist'), '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0">\n<dict>\n\t<key>NSMicrophoneUsageDescription</key>\n\t<string>Record audio notes</string>\n\t<key>CFBundleURLTypes</key>\n\t<array>\n\t\t<dict>\n\t\t\t<key>CFBundleURLName</key>\n\t\t\t<string>dez</string>\n\t\t</dict>\n\t</array>\n</dict>\n</plist>\n')!

	cfg := PackageConfig{
		name:                   'dez'
		version:                '2.1.0'
		binary:                 'build/dez'
		bundle_id:              'com.taoeffect.dez'
		assets_car:             'macos/Assets.car'
		info_plist_merge:       'macos/extra.plist'
		minimum_system_version: '13.0'
		copyright:              'Copyright 2026 Tao Effect'
		info_plist_extra:       {
			'LSUIElement': 'true'
		}
		adhoc_sign:             true
	}

	written := cfg.materialize_macos_bundle(src, out)!
	assert 'Dez.app/Contents/Resources/Assets.car' in written
	plist := os.read_file(os.join_path(out, 'Dez.app', 'Contents', 'Info.plist'))!
	assert plist.contains('<string>com.taoeffect.dez</string>')
	assert plist.contains('<key>LSMinimumSystemVersion</key>\n\t<string>13.0</string>')
	assert plist.contains('<key>NSHumanReadableCopyright</key>\n\t<string>Copyright 2026 Tao Effect</string>')
	assert plist.contains('<key>NSMicrophoneUsageDescription</key>\n\t<string>Record audio notes</string>')
	assert plist.contains('<key>CFBundleURLTypes</key>')
	assert plist.contains('<key>LSUIElement</key>\n\t<true/>')

	// Ad-hoc codesign args include `--options runtime` and never `--deep` (`PKG-5`).
	adhoc_args := build_codesign_args('/usr/bin/codesign', 'Dez.app', '-', '')!
	assert adhoc_args == ['/usr/bin/codesign', '--force', '--options', 'runtime', '--sign', '-',
		'Dez.app']

	// Developer ID codesign args include `--options runtime`, `--timestamp`, and `--entitlements` (no `--deep`).
	id_args := build_codesign_args('/usr/bin/codesign', 'Dez.app', 'Developer ID Application: Tao Effect',
		'entitlements.plist')!
	assert id_args == ['/usr/bin/codesign', '--force', '--options', 'runtime', '--timestamp', '--sign',
		'Developer ID Application: Tao Effect', '--entitlements', 'entitlements.plist', 'Dez.app']

	// Inside-out signing orders dylibs/frameworks -> external_bins (with per-binary entitlements) -> outer .app.
	os.mkdir_all(os.join_path(src, 'bin'))!
	os.write_file(os.join_path(src, 'bin', 'deno-aarch64-apple-darwin'), 'deno-bin')!
	os.write_file(os.join_path(src, 'macos', 'deno.entitlements'), '<plist/>')!
	os.write_file(os.join_path(src, 'macos', 'app.entitlements'), '<plist/>')!
	mac_with_bins := PackageConfig{
		name:                      'dez'
		version:                   '2.1.0'
		binary:                    'build/dez'
		bundle_id:                 'com.taoeffect.dez'
		external_bins:             ['bin/deno-aarch64-apple-darwin']
		entitlements:              'macos/app.entitlements'
		external_bin_entitlements: {
			'deno': 'macos/deno.entitlements'
		}
	}
	out2 := os.join_path(root, 'out2')
	mac_with_bins.materialize_macos_bundle(src, out2)!
	app_bundle := os.join_path(out2, 'Dez.app')
	os.mkdir_all(os.join_path(app_bundle, 'Contents', 'Frameworks', 'Sub.framework'))!
	os.write_file(os.join_path(app_bundle, 'Contents', 'Frameworks', 'libfoo.dylib'), 'dylib')!
	targets := collect_macos_inside_out_targets(app_bundle, src, mac_with_bins.external_bins,
		mac_with_bins.external_bin_entitlements, os.join_path(src, 'macos', 'app.entitlements'))!
	assert targets.len == 4
	assert targets[0].path.ends_with('libfoo.dylib') && targets[0].entitlements == ''
	assert targets[1].path.ends_with('Sub.framework') && targets[1].entitlements == ''
	assert targets[2].path.replace('\\', '/').ends_with('Contents/MacOS/deno')
		&& targets[2].entitlements.ends_with('deno.entitlements')
	assert targets[3].path == app_bundle && targets[3].entitlements.ends_with('app.entitlements')

	// `--format app` defaults to ad-hoc signing unless --no-sign (`PKG-4`).
	assert effective_macos_sign_identity('app', '', false, false) == '-'
	assert effective_macos_sign_identity('app', 'Dev ID', false, false) == 'Dev ID'
	assert effective_macos_sign_identity('app', 'Dev ID', true, true) == ''

	// Malformed plist merge fails closed
	mut bad_err := ''
	merge_info_plist(cfg.info_plist()!, '<plist><broken/></plist>', map[string]string{}) or {
		bad_err = err.msg()
	}
	assert bad_err.contains('<dict>')
}

fn test_resource_dirs_stage_across_rpm_nsis_msi_tarball_deb_macos() ! {
	root := make_bundler_test_dir('resource-dirs')!
	defer { os.rmdir_all(root) or {} }
	src := os.join_path(root, 'src')
	os.mkdir_all(os.join_path(src, 'build'))!
	os.mkdir_all(os.join_path(src, 'models', 'en'))!
	os.write_file(os.join_path(src, 'build', 'app'), 'elf-or-bin')!
	os.write_file(os.join_path(src, 'models', 'en', 'weights.bin'), 'model-bytes')!

	cfg := PackageConfig{
		name:          'resapp'
		version:       '1.0.0'
		binary:        'build/app'
		resource_dirs: [ResourceEntry{
			src: 'models'
			dst: 'ml/models'
		}]
	}

	// RPM spec + staging
	rpm_spec_txt := cfg.rpm_spec()!
	assert rpm_spec_txt.contains('/usr/lib/resapp/resources')
	rpm_out := os.join_path(root, 'rpm-out')
	rpm_written := cfg.materialize_rpm_staging(src, rpm_out)!
	assert 'SOURCES/resources/ml/models/en/weights.bin' in rpm_written
	assert os.read_file(os.join_path(rpm_out, 'SOURCES', 'resources', 'ml', 'models', 'en',
		'weights.bin'))! == 'model-bytes'

	// Tarball
	tar_out := os.join_path(root, 'tar-out')
	tar_file := cfg.build_tar_gz(src, tar_out)!
	assert os.is_file(tar_file)
	assert os.is_file(os.join_path(tar_out, 'tar-stage', 'resapp', 'resources', 'ml', 'models',
		'en', 'weights.bin'))

	// Windows bundle + NSIS + WiX MSI
	win_out := os.join_path(root, 'win-out')
	win_written := cfg.materialize_windows_bundle(src, win_out)!
	assert 'resources/ml/models/en/weights.bin' in win_written
	nsi := cfg.windows_nsis_script('setup.exe')!
	assert nsi.contains('File /r "resources\\*.*"')
	assert nsi.contains('RMDir /r "\$INSTDIR\\resources"')
	wxs := cfg.windows_wix_manifest_for_files('12345678-1234-1234-1234-123456789012',
		win_written.filter(it.starts_with('resources/')))!
	assert wxs.contains('<Directory Id="RESOURCESDIR" Name="resources">')
	assert wxs.contains('resources\\ml\\models\\en\\weights.bin')
	assert wxs.contains('<ComponentRef Id="ResComp_0"/>')
}

fn test_ios_arch_to_v_arch_mapping() {
	assert normalize_ios_arch('x86_64') == 'x86_64'
	assert normalize_ios_arch('amd64') == 'x86_64'
	assert normalize_ios_arch('arm64') == 'arm64'
	assert ios_v_arch('x86_64') == 'amd64'
	assert ios_v_arch('amd64') == 'amd64'
	assert ios_v_arch('arm64') == 'arm64'
}
