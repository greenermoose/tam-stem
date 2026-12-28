/* SPDX-License-Identifier: GPL-3.0-or-later */
/* tam-workshop: try designs on one display while choosing them on another. */
#ifndef TAM_WORKSHOP_H
#define TAM_WORKSHOP_H

#include <stdbool.h>
#include <stddef.h>
#include <stdio.h>

#include <tam.h>
#include <tam_jtree.h>
#include <tam_key.h>

#define WS_MAX_WORKSHOPS 32
#define WS_MAX_DESIGNS 64
#define WS_MAX_DISPLAYS 16

/* ---- Designs (designs.c) -------------------------------------------- */

struct ws_design {
	char *id;    /* the folder's name */
	char *path;  /* the folder */
	char *name, *about;
	char **try;  /* things to try, NULL-ended */
};

struct ws_workshop {
	char *id, *path;
	char *title, *about;
	bool graphical;
	struct ws_design designs[WS_MAX_DESIGNS];
	size_t count;
};

struct ws_catalog {
	struct ws_workshop *items[WS_MAX_WORKSHOPS];
	size_t count;
	char *problem; /* the first folder that could not be read, or NULL */
};

/* A folder's workshop.json and its designs. NULL with the reason in err. */
struct ws_workshop *ws_workshop_load(const char *path, char *err, size_t cap);
void ws_workshop_free(struct ws_workshop *w);

/* Every workshop on the search path; the first with an id wins. */
void ws_catalog_load(struct ws_catalog *c);
void ws_catalog_free(struct ws_catalog *c);
struct ws_workshop *ws_catalog_find(const struct ws_catalog *c, const char *id);

/* ---- Display roles (roles.c) ---------------------------------------- */

enum ws_role { WS_PANEL, WS_SHOWCASE, WS_PROMPTING, WS_ROLES };

extern const char *const ws_role_id[WS_ROLES];
extern const char *const ws_role_title[WS_ROLES];

/* The place, counted from the left, that a role has by default. */
size_t ws_role_default(enum ws_role role, size_t displays);
/* The display for a role: the chosen one while it is connected, else the
 * default. NULL when there are no displays. */
const char *ws_role_display(enum ws_role role, const char *chosen,
	char *const *names, size_t count);

/* ---- What is remembered (state.c) ------------------------------------ */

struct ws_state {
	char *path;
	tam_jtree *root;
};

/* False with the reason in err when there is a file that cannot be used; it
 * is then left as it is and nothing is saved over it. */
bool ws_state_load(struct ws_state *s, char *err, size_t cap);
bool ws_state_save(struct ws_state *s, char *err, size_t cap);
void ws_state_free(struct ws_state *s);

const char *ws_state_display(const struct ws_state *s, enum ws_role role);
void ws_state_set_display(struct ws_state *s, enum ws_role role,
	const char *name);
/* key is "shown" or "chosen"; "" when unset. */
const char *ws_state_get(const struct ws_state *s, const char *workshop,
	const char *key);
void ws_state_set(struct ws_state *s, const char *workshop, const char *key,
	const char *value);
const char *ws_state_note(const struct ws_state *s, const char *workshop,
	const char *design);
void ws_state_set_note(struct ws_state *s, const char *workshop,
	const char *design, const char *note);

/* ---- The showcase (showcase.c) --------------------------------------- */

/* tam-workshop-showcase comes from tam-twig and does everything that needs a
 * graphical desktop. Each call returns false with the reason in err. */
bool ws_showcase_available(void);
/* Names from left to right. Returns how many. */
size_t ws_showcase_displays(char **names, size_t cap, char *err, size_t errcap);
bool ws_showcase_run(const char *const *args, char *err, size_t cap);

/* ---- Text designs (screen.c) ----------------------------------------- */

#define WS_MAX_LINES 4
#define WS_MAX_ITEMS 12
#define WS_MAX_ENTRIES 16
#define WS_MAX_SPACES 9
#define WS_MAX_PANES 4
#define WS_MAX_ARGS 8

enum ws_item_kind {
	WS_ITEM_TEXT, WS_ITEM_WORKSPACES, WS_ITEM_MODE, WS_ITEM_TITLE,
	WS_ITEM_CLOCK, WS_ITEM_MENU
};

/* Words of a command, NULL-ended; run[0] is NULL for the person's shell. */
struct ws_run {
	const char *words[WS_MAX_ARGS + 1];
};

struct ws_entry {
	const char *label;
	const char *say; /* what to answer instead of running something */
	struct ws_run run;
};

struct ws_item {
	enum ws_item_kind kind;
	const char *text;  /* the words, the clock's format or the menu's name */
	const char *key;   /* what opens the menu, or NULL */
	bool programs;     /* workspaces show the names of their programs */
	struct ws_entry entries[WS_MAX_ENTRIES];
	size_t nentries;
};

enum ws_side { WS_LEFT, WS_CENTER, WS_RIGHT, WS_SIDES };

struct ws_line {
	bool bottom;
	int fg, bg; /* palette numbers, or -1 */
	struct ws_item items[WS_SIDES][WS_MAX_ITEMS];
	size_t count[WS_SIDES];
};

struct ws_space {
	const char *name; /* NULL for its number */
	bool stacked;
	struct { struct ws_run run; int size; } panes[WS_MAX_PANES];
	size_t count;     /* 0: a shell, started when it is first shown */
};

struct ws_screen {
	tam_jtree *doc; /* holds the strings */
	struct ws_line lines[WS_MAX_LINES];
	size_t nlines;
	struct ws_space spaces[WS_MAX_SPACES];
	size_t nspaces;
};

/* A design's screen.json. NULL with the reason in err. */
struct ws_screen *ws_screen_load(const char *design, char *err, size_t cap);
void ws_screen_free(struct ws_screen *s);

/* ---- A private home for text designs (sandbox.c) --------------------- */

/* A new folder with sample files. The caller frees the path. */
char *ws_sandbox_create(char *err, size_t cap);
/* Says so on stderr when it cannot. */
void ws_sandbox_remove(const char *path);
/* From now on this process, and all it starts, see only that home. This is
 * against accidents; it does not confine a program. */
void ws_sandbox_enter(const char *path);

/* ---- The text showcase (text.c, pane.c, cells.c, input.c) -------------------- */

struct tam_vte_term;
struct tam_tty;

/* Show a design in this terminal until F12. home is a sandbox, or NULL for
 * one of its own. Returns the exit status, with the reason in err. */
int ws_text_show(const char *design, const char *home, char *err, size_t cap);

/* Write a terminal's changed rows, or all of them, at a place on the
 * screen. colors is as in tam_tty_t. */
void ws_cells_paint(FILE *out, struct tam_vte_term *t, int row, int col,
	int colors, bool ascii, bool all);
/* The text of a row, without colors. */
size_t ws_cells_text(const struct tam_vte_term *t, int y, char *out,
	size_t cap);

#define WS_KEY_MAX 32
/* What a program in t reads for a key that arrived as raw. */
size_t ws_key_encode(const struct tam_vte_term *t, const tam_key_event_t *key,
	const char *raw, size_t len, char out[WS_KEY_MAX]);
/* The same for a mouse event at a cell counted from 0; 0 when the program
 * did not ask for it. */
size_t ws_mouse_encode(const struct tam_vte_term *t,
	const tam_key_event_t *key, int col, int row, char out[WS_KEY_MAX]);

/* ---- The control panel (panel.c) ------------------------------------- */

int ws_panel_run(struct ws_catalog *catalog, const char *id);

#endif
