import Foundation
import simd

/// Objective-C visible adapter used by SDL3's iOS animation callback.
@objcMembers
final class KLiOSSDLBridge: NSObject {
    private let tracking = KLiOSTracking()

    override init() {
        super.init()
        tracking.start()
    }

    func stop() { tracking.stop() }
    func resumeTracking() { tracking.start() }
    func statusText() -> String { tracking.status }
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
}
