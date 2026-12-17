#ifndef VULPI_HTTP_SOCKET_NATIVE_H
#define VULPI_HTTP_SOCKET_NATIVE_H

#include <stdint.h>
#include <string.h>

#if defined(_WIN32)
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <ws2tcpip.h>

static void vulpi_http_set_nodelay(int fd) {
	if (fd < 0) return;
	int one = 1;
	setsockopt((SOCKET)fd, IPPROTO_TCP, TCP_NODELAY, (const char *)&one, sizeof(one));
}

static int vulpi_http_connect_start(int fd, const void *addr, uint32_t addrlen, int *out_errno) {
	if (out_errno) *out_errno = 0;
	if (fd < 0 || !addr) return -1;
	int rc = connect((SOCKET)fd, (const struct sockaddr *)addr, (int)addrlen);
	if (rc == 0) {
		return 0;
	}
	int werr = WSAGetLastError();
	if (werr != WSAEWOULDBLOCK && werr != WSAEINPROGRESS && werr != WSAEALREADY) {
		if (out_errno) *out_errno = werr;
		return -1;
	}
	return 1;
}

static int vulpi_http_connect_poll(int fd, int timeout_ms, int *out_errno) {
	if (out_errno) *out_errno = 0;
	if (fd < 0) return -1;
	fd_set wfds, efds;
	FD_ZERO(&wfds);
	FD_ZERO(&efds);
	FD_SET((SOCKET)fd, &wfds);
	FD_SET((SOCKET)fd, &efds);
	struct timeval tv;
	tv.tv_sec = timeout_ms > 0 ? timeout_ms / 1000 : 0;
	tv.tv_usec = timeout_ms > 0 ? (timeout_ms % 1000) * 1000 : 0;
	int sel = select(0, NULL, &wfds, &efds, timeout_ms >= 0 ? &tv : NULL);
	if (sel == 0) {
		if (out_errno) *out_errno = WSAETIMEDOUT;
		return -2;
	}
	if (sel < 0) {
		if (out_errno) *out_errno = WSAGetLastError();
		return -1;
	}
	int so_err = 0;
	int optlen = sizeof(so_err);
	if (getsockopt((SOCKET)fd, SOL_SOCKET, SO_ERROR, (char *)&so_err, &optlen) != 0) {
		if (out_errno) *out_errno = WSAGetLastError();
		return -1;
	}
	if (so_err != 0) {
		if (out_errno) *out_errno = so_err;
		return -1;
	}
	return 0;
}

static int vulpi_http_connect_fd(int fd, const void *addr, uint32_t addrlen, int timeout_ms, int *out_errno) {
	int st = vulpi_http_connect_start(fd, addr, addrlen, out_errno);
	if (st <= 0) {
		return st;
	}
	return vulpi_http_connect_poll(fd, timeout_ms, out_errno);
}

static int vulpi_http_wait_readable(int fd, int timeout_ms) {
	if (fd < 0) return -1;
	fd_set rfds;
	FD_ZERO(&rfds);
	FD_SET((SOCKET)fd, &rfds);
	struct timeval tv;
	tv.tv_sec = timeout_ms > 0 ? timeout_ms / 1000 : 0;
	tv.tv_usec = timeout_ms > 0 ? (timeout_ms % 1000) * 1000 : 0;
	int sel = select(0, &rfds, NULL, NULL, timeout_ms >= 0 ? &tv : NULL);
	if (sel > 0) return 1;
	if (sel == 0) return 0;
	return -1;
}

static int vulpi_http_socket_is_idle_alive(int fd) {
	if (fd < 0) return 0;
	fd_set rfds;
	FD_ZERO(&rfds);
	FD_SET((SOCKET)fd, &rfds);
	struct timeval tv;
	tv.tv_sec = 0;
	tv.tv_usec = 0;
	int sel = select(0, &rfds, NULL, NULL, &tv);
	if (sel == 0) {
		return 1; /* Not readable => idle and alive. */
	}
	if (sel < 0) {
		return 0;
	}
	char b = 0;
	int n = recv((SOCKET)fd, &b, 1, MSG_PEEK);
	if (n <= 0) {
		return 0; /* EOF or error. */
	}
	return 0; /* Unexpected unread bytes on idle connection. */
}

#else
#include <errno.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/types.h>
#include <netinet/in.h>
#include <netinet/tcp.h>

static void vulpi_http_set_nodelay(int fd) {
	if (fd < 0) return;
	int one = 1;
	setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
}

static int vulpi_http_connect_start(int fd, const void *addr, uint32_t addrlen, int *out_errno) {
	if (out_errno) *out_errno = 0;
	if (fd < 0 || !addr) return -1;
	int rc = connect(fd, (const struct sockaddr *)addr, (socklen_t)addrlen);
	if (rc == 0) {
		return 0;
	}
	int err = errno;
	if (err != EINPROGRESS && err != EAGAIN && err != EINTR) {
		if (out_errno) *out_errno = err;
		return -1;
	}
	return 1;
}

static int vulpi_http_connect_poll(int fd, int timeout_ms, int *out_errno) {
	if (out_errno) *out_errno = 0;
	if (fd < 0 || fd >= FD_SETSIZE) {
		if (out_errno) *out_errno = EINVAL;
		return -1;
	}
	for (;;) {
		fd_set wfds;
		FD_ZERO(&wfds);
		FD_SET(fd, &wfds);
		struct timeval tv;
		tv.tv_sec = timeout_ms > 0 ? timeout_ms / 1000 : 0;
		tv.tv_usec = timeout_ms > 0 ? (timeout_ms % 1000) * 1000 : 0;
		int sel = select(fd + 1, NULL, &wfds, NULL, timeout_ms >= 0 ? &tv : NULL);
		if (sel < 0) {
			if (errno == EINTR) {
				continue;
			}
			if (out_errno) *out_errno = errno;
			return -1;
		}
		if (sel == 0) {
			if (out_errno) *out_errno = ETIMEDOUT;
			return -2;
		}
		int so_err = 0;
		socklen_t optlen = sizeof(so_err);
		if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &so_err, &optlen) != 0) {
			if (out_errno) *out_errno = errno;
			return -1;
		}
		if (so_err != 0) {
			if (out_errno) *out_errno = so_err;
			return -1;
		}
		return 0;
	}
}

static int vulpi_http_connect_fd(int fd, const void *addr, uint32_t addrlen, int timeout_ms, int *out_errno) {
	int st = vulpi_http_connect_start(fd, addr, addrlen, out_errno);
	if (st <= 0) {
		return st;
	}
	return vulpi_http_connect_poll(fd, timeout_ms, out_errno);
}

static int vulpi_http_wait_readable(int fd, int timeout_ms) {
	if (fd < 0 || fd >= FD_SETSIZE) return -1;
	for (;;) {
		fd_set rfds;
		FD_ZERO(&rfds);
		FD_SET(fd, &rfds);
		struct timeval tv;
		tv.tv_sec = timeout_ms > 0 ? timeout_ms / 1000 : 0;
		tv.tv_usec = timeout_ms > 0 ? (timeout_ms % 1000) * 1000 : 0;
		int sel = select(fd + 1, &rfds, NULL, NULL, timeout_ms >= 0 ? &tv : NULL);
		if (sel < 0 && errno == EINTR) {
			continue;
		}
		if (sel > 0) return 1;
		if (sel == 0) return 0;
		return -1;
	}
}

static int vulpi_http_socket_is_idle_alive(int fd) {
	if (fd < 0 || fd >= FD_SETSIZE) return 0;
	fd_set rfds;
	FD_ZERO(&rfds);
	FD_SET(fd, &rfds);
	struct timeval tv;
	tv.tv_sec = 0;
	tv.tv_usec = 0;
	int sel = select(fd + 1, &rfds, NULL, NULL, &tv);
	if (sel == 0) {
		return 1; /* Not readable => idle and alive. */
	}
	if (sel < 0) {
		return 0;
	}
	char b = 0;
	ssize_t n = recv(fd, &b, 1, MSG_PEEK | MSG_DONTWAIT);
	if (n <= 0) {
		return 0; /* EOF or error. */
	}
	return 0; /* Unexpected unread bytes or close_notify on idle connection. */
}
#endif

#endif
