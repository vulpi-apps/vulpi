module http

import dl
import os
import strings
import sync

@[heap]
struct SystemCaCache {
mut:
	mu     &sync.Mutex = sync.new_mutex()
	loaded bool
	pem    string
}

const g_system_ca_cache = &SystemCaCache{
	mu: sync.new_mutex()
}

const linux_ca_bundle_candidates = [
	'/etc/ssl/certs/ca-certificates.crt',
	'/etc/pki/tls/certs/ca-bundle.crt',
	'/etc/ssl/ca-bundle.pem',
	'/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem',
	'/etc/ssl/cert.pem',
	'/usr/local/etc/ssl/cert.pem',
]

// resolve_system_ca_bundle returns `(verify_value, in_memory_verification)` for TLS
// validation, honoring `SSL_CERT_FILE` / `SSL_CERT_DIR` and OS trust stores on
// macOS (Security.framework) and Windows (CryptoAPI).
fn resolve_system_ca_bundle() !(string, bool) {
	env_file := os.getenv('SSL_CERT_FILE').trim_space()
	if env_file != '' {
		if !os.is_file(env_file) {
			return error('vulpi.plugins.http: SSL_CERT_FILE does not exist: "${env_file}"')
		}
		return env_file, false
	}
	env_dir := os.getenv('SSL_CERT_DIR').trim_space()
	if env_dir != '' && os.is_dir(env_dir) {
		pem := load_ca_dir_pem(env_dir)
		if pem != '' {
			return pem, true
		}
	}

	mut cache := unsafe { g_system_ca_cache }
	cache.mu.lock()
	if cache.loaded {
		cached := cache.pem
		cache.mu.unlock()
		if cached != '' {
			return cached, true
		}
		return '', false
	}
	cache.mu.unlock()

	pem := load_platform_system_ca_pem()
	cache.mu.lock()
	cache.loaded = true
	cache.pem = pem
	cache.mu.unlock()
	if pem != '' {
		return pem, true
	}
	return '', false
}

// load_ca_dir_pem concatenates PEM certificates found inside `dir`.
fn load_ca_dir_pem(dir string) string {
	entries := os.ls(dir) or { return '' }
	mut sb := strings.new_builder(4096)
	for entry in entries {
		low := entry.to_lower()
		if !low.ends_with('.pem') && !low.ends_with('.crt') && !low.ends_with('.0') {
			continue
		}
		full := os.join_path(dir, entry)
		if !os.is_file(full) {
			continue
		}
		data := os.read_file(full) or { continue }
		if data.contains('-----BEGIN CERTIFICATE-----') {
			sb.write_string(data)
			if !data.ends_with('\n') {
				sb.write_u8(`\n`)
			}
		}
	}
	return sb.str()
}

// load_platform_system_ca_pem exports OS root certificates as a PEM bundle.
fn load_platform_system_ca_pem() string {
	$if macos && !ios {
		pem := darwin_export_system_roots_pem()
		if pem != '' {
			return pem
		}
		if os.is_file('/etc/ssl/cert.pem') {
			return os.read_file('/etc/ssl/cert.pem') or { '' }
		}
		return ''
	} $else $if windows {
		$if use_openssl ? {
			return windows_export_system_roots_pem()
		}
		// V 0.5.3+ net.mbedtls automatically loads and filters the Windows ROOT
		// trust store via `default_ca_store()` when `verify` is empty, skipping
		// stale OS root certificates that mbedTLS cannot parse.
		return ''
	} $else $if android {
		if os.is_dir('/system/etc/security/cacerts') {
			pem := load_ca_dir_pem('/system/etc/security/cacerts')
			if pem != '' {
				return pem
			}
		}
		if os.is_file('/etc/ssl/certs/ca-certificates.crt') {
			return os.read_file('/etc/ssl/certs/ca-certificates.crt') or { '' }
		}
		return ''
	} $else {
		for cand in linux_ca_bundle_candidates {
			if os.is_file(cand) {
				return os.read_file(cand) or { continue }
			}
		}
		return ''
	}
}

type FnHttpGSettingsSchemaSourceGetDefault = fn () voidptr
type FnHttpGSettingsSchemaSourceLookup = fn (source voidptr, schema_id &char, recursive i32) voidptr
type FnHttpGSettingsSchemaUnref = fn (schema voidptr)
type FnHttpGSettingsNew = fn (schema_id &char) voidptr
type FnHttpGSettingsGetString = fn (settings voidptr, key &char) &char
type FnHttpGSettingsGetInt = fn (settings voidptr, key &char) i32
type FnHttpGSettingsGetStrv = fn (settings voidptr, key &char) &&char
type FnHttpGFree = fn (mem voidptr)
type FnHttpGStrfreev = fn (str_array &&char)
type FnHttpGObjectUnref = fn (obj voidptr)

// linux_query_system_proxy reads GNOME GSettings proxy settings
// (`org.gnome.system.proxy`) directly via libgio when available. Returns empty
// string in headless or non-GNOME environments without spawning subprocesses.
fn linux_query_system_proxy() string {
	$if linux && !android {
		gio := dl.open('libgio-2.0.so.0', dl.rtld_lazy)
		if isnil(gio) {
			return ''
		}
		defer { dl.close(gio) }
		glib := dl.open('libglib-2.0.so.0', dl.rtld_lazy)
		if isnil(glib) {
			return ''
		}
		defer { dl.close(glib) }
		gobj := dl.open('libgobject-2.0.so.0', dl.rtld_lazy)
		if isnil(gobj) {
			return ''
		}
		defer { dl.close(gobj) }

		src_def_sym := dl.sym(gio, 'g_settings_schema_source_get_default')
		lookup_sym := dl.sym(gio, 'g_settings_schema_source_lookup')
		sunref_sym := dl.sym(gio, 'g_settings_schema_unref')
		snew_sym := dl.sym(gio, 'g_settings_new')
		sget_str_sym := dl.sym(gio, 'g_settings_get_string')
		sget_int_sym := dl.sym(gio, 'g_settings_get_int')
		sget_strv_sym := dl.sym(gio, 'g_settings_get_strv')
		gfree_sym := dl.sym(glib, 'g_free')
		strfreev_sym := dl.sym(glib, 'g_strfreev')
		ounref_sym := dl.sym(gobj, 'g_object_unref')
		if isnil(src_def_sym) || isnil(lookup_sym) || isnil(sunref_sym) || isnil(snew_sym)
			|| isnil(sget_str_sym) || isnil(sget_int_sym) || isnil(sget_strv_sym)
			|| isnil(gfree_sym) || isnil(strfreev_sym) || isnil(ounref_sym) {
			return ''
		}

		src_def := FnHttpGSettingsSchemaSourceGetDefault(src_def_sym)
		lookup := FnHttpGSettingsSchemaSourceLookup(lookup_sym)
		schema_unref := FnHttpGSettingsSchemaUnref(sunref_sym)
		settings_new := FnHttpGSettingsNew(snew_sym)
		get_str := FnHttpGSettingsGetString(sget_str_sym)
		get_int := FnHttpGSettingsGetInt(sget_int_sym)
		get_strv := FnHttpGSettingsGetStrv(sget_strv_sym)
		g_free := FnHttpGFree(gfree_sym)
		g_strfreev := FnHttpGStrfreev(strfreev_sym)
		obj_unref := FnHttpGObjectUnref(ounref_sym)

		src := src_def()
		if isnil(src) {
			return ''
		}
		base_schema := lookup(src, c'org.gnome.system.proxy', 1)
		if isnil(base_schema) {
			return ''
		}
		schema_unref(base_schema)

		base_gs := settings_new(c'org.gnome.system.proxy')
		if isnil(base_gs) {
			return ''
		}
		defer { obj_unref(base_gs) }

		mode_ptr := get_str(base_gs, c'mode')
		if isnil(mode_ptr) {
			return ''
		}
		mode := unsafe { cstring_to_vstring(mode_ptr) }.clone()
		g_free(voidptr(mode_ptr))
		if mode != 'manual' {
			return ''
		}

		mut sb := strings.new_builder(256)
		for kind in ['http', 'https', 'socks'] {
			schema_name := 'org.gnome.system.proxy.${kind}'
			sub_schema := lookup(src, &char(schema_name.str), 1)
			if isnil(sub_schema) {
				continue
			}
			schema_unref(sub_schema)
			sub_gs := settings_new(&char(schema_name.str))
			if isnil(sub_gs) {
				continue
			}
			h_ptr := get_str(sub_gs, c'host')
			port := int(get_int(sub_gs, c'port'))
			obj_unref(sub_gs)
			if !isnil(h_ptr) {
				host := unsafe { cstring_to_vstring(h_ptr) }.trim_space()
				g_free(voidptr(h_ptr))
				if host != '' && port > 0 {
					proxy_scheme := if kind == 'socks' { 'socks5' } else { 'http' }
					formatted_host := if host.contains(':') && !host.starts_with('[') {
						'[${host}]'
					} else {
						host
					}
					sb.write_string('${kind}=${proxy_scheme}://${formatted_host}:${port}\n')
				}
			}
		}

		ign_ptr := get_strv(base_gs, c'ignore-hosts')
		if !isnil(ign_ptr) {
			mut bypass_items := []string{}
			mut idx := 0
			for {
				item_ptr := unsafe { ign_ptr[idx] }
				if isnil(item_ptr) {
					break
				}
				item := unsafe { cstring_to_vstring(item_ptr) }.trim_space()
				if item != '' {
					bypass_items << item
				}
				idx++
			}
			g_strfreev(ign_ptr)
			if bypass_items.len > 0 {
				sb.write_string('bypass=' + bypass_items.join(',') + '\n')
			}
		}
		return sb.str()
	}
	return ''
}

// query_os_proxy_settings returns raw OS proxy configuration lines on macOS,
// Windows, and Linux desktop sessions (GNOME GSettings fallback).
fn query_os_proxy_settings() string {
	$if macos && !ios {
		return darwin_query_system_proxy()
	} $else $if windows {
		return windows_query_system_proxy()
	} $else {
		return linux_query_system_proxy()
	}
}
