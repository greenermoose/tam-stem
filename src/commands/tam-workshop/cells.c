/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Draw a program's screen, held by libtam-vte, on the terminal outside. */
#include "workshop.h"

#include <string.h>

#include <tam_uni.h>
#include <tam_vte_term.h>

/* The palette entry closest to a color, from the first `from` to `to`. The
 * colors of the first 16 belong to the terminal, so they are a guess. */
static int nearest(uint32_t rgb, int from, int to)
{
	static struct tam_vte_palette pal;
	static bool ready;
	if (!ready)
		tam_vte_palette_default(&pal);
	ready = true;
	int best = from;
	long least = -1;
	for (int i = from; i < to; i++) {
		long sum = 0;
		for (int shift = 0; shift < 24; shift += 8) {
			long d = (long)(rgb >> shift & 255) -
				(long)(pal.index[i] >> shift & 255);
			sum += d * d;
		}
		if (least < 0 || sum < least) {
			least = sum;
			best = i;
		}
	}
	return best;
}

static uint32_t rgb_of(uint32_t color)
{
	struct tam_vte_palette pal;
	tam_vte_palette_default(&pal);
	return tam_vte_color_resolve(&pal, color, true) & 0xffffff;
}

static void put_color(FILE *out, uint32_t color, bool fg, int colors)
{
	if (color == TAM_VTE_COLOR_DEFAULT || !colors)
		return;
	uint32_t value = color & 0xffffff;
	bool direct = color >> 24 == 2;
	int base = fg ? 30 : 40;
	if (direct && colors > 256) {
		fprintf(out, ";%d;2;%u;%u;%u", base + 8, value >> 16,
			value >> 8 & 255, value & 255);
		return;
	}
	int n = direct ? 16 : (int)(value & 255);
	if (colors < 256 && n > 15)
		n = nearest(direct ? value : rgb_of(color), 0, 16);
	else if (direct)
		n = nearest(value, 16, 256);
	if (n < 8)
		fprintf(out, ";%d", base + n);
	else if (n < 16)
		fprintf(out, ";%d", base + 60 + n - 8);
	else
		fprintf(out, ";%d;5;%d", base + 8, n);
}

static void put_style(FILE *out, const struct tam_vte_cell *c, int colors)
{
	static const struct { unsigned attr; const char *code; } codes[] = {
		{ TAM_VTE_ATTR_BOLD, ";1" }, { TAM_VTE_ATTR_DIM, ";2" },
		{ TAM_VTE_ATTR_ITALIC, ";3" }, { TAM_VTE_ATTR_UNDERLINE, ";4" },
		{ TAM_VTE_ATTR_BLINK, ";5" }, { TAM_VTE_ATTR_INVERSE, ";7" },
		{ TAM_VTE_ATTR_STRIKE, ";9" }
	};
	fputs("\033[0", out);
	for (size_t i = 0; i < sizeof codes / sizeof codes[0]; i++)
		if (c->attrs & codes[i].attr)
			fputs(codes[i].code, out);
	put_color(out, c->fg, true, colors);
	put_color(out, c->bg, false, colors);
	fputc('m', out);
}

static size_t cluster(const struct tam_vte_term *t,
	const struct tam_vte_cell *c, bool ascii, char *out, size_t cap)
{
	if (!c->cp || c->cp < ' ' || c->attrs & TAM_VTE_ATTR_HIDDEN ||
			(ascii && c->cp > '~')) {
		*out = ascii && c->cp > '~' ? '?' : ' ';
		return 1;
	}
	size_t len = tam_utf8_encode(c->cp, out);
	const uint32_t *more;
	size_t count = ascii ? 0 : tam_vte_cell_comb(t, c, &more);
	for (size_t i = 0; i < count && len + 4 <= cap; i++)
		len += tam_utf8_encode(more[i], out + len);
	return len;
}

static void paint_row(FILE *out, const struct tam_vte_term *t, int y, int row,
	int col, int colors, bool ascii)
{
	static const struct tam_vte_cell blank = { .cp = ' ' };
	int cols;
	const struct tam_vte_cell *cells = tam_vte_term_view_row(t, y, &cols);
	const struct tam_vte_cell *style = NULL;
	bool placed = false;
	for (int x = 0; x < t->cols; x++) {
		const struct tam_vte_cell *c = cells && x < cols ? &cells[x] :
			&blank;
		if (c->cp == TAM_VTE_CELL_WIDE_TAIL)
			continue;
		bool wide = x + 1 < t->cols && x + 1 < cols && cells &&
			cells[x + 1].cp == TAM_VTE_CELL_WIDE_TAIL;
		if (!placed)
			fprintf(out, "\033[%d;%dH", row + 1, col + x + 1);
		if (!style || style->fg != c->fg || style->bg != c->bg ||
				style->attrs != c->attrs)
			put_style(out, c, colors);
		style = c;
		char text[TAM_VTE_CLUSTER_MAX * 4 + 4];
		size_t len = cluster(t, c, ascii, text, sizeof text);
		fwrite(text, 1, len, out);
		if (wide && ascii)
			fputc(' ', out);
		/* Terminals disagree about some widths, so after anything but
		 * ASCII the next cell is placed. */
		placed = len == 1;
	}
}

void ws_cells_paint(FILE *out, struct tam_vte_term *t, int row, int col,
	int colors, bool ascii, bool all)
{
	all |= t->full_dirty || t->cleared || (t->dirty && t->view_offset > 0);
	for (int y = 0; y < t->rows; y++) {
		if (all || t->dirty_rows[y])
			paint_row(out, t, y, row + y, col, colors, ascii);
		t->dirty_rows[y] = false;
	}
	t->full_dirty = t->cleared = t->dirty = false;
	fputs("\033[0m", out);
}

size_t ws_cells_text(const struct tam_vte_term *t, int y, char *out,
	size_t cap)
{
	int cols;
	const struct tam_vte_cell *cells = tam_vte_term_view_row(t, y, &cols);
	size_t len = 0;
	for (int x = 0; cells && x < cols && x < t->cols; x++) {
		char text[TAM_VTE_CLUSTER_MAX * 4 + 4];
		if (cells[x].cp == TAM_VTE_CELL_WIDE_TAIL)
			continue;
		size_t n = cluster(t, &cells[x], false, text, sizeof text);
		if (len + n >= cap)
			break;
		memcpy(out + len, text, n);
		len += n;
	}
	out[len] = '\0';
	return len;
}
