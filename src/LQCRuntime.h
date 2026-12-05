#pragma once
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

extern NSString * const LQCPreferenceDomain;
extern NSString * const LQCPrefsChangedNotification;
extern NSString * const LQCStateUpdatedNotification;
extern NSString * const LQCEditorCommitNotification;
extern NSString * const LQCBackboardSafeModeNotification;

void LQCInitializeRuntime(void);
void LQCReloadPreferences(void);
void LQCPublishStateSlots(void);
BOOL LQCIsSpringBoardProcess(void);
BOOL LQCIsEditorExtensionProcess(void);
BOOL LQCIsProcessEligibleForClock(void);
BOOL LQCIsSafeModeActive(void);

id LQCPreference(NSString *key, id fallback);
BOOL LQCEnabled(NSString *key);
double LQCNumber(NSString *key, double fallback, double minimum, double maximum);
NSInteger LQCInteger(NSString *key, NSInteger fallback, NSInteger minimum, NSInteger maximum);
NSString *LQCString(NSString *key, NSString *fallback);

void LQCSetEditorOverride(NSDictionary *overrides);
void LQCCommitEditorGeometry(double height, double sizeScale, double width);
NSDictionary *LQCStoredGeometrySnapshot(void);

NSString *LQCProcessIdentifier(void);
id LQCSafeValueForKey(id object, NSString *key);
void LQCLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);

BOOL LQCHookInstance(const char *className, const char *selectorName, IMP replacement, IMP *previous, const char *typeEncoding);
BOOL LQCHookClass(const char *className, const char *selectorName, IMP replacement, IMP *previous, const char *typeEncoding);

void LQCInstallClockFrontend(void);
void LQCInstallClockEditor(void);

#ifndef LQC_PACKED_STATE_STRUCT_DEFINED
#define LQC_PACKED_STATE_STRUCT_DEFINED
typedef struct LQCPackedMainState {
    uint8_t valid;
    uint8_t seq;
    uint8_t enabled;
    uint8_t fontStyle;
    uint8_t adaptiveMode;
    uint8_t colorMode;
    uint8_t hideNCVisuals;
    uint8_t dispersionEnabled;
    uint16_t weight;       // 1..1000
    uint16_t heightHalf;   // 200..1000 (0.5pt steps => 100.0..500.0)
    uint8_t scaleStep;     // 60..200 (0.01 steps => 0.60..2.00)
    uint8_t width;         // 60..100
    uint8_t softness;      // 0..100
    uint8_t glassClarity;  // 0..100
} LQCPackedMainState;
#endif

uint64_t LQCPackMainState(LQCPackedMainState state);
BOOL LQCUnpackMainState(uint64_t raw, LQCPackedMainState *outState);

uint64_t LQCPackCommitState(uint16_t heightHalf, uint8_t scaleStep, uint8_t width, uint8_t seq);
BOOL LQCUnpackCommitState(uint64_t raw, uint16_t *outHeightHalf, uint8_t *outScaleStep, uint8_t *outWidth, uint8_t *outSeq);

uint64_t LQCPackColorSlot(uint32_t customRGBA, uint32_t rain4RGB);
BOOL LQCUnpackColorSlot(uint64_t raw, uint32_t *outCustomRGBA, uint32_t *outRain4RGB);

uint64_t LQCPackRainbowPair(uint32_t rgbA, uint32_t rgbB, uint16_t magic15);
BOOL LQCUnpackRainbowPair(uint64_t raw, uint16_t expectedMagic15, uint32_t *outA, uint32_t *outB);

#ifdef __cplusplus
}
#endif
