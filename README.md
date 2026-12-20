# Notification 27 0.1.13

An independent SpringBoard tweak for iOS 17+. It uses [GlassPlatter](https://github.com/ning682/GlassPlatter/tree/df6eca8f00abcdd078b1aafc431223388558f706) with native background geometry across notification cards, floating banners, the Lock Screen media player, summary and discovery platters, Live Activity platters, expanded action backgrounds, swipe/clear/collapse controls, the Lock Screen Focus pill, and the Lock Screen flashlight and camera. Unrecognized backgrounds keep their system appearance.

The fill uses partial UIKit blur and tuned adaptive translucent washes: Dark mode is lifted into clearer dark glass, Light mode is gently toned down without turning dark, and Light mode idle quick actions pair light translucent glass with dark glyphs (restoring native appearance in Dark mode or when selected). The original directional rim profiles, shade and shadow rendering are unchanged. The adapter follows native background geometry and visibility; notification content, interactions, grouping and stack transitions remain handled by iOS.

One SpringBoard dylib only; no settings bundle, Metal or backboardd component. Builds are manually authorized, for arm64 rootless and arm64e RootHide. See `Vendor/GlassPlatter` for upstream attribution and license.
