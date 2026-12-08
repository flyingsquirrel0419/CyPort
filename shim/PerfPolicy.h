// Portable decisions shared by the iOS shim and the host tests.
#ifndef CYPORT_PERF_POLICY_H
#define CYPORT_PERF_POLICY_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define MS_PERF_MIB ((size_t)1048576)

static inline bool MSPerfCanProbe(bool hot, bool memoryKnown, size_t available) {
    return !hot && (!memoryKnown || available >= 512 * MS_PERF_MIB);
}

static inline bool MSPerfShouldRelieve(bool warning, size_t available, double now,
                                      double last, double gap) {
    return (warning || (available > 0 && available < 640 * MS_PERF_MIB))
        && (last <= 0 || now - last >= gap);
}

static inline double MSPerfNextReliefGap(size_t freed, double gap) {
    if (freed >= 16 * MS_PERF_MIB) return 3;
    return gap >= 30 ? 60 : gap * 2;
}

#endif
