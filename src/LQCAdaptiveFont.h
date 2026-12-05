#pragma once
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreText/CoreText.h>

typedef NS_ENUM(NSInteger, LQCFontStyle) {
    LQCFontStyleSFAdaptive = 0,     // .SFAdaptiveNumeric-Regular (iOS 27 default tall style)
    LQCFontStyleSFAdaptiveSoft = 1, // .SFAdaptiveSoftNumeric-Regular
    LQCFontStyleNewYork = 2,        // .NewYorkNumeric-Light
};

@interface LQCAdaptiveFontStore : NSObject
@property(nonatomic,readonly) BOOL loaded;
+ (instancetype)shared;
- (UIFont *)fontForStyle:(LQCFontStyle)style
               pointSize:(double)pointSize
              heightAxis:(double)heightAxis
               widthAxis:(double)widthAxis
              weightAxis:(double)weightAxis
            softnessAxis:(double)softnessAxis;
- (double)minimumHeightForStyle:(LQCFontStyle)style;
- (double)maximumHeightForStyle:(LQCFontStyle)style;
@end

double LQCCoreNumber(NSString *key, double fallback);
NSString *LQCCoreString(NSString *key, NSString *fallback);

// Resolves full font + tracking + effective height axis after notification/obstacle fitting
UIFont *LQCResolveDisplayFont(
    LQCAdaptiveFontStore *store,
    UIFont *baseNativeFont,
    NSString *text,
    CGRect sourceFrame,
    double containerWidth,
    double obstacleTop,
    double *outFittedHeight,
    double *outTracking,
    double *outNaturalHeight);

CGPathRef LQCConstructGlyphPath(NSString *text, UIFont *font, double tracking, CGRect *outBounds, double *outAdvance);
CGAffineTransform LQCComputeGlyphPlacement(CGRect localBounds, CGRect sourceFrame, CGSize canvasSize, double containerWidth, double available);

UIColor *LQCCoreColorFromHex(NSString *hex, UIColor *fallback);
NSArray<UIColor *> *LQCCoreRainbowColors(void);
void LQCCoreEnsureColorOverlay(UIView *container, CGRect frame,
                               UIView * __strong *overlayView,
                               CAGradientLayer * __strong *gradientLayer,
                               UIView * __strong *maskView,
                               CAShapeLayer * __strong *maskLayer);
void LQCCoreUpdateRainbowGradient(CAGradientLayer *gradientLayer, UIView *overlayView, UIView *maskView, CAShapeLayer *maskLayer, CGRect frame);
void LQCCoreUpdateColorMaskPath(CAShapeLayer *maskLayer, CGPathRef path);
