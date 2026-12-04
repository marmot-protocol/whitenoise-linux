#define main dev_host_main
#include "../scripts/dev-host.c"
#undef main
#include <assert.h>
#include <sys/wait.h>

static void check_watcher(bool responsive) {
    int fds[2];
    assert(pipe(fds) == 0);
    pid_t pid = fork();
    assert(pid >= 0);
    close(fds[1]);
    if (pid == 0) {
        alarm(3);
        assert(dup2(fds[0], STDIN_FILENO) == STDIN_FILENO);
        close(fds[0]);
        int grace_ms = 250;
        SDL_Thread *watchdog = SDL_CreateThread(watch_watcher, "watcher-test", &grace_ms);
        assert(watchdog);
        if (responsive) {
            while (wn_dev_reload(RELOAD_BUSY) != STOP_APP) SDL_Delay(1);
            wn_dev_cleanup(true);
        }
        SDL_WaitThread(watchdog, NULL);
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
    check_watcher(true);
    check_watcher(false);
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
    stopping = 1;
    assert(wn_dev_reload(RELOAD_BUSY) == STOP_APP);
    return 0;
}
