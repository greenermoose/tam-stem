#pragma once

void failf(const char *fmt, ...);
int tool_exists(const char *name);
int run_foreground(char *const argv[]);
int run_printer(char *const argv[]);
void hold_text(int rc);
int run_pipeline(char *const first[], char *const second[]);
int detach_spawn(char *const argv[]);
int run_terminal(char *const argv[]);
int run_tool(const char *tool, const char *target);
int run_either(const char *tool, const char *target);
int run_editor(const char *target);
int is_url(const char *s);
char *file_url_path(const char *url);
int file_is_text(const char *path, const char *mime);
char *file_mime(const char *path);
const char *extension(const char *path);
int is_archive_ext(const char *ext);
int is_archive_mime(const char *mime);
int is_graphical(void);
