#include <metal_stdlib>
using namespace metal;

struct LQCUniforms {
    float2 resolution;               // 0x00
    float2 outputResolution;         // 0x08
    float2 screenResolution;         // 0x10
    float2 cardOrigin;               // 0x18
    float2 wallpaperResolution;      // 0x20
    float2 lensOrigin;               // 0x28
    float  radius;                   // 0x30
    float  bezelWidth;               // 0x34
    float  glassThickness;           // 0x38
    float  refractionScale;          // 0x3c
    float  refractiveIndex;          // 0x40
    float  clarityBoost;             // 0x44 (0.0 .. 1.0)
    float2 wallpaperOrigin;          // 0x48
    float2 samplingTransformX;       // 0x50
    float2 samplingTransformY;       // 0x58
    float2 samplingTransformOffset;  // 0x60
    float  samplingOrientation;      // 0x68
    float  backdropZoom;             // 0x6c
    float  shapeScale;               // 0x70
    float  reservedPad;              // 0x74
    float2 shapeOrigin;              // 0x78
    float2 shapeSize;                // 0x80
    float  useGlyphMask;             // 0x88
    float  dispersionStrength;       // 0x8c
    float  fresnelGlareStrength;     // 0x90
    float  borderWidthPixels;        // 0x94
    float4 tintColor;                // 0xa0
};

static inline float lqcEdgeProfile(float distanceFromEdge, float refractionHeight) {
    float t = saturate(distanceFromEdge / max(refractionHeight, 0.001));
    return 1.0 - sqrt(t * (2.0 - t));
}

static inline float lqcGlassHighlight(float distanceFromEdge,
                                      float bezelWidth,
                                      float2 surfaceNormal,
                                      float strength,
                                      float angle) {
    float normalLength = max(length(surfaceNormal), 0.001);
    float2 normal = surfaceNormal / normalLength;
    float ringWidth = clamp(bezelWidth * 0.24, 1.0, 2.8);
    float outerCoverage = saturate(distanceFromEdge + 0.5);
    float innerCoverage = saturate((ringWidth - distanceFromEdge) + 0.5);
    float ring = outerCoverage * innerCoverage * (1.0 - saturate(distanceFromEdge / ringWidth));

    float2 lightDirection = float2(cos(angle), sin(angle));
    constexpr float threshold = 0.15;
    float directional = saturate((dot(lightDirection, normal) - threshold) / (1.0 - threshold));
    float highlight = ring * directional;
    highlight /= max(1.0 + (1.0 - highlight) * 1.35, 0.0001);
    return highlight * max(strength, 0.0);
}

static inline float2 lqcSampleUV(float2 capturePx, constant LQCUniforms &u, float2 dispPx) {
    float2 sampleUV = (capturePx + dispPx) / max(u.resolution, float2(1.0));
    float zoom = max(u.backdropZoom, 0.01);
    sampleUV = float2(0.5) + (sampleUV - float2(0.5)) / zoom;
    return clamp(sampleUV, 0.0, 1.0);
}

static inline float4 lqcLiquidGlassPixel(texture2d<float, access::sample> src,
                                         texture2d<float, access::sample> glyphMask,
                                         constant LQCUniforms &u,
                                         uint2 gid,
                                         uint2 dimensions) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 localUV = (float2(gid) + 0.5) / float2(dimensions);
    float2 capturePx = localUV * u.resolution;

    float bezel = max(u.bezelWidth, 1.0);
    float distFromSide = bezel;
    float2 dir = float2(0.0, -1.0);
    float edgeOpacity = 1.0;

    if (u.useGlyphMask > 0.5) {
        float bestDistance = bezel + 1.0;
        float2 bestDirection = float2(0.0, -1.0);
        constexpr int directionCount = 12;
        for (int directionIndex = 0; directionIndex < directionCount; directionIndex++) {
            float angle = (6.28318530718 * float(directionIndex)) / float(directionCount);
            float2 candDir = float2(cos(angle), sin(angle));
            float low = 0.0;
            float high = bezel + 1.0;
            float probe = 1.0;
            for (int level = 0; level < 6; level++) {
                probe = min(probe, bezel);
                float2 probeUV = localUV + candDir * (probe / max(u.resolution, float2(1.0)));
                if (glyphMask.sample(s, probeUV).r < 0.15) {
                    high = probe;
                    break;
                }
                low = probe;
                probe *= 2.0;
            }
            if (high <= bezel) {
                for (int refinement = 0; refinement < 3; refinement++) {
                    float middle = 0.5 * (low + high);
                    float2 probeUV = localUV + candDir * (middle / max(u.resolution, float2(1.0)));
                    if (glyphMask.sample(s, probeUV).r < 0.15) high = middle;
                    else low = middle;
                }
                if (high < bestDistance) {
                    bestDistance = high;
                    bestDirection = candDir;
                }
            }
        }
        distFromSide = bestDistance;
        dir = bestDirection;
    } else {
        float2 halfSize = u.resolution * 0.5;
        float2 p = capturePx - halfSize;
        float shortest = min(u.resolution.x, u.resolution.y);
        float R = clamp(u.radius, 0.0, shortest * 0.5);
        float2 core = max(halfSize - float2(R), float2(0.0));
        float2 q = abs(p) - core;
        float sd = length(max(q, float2(0.0))) + min(max(q.x, q.y), 0.0) - R;
        if (sd > 1.0) return src.sample(s, localUV);
        distFromSide = max(0.0, -sd);
        float2 normalDelta = p - clamp(p, -core, core);
        dir = length(normalDelta) > 0.001 ? normalize(normalDelta) : float2(0.0, -1.0);
        edgeOpacity = clamp(1.0 - max(0.0, sd), 0.0, 1.0);
    }

    float normDisp = (distFromSide < bezel)
        ? lqcEdgeProfile(distFromSide, min(max(u.glassThickness, 1.0), bezel))
        : 0.0;

    float2 dispPx = -dir * normDisp * bezel * u.refractionScale * edgeOpacity;
    float2 centerUV = lqcSampleUV(capturePx, u, dispPx);
    float4 greenSample = src.sample(s, centerUV);
    if (greenSample.a < 0.01) {
        greenSample = src.sample(s, localUV);
    }
    if (greenSample.a < 0.01) return float4(0.0);

    float4 bg = greenSample;
    float dispersion = clamp(u.dispersionStrength, 0.0, 20.0);
    if (dispersion > 0.001 && dot(dispPx, dispPx) > 0.0001) {
        float2 aberrationPx = -dir * normDisp * dispersion * 7.5 * edgeOpacity;
        float3 acc = float3(0.0);
        float accA = 0.0;
        for (int i = 0; i < 3; i++) {
            float w = 1.0 - float(i) / 3.0;
            float4 samp = src.sample(s, lqcSampleUV(capturePx, u, dispPx + aberrationPx * w));
            if (samp.a < 0.01) samp = bg;
            acc.r += samp.r * w;
            acc.g += samp.g * (1.0 - w);
            accA += samp.a;
        }
        for (int i = 0; i < 4; i++) {
            float w = float(i) / 3.0;
            float4 samp = src.sample(s, lqcSampleUV(capturePx, u, dispPx - aberrationPx * w));
            if (samp.a < 0.01) samp = bg;
            acc.g += samp.g * (1.0 - w);
            acc.b += samp.b * w;
            accA += samp.a;
        }
        bg.rgb = acc * float3(0.5, 1.0 / 3.0, 0.5);
        bg.a = accA / 7.0;
    }

    // Apply iOS 27.3 Rec.709 crystal interior luma boost + subtle frost tint
    float luma = dot(bg.rgb, float3(0.2126, 0.7152, 0.0722));
    float clarity = clamp(u.clarityBoost, 0.0, 1.0);
    float3 frost = mix(bg.rgb, float3(1.0), clarity * mix(0.26, 0.12, luma));
    float3 outRGB = mix(frost, u.tintColor.rgb, u.tintColor.a);

    float highlight = lqcGlassHighlight(distFromSide, bezel, dir, u.fresnelGlareStrength, -0.78539816339) * edgeOpacity;
    float outLuma = dot(outRGB, float3(0.2126, 0.7152, 0.0722));
    highlight *= mix(0.35, 1.0, outLuma);
    highlight = min(highlight, 0.28);
    outRGB = 1.0 - (1.0 - outRGB) * (1.0 - highlight);

    return float4(outRGB, edgeOpacity);
}

struct LQCVertexOut {
    float4 position [[position]];
};

vertex LQCVertexOut lqcGlassVertex(uint vertexID [[vertex_id]]) {
    constexpr float2 positions[] = {
        float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0)
    };
    LQCVertexOut out;
    out.position = float4(positions[vertexID], 0.0, 1.0);
    return out;
}

fragment float4 lqcGlassFragment(
    LQCVertexOut in [[stage_in]],
    texture2d<float, access::sample> src [[texture(0)]],
    texture2d<float, access::sample> glyphMask [[texture(1)]],
    constant LQCUniforms &u [[buffer(0)]])
{
    uint2 dimensions(src.get_width(), src.get_height());
    float2 sourcePosition = in.position.xy - (u.outputResolution - u.resolution) * 0.5;
    if (any(sourcePosition < float2(0.0)) || any(sourcePosition >= u.resolution)) {
        return float4(0.0);
    }
    uint2 gid = min(uint2(sourcePosition), dimensions - 1);
    return lqcLiquidGlassPixel(src, glyphMask, u, gid, dimensions);
}
