#define SDL_MAIN_HANDLED
#include <SDL3/SDL.h>
#include <SDL3/SDL_main.h>

/* The Android entry package initializes the Odin runtime before app.main. */
extern int wn_odin_main(int argc, char **argv);

SDL_DECLSPEC int SDL_main(int argc, char **argv) {
    return wn_odin_main(argc, argv);
}
