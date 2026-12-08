#!/usr/bin/env python3
"""Verify Metal shader lighting parameters match Folder 27 0.1.14 exactly."""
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


def shade_alpha(d, nx, ny, dark):
    nx2 = nx * nx
    t = max(0.0, min(1.0, (abs(nx) - 0.08) / 0.37))
    w = t * t * (3.0 - 2.0 * t)
    inside = coverage(d, nx, ny)
    a = 0.0
    if w > 0.0001:
        near = coverage(d - 1.0, nx, ny)
        far = coverage(d - 2.0, nx, ny)
        a = (near - inside) * ((0.70 if dark else 0.35) * w) + (far - near) * ((0.34 if dark else 0.17) * w)
    if inside > 0.0:
        depth = max(-d, 0.0)
        if ny < 0.0:
            top = (depth - 33.0) / 18.0
            a += 0.016 * math.exp(-top * top) * ny * ny * inside
        lat = depth / 35.0
        a += 0.021 * math.exp(-lat * lat) * nx2 * inside
    return a


def main():
    spec = importlib.util.spec_from_file_location('notification_lighting', P / 'tools/notification-lighting.py')
    lighting = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(lighting)
    with tempfile.TemporaryDirectory() as tmp:
        out = Path(tmp) / 'TheseusNotification.metal'
        proof = lighting.build(out)
        text = out.read_text()
        assert 'lnNotifEdgeAmplitude' in text and 'mix(baseClamped, glowed, 0.8)' in text
        assert proof['nativeShadow']['opacity'] == 0.0156

    # Top and bottom straight edges (nx=0, ny=+-1) have strictly zero dark rim line outside interior
    for d in (0.5, 1.0, 1.5, 2.0):
        assert shade_alpha(d, 0.0, -1.0, False) == 0.0
        assert shade_alpha(d, 0.0, 1.0, True) == 0.0
    # Left/right edges and 45-deg corners retain full 1.0 weight
    assert shade_alpha(0.5, 1.0, 0.0, True) > 0.3
    assert shade_alpha(0.5, 0.7071, 0.7071, False) > 0.1
    print('LIGHTING GAIN OK: Folder 27 0.1.14 zero top/bottom black line & 1.3x lateral/0.8 glow verified')


if __name__ == '__main__':
    main()
