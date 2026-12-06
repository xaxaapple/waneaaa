#ifndef HV_TEST_ALLOC_H
#define HV_TEST_ALLOC_H
#include <stddef.h>
#include <stdint.h>
#include <sys/mman.h>

/* Guest memory must come from mmap, never malloc: on Android 11+ every heap pointer carries a tag in its
   top byte (TBI / MTE readiness), and tests use host addresses as guest physical addresses. */
static inline void *hv_test_alloc(size_t n) {
    size_t over = n + 65536;
    uint8_t *p = mmap(NULL, over, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (p == MAP_FAILED) return NULL;
    return (void *)(((uintptr_t)p + 65535) & ~(uintptr_t)65535);
}
#endif
