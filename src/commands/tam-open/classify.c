#include "open.h"
#include <limits.h>
#include <tam_pager.h>
#include <errno.h>
#include <tam.h>
#include <tam_uni.h>
#include <magic.h>
#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

int is_url(const char *s)
{
	size_t i;

	if (!strncasecmp(s, "http://", 7) || !strncasecmp(s, "https://", 8) ||
	    !strncasecmp(s, "file://", 7))
		return 1;
	if (!isalpha((unsigned char)s[0]))
		return 0;
	for (i = 1; s[i] && s[i] != ':'; i++) {
		unsigned char c = (unsigned char)s[i];
		if (!isalnum(c) && c != '+' && c != '-' && c != '.')
			return 0;
		if (i > 63)
			return 0;
	}
	return s[i] == ':';
}

/* The local path a file:// URL names, percent-decoded (localhost or no
 * host only), or NULL with errno set. */
char *file_url_path(const char *url)
{
	char path[PATH_MAX];

	if (tam_uri_resolve_local(NULL, url, path, sizeof(path), NULL, 0) != 0)
		return NULL;
	if (path[0] != '/') {
		errno = EINVAL;
		return NULL;
	}
	return strdup(path);
}

/* Text: no NUL, no control bytes other than tab, newline, CR and form
 * feed, and valid UTF-8. When the sample filled the buffer, a character
 * cut by its end is not counted against the file. */
static int is_text_bytes(const unsigned char *buf, size_t n, int truncated)
{
	size_t i;

	for (i = 0; i < n; i++) {
		unsigned char c = buf[i];
		if (c < 0x20 && c != '\t' && c != '\n' && c != '\r' && c != '\f')
			return 0;
	}
	if (truncated) {
		/* Back up over at most three continuation bytes to the lead
		 * byte; drop the character if it does not end in the buffer. */
		size_t k = n;
		while (k > 0 && n - k < 3 && (buf[k - 1] & 0xC0) == 0x80)
			k--;
		if (k > 0 && buf[k - 1] >= 0xC0) {
			unsigned char lead = buf[k - 1];
			size_t want = lead >= 0xF0 ? 4 : lead >= 0xE0 ? 3 : 2;
			if (n - (k - 1) < want)
				n = k - 1;
		}
	}
	return tam_utf8_valid((const char *)buf, n);
}

int file_is_text(const char *path, const char *mime)
{
	FILE *f;
	unsigned char buf[65536];
	size_t n;

	if (mime && (!strncasecmp(mime, "text/", 5) ||
	             !strcmp(mime, "application/json") ||
	             !strcmp(mime, "application/xml") ||
	             !strcmp(mime, "application/javascript") ||
	             !strcmp(mime, "application/x-shellscript")))
		return 1;

	f = fopen(path, "rb");
	if (!f)
		return 0;
	n = fread(buf, 1, sizeof(buf), f);
	fclose(f);
	if (n == 0)
		return 1;
	return is_text_bytes(buf, n, n == sizeof(buf));
}

char *file_mime(const char *path)
{
	magic_t cookie = magic_open(MAGIC_MIME_TYPE);
	const char *result;
	char *copy;

	if (!cookie)
		return NULL;
	if (magic_load(cookie, NULL) != 0) {
		magic_close(cookie);
		return NULL;
	}
	result = magic_file(cookie, path);
	copy = result ? strdup(result) : NULL;
	magic_close(cookie);
	return copy;
}

const char *extension(const char *path)
{
	const char *dot = strrchr(path, '.');
	return dot ? dot + 1 : "";
}

int is_archive_ext(const char *ext)
{
	static const char *const formats[] = {
		"tar", "gz", "tgz", "zip", "zst", "zstd", "cpio",
		"7z", "xz", "bz2", "tbz2", "lz", "lrz", NULL
	};
	for (int i = 0; formats[i]; i++)
		if (!strcasecmp(ext, formats[i]))
			return 1;
	return 0;
}

int is_archive_mime(const char *mime)
{
	if (!mime)
		return 0;
	return strstr(mime, "zip") || strstr(mime, "tar") || strstr(mime, "gzip") ||
	       strstr(mime, "x-7z") || strstr(mime, "x-cpio") || strstr(mime, "zstd") ||
	       strstr(mime, "x-xz") || strstr(mime, "x-bzip");
}
