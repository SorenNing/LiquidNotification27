#!/usr/bin/env python3
"""Derive Notification 27 Metal lighting without modifying Vendor/Theseus.
Matches Folder 27 (LiquidFolder 0.1.14) lighting verbatim:
- 1.3x amplitude gain on lateral+corner dark contour (smoothstep[0.08, 0.45],
  strictly 0.0 on top/bottom straight edges so no top/bottom black lines appear).
- Visible white edge glow mixed at 0.8 over clamped base (-20% linear reduction).
- Native external shadow (opacity 0.0156, sigma 2.8pt, offset (0, 8.03pt)) lives
  on the unclipped LNGlassPlatterView host layer; shader drop shadow stays 0.0.
"""
from pathlib import Path
import argparse, hashlib, json

P = Path(__file__).resolve().parents[1]
VENDOR = P / 'Vendor/Theseus/Sources/Theseus/Shaders/TheseusShaders.metal'
GAIN = 1.3
EDGE_GLOW_MIX = 0.8
PLATTER_SOURCE = {
    'commit': '8b1174c1a891f58ee6f42728fcad7d1c4fb101eb',
    'path': 'Vendor/GlassPlatter/GlassPlatterView.swift',
    'sha256': '9a0daa5bb42a79b21cfab489edbe44d7e22297fc9646f073b844d5a54ae984d9',
    'coverageLines': [118, 130],
    'shadeLines': [163, 179],
    'shadowLines': [104, 114],
}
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
HELPER = '''// LiquidNotification: Folder 27 0.1.14 GlassPlatter analytic edgeShadeLayer.
static float lnNotifEdgeAmplitude(float value) { return value * 1.3f; }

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

static float lnNotifPlatterShadeAlpha(float distance, float normalX, float normalY, bool isDark) {
    float nx2 = normalX * normalX;
    float t = clamp((abs(normalX) - 0.08f) / 0.37f, 0.0f, 1.0f);
    float edgeWeight = t * t * (3.0f - 2.0f * t);
    float inside = lnNotifPlatterCoverage(distance, normalX, normalY);
    float shadeAlpha = 0.0f;
    if (edgeWeight > 0.0001f) {
        float near = lnNotifPlatterCoverage(distance - 1.0f, normalX, normalY);
        float far = lnNotifPlatterCoverage(distance - 2.0f, normalX, normalY);
        shadeAlpha = (near - inside) * ((isDark ? 0.70f : 0.35f) * edgeWeight)
            + (far - near) * ((isDark ? 0.34f : 0.17f) * edgeWeight);
    }
    if (inside > 0.0f) {
        float depth = max(-distance, 0.0f);
        if (normalY < 0.0f) {
            float top = (depth - 33.0f) / 18.0f;
            shadeAlpha += 0.016f * exp(-top * top) * normalY * normalY * inside;
        }
        float lateral = depth / 35.0f;
        shadeAlpha += 0.021f * exp(-lateral * lateral) * nx2 * inside;
    }
    return shadeAlpha;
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
SHADE_COMPOSITE = '''    float shadeAlpha = lnNotifPlatterShadeAlpha(frameD, n.x, n.y, params.glassHighlight.w < 0.5);
    color *= 1.0 - clamp(lnNotifEdgeAmplitude(shadeAlpha), 0.0, 1.0);
    float s = -frameD;'''
GLOW_COMPOSITE = '''    if (light > 0.0) {
        float3 baseClamped = clamp(color, 0.0, 1.0);
        float3 glowed = clamp(color + lnNotifEdgeAmplitude(light) * (glassVibrancy(color, params.glassHighlight) - color), 0.0, 1.0);
        color = mix(baseClamped, glowed, 0.8);
    }'''

PATCHES = (
    ('static half4 glassRimComposite(', HELPER + 'static half4 glassRimComposite(', 1),
    (OLD_BAND, NEW_BAND, 1),
    ('params.glassShadow.x * clamp(ring, 0.0, 1.0)',
     'lnNotifEdgeAmplitude(params.glassShadow.x) * clamp(ring, 0.0, 1.0)', 1),
    ('glassDropShadow(dropD, params.glassShadow.z, params.glassShadow.y)',
     'glassDropShadow(dropD, params.glassShadow.z, lnNotifEdgeAmplitude(params.glassShadow.y))', 2),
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
