// Reusable named permission sets, built-in plugin default sets, and
// per-platform capability filtering for vulpi.capabilities.
module capabilities

import sync

// PluginPermissionSet describes a named permission set published by a plugin
// or core module (for example `fs:default` or `dialog:allow-open`).
pub struct PluginPermissionSet {
pub:
	// id is the canonical set identifier (`<plugin>:<set>`).
	id string
	// plugin is the owning plugin or module name (for example `fs`, `dialog`).
	plugin string
	// description summarizes what commands the set permits.
	description string
	// commands lists the concrete IPC commands granted by this set.
	commands []string
	// platforms optionally restricts the set to specific OS targets.
	platforms []string
}

// NamedPermissionSet is a manifest-defined reusable permission set that windows
// or other sets may reference by name.
pub struct NamedPermissionSet {
pub:
	// name is the unique set name declared in `permission_sets`.
	name string
	// description is an optional human-readable description.
	description string
	// platforms optionally restricts this set to matching OS targets.
	platforms []string
	// allow lists permission rules granted by this set.
	allow []PermissionRule
	// deny lists permission rules revoked by this set.
	deny []PermissionRule
	// sets lists other named or plugin permission sets composed into this set.
	sets []string
}

// ResolvedWindowPermissions holds the flattened allow/deny capabilities active
// for a single window on a resolved target platform.
pub struct ResolvedWindowPermissions {
pub:
	// window is the window identifier (or `*` for top-level rules).
	window string
	// platform is the normalized target platform used during resolution.
	platform string
	// allow holds the flattened allow capabilities active for this window.
	allow []Capability
	// deny holds the flattened deny capabilities active for this window.
	deny []Capability
}

// valid_platform_tokens lists the canonical OS platform names and group aliases.
pub const valid_platform_tokens = ['linux', 'macos', 'darwin', 'windows', 'win32', 'android', 'ios',
	'desktop', 'mobile']

// destructive_command_suffixes lists command action tokens considered
// destructive so plugin `:default` sets are audited to exclude them.
pub const destructive_command_suffixes = ['.write', '.remove', '.delete', '.clear', '.mkdir', '.move',
	'.rename', '.copy', '.truncate', '.execute', '.close', '.destroy', '.kill', '.spawn', '.install',
	'.uninstall', '.disable', '.set']

// is_destructive_command reports whether `cmd` matches a destructive operation
// that must never appear in a plugin `:default` permission set.
pub fn is_destructive_command(cmd string) bool {
	lower := cmd.trim_space().to_lower()
	if lower == '*' || lower.ends_with('.*') {
		return true
	}
	// Allow harmless display metadata updates like `window.set_title` or `tray.set_tooltip`.
	if lower in ['window.set_title', 'tray.set_tooltip', 'tray.set_title', 'menu.set'] {
		return false
	}
	for suf in destructive_command_suffixes {
		if lower.ends_with(suf) {
			return true
		}
	}
	return false
}

// normalize_platform_name validates and normalizes a single platform token
// (`linux`, `macos`, `windows`, `android`, `ios`, `desktop`, `mobile`).
pub fn normalize_platform_name(raw string) !string {
	t := raw.trim_space().to_lower()
	return match t {
		'linux' { 'linux' }
		'macos', 'darwin' { 'macos' }
		'windows', 'win32' { 'windows' }
		'android' { 'android' }
		'ios' { 'ios' }
		'desktop' { 'desktop' }
		'mobile' { 'mobile' }
		else {
			error('capabilities: unsupported platform "${raw}" (want linux, macos, windows, android, ios, desktop, or mobile)')
		}
	}
}

// validate_platforms validates every entry in a capability `platforms` list.
pub fn validate_platforms(platforms []string) ! {
	for p in platforms {
		normalize_platform_name(p)!
	}
}

// current_platform_name returns the canonical platform name for the compiled target.
pub fn current_platform_name() string {
	$if android {
		return 'android'
	} $else $if ios {
		return 'ios'
	} $else $if macos {
		return 'macos'
	} $else $if windows {
		return 'windows'
	}
	return 'linux'
}

// platform_matches reports whether `target_platform` satisfies `allowed_platforms`.
// An empty `allowed_platforms` list matches every platform.
pub fn platform_matches(allowed_platforms []string, target_platform string) bool {
	if allowed_platforms.len == 0 {
		return true
	}
	target := normalize_platform_name(if target_platform.trim_space() != '' {
		target_platform
	} else {
		current_platform_name()
	}) or { return false }
	for entry in allowed_platforms {
		norm := normalize_platform_name(entry) or { continue }
		if norm == target {
			return true
		}
		if norm == 'desktop' && target in ['linux', 'macos', 'windows'] {
			return true
		}
		if norm == 'mobile' && target in ['android', 'ios'] {
			return true
		}
		if target == 'desktop' && norm in ['linux', 'macos', 'windows'] {
			return true
		}
		if target == 'mobile' && norm in ['android', 'ios'] {
			return true
		}
	}
	return false
}

struct PluginPermissionRegistry {
mut:
	mu   &sync.RwMutex = sync.new_rwmutex()
	sets map[string]PluginPermissionSet
}

const g_plugin_perm_registry = &PluginPermissionRegistry{}

// register_plugin_permission_set registers a plugin-published named permission
// set so manifests can reference it by `<plugin>:<name>`.
pub fn register_plugin_permission_set(set PluginPermissionSet) ! {
	id := set.id.trim_space()
	if id == '' || !id.contains(':') {
		return error('capabilities: plugin permission set id "${set.id}" must use "<plugin>:<name>" format')
	}
	if set.commands.len == 0 {
		return error('capabilities: plugin permission set "${id}" must declare at least one command')
	}
	validate_platforms(set.platforms)!
	if id.ends_with(':default') {
		for cmd in set.commands {
			if is_destructive_command(cmd) {
				return error('capabilities: plugin default set "${id}" must not contain destructive command "${cmd}"')
			}
		}
	}
	mut reg := g_plugin_perm_registry
	reg.mu.@lock()
	defer { reg.mu.unlock() }
	reg.sets[id] = PluginPermissionSet{
		id:          id
		plugin:      if set.plugin.trim_space() != '' {
			set.plugin.trim_space()
		} else {
			id.all_before(':')
		}
		description: set.description.trim_space()
		commands:    dedup_strings(set.commands)
		platforms:   set.platforms.clone()
	}
}

// builtin_plugin_permission_sets returns the curated built-in permission sets
// shipped with official Vulpi plugins and core modules. Every `:default` set is
// read-only / non-destructive by design.
pub fn builtin_plugin_permission_sets() []PluginPermissionSet {
	return [
		// fs
		PluginPermissionSet{
			id:          'fs:default'
			plugin:      'fs'
			description: 'Read-only scoped filesystem metadata and file reads (no write/remove)'
			commands:    ['fs.read', 'fs.stat', 'fs.list', 'fs.exists']
		},
		PluginPermissionSet{
			id:          'fs:read-only'
			plugin:      'fs'
			description: 'Alias for read-only scoped filesystem access'
			commands:    ['fs.read', 'fs.stat', 'fs.list', 'fs.exists']
		},
		PluginPermissionSet{
			id:          'fs:allow-read'
			plugin:      'fs'
			description: 'Allow reading scoped files'
			commands:    ['fs.read']
		},
		PluginPermissionSet{
			id:          'fs:allow-stat'
			plugin:      'fs'
			description: 'Allow inspecting scoped file metadata'
			commands:    ['fs.stat']
		},
		PluginPermissionSet{
			id:          'fs:allow-list'
			plugin:      'fs'
			description: 'Allow listing scoped directories'
			commands:    ['fs.list']
		},
		PluginPermissionSet{
			id:          'fs:allow-exists'
			plugin:      'fs'
			description: 'Allow checking whether scoped paths exist'
			commands:    ['fs.exists']
		},
		PluginPermissionSet{
			id:          'fs:allow-write'
			plugin:      'fs'
			description: 'Allow writing scoped files'
			commands:    ['fs.write']
		},
		PluginPermissionSet{
			id:          'fs:allow-mkdir'
			plugin:      'fs'
			description: 'Allow creating scoped directories'
			commands:    ['fs.mkdir']
		},
		PluginPermissionSet{
			id:          'fs:allow-copy'
			plugin:      'fs'
			description: 'Allow copying scoped files'
			commands:    ['fs.copy']
		},
		PluginPermissionSet{
			id:          'fs:allow-move'
			plugin:      'fs'
			description: 'Allow moving or renaming scoped files'
			commands:    ['fs.move']
		},
		PluginPermissionSet{
			id:          'fs:allow-remove'
			plugin:      'fs'
			description: 'Allow deleting scoped files or directories'
			commands:    ['fs.remove']
		},
		// dialog
		PluginPermissionSet{
			id:          'dialog:default'
			plugin:      'dialog'
			description: 'Native open file picker, message, and confirmation dialogs'
			commands:    ['dialog.open', 'dialog.message', 'dialog.confirm']
		},
		PluginPermissionSet{
			id:          'dialog:allow-open'
			plugin:      'dialog'
			description: 'Allow opening native file/folder selection dialogs'
			commands:    ['dialog.open']
		},
		PluginPermissionSet{
			id:          'dialog:allow-save'
			plugin:      'dialog'
			description: 'Allow opening native save-file dialogs'
			commands:    ['dialog.save']
		},
		PluginPermissionSet{
			id:          'dialog:allow-message'
			plugin:      'dialog'
			description: 'Allow showing native informational message dialogs'
			commands:    ['dialog.message']
		},
		PluginPermissionSet{
			id:          'dialog:allow-confirm'
			plugin:      'dialog'
			description: 'Allow showing native confirmation dialogs'
			commands:    ['dialog.confirm']
		},
		// storage
		PluginPermissionSet{
			id:          'storage:default'
			plugin:      'storage'
			description: 'Read-only key-value storage queries (no write/remove/clear)'
			commands:    ['storage.get', 'storage.keys', 'storage.has']
		},
		PluginPermissionSet{
			id:          'storage:allow-get'
			plugin:      'storage'
			description: 'Allow reading keys from storage'
			commands:    ['storage.get']
		},
		PluginPermissionSet{
			id:          'storage:allow-set'
			plugin:      'storage'
			description: 'Allow writing keys to storage'
			commands:    ['storage.set']
		},
		PluginPermissionSet{
			id:          'storage:allow-remove'
			plugin:      'storage'
			description: 'Allow removing keys from storage'
			commands:    ['storage.remove']
		},
		PluginPermissionSet{
			id:          'storage:allow-clear'
			plugin:      'storage'
			description: 'Allow clearing all keys in storage'
			commands:    ['storage.clear']
		},
		// http
		PluginPermissionSet{
			id:          'http:default'
			plugin:      'http'
			description: 'Allowlisted outbound HTTP/HTTPS requests'
			commands:    ['http.request']
		},
		PluginPermissionSet{
			id:          'http:allow-fetch'
			plugin:      'http'
			description: 'Allow outbound HTTP/HTTPS requests to allowlisted hosts'
			commands:    ['http.request']
		},
		// opener
		PluginPermissionSet{
			id:          'opener:default'
			plugin:      'opener'
			description: 'Open allowlisted external URLs in the default browser'
			commands:    ['opener.open_url']
		},
		PluginPermissionSet{
			id:          'opener:allow-open-url'
			plugin:      'opener'
			description: 'Allow opening allowlisted external URLs'
			commands:    ['opener.open_url']
		},
		PluginPermissionSet{
			id:          'opener:allow-open-path'
			plugin:      'opener'
			description: 'Allow opening allowlisted local file paths'
			commands:    ['opener.open_path']
		},
		PluginPermissionSet{
			id:          'opener:allow-reveal'
			plugin:      'opener'
			description: 'Allow revealing allowlisted paths in the OS file manager'
			commands:    ['opener.reveal_in_dir']
		},
		// clipboard
		PluginPermissionSet{
			id:          'clipboard:default'
			plugin:      'clipboard'
			description: 'Read plain text from the system clipboard'
			commands:    ['clipboard.read_text']
		},
		PluginPermissionSet{
			id:          'clipboard:allow-read'
			plugin:      'clipboard'
			description: 'Allow reading text from the system clipboard'
			commands:    ['clipboard.read_text']
		},
		PluginPermissionSet{
			id:          'clipboard:allow-write'
			plugin:      'clipboard'
			description: 'Allow writing text to the system clipboard'
			commands:    ['clipboard.write_text']
		},
		// notification
		PluginPermissionSet{
			id:          'notification:default'
			plugin:      'notification'
			description: 'Send OS notifications and check notification permission status'
			commands:    ['notification.send', 'notification.is_permission_granted']
		},
		PluginPermissionSet{
			id:          'notification:allow-send'
			plugin:      'notification'
			description: 'Allow sending OS notifications'
			commands:    ['notification.send']
		},
		// window
		PluginPermissionSet{
			id:          'window:default'
			plugin:      'window'
			description: 'Non-destructive window queries and title updates'
			commands:    ['window.title', 'window.set_title', 'window.size', 'window.position',
				'window.is_maximized', 'window.is_minimized', 'window.is_fullscreen',
				'window.is_visible', 'window.is_focused']
		},
		PluginPermissionSet{
			id:          'window:allow-create'
			plugin:      'window'
			description: 'Allow creating allowlisted secondary windows'
			commands:    ['window.create']
		},
		PluginPermissionSet{
			id:          'window:allow-close'
			plugin:      'window'
			description: 'Allow closing windows'
			commands:    ['window.close']
		},
		// logging & telemetry/system query plugins
		PluginPermissionSet{
			id:          'log:default'
			plugin:      'log'
			description: 'Structured application logging'
			commands:    ['log.trace', 'log.debug', 'log.info', 'log.warn', 'log.error']
		},
		PluginPermissionSet{
			id:          'osinfo:default'
			plugin:      'osinfo'
			description: 'Read host OS, architecture, version, and locale metadata'
			commands:    ['os.platform', 'os.arch', 'os.version', 'os.locale', 'os.hostname']
		},
		PluginPermissionSet{
			id:          'i18n:default'
			plugin:      'i18n'
			description: 'Read system locale, language list, and timezone'
			commands:    ['i18n.locale', 'i18n.languages', 'i18n.timezone']
		},
		PluginPermissionSet{
			id:          'power:default'
			plugin:      'power'
			description: 'Read battery and thermal status'
			commands:    ['power.status', 'power.battery']
		},
		PluginPermissionSet{
			id:          'connectivity:default'
			plugin:      'connectivity'
			description: 'Read online/offline connectivity status'
			commands:    ['connectivity.status']
		},
		PluginPermissionSet{
			id:          'process_info:default'
			plugin:      'process_info'
			description: 'Read current process PID, uptime, and memory statistics'
			commands:    ['process_info.pid', 'process_info.uptime', 'process_info.memory']
		},
		PluginPermissionSet{
			id:          'idle:default'
			plugin:      'idle'
			description: 'Query user inactivity duration'
			commands:    ['idle.seconds']
		},
		PluginPermissionSet{
			id:          'paths:default'
			plugin:      'paths'
			description: 'Resolve standard OS application directories'
			commands:    ['paths.app_data', 'paths.app_config', 'paths.app_cache', 'paths.app_log',
				'paths.resource']
		},
		PluginPermissionSet{
			id:          'menu:default'
			plugin:      'menu'
			description: 'Update application menu structure'
			commands:    ['menu.set']
		},
		PluginPermissionSet{
			id:          'tray:default'
			plugin:      'tray'
			description: 'Update system tray tooltip and title'
			commands:    ['tray.set_tooltip', 'tray.set_title']
		},
		PluginPermissionSet{
			id:          'updater:default'
			plugin:      'updater'
			description: 'Check for signed application updates without installing'
			commands:    ['updater.check']
		},
		PluginPermissionSet{
			id:          'updater:allow-install'
			plugin:      'updater'
			description: 'Check, download, and install verified updates'
			commands:    ['updater.check', 'updater.download', 'updater.install']
		},
		PluginPermissionSet{
			id:          'printing:default'
			plugin:      'printing'
			description: 'Invoke native print dialog'
			commands:    ['printing.print']
		},
		// mobile plugins
		PluginPermissionSet{
			id:          'haptics:default'
			plugin:      'haptics'
			description: 'Trigger mobile haptic feedback'
			commands:    ['haptics.impact', 'haptics.notification', 'haptics.selection']
		},
		PluginPermissionSet{
			id:          'share:default'
			plugin:      'share'
			description: 'Invoke native share sheet for text and URLs'
			commands:    ['share.text', 'share.url']
		},
		PluginPermissionSet{
			id:          'biometrics:default'
			plugin:      'biometrics'
			description: 'Check biometric hardware availability and prompt for auth'
			commands:    ['biometrics.status', 'biometrics.authenticate']
		},
		PluginPermissionSet{
			id:          'geolocation:default'
			plugin:      'geolocation'
			description: 'Query current geolocation and watch updates'
			commands:    ['geolocation.current', 'geolocation.watch']
		},
		PluginPermissionSet{
			id:          'keyboard:default'
			plugin:      'keyboard'
			description: 'Query and toggle mobile soft keyboard visibility'
			commands:    ['keyboard.show', 'keyboard.hide', 'keyboard.height']
		},
		PluginPermissionSet{
			id:          'camera:default'
			plugin:      'camera'
			description: 'Capture photo, pick from library, or scan QR codes'
			commands:    ['camera.capture', 'camera.pick', 'camera.scan']
		},
		PluginPermissionSet{
			id:          'push:default'
			plugin:      'push'
			description: 'Register for and receive push notifications'
			commands:    ['push:register', 'push:receive']
		},
		// additional plugin sets
		PluginPermissionSet{
			id:          'sql:default'
			plugin:      'sql'
			description: 'Read-only SQL SELECT queries (no write/DDL execution)'
			commands:    ['sql.select']
		},
		PluginPermissionSet{
			id:          'sql:allow-execute'
			plugin:      'sql'
			description: 'Allow mutating SQL statements'
			commands:    ['sql.execute']
		},
		PluginPermissionSet{
			id:          'secure_storage:default'
			plugin:      'secure_storage'
			description: 'Read-only secure keychain queries'
			commands:    ['secure_storage.get', 'secure_storage.has']
		},
		PluginPermissionSet{
			id:          'secure_storage:allow-set'
			plugin:      'secure_storage'
			description: 'Allow storing entries in secure keychain storage'
			commands:    ['secure_storage.set']
		},
		PluginPermissionSet{
			id:          'secure_storage:allow-delete'
			plugin:      'secure_storage'
			description: 'Allow deleting entries from secure keychain storage'
			commands:    ['secure_storage.delete']
		},
		PluginPermissionSet{
			id:          'autostart:default'
			plugin:      'autostart'
			description: 'Check whether launch-at-login is enabled'
			commands:    ['autostart.is_enabled']
		},
		PluginPermissionSet{
			id:          'autostart:allow-enable'
			plugin:      'autostart'
			description: 'Enable or disable launch-at-login'
			commands:    ['autostart.enable', 'autostart.disable']
		},
		PluginPermissionSet{
			id:          'shortcuts:default'
			plugin:      'shortcuts'
			description: 'Query whether a global shortcut is registered'
			commands:    ['shortcuts.is_registered']
		},
		PluginPermissionSet{
			id:          'shortcuts:allow-register'
			plugin:      'shortcuts'
			description: 'Register and unregister global shortcuts'
			commands:    ['shortcuts.register', 'shortcuts.unregister']
		},
		PluginPermissionSet{
			id:          'window_state:default'
			plugin:      'window_state'
			description: 'Save and restore window geometry state'
			commands:    ['window_state.restore', 'window_state.save']
		},
	]
}

// all_plugin_permission_sets returns every built-in and dynamically registered
// plugin permission set, sorted by id.
pub fn all_plugin_permission_sets() []PluginPermissionSet {
	mut merged := map[string]PluginPermissionSet{}
	for s in builtin_plugin_permission_sets() {
		merged[s.id] = s
	}
	mut reg := g_plugin_perm_registry
	reg.mu.rlock()
	for k, v in reg.sets {
		merged[k] = v
	}
	reg.mu.runlock()
	mut keys := merged.keys()
	keys.sort()
	mut out := []PluginPermissionSet{cap: keys.len}
	for k in keys {
		out << merged[k]
	}
	return out
}

// lookup_plugin_permission_set resolves a built-in or registered plugin
// permission set by exact identifier (for example `fs:default` or `dialog:allow-open`).
pub fn lookup_plugin_permission_set(name string) ?PluginPermissionSet {
	clean := name.trim_space()
	if clean == '' {
		return none
	}
	mut reg := g_plugin_perm_registry
	reg.mu.rlock()
	if found := reg.sets[clean] {
		reg.mu.runlock()
		return found
	}
	reg.mu.runlock()
	for s in builtin_plugin_permission_sets() {
		if s.id == clean {
			return s
		}
	}
	return none
}

// known_plugin_permission_prefixes returns the prefixes reserved for plugin
// permission sets so typos like `fs:nonexistent` fail validation cleanly.
fn known_plugin_permission_prefixes() []string {
	mut prefixes := ['set']
	for s in all_plugin_permission_sets() {
		if s.plugin != '' && s.plugin !in prefixes {
			prefixes << s.plugin
		}
	}
	return prefixes
}

// is_plugin_set_syntax reports whether `token` looks like a plugin permission
// set reference (`<known_plugin>:<name>` or `set:<name>`), excluding legacy
// direct IPC command names like `push:register` and `push:receive`.
fn is_plugin_set_syntax(token string) bool {
	t := token.trim_space()
	if !t.contains(':') || t.contains('://') {
		return false
	}
	if t in ['push:register', 'push:receive'] {
		return false
	}
	prefix := t.all_before(':')
	return prefix in known_plugin_permission_prefixes()
}

// format_resolved_permissions_report formats resolved per-window permissions as
// a deterministic human-readable report for `vulpi check`.
pub fn format_resolved_permissions_report(windows []ResolvedWindowPermissions) string {
	if windows.len == 0 {
		return 'resolved permissions: none (deny-by-default)\n'
	}
	mut lines := []string{}
	for w in windows {
		mut allow_cmds := []string{}
		for a in w.allow {
			if a.command != '' && a.command !in allow_cmds {
				allow_cmds << a.command
			}
		}
		mut deny_cmds := []string{}
		for d in w.deny {
			if d.command != '' && d.command !in deny_cmds {
				deny_cmds << d.command
			}
		}
		allow_str := if allow_cmds.len > 0 { allow_cmds.join(', ') } else { 'none' }
		if deny_cmds.len > 0 {
			lines << '  window "${w.window}" (${w.platform}): allow=[${allow_str}] deny=[${deny_cmds.join(', ')}]'
		} else {
			lines << '  window "${w.window}" (${w.platform}): allow=[${allow_str}]'
		}
	}
	return 'resolved permissions:\n' + lines.join('\n') + '\n'
}
