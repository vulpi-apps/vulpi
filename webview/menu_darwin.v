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

	// set_accelerator updates the keyboard shortcut of menu item `id`.
	pub fn (wv DarwinWebView) set_accelerator(id string, accel string) ! {
		mut canonical := ''
		if accel.trim_space() != '' {
			canonical = parse_accelerator(accel)!.canonical
		}
		updated := mutate_stored_menu_tree(u64(wv.handle), id, .set_accelerator, canonical,
			false)!
		wv.set_menu(updated)!
	}

	// set_accelerators atomically updates multiple keyboard shortcuts (`DESK-11`).
	pub fn (wv DarwinWebView) set_accelerators(updates map[string]string) ! {
		updated, normalized := mutate_stored_menu_accelerators(u64(wv.handle), updates)!
		if normalized.len == 0 {
			return
		}
		wv.set_menu(updated)!
	}

	// set_checked updates the checked state of check menu item `id`.
	pub fn (wv DarwinWebView) set_checked(id string, checked bool) ! {
		updated := mutate_stored_menu_tree(u64(wv.handle), id, .set_checked, '', checked)!
		wv.set_menu(updated)!
	}

	// set_enabled updates the enabled state of menu item `id`.
	pub fn (wv DarwinWebView) set_enabled(id string, enabled bool) ! {
		updated := mutate_stored_menu_tree(u64(wv.handle), id, .set_enabled, '', enabled)!
		wv.set_menu(updated)!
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
