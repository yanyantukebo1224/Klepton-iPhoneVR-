#ifndef KL_HAND_TRACKING_H
#define KL_HAND_TRACKING_H

#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Backend-neutral hand sample seam.
 *
 * Input is 21 Vision landmarks in Klepton tracking space, ordered by
 * kl_hand_vision_joint. Coordinates are metres; confidence is [0, 1].
 * This module deliberately does not expose OVRPlugin ABI structs. The OVR
 * adapter must use the exact SDK revision's native layout and convert these
 * canonical samples at that boundary.
 */
#define KL_HAND_TRACKING_HAND_COUNT 2
#define KL_HAND_VISION_JOINT_COUNT 21
#define KL_HAND_OVR_LEGACY_BONE_COUNT 24

typedef enum kl_hand_vision_joint {
    KL_HAND_JOINT_WRIST = 0,
    KL_HAND_JOINT_THUMB_CMC,
    KL_HAND_JOINT_THUMB_MP,
    KL_HAND_JOINT_THUMB_IP,
    KL_HAND_JOINT_THUMB_TIP,
    KL_HAND_JOINT_INDEX_MCP,
    KL_HAND_JOINT_INDEX_PIP,
    KL_HAND_JOINT_INDEX_DIP,
    KL_HAND_JOINT_INDEX_TIP,
    KL_HAND_JOINT_MIDDLE_MCP,
    KL_HAND_JOINT_MIDDLE_PIP,
    KL_HAND_JOINT_MIDDLE_DIP,
    KL_HAND_JOINT_MIDDLE_TIP,
    KL_HAND_JOINT_RING_MCP,
    KL_HAND_JOINT_RING_PIP,
    KL_HAND_JOINT_RING_DIP,
    KL_HAND_JOINT_RING_TIP,
    KL_HAND_JOINT_LITTLE_MCP,
    KL_HAND_JOINT_LITTLE_PIP,
    KL_HAND_JOINT_LITTLE_DIP,
    KL_HAND_JOINT_LITTLE_TIP
} kl_hand_vision_joint;

typedef struct kl_hand_joint {
    float position[3];
    float confidence;
} kl_hand_joint;

typedef struct kl_hand_quat {
    float x, y, z, w;
} kl_hand_quat;

typedef struct kl_hand_tracking_snapshot {
    int is_tracked;
    int hand;                 /* 0 = left, 1 = right */
    double timestamp;         /* monotonic seconds */
    float hand_confidence;
    float palm_width_metres;
    kl_hand_joint joints[KL_HAND_VISION_JOINT_COUNT];

    /*
     * World-space segment frames, not yet OVR-local bone rotations.
     * +Y follows the bone segment; the palm frame resolves roll.
     * The OVR adapter is responsible for bind-pose and parent-space conversion.
     */
    kl_hand_quat world_bone_frames[KL_HAND_OVR_LEGACY_BONE_COUNT];
    float world_bone_positions[KL_HAND_OVR_LEGACY_BONE_COUNT][3];
    uint32_t valid_bone_mask;

    /* Finger order: thumb, index, middle, ring, little. */
    float pinch_strength[5];
    uint32_t pinch_mask;
} kl_hand_tracking_snapshot;

/*
 * joint_xyzc is 21 contiguous records of {x, y, z, confidence}.
 * A null pointer, wrong count, invalid hand, or non-finite timestamp is rejected.
 * tracked=0 publishes a cleared/lost-tracking sample.
 */
int kl_hand_tracking_publish(int hand, const float *joint_xyzc,
                             size_t joint_count, double timestamp, int tracked);

/* Returns 1 for a valid, fresh sample; 0 for absent/stale/invalid data. */
int kl_hand_tracking_read(int hand, double now, double max_age,
                          kl_hand_tracking_snapshot *out);
void kl_hand_tracking_clear(int hand);
int kl_hand_tracking_default_snapshot(int hand, kl_hand_tracking_snapshot *out);

/* Deterministic host-side regression test. */
int kl_hand_tracking_selftest(FILE *log);

#ifdef __cplusplus
}
#endif
#endif
