# Notification 27 (`LiquidNotification27`) 0.1.3

Full replacement of iOS 17 SpringBoard notification, banner, Live Activity, Focus summary, and lock-screen action glass with the **Folder 27 (`LiquidFolder 0.1.15`)** real Metal `backboardd` liquid glass pipeline (`Theseus Clear` + dynamic edge contour/glow/refraction/blur/shadow controls), tuned for crisp text legibility, clean stacked cards, and minimal GPU/CPU load.

## 0.1.3 Stack Cleanliness & Text Legibility Fixes
- **Stacked Rear-Card Isolation (`LNStackGeometry.h`, `LNNotificationHooks.mm`, `LNGlassPlatterView.mm`)**: Detects `NCNotificationListView` collapsed stacks (depth 1 & 2, including scaled rear cards), disables `CABackdropLayer` / Metal refraction & heavy shadow on rear stacked cards (replacing with a clean lightweight frosted edge layer), and fades rear stacked card foreground content (`alpha = 0`, restored automatically on expand/teardown) so zero ghost text or nested refraction boxes bleed through the front glass.
- **Luminance-Adaptive Interior Legibility Veil (`tools/notification-lighting.py`)**: Keeps the outer `0..2pt` liquid-glass refraction rim crystal clear while smoothly applying a live backdrop-luminance-driven frosted veil across the text interior (frosted white floor for Light Mode black text over dark sky/hair/trees; smoked dark floor for Dark Mode white text over bright clouds), zero extra texture fetches.
- **Text-Safe Max Refraction Width (`src/LNNotificationPrefs.h`)**: Caps max `edgeWidth` at `18pt` (default `50` remains `10pt`) so high refraction settings never warp the central text zone.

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
