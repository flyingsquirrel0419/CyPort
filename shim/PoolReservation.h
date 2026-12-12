#ifndef CYPORT_POOL_RESERVATION_H
#define CYPORT_POOL_RESERVATION_H

#include <errno.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <sys/mman.h>
#include <sys/types.h>

typedef struct { void *p; uintptr_t end; } MSMapRet; /* returned in x0 / x1 */
typedef void *(*MSPoolMapFn)(void *, size_t, int, int, int, off_t);

static inline MSMapRet MSPoolMappedRange(void *p, size_t actualSize) {
    return (MSMapRet){p, p == MAP_FAILED ? 0 : (uintptr_t)p + actualSize};
}

/* False means retry via the bounded mapper. Always report the real end;
 * never send a recognized pool through the legacy partial-map path. */
static inline bool MSPoolTryFull(MSPoolMapFn map, size_t requested, int prot, int flags,
                                 int fd, off_t off, bool allowCompact, MSMapRet *result) {
    void *p = map(NULL, requested, prot, flags, fd, off);
    if (p == MAP_FAILED && errno == ENOMEM && allowCompact) return false;
    *result = MSPoolMappedRange(p, requested);
    return true;
}

#endif
