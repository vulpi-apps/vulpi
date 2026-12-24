// Cross-platform file association declarations and bundler emitters for
// Linux (`.desktop` + XDG shared-mime-info XML), macOS (`CFBundleDocumentTypes`
// + `UTExportedTypeDeclarations`), Windows (safe per-ProgID + `OpenWithProgids`
// registry entries for NSIS & WiX), and Android (`AndroidManifest.xml` intent filters).
module bundler

// ExportedTypeConfig declares a custom macOS Uniform Type Identifier exported
// by the application (`UTExportedTypeDeclarations`).
pub struct ExportedTypeConfig {
pub:
	// identifier is the reverse-DNS UTI (for example `com.example.app.note`).
	identifier string
	// conforms_to lists parent UTIs (for example `['public.data', 'public.plain-text']`).
	conforms_to []string
	// description is the optional human-readable UTI description.
	description string
}

// FileAssociation declares one document or file-type association emitted across
// all supported OS bundlers (`bundle.file_associations`).
pub struct FileAssociation {
pub:
	// ext lists file extensions without or with leading dot (for example `['md', 'markdown']`).
	ext []string
	// name is the short human-readable document type name (for example `Markdown Document`).
	name string
	// description is a human-readable description of the file type.
	description string
	// mime_type is the MIME media type (for example `text/markdown`).
	mime_type string
	// content_types lists macOS UTIs (`LSItemContentTypes`, for example `['net.daringfireball.markdown']`).
	content_types []string
	// role is the macOS `CFBundleTypeRole` (`Editor`, `Viewer`, `Shell`, `QLGenerator`, `None`).
	role string
	// rank is the macOS `LSHandlerRank` (`Owner`, `Default`, `Alternate`, `None`).
	rank string
	// icon is an optional relative icon file path for this document type.
	icon string
	// exported_type optionally declares a custom macOS `UTExportedTypeDeclarations` entry.
	exported_type ExportedTypeConfig
}

// normalize_file_ext validates and normalizes a single file extension (lowercase,
// no leading dot, safe ASCII identifier characters).
pub fn normalize_file_ext(raw string) !string {
	clean := raw.trim_space().trim_left('.').to_lower()
	if clean == '' || clean.len > 32 {
		return error('bundler: file association extension "${raw}" is invalid')
	}
	for ch in clean {
		ok := (ch >= `a` && ch <= `z`) || (ch >= `0` && ch <= `9`) || ch == `-` || ch == `_`
			|| ch == `+` || ch == `.`
		if !ok {
			return error('bundler: file association extension "${raw}" contains illegal characters')
		}
	}
	if clean.contains('..') {
		return error('bundler: file association extension "${raw}" must not contain ".."')
	}
	return clean
}

// validate_file_associations validates every entry in `PackageConfig.file_associations`.
pub fn validate_file_associations(assocs []FileAssociation) ! {
	for fa in assocs {
		if fa.ext.len == 0 && fa.mime_type.trim_space() == '' && fa.content_types.len == 0 {
			return error('bundler: file association must declare at least one ext, mime_type, or content_types entry')
		}
		for e in fa.ext {
			normalize_file_ext(e)!
		}
		if fa.name.contains('\n') || fa.name.contains('\r') || fa.name.contains('\0') {
			return error('bundler: file association name must be a single line')
		}
		if fa.description.contains('\n') || fa.description.contains('\r')
			|| fa.description.contains('\0') {
			return error('bundler: file association description must be a single line')
		}
		if fa.mime_type.trim_space() != '' {
			mt := fa.mime_type.trim_space()
			if !mt.contains('/') || mt.contains(';') || mt.contains('\n') || mt.contains('\r')
				|| mt.contains(' ') {
				return error('bundler: file association mime_type "${fa.mime_type}" is invalid')
			}
		}
		if fa.role.trim_space() != ''
			&& fa.role.trim_space() !in ['Editor', 'Viewer', 'Shell', 'QLGenerator', 'None'] {
			return error('bundler: file association role "${fa.role}" must be Editor, Viewer, Shell, QLGenerator, or None')
		}
		if fa.rank.trim_space() != ''
			&& fa.rank.trim_space() !in ['Owner', 'Default', 'Alternate', 'None'] {
			return error('bundler: file association rank "${fa.rank}" must be Owner, Default, Alternate, or None')
		}
		if fa.icon.trim_space() != '' {
			validate_relative_path('file_associations.icon', fa.icon)!
		}
		for uti in fa.content_types {
			if uti.trim_space() == '' || uti.contains('\n') || uti.contains('\r')
				|| uti.contains('<') || uti.contains('>') {
				return error('bundler: file association content_type "${uti}" is invalid')
			}
		}
		if fa.exported_type.identifier.trim_space() != '' {
			if !is_valid_bundle_id(fa.exported_type.identifier.trim_space()) {
				return error('bundler: file association exported_type.identifier "${fa.exported_type.identifier}" must be reverse-DNS')
			}
		}
	}
}

// file_association_mime_types returns deduplicated MIME types declared across
// `file_associations` (synthesizing `application/x-<name>-<ext>` when an
// association lists extensions without an explicit `mime_type`).
pub fn (c PackageConfig) file_association_mime_types() []string {
	mut out := []string{}
	for fa in c.file_associations {
		mt := fa.mime_type.trim_space()
		if mt != '' {
			if mt !in out {
				out << mt
			}
			continue
		}
		for e in fa.ext {
			norm := normalize_file_ext(e) or { continue }
			synth := 'application/x-${c.name}-${norm}'
			if synth !in out {
				out << synth
			}
		}
	}
	return out
}

// has_xdg_mime_package reports whether `c.file_associations` requires an XDG
// shared-mime-info XML package file (`share/mime/packages/<name>.xml`) on Linux.
pub fn (c PackageConfig) has_xdg_mime_package() bool {
	for fa in c.file_associations {
		if fa.ext.len > 0 {
			return true
		}
	}
	return false
}

// xdg_mime_package_xml renders a freedesktop.org shared-mime-info XML file
// mapping configured extensions to their MIME types for Linux desktops.
pub fn (c PackageConfig) xdg_mime_package_xml() !string {
	c.validate()!
	mut lines := [
		'<?xml version="1.0" encoding="UTF-8"?>',
		'<mime-info xmlns="http://www.freedesktop.org/standards/shared-mime-info">',
	]
	for fa in c.file_associations {
		if fa.ext.len == 0 {
			continue
		}
		mut exts := []string{}
		for e in fa.ext {
			exts << normalize_file_ext(e)!
		}
		mt := if fa.mime_type.trim_space() != '' {
			fa.mime_type.trim_space()
		} else {
			'application/x-${c.name}-${exts[0]}'
		}
		comment := if fa.description.trim_space() != '' {
			fa.description.trim_space()
		} else if fa.name.trim_space() != '' {
			fa.name.trim_space()
		} else {
			'${c.name} document'
		}
		lines << '  <mime-type type="${xml_escape(mt)}">'
		lines << '    <comment>${xml_escape(comment)}</comment>'
		for ext in exts {
			lines << '    <glob pattern="*.${xml_escape(ext)}"/>'
		}
		lines << '  </mime-type>'
	}
	lines << '</mime-info>'
	return lines.join('\n') + '\n'
}

// macos_document_types_plist renders `<array>...</array>` for macOS
// `Info.plist` `CFBundleDocumentTypes`, or `''` when no associations exist.
fn (c PackageConfig) macos_document_types_plist() string {
	if c.file_associations.len == 0 {
		return ''
	}
	mut lines := ['<array>']
	for fa in c.file_associations {
		role := if fa.role.trim_space() != '' { fa.role.trim_space() } else { 'Editor' }
		rank := if fa.rank.trim_space() != '' { fa.rank.trim_space() } else { 'Default' }
		type_name := if fa.name.trim_space() != '' {
			fa.name.trim_space()
		} else if fa.description.trim_space() != '' {
			fa.description.trim_space()
		} else if fa.ext.len > 0 {
			fa.ext[0].trim_left('.').to_upper() + ' Document'
		} else {
			'${macos_display_name(c.name)} Document'
		}
		lines << '\t\t<dict>'
		lines << '\t\t\t<key>CFBundleTypeName</key>'
		lines << '\t\t\t<string>${xml_escape(type_name)}</string>'
		lines << '\t\t\t<key>CFBundleTypeRole</key>'
		lines << '\t\t\t<string>${xml_escape(role)}</string>'
		lines << '\t\t\t<key>LSHandlerRank</key>'
		lines << '\t\t\t<string>${xml_escape(rank)}</string>'
		if fa.ext.len > 0 {
			lines << '\t\t\t<key>CFBundleTypeExtensions</key>'
			lines << '\t\t\t<array>'
			for e in fa.ext {
				norm := normalize_file_ext(e) or { continue }
				lines << '\t\t\t\t<string>${xml_escape(norm)}</string>'
			}
			lines << '\t\t\t</array>'
		}
		if fa.mime_type.trim_space() != '' {
			lines << '\t\t\t<key>CFBundleTypeMIMETypes</key>'
			lines << '\t\t\t<array>'
			lines << '\t\t\t\t<string>${xml_escape(fa.mime_type.trim_space())}</string>'
			lines << '\t\t\t</array>'
		}
		mut utis := fa.content_types.clone()
		if fa.exported_type.identifier.trim_space() != ''
			&& fa.exported_type.identifier.trim_space() !in utis {
			utis << fa.exported_type.identifier.trim_space()
		}
		if utis.len > 0 {
			lines << '\t\t\t<key>LSItemContentTypes</key>'
			lines << '\t\t\t<array>'
			for uti in utis {
				lines << '\t\t\t\t<string>${xml_escape(uti.trim_space())}</string>'
			}
			lines << '\t\t\t</array>'
		}
		if fa.icon.trim_space() != '' {
			lines << '\t\t\t<key>CFBundleTypeIconFile</key>'
			lines << '\t\t\t<string>${xml_escape(base_name(fa.icon.trim_space()))}</string>'
		}
		lines << '\t\t</dict>'
	}
	lines << '\t</array>'
	return lines.join('\n')
}

// macos_exported_types_plist renders `<array>...</array>` for macOS
// `Info.plist` `UTExportedTypeDeclarations`, or `''` if none are declared.
fn (c PackageConfig) macos_exported_types_plist() string {
	mut has_any := false
	for fa in c.file_associations {
		if fa.exported_type.identifier.trim_space() != '' {
			has_any = true
			break
		}
	}
	if !has_any {
		return ''
	}
	mut lines := ['<array>']
	for fa in c.file_associations {
		uti := fa.exported_type.identifier.trim_space()
		if uti == '' {
			continue
		}
		desc := if fa.exported_type.description.trim_space() != '' {
			fa.exported_type.description.trim_space()
		} else if fa.description.trim_space() != '' {
			fa.description.trim_space()
		} else {
			fa.name.trim_space()
		}
		conforms := if fa.exported_type.conforms_to.len > 0 {
			fa.exported_type.conforms_to
		} else {
			['public.data']
		}
		lines << '\t\t<dict>'
		lines << '\t\t\t<key>UTTypeIdentifier</key>'
		lines << '\t\t\t<string>${xml_escape(uti)}</string>'
		if desc != '' {
			lines << '\t\t\t<key>UTTypeDescription</key>'
			lines << '\t\t\t<string>${xml_escape(desc)}</string>'
		}
		lines << '\t\t\t<key>UTTypeConformsTo</key>'
		lines << '\t\t\t<array>'
		for parent in conforms {
			lines << '\t\t\t\t<string>${xml_escape(parent.trim_space())}</string>'
		}
		lines << '\t\t\t</array>'
		lines << '\t\t\t<key>UTTypeTagSpecification</key>'
		lines << '\t\t\t<dict>'
		if fa.ext.len > 0 {
			lines << '\t\t\t\t<key>public.filename-extension</key>'
			lines << '\t\t\t\t<array>'
			for e in fa.ext {
				norm := normalize_file_ext(e) or { continue }
				lines << '\t\t\t\t\t<string>${xml_escape(norm)}</string>'
			}
			lines << '\t\t\t\t</array>'
		}
		if fa.mime_type.trim_space() != '' {
			lines << '\t\t\t\t<key>public.mime-type</key>'
			lines << '\t\t\t\t<string>${xml_escape(fa.mime_type.trim_space())}</string>'
		}
		lines << '\t\t\t</dict>'
		lines << '\t\t</dict>'
	}
	lines << '\t</array>'
	return lines.join('\n')
}

// windows_file_assoc_prog_id constructs an application-owned Windows ProgID
// (`<bundle_id>.<ext>`) so installing and uninstalling never overwrites or
// deletes another application's extension registration.
pub fn windows_file_assoc_prog_id(bundle_id string, ext string) string {
	clean_ext := ext.trim_space().trim_left('.').to_lower()
	return '${bundle_id.trim_space()}.${clean_ext}'
}

// windows_nsis_file_assoc_install_lines emits NSIS registry writes for file
// associations using app-owned ProgIDs and `OpenWithProgids` values plus
// `Applications\<exe>\SupportedTypes`.
fn windows_nsis_file_assoc_install_lines(c PackageConfig, reg_root string, exe string, ico_base string) []string {
	if c.file_associations.len == 0 {
		return []string{}
	}
	id := c.effective_bundle_id()
	icon_ref := if ico_base != '' { '\$INSTDIR\\${ico_base}' } else { '\$INSTDIR\\${exe},0' }
	mut lines := []string{}
	mut seen_ext := map[string]bool{}
	for fa in c.file_associations {
		desc := if fa.description.trim_space() != '' {
			fa.description.trim_space()
		} else if fa.name.trim_space() != '' {
			fa.name.trim_space()
		} else {
			'${c.name} Document'
		}
		for e in fa.ext {
			norm := normalize_file_ext(e) or { continue }
			if norm in seen_ext {
				continue
			}
			seen_ext[norm] = true
			prog_id := windows_file_assoc_prog_id(id, norm)
			lines << '  WriteRegStr ${reg_root} "Software\\Classes\\${prog_id}" "" "${desc}"'
			lines << '  WriteRegStr ${reg_root} "Software\\Classes\\${prog_id}\\DefaultIcon" "" "${icon_ref}"'
			lines << '  WriteRegStr ${reg_root} "Software\\Classes\\${prog_id}\\shell\\open\\command" "" \'"\$INSTDIR\\${exe}" "%1"\''
			lines << '  WriteRegStr ${reg_root} "Software\\Classes\\.${norm}\\OpenWithProgids" "${prog_id}" ""'
			lines << '  WriteRegStr ${reg_root} "Software\\Classes\\Applications\\${exe}\\SupportedTypes" ".${norm}" ""'
			lines << '  WriteRegStr ${reg_root} "Software\\${id}\\Capabilities\\FileAssociations" ".${norm}" "${prog_id}"'
		}
	}
	if seen_ext.len > 0 {
		lines << '  WriteRegStr ${reg_root} "Software\\Classes\\Applications\\${exe}\\shell\\open\\command" "" \'"\$INSTDIR\\${exe}" "%1"\''
		lines << '  WriteRegStr ${reg_root} "Software\\RegisteredApplications" "${id}" "Software\\${id}\\Capabilities"'
	}
	return lines
}

// windows_nsis_file_assoc_uninstall_lines emits NSIS uninstall lines that
// delete ONLY this application's own ProgID keys and named `OpenWithProgids`
// values, leaving other apps' registrations on `Software\Classes\.<ext>` intact.
fn windows_nsis_file_assoc_uninstall_lines(c PackageConfig, reg_root string, exe string) []string {
	if c.file_associations.len == 0 {
		return []string{}
	}
	id := c.effective_bundle_id()
	mut lines := []string{}
	mut seen_ext := map[string]bool{}
	for fa in c.file_associations {
		for e in fa.ext {
			norm := normalize_file_ext(e) or { continue }
			if norm in seen_ext {
				continue
			}
			seen_ext[norm] = true
			prog_id := windows_file_assoc_prog_id(id, norm)
			lines << '  DeleteRegValue ${reg_root} "Software\\Classes\\.${norm}\\OpenWithProgids" "${prog_id}"'
			lines << '  DeleteRegKey ${reg_root} "Software\\Classes\\${prog_id}"'
		}
	}
	if seen_ext.len > 0 {
		lines << '  DeleteRegKey ${reg_root} "Software\\Classes\\Applications\\${exe}"'
		lines << '  DeleteRegValue ${reg_root} "Software\\RegisteredApplications" "${id}"'
		lines << '  DeleteRegKey ${reg_root} "Software\\${id}\\Capabilities"'
	}
	return lines
}

// windows_wix_file_assoc_lines emits WiX registry entries for file associations
// using app-owned ProgIDs and `OpenWithProgids` named values so MSI uninstall
// removes only this application's own entries.
fn windows_wix_file_assoc_lines(c PackageConfig, reg_root string, exe string, ico_base string, indent string) []string {
	if c.file_associations.len == 0 {
		return []string{}
	}
	id := c.effective_bundle_id()
	icon_ref := if ico_base != '' {
		'[INSTALLFOLDER]${xml_escape(ico_base)}'
	} else {
		'[INSTALLFOLDER]${xml_escape(exe)},0'
	}
	mut lines := []string{}
	mut seen_ext := map[string]bool{}
	for fa in c.file_associations {
		desc := if fa.description.trim_space() != '' {
			fa.description.trim_space()
		} else if fa.name.trim_space() != '' {
			fa.name.trim_space()
		} else {
			'${c.name} Document'
		}
		for e in fa.ext {
			norm := normalize_file_ext(e) or { continue }
			if norm in seen_ext {
				continue
			}
			seen_ext[norm] = true
			prog_id := windows_file_assoc_prog_id(id, norm)
			lines << '${indent}<RegistryKey Root="${reg_root}" Key="Software\\Classes\\${xml_escape(prog_id)}">'
			lines << '${indent}  <RegistryValue Type="string" Value="${xml_escape(desc)}"/>'
			lines << '${indent}  <RegistryKey Key="DefaultIcon">'
			lines << '${indent}    <RegistryValue Type="string" Value="${icon_ref}"/>'
			lines << '${indent}  </RegistryKey>'
			lines << '${indent}  <RegistryKey Key="shell\\open\\command">'
			lines << '${indent}    <RegistryValue Type="string" Value="&quot;[INSTALLFOLDER]${xml_escape(exe)}&quot; &quot;%1&quot;"/>'
			lines << '${indent}  </RegistryKey>'
			lines << '${indent}</RegistryKey>'
			lines << '${indent}<RegistryValue Root="${reg_root}" Key="Software\\Classes\\.${xml_escape(norm)}\\OpenWithProgids" Name="${xml_escape(prog_id)}" Type="string" Value=""/>'
			lines << '${indent}<RegistryValue Root="${reg_root}" Key="Software\\Classes\\Applications\\${xml_escape(exe)}\\SupportedTypes" Name=".${xml_escape(norm)}" Type="string" Value=""/>'
			lines << '${indent}<RegistryValue Root="${reg_root}" Key="Software\\${xml_escape(id)}\\Capabilities\\FileAssociations" Name=".${xml_escape(norm)}" Type="string" Value="${xml_escape(prog_id)}"/>'
		}
	}
	if seen_ext.len > 0 {
		lines << '${indent}<RegistryKey Root="${reg_root}" Key="Software\\Classes\\Applications\\${xml_escape(exe)}\\shell\\open\\command">'
		lines << '${indent}  <RegistryValue Type="string" Value="&quot;[INSTALLFOLDER]${xml_escape(exe)}&quot; &quot;%1&quot;"/>'
		lines << '${indent}</RegistryKey>'
		lines << '${indent}<RegistryValue Root="${reg_root}" Key="Software\\RegisteredApplications" Name="${xml_escape(id)}" Type="string" Value="Software\\${xml_escape(id)}\\Capabilities"/>'
	}
	return lines
}

// android_file_assoc_intent_filters renders Android `<intent-filter>` blocks
// for configured `file_associations` on `VulpiActivity`.
fn android_file_assoc_intent_filters(c PackageConfig) []string {
	if c.file_associations.len == 0 {
		return []string{}
	}
	mut lines := []string{}
	for fa in c.file_associations {
		mt := if fa.mime_type.trim_space() != '' {
			fa.mime_type.trim_space()
		} else {
			'application/octet-stream'
		}
		lines << '            <intent-filter>'
		lines << '                <action android:name="android.intent.action.VIEW" />'
		lines << '                <category android:name="android.intent.category.DEFAULT" />'
		lines << '                <data android:scheme="content" />'
		lines << '                <data android:scheme="file" />'
		lines << '                <data android:mimeType="${xml_escape(mt)}" />'
		for e in fa.ext {
			norm := normalize_file_ext(e) or { continue }
			lines << '                <data android:pathPattern=".*\\.${xml_escape(norm)}" />'
		}
		lines << '            </intent-filter>'
	}
	return lines
}
