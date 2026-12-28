/* SPDX-License-Identifier: GPL-3.0-or-later */
/* The control panel: which design is on the showcase, what it is and what to
 * try, and which display each part uses. */
#include "workshop.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/epoll.h>
#include <sys/eventfd.h>
#include <sys/inotify.h>
#include <sys/mman.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>

#include <tam_tty.h>
#include <tam_tui.h>
#include <tam_uni.h>

#define COUNT(a) (sizeof(a) / sizeof((a)[0]))
#define VIEW "panel"
#define TEXT_HINT "Press Enter to try a design. F12 comes back here."

extern char **environ;

static volatile sig_atomic_t ended; /* SIGHUP or SIGTERM came */
static int ended_fd = -1;
#define LINES_MAX 256
#define FOLDER_EVENTS \
	(IN_CLOSE_WRITE | IN_MOVED_TO | IN_MOVED_FROM | IN_CREATE | IN_DELETE)

static const tam_tui_action_t keys[] = {
	{ "help", "Guide", { "g", "Ctrl+G" }, TAM_TUI_HINT },
	{ "quit", "Close the workshop", { "q", "Ctrl+Q" }, 0 },
	{ "commands", "Commands", { "Ctrl+E" }, TAM_TUI_HINT },
	{ "cancel", "Cancel", { "Escape" }, 0 },
	{ "up", "Up", { "Up", "k" }, 0 },
	{ "down", "Down", { "Down", "j" }, 0 },
	{ "page-up", "Scroll the text up", { "PageUp" }, 0 },
	{ "page-down", "Scroll the text down", { "PageDown", "Space" }, 0 },
	{ "open", "Show this one", { "Enter" }, TAM_TUI_MENU },
	{ "next", "Show the next design", { "Right", "n" }, 0 },
	{ "back", "Show the design before", { "Left", "p" }, 0 },
	{ "reset", "Start the showcase afresh", { "r" }, 0 },
	{ "choose", "Choose this design", { "c" }, TAM_TUI_MENU },
	{ "note", "Write a note", { "a" }, TAM_TUI_MENU },
	{ "next-tab", "Next page", { "Tab", "Alt+n" }, 0 },
	{ "previous-tab", "Page before", { "Shift+Tab", "Alt+p" }, 0 },
};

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

static struct ws_workshop *workshop(const struct panel *p)
{
	return p->tab < p->catalog->count ? p->catalog->items[p->tab] : NULL;
}

static struct ws_design *current(const struct panel *p)
{
	struct ws_workshop *w = workshop(p);
	return w && p->list.current < w->count ? &w->designs[p->list.current] :
		NULL;
}

static void say(struct panel *p, bool error, const char *text)
{
	snprintf(p->message, sizeof p->message, "%s", text);
	p->error = error;
}

static void save(struct panel *p)
{
	char err[512];
	if (!ws_state_save(&p->state, err, sizeof err))
		say(p, true, err);
}

static const char *display_for(const struct panel *p, enum ws_role role)
{
	return ws_role_display(role, ws_state_display(&p->state, role),
		p->displays, p->ndisplays);
}

/* ---- Drawing --------------------------------------------------------- */

static void add_line(struct panel *p, int role, const char *text, size_t len)
{
	if (p->nlines == LINES_MAX)
		return;
	struct line *line = &p->lines[p->nlines++];
	line->role = role;
	snprintf(line->text, sizeof line->text, "%.*s", (int)len, text);
}

/* Words over as many lines as they need. Lines after the first start under
 * the first one's text when it has a bullet. */
static void add_text(struct panel *p, int role, const char *bullet,
	const char *text, int width)
{
	int indent = (int)strlen(bullet);
	int room = width - indent;
	if (room < 10)
		room = 10;
	const char *at = text;
	bool first = true;
	while (*at || first) {
		size_t end = 0, cut = 0;
		int used = 0;
		while (at[end] && at[end] != '\n') {
			size_t word = strcspn(at + end + 1, " \n") + 1;
			int cells = tam_uni_str_width(at + end, word);
			if (used + cells > room && cut)
				break;
			used += cells;
			end += word;
			cut = end;
		}
		char out[512];
		int n = snprintf(out, sizeof out, "%*s%.*s", indent,
			first ? bullet : "", (int)end, at);
		add_line(p, role, out, n < 0 ? 0 : (size_t)n);
		first = false;
		at += end;
		at += *at == ' ' || *at == '\n';
	}
}

static void describe(struct panel *p, int width)
{
	struct ws_workshop *w = workshop(p);
	struct ws_design *d = current(p);
	p->nlines = 0;
	if (!w || !d)
		return;
	add_text(p, TAM_TUI_ROLE_TITLE, "", d->name, width);
	if (!strcmp(ws_state_get(&p->state, w->id, "chosen"), d->id))
		add_text(p, TAM_TUI_ROLE_ACCENT, "", "You chose this one.", width);
	add_line(p, 0, "", 0);
	add_text(p, TAM_TUI_ROLE_TEXT, "", d->about, width);
	if (d->try[0]) {
		add_line(p, 0, "", 0);
		add_text(p, TAM_TUI_ROLE_TITLE, "", "Try", width);
		for (size_t i = 0; d->try[i]; i++)
			add_text(p, TAM_TUI_ROLE_TEXT, "- ", d->try[i], width);
	}
	const char *note = ws_state_note(&p->state, w->id, d->id);
	if (*note) {
		add_line(p, 0, "", 0);
		add_text(p, TAM_TUI_ROLE_TITLE, "", "Your note", width);
		add_text(p, TAM_TUI_ROLE_TEXT, "", note, width);
	}
	if (*w->about) {
		add_line(p, 0, "", 0);
		add_text(p, TAM_TUI_ROLE_TITLE, "", "About this workshop", width);
		add_text(p, TAM_TUI_ROLE_DIM, "", w->about, width);
	}
}

static size_t design_count(void *ctx)
{
	struct ws_workshop *w = workshop(ctx);
	return w ? w->count : 0;
}

static void design_row(void *ctx, size_t index, tam_tui_row_t *out)
{
	struct panel *p = ctx;
	struct ws_workshop *w = workshop(p);
	struct ws_design *d = &w->designs[index];
	bool shown = p->showing && !strcmp(d->path, p->shown_path);
	bool chosen = !strcmp(ws_state_get(&p->state, w->id, "chosen"), d->id);
	out->cells[0] = d->name;
	out->cells[1] = shown ? "showing" : chosen ? "chosen" : "";
	out->marked = chosen;
	out->role = shown ? TAM_TUI_ROLE_ACCENT : TAM_TUI_ROLE_TEXT;
}

static size_t text_count(void *ctx)
{
	return ((struct panel *)ctx)->nlines;
}

static void text_line(void *ctx, size_t index, tam_tui_line_t *out)
{
	struct panel *p = ctx;
	out->text = p->lines[index].text;
	out->len = TAM_TUI_NUL;
	out->role = p->lines[index].role;
}

static size_t role_count(void *ctx)
{
	(void)ctx;
	return WS_ROLES;
}

static void role_row(void *ctx, size_t index, tam_tui_row_t *out)
{
	struct panel *p = ctx;
	const char *name = display_for(p, (enum ws_role)index);
	static const char *const places[] = { "left", "center", "right" };
	out->cells[0] = ws_role_title[index];
	out->cells[1] = name ? name : "not known";
	out->cells[2] = "";
	for (size_t i = 0; name && p->ndisplays == 3 && i < 3; i++)
		if (!strcmp(p->displays[i], name))
			out->cells[2] = places[i];
}

static void draw_designs(struct panel *p, tam_tui_rect_t body)
{
	/* Room for every button at 80 columns; below that the list stays. */
	const tam_tui_pane_t sizes[] = { { 22, 1, 0 },
		{ body.cols >= 80 ? 54 : 30, 2, 1 } };
	static const tam_tui_column_t columns[] = {
		{ { 8, 1, 1 }, false }, { { 7, 0, 0 }, true }
	};
	tam_tui_rect_t area[2];
	tam_tui_split(p->tui, body, TAM_TUI_SIDE_BY_SIDE, sizes, 2, area);
	const tam_tui_list_model_t list = {
		design_count, design_row, p, columns, COUNT(columns)
	};
	if (area[0].cols > 0)
		tam_tui_list_draw(p->tui, area[0], &p->list, &list, true);

	static const tam_tui_button_t buttons[] = {
		{ "Back", "back" }, { "Next", "next" }, { "Reset", "reset" },
		{ "Choose", "choose" }, { "Note", "note" }
	};
	tam_tui_rect_t text = { area[1].row, area[1].col + 1,
		area[1].rows - 2, area[1].cols - 2 };
	if (text.rows < 1 || text.cols < 1)
		return;
	describe(p, text.cols);
	const tam_tui_view_model_t view = { text_count, text_line, p };
	tam_tui_view_draw(p->tui, text, &p->view, &view);
	tam_tui_rect_t bar = { area[1].row + area[1].rows - 1, text.col, 1,
		text.cols };
	tam_tui_buttons(p->tui, bar, 0, buttons, COUNT(buttons), SIZE_MAX);
}

static void draw_displays(struct panel *p, tam_tui_rect_t body)
{
	static const tam_tui_column_t columns[] = {
		{ { 13, 0, 2 }, false }, { { 9, 0, 1 }, false },
		{ { 6, 1, 0 }, false }
	};
	const tam_tui_list_model_t list = {
		role_count, role_row, p, columns, COUNT(columns)
	};
	tam_tui_rect_t top = { body.row, body.col, WS_ROLES, body.cols };
	if (body.rows < WS_ROLES)
		return;
	tam_tui_list_draw(p->tui, top, &p->roles, &list, true);
	tam_tui_rect_t rest = { body.row + WS_ROLES + 1, body.col + 2,
		body.rows - WS_ROLES - 1, body.cols - 4 };
	if (rest.rows < 1 || rest.cols < 1)
		return;
	p->nlines = 0;
	add_text(p, TAM_TUI_ROLE_TEXT, "", "Press Enter, or click a row, to use "
		"the next display for it. Two parts that would share a display "
		"change places. The showcase moves at once. The control panel and "
		"prompting use their displays the next time you open the workshop.",
		rest.cols);
	const tam_tui_view_model_t view = { text_count, text_line, p };
	tam_tui_view_draw(p->tui, rest, &p->view, &view);
}

static void draw(struct panel *p)
{
	const char *names[WS_MAX_WORKSHOPS + 1];
	size_t count = 0;
	for (; count < p->catalog->count; count++)
		names[count] = p->catalog->items[count]->title;
	if (p->graphical)
		names[count++] = "Displays";
	struct ws_design *d = current(p);
	tam_tui_menu_title(p->tui, d ? d->name : "Displays");
	tam_tui_frame_begin(p->tui);
	tam_tui_rect_t room = tam_tui_title(p->tui, "tam-workshop", NULL);
	tam_tui_tabs(p->tui, room, names, count, p->tab);
	tam_tui_rect_t body = tam_tui_body(p->tui);
	if (workshop(p))
		draw_designs(p, body);
	else
		draw_displays(p, body);
	const tam_tui_status_t status = {
		.left = p->message,
		.left_role = p->error ? TAM_TUI_ROLE_ERROR : 0,
		.hints = tam_tui_hints(p->tui),
		.version = TAM_WORKSHOP_VERSION,
	};
	tam_tui_status(p->tui, &status);
	(void)tam_tui_frame_end(p->tui);
}

/* ---- The showcase ---------------------------------------------------- */

/* Wait for a design in this terminal to end, and end it with the panel. */
static bool wait_for(pid_t pid)
{
	int fd = (int)syscall(SYS_pidfd_open, pid, 0), status = 0;
	struct pollfd fds[] = { { fd, POLLIN, 0 }, { ended_fd, POLLIN, 0 } };
	while (fd >= 0 && !fds[0].revents) {
		if (poll(fds, 2, -1) > 0 && fds[1].revents) {
			(void)kill(pid, SIGTERM);
			fds[1].fd = -1;
		}
	}
	while (waitpid(pid, &status, 0) < 0 && errno == EINTR)
		;
	if (fd >= 0)
		close(fd);
	return WIFEXITED(status) && WEXITSTATUS(status) == 0;
}

/* The last line that was written to a file. */
static void last_line(int fd, char *out, size_t cap)
{
	char text[1024];
	ssize_t n = pread(fd, text, sizeof text - 1, 0);
	size_t len = n > 0 ? (size_t)n : 0;
	while (len && text[len - 1] == '\n')
		len--;
	text[len] = '\0';
	const char *at = strrchr(text, '\n');
	snprintf(out, cap, "%s", len ? at ? at + 1 : text :
		"The design ended early");
}

/* A text design takes this terminal until F12. */
static void show_text(struct panel *p, struct ws_workshop *w,
	struct ws_design *d)
{
	char err[512], text[512];
	if (!p->home && !(p->home = ws_sandbox_create(err, sizeof err))) {
		say(p, true, err);
		return;
	}
	ws_state_set(&p->state, w->id, "shown", d->id);
	save(p);
	posix_spawn_file_actions_t files;
	int log = memfd_create("tam-workshop", MFD_CLOEXEC);
	if (log < 0 || posix_spawn_file_actions_init(&files) != 0) {
		say(p, true, "Cannot start the design");
		if (log >= 0)
			close(log);
		return;
	}
	(void)posix_spawn_file_actions_adddup2(&files, log, STDERR_FILENO);
	char *const argv[] = { "tam-workshop", "show", d->path, NULL };
	pid_t pid;
	setenv("TAM_WORKSHOP_HOME", p->home, 1);
	(void)tam_tui_suspend(p->tui);
	int failed = posix_spawn(&pid, "/proc/self/exe", &files, NULL, argv,
		environ);
	bool ok = !failed && wait_for(pid);
	(void)tam_tui_resume(p->tui);
	(void)posix_spawn_file_actions_destroy(&files);
	if (ok) {
		snprintf(text, sizeof text, "Back from %s", d->name);
	} else if (failed) {
		snprintf(text, sizeof text, "Cannot start the design: %s",
			strerror(failed));
	} else {
		last_line(log, text, sizeof text);
	}
	close(log);
	say(p, !ok, text);
}

static void leave_home(struct panel *p)
{
	if (p->home)
		ws_sandbox_remove(p->home);
	free(p->home);
	p->home = NULL;
}

static void show(struct panel *p)
{
	struct ws_workshop *w = workshop(p);
	struct ws_design *d = current(p);
	if (!w || !d)
		return;
	if (!w->graphical) {
		show_text(p, w, d);
		return;
	}
	const char *display = display_for(p, WS_SHOWCASE);
	if (!display) {
		say(p, true, "No display for the showcase");
		return;
	}
	char err[512], text[512];
	snprintf(text, sizeof text, "Starting %s", d->name);
	say(p, false, text);
	draw(p);
	const char *const args[] = { "show", "--display", display, d->path, NULL };
	if (!ws_showcase_run(args, err, sizeof err)) {
		say(p, true, err);
		return;
	}
	p->showing = true;
	snprintf(p->shown_path, sizeof p->shown_path, "%s", d->path);
	ws_state_set(&p->state, w->id, "shown", d->id);
	snprintf(text, sizeof text, "%s is on %s", d->name, display);
	say(p, false, text);
	save(p);
}

static void step(struct panel *p, long delta)
{
	struct ws_workshop *w = workshop(p);
	if (!w)
		return;
	/* From the design that is showing, not from the row being read. */
	for (size_t i = 0; p->showing && i < w->count; i++)
		if (!strcmp(w->designs[i].path, p->shown_path))
			p->list.current = i;
	p->list.current = (p->list.current + w->count + (size_t)delta) % w->count;
	p->view.top = 0;
	show(p);
}

static void reset(struct panel *p)
{
	struct ws_workshop *w = workshop(p);
	char err[512];
	if (w && !w->graphical) {
		leave_home(p);
		show(p);
		return;
	}
	if (!ws_showcase_run((const char *const[]){ "stop", NULL }, err,
			sizeof err)) {
		say(p, true, err);
		return;
	}
	p->showing = false;
	show(p);
}

static void choose(struct panel *p)
{
	struct ws_workshop *w = workshop(p);
	struct ws_design *d = current(p);
	if (!w || !d)
		return;
	bool undo = !strcmp(ws_state_get(&p->state, w->id, "chosen"), d->id);
	ws_state_set(&p->state, w->id, "chosen", undo ? NULL : d->id);
	char text[512];
	snprintf(text, sizeof text, undo ? "%s is no longer your choice" :
		"You chose %s", d->name);
	say(p, false, text);
	save(p);
}

static void ask_note(struct panel *p)
{
	struct ws_workshop *w = workshop(p);
	struct ws_design *d = current(p);
	if (!w || !d)
		return;
	const tam_tui_prompt_options_t options = {
		.label = "Note",
		.initial = ws_state_note(&p->state, w->id, d->id),
		.submit = "Save",
	};
	if (tam_tui_prompt(p->tui, &options) != 0)
		say(p, true, "Cannot ask for a note");
}

static void next_display(struct panel *p)
{
	enum ws_role role = (enum ws_role)p->roles.current;
	const char *was = display_for(p, role);
	if (!was || p->ndisplays < 2)
		return;
	size_t at = 0;
	while (strcmp(p->displays[at], was))
		at++;
	const char *now = p->displays[(at + 1) % p->ndisplays];
	const char *showcase = display_for(p, WS_SHOWCASE);
	/* Read every role first: setting one can change another's default. */
	const char *names[WS_ROLES];
	for (int i = 0; i < WS_ROLES; i++) {
		names[i] = display_for(p, (enum ws_role)i);
		if (i != (int)role && !strcmp(names[i], now))
			names[i] = was;
	}
	names[role] = now;
	for (int i = 0; i < WS_ROLES; i++)
		ws_state_set_display(&p->state, (enum ws_role)i, names[i]);
	save(p);
	const char *moved = display_for(p, WS_SHOWCASE);
	if (!p->showing || !strcmp(moved, showcase))
		return;
	char err[512], text[128];
	const char *const args[] = { "move", "--display", moved, NULL };
	bool ok = ws_showcase_run(args, err, sizeof err);
	snprintf(text, sizeof text, "The showcase is on %s", moved);
	say(p, !ok, ok ? text : err);
}

/* ---- Folders that change --------------------------------------------- */

static int watch_folder(struct panel *p, const char *path)
{
	return p->folders < 0 ? -1 :
		inotify_add_watch(p->folders, path, FOLDER_EVENTS | IN_ONLYDIR);
}

static void watch_tree(struct panel *p, const char *path, int depth)
{
	(void)watch_folder(p, path);
	DIR *dir = depth ? opendir(path) : NULL;
	for (struct dirent *e; dir && (e = readdir(dir));) {
		char child[PATH_MAX];
		if (e->d_name[0] != '.' && snprintf(child, sizeof child, "%s/%s",
				path, e->d_name) < (int)sizeof child)
			watch_tree(p, child, depth - 1);
	}
	if (dir)
		closedir(dir);
}

/* The folder for new workshops, and every one that is loaded. Watching the
 * same folder again changes nothing. */
static void watch_all(struct panel *p)
{
	char *home = tam_xdg_path(TAM_XDG_DATA, "workshops", NULL, true);
	if (home && !getenv("TAM_WORKSHOP_PATH"))
		watch_tree(p, home, 2);
	free(home);
	for (size_t i = 0; i < p->catalog->count; i++)
		watch_tree(p, p->catalog->items[i]->path, 1);
	p->shown_watch = *p->shown_path ? watch_folder(p, p->shown_path) : -1;
}

static void only_possible(struct panel *p)
{
	size_t kept = 0;
	for (size_t i = 0; i < p->catalog->count; i++) {
		struct ws_workshop *w = p->catalog->items[i];
		if (w->graphical && !p->graphical)
			ws_workshop_free(w);
		else
			p->catalog->items[kept++] = w;
	}
	p->catalog->count = kept;
}

static void select_ids(struct panel *p, const char *id, const char *design)
{
	p->tab = 0;
	for (size_t i = 0; i < p->catalog->count; i++)
		if (!strcmp(p->catalog->items[i]->id, id))
			p->tab = i;
	struct ws_workshop *w = workshop(p);
	size_t row = 0;
	for (size_t i = 0; w && i < w->count; i++)
		if (!strcmp(w->designs[i].id, design))
			row = i;
	tam_tui_list_set(&p->list, w ? w->count : 0, row);
}

static void reload(struct panel *p)
{
	/* Read what is new after watching it, so that nothing is missed. */
	watch_all(p);
	struct ws_catalog next;
	ws_catalog_load(&next);
	struct ws_workshop *w = workshop(p);
	struct ws_design *d = current(p);
	bool displays = !w;
	char *id = strdup(w ? w->id : ""), *design = strdup(d ? d->id : "");
	ws_catalog_free(p->catalog);
	*p->catalog = next;
	only_possible(p);
	if (id && design)
		select_ids(p, id, design);
	if (displays)
		p->tab = p->catalog->count;
	free(id);
	free(design);
	if (p->catalog->problem)
		say(p, true, p->catalog->problem);
	else if (p->error)
		say(p, false, "");
	watch_all(p);
}

/* True when something in the shown design changed. */
static bool read_folders(struct panel *p, bool *changed)
{
	_Alignas(struct inotify_event) char buf[4096];
	bool shown = false;
	ssize_t n;
	while ((n = read(p->folders, buf, sizeof buf)) > 0)
		for (char *at = buf; at < buf + n;) {
			const struct inotify_event *e = (const void *)at;
			*changed = true;
			shown |= e->wd == p->shown_watch &&
				(e->mask & (IN_CLOSE_WRITE | IN_MOVED_TO));
			at += sizeof *e + e->len;
		}
	return shown;
}

/* ---- Input ----------------------------------------------------------- */

static void open_tab(struct panel *p, size_t tab)
{
	size_t tabs = p->catalog->count + p->graphical;
	if (!tabs)
		return;
	p->tab = tab % tabs;
	struct ws_workshop *w = workshop(p);
	p->view = (tam_tui_view_t){ 0 };
	if (w)
		select_ids(p, w->id, ws_state_get(&p->state, w->id, "shown"));
	if (w && !w->graphical)
		say(p, false, TEXT_HINT);
}

static void act(struct panel *p, const char *action)
{
	size_t tabs = p->catalog->count + p->graphical;
	struct ws_workshop *w = workshop(p);
	if (!strcmp(action, "quit"))
		p->running = false;
	else if (!strcmp(action, "next-tab"))
		open_tab(p, p->tab + 1);
	else if (!strcmp(action, "previous-tab"))
		open_tab(p, p->tab + tabs - 1);
	else if (!strcmp(action, "page-up"))
		tam_tui_view_page(&p->view, p->nlines, -1);
	else if (!strcmp(action, "page-down"))
		tam_tui_view_page(&p->view, p->nlines, 1);
	else if (!w && !strcmp(action, "open"))
		next_display(p);
	else if (!w)
		(void)tam_tui_list_action(&p->roles, WS_ROLES, action);
	else if (!strcmp(action, "open"))
		show(p);
	else if (!strcmp(action, "next"))
		step(p, 1);
	else if (!strcmp(action, "back"))
		step(p, -1);
	else if (!strcmp(action, "reset"))
		reset(p);
	else if (!strcmp(action, "choose"))
		choose(p);
	else if (!strcmp(action, "note"))
		ask_note(p);
	else if (tam_tui_list_action(&p->list, w->count, action))
		p->view.top = 0;
}

static void handle(struct panel *p, const tam_tui_event_t *ev)
{
	struct ws_workshop *w = workshop(p);
	struct ws_design *d = current(p);
	switch (ev->type) {
	case TAM_TUI_EVENT_ACTION:
		act(p, ev->action);
		break;
	case TAM_TUI_EVENT_TAB:
		open_tab(p, ev->index);
		break;
	case TAM_TUI_EVENT_FOCUS:
		if (ev->index == SIZE_MAX)
			break;
		p->view.top = 0;
		if (w)
			show(p);
		else
			next_display(p);
		break;
	case TAM_TUI_EVENT_SUBMIT:
		if (w && d) {
			ws_state_set_note(&p->state, w->id, d->id, ev->text);
			say(p, false, "Note saved");
			save(p);
		}
		break;
	default:
		break;
	}
	if (p->running)
		draw(p);
}

static void woken(struct panel *p, tam_tui_actions_t *actions, int keys_fd)
{
	char err[256];
	if (tam_tui_keys_signaled(actions, keys_fd) &&
			tam_tui_actions_reload(actions, err, sizeof err) < 0)
		say(p, true, err);
	bool changed = false;
	bool shown = p->folders >= 0 && read_folders(p, &changed);
	if (changed)
		reload(p);
	if (shown && p->showing && !p->error) {
		struct ws_workshop *w = workshop(p);
		struct ws_design *d = current(p);
		/* Show the changed design without moving the row being read. */
		if (w && d && !strcmp(d->path, p->shown_path))
			show(p);
	}
	draw(p);
}

static int run(struct panel *p, tam_tty_t *tty, tam_tui_actions_t *actions,
	int keys_fd)
{
	unsigned char buf[512];
	while (p->running && !ended) {
		tam_tui_event_t ev;
		/* 50 ms is how a lone Escape is told from a key sequence. */
		int timeout = tam_tui_waiting(p->tui) ? 50 : -1;
		int n = tam_tty_read(tty, buf, sizeof buf, timeout);
		if (n == 0) {
			while (p->running && tam_tui_waiting(p->tui) &&
					tam_tui_timeout(p->tui, &ev) == 1)
				handle(p, &ev);
		} else if (n == TAM_TTY_EOF) {
			break;
		} else if (n == TAM_TTY_WOKEN) {
			woken(p, actions, keys_fd);
		} else if (n == TAM_TTY_RESIZED) {
			int rows, cols;
			(void)tam_tty_size(tty, &rows, &cols);
			(void)tam_tui_resize(p->tui, rows, cols);
			draw(p);
		} else if (n < 0) {
			if (errno != EINTR)
				return 1;
		} else {
			size_t off = 0;
			while (off < (size_t)n && p->running) {
				int took = tam_tui_feed(p->tui, buf + off,
					(size_t)n - off);
				if (took <= 0)
					break;
				off += (size_t)took;
				while (p->running && tam_tui_next(p->tui, &ev) == 1)
					handle(p, &ev);
			}
		}
	}
	return 0;
}

static void end(int signal)
{
	(void)signal;
	int saved = errno;
	ended = 1;
	if (eventfd_write(ended_fd, 1) < 0)
		errno = 0; /* the flag is set; the next event ends the panel */
	errno = saved;
}

/* Closing the terminal window must close the showcase too. */
static void watch_end(struct panel *p)
{
	struct epoll_event ev = { .events = EPOLLIN };
	ended_fd = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC);
	if (ended_fd < 0 || epoll_ctl(p->events, EPOLL_CTL_ADD, ended_fd, &ev) < 0)
		return;
	struct sigaction act = { .sa_handler = end };
	sigemptyset(&act.sa_mask);
	(void)sigaction(SIGHUP, &act, NULL);
	(void)sigaction(SIGTERM, &act, NULL);
}

/* One descriptor that is readable when the keys or a folder changed, or
 * the panel was told to end. */
static void open_events(struct panel *p, int keys_fd)
{
	p->events = epoll_create1(EPOLL_CLOEXEC);
	p->folders = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
	struct epoll_event ev = { .events = EPOLLIN };
	if (keys_fd >= 0)
		(void)epoll_ctl(p->events, EPOLL_CTL_ADD, keys_fd, &ev);
	if (p->folders >= 0)
		(void)epoll_ctl(p->events, EPOLL_CTL_ADD, p->folders, &ev);
	watch_end(p);
}

int ws_panel_run(struct ws_catalog *catalog, const char *id)
{
	static struct panel panel;
	struct panel *p = &panel;
	p->catalog = catalog;
	p->running = true;
	p->folders = p->events = p->shown_watch = -1;
	p->graphical = ws_showcase_available();
	only_possible(p);
	char err[512];
	if (!catalog->count) {
		fprintf(stderr, "tam-workshop: %s\n", catalog->problem ?
			catalog->problem : "there is no workshop to show here");
		return 1;
	}
	if (!ws_state_load(&p->state, err, sizeof err))
		say(p, true, err);
	if (p->graphical && !(p->ndisplays = ws_showcase_displays(p->displays,
			WS_MAX_DISPLAYS, err, sizeof err)))
		say(p, true, err);

	tam_tui_actions_t *actions = tam_tui_actions_new("tam-workshop");
	if (!actions || tam_tui_actions_add(actions, VIEW, keys, COUNT(keys)) < 0) {
		fprintf(stderr, "tam-workshop: %s\n", strerror(errno));
		return 1;
	}
	if (tam_tui_actions_load(actions, true, NULL, err, sizeof err) < 0)
		say(p, true, err);

	tam_tty_t tty;
	if (tam_tty_open(&tty, STDIN_FILENO, STDOUT_FILENO) == 0) {
		if (tty.interactive)
			(void)tam_tty_watch_resize(&tty);
		const tam_tui_options_t options = { .tty = &tty };
		p->tui = tam_tui_open(&options);
	}
	if (!p->tui) {
		fprintf(stderr, "tam-workshop: cannot open the terminal\n");
		return 1;
	}
	tam_tui_use(p->tui, actions, VIEW);
	(void)tam_tty_write(&tty, "\033]2;Workshop\033\\", 13);

	int keys_fd = tam_tui_keys_watch(actions);
	open_events(p, keys_fd);
	watch_all(p);
	tam_tty_watch_fd(&tty, p->events);

	open_tab(p, 0);
	if (id)
		select_ids(p, id, ws_state_get(&p->state, id, "shown"));
	if (catalog->problem)
		say(p, true, catalog->problem);
	draw(p);
	/* A text design would cover the panel before it has been read. */
	if (!p->error && workshop(p) && workshop(p)->graphical)
		show(p);
	else if (!p->error && workshop(p))
		say(p, false, TEXT_HINT);
	draw(p);
	int status = run(p, &tty, actions, keys_fd);

	tam_tty_watch_fd(&tty, -1);
	tam_tui_close(p->tui);
	leave_home(p);
	if (p->showing && !ws_showcase_run((const char *const[]){ "stop", NULL },
			err, sizeof err)) {
		fprintf(stderr, "tam-workshop: %s\n", err);
		status = 1;
	}
	if (keys_fd >= 0)
		close(keys_fd);
	if (p->folders >= 0)
		close(p->folders);
	if (p->events >= 0)
		close(p->events);
	for (size_t i = 0; i < p->ndisplays; i++)
		free(p->displays[i]);
	tam_tui_actions_free(actions);
	ws_state_free(&p->state);
	return status;
}
