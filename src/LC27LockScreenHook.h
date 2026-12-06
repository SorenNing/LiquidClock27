#pragma once
#import <UIKit/UIKit.h>

void LC27InstallLockScreenHooks(void);
void LC27RefreshAllLockScreenClocks(void);
BOOL LC27HookMethod(const char *className, const char *selectorName, IMP replacement, IMP *outOrig);
