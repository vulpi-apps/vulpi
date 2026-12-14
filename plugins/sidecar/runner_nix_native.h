#ifndef VULPI_SIDECAR_RUNNER_NIX_H
#define VULPI_SIDECAR_RUNNER_NIX_H

#if defined(__linux__) || defined(__APPLE__)

#include <errno.h>
#include <fcntl.h>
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
} VulpiSidecarNixSpawnCfg;

typedef struct VulpiSidecarNixSpawnResult {
	int pid;
	int pgid;
	int stdin_fd;
	int stdout_fd;
	int stderr_fd;
	char err_msg[256];
} VulpiSidecarNixSpawnResult;

static void vulpi_sidecar_report_err(int fd, const char *msg) {
	if (fd < 0 || msg == NULL) {
		return;
	}
	size_t len = 0;
	while (len < 250 && msg[len] != '\0') {
		len++;
	}
	ssize_t _ignored = write(fd, msg, len);
	(void)_ignored;
}

static int vulpi_sidecar_set_cloexec(int fd) {
	int flags = fcntl(fd, F_GETFD);
	if (flags < 0) {
		return -1;
	}
	return fcntl(fd, F_SETFD, flags | FD_CLOEXEC);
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
			close(fd);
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
	return mask;
}

static int vulpi_sidecar_ll_add_path(int ruleset_fd, const char *path, uint64_t rights, int abi) {
	if (path == NULL || path[0] == '\0') {
		return -1;
	}
	int fd = open(path, O_PATH | O_CLOEXEC);
	if (fd < 0) {
		return -1;
	}
	struct stat st;
	if (fstat(fd, &st) != 0) {
		close(fd);
		return -1;
	}
	uint64_t effective = rights & vulpi_sidecar_ll_fs_mask(abi);
	if (!S_ISDIR(st.st_mode)) {
		uint64_t dir_only = (1ULL << 3) | (1ULL << 4) | (1ULL << 5) | (1ULL << 6) | (1ULL << 7) |
							(1ULL << 8) | (1ULL << 9) | (1ULL << 10) | (1ULL << 11) | (1ULL << 12) |
							(1ULL << 13);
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
	close(fd);
	return rc == 0 ? 0 : -1;
}

static int vulpi_sidecar_apply_landlock_child(const VulpiSidecarNixSpawnCfg *cfg, int err_fd) {
	int abi = cfg->landlock_abi;
	if (abi < 1) {
		if (cfg->mandatory) {
			vulpi_sidecar_report_err(err_fd, "confinement: Landlock ABI < 1");
			return -1;
		}
		return 0;
	}
	uint64_t attr[3];
	attr[0] = vulpi_sidecar_ll_fs_mask(abi);
	attr[1] = 0;
	attr[2] = 0;
	if (abi >= 4 && (!cfg->allow_network || cfg->net_ports_len > 0)) {
		attr[1] = (1ULL << 0) | (1ULL << 1);
	}
	if (abi >= 6) {
		attr[2] = (1ULL << 0) | (1ULL << 1);
	}
	size_t attr_size = abi >= 6 ? 24 : (abi >= 4 ? 16 : 8);
	int ruleset_fd = (int)syscall(444 /* __NR_landlock_create_ruleset */, attr, attr_size, 0UL);
	if (ruleset_fd < 0) {
		if (cfg->mandatory) {
			vulpi_sidecar_report_err(err_fd, "confinement: landlock_create_ruleset failed");
			return -1;
		}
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
	uint64_t exec_rights = read_rights | (1ULL << 0);

	for (int i = 0; i < cfg->ll_read_len; i++) {
		if (vulpi_sidecar_ll_add_path(ruleset_fd, cfg->ll_read_paths[i], read_rights, abi) != 0) {
			close(ruleset_fd);
			if (cfg->mandatory) {
				vulpi_sidecar_report_err(err_fd, "confinement: landlock read rule failed");
				return -1;
			}
			return 0;
		}
	}
	for (int i = 0; i < cfg->ll_write_len; i++) {
		if (vulpi_sidecar_ll_add_path(ruleset_fd, cfg->ll_write_paths[i], write_rights, abi) != 0) {
			close(ruleset_fd);
			if (cfg->mandatory) {
				vulpi_sidecar_report_err(err_fd, "confinement: landlock write rule failed");
				return -1;
			}
			return 0;
		}
	}
	for (int i = 0; i < cfg->ll_owned_write_len; i++) {
		if (vulpi_sidecar_ll_add_path(ruleset_fd, cfg->ll_owned_write_paths[i], owned_write_rights, abi) != 0) {
			close(ruleset_fd);
			if (cfg->mandatory) {
				vulpi_sidecar_report_err(err_fd, "confinement: landlock owned write rule failed");
				return -1;
			}
			return 0;
		}
	}
	for (int i = 0; i < cfg->ll_append_len; i++) {
		if (vulpi_sidecar_ll_add_path(ruleset_fd, cfg->ll_append_paths[i], append_rights, abi) != 0) {
			close(ruleset_fd);
			if (cfg->mandatory) {
				vulpi_sidecar_report_err(err_fd, "confinement: landlock append rule failed");
				return -1;
			}
			return 0;
		}
	}
	for (int i = 0; i < cfg->ll_exec_len; i++) {
		if (vulpi_sidecar_ll_add_path(ruleset_fd, cfg->ll_exec_paths[i], exec_rights, abi) != 0) {
			close(ruleset_fd);
			if (cfg->mandatory) {
				vulpi_sidecar_report_err(err_fd, "confinement: landlock exec rule failed");
				return -1;
			}
			return 0;
		}
	}
	if (abi >= 4 && cfg->allow_network && cfg->net_ports_len > 0) {
		for (int i = 0; i < cfg->net_ports_len; i++) {
			VulpiLlNetPortAttr np;
			np.allowed_access = (1ULL << 0) | (1ULL << 1);
			np.port = (uint64_t)cfg->net_ports[i];
			if (syscall(445 /* __NR_landlock_add_rule */, (long)ruleset_fd, 2L, &np, 0L) != 0) {
				close(ruleset_fd);
				if (cfg->mandatory) {
					vulpi_sidecar_report_err(err_fd, "confinement: landlock net rule failed");
					return -1;
				}
				return 0;
			}
		}
	}
	if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0 ||
		syscall(446 /* __NR_landlock_restrict_self */, (long)ruleset_fd, 0UL) != 0) {
		close(ruleset_fd);
		if (cfg->mandatory) {
			vulpi_sidecar_report_err(err_fd, "confinement: landlock_restrict_self failed");
			return -1;
		}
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
		if (cfg->mandatory) {
			vulpi_sidecar_report_err(err_fd, "confinement: PR_SET_NO_NEW_PRIVS failed");
			return -1;
		}
		return 0;
	}
	struct sock_fprog prog;
	prog.len = (unsigned short)cfg->seccomp_len;
	prog.filter = (struct sock_filter *)cfg->seccomp_insns;
	if (prctl(PR_SET_SECCOMP, SECCOMP_MODE_FILTER, &prog, 0, 0) != 0) {
		if (cfg->mandatory) {
			vulpi_sidecar_report_err(err_fd, "confinement: PR_SET_SECCOMP failed");
			return -1;
		}
		return 0;
	}
	return 0;
}
#endif

static int vulpi_sidecar_spawn_nix(const VulpiSidecarNixSpawnCfg *cfg, VulpiSidecarNixSpawnResult *out) {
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
		signal(SIGPIPE, SIG_DFL);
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
			vulpi_sidecar_report_err(exec_fd, "sidecar: dup2 stdio failed");
			_exit(127);
		}
		if (in_p[0] > 2) close(in_p[0]);
		if (out_p[1] > 2) close(out_p[1]);
		if (err_p[1] > 2) close(err_p[1]);

		if (cfg->isolate_pgid) {
			if (setpgid(0, 0) != 0 && errno != EPERM && cfg->mandatory) {
				vulpi_sidecar_report_err(exec_fd, "confinement: setpgid failed");
				_exit(127);
			}
		}

		if (cfg->close_fds) {
			vulpi_sidecar_close_extra_fds(exec_fd);
		}

		if (cfg->working_dir != NULL && cfg->working_dir[0] != '\0') {
			if (chdir(cfg->working_dir) != 0) {
				vulpi_sidecar_report_err(exec_fd, "sidecar: chdir working_dir failed");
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
			vulpi_sidecar_report_err(exec_fd, "confinement: setrlimit failed");
			_exit(127);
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
		char errbuf[128];
		snprintf(errbuf, sizeof(errbuf), "sidecar: execve failed (errno=%d)", errno);
		vulpi_sidecar_report_err(exec_fd, errbuf);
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

	char err_read[256];
	size_t err_total = 0;
	for (;;) {
		ssize_t n = read(exec_p[0], err_read + err_total, sizeof(err_read) - 1 - err_total);
		if (n > 0) {
			err_total += (size_t)n;
			if (err_total >= sizeof(err_read) - 1) {
				break;
			}
		} else if (n < 0 && errno == EINTR) {
			continue;
		} else {
			break;
		}
	}
	close(exec_p[0]);

	if (err_total > 0) {
		err_read[err_total] = '\0';
		snprintf(out->err_msg, sizeof(out->err_msg), "%s", err_read);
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

static int vulpi_sidecar_write_fd(int fd, const void *buf, size_t len) {
	if (fd < 0 || (buf == NULL && len > 0)) {
		return -1;
	}
	size_t off = 0;
	while (off < len) {
		ssize_t n = write(fd, (const char *)buf + off, len - off);
		if (n > 0) {
			off += (size_t)n;
		} else if (n < 0 && errno == EINTR) {
			continue;
		} else {
			return -1;
		}
	}
	return (int)off;
}

static int vulpi_sidecar_read_fd(int fd, void *buf, size_t cap) {
	if (fd < 0 || buf == NULL || cap == 0) {
		return -1;
	}
	for (;;) {
		ssize_t n = read(fd, buf, cap);
		if (n < 0 && errno == EINTR) {
			continue;
		}
		return (int)n;
	}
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
