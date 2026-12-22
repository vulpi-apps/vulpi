#ifndef VULPI_CLI_WATCH_LINUX_NATIVE_H
#define VULPI_CLI_WATCH_LINUX_NATIVE_H

#include <errno.h>
#include <poll.h>
#include <stdint.h>
#include <sys/inotify.h>
#include <unistd.h>

static int32_t vulpi_inotify_open(void) {
    return (int32_t)inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
}

static int32_t vulpi_inotify_add(int32_t fd, const char *path) {
    if (fd < 0 || path == NULL) {
        return -1;
    }
    uint32_t mask = IN_MODIFY | IN_CLOSE_WRITE | IN_CREATE | IN_DELETE |
                    IN_MOVED_FROM | IN_MOVED_TO | IN_ATTRIB;
    return (int32_t)inotify_add_watch((int)fd, path, mask);
}

static int32_t vulpi_inotify_wait(int32_t fd, int32_t timeout_ms) {
    if (fd < 0) {
        return -1;
    }
    struct pollfd pfd;
    pfd.fd = (int)fd;
    pfd.events = POLLIN;
    pfd.revents = 0;
    int rc = poll(&pfd, 1, (int)timeout_ms);
    if (rc < 0) {
        if (errno == EINTR) {
            return 0;
        }
        return -1;
    }
    if (rc == 0) {
        return 0;
    }
    char buf[4096];
    while (read((int)fd, buf, sizeof(buf)) > 0) {
    }
    return 1;
}

static void vulpi_inotify_close(int32_t fd) {
    if (fd >= 0) {
        close((int)fd);
    }
}

#endif
