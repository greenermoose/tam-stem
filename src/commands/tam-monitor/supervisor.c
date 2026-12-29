#define _GNU_SOURCE
#include "native-preview.h"
#include <tam_display.h>
#include <tam_vt.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>
#include "worker.h"

bool supervisor_socket_path(unsigned vt_number, char *out, size_t cap, bool create_dir)
{
    if (!out || cap < 64) return false;
    char dir[256] = {0};
    const char *override_dir = getenv("TAM_MONITOR_RUNTIME_DIR");
    const char *xdg = getenv("XDG_RUNTIME_DIR");
    uid_t uid = getuid();
    if (override_dir && *override_dir == '/' && strlen(override_dir) < 180) {
        snprintf(dir, sizeof(dir), "%s", override_dir);
    } else if (xdg && *xdg == '/' && strlen(xdg) < 180) {
        struct stat st;
        if (lstat(xdg, &st) == 0 && S_ISDIR(st.st_mode) && st.st_uid == uid && (st.st_mode & 0077) == 0)
            snprintf(dir, sizeof(dir), "%s/tam-monitor", xdg);
    }
    if (!dir[0])
        snprintf(dir, sizeof(dir), "/tmp/tam-monitor-%u", (unsigned)uid);
    if (create_dir) {
        (void)mkdir(dir, 0700);
    }
    struct stat st;
    if (lstat(dir, &st) < 0 || !S_ISDIR(st.st_mode) || st.st_uid != uid || (st.st_mode & 0077) != 0)
        return false;
    int n = snprintf(out, cap, "%s/vt%u.sock", dir, vt_number);
    return n > 0 && (size_t)n < cap;
}

/* A socket that refuses connections was left by a worker that was killed. */
bool supervisor_active(const char *sock_path)
{
    struct sockaddr_un addr = {.sun_family = AF_UNIX};
    if (strlen(sock_path) >= sizeof(addr.sun_path)) return false;
    strcpy(addr.sun_path, sock_path);
    int fd = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
    if (fd < 0) return true;
    bool active = connect(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0 ||
        (errno != ECONNREFUSED && errno != ENOENT);
    close(fd);
    return active;
}

int open_supervisor_listener(unsigned vt_number, char *sock_path, size_t path_cap)
{
    if (!supervisor_socket_path(vt_number, sock_path, path_cap, true)) {
        sock_path[0] = 0;
        errno = EACCES;
        return -1;
    }
    struct sockaddr_un addr = {.sun_family = AF_UNIX};
    if (strlen(sock_path) >= sizeof(addr.sun_path)) {
        sock_path[0] = 0;
        errno = ENAMETOOLONG;
        return -1;
    }
    snprintf(addr.sun_path, sizeof(addr.sun_path), "%s", sock_path);
    /* Never remove a socket owned by another running session. The caller
     * holds the VT, so no other worker is between bind and listen here. */
    struct stat existing;
    if (lstat(sock_path, &existing) == 0) {
        if (!S_ISSOCK(existing.st_mode) || supervisor_active(sock_path)) {
            errno = EADDRINUSE; sock_path[0] = 0; return -1;
        }
        if (unlink(sock_path) < 0) { sock_path[0] = 0; return -1; }
    } else if (errno != ENOENT) { sock_path[0] = 0; return -1; }
    int fd = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
    if (fd < 0) { sock_path[0] = 0; return -1; }
    mode_t old_umask = umask(0077);
    int rc = bind(fd, (struct sockaddr *)&addr, sizeof(addr));
    umask(old_umask);
    if (rc < 0) {
        int saved = errno;
        close(fd);
        sock_path[0] = 0;
        errno = saved;
        return -1;
    }
    if (listen(fd, 4) < 0) {
        int saved = errno;
        close(fd);
        unlink(sock_path);
        sock_path[0] = 0;
        errno = saved;
        return -1;
    }
    return fd;
}

int tam_monitor_supervisor_request(unsigned vt_number, const char *request,
    struct tam_display_error *e)
{
    if (e) memset(e, 0, sizeof(*e));
    char sock_path[256] = {0};
    if (!supervisor_socket_path(vt_number, sock_path, sizeof(sock_path), false))
        return -1;
    struct sockaddr_un addr = {.sun_family = AF_UNIX};
    if (strlen(sock_path) >= sizeof(addr.sun_path)) return -1;
    snprintf(addr.sun_path, sizeof(addr.sun_path), "%s", sock_path);
    int fd = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0);
    if (fd < 0) return -1;
    struct timeval tv = {.tv_sec = 4, .tv_usec = 0};
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        close(fd);
        return -1;
    }
    struct ucred cred = {0};
    socklen_t clen = sizeof(cred);
    if (getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &cred, &clen) < 0 || cred.uid != getuid()) {
        close(fd);
        return -1;
    }
    size_t len = strlen(request);
    if (send(fd, request, len, MSG_NOSIGNAL) != (ssize_t)len) {
        close(fd);
        if (e) { e->code = TAM_DISPLAY_IO; e->system_errno = errno; strcpy(e->message, "Cannot send request to active monitor supervisor"); }
        return 1;
    }
    struct report r = {0};
    /* The peer supplies raw bytes, including the message field. */
    ssize_t got = recv(fd, &r, sizeof(r), 0);
    r.message[sizeof r.message - 1] = 0;
    close(fd);
    if (got != sizeof(r)) {
        if (e) { e->code = TAM_DISPLAY_IO; e->system_errno = errno; strcpy(e->message, "Active monitor supervisor did not respond"); }
        return 1;
    }
    if (e) {
        e->code = r.code;
        e->system_errno = r.syserr;
        snprintf(e->message, sizeof(e->message), "%s", r.message);
    }
    return r.code ? 1 : 0;
}
