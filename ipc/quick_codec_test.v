module ipc

import quick

struct IpcCase {
	id      string
	command string
	payload string
}

struct IpcCaseGenerator {
mut:
	str_gen quick.StringGenerator = quick.StringGenerator{
		max_len: 48
	}
}

fn (mut g IpcCaseGenerator) generate(mut rng quick.Rng) IpcCase {
	// Prefix id and command with non-whitespace ASCII so they are always valid non-empty fields.
	id := 'id-' + g.str_gen.generate(mut rng)
	cmd := 'cmd.' + g.str_gen.generate(mut rng)
	payload := g.str_gen.generate(mut rng)
	return IpcCase{
		id:      id
		command: cmd
		payload: payload
	}
}

fn (mut g IpcCaseGenerator) render(v IpcCase) string {
	return 'IpcCase{id:${v.id.len}B, cmd:${v.command.len}B, payload:${v.payload.len}B}'
}

fn test_quick_message_codec_roundtrip_and_encode_append_parity() {
	mut g := IpcCaseGenerator{}
	quick.check[IpcCase](mut g, fn (c IpcCase) bool {
		msg := new_message(c.id, c.command, c.payload)
		wire := encode_message(msg)
		mut dst := []u8{}
		encode_message_append(msg, mut dst)
		if dst.bytestr() != wire {
			return false
		}
		decoded := decode_message(wire, default_max_message_bytes) or { return false }
		if decoded.id != msg.id || decoded.command != msg.command || decoded.payload != msg.payload {
			return false
		}
		// Wire JSON must never populate trusted native window/origin fields.
		if decoded.window != '' || decoded.origin != '' {
			return false
		}
		return true
	}, quick.Config{
		seed:      2026
		max_count: 250
	}) or { panic(err.msg()) }
}

fn test_quick_binary_envelope_roundtrip() {
	mut g := quick.StringGenerator{
		max_len: 128
	}
	quick.check(mut g, fn (s string) bool {
		data := s.bytes()
		payload := BinaryPayload{
			id:        'bin-1'
			mime_type: 'application/octet-stream'
			data:      data
		}
		wire := encode_binary_envelope(payload) or { return false }
		decoded := decode_binary_envelope(wire, default_max_binary_bytes) or { return false }
		if decoded.id != payload.id || decoded.mime_type != payload.mime_type {
			return false
		}
		if decoded.data != payload.data {
			return false
		}
		req_wire := encode_binary_request(BinaryRequest{
			id:        'req-bin'
			mime_type: 'application/octet-stream'
			headers:   {
				'X-Test': 'ok'
			}
			args_json: '{"ok":true}'
			data:      data
		}) or { return false }
		req_dec := decode_binary_request(req_wire, default_max_binary_bytes) or { return false }
		return req_dec.data == data && req_dec.headers['X-Test'] == 'ok'
	}, quick.Config{
		seed:      9001
		max_count: 150
	}) or { panic(err.msg()) }
}
