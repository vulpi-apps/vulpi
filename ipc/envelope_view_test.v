module ipc

fn test_large_binary_envelope_preserves_metadata_and_padding() ! {
	for size in [4095, 4096, 4097] {
		payload := BinaryPayload{
			id:        'blob"\\\nα'
			mime_type: 'text/plain; charset="utf-8"'
			data:      []u8{len: size, init: u8(index)}
		}
		wire := encode_binary_envelope(payload)!
		view := binary_envelope_candidate(wire) or { panic('expected envelope candidate') }
		assert view.data_b64.len == ((size + 2) / 3) * 4
		assert decode_binary_envelope(wire, size)! == payload
	}
}

fn test_large_binary_envelope_escaped_payload_uses_json_decoder() ! {
	data := []u8{len: 3072}
	wire := encode_binary_envelope(BinaryPayload{ id: 'escaped', data: data })!
	escaped := wire.replace_once('AAAA', '\\u0041AAA')
	assert binary_envelope_candidate(escaped) != none
	assert decode_binary_envelope(escaped, data.len)!.data == data
}

fn test_large_binary_envelope_extra_fields_use_json_decoder() ! {
	data := []u8{len: 3072}
	wire := encode_binary_envelope(BinaryPayload{ id: 'extended', data: data })!
	extended := wire[..wire.len - 1] + ',"extra":"test"}'
	assert binary_envelope_candidate(extended) != none
	assert decode_binary_envelope(extended, data.len)!.data == data
}

fn test_large_binary_envelope_does_not_accept_invalid_base64() ! {
	wire := encode_binary_envelope(BinaryPayload{ id: 'bad', data: []u8{len: 4096} })!
	mut rejected := false
	decode_binary_envelope(wire.replace_once('AAAA', 'AA!A'), 4096) or {
		rejected = err.msg().contains('invalid base64')
	}
	assert rejected
}

fn test_large_binary_envelope_checks_declared_size() ! {
	wire := encode_binary_envelope(BinaryPayload{ id: 'bad', data: []u8{len: 4096} })!
	mut rejected := false
	decode_binary_envelope(wire.replace_once('4096', '4095'), 4096) or {
		rejected = err.msg().contains('size mismatch')
	}
	assert rejected
}

fn test_large_binary_envelope_rejects_malformed_suffix_as_json() ! {
	wire := encode_binary_envelope(BinaryPayload{ id: 'bad', data: []u8{len: 3072} })!
	malformed := wire[..wire.len - 1] + ',"extra" "test"}'
	assert binary_envelope_candidate(malformed) != none
	mut rejected := false
	decode_binary_envelope(malformed, 3072) or {
		rejected = err.msg().contains('invalid binary envelope JSON')
	}
	assert rejected
}

fn test_large_binary_envelope_fallback_checks_decoded_limit() ! {
	wire := encode_binary_envelope(BinaryPayload{ id: 'escaped', data: []u8{len: 3072} })!
	escaped := wire.replace_once('3072', '0').replace_once('AAAA', '\\u0041AAA')
	mut rejected := false
	decode_binary_envelope(escaped, 3071) or {
		rejected = err.msg().contains('decoded binary payload 3072 exceeds max_bytes 3071')
	}
	assert rejected
}
