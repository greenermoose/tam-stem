#define _POSIX_C_SOURCE 200809L

#include "sensors.h"

#include <dirent.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <tam_parse.h>

int tam_meter_read_stat(const tam_meter_sensors_t *s, tam_meter_stat_t *out)
{
    if (!s || !out) return -1;
    memset(out, 0, sizeof(*out));

    char *path = tam_path_join(s->proc_root, "stat");
    if (!path) return -1;
    FILE *f = fopen(path, "r");
    free(path);
    if (!f) return -1;

    char line[1024];
    while (fgets(line, sizeof(line), f)) {
        if (strncmp(line, "cpu ", 4) == 0) {
            unsigned long long u, n, sy, id, io, ir, si, st;
            int count = sscanf(line + 4, "%llu %llu %llu %llu %llu %llu %llu %llu",
                               &u, &n, &sy, &id, &io, &ir, &si, &st);
            if (count >= 4) {
                unsigned long long total = u + n + sy + id;
                if (count >= 5) total += io;
                if (count >= 6) total += ir;
                if (count >= 7) total += si;
                if (count >= 8) total += st;
                /* Linux already includes guest time in user and nice. */

                unsigned long long idle_total = id + (count >= 5 ? io : 0);
                out->total = total;
                out->busy = (total > idle_total) ? (total - idle_total) : 0;
            }
        } else if (strncmp(line, "intr ", 5) == 0) {
            sscanf(line + 5, "%llu", &out->intr);
        } else if (strncmp(line, "ctxt ", 5) == 0) {
            sscanf(line + 5, "%llu", &out->ctxt);
        }
    }
    fclose(f);
    return 0;
}

static bool read_process(FILE *f, tam_meter_proc_tick_t *item)
{
    char buf[2048];
    if (!fgets(buf, sizeof buf, f)) return false;

    char *open_p = strchr(buf, '(');
    char *close_p = strrchr(buf, ')');
    if (!open_p || !close_p || close_p <= open_p) return false;

    if (close_p[1] != ' ') return false;
    /* Fields 14, 15 and 22 follow the parenthesized name. */
    char *save = NULL;
    char *field = strtok_r(close_p + 2, " ", &save);
    uint64_t user = 0, system = 0, started = 0;
    int n;
    for (n = 3; field && n <= 22; n++, field = strtok_r(NULL, " ", &save)) {
        if (n != 14 && n != 15 && n != 22) continue;
        uint64_t *dest = n == 14 ? &user : n == 15 ? &system : &started;
        if (tam_parse_u64(field, strlen(field), 10, TAM_PARSE_NEWLINE, dest)) break;
    }
    if (n != 23 || user > UINT64_MAX - system) return false;

    item->ticks = user + system;
    item->started = started;
    size_t len = close_p - open_p - 1;
    if (len >= sizeof item->comm) len = sizeof item->comm - 1;
    memcpy(item->comm, open_p + 1, len);
    item->comm[len] = 0;
    return true;
}

double tam_meter_read_self_cpu_seconds(const tam_meter_sensors_t *s)
{
    char *path = s ? tam_path_join(s->proc_root, "self/stat") : NULL;
    if (!path) return 0;
    FILE *f = fopen(path, "r");
    free(path);
    if (!f) return 0;
    tam_meter_proc_tick_t item;
    bool ok = read_process(f, &item);
    fclose(f);
    long hz = sysconf(_SC_CLK_TCK);
    return ok ? (double)item.ticks / (hz > 0 ? hz : 100) : 0;
}

int tam_meter_read_ticks(const tam_meter_sensors_t *s, tam_meter_ticks_t *out)
{
    if (!s || !out) return -1;
    out->items = NULL;
    out->count = 0;
    out->capacity = 0;

    DIR *d = opendir(s->proc_root);
    if (!d) return -1;
    int root = dirfd(d);
    if (root < 0) { closedir(d); return -1; }

    struct dirent *ent;
    while ((ent = readdir(d)) != NULL) {
        if (ent->d_name[0] < '0' || ent->d_name[0] > '9') continue;
        char *end;
        long pid = strtol(ent->d_name, &end, 10);
        if (*end || pid <= 0 || pid > INT_MAX) continue;

        char path[32];
        snprintf(path, sizeof path, "%ld/stat", pid);
        int fd = openat(root, path, O_RDONLY | O_CLOEXEC);
        if (fd < 0) continue;
        FILE *f = fdopen(fd, "r");
        if (!f) { close(fd); continue; }
        tam_meter_proc_tick_t item = {.pid = (int)pid};
        bool ok = read_process(f, &item);
        fclose(f);
        if (!ok) continue;

        if (out->count == out->capacity) {
            size_t cap = out->capacity ? 2 * out->capacity : 64;
            void *items = realloc(out->items, cap * sizeof(*out->items));
            if (!items) {
                closedir(d);
                tam_meter_free_ticks(out);
                return -1;
            }
            out->items = items;
            out->capacity = cap;
        }
        out->items[out->count++] = item;
    }
    closedir(d);
    return 0;
}

void tam_meter_free_ticks(tam_meter_ticks_t *ticks)
{
    if (ticks && ticks->items) {
        free(ticks->items);
        ticks->items = NULL;
        ticks->count = 0;
        ticks->capacity = 0;
    }
}


static int by_pid(const void *a, const void *b)
{
    const tam_meter_proc_tick_t *x = a, *y = b;
    return (x->pid > y->pid) - (x->pid < y->pid);
}

size_t meter_rank(tam_meter_ticks_t *old, tam_meter_ticks_t *now,
                  meter_rank_t *top, size_t limit, bool live)
{
    size_t j = 0, count = 0;
    if (!limit) return 0;
    if (old->count > 1) qsort(old->items, old->count, sizeof *old->items, by_pid);
    if (now->count > 1) qsort(now->items, now->count, sizeof *now->items, by_pid);
    for (size_t i = 0; i < now->count; i++) {
        const tam_meter_proc_tick_t *p = &now->items[i];
        while (j < old->count && old->items[j].pid < p->pid) j++;
        bool matched = j < old->count && old->items[j].pid == p->pid &&
                       old->items[j].started == p->started;
        unsigned long long delta = counter_delta(p->ticks, matched ? old->items[j].ticks : 0);
        if (!live && (!matched || !delta)) continue;

        /* Keep the best few in descending order, lower PID first on ties. */
        size_t pos = 0;
        while (pos < count && top[pos].delta >= delta) pos++;
        if (pos == limit) continue;
        if (count < limit) count++;
        memmove(top + pos + 1, top + pos, (count - pos - 1) * sizeof *top);
        top[pos] = (meter_rank_t){p, delta};
    }
    return count;
}
