#define main dev_host_main
#include "../scripts/dev-host.c"
#undef main
#include <assert.h>
#include <sys/wait.h>

enum StopCase { ACTIVE_HANG, SLOW_CLEANUP, CLEANUP_UNDERWAY, RELOCK_RENDER_HANG };

static void check_watcher(enum StopCase scenario) {
    bool responsive = scenario == SLOW_CLEANUP || scenario == CLEANUP_UNDERWAY;
    int fds[2];
    assert(pipe(fds) == 0);
    pid_t pid = fork();
    assert(pid >= 0);
    close(fds[1]);
    if (pid == 0) {
        alarm(3);
        assert(dup2(fds[0], STDIN_FILENO) == STDIN_FILENO);
        close(fds[0]);
        if (scenario == CLEANUP_UNDERWAY || scenario == RELOCK_RENDER_HANG) {
            wn_dev_begin_cleanup();
        }
        if (scenario == RELOCK_RENDER_HANG) {
            assert(wn_dev_resume());
        }
        int grace_ms = 250;
        SDL_Thread *watchdog = SDL_CreateThread(watch_watcher, "watcher-test", &grace_ms);
        assert(watchdog);
        if (scenario == SLOW_CLEANUP) {
            while (wn_dev_reload(RELOAD_BUSY) != STOP_APP)
                SDL_Delay(1);
            wn_dev_begin_cleanup();
        }
        SDL_WaitThread(watchdog, NULL);
        if (responsive) {
            assert(!wn_dev_resume());
        }
        _exit(0);
    }
    close(fds[0]);
    int status;
    assert(waitpid(pid, &status, 0) == pid);
    assert(WIFEXITED(status) && WEXITSTATUS(status) == (responsive ? 0 : 1));
}

static int callbacks;

static void result(void *data, const char *const *files, int filter) {
    (void)data;
    (void)files;
    (void)filter;
    assert(atomic_load(&dialogs) > 0);
    assert(atomic_load(&dialog_results) > 0);
    assert(wn_dev_reload(RELOAD_READY) == KEEP_RUNNING);
    callbacks++;
}

int main(void) {
    check_watcher(ACTIVE_HANG);
    check_watcher(SLOW_CLEANUP);
    check_watcher(CLEANUP_UNDERWAY);
    check_watcher(RELOCK_RENDER_HANG);
    atomic_store(&dialogs, 2);
    for (int i = 0; i < 2; i++) {
        struct Dialog *dialog = malloc(sizeof(*dialog));
        assert(dialog);
        dialog->callback = result;
        dialog_done(dialog, NULL, -1);
    }
    assert(callbacks == 2);
    assert(atomic_load(&dialogs) == 0);
    assert(wn_dev_reload(RELOAD_READY) == KEEP_RUNNING);
    wn_dev_dialogs_consumed(1);
    assert(wn_dev_reload(RELOAD_READY) == KEEP_RUNNING);
    wn_dev_dialogs_consumed(1);
    assert(atomic_load(&dialog_results) == 0);
    assert(wn_dev_reload(RELOAD_BUSY) == KEEP_RUNNING);
    stop(0);
    assert(wn_dev_reload(RELOAD_BUSY) == STOP_APP);
    return 0;
}
