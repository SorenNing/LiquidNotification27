from pathlib import Path
import json, plistlib

p = Path(__file__).resolve().parents[1]
assert set(x.name for x in (p/'src').iterdir()) == {'GlassPlatterView.swift','LNGlassBridge.swift','LNNotificationHooks.mm','Filter.plist'}
assert plistlib.loads((p/'src/Filter.plist').read_bytes()) == {'Filter': {'Bundles': ['com.apple.springboard']}}
assert not (p/'backboard').exists() and not (p/'prefs').exists()
control = dict(line.split(': ', 1) for line in (p/'control').read_text().splitlines() if line)
assert control['Version'] == json.loads((p/'packaging/config.json').read_text())['version'] == '0.1.11'
assert control['Depends'] == 'mobilesubstrate, firmware (>= 17.0)'
hooks = (p/'src/LNNotificationHooks.mm').read_text()
for forbidden in ('configureStackDimming','setGrouped:', 'StackCutout', 'CAFilter', 'UIBlurEffect', 'backboardd'):
    assert forbidden not in hooks
assert 'LNCreateGlassPlatter()' in hooks and 'glass.alpha = material.alpha' in hooks
assert 'GlassPlatterView(frame: .zero)' in (p/'src/LNGlassBridge.swift').read_text()
glass = (p/'src/GlassPlatterView.swift').read_text()
assert 'systemChromeMaterialLight' in glass and 'platter.layer.cornerRadius = radius' in glass
assert 'radius: cornerRadius' in glass and 'shadowImage(bar: size, cornerRadius: cornerRadius' in glass
assert 'material.superview == platter' in hooks and '[v isKindOfClass:UIControl.class]' in hooks
assert 'LNSetGlassPlatterRadius((__bridge void *)glass, nativeRadius, continuous ? 1 : 0)' in hooks
assert 'platter.frame = bounds' in glass and 'usesContinuousCorners ? .continuous : .circular' in glass
assert 'chromeRect' not in glass and 'let radius = body.height * scale / 2' not in glass
for line in hooks.splitlines():
    if '[view setNeedsLayout]' in line: assert 'LNIsNotificationMaterial(view)' in line
assert 'nativeRadius <= 0' in hooks and 'nativeRadius = 20' not in hooks
for name in ('PLPlatterActionButton', 'NCClickInteractionPresentedControl', 'NCToggleControl', 'CSQuickActionsButton', 'flashlight-orb-button', 'camera-orb-button', 'clear-all-button'):
    assert f'"{name}"' in hooks
assert 'LNIsBackgroundOnly(candidate, 5)' in hooks and 'if (previous != background)' in hooks
assert 'guard bounds.width > 2, bounds.height > 2' in glass
assert 'LNSyncBackground(background, control, roundButton)' in hooks
print('Native notification corners and scoped button backgrounds OK')
