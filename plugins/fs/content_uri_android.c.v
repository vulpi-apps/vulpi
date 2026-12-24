// Android ContentResolver FFI declarations for granted `content://` URIs.
module fs

$if android {
	#include "@VMODROOT/fs/content_uri_android.h"

	fn C.vulpi_fs_android_content_read(uri &char, out_ptr &voidptr, out_len &i64) i32
	fn C.vulpi_fs_android_content_write(uri &char, data voidptr, len i64) i32
	fn C.vulpi_fs_android_content_stat(uri &char, out_size &i64, out_is_dir &i32, out_mod_sec &i64) i32
	fn C.vulpi_fs_android_content_list(uri &char) &char
	fn C.vulpi_fs_android_content_exists(uri &char) i32
	fn C.vulpi_fs_android_content_delete(uri &char) i32
	fn C.vulpi_fs_android_content_free(ptr voidptr)
}
