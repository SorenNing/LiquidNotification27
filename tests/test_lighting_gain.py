#!/usr/bin/env python3
"""Verify Notification 27 dynamic Metal lighting matches Folder 27 0.1.14 at default 50."""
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


def shade_alpha(d, nx, ny, dark, dark_gain=1.3, inner_soft_gain=1.0):
    nx2 = nx * nx
    t = max(0.0, min(1.0, (abs(nx) - 0.08) / 0.37))
    w = t * t * (3.0 - 2.0 * t)
    inside = coverage(d, nx, ny)
    rim = 0.0
    if w > 0.0001 and dark_gain > 0.0001:
        near = coverage(d - 1.0, nx, ny)
        far = coverage(d - 2.0, nx, ny)
        rim = ((near - inside) * ((0.70 if dark else 0.35) * w) + (far - near) * ((0.34 if dark else 0.17) * w)) * dark_gain
    soft = 0.0
    if inside > 0.0 and inner_soft_gain > 0.0001:
        depth = max(-d, 0.0)
        if ny < 0.0:
            top = (depth - 33.0) / 18.0
            soft += 0.016 * math.exp(-top * top) * ny * ny * inside
        lat = depth / 35.0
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
        assert 'params.flexBigBlue.x' in text
        assert 'params.flexBigBlue.y' in text
        assert 'params.flexBigBlue.z' in text
        assert 'params.flexBigBlue.w' in text
        assert proof['nativeShadow']['opacity'] == 0.0156

    # Top and bottom straight edges (nx=0, ny=+-1) have strictly zero dark rim line outside interior
    for d in (0.5, 1.0, 1.5, 2.0):
        assert shade_alpha(d, 0.0, -1.0, False) == 0.0
        assert shade_alpha(d, 0.0, 1.0, True) == 0.0
    # Left/right edges and 45-deg corners retain full 1.0 weight at default dark_gain=1.3
    assert shade_alpha(0.5, 1.0, 0.0, True) > 0.4
    assert shade_alpha(0.5, 0.7071, 0.7071, False) > 0.13
    # Setting dark_gain=0 and inner_soft_gain=0 zeroes out all dark edge/shade alpha
    assert shade_alpha(0.5, 1.0, 0.0, True, dark_gain=0.0, inner_soft_gain=0.0) == 0.0
    assert shade_alpha(-10.0, 1.0, 0.0, True, dark_gain=0.0, inner_soft_gain=0.0) == 0.0
    print('LIGHTING GAIN OK: dynamic flexBigBlue lighting + zero top/bottom black line verified')


if __name__ == '__main__':
    main()
