/* SPDX-License-Identifier: GPL-3.0-or-later */
/* tam-workshop: try designs on one display while choosing them on another. */
#ifndef TAM_WORKSHOP_H
#define TAM_WORKSHOP_H

#include <stdbool.h>
#include <stddef.h>

#include <tam.h>
#include <tam_jtree.h>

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

/* ---- The control panel (panel.c) ------------------------------------- */

int ws_panel_run(struct ws_catalog *catalog, const char *id);

#endif
