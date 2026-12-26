// Windows WebView2 SDK acquisition, SHA-256 verification, user-writable cache
// resolution, and C++ shim (`webview_windows_shim.o`) compilation contract.
// Never assumes `~/.vmodules/vulpi` is writable.
module main

import compress.szip
import crypto.sha256
import encoding.hex
import net.http as nethttp
import os

// webview2_sdk_version is the pinned Microsoft.Web.WebView2 NuGet version.
pub const webview2_sdk_version = '1.0.4370.26'

// webview2_nupkg_sha256 is the verified SHA-256 digest of `microsoft.web.webview2.1.0.4370.26.nupkg`.
pub const webview2_nupkg_sha256 = '1c0dacac84b70109b3fd42f90c53a0ba942abc3a87590d7a4e0ccd86e4a06cf4' // DevSkim: ignore DS173237

// webview2_nuget_url is the official NuGet v3 flat-container URL for the pinned SDK.
pub const webview2_nuget_url = 'https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/${webview2_sdk_version}/microsoft.web.webview2.${webview2_sdk_version}.nupkg'

// WebView2CachePaths holds resolved SDK, loader DLL, and C++ shim paths.
pub struct WebView2CachePaths {
pub:
	// cache_root is the user-writable WebView2 cache directory.
	cache_root string
	// include_dir is the directory containing `WebView2.h`.
	include_dir string
	// loader_dll is the path to `WebView2Loader.dll` for the host arch.
	loader_dll string
	// shim_object is the path to the compiled `webview_windows_shim.o` in cache.
	shim_object string
}

// resolve_vulpi_cache_dir resolves the user-writable Vulpi cache directory
// (`VULPI_CACHE_DIR` -> `LOCALAPPDATA\vulpi` -> `XDG_CACHE_HOME/vulpi` -> `~/.cache/vulpi`).
pub fn resolve_vulpi_cache_dir() string {
	explicit := os.getenv('VULPI_CACHE_DIR').trim_space()
	if explicit != '' {
		return explicit
	}
	$if windows {
		local_app := os.getenv('LOCALAPPDATA').trim_space()
		if local_app != '' {
			return os.join_path(local_app, 'vulpi')
		}
	}
	xdg := os.getenv('XDG_CACHE_HOME').trim_space()
	if xdg != '' {
		return os.join_path(xdg, 'vulpi')
	}
	home := os.home_dir()
	if home != '' {
		return os.join_path(home, '.cache', 'vulpi')
	}
	return os.join_path(os.temp_dir(), 'vulpi-cache')
}

// webview2_cache_dir returns `<vulpi_cache>/webview2/1.0.4370.26`.
pub fn webview2_cache_dir() string {
	return os.join_path(resolve_vulpi_cache_dir(), 'webview2', webview2_sdk_version)
}

// webview2_arch_folder returns `arm64` or `x64` for WebView2 native binaries.
pub fn webview2_arch_folder() string {
	$if arm64 {
		return 'arm64'
	}
	return 'x64'
}

// webview2_arch_folder_for_target returns `arm64` or `x64` for an explicit
// target triple or arch string (falling back to the host architecture).
pub fn webview2_arch_folder_for_target(target string) string {
	t := target.trim_space().to_lower()
	if t == '' || t == 'windows' {
		return webview2_arch_folder()
	}
	if t in ['arm64', 'aarch64', 'windows-arm64', 'win32-arm64'] || t.ends_with('-arm64') {
		return 'arm64'
	}
	if t in ['x64', 'x86_64', 'amd64', 'windows-x86_64', 'win32-x64'] || t.ends_with('-x86_64') {
		return 'x64'
	}
	return webview2_arch_folder()
}

// inspect_webview2_cache checks whether `WebView2.h`, `WebView2Loader.dll`,
// and/or `webview_windows_shim.o` exist in `cache_dir` (or repo thirdparty)
// for the host architecture.
pub fn inspect_webview2_cache(cache_dir string, vulpi_root string) WebView2CachePaths {
	return inspect_webview2_cache_for_arch(cache_dir, vulpi_root, webview2_arch_folder())
}

// inspect_webview2_cache_for_arch resolves WebView2 SDK paths and the
// architecture-matched `WebView2Loader.dll` (`x64` or `arm64`).
pub fn inspect_webview2_cache_for_arch(cache_dir string, vulpi_root string, target_arch string) WebView2CachePaths {
	arch := webview2_arch_folder_for_target(target_arch)
	mut include_dir := os.join_path(cache_dir, 'build', 'native', 'include')
	mut loader_dll := os.join_path(cache_dir, 'build', 'native', arch, 'WebView2Loader.dll')
	if !os.is_file(os.join_path(include_dir, 'WebView2.h')) && vulpi_root != '' {
		tp_base := os.join_path(vulpi_root, 'webview', 'thirdparty', 'webview2',
			webview2_sdk_version)
		tp_inc := os.join_path(tp_base, 'build', 'native', 'include')
		tp_dll := os.join_path(tp_base, 'build', 'native', arch, 'WebView2Loader.dll')
		if os.is_file(os.join_path(tp_inc, 'WebView2.h')) {
			include_dir = tp_inc
		}
		if os.is_file(tp_dll) {
			loader_dll = tp_dll
		}
	}
	shim_name := if arch == 'arm64' {
		'webview_windows_shim_arm64.o'
	} else {
		'webview_windows_shim.o'
	}
	shim_object := os.join_path(cache_dir, shim_name)
	return WebView2CachePaths{
		cache_root:  cache_dir
		include_dir: include_dir
		loader_dll:  loader_dll
		shim_object: shim_object
	}
}

// find_vulpi_module_root locates the installed `vulpi` module directory
// (checking `VMODULES`, `~/.vmodules/vulpi`, or `project_dir`).
pub fn find_vulpi_module_root(project_dir string) string {
	vmodules_env := os.getenv('VMODULES').trim_space()
	if vmodules_env != '' {
		sep := $if windows { ';' } $else { ':' }
		for dir in vmodules_env.split(sep) {
			cand := os.join_path(dir.trim_space(), 'vulpi')
			if os.is_file(os.join_path(cand, 'v.mod')) && os.is_dir(os.join_path(cand, 'webview')) {
				return cand
			}
		}
	}
	home := os.home_dir()
	if home != '' {
		cand := os.join_path(home, '.vmodules', 'vulpi')
		if os.is_file(os.join_path(cand, 'v.mod')) && os.is_dir(os.join_path(cand, 'webview')) {
			return cand
		}
	}
	if project_dir != '' {
		if os.is_file(os.join_path(project_dir, 'v.mod'))
			&& os.is_file(os.join_path(project_dir, 'webview', 'webview_windows_shim.cpp')) {
			return project_dir
		}
	}
	return ''
}

// compile_windows_shim_command returns the `g++` argv command compiling
// `webview_windows_shim.cpp` into the user-writable `shim_out` path.
pub fn compile_windows_shim_command(shim_cpp string, include_dir string, shim_out string) []string {
	return ['g++', '-std=c++17', '-c', shim_cpp, '-o', shim_out, '-I', include_dir]
}

@[heap]
struct Webview2DownloadState {
mut:
	file   os.File
	hasher &sha256.Digest = sha256.new()
	err    string
}

// ensure_windows_webview2_sdk ensures the SHA-256-verified WebView2 SDK
// headers and host-arch `WebView2Loader.dll` are cached under `cache_dir` on Windows.
pub fn ensure_windows_webview2_sdk(cache_dir string, vulpi_root string) !WebView2CachePaths {
	return ensure_windows_webview2_sdk_for_arch(cache_dir, vulpi_root, webview2_arch_folder())
}

// ensure_windows_webview2_sdk_for_arch ensures the SHA-256-verified WebView2
// SDK headers and architecture-matched `WebView2Loader.dll` (`x64` or `arm64`)
// are cached under `cache_dir` on Windows.
pub fn ensure_windows_webview2_sdk_for_arch(cache_dir string, vulpi_root string, target_arch string) !WebView2CachePaths {
	paths := inspect_webview2_cache_for_arch(cache_dir, vulpi_root, target_arch)
	if os.is_file(os.join_path(paths.include_dir, 'WebView2.h')) && os.is_file(paths.loader_dll) {
		return paths
	}
	$if !windows {
		return error('WebView2 SDK auto-fetch is only available on Windows')
	}
	os.mkdir_all(cache_dir)!
	nupkg := os.join_path(cache_dir, 'microsoft.web.webview2.${webview2_sdk_version}.nupkg')
	if os.exists(nupkg) {
		os.rm(nupkg) or {}
	}
	mut dl := &Webview2DownloadState{
		file: os.create(nupkg)!
	}
	resp := nethttp.fetch(
		url:                          webview2_nuget_url
		method:                       .get
		user_agent:                   'vulpi-cli/1.0'
		validate:                     true
		allow_redirect:               true
		max_retries:                  2
		stop_copying_limit:           1
		max_total_decompressed_bytes: 0
		on_redirect:                  fn (_req &nethttp.Request, nredirects int, new_url string) ! {
			if nredirects > 5 {
				return error('too many redirects fetching WebView2 SDK')
			}
			if !new_url.starts_with('https://') {
				return error('insecure redirect fetching WebView2 SDK: ${new_url}')
			}
		}
		on_progress_body:             fn [mut dl] (_req &nethttp.Request, chunk []u8, _so_far u64, _total u64, status int) ! {
			if status >= 300 && status < 400 {
				return
			}
			if status >= 400 {
				dl.err = 'WebView2 SDK download returned HTTP ${status}'
				return error(dl.err)
			}
			if chunk.len > 0 {
				dl.file.write(chunk) or {
					dl.err = 'failed writing WebView2 nupkg: ${err.msg()}'
					return error(dl.err)
				}
				dl.hasher.write(chunk) or {
					dl.err = 'failed hashing WebView2 nupkg: ${err.msg()}'
					return error(dl.err)
				}
			}
		}
	) or {
		dl.file.close()
		os.rm(nupkg) or {}
		if dl.err != '' {
			return error(dl.err)
		}
		return error('failed downloading WebView2 SDK: ${err.msg()}')
	}
	dl.file.close()
	if resp.status_code < 200 || resp.status_code >= 300 {
		os.rm(nupkg) or {}
		return error('failed downloading WebView2 SDK: HTTP ${resp.status_code}')
	}
	actual := hex.encode(dl.hasher.sum([]u8{}))
	if actual != webview2_nupkg_sha256 {
		os.rm(nupkg) or {}
		return error('WebView2 nupkg SHA-256 mismatch: got ${actual}, want ${webview2_nupkg_sha256}')
	}
	extract_zip_bounded(nupkg, cache_dir, szip.untrusted_limits()) or {
		return error('failed extracting WebView2 SDK: ${err.msg()}')
	}
	resolved := inspect_webview2_cache_for_arch(cache_dir, vulpi_root, target_arch)
	if !os.is_file(os.join_path(resolved.include_dir, 'WebView2.h'))
		|| !os.is_file(resolved.loader_dll) {
		return error('WebView2 SDK extraction incomplete under ${cache_dir}')
	}
	return resolved
}

// extract_zip_bounded extracts `archive_path` into `dest_dir` using explicit
// `szip.Limits` (such as `szip.untrusted_limits()`) and streaming entry writes,
// rejecting path traversal, absolute entry names, and decompression bombs.
pub fn extract_zip_bounded(archive_path string, dest_dir string, limits szip.Limits) ! {
	if !os.is_dir(dest_dir) {
		return error('destination directory does not exist: ${dest_dir}')
	}
	root := os.real_path(dest_dir)
	mut z := szip.open_with_limits(archive_path, .no_compression, .read_only, limits)!
	defer {
		z.close()
	}
	total := z.total()!
	for i in 0 .. total {
		z.open_entry_by_index(i)!
		raw_name := z.name()
		norm := raw_name.replace('\\', '/')
		if norm == '' || norm.starts_with('/') || norm.contains('\0') {
			z.close_entry()
			return error('invalid zip entry path: "${raw_name}"')
		}
		if norm.len >= 2 && norm[1] == `:` {
			z.close_entry()
			return error('invalid zip entry drive path: "${raw_name}"')
		}
		mut parts := []string{}
		for seg in norm.split('/') {
			if seg == '' || seg == '.' {
				continue
			}
			if seg == '..' {
				z.close_entry()
				return error('zip path traversal denied: "${raw_name}"')
			}
			parts << seg
		}
		if parts.len == 0 {
			z.close_entry()
			continue
		}
		target := os.join_path(root, parts.join(os.path_separator))
		if z.is_dir()! {
			os.mkdir_all(target)!
		} else {
			os.mkdir_all(os.dir(target))!
			z.extract_entry_streaming(target)!
		}
		z.close_entry()
	}
}

// prepare_windows_build prepares the WebView2 SDK, compiles
// `webview_windows_shim.o` into the user-writable cache (and stages a
// writable `VMODULES` mirror if `~/.vmodules/vulpi` is read-only), and copies
// `WebView2Loader.dll` beside `output_bin`. Returns optional `VMODULES` override.
pub fn prepare_windows_build(project_dir string, output_bin string) !string {
	return prepare_windows_build_for_target(project_dir, output_bin, '')
}

// prepare_windows_build_for_target prepares the WebView2 SDK and selects the
// architecture-matching `WebView2Loader.dll` (`x64` or `arm64`) for `target`.
pub fn prepare_windows_build_for_target(project_dir string, output_bin string, target string) !string {
	$if !windows {
		return ''
	}
	vulpi_root := find_vulpi_module_root(project_dir)
	if vulpi_root == '' {
		return ''
	}
	arch := webview2_arch_folder_for_target(target)
	cache_dir := webview2_cache_dir()
	paths := ensure_windows_webview2_sdk_for_arch(cache_dir, vulpi_root, arch)!
	out_dir := os.dir(os.join_path(project_dir, output_bin))
	os.mkdir_all(out_dir)!
	loader_dest := os.join_path(out_dir, 'WebView2Loader.dll')
	os.cp(paths.loader_dll, loader_dest)!

	wv_dir := os.join_path(vulpi_root, 'webview')
	wv_shim_obj := os.join_path(wv_dir, 'webview_windows_shim.o')
	if os.is_file(wv_shim_obj) {
		return ''
	}
	shim_cpp := os.join_path(wv_dir, 'webview_windows_shim.cpp')
	if !os.is_file(shim_cpp) {
		return error('missing webview_windows_shim.cpp in ${wv_dir}')
	}
	os.mkdir_all(cache_dir)!
	if !os.is_file(paths.shim_object) {
		mut cmd := compile_windows_shim_command(shim_cpp, paths.include_dir, paths.shim_object)
		if os.find_abs_path_of_executable(cmd[0]) == none {
			if clangxx := os.find_abs_path_of_executable('clang++') {
				cmd[0] = clangxx
			}
		}
		res := os.exec(cmd)
		if res.exit_code != 0 {
			return error('C++ WebView2 shim compile failed: ${res.output.trim_space()}')
		}
	}
	// Try placing a copy into `wv_dir` if writable; otherwise expose via a
	// user-writable `VMODULES` overlay under `cache_dir`.
	os.cp(paths.shim_object, wv_shim_obj) or {
		overlay_root := os.join_path(resolve_vulpi_cache_dir(), 'vmodules')
		overlay_vulpi := os.join_path(overlay_root, 'vulpi')
		if !os.is_dir(overlay_vulpi) {
			os.mkdir_all(overlay_root)!
			os.cp_all(vulpi_root, overlay_vulpi, true)!
		}
		os.cp(paths.shim_object, os.join_path(overlay_vulpi, 'webview', 'webview_windows_shim.o'))!
		return overlay_root
	}
	return ''
}
