import ARKit
import Foundation
import ImageIO
import Vision
import simd

final class KLiOSTracking: NSObject, ObservableObject, ARSessionDelegate {
    @Published private(set) var headPose = KLiOSPose.identity
    @Published private(set) var hands = [KLiOSHandState(), KLiOSHandState()]
    @Published private(set) var trackingAvailable = false
    @Published private(set) var status = "Waiting for camera"

    /// Vision supplies image-space joints, not measured 3D joints. This prior is
    /// intentionally visible/configurable instead of pretending Scene Depth exists.
    var handDepthPrior: Float = 0.55

    private let session = ARSession()
    private let visionQueue = DispatchQueue(label: "dev.klepton.vision-hands", qos: .userInitiated)
    private let publishQueue = DispatchQueue.main
    private let request = VNDetectHumanHandPoseRequest()
    private var lastVisionTime: TimeInterval = 0

    override init() {
        super.init()
        request.maximumHandCount = 2
        session.delegate = self
        session.delegateQueue = DispatchQueue(label: "dev.klepton.arkit-session", qos: .userInteractive)
    }

    var isSupported: Bool { ARWorldTrackingConfiguration.isSupported }

    func start() {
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
        // No sceneDepth/frameSemantics requirement: iPhone models without LiDAR
        // must still provide head tracking and 2D hand landmarks.
        session.run(config, options: [.resetTracking, .removeExistingAnchors])
    }

    func stop() {
        session.pause()
        DispatchQueue.main.async {
            self.trackingAvailable = false
            self.status = "Paused"
        }
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let transform = frame.camera.transform
        let position = SIMD3<Float>(transform.columns.3.x,
                                    transform.columns.3.y,
                                    transform.columns.3.z)
        let orientation = simd_quatf(transform)
        let pose = KLiOSPose(position: position, orientation: orientation, confidence: 1)

        publishQueue.async {
            self.headPose = pose
            self.trackingAvailable = frame.camera.trackingState == .normal
            self.status = self.trackingAvailable ? "ARKit tracking" : "ARKit limited"
        }

        // Vision is rate-limited independently of ARKit so the camera pose can
        // continue updating at display rate even when hand inference is slower.
        let now = frame.timestamp
        guard now - lastVisionTime >= 1.0 / 24.0 else { return }
        lastVisionTime = now
        let pixelBuffer = frame.capturedImage
        let intrinsics = frame.camera.intrinsics
        let imageSize = CGSize(width: CVPixelBufferGetWidth(pixelBuffer),
                               height: CVPixelBufferGetHeight(pixelBuffer))
        let cameraToWorld = frame.camera.transform
        let depth = max(0.20, min(1.20, handDepthPrior))

        visionQueue.async {
            do {
                let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer,
                                                    orientation: .right,
                                                    options: [:])
                try handler.perform([self.request])
                let observations = self.request.results ?? []
                var result = [KLiOSHandState(), KLiOSHandState()]
                for observation in observations {
                    let side = observation.chirality == .left ? 0 : 1
                    result[side] = self.makeHand(observation,
                                                 side: side,
                                                 intrinsics: intrinsics,
                                                 imageSize: imageSize,
                                                 cameraToWorld: cameraToWorld,
                                                 depth: depth,
                                                 timestamp: now)
                }
                self.publishQueue.async { self.hands = result }
            } catch {
                self.publishQueue.async {
                    self.status = "Vision hand pose: \(error.localizedDescription)"
                }
            }
        }
    }

    private func makeHand(_ observation: VNHumanHandPoseObservation,
                          side: Int,
                          intrinsics: simd_float3x3,
                          imageSize: CGSize,
                          cameraToWorld: simd_float4x4,
                          depth: Float,
                          timestamp: TimeInterval) -> KLiOSHandState {
        guard let points = try? observation.recognizedPoints(.all) else {
            return KLiOSHandState()
        }
        var joints: [KLiOSHandJoint] = []
        for (name, point) in points where point.confidence >= 0.15 {
            let local = unproject(point.location,
                                  intrinsics: intrinsics,
                                  imageSize: imageSize,
                                  depth: depth)
            let world4 = cameraToWorld * SIMD4<Float>(local.x, local.y, local.z, 1)
            joints.append(KLiOSHandJoint(
                id: name.rawValue,
                position: SIMD3<Float>(world4.x, world4.y, world4.z),
                confidence: point.confidence
            ))
        }
        let wrist = joints.first(where: { $0.id == VNHumanHandPoseObservation.JointName.wrist.rawValue })
        let wristPose = wrist.map {
            KLiOSPose(position: $0.position,
                      orientation: simd_quatf(angle: 0, axis: SIMD3<Float>(0, 1, 0)),
                      confidence: $0.confidence)
        }
        return KLiOSHandState(isTracked: !joints.isEmpty,
                              wristPose: wristPose,
                              joints: joints,
                              timestamp: timestamp,
                              depthIsEstimated: true)
    }

    private func unproject(_ normalized: CGPoint,
                           intrinsics: simd_float3x3,
                           imageSize: CGSize,
                           depth: Float) -> SIMD3<Float> {
        let u = Float(normalized.x) * Float(imageSize.width)
        let v = (1 - Float(normalized.y)) * Float(imageSize.height)
        let fx = intrinsics.columns.0.x
        let fy = intrinsics.columns.1.y
        let cx = intrinsics.columns.2.x
        let cy = intrinsics.columns.2.y
        let x = (u - cx) * depth / max(fx, 0.0001)
        let y = -(v - cy) * depth / max(fy, 0.0001)
        return SIMD3<Float>(x, y, -depth)
    }
}
