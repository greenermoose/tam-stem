#ifndef STATS_H
#define STATS_H

#include <stddef.h>

typedef struct {
    double min;
    double max;
    double mean;
    double median;
    size_t count;
} tam_meter_stats_t;

/* Sort the caller's samples in place to find the median. */
int tam_meter_calc_stats(double *samples, size_t count, tam_meter_stats_t *out);

#endif
