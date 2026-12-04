#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef struct {
    float px, py, pz;
    float qx, qy, qz, qw;
} KLiOSPose7;

typedef struct {
    uint32_t buttons;
    uint32_t touches;
    float indexTrigger;
    float handTrigger;
    float stickX;
    float stickY;
    int hasPose;
    KLiOSPose7 pose;
} KLiOSControllerPacket;

FOUNDATION_EXPORT void KLiOSRuntimeSetHeadPose(KLiOSPose7 pose, double monotonicTime);
FOUNDATION_EXPORT void KLiOSRuntimeSetController(int hand, KLiOSControllerPacket packet);
FOUNDATION_EXPORT int KLiOSRuntimeBoot(NSString *resourcesPath, NSString *containerPath);
FOUNDATION_EXPORT int KLiOSRuntimeGuestState(void);
FOUNDATION_EXPORT const char * _Nullable KLiOSRuntimeStatus(void);

NS_ASSUME_NONNULL_END
