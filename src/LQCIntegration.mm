#import "LQCIntegration.h"
#import "LQCEditor.h"
#import "LQCRuntime.h"
#import <objc/message.h>
#include <notify.h>
#include <math.h>
#include <string.h>

char LQCCoreFontKey;
static char StateKey, VisualAlphaKey, ListPendingKey, ListApplyingKey, ListTimeKey, ListFrameKey, SubtitleFrameKey;
static NSHashTable<LQCClockState *> *States;
static NSHashTable<UIView *> *Obstacles;
static NSHashTable<UIView *> *NotificationRoots;
static NSHashTable<UIView *> *SectionControls;
static char ClockScanTimeKey;
static NSHashTable<UIView *> *Visuals;
static BOOL BackboardSafe;
static BOOL ComplicationActive;
static double ComplicationShift;

static const char * const LQCArtworkSlotName = "com.ning.liquidclock.glass.npartwork";
static int ArtworkToken = -1;
static BOOL ArtworkRegistered = NO;

// Forward declarations (every static function declared before first use)
static BOOL Exact(id object, NSString *name);
static BOOL Modern(void);
static BOOL PrefBool(NSString *key, BOOL fallback);
static BOOL Host(UIView *view);
static UIView *Ancestor(UIView *view, NSString *name);
static UIView *HostAncestor(UIView *view);
static UIView *Find(UIView *root, NSString *name);
static id Get(id obj, const char *name);
static BOOL IsViewClass(UIView *view, NSString *name);
static void ReadSectionControls(UIView *section);
static void DiscoverNotificationViews(UIView *root);
static LQCClockState *State(UIView *host, BOOL create);
static void TrackObstacle(UIView *view);
static void HostWindow(UIView *host);
static void HostLayout(UIView *host);
static void HostHide(UIView *host);
static BOOL RegisterArtwork(void);
static BOOL CoverArtwork(UIView *view);
static uint64_t PackComponent(double value);
static void PublishArtwork(UIView *view);
static UIFont *AttributedFont(UILabel *label);
static BOOL Subtitle(UIView *view);
static void CaptureFont(UILabel *label, UIFont *supplied);
static void TextChanged(UILabel *label);
static CGFloat NativeAlpha(UIView *view, CGFloat alpha);
static BOOL SectionToggle(UIView *view);
static BOOL ToggleChild(UIView *view);
static CGFloat VisualAlpha(UIView *view, CGFloat alpha, BOOL affected);
static void HideVisual(UIView *view);
static UIView *PropertyView(UIView *view, const char *selector, NSString *name);
static void RefreshHeader(UIView *view);
static void RefreshToggle(UIView *view);
static void RefreshSection(UIView *view);
static void QueueSection(UIView *view);
static CGRect LegacyListFrame(UIView *view, CGRect frame);
static void QueueLegacyList(UIView *view);
static void LegacySubtitle(UIView *host);
static void ObserveList(UIView *view);
static void Reconcile(void);
static void SafeModeChanged(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef info);

@interface LQCMotionTracker : NSObject
@property(nonatomic, strong) CADisplayLink *displayLink;
@property(nonatomic) CFTimeInterval deadline;
+ (instancetype)shared;
- (void)trackMotion;
- (void)tick:(CADisplayLink *)link;
@end

@implementation LQCMotionTracker
+ (instancetype)shared {
    static LQCMotionTracker *motion;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ motion = [self new]; });
    return motion;
}
- (instancetype)init {
    if ((self = [super init])) {
        _displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
        _displayLink.preferredFramesPerSecond = UIScreen.mainScreen.maximumFramesPerSecond;
        _displayLink.paused = YES;
        [_displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    }
    return self;
}
- (void)trackMotion {
    self.deadline = CACurrentMediaTime() + 0.55;
    self.displayLink.paused = NO;
}
- (void)tick:(CADisplayLink *)link {
    CFTimeInterval now = CACurrentMediaTime();
    for (LQCClockState *state in States.allObjects) {
        if (state.host.window && state.glassView && !state.applying) {
            [state applyReason:@"motion"];
        }
    }
    if (self.deadline <= now) link.paused = YES;
}
@end

void LQCTrackMotion(void) { [LQCMotionTracker.shared trackMotion]; }

static BOOL Exact(id object, NSString *name) { return [NSStringFromClass([object class]) isEqualToString:name]; }
static BOOL Modern(void) { return NSProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 16; }
static BOOL PrefBool(NSString *key, BOOL fallback) {
    id value = LQCPreference(key, nil);
    return [value respondsToSelector:@selector(boolValue)] ? [value boolValue] : fallback;
}
BOOL LQCHostEnabled(void) { return PrefBool(@"LQC.Enabled", NO); }
BOOL LQCBackboardSafeMode(void) { return BackboardSafe; }

static BOOL Host(UIView *view) { return Exact(view, Modern() ? @"CSProminentTimeView" : @"SBFLockScreenDateView"); }
static UIView *Ancestor(UIView *view, NSString *name) {
    for (; view; view = view.superview) if (Exact(view, name)) return view;
    return nil;
}
static UIView *HostAncestor(UIView *view) {
    for (view = view.superview; view; view = view.superview) if (Host(view)) return view;
    return nil;
}
static UIView *Find(UIView *root, NSString *name) {
    if (Exact(root, name)) return root;
    for (UIView *view in root.subviews) {
        UIView *found = Find(view, name);
        if (found) return found;
    }
    return nil;
}
static id Get(id obj, const char *name) {
    SEL selector = sel_registerName(name);
    return [obj respondsToSelector:selector] ? ((id (*)(id, SEL))objc_msgSend)(obj, selector) : nil;
}
static BOOL IsViewClass(UIView *view, NSString *name) {
    Class cls = NSClassFromString(name);
    return cls && [view isKindOfClass:cls];
}

static void ReadSectionControls(UIView *section) {
    if (!section.window) return;
    const char *getters[] = {"collapseButton", "clearButton", "headerTitleView"};
    for (const char *getter : getters) {
        id child = Get(section, getter);
        if ([child isKindOfClass:UIView.class] && [child isDescendantOfView:section]) {
            [SectionControls addObject:child];
            [Obstacles addObject:child];
        }
    }
}

BOOL LQCObstacleIsControl(UIView *view) {
    return [SectionControls containsObject:view] ||
           IsViewClass(view, @"NCToggleControl") ||
           IsViewClass(view, @"NCNotificationListHeaderTitleView") ||
           IsViewClass(view, @"NCNotificationListSectionRevealHintView");
}

static void DiscoverNotificationViews(UIView *root) {
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:root];
    for (NSUInteger visited = 0; stack.count && visited < 1500; ++visited) {
        UIView *view = stack.lastObject;
        [stack removeLastObject];
        if (IsViewClass(view, @"NCNotificationListView")) [NotificationRoots addObject:view];
        if (IsViewClass(view, @"NCNotificationListSectionHeaderView")) ReadSectionControls(view);
        if (IsViewClass(view, @"NCNotificationShortLookView") ||
            IsViewClass(view, @"NCNotificationLongLookView")) [Obstacles addObject:view];
        [stack addObjectsFromArray:view.subviews];
    }
}

NSArray<UIView *> *LQCObstacles(UIView *host) {
    UIWindow *window = host.window;
    if (!window) return @[];
    UIView *cover = Ancestor(host, @"CSCoverSheetView") ?: window;
    CFTimeInterval now = CACurrentMediaTime();
    NSNumber *scanned = objc_getAssociatedObject(cover, &ClockScanTimeKey);
    if (!scanned || now - scanned.doubleValue > 0.50) {
        objc_setAssociatedObject(cover, &ClockScanTimeKey, @(now), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        DiscoverNotificationViews(cover);
    }
    NSMutableArray<UIView *> *result = [NSMutableArray array];
    for (UIView *root in NotificationRoots.allObjects) {
        if (root.window != window || ![root isDescendantOfView:cover]) continue;
        NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:root];
        for (NSUInteger visited = 0; stack.count && visited < 400; ++visited) {
            UIView *view = stack.lastObject;
            [stack removeLastObject];
            if ([view isKindOfClass:UICollectionView.class]) {
                [result addObjectsFromArray:((UICollectionView *)view).visibleCells];
            }
            if (IsViewClass(view, @"NCNotificationListSectionHeaderView")) ReadSectionControls(view);
            if (IsViewClass(view, @"NCNotificationShortLookView") ||
                IsViewClass(view, @"NCNotificationLongLookView") ||
                IsViewClass(view, @"PLPlatterView")) {
                [result addObject:view];
                continue;
            }
            [stack addObjectsFromArray:view.subviews];
        }
    }
    for (UIView *view in Obstacles.allObjects) {
        if (view.window != window || ![view isDescendantOfView:cover]) continue;
        if (IsViewClass(view, @"PLPlatterView") && !Ancestor(view, @"NCNotificationListView") &&
            !Ancestor(view, @"NCNotificationShortLookView") && !Ancestor(view, @"NCNotificationLongLookView")) {
            continue;
        }
        [result addObject:view];
    }
    return [NSOrderedSet orderedSetWithArray:result].array;
}

static LQCClockState *State(UIView *host, BOOL create) {
    if (!Host(host)) return nil;
    LQCClockState *editorState = LQCEditorStateForHost(host);
    if (editorState) return editorState;
    if (LQCEditorContainsView(host)) return nil;
    LQCClockState *state = objc_getAssociatedObject(host, &StateKey);
    if (!state && create) {
        state = [LQCClockState new];
        state.host = host;
        [States addObject:state];
        objc_setAssociatedObject(host, &StateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return state;
}

static void TrackObstacle(UIView *view) {
    if (view.window) [Obstacles addObject:view];
    else if (view) [Obstacles removeObject:view];
    if (LQCHostEnabled()) LQCTrackMotion();
}

static void HostWindow(UIView *host) {
    if (LQCEditorContainsView(host)) return;
    LQCClockState *state = State(host, LQCHostEnabled() && host.window);
    if (LQCHostEnabled() && host.window) [state scheduleApply:@"window"];
    else {
        [state restore];
        objc_setAssociatedObject(host, &StateKey, nil, OBJC_ASSOCIATION_ASSIGN);
    }
}

static void HostLayout(UIView *host) {
    if (LQCEditorContainsView(host)) {
        LQCClockState *editorState = LQCEditorStateForHost(host);
        if (editorState && LQCHostEnabled()) [editorState scheduleApply:@"editor-layout"];
        return;
    }
    if (LQCHostEnabled()) {
        LQCClockState *state = State(host, YES);
        if (!state.glassView) [state scheduleApply:@"layout"];
        LQCTrackMotion();
    }
}

static void HostHide(UIView *host) {
    if (LQCHostEnabled() && host.window) [State(host, NO) reassertNativeTimeHidden];
}

static BOOL RegisterArtwork(void) {
    if (!ArtworkRegistered) {
        int token = 0;
        if (notify_register_check(LQCArtworkSlotName, &token) != 0) return NO;
        ArtworkToken = token;
        ArtworkRegistered = YES;
    }
    return ArtworkToken >= 0;
}

static BOOL CoverArtwork(UIView *view) {
    return Ancestor(view, @"MediaRemoteUI.CoverSheetBackgroundView") || Ancestor(view, @"CoverSheetBackgroundView");
}

static uint64_t PackComponent(double value) {
    float normalized = ((float)value + 0.5f) * 0.5f;
    normalized = fminf(fmaxf(normalized, 0.0f), 1.0f);
    return (uint64_t)fmaf(normalized, 65535.0f, 0.5f);
}

static void PublishArtwork(UIView *view) {
    if (!CoverArtwork(view)) return;
    UIWindow *window = view.window;
    UIImageView *image = nil;
    Ivar ivar = class_getInstanceVariable([view class], "_artworkImageView");
    id value = ivar ? object_getIvar(view, ivar) : nil;
    if ([value isKindOfClass:UIImageView.class]) {
        image = value;
    } else {
        for (UIView *child in view.subviews.reverseObjectEnumerator) {
            if ([child isKindOfClass:UIImageView.class] && !child.hidden &&
                child.contentMode == UIViewContentModeScaleAspectFit && child.layer.cornerRadius > 0.5 && child.clipsToBounds) {
                image = (UIImageView *)child;
                break;
            }
        }
    }
    if (!window || !image || image.hidden || image.alpha <= 0.01 || view.hidden || view.alpha <= 0.01 ||
        !image.image || !LQCHostEnabled()) {
        if (RegisterArtwork()) notify_set_state(ArtworkToken, 0);
        return;
    }
    CGRect rect = [image convertRect:image.bounds toView:window];
    CGSize size = window.bounds.size;
    if (size.width < 1.0 || size.height < 1.0 || !RegisterArtwork()) return;
    uint64_t packed = (PackComponent(CGRectGetMinX(rect) / size.width) << 48) |
                      (PackComponent(CGRectGetMinY(rect) / size.height) << 32) |
                      (PackComponent(CGRectGetWidth(rect) / size.width) << 16) |
                      PackComponent(CGRectGetHeight(rect) / size.height);
    notify_set_state(ArtworkToken, packed);
}

CGRect LQCArtworkRectInView(UIView *container) {
    UIWindow *window = container.window;
    uint64_t value = 0;
    if (!window || !RegisterArtwork() || notify_get_state(ArtworkToken, &value) != 0) return CGRectNull;
    float component[4];
    for (int i = 0; i < 4; ++i) {
        component[i] = fmaf((float)((value >> (48 - 16 * i)) & 65535) / 65535.0f, 2.0f, -0.5f);
    }
    if (!(component[2] > 0.0f && component[3] > 0.0f)) return CGRectNull;
    CGSize size = window.bounds.size;
    CGRect rect = CGRectMake(component[0] * size.width, component[1] * size.height,
                             component[2] * size.width, component[3] * size.height);
    return [container convertRect:rect fromView:nil];
}

static UIFont *AttributedFont(UILabel *label) {
    NSAttributedString *text = label.attributedText;
    if (!text.length) return nil;
    return [text attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL] ?:
           [text attribute:(__bridge NSString *)kCTFontAttributeName atIndex:0 effectiveRange:NULL];
}

static BOOL Subtitle(UIView *view) {
    if (![view isKindOfClass:UILabel.class]) return NO;
    for (view = view.superview; view; view = view.superview) {
        if (Exact(view, @"SBFLockScreenDateSubtitleDateView") || Exact(view, @"CSProminentSubtitleDateView")) return YES;
    }
    return NO;
}

static void CaptureFont(UILabel *label, UIFont *supplied) {
    UIView *host = HostAncestor(label);
    if (!host || !LQCHostEnabled()) return;
    UIFont *font = supplied ?: AttributedFont(label) ?: label.font;
    LQCClockState *state = State(host, YES);
    if (!state) return;
    if (!state.applying && font &&
        ![font.fontName containsString:@"Adaptive"] &&
        ![font.fontName containsString:@"NewYorkNumeric"]) {
        state.previousFont = font;
        objc_setAssociatedObject(label, &LQCCoreFontKey, font, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void TextChanged(UILabel *label) {
    UIView *host = HostAncestor(label);
    if (!host || !LQCHostEnabled()) return;
    LQCClockState *state = State(host, YES);
    if (!state) return;
    if (!state.applying) {
        CaptureFont(label, nil);
        [state scheduleApply:@"text"];
    } else {
        [state scheduleApply:@"text-after-apply"];
    }
}

static CGFloat NativeAlpha(UIView *view, CGFloat alpha) {
    if (alpha <= 0.0 || !LQCHostEnabled()) return alpha;
    LQCClockState *state = State(HostAncestor(view), NO);
    if ([state nativeTimeNeedsHiding] && (view == state.sourceLabel || view == state.visibleSourceView)) return 0.0;
    return alpha;
}

static BOOL SectionToggle(UIView *view) {
    return Exact(view, @"NCToggleControl") && Ancestor(view.superview, @"NCNotificationListSectionHeaderView");
}

static BOOL ToggleChild(UIView *view) {
    NSUInteger depth = 0;
    for (view = view.superview; view; view = view.superview, depth++) {
        if (Exact(view, @"NCToggleControl")) return SectionToggle(view);
        if (Exact(view, @"NCNotificationListSectionHeaderView") || depth >= 4) return NO;
    }
    return NO;
}

static CGFloat VisualAlpha(UIView *view, CGFloat alpha, BOOL affected) {
    if (affected && PrefBool(@"LQC.HideNotificationCenterVisuals", YES)) {
        if (alpha > 0.01) {
            objc_setAssociatedObject(view, &VisualAlphaKey, @(alpha), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [Visuals addObject:view];
        }
        return 0.0;
    }
    return alpha;
}

static void HideVisual(UIView *view) {
    if (!view) return;
    NSNumber *saved = objc_getAssociatedObject(view, &VisualAlphaKey);
    if (!PrefBool(@"LQC.HideNotificationCenterVisuals", YES)) {
        if (saved) {
            view.alpha = saved.doubleValue;
            objc_setAssociatedObject(view, &VisualAlphaKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [Visuals removeObject:view];
        }
    } else {
        if (!saved) {
            objc_setAssociatedObject(view, &VisualAlphaKey, @(view.alpha), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [Visuals addObject:view];
        }
        if (view.alpha != 0.0) view.alpha = 0.0;
    }
}

static UIView *PropertyView(UIView *view, const char *selector, NSString *name) {
    id value = Get(view, selector);
    if ([value isKindOfClass:UIView.class]) return value;
    for (UIView *child in view.subviews) if (Exact(child, name)) return child;
    return nil;
}

static void RefreshHeader(UIView *view) {
    if (!Ancestor(view.superview, @"NCNotificationListSectionHeaderView")) return;
    id title = Get(view, "titleLabel");
    if ([title isKindOfClass:UIView.class]) HideVisual(title);
    for (UIView *child in view.subviews) {
        if ([child isKindOfClass:UILabel.class] || Exact(child, @"SBUILegibilityLabel")) HideVisual(child);
    }
}

static void RefreshToggle(UIView *view) {
    if (!SectionToggle(view)) return;
    TrackObstacle(view);
    HideVisual(PropertyView(view, "backgroundMaterialView", @"MTMaterialView"));
    HideVisual(PropertyView(view, "glyphView", @"UIImageView"));
    Class material = NSClassFromString(@"MTMaterialView");
    for (UIView *child in view.subviews) {
        if ([child isKindOfClass:UIImageView.class] || [child isKindOfClass:UILabel.class] ||
            (material && [child isKindOfClass:material])) {
            HideVisual(child);
        }
    }
}

static void RefreshSection(UIView *view) {
    if (!Exact(view, @"NCNotificationListSectionHeaderView")) return;
    ReadSectionControls(view);
    if (LQCHostEnabled()) LQCTrackMotion();
    RefreshHeader(Get(view, "headerTitleView"));
    RefreshToggle(Get(view, "clearButton"));
}

static void QueueSection(UIView *view) {
    __weak UIView *weakView = view;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *live = weakView;
        if (!live.window) return;
        if (Exact(live, @"NCNotificationListSectionHeaderView")) RefreshSection(live);
        else if (Exact(live, @"NCToggleControl")) RefreshToggle(live);
    });
}

static CGRect LegacyListFrame(UIView *view, CGRect frame) {
    if (!view.window || Modern() || !LQCHostEnabled()) return frame;
    Class list = NSClassFromString(@"NCNotificationListView");
    if (list && [view.superview isKindOfClass:list]) return frame;
    if (!objc_getAssociatedObject(view, &ListFrameKey)) {
        objc_setAssociatedObject(view, &ListFrameKey, [NSValue valueWithCGRect:frame], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    UIView *host = Find(view.window, @"SBFLockScreenDateView");
    if (view.superview && host) {
        CGRect rect = [view.superview convertRect:host.bounds fromView:host];
        double y = CGRectGetMaxY(rect) + 28.0;
        double height = frame.size.height - (y - CGRectGetMinY(frame));
        if (height > 120.0 && fabs(y - CGRectGetMinY(frame)) > 0.5) {
            frame.origin.y = y;
            frame.size.height = height;
        }
    }
    return frame;
}

static void QueueLegacyList(UIView *view) {
    if (!view.window || Modern() || [objc_getAssociatedObject(view, &ListPendingKey) boolValue]) return;
    objc_setAssociatedObject(view, &ListPendingKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    dispatch_async(dispatch_get_main_queue(), ^{
        objc_setAssociatedObject(view, &ListPendingKey, nil, OBJC_ASSOCIATION_ASSIGN);
        if (!view.window || [objc_getAssociatedObject(view, &ListApplyingKey) boolValue]) return;
        double now = CACurrentMediaTime(), last = [objc_getAssociatedObject(view, &ListTimeKey) doubleValue];
        if (last > 0.0 && now - last < 1.0 / 15.0) return;
        objc_setAssociatedObject(view, &ListTimeKey, @(now), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSValue *saved = objc_getAssociatedObject(view, &ListFrameKey);
        CGRect next = LQCHostEnabled() ? LegacyListFrame(view, view.frame) : (saved ? saved.CGRectValue : view.frame);
        if (!CGRectEqualToRect(next, view.frame)) {
            objc_setAssociatedObject(view, &ListApplyingKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            view.frame = next;
            objc_setAssociatedObject(view, &ListApplyingKey, nil, OBJC_ASSOCIATION_ASSIGN);
        }
    });
}

static void LegacySubtitle(UIView *host) {
    if (!Exact(host, @"SBFLockScreenDateView") || !host.superview) return;
    UIView *subtitle = Find(host, @"SBFLockScreenDateSubtitleDateView");
    if (!subtitle.superview) return;
    NSValue *saved = objc_getAssociatedObject(subtitle, &SubtitleFrameKey);
    if (!saved) {
        saved = [NSValue valueWithCGRect:subtitle.frame];
        objc_setAssociatedObject(subtitle, &SubtitleFrameKey, saved, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (!LQCHostEnabled()) {
        subtitle.frame = saved.CGRectValue;
    } else {
        UIView *container = host.superview;
        host.clipsToBounds = NO;
        host.layer.masksToBounds = NO;
        CGRect source = [container convertRect:host.bounds fromView:host];
        CGRect rect = [container convertRect:subtitle.frame fromView:subtitle.superview];
        rect.origin.x = round(fma(-CGRectGetWidth(rect), 0.5, CGRectGetMidX(source)));
        rect.origin.y = round(CGRectGetMinY(source) - CGRectGetHeight(rect) + 10.0);
        subtitle.frame = [subtitle.superview convertRect:rect fromView:container];
        [subtitle.superview bringSubviewToFront:subtitle];
    }
}

static void ObserveList(UIView *view) {
    if (view.window) [NotificationRoots addObject:view];
    else [NotificationRoots removeObject:view];
    if (LQCHostEnabled()) LQCTrackMotion();
    QueueLegacyList(view);
}

static void Reconcile(void) {
    BackboardSafe = LQCIsSafeModeActive();
    for (UIView *view in Visuals.allObjects) HideVisual(view);
    BOOL enabled = LQCHostEnabled();
    if (!enabled) {
        for (LQCClockState *state in States.allObjects) {
            UIView *host = state.host;
            [state restore];
            LegacySubtitle(host);
        }
    }
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:window];
            while (stack.count) {
                UIView *view = stack.lastObject;
                [stack removeLastObject];
                if (Host(view)) {
                    if (LQCEditorContainsView(view)) continue;
                    LQCClockState *state = State(view, enabled);
                    if (enabled) [state scheduleApply:@"prefs"];
                    else [state restore];
                }
                if (IsViewClass(view, @"NCNotificationListView")) {
                    if (view.window) [NotificationRoots addObject:view];
                    QueueLegacyList(view);
                }
                if (IsViewClass(view, @"NCNotificationListSectionHeaderView")) ReadSectionControls(view);
                if (Exact(view, @"NCNotificationListHeaderTitleView")) RefreshHeader(view);
                if (Exact(view, @"NCToggleControl")) RefreshToggle(view);
                [stack addObjectsFromArray:view.subviews];
            }
        }
    }
}

static void SafeModeChanged(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef info) {
    (void)center; (void)observer; (void)name; (void)object; (void)info;
    dispatch_async(dispatch_get_main_queue(), ^{ Reconcile(); });
}

// Objective-C IMP Hooks
static void (*OldFont)(id, SEL, id);
static void SetFont(id self, SEL cmd, id font) { OldFont(self, cmd, font); CaptureFont(self, font); }
static void (*OldAnimatingText)(id, SEL, id), (*OldAnimatingAttributed)(id, SEL, id);
static void AnimatingText(id self, SEL cmd, id text) { OldAnimatingText(self, cmd, text); if (!Subtitle(self)) TextChanged(self); }
static void AnimatingAttributed(id self, SEL cmd, id text) { OldAnimatingAttributed(self, cmd, text); if (!Subtitle(self)) TextChanged(self); }
static void (*OldText)(id, SEL, id), (*OldAttributed)(id, SEL, id);
static void LabelText(id self, SEL cmd, id text) {
    OldText(self, cmd, text);
    if (!Subtitle(self) && !Modern() && Ancestor(((UIView *)self).superview, @"SBUILegibilityLabel")) TextChanged(self);
}
static void LabelAttributed(id self, SEL cmd, id text) {
    OldAttributed(self, cmd, text);
    if (!Subtitle(self) && !Modern() && Ancestor(((UIView *)self).superview, @"SBUILegibilityLabel")) TextChanged(self);
}
static void (*OldLabelAlpha)(id, SEL, CGFloat), (*OldLegibilityAlpha)(id, SEL, CGFloat), (*OldImageAlpha)(id, SEL, CGFloat), (*OldMaterialAlpha)(id, SEL, CGFloat);
static void LabelAlpha(id self, SEL cmd, CGFloat alpha) {
    UIView *view = self;
    BOOL affected = (Exact(view.superview, @"NCNotificationListHeaderTitleView") && Ancestor(view.superview.superview, @"NCNotificationListSectionHeaderView")) || ToggleChild(view);
    OldLabelAlpha(self, cmd, NativeAlpha(view, VisualAlpha(view, alpha, affected)));
}
static void LegibilityAlpha(id self, SEL cmd, CGFloat alpha) {
    UIView *view = self;
    BOOL affected = Exact(view, @"SBUILegibilityLabel") && Exact(view.superview, @"NCNotificationListHeaderTitleView") && Ancestor(view.superview.superview, @"NCNotificationListSectionHeaderView");
    OldLegibilityAlpha(self, cmd, NativeAlpha(view, VisualAlpha(view, alpha, affected)));
}
static void ImageAlpha(id self, SEL cmd, CGFloat alpha) { OldImageAlpha(self, cmd, VisualAlpha(self, alpha, ToggleChild(self))); }
static void MaterialAlpha(id self, SEL cmd, CGFloat alpha) { OldMaterialAlpha(self, cmd, VisualAlpha(self, alpha, ToggleChild(self))); }

#define LQC_VOID_HOOK(NAME, BODY) \
    static void (*Old##NAME)(id, SEL); \
    static void NAME(id self, SEL cmd) { Old##NAME(self, cmd); BODY; }

LQC_VOID_HOOK(ModernWindow, HostWindow(self))
LQC_VOID_HOOK(ModernLayout, HostLayout(self); HostHide(self))
LQC_VOID_HOOK(UpdateTime, HostLayout(self); HostHide(self))
static void (*OldSetDate)(id, SEL, id);
static void SetDate(id self, SEL cmd, id date) { OldSetDate(self, cmd, date); HostLayout(self); HostHide(self); }
LQC_VOID_HOOK(LegacyWindow, if (!Modern()) LegacySubtitle(self); HostWindow(self))
LQC_VOID_HOOK(LegacyLayout, if (!Modern()) LegacySubtitle(self); HostLayout(self); if (!Modern()) HostHide(self))
LQC_VOID_HOOK(LegacyAlpha, if (!Modern()) HostHide(self))
LQC_VOID_HOOK(LegacyLabels, if (!Modern()) HostHide(self))
LQC_VOID_HOOK(SubtitleWindow, if (!Modern()) LegacySubtitle(Ancestor(((UIView *)self).superview, @"SBFLockScreenDateView")))
LQC_VOID_HOOK(SubtitleLayout, if (!Modern()) LegacySubtitle(Ancestor(((UIView *)self).superview, @"SBFLockScreenDateView")))
LQC_VOID_HOOK(PlatterWindow, TrackObstacle(self))
LQC_VOID_HOOK(PlatterLayout, TrackObstacle(self))
LQC_VOID_HOOK(ShortWindow, TrackObstacle(self))
LQC_VOID_HOOK(ShortLayout, TrackObstacle(self))
LQC_VOID_HOOK(LongWindow, TrackObstacle(self))
LQC_VOID_HOOK(LongLayout, TrackObstacle(self))
LQC_VOID_HOOK(RevealWindow, TrackObstacle(self))
LQC_VOID_HOOK(RevealLayout, TrackObstacle(self))
LQC_VOID_HOOK(HeaderWindow, RefreshHeader(self); TrackObstacle(self))
LQC_VOID_HOOK(HeaderLayout, RefreshHeader(self); TrackObstacle(self))
LQC_VOID_HOOK(SectionWindow, RefreshSection(self))
LQC_VOID_HOOK(SectionLayout, RefreshSection(self))
LQC_VOID_HOOK(SectionClear, RefreshSection(self))
LQC_VOID_HOOK(ToggleSuperview, RefreshToggle(self))
LQC_VOID_HOOK(ToggleWindow, RefreshToggle(self))
LQC_VOID_HOOK(ToggleLayout, RefreshToggle(self))
LQC_VOID_HOOK(GlyphConfigure, if (Exact(self, @"NCToggleControl")) RefreshToggle(self))
LQC_VOID_HOOK(MaterialSuperview, if (ToggleChild(self)) HideVisual(self))
LQC_VOID_HOOK(MaterialWindow, if (ToggleChild(self)) HideVisual(self))
LQC_VOID_HOOK(ListWindow, ObserveList(self))
LQC_VOID_HOOK(ListLayout, ObserveList(self))
LQC_VOID_HOOK(SectionLayoutCollapse, RefreshSection(self))
LQC_VOID_HOOK(SectionLayoutClear, RefreshSection(self))
LQC_VOID_HOOK(ArtworkLayout, PublishArtwork(self))
LQC_VOID_HOOK(ArtworkWindow, PublishArtwork(self))

static void (*OldArtworkDealloc)(__unsafe_unretained id, SEL);
static void ArtworkDealloc(__unsafe_unretained id self, SEL cmd) {
    if (CoverArtwork(self) && RegisterArtwork()) notify_set_state(ArtworkToken, 0);
    OldArtworkDealloc(self, cmd);
}

static void (*OldSectionTrait)(id, SEL, id), (*OldToggleTrait)(id, SEL, id);
static void SectionTrait(id self, SEL cmd, id trait) { OldSectionTrait(self, cmd, trait); RefreshSection(self); QueueSection(self); }
static void ToggleTrait(id self, SEL cmd, id trait) { OldToggleTrait(self, cmd, trait); RefreshToggle(self); QueueSection(self); }
static void (*OldCollapseAction)(id, SEL, id);
static void CollapseAction(id self, SEL cmd, id sender) {
    if (LQCHostEnabled()) LQCTrackMotion();
    OldCollapseAction(self, cmd, sender);
    RefreshSection(self);
}
static void (*OldResetClear)(id, SEL, BOOL);
static void ResetClear(id self, SEL cmd, BOOL animated) { OldResetClear(self, cmd, animated); RefreshSection(self); }
static void (*OldGlyphBackground)(id, SEL, id), (*OldGlyphImage)(id, SEL, id), (*OldToggleStyle)(id, SEL, id);
static void GlyphBackground(id self, SEL cmd, id value) { OldGlyphBackground(self, cmd, value); if (Exact(self, @"NCToggleControl")) RefreshToggle(self); }
static void GlyphImage(id self, SEL cmd, id value) { OldGlyphImage(self, cmd, value); if (Exact(self, @"NCToggleControl")) RefreshToggle(self); }
static void ToggleStyle(id self, SEL cmd, id value) { OldToggleStyle(self, cmd, value); RefreshToggle(self); }

static void (*OldListFrame)(id, SEL, CGRect), (*OldListOffset)(id, SEL, CGPoint);
static void ListFrame(id self, SEL cmd, CGRect frame) {
    if (![objc_getAssociatedObject(self, &ListApplyingKey) boolValue]) frame = LegacyListFrame(self, frame);
    OldListFrame(self, cmd, frame);
    if (LQCHostEnabled()) LQCTrackMotion();
}
static void ListOffset(id self, SEL cmd, CGPoint offset) { OldListOffset(self, cmd, offset); LQCTrackMotion(); }
LQC_VOID_HOOK(StructuredWill, if (!Modern()) QueueLegacyList(Find(((UIViewController *)self).view, @"NCNotificationListView")))
LQC_VOID_HOOK(StructuredDid, if (!Modern()) QueueLegacyList(Find(((UIViewController *)self).view, @"NCNotificationListView")))
#undef LQC_VOID_HOOK

static double (*OldComplicationInstance)(id, SEL), (*OldComplicationClass)(id, SEL);
static double ComplicationInstance(id self, SEL cmd) {
    return OldComplicationInstance(self, cmd) + (ComplicationActive ? ComplicationShift : 0.0);
}
static double ComplicationClass(id self, SEL cmd) {
    return OldComplicationClass(self, cmd) + (ComplicationActive ? ComplicationShift : 0.0);
}

static void (*OldDisplayLayout)(id, SEL);
static void DisplayLayout(id self, SEL cmd) {
    UIView *display = self;
    if (LQCEditorContainsView(display)) {
        OldDisplayLayout(self, cmd);
        return;
    }
    LQCClockState *state = State(Find(display, @"CSProminentTimeView"), NO);
    UIView *row = Get(display, "complicationRowView");
    double top = row ? CGRectGetMinY([row convertRect:row.bounds toView:display]) : NAN;
    double shift = 0.0;
    if (LQCHostEnabled() && [state nativeTimeNeedsHiding] && row.window && !row.hidden &&
        row.alpha > 0.01 && CGRectGetHeight(row.bounds) > 0.0) {
        if (state.complicationRow == row && fabs(top - state.complicationLastTop) < 1.0) top -= state.complicationLayoutShift;
        shift = state.renderedGlyphBottom + 12.0 - top;
    }
    BOOL previous = ComplicationActive;
    double previousShift = ComplicationShift;
    ComplicationActive = YES;
    ComplicationShift = shift;
    OldDisplayLayout(self, cmd);
    double after = row ? CGRectGetMinY([row convertRect:row.bounds toView:display]) : NAN;
    BOOL applied = shift > 0.0 && fabs(after) != INFINITY && fabs(after - (shift + top)) < 1.0;
    ComplicationActive = previous;
    ComplicationShift = previousShift;
    if (state) {
        state.complicationLayoutShift = applied ? shift : 0.0;
        state.complicationRow = row;
        state.complicationLastTop = fabs(after) != INFINITY ? after : 0.0;
        if (LQCHostEnabled() && !state.hasRenderedGlyph) [state scheduleApply:@"complication-layout"];
    }
}

#define LQC_HOOK(C, S, N, T) LQCHookInstance(C, S, (IMP)N, (IMP *)&Old##N, T)

void LQCInstallClockFrontend(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        States = [NSHashTable weakObjectsHashTable];
        Obstacles = [NSHashTable weakObjectsHashTable];
        NotificationRoots = [NSHashTable weakObjectsHashTable];
        SectionControls = [NSHashTable weakObjectsHashTable];
        Visuals = [NSHashTable weakObjectsHashTable];

        if (NSClassFromString(@"MRUArtworkView")) {
            LQC_HOOK("MRUArtworkView", "layoutSubviews", ArtworkLayout, "v@:");
            LQC_HOOK("MRUArtworkView", "didMoveToWindow", ArtworkWindow, "v@:");
            LQC_HOOK("MRUArtworkView", "dealloc", ArtworkDealloc, "v@:");
        }
        if (!LQCIsSpringBoardProcess()) return;

        BackboardSafe = LQCIsSafeModeActive();
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, SafeModeChanged,
            (__bridge CFStringRef)LQCBackboardSafeModeNotification, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        LQCHookClass("CSProminentLayoutController", "complicationElementBoundingTopY", (IMP)ComplicationClass, (IMP *)&OldComplicationClass, "d@:");
        (void)LQCAdaptiveFontStore.shared;

        // CRITICAL: always use queue:nil + async main dispatch (zero synchronous main-queue deadlocks)
        [NSNotificationCenter.defaultCenter addObserverForName:LQCBackdropFilterDidAttachNotification object:nil queue:nil
            usingBlock:^(NSNotification *note) {
                __weak id target = note.object;
                dispatch_async(dispatch_get_main_queue(), ^{
                    for (LQCClockState *state in States.allObjects) {
                        if (state.glassView == target) {
                            [state reassertNativeTimeHidden];
                            break;
                        }
                    }
                });
            }];
        [NSNotificationCenter.defaultCenter addObserverForName:@"LQCPreferencesDidReload" object:nil queue:nil
            usingBlock:^(__unused NSNotification *note) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    Reconcile();
                });
            }];

        LQCHookInstance("_UIAnimatingLabel", "setFont:", (IMP)SetFont, (IMP *)&OldFont, "v@:@");
        LQCHookInstance("_UIAnimatingLabel", "setText:", (IMP)AnimatingText, (IMP *)&OldAnimatingText, "v@:@");
        LQCHookInstance("_UIAnimatingLabel", "setAttributedText:", (IMP)AnimatingAttributed, (IMP *)&OldAnimatingAttributed, "v@:@");
        LQCHookInstance("UILabel", "setAlpha:", (IMP)LabelAlpha, (IMP *)&OldLabelAlpha, "v@:d");
        LQCHookInstance("UILabel", "setText:", (IMP)LabelText, (IMP *)&OldText, "v@:@");
        LQCHookInstance("UILabel", "setAttributedText:", (IMP)LabelAttributed, (IMP *)&OldAttributed, "v@:@");
        LQCHookInstance("SBUILegibilityLabel", "setAlpha:", (IMP)LegibilityAlpha, (IMP *)&OldLegibilityAlpha, "v@:d");

        LQC_HOOK("CSProminentTimeView", "didMoveToWindow", ModernWindow, "v@:");
        LQC_HOOK("CSProminentTimeView", "layoutSubviews", ModernLayout, "v@:");
        LQC_HOOK("CSProminentTimeView", "_updateTimeString", UpdateTime, "v@:");
        LQC_HOOK("CSProminentTimeView", "setDate:", SetDate, "v@:@");
        LQC_HOOK("CSProminentDisplayView", "layoutSubviews", DisplayLayout, "v@:");
        LQC_HOOK("CSProminentLayoutController", "complicationElementBoundingTopY", ComplicationInstance, "d@:");
        LQC_HOOK("SBFLockScreenDateView", "didMoveToWindow", LegacyWindow, "v@:");
        LQC_HOOK("SBFLockScreenDateView", "layoutSubviews", LegacyLayout, "v@:");
        LQC_HOOK("SBFLockScreenDateView", "_updateLabelAlpha", LegacyAlpha, "v@:");
        LQC_HOOK("SBFLockScreenDateView", "_updateLabels", LegacyLabels, "v@:");
        LQC_HOOK("SBFLockScreenDateSubtitleDateView", "didMoveToWindow", SubtitleWindow, "v@:");
        LQC_HOOK("SBFLockScreenDateSubtitleDateView", "layoutSubviews", SubtitleLayout, "v@:");
        LQC_HOOK("PLPlatterView", "didMoveToWindow", PlatterWindow, "v@:");
        LQC_HOOK("PLPlatterView", "layoutSubviews", PlatterLayout, "v@:");
        LQC_HOOK("NCNotificationShortLookView", "didMoveToWindow", ShortWindow, "v@:");
        LQC_HOOK("NCNotificationShortLookView", "layoutSubviews", ShortLayout, "v@:");
        LQC_HOOK("NCNotificationLongLookView", "didMoveToWindow", LongWindow, "v@:");
        LQC_HOOK("NCNotificationLongLookView", "layoutSubviews", LongLayout, "v@:");
        LQC_HOOK("NCNotificationListSectionRevealHintView", "didMoveToWindow", RevealWindow, "v@:");
        LQC_HOOK("NCNotificationListSectionRevealHintView", "layoutSubviews", RevealLayout, "v@:");
        LQC_HOOK("NCNotificationListHeaderTitleView", "didMoveToWindow", HeaderWindow, "v@:");
        LQC_HOOK("NCNotificationListHeaderTitleView", "layoutSubviews", HeaderLayout, "v@:");
        LQC_HOOK("NCNotificationListSectionHeaderView", "traitCollectionDidChange:", SectionTrait, "v@:@");
        LQC_HOOK("NCNotificationListSectionHeaderView", "didMoveToWindow", SectionWindow, "v@:");
        LQC_HOOK("NCNotificationListSectionHeaderView", "layoutSubviews", SectionLayout, "v@:");
        LQC_HOOK("NCNotificationListSectionHeaderView", "_configureClearButtonIfNecessary", SectionClear, "v@:");
        LQC_HOOK("NCNotificationListSectionHeaderView", "resetClearButtonStateAnimated:", ResetClear, "v@:B");
        LQC_HOOK("NCNotificationListSectionHeaderView", "_layoutCollapseButton", SectionLayoutCollapse, "v@:");
        LQC_HOOK("NCNotificationListSectionHeaderView", "_layoutClearButton", SectionLayoutClear, "v@:");
        LQC_HOOK("NCNotificationListSectionHeaderView", "_handleCollapseActionTriggered:", CollapseAction, "v@:@");
        LQC_HOOK("PLGlyphControl", "setBackgroundMaterialView:", GlyphBackground, "v@:@");
        LQC_HOOK("PLGlyphControl", "_configureBackgroundMaterialViewIfNecessary", GlyphConfigure, "v@:");
        LQC_HOOK("PLGlyphControl", "_configureGlyphViewIfNecessaryWithImage:", GlyphImage, "v@:@");
        LQC_HOOK("NCToggleControl", "traitCollectionDidChange:", ToggleTrait, "v@:@");
        LQC_HOOK("NCToggleControl", "didMoveToSuperview", ToggleSuperview, "v@:");
        LQC_HOOK("NCToggleControl", "didMoveToWindow", ToggleWindow, "v@:");
        LQC_HOOK("NCToggleControl", "layoutSubviews", ToggleLayout, "v@:");
        LQC_HOOK("NCToggleControl", "setVisualStyle:", ToggleStyle, "v@:@");
        LQCHookInstance("UIImageView", "setAlpha:", (IMP)ImageAlpha, (IMP *)&OldImageAlpha, "v@:d");
        LQCHookInstance("MTMaterialView", "setAlpha:", (IMP)MaterialAlpha, (IMP *)&OldMaterialAlpha, "v@:d");
        LQC_HOOK("MTMaterialView", "didMoveToSuperview", MaterialSuperview, "v@:");
        LQC_HOOK("MTMaterialView", "didMoveToWindow", MaterialWindow, "v@:");
        LQC_HOOK("NCNotificationListView", "setFrame:", ListFrame, "v@:{CGRect={CGPoint=dd}{CGSize=dd}}");
        LQC_HOOK("NCNotificationListView", "setContentOffset:", ListOffset, "v@:{CGPoint=dd}");
        LQC_HOOK("NCNotificationListView", "didMoveToWindow", ListWindow, "v@:");
        LQC_HOOK("NCNotificationListView", "layoutSubviews", ListLayout, "v@:");
        LQC_HOOK("NCNotificationStructuredListViewController", "viewWillLayoutSubviews", StructuredWill, "v@:");
        LQC_HOOK("NCNotificationStructuredListViewController", "viewDidLayoutSubviews", StructuredDid, "v@:");

        LQCLog(@"Frontend lock screen hooks installed");
    });
}
#undef LQC_HOOK
