#include <SDL3/SDL.h>
#include <SDL3/SDL_main.h>
#import "KleptonIOS-Swift.h"

typedef struct {
    SDL_Window *window;
    SDL_Renderer *renderer;
    KLiOSSDLBridge *tracking;
} KLiOSSDLState;

static KLiOSSDLState *gState = NULL;

static void KLiOSShowFrame(void *userdata) {
    KLiOSSDLState *state = (KLiOSSDLState *)userdata;
    if (!state || !state->renderer) return;

    SDL_Event event;
    while (SDL_PollEvent(&event)) {
        if (event.type == SDL_EVENT_QUIT ||
            event.type == SDL_EVENT_WINDOW_CLOSE_REQUESTED) {
            [state->tracking stop];
            return;
        }
    }

    int width = 0, height = 0;
    SDL_GetRenderOutputSize(state->renderer, &width, &height);
    SDL_SetRenderDrawColor(state->renderer, 7, 10, 18, 255);
    SDL_RenderClear(state->renderer);

    // Monoscopic diagnostic viewer: one render target, not SBS and not yet
    // the guest's eye texture. Vision landmarks are drawn in camera space.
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

    SDL_SetWindowTitle(state->window, [state->tracking statusText].UTF8String);
    SDL_RenderPresent(state->renderer);
}

static bool KLiOSHandleAppEvent(void *userdata, SDL_Event *event) {
    KLiOSSDLState *state = (KLiOSSDLState *)userdata;
    if (!state) return true;
    switch (event->type) {
        case SDL_EVENT_WILL_ENTER_BACKGROUND:
        case SDL_EVENT_DID_ENTER_BACKGROUND:
            [state->tracking stop];
            return false;
        case SDL_EVENT_WILL_ENTER_FOREGROUND:
        case SDL_EVENT_DID_ENTER_FOREGROUND:
            [state->tracking resumeTracking];
            return false;
        case SDL_EVENT_TERMINATING:
            [state->tracking stop];
            return false;
        case SDL_EVENT_LOW_MEMORY:
            // Release camera/vision resources; ARKit will be restarted on resume.
            [state->tracking stop];
            return false;
        default:
            return true;
    }
}

int main(int argc, char *argv[]) {
    (void)argc; (void)argv;
    if (!SDL_Init(SDL_INIT_VIDEO | SDL_INIT_GAMEPAD)) {
        SDL_Log("SDL_Init failed: %s", SDL_GetError());
        return 1;
    }

    gState = SDL_calloc(1, sizeof(*gState));
    if (!gState) return 2;
    gState->tracking = [[KLiOSSDLBridge alloc] init];
    gState->window = SDL_CreateWindow("Klepton iOS — mono viewer", 640, 480,
                                      SDL_WINDOW_FULLSCREEN | SDL_WINDOW_HIGH_PIXEL_DENSITY);
    if (!gState->window) {
        SDL_Log("SDL_CreateWindow failed: %s", SDL_GetError());
        [gState->tracking stop];
        SDL_free(gState);
        gState = NULL;
        return 3;
    }
    gState->renderer = SDL_CreateRenderer(gState->window, NULL);
    if (!gState->renderer) {
        SDL_Log("SDL_CreateRenderer failed: %s", SDL_GetError());
        SDL_DestroyWindow(gState->window);
        [gState->tracking stop];
        SDL_free(gState);
        gState = NULL;
        return 4;
    }

    SDL_SetEventFilter(KLiOSHandleAppEvent, gState);
    if (!SDL_SetiOSAnimationCallback(gState->window, 1, KLiOSShowFrame, gState)) {
        SDL_Log("SDL_SetiOSAnimationCallback failed: %s", SDL_GetError());
        [gState->tracking stop];
        SDL_DestroyRenderer(gState->renderer);
        SDL_DestroyWindow(gState->window);
        SDL_free(gState);
        gState = NULL;
        return 5;
    }

    // iOS owns the run loop. SDL invokes KLiOSShowFrame from its animation callback.
    return 0;
}
