#pragma once
#import <UIKit/UIKit.h>

@class LQCClockState;
BOOL LQCEditorContainsView(UIView *view);
LQCClockState *LQCEditorStateForHost(UIView *host);
#ifdef __cplusplus
extern "C" {
#endif
void LQCInstallClockEditor(void);
#ifdef __cplusplus
}
#endif
