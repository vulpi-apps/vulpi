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

fn test_darwin_scheme_gate_hold_content_range_and_async_reply() ! {
	$if darwin {
		mut reg := new_protocol_registry()
		reg.register_scheme_handler_async('dezapp', fn (req ProtocolRequest, mut responder SchemeResponder) {
			responder.reply(ProtocolResponse{
				status:    200
				mime_type: 'application/octet-stream'
				body:      '0123456789ABCDEF'.bytes()
			})
		})!
		mut gate := reg.set_webview_scheme_gate(42, 'dezapp', true)
		gate.set_compiling(3000)

		mut done := chan ProtocolResponse{cap: 1}
		mut err_ch := chan string{cap: 1}
		mut responder := new_scheme_responder(fn [done] (resp ProtocolResponse) {
			done <- resp
		}, fn [err_ch] (reason string) {
			err_ch <- reason
		})
		reg.resolve_request_async(ProtocolRequest{
			uri:        'dezapp://localhost/media.bin'
			method:     'GET'
			range:      'bytes=4-7'
			webview_id: 42
		}, mut responder)

		// Opening view 42's gate releases the held async scheme request without 503.
		reg.mark_webview_scheme_ready(42, 'dezapp')
		resp := <-done
		assert resp.status == 206
		assert resp.body.bytestr() == '4567'
		assert resp.headers['Content-Range'] == 'bytes 4-7/16'
		assert resp.headers['Access-Control-Expose-Headers'] == 'Content-Range, Accept-Ranges, Content-Length, Content-Type, X-Vulpi-Error-Code'
		hdr_dict := darwin_scheme_headers(resp.mime_type, resp.headers)
		assert hdr_dict != unsafe { nil }
	}
}
