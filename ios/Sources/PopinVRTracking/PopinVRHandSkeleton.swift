import Foundation
import simd

/// Stable 21-landmark order matching the familiar hand landmark layout.
public enum PopinVRHandJoint: Int, CaseIterable, Sendable {
    case wrist = 0
    case thumbCMC, thumbMCP, thumbIP, thumbTip
    case indexMCP, indexPIP, indexDIP, indexTip
    case middleMCP, middlePIP, middleDIP, middleTip
    case ringMCP, ringPIP, ringDIP, ringTip
    case pinkyMCP, pinkyPIP, pinkyDIP, pinkyTip
}

/// A landmark with normalized image coordinates and an optional ARKit world-space position.
public struct PopinVRHandJointSample: Sendable {
    public let joint: PopinVRHandJoint
    public let x: Float
    public let y: Float
    /// Reserved for providers that supply relative depth; Vision-only samples use zero.
    public let z: Float
    public let confidence: Float
    /// Reconstructed position in ARKit world coordinates, when the 3D solver accepts the hand.
    public let worldPosition: SIMD3<Float>?

    public init(
        joint: PopinVRHandJoint,
        x: Float,
        y: Float,
        z: Float,
        confidence: Float,
        worldPosition: SIMD3<Float>? = nil
    ) {
        self.joint = joint
        self.x = x.isFinite ? min(max(x, 0), 1) : 0
        self.y = y.isFinite ? min(max(y, 0), 1) : 0
        self.z = z.isFinite ? z : 0
        self.confidence = confidence.isFinite ? min(max(confidence, 0), 1) : 0
        self.worldPosition = worldPosition
    }
}

/// One hand with 21 stable landmarks.
public struct PopinVRHandSkeleton: Sendable {
    public let side: PopinVRHandSide
    public let handednessConfidence: Float
    public let joints: [PopinVRHandJointSample]

    public init?(
        side: PopinVRHandSide,
        handednessConfidence: Float,
        joints: [PopinVRHandJointSample]
    ) {
        guard joints.count == PopinVRHandJoint.allCases.count,
              joints.enumerated().allSatisfy({ $0.element.joint.rawValue == $0.offset }) else {
            return nil
        }
        self.side = side
        self.handednessConfidence = min(max(handednessConfidence, 0), 1)
        self.joints = joints
    }

    public var worldPositions: [SIMD3<Float>?] {
        joints.map(\.worldPosition)
    }
}

public enum PopinVRHandSide: Int, Sendable {
    case unknown = 0
    case left = 1
    case right = 2
}

/// Optional depth metadata. A nil wrist distance means the device/provider has no measured depth.
public struct PopinVRHandDepth: Sendable {
    public let wristDistanceMeters: Float?
    public let jointRelativeZ: [Float]

    public init(wristDistanceMeters: Float?, jointRelativeZ: [Float]) {
        self.wristDistanceMeters = wristDistanceMeters
        self.jointRelativeZ = jointRelativeZ
    }
}
