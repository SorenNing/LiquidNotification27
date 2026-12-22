from pathlib import Path
import json, plistlib

p = Path(__file__).resolve().parents[1]
assert set(x.name for x in (p / 'src').iterdir()) == {
    'LNNotification.mm', 'LNNotificationIPC.h', 'LNNotificationSlots.h', 'Filter.plist'
}
assert set(x.name for x in (p / 'backboard').iterdir()) == {
    'Filter.plist', 'GFBackboardRender.h', 'GFBackboardRender.mm',
    'GFBackboardResolver.h', 'GFBackboardResolver.mm', 'GFBackboardRouteTable.h',
    'GFExactCache.h', 'GFTheseusClearRenderer.h', 'GFTheseusClearRenderer.mm',
    'LN.metal', 'LNBackboardRegister.mm',
}
assert plistlib.loads((p / 'src/Filter.plist').read_bytes()) == {'Filter': {'Bundles': ['com.apple.springboard']}}
assert plistlib.loads((p / 'backboard/Filter.plist').read_bytes()) == {'Filter': {'Bundles': ['com.apple.backboardd']}}

control = dict(line.split(': ', 1) for line in (p / 'control').read_text().splitlines() if line)
assert control['Version'] == json.loads((p / 'packaging/config.json').read_text())['version'] == '0.1.27'
assert control['Author'] == 'Ning' and control['Maintainer'] == 'Ning'
assert control['Depends'] == 'mobilesubstrate, firmware (>= 17.0)'

sb = (p / 'src/LNNotification.mm').read_text()
ipc = (p / 'src/LNNotificationIPC.h').read_text()
bb_reg = (p / 'backboard/LNBackboardRegister.mm').read_text()
bb_rnd = (p / 'backboard/GFTheseusClearRenderer.mm').read_text()
metal = (p / 'backboard/LN.metal').read_text()

for blob in (sb, ipc, bb_reg, bb_rnd, metal):
    assert 'com.ning.glassfolder' not in blob
    assert 'SBFolder' not in blob
    assert 'SBHLibrary' not in blob

for marker in (
    'PLPlatterView', 'NCNotificationSummaryPlatterView', 'PLPlatterActionButton',
    'NCToggleControl', 'NCClickInteractionPresentedControl', 'CSQuickActionsButton',
    'NCNotificationListSupplementaryHostingView', 'NCNotificationListView',
    'NCNotificationListCell', 'configureStackDimmingForTransform:', 'prepareForReuse',
    'NCNotificationListStackBackgroundDimmingView', 'NCNotificationListStackDimmingOverlayView',
    'disablesOccludedBackdropBlurs', 'I27LDNotifReconcileDimming', 'I27LDNotifIsSubdued',
):
    assert marker in sb, f'Missing SpringBoard marker: {marker}'

assert 'I27LDNotifSyncSubduedContent' not in sb
assert 'gActiveRenderSlot >= 160U' in bb_rnd
assert 'if (styleMode == 1U)' in bb_rnd and 'else if (styleMode == 2U)' in bb_rnd
assert 'kQTexW = 640;' in bb_rnd and 'isBannerBlur' in bb_rnd and 'blurRounds = isBannerBlur ? 2 : 1;' in bb_rnd
assert 'blurStepScale > 0.01f' in bb_rnd and 'blurStepScale = 0.25f;' in bb_rnd and 'styleMode == 3U' in bb_rnd
assert 'glassRim.w = -0.32f;' in bb_rnd and 'glassRim.w = -0.30f;' in bb_rnd and 'glassRim.w = -0.26f;' in bb_rnd and 'chainWarp.z = 0.0f;' in bb_rnd and '0.048f' in bb_rnd and '0.045f' in bb_rnd and '0.52f' in bb_rnd
assert 'GLASS_LINE_HEIGHT_PT = 0.85;' in metal and 'sideBand' in metal and 'tailMask' not in metal and 'if (coverage < 1.0 && !GF_FAST_CLEAR)' in metal
assert 'I27LDIsNotifBannerView' in sb and 'NCNotificationViewControllerView' in sb and 'NCNotificationListCellActionButton' in sb
assert 'CSQuickActionsView' in sb and '_buttonDiameter' in sb and 'I27LDQuickActionsDiameter' in sb
assert 'I27LDNotifApplyCircularCurve' in sb and 'I27LDNotifIsGroupedRearCard' in sb and 'I27LDNotifSyncGroupedContent' not in sb
assert 'I27LDNotifIsCollapsingRearCard' in sb and 'I27LDNotifSyncCollapsingContent' in sb and 'isPerformingGroupingAnimation' in sb
assert 'I27LDNotifSyncOcclusionMask' in sb and 'kCAFillRuleEvenOdd' in sb and 'I27LDOcclusionMaskKey' in sb and 'I27LDOcclusionGeomKey' in sb
assert 'I27LDNotifSyncLegibility' in sb and 'I27LDNotifApplyTextShadow' in sb and 'UIUserInterfaceStyleDark' in sb and 'label.shadowOffset' in sb
assert 'glassQuarterDown4x4' in metal and 'glassQuarterBlurH' in metal and 'glassQuarterBlurV' in metal
assert 'LN_MAX_SLOTS' in bb_reg and 'LN_GUARD_PATH' in bb_reg
print('Notification 27 0.1.27 Metal pipeline contracts OK')
