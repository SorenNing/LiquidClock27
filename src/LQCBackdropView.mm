#import "LQCBackdropView.h"
#import "LQCRuntime.h"
#import <CoreFoundation/CoreFoundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <notify.h>
#include <unistd.h>
#include <math.h>

NSString * const LQCBackdropFilterDidAttachNotification = @"com.ning.liquidclock/FilterDidAttach";

static NSHashTable<LQCBackdropView *> *gBackdropViews = nil;

static void LQCInstallBackdropParameterObserver(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        int tok = 0;
        notify_register_dispatch("com.ning.liquidclock.glass/ParametersReloaded", &tok, dispatch_get_main_queue(), ^(__unused int t) {
            LQCBackdropReloadParameters();
        });
    });
}

void LQCBackdropReloadParameters(void) {
    NSArray<LQCBackdropView *> *views = gBackdropViews.allObjects;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (LQCBackdropView *view in views) {
        [view reapplyFilterForParameterReload];
    }
    [CATransaction commit];
}

@interface LQCBackdropView () {
    NSString *_groupName;
    BOOL _backdropConfigured;
    BOOL _filterAttached;
    unsigned int _viewId;
    double _appliedScale;
    BOOL _refreshVariant;
    NSString *_lqcFilterType;
}
@end

@implementation LQCBackdropView
@synthesize lqcFilterType = _lqcFilterType;

+ (Class)layerClass {
    return NSClassFromString(@"CABackdropLayer") ?: CALayer.class;
}

- (instancetype)initWithFrame:(CGRect)frame {
    return [self initWithFrame:frame filterType:@"com.ning.liquidclock.glass.clock"];
}

- (instancetype)initWithFrame:(CGRect)frame filterType:(NSString *)filterType {
    if ((self = [super initWithFrame:frame])) {
        _lqcFilterType = [filterType copy] ?: @"com.ning.liquidclock.glass.clock";
        static unsigned int counter = 0;
        _viewId = __atomic_add_fetch(&counter, 1u, __ATOMIC_ACQ_REL);
        static uint32_t salt = 0;
        static dispatch_once_t once;
        dispatch_once(&once, ^{ salt = arc4random(); });
        _groupName = [NSString stringWithFormat:@"com.ning.liquidclock.glass.p%d.%08x.g%u", getpid(), salt, _viewId];

        self.userInteractionEnabled = NO;
        self.backgroundColor = UIColor.clearColor;
        self.opaque = NO;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;

        if (!gBackdropViews) gBackdropViews = [NSHashTable weakObjectsHashTable];
        [gBackdropViews addObject:self];
        LQCInstallBackdropParameterObserver();
        [self applyFilters];
    }
    return self;
}

- (void)dealloc {
    [gBackdropViews removeObject:self];
}

- (NSString *)lqcEffectiveFilterType {
    NSString *base = _lqcFilterType.length ? _lqcFilterType : @"com.ning.liquidclock.glass.clock";
    if (self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark) {
        base = [base stringByAppendingString:@".dark"];
    }
    if (_refreshVariant) {
        base = [base stringByAppendingString:@".refresh"];
    }
    return base;
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self applyFilters];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self applyFilters];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if (previous.userInterfaceStyle != self.traitCollection.userInterfaceStyle) {
        _filterAttached = NO;
        [self applyFilters];
    }
}

- (void)applyFilters {
    CALayer *layer = self.layer;
    @try {
        Class backdropClass = NSClassFromString(@"CABackdropLayer");
        if (!backdropClass || ![layer isKindOfClass:backdropClass]) return;
        if (!_backdropConfigured) {
            [layer setValue:@NO forKey:@"layerUsesCoreImageFilters"];
            [layer setValue:@NO forKey:@"windowServerAware"];
            [layer setValue:_groupName forKey:@"groupName"];
            [layer setValue:@"com.ning.liquidclock.glass" forKey:@"groupNamespace"];
            [layer setValue:@YES forKey:@"ignoresScreenClip"];
            _backdropConfigured = YES;
        }
        double scale = 0.5;
        if (fabs(scale - _appliedScale) > 0.02) {
            [layer setValue:@(scale) forKey:@"scale"];
            _appliedScale = scale;
        }
        NSString *effective = [self lqcEffectiveFilterType];
        NSArray *filters = layer.filters;
        if (_filterAttached && filters.count == 1) {
            NSString *currentType = nil;
            @try { currentType = [filters.firstObject valueForKey:@"type"]; }
            @catch (__unused NSException *e) {}
            if ([currentType isEqualToString:effective]) return;
        }
        Class filterClass = NSClassFromString(@"CAFilter");
        if (!filterClass) return;
        id filter = ((id (*)(id, SEL, id))objc_msgSend)(filterClass, NSSelectorFromString(@"filterWithType:"), effective);
        if (!filter) return;

        if (access("/var/mobile/Library/Accessibility/liquidclock-identity-state.bin", F_OK) == 0) {
            @try { [filter setValue:@1.0 forKey:@"inputRadius"]; }
            @catch (__unused NSException *e) {}
        }
        layer.filters = @[filter];
        _filterAttached = YES;
        [NSNotificationCenter.defaultCenter postNotificationName:LQCBackdropFilterDidAttachNotification object:self];
    } @catch (NSException *exception) {
        LQCLog(@"Backdrop applyFilters exception: %@", exception.reason);
    }
}

- (void)reapplyFilterForParameterReload {
    _refreshVariant = !_refreshVariant;
    _appliedScale = -1.0;
    _filterAttached = NO;
    [self applyFilters];
    [self.layer setNeedsDisplay];
}

- (void)lqcInvalidateFilterContents {
    _refreshVariant = !_refreshVariant;
    _filterAttached = NO;
    [self applyFilters];
    [self.layer setNeedsDisplay];
}

- (BOOL)lqcFilterAttached {
    return _filterAttached;
}

@end
