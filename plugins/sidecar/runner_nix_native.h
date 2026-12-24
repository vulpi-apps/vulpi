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
	int32_t isolate_pgid;
	int32_t close_fds;
	int32_t mandatory;
	uint64_t rlimit_as;
	uint64_t rlimit_data;
	uint64_t rlimit_nofile;
	uint64_t rlimit_nproc;
	uint64_t rlimit_cpu;
	int32_t landlock_ruleset_fd;
	int32_t apply_seccomp;
	const VulpiSidecarBpfInsn *seccomp_insns;
	int32_t seccomp_len;
	int32_t kill_on_parent_exit;
	VulpiSidecarPreExecFn pre_exec_fn;
	void *pre_exec_ctx;
} VulpiSidecarNixSpawnCfg;

typedef struct VulpiSidecarNixSpawnResult {
	int32_t pid;
	int32_t pgid;
	int32_t stdin_fd;
	int32_t stdout_fd;
	int32_t stderr_fd;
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
static pthread_mutex_t g_vulpi_sidecar_fork_mu = PTHREAD_MUTEX_INITIALIZER;

static int vulpi_sidecar_set_cloexec(int fd);

static int vulpi_sidecar_pipe_cloexec(int fds[2]) {
	fds[0] = -1;
	fds[1] = -1;
#if defined(__linux__) && defined(SYS_pipe2) && defined(O_CLOEXEC)
	if (syscall(SYS_pipe2, fds, O_CLOEXEC) == 0) {
		return 0;
	}
	if (errno != ENOSYS) {
		return -1;
	}
#endif
	if (pipe(fds) != 0) {
		return -1;
	}
	vulpi_sidecar_set_cloexec(fds[0]);
	vulpi_sidecar_set_cloexec(fds[1]);
	return 0;
}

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
	/* Explicitly reset SIGINT, SIGTERM, SIGHUP, SIGQUIT, SIGPIPE (LIFE-4) */
	sigaction(SIGINT, &sa, NULL);
	sigaction(SIGTERM, &sa, NULL);
	sigaction(SIGHUP, &sa, NULL);
	sigaction(SIGQUIT, &sa, NULL);
	sigaction(SIGPIPE, &sa, NULL);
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
	if (flags & FD_CLOEXEC) {
		return 0;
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
	(void)keep_fd; /* keep_fd already carries FD_CLOEXEC and stays open until execve */
#if defined(__linux__)
	/* Mark FDs >= 3 with CLOSE_RANGE_CLOEXEC; fall back on ANY error (ENOSYS, EINVAL, EPERM, ...). */
	if (syscall(436 /* __NR_close_range */, 3UL, (unsigned long)~0U, 4UL /* CLOSE_RANGE_CLOEXEC */) == 0) {
		return;
	}
	int proc_fd = open("/proc/self/fd", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
	if (proc_fd >= 0) {
		char dbuf[2048];
		for (;;) {
			long nread = syscall(SYS_getdents64, (long)proc_fd, dbuf, sizeof(dbuf));
			if (nread <= 0) {
				break;
			}
			long pos = 0;
			while (pos < nread) {
				uint16_t reclen = 0;
				memcpy(&reclen, dbuf + pos + 16, sizeof(reclen)); // DevSkim: ignore DS121708 (fixed 2-byte read in getdents64 buffer)
				if (reclen == 0) {
					break;
				}
				const char *name = dbuf + pos + 19;
				if (name[0] >= '0' && name[0] <= '9') {
					int fd = 0;
					int valid = 1;
					for (size_t i = 0; name[i] != '\0'; i++) {
						if (name[i] < '0' || name[i] > '9') {
							valid = 0;
							break;
						}
						if (fd > 10000000) {
							valid = 0;
							break;
						}
						fd = fd * 10 + (name[i] - '0');
					}
					if (valid && fd >= 3 && fd != proc_fd) {
						vulpi_sidecar_set_cloexec(fd);
					}
				}
				pos += reclen;
			}
		}
		close(proc_fd);
		return;
	}
#endif
	struct rlimit rl;
	long max_fd = 1024;
	if (getrlimit(RLIMIT_NOFILE, &rl) == 0 && rl.rlim_cur != RLIM_INFINITY) {
		max_fd = (long)rl.rlim_cur;
	} else {
		long sc = sysconf(_SC_OPEN_MAX);
		if (sc > 0) {
			max_fd = sc;
		}
	}
	if (max_fd > 65536) {
		max_fd = 65536;
	}
	for (int fd = 3; fd < (int)max_fd; fd++) {
		vulpi_sidecar_set_cloexec(fd);
	}
}

static int vulpi_sidecar_move_fd_above_stdio(int fd) {
	while (fd >= 0 && fd <= 2) {
		int next_fd = fcntl(fd, F_DUPFD_CLOEXEC, 3);
		if (next_fd < 0) {
			return -1;
		}
		close(fd);
		fd = next_fd;
	}
	return fd;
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

static int32_t vulpi_sidecar_spawn_nix_direct(const VulpiSidecarNixSpawnCfg *cfg, VulpiSidecarNixSpawnResult *out) {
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
	/* Serialize pipe creation + FD_CLOEXEC + fork so parallel spawns on macOS
	   (which lacks pipe2) cannot inherit another thread's pipe ends. */
	pthread_mutex_lock(&g_vulpi_sidecar_fork_mu);
	if (vulpi_sidecar_pipe_cloexec(in_p) != 0 || vulpi_sidecar_pipe_cloexec(out_p) != 0 ||
		vulpi_sidecar_pipe_cloexec(err_p) != 0 || vulpi_sidecar_pipe_cloexec(exec_p) != 0) {
		int e = errno;
		pthread_mutex_unlock(&g_vulpi_sidecar_fork_mu);
		snprintf(out->err_msg, sizeof(out->err_msg), "sidecar: pipe creation failed (%d)", e);
		if (in_p[0] >= 0) { close(in_p[0]); close(in_p[1]); }
		if (out_p[0] >= 0) { close(out_p[0]); close(out_p[1]); }
		if (err_p[0] >= 0) { close(err_p[0]); close(err_p[1]); }
		if (exec_p[0] >= 0) { close(exec_p[0]); close(exec_p[1]); }
		return -1;
	}

	pid_t parent_pid = getpid();
	pid_t pid = fork();
	if (pid != 0) {
		pthread_mutex_unlock(&g_vulpi_sidecar_fork_mu);
	}
	if (pid < 0) {
		snprintf(out->err_msg, sizeof(out->err_msg), "sidecar: fork failed (%d)", errno);
		close(in_p[0]); close(in_p[1]);
		close(out_p[0]); close(out_p[1]);
		close(err_p[0]); close(err_p[1]);
		close(exec_p[0]); close(exec_p[1]);
		return -1;
	}

	if (pid == 0) {
		/* Strictly async-signal-safe child setup (CONF-2, CONF-3, LIFE-4, V-4). */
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

		int exec_fd = vulpi_sidecar_move_fd_above_stdio(exec_p[1]);
		int in_fd = vulpi_sidecar_move_fd_above_stdio(in_p[0]);
		int out_fd = vulpi_sidecar_move_fd_above_stdio(out_p[1]);
		int err_fd = vulpi_sidecar_move_fd_above_stdio(err_p[1]);
		if (exec_fd < 0 || in_fd < 0 || out_fd < 0 || err_fd < 0) {
			_exit(127);
		}

		if (dup2(in_fd, STDIN_FILENO) < 0 || dup2(out_fd, STDOUT_FILENO) < 0 ||
			dup2(err_fd, STDERR_FILENO) < 0) {
			vulpi_sidecar_send_msg(exec_fd, 2, errno, "sidecar: dup2 stdio failed", NULL);
			_exit(127);
		}
		close(in_fd);
		close(out_fd);
		close(err_fd);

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
		/* CONF-2: Landlock ruleset FD was built in the parent before fork(). */
		if (cfg->landlock_ruleset_fd >= 0) {
			if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0 ||
				syscall(446 /* __NR_landlock_restrict_self */, (long)cfg->landlock_ruleset_fd, 0UL) != 0) {
				int e = errno;
				close(cfg->landlock_ruleset_fd);
				if (cfg->mandatory) {
					vulpi_sidecar_send_msg(exec_fd, 2, e, "confinement: landlock_restrict_self failed", NULL);
					_exit(127);
				}
				vulpi_sidecar_send_msg(exec_fd, 1, e, "confinement: landlock_restrict_self skipped", NULL);
			} else {
				close(cfg->landlock_ruleset_fd);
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

	out->pid = (int32_t)pid;
	out->pgid = cfg->isolate_pgid ? (int32_t)pid : (int32_t)getpgid(pid);
	if (out->pgid <= 0) {
		out->pgid = (int32_t)pid;
	}
	out->stdin_fd = (int32_t)in_p[1];
	out->stdout_fd = (int32_t)out_p[0];
	out->stderr_fd = (int32_t)err_p[0];
	return 0;
}

#if defined(__linux__)
typedef struct VulpiSidecarLauncherReq {
	const VulpiSidecarNixSpawnCfg *cfg;
	VulpiSidecarNixSpawnResult *out;
	int32_t rc;
	int done;
	pthread_cond_t done_cond;
	struct VulpiSidecarLauncherReq *next;
} VulpiSidecarLauncherReq;

static pthread_once_t g_vulpi_launcher_once = PTHREAD_ONCE_INIT;
static pthread_mutex_t g_vulpi_launcher_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_vulpi_launcher_cond = PTHREAD_COND_INITIALIZER;
static VulpiSidecarLauncherReq *g_vulpi_launcher_head = NULL;
static VulpiSidecarLauncherReq *g_vulpi_launcher_tail = NULL;
static int g_vulpi_launcher_started = 0;

static void *vulpi_sidecar_launcher_loop(void *arg) {
	(void)arg;
	for (;;) {
		pthread_mutex_lock(&g_vulpi_launcher_mu);
		while (g_vulpi_launcher_head == NULL) {
			pthread_cond_wait(&g_vulpi_launcher_cond, &g_vulpi_launcher_mu);
		}
		VulpiSidecarLauncherReq *req = g_vulpi_launcher_head;
		g_vulpi_launcher_head = req->next;
		if (g_vulpi_launcher_head == NULL) {
			g_vulpi_launcher_tail = NULL;
		}
		pthread_mutex_unlock(&g_vulpi_launcher_mu);

		int32_t rc = vulpi_sidecar_spawn_nix_direct(req->cfg, req->out);

		pthread_mutex_lock(&g_vulpi_launcher_mu);
		req->rc = rc;
		req->done = 1;
		pthread_cond_signal(&req->done_cond);
		pthread_mutex_unlock(&g_vulpi_launcher_mu);
	}
	return NULL;
}

static void vulpi_sidecar_launcher_init(void) {
	pthread_t tid;
	if (pthread_create(&tid, NULL, vulpi_sidecar_launcher_loop, NULL) == 0) {
		pthread_detach(tid);
		g_vulpi_launcher_started = 1;
	}
}
#endif

static int32_t vulpi_sidecar_spawn_nix(const VulpiSidecarNixSpawnCfg *cfg, VulpiSidecarNixSpawnResult *out) {
#if defined(__linux__)
	if (cfg != NULL && cfg->kill_on_parent_exit != 0) {
		/* On Linux, PR_SET_PDEATHSIG tracks the forking thread. Fork from a
		   dedicated process-lifetime launcher thread so sidecars started from
		   short-lived worker threads keep running until the parent process exits. */
		pthread_once(&g_vulpi_launcher_once, vulpi_sidecar_launcher_init);
		if (!g_vulpi_launcher_started) {
			memset(out, 0, sizeof(*out));
			out->stdin_fd = -1;
			out->stdout_fd = -1;
			out->stderr_fd = -1;
			snprintf(out->err_msg, sizeof(out->err_msg), "sidecar: failed to start launcher thread for kill_on_parent_exit");
			return -1;
		}
		VulpiSidecarLauncherReq req;
		memset(&req, 0, sizeof(req));
		req.cfg = cfg;
		req.out = out;
		pthread_cond_init(&req.done_cond, NULL);

		pthread_mutex_lock(&g_vulpi_launcher_mu);
		if (g_vulpi_launcher_tail != NULL) {
			g_vulpi_launcher_tail->next = &req;
		} else {
			g_vulpi_launcher_head = &req;
		}
		g_vulpi_launcher_tail = &req;
		pthread_cond_signal(&g_vulpi_launcher_cond);
		while (!req.done) {
			pthread_cond_wait(&req.done_cond, &g_vulpi_launcher_mu);
		}
		pthread_mutex_unlock(&g_vulpi_launcher_mu);
		pthread_cond_destroy(&req.done_cond);
		return req.rc;
	}
#endif
	return vulpi_sidecar_spawn_nix_direct(cfg, out);
}

static int32_t vulpi_sidecar_wait_pid_nowait(int32_t pid) {
	if (pid <= 0) {
		return -1;
	}
	for (;;) {
		siginfo_t si;
		memset(&si, 0, sizeof(si));
		int r = waitid(P_PID, (id_t)pid, &si, WEXITED | WNOWAIT);
		if (r < 0 && errno == EINTR) {
			continue;
		}
		return r == 0 ? 0 : -1;
	}
}

static int32_t vulpi_sidecar_wait_pid(int32_t pid, int32_t *exit_code, int32_t *term_signal) {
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
		*exit_code = (int32_t)WEXITSTATUS(status);
		*term_signal = 0;
	} else if (WIFSIGNALED(status)) {
		int sig = WTERMSIG(status);
		*term_signal = (int32_t)sig;
		*exit_code = (int32_t)(128 + sig);
	} else {
		*exit_code = -1;
		*term_signal = 0;
	}
	return 0;
}

/* Synchronous inherit-stdio spawn for Registry.run with LIFE-4 signal reset and V-4 FD_CLOEXEC. */
static int32_t vulpi_sidecar_run_inherit_nix(const char *exec_path, char *const *argv, char *const *envp, int32_t *out_exit_code) {
	if (exec_path == NULL || argv == NULL || out_exit_code == NULL) {
		return -1;
	}
	int exec_p[2] = {-1, -1};
	pthread_mutex_lock(&g_vulpi_sidecar_fork_mu);
	if (vulpi_sidecar_pipe_cloexec(exec_p) != 0) {
		pthread_mutex_unlock(&g_vulpi_sidecar_fork_mu);
		return -1;
	}

	pid_t pid = fork();
	if (pid != 0) {
		pthread_mutex_unlock(&g_vulpi_sidecar_fork_mu);
	}
	if (pid < 0) {
		close(exec_p[0]);
		close(exec_p[1]);
		return -1;
	}
	if (pid == 0) {
		vulpi_sidecar_reset_child_signals();
		close(exec_p[0]);
		int exec_fd = vulpi_sidecar_move_fd_above_stdio(exec_p[1]);
		if (exec_fd < 0) {
			_exit(127);
		}
		vulpi_sidecar_close_extra_fds(exec_fd);
		execve(exec_path, argv, envp);
		int e = errno;
		vulpi_sidecar_send_msg(exec_fd, 2, e, "sidecar: execve failed", exec_path);
		_exit(127);
	}

	close(exec_p[1]);
	VulpiSidecarChildMsg cmsg;
	ssize_t n = 0;
	int launch_failed = 0;
	for (;;) {
		n = read(exec_p[0], &cmsg, sizeof(cmsg));
		if (n > 0) {
			launch_failed = 1;
			break;
		}
		if (n < 0 && errno == EINTR) {
			continue;
		}
		break;
	}
	close(exec_p[0]);

	int32_t exit_code = -1;
	int32_t term_sig = 0;
	if (vulpi_sidecar_wait_pid((int32_t)pid, &exit_code, &term_sig) != 0) {
		return -1;
	}
	if (launch_failed) {
		return -1;
	}
	*out_exit_code = exit_code;
	return 0;
}

static int32_t vulpi_sidecar_write_fd_cancellable(int32_t fd, const void *buf, size_t len, volatile int32_t *cancelled, int32_t *out_errno) {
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
	return (int32_t)off;
}

static int32_t vulpi_sidecar_write_fd(int32_t fd, const void *buf, size_t len) {
	int32_t e = 0;
	return vulpi_sidecar_write_fd_cancellable(fd, buf, len, NULL, &e);
}

static int32_t vulpi_sidecar_read_fd_cancellable(int32_t fd, void *buf, size_t cap, volatile int32_t *stop_flag) {
	if (fd < 0 || buf == NULL || cap == 0) {
		return -1;
	}
	for (;;) {
		if (stop_flag != NULL && __atomic_load_n(stop_flag, __ATOMIC_ACQUIRE) != 0) {
			return 0;
		}
		ssize_t n = read(fd, buf, cap);
		if (n >= 0) {
			return (int32_t)n;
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

static int32_t vulpi_sidecar_read_fd(int32_t fd, void *buf, size_t cap) {
	return vulpi_sidecar_read_fd_cancellable(fd, buf, cap, NULL);
}

#endif
#endif
