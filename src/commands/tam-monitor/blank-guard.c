#define _GNU_SOURCE
#include "native-preview.h"
#include <tam.h>
#include <tam_display.h>
#include <tam_vt.h>
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/signalfd.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static long long mono_ms(void)
{
    struct timespec ts = {0};
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000LL + ts.tv_nsec / 1000000LL;
}

static int run_blank_guard_loop(int vt_fd, int control_fd, unsigned seconds,
    pid_t pgrp, const struct termios *restore)
{
    struct tam_vt vt = {
        .fd = vt_fd,
        .number = 0,
        .uid = getuid(),
        .foreground_group = pgrp
    };
    struct stat st;
    if (fstat(vt_fd, &st) == 0) vt.number = (unsigned)(st.st_rdev & 0xff);
    struct tam_display_error e = {0};
    bool blanked = false, disconnected = false;
    int status = 0;

    if (tam_vt_check(&vt, &e) != TAM_DISPLAY_OK ||
        flock(vt.fd, LOCK_EX | LOCK_NB) < 0 ||
        tam_vt_check(&vt, &e) != TAM_DISPLAY_OK) {
        if (!e.code) snprintf(e.message, sizeof(e.message), "Cannot lock controlling console: %s", strerror(errno));
        char pkt[180];
        int len = snprintf(pkt, sizeof(pkt), "E%s", e.message);
        (void)send(control_fd, pkt, (size_t)len, MSG_NOSIGNAL);
        return 1;
    }
    blanked = true;
    if (tam_vt_blank(&vt, &e) != TAM_DISPLAY_OK) {
        status = 1;
        char pkt[180];
        int len = snprintf(pkt, sizeof(pkt), "E%s", e.message);
        (void)send(control_fd, pkt, (size_t)len, MSG_NOSIGNAL);
        goto cleanup;
    }
    (void)send(control_fd, "B", 1, MSG_NOSIGNAL);
    long long deadline = mono_ms() + (long long)seconds * 1000LL;
    while (mono_ms() < deadline && tam_vt_check_restore(&vt, &e) == TAM_DISPLAY_OK) {
        long long rem = deadline - mono_ms();
        int wait_ms = rem > 100 ? 100 : (int)(rem > 0 ? rem : 0);
        struct pollfd pfd = {.fd = control_fd, .events = POLLIN};
        int n = poll(&pfd, 1, wait_ms);
        if (n > 0 && (pfd.revents & (POLLIN | POLLHUP | POLLERR))) {
            char buf[16];
            ssize_t got = recv(control_fd, buf, sizeof(buf), 0);
            disconnected = (got <= 0);
            break;
        }
    }
cleanup:
    if (blanked) {
        if (tam_vt_check_restore(&vt, &e) == TAM_DISPLAY_OK) {
            if (tam_vt_wake(&vt, &e) != TAM_DISPLAY_OK) {
                status = 1;
                char pkt[180];
                int len = snprintf(pkt, sizeof(pkt), "E%s", e.message);
                (void)send(control_fd, pkt, (size_t)len, MSG_NOSIGNAL);
            }
        }
        if (disconnected && tcgetpgrp(vt.fd) == pgrp && restore) {
            (void)tcsetattr(vt.fd, TCSANOW, restore);
        }
        if (status == 0) (void)send(control_fd, "W", 1, MSG_NOSIGNAL);
    }
    (void)flock(vt.fd, LOCK_UN);
    return status;
}

int tam_monitor_guard_entry(int argc, char **argv)
{
    if (argc != 4) return 2;
    int64_t v[4];
    for (int k = 0; k < 4; k++)
        if (tam_parse_i64(argv[k], strlen(argv[k]), 10, 0, &v[k]) != 0 ||
            v[k] < INT_MIN || v[k] > INT_MAX)
            return 2;
    int fd = (int)v[0];
    int control_fd = (int)v[1];
    int seconds = (int)v[2];
    pid_t pgrp = (pid_t)v[3];
    if (fd < 0 || control_fd < 0 || seconds < 1 || seconds > 60 || pgrp <= 0)
        return 2;
    const int ign[] = {SIGHUP, SIGINT, SIGTSTP, SIGTTIN, SIGTTOU};
    for (size_t i = 0; i < sizeof(ign)/sizeof(*ign); ++i) signal(ign[i], SIG_IGN);
    struct timeval tv = {.tv_sec = 3, .tv_usec = 0};
    setsockopt(control_fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    struct termios restore = {0};
    ssize_t got = recv(control_fd, &restore, sizeof(restore), 0);
    if (got != sizeof(restore)) {
        close(control_fd);
        return 1;
    }
    struct timeval zero_tv = {0};
    setsockopt(control_fd, SOL_SOCKET, SO_RCVTIMEO, &zero_tv, sizeof(zero_tv));
    int rc = run_blank_guard_loop(fd, control_fd, (unsigned)seconds, pgrp, &restore);
    close(control_fd);
    return rc;
}

int tam_monitor_blank_console(unsigned seconds,
    const struct termios *restore_termios, char *err, size_t err_cap)
{
    if (err && err_cap) err[0] = 0;
    if (seconds < 1 || seconds > 60) {
        if (err && err_cap) snprintf(err, err_cap, "Blank duration must be 1-60 seconds");
        return 1;
    }
    struct tam_vt vt = {.fd = -1};
    struct tam_display_error e = {0};
    if (tam_vt_open(&vt, &e) != TAM_DISPLAY_OK) {
        if (err && err_cap) snprintf(err, err_cap, "%s", e.message);
        return 1;
    }
    struct termios saved = {0};
    if (tcgetattr(vt.fd, &saved) < 0) {
        if (err && err_cap) snprintf(err, err_cap, "Cannot read terminal settings: %s", strerror(errno));
        tam_vt_close(&vt);
        return 1;
    }
    struct termios target_restore = restore_termios ? *restore_termios : saved;
    int sp[2] = {-1, -1};
    if (socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, sp) < 0) {
        if (err && err_cap) snprintf(err, err_cap, "Cannot create wake guard channel");
        tam_vt_close(&vt);
        return 1;
    }
    struct termios cbreak = saved;
    cbreak.c_lflag &= ~(tcflag_t)(ICANON | ECHO);
    cbreak.c_cc[VMIN] = 1;
    cbreak.c_cc[VTIME] = 0;
    (void)tcsetattr(vt.fd, TCSANOW, &cbreak);

    sigset_t mask, oldmask;
    sigemptyset(&mask);
    sigaddset(&mask, SIGINT);
    sigaddset(&mask, SIGTERM);
    sigaddset(&mask, SIGHUP);
    sigprocmask(SIG_BLOCK, &mask, &oldmask);
    int sigfd = signalfd(-1, &mask, SFD_CLOEXEC | SFD_NONBLOCK);

    pid_t pid = fork();
    if (pid == 0) {
        setpgid(0, 0);
        close(sp[0]);
        if (sigfd >= 0) close(sigfd);
        sigprocmask(SIG_SETMASK, &oldmask, NULL);
        const int ign[] = {SIGHUP, SIGINT, SIGTSTP, SIGTTIN, SIGTTOU};
        for (size_t i = 0; i < sizeof(ign)/sizeof(*ign); ++i) signal(ign[i], SIG_IGN);
        struct timeval tv = {.tv_sec = 3, .tv_usec = 0};
        setsockopt(sp[1], SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
        struct termios r_term = {0};
        if (recv(sp[1], &r_term, sizeof(r_term), 0) != sizeof(r_term)) {
            close(sp[1]);
            _exit(1);
        }
        struct timeval zero_tv = {0};
        setsockopt(sp[1], SOL_SOCKET, SO_RCVTIMEO, &zero_tv, sizeof(zero_tv));
        int rc = run_blank_guard_loop(vt.fd, sp[1], seconds, vt.foreground_group, &r_term);
        close(sp[1]);
        tam_vt_close(&vt);
        _exit(rc);
    }
    close(sp[1]);
    int exit_code = 0;
    if (pid < 0) {
        if (err && err_cap) snprintf(err, err_cap, "Cannot start wake guard");
        exit_code = 1;
        goto cleanup;
    }
    struct timeval tv = {.tv_sec = 3, .tv_usec = 0};
    setsockopt(sp[0], SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(sp[0], SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
    if (send(sp[0], &target_restore, sizeof(target_restore), MSG_NOSIGNAL) != sizeof(target_restore)) {
        if (err && err_cap) snprintf(err, err_cap, "Wake guard did not arm; console not blanked");
        exit_code = 1;
        goto cleanup;
    }
    char pkt[256] = {0};
    ssize_t got = recv(sp[0], pkt, sizeof(pkt) - 1, 0);
    if (got != 1 || pkt[0] != 'B') {
        if (err && err_cap) {
            if (got > 1 && pkt[0] == 'E') snprintf(err, err_cap, "%s", pkt + 1);
            else snprintf(err, err_cap, "Wake guard did not arm; console not blanked");
        }
        exit_code = 1;
        goto cleanup;
    }
    struct timeval zero_tv = {0};
    setsockopt(sp[0], SOL_SOCKET, SO_RCVTIMEO, &zero_tv, sizeof(zero_tv));

    for (;;) {
        struct pollfd fds[3] = {
            {.fd = vt.fd, .events = POLLIN},
            {.fd = sp[0], .events = POLLIN},
            {.fd = sigfd, .events = POLLIN}
        };
        int n = poll(fds, 3, 100);
        if (n < 0 && errno == EINTR) continue;
        if (sigfd >= 0 && (fds[2].revents & POLLIN)) {
            struct signalfd_siginfo si;
            if (read(sigfd, &si, sizeof(si)) == sizeof(si) && si.ssi_signo == SIGINT)
                exit_code = 130;
            else
                exit_code = 1;
            (void)send(sp[0], "Q", 1, MSG_NOSIGNAL);
            break;
        }
        if (fds[1].revents & (POLLIN | POLLHUP | POLLERR)) {
            ssize_t r = recv(sp[0], pkt, sizeof(pkt) - 1, 0);
            if (r > 1 && pkt[0] == 'E') {
                pkt[r] = 0;
                if (err && err_cap) snprintf(err, err_cap, "%s", pkt + 1);
                exit_code = 1;
            }
            break;
        }
        if (fds[0].revents & POLLIN) {
            char ch = 0;
            if (read(vt.fd, &ch, 1) == 1 && ch == 3) exit_code = 130;
            (void)send(sp[0], "K", 1, MSG_NOSIGNAL);
            break;
        }
    }
cleanup:
    if (sp[0] >= 0) { close(sp[0]); sp[0] = -1; }
    if (pid > 0) {
        int st = 0;
        long long wait_deadline = mono_ms() + 3000;
        bool reaped = false;
        while (mono_ms() < wait_deadline) {
            pid_t w = waitpid(pid, &st, WNOHANG);
            if (w == pid) { reaped = true; break; }
            struct timespec sl = {.tv_sec = 0, .tv_nsec = 20000000};
            nanosleep(&sl, NULL);
        }
        if (!reaped) {
            if (err && err_cap && !err[0]) snprintf(err, err_cap, "Wake guard is still recovering the console");
            if (!exit_code) exit_code = 1;
        } else if ((!WIFEXITED(st) || WEXITSTATUS(st) != 0) && !exit_code) {
            if (err && err_cap && !err[0]) snprintf(err, err_cap, "Wake guard reported a console or recovery failure");
            exit_code = 1;
        }
    }
    if (sigfd >= 0) close(sigfd);
    struct timespec zero = {0};
    while (sigtimedwait(&mask, NULL, &zero) >= 0) {}
    sigprocmask(SIG_SETMASK, &oldmask, NULL);
    if (tcgetpgrp(vt.fd) == getpgrp())
        (void)tcsetattr(vt.fd, TCSANOW, &saved);
    tam_vt_close(&vt);
    return exit_code;
}
