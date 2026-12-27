/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "workshop.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define HELPER "tam-workshop-showcase"
#define ARGS_MAX 16
/* The helper gives up by itself sooner and says why. */
#define TIMEOUT_MS 20000

static const char *helper(void)
{
	const char *path = getenv("TAM_WORKSHOP_SHOWCASE");
	return path && *path ? path : HELPER;
}

bool ws_showcase_available(void)
{
	const char *pane = getenv("TAM_PANE_SOCKET");
	char *path = pane && *pane ? tam_which(helper()) : NULL;
	free(path);
	return path != NULL;
}

static tam_exec_result_t run(const char *const *args)
{
	const char *argv[ARGS_MAX + 2] = { helper() };
	for (size_t i = 0; i < ARGS_MAX && args[i]; i++)
		argv[i + 1] = args[i];
	return tam_exec(argv, TIMEOUT_MS);
}

/* The last line the helper printed is the reason. */
static void explain(const tam_exec_result_t *res, char *err, size_t cap)
{
	char *text = res->stderr_buf ? res->stderr_buf : "";
	size_t len = strlen(text);
	while (len && text[len - 1] == '\n')
		len--;
	size_t start = len;
	while (start && text[start - 1] != '\n')
		start--;
	if (res->error)
		snprintf(err, cap, "cannot run %s: %s", HELPER,
			strerror(res->error));
	else if (res->timed_out)
		snprintf(err, cap, "%s did not finish", HELPER);
	else if (len > start)
		snprintf(err, cap, "%.*s", (int)(len - start), text + start);
	else
		snprintf(err, cap, "%s failed", HELPER);
}

bool ws_showcase_run(const char *const *args, char *err, size_t cap)
{
	tam_exec_result_t res = run(args);
	bool ok = !res.error && !res.timed_out && res.exit_code == 0;
	if (!ok)
		explain(&res, err, cap);
	tam_exec_result_free(&res);
	return ok;
}

size_t ws_showcase_displays(char **names, size_t cap, char *err, size_t errcap)
{
	tam_exec_result_t res = run((const char *const[]){ "displays", NULL });
	size_t count = 0;
	if (res.error || res.timed_out || res.exit_code != 0) {
		explain(&res, err, errcap);
	} else {
		char *save = NULL;
		for (char *line = strtok_r(res.stdout_buf, "\n", &save);
				line && count < cap; line = strtok_r(NULL, "\n", &save))
			if ((names[count] = strdup(line)))
				count++;
		if (!count)
			snprintf(err, errcap, "no displays found");
	}
	tam_exec_result_free(&res);
	return count;
}
