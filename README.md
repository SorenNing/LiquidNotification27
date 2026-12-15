# Notification 27 0.1.12

An independent SpringBoard tweak for iOS 17+. It uses [GlassPlatter](https://github.com/ning682/GlassPlatter/tree/df6eca8f00abcdd078b1aafc431223388558f706) with native background geometry on ordinary notification cards, floating banners, supported swipe and clear/collapse controls, and the Lock Screen flashlight and camera. Unrecognized backgrounds keep their system appearance.

The fill uses partial UIKit blur and a translucent wash instead of a forced light chrome material. Notification surfaces follow the local appearance; idle quick actions have a darker wash for white glyphs, and selected actions have a lighter wash. The original directional rim profiles, shade and shadow rendering are unchanged. The adapter follows the native background's geometry and visibility. Notification content, interactions, grouping and stack transitions are left to iOS. Live Activities are not modified.

One SpringBoard dylib only; no settings bundle, Metal or backboardd component. Builds are manually authorized, for arm64 rootless and arm64e RootHide. See `Vendor/GlassPlatter` for upstream attribution and license.
