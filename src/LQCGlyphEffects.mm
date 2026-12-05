#import "LQCGlyphEffects.h"
#import <QuartzCore/QuartzCore.h>
#import <dispatch/dispatch.h>
#include "LQCGlyphRaster.h"
#include <new>

@interface LQCGlyphImages : NSObject
@property(nonatomic) CGRect frame;
@property(nonatomic) CGFloat scale;
@property(nonatomic, strong) NSArray *images;
@end
@implementation LQCGlyphImages
@end

static LQCGlyphImages *LQCRasterizeGlyph(CGPathRef path, CGFloat scale, BOOL dark, size_t budget = 1400000) {
    CGRect box = CGPathGetPathBoundingBox(path);
    if (CGRectIsNull(box) || CGRectIsEmpty(box) || CGRectIsInfinite(box)) return nil;
    const double pad = LQCGlyphRaster::padding;
    if (CGRectGetWidth(box) < 1.0 || CGRectGetHeight(box) < 1.0) return nil;
    const double area = (CGRectGetWidth(box) + 2.0 * pad + 4.0) * (CGRectGetHeight(box) + 2.0 * pad + 4.0);
    const CGFloat fullScale = std::min(scale, CGFloat(std::sqrt(1400000.0 / area)));
    scale = std::min(fullScale, CGFloat(std::sqrt(double(budget) / area)));
    const double x0 = std::floor((CGRectGetMinX(box) - pad) * scale);
    const double y0 = std::floor((CGRectGetMinY(box) - pad) * scale);
    const double w = std::ceil((CGRectGetMaxX(box) + pad) * scale) - x0;
    const double h = std::ceil((CGRectGetMaxY(box) + pad) * scale) - y0;
    if (!std::isfinite(x0) || !std::isfinite(y0) || !(w > 0.0 && h > 0.0 && w * h <= budget)) return nil;

    const int width = int(w), height = int(h);
    const size_t pixels = size_t(width) * height;
    NSMutableData *mask = [NSMutableData dataWithLength:pixels];
    if (!mask) return nil;
    CGContextRef ctx = CGBitmapContextCreate(mask.mutableBytes, width, height, 8, width, NULL, kCGImageAlphaOnly);
    if (!ctx) return nil;
    CGContextTranslateCTM(ctx, -x0, height + y0);
    CGContextScaleCTM(ctx, scale, -scale);
    CGContextSetShouldAntialias(ctx, true);
    CGContextSetGrayFillColor(ctx, 1.0, 1.0);
    CGContextAddPath(ctx, path);
    CGContextFillPath(ctx);
    CGContextRelease(ctx);

    NSMutableData *shade = [NSMutableData dataWithLength:pixels * 4];
    NSMutableData *glow = [NSMutableData dataWithLength:pixels * 4];
    NSMutableData *shadow = [NSMutableData dataWithLength:pixels * 4];
    if (!shade || !glow || !shadow) return nil;
    const auto *alpha = static_cast<const uint8_t *>(mask.bytes);
    LQCGlyphRaster::renderRim(alpha, width, height, dark,
        static_cast<uint8_t *>(shade.mutableBytes),
        static_cast<uint8_t *>(glow.mutableBytes),
        scale / fullScale);
    LQCGlyphRaster::renderShadow(alpha, width, height, scale,
        static_cast<uint8_t *>(shadow.mutableBytes));

    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    if (!space) return nil;
    NSMutableArray *images = [NSMutableArray arrayWithCapacity:3];
    for (NSData *raster in @[shadow, shade, glow]) {
        CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)raster);
        CGImageRef image = provider ? CGImageCreate(width, height, 8, 32, width * 4, space,
            kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst,
            provider, NULL, false, kCGRenderingIntentDefault) : NULL;
        if (provider) CGDataProviderRelease(provider);
        if (!image) break;
        [images addObject:CFBridgingRelease(image)];
    }
    CGColorSpaceRelease(space);
    if (images.count != 3) return nil;

    LQCGlyphImages *result = [LQCGlyphImages new];
    result.frame = CGRectMake(x0 / scale, y0 / scale, w / scale, h / scale);
    result.scale = scale;
    result.images = images;
    return result;
}

@interface LQCGlyphEffects () {
    CGPathRef _sourcePath, _requestedPath, _activePath;
    NSString *_identity;
    LQCGlyphImages *_activeImages, *_readyImages;
    NSArray<CALayer *> *_layers;
    BOOL _visible, _busy, _dark;
    CGFloat _scale;
    CGPoint _containerOrigin;
    NSUInteger _revision, _readyRevision, _generation, _attempted, _failures;
    void (^_completion)(void);
}
- (void)enqueueIfNeeded;
- (void)displayImages:(LQCGlyphImages *)images;
@end

@implementation LQCGlyphEffects

- (instancetype)init {
    if ((self = [super init])) {
        _layers = @[[CALayer layer], [CALayer layer], [CALayer layer]];
        _layers[2].compositingFilter = @"plusL";
        _attempted = NSUIntegerMax;
        for (CALayer *layer in _layers) {
            layer.hidden = YES;
            layer.actions = @{
                @"bounds": NSNull.null, @"position": NSNull.null,
                @"transform": NSNull.null, @"contents": NSNull.null, @"hidden": NSNull.null
            };
        }
    }
    return self;
}

- (void)dealloc {
    if (_sourcePath) CGPathRelease(_sourcePath);
    if (_requestedPath) CGPathRelease(_requestedPath);
    if (_activePath) CGPathRelease(_activePath);
    for (CALayer *layer in _layers) [layer removeFromSuperlayer];
}

- (BOOL)prepareGlyphPath:(CGPathRef)path identity:(NSString *)identity trait:(UITraitCollection *)trait completion:(void (^)(void))completion {
    if (!path || CGPathIsEmpty(path) || !identity.length) return NO;
    const CGFloat scale = trait.displayScale >= 1.0 ? MIN(trait.displayScale, 3.0) : 2.0;
    const BOOL dark = trait.userInterfaceStyle == UIUserInterfaceStyleDark;
    if (![_identity isEqualToString:identity] || _dark != dark || fabs(_scale - scale) > 0.001) {
        ++_generation;
        ++_revision;
        _failures = 0;
        _readyImages = nil;
        _activeImages = nil;
        if (_requestedPath) CGPathRelease(_requestedPath);
        _requestedPath = NULL;
        if (_activePath) CGPathRelease(_activePath);
        _activePath = NULL;
    }
    _identity = [identity copy];
    _dark = dark;
    _scale = scale;
    CGPathRef copy = CGPathRetain(path);
    if (_sourcePath) CGPathRelease(_sourcePath);
    _sourcePath = copy;
    _completion = [completion copy];
    return YES;
}

- (void)displayImages:(LQCGlyphImages *)images {
    for (NSUInteger i = 0; i < _layers.count; ++i) {
        CALayer *layer = _layers[i];
        layer.contentsScale = images.scale;
        layer.contents = images.images[i];
        layer.bounds = (CGRect){CGPointZero, images.frame.size};
        layer.position = CGPointMake(_containerOrigin.x + CGRectGetMidX(images.frame),
                                     _containerOrigin.y + CGRectGetMidY(images.frame));
        layer.transform = CATransform3DIdentity;
        layer.hidden = !_visible;
    }
}

- (void)commitGlyphPath:(CGPathRef)path transform:(CGAffineTransform)transform containerBounds:(CGRect)bounds {
    if (!path || !_sourcePath || !CGPathEqualToPath(path, _sourcePath) || CGRectIsEmpty(bounds)) return;
    _containerOrigin = bounds.origin;
    transform.tx -= CGRectGetMinX(bounds);
    transform.ty -= CGRectGetMinY(bounds);
    CGPathRef live = CGPathCreateCopyByTransformingPath(path, &transform);
    if (!live || CGPathIsEmpty(live)) { if (live) CGPathRelease(live); return; }

    const BOOL changed = !_requestedPath || !CGPathEqualToPath(live, _requestedPath);
    if (changed) {
        if (_requestedPath) CGPathRelease(_requestedPath);
        _requestedPath = CGPathRetain(live);
        ++_revision;
        _failures = 0;
        _readyImages = nil;
        _readyRevision = 0;

        LQCGlyphImages *preview = nil;
        try { preview = LQCRasterizeGlyph(live, _scale, _dark, 120000); }
        catch (const std::bad_alloc &) {}
        if (preview) {
            if (_activePath) CGPathRelease(_activePath);
            _activePath = CGPathRetain(live);
            _activeImages = preview;
        } else {
            _activeImages = nil;
            for (CALayer *layer in _layers) { layer.contents = nil; layer.hidden = YES; }
        }
    }
    if (_readyImages && _readyRevision == _revision) {
        _activeImages = _readyImages;
        _readyImages = nil;
        if (_activePath) CGPathRelease(_activePath);
        _activePath = CGPathRetain(live);
        _completion = nil;
    }
    if (_activeImages && _activePath && CGPathEqualToPath(live, _activePath)) {
        [self displayImages:_activeImages];
    }
    CGPathRelease(live);
    [self enqueueIfNeeded];
}

- (void)placeIn:(UIView *)container digitView:(UIView *)digit {
    CALayer *parent = container.layer;
    if (!parent || digit.layer.superlayer != parent) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [parent insertSublayer:_layers[0] below:digit.layer];
    [parent insertSublayer:_layers[1] above:digit.layer];
    [parent insertSublayer:_layers[2] above:_layers[1]];
    [CATransaction commit];
}

- (void)refreshWithTrait:(UITraitCollection *)trait visible:(BOOL)visible {
    (void)trait;
    _visible = visible;
    for (CALayer *layer in _layers) layer.hidden = !visible || !layer.contents;
}

- (void)enqueueIfNeeded {
    if (_busy || !_requestedPath || _attempted == _revision || _failures >= 2) return;
    _busy = YES;
    const NSUInteger revision = _attempted = _revision, generation = _generation;
    const CGFloat scale = _scale;
    const BOOL dark = _dark;
    CGPathRef path = CGPathRetain(_requestedPath);
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("com.ning.liquidclock.glyph-effects",
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    });
    __weak LQCGlyphEffects *weakSelf = self;
    dispatch_async(queue, ^{ @autoreleasepool {
        LQCGlyphImages *result = nil;
        try { result = LQCRasterizeGlyph(path, scale, dark); }
        catch (const std::bad_alloc &) {}
        CGPathRelease(path);
        dispatch_async(dispatch_get_main_queue(), ^{
            LQCGlyphEffects *strong = weakSelf;
            if (!strong) return;
            strong->_busy = NO;
            if (strong->_generation != generation || strong->_revision != revision) {
                [strong enqueueIfNeeded];
                return;
            }
            if (result) {
                strong->_failures = 0;
                strong->_readyImages = result;
                strong->_readyRevision = revision;
                if (strong->_completion) strong->_completion();
            } else {
                strong->_failures++;
                [strong enqueueIfNeeded];
            }
        });
    }});
}

- (void)reset {
    ++_generation;
    ++_revision;
    _failures = 0;
    _attempted = NSUIntegerMax;
    _visible = NO;
    _activeImages = nil;
    _readyImages = nil;
    _completion = nil;
    _identity = nil;
    if (_sourcePath) { CGPathRelease(_sourcePath); _sourcePath = NULL; }
    if (_requestedPath) { CGPathRelease(_requestedPath); _requestedPath = NULL; }
    if (_activePath) { CGPathRelease(_activePath); _activePath = NULL; }
    for (CALayer *layer in _layers) {
        layer.contents = nil;
        layer.hidden = YES;
        [layer removeFromSuperlayer];
    }
}

@end
