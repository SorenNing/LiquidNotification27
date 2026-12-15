#pragma once
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

// Returns YES only when LiquidNotificationBackboard is active and ready in backboardd.
// Fail-closed: if backboardd has not been restarted or entered safe mode, native
// notification materials remain untouched.
BOOL LNBackboardIsReady(void);
uint64_t LNBackboardReadyState(void);
void LNRegisterBackboardStateChangeCallback(dispatch_block_t _Nullable callback);

// Native iOS 17 lock-screen wallpaper legibility style:
// 0 = unknown, 1 = light content (white text on dark wallpaper), 2 = dark content (black text on light wallpaper).
NSInteger LNWallpaperLegibilityStyle(void);
BOOL LNUpdateWallpaperLegibilityFromSettings(id _Nullable legibilitySettings);
void LNRegisterLegibilityChangeCallback(dispatch_block_t _Nullable callback);
void LNApplyWallpaperContrastToView(UIView * _Nullable view, BOOL allowDarkOverride);
void LNRestoreWallpaperContrastForView(UIView * _Nullable view);

#ifdef __cplusplus
}
#endif

@interface LNGlassPlatterView : UIView
@property(nonatomic) CGFloat glassCornerRadius;
@property(nonatomic) BOOL continuousCapsule;
@property(nonatomic) BOOL transparentGlass;
@property(nonatomic) NSUInteger notificationStackDepth;
@property(nonatomic) BOOL viewportCulled;
- (void)ln_setClearStackCoverPaths:(NSArray<UIBezierPath *> *)paths;
- (void)ln_setRearStackCutoutRect:(CGRect)cutoutRect cornerRadius:(CGFloat)cornerRadius;
- (void)ln_refreshGeometry;
- (void)ln_deactivate;
@end

NS_ASSUME_NONNULL_END
