import MetalKit
import simd
import PopinVRTracking

private struct PopinVRStereoUniforms {
    var inverseViewProjection: simd_float4x4
    var cameraPosition: SIMD4<Float>
    var flags: SIMD4<UInt32>
}

/// iPhone SBS compositor. It samples the live eye textures registered by
/// Klepton's ANGLE/MoltenVK interop layer; the procedural grid is only a
/// fallback before the guest has submitted a frame.
final class PopinVRStereoRenderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let sampler: MTLSamplerState
    private let fallbackTexture: MTLTexture
    private let poseLock = NSLock()
    private var cameraTransform = matrix_identity_float4x4
    private var cachedSource: [UnsafeMutableRawPointer?] = [nil, nil]
    private var cachedSlice: [Int] = [-1, -1]
    private var cachedEyeTexture: [MTLTexture?] = [nil, nil]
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
        self.device = device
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

        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.sAddressMode = .clampToEdge
        samplerDescriptor.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: samplerDescriptor) else { return nil }
        self.sampler = sampler

        let fallbackDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false
        )
        fallbackDescriptor.usage = .shaderRead
        guard let fallbackTexture = device.makeTexture(descriptor: fallbackDescriptor) else { return nil }
        var black: UInt32 = 0xff000000
        fallbackTexture.replace(
            region: MTLRegionMake2D(0, 0, 1, 1),
            mipmapLevel: 0,
            withBytes: &black,
            bytesPerRow: MemoryLayout<UInt32>.size
        )
        self.fallbackTexture = fallbackTexture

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

    private func guestEyeTexture(_ eye: Int, stage: Int32) -> (MTLTexture?, Bool) {
        var slice: Int32 = 0
        guard let pointer = klEyeTexture(Int32(eye), stage, &slice) else {
            cachedSource[eye] = nil
            cachedSlice[eye] = -1
            cachedEyeTexture[eye] = nil
            return (nil, false)
        }

        if cachedSource[eye] != pointer || cachedSlice[eye] != Int(slice) {
            let source = Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue() as! MTLTexture
            let view: MTLTexture?
            if source.textureType == .type2DArray {
                let selectedSlice = Int(slice)
                view = source.makeTextureView(
                    pixelFormat: source.pixelFormat,
                    textureType: .type2D,
                    levels: 0..<max(1, source.mipmapLevelCount),
                    slices: selectedSlice..<(selectedSlice + 1)
                )
            } else {
                view = source
            }
            cachedSource[eye] = pointer
            cachedSlice[eye] = Int(slice)
            cachedEyeTexture[eye] = view
        }

        let topLeft = klEyeOriginTopLeft(Int32(eye), stage) != 0
        return (cachedEyeTexture[eye], !topLeft)
    }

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
        let leftWidth = max(1, width / 2)
        let rightWidth = max(1, width - leftWidth)
        let projection = perspective(
            fovY: verticalFOV,
            aspect: Float(leftWidth) / Float(max(1, height)),
            near: nearPlane,
            far: farPlane
        )
        let stage = klLastEyeStage()

        encoder.setRenderPipelineState(pipeline)
        for eye in 0..<2 {
            let eyeOffsetX = eye == 0 ? -ipdMeters * 0.5 : ipdMeters * 0.5
            var eyeOffset = matrix_identity_float4x4
            eyeOffset.columns.3.x = eyeOffsetX
            let eyeWorld = head * eyeOffset
            let viewMatrix = simd_inverse(eyeWorld)
            let inverseViewProjection = simd_inverse(projection * viewMatrix)
            let camera = eyeWorld.columns.3

            let (guestTexture, flipY) = stage >= 0
                ? guestEyeTexture(eye, stage: stage)
                : (nil, false)
            var uniforms = PopinVRStereoUniforms(
                inverseViewProjection: inverseViewProjection,
                cameraPosition: SIMD4(camera.x, camera.y, camera.z, 1),
                flags: SIMD4(guestTexture == nil ? 0 : 1, flipY ? 1 : 0, 0, 0)
            )

            encoder.setViewport(MTLViewport(
                originX: Double(eye == 0 ? 0 : leftWidth),
                originY: 0,
                width: Double(eye == 0 ? leftWidth : rightWidth),
                height: Double(height),
                znear: 0,
                zfar: 1
            ))
            encoder.setFragmentBytes(
                &uniforms,
                length: MemoryLayout<PopinVRStereoUniforms>.stride,
                index: 0
            )
            encoder.setFragmentTexture(guestTexture ?? fallbackTexture, index: 0)
            encoder.setFragmentSamplerState(sampler, index: 0)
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
        return simd_float4x4(columns: (
            SIMD4<Float>(x, 0, 0, 0),
            SIMD4<Float>(0, y, 0, 0),
            SIMD4<Float>(0, 0, z, -1),
            SIMD4<Float>(0, 0, w, 0)
        ))
    }
}

@_silgen_name("kl_glfb_last_render_stage")
private func klLastEyeStage() -> Int32

@_silgen_name("kl_glfb_eye_mtl_texture")
private func klEyeTexture(
    _ eye: Int32,
    _ stage: Int32,
    _ outSlice: UnsafeMutablePointer<Int32>?
) -> UnsafeMutableRawPointer?

@_silgen_name("kl_glfb_eye_mtl_origin_top_left")
private func klEyeOriginTopLeft(_ eye: Int32, _ stage: Int32) -> Int32
