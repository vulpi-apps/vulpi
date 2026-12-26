#ifndef VULPI_TERMINAL_PTY_NIX_NATIVE_H
#define VULPI_TERMINAL_PTY_NIX_NATIVE_H

#if (defined(__linux__) && !defined(__ANDROID__)) || defined(__APPLE__)

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <termios.h>
#include <unistd.h>

typedef struct {
    int32_t pid;
    int32_t pgid;
    int32_t master_fd;
    char err_msg[256];
} VulpiTermPtyNixResult;

static void vulpi_term_set_err(char *buf, size_t cap, const char *prefix, int err_no) {
    if (!buf || cap == 0) {
        return;
    }
    if (err_no != 0) {
        snprintf(buf, cap, "%s (errno=%d)", prefix, err_no);
    } else {
        snprintf(buf, cap, "%s", prefix);
    }
}

static int vulpi_term_open_pty_master(char *slave_path, size_t slave_cap, char *err_msg, size_t err_cap) {
#if defined(__linux__)
    int master = open("/dev/ptmx", O_RDWR | O_NOCTTY | O_CLOEXEC);
    if (master < 0) {
        vulpi_term_set_err(err_msg, err_cap, "open(/dev/ptmx) failed", errno);
        return -1;
    }
    int unlock = 0;
    if (ioctl(master, TIOCSPTLCK, &unlock) != 0) {
        int saved = errno;
        close(master);
        vulpi_term_set_err(err_msg, err_cap, "ioctl(TIOCSPTLCK) failed", saved);
        return -1;
    }
    unsigned int ptn = 0;
    if (ioctl(master, TIOCGPTN, &ptn) != 0) {
        int saved = errno;
        close(master);
        vulpi_term_set_err(err_msg, err_cap, "ioctl(TIOCGPTN) failed", saved);
        return -1;
    }
    int n = snprintf(slave_path, slave_cap, "/dev/pts/%u", ptn);
    if (n <= 0 || (size_t)n >= slave_cap) {
        close(master);
        vulpi_term_set_err(err_msg, err_cap, "slave PTY path overflow", 0);
        return -1;
    }
    return master;
#elif defined(__APPLE__)
    int master = posix_openpt(O_RDWR | O_NOCTTY);
    if (master < 0) {
        vulpi_term_set_err(err_msg, err_cap, "posix_openpt failed", errno);
        return -1;
    }
    (void)fcntl(master, F_SETFD, FD_CLOEXEC);
    if (grantpt(master) != 0 || unlockpt(master) != 0) {
        int saved = errno;
        close(master);
        vulpi_term_set_err(err_msg, err_cap, "grantpt/unlockpt failed", saved);
        return -1;
    }
#ifdef TIOCPTYGNAME
    char name_buf[128];
    memset(name_buf, 0, sizeof(name_buf));
    if (ioctl(master, TIOCPTYGNAME, name_buf) == 0 && name_buf[0] != '\0') {
        snprintf(slave_path, slave_cap, "%s", name_buf);
        return master;
    }
#endif
    char *pts = ptsname(master);
    if (!pts) {
        int saved = errno;
        close(master);
        vulpi_term_set_err(err_msg, err_cap, "ptsname failed", saved);
        return -1;
    }
    snprintf(slave_path, slave_cap, "%s", pts);
    return master;
#else
    (void)slave_path;
    (void)slave_cap;
    vulpi_term_set_err(err_msg, err_cap, "PTY unsupported on this target", 0);
    return -1;
#endif
}

static int vulpi_term_pty_spawn_nix(
    const char *exec_path,
    char *const argv[],
    char *const envp[],
    const char *working_dir,
    uint16_t cols,
    uint16_t rows,
    VulpiTermPtyNixResult *out) {
    if (!exec_path || !argv || !envp || !out) {
        return -1;
    }
    memset(out, 0, sizeof(*out));
    out->master_fd = -1;

    char slave_path[128];
    memset(slave_path, 0, sizeof(slave_path));
    int master = vulpi_term_open_pty_master(slave_path, sizeof(slave_path), out->err_msg, sizeof(out->err_msg));
    if (master < 0) {
        return -1;
    }

    struct winsize ws;
    memset(&ws, 0, sizeof(ws));
    ws.ws_col = cols;
    ws.ws_row = rows;
    (void)ioctl(master, TIOCSWINSZ, &ws);

    int err_pipe[2] = { -1, -1 };
    if (pipe(err_pipe) != 0) {
        int saved = errno;
        close(master);
        vulpi_term_set_err(out->err_msg, sizeof(out->err_msg), "pipe() failed", saved);
        return -1;
    }
    (void)fcntl(err_pipe[0], F_SETFD, FD_CLOEXEC);
    (void)fcntl(err_pipe[1], F_SETFD, FD_CLOEXEC);

    pid_t pid = fork();
    if (pid < 0) {
        int saved = errno;
        close(err_pipe[0]);
        close(err_pipe[1]);
        close(master);
        vulpi_term_set_err(out->err_msg, sizeof(out->err_msg), "fork() failed", saved);
        return -1;
    }

    if (pid == 0) {
        close(err_pipe[0]);
        close(master);

        if (setsid() < 0) {
            int e = errno;
            (void)write(err_pipe[1], &e, sizeof(e));
            _exit(127);
        }

        int slave = open(slave_path, O_RDWR);
        if (slave < 0) {
            int e = errno;
            (void)write(err_pipe[1], &e, sizeof(e));
            _exit(127);
        }

#ifdef TIOCSCTTY
        (void)ioctl(slave, TIOCSCTTY, 0);
#endif
        (void)ioctl(slave, TIOCSWINSZ, &ws);

        if (dup2(slave, STDIN_FILENO) < 0 ||
            dup2(slave, STDOUT_FILENO) < 0 ||
            dup2(slave, STDERR_FILENO) < 0) {
            int e = errno;
            (void)write(err_pipe[1], &e, sizeof(e));
            _exit(127);
        }
        if (slave > STDERR_FILENO) {
            close(slave);
        }

        /* Reset signal dispositions inherited from the parent host. */
        signal(SIGINT, SIG_DFL);
        signal(SIGQUIT, SIG_DFL);
        signal(SIGTSTP, SIG_DFL);
        signal(SIGTTIN, SIG_DFL);
        signal(SIGTTOU, SIG_DFL);
        signal(SIGPIPE, SIG_DFL);
        signal(SIGTERM, SIG_DFL);
        signal(SIGHUP, SIG_DFL);

        /* Close inherited extra file descriptors except err_pipe[1]. */
        long max_fd = sysconf(_SC_OPEN_MAX);
        if (max_fd < 0 || max_fd > 4096) {
            max_fd = 1024;
        }
        for (int fd = 3; fd < (int)max_fd; fd++) {
            if (fd != err_pipe[1]) {
                close(fd);
            }
        }

        if (working_dir && working_dir[0] != '\0') {
            if (chdir(working_dir) != 0) {
                int e = errno;
                (void)write(err_pipe[1], &e, sizeof(e));
                _exit(127);
            }
        }

        execve(exec_path, argv, envp);
        int e = errno;
        (void)write(err_pipe[1], &e, sizeof(e));
        _exit(127);
    }

    close(err_pipe[1]);
    int child_errno = 0;
    ssize_t nread = read(err_pipe[0], &child_errno, sizeof(child_errno));
    close(err_pipe[0]);

    if (nread > 0) {
        int status = 0;
        (void)waitpid(pid, &status, 0);
        close(master);
        vulpi_term_set_err(out->err_msg, sizeof(out->err_msg), "child exec failed", child_errno);
        return -1;
    }

    out->pid = (int32_t)pid;
    out->pgid = (int32_t)pid;
    out->master_fd = (int32_t)master;
    return 0;
}

/*
 * Polls master_fd with a short timeout so stop_flag wakes the reader promptly.
 * Returns >0 bytes read, 0 on timeout (retry), -1 on EOF/closed/error.
 */
static int32_t vulpi_term_pty_read_nix(
    int32_t master_fd,
    void *buf,
    size_t cap,
    int32_t timeout_ms,
    const volatile int32_t *stop_flag) {
    if (master_fd < 0 || !buf || cap == 0) {
        return -1;
    }
    if (stop_flag && *stop_flag != 0) {
        return -1;
    }
    struct pollfd pfd;
    pfd.fd = master_fd;
    pfd.events = POLLIN;
    pfd.revents = 0;
    int prc = poll(&pfd, 1, timeout_ms);
    if (prc == 0) {
        return 0;
    }
    if (prc < 0) {
        if (errno == EINTR) {
            return 0;
        }
        return -1;
    }
    if (pfd.revents & POLLIN) {
        ssize_t n = read(master_fd, buf, cap);
        if (n > 0) {
            return (int32_t)n;
        }
        if (n < 0 && (errno == EINTR || errno == EAGAIN)) {
            return 0;
        }
        return -1;
    }
    if (pfd.revents & (POLLHUP | POLLERR | POLLNVAL)) {
        return -1;
    }
    return 0;
}

static int32_t vulpi_term_pty_write_nix(int32_t master_fd, const void *buf, size_t len) {
    if (master_fd < 0) {
        return -1;
    }
    if (len == 0) {
        return 0;
    }
    const uint8_t *p = (const uint8_t *)buf;
    size_t total = 0;
    while (total < len) {
        ssize_t n = write(master_fd, p + total, len - total);
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            return -1;
        }
        if (n == 0) {
            break;
        }
        total += (size_t)n;
    }
    return (int32_t)total;
}

static int32_t vulpi_term_pty_resize_nix(int32_t master_fd, int32_t pgid, uint16_t cols, uint16_t rows) {
    if (master_fd < 0) {
        return -1;
    }
    struct winsize ws;
    memset(&ws, 0, sizeof(ws));
    ws.ws_col = cols;
    ws.ws_row = rows;
    if (ioctl(master_fd, TIOCSWINSZ, &ws) != 0) {
        return -1;
    }
    if (pgid > 0) {
        (void)kill(-(pid_t)pgid, SIGWINCH);
    }
    return 0;
}

static int32_t vulpi_term_pty_signal_nix(int32_t pgid, int32_t pid, int32_t sig) {
    if (pgid > 0) {
        if (kill(-(pid_t)pgid, sig) == 0) {
            return 0;
        }
    }
    if (pid > 0) {
        return kill((pid_t)pid, sig) == 0 ? 0 : -1;
    }
    return -1;
}

/*
 * Returns 1 if child exited (setting exit_code/term_signal), 0 if still running, -1 on error.
 */
static int32_t vulpi_term_pty_wait_nix(int32_t pid, int32_t blocking, int32_t *exit_code, int32_t *term_signal) {
    if (pid <= 0) {
        return -1;
    }
    int status = 0;
    pid_t rc = waitpid((pid_t)pid, &status, blocking ? 0 : WNOHANG);
    if (rc == 0) {
        return 0;
    }
    if (rc < 0) {
        if (errno == ECHILD) {
            return 1;
        }
        return -1;
    }
    if (WIFEXITED(status)) {
        if (exit_code) *exit_code = WEXITSTATUS(status);
        if (term_signal) *term_signal = 0;
    } else if (WIFSIGNALED(status)) {
        if (exit_code) *exit_code = 128 + WTERMSIG(status);
        if (term_signal) *term_signal = WTERMSIG(status);
    }
    return 1;
}

static void vulpi_term_pty_close_fd(int32_t fd) {
    if (fd >= 0) {
        close(fd);
    }
}

#endif /* (__linux__ && !__ANDROID__) || __APPLE__ */

#endif /* VULPI_TERMINAL_PTY_NIX_NATIVE_H */
