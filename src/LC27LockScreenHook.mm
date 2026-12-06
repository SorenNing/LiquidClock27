#import "LC27LockScreenHook.h"
#import "LC27ClockView.h"
#import "LC27Config.h"
#import "LC27EditorHandle.h"
#import <objc/message.h>
#import <objc/runtime.h>
#include <math.h>
#include <float.h>

static char kLC27HostClockViewKey;
static char kLC27HostSavedAlphaKey;
static char kLC27HostSavedHiddenViewsKey;
static NSHashTable<UIView *> *gTimeHosts = nil;
static NSHashTable<UIView *> *gNotifLists = nil;
static NSHashTable<UIView *> *gNotifHeaders = nil;
static BOOL gThrottledRefreshPending = NO;
static CFTimeInterval gLastRefreshTime = 0.0;

static IMP gOrigTimeLayout = nullptr;
static IMP gOrigTimeWindow = nullptr;
static IMP gOrigTimeUpdate = nullptr;
static IMP gOrigTimeDate = nullptr;
static IMP gOrigNotifLayout = nullptr;
static IMP gOrigNotifOffset = nullptr;
static IMP gOrigHeaderLayout = nullptr;

// Forward declarations (C99 rule)
static BOOL IsKindOfNamedClass(id obj, const char *name);
static BOOL LooksLikeLockScreenTimeText(NSString *text);
static UIView *FindLockScreenContainer(UIView *host);
static UIView *FindCoverSheetAncestor(UIView *view);
static UILabel *FindPrimaryTimeLabel(UIView *host);
static void SetNativeTimeHidden(UIView *host, UILabel *label, BOOL hidden);
static double ComputeNearestNotifTop(UIView *container, double anchorTopY);
static void ApplyHostClock(UIView *host);
static void RestoreHostClock(UIView *host);
static void ScheduleThrottledRefresh(void);
static void HookedTimeLayout(id self, SEL cmd);
static void HookedTimeWindow(id self, SEL cmd);
static void HookedTimeUpdate(id self, SEL cmd);
static void HookedTimeDate(id self, SEL cmd, id date);
static void HookedNotifLayout(id self, SEL cmd);
static void HookedNotifOffset(id self, SEL cmd, CGPoint offset);
static void HookedHeaderLayout(id self, SEL cmd);

/// Subclass-safe method hook: ALWAYS uses class_addMethod first so inherited superclass
/// implementations (like UIView -didMoveToWindow or UIScrollView -setContentOffset:) are NEVER mutated!
BOOL LC27HookMethod(const char *className, const char *selectorName, IMP replacement, IMP *outOrig) {
    if (!className || !selectorName || !replacement || !outOrig) return NO;
    if (*outOrig) return YES; // One-time hook guard prevents infinite self-recursion
    Class cls = objc_getClass(className);
    if (!cls) return NO;
    SEL sel = sel_registerName(selectorName);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    IMP origImp = method_getImplementation(m);
    const char *types = method_getTypeEncoding(m);
    if (!origImp || !types) return NO;

    // If cls did not override sel, attach our IMP strictly to cls only; keep superclass untouched.
    if (class_addMethod(cls, sel, replacement, types)) {
        *outOrig = origImp;
        return YES;
    }
    *outOrig = method_setImplementation(m, replacement);
    return *outOrig != nullptr;
}

static BOOL IsKindOfNamedClass(id obj, const char *name) {
    if (!obj || !name) return NO;
    Class cls = objc_getClass(name);
    return cls && [obj isKindOfClass:cls];
}

static BOOL LooksLikeLockScreenTimeText(NSString *text) {
    if (!text.length || text.length > 8) return NO;
    // Must contain exactly one ':' (HH:MM) and only digits/colon — rejects status bar HH:MM:SS, dates, weekdays
    NSUInteger colonCount = 0;
    NSUInteger digitCount = 0;
    for (NSUInteger i = 0; i < text.length; ++i) {
        unichar ch = [text characterAtIndex:i];
        if (ch == ':') {
            ++colonCount;
        } else if (ch >= '0' && ch <= '9') {
            ++digitCount;
        } else {
            return NO;
        }
    }
    return colonCount == 1 && digitCount >= 3 && digitCount <= 4;
}

static UIView *FindCoverSheetAncestor(UIView *view) {
    for (UIView *v = view; v; v = v.superview) {
        if ([NSStringFromClass(v.class) isEqualToString:@"CSCoverSheetView"]) return v;
    }
    return nil;
}

static UIView *FindLockScreenContainer(UIView *host) {
    if (!host) return nil;
    UIView *coverSheet = nil;
    for (UIView *v = host.superview; v; v = v.superview) {
        NSString *cls = NSStringFromClass(v.class);
        if ([cls isEqualToString:@"CSProminentDisplayView"]) return v;
        if ([cls isEqualToString:@"CSCoverSheetView"]) coverSheet = v;
    }
    // Strictly require lock screen ancestry; NEVER attach to status bar or home screen windows!
    return coverSheet;
}

static UILabel *FindPrimaryTimeLabel(UIView *host) {
    if (!host) return nil;
    SEL textLabelSel = sel_registerName("textLabel");
    if ([host respondsToSelector:textLabelSel]) {
        id lbl = ((id (*)(id, SEL))objc_msgSend)(host, textLabelSel);
        if ([lbl isKindOfClass:UILabel.class]) {
            UILabel *l = (UILabel *)lbl;
            NSString *txt = l.text.length ? l.text : l.attributedText.string;
            if (LooksLikeLockScreenTimeText(txt)) return l;
        }
    }
    UILabel *best = nil;
    double bestScore = -1.0;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:host];
    for (NSUInteger visited = 0; stack.count && visited < 32; ++visited) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        if ([v isKindOfClass:UILabel.class]) {
            UILabel *l = (UILabel *)v;
            NSString *txt = l.text.length ? l.text : l.attributedText.string;
            if (LooksLikeLockScreenTimeText(txt)) {
                double sc = l.font.pointSize;
                if (sc > bestScore) { bestScore = sc; best = l; }
            }
        }
        for (UIView *sub in v.subviews) [stack addObject:sub];
    }
    return best;
}

static void SetNativeTimeHidden(UIView *host, UILabel *label, BOOL hidden) {
    if (!host) return;
    if (hidden) {
        if (label) {
            if (!objc_getAssociatedObject(host, &kLC27HostSavedAlphaKey)) {
                objc_setAssociatedObject(host, &kLC27HostSavedAlphaKey,
                                         @(label.alpha > 0.01 ? label.alpha : 1.0),
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            label.alpha = 0.0;
        }
        // Also hide SBUILegibilityLabel / sibling native time wrapper views inside host to eliminate ghosting
        NSMutableArray<UIView *> *hiddenViews = [NSMutableArray array];
        for (UIView *sub in host.subviews) {
            if ([sub isKindOfClass:LC27ClockView.class]) continue;
            if (!sub.hidden || sub.alpha > 0.001) {
                sub.alpha = 0.0;
                [hiddenViews addObject:sub];
            }
        }
        if (hiddenViews.count) {
            objc_setAssociatedObject(host, &kLC27HostSavedHiddenViewsKey, hiddenViews, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    } else {
        NSNumber *savedAlpha = objc_getAssociatedObject(host, &kLC27HostSavedAlphaKey);
        if (label) {
            label.alpha = savedAlpha ? savedAlpha.doubleValue : 1.0;
        }
        NSArray<UIView *> *hiddenViews = objc_getAssociatedObject(host, &kLC27HostSavedHiddenViewsKey);
        for (UIView *sub in hiddenViews) {
            sub.alpha = 1.0;
        }
        objc_setAssociatedObject(host, &kLC27HostSavedAlphaKey, nil, OBJC_ASSOCIATION_ASSIGN);
        objc_setAssociatedObject(host, &kLC27HostSavedHiddenViewsKey, nil, OBJC_ASSOCIATION_ASSIGN);
    }
}

static double ComputeNearestNotifTop(UIView *container, double anchorTopY) {
    if (!container.window) return DBL_MAX;
    double nearest = DBL_MAX;
    const double minCheckY = anchorTopY + 48.0;
    const double maxCheckY = fmax(CGRectGetHeight(container.bounds), CGRectGetHeight(container.window.bounds));

    auto considerView = [&](UIView *v) {
        if (!v || v.window != container.window || v.hidden || v.alpha < 0.02) return;
        CALayer *live = v.layer.presentationLayer ?: v.layer;
        if (live.hidden || live.opacity < 0.02f) return;
        CGRect r = [v convertRect:v.bounds toView:container];
        if (CGRectIsNull(r) || CGRectIsEmpty(r) || CGRectGetHeight(r) < 16.0) return;
        double topY = CGRectGetMinY(r);
        if (topY > minCheckY && topY < maxCheckY) {
            nearest = fmin(nearest, topY);
        }
    };

    auto scanSubtree = [&](UIView *root, NSUInteger limit) {
        if (!root || root.window != container.window || root.hidden || root.alpha < 0.02) return;
        NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:root];
        for (NSUInteger visited = 0; stack.count && visited < limit; ++visited) {
            UIView *v = stack.lastObject;
            [stack removeLastObject];
            if ([v isKindOfClass:LC27ClockView.class]) continue;
            if ([v isKindOfClass:UICollectionView.class]) {
                for (UIView *cell in ((UICollectionView *)v).visibleCells) {
                    considerView(cell);
                }
            }
            NSString *cn = NSStringFromClass(v.class);
            if ([cn containsString:@"HeaderTitleView"] ||
                [cn containsString:@"SectionHeaderView"] ||
                [cn containsString:@"NCToggleControl"] ||
                [cn containsString:@"ShortLookView"] ||
                [cn containsString:@"LongLookView"] ||
                [cn containsString:@"PlatterView"] ||
                [cn containsString:@"NotificationListCell"]) {
                considerView(v);
                continue;
            }
            for (UIView *sub in v.subviews) [stack addObject:sub];
        }
    };

    // 1. Check tracked "Notification Center" section headers & clear button rows first
    for (UIView *hdr in gNotifHeaders.allObjects) {
        considerView(hdr);
    }

    // 2. Check visible notification platters / cells / headers inside notification lists
    for (UIView *list in gNotifLists.allObjects) {
        scanSubtree(list, 80);
    }

    // 3. First-render fallback: if hooks haven't collected a list yet, scan CSCoverSheetView bounded to 140 nodes
    if (!std::isfinite(nearest) || nearest > 1e8) {
        UIView *cover = FindCoverSheetAncestor(container);
        if (cover) scanSubtree(cover, 140);
    }
    return nearest;
}

static void RestoreHostClock(UIView *host) {
    if (!host) return;
    LC27ClockView *clockView = objc_getAssociatedObject(host, &kLC27HostClockViewKey);
    if (clockView) {
        [clockView clearPresentation];
        [clockView removeFromSuperview];
        objc_setAssociatedObject(host, &kLC27HostClockViewKey, nil, OBJC_ASSOCIATION_ASSIGN);
    }
    SetNativeTimeHidden(host, FindPrimaryTimeLabel(host), NO);
}

static void ApplyHostClock(UIView *host) {
    if (!host || !host.window || !IsKindOfNamedClass(host, "CSProminentTimeView")) return;
    if (LC27IsViewManagedByEditor(host)) return;

    // Must be inside genuine Lock Screen container (CSProminentDisplayView / CSCoverSheetView)
    UIView *container = FindLockScreenContainer(host);
    if (!container || CGRectIsEmpty(container.bounds)) {
        RestoreHostClock(host);
        return;
    }

    LC27::Config cfg = LC27CurrentConfig();
    if (!cfg.enabled) {
        RestoreHostClock(host);
        return;
    }

    UILabel *label = FindPrimaryTimeLabel(host);
    NSString *text = label.text.length ? label.text : label.attributedText.string;
    if (!label || !LooksLikeLockScreenTimeText(text)) return;

    // Ensure at most one LC27ClockView exists in the same container (eliminates double-overlay ghosting)
    LC27ClockView *clockView = objc_getAssociatedObject(host, &kLC27HostClockViewKey);
    for (UIView *sub in [container.subviews copy]) {
        if ([sub isKindOfClass:LC27ClockView.class] && sub != clockView) {
            [(LC27ClockView *)sub clearPresentation];
            [sub removeFromSuperview];
        }
    }
    if (!clockView) {
        clockView = [[LC27ClockView alloc] initWithFrame:CGRectZero];
        objc_setAssociatedObject(host, &kLC27HostClockViewKey, clockView, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (clockView.superview != container) {
        [clockView removeFromSuperview];
        [container addSubview:clockView];
    }

    // Use the exact native time label's visual top inside container so date/subtitle above is never covered
    CGRect anchor = [label convertRect:label.bounds toView:container];
    if (CGRectIsEmpty(anchor)) {
        anchor = [host convertRect:host.bounds toView:container];
    }
    if (container.window) {
        CGRect anchorInWin = [container convertRect:anchor toView:container.window];
        if (CGRectGetMinY(anchorInWin) < 96.0) {
            anchor.origin.y += (CGFloat)(96.0 - CGRectGetMinY(anchorInWin));
        }
    }

    double availH = DBL_MAX;
    if (cfg.adaptiveAvoid) {
        double notifTop = ComputeNearestNotifTop(container, CGRectGetMinY(anchor));
        if (std::isfinite(notifTop) && notifTop < 1e8) {
            availH = fmax(notifTop - CGRectGetMinY(anchor) - 22.0, 56.0);
        }
    }

    double basePt = (label.font.pointSize > 16.0) ? label.font.pointSize : 96.0;
    [clockView renderTimeText:text
                basePointSize:basePt
                  anchorFrame:anchor
              containerBounds:container.bounds
              availableHeight:availH
                       config:cfg];

    SetNativeTimeHidden(host, label, YES);
}

static void ScheduleThrottledRefresh(void) {
    if (gThrottledRefreshPending) return;
    gThrottledRefreshPending = YES;
    CFTimeInterval now = CACurrentMediaTime();
    CFTimeInterval delay = (now - gLastRefreshTime < 0.032) ? 0.032 : 0.0;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * 1e9)), dispatch_get_main_queue(), ^{
        gThrottledRefreshPending = NO;
        gLastRefreshTime = CACurrentMediaTime();
        LC27RefreshAllLockScreenClocks();
    });
}

static void HookedTimeLayout(id self, SEL cmd) {
    ((void (*)(id, SEL))gOrigTimeLayout)(self, cmd);
    if (!IsKindOfNamedClass(self, "CSProminentTimeView")) return;
    UIView *v = (UIView *)self;
    if (v.window) {
        [gTimeHosts addObject:v];
        ApplyHostClock(v);
    }
}

static void HookedTimeWindow(id self, SEL cmd) {
    ((void (*)(id, SEL))gOrigTimeWindow)(self, cmd);
    if (!IsKindOfNamedClass(self, "CSProminentTimeView")) return;
    UIView *v = (UIView *)self;
    if (v.window) {
        [gTimeHosts addObject:v];
        ScheduleThrottledRefresh();
    } else {
        RestoreHostClock(v);
    }
}

static void HookedTimeUpdate(id self, SEL cmd) {
    ((void (*)(id, SEL))gOrigTimeUpdate)(self, cmd);
    if (!IsKindOfNamedClass(self, "CSProminentTimeView")) return;
    UIView *v = (UIView *)self;
    if (v.window) {
        [gTimeHosts addObject:v];
        ApplyHostClock(v);
    }
}

static void HookedTimeDate(id self, SEL cmd, id date) {
    ((void (*)(id, SEL, id))gOrigTimeDate)(self, cmd, date);
    if (!IsKindOfNamedClass(self, "CSProminentTimeView")) return;
    UIView *v = (UIView *)self;
    if (v.window) {
        [gTimeHosts addObject:v];
        ApplyHostClock(v);
    }
}

static void HookedNotifLayout(id self, SEL cmd) {
    ((void (*)(id, SEL))gOrigNotifLayout)(self, cmd);
    if (!IsKindOfNamedClass(self, "NCNotificationListView")) return;
    UIView *v = (UIView *)self;
    if (v.window) {
        [gNotifLists addObject:v];
        ScheduleThrottledRefresh();
    }
}

static void HookedNotifOffset(id self, SEL cmd, CGPoint offset) {
    ((void (*)(id, SEL, CGPoint))gOrigNotifOffset)(self, cmd, offset);
    if (!IsKindOfNamedClass(self, "NCNotificationListView")) return;
    UIView *v = (UIView *)self;
    if (v.window) {
        [gNotifLists addObject:v];
        ScheduleThrottledRefresh();
    }
}

static void HookedHeaderLayout(id self, SEL cmd) {
    ((void (*)(id, SEL))gOrigHeaderLayout)(self, cmd);
    if (![self isKindOfClass:UIView.class]) return;
    UIView *v = (UIView *)self;
    if (v.window) {
        [gNotifHeaders addObject:v];
        ScheduleThrottledRefresh();
    }
}

void LC27RefreshAllLockScreenClocks(void) {
    for (UIView *host in gTimeHosts.allObjects) {
        if (host.window && IsKindOfNamedClass(host, "CSProminentTimeView")) {
            ApplyHostClock(host);
        }
    }
}

void LC27InstallLockScreenHooks(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (!LC27IsSpringBoard()) return;
        gTimeHosts = [NSHashTable weakObjectsHashTable];
        gNotifLists = [NSHashTable weakObjectsHashTable];
        gNotifHeaders = [NSHashTable weakObjectsHashTable];

        LC27HookMethod("CSProminentTimeView", "layoutSubviews", (IMP)&HookedTimeLayout, &gOrigTimeLayout);
        LC27HookMethod("CSProminentTimeView", "didMoveToWindow", (IMP)&HookedTimeWindow, &gOrigTimeWindow);
        LC27HookMethod("CSProminentTimeView", "_updateTimeString", (IMP)&HookedTimeUpdate, &gOrigTimeUpdate);
        LC27HookMethod("CSProminentTimeView", "setDate:", (IMP)&HookedTimeDate, &gOrigTimeDate);
        LC27HookMethod("NCNotificationListView", "layoutSubviews", (IMP)&HookedNotifLayout, &gOrigNotifLayout);
        LC27HookMethod("NCNotificationListView", "setContentOffset:", (IMP)&HookedNotifOffset, &gOrigNotifOffset);
        LC27HookMethod("NCNotificationListSectionHeaderView", "layoutSubviews", (IMP)&HookedHeaderLayout, &gOrigHeaderLayout);

        [NSNotificationCenter.defaultCenter addObserverForName:LC27ConfigDidChangeNotification
                                                        object:nil
                                                         queue:nil
                                                    usingBlock:^(__unused NSNotification *note) {
            dispatch_async(dispatch_get_main_queue(), ^{
                LC27RefreshAllLockScreenClocks();
            });
        }];
    });
}
