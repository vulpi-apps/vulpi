// Command vulpi is the Vulpi command entry point.
module main

import vulpi.capabilities

// ParsedArgs is the parsed command-line invocation for the vulpi command.
pub struct ParsedArgs {
pub:
	// command is the subcommand name.
	command string
	// subcommand holds nested actions for `plugin`, `permissions`, and `update`.
	subcommand string
	// json requests machine-readable output where the subcommand supports it.
	json bool
	// path is the optional project directory. It defaults to `.`.
	path string = '.'
	// format is the optional bundle/package format.
	format string
	// shell is the shell for completion: `bash`, `zsh`, `fish`, or `pwsh`.
	shell string
	// profile is the build profile: `dev` or `release`.
	profile string
	// target is a secondary positional argument (plugin name, init project name, etc.).
	target string
	// target_os is the optional `--target <linux|macos|windows|android|ios|ios-sim>` for `build`/`dev`.
	target_os string
	// host overrides the advertised LAN/loopback host for mobile `dev`.
	host string
	// port overrides the HTTP server port for mobile `dev` (0 = ephemeral/default).
	port int
	// no_qr suppresses terminal QR rendering in mobile `dev`.
	no_qr bool
	// devtools enables webview developer tools in `dev`.
	devtools bool
	// once exits `vulpi dev` on initial build failure instead of waiting for file changes.
	once bool
	// allow_version_mismatch skips the CLI vs active `vulpi` V module version check.
	allow_version_mismatch bool
	// locked enforces exact tested V compiler and Vulpi module content-hash matching (`--locked`).
	locked bool
	// no_sign disables automatic codesigning for `bundle --format app`.
	no_sign bool
	// codegen_dts emits `.d.ts` declarations in `codegen`.
	codegen_dts bool
	// codegen_schema emits JSON Schema in `codegen`.
	codegen_schema bool
	// out_path specifies an output file or directory for `codegen`/`update`.
	out_path string
	// from_framework specifies source framework for `migrate`.
	from_framework string
	// write_files persists generated files in `migrate`.
	write_files bool
	// runner selects `v` (`create-vlang-app`) or `node` (`create-node-app`) in `init`.
	runner string
	// template selects the scaffolder template in `init`.
	template string
	// dry_run prints planned actions without executing external scaffolders in `init`.
	dry_run bool
	// force overwrites user-modified managed files in `android init` / `ios init`.
	force bool
	// manifest_path specifies an update manifest file for `update`.
	manifest_path string
	// key_input specifies private key hex or file for `update sign`.
	key_input string
	// pub_input specifies trusted public key JSON/hex/file for `update verify`.
	pub_input string
	// current_ver specifies the running version for `update verify/check`.
	current_ver string
	// channel specifies the expected release channel for `update verify`.
	channel string
	// platform is the platform (`linux`, `darwin`, `windows`) `update verify`
	// expects; it defaults to the running OS.
	platform string
	// arch is the CPU architecture (`x86_64`, `aarch64`) `update verify`
	// expects; it defaults to the running CPU.
	arch string
	// manifest_format selects the signed manifest format for `update sign`
	// (`2` signs url, platform, arch and expiry; empty keeps the manifest's own).
	manifest_format int
	// ttl_sec is the validity window in seconds `update sign` stamps into a v2
	// manifest that has no `expires_at`.
	ttl_sec i64
	// max_validity_sec caps the accepted validity window in `update verify`.
	max_validity_sec i64
	// require_v2 makes `update verify` reject legacy v1 manifests (which do not
	// bind url, platform, arch or expiry).
	require_v2 bool
}

// parse_args parses arguments after the program name into a ParsedArgs.
pub fn parse_args(args []string) !ParsedArgs {
	mut command := ''
	mut subcommand := ''
	mut json := false
	mut path := '.'
	mut has_path := false
	mut format := ''
	mut shell := ''
	mut profile := ''
	mut target := ''
	mut target_os := ''
	mut host := ''
	mut port := 0
	mut no_qr := false
	mut devtools := false
	mut once := false
	mut allow_version_mismatch := false
	mut locked := false
	mut no_sign := false
	mut codegen_dts := false
	mut codegen_schema := false
	mut out_path := ''
	mut from_framework := ''
	mut write_files := false
	mut runner := ''
	mut template := ''
	mut dry_run := false
	mut force := false
	mut manifest_path := ''
	mut key_input := ''
	mut pub_input := ''
	mut current_ver := ''
	mut channel := ''
	mut platform := ''
	mut arch := ''
	mut manifest_format := 0
	mut ttl_sec := i64(0)
	mut max_validity_sec := i64(0)
	mut require_v2 := false

	mut i := 0
	for i < args.len {
		arg := args[i]
		i++
		if arg.starts_with('--format=') {
			if format != '' {
				return error('unexpected argument: ${arg}')
			}
			format = arg['--format='.len..]
			if format !in supported_bundle_formats {
				return error('unknown format: ${format} (want ${supported_bundle_formats.join(', ')})')
			}
			continue
		}
		if arg.starts_with('--profile=') {
			profile = arg['--profile='.len..]
			if profile !in ['dev', 'debug', 'release'] {
				return error('unknown profile: ${profile} (want dev or release)')
			}
			continue
		}
		if arg.starts_with('--target=') {
			target_os = arg['--target='.len..]
			if target_os !in ['desktop', 'linux', 'macos', 'windows', 'linux-x86_64', 'linux-arm64',
				'darwin-x86_64', 'darwin-arm64', 'macos-universal', 'darwin-universal',
				'universal-apple-darwin', 'windows-x86_64', 'windows-arm64', 'android', 'ios',
				'ios-sim'] {
				return error('unknown target: ${target_os} (want linux, macos, windows, linux-x86_64, linux-arm64, darwin-x86_64, darwin-arm64, macos-universal, windows-x86_64, windows-arm64, android, ios, or ios-sim)')
			}
			continue
		}
		if arg.starts_with('--host=') {
			host = arg['--host='.len..].trim_space()
			continue
		}
		if arg.starts_with('--port=') {
			port = parse_port_arg(arg['--port='.len..])!
			continue
		}
		if arg.starts_with('--out=') {
			out_path = arg['--out='.len..]
			continue
		}
		if arg.starts_with('--output=') {
			out_path = arg['--output='.len..]
			continue
		}
		if arg.starts_with('--from=') {
			from_framework = arg['--from='.len..]
			continue
		}
		if arg.starts_with('--runner=') {
			runner = arg['--runner='.len..]
			continue
		}
		if arg.starts_with('--template=') {
			template = arg['--template='.len..]
			continue
		}
		if arg.starts_with('--manifest=') {
			manifest_path = arg['--manifest='.len..]
			continue
		}
		if arg.starts_with('--key=') {
			key_input = arg['--key='.len..]
			continue
		}
		if arg.starts_with('--pub=') {
			pub_input = arg['--pub='.len..]
			continue
		}
		if arg.starts_with('--current=') {
			current_ver = arg['--current='.len..]
			continue
		}
		if arg.starts_with('--channel=') {
			channel = arg['--channel='.len..]
			continue
		}
		if arg.starts_with('--platform=') {
			platform = arg['--platform='.len..]
			continue
		}
		if arg.starts_with('--arch=') {
			arch = arg['--arch='.len..]
			continue
		}
		if arg.starts_with('--manifest-format=') {
			manifest_format = parse_update_int('--manifest-format', arg['--manifest-format='.len..])!
			continue
		}
		if arg.starts_with('--ttl=') {
			ttl_sec = parse_update_int('--ttl', arg['--ttl='.len..])!
			continue
		}
		if arg.starts_with('--max-validity=') {
			max_validity_sec = parse_update_int('--max-validity', arg['--max-validity='.len..])!
			continue
		}

		match arg {
			'--json' {
				json = true
			}
			'--prod' {
				profile = 'release'
			}
			'--devtools' {
				devtools = true
			}
			'--once' {
				once = true
			}
			'--allow-version-mismatch', '--allow-toolchain-mismatch' {
				allow_version_mismatch = true
			}
			'--locked' {
				locked = true
			}
			'--no-sign' {
				no_sign = true
			}
			'--no-qr' {
				no_qr = true
			}
			'--dts' {
				codegen_dts = true
			}
			'--schema' {
				codegen_schema = true
			}
			'--write', '--update-config' {
				write_files = true
			}
			'--dry-run' {
				dry_run = true
			}
			'--force' {
				force = true
			}
			'--format' {
				if format != '' {
					return error('unexpected argument: ${arg}')
				}
				if i >= args.len {
					return error('--format requires a value (${supported_bundle_formats.join(', ')})')
				}
				format = args[i]
				i++
				if format !in supported_bundle_formats {
					return error('unknown format: ${format} (want ${supported_bundle_formats.join(', ')})')
				}
			}
			'--profile' {
				if i >= args.len {
					return error('--profile requires a value (dev or release)')
				}
				profile = args[i]
				i++
				if profile !in ['dev', 'debug', 'release'] {
					return error('unknown profile: ${profile} (want dev or release)')
				}
			}
			'--target' {
				if i >= args.len {
					return error('--target requires a value (linux, macos, windows, linux-x86_64, linux-arm64, darwin-x86_64, darwin-arm64, macos-universal, windows-x86_64, windows-arm64, android, ios, or ios-sim)')
				}
				target_os = args[i]
				i++
				if target_os !in ['desktop', 'linux', 'macos', 'windows', 'linux-x86_64', 'linux-arm64',
					'darwin-x86_64', 'darwin-arm64', 'macos-universal', 'darwin-universal',
					'universal-apple-darwin', 'windows-x86_64', 'windows-arm64', 'android', 'ios',
					'ios-sim'] {
					return error('unknown target: ${target_os} (want linux, macos, windows, linux-x86_64, linux-arm64, darwin-x86_64, darwin-arm64, macos-universal, windows-x86_64, windows-arm64, android, ios, or ios-sim)')
				}
			}
			'--host' {
				if i >= args.len {
					return error('--host requires an IP or hostname')
				}
				host = args[i].trim_space()
				i++
			}
			'--port' {
				if i >= args.len {
					return error('--port requires a port number (1-65535)')
				}
				port = parse_port_arg(args[i])!
				i++
			}
			'--out', '--output', '-o' {
				if i >= args.len {
					return error('${arg} requires a path')
				}
				out_path = args[i]
				i++
			}
			'--from' {
				if i >= args.len {
					return error('--from requires a framework (tauri, electron, wails, or neutralino)')
				}
				from_framework = args[i]
				i++
			}
			'--runner' {
				if i >= args.len {
					return error('--runner requires a value (v or node)')
				}
				runner = args[i]
				i++
			}
			'--template' {
				if i >= args.len {
					return error('--template requires a template name')
				}
				template = args[i]
				i++
			}
			'--manifest' {
				if i >= args.len {
					return error('--manifest requires a file path')
				}
				manifest_path = args[i]
				i++
			}
			'--key' {
				if i >= args.len {
					return error('--key requires a key hex string or path')
				}
				key_input = args[i]
				i++
			}
			'--pub' {
				if i >= args.len {
					return error('--pub requires a public key JSON/hex or path')
				}
				pub_input = args[i]
				i++
			}
			'--current' {
				if i >= args.len {
					return error('--current requires a version string')
				}
				current_ver = args[i]
				i++
			}
			'--channel' {
				if i >= args.len {
					return error('--channel requires a channel name')
				}
				channel = args[i]
				i++
			}
			'--platform' {
				if i >= args.len {
					return error('--platform requires a platform name')
				}
				platform = args[i]
				i++
			}
			'--arch' {
				if i >= args.len {
					return error('--arch requires an architecture name')
				}
				arch = args[i]
				i++
			}
			'--manifest-format' {
				if i >= args.len {
					return error('--manifest-format requires a format number')
				}
				manifest_format = parse_update_int('--manifest-format', args[i])!
				i++
			}
			'--ttl' {
				if i >= args.len {
					return error('--ttl requires a number of seconds')
				}
				ttl_sec = parse_update_int('--ttl', args[i])!
				i++
			}
			'--max-validity' {
				if i >= args.len {
					return error('--max-validity requires a number of seconds')
				}
				max_validity_sec = parse_update_int('--max-validity', args[i])!
				i++
			}
			'--require-v2' {
				require_v2 = true
			}
			'--version', '-V', '-v' {
				if command != '' {
					return error('unexpected argument: ${arg}')
				}
				command = 'version'
			}
			'--help', '-h' {
				if command != '' {
					return error('unexpected argument: ${arg}')
				}
				command = 'help'
			}
			'doctor', 'info', 'capabilities', 'version', 'help', 'build', 'dev', 'run', 'test',
			'check', 'bundle', 'package', 'lint', 'inspect', 'plugin', 'permissions', 'update',
			'migrate', 'benchmark', 'clean', 'codegen', 'init', 'icon', 'schema', 'completion',
			'android', 'ios' {
				if command == '' {
					command = arg
				} else if command in ['android', 'ios'] && subcommand == '' && arg == 'init' {
					subcommand = arg
				} else if command == 'plugin' && subcommand == ''
					&& arg in ['list', 'search', 'add', 'remove', 'update'] {
					subcommand = arg
				} else if command == 'update' && subcommand == '' && arg == 'check' {
					subcommand = arg
				} else if command == 'schema' && subcommand == '' {
					subcommand = arg
				} else {
					return error('unexpected argument: ${arg}')
				}
			}
			else {
				if arg.starts_with('-') {
					return error('unknown flag: ${arg}')
				}
				if command == '' {
					return error('unknown command: ${arg}')
				}
				if command in ['plugin', 'permissions', 'update', 'schema', 'android', 'ios']
					&& subcommand == '' {
					subcommand = arg
					continue
				}
				if command == 'plugin' && target == '' {
					target = arg
					continue
				}
				if command in ['init', 'icon'] && target == '' {
					target = arg
					continue
				}
				if command in ['build', 'dev', 'run', 'test', 'check', 'bundle', 'package', 'lint',
					'inspect', 'plugin', 'permissions', 'migrate', 'benchmark', 'clean', 'codegen',
					'capabilities', 'doctor', 'icon', 'android', 'ios'] && !has_path {
					path = arg
					has_path = true
					continue
				}
				if command == 'completion' && shell == '' {
					if arg !in completion_shells() {
						return error('unknown shell: ${arg} (want bash, zsh, fish, or pwsh: vulpi completion bash)')
					}
					shell = arg
					continue
				}
				return error('unexpected argument: ${arg}')
			}
		}
	}
	if command == '' {
		command = 'help'
	}
	if format != '' && command !in ['bundle', 'package'] {
		return error('--format is only valid with bundle or package')
	}
	if target_os == 'desktop' && command != 'doctor' {
		return error('unknown target: desktop (want linux, macos, windows, android, ios, or ios-sim)')
	}
	if command == 'completion' && shell == '' {
		return error('completion requires a shell (bash, zsh, fish, or pwsh: vulpi completion bash or vulpi completion zsh)')
	}
	return ParsedArgs{
		command:                command
		subcommand:             subcommand
		json:                   json
		path:                   path
		format:                 format
		shell:                  shell
		profile:                profile
		target:                 target
		target_os:              target_os
		host:                   host
		port:                   port
		no_qr:                  no_qr
		devtools:               devtools
		once:                   once
		allow_version_mismatch: allow_version_mismatch
		locked:                 locked
		no_sign:                no_sign
		codegen_dts:            codegen_dts
		codegen_schema:         codegen_schema
		out_path:               out_path
		from_framework:         from_framework
		write_files:            write_files
		runner:                 runner
		template:               template
		dry_run:                dry_run
		force:                  force
		manifest_path:          manifest_path
		key_input:              key_input
		pub_input:              pub_input
		current_ver:            current_ver
		channel:                channel
		platform:               platform
		arch:                   arch
		manifest_format:        manifest_format
		ttl_sec:                ttl_sec
		max_validity_sec:       max_validity_sec
		require_v2:             require_v2
	}
}

// parse_update_int parses a non-negative integer value of an `update` flag.
fn parse_update_int(flag string, raw string) !i64 {
	if raw == '' || !raw.bytes().all(it >= `0` && it <= `9`) || raw.len > 18 {
		return error('${flag} requires a non-negative integer, got "${raw}"')
	}
	return raw.i64()
}

// help_text returns the usage text for the vulpi command.
pub fn help_text() string {
	return 'vulpi - Vulpi application framework CLI (${cli_version})\n' +
		'\nUsage:\n  vulpi <command> [flags]\n' +
		'\nCommands:\n' +
		'  doctor                    Check local toolchain, WebView2/WebKitGTK/WKWebView, and display environment\n' +
		'  info                      Print framework information\n' +
		'  capabilities              Print the deny-by-default capability policy\n' +
		'  version                   Print CLI version\n' +
		'  init [name]               Delegate project creation to create-vlang-app or create-node-app\n' +
		'  android <init|open>       Generate or open an Android Studio Gradle project with native deps\n' +
		'  ios <init|open>           Generate or open an Xcode project with SwiftPM/CocoaPods native deps\n' +
		'  icon <source>             Generate desktop PNGs, .ico, .icns, Android mipmaps, and iOS AppIcon set\n' +
		'  build [path]              Build a project to target/release/<name>[.exe] (or target/debug/)\n' +
		'  dev [path]                Watch, build, and run with optional --devtools and devUrl HMR\n' +
		'  run [path]                Run the built application (building first if missing)\n' +
		'  test [path]               Run project tests\n' +
		'  check [path]              Verify config schemas, formatting, and run project tests\n' +
		'  lint [path]               Run v fmt, v vet, public docs audit, and manifest validation\n' +
		'  bundle [path]             Bundle a built project into target/bundle (run build first)\n' +
		'  bundle --format deb [path]  Build a .deb into target/package (Linux, run build first)\n' +
		'  package [path]            Build OS packages plus SHA256SUMS and CycloneDX/SPDX SBOMs\n' +
		'  inspect [path]            Print project metadata, granted capabilities, bundle plan, and backend\n' +
		'  plugin <action>           Manage non-reserved official plugins (list, search, add, remove, update)\n' +
		'  permissions <action>      Validate, inspect, or scaffold capability manifests\n' +
		'  update <action>           Signed updater keygen, sign, verify, and check (ADR 0008; `sign --manifest-format 2 --ttl <sec>` binds url, platform, arch and expiry)\n' +
		'  migrate [path]            Analyze Tauri/Electron/Wails/Neutralino projects and generate Vulpi config\n' +
		'  benchmark [path]          Run or report project/binary benchmark metrics\n' +
		'  clean [path]              Remove target/, .vulpi/, and generated asset files\n' +
		'  codegen [path]            Generate TypeScript bindings, .d.ts, or JSON Schema from IPC specs\n' +
		'  schema [name]             Print or export embedded JSON Schemas (config, capabilities, updater, resource-manifest)\n' +
		'  completion <bash|zsh|fish|pwsh>  Print a shell completion script\n' +
		'  help                      Print this help text\n' +
		'\nFlags:\n' +
		'  --profile <dev|release>   Build profile for build/test\n' +
		'  --target <triple>         Target OS/arch (linux, macos, windows, linux-x86_64, linux-arm64, darwin-x86_64, darwin-arm64, macos-universal, windows-x86_64, windows-arm64, android, ios, ios-sim)\n' +
		'  --format <fmt>            Format for bundle/package (${supported_bundle_formats.join('|')})\n' +
		'  --host <ip>               Advertised LAN/loopback host for mobile dev\n' +
		'  --port <n>                HTTP server port for mobile dev\n' +
		'  --no-qr                   Suppress terminal QR code in mobile dev\n' +
		'  --devtools                Enable webview developer tools in dev\n' +
		'  --once                    Exit vulpi dev on initial build failure instead of waiting for changes\n' +
		'  --allow-version-mismatch  Bypass active V toolchain and vulpi module verification\n' +
		'  --locked                  Fail if V compiler or vulpi module content hash differs from tested build\n' +
		'  --output <dir>            Output directory for icon/codegen/schema\n' +
		'  --update-config           Update vulpi.config.json bundle icon paths when running vulpi icon\n' +
		'  --no-sign                 Skip automatic macOS/Windows code signing during bundle/package\n' +
		'  --json                    Print machine-readable JSON\n' +
		'  -V, --version             Print CLI version\n' +
		'  -h, --help                Print this help text\n'
}

// info_text returns framework information for the info command.
pub fn info_text() string {
	return 'name: vulpi\n' +
		'version: ${cli_version}\n' +
		'license: MIT\n' +
		'language: V (no Rust or Go core)\n' +
		'maturity: pre-1.0; Linux CLI released, desktop backends platform-verified on CI runners\n' +
		'webview.linux: WebKitGTK 4.1 (system)\n' +
		'webview.macos: WKWebView (platform-verified on macOS CI runner)\n' +
		'webview.windows: WebView2 (platform-verified on Windows CI runner; ship WebView2Loader.dll beside the exe)\n' +
		'capabilities: deny-by-default\n' +
		'ipc: typed\n'
}

// info_json returns machine-readable JSON framework information.
pub fn info_json() string {
	return '{"command":"info","name":"vulpi","version":"${json_escape(cli_version)}","license":"MIT","language":"V","capabilities":"deny-by-default","ipc":"typed"}'
}

// capabilities_text returns the deny-by-default capability policy.
pub fn capabilities_text() string {
	return 'policy: deny-by-default\n' +
		'rule: an application receives no native capability unless it explicitly declares and is granted one\n' +
		'\ncapabilities (all denied unless declared and granted):\n' +
		'  filesystem    denied\n' +
		'  network       denied\n' +
		'  shell         denied\n' +
		'  clipboard     denied\n' +
		'  notifications denied\n' +
		'  environment   denied\n'
}

// capabilities_json returns machine-readable JSON for the capability policy.
pub fn capabilities_json() string {
	return '{"command":"capabilities","policy":"deny-by-default","default_state":"denied","capabilities":["filesystem","network","shell","clipboard","notifications","environment"]}'
}

// run_cli dispatches a parsed invocation and returns a process exit code.
pub fn run_cli(argv []string) int {
	args := if argv.len > 1 { argv[1..] } else { []string{} }
	parsed := parse_args(args) or {
		eprintln('error: ${err.msg()}')
		eprintln(help_text())
		return 2
	}
	match parsed.command {
		'completion' {
			script := completion_script(parsed.shell) or {
				eprintln('error: ${err.msg()}')
				return 2
			}
			if parsed.json {
				println('{"command":"completion","shell":"${json_escape(parsed.shell)}","script":"${json_escape(script)}"}')
			} else {
				print(script)
			}
			return 0
		}
		'version' {
			if parsed.json {
				println('{"command":"version","version":"${json_escape(cli_version)}"}')
			} else {
				println('vulpi ${cli_version}')
			}
			return 0
		}
		'help' {
			if parsed.json {
				println('{"command":"help","version":"${json_escape(cli_version)}","commands":${json_string_array(cli_commands())}}')
			} else {
				print(help_text())
			}
			return 0
		}
		'info' {
			if parsed.json {
				println(info_json())
			} else {
				print(info_text())
			}
			return 0
		}
		'capabilities' {
			if summary := project_capabilities_summary(parsed.path, parsed.json) {
				print(summary)
				return 0
			}
			if parsed.json {
				println(capabilities_json())
			} else {
				print(capabilities_text())
			}
			return 0
		}
		'build' {
			enforce_toolchain_and_module(parsed.path, parsed.locked, parsed.allow_version_mismatch) or {
				eprintln('error: ${err.msg()}')
				return 1
			}
			plan := build_plan_with_options(parsed.path, parsed.profile, parsed.target_os) or {
				eprintln('error: ${err.msg()}')
				return 1
			}
			if !parsed.json {
				println('building ${plan.project_name} -> ${plan.output}')
			}
			code := run_build_plan(plan)
			if parsed.json {
				println(build_result_json(plan, code == 0, code))
			}
			return code
		}
		'dev' {
			enforce_toolchain_and_module(parsed.path, parsed.locked, parsed.allow_version_mismatch) or {
				eprintln('error: ${err.msg()}')
				return 1
			}
			if parsed.target_os in ['android', 'ios', 'ios-sim'] {
				mplan := make_mobile_dev_plan(parsed.path, parsed.target_os, parsed.host,
					parsed.port, parsed.devtools, parsed.no_qr) or {
					eprintln('error: ${err.msg()}')
					return 1
				}
				if parsed.json {
					println(mobile_dev_plan_json(mplan))
					return 0
				}
				return run_mobile_dev_loop(mplan, parsed.host, parsed.port)
			}
			base_plan := dev_plan_with_options(parsed.path, parsed.devtools) or {
				eprintln('error: ${err.msg()}')
				return 1
			}
			plan := DevPlan{
				...base_plan
				once: parsed.once
			}
			if parsed.json {
				println(dev_plan_json(plan))
				return 0
			}
			return run_dev_loop(plan, parsed.devtools)
		}
		'run' {
			enforce_toolchain_and_module(parsed.path, parsed.locked, parsed.allow_version_mismatch) or {
				eprintln('error: ${err.msg()}')
				return 1
			}
			return handle_run(parsed)
		}
		'test' {
			return handle_test(parsed)
		}
		'bundle' {
			enforce_toolchain_and_module(parsed.path, parsed.locked, parsed.allow_version_mismatch) or {
				eprintln('error: ${err.msg()}')
				return 1
			}
			format := if parsed.format == '' { 'bundle' } else { parsed.format }
			plan := bundle_plan_format(parsed.path, format) or {
				eprintln('error: ${err.msg()}')
				return 1
			}
			if parsed.json {
				println(bundle_plan_json(plan))
				return 0
			}
			written := run_bundle_plan_format_with_options(plan, parsed.no_sign) or {
				eprintln('error: ${err.msg()}')
				return 1
			}
			if plan.format == 'bundle' || plan.format == 'app' || plan.format == 'windows' {
				println('bundled ${plan.package_name} -> ${plan.output}')
				for rel in written {
					println(os_join_if_rel(plan.project_dir, plan.output, rel))
				}
			} else {
				for p in written {
					println(p)
				}
			}
			return 0
		}
		'package' {
			enforce_toolchain_and_module(parsed.path, parsed.locked, parsed.allow_version_mismatch) or {
				eprintln('error: ${err.msg()}')
				return 1
			}
			return handle_package(parsed)
		}
		'check' {
			enforce_toolchain_and_module(parsed.path, parsed.locked, parsed.allow_version_mismatch) or {
				eprintln('error: ${err.msg()}')
				return 1
			}
			_, _, cfg, entry_file := resolve_project_details(parsed.path) or {
				eprintln('error: ${err.msg()}')
				return 1
			}
			plan := check_plan(parsed.path) or {
				eprintln('error: ${err.msg()}')
				return 1
			}
			if !parsed.json {
				println('checking ${plan.project_name} in ${plan.project_dir}')
				if cfg.deprecated_top_level_resources {
					eprintln('warning: top-level "resources" in vulpi.config.json is deprecated; move it under "bundle.resources"')
				}
				for w in warn_deprecated_localhost_origin(plan.project_dir) {
					eprintln('warning: ${w}')
				}
			}
			schema_issues := validate_project_json_files(plan.project_dir)
			if schema_issues.len > 0 {
				if parsed.json {
					println(schema_issues_json('check', plan.project_dir, plan.project_name,
						schema_issues))
				} else {
					for issue in schema_issues {
						eprintln('schema error (${issue.file} ${issue.path}): ${issue.message}')
					}
				}
				return 1
			}
			wiring_audit := audit_project_config_wiring(plan.project_dir, entry_file)
			if !parsed.json {
				for w in wiring_audit.warnings {
					eprintln('warning: ${w}')
				}
			}
			if wiring_audit.errors.len > 0 {
				if parsed.json {
					println('{"command":"check","ok":false,"stage":"config_wiring","exit_code":1,"project_dir":"${json_escape(plan.project_dir)}","project_name":"${json_escape(plan.project_name)}","errors":${json_string_array(wiring_audit.errors)}}')
				} else {
					for e in wiring_audit.errors {
						eprintln('error: ${e}')
					}
				}
				return 1
			}
			resolved_perms := validate_project_capability_manifests(plan.project_dir, parsed.platform) or {
				if parsed.json {
					println('{"command":"check","ok":false,"stage":"capabilities","exit_code":1,"project_dir":"${json_escape(plan.project_dir)}","project_name":"${json_escape(plan.project_name)}","error":"${json_escape(err.msg())}"}')
				} else {
					eprintln('error: ${err.msg()}')
				}
				return 1
			}
			if !parsed.json && resolved_perms.len > 0 {
				print(capabilities.format_resolved_permissions_report(resolved_perms))
			}
			ensure_empty_assets_stub(plan.project_dir, entry_file, false) or {
				eprintln('error: could not prepare vulpi_assets_gen.v stub: ${err.msg()}')
				return 1
			}
			fmt_code := run_exec_in(plan.project_dir, plan.fmt_cmd)
			if fmt_code != 0 {
				if parsed.json {
					println('{"command":"check","ok":false,"stage":"fmt","exit_code":${fmt_code},"project_dir":"${json_escape(plan.project_dir)}","project_name":"${json_escape(plan.project_name)}"}')
				}
				return fmt_code
			}
			if plan.test_cmd.len == 0 {
				if parsed.json {
					println('{"command":"check","ok":true,"stage":"test","exit_code":0,"project_dir":"${json_escape(plan.project_dir)}","project_name":"${json_escape(plan.project_name)}"}')
				}
				return 0
			}
			test_code := run_exec_in(plan.project_dir, plan.test_cmd)
			if parsed.json {
				println('{"command":"check","ok":${test_code == 0},"stage":"test","exit_code":${test_code},"project_dir":"${json_escape(plan.project_dir)}","project_name":"${json_escape(plan.project_name)}"}')
			}
			return test_code
		}
		'lint' {
			return handle_lint(parsed)
		}
		'inspect' {
			plan := inspect_plan(parsed.path) or {
				eprintln('error: ${err.msg()}')
				return 1
			}
			if parsed.json {
				println(inspect_json(plan))
			} else {
				print(inspect_text(plan))
			}
			return 0
		}
		'plugin' {
			return handle_plugin(parsed)
		}
		'permissions' {
			return handle_permissions(parsed)
		}
		'update' {
			return handle_update(parsed)
		}
		'migrate' {
			return handle_migrate(parsed)
		}
		'benchmark' {
			return handle_benchmark(parsed)
		}
		'clean' {
			return handle_clean(parsed)
		}
		'codegen' {
			return handle_codegen(parsed)
		}
		'init' {
			return handle_init(parsed)
		}
		'android', 'ios' {
			return handle_mobile_ide(parsed)
		}
		'icon' {
			return handle_icon(parsed)
		}
		'schema' {
			return handle_schema(parsed)
		}
		'doctor' {
			checks := run_doctor_for_project(parsed.path, parsed.target_os)
			if parsed.json {
				println(doctor_json_for_target(parsed.target_os, checks))
			} else {
				print(doctor_text(checks))
			}
			for check in checks {
				if !check.optional && !check.ok {
					return 1
				}
			}
			return 0
		}
		else {
			eprintln('error: unknown command: ${parsed.command}')
			return 2
		}
	}
}

// os_join_if_rel formats `<project_dir>/<output>/<rel>` without importing `os` in `cli.v`.
fn os_join_if_rel(project_dir string, output string, rel string) string {
	return '${project_dir}/${output}/${rel}'
}

// parse_port_arg parses a TCP port string `0..65535`.
fn parse_port_arg(raw string) !int {
	trimmed := raw.trim_space()
	if trimmed == '' {
		return error('--port requires a numeric value')
	}
	for ch in trimmed {
		if ch < `0` || ch > `9` {
			return error('invalid --port "${raw}" (want 0-65535)')
		}
	}
	val := trimmed.int()
	if val < 0 || val > 65535 {
		return error('invalid --port ${val} (want 0-65535)')
	}
	return val
}
