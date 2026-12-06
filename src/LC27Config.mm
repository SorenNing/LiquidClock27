#import "LC27Config.h"
#import <CoreFoundation/CoreFoundation.h>
#import <os/lock.h>
#include <notify.h>
#include <stdlib.h>

NSString * const LC27ConfigDidChangeNotification = @"com.ning.liquidclock.internal.ConfigDidChange";

namespace {

os_unfair_lock gCfgLock = OS_UNFAIR_LOCK_INIT;
LC27::Config gCachedConfig{};
bool gLoadedOnce = false;
int gTokenA = -1;
int gTokenB = -1;
int gTokenCommit = -1;
uint16_t gLastCommitNonce = 0;

// Forward declarations
static uint32_t ParseHexRGB(NSString *hex, uint32_t fallback);
static bool ReadLocalPrefs(LC27::Config &out);
static bool ReadMirroredSlots(LC27::Config &out);
static void PublishMirroredSlots(const LC27::Config &cfg);
static void HandleEditorCommitInSpringBoard(void);

static uint32_t ParseHexRGB(NSString *hex, uint32_t fallback) {
    if (![hex isKindOfClass:NSString.class]) return fallback;
    NSString *s = [hex stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([s hasPrefix:@"#"]) s = [s substringFromIndex:1];
    if (s.length != 6) return fallback;
    unsigned int val = 0;
    NSScanner *sc = [NSScanner scannerWithString:s];
    return [sc scanHexInt:&val] ? (uint32_t)(val & 0xFFFFFFu) : fallback;
}

static bool ReadLocalPrefs(LC27::Config &out) {
    CFStringRef domain = CFSTR(LC27_DOMAIN);
    CFPreferencesAppSynchronize(domain);
    CFDictionaryRef raw = CFPreferencesCopyMultiple(NULL, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    NSDictionary *dict = CFBridgingRelease(raw);
    if (![dict isKindOfClass:NSDictionary.class] || dict.count == 0) {
        return false;
    }

    auto readBool = [&](NSString *k, bool fb) -> bool {
        id v = dict[k];
        return [v respondsToSelector:@selector(boolValue)] ? [v boolValue] : fb;
    };
    auto readDouble = [&](NSString *k, double fb, double lo, double hi) -> double {
        id v = dict[k];
        if (![v respondsToSelector:@selector(doubleValue)]) return fb;
        double d = [v doubleValue];
        return std::isfinite(d) ? std::clamp(d, lo, hi) : fb;
    };

    out.enabled       = readBool(@"LC27.Enabled", true);
    int fs            = (int)readDouble(@"LC27.FontStyle", 0.0, 0.0, 2.0);
    out.fontStyle     = (LC27::FontStyle)fs;
    out.adaptiveAvoid = readBool(@"LC27.AdaptiveAvoid", true);
    int cm            = (int)readDouble(@"LC27.ColorMode", 0.0, 0.0, 2.0);
    out.colorMode     = (LC27::ColorMode)cm;
    out.heightAxis    = readDouble(@"LC27.HeightAxis", 420.0, 100.0, 500.0);
    out.sizeScale     = readDouble(@"LC27.SizeScale", 1.05, 0.65, 1.80);
    out.widthAxis     = readDouble(@"LC27.WidthAxis", 100.0, 60.0, 100.0);
    out.weightAxis    = readDouble(@"LC27.WeightAxis", 480.0, 100.0, 900.0);
    out.softnessAxis  = readDouble(@"LC27.SoftnessAxis", 20.0, 0.0, 100.0);
    out.clarity       = readDouble(@"LC27.Clarity", 58.0, 0.0, 100.0) * 0.01;
    out.refraction    = readDouble(@"LC27.Refraction", 2.40, 0.0, 4.50);
    out.dispersion    = readBool(@"LC27.Dispersion", true);
    out.customRGB     = ParseHexRGB(dict[@"LC27.CustomColorHex"], 0xFFFFFFu);
    return true;
}

static bool ReadMirroredSlots(LC27::Config &out) {
    if (gTokenA < 0) notify_register_check(LC27_SLOT_STATE_A, &gTokenA);
    if (gTokenB < 0) notify_register_check(LC27_SLOT_STATE_B, &gTokenB);
    uint64_t rawA = 0, rawB = 0;
    if (gTokenA < 0 || notify_get_state(gTokenA, &rawA) != NOTIFY_STATUS_OK) return false;
    LC27::Config tmp = out;
    if (!LC27::unpackStateA(rawA, tmp)) return false;
    if (gTokenB >= 0 && notify_get_state(gTokenB, &rawB) == NOTIFY_STATUS_OK) {
        LC27::unpackStateB(rawB, tmp);
    }
    out = tmp;
    return true;
}

static void PublishMirroredSlots(const LC27::Config &cfg) {
    if (!LC27IsSpringBoard()) return;
    if (gTokenA < 0) notify_register_check(LC27_SLOT_STATE_A, &gTokenA);
    if (gTokenB < 0) notify_register_check(LC27_SLOT_STATE_B, &gTokenB);
    if (gTokenA >= 0) notify_set_state(gTokenA, LC27::packStateA(cfg));
    if (gTokenB >= 0) notify_set_state(gTokenB, LC27::packStateB(cfg));
    notify_post(LC27_NOTIFY_MIRROR);
}

static void HandleEditorCommitInSpringBoard(void) {
    if (!LC27IsSpringBoard()) return;
    if (gTokenCommit < 0) notify_register_check(LC27_SLOT_EDITOR_COMMIT, &gTokenCommit);
    uint64_t raw = 0;
    if (gTokenCommit < 0 || notify_get_state(gTokenCommit, &raw) != NOTIFY_STATUS_OK) return;
    double h = 420.0, s = 1.05, w = 100.0;
    uint16_t nonce = 0;
    if (!LC27::unpackEditorCommit(raw, h, s, w, nonce)) return;
    if (nonce == gLastCommitNonce && nonce != 0) return;
    gLastCommitNonce = nonce;

    CFStringRef domain = CFSTR(LC27_DOMAIN);
    CFPreferencesSetValue(CFSTR("LC27.HeightAxis"), (__bridge CFPropertyListRef)@(h), domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    CFPreferencesSetValue(CFSTR("LC27.SizeScale"),  (__bridge CFPropertyListRef)@(s), domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    CFPreferencesSetValue(CFSTR("LC27.WidthAxis"),  (__bridge CFPropertyListRef)@(w), domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    CFPreferencesAppSynchronize(domain);
    LC27ReloadConfig();
    notify_post(LC27_NOTIFY_PREFS);
}

} // namespace

BOOL LC27IsSpringBoard(void) {
    static BOOL sb = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *bid = NSBundle.mainBundle.bundleIdentifier;
        NSString *name = NSProcessInfo.processInfo.processName;
        sb = [bid isEqualToString:@"com.apple.springboard"] || [name isEqualToString:@"SpringBoard"];
    });
    return sb;
}

BOOL LC27IsAllowedClockProcess(void) {
    static BOOL ok = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (LC27IsSpringBoard()) { ok = YES; return; }
        NSString *bid = NSBundle.mainBundle.bundleIdentifier ?: @"";
        NSString *name = NSProcessInfo.processInfo.processName ?: @"";
        ok = [bid containsString:@"PosterBoard"] ||
             [bid containsString:@"PhotosPosterProvider"] ||
             [bid containsString:@"ClockPoster"] ||
             [bid containsString:@"PaperBoard"] ||
             [name containsString:@"Poster"] ||
             [name containsString:@"PaperBoard"];
    });
    return ok;
}

LC27::Config LC27CurrentConfig(void) {
    os_unfair_lock_lock(&gCfgLock);
    if (!gLoadedOnce) {
        os_unfair_lock_unlock(&gCfgLock);
        LC27ReloadConfig();
        os_unfair_lock_lock(&gCfgLock);
    }
    LC27::Config copy = gCachedConfig;
    os_unfair_lock_unlock(&gCfgLock);
    return copy;
}

void LC27ReloadConfig(void) {
    LC27::Config cfg{};
    bool readLocal = ReadLocalPrefs(cfg);
    if (!readLocal && !LC27IsSpringBoard()) {
        ReadMirroredSlots(cfg);
    }
    os_unfair_lock_lock(&gCfgLock);
    gCachedConfig = cfg;
    gLoadedOnce = true;
    os_unfair_lock_unlock(&gCfgLock);

    if (LC27IsSpringBoard()) {
        PublishMirroredSlots(cfg);
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:LC27ConfigDidChangeNotification object:nil];
    });
}

void LC27InitializeConfigMirror(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        LC27ReloadConfig();
        int tokPrefs = 0;
        notify_register_dispatch(LC27_NOTIFY_PREFS, &tokPrefs, dispatch_get_main_queue(), ^(__unused int t) {
            LC27ReloadConfig();
        });
        if (LC27IsSpringBoard()) {
            int tokSave = 0;
            notify_register_dispatch(LC27_NOTIFY_EDITOR_SAVE, &tokSave, dispatch_get_main_queue(), ^(__unused int t) {
                HandleEditorCommitInSpringBoard();
            });
        } else {
            int tokMirror = 0;
            notify_register_dispatch(LC27_NOTIFY_MIRROR, &tokMirror, dispatch_get_main_queue(), ^(__unused int t) {
                LC27ReloadConfig();
            });
        }
    });
}

void LC27CommitEditorGeometry(double heightAxis, double sizeScale, double widthAxis) {
    double h = std::clamp(heightAxis, 100.0, 500.0);
    double s = std::clamp(sizeScale, 0.65, 1.80);
    double w = std::clamp(widthAxis, 60.0, 100.0);

    os_unfair_lock_lock(&gCfgLock);
    gCachedConfig.heightAxis = h;
    gCachedConfig.sizeScale = s;
    gCachedConfig.widthAxis = w;
    os_unfair_lock_unlock(&gCfgLock);

    if (LC27IsSpringBoard()) {
        CFStringRef domain = CFSTR(LC27_DOMAIN);
        CFPreferencesSetValue(CFSTR("LC27.HeightAxis"), (__bridge CFPropertyListRef)@(h), domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        CFPreferencesSetValue(CFSTR("LC27.SizeScale"),  (__bridge CFPropertyListRef)@(s), domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        CFPreferencesSetValue(CFSTR("LC27.WidthAxis"),  (__bridge CFPropertyListRef)@(w), domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        CFPreferencesAppSynchronize(domain);
        LC27ReloadConfig();
        notify_post(LC27_NOTIFY_PREFS);
    } else {
        if (gTokenCommit < 0) notify_register_check(LC27_SLOT_EDITOR_COMMIT, &gTokenCommit);
        static uint16_t nonce = 1;
        uint16_t cur = ++nonce;
        if (cur == 0) cur = ++nonce;
        if (gTokenCommit >= 0) {
            notify_set_state(gTokenCommit, LC27::packEditorCommit(h, s, w, cur));
            notify_post(LC27_NOTIFY_EDITOR_SAVE);
        }
    }
}

UIColor *LC27ColorFromRGB(uint32_t rgb) {
    CGFloat r = ((rgb >> 16) & 0xFFu) / 255.0;
    CGFloat g = ((rgb >> 8) & 0xFFu) / 255.0;
    CGFloat b = (rgb & 0xFFu) / 255.0;
    return [UIColor colorWithRed:r green:g blue:b alpha:1.0];
}
