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

static void vulpi_http_set_nodelay(int32_t fd) {
	if (fd < 0) return;
	int one = 1;
	setsockopt((SOCKET)fd, IPPROTO_TCP, TCP_NODELAY, (const char *)&one, sizeof(one));
}

static int32_t vulpi_http_set_keepalive(int32_t fd, int32_t idle_sec, int32_t intvl_sec, int32_t cnt, int32_t user_timeout_ms) {
	(void)user_timeout_ms;
	if (fd < 0) return -1;
	BOOL on = TRUE;
	if (setsockopt((SOCKET)fd, SOL_SOCKET, SO_KEEPALIVE, (const char *)&on, sizeof(on)) != 0) {
		return -1;
	}
#ifdef TCP_KEEPIDLE
	if (idle_sec > 0) {
		int v = (int)idle_sec;
		setsockopt((SOCKET)fd, IPPROTO_TCP, TCP_KEEPIDLE, (const char *)&v, sizeof(v));
	}
#endif
#ifdef TCP_KEEPINTVL
	if (intvl_sec > 0) {
		int v = (int)intvl_sec;
		setsockopt((SOCKET)fd, IPPROTO_TCP, TCP_KEEPINTVL, (const char *)&v, sizeof(v));
	}
#endif
#ifdef TCP_KEEPCNT
	if (cnt > 0) {
		int v = (int)cnt;
		setsockopt((SOCKET)fd, IPPROTO_TCP, TCP_KEEPCNT, (const char *)&v, sizeof(v));
	}
#endif
	return 0;
}

static int32_t vulpi_http_get_keepalive_enabled(int32_t fd) {
	if (fd < 0) return -1;
	BOOL on = FALSE;
	int len = sizeof(on);
	if (getsockopt((SOCKET)fd, SOL_SOCKET, SO_KEEPALIVE, (char *)&on, &len) != 0) {
		return -1;
	}
	return on ? 1 : 0;
}

static int32_t vulpi_http_connect_start(int32_t fd, const void *addr, uint32_t addrlen, int32_t *out_errno) {
	if (out_errno) *out_errno = 0;
	if (fd < 0 || !addr) return -1;
	int rc = connect((SOCKET)fd, (const struct sockaddr *)addr, (int)addrlen);
	if (rc == 0) {
		return 0;
	}
	int werr = WSAGetLastError();
	if (werr != WSAEWOULDBLOCK && werr != WSAEINPROGRESS && werr != WSAEALREADY) {
		if (out_errno) *out_errno = (int32_t)werr;
		return -1;
	}
	return 1;
}

static int32_t vulpi_http_connect_poll(int32_t fd, int32_t timeout_ms, int32_t *out_errno) {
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
		if (out_errno) *out_errno = (int32_t)WSAGetLastError();
		return -1;
	}
	int so_err = 0;
	int optlen = sizeof(so_err);
	if (getsockopt((SOCKET)fd, SOL_SOCKET, SO_ERROR, (char *)&so_err, &optlen) != 0) {
		if (out_errno) *out_errno = (int32_t)WSAGetLastError();
		return -1;
	}
	if (so_err != 0) {
		if (out_errno) *out_errno = (int32_t)so_err;
		return -1;
	}
	return 0;
}

static int32_t vulpi_http_connect_poll_many(const int32_t *fds, int32_t count, int32_t timeout_ms, int32_t *out_states, int32_t *out_errnos) {
	if (!fds || !out_states || !out_errnos || count <= 0) {
		return -1;
	}
	int32_t n = count > FD_SETSIZE ? (int32_t)FD_SETSIZE : count;
	fd_set wfds, efds;
	FD_ZERO(&wfds);
	FD_ZERO(&efds);
	for (int32_t i = 0; i < n; i++) {
		out_states[i] = 0;
		out_errnos[i] = 0;
		if (fds[i] >= 0) {
			FD_SET((SOCKET)fds[i], &wfds);
			FD_SET((SOCKET)fds[i], &efds);
		}
	}
	struct timeval tv;
	tv.tv_sec = timeout_ms > 0 ? timeout_ms / 1000 : 0;
	tv.tv_usec = timeout_ms > 0 ? (timeout_ms % 1000) * 1000 : 0;
	int sel = select(0, NULL, &wfds, &efds, timeout_ms >= 0 ? &tv : NULL);
	if (sel <= 0) {
		return sel;
	}
	int32_t ready = 0;
	for (int32_t i = 0; i < n; i++) {
		if (fds[i] < 0) continue;
		if (FD_ISSET((SOCKET)fds[i], &wfds) || FD_ISSET((SOCKET)fds[i], &efds)) {
			int so_err = 0;
			int optlen = sizeof(so_err);
			if (getsockopt((SOCKET)fds[i], SOL_SOCKET, SO_ERROR, (char *)&so_err, &optlen) != 0) {
				out_states[i] = -1;
				out_errnos[i] = (int32_t)WSAGetLastError();
			} else if (so_err != 0) {
				out_states[i] = -1;
				out_errnos[i] = (int32_t)so_err;
			} else {
				out_states[i] = 1;
			}
			ready++;
		}
	}
	return ready;
}

static int32_t vulpi_http_connect_fd(int32_t fd, const void *addr, uint32_t addrlen, int32_t timeout_ms, int32_t *out_errno) {
	int32_t st = vulpi_http_connect_start(fd, addr, addrlen, out_errno);
	if (st <= 0) {
		return st;
	}
	return vulpi_http_connect_poll(fd, timeout_ms, out_errno);
}

static int32_t vulpi_http_wait_readable(int32_t fd, int32_t timeout_ms) {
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

static int32_t vulpi_http_has_readable_bytes(int32_t fd) {
	if (fd < 0) return 0;
	fd_set rfds;
	FD_ZERO(&rfds);
	FD_SET((SOCKET)fd, &rfds);
	struct timeval tv;
	tv.tv_sec = 0;
	tv.tv_usec = 0;
	int sel = select(0, &rfds, NULL, NULL, &tv);
	if (sel <= 0) return 0;
	char b = 0;
	int n = recv((SOCKET)fd, &b, 1, MSG_PEEK);
	return n > 0 ? 1 : 0;
}

static int32_t vulpi_http_socket_is_idle_alive(int32_t fd) {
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
#include <poll.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/types.h>
#include <netinet/in.h>
#include <netinet/tcp.h>

static void vulpi_http_set_nodelay(int32_t fd) {
	if (fd < 0) return;
	int one = 1;
	setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
}

static int32_t vulpi_http_set_keepalive(int32_t fd, int32_t idle_sec, int32_t intvl_sec, int32_t cnt, int32_t user_timeout_ms) {
	(void)user_timeout_ms;
	if (fd < 0) return -1;
	int on = 1;
	if (setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, &on, sizeof(on)) != 0) {
		return -1;
	}
#if defined(__linux__)
#ifdef TCP_KEEPIDLE
	if (idle_sec > 0) {
		int v = (int)idle_sec;
		setsockopt(fd, IPPROTO_TCP, TCP_KEEPIDLE, &v, sizeof(v));
	}
#endif
#ifdef TCP_KEEPINTVL
	if (intvl_sec > 0) {
		int v = (int)intvl_sec;
		setsockopt(fd, IPPROTO_TCP, TCP_KEEPINTVL, &v, sizeof(v));
	}
#endif
#ifdef TCP_KEEPCNT
	if (cnt > 0) {
		int v = (int)cnt;
		setsockopt(fd, IPPROTO_TCP, TCP_KEEPCNT, &v, sizeof(v));
	}
#endif
#ifdef TCP_USER_TIMEOUT
	if (user_timeout_ms > 0) {
		int ut = (int)user_timeout_ms;
		setsockopt(fd, IPPROTO_TCP, TCP_USER_TIMEOUT, &ut, sizeof(ut));
	}
#endif
#elif defined(__APPLE__)
#ifdef TCP_KEEPALIVE
	if (idle_sec > 0) {
		int v = (int)idle_sec;
		setsockopt(fd, IPPROTO_TCP, TCP_KEEPALIVE, &v, sizeof(v));
	}
#endif
#ifdef TCP_KEEPINTVL
	if (intvl_sec > 0) {
		int v = (int)intvl_sec;
		setsockopt(fd, IPPROTO_TCP, TCP_KEEPINTVL, &v, sizeof(v));
	}
#endif
#ifdef TCP_KEEPCNT
	if (cnt > 0) {
		int v = (int)cnt;
		setsockopt(fd, IPPROTO_TCP, TCP_KEEPCNT, &v, sizeof(v));
	}
#endif
#else
	(void)idle_sec;
	(void)intvl_sec;
	(void)cnt;
#endif
	return 0;
}

static int32_t vulpi_http_get_keepalive_enabled(int32_t fd) {
	if (fd < 0) return -1;
	int on = 0;
	socklen_t len = sizeof(on);
	if (getsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, &on, &len) != 0) {
		return -1;
	}
	return on ? 1 : 0;
}

static int32_t vulpi_http_connect_start(int32_t fd, const void *addr, uint32_t addrlen, int32_t *out_errno) {
	if (out_errno) *out_errno = 0;
	if (fd < 0 || !addr) return -1;
	int rc = connect(fd, (const struct sockaddr *)addr, (socklen_t)addrlen);
	if (rc == 0) {
		return 0;
	}
	int err = errno;
	if (err != EINPROGRESS && err != EAGAIN && err != EINTR) {
		if (out_errno) *out_errno = (int32_t)err;
		return -1;
	}
	return 1;
}

static int32_t vulpi_http_connect_poll(int32_t fd, int32_t timeout_ms, int32_t *out_errno) {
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
			if (out_errno) *out_errno = (int32_t)errno;
			return -1;
		}
		if (sel == 0) {
			if (out_errno) *out_errno = ETIMEDOUT;
			return -2;
		}
		int so_err = 0;
		socklen_t optlen = sizeof(so_err);
		if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &so_err, &optlen) != 0) {
			if (out_errno) *out_errno = (int32_t)errno;
			return -1;
		}
		if (so_err != 0) {
			if (out_errno) *out_errno = (int32_t)so_err;
			return -1;
		}
		return 0;
	}
}

static int32_t vulpi_http_connect_poll_many(const int32_t *fds, int32_t count, int32_t timeout_ms, int32_t *out_states, int32_t *out_errnos) {
	if (!fds || !out_states || !out_errnos || count <= 0) {
		return -1;
	}
	int32_t n = count > 64 ? 64 : count;
	struct pollfd pfds[64];
	for (int32_t i = 0; i < n; i++) {
		out_states[i] = 0;
		out_errnos[i] = 0;
		pfds[i].fd = fds[i];
		pfds[i].events = POLLOUT;
		pfds[i].revents = 0;
	}
	int pr = poll(pfds, (nfds_t)n, timeout_ms);
	if (pr < 0) {
		if (errno == EINTR) {
			return 0;
		}
		return -1;
	}
	if (pr == 0) {
		return 0;
	}
	int32_t ready = 0;
	for (int32_t i = 0; i < n; i++) {
		if (pfds[i].revents & (POLLOUT | POLLERR | POLLHUP | POLLNVAL)) {
			int so_err = 0;
			socklen_t optlen = sizeof(so_err);
			if (getsockopt(fds[i], SOL_SOCKET, SO_ERROR, &so_err, &optlen) != 0) {
				out_states[i] = -1;
				out_errnos[i] = (int32_t)errno;
			} else if (so_err != 0) {
				out_states[i] = -1;
				out_errnos[i] = (int32_t)so_err;
			} else {
				out_states[i] = 1;
			}
			ready++;
		}
	}
	return ready;
}

static int32_t vulpi_http_connect_fd(int32_t fd, const void *addr, uint32_t addrlen, int32_t timeout_ms, int32_t *out_errno) {
	int32_t st = vulpi_http_connect_start(fd, addr, addrlen, out_errno);
	if (st <= 0) {
		return st;
	}
	return vulpi_http_connect_poll(fd, timeout_ms, out_errno);
}

static int32_t vulpi_http_wait_readable(int32_t fd, int32_t timeout_ms) {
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

static int32_t vulpi_http_has_readable_bytes(int32_t fd) {
	if (fd < 0) return 0;
	struct pollfd pfd;
	pfd.fd = fd;
	pfd.events = POLLIN;
	pfd.revents = 0;
	int pr = poll(&pfd, 1, 0);
	if (pr <= 0 || !(pfd.revents & POLLIN)) return 0;
	char b = 0;
	ssize_t n = recv(fd, &b, 1, MSG_PEEK | MSG_DONTWAIT);
	return n > 0 ? 1 : 0;
}

static int32_t vulpi_http_socket_is_idle_alive(int32_t fd) {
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
