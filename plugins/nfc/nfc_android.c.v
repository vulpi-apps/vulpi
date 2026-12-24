// Android JNI NfcAdapter FFI for `vulpi.plugins.nfc`.
module nfc

$if android {
	#include "@VMODROOT/nfc/nfc_android.h"

	fn C.vulpi_nfc_android_available() int
	fn C.vulpi_nfc_android_scan(timeout_ms int, kind &char, out_buf &char, out_cap int) int
	fn C.vulpi_nfc_android_write(ndef_bytes &u8, ndef_len int, timeout_ms int, make_read_only int, out_buf &char, out_cap int) int
	fn C.vulpi_nfc_android_cancel() int
}
