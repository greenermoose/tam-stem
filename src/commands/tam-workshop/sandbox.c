/* SPDX-License-Identifier: GPL-3.0-or-later */
/* A private home with sample files, where commands that would change the
 * computer only say so. */
#include "workshop.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

extern char **environ;

/* Programs of ours that are safe to run here. The other tam- commands only
 * say what they would have done. */
static const char safe[] = " tam tam-clam tam-copy tam-dump tam-edit tam-file "
	"tam-glot tam-grid tam-keys tam-lets tam-math tam-moon tam-open tam-paste "
	"tam-taos tam-view ";

static const char *const risky[] = {
	"systemctl", "loginctl", "rc-service", "sv", "pkexec", "sudo", "doas",
	"su", "shutdown", "reboot", "poweroff", "halt"
};

static const char pretend[] = "#!/bin/sh\n"
	"echo \"Not run in a workshop: ${0##*/} $*\"\n";

static const char notes[] = "# Meeting notes\n\nBring the drawings.\n\n"
	"- Which design is easiest to read from a step away?\n"
	"- Which one stays out of the way?\n";

static const char budget[] =
	"Item,Cost\nPaint,42\nBrushes,18\nFrames,96\n";

static bool inside(char out[PATH_MAX], const char *root, const char *name)
{
	return snprintf(out, PATH_MAX, "%s/%s", root, name) < PATH_MAX;
}

static bool folder(const char *root, const char *name)
{
	char path[PATH_MAX];
	return inside(path, root, name) && tam_fs_mkdir_p(path, 0700);
}

static bool file(const char *root, const char *name, const char *text,
	mode_t mode)
{
	char path[PATH_MAX];
	if (!inside(path, root, name))
		return false;
	int fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode);
	if (fd < 0)
		return false;
	bool ok = write(fd, text, strlen(text)) == (ssize_t)strlen(text);
	return close(fd) == 0 && ok;
}

static bool stand_in(const char *root, const char *name)
{
	char path[PATH_MAX], leaf[NAME_MAX + 8];
	snprintf(leaf, sizeof leaf, "bin/%s", name);
	return inside(path, root, leaf) &&
		(symlink("pretend", path) == 0 || errno == EEXIST);
}

static bool is_safe(const char *name)
{
	char word[NAME_MAX + 3];
	snprintf(word, sizeof word, " %s ", name);
	return strstr(safe, word) != NULL;
}

static bool stand_ins(const char *root)
{
	bool ok = true;
	for (size_t i = 0; i < sizeof risky / sizeof risky[0]; i++)
		ok &= stand_in(root, risky[i]);
	const char *search = getenv("PATH");
	char *copy = strdup(search ? search : ""), *save = NULL;
	for (char *dir = copy ? strtok_r(copy, ":", &save) : NULL; dir;
			dir = strtok_r(NULL, ":", &save)) {
		DIR *d = opendir(dir);
		for (struct dirent *e; d && (e = readdir(d));)
			if (!strncmp(e->d_name, "tam-", 4) && !is_safe(e->d_name))
				ok &= stand_in(root, e->d_name);
		if (d)
			closedir(d);
	}
	free(copy);
	return ok;
}

char *ws_sandbox_create(char *err, size_t cap)
{
	char path[PATH_MAX];
	char *base = tam_xdg_base(TAM_XDG_RUNTIME);
	/* A console without a login manager may have no runtime folder. */
	bool ok = snprintf(path, sizeof path, "%s/tam-workshop-text.XXXXXX",
		base && access(base, W_OK) == 0 ? base : "/tmp") < (int)sizeof path;
	free(base);
	if (!ok || !mkdtemp(path)) {
		snprintf(err, cap, "cannot make a private home: %s",
			strerror(ok ? errno : ENAMETOOLONG));
		return NULL;
	}
	ok = folder(path, "home/Documents") && folder(path, "home/Pictures") &&
		folder(path, "home/.local/share") && folder(path, "config") &&
		folder(path, "data") && folder(path, "run") && folder(path, "bin") &&
		file(path, "home/Documents/notes.md", notes, 0600) &&
		file(path, "home/Documents/budget.csv", budget, 0600) &&
		file(path, "bin/pretend", pretend, 0700) && stand_ins(path);
	char *copy = ok ? strdup(path) : NULL;
	if (!copy) {
		snprintf(err, cap, "cannot fill %s: %s", path, strerror(errno));
		ws_sandbox_remove(path);
	}
	return copy;
}

void ws_sandbox_remove(const char *path)
{
	char parent[PATH_MAX];
	const char *name = strrchr(path, '/');
	int dir = -1;
	if (name && snprintf(parent, sizeof parent, "%.*s/", (int)(name - path),
			path) < (int)sizeof parent)
		dir = open(parent, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
	if (dir < 0 || tam_fs_remove_tree(dir, name + 1) != 0)
		fprintf(stderr, "tam-workshop: cannot remove %s: %s\n", path,
			strerror(errno));
	if (dir >= 0)
		close(dir);
}

static bool keep(const char *entry)
{
	static const char *const names[] = {
		"LANG", "TZ", "USER", "LOGNAME", "SHELL", "PATH", "TERM", "COLORTERM",
		"NO_COLOR", "TERMINFO", "TERMINFO_DIRS", "XDG_DATA_DIRS",
		"TAM_LUA_DIR"
	};
	size_t len = strcspn(entry, "=");
	for (size_t i = 0; i < sizeof names / sizeof names[0]; i++)
		if (strlen(names[i]) == len && !strncmp(names[i], entry, len))
			return true;
	return !strncmp(entry, "LC_", 3) || !strncmp(entry, "LUA_PATH", 8) ||
		!strncmp(entry, "LUA_CPATH", 9);
}

void ws_sandbox_enter(const char *root)
{
	for (size_t i = 0; environ[i];) {
		char name[256];
		size_t len = strcspn(environ[i], "=");
		if (keep(environ[i]) || !len || len >= sizeof name) {
			i++;
			continue;
		}
		memcpy(name, environ[i], len);
		name[len] = '\0';
		unsetenv(name); /* the next one moves to this place */
	}
	static const char *const places[][2] = {
		{ "HOME", "home" }, { "XDG_CONFIG_HOME", "config" },
		{ "XDG_STATE_HOME", "data" }, { "XDG_CACHE_HOME", "data" },
		{ "XDG_DATA_HOME", "home/.local/share" }, { "XDG_RUNTIME_DIR", "run" }
	};
	char path[PATH_MAX];
	for (size_t i = 0; i < sizeof places / sizeof places[0]; i++)
		if (inside(path, root, places[i][1]))
			setenv(places[i][0], path, 1);
	const char *old = getenv("PATH");
	if (!old || !*old)
		old = "/usr/bin:/bin";
	size_t size = strlen(root) + strlen(old) + 6;
	char *search = malloc(size);
	if (search) {
		snprintf(search, size, "%s/bin:%s", root, old);
		setenv("PATH", search, 1);
	}
	free(search);
}
