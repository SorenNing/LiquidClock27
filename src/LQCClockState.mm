#import "LQCClockState.h"
#import "LQCAdaptiveGeometry.h"
#import "LQCGlyphEffects.h"
#import "LQCMaskIPC.h"
#import "LQCRuntime.h"
#import <objc/message.h>
#include <math.h>
#include <float.h>

// Forward declarations
static BOOL LQCExactClass(id object, NSString *name);
static void LQCCollectLabels(UIView *view, NSMutableArray<UILabel *> *labels);
static BOOL LQCWithinLegibility(UILabel *label, UIView *host);
static BOOL LQCLooksLikeTimeText(NSString *text);
static CGRect LQCRectInView(UIView *view, UIView *container);
static CGRect LQCVisibleObstacleRect(UIView *view, UIView *container, CGRect windowRect);
static double LQCNearestObstacleTop(UIView *host, UIView *container, CGRect source);

static BOOL LQCExactClass(id object, NSString *name) {
    return [NSStringFromClass([object class]) isEqualToString:name];
}

static void LQCCollectLabels(UIView *view, NSMutableArray<UILabel *> *labels) {
    if ([view isKindOfClass:UILabel.class]) [labels addObject:(UILabel *)view];
    for (UIView *subview in view.subviews) LQCCollectLabels(subview, labels);
}

static BOOL LQCWithinLegibility(UILabel *label, UIView *host) {
    for (UIView *view = label.superview; view && view != host; view = view.superview) {
        if (LQCExactClass(view, @"SBUILegibilityLabel")) return YES;
    }
    return NO;
}

static BOOL LQCLooksLikeTimeText(NSString *text) {
    return text.length &&
           [text rangeOfString:@":"].location != NSNotFound &&
           [text rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet].location != NSNotFound;
}

UILabel *LQCCoreSelectSource(UIView *host) {
    BOOL legacy = LQCExactClass(host, @"SBFLockScreenDateView");
    NSMutableArray<UILabel *> *labels = [NSMutableArray array];
    if (legacy) {
        SEL selector = sel_registerName("_timeLabel");
        UIView *time = [host respondsToSelector:selector] ? ((id (*)(id, SEL))objc_msgSend)(host, selector) : nil;
        if (LQCExactClass(time, @"SBUILegibilityLabel")) LQCCollectLabels(time, labels);
        else {
            for (UIView *subview in host.subviews) {
                if (LQCExactClass(subview, @"SBUILegibilityLabel")) LQCCollectLabels(subview, labels);
            }
        }
    } else {
        SEL selector = sel_registerName("textLabel");
        id label = [host respondsToSelector:selector] ? ((id (*)(id, SEL))objc_msgSend)(host, selector) : nil;
        if ([label isKindOfClass:UILabel.class]) return label;
        LQCCollectLabels(host, labels);
    }
    UILabel *best = nil;
    double bestScore = -DBL_MAX;
    for (UILabel *label in labels) {
        NSString *text = label.text.length ? label.text : label.attributedText.string;
        if (!text.length || (legacy && !LQCWithinLegibility(label, host))) continue;
        double score = label.font.pointSize + (LQCLooksLikeTimeText(text) ? 1000.0 : 0.0);
        if (!legacy && LQCExactClass(label, @"_UIAnimatingLabel")) score += 200.0;
        if (bestScore < score) {
            best = label;
            bestScore = score;
        }
    }
    return best;
}

UIView *LQCCoreVisibleSource(UILabel *source) {
    if (!source || LQCExactClass(source, @"_UIAnimatingLabel")) return nil;
    for (UIView *view = source; view; view = view.superview) {
        if (LQCExactClass(view, @"SBUILegibilityLabel")) return view;
    }
    return source;
}

UIView *LQCCoreRenderContainer(UIView *host) {
    if (LQCExactClass(host, @"SBFLockScreenDateView")) return host.superview ?: host;
    UIView *candidate = host;
    for (UIView *view = host.superview; view; view = view.superview) {
        if (LQCExactClass(view, @"CSProminentDisplayView")) return view;
        if (LQCExactClass(view, @"CSCoverSheetView")) candidate = view;
    }
    return candidate;
}

static CGRect LQCRectInView(UIView *view, UIView *container) {
    CALayer *source = view.layer.presentationLayer;
    CALayer *target = container.layer.presentationLayer;
    if (source && target && view != container) {
        CGRect rect = [target convertRect:source.bounds fromLayer:source];
        if (!CGRectIsNull(rect) && !CGRectIsInfinite(rect) && !CGRectIsEmpty(rect)) return rect;
    }
    return [view convertRect:view.bounds toView:container];
}

static CGRect LQCVisibleObstacleRect(UIView *view, UIView *container, CGRect windowRect) {
    CGRect rect = CGRectIntersection(LQCRectInView(view, container), windowRect);
    for (UIView *node = view; node && !CGRectIsEmpty(rect); node = node.superview) {
        CALayer *live = node.layer.presentationLayer ?: node.layer;
        if (live.hidden || live.opacity < 0.025 || (live == node.layer && node.hidden)) return CGRectNull;
        if (node != view && live.masksToBounds) {
            rect = CGRectIntersection(rect, LQCRectInView(node, container));
        }
        if (node == view.window) break;
    }
    return rect;
}

static double LQCNearestObstacleTop(UIView *host, UIView *container, CGRect source) {
    const CGFloat center = CGRectGetMidX(source);
    const CGFloat halfWidth = fmax(CGRectGetWidth(source) * 0.5, CGRectGetWidth(container.bounds) * 0.47);
    const double left = center - halfWidth, right = center + halfWidth;
    CGRect windowRect = LQCRectInView(container.window, container);
    double nearest = DBL_MAX;
    for (UIView *view in LQCObstacles(host)) {
        if (view.window != container.window) continue;
        const CGRect rect = LQCVisibleObstacleRect(view, container, windowRect);
        const BOOL control = LQCObstacleIsControl(view);
        nearest = fmin(nearest, LQCAdaptiveGeometry::obstacleTop(
            CGRectGetMinX(rect), CGRectGetMinY(rect),
            CGRectGetWidth(rect), CGRectGetHeight(rect),
            left, right, CGRectGetMinY(source), control));
    }
    CGRect art = LQCArtworkRectInView(container);
    if (!CGRectIsNull(art) && CGRectGetWidth(art) >= 180.0 && CGRectGetHeight(art) >= 48.0 &&
        CGRectGetMaxX(art) > left && CGRectGetMinX(art) < right &&
        CGRectGetMaxY(art) > CGRectGetMinY(source)) {
        nearest = fmin(nearest, CGRectGetMinY(art));
    }
    return nearest;
}

@interface LQCClockState ()
@property(nonatomic, strong) LQCGlyphEffects *glyphEffects;
@property(nonatomic, copy) NSString *effectsIdentity;
@property(nonatomic, copy) NSString *glyphContentIdentity;
@property(nonatomic, strong) UIBezierPath *canonicalGlyph;
@property(nonatomic) double canonicalAdvance;
@property(nonatomic) double obstacleCeiling;
@property(nonatomic) CFTimeInterval obstacleSampleTime;
@property(nonatomic) CGSize publishedMaskSize;
- (void)restoreSource;
- (void)refreshGlyphEffects;
- (void)applyPath:(CGPathRef)path
           bounds:(CGRect)lineBounds
           source:(CGRect)source
        container:(UIView *)container
           canvas:(CGSize)canvas
        available:(double)available
             mode:(NSInteger)mode
        safeWhite:(BOOL)safeWhite
           reason:(NSString *)reason
          visible:(UIView *)visible;
@end

@implementation LQCClockState

- (void)scheduleApply:(NSString *)reason {
    self.layoutCalls++;
    if (self.scheduled) return;
    self.scheduled = YES;
    __weak LQCClockState *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        LQCClockState *state = weakSelf;
        if (state) {
            state.scheduled = NO;
            [state applyReason:reason];
        }
    });
}

- (BOOL)nativeTimeNeedsHiding {
    BOOL enabled = self.editorPreview && self.editorPreferences[@"LQC.Enabled"]
        ? [self.editorPreferences[@"LQC.Enabled"] boolValue]
        : LQCHostEnabled();
    if (!enabled || self.applying || !self.host.window || !self.sourceLabel || !self.hasRenderedGlyph || !self.glassView) {
        return NO;
    }
    if (!LQCBackboardSafeMode() && self.glassView.lqcFilterAttached &&
        self.glassView.maskView == self.glyphMaskView && self.glyphMaskLayer.path) {
        return YES;
    }
    return self.colorOverlayView && self.colorMaskLayer.path;
}

- (void)refreshGlyphEffects {
    LQCGlyphEffects *effects = self.glyphEffects;
    if (!effects || self.applying) return;
    UIView *container = self.renderContainer;
    UIView *color = self.colorOverlayView;
    UIView *digit = color ?: self.glassView;
    BOOL visible = container.window && digit && digit.superview == container && !digit.hidden &&
                   digit.alpha > 0.01 && (!color || self.colorMaskLayer.path) && [self nativeTimeNeedsHiding];
    if (visible) [effects placeIn:container digitView:digit];
    [effects refreshWithTrait:container.traitCollection visible:visible];
}

- (void)reassertNativeTimeHidden {
    if (self.glassView) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        self.glassView.hidden = NO;
        if (self.glassView.maskView != self.glyphMaskView) {
            self.glassView.maskView = self.glyphMaskView;
        }
        [CATransaction commit];
    }
    [self refreshGlyphEffects];
    if (![self nativeTimeNeedsHiding]) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (self.sourceLabel.alpha != 0.0) self.sourceLabel.alpha = 0.0;
    UIView *visible = self.visibleSourceView;
    if (visible && visible != self.sourceLabel) {
        if (!visible.hidden) visible.hidden = YES;
        if (visible.alpha != 0.0) visible.alpha = 0.0;
        if (visible.layer.opacity != 0.0f) visible.layer.opacity = 0.0f;
    }
    [CATransaction commit];
}

- (void)restoreSource {
    if (self.sourceLabel && !self.applying) {
        self.applying = YES;
        if (self.previousFont) self.sourceLabel.font = self.previousFont;
        self.sourceLabel.alpha = self.previousLabelAlpha;
        self.sourceLabel.hidden = self.previousLabelHidden;
        self.applying = NO;
    }
    if (self.visibleSourceView) {
        BOOL previous = self.applying;
        self.applying = YES;
        self.visibleSourceView.hidden = self.previousVisibleSourceHidden;
        self.visibleSourceView.alpha = self.previousVisibleSourceAlpha;
        self.visibleSourceView.layer.opacity = self.previousVisibleSourceLayerOpacity;
        self.applying = previous;
    }
    self.sourceLabel = nil;
    self.visibleSourceView = nil;
    self.previousFont = nil;
}

- (void)restore {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [self restoreSource];
    [self.glyphEffects reset];
    self.glyphEffects = nil;
    self.glassView.maskView = nil;
    [self.glassView removeFromSuperview];
    [self.colorOverlayView removeFromSuperview];
    self.glassView = nil;
    self.colorOverlayView = nil;
    self.colorGradientLayer = nil;
    self.colorMaskView = nil;
    self.colorMaskLayer = nil;
    self.glyphMaskView = nil;
    self.glyphMaskLayer = nil;
    self.renderContainer = nil;
    self.renderCanvasSize = CGSizeZero;
    self.renderedGlyphBounds = CGRectZero;
    self.hasRenderedGlyph = NO;
    self.complicationLayoutShift = 0.0;
    self.complicationRow = nil;
    if (!self.editorPreview) [LQCCoreRenderContainer(self.host) setNeedsLayout];
    self.lastSignature = nil;
    self.effectsIdentity = nil;
    self.glyphContentIdentity = nil;
    self.canonicalGlyph = nil;
    self.canonicalAdvance = 0.0;
    self.obstacleSampleTime = 0.0;
    [CATransaction commit];
}

- (void)applyReason:(NSString *)reason {
    if (self.editorPreview) {
        LQCSetEditorOverride(self.editorPreferences);
        @try {
            [self applyReasonInternal:reason];
        } @finally {
            LQCSetEditorOverride(nil);
        }
        if (self.editorDidRender) self.editorDidRender();
    } else {
        [self applyReasonInternal:reason];
    }
}

- (void)applyReasonInternal:(NSString *)reason {
    UIView *host = self.host;
    if (!host.window) return;
    CFTimeInterval start = CACurrentMediaTime();
    UILabel *label = LQCCoreSelectSource(host);
    if (LQCHostEnabled() && (!label || !(label.text.length || label.attributedText.length))) {
        [self reassertNativeTimeHidden];
        return;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    @try {
        if (label != self.sourceLabel) {
            UIView *newVisible = LQCCoreVisibleSource(label);
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            [self restoreSource];
            [CATransaction commit];
            self.lastSignature = nil;
            self.sourceLabel = label;
            self.visibleSourceView = newVisible;
            self.previousVisibleSourceAlpha = self.visibleSourceView.alpha;
            self.previousVisibleSourceLayerOpacity = self.visibleSourceView.layer.opacity;
            self.previousVisibleSourceHidden = self.visibleSourceView.hidden;

            UIFont *font = objc_getAssociatedObject(label, &LQCCoreFontKey);
            if (!font && ![label.font.fontName containsString:@"Adaptive"]) {
                font = label.font;
                objc_setAssociatedObject(label, &LQCCoreFontKey, font, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            self.previousFont = font ?: label.font;
            self.previousLabelAlpha = label.alpha;
            self.previousLabelHidden = label.hidden;
            self.previousLabelFrame = label.frame;
        }
        if (!label) return;

        UIView *visible = self.visibleSourceView ?: LQCCoreVisibleSource(label);
        BOOL enabled = LQCHostEnabled();
        UIView *container = (self.editorPreview && self.editorContainer) ? self.editorContainer : LQCCoreRenderContainer(host);
        CGRect source = LQCRectInView(host, container);

        const double target = (enabled && !self.editorPreview) ? LQCNearestObstacleTop(host, container, source) : DBL_MAX;
        const double freeCeiling = CGRectGetMaxY(LQCRectInView(container.window, container)) + LQCAdaptiveGeometry::kObstacleGap;
        const BOOL sameContainer = (container == self.renderContainer);
        const double nearest = self.editorPreview ? DBL_MAX : LQCAdaptiveGeometry::releaseCeiling(
            enabled && sameContainer && self.obstacleSampleTime > 0 ? self.obstacleCeiling : DBL_MAX,
            target, freeCeiling, start - self.obstacleSampleTime);
        self.obstacleCeiling = nearest;
        self.obstacleSampleTime = (enabled && !self.editorPreview) ? start : 0.0;
        if (enabled && !self.editorPreview && fmin(target, freeCeiling) - nearest > 0.20) LQCTrackMotion();

        NSInteger mode = LQCEnabled(@"LQC.Rainbow.Enabled") ? 1 : (LQCEnabled(@"LQC.CustomColor.Enabled") ? 2 : 0);
        BOOL safeWhite = (mode == 0) && LQCBackboardSafeMode();
        NSInteger fontStyle = LQCInteger(@"LQC.FontStyle", 0, 0, 2);
        BOOL adaptiveMode = LQCEnabled(@"LQC.AdaptiveMode");
        BOOL dispEnabled = LQCEnabled(@"LQC.Dispersion.Enabled");
        double clarity = LQCCoreNumber(@"LQC.GlassClarity", 72.0);
        double weight = LQCCoreNumber(@"LQC.VariableFont.Weight", 480.0);
        double width = LQCCoreNumber(@"LQC.VariableFont.Width", 100.0);
        double height = LQCCoreNumber(@"LQC.VariableFont.Height", 500.0);
        double softness = LQCCoreNumber(@"LQC.VariableFont.Softness", 20.0);
        double sizeScale = LQCCoreNumber(@"LQC.VariableFont.SizeScale", 1.05);

        NSString *text = label.text.length ? label.text : label.attributedText.string;
        CGRect surfaceBounds = container.bounds;
        NSString *signature = [NSString stringWithFormat:
            @"%d|%ld|%d|%d|%.1f|%@|%.2f|%.1f|%.1f|%.1f|%.1f|%.2f|%.1f|%.2f|%.2f|%.2f|%.2f|%ld|%d|%@|%ld|%.2f|%.2f|%.2f|%.2f|%.2f",
            enabled, (long)fontStyle, adaptiveMode, dispEnabled, clarity, text,
            self.previousFont.pointSize, weight, width, height, softness, sizeScale, nearest,
            CGRectGetMinX(source), CGRectGetMinY(source), CGRectGetWidth(source), CGRectGetHeight(source),
            (long)mode, safeWhite, mode == 2 ? LQCCoreString(@"LQC.CustomColor.Hex", @"#FFFFFF") : @"",
            (long)container.traitCollection.userInterfaceStyle, container.traitCollection.displayScale,
            surfaceBounds.origin.x, surfaceBounds.origin.y, surfaceBounds.size.width, surfaceBounds.size.height];
        if (mode == 1) {
            for (UIColor *c in LQCCoreRainbowColors()) {
                CGFloat r = 0, g = 0, b = 0, a = 0;
                [c getRed:&r green:&g blue:&b alpha:&a];
                signature = [signature stringByAppendingFormat:@"|%.2f,%.2f,%.2f", r, g, b];
            }
        }

        BOOL reusable;
        if (!enabled) {
            reusable = !self.glassView && !self.colorOverlayView;
        } else {
            reusable = sameContainer && self.glassView && ((mode == 0 && !safeWhite) || self.colorOverlayView);
        }
        if ([signature isEqualToString:self.lastSignature] && reusable) {
            [self reassertNativeTimeHidden];
            self.skippedChanges++;
            return;
        }
        self.lastSignature = signature;
        self.applying = YES;

        if (!enabled) {
            self.hasRenderedGlyph = NO;
            self.renderedGlyphBounds = CGRectZero;
            self.complicationLayoutShift = 0.0;
            if (!self.editorPreview) [container setNeedsLayout];
            if (self.previousFont) label.font = self.previousFont;
            label.alpha = self.previousLabelAlpha;
            label.hidden = self.previousLabelHidden;
            visible.hidden = self.previousVisibleSourceHidden;
            visible.alpha = self.previousVisibleSourceAlpha;
            visible.layer.opacity = self.previousVisibleSourceLayerOpacity;
            [self.glyphEffects reset];
            self.glyphEffects = nil;
            self.glassView.maskView = nil;
            [self.glassView removeFromSuperview];
            [self.colorOverlayView removeFromSuperview];
            self.glassView = nil;
            self.colorOverlayView = nil;
            self.colorGradientLayer = nil;
            self.colorMaskView = nil;
            self.colorMaskLayer = nil;
            self.glyphMaskView = nil;
            self.glyphMaskLayer = nil;
        } else {
            double fittedHeight = height, tracking = 0.0, naturalHeight = 0.0;
            UIFont *font = LQCResolveDisplayFont(
                LQCAdaptiveFontStore.shared,
                self.previousFont,
                text,
                source,
                CGRectGetWidth(surfaceBounds),
                nearest,
                &fittedHeight,
                &tracking,
                &naturalHeight);
            NSString *contentIdentity = [NSString stringWithFormat:
                @"%@|%ld|%d|%@|%.6g|%.6g|%.6g|%.6g|%.6g|%.6g|%.6g",
                text, (long)fontStyle, adaptiveMode, self.previousFont.fontName,
                self.previousFont.pointSize, sizeScale, weight, width, height, softness, tracking];
            NSString *identity = font ? [contentIdentity stringByAppendingFormat:@"|%.6g", fittedHeight] : nil;

            if (font && (!self.canonicalGlyph || ![identity isEqualToString:self.effectsIdentity])) {
                CGRect rawBounds = CGRectZero;
                double advance = 0.0;
                CGPathRef raw = LQCConstructGlyphPath(text, font, tracking, &rawBounds, &advance);
                if (raw && !CGPathIsEmpty(raw)) {
                    rawBounds = CGPathGetPathBoundingBox(raw);
                    CGAffineTransform normalize = {1, 0, 0, -1, -CGRectGetMinX(rawBounds), CGRectGetMaxY(rawBounds)};
                    CGPathRef local = CGPathCreateCopyByTransformingPath(raw, &normalize);
                    if (local && !CGRectIsEmpty(CGPathGetPathBoundingBox(local))) {
                        self.canonicalGlyph = [UIBezierPath bezierPathWithCGPath:local];
                        self.canonicalAdvance = advance;
                        self.effectsIdentity = identity;
                        self.glyphContentIdentity = contentIdentity;
                    }
                    if (local) CGPathRelease(local);
                }
                if (raw) CGPathRelease(raw);
            }
            if (font && self.canonicalGlyph && [identity isEqualToString:self.effectsIdentity]) {
                CGPathRef local = self.canonicalGlyph.CGPath;
                CGRect localBounds = CGPathGetPathBoundingBox(local);
                const double natural = CGRectGetHeight(localBounds) + LQCAdaptiveGeometry::kVerticalInsets;
                const double available = (nearest >= 1e9)
                    ? natural
                    : fmax(nearest - CGRectGetMinY(source) - LQCAdaptiveGeometry::kObstacleGap, 1.0);
                CGSize canvas = CGSizeMake(
                    fmax(ceil(fmax(CGRectGetWidth(localBounds), self.canonicalAdvance) + 40.0), self.previousLabelFrame.size.width),
                    fmax(natural, self.previousLabelFrame.size.height));
                self.renderCanvasSize = canvas;
                [self applyPath:local
                         bounds:localBounds
                         source:source
                      container:container
                         canvas:canvas
                      available:available
                           mode:mode
                      safeWhite:safeWhite
                         reason:reason
                        visible:visible];
            } else {
                self.lastSignature = nil;
            }
        }
        self.applying = NO;
        [self reassertNativeTimeHidden];
        self.appliedChanges++;
    } @finally {
        self.applying = NO;
        [CATransaction commit];
    }
}

- (void)applyPath:(CGPathRef)path
           bounds:(CGRect)lineBounds
           source:(CGRect)source
        container:(UIView *)container
           canvas:(CGSize)canvas
        available:(double)available
             mode:(NSInteger)mode
        safeWhite:(BOOL)safeWhite
           reason:(NSString *)reason
          visible:(UIView *)visible
{
    const CGRect frame = container.bounds;
    const CGAffineTransform placement = LQCComputeGlyphPlacement(lineBounds, source, canvas, CGRectGetWidth(frame), available);
    if (placement.d == 0.0 && isfinite(available) && available <= LQCAdaptiveGeometry::kVerticalInsets) {
        if (self.hasRenderedGlyph) {
            LQCClearGlyphMask(self.publishedMaskSize);
            self.hasRenderedGlyph = NO;
            self.renderedGlyphBounds = CGRectZero;
            self.glyphMaskLayer.path = NULL;
            self.colorMaskLayer.path = NULL;
            self.publishedMaskSize = CGSizeZero;
            [self.glyphEffects refreshWithTrait:container.traitCollection visible:NO];
            [self.glassView.layer setNeedsDisplay];
            [container setNeedsLayout];
        }
        self.sourceLabel.alpha = self.previousLabelAlpha;
        self.sourceLabel.hidden = self.previousLabelHidden;
        if (visible && visible != self.sourceLabel) {
            visible.hidden = self.previousVisibleSourceHidden;
            visible.alpha = self.previousVisibleSourceAlpha;
            visible.layer.opacity = self.previousVisibleSourceLayerOpacity;
        }
        return;
    }

    CGAffineTransform maskPlacement = placement;
    maskPlacement.tx -= frame.origin.x;
    maskPlacement.ty -= frame.origin.y;
    const CGPathRef transformed = CGPathCreateCopyByTransformingPath(path, &maskPlacement);
    const CGRect transformedBounds = transformed ? CGPathGetPathBoundingBox(transformed) : CGRectNull;
    if (!transformed || CGPathIsEmpty(transformed) || CGRectIsEmpty(transformedBounds) ||
        CGRectIsInfinite(transformedBounds) || !isfinite(CGRectGetMinX(transformedBounds)) ||
        !isfinite(CGRectGetMinY(transformedBounds))) {
        if (transformed) CGPathRelease(transformed);
        self.lastSignature = nil;
        return;
    }

    const BOOL effectsEnabled = (mode == 0 || mode == 2) && !safeWhite;
    if (effectsEnabled) {
        if (!self.glyphEffects) self.glyphEffects = [LQCGlyphEffects new];
        __weak LQCClockState *weakSelf = self;
        BOOL ready = [self.glyphEffects prepareGlyphPath:path identity:self.glyphContentIdentity trait:container.traitCollection completion:^{
            LQCClockState *state = weakSelf;
            if (state.host.window) {
                state.lastSignature = nil;
                [state scheduleApply:@"glyph-ready"];
            }
        }];
        if (!ready) {
            self.lastSignature = nil;
            CGPathRelease(transformed);
            return;
        }
    }

    const BOOL needsBackendMask = !LQCBackboardSafeMode();
    const BOOL maskChanged = !self.glyphMaskLayer.path ||
        !CGPathEqualToPath(self.glyphMaskLayer.path, transformed) ||
        !CGSizeEqualToSize(self.publishedMaskSize, frame.size);
    BOOL maskPublished = YES;
    if (needsBackendMask && maskChanged) {
        float scale = (float)(container.traitCollection.displayScale >= 1.0 ? MIN(container.traitCollection.displayScale, 3.0) : 2.0);
        maskPublished = LQCPublishGlyphMask(transformed, frame.size, scale, 18.0f);
        if (!maskPublished && !self.editorPreview) {
            self.lastSignature = nil;
            CGPathRelease(transformed);
            return;
        }
    }
    self.publishedMaskSize = (needsBackendMask && maskPublished) ? frame.size : CGSizeZero;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (!self.glassView) {
        self.glassView = [[LQCBackdropView alloc] initWithFrame:frame filterType:@"com.ning.liquidclock.glass.clock"];
        self.glassView.userInteractionEnabled = NO;
        self.glassView.backgroundColor = UIColor.clearColor;
    }
    if (self.glassView.superview != container) {
        [self.glassView removeFromSuperview];
        [container addSubview:self.glassView];
    }

    const BOOL editorFallbackGlass = self.editorPreview && !mode && !safeWhite &&
        (!maskPublished || !self.glassView.lqcFilterAttached);
    if (mode || safeWhite || editorFallbackGlass) {
        UIView *ov = self.colorOverlayView;
        CAGradientLayer *gl = self.colorGradientLayer;
        UIView *mv = self.colorMaskView;
        CAShapeLayer *ml = self.colorMaskLayer;
        LQCCoreEnsureColorOverlay(container, frame, &ov, &gl, &mv, &ml);
        self.colorOverlayView = ov;
        self.colorGradientLayer = gl;
        self.colorMaskView = mv;
        self.colorMaskLayer = ml;
    } else {
        [self.colorOverlayView removeFromSuperview];
        self.colorOverlayView = nil;
        self.colorGradientLayer = nil;
        self.colorMaskView = nil;
        self.colorMaskLayer = nil;
    }

    self.renderContainer = container;
    self.glassView.layer.bounds = (CGRect){CGPointZero, frame.size};
    self.glassView.layer.position = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));

    if (self.colorOverlayView) {
        if (mode == 1) {
            LQCCoreUpdateRainbowGradient(self.colorGradientLayer, self.colorOverlayView, self.colorMaskView, self.colorMaskLayer, frame);
        } else {
            self.colorOverlayView.frame = frame;
            self.colorMaskView.frame = self.colorOverlayView.bounds;
            self.colorMaskLayer.frame = self.colorMaskView.bounds;
            UIColor *solid = editorFallbackGlass
                ? [UIColor colorWithWhite:1.0 alpha:0.24]
                : (safeWhite ? UIColor.whiteColor : LQCCoreColorFromHex(LQCCoreString(@"LQC.CustomColor.Hex", @"#FFFFFF"), UIColor.whiteColor));
            self.colorGradientLayer.colors = @[(__bridge id)solid.CGColor, (__bridge id)solid.CGColor];
            self.colorOverlayView.alpha = 1.0;
        }
    }

    self.glassView.clipsToBounds = NO;
    self.glassView.layer.masksToBounds = NO;
    if (!self.glyphMaskView) {
        self.glyphMaskView = [[UIView alloc] initWithFrame:self.glassView.bounds];
        self.glyphMaskView.backgroundColor = UIColor.clearColor;
        self.glyphMaskLayer = [CAShapeLayer layer];
        self.glyphMaskLayer.fillColor = UIColor.whiteColor.CGColor;
        self.glyphMaskLayer.actions = @{@"path": NSNull.null, @"bounds": NSNull.null, @"position": NSNull.null};
        [self.glyphMaskView.layer addSublayer:self.glyphMaskLayer];
        self.glassView.maskView = self.glyphMaskView;
    }
    self.glyphMaskView.layer.bounds = self.glassView.bounds;
    self.glyphMaskView.layer.position = CGPointMake(CGRectGetMidX(self.glassView.bounds), CGRectGetMidY(self.glassView.bounds));
    self.glyphMaskLayer.frame = self.glyphMaskView.bounds;
    if (maskChanged) [self.glassView.layer setNeedsDisplay];
    self.glyphMaskLayer.path = transformed;

    if (effectsEnabled) {
        [self.glyphEffects commitGlyphPath:path transform:placement containerBounds:frame];
    } else {
        [self.glyphEffects reset];
        self.glyphEffects = nil;
    }

    const double bottom = CGRectGetMaxY(transformedBounds) + frame.origin.y;
    if (!self.editorPreview && (!self.hasRenderedGlyph || fabs(bottom - self.renderedGlyphBottom) > 0.25)) {
        [container setNeedsLayout];
    }
    self.renderedGlyphBottom = bottom;
    self.renderedGlyphBounds = CGRectOffset(transformedBounds, frame.origin.x, frame.origin.y);
    self.hasRenderedGlyph = YES;
    if (self.colorOverlayView) LQCCoreUpdateColorMaskPath(self.colorMaskLayer, transformed);
    CGPathRelease(transformed);

    if (!self.editorPreview && ![reason isEqualToString:@"motion"]) LQCTrackMotion();

    BOOL hidden = self.hasRenderedGlyph &&
        ((!LQCBackboardSafeMode() && self.glassView.lqcFilterAttached) ||
         (self.colorOverlayView && self.colorMaskLayer.path));
    self.sourceLabel.alpha = hidden ? 0.0 : self.previousLabelAlpha;
    self.sourceLabel.hidden = self.previousLabelHidden;
    if (visible && visible != self.sourceLabel) {
        visible.hidden = hidden ? YES : self.previousVisibleSourceHidden;
        visible.alpha = hidden ? 0.0 : self.previousVisibleSourceAlpha;
        visible.layer.opacity = hidden ? 0.0f : self.previousVisibleSourceLayerOpacity;
    }
    if (self.colorOverlayView && container.subviews.lastObject != self.colorOverlayView) {
        [container bringSubviewToFront:self.colorOverlayView];
    }
    [CATransaction commit];
}

@end
