module bundler

fn scheme_config() PackageConfig {
	return PackageConfig{
		name:        'my-app'
		version:     '1.2.3'
		binary:      'build/my-app'
		description: 'My test application'
		mime_types:  ['text/plain']
		url_schemes: ['myapp']
	}
}

fn test_url_scheme_validation_rejects_reserved_and_malformed() {
	for bad in ['https', 'vulpi', 'javascript', 'M', 'My', '1app', 'my app', 'my_app', 'a;b', ''] {
		mut cfg := scheme_config()
		cfg = PackageConfig{
			...cfg
			url_schemes: [bad]
		}
		cfg.validate() or { continue }
		assert false, 'scheme "${bad}" should be rejected'
	}
	scheme_config().validate()!
}

fn test_desktop_entry_registers_scheme_handler_and_accepts_url() {
	entry := scheme_config().desktop_entry()!
	assert entry.contains('Exec=my-app %u\n')
	assert entry.contains('MimeType=text/plain;x-scheme-handler/myapp;\n')
}

fn test_desktop_entry_without_schemes_is_unchanged() {
	entry := PackageConfig{
		name:    'my-app'
		version: '1.2.3'
		binary:  'build/my-app'
	}.desktop_entry()!
	assert entry.contains('Exec=my-app\n')
	assert !entry.contains('x-scheme-handler')
	assert !entry.contains('%u')
}

fn test_desktop_entry_does_not_duplicate_scheme_handler() {
	cfg := PackageConfig{
		...scheme_config()
		mime_types: ['x-scheme-handler/myapp']
	}
	entry := cfg.desktop_entry()!
	assert entry.contains('MimeType=x-scheme-handler/myapp;\n')
}

fn test_info_plist_declares_url_types() {
	plist := scheme_config().info_plist()!
	assert plist.contains('<key>CFBundleURLTypes</key>')
	assert plist.contains('<key>CFBundleURLSchemes</key>')
	assert plist.contains('<string>myapp</string>')
}

fn test_info_plist_without_schemes_has_no_url_types() {
	plist := PackageConfig{
		name:    'my-app'
		version: '1.2.3'
		binary:  'build/my-app'
	}.info_plist()!
	assert !plist.contains('CFBundleURLTypes')
}

fn test_windows_nsis_registers_per_user_protocol() {
	script := scheme_config().windows_nsis_script('out.exe')!
	assert script.contains('WriteRegStr HKCU "Software\\Classes\\myapp" "URL Protocol" ""')
	assert script.contains('shell\\open\\command')
	assert script.contains('"%1"')
	assert script.contains('DeleteRegKey HKCU "Software\\Classes\\myapp"')
	assert !script.contains('HKLM')
}

fn test_windows_wix_registers_per_user_protocol() {
	wxs := scheme_config().windows_wix_manifest('11111111-2222-3333-4444-555555555555')!
	assert wxs.contains('Root="HKCU" Key="Software\\Classes\\myapp"')
	assert wxs.contains('Name="URL Protocol"')
	assert wxs.contains('&quot;%1&quot;')
}
