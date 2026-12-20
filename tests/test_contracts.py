from pathlib import Path
import json, plistlib

p = Path(__file__).resolve().parents[1]
assert set(x.name for x in (p/'src').iterdir()) == {'GlassPlatterView.swift','LNGlassBridge.swift','LNNotificationHooks.mm','Filter.plist'}
assert plistlib.loads((p/'src/Filter.plist').read_bytes()) == {'Filter': {'Bundles': ['com.apple.springboard']}}
assert not (p/'backboard').exists() and not (p/'prefs').exists()
control = dict(line.split(': ', 1) for line in (p/'control').read_text().splitlines() if line)
assert control['Version'] == json.loads((p/'packaging/config.json').read_text())['version'] == '0.1.13'
assert control['Depends'] == 'mobilesubstrate, firmware (>= 17.0)'
hooks = (p/'src/LNNotificationHooks.mm').read_text()
for forbidden in ('configureStackDimming','setGrouped:', 'StackCutout', 'CAFilter', 'UIBlurEffect', 'backboardd'):
    assert forbidden not in hooks
assert 'LNCreateGlassPlatter()' in hooks and 'glass.alpha = material.alpha' in hooks
assert 'GlassPlatterView(frame: .zero)' in (p/'src/LNGlassBridge.swift').read_text()
glass = (p/'src/GlassPlatterView.swift').read_text()
assert 'systemChromeMaterialLight' not in glass and 'platter.layer.cornerRadius = radius' in glass
assert 'overrideUserInterfaceStyle' not in glass and 'UIBlurEffect(style: .systemUltraThinMaterial)' in glass
assert 'animator.fractionComplete = tone == .standard ? 0.18 : 0.14' in glass
assert 'white = dark ? 0.20 : 0.90' in glass and 'white = dark ? 0.20 : 0.93' in glass
assert 'old.stopAnimation(true)' in glass and 'guard window != nil else { return }' in glass
assert 'wash.cornerRadius = radius' in glass and 'wash.cornerCurve = platter.layer.cornerCurve' in glass
assert glass.index('addSubview(platter)') < glass.index('layer.addSublayer(wash)') < glass.index('layer.addSublayer(edge)')
assert 'platter.alpha' not in glass and 'borderWidth' not in glass
assert 'LNSetGlassPlatterTone((__bridge void *)glass, tone)' in hooks
assert 'isSelected] ? LNQuickSelected : LNQuickIdle' in hooks
assert 'LNUpdateQuickGlyph(control, material, tone)' in hooks and 'LNRestoreQuickGlyph(control)' in hooks
assert 'GlassPlatterView.Tone(rawValue: tone)' in (p/'src/LNGlassBridge.swift').read_text()
# Keep both original profiles and the full rim/shadow pipeline from 8cbbb68.
from hashlib import sha256
profiles = ''.join(line for line in glass.splitlines(True) if 'private static let' in line and 'EdgeGlow:' in line)
assert sha256(profiles.encode()).hexdigest() == 'd1f2a11225e151585cc1bbd4d49d8de77865a1ed62be24be39e22232d0efb3e3'
optics = glass[glass.index('    private func updateEdges()'):]
assert sha256(optics.encode()).hexdigest() == '3ab5aa32aa0416bab8e2f029e554eb10101934338a89472628bdd902461913c8'
print('Adaptive washes, original edge profiles and shadow pipeline OK')
assert 'radius: cornerRadius' in glass and 'shadowImage(bar: size, cornerRadius: cornerRadius' in glass
assert 'LNIsKindOfClassName(parent, "PLPlatterView")' in hooks and '[v isKindOfClass:UIControl.class]' in hooks
assert 'LNSetGlassPlatterRadius((__bridge void *)glass, nativeRadius, continuous ? 1 : 0)' in hooks
assert 'platter.frame = bounds' in glass and 'usesContinuousCorners ? .continuous : .circular' in glass
assert 'chromeRect' not in glass and 'let radius = body.height * scale / 2' not in glass
for line in hooks.splitlines():
    if '[view setNeedsLayout]' in line: assert 'LNIsNotificationMaterial(view)' in line
assert 'nativeRadius <= 0' in hooks and 'nativeRadius = 20' not in hooks
for name in (
    'PLPlatterActionButton', 'NCClickInteractionPresentedControl', 'NCToggleControl', 'PLGlyphControl',
    'CSQuickActionsButton', 'CSFocusActivityIndicator', 'CSAdjunctItemView',
    'NCNotificationListSupplementaryHostingView', 'NCNotificationSummaryPlatterView',
    'NCDigestSummaryPlatterView', 'PLPlatterDiscoveryView', 'PLExpandedPlatterView',
    'flashlight-orb-button', 'camera-orb-button', 'clear-all-button',
):
    assert f'"{name}"' in hooks
assert 'LNIsBackgroundOnly(candidate, 5)' in hooks and 'if (previous != background)' in hooks
assert 'LNScanVisibleWindows()' in hooks
assert 'guard bounds.width > 2, bounds.height > 2' in glass
assert 'LNSyncBackground(background, control, roundButton)' in hooks
print('Full Lock Screen/notification coverage, Option A light quick actions, and original rim OK')
