// Windows ReadDirectoryChangesW native watcher for `vulpi.plugins.fs` (`#275`).
#ifndef VULPI_FS_WATCH_WINDOWS_NATIVE_H
#define VULPI_FS_WATCH_WINDOWS_NATIVE_H

#include <windows.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef struct VulpiWinWatchEvent {
	int kind; // 0=create, 1=modify, 2=rename, 3=delete
	char rel_path[1024];
} VulpiWinWatchEvent;

typedef struct {
	HANDLE dir_handle;
	HANDLE stop_event;
	HANDLE io_event;
	OVERLAPPED ov;
	DWORD buf[4096];
	int recursive;
	int pending;
} VulpiWinWatch;

static void *vulpi_win_watch_open(const wchar_t *dir_w, int recursive) {
	HANDLE dh = CreateFileW(
		dir_w,
		FILE_LIST_DIRECTORY,
		FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
		NULL,
		OPEN_EXISTING,
		FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OVERLAPPED,
		NULL);
	if (dh == INVALID_HANDLE_VALUE) return NULL;

	HANDLE stop_ev = CreateEventW(NULL, TRUE, FALSE, NULL);
	HANDLE io_ev = CreateEventW(NULL, TRUE, FALSE, NULL);
	if (!stop_ev || !io_ev) {
		if (stop_ev) CloseHandle(stop_ev);
		if (io_ev) CloseHandle(io_ev);
		CloseHandle(dh);
		return NULL;
	}

	VulpiWinWatch *ctx = (VulpiWinWatch *)calloc(1, sizeof(VulpiWinWatch));
	if (!ctx) {
		CloseHandle(stop_ev);
		CloseHandle(io_ev);
		CloseHandle(dh);
		return NULL;
	}
	ctx->dir_handle = dh;
	ctx->stop_event = stop_ev;
	ctx->io_event = io_ev;
	ctx->recursive = recursive ? 1 : 0;
	return ctx;
}

static void vulpi_win_watch_signal_stop(void *handle) {
	if (!handle) return;
	VulpiWinWatch *ctx = (VulpiWinWatch *)handle;
	SetEvent(ctx->stop_event);
}

static int vulpi_win_watch_poll(void *handle, int timeout_ms, VulpiWinWatchEvent *out, int max_events) {
	if (!handle) return -1;
	VulpiWinWatch *ctx = (VulpiWinWatch *)handle;
	DWORD filter = FILE_NOTIFY_CHANGE_FILE_NAME | FILE_NOTIFY_CHANGE_DIR_NAME |
	               FILE_NOTIFY_CHANGE_SIZE | FILE_NOTIFY_CHANGE_LAST_WRITE |
	               FILE_NOTIFY_CHANGE_ATTRIBUTES;

	if (!ctx->pending) {
		ResetEvent(ctx->io_event);
		memset(&ctx->ov, 0, sizeof(ctx->ov));
		ctx->ov.hEvent = ctx->io_event;
		BOOL ok = ReadDirectoryChangesW(
			ctx->dir_handle,
			ctx->buf,
			(DWORD)sizeof(ctx->buf),
			ctx->recursive ? TRUE : FALSE,
			filter,
			NULL,
			&ctx->ov,
			NULL);
		if (!ok) return -1;
		ctx->pending = 1;
	}

	HANDLE handles[2] = { ctx->stop_event, ctx->io_event };
	DWORD wait_rc = WaitForMultipleObjects(2, handles, FALSE, (DWORD)timeout_ms);
	if (wait_rc == WAIT_OBJECT_0) {
		return -2; // stopped
	}
	if (wait_rc == WAIT_TIMEOUT) {
		return 0;
	}
	if (wait_rc != WAIT_OBJECT_0 + 1) {
		return -1;
	}

	DWORD bytes = 0;
	ctx->pending = 0;
	if (!GetOverlappedResult(ctx->dir_handle, &ctx->ov, &bytes, FALSE) || bytes == 0) {
		return 0;
	}

	int count = 0;
	DWORD off = 0;
	while (off < bytes && count < max_events) {
		const FILE_NOTIFY_INFORMATION *fni =
			(const FILE_NOTIFY_INFORMATION *)((const unsigned char *)ctx->buf + off);
		int kind = -1;
		switch (fni->Action) {
			case FILE_ACTION_ADDED: kind = 0; break;
			case FILE_ACTION_MODIFIED: kind = 1; break;
			case FILE_ACTION_RENAMED_OLD_NAME:
			case FILE_ACTION_RENAMED_NEW_NAME: kind = 2; break;
			case FILE_ACTION_REMOVED: kind = 3; break;
			default: break;
		}
		if (kind >= 0 && fni->FileNameLength > 0) {
			int wchars = (int)(fni->FileNameLength / sizeof(WCHAR));
			int utf8_len = WideCharToMultiByte(
				CP_UTF8, 0, fni->FileName, wchars,
				out[count].rel_path, (int)sizeof(out[count].rel_path) - 1, NULL, NULL);
			if (utf8_len > 0) {
				out[count].rel_path[utf8_len] = '\0';
				for (int j = 0; j < utf8_len; j++) {
					if (out[count].rel_path[j] == '\\') out[count].rel_path[j] = '/';
				}
				out[count].kind = kind;
				count++;
			}
		}
		if (fni->NextEntryOffset == 0) break;
		off += fni->NextEntryOffset;
	}
	return count;
}

static void vulpi_win_watch_close(void *handle) {
	if (!handle) return;
	VulpiWinWatch *ctx = (VulpiWinWatch *)handle;
	CancelIo(ctx->dir_handle);
	CloseHandle(ctx->dir_handle);
	CloseHandle(ctx->stop_event);
	CloseHandle(ctx->io_event);
	free(ctx);
}

#endif
