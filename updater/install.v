// Update staging, atomic binary/bundle replacement (Unix binary, macOS .app,
// Windows locked-exe helper swap), and crash-recovery automatic rollback
// markers for vulpi.updater.
module updater

import crypto.sha256
import encoding.hex
import json2
import os
import time

// rollback_marker_file is the crash-recovery marker file name inside `state_dir`.
pub const rollback_marker_file = 'rollback.json'

// StagedUpdate describes a SHA-256-verified update artifact ready to apply.
pub struct StagedUpdate {
pub:
	// artifact_path is the staged verified binary or `.app` bundle path.
	artifact_path string
	// version is the target update version.
	version string
	// sha256 is the verified SHA-256 digest (for file artifacts) or `'dir'` for bundles.
	sha256 string
	// is_bundle marks whether the staged artifact is a directory (e.g. `.app`).
	is_bundle bool
}

// RollbackMarker records an in-flight update awaiting post-launch health
// confirmation so a crash before `confirm_update_healthy` triggers rollback.
pub struct RollbackMarker {
pub:
	// previous_version is the version running before the update.
	previous_version string
	// new_version is the newly installed version.
	new_version string
	// target_path is the installed binary or `.app` bundle path.
	target_path string
	// backup_path is the preserved previous binary or `.app` bundle path.
	backup_path string
	// pending_verify is true until `confirm_update_healthy` clears it.
	pending_verify bool
	// boot_attempts counts launches attempted under `pending_verify`.
	boot_attempts int
	// max_boot_attempts bounds retries before automatic rollback triggers.
	max_boot_attempts int = 1
	// created_at_unix is the Unix timestamp when staging/swap ran.
	created_at_unix i64
}

// RollbackRecoveryResult summarizes startup rollback inspection.
pub struct RollbackRecoveryResult {
pub:
	// had_pending_marker reports whether `rollback.json` was present.
	had_pending_marker bool
	// rolled_back reports whether the previous version was restored.
	rolled_back bool
	// restored_version is `previous_version` when `rolled_back` is true.
	restored_version string
	// detail describes the action taken.
	detail string
}

// WindowsSwapPlan describes the detached helper swap command for a locked `.exe`.
pub struct WindowsSwapPlan {
pub:
	// helper_script is the PowerShell/batch helper script path.
	helper_script string
	// script_body is the helper script content.
	script_body string
	// target_exe is the locked destination `.exe` path.
	target_exe string
	// staged_exe is the verified staged `.exe` path.
	staged_exe string
	// backup_exe is the backup `.exe` path used for rollback.
	backup_exe string
	// command is the argv command to launch the detached helper.
	command []string
}

// stage_update verifies `artifact_path` against `expected_sha256` and copies
// it into `staging_dir` so replacement can occur atomically.
pub fn stage_update(artifact_path string, staging_dir string, version string, expected_sha256 string) !StagedUpdate {
	if !is_semver(version) {
		return error('updater.install: version "${version}" is not semver-ish')
	}
	if !os.exists(artifact_path) {
		return error('updater.install: artifact not found: ${artifact_path}')
	}
	os.mkdir_all(staging_dir)!
	if os.is_dir(artifact_path) {
		staged_dir := os.join_path(staging_dir, os.base(artifact_path))
		if os.exists(staged_dir) {
			os.rmdir_all(staged_dir)!
		}
		os.cp_all(artifact_path, staged_dir, true)!
		return StagedUpdate{
			artifact_path: staged_dir
			version:       version
			sha256:        'dir'
			is_bundle:     true
		}
	}
	want_hash := expected_sha256.trim_space().to_lower()
	staged_file := os.join_path(staging_dir, os.base(artifact_path))
	if os.exists(staged_file) {
		os.rm(staged_file)!
	}
	mut src := os.open(artifact_path)!
	defer { src.close() }
	mut dst := os.create(staged_file)!
	mut hasher := sha256.new()
	mut buf := []u8{len: 65536}
	for {
		n := src.read(mut buf) or { break }
		if n <= 0 {
			break
		}
		dst.write(buf[..n]) or {
			dst.close()
			os.rm(staged_file) or {}
			return err
		}
		hasher.write(buf[..n]) or {
			dst.close()
			os.rm(staged_file) or {}
			return err
		}
	}
	dst.close()
	actual := hex.encode(hasher.sum([]u8{}))
	if want_hash == '' || actual != want_hash {
		os.rm(staged_file) or {}
		return error('updater.install: staged artifact sha256 mismatch (got ${actual}, want ${expected_sha256})')
	}
	$if !windows {
		os.chmod(staged_file, 0o755) or {}
	}
	return StagedUpdate{
		artifact_path: staged_file
		version:       version
		sha256:        want_hash
		is_bundle:     false
	}
}

// apply_atomic_swap atomically swaps `staged` onto `target_path`, preserving
// the previous version at `<target_path>.bak` and persisting a crash-recovery
// `RollbackMarker` inside `state_dir`.
pub fn apply_atomic_swap(staged StagedUpdate, target_path string, previous_version string, state_dir string) !RollbackMarker {
	if !os.exists(staged.artifact_path) {
		return error('updater.install: staged artifact missing: ${staged.artifact_path}')
	}
	if target_path.trim_space() == '' {
		return error('updater.install: target_path must not be empty')
	}
	os.mkdir_all(state_dir)!
	target_parent := os.dir(target_path)
	if target_parent != '' {
		os.mkdir_all(target_parent)!
	}
	backup_path := '${target_path}.bak'
	marker := RollbackMarker{
		previous_version:  previous_version
		new_version:       staged.version
		target_path:       target_path
		backup_path:       backup_path
		pending_verify:    true
		boot_attempts:     0
		max_boot_attempts: 1
		created_at_unix:   time.now().unix()
	}
	marker_path := os.join_path(state_dir, rollback_marker_file)
	os.write_file(marker_path, json2.encode(marker, prettify: true, indent_string: '  '))!

	if os.exists(backup_path) {
		if os.is_dir(backup_path) {
			os.rmdir_all(backup_path)!
		} else {
			os.rm(backup_path)!
		}
	}
	if os.exists(target_path) {
		os.mv(target_path, backup_path) or {
			os.rm(marker_path) or {}
			return error('updater.install: failed backing up current target: ${err.msg()}')
		}
	}
	os.mv(staged.artifact_path, target_path) or {
		if os.exists(backup_path) {
			os.mv(backup_path, target_path) or {}
		}
		os.rm(marker_path) or {}
		return error('updater.install: failed swapping staged artifact into place: ${err.msg()}')
	}
	if !staged.is_bundle {
		$if !windows {
			os.chmod(target_path, 0o755) or {}
		}
	}
	return marker
}

// build_windows_swap_plan constructs the detached PowerShell swap plan used
// when replacing a locked running Windows `.exe` after the current PID exits.
pub fn build_windows_swap_plan(staged_exe string, target_exe string, state_dir string, pid int, relaunch bool) !WindowsSwapPlan {
	if target_exe.trim_space() == '' || staged_exe.trim_space() == '' {
		return error('updater.install: target_exe and staged_exe must not be empty')
	}
	for field in [target_exe, staged_exe, state_dir] {
		if field.contains('\r') || field.contains('\n') || field.contains('\0') {
			return error('updater.install: swap paths must not contain CR, LF, or NUL characters')
		}
	}
	backup_exe := '${target_exe}.bak'
	helper_script := os.join_path(state_dir, 'vulpi-swap.ps1')
	relaunch_line := if relaunch {
		"Start-Process -FilePath '${ps_escape(target_exe)}'"
	} else {
		'# relaunch disabled'
	}
	body := [
		'param([int]\$TargetPid = ${pid})',
		'\$ErrorActionPreference = "Stop"',
		'while (Get-Process -Id \$TargetPid -ErrorAction SilentlyContinue) { Start-Sleep -Milliseconds 150 }',
		"\$target = '${ps_escape(target_exe)}'",
		"\$staged = '${ps_escape(staged_exe)}'",
		"\$backup = '${ps_escape(backup_exe)}'",
		'if (Test-Path \$backup) { Remove-Item -Force \$backup }',
		'if (Test-Path \$target) { Move-Item -Force \$target \$backup }',
		'Move-Item -Force \$staged \$target',
		relaunch_line,
	].join('\n') + '\n'
	return WindowsSwapPlan{
		helper_script: helper_script
		script_body:   body
		target_exe:    target_exe
		staged_exe:    staged_exe
		backup_exe:    backup_exe
		command:       ['powershell', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass',
			'-File', helper_script]
	}
}

// check_and_recover_rollback inspects `state_dir/rollback.json` at application
// startup. On the first launch (`boot_attempts == 0`), it increments `boot_attempts`
// and leaves `pending_verify: true` so a crash before `confirm_update_healthy`
// causes the subsequent launch to restore `backup_path` automatically.
pub fn check_and_recover_rollback(state_dir string) !RollbackRecoveryResult {
	marker_path := os.join_path(state_dir, rollback_marker_file)
	if !os.is_file(marker_path) {
		return RollbackRecoveryResult{
			had_pending_marker: false
			rolled_back:        false
			detail:             'no pending update rollback marker'
		}
	}
	raw := os.read_file(marker_path)!
	marker := json2.decode[RollbackMarker](raw) or {
		return error('updater.install: corrupt rollback marker: ${err.msg()}')
	}
	if !marker.pending_verify {
		os.rm(marker_path) or {}
		return RollbackRecoveryResult{
			had_pending_marker: false
			rolled_back:        false
			detail:             'rollback marker already verified'
		}
	}
	if marker.boot_attempts < marker.max_boot_attempts {
		updated := RollbackMarker{
			previous_version:  marker.previous_version
			new_version:       marker.new_version
			target_path:       marker.target_path
			backup_path:       marker.backup_path
			pending_verify:    true
			boot_attempts:     marker.boot_attempts + 1
			max_boot_attempts: marker.max_boot_attempts
			created_at_unix:   marker.created_at_unix
		}
		os.write_file(marker_path, json2.encode(updated, prettify: true, indent_string: '  '))!
		return RollbackRecoveryResult{
			had_pending_marker: true
			rolled_back:        false
			detail:             'awaiting health confirmation for ${marker.new_version} (attempt ${updated.boot_attempts}/${updated.max_boot_attempts})'
		}
	}
	// Previous launch crashed before calling `confirm_update_healthy`: restore backup.
	if !os.exists(marker.backup_path) {
		return error('updater.install: rollback backup missing at ${marker.backup_path}')
	}
	if os.exists(marker.target_path) {
		if os.is_dir(marker.target_path) {
			os.rmdir_all(marker.target_path)!
		} else {
			os.rm(marker.target_path)!
		}
	}
	os.mv(marker.backup_path, marker.target_path)!
	os.rm(marker_path) or {}
	return RollbackRecoveryResult{
		had_pending_marker: true
		rolled_back:        true
		restored_version:   marker.previous_version
		detail:             'rolled back failed update ${marker.new_version} to ${marker.previous_version}'
	}
}

// confirm_update_healthy marks the active update healthy, removing `rollback.json`
// and any temporary `.bak` backup created during the swap.
pub fn confirm_update_healthy(state_dir string) ! {
	marker_path := os.join_path(state_dir, rollback_marker_file)
	if !os.is_file(marker_path) {
		return
	}
	raw := os.read_file(marker_path) or {
		os.rm(marker_path) or {}
		return
	}
	if marker := json2.decode[RollbackMarker](raw) {
		if marker.backup_path != '' && os.exists(marker.backup_path) {
			if os.is_dir(marker.backup_path) {
				os.rmdir_all(marker.backup_path) or {}
			} else {
				os.rm(marker.backup_path) or {}
			}
		}
	}
	os.rm(marker_path)!
}

// ps_escape escapes single quotes for single-quoted PowerShell literals.
fn ps_escape(value string) string {
	return value.replace("'", "''")
}
