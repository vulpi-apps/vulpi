// Module clipboard provides cross-platform clipboard types, pre-decode image
// dimension validation, pure-V PNG encoding, Windows CF_HTML framing, and a
// pluggable `ClipboardBackend` / `ClipboardManager` decoupled from native GUI
// headers (`#279`).
module clipboard

import compress.zlib
import encoding.binary
import hash.crc32
import strconv
import sync

// max_text_bytes bounds clipboard text and HTML payloads (16 MiB).
pub const max_text_bytes = 16 * 1024 * 1024

// max_image_bytes bounds encoded PNG or raw RGBA clipboard image payloads (32 MiB).
pub const max_image_bytes = 32 * 1024 * 1024

// max_image_width bounds clipboard image width in pixels.
pub const max_image_width = 8192

// max_image_height bounds clipboard image height in pixels.
pub const max_image_height = 8192

// max_image_pixels bounds total clipboard image pixels (width * height <= 32 MP).
pub const max_image_pixels = u64(33_554_432)

// ClipboardText distinguishes missing text from an empty text value.
pub struct ClipboardText {
pub:
	has_text bool
	text     string
}

// ClipboardHtml distinguishes missing HTML from an empty HTML payload.
pub struct ClipboardHtml {
pub:
	has_html bool
	html     string
}

// ClipboardImage holds clipboard image dimensions along with PNG bytes (and
// optional raw RGBA8888 pixels).
pub struct ClipboardImage {
pub:
	has_image bool
	width     int
	height    int
	png       []u8
	rgba      []u8
}

// validate_text verifies UTF-8 clipboard text size and NUL-freedom.
pub fn validate_text(text string) ! {
	if text.len > max_text_bytes || text.contains('\x00') {
		return error('vulpi.plugins.clipboard: text exceeds ${max_text_bytes} bytes or contains NUL')
	}
}

// validate_html verifies HTML and plain-text fallback bounds.
pub fn validate_html(html string, alt_text string) ! {
	if html.len > max_text_bytes || html.contains('\x00') {
		return error('vulpi.plugins.clipboard: HTML exceeds ${max_text_bytes} bytes or contains NUL')
	}
	if alt_text.len > max_text_bytes || alt_text.contains('\x00') {
		return error('vulpi.plugins.clipboard: alt_text exceeds ${max_text_bytes} bytes or contains NUL')
	}
}

// validate_image_dimensions checks image dimensions BEFORE allocating pixel buffers.
pub fn validate_image_dimensions(width int, height int) ! {
	if width <= 0 || height <= 0 {
		return error('vulpi.plugins.clipboard: image dimensions must be positive (${width}x${height})')
	}
	if width > max_image_width || height > max_image_height {
		return error('vulpi.plugins.clipboard: image dimensions ${width}x${height} exceed limit ${max_image_width}x${max_image_height}')
	}
	pixels := u64(width) * u64(height)
	if pixels > max_image_pixels || pixels * 4 > u64(max_image_bytes) {
		return error('vulpi.plugins.clipboard: image pixel count (${width}x${height}) exceeds limit')
	}
}

// validate_png_header inspects the 24-byte PNG signature and IHDR chunk BEFORE
// decoding or allocating pixel memory, returning `(width, height)`.
pub fn validate_png_header(png []u8) !(int, int) {
	if png.len == 0 {
		return error('vulpi.plugins.clipboard: PNG payload is empty')
	}
	if png.len > max_image_bytes {
		return error('vulpi.plugins.clipboard: PNG payload (${png.len} bytes) exceeds max_image_bytes (${max_image_bytes})')
	}
	if png.len < 24 {
		return error('vulpi.plugins.clipboard: PNG payload too short for IHDR header')
	}
	sig := [u8(0x89), 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]
	for i in 0 .. 8 {
		if png[i] != sig[i] {
			return error('vulpi.plugins.clipboard: invalid PNG signature')
		}
	}
	ihdr_len := binary.big_endian_u32(png[8..12])
	if ihdr_len != 13 || png[12] != `I` || png[13] != `H` || png[14] != `D` || png[15] != `R` {
		return error('vulpi.plugins.clipboard: PNG missing valid IHDR chunk')
	}
	w := binary.big_endian_u32(png[16..20])
	h := binary.big_endian_u32(png[20..24])
	if w > u32(max_image_width) || h > u32(max_image_height) || w == 0 || h == 0 {
		return error('vulpi.plugins.clipboard: oversized or invalid PNG dimensions (${w}x${h}) refused before decoding')
	}
	validate_image_dimensions(int(w), int(h))!
	return int(w), int(h)
}

// validate_rgba_image validates RGBA8888 dimensions and buffer length before processing.
pub fn validate_rgba_image(rgba []u8, width int, height int) ! {
	validate_image_dimensions(width, height)!
	expected := u64(width) * u64(height) * 4
	if u64(rgba.len) != expected {
		return error('vulpi.plugins.clipboard: RGBA byte length ${rgba.len} does not match ${width}x${height}x4 (${expected})')
	}
}

fn append_png_chunk(mut out []u8, chunk_type string, data []u8) {
	mut len_buf := []u8{len: 4}
	binary.big_endian_put_u32(mut len_buf, u32(data.len))
	out << len_buf
	mut crc_input := []u8{cap: 4 + data.len}
	crc_input << chunk_type.bytes()
	crc_input << data
	out << crc_input
	crc := crc32.sum(crc_input)
	mut crc_buf := []u8{len: 4}
	binary.big_endian_put_u32(mut crc_buf, crc)
	out << crc_buf
}

// encode_png_rgba encodes a validated RGBA8888 buffer into a standard 8-bit
// truecolor+alpha PNG image.
pub fn encode_png_rgba(rgba []u8, width int, height int) ![]u8 {
	validate_rgba_image(rgba, width, height)!
	row_bytes := width * 4
	mut raw_scanlines := []u8{cap: height * (row_bytes + 1)}
	for y in 0 .. height {
		raw_scanlines << u8(0) // filter type 0 (None)
		start := y * row_bytes
		raw_scanlines << rgba[start..start + row_bytes]
	}
	compressed := zlib.compress(raw_scanlines)!

	mut out := []u8{cap: 64 + compressed.len}
	out << [u8(0x89), 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]

	mut ihdr := []u8{len: 13}
	binary.big_endian_put_u32(mut ihdr[0..4], u32(width))
	binary.big_endian_put_u32(mut ihdr[4..8], u32(height))
	ihdr[8] = 8 // bit depth
	ihdr[9] = 6 // color type: RGBA
	ihdr[10] = 0 // compression
	ihdr[11] = 0 // filter
	ihdr[12] = 0 // interlace
	append_png_chunk(mut out, 'IHDR', ihdr)
	append_png_chunk(mut out, 'IDAT', compressed)
	append_png_chunk(mut out, 'IEND', []u8{})
	return out
}

// format_cf_html wraps `html` in the Windows `HTML Format` (CF_HTML) clipboard
// envelope with exact zero-padded byte offsets.
pub fn format_cf_html(html string) string {
	prefix := '<html><body><!--StartFragment-->'
	suffix := '<!--EndFragment--></body></html>'
	header_template := 'Version:0.9\r\nStartHTML:0000000000\r\nEndHTML:0000000000\r\nStartFragment:0000000000\r\nEndFragment:0000000000\r\n'
	start_html := header_template.len
	start_frag := start_html + prefix.len
	end_frag := start_frag + html.len
	end_html := end_frag + suffix.len
	pad := fn (n int) string {
		s := n.str()
		if s.len >= 10 {
			return s
		}
		return '0'.repeat(10 - s.len) + s
	}
	header := 'Version:0.9\r\nStartHTML:${pad(start_html)}\r\nEndHTML:${pad(end_html)}\r\nStartFragment:${pad(start_frag)}\r\nEndFragment:${pad(end_frag)}\r\n'
	return '${header}${prefix}${html}${suffix}'
}

// parse_cf_html extracts the HTML fragment from a Windows `HTML Format` payload,
// falling back to the raw string when no CF_HTML header is present.
pub fn parse_cf_html(raw string) string {
	if !raw.starts_with('Version:') {
		return raw
	}
	mut start_frag := -1
	mut end_frag := -1
	mut start_html := -1
	mut end_html := -1
	for line in raw.split_into_lines() {
		if line.starts_with('StartFragment:') {
			start_frag = strconv.atoi(line.all_after(':').trim_space()) or { -1 }
		} else if line.starts_with('EndFragment:') {
			end_frag = strconv.atoi(line.all_after(':').trim_space()) or { -1 }
		} else if line.starts_with('StartHTML:') {
			start_html = strconv.atoi(line.all_after(':').trim_space()) or { -1 }
		} else if line.starts_with('EndHTML:') {
			end_html = strconv.atoi(line.all_after(':').trim_space()) or { -1 }
		} else if line.trim_space() == '' {
			break
		}
	}
	if start_frag >= 0 && end_frag >= start_frag && end_frag <= raw.len {
		return raw[start_frag..end_frag]
	}
	if start_html >= 0 && end_html >= start_html && end_html <= raw.len {
		return raw[start_html..end_html]
	}
	return raw
}

// ClipboardBackend is implemented by native OS hosts (`vulpi.webview`) or
// in-memory test doubles.
pub interface ClipboardBackend {
mut:
	read_text() !ClipboardText
	write_text(text string) !
	read_html() !ClipboardHtml
	write_html(html string, alt_text string) !
	read_image() !ClipboardImage
	write_image(img ClipboardImage) !
	clear() !
}

// MemoryClipboardBackend is a thread-safe in-memory clipboard backend for
// headless unit/integration tests and fallback hosts.
@[heap]
pub struct MemoryClipboardBackend {
mut:
	mu       sync.Mutex
	has_text bool
	text     string
	has_html bool
	html     string
	image    ClipboardImage
}

// new_memory_backend constructs an empty `MemoryClipboardBackend`.
pub fn new_memory_backend() &MemoryClipboardBackend {
	return &MemoryClipboardBackend{}
}

// read_text returns the plain text currently stored in memory.
pub fn (mut b MemoryClipboardBackend) read_text() !ClipboardText {
	b.mu.lock()
	defer { b.mu.unlock() }
	return ClipboardText{
		has_text: b.has_text
		text:     b.text
	}
}

// write_text stores validated UTF-8 plain text in memory.
pub fn (mut b MemoryClipboardBackend) write_text(text string) ! {
	validate_text(text)!
	b.mu.lock()
	defer { b.mu.unlock() }
	b.has_text = true
	b.text = text
	b.has_html = false
	b.html = ''
	b.image = ClipboardImage{}
}

// read_html returns the HTML payload currently stored in memory.
pub fn (mut b MemoryClipboardBackend) read_html() !ClipboardHtml {
	b.mu.lock()
	defer { b.mu.unlock() }
	return ClipboardHtml{
		has_html: b.has_html
		html:     b.html
	}
}

// write_html stores HTML together with its plain-text fallback in memory.
pub fn (mut b MemoryClipboardBackend) write_html(html string, alt_text string) ! {
	validate_html(html, alt_text)!
	b.mu.lock()
	defer { b.mu.unlock() }
	b.has_html = true
	b.html = html
	b.has_text = true
	b.text = alt_text
	b.image = ClipboardImage{}
}

// read_image returns the image payload currently stored in memory.
pub fn (mut b MemoryClipboardBackend) read_image() !ClipboardImage {
	b.mu.lock()
	defer { b.mu.unlock() }
	if !b.image.has_image {
		return ClipboardImage{}
	}
	return ClipboardImage{
		has_image: true
		width:     b.image.width
		height:    b.image.height
		png:       b.image.png.clone()
		rgba:      b.image.rgba.clone()
	}
}

// write_image validates and stores a PNG or RGBA image in memory.
pub fn (mut b MemoryClipboardBackend) write_image(img ClipboardImage) ! {
	mut png := img.png.clone()
	mut w := img.width
	mut h := img.height
	if png.len > 0 {
		pw, ph := validate_png_header(png)!
		w = pw
		h = ph
	} else if img.rgba.len > 0 {
		validate_rgba_image(img.rgba, w, h)!
		png = encode_png_rgba(img.rgba, w, h)!
	} else {
		return error('vulpi.plugins.clipboard: write_image requires png or rgba image data')
	}
	b.mu.lock()
	defer { b.mu.unlock() }
	b.has_text = false
	b.text = ''
	b.has_html = false
	b.html = ''
	b.image = ClipboardImage{
		has_image: true
		width:     w
		height:    h
		png:       png
		rgba:      img.rgba.clone()
	}
}

// clear empties all formats stored in memory.
pub fn (mut b MemoryClipboardBackend) clear() ! {
	b.mu.lock()
	defer { b.mu.unlock() }
	b.has_text = false
	b.text = ''
	b.has_html = false
	b.html = ''
	b.image = ClipboardImage{}
}

// ClipboardManager wraps a `ClipboardBackend` with validation guarantees.
@[heap]
pub struct ClipboardManager {
mut:
	mu      sync.Mutex
	backend ClipboardBackend
}

// new_manager allocates a `ClipboardManager` backed by `backend`.
pub fn new_manager(backend ClipboardBackend) &ClipboardManager {
	return &ClipboardManager{
		backend: backend
	}
}

// set_backend swaps the underlying `ClipboardBackend`.
pub fn (mut m ClipboardManager) set_backend(backend ClipboardBackend) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.backend = backend
}

// read_text reads plain text from the active clipboard backend.
pub fn (mut m ClipboardManager) read_text() !ClipboardText {
	m.mu.lock()
	mut b := m.backend
	m.mu.unlock()
	return b.read_text()
}

// write_text validates and writes plain text to the active clipboard backend.
pub fn (mut m ClipboardManager) write_text(text string) ! {
	validate_text(text)!
	m.mu.lock()
	mut b := m.backend
	m.mu.unlock()
	b.write_text(text)!
}

// read_html reads HTML from the active clipboard backend.
pub fn (mut m ClipboardManager) read_html() !ClipboardHtml {
	m.mu.lock()
	mut b := m.backend
	m.mu.unlock()
	return b.read_html()
}

// write_html validates and writes HTML with a plain-text fallback to the backend.
pub fn (mut m ClipboardManager) write_html(html string, alt_text string) ! {
	validate_html(html, alt_text)!
	m.mu.lock()
	mut b := m.backend
	m.mu.unlock()
	b.write_html(html, alt_text)!
}

// read_image reads a bounds-checked image from the active clipboard backend.
pub fn (mut m ClipboardManager) read_image() !ClipboardImage {
	m.mu.lock()
	mut b := m.backend
	m.mu.unlock()
	img := b.read_image()!
	if img.has_image && img.png.len > 0 {
		_, _ = validate_png_header(img.png)!
	}
	return img
}

// write_image validates image dimensions before encoding and writes to the backend.
pub fn (mut m ClipboardManager) write_image(img ClipboardImage) ! {
	mut normalized := img
	if img.png.len > 0 {
		w, h := validate_png_header(img.png)!
		normalized = ClipboardImage{
			has_image: true
			width:     w
			height:    h
			png:       img.png.clone()
			rgba:      img.rgba.clone()
		}
	} else if img.rgba.len > 0 {
		validate_rgba_image(img.rgba, img.width, img.height)!
		png := encode_png_rgba(img.rgba, img.width, img.height)!
		normalized = ClipboardImage{
			has_image: true
			width:     img.width
			height:    img.height
			png:       png
			rgba:      img.rgba.clone()
		}
	} else {
		return error('vulpi.plugins.clipboard: write_image requires png or rgba image data')
	}
	m.mu.lock()
	mut b := m.backend
	m.mu.unlock()
	b.write_image(normalized)!
}

// clear clears all contents from the active clipboard backend.
pub fn (mut m ClipboardManager) clear() ! {
	m.mu.lock()
	mut b := m.backend
	m.mu.unlock()
	b.clear()!
}
