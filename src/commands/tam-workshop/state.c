/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "workshop.h"

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/* {"displays": {"panel": "DP-2"},
 *  "workshops": {"dock": {"shown": "quiet", "chosen": "quiet",
 *                         "notes": {"quiet": "Clock is too small"}}}} */

bool ws_state_load(struct ws_state *s, char *err, size_t cap)
{
	memset(s, 0, sizeof *s);
	s->path = tam_xdg_path(TAM_XDG_STATE, "workshop", "state.json", true);
	if (!s->path) {
		snprintf(err, cap, "cannot use the state folder: %s",
			strerror(errno));
	} else if (access(s->path, F_OK) == 0) {
		s->root = tam_jtree_read_file(s->path, 1 << 20, TAM_JTREE_OBJECT,
			NULL);
		if (s->root)
			return true;
		snprintf(err, cap, "%s is damaged; choices are not saved", s->path);
		free(s->path);
		s->path = NULL;
	}
	s->root = tam_jtree_new_object();
	return s->path != NULL;
}

bool ws_state_save(struct ws_state *s, char *err, size_t cap)
{
	if (!s->path) {
		snprintf(err, cap, "choices are not saved");
		return false;
	}
	const char *text = tam_jtree_format(s->root, TAM_JTREE_PRETTY);
	if (text && tam_fs_write_atomic(s->path, text, strlen(text), 0, 0600) >= 0)
		return true;
	snprintf(err, cap, "cannot write %s: %s", s->path, strerror(errno));
	return false;
}

void ws_state_free(struct ws_state *s)
{
	tam_jtree_put(s->root);
	free(s->path);
	memset(s, 0, sizeof *s);
}

static tam_jtree *object(const tam_jtree *parent, const char *key)
{
	tam_jtree *value = tam_jtree_object_get(parent, key);
	return tam_jtree_is_type(value, TAM_JTREE_OBJECT) ? value : NULL;
}

static tam_jtree *make(tam_jtree *parent, const char *key)
{
	tam_jtree *value = object(parent, key);
	if (!value && parent && (value = tam_jtree_new_object()) &&
			tam_jtree_object_add(parent, key, value) != 0) {
		tam_jtree_put(value);
		value = NULL;
	}
	return value;
}

static void set(tam_jtree *parent, const char *key, const char *value)
{
	if (!parent)
		return;
	if (!value || !*value) {
		tam_jtree_object_del(parent, key);
		return;
	}
	tam_jtree *string = tam_jtree_new_string(value);
	if (string && tam_jtree_object_add(parent, key, string) != 0)
		tam_jtree_put(string);
}

const char *ws_state_display(const struct ws_state *s, enum ws_role role)
{
	return tam_jtree_str(object(s->root, "displays"), ws_role_id[role], NULL);
}

void ws_state_set_display(struct ws_state *s, enum ws_role role,
	const char *name)
{
	set(make(s->root, "displays"), ws_role_id[role], name);
}

static tam_jtree *workshop(const struct ws_state *s, const char *id)
{
	return object(object(s->root, "workshops"), id);
}

const char *ws_state_get(const struct ws_state *s, const char *id,
	const char *key)
{
	return tam_jtree_str(workshop(s, id), key, "");
}

void ws_state_set(struct ws_state *s, const char *id, const char *key,
	const char *value)
{
	set(make(make(s->root, "workshops"), id), key, value);
}

const char *ws_state_note(const struct ws_state *s, const char *id,
	const char *design)
{
	return tam_jtree_str(object(workshop(s, id), "notes"), design, "");
}

void ws_state_set_note(struct ws_state *s, const char *id, const char *design,
	const char *note)
{
	set(make(make(make(s->root, "workshops"), id), "notes"), design, note);
}
