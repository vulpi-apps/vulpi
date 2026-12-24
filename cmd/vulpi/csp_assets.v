// Build-time HTML inline `<script>` / `<style>` SHA-256 CSP hashing and strict
// Content-Security-Policy synthesis without `'unsafe-inline'` (ADR 0013).
module main

import crypto.sha256
import encoding.base64
import os

// strict_build_csp_default is the build-time CSP baseline containing no
// `'unsafe-inline'` for either `script-src` or `style-src`.
pub const strict_build_csp_default = "default-src 'self' vulpi:; script-src 'self' vulpi:; style-src 'self' vulpi:; img-src 'self' data: blob: vulpi:; font-src 'self' data: vulpi:; connect-src 'self' vulpi:; object-src 'none'; base-uri 'self' vulpi:; frame-ancestors 'none'"

// CspHashReport summarizes inline script/style hashes discovered in bundled
// HTML files and the resulting strict Content-Security-Policy header.
pub struct CspHashReport {
pub:
	// html_files lists the scanned relative HTML file paths.
	html_files []string
	// script_hashes holds W3C `'sha256-<base64>'` hashes for inline `<script>` blocks.
	script_hashes []string
	// style_hashes holds W3C `'sha256-<base64>'` hashes for inline `<style>` blocks.
	style_hashes []string
	// csp is the resolved Content-Security-Policy string with hashes merged in.
	csp string
}

// compute_csp_sha256_token computes the W3C CSP source token `'sha256-<base64>'`
// for `content`.
pub fn compute_csp_sha256_token(content string) string {
	digest := sha256.sum(content.bytes())
	return "'sha256-${base64.encode(digest)}'"
}

// extract_inline_html_blocks extracts the raw inner text of every inline
// `<tag>...</tag>` element in `html`. For `<script>`, elements declaring a
// `src=` attribute or non-executable JSON/importmap MIME types are skipped.
pub fn extract_inline_html_blocks(html string, tag string) []string {
	lower := html.to_lower()
	open_pat := '<${tag}'
	close_pat := '</${tag}'
	mut blocks := []string{}
	mut pos := 0
	for pos < html.len {
		start := lower.index_after(open_pat, pos) or { break }
		after_name := start + open_pat.len
		if after_name >= html.len
			|| html[after_name] !in [`>`, ` `, `\t`, `\n`, `\r`, `/`] {
			pos = after_name
			continue
		}
		gt := html.index_after('>', after_name) or { break }
		open_tag := html[start..gt + 1]
		if open_tag.ends_with('/>') {
			pos = gt + 1
			continue
		}
		close_idx := lower.index_after(close_pat, gt + 1) or { break }
		close_gt := html.index_after('>', close_idx + close_pat.len) or { html.len - 1 }
		pos = close_gt + 1

		open_lower := open_tag.to_lower()
		if tag == 'script' {
			if html_open_tag_has_attr(open_lower, 'src') {
				continue
			}
			if open_lower.contains('application/json') || open_lower.contains('application/ld+json')
				|| open_lower.contains('importmap') {
				continue
			}
		}
		inner := html[gt + 1..close_idx]
		if inner.len > 0 {
			blocks << inner
		}
	}
	return blocks
}

fn html_open_tag_has_attr(open_lower string, attr string) bool {
	needle := '${attr}='
	mut pos := 0
	for pos < open_lower.len {
		idx := open_lower.index_after(needle, pos) or { return false }
		if idx == 0 || open_lower[idx - 1] in [` `, `\t`, `\n`, `\r`] {
			return true
		}
		pos = idx + needle.len
	}
	return false
}

// compute_html_csp_hashes returns `(script_hashes, style_hashes)` for all
// inline `<script>` and `<style>` blocks inside `html`.
pub fn compute_html_csp_hashes(html string) ([]string, []string) {
	mut script_hashes := []string{}
	for blk in extract_inline_html_blocks(html, 'script') {
		h := compute_csp_sha256_token(blk)
		if h !in script_hashes {
			script_hashes << h
		}
	}
	mut style_hashes := []string{}
	for blk in extract_inline_html_blocks(html, 'style') {
		h := compute_csp_sha256_token(blk)
		if h !in style_hashes {
			style_hashes << h
		}
	}
	return script_hashes, style_hashes
}

// merge_csp_hashes merges `script_hashes` into `script-src` and `style_hashes`
// into `style-src` of `base_csp` (defaulting to `strict_build_csp_default`,
// which contains no `'unsafe-inline'` for scripts or styles).
pub fn merge_csp_hashes(base_csp string, script_hashes []string, style_hashes []string) string {
	base := if base_csp.trim_space() != '' {
		base_csp.trim_space()
	} else {
		strict_build_csp_default
	}
	mut directives := []string{}
	mut has_script := false
	mut has_style := false
	for raw_dir in base.split(';') {
		trimmed := raw_dir.trim_space()
		if trimmed == '' {
			continue
		}
		mut tokens := trimmed.split_any(' \t').filter(it != '')
		if tokens.len == 0 {
			continue
		}
		name := tokens[0].to_lower()
		if name == 'script-src' {
			has_script = true
			for h in script_hashes {
				if h != '' && h !in tokens {
					tokens << h
				}
			}
		} else if name == 'style-src' {
			has_style = true
			for h in style_hashes {
				if h != '' && h !in tokens {
					tokens << h
				}
			}
		}
		directives << tokens.join(' ')
	}
	if !has_script && script_hashes.len > 0 {
		mut toks := ['script-src', "'self'", 'vulpi:']
		toks << script_hashes
		directives << toks.join(' ')
	}
	if !has_style && style_hashes.len > 0 {
		mut toks := ['style-src', "'self'", 'vulpi:']
		toks << style_hashes
		directives << toks.join(' ')
	}
	return directives.join('; ')
}

// compute_dist_csp_hashes scans every `.html` / `.htm` file in `dist_abs`
// deterministically and synthesizes a strict CSP header containing SHA-256
// hashes for all bundled inline `<script>` and `<style>` blocks without
// requiring `'unsafe-inline'`.
pub fn compute_dist_csp_hashes(dist_abs string, base_csp string) !CspHashReport {
	files := collect_dist_assets(dist_abs)!
	mut html_files := []string{}
	mut script_hashes := []string{}
	mut style_hashes := []string{}
	for rel in files {
		lower := rel.to_lower()
		if !lower.ends_with('.html') && !lower.ends_with('.htm') {
			continue
		}
		html_files << rel
		content := os.read_file(os.join_path(dist_abs, rel))!
		sh, sth := compute_html_csp_hashes(content)
		for h in sh {
			if h !in script_hashes {
				script_hashes << h
			}
		}
		for h in sth {
			if h !in style_hashes {
				style_hashes << h
			}
		}
	}
	policy := merge_csp_hashes(base_csp, script_hashes, style_hashes)
	return CspHashReport{
		html_files:    html_files
		script_hashes: script_hashes
		style_hashes:  style_hashes
		csp:           policy
	}
}
