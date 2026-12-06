#import "LC27AdaptiveFont.h"
#include <dlfcn.h>
#include <math.h>
#include <algorithm>
#include <vector>

static constexpr uint32_t LC27Tag(char a, char b, char c, char d) {
    return ((uint32_t)(uint8_t)a << 24) |
           ((uint32_t)(uint8_t)b << 16) |
           ((uint32_t)(uint8_t)c << 8)  |
           (uint32_t)(uint8_t)d;
}

// Forward declarations
static NSString *LC27LocateFontCollection(void);
static CGPathRef LC27BuildRawGlyphPath(NSString *text, UIFont *font, double tracking, CGRect *outBox);

static NSString *LC27LocateFontCollection(void) {
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    Dl_info info{};
    if (dladdr((const void *)&LC27LocateFontCollection, &info) && info.dli_fname) {
        NSString *dir = [[NSString stringWithUTF8String:info.dli_fname] stringByDeletingLastPathComponent];
        if (dir.length) {
            [paths addObject:[dir stringByAppendingPathComponent:@"LiquidClock-ADTNumeric.ttc"]];
        }
    }
    const char *plain = "/Library/MobileSubstrate/DynamicLibraries/LiquidClock-ADTNumeric.ttc";
    using RootFn = const char *(*)(const char *);
    RootFn rootFn = (RootFn)dlsym(RTLD_DEFAULT, "jbroot");
    if (rootFn) {
        const char *resolved = rootFn(plain);
        if (resolved && resolved[0]) {
            [paths addObject:[NSString stringWithUTF8String:resolved]];
        }
    }
    [paths addObject:@"/var/jb/Library/MobileSubstrate/DynamicLibraries/LiquidClock-ADTNumeric.ttc"];
    [paths addObject:@"/Library/MobileSubstrate/DynamicLibraries/LiquidClock-ADTNumeric.ttc"];

    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *p in paths) {
        if ([fm isReadableFileAtPath:p]) return p;
    }
    return nil;
}

@interface LC27FontCatalog () {
    BOOL _loaded;
    CTFontDescriptorRef _faces[3];
}
@end

@implementation LC27FontCatalog

- (BOOL)loaded { return _loaded; }

+ (instancetype)shared {
    static LC27FontCatalog *inst = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [self new]; });
    return inst;
}

- (instancetype)init {
    if ((self = [super init])) {
        [self loadFaces];
    }
    return self;
}

- (void)dealloc {
    for (int i = 0; i < 3; ++i) {
        if (_faces[i]) { CFRelease(_faces[i]); _faces[i] = NULL; }
    }
}

- (void)loadFaces {
    NSString *path = LC27LocateFontCollection();
    if (!path.length) return;
    NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
    if (!data.length) return;
    CFArrayRef descs = CTFontManagerCreateFontDescriptorsFromData((__bridge CFDataRef)data);
    if (!descs) return;

    CFIndex count = CFArrayGetCount(descs);
    BOOL exactNY = NO;
    for (CFIndex i = 0; i < count; ++i) {
        CTFontDescriptorRef d = (CTFontDescriptorRef)CFArrayGetValueAtIndex(descs, i);
        if (!d) continue;
        NSString *ps = CFBridgingRelease(CTFontDescriptorCopyAttribute(d, kCTFontNameAttribute));
        if (![ps isKindOfClass:NSString.class]) continue;
        if ([ps isEqualToString:@".SFAdaptiveNumeric-Regular"]) {
            if (!_faces[LC27::FontSFAdaptive]) _faces[LC27::FontSFAdaptive] = (CTFontDescriptorRef)CFRetain(d);
        } else if ([ps isEqualToString:@".SFAdaptiveSoftNumeric-Regular"]) {
            if (!_faces[LC27::FontSFAdaptiveSoft]) _faces[LC27::FontSFAdaptiveSoft] = (CTFontDescriptorRef)CFRetain(d);
        } else if ([ps isEqualToString:@".NewYorkNumeric-Light"]) {
            if (_faces[LC27::FontNewYork]) CFRelease(_faces[LC27::FontNewYork]);
            _faces[LC27::FontNewYork] = (CTFontDescriptorRef)CFRetain(d);
            exactNY = YES;
        } else if (!exactNY && !_faces[LC27::FontNewYork] && [ps containsString:@"NewYorkNumeric"]) {
            _faces[LC27::FontNewYork] = (CTFontDescriptorRef)CFRetain(d);
        }
    }
    CFRelease(descs);
    _loaded = (_faces[0] != NULL) || (_faces[1] != NULL) || (_faces[2] != NULL);
}

- (UIFont *)fontForStyle:(LC27::FontStyle)style
               pointSize:(double)pointSize
              heightAxis:(double)heightAxis
               widthAxis:(double)widthAxis
              weightAxis:(double)weightAxis
            softnessAxis:(double)softnessAxis {
    int idx = (int)style;
    if (idx < 0 || idx > 2) idx = 0;
    CTFontDescriptorRef base = _faces[idx] ?: _faces[0] ?: _faces[1] ?: _faces[2];
    if (!base) return nil;

    double pt = (std::isfinite(pointSize) && pointSize > 8.0) ? pointSize : 96.0;
    double h  = std::clamp(std::isfinite(heightAxis) ? heightAxis : 260.0, 100.0, 500.0);
    double w  = std::clamp(std::isfinite(widthAxis) ? widthAxis : 100.0, 60.0, 100.0);
    double wg = std::clamp(std::isfinite(weightAxis) ? weightAxis : 480.0, idx == 2 ? 300.0 : 100.0, 900.0);
    double sf = std::clamp(std::isfinite(softnessAxis) ? softnessAxis : 20.0, 0.0, 100.0);

    NSMutableDictionary<NSNumber *, NSNumber *> *vars = [NSMutableDictionary dictionaryWithCapacity:4];
    vars[@(LC27Tag('H','G','H','T'))] = @(h);
    vars[@(LC27Tag('w','d','t','h'))] = @(w);
    vars[@(LC27Tag('w','g','h','t'))] = @(wg);
    if (idx == LC27::FontSFAdaptiveSoft) {
        vars[@(LC27Tag('S','O','F','T'))] = @(sf);
    } else if (idx == LC27::FontSFAdaptive) {
        vars[@(LC27Tag('G','R','A','D'))] = @(400.0);
    } else {
        vars[@(LC27Tag('o','p','s','z'))] = @(std::clamp(pt, 12.0, 256.0));
    }

    NSDictionary *attrs = @{ (__bridge NSString *)kCTFontVariationAttribute: vars };
    CTFontDescriptorRef vDesc = CTFontDescriptorCreateCopyWithAttributes(base, (__bridge CFDictionaryRef)attrs);
    if (!vDesc) return nil;
    CTFontRef ctFont = CTFontCreateWithFontDescriptor(vDesc, (CGFloat)pt, NULL);
    CFRelease(vDesc);
    return ctFont ? CFBridgingRelease(ctFont) : nil;
}

@end

static CGPathRef LC27BuildRawGlyphPath(NSString *text, UIFont *font, double tracking, CGRect *outBox) {
    if (!text.length || !font) return NULL;
    NSDictionary *attrs = @{
        (__bridge NSString *)kCTFontAttributeName: font,
        (__bridge NSString *)kCTKernAttributeName: @(tracking),
    };
    CFAttributedStringRef as = CFAttributedStringCreate(kCFAllocatorDefault, (__bridge CFStringRef)text, (__bridge CFDictionaryRef)attrs);
    if (!as) return NULL;
    CTLineRef line = CTLineCreateWithAttributedString(as);
    CFRelease(as);
    if (!line) return NULL;

    CGMutablePathRef path = CGPathCreateMutable();
    CFArrayRef runs = CTLineGetGlyphRuns(line);
    CFIndex runCount = runs ? CFArrayGetCount(runs) : 0;
    for (CFIndex r = 0; r < runCount; ++r) {
        CTRunRef run = (CTRunRef)CFArrayGetValueAtIndex(runs, r);
        CFIndex gCount = CTRunGetGlyphCount(run);
        if (gCount <= 0) continue;
        CFDictionaryRef rAttrs = CTRunGetAttributes(run);
        CTFontRef rFont = rAttrs ? (CTFontRef)CFDictionaryGetValue(rAttrs, kCTFontAttributeName) : (__bridge CTFontRef)font;
        if (!rFont) rFont = (__bridge CTFontRef)font;
        std::vector<CGGlyph> glyphs((size_t)gCount);
        std::vector<CGPoint> pos((size_t)gCount);
        CTRunGetGlyphs(run, CFRangeMake(0, gCount), glyphs.data());
        CTRunGetPositions(run, CFRangeMake(0, gCount), pos.data());
        for (CFIndex g = 0; g < gCount; ++g) {
            CGPathRef gp = CTFontCreatePathForGlyph(rFont, glyphs[(size_t)g], NULL);
            if (!gp) continue;
            CGAffineTransform tr = CGAffineTransformMakeTranslation(pos[(size_t)g].x, pos[(size_t)g].y);
            CGPathAddPath(path, &tr, gp);
            CGPathRelease(gp);
        }
    }
    CFRelease(line);

    CGRect box = CGPathGetPathBoundingBox(path);
    if (CGRectIsNull(box) || CGRectIsEmpty(box)) {
        CGPathRelease(path);
        return NULL;
    }
    if (outBox) *outBox = box;
    return path;
}

CGPathRef LC27CreateAdaptiveTimePath(NSString *text,
                                     double basePointSize,
                                     double maxWidthPt,
                                     double availableHeightPt,
                                     const LC27::Config &cfg,
                                     CGRect *outTightBounds,
                                     double *outUsedHeightAxis) {
    if (!text.length) return NULL;
    double pt = std::clamp((basePointSize > 16.0 ? basePointSize : 96.0) * cfg.sizeScale, 42.0, 220.0);
    double tracking = -0.015 * pt * ((cfg.heightAxis - 100.0) / 400.0);

    auto makePath = [&](double hAxis, CGRect &rawBox) -> CGPathRef {
        UIFont *font = [LC27FontCatalog.shared fontForStyle:cfg.fontStyle
                                                  pointSize:pt
                                                 heightAxis:hAxis
                                                  widthAxis:cfg.widthAxis
                                                 weightAxis:cfg.weightAxis
                                               softnessAxis:cfg.softnessAxis];
        if (!font) font = [UIFont monospacedDigitSystemFontOfSize:(CGFloat)pt weight:UIFontWeightMedium];
        return LC27BuildRawGlyphPath(text, font, tracking, &rawBox);
    };

    double chosenH = cfg.heightAxis;
    CGRect rawBox = CGRectZero;
    CGPathRef raw = makePath(chosenH, rawBox);
    if (!raw) return NULL;

    // O(1) analytic height fitting: at most 1 refinement pass instead of 7-step binary search
    if (cfg.adaptiveAvoid && std::isfinite(availableHeightPt) && availableHeightPt > 24.0 &&
        CGRectGetHeight(rawBox) > availableHeightPt) {
        double estH = LC27::solveAdaptiveHeightAxis(cfg.heightAxis, CGRectGetHeight(rawBox), availableHeightPt);
        if (std::abs(estH - chosenH) > 2.0) {
            CGRect nextBox = CGRectZero;
            CGPathRef next = makePath(estH, nextBox);
            if (next) {
                CGPathRelease(raw);
                raw = next;
                rawBox = nextBox;
                chosenH = estH;
            }
        }
    }

    // Fit horizontally if wider than maxWidthPt, and flip CoreText Y-up into UIKit Y-down at (0,0)
    double scale = 1.0;
    if (maxWidthPt > 24.0 && CGRectGetWidth(rawBox) > maxWidthPt) {
        scale = std::min(scale, maxWidthPt / CGRectGetWidth(rawBox));
    }
    if (cfg.adaptiveAvoid && std::isfinite(availableHeightPt) && availableHeightPt > 24.0 &&
        CGRectGetHeight(rawBox) * scale > availableHeightPt) {
        scale = std::min(scale, availableHeightPt / CGRectGetHeight(rawBox));
    }

    CGAffineTransform norm = CGAffineTransformMake(
        (CGFloat)scale, 0.0,
        0.0, (CGFloat)(-scale),
        (CGFloat)(-CGRectGetMinX(rawBox) * scale),
        (CGFloat)(CGRectGetMaxY(rawBox) * scale)
    );
    CGPathRef finalPath = CGPathCreateCopyByTransformingPath(raw, &norm);
    CGPathRelease(raw);
    if (!finalPath) return NULL;

    if (outTightBounds) {
        *outTightBounds = CGRectMake(0.0, 0.0, CGRectGetWidth(rawBox) * scale, CGRectGetHeight(rawBox) * scale);
    }
    if (outUsedHeightAxis) {
        *outUsedHeightAxis = chosenH;
    }
    return finalPath;
}
