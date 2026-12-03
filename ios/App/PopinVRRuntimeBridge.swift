import Foundation
import PopinVRTracking
import simd

/// Swift-to-C seam for the existing Klepton OVRPlugin replacement.
/// Coordinates are ARKit world coordinates; the runtime frontend owns the
/// tracking-origin transform and applies it consistently to head and hands.
enum PopinVRRuntimeBridge {
    static func publish(head: PopinVRHeadPose) {
        let transform = head.cameraTransform
        let p = transform.columns.3
        let q = simd_quatf(transform)
        klSetHeadPose(p.x, p.y, p.z, q.imag.x, q.imag.y, q.imag.z, q.real)
    }

    static func publish(hands: [PopinVROpenXRHandSkeleton]) {
        for hand in hands {
            guard hand.joints.count == 26 else { continue }
            // OVRPlugin's legacy Touch-node seam exposes one pose per hand.
            // Use the OpenXR wrist joint, not an arbitrary 2D landmark.
            let wrist = hand.joints[1]
            let p = wrist.position
            let q = wrist.orientation
            let index: Int32 = hand.side == .left ? 0 : 1
            klSetHandPose(index, p.x, p.y, p.z,
                          q.imag.x, q.imag.y, q.imag.z, q.real)
        }
    }

    static func clearHands() {
        // Do not synthesize a pose when tracking is lost. The runtime's
        // published-state flag remains the source of truth for validity.
    }
}

@_silgen_name("kl_ovrp_set_head_pose")
private func klSetHeadPose(
    _ px: Float, _ py: Float, _ pz: Float,
    _ qx: Float, _ qy: Float, _ qz: Float, _ qw: Float
)

@_silgen_name("kl_ovrp_set_hand_pose")
private func klSetHandPose(
    _ hand: Int32,
    _ px: Float, _ py: Float, _ pz: Float,
    _ qx: Float, _ qy: Float, _ qz: Float, _ qw: Float
)
