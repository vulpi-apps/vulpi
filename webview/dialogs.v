// Native single/multi-file, save-file, folder, and message/confirm dialogs.
module webview

import os
import sync
import vulpi.capabilities
import x.json2

// DialogKind selects the kind of native file chooser.
pub enum DialogKind {
	open_file
	save_file
	folder
}

// FileFilter restricts selectable files in open/save dialogs by extension.
pub struct FileFilter {
pub:
	// name is the human-readable filter label (e.g. `Audio files`).
	name string
	// extensions lists lowercase extensions without leading dots (e.g. `['mp3', 'wav']`).
	extensions []string
}

// DialogOptions configures a native chooser.
pub struct DialogOptions {
pub:
	// kind selects an open, save or folder picker.
	kind DialogKind
	// title is an optional UTF-8 window caption.
	title string
	// default_path is an optional initial directory or preselected path.
	default_path string
	// default_name is an optional suggested filename for save dialogs.
	default_name string
	// filters restricts selectable file extensions when non-empty.
	filters []FileFilter
	// multiple allows selecting more than one file in `open_file` dialogs.
	multiple bool
	// confirm_overwrite prompts before replacing an existing file in `save_file` dialogs.
	confirm_overwrite bool = true
}

// DialogResult distinguishes cancellation from selected path(s).
pub struct DialogResult {
pub:
	// cancelled is true when the user dismisses the dialog.
	cancelled bool
	// path is the primary selected filesystem path, or empty on cancellation.
	path string
	// paths lists all selected filesystem paths (including multi-select results).
	paths []string
}

// MessageDialogKind selects the icon and severity of a native message dialog.
pub enum MessageDialogKind {
	info
	warning
	error
	confirm
}

// MessageDialogButtons selects the button layout of a native message dialog.
pub enum MessageDialogButtons {
	ok
	ok_cancel
	yes_no
}

// MessageDialogOptions configures a native message, confirmation, or error dialog.
pub struct MessageDialogOptions {
pub:
	// kind selects info, warning, error, or confirm style.
	kind MessageDialogKind = .info
	// buttons selects `ok`, `ok_cancel`, or `yes_no` buttons.
	buttons MessageDialogButtons = .ok
	// title is the UTF-8 dialog window/heading caption.
	title string
	// message is the UTF-8 body text shown to the user.
	message string
	// ok_label overrides the primary confirm/accept button caption when supported.
	ok_label string
	// cancel_label overrides the secondary cancel/no button caption when supported.
	cancel_label string
}

// MessageDialogResult captures the button choice from `show_message_dialog`.
pub struct MessageDialogResult {
pub:
	// confirmed is true when the user selected OK / Yes.
	confirmed bool
	// button is the normalized chosen button label (`ok`, `cancel`, `yes`, `no`, or custom label).
	button string
}

// DialogAsyncCallback receives the outcome of `pick_path_async`.
pub type DialogAsyncCallback = fn (result DialogResult, err_msg string)

// MessageDialogAsyncCallback receives the outcome of `show_message_dialog_async`.
pub type MessageDialogAsyncCallback = fn (result MessageDialogResult, err_msg string)

// DialogTestHook intercepts `pick_path` calls during automated tests or automation runs.
pub type DialogTestHook = fn (opts DialogOptions) !DialogResult

// MessageDialogTestHook intercepts `show_message_dialog` calls during automated tests or automation runs.
pub type MessageDialogTestHook = fn (opts MessageDialogOptions) !MessageDialogResult

@[heap]
struct DialogTestState {
mut:
	mu                 &sync.Mutex = sync.new_mutex()
	automation_enabled bool
	pick_hook          ?DialogTestHook
	message_hook       ?MessageDialogTestHook
}

const g_dialog_test_state = &DialogTestState{
	mu: sync.new_mutex()
}

// set_dialog_automation_enabled enables or disables deterministic dialog test
// overrides (`VULPI_TEST_DIALOG_RESPONSE` and registered test hooks) for the
// current process when WebDriver automation is active.
pub fn set_dialog_automation_enabled(enabled bool) {
	mut st := g_dialog_test_state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.automation_enabled = enabled
}

// set_dialog_test_hook registers or clears an in-process override for `pick_path`
// (honored only when debug/test mode or automation is enabled).
pub fn set_dialog_test_hook(hook ?DialogTestHook) {
	mut st := g_dialog_test_state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.pick_hook = hook
}

// set_message_dialog_test_hook registers or clears an in-process override for
// `show_message_dialog` (honored only when debug/test mode or automation is enabled).
pub fn set_message_dialog_test_hook(hook ?MessageDialogTestHook) {
	mut st := g_dialog_test_state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.message_hook = hook
}

fn dialog_test_mode_allowed_with_release(is_release bool, allow_automation bool, is_test_or_debug bool, automation_flag bool, env_auto string, env_wv_auto string) bool {
	if is_release && !allow_automation {
		return false
	}
	if is_test_or_debug || automation_flag {
		return true
	}
	for raw in [env_auto, env_wv_auto] {
		val := raw.trim_space().to_lower()
		if val == '1' || val == 'true' {
			return true
		}
	}
	return false
}

fn dialog_test_mode_allowed_with(is_test_or_debug bool, automation_flag bool, env_auto string, env_wv_auto string) bool {
	return dialog_test_mode_allowed_with_release(release_build(), automation_allowed(),
		is_test_or_debug, automation_flag, env_auto, env_wv_auto)
}

fn dialog_test_mode_allowed() bool {
	if !automation_allowed() {
		return false
	}
	mut is_test_or_debug := false
	$if test {
		is_test_or_debug = true
	}
	$if debug {
		is_test_or_debug = true
	}
	mut st := g_dialog_test_state
	st.mu.lock()
	auto_flag := st.automation_enabled
	st.mu.unlock()
	return dialog_test_mode_allowed_with(is_test_or_debug, auto_flag, os.getenv('VULPI_AUTOMATION'),
		os.getenv('VULPI_WEBVIEW_AUTOMATION'))
}

// resolve_save_dialog_dir resolves the fallback initial folder for a save dialog
// to `docs_dir` (when non-empty) or `home_dir` when `default_path` is empty,
// avoiding the process working directory.
pub fn resolve_save_dialog_dir(default_path string, docs_dir string, home_dir string) string {
	trimmed := default_path.trim_space()
	if trimmed != '' {
		return trimmed
	}
	if docs_dir.trim_space() != '' {
		return docs_dir.trim_space()
	}
	return home_dir.trim_space()
}

// resolve_save_dialog_target splits a save dialog's `default_path` into
// `(directory, filename)` when `default_path` points to a file path rather than
// a directory. Explicit `default_name` takes precedence over the split basename.
pub fn resolve_save_dialog_target(default_path string, default_name string, is_dir bool) (string, string) {
	if default_path == '' {
		return '', default_name
	}
	if is_dir || default_path.ends_with('/') || default_path.ends_with('\\') {
		return default_path, default_name
	}
	// Find the last path separator (`/` or `\`).
	mut last_sep := -1
	for i := default_path.len - 1; i >= 0; i-- {
		ch := default_path[i]
		if ch == `/` || ch == `\\` {
			last_sep = i
			break
		}
	}
	mut dir := ''
	mut base := ''
	if last_sep < 0 {
		dir = ''
		base = default_path
	} else if last_sep == 0 {
		dir = default_path[..1]
		base = default_path[1..]
	} else if last_sep == 2 && default_path[1] == `:` {
		// Windows drive root like `C:\report.pdf` or `C:/report.pdf`.
		dir = default_path[..3]
		base = default_path[3..]
	} else {
		dir = default_path[..last_sep]
		base = default_path[last_sep + 1..]
	}
	if base == '' || base == '.' || base == '..' {
		return default_path, default_name
	}
	eff_name := if default_name != '' { default_name } else { base }
	return dir, eff_name
}

fn default_save_dialog_dir() string {
	home := os.home_dir()
	docs := os.join_path(home, 'Documents')
	if home != '' && os.is_dir(docs) {
		return docs
	}
	return home
}

fn effective_dialog_options(opts DialogOptions) DialogOptions {
	if opts.kind != .save_file {
		return opts
	}
	is_existing_dir := opts.default_path != '' && os.is_dir(opts.default_path)
	mut eff_dir, eff_name := resolve_save_dialog_target(opts.default_path, opts.default_name,
		is_existing_dir)
	if eff_dir.trim_space() == '' {
		$if !(linux || android || ios) {
			// Linux C helper prefers g_get_user_special_dir(G_USER_DIRECTORY_DOCUMENTS)
			// with fallback to g_get_home_dir() when default_path is empty.
			// Android SAF and iOS UIDocumentPicker select destinations interactively.
			eff_dir = default_save_dialog_dir()
		}
	}
	if eff_dir == opts.default_path && eff_name == opts.default_name {
		return opts
	}
	return DialogOptions{
		kind:              opts.kind
		title:             opts.title
		default_path:      eff_dir
		default_name:      eff_name
		filters:           opts.filters
		multiple:          opts.multiple
		confirm_overwrite: opts.confirm_overwrite
	}
}

fn parse_test_dialog_response(raw string, opts DialogOptions) DialogResult {
	trimmed := raw.trim_space()
	low := trimmed.to_lower()
	if low == '' || low == 'cancel' || low == 'cancelled' {
		return DialogResult{
			cancelled: true
		}
	}
	mut paths := []string{}
	if trimmed.starts_with('[') {
		decoded := json2.decode[[]string](trimmed) or { []string{} }
		for p in decoded {
			if p.trim_space() != '' {
				paths << p.trim_space()
			}
		}
	} else if trimmed.contains('\x1e') {
		for p in trimmed.split('\x1e') {
			if p.trim_space() != '' {
				paths << p.trim_space()
			}
		}
	} else if opts.multiple && trimmed.contains('|') {
		for p in trimmed.split('|') {
			if p.trim_space() != '' {
				paths << p.trim_space()
			}
		}
	} else {
		paths << trimmed
	}
	if paths.len == 0 {
		return DialogResult{
			cancelled: true
		}
	}
	if !opts.multiple && paths.len > 1 {
		paths = [paths[0]]
	}
	return DialogResult{
		path:  paths[0]
		paths: paths
	}
}

fn parse_test_message_dialog_response(raw string, opts MessageDialogOptions) MessageDialogResult {
	low := raw.trim_space().to_lower()
	confirmed := low in ['ok', 'yes', 'confirm', 'confirmed', 'true', '1']
	btn := if opts.buttons == .ok {
		if opts.ok_label != '' { opts.ok_label } else { 'ok' }
	} else if opts.buttons == .yes_no {
		if confirmed {
			if opts.ok_label != '' { opts.ok_label } else { 'yes' }
		} else {
			if opts.cancel_label != '' { opts.cancel_label } else { 'no' }
		}
	} else {
		if confirmed {
			if opts.ok_label != '' { opts.ok_label } else { 'ok' }
		} else {
			if opts.cancel_label != '' { opts.cancel_label } else { 'cancel' }
		}
	}
	return MessageDialogResult{
		confirmed: confirmed
		button:    btn
	}
}

fn (opts DialogOptions) validate() ! {
	if opts.title.contains('\x00') || opts.title.len > 4096 {
		return InvalidConfigError{
			message: 'webview: invalid dialog title'
		}
	}
	if opts.default_path.contains('\x00') || opts.default_path.len > 8192 {
		return InvalidConfigError{
			message: 'webview: invalid dialog default_path'
		}
	}
	if opts.default_name.contains('\x00') || opts.default_name.len > 1024
		|| opts.default_name.contains('/') || opts.default_name.contains('\\') {
		return InvalidConfigError{
			message: 'webview: invalid dialog default_name'
		}
	}
	_ = encode_dialog_filters(opts.filters)!
}

fn (opts MessageDialogOptions) validate() ! {
	if opts.title.contains('\x00') || opts.title.len > 4096 || opts.message.contains('\x00')
		|| opts.message.len > 16384 || opts.ok_label.contains('\x00')
		|| opts.cancel_label.contains('\x00') {
		return InvalidConfigError{
			message: 'webview: invalid message dialog options'
		}
	}
}

// encode_dialog_filters validates `filters` and encodes them into the
// C ABI wire format (`Name|ext1,ext2\n...`).
fn encode_dialog_filters(filters []FileFilter) !string {
	mut lines := []string{cap: filters.len}
	for flt in filters {
		name := flt.name.trim_space()
		if name == '' || name.contains('\x00') || name.contains('\n') || name.contains('|') {
			return InvalidConfigError{
				message: 'webview: invalid file filter name "${flt.name}"'
			}
		}
		if flt.extensions.len == 0 {
			return InvalidConfigError{
				message: 'webview: file filter "${name}" must include at least one extension'
			}
		}
		mut exts := []string{cap: flt.extensions.len}
		for raw_ext in flt.extensions {
			ext := raw_ext.trim_space().trim_left('.')
			if ext == '' || ext.contains('\x00') || ext.contains('\n') || ext.contains('|')
				|| ext.contains(',') || ext.contains(';') || ext.contains('*') || ext.contains('/')
				|| ext.contains('\\') {
				return InvalidConfigError{
					message: 'webview: invalid file filter extension "${raw_ext}"'
				}
			}
			exts << ext.to_lower()
		}
		lines << '${name}|${exts.join(',')}'
	}
	return lines.join('\n')
}

// pick_path opens a native file or folder chooser on the main UI thread.
// Cancellation returns `DialogResult{ cancelled: true }`.
pub fn pick_path(opts DialogOptions) !DialogResult {
	opts.validate()!
	eff := effective_dialog_options(opts)
	if dialog_test_mode_allowed() {
		mut st := g_dialog_test_state
		st.mu.lock()
		hook := st.pick_hook
		st.mu.unlock()
		if h := hook {
			return h(eff)
		}
		env_resp := os.getenv('VULPI_TEST_DIALOG_RESPONSE')
		if env_resp.trim_space() != '' {
			return parse_test_dialog_response(env_resp, eff)
		}
	}
	$if linux || darwin || windows || android || ios {
		return native_pick_path(eff)
	} $else {
		return UnsupportedError{
			message: 'webview: native dialogs are unsupported on this platform'
		}
	}
}

// pick_path_with_grants opens a native file/folder dialog and automatically
// issues scoped `DynamicGrant` entries in `grants` for any non-cancelled paths
// (`.read` for open files, `.read_write` for save targets, `.dir` for folders).
pub fn pick_path_with_grants(opts DialogOptions, mut grants capabilities.GrantRegistry, webview_id string, persistent bool) !DialogResult {
	res := pick_path(opts)!
	if res.cancelled {
		return res
	}
	mut targets := res.paths.clone()
	if targets.len == 0 && res.path != '' {
		targets << res.path
	}
	if targets.len > 0 {
		mode := match opts.kind {
			.open_file { capabilities.GrantMode.read }
			.save_file { capabilities.GrantMode.read_write }
			.folder { capabilities.GrantMode.dir }
		}
		grants.grant_dialog_paths(targets, mode, webview_id, persistent)!
	}
	return res
}

// pick_path_async validates `opts` and schedules `pick_path` on the main UI
// thread via `dispatch_main`, delivering results to `cb` without blocking.
pub fn pick_path_async(opts DialogOptions, cb DialogAsyncCallback) ! {
	opts.validate()!
	dispatch_main(fn [opts, cb] () {
		res := pick_path(opts) or {
			if cb != unsafe { nil } {
				cb(DialogResult{
					cancelled: true
				}, err.msg())
			}
			return
		}
		if cb != unsafe { nil } {
			cb(res, '')
		}
	})!
}

// show_message_dialog opens a native modal message, confirmation, or error
// dialog on the main UI thread.
pub fn show_message_dialog(opts MessageDialogOptions) !MessageDialogResult {
	opts.validate()!
	if dialog_test_mode_allowed() {
		mut st := g_dialog_test_state
		st.mu.lock()
		hook := st.message_hook
		st.mu.unlock()
		if h := hook {
			return h(opts)
		}
		env_resp := os.getenv('VULPI_TEST_DIALOG_RESPONSE')
		if env_resp.trim_space() != '' {
			return parse_test_message_dialog_response(env_resp, opts)
		}
	}
	$if linux || darwin || windows || android || ios {
		return native_show_message_dialog(opts)
	} $else {
		return UnsupportedError{
			message: 'webview: native dialogs are unsupported on this platform'
		}
	}
}

// show_message_dialog_async validates `opts` and schedules `show_message_dialog`
// on the main UI thread via `dispatch_main`, delivering results to `cb`.
pub fn show_message_dialog_async(opts MessageDialogOptions, cb MessageDialogAsyncCallback) ! {
	opts.validate()!
	dispatch_main(fn [opts, cb] () {
		res := show_message_dialog(opts) or {
			if cb != unsafe { nil } {
				cb(MessageDialogResult{}, err.msg())
			}
			return
		}
		if cb != unsafe { nil } {
			cb(res, '')
		}
	})!
}
