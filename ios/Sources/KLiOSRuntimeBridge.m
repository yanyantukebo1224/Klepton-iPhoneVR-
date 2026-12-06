#import "KLiOSRuntimeBridge.h"

#ifndef KL_ENABLE_RUNTIME
#define KL_ENABLE_RUNTIME 0
#endif

#if KL_ENABLE_RUNTIME
#include "kl_app.h"
#include "kl_ovrp.h"
#include "kl_hand_tracking.h"
#include "kl_ios_sbs.h"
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
    return kl_ios_sbs_start(layer);
#else
    (void)layer;
    return 0;
#endif
}

int KLiOSRuntimePresentMetal(int width, int height) {
#if KL_ENABLE_RUNTIME
    return kl_ios_sbs_present(width, height);
#else
    (void)width; (void)height;
    return 0;
#endif
}

void KLiOSRuntimeStopMetal(void) {
#if KL_ENABLE_RUNTIME
    kl_ios_sbs_stop();
#endif
}

int KLiOSRuntimeHasStereoFrame(void) {
#if KL_ENABLE_RUNTIME
    return kl_ios_sbs_has_frame();
#else
    return 0;
#endif
}


void KLiOSRuntimeStopGuest(void) {
#if KL_ENABLE_RUNTIME
    kl_ios_sbs_stop();
    kl_app_guest_stop();
#endif
}

#pragma mark - QuestCraft / Pojlib iOS host services

static NSString *KLiOSQuestCraftRoot(void) {
    NSURL *documents = [[[NSFileManager defaultManager]
        URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask] firstObject];
    return [[documents URLByAppendingPathComponent:@"QuestCraft" isDirectory:YES] path];
}

NSString *KLiOSQuestCraftRootPath(void) {
    return KLiOSQuestCraftRoot();
}

NSString * _Nullable KLiOSQuestCraftResolvePath(NSString *relativePath) {
    if (relativePath.length == 0 || [relativePath hasPrefix:@"/"] ||
        [relativePath containsString:@"\\\\"]) return nil;
    NSArray<NSString *> *parts = [relativePath pathComponents];
    for (NSString *part in parts) {
        if ([part isEqualToString:@".."] || [part isEqualToString:@"."]) return nil;
    }
    NSString *root = KLiOSQuestCraftRoot();
    NSString *candidate = [[root stringByAppendingPathComponent:relativePath] stringByStandardizingPath];
    NSString *prefix = [root stringByAppendingString:@"/"];
    if (![candidate hasPrefix:prefix]) return nil;
    return candidate;
}

int KLiOSQuestCraftPrepare(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *root = KLiOSQuestCraftRoot();
    NSArray<NSString *> *directories = @[
        @"", @"assets", @"assets/indexes", @"assets/objects",
        @"libraries", @"versions", @"instances", @"mods",
        @"resourcepacks", @"saves", @"logs", @"runtime", @"tmp"
    ];
    NSError *error = nil;
    for (NSString *relative in directories) {
        NSString *path = relative.length ? [root stringByAppendingPathComponent:relative] : root;
        if (![fm createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:&error]) {
            NSLog(@"[QuestCraft] directory setup failed: %@", error);
            return (int)(error.code ?: -1);
        }
    }
    return 0;
}

int KLiOSQuestCraftWriteFile(NSString *relativePath, NSData *data) {
    NSString *path = KLiOSQuestCraftResolvePath(relativePath);
    if (!path || !data) return -1;
    NSString *parent = [path stringByDeletingLastPathComponent];
    NSError *error = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:parent
        withIntermediateDirectories:YES attributes:nil error:&error]) return (int)error.code;
    if (![data writeToFile:path options:NSDataWritingAtomic error:&error]) return (int)error.code;
    return 0;
}

NSData * _Nullable KLiOSQuestCraftReadFile(NSString *relativePath) {
    NSString *path = KLiOSQuestCraftResolvePath(relativePath);
    return path ? [NSData dataWithContentsOfFile:path] : nil;
}

void KLiOSQuestCraftLog(NSString *message) {
    NSLog(@"[QuestCraft] %@", message ?: @"");
}
