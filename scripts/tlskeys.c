// Raises Bionic's 128-key pthread TLS limit for processes that register more thread_locals than
// that (this app: 131). Keys are virtual; one real key holds each thread's value table and runs
// every registered destructor at thread exit. Shipped only as an LD_PRELOAD for opencode-rune.
#define _GNU_SOURCE
#include <pthread.h>
#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>

#define MAX_KEYS 2048

typedef struct {
    void *values[MAX_KEYS];
} ThreadValues;

static void (*key_dtor[MAX_KEYS])(void *);
static int key_live[MAX_KEYS];
static int next_key = 1;
static pthread_key_t real_key;
static int ready;

static int (*real_create)(pthread_key_t *, void (*)(void *));
static int (*real_delete)(pthread_key_t);
static void *(*real_get)(pthread_key_t);
static int (*real_set)(pthread_key_t, const void *);

static void run_dtors(void *p) {
    ThreadValues *tv = p;
    if (!tv) return;
    for (int pass = 0; pass < PTHREAD_DESTRUCTOR_ITERATIONS; pass++) {
        int any = 0;
        for (int i = 1; i < MAX_KEYS; i++) {
            void *value = tv->values[i];
            if (value && key_live[i] && key_dtor[i]) {
                tv->values[i] = NULL;
                key_dtor[i](value);
                any = 1;
            }
        }
        if (!any) break;
    }
    real_set(real_key, NULL);
    free(tv);
}

static ThreadValues *values_for_this_thread(void) {
    ThreadValues *tv = real_get(real_key);
    if (!tv) {
        tv = calloc(1, sizeof *tv);
        if (tv) real_set(real_key, tv);
    }
    return tv;
}

__attribute__((constructor)) static void init(void) {
    real_create = dlsym(RTLD_NEXT, "pthread_key_create");
    real_delete = dlsym(RTLD_NEXT, "pthread_key_delete");
    real_get = dlsym(RTLD_NEXT, "pthread_getspecific");
    real_set = dlsym(RTLD_NEXT, "pthread_setspecific");
    ready = real_create && real_delete && real_get && real_set;
    if (ready) real_create(&real_key, run_dtors);
}

__attribute__((visibility("default"))) int pthread_key_create(pthread_key_t *key, void (*dtor)(void *)) {
    if (!ready) return 11;
    int k = next_key++;
    if (k >= MAX_KEYS) return 11;
    key_live[k] = 1;
    key_dtor[k] = dtor;
    *key = (pthread_key_t)k;
    return 0;
}

__attribute__((visibility("default"))) int pthread_key_delete(pthread_key_t key) {
    if (!ready || key <= 0 || key >= MAX_KEYS) return 22;
    key_live[key] = 0;
    key_dtor[key] = NULL;
    return 0;
}

__attribute__((visibility("default"))) void *pthread_getspecific(pthread_key_t key) {
    if (!ready || key <= 0 || key >= MAX_KEYS) return NULL;
    ThreadValues *tv = real_get(real_key);
    return tv ? tv->values[key] : NULL;
}

__attribute__((visibility("default"))) int pthread_setspecific(pthread_key_t key, const void *value) {
    if (!ready || key <= 0 || key >= MAX_KEYS) return 22;
    /* A NULL value for every key is the common case at thread exit; don't allocate then. */
    ThreadValues *tv = real_get(real_key);
    if (!tv) {
        if (!value) return 0;
        tv = values_for_this_thread();
        if (!tv) return 12;
    }
    tv->values[key] = (void *)value;
    return 0;
}
