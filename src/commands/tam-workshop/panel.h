/* SPDX-License-Identifier: GPL-3.0-or-later */
#pragma once
#include "workshop.h"
#include <tam_tty.h>
#include <tam_tui.h>
#define COUNT(a) (sizeof(a) / sizeof((a)[0]))
#define VIEW "panel"
#define TEXT_HINT "Press Enter to try a design. F12 comes back here."
#define LINES_MAX 256
struct line {
	char text[512];
	int role;
};

struct panel {
	tam_tui_t *tui;
	struct ws_catalog *catalog;
	struct ws_state state;
	size_t tab; /* a workshop, or catalog->count for Displays */
	tam_tui_list_t list, roles;
	tam_tui_view_t view;
	struct line lines[LINES_MAX];
	size_t nlines;
	char *displays[WS_MAX_DISPLAYS];
	size_t ndisplays;
	bool graphical;      /* the desktop can hold a showcase */
	bool showing;        /* the showcase is up */
	char shown_path[PATH_MAX];
	char message[512];
	bool error, running;
	int events, folders; /* epoll, and the inotify inside it */
	int shown_watch;
	char *home;          /* the private home of text designs, or NULL */
};

static inline struct ws_workshop *workshop(const struct panel *p)
{
	return p->tab < p->catalog->count ? p->catalog->items[p->tab] : NULL;
}

static inline struct ws_design *current(const struct panel *p)
{
	struct ws_workshop *w = workshop(p);
	return w && p->list.current < w->count ? &w->designs[p->list.current] :
		NULL;
}

static inline const char *display_for(const struct panel *p, enum ws_role role)
{
	return ws_role_display(role, ws_state_display(&p->state, role),
		p->displays, p->ndisplays);
}

void panel_draw(struct panel *p);
