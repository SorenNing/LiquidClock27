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
static NSHashTable<UIView *> *gTimeHosts = nil;
static NSHashTable<UIView *> *gNotifLists = nil;
static BOOL gThrottledRefreshPending = NO;
static CFTimeInterval gLastRefreshTime = 0.0;

static IMP gOrigTimeLayout = nullptr;
static IMP gOrigTimeWindow = nullptr;
static IMP gOrigTimeUpdate = nullptr;
static IMP gOrigTimeDate = nullptr;
static IMP gOrigNotifLayout = nullptr;
static IMP gOrigNotifOffset = nullptr;

// Forward declarations (C99 rule)
static UILabel *FindPrimaryTimeLabel(UIView *host);
static UIView *FindLockScreenContainer(UIView *host);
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

BOOL LC27HookMethod(const char *className, const char *selectorName, IMP replacement, IMP *outOrig) {
    if (!className || !selectorName || !replacement || !outOrig) return NO;
    if (*outOrig) return YES; // One-time hook guard prevents infinite self-recursion
    Class cls = objc_getClass(className);
    if (!cls) return NO;
    SEL sel = sel_registerName(selectorName);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    *outOrig = method_setImplementation(m, replacement);
    return *outOrig != nullptr;
}

static UILabel *FindPrimaryTimeLabel(UIView *host) {
    if (!host) return nil;
    SEL textLabelSel = sel_registerName("textLabel");
    if ([host respondsToSelector:textLabelSel]) {
        id lbl = ((id (*)(id, SEL))objc_msgSend)(host, textLabelSel);
        if ([lbl isKindOfClass:UILabel.class]) return (UILabel *)lbl;
    }
    UILabel *best = nil;
    double bestScore = -1.0;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:host];
    for (NSUInteger visited = 0; stack.count && visited < 48; ++visited) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        if ([v isKindOfClass:UILabel.class]) {
            UILabel *l = (UILabel *)v;
            NSString *txt = l.text.length ? l.text : l.attributedText.string;
            if (txt.length && [txt rangeOfString:@":"].location != NSNotFound) {
                double sc = l.font.pointSize;
                if (sc > bestScore) { bestScore = sc; best = l; }
            }
        }
        for (UIView *sub in v.subviews) [stack addObject:sub];
    }
    return best;
}

static UIView *FindLockScreenContainer(UIView *host) {
    UIView *fallback = host.superview ?: host;
    for (UIView *v = host.superview; v; v = v.superview) {
        NSString *cls = NSStringFromClass(v.class);
        if ([cls isEqualToString:@"CSProminentDisplayView"]) return v;
        if ([cls isEqualToString:@"CSCoverSheetView"]) fallback = v;
    }
    return fallback;
}

static double ComputeNearestNotifTop(UIView *container, double anchorTopY) {
    if (!container.window || !gNotifLists.count) return DBL_MAX;
    double nearest = DBL_MAX;
    for (UIView *list in gNotifLists.allObjects) {
        if (list.window != container.window || list.hidden || list.alpha < 0.02) continue;
        // Scan only immediate visible cells/platters (bounded to 24 nodes, zero deep 1500-node crawl)
        NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:list];
        for (NSUInteger visited = 0; stack.count && visited < 24; ++visited) {
            UIView *v = stack.lastObject;
            [stack removeLastObject];
            if ([v isKindOfClass:UICollectionView.class]) {
                for (UIView *cell in ((UICollectionView *)v).visibleCells) {
                    if (cell.hidden || cell.alpha < 0.02) continue;
                    CGRect r = [cell convertRect:cell.bounds toView:container];
                    if (CGRectGetHeight(r) > 20.0 && CGRectGetMinY(r) > anchorTopY + 32.0) {
                        nearest = fmin(nearest, CGRectGetMinY(r));
                    }
                }
                continue;
            }
            NSString *cn = NSStringFromClass(v.class);
            if ([cn containsString:@"ShortLookView"] || [cn containsString:@"PlatterView"]) {
                if (!v.hidden && v.alpha >= 0.02) {
                    CGRect r = [v convertRect:v.bounds toView:container];
                    if (CGRectGetHeight(r) > 20.0 && CGRectGetMinY(r) > anchorTopY + 32.0) {
                        nearest = fmin(nearest, CGRectGetMinY(r));
                    }
                }
                continue;
            }
            for (UIView *sub in v.subviews) [stack addObject:sub];
        }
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
    UILabel *lbl = FindPrimaryTimeLabel(host);
    NSNumber *savedAlpha = objc_getAssociatedObject(host, &kLC27HostSavedAlphaKey);
    if (lbl && savedAlpha) {
        lbl.alpha = savedAlpha.doubleValue;
    }
}

static void ApplyHostClock(UIView *host) {
    if (!host || !host.window) return;
    if (LC27IsViewManagedByEditor(host)) return;

    LC27::Config cfg = LC27CurrentConfig();
    if (!cfg.enabled) {
        RestoreHostClock(host);
        return;
    }

    UILabel *label = FindPrimaryTimeLabel(host);
    NSString *text = label.text.length ? label.text : label.attributedText.string;
    if (!label || !text.length) return;

    UIView *container = FindLockScreenContainer(host);
    if (!container || CGRectIsEmpty(container.bounds)) return;

    LC27ClockView *clockView = objc_getAssociatedObject(host, &kLC27HostClockViewKey);
    if (!clockView) {
        clockView = [[LC27ClockView alloc] initWithFrame:CGRectZero];
        objc_setAssociatedObject(host, &kLC27HostClockViewKey, clockView, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (clockView.superview != container) {
        [clockView removeFromSuperview];
        [container addSubview:clockView];
    }

    if (!objc_getAssociatedObject(host, &kLC27HostSavedAlphaKey)) {
        objc_setAssociatedObject(host, &kLC27HostSavedAlphaKey, @(label.alpha > 0.01 ? label.alpha : 1.0), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    CGRect anchor = [host convertRect:host.bounds toView:container];
    double availH = DBL_MAX;
    if (cfg.adaptiveAvoid) {
        double notifTop = ComputeNearestNotifTop(container, CGRectGetMinY(anchor));
        if (std::isfinite(notifTop) && notifTop < 1e8) {
            availH = fmax(notifTop - CGRectGetMinY(anchor) - 18.0, 56.0);
        }
    }

    double basePt = (label.font.pointSize > 16.0) ? label.font.pointSize : 96.0;
    [clockView renderTimeText:text
                basePointSize:basePt
                  anchorFrame:anchor
              containerBounds:container.bounds
              availableHeight:availH
                       config:cfg];

    label.alpha = 0.0;
}

static void ScheduleThrottledRefresh(void) {
    if (gThrottledRefreshPending) return;
    gThrottledRefreshPending = YES;
    CFTimeInterval now = CACurrentMediaTime();
    CFTimeInterval delay = (now - gLastRefreshTime < 0.032) ? 0.032 : 0.0; // Max ~30Hz during scroll, 0Hz idle
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * 1e9)), dispatch_get_main_queue(), ^{
        gThrottledRefreshPending = NO;
        gLastRefreshTime = CACurrentMediaTime();
        LC27RefreshAllLockScreenClocks();
    });
}

static void HookedTimeLayout(id self, SEL cmd) {
    ((void (*)(id, SEL))gOrigTimeLayout)(self, cmd);
    if (![self isKindOfClass:UIView.class]) return;
    UIView *v = (UIView *)self;
    if (v.window) {
        [gTimeHosts addObject:v];
        ApplyHostClock(v);
    }
}

static void HookedTimeWindow(id self, SEL cmd) {
    ((void (*)(id, SEL))gOrigTimeWindow)(self, cmd);
    if (![self isKindOfClass:UIView.class]) return;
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
    if ([self isKindOfClass:UIView.class] && ((UIView *)self).window) {
        [gTimeHosts addObject:(UIView *)self];
        ApplyHostClock((UIView *)self);
    }
}

static void HookedTimeDate(id self, SEL cmd, id date) {
    ((void (*)(id, SEL, id))gOrigTimeDate)(self, cmd, date);
    if ([self isKindOfClass:UIView.class] && ((UIView *)self).window) {
        [gTimeHosts addObject:(UIView *)self];
        ApplyHostClock((UIView *)self);
    }
}

static void HookedNotifLayout(id self, SEL cmd) {
    ((void (*)(id, SEL))gOrigNotifLayout)(self, cmd);
    if ([self isKindOfClass:UIView.class] && ((UIView *)self).window) {
        [gNotifLists addObject:(UIView *)self];
        ScheduleThrottledRefresh();
    }
}

static void HookedNotifOffset(id self, SEL cmd, CGPoint offset) {
    ((void (*)(id, SEL, CGPoint))gOrigNotifOffset)(self, cmd, offset);
    if ([self isKindOfClass:UIView.class] && ((UIView *)self).window) {
        [gNotifLists addObject:(UIView *)self];
        ScheduleThrottledRefresh();
    }
}

void LC27RefreshAllLockScreenClocks(void) {
    for (UIView *host in gTimeHosts.allObjects) {
        if (host.window) ApplyHostClock(host);
    }
}

void LC27InstallLockScreenHooks(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (!LC27IsSpringBoard()) return;
        gTimeHosts = [NSHashTable weakObjectsHashTable];
        gNotifLists = [NSHashTable weakObjectsHashTable];

        LC27HookMethod("CSProminentTimeView", "layoutSubviews", (IMP)&HookedTimeLayout, &gOrigTimeLayout);
        LC27HookMethod("CSProminentTimeView", "didMoveToWindow", (IMP)&HookedTimeWindow, &gOrigTimeWindow);
        LC27HookMethod("CSProminentTimeView", "_updateTimeString", (IMP)&HookedTimeUpdate, &gOrigTimeUpdate);
        LC27HookMethod("CSProminentTimeView", "setDate:", (IMP)&HookedTimeDate, &gOrigTimeDate);
        LC27HookMethod("NCNotificationListView", "layoutSubviews", (IMP)&HookedNotifLayout, &gOrigNotifLayout);
        LC27HookMethod("NCNotificationListView", "setContentOffset:", (IMP)&HookedNotifOffset, &gOrigNotifOffset);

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
