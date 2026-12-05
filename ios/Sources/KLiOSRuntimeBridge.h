#import <Foundation/Foundation.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

typedef struct {
    float px, py, pz;
    float qx, qy, qz, qw;
} KLiOSPose7;

FOUNDATION_EXPORT void KLiOSRuntimeSetHeadPose(KLiOSPose7 pose, double monotonicTime);
FOUNDATION_EXPORT void KLiOSRuntimeSetControllerPose(int hand, KLiOSPose7 pose);
FOUNDATION_EXPORT int KLiOSRuntimePublishHandSnapshot(int hand,
    const float *jointXYZConfidence, uint32_t jointCount,
    double monotonicTime, int tracked);
FOUNDATION_EXPORT void KLiOSRuntimeSetControllerInput(int hand, uint32_t buttons,
    uint32_t touches, float indexTrigger, float handTrigger, float stickX, float stickY);
FOUNDATION_EXPORT int KLiOSRuntimeBoot(NSString *resourcesPath, NSString *containerPath);
FOUNDATION_EXPORT int KLiOSRuntimeGuestState(void);
FOUNDATION_EXPORT const char * _Nullable KLiOSRuntimeStatus(void);
FOUNDATION_EXPORT int KLiOSRuntimeAttachMetalLayer(void *metalLayer);
FOUNDATION_EXPORT int KLiOSRuntimePresentMetal(int width, int height);
FOUNDATION_EXPORT void KLiOSRuntimeStopMetal(void);
FOUNDATION_EXPORT int KLiOSRuntimeHasStereoFrame(void);
FOUNDATION_EXPORT void KLiOSRuntimeStopGuest(void);

NS_ASSUME_NONNULL_END
