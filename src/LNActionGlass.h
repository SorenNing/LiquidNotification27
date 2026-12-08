#pragma once
#import <UIKit/UIKit.h>

#ifdef __cplusplus
extern "C" {
#endif

void LNInstallActionGlassHooks(void);
void LNRestoreAllActionGlass(void);
void LNRefreshActionView(UIView *control);

#ifdef __cplusplus
}
#endif
