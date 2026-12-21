#define _GNU_SOURCE
#define SDL_MAIN_HANDLED
#include <SDL3/SDL.h>
#include <SDL3/SDL_main.h>
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <unwind.h>

/* Odin's Linux trace backend calls execinfo, which Android added in API 33. */
struct trace_buffer {
    void **frames;
    int count, capacity;
};

static _Unwind_Reason_Code collect_frame(struct _Unwind_Context *context, void *arg) {
    struct trace_buffer *trace = arg;
    if (trace->count == trace->capacity)
        return _URC_END_OF_STACK;
    uintptr_t pc = _Unwind_GetIP(context);
    if (pc)
        trace->frames[trace->count++] = (void *)pc;
    return _URC_NO_REASON;
}

__attribute__((visibility("hidden"))) int backtrace(void **frames, int size) {
    if (size <= 0)
        return 0;
    struct trace_buffer trace = {frames, 0, size};
    _Unwind_Backtrace(collect_frame, &trace);
    return trace.count;
}

/* trace.resolve frees the table and all its strings with one free(). */
__attribute__((visibility("hidden"))) char **backtrace_symbols(void *const *frames, int size) {
    enum { LINE = 256 };
    if (size <= 0)
        return NULL;
    char **lines = calloc((size_t)size, sizeof(char *) + LINE);
    if (!lines)
        return NULL;
    char *text = (char *)(lines + size);
    for (int i = 0; i < size; i++) {
        Dl_info info;
        lines[i] = text;
        if (dladdr(frames[i], &info) && info.dli_fname)
            snprintf(text, LINE, "%s(+0x%zx)", info.dli_fname,
                     (size_t)((uintptr_t)frames[i] - (uintptr_t)info.dli_fbase));
        else
            snprintf(text, LINE, "%p", frames[i]);
        text += LINE;
    }
    return lines;
}

/* The Android entry package initializes the Odin runtime before app.main. */
extern int wn_odin_main(int argc, char **argv);

SDL_DECLSPEC int SDL_main(int argc, char **argv) {
    return wn_odin_main(argc, argv);
}
