module webview

$if linux {
	#pkgconfig gtk+-3.0
	#include "@VMODROOT/file_drop_native.h"
} $else $if darwin {
	#flag darwin -framework Cocoa
	#include "@VMODROOT/file_drop_native.h"
} $else $if windows {
	#flag windows -luser32 -lshell32
	#include "@VMODROOT/file_drop_native.h"
}

$if linux || darwin || windows {
	fn C.vulpi_drop_open(title &char) voidptr
	fn C.vulpi_drop_take(handle voidptr) &char
	fn C.vulpi_drop_overflow_count(handle voidptr) i32
	fn C.vulpi_drop_free(path &char)
	fn C.vulpi_drop_close(handle voidptr)
	fn C.vulpi_dragged_file_paths(out_count &i32) &&char
	fn C.vulpi_dragged_file_paths_free(paths &&char, count i32)

	fn native_file_drop_open(title string) !FileDropZone {
		handle := C.vulpi_drop_open(title.str)
		if handle == unsafe { nil } {
			return error('file drop: native panel unavailable')
		}
		return FileDropZone{
			handle: handle
		}
	}

	fn native_file_drop_take(handle voidptr) FileDrop {
		unsafe {
			path := C.vulpi_drop_take(handle)
			if path == nil {
				return FileDrop{}
			}
			defer { C.vulpi_drop_free(path) }
			return FileDrop{
				found: true
				path:  path.vstring().clone()
			}
		}
	}

	fn native_file_drop_overflow_count(handle voidptr) int {
		return int(C.vulpi_drop_overflow_count(handle))
	}

	fn native_file_drop_close(handle voidptr) {
		C.vulpi_drop_close(handle)
	}

	fn native_dragged_file_paths() []string {
		unsafe {
			mut count := i32(0)
			list := C.vulpi_dragged_file_paths(&count)
			if list == nil || count <= 0 {
				return []string{}
			}
			defer {
				C.vulpi_dragged_file_paths_free(list, count)
			}
			mut out := []string{cap: int(count)}
			for i in 0 .. int(count) {
				item := list[i]
				if item != nil {
					s := item.vstring().clone()
					if s != '' {
						out << s
					}
				}
			}
			return out
		}
	}
}
