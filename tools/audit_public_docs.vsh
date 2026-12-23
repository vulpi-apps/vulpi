#!/usr/bin/env -S v run

// Audit public V declarations for immediate `//` documentation comments.
import flag

const public_kinds = ['fn', 'struct', 'interface', 'enum', 'type', 'const']
const default_excludes = [
	'examples/**',
	'benchmarks/**',
	'**/*_test.v',
	'**/spv*.v',
	'**/_cfun*.v',
	'**/_ctypes*.v',
	'**/*.c.v',
]

struct MissingDoc {
	path        string
	line        int
	kind        string
	declaration string
}

struct CliOptions {
	root     string
	includes []string
	excludes []string
	summary  bool
}

fn parse_cli(args []string) !CliOptions {
	mut fp := flag.new_flag_parser(args)
	fp.application('audit_public_docs.vsh')
	fp.description('Audit public V declarations for immediate `//` documentation comments.')
	fp.skip_executable()
	fp.limit_free_args(0, 0)!

	root := fp.string('root', 0, '.', 'repository root')
	includes := fp.string_multi('include', 0, 'glob of files to include; may be repeated')
	excludes := fp.string_multi('exclude', 0, 'additional glob of files to exclude; may be repeated')
	summary := fp.bool('summary', 0, false, 'print only summary')
	fp.finalize()!

	return CliOptions{
		root:     root
		includes: includes
		excludes: excludes
		summary:  summary
	}
}

fn git_files(root string) ![]string {
	if !is_dir(root) {
		return error('root directory does not exist: ${root}')
	}
	git_exe := find_abs_path_of_executable('git') or { 'git' }
	mut p := new_process(git_exe)
	p.set_args(['ls-files', '*.v'])
	p.set_work_folder(root)
	p.set_redirect_stdio()
	p.run()
	if p.status == .aborted {
		msg := p.err
		p.close()
		return error('failed to run git ls-files: ${msg}')
	}
	out := p.stdout_slurp()
	err_out := p.stderr_slurp()
	p.wait()
	code := p.code
	p.close()
	if code != 0 {
		return error('git ls-files exited ${code}: ${err_out.trim_space()}')
	}
	mut files := []string{}
	for line in out.split_into_lines() {
		trimmed := line.trim_space()
		if trimmed != '' {
			files << trimmed
		}
	}
	return files
}

fn match_segments(path_parts []string, pat_parts []string, pi int, si int) bool {
	if pi == pat_parts.len {
		return si == path_parts.len
	}
	if pat_parts[pi] == '**' {
		if match_segments(path_parts, pat_parts, pi + 1, si) {
			return true
		}
		return si < path_parts.len && match_segments(path_parts, pat_parts, pi, si + 1)
	}
	if si >= path_parts.len {
		return false
	}
	if !path_parts[si].match_glob(pat_parts[pi]) {
		return false
	}
	return match_segments(path_parts, pat_parts, pi + 1, si + 1)
}

fn path_matches_glob(path string, pattern string) bool {
	clean_path := path.replace('\\', '/').trim_left('./')
	clean_pat := pattern.replace('\\', '/').trim_left('./')
	if clean_pat == '' {
		return false
	}
	if !clean_pat.contains('/') {
		return base(clean_path).match_glob(clean_pat)
	}
	return match_segments(clean_path.split('/'), clean_pat.split('/'), 0, 0)
}

fn matches_any(path string, patterns []string) bool {
	for pattern in patterns {
		if path_matches_glob(path, pattern) {
			return true
		}
	}
	return false
}

fn declaration_kind(line string) ?string {
	stripped := line.trim_left(' \t\r')
	if !stripped.starts_with('pub ') {
		return none
	}
	rest := stripped[4..].trim_left(' \t\r')
	for kind in public_kinds {
		if rest == kind || rest.starts_with(kind + ' ') {
			return kind
		}
	}
	return none
}

fn audit(root string, includes []string, excludes []string) ![]MissingDoc {
	mut missing := []MissingDoc{}
	files := git_files(root)!
	for rel in files {
		if includes.len > 0 && !matches_any(rel, includes) {
			continue
		}
		if matches_any(rel, excludes) {
			continue
		}
		content := read_file(join_path(root, rel)) or {
			return error('failed to read ${rel}: ${err.msg()}')
		}
		lines := content.split_into_lines()
		for idx, line in lines {
			kind := declaration_kind(line) or { continue }
			mut prev_idx := idx - 1
			for prev_idx >= 0 && lines[prev_idx].trim_left(' \t\r').starts_with('@[') {
				prev_idx--
			}
			prev := if prev_idx >= 0 { lines[prev_idx].trim_left(' \t\r') } else { '' }
			if prev.starts_with('//') {
				continue
			}
			missing << MissingDoc{
				path:        rel
				line:        idx + 1
				kind:        kind
				declaration: line.trim_space()
			}
		}
	}
	return missing
}

fn main() {
	opts := parse_cli(arguments()) or {
		eprintln('error: ${err.msg()}')
		exit(2)
	}
	root := abs_path(opts.root)
	mut excludes := default_excludes.clone()
	excludes << opts.excludes

	missing := audit(root, opts.includes, excludes) or {
		eprintln('error: ${err.msg()}')
		exit(1)
	}
	if opts.summary {
		println('missing_public_docs=${missing.len}')
	} else {
		for item in missing {
			println('${item.path}:${item.line}: ${item.kind}: ${item.declaration}')
		}
		println('\nMissing public docs: ${missing.len}')
	}
	if missing.len > 0 {
		exit(1)
	}
}
