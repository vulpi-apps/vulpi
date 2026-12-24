module webview

$if darwin {
	#flag darwin -framework Cocoa
	#include "@VMODROOT/open_file_darwin.h"

	fn C.vulpi_open_file_inbox_open() voidptr
	fn C.vulpi_open_file_inbox_take(handle voidptr) &char
	fn C.vulpi_open_file_inbox_free(value &char)
	fn C.vulpi_open_file_inbox_close(handle voidptr)

	fn native_open_file_inbox() !OpenFileInbox {
		handle := C.vulpi_open_file_inbox_open()
		if handle == unsafe { nil } {
			return error('open file: native macOS kAEOpenDocuments receiver could not be installed')
		}
		return OpenFileInbox{
			handle: handle
		}
	}

	fn native_open_file_inbox_take(handle voidptr) ?string {
		unsafe {
			value := C.vulpi_open_file_inbox_take(handle)
			if value == nil {
				return none
			}
			defer { C.vulpi_open_file_inbox_free(value) }
			return value.vstring().clone()
		}
	}

	fn native_open_file_inbox_close(handle voidptr) {
		C.vulpi_open_file_inbox_close(handle)
	}
}
