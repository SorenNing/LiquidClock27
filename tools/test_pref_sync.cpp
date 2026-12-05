#include "../src/LQCPackedState.inc"
#include "../src/LQCAdaptiveGeometry.h"
#include <cassert>
#include <cmath>
#include <cstdio>

int main() {
    int count = 0;

    // 1. Test MainState bit-packing across parameter combinations
    for (uint8_t enabled = 0; enabled <= 1; ++enabled) {
        for (uint8_t fs = 0; fs <= 2; ++fs) {
            for (uint8_t adp = 0; adp <= 1; ++adp) {
                for (uint8_t cm = 0; cm <= 2; ++cm) {
                    for (uint16_t h = 200; h <= 1000; h += 200) {
                        for (int sc = 60; sc <= 200; sc += 70) {
                            for (int w = 60; w <= 100; w += 20) {
                                LQCPackedMainState in{};
                                in.valid = 1;
                                in.seq = uint8_t((count * 7) & 0x3F);
                                in.enabled = enabled;
                                in.fontStyle = fs;
                                in.adaptiveMode = adp;
                                in.colorMode = cm;
                                in.hideNCVisuals = (count & 1);
                                in.dispersionEnabled = ((count >> 1) & 1);
                                in.weight = uint16_t(1 + (count * 37) % 1000);
                                in.heightHalf = h;
                                in.scaleStep = uint8_t(sc);
                                in.width = uint8_t(w);
                                in.softness = uint8_t((count * 13) % 101);
                                in.glassClarity = uint8_t((count * 17) % 101);

                                uint64_t raw = LQCPackMainState(in);
                                assert(raw != 0ULL);
                                LQCPackedMainState out{};
                                assert(LQCUnpackMainState(raw, &out) == YES);
                                assert(out.valid == 1);
                                assert(out.seq == in.seq);
                                assert(out.enabled == in.enabled);
                                assert(out.fontStyle == in.fontStyle);
                                assert(out.adaptiveMode == in.adaptiveMode);
                                assert(out.colorMode == in.colorMode);
                                assert(out.hideNCVisuals == in.hideNCVisuals);
                                assert(out.dispersionEnabled == in.dispersionEnabled);
                                assert(out.weight == in.weight);
                                assert(out.heightHalf == in.heightHalf);
                                assert(out.scaleStep == in.scaleStep);
                                assert(out.width == in.width);
                                assert(out.softness == in.softness);
                                assert(out.glassClarity == in.glassClarity);
                                ++count;
                            }
                        }
                    }
                }
            }
        }
    }

    // Reject corrupt MainState values (valid bit cleared, out-of-range style/width)
    LQCPackedMainState bad{};
    assert(LQCUnpackMainState(0ULL, &bad) == NO);
    assert(LQCUnpackMainState(0x7FFFFFFFFFFFFFFFULL, &bad) == NO);

    // 2. Test CommitState pack/unpack + reject invalid magic
    for (uint16_t hh = 200; hh <= 1000; hh += 25) {
        for (int sc = 60; sc <= 200; sc += 35) {
            uint8_t seq = uint8_t(hh & 0xFF);
            uint64_t raw = LQCPackCommitState(hh, uint8_t(sc), 92, seq);
            uint16_t oh = 0; uint8_t osc = 0, ow = 0, oseq = 0;
            assert(LQCUnpackCommitState(raw, &oh, &osc, &ow, &oseq) == YES);
            assert(oh == hh && osc == uint8_t(sc) && ow == 92 && oseq == seq);
            assert(LQCUnpackCommitState(raw ^ (1ULL << 50), &oh, &osc, &ow, &oseq) == NO);
            ++count;
        }
    }

    // 3. Test ColorSlot & RainbowPair
    for (uint32_t i = 0; i < 120; ++i) {
        uint32_t rgba = 0x11223344U + i * 0x010101U;
        uint32_t r4 = (0xABCDEFU ^ (i * 0x1234U)) & 0xFFFFFFU;
        uint64_t craw = LQCPackColorSlot(rgba, r4);
        uint32_t o_rgba = 0, o_r4 = 0;
        assert(LQCUnpackColorSlot(craw, &o_rgba, &o_r4) == YES);
        assert(o_rgba == rgba && o_r4 == r4);
        assert(LQCUnpackColorSlot(craw ^ (0x1ULL << 58), &o_rgba, &o_r4) == NO);

        uint64_t praw = LQCPackRainbowPair(rgba & 0xFFFFFFU, r4, 0x3141U);
        uint32_t pa = 0, pb = 0;
        assert(LQCUnpackRainbowPair(praw, 0x3141U, &pa, &pb) == YES);
        assert(pa == (rgba & 0xFFFFFFU) && pb == r4);
        assert(LQCUnpackRainbowPair(praw, 0x2718U, &pa, &pb) == NO);
        ++count;
    }

    // 4. Test LQCAdaptiveGeometry math
    auto f100 = LQCAdaptiveGeometry::resolveFontParams(true, 430.0, 96.0, 100.0, 1.0, 100.0, 480.0, 20.0);
    auto f500 = LQCAdaptiveGeometry::resolveFontParams(true, 430.0, 96.0, 500.0, 1.0, 100.0, 480.0, 20.0);
    assert(f100.valid && f500.valid);
    assert(f500.pointSize > f100.pointSize + 30.0);
    assert(f500.tracking < f100.tracking);

    auto p = LQCAdaptiveGeometry::placeGlyph(380.0, 320.0, 215.0, 50.0, 400.0, 430.0, 400.0);
    assert(p.valid && std::fabs(p.x - 25.0) < 1e-6);

    auto dUp = LQCAdaptiveGeometry::dragHeightFromDelta(300.0, 1.05, 100.0, 200.0, -50.0);
    auto dDown = LQCAdaptiveGeometry::dragHeightFromDelta(300.0, 1.05, 100.0, 200.0, +50.0);
    assert(dUp.valid && dDown.valid && dUp.heightAxis < 300.0 && dDown.heightAxis > 300.0);

    std::printf("PREF_SYNC_AND_GEOMETRY_OK %d checks\n", count);
    return 0;
}
