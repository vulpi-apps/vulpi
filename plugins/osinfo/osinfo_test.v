module osinfo

import os

// test_info_matches_host covers info() against the standard library.
fn test_info_matches_host() {
	got := info()
	$if linux {
		assert got.os_name == 'linux'
		assert is_linux()
		assert !is_macos()
		assert !is_windows()
		assert got.total_memory_bytes > 0
	}
	assert got.os_name == os_name()
	assert got.arch == arch()
	assert got.arch != ''
	assert got.home_dir == os.home_dir()
	assert got.temp_dir == os.temp_dir()
	assert got.cpu_cores >= 1
	assert got.config_dir != ''
	assert got.data_dir != ''
	assert got.cache_dir != ''
}

// test_parse_linux_meminfo verifies `/proc/meminfo` parsing.
fn test_parse_linux_meminfo() {
	sample := 'MemTotal:       16384000 kB\nMemFree:         2048000 kB\nMemAvailable:    8192000 kB\n'
	stats := parse_linux_meminfo(sample)
	assert stats.total_bytes == u64(16384000) * 1024
	assert stats.available_bytes == u64(8192000) * 1024
}

// test_standard_dirs_cross_platform verifies Linux XDG, macOS, and Win32 directory resolvers.
fn test_standard_dirs_cross_platform() {
	empty_env := fn (_name string) string {
		return ''
	}
	linux_default := standard_dirs_for('linux', '/home/alice', '/tmp', empty_env)
	assert linux_default.config_dir == '/home/alice/.config'
	assert linux_default.data_dir == '/home/alice/.local/share'
	assert linux_default.cache_dir == '/home/alice/.cache'
	assert linux_default.state_dir == '/home/alice/.local/state'

	xdg_env := fn (name string) string {
		return match name {
			'XDG_CONFIG_HOME' { '/custom/cfg' }
			'XDG_DATA_HOME' { '/custom/data' }
			'XDG_CACHE_HOME' { '/custom/cache' }
			'XDG_STATE_HOME' { '/custom/state' }
			else { '' }
		}
	}
	linux_xdg := standard_dirs_for('linux', '/home/alice', '/tmp', xdg_env)
	assert linux_xdg.config_dir == '/custom/cfg'
	assert linux_xdg.data_dir == '/custom/data'
	assert linux_xdg.cache_dir == '/custom/cache'
	assert linux_xdg.state_dir == '/custom/state'

	mac := standard_dirs_for('macos', '/Users/alice', '/tmp', empty_env)
	assert mac.config_dir == '/Users/alice/Library/Application Support'
	assert mac.data_dir == '/Users/alice/Library/Application Support'
	assert mac.cache_dir == '/Users/alice/Library/Caches'

	win_default := standard_dirs_for('windows', 'C:\\Users\\Alice', 'C:\\Temp', empty_env)
	assert win_default.config_dir == 'C:\\Users\\Alice\\AppData\\Roaming'
	assert win_default.cache_dir == 'C:\\Users\\Alice\\AppData\\Local'

	win_env := fn (name string) string {
		return match name {
			'APPDATA' { 'D:\\Roaming' }
			'LOCALAPPDATA' { 'D:\\Local' }
			else { '' }
		}
	}
	win_custom := standard_dirs_for('windows', 'C:\\Users\\Alice', 'C:\\Temp', win_env)
	assert win_custom.data_dir == 'D:\\Roaming'
	assert win_custom.cache_dir == 'D:\\Local'

	android_dirs := standard_dirs_for('android', '/data/user/0/dev.vulpi.app', '/data/user/0/dev.vulpi.app/cache', empty_env)
	assert android_dirs.data_dir == '/data/user/0/dev.vulpi.app/files'
	assert android_dirs.config_dir == '/data/user/0/dev.vulpi.app/files/config'
	assert android_dirs.cache_dir == '/data/user/0/dev.vulpi.app/cache'

	ios_dirs := standard_dirs_for('ios', '/var/mobile/Containers/Data/Application/UUID', '/tmp', empty_env)
	assert ios_dirs.data_dir == '/var/mobile/Containers/Data/Application/UUID/Library/Application Support'
	assert ios_dirs.cache_dir == '/var/mobile/Containers/Data/Application/UUID/Library/Caches'
}

// test_env covers environment lookup for set and unset variables.
fn test_env() {
	os.setenv('VULPI_OSINFO_TEST', 'present', true)
	assert env('VULPI_OSINFO_TEST') == 'present'
	assert env('VULPI_OSINFO_TEST_UNSET_9F3A') == ''
}

// test_gdk_backend_detection covers X11/Wayland/macOS/Windows display backend reporting.
fn test_gdk_backend_detection() {
	wl_env := fn (name string) string {
		return match name {
			'WAYLAND_DISPLAY' { 'wayland-0' }
			'XDG_SESSION_TYPE' { 'wayland' }
			else { '' }
		}
	}
	x11_env := fn (name string) string {
		return match name {
			'DISPLAY' { ':0' }
			'GDK_BACKEND' { 'x11' }
			'WAYLAND_DISPLAY' { 'wayland-0' }
			else { '' }
		}
	}
	assert gdk_backend_for('linux', wl_env) == 'wayland'
	assert gdk_backend_for('linux', x11_env) == 'x11'
	assert gdk_backend_for('macos', wl_env) == 'macos'
	assert gdk_backend_for('windows', wl_env) == 'windows'
	assert gdk_backend_for('android', wl_env) == 'android'
	assert gdk_backend_for('ios', wl_env) == 'ios'
	assert gdk_backend() != ''
}
