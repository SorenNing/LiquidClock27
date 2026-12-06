#import "LC27EngineBridge.h"
#import <objc/message.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <notify.h>

static void *gEngineHandle = nullptr;
static BOOL gEngineLoadAttempted = NO;

// Forward declarations
static Class LGEViewClass(void);
static Class LGEConfigClass(void);
static id BuildEngineConfig(const LC27::Config &cfg);

static Class LGEViewClass(void) {
    LC27LoadGlassEngineSDK();
    return NSClassFromString(@"LGEGlassView");
}

static Class LGEConfigClass(void) {
    LC27LoadGlassEngineSDK();
    return NSClassFromString(@"LGEGlassConfiguration");
}

BOOL LC27LoadGlassEngineSDK(void) {
    if (NSClassFromString(@"LGEGlassView")) return YES;
    if (gEngineLoadAttempted) return gEngineHandle != nullptr;
    gEngineLoadAttempted = YES;

    const char *plain = "/usr/lib/libLiquidGlassEngine.dylib";
    using RootFn = const char *(*)(const char *);
    RootFn rootFn = (RootFn)dlsym(RTLD_DEFAULT, "jbroot");

    const char *candidates[5] = {};
    int n = 0;
    if (rootFn) {
        const char *resolved = rootFn(plain);
        if (resolved && resolved[0]) candidates[n++] = resolved;
    }
    candidates[n++] = "/var/jb/usr/lib/libLiquidGlassEngine.dylib";
    candidates[n++] = "/usr/lib/libLiquidGlassEngine.dylib";
    candidates[n++] = "libLiquidGlassEngine.dylib";

    for (int i = 0; i < n; ++i) {
        void *h = dlopen(candidates[i], RTLD_NOW | RTLD_GLOBAL);
        if (h) {
            gEngineHandle = h;
            return YES;
        }
    }
    return NO;
}

BOOL LC27IsGlassEngineReady(void) {
    Class cls = LGEViewClass();
    if (!cls) return NO;
    SEL sel = sel_registerName("isEngineAvailable");
    if (![cls respondsToSelector:sel]) return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)((id)cls, sel);
}

NSString *LC27GlassEngineStatusDescription(void) {
    if (!LC27LoadGlassEngineSDK()) {
        return @"未安装 LiquidGlassEngine";
    }
    Class cls = LGEViewClass();
    SEL statusSel = sel_registerName("backendStatus");
    if (!cls || ![cls respondsToSelector:statusSel]) {
        return @"SDK 版本不匹配";
    }
    uint32_t code = ((uint32_t (*)(id, SEL))objc_msgSend)((id)cls, statusSel);
    switch (code) {
        case 1:  return @"已连接独立引擎 (低功耗 GPU)";
        case 2:  return @"引擎处于安全模式";
        case 3:  return @"引擎已在设置中关闭";
        default: return @"引擎未就绪（需重启用户空间）";
    }
}

static id BuildEngineConfig(const LC27::Config &cfg) {
    Class cfgCls = LGEConfigClass();
    if (!cfgCls) return nil;
    SEL factory = sel_registerName("customPathConfiguration");
    id obj = [cfgCls respondsToSelector:factory]
        ? ((id (*)(id, SEL))objc_msgSend)((id)cfgCls, factory)
        : [cfgCls new];
    if (!obj) return nil;

    @try {
        [obj setValue:@(16.0) forKey:@"bezelWidth"];
        [obj setValue:@(18.0) forKey:@"glassThickness"];
        [obj setValue:@(cfg.refraction) forKey:@"refractionScale"];
        [obj setValue:@(cfg.dispersion ? 1.25 : 0.0) forKey:@"dispersionStrength"];
        [obj setValue:@(cfg.clarity) forKey:@"clarityBoost"];
        [obj setValue:@(1.15) forKey:@"rimGlowStrength"];
        [obj setValue:@(1.00) forKey:@"rimShadeStrength"];
        [obj setValue:@(0.5) forKey:@"backdropScale"];
        if (cfg.colorMode == LC27::ColorSolid) {
            UIColor *tint = [LC27ColorFromRGB(cfg.customRGB) colorWithAlphaComponent:0.42];
            [obj setValue:tint forKey:@"lightTintColor"];
            [obj setValue:tint forKey:@"darkTintColor"];
        } else {
            [obj setValue:[UIColor colorWithRed:0.96 green:0.97 blue:1.0 alpha:0.10] forKey:@"lightTintColor"];
            [obj setValue:[UIColor colorWithRed:0.10 green:0.11 blue:0.14 alpha:0.12] forKey:@"darkTintColor"];
        }
    } @catch (__unused NSException *e) {}
    return obj;
}

UIView *LC27CreateEngineGlassView(CGRect frame, const LC27::Config &cfg) {
    Class viewCls = LGEViewClass();
    if (!viewCls) return nil;
    id engCfg = BuildEngineConfig(cfg);
    if (!engCfg) return nil;
    SEL initSel = sel_registerName("initWithFrame:configuration:");
    if (![viewCls instancesRespondToSelector:initSel]) return nil;
    UIView *v = ((UIView *(*)(id, SEL, CGRect, id))objc_msgSend)([viewCls alloc], initSel, frame, engCfg);
    if (v) {
        @try { [v setValue:@NO forKey:@"fallbackBlurWhenUnavailable"]; }
        @catch (__unused NSException *e) {}
        v.userInteractionEnabled = NO;
    }
    return v;
}

void LC27ApplyEngineGlassConfig(UIView *glassView, const LC27::Config &cfg) {
    if (!glassView) return;
    id engCfg = BuildEngineConfig(cfg);
    if (!engCfg) return;
    @try {
        [glassView setValue:engCfg forKey:@"configuration"];
    } @catch (__unused NSException *e) {}
}

BOOL LC27UpdateEngineGlassPath(UIView *glassView, CGPathRef path) {
    if (!glassView) return NO;
    SEL sel = sel_registerName("setCustomShapePath:");
    if (![glassView respondsToSelector:sel]) return NO;
    return ((BOOL (*)(id, SEL, CGPathRef))objc_msgSend)(glassView, sel, path);
}

void LC27RefreshEngineGlassView(UIView *glassView) {
    if (!glassView) return;
    SEL sel = sel_registerName("refreshGlassFilter");
    if ([glassView respondsToSelector:sel]) {
        ((void (*)(id, SEL))objc_msgSend)(glassView, sel);
    }
}
