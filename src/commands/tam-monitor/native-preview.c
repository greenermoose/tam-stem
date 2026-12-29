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

static void quoted_json(const char *s)
{
    /* libtam's escaper keeps UTF-8 as it is; the old loop wrote each byte
     * above 126 as \u00XX, which corrupted any non-ASCII text. */
    tam_str_t q = tam_str_cat_json_str(tam_str_new(""), s ? s : "");
    fputs(q ? q : "\"\"", stdout);
    tam_str_free(q);
}

int tam_monitor_preview(unsigned card, const char *keep, unsigned seconds, int json)
{
    struct tam_display_error e = {0};
    struct tam_vt vt = {.fd = -1};
    int control[2] = {-1, -1}, status = 0;
    pid_t child = -1;
    sigset_t mask, oldmask;
    sigemptyset(&mask);
    const int caught[] = {SIGINT, SIGTERM, SIGHUP, SIGQUIT, SIGTSTP, SIGTTIN, SIGTTOU, SIGUSR1, SIGUSR2};
    for (size_t i = 0; i < sizeof(caught)/sizeof(*caught); ++i) sigaddset(&mask, caught[i]);
    if (tam_vt_open(&vt, &e)) goto finish;
    if (socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, control) < 0 ||
        sigprocmask(SIG_BLOCK, &mask, &oldmask) < 0) {
        e.code = TAM_DISPLAY_IO; e.system_errno = errno; strcpy(e.message, "Cannot prepare recovery channel"); goto finish;
    }
    struct worker_args w = {
        .mode = MODE_PREVIEW,
        .card = card,
        .keep = keep,
        .seconds = seconds,
        .verify_cfb = false,
        .enable_socket = false
    };
    child = fork();
    if (!child) { close(control[0]); monitor_worker(control[1], vt, &w, &mask); }
    if (child < 0) { e.code = TAM_DISPLAY_IO; e.system_errno = errno; strcpy(e.message, "Cannot start recovery guard"); }
    close(control[1]); control[1] = -1;
    tam_vt_close(&vt);
    if (child > 0) {
        int signals = signalfd(-1, &mask, SFD_CLOEXEC | SFD_NONBLOCK);
        struct pollfd fds[] = {{control[0], POLLIN, 0}, {signals, POLLIN, 0}};
        if (signals < 0) shutdown(control[0], SHUT_WR);
        bool ready = false, complete = false;
        for (;;) {
            int n = poll(fds, 2, (int)(seconds + 10) * 1000);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0 || fds[1].revents) {
                /* Closing the UI channel requests restore. SIGCONT lets a
                 * stopped guard consume it; never SIGKILL a recovery owner. */
                shutdown(control[0], SHUT_WR);
                kill(child, SIGCONT);
            }
            if (fds[0].revents & POLLIN) {
                struct report r;
                ssize_t got = recv(control[0], &r, sizeof(r), 0);
                if (got == sizeof(r)) {
                    e.code = r.code; e.system_errno = r.syserr;
                    memcpy(e.message, r.message, sizeof(e.message)); e.message[sizeof(e.message)-1] = 0;
                    if (r.ready && !ready && !e.code) {
                        ready = true;
                        char go = 'G';
                        if (send(control[0], &go, 1, MSG_NOSIGNAL) != 1) shutdown(control[0], SHUT_WR);
                    } else { complete = true; break; }
                } else break;
            }
            if (!(fds[0].revents & POLLIN) && (fds[0].revents & (POLLHUP | POLLERR | POLLNVAL))) break;
            if (n <= 0 || fds[1].revents) {
                /* Continue receiving the bounded worker's restoration report. */
                if (signals >= 0) { close(signals); signals = -1; fds[1].fd = -1; }
                fds[1].revents = 0;
            }
        }
        if (signals >= 0) close(signals);
        while (waitpid(child, &status, 0) < 0 && errno == EINTR) {}
        if (!complete || !WIFEXITED(status) || WEXITSTATUS(status)) {
            if (!e.code) { e.code = TAM_DISPLAY_RESTORE_FAILED; strcpy(e.message, "Recovery guard failed; kernel fallback is unproven"); }
        }
    }
    /* Drain consumed UI cancellation signals before restoring the caller mask. */
    struct timespec zero = {0};
    while (sigtimedwait(&mask, NULL, &zero) >= 0) {}
    sigprocmask(SIG_SETMASK, &oldmask, NULL);
finish:
    tam_vt_close(&vt);
    for (int i = 0; i < 2; ++i) if (control[i] >= 0) close(control[i]);
    if (json) printf("{\"ok\":%s,\"code\":%d,\"errno\":%d,\"physical_proof\":false}\n", e.code ? "false" : "true", e.code, e.system_errno);
    if (e.code) fprintf(stderr, "tam-monitor: %s (code %d, errno %d)\n", e.message, e.code, e.system_errno);
    else if (!json) puts("Bounded display trial restored and released; physical fbcon/standby proof remains separate.");
    return e.code ? 1 : 0;
}

bool extract_card_prefix(const char *name, unsigned *card_out)
{
    if (!name || strncmp(name, "card", 4) != 0 || !isdigit((unsigned char)name[4]))
        return false;
    const char *p = name + 4;
    unsigned long c = 0;
    while (isdigit((unsigned char)*p)) {
        c = c * 10 + (unsigned)(*p - '0');
        if (c >= 64) return false;
        ++p;
    }
    if (*p != '-' || !p[1]) return false;
    *card_out = (unsigned)c;
    return true;
}

static enum tam_display_result set_err(struct tam_display_error *e,
    enum tam_display_result code, int syserr, const char *msg)
{
    if (e) {
        e->code = code;
        e->system_errno = syserr;
        snprintf(e->message, sizeof(e->message), "%s", msg);
    }
    return code;
}

static enum tam_display_result resolve_target_card(unsigned vt_number,
    unsigned explicit_card, const char *first_connector,
    unsigned *card_out, bool *have_cfb_out, struct tam_console_fb *cfb_out,
    struct tam_display_error *e)
{
    *have_cfb_out = false;
    memset(cfb_out, 0, sizeof(*cfb_out));
    unsigned prefix_card = 64;
    bool has_prefix = extract_card_prefix(first_connector, &prefix_card);
    if (first_connector && !has_prefix && !strncmp(first_connector, "card", 4) &&
        isdigit((unsigned char)first_connector[4]))
        return set_err(e, TAM_DISPLAY_INVALID, 0, "Invalid connector card prefix");
    if (explicit_card < 64 && has_prefix && explicit_card != prefix_card) {
        return set_err(e, TAM_DISPLAY_INVALID, 0,
            "Connector card prefix does not match --card");
    }
    struct tam_display_error map_err = {0};
    if (tam_display_map_console_fb(vt_number, cfb_out, &map_err) == TAM_DISPLAY_OK) {
        *have_cfb_out = true;
        if (explicit_card < 64 && explicit_card != cfb_out->card)
            return set_err(e, TAM_DISPLAY_UNSUPPORTED, 0,
                "Requested DRM card does not back this VT's framebuffer console");
        if (has_prefix && prefix_card != cfb_out->card)
            return set_err(e, TAM_DISPLAY_UNSUPPORTED, 0,
                "Selected connector is not on this VT's console DRM card");
        *card_out = cfb_out->card;
        return TAM_DISPLAY_OK;
    }
    /* A requested card cannot substitute for proof that it backs fbcon. */
    *e = map_err;
    return map_err.code ? map_err.code : TAM_DISPLAY_UNSUPPORTED;
}

static int run_supervised_session(const struct worker_args *w_template,
    bool spawn_shell, int json)
{
    struct tam_display_error e = {0};
    struct tam_vt vt = {.fd = -1};
    int control[2] = {-1, -1}, status = 0, shell_exit = 0;
    pid_t child = -1, shell_pid = -1;
    sigset_t mask, oldmask;
    sigemptyset(&mask);
    const int caught[] = {SIGINT, SIGTERM, SIGHUP, SIGQUIT, SIGTSTP, SIGTTIN, SIGTTOU, SIGUSR1, SIGUSR2, SIGCHLD};
    for (size_t i = 0; i < sizeof(caught)/sizeof(*caught); ++i) sigaddset(&mask, caught[i]);
    if (tam_vt_open(&vt, &e)) goto finish;

    /* If not starting a new shell or bounded timer, check for an active supervisor on this VT. */
    if (!spawn_shell && w_template->seconds == 0) {
        char req[512];
        size_t off = (size_t)snprintf(req, sizeof(req), "%s", w_template->mode == MODE_KEEP ? "KEEP " : "BLANK ");
        size_t count = w_template->mode == MODE_KEEP ? 1 : w_template->blank_count;
        for (size_t i = 0; i < count; ++i) {
            const char *name = w_template->mode == MODE_KEEP ? w_template->keep : w_template->blank_connectors[i];
            unsigned prefix;
            bool qualified = extract_card_prefix(name, &prefix);
            if ((!qualified && !strncmp(name, "card", 4) && isdigit((unsigned char)name[4])) ||
                (qualified && w_template->card < 64 && prefix != w_template->card)) {
                set_err(&e, TAM_DISPLAY_INVALID, 0, "Connector card prefix does not match --card");
                goto finish;
            }
            int n = qualified || w_template->card >= 64
                ? snprintf(req + off, sizeof(req) - off, "%s%s", i ? "\n" : "", name)
                : snprintf(req + off, sizeof(req) - off, "%scard%u-%s", i ? "\n" : "", w_template->card, name);
            if (n < 0 || (size_t)n >= sizeof(req) - off) {
                set_err(&e, TAM_DISPLAY_LIMIT, 0, "Too many connector names in supervisor request");
                goto finish;
            }
            off += (size_t)n;
        }
        int s_rc = tam_monitor_supervisor_request(vt.number, req, &e);
        if (s_rc >= 0) {
            tam_vt_close(&vt);
            if (json) {
                printf("{\"ok\":%s,\"code\":%d,\"errno\":%d,\"error\":", e.code ? "false" : "true", e.code, e.system_errno);
                quoted_json(e.message);
                puts("}");
            } else if (e.code) {
                fprintf(stderr, "tam-monitor: %s (code %d, errno %d)\n", e.message, e.code, e.system_errno);
            }
            return e.code ? 1 : 0;
        }
        e.code = TAM_DISPLAY_INVALID;
        strcpy(e.message, "Keep requires --shell for an interactive session or --seconds 1..60 for a bounded trial");
        goto finish;
    }

    struct worker_args w = *w_template;
    const char *first_conn = (w.mode == MODE_KEEP) ? w.keep : w.blank_connectors[0];
    if (resolve_target_card(vt.number, w.card, first_conn, &w.card, &w.verify_cfb, &w.cfb, &e))
        goto finish;
    if (w.mode == MODE_BLANK) {
        for (size_t i = 0; i < w.blank_count; ++i) {
            unsigned target_card;
            const char *name = w.blank_connectors[i];
            bool qualified = extract_card_prefix(name, &target_card);
            if ((!qualified && !strncmp(name, "card", 4) && isdigit((unsigned char)name[4])) ||
                (qualified && target_card != w.card)) {
                set_err(&e, TAM_DISPLAY_INVALID, 0, "Blank selection spans different DRM cards");
                goto finish;
            }
        }
    }
    w.enable_socket = true;
    if (!json && w.verify_cfb && !tam_monitor_console_writable(w.cfb.fb_index))
        fprintf(stderr, "tam-monitor: the console keeps its size: fitting it to the lit monitors "
            "needs write access to /dev/fb%u (see tam-monitor console-size)\n", w.cfb.fb_index);

    if (socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, control) < 0 ||
        sigprocmask(SIG_BLOCK, &mask, &oldmask) < 0) {
        e.code = TAM_DISPLAY_IO; e.system_errno = errno;
        strcpy(e.message, "Cannot prepare recovery channel");
        goto finish;
    }
    child = fork();
    if (!child) {
        sigdelset(&mask, SIGCHLD);
        close(control[0]);
        monitor_worker(control[1], vt, &w, &mask);
    }
    if (child < 0) {
        e.code = TAM_DISPLAY_IO; e.system_errno = errno;
        strcpy(e.message, "Cannot start recovery guard");
    }
    close(control[1]); control[1] = -1;
    unsigned vt_num = vt.number;
    tam_vt_close(&vt);
    if (child > 0) {
        int signals = signalfd(-1, &mask, SFD_CLOEXEC | SFD_NONBLOCK);
        struct pollfd fds[] = {{control[0], POLLIN, 0}, {signals, POLLIN, 0}};
        if (signals < 0) shutdown(control[0], SHUT_WR);
        bool ready = false, applied = false, complete = false;
        for (;;) {
            int timeout_ms = (w.seconds > 0) ? (int)(w.seconds + 10) * 1000 : -1;
            int n = poll(fds, 2, timeout_ms);
            if (n < 0 && errno == EINTR) continue;
            if (fds[1].revents & POLLIN) {
                struct signalfd_siginfo si;
                bool quit_signal = false;
                while (read(signals, &si, sizeof(si)) == sizeof(si)) {
                    if (si.ssi_signo == SIGCHLD && shell_pid > 0) {
                        int st = 0;
                        if (waitpid(shell_pid, &st, WNOHANG) == shell_pid) {
                            shell_pid = -1;
                            if (WIFEXITED(st)) shell_exit = WEXITSTATUS(st);
                            else if (WIFSIGNALED(st)) shell_exit = 128 + WTERMSIG(st);
                            quit_signal = true;
                        }
                    } else if (si.ssi_signo != SIGCHLD) {
                        /* If a shell is active in the foreground, ignore Ctrl-C in the parent wrapper;
                         * SIGHUP/SIGTERM terminates the session and restores outputs. */
                        if (shell_pid > 0 && (si.ssi_signo == SIGINT || si.ssi_signo == SIGQUIT || si.ssi_signo == SIGTSTP))
                            continue;
                        quit_signal = true;
                    }
                }
                if (quit_signal) {
                    shutdown(control[0], SHUT_WR);
                    kill(child, SIGCONT);
                }
            } else if (n == 0) {
                shutdown(control[0], SHUT_WR);
                kill(child, SIGCONT);
            }
            if (fds[0].revents & POLLIN) {
                struct report r;
                ssize_t got = recv(control[0], &r, sizeof(r), 0);
                if (got == sizeof(r)) {
                    e.code = r.code; e.system_errno = r.syserr;
                    memcpy(e.message, r.message, sizeof(e.message));
                    e.message[sizeof(e.message) - 1] = 0;
                    if (r.ready == 1 && !ready && !e.code) {
                        ready = true;
                        char go = 'G';
                        if (send(control[0], &go, 1, MSG_NOSIGNAL) != 1)
                            shutdown(control[0], SHUT_WR);
                    } else if (r.ready == 2 && !applied && !e.code) {
                        applied = true;
                        if (spawn_shell) {
                            const char *sh = getenv("TAM_MONITOR_SHELL");
                            if (!sh || !*sh) sh = getenv("SHELL");
                            if (!sh || !*sh) sh = "/bin/sh";
                            shell_pid = fork();
                            if (shell_pid == 0) {
                                close(control[0]);
                                if (signals >= 0) close(signals);
                                sigprocmask(SIG_SETMASK, &oldmask, NULL);
                                char vt_str[32];
                                snprintf(vt_str, sizeof(vt_str), "vt%u", vt_num);
                                setenv("TAM_MONITOR_SESSION", vt_str, 1);
                                if (w.keep) setenv("TAM_MONITOR_KEEP", w.keep, 1);
                                execl(sh, sh, (char *)NULL);
                                _exit(127);
                            } else if (shell_pid < 0) {
                                shutdown(control[0], SHUT_WR);
                            }
                        }
                    } else {
                        complete = true;
                        break;
                    }
                } else break;
            }
            if (!(fds[0].revents & POLLIN) && (fds[0].revents & (POLLHUP | POLLERR | POLLNVAL)))
                break;
        }
        if (shell_pid > 0) {
            kill(shell_pid, SIGHUP);
            int st = 0;
            while (waitpid(shell_pid, &st, 0) < 0 && errno == EINTR) {}
        }
        if (signals >= 0) close(signals);
        while (waitpid(child, &status, 0) < 0 && errno == EINTR) {}
        if (!complete || !WIFEXITED(status) || WEXITSTATUS(status)) {
            if (!e.code) {
                e.code = TAM_DISPLAY_RESTORE_FAILED;
                strcpy(e.message, "Recovery guard failed; kernel fallback is unproven");
            }
        }
    }
    struct timespec zero = {0};
    while (sigtimedwait(&mask, NULL, &zero) >= 0) {}
    sigprocmask(SIG_SETMASK, &oldmask, NULL);
finish:
    tam_vt_close(&vt);
    for (int i = 0; i < 2; ++i) if (control[i] >= 0) close(control[i]);
    if (json) {
        printf("{\"ok\":%s,\"code\":%d,\"errno\":%d,\"error\":", e.code ? "false" : "true", e.code, e.system_errno);
        quoted_json(e.message);
        puts("}");
    } else if (e.code) {
        fprintf(stderr, "tam-monitor: %s (code %d, errno %d)\n", e.message, e.code, e.system_errno);
    } else if (!spawn_shell) {
        puts("Targeted console monitor selection restored and released.");
    }
    if (e.code) return 1;
    return spawn_shell ? shell_exit : 0;
}

int tam_monitor_keep(unsigned card, const char *keep, bool shell,
    unsigned seconds, int json)
{
    struct worker_args w = {
        .mode = MODE_KEEP,
        .card = card,
        .keep = keep,
        .seconds = seconds
    };
    return run_supervised_session(&w, shell, json);
}

int tam_monitor_blank_monitors(unsigned card, const char *const *connectors,
    size_t count, unsigned seconds, bool seconds_explicit, int json)
{
    struct worker_args w = {
        .mode = MODE_BLANK,
        .card = card,
        .blank_connectors = connectors,
        .blank_count = count,
        .seconds = seconds_explicit ? seconds : 0
    };
    if (!seconds_explicit) {
        struct tam_vt vt = {.fd = -1};
        struct tam_display_error e = {0};
        if (tam_vt_open(&vt, &e) == TAM_DISPLAY_OK) {
            char sock_path[256] = {0};
            bool has_sup = supervisor_socket_path(vt.number, sock_path, sizeof(sock_path), false) &&
                           supervisor_active(sock_path);
            tam_vt_close(&vt);
            if (has_sup) return run_supervised_session(&w, false, json);
        }
        w.seconds = seconds ? seconds : 15;
    }
    return run_supervised_session(&w, false, json);
}

int tam_monitor_wake(const char *connector, bool all, int json)
{
    struct tam_display_error e = {0};
    struct tam_vt vt = {.fd = -1};
    if (tam_vt_open(&vt, &e)) {
        if (json) {
            printf("{\"ok\":false,\"code\":%d,\"errno\":%d,\"error\":", e.code, e.system_errno);
            quoted_json(e.message);
            puts("}");
        } else {
            fprintf(stderr, "tam-monitor: %s\n", e.message);
        }
        return 1;
    }
    unsigned vt_num = vt.number;
    if (connector && *connector && !all) {
        char req[128];
        snprintf(req, sizeof(req), "WAKE %s", connector);
        int rc = tam_monitor_supervisor_request(vt_num, req, &e);
        if (rc >= 0) {
            tam_vt_close(&vt);
            if (json) {
                printf("{\"ok\":%s,\"code\":%d,\"errno\":%d,\"error\":", e.code ? "false" : "true", e.code, e.system_errno);
                quoted_json(e.message);
                puts("}");
            } else if (e.code) {
                fprintf(stderr, "tam-monitor: %s (code %d, errno %d)\n", e.message, e.code, e.system_errno);
            }
            return e.code ? 1 : 0;
        }
        /* No active supervisor: verify the connector exists and is connected, then wake VT. */
        struct tam_monitor_info list[TAM_MONITOR_MAX_MONITORS];
        size_t count = 0;
        char hw_err[160] = {0};
        if (tam_monitor_discover(false, list, TAM_MONITOR_MAX_MONITORS, &count, hw_err, sizeof(hw_err)) < 0) {
            tam_vt_close(&vt);
            if (json) {
                printf("{\"ok\":false,\"code\":%d,\"errno\":0,\"error\":", TAM_DISPLAY_IO);
                quoted_json(hw_err);
                puts("}");
            } else {
                fprintf(stderr, "tam-monitor: %s\n", hw_err);
            }
            return 1;
        }
        size_t matches = 0, idx = 0;
        for (size_t i = 0; i < count; ++i) {
            if (!strcmp(list[i].id, connector) || !strcmp(list[i].connector, connector)) {
                idx = i;
                ++matches;
            }
        }
        if (matches != 1 || strcmp(list[idx].connection, "connected") != 0) {
            tam_vt_close(&vt);
            e.code = matches > 1 ? TAM_DISPLAY_AMBIGUOUS : matches == 0 ? TAM_DISPLAY_NOT_FOUND : TAM_DISPLAY_UNSUPPORTED;
            snprintf(e.message, sizeof(e.message), "%s",
                matches > 1 ? "Connector name is ambiguous" :
                matches == 0 ? "Selected connector not found" : "Selected connector is not connected");
            if (json) {
                printf("{\"ok\":false,\"code\":%d,\"errno\":0,\"error\":", e.code);
                quoted_json(e.message);
                puts("}");
            } else {
                fprintf(stderr, "tam-monitor: %s\n", e.message);
            }
            return 1;
        }
        tam_vt_wake(&vt, &e);
        tam_vt_close(&vt);
        if (json) {
            printf("{\"ok\":%s,\"code\":%d,\"errno\":%d}\n", e.code ? "false" : "true", e.code, e.system_errno);
        } else if (e.code) {
            fprintf(stderr, "tam-monitor: %s\n", e.message);
        }
        return e.code ? 1 : 0;
    }

    /* wake or wake --all */
    struct tam_display_error sup_err = {0};
    int sup_rc = tam_monitor_supervisor_request(vt_num, "RESTORE", &sup_err);
    tam_vt_wake(&vt, &e);
    tam_vt_close(&vt);
    if (sup_rc > 0 && sup_err.code) e = sup_err;
    if (json) {
        printf("{\"ok\":%s,\"code\":%d,\"errno\":%d}\n", e.code ? "false" : "true", e.code, e.system_errno);
    } else if (e.code) {
        fprintf(stderr, "tam-monitor: %s\n", e.message);
    }
    return e.code ? 1 : 0;
}
