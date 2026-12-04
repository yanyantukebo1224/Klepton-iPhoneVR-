#include "kl_hand_tracking.h"

#include <math.h>
#include <pthread.h>
#include <string.h>

#define KL_HAND_CONFIDENCE_MIN 0.15f

typedef struct vec3 { float x, y, z; } vec3;
typedef struct basis3 { vec3 x, y, z; } basis3;

static pthread_mutex_t g_hand_lock = PTHREAD_MUTEX_INITIALIZER;
static kl_hand_tracking_snapshot g_hands[KL_HAND_TRACKING_HAND_COUNT];

static vec3 v3(float x, float y, float z) { return (vec3){x, y, z}; }
static vec3 sub3(vec3 a, vec3 b) { return v3(a.x-b.x, a.y-b.y, a.z-b.z); }
static vec3 mul3(vec3 a, float s) { return v3(a.x*s, a.y*s, a.z*s); }
static float dot3(vec3 a, vec3 b) { return a.x*b.x + a.y*b.y + a.z*b.z; }
static vec3 cross3(vec3 a, vec3 b) {
    return v3(a.y*b.z-a.z*b.y, a.z*b.x-a.x*b.z, a.x*b.y-a.y*b.x);
}
static float length3(vec3 a) { return sqrtf(dot3(a, a)); }
static int normalize3(vec3 *a) {
    float n = length3(*a);
    if (!isfinite(n) || n < 1.0e-5f) return 0;
    *a = mul3(*a, 1.0f/n);
    return 1;
}
static float clamp01(float x) {
    return x < 0.0f ? 0.0f : (x > 1.0f ? 1.0f : x);
}
static vec3 joint_position(const kl_hand_tracking_snapshot *s, int i) {
    return v3(s->joints[i].position[0], s->joints[i].position[1],
              s->joints[i].position[2]);
}
static int joint_valid(const kl_hand_tracking_snapshot *s, int i) {
    return i >= 0 && i < KL_HAND_VISION_JOINT_COUNT &&
           s->joints[i].confidence >= KL_HAND_CONFIDENCE_MIN;
}

static kl_hand_quat quat_from_basis(basis3 b) {
    /* Matrix columns are the local +X, +Y and +Z axes in tracking space. */
    float m00=b.x.x, m01=b.y.x, m02=b.z.x;
    float m10=b.x.y, m11=b.y.y, m12=b.z.y;
    float m20=b.x.z, m21=b.y.z, m22=b.z.z;
    kl_hand_quat q;
    float trace = m00 + m11 + m22;
    if (trace > 0.0f) {
        float s = sqrtf(trace + 1.0f) * 2.0f;
        q.w = 0.25f*s; q.x = (m21-m12)/s;
        q.y = (m02-m20)/s; q.z = (m10-m01)/s;
    } else if (m00 > m11 && m00 > m22) {
        float s = sqrtf(1.0f+m00-m11-m22)*2.0f;
        q.w=(m21-m12)/s; q.x=0.25f*s;
        q.y=(m01+m10)/s; q.z=(m02+m20)/s;
    } else if (m11 > m22) {
        float s = sqrtf(1.0f+m11-m00-m22)*2.0f;
        q.w=(m02-m20)/s; q.x=(m01+m10)/s;
        q.y=0.25f*s; q.z=(m12+m21)/s;
    } else {
        float s = sqrtf(1.0f+m22-m00-m11)*2.0f;
        q.w=(m10-m01)/s; q.x=(m02+m20)/s;
        q.y=(m12+m21)/s; q.z=0.25f*s;
    }
    float n = sqrtf(q.x*q.x+q.y*q.y+q.z*q.z+q.w*q.w);
    if (!isfinite(n) || n < 1.0e-6f) return (kl_hand_quat){0,0,0,1};
    q.x/=n; q.y/=n; q.z/=n; q.w/=n;
    return q;
}

static int make_palm_basis(const kl_hand_tracking_snapshot *s, basis3 *out) {
    if (!joint_valid(s, KL_HAND_JOINT_WRIST) ||
        !joint_valid(s, KL_HAND_JOINT_INDEX_MCP) ||
        !joint_valid(s, KL_HAND_JOINT_MIDDLE_MCP) ||
        !joint_valid(s, KL_HAND_JOINT_LITTLE_MCP)) return 0;

    vec3 wrist = joint_position(s, KL_HAND_JOINT_WRIST);
    vec3 index = joint_position(s, KL_HAND_JOINT_INDEX_MCP);
    vec3 middle = joint_position(s, KL_HAND_JOINT_MIDDLE_MCP);
    vec3 little = joint_position(s, KL_HAND_JOINT_LITTLE_MCP);

    vec3 x = sub3(index, little);
    vec3 y = sub3(middle, wrist);
    if (!normalize3(&x)) return 0;
    y = sub3(y, mul3(x, dot3(y, x)));
    if (!normalize3(&y)) return 0;
    vec3 z = cross3(x, y);
    if (!normalize3(&z)) return 0;
    y = cross3(z, x);
    if (!normalize3(&y)) return 0;
    *out = (basis3){x, y, z};
    return 1;
}

static int make_segment_frame(const kl_hand_tracking_snapshot *s,
                              int from, int to, basis3 palm, kl_hand_quat *out) {
    if (!joint_valid(s, from) || !joint_valid(s, to)) return 0;
    vec3 direction = sub3(joint_position(s, to), joint_position(s, from));
    if (!normalize3(&direction)) return 0;

    vec3 x = sub3(palm.x, mul3(direction, dot3(palm.x, direction)));
    if (!normalize3(&x)) {
        x = sub3(palm.z, mul3(direction, dot3(palm.z, direction)));
        if (!normalize3(&x)) return 0;
    }
    vec3 z = cross3(x, direction);
    if (!normalize3(&z)) return 0;
    x = cross3(direction, z);
    if (!normalize3(&x)) return 0;
    *out = quat_from_basis((basis3){x, direction, z});
    return 1;
}

static void set_bone(kl_hand_tracking_snapshot *s, int bone, int from, int to,
                     basis3 palm) {
    kl_hand_quat q;
    if (make_segment_frame(s, from, to, palm, &q)) {
        vec3 p = joint_position(s, from);
        s->world_bone_frames[bone] = q;
        s->world_bone_positions[bone][0] = p.x;
        s->world_bone_positions[bone][1] = p.y;
        s->world_bone_positions[bone][2] = p.z;
        s->valid_bone_mask |= (uint32_t)1u << bone;
    }
}

static void derive_hand(kl_hand_tracking_snapshot *s) {
    basis3 palm;
    if (!make_palm_basis(s, &palm)) {
        s->is_tracked = 0;
        s->hand_confidence = 0.0f;
        return;
    }

    vec3 wrist = joint_position(s, KL_HAND_JOINT_WRIST);
    s->world_bone_frames[0] = quat_from_basis(palm);
    s->world_bone_positions[0][0] = wrist.x;
    s->world_bone_positions[0][1] = wrist.y;
    s->world_bone_positions[0][2] = wrist.z;
    s->valid_bone_mask |= 1u;
    /* The forearm stub has no observed forearm landmark; extend 35 mm backward. */
    vec3 forearm = sub3(wrist, mul3(palm.y, 0.035f));
    s->world_bone_frames[1] = quat_from_basis(palm);
    s->world_bone_positions[1][0] = forearm.x;
    s->world_bone_positions[1][1] = forearm.y;
    s->world_bone_positions[1][2] = forearm.z;
    s->valid_bone_mask |= 1u << 1;

    set_bone(s, 2, KL_HAND_JOINT_WRIST, KL_HAND_JOINT_THUMB_CMC, palm);
    set_bone(s, 3, KL_HAND_JOINT_THUMB_CMC, KL_HAND_JOINT_THUMB_MP, palm);
    set_bone(s, 4, KL_HAND_JOINT_THUMB_MP, KL_HAND_JOINT_THUMB_IP, palm);
    set_bone(s, 5, KL_HAND_JOINT_THUMB_IP, KL_HAND_JOINT_THUMB_TIP, palm);
    set_bone(s, 6, KL_HAND_JOINT_INDEX_MCP, KL_HAND_JOINT_INDEX_PIP, palm);
    set_bone(s, 7, KL_HAND_JOINT_INDEX_PIP, KL_HAND_JOINT_INDEX_DIP, palm);
    set_bone(s, 8, KL_HAND_JOINT_INDEX_DIP, KL_HAND_JOINT_INDEX_TIP, palm);
    set_bone(s, 9, KL_HAND_JOINT_MIDDLE_MCP, KL_HAND_JOINT_MIDDLE_PIP, palm);
    set_bone(s,10, KL_HAND_JOINT_MIDDLE_PIP, KL_HAND_JOINT_MIDDLE_DIP, palm);
    set_bone(s,11, KL_HAND_JOINT_MIDDLE_DIP, KL_HAND_JOINT_MIDDLE_TIP, palm);
    set_bone(s,12, KL_HAND_JOINT_RING_MCP, KL_HAND_JOINT_RING_PIP, palm);
    set_bone(s,13, KL_HAND_JOINT_RING_PIP, KL_HAND_JOINT_RING_DIP, palm);
    set_bone(s,14, KL_HAND_JOINT_RING_DIP, KL_HAND_JOINT_RING_TIP, palm);
    set_bone(s,15, KL_HAND_JOINT_WRIST, KL_HAND_JOINT_LITTLE_MCP, palm);
    set_bone(s,16, KL_HAND_JOINT_LITTLE_MCP, KL_HAND_JOINT_LITTLE_PIP, palm);
    set_bone(s,17, KL_HAND_JOINT_LITTLE_PIP, KL_HAND_JOINT_LITTLE_DIP, palm);
    set_bone(s,18, KL_HAND_JOINT_LITTLE_DIP, KL_HAND_JOINT_LITTLE_TIP, palm);
    set_bone(s,19, KL_HAND_JOINT_THUMB_IP, KL_HAND_JOINT_THUMB_TIP, palm);
    set_bone(s,20, KL_HAND_JOINT_INDEX_DIP, KL_HAND_JOINT_INDEX_TIP, palm);
    set_bone(s,21, KL_HAND_JOINT_MIDDLE_DIP, KL_HAND_JOINT_MIDDLE_TIP, palm);
    set_bone(s,22, KL_HAND_JOINT_RING_DIP, KL_HAND_JOINT_RING_TIP, palm);
    set_bone(s,23, KL_HAND_JOINT_LITTLE_DIP, KL_HAND_JOINT_LITTLE_TIP, palm);
    /* Tip bones are position-only in OVR; retain their observed origins. */
    const int tip_joint[5] = { KL_HAND_JOINT_THUMB_TIP, KL_HAND_JOINT_INDEX_TIP,
        KL_HAND_JOINT_MIDDLE_TIP, KL_HAND_JOINT_RING_TIP, KL_HAND_JOINT_LITTLE_TIP };
    for (int i=0; i<5; i++) {
        vec3 p = joint_position(s, tip_joint[i]);
        int bone = 19 + i;
        s->world_bone_positions[bone][0] = p.x;
        s->world_bone_positions[bone][1] = p.y;
        s->world_bone_positions[bone][2] = p.z;
    }

    vec3 index = joint_position(s, KL_HAND_JOINT_INDEX_MCP);
    vec3 little = joint_position(s, KL_HAND_JOINT_LITTLE_MCP);
    float palm_width = length3(sub3(index, little));
    s->palm_width_metres = isfinite(palm_width) ? palm_width : 0.0f;

    static const int tip_ids[5] = {
        KL_HAND_JOINT_THUMB_TIP, KL_HAND_JOINT_INDEX_TIP,
        KL_HAND_JOINT_MIDDLE_TIP, KL_HAND_JOINT_RING_TIP,
        KL_HAND_JOINT_LITTLE_TIP
    };
    vec3 thumb_tip = joint_position(s, KL_HAND_JOINT_THUMB_TIP);
    for (int i=0; i<5; i++) {
        float strength = 0.0f;
        if (i > 0 && joint_valid(s, KL_HAND_JOINT_THUMB_TIP) &&
                   joint_valid(s, tip_ids[i]) && palm_width > 1.0e-4f) {
            float d = length3(sub3(thumb_tip, joint_position(s, tip_ids[i])));
            strength = clamp01(1.0f - d/(0.35f*palm_width));
        }
        s->pinch_strength[i] = strength;
        if (strength >= 0.80f) s->pinch_mask |= (uint32_t)1u << i;
    }

    float confidence_sum = 0.0f;
    int confidence_count = 0;
    for (int i=0; i<KL_HAND_VISION_JOINT_COUNT; i++) {
        if (s->joints[i].confidence >= KL_HAND_CONFIDENCE_MIN) {
            confidence_sum += s->joints[i].confidence;
            confidence_count++;
        }
    }
    s->hand_confidence = confidence_count
        ? confidence_sum/(float)confidence_count : 0.0f;
    s->is_tracked = s->hand_confidence > 0.0f;
}


int kl_hand_tracking_default_snapshot(int hand, kl_hand_tracking_snapshot *out) {
    if (hand < 0 || hand >= KL_HAND_TRACKING_HAND_COUNT || !out) return 0;
    static const float p[KL_HAND_VISION_JOINT_COUNT][3] = {
        {0.000f,0.000f,0.000f}, {-0.035f,0.020f,0.000f},
        {-0.055f,0.045f,0.000f}, {-0.075f,0.065f,0.000f}, {-0.090f,0.085f,0.000f},
        {-0.035f,0.060f,0.000f}, {-0.040f,0.100f,0.000f}, {-0.042f,0.135f,0.000f}, {-0.044f,0.165f,0.000f},
        {0.000f,0.065f,0.000f}, {0.000f,0.110f,0.000f}, {0.000f,0.150f,0.000f}, {0.000f,0.185f,0.000f},
        {0.030f,0.060f,0.000f}, {0.035f,0.100f,0.000f}, {0.038f,0.135f,0.000f}, {0.040f,0.165f,0.000f},
        {0.055f,0.050f,0.000f}, {0.065f,0.085f,0.000f}, {0.070f,0.115f,0.000f}, {0.075f,0.145f,0.000f}
    };
    memset(out, 0, sizeof(*out));
    out->hand = hand;
    out->timestamp = 0.0;
    out->is_tracked = 1;
    for (int i=0; i<KL_HAND_VISION_JOINT_COUNT; i++) {
        memcpy(out->joints[i].position, p[i], sizeof(p[i]));
        out->joints[i].confidence = 1.0f;
    }
    derive_hand(out);
    return out->is_tracked;
}

int kl_hand_tracking_publish(int hand, const float *joint_xyzc,
                             size_t joint_count, double timestamp, int tracked) {
    if (hand < 0 || hand >= KL_HAND_TRACKING_HAND_COUNT ||
        !isfinite(timestamp) || (tracked && (!joint_xyzc ||
        joint_count != KL_HAND_VISION_JOINT_COUNT))) return 0;

    kl_hand_tracking_snapshot next;
    memset(&next, 0, sizeof(next));
    next.hand = hand;
    next.timestamp = timestamp;
    next.is_tracked = tracked != 0;

    if (tracked) {
        for (int i=0; i<KL_HAND_VISION_JOINT_COUNT; i++) {
            const float *v = joint_xyzc + (size_t)i*4u;
            if (!isfinite(v[0]) || !isfinite(v[1]) || !isfinite(v[2]) ||
                !isfinite(v[3])) return 0;
            next.joints[i].position[0] = v[0];
            next.joints[i].position[1] = v[1];
            next.joints[i].position[2] = v[2];
            next.joints[i].confidence = clamp01(v[3]);
        }
        derive_hand(&next);
    }

    pthread_mutex_lock(&g_hand_lock);
    g_hands[hand] = next;
    pthread_mutex_unlock(&g_hand_lock);
    return 1;
}

int kl_hand_tracking_read(int hand, double now, double max_age,
                          kl_hand_tracking_snapshot *out) {
    if (hand < 0 || hand >= KL_HAND_TRACKING_HAND_COUNT || !out ||
        !isfinite(now) || !isfinite(max_age) || max_age < 0.0) return 0;
    pthread_mutex_lock(&g_hand_lock);
    *out = g_hands[hand];
    pthread_mutex_unlock(&g_hand_lock);
    if (!out->is_tracked || now < out->timestamp ||
        now - out->timestamp > max_age) return 0;
    return 1;
}

void kl_hand_tracking_clear(int hand) {
    if (hand < 0 || hand >= KL_HAND_TRACKING_HAND_COUNT) return;
    pthread_mutex_lock(&g_hand_lock);
    memset(&g_hands[hand], 0, sizeof(g_hands[hand]));
    g_hands[hand].hand = hand;
    pthread_mutex_unlock(&g_hand_lock);
}

int kl_hand_tracking_selftest(FILE *log) {
    float points[KL_HAND_VISION_JOINT_COUNT*4] = {0};
    /* A plausible open right hand in metres, with a palm in the XY plane. */
    const float p[KL_HAND_VISION_JOINT_COUNT][3] = {
        {0.00f,0.00f,0.00f}, {-0.035f,0.020f,0.0f},
        {-0.055f,0.045f,0.0f}, {-0.075f,0.065f,0.0f}, {-0.090f,0.085f,0.0f},
        {-0.035f,0.060f,0.0f}, {-0.040f,0.100f,0.0f}, {-0.042f,0.135f,0.0f}, {-0.044f,0.165f,0.0f},
        {0.000f,0.065f,0.0f}, {0.000f,0.110f,0.0f}, {0.000f,0.150f,0.0f}, {0.000f,0.185f,0.0f},
        {0.030f,0.060f,0.0f}, {0.035f,0.100f,0.0f}, {0.038f,0.135f,0.0f}, {0.040f,0.165f,0.0f},
        {0.055f,0.050f,0.0f}, {0.065f,0.085f,0.0f}, {0.070f,0.115f,0.0f}, {0.075f,0.145f,0.0f}
    };
    for (int i=0; i<KL_HAND_VISION_JOINT_COUNT; i++) {
        points[i*4+0]=p[i][0]; points[i*4+1]=p[i][1];
        points[i*4+2]=p[i][2]; points[i*4+3]=1.0f;
    }
    if (!kl_hand_tracking_publish(1, points, KL_HAND_VISION_JOINT_COUNT, 10.0, 1))
        return 0;
    kl_hand_tracking_snapshot s;
    if (!kl_hand_tracking_read(1, 10.01, 0.1, &s) || !s.is_tracked ||
        s.hand != 1 || s.hand_confidence < 0.99f ||
        (s.valid_bone_mask & 0x00ffffffu) != 0x00ffffffu) {
        if (log) fprintf(log, "hand tracking selftest: snapshot/bone map failed\n");
        return 0;
    }
    for (int i=0; i<KL_HAND_OVR_LEGACY_BONE_COUNT; i++) {
        kl_hand_quat q=s.world_bone_frames[i];
        float n=sqrtf(q.x*q.x+q.y*q.y+q.z*q.z+q.w*q.w);
        if (!isfinite(n) || fabsf(n-1.0f)>1.0e-3f) {
            if (log) fprintf(log, "hand tracking selftest: invalid bone frame %d\n", i);
            return 0;
        }
    }
    if (kl_hand_tracking_read(1, 10.2, 0.1, &s)) {
        if (log) fprintf(log, "hand tracking selftest: stale sample accepted\n");
        return 0;
    }
    kl_hand_tracking_clear(1);
    if (kl_hand_tracking_read(1, 10.01, 1.0, &s)) {
        if (log) fprintf(log, "hand tracking selftest: cleared sample accepted\n");
        return 0;
    }

    float pinch_points[KL_HAND_VISION_JOINT_COUNT*4];
    memcpy(pinch_points, points, sizeof(pinch_points));
    /* Bring the index tip onto the thumb tip: this must set the index pinch bit. */
    for (int axis=0; axis<3; axis++)
        pinch_points[KL_HAND_JOINT_INDEX_TIP*4 + axis] =
            pinch_points[KL_HAND_JOINT_THUMB_TIP*4 + axis];
    if (!kl_hand_tracking_publish(1, pinch_points, KL_HAND_VISION_JOINT_COUNT, 20.0, 1) ||
        !kl_hand_tracking_read(1, 20.01, 0.1, &s) ||
        !(s.pinch_mask & (1u << 1)) || s.pinch_strength[1] < 0.80f) {
        if (log) fprintf(log, "hand tracking selftest: index pinch derivation failed\n");
        return 0;
    }
    kl_hand_tracking_clear(1);
    if (log) fprintf(log, "hand tracking selftest: PASS (21 landmarks -> 24 frames + pinch)\n");
    return 1;
}
