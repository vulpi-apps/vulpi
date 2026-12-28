// Configurable app response headers (COOP/COEP/CORP for crossOriginIsolated),
// strict build-time CSP hash/nonce helpers, and opt-in JS prototype freezing
// for vulpi.webview (ADR 0013).
module webview

import crypto.rand
import crypto.sha256
import encoding.base64

// strict_csp_header is a strict Content-Security-Policy with neither
// `'unsafe-inline'` for scripts nor `'unsafe-inline'` for styles. Build-time
// CSP hashing (`cmd/vulpi/csp_assets.v`) starts from this policy and appends
// SHA-256 digests for any bundled inline `<script>` / `<style>` blocks.
pub const strict_csp_header = "default-src 'self' vulpi:; script-src 'self' vulpi:; style-src 'self' vulpi:; img-src 'self' data: blob: vulpi:; font-src 'self' data: vulpi:; connect-src 'self' vulpi:; object-src 'none'; base-uri 'self' vulpi:; frame-ancestors 'none'"

// freeze_prototype_init_script freezes core JavaScript built-in prototypes at
// document start before application scripts execute, mitigating prototype
// pollution attacks when `security.freeze_prototype` is enabled.
pub const freeze_prototype_init_script = '(function () {
  "use strict";
  var protos = [
    Object.prototype,
    Array.prototype,
    Function.prototype,
    typeof Map === "function" ? Map.prototype : null,
    typeof Set === "function" ? Set.prototype : null,
    typeof Promise === "function" ? Promise.prototype : null
  ];
  for (var i = 0; i < protos.length; i++) {
    if (protos[i]) {
      try { Object.freeze(protos[i]); } catch (_e) {}
    }
  }
})();
'

const forbidden_response_header_names = ['content-length', 'transfer-encoding', 'host', 'connection',
	'keep-alive', 'upgrade', 'te', 'trailer', 'set-cookie']

// validate_response_header verifies that an HTTP response header name and
// value are free of CRLF/NUL injection and do not override transport framing
// headers.
pub fn validate_response_header(name string, value string) ! {
	n := name.trim_space()
	if n == '' || n.len > 128 {
		return error('webview.security: invalid response header name "${name}"')
	}
	for ch in n {
		is_tchar := (ch >= `a` && ch <= `z`) || (ch >= `A` && ch <= `Z`)
			|| (ch >= `0` && ch <= `9`) || ch in [`-`, `_`, `.`, `!`, `#`, `$`, `%`, `&`, `'`,
			`*`, `+`, `^`, u8(96), `|`, `~`]
		if !is_tchar {
			return error('webview.security: illegal character in response header name "${name}"')
		}
	}
	if n.to_lower() in forbidden_response_header_names {
		return error('webview.security: response header "${name}" cannot be overridden')
	}
	if value.len > 8192 {
		return error('webview.security: response header "${name}" value exceeds 8192 bytes')
	}
	for ch in value {
		if ch == `\r` || ch == `\n` || ch == 0 {
			return error('webview.security: response header "${name}" contains forbidden control character')
		}
	}
}

// set_response_headers configures additional validated HTTP response headers
// emitted on `vulpi://app/` asset responses (for example
// `Cross-Origin-Opener-Policy: same-origin` and
// `Cross-Origin-Embedder-Policy: require-corp`).
pub fn (mut r ProtocolRegistry) set_response_headers(headers map[string]string) ! {
	mut clean := map[string]string{}
	for k, v in headers {
		validate_response_header(k, v)!
		clean[k.trim_space()] = v.trim_space()
	}
	r.mu.@lock()
	defer { r.mu.unlock() }
	r.custom_response_headers = clean.clone()
}

// response_headers returns a snapshot of the configured custom response
// headers emitted on `vulpi://app/` responses.
pub fn (r ProtocolRegistry) response_headers() map[string]string {
	mut mu := r.mu
	mu.lock()
	defer { mu.unlock() }
	return r.custom_response_headers.clone()
}

// enable_cross_origin_isolation sets `Cross-Origin-Opener-Policy: same-origin`,
// `Cross-Origin-Embedder-Policy: require-corp`, and
// `Cross-Origin-Resource-Policy: same-origin` on `vulpi://app/` responses so
// pages reach `crossOriginIsolated === true` (enabling `SharedArrayBuffer` and
// threaded WebAssembly where supported by the engine).
pub fn (mut r ProtocolRegistry) enable_cross_origin_isolation() {
	r.mu.@lock()
	defer { r.mu.unlock() }
	r.custom_response_headers['Cross-Origin-Opener-Policy'] = 'same-origin'
	r.custom_response_headers['Cross-Origin-Embedder-Policy'] = 'require-corp'
	r.custom_response_headers['Cross-Origin-Resource-Policy'] = 'same-origin'
}

// set_csp_nonce_enabled enables or disables per-response cryptographic CSP
// nonces on `text/html` documents served from `vulpi://app/`.
pub fn (mut r ProtocolRegistry) set_csp_nonce_enabled(enabled bool) {
	r.mu.@lock()
	defer { r.mu.unlock() }
	r.csp_nonce_enabled = enabled
}

// compute_csp_sha256_hash returns the W3C CSP SHA-256 source expression
// (`'sha256-<base64>'`) for `content`.
pub fn compute_csp_sha256_hash(content string) string {
	digest := sha256.sum(content.bytes())
	return "'sha256-${base64.encode(digest)}'"
}

// generate_csp_nonce returns a fresh 128-bit CSPRNG base64 CSP nonce token.
pub fn generate_csp_nonce() !string {
	raw := rand.bytes(16) or {
		return error('webview.security: failed generating CSP nonce: ${err.msg()}')
	}
	return base64.encode(raw)
}

// inject_csp_sources_into_policy merges `script_sources` into `script-src` and
// `style_sources` into `style-src` of `policy`, stripping `'unsafe-inline'`
// when `strip_unsafe_inline` is true.
pub fn inject_csp_sources_into_policy(policy string, script_sources []string, style_sources []string, strip_unsafe_inline bool) string {
	base := if policy.trim_space() != '' { policy.trim_space() } else { strict_csp_header }
	mut directives := []string{}
	mut has_script_src := false
	mut has_style_src := false
	for raw_dir in base.split(';') {
		trimmed := raw_dir.trim_space()
		if trimmed == '' {
			continue
		}
		mut tokens := trimmed.split_any(' \t').filter(it != '')
		if tokens.len == 0 {
			continue
		}
		dir_name := tokens[0].to_lower()
		if dir_name == 'script-src' {
			has_script_src = true
			if strip_unsafe_inline {
				tokens = tokens.filter(it != "'unsafe-inline'")
			}
			for src in script_sources {
				if src != '' && src !in tokens {
					tokens << src
				}
			}
		} else if dir_name == 'style-src' {
			has_style_src = true
			if strip_unsafe_inline {
				tokens = tokens.filter(it != "'unsafe-inline'")
			}
			for src in style_sources {
				if src != '' && src !in tokens {
					tokens << src
				}
			}
		}
		directives << tokens.join(' ')
	}
	if !has_script_src && script_sources.len > 0 {
		mut toks := ['script-src', "'self'", 'vulpi:']
		for src in script_sources {
			if src != '' && src !in toks {
				toks << src
			}
		}
		directives << toks.join(' ')
	}
	if !has_style_src && style_sources.len > 0 {
		mut toks := ['style-src', "'self'", 'vulpi:']
		for src in style_sources {
			if src != '' && src !in toks {
				toks << src
			}
		}
		directives << toks.join(' ')
	}
	return directives.join('; ')
}

// inject_csp_nonce_into_policy adds `'nonce-<nonce>'` to both `script-src` and
// `style-src` directives of `policy`.
pub fn inject_csp_nonce_into_policy(policy string, nonce string) string {
	clean := nonce.trim_space()
	if clean == '' {
		return policy
	}
	tok := "'nonce-${clean}'"
	return inject_csp_sources_into_policy(policy, [tok], [tok], false)
}

// apply_csp_nonce_to_html injects `nonce="<nonce>"` onto `<script>` and
// `<style>` opening tags in `html` that do not already declare a `nonce`
// attribute.
pub fn apply_csp_nonce_to_html(html string, nonce string) string {
	clean := nonce.trim_space()
	if clean == '' || (!html.contains('<script') && !html.contains('<SCRIPT')
		&& !html.contains('<style') && !html.contains('<STYLE')) {
		return html
	}
	mut out := html
	for tag in ['script', 'style'] {
		out = stamp_nonce_on_tag(out, tag, clean)
	}
	return out
}

fn stamp_nonce_on_tag(html string, tag string, nonce string) string {
	lower := html.to_lower()
	needle := '<${tag}'
	mut result := []u8{cap: html.len + 64}
	mut pos := 0
	for pos < html.len {
		idx := lower.index_after(needle, pos) or {
			result << html[pos..].bytes()
			break
		}
		after_name := idx + needle.len
		if after_name >= html.len
			|| html[after_name] !in [`>`, ` `, `\t`, `\n`, `\r`, `/`] {
			result << html[pos..after_name].bytes()
			pos = after_name
			continue
		}
		gt := html.index_after('>', after_name) or {
			result << html[pos..].bytes()
			break
		}
		open_tag := html[idx..gt + 1]
		result << html[pos..idx].bytes()
		if open_tag.to_lower().contains('nonce=') {
			result << open_tag.bytes()
		} else {
			result << '<${tag} nonce="${nonce}"${html[after_name..gt + 1]}'.bytes()
		}
		pos = gt + 1
	}
	return result.bytestr()
}
