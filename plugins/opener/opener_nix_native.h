#ifndef VULPI_OPENER_NIX_NATIVE_H
#define VULPI_OPENER_NIX_NATIVE_H

#if !defined(_WIN32)

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/resource.h>
#include <sys/types.h>
#include <sys/wait.h>

#if defined(__APPLE__)
#include <spawn.h>

static int32_t vulpi_opener_spawn(const char *exe, const char * const *argv, const char * const *envp,
                                  const char *cwd, int32_t use_pgroup, int32_t *out_errno) {
	if (out_errno) *out_errno = 0;
	if (!exe || !argv) {
		if (out_errno) *out_errno = EINVAL;
		return -1;
	}
	posix_spawnattr_t attr;
	if (posix_spawnattr_init(&attr) != 0) {
		if (out_errno) *out_errno = errno;
		return -1;
	}
	posix_spawn_file_actions_t actions;
	if (posix_spawn_file_actions_init(&actions) != 0) {
		int err = errno;
		posix_spawnattr_destroy(&attr);
		if (out_errno) *out_errno = err;
		return -1;
	}

	short flags = POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF;
	if (use_pgroup) {
		flags |= POSIX_SPAWN_SETPGROUP;
		posix_spawnattr_setpgroup(&attr, 0);
	}
	sigset_t sigdef;
	sigemptyset(&sigdef);
	sigaddset(&sigdef, SIGINT);
	sigaddset(&sigdef, SIGTERM);
	posix_spawnattr_setsigdefault(&attr, &sigdef);
	posix_spawnattr_setflags(&attr, flags);

	for (int fd = 0; fd <= 2; fd++) {
		int fa_rc = 0;
		if (fcntl(fd, F_GETFD) != -1) {
			fa_rc = posix_spawn_file_actions_addinherit_np(&actions, fd);
		} else {
			fa_rc = posix_spawn_file_actions_addopen(&actions, fd, "/dev/null",
			                                         fd == 0 ? O_RDONLY : O_WRONLY, 0);
		}
		if (fa_rc != 0) {
			posix_spawn_file_actions_destroy(&actions);
			posix_spawnattr_destroy(&attr);
			if (out_errno) *out_errno = fa_rc;
			return -1;
		}
	}

	if (cwd && cwd[0] != '\0') {
		int ch_rc = posix_spawn_file_actions_addchdir_np(&actions, cwd);
		if (ch_rc != 0) {
			posix_spawn_file_actions_destroy(&actions);
			posix_spawnattr_destroy(&attr);
			if (out_errno) *out_errno = ch_rc;
			return -1;
		}
	}

	pid_t pid = 0;
	int rc = posix_spawn(&pid, exe, &actions, &attr, (char * const *)argv, (char * const *)envp);
	posix_spawn_file_actions_destroy(&actions);
	posix_spawnattr_destroy(&attr);
	if (rc != 0) {
		if (out_errno) *out_errno = rc;
		return -1;
	}
	return (int32_t)pid;
}

#else

#if defined(__linux__)
#include <sys/syscall.h>
#ifndef CLOSE_RANGE_CLOEXEC
#define CLOSE_RANGE_CLOEXEC (1U << 2)
#endif
struct vulpi_linux_dirent64 {
	uint64_t d_ino;
	int64_t  d_off;
	uint16_t d_reclen;
	uint8_t  d_type;
	char     d_name[];
};
#endif

static void vulpi_opener_mark_cloexec_from(int min_fd) {
#if defined(__linux__) && defined(__NR_close_range)
	if (syscall(__NR_close_range, (unsigned int)min_fd, ~0U, (unsigned int)CLOSE_RANGE_CLOEXEC) == 0) {
		return;
	}
#endif
#if defined(__linux__) && defined(SYS_getdents64)
	int dfd = open("/proc/self/fd", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
	if (dfd >= 0) {
		char dbuf[4096];
		for (;;) {
			long nread = syscall(SYS_getdents64, dfd, dbuf, sizeof(dbuf));
			if (nread <= 0) {
				break;
			}
			long bpos = 0;
			while (bpos < nread) {
				struct vulpi_linux_dirent64 *d = (struct vulpi_linux_dirent64 *)(dbuf + bpos);
				if (d->d_name[0] >= '0' && d->d_name[0] <= '9') {
					int fd = 0;
					for (int i = 0; d->d_name[i] >= '0' && d->d_name[i] <= '9'; i++) {
						fd = fd * 10 + (d->d_name[i] - '0');
					}
					if (fd >= min_fd && fd != dfd) {
						fcntl(fd, F_SETFD, FD_CLOEXEC);
					}
				}
				bpos += d->d_reclen;
			}
		}
		close(dfd);
		return;
	}
#endif
	long max_fd = 1024;
	struct rlimit rl;
	if (getrlimit(RLIMIT_NOFILE, &rl) == 0 && rl.rlim_cur != RLIM_INFINITY) {
		max_fd = (long)rl.rlim_cur;
	}
	if (max_fd > 65536) {
		max_fd = 65536;
	}
	for (int fd = min_fd; fd < (int)max_fd; fd++) {
		fcntl(fd, F_SETFD, FD_CLOEXEC);
	}
}

static int32_t vulpi_opener_spawn(const char *exe, const char * const *argv, const char * const *envp,
                                  const char *cwd, int32_t use_pgroup, int32_t *out_errno) {
	if (out_errno) *out_errno = 0;
	if (!exe || !argv) {
		if (out_errno) *out_errno = EINVAL;
		return -1;
	}
	int err_pipe[2] = {-1, -1};
#if defined(__linux__)
	if (pipe2(err_pipe, O_CLOEXEC) != 0) {
		if (out_errno) *out_errno = errno;
		return -1;
	}
#else
	if (pipe(err_pipe) != 0) {
		if (out_errno) *out_errno = errno;
		return -1;
	}
	fcntl(err_pipe[0], F_SETFD, FD_CLOEXEC);
	fcntl(err_pipe[1], F_SETFD, FD_CLOEXEC);
#endif

	pid_t pid = fork();
	if (pid < 0) {
		int err = errno;
		close(err_pipe[0]);
		close(err_pipe[1]);
		if (out_errno) *out_errno = err;
		return -1;
	}
	if (pid == 0) {
		close(err_pipe[0]);
		struct sigaction sa;
		memset(&sa, 0, sizeof(sa));
		sa.sa_handler = SIG_DFL;
		sigemptyset(&sa.sa_mask);
		sigaction(SIGINT, &sa, NULL);
		sigaction(SIGTERM, &sa, NULL);

		sigset_t unblock;
		sigemptyset(&unblock);
		sigaddset(&unblock, SIGINT);
		sigaddset(&unblock, SIGTERM);
		sigprocmask(SIG_UNBLOCK, &unblock, NULL);

		if (use_pgroup) {
			setpgid(0, 0);
		}
		if (cwd && cwd[0] != '\0') {
			if (chdir(cwd) != 0) {
				int err = errno;
				ssize_t _w = write(err_pipe[1], &err, sizeof(err));
				(void)_w;
				_exit(127);
			}
		}
		vulpi_opener_mark_cloexec_from(3);
		execve(exe, (char * const *)argv, (char * const *)envp);
		int err = errno;
		ssize_t _w = write(err_pipe[1], &err, sizeof(err));
		(void)_w;
		_exit(127);
	}

	close(err_pipe[1]);
	int child_err = 0;
	for (;;) {
		ssize_t n = read(err_pipe[0], &child_err, sizeof(child_err));
		if (n < 0 && errno == EINTR) {
			continue;
		}
		if (n == (ssize_t)sizeof(child_err)) {
			close(err_pipe[0]);
			int st = 0;
			while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {}
			if (out_errno) *out_errno = child_err;
			return -1;
		}
		break;
	}
	close(err_pipe[0]);
	return (int32_t)pid;
}
#endif

static int32_t vulpi_opener_waitpid(int32_t pid, int32_t *out_exit_code) {
	if (out_exit_code) *out_exit_code = -1;
	if (pid <= 0) {
		return -1;
	}
	int status = 0;
	for (;;) {
		pid_t r = waitpid((pid_t)pid, &status, 0);
		if (r < 0) {
			if (errno == EINTR) {
				continue;
			}
			return -1;
		}
		break;
	}
	if (WIFEXITED(status)) {
		if (out_exit_code) *out_exit_code = (int32_t)WEXITSTATUS(status);
	} else if (WIFSIGNALED(status)) {
		if (out_exit_code) *out_exit_code = (int32_t)(128 + WTERMSIG(status));
	}
	return 0;
}

#endif
#endif
