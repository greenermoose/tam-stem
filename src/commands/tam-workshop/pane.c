/* SPDX-License-Identifier: GPL-3.0-or-later */
/* A program in a pane of a text design, on a terminal of its own. */
#include "pane.h"

#include <dirent.h>
#include <errno.h>
#include <poll.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>

/* For programs to end when asked, before they are killed. */
#define END_MS 1000

bool ws_pane_start(struct ws_pane *p, char *err, size_t cap)
{
	/* libtam-vte offers programs a footer row that is not drawn here, so
	 * they are told not to use it. */
	const char *shell = getenv("SHELL");
	const char *argv[WS_MAX_ARGS + 4] = { "env", "-u", "TAM_LAST_FOOTER",
		shell && *shell == '/' ? shell : "/bin/sh" };
	for (size_t i = 0; p->run && i < WS_MAX_ARGS && p->run->words[i]; i++)
		argv[3 + i] = p->run->words[i];
	int cols = p->at.cols > 0 ? p->at.cols : 80;
	int rows = p->at.rows > 0 ? p->at.rows : 24;
	p->ended_fd = -1;
	p->ended = false;
	p->repaint = true;
	p->pty.master = -1;
	if (tam_vte_term_init(&p->term, cols, rows) != 0) {
		snprintf(err, cap, "Out of memory");
		return false;
	}
	p->used = true;
	if (tam_vte_pty_spawn_in(&p->pty, "tam-workshop", (char *const *)argv,
			NULL, getenv("HOME"), NULL, cols, rows, 0, 0, err,
			cap) != 0) {
		p->ended = true;
		return false;
	}
	p->ended_fd = (int)syscall(SYS_pidfd_open, p->pty.pid, 0);
	return true;
}

void ws_pane_send(struct ws_pane *p, const char *data, size_t len)
{
	if (len && !p->ended && p->pty.master >= 0)
		(void)tam_vte_pty_queue(&p->pty, data, len);
}

void ws_pane_program(const struct ws_pane *p, char *out, size_t cap)
{
	*out = '\0';
	if (!p->used || p->ended)
		return;
	pid_t pid = tam_vte_pty_fg_pgrp(&p->pty);
	if (tam_vte_pty_read_proc_comm(pid > 0 ? pid : p->pty.pid, NULL, out,
			cap) != 0)
		*out = '\0';
}

/* Ask or force everything started in the pane's session. */
static bool signal_session(pid_t session, int sig)
{
	bool found = false;
	DIR *proc = opendir("/proc");
	for (struct dirent *e; proc && (e = readdir(proc));) {
		pid_t pid = (pid_t)strtol(e->d_name, NULL, 10);
		if (pid > 0 && getsid(pid) == session && kill(pid, sig) == 0)
			found = true;
	}
	if (proc)
		closedir(proc);
	return found;
}

void ws_pane_read(struct ws_pane *p)
{
	char buf[16384];
	/* A few pieces at a time, so that keys are read in between. */
	for (int i = 0; i < 8; i++) {
		ssize_t n = read(p->pty.master, buf, sizeof buf);
		if (n < 0 && errno == EINTR)
			continue;
		if (n < 0 && errno == EAGAIN)
			break;
		if (n <= 0) {
			close(p->pty.master);
			p->pty.master = -1;
			break;
		}
		tam_vte_term_feed(&p->term, buf, (size_t)n);
	}
	if (p->term.reply_len) {
		ws_pane_send(p, (const char *)p->term.reply, p->term.reply_len);
		p->term.reply_len = 0;
	}
	/* Copying to the real clipboard and notices are left alone. */
	tam_vte_term_osc52_clear_write(&p->term);
	p->term.osc52_read_pending = false;
	tam_vte_term_notify_clear(&p->term);
}

void ws_pane_ended(struct ws_pane *p)
{
	if (p->pty.master >= 0)
		ws_pane_read(p); /* its last words */
	/* What it left behind goes too. Until it is waited for, no other program
	 * can have its number. */
	(void)signal_session(p->pty.pid, SIGKILL);
	while (waitpid(p->pty.pid, NULL, 0) < 0 && errno == EINTR)
		;
	p->pty.pid = 0;
	close(p->ended_fd);
	p->ended_fd = -1;
	p->ended = true;
	static const char text[] = "\033[?1049l\033[?1000l\033[?1002l"
		"\033[?1003l\033[0m\r\nThis program has ended. Press Enter to start "
		"it again.";
	tam_vte_term_reset_view(&p->term);
	tam_vte_term_feed(&p->term, text, sizeof text - 1);
}

/* Close panes. Programs get a hangup, as from a closing terminal. */
void ws_panes_end(struct ws_pane **panes, size_t count)
{
	struct pollfd left[WS_MAX_SPACES * WS_MAX_PANES];
	for (size_t i = 0; i < count; i++) {
		if (panes[i]->pty.pid > 0)
			(void)signal_session(panes[i]->pty.pid, SIGHUP);
		tam_vte_pty_close(&panes[i]->pty);
		left[i] = (struct pollfd){ panes[i]->ended_fd, POLLIN, 0 };
	}
	int64_t until = tam_monotonic_ms() + END_MS;
	for (;;) {
		bool waiting = false;
		for (size_t i = 0; i < count; i++) {
			if (left[i].revents)
				left[i].fd = -1;
			waiting |= left[i].fd >= 0;
		}
		int64_t ms = until - tam_monotonic_ms();
		if (!waiting || ms <= 0)
			break;
		if (poll(left, (nfds_t)count, (int)ms) < 0 && errno != EINTR)
			break;
	}
	for (size_t i = 0; i < count; i++) {
		struct ws_pane *p = panes[i];
		if (p->pty.pid > 0) {
			(void)signal_session(p->pty.pid, SIGKILL);
			while (waitpid(p->pty.pid, NULL, 0) < 0 &&
					errno == EINTR)
				;
		}
		if (p->ended_fd >= 0)
			close(p->ended_fd);
		tam_vte_term_free(&p->term);
	}
}
