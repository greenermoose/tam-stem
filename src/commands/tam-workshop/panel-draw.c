/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "panel.h"
#include <stdio.h>
#include <string.h>
#include <tam_uni.h>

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
		{ { 8, 1, 1 }, .right = false }, { { 7, 0, 0 }, .right = true }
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
		{ { 13, 0, 2 }, .right = false }, { { 9, 0, 1 }, .right = false },
		{ { 6, 1, 0 }, .right = false }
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

void panel_draw(struct panel *p)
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
