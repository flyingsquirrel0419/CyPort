#include "../../shim/PoolReservation.h"
#include <assert.h>

static const size_t requested = (size_t)8 << 30;
static const size_t actual = (size_t)512 << 20;
static void *const base = (void *)(uintptr_t)0x12328c000ULL;
static int failure;

static void *fake_map(void *addr, size_t len, int prot, int flags, int fd, off_t off) {
    assert(addr == NULL && len == requested && prot == PROT_NONE);
    assert(flags == MAP_PRIVATE && fd == -1 && off == 0);
    if (!failure) return base;
    errno = failure;
    return MAP_FAILED;
}

int main(void) {
    MSMapRet result;
    assert(MSPoolTryFull(fake_map, requested, PROT_NONE, MAP_PRIVATE, -1, 0, true, &result));
    assert(result.p == base && result.end == (uintptr_t)base + requested);

    failure = ENOMEM;
    assert(!MSPoolTryFull(fake_map, requested, PROT_NONE, MAP_PRIVATE, -1, 0, true, &result));
    result = MSPoolMappedRange(base, actual);
    assert(result.end == (uintptr_t)base + actual);
    assert((uintptr_t)0x14f28bff0ULL > result.end);

    assert(MSPoolTryFull(fake_map, requested, PROT_NONE, MAP_PRIVATE, -1, 0, false, &result));
    assert(result.p == MAP_FAILED && result.end == 0 && errno == ENOMEM);

    failure = EINVAL;
    assert(MSPoolTryFull(fake_map, requested, PROT_NONE, MAP_PRIVATE, -1, 0, true, &result));
    assert(result.p == MAP_FAILED && result.end == 0 && errno == EINVAL);
}
