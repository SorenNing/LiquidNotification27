# Notification 27 0.1.9

An independent SpringBoard tweak for iOS 17+. It replaces the background of ordinary notification cards and floating banners with the original [GlassPlatter](https://github.com/ning682/GlassPlatter/tree/df6eca8f00abcdd078b1aafc431223388558f706) Swift view, imported byte for byte. The original light `systemChromeMaterialLight` blur, rim and shadow are unchanged. The adapter follows the native background's geometry and visibility. Notification content, interactions, grouping and stack transitions are left to iOS. Live Activities and action controls are not modified.

One SpringBoard dylib only; no settings bundle, Metal or backboardd component. Builds are manually authorized, for arm64 rootless and arm64e RootHide. See `Vendor/GlassPlatter` for upstream attribution and license.
