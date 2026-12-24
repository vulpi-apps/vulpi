module webview

// vulpi_gtk_menu_set_check_cb registers the C->V callback for native check-item toggles.
fn C.vulpi_gtk_menu_set_check_cb(cb voidptr)

// vulpi_gtk_menu_set_action_cb registers the C->V callback for native menu activations.
fn C.vulpi_gtk_menu_set_action_cb(cb voidptr)

// vulpi_gtk_menu_popup_at displays a GTK context menu at optional coordinates
// and evaluates `closed_script` when the popup closes.
fn C.vulpi_gtk_menu_popup_at(window voidptr, view voidptr, entries voidptr, count i32, has_x i32, x f64, has_y i32, y f64, closed_script &char) i32

fn C.vulpi_gtk_menu_update_item_enabled(window voidptr, id &char, enabled i32) i32
fn C.vulpi_gtk_menu_update_item_checked(window voidptr, id &char, checked i32) i32
fn C.vulpi_gtk_menu_update_item_accelerator(window voidptr, id &char, accel &char) i32
fn C.vulpi_gtk_menu_update_accelerators(window voidptr, ids &&char, accels &&char, count i32) i32

// on_linux_menu_check_toggle syncs native GTK check-item toggles back into
// the stored V menu tree so subsequent rebuilds preserve the checked state.
fn on_linux_menu_check_toggle(ctx voidptr, c_id &char, checked i32) {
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

fn on_linux_menu_action(_ctx voidptr, c_id &char) {
	if c_id == unsafe { nil } {
		return
	}
	id := unsafe { c_id.vstring().clone() }
	if id != '' {
		dispatch_menu_action(id)
	}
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
		C.vulpi_gtk_menu_set_action_cb(voidptr(on_linux_menu_action))
		if C.vulpi_gtk_menu_set(wv.window, wv.view, prepared.entries.data, i32(prepared.entries.len)) == 0 {
			return BackendError{
				message: 'webview: native menu installation failed'
			}
		}
	}
	store_menu_tree(u64(wv.window), items)
	_ = prepared.scripts.len
	_ = prepared.strings.len
	_ = prepared.rgba_bufs.len
	_ = prepared.png_bufs.len
}

// set_accelerator updates the keyboard shortcut of menu item `id` in-place.
pub fn (wv LinuxWebView) set_accelerator(id string, accel string) ! {
	if wv.closed || wv.window == nil
		|| (wv.bridge_ctx != unsafe { nil } && wv.bridge_ctx.native_closed) {
		return BackendError{
			message: 'webview: set_accelerator called on a closed webview'
		}
	}
	mut canonical := ''
	if accel.trim_space() != '' {
		canonical = parse_accelerator(accel)!.canonical
	}
	updated := mutate_stored_menu_tree(u64(wv.window), id, .set_accelerator, canonical,
		false)!
	if C.vulpi_gtk_menu_update_item_accelerator(wv.window, id.str, canonical.str) == 0 {
		wv.set_menu(updated)!
		return
	}
	store_menu_tree(u64(wv.window), updated)
}

// set_accelerators atomically updates multiple keyboard shortcuts in-place (`DESK-11`).
pub fn (wv LinuxWebView) set_accelerators(updates map[string]string) ! {
	if wv.closed || wv.window == nil
		|| (wv.bridge_ctx != unsafe { nil } && wv.bridge_ctx.native_closed) {
		return BackendError{
			message: 'webview: set_accelerators called on a closed webview'
		}
	}
	updated, normalized := mutate_stored_menu_accelerators(u64(wv.window), updates)!
	if normalized.len == 0 {
		return
	}
	mut ids := []string{cap: normalized.len}
	mut accels := []string{cap: normalized.len}
	mut c_ids := []&char{cap: normalized.len}
	mut c_accels := []&char{cap: normalized.len}
	for k, v in normalized {
		ids << k
		accels << v
		c_ids << &char(ids[ids.len - 1].str)
		c_accels << &char(accels[accels.len - 1].str)
	}
	unsafe {
		if C.vulpi_gtk_menu_update_accelerators(wv.window, &&char(c_ids.data), &&char(c_accels.data),
			i32(c_ids.len)) == 0 {
			wv.set_menu(updated)!
			return
		}
	}
	store_menu_tree(u64(wv.window), updated)
	_ = ids.len
	_ = accels.len
}

// set_checked updates the checked state of check menu item `id` in-place.
pub fn (wv LinuxWebView) set_checked(id string, checked bool) ! {
	if wv.closed || wv.window == nil
		|| (wv.bridge_ctx != unsafe { nil } && wv.bridge_ctx.native_closed) {
		return BackendError{
			message: 'webview: set_checked called on a closed webview'
		}
	}
	updated := mutate_stored_menu_tree(u64(wv.window), id, .set_checked, '', checked)!
	if C.vulpi_gtk_menu_update_item_checked(wv.window, id.str, if checked { i32(1) } else { i32(0) }) == 0 {
		wv.set_menu(updated)!
		return
	}
	store_menu_tree(u64(wv.window), updated)
}

// set_enabled updates the enabled state of menu item `id` in-place.
pub fn (wv LinuxWebView) set_enabled(id string, enabled bool) ! {
	if wv.closed || wv.window == nil
		|| (wv.bridge_ctx != unsafe { nil } && wv.bridge_ctx.native_closed) {
		return BackendError{
			message: 'webview: set_enabled called on a closed webview'
		}
	}
	updated := mutate_stored_menu_tree(u64(wv.window), id, .set_enabled, '', enabled)!
	if C.vulpi_gtk_menu_update_item_enabled(wv.window, id.str, if enabled { i32(1) } else { i32(0) }) == 0 {
		wv.set_menu(updated)!
		return
	}
	store_menu_tree(u64(wv.window), updated)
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
	has_x := if opts.x != none { i32(1) } else { i32(0) }
	x_val := opts.x or { 0.0 }
	has_y := if opts.y != none { i32(1) } else { i32(0) }
	y_val := opts.y or { 0.0 }
	closed_js := menu_closed_script()
	unsafe {
		if C.vulpi_gtk_menu_popup_at(wv.window, wv.view, prepared.entries.data, i32(prepared.entries.len),
			has_x, x_val, has_y, y_val, closed_js.str) == 0 {
			return BackendError{
				message: 'webview: native context menu failed'
			}
		}
	}
	_ = prepared.scripts.len
	_ = prepared.strings.len
	_ = prepared.rgba_bufs.len
	_ = prepared.png_bufs.len
}
