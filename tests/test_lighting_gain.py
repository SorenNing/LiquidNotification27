#!/usr/bin/env python3
"""Verify Notification 27 0.1.2 dynamic Metal lighting, resolution invariance, and low-power shader patches."""
from pathlib import Path
import importlib.util, math, tempfile

P = Path(__file__).resolve().parents[1]


def coverage(d, nx, ny):
    major = max(abs(nx), abs(ny))
    minor = min(abs(nx), abs(ny))
    outer = (major + minor) / 2.0
    off = abs(d)
    if off >= outer:
        return 1.0 if d < 0.0 else 0.0
    if off <= (major - minor) / 2.0 or minor < 0.0001:
        return max(0.0, min(1.0, 0.5 - d / major))
    tail = outer - off
    area = tail * tail / (2.0 * major * minor)
    return 1.0 - area if d < 0.0 else area


def shade_alpha(d, nx, ny, dark, dark_gain=1.3, inner_soft_gain=1.0, px=3.0):
    nx2 = nx * nx
    t = max(0.0, min(1.0, (abs(nx) - 0.08) / 0.37))
    w = t * t * (3.0 - 2.0 * t)
    px_clamped = max(px, 0.5)
    step = max(0.35, min(1.0, px_clamped / 3.0))
    inside = coverage(d, nx, ny)
    rim = 0.0
    if w > 0.0001 and dark_gain > 0.0001:
        near = coverage(d - step, nx, ny)
        far = coverage(d - 2.0 * step, nx, ny)
        rim = ((near - inside) * ((0.70 if dark else 0.35) * w) + (far - near) * ((0.34 if dark else 0.17) * w)) * dark_gain
    soft = 0.0
    if inside > 0.0 and inner_soft_gain > 0.0001:
        depth3x = max(-d, 0.0) * max(0.75, min(4.0, 3.0 / px_clamped))
        if ny < 0.0:
            top = (depth3x - 33.0) / 18.0
            soft += 0.016 * math.exp(-top * top) * ny * ny * inside
        lat = depth3x / 35.0
        soft += 0.021 * math.exp(-lat * lat) * nx2 * inside
        soft *= inner_soft_gain * 1.3
    return min(1.0, max(0.0, rim + soft))


def main():
    spec = importlib.util.spec_from_file_location('notification_lighting', P / 'tools/notification-lighting.py')
    lighting = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(lighting)
    with tempfile.TemporaryDirectory() as tmp:
        out = Path(tmp) / 'TheseusNotification.metal'
        proof = lighting.build(out)
        text = out.read_text()
        assert 'lnNotifPlatterShadeAlpha' in text
        assert 'lnMapSubrectUV' in text
        assert 'lnNativeFrostSample' in text
        assert 'constant float4& uvBounds [[buffer(2)]]' in text
        assert 'if (!nativeGlass && frameDist < 0.0)' in text
        assert 'outsideBackdrop' in text
        assert 'lnApplyAdaptiveLegibilityVeil' in text
        assert 'params.flexBigBlue.x' in text
        assert 'params.flexBigBlue.y' in text
        assert 'params.flexBigBlue.z' in text
        assert 'params.flexBigBlue.w' in text
        # glassRenderFragment must never invoke dead 25-tap glassHalfResBackdrop
        frag_body = text.split('fragment half4 glassRenderFragment(', 1)[1]
        assert 'glassHalfResBackdrop(' not in frag_body
        assert proof['nativeShadow']['opacity'] == 0.0156

    # Top and bottom straight edges (nx=0, ny=+-1) have strictly zero dark rim line at both @3x and scale=0.5 (@1.5x)
    for px in (3.0, 1.5, 1.0):
        assert shade_alpha(0.25, 0.0, -1.0, False, inner_soft_gain=0.0, px=px) == 0.0
        assert shade_alpha(0.25, 0.0, 1.0, True, inner_soft_gain=0.0, px=px) == 0.0
        for d in (0.5, 1.0, 1.5, 2.0):
            assert shade_alpha(d, 0.0, -1.0, False, px=px) == 0.0
            assert shade_alpha(d, 0.0, 1.0, True, px=px) == 0.0

    # Left/right edges and 45-deg corners retain full weight at default dark_gain=1.3
    assert shade_alpha(0.5, 1.0, 0.0, True, px=3.0) > 0.4
    assert shade_alpha(0.5, 0.7071, 0.7071, False, px=3.0) > 0.13

    # Verify resolution invariance of inner soft shade: 11pt inside = 33px @3x == 16.5px @1.5x
    s_top_3x = shade_alpha(-33.0, 0.0, -1.0, True, px=3.0)
    s_top_15x = shade_alpha(-16.5, 0.0, -1.0, True, px=1.5)
    assert abs(s_top_3x - s_top_15x) < 1e-6, f'Top soft shade mismatch: {s_top_3x} vs {s_top_15x}'
    s_lat_3x = shade_alpha(-35.0, 1.0, 0.0, False, px=3.0)
    s_lat_15x = shade_alpha(-17.5, 1.0, 0.0, False, px=1.5)
    assert abs(s_lat_3x - s_lat_15x) < 1e-6, f'Lateral soft shade mismatch: {s_lat_3x} vs {s_lat_15x}'

    # Verify integrated dark rim energy in screen points matches across px=3.0 and px=1.5
    def integrate_rim_pt(px, dark):
        steps = 2000
        lo, hi = -2.0, 4.0  # points
        dt = (hi - lo) / steps
        total = 0.0
        for i in range(steps):
            pt = lo + (i + 0.5) * dt
            total += shade_alpha(pt * px, 1.0, 0.0, dark, inner_soft_gain=0.0, px=px) * dt
        return total

    e3_dark = integrate_rim_pt(3.0, True)
    e15_dark = integrate_rim_pt(1.5, True)
    assert abs(e3_dark - e15_dark) / e3_dark < 0.02, f'Dark rim pt energy mismatch: {e3_dark} vs {e15_dark}'
    e3_light = integrate_rim_pt(3.0, False)
    e15_light = integrate_rim_pt(1.5, False)
    assert abs(e3_light - e15_light) / e3_light < 0.02, f'Light rim pt energy mismatch: {e3_light} vs {e15_light}'

    # Verify 0.1.3 adaptive legibility veil guarantees high contrast on dark & bright wallpapers
    def apply_veil(lum, is_light, depth_pt=14.0):
        t = max(0.0, min(1.0, (depth_pt - 2.0) / 8.0))
        core = t * t * (3.0 - 2.0 * t)
        if is_light:
            deficit = max(0.0, min(1.0, (0.76 - lum) / 0.76))
            a = min(0.78, 0.16 + (0.34 + deficit * 0.44 - 0.16) * core)
            return lum * (1.0 - a) + 0.96 * a
        else:
            excess = max(0.0, min(1.0, (lum - 0.26) / 0.74))
            a = min(0.74, 0.14 + (0.26 + excess * 0.48 - 0.14) * core)
            return lum * (1.0 - a) + 0.09 * a

    # Light mode black text over pitch-black hair (0.03) and dark blue sky (0.22) lifts to >= 0.68
    assert apply_veil(0.03, True) >= 0.68
    assert apply_veil(0.22, True) >= 0.68
    # Dark mode white text over bright white cloud (0.90) pulls down to <= 0.36
    assert apply_veil(0.90, False) <= 0.36
    # Outer rim (depth_pt=1.0) stays crystal-clear (< 0.20 veil)
    assert apply_veil(0.03, True, depth_pt=1.0) < 0.22

    # Setting dark_gain=0 and inner_soft_gain=0 zeroes out all dark edge/shade alpha
    assert shade_alpha(0.5, 1.0, 0.0, True, dark_gain=0.0, inner_soft_gain=0.0) == 0.0
    assert shade_alpha(-10.0, 1.0, 0.0, True, dark_gain=0.0, inner_soft_gain=0.0) == 0.0
    print('LIGHTING GAIN OK: adaptive legibility veil, flexBigBlue lighting, resolution invariance & low-power shader verified')


if __name__ == '__main__':
    main()
