// Module vulpi.plugins.nfc provides native mobile NFC NDEF tag reading and
// writing (`is_available`, `scan`, `write`, `cancel`) backed by Android
// `NfcAdapter` (`IsoDep`/`Ndef`/`NdefFormatable`) and iOS `CoreNFC`
// (`NFCNDEFReaderSession`), reporting unavailable / failing closed on desktop.
module nfc

import encoding.base64
import json2
import sync
import vulpi.ipc
import vulpi.plugins

// max_ndef_payload_bytes bounds single NDEF message writes to 64 KiB.
pub const max_ndef_payload_bytes = 65536

// min_timeout_ms is the minimum scan/write timeout in milliseconds.
pub const min_timeout_ms = 500

// max_timeout_ms is the maximum scan/write timeout in milliseconds.
pub const max_timeout_ms = 120_000

// default_timeout_ms is the default scan/write timeout in milliseconds.
pub const default_timeout_ms = 30_000

// tnf_empty is the NFC Forum Type Name Format for an empty record.
pub const tnf_empty = u8(0x00)

// tnf_well_known is the NFC Forum Type Name Format for RTD well-known types ('T', 'U').
pub const tnf_well_known = u8(0x01)

// tnf_mime_media is the NFC Forum Type Name Format for RFC 2046 MIME media types.
pub const tnf_mime_media = u8(0x02)

// tnf_absolute_uri is the NFC Forum Type Name Format for RFC 3986 absolute URIs.
pub const tnf_absolute_uri = u8(0x03)

// tnf_external is the NFC Forum Type Name Format for NFC Forum external types.
pub const tnf_external = u8(0x04)

// tnf_unknown is the NFC Forum Type Name Format for unknown payload types.
pub const tnf_unknown = u8(0x05)

// ndef_uri_prefixes maps NFC Forum URI Record Type Definition prefix codes (0x00..0x23).
const ndef_uri_prefixes = [
	'',
	'http://www.',
	'https://www.',
	'http://',
	'https://',
	'tel:',
	'mailto:',
	'ftp://anonymous:anonymous@',
	'ftp://ftp.',
	'ftps://',
	'sftp://',
	'smb://',
	'nfs://',
	'ftp://',
	'dav://',
	'news:',
	'telnet://',
	'imap:',
	'rtsp://',
	'urn:',
	'pop:',
	'sip:',
	'sips:',
	'tftp:',
	'btspp://',
	'btl2cap://',
	'btgoep://',
	'tcpobex://',
	'irdaobex://',
	'file://',
	'urn:epc:id:',
	'urn:epc:tag:',
	'urn:epc:pat:',
	'urn:epc:raw:',
	'urn:epc:',
	'urn:nfc:',
]

// NdefRecord represents a single NFC Data Exchange Format (NDEF) record.
pub struct NdefRecord {
pub:
	// tnf is the 3-bit NFC Forum Type Name Format (0=empty, 1=well-known, 2=mime, 3=absolute-uri, 4=external, 5=unknown).
	tnf u8 = tnf_well_known
	// record_type is the RTD type string (for example `'T'` for text, `'U'` for URI, or a MIME type).
	record_type string
	// id is an optional record identifier string.
	id string
	// payload_b64 is the base64-encoded raw NDEF payload bytes.
	payload_b64 string
	// text holds decoded UTF-8 text for well-known `'T'` records.
	text string
	// language holds the IANA language code (default `'en'`) for well-known `'T'` records.
	language string = 'en'
	// uri holds the full URI string for well-known `'U'` or absolute-URI records.
	uri string
	// mime_type holds the MIME media type for TNF 2 records.
	mime_type string
}

// NfcAvailability reports device NFC hardware and OS reader availability.
pub struct NfcAvailability {
pub:
	// available is true when NFC hardware is present and enabled for tag operations.
	available bool
	// enabled is true when the OS NFC radio is currently switched on.
	enabled bool
	// status is `'available'`, `'disabled'`, or `'unavailable'`.
	status string = 'unavailable'
	// supports_read is true when NDEF tag reading is supported on this host.
	supports_read bool
	// supports_write is true when NDEF tag writing is supported on this host.
	supports_write bool
	// reason explains why NFC is disabled or unavailable when `available` is false.
	reason string
}

// NfcScanOptions configures an interactive NFC tag scan session.
pub struct NfcScanOptions {
pub:
	// timeout_ms bounds how long the native reader waits for a tag (500..120000 ms).
	timeout_ms int = default_timeout_ms
	// alert_message is the user-visible prompt shown by iOS CoreNFC sheets.
	alert_message string = 'Hold your device near an NFC tag'
	// keep_session_open requests keeping the native reader session open after a read where supported.
	keep_session_open bool
	// kind selects `'ndef'` (default) or `'iso_dep'` tag discovery.
	kind string = 'ndef'
}

// NfcTag describes a discovered NFC tag and its decoded NDEF records.
pub struct NfcTag {
pub:
	// id is the hex-encoded tag UID when exposed by the OS.
	id string
	// tech_list lists detected tag technologies (for example `['Ndef', 'IsoDep']`).
	tech_list []string
	// writable reports whether the tag accepts NDEF writes.
	writable bool
	// max_size reports the maximum writable NDEF byte capacity of the tag.
	max_size int
	// records holds the decoded NDEF records read from the tag.
	records []NdefRecord
}

// NfcWriteOptions configures an NDEF tag write operation.
pub struct NfcWriteOptions {
pub:
	// records is the non-empty list of NDEF records to encode and write.
	records []NdefRecord
	// timeout_ms bounds how long the native writer waits for a tag (500..120000 ms).
	timeout_ms int = default_timeout_ms
	// alert_message is the user-visible prompt shown by iOS CoreNFC sheets.
	alert_message string = 'Hold your device near an NFC tag to write'
	// make_read_only permanently locks the tag as read-only after writing when supported.
	make_read_only bool
}

// NfcWriteResult describes the outcome of writing an NDEF message to a tag.
pub struct NfcWriteResult {
pub:
	// written is true when the NDEF message was committed to the tag.
	written bool
	// bytes_written is the encoded NDEF message byte length written to the tag.
	bytes_written int
	// tag_id is the hex-encoded UID of the written tag when exposed by the OS.
	tag_id string
}

// UnsupportedError is returned when NFC hardware or OS APIs are unavailable.
pub struct UnsupportedError {
	Error
pub:
	// message describes why NFC is unavailable.
	message string
}

// msg returns the UnsupportedError message.
pub fn (e UnsupportedError) msg() string {
	return e.message
}

// InvalidRequestError is returned when NFC scan/write parameters or NDEF records are invalid.
pub struct InvalidRequestError {
	Error
pub:
	// message describes the validation failure.
	message string
}

// msg returns the InvalidRequestError message.
pub fn (e InvalidRequestError) msg() string {
	return e.message
}

// NfcIoError is returned when an OS NFC session fails, times out, or is cancelled.
pub struct NfcIoError {
	Error
pub:
	// message describes the native NFC I/O error.
	message string
}

// msg returns the NfcIoError message.
pub fn (e NfcIoError) msg() string {
	return e.message
}

// NfcAvailFn abstracts native availability checks for deterministic unit tests.
pub type NfcAvailFn = fn () NfcAvailability

// NfcScanFn abstracts native NFC scan execution for deterministic unit tests.
pub type NfcScanFn = fn (opts NfcScanOptions) !NfcTag

// NfcWriteFn abstracts native NFC write execution for deterministic unit tests.
pub type NfcWriteFn = fn (opts NfcWriteOptions, encoded []u8) !NfcWriteResult

// NfcCancelFn abstracts native NFC session cancellation for deterministic unit tests.
pub type NfcCancelFn = fn () !bool

struct NfcHookState {
mut:
	mu        sync.Mutex
	avail_fn  ?NfcAvailFn
	scan_fn   ?NfcScanFn
	write_fn  ?NfcWriteFn
	cancel_fn ?NfcCancelFn
}

const g_nfc_state = &NfcHookState{}

// set_driver_for_test installs or clears mock NFC driver callbacks (pass `none` to restore defaults).
pub fn set_driver_for_test(avail_fn ?NfcAvailFn, scan_fn ?NfcScanFn, write_fn ?NfcWriteFn, cancel_fn ?NfcCancelFn) {
	mut st := unsafe { g_nfc_state }
	st.mu.lock()
	st.avail_fn = avail_fn
	st.scan_fn = scan_fn
	st.write_fn = write_fn
	st.cancel_fn = cancel_fn
	st.mu.unlock()
}

// new_text_record constructs an NFC Forum well-known Text ('T') NDEF record.
pub fn new_text_record(text string, language string) NdefRecord {
	lang := if language.trim_space() != '' { language.trim_space() } else { 'en' }
	return NdefRecord{
		tnf:         tnf_well_known
		record_type: 'T'
		text:        text
		language:    lang
	}
}

// new_uri_record constructs an NFC Forum well-known URI ('U') NDEF record.
pub fn new_uri_record(uri string) NdefRecord {
	return NdefRecord{
		tnf:         tnf_well_known
		record_type: 'U'
		uri:         uri
	}
}

// new_mime_record constructs an RFC 2046 MIME media (TNF 2) NDEF record.
pub fn new_mime_record(mime_type string, data []u8) NdefRecord {
	return NdefRecord{
		tnf:         tnf_mime_media
		record_type: mime_type
		mime_type:   mime_type
		payload_b64: base64.encode(data)
	}
}

// validate_scan_options validates and normalizes `opts`.
pub fn validate_scan_options(opts NfcScanOptions) !NfcScanOptions {
	timeout := if opts.timeout_ms == 0 { default_timeout_ms } else { opts.timeout_ms }
	if timeout < min_timeout_ms || timeout > max_timeout_ms {
		return InvalidRequestError{
			message: 'nfc: timeout_ms must be between ${min_timeout_ms} and ${max_timeout_ms}'
		}
	}
	alert := if opts.alert_message.trim_space() != '' {
		opts.alert_message.trim_space()
	} else {
		'Hold your device near an NFC tag'
	}
	if alert.contains('\0') || alert.len > 256 {
		return InvalidRequestError{
			message: 'nfc: alert_message contains NUL or exceeds 256 bytes'
		}
	}
	kind := if opts.kind.trim_space() != '' { opts.kind.trim_space().to_lower() } else { 'ndef' }
	if kind !in ['ndef', 'iso_dep'] {
		return InvalidRequestError{
			message: 'nfc: unsupported scan kind "${kind}" (want ndef or iso_dep)'
		}
	}
	return NfcScanOptions{
		timeout_ms:        timeout
		alert_message:     alert
		keep_session_open: opts.keep_session_open
		kind:              kind
	}
}

// validate_write_options validates `opts` and returns the normalized options plus
// encoded NDEF binary message bytes.
pub fn validate_write_options(opts NfcWriteOptions) !(NfcWriteOptions, []u8) {
	if opts.records.len == 0 {
		return InvalidRequestError{
			message: 'nfc: write requires at least one NDEF record'
		}
	}
	timeout := if opts.timeout_ms == 0 { default_timeout_ms } else { opts.timeout_ms }
	if timeout < min_timeout_ms || timeout > max_timeout_ms {
		return InvalidRequestError{
			message: 'nfc: timeout_ms must be between ${min_timeout_ms} and ${max_timeout_ms}'
		}
	}
	alert := if opts.alert_message.trim_space() != '' {
		opts.alert_message.trim_space()
	} else {
		'Hold your device near an NFC tag to write'
	}
	if alert.contains('\0') || alert.len > 256 {
		return InvalidRequestError{
			message: 'nfc: alert_message contains NUL or exceeds 256 bytes'
		}
	}
	encoded := encode_ndef_message(opts.records)!
	if encoded.len > max_ndef_payload_bytes {
		return InvalidRequestError{
			message: 'nfc: encoded NDEF message exceeds ${max_ndef_payload_bytes} bytes'
		}
	}
	return NfcWriteOptions{
		records:        opts.records
		timeout_ms:     timeout
		alert_message:  alert
		make_read_only: opts.make_read_only
	}, encoded
}

fn resolve_ndef_record_parts(rec NdefRecord) !(u8, []u8, []u8, []u8) {
	if rec.id.contains('\0') || rec.id.len > 255 {
		return InvalidRequestError{
			message: 'nfc: NDEF record id contains NUL or exceeds 255 bytes'
		}
	}
	id_bytes := rec.id.bytes()

	mut tnf := rec.tnf
	mut rtype := rec.record_type.trim_space()

	// Infer TNF/type from convenience fields when caller omits them.
	if rtype == '' {
		if rec.uri != '' {
			tnf = tnf_well_known
			rtype = 'U'
		} else if rec.mime_type != '' {
			tnf = tnf_mime_media
			rtype = rec.mime_type.trim_space()
		} else if rec.text != '' {
			tnf = tnf_well_known
			rtype = 'T'
		}
	}

	if tnf > 0x07 {
		return InvalidRequestError{
			message: 'nfc: invalid NDEF TNF ${tnf}'
		}
	}

	if tnf == tnf_empty {
		return tnf_empty, []u8{}, []u8{}, []u8{}
	}

	if tnf == tnf_well_known && rtype == 'T' {
		if rec.text.contains('\0') || rec.language.contains('\0') {
			return InvalidRequestError{
				message: 'nfc: NDEF text record contains NUL byte'
			}
		}
		lang := if rec.language.trim_space() != '' { rec.language.trim_space() } else { 'en' }
		if lang.len > 63 {
			return InvalidRequestError{
				message: 'nfc: NDEF text language code exceeds 63 bytes'
			}
		}
		mut payload := []u8{cap: 1 + lang.len + rec.text.len}
		payload << u8(lang.len & 0x3f) // UTF-8 flag bit 7 = 0
		payload << lang.bytes()
		payload << rec.text.bytes()
		return tnf_well_known, 'T'.bytes(), id_bytes, payload
	}

	if tnf == tnf_well_known && rtype == 'U' {
		uri := rec.uri.trim_space()
		if uri == '' || uri.contains('\0') {
			return InvalidRequestError{
				message: 'nfc: NDEF URI record requires a non-empty NUL-free uri'
			}
		}
		mut prefix_code := u8(0x00)
		mut remainder := uri
		// Match longest prefix first (for example `https://www.` before `https://`).
		mut best_len := 0
		for idx, pref in ndef_uri_prefixes {
			if idx == 0 || pref.len == 0 {
				continue
			}
			if uri.starts_with(pref) && pref.len > best_len {
				best_len = pref.len
				prefix_code = u8(idx)
				remainder = uri[pref.len..]
			}
		}
		mut payload := []u8{cap: 1 + remainder.len}
		payload << prefix_code
		payload << remainder.bytes()
		return tnf_well_known, 'U'.bytes(), id_bytes, payload
	}

	if rtype == '' && tnf == tnf_mime_media {
		rtype = rec.mime_type.trim_space()
	}
	if rtype.contains('\0') || rtype.len > 255 {
		return InvalidRequestError{
			message: 'nfc: NDEF record type contains NUL or exceeds 255 bytes'
		}
	}
	mut payload := []u8{}
	if rec.payload_b64 != '' {
		payload = base64.decode_strict(rec.payload_b64) or {
			return InvalidRequestError{
				message: 'nfc: invalid base64 payload_b64: ${err.msg()}'
			}
		}
	} else if rec.text != '' {
		payload = rec.text.bytes()
	} else if rec.uri != '' {
		payload = rec.uri.bytes()
	}
	return tnf, rtype.bytes(), id_bytes, payload
}

// encode_ndef_message encodes `records` into a binary NFC Forum NDEF message.
pub fn encode_ndef_message(records []NdefRecord) ![]u8 {
	if records.len == 0 {
		return InvalidRequestError{
			message: 'nfc: cannot encode empty NDEF record list'
		}
	}
	mut out := []u8{}
	for idx, rec in records {
		tnf, type_bytes, id_bytes, payload := resolve_ndef_record_parts(rec)!
		mut header := tnf & 0x07
		if idx == 0 {
			header |= 0x80 // MB (Message Begin)
		}
		if idx == records.len - 1 {
			header |= 0x40 // ME (Message End)
		}
		short_record := payload.len <= 255
		if short_record {
			header |= 0x10 // SR (Short Record)
		}
		has_id := id_bytes.len > 0
		if has_id {
			header |= 0x08 // IL (ID Length present)
		}
		out << header
		out << u8(type_bytes.len)
		if short_record {
			out << u8(payload.len)
		} else {
			plen := u32(payload.len)
			out << u8((plen >> 24) & 0xff)
			out << u8((plen >> 16) & 0xff)
			out << u8((plen >> 8) & 0xff)
			out << u8(plen & 0xff)
		}
		if has_id {
			out << u8(id_bytes.len)
		}
		out << type_bytes
		out << id_bytes
		out << payload
	}
	if out.len > max_ndef_payload_bytes {
		return InvalidRequestError{
			message: 'nfc: encoded NDEF message exceeds ${max_ndef_payload_bytes} bytes'
		}
	}
	return out
}

// decode_ndef_message parses a binary NFC Forum NDEF message into `NdefRecord` entries.
pub fn decode_ndef_message(raw []u8) ![]NdefRecord {
	if raw.len == 0 {
		return []NdefRecord{}
	}
	mut records := []NdefRecord{}
	mut pos := 0
	for pos < raw.len {
		if pos + 3 > raw.len {
			return InvalidRequestError{
				message: 'nfc: truncated NDEF record header at offset ${pos}'
			}
		}
		header := raw[pos]
		pos++
		me := (header & 0x40) != 0
		sr := (header & 0x10) != 0
		il := (header & 0x08) != 0
		tnf := header & 0x07

		type_len := int(raw[pos])
		pos++
		mut payload_len := 0
		if sr {
			if pos >= raw.len {
				return InvalidRequestError{
					message: 'nfc: truncated short NDEF payload length'
				}
			}
			payload_len = int(raw[pos])
			pos++
		} else {
			if pos + 4 > raw.len {
				return InvalidRequestError{
					message: 'nfc: truncated 32-bit NDEF payload length'
				}
			}
			payload_len = int((u32(raw[pos]) << 24) | (u32(raw[pos + 1]) << 16) | (u32(raw[pos + 2]) << 8) | u32(raw[pos + 3]))
			pos += 4
		}
		mut id_len := 0
		if il {
			if pos >= raw.len {
				return InvalidRequestError{
					message: 'nfc: truncated NDEF id length'
				}
			}
			id_len = int(raw[pos])
			pos++
		}
		if payload_len < 0 || pos + type_len + id_len + payload_len > raw.len {
			return InvalidRequestError{
				message: 'nfc: NDEF record bounds exceed message length'
			}
		}
		type_bytes := raw[pos..pos + type_len]
		pos += type_len
		id_bytes := raw[pos..pos + id_len]
		pos += id_len
		payload := raw[pos..pos + payload_len]
		pos += payload_len

		rtype := type_bytes.bytestr()
		rec_id := id_bytes.bytestr()
		mut text := ''
		mut lang := ''
		mut uri := ''
		mut mime := ''
		if tnf == tnf_well_known && rtype == 'T' && payload.len >= 1 {
			lang_len := int(payload[0] & 0x3f)
			if 1 + lang_len <= payload.len {
				lang = payload[1..1 + lang_len].bytestr()
				text = payload[1 + lang_len..].bytestr()
			}
		} else if tnf == tnf_well_known && rtype == 'U' && payload.len >= 1 {
			code := int(payload[0])
			pref := if code >= 0 && code < ndef_uri_prefixes.len {
				ndef_uri_prefixes[code]
			} else {
				''
			}
			uri = pref + payload[1..].bytestr()
		} else if tnf == tnf_mime_media {
			mime = rtype
		} else if tnf == tnf_absolute_uri {
			uri = rtype
		}

		records << NdefRecord{
			tnf:         tnf
			record_type: rtype
			id:          rec_id
			payload_b64: base64.encode(payload)
			text:        text
			language:    lang
			uri:         uri
			mime_type:   mime
		}
		if me {
			break
		}
	}
	return records
}

// is_available queries whether NFC hardware is present and enabled.
// Unsupported devices and desktop hosts report `status: 'unavailable'`.
pub fn is_available() NfcAvailability {
	mut st := unsafe { g_nfc_state }
	st.mu.lock()
	hook := st.avail_fn
	st.mu.unlock()
	if f := hook {
		return f()
	}
	$if android {
		rc := unsafe { C.vulpi_nfc_android_available() }
		return match rc {
			1 {
				NfcAvailability{
					available:      true
					enabled:        true
					status:         'available'
					supports_read:  true
					supports_write: true
				}
			}
			2 {
				NfcAvailability{
					available:      false
					enabled:        false
					status:         'disabled'
					supports_read:  true
					supports_write: true
					reason:         'NFC adapter is turned off in Android Settings'
				}
			}
			else {
				NfcAvailability{
					available:      false
					enabled:        false
					status:         'unavailable'
					supports_read:  false
					supports_write: false
					reason:         'unavailable: this device does not have NFC hardware'
				}
			}
		}
	} $else $if ios {
		rc := unsafe { C.vulpi_nfc_ios_available() }
		return match rc {
			1 {
				NfcAvailability{
					available:      true
					enabled:        true
					status:         'available'
					supports_read:  true
					supports_write: true
				}
			}
			else {
				NfcAvailability{
					available:      false
					enabled:        false
					status:         'unavailable'
					supports_read:  false
					supports_write: false
					reason:         'unavailable: CoreNFC reading is unavailable on this iOS device'
				}
			}
		}
	} $else {
		return NfcAvailability{
			available:      false
			enabled:        false
			status:         'unavailable'
			supports_read:  false
			supports_write: false
			reason:         'unavailable: NFC tag reading and writing are only supported on Android and iOS'
		}
	}
}

// scan opens a native NFC reader session and waits for an NDEF tag.
pub fn scan(opts NfcScanOptions) !NfcTag {
	clean := validate_scan_options(opts)!
	mut st := unsafe { g_nfc_state }
	st.mu.lock()
	hook := st.scan_fn
	st.mu.unlock()
	if f := hook {
		return f(clean)!
	}
	$if android {
		mut buf := []u8{len: 65536}
		rc := unsafe {
			C.vulpi_nfc_android_scan(clean.timeout_ms, &char(clean.kind.str), &char(buf.data),
				buf.len)
		}
		raw := unsafe { cstring_to_vstring(&char(buf.data)) }
		if rc != 1 {
			msg := if raw.trim_space() != '' { raw.trim_space() } else { 'NFC scan failed' }
			if msg.contains('unavailable') {
				return UnsupportedError{
					message: 'nfc: ${msg}'
				}
			}
			return NfcIoError{
				message: 'nfc: ${msg}'
			}
		}
		return parse_native_scan_json(raw)!
	} $else $if ios {
		mut buf := []u8{len: 65536}
		rc := unsafe {
			C.vulpi_nfc_ios_scan(&char(clean.alert_message.str), clean.timeout_ms, &char(buf.data),
				buf.len)
		}
		raw := unsafe { cstring_to_vstring(&char(buf.data)) }
		if rc != 1 {
			msg := if raw.trim_space() != '' { raw.trim_space() } else { 'CoreNFC scan failed' }
			if msg.contains('unavailable') {
				return UnsupportedError{
					message: 'nfc: ${msg}'
				}
			}
			return NfcIoError{
				message: 'nfc: ${msg}'
			}
		}
		return parse_native_scan_json(raw)!
	} $else {
		return UnsupportedError{
			message: 'nfc: unavailable (NFC tag reading is only supported on Android and iOS)'
		}
	}
}

// write encodes `opts.records` as NDEF and writes them to a nearby NFC tag.
pub fn write(opts NfcWriteOptions) !NfcWriteResult {
	clean, encoded := validate_write_options(opts)!
	mut st := unsafe { g_nfc_state }
	st.mu.lock()
	hook := st.write_fn
	st.mu.unlock()
	if f := hook {
		return f(clean, encoded)!
	}
	$if android {
		mut buf := []u8{len: 4096}
		rc := unsafe {
			C.vulpi_nfc_android_write(encoded.data, encoded.len, clean.timeout_ms,
				if clean.make_read_only { 1 } else { 0 }, &char(buf.data), buf.len)
		}
		raw := unsafe { cstring_to_vstring(&char(buf.data)) }
		if rc != 1 {
			msg := if raw.trim_space() != '' { raw.trim_space() } else { 'NFC write failed' }
			if msg.contains('unavailable') {
				return UnsupportedError{
					message: 'nfc: ${msg}'
				}
			}
			return NfcIoError{
				message: 'nfc: ${msg}'
			}
		}
		return parse_native_write_json(raw, encoded.len)!
	} $else $if ios {
		mut buf := []u8{len: 4096}
		rc := unsafe {
			C.vulpi_nfc_ios_write(encoded.data, encoded.len, &char(clean.alert_message.str),
				clean.timeout_ms, if clean.make_read_only { 1 } else { 0 }, &char(buf.data),
				buf.len)
		}
		raw := unsafe { cstring_to_vstring(&char(buf.data)) }
		if rc != 1 {
			msg := if raw.trim_space() != '' { raw.trim_space() } else { 'CoreNFC write failed' }
			if msg.contains('unavailable') {
				return UnsupportedError{
					message: 'nfc: ${msg}'
				}
			}
			return NfcIoError{
				message: 'nfc: ${msg}'
			}
		}
		return parse_native_write_json(raw, encoded.len)!
	} $else {
		return UnsupportedError{
			message: 'nfc: unavailable (NFC tag writing is only supported on Android and iOS)'
		}
	}
}

// cancel aborts any active native NFC scan or write session.
pub fn cancel() !bool {
	mut st := unsafe { g_nfc_state }
	st.mu.lock()
	hook := st.cancel_fn
	st.mu.unlock()
	if f := hook {
		return f()!
	}
	$if android {
		return unsafe { C.vulpi_nfc_android_cancel() } != 0
	} $else $if ios {
		return unsafe { C.vulpi_nfc_ios_cancel() } != 0
	} $else {
		return false
	}
}

struct NativeScanWire {
	id       string
	tech     []string
	writable bool
	max_size int
	ndef_b64 string
}

fn parse_native_scan_json(raw string) !NfcTag {
	wire := json2.decode[NativeScanWire](raw.trim_space()) or {
		return NfcIoError{
			message: 'nfc: invalid native scan response: ${err.msg()}'
		}
	}
	mut records := []NdefRecord{}
	if wire.ndef_b64.trim_space() != '' {
		bytes := base64.decode_strict(wire.ndef_b64.trim_space()) or {
			return NfcIoError{
				message: 'nfc: invalid base64 NDEF payload from native reader'
			}
		}
		records = decode_ndef_message(bytes)!
	}
	return NfcTag{
		id:        wire.id
		tech_list: wire.tech
		writable:  wire.writable
		max_size:  wire.max_size
		records:   records
	}
}

fn parse_native_write_json(raw string, expected_bytes int) !NfcWriteResult {
	trimmed := raw.trim_space()
	if trimmed == '' || trimmed == 'ok' {
		return NfcWriteResult{
			written:       true
			bytes_written: expected_bytes
		}
	}
	res := json2.decode[NfcWriteResult](trimmed) or {
		return NfcWriteResult{
			written:       true
			bytes_written: expected_bytes
		}
	}
	return NfcWriteResult{
		written:       res.written
		bytes_written: if res.bytes_written > 0 { res.bytes_written } else { expected_bytes }
		tag_id:        res.tag_id
	}
}

// NfcPlugin implements `vulpi.plugins.Plugin` for mobile NFC tag reading and writing.
pub struct NfcPlugin {
mut:
	ctx         plugins.PluginContext
	initialized bool
}

// new_plugin constructs an `NfcPlugin`.
pub fn new_plugin() NfcPlugin {
	return NfcPlugin{}
}

// manifest returns the capability manifest for `vulpi.plugins.nfc`.
pub fn (p NfcPlugin) manifest() plugins.Manifest {
	_ = p
	return plugins.Manifest{
		name:         'nfc'
		version:      '0.1.0'
		capabilities: ['nfc.is_available', 'nfc.scan', 'nfc.write', 'nfc.cancel']
		trusted:      true
		description:  'Mobile NFC NDEF tag reading and writing via Android NfcAdapter and iOS CoreNFC'
	}
}

// init initializes `NfcPlugin` with its capability-scoped `PluginContext`.
pub fn (mut p NfcPlugin) init(mut ctx plugins.PluginContext) ! {
	p.ctx = ctx
	p.initialized = true
}

// register_commands registers `nfc.is_available`, `nfc.scan`, `nfc.write`, and `nfc.cancel` on `router`.
pub fn (mut p NfcPlugin) register_commands(mut router ipc.Router) ! {
	if !p.initialized {
		return error('nfc: plugin not initialized')
	}
	ctx := p.ctx
	router.register('nfc.is_available', fn [ctx] (_msg ipc.Message) !string {
		ctx.require('nfc.is_available')!
		return json2.encode(is_available())
	})
	router.register('nfc.scan', fn [ctx] (msg ipc.Message) !string {
		ctx.require('nfc.scan')!
		opts := parse_scan_options_json(msg.payload)!
		tag := scan(opts)!
		return json2.encode(tag)
	})
	router.register('nfc.write', fn [ctx] (msg ipc.Message) !string {
		ctx.require('nfc.write')!
		opts := parse_write_options_json(msg.payload)!
		res := write(opts)!
		return json2.encode(res)
	})
	router.register('nfc.cancel', fn [ctx] (_msg ipc.Message) !string {
		ctx.require('nfc.cancel')!
		cancelled := cancel()!
		return json2.encode({
			'cancelled': cancelled
		})
	})
}

// shutdown releases `NfcPlugin` resources cleanly.
pub fn (mut p NfcPlugin) shutdown() ! {
	p.initialized = false
	p.ctx = plugins.PluginContext{}
}

// parse_scan_options_json parses a JSON payload into `NfcScanOptions`.
pub fn parse_scan_options_json(raw string) !NfcScanOptions {
	trimmed := raw.trim_space()
	if trimmed == '' || trimmed == 'null' || trimmed == '{}' {
		return NfcScanOptions{}
	}
	val := json2.decode[json2.Any](trimmed) or {
		return InvalidRequestError{
			message: 'nfc: invalid scan options JSON: ${err.msg()}'
		}
	}
	if val !is map[string]json2.Any {
		return InvalidRequestError{
			message: 'nfc: scan options must be a JSON object'
		}
	}
	m := val.as_map()
	mut timeout := default_timeout_ms
	for k in ['timeout_ms', 'timeoutMs'] {
		if v := m[k] {
			match v {
				i64 { timeout = int(v) }
				int { timeout = v }
				f64 { timeout = int(v) }
				else {}
			}
		}
	}
	mut alert := ''
	for k in ['alert_message', 'alertMessage'] {
		if v := m[k] {
			if v is string {
				alert = v
			}
		}
	}
	mut keep_open := false
	for k in ['keep_session_open', 'keepSessionOpen'] {
		if v := m[k] {
			if v is bool {
				keep_open = v
			}
		}
	}
	mut kind := 'ndef'
	if v := m['kind'] {
		if v is string && v.trim_space() != '' {
			kind = v
		}
	}
	return NfcScanOptions{
		timeout_ms:        timeout
		alert_message:     alert
		keep_session_open: keep_open
		kind:              kind
	}
}

// parse_write_options_json parses a JSON payload into `NfcWriteOptions`.
pub fn parse_write_options_json(raw string) !NfcWriteOptions {
	trimmed := raw.trim_space()
	if trimmed == '' || trimmed == 'null' {
		return InvalidRequestError{
			message: 'nfc: write requires a JSON payload with records'
		}
	}
	val := json2.decode[json2.Any](trimmed) or {
		return InvalidRequestError{
			message: 'nfc: invalid write options JSON: ${err.msg()}'
		}
	}
	if val !is map[string]json2.Any {
		return InvalidRequestError{
			message: 'nfc: write options must be a JSON object'
		}
	}
	m := val.as_map()
	mut records := []NdefRecord{}
	if recs_any := m['records'] {
		if recs_any !is []json2.Any {
			return InvalidRequestError{
				message: 'nfc: "records" must be an array'
			}
		}
		for item in recs_any.as_array() {
			if item !is map[string]json2.Any {
				return InvalidRequestError{
					message: 'nfc: each NDEF record must be an object'
				}
			}
			rm := item.as_map()
			mut tnf := tnf_well_known
			if tv := rm['tnf'] {
				match tv {
					i64 { tnf = u8(tv) }
					int { tnf = u8(tv) }
					f64 { tnf = u8(tv) }
					else {}
				}
			}
			mut rtype := ''
			for k in ['record_type', 'recordType', 'type'] {
				if v := rm[k] {
					if v is string && v != '' {
						rtype = v
						break
					}
				}
			}
			rec_id := if v := rm['id'] {
				if v is string { v } else { '' }
			} else {
				''
			}
			mut payload_b64 := ''
			for k in ['payload_b64', 'payloadB64'] {
				if v := rm[k] {
					if v is string && v != '' {
						payload_b64 = v
						break
					}
				}
			}
			text := if v := rm['text'] {
				if v is string { v } else { '' }
			} else {
				''
			}
			lang := if v := rm['language'] {
				if v is string && v != '' { v } else { 'en' }
			} else {
				'en'
			}
			uri := if v := rm['uri'] {
				if v is string { v } else { '' }
			} else {
				''
			}
			mut mime := ''
			for k in ['mime_type', 'mimeType'] {
				if v := rm[k] {
					if v is string && v != '' {
						mime = v
						break
					}
				}
			}
			records << NdefRecord{
				tnf:         tnf
				record_type: rtype
				id:          rec_id
				payload_b64: payload_b64
				text:        text
				language:    lang
				uri:         uri
				mime_type:   mime
			}
		}
	}
	mut timeout := default_timeout_ms
	for k in ['timeout_ms', 'timeoutMs'] {
		if v := m[k] {
			match v {
				i64 { timeout = int(v) }
				int { timeout = v }
				f64 { timeout = int(v) }
				else {}
			}
		}
	}
	mut alert := ''
	for k in ['alert_message', 'alertMessage'] {
		if v := m[k] {
			if v is string {
				alert = v
			}
		}
	}
	mut make_ro := false
	for k in ['make_read_only', 'makeReadOnly'] {
		if v := m[k] {
			if v is bool {
				make_ro = v
			}
		}
	}
	return NfcWriteOptions{
		records:        records
		timeout_ms:     timeout
		alert_message:  alert
		make_read_only: make_ro
	}
}
