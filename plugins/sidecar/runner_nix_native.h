#ifndef VULPI_SIDECAR_RUNNER_NIX_H
#define VULPI_SIDECAR_RUNNER_NIX_H

#if defined(__linux__) || defined(__APPLE__)

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#if defined(__linux__)
#include <linux/filter.h>
#include <linux/seccomp.h>
#include <sys/prctl.h>
#include <sys/syscall.h>
#endif

static const char *vulpi_sidecar_strerror(int err_no, char *buf, size_t len) {
	if (!buf || len == 0) return "";
	buf[0] = '\0';
#if defined(__GLIBC__) && defined(__USE_GNU)
	const char *res = strerror_r(err_no, buf, len);
	return res ? res : buf;
#else
	if (strerror_r(err_no, buf, len) != 0) {
		snprintf(buf, len, "errno %d", err_no);
	}
	return buf;
#endif
}

typedef int (*VulpiSidecarPreExecFn)(void *ctx);

typedef struct VulpiSidecarBpfInsn {
	uint16_t code;
	uint8_t jt;
	uint8_t jf;
	uint32_t k;
} VulpiSidecarBpfInsn;

typedef struct VulpiSidecarNixSpawnCfg {
	const char *exec_path;
	char *const *argv;
	char *const *envp;
	const char *working_dir;
	int isolate_pgid;
	int close_fds;
	int mandatory;
	uint64_t rlimit_as;
	uint64_t rlimit_data;
	uint64_t rlimit_nofile;
	uint64_t rlimit_nproc;
	uint64_t rlimit_cpu;
	int apply_landlock;
	int landlock_abi;
	int allow_network;
	int deny_symlinks;
	const char *const *ll_read_paths;
	int ll_read_len;
	const char *const *ll_write_paths;
	int ll_write_len;
	const char *const *ll_owned_write_paths;
	int ll_owned_write_len;
	const char *const *ll_append_paths;
	int ll_append_len;
	const char *const *ll_exec_paths;
	int ll_exec_len;
	const uint16_t *net_ports;
	int net_ports_len;
	int apply_seccomp;
	const VulpiSidecarBpfInsn *seccomp_insns;
	int seccomp_len;
	int isolate_ipc;
	int allow_read_dir_on_lib;
	int kill_on_parent_exit;
	VulpiSidecarPreExecFn pre_exec_fn;
	void *pre_exec_ctx;
} VulpiSidecarNixSpawnCfg;

typedef struct VulpiSidecarNixSpawnResult {
	int pid;
	int pgid;
	int stdin_fd;
	int stdout_fd;
	int stderr_fd;
	char err_msg[256];
	char warn_msg[512];
} VulpiSidecarNixSpawnResult;

typedef struct VulpiSidecarChildMsg {
	uint8_t kind; /* 1 = warning, 2 = fatal */
	int32_t err_no;
	char prefix[96];
	char detail[256];
} VulpiSidecarChildMsg;

static pthread_once_t g_vulpi_sidecar_sigpipe_once = PTHREAD_ONCE_INIT;

static void vulpi_sidecar_ignore_sigpipe_once(void) {
	struct sigaction cur;
	if (sigaction(SIGPIPE, NULL, &cur) == 0 && cur.sa_handler == SIG_DFL) {
		struct sigaction ign;
		memset(&ign, 0, sizeof(ign));
		ign.sa_handler = SIG_IGN;
		sigemptyset(&ign.sa_mask);
		sigaction(SIGPIPE, &ign, NULL);
	}
}

static void vulpi_sidecar_copy_str(char *dst, size_t cap, const char *src) {
	if (cap == 0) {
		return;
	}
	if (src == NULL) {
		dst[0] = '\0';
		return;
	}
	size_t i = 0;
	while (i + 1 < cap && src[i] != '\0') {
		dst[i] = src[i];
		i++;
	}
	dst[i] = '\0';
}

static void vulpi_sidecar_send_msg(int fd, uint8_t kind, int err_no, const char *prefix, const char *detail) {
	if (fd < 0) {
		return;
	}
	VulpiSidecarChildMsg msg;
	memset(&msg, 0, sizeof(msg));
	msg.kind = kind;
	msg.err_no = (int32_t)err_no;
	vulpi_sidecar_copy_str(msg.prefix, sizeof(msg.prefix), prefix);
	vulpi_sidecar_copy_str(msg.detail, sizeof(msg.detail), detail);
	const char *p = (const char *)&msg;
	size_t off = 0;
	while (off < sizeof(msg)) {
		ssize_t n = write(fd, p + off, sizeof(msg) - off);
		if (n > 0) {
			off += (size_t)n;
		} else if (n < 0 && errno == EINTR) {
			continue;
		} else {
			break;
		}
	}
}

static void vulpi_sidecar_reset_child_signals(void) {
	sigset_t empty_set;
	sigemptyset(&empty_set);
	sigprocmask(SIG_SETMASK, &empty_set, NULL);
	struct sigaction sa;
	memset(&sa, 0, sizeof(sa));
	sa.sa_handler = SIG_DFL;
	sigemptyset(&sa.sa_mask);
	for (int sig = 1; sig < 32; sig++) {
		if (sig == SIGKILL || sig == SIGSTOP) {
			continue;
		}
		sigaction(sig, &sa, NULL);
	}
}

static int vulpi_sidecar_set_cloexec(int fd) {
	int flags = fcntl(fd, F_GETFD);
	if (flags < 0) {
		return -1;
	}
	return fcntl(fd, F_SETFD, flags | FD_CLOEXEC);
}

static int vulpi_sidecar_set_nonblock(int fd) {
	int flags = fcntl(fd, F_GETFL);
	if (flags < 0) {
		return -1;
	}
	return fcntl(fd, F_SETFL, flags | O_NONBLOCK);
}

static void vulpi_sidecar_close_extra_fds(int keep_fd) {
#if defined(__linux__)
	if (keep_fd > 3) {
		long r1 = syscall(436 /* __NR_close_range */, 3UL, (unsigned long)(keep_fd - 1), 0UL);
		long r2 = syscall(436 /* __NR_close_range */, (unsigned long)(keep_fd + 1), ~0UL, 0UL);
		if (r1 == 0 && r2 == 0) {
			return;
		}
	} else {
		long r = syscall(436 /* __NR_close_range */, (unsigned long)(keep_fd + 1), ~0UL, 0UL);
		if (r == 0) {
			return;
		}
	}
#endif
	long max_fd = sysconf(_SC_OPEN_MAX);
	if (max_fd <= 0 || max_fd > 4096) {
		max_fd = 1024;
	}
	for (int fd = 3; fd < (int)max_fd; fd++) {
		if (fd != keep_fd) {
#if defined(__APPLE__)
			/* CONF-13: On Darwin, mark FD_CLOEXEC rather than closing guarded fds. */
			int flags = fcntl(fd, F_GETFD);
			if (flags >= 0 && !(flags & FD_CLOEXEC)) {
				fcntl(fd, F_SETFD, flags | FD_CLOEXEC);
			}
#else
			close(fd);
#endif
		}
	}
}

static int vulpi_sidecar_apply_rlimit(int res, uint64_t requested) {
	if (requested == 0) {
		return 0;
	}
	struct rlimit cur;
	if (getrlimit(res, &cur) != 0) {
		return -1;
	}
	rlim_t target = (rlim_t)requested;
	if (cur.rlim_max != RLIM_INFINITY && target > cur.rlim_max) {
		target = cur.rlim_max;
	}
	struct rlimit next;
	next.rlim_cur = target;
	next.rlim_max = target;
	return setrlimit(res, &next);
}

#if defined(__linux__)
typedef struct VulpiLlPathBeneathAttr {
	uint64_t allowed_access;
	int32_t parent_fd;
} __attribute__((packed)) VulpiLlPathBeneathAttr;

typedef struct VulpiLlNetPortAttr {
	uint64_t allowed_access;
	uint64_t port;
} VulpiLlNetPortAttr;

static uint64_t vulpi_sidecar_ll_fs_mask(int abi) {
	uint64_t mask = (1ULL << 0) | (1ULL << 1) | (1ULL << 2) | (1ULL << 3) | (1ULL << 4) |
					(1ULL << 5) | (1ULL << 6) | (1ULL << 7) | (1ULL << 8) | (1ULL << 9) |
					(1ULL << 10) | (1ULL << 11) | (1ULL << 12);
	if (abi >= 2) {
		mask |= (1ULL << 13);
	}
	if (abi >= 3) {
		mask |= (1ULL << 14);
	}
	if (abi >= 5) {
		mask |= (1ULL << 15);
	}
	if (abi >= 9) {
		mask |= (1ULL << 16); /* LANDLOCK_ACCESS_FS_RESOLVE_UNIX */
	}
	return mask;
}

static int vulpi_sidecar_ll_add_path(int ruleset_fd, const char *path, uint64_t rights, int abi, int *out_errno) {
	if (out_errno != NULL) {
		*out_errno = 0;
	}
	if (path == NULL || path[0] == '\0') {
		if (out_errno != NULL) *out_errno = EINVAL;
		return -1;
	}
	int fd = open(path, O_PATH | O_CLOEXEC);
	if (fd < 0) {
		if (out_errno != NULL) *out_errno = errno;
		return -1;
	}
	struct stat st;
	if (fstat(fd, &st) != 0) {
		if (out_errno != NULL) *out_errno = errno;
		close(fd);
		return -1;
	}
	uint64_t effective = rights & vulpi_sidecar_ll_fs_mask(abi);
	if (!S_ISDIR(st.st_mode)) {
		uint64_t dir_only = (1ULL << 3) | (1ULL << 4) | (1ULL << 5) | (1ULL << 6) | (1ULL << 7) |
							(1ULL << 8) | (1ULL << 9) | (1ULL << 10) | (1ULL << 11) | (1ULL << 12) |
							(1ULL << 13) | (1ULL << 16);
		effective &= ~dir_only;
	}
	if (effective == 0) {
		close(fd);
		return 0;
	}
	VulpiLlPathBeneathAttr attr;
	attr.allowed_access = effective;
	attr.parent_fd = (int32_t)fd;
	long rc = syscall(445 /* __NR_landlock_add_rule */, (long)ruleset_fd, 1L, &attr, 0L);
	int saved_err = errno;
	close(fd);
	if (rc != 0) {
		if (out_errno != NULL) *out_errno = saved_err;
		return -1;
	}
	return 0;
}

static int vulpi_sidecar_ll_apply_list(int ruleset_fd, const char *const *paths, int len, uint64_t rights, int abi, int mandatory, const char *fail_prefix, const char *warn_prefix, int err_fd) {
	for (int i = 0; i < len; i++) {
		int rule_err = 0;
		if (vulpi_sidecar_ll_add_path(ruleset_fd, paths[i], rights, abi, &rule_err) != 0) {
			if (mandatory) {
				vulpi_sidecar_send_msg(err_fd, 2, rule_err, fail_prefix, paths[i]);
				return -1;
			}
			vulpi_sidecar_send_msg(err_fd, 1, rule_err, warn_prefix, paths[i]);
		}
	}
	return 0;
}

static int vulpi_sidecar_apply_landlock_child(const VulpiSidecarNixSpawnCfg *cfg, int err_fd) {
	int abi = cfg->landlock_abi;
	if (abi < 1) {
		if (cfg->mandatory) {
			vulpi_sidecar_send_msg(err_fd, 2, ENOSYS, "confinement: Landlock ABI < 1", NULL);
			return -1;
		}
		vulpi_sidecar_send_msg(err_fd, 1, ENOSYS, "confinement: Landlock unsupported by kernel", NULL);
		return 0;
	}
	uint64_t attr[3];
	attr[0] = vulpi_sidecar_ll_fs_mask(abi);
	if (!cfg->isolate_ipc) {
		attr[0] &= ~(1ULL << 16);
	}
	attr[1] = 0;
	attr[2] = 0;
	if (abi >= 4 && (!cfg->allow_network || cfg->net_ports_len > 0)) {
		attr[1] = (1ULL << 0) | (1ULL << 1);
	}
	if (abi >= 6 && cfg->isolate_ipc) {
		attr[2] = (1ULL << 0) | (1ULL << 1);
	}
	size_t attr_size = abi >= 6 ? 24 : (abi >= 4 ? 16 : 8);
	int ruleset_fd = (int)syscall(444 /* __NR_landlock_create_ruleset */, attr, attr_size, 0UL);
	if (ruleset_fd < 0) {
		int e = errno;
		if (cfg->mandatory) {
			vulpi_sidecar_send_msg(err_fd, 2, e, "confinement: landlock_create_ruleset failed", NULL);
			return -1;
		}
		vulpi_sidecar_send_msg(err_fd, 1, e, "confinement: landlock_create_ruleset skipped", NULL);
		return 0;
	}
	uint64_t read_rights = (1ULL << 2) | (1ULL << 3);
	uint64_t write_rights = read_rights | (1ULL << 1) | (1ULL << 4) | (1ULL << 5) | (1ULL << 7) |
							(1ULL << 8) | (1ULL << 13) | (1ULL << 14);
	if (!cfg->deny_symlinks) {
		write_rights |= (1ULL << 12);
	}
	uint64_t owned_write_rights = read_rights | (1ULL << 1) | (1ULL << 4) | (1ULL << 5) |
								  (1ULL << 7) | (1ULL << 8) | (1ULL << 14);
	uint64_t append_rights = read_rights | (1ULL << 1) | (1ULL << 8) | (1ULL << 14);
	/* CONF-10: exec_rights grants READ_FILE | EXECUTE (no READ_DIR unless explicitly enabled). */
	uint64_t exec_rights = (1ULL << 0) | (1ULL << 2);
	if (cfg->allow_read_dir_on_lib) {
		exec_rights |= (1ULL << 3);
	}

	if (vulpi_sidecar_ll_apply_list(ruleset_fd, cfg->ll_read_paths, cfg->ll_read_len, read_rights, abi, cfg->mandatory,
			"confinement: landlock read rule failed", "confinement: skipped landlock read rule", err_fd) != 0 ||
		vulpi_sidecar_ll_apply_list(ruleset_fd, cfg->ll_write_paths, cfg->ll_write_len, write_rights, abi, cfg->mandatory,
			"confinement: landlock write rule failed", "confinement: skipped landlock write rule", err_fd) != 0 ||
		vulpi_sidecar_ll_apply_list(ruleset_fd, cfg->ll_owned_write_paths, cfg->ll_owned_write_len, owned_write_rights, abi, cfg->mandatory,
			"confinement: landlock owned write rule failed", "confinement: skipped landlock owned write rule", err_fd) != 0 ||
		vulpi_sidecar_ll_apply_list(ruleset_fd, cfg->ll_append_paths, cfg->ll_append_len, append_rights, abi, cfg->mandatory,
			"confinement: landlock append rule failed", "confinement: skipped landlock append rule", err_fd) != 0 ||
		vulpi_sidecar_ll_apply_list(ruleset_fd, cfg->ll_exec_paths, cfg->ll_exec_len, exec_rights, abi, cfg->mandatory,
			"confinement: landlock exec rule failed", "confinement: skipped landlock exec rule", err_fd) != 0) {
		close(ruleset_fd);
		return -1;
	}

	if (abi >= 4 && cfg->allow_network && cfg->net_ports_len > 0) {
		for (int i = 0; i < cfg->net_ports_len; i++) {
			VulpiLlNetPortAttr np;
			np.allowed_access = (1ULL << 0) | (1ULL << 1);
			np.port = (uint64_t)cfg->net_ports[i];
			if (syscall(445 /* __NR_landlock_add_rule */, (long)ruleset_fd, 2L, &np, 0L) != 0) {
				int e = errno;
				if (cfg->mandatory) {
					close(ruleset_fd);
					vulpi_sidecar_send_msg(err_fd, 2, e, "confinement: landlock net rule failed", NULL);
					return -1;
				}
				vulpi_sidecar_send_msg(err_fd, 1, e, "confinement: skipped landlock net rule", NULL);
			}
		}
	}
	if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0 ||
		syscall(446 /* __NR_landlock_restrict_self */, (long)ruleset_fd, 0UL) != 0) {
		int e = errno;
		close(ruleset_fd);
		if (cfg->mandatory) {
			vulpi_sidecar_send_msg(err_fd, 2, e, "confinement: landlock_restrict_self failed", NULL);
			return -1;
		}
		vulpi_sidecar_send_msg(err_fd, 1, e, "confinement: landlock_restrict_self skipped", NULL);
		return 0;
	}
	close(ruleset_fd);
	return 0;
}

static int vulpi_sidecar_apply_seccomp_child(const VulpiSidecarNixSpawnCfg *cfg, int err_fd) {
	if (cfg->seccomp_len <= 0 || cfg->seccomp_insns == NULL) {
		return 0;
	}
	if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0) {
		int e = errno;
		if (cfg->mandatory) {
			vulpi_sidecar_send_msg(err_fd, 2, e, "confinement: PR_SET_NO_NEW_PRIVS failed", NULL);
			return -1;
		}
		vulpi_sidecar_send_msg(err_fd, 1, e, "confinement: PR_SET_NO_NEW_PRIVS skipped", NULL);
		return 0;
	}
	struct sock_fprog prog;
	prog.len = (unsigned short)cfg->seccomp_len;
	prog.filter = (struct sock_filter *)cfg->seccomp_insns;
	if (prctl(PR_SET_SECCOMP, SECCOMP_MODE_FILTER, &prog, 0, 0) != 0) {
		int e = errno;
		if (cfg->mandatory) {
			vulpi_sidecar_send_msg(err_fd, 2, e, "confinement: PR_SET_SECCOMP failed", NULL);
			return -1;
		}
		vulpi_sidecar_send_msg(err_fd, 1, e, "confinement: PR_SET_SECCOMP skipped", NULL);
		return 0;
	}
	return 0;
}
#endif

static int vulpi_sidecar_spawn_nix(const VulpiSidecarNixSpawnCfg *cfg, VulpiSidecarNixSpawnResult *out) {
	pthread_once(&g_vulpi_sidecar_sigpipe_once, vulpi_sidecar_ignore_sigpipe_once);
	memset(out, 0, sizeof(*out));
	out->stdin_fd = -1;
	out->stdout_fd = -1;
	out->stderr_fd = -1;
	if (cfg == NULL || cfg->exec_path == NULL || cfg->argv == NULL) {
		snprintf(out->err_msg, sizeof(out->err_msg), "sidecar: invalid spawn configuration");
		return -1;
	}

	int in_p[2] = {-1, -1};
	int out_p[2] = {-1, -1};
	int err_p[2] = {-1, -1};
	int exec_p[2] = {-1, -1};
	if (pipe(in_p) != 0 || pipe(out_p) != 0 || pipe(err_p) != 0 || pipe(exec_p) != 0) {
		snprintf(out->err_msg, sizeof(out->err_msg), "sidecar: pipe creation failed (%d)", errno);
		if (in_p[0] >= 0) { close(in_p[0]); close(in_p[1]); }
		if (out_p[0] >= 0) { close(out_p[0]); close(out_p[1]); }
		if (err_p[0] >= 0) { close(err_p[0]); close(err_p[1]); }
		if (exec_p[0] >= 0) { close(exec_p[0]); close(exec_p[1]); }
		return -1;
	}
	vulpi_sidecar_set_cloexec(exec_p[0]);
	vulpi_sidecar_set_cloexec(exec_p[1]);

	pid_t parent_pid = getpid();
	pid_t pid = fork();
	if (pid < 0) {
		snprintf(out->err_msg, sizeof(out->err_msg), "sidecar: fork failed (%d)", errno);
		close(in_p[0]); close(in_p[1]);
		close(out_p[0]); close(out_p[1]);
		close(err_p[0]); close(err_p[1]);
		close(exec_p[0]); close(exec_p[1]);
		return -1;
	}

	if (pid == 0) {
		/* CONF-4 & CONF-14: strictly async-signal-safe child setup before execve. */
		vulpi_sidecar_reset_child_signals();
#if defined(__linux__)
		if (cfg->kill_on_parent_exit) {
			prctl(PR_SET_PDEATHSIG, SIGKILL, 0, 0, 0);
			if (getppid() != parent_pid) {
				_exit(127);
			}
		}
#else
		(void)parent_pid;
#endif
		close(in_p[1]);
		close(out_p[0]);
		close(err_p[0]);
		close(exec_p[0]);

		int exec_fd = exec_p[1];
		while (exec_fd <= 2) {
			int next_fd = fcntl(exec_fd, F_DUPFD_CLOEXEC, 3);
			if (next_fd < 0) {
				_exit(127);
			}
			close(exec_fd);
			exec_fd = next_fd;
		}

		if (dup2(in_p[0], STDIN_FILENO) < 0 || dup2(out_p[1], STDOUT_FILENO) < 0 ||
			dup2(err_p[1], STDERR_FILENO) < 0) {
			vulpi_sidecar_send_msg(exec_fd, 2, errno, "sidecar: dup2 stdio failed", NULL);
			_exit(127);
		}
		if (in_p[0] > 2) close(in_p[0]);
		if (out_p[1] > 2) close(out_p[1]);
		if (err_p[1] > 2) close(err_p[1]);

		if (cfg->isolate_pgid) {
			if (setpgid(0, 0) != 0 && errno != EPERM && cfg->mandatory) {
				vulpi_sidecar_send_msg(exec_fd, 2, errno, "confinement: setpgid failed", NULL);
				_exit(127);
			}
		}

		if (cfg->close_fds) {
			vulpi_sidecar_close_extra_fds(exec_fd);
		}

		if (cfg->working_dir != NULL && cfg->working_dir[0] != '\0') {
			if (chdir(cfg->working_dir) != 0) {
				vulpi_sidecar_send_msg(exec_fd, 2, errno, "sidecar: chdir working_dir failed", cfg->working_dir);
				_exit(127);
			}
		}

		if ((vulpi_sidecar_apply_rlimit(RLIMIT_AS, cfg->rlimit_as) != 0 ||
#if defined(__linux__)
			 vulpi_sidecar_apply_rlimit(RLIMIT_DATA, cfg->rlimit_data) != 0 ||
#endif
			 vulpi_sidecar_apply_rlimit(RLIMIT_NOFILE, cfg->rlimit_nofile) != 0 ||
			 vulpi_sidecar_apply_rlimit(RLIMIT_NPROC, cfg->rlimit_nproc) != 0 ||
			 vulpi_sidecar_apply_rlimit(RLIMIT_CPU, cfg->rlimit_cpu) != 0) &&
			cfg->mandatory) {
			vulpi_sidecar_send_msg(exec_fd, 2, errno, "confinement: setrlimit failed", NULL);
			_exit(127);
		}

		if (cfg->pre_exec_fn != NULL) {
			if (cfg->pre_exec_fn(cfg->pre_exec_ctx) != 0) {
				vulpi_sidecar_send_msg(exec_fd, 2, errno, "sidecar: pre_exec_fn failed", NULL);
				_exit(127);
			}
		}

#if defined(__linux__)
		if (cfg->apply_landlock) {
			if (vulpi_sidecar_apply_landlock_child(cfg, exec_fd) != 0) {
				_exit(127);
			}
		}
		if (cfg->apply_seccomp) {
			if (vulpi_sidecar_apply_seccomp_child(cfg, exec_fd) != 0) {
				_exit(127);
			}
		}
#endif

		execve(cfg->exec_path, cfg->argv, cfg->envp);
		vulpi_sidecar_send_msg(exec_fd, 2, errno, "sidecar: execve failed", cfg->exec_path);
		_exit(127);
	}

	if (cfg->isolate_pgid) {
		setpgid(pid, pid);
	}
	close(in_p[0]);
	close(out_p[1]);
	close(err_p[1]);
	close(exec_p[1]);

	vulpi_sidecar_set_cloexec(in_p[1]);
	vulpi_sidecar_set_cloexec(out_p[0]);
	vulpi_sidecar_set_cloexec(err_p[0]);
	vulpi_sidecar_set_nonblock(in_p[1]);
	vulpi_sidecar_set_nonblock(out_p[0]);
	vulpi_sidecar_set_nonblock(err_p[0]);

	int has_fatal = 0;
	size_t warn_off = 0;
	VulpiSidecarChildMsg cmsg;
	char *raw_ptr = (char *)&cmsg;
	size_t raw_off = 0;
	for (;;) {
		ssize_t n = read(exec_p[0], raw_ptr + raw_off, sizeof(cmsg) - raw_off);
		if (n > 0) {
			raw_off += (size_t)n;
			if (raw_off == sizeof(cmsg)) {
				cmsg.prefix[sizeof(cmsg.prefix) - 1] = '\0';
				cmsg.detail[sizeof(cmsg.detail) - 1] = '\0';
				char err_buf[128];
				if (cmsg.kind == 2) {
					has_fatal = 1;
					if (cmsg.detail[0] != '\0' && cmsg.err_no != 0) {
						snprintf(out->err_msg, sizeof(out->err_msg), "%s '%s' (errno=%d: %s)",
							cmsg.prefix, cmsg.detail, (int)cmsg.err_no,
							vulpi_sidecar_strerror((int)cmsg.err_no, err_buf, sizeof(err_buf)));
					} else if (cmsg.detail[0] != '\0') {
						snprintf(out->err_msg, sizeof(out->err_msg), "%s '%s'",
							cmsg.prefix, cmsg.detail);
					} else if (cmsg.err_no != 0) {
						snprintf(out->err_msg, sizeof(out->err_msg), "%s (errno=%d: %s)",
							cmsg.prefix, (int)cmsg.err_no,
							vulpi_sidecar_strerror((int)cmsg.err_no, err_buf, sizeof(err_buf)));
					} else {
						snprintf(out->err_msg, sizeof(out->err_msg), "%s", cmsg.prefix);
					}
				} else if (cmsg.kind == 1 && warn_off + 2 < sizeof(out->warn_msg)) {
					int w = 0;
					if (cmsg.detail[0] != '\0' && cmsg.err_no != 0) {
						w = snprintf(out->warn_msg + warn_off, sizeof(out->warn_msg) - warn_off,
							"%s%s '%s' (errno=%d: %s)", warn_off > 0 ? "; " : "",
							cmsg.prefix, cmsg.detail, (int)cmsg.err_no,
							vulpi_sidecar_strerror((int)cmsg.err_no, err_buf, sizeof(err_buf)));
					} else if (cmsg.detail[0] != '\0') {
						w = snprintf(out->warn_msg + warn_off, sizeof(out->warn_msg) - warn_off,
							"%s%s '%s'", warn_off > 0 ? "; " : "", cmsg.prefix, cmsg.detail);
					} else {
						w = snprintf(out->warn_msg + warn_off, sizeof(out->warn_msg) - warn_off,
							"%s%s", warn_off > 0 ? "; " : "", cmsg.prefix);
					}
					if (w > 0) {
						size_t add = (size_t)w;
						if (warn_off + add >= sizeof(out->warn_msg)) {
							warn_off = sizeof(out->warn_msg) - 1;
						} else {
							warn_off += add;
						}
					}
				}
				raw_off = 0;
			}
		} else if (n < 0 && errno == EINTR) {
			continue;
		} else {
			break;
		}
	}
	close(exec_p[0]);

	if (has_fatal) {
		int st = 0;
		waitpid(pid, &st, 0);
		close(in_p[1]);
		close(out_p[0]);
		close(err_p[0]);
		return -1;
	}

	out->pid = (int)pid;
	out->pgid = cfg->isolate_pgid ? (int)pid : (int)getpgid(pid);
	if (out->pgid <= 0) {
		out->pgid = (int)pid;
	}
	out->stdin_fd = in_p[1];
	out->stdout_fd = out_p[0];
	out->stderr_fd = err_p[0];
	return 0;
}

static int vulpi_sidecar_write_fd_cancellable(int fd, const void *buf, size_t len, volatile int *cancelled, int *out_errno) {
	pthread_once(&g_vulpi_sidecar_sigpipe_once, vulpi_sidecar_ignore_sigpipe_once);
	if (out_errno != NULL) {
		*out_errno = 0;
	}
	if (fd < 0 || (buf == NULL && len > 0)) {
		if (out_errno != NULL) *out_errno = EINVAL;
		return -1;
	}
	size_t off = 0;
	while (off < len) {
		if (cancelled != NULL && __atomic_load_n(cancelled, __ATOMIC_ACQUIRE) != 0) {
			if (out_errno != NULL) *out_errno = ECANCELED;
			return -3;
		}
		ssize_t n = write(fd, (const char *)buf + off, len - off);
		if (n > 0) {
			off += (size_t)n;
		} else if (n < 0 && errno == EINTR) {
			continue;
		} else if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
			struct pollfd pfd;
			pfd.fd = fd;
			pfd.events = POLLOUT;
			pfd.revents = 0;
			int pr = poll(&pfd, 1, 20);
			if (pr < 0 && errno != EINTR) {
				if (out_errno != NULL) *out_errno = errno;
				return -1;
			}
			continue;
		} else {
			int e = errno;
			if (out_errno != NULL) *out_errno = e;
			return e == EPIPE ? -2 : -1;
		}
	}
	return (int)off;
}

static int vulpi_sidecar_write_fd(int fd, const void *buf, size_t len) {
	int e = 0;
	return vulpi_sidecar_write_fd_cancellable(fd, buf, len, NULL, &e);
}

static int vulpi_sidecar_read_fd_cancellable(int fd, void *buf, size_t cap, volatile int *stop_flag) {
	if (fd < 0 || buf == NULL || cap == 0) {
		return -1;
	}
	for (;;) {
		if (stop_flag != NULL && __atomic_load_n(stop_flag, __ATOMIC_ACQUIRE) != 0) {
			return 0;
		}
		ssize_t n = read(fd, buf, cap);
		if (n >= 0) {
			return (int)n;
		}
		if (errno == EINTR) {
			continue;
		}
		if (errno == EAGAIN || errno == EWOULDBLOCK) {
			struct pollfd pfd;
			pfd.fd = fd;
			pfd.events = POLLIN;
			pfd.revents = 0;
			int pr = poll(&pfd, 1, 25);
			if (pr < 0 && errno != EINTR) {
				return -1;
			}
			continue;
		}
		return -1;
	}
}

static int vulpi_sidecar_read_fd(int fd, void *buf, size_t cap) {
	return vulpi_sidecar_read_fd_cancellable(fd, buf, cap, NULL);
}

static int vulpi_sidecar_wait_pid(int pid, int *exit_code, int *term_signal) {
	int status = 0;
	for (;;) {
		pid_t r = waitpid((pid_t)pid, &status, 0);
		if (r < 0 && errno == EINTR) {
			continue;
		}
		if (r < 0) {
			return -1;
		}
		break;
	}
	if (WIFEXITED(status)) {
		*exit_code = WEXITSTATUS(status);
		*term_signal = 0;
	} else if (WIFSIGNALED(status)) {
		int sig = WTERMSIG(status);
		*term_signal = sig;
		*exit_code = 128 + sig;
	} else {
		*exit_code = -1;
		*term_signal = 0;
	}
	return 0;
}

#endif
#endif
