import Metal
import MetalKit
import QuartzCore
import simd

final class KLiOSSBSRenderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private var pipeline: MTLRenderPipelineState?
    private var frameNumber: UInt64 = 0
    private let lock = NSLock()
    private weak var hostView: MTKView?
    private var runtimeDisplayLink: CADisplayLink?
    private var runtimeCompositorStarted = false
    static var current: KLiOSSBSRenderer?

    init?(view: MTKView) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        super.init()
        Self.current = self
        hostView = view
        view.device = device
        view.colorPixelFormat = .bgra8Unorm_srgb
        view.framebufferOnly = true
        view.preferredFramesPerSecond = 60
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.delegate = self
        buildPipeline(for: view)
    }

    private func buildPipeline(for view: MTKView) {
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        struct VOut { float4 position [[position]]; float2 uv; };
        vertex VOut kl_vertex(uint id [[vertex_id]]) {
            constexpr float2 p[3] = { float2(-1.0, -1.0),
                                      float2( 3.0, -1.0),
                                      float2(-1.0,  3.0) };
            VOut o;
            o.position = float4(p[id], 0.0, 1.0);
            o.uv = p[id] * 0.5 + 0.5;
            return o;
        }
        fragment float4 kl_fragment(VOut in [[stage_in]],
                                    constant uint &eye [[buffer(0)]]) {
            float2 uv = in.uv;
            float grid = step(0.985, fract(uv.x * 12.0)) +
                         step(0.985, fract(uv.y * 8.0));
            float eyeTint = eye == 0 ? 0.12 : 0.22;
            float3 base = eye == 0
                ? float3(0.08 + eyeTint * uv.x, 0.20 + 0.25 * uv.y, 0.35)
                : float3(0.30, 0.12 + 0.20 * uv.y, 0.08 + eyeTint * uv.x);
            return float4(base + grid * 0.12, 1.0);
        }
        """
        do {
            let library = try device.makeLibrary(source: source, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "kl_vertex")
            descriptor.fragmentFunction = library.makeFunction(name: "kl_fragment")
            descriptor.colorAttachments[0].pixelFormat = view.colorPixelFormat
            pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            print("[ios-metal] pipeline creation failed: \(error)")
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    /// Switches the MTKView's CAMetalLayer from the preview renderer to Klepton's
    /// existing kl_view_mtl compositor. The compositor retries startup until the
    /// guest has created its eye textures, then presents at display-link cadence.
    func enableRuntimeCompositor() {
        guard let view = hostView else { return }
        view.isPaused = true
        view.delegate = nil
        runtimeDisplayLink?.invalidate()
        runtimeDisplayLink = CADisplayLink(target: self, selector: #selector(runtimeTick))
        runtimeDisplayLink?.add(to: .main, forMode: .common)
    }

    func stopRuntimeCompositor() {
        runtimeDisplayLink?.invalidate()
        runtimeDisplayLink = nil
        if runtimeCompositorStarted { KLiOSRuntimeStopMetal() }
        runtimeCompositorStarted = false
    }

    @objc private func runtimeTick() {
        guard let view = hostView, let layer = view.layer as? CAMetalLayer else { return }
        if !runtimeCompositorStarted {
            runtimeCompositorStarted = KLiOSRuntimeAttachMetalLayer(Unmanaged.passUnretained(layer).toOpaque()) != 0
            return
        }
        let size = layer.drawableSize
        _ = KLiOSRuntimePresentMetal(Int32(size.width), Int32(size.height))
    }

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let pass = view.currentRenderPassDescriptor,
              let pipeline,
              let command = queue.makeCommandBuffer(),
              let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }

        encoder.setRenderPipelineState(pipeline)
        let width = Double(drawable.texture.width)
        let height = Double(drawable.texture.height)
        let half = width / 2.0
        var left: UInt32 = 0
        encoder.setViewport(MTLViewport(originX: 0, originY: 0,
                                        width: half, height: height,
                                        znear: 0, zfar: 1))
        encoder.setFragmentBytes(&left, length: MemoryLayout<UInt32>.size, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        var right: UInt32 = 1
        encoder.setViewport(MTLViewport(originX: half, originY: 0,
                                        width: width - half, height: height,
                                        znear: 0, zfar: 1))
        encoder.setFragmentBytes(&right, length: MemoryLayout<UInt32>.size, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        encoder.endEncoding()
        command.present(drawable)
        command.commit()
        lock.lock()
        frameNumber &+= 1
        lock.unlock()
    }
}
