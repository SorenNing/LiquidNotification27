# Notification 27 0.1.24

An independent SpringBoard + `backboardd` Metal Clear Liquid Glass tweak for iOS 17+, migrated from the `iOS27features` 1.0.9 (`94d3db7`) notification pipeline.

## Architecture

- **SpringBoard (`LiquidNotification.dylib`)**: Hooks `PLPlatterView`, `NCNotificationSummaryPlatterView`, `PLPlatterActionButton`, `NCToggleControl`, `NCClickInteractionPresentedControl`, `CSQuickActionsButton`, `NCNotificationListView`, `NCNotificationListCell`, and stack dimming views. Packs per-slot geometry and `bit 55` subdued state over lock-free Darwin notifications (`com.ning.liquidnotification.*`), enables `disablesOccludedBackdropBlurs`, and reconciles native stack dimming overlays without modifying content or animations.
- **backboardd (`LiquidNotificationBackboard.dylib`)**: Embeds the 3-pass isotropic 1/4-resolution Gaussian blur and `kFolderFastClear` Metal shader (`LN.metal`), delivering iOS 27.2.1 Clear Liquid Glass optics for front/subdued notification cards (`styleMode = 1`) and Lock Screen quick action orbs (`styleMode = 2`).
- **Isolation**: Uses an independent `com.ning.liquidnotification.*` IPC, filter atom, and crash-loop guard namespace.

Builds are manually authorized via `workflow_dispatch` for `arm64` rootless and `arm64e` RootHide.
