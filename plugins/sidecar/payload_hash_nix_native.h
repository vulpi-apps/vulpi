#ifndef VULPI_SIDECAR_PAYLOAD_HASH_NIX_H
#define VULPI_SIDECAR_PAYLOAD_HASH_NIX_H

#if defined(__linux__) || defined(__APPLE__)

#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <sys/stat.h>
#include <unistd.h>

typedef struct VulpiSidecarFileStat {
	uint64_t dev;
	uint64_t inode;
	uint64_t size;
	int64_t mtime_ns;
	int64_t ctime_ns;
	int is_reg;
} VulpiSidecarFileStat;

static int vulpi_sidecar_payload_open_nofollow(const char *path, VulpiSidecarFileStat *out) {
	if (!path || !out) {
		errno = EINVAL;
		return -1;
	}
	int flags = O_RDONLY | O_NOFOLLOW;
#ifdef O_CLOEXEC
	flags |= O_CLOEXEC;
#endif
	int fd = open(path, flags);
	if (fd < 0) {
		return -1;
	}
	struct stat st;
	if (fstat(fd, &st) != 0) {
		int saved = errno;
		close(fd);
		errno = saved;
		return -1;
	}
	out->dev = (uint64_t)st.st_dev;
	out->inode = (uint64_t)st.st_ino;
	out->size = (uint64_t)st.st_size;
#if defined(__APPLE__)
	out->mtime_ns = (int64_t)st.st_mtimespec.tv_sec * 1000000000LL + (int64_t)st.st_mtimespec.tv_nsec;
	out->ctime_ns = (int64_t)st.st_ctimespec.tv_sec * 1000000000LL + (int64_t)st.st_ctimespec.tv_nsec;
#else
	out->mtime_ns = (int64_t)st.st_mtim.tv_sec * 1000000000LL + (int64_t)st.st_mtim.tv_nsec;
	out->ctime_ns = (int64_t)st.st_ctim.tv_sec * 1000000000LL + (int64_t)st.st_ctim.tv_nsec;
#endif
	out->is_reg = S_ISREG(st.st_mode) ? 1 : 0;
	if (!out->is_reg) {
		close(fd);
		errno = EINVAL;
		return -1;
	}
	return fd;
}

static int64_t vulpi_sidecar_payload_read_fd(int fd, void *buf, uint64_t len) {
	for (;;) {
		ssize_t n = read(fd, buf, (size_t)len);
		if (n < 0 && errno == EINTR) {
			continue;
		}
		return (int64_t)n;
	}
}

static void vulpi_sidecar_payload_close_fd(int fd) {
	if (fd >= 0) {
		close(fd);
	}
}

#endif /* defined(__linux__) || defined(__APPLE__) */
#endif /* VULPI_SIDECAR_PAYLOAD_HASH_NIX_H */
