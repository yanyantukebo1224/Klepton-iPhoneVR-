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
#include "kl_reproject.h"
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

    NSError *error = nil;
    id<MTLLibrary> library = [g_dev newLibraryWithSource:
        [NSString stringWithUTF8String:kl_reproject_blit_msl()]
                                               options:nil error:&error];
    id<MTLFunction> vertex = [library newFunctionWithName:@"kl_blit_v"];
    id<MTLFunction> fragment = [library newFunctionWithName:@"kl_blit_f"];
    if (!vertex || !fragment) {
        fprintf(stderr, "  [ios-sbs] blit shader compile failed: %s\n",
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
                    "aspect-preserving letterbox\n", g_dev.name.UTF8String);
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
    int rendered = 0;
    for (int eye = 0; eye < 2; eye++) {
        int slice = 0;
        void *texture_ptr = kl_glfb_eye_mtl_texture(eye, stage, &slice);
        if (!texture_ptr) continue;
        id<MTLTexture> source = (__bridge id<MTLTexture>)texture_ptr;
        id<MTLTexture> sample = eye_array_view(source, eye);
        if (!sample) continue;

        // Each eye owns exactly half the drawable. Fit, never stretch: the
        // phone's landscape aspect is not the guest's per-eye render aspect.
        double source_w = (double)source.width;
        double source_h = (double)source.height;
        if (source_w <= 0 || source_h <= 0) continue;
        double scale = fmin(half_width / source_w, (double)pixel_height / source_h);
        double draw_w = source_w * scale;
        double draw_h = source_h * scale;
        double x = (double)eye * half_width + (half_width - draw_w) * 0.5;
        double y = ((double)pixel_height - draw_h) * 0.5;

        MTLViewport viewport = { x, y, draw_w, draw_h, 0.0, 1.0 };
        [encoder setViewport:viewport];
        kl_blit_uniforms uniforms = {
            (uint32_t)slice,
            (uint32_t)(kl_glfb_eye_mtl_origin_top_left(eye, stage) ? 1 : 0)
        };
        [encoder setFragmentTexture:sample atIndex:0];
        [encoder setFragmentBytes:&uniforms length:sizeof uniforms atIndex:0];
        [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        rendered++;
    }

    [encoder endEncoding];
    if (!rendered) {
        [command commit];
        return 0;
    }
    [command presentDrawable:drawable];
    [command commit];
    g_last_frame = frame;
    return rendered;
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
