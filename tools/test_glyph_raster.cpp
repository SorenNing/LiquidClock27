#include "../src/LQCGlyphRaster.h"
#include <cassert>
#include <cstdio>
#include <vector>

int main() {
    const int W = 120, H = 120;
    std::vector<uint8_t> mask(W * H, 0);
    // Draw a crisp vertical digit bar in center [38..82] x [20..100]
    for (int y = 20; y < 100; ++y) {
        for (int x = 38; x < 82; ++x) {
            mask[y * W + x] = 255;
        }
    }

    for (bool dark : {false, true}) {
        std::vector<uint8_t> shade(W * H * 4, 0);
        std::vector<uint8_t> glow(W * H * 4, 0);
        std::vector<uint8_t> shadow(W * H * 4, 0);

        LQCGlyphRaster::renderRim(mask.data(), W, H, dark, shade.data(), glow.data(), 1.0);
        LQCGlyphRaster::renderShadow(mask.data(), W, H, 1.0, shadow.data());

        int nonzeroGlow = 0, nonzeroShade = 0, nonzeroShadow = 0;
        for (int y = 0; y < H; ++y) {
            for (int x = 0; x < W; ++x) {
                const int i = y * W + x;
                if (glow[i * 4 + 3] > 0) ++nonzeroGlow;
                if (shade[i * 4 + 3] > 0) ++nonzeroShade;
                if (shadow[i * 4 + 3] > 0) ++nonzeroShadow;
                if (mask[i] == 255) {
                    // Digit interior shadow must always stay 0
                    assert(shadow[i * 4 + 3] == 0);
                }
            }
        }
        assert(nonzeroGlow > 50);
        assert(nonzeroShade > 50);
        assert(nonzeroShadow > 50);
    }

    std::printf("GLYPH_RASTER_OK light+dark SDF rim and shadow verified\n");
    return 0;
}
