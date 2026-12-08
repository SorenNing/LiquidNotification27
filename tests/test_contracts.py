#!/usr/bin/env python3
"""Contract and isolation checks for Notification 27 (LiquidNotification27)."""
from pathlib import Path
import importlib.util, json, plistlib, tempfile

P = Path(__file__).resolve().parents[1]


def main():
    cfg = json.loads((P / 'packaging/config.json').read_text())
    ctrl = dict(line.split(': ', 1) for line in (P / 'control').read_text().splitlines() if ': ' in line)
    assert ctrl['Package'] == cfg['package'] == 'com.ning.liquidnotification'
    assert ctrl['Name'] == cfg['displayName'] == 'Notification 27'
    assert ctrl['Version'] == cfg['version'] == '0.1.0'
    assert ctrl['Author'] == 'Ning' and ctrl['Maintainer'] == 'Ning'
    assert ctrl['Conflicts'] == 'com.ning.notificationplatterglass'

    # Process filters strictly scoped
    assert plistlib.loads((P / 'src/Filter.plist').read_bytes()) == {'Filter': {'Bundles': ['com.apple.springboard']}}
    assert plistlib.loads((P / 'backboard/Filter.plist').read_bytes()) == {'Filter': {'Bundles': ['com.apple.backboardd']}}

    # Zero legacy GF / Folder symbol leakage in production code
    for folder in ('src', 'backboard'):
        for f in (P / folder).glob('*'):
            if f.suffix not in ('.h', '.mm', '.m'):
                continue
            txt = f.read_text()
            for forbidden in ('com.ning.glassfolder', 'GlassFolder', 'GFTheseus', 'GFBackboard', 'gf-backboardd-guard'):
                assert forbidden not in txt, f'Forbidden symbol {forbidden} in {f}'

    # Critical 0.1.14 rendering invariants preserved
    renderer = (P / 'backboard/LNTheseusClearRenderer.mm').read_text()
    assert 'MTLLoadActionClear' not in renderer, 'MTLLoadActionClear must stay removed'
    assert 'MTLLoadActionLoad' in renderer and 'MTLLoadActionDontCare' in renderer
    platter_view = (P / 'src/LNGlassPlatterView.mm').read_text()
    assert 'LNSetIfChanged(layer, @"ignoresScreenClip", @NO)' in platter_view
    assert 'shadowOpacity = 0.0156f' in platter_view
    assert 'LNBackboardReadyState' in platter_view

    # Fail-closed guard in hooks and action glass
    hooks = (P / 'src/LNNotificationHooks.mm').read_text()
    actions = (P / 'src/LNActionGlass.mm').read_text()
    assert 'LNBackboardIsReady()' in hooks and 'LNBackboardIsReady()' in actions
    assert 'LNRestoreAllMaterials()' in hooks and 'LNRestoreAllActionGlass()' in hooks

    # Lighting generator patches cleanly without modifying Vendor
    spec = importlib.util.spec_from_file_location('notification_lighting', P / 'tools/notification-lighting.py')
    lighting = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(lighting)
    with tempfile.TemporaryDirectory() as tmp:
        proof = lighting.build(Path(tmp) / 'out.metal')
        assert proof['gain'] == 1.3 and proof['edgeGlowMix'] == 0.8
        assert proof['topBottomBlackLineRemoved'] is True
        assert proof['patchSites'] == 7

    print('CONTRACTS OK: Notification 27 0.1.0 isolation & Folder 27 0.1.14 invariants verified')


if __name__ == '__main__':
    main()
