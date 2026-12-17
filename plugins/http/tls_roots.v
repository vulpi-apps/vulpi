module http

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
		return windows_export_system_roots_pem()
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

// query_os_proxy_settings returns raw OS proxy configuration lines on macOS and Windows.
fn query_os_proxy_settings() string {
	$if macos && !ios {
		return darwin_query_system_proxy()
	} $else $if windows {
		return windows_query_system_proxy()
	} $else {
		return ''
	}
}
