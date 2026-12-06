#pragma once
#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>
#include "LC27Config.h"

NS_ASSUME_NONNULL_BEGIN

// Dynamic runtime bridge to standalone LiquidGlassEngine (libLiquidGlassEngine.dylib).
// Keeps LiquidClock27 100% decoupled from backboardd and Metal shaders.
BOOL LC27LoadGlassEngineSDK(void);
BOOL LC27IsGlassEngineReady(void);
NSString *LC27GlassEngineStatusDescription(void);

UIView * _Nullable LC27CreateEngineGlassView(CGRect frame, const LC27::Config &cfg);
void LC27ApplyEngineGlassConfig(UIView * _Nullable glassView, const LC27::Config &cfg);
BOOL LC27UpdateEngineGlassPath(UIView * _Nullable glassView, CGPathRef _Nullable path);
void LC27RefreshEngineGlassView(UIView * _Nullable glassView);

NS_ASSUME_NONNULL_END
