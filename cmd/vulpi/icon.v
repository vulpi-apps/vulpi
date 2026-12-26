// Pure-V cross-platform icon generator for `vulpi icon <source> [--output dir]` (`#242`).
// Generates deterministic desktop PNGs, Windows `.ico` and Store logos, macOS `.icns`,
// Android mipmaps + adaptive icon layers, and an iOS `AppIcon.appiconset` from a single
// square PNG without platform-only external tools.
module main

import compress.zlib
import hash.crc32
import json2
import math
import os
import strings

// min_icon_source_size is the minimum accepted square pixel dimension for `vulpi icon`.
pub const min_icon_source_size = 512

// RgbaImage holds an uncompressed 8-bit-per-channel RGBA pixel buffer.
pub struct RgbaImage {
pub:
	// width is the image width in pixels.
	width int
	// height is the image height in pixels.
	height int
	// pixels stores row-major RGBA bytes (`width * height * 4`).
	pixels []u8
}

// IconGenerateOptions configures `generate_platform_icons`.
@[params]
pub struct IconGenerateOptions {
pub:
	// source_path is the input square PNG path (minimum 512x512, recommended 1024x1024).
	source_path string
	// output_dir is the destination directory (defaults to `<project_dir>/icons`).
	output_dir string
	// project_dir is the project root used when `--update-config` updates `vulpi.config.json`.
	project_dir string = '.'
	// update_config updates `bundle.icon`, `bundle.icns`, and `bundle.ico` in `vulpi.config.json`.
	update_config bool
	// background_hex is the `#RRGGBB` background used for Android adaptive XML and opaque iOS flattening.
	background_hex string = '#FFFFFF'
}

// IconGenerateResult reports all generated icon files and optional config update.
pub struct IconGenerateResult {
pub:
	// source_path is the resolved source PNG path.
	source_path string
	// source_width is the validated source image width.
	source_width int
	// source_height is the validated source image height.
	source_height int
	// output_dir is the absolute output directory.
	output_dir string
	// files lists relative paths written inside `output_dir` in deterministic order.
	files []string
	// config_updated is true when `vulpi.config.json` was updated.
	config_updated bool
	// config_path is the updated `vulpi.config.json` path, if any.
	config_path string
}

const png_signature = [u8(0x89), 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]

fn read_be_u32(b []u8, off int) u32 {
	return (u32(b[off]) << 24) | (u32(b[off + 1]) << 16) | (u32(b[off + 2]) << 8) | u32(b[off + 3])
}

fn append_be_u32(mut out []u8, v u32) {
	out << u8((v >> 24) & 0xff)
	out << u8((v >> 16) & 0xff)
	out << u8((v >> 8) & 0xff)
	out << u8(v & 0xff)
}

fn append_le_u16(mut out []u8, v u16) {
	out << u8(v & 0xff)
	out << u8((v >> 8) & 0xff)
}

fn append_le_u32(mut out []u8, v u32) {
	out << u8(v & 0xff)
	out << u8((v >> 8) & 0xff)
	out << u8((v >> 16) & 0xff)
	out << u8((v >> 24) & 0xff)
}

fn paeth_predictor(a int, b int, c int) int {
	p := a + b - c
	pa := if p >= a { p - a } else { a - p }
	pb := if p >= b { p - b } else { b - p }
	pc := if p >= c { p - c } else { c - p }
	if pa <= pb && pa <= pc {
		return a
	}
	if pb <= pc {
		return b
	}
	return c
}

// decode_png_bytes decodes a non-interlaced 8-bit PNG (color types 0, 2, 3, 4, 6)
// into an `RgbaImage` in pure V with CRC verification.
pub fn decode_png_bytes(data []u8) !RgbaImage {
	if data.len < 33 {
		return error('invalid PNG: file too short (${data.len} bytes)')
	}
	for i in 0 .. 8 {
		if data[i] != png_signature[i] {
			return error('invalid PNG: bad signature (supply a valid PNG image)')
		}
	}

	mut width := 0
	mut height := 0
	mut bit_depth := u8(0)
	mut color_type := u8(0)
	mut saw_ihdr := false
	mut saw_iend := false
	mut palette := []u8{}
	mut trns := []u8{}
	mut idat := []u8{}

	mut pos := 8
	for pos + 12 <= data.len {
		chunk_len := int(read_be_u32(data, pos))
		if chunk_len < 0 || pos + 12 + chunk_len > data.len {
			return error('invalid PNG: truncated chunk at offset ${pos}')
		}
		chunk_type := data[pos + 4..pos + 8].bytestr()
		chunk_data := data[pos + 8..pos + 8 + chunk_len]
		expected_crc := read_be_u32(data, pos + 8 + chunk_len)
		actual_crc := crc32.sum(data[pos + 4..pos + 8 + chunk_len])
		if actual_crc != expected_crc {
			return error('invalid PNG: CRC mismatch in ${chunk_type} chunk')
		}
		pos += 12 + chunk_len

		match chunk_type {
			'IHDR' {
				if chunk_len != 13 {
					return error('invalid PNG: malformed IHDR length ${chunk_len}')
				}
				width = int(read_be_u32(chunk_data, 0))
				height = int(read_be_u32(chunk_data, 4))
				bit_depth = chunk_data[8]
				color_type = chunk_data[9]
				compression := chunk_data[10]
				filter_method := chunk_data[11]
				interlace := chunk_data[12]
				if width <= 0 || height <= 0 || width > 16384 || height > 16384 {
					return error('invalid PNG: unsupported dimensions ${width}x${height}')
				}
				if compression != 0 || filter_method != 0 {
					return error('invalid PNG: unsupported compression or filter method')
				}
				if interlace != 0 {
					return error('unsupported PNG: Adam7 interlaced PNGs are not supported; save as non-interlaced PNG')
				}
				if bit_depth != 8 {
					return error('unsupported PNG: bit depth ${bit_depth} is not supported; use 8-bit PNG')
				}
				if color_type !in [u8(0), 2, 3, 4, 6] {
					return error('unsupported PNG: color type ${color_type}')
				}
				saw_ihdr = true
			}
			'PLTE' {
				palette = chunk_data.clone()
			}
			'tRNS' {
				trns = chunk_data.clone()
			}
			'IDAT' {
				idat << chunk_data
			}
			'IEND' {
				saw_iend = true
				break
			}
			else {}
		}
	}
	if !saw_ihdr || !saw_iend || idat.len == 0 {
		return error('invalid PNG: missing required IHDR, IDAT, or IEND chunk')
	}

	bpp := match color_type {
		0 { 1 }
		2 { 3 }
		3 { 1 }
		4 { 2 }
		6 { 4 }
		else { 4 }
	}
	stride := width * bpp
	expected_len_i64 := i64(height) * i64(stride + 1)
	if expected_len_i64 <= 0 || expected_len_i64 > i64(max_int) {
		return error('invalid PNG: decoded image size overflow (${width}x${height})')
	}
	expected_len := int(expected_len_i64)
	raw := zlib.decompress_bounded(idat, expected_len) or {
		return error('invalid PNG: zlib decompress failed: ${err.msg()}')
	}
	if raw.len < expected_len {
		return error('invalid PNG: decompressed image data truncated (${raw.len} < ${expected_len})')
	}

	mut recon := []u8{len: height * stride}
	for y in 0 .. height {
		row_in := y * (stride + 1)
		ftype := raw[row_in]
		row_out := y * stride
		for x in 0 .. stride {
			cur := int(raw[row_in + 1 + x])
			left := if x >= bpp { int(recon[row_out + x - bpp]) } else { 0 }
			up := if y > 0 { int(recon[row_out - stride + x]) } else { 0 }
			up_left := if x >= bpp && y > 0 { int(recon[row_out - stride + x - bpp]) } else { 0 }
			val := match ftype {
				0 { cur }
				1 { (cur + left) & 0xff }
				2 { (cur + up) & 0xff }
				3 { (cur + ((left + up) >> 1)) & 0xff }
				4 { (cur + paeth_predictor(left, up, up_left)) & 0xff }
				else { return error('invalid PNG: unknown scanline filter ${ftype} on row ${y}') }
			}
			recon[row_out + x] = u8(val)
		}
	}

	mut pixels := []u8{len: width * height * 4}
	for y in 0 .. height {
		for x in 0 .. width {
			dst := (y * width + x) * 4
			src := y * stride + x * bpp
			match color_type {
				0 {
					g := recon[src]
					mut a := u8(255)
					if trns.len >= 2 && trns[1] == g {
						a = 0
					}
					pixels[dst] = g
					pixels[dst + 1] = g
					pixels[dst + 2] = g
					pixels[dst + 3] = a
				}
				2 {
					r := recon[src]
					g := recon[src + 1]
					b := recon[src + 2]
					mut a := u8(255)
					if trns.len >= 6 && trns[1] == r && trns[3] == g && trns[5] == b {
						a = 0
					}
					pixels[dst] = r
					pixels[dst + 1] = g
					pixels[dst + 2] = b
					pixels[dst + 3] = a
				}
				3 {
					idx := int(recon[src])
					if idx * 3 + 2 >= palette.len {
						return error('invalid PNG: palette index ${idx} out of range')
					}
					pixels[dst] = palette[idx * 3]
					pixels[dst + 1] = palette[idx * 3 + 1]
					pixels[dst + 2] = palette[idx * 3 + 2]
					pixels[dst + 3] = if idx < trns.len { trns[idx] } else { u8(255) }
				}
				4 {
					g := recon[src]
					a := recon[src + 1]
					pixels[dst] = g
					pixels[dst + 1] = g
					pixels[dst + 2] = g
					pixels[dst + 3] = a
				}
				6 {
					pixels[dst] = recon[src]
					pixels[dst + 1] = recon[src + 1]
					pixels[dst + 2] = recon[src + 2]
					pixels[dst + 3] = recon[src + 3]
				}
				else {}
			}
		}
	}

	return RgbaImage{
		width:  width
		height: height
		pixels: pixels
	}
}

fn append_png_chunk(mut out []u8, chunk_type string, payload []u8) {
	append_be_u32(mut out, u32(payload.len))
	start := out.len
	out << chunk_type.bytes()
	out << payload
	crc := crc32.sum(out[start..])
	append_be_u32(mut out, crc)
}

// encode_png_bytes encodes `img` as a deterministic 8-bit RGBA PNG.
pub fn encode_png_bytes(img RgbaImage) ![]u8 {
	return encode_png_with_mode(img, false, 255, 255, 255)
}

// encode_png_opaque_rgb_bytes flattens `img` over `(bg_r, bg_g, bg_b)` and
// encodes a deterministic 8-bit RGB PNG (no alpha channel, required for iOS App Store icons).
pub fn encode_png_opaque_rgb_bytes(img RgbaImage, bg_r u8, bg_g u8, bg_b u8) ![]u8 {
	return encode_png_with_mode(img, true, bg_r, bg_g, bg_b)
}

fn encode_png_with_mode(img RgbaImage, opaque_rgb bool, bg_r u8, bg_g u8, bg_b u8) ![]u8 {
	if img.width <= 0 || img.height <= 0 || img.pixels.len != img.width * img.height * 4 {
		return error('encode_png: invalid RGBA image dimensions ${img.width}x${img.height}')
	}
	color_type := if opaque_rgb { u8(2) } else { u8(6) }
	bpp := if opaque_rgb { 3 } else { 4 }
	row_bytes := img.width * bpp
	mut scanlines := []u8{len: img.height * (row_bytes + 1)}
	for y in 0 .. img.height {
		row_off := y * (row_bytes + 1)
		scanlines[row_off] = 0 // Filter type 0 (None) for determinism
		for x in 0 .. img.width {
			src := (y * img.width + x) * 4
			dst := row_off + 1 + x * bpp
			if opaque_rgb {
				a := int(img.pixels[src + 3])
				inv := 255 - a
				scanlines[dst] = u8((int(img.pixels[src]) * a + int(bg_r) * inv + 127) / 255)
				scanlines[dst + 1] = u8((int(img.pixels[src + 1]) * a + int(bg_g) * inv + 127) / 255)
				scanlines[dst + 2] = u8((int(img.pixels[src + 2]) * a + int(bg_b) * inv + 127) / 255)
			} else {
				scanlines[dst] = img.pixels[src]
				scanlines[dst + 1] = img.pixels[src + 1]
				scanlines[dst + 2] = img.pixels[src + 2]
				scanlines[dst + 3] = img.pixels[src + 3]
			}
		}
	}

	compressed := zlib.compress(scanlines) or {
		return error('encode_png: zlib compress failed: ${err.msg()}')
	}

	mut ihdr := []u8{cap: 13}
	append_be_u32(mut ihdr, u32(img.width))
	append_be_u32(mut ihdr, u32(img.height))
	ihdr << u8(8) // bit depth
	ihdr << color_type
	ihdr << u8(0) // deflate compression
	ihdr << u8(0) // adaptive filter
	ihdr << u8(0) // non-interlaced

	mut out := []u8{cap: compressed.len + 64}
	out << png_signature
	append_png_chunk(mut out, 'IHDR', ihdr)
	append_png_chunk(mut out, 'IDAT', compressed)
	append_png_chunk(mut out, 'IEND', []u8{})
	return out
}

fn clamp_u8(v f64) u8 {
	r := int(math.round(v))
	if r < 0 {
		return 0
	}
	if r > 255 {
		return 255
	}
	return u8(r)
}

// resize_rgba resamples `src` deterministically to `(dst_w, dst_h)` using
// premultiplied-alpha area averaging when downscaling and bilinear filtering when upscaling.
pub fn resize_rgba(src RgbaImage, dst_w int, dst_h int) RgbaImage {
	if dst_w == src.width && dst_h == src.height {
		return RgbaImage{
			width:  src.width
			height: src.height
			pixels: src.pixels.clone()
		}
	}
	mut out := []u8{len: dst_w * dst_h * 4}
	scale_x := f64(src.width) / f64(dst_w)
	scale_y := f64(src.height) / f64(dst_h)

	if dst_w <= src.width && dst_h <= src.height {
		for dy in 0 .. dst_h {
			sy0 := f64(dy) * scale_y
			sy1 := f64(dy + 1) * scale_y
			iy0 := int(math.floor(sy0))
			mut iy1 := int(math.ceil(sy1))
			if iy1 > src.height {
				iy1 = src.height
			}
			for dx in 0 .. dst_w {
				sx0 := f64(dx) * scale_x
				sx1 := f64(dx + 1) * scale_x
				ix0 := int(math.floor(sx0))
				mut ix1 := int(math.ceil(sx1))
				if ix1 > src.width {
					ix1 = src.width
				}
				mut sum_r := 0.0
				mut sum_g := 0.0
				mut sum_b := 0.0
				mut sum_a := 0.0
				mut sum_w := 0.0
				for sy in iy0 .. iy1 {
					wy := math.min(sy1, f64(sy + 1)) - math.max(sy0, f64(sy))
					if wy <= 0.0 {
						continue
					}
					for sx in ix0 .. ix1 {
						wx := math.min(sx1, f64(sx + 1)) - math.max(sx0, f64(sx))
						if wx <= 0.0 {
							continue
						}
						w := wx * wy
						idx := (sy * src.width + sx) * 4
						a := f64(src.pixels[idx + 3]) / 255.0
						sum_r += f64(src.pixels[idx]) * a * w
						sum_g += f64(src.pixels[idx + 1]) * a * w
						sum_b += f64(src.pixels[idx + 2]) * a * w
						sum_a += a * w
						sum_w += w
					}
				}
				dst := (dy * dst_w + dx) * 4
				if sum_w > 0.0 && sum_a > 0.0 {
					out[dst] = clamp_u8(sum_r / sum_a)
					out[dst + 1] = clamp_u8(sum_g / sum_a)
					out[dst + 2] = clamp_u8(sum_b / sum_a)
					out[dst + 3] = clamp_u8((sum_a / sum_w) * 255.0)
				}
			}
		}
		return RgbaImage{
			width:  dst_w
			height: dst_h
			pixels: out
		}
	}

	// Bilinear upsampling fallback (for example 512x512 source -> 1024x1024).
	for dy in 0 .. dst_h {
		gy := (f64(dy) + 0.5) * scale_y - 0.5
		mut y0 := int(math.floor(gy))
		fy := gy - f64(y0)
		if y0 < 0 {
			y0 = 0
		}
		mut y1 := y0 + 1
		if y1 >= src.height {
			y1 = src.height - 1
		}
		for dx in 0 .. dst_w {
			gx := (f64(dx) + 0.5) * scale_x - 0.5
			mut x0 := int(math.floor(gx))
			fx := gx - f64(x0)
			if x0 < 0 {
				x0 = 0
			}
			mut x1 := x0 + 1
			if x1 >= src.width {
				x1 = src.width - 1
			}
			w00 := (1.0 - fx) * (1.0 - fy)
			w10 := fx * (1.0 - fy)
			w01 := (1.0 - fx) * fy
			w11 := fx * fy
			i00 := (y0 * src.width + x0) * 4
			i10 := (y0 * src.width + x1) * 4
			i01 := (y1 * src.width + x0) * 4
			i11 := (y1 * src.width + x1) * 4
			dst := (dy * dst_w + dx) * 4
			for c in 0 .. 4 {
				v := f64(src.pixels[i00 + c]) * w00 + f64(src.pixels[i10 + c]) * w10 +
					f64(src.pixels[i01 + c]) * w01 + f64(src.pixels[i11 + c]) * w11
				out[dst + c] = clamp_u8(v)
			}
		}
	}
	return RgbaImage{
		width:  dst_w
		height: dst_h
		pixels: out
	}
}

// make_android_adaptive_foreground centers `src` inside the 66/108 Android
// adaptive icon safe zone on a transparent `canvas_size x canvas_size` image.
pub fn make_android_adaptive_foreground(src RgbaImage, canvas_size int) RgbaImage {
	inner := int(math.round(f64(canvas_size) * (66.0 / 108.0)))
	fg := resize_rgba(src, inner, inner)
	offset := (canvas_size - inner) / 2
	mut pixels := []u8{len: canvas_size * canvas_size * 4}
	for y in 0 .. inner {
		for x in 0 .. inner {
			s := (y * inner + x) * 4
			d := ((y + offset) * canvas_size + (x + offset)) * 4
			pixels[d] = fg.pixels[s]
			pixels[d + 1] = fg.pixels[s + 1]
			pixels[d + 2] = fg.pixels[s + 2]
			pixels[d + 3] = fg.pixels[s + 3]
		}
	}
	return RgbaImage{
		width:  canvas_size
		height: canvas_size
		pixels: pixels
	}
}

// make_android_round_icon resizes `src` to `size x size` and applies an
// anti-aliased circular alpha mask for Android `ic_launcher_round.png`.
pub fn make_android_round_icon(src RgbaImage, size int) RgbaImage {
	mut img := resize_rgba(src, size, size)
	mut pixels := img.pixels.clone()
	center := f64(size) / 2.0
	radius := center - 0.5
	for y in 0 .. size {
		for x in 0 .. size {
			dx := f64(x) + 0.5 - center
			dy := f64(y) + 0.5 - center
			dist := math.sqrt(dx * dx + dy * dy)
			idx := (y * size + x) * 4 + 3
			if dist >= radius + 0.5 {
				pixels[idx] = 0
			} else if dist > radius - 0.5 {
				cov := (radius + 0.5) - dist
				pixels[idx] = clamp_u8(f64(pixels[idx]) * cov)
			}
		}
	}
	return RgbaImage{
		width:  size
		height: size
		pixels: pixels
	}
}

// encode_dib_ico_entry encodes a square RGBA image as a 32-bit BGRA BMP/DIB
// payload suitable for embedding in Windows `.ico` files.
fn encode_dib_ico_entry(img RgbaImage) []u8 {
	w := img.width
	h := img.height
	and_row_bytes := ((w + 31) / 32) * 4
	xor_bytes := w * h * 4
	and_bytes := and_row_bytes * h

	mut out := []u8{cap: 40 + xor_bytes + and_bytes}
	// BITMAPINFOHEADER (40 bytes)
	append_le_u32(mut out, 40) // biSize
	append_le_u32(mut out, u32(w)) // biWidth
	append_le_u32(mut out, u32(h * 2)) // biHeight (XOR + AND)
	append_le_u16(mut out, 1) // biPlanes
	append_le_u16(mut out, 32) // biBitCount
	append_le_u32(mut out, 0) // biCompression (BI_RGB)
	append_le_u32(mut out, u32(xor_bytes + and_bytes)) // biSizeImage
	append_le_u32(mut out, 0) // biXPelsPerMeter
	append_le_u32(mut out, 0) // biYPelsPerMeter
	append_le_u32(mut out, 0) // biClrUsed
	append_le_u32(mut out, 0) // biClrImportant

	// Bottom-up BGRA pixels.
	for row := h - 1; row >= 0; row-- {
		for col in 0 .. w {
			src := (row * w + col) * 4
			out << img.pixels[src + 2] // B
			out << img.pixels[src + 1] // G
			out << img.pixels[src] // R
			out << img.pixels[src + 3] // A
		}
	}

	// Bottom-up 1bpp AND mask (1 = transparent, 0 = opaque).
	for row := h - 1; row >= 0; row-- {
		mut mask_row := []u8{len: and_row_bytes}
		for col in 0 .. w {
			a := img.pixels[(row * w + col) * 4 + 3]
			if a == 0 {
				mask_row[col / 8] |= u8(0x80 >> (col % 8))
			}
		}
		out << mask_row
	}
	return out
}

// encode_ico_bytes builds a deterministic multi-resolution Windows `.ico` file
// containing 16, 24, 32, 48, 64 (32-bit DIB) and 128, 256 (PNG) frames.
pub fn encode_ico_bytes(src RgbaImage) ![]u8 {
	sizes := [16, 24, 32, 48, 64, 128, 256]
	mut payloads := [][]u8{cap: sizes.len}
	for sz in sizes {
		resized := resize_rgba(src, sz, sz)
		if sz <= 64 {
			payloads << encode_dib_ico_entry(resized)
		} else {
			payloads << encode_png_bytes(resized)!
		}
	}

	header_size := 6 + sizes.len * 16
	mut out := []u8{cap: header_size + 65536}
	// ICONDIR
	append_le_u16(mut out, 0) // reserved
	append_le_u16(mut out, 1) // type = 1 (ICO)
	append_le_u16(mut out, u16(sizes.len))

	mut offset := u32(header_size)
	for i, sz in sizes {
		dim := if sz >= 256 { u8(0) } else { u8(sz) }
		out << dim // width
		out << dim // height
		out << u8(0) // color count
		out << u8(0) // reserved
		append_le_u16(mut out, 1) // planes
		append_le_u16(mut out, 32) // bit count
		append_le_u32(mut out, u32(payloads[i].len))
		append_le_u32(mut out, offset)
		offset += u32(payloads[i].len)
	}
	for p in payloads {
		out << p
	}
	return out
}

struct IcnsSpec {
	ostype string
	size   int
}

// encode_icns_bytes builds a deterministic Apple `.icns` container with PNG
// chunks covering 16x16 through 1024x1024 (including @2x Retina variants).
pub fn encode_icns_bytes(src RgbaImage) ![]u8 {
	specs := [
		IcnsSpec{'icp4', 16},
		IcnsSpec{'icp5', 32},
		IcnsSpec{'icp6', 64},
		IcnsSpec{'ic07', 128},
		IcnsSpec{'ic08', 256},
		IcnsSpec{'ic09', 512},
		IcnsSpec{'ic10', 1024},
		IcnsSpec{'ic11', 32},
		IcnsSpec{'ic12', 64},
		IcnsSpec{'ic13', 256},
		IcnsSpec{'ic14', 512},
	]
	mut cache := map[int][]u8{}
	mut chunks := []u8{cap: 131072}
	for spec in specs {
		png := if existing := cache[spec.size] {
			existing
		} else {
			encoded := encode_png_bytes(resize_rgba(src, spec.size, spec.size))!
			cache[spec.size] = encoded
			encoded
		}
		chunks << spec.ostype.bytes()
		append_be_u32(mut chunks, u32(8 + png.len))
		chunks << png
	}

	mut out := []u8{cap: 8 + chunks.len}
	out << 'icns'.bytes()
	append_be_u32(mut out, u32(8 + chunks.len))
	out << chunks
	return out
}

struct IosIconSpec {
	filename string
	idiom    string
	size_pt  string
	scale    string
	pixels   int
}

fn ios_icon_specs() []IosIconSpec {
	return [
		IosIconSpec{'AppIcon-20x20@1x.png', 'ipad', '20x20', '1x', 20},
		IosIconSpec{'AppIcon-20x20@2x.png', 'iphone', '20x20', '2x', 40},
		IosIconSpec{'AppIcon-20x20@3x.png', 'iphone', '20x20', '3x', 60},
		IosIconSpec{'AppIcon-29x29@1x.png', 'ipad', '29x29', '1x', 29},
		IosIconSpec{'AppIcon-29x29@2x.png', 'iphone', '29x29', '2x', 58},
		IosIconSpec{'AppIcon-29x29@3x.png', 'iphone', '29x29', '3x', 87},
		IosIconSpec{'AppIcon-40x40@1x.png', 'ipad', '40x40', '1x', 40},
		IosIconSpec{'AppIcon-40x40@2x.png', 'iphone', '40x40', '2x', 80},
		IosIconSpec{'AppIcon-40x40@3x.png', 'iphone', '40x40', '3x', 120},
		IosIconSpec{'AppIcon-60x60@2x.png', 'iphone', '60x60', '2x', 120},
		IosIconSpec{'AppIcon-60x60@3x.png', 'iphone', '60x60', '3x', 180},
		IosIconSpec{'AppIcon-76x76@1x.png', 'ipad', '76x76', '1x', 76},
		IosIconSpec{'AppIcon-76x76@2x.png', 'ipad', '76x76', '2x', 152},
		IosIconSpec{'AppIcon-83.5x83.5@2x.png', 'ipad', '83.5x83.5', '2x', 167},
		IosIconSpec{'AppIcon-1024x1024@1x.png', 'ios-marketing', '1024x1024', '1x', 1024},
	]
}

fn render_ios_contents_json(specs []IosIconSpec) string {
	mut out := strings.new_builder(1024)
	out.writeln('{')
	out.writeln('  "images": [')
	for i, s in specs {
		comma := if i + 1 < specs.len { ',' } else { '' }
		out.writeln('    {')
		out.writeln('      "filename": "${s.filename}",')
		out.writeln('      "idiom": "${s.idiom}",')
		out.writeln('      "scale": "${s.scale}",')
		out.writeln('      "size": "${s.size_pt}"')
		out.writeln('    }${comma}')
	}
	out.writeln('  ],')
	out.writeln('  "info": {')
	out.writeln('    "author": "vulpi",')
	out.writeln('    "version": 1')
	out.writeln('  }')
	out.writeln('}')
	return out.str()
}

fn parse_hex_color(raw string) !(u8, u8, u8) {
	mut s := raw.trim_space()
	if s.starts_with('#') {
		s = s[1..]
	}
	if s.len != 6 {
		return error('invalid background color "${raw}" (want #RRGGBB)')
	}
	r := ('0x' + s[0..2]).u8()
	g := ('0x' + s[2..4]).u8()
	b := ('0x' + s[4..6]).u8()
	return r, g, b
}

fn write_icon_file(base_dir string, rel string, data []u8, mut files []string) ! {
	dest := os.join_path(base_dir, rel)
	os.mkdir_all(os.dir(dest))!
	os.write_file_array(dest, data)!
	files << rel
}

// generate_platform_icons validates `opts.source_path` (must be a square PNG
// of at least 512x512) and writes deterministic desktop PNGs, `.ico`, `.icns`,
// Windows Store logos, Android mipmaps + adaptive layers, and iOS
// `AppIcon.appiconset` into `opts.output_dir`.
pub fn generate_platform_icons(opts IconGenerateOptions) !IconGenerateResult {
	if opts.source_path.trim_space() == '' {
		return error('icon requires a source PNG path: vulpi icon <source.png> [--output <dir>]')
	}
	src_abs := os.abs_path(opts.source_path)
	if !os.is_file(src_abs) {
		return error('source icon file not found: ${opts.source_path}')
	}
	if src_abs.to_lower().ends_with('.svg') {
		return error('SVG source "${opts.source_path}" cannot be rasterized directly without external tools; export a 1024x1024 PNG first and pass it to `vulpi icon`')
	}
	raw_bytes := os.read_bytes(src_abs)!
	src_img := decode_png_bytes(raw_bytes)!
	if src_img.width != src_img.height {
		return error('source icon must be square, got ${src_img.width}x${src_img.height}')
	}
	if src_img.width < min_icon_source_size {
		return error('source icon is too small (${src_img.width}x${src_img.height}); supply a square PNG of at least ${min_icon_source_size}x${min_icon_source_size} (recommended 1024x1024)')
	}

	bg_r, bg_g, bg_b := parse_hex_color(opts.background_hex)!
	bg_hex := '#${bg_r:02X}${bg_g:02X}${bg_b:02X}'

	proj_abs := os.abs_path(if opts.project_dir.trim_space() != '' {
		opts.project_dir
	} else {
		'.'
	})
	out_abs := if opts.output_dir.trim_space() != '' {
		os.abs_path(opts.output_dir)
	} else {
		os.join_path(proj_abs, 'icons')
	}
	os.mkdir_all(out_abs)!

	mut files := []string{}

	// 1. Desktop PNG sizes and Windows Store / MSIX logos.
	desktop_pngs := {
		'32x32.png':             32
		'128x128.png':           128
		'128x128@2x.png':        256
		'256x256.png':           256
		'512x512.png':           512
		'icon.png':              512
		'Square30x30Logo.png':   30
		'Square44x44Logo.png':   44
		'Square71x71Logo.png':   71
		'Square89x89Logo.png':   89
		'Square107x107Logo.png': 107
		'Square142x142Logo.png': 142
		'Square150x150Logo.png': 150
		'Square284x284Logo.png': 284
		'Square310x310Logo.png': 310
		'StoreLogo.png':         50
	}
	mut desktop_names := desktop_pngs.keys()
	desktop_names.sort()
	for name in desktop_names {
		sz := desktop_pngs[name]
		png := encode_png_bytes(resize_rgba(src_img, sz, sz))!
		write_icon_file(out_abs, name, png, mut files)!
	}

	// 2. Windows `.ico` and macOS `.icns`.
	write_icon_file(out_abs, 'icon.ico', encode_ico_bytes(src_img)!, mut files)!
	write_icon_file(out_abs, 'icon.icns', encode_icns_bytes(src_img)!, mut files)!

	// 3. Android mipmaps + adaptive icon layers.
	android_densities := [
		['mipmap-mdpi', '48', '108'],
		['mipmap-hdpi', '72', '162'],
		['mipmap-xhdpi', '96', '216'],
		['mipmap-xxhdpi', '144', '324'],
		['mipmap-xxxhdpi', '192', '432'],
	]
	for entry in android_densities {
		bucket := entry[0]
		legacy_sz := entry[1].int()
		fg_sz := entry[2].int()
		write_icon_file(out_abs, 'android/${bucket}/ic_launcher.png', encode_png_bytes(resize_rgba(src_img,
			legacy_sz, legacy_sz))!, mut files)!
		write_icon_file(out_abs, 'android/${bucket}/ic_launcher_round.png', encode_png_bytes(make_android_round_icon(src_img,
			legacy_sz))!, mut files)!
		write_icon_file(out_abs, 'android/${bucket}/ic_launcher_foreground.png', encode_png_bytes(make_android_adaptive_foreground(src_img,
			fg_sz))!, mut files)!
	}
	adaptive_xml := '<?xml version="1.0" encoding="utf-8"?>\n' +
		'<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n' +
		'    <background android:drawable="@color/ic_launcher_background"/>\n' +
		'    <foreground android:drawable="@mipmap/ic_launcher_foreground"/>\n' +
		'</adaptive-icon>\n'
	bg_xml := '<?xml version="1.0" encoding="utf-8"?>\n' +
		'<resources>\n' +
		'    <color name="ic_launcher_background">${bg_hex}</color>\n' +
		'</resources>\n'
	write_icon_file(out_abs, 'android/mipmap-anydpi-v26/ic_launcher.xml', adaptive_xml.bytes(), mut
		files)!
	write_icon_file(out_abs, 'android/mipmap-anydpi-v26/ic_launcher_round.xml', adaptive_xml.bytes(), mut
		files)!
	write_icon_file(out_abs, 'android/values/ic_launcher_background.xml', bg_xml.bytes(), mut
		files)!

	// 4. iOS `AppIcon.appiconset` (opaque flattened PNGs + `Contents.json`).
	ios_specs := ios_icon_specs()
	for spec in ios_specs {
		png := encode_png_opaque_rgb_bytes(resize_rgba(src_img, spec.pixels, spec.pixels),
			bg_r, bg_g, bg_b)!
		write_icon_file(out_abs, 'ios/AppIcon.appiconset/${spec.filename}', png, mut files)!
	}
	write_icon_file(out_abs, 'ios/AppIcon.appiconset/Contents.json', render_ios_contents_json(ios_specs).bytes(), mut
		files)!

	mut cfg_updated := false
	mut cfg_path := ''
	if opts.update_config {
		cfg_path = update_vulpi_config_icons(proj_abs, out_abs)!
		cfg_updated = true
	}

	return IconGenerateResult{
		source_path:    src_abs
		source_width:   src_img.width
		source_height:  src_img.height
		output_dir:     out_abs
		files:          files
		config_updated: cfg_updated
		config_path:    cfg_path
	}
}

fn relative_icon_prefix(project_dir string, out_abs string) string {
	p := project_dir.replace('\\', '/').trim_right('/')
	o := out_abs.replace('\\', '/').trim_right('/')
	if o == p {
		return ''
	}
	if o.starts_with(p + '/') {
		return o[p.len + 1..]
	}
	return o
}

// update_vulpi_config_icons updates `bundle.icon`, `bundle.icns`, and `bundle.ico`
// inside `<project_dir>/vulpi.config.json`, preserving all existing keys.
pub fn update_vulpi_config_icons(project_dir string, out_abs string) !string {
	cfg_path := os.join_path(project_dir, 'vulpi.config.json')
	mut root := map[string]json2.Any{}
	if os.is_file(cfg_path) {
		raw := os.read_file(cfg_path)!
		decoded := json2.decode[json2.Any](raw.trim_space()) or {
			return error('cannot update vulpi.config.json: invalid JSON: ${err.msg()}')
		}
		root = decoded.as_map()
	}
	mut bundle_map := map[string]json2.Any{}
	if existing := root['bundle'] {
		bundle_map = existing.as_map()
	}
	prefix := relative_icon_prefix(project_dir, out_abs)
	icon_rel := if prefix != '' { '${prefix}/icon.png' } else { 'icon.png' }
	icns_rel := if prefix != '' { '${prefix}/icon.icns' } else { 'icon.icns' }
	ico_rel := if prefix != '' { '${prefix}/icon.ico' } else { 'icon.ico' }
	bundle_map['icon'] = json2.Any(icon_rel)
	bundle_map['icns'] = json2.Any(icns_rel)
	bundle_map['ico'] = json2.Any(ico_rel)
	root['bundle'] = json2.Any(bundle_map)

	encoded := json2.encode(json2.Any(root), prettify: true) + '\n'
	os.write_file(cfg_path, encoded)!
	return cfg_path
}

// handle_icon executes `vulpi icon <source> [--output <dir>] [--update-config] [--json]`.
pub fn handle_icon(parsed ParsedArgs) int {
	res := generate_platform_icons(
		source_path:   parsed.target
		output_dir:    parsed.out_path
		project_dir:   parsed.path
		update_config: parsed.write_files
	) or {
		eprintln('error: ${err.msg()}')
		return 1
	}
	if parsed.json {
		println('{"command":"icon","ok":true,"source":"${json_escape(res.source_path)}","width":${res.source_width},"height":${res.source_height},"output_dir":"${json_escape(res.output_dir)}","count":${res.files.len},"files":${json_string_array(res.files)},"config_updated":${res.config_updated},"config_path":"${json_escape(res.config_path)}"}')
		return 0
	}
	println('generated ${res.files.len} icon assets from ${res.source_width}x${res.source_height} PNG -> ${res.output_dir}')
	if res.config_updated {
		println('updated ${res.config_path} (bundle.icon, bundle.icns, bundle.ico)')
	}
	return 0
}
