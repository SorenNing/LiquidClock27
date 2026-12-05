#import "LQCRuntime.h"
#import "LQCIntegration.h"
#import "LQCEditor.h"

__attribute__((constructor)) static void LQCFrontendInit(void) {
    @autoreleasepool {
        if (!LQCIsProcessEligibleForClock()) return;
        LQCInitializeRuntime();
        LQCInstallClockFrontend();
        LQCInstallClockEditor();
    }
}
