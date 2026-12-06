// iOS side-by-side stereo compositor.
//
// The macOS kl_view_mtl compositor is deliberately a ONE-EYE diagnostic
// viewer. Reusing it on iPhone stretched a single eye across the whole screen.
// This compositor presents both OVR eye textures in separate half-width
// viewports, preserving each eye's aspect ratio in physical drawable pixels.
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

#include "kl_ios_sbs.h"
#include "kl_glfb.h"
#include "kl_ovrp.h"
#include "kl_vulkan.h"

static id<MTLDevice> g_dev;
static id<MTLCommandQueue> g_queue;
static id<MTLRenderPipelineState> g_pipeline;
static id<MTLSamplerState> g_sampler;
static id<MTLSharedEvent> g_event;
static CAMetalLayer *g_layer;
static int g_started;
static uint64_t g_last_frame;
static void *g_view_source[2];
static id<MTLTexture> g_eye_view[2];

static id<MTLTexture> eye_array_view(id<MTLTexture> src, int eye) {
    if (!src) return nil;
    if (src.textureType == MTLTextureType2DArray) return src;
    if (g_view_source[eye] == (__bridge void *)src && g_eye_view[eye])
        return g_eye_view[eye];

    id<MTLTexture> view = [src newTextureViewWithPixelFormat:src.pixelFormat
                                                 textureType:MTLTextureType2DArray
                                                      levels:NSMakeRange(0, src.mipmapLevelCount)
                                                      slices:NSMakeRange(0, 1)];
    if (!view) {
        fprintf(stderr, "  [ios-sbs] eye %d: could not create a 2D-array view "
                        "for Metal texture type %u\n", eye, (unsigned)src.textureType);
        return nil;
    }
    g_view_source[eye] = (__bridge void *)src;
    g_eye_view[eye] = view;
    return view;
}

int kl_ios_sbs_start(void *metal_layer) {
    if (g_started) return 1;
    if (!metal_layer) return 0;

    int stage = kl_ovrp_last_complete_stage();
    if (stage < 0) stage = 0;
    void *first = kl_glfb_eye_mtl_texture(0, stage, NULL);
    if (!first) first = kl_glfb_eye_mtl_texture(1, stage, NULL);
    if (!first) return 0; // Unity has not created its eye swapchain yet.

    g_dev = ((__bridge id<MTLTexture>)first).device;
    if (!g_dev) return 0;
    g_queue = [g_dev newCommandQueue];
    g_event = [g_dev newSharedEvent];
    if (!g_queue || !g_event) {
        fprintf(stderr, "  [ios-sbs] failed to create Metal command queue/shared event\n");
        g_queue = nil;
        g_event = nil;
        g_dev = nil;
        return 0;
    }

    static const char *shader_source =
        "#include <metal_stdlib>\n"
        "using namespace metal;\n"
        "struct KLSBSUniforms { uint slice; uint flip_y; packed_float4 uv_rect; };\n"
        "struct KLSBSOut { float4 position [[position]]; float2 uv; };\n"
        "vertex KLSBSOut kl_sbs_vertex(uint id [[vertex_id]]) {\n"
        "  constexpr float2 p[3] = { float2(-1.0,-1.0), float2(3.0,-1.0), float2(-1.0,3.0) };\n"
        "  KLSBSOut o; o.position = float4(p[id],0.0,1.0); o.uv = p[id]*0.5+0.5; return o;\n"
        "}\n"
        "fragment float4 kl_sbs_fragment(KLSBSOut in [[stage_in]], texture2d_array<float> source [[texture(0)]], sampler smp [[sampler(0)]], constant KLSBSUniforms &u [[buffer(0)]]) {\n"
        "  float2 uv = in.uv; if (u.flip_y != 0) uv.y = 1.0 - uv.y;\n"
        "  uv = u.uv_rect.xy + uv * u.uv_rect.zw; return source.sample(smp, uv, u.slice);\n"
        "}\n";
    NSError *error = nil;
    id<MTLLibrary> library = [g_dev newLibraryWithSource:[NSString stringWithUTF8String:shader_source] options:nil error:&error];
    id<MTLFunction> vertex = [library newFunctionWithName:@"kl_sbs_vertex"];
    id<MTLFunction> fragment = [library newFunctionWithName:@"kl_sbs_fragment"];
    if (!vertex || !fragment) {
        fprintf(stderr, "  [ios-sbs] stereo shader compile failed: %s\\n",
                error.localizedDescription.UTF8String ?: "unknown error");
        g_queue = nil; g_event = nil; g_dev = nil;
        return 0;
    }

    MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
    pd.vertexFunction = vertex;
    pd.fragmentFunction = fragment;
    pd.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm_sRGB;
    g_pipeline = [g_dev newRenderPipelineStateWithDescriptor:pd error:&error];
    if (!g_pipeline) {
        fprintf(stderr, "  [ios-sbs] pipeline creation failed: %s\n",
                error.localizedDescription.UTF8String ?: "unknown error");
        g_queue = nil; g_event = nil; g_dev = nil;
        return 0;
    }

    MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new];
    sd.minFilter = MTLSamplerMinMagFilterLinear;
    sd.magFilter = MTLSamplerMinMagFilterLinear;
    sd.sAddressMode = MTLSamplerAddressModeClampToEdge;
    sd.tAddressMode = MTLSamplerAddressModeClampToEdge;
    g_sampler = [g_dev newSamplerStateWithDescriptor:sd];

    g_layer = (__bridge CAMetalLayer *)metal_layer;
    g_layer.device = g_dev;
    g_layer.pixelFormat = MTLPixelFormatBGRA8Unorm_sRGB;
    g_layer.framebufferOnly = YES;
    g_layer.presentsWithTransaction = NO;

    // GL's queue signals this event at the guest's completed-frame boundary.
    // Vulkan publishes a CPU-completed serial instead and must not wait on it.
    if (kl_glfb_mtl_device())
        kl_glfb_set_gpu_fence((__bridge void *)g_event);

    g_last_frame = 0;
    g_started = 1;
    fprintf(stderr, "  [ios-sbs] stereo compositor ready on %s; two eye viewports, "
                    "aspect-correct center crop\n", g_dev.name.UTF8String);
    return 1;
}

int kl_ios_sbs_present(int pixel_width, int pixel_height) {
    if (!g_started || !g_layer || pixel_width <= 0 || pixel_height <= 0) return 0;

    int stage = kl_ovrp_last_complete_stage();
    if (stage < 0) stage = 0;
    if (!kl_ovrp_eye_layer_live()) return 0;

    int fenced = 0;
    uint64_t frame = kl_glfb_gpu_fence_value();
    if (frame) fenced = 1;
    else frame = (uint64_t)kl_vulkan_frame_serial();
    if (!frame || frame == g_last_frame) return 0;

    CGSize wanted = CGSizeMake(pixel_width, pixel_height);
    if (!CGSizeEqualToSize(g_layer.drawableSize, wanted))
        g_layer.drawableSize = wanted;

    id<CAMetalDrawable> drawable = [g_layer nextDrawable];
    if (!drawable) return 0;
    id<MTLCommandBuffer> command = [g_queue commandBuffer];
    if (!command) return 0;
    if (fenced) [command encodeWaitForEvent:g_event value:frame];

    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = drawable.texture;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1);
    id<MTLRenderCommandEncoder> encoder =
        [command renderCommandEncoderWithDescriptor:pass];
    if (!encoder) return 0;
    [encoder setRenderPipelineState:g_pipeline];
    [encoder setFragmentSamplerState:g_sampler atIndex:0];

    const double half_width = (double)pixel_width * 0.5;
    int rendered_count = 0;
    for (int eye = 0; eye < 2; eye++) {
        int slice = 0;
        void *texture_ptr = kl_glfb_eye_mtl_texture(eye, stage, &slice);
        if (!texture_ptr) continue;
        id<MTLTexture> source = (__bridge id<MTLTexture>)texture_ptr;
        id<MTLTexture> sample = eye_array_view(source, eye);
        if (!sample) continue;

        // The guest may render each eye into a different sub-rectangle of a
        // shared symmetric-projection texture. Crop only when the frame record
        // says which allocation those pixel coordinates belong to.
        double source_w = (double)source.width;
        double source_h = (double)source.height;
        float uv_rect[4] = { 0.f, 0.f, 1.f, 1.f };
        kl_ovrp_render_pose rendered;
        if (kl_ovrp_stage_render_pose(stage, &rendered)) {
            const int *vp = rendered.viewport[eye];
            if (vp[2] > 0 && vp[3] > 0 &&
                rendered.viewport_of[0] == (int)source.width &&
                rendered.viewport_of[1] == (int)source.height) {
                uv_rect[0] = (float)vp[0] / (float)source.width;
                uv_rect[1] = (float)vp[1] / (float)source.height;
                uv_rect[2] = (float)vp[2] / (float)source.width;
                uv_rect[3] = (float)vp[3] / (float)source.height;
                source_w = vp[2];
                source_h = vp[3];
            }
        }
        if (source_w <= 0 || source_h <= 0) continue;

        // Fill the complete per-eye panel without distorting the image.
        // When the phone eye-panel aspect differs from the guest render aspect,
        // crop the center of the source UV rectangle instead of letterboxing.
        const double target_aspect = half_width / (double)pixel_height;
        const double source_aspect = source_w / source_h;
        if (source_aspect > target_aspect) {
            const float crop = (float)(target_aspect / source_aspect);
            const float old_width = uv_rect[2];
            uv_rect[0] += old_width * (1.0f - crop) * 0.5f;
            uv_rect[2] = old_width * crop;
        } else if (source_aspect < target_aspect) {
            const float crop = (float)(source_aspect / target_aspect);
            const float old_height = uv_rect[3];
            uv_rect[1] += old_height * (1.0f - crop) * 0.5f;
            uv_rect[3] = old_height * crop;
        }

        // A fixed half-screen viewport keeps both eyes the same physical size.
        MTLViewport viewport = {
            (double)eye * half_width, 0.0, half_width,
            (double)pixel_height, 0.0, 1.0
        };
        [encoder setViewport:viewport];
        struct {
            uint32_t slice;
            uint32_t flip_y;
            float uv_rect[4];
        } uniforms = {
            (uint32_t)slice,
            (uint32_t)(kl_glfb_eye_mtl_origin_top_left(eye, stage) ? 1 : 0),
            { uv_rect[0], uv_rect[1], uv_rect[2], uv_rect[3] }
        };
        [encoder setFragmentTexture:sample atIndex:0];
        [encoder setFragmentBytes:&uniforms length:sizeof uniforms atIndex:0];
        [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        rendered_count++;
    }

    [encoder endEncoding];
    // Always release the drawable, even while the guest is still creating
    // its second eye texture. The Swift overlay remains until BOTH eyes arrive.
    [command presentDrawable:drawable];
    [command commit];
    g_last_frame = (rendered_count == 2) ? frame : 0;
    return rendered_count;
}

int kl_ios_sbs_has_frame(void) {
    return g_started && g_last_frame != 0;
}

void kl_ios_sbs_stop(void) {
    if (!g_started) return;
    if (kl_glfb_mtl_device()) kl_glfb_set_gpu_fence(NULL);
    g_started = 0;
    g_pipeline = nil;
    g_sampler = nil;
    g_event = nil;
    g_queue = nil;
    g_layer = nil;
    g_dev = nil;
    g_last_frame = 0;
    for (int eye = 0; eye < 2; eye++) {
        g_view_source[eye] = NULL;
        g_eye_view[eye] = nil;
    }
}
