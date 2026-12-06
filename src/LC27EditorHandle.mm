#import "LC27EditorHandle.h"
#import "LC27ClockView.h"
#import "LC27Config.h"
#import "LC27LockScreenHook.h"
#import <objc/message.h>
#import <objc/runtime.h>
#include <math.h>
#include <float.h>

static char kLC27EditorSessionKey;
static IMP gOrigEditorLayout = nullptr;
static IMP gOrigEditorAppear = nullptr;
static IMP gOrigEditorDisappear = nullptr;
static IMP gOrigEditorDismiss = nullptr;
static NSHashTable<UIView *> *gManagedHosts = nil;

// Forward declarations (C99 rule)
static UIView *FindEditorTimeHost(UIView *rootView);
static UILabel *FindEditorTimeLabel(UIView *host);
static void AttachEditorSession(UIViewController *vc);
static void TeardownEditorSession(UIViewController *vc, BOOL commit);
static void HookedEditorLayout(id self, SEL cmd);
static void HookedEditorAppear(id self, SEL cmd, BOOL animated);
static void HookedEditorDisappear(id self, SEL cmd, BOOL animated);
static void HookedEditorDismiss(id self, SEL cmd, long long action);

@interface LC27CornerGripView : UIView {
    UIVisualEffectView *_blur;
    CAShapeLayer *_arcMask;
}
@property (nonatomic, strong, readonly) UIPanGestureRecognizer *pan;
@end

@implementation LC27CornerGripView

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:CGRectMake(0, 0, 44.0, 44.0)])) {
        self.backgroundColor = UIColor.clearColor;
        self.opaque = NO;

        UIBlurEffect *eff = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialLight];
        _blur = [[UIVisualEffectView alloc] initWithEffect:eff];
        _blur.frame = self.bounds;
        _blur.userInteractionEnabled = NO;
        [self addSubview:_blur];

        UIBezierPath *arc = [UIBezierPath bezierPath];
        [arc addArcWithCenter:CGPointMake(12.0, 12.0) radius:22.0 startAngle:0.0 endAngle:(CGFloat)M_PI_2 clockwise:YES];
        _arcMask = [CAShapeLayer layer];
        _arcMask.fillColor = UIColor.clearColor.CGColor;
        _arcMask.strokeColor = UIColor.blackColor.CGColor;
        _arcMask.lineWidth = 7.5;
        _arcMask.lineCap = kCALineCapRound;
        _arcMask.path = arc.CGPath;
        _blur.layer.mask = _arcMask;

        _pan = [[UIPanGestureRecognizer alloc] init];
        _pan.delaysTouchesBegan = NO;
        [self addGestureRecognizer:_pan];
    }
    return self;
}

@end

@interface LC27EditorSession : NSObject
@property (nonatomic, weak) UIViewController *vc;
@property (nonatomic, weak) UIView *host;
@property (nonatomic, weak) UILabel *nativeLabel;
@property (nonatomic, strong) LC27ClockView *previewClock;
@property (nonatomic, strong) LC27CornerGripView *grip;
@property (nonatomic) LC27::Config draft;
@property (nonatomic) double dragStartHeight;
@property (nonatomic) double dragStartScale;
@property (nonatomic) double dragStartWidth;
@property (nonatomic) BOOL dirty;
- (void)refreshPreview;
- (void)handlePan:(UIPanGestureRecognizer *)pan;
- (void)cleanupAndCommit:(BOOL)commit;
@end

@implementation LC27EditorSession

- (void)refreshPreview {
    UIView *rootView = self.vc.view;
    UIView *host = self.host;
    if (!rootView || !host || !host.window) return;
    UILabel *lbl = self.nativeLabel ?: FindEditorTimeLabel(host);
    self.nativeLabel = lbl;
    NSString *text = lbl.text.length ? lbl.text : lbl.attributedText.string;
    if (!lbl || !text.length) return;

    if (!self.previewClock) {
        self.previewClock = [[LC27ClockView alloc] initWithFrame:CGRectZero];
        [rootView addSubview:self.previewClock];
    }
    if (!self.grip) {
        self.grip = [[LC27CornerGripView alloc] initWithFrame:CGRectZero];
        [self.grip.pan addTarget:self action:@selector(handlePan:)];
        [rootView addSubview:self.grip];
    }

    CGRect anchor = [host convertRect:host.bounds toView:rootView];
    double basePt = (lbl.font.pointSize > 16.0) ? lbl.font.pointSize : 96.0;
    [self.previewClock renderTimeText:text
                        basePointSize:basePt
                          anchorFrame:anchor
                      containerBounds:rootView.bounds
                      availableHeight:DBL_MAX
                               config:self.draft];
    lbl.alpha = 0.0;

    CGRect digitBox = self.previewClock.tightDigitFrameInSuperview;
    if (!CGRectIsEmpty(digitBox)) {
        CGFloat gx = fmin(CGRectGetMaxX(digitBox) - 18.0, CGRectGetWidth(rootView.bounds) - 48.0);
        CGFloat gy = fmin(CGRectGetMaxY(digitBox) - 18.0, CGRectGetHeight(rootView.bounds) - 64.0);
        self.grip.frame = CGRectMake(fmax(8.0, gx), fmax(40.0, gy), 44.0, 44.0);
        [rootView bringSubviewToFront:self.grip];
    }
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    UIView *rootView = self.vc.view;
    if (!rootView) return;
    if (pan.state == UIGestureRecognizerStateBegan) {
        self.dragStartHeight = self.draft.heightAxis;
        self.dragStartScale  = self.draft.sizeScale;
        self.dragStartWidth  = self.draft.widthAxis;
    } else if (pan.state == UIGestureRecognizerStateChanged || pan.state == UIGestureRecognizerStateEnded) {
        CGPoint tr = [pan translationInView:rootView];
        LC27::DragResult res = LC27::computeDragGeometry(self.dragStartHeight, self.dragStartScale, self.dragStartWidth, tr.x, tr.y);
        LC27::Config updated = self.draft;
        updated.heightAxis = res.heightAxis;
        updated.sizeScale  = res.sizeScale;
        updated.widthAxis  = res.widthAxis;
        self.draft = updated;
        self.dirty = YES;
        [self refreshPreview];
    }
}

- (void)cleanupAndCommit:(BOOL)commit {
    if (commit && self.dirty) {
        LC27CommitEditorGeometry(self.draft.heightAxis, self.draft.sizeScale, self.draft.widthAxis);
        self.dirty = NO;
    }
    if (self.nativeLabel) self.nativeLabel.alpha = 1.0;
    if (self.host) [gManagedHosts removeObject:self.host];
    [self.previewClock clearPresentation];
    [self.previewClock removeFromSuperview];
    [self.grip removeFromSuperview];
    self.previewClock = nil;
    self.grip = nil;
}

@end

static UIView *FindEditorTimeHost(UIView *rootView) {
    if (!rootView) return nil;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:rootView];
    for (NSUInteger visited = 0; stack.count && visited < 160; ++visited) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        if ([NSStringFromClass(v.class) isEqualToString:@"CSProminentTimeView"]) return v;
        for (UIView *sub in v.subviews) [stack addObject:sub];
    }
    return nil;
}

static UILabel *FindEditorTimeLabel(UIView *host) {
    if (!host) return nil;
    SEL sel = sel_registerName("textLabel");
    if ([host respondsToSelector:sel]) {
        id lbl = ((id (*)(id, SEL))objc_msgSend)(host, sel);
        if ([lbl isKindOfClass:UILabel.class]) return (UILabel *)lbl;
    }
    for (UIView *sub in host.subviews) {
        if ([sub isKindOfClass:UILabel.class]) return (UILabel *)sub;
    }
    return nil;
}

static void AttachEditorSession(UIViewController *vc) {
    if (!vc || !vc.view.window) return;
    LC27::Config cfg = LC27CurrentConfig();
    if (!cfg.enabled) return;

    LC27EditorSession *sess = objc_getAssociatedObject(vc, &kLC27EditorSessionKey);
    if (!sess) {
        UIView *host = FindEditorTimeHost(vc.view);
        if (!host) return;
        sess = [LC27EditorSession new];
        sess.vc = vc;
        sess.host = host;
        sess.draft = cfg;
        [gManagedHosts addObject:host];
        objc_setAssociatedObject(vc, &kLC27EditorSessionKey, sess, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [sess refreshPreview];
}

static void TeardownEditorSession(UIViewController *vc, BOOL commit) {
    if (!vc) return;
    LC27EditorSession *sess = objc_getAssociatedObject(vc, &kLC27EditorSessionKey);
    if (!sess) return;
    [sess cleanupAndCommit:commit];
    objc_setAssociatedObject(vc, &kLC27EditorSessionKey, nil, OBJC_ASSOCIATION_ASSIGN);
}

static void HookedEditorLayout(id self, SEL cmd) {
    ((void (*)(id, SEL))gOrigEditorLayout)(self, cmd);
    if ([self isKindOfClass:UIViewController.class] && [NSStringFromClass([self class]) containsString:@"PREditorRootViewController"]) {
        AttachEditorSession((UIViewController *)self);
    }
}

static void HookedEditorAppear(id self, SEL cmd, BOOL animated) {
    ((void (*)(id, SEL, BOOL))gOrigEditorAppear)(self, cmd, animated);
    if ([self isKindOfClass:UIViewController.class] && [NSStringFromClass([self class]) containsString:@"PREditorRootViewController"]) {
        AttachEditorSession((UIViewController *)self);
    }
}

static void HookedEditorDisappear(id self, SEL cmd, BOOL animated) {
    if ([self isKindOfClass:UIViewController.class] && [NSStringFromClass([self class]) containsString:@"PREditorRootViewController"]) {
        TeardownEditorSession((UIViewController *)self, NO);
    }
    ((void (*)(id, SEL, BOOL))gOrigEditorDisappear)(self, cmd, animated);
}

static void HookedEditorDismiss(id self, SEL cmd, long long action) {
    if ([self isKindOfClass:UIViewController.class] && [NSStringFromClass([self class]) containsString:@"PREditorRootViewController"]) {
        // action == 1 corresponds to Done / Accept in PosterKit editor dismissal
        TeardownEditorSession((UIViewController *)self, action == 1);
    }
    ((void (*)(id, SEL, long long))gOrigEditorDismiss)(self, cmd, action);
}

BOOL LC27IsViewManagedByEditor(UIView *view) {
    return view && gManagedHosts && [gManagedHosts containsObject:view];
}

void LC27InstallEditorHandleHooks(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gManagedHosts = [NSHashTable weakObjectsHashTable];
        // Defer hook attachment onto main queue (zero synchronous lock contention during dyld/bundle load)
        dispatch_async(dispatch_get_main_queue(), ^{
            LC27HookMethod("PREditorRootViewController", "viewDidLayoutSubviews", (IMP)&HookedEditorLayout, &gOrigEditorLayout);
            LC27HookMethod("PREditorRootViewController", "viewDidAppear:", (IMP)&HookedEditorAppear, &gOrigEditorAppear);
            LC27HookMethod("PREditorRootViewController", "viewWillDisappear:", (IMP)&HookedEditorDisappear, &gOrigEditorDisappear);
            LC27HookMethod("PREditorRootViewController", "requestDismissalWithAction:", (IMP)&HookedEditorDismiss, &gOrigEditorDismiss);
        });
    });
}
