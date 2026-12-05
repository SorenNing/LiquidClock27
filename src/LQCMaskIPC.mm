#import "LQCMaskIPC.h"
#import "LQCRuntime.h"
#include <sys/mman.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

struct LQCMaskHeader {
    uint32_t magic;
    uint32_t version;
    uint64_t capacity;
    uint64_t sequence;
    uint64_t generation;
    uint32_t width;
    uint32_t height;
    uint64_t length;
    float scale;
    float bezelPoints;
};
static_assert(sizeof(LQCMaskHeader) == 56, "mask header size");
static_assert(offsetof(LQCMaskHeader, sequence) == 16, "mask sequence offset");

static constexpr size_t LQCMaskCapacity = 0x2000000;
static LQCMaskHeader *gMapping = nullptr;
static void *gAlphaBuf = nullptr;
static size_t gAlphaCapacity = 0;
static uint64_t gGeneration = 0;

static void LQCMapMaskMemory(void) {
    int fd = open(LQC_MASK_SHARED_PATH, O_RDWR | O_CREAT | O_CLOEXEC, 0666);
    if (fd < 0) {
        LQCLog(@"Mask mmap open failed");
        return;
    }
    if (ftruncate(fd, (off_t)(LQCMaskCapacity + sizeof(LQCMaskHeader))) == 0) {
        fchmod(fd, 0666);
        void *p = mmap(NULL, LQCMaskCapacity + sizeof(LQCMaskHeader), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
        if (p != MAP_FAILED) gMapping = (LQCMaskHeader *)p;
    }
    close(fd);
}

BOOL LQCPublishGlyphMask(CGPathRef path, CGSize size, float scale, float bezelPoints) {
    if (!path || !(size.width > 0.0) || !(size.height > 0.0)) return NO;
    float effectiveScale = (isfinite(scale) && scale >= 1.0f && scale <= 3.0f) ? scale : 2.0f;
    double roundedW = ceil(size.width * effectiveScale);
    double roundedH = ceil(size.height * effectiveScale);
    if (!(roundedW > 0.0) || !(roundedH > 0.0)) return NO;
    uint32_t width = (uint32_t)roundedW;
    uint32_t height = (uint32_t)roundedH;
    uint64_t length = (uint64_t)width * height;
    if (!length || length > LQCMaskCapacity) return NO;

    if (gAlphaCapacity < length) {
        void *p = realloc(gAlphaBuf, (size_t)length);
        if (!p) return NO;
        gAlphaBuf = p;
        gAlphaCapacity = (size_t)length;
    }
    memset(gAlphaBuf, 0, (size_t)length);
    CGContextRef ctx = CGBitmapContextCreate(gAlphaBuf, width, height, 8, width, NULL, kCGImageAlphaOnly);
    if (!ctx) return NO;
    CGContextTranslateCTM(ctx, 0, (CGFloat)height);
    CGContextScaleCTM(ctx, (CGFloat)effectiveScale, -(CGFloat)effectiveScale);
    CGContextSetShouldAntialias(ctx, true);
    CGContextAddPath(ctx, path);
    CGContextSetGrayFillColor(ctx, 1.0, 1.0);
    CGContextFillPath(ctx);
    CGContextRelease(ctx);

    static dispatch_once_t once;
    dispatch_once(&once, ^{ LQCMapMaskMemory(); });
    if (!gMapping) return NO;

    uint64_t seq = gMapping->sequence + (gMapping->sequence & 1ULL);
    __atomic_store_n(&gMapping->sequence, seq + 1ULL, __ATOMIC_RELEASE);
    gMapping->magic = 0x4C514D34U;
    gMapping->version = 1U;
    gMapping->capacity = LQCMaskCapacity;
    gMapping->generation = ++gGeneration;
    gMapping->width = width;
    gMapping->height = height;
    gMapping->length = length;
    gMapping->scale = effectiveScale;
    gMapping->bezelPoints = fmaxf(0.0f, bezelPoints);
    memcpy(gMapping + 1, gAlphaBuf, (size_t)length);
    __atomic_store_n(&gMapping->sequence, seq + 2ULL, __ATOMIC_RELEASE);
    return YES;
}

void LQCClearGlyphMask(CGSize size) {
    CGPathRef empty = CGPathCreateMutable();
    if (empty) {
        CGSize s = (size.width > 0 && size.height > 0) ? size : CGSizeMake(64.0, 64.0);
        LQCPublishGlyphMask(empty, s, 1.0f, 0.0f);
        CGPathRelease(empty);
    }
}
