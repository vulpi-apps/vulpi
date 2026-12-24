module webview

$if linux {
	#pkgconfig gtk+-3.0
	#include "@VMODROOT/clipboard_native.h"
} $else $if darwin {
	#flag darwin -framework Cocoa
	#include "@VMODROOT/clipboard_native.h"
} $else $if windows {
	#flag windows -luser32
	#include "@VMODROOT/clipboard_native.h"
} $else $if android {
	#include "@VMODROOT/clipboard_android.h"
} $else $if ios {
	#flag ios -framework UIKit -framework Foundation
	#include "@VMODROOT/clipboard_ios.h"
}

$if linux || darwin || windows || android || ios {
	fn C.vulpi_clipboard_read(limit int, status &i32) &char
	fn C.vulpi_clipboard_write(text &char) int
	fn C.vulpi_clipboard_free(text &char)

	fn native_clipboard_read() !ClipboardText {
		mut status := i32(-1)
		unsafe {
			text := C.vulpi_clipboard_read(clipboard_max_bytes, &status)
			if text != nil {
				defer { C.vulpi_clipboard_free(text) }
				return ClipboardText{
					has_text: true
					text:     text.vstring().clone()
				}
			}
		}
		if status == 0 {
			return ClipboardText{}
		}
		return BackendError{
			message: 'webview: native clipboard read failed or exceeded size limit'
		}
	}

	fn native_clipboard_write(text string) ! {
		if C.vulpi_clipboard_write(text.str) != 1 {
			return BackendError{
				message: 'webview: native clipboard write failed'
			}
		}
	}
}
