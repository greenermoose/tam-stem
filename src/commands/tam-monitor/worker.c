#define _GNU_SOURCE
#include "native-preview.h"
#include "native-console.h"
#include "native-events.h"
#include "native-hw.h"
#include <tam.h>
#include <tam_display.h>
#include <tam_display_session.h>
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
#include <sys/syscall.h>
#include <sys/timerfd.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include "worker.h"

/* The UI never owns KMS. Its separate session/process-group recovery worker
 * observes logind and owns the DRM description and retained state.
 * Closing the private socket (including UI/shell SIGKILL) initiates restoration.
 * No state file, untrusted serialized snapshot or permanent service. */
static bool send_report(int fd, int ready, const struct tam_display_error *e)
{
    struct report r = {.ready = ready, .code = e->code, .syserr = e->system_errno};
    snprintf(r.message, sizeof(r.message), "%s", e->message);
    return send(fd, &r, sizeof(r), MSG_NOSIGNAL) == sizeof(r);
}

static void close_inherited(int a, int b)
{
    unsigned first = a < b ? (unsigned)a : (unsigned)b;
    unsigned last = a < b ? (unsigned)b : (unsigned)a;
    if (first > 3) syscall(SYS_close_range, 3, first - 1, 0);
    if (last > first + 1) syscall(SYS_close_range, first + 1, last - 1, 0);
    syscall(SYS_close_range, last + 1, UINT_MAX, 0);
}

struct access {
    struct tam_display_session *session;
    const struct tam_vt *vt;
    int control, timer, signals, hotplug;
    bool interactive_client;
};

static enum tam_display_result check_access(void *context, bool restoring, struct tam_display_error *e)
{
    struct access *a = context;
    if (!restoring) {
        struct pollfd fds[] = {
            {a->control, POLLIN, 0},
            {a->timer, POLLIN, 0},
            {a->signals, POLLIN, 0}
        };
        if (poll(fds, 3, 0) < 0 || fds[0].revents ||
            (a->timer >= 0 && fds[1].revents) || fds[2].revents) {
            e->code = TAM_DISPLAY_INACTIVE;
            strcpy(e->message, "Preview owner, signal or deadline ended before commit");
            return e->code;
        }
        if (tam_monitor_hotplug_event(a->hotplug)) {
            e->code = TAM_DISPLAY_STALE;
            strcpy(e->message, "Display hotplug occurred before commit");
            return e->code;
        }
        return a->interactive_client
            ? tam_display_session_check_restore(a->session, e)
            : tam_display_session_check(a->session, e);
    }
    return tam_display_session_check_restore(a->session, e);
}

/* While a session holds the display, the kernel console fits the monitors
 * that are lit: keeping only a larger monitor lets it show the console full
 * screen. The guard puts the original area back before restoring KMS, on
 * every exit path. Best effort: without write access to /dev/fbN (or on a
 * kernel that refuses) the console area stays as it was. */
struct console_fit {
    bool enabled, saved;
    unsigned fb;
    int drm_fd;
    uint32_t original_width, original_height;
};

static void console_fit(struct console_fit *f)
{
    uint32_t width, height, before_w = 0, before_h = 0;
    int err = 0;
    if (!f || !f->enabled || !tam_monitor_console_lit_area(f->drm_fd, &width, &height)) return;
    enum tam_monitor_console_set rc = tam_monitor_console_set_area(f->fb, width, height,
        &before_w, &before_h, &err);
    if ((rc == TAM_MONITOR_CONSOLE_SET_OK || rc == TAM_MONITOR_CONSOLE_SET_UNVERIFIED) && !f->saved) {
        f->saved = true;
        f->original_width = before_w;
        f->original_height = before_h;
    }
}

static void console_unfit(struct console_fit *f)
{
    if (!f || !f->saved) return;
    int err = 0;
    tam_monitor_console_set_area(f->fb, f->original_width, f->original_height, NULL, NULL, &err);
    f->saved = false;
}

static bool handle_client_request(int cfd, struct tam_display_state *state,
    struct access *access, unsigned card, struct console_fit *fit,
    struct tam_display_error *session_err)
{
    struct ucred cred = {0};
    socklen_t clen = sizeof(cred);
    struct tam_display_error reply = {0};
    bool stop_session = false;
    if (getsockopt(cfd, SOL_SOCKET, SO_PEERCRED, &cred, &clen) < 0 || cred.uid != getuid()) {
        reply.code = TAM_DISPLAY_PERMISSION;
        strcpy(reply.message, "Supervisor client UID mismatch");
        send_report(cfd, 0, &reply);
        close(cfd);
        return false;
    }
    char buf[512];
    ssize_t n = recv(cfd, buf, sizeof(buf) - 1, MSG_TRUNC);
    if (n <= 0 || n >= (ssize_t)sizeof(buf)) { close(cfd); return false; }
    buf[n] = 0;
    /* Qualified targets must refer to the DRM device this worker owns. */
    const char *target_list = NULL;
    if (!strncmp(buf, "WAKE ", 5)) target_list = buf + 5;
    else if (!strncmp(buf, "KEEP ", 5)) target_list = buf + 5;
    else if (!strncmp(buf, "BLANK ", 6)) target_list = buf + 6;
    else if (!strncmp(buf, "TOGGLE ", 7)) target_list = buf + 7;
    if (target_list) {
        const char *p = target_list;
        do {
            unsigned target_card;
            bool qualified = extract_card_prefix(p, &target_card);
            if ((!qualified && !strncmp(p, "card", 4) && isdigit((unsigned char)p[4])) ||
                (qualified && target_card != card)) {
                reply.code = TAM_DISPLAY_INVALID;
                strcpy(reply.message, "Connector is on a different DRM card");
                send_report(cfd, 0, &reply);
                close(cfd);
                return false;
            }
            p = strchr(p, '\n');
            if (p) ++p;
        } while (p && *p);
    }
    access->interactive_client = true;
    if (!strncmp(buf, "TOGGLE ", 7)) {
        const char *name = buf + 7;
        if (tam_display_state_is_detached(state, name))
            tam_display_state_wake(state, name, &reply);
        else
            tam_display_state_blank(state, &name, 1, &reply);
    } else if (!strncmp(buf, "WAKE ", 5)) {
        tam_display_state_wake(state, buf + 5, &reply);
    } else if (!strncmp(buf, "BLANK ", 6)) {
        const char *names[TAM_DISPLAY_MAX_OBJECTS];
        size_t count = 0;
        char *save = NULL;
        for (char *tok = strtok_r(buf + 6, "\n", &save); tok && count < TAM_DISPLAY_MAX_OBJECTS;
             tok = strtok_r(NULL, "\n", &save)) {
            if (*tok) names[count++] = tok;
        }
        tam_display_state_blank(state, names, count, &reply);
    } else if (!strncmp(buf, "KEEP ", 5)) {
        tam_display_state_keep(state, buf + 5, &reply);
    } else if (!strcmp(buf, "RESTORE")) {
        console_unfit(fit);
        tam_display_state_restore(state, &reply);
    } else if (!strcmp(buf, "STOP")) {
        console_unfit(fit);
        tam_display_state_restore(state, &reply);
        if (reply.code && session_err) *session_err = reply;
        stop_session = true;
    } else {
        reply.code = TAM_DISPLAY_INVALID;
        strcpy(reply.message, "Unknown supervisor request");
    }
    access->interactive_client = false;
    if (!reply.code && !stop_session) console_fit(fit);
    if (reply.code && (tam_display_state_recovery_required(state) ||
        reply.code == TAM_DISPLAY_INACTIVE || reply.code == TAM_DISPLAY_PERMISSION ||
        reply.code == TAM_DISPLAY_RESTORE_FAILED)) {
        if (session_err) *session_err = reply;
        stop_session = true;
    }
    send_report(cfd, 0, &reply);
    close(cfd);
    return stop_session;
}

void monitor_worker(int control, struct tam_vt vt, const struct worker_args *w,
    const sigset_t *mask)
{
    struct tam_display_error e = {0}, restore = {0};
    struct tam_display_session *session = NULL;
    struct tam_display_state *state = NULL;
    int timer = -1, signals = -1, hotplug = -1, listen_fd = -1;
    int clients[8];
    for (size_t i = 0; i < 8; ++i) clients[i] = -1;
    char sock_path[256] = {0};
    bool attempted = false;
    struct console_fit fit = {0};
    if (setpgid(0, 0) < 0) {
        e.code = TAM_DISPLAY_IO; e.system_errno = errno;
        strcpy(e.message, "Cannot isolate recovery process group");
        goto done;
    }
    close_inherited(control, vt.fd);
    signals = signalfd(-1, mask, SFD_CLOEXEC | SFD_NONBLOCK);
    if (signals < 0) {
        e.code = TAM_DISPLAY_IO; e.system_errno = errno;
        strcpy(e.message, "Cannot arm independent recovery events");
        goto done;
    }
    if (w->seconds > 0) {
        timer = timerfd_create(CLOCK_MONOTONIC, TFD_CLOEXEC | TFD_NONBLOCK);
        if (timer < 0) {
            e.code = TAM_DISPLAY_IO; e.system_errno = errno;
            strcpy(e.message, "Cannot arm independent recovery events");
            goto done;
        }
        /* Deadline includes acquisition/preparation, rather than starting after an
         * experimental write. A stopped UI cannot postpone it. */
        struct itimerspec deadline = {.it_value = {.tv_sec = w->seconds}};
        if (timerfd_settime(timer, 0, &deadline, NULL) < 0) {
            e.code = TAM_DISPLAY_IO; e.system_errno = errno;
            strcpy(e.message, "Cannot arm recovery deadline");
            goto done;
        }
    }
    if (tam_vt_claim(&vt, &e)) goto done;
    hotplug = tam_monitor_hotplug_open();
    if (hotplug < 0) {
        e.code = TAM_DISPLAY_IO; e.system_errno = errno;
        strcpy(e.message, "Cannot watch display hotplug events");
        goto done;
    }
    if (tam_display_session_open(&vt, w->card, &session, &e)) goto done;
    if (tam_display_capture_fd(tam_display_session_device(session), &state, &e)) goto done;
    if (w->verify_cfb) {
        struct tam_console_fb cfb = w->cfb;
        if (tam_display_state_verify_console_fb(state, &cfb, &e)) goto done;
    }
    if (w->enable_socket) {
        listen_fd = open_supervisor_listener(vt.number, sock_path, sizeof(sock_path));
        if (listen_fd < 0) {
            e.code = TAM_DISPLAY_IO; e.system_errno = errno;
            strcpy(e.message, "Cannot create monitor supervisor listener");
            goto done;
        }
    }
    struct access access = {session, &vt, control, timer, signals, hotplug, false};
    tam_display_state_set_access_check(state, check_access, &access);
    fit = (struct console_fit){
        .enabled = w->verify_cfb && w->mode != MODE_PREVIEW,
        .fb = w->cfb.fb_index,
        .drm_fd = tam_display_session_device(session)
    };
    struct pollfd ready[] = {{control, POLLIN, 0}, {timer, POLLIN, 0}, {signals, POLLIN, 0}};
    /* UI readiness handshake makes owner liveness a precondition for the write. */
    if (!send_report(control, 1, &e)) {
        e.code = TAM_DISPLAY_IO; e.system_errno = errno;
        strcpy(e.message, "Recovery readiness channel failed");
        goto done;
    }
    if (poll(ready, 3, 2000) <= 0 || !(ready[0].revents & POLLIN) ||
        (timer >= 0 && ready[1].revents) || ready[2].revents) {
        e.code = TAM_DISPLAY_INACTIVE;
        strcpy(e.message, "Preview ended before the display write");
        goto done;
    }
    char go = 0;
    if (recv(control, &go, 1, 0) != 1 || go != 'G') {
        e.code = TAM_DISPLAY_INACTIVE;
        strcpy(e.message, "Preview owner ended before the display write");
        goto done;
    }
    if (tam_display_session_check(session, &e)) goto done;
    /* No pending death/signal/expiry is allowed between preparation and apply. */
    if (poll(ready, 3, 0) < 0 || ready[0].revents ||
        (timer >= 0 && ready[1].revents) || ready[2].revents) {
        e.code = TAM_DISPLAY_INACTIVE;
        strcpy(e.message, "Preview cancelled before the display write");
        goto done;
    }
    if (tam_monitor_hotplug_event(hotplug)) {
        e.code = TAM_DISPLAY_STALE;
        strcpy(e.message, "Display hotplug occurred during preparation");
        goto done;
    }
    attempted = true;
    if (w->mode == MODE_BLANK) {
        if (tam_display_state_blank(state, w->blank_connectors, w->blank_count, &e)) goto recover;
    } else {
        if (tam_display_state_keep(state, w->keep, &e)) goto recover;
    }
    console_fit(&fit);
    if (w->enable_socket) {
        if (!send_report(control, 2, &e)) goto recover;
    }
    for (;;) {
        enum tam_display_session_event event = tam_display_session_dispatch(session);
        if (event != TAM_DISPLAY_SESSION_RUNNING) break;
        struct pollfd fds[14] = {
            {control, POLLIN, 0},
            {timer, POLLIN, 0},
            {signals, POLLIN, 0},
            {tam_display_session_bus_fd(session), (short)tam_display_session_bus_events(session), 0},
            {hotplug, POLLIN, 0},
            {listen_fd, POLLIN, 0}
        };
        for (size_t i = 0; i < 8; ++i) fds[6 + i] = (struct pollfd){clients[i], POLLIN, 0};
        int n = poll(fds, 14, -1);
        if (n < 0) {
            if (errno == EINTR) continue;
            e.code = TAM_DISPLAY_IO; e.system_errno = errno;
            break;
        }
        if (fds[0].revents || (timer >= 0 && fds[1].revents) || fds[2].revents) break;
        if (fds[4].revents && tam_monitor_hotplug_event(hotplug)) {
            e.code = TAM_DISPLAY_STALE;
            strcpy(e.message, "Display hotplug ends this bounded selection");
            break;
        }
        bool stop = false;
        for (size_t i = 0; i < 8; ++i) {
            if (clients[i] >= 0 && fds[6 + i].revents) {
                int client = clients[i]; clients[i] = -1;
                if (handle_client_request(client, state, &access, w->card, &fit, &e)) { stop = true; break; }
            }
        }
        if (stop) break;
        if (listen_fd >= 0 && (fds[5].revents & POLLIN)) {
            int cfd = accept4(listen_fd, NULL, NULL, SOCK_CLOEXEC | SOCK_NONBLOCK);
            if (cfd >= 0) {
                size_t i;
                for (i = 0; i < 8 && clients[i] >= 0; ++i) {}
                if (i < 8) clients[i] = cfd; else close(cfd);
            }
        }
    }
recover:
    for (size_t i = 0; i < 8; ++i) if (clients[i] >= 0) close(clients[i]);
    if (listen_fd >= 0) {
        close(listen_fd);
        listen_fd = -1;
        if (sock_path[0]) unlink(sock_path);
    }
    /* Shrink the console back before the other monitors light again. */
    console_unfit(&fit);
    if (state && attempted) {
        enum tam_display_session_event event = tam_display_session_dispatch(session);
        if (event == TAM_DISPLAY_SESSION_LOST) {
            restore.code = TAM_DISPLAY_RESTORE_FAILED;
            strcpy(restore.message, "Device/session was revoked; no stale restoration was replayed");
        } else if (!tam_display_session_check_restore(session, &restore)) {
            tam_display_state_restore(state, &restore);
        } else {
            restore.code = TAM_DISPLAY_RESTORE_FAILED;
        }
        if (restore.code) e = restore;
    }
done:
    if (listen_fd >= 0) {
        close(listen_fd);
        if (sock_path[0]) unlink(sock_path);
    }
    tam_display_state_free(state);
    tam_display_session_close(session);
    bool handoff = false;
    if (signals >= 0) {
        struct signalfd_siginfo received;
        for (int i = 0; i < 32 && read(signals, &received, sizeof(received)) == sizeof(received); ++i)
            if (received.ssi_signo == SIGUSR1) handoff = true;
    }
    restore = (struct tam_display_error){0};
    if (tam_vt_release(&vt, handoff, &restore)) e = restore;
    if (hotplug >= 0) close(hotplug);
    if (timer >= 0) close(timer);
    if (signals >= 0) close(signals);
    tam_vt_close(&vt);
    send_report(control, 0, &e);
    close(control);
    _exit(e.code ? 1 : 0);
}
