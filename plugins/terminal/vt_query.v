// Shared pure-V helpers for scrollback/viewport search, selection text extraction,
// screen formatting, and fallback memory accounting across `BuiltinVtEngine` and
// `WittyVtEngine`.
module terminal

import regex
import strings

const default_max_search_matches = 256
const hard_max_search_matches = 1000

fn clamp_search_max_matches(limit int) int {
	if limit <= 0 {
		return default_max_search_matches
	}
	if limit > hard_max_search_matches {
		return hard_max_search_matches
	}
	return limit
}

fn normalize_selection_mode(mode string) string {
	return match mode.trim_space().to_lower() {
		'char' { 'char' }
		'word' { 'word' }
		'line' { 'line' }
		'block' { 'block' }
		'prompt_output' { 'prompt_output' }
		else { 'none' }
	}
}

fn selection_mode_to_c(mode string) i32 {
	return match normalize_selection_mode(mode) {
		'char' { i32(1) }
		'word' { i32(2) }
		'line' { i32(3) }
		'block' { i32(4) }
		'prompt_output' { i32(5) }
		else { i32(0) }
	}
}

fn selection_mode_from_c(code i32) string {
	return match code {
		1 { 'char' }
		2 { 'word' }
		3 { 'line' }
		4 { 'block' }
		5 { 'prompt_output' }
		else { 'none' }
	}
}

fn format_kind_normalize(raw string) string {
	return match raw.trim_space().to_lower() {
		'vt', 'ansi' { 'vt' }
		'html' { 'html' }
		else { 'plain' }
	}
}

fn format_kind_to_c(raw string) i32 {
	return match format_kind_normalize(raw) {
		'vt' { i32(1) }
		'html' { i32(2) }
		else { i32(0) }
	}
}

fn search_lines(all_lines []string, query string, opts SearchOptions) []SearchMatch {
	if query == '' || all_lines.len == 0 {
		return []SearchMatch{}
	}
	max_out := clamp_search_max_matches(opts.max_matches)
	mut matches := []SearchMatch{}
	if opts.use_regex {
		mut flags := regex.f_nl
		if !opts.case_sensitive {
			flags |= regex.f_ci
		}
		mut re := regex.regex_opt(query) or { return []SearchMatch{} }
		re.flag = flags
		for row_idx, line in all_lines {
			if matches.len >= max_out {
				break
			}
			mut pos := 0
			for pos < line.len && matches.len < max_out {
				start, end := re.find(line[pos..])
				if start < 0 || end <= start {
					break
				}
				abs_start := pos + start
				abs_end := pos + end
				matches << SearchMatch{
					row:       row_idx
					start_col: line[..abs_start].runes().len
					end_col:   line[..abs_end].runes().len
					text:      line[abs_start..abs_end]
				}
				pos = abs_end
			}
		}
		return matches
	}

	needle := if opts.case_sensitive { query } else { query.to_lower() }
	for row_idx, line in all_lines {
		if matches.len >= max_out {
			break
		}
		hay := if opts.case_sensitive { line } else { line.to_lower() }
		mut pos := 0
		for pos <= hay.len - needle.len && matches.len < max_out {
			idx := hay.index_after_(needle, pos)
			if idx < 0 {
				break
			}
			end := idx + needle.len
			matches << SearchMatch{
				row:       row_idx
				start_col: line[..idx].runes().len
				end_col:   line[..end].runes().len
				text:      line[idx..end]
			}
			pos = if end > idx { end } else { idx + 1 }
		}
	}
	return matches
}

fn extract_selection_text(all_lines []string, sel SelectionRange) string {
	if !sel.active || all_lines.len == 0 {
		return ''
	}
	mut r0 := clamp_int(sel.start_row, 0, all_lines.len - 1)
	mut c0 := if sel.start_col < 0 { 0 } else { sel.start_col }
	mut r1 := clamp_int(sel.end_row, 0, all_lines.len - 1)
	mut c1 := if sel.end_col < 0 { 0 } else { sel.end_col }
	if r0 > r1 || (r0 == r1 && c0 > c1) {
		r0, r1 = r1, r0
		c0, c1 = c1, c0
	}
	mode := normalize_selection_mode(sel.mode)
	mut parts := []string{}
	for r in r0 .. r1 + 1 {
		line := all_lines[r]
		if mode == 'line' || mode == 'prompt_output' {
			parts << line
			continue
		}
		runes := line.runes()
		if mode == 'block' {
			lo := clamp_int(if c0 <= c1 { c0 } else { c1 }, 0, runes.len)
			hi := clamp_int(if c0 <= c1 { c1 } else { c0 }, lo, runes.len)
			parts << runes[lo..hi].string()
			continue
		}
		if r0 == r1 {
			lo := clamp_int(c0, 0, runes.len)
			hi := clamp_int(c1, lo, runes.len)
			parts << runes[lo..hi].string()
		} else if r == r0 {
			lo := clamp_int(c0, 0, runes.len)
			parts << runes[lo..].string()
		} else if r == r1 {
			hi := clamp_int(c1, 0, runes.len)
			parts << runes[..hi].string()
		} else {
			parts << line
		}
	}
	return parts.join('\n')
}

fn escape_html_text(s string) string {
	mut b := strings.new_builder(s.len)
	for ch in s.bytes() {
		match ch {
			`&` { b.write_string('&amp;') }
			`<` { b.write_string('&lt;') }
			`>` { b.write_string('&gt;') }
			`"` { b.write_string('&quot;') }
			`'` { b.write_string('&#39;') }
			else { b.write_u8(ch) }
		}
	}
	return b.str()
}

fn format_lines_fallback(lines []string, opts FormatOptions) string {
	mut trimmed := lines.clone()
	if opts.trim {
		for trimmed.len > 0 && trimmed[trimmed.len - 1] == '' {
			trimmed.delete_last()
		}
	}
	kind := format_kind_normalize(opts.format)
	if kind == 'html' {
		mut b := strings.new_builder(64 + trimmed.len * 32)
		b.write_string('<pre>')
		for i, line in trimmed {
			if i > 0 {
				b.write_u8(`\n`)
			}
			b.write_string(escape_html_text(line))
		}
		b.write_string('</pre>')
		return b.str()
	}
	return trimmed.join('\n')
}

fn estimate_builtin_memory_usage(cols int, rows int, scrollback []string) TerminalMemoryUsage {
	cell_bytes := u64(cols) * u64(rows) * u64(sizeof(TerminalCell))
	mut sb_bytes := u64(0)
	for line in scrollback {
		sb_bytes += u64(line.len) + u64(sizeof(string))
	}
	primary_bytes := cell_bytes + sb_bytes
	return TerminalMemoryUsage{
		backend:                  'builtin-v'
		total_bytes:              primary_bytes + cell_bytes
		primary_bytes:            primary_bytes
		primary_grid_bytes:       cell_bytes
		primary_scrollback_bytes: sb_bytes
		primary_cold_bytes:       0
		alternate_bytes:          cell_bytes
		placement_bytes:          0
		page_count:               1
		cold_page_count:          0
		scrollback_rows:          u64(scrollback.len)
	}
}
