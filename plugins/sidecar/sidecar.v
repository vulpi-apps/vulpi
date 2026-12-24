// Module sidecar runs explicitly configured application-owned executables.
module sidecar

import os
import vulpi.plugins.confinement

// Command describes one trusted, fixed executable and argument list.
pub struct Command {
pub:
	// name is the application-defined identifier, not a path.
	name string
	// executable is an absolute path to a native executable.
	executable string
	// args are literal arguments configured by the host.
	args []string
}

// Registry stores the application's explicitly permitted sidecars.
pub struct Registry {
mut:
	commands map[string]Command
	profiles map[string]SidecarProfile
}

// validate_command_name ensures `name` is non-empty, <=64 chars, and `[A-Za-z0-9_-]+`.
fn validate_command_name(name string) ! {
	if name == '' || name.len > 64 {
		return error('sidecar: invalid or duplicate command name')
	}
	for ch in name {
		if !((ch >= `a` && ch <= `z`) || (ch >= `A` && ch <= `Z`)
			|| (ch >= `0` && ch <= `9`) || ch == `_` || ch == `-`) {
			return error('sidecar: invalid command name')
		}
	}
}

// register adds a fixed command; names cannot be overwritten.
pub fn (mut r Registry) register(cmd Command) ! {
	if cmd.name == '' || cmd.name.len > 64 || cmd.name in r.commands {
		return error('sidecar: invalid or duplicate command name')
	}
	for ch in cmd.name {
		if !((ch >= `a` && ch <= `z`) || (ch >= `A` && ch <= `Z`)
			|| (ch >= `0` && ch <= `9`) || ch == `_` || ch == `-`) {
			return error('sidecar: invalid command name')
		}
	}
	if cmd.executable.contains('\0') || !os.is_abs_path(cmd.executable)
		|| !os.is_file(cmd.executable) {
		return error('sidecar: executable must be an existing absolute file path')
	}
	$if windows {
		if !cmd.executable.to_lower().ends_with('.exe') {
			return error('sidecar: Windows sidecars must be native .exe files')
		}
	}
	if cmd.args.len > 128 {
		return error('sidecar: too many arguments')
	}
	for arg in cmd.args {
		if arg.contains('\0') || arg.len > 8192 {
			return error('sidecar: invalid argument')
		}
	}
	real_exe := os.real_path(cmd.executable)
	r.commands[cmd.name] = Command{
		name:       cmd.name
		executable: real_exe
		args:       cmd.args.clone()
	}
	r.profiles[cmd.name] = SidecarProfile{
		name:               cmd.name
		executable:         real_exe
		fixed_args:         cmd.args.clone()
		allow_dynamic_args: false
		clear_env:          true
	}
}

// register_profile registers a rich `SidecarProfile` supporting `external_bin`
// resolution, optional SHA-256 pinning, dynamic argument rules, clean
// environment allowlists, and OS confinement policies.
pub fn (mut r Registry) register_profile(profile SidecarProfile) ! {
	if profile.name in r.commands || profile.name in r.profiles {
		return error('sidecar: invalid or duplicate command name')
	}
	validate_command_name(profile.name)!

	mut resolved_exe := profile.executable.trim_space()
	if resolved_exe == '' && profile.external_bin.trim_space() != '' {
		resolved_exe = resolve_external_bin(profile.external_bin_dir, profile.external_bin)!
	}
	if resolved_exe.contains('\0') || !os.is_abs_path(resolved_exe) || !os.is_file(resolved_exe) {
		return error('sidecar: executable must be an existing absolute file path')
	}
	$if windows {
		if !resolved_exe.to_lower().ends_with('.exe') {
			return error('sidecar: Windows sidecars must be native .exe files')
		}
	}
	real_exe := os.real_path(resolved_exe)

	if profile.expected_sha256.trim_space() != '' {
		verify_file_sha256(real_exe, profile.expected_sha256)!
	}
	mut clean_payload_dir := ''
	if profile.payload_dir.trim_space() != '' || profile.payload_manifest.trim_space() != ''
		|| profile.payload_manifest_sha256.trim_space() != '' {
		clean_payload_dir = check_payload_config(profile, real_exe)!
		verify_payload(profile, clean_payload_dir)!
	}
	if profile.max_args < 0 || profile.max_args > hard_max_sidecar_args {
		return error('sidecar: max_args must be between 0 and ${hard_max_sidecar_args}')
	}
	if profile.max_arg_len < 0 || profile.max_arg_len > hard_max_sidecar_arg_len {
		return error('sidecar: max_arg_len must be between 0 and ${hard_max_sidecar_arg_len}')
	}
	limit_args := effective_max_args(profile)
	limit_arg_len := effective_max_arg_len(profile)
	if profile.fixed_args.len > limit_args {
		return error('sidecar: too many arguments')
	}
	for arg in profile.fixed_args {
		if arg.contains('\0') || arg.len > limit_arg_len {
			return error('sidecar: invalid argument')
		}
	}
	validate_arg_rules(profile.arg_rules)!

	mut eff_confinement := profile.confinement
	if profile.mandatory_confinement && !eff_confinement.mandatory {
		eff_confinement = confinement.ConfinementPolicy{
			...profile.confinement
			mandatory: true
		}
	}
	confinement.validate_policy(eff_confinement)!

	mut clean_wd := profile.working_dir.trim_space()
	if clean_wd != '' {
		if clean_wd.contains('\0') || !os.is_dir(clean_wd) {
			return error('sidecar: working_dir does not exist: "${profile.working_dir}"')
		}
		clean_wd = os.real_path(clean_wd)
	}

	stored := SidecarProfile{
		...profile
		executable:            real_exe
		payload_dir:           clean_payload_dir
		working_dir:           clean_wd
		confinement:           eff_confinement
		mandatory_confinement: profile.mandatory_confinement || eff_confinement.mandatory
		fixed_args:            profile.fixed_args.clone()
		arg_rules:             profile.arg_rules.clone()
		allowed_env:           profile.allowed_env.clone()
		allowed_path_dirs:     profile.allowed_path_dirs.clone()
	}
	r.commands[profile.name] = Command{
		name:       profile.name
		executable: real_exe
		args:       profile.fixed_args.clone()
	}
	r.profiles[profile.name] = stored
}

// has_command reports whether `name` is registered in `r`.
pub fn (r Registry) has_command(name string) bool {
	return name in r.commands || name in r.profiles
}

// profile returns the resolved `SidecarProfile` for `name` (synthesizing a
// strict default profile if registered via legacy `Command`).
pub fn (r Registry) profile(name string) !SidecarProfile {
	if p := r.profiles[name] {
		return p
	}
	if cmd := r.commands[name] {
		return SidecarProfile{
			name:               cmd.name
			executable:         cmd.executable
			fixed_args:         cmd.args.clone()
			allow_dynamic_args: false
			clear_env:          true
		}
	}
	return error('sidecar: command not registered')
}

// list returns sorted command names registered in `r`.
pub fn (r Registry) list() []string {
	mut names := []string{}
	for name, _ in r.commands {
		names << name
	}
	for name, _ in r.profiles {
		if name !in r.commands {
			names << name
		}
	}
	names.sort()
	return names
}

// list_profiles returns safe summary metadata for all registered sidecars.
pub fn (r Registry) list_profiles() []SidecarProfileSummary {
	names := r.list()
	mut out := []SidecarProfileSummary{cap: names.len}
	for name in names {
		p := r.profile(name) or { continue }
		out << SidecarProfileSummary{
			name:                  p.name
			has_arg_rules:         p.arg_rules.len > 0
			allow_dynamic_args:    p.allow_dynamic_args
			mandatory_confinement: p.mandatory_confinement
			clear_env:             p.clear_env
			sha256_pinned:         p.expected_sha256.trim_space() != ''
			payload_verified:      p.payload_dir != ''
		}
	}
	return out
}

// clone returns an independent copy of `r`.
pub fn (r Registry) clone() Registry {
	mut out := Registry{}
	for k, v in r.commands {
		out.commands[k] = Command{
			name:       v.name
			executable: v.executable
			args:       v.args.clone()
		}
	}
	for k, v in r.profiles {
		out.profiles[k] = v
	}
	return out
}

// run starts an allowlisted executable with its fixed literal arguments
// and waits for it to exit, inheriting the host's standard streams.
// Invoke on a worker thread if the executable might block the UI.
// A nonzero process exit code is returned as data, not a launch error.
pub fn (r Registry) run(name string) !int {
	cmd := r.commands[name] or { return error('sidecar: command not registered') }
	$if linux || macos {
		return platform_run_inherit_nix(cmd.executable, cmd.args)
	} $else {
		mut proc := os.new_process(cmd.executable)
		defer { proc.close() }
		proc.set_args(cmd.args.clone())
		proc.run()
		if proc.err != '' || proc.pid <= 0 {
			return error('sidecar: process launch failed')
		}
		proc.wait()
		if proc.err != '' {
			return error('sidecar: process wait failed')
		}
		return proc.code
	}
}
