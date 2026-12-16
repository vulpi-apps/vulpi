#ifndef VULPI_SIDECAR_PAYLOAD_HASH_WINDOWS_H
#define VULPI_SIDECAR_PAYLOAD_HASH_WINDOWS_H

#if defined(_WIN32)

#include <windows.h>
#include <stdint.h>

typedef struct VulpiSidecarWinFileStat {
	uint64_t dev;
	uint64_t inode;
	uint64_t size;
	int64_t mtime_ns;
	int64_t ctime_ns;
	int is_reg;
} VulpiSidecarWinFileStat;

static void *vulpi_sidecar_win_open_nofollow(const wchar_t *path, VulpiSidecarWinFileStat *out) {
	if (path == NULL || out == NULL) {
		return NULL;
	}
	HANDLE h = CreateFileW(
		path,
		GENERIC_READ,
		FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
		NULL,
		OPEN_EXISTING,
		FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OPEN_REPARSE_POINT,
		NULL
	);
	if (h == INVALID_HANDLE_VALUE) {
		return NULL;
	}
	BY_HANDLE_FILE_INFORMATION info;
	if (!GetFileInformationByHandle(h, &info)) {
		CloseHandle(h);
		return NULL;
	}
	if ((info.dwFileAttributes & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DIRECTORY)) != 0) {
		CloseHandle(h);
		return NULL;
	}
	out->dev = (uint64_t)info.dwVolumeSerialNumber;
	out->inode = (((uint64_t)info.nFileIndexHigh) << 32) | (uint64_t)info.nFileIndexLow;
	out->size = (((uint64_t)info.nFileSizeHigh) << 32) | (uint64_t)info.nFileSizeLow;
	out->mtime_ns = (int64_t)((((uint64_t)info.ftLastWriteTime.dwHighDateTime) << 32) | (uint64_t)info.ftLastWriteTime.dwLowDateTime);
	out->ctime_ns = (int64_t)((((uint64_t)info.ftCreationTime.dwHighDateTime) << 32) | (uint64_t)info.ftCreationTime.dwLowDateTime);
	out->is_reg = 1;
	return (void *)h;
}

static int64_t vulpi_sidecar_win_read_file(void *handle_ptr, void *buf, uint32_t len) {
	if (handle_ptr == NULL || buf == NULL || len == 0) {
		return -1;
	}
	DWORD got = 0;
	if (!ReadFile((HANDLE)handle_ptr, buf, (DWORD)len, &got, NULL)) {
		return -1;
	}
	return (int64_t)got;
}

static void vulpi_sidecar_win_close_file(void *handle_ptr) {
	if (handle_ptr != NULL) {
		CloseHandle((HANDLE)handle_ptr);
	}
}

#endif /* defined(_WIN32) */
#endif /* VULPI_SIDECAR_PAYLOAD_HASH_WINDOWS_H */
