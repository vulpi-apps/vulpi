module webview

import vulpi.plugins.clipboard as clip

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
	fn C.vulpi_clipboard_free_bytes(buf &u8)
	fn C.vulpi_clipboard_clear() int
	fn C.vulpi_clipboard_read_html(limit int, status &i32) &char
	fn C.vulpi_clipboard_write_html(html &char, alt_text &char) int
	fn C.vulpi_clipboard_read_image(max_bytes int, max_w int, max_h int, max_pixels u64, out_len &i32, out_w &i32, out_h &i32, status &i32) &u8
	fn C.vulpi_clipboard_write_image_png(png &u8, png_len int, max_bytes int, max_w int, max_h int, max_pixels u64) int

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

	fn native_clipboard_clear() ! {
		if C.vulpi_clipboard_clear() != 1 {
			return BackendError{
				message: 'webview: native clipboard clear failed'
			}
		}
	}

	fn native_clipboard_read_html() !ClipboardHtml {
		mut status := i32(-1)
		unsafe {
			raw := C.vulpi_clipboard_read_html(clipboard_max_bytes, &status)
			if raw != nil {
				defer { C.vulpi_clipboard_free(raw) }
				s := raw.vstring().clone()
				$if windows {
					return ClipboardHtml{
						has_html: true
						html:     clip.parse_cf_html(s)
					}
				} $else {
					return ClipboardHtml{
						has_html: true
						html:     s
					}
				}
			}
		}
		if status == 0 {
			return ClipboardHtml{}
		}
		return BackendError{
			message: 'webview: native clipboard HTML read failed or exceeded size limit'
		}
	}

	fn native_clipboard_write_html(html string, alt_text string) ! {
		wire_html := $if windows {
			clip.format_cf_html(html)
		} $else {
			html
		}
		if C.vulpi_clipboard_write_html(wire_html.str, alt_text.str) != 1 {
			return BackendError{
				message: 'webview: native clipboard HTML write failed'
			}
		}
	}

	fn native_clipboard_read_image() !ClipboardImage {
		mut out_len := i32(0)
		mut out_w := i32(0)
		mut out_h := i32(0)
		mut status := i32(-1)
		unsafe {
			ptr := C.vulpi_clipboard_read_image(clipboard_max_image_bytes,
				clipboard_max_image_width, clipboard_max_image_height,
				clipboard_max_image_pixels, &out_len, &out_w, &out_h, &status)
			if ptr != nil && out_len > 0 {
				defer { C.vulpi_clipboard_free_bytes(ptr) }
				mut png := []u8{len: int(out_len)}
				vmemcpy(png.data, ptr, int(out_len))
				return ClipboardImage{
					has_image: true
					width:     int(out_w)
					height:    int(out_h)
					png:       png
				}
			}
		}
		if status == 0 {
			return ClipboardImage{}
		}
		return BackendError{
			message: 'webview: native clipboard image read failed or image exceeded bounds'
		}
	}

	fn native_clipboard_write_image_png(png []u8) ! {
		if png.len == 0 {
			return InvalidConfigError{
				message: 'webview: clipboard PNG payload is empty'
			}
		}
		if C.vulpi_clipboard_write_image_png(png.data, png.len, clipboard_max_image_bytes,
			clipboard_max_image_width, clipboard_max_image_height,
			clipboard_max_image_pixels) != 1 {
			return BackendError{
				message: 'webview: native clipboard image write failed'
			}
		}
	}
}
