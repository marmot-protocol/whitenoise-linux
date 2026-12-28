#define _GNU_SOURCE
#include "../app/helper_broker.h"
#include "../app/main_sandbox.h"

#include <assert.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;
extern void *__libc_malloc(size_t);
extern void *__libc_calloc(size_t, size_t);
extern void *__libc_realloc(void *, size_t);
extern void __libc_free(void *);

static pid_t app_pid;
static int *unsafe_calls;
static int (*real_lock)(pthread_mutex_t *);

static void note_call(void) {
    if (unsafe_calls && getpid() != app_pid) {
        __atomic_add_fetch(unsafe_calls, 1, __ATOMIC_SEQ_CST);
    }
}

void *malloc(size_t size) {
    note_call();
    return __libc_malloc(size);
}

void *calloc(size_t count, size_t size) {
    note_call();
    return __libc_calloc(count, size);
}

void *realloc(void *memory, size_t size) {
    note_call();
    return __libc_realloc(memory, size);
}

void free(void *memory) {
    note_call();
    __libc_free(memory);
}

int pthread_mutex_lock(pthread_mutex_t *mutex) {
    note_call();
    return real_lock ? real_lock(mutex) : 0;
}

int wn_main_sandbox_enter_launcher(void) {
    return 0;
}

int wn_main_sandbox_keep_exec(void) {
    return 0;
}

static int take_calls(void) {
    return __atomic_exchange_n(unsafe_calls, 0, __ATOMIC_SEQ_CST);
}

static int wait_exit(pid_t child) {
    int status;
    while (waitpid(child, &status, 0) < 0) {
        assert(errno == EINTR);
    }
    assert(WIFEXITED(status));
    return WEXITSTATUS(status);
}

static void expect_detector(void) {
    void *(*volatile allocate)(size_t) = malloc;
    static pthread_mutex_t mutex = PTHREAD_MUTEX_INITIALIZER;
    pid_t child = fork();
    assert(child >= 0);
    if (!child) {
        _exit(allocate(8) ? 0 : 1);
    }
    assert(wait_exit(child) == 0 && take_calls() == 1);
    child = fork();
    assert(child >= 0);
    if (!child) {
        _exit(pthread_mutex_lock(&mutex));
    }
    assert(wait_exit(child) == 0 && take_calls() == 1);
}

static int launch(const char *path, char *const arguments[]) {
    pid_t child = fork();
    assert(child >= 0);
    if (!child) {
        execve(path, arguments, environ);
        _exit(errno == EPERM ? 126 : 125);
    }
    return wait_exit(child);
}

int main(int argc, char **argv) {
    const char *name = strrchr(argv[0], '/');
    name = name ? name + 1 : argv[0];
    if (!strcmp(name, "wn-image")) {
        return argc == 1 ? 37 : 1;
    }
    alarm(30);
    app_pid = getpid();
    real_lock = (int (*)(pthread_mutex_t *))dlsym(RTLD_NEXT, "pthread_mutex_lock");
    assert(real_lock);
    unsafe_calls =
        mmap(NULL, sizeof *unsafe_calls, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS, -1, 0);
    assert(unsafe_calls != MAP_FAILED);
    expect_detector();

    char root[] = "/tmp/wn-broker-fork.XXXXXX", self[PATH_MAX], helper[PATH_MAX];
    assert(mkdtemp(root));
    ssize_t length = readlink("/proc/self/exe", self, sizeof self - 1);
    assert(length > 0);
    self[length] = '\0';
    snprintf(helper, sizeof helper, "%s/wn-image", root);
    int source = open(self, O_RDONLY | O_CLOEXEC);
    int copy = open(helper, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0700);
    assert(source >= 0 && copy >= 0);
    char bytes[16384];
    ssize_t count;
    while ((count = read(source, bytes, sizeof bytes)) > 0) {
        assert(write(copy, bytes, (size_t)count) == count);
    }
    assert(count == 0 && close(source) == 0 && close(copy) == 0);

    const char *paths[] = {helper};
    assert(wn_helpers_start(paths, 1, root) == 0);
    char *plain[] = {helper, NULL}, *foreign[] = {"/bin/sh", NULL};
    for (int i = 0; i < 20; ++i) {
        assert(launch(helper, plain) == 37);
        assert(launch("/bin/sh", foreign) == 126);
    }
    wn_helpers_stop();
    int calls = take_calls();
    assert(unlink(helper) == 0 && rmdir(root) == 0);
    if (calls) {
        fprintf(stderr, "broker children made %d malloc-family or pthread_mutex_lock calls\n",
                calls);
        return 1;
    }
    puts("broker children made no malloc-family or pthread_mutex_lock calls after fork");
    return 0;
}
