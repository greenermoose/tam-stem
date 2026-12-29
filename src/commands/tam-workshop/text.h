/* SPDX-License-Identifier: GPL-3.0-or-later */
#pragma once
#include "pane.h"
#include <tam_tty.h>
#include <tam_uni.h>

#define COUNT(a) (sizeof(a) / sizeof((a)[0]))
#define BACK_KEY TAM_KEY_F12
#define BACK_HINT " F12  Back to the workshop "
#define HITS_MAX 64
/* Two styles for each line: its own, and what stands out on it. */
#define LINE_ROLE(line, strong) (TAM_TUI_ROLE_PROGRAM + 2 * (int)(line) + (strong))
struct space {
	struct ws_pane panes[WS_MAX_PANES];
	size_t count, focus;
	bool started;
};

/* A place on a line that a click acts on. */
struct hit {
	int row, from, to;
	enum { HIT_BACK, HIT_SPACE, HIT_MODE, HIT_MENU } kind;
	size_t index;
	const struct ws_item *item;
};

enum outcome { RUNNING, BACK, CHANGED };

struct text {
	struct ws_screen *design;
	const char *folder;
	tam_tty_t tty;
	tam_tui_t *tui;
	tam_tui_actions_t *actions;
	tam_tui_action_t entries[WS_MAX_ENTRIES];
	char ids[WS_MAX_ENTRIES][8];
	const struct ws_item *menu; /* the one that is open */
	tam_key_parser_t keys;
	char raw[TAM_KEY_BUF_SIZE];
	size_t nraw;
	struct space spaces[WS_MAX_SPACES];
	size_t space, mode;
	struct ws_pane *held; /* the pane a mouse button went down on */
	struct hit hits[HITS_MAX];
	size_t nhits;
	char message[256];
	bool error, ascii, clock, covered;
	int folder_fd;
	enum outcome outcome;
};

static inline struct space *space(struct text *v)
{
	return &v->spaces[v->space];
}

static inline struct ws_pane *focused(struct text *v)
{
	struct space *s = space(v);
	return s->count ? &s->panes[s->focus] : NULL;
}

static inline bool visible(const struct ws_pane *p)
{
	return p->used && p->at.rows > 0 && p->at.cols > 0;
}

void text_start(struct text *v, struct ws_pane *p);
void text_draw(struct text *v);
static const char *const modes[] = { "set", "mirror", "separate" };
void text_say(struct text *v, bool error, const char *text);
