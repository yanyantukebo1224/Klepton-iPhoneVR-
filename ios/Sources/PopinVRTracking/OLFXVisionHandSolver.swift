import ARKit
import CoreVideo
import Foundation
import ImageIO
import QuartzCore
import Vision
import simd

/// One reconstructed OpenXR hand joint in ARKit world coordinates.
public struct PopinVROpenXRHandJoint: Sendable {
    public let position: SIMD3<Float>
    public let orientation: simd_quatf
    public let radius: Float
    public let confidence: Float

    public init(position: SIMD3<Float>, orientation: simd_quatf, radius: Float, confidence: Float) {
        self.position = position
        self.orientation = orientation
        self.radius = radius
        self.confidence = confidence
    }
}

/// OpenXR's 26-joint hand layout: palm, wrist, then four thumb joints and five joints per other finger.
public struct PopinVROpenXRHandSkeleton: Sendable {
    public let side: PopinVRHandSide
    public let joints: [PopinVROpenXRHandJoint]

    public init?(side: PopinVRHandSide, joints: [PopinVROpenXRHandJoint]) {
        guard joints.count == 26 else { return nil }
        self.side = side
        self.joints = joints
    }
}

/// Reconstructs metric 3D finger joints from Apple's 2D Vision hand landmarks.
///
/// This follows the approach used by OLFX's iOS implementation:
/// camera intrinsics + multiple known palm spans estimate wrist depth, then
/// fixed anatomical bone lengths constrain every finger joint to its camera ray.
/// LiDAR depth is an optional correction only; it is not required.
public struct OLFXVisionHandSolver {
    public var minimumConfidence: Float = 0.2
    public var handScale: Float = 1.0
    public var smoothing: Float = 0.35
    public var useLiDAR = false

    private var previousPositions: [Int: [SIMD3<Float>]] = [:]
    private var previousDirections: [Int: [SIMD3<Float>]] = [:]
    private var previousTimes: [Int: TimeInterval] = [:]

    private static let fingers: [[VNHumanHandPoseObservation.JointName]] = [
        [.thumbCMC, .thumbMP, .thumbIP, .thumbTip],
        [.indexMCP, .indexPIP, .indexDIP, .indexTip],
        [.middleMCP, .middlePIP, .middleDIP, .middleTip],
        [.ringMCP, .ringPIP, .ringDIP, .ringTip],
        [.littleMCP, .littlePIP, .littleDIP, .littleTip]
    ]

    // Approximate adult bone lengths in metres, ordered from wrist/parent outwards.
    private static let boneLengths: [[Float]] = [
        [0.030, 0.040, 0.033, 0.027],
        [0.090, 0.043, 0.024, 0.019],
        [0.092, 0.048, 0.027, 0.020],
        [0.087, 0.043, 0.026, 0.020],
        [0.080, 0.034, 0.018, 0.017]
    ]

    /// Clears temporal state after a camera/session reset.
    public mutating func reset() {
        previousPositions.removeAll(keepingCapacity: true)
        previousDirections.removeAll(keepingCapacity: true)
        previousTimes.removeAll(keepingCapacity: true)
    }

    /// - Parameters:
    ///   - observation: One Vision hand observation.
    ///   - cameraTransform: ARKit camera-to-world transform for the same frame.
    ///   - intrinsics: ARCamera.intrinsics in captured-image pixel coordinates.
    ///   - imageSize: Width and height of the captured camera pixel buffer.
    ///   - imageOrientation: Orientation supplied to VNImageRequestHandler.
    ///   - depthMap: Optional ARKit scene-depth map. Pass nil on non-LiDAR devices.
    ///   - timestamp: ARFrame.timestamp, in seconds.
    public mutating func solve(
        _ observation: VNHumanHandPoseObservation,
        cameraTransform: simd_float4x4,
        intrinsics: simd_float3x3,
        imageSize: CGSize,
        imageOrientation: CGImagePropertyOrientation = .right,
        depthMap: CVPixelBuffer? = nil,
        timestamp: TimeInterval = CACurrentMediaTime()
    ) -> PopinVROpenXRHandSkeleton? {
        guard imageSize.width > 0, imageSize.height > 0,
              let points = try? observation.recognizedPoints(.all),
              let wrist = points[.wrist], wrist.confidence >= minimumConfidence,
              let middleMCP = points[.middleMCP], middleMCP.confidence >= minimumConfidence else {
            return nil
        }

        let fx = intrinsics[0][0]
        let fy = intrinsics[1][1]
        let cx = intrinsics[2][0]
        let cy = intrinsics[2][1]
        let width = Float(imageSize.width)
        let height = Float(imageSize.height)
        guard fx.isFinite, fy.isFinite, fx > 1, fy > 1 else { return nil }

        func sensorPoint(_ point: CGPoint) -> SIMD2<Float> {
            let x = Float(point.x)
            let y = Float(point.y)
            switch imageOrientation {
            case .right:
                return SIMD2((1 - y) * width, (1 - x) * height)
            case .left:
                return SIMD2(y * width, x * height)
            case .down:
                return SIMD2((1 - x) * width, y * height)
            default:
                return SIMD2(x * width, (1 - y) * height)
            }
        }

        func cameraRay(_ point: CGPoint) -> SIMD3<Float> {
            let pixel = sensorPoint(point)
            return SIMD3((pixel.x - cx) / fx, -(pixel.y - cy) / fy, -1)
        }

        let wristPixel = sensorPoint(wrist.location)
        let middlePixel = sensorPoint(middleMCP.location)
        guard simd_length(wristPixel - middlePixel) > 4 else { return nil }

        // Median of several palm-span estimates is less sensitive to hand rotation
        // than relying on wrist-to-middle-finger distance alone.
        let spans: [(VNHumanHandPoseObservation.JointName, VNHumanHandPoseObservation.JointName, Float)] = [
            (.wrist, .middleMCP, 0.092),
            (.wrist, .indexMCP, 0.090),
            (.wrist, .ringMCP, 0.087),
            (.wrist, .littleMCP, 0.080),
            (.indexMCP, .littleMCP, 0.055)
        ]
        var depthEstimates: [Float] = []
        for (a, b, metres) in spans {
            guard let pa = points[a], let pb = points[b],
                  pa.confidence >= minimumConfidence, pb.confidence >= minimumConfidence else { continue }
            let pixels = simd_length(sensorPoint(pa.location) - sensorPoint(pb.location))
            if pixels > 6 {
                depthEstimates.append(fx * metres * handScale / pixels)
            }
        }
        guard !depthEstimates.isEmpty else { return nil }
        depthEstimates.sort()
        var wristDepth = depthEstimates[depthEstimates.count / 2]
        var usedLiDAR = false

        if useLiDAR, let depthMap,
           let measured = Self.sampleDepth(depthMap, at: (wristPixel + middlePixel) * 0.5, imageSize: SIMD2(width, height)),
           abs(measured - wristDepth) < 0.25 {
            wristDepth = measured
            usedLiDAR = true
        }
        guard wristDepth.isFinite else { return nil }
        wristDepth = min(max(wristDepth, 0.15), 1.2)

        let wristCamera = cameraRay(wrist.location) * wristDepth
        let side: PopinVRHandSide = observation.chirality == .left ? .left : .right
        let sideKey = side.rawValue
        let oldDirections = timestamp - (previousTimes[sideKey] ?? 0) < 0.4 ? previousDirections[sideKey] : nil
        var directions = [SIMD3<Float>](repeating: .zero, count: 20)
        var cameraJoints: [SIMD3<Float>] = [.zero, wristCamera]
        var radii: [Float] = [0.020, 0.020]

        for (fingerIndex, chain) in Self.fingers.enumerated() {
            var parent = wristCamera
            var previousDirection = simd_normalize(wristCamera)
            var solvedChain: [SIMD3<Float>] = []

            for boneIndex in 0..<4 {
                let length = Self.boneLengths[fingerIndex][boneIndex] * handScale
                let previousDirectionForBone = oldDirections.flatMap { $0.count == 20 ? $0[fingerIndex * 4 + boneIndex] : nil }
                let next: SIMD3<Float>
                if let point = points[chain[boneIndex]], point.confidence > 0.2 {
                    next = Self.intersectRay(
                        cameraRay(point.location),
                        parent: parent,
                        length: length,
                        previous: previousDirectionForBone
                    )
                } else {
                    let direction = previousDirectionForBone.flatMap {
                        simd_length_squared($0) > 1e-8 ? $0 : nil
                    } ?? previousDirection
                    next = parent + direction * length
                }

                let delta = next - parent
                let magnitude = simd_length(delta)
                if magnitude.isFinite, magnitude > 1e-5 { previousDirection = delta / magnitude }
                directions[fingerIndex * 4 + boneIndex] = previousDirection
                parent = next
                solvedChain.append(next)
            }

            if fingerIndex == 0 {
                cameraJoints.append(contentsOf: solvedChain)
                radii.append(contentsOf: [0.012, 0.011, 0.010, 0.009])
            } else {
                cameraJoints.append(wristCamera + (solvedChain[0] - wristCamera) * 0.6)
                radii.append(0.010)
                cameraJoints.append(contentsOf: solvedChain)
                radii.append(contentsOf: [0.009, 0.008, 0.007, 0.006])
            }
        }

        guard cameraJoints.count == 26 else { return nil }
        previousDirections[sideKey] = directions

        var worldPositions = cameraJoints.map { point -> SIMD3<Float> in
            let world = cameraTransform * SIMD4<Float>(point.x, point.y, point.z, 1)
            return SIMD3(world.x, world.y, world.z)
        }
        guard worldPositions.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { return nil }
        worldPositions[0] = (worldPositions[1] + worldPositions[12]) * 0.5

        // Keep a briefly occluded or noisy wrist from teleporting, while allowing
        // individual fingers to move quickly.
        let dt = Float(max(0.01, min(0.1, timestamp - (previousTimes[sideKey] ?? timestamp - 0.05))))
        if let old = previousPositions[sideKey], old.count == 26 {
            let wristDelta = worldPositions[1] - old[1]
            let wristDistance = simd_length(wristDelta)
            let maximumTravel = max(0.035, min(0.12, dt * 1.2))
            if wristDistance.isFinite, wristDistance > maximumTravel {
                let correction = wristDelta * (1 - maximumTravel / wristDistance)
                for index in worldPositions.indices { worldPositions[index] -= correction }
            }
            let base = 1 - min(max(smoothing, 0), 0.92)
            for index in worldPositions.indices {
                let speed = simd_distance(worldPositions[index], old[index]) / dt
                let alpha = min(1, base + speed * 2)
                worldPositions[index] = old[index] + (worldPositions[index] - old[index]) * alpha
            }
        }
        previousPositions[sideKey] = worldPositions
        previousTimes[sideKey] = timestamp

        let orientations = Self.orientations(worldPositions, right: side == .right)
        let confidenceByJoint = Self.openXRConfidence(points)
        let joints = (0..<26).map { index in
            PopinVROpenXRHandJoint(
                position: worldPositions[index],
                orientation: orientations[index],
                radius: radii[index],
                confidence: confidenceByJoint[index]
            )
        }
        return PopinVROpenXRHandSkeleton(side: side, joints: joints)
    }

    private static func intersectRay(
        _ ray: SIMD3<Float>,
        parent: SIMD3<Float>,
        length: Float,
        previous: SIMD3<Float>?
    ) -> SIMD3<Float> {
        let a = simd_dot(ray, ray)
        let b = simd_dot(ray, parent)
        let c = simd_dot(parent, parent) - length * length
        let discriminant = b * b - a * c
        var distance = b / max(a, 1e-8)

        if discriminant >= 0 {
            let root = sqrt(discriminant)
            let t1 = (b - root) / a
            let t2 = (b + root) / a
            let preferred = -parent.z
            distance = abs(t1 - preferred) <= abs(t2 - preferred) ? t1 : t2
            if let previous, t1 > 0, t2 > 0 {
                let d1 = ray * t1 - parent
                let d2 = ray * t2 - parent
                if simd_length_squared(d1) > 1e-8 && simd_length_squared(d2) > 1e-8 {
                    distance = simd_dot(simd_normalize(d1), previous) >= simd_dot(simd_normalize(d2), previous) ? t1 : t2
                }
            }
            if distance <= 0 { distance = max(t1, t2) }
        }

        let candidate = ray * max(distance, 0.05)
        let delta = candidate - parent
        let magnitude = simd_length(delta)
        guard magnitude.isFinite, magnitude > 1e-6 else {
            return parent + SIMD3<Float>(0, 0, -length)
        }
        return parent + delta * (length / magnitude)
    }

    private static func orientations(_ positions: [SIMD3<Float>], right: Bool) -> [simd_quatf] {
        let forward = positions[12] - positions[1]
        let acrossVector = right ? positions[22] - positions[7] : positions[7] - positions[22]
        let forwardLength = simd_length(forward)
        let acrossLength = simd_length(acrossVector)
        guard forwardLength.isFinite, acrossLength.isFinite,
              forwardLength > 1e-5, acrossLength > 1e-5 else {
            return Array(repeating: simd_quatf(angle: 0, axis: SIMD3<Float>(0, 1, 0)), count: 26)
        }

        let zAxis = -forward / forwardLength
        let across = acrossVector / acrossLength
        let projected = across - simd_dot(across, zAxis) * zAxis
        let projectedLength = simd_length(projected)
        guard projectedLength.isFinite, projectedLength > 1e-5 else {
            return Array(repeating: simd_quatf(angle: 0, axis: SIMD3<Float>(0, 1, 0)), count: 26)
        }

        let xAxis = projected / projectedLength
        let yAxis = simd_cross(zAxis, xAxis)
        let palm = simd_quatf(simd_float3x3(columns: (xAxis, yAxis, zAxis)))
        var result = [simd_quatf](repeating: palm, count: 26)
        let chains: [[Int]] = [
            [1, 2, 3, 4, 5],
            [1, 6, 7, 8, 9, 10],
            [1, 11, 12, 13, 14, 15],
            [1, 16, 17, 18, 19, 20],
            [1, 21, 22, 23, 24, 25]
        ]
        for chain in chains {
            for segment in 1..<chain.count {
                let joint = chain[segment]
                let parent = chain[segment - 1]
                let direction = segment + 1 < chain.count
                    ? positions[chain[segment + 1]] - positions[joint]
                    : positions[joint] - positions[parent]
                let magnitude = simd_length(direction)
                if !magnitude.isFinite || magnitude < 1e-4 { continue }
                let z = -direction / magnitude
                let projectedX = xAxis - simd_dot(xAxis, z) * z
                let xLength = simd_length(projectedX)
                if !xLength.isFinite || xLength < 1e-3 { continue }
                let x = projectedX / xLength
                result[joint] = simd_quatf(simd_float3x3(columns: (x, simd_cross(z, x), z)))
            }
        }
        return result
    }

    private static func openXRConfidence(
        _ points: [VNHumanHandPoseObservation.JointName: VNRecognizedPoint]
    ) -> [Float] {
        let names: [VNHumanHandPoseObservation.JointName?] = [
            nil, .wrist,
            .thumbCMC, .thumbMP, .thumbIP, .thumbTip,
            nil, .indexMCP, .indexPIP, .indexDIP, .indexTip,
            nil, .middleMCP, .middlePIP, .middleDIP, .middleTip,
            nil, .ringMCP, .ringPIP, .ringDIP, .ringTip,
            nil, .littleMCP, .littlePIP, .littleDIP, .littleTip
        ]
        return names.map { name in
            guard let name else { return 0.8 }
            return points[name]?.confidence ?? 0
        }
    }

    private static func sampleDepth(
        _ map: CVPixelBuffer,
        at pixel: SIMD2<Float>,
        imageSize: SIMD2<Float>
    ) -> Float? {
        CVPixelBufferLockBaseAddress(map, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(map) else { return nil }
        let width = CVPixelBufferGetWidth(map)
        let height = CVPixelBufferGetHeight(map)
        guard width > 0, height > 0 else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(map) / MemoryLayout<Float32>.size
        let centerX = Int(pixel.x / imageSize.x * Float(width))
        let centerY = Int(pixel.y / imageSize.y * Float(height))
        var total: Float = 0
        var count: Float = 0
        for dy in -1...1 {
            for dx in -1...1 {
                let x = centerX + dx
                let y = centerY + dy
                guard x >= 0, y >= 0, x < width, y < height else { continue }
                let value = base.assumingMemoryBound(to: Float32.self)[y * stride + x]
                if value > 0.1, value < 2.5 {
                    total += value
                    count += 1
                }
            }
        }
        return count > 0 ? total / count : nil
    }
}
