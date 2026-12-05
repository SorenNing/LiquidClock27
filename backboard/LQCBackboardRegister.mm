#import "LQCBackboardRegister.h"
#import "LQCBackboardResolver.h"
#import "LQCBackboardRender.h"
#import <CoreFoundation/CoreFoundation.h>
#import <os/lock.h>
#include <dlfcn.h>
#include <notify.h>
#include <sys/mman.h>
#include <sys/sysctl.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <math.h>
#include <unordered_map>
#include <unordered_set>

#define LQC_IDENTITY_PATH "/var/mobile/Library/Accessibility/liquidclock-identity-state.bin"
#define LQC_SAFE_WIRE "com.ning.liquidclock.glass/BackboarddSafeMode"
#include "LQCHostTable.inc"
#include "../src/LQCPackedState.inc"

extern "C" {
void *LQCCoreEdge = nullptr;
__attribute__((naked, noinline, used)) uintptr_t LQCEdgeForward(void) {
#if __has_feature(ptrauth_calls)
    __asm__ volatile(
        "adrp x16, _LQCCoreEdge@PAGE\n"
        "ldr x16, [x16, _LQCCoreEdge@PAGEOFF]\n"
        "cbz x16, 1f\n"
        "braaz x16\n"
        "1: mov x0, #0\n"
        "ret");
#else
    __asm__ volatile(
        "adrp x16, _LQCCoreEdge@PAGE\n"
        "ldr x16, [x16, _LQCCoreEdge@PAGEOFF]\n"
        "cbz x16, 1f\n"
        "br x16\n"
        "1: mov x0, #0\n"
        "ret");
#endif
}
}

namespace {
LQCResolvedSymbols Symbols{};
LQCHostParameters Hosts[2]{};
struct Route { uint32_t index; bool dark; };

static std::unordered_map<uint32_t, Route> &Routes(void) {
    static auto *value = new std::unordered_map<uint32_t, Route>();
    return *value;
}
static std::unordered_set<uint32_t> &Registered(void) {
    static auto *value = new std::unordered_set<uint32_t>();
    return *value;
}

os_unfair_lock HostLock = OS_UNFAIR_LOCK_INIT;
bool Installed = false, HooksAttempted = false, HooksInstalled = false;
bool Debug = false;
unsigned Major = 0;
float CurrentClarity = 0.72f;
bool CurrentDispersion = true;
int MainStateToken = -1;

using IdentityFunction = uintptr_t (*)(void *, void *);
IdentityFunction PreviousIdentity = nullptr;
LQCGaussianRender13 PreviousRender13 = nullptr;
LQCGaussianRender14 PreviousRender14 = nullptr;
using HookFunction = void (*)(void *, void *, void **);
HookFunction Hook = nullptr;

// Forward declarations
static void RegisterFilters(void);

static void Log(const char *s) {
    if (!Debug) return;
    FILE *f = fopen("/var/mobile/Library/Accessibility/liquidclock-backboardd.log", "a");
    if (f) { fprintf(f, "[LiquidClock] %s\n", s); fclose(f); }
}

static NSDictionary *Preferences(void) {
    const char *plain = "/var/mobile/Library/Preferences/com.ning.liquidclock.plist";
    using Root = const char *(*)(const char *);
    Root root = (Root)dlsym(RTLD_DEFAULT, "jbroot");
    const char *path = root ? root(plain) : plain;
    NSDictionary *values = path ? [NSDictionary dictionaryWithContentsOfFile:[NSString stringWithUTF8String:path]] : nil;
    if ([values isKindOfClass:NSDictionary.class]) return values;
    NSDictionary *fallback = [NSDictionary dictionaryWithContentsOfFile:@"/var/jb/var/mobile/Library/Preferences/com.ning.liquidclock.plist"];
    return [fallback isKindOfClass:NSDictionary.class] ? fallback : @{};
}

static void LoadPreferences(void) {
    NSDictionary *prefs = Preferences();
    id clarityVal = prefs[@"LQC.GlassClarity"];
    id dispVal = prefs[@"LQC.Dispersion.Enabled"];
    float clarity = [clarityVal isKindOfClass:NSNumber.class] ? fminf(fmaxf([clarityVal floatValue], 0.0f), 100.0f) / 100.0f : 0.72f;
    bool disp = [dispVal isKindOfClass:NSNumber.class] ? [dispVal boolValue] : true;

    // Also overlay mirrored Darwin MainState slot if valid (handles cfprefsd cache lag)
    if (MainStateToken < 0) {
        notify_register_check("com.ning.liquidclock/MainState", &MainStateToken);
    }
    uint64_t raw = 0;
    LQCPackedMainState state{};
    if (MainStateToken >= 0 && notify_get_state(MainStateToken, &raw) == NOTIFY_STATUS_OK &&
        LQCUnpackMainState(raw, &state)) {
        clarity = (float)state.glassClarity / 100.0f;
        disp = (state.dispersionEnabled != 0);
    }

    os_unfair_lock_lock(&HostLock);
    for (unsigned i = 0; i < 2; ++i) {
        uint32_t atom = Hosts[i].atom;
        Hosts[i] = LQCBottomHosts[i];
        Hosts[i].atom = atom;
        if (!disp) Hosts[i].dispersionStrength = 0.0f;
    }
    CurrentClarity = clarity;
    CurrentDispersion = disp;
    os_unfair_lock_unlock(&HostLock);
}

static bool CopyHost(uint32_t atom, LQCResolvedHost *out) {
    if (!out) return false;
    os_unfair_lock_lock(&HostLock);
    auto it = Routes().find(atom);
    Route route = (it == Routes().end()) ? Route{0, false} : it->second;
    out->parameters = Hosts[route.index];
    out->dark = route.dark;
    out->clarityBoost = CurrentClarity;
    out->fresnelGlareStrength = 0.45f;
    os_unfair_lock_unlock(&HostLock);
    return true;
}

static uint32_t Atom(void *filter) {
    uint32_t atom = 0;
    if (filter) memcpy(&atom, (char *)filter + (Major < 15 ? 0x14 : 0x18), 4);
    return atom;
}

static bool Custom(void *filter) {
    uint32_t atom = Atom(filter);
    os_unfair_lock_lock(&HostLock);
    bool found = Registered().find(atom) != Registered().end();
    os_unfair_lock_unlock(&HostLock);
    return found;
}

static uintptr_t Identity(void *self, void *filter) {
    return Custom(filter) ? 0 : (PreviousIdentity ? PreviousIdentity(self, filter) : 0);
}

static uintptr_t DirectIdentity(void *, void *) { return 0; }

static void Render13(void *s, void *f, uintptr_t o, void *c, float a, void *surf, float scale, uintptr_t flags, uintptr_t x, uintptr_t y, uintptr_t z) {
    if (Custom(f)) LQCRender13(s, f, o, c, a, surf, scale, flags, x, y, z);
    else if (PreviousRender13) PreviousRender13(s, f, o, c, a, surf, scale, flags, x, y, z);
}

static void Render14(void *s, void *f, uintptr_t o, void *c, float a, void *surf, float scale, double d, uintptr_t x, uintptr_t y, uintptr_t z) {
    if (Custom(f)) LQCRender14(s, f, o, c, a, surf, scale, d, x, y, z);
    else if (PreviousRender14) PreviousRender14(s, f, o, c, a, surf, scale, d, x, y, z);
}

struct Guard { uint32_t magic, version; int64_t boot; uint64_t lastMillis; uint32_t starts, disabled; };
static_assert(sizeof(Guard) == 32, "guard protocol");

static bool ReadGuard(Guard &g) {
    int fd = open(LQC_BACKBOARD_GUARD_PATH, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return false;
    ssize_t n = read(fd, &g, sizeof(g));
    close(fd);
    return n == sizeof(g) && g.magic == 0x4C51534DU && g.version == 1U;
}

static bool AtomicFile(const char *path, const void *bytes, size_t count) {
    char tmp[1024];
    snprintf(tmp, sizeof(tmp), "%s.%d.tmp", path, getpid());
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (fd < 0) return false;
    bool ok = write(fd, bytes, count) == (ssize_t)count;
    if (ok) fsync(fd);
    close(fd);
    if (ok && rename(tmp, path) == 0) return true;
    unlink(tmp);
    return false;
}

static bool StartGuard(void) {
    struct timeval boot = {};
    size_t size = sizeof(boot);
    int name[] = {CTL_KERN, KERN_BOOTTIME};
    int64_t epoch = sysctl(name, 2, &boot, &size, NULL, 0) == 0 ? boot.tv_sec : 0;
    struct timespec uptime = {};
    uint64_t now = 0;
    if (clock_gettime(CLOCK_MONOTONIC, &uptime) == 0) {
        now = uptime.tv_sec * 1000ull + uptime.tv_nsec / 1000000ull;
    }
    Guard g{};
    if (!ReadGuard(g) || !epoch || g.boot != epoch) g = {0x4C51534DU, 1U, epoch, 0, 0, 0};
    else if (g.disabled) return false;
    g.starts = (!g.lastMillis || now < g.lastMillis || now - g.lastMillis > 60000) ? 1U : g.starts + 1U;
    g.lastMillis = now;
    if (g.starts > 2U) {
        g.disabled = 1U;
        AtomicFile(LQC_BACKBOARD_GUARD_PATH, &g, sizeof(g));
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFSTR(LQC_SAFE_WIRE), NULL, NULL, true);
        Log("disabled after three rapid backboardd starts");
        return false;
    }
    AtomicFile(LQC_BACKBOARD_GUARD_PATH, &g, sizeof(g));
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 45000000000ll), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        Guard current{};
        if (ReadGuard(current) && current.boot == epoch && !current.disabled) {
            current.starts = 0;
            current.lastMillis = 0;
            AtomicFile(LQC_BACKBOARD_GUARD_PATH, &current, sizeof(current));
        }
    });
    return true;
}

struct IdentityProbe { uint32_t magic, version; uint64_t fingerprint; uint32_t stage, reserved; };
static_assert(sizeof(IdentityProbe) == 24, "identity probe protocol");

static bool WriteProbe(uintptr_t target, uint32_t stage) {
    uintptr_t raw = LQCStripCode(target);
    uint64_t hash = raw ? 0x14650fb0739d0383ull : 0;
    if (raw) {
        for (unsigned i = 0; i < 32; ++i) {
            hash = (hash ^ ((const unsigned char *)raw)[i]) * 0x100000001b3ull;
        }
    }
    IdentityProbe p{0x4C514749U, 1U, hash, stage, 0};
    return AtomicFile(LQC_IDENTITY_PATH, &p, sizeof(p));
}

static bool LoadHookBackend(void) {
    Hook = (HookFunction)dlsym(RTLD_DEFAULT, "MSHookFunction");
    if (Hook) return true;
    const char *paths[] = {
        "/usr/lib/libellekit.dylib",
        "/usr/lib/libsubstrate.dylib",
        "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
        "/var/jb/usr/lib/libellekit.dylib",
        "/var/jb/usr/lib/libsubstrate.dylib",
        "libellekit.dylib",
        "libsubstrate.dylib"
    };
    using Root = const char *(*)(const char *);
    Root root = (Root)dlsym(RTLD_DEFAULT, "jbroot");
    for (const char *path : paths) {
        const char *resolved = (path[0] == '/' && root) ? root(path) : path;
        if (!resolved) continue;
        void *handle = dlopen(resolved, RTLD_NOW | RTLD_GLOBAL);
        if (handle) Hook = (HookFunction)dlsym(handle, "MSHookFunction");
        if (Hook) return true;
    }
    return false;
}

static bool InstallGaussianHooks(void) {
    if (HooksAttempted) return HooksInstalled;
    HooksAttempted = true;
    if (!LoadHookBackend()) { Log("MSHookFunction unavailable"); return false; }
    uintptr_t identity = Symbols.gaussianVtable[0];
    uintptr_t edge = Symbols.gaussianVtable[Symbols.edgeInfoSlot];
    uintptr_t render = Symbols.gaussianVtable[Symbols.renderSlot];
    bool skipAll = access(LQC_IDENTITY_PATH, F_OK) == 0;
    if (skipAll) {
        IdentityProbe previous{};
        int fd = open(LQC_IDENTITY_PATH, O_RDONLY | O_CLOEXEC);
        if (fd >= 0) {
            ssize_t length = read(fd, &previous, sizeof(previous));
            close(fd);
            if (length == sizeof(previous) && previous.magic == 0x4C514749U &&
                previous.version == 1 && previous.stage == 0) {
                WriteProbe(identity, 1);
            }
        }
    }
    void *previous = nullptr;
    if (!skipAll && WriteProbe(identity, 0)) {
        Hook((void *)LQCStripCode(identity), (void *)LQCStripCode((uintptr_t)&Identity), &previous);
        unlink(LQC_IDENTITY_PATH);
        PreviousIdentity = (IdentityFunction)LQCMakeCallable((uintptr_t)previous);
    } else {
        PreviousIdentity = (IdentityFunction)LQCMakeCallable(identity);
    }
    if (!PreviousIdentity) return false;

    previous = nullptr;
    if (!skipAll && WriteProbe(edge, 2)) {
        Hook((void *)LQCStripCode(edge), (void *)LQCStripCode((uintptr_t)&LQCEdgeForward), &previous);
        unlink(LQC_IDENTITY_PATH);
        LQCCoreEdge = LQCMakeCallable((uintptr_t)previous);
    } else {
        LQCCoreEdge = LQCMakeCallable(edge);
    }
    if (!LQCCoreEdge) return false;

    previous = nullptr;
    if (!skipAll && WriteProbe(render, 2)) {
        uintptr_t replacement = Major < 15 ? (uintptr_t)&Render14 : (uintptr_t)&Render13;
        Hook((void *)LQCStripCode(render), (void *)LQCStripCode(replacement), &previous);
        unlink(LQC_IDENTITY_PATH);
        previous = LQCMakeCallable((uintptr_t)previous);
    } else {
        previous = LQCMakeCallable(render);
    }
    if (Major < 15) PreviousRender14 = (LQCGaussianRender14)previous;
    else PreviousRender13 = (LQCGaussianRender13)previous;
    HooksInstalled = previous != nullptr;
    return HooksInstalled;
}

static void PreferencesChanged(CFNotificationCenterRef, void *, CFStringRef, const void *, CFDictionaryRef) {
    LoadPreferences();
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFSTR(LQC_PARAMETERS_RELOADED_NOTIFY), NULL, NULL, true);
}

static void Add(uint32_t atom, const void *descriptor, Route route) {
    if (!atom || !descriptor) return;
    os_unfair_lock_lock(&HostLock);
    Routes()[atom] = route;
    bool first = Registered().insert(atom).second;
    os_unfair_lock_unlock(&HostLock);
    if (first) Symbols.addFilter(atom, descriptor);
}

static void AddName(NSString *name, const void *descriptor, Route route) {
    Add(Symbols.internAtom(name.UTF8String), descriptor, route);
}

static void RegisterFilters(void) {
    if (Installed) return;
    if (!Symbols.filterTableSlot || !Symbols.gaussianVtable) return;
#if __has_feature(ptrauth_calls)
    const bool hookMode = true;
#else
    const bool hookMode = Major < 15 || Major >= 17 ||
        access("/var/mobile/Library/Accessibility/liquidclock-force-hook", F_OK) == 0;
#endif
    if (hookMode && !InstallGaussianHooks()) { Log("Gaussian hooks unavailable"); return; }
    if (!*Symbols.filterTableSlot) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250000000), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            RegisterFilters();
        });
        return;
    }
    const void *descriptor = Symbols.gaussianDescriptor;
    if (!hookMode) {
        PreviousRender13 = (LQCGaussianRender13)LQCMakeCallable(Symbols.gaussianVtable[Symbols.renderSlot]);
        LQCCoreEdge = LQCMakeCallable(Symbols.gaussianVtable[Symbols.edgeInfoSlot]);
        if (!PreviousRender13 || !LQCCoreEdge) return;
        uintptr_t *vtable = (uintptr_t *)mmap(NULL, 0xb0, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
        if (vtable == MAP_FAILED) return;
        memcpy(vtable, Symbols.gaussianVtable, 0xb0);
        vtable[0] = LQCStripCode((uintptr_t)&DirectIdentity);
        vtable[Symbols.edgeInfoSlot] = LQCStripCode((uintptr_t)&LQCEdgeForward);
        vtable[Symbols.renderSlot] = LQCStripCode((uintptr_t)&LQCRender13);
        uintptr_t *context = (uintptr_t *)mmap(NULL, 0x100, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
        if (context == MAP_FAILED) { munmap(vtable, 0xb0); return; }
        context[0] = (uintptr_t)vtable;
        descriptor = context;
    }
    LQCRendererBindings bindings{};
    bindings.layout = LQCRenderLayoutForOS(Major, Symbols.commandBufferOffset);
    bindings.previousRender13 = PreviousRender13;
    bindings.previousRender14 = PreviousRender14;
    bindings.stopEncoders = Symbols.stopEncoders;
    bindings.copyResolvedHost = CopyHost;
    bindings.logMessage = Log;
    if (!LQCRenderConfigure(&bindings)) { Log("renderer binding failed"); return; }

    LoadPreferences();
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, PreferencesChanged,
        CFSTR(LQC_PREFS_CHANGED_NOTIFY), NULL, CFNotificationSuspensionBehaviorCoalesce);
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, PreferencesChanged,
        CFSTR("com.ning.liquidclock/StateUpdated"), NULL, CFNotificationSuspensionBehaviorCoalesce);

    uint32_t base = Symbols.internAtom(LQCBottomHosts[0].filterName);
    Hosts[0].atom = base;
    Add(base, descriptor, {0, false});
    AddName([[NSString stringWithUTF8String:LQCBottomHosts[0].filterName] stringByAppendingString:@".refresh"], descriptor, {0, false});

    NSString *clockName = [NSString stringWithUTF8String:LQCBottomHosts[1].filterName];
    uint32_t clockAtom = Symbols.internAtom(clockName.UTF8String);
    Hosts[1].atom = clockAtom;
    Add(clockAtom, descriptor, {1, false});
    AddName([clockName stringByAppendingString:@".refresh"], descriptor, {1, false});
    NSString *clockDark = [clockName stringByAppendingString:@".dark"];
    AddName(clockDark, descriptor, {1, true});
    AddName([clockDark stringByAppendingString:@".refresh"], descriptor, {1, true});

    Installed = true;
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFSTR(LQC_PARAMETERS_RELOADED_NOTIFY), NULL, NULL, true);
    Log("LiquidClock filters registered");
}
} // namespace

void LQCInstallBackboard(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        @autoreleasepool {
            if (![NSProcessInfo.processInfo.processName isEqualToString:@"backboardd"]) return;
            Major = (unsigned)NSProcessInfo.processInfo.operatingSystemVersion.majorVersion;
            if (!StartGuard()) return;
            if (!LQCResolveSymbols(&Symbols, Major)) { Log(LQCResolverLastError()); return; }
            if (Symbols.commandBufferOffset < 0) Log("command-buffer offset unresolved");
            RegisterFilters();
        }
    });
}

__attribute__((constructor)) static void LQCBackboardInit(void) {
    LQCInstallBackboard();
}
