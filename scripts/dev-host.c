#define _GNU_SOURCE
#include <SDL3/SDL.h>
#include <dlfcn.h>
#include <errno.h>
#include <limits.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// Stable C boundary: the window, renderer and native callback trampoline survive
// a reload. Each Odin library owns and shuts down its own runtime and state.
typedef int (*AppRun)(int, char **, int);
typedef void (*AppInit)(void);
static SDL_Window *window;
static SDL_Renderer *renderer;
static void *module, *next_module;
static AppRun run, next_run;
static const char *manifest;
static char loaded[PATH_MAX];
static atomic_int dialogs;
static atomic_int dialog_results;
enum HostPhase { STOPPING = 1, CLEANUP = 2, FORCING_EXIT = 4 };
static atomic_uint phase;
static Uint64 next_poll;
static atomic_bool published;
enum ReloadGate { RELOAD_BUSY, RELOAD_READY };
enum ReloadAction { KEEP_RUNNING, RELOAD_APP, STOP_APP };
enum DialogKind { DIALOG_OPEN_ONE, DIALOG_OPEN_MANY, DIALOG_SAVE };

static void stop(int sig) {
    (void)sig;
    atomic_fetch_or(&phase, STOPPING);
}

static bool stop_requested(void) {
    return atomic_load(&phase) & STOPPING;
}

void wn_dev_begin_cleanup(void) {
    if (atomic_fetch_or(&phase, CLEANUP) & FORCING_EXIT) {
        _exit(1);
    }
}

bool wn_dev_resume(void) {
    unsigned from = atomic_load(&phase);
    while (from == CLEANUP) {
        if (atomic_compare_exchange_weak(&phase, &from, 0)) {
            return true;
        }
    }
    return from == 0;
}

// Closing the session pipe requests a stop, even if the watcher was killed.
// The deadline is for reaching cleanup, not for finishing it.
static int watch_watcher(void *data) {
    char byte;
    ssize_t n;
    do {
        n = read(STDIN_FILENO, &byte, 1);
        if (n > 0) {
            atomic_store(&published, true);
            SDL_Event wake = {.type = SDL_EVENT_USER};
            SDL_PushEvent(&wake);
        }
    } while (n > 0 || (n < 0 && errno == EINTR));
    stop(0);
    SDL_Delay(*(const int *)data);
    unsigned from = STOPPING;
    if (atomic_compare_exchange_strong(&phase, &from, STOPPING | FORCING_EXIT)) {
        _exit(1);
    }
    return 0;
}

// Xlib cannot survive losing its server: restarting the compositor takes
// Xwayland with it, and the default handler prints "XIO: fatal IO error" and
// exits 1. Exit with EX_TEMPFAIL instead, so just dev can tell display loss
// from a crash and start a new host once the display is back. _exit skips
// exit handlers that would run against workers still mid-frame.
enum { DISPLAY_LOST = 75 };
typedef int (*XIOErrorHandler)(void *);
typedef XIOErrorHandler (*SetXIOErrorHandler)(XIOErrorHandler);

static int display_lost(void *display) {
    (void)display;
    fputs("dev: lost the X display, restarting the host when it returns\n", stderr);
    _exit(DISPLAY_LOST);
}

// SDL loads libX11 itself; NOLOAD reuses that copy rather than linking one.
static void watch_display(void) {
    const char *driver = SDL_GetCurrentVideoDriver();
    if (!driver || strcmp(driver, "x11")) {
        return;
    }
    void *x11 = dlopen("libX11.so.6", RTLD_NOW | RTLD_NOLOAD);
    if (!x11) {
        return;
    }
    SetXIOErrorHandler set = (SetXIOErrorHandler)dlsym(x11, "XSetIOErrorHandler");
    if (set) {
        set(display_lost);
    }
    dlclose(x11);
}

// Same choices as the app (sdlrl/saturation.odin create_view_renderer).
static SDL_Renderer *create_view_renderer(SDL_Window *target, const char *driver) {
    const char *hint = SDL_GetHint(SDL_HINT_RENDER_DRIVER);
    if (hint && strcmp(hint, "gpu")) {
        return SDL_CreateRenderer(target, NULL);
    }
    if (!hint && driver && strcmp(driver, "gpu")) {
        SDL_Renderer *picked = SDL_CreateRenderer(target, driver);
        if (picked) {
            return picked;
        }
    }
    // Same as the app (sdlrl/saturation.odin): prefer the integrated GPU.
    SDL_SetHint(SDL_HINT_RENDER_GPU_LOW_POWER, "1");
    SDL_PropertiesID props = SDL_CreateProperties();
    SDL_SetStringProperty(props, SDL_PROP_RENDERER_CREATE_NAME_STRING, "gpu");
    SDL_SetPointerProperty(props, SDL_PROP_RENDERER_CREATE_WINDOW_POINTER, target);
    SDL_SetBooleanProperty(props, SDL_PROP_RENDERER_CREATE_GPU_SHADERS_SPIRV_BOOLEAN, true);
    SDL_SetBooleanProperty(props, SDL_PROP_RENDERER_CREATE_GPU_SHADERS_MSL_BOOLEAN, true);
    SDL_SetBooleanProperty(props, SDL_PROP_RENDERER_CREATE_GPU_SHADERS_DXIL_BOOLEAN, true);
    SDL_Renderer *result = SDL_CreateRendererWithProperties(props);
    SDL_DestroyProperties(props);
    return result ? result : SDL_CreateRenderer(target, NULL);
}

SDL_Window *wn_dev_window(int width, int height, const char *title, const char *driver,
                          SDL_Renderer **out) {
    if (!window) {
        if (!SDL_Init(SDL_INIT_VIDEO)) {
            return NULL;
        }
        window = SDL_CreateWindow(title, width, height,
                                  SDL_WINDOW_RESIZABLE | SDL_WINDOW_HIGH_PIXEL_DENSITY);
        if (window) {
            renderer = create_view_renderer(window, driver);
            watch_display();
            fprintf(stderr, "dev: window=%u\n", SDL_GetWindowID(window));
        }
    }
    *out = renderer;
    return window;
}

void wn_dev_wait_dialogs(void) {
    while (atomic_load(&dialogs)) {
        if (stop_requested()) {
            exit(0);
        }
        SDL_PumpEvents();
        SDL_Delay(10);
    }
}

struct Dialog {
    SDL_DialogFileCallback callback;
};

static void dialog_done(void *data, const char *const *files, int filter) {
    struct Dialog *dialog = data;
    atomic_fetch_add(&dialog_results, 1);
    dialog->callback(NULL, files, filter);
    free(dialog);
    // The module callback has returned before its code may be unloaded.
    atomic_fetch_sub(&dialogs, 1);
}

void wn_dev_dialogs_consumed(int count) {
    atomic_fetch_sub(&dialog_results, count);
}

void wn_dev_dialog(enum DialogKind kind, SDL_DialogFileCallback callback, const char *name) {
    struct Dialog *dialog = malloc(sizeof(*dialog));
    if (!dialog) {
        atomic_fetch_add(&dialog_results, 1);
        callback(NULL, NULL, -1);
        return;
    }
    dialog->callback = callback;
    atomic_fetch_add(&dialogs, 1);
    if (kind == DIALOG_SAVE) {
        SDL_ShowSaveFileDialog(dialog_done, dialog, window, NULL, 0, name);
    } else {
        SDL_ShowOpenFileDialog(dialog_done, dialog, window, NULL, 0, NULL,
                               kind == DIALOG_OPEN_MANY);
    }
}

// Each part borrows app state for one call on the UI thread. Only this
// host keeps a pointer into a part across frames.
struct Part {
    void *handle, *api;
    char attempted[PATH_MAX];
    char active[PATH_MAX];
};
static struct Part layout, motion;

void *wn_dev_layout(void) {
    return layout.api;
}
void *wn_dev_motion(void) {
    return motion.api;
}

static void close_part(struct Part *part) {
    if (part->handle) {
        dlclose(part->handle);
        unlink(part->active);
    }
    part->handle = part->api = NULL;
}

static void load_part(FILE *file, struct Part *part, const char *symbol) {
    char path[PATH_MAX];
    if (!fgets(path, sizeof(path), file))
        return;
    path[strcspn(path, "\r\n")] = 0;
    if (!path[0] || !strcmp(path, part->attempted))
        return;
    snprintf(part->attempted, sizeof(part->attempted), "%s", path);
    void *candidate = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!candidate) {
        fprintf(stderr, "dev: load failed: %s\n", dlerror());
        return;
    }
    void *(*get_api)(void) = dlsym(candidate, symbol);
    void *api = get_api ? get_api() : NULL;
    if (!api) {
        fprintf(stderr, "dev: missing %s\n", symbol);
        dlclose(candidate);
        return;
    }
    // A replacement host needs the current manifest after X display loss.
    close_part(part);
    snprintf(part->active, sizeof(part->active), "%s", path);
    part->handle = candidate;
    part->api = api;
    fprintf(stderr, "dev: reloaded %s, window=%u\n", symbol, SDL_GetWindowID(window));
}

// Called on the UI thread, between frames. Link a candidate first, so a
// broken library cannot take down the working session.
enum ReloadAction wn_dev_reload(enum ReloadGate gate) {
    if (stop_requested()) {
        return STOP_APP;
    }
    if (gate == RELOAD_BUSY || atomic_load(&dialogs) || atomic_load(&dialog_results)) {
        return KEEP_RUNNING;
    }
    if (next_module) {
        return RELOAD_APP;
    }
    Uint64 now = SDL_GetTicks();
    if (!atomic_exchange(&published, false) && now < next_poll) {
        return KEEP_RUNNING;
    }
    next_poll = now + 200;
    FILE *file = fopen(manifest, "r");
    if (!file) {
        return KEEP_RUNNING;
    }
    char path[sizeof(loaded)];
    if (!fgets(path, sizeof(path), file)) {
        fclose(file);
        return KEEP_RUNNING;
    }
    path[strcspn(path, "\r\n")] = 0;
    // The first line identifies the exact app ABI for both following lines.
    if (path[0] && strcmp(path, loaded) == 0) {
        load_part(file, &layout, "wn_layout_api");
        load_part(file, &motion, "wn_motion_api");
        fclose(file);
        return KEEP_RUNNING;
    }
    fclose(file);
    static char attempted[PATH_MAX];
    if (!path[0] || !strcmp(path, attempted))
        return KEEP_RUNNING;
    snprintf(attempted, sizeof(attempted), "%s", path);
    void *candidate = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!candidate) {
        fprintf(stderr, "dev: load failed: %s\n", dlerror());
        return KEEP_RUNNING;
    }
    AppRun entry = (AppRun)dlsym(candidate, "wn_app_run");
    AppInit init = (AppInit)dlsym(candidate, "_odin_entry_point");
    AppInit fini = (AppInit)dlsym(candidate, "_odin_exit_point");
    if (!entry || !init || !fini) {
        fprintf(stderr, "dev: missing app entry points\n");
        dlclose(candidate);
        return KEEP_RUNNING;
    }
    init();
    snprintf(loaded, sizeof(loaded), "%s", path);
    next_module = candidate;
    next_run = entry;
    return RELOAD_APP;
}

int main(int argc, char **argv) {
    bool supervised = argc > 1 && strcmp(argv[1], "--watcher") == 0;
    if (argc < 2 + supervised) {
        return 1;
    }
    signal(SIGHUP, stop);
    signal(SIGINT, stop);
    signal(SIGTERM, stop);
    if (supervised) {
        static int grace_ms = 10000;
        SDL_Thread *watchdog = SDL_CreateThread(watch_watcher, "dev-watchdog", &grace_ms);
        if (!watchdog) {
            fprintf(stderr, "dev: cannot watch the session pipe: %s\n", SDL_GetError());
            return 1;
        }
        SDL_DetachThread(watchdog);
        argv[1] = argv[0];
        argv++;
        argc--;
    }
    manifest = argv[1];
    // just dev sets this when the previous host lost its X display. Wait for
    // the server to accept connections again, on X11 only, so SDL cannot fall
    // through to KMSDRM while the compositor is down.
    if (getenv("WN_DEV_AWAIT_DISPLAY")) {
        unsetenv("WN_DEV_AWAIT_DISPLAY");
        SDL_SetHint(SDL_HINT_VIDEO_DRIVER, "x11");
        fprintf(stderr, "dev: waiting for the X display\n");
        while (!SDL_Init(SDL_INIT_VIDEO)) {
            if (stop_requested()) {
                return 0;
            }
            SDL_Delay(500);
        }
    }
    if (wn_dev_reload(RELOAD_READY) != RELOAD_APP) {
        return 1;
    }
    // Keep argv[0] beside the packaged helpers, as in a normal app launch.
    argv[1] = argv[0];
    int generation = 0;
    for (;;) {
        module = next_module;
        run = next_run;
        next_module = NULL;
        char path[sizeof(loaded)];
        snprintf(path, sizeof(path), "%s", loaded);
        int reload = run(argc - 1, argv + 1, generation++);
        wn_dev_begin_cleanup();
        ((AppInit)dlsym(module, "_odin_exit_point"))();
        dlclose(module);
        close_part(&layout);
        close_part(&motion);
        // Libraries live in just dev's session directory, one per build.
        unlink(path);
        if (!reload || !next_module || !wn_dev_resume()) {
            break;
        }
        fprintf(stderr, "dev: reloaded, window=%u\n", SDL_GetWindowID(window));
    }
    if (next_module) {
        ((AppInit)dlsym(next_module, "_odin_exit_point"))();
        dlclose(next_module);
    }
    SDL_DestroyRenderer(renderer);
    SDL_DestroyWindow(window);
    SDL_Quit();
    return 0;
}
