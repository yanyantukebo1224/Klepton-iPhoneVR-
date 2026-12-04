#import "KLiOSRuntimeBridge.h"
#include <stdint.h>

#ifndef KL_ENABLE_RUNTIME
#define KL_ENABLE_RUNTIME 0
#endif

#if KL_ENABLE_RUNTIME
#include "kl_app.h"
#include "kl_ovrp.h"
#endif

void KLiOSRuntimeSetHeadPose(KLiOSPose7 p, double t) {
#if KL_ENABLE_RUNTIME
    kl_ovrp_set_head_pose_time(t);
    kl_ovrp_set_head_pose(p.px, p.py, p.pz, p.qx, p.qy, p.qz, p.qw);
#else
    (void)p; (void)t;
#endif
}

void KLiOSRuntimeSetController(int hand, KLiOSControllerPacket packet) {
#if KL_ENABLE_RUNTIME
    if (hand < 0 || hand > 1) return;
    if (packet.hasPose) {
        kl_ovrp_set_hand_pose(hand,
            packet.pose.px, packet.pose.py, packet.pose.pz,
            packet.pose.qx, packet.pose.qy, packet.pose.qz, packet.pose.qw);
    }
    kl_ovrp_set_controller_input(hand, packet.buttons, packet.touches,
        packet.indexTrigger, packet.handTrigger, packet.stickX, packet.stickY);
#else
    (void)hand; (void)packet;
#endif
}

int KLiOSRuntimeBoot(NSString *resourcesPath, NSString *containerPath) {
#if KL_ENABLE_RUNTIME
    int rc = kl_app_configure(resourcesPath.fileSystemRepresentation,
                              containerPath.fileSystemRepresentation);
    if (rc != 0) return rc;
    rc = kl_app_boot();
    if (rc != 0) return rc;
    return kl_app_guest_start();
#else
    (void)resourcesPath; (void)containerPath;
    return -9001; // Runtime framework is not linked in this frontend-only build.
#endif
}

int KLiOSRuntimeGuestState(void) {
#if KL_ENABLE_RUNTIME
    return kl_app_guest_state();
#else
    return -9001;
#endif
}

const char *KLiOSRuntimeStatus(void) {
#if KL_ENABLE_RUNTIME
    return kl_app_status();
#else
    return "KL_ENABLE_RUNTIME=0: iOS runtime framework has not been built/linked";
#endif
}
