/* SPDX-License-Identifier: GPL-3.0-or-later */
#include <stdlib.h>
#include "text.h"
#include <string.h>
#include <time.h>

/* ---- Drawing --------------------------------------------------------- */

static void add_hit(struct text *v, int row, int from, int cols, int kind,
	size_t index, const struct ws_item *item)
{
	if (v->nhits == HITS_MAX || cols <= 0)
		return;
	struct hit *h = &v->hits[v->nhits++];
	h->row = row;
	h->from = from;
	h->to = from + cols;
	h->kind = kind;
	h->index = index;
	h->item = item;
}

static void space_label(struct text *v, const struct ws_item *item, size_t i,
	char *out, size_t cap)
{
	const char *name = v->design->spaces[i].name;
	const struct space *s = &v->spaces[i];
	char number[24], program[64] = "";
	snprintf(number, sizeof number, "%zu", i + 1);
	if (item->programs && s->started && s->count)
		ws_pane_program(&s->panes[s->focus], program, sizeof program);
	snprintf(out, cap, " %s%s%s ", name ? name : number, *program ? " " : "",
		program);
}


/* Draw an item, or only measure it when area is NULL. Returns its width. */
static int draw_item(struct text *v, const struct ws_item *item,
	const tam_tui_rect_t *area, int col, int role)
{
	char text[512] = "";
	int used = 0;
	if (item->kind == WS_ITEM_WORKSPACES) {
		for (size_t i = 0; i < v->design->nspaces; i++) {
			space_label(v, item, i, text, sizeof text);
			int cols = tam_uni_str_width(text, strlen(text));
			if (area) {
				cols = tam_tui_put(v->tui, *area, 0, col + used, text,
					TAM_TUI_NUL, role + (i == v->space));
				add_hit(v, area->row, area->col + col + used, cols,
					HIT_SPACE, i, NULL);
			}
			used += cols;
		}
		return used;
	}
	struct ws_pane *p = focused(v);
	time_t now = time(NULL);
	struct tm local;
	switch (item->kind) {
	case WS_ITEM_MODE:
		snprintf(text, sizeof text, "%s", modes[v->mode]);
		break;
	case WS_ITEM_TITLE:
		if (p && p->used && !p->ended && *p->term.title)
			snprintf(text, sizeof text, "%s", p->term.title);
		else if (p)
			ws_pane_program(p, text, sizeof text);
		break;
	case WS_ITEM_CLOCK:
		v->clock = true;
		if (!localtime_r(&now, &local) ||
				!strftime(text, sizeof text, item->text, &local))
			*text = '\0';
		break;
	default:
		snprintf(text, sizeof text, "%s", item->text);
	}
	if (!area)
		return tam_uni_str_width(text, strlen(text));
	used = tam_tui_put(v->tui, *area, 0, col, text, TAM_TUI_NUL, role +
		(v->menu && v->menu == item));
	if (item->kind == WS_ITEM_MODE || item->kind == WS_ITEM_MENU)
		add_hit(v, area->row, area->col + col, used,
			item->kind == WS_ITEM_MODE ? HIT_MODE : HIT_MENU, 0, item);
	return used;
}

/* The items of a side, two blanks apart. */
static int draw_side(struct text *v, const struct ws_line *line, int side,
	const tam_tui_rect_t *area, int col, int role)
{
	int used = 0;
	for (size_t i = 0; i < line->count[side]; i++) {
		int cols = draw_item(v, &line->items[side][i], area, col + used,
			role);
		used += cols ? cols + 2 : 0;
	}
	return used ? used - 2 : 0;
}

static void draw_line(struct text *v, size_t index, int row, int cols)
{
	const struct ws_line *line = &v->design->lines[index];
	int role = LINE_ROLE(index, 0);
	tam_tui_rect_t area = { row, 0, 1, cols };
	tam_tui_fill(v->tui, area, role);
	int left = draw_side(v, line, WS_LEFT, &area, 0, role);
	int right = draw_side(v, line, WS_RIGHT, NULL, 0, role);
	int center = draw_side(v, line, WS_CENTER, NULL, 0, role);
	int end = cols - right;
	/* What does not fit is left out, the center first. */
	if (right && end >= left + (left ? 2 : 0))
		(void)draw_side(v, line, WS_RIGHT, &area, end, role);
	else
		end = cols;
	int from = (cols - center) / 2;
	if (center && from >= left + (left ? 2 : 0) &&
			from + center + (end < cols ? 2 : 0) <= end)
		(void)draw_side(v, line, WS_CENTER, &area, from, role);
}

static void draw_bottom(struct text *v, int row, int cols)
{
	tam_tui_rect_t area = { row, 0, 1, cols };
	int used = tam_tui_put(v->tui, area, 0, 0, BACK_HINT, TAM_TUI_NUL,
		TAM_TUI_ROLE_CURRENT);
	add_hit(v, row, 0, used, HIT_BACK, 0, NULL);
	char text[160] = "";
	if (*v->message) {
		(void)tam_tui_put(v->tui, area, 0, used + 1, v->message,
			TAM_TUI_NUL, v->error ? TAM_TUI_ROLE_ERROR :
			TAM_TUI_ROLE_TEXT);
		return;
	}
	if (v->design->nspaces > 1)
		snprintf(text, sizeof text, "Alt+1 to %zu  Workspace  ",
			v->design->nspaces);
	if (space(v)->count > 1)
		strcat(text, "Alt+Tab  Next pane");
	(void)tam_tui_put(v->tui, area, 0, used + 1, text, TAM_TUI_NUL,
		TAM_TUI_ROLE_DIM);
}

/* Give a pane its place; its program starts when it first has one. */
static void place(struct text *v, struct ws_pane *p, tam_tui_rect_t at)
{
	bool moved = memcmp(&at, &p->at, sizeof at) != 0;
	p->at = at;
	if (at.rows < 1 || at.cols < 1)
		return;
	p->repaint |= moved;
	if (!p->used) {
		text_start(v, p);
	} else if (at.cols != p->term.cols || at.rows != p->term.rows) {
		if (tam_vte_term_resize(&p->term, at.cols, at.rows) != 0)
			text_say(v, true, "Out of memory");
		tam_vte_pty_resize(&p->pty, at.cols, at.rows, 0, 0);
	}
}

static void draw_panes(struct text *v, tam_tui_rect_t area)
{
	struct space *s = space(v);
	const struct ws_space *from = &v->design->spaces[v->space];
	tam_tui_pane_t sizes[WS_MAX_PANES];
	tam_tui_rect_t at[WS_MAX_PANES] = { { 0 } };
	for (size_t i = 0; i < s->count; i++) {
		int size = i < from->count ? from->panes[i].size : 1;
		sizes[i] = (tam_tui_pane_t){ from->stacked ? 3 : 10, size,
			i == s->focus };
	}
	if (area.rows < 1 || area.cols < 1 || tam_tui_split(v->tui, area,
			from->stacked ? TAM_TUI_STACKED : TAM_TUI_SIDE_BY_SIDE, sizes,
			(int)s->count, at) < 0)
		return;
	for (size_t i = 0; i < s->count; i++) {
		struct ws_pane *p = &s->panes[i];
		place(v, p, at[i]);
		if (!visible(p) || !v->covered)
			continue;
		/* Behind a menu the panes are plain text, so that libtam-tui
		 * knows what the menu covers. */
		for (int y = 0; y < p->at.rows && y < p->term.rows; y++) {
			char text[4096];
			(void)ws_cells_text(&p->term, y, text, sizeof text);
			(void)tam_tui_put(v->tui, p->at, y, 0, text, TAM_TUI_NUL,
				TAM_TUI_ROLE_DIM);
		}
		p->repaint = true;
	}
}

static bool cursor_at(struct text *v, int *row, int *col)
{
	struct ws_pane *p = focused(v);
	if (!p || !visible(p) || p->ended || !p->term.cursor_visible ||
			p->term.view_offset)
		return false;
	*row = p->at.row + p->term.cy;
	*col = p->at.col + (p->term.cx < p->term.cols ? p->term.cx :
		p->term.cols - 1);
	return true;
}

static void paint_panes(struct text *v)
{
	char *buf = NULL;
	size_t len = 0;
	FILE *out = open_memstream(&buf, &len);
	if (!out)
		return;
	struct space *s = space(v);
	bool any = false;
	if (v->tty.sync_output)
		fputs("\033[?2026h", out);
	fputs("\033[?25l", out);
	for (size_t i = 0; i < s->count; i++) {
		struct ws_pane *p = &s->panes[i];
		if (!visible(p) || !(p->repaint || p->term.dirty ||
				p->term.full_dirty || p->term.cleared))
			continue;
		ws_cells_paint(out, &p->term, p->at.row, p->at.col, v->tty.colors,
			v->ascii, p->repaint);
		p->repaint = false;
		any = true;
	}
	int row, col;
	if (cursor_at(v, &row, &col))
		fprintf(out, "\033[%d;%dH\033[?25h", row + 1, col + 1);
	if (v->tty.sync_output)
		fputs("\033[?2026l", out);
	if (fclose(out) == 0 && any)
		(void)tam_tty_write(&v->tty, buf, len);
	free(buf);
}

void text_draw(struct text *v)
{
	tam_tui_rect_t all = tam_tui_screen(v->tui);
	v->covered = tam_tui_modal(v->tui) != TAM_TUI_MODAL_NONE;
	if (!v->covered)
		v->menu = NULL;
	v->nhits = 0;
	v->clock = false;
	tam_tui_frame_begin(v->tui);
	tam_tui_rect_t area = { 0, 0, all.rows - 1, all.cols };
	int tops = 0, bottoms = 0;
	for (size_t i = 0; i < v->design->nlines; i++)
		*(v->design->lines[i].bottom ? &bottoms : &tops) += 1;
	area.row = tops;
	area.rows -= tops + bottoms;
	/* Panes first: a program that starts here has a name for the lines. */
	draw_panes(v, area);
	int top = 0, bottom = area.row + area.rows;
	for (size_t i = 0; i < v->design->nlines; i++)
		draw_line(v, i, v->design->lines[i].bottom ? bottom++ : top++,
			all.cols);
	draw_bottom(v, all.rows - 1, all.cols);
	int row, col;
	if (!v->covered && cursor_at(v, &row, &col))
		tam_tui_cursor(v->tui, all, row, col);
	(void)tam_tui_frame_end(v->tui);
	if (tam_tui_too_small(v->tui)) {
		for (size_t i = 0; i < space(v)->count; i++)
			space(v)->panes[i].repaint = true;
	} else if (!v->covered) {
		paint_panes(v);
	}
}
