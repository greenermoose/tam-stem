#include <tam.h>
#include <sys/wait.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>

#include "open.h"

/* A tool ran that prints and ends, so its text is all there is to see. */
static int printed = 0;

void failf(const char *fmt, ...)
{
	va_list ap;
	fputs("tam-open: ", stderr);
	va_start(ap, fmt);
	vfprintf(stderr, fmt, ap);
	va_end(ap);
	fputc('\n', stderr);
}

/* Whether execvp would find `name` (libtam's lookup, which matches it). */
int tool_exists(const char *name)
{
	char *path;

	if (!name || !*name)
		return 0;
	path = tam_which(name);
	free(path);
	return path != NULL;
}

/* Run a terminal tool on our terminal and wait: libtam gives it default
 * signals and keeps Ctrl+C for the tool alone. 127 when it cannot start. */
int run_foreground(char *const argv[])
{
	int code;

	if (tam_run_foreground((const char *const *)argv, &code) < 0) {
		failf("could not start %s: %s", argv[0], strerror(errno));
		return 127;
	}
	return code;
}

/* The same for a tool that prints and ends. */
int run_printer(char *const argv[])
{
	printed = 1;
	return run_foreground(argv);
}

/* The caller (tam-file) draws over the terminal when we end. If it asked,
 * keep a reason or a printed result on the screen until Enter. The terminal
 * reads lines here; '\r' is for a tool that left it otherwise. */
void hold_text(int rc)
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
	signal(SIGPIPE, SIG_DFL);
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

static int wait_child(pid_t pid)
{
	int status;
	while (waitpid(pid, &status, 0) < 0) {
		if (errno == EINTR)
			continue;
		failf("waitpid: %s", strerror(errno));
		return 127;
	}
	return exit_code(status);
}

/* first | second on our terminal, as run_foreground does for one tool:
 * Ctrl+C reaches the pipeline, not tam-open. */
int run_pipeline(char *const first[], char *const second[])
{
	int fd[2];
	pid_t p1, p2;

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
	int first_rc = wait_child(p1);
	int second_rc = p2 > 0 ? wait_child(p2) : 127;
	sigaction(SIGINT, &old_int, NULL);
	sigaction(SIGQUIT, &old_quit, NULL);
	if (p2 < 0)
		return 127;
	/* Leaving the pager early ends the writer with SIGPIPE: no failure. */
	if (first_rc != 0 && first_rc != 128 + SIGPIPE)
		return first_rc;
	return second_rc;
}

/* Start a graphical tool detached (its own session, /dev/null streams,
 * none of our descriptors). A tool that cannot start is reported. */
int detach_spawn(char *const argv[])
{
	if (tam_spawn_detached((const char *const *)argv) < 0) {
		failf("could not start %s: %s", argv[0], strerror(errno));
		return 127;
	}
	return 0;
}

/* Whether someone sees what a terminal tool shows here. */
static int have_terminal(void)
{
	return isatty(STDIN_FILENO) || isatty(STDOUT_FILENO);
}

/* Run a terminal viewer or editor where it can be seen. On the desktop
 * with no terminal of our own (opened by another program), it gets a new
 * terminal window through tam-launch-tui. */
int run_terminal(char *const argv[])
{
	char *window[12];
	int i;

	if (!is_graphical() || have_terminal())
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

int run_tool(const char *tool, const char *target)
{
	char *argv[3];

	argv[0] = (char *)tool;
	argv[1] = (char *)target;
	argv[2] = NULL;
	return run_terminal(argv);
}

/* For our tools that show themselves as text or in a window. In a terminal
 * they decide, by where they run and what started us. Without one they need a
 * window. */
int run_either(const char *tool, const char *target)
{
	const char *wayland = getenv("WAYLAND_DISPLAY");
	char *argv[] = { (char *)tool, "--gui", "--", (char *)target, NULL };

	if (have_terminal() || !wayland || !*wayland)
		return run_tool(tool, target);
	return detach_spawn(argv);
}

/* tam-edit shows itself as text or in a window. With options of the user's
 * own in EDITOR it gets those instead. */
static bool either(char *const argv[], int words)
{
	const char *base = strrchr(argv[0], '/');

	return words == 1 && !strcmp(base ? base + 1 : argv[0], "tam-edit");
}

int run_editor(const char *target)
{
	const char *editor_env = getenv("EDITOR");
	char *copy = NULL;
	char *argv[9];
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
				int rc = either(argv, i) ? run_either(argv[0], target) :
					run_terminal(argv);
				free(copy);
				return rc;
			}
			free(copy);
		}
	}
	if (tool_exists("tam-edit"))
		return run_either("tam-edit", target);
	argv[0] = "micro";
	argv[1] = (char *)target;
	argv[2] = NULL;
	if (!tool_exists(argv[0])) {
		failf("no text editor found: install tam-edit/micro or set EDITOR");
		return 127;
	}
	return run_terminal(argv);
}
