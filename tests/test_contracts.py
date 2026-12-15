from pathlib import Path
import hashlib, json, plistlib

p = Path(__file__).resolve().parents[1]
assert hashlib.sha256((p/'src/GlassPlatterView.swift').read_bytes()).hexdigest() == '9a0daa5bb42a79b21cfab489edbe44d7e22297fc9646f073b844d5a54ae984d9'
assert set(x.name for x in (p/'src').iterdir()) == {'GlassPlatterView.swift','LNGlassBridge.swift','LNNotificationHooks.mm','Filter.plist'}
assert plistlib.loads((p/'src/Filter.plist').read_bytes()) == {'Filter': {'Bundles': ['com.apple.springboard']}}
assert not (p/'backboard').exists() and not (p/'prefs').exists()
control = dict(line.split(': ', 1) for line in (p/'control').read_text().splitlines() if line)
assert control['Version'] == json.loads((p/'packaging/config.json').read_text())['version'] == '0.1.9'
assert control['Depends'] == 'mobilesubstrate, firmware (>= 17.0)'
hooks = (p/'src/LNNotificationHooks.mm').read_text()
for forbidden in ('configureStackDimming','setGrouped:', 'StackCutout', 'CAFilter', 'UIBlurEffect', 'backboardd'):
    assert forbidden not in hooks
assert 'LNCreateGlassPlatter()' in hooks and 'glass.alpha = material.alpha' in hooks
assert 'GlassPlatterView(frame: .zero)' in (p/'src/LNGlassBridge.swift').read_text()
print('Original GlassPlatter SHA-256 and material-only contract OK')
