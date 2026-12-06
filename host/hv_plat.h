#ifndef HV_PLAT_H
#define HV_PLAT_H
/* Platform layer: the few things the engine takes from the host OS.
   Apple: mach_absolute_time (24 MHz). Linux/Android arm64: the architected
   counter, read directly from EL0 (Linux allows CNTVCT_EL0 / CNTFRQ_EL0). */
#include <stdint.h>

#ifdef __APPLE__
#include <TargetConditionals.h>
#include <mach/mach_time.h>
#define HV_HZ 24000000ull
static inline uint64_t hv_now(void) { return mach_absolute_time(); }
#else
#ifndef TARGET_OS_IPHONE
#define TARGET_OS_IPHONE 0
#endif
#ifndef TARGET_OS_OSX
#define TARGET_OS_OSX 0
#endif
static inline uint64_t hv_now(void) {
    uint64_t v;
    __asm__ volatile("isb\n\tmrs %0, cntvct_el0" : "=r"(v)::"memory");
    return v;
}
static inline uint64_t hv_host_hz(void) {
    uint64_t f;
    __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(f));
    return f;
}
#define HV_HZ hv_host_hz()
#endif

#include <pthread.h>
#include <time.h>
/* Timed wait of a relative duration, and the cond init that goes with it. */
#ifdef __APPLE__
static inline void hv_cond_init(pthread_cond_t *cv) { pthread_cond_init(cv, NULL); }
static inline void hv_cond_wait_rel(pthread_cond_t *cv, pthread_mutex_t *mu, const struct timespec *rel) {
    pthread_cond_timedwait_relative_np(cv, mu, rel);
}
#else
static inline void hv_cond_init(pthread_cond_t *cv) {
    pthread_condattr_t a;
    pthread_condattr_init(&a);
    pthread_condattr_setclock(&a, CLOCK_MONOTONIC);
    pthread_cond_init(cv, &a);
    pthread_condattr_destroy(&a);
}
static inline void hv_cond_wait_rel(pthread_cond_t *cv, pthread_mutex_t *mu, const struct timespec *rel) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    t.tv_sec += rel->tv_sec;
    t.tv_nsec += rel->tv_nsec;
    if (t.tv_nsec >= 1000000000L) { t.tv_sec++; t.tv_nsec -= 1000000000L; }
    pthread_cond_timedwait(cv, mu, &t);
}
#endif

/* CPU time used by the calling thread, in seconds (stats only). */
static inline double hv_thread_cpu_seconds(void) {
    struct timespec t;
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t);
    return (double)t.tv_sec + (double)t.tv_nsec / 1e9;
}

#ifndef __APPLE__
/* names winvm.c uses for the display-layer lock, mapped to plain pthreads */
typedef pthread_mutex_t os_unfair_lock;
#define OS_UNFAIR_LOCK_INIT PTHREAD_MUTEX_INITIALIZER
#define os_unfair_lock_lock(l) pthread_mutex_lock(l)
#define os_unfair_lock_unlock(l) pthread_mutex_unlock(l)
typedef void *CFTypeRef;
#define CFRetain(x) (x)
#define CFRelease(x) ((void)(x))
#endif

/* host ticks in n microseconds / seconds */
#define HV_US(n) ((uint64_t)(n) * HV_HZ / 1000000ull)

#endif
