module webview

fn test_clipboard_accepts_empty_and_unicode_text() {
	validate_clipboard_text('')!
	validate_clipboard_text('Vulpi 🦊\n你好')!
}

fn test_clipboard_rejects_nul() {
	validate_clipboard_text('a\x00b') or {
		assert err is InvalidConfigError
		return
	}
	assert false
}

fn test_clipboard_rejects_oversized_text() {
	validate_clipboard_text('a'.repeat(clipboard_max_bytes + 1)) or {
		assert err is InvalidConfigError
		return
	}
	assert false
}

fn test_clipboard_missing_text_is_distinct_from_empty() {
	assert !ClipboardText{}.has_text
	assert ClipboardText{ has_text: true }.has_text
	assert !ClipboardHtml{}.has_html
	assert ClipboardHtml{ has_html: true }.has_html
	assert !ClipboardImage{}.has_image
}

fn test_clipboard_html_and_image_validation() {
	validate_clipboard_html('<b>hi</b>', 'hi')!
	validate_clipboard_html('<b>\x00</b>', 'hi') or {
		assert err is InvalidConfigError
		return
	}
	assert false
}

fn test_clipboard_prepare_image_refuses_oversized_before_decoding() {
	mut huge := []u8{len: 24}
	sig := [u8(0x89), 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]
	for i in 0 .. 8 {
		huge[i] = sig[i]
	}
	huge[11] = 13
	huge[12] = `I`
	huge[13] = `H`
	huge[14] = `D`
	huge[15] = `R`
	// 16384 x 16384
	huge[18] = 0x40
	huge[22] = 0x40
	mut rejected := false
	_ = prepare_clipboard_image_png(ClipboardImage{ png: huge }) or {
		rejected = err is InvalidConfigError
		[]u8{}
	}
	assert rejected

	// Valid 1x1 RGBA encodes cleanly into PNG.
	png := prepare_clipboard_image_png(ClipboardImage{
		width:  1
		height: 1
		rgba:   [u8(255), 0, 0, 255]
	})!
	assert png.len > 24
}
