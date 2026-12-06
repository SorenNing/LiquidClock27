#import "LC27Config.h"
#import "LC27EngineBridge.h"
#import "LC27AdaptiveFont.h"
#import "LC27LockScreenHook.h"
#import "LC27EditorHandle.h"

__attribute__((constructor))
static void LC27Entry(void) {
    @autoreleasepool {
        if (!LC27IsAllowedClockProcess()) return;
        LC27InitializeConfigMirror();
        LC27LoadGlassEngineSDK();
        (void)LC27FontCatalog.shared;
        LC27InstallLockScreenHooks();
        LC27InstallEditorHandleHooks();
    }
}
