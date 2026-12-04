import Foundation
import simd

struct KLiOSPose {
    var position: SIMD3<Float>
    var orientation: simd_quatf
    var confidence: Float
    static let identity = KLiOSPose(position: SIMD3<Float>(0, 1.6, 0),
                                    orientation: simd_quatf(angle: 0, axis: SIMD3<Float>(0, 1, 0)),
                                    confidence: 0)
}

struct KLiOSHandJoint: Identifiable, Equatable {
    let id: String
    var position: SIMD3<Float>
    var confidence: Float
    var imagePosition: SIMD2<Float>? = nil
}

struct KLiOSHandState {
    var isTracked = false
    var wristPose: KLiOSPose?
    var joints: [KLiOSHandJoint] = []
    var timestamp: TimeInterval = 0
    var depthIsEstimated = true
}

struct KLiOSControllerState {
    var isConnected = false
    var vendorName = "No controller"
    var buttons: UInt32 = 0
    var touches: UInt32 = 0
    var indexTrigger: Float = 0
    var handTrigger: Float = 0
    var stick = SIMD2<Float>(repeating: 0)
    var orientation: simd_quatf?
    var angularVelocity = SIMD3<Float>(repeating: 0)
    var linearAcceleration = SIMD3<Float>(repeating: 0)
    var hasIMU = false
    var poseSource = "unavailable"
}

struct KLiOSInputSnapshot {
    var head = KLiOSPose.identity
    var hands: [KLiOSHandState] = [KLiOSHandState(), KLiOSHandState()]
    var controllers: [KLiOSControllerState] = [KLiOSControllerState(), KLiOSControllerState()]
    var fingerTrackingEnabled = true
    var controllerInputEnabled = true
    var simulationEnabled = false
    var timestamp: TimeInterval = 0
}
