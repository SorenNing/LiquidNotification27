#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <math.h>
#include <string.h>

extern "C" void *LNCreateGlassPlatter(void);
extern "C" void LNSetGlassPlatterRadius(void *, double, int32_t);
extern "C" void LNSetGlassPlatterTone(void *, int32_t);
enum LNTone : int32_t { LNStandard = 0, LNQuickIdle = 1, LNQuickSelected = 2 };
static char stateKey, buttonMaterialKey;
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

static void LNSyncBackground(UIView *material, UIView *control, BOOL roundButton) {
    if (!NSThread.isMainThread) return;
    LNMaterialState *state = objc_getAssociatedObject(material, &stateKey);
    UIView *parent = material.superview;
    CGRect bounds = material.bounds;
    if (!parent || !material.window || !isfinite(bounds.size.width) || !isfinite(bounds.size.height) ||
        bounds.size.height <= 2 || bounds.size.width <= 2 ||
        (!control && (bounds.size.width <= bounds.size.height || !LNIsNotificationMaterial(material))) || (material.layer.mask && material.layer.mask != state.emptyMask)) {
        LNRestore(material, state);
        return;
    }
    CALayer *shape = material.layer;
    if (shape.cornerRadius <= 0 && parent.layer.cornerRadius > 0 &&
        CGRectEqualToRect(material.frame, parent.bounds) && CGAffineTransformIsIdentity(material.transform)) shape = parent.layer;
    CGFloat nativeRadius = shape.cornerRadius;
    if (control && nativeRadius <= 0) {
        SEL selector = sel_registerName(LNNameIs(control, "PLPlatterActionButton") ? "cornerRadius" : "_cornerRadius");
        Method method = class_getInstanceMethod(object_getClass(control), selector);
        char encoding[8] = {};
        if (method && method_getNumberOfArguments(method) == 2) method_getReturnType(method, encoding, sizeof(encoding));
        if (!strcmp(encoding, @encode(CGFloat))) nativeRadius = ((CGFloat (*)(id, SEL))objc_msgSend)(control, selector);
        if (nativeRadius <= 0 && control.layer.cornerRadius > 0) {
            shape = control.layer;
            nativeRadius = shape.cornerRadius;
        }
        if (nativeRadius <= 0 && roundButton && fabs(bounds.size.width - bounds.size.height) <= 1.0)
            nativeRadius = fmin(bounds.size.width, bounds.size.height) * 0.5;
    }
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
    LNTone tone = LNStandard;
    if (LNNameIs(control, "CSQuickActionsButton") && [control isKindOfClass:UIControl.class]) {
        tone = [(UIControl *)control isSelected] ? LNQuickSelected : LNQuickIdle;
    }
    LNSetGlassPlatterTone((__bridge void *)glass, tone);
    if (glass.layer.zPosition != material.layer.zPosition) glass.layer.zPosition = material.layer.zPosition;
    if (glass.alpha != material.alpha) glass.alpha = material.alpha;
    if (glass.hidden != material.hidden) glass.hidden = material.hidden;
    NSArray<UIView *> *siblings = parent.subviews;
    NSUInteger nativeIndex = [siblings indexOfObjectIdenticalTo:material];
    NSUInteger glassIndex = [siblings indexOfObjectIdenticalTo:glass];
    if (nativeIndex == NSNotFound) { LNRestore(material, state); return; }
    if (glassIndex == NSNotFound || glassIndex + 1 != nativeIndex) [parent insertSubview:glass belowSubview:material];
    if (glass.superview == parent && !material.layer.mask) material.layer.mask = state.emptyMask;
}

static void LNLayout(UIView *view, SEL cmd) {
    ((void (*)(UIView *,SEL))originalLayout)(view, cmd);
    if (LNIsNotificationMaterial(view) || !objc_getAssociatedObject(view, &buttonMaterialKey)) LNSyncBackground(view, nil, NO);
}
static void LNMove(UIView *view, SEL cmd) {
    ((void (*)(UIView *,SEL))originalMove)(view, cmd);
    if (LNIsNotificationMaterial(view) || !objc_getAssociatedObject(view, &buttonMaterialKey)) LNSyncBackground(view, nil, NO);
}
static void LNAlpha(UIView *view, SEL cmd, CGFloat alpha) {
    ((void (*)(UIView *,SEL,CGFloat))originalAlpha)(view, cmd, alpha);
    LNMaterialState *state = objc_getAssociatedObject(view, &stateKey);
    if (state && NSThread.isMainThread) state.glass.alpha = view.alpha;
    else if (NSThread.isMainThread && view.window && alpha > 0.01 && LNIsNotificationMaterial(view)) [view setNeedsLayout];
}
static void LNHidden(UIView *view, SEL cmd, BOOL hidden) {
    ((void (*)(UIView *,SEL,BOOL))originalHidden)(view, cmd, hidden);
    LNMaterialState *state = objc_getAssociatedObject(view, &stateKey);
    if (state && NSThread.isMainThread) state.glass.hidden = view.hidden;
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

static UIView *LNAncestor(UIView *view, const char *name) {
    for (UIView *v = view.superview; v; v = v.superview) if (LNNameIs(v, name)) return v;
    return nil;
}

static UIView *LNReadView(UIView *owner, const char *name) {
    if (!owner) return nil;
    SEL selector = sel_registerName(name);
    Method method = class_getInstanceMethod(object_getClass(owner), selector);
    char type[8] = {};
    if (!method || method_getNumberOfArguments(method) != 2) return nil;
    method_getReturnType(method, type, sizeof(type));
    if (type[0] != '@') return nil;
    id found = ((id (*)(id, SEL))objc_msgSend)(owner, selector);
    return [found isKindOfClass:UIView.class] ? found : nil;
}

static BOOL LNIsBackgroundOnly(UIView *view, unsigned depth) {
    if ([view isKindOfClass:UIControl.class] || [view isKindOfClass:UILabel.class] ||
        [view isKindOfClass:UIImageView.class] || view.layer.contents != nil) return NO;
    if (!depth) return view.subviews.count == 0;
    for (UIView *child in view.subviews) if (!LNIsBackgroundOnly(child, depth - 1)) return NO;
    return YES;
}

static UIView *LNUniqueDirectMaterial(UIView *control) {
    UIView *match = nil;
    for (UIView *view in control.subviews) {
        if (!LNNameIs(view, "MTMaterialView")) continue;
        if (match) return nil;
        match = view;
    }
    return match;
}

static UIView *LNQuickBackground(UIView *control) {
    UIView *match = nil;
    for (UIView *child in control.subviews) {
        NSArray<UIView *> *options = LNNameIs(child, "UIView") ? child.subviews : @[child];
        for (UIView *candidate in options) {
            if (![candidate isKindOfClass:UIVisualEffectView.class] && !LNNameIs(candidate, "MTMaterialView")) continue;
            if (match || !LNIsBackgroundOnly(candidate, 5)) return nil;
            match = candidate;
        }
    }
    return match;
}

static UIView *LNSelectButtonBackground(UIView *control, BOOL *roundButton) {
    if (LNNameIs(control, "CSQuickActionsButton")) {
        NSString *key = control.accessibilityIdentifier;
        if (!LNAncestor(control, "CSQuickActionsView") ||
            !([key isEqualToString:@"flashlight-orb-button"] || [key isEqualToString:@"camera-orb-button"])) return nil;
        *roundButton = YES;
        return LNQuickBackground(control);
    }
    UIView *candidate = nil;
    if (LNNameIs(control, "PLPlatterActionButton")) {
        UIView *buttons = LNAncestor(control, "PLPlatterActionButtonsView");
        UIView *presenter = LNAncestor(buttons, "PLActionButtonsPresentingView");
        if (!LNAncestor(presenter, "NCNotificationListCell")) return nil;
        candidate = LNReadView(control, "backgroundView");
    } else if (LNNameIs(control, "NCClickInteractionPresentedControl")) {
        if (![control.accessibilityIdentifier isEqualToString:@"clear-all-button"]) return nil;
        *roundButton = YES;
    } else if (LNNameIs(control, "NCToggleControl")) {
        UIView *pair = LNAncestor(control, "NCToggleControlPair");
        UIView *group = LNAncestor(pair, "NCNotificationListCoalescingControlsView");
        UIView *section = LNAncestor(control, "NCNotificationListSectionHeaderView");
        if (!LNAncestor(group, "NCNotificationListView") &&
            LNReadView(section, "clearButton") != control && LNReadView(section, "collapseButton") != control) return nil;
        *roundButton = YES;
    } else { return nil; }
    if (!candidate) candidate = LNReadView(control, "backgroundMaterialView");
    if (!candidate) candidate = LNReadView(control, "_backgroundMaterialView");
    if (!candidate) candidate = LNUniqueDirectMaterial(control);
    if (!LNNameIs(candidate, "MTMaterialView") || candidate.superview != control || !LNIsBackgroundOnly(candidate, 5)) return nil;
    return candidate;
}

static char controlBackgroundKey;
static void LNUpdateButton(UIView *control) {
    if (!NSThread.isMainThread) return;
    BOOL roundButton = NO;
    UIView *previous = objc_getAssociatedObject(control, &controlBackgroundKey);
    UIView *background = control.window ? LNSelectButtonBackground(control, &roundButton) : nil;
    if (previous != background) {
        if (previous) {
            LNRestore(previous, objc_getAssociatedObject(previous, &stateKey));
            objc_setAssociatedObject(previous, &buttonMaterialKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        objc_setAssociatedObject(control, &controlBackgroundKey, background, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (background) {
        if (!objc_getAssociatedObject(background, &buttonMaterialKey))
            objc_setAssociatedObject(background, &buttonMaterialKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        LNSyncBackground(background, control, roundButton);
    }
}

#define LN_BUTTON_HOOKS(tag) \
static IMP tag##LayoutOriginal, tag##MoveOriginal; \
static void tag##Layout(UIView *view, SEL cmd) { ((void (*)(UIView *, SEL))tag##LayoutOriginal)(view, cmd); LNUpdateButton(view); } \
static void tag##Move(UIView *view, SEL cmd) { ((void (*)(UIView *, SEL))tag##MoveOriginal)(view, cmd); LNUpdateButton(view); }
LN_BUTTON_HOOKS(LNSwipe)
LN_BUTTON_HOOKS(LNClear)
LN_BUTTON_HOOKS(LNToggle)
LN_BUTTON_HOOKS(LNQuick)
#undef LN_BUTTON_HOOKS

static IMP quickHighlighted, quickSelected;
static void LNQuickHighlight(UIView *view, SEL cmd, BOOL value) {
    ((void (*)(UIView *, SEL, BOOL))quickHighlighted)(view, cmd, value);
    LNUpdateButton(view);
}
static void LNQuickSelect(UIView *view, SEL cmd, BOOL value) {
    ((void (*)(UIView *, SEL, BOOL))quickSelected)(view, cmd, value);
    LNUpdateButton(view);
}

static BOOL LNInstallButtonHooks(void) {
    const struct {
        const char *name;
        IMP layout, move;
        IMP *originalLayout, *originalMove;
    } routes[] = {
        {"PLPlatterActionButton", (IMP)LNSwipeLayout, (IMP)LNSwipeMove, &LNSwipeLayoutOriginal, &LNSwipeMoveOriginal},
        {"NCClickInteractionPresentedControl", (IMP)LNClearLayout, (IMP)LNClearMove, &LNClearLayoutOriginal, &LNClearMoveOriginal},
        {"NCToggleControl", (IMP)LNToggleLayout, (IMP)LNToggleMove, &LNToggleLayoutOriginal, &LNToggleMoveOriginal},
        {"CSQuickActionsButton", (IMP)LNQuickLayout, (IMP)LNQuickMove, &LNQuickLayoutOriginal, &LNQuickMoveOriginal},
    };
    BOOL ready = YES;
    for (const auto &route : routes) {
        Class cls = objc_lookUpClass(route.name);
        if (!cls) { ready = NO; continue; }
        if (![cls isSubclassOfClass:UIControl.class]) continue;
        LNInstall(cls, @selector(layoutSubviews), route.layout, route.originalLayout);
        LNInstall(cls, @selector(didMoveToWindow), route.move, route.originalMove);
        if (!strcmp(route.name, "CSQuickActionsButton")) {
            LNInstall(cls, @selector(setHighlighted:), (IMP)LNQuickHighlight, &quickHighlighted);
            LNInstall(cls, @selector(setSelected:), (IMP)LNQuickSelect, &quickSelected);
        }
    }
    return ready;
}

static void LNInstallMaterialHooks(unsigned retries) {
    Class cls = objc_lookUpClass("MTMaterialView");
    BOOL buttonsReady = LNInstallButtonHooks();
    if ((!cls || !buttonsReady) && retries)
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ LNInstallMaterialHooks(retries - 1); });
    if (!cls) return;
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
