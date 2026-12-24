module webview

$if darwin {
	// on_darwin_menu_check_toggle syncs native check-item toggles back into
	// the stored V menu tree so subsequent rebuilds preserve the checked state.
	fn on_darwin_menu_check_toggle(ctx voidptr, c_id &char, checked i32) {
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

	// on_darwin_menu_action dispatches native menu item activations to V-side
	// handlers registered via `on_menu_action`.
	fn on_darwin_menu_action(_ctx voidptr, c_id &char) {
		if c_id == unsafe { nil } {
			return
		}
		id := unsafe { c_id.vstring().clone() }
		if id != '' {
			dispatch_menu_action(id)
		}
	}

	// set_menu replaces the application menu; an empty tree clears it.
	// Main thread only.
	pub fn (wv DarwinWebView) set_menu(items []MenuItem) ! {
		prepared := prepare_menu_owned(items, true)!
		unsafe {
			if wv.closed || wv.handle == nil || C.vulpi_darwin_is_closed(wv.handle) != 0 {
				return BackendError{
					message: 'webview: set_menu called on a closed webview'
				}
			}
			C.vulpi_darwin_menu_set_action_cb(voidptr(on_darwin_menu_action))
			if C.vulpi_darwin_menu_set(wv.handle, prepared.entries.data, prepared.entries.len) == 0 {
				return BackendError{
					message: 'webview: native menu installation failed'
				}
			}
		}
		store_menu_tree(u64(wv.handle), items)
		_ = prepared.scripts.len
		_ = prepared.strings.len
		_ = prepared.rgba_bufs.len
		_ = prepared.png_bufs.len
	}

	// set_accelerator updates the keyboard shortcut of menu item `id` in-place.
	pub fn (wv DarwinWebView) set_accelerator(id string, accel string) ! {
		unsafe {
			if wv.closed || wv.handle == nil || C.vulpi_darwin_is_closed(wv.handle) != 0 {
				return BackendError{
					message: 'webview: set_accelerator called on a closed webview'
				}
			}
		}
		mut canonical := ''
		if accel.trim_space() != '' {
			canonical = parse_accelerator(accel)!.canonical
		}
		updated := mutate_stored_menu_tree(u64(wv.handle), id, .set_accelerator, canonical,
			false)!
		if unsafe { C.vulpi_darwin_menu_update_item_accelerator(wv.handle, id.str, canonical.str) } == 0 {
			wv.set_menu(updated)!
			return
		}
		store_menu_tree(u64(wv.handle), updated)
	}

	// set_accelerators atomically updates multiple keyboard shortcuts in-place (`DESK-11`).
	pub fn (wv DarwinWebView) set_accelerators(updates map[string]string) ! {
		unsafe {
			if wv.closed || wv.handle == nil || C.vulpi_darwin_is_closed(wv.handle) != 0 {
				return BackendError{
					message: 'webview: set_accelerators called on a closed webview'
				}
			}
		}
		updated, normalized := mutate_stored_menu_accelerators(u64(wv.handle), updates)!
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
			if C.vulpi_darwin_menu_update_accelerators(wv.handle, &&char(c_ids.data),
				&&char(c_accels.data), i32(c_ids.len)) == 0 {
				wv.set_menu(updated)!
				return
			}
		}
		store_menu_tree(u64(wv.handle), updated)
		_ = ids.len
		_ = accels.len
	}

	// set_checked updates the checked state of check menu item `id` in-place.
	pub fn (wv DarwinWebView) set_checked(id string, checked bool) ! {
		unsafe {
			if wv.closed || wv.handle == nil || C.vulpi_darwin_is_closed(wv.handle) != 0 {
				return BackendError{
					message: 'webview: set_checked called on a closed webview'
				}
			}
		}
		updated := mutate_stored_menu_tree(u64(wv.handle), id, .set_checked, '', checked)!
		if unsafe {
			C.vulpi_darwin_menu_update_item_checked(wv.handle, id.str, if checked {
				i32(1)
			} else {
				i32(0)
			})
		} == 0 {
			wv.set_menu(updated)!
			return
		}
		store_menu_tree(u64(wv.handle), updated)
	}

	// set_enabled updates the enabled state of menu item `id` in-place.
	pub fn (wv DarwinWebView) set_enabled(id string, enabled bool) ! {
		unsafe {
			if wv.closed || wv.handle == nil || C.vulpi_darwin_is_closed(wv.handle) != 0 {
				return BackendError{
					message: 'webview: set_enabled called on a closed webview'
				}
			}
		}
		updated := mutate_stored_menu_tree(u64(wv.handle), id, .set_enabled, '', enabled)!
		if unsafe {
			C.vulpi_darwin_menu_update_item_enabled(wv.handle, id.str, if enabled {
				i32(1)
			} else {
				i32(0)
			})
		} == 0 {
			wv.set_menu(updated)!
			return
		}
		store_menu_tree(u64(wv.handle), updated)
	}

	// show_context_menu requests a native popup at the pointer.
	// Main thread only; selections are delivered through menu_action_event.
	pub fn (wv DarwinWebView) show_context_menu(items []MenuItem) ! {
		wv.show_context_menu_at(items, PopupMenuOptions{})!
	}

	// show_context_menu_at displays a native Cocoa popup context menu at optional
	// `(x, y)` coordinates, falling back to the pointer location when omitted.
	pub fn (wv DarwinWebView) show_context_menu_at(items []MenuItem, opts PopupMenuOptions) ! {
		prepared := prepare_menu_owned(items, false)!
		has_pos := if opts.x != none || opts.y != none { 1 } else { 0 }
		x_val := opts.x or { 0.0 }
		y_val := opts.y or { 0.0 }
		closed_js := menu_closed_script()
		unsafe {
			if wv.closed || wv.handle == nil || C.vulpi_darwin_is_closed(wv.handle) != 0 {
				return BackendError{
					message: 'webview: show_context_menu called on a closed webview'
				}
			}
			C.vulpi_darwin_menu_set_action_cb(voidptr(on_darwin_menu_action))
			if C.vulpi_darwin_menu_popup_at(wv.handle, prepared.entries.data, prepared.entries.len,
				has_pos, x_val, y_val, closed_js.str) == 0 {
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
}
