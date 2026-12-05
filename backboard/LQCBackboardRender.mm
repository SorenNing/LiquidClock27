#import "LQCBackboardRender.h"
#import <os/lock.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <math.h>
#include <string.h>

#define LQC_UOFF(f, n) static_assert(offsetof(LQCUniforms, f) == (n), #f)
LQC_UOFF(resolution, 0x00);
LQC_UOFF(outputResolution, 0x08);
LQC_UOFF(screenResolution, 0x10);
LQC_UOFF(cardOrigin, 0x18);
LQC_UOFF(wallpaperResolution, 0x20);
LQC_UOFF(lensOrigin, 0x28);
LQC_UOFF(radius, 0x30);
LQC_UOFF(bezelWidth, 0x34);
LQC_UOFF(glassThickness, 0x38);
LQC_UOFF(refractionScale, 0x3c);
LQC_UOFF(refractiveIndex, 0x40);
LQC_UOFF(clarityBoost, 0x44);
LQC_UOFF(wallpaperOrigin, 0x48);
LQC_UOFF(samplingTransformX, 0x50);
LQC_UOFF(samplingTransformY, 0x58);
LQC_UOFF(samplingTransformOffset, 0x60);
LQC_UOFF(samplingOrientation, 0x68);
LQC_UOFF(backdropZoom, 0x6c);
LQC_UOFF(shapeScale, 0x70);
LQC_UOFF(shapeOrigin, 0x78);
LQC_UOFF(shapeSize, 0x80);
LQC_UOFF(useGlyphMask, 0x88);
LQC_UOFF(dispersionStrength, 0x8c);
LQC_UOFF(fresnelGlareStrength, 0x90);
LQC_UOFF(borderWidthPixels, 0x94);
LQC_UOFF(tintColor, 0xa0);
#undef LQC_UOFF

static const char kLQCShaderSource[] = {
#include "LQCGlassShader.inc"
    , 0
};

namespace {
LQCRendererBindings gBindings{};
bool gConfigured = false;
os_unfair_lock gLibraryLock = OS_UNFAIR_LOCK_INIT;
os_unfair_lock gUniformLock = OS_UNFAIR_LOCK_INIT;
os_unfair_lock gMaskLock = OS_UNFAIR_LOCK_INIT;
bool gLibraryAttempted = false;
id<MTLLibrary> gLibrary;
NSMutableDictionary<NSNumber *, id<MTLRenderPipelineState>> *gPipelines;
id<MTLBuffer> gUniformBuffer;
id<MTLTexture> gMaskTexture;
NSMutableData *gMaskData;
void *gMaskMapping = MAP_FAILED;
size_t gMaskMappingSize = 0;
uint32_t gMaskWidth = 0, gMaskHeight = 0;
uint64_t gMaskGeneration = 0, gUploadedGeneration = 0;
float gMaskPixelsPerPoint = 2.0f, gMaskBezelPoints = 0.0f;

struct Lock {
    os_unfair_lock *lock;
    explicit Lock(os_unfair_lock *p) : lock(p) { os_unfair_lock_lock(lock); }
    ~Lock() { os_unfair_lock_unlock(lock); }
    Lock(const Lock &) = delete;
    Lock &operator=(const Lock &) = delete;
};

struct RenderCall {
    void *self, *filter;
    uintptr_t opaque2;
    void *context;
    float opacity;
    void *surface;
    float scale;
    uintptr_t flags, tail0, tail1, tail2;
    bool legacy;
    double opaqueD2;
};

static void Log(const char *message) {
    if (gBindings.logMessage) gBindings.logMessage(message);
}

static void LogError(NSString *prefix, NSError *error) {
    Log([[NSString stringWithFormat:@"%@: %@", prefix, error.localizedDescription] UTF8String]);
}

template<class T> static T Read(const void *base, ptrdiff_t offset) {
    T value;
    memcpy(&value, static_cast<const uint8_t *>(base) + offset, sizeof(value));
    return value;
}

static id ReadObject(const void *base, ptrdiff_t offset) {
    return (__bridge id)Read<void *>(base, offset);
}

static bool CopyUniformTemplate(id<MTLDevice> device, NSUInteger width, NSUInteger height, LQCUniforms &out) {
    Lock guard(&gUniformLock);
    if (!gUniformBuffer) {
        gUniformBuffer = [device newBufferWithLength:sizeof(LQCUniforms) options:0];
        if (!gUniformBuffer) return false;
        auto *u = static_cast<LQCUniforms *>(gUniformBuffer.contents);
        memset(u, 0, sizeof(*u));
        u->screenResolution = {750.0f, 1334.0f};
        u->glassThickness = 20.0f;
        u->refractionScale = 2.85f;
        u->refractiveIndex = 1.85f;
        u->clarityBoost = 0.72f;
        u->samplingTransformX = {1.0f, 0.0f};
        u->samplingTransformY = {0.0f, 1.0f};
        u->samplingOrientation = 1.0f;
        u->backdropZoom = 1.0f;
        u->shapeScale = 1.0f;
        u->dispersionStrength = 1.5f;
        u->fresnelGlareStrength = 0.50f;
        u->borderWidthPixels = 2.0f;
    }
    auto *u = static_cast<LQCUniforms *>(gUniformBuffer.contents);
    LQCFloat2 dims = {float(width), float(height)};
    u->resolution = dims;
    u->outputResolution = dims;
    u->wallpaperResolution = dims;
    u->lensOrigin = {0.0f, 0.0f};
    u->radius = fminf(dims.x, dims.y) * 0.125f;
    u->bezelWidth = 18.0f;
    memcpy(&out, u, sizeof(out));
    return true;
}

struct __attribute__((packed)) MaskSnapshotHeader {
    uint32_t magic, width, height;
    float pixelsPerPoint, bezelWidthPoints;
    uint64_t generation;
};
static_assert(sizeof(MaskSnapshotHeader) == 0x1c, "mask NSData prefix");

static void UpdateMaskSnapshot() {
    if (gMaskMapping == MAP_FAILED) {
        int fd = open(LQC_MASK_SHARED_PATH, O_RDONLY | O_CLOEXEC);
        if (fd < 0) return;
        struct stat st{};
        if (fstat(fd, &st) == 0 && st.st_size >= 0x38) {
            void *mapping = mmap(nullptr, size_t(st.st_size), PROT_READ, MAP_SHARED, fd, 0);
            if (mapping != MAP_FAILED) {
                gMaskMapping = mapping;
                gMaskMappingSize = size_t(st.st_size);
            }
        }
        close(fd);
    }
    if (gMaskMapping == MAP_FAILED) return;
    auto *p = static_cast<const LQCMaskSharedHeader *>(gMaskMapping);
    for (unsigned attempt = 0; attempt < 3; ++attempt) {
        uint64_t sequence = __atomic_load_n(&p->sequence, __ATOMIC_ACQUIRE);
        if (!sequence || (sequence & 1)) break;
        LQCMaskSharedHeader h;
        memcpy(&h, p, sizeof(h));
        if (h.magic != 0x4C514D34U || h.version != 1 || !h.width || !h.height ||
            h.capacity < h.payloadBytes || gMaskMappingSize - 0x38 < h.payloadBytes ||
            h.payloadBytes != uint64_t(h.width) * h.height ||
            !isfinite(h.pixelsPerPoint) || h.pixelsPerPoint < 0.5f || h.pixelsPerPoint > 4.0f ||
            !isfinite(h.bezelWidthPoints) || h.bezelWidthPoints < 0.0f || h.bezelWidthPoints > 100.0f) {
            break;
        }
        if (h.generation == gMaskGeneration) break;
        MaskSnapshotHeader prefix{0x4C514333U, h.width, h.height,
                                  h.pixelsPerPoint, h.bezelWidthPoints, h.generation};
        NSMutableData *data = [NSMutableData dataWithBytes:&prefix length:sizeof(prefix)];
        [data appendBytes:static_cast<const uint8_t *>(gMaskMapping) + 0x38
                   length:size_t(h.payloadBytes)];
        uint64_t after = __atomic_load_n(&p->sequence, __ATOMIC_ACQUIRE);
        if (sequence != after || (after & 1)) continue;
        gMaskData = data;
        gMaskWidth = h.width;
        gMaskHeight = h.height;
        gMaskPixelsPerPoint = h.pixelsPerPoint;
        gMaskBezelPoints = h.bezelWidthPoints;
        gMaskGeneration = h.generation;
        break;
    }
}

static void RunStock(const RenderCall &a) {
    if (a.legacy && gBindings.previousRender14) {
        gBindings.previousRender14(a.self, a.filter, a.opaque2, a.context, a.opacity,
            a.surface, 0.0f, a.opaqueD2, a.tail0, a.tail1, a.tail2);
    } else if (gBindings.previousRender13) {
        gBindings.previousRender13(a.self, a.filter, a.opaque2, a.context, a.opacity,
            a.surface, 0.0f, a.flags, a.tail0, a.tail1, a.tail2);
    }
}

static id<MTLTexture> ApplyHost(LQCUniforms &u, const LQCResolvedHost &resolved,
                                float scale, id<MTLDevice> device)
{
    const LQCHostParameters &h = resolved.parameters;
    float shortest = fminf(u.resolution.x, u.resolution.y);
    float factor = fmaxf(scale + scale, 0.1f);
    u.radius = shortest * h.radiusRatio;
    u.bezelWidth = fminf(factor * h.bezelWidth, shortest * 0.5f);
    u.glassThickness = h.glassThickness;
    u.refractionScale = h.refractionScale;
    u.refractiveIndex = h.refractiveIndex;
    u.clarityBoost = resolved.clarityBoost;
    u.dispersionStrength = h.dispersionStrength;
    u.fresnelGlareStrength = resolved.fresnelGlareStrength;
    u.borderWidthPixels = factor;
    const float *tint = resolved.dark ? h.tintDark : h.tintLight;
    memcpy(&u.tintColor, tint, sizeof(u.tintColor));
    u.backdropZoom = 1.0f;
    u.shapeScale = 1.0f;

    if (strcmp(h.hostName, "Clock") == 0) {
        float ppp = 2.0f, bezelPoints = 0.0f;
        id<MTLTexture> mask = LQCRenderMaskTexture(device, &ppp, &bezelPoints);
        u.useGlyphMask = mask ? 1.0f : 0.0f;
        if (mask) {
            float pointsW = float(mask.width) / ppp;
            float pointsH = float(mask.height) / ppp;
            float sx = pointsW > 0.0f ? u.resolution.x / pointsW : 1.0f;
            float sy = pointsH > 0.0f ? u.resolution.y / pointsH : 1.0f;
            float sMin = fminf(sx, sy);
            u.bezelWidth = fmaxf(fmaxf(bezelPoints, h.bezelWidth) * sMin, 2.0f);
        }
        return mask;
    }
    return nil;
}

static bool DimensionMatches(NSUInteger source, NSUInteger destination) {
    return destination >= source ? (destination - source <= 64) : (source - destination <= 8);
}

static void Render(const RenderCall &a) {
    if (!gConfigured) { Log("renderer bindings unavailable"); return; }
    const LQCRendererLayout &layout = gBindings.layout;
    if (layout.commandBufferOffset < 0 || layout.sourceTextureOffset < 0) return;

    id<MTLCommandBuffer> initialCommand = ReadObject(a.context, layout.commandBufferOffset);
    id<MTLTexture> source = ReadObject(a.surface, layout.sourceTextureOffset);
    if (!initialCommand || !source) return;
    id<MTLDevice> device = source.device;
    if (!device) return;
    NSUInteger width = source.width, height = source.height;
    if (!width || !height) return;
    if (!LQCRenderEnsureLibrary(device)) return;

    LQCUniforms uniforms;
    if (!CopyUniformTemplate(device, width, height, uniforms)) return;
    uint32_t atom = a.filter ? Read<uint32_t>(a.filter, layout.filterAtomOffset) : 0;
    LQCResolvedHost host{};
    if (!gBindings.copyResolvedHost(atom, &host) || !host.parameters.hostName) {
        Log("resolved host missing; kept stock pass");
        return;
    }
    id<MTLTexture> mask = ApplyHost(uniforms, host, a.scale, device);

    RunStock(a);
    if (layout.contextDestinationOffset < 0 || layout.destinationTextureOffset < 0) return;
    void *destinationSurface = Read<void *>(a.context, layout.contextDestinationOffset);
    if (reinterpret_cast<uintptr_t>(destinationSurface) < 0x10000) return;
    id<MTLTexture> destination = ReadObject(destinationSurface, layout.destinationTextureOffset);
    if (!destination) return;
    id<MTLCommandBuffer> command = ReadObject(a.context, layout.commandBufferOffset);
    if (!command || !DimensionMatches(width, destination.width) ||
        !DimensionMatches(height, destination.height) || destination.device != device ||
        !(destination.usage & MTLTextureUsageRenderTarget)) {
        Log("unusable CA destination; kept stock pass");
        return;
    }
    uniforms.outputResolution = {float(destination.width), float(destination.height)};
    if (!gBindings.stopEncoders) { Log("null stopEncoders; kept stock pass"); return; }
    gBindings.stopEncoders(a.context);

    command = ReadObject(a.context, layout.commandBufferOffset);
    if (!command) { Log("command buffer unavailable after stopEncoders"); return; }
    id<MTLRenderPipelineState> pipeline = LQCRenderPipeline(device, destination.pixelFormat);
    if (!pipeline) { Log("no render pipeline; kept stock pass"); return; }

    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = destination;
    pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> encoder = [command renderCommandEncoderWithDescriptor:pass];
    if (!encoder) { Log("nil render encoder"); return; }
    [encoder setRenderPipelineState:pipeline];
    [encoder setFragmentTexture:source atIndex:0];
    [encoder setFragmentTexture:mask atIndex:1];
    [encoder setFragmentBytes:&uniforms length:sizeof(uniforms) atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [encoder endEncoding];
}
} // namespace

LQCRendererLayout LQCRenderLayoutForOS(unsigned major, ptrdiff_t commandBufferOffset) {
    LQCRendererLayout l;
    l.filterAtomOffset = major < 15 ? 0x14 : 0x18;
    l.sourceTextureOffset = l.destinationTextureOffset = major < 17 ? 0x58 : 0x60;
    l.contextDestinationOffset = major == 16 ? 0x110 :
        ((major >= 18 || major == 15) ? 0x108 : 0xf8);
    l.commandBufferOffset = commandBufferOffset;
    return l;
}

bool LQCRenderConfigure(const LQCRendererBindings *bindings) {
    if (!bindings || !bindings->copyResolvedHost ||
        (!bindings->previousRender13 && !bindings->previousRender14) ||
        !bindings->stopEncoders || bindings->layout.filterAtomOffset < 0 ||
        bindings->layout.sourceTextureOffset < 0 ||
        bindings->layout.destinationTextureOffset < 0 ||
        bindings->layout.contextDestinationOffset < 0) {
        return false;
    }
    gBindings = *bindings;
    gPipelines = [NSMutableDictionary dictionary];
    gConfigured = true;
    return true;
}

bool LQCRenderEnsureLibrary(id<MTLDevice> device) {
    Lock guard(&gLibraryLock);
    if (!gLibraryAttempted) {
        gLibraryAttempted = true;
        NSString *source = [NSString stringWithUTF8String:kLQCShaderSource];
        NSError *error = nil;
        gLibrary = [device newLibraryWithSource:source options:nil error:&error];
        if (!gLibrary) LogError(@"Metal compile failed", error);
        else Log("LiquidClock shader library ready");
    }
    return gLibrary != nil;
}

id<MTLRenderPipelineState> LQCRenderPipeline(id<MTLDevice> device, MTLPixelFormat format) {
    if (!LQCRenderEnsureLibrary(device)) return nil;
    Lock guard(&gLibraryLock);
    if (!gPipelines) return nil;
    id<MTLRenderPipelineState> pipeline = gPipelines[@(format)];
    if (pipeline) return pipeline;
    id<MTLFunction> vertex = [gLibrary newFunctionWithName:@"lqcGlassVertex"];
    id<MTLFunction> fragment = [gLibrary newFunctionWithName:@"lqcGlassFragment"];
    MTLRenderPipelineDescriptor *descriptor = [MTLRenderPipelineDescriptor new];
    descriptor.vertexFunction = vertex;
    descriptor.fragmentFunction = fragment;
    descriptor.colorAttachments[0].pixelFormat = format;
    NSError *error = nil;
    pipeline = [device newRenderPipelineStateWithDescriptor:descriptor error:&error];
    if (pipeline) gPipelines[@(format)] = pipeline;
    else LogError([NSString stringWithFormat:@"render pipeline failed fmt=%lu", (unsigned long)format], error);
    return pipeline;
}

id<MTLTexture> LQCRenderMaskTexture(id<MTLDevice> device,
                                    float *pixelsPerPoint, float *bezelWidthPoints) {
    Lock guard(&gMaskLock);
    UpdateMaskSnapshot();
    if (pixelsPerPoint) *pixelsPerPoint = gMaskPixelsPerPoint;
    if (bezelWidthPoints) *bezelWidthPoints = gMaskBezelPoints;
    if (!gMaskData || !gMaskWidth || !gMaskHeight) return nil;
    if (!gMaskTexture || gUploadedGeneration != gMaskGeneration || gMaskTexture.device != device) {
        MTLTextureDescriptor *descriptor = [MTLTextureDescriptor
            texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm
                                         width:gMaskWidth height:gMaskHeight mipmapped:NO];
        descriptor.usage = MTLTextureUsageShaderRead;
        id<MTLTexture> texture = [device newTextureWithDescriptor:descriptor];
        if (texture) {
            [texture replaceRegion:MTLRegionMake2D(0, 0, gMaskWidth, gMaskHeight)
                       mipmapLevel:0
                         withBytes:static_cast<const uint8_t *>(gMaskData.bytes) + 0x1c
                       bytesPerRow:gMaskWidth];
            gMaskTexture = texture;
            gUploadedGeneration = gMaskGeneration;
        }
    }
    return gMaskTexture;
}

void LQCRender13(void *self, void *filter, uintptr_t opaque2, void *context,
                 float opacity, void *surface, float scale, uintptr_t flags,
                 uintptr_t opaque6, uintptr_t opaque7, uintptr_t opaque8) {
    Render({self, filter, opaque2, context, opacity, surface, scale, flags,
            opaque6, opaque7, opaque8, false, 0.0});
}

void LQCRender14(void *self, void *filter, uintptr_t opaque2, void *context,
                 float opacity, void *surface, float scale, double opaqueD2,
                 uintptr_t opaque5, uintptr_t opaque6, uintptr_t opaque7) {
    Render({self, filter, opaque2, context, opacity, surface, scale, 0,
            opaque5, opaque6, opaque7, true, opaqueD2});
}

void LQCRenderShutdown(void) {
    gConfigured = false;
    gUniformBuffer = nil;
    gLibrary = nil;
    gPipelines = nil;
    gMaskTexture = nil;
    gMaskData = nil;
    if (gMaskMapping != MAP_FAILED) munmap(gMaskMapping, gMaskMappingSize);
    gMaskMapping = MAP_FAILED;
    gMaskMappingSize = 0;
    gLibraryAttempted = false;
    gMaskWidth = gMaskHeight = 0;
    gMaskGeneration = gUploadedGeneration = 0;
    gMaskPixelsPerPoint = 2.0f;
    gMaskBezelPoints = 0.0f;
    gBindings = {};
}
