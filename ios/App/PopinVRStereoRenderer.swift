import MetalKit
import simd
import PopinVRTracking

private struct PopinVRStereoUniforms {
    var inverseViewProjection: simd_float4x4
    var cameraPosition: SIMD4<Float>
}

/// Native iPhone side-by-side stereo renderer.
///
/// The headset display is still the iPhone screen, so this is an SBS viewer
/// foundation rather than a claim of a calibrated optical compositor. Each
/// eye gets its own view transform and projection, driven by the ARKit pose.
final class PopinVRStereoRenderer: NSObject, MTKViewDelegate {
    private let commandQueue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let poseLock = NSLock()
    private var cameraTransform = matrix_identity_float4x4
    private let ipdMeters: Float = 0.064
    private let verticalFOV: Float = 90 * .pi / 180
    private let nearPlane: Float = 0.03
    private let farPlane: Float = 100

    init?(view: MTKView) {
        guard let device = view.device,
              let commandQueue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary(),
              let vertexFunction = library.makeFunction(name: "stereoVertex"),
              let fragmentFunction = library.makeFunction(name: "stereoFragment") else {
            return nil
        }
        self.commandQueue = commandQueue

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        descriptor.colorAttachments[0].pixelFormat = view.colorPixelFormat
        do {
            self.pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            return nil
        }

        super.init()
        view.delegate = self
    }

    func update(headPose: PopinVRHeadPose?) {
        guard let headPose else { return }
        poseLock.lock()
        cameraTransform = headPose.cameraTransform
        poseLock.unlock()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            return
        }

        poseLock.lock()
        let head = cameraTransform
        poseLock.unlock()

        let width = drawable.texture.width
        let height = drawable.texture.height
        let eyeWidth = max(1, width / 2)
        let aspect = Float(eyeWidth) / Float(max(1, height))
        let projection = perspective(
            fovY: verticalFOV,
            aspect: aspect,
            near: nearPlane,
            far: farPlane
        )

        encoder.setRenderPipelineState(pipeline)
        for eye in 0..<2 {
            let eyeOffsetX = eye == 0 ? -ipdMeters * 0.5 : ipdMeters * 0.5
            var eyeOffset = matrix_identity_float4x4
            eyeOffset.columns.3.x = eyeOffsetX
            let eyeWorld = head * eyeOffset
            let viewMatrix = simd_inverse(eyeWorld)
            let inverseViewProjection = simd_inverse(projection * viewMatrix)
            let camera = eyeWorld.columns.3
            var uniforms = PopinVRStereoUniforms(
                inverseViewProjection: inverseViewProjection,
                cameraPosition: SIMD4(camera.x, camera.y, camera.z, 1)
            )

            encoder.setViewport(MTLViewport(
                originX: Double(eye * eyeWidth),
                originY: 0,
                width: Double(eye == 1 ? width - eyeWidth : eyeWidth),
                height: Double(height),
                znear: 0,
                zfar: 1
            ))
            encoder.setFragmentBytes(
                &uniforms,
                length: MemoryLayout<PopinVRStereoUniforms>.stride,
                index: 0
            )
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }

        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    private func perspective(
        fovY: Float,
        aspect: Float,
        near: Float,
        far: Float
    ) -> simd_float4x4 {
        let y = 1 / tan(fovY * 0.5)
        let x = y / max(aspect, 0.001)
        let z = far / (near - far)
        let w = near * far / (near - far)
        // Metal's clip-space depth range is 0...1.
        return simd_float4x4(columns: (
            SIMD4<Float>(x, 0, 0, 0),
            SIMD4<Float>(0, y, 0, 0),
            SIMD4<Float>(0, 0, z, -1),
            SIMD4<Float>(0, 0, w, 0)
        ))
    }
}
