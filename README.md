# Notification 27 (`LiquidNotification27`) 0.1.1

Full replacement of iOS 17 SpringBoard notification, banner, Live Activity, Focus summary, and lock-screen action glass with the **Folder 27 (`LiquidFolder 0.1.14`)** real Metal `backboardd` liquid glass pipeline (`Theseus Clear` + dynamic edge contour/glow/refraction/blur/shadow controls).

## Architecture
- **Frontend (`LiquidNotification.dylib`, `com.apple.springboard`)**:
  - Zero-allocation `C strcmp` hierarchy matching ported from `NotificationPlatterGlass 0.2.5`: notification list cards, top banners (`NCDimmableView → NCNotificationShortLookView → PLPlatterView`), Live Activities / media cards, Focus notification summaries, swipe/clear/toggle notification buttons, and lock-screen flashlight/camera orbs (`CSQuickActionsButton`).
  - Pure `LNBackdropView` (`CABackdropLayer`) per card/button with isolated `groupName` / `groupNamespace`, `ignoresScreenClip = NO`, bounded 512-slot recycling (150ms deferred release), live Darwin preference updates, and fail-closed native restoration whenever `LiquidNotificationBackboard` is not active.
- **Backend (`LiquidNotificationBackboard.dylib`, `com.apple.backboardd`)**:
  - Independent `com.ning.liquidnotification.theseus.*` filter routing, lock-free route table, and chained `MSHookFunction` forwarding for zero-conflict coexistence with `Folder 27` (`LiquidFolder`) and `dock27` (`GlassSwitchDock`).
  - Inherits all `LiquidFolder 0.1.14` fixes: self-calibrating `CA::OGL::Surface` active sub-rect alignment, zero `MTLLoadActionClear` (no 1px black border flashes), half-resolution Gaussian blur (zero-blur fast path when slider = 0) + full-resolution refraction, and full-screen framebuffer rejection guards.
- **Native System Settings (`LiquidNotificationPrefs.bundle`)**:
  - Pure iOS `PSListController` (`PSGroupCell` / `PSStaticTextCell` / `PSSliderCell` / `PSButtonCell`), zero custom UI, zero icons.
  - Exposes all **17** optical parameters as `0–100` sliders (default centered at `50`, each with its own Chinese caption above the slider), synced live across Preferences, SpringBoard, and `backboardd` via `/var/mobile/Library/Accessibility/ln-prefs.bin` + Darwin notification.

## Installation Note
Includes a `backboardd` render component; after first install or backend update, perform a manual **Userspace Reboot**. Declares `Conflicts: com.ning.notificationplatterglass` to prevent double takeover.
