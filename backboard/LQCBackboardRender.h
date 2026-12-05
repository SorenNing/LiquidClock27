#pragma once
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <stdint.h>
#include <stddef.h>

#define LQC_MASK_SHARED_PATH "/var/mobile/Library/Accessibility/liquidclock-mask-shared.bin"
#define LQC_BACKBOARD_GUARD_PATH "/var/mobile/Library/Accessibility/liquidclock-backboardd-guard.bin"
#define LQC_PREFERENCE_DOMAIN "com.ning.liquidclock"
#define LQC_PARAMETERS_RELOADED_NOTIFY "com.ning.liquidclock.glass/ParametersReloaded"
#define LQC_PREFS_CHANGED_NOTIFY "com.ning.liquidclock/ReloadPrefs"

typedef float LQCFloat2 __attribute__((ext_vector_type(2)));
typedef float LQCFloat4 __attribute__((ext_vector_type(4)));

struct LQCUniforms {
    LQCFloat2 resolution;               // 0x00
    LQCFloat2 outputResolution;         // 0x08
    LQCFloat2 screenResolution;         // 0x10
    LQCFloat2 cardOrigin;               // 0x18
    LQCFloat2 wallpaperResolution;      // 0x20
    LQCFloat2 lensOrigin;               // 0x28
    float radius;                       // 0x30
    float bezelWidth;                   // 0x34
    float glassThickness;               // 0x38
    float refractionScale;              // 0x3c
    float refractiveIndex;              // 0x40
    float clarityBoost;                 // 0x44
    LQCFloat2 wallpaperOrigin;          // 0x48
    LQCFloat2 samplingTransformX;       // 0x50
    LQCFloat2 samplingTransformY;       // 0x58
    LQCFloat2 samplingTransformOffset;  // 0x60
    float samplingOrientation;          // 0x68
    float backdropZoom;                 // 0x6c
    float shapeScale;                   // 0x70
    float reservedPad;                  // 0x74
    LQCFloat2 shapeOrigin;              // 0x78
    LQCFloat2 shapeSize;                // 0x80
    float useGlyphMask;                 // 0x88
    float dispersionStrength;           // 0x8c
    float fresnelGlareStrength;         // 0x90
    float borderWidthPixels;            // 0x94
    LQCFloat4 tintColor;                // 0xa0
};

struct LQCHostParameters {
    const char *filterName;
    const char *hostName;
    uint32_t atom;
    float radiusRatio;
    float bezelWidth;
    float glassThickness;
    float refractionScale;
    float refractiveIndex;
    float dispersionStrength;
    float tintLight[4];
    float tintDark[4];
    uint32_t reserved;
};

struct LQCMaskSharedHeader {
    uint32_t magic;
    uint32_t version;
    uint64_t capacity;
    uint64_t sequence;
    uint64_t generation;
    uint32_t width;
    uint32_t height;
    uint64_t payloadBytes;
    float pixelsPerPoint;
    float bezelWidthPoints;
};

struct LQCResolvedHost {
    LQCHostParameters parameters;
    bool dark;
    float clarityBoost;
    float fresnelGlareStrength;
};

struct LQCRendererLayout {
    ptrdiff_t filterAtomOffset;
    ptrdiff_t sourceTextureOffset;
    ptrdiff_t destinationTextureOffset;
    ptrdiff_t contextDestinationOffset;
    ptrdiff_t commandBufferOffset;
};

typedef void (*LQCGaussianRender13)(
    void *self, void *filter, uintptr_t opaque2, void *context, float opacity,
    void *sourceSurface, float scale, uintptr_t flags,
    uintptr_t opaque6, uintptr_t opaque7, uintptr_t opaque8);

typedef void (*LQCGaussianRender14)(
    void *self, void *filter, uintptr_t opaque2, void *context, float opacity,
    void *sourceSurface, float scale, double opaqueD2,
    uintptr_t opaque5, uintptr_t opaque6, uintptr_t opaque7);

typedef void (*LQCStopEncodersFnPtr)(void *context);

struct LQCRendererBindings {
    LQCRendererLayout layout;
    LQCGaussianRender13 previousRender13;
    LQCGaussianRender14 previousRender14;
    LQCStopEncodersFnPtr stopEncoders;
    bool (*copyResolvedHost)(uint32_t atom, LQCResolvedHost *out);
    void (*logMessage)(const char *message);
};

#ifdef __cplusplus
extern "C" {
#endif

bool LQCRenderConfigure(const LQCRendererBindings *bindings);
LQCRendererLayout LQCRenderLayoutForOS(unsigned major, ptrdiff_t commandBufferOffset);

void LQCRender13(void *, void *, uintptr_t, void *, float,
                 void *, float, uintptr_t, uintptr_t, uintptr_t, uintptr_t);
void LQCRender14(void *, void *, uintptr_t, void *, float,
                 void *, float, double, uintptr_t, uintptr_t, uintptr_t);

bool LQCRenderEnsureLibrary(id<MTLDevice> device);
id<MTLRenderPipelineState> LQCRenderPipeline(id<MTLDevice> device, MTLPixelFormat format);
id<MTLTexture> LQCRenderMaskTexture(id<MTLDevice> device,
                                    float *pixelsPerPoint, float *bezelWidthPoints);
void LQCRenderShutdown(void);

#ifdef __cplusplus
}
static_assert(sizeof(LQCUniforms) == 0xb0 && alignof(LQCUniforms) == 16, "MSL ABI");
static_assert(offsetof(LQCUniforms, clarityBoost) == 0x44, "clarity offset");
static_assert(offsetof(LQCUniforms, tintColor) == 0xa0, "tint offset");
static_assert(sizeof(LQCHostParameters) == 0x50, "host stride");
static_assert(offsetof(LQCHostParameters, tintLight) == 0x2c, "host tint");
static_assert(offsetof(LQCHostParameters, tintDark) == 0x3c, "host tint dark");
static_assert(sizeof(LQCMaskSharedHeader) == 0x38, "mask header");
#endif
