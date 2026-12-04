#include "kl_hand_tracking.h"

#include <stdio.h>

int main(void) {
    if (!kl_hand_tracking_selftest(stderr)) return 1;

    for (int hand = 0; hand < KL_HAND_TRACKING_HAND_COUNT; ++hand) {
        kl_hand_tracking_snapshot bind;
        if (!kl_hand_tracking_default_snapshot(hand, &bind)) {
            fprintf(stderr, "hand tracking test: default bind sample failed for hand %d\n", hand);
            return 1;
        }
        if (bind.hand != hand || bind.valid_bone_mask != 0x00ffffffu ||
            bind.palm_width_metres <= 0.0f) {
            fprintf(stderr, "hand tracking test: incomplete OVR bind sample for hand %d\n", hand);
            return 1;
        }
    }
    fprintf(stderr, "hand tracking test: PASS (left/right bind samples)\n");
    return 0;
}
