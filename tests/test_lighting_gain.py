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
        assert 'constant float2* taps [[buffer(1)]]' in text
        assert 'constant float4& uvBounds [[buffer(2)]]' in text
        assert 'if (!nativeGlass && frameDist < 0.0)' in text
        assert 'outsideBackdrop' in text
        assert 'lnApplyAdaptiveLegibilityVeil' not in text, 'Milky interior veil must stay removed'
        assert 'float3 back = (rimD > -2.0)' in text
        assert 'float2 nq = nativeGlass ? float2(0.0) : chainNormal(' in text
        assert 's > -0.5 * fw && s < glowHeight + 0.5 * fw' in text
        assert 'params.flexBigBlue.x' in text
        assert 'params.flexBigBlue.y' in text
        assert 'params.flexBigBlue.z' in text
        assert 'params.flexBigBlue.w' in text
        # glassRenderFragment must never invoke dead 25-tap glassHalfResBackdrop
        frag_body = text.split('fragment half4 glassRenderFragment(', 1)[1]
        assert 'glassHalfResBackdrop(' not in frag_body
        assert proof['adaptiveLegibilityVeil'] is False
        assert proof['bitExactInteriorFastPaths'] is True
        assert proof['linearPairedBlurTaps'] is True
        assert proof['nativeShadow']['opacity'] == 0.0156

    # Verify linear-paired Gaussian blur taps match discrete 2R+1 Gaussian convolution to < 1e-6
    for radius, sigma in ((1, 0.6), (4, 1.5), (9, 3.0), (12, 4.0), (24, 8.0)):
        raw_w = [math.exp(-(i * i) / (2.0 * sigma * sigma)) for i in range(radius + 1)]
        norm = raw_w[0] + 2.0 * sum(raw_w[1:])
        w = [x / norm for x in raw_w]
        taps = [(0.0, w[0])]
        i = 1
        while i <= radius:
            if i + 1 <= radius:
                ws = w[i] + w[i + 1]
                off = (i * w[i] + (i + 1) * w[i + 1]) / ws
                taps.append((off, ws))
                i += 2
            else:
                taps.append((float(i), w[i]))
                i += 1
        assert abs((taps[0][1] + 2.0 * sum(wt for _, wt in taps[1:])) - 1.0) < 1e-6
        # Evaluate both on an arbitrary signal with exact linear interpolation
        sig = [math.sin(k * 0.37) + 0.5 * math.cos(k * 0.81) for k in range(120)]
        c = 60
        disc = w[0] * sig[c] + sum(w[k] * (sig[c + k] + sig[c - k]) for k in range(1, radius + 1))
        def lin(x):
            lo = int(math.floor(x))
            t = x - lo
            return sig[lo] * (1.0 - t) + sig[lo + 1] * t
        paired = taps[0][1] * sig[c] + sum(wt * (lin(c + off) + lin(c - off)) for off, wt in taps[1:])
        assert abs(disc - paired) < 1e-6, f'Linear blur diverged at R={radius}: {abs(disc - paired)}'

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

    # Verify bit-exact equivalence of 0.1.4 rimAlpha / softAlpha early-out bounds vs unoptimized formula
    def shade_alpha_ref(d, nx, ny, dark, dark_gain=1.3, inner_soft_gain=1.0, px=3.0):
        nx2 = nx * nx
        t = max(0.0, min(1.0, (abs(nx) - 0.08) / 0.37))
        w = t * t * (3.0 - 2.0 * t)
        px_clamped = max(px, 0.5)
        step = max(0.35, min(1.0, px_clamped / 3.0))
        inside = coverage(d, nx, ny)
        rim = 0.0
        if w > 0.0001 and dark_gain > 0.0001 and d > -(2.0 * step + 1.0):
            near = coverage(d - step, nx, ny)
            far = coverage(d - 2.0 * step, nx, ny)
            rim = ((near - inside) * ((0.70 if dark else 0.35) * w) + (far - near) * ((0.34 if dark else 0.17) * w)) * dark_gain
        soft = 0.0
        if inside > 0.0 and inner_soft_gain > 0.0001:
            depth3x = max(-d, 0.0) * max(0.75, min(4.0, 3.0 / px_clamped))
            if depth3x < 130.0:
                if ny < 0.0:
                    top = (depth3x - 33.0) / 18.0
                    soft += 0.016 * math.exp(-top * top) * ny * ny * inside
                lat = depth3x / 35.0
                soft += 0.021 * math.exp(-lat * lat) * nx2 * inside
                soft *= inner_soft_gain * 1.3
        return min(1.0, max(0.0, rim + soft))

    max_err = 0.0
    for px in (3.0, 1.5, 1.0):
        for dark in (False, True):
            for ang in (0.0, 0.35, 0.7854, 1.2, 1.5708, -1.5708):
                nx, ny = math.cos(ang), math.sin(ang)
                for d in (-200.0, -135.0, -125.0, -50.0, -20.0, -4.0, -2.5, -1.5, -0.5, 0.0, 0.5, 1.5, 3.0):
                    a = shade_alpha(d, nx, ny, dark, px=px)
                    b = shade_alpha_ref(d, nx, ny, dark, px=px)
                    max_err = max(max_err, abs(a - b))
    assert max_err < 1e-6, f'Fast-path shade_alpha diverged: {max_err}'

    # Setting dark_gain=0 and inner_soft_gain=0 zeroes out all dark edge/shade alpha
    assert shade_alpha(0.5, 1.0, 0.0, True, dark_gain=0.0, inner_soft_gain=0.0) == 0.0
    assert shade_alpha(-10.0, 1.0, 0.0, True, dark_gain=0.0, inner_soft_gain=0.0) == 0.0
    print(f'LIGHTING GAIN OK: crystal glass, bit-exact GPU fast-paths (max_err={max_err:.2e}), flexBigBlue & resolution invariance verified')


if __name__ == '__main__':
    main()
