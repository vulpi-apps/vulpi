module idle

import dl
import os
import sync
import time

#include "@VMODROOT/idle/idle_linux_native.h"

fn C.vulpi_idle_connect_unix_socket(socket_path &char) i32
fn C.close(fd i32) i32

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

// XSyncValue matches C `<X11/extensions/syncconst.h>` `XSyncValue` layout.
struct XSyncValue {
mut:
	hi i32
	lo u32
}

// XSyncSystemCounter matches C `<X11/extensions/sync.h>` `XSyncSystemCounter` layout:
// `XSyncCounter` is `XID` (`unsigned long`, pointer-width on Linux LP64/ILP32).
struct XSyncSystemCounter {
	name       &char
	counter    voidptr
	resolution XSyncValue
}

type FnXOpenDisplay = fn (&char) voidptr
type FnXDefaultRootWindow = fn (voidptr) voidptr
type FnXCloseDisplay = fn (voidptr) i32
type FnXssAllocInfo = fn () &XScreenSaverInfo
type FnXssQueryInfo = fn (voidptr, voidptr, &XScreenSaverInfo) i32
type FnXFree = fn (voidptr) i32
type FnXSyncInitialize = fn (voidptr, &i32, &i32) i32
type FnXSyncListSystemCounters = fn (voidptr, &i32) &XSyncSystemCounter
type FnXSyncQueryCounter = fn (voidptr, voidptr, &XSyncValue) i32
type FnXSyncFreeSystemCounterList = fn (&XSyncSystemCounter)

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
type FnWlDisplayConnectToFd = fn (i32) voidptr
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
type FnGVariantNewString = fn (str &char) voidptr
type FnGVariantNewTuple = fn (&voidptr, uint) voidptr
type FnGVariantNChildren = fn (val voidptr) uint
type FnGVariantGetChildValue = fn (val voidptr, idx uint) voidptr
type FnGVariantGetUint64 = fn (val voidptr) u64
type FnGVariantGetUint32 = fn (val voidptr) u32
type FnGVariantGetString = fn (val voidptr, length &uint) &char
type FnGVariantUnref = fn (val voidptr)
type FnGErrorFree = fn (err voidptr)
type FnGObjectUnref = fn (obj voidptr)

const default_wayland_probe_timeout_ms = u32(1000)

enum ScreenSaverUnit {
	unknown
	milliseconds
	seconds
}

@[heap]
struct WaylandExtIdleState {
mut:
	mu               &sync.Mutex = sync.new_mutex()
	started          bool
	init_done        bool
	supported        bool
	failed           bool
	fail_reason      string
	last_reason      string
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

// resolve_wayland_socket_path resolves the filesystem path for a named Wayland
// display socket (`WAYLAND_DISPLAY` + `XDG_RUNTIME_DIR`).
fn resolve_wayland_socket_path(socket_name string, xdg_runtime_dir string) string {
	trimmed := socket_name.trim_space()
	if trimmed == '' {
		return ''
	}
	if trimmed.starts_with('/') {
		return trimmed
	}
	rt := xdg_runtime_dir.trim_space().trim_right('/')
	if rt == '' {
		return ''
	}
	return '${rt}/${trimmed}'
}

// xsync_value_to_ms converts an X11 SYNC `XSyncValue` (64-bit signed ms) to u64 ms.
fn xsync_value_to_ms(v XSyncValue) ?u64 {
	combined := (i64(v.hi) << 32) | i64(v.lo)
	if combined < 0 {
		return none
	}
	return u64(combined)
}

// classify_screensaver_unit determines whether `org.freedesktop.ScreenSaver`'s
// `GetSessionIdleTime` returns milliseconds (KDE Plasma) or seconds
// (freedesktop spec / light-locker / xfce4-screensaver / mate / cinnamon / gnome).
// Unknown implementations return `.unknown` so callers never mis-scale idle time.
fn classify_screensaver_unit(owner_comm string, xdg_current_desktop string) ScreenSaverUnit {
	comm := owner_comm.trim_space().to_lower()
	if comm != '' {
		if comm in ['ksmserver', 'kded5', 'kded6', 'org_kde_powerdevil', 'kwin_wayland', 'kwin_x11',
			'plasmashell', 'kscreenlocker_greet'] || comm.starts_with('kde')
			|| comm.starts_with('org_kde_') {
			return .milliseconds
		}
		if comm in ['light-locker', 'xfce4-screensaver', 'mate-screensaver', 'cinnamon-screensaver',
			'gnome-screensaver', 'xscreensaver'] {
			return .seconds
		}
		return .unknown
	}
	for raw_tok in xdg_current_desktop.split(':') {
		tok := raw_tok.trim_space().to_lower()
		if tok in ['kde', 'plasma'] {
			return .milliseconds
		}
		if tok in ['xfce', 'mate', 'cinnamon'] {
			return .seconds
		}
	}
	return .unknown
}

// scale_screensaver_idle_value scales a raw `GetSessionIdleTime` value into
// milliseconds using the known unit for the active ScreenSaver service.
fn scale_screensaver_idle_value(raw u64, unit ScreenSaverUnit) ?u64 {
	return match unit {
		.milliseconds { raw }
		.seconds { raw * 1000 }
		.unknown { none }
	}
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
	if iface_name == 'wl_seat' && ctx.seat_proxy == unsafe { nil }
		&& ctx.wl_seat_iface != unsafe { nil } {
		args := [
			WlArgument{ u: name },
			WlArgument{ s: voidptr(ctx.wl_seat_iface.name) },
			WlArgument{ u: u32(1) },
			WlArgument{ o: unsafe { nil } },
		]
		ctx.seat_proxy = ctx.marshal_ctor(reg, u32(0), unsafe { &args[0] }, ctx.wl_seat_iface,
			u32(1))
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

fn finish_wl_ext_idle_init(supported bool, failed bool, reason string) {
	mut st := g_wl_ext_idle
	st.mu.lock()
	st.supported = supported
	st.failed = failed
	st.fail_reason = reason
	st.init_done = true
	st.mu.unlock()
}

fn record_last_unavailable_reason(reason string) {
	mut st := g_wl_ext_idle
	st.mu.lock()
	st.last_reason = reason
	st.mu.unlock()
}

fn platform_last_unavailable_reason() string {
	mut st := g_wl_ext_idle
	st.mu.lock()
	reason := st.last_reason
	st.mu.unlock()
	return reason
}

fn wayland_ext_idle_worker(socket_name string, timeout_ms u32) {
	if socket_name == '' {
		finish_wl_ext_idle_init(false, true, 'wayland_ext_idle: WAYLAND_DISPLAY is empty')
		return
	}
	wl := dl.open('libwayland-client.so.0', dl.rtld_lazy)
	if isnil(wl) {
		finish_wl_ext_idle_init(false, true, 'wayland_ext_idle: libwayland-client.so.0 unavailable')
		return
	}
	defer { dl.close(wl) }

	conn_sym := dl.sym(wl, 'wl_display_connect')
	conn_fd_sym := dl.sym(wl, 'wl_display_connect_to_fd')
	disc_sym := dl.sym(wl, 'wl_display_disconnect')
	rt_sym := dl.sym(wl, 'wl_display_roundtrip')
	disp_sym := dl.sym(wl, 'wl_display_dispatch')
	add_ls_sym := dl.sym(wl, 'wl_proxy_add_listener')
	ctor_sym := dl.sym(wl, 'wl_proxy_marshal_array_constructor_versioned')
	destroy_sym := dl.sym(wl, 'wl_proxy_destroy')
	reg_iface_sym := dl.sym(wl, 'wl_registry_interface')
	seat_iface_sym := dl.sym(wl, 'wl_seat_interface')
	if (isnil(conn_sym) && isnil(conn_fd_sym)) || isnil(disc_sym) || isnil(rt_sym)
		|| isnil(disp_sym) || isnil(add_ls_sym) || isnil(ctor_sym) || isnil(destroy_sym)
		|| isnil(reg_iface_sym) || isnil(seat_iface_sym) {
		finish_wl_ext_idle_init(false, true, 'wayland_ext_idle: required libwayland-client symbols missing')
		return
	}

	disconnect_fn := FnWlDisplayDisconnect(disc_sym)
	roundtrip_fn := FnWlDisplayRoundtrip(rt_sym)
	dispatch_fn := FnWlDisplayDispatch(disp_sym)
	add_listener_fn := FnWlProxyAddListener(add_ls_sym)
	marshal_ctor_fn := FnWlProxyMarshalArrayCtorVer(ctor_sym)
	proxy_destroy_fn := FnWlProxyDestroy(destroy_sym)
	wl_reg_iface := unsafe { &WlInterface(reg_iface_sym) }
	wl_seat_iface := unsafe { &WlInterface(seat_iface_sym) }

	// libwayland's wl_display_connect(name) checks WAYLAND_SOCKET first even when
	// `name` is non-NULL, which would consume an inherited socket fd meant for GTK.
	// Open `$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY` directly and connect via
	// `wl_display_connect_to_fd` so WAYLAND_SOCKET is never touched or hijacked.
	mut display := unsafe { nil }
	sock_path := resolve_wayland_socket_path(socket_name, os.getenv('XDG_RUNTIME_DIR'))
	if !isnil(conn_fd_sym) && sock_path != '' {
		fd := C.vulpi_idle_connect_unix_socket(&char(sock_path.str))
		if fd >= 0 {
			connect_to_fd_fn := FnWlDisplayConnectToFd(conn_fd_sym)
			display = connect_to_fd_fn(fd)
			if isnil(display) {
				C.close(fd)
			}
		}
	}
	if isnil(display) {
		// Only fall back to wl_display_connect when WAYLAND_SOCKET is unset;
		// never call wl_display_connect if an inherited WAYLAND_SOCKET is present.
		if os.getenv('WAYLAND_SOCKET').trim_space() != '' {
			finish_wl_ext_idle_init(false, true, 'wayland_ext_idle: skipped wl_display_connect to preserve inherited WAYLAND_SOCKET')
			return
		}
		if !isnil(conn_sym) {
			connect_fn := FnWlDisplayConnect(conn_sym)
			display = connect_fn(&char(socket_name.str))
		}
	}
	if isnil(display) {
		finish_wl_ext_idle_init(false, true, 'wayland_ext_idle: failed to connect to Wayland display "${socket_name}"')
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
		finish_wl_ext_idle_init(false, true, 'wayland_ext_idle: failed to bind wl_registry')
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
		finish_wl_ext_idle_init(false, true, 'wayland_ext_idle: compositor does not advertise ext_idle_notifier_v1 or wl_seat')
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
		finish_wl_ext_idle_init(false, true, 'wayland_ext_idle: failed to create idle notification')
		return
	}
	defer { proxy_destroy_fn(notif) }

	idle_listener := WlIdleNotificationListener{
		idled:   on_wl_ext_idle_idled
		resumed: on_wl_ext_idle_resumed
	}
	_ = add_listener_fn(notif, voidptr(&idle_listener), unsafe { nil })
	if roundtrip_fn(display) < 0 {
		finish_wl_ext_idle_init(false, true, 'wayland_ext_idle: initial roundtrip failed')
		return
	}

	finish_wl_ext_idle_init(true, false, '')
	for {
		if dispatch_fn(display) < 0 {
			break
		}
	}
	mut st := g_wl_ext_idle
	st.mu.lock()
	st.supported = false
	st.failed = true
	st.fail_reason = 'wayland_ext_idle: Wayland display disconnected'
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

// query_wayland_ext_idle_probe queries Wayland `ext-idle-notifier-v1` via a
// background `libwayland-client.so.0` watcher thread (non-blocking for callers).
fn query_wayland_ext_idle_probe() IdleProbeResult {
	if os.getenv('WAYLAND_DISPLAY').trim_space() == '' {
		return IdleProbeResult{
			reason: 'wayland_ext_idle: WAYLAND_DISPLAY is unset'
		}
	}
	if !ensure_wayland_idle_started(default_wayland_probe_timeout_ms, true) {
		mut st := g_wl_ext_idle
		st.mu.lock()
		reason := st.fail_reason
		st.mu.unlock()
		return IdleProbeResult{
			reason: if reason != '' {
				reason
			} else {
				'wayland_ext_idle: failed to start Wayland idle monitor'
			}
		}
	}

	mut st := g_wl_ext_idle
	st.mu.lock()
	ok := st.supported && !st.failed
	is_idle := st.is_idle
	since := st.idled_at_ms
	probe_ms := st.probe_timeout_ms
	reason := st.fail_reason
	st.mu.unlock()
	if ms := compute_wayland_idle_ms(ok, is_idle, since, time.ticks(), probe_ms) {
		return IdleProbeResult{
			idle_ms: ms
			source:  'wayland_ext_idle'
		}
	}
	return IdleProbeResult{
		reason: if reason != '' { reason } else { 'wayland_ext_idle: not supported' }
	}
}

struct GioDbusApi {
	gio        voidptr
	glib       voidptr
	gobj       voidptr
	bus_get    FnGBusGetSync             = unsafe { nil }
	call_sync  FnGDbusConnectionCallSync = unsafe { nil }
	vt_new     FnGVariantTypeNew         = unsafe { nil }
	vt_free    FnGVariantTypeFree        = unsafe { nil }
	v_new_str  FnGVariantNewString       = unsafe { nil }
	v_new_tup  FnGVariantNewTuple        = unsafe { nil }
	n_children FnGVariantNChildren       = unsafe { nil }
	get_child  FnGVariantGetChildValue   = unsafe { nil }
	get_u64    FnGVariantGetUint64       = unsafe { nil }
	get_u32    FnGVariantGetUint32       = unsafe { nil }
	get_str    FnGVariantGetString       = unsafe { nil }
	v_unref    FnGVariantUnref           = unsafe { nil }
	err_free   FnGErrorFree              = unsafe { nil }
	obj_unref  FnGObjectUnref            = unsafe { nil }
}

fn (api GioDbusApi) close() {
	if !isnil(api.gobj) {
		dl.close(api.gobj)
	}
	if !isnil(api.glib) {
		dl.close(api.glib)
	}
	if !isnil(api.gio) {
		dl.close(api.gio)
	}
}

fn load_gio_dbus_api() !GioDbusApi {
	gio := dl.open('libgio-2.0.so.0', dl.rtld_lazy)
	if isnil(gio) {
		return error('libgio-2.0.so.0 unavailable')
	}
	glib := dl.open('libglib-2.0.so.0', dl.rtld_lazy)
	if isnil(glib) {
		dl.close(gio)
		return error('libglib-2.0.so.0 unavailable')
	}
	gobj := dl.open('libgobject-2.0.so.0', dl.rtld_lazy)
	if isnil(gobj) {
		dl.close(glib)
		dl.close(gio)
		return error('libgobject-2.0.so.0 unavailable')
	}
	bus_get_sym := dl.sym(gio, 'g_bus_get_sync')
	call_sym := dl.sym(gio, 'g_dbus_connection_call_sync')
	vt_new_sym := dl.sym(glib, 'g_variant_type_new')
	vt_free_sym := dl.sym(glib, 'g_variant_type_free')
	v_new_str_sym := dl.sym(glib, 'g_variant_new_string')
	v_new_tup_sym := dl.sym(glib, 'g_variant_new_tuple')
	nchild_sym := dl.sym(glib, 'g_variant_n_children')
	child_sym := dl.sym(glib, 'g_variant_get_child_value')
	u64_sym := dl.sym(glib, 'g_variant_get_uint64')
	u32_sym := dl.sym(glib, 'g_variant_get_uint32')
	str_sym := dl.sym(glib, 'g_variant_get_string')
	vunref_sym := dl.sym(glib, 'g_variant_unref')
	errfree_sym := dl.sym(glib, 'g_error_free')
	ounref_sym := dl.sym(gobj, 'g_object_unref')
	if isnil(bus_get_sym) || isnil(call_sym) || isnil(vt_new_sym) || isnil(vt_free_sym)
		|| isnil(v_new_str_sym) || isnil(v_new_tup_sym) || isnil(nchild_sym)
		|| isnil(child_sym) || isnil(u64_sym) || isnil(u32_sym) || isnil(str_sym)
		|| isnil(vunref_sym) || isnil(errfree_sym) || isnil(ounref_sym) {
		dl.close(gobj)
		dl.close(glib)
		dl.close(gio)
		return error('required libgio/libglib symbols missing')
	}
	return GioDbusApi{
		gio:        gio
		glib:       glib
		gobj:       gobj
		bus_get:    FnGBusGetSync(bus_get_sym)
		call_sync:  FnGDbusConnectionCallSync(call_sym)
		vt_new:     FnGVariantTypeNew(vt_new_sym)
		vt_free:    FnGVariantTypeFree(vt_free_sym)
		v_new_str:  FnGVariantNewString(v_new_str_sym)
		v_new_tup:  FnGVariantNewTuple(v_new_tup_sym)
		n_children: FnGVariantNChildren(nchild_sym)
		get_child:  FnGVariantGetChildValue(child_sym)
		get_u64:    FnGVariantGetUint64(u64_sym)
		get_u32:    FnGVariantGetUint32(u32_sym)
		get_str:    FnGVariantGetString(str_sym)
		v_unref:    FnGVariantUnref(vunref_sym)
		err_free:   FnGErrorFree(errfree_sym)
		obj_unref:  FnGObjectUnref(ounref_sym)
	}
}

fn query_dbus_owner_comm(api GioDbusApi, conn voidptr, bus_name string) string {
	// 1. org.freedesktop.DBus.GetNameOwner(bus_name) -> (s)
	str_v := api.v_new_str(&char(bus_name.str))
	if isnil(str_v) {
		return ''
	}
	children := [str_v]
	params := api.v_new_tup(unsafe { &children[0] }, uint(1))
	if isnil(params) {
		api.v_unref(str_v)
		return ''
	}
	vtype_s := api.vt_new(c'(s)')
	if isnil(vtype_s) {
		api.v_unref(params)
		return ''
	}
	mut gerr := unsafe { nil }
	owner_reply := api.call_sync(conn, c'org.freedesktop.DBus', c'/org/freedesktop/DBus',
		c'org.freedesktop.DBus', c'GetNameOwner', params, vtype_s, 0, 500, unsafe { nil },
		&gerr)
	api.vt_free(vtype_s)
	if !isnil(gerr) {
		api.err_free(gerr)
		gerr = unsafe { nil }
	}
	if isnil(owner_reply) {
		return ''
	}
	defer { api.v_unref(owner_reply) }
	if api.n_children(owner_reply) < 1 {
		return ''
	}
	owner_child := api.get_child(owner_reply, uint(0))
	if isnil(owner_child) {
		return ''
	}
	mut slen := uint(0)
	c_owner := api.get_str(owner_child, &slen)
	owner_name := if !isnil(c_owner) { unsafe { c_owner.vstring().clone() } } else { '' }
	api.v_unref(owner_child)
	if owner_name == '' {
		return ''
	}

	// 2. org.freedesktop.DBus.GetConnectionUnixProcessID(owner_name) -> (u)
	str_v2 := api.v_new_str(&char(owner_name.str))
	if isnil(str_v2) {
		return ''
	}
	children2 := [str_v2]
	params2 := api.v_new_tup(unsafe { &children2[0] }, uint(1))
	if isnil(params2) {
		api.v_unref(str_v2)
		return ''
	}
	vtype_u := api.vt_new(c'(u)')
	if isnil(vtype_u) {
		api.v_unref(params2)
		return ''
	}
	pid_reply := api.call_sync(conn, c'org.freedesktop.DBus', c'/org/freedesktop/DBus',
		c'org.freedesktop.DBus', c'GetConnectionUnixProcessID', params2, vtype_u, 0, 500,
		unsafe { nil }, &gerr)
	api.vt_free(vtype_u)
	if !isnil(gerr) {
		api.err_free(gerr)
		gerr = unsafe { nil }
	}
	if isnil(pid_reply) {
		return ''
	}
	defer { api.v_unref(pid_reply) }
	if api.n_children(pid_reply) < 1 {
		return ''
	}
	pid_child := api.get_child(pid_reply, uint(0))
	if isnil(pid_child) {
		return ''
	}
	pid := api.get_u32(pid_child)
	api.v_unref(pid_child)
	if pid == 0 {
		return ''
	}
	return (os.read_file('/proc/${pid}/comm') or { '' }).trim_space()
}

fn query_gnome_idle_probe() IdleProbeResult {
	if os.getenv('DBUS_SESSION_BUS_ADDRESS').trim_space() == '' {
		return IdleProbeResult{
			reason: 'gnome_mutter: DBUS_SESSION_BUS_ADDRESS is unset'
		}
	}
	api := load_gio_dbus_api() or {
		return IdleProbeResult{
			reason: 'gnome_mutter: ${err.msg()}'
		}
	}
	defer { api.close() }
	mut gerr := unsafe { nil }
	conn := api.bus_get(2, unsafe { nil }, &gerr)
	if !isnil(gerr) {
		api.err_free(gerr)
		gerr = unsafe { nil }
	}
	if isnil(conn) {
		return IdleProbeResult{
			reason: 'gnome_mutter: session D-Bus unavailable'
		}
	}
	defer { api.obj_unref(conn) }
	vtype := api.vt_new(c'(t)')
	if isnil(vtype) {
		return IdleProbeResult{
			reason: 'gnome_mutter: failed to allocate variant type'
		}
	}
	defer { api.vt_free(vtype) }
	reply := api.call_sync(conn, c'org.gnome.Mutter.IdleMonitor',
		c'/org/gnome/Mutter/IdleMonitor/Core', c'org.gnome.Mutter.IdleMonitor',
		c'GetIdletime', unsafe { nil }, vtype, 0, 750, unsafe { nil }, &gerr)
	if !isnil(gerr) {
		api.err_free(gerr)
		gerr = unsafe { nil }
	}
	if isnil(reply) {
		return IdleProbeResult{
			reason: 'gnome_mutter: org.gnome.Mutter.IdleMonitor unavailable'
		}
	}
	defer { api.v_unref(reply) }
	if api.n_children(reply) < 1 {
		return IdleProbeResult{
			reason: 'gnome_mutter: empty reply'
		}
	}
	child := api.get_child(reply, uint(0))
	if isnil(child) {
		return IdleProbeResult{
			reason: 'gnome_mutter: invalid reply child'
		}
	}
	defer { api.v_unref(child) }
	return IdleProbeResult{
		idle_ms: api.get_u64(child)
		source:  'gnome_mutter'
	}
}

// query_freedesktop_screensaver_idle_probe queries `org.freedesktop.ScreenSaver`
// only when the service's return unit (milliseconds vs seconds) can be
// determined reliably from its owning process or desktop environment.
fn query_freedesktop_screensaver_idle_probe() IdleProbeResult {
	if os.getenv('DBUS_SESSION_BUS_ADDRESS').trim_space() == '' {
		return IdleProbeResult{
			reason: 'freedesktop_screensaver: DBUS_SESSION_BUS_ADDRESS is unset'
		}
	}
	api := load_gio_dbus_api() or {
		return IdleProbeResult{
			reason: 'freedesktop_screensaver: ${err.msg()}'
		}
	}
	defer { api.close() }
	mut gerr := unsafe { nil }
	conn := api.bus_get(2, unsafe { nil }, &gerr)
	if !isnil(gerr) {
		api.err_free(gerr)
		gerr = unsafe { nil }
	}
	if isnil(conn) {
		return IdleProbeResult{
			reason: 'freedesktop_screensaver: session D-Bus unavailable'
		}
	}
	defer { api.obj_unref(conn) }

	owner_comm := query_dbus_owner_comm(api, conn, 'org.freedesktop.ScreenSaver')
	unit := classify_screensaver_unit(owner_comm, os.getenv('XDG_CURRENT_DESKTOP'))
	if unit == .unknown {
		detail := if owner_comm != '' {
			'owner "${owner_comm}" has unknown GetSessionIdleTime units'
		} else {
			'org.freedesktop.ScreenSaver has no known owner or unit'
		}
		return IdleProbeResult{
			reason: 'freedesktop_screensaver: ${detail}'
		}
	}

	vtype := api.vt_new(c'(u)')
	if isnil(vtype) {
		return IdleProbeResult{
			reason: 'freedesktop_screensaver: failed to allocate variant type'
		}
	}
	defer { api.vt_free(vtype) }
	reply := api.call_sync(conn, c'org.freedesktop.ScreenSaver', c'/org/freedesktop/ScreenSaver',
		c'org.freedesktop.ScreenSaver', c'GetSessionIdleTime', unsafe { nil }, vtype, 0,
		750, unsafe { nil }, &gerr)
	if !isnil(gerr) {
		api.err_free(gerr)
		gerr = unsafe { nil }
	}
	if isnil(reply) {
		return IdleProbeResult{
			reason: 'freedesktop_screensaver: GetSessionIdleTime call failed'
		}
	}
	defer { api.v_unref(reply) }
	if api.n_children(reply) < 1 {
		return IdleProbeResult{
			reason: 'freedesktop_screensaver: empty reply'
		}
	}
	child := api.get_child(reply, uint(0))
	if isnil(child) {
		return IdleProbeResult{
			reason: 'freedesktop_screensaver: invalid reply child'
		}
	}
	defer { api.v_unref(child) }
	raw := u64(api.get_u32(child))
	if scaled := scale_screensaver_idle_value(raw, unit) {
		return IdleProbeResult{
			idle_ms: scaled
			source:  'freedesktop_screensaver'
		}
	}
	return IdleProbeResult{
		reason: 'freedesktop_screensaver: unknown idle unit'
	}
}

// query_x11_sync_idle_probe queries the X11 SYNC `IDLETIME` system counter
// dynamically via `libX11.so.6` and `libXext.so.6`. This requires no `libXss`
// dependency and always reports milliseconds.
fn query_x11_sync_idle_probe() IdleProbeResult {
	if is_wayland_session() {
		return IdleProbeResult{
			reason: 'x11_sync: skipped in Wayland session'
		}
	}
	if os.getenv('DISPLAY').trim_space() == '' {
		return IdleProbeResult{
			reason: 'x11_sync: DISPLAY is unset'
		}
	}
	x11 := dl.open('libX11.so.6', dl.rtld_lazy)
	if isnil(x11) {
		return IdleProbeResult{
			reason: 'x11_sync: libX11.so.6 unavailable'
		}
	}
	defer { dl.close(x11) }
	xext := dl.open('libXext.so.6', dl.rtld_lazy)
	if isnil(xext) {
		return IdleProbeResult{
			reason: 'x11_sync: libXext.so.6 unavailable'
		}
	}
	defer { dl.close(xext) }

	open_sym := dl.sym(x11, 'XOpenDisplay')
	close_sym := dl.sym(x11, 'XCloseDisplay')
	init_sym := dl.sym(xext, 'XSyncInitialize')
	list_sym := dl.sym(xext, 'XSyncListSystemCounters')
	query_sym := dl.sym(xext, 'XSyncQueryCounter')
	free_sym := dl.sym(xext, 'XSyncFreeSystemCounterList')
	if isnil(open_sym) || isnil(close_sym) || isnil(init_sym) || isnil(list_sym)
		|| isnil(query_sym) || isnil(free_sym) {
		return IdleProbeResult{
			reason: 'x11_sync: required XSync symbols missing in libXext.so.6'
		}
	}
	open_fn := FnXOpenDisplay(open_sym)
	close_fn := FnXCloseDisplay(close_sym)
	init_fn := FnXSyncInitialize(init_sym)
	list_fn := FnXSyncListSystemCounters(list_sym)
	query_fn := FnXSyncQueryCounter(query_sym)
	free_fn := FnXSyncFreeSystemCounterList(free_sym)

	dpy := open_fn(unsafe { &char(nil) })
	if isnil(dpy) {
		return IdleProbeResult{
			reason: 'x11_sync: XOpenDisplay failed'
		}
	}
	defer { _ = close_fn(dpy) }

	mut major := i32(0)
	mut minor := i32(0)
	if init_fn(dpy, &major, &minor) == 0 {
		return IdleProbeResult{
			reason: 'x11_sync: XSync extension not supported by X server'
		}
	}
	mut n_counters := i32(0)
	counters := list_fn(dpy, &n_counters)
	if isnil(counters) || n_counters <= 0 {
		if !isnil(counters) {
			free_fn(counters)
		}
		return IdleProbeResult{
			reason: 'x11_sync: no XSync system counters available'
		}
	}
	defer { free_fn(counters) }

	mut idle_counter := unsafe { nil }
	mut found := false
	for i := 0; i < int(n_counters); i++ {
		c := unsafe { counters[i] }
		if !isnil(c.name) && unsafe { c.name.vstring() } == 'IDLETIME' {
			idle_counter = c.counter
			found = true
			break
		}
	}
	if !found {
		return IdleProbeResult{
			reason: 'x11_sync: IDLETIME counter not advertised by X server'
		}
	}
	mut val := XSyncValue{}
	if query_fn(dpy, idle_counter, &val) == 0 {
		return IdleProbeResult{
			reason: 'x11_sync: XSyncQueryCounter(IDLETIME) failed'
		}
	}
	if ms := xsync_value_to_ms(val) {
		return IdleProbeResult{
			idle_ms: ms
			source:  'x11_sync'
		}
	}
	return IdleProbeResult{
		reason: 'x11_sync: negative IDLETIME counter value'
	}
}

// query_x11_xss_idle_probe probes X11 MIT-SCREEN-SAVER dynamically via dlopen
// (`libXss.so.1`) as a fallback when X11 SYNC `IDLETIME` is unavailable.
fn query_x11_xss_idle_probe() IdleProbeResult {
	if is_wayland_session() {
		return IdleProbeResult{
			reason: 'x11_xss: skipped in Wayland session'
		}
	}
	if os.getenv('DISPLAY').trim_space() == '' {
		return IdleProbeResult{
			reason: 'x11_xss: DISPLAY is unset'
		}
	}
	x11 := dl.open('libX11.so.6', dl.rtld_lazy)
	if isnil(x11) {
		return IdleProbeResult{
			reason: 'x11_xss: libX11.so.6 unavailable'
		}
	}
	defer { dl.close(x11) }
	xss := dl.open('libXss.so.1', dl.rtld_lazy)
	if isnil(xss) {
		return IdleProbeResult{
			reason: 'x11_xss: libXss.so.1 unavailable'
		}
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
		return IdleProbeResult{
			reason: 'x11_xss: required libXss symbols missing'
		}
	}
	open_fn := FnXOpenDisplay(open_sym)
	root_fn := FnXDefaultRootWindow(root_sym)
	close_fn := FnXCloseDisplay(close_sym)
	xfree_fn := FnXFree(xfree_sym)
	alloc_fn := FnXssAllocInfo(alloc_sym)
	query_fn := FnXssQueryInfo(query_sym)

	dpy := open_fn(unsafe { &char(nil) })
	if isnil(dpy) {
		return IdleProbeResult{
			reason: 'x11_xss: XOpenDisplay failed'
		}
	}
	defer { _ = close_fn(dpy) }
	info := alloc_fn()
	if isnil(info) {
		return IdleProbeResult{
			reason: 'x11_xss: XScreenSaverAllocInfo failed'
		}
	}
	defer { _ = xfree_fn(voidptr(info)) }
	root_win := root_fn(dpy)
	if query_fn(dpy, root_win, info) == 0 {
		return IdleProbeResult{
			reason: 'x11_xss: XScreenSaverQueryInfo failed'
		}
	}
	return IdleProbeResult{
		idle_ms: u64(info.idle)
		source:  'x11_xss'
	}
}

fn run_sync_idle_fallbacks_probe() IdleProbeResult {
	mut reasons := []string{}
	if !is_wayland_session() {
		// On X11, ask the X server first (SYNC IDLETIME, then MIT-SCREEN-SAVER),
		// before falling back to D-Bus services.
		sync_res := query_x11_sync_idle_probe()
		if sync_res.idle_ms != none {
			return sync_res
		}
		if sync_res.reason != '' {
			reasons << sync_res.reason
		}
		xss_res := query_x11_xss_idle_probe()
		if xss_res.idle_ms != none {
			return xss_res
		}
		if xss_res.reason != '' {
			reasons << xss_res.reason
		}
	}
	gnome_res := query_gnome_idle_probe()
	if gnome_res.idle_ms != none {
		return gnome_res
	}
	if gnome_res.reason != '' {
		reasons << gnome_res.reason
	}
	// ScreenSaver is queried last and only where its return unit is known.
	ss_res := query_freedesktop_screensaver_idle_probe()
	if ss_res.idle_ms != none {
		return ss_res
	}
	if ss_res.reason != '' {
		reasons << ss_res.reason
	}
	return IdleProbeResult{
		reason: reasons.join('; ')
	}
}

// platform_probe_user_idle probes Linux desktop user idle milliseconds and
// returns either the active backend source or a diagnostic reason on failure.
fn platform_probe_user_idle() IdleProbeResult {
	mut reasons := []string{}
	if is_wayland_session() {
		wl_res := query_wayland_ext_idle_probe()
		if wl_res.idle_ms != none {
			record_last_unavailable_reason('')
			return wl_res
		}
		if wl_res.reason != '' {
			reasons << wl_res.reason
		}
	}
	if os.getenv('DBUS_SESSION_BUS_ADDRESS').trim_space() == ''
		&& os.getenv('DISPLAY').trim_space() == '' {
		if reasons.len == 0 {
			reasons << 'headless session (WAYLAND_DISPLAY, DISPLAY, and DBUS_SESSION_BUS_ADDRESS are unset)'
		}
		joined := reasons.join('; ')
		record_last_unavailable_reason(joined)
		return IdleProbeResult{
			reason: joined
		}
	}
	ch := chan IdleProbeResult{cap: 1}
	spawn fn [ch] () {
		ch <- run_sync_idle_fallbacks_probe()
	}()
	select {
		res := <-ch {
			if res.idle_ms != none {
				record_last_unavailable_reason('')
				return res
			}
			if res.reason != '' {
				reasons << res.reason
			}
			joined := reasons.join('; ')
			record_last_unavailable_reason(joined)
			return IdleProbeResult{
				reason: joined
			}
		}
		750 * time.millisecond {
			reasons << 'idle probe timed out after 750ms'
			joined := reasons.join('; ')
			record_last_unavailable_reason(joined)
			return IdleProbeResult{
				reason: joined
			}
		}
	}
	joined := reasons.join('; ')
	record_last_unavailable_reason(joined)
	return IdleProbeResult{
		reason: joined
	}
}

// platform_user_idle_ms returns Linux desktop user idle milliseconds or `none` on headless hosts.
fn platform_user_idle_ms() ?u64 {
	return platform_probe_user_idle().idle_ms
}
