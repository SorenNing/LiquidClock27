#pragma once
#import <UIKit/UIKit.h>
#import <CoreText/CoreText.h>
#import <CoreGraphics/CoreGraphics.h>
#include "LC27Config.h"

NS_ASSUME_NONNULL_BEGIN

@interface LC27FontCatalog : NSObject
@property (nonatomic, readonly) BOOL loaded;
+ (instancetype)shared;
- (nullable UIFont *)fontForStyle:(LC27::FontStyle)style
                        pointSize:(double)pointSize
                       heightAxis:(double)heightAxis
                        widthAxis:(double)widthAxis
                       weightAxis:(double)weightAxis
                     softnessAxis:(double)softnessAxis;
@end

/// Build a canonical top-left-origin, Y-down CGPath for `text` that fits `availableHeight`
/// using O(1) analytic HGHT estimation + at most 1 refinement pass (zero 7-pass binary search).
/// Returns retained CGPathRef (caller must CGPathRelease) and writes tight bounds.
CGPathRef _Nullable LC27CreateAdaptiveTimePath(NSString *text,
                                               double basePointSize,
                                               double maxWidthPt,
                                               double availableHeightPt,
                                               const LC27::Config &cfg,
                                               CGRect * _Nullable outTightBounds,
                                               double * _Nullable outUsedHeightAxis);

NS_ASSUME_NONNULL_END
