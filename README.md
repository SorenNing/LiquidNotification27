# Notification 27 (`LiquidNotification27`) 0.1.8

Full replacement of iOS 17 SpringBoard notification, banner, Live Activity, Focus summary, and lock-screen action glass with the **Folder 27 (`LiquidFolder 0.1.15`)** real Metal `backboardd` liquid glass pipeline (`Theseus Clear` + dynamic edge contour/glow/refraction/blur/shadow controls), tuned for crystal-clear glass, native dark-wallpaper text contrast, zero-false-positive grouped stacks, and ultra-low GPU/CPU/power overhead.

## 0.1.8 Restore GlassPlatter Material and Isolate Folded Rear Cards

Floating banners and ordinary front/expanded cards use system ultra-thin live blur under the GlassPlatter rim, without a custom fill. Rear cards do not attach a blur view or draw a shadow; they keep only their clipped exposed rim. Rear foreground isolation covers the hierarchy up to the list cell and restores saved alpha on expansion or removal. Live Activities and action controls are unchanged.

## 0.1.7 Transparent GlassPlatter for Notification List Cards

The floating-banner material also applies to ordinary Lock Screen and Notification Center short looks. Folded rear cards hide their content and draw only the parts of their transparent rim outside the front card. Stack recognition uses visible geometry and drawing order rather than relying on the list reporting a grouped state. Expanded cards recover their content and unmasked rim. Live Activities, action buttons and summary surfaces are unchanged.

## 0.1.6 Transparent GlassPlatter for Floating Banners

Floating short-look banners use the GlassPlatter light/dark rim profiles and a subtle shadow, with a clear center: no tint, blur, or Metal refraction on that surface. Native text, gestures and transitions stay in place. Lock-screen/Notification Center cards, folded-stack masking, Live Activities and action buttons keep the 0.1.5 renderer. Shared optical settings continue to apply to those surfaces, not to the fixed GlassPlatter banner chrome. The existing backend-readiness fallback remains in effect for the plugin.

## 0.1.5 Front-Card Stack Blackout Fix & Rear-Card EvenOdd Cutout Mask
- **Fixed Front-Card Blackout in Collapsed Stacks (`src/LNNotificationHooks.mm`)**: Removed blind trust in `LNNativeStackDepthKey` (`_layoutGroupedViewForGroupingLayout:atIndex:`) and sticky `LNDimmingStackDepthKey` (`configureStackDimmingForTransform:`), which could misclassify the frontmost card of a grouped stack as a rear card (`depth >= 1`) and blank its glass & text. Native iOS 17.2 grouped/dimming hooks now act solely as zero-overhead event triggers for `LNRefreshStackList`, which strictly requires another visible sibling drawn above (`LNStackCellDrawsAbove`) and geometrically covering (`LNStackCoversRear`) a card before marking it rear—mathematically guaranteeing the frontmost card always stays `depth == 0`.
- **Rear-Card `EvenOdd` Front-Area Cutout (`src/LNGlassPlatterView.h/.mm`, `src/LNNotificationHooks.mm`)**: Masks out the portion of rear stacked cards covered by the front card using a `CAShapeLayer` (`kCAFillRuleEvenOdd`, inset `0.5pt`), keeping the wallpaper behind the crystal-clear front card 100% pure with zero dark inner box bleed while preserving clean bottom stack edges.
- **Viewport Cull Revival Guard (`src/LNNotificationHooks.mm`)**: Adds `LNReviveOverlayIfVisible` in `LNUpdateMaterial` so cards pushed back on-screen without a scroll-offset delta wake immediately.

## 0.1.4 Crystal-Clear Glass, Native Contrast & Zero-Visual-Change Performance Overhaul
- **Removed Milky Interior Veil (`tools/notification-lighting.py`)**: Completely removed `lnApplyAdaptiveLegibilityVeil` to restore 100% transparent liquid glass without plastic white haze or gray inner transition rings.
- **Native iOS 17.2 Wallpaper-Legibility Text Contrast (`LNGlassPlatterView.mm`, `LNNotificationHooks.mm`, `LNActionGlass.mm`)**: Hooks `NCNotificationGroupList`, `NCNotificationListCoalescingControlsView`, `NCNotificationListSectionHeaderView`, and `NCNotificationStructuredListViewController` legibility updates (`_UILegibilitySettings.primaryColor` / `style`). On dark lock-screen wallpapers where iOS renders the clock and section headers white, automatically switches lock-screen notification cards and `折叠`/`×` buttons to `UIUserInterfaceStyleDark` (crisp white text on crystal-clear dark-tinted liquid glass) while leaving floating foreground banners and Live Activities untouched and cleanly restoring original styles on detach/disable.
- **Native iOS 17.2 Stack Hooks (`LNNotificationHooks.mm`)**: Hooks `NCNotificationListView -_layoutGroupedViewForGroupingLayout:atIndex:isExistingView:leadingViewHeight:`, `-setGrouped:`, and `NCNotificationShortLookView -configureStackDimmingForTransform:` to track grouped stack depth directly without per-frame O(N²) `convertRect` scans on scroll.
- **Zero-Visual-Change Thermal, Power & 120Hz Smoothness Optimizations**:
  - **5 Bit-Exact GPU Fragment Fast-Paths (`tools/notification-lighting.py`)**: Skips dead `chainNormal` in `nativeGlass`, skips dead full-res `sourceTexture` `back` fetch on interior pixels (`rimD <= -2.0`), skips zero-weight ring/drop shadow SDF+CDF, skips 4× `glassLight` outside `[−0.5fw, 8pt+0.5fw]`, and skips `lnNotifPlatterShadeAlpha` rim/soft math outside exact support.
  - **Backboardd Zero-Lock Prefs + Single-Pass Surface Mapping (`LNBackboardRender.mm`, `LNTheseusClearRenderer.h/.mm`)**: Replaces per-card per-frame `os_unfair_lock` + `notify_check` in `ReadCurrentPrefs()` with `notify_register_dispatch` + thread-local atomic generation cache; adds `LNTheseusRenderMappedWithPrefs` to eliminate duplicate surface mapping & ObjC queries per card per frame.
  - **SpringBoard Backdrop Pause & Offscreen Viewport Culling (`LNNotificationHooks.mm`, `LNGlassPlatterView.mm`, `LNActionGlass.mm`)**: Pauses hidden native `MTMaterialView` `CABackdropLayer`s behind every card (restored on detach), deactivates offscreen notification list cards (`>120pt` outside `window.bounds`, woken before scroll-in), caches rear-stack layer appearance, and skips redundant `[CATransaction begin/commit]` in `LNUpdateActionGlassFast`.

## 0.1.2 Performance & Thermal Architecture
- **2-Pass 32-bit `BGRA8Unorm` Blur + Direct Sub-Rect UV Clamping**: Replaces the 4-pass 64-bit `BGRA10_XR` blur chain and per-card `EncodeCropPass` with a single 2-pass (1V + 1H) `BGRA8Unorm` low-res blur using half-texel UV clamping.
- **64px-Bucketed Cross-Card Scratch Reuse**: All ~20 notification cards in a single QuartzCore `MTLCommandBuffer` share two tiny `BGRA8Unorm` scratch textures with zero VRAM reallocations during scroll/expand animations.
- **Zero-Wasted-Work Composite Shader**: Disables redundant final-pass blending (`blendingEnabled = NO`), inherits `LiquidFolder 0.1.15` opaque live-backdrop SDF corners, skips dead `itemTexture` (9×) and `glassHalfResBackdrop` (25×) work in `nativeGlass`, uses single-fetch interior sampling, 5-tap rim dispersion, and resolution-invariant edge shading.
- **Low-Bandwidth Frontend & Zero Filter Churn**: Sets `CABackdropLayer` to `scale = 0.5` + `reducesCaptureBitDepth = @YES` (keeping native `@3x` hardware continuous corners and text crisp), stops flipping `CAFilter` variant on geometry resize, and adds a zero-allocation steady-state early return in `ln_refreshGeometry`.
- **World-Coordinate `boundsOffset` Calibration (`LiquidFolder 0.1.15`)**: Locks onto QuartzCore's `+0x30` `CA::OGL::Surface` active sub-rect on frame 1, eliminating per-frame 31-slot probing.

## Architecture
- **Frontend (`LiquidNotification.dylib`, `com.apple.springboard`)**:
  - Zero-allocation `C strcmp` hierarchy matching ported from `NotificationPlatterGlass 0.2.5`: notification list cards, top banners (`NCDimmableView → NCNotificationShortLookView → PLPlatterView`), Live Activities / media cards, Focus notification summaries, swipe/clear/toggle notification buttons, and lock-screen flashlight/camera orbs (`CSQuickActionsButton`).
  - Pure `LNBackdropView` (`CABackdropLayer`) per card/button with isolated `groupName` / `groupNamespace`, `scale = 0.5`, `reducesCaptureBitDepth = YES`, `ignoresScreenClip = NO`, bounded 512-slot recycling (150ms deferred release), live Darwin preference updates, and fail-closed native restoration whenever `LiquidNotificationBackboard` is not active.
- **Backend (`LiquidNotificationBackboard.dylib`, `com.apple.backboardd`)**:
  - Independent `com.ning.liquidnotification.theseus.*` filter routing, lock-free route table, and chained `MSHookFunction` forwarding for zero-conflict coexistence with `Folder 27` (`LiquidFolder`) and `dock27` (`GlassSwitchDock`).
  - Inherits all `LiquidFolder 0.1.15` fixes: world-origin `CA::OGL::Surface` active sub-rect calibration, zero `MTLLoadActionClear`, `blendingEnabled = NO` + opaque SDF corners, and full-screen framebuffer rejection guards.
- **Native System Settings (`LiquidNotificationPrefs.bundle`)**:
  - Pure iOS `PSListController` (`PSGroupCell` / `PSStaticTextCell` / `PSSliderCell` / `PSButtonCell`), zero custom UI, zero icons.
  - Exposes all **17** optical parameters as `0–100` sliders (default centered at `50`, each with its own Chinese caption above the slider), synced live across Preferences, SpringBoard, and `backboardd` via `/var/mobile/Library/Accessibility/ln-prefs.bin` + Darwin notification.

## Installation Note
Includes a `backboardd` render component; after first install or backend update, perform a manual **Userspace Reboot**. Declares `Conflicts: com.ning.notificationplatterglass` to prevent double takeover.
