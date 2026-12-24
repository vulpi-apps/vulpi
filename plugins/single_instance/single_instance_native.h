/* Per-user, peer-authenticated single-instance IPC forwarding channel.
 *
 * Linux:   0700 user dir + 0600 Unix stream socket + SO_PEERCRED UID verification
 *          on both server and client ends.
 * macOS:   0700 user dir + 0600 Unix stream socket + getpeereid() EUID verification
 *          on both server and client ends.
 * Windows: Named pipe embedding the user SID with protected DACL granting ONLY
 *          the current user SID, PIPE_REJECT_REMOTE_CLIENTS, and server owner
 *          SID check via GetNamedPipeServerProcessId.
 *
 * Enforces hard payload size limits and a fixed per-connection read budget so
 * another user cannot inject messages and a slow peer cannot stall the app.
 */
#ifndef VULPI_PLUGIN_SINGLE_INSTANCE_NATIVE_H
#define VULPI_PLUGIN_SINGLE_INSTANCE_NATIVE_H

#include <stdlib.h>
#include <string.h>
#include <stdio.h>

#define VULPI_SI_TRUNCATED 1
#define VULPI_SI_FOREIGN_PEER 2
#define VULPI_SI_READ_BUDGET_MS 250

#if defined(__linux__) || defined(__APPLE__)
#include <sys/types.h>
#include <sys/stat.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <poll.h>
#include <stddef.h>
#include <time.h>

#if defined(__linux__)
struct vulpi_si_cred {
    pid_t pid;
    uid_t uid;
    gid_t gid;
};
#endif

struct vulpi_si {
    int fd;
    char path[104];
};

static int vulpi_si_set_fd_flags(int fd) {
    int fd_flags = fcntl(fd, F_GETFD);
    if (fd_flags >= 0) {
        (void)fcntl(fd, F_SETFD, fd_flags | FD_CLOEXEC);
    }
    int fl = fcntl(fd, F_GETFL);
    if (fl < 0 || fcntl(fd, F_SETFL, fl | O_NONBLOCK) != 0) {
        return -1;
    }
    return 0;
}

static int vulpi_si_peer_is_self(int fd) {
#if defined(__linux__)
    struct vulpi_si_cred cred;
    socklen_t len = sizeof(cred);
    if (getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &cred, &len) != 0) return 0;
    return len == sizeof(cred) && cred.uid == geteuid();
#elif defined(__APPLE__)
    uid_t euid = (uid_t)-1;
    gid_t egid = (gid_t)-1;
    if (getpeereid(fd, &euid, &egid) != 0) return 0;
    return euid == geteuid();
#else
    (void)fd;
    return 0;
#endif
}

static int vulpi_si_dir_ok(const char *dir, int create) {
    uid_t uid = geteuid();
    if (create && mkdir(dir, 0700) != 0 && errno != EEXIST) return 0;
    int fd = open(dir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return 0;
    struct stat st;
    int ok = fstat(fd, &st) == 0 && S_ISDIR(st.st_mode) && st.st_uid == uid &&
        (st.st_mode & 077) == 0;
    close(fd);
    return ok;
}

static int vulpi_si_addr(struct sockaddr_un *addr, socklen_t *len, const char *dir,
    const char *name) {
    memset(addr, 0, sizeof(*addr));
    addr->sun_family = AF_UNIX;
    int n = snprintf(addr->sun_path, sizeof(addr->sun_path), "%s/%s", dir, name);
    if (n <= 0 || n >= (int)sizeof(addr->sun_path)) return -1;
    *len = (socklen_t)(offsetof(struct sockaddr_un, sun_path) + (size_t)n + 1);
    return 0;
}

static long long vulpi_si_now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

/* status: 1 listening (primary), 0 another live primary exists, <0 failure code. */
static void *vulpi_si_listen(const char *dir, const char *name, int *status) {
    *status = -1;
    struct sockaddr_un addr;
    socklen_t alen;
    if (!vulpi_si_dir_ok(dir, 1)) { *status = -10; return NULL; }
    if (vulpi_si_addr(&addr, &alen, dir, name) != 0) { *status = -11; return NULL; }

    int probe = socket(AF_UNIX, SOCK_STREAM, 0);
    if (probe < 0) { *status = -12; return NULL; }
    if (vulpi_si_set_fd_flags(probe) != 0) { close(probe); *status = -13; return NULL; }
    if (connect(probe, (struct sockaddr *)&addr, alen) == 0 || errno == EINPROGRESS || errno == EAGAIN) {
        close(probe);
        *status = 0;
        return NULL;
    }
    int cerr = errno;
    close(probe);
    if (cerr == ECONNREFUSED) {
        struct stat st;
        if (lstat(addr.sun_path, &st) != 0 || !S_ISSOCK(st.st_mode) ||
            st.st_uid != geteuid() || unlink(addr.sun_path) != 0) { *status = -14; return NULL; }
    } else if (cerr != ENOENT) {
        *status = -15;
        return NULL;
    }

    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) { *status = -16; return NULL; }
    if (vulpi_si_set_fd_flags(fd) != 0) { close(fd); *status = -17; return NULL; }
    if (bind(fd, (struct sockaddr *)&addr, alen) != 0) {
        if (errno == EADDRINUSE) *status = 0;
        else *status = -18;
        close(fd);
        return NULL;
    }
    if (chmod(addr.sun_path, 0600) != 0 || listen(fd, 8) != 0) {
        unlink(addr.sun_path);
        close(fd);
        *status = -19;
        return NULL;
    }
    struct vulpi_si *h = (struct vulpi_si *)calloc(1, sizeof(*h));
    if (!h) { unlink(addr.sun_path); close(fd); *status = -20; return NULL; }
    h->fd = fd;
    snprintf(h->path, sizeof(h->path), "%s", addr.sun_path);
    *status = 1;
    return h;
}

/* Waits up to timeout_ms for a peer connection and reads up to cap bytes.
 * Returns -1 when no peer connected, 0 on empty/foreign peer, >0 byte count. */
static int vulpi_si_poll_take(void *handle, char *buf, int cap, int timeout_ms, int *flags) {
    struct vulpi_si *h = (struct vulpi_si *)handle;
    *flags = 0;
    if (!h || cap <= 0) return -1;
    struct pollfd lpfd = { h->fd, POLLIN, 0 };
    int lpr = poll(&lpfd, 1, timeout_ms);
    if (lpr <= 0) return -1;

    int c;
    do { c = accept(h->fd, NULL, NULL); } while (c < 0 && errno == EINTR);
    if (c < 0) return -1;
    if (vulpi_si_set_fd_flags(c) != 0) { close(c); return -1; }
    if (!vulpi_si_peer_is_self(c)) {
        close(c);
        *flags |= VULPI_SI_FOREIGN_PEER;
        return 0;
    }
    int len = 0;
    long long deadline = vulpi_si_now_ms() + VULPI_SI_READ_BUDGET_MS;
    for (;;) {
        long long left = deadline - vulpi_si_now_ms();
        if (left < 0) left = 0;
        struct pollfd pfd = { c, POLLIN, 0 };
        int pr = poll(&pfd, 1, (int)left);
        if (pr < 0 && errno == EINTR) continue;
        if (pr <= 0) break;
        ssize_t n = read(c, buf + len, (size_t)(cap - len));
        if (n < 0 && (errno == EINTR || errno == EAGAIN)) continue;
        if (n <= 0) break;
        len += (int)n;
        if (len >= cap) {
            /* Probe for one extra byte to detect truncation accurately. */
            char extra;
            ssize_t more = read(c, &extra, 1);
            if (more > 0) *flags |= VULPI_SI_TRUNCATED;
            break;
        }
    }
    close(c);
    return len;
}

static void vulpi_si_close(void *handle) {
    struct vulpi_si *h = (struct vulpi_si *)handle;
    if (!h) return;
    close(h->fd);
    unlink(h->path);
    free(h);
}

static int vulpi_si_send(const char *dir, const char *name, const char *buf, int len) {
    struct sockaddr_un addr;
    socklen_t alen;
    if (!vulpi_si_dir_ok(dir, 0) || vulpi_si_addr(&addr, &alen, dir, name) != 0) return -1;
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    int fd_flags = fcntl(fd, F_GETFD);
    if (fd_flags >= 0) (void)fcntl(fd, F_SETFD, fd_flags | FD_CLOEXEC);
    if (connect(fd, (struct sockaddr *)&addr, alen) != 0) {
        close(fd);
        return -1;
    }
    if (!vulpi_si_peer_is_self(fd)) {
        close(fd);
        return -1;
    }
    int off = 0;
    while (off < len) {
        ssize_t n = write(fd, buf + off, (size_t)(len - off));
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { close(fd); return -1; }
        off += (int)n;
    }
    close(fd);
    return 0;
}

#elif defined(_WIN32)
#include <windows.h>
#include <sddl.h>
#include <wchar.h>

struct vulpi_si {
    HANDLE pipe;
    HANDLE event;
    OVERLAPPED ov;
    int connecting;
    wchar_t name[256];
    wchar_t sid[128];
};

static int vulpi_si_user_sid(HANDLE token, wchar_t *out, size_t cap) {
    DWORD need = 0;
    GetTokenInformation(token, TokenUser, NULL, 0, &need);
    if (need == 0) return 0;
    TOKEN_USER *user = (TOKEN_USER *)calloc(1, need);
    if (!user) return 0;
    LPWSTR text = NULL;
    int ok = GetTokenInformation(token, TokenUser, user, need, &need) &&
        ConvertSidToStringSidW(user->User.Sid, &text);
    if (ok) {
        ok = wcslen(text) < cap; // DevSkim: ignore DS154189 (length checked against cap)
        if (ok) wcscpy(out, text); // DevSkim: ignore DS154189 (bounded by the check above)
    }
    if (text) LocalFree(text);
    free(user);
    return ok;
}

static int vulpi_si_self_sid(wchar_t *out, size_t cap) {
    HANDLE token;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return 0;
    int ok = vulpi_si_user_sid(token, out, cap);
    CloseHandle(token);
    return ok;
}

static int vulpi_si_pipe_name(wchar_t *out, size_t cap, const wchar_t *sid, const char *name) {
    wchar_t wname[96];
    if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, name, -1, wname, 96)) return 0;
    int n = swprintf(out, cap, L"\\\\.\\pipe\\vulpi-si-%ls-%ls", sid, wname); // DevSkim: ignore DS154189 (size-bounded swprintf)
    return n > 0 && (size_t)n < cap;
}

static HANDLE vulpi_si_create_pipe(const wchar_t *name, const wchar_t *sid) {
    wchar_t sddl[200];
    if (swprintf(sddl, 200, L"D:P(A;;GA;;;%ls)", sid) <= 0) return INVALID_HANDLE_VALUE; // DevSkim: ignore DS154189 (size-bounded swprintf)
    PSECURITY_DESCRIPTOR sd = NULL;
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl, SDDL_REVISION_1, &sd, NULL))
        return INVALID_HANDLE_VALUE;
    SECURITY_ATTRIBUTES sa;
    sa.nLength = sizeof(sa);
    sa.lpSecurityDescriptor = sd;
    sa.bInheritHandle = FALSE;
    HANDLE pipe = CreateNamedPipeW(name,
        PIPE_ACCESS_INBOUND | FILE_FLAG_OVERLAPPED | FILE_FLAG_FIRST_PIPE_INSTANCE,
        PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
        4, 0, 65536, 0, &sa);
    LocalFree(sd);
    return pipe;
}

static void *vulpi_si_listen(const char *dir, const char *name, int *status) {
    (void)dir;
    *status = -1;
    struct vulpi_si *h = (struct vulpi_si *)calloc(1, sizeof(*h));
    if (!h) return NULL;
    if (!vulpi_si_self_sid(h->sid, 128) || !vulpi_si_pipe_name(h->name, 256, h->sid, name)) {
        free(h);
        return NULL;
    }
    h->pipe = vulpi_si_create_pipe(h->name, h->sid);
    if (h->pipe == INVALID_HANDLE_VALUE) {
        DWORD err = GetLastError();
        free(h);
        if (err == ERROR_ACCESS_DENIED || err == ERROR_PIPE_BUSY) *status = 0;
        return NULL;
    }
    h->event = CreateEventW(NULL, TRUE, FALSE, NULL);
    if (!h->event) { CloseHandle(h->pipe); free(h); return NULL; }
    h->ov.hEvent = h->event;
    *status = 1;
    return h;
}

static int vulpi_si_poll_take(void *handle, char *buf, int cap, int timeout_ms, int *flags) {
    struct vulpi_si *h = (struct vulpi_si *)handle;
    *flags = 0;
    if (!h || cap <= 0) return -1;
    if (!h->connecting) {
        ResetEvent(h->event);
        memset(&h->ov, 0, sizeof(h->ov));
        h->ov.hEvent = h->event;
        if (ConnectNamedPipe(h->pipe, &h->ov)) {
            SetEvent(h->event);
            h->connecting = 1;
        } else {
            DWORD err = GetLastError();
            if (err == ERROR_IO_PENDING) h->connecting = 1;
            else if (err == ERROR_PIPE_CONNECTED) { SetEvent(h->event); h->connecting = 1; }
            else return -1;
        }
    }
    DWORD wait_ms = timeout_ms > 0 ? (DWORD)timeout_ms : 0;
    if (WaitForSingleObject(h->event, wait_ms) != WAIT_OBJECT_0) return -1;
    h->connecting = 0;
    int len = 0;
    DWORD deadline = GetTickCount() + VULPI_SI_READ_BUDGET_MS;
    for (;;) {
        DWORD got = 0;
        OVERLAPPED rov;
        memset(&rov, 0, sizeof(rov));
        rov.hEvent = CreateEventW(NULL, TRUE, FALSE, NULL);
        if (!rov.hEvent) break;
        BOOL ok = ReadFile(h->pipe, buf + len, (DWORD)(cap - len), &got, &rov);
        if (!ok && GetLastError() == ERROR_IO_PENDING) {
            LONG left = (LONG)(deadline - GetTickCount());
            if (left < 0) left = 0;
            if (WaitForSingleObject(rov.hEvent, (DWORD)left) != WAIT_OBJECT_0) {
                CancelIoEx(h->pipe, &rov);
            }
            ok = GetOverlappedResult(h->pipe, &rov, &got, TRUE);
        }
        CloseHandle(rov.hEvent);
        if (!ok || got == 0) break;
        len += (int)got;
        if (len >= cap) { *flags |= VULPI_SI_TRUNCATED; break; }
    }
    DisconnectNamedPipe(h->pipe);
    return len;
}

static void vulpi_si_close(void *handle) {
    struct vulpi_si *h = (struct vulpi_si *)handle;
    if (!h) return;
    if (h->pipe != INVALID_HANDLE_VALUE) {
        CancelIoEx(h->pipe, NULL);
        CloseHandle(h->pipe);
    }
    if (h->event) CloseHandle(h->event);
    free(h);
}

static int vulpi_si_server_is_self(HANDLE pipe, const wchar_t *sid) {
    ULONG pid = 0;
    if (!GetNamedPipeServerProcessId(pipe, &pid)) return 0;
    HANDLE proc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
    if (!proc) return 0;
    HANDLE token;
    int ok = 0;
    if (OpenProcessToken(proc, TOKEN_QUERY, &token)) {
        wchar_t other[128];
        ok = vulpi_si_user_sid(token, other, 128) && wcscmp(other, sid) == 0;
        CloseHandle(token);
    }
    CloseHandle(proc);
    return ok;
}

static int vulpi_si_send(const char *dir, const char *name, const char *buf, int len) {
    (void)dir;
    wchar_t sid[128], pipe_name[256];
    if (!vulpi_si_self_sid(sid, 128) || !vulpi_si_pipe_name(pipe_name, 256, sid, name)) return -1;
    HANDLE pipe = INVALID_HANDLE_VALUE;
    for (int attempt = 0; attempt < 3; attempt++) {
        pipe = CreateFileW(pipe_name, GENERIC_WRITE, 0, NULL, OPEN_EXISTING,
            SECURITY_SQOS_PRESENT | SECURITY_ANONYMOUS, NULL);
        if (pipe != INVALID_HANDLE_VALUE) break;
        if (GetLastError() != ERROR_PIPE_BUSY || !WaitNamedPipeW(pipe_name, 1000)) return -1;
    }
    if (pipe == INVALID_HANDLE_VALUE) return -1;
    if (!vulpi_si_server_is_self(pipe, sid)) { CloseHandle(pipe); return -1; }
    int off = 0;
    while (off < len) {
        DWORD wrote = 0;
        if (!WriteFile(pipe, buf + off, (DWORD)(len - off), &wrote, NULL) || wrote == 0) {
            CloseHandle(pipe);
            return -1;
        }
        off += (int)wrote;
    }
    CloseHandle(pipe);
    return 0;
}
#endif
#endif
