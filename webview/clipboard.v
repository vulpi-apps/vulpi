// Plain-text desktop clipboard access for trusted V host code.
module webview

// clipboard_max_bytes bounds clipboard text transferred by this API.
pub const clipboard_max_bytes = 16 * 1024 * 1024

// ClipboardText distinguishes missing text from an empty text value.
pub struct ClipboardText {
pub:
	// has_text is true when a text format was available.
	has_text bool
	// text is UTF-8 clipboard content.
	text string
}

fn validate_clipboard_text(text string) ! {
	if text.len > clipboard_max_bytes || text.contains('\x00') {
		return InvalidConfigError{
			message: 'webview: clipboard text is too large or contains NUL'
		}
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
