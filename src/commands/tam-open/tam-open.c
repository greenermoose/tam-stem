#include <tam.h>
#include <tam_pager.h>

/* tam_which, tam_run_foreground and tam_spawn_detached: libtam 0.11.0. */
/* Built and tested against libtam 0.20.7 (libtam work/W36). */
#if TAM_VERSION_MAJOR == 0 && (TAM_VERSION_MINOR < 20 || \
    (TAM_VERSION_MINOR == 20 && TAM_VERSION_PATCH < 7))
#error "tam-open needs libtam 0.20.7 or later"
#endif

#include "version.h"

#include <sys/stat.h>
#include <sys/types.h>

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>

#include "open.h"

static int want_edit = 0;
int is_graphical(void)
{
	const char *wayland = getenv("WAYLAND_DISPLAY");
	const char *display = getenv("DISPLAY");
	return (wayland && *wayland) || (display && *display);
}

static int detach_browser(const char *url)
{
	char *argv[8];
	int i = 0;

	if (tool_exists("tam-launch-browser")) {
		argv[i++] = "tam-launch-browser";
		argv[i++] = (char *)url;
		argv[i] = NULL;
		return detach_spawn(argv);
	}

	{
		const char *browser = getenv("BROWSER");
		if (browser && *browser && tool_exists(browser)) {
			argv[i++] = (char *)browser;
			argv[i++] = (char *)url;
			argv[i] = NULL;
			return detach_spawn(argv);
		}
	}

	{
		static const char *candidates[] = {
			"chromium", "google-chrome-stable", "google-chrome",
			"firefox", "brave", "vivaldi", "zen-browser", NULL
		};
		int c;
		for (c = 0; candidates[c]; c++) {
			if (tool_exists(candidates[c])) {
				argv[0] = (char *)candidates[c];
				argv[1] = (char *)url;
				argv[2] = NULL;
				return detach_spawn(argv);
			}
		}
	}

	failf("no graphical browser found in PATH");
	return 127;
}

static int run_terminal_browser(const char *url)
{
	static const char *candidates[] = { "lynx", "w3m", "links", NULL };
	int c;
	char *argv[4];
	for (c = 0; candidates[c]; c++) {
		if (tool_exists(candidates[c])) {
			argv[0] = (char *)candidates[c];
			argv[1] = (char *)url;
			argv[2] = NULL;
			return run_foreground(argv);
		}
	}
	failf("no terminal browser found in PATH (tried lynx, w3m, links)");
	return 127;
}

static int open_directory(const char *target, int graphical)
{
	if (tool_exists("tam-file"))
		return run_either("tam-file", target);
	if (graphical) {
		char *argv[4];
		if (tool_exists("tam-launch-nautilus")) {
			argv[0] = "tam-launch-nautilus";
			argv[1] = (char *)target;
			argv[2] = NULL;
			return detach_spawn(argv);
		}
		if (tool_exists("xdg-open")) {
			argv[0] = "xdg-open";
			argv[1] = (char *)target;
			argv[2] = NULL;
			return detach_spawn(argv);
		}
		failf("no file manager found for directory: %s", target);
		return 127;
	}
	{
		char *argv[6];
		argv[0] = "ls";
		argv[1] = "-la";
		argv[2] = "--";
		argv[3] = (char *)target;
		argv[4] = NULL;
		if (!tool_exists("ls")) {
			failf("ls is required to list directories");
			return 127;
		}
		return run_printer(argv);
	}
}

static int open_pdf(const char *target, int graphical)
{
	if (graphical) {
		char *argv[4];
		static const char *candidates[] = {
			"tam-taos", "zathura", "evince", NULL
		};
		int c;
		for (c = 0; candidates[c]; c++) {
			if (tool_exists(candidates[c])) {
				argv[0] = (char *)candidates[c];
				argv[1] = (char *)target;
				argv[2] = NULL;
				return detach_spawn(argv);
			}
		}
		if (tool_exists("chromium")) {
			argv[0] = "chromium";
			argv[1] = (char *)target;
			argv[2] = NULL;
			return detach_spawn(argv);
		}
		failf("no PDF viewer found in PATH (tried tam-taos, zathura, evince, chromium)");
		return 127;
	}
	if (tool_exists("pdftotext")) {
		char *first[5];
		char *second[3];
		first[0] = "pdftotext";
		first[1] = (char *)target;
		first[2] = "-";
		first[3] = NULL;
		if (tool_exists("less")) {
			second[0] = "less";
			second[1] = NULL;
			return run_pipeline(first, second);
		}
		return run_printer(first);
	}
	failf("cannot display PDF in a text console: install pdftotext");
	return 127;
}

static int open_image(const char *target, int graphical)
{
	if (graphical) {
		char *argv[4];
		if (tool_exists("imv")) {
			argv[0] = "imv";
			argv[1] = (char *)target;
			argv[2] = NULL;
			return detach_spawn(argv);
		}
		if (tool_exists("xdg-open")) {
			argv[0] = "xdg-open";
			argv[1] = (char *)target;
			argv[2] = NULL;
			return detach_spawn(argv);
		}
		failf("no image viewer found in PATH (tried imv)");
		return 127;
	}
	{
		static const char *candidates[] = { "chafa", "viu", "timg", NULL };
		int c;
		for (c = 0; candidates[c]; c++) {
			if (tool_exists(candidates[c])) {
				char *argv[4];
				argv[0] = (char *)candidates[c];
				argv[1] = (char *)target;
				argv[2] = NULL;
				return run_printer(argv);
			}
		}
	}
	failf("cannot display images in a text console: install chafa or viu");
	return 127;
}

static int open_media(const char *target, int graphical, int is_video)
{
	char *argv[6];
	if (graphical) {
		if (tool_exists("mpv")) {
			argv[0] = "mpv";
			argv[1] = (char *)target;
			argv[2] = NULL;
			return detach_spawn(argv);
		}
		if (tool_exists("xdg-open")) {
			argv[0] = "xdg-open";
			argv[1] = (char *)target;
			argv[2] = NULL;
			return detach_spawn(argv);
		}
		failf("no media player found in PATH (tried mpv)");
		return 127;
	}
	if (!is_video && tool_exists("mpv")) {
		argv[0] = "mpv";
		argv[1] = "--no-video";
		argv[2] = (char *)target;
		argv[3] = NULL;
		return run_foreground(argv);
	}
	failf("video playback requires a graphical session");
	return 127;
}

static int open_archive(const char *target)
{
	if (tool_exists("bsdtar")) {
		char *argv[5];
		argv[0] = "bsdtar";
		argv[1] = "-tvf";
		argv[2] = (char *)target;
		argv[3] = NULL;
		if (tool_exists("less")) {
			char *first[4];
			char *second[3];
			first[0] = "bsdtar"; first[1] = "-tvf"; first[2] = (char *)target; first[3] = NULL;
			second[0] = "less"; second[1] = NULL;
			return run_pipeline(first, second);
		}
		return run_printer(argv);
	}
	if (tool_exists("7z")) {
		char *argv[4];
		argv[0] = "7z";
		argv[1] = "l";
		argv[2] = (char *)target;
		argv[3] = NULL;
		return run_printer(argv);
	}
	failf("no archive lister found in PATH (tried bsdtar, 7z)");
	return 127;
}

static int open_binary(const char *target)
{
	if (want_edit) {
		char *argv[4];
		if (tool_exists("hexedit")) {
			argv[0] = "hexedit";
			argv[1] = (char *)target;
			argv[2] = NULL;
			return run_terminal(argv);
		}
		failf("hexedit is not installed");
		return 127;
	}
	if (tool_exists("tam-dump"))
		return run_either("tam-dump", target);
	if (tool_exists("hexyl")) {
		char *first[3];
		char *second[3];
		first[0] = "hexyl";
		first[1] = (char *)target;
		first[2] = NULL;
		if (tool_exists("less")) {
			second[0] = "less";
			second[1] = "-R";
			second[2] = NULL;
			return run_pipeline(first, second);
		}
		return run_printer(first);
	}
	if (tool_exists("xxd") && tool_exists("less")) {
		char *first[4];
		char *second[3];
		first[0] = "xxd";
		first[1] = (char *)target;
		first[2] = NULL;
		second[0] = "less";
		second[1] = NULL;
		return run_pipeline(first, second);
	}
	if (tool_exists("od")) {
		char *argv[7];
		argv[0] = "od";
		argv[1] = "-An";
		argv[2] = "-tx1";
		argv[3] = "-v";
		argv[4] = (char *)target;
		argv[5] = NULL;
		if (tool_exists("less")) {
			char *first[6];
			char *second[3];
			first[0] = "od"; first[1] = "-An"; first[2] = "-tx1"; first[3] = "-v";
			first[4] = (char *)target; first[5] = NULL;
			second[0] = "less"; second[1] = NULL;
			return run_pipeline(first, second);
		}
		return run_printer(argv);
	}
	failf("no hex viewer found in PATH (tried tam-dump, hexyl, xxd, od)");
	return 127;
}

/* A program or raw data, as opposed to a file some desktop application
 * opens (an office document, say). */
static int is_binary_mime(const char *mime)
{
	static const char *const types[] = {
		"application/octet-stream", "application/x-executable",
		"application/x-pie-executable", "application/x-sharedlib",
		"application/x-object", "application/x-coredump",
		"application/x-mach-binary", "application/x-dosexec",
		"application/vnd.microsoft.portable-executable", NULL
	};
	int i;

	if (!mime)
		return 0;
	for (i = 0; types[i]; i++)
		if (!strcmp(mime, types[i]))
			return 1;
	return 0;
}

static const char *special_kind(mode_t mode)
{
	if (S_ISFIFO(mode))
		return "a named pipe";
	if (S_ISSOCK(mode))
		return "a socket";
	if (S_ISCHR(mode))
		return "a character device";
	if (S_ISBLK(mode))
		return "a block device";
	return "not a file or folder";
}

static int handle_target(const char *target, int graphical)
{
	struct stat st;
	char *mime = NULL;
	const char *ext;
	int rc = 0;

	if (stat(target, &st) != 0) {
		failf("cannot open %s: %s", target, strerror(errno));
		return 1;
	}
	if (!S_ISDIR(st.st_mode) && !S_ISREG(st.st_mode)) {
		failf("cannot open %s: it is %s", target, special_kind(st.st_mode));
		return 1;
	}
	if (access(target, S_ISDIR(st.st_mode) ? R_OK | X_OK : R_OK) != 0) {
		failf("cannot open %s: %s", target, strerror(errno));
		return 1;
	}
	if (S_ISDIR(st.st_mode))
		return open_directory(target, graphical);

	mime = file_mime(target);
	ext = extension(target);

	if (!strncasecmp(mime ? mime : "", "application/pdf", 15) || !strcasecmp(ext, "pdf")) {
		rc = open_pdf(target, graphical);
	} else if (!strncasecmp(mime ? mime : "", "image/", 6)) {
		rc = open_image(target, graphical);
	} else if (!strncasecmp(mime ? mime : "", "audio/", 6)) {
		rc = open_media(target, graphical, 0);
	} else if (!strncasecmp(mime ? mime : "", "video/", 6)) {
		rc = open_media(target, graphical, 1);
	} else if (!strncasecmp(mime ? mime : "", "text/html", 9) ||
	           !strcasecmp(ext, "html") || !strcasecmp(ext, "htm")) {
		if (graphical)
			rc = detach_browser(target);
		else
			rc = run_terminal_browser(target);
	} else if (is_archive_mime(mime) || is_archive_ext(ext)) {
		rc = open_archive(target);
	} else if (file_is_text(target, mime)) {
		if (!want_edit && tool_exists("tam-view"))
			rc = run_either("tam-view", target);
		else
			rc = run_editor(target);
	} else {
		/* Binary. Documents go to their desktop application. */
		if (graphical && !want_edit && tool_exists("xdg-open") &&
		    !(is_binary_mime(mime) && tool_exists("tam-dump"))) {
			char *argv[4];
			argv[0] = "xdg-open";
			argv[1] = (char *)target;
			argv[2] = NULL;
			rc = detach_spawn(argv);
		} else {
			rc = open_binary(target);
		}
	}

	if (rc != 0 && mime)
		failf("detected type: %s", mime);

	free(mime);
	return rc;
}

/* The programs we start may get another working directory, and a name
 * may look like an option: hand them an absolute path. */
static int open_local(const char *target, int graphical)
{
	if (target[0] == '/' || !*target)
		return handle_target(target, graphical);
	char *cwd = getcwd(NULL, 0);
	char *path = cwd ? tam_path_join(cwd, target) : NULL;
	free(cwd);
	if (!path) {
		failf("cannot resolve path: %s", target);
		return 1;
	}
	int rc = handle_target(path, graphical);
	free(path);
	return rc;
}

static int open_target(const char *target)
{
	int graphical = is_graphical();

	if (is_url(target) && strncasecmp(target, "file://", 7) == 0) {
		char *path = file_url_path(target);
		if (!path) {
			failf("not a local file URL: %s", target);
			return 1;
		}
		int rc = open_local(path, graphical);
		free(path);
		return rc;
	}

	if (is_url(target)) {
		if (graphical)
			return detach_browser(target);
		return run_terminal_browser(target);
	}

	return open_local(target, graphical);
}

static void usage(FILE *out)
{
	fputs("Usage: tam-open [--edit] [--version|-v] [--help] [--] <path-or-url>\n"
	      "Open a file, directory, or URL for inspection.\n"
	      "  --edit  edit a text file or binary instead of viewing it\n"
	      "Graphical viewers detach; terminal tools run in the foreground,\n"
	      "or in a new terminal window when the desktop gave us none.\n",
	      out);
}

int main(int argc, char **argv)
{
	int i;
	const char *target = NULL;

	for (i = 1; i < argc; i++) {
		if (!strcmp(argv[i], "--help") || !strcmp(argv[i], "-h")) {
			usage(stdout);
			return 0;
		}
		if (!strcmp(argv[i], "--version") || !strcmp(argv[i], "-v")) {
			puts(TAM_OPEN_VERSION);
			return 0;
		}
		if (!strcmp(argv[i], "--edit")) {
			want_edit = 1;
			continue;
		}
		if (!strcmp(argv[i], "--")) {
			if (i + 1 < argc && !target) {
				target = argv[++i];
				continue;
			}
			failf("missing target after --");
			usage(stderr);
			return 1;
		}
		if (argv[i][0] == '-') {
			failf("unknown option %s", argv[i]);
			usage(stderr);
			return 1;
		}
		if (target) {
			failf("only one target is supported");
			usage(stderr);
			return 1;
		}
		target = argv[i];
	}

	if (!target) {
		usage(stderr);
		return 1;
	}

	/* The programs we start decide for themselves: take it out for them. */
	const char *hold_env = getenv("TAM_OPEN_HOLD");
	int hold = hold_env && *hold_env;
	unsetenv("TAM_OPEN_HOLD");

	int rc = open_target(target);
	if (hold)
		hold_text(rc);
	return rc;
}
