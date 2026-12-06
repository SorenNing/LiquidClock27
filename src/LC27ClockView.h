#pragma once
#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>
#include "LC27Config.h"

NS_ASSUME_NONNULL_BEGIN

/// Self-contained compact clock digit view sized tightly around the rendered digits (+16pt bezel pad).
/// Delegates all optical refraction, dispersion and rim lighting to standalone LiquidGlassEngine.
@interface LC27ClockView : UIView

@property (nonatomic, readonly) CGRect tightDigitFrameInSuperview;
@property (nonatomic, readonly) BOOL usingLiveGlassEngine;

- (void)renderTimeText:(NSString *)text
         basePointSize:(double)basePointSize
           anchorFrame:(CGRect)anchorFrameInSuperview
      containerBounds:(CGRect)containerBounds
       availableHeight:(double)availableHeight
                config:(const LC27::Config &)cfg;

- (void)clearPresentation;

@end

NS_ASSUME_NONNULL_END
