// Per-user, permission-restricted channel that forwards launch URLs from a
// second process to the running instance.
//
// Linux: unix stream socket in a 0700 directory, 0600 socket, peer uid
// checked with SO_PEERCRED on both ends.
// Windows: named pipe whose name embeds the user SID, protected DACL that
// grants access to that user only, remote clients rejected, server process
// owner verified by the client.
#ifndef VULPI_DEEP_LINK_FORWARD_NATIVE_H
#define VULPI_DEEP_LINK_FORWARD_NATIVE_H
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

// Result flags reported by vulpi_dl_take.
#define VULPI_DL_TRUNCATED 1
#define VULPI_DL_FOREIGN_PEER 2
// Total time a single connection may take to deliver its payload.
#define VULPI_DL_READ_BUDGET_MS 100

#if defined(__linux__)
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

// Same layout as the kernel's struct ucred; declared locally so the shim does
// not depend on _GNU_SOURCE.
struct vulpi_dl_cred {
    pid_t pid;
    uid_t uid;
    gid_t gid;
};

struct vulpi_dl {
    int fd;
    char path[108];
};

static int vulpi_dl_peer_is_self(int fd) {
    struct vulpi_dl_cred cred;
    socklen_t len = sizeof(cred);
    if (getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &cred, &len) != 0) return 0;
    return len == sizeof(cred) && cred.uid == geteuid();
}

// The channel directory must be a real directory owned by the current user
// and inaccessible to everybody else.
static int vulpi_dl_dir_ok(const char *dir, int create) {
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

static int vulpi_dl_addr(struct sockaddr_un *addr, socklen_t *len, const char *dir,
    const char *name) {
    memset(addr, 0, sizeof(*addr));
    addr->sun_family = AF_UNIX;
    int n = snprintf(addr->sun_path, sizeof(addr->sun_path), "%s/%s", dir, name);
    if (n <= 0 || n >= (int)sizeof(addr->sun_path)) return -1;
    *len = (socklen_t)(offsetof(struct sockaddr_un, sun_path) + (size_t)n + 1);
    return 0;
}

// status: 1 listening, 0 another live listener exists, -1 failure.
static void *vulpi_dl_listen(const char *dir, const char *name, int *status) {
    *status = -1;
    struct sockaddr_un addr;
    socklen_t alen;
    if (!vulpi_dl_dir_ok(dir, 1) || vulpi_dl_addr(&addr, &alen, dir, name) != 0) return NULL;
    // A live listener keeps ownership of the endpoint; only a dead socket
    // file owned by this user is replaced.
    int probe = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
    if (probe < 0) return NULL;
    if (connect(probe, (struct sockaddr *)&addr, alen) == 0 || errno == EAGAIN) {
        close(probe);
        *status = 0;
        return NULL;
    }
    int cerr = errno;
    close(probe);
    if (cerr == ECONNREFUSED) {
        struct stat st;
        if (lstat(addr.sun_path, &st) != 0 || !S_ISSOCK(st.st_mode) ||
            st.st_uid != geteuid() || unlink(addr.sun_path) != 0) return NULL;
    } else if (cerr != ENOENT) {
        return NULL;
    }
    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
    if (fd < 0) return NULL;
    if (bind(fd, (struct sockaddr *)&addr, alen) != 0) { close(fd); return NULL; }
    if (chmod(addr.sun_path, 0600) != 0 || listen(fd, 8) != 0) {
        unlink(addr.sun_path);
        close(fd);
        return NULL;
    }
    struct vulpi_dl *h = (struct vulpi_dl *)calloc(1, sizeof(*h));
    if (!h) { unlink(addr.sun_path); close(fd); return NULL; }
    h->fd = fd;
    memcpy(h->path, addr.sun_path, sizeof(h->path)); // DevSkim: ignore DS121708 (same-size copy)
    *status = 1;
    return h;
}

static long long vulpi_dl_now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

// Accepts at most one pending connection without blocking. Returns -1 when
// no connection is waiting, otherwise the number of payload bytes written to
// buf. A peer that belongs to another user is closed unread (flag set).
static int vulpi_dl_take(void *handle, char *buf, int cap, int *flags) {
    struct vulpi_dl *h = (struct vulpi_dl *)handle;
    *flags = 0;
    if (!h || cap <= 0) return -1;
    int c;
    do { c = accept4(h->fd, NULL, NULL, SOCK_CLOEXEC | SOCK_NONBLOCK); }
    while (c < 0 && errno == EINTR);
    if (c < 0) return -1;
    if (!vulpi_dl_peer_is_self(c)) {
        close(c);
        *flags |= VULPI_DL_FOREIGN_PEER;
        return 0;
    }
    int len = 0;
    long long deadline = vulpi_dl_now_ms() + VULPI_DL_READ_BUDGET_MS;
    for (;;) {
        long long left = deadline - vulpi_dl_now_ms();
        if (left < 0) left = 0;
        struct pollfd pfd = { c, POLLIN, 0 };
        int pr = poll(&pfd, 1, (int)left);
        if (pr < 0 && errno == EINTR) continue;
        if (pr <= 0) break;
        ssize_t n = read(c, buf + len, (size_t)(cap - len));
        if (n < 0 && (errno == EINTR || errno == EAGAIN)) continue;
        if (n <= 0) break;
        len += (int)n;
        if (len >= cap) { *flags |= VULPI_DL_TRUNCATED; break; }
    }
    close(c);
    return len;
}

static void vulpi_dl_close(void *handle) {
    struct vulpi_dl *h = (struct vulpi_dl *)handle;
    if (!h) return;
    unlink(h->path);
    close(h->fd);
    free(h);
}

// Returns 0 on success, -1 when no trusted listener accepted the payload.
static int vulpi_dl_send(const char *dir, const char *name, const char *buf, int len) {
    struct sockaddr_un addr;
    socklen_t alen;
    if (!vulpi_dl_dir_ok(dir, 0) || vulpi_dl_addr(&addr, &alen, dir, name) != 0) return -1;
    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (fd < 0) return -1;
    struct timeval tv = { 1, 0 };
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
    int rc;
    do { rc = connect(fd, (struct sockaddr *)&addr, alen); } while (rc != 0 && errno == EINTR);
    // Never hand URLs to a socket owned by another user.
    if (rc != 0 || !vulpi_dl_peer_is_self(fd)) { close(fd); return -1; }
    int off = 0;
    while (off < len) {
        ssize_t n = send(fd, buf + off, (size_t)(len - off), MSG_NOSIGNAL);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { close(fd); return -1; }
        off += (int)n;
    }
    shutdown(fd, SHUT_WR);
    close(fd);
    return 0;
}

#elif defined(_WIN32)
#include <windows.h>
#include <sddl.h>
#include <wchar.h>

struct vulpi_dl {
    HANDLE pipe;
    HANDLE event;
    OVERLAPPED ov;
    int connecting;
    wchar_t name[256];
    wchar_t sid[128];
};

static int vulpi_dl_user_sid(HANDLE token, wchar_t *out, size_t cap) {
    DWORD need = 0;
    GetTokenInformation(token, TokenUser, NULL, 0, &need);
    if (need == 0) return 0;
    TOKEN_USER *user = (TOKEN_USER *)malloc(need); // DevSkim: ignore DS161085 (size from GetTokenInformation)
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

static int vulpi_dl_self_sid(wchar_t *out, size_t cap) {
    HANDLE token;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return 0;
    int ok = vulpi_dl_user_sid(token, out, cap);
    CloseHandle(token);
    return ok;
}

static int vulpi_dl_pipe_name(wchar_t *out, size_t cap, const wchar_t *sid, const char *name) {
    wchar_t wname[96];
    if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, name, -1, wname, 96)) return 0;
    int n = swprintf(out, cap, L"\\\\.\\pipe\\vulpi-dl-%ls-%ls", sid, wname); // DevSkim: ignore DS154189 (size-bounded swprintf)
    return n > 0 && (size_t)n < cap;
}

static HANDLE vulpi_dl_create_instance(const wchar_t *name, const wchar_t *sid, int first) {
    wchar_t sddl[200];
    // Protected DACL: generic-all for the current user only.
    if (swprintf(sddl, 200, L"D:P(A;;GA;;;%ls)", sid) <= 0) return INVALID_HANDLE_VALUE; // DevSkim: ignore DS154189 (size-bounded swprintf)
    PSECURITY_DESCRIPTOR sd = NULL;
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl, SDDL_REVISION_1, &sd, NULL))
        return INVALID_HANDLE_VALUE;
    SECURITY_ATTRIBUTES sa;
    sa.nLength = sizeof(sa);
    sa.lpSecurityDescriptor = sd;
    sa.bInheritHandle = FALSE;
    DWORD open_mode = PIPE_ACCESS_INBOUND | FILE_FLAG_OVERLAPPED |
        (first ? FILE_FLAG_FIRST_PIPE_INSTANCE : 0);
    HANDLE pipe = CreateNamedPipeW(name, open_mode,
        PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
        4, 0, 65536, 0, &sa);
    LocalFree(sd);
    return pipe;
}

// status: 1 listening, 0 another listener owns the pipe, -1 failure.
static void *vulpi_dl_listen(const char *dir, const char *name, int *status) {
    (void)dir;
    *status = -1;
    struct vulpi_dl *h = (struct vulpi_dl *)calloc(1, sizeof(*h));
    if (!h) return NULL;
    if (!vulpi_dl_self_sid(h->sid, 128) || !vulpi_dl_pipe_name(h->name, 256, h->sid, name)) {
        free(h);
        return NULL;
    }
    h->pipe = vulpi_dl_create_instance(h->name, h->sid, 1);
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

static int vulpi_dl_take(void *handle, char *buf, int cap, int *flags) {
    struct vulpi_dl *h = (struct vulpi_dl *)handle;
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
    if (WaitForSingleObject(h->event, 0) != WAIT_OBJECT_0) return -1;
    h->connecting = 0;
    int len = 0;
    DWORD deadline = GetTickCount() + VULPI_DL_READ_BUDGET_MS;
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
        if (len >= cap) { *flags |= VULPI_DL_TRUNCATED; break; }
    }
    DisconnectNamedPipe(h->pipe);
    return len;
}

static void vulpi_dl_close(void *handle) {
    struct vulpi_dl *h = (struct vulpi_dl *)handle;
    if (!h) return;
    if (h->pipe != INVALID_HANDLE_VALUE) {
        CancelIoEx(h->pipe, NULL);
        CloseHandle(h->pipe);
    }
    if (h->event) CloseHandle(h->event);
    free(h);
}

// True when the process serving the pipe runs as the current user.
static int vulpi_dl_server_is_self(HANDLE pipe, const wchar_t *sid) {
    ULONG pid = 0;
    if (!GetNamedPipeServerProcessId(pipe, &pid)) return 0;
    HANDLE proc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
    if (!proc) return 0;
    HANDLE token;
    int ok = 0;
    if (OpenProcessToken(proc, TOKEN_QUERY, &token)) {
        wchar_t other[128];
        ok = vulpi_dl_user_sid(token, other, 128) && wcscmp(other, sid) == 0;
        CloseHandle(token);
    }
    CloseHandle(proc);
    return ok;
}

static int vulpi_dl_send(const char *dir, const char *name, const char *buf, int len) {
    (void)dir;
    wchar_t sid[128], pipe_name[256];
    if (!vulpi_dl_self_sid(sid, 128) || !vulpi_dl_pipe_name(pipe_name, 256, sid, name)) return -1;
    HANDLE pipe = INVALID_HANDLE_VALUE;
    for (int attempt = 0; attempt < 3; attempt++) {
        pipe = CreateFileW(pipe_name, GENERIC_WRITE, 0, NULL, OPEN_EXISTING,
            SECURITY_SQOS_PRESENT | SECURITY_ANONYMOUS, NULL);
        if (pipe != INVALID_HANDLE_VALUE) break;
        if (GetLastError() != ERROR_PIPE_BUSY || !WaitNamedPipeW(pipe_name, 1000)) return -1;
    }
    if (pipe == INVALID_HANDLE_VALUE) return -1;
    if (!vulpi_dl_server_is_self(pipe, sid)) { CloseHandle(pipe); return -1; }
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
