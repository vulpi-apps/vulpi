module webview

$if darwin {
	fn C.CFEqual(a voidptr, b voidptr) bool
}

fn test_darwin_scheme_headers_match_formatted_block() {
	$if darwin {
		for fields in [
			map[string]string{},
			{
				'Content-Range': 'bytes 0-9/100'
				'Content-Type':  'application/octet-stream'
				'Cache-Control': 'private'
				'X-Empty':       ''
				'X-Link':        'https://example.org:8443'
			},
			{
				' \tX-\rName\n ': ' \nfoo\r\nbar\t'
				'\r\n ':          'ignored'
			},
			{
				'X-Label': 'café'
			},
			{
				'X:Name': 'extra colon'
			},
			{
				'X-Value': 'before\0after'
			},
		] {
			block := format_http_headers_block(fields)
			expected := C.vulpi_darwin_scheme_headers(c'text/plain', block.str)
			actual := darwin_scheme_headers('text/plain', fields)
			assert C.CFEqual(actual, expected)
		}
	}
}
