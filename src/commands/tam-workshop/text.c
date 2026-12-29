/* SPDX-License-Identifier: GPL-3.0-or-later */
/* The text showcase: a design from screen.json over the whole terminal, with
 * real programs in its panes. libtam-tui draws the lines, separators and
 * menus and leaves the panes blank; the programs' screens are written into
 * that space after each frame. The bottom row is not part of the design. */
#include "pane.h"

#include <errno.h>
#include <poll.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/eventfd.h>
#include <sys/inotify.h>
#include <time.h>
#include <unistd.h>

#include "text.h"
static volatile sig_atomic_t ended;
static int ended_fd = -1;

void text_say(struct text *v, bool error, const char *text)
{
	(void)snprintf(v->message, sizeof v->message, "%.255s", text);
	v->error = error;
}

/* ---- Programs -------------------------------------------------------- */

void text_start(struct text *v, struct ws_pane *p)
{
	char err[sizeof v->message];
	if (!ws_pane_start(p, err, sizeof err))
		text_say(v, true, err);
}

static bool utf8(void)
{
	static const char *const names[] = { "LC_ALL", "LC_CTYPE", "LANG" };
	for (size_t i = 0; i < COUNT(names); i++) {
		const char *value = getenv(names[i]);
		if (value && *value)
			return strcasestr(value, "utf-8") || strcasestr(value, "utf8");
	}
	return false;
}

static void show_space(struct text *v, size_t index)
{
	bool first = !v->spaces[index].panes[0].used;
	struct space *s = &v->spaces[index];
	const struct ws_space *from = &v->design->spaces[index];
	v->space = index;
	v->held = NULL;
	if (!s->started) {
		s->started = true;
		s->count = from->count ? from->count : 1;
		for (size_t i = 0; i < from->count; i++)
			s->panes[i].run = from->panes[i].run.words[0] ?
				&from->panes[i].run : NULL;
	}
	for (size_t i = 0; i < s->count; i++)
		s->panes[i].repaint = true;
	if (first)
		text_draw(v); /* starts the programs, for the keys that follow */
}

/* A menu's program goes to the first workspace that nothing uses. */
static void open_program(struct text *v, const struct ws_run *run)
{
	for (size_t i = 0; i < v->design->nspaces; i++) {
		struct space *s = &v->spaces[i];
		if (s->started || v->design->spaces[i].count)
			continue;
		s->started = true;
		s->count = 1;
		s->panes[0].run = run;
		show_space(v, i);
		return;
	}
	text_say(v, true, "Every workspace is in use");
}

/* Programs on any pane that follow the bare pointer need it reported. */
static void follow_pointer(struct text *v)
{
	bool any = false;
	for (size_t i = 0; i < space(v)->count; i++)
		any |= visible(&space(v)->panes[i]) &&
			space(v)->panes[i].term.mouse_mode == TAM_VTE_MOUSE_ANY;
	if (any != v->tty.mouse_motion)
		(void)tam_tty_mouse_motion(&v->tty, any);
}

/* ---- Input ----------------------------------------------------------- */

static void open_menu(struct text *v, const struct ws_item *item)
{
	tam_tui_actions_free(v->actions);
	v->actions = tam_tui_actions_new("tam-workshop-text");
	for (size_t i = 0; i < item->nentries; i++) {
		snprintf(v->ids[i], sizeof v->ids[i], "%zu", i);
		v->entries[i] = (tam_tui_action_t){ .id = v->ids[i],
			.title = item->entries[i].label, .flags = TAM_TUI_MENU };
	}
	char err[256];
	if (!v->actions || tam_tui_actions_add(v->actions, "menu", v->entries,
			item->nentries) < 0 || tam_tui_actions_load(v->actions, false,
			NULL, err, sizeof err) < 0) {
		text_say(v, true, "Cannot open the menu");
		return;
	}
	tam_tui_use(v->tui, v->actions, "menu");
	tam_tui_menu_title(v->tui, item->text);
	if (tam_tui_menu(v->tui, false) == 0)
		v->menu = item;
}

static void menu_event(struct text *v, const tam_tui_event_t *ev)
{
	if (ev->type != TAM_TUI_EVENT_ACTION || !v->menu)
		return;
	size_t index = strtoul(ev->action, NULL, 10);
	if (index >= v->menu->nentries)
		return;
	const struct ws_entry *entry = &v->menu->entries[index];
	if (entry->say)
		text_say(v, false, entry->say);
	else
		open_program(v, &entry->run);
}

static void restart(struct text *v, struct ws_pane *p)
{
	tam_vte_term_free(&p->term);
	tam_vte_pty_close(&p->pty);
	text_start(v, p);
}

static void pointer(struct text *v, const tam_key_event_t *key)
{
	int row = key->row - 1, col = key->col - 1;
	bool press = !key->release && !key->motion;
	bool wheel = key->button >= TAM_MOUSE_WHEEL_UP;
	for (size_t i = 0; press && !wheel && !v->held && i < v->nhits; i++) {
		const struct hit *h = &v->hits[i];
		if (row != h->row || col < h->from || col >= h->to)
			continue;
		if (h->kind == HIT_BACK)
			v->outcome = BACK;
		else if (h->kind == HIT_SPACE)
			show_space(v, h->index);
		else if (h->kind == HIT_MODE)
			v->mode = (v->mode + 1) % COUNT(modes);
		else
			open_menu(v, h->item);
		return;
	}
	struct space *s = space(v);
	struct ws_pane *p = v->held;
	for (size_t i = 0; !p && i < s->count; i++) {
		struct ws_pane *at = &s->panes[i];
		if (!visible(at) || row < at->at.row || col < at->at.col ||
				row >= at->at.row + at->at.rows ||
				col >= at->at.col + at->at.cols)
			continue;
		p = at;
		if (press && !wheel)
			s->focus = i;
	}
	if (!p)
		return;
	if (press && !wheel)
		v->held = p;
	if (key->release)
		v->held = NULL;
	if (p->ended)
		return;
	if (wheel && p->term.mouse_mode == TAM_VTE_MOUSE_NONE) {
		if (key->button <= TAM_MOUSE_WHEEL_DOWN)
			tam_vte_term_scroll_view(&p->term,
				key->button == TAM_MOUSE_WHEEL_UP ? 3 : -3);
		return;
	}
	/* A drag that leaves the pane stays at its edge. */
	row -= p->at.row;
	col -= p->at.col;
	row = row < 0 ? 0 : row >= p->term.rows ? p->term.rows - 1 : row;
	col = col < 0 ? 0 : col >= p->term.cols ? p->term.cols - 1 : col;
	char out[WS_KEY_MAX];
	ws_pane_send(p, out, ws_mouse_encode(&p->term, key, col, row, out));
}

static void paste(struct ws_pane *p, const tam_key_event_t *key)
{
	if (key->type != TAM_KEY_PASTE) {
		if (p->term.bracketed_paste)
			ws_pane_send(p, key->type == TAM_KEY_PASTE_BEGIN ? "\033[200~" :
				"\033[201~", 6);
		return;
	}
	for (size_t i = 0; i < key->len; i++)
		ws_pane_send(p, key->text[i] == '\n' && !p->term.bracketed_paste ? "\r" :
			key->text + i, 1);
}

static bool same_key(const tam_key_event_t *a, const tam_key_event_t *b)
{
	return a->type == b->type && a->mods == b->mods &&
		(a->type != TAM_KEY_CHAR || a->codepoint == b->codepoint);
}

/* The keys of the design. True when it was one of them. */
static bool own_key(struct text *v, const tam_key_event_t *key)
{
	if (key->type == TAM_KEY_CHAR && key->mods == TAM_MOD_ALT &&
			key->codepoint >= '1' &&
			key->codepoint < '1' + v->design->nspaces) {
		show_space(v, key->codepoint - '1');
		return true;
	}
	if (key->type == TAM_KEY_TAB && key->mods == TAM_MOD_ALT) {
		struct space *s = space(v);
		s->focus = (s->focus + 1) % s->count;
		return true;
	}
	for (size_t i = 0; i < v->design->nlines; i++)
		for (int side = 0; side < WS_SIDES; side++)
			for (size_t j = 0; j < v->design->lines[i].count[side]; j++) {
				const struct ws_item *item =
					&v->design->lines[i].items[side][j];
				tam_key_event_t opens;
				if (item->kind != WS_ITEM_MENU || !item->key ||
						!tam_key_name_parse(item->key, &opens) ||
						!same_key(&opens, key))
					continue;
				open_menu(v, item);
				return true;
			}
	return false;
}

static void handle_key(struct text *v, const tam_key_event_t *key)
{
	if (key->type == TAM_KEY_MOUSE) {
		pointer(v, key);
		return;
	}
	if (*v->message)
		text_say(v, false, "");
	if (own_key(v, key))
		return;
	struct ws_pane *p = focused(v);
	if (!p || !p->used)
		return;
	if (p->ended) {
		if (key->type == TAM_KEY_ENTER)
			restart(v, p);
		return;
	}
	if (key->type == TAM_KEY_PASTE_BEGIN || key->type == TAM_KEY_PASTE ||
			key->type == TAM_KEY_PASTE_END) {
		paste(p, key);
		return;
	}
	/* As in tam-balm, PgUp and PgDn look back unless the program has the
	 * whole screen or the mouse. */
	if ((key->type == TAM_KEY_PAGE_UP || key->type == TAM_KEY_PAGE_DOWN) &&
			!key->mods && !p->term.alt_screen &&
			p->term.mouse_mode == TAM_VTE_MOUSE_NONE) {
		int page = p->term.rows > 1 ? p->term.rows - 1 : 1;
		tam_vte_term_scroll_view(&p->term,
			key->type == TAM_KEY_PAGE_UP ? page : -page);
		return;
	}
	tam_vte_term_reset_view(&p->term);
	char out[WS_KEY_MAX];
	ws_pane_send(p, out, ws_key_encode(&p->term, key, v->raw, v->nraw, out));
}

/* An event from our own reading of the keys. While a menu is open it has
 * the keys, but the way back always works. */
static void take_key(struct text *v, const tam_key_event_t *key)
{
	if (key->type == BACK_KEY && !key->mods)
		v->outcome = BACK;
	else if (!v->covered)
		handle_key(v, key);
	v->nraw = 0;
}

static void take_menu_events(struct text *v)
{
	tam_tui_event_t ev;
	while (tam_tui_next(v->tui, &ev) == 1)
		menu_event(v, &ev);
}

/* One byte at a time, so that a key can open or close a menu and the bytes
 * after it go to the right place. */
static void take_input(struct text *v, const char *data, size_t len)
{
	for (size_t i = 0; i < len && v->outcome == RUNNING; i++) {
		v->covered = tam_tui_modal(v->tui) != TAM_TUI_MODAL_NONE;
		if (v->covered) {
			(void)tam_tui_feed(v->tui, data + i, 1);
			take_menu_events(v);
		}
		if (v->nraw < sizeof v->raw)
			v->raw[v->nraw++] = data[i];
		tam_key_event_t key;
		(void)tam_key_feed(&v->keys, data + i, 1);
		while (v->outcome == RUNNING && tam_key_next(&v->keys, &key) == 1)
			take_key(v, &key);
		if (!tam_key_pending(&v->keys))
			v->nraw = 0;
	}
}

/* A lone Escape, once nothing has followed it. */
static void take_timeout(struct text *v)
{
	v->covered = tam_tui_modal(v->tui) != TAM_TUI_MODAL_NONE;
	tam_tui_event_t ev;
	while (tam_tui_waiting(v->tui) && tam_tui_timeout(v->tui, &ev) == 1)
		menu_event(v, &ev);
	tam_key_event_t key;
	while (v->outcome == RUNNING && tam_key_timeout(&v->keys, &key) == 1)
		take_key(v, &key);
}

/* ---- The loop -------------------------------------------------------- */

static void folder_changed(struct text *v)
{
	_Alignas(struct inotify_event) char buf[4096];
	bool changed = false;
	ssize_t n;
	while ((n = read(v->folder_fd, buf, sizeof buf)) > 0)
		for (char *at = buf; at < buf + n;) {
			const struct inotify_event *e = (const void *)at;
			changed |= e->len && !strcmp(e->name, "screen.json");
			at += sizeof *e + e->len;
		}
	if (!changed)
		return;
	char err[512];
	struct ws_screen *next = ws_screen_load(v->folder, err, sizeof err);
	if (next)
		v->outcome = CHANGED;
	else
		text_say(v, true, err);
	ws_screen_free(next);
}

static void loop(struct text *v, int resized_fd)
{
	enum { TTY, RESIZED, ENDED, FOLDER, FIXED };
	struct pollfd fds[FIXED + 2 * WS_MAX_SPACES * WS_MAX_PANES];
	struct ws_pane *owners[COUNT(fds)];
	text_draw(v);
	while (v->outcome == RUNNING && !ended) {
		size_t count = FIXED;
		fds[TTY] = (struct pollfd){ STDIN_FILENO, POLLIN, 0 };
		fds[RESIZED] = (struct pollfd){ resized_fd, POLLIN, 0 };
		fds[ENDED] = (struct pollfd){ ended_fd, POLLIN, 0 };
		fds[FOLDER] = (struct pollfd){ v->folder_fd, POLLIN, 0 };
		for (size_t i = 0; i < WS_MAX_SPACES; i++)
			for (size_t j = 0; j < v->spaces[i].count; j++) {
				struct ws_pane *p = &v->spaces[i].panes[j];
				if (!p->used || p->ended)
					continue;
				owners[count] = owners[count + 1] = p;
				fds[count++] = (struct pollfd){ p->pty.master,
					(short)(POLLIN | (p->pty.out_len ? POLLOUT : 0)), 0 };
				fds[count++] = (struct pollfd){ p->ended_fd, POLLIN, 0 };
			}
		int timeout = -1;
		if (tam_key_pending(&v->keys) || tam_tui_waiting(v->tui))
			timeout = 50; /* how a lone Escape is told from a key */
		else if (v->clock)
			timeout = (int)(60 - time(NULL) % 60) * 1000;
		int ready = poll(fds, (nfds_t)count, timeout);
		if (ready < 0 && errno != EINTR)
			break;
		if (ready < 0)
			continue;
		if (ready == 0 && timeout == 50)
			take_timeout(v);
		if (fds[RESIZED].revents && tam_tty_resized(&v->tty)) {
			(void)tam_tui_resize(v->tui, v->tty.rows, v->tty.cols);
			for (size_t i = 0; i < space(v)->count; i++)
				space(v)->panes[i].repaint = true;
		}
		if (fds[FOLDER].revents)
			folder_changed(v);
		for (size_t i = FIXED; i < count; i += 2) {
			struct ws_pane *p = owners[i];
			if (fds[i].revents & (POLLIN | POLLHUP | POLLERR))
				ws_pane_read(p);
			if (fds[i + 1].revents)
				ws_pane_ended(p);
		}
		if (fds[TTY].revents) {
			char buf[4096];
			ssize_t n = read(STDIN_FILENO, buf, sizeof buf);
			if (n > 0)
				take_input(v, buf, (size_t)n);
			else if (n == 0 || (errno != EINTR && errno != EAGAIN))
				break; /* the terminal is gone */
		}
		/* Now, and again when there is room, for what is still queued. */
		for (size_t i = 0; i < WS_MAX_SPACES; i++)
			for (size_t j = 0; j < v->spaces[i].count; j++)
				if (v->spaces[i].panes[j].pty.master >= 0 &&
						v->spaces[i].panes[j].used)
					(void)tam_vte_pty_flush(&v->spaces[i].panes[j].pty);
		if (v->outcome == RUNNING) {
			text_draw(v);
			follow_pointer(v);
		}
	}
}

static void set_styles(struct text *v)
{
	for (size_t i = 0; i < v->design->nlines; i++) {
		const struct ws_line *line = &v->design->lines[i];
		for (int set = TAM_TUI_COLORS_256; set <= TAM_TUI_COLORS_NONE; set++)
			for (int strong = 0; strong < 2; strong++) {
				/* Without colors, a line that has some is reversed. */
				bool marked = set == TAM_TUI_COLORS_NONE && line->bg >= 0;
				tam_tui_style_t style = {
					.fg = (int16_t)line->fg, .bg = (int16_t)line->bg,
					.attrs = marked != (strong != 0) ? TAM_TUI_REVERSE : 0
				};
				(void)tam_tui_style(v->tui, (tam_tui_colors_t)set,
					LINE_ROLE(i, strong), style);
			}
	}
}

static void on_signal(int sig)
{
	(void)sig;
	int saved = errno;
	ended = 1;
	if (eventfd_write(ended_fd, 1) < 0)
		errno = 0; /* the flag is set */
	errno = saved;
}

/* One run of the design, until F12 or a change to it. */
static enum outcome show(struct ws_screen *design, const char *folder,
	char *err, size_t cap)
{
	struct text *v = calloc(1, sizeof *v);
	if (!v) {
		snprintf(err, cap, "out of memory");
		return RUNNING;
	}
	v->design = design;
	v->folder = folder;
	v->ascii = !utf8();
	tam_key_init(&v->keys);
	for (size_t i = 0; i < WS_MAX_SPACES; i++)
		for (size_t j = 0; j < WS_MAX_PANES; j++)
			v->spaces[i].panes[j].pty.master = -1;
	v->folder_fd = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
	if (v->folder_fd >= 0)
		(void)inotify_add_watch(v->folder_fd, folder,
			IN_CLOSE_WRITE | IN_MOVED_TO);
	if (tam_tty_open(&v->tty, STDIN_FILENO, STDOUT_FILENO) == 0 &&
			v->tty.interactive) {
		int resized_fd = tam_tty_watch_resize(&v->tty);
		const tam_tui_options_t options = { .tty = &v->tty };
		v->tui = tam_tui_open(&options);
		if (v->tui) {
			set_styles(v);
			show_space(v, 0);
			loop(v, resized_fd);
		}
	}
	if (!v->tui)
		snprintf(err, cap, "a text design needs a terminal");
	/* The programs first: until then their last words go nowhere. */
	struct ws_pane *panes[WS_MAX_SPACES * WS_MAX_PANES];
	size_t count = 0;
	for (size_t i = 0; i < WS_MAX_SPACES; i++)
		for (size_t j = 0; j < v->spaces[i].count; j++)
			if (v->spaces[i].panes[j].used)
				panes[count++] = &v->spaces[i].panes[j];
	ws_panes_end(panes, count);
	tam_tui_close(v->tui);
	tam_tui_actions_free(v->actions);
	if (v->folder_fd >= 0)
		close(v->folder_fd);
	enum outcome outcome = v->tui && v->outcome == RUNNING ? BACK :
		v->outcome;
	free(v);
	return outcome;
}

int ws_text_show(const char *path, const char *home, char *err, size_t cap)
{
	char *folder = realpath(path, NULL);
	if (!folder) {
		snprintf(err, cap, "%s: %s", path, strerror(errno));
		return 1;
	}
	struct ws_screen *design = ws_screen_load(folder, err, cap);
	char *own = design && !home ? ws_sandbox_create(err, cap) : NULL;
	enum outcome outcome = RUNNING;
	if (design && (home || own)) {
		ws_sandbox_enter(home ? home : own);
		ended_fd = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC);
		struct sigaction act = { .sa_handler = on_signal };
		sigemptyset(&act.sa_mask);
		(void)sigaction(SIGHUP, &act, NULL);
		(void)sigaction(SIGTERM, &act, NULL);
		(void)sigaction(SIGINT, &act, NULL);
		while (design && (outcome = show(design, folder, err, cap)) ==
				CHANGED && !ended) {
			ws_screen_free(design);
			design = ws_screen_load(folder, err, cap);
		}
	}
	ws_screen_free(design);
	if (own)
		ws_sandbox_remove(own);
	free(own);
	free(folder);
	return outcome == BACK ? 0 : 1;
}
