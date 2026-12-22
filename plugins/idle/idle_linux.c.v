module idle

import dl
import os
import sync
import time

// XScreenSaverInfo matches C `<X11/extensions/scrnsaver.h>` layout:
// `Window` and `unsigned long` match pointer width on Linux (`voidptr` ABI);
// `int state` and `int kind` are 32-bit `i32`.
struct XScreenSaverInfo {
mut:
	window       voidptr
	state        i32
	kind         i32
	til_or_since voidptr
	idle         voidptr
	event_mask   voidptr
}

type FnXOpenDisplay = fn (&char) voidptr
type FnXDefaultRootWindow = fn (voidptr) voidptr
type FnXCloseDisplay = fn (voidptr) i32
type FnXssAllocInfo = fn () &XScreenSaverInfo
type FnXssQueryInfo = fn (voidptr, voidptr, &XScreenSaverInfo) i32
type FnXFree = fn (voidptr) i32

struct WlMessage {
	name      &char
	signature &char
	types     voidptr
}

struct WlInterface {
	name         &char
	version      i32
	method_count i32
	methods      &WlMessage
	event_count  i32
	events       &WlMessage
}

union WlArgument {
	i i32
	u u32
	s voidptr
	o voidptr
}

struct WlRegistryListener {
	global        fn (data voidptr, reg voidptr, name u32, iface &char, version u32) = unsafe { nil }
	global_remove fn (data voidptr, reg voidptr, name u32) = unsafe { nil }
}

struct WlIdleNotificationListener {
	idled   fn (data voidptr, notif voidptr) = unsafe { nil }
	resumed fn (data voidptr, notif voidptr) = unsafe { nil }
}

type FnWlDisplayConnect = fn (&char) voidptr
type FnWlDisplayDisconnect = fn (voidptr)
type FnWlDisplayRoundtrip = fn (voidptr) i32
type FnWlDisplayDispatch = fn (voidptr) i32
type FnWlProxyAddListener = fn (voidptr, voidptr, voidptr) i32
type FnWlProxyMarshalArrayCtorVer = fn (voidptr, u32, &WlArgument, &WlInterface, u32) voidptr
type FnWlProxyDestroy = fn (voidptr)

type FnGBusGetSync = fn (bus_type i32, cancellable voidptr, err &voidptr) voidptr
type FnGDbusConnectionCallSync = fn (conn voidptr, bus_name &char, object_path &char, interface_name &char, method_name &char, parameters voidptr, reply_type voidptr, flags i32, timeout_msec i32, cancellable voidptr, err &voidptr) voidptr
type FnGVariantTypeNew = fn (type_string &char) voidptr
type FnGVariantTypeFree = fn (vtype voidptr)
type FnGVariantNChildren = fn (val voidptr) uint
type FnGVariantGetChildValue = fn (val voidptr, idx uint) voidptr
type FnGVariantGetUint64 = fn (val voidptr) u64
type FnGVariantGetUint32 = fn (val voidptr) u32
type FnGVariantUnref = fn (val voidptr)
type FnGErrorFree = fn (err voidptr)
type FnGObjectUnref = fn (obj voidptr)

const default_wayland_probe_timeout_ms = u32(1000)

@[heap]
struct WaylandExtIdleState {
mut:
	mu               &sync.Mutex = sync.new_mutex()
	started          bool
	init_done        bool
	supported        bool
	failed           bool
	is_idle          bool
	idled_at_ms      i64
	probe_timeout_ms u32 = default_wayland_probe_timeout_ms
}

const g_wl_ext_idle = &WaylandExtIdleState{
	mu: sync.new_mutex()
}

@[heap]
struct WaylandBindCtx {
mut:
	marshal_ctor     FnWlProxyMarshalArrayCtorVer = unsafe { nil }
	wl_seat_iface    &WlInterface                 = unsafe { nil }
	notifier_iface   &WlInterface                 = unsafe { nil }
	seat_proxy       voidptr
	notifier_proxy   voidptr
	notifier_version u32
}

fn is_wayland_session_env(xdg_session_type string, wayland_display string) bool {
	return xdg_session_type.trim_space().to_lower() == 'wayland'
		|| wayland_display.trim_space() != ''
}

fn is_wayland_session() bool {
	return is_wayland_session_env(os.getenv('XDG_SESSION_TYPE'), os.getenv('WAYLAND_DISPLAY'))
}

fn compute_wayland_idle_ms(supported bool, is_idle bool, idled_at_ms i64, now_ms i64, probe_timeout_ms u32) ?u64 {
	if !supported {
		return none
	}
	if !is_idle {
		return u64(0)
	}
	diff := now_ms - idled_at_ms
	extra := if diff > 0 { u64(diff) } else { u64(0) }
	return u64(probe_timeout_ms) + extra
}

fn on_wl_registry_global(data voidptr, reg voidptr, name u32, c_iface &char, version u32) {
	if data == unsafe { nil } || reg == unsafe { nil } || c_iface == unsafe { nil } {
		return
	}
	mut ctx := unsafe { &WaylandBindCtx(data) }
	iface_name := unsafe { c_iface.vstring() }
	if iface_name == 'wl_seat' && ctx.seat_proxy == unsafe { nil } && ctx.wl_seat_iface != unsafe { nil } {
		args := [
			WlArgument{ u: name },
			WlArgument{ s: voidptr(ctx.wl_seat_iface.name) },
			WlArgument{ u: u32(1) },
			WlArgument{ o: unsafe { nil } },
		]
		ctx.seat_proxy = ctx.marshal_ctor(reg, u32(0), unsafe { &args[0] }, ctx.wl_seat_iface, u32(1))
	} else if iface_name == 'ext_idle_notifier_v1' && ctx.notifier_proxy == unsafe { nil }
		&& ctx.notifier_iface != unsafe { nil } {
		bind_ver := if version >= 2 { u32(2) } else { version }
		ctx.notifier_version = bind_ver
		args := [
			WlArgument{ u: name },
			WlArgument{ s: voidptr(ctx.notifier_iface.name) },
			WlArgument{ u: bind_ver },
			WlArgument{ o: unsafe { nil } },
		]
		ctx.notifier_proxy = ctx.marshal_ctor(reg, u32(0), unsafe { &args[0] }, ctx.notifier_iface,
			bind_ver)
	}
}

fn on_wl_registry_global_remove(_data voidptr, _reg voidptr, _name u32) {}

fn on_wl_ext_idle_idled(_data voidptr, _notif voidptr) {
	mut st := g_wl_ext_idle
	now := time.ticks()
	st.mu.lock()
	if !st.is_idle {
		st.is_idle = true
		st.idled_at_ms = now
	}
	st.mu.unlock()
}

fn on_wl_ext_idle_resumed(_data voidptr, _notif voidptr) {
	mut st := g_wl_ext_idle
	st.mu.lock()
	st.is_idle = false
	st.idled_at_ms = 0
	st.mu.unlock()
}

fn finish_wl_ext_idle_init(supported bool, failed bool) {
	mut st := g_wl_ext_idle
	st.mu.lock()
	st.supported = supported
	st.failed = failed
	st.init_done = true
	st.mu.unlock()
}

fn wayland_ext_idle_worker(socket_name string, timeout_ms u32) {
	if socket_name == '' {
		finish_wl_ext_idle_init(false, true)
		return
	}
	wl := dl.open('libwayland-client.so.0', dl.rtld_lazy)
	if isnil(wl) {
		finish_wl_ext_idle_init(false, true)
		return
	}
	defer { dl.close(wl) }

	conn_sym := dl.sym(wl, 'wl_display_connect')
	disc_sym := dl.sym(wl, 'wl_display_disconnect')
	rt_sym := dl.sym(wl, 'wl_display_roundtrip')
	disp_sym := dl.sym(wl, 'wl_display_dispatch')
	add_ls_sym := dl.sym(wl, 'wl_proxy_add_listener')
	ctor_sym := dl.sym(wl, 'wl_proxy_marshal_array_constructor_versioned')
	destroy_sym := dl.sym(wl, 'wl_proxy_destroy')
	reg_iface_sym := dl.sym(wl, 'wl_registry_interface')
	seat_iface_sym := dl.sym(wl, 'wl_seat_interface')
	if isnil(conn_sym) || isnil(disc_sym) || isnil(rt_sym) || isnil(disp_sym) || isnil(add_ls_sym)
		|| isnil(ctor_sym) || isnil(destroy_sym) || isnil(reg_iface_sym) || isnil(seat_iface_sym) {
		finish_wl_ext_idle_init(false, true)
		return
	}

	connect_fn := FnWlDisplayConnect(conn_sym)
	disconnect_fn := FnWlDisplayDisconnect(disc_sym)
	roundtrip_fn := FnWlDisplayRoundtrip(rt_sym)
	dispatch_fn := FnWlDisplayDispatch(disp_sym)
	add_listener_fn := FnWlProxyAddListener(add_ls_sym)
	marshal_ctor_fn := FnWlProxyMarshalArrayCtorVer(ctor_sym)
	proxy_destroy_fn := FnWlProxyDestroy(destroy_sym)
	wl_reg_iface := unsafe { &WlInterface(reg_iface_sym) }
	wl_seat_iface := unsafe { &WlInterface(seat_iface_sym) }

	// Connect explicitly by WAYLAND_DISPLAY socket name so libwayland-client
	// does not hijack an inherited WAYLAND_SOCKET file descriptor.
	display := connect_fn(&char(socket_name.str))
	if isnil(display) {
		finish_wl_ext_idle_init(false, true)
		return
	}
	defer { disconnect_fn(display) }

	notif_events := [
		WlMessage{ name: c'idled', signature: c'', types: unsafe { nil } },
		WlMessage{ name: c'resumed', signature: c'', types: unsafe { nil } },
	]
	notif_methods := [
		WlMessage{ name: c'destroy', signature: c'', types: unsafe { nil } },
	]
	mut ext_idle_notification_iface := WlInterface{
		name:         c'ext_idle_notification_v1'
		version:      2
		method_count: 1
		methods:      unsafe { &notif_methods[0] }
		event_count:  2
		events:       unsafe { &notif_events[0] }
	}
	get_notif_types := [voidptr(&ext_idle_notification_iface), unsafe { nil }, voidptr(wl_seat_iface)]
	notifier_methods := [
		WlMessage{ name: c'destroy', signature: c'', types: unsafe { nil } },
		WlMessage{ name: c'get_idle_notification', signature: c'nuo', types: unsafe { &get_notif_types[0] } },
		WlMessage{ name: c'get_input_idle_notification', signature: c'2nuo', types: unsafe { &get_notif_types[0] } },
	]
	mut ext_idle_notifier_iface := WlInterface{
		name:         c'ext_idle_notifier_v1'
		version:      2
		method_count: 3
		methods:      unsafe { &notifier_methods[0] }
		event_count:  0
		events:       unsafe { nil }
	}

	reg_args := [WlArgument{ o: unsafe { nil } }]
	reg := marshal_ctor_fn(display, u32(1), unsafe { &reg_args[0] }, wl_reg_iface, u32(1))
	if isnil(reg) {
		finish_wl_ext_idle_init(false, true)
		return
	}
	defer { proxy_destroy_fn(reg) }

	mut bind_ctx := &WaylandBindCtx{
		marshal_ctor:   marshal_ctor_fn
		wl_seat_iface:  wl_seat_iface
		notifier_iface: &ext_idle_notifier_iface
	}
	reg_listener := WlRegistryListener{
		global:        on_wl_registry_global
		global_remove: on_wl_registry_global_remove
	}
	_ = add_listener_fn(reg, voidptr(&reg_listener), voidptr(bind_ctx))
	if roundtrip_fn(display) < 0 || isnil(bind_ctx.seat_proxy) || isnil(bind_ctx.notifier_proxy) {
		if !isnil(bind_ctx.notifier_proxy) {
			proxy_destroy_fn(bind_ctx.notifier_proxy)
		}
		if !isnil(bind_ctx.seat_proxy) {
			proxy_destroy_fn(bind_ctx.seat_proxy)
		}
		finish_wl_ext_idle_init(false, true)
		return
	}
	defer {
		if !isnil(bind_ctx.notifier_proxy) {
			proxy_destroy_fn(bind_ctx.notifier_proxy)
		}
		if !isnil(bind_ctx.seat_proxy) {
			proxy_destroy_fn(bind_ctx.seat_proxy)
		}
	}

	eff_timeout := if timeout_ms == 0 { default_wayland_probe_timeout_ms } else { timeout_ms }
	// Use v2 get_input_idle_notification (opcode 2) when supported so idle
	// tracking reflects genuine user input; fall back to v1 opcode 1 otherwise.
	opcode := if bind_ctx.notifier_version >= 2 { u32(2) } else { u32(1) }
	bind_ver := if bind_ctx.notifier_version > 0 { bind_ctx.notifier_version } else { u32(1) }
	get_args := [
		WlArgument{ o: unsafe { nil } },
		WlArgument{ u: eff_timeout },
		WlArgument{ o: bind_ctx.seat_proxy },
	]
	notif := marshal_ctor_fn(bind_ctx.notifier_proxy, opcode, unsafe { &get_args[0] },
		&ext_idle_notification_iface, bind_ver)
	if isnil(notif) {
		finish_wl_ext_idle_init(false, true)
		return
	}
	defer { proxy_destroy_fn(notif) }

	idle_listener := WlIdleNotificationListener{
		idled:   on_wl_ext_idle_idled
		resumed: on_wl_ext_idle_resumed
	}
	_ = add_listener_fn(notif, voidptr(&idle_listener), unsafe { nil })
	if roundtrip_fn(display) < 0 {
		finish_wl_ext_idle_init(false, true)
		return
	}

	finish_wl_ext_idle_init(true, false)
	for {
		if dispatch_fn(display) < 0 {
			break
		}
	}
	mut st := g_wl_ext_idle
	st.mu.lock()
	st.supported = false
	st.failed = true
	st.mu.unlock()
}

fn ensure_wayland_idle_started(timeout_ms u32, wait_for_init bool) bool {
	wl_display := os.getenv('WAYLAND_DISPLAY').trim_space()
	if wl_display == '' {
		return false
	}
	mut st := g_wl_ext_idle
	st.mu.lock()
	if st.failed {
		st.mu.unlock()
		return false
	}
	need_start := !st.started
	if need_start {
		st.started = true
		if timeout_ms > 0 {
			st.probe_timeout_ms = timeout_ms
		}
	}
	eff_timeout := st.probe_timeout_ms
	st.mu.unlock()

	if need_start {
		spawn wayland_ext_idle_worker(wl_display, eff_timeout)
		if wait_for_init {
			for _ in 0 .. 30 {
				st.mu.lock()
				done := st.init_done
				st.mu.unlock()
				if done {
					break
				}
				time.sleep(5 * time.millisecond)
			}
		}
	}
	return true
}

fn platform_start_idle_monitor(timeout_ms u32) {
	if !is_wayland_session() {
		return
	}
	_ = ensure_wayland_idle_started(timeout_ms, false)
}

// query_wayland_ext_idle_ms queries Wayland `ext-idle-notifier-v1` via a
// background `libwayland-client.so.0` watcher thread (non-blocking for callers).
fn query_wayland_ext_idle_ms() ?u64 {
	if os.getenv('WAYLAND_DISPLAY').trim_space() == '' {
		return none
	}
	if !ensure_wayland_idle_started(default_wayland_probe_timeout_ms, true) {
		return none
	}

	mut st := g_wl_ext_idle
	st.mu.lock()
	ok := st.supported && !st.failed
	is_idle := st.is_idle
	since := st.idled_at_ms
	probe_ms := st.probe_timeout_ms
	st.mu.unlock()
	return compute_wayland_idle_ms(ok, is_idle, since, time.ticks(), probe_ms)
}

fn query_dbus_idle_via_gio(dest string, obj_path string, iface string, method string, expect_u64 bool) ?u64 {
	if os.getenv('DBUS_SESSION_BUS_ADDRESS').trim_space() == '' {
		return none
	}
	gio := dl.open('libgio-2.0.so.0', dl.rtld_lazy)
	if isnil(gio) {
		return none
	}
	defer { dl.close(gio) }
	glib := dl.open('libglib-2.0.so.0', dl.rtld_lazy)
	if isnil(glib) {
		return none
	}
	defer { dl.close(glib) }
	gobj := dl.open('libgobject-2.0.so.0', dl.rtld_lazy)
	if isnil(gobj) {
		return none
	}
	defer { dl.close(gobj) }

	bus_get_sym := dl.sym(gio, 'g_bus_get_sync')
	call_sym := dl.sym(gio, 'g_dbus_connection_call_sync')
	vt_new_sym := dl.sym(glib, 'g_variant_type_new')
	vt_free_sym := dl.sym(glib, 'g_variant_type_free')
	nchild_sym := dl.sym(glib, 'g_variant_n_children')
	child_sym := dl.sym(glib, 'g_variant_get_child_value')
	u64_sym := dl.sym(glib, 'g_variant_get_uint64')
	u32_sym := dl.sym(glib, 'g_variant_get_uint32')
	vunref_sym := dl.sym(glib, 'g_variant_unref')
	errfree_sym := dl.sym(glib, 'g_error_free')
	ounref_sym := dl.sym(gobj, 'g_object_unref')
	if isnil(bus_get_sym) || isnil(call_sym) || isnil(vt_new_sym) || isnil(vt_free_sym)
		|| isnil(nchild_sym) || isnil(child_sym) || isnil(u64_sym) || isnil(u32_sym)
		|| isnil(vunref_sym) || isnil(errfree_sym) || isnil(ounref_sym) {
		return none
	}

	bus_get := FnGBusGetSync(bus_get_sym)
	call_sync := FnGDbusConnectionCallSync(call_sym)
	vt_new := FnGVariantTypeNew(vt_new_sym)
	vt_free := FnGVariantTypeFree(vt_free_sym)
	n_children := FnGVariantNChildren(nchild_sym)
	get_child := FnGVariantGetChildValue(child_sym)
	get_u64 := FnGVariantGetUint64(u64_sym)
	get_u32 := FnGVariantGetUint32(u32_sym)
	v_unref := FnGVariantUnref(vunref_sym)
	err_free := FnGErrorFree(errfree_sym)
	obj_unref := FnGObjectUnref(ounref_sym)

	mut gerr := unsafe { nil }
	// G_BUS_TYPE_SESSION = 2
	conn := bus_get(2, unsafe { nil }, &gerr)
	if !isnil(gerr) {
		err_free(gerr)
		gerr = unsafe { nil }
	}
	if isnil(conn) {
		return none
	}
	defer { obj_unref(conn) }

	sig := if expect_u64 { c'(t)' } else { c'(u)' }
	vtype := vt_new(sig)
	if isnil(vtype) {
		return none
	}
	defer { vt_free(vtype) }

	reply := call_sync(conn, &char(dest.str), &char(obj_path.str), &char(iface.str),
		&char(method.str), unsafe { nil }, vtype, 0, 750, unsafe { nil }, &gerr)
	if !isnil(gerr) {
		err_free(gerr)
		gerr = unsafe { nil }
	}
	if isnil(reply) {
		return none
	}
	defer { v_unref(reply) }

	if n_children(reply) < 1 {
		return none
	}
	child := get_child(reply, uint(0))
	if isnil(child) {
		return none
	}
	defer { v_unref(child) }
	return if expect_u64 { get_u64(child) } else { u64(get_u32(child)) }
}

// query_gnome_idle_ms queries org.gnome.Mutter.IdleMonitor directly via libgio D-Bus.
fn query_gnome_idle_ms() ?u64 {
	return query_dbus_idle_via_gio('org.gnome.Mutter.IdleMonitor',
		'/org/gnome/Mutter/IdleMonitor/Core', 'org.gnome.Mutter.IdleMonitor',
		'GetIdletime', true)
}

// query_freedesktop_screensaver_idle_ms queries org.freedesktop.ScreenSaver directly via libgio D-Bus.
fn query_freedesktop_screensaver_idle_ms() ?u64 {
	return query_dbus_idle_via_gio('org.freedesktop.ScreenSaver',
		'/org/freedesktop/ScreenSaver', 'org.freedesktop.ScreenSaver',
		'GetSessionIdleTime', false)
}

// query_x11_idle_ms probes X11 MIT-SCREEN-SAVER dynamically via dlopen.
// Skipped in Wayland sessions where XWayland sees only partial input.
fn query_x11_idle_ms() ?u64 {
	if is_wayland_session() {
		return none
	}
	if os.getenv('DISPLAY') == '' {
		return none
	}
	x11 := dl.open('libX11.so.6', dl.rtld_lazy)
	if isnil(x11) {
		return none
	}
	defer { dl.close(x11) }
	xss := dl.open('libXss.so.1', dl.rtld_lazy)
	if isnil(xss) {
		return none
	}
	defer { dl.close(xss) }

	open_sym := dl.sym(x11, 'XOpenDisplay')
	root_sym := dl.sym(x11, 'XDefaultRootWindow')
	close_sym := dl.sym(x11, 'XCloseDisplay')
	xfree_sym := dl.sym(x11, 'XFree')
	alloc_sym := dl.sym(xss, 'XScreenSaverAllocInfo')
	query_sym := dl.sym(xss, 'XScreenSaverQueryInfo')
	if isnil(open_sym) || isnil(root_sym) || isnil(close_sym) || isnil(xfree_sym)
		|| isnil(alloc_sym) || isnil(query_sym) {
		return none
	}
	open_fn := FnXOpenDisplay(open_sym)
	root_fn := FnXDefaultRootWindow(root_sym)
	close_fn := FnXCloseDisplay(close_sym)
	xfree_fn := FnXFree(xfree_sym)
	alloc_fn := FnXssAllocInfo(alloc_sym)
	query_fn := FnXssQueryInfo(query_sym)

	dpy := open_fn(unsafe { &char(nil) })
	if isnil(dpy) {
		return none
	}
	defer { _ = close_fn(dpy) }
	info := alloc_fn()
	if isnil(info) {
		return none
	}
	defer { _ = xfree_fn(voidptr(info)) }
	root_win := root_fn(dpy)
	if query_fn(dpy, root_win, info) == 0 {
		return none
	}
	return u64(info.idle)
}

fn run_sync_idle_fallbacks() ?u64 {
	if ms := query_gnome_idle_ms() {
		return ms
	}
	if ms := query_freedesktop_screensaver_idle_ms() {
		return ms
	}
	if !is_wayland_session() {
		if ms := query_x11_idle_ms() {
			return ms
		}
	}
	return none
}

// platform_user_idle_ms returns Linux desktop user idle milliseconds or `none` on headless hosts.
fn platform_user_idle_ms() ?u64 {
	if ms := query_wayland_ext_idle_ms() {
		return ms
	}
	if os.getenv('DBUS_SESSION_BUS_ADDRESS') == '' && os.getenv('DISPLAY') == '' {
		return none
	}
	ch := chan ?u64{cap: 1}
	spawn fn [ch] () {
		ch <- run_sync_idle_fallbacks()
	}()
	select {
		res := <-ch {
			return res
		}
		750 * time.millisecond {
			return none
		}
	}
	return none
}
