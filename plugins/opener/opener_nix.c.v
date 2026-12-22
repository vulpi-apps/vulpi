module opener

import dl
import os

$if !windows {
	#include "@VMODROOT/opener/opener_nix_native.h"

	fn C.vulpi_opener_spawn(exe &char, argv &&char, envp &&char, cwd &char, use_pgroup i32, out_errno &i32) i32
	fn C.vulpi_opener_waitpid(pid i32, out_exit_code &i32) i32

	type FnOpenerGBusGetSync = fn (bus_type i32, cancellable voidptr, err &voidptr) voidptr
	type FnOpenerGDbusCallSync = fn (conn voidptr, bus_name &char, object_path &char, interface_name &char, method_name &char, parameters voidptr, reply_type voidptr, flags i32, timeout_msec i32, cancellable voidptr, err &voidptr) voidptr
	type FnOpenerGVarNewStrv = fn (strv &&char, length int) voidptr
	type FnOpenerGVarNewString = fn (str &char) voidptr
	type FnOpenerGVarNewTuple = fn (children &voidptr, n_children uint) voidptr
	type FnOpenerGVarUnref = fn (val voidptr)
	type FnOpenerGErrorFree = fn (err voidptr)
	type FnOpenerGObjectUnref = fn (obj voidptr)

	fn reap_detached_pid(pid i32) {
		mut code := i32(0)
		_ = C.vulpi_opener_waitpid(pid, &code)
	}

	fn posix_spawn_process(exe string, args []string, opts LaunchOptions, use_pgroup bool) !i32 {
		env_map := build_child_env_map(os.environ(), opts)
		mut argv_strs := []string{cap: args.len + 2}
		argv_strs << exe
		for a in args {
			argv_strs << a
		}
		mut argv_ptrs := []&char{cap: argv_strs.len + 1}
		for s in argv_strs {
			argv_ptrs << unsafe { &char(s.str) }
		}
		argv_ptrs << unsafe { &char(nil) }

		mut env_strs := []string{cap: env_map.len}
		for k, v in env_map {
			env_strs << '${k}=${v}'
		}
		mut env_ptrs := []&char{cap: env_strs.len + 1}
		for s in env_strs {
			env_ptrs << unsafe { &char(s.str) }
		}
		env_ptrs << unsafe { &char(nil) }

		cwd_ptr := if opts.cwd.trim_space() != '' {
			unsafe { &char(opts.cwd.str) }
		} else {
			unsafe { &char(nil) }
		}
		mut err_no := i32(0)
		pid := unsafe {
			C.vulpi_opener_spawn(&char(exe.str), &argv_ptrs[0], &env_ptrs[0], cwd_ptr,
				if use_pgroup { i32(1) } else { i32(0) }, &err_no)
		}
		if pid < 0 {
			return error('vulpi.plugins.opener: failed to launch "${exe}": ${os.posix_get_error_msg(int(err_no))}')
		}
		return pid
	}

	fn posix_wait_pid(pid i32) !int {
		mut code := i32(-1)
		if C.vulpi_opener_waitpid(pid, &code) != 0 {
			return error('vulpi.plugins.opener: waitpid failed')
		}
		return int(code)
	}

	// linux_reveal_via_libgio invokes org.freedesktop.FileManager1.ShowItems
	// directly over libgio-2.0.so.0 without spawning a `gdbus` child process.
	// Returns `none` when libgio is unavailable so callers can fall back cleanly.
	fn linux_reveal_via_libgio(uri string) ?bool {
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

		bus_sym := dl.sym(gio, 'g_bus_get_sync')
		call_sym := dl.sym(gio, 'g_dbus_connection_call_sync')
		strv_sym := dl.sym(glib, 'g_variant_new_strv')
		str_sym := dl.sym(glib, 'g_variant_new_string')
		tuple_sym := dl.sym(glib, 'g_variant_new_tuple')
		unref_sym := dl.sym(glib, 'g_variant_unref')
		err_sym := dl.sym(glib, 'g_error_free')
		ounref_sym := dl.sym(gobj, 'g_object_unref')
		if isnil(bus_sym) || isnil(call_sym) || isnil(strv_sym) || isnil(str_sym)
			|| isnil(tuple_sym) || isnil(unref_sym) || isnil(err_sym) || isnil(ounref_sym) {
			return none
		}

		bus_get := FnOpenerGBusGetSync(bus_sym)
		call_sync := FnOpenerGDbusCallSync(call_sym)
		new_strv := FnOpenerGVarNewStrv(strv_sym)
		new_str := FnOpenerGVarNewString(str_sym)
		new_tuple := FnOpenerGVarNewTuple(tuple_sym)
		v_unref := FnOpenerGVarUnref(unref_sym)
		err_free := FnOpenerGErrorFree(err_sym)
		obj_unref := FnOpenerGObjectUnref(ounref_sym)

		mut gerr := unsafe { nil }
		conn := bus_get(2, unsafe { nil }, &gerr)
		if !isnil(gerr) {
			err_free(gerr)
			gerr = unsafe { nil }
		}
		if isnil(conn) {
			return false
		}
		defer { obj_unref(conn) }

		uri_ptrs := [unsafe { &char(uri.str) }]
		arr_var := new_strv(&uri_ptrs[0], 1)
		startup_var := new_str(c'')
		if isnil(arr_var) || isnil(startup_var) {
			return false
		}
		children := [arr_var, startup_var]
		params := new_tuple(&children[0], uint(2))
		if isnil(params) {
			return false
		}
		reply := call_sync(conn, c'org.freedesktop.FileManager1',
			c'/org/freedesktop/FileManager1', c'org.freedesktop.FileManager1',
			c'ShowItems', params, unsafe { nil }, 0, 3000, unsafe { nil }, &gerr)
		if !isnil(gerr) {
			err_free(gerr)
			gerr = unsafe { nil }
		}
		if isnil(reply) {
			return false
		}
		v_unref(reply)
		return true
	}
}
