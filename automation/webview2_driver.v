// Windows WebView2 / msedgedriver version matching and capability helpers (#283).
module automation

import json2
import strconv

// DriverCompatibilityResult describes whether an installed `msedgedriver`
// matches the installed Microsoft Edge WebView2 Runtime major version.
pub struct DriverCompatibilityResult {
pub:
	// compatible is true when both versions parse and share the same major version.
	compatible bool
	// driver_version is the raw driver version string.
	driver_version string
	// runtime_version is the raw WebView2 runtime version string.
	runtime_version string
	// driver_major is the parsed major version of `msedgedriver` (-1 if unparseable).
	driver_major int = -1
	// runtime_major is the parsed major version of the WebView2 runtime (-1 if unparseable).
	runtime_major int = -1
	// message is empty when compatible, or an actionable diagnostic message on mismatch.
	message string
}

// WindowsWebView2Config configures W3C WebDriver capabilities for `msedgedriver`
// launching a Vulpi desktop application in WebView2 mode.
pub struct WindowsWebView2Config {
pub:
	// app_binary is the path to the Vulpi `.exe` application binary.
	app_binary string
	// app_args holds optional CLI arguments passed to the application binary.
	app_args []string
	// debugger_address optionally attaches to an already-running WebView2 debug port.
	debugger_address string
}

// parse_major_version extracts the first dotted numeric version major component
// from strings such as `"Microsoft Edge WebDriver 134.0.3124.51 (...)"` or `"134.0.3124.51"`.
pub fn parse_major_version(raw string) !int {
	trimmed := raw.trim_space()
	if trimmed == '' {
		return error('vulpi.automation: empty version string')
	}
	mut i := 0
	for i < trimmed.len {
		if trimmed[i].is_digit() {
			start := i
			for i < trimmed.len && trimmed[i].is_digit() {
				i++
			}
			if i < trimmed.len && trimmed[i] == `.` {
				major_str := trimmed[start..i]
				major := strconv.atoi(major_str) or {
					return error('vulpi.automation: invalid major version "${major_str}"')
				}
				if major <= 0 {
					return error('vulpi.automation: non-positive major version ${major}')
				}
				return major
			}
			continue
		}
		i++
	}
	return error('vulpi.automation: could not extract dotted version from "${trimmed}"')
}

// check_driver_runtime_compatibility verifies that `msedgedriver` and the
// installed WebView2 Runtime share the same major version, returning a clear
// remediation message when mismatched.
pub fn check_driver_runtime_compatibility(driver_version string, runtime_version string) DriverCompatibilityResult {
	d_maj := parse_major_version(driver_version) or {
		return DriverCompatibilityResult{
			compatible:      false
			driver_version:  driver_version
			runtime_version: runtime_version
			message:         'msedgedriver version "${driver_version}" could not be parsed (${err.msg()}). Ensure msedgedriver matches installed WebView2 Runtime "${runtime_version}".'
		}
	}
	r_maj := parse_major_version(runtime_version) or {
		return DriverCompatibilityResult{
			compatible:      false
			driver_version:  driver_version
			runtime_version: runtime_version
			driver_major:    d_maj
			message:         'WebView2 Runtime version "${runtime_version}" could not be parsed (${err.msg()}). Install Microsoft Edge WebView2 Runtime matching msedgedriver major ${d_maj}.'
		}
	}
	if d_maj != r_maj {
		return DriverCompatibilityResult{
			compatible:      false
			driver_version:  driver_version
			runtime_version: runtime_version
			driver_major:    d_maj
			runtime_major:   r_maj
			message:         'msedgedriver version ${driver_version} (major ${d_maj}) does not match installed WebView2 Runtime version ${runtime_version} (major ${r_maj}). Install msedgedriver ${r_maj}.x matching your WebView2 Runtime or set MSEDGEDRIVER_PATH.'
		}
	}
	return DriverCompatibilityResult{
		compatible:      true
		driver_version:  driver_version
		runtime_version: runtime_version
		driver_major:    d_maj
		runtime_major:   r_maj
	}
}

// build_webview2_capabilities_json builds the W3C WebDriver `capabilities` JSON
// payload for driving a Vulpi WebView2 app through `msedgedriver`.
pub fn build_webview2_capabilities_json(cfg WindowsWebView2Config) string {
	mut edge_opts := map[string]json2.Any{}
	if cfg.app_binary.trim_space() != '' {
		edge_opts['binary'] = json2.Any(cfg.app_binary.trim_space())
	}
	if cfg.app_args.len > 0 {
		mut arg_list := []json2.Any{cap: cfg.app_args.len}
		for a in cfg.app_args {
			arg_list << json2.Any(a)
		}
		edge_opts['args'] = json2.Any(arg_list)
	}
	if cfg.debugger_address.trim_space() != '' {
		edge_opts['debuggerAddress'] = json2.Any(cfg.debugger_address.trim_space())
	}
	always_match := {
		'browserName':    json2.Any('webview2')
		'ms:edgeOptions': json2.Any(edge_opts)
	}
	root := {
		'capabilities': json2.Any({
			'alwaysMatch': json2.Any(always_match)
		})
	}
	return json2.encode(root)
}
