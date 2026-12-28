/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef TAM_WORKSHOP_PANE_H
#define TAM_WORKSHOP_PANE_H

#include "workshop.h"

#include <tam_tui.h>
#include <tam_vte_pty.h>
#include <tam_vte_term.h>

struct ws_pane {
	struct tam_vte_term term;
	struct tam_vte_pty pty;   /* master is -1 before and after */
	const struct ws_run *run; /* NULL for the person's shell */
	bool used, ended;
	int ended_fd; /* a pidfd: readable when the program has ended */
	tam_tui_rect_t at;
	bool repaint;
};

/* Start the program at the size of p->at. False with the reason in err. */
bool ws_pane_start(struct ws_pane *p, char *err, size_t cap);
/* Queue what was typed; the caller flushes p->pty. */
void ws_pane_send(struct ws_pane *p, const char *data, size_t len);
/* The name of the program that has the pane's keyboard, or "". */
void ws_pane_program(const struct ws_pane *p, char *out, size_t cap);
/* Take what the program wrote, when p->pty.master is readable. */
void ws_pane_read(struct ws_pane *p);
/* Clean up and say so, when p->ended_fd is readable. */
void ws_pane_ended(struct ws_pane *p);
/* Close panes that were used, and everything started in them. */
void ws_panes_end(struct ws_pane **panes, size_t count);

#endif
