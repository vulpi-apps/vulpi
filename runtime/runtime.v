// Module vulpi.runtime provides the application runtime and lifecycle
// for Vulpi.
//
// The runtime is pure V with no native window of its own: a `Backend`
// supplies window creation and destruction, and `App.run` drives the
// lifecycle state machine through that backend. `MockBackend` is an
// in-memory backend for tests and headless use.
module runtime

// LifecycleState identifies the state of an application lifecycle.
pub enum LifecycleState {
	// init means the application is created but not yet running.
	init
	// running means `run` has created the window and started the app.
	running
	// shutting_down means `shutdown` is destroying the window.
	shutting_down
	// stopped is the terminal state after shutdown.
	stopped
}

// Event is delivered to handlers registered with `on_event`.
pub struct Event {
pub:
	// name is the event name the handler was registered for.
	name string
	// payload is the opaque event payload.
	payload string
}

// EventHandler handles an event emitted with `emit`. Returning an
// error aborts emission and propagates the error to the caller.
pub type EventHandler = fn (Event) !

// CommandHandler handles a command dispatched with `dispatch_command`
// and returns its textual result.
pub type CommandHandler = fn (string) !string

// CleanupHook is invoked during `App.shutdown` to release runtime resources.
pub type CleanupHook = fn ()

// Backend supplies native window operations for the runtime. The
// runtime owns no native window; it drives this interface instead.
pub interface Backend {
mut:
	// create_window creates a window and returns its backend id.
	create_window(title string, width int, height int) !int
	// destroy_window destroys the window with the given backend id.
	destroy_window(id int) !
}

// MockBackend is an in-memory `Backend` for tests. It records every
// created and destroyed window id and can be told to fail operations.
pub struct MockBackend {
pub mut:
	// created lists backend ids handed out by `create_window`, in order.
	created []int
	// destroyed lists backend ids passed to `destroy_window`, in order.
	destroyed []int
	// fail_create makes `create_window` return an error when true.
	fail_create bool
	// fail_destroy makes `destroy_window` return an error when true.
	fail_destroy bool
mut:
	next_id int = 1
}

// create_window records and returns a new mock window id, or returns
// an error when `fail_create` is set.
pub fn (mut b MockBackend) create_window(title string, width int, height int) !int {
	if b.fail_create {
		return error('vulpi.runtime: mock backend create_window failed')
	}
	if title.len == 0 {
		return error('vulpi.runtime: title must not be empty')
	}
	if width <= 0 || height <= 0 {
		return error('vulpi.runtime: width and height must be positive')
	}
	id := b.next_id
	b.next_id++
	b.created << id
	return id
}

// destroy_window records the destroyed mock window id, or returns an
// error when `fail_destroy` is set or the id was never created.
pub fn (mut b MockBackend) destroy_window(id int) ! {
	if b.fail_destroy {
		return error('vulpi.runtime: mock backend destroy_window failed')
	}
	if id !in b.created {
		return error('vulpi.runtime: unknown window id ${id}')
	}
	b.destroyed << id
}

// created_count returns how many windows the mock backend created.
pub fn (b MockBackend) created_count() int {
	return b.created.len
}

// destroyed_count returns how many windows the mock backend destroyed.
pub fn (b MockBackend) destroyed_count() int {
	return b.destroyed.len
}

// AppConfig describes an application and its main window.
pub struct AppConfig {
pub:
	// name is the application name; it must not be empty.
	name string = 'Vulpi App'
	// title is the main window title; it must not be empty.
	title string = 'Untitled'
	// width is the main window width in pixels; it must be positive.
	width int = 800
	// height is the main window height in pixels; it must be positive.
	height int = 600
}

// validate returns an error when the configuration is unusable.
pub fn (c AppConfig) validate() ! {
	if c.name.len == 0 {
		return error('vulpi.runtime: name must not be empty')
	}
	if c.title.len == 0 {
		return error('vulpi.runtime: title must not be empty')
	}
	if c.width <= 0 {
		return error('vulpi.runtime: width must be positive, got ${c.width}')
	}
	if c.height <= 0 {
		return error('vulpi.runtime: height must be positive, got ${c.height}')
	}
}

// App is a Vulpi application. It starts in `.init`, moves to `.running`
// through `run`, and ends in the terminal `.stopped` state through
// `shutdown`. Commands and event handlers may be registered only
// before the application stops.
pub struct App {
pub mut:
	// config is the application and main-window configuration.
	config AppConfig
	// state is the current lifecycle state.
	state LifecycleState = .init
	// window_id is the backend id of the main window, or 0 before
	// `run` creates it.
	window_id int
mut:
	backend          Backend
	commands         map[string]bool
	command_handlers map[string]CommandHandler
	handlers         map[string][]EventHandler
	cleanup_hooks    []CleanupHook
}

// on_shutdown registers a unified cleanup hook executed during `finish_shutdown`.
pub fn (mut a App) on_shutdown(hook CleanupHook) {
	a.cleanup_hooks << hook
}

// new_app creates an application in the `.init` state that will create
// its window through `backend`. It returns an error when `config` is
// invalid; see `validate`.
pub fn new_app(config AppConfig, backend Backend) !App {
	config.validate()!
	return App{
		config:  config
		state:   .init
		backend: backend
	}
}

// is_running reports whether the application is in `.running`.
pub fn (a App) is_running() bool {
	return a.state == .running
}

// register_command registers a command name so it can later gain a
// handler and be dispatched. It returns an error when the name is
// empty, is already registered, or the application has stopped.
pub fn (mut a App) register_command(name string) ! {
	if name.len == 0 {
		return error('vulpi.runtime: command name must not be empty')
	}
	if a.state == .stopped {
		return error('vulpi.runtime: register_command from stopped is invalid')
	}
	if name in a.commands {
		return error('vulpi.runtime: command ${name} is already registered')
	}
	a.commands[name] = true
}

// register_command_handler registers `name` (if needed) and binds
// `handler` to it for `dispatch_command`.
pub fn (mut a App) register_command_handler(name string, handler CommandHandler) ! {
	if !(name in a.commands) {
		a.register_command(name)!
	}
	a.command_handlers[name] = handler
}

// has_command reports whether `name` was registered.
pub fn (a App) has_command(name string) bool {
	return name in a.commands
}

// dispatch_command invokes the handler bound to `name` with `arg`. It
// returns an error when the command was never registered, has no
// handler, or the handler itself fails.
pub fn (mut a App) dispatch_command(name string, arg string) !string {
	// Binding a handler always registers its command first. Only a miss
	// needs a second lookup to distinguish the two registration errors.
	handler := a.command_handlers[name] or {
		if name !in a.commands {
			return error('vulpi.runtime: unknown command ${name}')
		}
		return error('vulpi.runtime: command ${name} has no handler')
	}
	return handler(arg)
}

// on_event registers `handler` for events named `name`. Handlers run
// in registration order. It returns an error when the name is empty or
// the application has stopped.
pub fn (mut a App) on_event(name string, handler EventHandler) ! {
	if name.len == 0 {
		return error('vulpi.runtime: event name must not be empty')
	}
	if a.state == .stopped {
		return error('vulpi.runtime: on_event from stopped is invalid')
	}
	a.handlers[name] << handler
}

// emit delivers an event to every handler registered for `name` and
// returns how many handlers ran. Unregistered names run zero handlers
// without an error. When backed by `WebviewBackend` with an active
// window, it also pushes the event to JS via `window.__vulpi__.emit`.
pub fn (mut a App) emit(name string, payload string) !int {
	if a.window_id > 0 {
		if mut a.backend is WebviewBackend {
			a.backend.emit_event(a.window_id, name, payload) or {}
		}
	}
	handlers := a.handlers[name] or { return 0 }
	ev := Event{
		name:    name
		payload: payload
	}
	for handler in handlers {
		handler(ev)!
	}
	return handlers.len
}

// emit_to_window delivers an event targeted at the window with `label` when
// backed by `WebviewBackend`, and also runs any matching V event handlers.
pub fn (mut a App) emit_to_window(label string, name string, payload string) !int {
	if label.trim_space() == '' {
		return error('vulpi.runtime: emit_to_window requires a non-empty label')
	}
	if mut a.backend is WebviewBackend {
		a.backend.emit_to_label(label, name, payload)!
	}
	handlers := a.handlers[name] or { return 0 }
	ev := Event{
		name:    name
		payload: payload
	}
	for handler in handlers {
		handler(ev)!
	}
	return handlers.len
}

// run drives `.init` to `.running`: it creates the main window through
// the backend and records its id. It does not block on a native event
// loop. It returns an error from any other state, and leaves the app
// in `.init` when window creation fails.
pub fn (mut a App) run() ! {
	if a.state != .init {
		return error('vulpi.runtime: run from ${a.state} is invalid')
	}
	id := a.backend.create_window(a.config.title, a.config.width, a.config.height)!
	a.window_id = id
	a.state = .running
	a.emit('started', a.config.name) or {}
}

// shutdown drives `.running` through `.shutting_down` to the terminal
// `.stopped` state, destroying the main window through the backend.
// It returns an error from any other state. When destruction fails the
// error propagates and the app remains in `.shutting_down`, so the
// caller can retry `finish_shutdown` after fixing the backend.
pub fn (mut a App) shutdown() ! {
	if a.state != .running {
		return error('vulpi.runtime: shutdown from ${a.state} is invalid')
	}
	a.state = .shutting_down
	a.finish_shutdown()!
}

// finish_shutdown completes shutdown from `.shutting_down`: it
// destroys the main window and moves to `.stopped`. It returns an
// error from any other state or when destruction fails.
pub fn (mut a App) finish_shutdown() ! {
	if a.state != .shutting_down {
		return error('vulpi.runtime: finish_shutdown from ${a.state} is invalid')
	}
	a.backend.destroy_window(a.window_id)!
	for i := a.cleanup_hooks.len - 1; i >= 0; i-- {
		hook := a.cleanup_hooks[i]
		hook()
	}
	a.cleanup_hooks.clear()
	a.emit('stopped', a.config.name) or {}
	a.state = .stopped
}
