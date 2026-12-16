// Module vulpi.plugins.osinfo provides host operating system,
// hardware resource, and standard directory information for Vulpi
// plugins. Naming: this directory is `vulpi/plugins/osinfo/`, so
// following the sibling rule (`vulpi/plugins` is `vulpi.plugins`), the
// manifest name and import path are `vulpi.plugins.osinfo`; the V
// module declaration is the last segment, `osinfo`.
module osinfo

import os

$if !windows {
	fn C.sysconf(name i32) i64
}

$if windows {
	@[typedef]
	struct C.SYSTEM_INFO {
		dwOemId                     u32
		dwPageSize                  u32
		lpMinimumApplicationAddress voidptr
		lpMaximumApplicationAddress voidptr
		dwActiveProcessorMask       uint
		dwNumberOfProcessors        u32
		dwProcessorType             u32
		dwAllocationGranularity     u32
		wProcessorLevel             u16
		wProcessorRevision          u16
	}

	@[typedef]
	struct C.MEMORYSTATUS {
		dwLength        u32
		dwMemoryLoad    u32
		dwTotalPhys     uint
		dwAvailPhys     uint
		dwTotalPageFile uint
		dwAvailPageFile uint
		dwTotalVirtual  uint
		dwAvailVirtual  uint
	}

	fn C.GetSystemInfo(&C.SYSTEM_INFO)
	fn C.GlobalMemoryStatus(&C.MEMORYSTATUS)
}

// EnvLookupFn resolves an environment variable value for testing or host lookup.
pub type EnvLookupFn = fn (name string) string

// StandardDirs holds OS-conventional user directories resolved via
// XDG Base Directory (Linux), Application Support/Caches (macOS),
// or AppData Roaming/Local (Windows).
pub struct StandardDirs {
pub:
	// home_dir is the user home directory.
	home_dir string
	// temp_dir is the OS temporary directory.
	temp_dir string
	// config_dir is the user configuration directory.
	config_dir string
	// data_dir is the user persistent application data directory.
	data_dir string
	// cache_dir is the user non-essential cache directory.
	cache_dir string
	// state_dir is the user application state directory.
	state_dir string
}

// MemoryStats holds physical host memory statistics in bytes.
pub struct MemoryStats {
pub:
	// total_bytes is total installed physical memory in bytes.
	total_bytes u64
	// available_bytes is currently available physical memory in bytes.
	available_bytes u64
}

// Info describes the host the current process is running on.
pub struct Info {
pub:
	// os_name is the compile-time operating system: `linux`, `macos`,
	// `windows`, `android`, `ios`, or `unknown` for any other target.
	os_name string
	// arch is the compile-time CPU architecture: `amd64`, `arm64`,
	// `x86`, `arm`, or `unknown` for any other target.
	arch string
	// hostname is the host name reported by the operating system, or
	// an empty string when the operating system does not report one.
	hostname string
	// home_dir is the current user's home directory.
	home_dir string
	// temp_dir is the directory for temporary files.
	temp_dir string
	// cpu_cores is the number of online logical CPU cores.
	cpu_cores int
	// total_memory_bytes is total physical RAM in bytes.
	total_memory_bytes u64
	// available_memory_bytes is available physical RAM in bytes.
	available_memory_bytes u64
	// config_dir is the OS-standard user configuration directory.
	config_dir string
	// data_dir is the OS-standard user data directory.
	data_dir string
	// cache_dir is the user cache directory.
	cache_dir string
	// os_version is the host OS release/version string (populated on mobile).
	os_version string
	// device_model is the hardware model string (populated on mobile).
	device_model string
	// manufacturer is the hardware manufacturer (populated on mobile).
	manufacturer string
}

// info returns the Info for the current host and process.
pub fn info() Info {
	mem := memory_stats()
	dirs := standard_dirs()
	os_ver, model, mfr := device_metadata()
	return Info{
		os_name:                os_name()
		arch:                   arch()
		hostname:               os.hostname() or { '' }
		home_dir:               dirs.home_dir
		temp_dir:               dirs.temp_dir
		cpu_cores:              cpu_cores()
		total_memory_bytes:     mem.total_bytes
		available_memory_bytes: mem.available_bytes
		config_dir:             dirs.config_dir
		data_dir:               dirs.data_dir
		cache_dir:              dirs.cache_dir
		os_version:             os_ver
		device_model:           model
		manufacturer:           mfr
	}
}

fn cbuf_to_string(buf []u8) string {
	for idx, b in buf {
		if b == 0 {
			return buf[..idx].bytestr()
		}
	}
	return buf.bytestr()
}

fn device_metadata() (string, string, string) {
	$if android {
		mut ver := []u8{len: 128}
		mut mod := []u8{len: 128}
		mut mfr := []u8{len: 128}
		unsafe {
			C.vulpi_osinfo_android_props(&ver[0], 128, &mod[0], 128, &mfr[0], 128)
		}
		return cbuf_to_string(ver), cbuf_to_string(mod), cbuf_to_string(mfr)
	} $else $if ios {
		mut ver := []u8{len: 128}
		mut mod := []u8{len: 128}
		mut mfr := []u8{len: 128}
		unsafe {
			C.vulpi_osinfo_ios_props(&ver[0], 128, &mod[0], 128, &mfr[0], 128)
		}
		return cbuf_to_string(ver), cbuf_to_string(mod), cbuf_to_string(mfr)
	} $else {
		return '', '', ''
	}
}

// os_name returns the operating system selected at compile time via
// `$if linux`, `$if macos`, `$if windows`, `$if android`, or `$if ios`.
pub fn os_name() string {
	$if linux {
		return 'linux'
	} $else $if macos {
		return 'macos'
	} $else $if windows {
		return 'windows'
	} $else $if android {
		return 'android'
	} $else $if ios {
		return 'ios'
	} $else {
		return 'unknown'
	}
}

// arch returns the CPU architecture selected at compile time via
// `$if amd64`, `$if arm64`, `$if i386`, or `$if arm32`.
pub fn arch() string {
	$if amd64 {
		return 'amd64'
	} $else $if arm64 {
		return 'arm64'
	} $else $if i386 {
		return 'x86'
	} $else $if arm32 {
		return 'arm'
	} $else {
		return 'unknown'
	}
}

// cpu_cores returns the number of online logical CPU cores (>= 1).
pub fn cpu_cores() int {
	$if windows {
		sinfo := C.SYSTEM_INFO{}
		C.GetSystemInfo(&sinfo)
		mut nr := int(sinfo.dwNumberOfProcessors)
		if nr <= 0 {
			nr = os.getenv('NUMBER_OF_PROCESSORS').int()
		}
		return if nr > 0 { nr } else { 1 }
	} $else $if linux || macos || android || ios {
		cores := int(C.sysconf(C._SC_NPROCESSORS_ONLN))
		return if cores > 0 { cores } else { 1 }
	} $else {
		return 1
	}
}

// parse_linux_meminfo parses `/proc/meminfo` text into `MemoryStats`.
pub fn parse_linux_meminfo(content string) MemoryStats {
	mut total := u64(0)
	mut avail := u64(0)
	mut mem_free := u64(0)
	for raw_line in content.split_into_lines() {
		line := raw_line.trim_space()
		if line.starts_with('MemTotal:') {
			total = parse_meminfo_kb_line(line) * 1024
		} else if line.starts_with('MemAvailable:') {
			avail = parse_meminfo_kb_line(line) * 1024
		} else if line.starts_with('MemFree:') {
			mem_free = parse_meminfo_kb_line(line) * 1024
		}
	}
	if avail == 0 {
		avail = mem_free
	}
	return MemoryStats{
		total_bytes:     total
		available_bytes: avail
	}
}

// parse_meminfo_kb_line extracts the integer KiB value from a `/proc/meminfo` line.
fn parse_meminfo_kb_line(line string) u64 {
	colon := line.index(':') or { return 0 }
	rest := line[colon + 1..].trim_space()
	fields := rest.split(' ')
	for field in fields {
		trimmed := field.trim_space()
		if trimmed != '' {
			return trimmed.u64()
		}
	}
	return 0
}

// memory_stats queries host physical memory statistics using OS-safe APIs.
pub fn memory_stats() MemoryStats {
	$if linux || android {
		if content := os.read_file('/proc/meminfo') {
			parsed := parse_linux_meminfo(content)
			if parsed.total_bytes > 0 {
				return parsed
			}
		}
		page_size := C.sysconf(C._SC_PAGESIZE)
		phys_pages := C.sysconf(C._SC_PHYS_PAGES)
		avail_pages := C.sysconf(C._SC_AVPHYS_PAGES)
		total := if page_size > 0 && phys_pages > 0 {
			u64(page_size) * u64(phys_pages)
		} else {
			u64(0)
		}
		avail := if page_size > 0 && avail_pages > 0 {
			u64(page_size) * u64(avail_pages)
		} else {
			u64(0)
		}
		return MemoryStats{
			total_bytes:     total
			available_bytes: avail
		}
	} $else $if windows {
		mut ms := C.MEMORYSTATUS{}
		ms.dwLength = u32(sizeof(ms))
		C.GlobalMemoryStatus(&ms)
		return MemoryStats{
			total_bytes:     u64(ms.dwTotalPhys)
			available_bytes: u64(ms.dwAvailPhys)
		}
	} $else $if ios {
		mut total := u64(0)
		mut avail := u64(0)
		unsafe {
			C.vulpi_osinfo_ios_memory(&total, &avail)
		}
		if total > 0 {
			return MemoryStats{
				total_bytes:     total
				available_bytes: avail
			}
		}
		page_size := C.sysconf(C._SC_PAGESIZE)
		phys_pages := C.sysconf(C._SC_PHYS_PAGES)
		fallback_total := if page_size > 0 && phys_pages > 0 {
			u64(page_size) * u64(phys_pages)
		} else {
			u64(0)
		}
		return MemoryStats{
			total_bytes:     fallback_total
			available_bytes: 0
		}
	} $else $if macos {
		page_size := C.sysconf(C._SC_PAGESIZE)
		phys_pages := C.sysconf(C._SC_PHYS_PAGES)
		total := if page_size > 0 && phys_pages > 0 {
			u64(page_size) * u64(phys_pages)
		} else {
			u64(0)
		}
		return MemoryStats{
			total_bytes:     total
			available_bytes: 0
		}
	} $else {
		return MemoryStats{}
	}
}

// standard_dirs resolves OS-standard user directories for the current host.
pub fn standard_dirs() StandardDirs {
	$if android {
		mut files_buf := []u8{len: 512}
		mut cache_buf := []u8{len: 512}
		if unsafe { C.vulpi_osinfo_android_dirs(&files_buf[0], 512, &cache_buf[0], 512) } != 0 {
			files_dir := cbuf_to_string(files_buf)
			cache_dir := cbuf_to_string(cache_buf)
			base := os.dir(files_dir)
			return StandardDirs{
				home_dir:   if base != '' { base } else { files_dir }
				temp_dir:   if cache_dir != '' { cache_dir } else { os.temp_dir() }
				config_dir: join_unix_or_os(files_dir, 'config')
				data_dir:   files_dir
				cache_dir:  cache_dir
				state_dir:  join_unix_or_os(files_dir, 'state')
			}
		}
	} $else $if ios {
		mut app_buf := []u8{len: 512}
		mut cache_buf := []u8{len: 512}
		mut tmp_buf := []u8{len: 512}
		unsafe {
			C.vulpi_osinfo_ios_dirs(&app_buf[0], 512, &cache_buf[0], 512, &tmp_buf[0],
				512)
		}
		app_dir := cbuf_to_string(app_buf)
		cache_dir := cbuf_to_string(cache_buf)
		tmp_dir := cbuf_to_string(tmp_buf)
		if app_dir != '' || cache_dir != '' {
			home := os.home_dir()
			return StandardDirs{
				home_dir:   home
				temp_dir:   if tmp_dir != '' { tmp_dir } else { os.temp_dir() }
				config_dir: app_dir
				data_dir:   app_dir
				cache_dir:  cache_dir
				state_dir:  app_dir
			}
		}
	}
	return standard_dirs_for(os_name(), os.home_dir(), os.temp_dir(), env)
}

// standard_dirs_for resolves OS-standard directories for `os_kind` (`linux`,
// `macos`, `windows`, `android`, `ios`) given `home`, `temp`, and environment lookup `env_fn`.
pub fn standard_dirs_for(os_kind string, home string, temp string, env_fn EnvLookupFn) StandardDirs {
	match os_kind {
		'linux' {
			xdg_cfg := env_fn('XDG_CONFIG_HOME').trim_space()
			xdg_data := env_fn('XDG_DATA_HOME').trim_space()
			xdg_cache := env_fn('XDG_CACHE_HOME').trim_space()
			xdg_state := env_fn('XDG_STATE_HOME').trim_space()
			return StandardDirs{
				home_dir:   home
				temp_dir:   temp
				config_dir: if xdg_cfg != '' { xdg_cfg } else { join_unix_or_os(home, '.config') }
				data_dir:   if xdg_data != '' {
					xdg_data
				} else {
					join_unix_or_os(home, '.local/share')
				}
				cache_dir:  if xdg_cache != '' {
					xdg_cache
				} else {
					join_unix_or_os(home, '.cache')
				}
				state_dir:  if xdg_state != '' {
					xdg_state
				} else {
					join_unix_or_os(home, '.local/state')
				}
			}
		}
		'macos', 'ios' {
			app_support := join_unix_or_os(home, 'Library/Application Support')
			caches := join_unix_or_os(home, 'Library/Caches')
			return StandardDirs{
				home_dir:   home
				temp_dir:   temp
				config_dir: app_support
				data_dir:   app_support
				cache_dir:  caches
				state_dir:  app_support
			}
		}
		'android' {
			files_dir := join_unix_or_os(home, 'files')
			cache_dir := if temp != '' { temp } else { join_unix_or_os(home, 'cache') }
			return StandardDirs{
				home_dir:   home
				temp_dir:   temp
				config_dir: join_unix_or_os(files_dir, 'config')
				data_dir:   files_dir
				cache_dir:  cache_dir
				state_dir:  join_unix_or_os(files_dir, 'state')
			}
		}
		'windows' {
			appdata := env_fn('APPDATA').trim_space()
			local_appdata := env_fn('LOCALAPPDATA').trim_space()
			roaming := if appdata != '' { appdata } else { join_win_path(home, 'AppData\\Roaming') }
			local := if local_appdata != '' {
				local_appdata
			} else {
				join_win_path(home, 'AppData\\Local')
			}
			return StandardDirs{
				home_dir:   home
				temp_dir:   temp
				config_dir: roaming
				data_dir:   roaming
				cache_dir:  local
				state_dir:  local
			}
		}
		else {
			return StandardDirs{
				home_dir:   home
				temp_dir:   temp
				config_dir: home
				data_dir:   home
				cache_dir:  temp
				state_dir:  home
			}
		}
	}
}

// join_unix_or_os joins a POSIX-style subpath cleanly across hosts.
fn join_unix_or_os(base string, sub string) string {
	trimmed := base.trim_right('/')
	if trimmed == '' {
		return sub
	}
	return '${trimmed}/${sub}'
}

// join_win_path joins a Windows subpath cleanly across hosts.
fn join_win_path(base string, sub string) string {
	trimmed := base.trim_right('\\/')
	if trimmed == '' {
		return sub
	}
	return '${trimmed}\\${sub}'
}

// is_linux reports whether the binary was compiled for Linux.
pub fn is_linux() bool {
	return os_name() == 'linux'
}

// is_macos reports whether the binary was compiled for macOS.
pub fn is_macos() bool {
	return os_name() == 'macos'
}

// is_windows reports whether the binary was compiled for Windows.
pub fn is_windows() bool {
	return os_name() == 'windows'
}

// is_android reports whether the binary was compiled for Android.
pub fn is_android() bool {
	return os_name() == 'android'
}

// is_ios reports whether the binary was compiled for iOS.
pub fn is_ios() bool {
	return os_name() == 'ios'
}

// env returns the value of the environment variable `name`, or an
// empty string when the variable is not set.
pub fn env(name string) string {
	return os.getenv(name)
}

// gdk_backend reports the active desktop display backend: `'wayland'` or `'x11'`
// on Linux, `'macos'` on macOS, and `'windows'` on Windows.
pub fn gdk_backend() string {
	return gdk_backend_for(os_name(), env)
}

// gdk_backend_for resolves the display backend (`'wayland'`, `'x11'`,
// `'macos'`, `'windows'`, or `'unknown'`) for `os_kind` using `env_fn`.
pub fn gdk_backend_for(os_kind string, env_fn EnvLookupFn) string {
	match os_kind {
		'linux' {
			gdk := env_fn('GDK_BACKEND').trim_space().to_lower()
			st := env_fn('XDG_SESSION_TYPE').trim_space().to_lower()
			wayland := env_fn('WAYLAND_DISPLAY').trim_space()
			display := env_fn('DISPLAY').trim_space()
			if gdk == 'x11' && display != '' {
				return 'x11'
			}
			if gdk == 'wayland' && wayland != '' {
				return 'wayland'
			}
			if wayland != '' {
				return 'wayland'
			}
			if display != '' {
				return 'x11'
			}
			if st == 'wayland' {
				return 'wayland'
			}
			return 'x11'
		}
		'macos' {
			return 'macos'
		}
		'windows' {
			return 'windows'
		}
		'android' {
			return 'android'
		}
		'ios' {
			return 'ios'
		}
		else {
			return 'unknown'
		}
	}
}
