module clipboard

import encoding.binary

fn make_fake_png_header(w u32, h u32) []u8 {
	mut buf := []u8{len: 24}
	sig := [u8(0x89), 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]
	for i in 0 .. 8 {
		buf[i] = sig[i]
	}
	binary.big_endian_put_u32(mut buf[8..12], u32(13))
	buf[12] = `I`
	buf[13] = `H`
	buf[14] = `D`
	buf[15] = `R`
	binary.big_endian_put_u32(mut buf[16..20], w)
	binary.big_endian_put_u32(mut buf[20..24], h)
	return buf
}

fn test_clipboard_oversized_png_refused_before_decoding() {
	// Claim 10000x10000 in a 24-byte PNG header (zip-bomb style): must be refused immediately.
	huge := make_fake_png_header(10000, 10000)
	mut rejected := false
	_, _ = validate_png_header(huge) or {
		rejected = err.msg().contains('refused before decoding') || err.msg().contains('exceed')
		0, 0
	}
	assert rejected

	// Exceeding total pixels even with valid individual dims (8192x8192 = 67M > 33.5M).
	too_many_px := make_fake_png_header(8192, 8192)
	mut rejected_px := false
	_, _ = validate_png_header(too_many_px) or {
		rejected_px = err.msg().contains('exceed')
		0, 0
	}
	assert rejected_px
}

fn test_clipboard_rgba_png_encode_html_fallback_and_clear() {
	mut mgr := new_manager(new_memory_backend())

	// HTML write includes plain-text fallback.
	mgr.write_html('<b>Hello</b> <i>Vulpi</i>', 'Hello Vulpi')!
	h := mgr.read_html()!
	assert h.has_html
	assert h.html == '<b>Hello</b> <i>Vulpi</i>'
	t := mgr.read_text()!
	assert t.has_text
	assert t.text == 'Hello Vulpi'

	// RGBA 2x2 image encodes to valid PNG and round-trips.
	rgba := [
		u8(255),
		0,
		0,
		255,
		0,
		255,
		0,
		255,
		0,
		0,
		255,
		255,
		255,
		255,
		0,
		255,
	]
	mgr.write_image(ClipboardImage{
		width:  2
		height: 2
		rgba:   rgba
	})!
	img := mgr.read_image()!
	assert img.has_image
	assert img.width == 2
	assert img.height == 2
	pw, ph := validate_png_header(img.png)!
	assert pw == 2 && ph == 2

	// Clear empties all formats.
	mgr.clear()!
	assert !(mgr.read_text()!).has_text
	assert !(mgr.read_html()!).has_html
	assert !(mgr.read_image()!).has_image
}

fn test_cf_html_round_trip() {
	html := '<p>Hello <strong>World</strong></p>'
	cf := format_cf_html(html)
	assert cf.starts_with('Version:0.9\r\n')
	assert cf.contains('StartFragment:')
	assert parse_cf_html(cf) == html
}
