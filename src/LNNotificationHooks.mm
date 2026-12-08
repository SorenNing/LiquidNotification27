#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <dispatch/dispatch.h>
#include <math.h>
#include <string.h>
#import "LNGlassPlatterView.h"
#import "LNActionGlass.h"

// Scoped SpringBoard notification/banner/summary/live-activity glass host backed by
// LiquidNotificationBackboard (Folder 27 0.1.14 Theseus Clear Metal pipeline).

static const void *LNOverlayKey = &LNOverlayKey;
static const void *LNInstallingKey = &LNInstallingKey;
static const void *LNMaterialCacheKey = &LNMaterialCacheKey;
static const void *LNMaterialScanTimeKey = &LNMaterialScanTimeKey;
static const void *LNMaterialValidatedKey = &LNMaterialValidatedKey;
static const void *LNPlatterScanPendingKey = &LNPlatterScanPendingKey;
static const void *LNPlatterScanScheduleTimeKey = &LNPlatterScanScheduleTimeKey;
static const void *LNHostingScanTimeKey = &LNHostingScanTimeKey;
static const void *LNOriginalHiddenKey = &LNOriginalHiddenKey;
static const CFTimeInterval LNMaterialRescanInterval = 1.50;
static const CFTimeInterval LNPlatterScanScheduleInterval = 1.00;

static IMP LNOrigPlatterLayout = NULL;
static IMP LNOrigPlatterDidMove = NULL;
static IMP LNOrigSummaryLayout = NULL;
static IMP LNOrigSummaryDidMove = NULL;
static IMP LNOrigMaterialLayout = NULL;
static IMP LNOrigHostingLayout = NULL;

static NSHashTable<UIView *> *LNOwnedMaterials = nil;
static NSHashTable<LNGlassPlatterView *> *LNOwnedOverlays = nil;
static NSUInteger LNScanGeneration = 0;

// Forward declarations for all static helpers
static UIView *LNAncestorWithClass(UIView *view, NSString *name);
static BOOL LNHasClassInAncestors(UIView *view, NSString *name);
static void LNFindLiveActivityContent(UIView *root, BOOL *hasCustomContent, BOOL *hasActivityContent);
static BOOL LNContainsLiveActivityContent(UIView *platter);
static BOOL LNIsPotentialLiveActivityPlatter(UIView *platter);
static BOOL LNIsSummaryPlatter(UIView *platter);
static UIView *LNMaterialPlatterHost(UIView *material);
static BOOL LNIsTargetPlatter(UIView *platter);
static BOOL LNIsTargetMaterial(UIView *view);
static void LNRestoreMaterial(UIView *material);
static void LNUpdateMaterial(UIView *material);
static void LNCollectMaterials(UIView *root, NSHashTable<UIView *> *materials);
static void LNVisitMaterials(UIView *root, BOOL forceScan);
static void LNSchedulePlatterScans(UIView *platter);
static void LNRestorePlatterCache(UIView *platter);
static void LNPlatterLayout(id self, SEL cmd);
static void LNPlatterDidMove(id self, SEL cmd);
static void LNSummaryLayout(id self, SEL cmd);
static void LNSummaryDidMove(id self, SEL cmd);
static void LNScanHostingTree(UIView *root);
static void LNHostingLayout(id self, SEL cmd);
static void LNMaterialLayout(id self, SEL cmd);
static BOOL LNInstallMethod(Class cls, SEL selector, IMP replacement, IMP *original);
static void LNRestoreAllMaterials(void);
static void LNScanVisibleWindows(NSUInteger generation);
static void LNScheduleVisibleScans(void);
static void LNInstallAvailableHooks(unsigned retries);
static void LNOnBackboardStateChanged(void);

static UIView *LNAncestorWithClass(UIView *view, NSString *name) {
    const char *target = name.UTF8String;
    if (!target) return nil;
    for (UIView *node = view.superview; node != nil; node = node.superview) {
        const char *cls = class_getName([node class]);
        if (cls && strcmp(cls, target) == 0) return node;
    }
    return nil;
}

static BOOL LNHasClassInAncestors(UIView *view, NSString *name) {
    return LNAncestorWithClass(view, name) != nil;
}

static void LNFindLiveActivityContent(UIView *root, BOOL *hasCustomContent, BOOL *hasActivityContent) {
    if (root == nil || (*hasCustomContent && *hasActivityContent)) return;
    const char *cls = class_getName([root class]);
    if (cls) {
        if (strcmp(cls, "PLPlatterCustomContentView") == 0) *hasCustomContent = YES;
        else if (strcmp(cls, "CSActivityItemContentView") == 0) *hasActivityContent = YES;
    }
    if (*hasCustomContent && *hasActivityContent) return;
    for (UIView *child in root.subviews) {
        LNFindLiveActivityContent(child, hasCustomContent, hasActivityContent);
        if (*hasCustomContent && *hasActivityContent) return;
    }
}

static BOOL LNContainsLiveActivityContent(UIView *platter) {
    BOOL hasCustomContent = NO, hasActivityContent = NO;
    LNFindLiveActivityContent(platter, &hasCustomContent, &hasActivityContent);
    return hasCustomContent && hasActivityContent;
}

static BOOL LNIsPotentialLiveActivityPlatter(UIView *platter) {
    BOOL hasCell = NO, hasHosting = NO;
    for (UIView *node = platter.superview; node != nil; node = node.superview) {
        const char *cls = class_getName([node class]);
        if (!cls) continue;
        if (strcmp(cls, "NCNotificationListCell") == 0) hasCell = YES;
        else if (strcmp(cls, "NCNotificationListSupplementaryHostingView") == 0) hasHosting = YES;
        if (hasCell && hasHosting) return YES;
    }
    return NO;
}

static BOOL LNIsSummaryPlatter(UIView *platter) {
    const char *selfCls = platter ? class_getName([platter class]) : NULL;
    if (!selfCls || strcmp(selfCls, "NCNotificationSummaryPlatterView") != 0) return NO;
    BOOL hasContaining = NO, hasList = NO;
    for (UIView *node = platter.superview; node != nil; node = node.superview) {
        const char *cls = class_getName([node class]);
        if (!cls) continue;
        if (strcmp(cls, "NCNotificationSummaryPlatterContainingView") == 0) hasContaining = YES;
        else if (strcmp(cls, "NCNotificationListView") == 0) hasList = YES;
        if (hasContaining && hasList) return YES;
    }
    return NO;
}

static UIView *LNMaterialPlatterHost(UIView *material) {
    for (UIView *node = material.superview; node; node = node.superview) {
        const char *cls = class_getName([node class]);
        if (!cls) continue;
        if (strcmp(cls, "NCNotificationSummaryPlatterView") == 0 ||
            strcmp(cls, "PLPlatterView") == 0) return node;
    }
    return nil;
}

static BOOL LNIsTargetPlatter(UIView *platter) {
    const char *selfCls = platter ? class_getName([platter class]) : NULL;
    if (selfCls && strcmp(selfCls, "NCNotificationSummaryPlatterView") == 0)
        return LNIsSummaryPlatter(platter);
    BOOL hasCell = NO, hasShortLook = NO, hasHosting = NO, hasDimmable = NO;
    for (UIView *node = platter.superview; node != nil; node = node.superview) {
        const char *cls = class_getName([node class]);
        if (!cls) continue;
        if (strcmp(cls, "NCNotificationListCell") == 0) hasCell = YES;
        else if (strcmp(cls, "NCNotificationShortLookView") == 0) hasShortLook = YES;
        else if (strcmp(cls, "NCNotificationListSupplementaryHostingView") == 0) hasHosting = YES;
        else if (strcmp(cls, "NCDimmableView") == 0) hasDimmable = YES;
    }
    if (hasCell && hasShortLook) return YES;
    if (hasCell && hasHosting && LNContainsLiveActivityContent(platter)) return YES;
    return !hasCell && !hasHosting && hasDimmable && hasShortLook;
}

static BOOL LNIsTargetMaterial(UIView *view) {
    const char *viewCls = view ? class_getName([view class]) : NULL;
    if (!viewCls || strcmp(viewCls, "MTMaterialView") != 0) return NO;
    UIView *platter = LNMaterialPlatterHost(view);
    if (!platter) return NO;
    const char *platterCls = class_getName([platter class]);
    if (platterCls && strcmp(platterCls, "NCNotificationSummaryPlatterView") == 0)
        return platter.window && view.superview == platter && LNIsSummaryPlatter(platter);
    BOOL hasCell = NO, hasShortLook = NO, hasHosting = NO, hasDimmable = NO;
    for (UIView *node = platter.superview; node != nil; node = node.superview) {
        const char *cls = class_getName([node class]);
        if (!cls) continue;
        if (strcmp(cls, "NCNotificationListCell") == 0) hasCell = YES;
        else if (strcmp(cls, "NCNotificationShortLookView") == 0) hasShortLook = YES;
        else if (strcmp(cls, "NCNotificationListSupplementaryHostingView") == 0) hasHosting = YES;
        else if (strcmp(cls, "NCDimmableView") == 0) hasDimmable = YES;
    }
    BOOL shortLook = hasCell && hasShortLook;
    BOOL banner = !hasCell && !hasHosting && hasDimmable && hasShortLook;
    BOOL liveActivity = hasCell && hasHosting && view.superview == platter && LNContainsLiveActivityContent(platter);
    if (!liveActivity && !banner && !shortLook) return NO;
    if ((liveActivity || banner) && view.superview != platter) return NO;
    NSString *description = nil;
    @try { description = [view.layer description]; }
    @catch (__unused NSException *exception) { return NO; }
    if (![description containsString:@"MTMaterialLayer"]) return NO;
    if (liveActivity || banner) return YES;
    return [description containsString:@"NCNotification"] &&
           [description containsString:@"platters"];
}

static void LNRestoreMaterial(UIView *material) {
    LNGlassPlatterView *overlay = objc_getAssociatedObject(material, LNOverlayKey);
    NSNumber *originalHidden = objc_getAssociatedObject(material, LNOriginalHiddenKey);
    if (overlay) {
        [overlay ln_deactivate];
        [overlay removeFromSuperview];
        [LNOwnedOverlays removeObject:overlay];
    }
    if (originalHidden && material.hidden) material.hidden = originalHidden.boolValue;
    [LNOwnedMaterials removeObject:material];
    objc_setAssociatedObject(material, LNOverlayKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(material, LNOriginalHiddenKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(material, LNInstallingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(material, LNMaterialValidatedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void LNUpdateMaterial(UIView *material) {
    if (!NSThread.isMainThread) return;
    if (!LNBackboardIsReady()) { LNRestoreMaterial(material); return; }
    if (CGRectIsEmpty(material.bounds)) { LNRestoreMaterial(material); return; }
    UIView *parent = material.superview;
    if (parent == nil) { LNRestoreMaterial(material); return; }
    LNGlassPlatterView *overlay = objc_getAssociatedObject(material, LNOverlayKey);
    if (overlay && overlay.superview == parent && material.hidden &&
        [objc_getAssociatedObject(material, LNMaterialValidatedKey) boolValue]) {
        UIView *host = LNMaterialPlatterHost(material);
        const char *hostCls = host ? class_getName([host class]) : NULL;
        BOOL confirmedFastHost = NO;
        if (hostCls && strcmp(hostCls, "NCNotificationSummaryPlatterView") == 0) {
            confirmedFastHost = host.window != nil && material.superview == host && LNIsSummaryPlatter(host);
        } else if (hostCls && strcmp(hostCls, "PLPlatterView") == 0) {
            BOOL hasCell = NO, hasShortLook = NO, hasHosting = NO, hasDimmable = NO;
            for (UIView *node = host.superview; node != nil; node = node.superview) {
                const char *cls = class_getName([node class]);
                if (!cls) continue;
                if (strcmp(cls, "NCNotificationListCell") == 0) hasCell = YES;
                else if (strcmp(cls, "NCNotificationShortLookView") == 0) hasShortLook = YES;
                else if (strcmp(cls, "NCNotificationListSupplementaryHostingView") == 0) hasHosting = YES;
                else if (strcmp(cls, "NCDimmableView") == 0) hasDimmable = YES;
            }
            if (hasCell && hasShortLook) confirmedFastHost = YES;
            else if (!hasCell && !hasHosting && hasDimmable && hasShortLook && material.superview == host) confirmedFastHost = YES;
            else if (hasCell && hasHosting && material.superview == host && LNContainsLiveActivityContent(host)) confirmedFastHost = YES;
        }
        if (confirmedFastHost) {
            NSArray<UIView *> *siblings = parent.subviews;
            NSUInteger materialIndex = [siblings indexOfObjectIdenticalTo:material];
            NSUInteger overlayIndex = [siblings indexOfObjectIdenticalTo:overlay];
            if (materialIndex != NSNotFound && overlayIndex != NSNotFound && overlayIndex == materialIndex + 1) {
                CGRect frame = (host == parent) ? host.bounds : [host convertRect:host.bounds toView:parent];
                CGFloat radius = host.layer.cornerRadius;
                if (radius <= 0) radius = material.layer.cornerRadius;
                if (radius <= 0) radius = MIN(frame.size.width, frame.size.height) * 0.24;
                if (!CGRectEqualToRect(overlay.frame, frame)) overlay.frame = frame;
                if (fabs(overlay.glassCornerRadius - radius) > 0.01) overlay.glassCornerRadius = radius;
                [overlay ln_refreshGeometry];
                return;
            }
        }
    }
    if (!LNIsTargetMaterial(material)) {
        LNRestoreMaterial(material);
        return;
    }
    if (overlay && overlay.superview != parent) {
        [overlay ln_deactivate];
        [overlay removeFromSuperview];
        [LNOwnedOverlays removeObject:overlay];
        objc_setAssociatedObject(material, LNOverlayKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        overlay = nil;
    }
    if ([objc_getAssociatedObject(material, LNInstallingKey) boolValue]) return;
    UIView *platterHost = LNMaterialPlatterHost(material);
    CGRect overlayFrame = platterHost
        ? ((platterHost == parent) ? platterHost.bounds : [platterHost convertRect:platterHost.bounds toView:parent])
        : [material convertRect:material.bounds toView:parent];
    CGFloat radius = platterHost.layer.cornerRadius;
    if (radius <= 0) radius = material.layer.cornerRadius;
    if (radius <= 0) radius = MIN(overlayFrame.size.width, overlayFrame.size.height) * 0.24;
    NSUInteger materialIndex = [parent.subviews indexOfObjectIdenticalTo:material];
    if (materialIndex == NSNotFound) materialIndex = 0;
    NSUInteger overlayIndex = MIN(materialIndex + 1, parent.subviews.count);
    NSUInteger currentOverlayIndex = overlay ? [parent.subviews indexOfObjectIdenticalTo:overlay] : NSNotFound;
    if (overlay != nil && overlay.superview == parent && material.hidden &&
        currentOverlayIndex == overlayIndex && CGRectEqualToRect(overlay.frame, overlayFrame) &&
        fabs(overlay.glassCornerRadius - radius) < 0.01) {
        [overlay ln_refreshGeometry];
        return;
    }
    objc_setAssociatedObject(material, LNInstallingKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (overlay == nil) {
        if (!LNOwnedMaterials) LNOwnedMaterials = [NSHashTable weakObjectsHashTable];
        if (!LNOwnedOverlays) LNOwnedOverlays = [NSHashTable weakObjectsHashTable];
        if (!objc_getAssociatedObject(material, LNOriginalHiddenKey))
            objc_setAssociatedObject(material, LNOriginalHiddenKey, @(material.hidden), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        overlay = [[LNGlassPlatterView alloc] initWithFrame:CGRectZero];
        [LNOwnedMaterials addObject:material];
        [LNOwnedOverlays addObject:overlay];
        objc_setAssociatedObject(material, LNOverlayKey, overlay, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else if (overlay.superview != nil && overlay.superview != parent) {
        [overlay removeFromSuperview];
    }
    if (overlay.superview != parent || [parent.subviews indexOfObjectIdenticalTo:overlay] != overlayIndex) {
        if (overlay.superview == parent) [overlay removeFromSuperview];
        materialIndex = [parent.subviews indexOfObjectIdenticalTo:material];
        if (materialIndex == NSNotFound) materialIndex = 0;
        overlayIndex = MIN(materialIndex + 1, parent.subviews.count);
        [parent insertSubview:overlay atIndex:overlayIndex];
    }
    objc_setAssociatedObject(material, LNMaterialValidatedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!CGRectEqualToRect(overlay.frame, overlayFrame)) overlay.frame = overlayFrame;
    if (fabs(overlay.glassCornerRadius - radius) > 0.01) overlay.glassCornerRadius = radius;
    if (!material.hidden) material.hidden = YES;
    [overlay ln_refreshGeometry];
    objc_setAssociatedObject(material, LNInstallingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void LNCollectMaterials(UIView *root, NSHashTable<UIView *> *materials) {
    for (UIView *child in root.subviews) {
        const char *cls = class_getName([child class]);
        if (cls && strcmp(cls, "MTMaterialView") == 0) {
            [materials addObject:child];
        } else if (![child isKindOfClass:UIVisualEffectView.class] &&
                   ![child isKindOfClass:LNGlassPlatterView.class]) {
            LNCollectMaterials(child, materials);
        }
    }
}

static void LNVisitMaterials(UIView *root, BOOL forceScan) {
    if (!NSThread.isMainThread) return;
    if (!LNBackboardIsReady()) { LNRestorePlatterCache(root); return; }
    NSHashTable<UIView *> *cache = objc_getAssociatedObject(root, LNMaterialCacheKey);
    CFTimeInterval now = CACurrentMediaTime();
    CFTimeInterval lastScan = [objc_getAssociatedObject(root, LNMaterialScanTimeKey) doubleValue];
    if (cache == nil) {
        cache = [NSHashTable weakObjectsHashTable];
        objc_setAssociatedObject(root, LNMaterialCacheKey, cache, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        forceScan = YES;
    }
    if (forceScan || cache.count == 0 || now - lastScan >= LNMaterialRescanInterval) {
        [cache removeAllObjects];
        LNCollectMaterials(root, cache);
        objc_setAssociatedObject(root, LNMaterialScanTimeKey, @(now), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    for (UIView *material in cache.allObjects) {
        if (material.superview == nil || ![material isDescendantOfView:root]) {
            LNRestoreMaterial(material);
            [cache removeObject:material];
            continue;
        }
        LNUpdateMaterial(material);
    }
}

static void LNSchedulePlatterScans(UIView *platter) {
    if (!NSThread.isMainThread || !LNBackboardIsReady()) return;
    CFTimeInterval now = CACurrentMediaTime();
    CFTimeInterval lastScheduled = [objc_getAssociatedObject(platter, LNPlatterScanScheduleTimeKey) doubleValue];
    if (now - lastScheduled < LNPlatterScanScheduleInterval ||
        [objc_getAssociatedObject(platter, LNPlatterScanPendingKey) boolValue]) return;
    objc_setAssociatedObject(platter, LNPlatterScanScheduleTimeKey, @(now), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(platter, LNPlatterScanPendingKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIView *weakPlatter = platter;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIView *strongPlatter = weakPlatter;
        if (!strongPlatter) return;
        if (!LNBackboardIsReady()) {
            objc_setAssociatedObject(strongPlatter, LNPlatterScanPendingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return;
        }
        if (strongPlatter.window && LNIsPotentialLiveActivityPlatter(strongPlatter))
            LNVisitMaterials(strongPlatter, YES);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.30 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIView *finalPlatter = weakPlatter;
            if (!finalPlatter) return;
            if (LNBackboardIsReady() && finalPlatter.window && LNIsPotentialLiveActivityPlatter(finalPlatter))
                LNVisitMaterials(finalPlatter, YES);
            objc_setAssociatedObject(finalPlatter, LNPlatterScanPendingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        });
    });
}

static void LNRestorePlatterCache(UIView *platter) {
    NSHashTable<UIView *> *cache = objc_getAssociatedObject(platter, LNMaterialCacheKey);
    for (UIView *material in cache.allObjects) LNRestoreMaterial(material);
    [cache removeAllObjects];
    objc_setAssociatedObject(platter, LNMaterialCacheKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(platter, LNMaterialScanTimeKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void LNPlatterLayout(id self, SEL cmd) {
    if (LNOrigPlatterLayout) ((void (*)(id, SEL))LNOrigPlatterLayout)(self, cmd);
    if (!NSThread.isMainThread || !LNBackboardIsReady()) return;
    UIView *platter = (UIView *)self;
    if (LNIsTargetPlatter(platter)) LNVisitMaterials(platter, NO);
    else if (LNIsPotentialLiveActivityPlatter(platter)) LNSchedulePlatterScans(platter);
}

static void LNPlatterDidMove(id self, SEL cmd) {
    if (LNOrigPlatterDidMove) ((void (*)(id, SEL))LNOrigPlatterDidMove)(self, cmd);
    if (!NSThread.isMainThread || !LNBackboardIsReady()) return;
    UIView *platter = (UIView *)self;
    if (LNIsTargetPlatter(platter)) LNVisitMaterials(platter, YES);
    else if (LNHasClassInAncestors(platter, @"NCNotificationListCell")) {
        LNVisitMaterials(platter, YES);
        if (LNIsPotentialLiveActivityPlatter(platter)) LNSchedulePlatterScans(platter);
    } else LNRestorePlatterCache(platter);
}

static void LNSummaryLayout(id self, SEL cmd) {
    if (LNOrigSummaryLayout) ((void (*)(id, SEL))LNOrigSummaryLayout)(self, cmd);
    if (!NSThread.isMainThread || !LNBackboardIsReady()) return;
    UIView *summary = (UIView *)self;
    if (summary.window && LNIsSummaryPlatter(summary)) LNVisitMaterials(summary, NO);
    else LNRestorePlatterCache(summary);
}

static void LNSummaryDidMove(id self, SEL cmd) {
    if (LNOrigSummaryDidMove) ((void (*)(id, SEL))LNOrigSummaryDidMove)(self, cmd);
    if (!NSThread.isMainThread || !LNBackboardIsReady()) return;
    UIView *summary = (UIView *)self;
    if (summary.window && LNIsSummaryPlatter(summary)) [summary setNeedsLayout];
    else LNRestorePlatterCache(summary);
}

static void LNScanHostingTree(UIView *root) {
    const char *cls = root ? class_getName([root class]) : NULL;
    if (cls && strcmp(cls, "PLPlatterView") == 0) {
        UIView *platter = root;
        if (LNIsTargetPlatter(platter)) LNVisitMaterials(platter, NO);
        else LNRestorePlatterCache(platter);
        if (LNIsPotentialLiveActivityPlatter(platter)) LNSchedulePlatterScans(platter);
    }
    for (UIView *child in root.subviews) LNScanHostingTree(child);
}

static void LNHostingLayout(id self, SEL cmd) {
    if (LNOrigHostingLayout) ((void (*)(id, SEL))LNOrigHostingLayout)(self, cmd);
    if (!NSThread.isMainThread || !LNBackboardIsReady()) return;
    UIView *hosting = (UIView *)self;
    CFTimeInterval now = CACurrentMediaTime();
    CFTimeInterval last = [objc_getAssociatedObject(hosting, LNHostingScanTimeKey) doubleValue];
    if (now - last < 0.20) return;
    objc_setAssociatedObject(hosting, LNHostingScanTimeKey, @(now), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    LNScanHostingTree(hosting);
}

static void LNMaterialLayout(id self, SEL cmd) {
    if (LNOrigMaterialLayout) ((void (*)(id, SEL))LNOrigMaterialLayout)(self, cmd);
    if (!NSThread.isMainThread || !LNBackboardIsReady()) return;
    UIView *material = (UIView *)self;
    UIView *platter = LNMaterialPlatterHost(material);
    if (!platter) return;
    if (objc_getAssociatedObject(material, LNOverlayKey) || LNIsTargetPlatter(platter))
        LNUpdateMaterial(material);
}

static BOOL LNInstallMethod(Class cls, SEL selector, IMP replacement, IMP *original) {
    if (!cls) return NO;
    if (*original) return *original != replacement;
    Method method = class_getInstanceMethod(cls, selector);
    if (!method || method_getNumberOfArguments(method) != 2) return NO;
    char result[8] = {0}, receiver[8] = {0}, action[8] = {0};
    method_getReturnType(method, result, sizeof(result));
    method_getArgumentType(method, 0, receiver, sizeof(receiver));
    method_getArgumentType(method, 1, action, sizeof(action));
    if (strcmp(result, "v") || strcmp(receiver, "@") || strcmp(action, ":")) return NO;
    const char *types = method_getTypeEncoding(method);
    IMP prior = method_getImplementation(method);
    if (!types || !prior || prior == replacement) return NO;
    *original = prior;
    if (!class_addMethod(cls, selector, replacement, types))
        *original = method_setImplementation(class_getInstanceMethod(cls, selector), replacement);
    return *original != NULL && *original != replacement;
}

static void LNRestoreAllMaterials(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ LNRestoreAllMaterials(); });
        return;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (UIView *material in LNOwnedMaterials.allObjects) LNRestoreMaterial(material);
    for (LNGlassPlatterView *overlay in LNOwnedOverlays.allObjects) {
        [overlay ln_deactivate];
        [overlay removeFromSuperview];
    }
    [LNOwnedMaterials removeAllObjects];
    [LNOwnedOverlays removeAllObjects];
    [CATransaction commit];
}

static void LNScanVisibleWindows(NSUInteger generation) {
    if (generation != LNScanGeneration || !LNBackboardIsReady()) return;
    enum { kMaxScenes = 16, kMaxWindowCandidates = 128, kMaxWindows = 32, kMaxNodes = 4096, kMaxDepth = 48 };
    NSMutableOrderedSet<UIWindow *> *windows = [NSMutableOrderedSet orderedSet];
    UIApplication *application = UIApplication.sharedApplication;
    NSUInteger scenesVisited = 0, windowCandidates = 0;
    for (UIScene *scene in application.connectedScenes) {
        if (windows.count >= kMaxWindows || scenesVisited++ >= kMaxScenes ||
            windowCandidates >= kMaxWindowCandidates) break;
        if (![scene isKindOfClass:UIWindowScene.class] ||
            (scene.activationState != UISceneActivationStateForegroundActive &&
             scene.activationState != UISceneActivationStateForegroundInactive)) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (windows.count >= kMaxWindows || windowCandidates++ >= kMaxWindowCandidates) break;
            if (!window.hidden && window.alpha > 0.01) [windows addObject:window];
        }
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    windowCandidates = 0;
    for (UIWindow *window in application.windows) {
        if (windows.count >= kMaxWindows || windowCandidates++ >= kMaxWindowCandidates) break;
        if (!window.hidden && window.alpha > 0.01) [windows addObject:window];
    }
#pragma clang diagnostic pop
    NSMutableArray<UIView *> *queue = [NSMutableArray array];
    NSMutableArray<NSNumber *> *depths = [NSMutableArray array];
    for (UIWindow *window in windows) {
        [queue addObject:window];
        [depths addObject:@0];
    }
    for (NSUInteger index = 0; index < queue.count && index < kMaxNodes; ++index) {
        if (generation != LNScanGeneration || !LNBackboardIsReady()) return;
        UIView *view = queue[index];
        NSUInteger depth = depths[index].unsignedIntegerValue;
        if (!view.window || view.hidden || view.layer.hidden || view.alpha <= 0.01 ||
            [view isKindOfClass:LNGlassPlatterView.class]) continue;
        const char *cls = class_getName([view class]);
        if (cls && strcmp(cls, "MTMaterialView") == 0) LNUpdateMaterial(view);
        LNRefreshActionView(view);
        if (depth >= kMaxDepth || [view isKindOfClass:UIVisualEffectView.class]) continue;
        for (UIView *child in view.subviews) {
            if (queue.count >= kMaxNodes) break;
            [queue addObject:child];
            [depths addObject:@(depth + 1)];
        }
    }
}

static void LNScheduleVisibleScans(void) {
    NSUInteger generation = ++LNScanGeneration;
    const double delays[] = {0.0, 0.20, 0.60};
    for (size_t i = 0; i < sizeof(delays) / sizeof(delays[0]); ++i) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delays[i] * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ LNScanVisibleWindows(generation); });
    }
}

static void LNInstallAvailableHooks(unsigned retries) {
    if (!NSThread.isMainThread) return;
    BOOL missing = NO;
    Class platterClass = objc_lookUpClass("PLPlatterView");
    if (platterClass && [platterClass isSubclassOfClass:UIView.class]) {
        LNInstallMethod(platterClass, @selector(layoutSubviews), (IMP)LNPlatterLayout, &LNOrigPlatterLayout);
        LNInstallMethod(platterClass, @selector(didMoveToWindow), (IMP)LNPlatterDidMove, &LNOrigPlatterDidMove);
    } else if (!platterClass) missing = YES;
    Class hostingClass = objc_lookUpClass("NCNotificationListSupplementaryHostingView");
    if (hostingClass && [hostingClass isSubclassOfClass:UIView.class])
        LNInstallMethod(hostingClass, @selector(layoutSubviews), (IMP)LNHostingLayout, &LNOrigHostingLayout);
    else if (!hostingClass) missing = YES;
    Class materialClass = objc_lookUpClass("MTMaterialView");
    if (materialClass && [materialClass isSubclassOfClass:UIView.class])
        LNInstallMethod(materialClass, @selector(layoutSubviews), (IMP)LNMaterialLayout, &LNOrigMaterialLayout);
    else if (!materialClass) missing = YES;
    Class summaryClass = objc_lookUpClass("NCNotificationSummaryPlatterView");
    if (summaryClass && [summaryClass isSubclassOfClass:UIView.class]) {
        LNInstallMethod(summaryClass, @selector(layoutSubviews), (IMP)LNSummaryLayout, &LNOrigSummaryLayout);
        LNInstallMethod(summaryClass, @selector(didMoveToWindow), (IMP)LNSummaryDidMove, &LNOrigSummaryDidMove);
    } else if (!summaryClass) missing = YES;
    if (missing && retries) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            LNInstallAvailableHooks(retries - 1);
        });
    }
}

static void LNOnBackboardStateChanged(void) {
    ++LNScanGeneration;
    if (!LNBackboardIsReady()) {
        LNRestoreAllMaterials();
        LNRestoreAllActionGlass();
        return;
    }
    LNScheduleVisibleScans();
}

#ifndef LN_TESTING
__attribute__((constructor)) static void LNInit(void) {
    @autoreleasepool {
        if (@available(iOS 17.0, *)) {
            if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.springboard"] ||
                ![NSProcessInfo.processInfo.processName isEqualToString:@"SpringBoard"]) return;
            static dispatch_once_t once;
            dispatch_once(&once, ^{
                LNRegisterBackboardStateChangeCallback(^{ LNOnBackboardStateChanged(); });
                dispatch_async(dispatch_get_main_queue(), ^{
                    LNInstallActionGlassHooks();
                    LNInstallAvailableHooks(12);
                    if (LNBackboardIsReady()) LNScheduleVisibleScans();
                });
                [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidFinishLaunchingNotification
                    object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
                        if (LNBackboardIsReady()) LNScheduleVisibleScans();
                    }];
            });
        }
    }
}
#endif
