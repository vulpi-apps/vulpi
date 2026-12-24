// Desktop clipboard access for trusted V host code: plain text, HTML with
// plain-text fallback, images (PNG/RGBA with pre-decode dimension checks),
// and clear (`#279`).
module webview

import vulpi.plugins.clipboard as clip

// clipboard_max_bytes bounds clipboard text and HTML transferred by this API.
pub const clipboard_max_bytes = clip.max_text_bytes

// clipboard_max_image_bytes bounds clipboard image payloads (32 MiB).
pub const clipboard_max_image_bytes = clip.max_image_bytes

// clipboard_max_image_width bounds clipboard image width in pixels.
pub const clipboard_max_image_width = clip.max_image_width

// clipboard_max_image_height bounds clipboard image height in pixels.
pub const clipboard_max_image_height = clip.max_image_height

// clipboard_max_image_pixels bounds total clipboard image pixels.
pub const clipboard_max_image_pixels = clip.max_image_pixels

// ClipboardText distinguishes missing text from an empty text value.
pub struct ClipboardText {
pub:
	// has_text is true when a text format was available.
	has_text bool
	// text is UTF-8 clipboard content.
	text string
}

// ClipboardHtml distinguishes missing HTML from an empty HTML value.
pub struct ClipboardHtml {
pub:
	// has_html is true when an HTML format was available.
	has_html bool
	// html is UTF-8 HTML clipboard content.
	html string
}

// ClipboardImage holds clipboard image dimensions and PNG/RGBA payloads.
pub struct ClipboardImage {
pub:
	// has_image is true when a supported image format was available.
	has_image bool
	// width is the image width in pixels.
	width int
	// height is the image height in pixels.
	height int
	// png holds validated PNG-encoded image bytes.
	png []u8
	// rgba optionally holds raw RGBA8888 pixel bytes (`width * height * 4`).
	rgba []u8
}

fn validate_clipboard_text(text string) ! {
	if text.len > clipboard_max_bytes || text.contains('\x00') {
		return InvalidConfigError{
			message: 'webview: clipboard text is too large or contains NUL'
		}
	}
}

fn validate_clipboard_html(html string, alt_text string) ! {
	if html.len > clipboard_max_bytes || html.contains('\x00')
		|| alt_text.len > clipboard_max_bytes || alt_text.contains('\x00') {
		return InvalidConfigError{
			message: 'webview: clipboard HTML or fallback text is too large or contains NUL'
		}
	}
}

fn prepare_clipboard_image_png(img ClipboardImage) ![]u8 {
	if img.png.len > 0 {
		_, _ = clip.validate_png_header(img.png) or {
			return InvalidConfigError{
				message: 'webview: ${err.msg()}'
			}
		}
		return img.png
	}
	if img.rgba.len > 0 {
		return clip.encode_png_rgba(img.rgba, img.width, img.height) or {
			return InvalidConfigError{
				message: 'webview: ${err.msg()}'
			}
		}
	}
	return InvalidConfigError{
		message: 'webview: clipboard image requires png or rgba data'
	}
}

// read_clipboard_text reads the system clipboard on the main UI thread.
// It performs a single explicit read, never observes clipboard changes,
// and returns has_text=false if no supported text format is present.
pub fn read_clipboard_text() !ClipboardText {
	$if linux || darwin || windows || android || ios {
		return native_clipboard_read()
	} $else {
		return UnsupportedError{
			message: 'webview: native clipboard is unsupported on this platform'
		}
	}
}

// write_clipboard_text replaces the clipboard with UTF-8 plain text.
// Call on the main UI thread. An empty string is a valid text value.
pub fn write_clipboard_text(text string) ! {
	validate_clipboard_text(text)!
	$if linux || darwin || windows || android || ios {
		native_clipboard_write(text)!
	} $else {
		return UnsupportedError{
			message: 'webview: native clipboard is unsupported on this platform'
		}
	}
}

// read_clipboard_html reads UTF-8 HTML from the system clipboard on the main UI thread.
pub fn read_clipboard_html() !ClipboardHtml {
	$if linux || darwin || windows || android || ios {
		return native_clipboard_read_html()
	} $else {
		return UnsupportedError{
			message: 'webview: native HTML clipboard is unsupported on this platform'
		}
	}
}

// write_clipboard_html writes HTML together with a plain-text fallback (`alt_text`)
// to the system clipboard on the main UI thread.
pub fn write_clipboard_html(html string, alt_text string) ! {
	validate_clipboard_html(html, alt_text)!
	$if linux || darwin || windows || android || ios {
		native_clipboard_write_html(html, alt_text)!
	} $else {
		return UnsupportedError{
			message: 'webview: native HTML clipboard is unsupported on this platform'
		}
	}
}

// read_clipboard_image reads a validated PNG image from the system clipboard on
// the main UI thread, refusing oversized images before decoding.
pub fn read_clipboard_image() !ClipboardImage {
	$if linux || darwin || windows || android || ios {
		return native_clipboard_read_image()
	} $else {
		return UnsupportedError{
			message: 'webview: native image clipboard is unsupported on this platform'
		}
	}
}

// write_clipboard_image writes a validated PNG or RGBA image to the system
// clipboard on the main UI thread, refusing oversized images before decoding.
pub fn write_clipboard_image(img ClipboardImage) ! {
	png := prepare_clipboard_image_png(img)!
	$if linux || darwin || windows || android || ios {
		native_clipboard_write_image_png(png)!
	} $else {
		return UnsupportedError{
			message: 'webview: native image clipboard is unsupported on this platform'
		}
	}
}

// clear_clipboard empties the system clipboard on the main UI thread.
pub fn clear_clipboard() ! {
	$if linux || darwin || windows || android || ios {
		native_clipboard_clear()!
	} $else {
		return UnsupportedError{
			message: 'webview: native clipboard clear is unsupported on this platform'
		}
	}
}

// NativeClipboardBackend adapts `vulpi.webview` native clipboard calls to
// `vulpi.plugins.clipboard.ClipboardBackend`.
pub struct NativeClipboardBackend {}

// new_native_clipboard_backend returns a `ClipboardBackend` backed by native OS clipboard APIs.
pub fn new_native_clipboard_backend() NativeClipboardBackend {
	return NativeClipboardBackend{}
}

// read_text reads plain text from the native OS clipboard.
pub fn (mut _b NativeClipboardBackend) read_text() !clip.ClipboardText {
	got := read_clipboard_text()!
	return clip.ClipboardText{
		has_text: got.has_text
		text:     got.text
	}
}

// write_text writes plain text to the native OS clipboard.
pub fn (mut _b NativeClipboardBackend) write_text(text string) ! {
	write_clipboard_text(text)!
}

// read_html reads HTML content from the native OS clipboard.
pub fn (mut _b NativeClipboardBackend) read_html() !clip.ClipboardHtml {
	got := read_clipboard_html()!
	return clip.ClipboardHtml{
		has_html: got.has_html
		html:     got.html
	}
}

// write_html writes HTML with plain-text fallback to the native OS clipboard.
pub fn (mut _b NativeClipboardBackend) write_html(html string, alt_text string) ! {
	write_clipboard_html(html, alt_text)!
}

// read_image reads a validated PNG image from the native OS clipboard.
pub fn (mut _b NativeClipboardBackend) read_image() !clip.ClipboardImage {
	got := read_clipboard_image()!
	return clip.ClipboardImage{
		has_image: got.has_image
		width:     got.width
		height:    got.height
		png:       got.png
		rgba:      got.rgba
	}
}

// write_image writes a validated PNG or RGBA image to the native OS clipboard.
pub fn (mut _b NativeClipboardBackend) write_image(img clip.ClipboardImage) ! {
	write_clipboard_image(ClipboardImage{
		has_image: img.has_image
		width:     img.width
		height:    img.height
		png:       img.png
		rgba:      img.rgba
	})!
}

// clear clears all contents from the native OS clipboard.
pub fn (mut _b NativeClipboardBackend) clear() ! {
	clear_clipboard()!
}
