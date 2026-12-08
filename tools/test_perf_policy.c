#include <assert.h>
#include <stdio.h>
#include "../shim/PerfPolicy.h"

int main(void) {
    assert(!MSPerfCanProbe(true, true, 900 * MS_PERF_MIB));
    assert(!MSPerfCanProbe(false, true, 0));
    assert(!MSPerfCanProbe(false, true, 511 * MS_PERF_MIB));
    assert(MSPerfCanProbe(false, true, 512 * MS_PERF_MIB));
    assert(MSPerfCanProbe(false, false, 0));

    assert(!MSPerfShouldRelieve(false, 0, 100, 0, 3));
    assert(!MSPerfShouldRelieve(false, 640 * MS_PERF_MIB, 100, 0, 3));
    assert(MSPerfShouldRelieve(false, 639 * MS_PERF_MIB, 100, 0, 3));
    assert(MSPerfShouldRelieve(true, 1200 * MS_PERF_MIB, 100, 0, 3));
    for (int i = 0; i < 20; i++)
        assert(!MSPerfShouldRelieve(true, 1200 * MS_PERF_MIB, 100 + i / 100.0, 100, 6));
    assert(!MSPerfShouldRelieve(false, 88 * MS_PERF_MIB, 105.99, 100, 6));
    assert(MSPerfShouldRelieve(false, 88 * MS_PERF_MIB, 106, 100, 6));
    assert(MSPerfNextReliefGap(0, 3) == 6);
    assert(MSPerfNextReliefGap(15 * MS_PERF_MIB, 6) == 12);
    assert(MSPerfNextReliefGap(0, 48) == 60);
    assert(MSPerfNextReliefGap(16 * MS_PERF_MIB, 60) == 3);

    puts("Performance policy checks passed");
    return 0;
}
