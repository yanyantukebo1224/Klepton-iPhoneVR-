import Foundation
import PopinVRTracking
import simd

/// Swift-to-C seam for the existing Klepton OVRPlugin replacement.
/// All poses are published in the ARKit world tracking frame; kl_ovrp applies
/// its tracking-origin convention once, consistently, to head and hand data.
enum PopinVRRuntimeBridge {
    static func installMetalProvider() {
        popinvrInstallMetalEyeProvider()
    }

    static func publish(head: PopinVRHeadPose) {
        let transform = head.cameraTransform
        let p = transform.columns.3
        let q = simd_quatf(transform)
        klSetHeadPose(p.x, p.y, p.z, q.imag.x, q.imag.y, q.imag.z, q.real)
    }

    static func clearAllHands() {
        klClearHandPose(0)
        klClearHandPose(1)
    }

    static func publish(hands: [PopinVROpenXRHandSkeleton]) {
        var present = [false, false]
        for hand in hands where hand.joints.count == 26 {
            let index: Int32 = hand.side == .left ? 0 : 1
            present[Int(index)] = true

            // Legacy OVRPlugin Touch node pose (wrist) and the complete
            // OpenXR 26-joint hand skeleton are published as separate channels.
            let wrist = hand.joints[1]
            let p = wrist.position
            let q = wrist.orientation
            klSetHandPose(index, p.x, p.y, p.z,
                          q.imag.x, q.imag.y, q.imag.z, q.real)

            let positions = hand.joints.flatMap { [$0.position.x, $0.position.y, $0.position.z] }
            let orientations = hand.joints.flatMap {
                [$0.orientation.imag.x, $0.orientation.imag.y,
                 $0.orientation.imag.z, $0.orientation.real]
            }
            let radii = hand.joints.map(\.radius)
            let confidence = hand.joints.map(\.confidence)

            positions.withUnsafeBufferPointer { pBuffer in
                orientations.withUnsafeBufferPointer { qBuffer in
                    radii.withUnsafeBufferPointer { rBuffer in
                        confidence.withUnsafeBufferPointer { cBuffer in
                            klSetHandSkeleton(
                                index,
                                pBuffer.baseAddress,
                                qBuffer.baseAddress,
                                rBuffer.baseAddress,
                                cBuffer.baseAddress,
                                26
                            )
                        }
                    }
                }
            }
        }

        for hand in 0..<2 where !present[hand] {
            klClearHandPose(Int32(hand))
        }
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

@_silgen_name("kl_ovrp_set_hand_skeleton")
private func klSetHandSkeleton(
    _ hand: Int32,
    _ positions: UnsafePointer<Float>?,
    _ orientations: UnsafePointer<Float>?,
    _ radii: UnsafePointer<Float>?,
    _ confidence: UnsafePointer<Float>?,
    _ jointCount: Int32
)

@_silgen_name("kl_ovrp_clear_hand_pose")
private func klClearHandPose(_ hand: Int32)

@_silgen_name("popinvr_install_mtl_eye_provider")
private func popinvrInstallMetalEyeProvider()
