#pragma once
#import "LQCAdaptiveFont.h"
#import "LQCBackdropView.h"

BOOL LQCHostEnabled(void);
BOOL LQCBackboardSafeMode(void);
NSArray<UIView *> *LQCObstacles(UIView *host);
BOOL LQCObstacleIsControl(UIView *view);
CGRect LQCArtworkRectInView(UIView *container);
void LQCTrackMotion(void);
FOUNDATION_EXPORT char LQCCoreFontKey;

@interface LQCClockState : NSObject
@property(nonatomic) BOOL editorPreview;
@property(nonatomic, copy) NSDictionary<NSString *, id> *editorPreferences;
@property(nonatomic, weak) UIView *editorContainer;
@property(nonatomic) CGRect renderedGlyphBounds;
@property(nonatomic, copy) void (^editorDidRender)(void);

@property(nonatomic, weak) UIView *host;
@property(nonatomic, weak) UILabel *sourceLabel;
@property(nonatomic, weak) UIView *visibleSourceView;
@property(nonatomic, strong) UIFont *previousFont;
@property(nonatomic) CGFloat previousLabelAlpha;
@property(nonatomic) BOOL previousLabelHidden;
@property(nonatomic) CGFloat previousVisibleSourceAlpha;
@property(nonatomic) float previousVisibleSourceLayerOpacity;
@property(nonatomic) BOOL previousVisibleSourceHidden;

@property(nonatomic, strong) LQCBackdropView *glassView;
@property(nonatomic, strong) UIView *glyphMaskView;
@property(nonatomic, strong) CAShapeLayer *glyphMaskLayer;
@property(nonatomic, strong) UIView *colorOverlayView;
@property(nonatomic, strong) CAGradientLayer *colorGradientLayer;
@property(nonatomic, strong) UIView *colorMaskView;
@property(nonatomic, strong) CAShapeLayer *colorMaskLayer;
@property(nonatomic, weak) UIView *renderContainer;

@property(nonatomic) CGRect previousLabelFrame;
@property(nonatomic) CGSize renderCanvasSize;
@property(nonatomic) CGFloat renderedGlyphBottom;
@property(nonatomic) BOOL hasRenderedGlyph;
@property(nonatomic) CGFloat complicationLayoutShift;
@property(nonatomic) CGFloat complicationLastTop;
@property(nonatomic, weak) UIView *complicationRow;
@property(nonatomic) BOOL applying;
@property(nonatomic) BOOL scheduled;
@property(nonatomic) NSUInteger layoutCalls;
@property(nonatomic) NSUInteger appliedChanges;
@property(nonatomic) NSUInteger skippedChanges;
@property(nonatomic, copy) NSString *lastSignature;

- (void)scheduleApply:(NSString *)reason;
- (void)applyReason:(NSString *)reason;
- (BOOL)nativeTimeNeedsHiding;
- (void)reassertNativeTimeHidden;
- (void)restore;
@end

UIView *LQCCoreRenderContainer(UIView *host);
UIView *LQCCoreVisibleSource(UILabel *source);
UILabel *LQCCoreSelectSource(UIView *host);
