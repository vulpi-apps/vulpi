// iOS CoreNFC (NFCNDEFReaderSession) FFI for `vulpi.plugins.nfc`.
module nfc

$if ios {
	#flag ios -weak_framework CoreNFC -framework Foundation
	#include "@VMODROOT/nfc/nfc_ios.h"

	fn C.vulpi_nfc_ios_available() int
	fn C.vulpi_nfc_ios_scan(alert_msg &char, timeout_ms int, out_buf &char, out_cap int) int
	fn C.vulpi_nfc_ios_write(ndef_bytes &u8, ndef_len int, alert_msg &char, timeout_ms int, make_read_only int, out_buf &char, out_cap int) int
	fn C.vulpi_nfc_ios_cancel() int
}
