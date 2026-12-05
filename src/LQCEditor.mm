#import "LQCEditor.h"
#import "LQCBackdropView.h"
#import "LQCClockState.h"
#import "LQCAdaptiveGeometry.h"
#import "LQCRuntime.h"
#import <objc/message.h>
#import <CoreFoundation/CoreFoundation.h>
#import <QuartzCore/QuartzCore.h>
#include <math.h>
#include <string.h>

@class LQCEditorSession;
@class LQCEditorOverlay;

@interface LQCResizeHandle : UIView {
    UIView *_material;
    UIView *_whiteTint;
    UIView *_highlight;
    CAShapeLayer *_mask;
    UIPanGestureRecognizer *_pan;
    BOOL _highlighted;
}
@property(nonatomic, readonly) UIPanGestureRecognizer *pan;
+ (CGRect)frameForBounds:(CGRect)bounds cornerRadius:(double)radius;
+ (UIBezierPath *)_pathWithOrigin:(CGPoint)origin;
- (instancetype)initWithCornerRadius:(double)radius;
- (void)animateIn;
- (void)setHighlighted:(BOOL)highlighted;
@end

@interface LQCEditorWeakSession : NSObject
@property(nonatomic, weak) LQCEditorSession *session;
@end

@interface LQCEditorTick : NSObject
@property(nonatomic, weak) LQCEditorSession *session;
- (void)tick:(CADisplayLink *)link;
@end

@interface LQCEditorOverlay : UIView
@property(nonatomic, weak) UIView *handle;
@end

@interface LQCEditorSession : NSObject
@property(nonatomic, weak) UIViewController *root;
@property(nonatomic, weak) id editor;
@property(nonatomic, weak) id look;
@property(nonatomic, weak) UIView *timeContainer;
@property(nonatomic, weak) UIView *timeControllerView;
@property(nonatomic, weak) UIView *host;
@property(nonatomic, strong) LQCClockState *state;
@property(nonatomic, strong) LQCResizeHandle *handle;
@property(nonatomic, strong) UIPanGestureRecognizer *pan;
@property(nonatomic, strong) LQCEditorOverlay *overlay;
@property(nonatomic, strong) CADisplayLink *link;
@property(nonatomic, strong) LQCEditorTick *ticker;
@property(nonatomic, copy) NSDictionary *originalGeometry;
@property(nonatomic, copy) NSDictionary *draft;
@property(nonatomic, copy) NSDictionary *beganDraft;
@property(nonatomic) CGRect beganBounds;
@property(nonatomic) CGRect lastHostFrame;
@property(nonatomic) CGPoint pendingTranslation;
@property(nonatomic) BOOL pending, dirty, dragging, suspended, ended, refreshing;
@property(nonatomic) BOOL requestInFlight, commitAttempted;
@property(nonatomic, strong) NSMutableSet<NSString *> *diagnostics;

- (BOOL)startWithRoot:(UIViewController *)root editor:(id)editor look:(id)look
        timeContainer:(UIView *)container timeView:(UIView *)timeView host:(UIView *)host;
- (void)refresh;
- (void)setPreviewSuspended:(BOOL)suspended;
- (void)didRender;
- (void)resizePan:(UIPanGestureRecognizer *)pan;
- (void)tick:(CADisplayLink *)link;
- (void)consumePendingTranslation;
- (void)finish:(NSString *)reason blockRoot:(BOOL)blockRoot;
- (void)commitObservedAcceptance;
@end

struct LQCRequestContext {
    __unsafe_unretained LQCEditorSession *session;
    LQCRequestContext *previous;
    unsigned int actions;
    bool accepted, invalid;
};

static constexpr double LQCHandleCornerRadius = 22.0;
static constexpr double LQCHandleInset = 13.333333333333334;
static constexpr double LQCHandleOutset = 6.666666666666667;
static constexpr double LQCHandleOriginOffset = 12.333333333333334;
static constexpr double LQCHandleHitSize = 44.0;

static char LQCRootSessionKey, LQCHostStateKey, LQCHostSessionKey;
static char LQCBlockedRootKey, LQCQueuedRootKey, LQCGateGenerationKey;
static NSUInteger LQCLogCount = 0, LQCGateGeneration = 1, LQCRetryCount = 0;
static BOOL LQCInstallQueued = NO, LQCAcceptanceReady = NO;
static bool LQCBundleQueued = false;
static NSMutableSet<NSString *> *LQCLogKeys = nil, *LQCHookedSet = nil, *LQCFailedSet = nil;
static NSHashTable<UIViewController *> *LQCRoots = nil;
static NSHashTable<LQCEditorSession *> *LQCSessions = nil;
static thread_local LQCRequestContext *LQCRequest = nullptr;
static IMP LQCOriginalRequest = nullptr, LQCOriginalActionInit = nullptr;

typedef id (*LQCActionInitFn)(id __attribute__((ns_consumed)), SEL, bool, id) __attribute__((ns_returns_retained));

// Forward declarations (C99 rule: declare every static function before first use)
static void LQCELogOnce(LQCEditorSession *, NSString *, NSString *);
static const char *LQCEUnqualifiedType(const char *);
static BOOL LQCEEqualType(const char *, const char *);
static BOOL LQCEMatches(Method, const char *);
static BOOL LQCEHas(id, const char *, const char *, BOOL);
static id LQCEObject(id, const char *);
static BOOL LQCEBool(id, const char *, BOOL);
static BOOL LQCEOwnMethod(Class, SEL);
static BOOL LQCEHook(Class, const char *, const char *, IMP, IMP *);
static BOOL LQCERectValid(CGRect);
static NSDictionary *LQCEInitialDraft(void);
static LQCAdaptiveGeometry::EditorDragResult LQCEDragDimensions(NSDictionary *, CGRect, CGPoint);
static UIViewController *LQCERootForView(UIView *);
static BOOL LQCERootABI(UIViewController *);
static BOOL LQCEEditorABI(id);
static BOOL LQCEditorScope(UIViewController *, id *, id *, UIView **, UIView **);
static BOOL LQCEHasModal(UIViewController *, id);
static UIView *LQCEUniqueHost(UIView *, UIView *);
static void LQCEQueueRoot(UIViewController *);
static void LQCEUpdateRoot(UIViewController *);
static LQCEditorSession *LQCESessionForEditor(id);
static void LQCERequestDismissal(id, SEL, long long);
static id LQCEActionInit(id __attribute__((ns_consumed)), SEL, bool, id) __attribute__((ns_returns_retained));
static BOOL LQCEInstallVoidHook(Class, const char *, NSInteger);
static BOOL LQCEInstallBoolHook(Class, const char *, NSInteger);
static BOOL LQCEInstallObjectHook(Class, const char *, NSInteger);
static BOOL LQCEInstallMoveHook(Class);
static void LQCEInstallAvailable(void);
static void LQCEScheduleInstall(void);
static void LQCERefreshKnownRoots(void);
static void LQCEBootstrap(void);

@implementation LQCEditorWeakSession
@end

@implementation LQCEditorTick
- (void)tick:(CADisplayLink *)link { [self.session tick:link]; }
@end

@implementation LQCEditorOverlay
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *handle = self.handle;
    if (self.hidden || self.alpha < 0.01 || !self.userInteractionEnabled ||
        !handle || handle.hidden || handle.alpha < 0.01 || handle.superview != self) {
        return nil;
    }
    CGPoint local = [self convertPoint:point toView:handle];
    if (!CGRectContainsPoint(CGRectInset(handle.bounds, -16.0, -16.0), local)) return nil;
    return [handle hitTest:local withEvent:event];
}
@end

@implementation LQCResizeHandle

- (UIPanGestureRecognizer *)pan { return _pan; }

+ (CGRect)frameForBounds:(CGRect)bounds cornerRadius:(double)radius {
    CGFloat side = (CGFloat)(radius + LQCHandleInset);
    return CGRectMake(CGRectGetMaxX(bounds) + (CGFloat)LQCHandleOutset - side,
                      CGRectGetMaxY(bounds) + (CGFloat)LQCHandleOutset - side,
                      side, side);
}

+ (UIBezierPath *)_pathWithOrigin:(CGPoint)origin {
    UIBezierPath *path = [UIBezierPath bezierPath];
    CGFloat ox = origin.x, oy = origin.y;
    [path moveToPoint:CGPointMake(ox + 11.5, oy)];
    [path addArcWithCenter:CGPointMake(ox, oy) radius:11.5 startAngle:0.0 endAngle:(CGFloat)M_PI_2 clockwise:YES];
    [path addArcWithCenter:CGPointMake(ox, oy + 18.0) radius:6.5 startAngle:(CGFloat)(-M_PI_2) endAngle:(CGFloat)M_PI_2 clockwise:NO];
    [path addArcWithCenter:CGPointMake(ox, oy) radius:24.5 startAngle:(CGFloat)M_PI_2 endAngle:0.0 clockwise:NO];
    [path addArcWithCenter:CGPointMake(ox + 18.0, oy) radius:6.5 startAngle:0.0 endAngle:(CGFloat)(-M_PI) clockwise:NO];
    [path closePath];
    return path;
}

- (instancetype)initWithCornerRadius:(double)radius {
    CGFloat side = (CGFloat)(radius + LQCHandleInset);
    if (!(self = [super initWithFrame:CGRectMake(0.0, 0.0, side, side)])) return nil;
    self.backgroundColor = UIColor.clearColor;
    self.opaque = NO;
    self.clipsToBounds = NO;

    @try {
        Class materialClass = NSClassFromString(@"MTMaterialView");
        NSBundle *bundle = [NSBundle bundleWithIdentifier:@"com.apple.SpringBoardHome"] ?:
            [NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/SpringBoardHome.framework"];
        if (materialClass && [materialClass isSubclassOfClass:UIView.class] && bundle &&
            LQCEHas((id)materialClass, "materialViewWithRecipeNamed:inBundle:options:initialWeighting:scaleAdjustment:", "@@:@@Qd@?", YES)) {
            id created = ((id (*)(id, SEL, id, id, unsigned long long, double, id))objc_msgSend)(
                (id)materialClass,
                sel_registerName("materialViewWithRecipeNamed:inBundle:options:initialWeighting:scaleAdjustment:"),
                @"folderLight", bundle, 0ULL, 1.0, nil);
            if ([created isKindOfClass:UIView.class]) {
                _material = created;
                if (LQCEHas(_material, "setGroupNameBase:", "v@:@", NO)) {
                    ((void (*)(id, SEL, id))objc_msgSend)(_material, sel_registerName("setGroupNameBase:"), @"SBIconCloseBox");
                }
            }
        }
    } @catch (__unused NSException *e) {
        _material = nil;
    }

    if (!_material) {
        _material = [[UIVisualEffectView alloc] initWithEffect:
            [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialLight]];
    }
    _material.frame = self.bounds;
    _material.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _material.userInteractionEnabled = NO;
    [self addSubview:_material];

    _whiteTint = [[UIView alloc] initWithFrame:self.bounds];
    _whiteTint.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _whiteTint.backgroundColor = UIColor.whiteColor;
    _whiteTint.alpha = 0.42;
    _whiteTint.userInteractionEnabled = NO;
    [self addSubview:_whiteTint];

    _highlight = [[UIView alloc] initWithFrame:self.bounds];
    _highlight.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _highlight.backgroundColor = UIColor.blackColor;
    _highlight.alpha = 0.0;
    _highlight.userInteractionEnabled = NO;
    Class filterClass = NSClassFromString(@"CAFilter");
    if (filterClass && LQCEHas((id)filterClass, "filterWithType:", "@@:@", YES)) {
        @try {
            id atop = ((id (*)(id, SEL, id))objc_msgSend)((id)filterClass, sel_registerName("filterWithType:"), @"sourceAtop");
            if (atop) _highlight.layer.compositingFilter = atop;
        } @catch (__unused NSException *e) {}
    }
    [self addSubview:_highlight];

    CGFloat origin = (CGFloat)(radius - LQCHandleOriginOffset);
    _mask = [CAShapeLayer layer];
    _mask.fillColor = UIColor.blackColor.CGColor;
    _mask.path = [LQCResizeHandle _pathWithOrigin:CGPointMake(origin, origin)].CGPath;
    self.layer.mask = _mask;

    if (filterClass && LQCEHas((id)filterClass, "filterWithType:", "@@:@", YES)) {
        @try {
            id brightness = ((id (*)(id, SEL, id))objc_msgSend)((id)filterClass, sel_registerName("filterWithType:"), @"colorBrightness");
            id saturation = ((id (*)(id, SEL, id))objc_msgSend)((id)filterClass, sel_registerName("filterWithType:"), @"colorSaturate");
            if (brightness && saturation) {
                [brightness setValue:@"highlightBrightness" forKey:@"name"];
                [brightness setValue:@0.0 forKey:@"inputAmount"];
                [saturation setValue:@"highlightSaturation" forKey:@"name"];
                [saturation setValue:@1.0 forKey:@"inputAmount"];
                self.layer.filters = @[brightness, saturation];
            }
        } @catch (__unused NSException *e) {}
    }

    _pan = [[UIPanGestureRecognizer alloc] init];
    _pan.delaysTouchesBegan = NO;
    if (LQCEHas(_pan, "_setHysteresis:", "v@:d", NO)) {
        ((void (*)(id, SEL, double))objc_msgSend)(_pan, sel_registerName("_setHysteresis:"), 0.0);
    }
    [self addGestureRecognizer:_pan];
    return self;
}

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    (void)event;
    CGRect hit = CGRectMake(CGRectGetMaxX(self.bounds) - (CGFloat)LQCHandleOutset - 22.0,
                            CGRectGetMaxY(self.bounds) - (CGFloat)LQCHandleOutset - 22.0,
                            (CGFloat)LQCHandleHitSize, (CGFloat)LQCHandleHitSize);
    return CGRectContainsPoint(hit, point);
}

- (void)animateIn {
    CASpringAnimation *scale = [CASpringAnimation animationWithKeyPath:@"transform.scale"];
    scale.mass = 1.0;
    scale.stiffness = 168.211;
    scale.damping = 22.0484;
    scale.initialVelocity = 0.0;
    scale.fromValue = @0.2;
    scale.toValue = @1.0;
    scale.duration = scale.settlingDuration;
    [self.layer addAnimation:scale forKey:@"lqcHandleIn"];
}

- (void)setHighlighted:(BOOL)highlighted {
    if (_highlighted == highlighted) return;
    _highlighted = highlighted;
    void (^apply)(void) = ^{
        self->_highlight.alpha = highlighted ? 0.16 : 0.0;
        @try {
            if (self.layer.filters.count >= 2) {
                [self.layer setValue:@(highlighted ? 0.12 : 0.0) forKeyPath:@"filters.highlightBrightness.inputAmount"];
                [self.layer setValue:@(highlighted ? 1.2 : 1.0) forKeyPath:@"filters.highlightSaturation.inputAmount"];
            }
        } @catch (__unused NSException *e) {}
    };
    if (highlighted) [UIView performWithoutAnimation:apply];
    else [UIView animateWithDuration:0.18 animations:apply];
}

@end

static void LQCELogOnce(LQCEditorSession *session, NSString *key, NSString *message) {
    if (!NSThread.isMainThread || LQCLogCount >= 128) return;
    NSMutableSet *seen = session ? session.diagnostics : LQCLogKeys;
    if (!seen || [seen containsObject:key]) return;
    [seen addObject:key];
    ++LQCLogCount;
    LQCLog(@"Editor: %@", message);
}

static const char *LQCEUnqualifiedType(const char *type) {
    if (!type) return "";
    while (*type && strchr("rnNoORV", *type)) ++type;
    return type;
}

static BOOL LQCEEqualType(const char *a, const char *b) {
    a = LQCEUnqualifiedType(a);
    b = LQCEUnqualifiedType(b);
    if ((*a == 'B' || *a == 'c') && (*b == 'B' || *b == 'c')) return YES;
    if (*a == '@' && *b == '@') return (a[1] == '?') == (b[1] == '?');
    return strcmp(a, b) == 0;
}

static BOOL LQCEMatches(Method method, const char *expected) {
    if (!method || !expected) return NO;
    @try {
        NSMethodSignature *a = [NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
        NSMethodSignature *b = [NSMethodSignature signatureWithObjCTypes:expected];
        if (!a || !b || a.numberOfArguments != b.numberOfArguments ||
            !LQCEEqualType(a.methodReturnType, b.methodReturnType)) return NO;
        for (NSUInteger i = 0; i < a.numberOfArguments; ++i) {
            if (!LQCEEqualType([a getArgumentTypeAtIndex:i], [b getArgumentTypeAtIndex:i])) return NO;
        }
        return YES;
    } @catch (__unused NSException *e) {
        return NO;
    }
}

static BOOL LQCEHas(id object, const char *name, const char *type, BOOL classMethod) {
    if (!object) return NO;
    Class cls = classMethod ? (Class)object : object_getClass(object);
    Method method = classMethod
        ? class_getClassMethod(cls, sel_registerName(name))
        : class_getInstanceMethod(cls, sel_registerName(name));
    return LQCEMatches(method, type);
}

static id LQCEObject(id object, const char *selector) {
    if (!LQCEHas(object, selector, "@@:", NO)) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, sel_registerName(selector));
}

static BOOL LQCEBool(id object, const char *selector, BOOL fallback) {
    Method method = object ? class_getInstanceMethod(object_getClass(object), sel_registerName(selector)) : nullptr;
    if (!LQCEMatches(method, "B@:")) return fallback;
    NSMethodSignature *sig = [NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
    if (*LQCEUnqualifiedType(sig.methodReturnType) == 'c') {
        return ((signed char (*)(id, SEL))objc_msgSend)(object, sel_registerName(selector)) != 0;
    }
    return ((bool (*)(id, SEL))objc_msgSend)(object, sel_registerName(selector));
}

static BOOL LQCEOwnMethod(Class cls, SEL selector) {
    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    BOOL found = NO;
    for (unsigned int i = 0; i < count; ++i) {
        if (method_getName(methods[i]) == selector) { found = YES; break; }
    }
    free(methods);
    return found;
}

static BOOL LQCEHook(Class cls, const char *name, const char *type, IMP replacement, IMP *previous) {
    if (!cls) return NO;
    NSString *key = [NSString stringWithFormat:@"%s/%s", class_getName(cls), name];
    if ([LQCHookedSet containsObject:key]) return YES;
    if ([LQCFailedSet containsObject:key]) return NO;
    Method method = class_getInstanceMethod(cls, sel_registerName(name));
    if (!LQCEMatches(method, type)) {
        [LQCFailedSet addObject:key];
        LQCELogOnce(nil, key, @"runtime method ABI rejected; keeping native editor");
        return NO;
    }
    BOOL result = LQCHookInstance(class_getName(cls), name, replacement, previous, method_getTypeEncoding(method));
    [(result ? LQCHookedSet : LQCFailedSet) addObject:key];
    return result;
}

static BOOL LQCERectValid(CGRect r) {
    return !CGRectIsNull(r) && !CGRectIsInfinite(r) &&
           isfinite(r.origin.x) && isfinite(r.origin.y) &&
           isfinite(r.size.width) && isfinite(r.size.height) &&
           r.size.width > 1.0 && r.size.height > 1.0;
}

static NSDictionary *LQCEInitialDraft(void) {
    return LQCStoredGeometrySnapshot();
}

static LQCAdaptiveGeometry::EditorDragResult LQCEDragDimensions(NSDictionary *draft, CGRect bounds, CGPoint translation) {
    LQCAdaptiveGeometry::EditorDragResult invalid;
    if (!LQCERectValid(bounds) || !draft) return invalid;
    return LQCAdaptiveGeometry::dragHeightFromDelta(
        [draft[@"LQC.VariableFont.Height"] doubleValue],
        [draft[@"LQC.VariableFont.SizeScale"] doubleValue],
        [draft[@"LQC.VariableFont.Width"] doubleValue],
        bounds.size.height,
        translation.y);
}

static UIViewController *LQCERootForView(UIView *view) {
    Class rootClass = NSClassFromString(@"PREditorRootViewController");
    if (!rootClass || !view) return nil;
    UIView *current = view;
    for (NSUInteger i = 0; current && i < 96; ++i, current = current.superview) {
        UIResponder *responder = current.nextResponder;
        if ([responder isKindOfClass:rootClass]) {
            UIViewController *root = (UIViewController *)responder;
            if (root.isViewLoaded && root.view == current) return root;
        }
    }
    return nil;
}

BOOL LQCEditorContainsView(UIView *view) {
    if (!NSThread.isMainThread) return NO;
    return LQCERootForView(view) != nil;
}

LQCClockState *LQCEditorStateForHost(UIView *host) {
    if (!NSThread.isMainThread || !host) return nil;
    LQCEditorWeakSession *box = objc_getAssociatedObject(host, &LQCHostSessionKey);
    LQCEditorSession *session = box.session;
    if (!session || session.ended || session.suspended || session.host != host ||
        !session.root.viewIfLoaded.window || !session.state.editorPreview) {
        return nil;
    }
    return objc_getAssociatedObject(host, &LQCHostStateKey) == session.state ? session.state : nil;
}

static BOOL LQCERootABI(UIViewController *root) {
    const char *objects[] = {"editor", "currentLook", "timeContainerView", "titleReticleView", "acceptButton", "cancelButton"};
    for (const char *name : objects) if (!LQCEHas(root, name, "@@:", NO)) return NO;
    return LQCEHas(root, "timeViewControllerForLook:", "@@:@", NO) &&
           LQCEHas(root, "usesEditingLayout", "B@:", NO) &&
           LQCEHas(root, "isDisconnected", "B@:", NO);
}

static BOOL LQCEEditorABI(id editor) {
    return LQCEHas(editor, "rootViewController", "@@:", NO) &&
           LQCEHas(editor, "fontAndColorPickerViewController", "@@:", NO) &&
           LQCEHas(editor, "isPresentingModalViewController", "B@:", NO) &&
           LQCEHas(editor, "isCoveredByHostModalPresentation", "B@:", NO);
}

static BOOL LQCEditorScope(UIViewController *root, id *editorOut, id *lookOut,
                           UIView **containerOut, UIView **timeViewOut) {
    if (!root.isViewLoaded || !root.view.window || !LQCERootABI(root) ||
        !LQCEBool(root, "usesEditingLayout", NO) || LQCEBool(root, "isDisconnected", YES)) {
        return NO;
    }
    id editor = LQCEObject(root, "editor");
    id look = LQCEObject(root, "currentLook");
    if (!editor || !look || ![editor isKindOfClass:NSClassFromString(@"PREditor")] ||
        !LQCEEditorABI(editor) || LQCEObject(editor, "rootViewController") != root) {
        return NO;
    }
    id container = LQCEObject(root, "timeContainerView");
    if (![container isKindOfClass:UIView.class] || ![container isDescendantOfView:root.view] ||
        [container window] != root.view.window) {
        return NO;
    }
    for (const char *name : {"titleReticleView", "acceptButton", "cancelButton"}) {
        id witness = LQCEObject(root, name);
        if (![witness isKindOfClass:UIView.class] || ![witness isDescendantOfView:root.view]) return NO;
    }
    id controller = ((id (*)(id, SEL, id))objc_msgSend)(root, sel_registerName("timeViewControllerForLook:"), look);
    if (![controller isKindOfClass:UIViewController.class] || ![(UIViewController *)controller isViewLoaded]) return NO;
    UIView *timeView = [(UIViewController *)controller viewIfLoaded];
    if (!timeView || ![timeView isDescendantOfView:root.view] || timeView.window != root.view.window) return NO;
    if (editorOut) *editorOut = editor;
    if (lookOut) *lookOut = look;
    if (containerOut) *containerOut = container;
    if (timeViewOut) *timeViewOut = timeView;
    return YES;
}

static BOOL LQCEHasModal(UIViewController *root, id editor) {
    if (LQCEBool(editor, "isPresentingModalViewController", YES) ||
        LQCEBool(editor, "isCoveredByHostModalPresentation", YES)) return YES;
    UIViewController *controller = root;
    for (NSUInteger i = 0; controller && i < 24; ++i, controller = controller.parentViewController) {
        if (controller.presentedViewController) return YES;
    }
    id picker = LQCEObject(editor, "fontAndColorPickerViewController");
    if ([picker isKindOfClass:UIViewController.class]) {
        UIViewController *vc = (UIViewController *)picker;
        if (vc.presentingViewController || vc.viewIfLoaded.window) return YES;
    }
    return NO;
}

static UIView *LQCEUniqueHost(UIView *timeView, UIView *container) {
    Class cls = NSClassFromString(@"CSProminentTimeView");
    if (!cls) return nil;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:timeView];
    UIView *found = nil;
    NSUInteger visited = 0;
    while (stack.count && visited++ < 384) {
        UIView *view = stack.lastObject;
        [stack removeLastObject];
        if ([view isKindOfClass:cls] && [view isDescendantOfView:container]) {
            if (found) return nil;
            found = view;
        }
        [stack addObjectsFromArray:view.subviews];
    }
    return stack.count ? nil : found;
}

@implementation LQCEditorSession

- (BOOL)startWithRoot:(UIViewController *)root editor:(id)editor look:(id)look
        timeContainer:(UIView *)container timeView:(UIView *)timeView host:(UIView *)host {
    self.diagnostics = [NSMutableSet set];
    self.root = root;
    self.editor = editor;
    self.look = look;
    self.timeContainer = container;
    self.timeControllerView = timeView;
    self.host = host;

    LQCResizeHandle *handle = [[LQCResizeHandle alloc] initWithCornerRadius:LQCHandleCornerRadius];
    if (!handle || !handle.pan || handle.pan.view != handle || !host.window || LQCERootForView(host) != root) {
        return NO;
    }
    self.handle = handle;
    self.pan = handle.pan;
    self.originalGeometry = LQCStoredGeometrySnapshot();
    self.draft = LQCEInitialDraft();

    self.overlay = [[LQCEditorOverlay alloc] initWithFrame:root.view.bounds];
    self.overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.overlay.backgroundColor = UIColor.clearColor;
    self.overlay.opaque = NO;
    self.overlay.clipsToBounds = NO;
    self.overlay.hidden = YES;
    self.overlay.handle = self.handle;
    [self.overlay addSubview:self.handle];
    [root.view addSubview:self.overlay];
    [self.pan addTarget:self action:@selector(resizePan:)];

    self.state = [LQCClockState new];
    self.state.editorPreview = YES;
    self.state.editorPreferences = self.draft;
    self.state.editorContainer = root.view;
    self.state.host = host;
    __weak LQCEditorSession *weakSelf = self;
    self.state.editorDidRender = ^{ [weakSelf didRender]; };

    LQCEditorWeakSession *box = [LQCEditorWeakSession new];
    box.session = self;
    objc_setAssociatedObject(host, &LQCHostSessionKey, box, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(host, &LQCHostStateKey, self.state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    self.ticker = [LQCEditorTick new];
    self.ticker.session = self;
    self.link = [CADisplayLink displayLinkWithTarget:self.ticker selector:@selector(tick:)];
    self.link.preferredFramesPerSecond = 60;
    [self.link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    [LQCSessions addObject:self];
    self.dirty = YES;
    return YES;
}

- (void)refresh {
    if (self.ended || self.refreshing) return;
    self.refreshing = YES;
    @try {
        UIViewController *root = self.root;
        if (!root.isViewLoaded || !root.view.window || !LQCEnabled(@"LQC.Enabled")) {
            [self finish:@"disabled or window unavailable" blockRoot:NO];
            return;
        }
        id editor = nil, look = nil;
        UIView *container = nil, *timeView = nil;
        if (!LQCEditorScope(root, &editor, &look, &container, &timeView) ||
            editor != self.editor || container != self.timeContainer) {
            [self finish:@"editor scope changed" blockRoot:NO];
            return;
        }
        if (look != self.look || timeView != self.timeControllerView) {
            [self finish:@"look changed" blockRoot:NO];
            return;
        }
        if (LQCEHasModal(root, editor)) {
            [self setPreviewSuspended:YES];
            return;
        }
        UIView *host = self.host;
        if (!host || !host.window || host.superview == nil || ![host isDescendantOfView:container]) {
            UIView *newHost = LQCEUniqueHost(timeView, container);
            if (!newHost) {
                [self finish:@"time host lost" blockRoot:NO];
                return;
            }
            self.host = newHost;
            self.state.host = newHost;
            LQCEditorWeakSession *box = [LQCEditorWeakSession new];
            box.session = self;
            objc_setAssociatedObject(newHost, &LQCHostSessionKey, box, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(newHost, &LQCHostStateKey, self.state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        [self setPreviewSuspended:NO];
        if (!self.dragging) {
            NSDictionary *stored = LQCStoredGeometrySnapshot();
            if (![stored isEqualToDictionary:self.originalGeometry]) {
                self.originalGeometry = stored;
                self.draft = stored;
                self.state.editorPreferences = self.draft;
            }
        }
        self.dirty = YES;
    } @finally {
        self.refreshing = NO;
    }
}

- (void)setPreviewSuspended:(BOOL)suspended {
    if (self.suspended == suspended) return;
    self.suspended = suspended;
    if (suspended) {
        self.dragging = NO;
        self.pending = NO;
        self.overlay.hidden = YES;
        [self.handle setHighlighted:NO];
        [self.state restore];
    } else {
        self.state.host = self.host;
        self.state.editorContainer = self.root.view;
        self.dirty = YES;
    }
}

- (void)didRender {
    if (self.ended || self.suspended || !self.overlay || !self.handle) return;
    CGRect glyphFrame = self.state.renderedGlyphBounds;
    if (!LQCERectValid(glyphFrame)) {
        UIView *container = self.timeContainer;
        if (container && container.window == self.root.view.window) {
            glyphFrame = [container convertRect:container.bounds toView:self.root.view];
        }
    }
    if (!LQCERectValid(glyphFrame)) return;

    CGRect box = [LQCResizeHandle frameForBounds:glyphFrame cornerRadius:LQCHandleCornerRadius];
    CGRect safe = CGRectInset(self.root.view.bounds, 16.0, 48.0);
    if (!CGRectIsEmpty(safe)) {
        box.origin.x = fmin(fmax(box.origin.x, CGRectGetMinX(safe)), CGRectGetMaxX(safe) - box.size.width);
        box.origin.y = fmin(fmax(box.origin.y, CGRectGetMinY(safe)), CGRectGetMaxY(safe) - box.size.height);
    }
    BOOL wasHidden = self.overlay.hidden;
    self.overlay.frame = self.root.view.bounds;
    self.handle.frame = box;
    [self.root.view bringSubviewToFront:self.overlay];
    self.overlay.hidden = NO;
    if (wasHidden) [self.handle animateIn];
    [self.state reassertNativeTimeHidden];
}

- (void)resizePan:(UIPanGestureRecognizer *)pan {
    if (self.ended || self.suspended) return;
    UIGestureRecognizerState st = pan.state;
    if (st == UIGestureRecognizerStateBegan) {
        self.dragging = YES;
        self.beganDraft = [self.draft copy];
        self.beganBounds = LQCERectValid(self.state.renderedGlyphBounds)
            ? self.state.renderedGlyphBounds
            : [self.host convertRect:self.host.bounds toView:self.root.view];
        self.pendingTranslation = CGPointZero;
        self.pending = NO;
        [self.handle setHighlighted:YES];
    } else if (st == UIGestureRecognizerStateChanged) {
        self.pendingTranslation = [pan translationInView:self.root.view];
        self.pending = YES;
    } else if (st == UIGestureRecognizerStateEnded || st == UIGestureRecognizerStateCancelled || st == UIGestureRecognizerStateFailed) {
        if (st == UIGestureRecognizerStateEnded) {
            self.pendingTranslation = [pan translationInView:self.root.view];
            self.pending = YES;
            [self consumePendingTranslation];
        } else if (self.beganDraft) {
            self.draft = [self.beganDraft copy];
            self.state.editorPreferences = self.draft;
            self.dirty = YES;
        }
        self.dragging = NO;
        self.pending = NO;
        [self.handle setHighlighted:NO];
    }
}

- (void)consumePendingTranslation {
    if (!self.pending || !self.beganDraft) return;
    self.pending = NO;
    auto res = LQCEDragDimensions(self.beganDraft, self.beganBounds, self.pendingTranslation);
    if (!res.valid) return;
    self.draft = @{
        @"LQC.VariableFont.Height": @(res.heightAxis),
        @"LQC.VariableFont.SizeScale": @(res.sizeScale),
        @"LQC.VariableFont.Width": @(res.widthAxis),
    };
    self.state.editorPreferences = self.draft;
    self.dirty = YES;
}

- (void)tick:(CADisplayLink *)link {
    (void)link;
    if (self.ended || self.suspended) return;
    if (self.pending) [self consumePendingTranslation];
    CGRect hf = self.host ? self.host.frame : CGRectZero;
    if (!CGRectEqualToRect(hf, self.lastHostFrame)) {
        self.lastHostFrame = hf;
        self.dirty = YES;
    }
    if (self.dirty && !self.state.applying) {
        self.dirty = NO;
        [self.state applyReason:self.dragging ? @"editor-drag" : @"editor-tick"];
    }
}

- (void)finish:(NSString *)reason blockRoot:(BOOL)blockRoot {
    if (self.ended) return;
    self.ended = YES;
    [self.link invalidate];
    self.link = nil;
    [self.pan removeTarget:self action:@selector(resizePan:)];
    self.state.editorDidRender = nil;
    [self.state restore];
    self.state = nil;
    [self.overlay removeFromSuperview];
    self.overlay = nil;
    UIView *host = self.host;
    if (host) {
        objc_setAssociatedObject(host, &LQCHostSessionKey, nil, OBJC_ASSOCIATION_ASSIGN);
        objc_setAssociatedObject(host, &LQCHostStateKey, nil, OBJC_ASSOCIATION_ASSIGN);
    }
    UIViewController *root = self.root;
    if (root) {
        if (blockRoot) objc_setAssociatedObject(root, &LQCBlockedRootKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (objc_getAssociatedObject(root, &LQCRootSessionKey) == self) {
            objc_setAssociatedObject(root, &LQCRootSessionKey, nil, OBJC_ASSOCIATION_ASSIGN);
        }
    }
    [LQCSessions removeObject:self];
    LQCELogOnce(self, @"finished", reason);
}

- (void)commitObservedAcceptance {
    if (self.ended || self.commitAttempted) return;
    self.commitAttempted = YES;
    [self consumePendingTranslation];
    id editor = nil, look = nil;
    UIView *container = nil, *timeView = nil;
    if (!LQCEditorScope(self.root, &editor, &look, &container, &timeView) ||
        editor != self.editor || look != self.look ||
        container != self.timeContainer || timeView != self.timeControllerView) {
        [self finish:@"acceptance scope mismatch; draft discarded" blockRoot:YES];
        return;
    }
    double h = [self.draft[@"LQC.VariableFont.Height"] doubleValue];
    double s = [self.draft[@"LQC.VariableFont.SizeScale"] doubleValue];
    double w = [self.draft[@"LQC.VariableFont.Width"] doubleValue];
    [self finish:@"editor geometry accepted" blockRoot:YES];
    LQCCommitEditorGeometry(h, s, w);
}

- (void)dealloc {
    [_link invalidate];
    [_pan removeTarget:self action:@selector(resizePan:)];
    _state.editorDidRender = nil;
    [_state restore];
    [_overlay removeFromSuperview];
}

@end

static void LQCEQueueRoot(UIViewController *root) {
    if (!root || objc_getAssociatedObject(root, &LQCQueuedRootKey)) return;
    [LQCRoots addObject:root];
    objc_setAssociatedObject(root, &LQCQueuedRootKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIViewController *weakRoot = root;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *live = weakRoot;
        if (!live) return;
        objc_setAssociatedObject(live, &LQCQueuedRootKey, nil, OBJC_ASSOCIATION_ASSIGN);
        @try { LQCEUpdateRoot(live); }
        @catch (__unused NSException *e) {
            LQCEditorSession *session = objc_getAssociatedObject(live, &LQCRootSessionKey);
            [session finish:@"editor inspection exception" blockRoot:YES];
        }
    });
}

static void LQCEUpdateRoot(UIViewController *root) {
    if (!NSThread.isMainThread || !root) return;
    LQCEditorSession *session = objc_getAssociatedObject(root, &LQCRootSessionKey);
    if (session) { [session refresh]; return; }
    if (!LQCAcceptanceReady || objc_getAssociatedObject(root, &LQCBlockedRootKey) || !LQCEnabled(@"LQC.Enabled")) return;
    id editor = nil, look = nil;
    UIView *container = nil, *timeView = nil;
    if (!LQCEditorScope(root, &editor, &look, &container, &timeView) || LQCEHasModal(root, editor)) return;
    NSNumber *gen = objc_getAssociatedObject(root, &LQCGateGenerationKey);
    if (gen.unsignedIntegerValue == LQCGateGeneration) return;
    UIView *host = LQCEUniqueHost(timeView, container);
    if (!host) {
        objc_setAssociatedObject(root, &LQCGateGenerationKey, @(LQCGateGeneration), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    session = [LQCEditorSession new];
    @try {
        if (![session startWithRoot:root editor:editor look:look timeContainer:container timeView:timeView host:host]) {
            [session finish:@"session start rejected" blockRoot:NO];
            return;
        }
        objc_setAssociatedObject(root, &LQCRootSessionKey, session, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        LQCELogOnce(session, @"started", @"editor drag handle active");
    } @catch (__unused NSException *e) {
        [session finish:@"session init exception" blockRoot:YES];
    }
}

static LQCEditorSession *LQCESessionForEditor(id editor) {
    id root = LQCEObject(editor, "rootViewController");
    if (![root isKindOfClass:NSClassFromString(@"PREditorRootViewController")]) return nil;
    LQCEditorSession *session = objc_getAssociatedObject(root, &LQCRootSessionKey);
    return (session.editor == editor && !session.ended) ? session : nil;
}

static void LQCERequestDismissal(id editor, SEL selector, long long action) {
    LQCEditorSession *session = NSThread.isMainThread ? LQCESessionForEditor(editor) : nil;
    BOOL owner = session && !session.requestInFlight;
    if (session && !owner && LQCRequest) LQCRequest->invalid = true;
    LQCRequestContext context = {owner ? session : nil, LQCRequest, 0, false, false};
    LQCRequest = &context;
    if (owner) session.requestInFlight = YES;
    BOOL returned = NO;
    @try {
        ((void (*)(id, SEL, long long))LQCOriginalRequest)(editor, selector, action);
        returned = YES;
    } @finally {
        LQCRequest = context.previous;
        if (owner) {
            session.requestInFlight = NO;
            if (returned && context.actions == 1 && !context.invalid && context.accepted) {
                [session commitObservedAcceptance];
            } else {
                [session finish:@"editor cancelled; draft discarded" blockRoot:YES];
            }
        }
    }
}

static id __attribute__((ns_returns_retained))
LQCEActionInit(id __attribute__((ns_consumed)) object, SEL selector, bool accepted, id completion) {
    id result = ((LQCActionInitFn)LQCOriginalActionInit)(object, selector, accepted, completion);
    LQCRequestContext *context = LQCRequest;
    if (context && context->session) {
        ++context->actions;
        if (context->actions != 1 || !result || !LQCEHas(result, "userAcceptedChanges", "B@:", NO)) {
            context->invalid = true;
        } else {
            context->accepted = LQCEBool(result, "userAcceptedChanges", NO);
            if (context->accepted != accepted) context->invalid = true;
        }
    }
    return result;
}

static BOOL LQCEInstallVoidHook(Class cls, const char *name, NSInteger kind) {
    SEL selector = sel_registerName(name);
    if (!cls || !LQCEOwnMethod(cls, selector)) return NO;
    NSString *key = [NSString stringWithFormat:@"%s/%s", class_getName(cls), name];
    if ([LQCHookedSet containsObject:key]) return YES;
    if ([LQCFailedSet containsObject:key]) return NO;
    __block IMP previous = nullptr;
    IMP replacement = imp_implementationWithBlock(^(id object) {
        if (kind == 1) {
            LQCEditorSession *session = objc_getAssociatedObject(object, &LQCRootSessionKey);
            [session finish:@"root disconnect" blockRoot:YES];
            objc_setAssociatedObject(object, &LQCBlockedRootKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        } else if (kind == 2) {
            [LQCESessionForEditor(object) setPreviewSuspended:YES];
        } else if (kind == 3) {
            [LQCESessionForEditor(object) finish:@"editor discarded root" blockRoot:YES];
        }
        ((void (*)(id, SEL))previous)(object, selector);
        if (kind == 0) LQCEQueueRoot(object);
        else if (kind == 2) LQCEQueueRoot(LQCEObject(object, "rootViewController"));
    });
    if (LQCEHook(cls, name, "v@:", replacement, &previous)) return YES;
    if (!previous) imp_removeBlock(replacement);
    return NO;
}

static BOOL LQCEInstallBoolHook(Class cls, const char *name, NSInteger kind) {
    SEL selector = sel_registerName(name);
    if (!cls || !LQCEOwnMethod(cls, selector)) return NO;
    NSString *key = [NSString stringWithFormat:@"%s/%s", class_getName(cls), name];
    if ([LQCHookedSet containsObject:key]) return YES;
    if ([LQCFailedSet containsObject:key]) return NO;
    Method method = class_getInstanceMethod(cls, selector);
    if (!LQCEMatches(method, "v@:B")) { [LQCFailedSet addObject:key]; return NO; }
    NSMethodSignature *signature = [NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
    BOOL charABI = *LQCEUnqualifiedType([signature getArgumentTypeAtIndex:2]) == 'c';
    __block IMP previous = nullptr;
    IMP replacement = imp_implementationWithBlock(^(id object, bool value) {
        if (kind == 1 && value) [LQCESessionForEditor(object) setPreviewSuspended:YES];
        if (charABI) ((void (*)(id, SEL, signed char))previous)(object, selector, (signed char)value);
        else ((void (*)(id, SEL, bool))previous)(object, selector, value);
        LQCEQueueRoot(kind == 0 ? object : LQCEObject(object, "rootViewController"));
    });
    if (LQCEHook(cls, name, "v@:B", replacement, &previous)) return YES;
    if (!previous) imp_removeBlock(replacement);
    return NO;
}

static BOOL LQCEInstallObjectHook(Class cls, const char *name, NSInteger kind) {
    SEL selector = sel_registerName(name);
    if (!cls || !LQCEOwnMethod(cls, selector)) return NO;
    NSString *key = [NSString stringWithFormat:@"%s/%s", class_getName(cls), name];
    if ([LQCHookedSet containsObject:key]) return YES;
    if ([LQCFailedSet containsObject:key]) return NO;
    __block IMP previous = nullptr;
    IMP replacement = imp_implementationWithBlock(^(id object, id argument) {
        if (kind == 1) [LQCESessionForEditor(object) finish:@"editor scene disconnected" blockRoot:YES];
        ((void (*)(id, SEL, id))previous)(object, selector, argument);
        if (kind == 0) LQCEQueueRoot(LQCEObject(object, "rootViewController"));
    });
    if (LQCEHook(cls, name, "v@:@", replacement, &previous)) return YES;
    if (!previous) imp_removeBlock(replacement);
    return NO;
}

static BOOL LQCEInstallMoveHook(Class cls) {
    const char *name = "viewDidMoveToWindow:shouldAppearOrDisappear:";
    SEL selector = sel_registerName(name);
    if (!cls || !LQCEOwnMethod(cls, selector)) return NO;
    NSString *key = [NSString stringWithFormat:@"%s/%s", class_getName(cls), name];
    if ([LQCHookedSet containsObject:key]) return YES;
    if ([LQCFailedSet containsObject:key]) return NO;
    Method method = class_getInstanceMethod(cls, selector);
    if (!LQCEMatches(method, "v@:@B")) { [LQCFailedSet addObject:key]; return NO; }
    NSMethodSignature *signature = [NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
    BOOL charABI = *LQCEUnqualifiedType([signature getArgumentTypeAtIndex:3]) == 'c';
    __block IMP previous = nullptr;
    IMP replacement = imp_implementationWithBlock(^(id object, id window, bool appear) {
        if (charABI) ((void (*)(id, SEL, id, signed char))previous)(object, selector, window, (signed char)appear);
        else ((void (*)(id, SEL, id, bool))previous)(object, selector, window, appear);
        if (!window) {
            LQCEditorSession *session = objc_getAssociatedObject(object, &LQCRootSessionKey);
            [session setPreviewSuspended:YES];
        }
        LQCEQueueRoot(object);
    });
    if (LQCEHook(cls, name, "v@:@B", replacement, &previous)) return YES;
    if (!previous) imp_removeBlock(replacement);
    return NO;
}

static void LQCEInstallAvailable(void) {
    if (!NSThread.isMainThread) return;
    Class root = NSClassFromString(@"PREditorRootViewController");
    Class editor = NSClassFromString(@"PREditor");
    Class action = NSClassFromString(@"PREditingRequestDismissalAction");
    BOOL layout = NO, disconnect = NO;
    const char *roots[] = {"PREditorRootViewController", "PREditorCombinedRootViewController", "PREditorSeparatedRootViewController"};
    for (const char *name : roots) {
        Class cls = objc_getClass(name);
        if (!cls) continue;
        BOOL localLayout = LQCEInstallVoidHook(cls, "viewDidLayoutSubviews", 0);
        BOOL localDisconnect = LQCEInstallVoidHook(cls, "disconnect", 1);
        if (cls == root) { layout = localLayout; disconnect = localDisconnect; }
        LQCEInstallVoidHook(cls, "currentLookDidChange", 0);
        LQCEInstallBoolHook(cls, "viewDidAppear:", 0);
        LQCEInstallMoveHook(cls);
    }
    BOOL acceptanceABI = editor && action &&
        LQCEMatches(class_getInstanceMethod(editor, sel_registerName("requestDismissalWithAction:")), "v@:q") &&
        LQCEMatches(class_getInstanceMethod(action, sel_registerName("initWithUserAcceptedChanges:completion:")), "@@:B@?") &&
        LQCEMatches(class_getInstanceMethod(action, sel_registerName("userAcceptedChanges")), "B@:") &&
        LQCEMatches(class_getInstanceMethod(editor, sel_registerName("sceneDidDisconnect:")), "v@:@");
    BOOL sceneDisconnect = NO;
    if (editor) {
        sceneDisconnect = LQCEInstallObjectHook(editor, "sceneDidDisconnect:", 1);
        LQCEInstallVoidHook(editor, "_discardRootViewController", 3);
        LQCEInstallVoidHook(editor, "presentTimeStyleEditor", 2);
        LQCEInstallObjectHook(editor, "fontAndColorPickerViewControllerDidFinish:", 0);
        LQCEInstallObjectHook(editor, "presentedViewControllerDismissalDidEnd:", 0);
        LQCEInstallBoolHook(editor, "setPresentingModalViewController:", 1);
        LQCEInstallBoolHook(editor, "setCoveredByHostModalPresentation:", 1);
    }
    if (acceptanceABI && layout && disconnect && sceneDisconnect) {
        BOOL initialized = LQCEHook(action, "initWithUserAcceptedChanges:completion:", "@@:B@?",
            (IMP)LQCEActionInit, &LQCOriginalActionInit);
        BOOL request = initialized && LQCEHook(editor, "requestDismissalWithAction:", "v@:q",
            (IMP)LQCERequestDismissal, &LQCOriginalRequest);
        LQCAcceptanceReady = initialized && request;
    } else {
        LQCAcceptanceReady = NO;
    }
    LQCERefreshKnownRoots();
    if (LQCIsProcessEligibleForClock() && LQCRetryCount < 12 && !LQCAcceptanceReady) {
        LQCEScheduleInstall();
    }
}

static void LQCEScheduleInstall(void) {
    if (LQCInstallQueued || LQCRetryCount >= 12) return;
    LQCInstallQueued = YES;
    ++LQCRetryCount;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.75 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LQCInstallQueued = NO;
        ++LQCGateGeneration;
        LQCEInstallAvailable();
    });
}

static void LQCERefreshKnownRoots(void) {
    for (UIViewController *root in LQCRoots.allObjects) LQCEQueueRoot(root);
}

static void LQCEBootstrap(void) {
    if (!NSThread.isMainThread || !LQCIsProcessEligibleForClock()) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        LQCLogKeys = [NSMutableSet set];
        LQCHookedSet = [NSMutableSet set];
        LQCFailedSet = [NSMutableSet set];
        LQCRoots = [NSHashTable weakObjectsHashTable];
        LQCSessions = [NSHashTable weakObjectsHashTable];

        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        // CRITICAL: Never pass a sync main operation queue; use queue:nil + async main dispatch.
        [center addObserverForName:NSBundleDidLoadNotification object:nil queue:nil
            usingBlock:^(__unused NSNotification *note) {
                if (!__atomic_exchange_n(&LQCBundleQueued, true, __ATOMIC_ACQ_REL)) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        __atomic_store_n(&LQCBundleQueued, false, __ATOMIC_RELEASE);
                        ++LQCGateGeneration;
                        LQCEInstallAvailable();
                    });
                }
            }];
        [center addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil
            usingBlock:^(__unused NSNotification *note) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    ++LQCGateGeneration;
                    LQCEInstallAvailable();
                });
            }];
        [center addObserverForName:LQCBackdropFilterDidAttachNotification object:nil queue:nil
            usingBlock:^(NSNotification *note) {
                __weak id target = note.object;
                dispatch_async(dispatch_get_main_queue(), ^{
                    for (LQCEditorSession *session in LQCSessions.allObjects) {
                        if (session.state.glassView == target) {
                            session.state.lastSignature = nil;
                            session.dirty = YES;
                            [session.state reassertNativeTimeHidden];
                        }
                    }
                });
            }];
        [center addObserverForName:@"LQCPreferencesDidReload" object:nil queue:nil
            usingBlock:^(__unused NSNotification *note) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    ++LQCGateGeneration;
                    for (LQCEditorSession *session in LQCSessions.allObjects) {
                        session.state.lastSignature = nil;
                        session.dirty = YES;
                    }
                    LQCERefreshKnownRoots();
                });
            }];
        LQCEInstallAvailable();
    });
}

void LQCInstallClockEditor(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        LQCEBootstrap();
    });
}
