import ARKit
import Combine
import Foundation
import ImageIO
import Vision
import simd

final class KLiOSTracking: NSObject, ObservableObject, ARSessionDelegate {
    @Published private(set) var headPose = KLiOSPose.identity
    @Published private(set) var hands = [KLiOSHandState(), KLiOSHandState()]
    private var previousPublishedHands = [KLiOSHandState(), KLiOSHandState()]
    @Published private(set) var trackingAvailable = false
    @Published private(set) var status = "Waiting for camera"
    @Published var handRecognitionEnabled = true

    /// Vision landmarks are 2D. This depth prior creates approximate 3D positions,
    /// never measured Scene Depth. No LiDAR/frame-semantics requirement is added.
    var handDepthPrior: Float = 0.55

    private let session = ARSession()
    private let visionQueue = DispatchQueue(label: "dev.klepton.vision-hands", qos: .userInitiated)
    private let publishQueue = DispatchQueue.main
    private let request = VNDetectHumanHandPoseRequest()
    private var lastVisionTime: TimeInterval = 0
    private let visionGate = NSLock()
    private var visionInFlight = false
    // Accessed only on visionQueue; light temporal filtering suppresses landmark jitter.
    private var filteredVisionHands = [KLiOSHandState(), KLiOSHandState()]
    private var simulationEnabled = false

    override init() {
        super.init()
        request.maximumHandCount = 2
        request.preferBackgroundProcessing = true
        session.delegate = self
        session.delegateQueue = DispatchQueue(label: "dev.klepton.arkit-session", qos: .userInteractive)
    }

    var isSupported: Bool { ARWorldTrackingConfiguration.isSupported }

    func start() {
        guard !simulationEnabled else { return }
        guard isSupported else {
            DispatchQueue.main.async {
                self.trackingAvailable = false
                self.status = "ARKit unavailable — simulator controls active"
            }
            return
        }
        let config = ARWorldTrackingConfiguration()
        config.worldAlignment = .gravity
        config.planeDetection = []
        session.run(config, options: [.resetTracking, .removeExistingAnchors])
    }

    func stop() {
        session.pause()
        DispatchQueue.main.async {
            self.trackingAvailable = false
            self.status = "Paused"
            for side in 0..<2 {
                self.publishRuntimeHand(KLiOSHandState(), side: side)
            }
        }
    }

    func setSimulationEnabled(_ enabled: Bool) {
        simulationEnabled = enabled
        if enabled {
            session.pause()
            trackingAvailable = false
            status = "Simulator input active"
            setSimulatedPose(yawDegrees: 0, pitchDegrees: 0,
                             handOffset: .zero, depth: handDepthPrior)
        } else {
            hands = [KLiOSHandState(), KLiOSHandState()]
            start()
        }
    }

    func setSimulatedPose(yawDegrees: Float, pitchDegrees: Float,
                          handOffset: SIMD2<Float>, depth: Float) {
        guard simulationEnabled else { return }
        let yaw = simd_quatf(angle: yawDegrees * .pi / 180,
                             axis: SIMD3<Float>(0, 1, 0))
        let pitch = simd_quatf(angle: pitchDegrees * .pi / 180,
                               axis: SIMD3<Float>(1, 0, 0))
        let pose = KLiOSPose(position: SIMD3<Float>(0, 1.6, 0),
                             orientation: yaw * pitch, confidence: 1)
        headPose = pose
        let z = -max(0.2, min(1.2, depth))
        let origin = SIMD3<Float>(handOffset.x, 1.25 + handOffset.y, z)
        let names = ["wrist", "thumbCMC", "thumbMP", "thumbIP", "thumbTip",
                     "indexMCP", "indexPIP", "indexDIP", "indexTip",
                     "middleMCP", "middlePIP", "middleDIP", "middleTip",
                     "ringMCP", "ringPIP", "ringDIP", "ringTip",
                     "littleMCP", "littlePIP", "littleDIP", "littleTip"]
        let offsets: [SIMD3<Float>] = [
            [0,0,0], [-0.035,0.025,0],[-0.055,0.055,0],[-0.065,0.085,0],[-0.075,0.11,0],
            [-0.025,0.07,0],[-0.025,0.11,0],[-0.025,0.14,0],[-0.025,0.17,0],
            [0,0.075,0],[0,0.12,0],[0,0.155,0],[0,0.19,0],
            [0.025,0.07,0],[0.03,0.11,0],[0.035,0.14,0],[0.04,0.17,0],
            [0.05,0.06,0],[0.06,0.095,0],[0.07,0.12,0],[0.08,0.145,0]
        ]
        let simulatedHands = (0..<2).map { side -> KLiOSHandState in
            let mirror: Float = side == 0 ? -1 : 1
            let handOrigin = origin + SIMD3<Float>(side == 0 ? -0.18 : 0.18, 0, 0)
            let joints = zip(names, offsets).map { name, offset in
                KLiOSHandJoint(id: name,
                               position: handOrigin + SIMD3<Float>(offset.x * mirror, offset.y, offset.z),
                               confidence: 1)
            }
            let wrist = KLiOSPose(position: handOrigin,
                                  orientation: simd_quatf(angle: 0, axis: SIMD3<Float>(0,1,0)),
                                  confidence: 1)
            return KLiOSHandState(isTracked: true, wristPose: wrist,
                                  joints: joints, timestamp: ProcessInfo.processInfo.systemUptime,
                                  depthIsEstimated: true)
        }
        hands = simulatedHands
        for (side, hand) in simulatedHands.enumerated() {
            publishRuntimeHand(hand, side: side)
        }
        let p = KLiOSPose7(px: pose.position.x, py: pose.position.y, pz: pose.position.z,
                           qx: pose.orientation.imag.x, qy: pose.orientation.imag.y,
                           qz: pose.orientation.imag.z, qw: pose.orientation.real)
        KLiOSRuntimeSetHeadPose(p, ProcessInfo.processInfo.systemUptime)
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard !simulationEnabled else { return }
        let transform = frame.camera.transform
        let position = SIMD3<Float>(transform.columns.3.x,
                                    transform.columns.3.y,
                                    transform.columns.3.z)
        let rotation = simd_float3x3(columns: (
            SIMD3<Float>(transform.columns.0.x, transform.columns.0.y, transform.columns.0.z),
            SIMD3<Float>(transform.columns.1.x, transform.columns.1.y, transform.columns.1.z),
            SIMD3<Float>(transform.columns.2.x, transform.columns.2.y, transform.columns.2.z)
        ))
        let orientation = simd_quatf(rotation)
        let pose = KLiOSPose(position: position, orientation: orientation, confidence: 1)
        let pose7 = KLiOSPose7(px: position.x, py: position.y, pz: position.z,
                               qx: orientation.imag.x, qy: orientation.imag.y,
                               qz: orientation.imag.z, qw: orientation.real)
        KLiOSRuntimeSetHeadPose(pose7, frame.timestamp)

        publishQueue.async {
            self.headPose = pose
            self.trackingAvailable = frame.camera.trackingState == .normal
            self.status = self.trackingAvailable ? "ARKit tracking" : "ARKit limited"
        }

        let now = frame.timestamp
        guard handRecognitionEnabled else {
            visionQueue.async { self.filteredVisionHands = [KLiOSHandState(), KLiOSHandState()] }
            publishQueue.async {
                self.hands = [KLiOSHandState(), KLiOSHandState()]
                for side in 0..<2 {
                    self.publishRuntimeHand(KLiOSHandState(), side: side)
                }
            }
            return
        }
        // Keep inference below the game render cadence and never queue stale camera frames.
        guard now - lastVisionTime >= 1.0 / 15.0 else { return }
        lastVisionTime = now
        visionGate.lock()
        guard !visionInFlight else { visionGate.unlock(); return }
        visionInFlight = true
        visionGate.unlock()
        let pixelBuffer = frame.capturedImage
        let intrinsics = frame.camera.intrinsics
        let imageSize = CGSize(width: CVPixelBufferGetWidth(pixelBuffer),
                               height: CVPixelBufferGetHeight(pixelBuffer))
        let cameraToWorld = frame.camera.transform
        let depth = max(0.20, min(1.20, handDepthPrior))

        visionQueue.async {
            defer {
                self.visionGate.lock()
                self.visionInFlight = false
                self.visionGate.unlock()
            }
            do {
                let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer,
                                                    orientation: .up, options: [:])
                try handler.perform([self.request])
                let observations = self.request.results ?? []
                var result = [KLiOSHandState(), KLiOSHandState()]
                for observation in observations {
                    let side = observation.chirality == .left ? 0 : 1
                    let measuredDepth = self.estimatePalmDepth(observation,
                                                               intrinsics: intrinsics,
                                                               imageSize: imageSize) ?? depth
                    result[side] = self.makeHand(observation, intrinsics: intrinsics,
                                                 imageSize: imageSize,
                                                 cameraToWorld: cameraToWorld,
                                                 depth: measuredDepth, timestamp: now)
                }
                let filtered = self.filterVisionHands(result)
                self.publishQueue.async {
                    self.previousPublishedHands = self.hands
                    self.hands = filtered
                    for (side, hand) in filtered.enumerated() {
                        self.publishRuntimeHand(hand, side: side)
                    }
                }
            } catch {
                self.publishQueue.async {
                    self.status = "Vision hand pose: \(error.localizedDescription)"
                }
            }
        }
    }

    /// Publishes Vision landmarks in the canonical C-layer order. Missing or
    /// low-confidence landmarks remain zero-confidence; no 2D landmark overlay
    /// is drawn into the guest view.
    private func publishRuntimeHand(_ hand: KLiOSHandState, side: Int) {
        let names = [
            "wrist",
            "thumbCMC", "thumbMP", "thumbIP", "thumbTip",
            "indexMCP", "indexPIP", "indexDIP", "indexTip",
            "middleMCP", "middlePIP", "middleDIP", "middleTip",
            "ringMCP", "ringPIP", "ringDIP", "ringTip",
            "littleMCP", "littlePIP", "littleDIP", "littleTip"
        ]
        var packed = [Float](repeating: 0, count: names.count * 4)
        for (index, name) in names.enumerated() {
            guard let joint = hand.joints.first(where: { $0.id == name }) else { continue }
            let base = index * 4
            packed[base] = joint.position.x
            packed[base + 1] = joint.position.y
            packed[base + 2] = joint.position.z
            packed[base + 3] = joint.confidence
        }
        let sampleTime = hand.timestamp > 0
            ? hand.timestamp : ProcessInfo.processInfo.systemUptime
        packed.withUnsafeBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress else { return }
            _ = KLiOSRuntimePublishHandSnapshot(
                Int32(side), baseAddress, UInt32(names.count),
                sampleTime, hand.isTracked ? 1 : 0)
        }
    }

    /// Estimates distance from apparent palm width. This is an optical scale prior,
    /// not metric depth; it adapts as the hand moves instead of pinning every hand
    /// to one fixed distance.
    private func estimatePalmDepth(_ observation: VNHumanHandPoseObservation,
                                   intrinsics: simd_float3x3, imageSize: CGSize) -> Float? {
        guard let points = try? observation.recognizedPoints(.all),
              let index = points[.indexMCP], let little = points[.littleMCP],
              index.confidence > 0.2, little.confidence > 0.2 else { return nil }
        let dx = Float(index.location.x - little.location.x) * Float(imageSize.width)
        let dy = Float(index.location.y - little.location.y) * Float(imageSize.height)
        let pixelWidth = hypotf(dx, dy)
        guard pixelWidth > 8 else { return nil }
        let focalPixels = intrinsics.columns.0.x
        // 85 mm is a conservative nominal palm breadth; clamp to a useful near-field range.
        return max(0.22, min(1.15, focalPixels * 0.085 / pixelWidth))
    }

    private func makeHand(_ observation: VNHumanHandPoseObservation,
                          intrinsics: simd_float3x3, imageSize: CGSize,
                          cameraToWorld: simd_float4x4, depth: Float,
                          timestamp: TimeInterval) -> KLiOSHandState {
        guard let points = try? observation.recognizedPoints(.all) else {
            return KLiOSHandState()
        }
        var joints: [KLiOSHandJoint] = []
        for (name, point) in points where point.confidence >= 0.15 {
            let local = unproject(point.location, intrinsics: intrinsics,
                                  imageSize: imageSize, depth: depth)
            let world4 = cameraToWorld * SIMD4<Float>(local.x, local.y, local.z, 1)
            joints.append(KLiOSHandJoint(id: name.rawValue.rawValue,
                                         position: SIMD3<Float>(world4.x, world4.y, world4.z),
                                         confidence: point.confidence,
                                         imagePosition: SIMD2<Float>(Float(point.location.x),
                                                                      Float(1.0 - point.location.y))))
        }
        let wrist = joints.first { $0.id == VNHumanHandPoseObservation.JointName.wrist.rawValue.rawValue }
        let wristPose = wrist.map {
            KLiOSPose(position: $0.position,
                      orientation: Self.estimatePalmOrientation(joints) ?? simd_quatf(angle: 0, axis: SIMD3<Float>(0,1,0)),
                      confidence: $0.confidence)
        }
        return KLiOSHandState(isTracked: !joints.isEmpty, wristPose: wristPose,
                              joints: joints, timestamp: timestamp,
                              depthIsEstimated: true)
    }

    private static func estimatePalmOrientation(_ joints: [KLiOSHandJoint]) -> simd_quatf? {
        func point(_ name: String) -> SIMD3<Float>? {
            joints.first(where: { $0.id == name })?.position
        }
        guard let wrist = point("wrist"), let index = point("indexMCP"),
              let middle = point("middleMCP"), let pinky = point("littleMCP") else { return nil }
        let x = simd_normalize(index - pinky)
        let y0 = simd_normalize(middle - wrist)
        let z = simd_normalize(simd_cross(x, y0))
        let y = simd_normalize(simd_cross(z, x))
        let basis = simd_float3x3(columns: (x, y, z))
        return simd_quatf(basis)
    }

    func viewerPoint(_ joint: KLiOSHandJoint) -> SIMD2<Float> {
        if let imagePosition = joint.imagePosition { return imagePosition }
        let relative = simd_act(headPose.orientation.inverse, joint.position - headPose.position)
        let depth = max(0.12, -relative.z)
        return SIMD2<Float>(0.5 + relative.x / (2.0 * depth),
                            0.5 - relative.y / (2.0 * depth))
    }

    /// Predicts the latest filtered wrist pose forward to the render tick.
    /// Vision is intentionally capped at 15 Hz; a short, bounded extrapolation
    /// avoids holding the same pose for four display frames without allowing
    /// old optical data to drift indefinitely.
    func predictedWristPose(for side: Int,
                            now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> KLiOSPose? {
        guard (0..<2).contains(side) else { return nil }
        let currentHand = hands[side]
        guard currentHand.isTracked, let current = currentHand.wristPose else { return nil }
        let age = max(0, now - currentHand.timestamp)
        guard age <= 0.18 else { return nil }
        guard let previous = previousPublishedHands[side].wristPose else { return current }
        let sampleDelta = currentHand.timestamp - previousPublishedHands[side].timestamp
        guard sampleDelta > 0.001 else { return current }
        let prediction = min(0.045, age)
        let factor = Float(min(1.45, 1.0 + prediction / sampleDelta))
        return KLiOSPose(
            position: previous.position + (current.position - previous.position) * factor,
            orientation: simd_slerp(previous.orientation, current.orientation, factor),
            confidence: current.confidence)
    }

    /// Speed-adaptive low-pass filter (One-Euro style).
    /// Vision runs at 15 Hz, while SDL renders at display cadence. Filtering is
    /// timestamp-based rather than frame-count-based, so it behaves consistently
    /// when inference completion jitters. Fast motion raises the cutoff to limit lag.
    private func filterVisionHands(_ incoming: [KLiOSHandState]) -> [KLiOSHandState] {
        let minCutoff: Float = 2.4
        let beta: Float = 0.035

        func alpha(cutoff: Float, dt: Float) -> Float {
            let tau = 1.0 / (2.0 * Float.pi * max(0.01, cutoff))
            return 1.0 / (1.0 + tau / max(1.0 / 120.0, dt))
        }

        return incoming.enumerated().map { side, current in
            guard current.isTracked, filteredVisionHands[side].isTracked else {
                filteredVisionHands[side] = current
                return current
            }

            let previous = filteredVisionHands[side]
            let dt = Float(max(1.0 / 120.0,
                               min(0.25, current.timestamp - previous.timestamp)))
            var output = current
            output.joints = current.joints.map { joint in
                guard let old = previous.joints.first(where: { $0.id == joint.id }) else {
                    return joint
                }
                var value = joint
                let velocity = simd_length(joint.position - old.position) / dt
                let cutoff = minCutoff + beta * velocity
                let positionAlpha = alpha(cutoff: cutoff, dt: dt)
                value.position = old.position + (joint.position - old.position) * positionAlpha
                if let oldImage = old.imagePosition, let newImage = joint.imagePosition {
                    value.imagePosition = oldImage + (newImage - oldImage) * positionAlpha
                }
                return value
            }

            if let oldPose = previous.wristPose, let newPose = current.wristPose {
                let linearSpeed = simd_length(newPose.position - oldPose.position) / dt
                let angularDot = abs(simd_dot(oldPose.orientation, newPose.orientation))
                let angularSpeed = 2.0 * acosf(max(-1, min(1, angularDot))) / dt
                let adaptiveCutoff = minCutoff + beta * max(linearSpeed, angularSpeed * 0.12)
                let poseAlpha = alpha(cutoff: adaptiveCutoff, dt: dt)
                output.wristPose = KLiOSPose(
                    position: oldPose.position + (newPose.position - oldPose.position) * poseAlpha,
                    orientation: simd_slerp(oldPose.orientation, newPose.orientation, poseAlpha),
                    confidence: newPose.confidence)
            }
            filteredVisionHands[side] = output
            return output
        }
    }

    private func unproject(_ normalized: CGPoint, intrinsics: simd_float3x3,
                           imageSize: CGSize, depth: Float) -> SIMD3<Float> {
        let u = Float(normalized.x) * Float(imageSize.width)
        let v = (1 - Float(normalized.y)) * Float(imageSize.height)
        let fx = intrinsics.columns.0.x, fy = intrinsics.columns.1.y
        let cx = intrinsics.columns.2.x, cy = intrinsics.columns.2.y
        let x = (u - cx) * depth / max(fx, 0.0001)
        let y = -(v - cy) * depth / max(fy, 0.0001)
        return SIMD3<Float>(x, y, -depth)
    }
}
