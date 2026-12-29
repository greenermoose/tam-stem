#include "stats.h"

#include <stdlib.h>
#include <string.h>

static int compare_double(const void *a, const void *b)
{
    double da = *(const double *)a;
    double db = *(const double *)b;
    if (da < db) return -1;
    if (da > db) return 1;
    return 0;
}

int tam_meter_calc_stats(double *samples, size_t count, tam_meter_stats_t *out)
{
    if (!samples || count == 0 || !out) return -1;
    memset(out, 0, sizeof(*out));
    out->count = count;

    double sum = 0.0;
    double min_v = samples[0];
    double max_v = samples[0];

    for (size_t i = 0; i < count; i++) {
        double v = samples[i];
        sum += v;
        if (v < min_v) min_v = v;
        if (v > max_v) max_v = v;
    }

    out->min = min_v;
    out->max = max_v;
    out->mean = sum / (double)count;

    qsort(samples, count, sizeof(double), compare_double);

    if (count % 2 == 1) {
        out->median = samples[count / 2];
    } else {
        out->median = (samples[(count / 2) - 1] + samples[count / 2]) / 2.0;
    }

    return 0;
}
