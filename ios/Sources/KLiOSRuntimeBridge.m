#import "KLiOSRuntimeBridge.h"

#ifndef KL_ENABLE_RUNTIME
#define KL_ENABLE_RUNTIME 0
#endif

#if KL_ENABLE_RUNTIME
#include "kl_app.h"
#include "kl_ovrp.h"
#include "kl_hand_tracking.h"
#include "kl_view_mtl.h"
#endif

void KLiOSRuntimeSetHeadPose(KLiOSPose7 p, double t) {
#if KL_ENABLE_RUNTIME
    kl_ovrp_set_head_pose_time(t);
    kl_ovrp_set_head_pose(p.px, p.py, p.pz, p.qx, p.qy, p.qz, p.qw);
#else
    (void)p; (void)t;
#endif
}

void KLiOSRuntimeSetControllerPose(int hand, KLiOSPose7 p) {
#if KL_ENABLE_RUNTIME
    if (hand < 0 || hand > 1) return;
    kl_ovrp_set_hand_pose(hand, p.px, p.py, p.pz,
                          p.qx, p.qy, p.qz, p.qw);
#else
    (void)hand; (void)p;
#endif
}

int KLiOSRuntimePublishHandSnapshot(int hand, const float *jointXYZConfidence,
    uint32_t jointCount, double monotonicTime, int tracked) {
#if KL_ENABLE_RUNTIME
    return kl_hand_tracking_publish(hand, jointXYZConfidence,
                                    (size_t)jointCount, monotonicTime, tracked);
#else
    (void)hand; (void)jointXYZConfidence; (void)jointCount;
    (void)monotonicTime; (void)tracked;
    return 0;
#endif
}

void KLiOSRuntimeSetControllerInput(int hand, uint32_t buttons,
    uint32_t touches, float indexTrigger, float handTrigger,
    float stickX, float stickY) {
#if KL_ENABLE_RUNTIME
    if (hand < 0 || hand > 1) return;
    kl_ovrp_set_controller_input(hand, buttons, touches, indexTrigger,
                                 handTrigger, stickX, stickY);
#else
    (void)hand; (void)buttons; (void)touches; (void)indexTrigger;
    (void)handTrigger; (void)stickX; (void)stickY;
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
    return -9001;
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

int KLiOSRuntimeAttachMetalLayer(void *layer) {
#if KL_ENABLE_RUNTIME
    return kl_viewmtl_start(layer);
#else
    (void)layer;
    return 0;
#endif
}

int KLiOSRuntimePresentMetal(int width, int height) {
#if KL_ENABLE_RUNTIME
    return kl_viewmtl_present(width, height);
#else
    (void)width; (void)height;
    return 0;
#endif
}

void KLiOSRuntimeStopMetal(void) {
#if KL_ENABLE_RUNTIME
    kl_viewmtl_stop();
#endif
}


void KLiOSRuntimeStopGuest(void) {
#if KL_ENABLE_RUNTIME
    kl_app_guest_stop();
    kl_viewmtl_stop();
#endif
}
