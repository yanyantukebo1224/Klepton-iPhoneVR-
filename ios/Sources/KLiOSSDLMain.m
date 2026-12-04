#include <SDL3/SDL.h>
#include <SDL3/SDL_main.h>
#import "KleptonIOS-Swift.h"

typedef struct {
    SDL_Window *window;
    SDL_Renderer *renderer;
    KLiOSSDLBridge *tracking;
} KLiOSSDLState;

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
        if (event.type == SDL_EVENT_FINGER_DOWN || event.type == SDL_EVENT_FINGER_MOTION) {
            [state->tracking setSimulatorTouchWithX:event.tfinger.x y:event.tfinger.y];
        }
        if (event.type == SDL_EVENT_KEY_DOWN || event.type == SDL_EVENT_KEY_UP) {
            const bool pressed = event.type == SDL_EVENT_KEY_DOWN;
            if (event.key.repeat) continue;
            switch (event.key.key) {
                case SDLK_q: [state->tracking setSimulatorButtonWithHand:0 bit:0x00000100 pressed:pressed]; break;
                case SDLK_w: [state->tracking setSimulatorButtonWithHand:0 bit:0x00000200 pressed:pressed]; break;
                case SDLK_a: [state->tracking setSimulatorButtonWithHand:1 bit:0x00000001 pressed:pressed]; break;
                case SDLK_s: [state->tracking setSimulatorButtonWithHand:1 bit:0x00000002 pressed:pressed]; break;
                default: break;
            }
        }
    }

    [state->tracking refreshRuntimeInputs];
    int width = 0, height = 0;
    SDL_GetRenderOutputSize(state->renderer, &width, &height);
    SDL_SetRenderDrawColor(state->renderer, 7, 10, 18, 255);
    SDL_RenderClear(state->renderer);

    // Normal runtime view intentionally draws no tracking landmarks or HUD.
    // The game owns the full display; diagnostic details belong on the loading
    // screen or behind an explicit debug gesture, never over the rendered scene.
    SDL_SetRenderDrawColor(state->renderer, 0, 0, 0, 255);
    SDL_RenderClear(state->renderer);

    SDL_SetWindowTitle(state->window, [state->tracking statusText].UTF8String);
    SDL_RenderPresent(state->renderer);
}

static bool KLiOSHandleAppEvent(void *userdata, SDL_Event *event) {
    KLiOSSDLState *state = (KLiOSSDLState *)userdata;
    if (!state) return true;
    switch (event->type) {
        case SDL_EVENT_WILL_ENTER_BACKGROUND:
        case SDL_EVENT_TERMINATING:
        case SDL_EVENT_LOW_MEMORY:
            [state->tracking stop];
            return false;
        case SDL_EVENT_DID_ENTER_BACKGROUND:
        case SDL_EVENT_WILL_ENTER_FOREGROUND:
            return false;
        case SDL_EVENT_DID_ENTER_FOREGROUND:
            [state->tracking resumeTracking];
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

    KLiOSSDLState *state = SDL_calloc(1, sizeof(*state));
    if (!state) return 2;
    state->tracking = [[KLiOSSDLBridge alloc] init];
    state->window = SDL_CreateWindow("Klepton iOS — mono viewer", 640, 480,
                                     SDL_WINDOW_FULLSCREEN | SDL_WINDOW_HIGH_PIXEL_DENSITY);
    if (!state->window) {
        SDL_Log("SDL_CreateWindow failed: %s", SDL_GetError());
        [state->tracking stop];
        SDL_free(state);
        return 3;
    }
    state->renderer = SDL_CreateRenderer(state->window, NULL);
    if (!state->renderer) {
        SDL_Log("SDL_CreateRenderer failed: %s", SDL_GetError());
        SDL_DestroyWindow(state->window);
        [state->tracking stop];
        SDL_free(state);
        return 4;
    }

    SDL_SetEventFilter(KLiOSHandleAppEvent, state);
    if (!SDL_SetiOSAnimationCallback(state->window, 1, KLiOSShowFrame, state)) {
        SDL_Log("SDL_SetiOSAnimationCallback failed: %s", SDL_GetError());
        [state->tracking stop];
        SDL_DestroyRenderer(state->renderer);
        SDL_DestroyWindow(state->window);
        SDL_free(state);
        return 5;
    }

    // iOS owns the run loop. SDL invokes KLiOSShowFrame from its animation callback.
    return 0;
}
