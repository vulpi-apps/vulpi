#ifndef VULPI_IDLE_LINUX_NATIVE_H
#define VULPI_IDLE_LINUX_NATIVE_H

#if defined(__linux__)
#include <errno.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

// vulpi_idle_connect_unix_socket opens a non-inherited AF_UNIX stream socket
// to `socket_path` so Wayland idle monitoring can use wl_display_connect_to_fd
// without ever consuming an inherited WAYLAND_SOCKET fd intended for GTK.
static inline int vulpi_idle_connect_unix_socket(const char *socket_path) {
	if (socket_path == NULL || socket_path[0] == '\0') {
		return -1;
	}
	struct sockaddr_un addr;
	memset(&addr, 0, sizeof(addr));
	size_t path_len = strnlen(socket_path, sizeof(addr.sun_path));
	if (path_len == 0 || path_len >= sizeof(addr.sun_path)) {
		return -1;
	}
	int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
	if (fd < 0) {
		return -1;
	}
	addr.sun_family = AF_UNIX;
	for (size_t i = 0; i <= path_len; ++i) {
		addr.sun_path[i] = socket_path[i];
	}
	if (connect(fd, (struct sockaddr *)&addr, (socklen_t)sizeof(addr)) != 0) {
		close(fd);
		return -1;
	}
	return fd;
}
#endif

#endif
