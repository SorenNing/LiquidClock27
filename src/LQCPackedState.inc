#include <stdint.h>
#include <stdbool.h>
#include <string.h>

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
    uint16_t weight;
    uint16_t heightHalf;
    uint8_t scaleStep;
    uint8_t width;
    uint8_t softness;
    uint8_t glassClarity;
} LQCPackedMainState;
#endif

#ifndef __OBJC__
typedef signed char BOOL;
#ifndef YES
#define YES ((BOOL)1)
#endif
#ifndef NO
#define NO ((BOOL)0)
#endif
#endif

static inline uint32_t LQCClampU32(uint32_t v, uint32_t lo, uint32_t hi) {
    return v < lo ? lo : (v > hi ? hi : v);
}

uint64_t LQCPackMainState(LQCPackedMainState state) {
    if (!state.valid) return 0ULL;
    uint64_t enabled = state.enabled ? 1ULL : 0ULL;
    uint64_t fontStyle = (uint64_t)LQCClampU32(state.fontStyle, 0U, 2U);
    uint64_t adaptiveMode = state.adaptiveMode ? 1ULL : 0ULL;
    uint64_t colorMode = (uint64_t)LQCClampU32(state.colorMode, 0U, 2U);
    uint64_t hideNC = state.hideNCVisuals ? 1ULL : 0ULL;
    uint64_t dispersion = state.dispersionEnabled ? 1ULL : 0ULL;
    uint64_t weight = (uint64_t)LQCClampU32(state.weight, 1U, 1000U);
    uint64_t heightHalf = (uint64_t)LQCClampU32(state.heightHalf, 200U, 1000U);
    uint64_t scaleStep = (uint64_t)LQCClampU32(state.scaleStep, 60U, 200U);
    uint64_t width = (uint64_t)LQCClampU32(state.width, 60U, 100U);
    uint64_t softness = (uint64_t)LQCClampU32(state.softness, 0U, 100U);
    uint64_t clarity = (uint64_t)LQCClampU32(state.glassClarity, 0U, 100U);
    uint64_t seq = (uint64_t)(state.seq & 0x3FU);

    return (enabled << 0) |
           (fontStyle << 1) |
           (adaptiveMode << 3) |
           (colorMode << 4) |
           (hideNC << 6) |
           (dispersion << 7) |
           (weight << 8) |
           (heightHalf << 18) |
           (scaleStep << 28) |
           (width << 36) |
           (softness << 43) |
           (clarity << 50) |
           (seq << 57) |
           (1ULL << 63);
}

BOOL LQCUnpackMainState(uint64_t raw, LQCPackedMainState *outState) {
    if (!outState || !(raw >> 63)) return NO;
    LQCPackedMainState s{};
    s.valid = 1;
    s.enabled = (uint8_t)((raw >> 0) & 0x1U);
    s.fontStyle = (uint8_t)((raw >> 1) & 0x3U);
    s.adaptiveMode = (uint8_t)((raw >> 3) & 0x1U);
    s.colorMode = (uint8_t)((raw >> 4) & 0x3U);
    s.hideNCVisuals = (uint8_t)((raw >> 6) & 0x1U);
    s.dispersionEnabled = (uint8_t)((raw >> 7) & 0x1U);
    s.weight = (uint16_t)((raw >> 8) & 0x3FFU);
    s.heightHalf = (uint16_t)((raw >> 18) & 0x3FFU);
    s.scaleStep = (uint8_t)((raw >> 28) & 0xFFU);
    s.width = (uint8_t)((raw >> 36) & 0x7FU);
    s.softness = (uint8_t)((raw >> 43) & 0x7FU);
    s.glassClarity = (uint8_t)((raw >> 50) & 0x7FU);
    s.seq = (uint8_t)((raw >> 57) & 0x3FU);

    if (s.fontStyle > 2 || s.colorMode > 2) return NO;
    if (s.weight < 1 || s.weight > 1000) return NO;
    if (s.heightHalf < 200 || s.heightHalf > 1000) return NO;
    if (s.scaleStep < 60 || s.scaleStep > 200) return NO;
    if (s.width < 60 || s.width > 100) return NO;
    if (s.softness > 100 || s.glassClarity > 100) return NO;
    *outState = s;
    return YES;
}

uint64_t LQCPackCommitState(uint16_t heightHalf, uint8_t scaleStep, uint8_t width, uint8_t seq) {
    uint64_t h = (uint64_t)LQCClampU32(heightHalf, 200U, 1000U);
    uint64_t sc = (uint64_t)LQCClampU32(scaleStep, 60U, 200U);
    uint64_t w = (uint64_t)LQCClampU32(width, 60U, 100U);
    uint64_t sq = (uint64_t)seq;
    return (h << 0) |
           (sc << 10) |
           (w << 18) |
           (sq << 25) |
           (0x4C51ULL << 47) |
           (1ULL << 63);
}

BOOL LQCUnpackCommitState(uint64_t raw, uint16_t *outHeightHalf, uint8_t *outScaleStep, uint8_t *outWidth, uint8_t *outSeq) {
    if (!(raw >> 63)) return NO;
    if (((raw >> 47) & 0xFFFFULL) != 0x4C51ULL) return NO;
    uint16_t h = (uint16_t)((raw >> 0) & 0x3FFU);
    uint8_t sc = (uint8_t)((raw >> 10) & 0xFFU);
    uint8_t w = (uint8_t)((raw >> 18) & 0x7FU);
    uint8_t sq = (uint8_t)((raw >> 25) & 0xFFU);
    if (h < 200 || h > 1000 || sc < 60 || sc > 200 || w < 60 || w > 100) return NO;
    if (outHeightHalf) *outHeightHalf = h;
    if (outScaleStep) *outScaleStep = sc;
    if (outWidth) *outWidth = w;
    if (outSeq) *outSeq = sq;
    return YES;
}

uint64_t LQCPackColorSlot(uint32_t customRGBA, uint32_t rain4RGB) {
    return (uint64_t)customRGBA |
           ((uint64_t)(rain4RGB & 0xFFFFFFU) << 32) |
           (0xA5ULL << 56);
}

BOOL LQCUnpackColorSlot(uint64_t raw, uint32_t *outCustomRGBA, uint32_t *outRain4RGB) {
    if (((raw >> 56) & 0xFFULL) != 0xA5ULL) return NO;
    if (outCustomRGBA) *outCustomRGBA = (uint32_t)(raw & 0xFFFFFFFFULL);
    if (outRain4RGB) *outRain4RGB = (uint32_t)((raw >> 32) & 0xFFFFFFULL);
    return YES;
}

uint64_t LQCPackRainbowPair(uint32_t rgbA, uint32_t rgbB, uint16_t magic15) {
    return (uint64_t)(rgbA & 0xFFFFFFU) |
           ((uint64_t)(rgbB & 0xFFFFFFU) << 24) |
           ((uint64_t)(magic15 & 0x7FFFU) << 48) |
           (1ULL << 63);
}

BOOL LQCUnpackRainbowPair(uint64_t raw, uint16_t expectedMagic15, uint32_t *outA, uint32_t *outB) {
    if (!(raw >> 63)) return NO;
    if (((raw >> 48) & 0x7FFFULL) != (uint64_t)(expectedMagic15 & 0x7FFFU)) return NO;
    if (outA) *outA = (uint32_t)(raw & 0xFFFFFFU);
    if (outB) *outB = (uint32_t)((raw >> 24) & 0xFFFFFFU);
    return YES;
}
