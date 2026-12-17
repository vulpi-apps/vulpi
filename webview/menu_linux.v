module webview

// vulpi_gtk_menu_set_check_cb registers the C->V callback for native check-item toggles.
fn C.vulpi_gtk_menu_set_check_cb(cb voidptr)

// vulpi_gtk_menu_popup_at displays a GTK context menu at optional coordinates
// and evaluates `closed_script` when the popup closes.
fn C.vulpi_gtk_menu_popup_at(window voidptr, view voidptr, entries voidptr, count int, has_x int, x f64, has_y int, y f64, closed_script &char) int

// on_linux_menu_check_toggle syncs native GTK check-item toggles back into
// the stored V menu tree so subsequent rebuilds preserve the checked state.
fn on_linux_menu_check_toggle(ctx voidptr, c_id &char, checked int) {
	if ctx == unsafe { nil } || c_id == unsafe { nil } {
		return
	}
	id := unsafe { c_id.vstring().clone() }
	if id == '' {
		return
	}
	updated := mutate_stored_menu_tree(u64(ctx), id, .set_checked, '', checked != 0) or {
		return
	}
	store_menu_tree(u64(ctx), updated)
}

// set_menu replaces the native menu bar; an empty tree clears it.
// Main thread only.
pub fn (wv LinuxWebView) set_menu(items []MenuItem) ! {
	prepared := prepare_menu_owned(items, true)!
	if wv.closed || wv.window == nil
		|| (wv.bridge_ctx != unsafe { nil } && wv.bridge_ctx.native_closed) {
		return BackendError{
			message: 'webview: set_menu called on a closed webview'
		}
	}
	unsafe {
		C.vulpi_gtk_menu_set_check_cb(voidptr(on_linux_menu_check_toggle))
		if C.vulpi_gtk_menu_set(wv.window, wv.view, prepared.entries.data, prepared.entries.len) == 0 {
			return BackendError{
				message: 'webview: native menu installation failed'
			}
		}
	}
	store_menu_tree(u64(wv.window), items)
	_ = prepared.scripts.len
	_ = prepared.strings.len
	_ = prepared.rgba_bufs.len
}

// set_accelerator updates the keyboard shortcut of menu item `id`.
pub fn (wv LinuxWebView) set_accelerator(id string, accel string) ! {
	mut canonical := ''
	if accel.trim_space() != '' {
		canonical = parse_accelerator(accel)!.canonical
	}
	updated := mutate_stored_menu_tree(u64(wv.window), id, .set_accelerator, canonical,
		false)!
	wv.set_menu(updated)!
}

// set_checked updates the checked state of check menu item `id`.
pub fn (wv LinuxWebView) set_checked(id string, checked bool) ! {
	updated := mutate_stored_menu_tree(u64(wv.window), id, .set_checked, '', checked)!
	wv.set_menu(updated)!
}

// set_enabled updates the enabled state of menu item `id`.
pub fn (wv LinuxWebView) set_enabled(id string, enabled bool) ! {
	updated := mutate_stored_menu_tree(u64(wv.window), id, .set_enabled, '', enabled)!
	wv.set_menu(updated)!
}

// show_context_menu requests a native popup at the pointer.
// Main thread only; selections are delivered through menu_action_event.
pub fn (wv LinuxWebView) show_context_menu(items []MenuItem) ! {
	wv.show_context_menu_at(items, PopupMenuOptions{})!
}

// show_context_menu_at displays a native GTK popup context menu at optional
// logical `(x, y)` coordinates relative to the webview, falling back to the
// current pointer position when coordinates are omitted.
pub fn (wv LinuxWebView) show_context_menu_at(items []MenuItem, opts PopupMenuOptions) ! {
	prepared := prepare_menu_owned(items, false)!
	if wv.closed || wv.window == nil
		|| (wv.bridge_ctx != unsafe { nil } && wv.bridge_ctx.native_closed) {
		return BackendError{
			message: 'webview: show_context_menu called on a closed webview'
		}
	}
	has_x := if opts.x != none { 1 } else { 0 }
	x_val := opts.x or { 0.0 }
	has_y := if opts.y != none { 1 } else { 0 }
	y_val := opts.y or { 0.0 }
	closed_js := menu_closed_script()
	unsafe {
		if C.vulpi_gtk_menu_popup_at(wv.window, wv.view, prepared.entries.data, prepared.entries.len,
			has_x, x_val, has_y, y_val, closed_js.str) == 0 {
			return BackendError{
				message: 'webview: native context menu failed'
			}
		}
	}
	_ = prepared.scripts.len
	_ = prepared.strings.len
	_ = prepared.rgba_bufs.len
}
