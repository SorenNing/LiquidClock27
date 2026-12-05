#pragma once
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

#define LQC_MASK_SHARED_PATH "/var/mobile/Library/Accessibility/liquidclock-mask-shared.bin"

BOOL LQCPublishGlyphMask(CGPathRef path, CGSize size, float scale, float bezelPoints);
void LQCClearGlyphMask(CGSize size);
