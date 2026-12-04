import Foundation
import simd

/// Objective-C visible adapter used by SDL3's iOS animation callback.
@objcMembers
final class KLiOSSDLBridge: NSObject {
    private let tracking = KLiOSTracking()
    private let controllers = KLiOSControllerHub()

    override init() {
        super.init()
        #if targetEnvironment(simulator)
        tracking.setSimulationEnabled(true)
        controllers.setSimulation(true)
        #else
        tracking.start()
        #endif
    }

    func stop() { tracking.stop() }
    func resumeTracking() { tracking.start() }
    func statusText() -> String { tracking.status }

    /// Keep the optical hand stream and controller stream independent.
    /// A controller IMU overrides orientation only; without it, Vision's
    /// optical palm frame supplies orientation when the hand is visible.
    func refreshRuntimeInputs() {
        for hand in 0..<2 {
            let optical = tracking.predictedWristPose(for: hand)
            let controller = controllers.states[hand]
            if let optical {
                let orientation = controller.hasIMU
                    ? (controller.orientation ?? optical.orientation)
                    : optical.orientation
                let p = optical.position
                let pose = KLiOSPose7(px: p.x, py: p.y, pz: p.z,
                                      qx: orientation.imag.x, qy: orientation.imag.y,
                                      qz: orientation.imag.z, qw: orientation.real)
                KLiOSRuntimeSetControllerPose(Int32(hand), pose)
            }
            KLiOSRuntimeSetControllerInput(Int32(hand), controller.buttons,
                                           controller.touches, controller.indexTrigger,
                                           controller.handTrigger, controller.stick.x,
                                           controller.stick.y)
        }
    }

    func isHandTracked(_ side: Int32) -> Bool {
        guard (0...1).contains(side) else { return false }
        return tracking.hands[Int(side)].isTracked
    }
    func jointCount(_ side: Int32) -> Int32 {
        guard (0...1).contains(side) else { return 0 }
        return Int32(tracking.hands[Int(side)].joints.count)
    }
    func jointX(_ side: Int32, index: Int32) -> Float {
        guard (0...1).contains(side) else { return 0.5 }
        let joints = tracking.hands[Int(side)].joints
        guard joints.indices.contains(Int(index)) else { return 0.5 }
        return tracking.viewerPoint(joints[Int(index)]).x
    }
    func jointY(_ side: Int32, index: Int32) -> Float {
        guard (0...1).contains(side) else { return 0.5 }
        let joints = tracking.hands[Int(side)].joints
        guard joints.indices.contains(Int(index)) else { return 0.5 }
        return tracking.viewerPoint(joints[Int(index)]).y
    }

    /// Simulator touch moves the synthetic hands; on device this remains inert.
    func setSimulatorTouch(x: Float, y: Float) {
        #if targetEnvironment(simulator)
        tracking.setSimulatedPose(
            yawDegrees: 0, pitchDegrees: 0,
            handOffset: SIMD2<Float>((x - 0.5) * 0.65, (0.5 - y) * 0.45),
            depth: 0.55)
        #endif
    }

    /// Keyboard shortcuts in the iOS Simulator exercise the independent
    /// controller channel without requiring a physical Joy-Con.
    func setSimulatorButton(hand: Int32, bit: UInt32, pressed: Bool) {
        #if targetEnvironment(simulator)
        guard (0...1).contains(hand) else { return }
        controllers.setSimulationButton(hand: Int(hand), bit: bit, pressed: pressed)
        #endif
    }
}
