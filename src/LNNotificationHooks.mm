#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <math.h>
#include <string.h>

extern "C" void *LNCreateGlassPlatter(void);
extern "C" void LNSetGlassPlatterRadius(void *, double, int32_t);
static char stateKey;
static IMP originalLayout, originalMove, originalAlpha, originalHidden;

@interface LNMaterialState : NSObject
@property(nonatomic,strong) UIView *glass;
@property(nonatomic,strong) CALayer *emptyMask;
@end
@implementation LNMaterialState
@end

static BOOL LNNameIs(UIView *view, const char *name) {
    return view && strcmp(object_getClassName(view), name) == 0;
}

static BOOL LNIsNotificationMaterial(UIView *material) {
    if (!LNNameIs(material, "MTMaterialView")) return NO;
    UIView *platter = nil;
    for (UIView *v = material.superview; v; v = v.superview) {
        if (LNNameIs(v, "PLPlatterView")) { platter = v; break; }
        if (LNNameIs(v, "NCNotificationShortLookView") || [v isKindOfClass:UIControl.class]) return NO;
    }
    if (!platter || material.superview != platter) return NO;
    BOOL shortLook = NO, cell = NO, dimmable = NO;
    for (UIView *v = platter.superview; v; v = v.superview) {
        if (LNNameIs(v, "NCNotificationListSupplementaryHostingView") || [v isKindOfClass:UIControl.class]) return NO;
        shortLook |= LNNameIs(v, "NCNotificationShortLookView");
        cell |= LNNameIs(v, "NCNotificationListCell");
        dimmable |= LNNameIs(v, "NCDimmableView");
    }
    return shortLook && (cell || dimmable) && material.superview == platter;
}

static void LNRestore(UIView *material, LNMaterialState *state) {
    if (!state) return;
    objc_setAssociatedObject(material, &stateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (material.layer.mask == state.emptyMask) material.layer.mask = nil;
    [state.glass removeFromSuperview];
}

static void LNSyncMaterial(UIView *material) {
    if (!NSThread.isMainThread) return;
    LNMaterialState *state = objc_getAssociatedObject(material, &stateKey);
    UIView *parent = material.superview;
    CGRect bounds = material.bounds;
    if (!parent || !material.window || !isfinite(bounds.size.width) || !isfinite(bounds.size.height) ||
        bounds.size.height <= 2 || bounds.size.width <= bounds.size.height ||
        !LNIsNotificationMaterial(material) || (material.layer.mask && material.layer.mask != state.emptyMask)) {
        LNRestore(material, state);
        return;
    }
    CALayer *shape = material.layer;
    if (shape.cornerRadius <= 0 && parent.layer.cornerRadius > 0 &&
        CGRectEqualToRect(material.frame, parent.bounds) && CGAffineTransformIsIdentity(material.transform)) shape = parent.layer;
    CGFloat nativeRadius = shape.cornerRadius;
    if (!isfinite(nativeRadius) || nativeRadius <= 0 ||
        shape.maskedCorners != (kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner | kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner)) {
        LNRestore(material, state);
        return;
    }
    if (!state) {
        if (material.hidden || material.alpha <= 0.01) return;
        state = [LNMaterialState new];
        state.glass = (__bridge_transfer UIView *)LNCreateGlassPlatter();
        if (!state.glass) return;
        state.emptyMask = [CALayer layer];
        objc_setAssociatedObject(material, &stateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    UIView *glass = state.glass;
    if (!CGRectEqualToRect(glass.bounds, bounds)) glass.bounds = bounds;
    if (!CGPointEqualToPoint(glass.center, material.center)) glass.center = material.center;
    if (!CGAffineTransformEqualToTransform(glass.transform, material.transform)) glass.transform = material.transform;
    const BOOL continuous = [shape.cornerCurve isEqualToString:kCACornerCurveContinuous];
    LNSetGlassPlatterRadius((__bridge void *)glass, nativeRadius, continuous ? 1 : 0);
    if (glass.layer.zPosition != material.layer.zPosition) glass.layer.zPosition = material.layer.zPosition;
    if (glass.alpha != material.alpha) glass.alpha = material.alpha;
    if (glass.hidden != material.hidden) glass.hidden = material.hidden;
    if (glass.superview != parent) [parent insertSubview:glass belowSubview:material];
    if (glass.superview == parent && !material.layer.mask) material.layer.mask = state.emptyMask;
}

static void LNLayout(UIView *view, SEL cmd) {
    ((void (*)(UIView *,SEL))originalLayout)(view, cmd);
    LNSyncMaterial(view);
}
static void LNMove(UIView *view, SEL cmd) {
    ((void (*)(UIView *,SEL))originalMove)(view, cmd);
    LNSyncMaterial(view);
}
static void LNAlpha(UIView *view, SEL cmd, CGFloat alpha) {
    ((void (*)(UIView *,SEL,CGFloat))originalAlpha)(view, cmd, alpha);
    LNMaterialState *state = objc_getAssociatedObject(view, &stateKey);
    if (state) state.glass.alpha = view.alpha;
    else if (NSThread.isMainThread && view.window && alpha > 0.01 && LNIsNotificationMaterial(view)) [view setNeedsLayout];
}
static void LNHidden(UIView *view, SEL cmd, BOOL hidden) {
    ((void (*)(UIView *,SEL,BOOL))originalHidden)(view, cmd, hidden);
    LNMaterialState *state = objc_getAssociatedObject(view, &stateKey);
    if (state) state.glass.hidden = view.hidden;
    else if (NSThread.isMainThread && view.window && !hidden && LNIsNotificationMaterial(view)) [view setNeedsLayout];
}

static void LNInstall(Class cls, SEL selector, IMP hook, IMP *original) {
    if (*original) return;
    Method method = class_getInstanceMethod(cls, selector);
    if (!method) return;
    IMP prior = method_getImplementation(method);
    if (!prior || prior == hook) return;
    *original = prior;
    if (!class_addMethod(cls, selector, hook, method_getTypeEncoding(method)))
        *original = method_setImplementation(class_getInstanceMethod(cls, selector), hook);
}

static void LNInstallMaterialHooks(unsigned retries) {
    Class cls = objc_lookUpClass("MTMaterialView");
    if (!cls) {
        if (retries) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ LNInstallMaterialHooks(retries - 1); });
        return;
    }
    LNInstall(cls, @selector(layoutSubviews), (IMP)LNLayout, &originalLayout);
    LNInstall(cls, @selector(didMoveToWindow), (IMP)LNMove, &originalMove);
    LNInstall(cls, @selector(setAlpha:), (IMP)LNAlpha, &originalAlpha);
    LNInstall(cls, @selector(setHidden:), (IMP)LNHidden, &originalHidden);
}

__attribute__((constructor)) static void LNInit(void) {
    @autoreleasepool {
        if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.springboard"]) return;
        dispatch_async(dispatch_get_main_queue(), ^{ LNInstallMaterialHooks(8); });
    }
}
