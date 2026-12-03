import ARKit
import CoreVideo
import Foundation
import ImageIO
import UIKit
import Vision

public struct PopinVRHeadPose {
    public let timestamp: TimeInterval
    public let cameraTransform: simd_float4x4
    public let trackingState: String

    public init(timestamp: TimeInterval, cameraTransform: simd_float4x4, trackingState: String) {
        self.timestamp = timestamp
        self.cameraTransform = cameraTransform
        self.trackingState = trackingState
    }
}

/// One synchronized ARKit + Vision frame.
public struct PopinVRTrackingFrame {
    public let timestamp: TimeInterval
    public let cameraTransform: simd_float4x4
    public let trackingState: String
    /// 21 landmarks in the existing PopinVR order, with reconstructed world positions when available.
    public let hands: [PopinVRHandSkeleton]
    /// Full OpenXR 26-joint skeletons reconstructed using the OLFX-style geometric solver.
    public let openXRHands: [PopinVROpenXRHandSkeleton]

    public init(
        timestamp: TimeInterval,
        cameraTransform: simd_float4x4,
        trackingState: String,
        hands: [PopinVRHandSkeleton],
        openXRHands: [PopinVROpenXRHandSkeleton]
    ) {
        self.timestamp = timestamp
        self.cameraTransform = cameraTransform
        self.trackingState = trackingState
        self.hands = hands
        self.openXRHands = openXRHands
    }
}

/// iPhone tracking provider: ARKit 6DoF + Apple Vision hands + metric 26-joint reconstruction.
/// No external hand model is required. Scene depth is optional and disabled by default.
public final class PopinVRTracking: NSObject, ARSessionDelegate {
    public var onPose: ((PopinVRHeadPose) -> Void)?
    public var onFrame: ((PopinVRTrackingFrame) -> Void)?
    public var onError: ((Error) -> Void)?

    public var maximumHands = 2
    public var handDetectionRate: Double = 24
    public var imageOrientation: CGImagePropertyOrientation = .right
    public var useLiDARDepth = false

    private let session = ARSession()
    private let captureQueue = DispatchQueue(label: "dev.popinvr.tracking.arkit", qos: .userInteractive)
    private let visionQueue = DispatchQueue(label: "dev.popinvr.tracking.vision", qos: .userInteractive)
    private let stateLock = NSLock()
    private var inferenceInFlight = false
    private var lastInferenceTime: TimeInterval = 0
    private var solver = OLFXVisionHandSolver()

    public override init() {
        super.init()
    }

    public func start() throws {
        guard ARWorldTrackingConfiguration.isSupported else {
            throw PopinVRTrackingError.worldTrackingUnavailable
        }

        let configuration = ARWorldTrackingConfiguration()
        configuration.worldAlignment = .gravity

        // 6DoF does not need the largest camera stream. Keep the image size bounded
        // to leave CPU/GPU time for the game and Vision hand inference.
        let formats = ARWorldTrackingConfiguration.supportedVideoFormats
        if let format = formats
            .filter({ $0.imageResolution.width <= 1280 && $0.framesPerSecond == 30 })
            .max(by: { $0.imageResolution.width < $1.imageResolution.width }) {
            configuration.videoFormat = format
        }

        if useLiDARDepth,
           ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            configuration.frameSemantics.insert(.sceneDepth)
        }

        session.delegate = self
        session.delegateQueue = captureQueue
        session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
    }

    public func stop() {
        session.pause()
        session.delegate = nil
        stateLock.lock()
        inferenceInFlight = false
        lastInferenceTime = 0
        stateLock.unlock()
        visionQueue.async { [weak self] in self?.solver.reset() }
    }

    public func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let camera = frame.camera
        let timestamp = frame.timestamp
        let pose = PopinVRHeadPose(
            timestamp: timestamp,
            cameraTransform: camera.transform,
            trackingState: Self.describe(camera.trackingState)
        )
        DispatchQueue.main.async { [weak self] in self?.onPose?(pose) }

        stateLock.lock()
        let interval = 1.0 / max(5, min(handDetectionRate, 30))
        guard !inferenceInFlight, timestamp - lastInferenceTime >= interval else {
            stateLock.unlock()
            return
        }
        inferenceInFlight = true
        lastInferenceTime = timestamp
        stateLock.unlock()

        let pixelBuffer = frame.capturedImage
        let cameraTransform = camera.transform
        let intrinsics = camera.intrinsics
        let imageSize = CGSize(
            width: CVPixelBufferGetWidth(pixelBuffer),
            height: CVPixelBufferGetHeight(pixelBuffer)
        )
        let depthMap = useLiDARDepth ? frame.sceneDepth?.depthMap : nil
        let orientation = imageOrientation
        let maxHands = max(1, min(maximumHands, 2))

        visionQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.stateLock.lock()
                self.inferenceInFlight = false
                self.stateLock.unlock()
            }

            do {
                let request = VNDetectHumanHandPoseRequest()
                request.maximumHandCount = maxHands
                try VNImageRequestHandler(
                    cvPixelBuffer: pixelBuffer,
                    orientation: orientation,
                    options: [:]
                ).perform([request])

                let observations = request.results ?? []
                var reconstructed: [PopinVROpenXRHandSkeleton] = []
                var visualHands: [PopinVRHandSkeleton] = []

                for observation in observations {
                    let skeleton = self.solver.solve(
                        observation,
                        cameraTransform: cameraTransform,
                        intrinsics: intrinsics,
                        imageSize: imageSize,
                        imageOrientation: orientation,
                        depthMap: depthMap,
                        timestamp: timestamp
                    )
                    if let skeleton { reconstructed.append(skeleton) }
                    if let hand = Self.makeHand(observation, skeleton: skeleton) {
                        visualHands.append(hand)
                    }
                }

                let result = PopinVRTrackingFrame(
                    timestamp: timestamp,
                    cameraTransform: cameraTransform,
                    trackingState: Self.describe(camera.trackingState),
                    hands: visualHands,
                    openXRHands: reconstructed
                )
                DispatchQueue.main.async { [weak self] in self?.onFrame?(result) }
            } catch {
                DispatchQueue.main.async { [weak self] in self?.onError?(error) }
            }
        }
    }

    public func session(_ session: ARSession, didFailWithError error: Error) {
        DispatchQueue.main.async { [weak self] in self?.onError?(error) }
    }

    private static let jointMap: [(PopinVRHandJoint, VNHumanHandPoseObservation.JointName, Int)] = [
        (.wrist, .wrist, 1),
        (.thumbCMC, .thumbCMC, 2),
        (.thumbMCP, .thumbMP, 3),
        (.thumbIP, .thumbIP, 4),
        (.thumbTip, .thumbTip, 5),
        (.indexMCP, .indexMCP, 7),
        (.indexPIP, .indexPIP, 8),
        (.indexDIP, .indexDIP, 9),
        (.indexTip, .indexTip, 10),
        (.middleMCP, .middleMCP, 12),
        (.middlePIP, .middlePIP, 13),
        (.middleDIP, .middleDIP, 14),
        (.middleTip, .middleTip, 15),
        (.ringMCP, .ringMCP, 17),
        (.ringPIP, .ringPIP, 18),
        (.ringDIP, .ringDIP, 19),
        (.ringTip, .ringTip, 20),
        (.pinkyMCP, .littleMCP, 22),
        (.pinkyPIP, .littlePIP, 23),
        (.pinkyDIP, .littleDIP, 24),
        (.pinkyTip, .littleTip, 25)
    ]

    private static func makeHand(
        _ observation: VNHumanHandPoseObservation,
        skeleton: PopinVROpenXRHandSkeleton?
    ) -> PopinVRHandSkeleton? {
        guard let points = try? observation.recognizedPoints(.all) else { return nil }
        let side: PopinVRHandSide = observation.chirality == .left ? .left : .right
        let samples = jointMap.map { joint, visionName, openXRIndex -> PopinVRHandJointSample in
            let point = points[visionName]
            let worldPosition = skeleton.flatMap { $0.joints[openXRIndex].position }
            return PopinVRHandJointSample(
                joint: joint,
                x: Float(point?.location.x ?? 0),
                y: Float(1 - (point?.location.y ?? 0)),
                z: 0,
                confidence: point?.confidence ?? 0,
                worldPosition: worldPosition
            )
        }
        let confidence = samples.reduce(Float(0)) { $0 + $1.confidence } / Float(samples.count)
        return PopinVRHandSkeleton(
            side: side,
            handednessConfidence: confidence,
            joints: samples
        )
    }

    private static func describe(_ state: ARCamera.TrackingState) -> String {
        switch state {
        case .normal: return "normal"
        case .notAvailable: return "notAvailable"
        case .limited(let reason): return "limited:(reason)"
        @unknown default: return "unknown"
        }
    }
}

public enum PopinVRTrackingError: LocalizedError {
    case worldTrackingUnavailable

    public var errorDescription: String? {
        switch self {
        case .worldTrackingUnavailable:
            return "ARKit world tracking is not supported on this device."
        }
    }
}
