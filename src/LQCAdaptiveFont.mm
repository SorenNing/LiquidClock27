#import "LQCAdaptiveFont.h"
#import "LQCAdaptiveGeometry.h"
#import "LQCRuntime.h"
#include <dlfcn.h>
#include <math.h>
#include <algorithm>
#include <vector>

static constexpr uint32_t LQCAxisTag(char a, char b, char c, char d) {
    return ((uint32_t)(uint8_t)a << 24) |
           ((uint32_t)(uint8_t)b << 16) |
           ((uint32_t)(uint8_t)c << 8) |
           (uint32_t)(uint8_t)d;
}

// Forward declarations
static NSString *LQCLocateFontTTCPath(void);

static NSString *LQCLocateFontTTCPath(void) {
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    Dl_info info{};
    if (dladdr((const void *)&LQCLocateFontTTCPath, &info) && info.dli_fname) {
        NSString *dylibPath = [NSString stringWithUTF8String:info.dli_fname];
        NSString *dir = [dylibPath stringByDeletingLastPathComponent];
        if (dir.length) {
            [candidates addObject:[dir stringByAppendingPathComponent:@"LiquidClock-ADTNumeric.ttc"]];
        }
    }
    const char *plain = "/Library/MobileSubstrate/DynamicLibraries/LiquidClock-ADTNumeric.ttc";
    using RootFn = const char *(*)(const char *);
    RootFn rootFn = (RootFn)dlsym(RTLD_DEFAULT, "jbroot");
    if (rootFn) {
        const char *resolved = rootFn(plain);
        if (resolved && resolved[0]) {
            [candidates addObject:[NSString stringWithUTF8String:resolved]];
        }
    }
    [candidates addObject:@"/var/jb/Library/MobileSubstrate/DynamicLibraries/LiquidClock-ADTNumeric.ttc"];
    [candidates addObject:@"/Library/MobileSubstrate/DynamicLibraries/LiquidClock-ADTNumeric.ttc"];

    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *path in candidates) {
        if ([fm isReadableFileAtPath:path]) return path;
    }
    return nil;
}

@interface LQCAdaptiveFontStore () {
    BOOL _loaded;
    CTFontDescriptorRef _descriptors[3];
}
@end

@implementation LQCAdaptiveFontStore

- (BOOL)loaded { return _loaded; }

+ (instancetype)shared {
    static LQCAdaptiveFontStore *store = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        store = [[LQCAdaptiveFontStore alloc] init];
    });
    return store;
}

- (instancetype)init {
    if ((self = [super init])) {
        [self loadCollectionDescriptors];
    }
    return self;
}

- (void)dealloc {
    for (int i = 0; i < 3; ++i) {
        if (_descriptors[i]) {
            CFRelease(_descriptors[i]);
            _descriptors[i] = NULL;
        }
    }
}

- (void)loadCollectionDescriptors {
    NSString *path = LQCLocateFontTTCPath();
    if (!path.length) {
        LQCLog(@"ADTNumeric.ttc path not found");
        return;
    }
    NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
    if (!data.length) {
        LQCLog(@"Failed reading ADTNumeric.ttc at %@", path);
        return;
    }
    CFArrayRef arr = CTFontManagerCreateFontDescriptorsFromData((__bridge CFDataRef)data);
    if (!arr) {
        LQCLog(@"CTFontManagerCreateFontDescriptorsFromData failed");
        return;
    }
    CFIndex count = CFArrayGetCount(arr);
    BOOL exactNY = NO;
    for (CFIndex i = 0; i < count; ++i) {
        CTFontDescriptorRef desc = (CTFontDescriptorRef)CFArrayGetValueAtIndex(arr, i);
        if (!desc) continue;
        NSString *psName = CFBridgingRelease(CTFontDescriptorCopyAttribute(desc, kCTFontNameAttribute));
        if (![psName isKindOfClass:NSString.class]) continue;
        if ([psName isEqualToString:@".SFAdaptiveNumeric-Regular"] ||
            ([psName isEqualToString:@".SFAdaptiveNumeric"] && !_descriptors[LQCFontStyleSFAdaptive])) {
            if (!_descriptors[LQCFontStyleSFAdaptive]) _descriptors[LQCFontStyleSFAdaptive] = (CTFontDescriptorRef)CFRetain(desc);
        } else if ([psName isEqualToString:@".SFAdaptiveSoftNumeric-Regular"] ||
                   ([psName isEqualToString:@".SFAdaptiveSoftNumeric"] && !_descriptors[LQCFontStyleSFAdaptiveSoft])) {
            if (!_descriptors[LQCFontStyleSFAdaptiveSoft]) _descriptors[LQCFontStyleSFAdaptiveSoft] = (CTFontDescriptorRef)CFRetain(desc);
        } else if ([psName isEqualToString:@".NewYorkNumeric-Light"]) {
            if (_descriptors[LQCFontStyleNewYork]) CFRelease(_descriptors[LQCFontStyleNewYork]);
            _descriptors[LQCFontStyleNewYork] = (CTFontDescriptorRef)CFRetain(desc);
            exactNY = YES;
        } else if (!exactNY && !_descriptors[LQCFontStyleNewYork] && [psName containsString:@"NewYorkNumeric"]) {
            _descriptors[LQCFontStyleNewYork] = (CTFontDescriptorRef)CFRetain(desc);
        }
    }
    CFRelease(arr);
    _loaded = (_descriptors[LQCFontStyleSFAdaptive] != NULL) ||
              (_descriptors[LQCFontStyleSFAdaptiveSoft] != NULL) ||
              (_descriptors[LQCFontStyleNewYork] != NULL);
    LQCLog(@"ADTNumeric loaded=%d from %@ (sf=%d soft=%d ny=%d)",
           _loaded, path,
           _descriptors[0] != NULL, _descriptors[1] != NULL, _descriptors[2] != NULL);
}

- (double)minimumHeightForStyle:(LQCFontStyle)style {
    (void)style;
    return LQCAdaptiveGeometry::kMinHGHT;
}

- (double)maximumHeightForStyle:(LQCFontStyle)style {
    (void)style;
    return LQCAdaptiveGeometry::kMaxHGHT;
}

- (UIFont *)fontForStyle:(LQCFontStyle)style
               pointSize:(double)pointSize
              heightAxis:(double)heightAxis
               widthAxis:(double)widthAxis
              weightAxis:(double)weightAxis
            softnessAxis:(double)softnessAxis
{
    NSInteger idx = (NSInteger)style;
    if (idx < 0 || idx > 2) idx = LQCFontStyleSFAdaptive;
    CTFontDescriptorRef base = _descriptors[idx] ?: _descriptors[LQCFontStyleSFAdaptive] ?: _descriptors[LQCFontStyleSFAdaptiveSoft];
    if (!base) return nil;

    double pt = isfinite(pointSize) && pointSize > 1.0 ? pointSize : 100.0;
    double h = std::clamp(isfinite(heightAxis) ? heightAxis : 500.0, LQCAdaptiveGeometry::kMinHGHT, LQCAdaptiveGeometry::kMaxHGHT);
    double w = std::clamp(isfinite(widthAxis) ? widthAxis : 100.0, LQCAdaptiveGeometry::kMinWidth, LQCAdaptiveGeometry::kMaxWidth);
    double wg = std::clamp(isfinite(weightAxis) ? weightAxis : 480.0,
                           idx == LQCFontStyleNewYork ? 300.0 : LQCAdaptiveGeometry::kMinWeight,
                           LQCAdaptiveGeometry::kMaxWeight);
    double sf = std::clamp(isfinite(softnessAxis) ? softnessAxis : 20.0, LQCAdaptiveGeometry::kMinSoftness, LQCAdaptiveGeometry::kMaxSoftness);

    NSMutableDictionary<NSNumber *, NSNumber *> *vars = [NSMutableDictionary dictionary];
    vars[@(LQCAxisTag('H','G','H','T'))] = @(h);
    vars[@(LQCAxisTag('w','d','t','h'))] = @(w);
    vars[@(LQCAxisTag('w','g','h','t'))] = @(wg);
    if (idx == LQCFontStyleSFAdaptiveSoft) {
        vars[@(LQCAxisTag('S','O','F','T'))] = @(sf);
    } else if (idx == LQCFontStyleSFAdaptive) {
        vars[@(LQCAxisTag('G','R','A','D'))] = @(400.0);
    } else if (idx == LQCFontStyleNewYork) {
        double opsz = std::clamp(pt, 12.0, 256.0);
        vars[@(LQCAxisTag('o','p','s','z'))] = @(opsz);
    }

    NSDictionary *attrs = @{
        (__bridge NSString *)kCTFontVariationAttribute: vars,
    };
    CTFontDescriptorRef varied = CTFontDescriptorCreateCopyWithAttributes(base, (__bridge CFDictionaryRef)attrs);
    if (!varied) return nil;
    CTFontRef ctFont = CTFontCreateWithFontDescriptor(varied, (CGFloat)pt, NULL);
    CFRelease(varied);
    if (!ctFont) return nil;
    return CFBridgingRelease(ctFont);
}

@end

double LQCCoreNumber(NSString *key, double fallback) {
    id v = LQCPreference(key, nil);
    return [v respondsToSelector:@selector(doubleValue)] ? [v doubleValue] : fallback;
}

NSString *LQCCoreString(NSString *key, NSString *fallback) {
    return LQCString(key, fallback);
}

UIFont *LQCResolveDisplayFont(
    LQCAdaptiveFontStore *store,
    UIFont *baseNativeFont,
    NSString *text,
    CGRect sourceFrame,
    double containerWidth,
    double obstacleTop,
    double *outFittedHeight,
    double *outTracking,
    double *outNaturalHeight)
{
    if (!store) store = LQCAdaptiveFontStore.shared;
    LQCFontStyle style = (LQCFontStyle)LQCInteger(@"LQC.FontStyle", LQCFontStyleSFAdaptive, 0, 2);
    BOOL adaptiveMode = LQCEnabled(@"LQC.AdaptiveMode");
    double targetHeight = LQCNumber(@"LQC.VariableFont.Height", 500.0, LQCAdaptiveGeometry::kMinHGHT, LQCAdaptiveGeometry::kMaxHGHT);
    double sizeScale = LQCNumber(@"LQC.VariableFont.SizeScale", 1.05, LQCAdaptiveGeometry::kMinSizeScale, LQCAdaptiveGeometry::kMaxSizeScale);
    double widthAxis = LQCNumber(@"LQC.VariableFont.Width", 100.0, LQCAdaptiveGeometry::kMinWidth, LQCAdaptiveGeometry::kMaxWidth);
    double weightAxis = LQCNumber(@"LQC.VariableFont.Weight", 480.0, LQCAdaptiveGeometry::kMinWeight, LQCAdaptiveGeometry::kMaxWeight);
    double softnessAxis = LQCNumber(@"LQC.VariableFont.Softness", 20.0, LQCAdaptiveGeometry::kMinSoftness, LQCAdaptiveGeometry::kMaxSoftness);
    double basePt = baseNativeFont.pointSize > 10.0 ? baseNativeFont.pointSize : 96.0;

    auto makeCandidate = [&](double hVal, LQCAdaptiveGeometry::AdaptiveFontParams *outParams) -> UIFont * {
        auto p = LQCAdaptiveGeometry::resolveFontParams(
            adaptiveMode, containerWidth, basePt, hVal, sizeScale, widthAxis, weightAxis, softnessAxis);
        if (outParams) *outParams = p;
        UIFont *f = [store fontForStyle:style
                              pointSize:p.pointSize
                             heightAxis:p.heightAxis
                              widthAxis:p.widthAxis
                             weightAxis:p.weightAxis
                           softnessAxis:p.softnessAxis];
        if (!f && baseNativeFont) {
            f = [baseNativeFont fontWithSize:p.pointSize];
        }
        return f;
    };

    LQCAdaptiveGeometry::AdaptiveFontParams naturalParams{};
    UIFont *naturalFont = makeCandidate(targetHeight, &naturalParams);
    double naturalH = 0.0;
    if (naturalFont && text.length) {
        CGRect nb = CGRectZero;
        CGPathRef np = LQCConstructGlyphPath(text, naturalFont, naturalParams.tracking, &nb, NULL);
        if (np) {
            naturalH = CGRectGetHeight(nb) + LQCAdaptiveGeometry::kVerticalInsets;
            CGPathRelease(np);
        }
    }
    if (outNaturalHeight) *outNaturalHeight = naturalH;

    if (!isfinite(obstacleTop) || obstacleTop >= 1e9 || !text.length) {
        if (outFittedHeight) *outFittedHeight = naturalParams.heightAxis;
        if (outTracking) *outTracking = naturalParams.tracking;
        return naturalFont;
    }

    const double available = fmax(obstacleTop - CGRectGetMinY(sourceFrame) - LQCAdaptiveGeometry::kObstacleGap, 1.0);
    if (naturalH > 0.0 && naturalH <= available) {
        if (outFittedHeight) *outFittedHeight = naturalParams.heightAxis;
        if (outTracking) *outTracking = naturalParams.tracking;
        return naturalFont;
    }

    // Binary search HGHT in [kMinHGHT..targetHeight] so digits dynamically shorten to clear notifications
    double lo = LQCAdaptiveGeometry::kMinHGHT;
    double hi = targetHeight;
    LQCAdaptiveGeometry::AdaptiveFontParams bestParams = naturalParams;
    UIFont *bestFont = nil;
    for (int step = 0; step < 7 && hi - lo > 1.5; ++step) {
        double mid = 0.5 * (lo + hi);
        LQCAdaptiveGeometry::AdaptiveFontParams mp{};
        UIFont *mf = makeCandidate(mid, &mp);
        CGRect mb = CGRectZero;
        CGPathRef p = mf ? LQCConstructGlyphPath(text, mf, mp.tracking, &mb, NULL) : NULL;
        double hNeeded = p ? (CGRectGetHeight(mb) + LQCAdaptiveGeometry::kVerticalInsets) : 1e9;
        if (p) CGPathRelease(p);
        if (hNeeded <= available) {
            bestFont = mf;
            bestParams = mp;
            lo = mid;
        } else {
            hi = mid;
        }
    }
    if (!bestFont) {
        bestFont = makeCandidate(LQCAdaptiveGeometry::kMinHGHT, &bestParams);
    }
    if (outFittedHeight) *outFittedHeight = bestParams.heightAxis;
    if (outTracking) *outTracking = bestParams.tracking;
    return bestFont ?: naturalFont;
}

CGPathRef LQCConstructGlyphPath(NSString *text, UIFont *font, double tracking, CGRect *outBounds, double *outAdvance) {
    if (!text.length || !font) return NULL;
    NSDictionary *attrs = @{
        (__bridge NSString *)kCTFontAttributeName: font,
        (__bridge NSString *)kCTKernAttributeName: @(tracking),
    };
    CFAttributedStringRef attrStr = CFAttributedStringCreate(kCFAllocatorDefault, (__bridge CFStringRef)text, (__bridge CFDictionaryRef)attrs);
    if (!attrStr) return NULL;
    CTLineRef line = CTLineCreateWithAttributedString(attrStr);
    CFRelease(attrStr);
    if (!line) return NULL;

    double adv = CTLineGetTypographicBounds(line, NULL, NULL, NULL);
    if (outAdvance) *outAdvance = adv;

    CGMutablePathRef combined = CGPathCreateMutable();
    CFArrayRef runs = CTLineGetGlyphRuns(line);
    CFIndex runCount = runs ? CFArrayGetCount(runs) : 0;
    for (CFIndex r = 0; r < runCount; ++r) {
        CTRunRef run = (CTRunRef)CFArrayGetValueAtIndex(runs, r);
        CFIndex glyphCount = CTRunGetGlyphCount(run);
        if (glyphCount <= 0) continue;
        CFDictionaryRef runAttrs = CTRunGetAttributes(run);
        CTFontRef runFont = runAttrs ? (CTFontRef)CFDictionaryGetValue(runAttrs, kCTFontAttributeName) : (__bridge CTFontRef)font;
        if (!runFont) runFont = (__bridge CTFontRef)font;
        std::vector<CGGlyph> glyphs((size_t)glyphCount);
        std::vector<CGPoint> positions((size_t)glyphCount);
        CTRunGetGlyphs(run, CFRangeMake(0, glyphCount), glyphs.data());
        CTRunGetPositions(run, CFRangeMake(0, glyphCount), positions.data());
        for (CFIndex g = 0; g < glyphCount; ++g) {
            CGPathRef gp = CTFontCreatePathForGlyph(runFont, glyphs[(size_t)g], NULL);
            if (!gp) continue;
            CGAffineTransform tr = CGAffineTransformMakeTranslation(positions[(size_t)g].x, positions[(size_t)g].y);
            CGPathAddPath(combined, &tr, gp);
            CGPathRelease(gp);
        }
    }
    CFRelease(line);

    CGRect box = CGPathGetPathBoundingBox(combined);
    if (CGRectIsNull(box) || CGRectIsEmpty(box)) {
        CGPathRelease(combined);
        return NULL;
    }
    if (outBounds) *outBounds = box;
    return combined;
}

CGAffineTransform LQCComputeGlyphPlacement(CGRect localBounds, CGRect sourceFrame, CGSize canvasSize, double containerWidth, double available) {
    const auto p = LQCAdaptiveGeometry::placeGlyph(
        CGRectGetWidth(localBounds),
        CGRectGetHeight(localBounds),
        CGRectGetMidX(sourceFrame),
        CGRectGetMinY(sourceFrame),
        canvasSize.width,
        containerWidth,
        available);
    if (!p.valid) return CGAffineTransformIdentity;
    return CGAffineTransformMake((CGFloat)p.scaleX, 0, 0, (CGFloat)p.scaleY, (CGFloat)p.x, (CGFloat)p.y);
}

UIColor *LQCCoreColorFromHex(NSString *hex, UIColor *fallback) {
    if (![hex isKindOfClass:NSString.class]) return fallback;
    NSString *clean = [[hex stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
        stringByReplacingOccurrencesOfString:@"#" withString:@""];
    unsigned int val = 0;
    if (clean.length == 6 && [[NSScanner scannerWithString:clean] scanHexInt:&val]) {
        return [UIColor colorWithRed:((val >> 16) & 255) / 255.0
                               green:((val >> 8) & 255) / 255.0
                                blue:(val & 255) / 255.0
                               alpha:1.0];
    }
    if (clean.length == 8 && [[NSScanner scannerWithString:clean] scanHexInt:&val]) {
        return [UIColor colorWithRed:((val >> 24) & 255) / 255.0
                               green:((val >> 16) & 255) / 255.0
                                blue:((val >> 8) & 255) / 255.0
                               alpha:(val & 255) / 255.0];
    }
    return fallback;
}

NSArray<UIColor *> *LQCCoreRainbowColors(void) {
    NSArray<NSString *> *defaults = @[@"#3DDEFA", @"#4F80FF", @"#AD57FF", @"#FF5CB3", @"#FFBA63"];
    NSMutableArray<UIColor *> *out = [NSMutableArray arrayWithCapacity:5];
    for (NSUInteger i = 0; i < 5; ++i) {
        NSString *key = [NSString stringWithFormat:@"LQC.Rainbow.Color.%lu", (unsigned long)i];
        NSString *hex = LQCCoreString(key, defaults[i]);
        UIColor *c = LQCCoreColorFromHex(hex, LQCCoreColorFromHex(defaults[i], UIColor.whiteColor));
        [out addObject:c];
    }
    return out;
}

void LQCCoreEnsureColorOverlay(UIView *container, CGRect frame,
                               UIView * __strong *overlayView,
                               CAGradientLayer * __strong *gradientLayer,
                               UIView * __strong *maskView,
                               CAShapeLayer * __strong *maskLayer)
{
    if (!container || !overlayView || !gradientLayer || !maskView || !maskLayer) return;
    if (!*overlayView) {
        UIView *ov = [[UIView alloc] initWithFrame:frame];
        ov.userInteractionEnabled = NO;
        ov.backgroundColor = UIColor.clearColor;
        ov.opaque = NO;

        CAGradientLayer *gl = [CAGradientLayer layer];
        gl.frame = ov.bounds;
        gl.startPoint = CGPointMake(0.0, 0.2);
        gl.endPoint = CGPointMake(1.0, 0.8);
        gl.actions = @{@"colors": NSNull.null, @"bounds": NSNull.null, @"position": NSNull.null};
        [ov.layer addSublayer:gl];

        UIView *mv = [[UIView alloc] initWithFrame:ov.bounds];
        mv.backgroundColor = UIColor.clearColor;
        CAShapeLayer *ml = [CAShapeLayer layer];
        ml.frame = mv.bounds;
        ml.fillColor = UIColor.whiteColor.CGColor;
        ml.actions = @{@"path": NSNull.null, @"bounds": NSNull.null, @"position": NSNull.null};
        [mv.layer addSublayer:ml];
        ov.maskView = mv;

        *overlayView = ov;
        *gradientLayer = gl;
        *maskView = mv;
        *maskLayer = ml;
    }
    if ((*overlayView).superview != container) {
        [(*overlayView) removeFromSuperview];
        [container addSubview:*overlayView];
    }
}

void LQCCoreUpdateRainbowGradient(CAGradientLayer *gradientLayer, UIView *overlayView, UIView *maskView, CAShapeLayer *maskLayer, CGRect frame) {
    if (!gradientLayer || !overlayView || !maskView || !maskLayer) return;
    overlayView.frame = frame;
    gradientLayer.frame = overlayView.bounds;
    maskView.frame = overlayView.bounds;
    maskLayer.frame = maskView.bounds;
    NSArray<UIColor *> *cols = LQCCoreRainbowColors();
    NSMutableArray *cgCols = [NSMutableArray arrayWithCapacity:cols.count];
    for (UIColor *c in cols) [cgCols addObject:(__bridge id)c.CGColor];
    gradientLayer.colors = cgCols;
    gradientLayer.locations = @[@0.0, @0.25, @0.50, @0.75, @1.0];
    overlayView.alpha = 0.88;
}

void LQCCoreUpdateColorMaskPath(CAShapeLayer *maskLayer, CGPathRef path) {
    if (maskLayer) maskLayer.path = path;
}
