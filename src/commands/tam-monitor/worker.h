#pragma once
#include <signal.h>
#include <tam_display.h>
#include <tam_vt.h>

struct report { int ready, code, syserr; char message[160]; };
enum worker_mode {
    MODE_PREVIEW,
    MODE_KEEP,
    MODE_BLANK
};

struct worker_args {
    enum worker_mode mode;
    unsigned card;
    const char *keep;
    const char *const *blank_connectors;
    size_t blank_count;
    unsigned seconds;
    bool verify_cfb;
    struct tam_console_fb cfb;
    bool enable_socket;
};

void monitor_worker(int control, struct tam_vt vt, const struct worker_args *w,
    const sigset_t *mask);
bool extract_card_prefix(const char *name, unsigned *card_out);
bool supervisor_active(const char *sock_path);
int open_supervisor_listener(unsigned vt_number, char *sock_path, size_t path_cap);
bool supervisor_socket_path(unsigned vt_number, char *out, size_t cap, bool create_dir);
