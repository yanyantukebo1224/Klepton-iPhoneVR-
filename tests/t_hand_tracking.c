#include "kl_hand_tracking.h"

#include <stdio.h>

int main(void) {
    return kl_hand_tracking_selftest(stderr) ? 0 : 1;
}
