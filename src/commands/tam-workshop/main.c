/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "workshop.h"

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <tam_uni.h>

static void usage(FILE *out)
{
	fputs("Usage: tam-workshop [WORKSHOP]\n"
		"       tam-workshop panel [WORKSHOP]\n"
		"       tam-workshop list | picks | stop\n"
		"       tam-workshop check FOLDER\n"
		"       tam-workshop show FOLDER\n"
		"\n"
		"Try designs on one display while choosing them on another.\n"
		"\n"
		"  (none)     open the control panel and the showcase, each on its\n"
		"             own display when a graphical desktop is running\n"
		"  panel      open the control panel in this terminal\n"
		"  list       list the workshops and their designs\n"
		"  picks      print the designs that were chosen, and the notes\n"
		"  stop       close the showcase\n"
		"  check      say what is wrong with a workshop's folder\n"
		"  show       show the text design in FOLDER in this terminal, until\n"
		"             F12\n"
		"  --version  print the version\n"
		"  --help     show this help\n"
		"\n"
		"New workshops go in ~/.local/share/tamlinux/workshops. The guide\n"
		"for writing one is workshops/README in Tamlinux's share folder.\n",
		out);
}

static int fail(const char *err)
{
	fprintf(stderr, "tam-workshop: %s\n", err);
	return 1;
}

static int list(const struct ws_catalog *c)
{
	for (size_t i = 0; i < c->count; i++) {
		const struct ws_workshop *w = c->items[i];
		printf("%s\t%s\t%s\n", w->id, w->graphical ? "graphical" : "text",
			w->title);
		for (size_t j = 0; j < w->count; j++)
			printf("%s/%s\t%s\n", w->id, w->designs[j].id,
				w->designs[j].name);
	}
	return c->problem ? fail(c->problem) : 0;
}

static int picks(const struct ws_catalog *c)
{
	struct ws_state state;
	char err[512];
	if (!ws_state_load(&state, err, sizeof err))
		return fail(err);
	for (size_t i = 0; i < c->count; i++) {
		const struct ws_workshop *w = c->items[i];
		const char *chosen = ws_state_get(&state, w->id, "chosen");
		if (*chosen)
			printf("%s/%s\tchosen\n", w->id, chosen);
		for (size_t j = 0; j < w->count; j++) {
			const char *note = ws_state_note(&state, w->id,
				w->designs[j].id);
			if (*note)
				printf("%s/%s\tnote\t%s\n", w->id, w->designs[j].id,
					note);
		}
	}
	ws_state_free(&state);
	return 0;
}

static int check(const char *path)
{
	char err[512];
	struct ws_workshop *w = ws_workshop_load(path, err, sizeof err);
	if (!w)
		return fail(err);
	bool ok = true;
	for (size_t i = 0; ok && !w->graphical && i < w->count; i++) {
		struct ws_screen *s = ws_screen_load(w->designs[i].path, err,
			sizeof err);
		ok = s;
		if (!ok)
			fprintf(stderr, "tam-workshop: in %s:\n", w->designs[i].id);
		ws_screen_free(s);
	}
	for (size_t i = 0; ok && w->graphical && ws_showcase_available() &&
			i < w->count; i++)
		ok = ws_showcase_run((const char *const[]){ "check",
			w->designs[i].path, NULL }, err, sizeof err);
	if (ok)
		printf("%s: %zu designs\n", w->title, w->count);
	ws_workshop_free(w);
	return ok ? 0 : fail(err);
}

/* The panel in a terminal window on its display. */
static int open_windows(const char *id)
{
	struct ws_state state;
	char err[512], self[PATH_MAX];
	char *names[WS_MAX_DISPLAYS];
	(void)ws_state_load(&state, err, sizeof err);
	size_t count = ws_showcase_displays(names, WS_MAX_DISPLAYS, err, sizeof err);
	ssize_t len = readlink("/proc/self/exe", self, sizeof self - 1);
	if (!count || len <= 0)
		return fail(count ? strerror(errno) : err);
	self[len] = '\0';
	const char *display[WS_ROLES];
	for (int i = 0; i < WS_ROLES; i++)
		display[i] = ws_role_display((enum ws_role)i,
			ws_state_display(&state, (enum ws_role)i), names, count);
	const char *const args[] = { "open", "--display", display[WS_PANEL],
		"--return", display[WS_PROMPTING], "--", self, "panel", id, NULL };
	int status = ws_showcase_run(args, err, sizeof err) ? 0 : fail(err);
	for (size_t i = 0; i < count; i++)
		free(names[i]);
	ws_state_free(&state);
	return status;
}

int main(int argc, char **argv)
{
	const char *command = argc > 1 ? argv[1] : "";
	if (!strcmp(command, "--help") || !strcmp(command, "-h")) {
		usage(stdout);
		return 0;
	}
	if (!strcmp(command, "--version")) {
		puts("tam-workshop " TAM_WORKSHOP_VERSION);
		return 0;
	}
	if (tam_install_guard("tam-workshop") != 0)
		return 1;
	(void)tam_locale_init();
	if (!strcmp(command, "check") && argc == 3)
		return check(argv[2]);
	if (!strcmp(command, "show") && argc == 3) {
		char err[1024] = "";
		const char *home = getenv("TAM_WORKSHOP_HOME");
		char *copy = home && *home ? strdup(home) : NULL;
		int status = ws_text_show(argv[2], copy, err, sizeof err);
		free(copy);
		return status ? fail(err) : 0;
	}
	if (!strcmp(command, "stop") && argc == 2) {
		char err[512];
		return ws_showcase_run((const char *const[]){ "stop", NULL }, err,
			sizeof err) ? 0 : fail(err);
	}

	struct ws_catalog catalog;
	ws_catalog_load(&catalog);
	int status;
	bool panel = !strcmp(command, "panel");
	const char *id = panel ? (argc > 2 ? argv[2] : NULL) :
		*command ? command : NULL;
	if (!strcmp(command, "list") && argc == 2) {
		status = list(&catalog);
	} else if (!strcmp(command, "picks") && argc == 2) {
		status = picks(&catalog);
	} else if (argc > 2 + panel || (id && *id == '-')) {
		usage(stderr);
		status = 2;
	} else if (id && !ws_catalog_find(&catalog, id)) {
		char err[1024];
		snprintf(err, sizeof err, "no workshop called %s%s%s", id,
			catalog.problem ? "; " : "",
			catalog.problem ? catalog.problem : "");
		status = fail(err);
	} else if (!panel && ws_showcase_available()) {
		status = open_windows(id);
	} else {
		status = ws_panel_run(&catalog, id);
	}
	ws_catalog_free(&catalog);
	return status;
}
