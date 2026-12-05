#pragma once
#import <UIKit/UIKit.h>

@interface LQCGlyphEffects : NSObject
- (BOOL)prepareGlyphPath:(CGPathRef)path identity:(NSString *)identity trait:(UITraitCollection *)trait completion:(void (^)(void))completion;
- (void)commitGlyphPath:(CGPathRef)path transform:(CGAffineTransform)transform containerBounds:(CGRect)bounds;
- (void)placeIn:(UIView *)container digitView:(UIView *)digit;
- (void)refreshWithTrait:(UITraitCollection *)trait visible:(BOOL)visible;
- (void)reset;
@end
