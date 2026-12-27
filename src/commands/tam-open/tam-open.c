#include <tam.h>
#include <tam_pager.h>
#include <tam_uni.h>

/* tam_which, tam_run_foreground and tam_spawn_detached: libtam 0.11.0. */
/* Built and tested against libtam 0.20.7 (libtam work/W36). */
#if TAM_VERSION_MAJOR == 0 && (TAM_VERSION_MINOR < 20 || \
    (TAM_VERSION_MINOR == 20 && TAM_VERSION_PATCH < 7))
#error "tam-open needs libtam 0.20.7 or later"
#endif

#include "version.h"

#include <magic.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>

#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>

static int want_edit = 0;
/* A tool ran that prints and ends, so its text is all there is to see. */
static int printed = 0;

static void failf(const char *fmt, ...)
{
	va_list ap;
	fputs("tam-open: ", stderr);
	va_start(ap, fmt);
	vfprintf(stderr, fmt, ap);
	va_end(ap);
	fputc('\n', stderr);
}

/* Whether execvp would find `name` (libtam's lookup, which matches it). */
static int tool_exists(const char *name)
{
	char *path;

	if (!name || !*name)
		return 0;
	path = tam_which(name);
	free(path);
	return path != NULL;
}

static char *lower_copy(const char *s)
{
	size_t n = strlen(s);
	char *out = malloc(n + 1);
	size_t i;
	if (!out)
		return NULL;
	for (i = 0; i < n; i++)
		out[i] = (char)tolower((unsigned char)s[i]);
	out[n] = '\0';
	return out;
}

static int is_graphical(void)
{
	const char *wayland = getenv("WAYLAND_DISPLAY");
	const char *display = getenv("DISPLAY");
	return (wayland && *wayland) || (display && *display);
}

static int is_url(const char *s)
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
static char *file_url_path(const char *url)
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

/* Run a terminal tool on our terminal and wait: libtam gives it default
 * signals and keeps Ctrl+C for the tool alone. 127 when it cannot start. */
static int run_foreground(char *const argv[])
{
	int code;

	if (tam_run_foreground((const char *const *)argv, &code) < 0) {
		failf("could not start %s: %s", argv[0], strerror(errno));
		return 127;
	}
	return code;
}

/* The same for a tool that prints and ends. */
static int run_printer(char *const argv[])
{
	printed = 1;
	return run_foreground(argv);
}

/* The caller (tam-file) draws over the terminal when we end. If it asked,
 * keep a reason or a printed result on the screen until Enter. The terminal
 * reads lines here; '\r' is for a tool that left it otherwise. */
static void hold_text(int rc)
{
	char c;

	if ((rc == 0 && !printed) || !isatty(STDIN_FILENO) ||
	    !isatty(STDERR_FILENO))
		return;
	fputs("\nPress Enter to return. ", stderr);
	while (read(STDIN_FILENO, &c, 1) == 1 && c != '\n' && c != '\r')
		;
}

/* A pipeline child: default signals, then exec; 127 when that fails. */
static void pipeline_child(char *const argv[], int from, int to)
{
	signal(SIGINT, SIG_DFL);
	signal(SIGQUIT, SIG_DFL);
	if (dup2(from, to) < 0)
		_exit(127);
	execvp(argv[0], argv);
	fprintf(stderr, "tam-open: %s: %s\n", argv[0], strerror(errno));
	_exit(127);
}

static int exit_code(int status)
{
	if (WIFEXITED(status))
		return WEXITSTATUS(status);
	if (WIFSIGNALED(status))
		return 128 + WTERMSIG(status);
	return 1;
}

/* first | second on our terminal, as run_foreground does for one tool:
 * Ctrl+C reaches the pipeline, not tam-open. */
static int run_pipeline(char *const first[], char *const second[])
{
	int fd[2];
	pid_t p1, p2;
	int status1 = 0, status2 = 0;
	struct sigaction ignore, old_int, old_quit;

	if (!second || !second[0])
		return run_printer(first);

	if (pipe2(fd, O_CLOEXEC) < 0) {
		failf("could not create pipe: %s", strerror(errno));
		return 127;
	}
	memset(&ignore, 0, sizeof(ignore));
	ignore.sa_handler = SIG_IGN;
	sigemptyset(&ignore.sa_mask);
	sigaction(SIGINT, &ignore, &old_int);
	sigaction(SIGQUIT, &ignore, &old_quit);

	p1 = fork();
	if (p1 == 0)
		pipeline_child(first, fd[1], STDOUT_FILENO);
	if (p1 < 0) {
		failf("could not start %s: %s", first[0], strerror(errno));
		close(fd[0]);
		close(fd[1]);
		sigaction(SIGINT, &old_int, NULL);
		sigaction(SIGQUIT, &old_quit, NULL);
		return 127;
	}
	p2 = fork();
	if (p2 == 0)
		pipeline_child(second, fd[0], STDIN_FILENO);
	close(fd[0]);
	close(fd[1]);
	if (p2 < 0)
		failf("could not start %s: %s", second[0], strerror(errno));
	while (waitpid(p1, &status1, 0) < 0 && errno == EINTR)
		;
	if (p2 > 0)
		while (waitpid(p2, &status2, 0) < 0 && errno == EINTR)
			;
	sigaction(SIGINT, &old_int, NULL);
	sigaction(SIGQUIT, &old_quit, NULL);
	if (p2 < 0)
		return 127;
	if (exit_code(status1) != 0)
		return exit_code(status1);
	return exit_code(status2);
}

/* Start a graphical tool detached (its own session, /dev/null streams,
 * none of our descriptors). A tool that cannot start is reported. */
static int detach_spawn(char *const argv[])
{
	if (tam_spawn_detached((const char *const *)argv) < 0) {
		failf("could not start %s: %s", argv[0], strerror(errno));
		return 127;
	}
	return 0;
}

/* Run a terminal viewer or editor where it can be seen. On the desktop
 * with no terminal of our own (opened by another program), it gets a new
 * terminal window through tam-launch-tui. */
static int run_terminal(char *const argv[])
{
	char *window[12];
	int i;

	if (!is_graphical() || isatty(STDIN_FILENO) || isatty(STDOUT_FILENO))
		return run_foreground(argv);
	if (!tool_exists("tam-launch-tui")) {
		failf("no terminal to show %s in: tam-launch-tui is missing",
		      argv[0]);
		return 127;
	}
	window[0] = "tam-launch-tui";
	for (i = 0; argv[i] && i < 10; i++)
		window[i + 1] = argv[i];
	window[i + 1] = NULL;
	return detach_spawn(window);
}

static int run_tool(const char *tool, const char *target)
{
	char *argv[3];

	argv[0] = (char *)tool;
	argv[1] = (char *)target;
	argv[2] = NULL;
	return run_terminal(argv);
}

static int run_editor(const char *target)
{
	const char *editor_env = getenv("EDITOR");
	char *copy = NULL;
	char *argv[8];
	int i = 0;
	char *token;

	if (editor_env && *editor_env) {
		copy = strdup(editor_env);
		if (copy) {
			for (token = strtok(copy, " \t"); token && i < 7; token = strtok(NULL, " \t"))
				argv[i++] = token;
			argv[i] = (char *)target;
			argv[i + 1] = NULL;
			if (i > 0 && tool_exists(argv[0])) {
				int rc = run_terminal(argv);
				free(copy);
				return rc;
			}
			free(copy);
		}
	}
	argv[0] = tool_exists("tam-edit") ? "tam-edit" : "micro";
	argv[1] = (char *)target;
	argv[2] = NULL;
	if (!tool_exists(argv[0])) {
		failf("no text editor found: install tam-edit/micro or set EDITOR");
		return 127;
	}
	return run_terminal(argv);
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

static int file_is_text(const char *path, const char *mime)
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

static char *file_mime(const char *path)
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

static char *lower_ext(const char *path)
{
	const char *dot = strrchr(path, '.');
	if (!dot || !dot[1])
		return strdup("");
	return lower_copy(dot + 1);
}

static int has_ext(const char *ext, const char *list)
{
	/* list is comma-separated */
	char *copy = strdup(list);
	char *tok;
	int found = 0;
	if (!copy)
		return 0;
	for (tok = strtok(copy, ","); tok; tok = strtok(NULL, ",")) {
		if (!strcmp(tok, ext)) {
			found = 1;
			break;
		}
	}
	free(copy);
	return found;
}

static int is_archive_ext(const char *ext)
{
	return has_ext(ext, "tar,gz,tgz,zip,zst,zstd,cpio,7z,xz,bz2,tbz2,lz,lrz");
}

static int is_archive_mime(const char *mime)
{
	if (!mime)
		return 0;
	return strstr(mime, "zip") || strstr(mime, "tar") || strstr(mime, "gzip") ||
	       strstr(mime, "x-7z") || strstr(mime, "x-cpio") || strstr(mime, "zstd") ||
	       strstr(mime, "x-xz") || strstr(mime, "x-bzip");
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
		return run_tool("tam-file", target);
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
		return run_tool("tam-dump", target);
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
	char *ext = NULL;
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
	ext = lower_ext(target);

	if (!strncasecmp(mime ? mime : "", "application/pdf", 15) || !strcmp(ext, "pdf")) {
		rc = open_pdf(target, graphical);
	} else if (!strncasecmp(mime ? mime : "", "image/", 6)) {
		rc = open_image(target, graphical);
	} else if (!strncasecmp(mime ? mime : "", "audio/", 6)) {
		rc = open_media(target, graphical, 0);
	} else if (!strncasecmp(mime ? mime : "", "video/", 6)) {
		rc = open_media(target, graphical, 1);
	} else if (!strncasecmp(mime ? mime : "", "text/html", 9) ||
	           !strcmp(ext, "html") || !strcmp(ext, "htm")) {
		if (graphical)
			rc = detach_browser(target);
		else
			rc = run_terminal_browser(target);
	} else if (is_archive_mime(mime) || is_archive_ext(ext)) {
		rc = open_archive(target);
	} else if (file_is_text(target, mime)) {
		if (!want_edit && tool_exists("tam-view"))
			rc = run_tool("tam-view", target);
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
	free(ext);
	return rc;
}

/* The programs we start may get another working directory, and a name
 * may look like an option: hand them an absolute path. */
static int open_local(const char *target, int graphical)
{
	char cwd[PATH_MAX];
	char path[PATH_MAX * 2];

	if (target[0] == '/' || !*target || !getcwd(cwd, sizeof(cwd)))
		return handle_target(target, graphical);
	snprintf(path, sizeof(path), "%s/%s", cwd, target);
	return handle_target(path, graphical);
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
