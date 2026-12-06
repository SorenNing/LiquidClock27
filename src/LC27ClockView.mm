#import "LC27ClockView.h"
#import "LC27AdaptiveFont.h"
#import "LC27EngineBridge.h"
#import <QuartzCore/QuartzCore.h>
#include <math.h>

static constexpr CGFloat kLC27BezelPadPt = 16.0;

@interface LC27ClockView () {
    UIView *_engineGlassView;
    UIVisualEffectView *_fallbackBlurView;
    CAShapeLayer *_fallbackMaskLayer;
    CAShapeLayer *_fallbackOutlineLayer;
    CAGradientLayer *_rainbowLayer;
    CAShapeLayer *_rainbowMaskLayer;
    CAShapeLayer *_shadowLayer;
    NSString *_lastSignature;
    CGRect _tightDigitFrame;
    BOOL _usingLiveEngine;
}
@end

@implementation LC27ClockView

- (CGRect)tightDigitFrameInSuperview { return _tightDigitFrame; }
- (BOOL)usingLiveGlassEngine { return _usingLiveEngine; }

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.userInteractionEnabled = NO;
        self.backgroundColor = UIColor.clearColor;
        self.opaque = NO;
        self.clipsToBounds = NO;
        self.layer.masksToBounds = NO;
    }
    return self;
}

- (void)ensureShadowLayer {
    if (_shadowLayer) return;
    _shadowLayer = [CAShapeLayer layer];
    _shadowLayer.fillColor = UIColor.clearColor.CGColor;
    _shadowLayer.shadowColor = UIColor.blackColor.CGColor;
    _shadowLayer.shadowOpacity = 0.055f;
    _shadowLayer.shadowRadius = 6.0;
    _shadowLayer.shadowOffset = CGSizeMake(0.0, 4.0);
    _shadowLayer.actions = @{@"path": NSNull.null, @"shadowPath": NSNull.null, @"bounds": NSNull.null, @"position": NSNull.null};
    [self.layer insertSublayer:_shadowLayer atIndex:0];
}

- (void)ensureFallbackLayers {
    if (!_fallbackBlurView) {
        UIBlurEffect *eff = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterial];
        _fallbackBlurView = [[UIVisualEffectView alloc] initWithEffect:eff];
        _fallbackBlurView.userInteractionEnabled = NO;
        _fallbackMaskLayer = [CAShapeLayer layer];
        _fallbackMaskLayer.fillColor = UIColor.blackColor.CGColor;
        _fallbackMaskLayer.actions = @{@"path": NSNull.null};
        _fallbackBlurView.layer.mask = _fallbackMaskLayer;
        [self addSubview:_fallbackBlurView];
    }
    if (!_fallbackOutlineLayer) {
        _fallbackOutlineLayer = [CAShapeLayer layer];
        _fallbackOutlineLayer.fillColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;
        _fallbackOutlineLayer.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.55].CGColor;
        _fallbackOutlineLayer.lineWidth = 1.0;
        _fallbackOutlineLayer.actions = @{@"path": NSNull.null};
        [self.layer addSublayer:_fallbackOutlineLayer];
    }
}

- (void)ensureRainbowLayers {
    if (!_rainbowLayer) {
        _rainbowLayer = [CAGradientLayer layer];
        _rainbowLayer.startPoint = CGPointMake(0.0, 0.2);
        _rainbowLayer.endPoint = CGPointMake(1.0, 0.8);
        _rainbowLayer.colors = @[
            (__bridge id)[UIColor colorWithRed:0.30 green:0.78 blue:1.00 alpha:0.92].CGColor,
            (__bridge id)[UIColor colorWithRed:0.58 green:0.46 blue:1.00 alpha:0.92].CGColor,
            (__bridge id)[UIColor colorWithRed:1.00 green:0.42 blue:0.68 alpha:0.92].CGColor,
            (__bridge id)[UIColor colorWithRed:1.00 green:0.72 blue:0.32 alpha:0.92].CGColor,
        ];
        _rainbowMaskLayer = [CAShapeLayer layer];
        _rainbowMaskLayer.fillColor = UIColor.blackColor.CGColor;
        _rainbowMaskLayer.actions = @{@"path": NSNull.null};
        _rainbowLayer.mask = _rainbowMaskLayer;
        _rainbowLayer.actions = @{@"bounds": NSNull.null, @"position": NSNull.null};
        [self.layer addSublayer:_rainbowLayer];
    }
}

- (void)renderTimeText:(NSString *)text
         basePointSize:(double)basePointSize
           anchorFrame:(CGRect)anchorFrame
       containerBounds:(CGRect)containerBounds
       availableHeight:(double)availableHeight
                config:(const LC27::Config &)cfg {
    if (!text.length || CGRectIsEmpty(containerBounds)) return;

    const BOOL engineLive = LC27IsGlassEngineReady();
    NSString *sig = [NSString stringWithFormat:@"%@|%.1f|%d|%d|%d|%.1f|%.2f|%.1f|%.1f|%.1f|%.2f|%.2f|%d|%06x|%.1f|%.1f|%.1f|%.1f|%.1f|%d",
                     text, basePointSize, (int)cfg.fontStyle, cfg.adaptiveAvoid, (int)cfg.colorMode,
                     cfg.heightAxis, cfg.sizeScale, cfg.widthAxis, cfg.weightAxis, cfg.softnessAxis,
                     cfg.clarity, cfg.refraction, cfg.dispersion, cfg.customRGB,
                     CGRectGetMidX(anchorFrame), CGRectGetMinY(anchorFrame),
                     CGRectGetWidth(containerBounds), CGRectGetHeight(containerBounds),
                     std::isfinite(availableHeight) ? std::floor(availableHeight) : -1.0,
                     engineLive];
    if ([sig isEqualToString:_lastSignature] && self.superview) {
        return;
    }

    double maxW = CGRectGetWidth(containerBounds) * 0.90;
    CGRect digitBounds = CGRectZero;
    double usedH = cfg.heightAxis;
    CGPathRef normPath = LC27CreateAdaptiveTimePath(text, basePointSize, maxW, availableHeight, cfg, &digitBounds, &usedH);
    if (!normPath) return;

    // Position tightly centered around anchorFrame.midX (window-space top floor enforced by caller)
    double digitW = CGRectGetWidth(digitBounds);
    double digitH = CGRectGetHeight(digitBounds);
    double originX = CGRectGetMidX(anchorFrame) - digitW * 0.5;
    double originY = std::max(CGRectGetMinY(anchorFrame), 0.0);
    originX = std::clamp(originX, 8.0, std::max(8.0, CGRectGetWidth(containerBounds) - digitW - 8.0));

    // Compact tight bounding box (+16pt bezel pad) -> typically <18% of screen area (vs 100% legacy!)
    LC27::TightBox tb = LC27::computeTightBox(originX, originY, digitW, digitH,
                                             kLC27BezelPadPt,
                                             CGRectGetWidth(containerBounds),
                                             CGRectGetHeight(containerBounds));
    CGRect viewFrame = CGRectMake((CGFloat)tb.x, (CGFloat)tb.y, (CGFloat)tb.w, (CGFloat)tb.h);
    CGAffineTransform toLocal = CGAffineTransformMakeTranslation((CGFloat)(originX - tb.x), (CGFloat)(originY - tb.y));
    CGPathRef localPath = CGPathCreateCopyByTransformingPath(normPath, &toLocal);
    CGPathRelease(normPath);
    if (!localPath) return;

    _lastSignature = sig;
    _tightDigitFrame = CGRectMake((CGFloat)originX, (CGFloat)originY, (CGFloat)digitW, (CGFloat)digitH);

    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    self.frame = viewFrame;

    // Lightweight GPU drop shadow directly from vector CGPath (zero CPU Gaussian blur!)
    [self ensureShadowLayer];
    _shadowLayer.frame = self.bounds;
    _shadowLayer.shadowPath = localPath;

    BOOL showLiveGlass = engineLive && (cfg.colorMode != LC27::ColorRainbow);
    _usingLiveEngine = NO;

    if (showLiveGlass) {
        if (!_engineGlassView) {
            _engineGlassView = LC27CreateEngineGlassView(self.bounds, cfg);
            if (_engineGlassView) {
                [self addSubview:_engineGlassView];
            }
        }
        if (_engineGlassView) {
            _engineGlassView.hidden = NO;
            _engineGlassView.frame = self.bounds;
            LC27ApplyEngineGlassConfig(_engineGlassView, cfg);
            _usingLiveEngine = LC27UpdateEngineGlassPath(_engineGlassView, localPath);
        }
    } else if (_engineGlassView) {
        _engineGlassView.hidden = YES;
    }

    if (cfg.colorMode == LC27::ColorRainbow) {
        [self ensureRainbowLayers];
        _rainbowLayer.hidden = NO;
        _rainbowLayer.frame = self.bounds;
        _rainbowMaskLayer.frame = self.bounds;
        _rainbowMaskLayer.path = localPath;
        if (_fallbackBlurView) _fallbackBlurView.hidden = YES;
        if (_fallbackOutlineLayer) _fallbackOutlineLayer.hidden = YES;
    } else {
        if (_rainbowLayer) _rainbowLayer.hidden = YES;
        if (_usingLiveEngine) {
            if (_fallbackBlurView) _fallbackBlurView.hidden = YES;
            if (_fallbackOutlineLayer) _fallbackOutlineLayer.hidden = YES;
        } else {
            // Fail-closed graceful fallback when LiquidGlassEngine is not yet installed/rebooted
            [self ensureFallbackLayers];
            _fallbackBlurView.hidden = NO;
            _fallbackBlurView.frame = self.bounds;
            _fallbackMaskLayer.frame = self.bounds;
            _fallbackMaskLayer.path = localPath;
            _fallbackOutlineLayer.hidden = NO;
            _fallbackOutlineLayer.frame = self.bounds;
            _fallbackOutlineLayer.path = localPath;
            if (cfg.colorMode == LC27::ColorSolid) {
                _fallbackOutlineLayer.fillColor = [LC27ColorFromRGB(cfg.customRGB) colorWithAlphaComponent:0.72].CGColor;
            } else {
                _fallbackOutlineLayer.fillColor = [UIColor colorWithWhite:1.0 alpha:0.20].CGColor;
            }
        }
    }

    [CATransaction commit];
    CGPathRelease(localPath);
}

- (void)clearPresentation {
    _lastSignature = nil;
    _tightDigitFrame = CGRectZero;
    _usingLiveEngine = NO;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (_engineGlassView) {
        LC27UpdateEngineGlassPath(_engineGlassView, NULL);
        [_engineGlassView removeFromSuperview];
        _engineGlassView = nil;
    }
    if (_fallbackBlurView) {
        [_fallbackBlurView removeFromSuperview];
        _fallbackBlurView = nil;
        _fallbackMaskLayer = nil;
    }
    if (_fallbackOutlineLayer) {
        [_fallbackOutlineLayer removeFromSuperlayer];
        _fallbackOutlineLayer = nil;
    }
    if (_rainbowLayer) {
        [_rainbowLayer removeFromSuperlayer];
        _rainbowLayer = nil;
        _rainbowMaskLayer = nil;
    }
    if (_shadowLayer) {
        [_shadowLayer removeFromSuperlayer];
        _shadowLayer = nil;
    }
    [CATransaction commit];
}

@end
