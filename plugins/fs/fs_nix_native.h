#ifndef VULPI_FS_NIX_NATIVE_H
#define VULPI_FS_NIX_NATIVE_H

#include <fcntl.h>
#include <stdint.h>
#include <sys/stat.h>

// vulpi_fs_stat_mtime_ms extracts sub-second modification time in Unix milliseconds.
static inline int64_t vulpi_fs_stat_mtime_ms(const struct stat *st) {
	if (st == NULL) {
		return 0;
	}
#if defined(__APPLE__)
	return (int64_t)st->st_mtimespec.tv_sec * 1000LL +
		(int64_t)(st->st_mtimespec.tv_nsec / 1000000L);
#elif defined(__linux__) || defined(_POSIX_C_SOURCE) || defined(_XOPEN_SOURCE)
	return (int64_t)st->st_mtim.tv_sec * 1000LL +
		(int64_t)(st->st_mtim.tv_nsec / 1000000L);
#else
	return (int64_t)st->st_mtime * 1000LL;
#endif
}

// vulpi_fs_stat_ftype classifies a POSIX stat mode into a portable integer tag:
// 1=regular, 2=dir, 3=fifo, 4=socket, 5=char_device, 6=block_device, 7=symlink, 0=other.
static inline int vulpi_fs_stat_ftype(const struct stat *st) {
	if (st == NULL) {
		return 0;
	}
	mode_t m = st->st_mode;
	if (S_ISREG(m)) return 1;
	if (S_ISDIR(m)) return 2;
	if (S_ISFIFO(m)) return 3;
#ifdef S_ISSOCK
	if (S_ISSOCK(m)) return 4;
#endif
	if (S_ISCHR(m)) return 5;
	if (S_ISBLK(m)) return 6;
	if (S_ISLNK(m)) return 7;
	return 0;
}

// vulpi_fs_clear_nonblock clears O_NONBLOCK on an open descriptor after fstat checks.
static inline int vulpi_fs_clear_nonblock(int fd) {
	int flags = fcntl(fd, F_GETFL, 0);
	if (flags < 0) {
		return -1;
	}
	if ((flags & O_NONBLOCK) == 0) {
		return 0;
	}
	return fcntl(fd, F_SETFL, flags & ~O_NONBLOCK);
}

#endif
