#!/usr/bin/env python3
"""Derive Notification 27 dynamic Metal lighting without modifying Vendor/Theseus.
Reads live slider uniforms from params.flexBigBlue (unused by Theseus when flexGlow.x == 0):
  flexBigBlue.x = edgeDarkGain   (default 1.3 at slider 50)
  flexBigBlue.y = edgeGlowGain   (default 1.3 at slider 50)
  flexBigBlue.z = edgeGlowMix    (default 0.8 at slider 50)
  flexBigBlue.w = innerSoftGain  (default 1.0 at slider 50)
At all-50 defaults, output matches Folder 27 (LiquidFolder 0.1.14) verbatim.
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
HELPER = '''// LiquidNotification: dynamic GlassPlatter analytic edgeShadeLayer driven by flexBigBlue.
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
                                      bool isDark, float darkGain, float innerSoftGain) {
    float nx2 = normalX * normalX;
    float t = clamp((abs(normalX) - 0.08f) / 0.37f, 0.0f, 1.0f);
    float edgeWeight = t * t * (3.0f - 2.0f * t);
    float inside = lnNotifPlatterCoverage(distance, normalX, normalY);
    float rimAlpha = 0.0f;
    if (edgeWeight > 0.0001f && darkGain > 0.0001f) {
        float near = lnNotifPlatterCoverage(distance - 1.0f, normalX, normalY);
        float far = lnNotifPlatterCoverage(distance - 2.0f, normalX, normalY);
        rimAlpha = ((near - inside) * ((isDark ? 0.70f : 0.35f) * edgeWeight)
                 + (far - near) * ((isDark ? 0.34f : 0.17f) * edgeWeight)) * darkGain;
    }
    float softAlpha = 0.0f;
    if (inside > 0.0f && innerSoftGain > 0.0001f) {
        float depth = max(-distance, 0.0f);
        if (normalY < 0.0f) {
            float top = (depth - 33.0f) / 18.0f;
            softAlpha += 0.016f * exp(-top * top) * normalY * normalY * inside;
        }
        float lateral = depth / 35.0f;
        softAlpha += 0.021f * exp(-lateral * lateral) * nx2 * inside;
        softAlpha *= innerSoftGain * 1.3f;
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
    if (coverage < 1.0) {
        float dropD = glassFrameDistance(p - float2(0.0, params.glassShadow.w), center, halfSize, params, mergeShapes, mergeCount, mergeK);
        float drop = glassDropShadow(dropD, params.glassShadow.z, params.glassShadow.y);
        outside *= 1.0 - drop;
    }

    float3 color = mix(outside, inside, coverage);'''
SHADE_COMPOSITE = '''    float shadeAlpha = lnNotifPlatterShadeAlpha(frameD, n.x, n.y, params.glassHighlight.w < 0.5,
                                                params.flexBigBlue.x, params.flexBigBlue.w);
    color *= 1.0 - shadeAlpha;
    float s = -frameD;'''
GLOW_COMPOSITE = '''    if (light > 0.0 && params.flexBigBlue.y > 0.0001 && params.flexBigBlue.z > 0.0001) {
        float3 baseClamped = clamp(color, 0.0, 1.0);
        float3 glowed = clamp(color + (light * params.flexBigBlue.y) * (glassVibrancy(color, params.glassHighlight) - color), 0.0, 1.0);
        color = mix(baseClamped, glowed, clamp(params.flexBigBlue.z, 0.0, 1.0));
    }'''

PATCHES = (
    ('static half4 glassRimComposite(', HELPER + 'static half4 glassRimComposite(', 1),
    (OLD_BAND, NEW_BAND, 1),
    ('params.glassShadow.x * clamp(ring, 0.0, 1.0)',
     '(params.glassShadow.x * params.flexBigBlue.x) * clamp(ring, 0.0, 1.0)', 1),
    ('glassDropShadow(dropD, params.glassShadow.z, params.glassShadow.y)',
     'glassDropShadow(dropD, params.glassShadow.z, params.glassShadow.y * params.flexBigBlue.x)', 2),
    ('    float s = -frameD;', SHADE_COMPOSITE, 1),
    ('    color += light * (glassVibrancy(color, params.glassHighlight) - color);',
     GLOW_COMPOSITE, 1),
)


def transform(source):
    out = source
    for before, after, count in PATCHES:
        if out.count(before) != count:
            raise ValueError('lighting anchor mismatch: ' + before)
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
        'topBottomBlackLineRemoved': True,
        'lateralCornerContinuity': True,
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
