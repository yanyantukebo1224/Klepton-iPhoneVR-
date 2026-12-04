#define SDL_MAIN_USE_CALLBACKS 1
#include <SDL3/SDL.h>
#include <SDL3/SDL_main.h>
#import "KleptonIOS-Swift.h"

typedef struct {
    SDL_Window *window;
    SDL_Renderer *renderer;
    KLiOSSDLBridge *tracking;
} KLiOSSDLState;

SDL_AppResult SDL_AppInit(void **appstate, int argc, char *argv[]) {
    (void)argc; (void)argv;
    if (!SDL_Init(SDL_INIT_VIDEO | SDL_INIT_GAMEPAD)) {
        SDL_Log("SDL_Init failed: %s", SDL_GetError());
        return SDL_APP_FAILURE;
    }
    KLiOSSDLState *state = SDL_calloc(1, sizeof(*state));
    if (!state) return SDL_APP_FAILURE;
    state->tracking = [[KLiOSSDLBridge alloc] init];
    state->window = SDL_CreateWindow("Klepton iOS — mono viewer", 0, 0,
                                     SDL_WINDOW_FULLSCREEN | SDL_WINDOW_HIGH_PIXEL_DENSITY);
    if (!state->window) {
        SDL_Log("SDL_CreateWindow failed: %s", SDL_GetError());
        [state->tracking stop];
        SDL_free(state);
        return SDL_APP_FAILURE;
    }
    state->renderer = SDL_CreateRenderer(state->window, NULL);
    if (!state->renderer) {
        SDL_Log("SDL_CreateRenderer failed: %s", SDL_GetError());
        SDL_DestroyWindow(state->window);
        [state->tracking stop];
        SDL_free(state);
        return SDL_APP_FAILURE;
    }
    SDL_SetRenderVSync(state->renderer, 1);
    *appstate = state;
    return SDL_APP_CONTINUE;
}

SDL_AppResult SDL_AppEvent(void *appstate, SDL_Event *event) {
    (void)appstate;
    if (event->type == SDL_EVENT_QUIT) return SDL_APP_SUCCESS;
    return SDL_APP_CONTINUE;
}

SDL_AppResult SDL_AppIterate(void *appstate) {
    KLiOSSDLState *state = (KLiOSSDLState *)appstate;
    int width = 0, height = 0;
    SDL_GetRenderOutputSize(state->renderer, &width, &height);
    SDL_SetRenderDrawColor(state->renderer, 7, 10, 18, 255);
    SDL_RenderClear(state->renderer);

    // Monoscopic diagnostic viewer: a single render target, not SBS and not yet
    // the guest's eye texture. Optical landmarks are overlaid in camera space.
    SDL_SetRenderDrawColor(state->renderer, 70, 110, 150, 255);
    SDL_RenderLine(state->renderer, width * 0.5f, height * 0.08f,
                   width * 0.5f, height * 0.92f);
    SDL_RenderLine(state->renderer, width * 0.08f, height * 0.5f,
                   width * 0.92f, height * 0.5f);

    for (int side = 0; side < 2; ++side) {
        if (![state->tracking isHandTracked:side]) continue;
        const int count = (int)[state->tracking jointCount:side];
        SDL_SetRenderDrawColor(state->renderer,
                               side == 0 ? 70 : 255,
                               side == 0 ? 220 : 170,
                               side == 0 ? 255 : 80, 255);
        for (int i = 0; i < count; ++i) {
            float nx = [state->tracking jointX:side index:i];
            float ny = [state->tracking jointY:side index:i];
            if (nx < 0.0f || nx > 1.0f || ny < 0.0f || ny > 1.0f) continue;
            SDL_FRect marker = { nx * width - 4.0f, ny * height - 4.0f, 8.0f, 8.0f };
            SDL_RenderFillRect(state->renderer, &marker);
        }
    }
    SDL_RenderPresent(state->renderer);
    return SDL_APP_CONTINUE;
}

void SDL_AppQuit(void *appstate, SDL_AppResult result) {
    (void)result;
    KLiOSSDLState *state = (KLiOSSDLState *)appstate;
    if (!state) return;
    [state->tracking stop];
    if (state->renderer) SDL_DestroyRenderer(state->renderer);
    if (state->window) SDL_DestroyWindow(state->window);
    SDL_free(state);
}
