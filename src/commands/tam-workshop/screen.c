/* SPDX-License-Identifier: GPL-3.0-or-later */
/* A text design: its lines, workspaces and panes, from screen.json. */
#include "workshop.h"

#include <stdarg.h>
#include <stdlib.h>
#include <string.h>

#define FILE_LIMIT (256 * 1024)

struct reader {
	char *err;
	size_t cap;
};

static bool bad(struct reader *r, const char *format, ...)
{
	va_list args;
	int n = snprintf(r->err, r->cap, "screen.json: ");
	va_start(args, format);
	if (n > 0 && (size_t)n < r->cap)
		vsnprintf(r->err + n, r->cap - (size_t)n, format, args);
	va_end(args);
	return false;
}

/* Every name in the object is one of the words, so that a slip is told. */
static bool known(struct reader *r, const tam_jtree *object, const char *where,
	const char *words)
{
	if (!tam_jtree_is_type(object, TAM_JTREE_OBJECT))
		return bad(r, "%s must be an object", where);
	const char *key;
	tam_jtree *value;
	for (size_t i = 0; tam_jtree_member_at(object, i, &key, &value); i++) {
		size_t len = strlen(key);
		const char *at = len ? words : NULL;
		while (at && (at = strstr(at, key)) && !((at == words || at[-1] == ' ') &&
				(at[len] == ' ' || !at[len])))
			at++;
		if (!at)
			return bad(r, "%s does not take \"%s\", only: %s", where, key,
				words);
	}
	return true;
}

/* An optional list. False when there is something else. */
static bool list(struct reader *r, const tam_jtree *object, const char *key,
	size_t max, tam_jtree **out, size_t *count)
{
	*out = tam_jtree_object_get(object, key);
	*count = 0;
	if (!*out)
		return true;
	if (!tam_jtree_is_type(*out, TAM_JTREE_ARRAY))
		return bad(r, "%s must be a list", key);
	*count = tam_jtree_array_length(*out);
	return *count <= max || bad(r, "%s holds at most %zu", key, max);
}

static bool read_run(struct reader *r, const tam_jtree *object,
	struct ws_run *run)
{
	tam_jtree *words;
	size_t count;
	if (!list(r, object, "run", WS_MAX_ARGS, &words, &count))
		return false;
	for (size_t i = 0; i < count; i++) {
		run->words[i] = tam_jtree_get_string(
			tam_jtree_array_get_idx(words, i));
		if (!run->words[i] || (!i && !*run->words[i]))
			return bad(r, "run must be a list of words");
	}
	return true;
}

static bool read_entries(struct reader *r, const tam_jtree *object,
	struct ws_item *item)
{
	tam_jtree *entries;
	if (!list(r, object, "entries", WS_MAX_ENTRIES, &entries,
			&item->nentries))
		return false;
	if (!item->nentries)
		return bad(r, "the menu \"%s\" needs entries", item->text);
	for (size_t i = 0; i < item->nentries; i++) {
		tam_jtree *from = tam_jtree_array_get_idx(entries, i);
		struct ws_entry *entry = &item->entries[i];
		if (!known(r, from, "a menu entry", "label run say") ||
				!read_run(r, from, &entry->run))
			return false;
		entry->label = tam_jtree_str(from, "label", "");
		entry->say = tam_jtree_str(from, "say", NULL);
		if (!*entry->label || !entry->say == !entry->run.words[0])
			return bad(r, "a menu entry needs a label, and run or say");
	}
	return true;
}

static bool read_item(struct reader *r, const tam_jtree *from,
	struct ws_item *item)
{
	static const struct { const char *name, *takes; } kinds[] = {
		[WS_ITEM_TEXT] = { "text", "item text" },
		[WS_ITEM_WORKSPACES] = { "workspaces", "item show" },
		[WS_ITEM_MODE] = { "mode", "item" },
		[WS_ITEM_TITLE] = { "title", "item" },
		[WS_ITEM_CLOCK] = { "clock", "item format" },
		[WS_ITEM_MENU] = { "menu", "item label key entries" },
	};
	/* "clock" alone is the same as {"item": "clock"}. */
	bool alone = tam_jtree_is_type(from, TAM_JTREE_STRING);
	const char *name = alone ? tam_jtree_get_string(from) :
		tam_jtree_str(from, "item", "");
	size_t kind = 0;
	while (kind < sizeof kinds / sizeof kinds[0] &&
			strcmp(kinds[kind].name, name))
		kind++;
	if (kind == sizeof kinds / sizeof kinds[0])
		return bad(r, "there is no item \"%s\"; use text, workspaces, mode, "
			"title, clock or menu", name);
	item->kind = (enum ws_item_kind)kind;
	const tam_jtree *object = alone ? NULL : from;
	if (object && !known(r, object, name, kinds[kind].takes))
		return false;
	item->text = tam_jtree_str(object, kind == WS_ITEM_CLOCK ? "format" :
		kind == WS_ITEM_MENU ? "label" : "text",
		kind == WS_ITEM_CLOCK ? "%H:%M" : "");
	if ((kind == WS_ITEM_TEXT || kind == WS_ITEM_MENU) && !*item->text)
		return bad(r, "a %s item needs %s", name,
			kind == WS_ITEM_TEXT ? "text" : "a label");
	const char *show = tam_jtree_str(object, "show", "numbers");
	item->programs = !strcmp(show, "programs");
	if (!item->programs && strcmp(show, "numbers"))
		return bad(r, "show must be \"numbers\" or \"programs\"");
	item->key = tam_jtree_str(object, "key", NULL);
	tam_key_event_t key;
	if (item->key && !tam_key_name_parse(item->key, &key))
		return bad(r, "\"%s\" is not the name of a key", item->key);
	return kind != WS_ITEM_MENU || read_entries(r, object, item);
}

static bool read_color(struct reader *r, const tam_jtree *from,
	const char *key, int *out)
{
	double value = tam_jtree_num(from, key, -1);
	*out = (int)value;
	return (value >= -1 && value <= 255) ||
		bad(r, "%s must be a palette number, 0 to 255", key);
}

static bool read_line(struct reader *r, const tam_jtree *from,
	struct ws_line *line)
{
	static const char *const sides[WS_SIDES] = { "left", "center", "right" };
	if (!known(r, from, "a line", "at fg bg left center right") ||
			!read_color(r, from, "fg", &line->fg) ||
			!read_color(r, from, "bg", &line->bg))
		return false;
	const char *at = tam_jtree_str(from, "at", "top");
	line->bottom = !strcmp(at, "bottom");
	if (!line->bottom && strcmp(at, "top"))
		return bad(r, "at must be \"top\" or \"bottom\"");
	for (int side = 0; side < WS_SIDES; side++) {
		tam_jtree *items;
		if (!list(r, from, sides[side], WS_MAX_ITEMS, &items,
				&line->count[side]))
			return false;
		for (size_t i = 0; i < line->count[side]; i++)
			if (!read_item(r, tam_jtree_array_get_idx(items, i),
					&line->items[side][i]))
				return false;
	}
	return true;
}

static bool read_space(struct reader *r, const tam_jtree *from,
	struct ws_space *space)
{
	tam_jtree *panes;
	if (!known(r, from, "a workspace", "name split panes") ||
			!list(r, from, "panes", WS_MAX_PANES, &panes, &space->count))
		return false;
	space->name = tam_jtree_str(from, "name", NULL);
	const char *split = tam_jtree_str(from, "split", "side-by-side");
	space->stacked = !strcmp(split, "stacked");
	if (!space->stacked && strcmp(split, "side-by-side"))
		return bad(r, "split must be \"side-by-side\" or \"stacked\"");
	for (size_t i = 0; i < space->count; i++) {
		tam_jtree *pane = tam_jtree_array_get_idx(panes, i);
		if (!known(r, pane, "a pane", "run size") ||
				!read_run(r, pane, &space->panes[i].run))
			return false;
		double size = tam_jtree_num(pane, "size", 1);
		if (size < 1 || size > 100)
			return bad(r, "size must be 1 to 100");
		space->panes[i].size = (int)size;
	}
	return true;
}

static bool read_screen(struct reader *r, struct ws_screen *s)
{
	tam_jtree *lines, *spaces;
	if (!known(r, s->doc, "a design", "lines workspaces") ||
			!list(r, s->doc, "lines", WS_MAX_LINES, &lines, &s->nlines) ||
			!list(r, s->doc, "workspaces", WS_MAX_SPACES, &spaces,
				&s->nspaces))
		return false;
	if (!s->nspaces)
		return bad(r, "at least one workspace is needed");
	for (size_t i = 0; i < s->nlines; i++)
		if (!read_line(r, tam_jtree_array_get_idx(lines, i), &s->lines[i]))
			return false;
	for (size_t i = 0; i < s->nspaces; i++)
		if (!read_space(r, tam_jtree_array_get_idx(spaces, i),
				&s->spaces[i]))
			return false;
	return true;
}

struct ws_screen *ws_screen_load(const char *design, char *err, size_t cap)
{
	struct reader r = { err, cap };
	size_t size = strlen(design) + sizeof "/screen.json";
	char *path = malloc(size);
	struct ws_screen *s = calloc(1, sizeof *s);
	bool ok = path && s;
	if (!ok) {
		snprintf(err, cap, "out of memory");
	} else {
		snprintf(path, size, "%s/screen.json", design);
		s->doc = tam_jtree_read_file(path, FILE_LIMIT, TAM_JTREE_OBJECT,
			NULL);
		ok = s->doc ? read_screen(&r, s) :
			bad(&r, "missing in %s, or not a JSON object", design);
	}
	free(path);
	if (ok)
		return s;
	ws_screen_free(s);
	return NULL;
}

void ws_screen_free(struct ws_screen *s)
{
	if (!s)
		return;
	tam_jtree_put(s->doc);
	free(s);
}
