// Windows SetFilePointerEx helper avoiding LARGE_INTEGER struct ABI mismatch in V.
#ifndef VULPI_FS_HANDLES_WINDOWS_NATIVE_H
#define VULPI_FS_HANDLES_WINDOWS_NATIVE_H

#include <windows.h>
#include <stdint.h>

static int vulpi_win_seek(void *handle, int64_t offset, uint32_t method, int64_t *out_pos) {
	LARGE_INTEGER dist;
	dist.QuadPart = (LONGLONG)offset;
	LARGE_INTEGER next;
	next.QuadPart = 0;
	if (!SetFilePointerEx((HANDLE)handle, dist, &next, (DWORD)method)) {
		return 0;
	}
	if (out_pos) {
		*out_pos = (int64_t)next.QuadPart;
	}
	return 1;
}

#endif
