module webview

import os
import vulpi.capabilities

// test_convert_file_src_unicode_windows_and_security verifies path-to-URL encoding.
fn test_convert_file_src_unicode_windows_and_security() {
	u_posix := convert_file_src('/tmp/my media/café song.mp3', 'asset')!
	assert u_posix == 'asset://localhost/tmp/my%20media/caf%C3%A9%20song.mp3'

	u_win := convert_file_src('C:\\Users\\Alice\\My Video.mp4', 'asset')!
	assert u_win.starts_with('asset://localhost/C%3A/Users/Alice/My%20Video.mp4')

	for bad_scheme in ['http', 'https', 'file', 'javascript', 'data', 'vulpi'] {
		convert_file_src('/tmp/a.txt', bad_scheme) or { continue }
		assert false, 'expected forbidden protocol ${bad_scheme} to fail'
	}
}

// test_asset_registry_grant_range_streaming_and_revocation verifies end-to-end AssetRegistry.
fn test_asset_registry_grant_range_streaming_and_revocation() {
	tmp := os.join_path(os.temp_dir(), 'vulpi_asset_reg_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp)!
	defer { os.rmdir_all(tmp) or {} }

	media_path := os.join_path(tmp, 'clip.mp4')
	os.write_file(media_path, '0123456789ABCDEF')!

	mut grants := capabilities.new_grant_registry()
	mut reg := new_asset_registry()
	reg.attach_grants(grants, true)

	// Without a grant, registration fails closed.
	reg.register_asset(path: media_path) or {
		assert err.msg().contains('grant denied')
		_ := grants.grant(path: media_path, mode: .read, webview_id: 'main')!
		asset := reg.register_asset(path: media_path, webview_id: 'main')!
		assert asset.url.starts_with('asset://localhost/')
		assert asset.mime_type == 'video/mp4'
		assert asset.size == 16

		mut proto := new_protocol_registry()
		reg.install(mut proto, 'asset')!

		// 206 Partial Content stream request (no full RAM buffering).
		r206 := proto.resolve_request(ProtocolRequest{
			uri:    asset.url
			method: 'GET'
			range:  'bytes=4-9'
		})!
		assert r206.status == 206
		assert r206.headers['Content-Range'] == 'bytes 4-9/16'
		assert r206.file_path != ''
		slice := read_protocol_file_slice(r206.file_path, r206.range_start, r206.range_end)!
		assert slice.bytestr() == '456789'

		// Revocation immediately blocks further asset reads (403).
		assert reg.revoke(asset.url)
		r403 := proto.resolve_request(ProtocolRequest{
			uri:    asset.url
			method: 'GET'
		})!
		assert r403.status == 403
		return
	}
	assert false, 'expected ungranted asset registration to fail closed'
}

// test_large_file_range_math_over_1gib verifies u64 Range math > 1 GiB without buffering.
fn test_large_file_range_math_over_1gib() {
	five_gib := u64(5) * 1024 * 1024 * 1024
	start, end := parse_byte_range('bytes=4294967296-4294968319', five_gib)!
	assert start == u64(4294967296)
	assert end == u64(4294968319)
}

fn asset_test_dir(name string) !string {
	tmp := os.join_path(os.temp_dir(), 'vulpi_asset_${name}_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp)!
	return tmp
}

fn asset_get(mut reg AssetRegistry, url string) !ProtocolResponse {
	mut proto := new_protocol_registry()
	reg.install(mut proto, 'asset')!
	return proto.resolve_request(ProtocolRequest{
		uri:    url
		method: 'GET'
	})
}

fn asset_status(mut reg AssetRegistry, url string) !int {
	res := asset_get(mut reg, url)!
	return res.status
}

// test_asset_serve_rejects_file_replaced_after_registration verifies that a file
// swapped for a different file at the same path is denied at serve time.
fn test_asset_serve_rejects_file_replaced_after_registration() {
	// The portable stat API exposes no stable file id on Windows.
	$if windows {
		return
	}
	tmp := asset_test_dir('replace')!
	defer { os.rmdir_all(tmp) or {} }
	p := os.join_path(tmp, 'a.txt')
	os.write_file(p, 'original')!
	mut reg := new_asset_registry()
	asset := reg.register_asset(path: p)!
	assert asset_status(mut reg, asset.url)! == 200

	// Keep the old inode alive so the new file cannot reuse it.
	keep := os.join_path(tmp, 'keep.txt')
	os.mv(p, keep)!
	os.write_file(p, 'replacement')!
	assert asset_status(mut reg, asset.url)! == 403
}

// test_asset_serve_rejects_symlink_swap verifies a regular file replaced by a
// symlink to another file is denied at serve time.
fn test_asset_serve_rejects_symlink_swap() {
	$if windows {
		return
	}
	tmp := asset_test_dir('symlink')!
	defer { os.rmdir_all(tmp) or {} }
	p := os.join_path(tmp, 'a.txt')
	secret := os.join_path(tmp, 'secret.txt')
	os.write_file(p, 'original')!
	os.write_file(secret, 'secret')!
	mut reg := new_asset_registry()
	asset := reg.register_asset(path: p)!
	assert asset_status(mut reg, asset.url)! == 200

	os.rm(p)!
	os.symlink(secret, p)!
	assert asset_status(mut reg, asset.url)! == 403
}

// test_asset_serve_rejects_non_regular_replacement verifies a directory or
// removed file at the registered path is denied.
fn test_asset_serve_rejects_non_regular_replacement() {
	tmp := asset_test_dir('nonreg')!
	defer { os.rmdir_all(tmp) or {} }
	p := os.join_path(tmp, 'a.txt')
	os.write_file(p, 'original')!
	mut reg := new_asset_registry()
	asset := reg.register_asset(path: p)!
	os.rm(p)!
	assert asset_status(mut reg, asset.url)! == 403
	os.mkdir(p)!
	assert asset_status(mut reg, asset.url)! == 403
}

// test_asset_registration_records_identity verifies identity capture.
fn test_asset_registration_records_identity() {
	tmp := asset_test_dir('ident')!
	defer { os.rmdir_all(tmp) or {} }
	p := os.join_path(tmp, 'a.txt')
	os.write_file(p, 'x')!
	mut reg := new_asset_registry()
	asset := reg.register_asset(path: p)!
	info := os.stat(os.real_path(p))!
	assert asset.inode == info.inode
	assert asset.dev == info.dev
}

// test_clean_protocol_path_and_range_edges covers hardening edge cases.
fn test_clean_protocol_path_and_range_edges() {
	bad_paths := ['/a/../b', '..', 'a\\b', 'a\0b']
	bad_encoded := ['/a/%2e%2e/b', '/a/%2E%2E/b', '/a/%252e%252e/b']
	for bad in bad_paths {
		if out := clean_protocol_path(bad) {
			assert !out.split('/').contains('..'), 'unexpected pass for ${bad}'
			assert !bad.contains('\\') && !bad.contains('\0')
		}
	}
	for bad in bad_encoded {
		if out := clean_protocol_path(bad) {
			assert !out.split('/').contains('..'), 'unexpected pass for ${bad}'
		}
	}
	bad_ranges_a := ['bytes=0-1,2-3', 'bytes=5-2', 'bytes=-0', 'bytes=', 'bytes=-']
	bad_ranges_b := ['items=0-1', 'bytes=a-b', 'bytes=+1-2', 'bytes=1-2-3']
	bad_ranges_c := ['bytes=99999999999999999999-', 'bytes=0-99999999999999999999999']
	mut bad_ranges := []string{}
	bad_ranges << bad_ranges_a
	bad_ranges << bad_ranges_b
	bad_ranges << bad_ranges_c
	for bad in bad_ranges {
		if s, e := parse_byte_range(bad, 100) {
			// Only the over-large end bound may clamp; nothing may exceed total.
			assert e < 100 && s <= e, 'range ${bad} yielded ${s}-${e}'
		}
	}
	parse_byte_range('bytes=0-1', 0) or { return }
	assert false, 'range on empty resource must fail'
}

fn test_asset_registry_posix_backslash_missing_404_and_dotfiles_symlinks() ! {
	$if windows {
		return
	}
	tmp := asset_test_dir('sch7_8_16')!
	defer { os.rmdir_all(tmp) or {} }

	mut grants := capabilities.new_grant_registry()
	_ := grants.grant(path: tmp, mode: .dir_read, webview_id: '')!

	// SCH-8: Missing file inside a granted folder returns 404 (not 403).
	mut reg := new_asset_registry()
	reg.attach_grants(grants, true)
	missing_url := convert_file_src(os.join_path(tmp, 'does-not-exist.txt'), 'asset')!
	missing_resp := asset_get(mut reg, missing_url)!
	assert missing_resp.status == 404

	// SCH-7: `%5C` (`\`) in POSIX filename is preserved, not treated as traversal/separator.
	bs_path := '${tmp}/foo\\bar.txt'
	os.write_file(bs_path, 'backslash-ok')!
	bs_url := convert_file_src(bs_path, 'asset')!
	assert bs_url.contains('foo%5Cbar.txt')
	bs_resp := asset_get(mut reg, bs_url)!
	assert bs_resp.status == 200
	assert bs_resp.headers['Access-Control-Expose-Headers'] == 'Content-Range, Accept-Ranges, Content-Length, Content-Type, X-Vulpi-Error-Code'

	// SCH-16: dotfiles & symlinks parameterized by AssetRegistryConfig.
	dot_path := os.join_path(tmp, '.hidden.txt')
	os.write_file(dot_path, 'secret-dot')!
	dot_url := convert_file_src(dot_path, 'asset')!
	assert asset_status(mut reg, dot_url)! == 403

	sym_target := os.join_path(tmp, 'real.txt')
	os.write_file(sym_target, 'real-target')!
	sym_path := os.join_path(tmp, 'link.txt')
	os.symlink(sym_target, sym_path)!
	sym_url := convert_file_src(sym_path, 'asset')!
	assert asset_status(mut reg, sym_url)! == 403

	reg.set_config(AssetRegistryConfig{
		allow_dotfiles:  true
		follow_symlinks: true
		missing_status:  404
		sniff_mime:      true
	})
	assert asset_status(mut reg, dot_url)! == 200
	assert asset_status(mut reg, sym_url)! == 200
}

fn test_asset_registry_child_frame_rejection_and_newline_paths() ! {
	tmp := asset_test_dir('sec10_web14')!
	defer { os.rmdir_all(tmp) or {} }

	// WEB-14: Legal POSIX filenames with \n and \r encode and decode cleanly; NUL still rejected.
	sample_nl := os.join_path(tmp, 'line\nbreak\r.txt')
	nl_url := convert_file_src(sample_nl, 'asset')!
	assert nl_url.contains('%0A')
	assert nl_url.contains('%0D')

	decoded_nl := decode_asset_uri_path('/tmp/line%0Abreak%0D.txt')!
	assert decoded_nl.ends_with('line\nbreak\r.txt')

	mut nul_rejected := false
	convert_file_src('/tmp/bad\0file.txt', 'asset') or {
		assert err.msg().contains('null byte')
		nul_rejected = true
	}
	assert nul_rejected

	// Windows NTFS forbids \n and \r in filenames on disk, so only write sample_nl on non-Windows.
	mut reg_path := ''
	$if !windows {
		reg_path = sample_nl
	} $else {
		reg_path = os.join_path(tmp, 'normal.txt')
	}
	os.write_file(reg_path, 'nl-ok')!

	mut reg := new_asset_registry()
	asset := reg.register_asset(path: reg_path)!
	mut proto := new_protocol_registry()
	reg.install(mut proto, 'asset')!
	ok := proto.resolve_request(ProtocolRequest{
		uri:            asset.url
		method:         'GET'
		frame_kind:     .main
		request_origin: 'vulpi://app'
	})!
	assert ok.status == 200

	// SEC-10: Child frame, Sec-Fetch-Dest: iframe, opaque origin, and untrusted origin return 403.
	child_resp := proto.resolve_request(ProtocolRequest{
		uri:        asset.url
		method:     'GET'
		frame_kind: .child
	})!
	assert child_resp.status == 403

	iframe_hdr := proto.resolve_request(ProtocolRequest{
		uri:     asset.url
		method:  'GET'
		headers: {
			'Sec-Fetch-Dest': 'iframe'
		}
	})!
	assert iframe_hdr.status == 403

	evil_orig := proto.resolve_request(ProtocolRequest{
		uri:            asset.url
		method:         'GET'
		request_origin: 'https://evil.example'
	})!
	assert evil_orig.status == 403

	opaque_orig := proto.resolve_request(ProtocolRequest{
		uri:            asset.url
		method:         'GET'
		request_origin: 'null'
	})!
	assert opaque_orig.status == 403

	// Opt-in allow_child_frame_assets allows child frames when explicitly desired.
	reg.set_config(AssetRegistryConfig{
		allow_child_frame_assets: true
	})
	opt_in_child := proto.resolve_request(ProtocolRequest{
		uri:        asset.url
		method:     'GET'
		frame_kind: .child
	})!
	assert opt_in_child.status == 200
}
