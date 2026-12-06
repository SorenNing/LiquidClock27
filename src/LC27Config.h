#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>

#define LC27_DOMAIN              "com.ning.liquidclock"
#define LC27_NOTIFY_PREFS        "com.ning.liquidclock/PrefsChanged"
#define LC27_NOTIFY_MIRROR       "com.ning.liquidclock/MirrorUpdated"
#define LC27_NOTIFY_EDITOR_SAVE  "com.ning.liquidclock/EditorSave"
#define LC27_SLOT_STATE_A        "com.ning.liquidclock.slot/StateA"
#define LC27_SLOT_STATE_B        "com.ning.liquidclock.slot/StateB"
#define LC27_SLOT_EDITOR_COMMIT  "com.ning.liquidclock.slot/EditorCommit"

namespace LC27 {

enum FontStyle : uint8_t {
    FontSFAdaptive     = 0, // .SFAdaptiveNumeric-Regular
    FontSFAdaptiveSoft = 1, // .SFAdaptiveSoftNumeric-Regular
    FontNewYork        = 2, // .NewYorkNumeric-Light
};

enum ColorMode : uint8_t {
    ColorGlass   = 0, // Pure LiquidGlassEngine refraction + rim
    ColorSolid   = 1, // Tinted glass / custom hex color
    ColorRainbow = 2, // Multi-stop gradient overlay
};

struct Config {
    bool      enabled          = true;
    FontStyle fontStyle        = FontSFAdaptive;
    bool      adaptiveAvoid    = true;
    ColorMode colorMode        = ColorGlass;
    double    heightAxis       = 420.0; // HGHT 100..500
    double    sizeScale        = 1.05;  // 0.65..1.80
    double    widthAxis        = 100.0; // 60..100
    double    weightAxis       = 480.0; // 100..900
    double    softnessAxis     = 20.0;  // 0..100
    double    clarity          = 0.58;  // 0.0..1.0
    double    refraction       = 2.40;  // 0.0..4.5
    bool      dispersion       = true;
    uint32_t  customRGB        = 0xFFFFFFu;
};

struct TightBox {
    double x, y, w, h;
    double areaRatioToCanvas;
};

// Pure C++ math helpers (unit-tested natively in tools/test_adaptive_math.cpp)
static constexpr uint16_t kSlotMagicA = 0x5A3u; // 11-bit magic
static constexpr uint16_t kSlotMagicB = 0x6C5u; // 11-bit magic
static constexpr uint16_t kCommitMagic = 0x7D1u;

inline uint64_t packStateA(const Config &c) {
    uint64_t v = 0;
    uint64_t hHalf = (uint64_t)std::clamp((int)std::lround(c.heightAxis * 2.0), 200, 1000);   // 10 bits
    uint64_t sStep = (uint64_t)std::clamp((int)std::lround(c.sizeScale * 100.0), 65, 180);    // 8 bits
    uint64_t wAxis = (uint64_t)std::clamp((int)std::lround(c.widthAxis), 60, 100);            // 7 bits
    uint64_t wg    = (uint64_t)std::clamp((int)std::lround(c.weightAxis), 100, 900);          // 10 bits
    uint64_t soft  = (uint64_t)std::clamp((int)std::lround(c.softnessAxis), 0, 100);          // 7 bits
    v |= (uint64_t)(kSlotMagicA & 0x7FFu);                 // [0..10]
    v |= (uint64_t)(c.enabled ? 1u : 0u) << 11;            // [11]
    v |= (uint64_t)(c.fontStyle & 3u) << 12;               // [12..13]
    v |= (uint64_t)(c.adaptiveAvoid ? 1u : 0u) << 14;      // [14]
    v |= (uint64_t)(c.colorMode & 3u) << 15;               // [15..16]
    v |= (uint64_t)(c.dispersion ? 1u : 0u) << 17;         // [17]
    v |= (hHalf & 0x3FFu) << 18;                           // [18..27]
    v |= (sStep & 0xFFu) << 28;                            // [28..35]
    v |= (wAxis & 0x7Fu) << 36;                            // [36..42]
    v |= (wg & 0x3FFu) << 43;                              // [43..52]
    v |= (soft & 0x7Fu) << 53;                             // [53..59]
    return v;
}

inline bool unpackStateA(uint64_t raw, Config &c) {
    if ((raw & 0x7FFu) != kSlotMagicA) return false;
    c.enabled       = ((raw >> 11) & 1u) != 0;
    uint32_t fs     = (uint32_t)((raw >> 12) & 3u);
    c.fontStyle     = (fs <= FontNewYork) ? (FontStyle)fs : FontSFAdaptive;
    c.adaptiveAvoid = ((raw >> 14) & 1u) != 0;
    uint32_t cm     = (uint32_t)((raw >> 15) & 3u);
    c.colorMode     = (cm <= ColorRainbow) ? (ColorMode)cm : ColorGlass;
    c.dispersion    = ((raw >> 17) & 1u) != 0;
    c.heightAxis    = std::clamp(double((raw >> 18) & 0x3FFu) * 0.5, 100.0, 500.0);
    c.sizeScale     = std::clamp(double((raw >> 28) & 0xFFu) * 0.01, 0.65, 1.80);
    c.widthAxis     = std::clamp(double((raw >> 36) & 0x7Fu), 60.0, 100.0);
    c.weightAxis    = std::clamp(double((raw >> 43) & 0x3FFu), 100.0, 900.0);
    c.softnessAxis  = std::clamp(double((raw >> 53) & 0x7Fu), 0.0, 100.0);
    return true;
}

inline uint64_t packStateB(const Config &c) {
    uint64_t v = 0;
    uint64_t cl  = (uint64_t)std::clamp((int)std::lround(c.clarity * 100.0), 0, 100);
    uint64_t ref = (uint64_t)std::clamp((int)std::lround(c.refraction * 100.0), 0, 450);
    v |= (uint64_t)(kSlotMagicB & 0x7FFu);                 // [0..10]
    v |= (cl & 0x7Fu) << 11;                               // [11..17]
    v |= (ref & 0x1FFu) << 18;                             // [18..26]
    v |= (uint64_t)(c.customRGB & 0xFFFFFFu) << 27;        // [27..50]
    return v;
}

inline bool unpackStateB(uint64_t raw, Config &c) {
    if ((raw & 0x7FFu) != kSlotMagicB) return false;
    c.clarity    = std::clamp(double((raw >> 11) & 0x7Fu) * 0.01, 0.0, 1.0);
    c.refraction = std::clamp(double((raw >> 18) & 0x1FFu) * 0.01, 0.0, 4.5);
    c.customRGB  = (uint32_t)((raw >> 27) & 0xFFFFFFu);
    return true;
}

inline uint64_t packEditorCommit(double heightAxis, double sizeScale, double widthAxis, uint16_t nonce) {
    uint64_t hHalf = (uint64_t)std::clamp((int)std::lround(heightAxis * 2.0), 200, 1000);
    uint64_t sStep = (uint64_t)std::clamp((int)std::lround(sizeScale * 100.0), 65, 180);
    uint64_t wAxis = (uint64_t)std::clamp((int)std::lround(widthAxis), 60, 100);
    uint64_t v = (uint64_t)(kCommitMagic & 0x7FFu);
    v |= (hHalf & 0x3FFu) << 11;
    v |= (sStep & 0xFFu) << 21;
    v |= (wAxis & 0x7Fu) << 29;
    v |= (uint64_t)(nonce & 0xFFFFu) << 36;
    return v;
}

inline bool unpackEditorCommit(uint64_t raw, double &heightAxis, double &sizeScale, double &widthAxis, uint16_t &nonce) {
    if ((raw & 0x7FFu) != kCommitMagic) return false;
    heightAxis = std::clamp(double((raw >> 11) & 0x3FFu) * 0.5, 100.0, 500.0);
    sizeScale  = std::clamp(double((raw >> 21) & 0xFFu) * 0.01, 0.65, 1.80);
    widthAxis  = std::clamp(double((raw >> 29) & 0x7Fu), 60.0, 100.0);
    nonce      = (uint16_t)((raw >> 36) & 0xFFFFu);
    return true;
}

// Compute compact bounding box strictly enclosing rendered digits + safe bezel padding
inline TightBox computeTightBox(double glyphMinX, double glyphMinY, double glyphW, double glyphH,
                                double padPt, double canvasW, double canvasH) {
    double x0 = std::floor(std::max(0.0, glyphMinX - padPt));
    double y0 = std::floor(std::max(0.0, glyphMinY - padPt));
    double x1 = std::ceil(std::min(canvasW, glyphMinX + glyphW + padPt));
    double y1 = std::ceil(std::min(canvasH, glyphMinY + glyphH + padPt));
    double w = std::max(4.0, x1 - x0);
    double h = std::max(4.0, y1 - y0);
    double ratio = (canvasW > 1.0 && canvasH > 1.0) ? ((w * h) / (canvasW * canvasH)) : 1.0;
    return {x0, y0, w, h, ratio};
}

// Analytic HGHT solver: estimates optimal HGHT in O(1) directly from available vertical room
inline double solveAdaptiveHeightAxis(double targetHGHT, double naturalDigitH, double availableH) {
    if (!std::isfinite(availableH) || availableH <= 0.0 || naturalDigitH <= 1.0) {
        return std::clamp(targetHGHT, 100.0, 500.0);
    }
    if (naturalDigitH <= availableH) {
        return std::clamp(targetHGHT, 100.0, 500.0);
    }
    // ADTNumeric scales nearly linearly with HGHT (100 -> ~0.205x of 500)
    const double ratio = std::clamp(availableH / naturalDigitH, 0.15, 1.0);
    const double est = 100.0 + (targetHGHT - 100.0) * std::clamp((ratio - 0.205) / 0.795, 0.0, 1.0);
    return std::clamp(est, 100.0, std::clamp(targetHGHT, 100.0, 500.0));
}

// Compute drag delta -> updated (heightAxis, sizeScale, widthAxis) for editor resize handle
struct DragResult {
    double heightAxis;
    double sizeScale;
    double widthAxis;
};

inline DragResult computeDragGeometry(double startHeight, double startScale, double startWidth,
                                      double dxPt, double dyPt) {
    double nextHeight = std::clamp(startHeight + dyPt * 1.45, 100.0, 500.0);
    double nextScale  = std::clamp(startScale + dxPt * 0.0028, 0.65, 1.80);
    double nextWidth  = std::clamp(startWidth + dxPt * 0.18, 60.0, 100.0);
    return {nextHeight, nextScale, nextWidth};
}

} // namespace LC27

#ifdef __OBJC__
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

FOUNDATION_EXPORT NSString * const LC27ConfigDidChangeNotification;

LC27::Config LC27CurrentConfig(void);
void LC27ReloadConfig(void);
void LC27InitializeConfigMirror(void);
void LC27CommitEditorGeometry(double heightAxis, double sizeScale, double widthAxis);
BOOL LC27IsSpringBoard(void);
BOOL LC27IsAllowedClockProcess(void);
UIColor *LC27ColorFromRGB(uint32_t rgb);
#endif
