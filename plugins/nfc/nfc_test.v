module nfc

import encoding.base64
import json2
import vulpi.plugins

fn test_ndef_text_and_uri_round_trip() ! {
	records := [
		new_text_record('Hello Vulpi NFC', 'en'),
		new_uri_record('https://www.vulpi.dev/docs/nfc'),
		new_uri_record('https://example.com/tag?id=42'),
		new_mime_record('application/json', '{"ok":true}'.bytes()),
	]
	encoded := encode_ndef_message(records)!
	assert encoded.len > 0
	// Verify MB flag on first byte and SR flag for short record.
	assert (encoded[0] & 0x80) != 0
	assert (encoded[0] & 0x10) != 0

	decoded := decode_ndef_message(encoded)!
	assert decoded.len == 4
	assert decoded[0].tnf == tnf_well_known
	assert decoded[0].record_type == 'T'
	assert decoded[0].language == 'en'
	assert decoded[0].text == 'Hello Vulpi NFC'

	assert decoded[1].tnf == tnf_well_known
	assert decoded[1].record_type == 'U'
	assert decoded[1].uri == 'https://www.vulpi.dev/docs/nfc'
	// Prefix 0x02 (`https://www.`) should have compressed the URI.
	raw_uri1 := base64.decode_strict(decoded[1].payload_b64)!
	assert raw_uri1[0] == 0x02

	assert decoded[2].uri == 'https://example.com/tag?id=42'
	raw_uri2 := base64.decode_strict(decoded[2].payload_b64)!
	assert raw_uri2[0] == 0x04 // `https://`

	assert decoded[3].tnf == tnf_mime_media
	assert decoded[3].mime_type == 'application/json'
	assert base64.decode_strict(decoded[3].payload_b64)!.bytestr() == '{"ok":true}'
}

fn test_ndef_long_record_and_validation_rejects_bad_inputs() ! {
	// Long payload (> 255 bytes) uses 32-bit payload length (SR=0).
	big_text := 'A'.repeat(300)
	encoded := encode_ndef_message([new_text_record(big_text, 'es')])!
	assert (encoded[0] & 0x10) == 0
	decoded := decode_ndef_message(encoded)!
	assert decoded.len == 1
	assert decoded[0].language == 'es'
	assert decoded[0].text == big_text

	// Empty record list rejected.
	mut rejected := false
	encode_ndef_message([]) or { rejected = err is InvalidRequestError }
	assert rejected

	// NUL byte in text rejected.
	mut nul_rejected := false
	encode_ndef_message([new_text_record('bad\0text', 'en')]) or {
		nul_rejected = err is InvalidRequestError
	}
	assert nul_rejected

	// Empty URI rejected.
	mut uri_rejected := false
	encode_ndef_message([new_uri_record('')]) or { uri_rejected = err is InvalidRequestError }
	assert uri_rejected

	// Out-of-range timeout rejected.
	mut timeout_rejected := false
	validate_scan_options(NfcScanOptions{ timeout_ms: 10 }) or {
		timeout_rejected = err is InvalidRequestError
	}
	assert timeout_rejected
}

fn test_desktop_reports_unavailable_and_fails_closed() {
	set_driver_for_test(none, none, none, none)
	avail := is_available()
	$if !android && !ios {
		assert !avail.available
		assert avail.status == 'unavailable'
		assert avail.reason.contains('unavailable')

		mut scan_unsupported := false
		scan(NfcScanOptions{}) or { scan_unsupported = err is UnsupportedError }
		assert scan_unsupported

		mut write_unsupported := false
		write(NfcWriteOptions{
			records: [new_text_record('test', 'en')]
		}) or { write_unsupported = err is UnsupportedError }
		assert write_unsupported
	}
}

fn test_nfc_mock_driver_and_plugin_capabilities() ! {
	defer { set_driver_for_test(none, none, none, none) }
	set_driver_for_test(fn () NfcAvailability {
		return NfcAvailability{
			available:      true
			enabled:        true
			status:         'available'
			supports_read:  true
			supports_write: true
		}
	}, fn (_opts NfcScanOptions) !NfcTag {
		return NfcTag{
			id:        '04a1b2c3d4'
			tech_list: ['Ndef', 'IsoDep']
			writable:  true
			max_size:  512
			records:   [
				new_text_record('Vulpi Pass', 'en'),
				new_uri_record('https://vulpi.dev'),
			]
		}
	}, fn (_opts NfcWriteOptions, encoded []u8) !NfcWriteResult {
		return NfcWriteResult{
			written:       true
			bytes_written: encoded.len
			tag_id:        '04a1b2c3d4'
		}
	}, fn () !bool {
		return true
	})

	avail := is_available()
	assert avail.available && avail.status == 'available'

	tag := scan(NfcScanOptions{ timeout_ms: 5000 })!
	assert tag.id == '04a1b2c3d4'
	assert tag.records.len == 2
	assert tag.records[0].text == 'Vulpi Pass'
	assert tag.records[1].uri == 'https://vulpi.dev'

	wres := write(NfcWriteOptions{
		records: [new_uri_record('https://vulpi.dev/tap')]
	})!
	assert wres.written && wres.bytes_written > 0

	assert cancel()!

	// Plugin capability enforcement: deny-by-default then granted.
	mut denied_h := plugins.new_plugin_test_harness('main', '')
	denied_h.register(new_plugin())!
	denied_h.start()!
	mut denied := false
	denied_h.invoke('nfc.scan', '{}') or {
		denied = err.msg().contains('denied') || err.msg().contains('capability')
	}
	assert denied
	denied_h.stop()!

	mut harness := plugins.new_plugin_test_harness('main', '')
	harness.grant('nfc.is_available')
	harness.grant('nfc.scan')
	harness.grant('nfc.write')
	harness.grant('nfc.cancel')
	harness.register(new_plugin())!
	harness.start()!

	av_json := harness.invoke('nfc.is_available', '')!
	av_dec := json2.decode[NfcAvailability](av_json)!
	assert av_dec.available

	scan_json := harness.invoke('nfc.scan', '{"timeoutMs":5000}')!
	scan_dec := json2.decode[NfcTag](scan_json)!
	assert scan_dec.id == '04a1b2c3d4'

	wr_json := harness.invoke('nfc.write', '{"records":[{"text":"Hi","language":"en"}]}')!
	wr_dec := json2.decode[NfcWriteResult](wr_json)!
	assert wr_dec.written

	cn_json := harness.invoke('nfc.cancel', '')!
	assert cn_json.contains('true')
	harness.stop()!
}
