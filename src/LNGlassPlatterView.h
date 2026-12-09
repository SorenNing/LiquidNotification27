#pragma once
#import <UIKit/UIKit.h>

#ifdef __cplusplus
extern "C" {
#endif

// Returns YES only when LiquidNotificationBackboard is active and ready in backboardd.
// Fail-closed: if backboardd has not been restarted or entered safe mode, native
// notification materials remain untouched.
BOOL LNBackboardIsReady(void);
uint64_t LNBackboardReadyState(void);
void LNRegisterBackboardStateChangeCallback(dispatch_block_t callback);

#ifdef __cplusplus
}
#endif

@interface LNGlassPlatterView : UIView
@property(nonatomic) CGFloat glassCornerRadius;
@property(nonatomic) BOOL continuousCapsule;
@property(nonatomic) NSUInteger notificationStackDepth;
- (void)ln_refreshGeometry;
- (void)ln_deactivate;
@end
