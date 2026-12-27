/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "workshop.h"

#include <dirent.h>
#include <errno.h>
#include <limits.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define FILE_LIMIT (256 * 1024)
#define TRY_LIMIT 32

static bool fail(char *err, size_t cap, const char *format, ...)
{
	va_list args;
	va_start(args, format);
	vsnprintf(err, cap, format, args);
	va_end(args);
	return false;
}

/* Folder names are used in paths and as state keys. */
static bool valid_id(const char *id)
{
	return *id && strlen(id) < 64 &&
		strspn(id, "abcdefghijklmnopqrstuvwxyz0123456789-") == strlen(id);
}

static char *join(const char *dir, const char *name)
{
	size_t size = strlen(dir) + strlen(name) + 2;
	char *path = malloc(size);
	if (path)
		snprintf(path, size, "%s/%s", dir, name);
	return path;
}

static tam_jtree *read_object(const char *dir, const char *name, char *err,
	size_t cap)
{
	char *path = join(dir, name);
	tam_jtree *doc = path ? tam_jtree_read_file(path, FILE_LIMIT,
		TAM_JTREE_OBJECT, NULL) : NULL;
	if (!doc)
		fail(err, cap, access(path ? path : "", F_OK) == 0 ?
			"%s/%s is not a JSON object" : "%s/%s is missing", dir, name);
	free(path);
	return doc;
}

static char *text(const tam_jtree *doc, const char *key)
{
	return strdup(tam_jtree_str(doc, key, ""));
}

static void design_free(struct ws_design *d)
{
	free(d->id);
	free(d->path);
	free(d->name);
	free(d->about);
	for (size_t i = 0; d->try && d->try[i]; i++)
		free(d->try[i]);
	free(d->try);
}

void ws_workshop_free(struct ws_workshop *w)
{
	if (!w)
		return;
	for (size_t i = 0; i < w->count; i++)
		design_free(&w->designs[i]);
	free(w->id);
	free(w->path);
	free(w->title);
	free(w->about);
	free(w);
}

static bool design_load(struct ws_design *d, const char *dir, const char *id,
	char *err, size_t cap)
{
	if (!valid_id(id))
		return fail(err, cap, "%s: use lower-case letters, digits and - "
			"in the folder name \"%s\"", dir, id);
	d->id = strdup(id);
	d->path = join(dir, id);
	if (!d->id || !d->path)
		return fail(err, cap, "out of memory");
	tam_jtree *doc = read_object(d->path, "design.json", err, cap);
	if (!doc)
		return false;
	d->name = text(doc, "name");
	d->about = text(doc, "about");
	tam_jtree *try = tam_jtree_object_get(doc, "try");
	size_t count = tam_jtree_is_type(try, TAM_JTREE_ARRAY) ?
		tam_jtree_array_length(try) : 0;
	if (count > TRY_LIMIT)
		count = TRY_LIMIT;
	d->try = calloc(count + 1, sizeof *d->try);
	bool ok = d->name && d->about && d->try;
	for (size_t i = 0, used = 0; ok && i < count; i++) {
		tam_jtree *entry = tam_jtree_array_get_idx(try, i);
		if (tam_jtree_is_type(entry, TAM_JTREE_STRING))
			ok = (d->try[used++] = strdup(tam_jtree_get_string(entry)));
	}
	tam_jtree_put(doc);
	if (!ok)
		return fail(err, cap, "out of memory");
	if (!*d->name || !*d->about)
		return fail(err, cap, "%s/design.json needs a name and an about",
			d->path);
	return true;
}

static bool add_design(struct ws_workshop *w, const char *id, char *err,
	size_t cap)
{
	for (size_t i = 0; i < w->count; i++)
		if (!strcmp(w->designs[i].id, id))
			return true;
	if (w->count == WS_MAX_DESIGNS)
		return fail(err, cap, "%s has more than %d designs", w->path,
			WS_MAX_DESIGNS);
	struct ws_design *d = &w->designs[w->count++];
	return design_load(d, w->path, id, err, cap);
}

static int visible(const struct dirent *entry)
{
	return entry->d_name[0] != '.';
}

/* The order in workshop.json first, then the other folders by name. */
static bool add_designs(struct ws_workshop *w, const tam_jtree *doc, char *err,
	size_t cap)
{
	tam_jtree *order = tam_jtree_object_get(doc, "designs");
	if (tam_jtree_is_type(order, TAM_JTREE_ARRAY))
		for (size_t i = 0; i < tam_jtree_array_length(order); i++) {
			const char *id = tam_jtree_get_string(
				tam_jtree_array_get_idx(order, i));
			if (!id || !add_design(w, id, err, cap))
				return id ? false : fail(err, cap,
					"%s/workshop.json: designs must be names", w->path);
		}
	struct dirent **entries;
	int count = scandir(w->path, &entries, visible, alphasort);
	if (count < 0)
		return fail(err, cap, "%s: %s", w->path, strerror(errno));
	bool ok = true;
	for (int i = 0; i < count; i++) {
		char *dir = join(w->path, entries[i]->d_name);
		char *file = dir ? join(dir, "design.json") : NULL;
		if (ok && file && access(file, F_OK) == 0)
			ok = add_design(w, entries[i]->d_name, err, cap);
		free(file);
		free(dir);
		free(entries[i]);
	}
	free(entries);
	if (ok && !w->count)
		return fail(err, cap, "%s has no designs", w->path);
	return ok;
}

struct ws_workshop *ws_workshop_load(const char *path, char *err, size_t cap)
{
	char real[PATH_MAX];
	if (!realpath(path, real)) {
		fail(err, cap, "%s: %s", path, strerror(errno));
		return NULL;
	}
	const char *id = strrchr(real, '/') + 1;
	if (!valid_id(id)) {
		fail(err, cap, "%s: use lower-case letters, digits and - in the "
			"folder name", real);
		return NULL;
	}
	tam_jtree *doc = read_object(real, "workshop.json", err, cap);
	if (!doc)
		return NULL;
	struct ws_workshop *w = calloc(1, sizeof *w);
	bool ok = false;
	if (w) {
		w->id = strdup(id);
		w->path = strdup(real);
		w->title = text(doc, "title");
		w->about = text(doc, "about");
		const char *kind = tam_jtree_str(doc, "kind", "");
		w->graphical = !strcmp(kind, "graphical");
		if (!w->id || !w->path || !w->title || !w->about)
			fail(err, cap, "out of memory");
		else if (!*w->title)
			fail(err, cap, "%s/workshop.json needs a title", real);
		else if (!w->graphical && strcmp(kind, "text"))
			fail(err, cap, "%s/workshop.json: kind must be "
				"\"graphical\" or \"text\"", real);
		else
			ok = add_designs(w, doc, err, cap);
	} else {
		fail(err, cap, "out of memory");
	}
	tam_jtree_put(doc);
	if (ok)
		return w;
	ws_workshop_free(w);
	return NULL;
}

struct ws_workshop *ws_catalog_find(const struct ws_catalog *c, const char *id)
{
	for (size_t i = 0; i < c->count; i++)
		if (!strcmp(c->items[i]->id, id))
			return c->items[i];
	return NULL;
}

static void add_root(struct ws_catalog *c, const char *root)
{
	struct dirent **entries;
	int count = scandir(root, &entries, visible, alphasort);
	for (int i = 0; i < count; i++) {
		char *dir = join(root, entries[i]->d_name);
		char *file = dir ? join(dir, "workshop.json") : NULL;
		if (file && access(file, F_OK) == 0 && c->count < WS_MAX_WORKSHOPS &&
				!ws_catalog_find(c, entries[i]->d_name)) {
			char err[512];
			struct ws_workshop *w = ws_workshop_load(dir, err, sizeof err);
			if (w)
				c->items[c->count++] = w;
			else if (!c->problem)
				c->problem = strdup(err);
		}
		free(file);
		free(dir);
		free(entries[i]);
	}
	if (count >= 0)
		free(entries);
}

/* share/tamlinux/workshops beside the bin folder this program runs from. */
static char *own_root(void)
{
	char exe[PATH_MAX];
	ssize_t len = readlink("/proc/self/exe", exe, sizeof exe - 1);
	if (len <= 0)
		return NULL;
	exe[len] = '\0';
	for (int i = 0; i < 2; i++) {
		char *slash = strrchr(exe, '/');
		if (!slash)
			return NULL;
		*slash = '\0';
	}
	return join(exe, "share/tamlinux/workshops");
}

void ws_catalog_load(struct ws_catalog *c)
{
	memset(c, 0, sizeof *c);
	const char *search = getenv("TAM_WORKSHOP_PATH");
	if (search && *search) {
		char *copy = strdup(search), *save = NULL;
		for (char *root = copy ? strtok_r(copy, ":", &save) : NULL; root;
				root = strtok_r(NULL, ":", &save))
			add_root(c, root);
		free(copy);
		return;
	}
	char *roots[] = { tam_xdg_path(TAM_XDG_DATA, "workshops", NULL, false),
		own_root(), strdup("/usr/share/tamlinux/workshops") };
	for (size_t i = 0; i < sizeof roots / sizeof roots[0]; i++) {
		if (roots[i])
			add_root(c, roots[i]);
		free(roots[i]);
	}
}

void ws_catalog_free(struct ws_catalog *c)
{
	for (size_t i = 0; i < c->count; i++)
		ws_workshop_free(c->items[i]);
	free(c->problem);
	memset(c, 0, sizeof *c);
}
