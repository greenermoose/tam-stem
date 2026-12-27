/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "workshop.h"

#include <string.h>

const char *const ws_role_id[WS_ROLES] = { "panel", "showcase", "prompting" };
const char *const ws_role_title[WS_ROLES] = {
	"Control panel", "Showcase", "Prompting"
};

size_t ws_role_default(enum ws_role role, size_t displays)
{
	/* The showcase is the last to share a display. */
	if (displays < 2)
		return 0;
	if (role == WS_PANEL)
		return 0;
	if (role == WS_SHOWCASE)
		return displays / 2;
	return displays == 2 ? 0 : displays - 1;
}

const char *ws_role_display(enum ws_role role, const char *chosen,
	char *const *names, size_t count)
{
	for (size_t i = 0; chosen && i < count; i++)
		if (!strcmp(names[i], chosen))
			return names[i];
	return count ? names[ws_role_default(role, count)] : NULL;
}
