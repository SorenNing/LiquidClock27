// Edge profile adapted from Theseus-derived rim renderer (Apache-2.0) and calibrated
// against iOS 27.3 QuartzCore CASDFGlassHighlightEffect / CASDFShadowEffect defaults.
// See resources/Rim-LICENSE and resources/Rim-NOTICE.
#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <limits>
#include <vector>

namespace LQCGlyphRaster {

constexpr double shadowSigma = 2.9;
constexpr double shadowOffset = 8.2;
constexpr double shadowOpacity = 0.055;
constexpr double rimGlowGain = 2.45;
constexpr double rimGlowWidthScale = 1.2;
constexpr double rimNearWidth = 1.5;
constexpr double rimFarWidth = 2.5;
constexpr double padding = 18.0;

inline void distanceLine(const float *input, float *output, int count, int *sites, double *cuts) {
    int last = -1;
    for (int x = 0; x < count; ++x) {
        if (!std::isfinite(input[x])) continue;
        double cut = -std::numeric_limits<double>::infinity();
        while (last >= 0) {
            const int p = sites[last];
            cut = (double(input[x]) + double(x) * x - input[p] - double(p) * p) / (2.0 * (x - p));
            if (cut > cuts[last]) break;
            --last;
        }
        sites[++last] = x;
        cuts[last] = last == 0 ? -std::numeric_limits<double>::infinity() : cut;
    }
    if (last < 0) {
        std::fill(output, output + count, std::numeric_limits<float>::infinity());
        return;
    }
    int j = 0;
    for (int x = 0; x < count; ++x) {
        while (j < last && cuts[j + 1] < x) ++j;
        const float dx = float(x - sites[j]);
        output[x] = dx * dx + input[sites[j]];
    }
}

inline std::vector<float> distance(const uint8_t *mask, int w, int h, bool toInk) {
    const int span = std::max(w, h);
    std::vector<float> field(w * h), in(span), out(span);
    std::vector<int> sites(span);
    std::vector<double> cuts(span);
    for (int y = 0; y < h; ++y) {
        for (int x = 0; x < w; ++x) {
            const double a = mask[y * w + x] / 255.0;
            const double amount = toInk ? a : 1.0 - a;
            const double remainder = amount > 0.0 ? (1.0 - amount) / amount : 0.0;
            in[x] = amount > 0.0 ? float(remainder * remainder) : std::numeric_limits<float>::infinity();
        }
        distanceLine(in.data(), field.data() + y * w, w, sites.data(), cuts.data());
    }
    for (int x = 0; x < w; ++x) {
        for (int y = 0; y < h; ++y) in[y] = field[y * w + x];
        distanceLine(in.data(), out.data(), h, sites.data(), cuts.data());
        for (int y = 0; y < h; ++y) field[y * w + x] = out[y];
    }
    return field;
}

inline std::vector<float> signedDistance(const uint8_t *mask, int w, int h) {
    auto outside = distance(mask, w, h, true);
    const auto inside = distance(mask, w, h, false);
    for (int i = 0; i < w * h; ++i) {
        const float delta = std::sqrt(outside[i]) - std::sqrt(inside[i]);
        const float magnitude = std::abs(delta);
        outside[i] = std::copysign(magnitude <= 1.0f ? 0.5f * magnitude : magnitude - 0.5f, delta);
    }
    return outside;
}

inline double coverage(double d, double nx, double ny) {
    const double major = std::max(std::abs(nx), std::abs(ny));
    const double minor = std::min(std::abs(nx), std::abs(ny));
    const double outer = (major + minor) / 2.0;
    const double offset = std::abs(d);
    if (offset >= outer) return d < 0.0 ? 1.0 : 0.0;
    if (offset <= (major - minor) / 2.0 || minor < 0.0001) {
        return std::clamp(0.5 - d / major, 0.0, 1.0);
    }
    const double tail = outer - offset;
    const double area = tail * tail / (2.0 * major * minor);
    return d < 0.0 ? 1.0 - area : area;
}

inline double profile(bool dark, double depth) {
    constexpr double darkGlow[] = {53, 38, 25, 10, 8, 7, 6, 5, 4, 4, 3, 3, 2, 2, 2, 1, 1};
    constexpr double lightGlow[] = {45, 32, 19, 8, 5, 4, 3, 2, 1, 1};
    const double *values = dark ? darkGlow : lightGlow;
    const int size = dark ? int(sizeof(darkGlow) / sizeof(*darkGlow)) : int(sizeof(lightGlow) / sizeof(*lightGlow));
    const double p = depth - 0.5;
    if (p >= size - 1) return 0.0;
    if (p <= 0.0) return values[0];
    const int i = int(p);
    return values[i] + (values[i + 1] - values[i]) * (p - i);
}

struct Rim { double shade, glow; };

inline Rim rim(double d, double nx, double ny, double inside, bool dark) {
    const double side = std::pow(nx * nx, 3.0);
    const double vertical = std::pow(ny * ny, 0.8);
    const double near = std::max(inside, coverage(d - rimNearWidth, nx, ny));
    const double far = std::max(near, coverage(d - rimFarWidth, nx, ny));
    double shade = (near - inside) * (dark ? 0.70 * side : 0.12 + 0.23 * side)
                 + (far - near) * (dark ? 0.34 * side : 0.06 + 0.11 * side);
    double glow = 0.0;
    if (inside > 0.0) {
        const double depth = std::max(-d, 0.0);
        glow = rimGlowGain * profile(dark, depth / rimGlowWidthScale) * vertical * inside / 255.0;
        const double fade = std::clamp((112.0 - depth) / 16.0, 0.0, 1.0);
        if (ny < 0.0) shade += fade * 0.016 * std::exp(-std::pow((depth - 33.0) / 18.0, 2.0)) * ny * ny * inside;
        shade += fade * 0.021 * std::exp(-std::pow(depth / 35.0, 2.0)) * nx * nx * inside;
    }
    return {shade, glow};
}

inline uint8_t byte(double a) {
    return uint8_t(std::clamp(a, 0.0, 1.0) * 255.0 + 0.5);
}

inline void renderRim(const uint8_t *mask, int w, int h, bool dark, uint8_t *shade, uint8_t *glow, double opticalScale = 1.0) {
    const auto field = signedDistance(mask, w, h);
    for (int y = 1; y + 1 < h; ++y) {
        for (int x = 1; x + 1 < w; ++x) {
            const int i = y * w + x;
            const double d = field[i] / opticalScale;
            if (!std::isfinite(d) || d < -112.0 || d > rimFarWidth + 0.75) continue;
            const double left = field[i - 1], right = field[i + 1];
            const double top = field[i - w], bottom = field[i + w];
            double dx = right - left, dy = bottom - top;
            double length = std::hypot(dx, dy);
            if (length < 1e-6) {
                const double largest = std::max({left, right, top, bottom});
                if (!(largest > field[i])) continue;
                dx = (largest == top || largest == bottom) ? 0.0 : (largest == right ? 1.0 : -1.0);
                dy = dx != 0.0 ? 0.0 : (largest == bottom ? 1.0 : -1.0);
                length = 1.0;
            }
            if (!std::isfinite(length)) continue;
            const Rim pixel = rim(d, dx / length, dy / length, mask[i] / 255.0, dark);
            shade[i * 4 + 3] = byte(pixel.shade);
            std::fill_n(glow + i * 4, 4, byte(pixel.glow));
        }
    }
}

inline void renderShadow(const uint8_t *mask, int w, int h, double scale, uint8_t *shadow) {
    const double sigma = shadowSigma * scale;
    const int radius = int(std::ceil(3.0 * sigma));
    const double shift = shadowOffset * scale;
    std::vector<float> kernel(2 * radius + 1), temp(w * h);
    double sum = 0.0;
    for (int k = -radius; k <= radius; ++k) {
        const double z = k / sigma;
        sum += kernel[k + radius] = float(std::exp(-0.5 * z * z));
    }
    for (float &weight : kernel) weight /= float(sum);
    for (int y = 0; y < h; ++y) {
        for (int x = 0; x < w; ++x) {
            float value = 0.0f;
            for (int k = std::max(-radius, -x); k <= std::min(radius, w - 1 - x); ++k) {
                value += kernel[k + radius] * mask[y * w + x + k];
            }
            temp[y * w + x] = value;
        }
    }
    for (int y = 0; y < h; ++y) {
        const double pos = y - shift;
        const int base = int(std::floor(pos));
        const float frac = float(pos - base);
        for (int x = 0; x < w; ++x) {
            const int i = y * w + x;
            if (mask[i] == 255) continue;
            float value = 0.0f;
            for (int k = std::max(-radius, -1 - base); k <= std::min(radius, h - 1 - base); ++k) {
                const int row = base + k;
                const float a = row >= 0 ? temp[row * w + x] : 0.0f;
                const float b = row + 1 < h ? temp[(row + 1) * w + x] : 0.0f;
                value += kernel[k + radius] * (a + (b - a) * frac);
            }
            shadow[i * 4 + 3] = byte((value / 255.0) * shadowOpacity * (1.0 - mask[i] / 255.0));
        }
    }
}

} // namespace LQCGlyphRaster
