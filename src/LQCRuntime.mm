#import "LQCRuntime.h"
#import <CoreFoundation/CoreFoundation.h>
#import <dispatch/dispatch.h>
#import <os/lock.h>
#include <dlfcn.h>
#include <notify.h>
#include <objc/message.h>
#include <sys/sysctl.h>
#include <sys/stat.h>
#include <math.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

NSString * const LQCPreferenceDomain = @"com.ning.liquidclock";
NSString * const LQCPrefsChangedNotification = @"com.ning.liquidclock/ReloadPrefs";
NSString * const LQCStateUpdatedNotification = @"com.ning.liquidclock/StateUpdated";
NSString * const LQCEditorCommitNotification = @"com.ning.liquidclock/CommitGeometry";
NSString * const LQCBackboardSafeModeNotification = @"com.ning.liquidclock.glass/BackboarddSafeMode";

static NSString * const LQCGuardPath = @"/var/mobile/Library/Accessibility/liquidclock-backboardd-guard.bin";
static const char * const LQCMainStateSlotName = "com.ning.liquidclock/MainState";
static const char * const LQCColorSlotName = "com.ning.liquidclock/ColorSlot";
static const char * const LQCRainbow01SlotName = "com.ning.liquidclock/Rainbow01";
static const char * const LQCRainbow23SlotName = "com.ning.liquidclock/Rainbow23";
static const char * const LQCCommitSlotName = "com.ning.liquidclock/CommitState";

static os_unfair_lock gRuntimeLock = OS_UNFAIR_LOCK_INIT;
static os_unfair_lock gHookLock = OS_UNFAIR_LOCK_INIT;
static NSDictionary<NSString *, id> *gCachedPrefs = nil;
static NSDictionary<NSString *, id> *gMirrorPrefs = nil;
static NSMutableSet<NSString *> *gHookedKeys = nil;

static int gMainStateToken = -1;
static int gColorSlotToken = -1;
static int gRainbow01Token = -1;
static int gRainbow23Token = -1;
static int gCommitToken = -1;
static uint8_t gStateSeq = 0;
static uint8_t gCommitSeq = 0;
static int gLastCommittedSeq = -1;
static BOOL gInitialized = NO;

typedef void (*LQCHookFn)(Class, SEL, IMP, IMP *);
static LQCHookFn gHookMessageEx = nullptr;
static BOOL gHookBackendLoaded = NO;

// Forward declarations (every static function declared before first call)
static NSDictionary<NSString *, id> *LQCDefaultPreferencesMap(void);
static NSString *LQCPreferencesFilePath(void);
static NSDictionary<NSString *, id> *LQCReadDiskPreferences(void);
static uint32_t LQCParseHexColorU32(NSString *hex, uint32_t fallback, BOOL includeAlpha);
static NSString *LQCHexFromRGB(uint32_t rgb);
static NSString *LQCHexFromRGBA(uint32_t rgba);
static BOOL LQCEnsureNotifyToken(const char *name, int *tokenOut);
static NSDictionary<NSString *, id> *LQCReadMirrorDictionary(void);
static void LQCHandleReceivedEditorCommit(void);
static BOOL LQCInstallHookCommon(Class cls, const char *selectorName, IMP replacement, IMP *previous, const char *typeEncoding);

#include "LQCPackedState.inc"

static NSDictionary<NSString *, id> *LQCDefaultPreferencesMap(void) {
    static NSDictionary<NSString *, id> *defaults = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        defaults = @{
            @"LQC.Enabled": @NO,
            @"LQC.AdaptiveMode": @YES,
            @"LQC.FontStyle": @0,
            @"LQC.Dispersion.Enabled": @YES,
            @"LQC.GlassClarity": @72.0,
            @"LQC.Rainbow.Enabled": @NO,
            @"LQC.Rainbow.Color.0": @"#3DDEFA",
            @"LQC.Rainbow.Color.1": @"#4F80FF",
            @"LQC.Rainbow.Color.2": @"#AD57FF",
            @"LQC.Rainbow.Color.3": @"#FF5CB3",
            @"LQC.Rainbow.Color.4": @"#FFBA63",
            @"LQC.CustomColor.Enabled": @NO,
            @"LQC.CustomColor.Hex": @"#FFFFFF",
            @"LQC.VariableFont.Weight": @480.0,
            @"LQC.VariableFont.SizeScale": @1.05,
            @"LQC.VariableFont.Width": @100.0,
            @"LQC.VariableFont.Height": @500.0,
            @"LQC.VariableFont.Softness": @20.0,
            @"LQC.HideNotificationCenterVisuals": @YES,
        };
    });
    return defaults;
}

static NSString *LQCPreferencesFilePath(void) {
    const char *plain = "/var/mobile/Library/Preferences/com.ning.liquidclock.plist";
    using RootFn = const char *(*)(const char *);
    RootFn rootFn = (RootFn)dlsym(RTLD_DEFAULT, "jbroot");
    const char *resolved = rootFn ? rootFn(plain) : nullptr;
    if (resolved && resolved[0]) {
        return [NSString stringWithUTF8String:resolved];
    }
    if ([[NSFileManager defaultManager] fileExistsAtPath:@"/var/jb/var/mobile/Library/Preferences"]) {
        return @"/var/jb/var/mobile/Library/Preferences/com.ning.liquidclock.plist";
    }
    return [NSString stringWithUTF8String:plain];
}

static NSDictionary<NSString *, id> *LQCReadDiskPreferences(void) {
    NSMutableDictionary<NSString *, id> *merged = [NSMutableDictionary dictionary];
    NSDictionary<NSString *, id> *defaults = LQCDefaultPreferencesMap();
    NSString *path = LQCPreferencesFilePath();
    NSDictionary *fileDict = path.length ? [NSDictionary dictionaryWithContentsOfFile:path] : nil;
    if ([fileDict isKindOfClass:NSDictionary.class]) {
        [merged addEntriesFromDictionary:fileDict];
    }
    CFPreferencesAppSynchronize((__bridge CFStringRef)LQCPreferenceDomain);
    CFDictionaryRef cfDict = CFPreferencesCopyMultiple(
        (__bridge CFArrayRef)defaults.allKeys,
        (__bridge CFStringRef)LQCPreferenceDomain,
        kCFPreferencesCurrentUser,
        kCFPreferencesAnyHost);
    if (cfDict) {
        NSDictionary *dict = CFBridgingRelease(cfDict);
        if ([dict isKindOfClass:NSDictionary.class]) {
            [merged addEntriesFromDictionary:dict];
        }
    }
    return merged.count ? [merged copy] : nil;
}

static uint32_t LQCParseHexColorU32(NSString *hex, uint32_t fallback, BOOL includeAlpha) {
    if (![hex isKindOfClass:NSString.class]) return fallback;
    NSString *clean = [[hex stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
        stringByReplacingOccurrencesOfString:@"#" withString:@""];
    unsigned int val = 0;
    if (clean.length == 6) {
        if (![[NSScanner scannerWithString:clean] scanHexInt:&val]) return fallback;
        return includeAlpha ? ((val << 8) | 0xFFU) : (val & 0xFFFFFFU);
    }
    if (clean.length == 8 && includeAlpha) {
        if (![[NSScanner scannerWithString:clean] scanHexInt:&val]) return fallback;
        return (uint32_t)val;
    }
    return fallback;
}

static NSString *LQCHexFromRGB(uint32_t rgb) {
    return [NSString stringWithFormat:@"#%02X%02X%02X",
            (unsigned)((rgb >> 16) & 0xFFU),
            (unsigned)((rgb >> 8) & 0xFFU),
            (unsigned)(rgb & 0xFFU)];
}

static NSString *LQCHexFromRGBA(uint32_t rgba) {
    uint8_t a = (uint8_t)(rgba & 0xFFU);
    if (a == 0xFFU) {
        return [NSString stringWithFormat:@"#%02X%02X%02X",
                (unsigned)((rgba >> 24) & 0xFFU),
                (unsigned)((rgba >> 16) & 0xFFU),
                (unsigned)((rgba >> 8) & 0xFFU)];
    }
    return [NSString stringWithFormat:@"#%02X%02X%02X%02X",
            (unsigned)((rgba >> 24) & 0xFFU),
            (unsigned)((rgba >> 16) & 0xFFU),
            (unsigned)((rgba >> 8) & 0xFFU),
            (unsigned)a];
}

static BOOL LQCEnsureNotifyToken(const char *name, int *tokenOut) {
    if (*tokenOut >= 0) return YES;
    int t = -1;
    if (notify_register_check(name, &t) == NOTIFY_STATUS_OK && t >= 0) {
        *tokenOut = t;
        return YES;
    }
    return NO;
}

static NSDictionary<NSString *, id> *LQCReadMirrorDictionary(void) {
    uint64_t mainRaw = 0;
    os_unfair_lock_lock(&gRuntimeLock);
    BOOL okMain = LQCEnsureNotifyToken(LQCMainStateSlotName, &gMainStateToken) &&
                  notify_get_state(gMainStateToken, &mainRaw) == NOTIFY_STATUS_OK;
    int colorTok = gColorSlotToken;
    int r01Tok = gRainbow01Token;
    int r23Tok = gRainbow23Token;
    if (okMain) {
        LQCEnsureNotifyToken(LQCColorSlotName, &gColorSlotToken);
        LQCEnsureNotifyToken(LQCRainbow01SlotName, &gRainbow01Token);
        LQCEnsureNotifyToken(LQCRainbow23SlotName, &gRainbow23Token);
        colorTok = gColorSlotToken;
        r01Tok = gRainbow01Token;
        r23Tok = gRainbow23Token;
    }
    os_unfair_lock_unlock(&gRuntimeLock);

    LQCPackedMainState state{};
    if (!okMain || !LQCUnpackMainState(mainRaw, &state)) return nil;

    NSMutableDictionary<NSString *, id> *dict = [NSMutableDictionary dictionary];
    dict[@"LQC.Enabled"] = @(state.enabled != 0);
    dict[@"LQC.FontStyle"] = @(state.fontStyle);
    dict[@"LQC.AdaptiveMode"] = @(state.adaptiveMode != 0);
    dict[@"LQC.Rainbow.Enabled"] = @(state.colorMode == 1);
    dict[@"LQC.CustomColor.Enabled"] = @(state.colorMode == 2);
    dict[@"LQC.HideNotificationCenterVisuals"] = @(state.hideNCVisuals != 0);
    dict[@"LQC.Dispersion.Enabled"] = @(state.dispersionEnabled != 0);
    dict[@"LQC.VariableFont.Weight"] = @((double)state.weight);
    dict[@"LQC.VariableFont.Height"] = @((double)state.heightHalf * 0.5);
    dict[@"LQC.VariableFont.SizeScale"] = @((double)state.scaleStep * 0.01);
    dict[@"LQC.VariableFont.Width"] = @((double)state.width);
    dict[@"LQC.VariableFont.Softness"] = @((double)state.softness);
    dict[@"LQC.GlassClarity"] = @((double)state.glassClarity);

    uint64_t colorRaw = 0, r01Raw = 0, r23Raw = 0;
    uint32_t customRGBA = 0xFFFFFFFFU, rain4RGB = 0xFFBA63U;
    if (colorTok >= 0 && notify_get_state(colorTok, &colorRaw) == NOTIFY_STATUS_OK &&
        LQCUnpackColorSlot(colorRaw, &customRGBA, &rain4RGB)) {
        dict[@"LQC.CustomColor.Hex"] = LQCHexFromRGBA(customRGBA);
        dict[@"LQC.Rainbow.Color.4"] = LQCHexFromRGB(rain4RGB);
    }
    uint32_t r0 = 0x3DDEFAU, r1 = 0x4F80FFU, r2 = 0xAD57FFU, r3 = 0xFF5CB3U;
    if (r01Tok >= 0 && notify_get_state(r01Tok, &r01Raw) == NOTIFY_STATUS_OK &&
        LQCUnpackRainbowPair(r01Raw, 0x3141U, &r0, &r1)) {
        dict[@"LQC.Rainbow.Color.0"] = LQCHexFromRGB(r0);
        dict[@"LQC.Rainbow.Color.1"] = LQCHexFromRGB(r1);
    }
    if (r23Tok >= 0 && notify_get_state(r23Tok, &r23Raw) == NOTIFY_STATUS_OK &&
        LQCUnpackRainbowPair(r23Raw, 0x2718U, &r2, &r3)) {
        dict[@"LQC.Rainbow.Color.2"] = LQCHexFromRGB(r2);
        dict[@"LQC.Rainbow.Color.3"] = LQCHexFromRGB(r3);
    }
    return [dict copy];
}

static void LQCHandleReceivedEditorCommit(void) {
    if (!LQCIsSpringBoardProcess()) return;
    uint64_t raw = 0;
    os_unfair_lock_lock(&gRuntimeLock);
    BOOL ok = LQCEnsureNotifyToken(LQCCommitSlotName, &gCommitToken) &&
              notify_get_state(gCommitToken, &raw) == NOTIFY_STATUS_OK;
    os_unfair_lock_unlock(&gRuntimeLock);
    if (!ok) return;

    uint16_t heightHalf = 1000;
    uint8_t scaleStep = 105;
    uint8_t width = 100;
    uint8_t seq = 0;
    if (!LQCUnpackCommitState(raw, &heightHalf, &scaleStep, &width, &seq)) return;

    os_unfair_lock_lock(&gRuntimeLock);
    BOOL duplicate = ((int)seq == gLastCommittedSeq);
    if (!duplicate) gLastCommittedSeq = (int)seq;
    os_unfair_lock_unlock(&gRuntimeLock);
    if (duplicate) return;

    double height = (double)heightHalf * 0.5;
    double scale = (double)scaleStep * 0.01;
    double widthAxis = (double)width;

    CFStringRef domain = (__bridge CFStringRef)LQCPreferenceDomain;
    CFPreferencesSetValue(CFSTR("LQC.VariableFont.Height"), (__bridge CFNumberRef)@(height), domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    CFPreferencesSetValue(CFSTR("LQC.VariableFont.SizeScale"), (__bridge CFNumberRef)@(scale), domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    CFPreferencesSetValue(CFSTR("LQC.VariableFont.Width"), (__bridge CFNumberRef)@(widthAxis), domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    CFPreferencesAppSynchronize(domain);

    NSString *path = LQCPreferencesFilePath();
    NSMutableDictionary *disk = [[NSDictionary dictionaryWithContentsOfFile:path] mutableCopy] ?: [NSMutableDictionary dictionary];
    disk[@"LQC.VariableFont.Height"] = @(height);
    disk[@"LQC.VariableFont.SizeScale"] = @(scale);
    disk[@"LQC.VariableFont.Width"] = @(widthAxis);
    [disk writeToFile:path atomically:YES];

    LQCReloadPreferences();
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         (__bridge CFStringRef)LQCPrefsChangedNotification,
                                         NULL, NULL, true);
}

void LQCPublishStateSlots(void) {
    if (!LQCIsSpringBoardProcess()) return;

    LQCPackedMainState s{};
    s.valid = 1;
    s.enabled = LQCEnabled(@"LQC.Enabled") ? 1 : 0;
    s.fontStyle = (uint8_t)LQCInteger(@"LQC.FontStyle", 0, 0, 2);
    s.adaptiveMode = LQCEnabled(@"LQC.AdaptiveMode") ? 1 : 0;
    BOOL rainbow = LQCEnabled(@"LQC.Rainbow.Enabled");
    BOOL custom = LQCEnabled(@"LQC.CustomColor.Enabled");
    s.colorMode = rainbow ? 1 : (custom ? 2 : 0);
    s.hideNCVisuals = LQCEnabled(@"LQC.HideNotificationCenterVisuals") ? 1 : 0;
    s.dispersionEnabled = LQCEnabled(@"LQC.Dispersion.Enabled") ? 1 : 0;
    s.weight = (uint16_t)llround(LQCNumber(@"LQC.VariableFont.Weight", 480.0, 1.0, 1000.0));
    s.heightHalf = (uint16_t)llround(LQCNumber(@"LQC.VariableFont.Height", 500.0, 100.0, 500.0) * 2.0);
    s.scaleStep = (uint8_t)llround(LQCNumber(@"LQC.VariableFont.SizeScale", 1.05, 0.60, 2.00) * 100.0);
    s.width = (uint8_t)llround(LQCNumber(@"LQC.VariableFont.Width", 100.0, 60.0, 100.0));
    s.softness = (uint8_t)llround(LQCNumber(@"LQC.VariableFont.Softness", 20.0, 0.0, 100.0));
    s.glassClarity = (uint8_t)llround(LQCNumber(@"LQC.GlassClarity", 72.0, 0.0, 100.0));

    uint32_t customRGBA = LQCParseHexColorU32(LQCString(@"LQC.CustomColor.Hex", @"#FFFFFF"), 0xFFFFFFFFU, YES);
    uint32_t r0 = LQCParseHexColorU32(LQCString(@"LQC.Rainbow.Color.0", @"#3DDEFA"), 0x3DDEFAU, NO);
    uint32_t r1 = LQCParseHexColorU32(LQCString(@"LQC.Rainbow.Color.1", @"#4F80FF"), 0x4F80FFU, NO);
    uint32_t r2 = LQCParseHexColorU32(LQCString(@"LQC.Rainbow.Color.2", @"#AD57FF"), 0xAD57FFU, NO);
    uint32_t r3 = LQCParseHexColorU32(LQCString(@"LQC.Rainbow.Color.3", @"#FF5CB3"), 0xFF5CB3U, NO);
    uint32_t r4 = LQCParseHexColorU32(LQCString(@"LQC.Rainbow.Color.4", @"#FFBA63"), 0xFFBA63U, NO);

    os_unfair_lock_lock(&gRuntimeLock);
    gStateSeq = (uint8_t)((gStateSeq + 1U) & 0x3FU);
    s.seq = gStateSeq;
    uint64_t mainRaw = LQCPackMainState(s);
    uint64_t colorRaw = LQCPackColorSlot(customRGBA, r4);
    uint64_t r01Raw = LQCPackRainbowPair(r0, r1, 0x3141U);
    uint64_t r23Raw = LQCPackRainbowPair(r2, r3, 0x2718U);
    if (LQCEnsureNotifyToken(LQCMainStateSlotName, &gMainStateToken)) notify_set_state(gMainStateToken, mainRaw);
    if (LQCEnsureNotifyToken(LQCColorSlotName, &gColorSlotToken)) notify_set_state(gColorSlotToken, colorRaw);
    if (LQCEnsureNotifyToken(LQCRainbow01SlotName, &gRainbow01Token)) notify_set_state(gRainbow01Token, r01Raw);
    if (LQCEnsureNotifyToken(LQCRainbow23SlotName, &gRainbow23Token)) notify_set_state(gRainbow23Token, r23Raw);
    os_unfair_lock_unlock(&gRuntimeLock);

    notify_post(LQCStateUpdatedNotification.UTF8String);
}

void LQCReloadPreferences(void) {
    NSDictionary<NSString *, id> *disk = LQCReadDiskPreferences();
    NSDictionary<NSString *, id> *mirror = LQCIsSpringBoardProcess() ? nil : LQCReadMirrorDictionary();
    os_unfair_lock_lock(&gRuntimeLock);
    gCachedPrefs = disk;
    if (mirror) gMirrorPrefs = mirror;
    os_unfair_lock_unlock(&gRuntimeLock);

    if (LQCIsSpringBoardProcess()) {
        LQCPublishStateSlots();
    }
}

void LQCInitializeRuntime(void) {
    BOOL shouldRegister = NO;
    os_unfair_lock_lock(&gRuntimeLock);
    if (!gInitialized) {
        gInitialized = YES;
        shouldRegister = YES;
    }
    os_unfair_lock_unlock(&gRuntimeLock);
    if (!shouldRegister) return;

    LQCReloadPreferences();

    int dummy = 0;
    notify_register_dispatch(LQCPrefsChangedNotification.UTF8String, &dummy, dispatch_get_main_queue(), ^(__unused int token) {
        LQCReloadPreferences();
        [NSNotificationCenter.defaultCenter postNotificationName:@"LQCPreferencesDidReload" object:nil];
    });

    if (LQCIsSpringBoardProcess()) {
        int commitNotify = 0;
        notify_register_dispatch(LQCEditorCommitNotification.UTF8String, &commitNotify, dispatch_get_main_queue(), ^(__unused int token) {
            LQCHandleReceivedEditorCommit();
        });
    } else if (LQCIsEditorExtensionProcess()) {
        int stateNotify = 0;
        notify_register_dispatch(LQCStateUpdatedNotification.UTF8String, &stateNotify, dispatch_get_main_queue(), ^(__unused int token) {
            LQCReloadPreferences();
            [NSNotificationCenter.defaultCenter postNotificationName:@"LQCPreferencesDidReload" object:nil];
        });
    }
}

NSString *LQCProcessIdentifier(void) {
    NSString *bid = NSBundle.mainBundle.bundleIdentifier;
    if (bid.length) return bid;
    return NSProcessInfo.processInfo.processName ?: @"";
}

BOOL LQCIsSpringBoardProcess(void) {
    NSString *idStr = LQCProcessIdentifier();
    return [idStr isEqualToString:@"com.apple.springboard"] || [idStr isEqualToString:@"SpringBoard"];
}

BOOL LQCIsEditorExtensionProcess(void) {
    if (LQCIsSpringBoardProcess()) return NO;
    if (objc_getClass("PREditorRootViewController") || objc_getClass("PREditor")) return YES;
    NSString *proc = NSProcessInfo.processInfo.processName ?: @"";
    NSString *bid = LQCProcessIdentifier();
    return [proc rangeOfString:@"Poster" options:NSCaseInsensitiveSearch].location != NSNotFound ||
           [bid rangeOfString:@"Poster" options:NSCaseInsensitiveSearch].location != NSNotFound ||
           [proc rangeOfString:@"Wallpaper" options:NSCaseInsensitiveSearch].location != NSNotFound ||
           [bid rangeOfString:@"Wallpaper" options:NSCaseInsensitiveSearch].location != NSNotFound;
}

BOOL LQCIsProcessEligibleForClock(void) {
    return LQCIsSpringBoardProcess() || LQCIsEditorExtensionProcess();
}

BOOL LQCIsSafeModeActive(void) {
    NSData *data = [NSData dataWithContentsOfFile:LQCGuardPath];
    if (data.length != 32) return NO;
    const uint8_t *b = (const uint8_t *)data.bytes;
    uint32_t magic = 0, version = 0, disabled = 0;
    int64_t boot = 0;
    memcpy(&magic, b + 0, 4);
    memcpy(&version, b + 4, 4);
    memcpy(&boot, b + 8, 8);
    memcpy(&disabled, b + 28, 4);
    if (magic != 0x4C51534DU || version != 1U || !disabled) return NO;
    struct timeval current{};
    size_t size = sizeof(current);
    int name[] = {CTL_KERN, KERN_BOOTTIME};
    return sysctl(name, 2, &current, &size, NULL, 0) == 0 && boot == (int64_t)current.tv_sec;
}

id LQCPreference(NSString *key, id fallback) {
    if (!key.length) return fallback;
    NSDictionary *overrides = NSThread.currentThread.threadDictionary[@"LQCEditorOverride"];
    id over = overrides ? overrides[key] : nil;
    if (over && over != NSNull.null) return over;

    os_unfair_lock_lock(&gRuntimeLock);
    NSDictionary *cached = gCachedPrefs;
    NSDictionary *mirror = gMirrorPrefs;
    os_unfair_lock_unlock(&gRuntimeLock);

    if (!cached && !mirror) {
        LQCReloadPreferences();
        os_unfair_lock_lock(&gRuntimeLock);
        cached = gCachedPrefs;
        mirror = gMirrorPrefs;
        os_unfair_lock_unlock(&gRuntimeLock);
    }

    if (LQCIsEditorExtensionProcess() && mirror[key]) {
        return mirror[key];
    }
    if (cached[key]) {
        return cached[key];
    }
    if (mirror[key]) {
        return mirror[key];
    }
    id def = LQCDefaultPreferencesMap()[key];
    return def ?: fallback;
}

BOOL LQCEnabled(NSString *key) {
    id v = LQCPreference(key, nil);
    return [v respondsToSelector:@selector(boolValue)] ? [v boolValue] : NO;
}

double LQCNumber(NSString *key, double fallback, double minimum, double maximum) {
    id v = LQCPreference(key, nil);
    double num = [v respondsToSelector:@selector(doubleValue)] ? [v doubleValue] : fallback;
    if (!isfinite(num)) num = fallback;
    if (num < minimum) num = minimum;
    if (num > maximum) num = maximum;
    return num;
}

NSInteger LQCInteger(NSString *key, NSInteger fallback, NSInteger minimum, NSInteger maximum) {
    id v = LQCPreference(key, nil);
    NSInteger num = [v respondsToSelector:@selector(integerValue)] ? [v integerValue] : fallback;
    if (num < minimum) num = minimum;
    if (num > maximum) num = maximum;
    return num;
}

NSString *LQCString(NSString *key, NSString *fallback) {
    id v = LQCPreference(key, nil);
    return [v isKindOfClass:NSString.class] && [(NSString *)v length] ? (NSString *)v : fallback;
}

void LQCSetEditorOverride(NSDictionary *overrides) {
    NSMutableDictionary *td = NSThread.currentThread.threadDictionary;
    if (overrides) td[@"LQCEditorOverride"] = overrides;
    else [td removeObjectForKey:@"LQCEditorOverride"];
}

NSDictionary *LQCStoredGeometrySnapshot(void) {
    return @{
        @"LQC.VariableFont.Height": @(LQCNumber(@"LQC.VariableFont.Height", 500.0, 100.0, 500.0)),
        @"LQC.VariableFont.SizeScale": @(LQCNumber(@"LQC.VariableFont.SizeScale", 1.05, 0.60, 2.00)),
        @"LQC.VariableFont.Width": @(LQCNumber(@"LQC.VariableFont.Width", 100.0, 60.0, 100.0)),
    };
}

void LQCCommitEditorGeometry(double height, double sizeScale, double width) {
    double h = fmin(fmax(height, 100.0), 500.0);
    double s = fmin(fmax(sizeScale, 0.60), 2.00);
    double w = fmin(fmax(width, 60.0), 100.0);

    uint16_t hHalf = (uint16_t)llround(h * 2.0);
    uint8_t sStep = (uint8_t)llround(s * 100.0);
    uint8_t wAxis = (uint8_t)llround(w);

    os_unfair_lock_lock(&gRuntimeLock);
    gCommitSeq = (uint8_t)((gCommitSeq + 1U) & 0xFFU);
    uint64_t packed = LQCPackCommitState(hHalf, sStep, wAxis, gCommitSeq);
    if (LQCEnsureNotifyToken(LQCCommitSlotName, &gCommitToken)) {
        notify_set_state(gCommitToken, packed);
    }
    os_unfair_lock_unlock(&gRuntimeLock);

    notify_post(LQCEditorCommitNotification.UTF8String);

    if (LQCIsSpringBoardProcess()) {
        CFStringRef domain = (__bridge CFStringRef)LQCPreferenceDomain;
        CFPreferencesSetValue(CFSTR("LQC.VariableFont.Height"), (__bridge CFNumberRef)@(h), domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        CFPreferencesSetValue(CFSTR("LQC.VariableFont.SizeScale"), (__bridge CFNumberRef)@(s), domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        CFPreferencesSetValue(CFSTR("LQC.VariableFont.Width"), (__bridge CFNumberRef)@(w), domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        CFPreferencesAppSynchronize(domain);
        LQCReloadPreferences();
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             (__bridge CFStringRef)LQCPrefsChangedNotification,
                                             NULL, NULL, true);
    }
}

id LQCSafeValueForKey(id object, NSString *key) {
    if (!object || !key.length) return nil;
    @try {
        return [object valueForKey:key];
    } @catch (__unused NSException *e) {
        return nil;
    }
}

void LQCLog(NSString *format, ...) {
    if (!format.length) return;
    va_list args;
    va_start(args, format);
    NSString *msg = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);

    const char *logPath = "/var/mobile/Library/Accessibility/liquidclock.log";
    struct stat st{};
    const char *mode = (stat(logPath, &st) == 0 && st.st_size > 524288) ? "w" : "a";
    FILE *fp = fopen(logPath, mode);
    if (fp) {
        fprintf(fp, "[LiquidClock:%d:%s] %s\n", getpid(), LQCProcessIdentifier().UTF8String, msg.UTF8String);
        fclose(fp);
    }
}

static BOOL LQCInstallHookCommon(Class cls, const char *selectorName, IMP replacement, IMP *previous, const char *typeEncoding) {
    if (!cls || !selectorName || !replacement) return NO;
    SEL sel = sel_registerName(selectorName);
    NSString *hookKey = [NSString stringWithFormat:@"%s/%s", class_getName(cls), selectorName];

    os_unfair_lock_lock(&gHookLock);
    if (!gHookedKeys) gHookedKeys = [NSMutableSet set];
    if ([gHookedKeys containsObject:hookKey]) {
        os_unfair_lock_unlock(&gHookLock);
        return YES;
    }
    if (!gHookBackendLoaded) {
        gHookBackendLoaded = YES;
        gHookMessageEx = (LQCHookFn)dlsym(RTLD_DEFAULT, "MSHookMessageEx");
        if (!gHookMessageEx) {
            using RootFn = const char *(*)(const char *);
            RootFn rootFn = (RootFn)dlsym(RTLD_DEFAULT, "jbroot");
            const char *paths[] = {
                "/usr/lib/libellekit.dylib",
                "/usr/lib/libsubstrate.dylib",
                "/var/jb/usr/lib/libellekit.dylib",
                "/var/jb/usr/lib/libsubstrate.dylib",
            };
            for (const char *p : paths) {
                const char *r = rootFn ? rootFn(p) : nullptr;
                void *h = dlopen(r ?: p, RTLD_NOW | RTLD_GLOBAL);
                if (!h && r) h = dlopen(p, RTLD_NOW | RTLD_GLOBAL);
                if (h) {
                    gHookMessageEx = (LQCHookFn)dlsym(h, "MSHookMessageEx");
                    if (gHookMessageEx) break;
                }
            }
        }
    }
    LQCHookFn hookEx = gHookMessageEx;
    Method method = class_getInstanceMethod(cls, sel);
    if (!method) {
        os_unfair_lock_unlock(&gHookLock);
        return NO;
    }
    if (hookEx) {
        IMP orig = nullptr;
        hookEx(cls, sel, replacement, &orig);
        if (orig) {
            if (previous) *previous = orig;
            [gHookedKeys addObject:hookKey];
            os_unfair_lock_unlock(&gHookLock);
            return YES;
        }
    }
    const char *enc = (typeEncoding && typeEncoding[0]) ? typeEncoding : method_getTypeEncoding(method);
    IMP currentOrig = method_getImplementation(method);
    if (currentOrig == replacement) {
        [gHookedKeys addObject:hookKey];
        os_unfair_lock_unlock(&gHookLock);
        return YES;
    }
    if (previous) *previous = currentOrig;
    if (!class_addMethod(cls, sel, replacement, enc)) {
        method_setImplementation(method, replacement);
    }
    [gHookedKeys addObject:hookKey];
    os_unfair_lock_unlock(&gHookLock);
    return YES;
}

BOOL LQCHookInstance(const char *className, const char *selectorName, IMP replacement, IMP *previous, const char *typeEncoding) {
    if (!className) return NO;
    Class cls = objc_getClass(className);
    return LQCInstallHookCommon(cls, selectorName, replacement, previous, typeEncoding);
}

BOOL LQCHookClass(const char *className, const char *selectorName, IMP replacement, IMP *previous, const char *typeEncoding) {
    if (!className) return NO;
    Class cls = objc_getMetaClass(className);
    return LQCInstallHookCommon(cls, selectorName, replacement, previous, typeEncoding);
}
