module ipc

import encoding.base64

fn test_binary_base64_matches_strict_across_padding_and_threshold() ! {
	for size in [0, 1, 189, 190, 191, 192, 193, 194, 195, 4096] {
		data := []u8{len: size, init: u8(index)}
		assert decode_binary_base64(base64.encode(data))! == data
	}
}

fn test_binary_base64_matches_strict_for_every_byte_in_full_and_final_groups() ! {
	for suffix in ['AAAA', 'AAA=', 'AA=='] {
		mut wire := ('A'.repeat(252) + suffix).bytes()
		for pos in [0, 1, 2, 3, 248, 249, 250, 251, 252, 253, 254, 255] {
			original := wire[pos]
			for value in 0 .. 256 {
				wire[pos] = u8(value)
				input := wire.bytestr()
				mut expected_error := ''
				expected := base64.decode_strict(input) or {
					expected_error = err.msg()
					[]u8{}
				}
				mut actual_error := ''
				actual := decode_binary_base64(input) or {
					actual_error = err.msg()
					[]u8{}
				}
				assert actual_error == expected_error
				assert actual == expected
			}
			wire[pos] = original
		}
	}
}

fn test_binary_base64_rejects_incomplete_large_group() {
	mut rejected := false
	decode_binary_base64('A'.repeat(257)) or { rejected = true }
	assert rejected
}
