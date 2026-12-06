#include "../src/LC27Config.h"
#include <cassert>
#include <cmath>
#include <cstdio>

static void testConfigMirrorPacking(void) {
    int checks = 0;
    for (int en = 0; en <= 1; ++en) {
        for (int fs = 0; fs <= 2; ++fs) {
            for (int cm = 0; cm <= 2; ++cm) {
                for (double h : {100.0, 245.5, 420.0, 500.0}) {
                    LC27::Config c{};
                    c.enabled = (en != 0);
                    c.fontStyle = (LC27::FontStyle)fs;
                    c.adaptiveAvoid = (cm % 2 == 0);
                    c.colorMode = (LC27::ColorMode)cm;
                    c.heightAxis = h;
                    c.sizeScale = 0.65 + 0.35 * fs;
                    c.widthAxis = 60.0 + 20.0 * cm;
                    c.weightAxis = 150.0 + 250.0 * fs;
                    c.softnessAxis = 15.0 * cm;
                    c.clarity = 0.25 + 0.25 * cm;
                    c.refraction = 1.2 + 1.1 * fs;
                    c.dispersion = (en == 1);
                    c.customRGB = 0x123456u + (uint32_t)(fs * 0x111111u);

                    uint64_t a = LC27::packStateA(c);
                    uint64_t b = LC27::packStateB(c);
                    LC27::Config out{};
                    assert(LC27::unpackStateA(a, out));
                    assert(LC27::unpackStateB(b, out));
                    assert(out.enabled == c.enabled);
                    assert(out.fontStyle == c.fontStyle);
                    assert(out.adaptiveAvoid == c.adaptiveAvoid);
                    assert(out.colorMode == c.colorMode);
                    assert(out.dispersion == c.dispersion);
                    assert(std::abs(out.heightAxis - c.heightAxis) < 0.51);
                    assert(std::abs(out.sizeScale - c.sizeScale) < 0.011);
                    assert(std::abs(out.widthAxis - c.widthAxis) < 1.0);
                    assert(std::abs(out.weightAxis - c.weightAxis) < 1.0);
                    assert(std::abs(out.softnessAxis - c.softnessAxis) < 1.0);
                    assert(std::abs(out.clarity - c.clarity) < 0.011);
                    assert(std::abs(out.refraction - c.refraction) < 0.011);
                    assert(out.customRGB == c.customRGB);
                    ++checks;
                }
            }
        }
    }
    // Reject corrupted magic
    LC27::Config bad{};
    assert(!LC27::unpackStateA(0ULL, bad));
    assert(!LC27::unpackStateB(0ULL, bad));

    // Editor commit roundtrip
    uint64_t raw = LC27::packEditorCommit(375.5, 1.32, 84.0, 42u);
    double eh = 0, es = 0, ew = 0;
    uint16_t enonce = 0;
    assert(LC27::unpackEditorCommit(raw, eh, es, ew, enonce));
    assert(std::abs(eh - 375.5) < 0.51 && std::abs(es - 1.32) < 0.011 && std::abs(ew - 84.0) < 1.0 && enonce == 42u);
    assert(!LC27::unpackEditorCommit(0ULL, eh, es, ew, enonce));

    printf("LC27_CONFIG_PACKING_OK %d state roundtrips + editor commit verified\n", checks);
}

static void testTightBoxAndAnalyticSolver(void) {
    // 430x932 iPhone Pro Max screen, clock digits 280x160 centered near top
    auto tb = LC27::computeTightBox(75.0, 120.0, 280.0, 160.0, 16.0, 430.0, 932.0);
    assert(tb.w <= 314.0 && tb.h <= 194.0);
    // Must shrink glass area by >80% vs legacy full-screen container!
    assert(tb.areaRatioToCanvas < 0.16);

    // Analytic HGHT solver monotonicity & clamping
    double hFull = LC27::solveAdaptiveHeightAxis(480.0, 320.0, 500.0);
    double hHalf = LC27::solveAdaptiveHeightAxis(480.0, 320.0, 180.0);
    double hMin  = LC27::solveAdaptiveHeightAxis(480.0, 320.0, 40.0);
    assert(hFull == 480.0);
    assert(hHalf < hFull && hHalf > 100.0);
    assert(hMin == 100.0);

    // Drag math clamping
    auto d1 = LC27::computeDragGeometry(300.0, 1.0, 80.0, 50.0, 100.0);
    assert(d1.heightAxis > 300.0 && d1.sizeScale > 1.0 && d1.widthAxis > 80.0);
    auto dMax = LC27::computeDragGeometry(480.0, 1.75, 98.0, 999.0, 999.0);
    assert(dMax.heightAxis == 500.0 && dMax.sizeScale == 1.80 && dMax.widthAxis == 100.0);
    auto dMin = LC27::computeDragGeometry(120.0, 0.70, 62.0, -999.0, -999.0);
    assert(dMin.heightAxis == 100.0 && dMin.sizeScale == 0.65 && dMin.widthAxis == 60.0);

    printf("LC27_GEOMETRY_OK tightBox=%.0fx%.0f (%.1f%% of screen) analyticHGHT=%.1f->%.1f->%.1f\n",
           tb.w, tb.h, tb.areaRatioToCanvas * 100.0, hFull, hHalf, hMin);
}

int main(void) {
    testConfigMirrorPacking();
    testTightBoxAndAnalyticSolver();
    return 0;
}
