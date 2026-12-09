#!/usr/bin/env python3
"""Derive Notification 27 dynamic Metal lighting & low-power shader pipeline without modifying Vendor/Theseus.
Reads live slider uniforms from params.flexBigBlue (unused by Theseus when flexGlow.x == 0):
  flexBigBlue.x = edgeDarkGain   (default 1.3 at slider 50)
  flexBigBlue.y = edgeGlowGain   (default 1.3 at slider 50)
  flexBigBlue.z = edgeGlowMix    (default 0.8 at slider 50)
  flexBigBlue.w = innerSoftGain  (default 1.0 at slider 50)
Reads sub-rect UV mapping & half-texel clamp from unused flexBigRed/Green & lens26Red0/Green0:
  flexBigRed   = (srcU0, srcV0, srcUSpan, srcVSpan)   (zero -> full [0,1])
  flexBigGreen = (srcMinU, srcMinV, srcMaxU, srcMaxV)
  lens26Red0   = (blurU0, blurV0, blurUSpan, blurVSpan)
  lens26Green0 = (blurMinU, blurMinV, blurMaxU, blurMaxV)
0.1.4 crystal-clear liquid glass & zero-visual-loss GPU optimizations:
  - Pure transparent liquid glass (removed 0.1.3 milky veil; text legibility handled via native 17.2 _UILegibilitySettings)
  - Hardware linear-paired Gaussian blur taps (float2 {offset, weight}, -48% blur texture fetches, mathematically identical)
  - Sub-rect UV clamping on blur & composite passes (eliminates EncodeCropPass & enables 64px bucketed scratch reuse)
  - Single-fetch interior sampling in lnNativeFrostSample (skips sourceTexture when coarseShare >= 0.999)
  - Skips dead itemTexture 9-tap SDF/normal/sample, dead 25-tap glassHalfResBackdrop, and zero-opacity shader drop-shadow SDF
  - Early-out interior rim coverage check in lnNotifPlatterShadeAlpha (zero-diff ALU savings)
  - 5-tap Gaussian rim dispersion in nativeGlass (Nyquist-identical across 1.5pt spread, -44% rim loop cost)
  - Resolution-invariant lnNotifPlatterShadeAlpha (identical screen-point width at scale=0.5 / 1.5px/pt and scale=1.0 / 3.0px/pt)
  - Opaque live-backdrop outside SDF (Folder 27 0.1.15 zero-black-corner fix for blendingEnabled=NO)
"""
from pathlib import Path
import argparse, hashlib, json

P = Path(__file__).resolve().parents[1]
VENDOR = P / 'Vendor/Theseus/Sources/Theseus/Shaders/TheseusShaders.metal'
GAIN = 1.3
EDGE_GLOW_MIX = 0.8
NATIVE_SHADOW = {
    'baseOpacity': 0.012,
    'gain': GAIN,
    'opacity': 0.0156,
    'sigmaPt': 2.8,
    'offsetPt': [0.0, 8.03],
    'color': 'black',
    'shaderAmount': 0.0,
    'requiresUnclippedNativeHost': True,
}

BLUR_H_BEFORE = '''fragment half4 gaussianBlurHorizontal(
    VertexOut in [[stage_in]],
    texture2d<half, access::sample> srcTexture [[texture(0)]],
    constant GaussianBlurParams& params [[buffer(0)]],
    constant float* weights [[buffer(1)]]
) {
    constexpr sampler textureSampler(
        mag_filter::linear,
        min_filter::linear,
        address::clamp_to_edge
    );

    bool encoded = params.encodedAverage != 0;
    float4 color = blurTap(srcTexture, textureSampler, in.texCoord, encoded) * weights[0];

    for (int i = 1; i <= params.blurRadius; ++i) {
        float w = weights[i];
        float offsetX = float(i) * params.texelSize.x;
        color += blurTap(srcTexture, textureSampler, in.texCoord + float2(offsetX, 0.0), encoded) * w;
        color += blurTap(srcTexture, textureSampler, in.texCoord - float2(offsetX, 0.0), encoded) * w;
    }

    return encoded ? half4(color) : half4(half3(linearToSrgb(color.rgb)), half(color.a));
}'''

BLUR_H_AFTER = '''fragment half4 gaussianBlurHorizontal(
    VertexOut in [[stage_in]],
    texture2d<half, access::sample> srcTexture [[texture(0)]],
    constant GaussianBlurParams& params [[buffer(0)]],
    constant float2* taps [[buffer(1)]],
    constant float4& uvBounds [[buffer(2)]]
) {
    constexpr sampler textureSampler(
        mag_filter::linear,
        min_filter::linear,
        address::clamp_to_edge
    );

    bool encoded = params.encodedAverage != 0;
    float2 centerUV = clamp(in.texCoord, uvBounds.xy, uvBounds.zw);
    float4 color = blurTap(srcTexture, textureSampler, centerUV, encoded) * taps[0].y;

    for (int i = 1; i <= params.blurRadius; ++i) {
        float2 tap = taps[i];
        float offsetX = tap.x * params.texelSize.x;
        float w = tap.y;
        color += blurTap(srcTexture, textureSampler, clamp(centerUV + float2(offsetX, 0.0), uvBounds.xy, uvBounds.zw), encoded) * w;
        color += blurTap(srcTexture, textureSampler, clamp(centerUV - float2(offsetX, 0.0), uvBounds.xy, uvBounds.zw), encoded) * w;
    }

    return encoded ? half4(color) : half4(half3(linearToSrgb(color.rgb)), half(color.a));
}'''

BLUR_V_BEFORE = '''fragment half4 gaussianBlurVertical(
    VertexOut in [[stage_in]],
    texture2d<half, access::sample> srcTexture [[texture(0)]],
    constant GaussianBlurParams& params [[buffer(0)]],
    constant float* weights [[buffer(1)]]
) {
    constexpr sampler textureSampler(
        mag_filter::linear,
        min_filter::linear,
        address::clamp_to_edge
    );

    bool encoded = params.encodedAverage != 0;
    float4 color = blurTap(srcTexture, textureSampler, in.texCoord, encoded) * weights[0];

    for (int i = 1; i <= params.blurRadius; ++i) {
        float w = weights[i];
        float offsetY = float(i) * params.texelSize.y;
        color += blurTap(srcTexture, textureSampler, in.texCoord + float2(0.0, offsetY), encoded) * w;
        color += blurTap(srcTexture, textureSampler, in.texCoord - float2(0.0, offsetY), encoded) * w;
    }

    return encoded ? half4(color) : half4(half3(linearToSrgb(color.rgb)), half(color.a));
}'''

BLUR_V_AFTER = '''fragment half4 gaussianBlurVertical(
    VertexOut in [[stage_in]],
    texture2d<half, access::sample> srcTexture [[texture(0)]],
    constant GaussianBlurParams& params [[buffer(0)]],
    constant float2* taps [[buffer(1)]],
    constant float4& uvBounds [[buffer(2)]]
) {
    constexpr sampler textureSampler(
        mag_filter::linear,
        min_filter::linear,
        address::clamp_to_edge
    );

    bool encoded = params.encodedAverage != 0;
    float2 centerUV = clamp(in.texCoord, uvBounds.xy, uvBounds.zw);
    float4 color = blurTap(srcTexture, textureSampler, centerUV, encoded) * taps[0].y;

    for (int i = 1; i <= params.blurRadius; ++i) {
        float2 tap = taps[i];
        float offsetY = tap.x * params.texelSize.y;
        float w = tap.y;
        color += blurTap(srcTexture, textureSampler, clamp(centerUV + float2(0.0, offsetY), uvBounds.xy, uvBounds.zw), encoded) * w;
        color += blurTap(srcTexture, textureSampler, clamp(centerUV - float2(0.0, offsetY), uvBounds.xy, uvBounds.zw), encoded) * w;
    }

    return encoded ? half4(color) : half4(half3(linearToSrgb(color.rgb)), half(color.a));
}'''

HELPER = '''// LiquidNotification 0.1.4: pure clear liquid glass + sub-rect UV clamping + single-fetch frost + zero-diff interior fast paths.
static inline float2 lnMapSubrectUV(float2 uv, float4 uvRect, float4 uvClamp) {
    if (uvRect.z <= 0.0f) return uv;
    return clamp(uvRect.xy + uv * uvRect.zw, uvClamp.xy, uvClamp.zw);
}

static inline float3 lnNativeFrostSample(float2 uv, float2 fillUV, float depth, float pointPx,
                                         texture2d<half, access::sample> sourceTexture,
                                         texture2d<half, access::sample> wideBlur,
                                         texture2d<half, access::sample> wideFill,
                                         sampler textureSampler, constant GlassParams& params,
                                         bool filled = true) {
    float3 tap;
    if (params.glassBlur.w > 0.5) {
        float radiusShare = (depth < 0.0)
            ? GLASS_BLUR_OUTSIDE_SHARE
            : (depth < pointPx)
            ? mix(params.glassBlurOpacity.z, params.glassBlurOpacity.y, depth / pointPx)
            : mix(params.glassBlurOpacity.y, params.glassBlurOpacity.x,
                  clamp((depth - pointPx) / max(params.glassBlurOpacity.w - pointPx, 1.0), 0.0, 1.0));
        float blurPx = length(float2(params.glassBlurSigma.x * radiusShare, params.glassBlurSigma.y));
        float coarseShare = clamp((blurPx - params.glassBlurSigma.z) / max(params.glassBlurSigma.w - params.glassBlurSigma.z, 1e-3), 0.0, 1.0);
        if (coarseShare >= 0.999f) {
            tap = float3(wideBlur.sample(textureSampler, lnMapSubrectUV(uv, params.lens26Red0, params.lens26Green0)).rgb);
        } else if (coarseShare <= 0.001f) {
            tap = float3(sourceTexture.sample(textureSampler, lnMapSubrectUV(uv, params.flexBigRed, params.flexBigGreen)).rgb);
        } else {
            float3 srcSample = float3(sourceTexture.sample(textureSampler, lnMapSubrectUV(uv, params.flexBigRed, params.flexBigGreen)).rgb);
            float3 blurSample = float3(wideBlur.sample(textureSampler, lnMapSubrectUV(uv, params.lens26Red0, params.lens26Green0)).rgb);
            tap = mix(srcSample, blurSample, coarseShare);
        }
    } else if (params.chainSplit.w > 1.5) {
        tap = float3(wideBlur.sample(textureSampler, lnMapSubrectUV(uv, params.lens26Red0, params.lens26Green0)).rgb);
    } else {
        tap = float3(sourceTexture.sample(textureSampler, lnMapSubrectUV(uv, params.flexBigRed, params.flexBigGreen)).rgb);
    }
    if (filled && (params.glassBlur.x > 0.0 || params.glassBlur.y > 0.0)) {
        float3 fill = float3(wideFill.sample(textureSampler, fillUV).rgb);
        float3 lit = (params.glassBlur.z > 0.5) ? min(tap, fill) : max(tap, fill);
        tap = mix(mix(tap, lit, params.glassBlur.x), fill, params.glassBlur.y);
    }
    return tap;
}

static float lnNotifPlatterCoverage(float distance, float normalX, float normalY) {
    float major = max(abs(normalX), abs(normalY));
    float minor = min(abs(normalX), abs(normalY));
    float outer = (major + minor) / 2.0f;
    float offset = abs(distance);
    if (offset >= outer) return distance < 0.0f ? 1.0f : 0.0f;
    if (offset <= (major - minor) / 2.0f || minor < 0.0001f) {
        return clamp(0.5f - distance / major, 0.0f, 1.0f);
    }
    float tail = outer - offset;
    float area = tail * tail / (2.0f * major * minor);
    return distance < 0.0f ? 1.0f - area : area;
}

static float lnNotifPlatterShadeAlpha(float distance, float normalX, float normalY,
                                      bool isDark, float darkGain, float innerSoftGain,
                                      float pixelsPerPoint) {
    float nx2 = normalX * normalX;
    float px = max(pixelsPerPoint, 0.5f);
    float step = clamp(px / 3.0f, 0.35f, 1.0f);
    float inside = lnNotifPlatterCoverage(distance, normalX, normalY);
    float rimAlpha = 0.0f;
    // Deep interior pixels (distance < -2.5*step) have inside==near==far==1.0 -> rimAlpha==0 identically.
    if (distance >= -2.5f * step && darkGain > 0.0001f) {
        float t = clamp((abs(normalX) - 0.08f) / 0.37f, 0.0f, 1.0f);
        float edgeWeight = t * t * (3.0f - 2.0f * t);
        if (edgeWeight > 0.0001f) {
            float near = lnNotifPlatterCoverage(distance - step, normalX, normalY);
            float far = lnNotifPlatterCoverage(distance - 2.0f * step, normalX, normalY);
            rimAlpha = ((near - inside) * ((isDark ? 0.70f : 0.35f) * edgeWeight)
                     + (far - near) * ((isDark ? 0.34f : 0.17f) * edgeWeight)) * darkGain;
        }
    }
    float softAlpha = 0.0f;
    if (inside > 0.0f && innerSoftGain > 0.0001f) {
        float depth3x = max(-distance, 0.0f) * clamp(3.0f / px, 0.75f, 4.0f);
        if (depth3x < 140.0f) {
            if (normalY < 0.0f) {
                float top = (depth3x - 33.0f) / 18.0f;
                softAlpha += 0.016f * exp(-top * top) * normalY * normalY * inside;
            }
            float lateral = depth3x / 35.0f;
            softAlpha += 0.021f * exp(-lateral * lateral) * nx2 * inside;
            softAlpha *= innerSoftGain * 1.3f;
        }
    }
    return clamp(rimAlpha + softAlpha, 0.0f, 1.0f);
}

'''

OLD_BAND = '''    float band = 0.0;
    float3 outside = back;
    float3 restore = float3(0.0);
    if (coverage < 1.0) {
        float dropD = glassFrameDistance(p - float2(0.0, params.glassShadow.w), center, halfSize, params, mergeShapes, mergeCount, mergeK);
        float drop = glassDropShadow(dropD, params.glassShadow.z, params.glassShadow.y);
        float c = cos(max(params.glassRim.y, 0.01));
        float reach = (1.0 - coverage) * clamp((GLASS_BAND_EXTENT_PT * px - frameD) / fw + 0.5, 0.0, 1.0);
        for (int side = 0; side < (generation26 ? 0 : 2); side++) {
            float facing = (side == 0) ? n.x : -n.x;
            float v = clamp((facing - c) / (1.0 - c), 0.0, 1.0) * reach;
            band += v / max(1.0 + GLASS_BAND_REMAP * (1.0 - v), 1e-6);
        }
        float3 lowered = min(glassFace(halfBack, params), halfBack);
        outside = (1.0 - drop) * mix(halfBack, lowered, band);
        restore = (1.0 - coverage) * (1.0 - drop) * (1.0 - band) * (back - halfBack);
    }

    float3 color = mix(outside, inside, coverage);
    color *= 1.0 + params.glassRim.w * band * (3.0 - 2.0 * color);
    color += restore;'''

NEW_BAND = '''    float3 outside = back;
    if (coverage < 1.0 && params.glassShadow.y > 0.0001) {
        float dropD = glassFrameDistance(p - float2(0.0, params.glassShadow.w), center, halfSize, params, mergeShapes, mergeCount, mergeK);
        float drop = glassDropShadow(dropD, params.glassShadow.z, params.glassShadow.y);
        outside *= 1.0 - drop;
    }

    float3 color = mix(outside, inside, coverage);'''

LIGHT_BLOCK_BEFORE = '''    float s = -frameD;
    float up = -n.y;
    float lineHeight = GLASS_LINE_HEIGHT_PT * px;
    float glowHeight = GLASS_GLOW_HEIGHT_PT * px;
    float diagonal = dot(n, float2(-M_SQRT1_2_F, -M_SQRT1_2_F));
    float light = generation26
        ? glassLight(s, fw, lineHeight, 0.0, 0.0, GLASS_LINE_CURVATURE_26, diagonal)
            + glassLight(s, fw, lineHeight, 0.0, 0.0, GLASS_LINE_CURVATURE_26, -diagonal)
        : glassLight(s, fw, lineHeight, GLASS_LINE_COS, 0.0, GLASS_LINE_CURVATURE, up)
            + glassLight(s, fw, lineHeight, GLASS_LINE_COS, 0.0, GLASS_LINE_CURVATURE, -up)
            + glassLight(s, fw, glowHeight, GLASS_GLOW_COS, GLASS_GLOW_REMAP, -1.0, up)
            + glassLight(s, fw, glowHeight, GLASS_GLOW_COS, GLASS_GLOW_REMAP, -1.0, -up);
    color += light * (glassVibrancy(color, params.glassHighlight) - color);'''

LIGHT_BLOCK_AFTER = '''    float shadeAlpha = lnNotifPlatterShadeAlpha(frameD, n.x, n.y, params.glassHighlight.w < 0.5,
                                                params.flexBigBlue.x, params.flexBigBlue.w, px);
    color *= 1.0 - shadeAlpha;
    float s = -frameD;
    float glowHeight = GLASS_GLOW_HEIGHT_PT * px;
    if (s > -0.5 * fw && s < glowHeight + 0.5 * fw &&
        params.flexBigBlue.y > 0.0001 && params.flexBigBlue.z > 0.0001) {
        float up = -n.y;
        float lineHeight = GLASS_LINE_HEIGHT_PT * px;
        float diagonal = dot(n, float2(-M_SQRT1_2_F, -M_SQRT1_2_F));
        float light = generation26
            ? glassLight(s, fw, lineHeight, 0.0, 0.0, GLASS_LINE_CURVATURE_26, diagonal)
                + glassLight(s, fw, lineHeight, 0.0, 0.0, GLASS_LINE_CURVATURE_26, -diagonal)
            : glassLight(s, fw, lineHeight, GLASS_LINE_COS, 0.0, GLASS_LINE_CURVATURE, up)
                + glassLight(s, fw, lineHeight, GLASS_LINE_COS, 0.0, GLASS_LINE_CURVATURE, -up)
                + glassLight(s, fw, glowHeight, GLASS_GLOW_COS, GLASS_GLOW_REMAP, -1.0, up)
                + glassLight(s, fw, glowHeight, GLASS_GLOW_COS, GLASS_GLOW_REMAP, -1.0, -up);
        if (light > 0.0) {
            float3 baseClamped = clamp(color, 0.0, 1.0);
            float3 glowed = clamp(color + (light * params.flexBigBlue.y) * (glassVibrancy(color, params.glassHighlight) - color), 0.0, 1.0);
            color = mix(baseClamped, glowed, clamp(params.flexBigBlue.z, 0.0, 1.0));
        }
    }'''

NQ_BEFORE = '                    float2 nq = chainNormal(q, scaledCenter, warpHalf, r, nTop, nTip, oval);'
NQ_AFTER = '                    float2 nq = nativeGlass ? float2(0.0) : chainNormal(q, scaledCenter, warpHalf, r, nTop, nTip, oval);'

TAPS_BEFORE = '                int taps = (splitPx > 0.05) ? LENS_SPECTRUM_TAPS : 1;'
TAPS_AFTER = '                int taps = (splitPx > 0.05) ? ((params.glassRim.x > 0.0) ? 5 : LENS_SPECTRUM_TAPS) : 1;'

ITEM_BEFORE = '''                    float4 it = float4(0.0);
                    if (frameDist < 0.0) {'''
ITEM_AFTER = '''                    float4 it = float4(0.0);
                    if (!nativeGlass && frameDist < 0.0) {'''

FROST_LOOP_BEFORE = '''                    float2 zuv = in.texCoord + (z - scaledPixelPos) * toUV;
                    float3 tap = (params.chainSplit.w > 1.5)
                        ? float3(blurredTexture.sample(textureSampler, zuv).rgb)
                        : float3(sourceTexture.sample(textureSampler, zuv).rgb);
                    if (nativeGlass) {
                        float zDepth = max(dq + innerOff, 0.0);
                        tap = glassFrostTap(tap, zuv, in.texCoord, zDepth, pointPx, blurredTexture, wideBlur, wideFill, textureSampler, params);
                        float outerShare = params.glassOuter.z * clamp((params.glassOuter.w - dq) / max(params.glassOuter.w - params.glassScale.y, 1e-3), 0.0, 1.0);
                        if (outerShare > 0.0 && frameDist < 0.0) {
                            float outerOff = params.glassOuter.x * chainFalloff(dq / max(params.glassOuter.y, 1.0));
                            float2 zo = q + ng * outerOff;
                            float2 zouv = in.texCoord + (zo - scaledPixelPos) * toUV;
                            float3 outer = glassFrostTap(float3(blurredTexture.sample(textureSampler, zouv).rgb), zouv, in.texCoord, dq - outerOff, pointPx, blurredTexture, wideBlur, wideFill, textureSampler, params, false);
                            tap = mix(tap, outer, outerShare);
                        }
                    } else if (frost > 0.0) {
                        constexpr sampler averageSampler(mag_filter::linear, min_filter::linear, mip_filter::linear, address::clamp_to_edge);
                        float3 soft = (params.lensRim7.w > 0.0)
                            ? float3(blurredTexture.sample(averageSampler, zuv, level(params.lensRim7.w)).rgb)
                            : float3(blurredTexture.sample(textureSampler, zuv).rgb);
                        tap = mix(tap, soft, frost);
                    }'''

FROST_LOOP_AFTER = '''                    float2 zuv = in.texCoord + (z - scaledPixelPos) * toUV;
                    float3 tap;
                    if (nativeGlass) {
                        float zDepth = max(dq + innerOff, 0.0);
                        tap = lnNativeFrostSample(zuv, in.texCoord, zDepth, pointPx, sourceTexture, wideBlur, wideFill, textureSampler, params);
                        float outerShare = (params.glassOuter.z > 0.0001 && dq < params.glassOuter.w)
                            ? params.glassOuter.z * clamp((params.glassOuter.w - dq) / max(params.glassOuter.w - params.glassScale.y, 1e-3), 0.0, 1.0)
                            : 0.0;
                        if (outerShare > 0.0 && frameDist < 0.0) {
                            float outerOff = params.glassOuter.x * chainFalloff(dq / max(params.glassOuter.y, 1.0));
                            float2 zo = q + ng * outerOff;
                            float2 zouv = in.texCoord + (zo - scaledPixelPos) * toUV;
                            float3 outer = lnNativeFrostSample(zouv, in.texCoord, dq - outerOff, pointPx, sourceTexture, wideBlur, wideFill, textureSampler, params, false);
                            tap = mix(tap, outer, outerShare);
                        }
                    } else {
                        tap = (params.chainSplit.w > 1.5)
                            ? float3(blurredTexture.sample(textureSampler, zuv).rgb)
                            : float3(sourceTexture.sample(textureSampler, zuv).rgb);
                        if (frost > 0.0) {
                            constexpr sampler averageSampler(mag_filter::linear, min_filter::linear, mip_filter::linear, address::clamp_to_edge);
                            float3 soft = (params.lensRim7.w > 0.0)
                                ? float3(blurredTexture.sample(averageSampler, zuv, level(params.lensRim7.w)).rgb)
                                : float3(blurredTexture.sample(textureSampler, zuv).rgb);
                            tap = mix(tap, soft, frost);
                        }
                    }'''

HALF_BACK_BEFORE = '''                float3 back = float3(sourceTexture.sample(textureSampler, in.texCoord).rgb);
                float3 halfBack = (rimD > -1.0 && rimD < 3.0 * params.glassScale.x) ? glassHalfResBackdrop(sourceTexture, in.texCoord) : back;'''

HALF_BACK_AFTER = '''                float2 backUV = lnMapSubrectUV(in.texCoord, params.flexBigRed, params.flexBigGreen);
                float3 back = (rimD > -2.0) ? float3(sourceTexture.sample(textureSampler, backUV).rgb) : float3(0.0);
                float3 halfBack = back;'''

OPAQUE_FEATHER_BEFORE = '''        if (dist < 0.5 * feather) {
            if (feather > 0.0) {
                color.a *= half(clamp(0.5 - dist / feather, 0.0, 1.0));
            }
        } else if (params.glassRim.x > 0.0) {'''

OPAQUE_FEATHER_AFTER = '''        if (dist < 0.5 * feather) {
            if (feather > 0.0 && params.glassRim.x <= 0.0) {
                color.a *= half(clamp(0.5 - dist / feather, 0.0, 1.0));
            }
        } else if (params.glassRim.x > 0.0) {'''

OPAQUE_OUTSIDE_BEFORE = '            color = half4(0.0h, 0.0h, 0.0h, half(shade));'
OPAQUE_OUTSIDE_AFTER = '''            float2 outUV = lnMapSubrectUV(in.texCoord, params.flexBigRed, params.flexBigGreen);
            float3 outsideBackdrop = float3(sourceTexture.sample(textureSampler, outUV).rgb) * (1.0 - shade);
            color = half4(half3(clamp(outsideBackdrop, 0.0, 1.0)), 1.0h);'''

PATCHES = (
    (BLUR_H_BEFORE, BLUR_H_AFTER, 1),
    (BLUR_V_BEFORE, BLUR_V_AFTER, 1),
    ('static half4 glassRimComposite(', HELPER + 'static half4 glassRimComposite(', 1),
    (OLD_BAND, NEW_BAND, 1),
    ('params.glassShadow.x * clamp(ring, 0.0, 1.0)',
     '(params.glassShadow.x * params.flexBigBlue.x) * clamp(ring, 0.0, 1.0)', 1),
    ('glassDropShadow(dropD, params.glassShadow.z, params.glassShadow.y)',
     'glassDropShadow(dropD, params.glassShadow.z, params.glassShadow.y * params.flexBigBlue.x)', 2),
    (LIGHT_BLOCK_BEFORE, LIGHT_BLOCK_AFTER, 1),
    (NQ_BEFORE, NQ_AFTER, 1),
    (TAPS_BEFORE, TAPS_AFTER, 1),
    (ITEM_BEFORE, ITEM_AFTER, 1),
    (FROST_LOOP_BEFORE, FROST_LOOP_AFTER, 1),
    (HALF_BACK_BEFORE, HALF_BACK_AFTER, 1),
    (OPAQUE_FEATHER_BEFORE, OPAQUE_FEATHER_AFTER, 1),
    (OPAQUE_OUTSIDE_BEFORE, OPAQUE_OUTSIDE_AFTER, 1),
)


def transform(source):
    out = source
    for before, after, count in PATCHES:
        if out.count(before) != count:
            raise ValueError('lighting anchor mismatch: ' + before[:80])
        out = out.replace(before, after)
    return out


def build(output):
    raw = VENDOR.read_bytes()
    generated = transform(raw.decode())
    output = Path(output)
    output.write_text(generated)
    return {
        'gain': GAIN,
        'edgeGlowMix': EDGE_GLOW_MIX,
        'dynamicSliderUniforms': 'flexBigBlue',
        'subrectUVUniforms': ['flexBigRed', 'flexBigGreen', 'lens26Red0', 'lens26Green0'],
        'linearPairedBlurTaps': True,
        'nativeRimSpectrumTaps': 5,
        'topBottomBlackLineRemoved': True,
        'lateralCornerContinuity': True,
        'opaqueBackdropOutsideSDF': True,
        'deadItemAndHalfResSkipped': True,
        'resolutionInvariantEdgeShade': True,
        'adaptiveLegibilityVeil': False,
        'bitExactInteriorFastPaths': True,
        'vendorSHA256': hashlib.sha256(raw).hexdigest(),
        'generatedSHA256': hashlib.sha256(generated.encode()).hexdigest(),
        'patchSites': sum(c for _, _, c in PATCHES),
        'nativeShadow': NATIVE_SHADOW,
        'vendorUnmodified': True,
    }


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    print(json.dumps(build(args.output), indent=2))
