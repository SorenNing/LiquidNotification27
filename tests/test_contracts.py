#!/usr/bin/env python3
"""Contract, isolation, and native Settings checks for Notification 27 (LiquidNotification27)."""
from pathlib import Path
import importlib.util, json, plistlib, tempfile

P = Path(__file__).resolve().parents[1]

EXPECTED_SLIDER_KEYS = [
    'blurStrength',
    'blurOpacity',
    'innerRefraction',
    'innerRefractionHeight',
    'outerRefraction',
    'edgeWidth',
    'chromaticSpread',
    'faceLift',
    'colorSaturation',
    'faceFillTint',
    'edgeGlowStrength',
    'highlightBoost',
    'edgeDarkStrength',
    'innerSoftShade',
    'shadowOpacity',
    'shadowRadius',
    'shadowOffsetY',
]


def main():
    cfg = json.loads((P / 'packaging/config.json').read_text())
    ctrl = dict(line.split(': ', 1) for line in (P / 'control').read_text().splitlines() if ': ' in line)
    assert ctrl['Package'] == cfg['package'] == 'com.ning.liquidnotification'
    assert ctrl['Name'] == cfg['displayName'] == 'Notification 27'
    assert ctrl['Version'] == cfg['version'] == '0.1.8'
    assert ctrl['Author'] == 'Ning' and ctrl['Maintainer'] == 'Ning'
    assert ctrl['Conflicts'] == 'com.ning.notificationplatterglass'
    assert 'preferenceloader' in ctrl['Depends']
    assert 'Icon' not in ctrl, 'No Icon field allowed in control'

    # No icon PNG assets anywhere in repository
    pngs = [str(p.relative_to(P)) for p in P.rglob('*.png') if '.git' not in p.parts]
    assert not pngs, f'Unexpected PNG icon files: {pngs}'

    # Process filters strictly scoped
    assert plistlib.loads((P / 'src/Filter.plist').read_bytes()) == {'Filter': {'Bundles': ['com.apple.springboard']}}
    assert plistlib.loads((P / 'backboard/Filter.plist').read_bytes()) == {'Filter': {'Bundles': ['com.apple.backboardd']}}

    # Zero legacy GF / Folder symbol leakage in production code
    for folder in ('src', 'backboard', 'prefs'):
        for f in (P / folder).glob('*'):
            if f.suffix not in ('.h', '.mm', '.m'):
                continue
            txt = f.read_text()
            for forbidden in ('com.ning.glassfolder', 'GlassFolder', 'GFTheseus', 'GFBackboard', 'gf-backboardd-guard'):
                assert forbidden not in txt, f'Forbidden symbol {forbidden} in {f}'

    # Critical 0.1.2 rendering, low-power, and Folder 27 0.1.15 invariants preserved
    renderer = (P / 'backboard/LNTheseusClearRenderer.mm').read_text()
    assert 'MTLLoadActionClear' not in renderer, 'MTLLoadActionClear must stay removed'
    assert 'MTLLoadActionLoad' in renderer and 'MTLLoadActionDontCare' in renderer
    assert 'att.blendingEnabled = NO;' in renderer, 'Composite pass must disable blending'
    assert 'att.blendingEnabled = YES;' not in renderer, 'Composite blending must remain disabled'
    assert 'MTLPixelFormatBGRA8Unorm' in renderer, 'Blur scratch must stay 32-bit BGRA8Unorm'
    assert 'CheckoutBucketedScratchLocked' in renderer and 'AlignBucket64' in renderer
    assert 'LNTheseusComputeLinearBlurTaps' in renderer, 'Linear-paired blur taps required'
    assert 'EncodeCropPass' not in renderer, 'EncodeCropPass must stay eliminated via sub-rect UV clamping'
    assert 'MTLStorageModeManaged' in renderer, 'macOS non-unified GPU storage mode guard must exist'

    backboard_render = (P / 'backboard/LNBackboardRender.mm').read_text()
    assert 'MatchesSurfaceBoundsPairAt' in backboard_render, 'World-origin bounds calibration required'
    assert 'LNTheseusRenderMappedWithPrefs' in backboard_render, 'Single-pass prevalidated Metal render required'
    assert 'notify_register_dispatch' in backboard_render and 'gPrefsGeneration' in backboard_render
    assert '@"version": @"0.1.8"' in backboard_render

    platter_view = (P / 'src/LNGlassPlatterView.mm').read_text()
    assert 'LNSetIfChanged(layer, @"ignoresScreenClip", @NO)' in platter_view
    assert 'LNSetIfChanged(layer, @"scale", @0.5)' in platter_view
    assert 'LNSetIfChanged(layer, @"reducesCaptureBitDepth", @YES)' in platter_view
    assert 'setReducesCaptureBitDepth:' in platter_view
    assert 'notificationStackDepth' in platter_view and 'rearStackLayer' in platter_view
    assert 'ln_setRearStackCutoutRect:' in platter_view and 'kCAFillRuleEvenOdd' in platter_view
    assert 'viewportCulled' in platter_view and 'LNUpdateWallpaperLegibilityFromSettings' in platter_view
    assert 'LNApplyWallpaperContrastToView' in platter_view and 'LNRestoreWallpaperContrastForView' in platter_view
    assert 'LNPrefsShadowOpacity' in platter_view
    assert 'LNBackboardReadyState' in platter_view
    assert 'LN_NOTIF_PREFS_CHANGED_NOTIFY' in platter_view
    # Variant flip must only happen in ln_reloadPrefs, never in ln_refreshGeometry
    refresh_body = platter_view.split('- (void)ln_refreshGeometry {', 1)[1]
    assert 'binding.variant ^=' not in refresh_body, 'ln_refreshGeometry must not flip variant per resize'

    # Fail-closed guard, geometric+z-order stack adjudication (no blind index/dimming blackout),
    # native backdrop pause & viewport culling
    hooks = (P / 'src/LNNotificationHooks.mm').read_text()
    actions = (P / 'src/LNActionGlass.mm').read_text()
    assert 'LNBackboardIsReady()' in hooks and 'LNBackboardIsReady()' in actions
    assert 'LNRestoreAllMaterials()' in hooks and 'LNRestoreAllActionGlass()' in hooks
    assert 'LNApplyRearStackContent' in hooks and 'LNRestoreRearStackContent' in hooks
    assert 'LNStackCoversRear' in hooks and 'NCNotificationListView' in hooks
    assert 'ln_setRearStackCutoutRect:' in hooks and 'LNReviveOverlayIfVisible' in hooks
    assert 'LNNativeStackDepthKey' not in hooks, 'Blind index-based stack depth must stay removed'
    assert 'LNDimmingStackDepthKey' not in hooks, 'Sticky transform-dimming stack depth must stay removed'
    assert 'hasNativeStack' not in hooks, 'Never bypass geometric front-card protection'
    assert '_layoutGroupedViewForGroupingLayout:atIndex:isExistingView:leadingViewHeight:' in hooks
    assert 'configureStackDimmingForTransform:' in hooks
    assert 'LNSetMaterialBackdropPaused' in hooks
    assert 'LNUpdateViewportCulling' in hooks
    assert 'LNApplyContrastForMaterial' in hooks and 'LNRestoreContrastForMaterial' in hooks
    assert 'LNActionSetBackdropPaused' in actions
    assert 'LNActionApplyWallpaperContrast' in actions

    # Native system Settings bundle contracts (pure PSListController, 17 titled sliders, 0..100 default 50, zero icons)
    info = plistlib.loads((P / 'prefs/Resources/Info.plist').read_bytes())
    assert info['CFBundleExecutable'] == 'LiquidNotificationPrefs'
    assert info['CFBundleShortVersionString'] == '0.1.8'
    assert info['CFBundleVersion'] == '0.1.8'
    assert info['NSPrincipalClass'] == 'LNPrefsController'

    entry = plistlib.loads((P / 'prefs/Notification27.plist').read_bytes())['entry']
    assert entry['bundle'] == 'LiquidNotificationPrefs'
    assert entry['detail'] == 'LNPrefsController'
    assert entry['isController'] is True
    assert 'icon' not in entry, 'PreferenceLoader entry must have no icon'

    root = plistlib.loads((P / 'prefs/Resources/Root.plist').read_bytes())
    items = root['items']
    found_keys = []
    for idx, item in enumerate(items):
        assert 'icon' not in item, f'Root.plist item must not include icon: {item}'
        assert item['cell'] in ('PSGroupCell', 'PSStaticTextCell', 'PSSliderCell', 'PSButtonCell'), \
            f'Only standard system Settings cells allowed, got: {item["cell"]}'
        if item['cell'] == 'PSSliderCell':
            assert idx > 0, f'Slider at index 0 has no caption: {item["key"]}'
            caption = items[idx - 1]
            assert caption['cell'] == 'PSStaticTextCell' and caption.get('label'), \
                f'Slider must be immediately preceded by PSStaticTextCell title: {item["key"]}'
            assert not ({'key', 'defaults', 'get', 'set'} & set(caption.keys())), \
                f'Caption cell must not carry preference keys: {caption}'
            assert item['min'] == 0 and item['max'] == 100 and item['default'] == 50, \
                f'Slider must have min=0, max=100, default=50: {item["key"]}'
            assert item.get('showValue') is True, f'Slider must enable showValue: {item["key"]}'
            found_keys.append(item['key'])
    assert found_keys == EXPECTED_SLIDER_KEYS, f'Slider keys mismatch: {found_keys}'

    prefs_ctrl = (P / 'prefs/LNPrefsController.mm').read_text()
    assert 'valueForKey:@"_specifiers"' in prefs_ctrl and 'setValue:specifiers forKey:@"_specifiers"' in prefs_ctrl
    assert 'LNNotificationSavePrefs' in prefs_ctrl
    assert 'resetToDefaults:' in prefs_ctrl
    for key in EXPECTED_SLIDER_KEYS:
        assert f'"{key}"' in prefs_ctrl, f'Slider key missing from LNPrefsController.mm: {key}'

    # Lighting generator patches cleanly without modifying Vendor
    spec = importlib.util.spec_from_file_location('notification_lighting', P / 'tools/notification-lighting.py')
    lighting = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(lighting)
    with tempfile.TemporaryDirectory() as tmp:
        proof = lighting.build(Path(tmp) / 'out.metal')
        assert proof['gain'] == 1.3 and proof['edgeGlowMix'] == 0.8
        assert proof['dynamicSliderUniforms'] == 'flexBigBlue'
        assert proof['nativeRimSpectrumTaps'] == 5
        assert proof['topBottomBlackLineRemoved'] is True
        assert proof['opaqueBackdropOutsideSDF'] is True
        assert proof['deadItemAndHalfResSkipped'] is True
        assert proof['resolutionInvariantEdgeShade'] is True
        assert proof['adaptiveLegibilityVeil'] is False
        assert proof['bitExactInteriorFastPaths'] is True
        assert proof['patchSites'] == 15

    hooks = (P / 'src/LNNotificationHooks.mm').read_text()
    banner_host = hooks.split('static BOOL LNIsTransparentBannerHost(UIView *platter) {', 1)[1].split('\n}', 1)[0]
    for excluded in ('NCNotificationListCell', 'NCNotificationListView', 'NCNotificationListSupplementaryHostingView'):
        assert excluded in banner_host
    assert 'return shortLook && dimmable;' in banner_host
    assert hooks.count('overlay.transparentGlass = LNUsesTransparentGlass(') == 3
    assert 'return cell && shortLook && list;' in hooks
    assert 'return outerList;' in hooks
    assert 'isGrouped' not in hooks.split('static void LNRefreshStackList(UIView *list, LNStackListState *state) {', 1)[1].split('static void LNScheduleStackRefresh', 1)[0]
    glass = (P / 'src/LNGlassPlatterView.mm').read_text()
    chrome = glass.rsplit('- (void)ln_updateBannerWithBounds:', 1)[1].split('\n}', 1)[0]
    assert 'LNBannerRimImages(' in chrome and 'plusL' in chrome
    assert 'backgroundColor' not in chrome and 'UIBlurEffect' not in chrome
    assert '_backdropView.hidden = transparentGlass || _notificationStackDepth > 0;' in glass
    assert 'CGPathCreateCopyBySubtractingPath(visible, cover.CGPath, false)' in glass
    assert 'ln_setClearStackCoverPaths:' in hooks
    material = glass.split('- (void)ln_updateClearMaterialInBounds:', 1)[1].split('\n}', 1)[0]
    assert 'UIBlurEffectStyleSystemUltraThinMaterialDark' in material and 'UIBlurEffectStyleSystemUltraThinMaterialLight' in material
    assert '_clearMaterial.backgroundColor = UIColor.clearColor;' in material
    assert 'if (_clearMaterial.superview) [_clearMaterial removeFromSuperview];' in glass
    assert 'branch != cell; branch = branch.superview' in hooks
    assert hooks.index('LNApplyRearStackContent(entry, overlay, clamped);') < hooks.index('overlay.notificationStackDepth = clamped;')
    assert '_clearRim.mask = nil;' in glass
    print('CONTRACTS OK: Notification 27 0.1.8 transparent banners and masked transparent stacks')


if __name__ == '__main__':
    main()
