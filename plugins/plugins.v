// Module vulpi.plugins provides plugin manifest validation, a
// deny-by-default registry, lifecycle management (`PluginHost`),
// capability-scoped `PluginContext`, trust-boundary enforcement, and a
// `PluginTestHarness` for testing Vulpi plugins.
module plugins

import vulpi.capabilities
import vulpi.ipc

// TrustPolicy governs how `PluginHost` admits in-process vs sandboxed plugins.
pub enum TrustPolicy {
	// strict_trusted requires `Manifest.trusted == true` for all plugins.
	strict_trusted
	// allow_sandboxed permits untrusted plugins only when `Manifest.sandboxed == true`.
	allow_sandboxed
}

// PluginLifecycleState tracks the lifecycle phase of a managed plugin.
pub enum PluginLifecycleState {
	registered
	initialized
	commands_registered
	shut_down
}

// PluginEvent records an event emitted by a plugin through `PluginContext.emit`.
pub struct PluginEvent {
pub:
	// plugin is the name of the plugin that emitted the event.
	plugin string
	// event is the event name (for example `power:changed`).
	event string
	// payload is the serialized event payload.
	payload string
}

// EventEmitter delivers native plugin events to a host observer.
pub type EventEmitter = fn (event PluginEvent)

// Manifest describes a single plugin.
// The manifest is valid only when `name` is non-empty, `version` is
// semver-ish, every entry in `capabilities` is non-empty and unique,
// and `dependencies` contains no empty, duplicate, or self references.
pub struct Manifest {
pub:
	// name is the unique plugin name. It must not be empty.
	name string
	// version is the plugin version in semver-ish `MAJOR.MINOR.PATCH`
	// form, with an optional `-prerelease` or `+build` suffix.
	version string
	// capabilities holds the capability names the plugin declares.
	// A capability that is not listed here is denied for the plugin.
	capabilities []string
	// trusted reports whether the plugin is trusted. Untrusted is
	// the zero value, so trust must be granted explicitly.
	trusted bool
	// dependencies lists plugin names that must initialize before this plugin.
	dependencies []string
	// sandboxed reports whether an untrusted plugin executes inside an
	// isolated sandbox boundary rather than in-process V code.
	sandboxed bool
	// description summarizes the plugin purpose.
	description string
}

// validate reports whether the manifest is well formed.
// It denies an empty name, a version that is not semver-ish, an empty
// or duplicated capability entry, and empty, duplicate, or self dependencies.
pub fn (m Manifest) validate() ! {
	if m.name.trim_space() == '' {
		return error('plugin name must not be empty')
	}
	if !is_semver(m.version) {
		return error('plugin version "${m.version}" is not semver-ish (want MAJOR.MINOR.PATCH)')
	}
	mut seen := []string{}
	for cap in m.capabilities {
		if cap.trim_space() == '' {
			return error('plugin "${m.name}" declares an empty capability')
		}
		if cap in seen {
			return error('plugin "${m.name}" declares capability "${cap}" more than once')
		}
		seen << cap
	}
	mut seen_deps := []string{}
	for dep in m.dependencies {
		if dep.trim_space() == '' {
			return error('plugin "${m.name}" declares an empty dependency')
		}
		if dep == m.name {
			return error('plugin "${m.name}" cannot depend on itself')
		}
		if dep in seen_deps {
			return error('plugin "${m.name}" declares dependency "${dep}" more than once')
		}
		seen_deps << dep
	}
}

// declares reports whether the manifest declares `capability`.
// Capabilities that are not declared are denied.
pub fn (m Manifest) declares(capability string) bool {
	return capability in m.capabilities
}

// require_capability returns an error unless the manifest declares
// `capability`. The manifest is validated first, so an invalid
// manifest never grants a capability.
pub fn (m Manifest) require_capability(capability string) ! {
	m.validate()!
	if !m.declares(capability) {
		return error('plugin "${m.name}" does not declare capability "${capability}"')
	}
}

// enforce_trust verifies that `manifest` satisfies `policy`.
// In-process V plugins require `trusted: true`; untrusted plugins fail
// closed unless `sandboxed: true` and `policy == .allow_sandboxed`.
pub fn enforce_trust(manifest Manifest, policy TrustPolicy) ! {
	manifest.validate()!
	if manifest.trusted {
		return
	}
	if !manifest.sandboxed {
		return error('plugin "${manifest.name}" is untrusted (trusted: true required for in-process V plugins)')
	}
	if policy != .allow_sandboxed {
		return error('plugin "${manifest.name}" requires sandboxed execution which is disabled by host trust policy')
	}
}

// Registry is a collection of validated plugin manifests keyed by
// plugin name. Registration denies duplicates, so a name can never
// silently shadow an already registered plugin.
pub struct Registry {
pub mut:
	// plugins holds the registered manifests in registration order.
	plugins []Manifest
}

// new_registry returns an empty Registry.
pub fn new_registry() Registry {
	return Registry{}
}

// register validates `manifest` and adds it to the registry.
// It returns an error when the manifest is invalid or when a plugin
// with the same name is already registered.
pub fn (mut r Registry) register(manifest Manifest) ! {
	manifest.validate()!
	if r.has(manifest.name) {
		return error('plugin "${manifest.name}" is already registered')
	}
	r.plugins << manifest
}

// get returns the manifest registered under `name`.
// It returns an error when no plugin with that name is registered.
pub fn (r Registry) get(name string) !Manifest {
	for manifest in r.plugins {
		if manifest.name == name {
			return manifest
		}
	}
	return error('plugin "${name}" is not registered')
}

// has reports whether a plugin named `name` is registered.
pub fn (r Registry) has(name string) bool {
	for manifest in r.plugins {
		if manifest.name == name {
			return true
		}
	}
	return false
}

// len returns the number of registered plugins.
pub fn (r Registry) len() int {
	return r.plugins.len
}

// PluginContext supplies capability-scoped configuration, permission
// checks, and event emission to a plugin during initialization.
pub struct PluginContext {
pub:
	// app_name identifies the host application.
	app_name string
	// window is the target window scope for capability checks.
	window string
	// origin is the origin scope for capability checks.
	origin string
	// manifest is the validated manifest of the owning plugin.
	manifest Manifest
	// perms holds only the host permissions intersecting `manifest.capabilities`.
	perms capabilities.PermissionSet
	// config holds plugin-specific configuration key/value entries.
	config map[string]string
	// emit_fn optionally forwards emitted events to the host.
	emit_fn ?EventEmitter
pub mut:
	// emitted_events records events emitted through this context.
	emitted_events []PluginEvent
}

// has_capability reports whether `capability` is both declared in the
// plugin manifest and granted by the host permission set.
pub fn (ctx PluginContext) has_capability(capability string) bool {
	if !ctx.manifest.declares(capability) {
		return false
	}
	return ctx.perms.check(capability, ctx.window, ctx.origin)
}

// require returns an error unless `capability` is both declared in the
// plugin manifest and granted by the host permission set.
pub fn (ctx PluginContext) require(capability string) ! {
	ctx.manifest.require_capability(capability)!
	if !ctx.perms.check(capability, ctx.window, ctx.origin) {
		return error('plugin "${ctx.manifest.name}": capability "${capability}" denied by host')
	}
}

// config_value returns the configuration value for `key`, or empty if unset.
pub fn (ctx PluginContext) config_value(key string) string {
	return ctx.config[key] or { '' }
}

// config_or returns the configuration value for `key`, or `fallback` if unset.
pub fn (ctx PluginContext) config_or(key string, fallback string) string {
	if val := ctx.config[key] {
		return val
	}
	return fallback
}

// emit records an event scoped to the owning plugin and forwards it to
// `emit_fn` when configured.
pub fn (mut ctx PluginContext) emit(event string, payload string) ! {
	trimmed := event.trim_space()
	if trimmed == '' {
		return error('plugin "${ctx.manifest.name}": event name must not be empty')
	}
	ev := PluginEvent{
		plugin:  ctx.manifest.name
		event:   trimmed
		payload: payload
	}
	ctx.emitted_events << ev
	if emitter := ctx.emit_fn {
		emitter(ev)
	}
}

// scope_permissions_for_manifest filters `host_perms` to only allow
// rules matching capabilities declared by `manifest`, preserving all
// deny rules so deny always overrides allow.
pub fn scope_permissions_for_manifest(manifest Manifest, host_perms capabilities.PermissionSet) capabilities.PermissionSet {
	mut scoped := capabilities.new_permission_set()
	for deny in host_perms.deny {
		scoped.revoke(deny)
	}
	for allow in host_perms.allow {
		if allow.command == '*' {
			for declared in manifest.capabilities {
				scoped.grant(capabilities.Capability{
					window:  allow.window
					command: declared
					scopes:  allow.scopes
					expires: allow.expires
				})
			}
		} else if manifest.declares(allow.command) {
			scoped.grant(allow)
		}
	}
	return scoped
}

// Plugin defines the lifecycle contract implemented by Vulpi plugins.
pub interface Plugin {
	// manifest returns the plugin metadata and capability declarations.
	manifest() Manifest
mut:
	// init initializes plugin state with a capability-scoped `PluginContext`.
	init(mut ctx PluginContext) !
	// register_commands registers IPC handlers on `router`.
	register_commands(mut router ipc.Router) !
	// shutdown releases plugin resources cleanly.
	shutdown() !
}

// PluginHostConfig configures `PluginHost.init`.
pub struct PluginHostConfig {
pub:
	// app_name identifies the host application.
	app_name string = 'vulpi'
	// window is the default window name for capability checks.
	window string = 'main'
	// origin is the default origin for capability checks.
	origin string
	// perms is the host permission set before per-plugin scoping.
	perms capabilities.PermissionSet
	// configs maps plugin name -> key/value configuration.
	configs map[string]map[string]string
	// emit_fn optionally receives plugin events.
	emit_fn ?EventEmitter
}

// PluginHost manages plugin registration, trust-boundary checks,
// dependency ordering, command registration, and reverse-order shutdown.
pub struct PluginHost {
pub:
	// trust_policy controls whether untrusted sandboxed plugins are admitted.
	trust_policy TrustPolicy = .strict_trusted
pub mut:
	// registry stores validated manifests in registration order.
	registry Registry
	// states records the current lifecycle state per registered plugin.
	states map[string]PluginLifecycleState
	// init_order stores plugin names in resolved initialization order.
	init_order []string
	// emitted_events stores events forwarded by the host emitter.
	emitted_events []PluginEvent
mut:
	plugins    []Plugin
	plugin_idx map[string]int
}

// new_plugin_host returns an empty `PluginHost` enforcing `trust_policy`.
pub fn new_plugin_host(trust_policy TrustPolicy) PluginHost {
	return PluginHost{
		trust_policy: trust_policy
		registry:     new_registry()
	}
}

// register validates `plugin.manifest()`, enforces the host trust policy,
// and registers the plugin.
pub fn (mut h PluginHost) register(plugin Plugin) ! {
	m := plugin.manifest()
	enforce_trust(m, h.trust_policy)!
	h.registry.register(m)!
	idx := h.plugins.len
	h.plugins << plugin
	h.plugin_idx[m.name] = idx
	h.states[m.name] = .registered
}

// resolve_load_order returns registered plugin names sorted so every
// dependency appears before its dependents, preserving registration order
// among independent plugins. It fails on missing dependencies or cycles.
pub fn (h PluginHost) resolve_load_order() ![]string {
	for m in h.registry.plugins {
		for dep in m.dependencies {
			if !h.registry.has(dep) {
				return error('plugin "${m.name}" depends on unknown plugin "${dep}"')
			}
		}
	}
	mut state := map[string]int{} // 0=unvisited, 1=visiting, 2=visited
	mut order := []string{cap: h.registry.plugins.len}
	for m in h.registry.plugins {
		visit_plugin_deps(m.name, h.registry, mut state, mut order)!
	}
	return order
}

// visit_plugin_deps performs DFS topological traversal with cycle detection.
fn visit_plugin_deps(name string, reg Registry, mut state map[string]int, mut order []string) ! {
	cur := state[name] or { 0 }
	if cur == 2 {
		return
	}
	if cur == 1 {
		return error('plugin dependency cycle detected involving "${name}"')
	}
	state[name] = 1
	m := reg.get(name)!
	for dep in m.dependencies {
		visit_plugin_deps(dep, reg, mut state, mut order)!
	}
	state[name] = 2
	order << name
}

// init initializes all registered plugins in dependency order. If any
// plugin fails during `init`, previously initialized plugins are shut
// down in reverse order before returning the error.
pub fn (mut h PluginHost) init(cfg PluginHostConfig) ! {
	order := h.resolve_load_order()!
	h.init_order = []string{}
	mut initialized := []string{}
	for name in order {
		idx := h.plugin_idx[name] or {
			return error('plugin "${name}" missing from host table')
		}
		m := h.registry.get(name)!
		scoped_perms := scope_permissions_for_manifest(m, cfg.perms)
		plugin_cfg := if raw := cfg.configs[name] {
			raw.clone()
		} else {
			map[string]string{}
		}
		mut ctx := PluginContext{
			app_name: cfg.app_name
			window:   cfg.window
			origin:   cfg.origin
			manifest: m
			perms:    scoped_perms
			config:   plugin_cfg
			emit_fn:  cfg.emit_fn
		}
		h.plugins[idx].init(mut ctx) or {
			for j := initialized.len - 1; j >= 0; j-- {
				prev_name := initialized[j]
				if prev_idx := h.plugin_idx[prev_name] {
					h.plugins[prev_idx].shutdown() or {}
					h.states[prev_name] = .shut_down
				}
			}
			return error('plugin "${name}" init failed: ${err.msg()}')
		}
		for ev in ctx.emitted_events {
			h.emitted_events << ev
		}
		h.states[name] = .initialized
		h.init_order << name
		initialized << name
	}
}

// register_commands registers IPC commands on `router` for all initialized
// plugins in dependency order.
pub fn (mut h PluginHost) register_commands(mut router ipc.Router) ! {
	if h.init_order.len != h.plugins.len {
		return error('plugins: PluginHost.init must run before register_commands')
	}
	for name in h.init_order {
		st := h.states[name] or { PluginLifecycleState.registered }
		if st != .initialized && st != .commands_registered {
			return error('plugin "${name}" is not initialized')
		}
		idx := h.plugin_idx[name] or { continue }
		h.plugins[idx].register_commands(mut router)!
		h.states[name] = .commands_registered
	}
}

// shutdown shuts down all initialized plugins in reverse initialization order.
pub fn (mut h PluginHost) shutdown() ! {
	mut first_err := ''
	for i := h.init_order.len - 1; i >= 0; i-- {
		name := h.init_order[i]
		st := h.states[name] or { PluginLifecycleState.registered }
		if st == .registered || st == .shut_down {
			continue
		}
		if idx := h.plugin_idx[name] {
			h.plugins[idx].shutdown() or {
				if first_err == '' {
					first_err = 'plugin "${name}" shutdown failed: ${err.msg()}'
				}
			}
		}
		h.states[name] = .shut_down
	}
	if first_err != '' {
		return error(first_err)
	}
}

// state returns the lifecycle state of `name`.
pub fn (h PluginHost) state(name string) !PluginLifecycleState {
	return h.states[name] or {
		return error('plugin "${name}" is not registered')
	}
}

// PluginTestHarness wires `PluginHost`, `ipc.Router`, and
// `capabilities.PermissionSet` for isolated plugin unit tests.
pub struct PluginTestHarness {
pub:
	// window is the test window name passed to `PluginContext`.
	window string
	// origin is the test origin passed to `PluginContext`.
	origin string
pub mut:
	// router is the IPC router plugins register commands onto.
	router ipc.Router
	// perms is the permission set configured by the test.
	perms capabilities.PermissionSet
	// host is the underlying lifecycle host.
	host PluginHost
	// configs maps plugin names to test config maps.
	configs map[string]map[string]string
	// emit_fn optionally captures events emitted by plugins under test.
	emit_fn ?EventEmitter
}

// new_plugin_test_harness creates a ready-to-configure `PluginTestHarness`.
pub fn new_plugin_test_harness(window string, origin string) PluginTestHarness {
	return PluginTestHarness{
		window: window
		origin: origin
		router: ipc.new_router()
		perms:  capabilities.new_permission_set()
		host:   new_plugin_host(.strict_trusted)
	}
}

// grant allows `command` on the harness window and origin.
pub fn (mut th PluginTestHarness) grant(command string) {
	scopes := if th.origin == '' { []string{} } else { [th.origin] }
	th.perms.grant(capabilities.Capability{
		window:  th.window
		command: command
		scopes:  scopes
	})
}

// grant_scoped allows `command` with explicit `scopes`.
pub fn (mut th PluginTestHarness) grant_scoped(command string, scopes []string) {
	th.perms.grant(capabilities.Capability{
		window:  th.window
		command: command
		scopes:  scopes
	})
}

// revoke denies `command` on the harness window and origin.
pub fn (mut th PluginTestHarness) revoke(command string) {
	scopes := if th.origin == '' { []string{} } else { [th.origin] }
	th.perms.revoke(capabilities.Capability{
		window:  th.window
		command: command
		scopes:  scopes
	})
}

// register adds `plugin` to the harness host.
pub fn (mut th PluginTestHarness) register(plugin Plugin) ! {
	th.host.register(plugin)!
}

// start initializes all registered plugins and registers their IPC commands.
pub fn (mut th PluginTestHarness) start() ! {
	th.host.init(PluginHostConfig{
		app_name: 'vulpi-test'
		window:   th.window
		origin:   th.origin
		perms:    th.perms
		configs:  th.configs
		emit_fn:  th.emit_fn
	})!
	th.host.register_commands(mut th.router)!
}

// invoke dispatches `command` with `payload` through the harness IPC router.
pub fn (th PluginTestHarness) invoke(command string, payload string) !string {
	return th.router.dispatch(ipc.new_message('harness-1', command, payload))
}

// stop shuts down all plugins managed by the harness.
pub fn (mut th PluginTestHarness) stop() ! {
	th.host.shutdown()!
}

// is_semver reports whether `version` is semver-ish: three numeric
// dot-separated components, with an optional `-prerelease` suffix of
// dot-separated alphanumeric or hyphen parts and an optional `+build`
// suffix of the same form.
pub fn is_semver(version string) bool {
	mut core := version
	if plus := core.index('+') {
		build := core[plus + 1..]
		if !is_dot_parts(build) {
			return false
		}
		core = core[..plus]
	}
	if dash := core.index('-') {
		prerelease := core[dash + 1..]
		if !is_dot_parts(prerelease) {
			return false
		}
		core = core[..dash]
	}
	parts := core.split('.')
	if parts.len != 3 {
		return false
	}
	for part in parts {
		if part == '' {
			return false
		}
		for ch in part {
			if ch < `0` || ch > `9` {
				return false
			}
		}
	}
	return true
}

// is_dot_parts reports whether `value` is a non-empty dot-separated
// list of non-empty alphanumeric or hyphen parts.
fn is_dot_parts(value string) bool {
	if value == '' {
		return false
	}
	for part in value.split('.') {
		if part == '' {
			return false
		}
		for ch in part {
			is_digit := ch >= `0` && ch <= `9`
			is_lower := ch >= `a` && ch <= `z`
			is_upper := ch >= `A` && ch <= `Z`
			if !is_digit && !is_lower && !is_upper && ch != `-` {
				return false
			}
		}
	}
	return true
}
