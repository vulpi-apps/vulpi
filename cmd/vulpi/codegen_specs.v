// Canonical core plugin `ipc.CommandSpec` catalog for `vulpi codegen`,
// avoiding heavyweight GUI/HTTP transitive dependencies in the standalone CLI binary.
module main

import vulpi.ipc

// core_command_specs returns canonical `ipc.CommandSpec` descriptors for
// all official non-reserved Vulpi plugin commands.
pub fn core_command_specs() []ipc.CommandSpec {
	base_specs := [
		ipc.CommandSpec{
			command:        'fs.read'
			description:    'Read a UTF-8 text file inside the scoped filesystem root.'
			capability:     'fs.read'
			payload_format: 'text'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:         'fs.write'
			description:     'Write a UTF-8 text file inside the scoped filesystem root.'
			capability:      'fs.write'
			payload_format:  'text'
			input_type_name: 'FsWriteInput'
			input_fields:    [
				ipc.FieldSpec{
					name:        'path'
					kind:        .string_type
					description: 'Relative destination path inside the scope root.'
				},
				ipc.FieldSpec{
					name:        'content'
					kind:        .string_type
					description: 'Text content to write.'
				},
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{
			command:        'fs.list'
			description:    'List entries inside a scoped directory.'
			capability:     'fs.list'
			payload_format: 'text'
			output_kind:    .array_type
		},
		ipc.CommandSpec{
			command:          'fs.stat'
			description:      'Return metadata for a scoped file or directory.'
			capability:       'fs.stat'
			payload_format:   'text'
			output_type_name: 'FsStat'
			output_fields:    [
				ipc.FieldSpec{
					name: 'size'
					kind: .int_type
				},
				ipc.FieldSpec{
					name: 'is_dir'
					kind: .bool_type
				},
				ipc.FieldSpec{
					name: 'is_file'
					kind: .bool_type
				},
				ipc.FieldSpec{
					name: 'is_link'
					kind: .bool_type
				},
				ipc.FieldSpec{
					name: 'modified_at'
					kind: .int_type
				},
				ipc.FieldSpec{
					name: 'mode'
					kind: .int_type
				},
			]
		},
		ipc.CommandSpec{
			command:        'fs.mkdir'
			description:    'Create a directory (and missing parents) inside the scope root.'
			capability:     'fs.mkdir'
			payload_format: 'text'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        'fs.remove'
			description:    'Remove a file or empty directory inside the scope root.'
			capability:     'fs.remove'
			payload_format: 'text'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:         'fs.copy'
			description:     'Copy a regular file inside the scope root.'
			capability:      'fs.copy'
			payload_format:  'json'
			input_type_name: 'FsCopyInput'
			input_fields:    [
				ipc.FieldSpec{
					name: 'src'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'dst'
					kind: .string_type
				},
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{
			command:          'fs.read_bytes'
			description:      'Read a binary file as base64 inside the scope root.'
			capability:       'fs.read_bytes'
			payload_format:   'text'
			output_type_name: 'FsReadBytesOutput'
			output_fields:    [
				ipc.FieldSpec{
					name: 'data_b64'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'size'
					kind: .int_type
				},
			]
		},
		ipc.CommandSpec{
			command:         'fs.write_bytes'
			description:     'Write a base64-encoded binary file inside the scope root.'
			capability:      'fs.write_bytes'
			payload_format:  'json'
			input_type_name: 'FsWriteBytesInput'
			input_fields:    [
				ipc.FieldSpec{
					name: 'path'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'data_b64'
					kind: .string_type
				},
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{
			command:        'log.write'
			description:    'Write a structured log entry with optional level prefix.'
			capability:     'log.write'
			payload_format: 'text'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:          'os.info'
			description:      'Query host OS, architecture, CPU cores, memory stats, hostname, and standard directories.'
			capability:       'os.info'
			payload_format:   'empty'
			output_type_name: 'OsInfo'
			output_fields:    [
				ipc.FieldSpec{
					name: 'os_name'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'arch'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'hostname'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'home_dir'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'temp_dir'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'cpu_cores'
					kind: .int_type
				},
				ipc.FieldSpec{
					name: 'total_memory_bytes'
					kind: .int_type
				},
				ipc.FieldSpec{
					name: 'available_memory_bytes'
					kind: .int_type
				},
				ipc.FieldSpec{
					name: 'config_dir'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'data_dir'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'cache_dir'
					kind: .string_type
				},
				ipc.FieldSpec{
					name:     'os_version'
					kind:     .string_type
					required: false
				},
				ipc.FieldSpec{
					name:     'device_model'
					kind:     .string_type
					required: false
				},
				ipc.FieldSpec{
					name:     'manufacturer'
					kind:     .string_type
					required: false
				},
			]
		},
		ipc.CommandSpec{
			command:        'storage.get'
			description:    'Read a plain JSON KV entry by key.'
			capability:     'storage.get'
			payload_format: 'text'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:         'storage.set'
			description:     'Write a plain JSON KV entry by key.'
			capability:      'storage.set'
			payload_format:  'text'
			input_type_name: 'StorageSetInput'
			input_fields:    [
				ipc.FieldSpec{
					name: 'key'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'value'
					kind: .string_type
				},
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{
			command:        'storage.delete'
			description:    'Delete a plain JSON KV entry by key.'
			capability:     'storage.delete'
			payload_format: 'text'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        'storage.has'
			description:    'Check whether a plain JSON KV entry exists.'
			capability:     'storage.has'
			payload_format: 'text'
			output_kind:    .bool_type
		},
		ipc.CommandSpec{
			command:        'storage.list'
			description:    'List all stored KV keys.'
			capability:     'storage.list'
			payload_format: 'empty'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:          'i18n.locale'
			description:      'Detect host locale and timezone settings from environment.'
			capability:       'i18n.locale'
			payload_format:   'empty'
			output_type_name: 'LocaleInfo'
			output_fields:    [
				ipc.FieldSpec{
					name: 'locale'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'language'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'region'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'encoding'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'timezone'
					kind: .string_type
				},
			]
		},
		ipc.CommandSpec{
			command:          'i18n.native'
			description:      'Detect native OS locale and timezone settings.'
			capability:       'i18n.native'
			payload_format:   'empty'
			output_type_name: 'NativeLocaleInfo'
			output_fields:    [
				ipc.FieldSpec{
					name: 'locale'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'language'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'region'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'encoding'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'timezone'
					kind: .string_type
				},
			]
		},
		ipc.CommandSpec{
			command:        'http.get'
			description:    'Execute an allowlisted HTTP(S) GET request with streaming size limits.'
			capability:     'http.get'
			payload_format: 'text'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:          'http.request'
			description:      'Execute an allowlisted HTTP(S) request supporting methods, headers, timeouts, and size caps.'
			capability:       'http.request'
			payload_format:   'json'
			input_type_name:  'HttpRequestInput'
			input_fields:     [
				ipc.FieldSpec{
					name: 'method'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'url'
					kind: .string_type
				},
				ipc.FieldSpec{
					name:     'headers'
					kind:     .object_type
					required: false
				},
				ipc.FieldSpec{
					name:     'body'
					kind:     .string_type
					required: false
				},
				ipc.FieldSpec{
					name:     'timeout_ms'
					kind:     .int_type
					required: false
				},
				ipc.FieldSpec{
					name:     'max_bytes'
					kind:     .int_type
					required: false
				},
			]
			output_type_name: 'HttpResponse'
			output_fields:    [
				ipc.FieldSpec{
					name: 'status_code'
					kind: .int_type
				},
				ipc.FieldSpec{
					name: 'headers'
					kind: .object_type
				},
				ipc.FieldSpec{
					name: 'body'
					kind: .string_type
				},
			]
		},
		ipc.CommandSpec{
			command:          'localhost.status'
			description:      'Query loopback local asset and OAuth callback server status.'
			capability:       'localhost.status'
			payload_format:   'empty'
			output_type_name: 'LocalhostStatus'
			output_fields:    [
				ipc.FieldSpec{
					name: 'running'
					kind: .bool_type
				},
				ipc.FieldSpec{
					name: 'port'
					kind: .int_type
				},
				ipc.FieldSpec{
					name: 'base_url'
					kind: .string_type
				},
			]
		},
		ipc.CommandSpec{
			command:          'localhost.start'
			description:      'Start an explicitly loopback-bound (127.0.0.1:0) asset and OAuth callback server.'
			capability:       'localhost.start'
			payload_format:   'json'
			input_type_name:  'LocalhostStartInput'
			input_fields:     [
				ipc.FieldSpec{
					name:     'root_dir'
					kind:     .string_type
					required: false
				},
				ipc.FieldSpec{
					name:     'index_file'
					kind:     .string_type
					required: false
				},
				ipc.FieldSpec{
					name:     'callback_path'
					kind:     .string_type
					required: false
				},
			]
			output_type_name: 'LocalhostStartStatus'
			output_fields:    [
				ipc.FieldSpec{
					name: 'running'
					kind: .bool_type
				},
				ipc.FieldSpec{
					name: 'port'
					kind: .int_type
				},
				ipc.FieldSpec{
					name: 'base_url'
					kind: .string_type
				},
			]
		},
		ipc.CommandSpec{
			command:          'localhost.stop'
			description:      'Stop the loopback local asset and OAuth callback server.'
			capability:       'localhost.stop'
			payload_format:   'empty'
			output_type_name: 'LocalhostStopStatus'
			output_fields:    [
				ipc.FieldSpec{
					name: 'running'
					kind: .bool_type
				},
				ipc.FieldSpec{
					name: 'port'
					kind: .int_type
				},
				ipc.FieldSpec{
					name: 'base_url'
					kind: .string_type
				},
			]
		},
		ipc.CommandSpec{
			command:          'oauth.start'
			description:      'Initialize a system-browser OAuth 2.0 PKCE (S256) authorization flow.'
			capability:       'oauth.start'
			payload_format:   'json'
			input_type_name:  'OAuthProviderConfig'
			input_fields:     [
				ipc.FieldSpec{
					name: 'client_id'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'auth_endpoint'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'token_endpoint'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'redirect_uri'
					kind: .string_type
				},
				ipc.FieldSpec{
					name:     'scopes'
					kind:     .array_type
					required: false
				},
			]
			output_type_name: 'OAuthAuthorizationRequest'
			output_fields:    [
				ipc.FieldSpec{
					name: 'url'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'state'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'code_verifier'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'code_challenge'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'code_challenge_method'
					kind: .string_type
				},
			]
		},
		ipc.CommandSpec{
			command:          'oauth.callback'
			description:      'Verify an OAuth PKCE callback state and produce token exchange parameters.'
			capability:       'oauth.callback'
			payload_format:   'json'
			input_type_name:  'OAuthCallbackInput'
			input_fields:     [
				ipc.FieldSpec{
					name: 'state'
					kind: .string_type
				},
				ipc.FieldSpec{
					name:     'code'
					kind:     .string_type
					required: false
				},
				ipc.FieldSpec{
					name:     'error'
					kind:     .string_type
					required: false
				},
				ipc.FieldSpec{
					name:     'error_description'
					kind:     .string_type
					required: false
				},
			]
			output_type_name: 'OAuthTokenExchangeRequest'
			output_fields:    [
				ipc.FieldSpec{
					name: 'grant_type'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'client_id'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'code'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'redirect_uri'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'code_verifier'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'token_endpoint'
					kind: .string_type
				},
			]
		},
		ipc.CommandSpec{
			command:          'power.info'
			description:      'Query host battery level, AC power status, and thermal state.'
			capability:       'power.info'
			payload_format:   'empty'
			output_type_name: 'PowerInfo'
			output_fields:    [
				ipc.FieldSpec{
					name: 'source'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'on_battery'
					kind: .bool_type
				},
				ipc.FieldSpec{
					name: 'has_battery'
					kind: .bool_type
				},
				ipc.FieldSpec{
					name: 'battery_percent'
					kind: .int_type
				},
				ipc.FieldSpec{
					name: 'thermal'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'platform_supported'
					kind: .bool_type
				},
			]
		},
		ipc.CommandSpec{
			command:          'connectivity.info'
			description:      'Query host online/offline status and local network interface metadata.'
			capability:       'connectivity.info'
			payload_format:   'empty'
			output_type_name: 'ConnectivityInfo'
			output_fields:    [
				ipc.FieldSpec{
					name: 'status'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'online'
					kind: .bool_type
				},
				ipc.FieldSpec{
					name: 'has_default_route'
					kind: .bool_type
				},
				ipc.FieldSpec{
					name: 'interfaces'
					kind: .array_type
				},
				ipc.FieldSpec{
					name:     'transport'
					kind:     .string_type
					required: false
				},
			]
		},
		ipc.CommandSpec{
			command:          'printing.print'
			description:      'Invoke webview print through an attached native print hook.'
			capability:       'printing.print'
			payload_format:   'json'
			input_type_name:  'PrintOptionsInput'
			input_fields:     [
				ipc.FieldSpec{
					name:     'window'
					kind:     .string_type
					required: false
				},
				ipc.FieldSpec{
					name:     'silent'
					kind:     .bool_type
					required: false
				},
				ipc.FieldSpec{
					name:     'copies'
					kind:     .int_type
					required: false
				},
				ipc.FieldSpec{
					name:     'orientation'
					kind:     .string_type
					required: false
				},
				ipc.FieldSpec{
					name:     'page_size'
					kind:     .string_type
					required: false
				},
				ipc.FieldSpec{
					name:     'print_background'
					kind:     .bool_type
					required: false
				},
			]
			output_type_name: 'PrintResult'
			output_fields:    [
				ipc.FieldSpec{
					name: 'ok'
					kind: .bool_type
				},
				ipc.FieldSpec{
					name: 'output_path'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'bytes_written'
					kind: .int_type
				},
				ipc.FieldSpec{
					name: 'detail'
					kind: .string_type
				},
			]
		},
		ipc.CommandSpec{
			command:          'printing.export_pdf'
			description:      'Export the webview document to a PDF file through an attached native PDF hook.'
			capability:       'printing.export_pdf'
			payload_format:   'json'
			input_type_name:  'PdfExportOptionsInput'
			input_fields:     [
				ipc.FieldSpec{
					name:     'window'
					kind:     .string_type
					required: false
				},
				ipc.FieldSpec{
					name: 'output_path'
					kind: .string_type
				},
				ipc.FieldSpec{
					name:     'orientation'
					kind:     .string_type
					required: false
				},
				ipc.FieldSpec{
					name:     'page_size'
					kind:     .string_type
					required: false
				},
				ipc.FieldSpec{
					name:     'print_background'
					kind:     .bool_type
					required: false
				},
				ipc.FieldSpec{
					name:     'scale'
					kind:     .float_type
					required: false
				},
			]
			output_type_name: 'PdfExportResult'
			output_fields:    [
				ipc.FieldSpec{
					name: 'ok'
					kind: .bool_type
				},
				ipc.FieldSpec{
					name: 'output_path'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'bytes_written'
					kind: .int_type
				},
				ipc.FieldSpec{
					name: 'detail'
					kind: .string_type
				},
			]
		},
		ipc.CommandSpec{
			command:          'process.info'
			description:      'Inspect current process PID, parent PID, executable path, uptime, and RSS memory.'
			capability:       'process.info'
			payload_format:   'empty'
			output_type_name: 'ProcessInfo'
			output_fields:    [
				ipc.FieldSpec{
					name: 'pid'
					kind: .int_type
				},
				ipc.FieldSpec{
					name: 'ppid'
					kind: .int_type
				},
				ipc.FieldSpec{
					name: 'executable'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'cwd'
					kind: .string_type
				},
				ipc.FieldSpec{
					name: 'uptime_ms'
					kind: .int_type
				},
				ipc.FieldSpec{
					name: 'rss_bytes'
					kind: .int_type
				},
			]
		},
	]
	mut out := base_specs.clone()
	out << window_core_command_specs()
	out << dez_core_command_specs()
	out << track_c_core_command_specs()
	out << sidecar_core_command_specs()
	out << mobile_core_command_specs()
	return out
}

// window_core_command_specs appends canonical `ipc.CommandSpec` entries for
// all 24 `window.*` core commands.
fn window_core_command_specs() []ipc.CommandSpec {
	return [
		ipc.CommandSpec{
			command:         'window.set_title'
			description:     'Set the title of the current or specified native window.'
			capability:      'window.set_title'
			payload_format:  'json'
			input_type_name: 'WindowTitleInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'title', kind: .string_type },
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{ command: 'window.show', description: 'Show the current or specified native window.', capability: 'window.show', payload_format: 'json', output_kind: .string_type },
		ipc.CommandSpec{ command: 'window.hide', description: 'Hide the current or specified native window.', capability: 'window.hide', payload_format: 'json', output_kind: .string_type },
		ipc.CommandSpec{ command: 'window.is_visible', description: 'Report whether the native window is currently visible.', capability: 'window.is_visible', payload_format: 'json', output_kind: .bool_type },
		ipc.CommandSpec{ command: 'window.focus', description: 'Focus and raise the current or specified native window.', capability: 'window.focus', payload_format: 'json', output_kind: .string_type },
		ipc.CommandSpec{ command: 'window.is_focused', description: 'Report whether the native window currently holds focus.', capability: 'window.is_focused', payload_format: 'json', output_kind: .bool_type },
		ipc.CommandSpec{
			command:         'window.set_size'
			description:     'Resize the native window in logical or physical pixels.'
			capability:      'window.set_size'
			payload_format:  'json'
			input_type_name: 'WindowSizeInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'width', kind: .int_type },
				ipc.FieldSpec{ name: 'height', kind: .int_type },
				ipc.FieldSpec{ name: 'logical', kind: .bool_type, required: false },
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{
			command:         'window.set_position'
			description:     'Move the native window to logical or physical screen coordinates.'
			capability:      'window.set_position'
			payload_format:  'json'
			input_type_name: 'WindowPositionInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'x', kind: .int_type },
				ipc.FieldSpec{ name: 'y', kind: .int_type },
				ipc.FieldSpec{ name: 'logical', kind: .bool_type, required: false },
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{ command: 'window.maximize', description: 'Maximize the native window.', capability: 'window.maximize', payload_format: 'json', output_kind: .string_type },
		ipc.CommandSpec{ command: 'window.unmaximize', description: 'Unmaximize (restore) the native window.', capability: 'window.unmaximize', payload_format: 'json', output_kind: .string_type },
		ipc.CommandSpec{ command: 'window.minimize', description: 'Minimize (iconify) the native window.', capability: 'window.minimize', payload_format: 'json', output_kind: .string_type },
		ipc.CommandSpec{ command: 'window.unminimize', description: 'Unminimize (deiconify/restore) the native window.', capability: 'window.unminimize', payload_format: 'json', output_kind: .string_type },
		ipc.CommandSpec{ command: 'window.is_maximized', description: 'Report whether the native window is maximized.', capability: 'window.is_maximized', payload_format: 'json', output_kind: .bool_type },
		ipc.CommandSpec{ command: 'window.is_minimized', description: 'Report whether the native window is minimized.', capability: 'window.is_minimized', payload_format: 'json', output_kind: .bool_type },
		ipc.CommandSpec{ command: 'window.is_fullscreen', description: 'Report whether the native window is in fullscreen mode.', capability: 'window.is_fullscreen', payload_format: 'json', output_kind: .bool_type },
		ipc.CommandSpec{
			command:         'window.set_fullscreen'
			description:     'Enter or exit native window fullscreen mode.'
			capability:      'window.set_fullscreen'
			payload_format:  'json'
			input_type_name: 'WindowFullscreenInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'fullscreen', kind: .bool_type },
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{
			command:          'window.inner_size'
			description:      'Query the inner viewport size in physical pixels.'
			capability:       'window.inner_size'
			payload_format:   'json'
			output_type_name: 'WindowSize'
			output_fields:    [
				ipc.FieldSpec{ name: 'width', kind: .int_type },
				ipc.FieldSpec{ name: 'height', kind: .int_type },
			]
		},
		ipc.CommandSpec{
			command:          'window.outer_size'
			description:      'Query the outer window frame size in physical pixels.'
			capability:       'window.outer_size'
			payload_format:   'json'
			output_type_name: 'WindowOuterSize'
			output_fields:    [
				ipc.FieldSpec{ name: 'width', kind: .int_type },
				ipc.FieldSpec{ name: 'height', kind: .int_type },
				ipc.FieldSpec{ name: 'frame_known', kind: .bool_type, required: false },
			]
		},
		ipc.CommandSpec{
			command:          'window.min_size'
			description:      'Query the minimum allowed window size in physical pixels.'
			capability:       'window.min_size'
			payload_format:   'json'
			output_type_name: 'WindowSize'
			output_fields:    [
				ipc.FieldSpec{ name: 'width', kind: .int_type },
				ipc.FieldSpec{ name: 'height', kind: .int_type },
			]
		},
		ipc.CommandSpec{
			command:          'window.outer_position'
			description:      'Query the outer window position in physical pixels.'
			capability:       'window.outer_position'
			payload_format:   'json'
			output_type_name: 'WindowPosition'
			output_fields:    [
				ipc.FieldSpec{ name: 'x', kind: .int_type },
				ipc.FieldSpec{ name: 'y', kind: .int_type },
			]
		},
		ipc.CommandSpec{ command: 'window.scale_factor', description: 'Query the window DPI scale factor.', capability: 'window.scale_factor', payload_format: 'json', output_kind: .float_type },
		ipc.CommandSpec{ command: 'window.available_monitors', description: 'Enumerate connected display monitors and their geometry/scale.', capability: 'window.available_monitors', payload_format: 'json', output_kind: .array_type },
		ipc.CommandSpec{
			command:          'window.primary_monitor'
			description:      'Query geometry and DPI scale for the primary display monitor.'
			capability:       'window.primary_monitor'
			payload_format:   'json'
			output_type_name: 'MonitorInfo'
			output_fields:    [
				ipc.FieldSpec{ name: 'name', kind: .string_type },
				ipc.FieldSpec{ name: 'x', kind: .int_type },
				ipc.FieldSpec{ name: 'y', kind: .int_type },
				ipc.FieldSpec{ name: 'width', kind: .int_type },
				ipc.FieldSpec{ name: 'height', kind: .int_type },
				ipc.FieldSpec{ name: 'scale_factor', kind: .float_type },
				ipc.FieldSpec{ name: 'is_primary', kind: .bool_type },
				ipc.FieldSpec{ name: 'work_area', kind: .object_type },
			]
		},
		ipc.CommandSpec{ command: 'window.open_devtools', description: 'Open the WebView developer tools inspector.', capability: 'window.open_devtools', payload_format: 'json', output_kind: .string_type },
		ipc.CommandSpec{ command: 'window.gdk_backend', description: 'Report the active display server backend (`x11`, `wayland`, `macos`, `windows`).', capability: 'window.gdk_backend', payload_format: 'json', output_kind: .string_type },
		ipc.CommandSpec{ command: 'window.close', description: 'Close and destroy the current or specified native window.', capability: 'window.close', payload_format: 'json', output_kind: .string_type },
		ipc.CommandSpec{
			command:        'window.set_status_bar'
			description:    'Configure mobile status-bar appearance, overlay mode, and visibility.'
			capability:     'window.set_status_bar'
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'style', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'background', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'overlay', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'visible', kind: .bool_type, required: false },
			]
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        'webview.capture_snapshot'
			description:    'Capture a native PNG or JPEG screenshot of the live WebView viewport.'
			capability:     'webview.capture_snapshot'
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'window_id', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'format', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'quality', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'width', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'height', kind: .int_type, required: false },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'format', kind: .string_type },
				ipc.FieldSpec{ name: 'mime_type', kind: .string_type },
				ipc.FieldSpec{ name: 'bytes_len', kind: .int_type },
				ipc.FieldSpec{ name: 'data_b64', kind: .string_type },
			]
		},
	]
}

// sidecar_core_command_specs appends canonical Track C-2 descriptors for
// `sidecar.run`, `sidecar.write_stdin`, `sidecar.cancel`, and `sidecar.list`.
fn sidecar_core_command_specs() []ipc.CommandSpec {
	return [
		ipc.CommandSpec{
			command:          'sidecar.run'
			description:      'Launch a registered, integrity-verified, OS-confined sidecar with validated arguments.'
			capability:       'sidecar.run'
			payload_format:   'json'
			input_type_name:  'SidecarRunInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'name', kind: .string_type },
				ipc.FieldSpec{ name: 'args', kind: .array_type, required: false },
				ipc.FieldSpec{ name: 'run_id', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'channel_id', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'working_dir', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'timeout_ms', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'max_output_bytes', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'stream', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'wait', kind: .bool_type, required: false },
			]
			output_type_name: 'SidecarRunResult'
		},
		ipc.CommandSpec{
			command:          'sidecar.write_stdin'
			description:      'Write UTF-8 or Base64 bytes to an active sidecar stdin pipe and optionally close EOF.'
			capability:       'sidecar.write_stdin'
			payload_format:   'json'
			input_type_name:  'SidecarWriteStdinInput'
			input_fields:     [
				ipc.FieldSpec{ name: 'run_id', kind: .string_type },
				ipc.FieldSpec{ name: 'data', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'data_b64', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'close', kind: .bool_type, required: false },
			]
			output_type_name: 'SidecarWriteStdinOutput'
			output_fields:    [
				ipc.FieldSpec{ name: 'written', kind: .int_type },
				ipc.FieldSpec{ name: 'closed', kind: .bool_type },
			]
		},
		ipc.CommandSpec{
			command:         'sidecar.cancel'
			description:     'Cancel an active sidecar process tree or record a pre-spawn tombstone.'
			capability:      'sidecar.cancel'
			payload_format:  'json'
			input_type_name: 'SidecarCancelInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'run_id', kind: .string_type },
			]
			output_kind:     .bool_type
		},
		ipc.CommandSpec{
			command:          'sidecar.list'
			description:      'List registered sidecar profiles and currently active run IDs.'
			capability:       'sidecar.list'
			payload_format:   'empty'
			output_type_name: 'SidecarListOutput'
			output_fields:    [
				ipc.FieldSpec{ name: 'commands', kind: .array_type },
				ipc.FieldSpec{ name: 'active_runs', kind: .array_type },
			]
		},
	]
}

// track_c_core_command_specs appends canonical Track C-1 descriptors for
// native menus, dialogs, notifications, file drops, clipboard, secure storage,
// and window bounds.
fn track_c_core_command_specs() []ipc.CommandSpec {
	return [
		ipc.CommandSpec{ command: 'menu.set', description: 'Install or clear the native application menu bar.', capability: 'menu.set', payload_format: 'json', output_kind: .string_type },
		ipc.CommandSpec{ command: 'menu.popup', description: 'Display a native context menu at the current pointer location.', capability: 'menu.popup', payload_format: 'json', output_kind: .string_type },
		ipc.CommandSpec{ command: 'menu.set_accelerator', description: 'Update the keyboard accelerator for a native menu item by id.', capability: 'menu.set_accelerator', payload_format: 'json', output_kind: .string_type },
		ipc.CommandSpec{
			command:         'menu.set_accelerators'
			description:     'Batch-update keyboard accelerators for multiple native menu items atomically.'
			capability:      'menu.set_accelerators'
			payload_format:  'json'
			input_type_name: 'MenuSetAcceleratorsInput'
			input_fields:    [
				ipc.FieldSpec{ name: 'updates', kind: .object_type },
			]
			output_kind:     .string_type
		},
		ipc.CommandSpec{ command: 'menu.set_checked', description: 'Update the checked state of a check menu item by id.', capability: 'menu.set_checked', payload_format: 'json', output_kind: .string_type },
		ipc.CommandSpec{ command: 'menu.set_enabled', description: 'Enable or disable a native menu item by id.', capability: 'menu.set_enabled', payload_format: 'json', output_kind: .string_type },
		ipc.CommandSpec{ command: 'dialog.open', description: 'Open a native single/multi-file or folder picker and issue dynamic grants.', capability: 'dialog.open', payload_format: 'json', output_type_name: 'DialogResult' },
		ipc.CommandSpec{ command: 'dialog.save', description: 'Open a native save-file picker with filters and optional dynamic write grant.', capability: 'dialog.save', payload_format: 'json', output_type_name: 'DialogResult' },
		ipc.CommandSpec{ command: 'dialog.message', description: 'Show a native modal message, warning, error, or confirmation dialog.', capability: 'dialog.message', payload_format: 'json', output_type_name: 'MessageDialogResult' },
		ipc.CommandSpec{ command: 'notification.show', description: 'Submit a native desktop notification with click-activation support.', capability: 'notification.show', payload_format: 'json', output_type_name: 'NotificationResult' },
		ipc.CommandSpec{ command: 'file_drop.dragged_paths', description: 'Query currently dragged OS local file paths (macOS drag pasteboard).', capability: 'file_drop.dragged_paths', payload_format: 'empty', output_kind: .array_type },
		ipc.CommandSpec{ command: 'file_drop.grant_paths', description: 'Issue scoped dynamic grants for user-dropped filesystem paths.', capability: 'file_drop.grant_paths', payload_format: 'json', output_type_name: 'DynamicGrant[]' },
		ipc.CommandSpec{ command: 'clipboard.read_text', description: 'Read UTF-8 plain text from the OS clipboard.', capability: 'clipboard.read_text', payload_format: 'empty', output_type_name: 'ClipboardText' },
		ipc.CommandSpec{ command: 'clipboard.write_text', description: 'Write UTF-8 plain text to the OS clipboard.', capability: 'clipboard.write_text', payload_format: 'json', output_kind: .string_type },
		ipc.CommandSpec{ command: 'secure_storage.get', description: 'Retrieve an app-scoped credential from the OS secure vault.', capability: 'secure_storage.get', payload_format: 'json', output_type_name: 'CredentialValue' },
		ipc.CommandSpec{ command: 'secure_storage.set', description: 'Store an app-scoped UTF-8 credential in the OS secure vault.', capability: 'secure_storage.set', payload_format: 'json', output_kind: .string_type },
		ipc.CommandSpec{ command: 'secure_storage.delete', description: 'Delete an app-scoped credential from the OS secure vault.', capability: 'secure_storage.delete', payload_format: 'json', output_kind: .string_type },
		ipc.CommandSpec{ command: 'window_bounds.capture', description: 'Capture normal window geometry bounds for persistence.', capability: 'window_bounds.capture', payload_format: 'json', output_type_name: 'WindowBounds' },
		ipc.CommandSpec{ command: 'window_bounds.restore', description: 'Restore previously captured normal window geometry bounds.', capability: 'window_bounds.restore', payload_format: 'json', output_kind: .string_type },
	]
}

// dez_core_command_specs appends canonical Track B+D+F descriptors for
// grants, assets, multi-root FS, streaming HTTP, confinement, opener, idle, and paths.
fn dez_core_command_specs() []ipc.CommandSpec {
	return [
		ipc.CommandSpec{ command: 'grant.check', description: 'Check whether a dynamic grant permits access to a path.', capability: 'grant.check', payload_format: 'json', output_type_name: 'bool' },
		ipc.CommandSpec{ command: 'grant.list', description: 'List active dynamic filesystem grants.', capability: 'grant.list', payload_format: 'empty', output_type_name: 'DynamicGrant[]' },
		ipc.CommandSpec{ command: 'grant.revoke', description: 'Revoke a dynamic filesystem grant by id or path.', capability: 'grant.revoke', payload_format: 'json', output_type_name: 'bool' },
		ipc.CommandSpec{ command: 'asset.register', description: 'Register a local file in AssetRegistry and return an asset:// URL.', capability: 'asset.register', payload_format: 'json', output_type_name: 'AssetRegisterResult' },
		ipc.CommandSpec{ command: 'asset.revoke', description: 'Revoke a registered asset:// URL, id, or path.', capability: 'asset.revoke', payload_format: 'json', output_type_name: 'bool' },
		ipc.CommandSpec{ command: 'fs.move', description: 'Move a file within or across capability-scoped roots.', capability: 'fs.move', payload_format: 'json', output_kind: .string_type },
		ipc.CommandSpec{ command: 'fs.tree', description: 'Traverse a bounded directory tree inside a scoped root.', capability: 'fs.tree', payload_format: 'json', output_type_name: 'FileTreeNode[]' },
		ipc.CommandSpec{ command: 'fs.canonical_path', description: 'Resolve the canonical OS path for a scoped entry.', capability: 'fs.canonical_path', payload_format: 'json', output_kind: .string_type },
		ipc.CommandSpec{ command: 'fs.temp_folders', description: 'List available temporary/cache folders.', capability: 'fs.temp_folders', payload_format: 'empty', output_type_name: 'string[]' },
		ipc.CommandSpec{ command: 'fs.export_file', description: 'Atomically export a scoped file to an approved destination path.', capability: 'fs.export_file', payload_format: 'json', output_kind: .string_type },
		ipc.CommandSpec{ command: 'http.request_v2', description: 'Execute a v2 HTTP request with structured bodies, redirect policies, and SSRF protection.', capability: 'http.request_v2', payload_format: 'json', output_type_name: 'HttpResponse' },
		ipc.CommandSpec{ command: 'http.stream', description: 'Stream an HTTP/SSE response incrementally over a Channel.', capability: 'http.stream', payload_format: 'json', output_kind: .string_type },
		ipc.CommandSpec{ command: 'http.cancel', description: 'Cancel an active streaming HTTP request by stream_id.', capability: 'http.cancel', payload_format: 'json', output_type_name: 'bool' },
		ipc.CommandSpec{ command: 'http.download', description: 'Stream an HTTP download directly to disk or bounded inline Base64.', capability: 'http.download', payload_format: 'json', output_type_name: 'DownloadResult' },
		ipc.CommandSpec{ command: 'confinement.capabilities', description: 'Probe kernel and OS process confinement capabilities.', capability: 'confinement.capabilities', payload_format: 'empty', output_type_name: 'ConfinementCapabilities' },
		ipc.CommandSpec{ command: 'opener.open_url', description: 'Open an external https/http/mailto URL in the OS default handler.', capability: 'opener.open_url', payload_format: 'json', output_kind: .string_type },
		ipc.CommandSpec{ command: 'opener.open_path', description: 'Open a scoped or dynamically granted file/directory in the OS handler.', capability: 'opener.open_path', payload_format: 'json', output_kind: .string_type },
		ipc.CommandSpec{ command: 'opener.reveal_in_dir', description: 'Reveal a scoped or dynamically granted path inside the OS file manager.', capability: 'opener.reveal_in_dir', payload_format: 'json', output_kind: .string_type },
		ipc.CommandSpec{ command: 'idle.start', description: 'Eagerly initialize OS user idle monitoring.', capability: 'idle.start', payload_format: 'empty', output_kind: .void_type },
		ipc.CommandSpec{ command: 'idle.user_idle_ms', description: 'Return user inactivity duration in milliseconds, or null when unavailable.', capability: 'idle.user_idle_ms', payload_format: 'empty', output_type_name: 'number | null' },
		ipc.CommandSpec{ command: 'paths.resolve_resource', description: 'Resolve a relative resource path under the application resource directory.', capability: 'paths.resolve_resource', payload_format: 'text', output_kind: .string_type },
		ipc.CommandSpec{ command: 'paths.resource_dir', description: 'Return the application resource directory.', capability: 'paths.resource_dir', payload_format: 'empty', output_kind: .string_type },
		ipc.CommandSpec{ command: 'paths.executable_dir', description: 'Return the directory containing the running executable.', capability: 'paths.executable_dir', payload_format: 'empty', output_kind: .string_type },
		ipc.CommandSpec{ command: 'paths.app_data_dir', description: 'Return the per-application persistent data directory.', capability: 'paths.app_data_dir', payload_format: 'empty', output_kind: .string_type },
		ipc.CommandSpec{ command: 'paths.app_config_dir', description: 'Return the per-application configuration directory.', capability: 'paths.app_config_dir', payload_format: 'empty', output_kind: .string_type },
		ipc.CommandSpec{ command: 'paths.app_cache_dir', description: 'Return the per-application cache directory.', capability: 'paths.app_cache_dir', payload_format: 'empty', output_kind: .string_type },
		ipc.CommandSpec{ command: 'paths.app_log_dir', description: 'Return the per-application log directory.', capability: 'paths.app_log_dir', payload_format: 'empty', output_kind: .string_type },
		ipc.CommandSpec{ command: 'paths.home_dir', description: 'Return the current user home directory.', capability: 'paths.home_dir', payload_format: 'empty', output_kind: .string_type },
		ipc.CommandSpec{ command: 'paths.temp_dir', description: 'Return the OS temporary directory.', capability: 'paths.temp_dir', payload_format: 'empty', output_kind: .string_type },
	]
}

// mobile_core_command_specs appends canonical descriptors for mobile permissions,
// haptics, share, and biometrics commands.
fn mobile_core_command_specs() []ipc.CommandSpec {
	perm_fields := [
		ipc.FieldSpec{ name: 'permission', kind: .string_type },
		ipc.FieldSpec{ name: 'state', kind: .string_type },
		ipc.FieldSpec{ name: 'granted', kind: .bool_type },
		ipc.FieldSpec{ name: 'can_ask_again', kind: .bool_type },
		ipc.FieldSpec{ name: 'reason', kind: .string_type },
	]
	return [
		ipc.CommandSpec{
			command:        'permissions.check'
			description:    'Query capability and OS runtime authorization state for a mobile permission without prompting.'
			capability:     'permissions.check'
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'permission', kind: .string_type },
			]
			output_fields:  perm_fields
		},
		ipc.CommandSpec{
			command:        'permissions.query'
			description:    'Alias for permissions.check querying mobile permission authorization state.'
			capability:     'permissions.query'
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'permission', kind: .string_type },
			]
			output_fields:  perm_fields
		},
		ipc.CommandSpec{
			command:        'permissions.request'
			description:    'Enforce capability policy and request OS runtime authorization for a mobile permission.'
			capability:     'permissions.request'
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'permission', kind: .string_type },
			]
			output_fields:  perm_fields
		},
		ipc.CommandSpec{
			command:        'haptics.impact'
			description:    'Trigger a mobile impact haptic pulse (`light`, `medium`, `heavy`, `soft`, `rigid`).'
			capability:     'haptics.impact'
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'style', kind: .string_type, required: false },
			]
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        'haptics.notification'
			description:    'Trigger a mobile semantic notification haptic (`success`, `warning`, `error`).'
			capability:     'haptics.notification'
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'type', kind: .string_type, required: false },
			]
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        'haptics.selection'
			description:    'Trigger a subtle selection-change haptic tick.'
			capability:     'haptics.selection'
			payload_format: 'empty'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        'haptics.vibrate'
			description:    'Vibrate the mobile device for a bounded duration in milliseconds.'
			capability:     'haptics.vibrate'
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'duration_ms', kind: .int_type, required: false },
			]
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        'share.can_share'
			description:    'Report whether native OS share sheets are supported on the active host.'
			capability:     'share.can_share'
			payload_format: 'empty'
			output_fields:  [
				ipc.FieldSpec{ name: 'supported', kind: .bool_type },
			]
		},
		ipc.CommandSpec{
			command:        'share.share'
			description:    'Present the native OS share sheet for text, URLs, or app-sandbox files.'
			capability:     'share.share'
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'title', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'text', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'url', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'files', kind: .array_type, required: false },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'shared', kind: .bool_type },
				ipc.FieldSpec{ name: 'platform', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:        'biometrics.is_available'
			description:    'Query device biometric hardware availability and enrollment status.'
			capability:     'biometrics.is_available'
			payload_format: 'empty'
			output_fields:  [
				ipc.FieldSpec{ name: 'available', kind: .bool_type },
				ipc.FieldSpec{ name: 'enrolled', kind: .bool_type },
				ipc.FieldSpec{ name: 'biometry_type', kind: .string_type },
				ipc.FieldSpec{ name: 'reason', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:        'biometrics.authenticate'
			description:    'Prompt for native OS biometric authentication (fail-closed on desktop).'
			capability:     'biometrics.authenticate'
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'reason', kind: .string_type },
				ipc.FieldSpec{ name: 'allow_device_credential', kind: .bool_type, required: false },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'authenticated', kind: .bool_type },
				ipc.FieldSpec{ name: 'cancelled', kind: .bool_type },
				ipc.FieldSpec{ name: 'error_code', kind: .string_type },
				ipc.FieldSpec{ name: 'message', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:        'geolocation.get_current_position'
			description:    'Acquire a single geographic coordinate fix from mobile GPS/network location.'
			capability:     'geolocation.get_current_position'
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'enable_high_accuracy', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'timeout_ms', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'maximum_age_ms', kind: .int_type, required: false },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'latitude', kind: .float_type },
				ipc.FieldSpec{ name: 'longitude', kind: .float_type },
				ipc.FieldSpec{ name: 'accuracy', kind: .float_type },
				ipc.FieldSpec{ name: 'altitude', kind: .float_type },
				ipc.FieldSpec{ name: 'altitude_accuracy', kind: .float_type },
				ipc.FieldSpec{ name: 'heading', kind: .float_type },
				ipc.FieldSpec{ name: 'speed', kind: .float_type },
				ipc.FieldSpec{ name: 'timestamp_ms', kind: .int_type },
			]
		},
		ipc.CommandSpec{
			command:        'geolocation.watch_position'
			description:    'Subscribe to streaming mobile geolocation updates pushed onto an optional IPC channel.'
			capability:     'geolocation.watch_position'
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'channel_id', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'enable_high_accuracy', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'timeout_ms', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'maximum_age_ms', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'min_distance_m', kind: .float_type, required: false },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'watch_id', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:        'geolocation.clear_watch'
			description:    'Stop an active mobile geolocation watch subscription by watch_id.'
			capability:     'geolocation.clear_watch'
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'watch_id', kind: .string_type },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'cleared', kind: .bool_type },
			]
		},
		ipc.CommandSpec{
			command:        'keyboard.show'
			description:    'Present the mobile soft keyboard.'
			capability:     'keyboard.show'
			payload_format: 'empty'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        'keyboard.hide'
			description:    'Dismiss the mobile soft keyboard.'
			capability:     'keyboard.hide'
			payload_format: 'empty'
			output_kind:    .string_type
		},
		ipc.CommandSpec{
			command:        'keyboard.set_resize_mode'
			description:    'Configure soft-keyboard viewport resize mode (native, body, ionic, none).'
			capability:     'keyboard.set_resize_mode'
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'mode', kind: .string_type },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'mode', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:        'camera.capture_photo'
			description:    'Capture a photo via the native mobile camera (fail-closed on desktop or permission denial).'
			capability:     'camera.capture_photo'
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'quality', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'max_width', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'max_height', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'facing', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'allow_editing', kind: .bool_type, required: false },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'cancelled', kind: .bool_type },
				ipc.FieldSpec{ name: 'assets', kind: .array_type },
			]
		},
		ipc.CommandSpec{
			command:        'camera.pick_image'
			description:    'Select one or more images from the mobile photo library.'
			capability:     'camera.pick_image'
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'quality', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'max_width', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'max_height', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'allow_multiple', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'limit', kind: .int_type, required: false },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'cancelled', kind: .bool_type },
				ipc.FieldSpec{ name: 'assets', kind: .array_type },
			]
		},
		ipc.CommandSpec{
			command:        'camera.scan_barcode'
			description:    'Scan a QR or barcode using native Android/iOS camera APIs without external CocoaPods.'
			capability:     'camera.scan_barcode'
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'formats', kind: .array_type, required: false },
				ipc.FieldSpec{ name: 'timeout_ms', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'facing', kind: .string_type, required: false },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'cancelled', kind: .bool_type },
				ipc.FieldSpec{ name: 'value', kind: .string_type },
				ipc.FieldSpec{ name: 'format', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:        'push.register'
			description:    'Register with the native remote push backend (UnifiedPush, APNs, FCM, or Web Push).'
			capability:     'push:register'
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'transport', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'distributor', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'application_server_key', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'topics', kind: .array_type, required: false },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'endpoint', kind: .string_type },
				ipc.FieldSpec{ name: 'token', kind: .string_type },
				ipc.FieldSpec{ name: 'transport', kind: .string_type },
				ipc.FieldSpec{ name: 'distributor', kind: .string_type },
				ipc.FieldSpec{ name: 'registered_at_ms', kind: .int_type },
			]
		},
		ipc.CommandSpec{
			command:        'push.unregister'
			description:    'Revoke the local remote push registration cleanly.'
			capability:     'push:register'
			payload_format: 'empty'
			output_fields:  [
				ipc.FieldSpec{ name: 'unregistered', kind: .bool_type },
			]
		},
		ipc.CommandSpec{
			command:        'push.get_permission_state'
			description:    'Query OS remote push notification permission state without prompting.'
			capability:     'push:register'
			payload_format: 'empty'
			output_fields:  [
				ipc.FieldSpec{ name: 'state', kind: .string_type },
				ipc.FieldSpec{ name: 'granted', kind: .bool_type },
				ipc.FieldSpec{ name: 'can_ask_again', kind: .bool_type },
				ipc.FieldSpec{ name: 'reason', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:        'push.request_permission'
			description:    'Request OS remote push notification permission.'
			capability:     'push:register'
			payload_format: 'empty'
			output_fields:  [
				ipc.FieldSpec{ name: 'state', kind: .string_type },
				ipc.FieldSpec{ name: 'granted', kind: .bool_type },
				ipc.FieldSpec{ name: 'can_ask_again', kind: .bool_type },
				ipc.FieldSpec{ name: 'reason', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:        'push.get_endpoint'
			description:    'Return the currently active remote push endpoint or device token.'
			capability:     'push:register'
			payload_format: 'empty'
			output_fields:  [
				ipc.FieldSpec{ name: 'endpoint', kind: .string_type },
				ipc.FieldSpec{ name: 'token', kind: .string_type },
				ipc.FieldSpec{ name: 'transport', kind: .string_type },
				ipc.FieldSpec{ name: 'distributor', kind: .string_type },
				ipc.FieldSpec{ name: 'registered_at_ms', kind: .int_type },
			]
		},
		ipc.CommandSpec{
			command:        'push.deliver_incoming'
			description:    'Validate and dispatch an incoming or opened remote push payload (including RFC 8291 encrypted envelopes).'
			capability:     'push:receive'
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'id', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'title', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'body', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'transport', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'encrypted', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'opened', kind: .bool_type, required: false },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'id', kind: .string_type },
				ipc.FieldSpec{ name: 'transport', kind: .string_type },
				ipc.FieldSpec{ name: 'encrypted', kind: .bool_type },
				ipc.FieldSpec{ name: 'received_at_ms', kind: .int_type },
			]
		},
	]
}
