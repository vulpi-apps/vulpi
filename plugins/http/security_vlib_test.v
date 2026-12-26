module http

import compress.gzip
import x.secret

fn test_decompress_body_bytes_blocks_gzip_bomb() {
	// 1 MiB of zeros compresses to ~1 KiB; bounded decompression must reject it
	// immediately when limit is 4096 bytes.
	plain := []u8{len: 1024 * 1024, init: u8(0)}
	compressed := gzip.compress(plain)!
	assert compressed.len < 4096

	if _ := decompress_body_bytes('gzip', compressed, 4096) {
		assert false, 'expected bounded gzip decompression to reject 1 MiB bomb under 4096 limit'
	} else {
		assert err.msg().contains('exceeds max_bytes 4096')
	}

	// Normal payload within limit succeeds.
	small := 'hello bounded gzip world'.bytes()
	small_gz := gzip.compress(small)!
	out := decompress_body_bytes('gzip', small_gz, 4096)!
	assert out == small
}

fn test_simd_find_header_end_edge_cases() {
	assert find_header_end([]u8{}) == none
	assert find_header_end('\r\n\r'.bytes()) == none
	assert find_header_end('\r\n\r\n'.bytes())? == 0

	// Short (<16 bytes) and exact 16-byte SIMD boundary.
	short_hdr := 'HTTP/1.1 200\r\n\r\nbody'.bytes()
	assert find_header_end(short_hdr)? == 12

	exact_16 := '0123456789abcdef\r\n\r\nbody'.bytes()
	assert find_header_end(exact_16)? == 16

	// Embedded single CR decoys across multiple 16-byte SIMD lanes.
	long_hdr := ('HTTP/1.1 200 OK\r\n' + 'X-Pad: aaaaaaaaaaaaaaaa\r\n' +
		'X-Decoy: bbb\rccc\r\n' + 'Content-Length: 4\r\n\r\n1234').bytes()
	idx := find_header_end(long_hdr)?
	assert long_hdr[idx..idx + 4].bytestr() == '\r\n\r\n'
	assert long_hdr[idx + 4..].bytestr() == '1234'

	// Missing terminator across >32 bytes.
	no_end := 'HTTP/1.1 200 OK\r\nHeader-One: value1\r\nHeader-Two: value2\r\n'.bytes()
	assert find_header_end(no_end) == none
}

fn test_secret_redaction_in_proxy_and_parsed_url() {
	ep := parse_proxy_url_with_source('http://alice:super-secret-pass@127.0.0.1:8080', '')!
	ep_str := '${ep}'
	assert !ep_str.contains('super-secret-pass')
	assert ep_str.contains(secret.redacted_marker)
	assert proxy_auth_header_value(ep).starts_with('Basic ')

	parsed := parse_http_url_with_options('https://bob:top-secret-pw@example.com/path', false, true)!
	parsed_str := '${parsed}'
	assert !parsed_str.contains('top-secret-pw')
	assert parsed_str.contains(secret.redacted_marker)
	assert secret.reveal(parsed.basic_auth).starts_with('Basic ')
}
