/* SPDX-License-Identifier: GPL-3.0-or-later */
/* What a program in a pane reads for a key or a mouse event. The terminal
 * outside may be the Linux console, whose Home, End and F1 to F5 are not
 * those of the terminal that the program believes it is in. */
#include "workshop.h"

#include <string.h>

#include <tam_vte_term.h>

static unsigned modifiers(unsigned mods)
{
	return 1u + (mods & TAM_MOD_SHIFT ? 1 : 0) + (mods & TAM_MOD_ALT ? 2 : 0) +
		(mods & TAM_MOD_CTRL ? 4 : 0);
}

static size_t length(int n)
{
	return n > 0 && n < WS_KEY_MAX ? (size_t)n : 0;
}

size_t ws_key_encode(const struct tam_vte_term *t, const tam_key_event_t *key,
	const char *raw, size_t len, char out[WS_KEY_MAX])
{
	static const char letters[] = {
		[TAM_KEY_UP] = 'A', [TAM_KEY_DOWN] = 'B', [TAM_KEY_RIGHT] = 'C',
		[TAM_KEY_LEFT] = 'D', [TAM_KEY_HOME] = 'H', [TAM_KEY_END] = 'F',
		[TAM_KEY_F1] = 'P', [TAM_KEY_F2] = 'Q', [TAM_KEY_F3] = 'R',
		[TAM_KEY_F4] = 'S'
	};
	static const unsigned char numbers[] = {
		[TAM_KEY_INSERT] = 2, [TAM_KEY_DELETE] = 3, [TAM_KEY_PAGE_UP] = 5,
		[TAM_KEY_PAGE_DOWN] = 6, [TAM_KEY_F5] = 15, [TAM_KEY_F6] = 17,
		[TAM_KEY_F7] = 18, [TAM_KEY_F8] = 19, [TAM_KEY_F9] = 20,
		[TAM_KEY_F10] = 21, [TAM_KEY_F11] = 23, [TAM_KEY_F12] = 24
	};
	size_t type = (size_t)key->type;
	unsigned mods = modifiers(key->mods);
	if (type < sizeof letters && letters[type]) {
		char letter = letters[type];
		if (mods > 1)
			return length(snprintf(out, WS_KEY_MAX, "\033[1;%u%c", mods,
				letter));
		return length(snprintf(out, WS_KEY_MAX, "\033%c%c",
			t->app_cursor || letter >= 'P' ? 'O' : '[', letter));
	}
	if (type < sizeof numbers && numbers[type]) {
		if (mods > 1)
			return length(snprintf(out, WS_KEY_MAX, "\033[%u;%u~",
				numbers[type], mods));
		return length(snprintf(out, WS_KEY_MAX, "\033[%u~", numbers[type]));
	}
	if (len > WS_KEY_MAX)
		return 0;
	memcpy(out, raw, len);
	return len;
}

size_t ws_mouse_encode(const struct tam_vte_term *t,
	const tam_key_event_t *key, int col, int row, char out[WS_KEY_MAX])
{
	bool held = key->button != TAM_MOUSE_NONE;
	if (t->mouse_mode == TAM_VTE_MOUSE_NONE || (key->motion &&
			t->mouse_mode != TAM_VTE_MOUSE_ANY &&
			!(t->mouse_mode == TAM_VTE_MOUSE_DRAG && held)))
		return 0;
	int code = key->button >= TAM_MOUSE_WHEEL_UP ?
		64 + key->button - TAM_MOUSE_WHEEL_UP : key->button;
	code |= (key->motion ? 32 : 0) | (key->mods & TAM_MOD_SHIFT ? 4 : 0) |
		(key->mods & TAM_MOD_ALT ? 8 : 0) |
		(key->mods & TAM_MOD_CTRL ? 16 : 0);
	if (t->mouse_sgr)
		return length(snprintf(out, WS_KEY_MAX, "\033[<%d;%d;%d%c", code,
			col + 1, row + 1, key->release ? 'm' : 'M'));
	/* The old format has one byte for each, and one code for any release. */
	if (key->release)
		code |= 3;
	const char packet[] = { '\033', '[', 'M', (char)(32 + code),
		(char)(33 + (col < 222 ? col : 222)),
		(char)(33 + (row < 222 ? row : 222)) };
	memcpy(out, packet, sizeof packet);
	return sizeof packet;
}
