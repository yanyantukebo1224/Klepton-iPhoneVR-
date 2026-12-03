#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <dispatch/dispatch.h>
#include "../../runtime/gfx/kl_glfb.h"

static NSMutableDictionary<NSString *, id<MTLTexture>> *gPopinVREyeTextures;

static MTLPixelFormat PopinVRPixelFormat(uint32_t glFormat) {
    switch (glFormat) {
        case 0x881A: return MTLPixelFormatRGBA16Float;      // GL_RGBA16F
        case 0x8814: return MTLPixelFormatRGBA32Float;      // GL_RGBA32F
        case 0x8058: return MTLPixelFormatRGBA8Unorm;       // GL_RGBA8
        case 0x8C43: return MTLPixelFormatRGBA8Unorm_sRGB;  // GL_SRGB8_ALPHA8
        case 0x8059: return MTLPixelFormatRGB10A2Unorm;     // GL_RGB10_A2
        default:    return MTLPixelFormatInvalid;
    }
}

/// Called by kl_glfb only after ANGLE has initialized its Metal device.
/// The texture must be allocated on that exact device for EGL_METAL_TEXTURE_ANGLE.
static int PopinVRProvideEyeTexture(int eye, int stage, int width, int height,
                                    uint32_t internalFormat,
                                    kl_mtl_eye_texture *out, void *context) {
    (void)context;
    if (!out || eye < 0 || eye > 1 || stage < 0 || stage >= KL_MTL_MAX_STAGES ||
        width <= 0 || height <= 0) return 0;

    id<MTLDevice> device = (__bridge id<MTLDevice>)kl_glfb_mtl_device();
    if (!device) return 0;

    MTLPixelFormat format = PopinVRPixelFormat(internalFormat);
    if (format == MTLPixelFormatInvalid) {
        NSLog(@"[PopinVR] unsupported guest eye format 0x%x", internalFormat);
        return 0;
    }

    @synchronized ([NSObject class]) {
        if (!gPopinVREyeTextures) gPopinVREyeTextures = [NSMutableDictionary dictionary];
        // One cache slot per eye/stage. A guest may resize its swapchain during
        // loading; replacing the slot releases the old provider reference after
        // ANGLE drops its EGLImage, instead of retaining every old resolution.
        NSString *key = [NSString stringWithFormat:@"%d:%d", eye, stage];
        id<MTLTexture> texture = gPopinVREyeTextures[key];
        if (!texture || texture.width != (NSUInteger)width ||
            texture.height != (NSUInteger)height || texture.pixelFormat != format) {
            MTLTextureDescriptor *descriptor =
                [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
                                                                    width:width
                                                                   height:height
                                                                mipmapped:NO];
            descriptor.storageMode = MTLStorageModePrivate;
            descriptor.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
            texture = [device newTextureWithDescriptor:descriptor];
            if (!texture) {
                NSLog(@"[PopinVR] failed to allocate eye texture %dx%d fmt=%lu",
                      width, height, (unsigned long)format);
                return 0;
            }
            gPopinVREyeTextures[key] = texture;
        }

        out->texture = (__bridge void *)texture;
        out->slice = 0;
        out->w = (int)texture.width;
        out->h = (int)texture.height;
        return 1;
    }
}

void popinvr_install_mtl_eye_provider(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        kl_glfb_set_mtl_provider(PopinVRProvideEyeTexture, NULL);
        NSLog(@"[PopinVR] ANGLE Metal eye-texture provider registered");
    });
}
