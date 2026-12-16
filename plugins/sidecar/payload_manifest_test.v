module sidecar

import os
import time

fn make_payload(name string) !(string, string) {
	base := os.join_path(os.temp_dir(), 'vulpi_payload_${name}_${os.getpid()}')
	os.rmdir_all(base) or {}
	payload := os.join_path(base, 'payload')
	os.mkdir_all(os.join_path(payload, 'lib'))!
	os.write_file(os.join_path(payload, 'run.exe'), '#!/bin/sh\necho ok\n')!
	os.write_file(os.join_path(payload, 'lib', 'helper.txt'), 'helper')!
	return base, payload
}

fn write_manifest(base string, payload string) !(string, string) {
	text := generate_payload_manifest(payload, '')!
	path := os.join_path(base, 'payload.manifest')
	os.write_file(path, text)!
	return path, compute_file_sha256(path)!
}

fn test_parse_payload_manifest_rejects_bad_input() {
	good := '${'a'.repeat(64)}  lib/x.so\n'
	entries := parse_payload_manifest(good)!
	assert entries.len == 1
	assert entries[0].path == 'lib/x.so'
	for bad in ['', '# only comment\n', 'zz  a\n', '${'a'.repeat(64)}  ../etc/passwd\n',
		'${'a'.repeat(64)}  /abs\n', '${'a'.repeat(64)}  a\\b\n',
		'${'a'.repeat(64)}  a\n${'b'.repeat(64)}  a\n', '${'a'.repeat(64)}  a//b\n'] {
		mut failed := false
		parse_payload_manifest(bad) or { failed = true }
		assert failed, 'expected rejection for: ${bad}'
	}
}

fn test_verify_payload_manifest_detects_tamper_missing_and_extra() {
	base, payload := make_payload('verify')!
	defer { os.rmdir_all(base) or {} }
	text := generate_payload_manifest(payload, '')!
	entries := parse_payload_manifest(text)!
	verify_payload_manifest(payload, entries, '')!

	os.write_file(os.join_path(payload, 'lib', 'helper.txt'), 'evil')!
	mut tampered := false
	verify_payload_manifest(payload, entries, '') or { tampered = true }
	assert tampered
	os.write_file(os.join_path(payload, 'lib', 'helper.txt'), 'helper')!
	verify_payload_manifest(payload, entries, '')!

	os.write_file(os.join_path(payload, 'extra.js'), 'x')!
	mut extra := false
	verify_payload_manifest(payload, entries, '') or { extra = true }
	assert extra
	os.rm(os.join_path(payload, 'extra.js'))!

	os.rm(os.join_path(payload, 'run.exe'))!
	mut missing := false
	verify_payload_manifest(payload, entries, '') or { missing = true }
	assert missing
}

$if !windows {
	fn test_verify_payload_manifest_rejects_symlinks() {
		base, payload := make_payload('symlink')!
		defer { os.rmdir_all(base) or {} }
		entries := parse_payload_manifest(generate_payload_manifest(payload, '')!)!
		os.symlink('/etc/hostname', os.join_path(payload, 'link')) or { return }
		mut failed := false
		verify_payload_manifest(payload, entries, '') or { failed = true }
		assert failed
	}
}

fn test_register_profile_verifies_payload_manifest() {
	base, payload := make_payload('register')!
	defer { os.rmdir_all(base) or {} }
	manifest, digest := write_manifest(base, payload)!
	exe := os.join_path(payload, 'run.exe')

	mut reg := Registry{}
	reg.register_profile(SidecarProfile{
		name:                    'ok'
		executable:              exe
		payload_dir:             payload
		payload_manifest:        manifest
		payload_manifest_sha256: digest
	})!
	summaries := reg.list_profiles()
	assert summaries.len == 1
	assert summaries[0].payload_verified

	// Wrong manifest pin.
	mut bad_pin := false
	reg.register_profile(SidecarProfile{
		name:                    'bad-pin'
		executable:              exe
		payload_dir:             payload
		payload_manifest:        manifest
		payload_manifest_sha256: '0'.repeat(64)
	}) or { bad_pin = true }
	assert bad_pin

	// Partial configuration is refused.
	mut partial := false
	reg.register_profile(SidecarProfile{
		name:             'partial'
		executable:       exe
		payload_dir:      payload
		payload_manifest: manifest
	}) or { partial = true }
	assert partial

	// Executable outside the payload directory is refused.
	outside := os.join_path(base, 'outside.exe')
	os.write_file(outside, 'x')!
	mut outside_failed := false
	reg.register_profile(SidecarProfile{
		name:                    'outside'
		executable:              outside
		payload_dir:             payload
		payload_manifest:        manifest
		payload_manifest_sha256: digest
	}) or { outside_failed = true }
	assert outside_failed

	// Tampered payload file is refused at registration.
	os.write_file(os.join_path(payload, 'lib', 'helper.txt'), 'evil')!
	mut tampered := false
	reg.register_profile(SidecarProfile{
		name:                    'tampered'
		executable:              exe
		payload_dir:             payload
		payload_manifest:        manifest
		payload_manifest_sha256: digest
	}) or { tampered = true }
	assert tampered
}

fn test_manifest_inside_payload_dir_is_not_reported_as_unlisted() {
	base, payload := make_payload('inside')!
	defer { os.rmdir_all(base) or {} }
	manifest := os.join_path(payload, 'payload.manifest')
	os.write_file(manifest, generate_payload_manifest(payload, 'payload.manifest')!)!
	digest := compute_file_sha256(manifest)!
	mut reg := Registry{}
	reg.register_profile(SidecarProfile{
		name:                    'inside'
		executable:              os.join_path(payload, 'run.exe')
		payload_dir:             payload
		payload_manifest:        manifest
		payload_manifest_sha256: digest
	})!
}

fn test_verified_digest_cache_hits_and_clear() {
	clear_verified_digest_cache()
	base, payload := make_payload('cache_hit')!
	defer { os.rmdir_all(base) or {} }
	text := generate_payload_manifest(payload, '')!
	entries := parse_payload_manifest(text)!

	verify_payload_manifest(payload, entries, '')!
	hits1, misses1, count1 := verified_digest_cache_stats()
	assert hits1 == 0
	assert misses1 == u64(entries.len)
	assert count1 == entries.len

	// Second verification with unchanged files should be 100% cache hits.
	verify_payload_manifest(payload, entries, '')!
	hits2, misses2, _ := verified_digest_cache_stats()
	assert hits2 == u64(entries.len)
	assert misses2 == misses1

	// Clearing the cache forces a full re-hash on the next verification.
	clear_verified_digest_cache()
	verify_payload_manifest(payload, entries, '')!
	hits3, misses3, _ := verified_digest_cache_stats()
	assert hits3 == 0
	assert misses3 == u64(entries.len)
}

fn test_verified_digest_cache_invalidates_on_same_size_tamper() {
	clear_verified_digest_cache()
	base, payload := make_payload('cache_tamper')!
	defer { os.rmdir_all(base) or {} }
	helper := os.join_path(payload, 'lib', 'helper.txt')
	digest := compute_file_sha256(helper)!

	verify_file_sha256(helper, digest)!
	verify_file_sha256(helper, digest)!
	hits_before, _, _ := verified_digest_cache_stats()
	assert hits_before == 1

	// Overwrite with identical byte length ("helper" -> "xxxxxx").
	// Wait past one ~15.6ms NTFS file-time tick so file mtime advances on Windows too.
	time.sleep(25 * time.millisecond)
	os.write_file(helper, 'xxxxxx')!
	mut tampered := false
	verify_file_sha256(helper, digest) or { tampered = true }
	assert tampered
}

fn test_verified_digest_cache_invalidates_on_mtime_change() {
	clear_verified_digest_cache()
	base, payload := make_payload('cache_mtime')!
	defer { os.rmdir_all(base) or {} }
	helper := os.join_path(payload, 'lib', 'helper.txt')
	digest := compute_file_sha256(helper)!

	verify_file_sha256(helper, digest)!
	_, misses1, _ := verified_digest_cache_stats()
	assert misses1 == 1

	// Alter mtime without changing content: cache must miss and re-verify.
	os.utime(helper, 1700000000, 1700000000)!
	verify_file_sha256(helper, digest)!
	hits2, misses2, _ := verified_digest_cache_stats()
	assert hits2 == 0
	assert misses2 == 2
}

$if !windows {
	fn test_verified_digest_cache_invalidates_on_inode_swap_and_rejects_symlink() {
		clear_verified_digest_cache()
		base, payload := make_payload('cache_inode')!
		defer { os.rmdir_all(base) or {} }
		helper := os.join_path(payload, 'lib', 'helper.txt')
		digest := compute_file_sha256(helper)!

		verify_file_sha256(helper, digest)!
		_, misses1, _ := verified_digest_cache_stats()
		assert misses1 == 1

		// Atomic rename replaces inode with identical content; must miss cache.
		tmp_file := os.join_path(payload, 'lib', 'helper.tmp')
		os.write_file(tmp_file, 'helper')!
		os.mv(tmp_file, helper)!
		verify_file_sha256(helper, digest)!
		hits2, misses2, _ := verified_digest_cache_stats()
		assert hits2 == 0
		assert misses2 == 2

		// Replacing the verified file with a symlink must fail closed via O_NOFOLLOW.
		target := os.join_path(base, 'real_target.txt')
		os.write_file(target, 'helper')!
		os.rm(helper)!
		os.symlink(target, helper)!
		mut rejected := false
		verify_file_sha256(helper, digest) or { rejected = true }
		assert rejected
	}
}

fn test_verify_payload_manifest_parallel_large_tree() {
	clear_verified_digest_cache()
	base := os.join_path(os.temp_dir(), 'vulpi_payload_parallel_${os.getpid()}')
	os.rmdir_all(base) or {}
	defer { os.rmdir_all(base) or {} }
	payload := os.join_path(base, 'payload')
	os.mkdir_all(os.join_path(payload, 'chunks'))!
	for i in 0 .. 32 {
		os.write_file(os.join_path(payload, 'chunks', 'f_${i:02}.dat'), 'payload-chunk-${i}')!
	}
	text := generate_payload_manifest(payload, '')!
	entries := parse_payload_manifest(text)!
	assert entries.len == 32

	// Cold parallel verification populates cache.
	verify_payload_manifest(payload, entries, '')!
	hits1, misses1, count1 := verified_digest_cache_stats()
	assert hits1 == 0
	assert misses1 == 32
	assert count1 == 32

	// Warm parallel verification hits cache for all 32 files.
	verify_payload_manifest(payload, entries, '')!
	hits2, misses2, _ := verified_digest_cache_stats()
	assert hits2 == 32
	assert misses2 == 32

	// Tampering one file in the parallel set fails closed.
	os.write_file(os.join_path(payload, 'chunks', 'f_19.dat'), 'tampered-chunk-19')!
	mut failed := false
	verify_payload_manifest(payload, entries, '') or { failed = true }
	assert failed
}
