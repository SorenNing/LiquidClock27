#pragma once
#include <algorithm>
#include <cmath>
#include <limits>

namespace LQCAdaptiveGeometry {

constexpr double kMinHGHT = 100.0;
constexpr double kMaxHGHT = 500.0;
constexpr double kMinWidth = 60.0;
constexpr double kMaxWidth = 100.0;
constexpr double kMinWeight = 1.0;
constexpr double kMaxWeight = 1000.0;
constexpr double kMinSoftness = 0.0;
constexpr double kMaxSoftness = 100.0;
constexpr double kMinSizeScale = 0.60;
constexpr double kMaxSizeScale = 2.00;
constexpr double kMinGlassClarity = 0.0;
constexpr double kMaxGlassClarity = 100.0;
constexpr double kVerticalInsets = 24.0;
constexpr double kTopInset = 18.0;
constexpr double kObstacleGap = 10.0;

// Derived from iOS 27.3 CoverSheetKit.AdaptiveTimeParameters portrait profile:
// Expands pointSize from compact baseline (~96pt) to full-screen large time (~136pt)
// alongside HGHT (100->500) with tightened tracking so 4 digits span ~90% screen width.
struct AdaptiveFontParams {
    double pointSize = 100.0;
    double heightAxis = 500.0;
    double widthAxis = 100.0;
    double weightAxis = 480.0;
    double softnessAxis = 20.0;
    double tracking = 0.0;
    bool valid = false;
};

inline double unitCurve27(double t) {
    t = std::clamp(t, 0.0, 1.0);
    return 1.0 - std::pow(1.0 - t, 1.48);
}

inline AdaptiveFontParams resolveFontParams(
    bool adaptiveMode,
    double containerWidth,
    double baseNativePointSize,
    double targetHeightAxis,
    double userSizeScale,
    double userWidthAxis,
    double userWeightAxis,
    double userSoftnessAxis)
{
    AdaptiveFontParams out;
    if (!std::isfinite(containerWidth) || containerWidth <= 10.0) containerWidth = 430.0;
    if (!std::isfinite(baseNativePointSize) || baseNativePointSize <= 10.0) baseNativePointSize = 96.0;

    const double clampedHGHT = std::clamp(std::isfinite(targetHeightAxis) ? targetHeightAxis : 500.0, kMinHGHT, kMaxHGHT);
    const double clampedScale = std::clamp(std::isfinite(userSizeScale) ? userSizeScale : 1.05, kMinSizeScale, kMaxSizeScale);
    const double clampedWidth = std::clamp(std::isfinite(userWidthAxis) ? userWidthAxis : 100.0, kMinWidth, kMaxWidth);
    const double clampedWeight = std::clamp(std::isfinite(userWeightAxis) ? userWeightAxis : 480.0, kMinWeight, kMaxWeight);
    const double clampedSoft = std::clamp(std::isfinite(userSoftnessAxis) ? userSoftnessAxis : 20.0, kMinSoftness, kMaxSoftness);

    out.heightAxis = clampedHGHT;
    out.widthAxis = clampedWidth;
    out.weightAxis = clampedWeight;
    out.softnessAxis = clampedSoft;

    if (adaptiveMode) {
        const double t = unitCurve27((clampedHGHT - kMinHGHT) / (kMaxHGHT - kMinHGHT));
        const double screenScale = std::clamp(containerWidth / 430.0, 0.78, 1.35);
        const double minAdaptivePt = std::max(baseNativePointSize, 96.0 * screenScale);
        const double maxAdaptivePt = 136.0 * screenScale;
        const double linkedPt = minAdaptivePt + (maxAdaptivePt - minAdaptivePt) * t;
        out.pointSize = linkedPt * clampedScale;
        out.tracking = -11.0 * screenScale * t * clampedScale;
    } else {
        out.pointSize = baseNativePointSize * clampedScale;
        out.tracking = -4.0 * clampedScale * ((clampedHGHT - kMinHGHT) / (kMaxHGHT - kMinHGHT));
    }
    out.valid = std::isfinite(out.pointSize) && out.pointSize > 1.0;
    return out;
}

inline double verticalScale(double glyphHeight, double available) {
    if (!(glyphHeight > 0.0) || !std::isfinite(glyphHeight)) return 1.0;
    if (!std::isfinite(available)) return 1.0;
    return std::clamp((available - kVerticalInsets) / glyphHeight, 0.0, 1.0);
}

struct Placement {
    double x = 0.0;
    double y = 0.0;
    double scaleX = 1.0;
    double scaleY = 1.0;
    bool valid = false;
    double mapX(double v) const { return std::fma(v, scaleX, x); }
    double mapY(double v) const { return std::fma(v, scaleY, y); }
};

inline Placement placeGlyph(
    double glyphWidth,
    double glyphHeight,
    double centerX,
    double hostTop,
    double canvasWidth,
    double containerWidth,
    double available)
{
    Placement p;
    if (!(glyphWidth > 0.0 && glyphHeight > 0.0 && canvasWidth > 0.0) ||
        !std::isfinite(glyphWidth) || !std::isfinite(glyphHeight) ||
        !std::isfinite(centerX) || !std::isfinite(hostTop) ||
        !std::isfinite(canvasWidth) || !std::isfinite(containerWidth)) {
        return p;
    }
    const double maxSafeWidth = std::max(120.0, containerWidth * 0.935);
    const double sx = glyphWidth > maxSafeWidth ? (maxSafeWidth / glyphWidth) : 1.0;
    const double effectiveW = glyphWidth * sx;
    p.scaleX = sx;
    p.scaleY = verticalScale(glyphHeight, available);
    p.x = centerX - effectiveW * 0.5;
    p.y = hostTop + kTopInset;
    p.valid = p.scaleY > 0.0 && p.scaleX > 0.0;
    return p;
}

inline double obstacleTop(double x, double y, double w, double h,
                          double left, double right, double hostTop, bool isControl) {
    if (!std::isfinite(x) || !std::isfinite(y) || !std::isfinite(w) || !std::isfinite(h) ||
        w < (isControl ? 12.0 : 50.0) || h < (isControl ? 5.0 : 10.0) ||
        x + w <= left || x >= right || y + h <= hostTop + kTopInset) {
        return std::numeric_limits<double>::infinity();
    }
    return y;
}

inline double releaseCeiling(double prior, double target, double freeCeiling, double dt) {
    target = std::min(target, freeCeiling);
    if (!std::isfinite(prior) || target <= prior || dt >= 0.25) return target;
    const double next = target - (target - prior) * std::exp(-std::max(0.0, dt) / 0.060);
    return (target - next < 0.20) ? target : next;
}

struct EditorDragResult {
    double heightAxis = 500.0;
    double sizeScale = 1.05;
    double widthAxis = 100.0;
    bool valid = false;
};

inline EditorDragResult dragHeightFromDelta(
    double startHeightAxis,
    double startSizeScale,
    double startWidthAxis,
    double startBoxHeight,
    double dy)
{
    EditorDragResult r;
    if (!std::isfinite(startHeightAxis) || !std::isfinite(startSizeScale) ||
        !std::isfinite(startWidthAxis) || !std::isfinite(startBoxHeight) ||
        startBoxHeight < 20.0 || !std::isfinite(dy)) {
        return r;
    }
    const double spanPts = 230.0;
    const double deltaHGHT = (dy / spanPts) * (kMaxHGHT - kMinHGHT);
    r.heightAxis = std::clamp(startHeightAxis + deltaHGHT, kMinHGHT, kMaxHGHT);
    r.sizeScale = std::clamp(startSizeScale, kMinSizeScale, kMaxSizeScale);
    r.widthAxis = std::clamp(startWidthAxis, kMinWidth, kMaxWidth);
    r.valid = true;
    return r;
}

} // namespace LQCAdaptiveGeometry
