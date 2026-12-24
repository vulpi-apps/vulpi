// Linux inotify helper for `vulpi.plugins.fs` (`#275`).
#ifndef VULPI_FS_WATCH_LINUX_NATIVE_H
#define VULPI_FS_WATCH_LINUX_NATIVE_H

#include <errno.h>
#include <poll.h>
#include <stdint.h>
#include <string.h>
#include <sys/inotify.h>
#include <unistd.h>

typedef struct VulpiInotifyEvent {
	int32_t wd;
	uint32_t mask;
	uint32_t cookie;
	char name[512];
} VulpiInotifyEvent;

static int vulpi_inotify_init(void) {
	return inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
}

static int vulpi_inotify_add(int fd, const char *path) {
	uint32_t mask = IN_CREATE | IN_MODIFY | IN_CLOSE_WRITE | IN_ATTRIB |
	                IN_DELETE | IN_DELETE_SELF | IN_MOVED_FROM | IN_MOVED_TO |
	                IN_MOVE_SELF | IN_DONT_FOLLOW;
	return inotify_add_watch(fd, path, mask);
}

static int vulpi_inotify_rm(int fd, int wd) {
	return inotify_rm_watch(fd, wd);
}

static int vulpi_inotify_poll(int fd, int timeout_ms) {
	struct pollfd pfd;
	pfd.fd = fd;
	pfd.events = POLLIN;
	pfd.revents = 0;
	int r = poll(&pfd, 1, timeout_ms);
	if (r < 0 && errno == EINTR) return 0;
	return r;
}

static int vulpi_inotify_read_batch(int fd, VulpiInotifyEvent *out, int max_events) {
	union {
		struct inotify_event align_ev;
		unsigned char bytes[8192];
	} u;
	ssize_t n = read(fd, u.bytes, sizeof(u.bytes));
	if (n <= 0) return 0;
	int count = 0;
	ssize_t off = 0;
	while (off + (ssize_t)sizeof(struct inotify_event) <= n && count < max_events) {
		const struct inotify_event *ev = (const struct inotify_event *)(u.bytes + off);
		out[count].wd = ev->wd;
		out[count].mask = ev->mask;
		out[count].cookie = ev->cookie;
		out[count].name[0] = '\0';
		if (ev->len > 0) {
			size_t copy_len = ev->len;
			if (copy_len >= sizeof(out[count].name)) {
				copy_len = sizeof(out[count].name) - 1;
			}
			for (size_t k = 0; k < copy_len; ++k) {
				out[count].name[k] = ev->name[k];
			}
			out[count].name[copy_len] = '\0';
		}
		count++;
		off += (ssize_t)sizeof(struct inotify_event) + (ssize_t)ev->len;
	}
	return count;
}

#endif
