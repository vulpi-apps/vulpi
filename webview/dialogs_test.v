module webview

import os
import vulpi.capabilities

fn test_dialog_defaults() {
	opts := DialogOptions{}
	opts.validate()!
	assert opts.kind == .open_file
	assert opts.title == ''
	assert opts.confirm_overwrite
}

fn test_dialog_rejects_embedded_nul() {
	pick_path(DialogOptions{ title: 'bad\x00title' }) or {
		assert err is InvalidConfigError
		return
	}
	assert false
}

fn test_dialog_rejects_long_title() {
	DialogOptions{ title: 'a'.repeat(4097) }.validate() or {
		assert err is InvalidConfigError
		return
	}
	assert false
}

fn test_dialog_kind_wire_values() {
	assert int(DialogKind.open_file) == 0
	assert int(DialogKind.save_file) == 1
	assert int(DialogKind.folder) == 2
}

fn test_dialog_filters_and_message_validation() {
	spec := encode_dialog_filters([
		FileFilter{
			name:       'Audio'
			extensions: ['.mp3', 'WAV']
		},
		FileFilter{
			name:       'Documents'
			extensions: ['pdf', 'md']
		},
	])!
	assert spec == 'Audio|mp3,wav\nDocuments|pdf,md'

	DialogOptions{
		title:        'Export'
		default_path: '/tmp'
		default_name: 'track.mp3'
		filters:      [
			FileFilter{
				name:       'Bad|Name'
				extensions: ['mp3']
			},
		]
	}.validate() or {
		assert err is InvalidConfigError
		return
	}
	assert false
}

fn test_dialog_default_name_rejects_traversal() {
	DialogOptions{
		kind:         .save_file
		default_name: '../escape.txt'
	}.validate() or {
		assert err is InvalidConfigError
		return
	}
	assert false
}

fn test_message_dialog_validation_and_grant_helper() {
	MessageDialogOptions{
		kind:         .confirm
		buttons:      .yes_no
		title:        'Confirm Export'
		message:      'Overwrite existing file?'
		ok_label:     'Overwrite'
		cancel_label: 'Keep'
	}.validate()!

	mut grants := capabilities.new_grant_registry()
	issued := grants.grant_dialog_paths(['/tmp/out.mp3'], .read_write, 'main', false)!
	assert issued.len == 1
	assert grants.check('/tmp/out.mp3', .write, 'main')
}

fn test_save_dialog_default_dir_and_test_overrides() {
	assert resolve_save_dialog_dir('', '/home/u/Documents', '/home/u') == '/home/u/Documents'
	assert resolve_save_dialog_dir('', '', '/home/u') == '/home/u'
	assert resolve_save_dialog_dir('/tmp/exports', '/home/u/Documents', '/home/u') == '/tmp/exports'
	assert default_save_dialog_dir() != ''

	// Release builds without automation must ignore test dialog overrides.
	assert !dialog_test_mode_allowed_with(false, false, '', '')
	$if (prod || vulpi_release ?) && !vulpi_allow_automation ? {
		assert !dialog_test_mode_allowed_with(false, true, '', '')
		assert !dialog_test_mode_allowed_with(false, false, '1', '')
		assert !dialog_test_mode_allowed_with(false, false, '', 'true')
		assert !dialog_test_mode_allowed_with(true, false, '', '')
	} $else {
		assert dialog_test_mode_allowed_with(false, true, '', '')
		assert dialog_test_mode_allowed_with(false, false, '1', '')
		assert dialog_test_mode_allowed_with(false, false, '', 'true')
		assert dialog_test_mode_allowed_with(true, false, '', '')
	}
	// SEC-2: Release builds without -d vulpi_allow_automation reject all test/automation overrides.
	assert !dialog_test_mode_allowed_with_release(true, false, true, true, '1', '1')
	assert dialog_test_mode_allowed_with_release(true, true, false, false, '1', '')

	$if !(prod || vulpi_release ?) || vulpi_allow_automation ? {
		old_resp := os.getenv('VULPI_TEST_DIALOG_RESPONSE')
		defer {
			if old_resp == '' {
				os.unsetenv('VULPI_TEST_DIALOG_RESPONSE')
			} else {
				os.setenv('VULPI_TEST_DIALOG_RESPONSE', old_resp, true)
			}
			set_dialog_test_hook(none)
			set_message_dialog_test_hook(none)
		}

		os.setenv('VULPI_TEST_DIALOG_RESPONSE', '/tmp/mock-save.mp4', true)
		res := pick_path(DialogOptions{ kind: .save_file, default_name: 'out.mp4' })!
		assert !res.cancelled
		assert res.path == '/tmp/mock-save.mp4'
		assert res.paths == ['/tmp/mock-save.mp4']

		os.setenv('VULPI_TEST_DIALOG_RESPONSE', 'cancel', true)
		cancelled := pick_path(DialogOptions{ kind: .open_file })!
		assert cancelled.cancelled
		assert cancelled.path == ''

		os.setenv('VULPI_TEST_DIALOG_RESPONSE', '["/tmp/a.txt","/tmp/b.txt"]', true)
		multi := pick_path(DialogOptions{ kind: .open_file, multiple: true })!
		assert multi.paths == ['/tmp/a.txt', '/tmp/b.txt']

		os.setenv('VULPI_TEST_DIALOG_RESPONSE', 'yes', true)
		msg_res := show_message_dialog(MessageDialogOptions{
			kind:    .confirm
			buttons: .yes_no
			title:   'Confirm'
			message: 'Proceed?'
		})!
		assert msg_res.confirmed
		assert msg_res.button == 'yes'

		set_dialog_test_hook(DialogTestHook(fn (opts DialogOptions) !DialogResult {
			return DialogResult{
				path:  '/tmp/hook-${opts.default_name}'
				paths: ['/tmp/hook-${opts.default_name}']
			}
		}))
		hooked := pick_path(DialogOptions{ kind: .save_file, default_name: 'clip.wav' })!
		assert hooked.path == '/tmp/hook-clip.wav'

		// #232: default_path with filename splits into folder + default_name for save dialogs.
		set_dialog_test_hook(DialogTestHook(fn (opts DialogOptions) !DialogResult {
			return DialogResult{
				path:  '${opts.default_path}|${opts.default_name}'
				paths: ['${opts.default_path}|${opts.default_name}']
			}
		}))
		split_res := pick_path(DialogOptions{
			kind:         .save_file
			default_path: '/tmp/report.pdf'
		})!
		assert split_res.path == '/tmp|report.pdf'

		// Explicit default_name is preserved while default_path directory is extracted.
		explicit_res := pick_path(DialogOptions{
			kind:         .save_file
			default_path: '/tmp/other.pdf'
			default_name: 'custom.pdf'
		})!
		assert explicit_res.path == '/tmp|custom.pdf'
	}

	// Pure cross-platform save path splitting (POSIX and Windows paths).
	d1, n1 := resolve_save_dialog_target('/tmp/report.pdf', '', false)
	assert d1 == '/tmp' && n1 == 'report.pdf'
	d2, n2 := resolve_save_dialog_target('/tmp/report.pdf', 'override.pdf', false)
	assert d2 == '/tmp' && n2 == 'override.pdf'
	d3, n3 := resolve_save_dialog_target('/tmp', '', true)
	assert d3 == '/tmp' && n3 == ''
	d4, n4 := resolve_save_dialog_target('/tmp/', '', false)
	assert d4 == '/tmp/' && n4 == ''
	d5, n5 := resolve_save_dialog_target('C:\\Users\\Alice\\report.pdf', '', false)
	assert d5 == 'C:\\Users\\Alice' && n5 == 'report.pdf'
	d6, n6 := resolve_save_dialog_target('C:\\report.pdf', '', false)
	assert d6 == 'C:\\' && n6 == 'report.pdf'
	d7, n7 := resolve_save_dialog_target('/report.pdf', '', false)
	assert d7 == '/' && n7 == 'report.pdf'
	d8, n8 := resolve_save_dialog_target('report.pdf', '', false)
	assert d8 == '' && n8 == 'report.pdf'
}
