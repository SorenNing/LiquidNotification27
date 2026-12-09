#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <math.h>
#include <string.h>
#import "LNActionGlass.h"
#import "LNGlassPlatterView.h"

// Only replace the named background view of known notification controls. The
// original material, labels, glyphs, and event targets remain in their hierarchy.
typedef NS_ENUM(NSUInteger, LNActionKind) {
    LNActionNone, LNActionSwipe, LNActionToggle, LNActionClearAll, LNActionQuickAction
};

@interface LNActionGlassState : NSObject
@property(nonatomic, weak) UIView *control;
@property(nonatomic, weak) UIView *material;
@property(nonatomic, strong) CALayer *originalMask;
@property(nonatomic, strong) CALayer *transparentMask;
@property(nonatomic, strong) LNGlassPlatterView *glass;
@property(nonatomic) LNActionKind kind;
@property(nonatomic) CGFloat cachedCornerRadius;
@property(nonatomic) BOOL fastPathValid;
@property(nonatomic) BOOL updating;
@end

@implementation LNActionGlassState
@end

static const void *LNActionGlassKey = &LNActionGlassKey;
static const void *LNActionMaterialOwnerKey = &LNActionMaterialOwnerKey;
static const void *LNActionBackdropOrigEnabledKey = &LNActionBackdropOrigEnabledKey;
static NSHashTable<LNActionGlassState *> *LNOwnedActionStates = nil;
static NSHashTable<LNGlassPlatterView *> *LNOwnedActionOverlays = nil;

static IMP LNQuickOriginalSelected = NULL;
static IMP LNQuickOriginalHighlighted = NULL;

// Forward declarations for all static helpers
static BOOL LNActionIsClass(UIView *view, const char *name);
static UIView *LNActionAncestor(UIView *view, const char *name);
static UIView *LNActionReadView(UIView *view, const char *name);
static id LNActionReadObject(id target, const char *name);
static UIView *LNActionReadIvarView(UIView *view, const char *name);
static void LNActionApplyWallpaperContrast(UIView *control, LNActionKind kind);
static void LNActionOnLegibilityChanged(void);
static UIView *LNActionDirectMaterialView(UIView *control);
static BOOL LNActionContainsForegroundGraphic(UIView *view);
static UIView *LNActionQuickBackground(UIView *control);
static CGFloat LNActionReadRadius(UIView *view, const char *name);
static LNActionKind LNActionKindForControl(UIView *control);
static UIView *LNActionBackground(UIView *control, LNActionKind kind);
static void LNActionSetBackdropLayerPaused(CALayer *layer, BOOL paused, unsigned depth);
static void LNActionSetBackdropPaused(UIView *material, BOOL paused);
static void LNActionDetach(LNActionGlassState *state);
static BOOL LNUpdateActionGlassFast(UIView *control, LNActionGlassState *state);
static void LNUpdateActionGlass(UIView *control);
static void LNActionAfterMove(UIView *control);
static void LNActionInstallMethod(Class cls, SEL selector, IMP replacement, IMP *original);
static void LNQuickSetSelected(id self, SEL cmd, BOOL value);
static void LNQuickSetHighlighted(id self, SEL cmd, BOOL value);
static void LNQuickInstallStateMethod(Class cls, SEL selector, IMP replacement, IMP *original);
static void LNActionInstallAvailable(unsigned retries);

static BOOL LNActionIsClass(UIView *view, const char *name) {
    return view != nil && strcmp(class_getName([view class]), name) == 0;
}

static UIView *LNActionAncestor(UIView *view, const char *name) {
    for (UIView *node = view.superview; node != nil; node = node.superview)
        if (LNActionIsClass(node, name)) return node;
    return nil;
}

static id LNActionReadObject(id target, const char *name) {
    if (!target || !name) return nil;
    SEL sel = sel_registerName(name);
    Method method = class_getInstanceMethod(object_getClass(target), sel);
    if (!method || method_getNumberOfArguments(method) != 2) return nil;
    char result[16] = {0};
    method_getReturnType(method, result, sizeof(result));
    if (result[0] != '@') return nil;
    return ((id (*)(id, SEL))objc_msgSend)(target, sel);
}

static UIView *LNActionReadView(UIView *view, const char *name) {
    id value = LNActionReadObject(view, name);
    return [value isKindOfClass:UIView.class] ? (UIView *)value : nil;
}

static void LNActionApplyWallpaperContrast(UIView *control, LNActionKind kind) {
    if (!control) return;
    if (kind != LNActionToggle && kind != LNActionClearAll) return;
    if (LNWallpaperLegibilityStyle() == 0) {
        UIView *coalescing = LNActionAncestor(control, "NCNotificationListCoalescingControlsView");
        id settings = coalescing ? LNActionReadObject(coalescing, "legibilitySettings") : nil;
        if (!settings) {
            UIView *header = LNActionAncestor(control, "NCNotificationListSectionHeaderView");
            settings = header ? LNActionReadObject(header, "legibilitySettings") : nil;
        }
        if (settings) LNUpdateWallpaperLegibilityFromSettings(settings);
    }
    LNApplyWallpaperContrastToView(control, YES);
}

static void LNActionOnLegibilityChanged(void) {
    if (!NSThread.isMainThread || !LNOwnedActionStates) return;
    for (LNActionGlassState *state in LNOwnedActionStates.allObjects) {
        UIView *control = state.control;
        if (control && (state.kind == LNActionToggle || state.kind == LNActionClearAll)) {
            LNApplyWallpaperContrastToView(control, YES);
            [state.glass ln_refreshGeometry];
        }
    }
}

static UIView *LNActionReadIvarView(UIView *view, const char *name) {
    if (!view || !name) return nil;
    Ivar ivar = class_getInstanceVariable(object_getClass(view), name);
    if (!ivar) return nil;
    const char *encoding = ivar_getTypeEncoding(ivar);
    if (!encoding || encoding[0] != '@') return nil;
    id value = object_getIvar(view, ivar);
    return [value isKindOfClass:UIView.class] ? value : nil;
}

static UIView *LNActionDirectMaterialView(UIView *control) {
    UIView *match = nil;
    for (UIView *child in control.subviews) {
        if (!LNActionIsClass(child, "MTMaterialView")) continue;
        if (match != nil) return nil;
        match = child;
    }
    return match;
}

static BOOL LNActionContainsForegroundGraphic(UIView *view) {
    for (UIView *child in view.subviews) {
        if ([child isKindOfClass:UILabel.class] || [child isKindOfClass:UIImageView.class] ||
            [child isKindOfClass:UIButton.class]) return YES;
        if (LNActionContainsForegroundGraphic(child)) return YES;
    }
    return NO;
}

static UIView *LNActionQuickBackground(UIView *control) {
    UIView *match = nil;
    for (UIView *child in control.subviews) {
        NSArray<UIView *> *candidates = nil;
        if ([child isKindOfClass:UIVisualEffectView.class]) candidates = @[child];
        else if (LNActionIsClass(child, "UIView")) candidates = child.subviews;
        for (UIView *candidate in candidates) {
            if (![candidate isKindOfClass:UIVisualEffectView.class]) continue;
            if (LNActionContainsForegroundGraphic(candidate)) return nil;
            if (match) return nil;
            match = candidate;
        }
    }
    return match;
}

static CGFloat LNActionReadRadius(UIView *view, const char *name) {
    SEL sel = sel_registerName(name);
    Method method = class_getInstanceMethod(object_getClass(view), sel);
    if (!method || method_getNumberOfArguments(method) != 2) return 0;
    char result[16] = {0};
    method_getReturnType(method, result, sizeof(result));
    if (strcmp(result, @encode(CGFloat)) != 0) return 0;
    return ((CGFloat (*)(id, SEL))objc_msgSend)(view, sel);
}

static LNActionKind LNActionKindForControl(UIView *control) {
    if (LNActionIsClass(control, "CSQuickActionsButton")) {
        NSString *identifier = control.accessibilityIdentifier;
        BOOL namedButton = [identifier isEqualToString:@"flashlight-orb-button"] ||
                           [identifier isEqualToString:@"camera-orb-button"];
        return namedButton && LNActionAncestor(control, "CSQuickActionsView")
            ? LNActionQuickAction : LNActionNone;
    }
    if (LNActionIsClass(control, "PLPlatterActionButton")) {
        UIView *buttons = LNActionAncestor(control, "PLPlatterActionButtonsView");
        UIView *presenter = LNActionAncestor(buttons, "PLActionButtonsPresentingView");
        return LNActionAncestor(presenter, "NCNotificationListCell") ? LNActionSwipe : LNActionNone;
    }
    if (LNActionIsClass(control, "NCClickInteractionPresentedControl")) {
        return [control.accessibilityIdentifier isEqualToString:@"clear-all-button"]
            ? LNActionClearAll : LNActionNone;
    }
    if (LNActionIsClass(control, "NCToggleControl")) {
        UIView *pair = LNActionAncestor(control, "NCToggleControlPair");
        UIView *group = LNActionAncestor(pair, "NCNotificationListCoalescingControlsView");
        if (LNActionAncestor(group, "NCNotificationListView")) return LNActionToggle;
        UIView *section = LNActionAncestor(control, "NCNotificationListSectionHeaderView");
        if (section) {
            UIView *clear = LNActionReadView(section, "clearButton");
            if (!clear) clear = LNActionReadIvarView(section, "_clearButton");
            UIView *collapse = LNActionReadView(section, "collapseButton");
            if (!collapse) collapse = LNActionReadIvarView(section, "_collapseButton");
            if (clear == control || collapse == control) return LNActionToggle;
        }
    }
    return LNActionNone;
}

static UIView *LNActionBackground(UIView *control, LNActionKind kind) {
    if (kind == LNActionNone) return nil;
    if (kind == LNActionQuickAction) return LNActionQuickBackground(control);
    UIView *material = LNActionReadView(control, kind == LNActionSwipe ? "backgroundView" : "backgroundMaterialView");
    if (material == nil && kind != LNActionSwipe) material = LNActionReadView(control, "_backgroundMaterialView");
    if (kind == LNActionToggle &&
        (!LNActionIsClass(material, "MTMaterialView") || material.superview != control))
        material = LNActionDirectMaterialView(control);
    if (!LNActionIsClass(material, "MTMaterialView") || material.superview != control) return nil;

    UIView *foreground = LNActionReadView(control, kind == LNActionClearAll ? "presentedView" : "titleLabel");
    if (foreground == nil && kind == LNActionClearAll) foreground = LNActionReadView(control, "_presentedView");
    UIView *glyph = kind == LNActionToggle ? LNActionReadView(control, "glyphView") : nil;
    if (foreground == material || [foreground isDescendantOfView:material] ||
        glyph == material || [glyph isDescendantOfView:material]) return nil;
    if (kind == LNActionToggle) {
        if (LNActionContainsForegroundGraphic(material)) return nil;
    } else if (foreground == nil && glyph == nil && material.subviews.count != 0) {
        return nil;
    }
    return material;
}

static void LNActionSetBackdropLayerPaused(CALayer *layer, BOOL paused, unsigned depth) {
    if (!layer || depth > 4) return;
    static Class backdropCls = Nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ backdropCls = NSClassFromString(@"CABackdropLayer"); });
    if (backdropCls && [layer isKindOfClass:backdropCls]) {
        @try {
            if (paused) {
                if (!objc_getAssociatedObject(layer, LNActionBackdropOrigEnabledKey)) {
                    id cur = [layer valueForKey:@"enabled"];
                    NSNumber *saved = [cur isKindOfClass:NSNumber.class] ? cur : @YES;
                    objc_setAssociatedObject(layer, LNActionBackdropOrigEnabledKey, saved, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                id now = [layer valueForKey:@"enabled"];
                if (![now isKindOfClass:NSNumber.class] || [now boolValue]) {
                    [layer setValue:@NO forKey:@"enabled"];
                }
            } else {
                NSNumber *saved = objc_getAssociatedObject(layer, LNActionBackdropOrigEnabledKey);
                if (saved) {
                    [layer setValue:saved forKey:@"enabled"];
                    objc_setAssociatedObject(layer, LNActionBackdropOrigEnabledKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
            }
        } @catch (__unused NSException *exception) {}
    }
    NSArray<CALayer *> *sublayers = layer.sublayers;
    for (CALayer *child in sublayers) {
        LNActionSetBackdropLayerPaused(child, paused, depth + 1);
    }
}

static void LNActionSetBackdropPaused(UIView *material, BOOL paused) {
    if (!material) return;
    LNActionSetBackdropLayerPaused(material.layer, paused, 0);
}

static void LNActionDetach(LNActionGlassState *state) {
    state.fastPathValid = NO;
    state.kind = LNActionNone;
    state.cachedCornerRadius = 0;
    if (state.control) LNRestoreWallpaperContrastForView(state.control);
    UIView *material = state.material;
    CALayer *layer = material.layer;
    // Never overwrite another module's replacement mask.
    if (state.transparentMask && layer.mask == state.transparentMask) layer.mask = state.originalMask;
    LNActionSetBackdropPaused(material, NO);
    if (objc_getAssociatedObject(material, LNActionMaterialOwnerKey) == state)
        objc_setAssociatedObject(material, LNActionMaterialOwnerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [LNOwnedActionStates removeObject:state];
    if (state.glass) {
        [state.glass ln_deactivate];
        [LNOwnedActionOverlays removeObject:state.glass];
        [state.glass removeFromSuperview];
    }
    state.glass = nil;
    state.material = nil;
    state.control = nil;
    state.originalMask = nil;
    state.transparentMask = nil;
}

static BOOL LNUpdateActionGlassFast(UIView *control, LNActionGlassState *state) {
    if (!LNBackboardIsReady() || !state || state.updating || state.kind == LNActionNone ||
        !state.material || !state.glass || !control.window || !state.fastPathValid) return NO;
    UIView *material = state.material;
    LNGlassPlatterView *glass = state.glass;
    UIView *parent = material.superview;
    if (!parent || glass.superview != parent) return NO;
    switch (state.kind) {
        case LNActionSwipe:
            if (parent != control || !LNActionIsClass(control, "PLPlatterActionButton")) return NO;
            break;
        case LNActionQuickAction:
            if ((parent != control && parent.superview != control) ||
                !LNActionIsClass(control, "CSQuickActionsButton")) return NO;
            break;
        case LNActionClearAll:
            if (parent != control || !LNActionIsClass(control, "NCClickInteractionPresentedControl")) return NO;
            break;
        case LNActionToggle:
            if (parent != control || !LNActionIsClass(control, "NCToggleControl")) return NO;
            break;
        default:
            return NO;
    }
    NSArray<UIView *> *siblings = parent.subviews;
    NSUInteger nativeIndex = [siblings indexOfObjectIdenticalTo:material];
    NSUInteger glassIndex = [siblings indexOfObjectIdenticalTo:glass];
    if (nativeIndex == NSNotFound || glassIndex == NSNotFound || glassIndex + 1 != nativeIndex) return NO;
    CGRect bounds = material.bounds;
    CGFloat w = CGRectGetWidth(bounds), h = CGRectGetHeight(bounds);
    if (!isfinite(w) || !isfinite(h) || w <= 2 || h <= 2) return NO;
    CGFloat shortSide = MIN(w, h);
    CGFloat radius;
    if (state.kind == LNActionQuickAction) {
        radius = shortSide * 0.5;
    } else {
        CGFloat liveRadius = material.layer.cornerRadius;
        CGFloat baseRadius = (liveRadius > 0 && isfinite(liveRadius)) ? liveRadius : state.cachedCornerRadius;
        radius = MIN(baseRadius, shortSide * 0.5);
    }
    if (!(radius > 0 && isfinite(radius))) return NO;
    LNActionApplyWallpaperContrast(control, state.kind);
    BOOL capsule = (state.kind == LNActionQuickAction || state.kind == LNActionToggle ||
                    radius >= shortSide * 0.49);
    CGRect glassBounds = CGRectMake(0, 0, w, h);
    BOOL dirty = (glass.continuousCapsule != capsule) ||
                 (fabs(glass.glassCornerRadius - radius) > 0.001) ||
                 !CGRectEqualToRect(glass.bounds, glassBounds) ||
                 !CGPointEqualToPoint(glass.center, material.center) ||
                 !CGAffineTransformEqualToTransform(glass.transform, material.transform) ||
                 (glass.hidden != material.hidden) ||
                 (fabs(glass.alpha - material.alpha) > 0.001) ||
                 (glass.layer.zPosition != material.layer.zPosition);
    if (dirty) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        if (glass.continuousCapsule != capsule) glass.continuousCapsule = capsule;
        if (fabs(glass.glassCornerRadius - radius) > 0.001) glass.glassCornerRadius = radius;
        if (!CGRectEqualToRect(glass.bounds, glassBounds)) glass.bounds = glassBounds;
        if (!CGPointEqualToPoint(glass.center, material.center)) glass.center = material.center;
        if (!CGAffineTransformEqualToTransform(glass.transform, material.transform)) glass.transform = material.transform;
        if (glass.hidden != material.hidden) glass.hidden = material.hidden;
        if (fabs(glass.alpha - material.alpha) > 0.001) glass.alpha = material.alpha;
        if (glass.layer.zPosition != material.layer.zPosition) glass.layer.zPosition = material.layer.zPosition;
        [CATransaction commit];
    }
    [glass ln_refreshGeometry];
    return material.layer.mask == state.transparentMask;
}

static void LNUpdateActionGlass(UIView *control) {
    if (!NSThread.isMainThread) return;
    LNActionGlassState *state = objc_getAssociatedObject(control, LNActionGlassKey);
    if (!LNBackboardIsReady()) {
        if (state) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            LNActionDetach(state);
            [CATransaction commit];
        }
        return;
    }
    if (LNUpdateActionGlassFast(control, state)) return;
    if (state.updating) return;
    LNActionKind kind = control.window ? LNActionKindForControl(control) : LNActionNone;
    UIView *material = LNActionBackground(control, kind);
    CGRect bounds = material != nil ? material.bounds : CGRectZero;
    CGFloat w = CGRectGetWidth(bounds), h = CGRectGetHeight(bounds);
    if (!isfinite(w) || !isfinite(h) || w <= 2 || h <= 2) material = nil;
    UIView *parent = material.superview;
    if (material == nil && state == nil) return;
    if (state == nil) {
        state = [LNActionGlassState new];
        objc_setAssociatedObject(control, LNActionGlassKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    state.updating = YES;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (state.material != material || material == nil) LNActionDetach(state);
    if (material != nil) {
        LNActionGlassState *previousOwner = objc_getAssociatedObject(material, LNActionMaterialOwnerKey);
        if (previousOwner && previousOwner != state) LNActionDetach(previousOwner);
        state.control = control;
        state.material = material;
        state.kind = kind;
        LNActionApplyWallpaperContrast(control, kind);
        if (!LNOwnedActionStates) LNOwnedActionStates = [NSHashTable weakObjectsHashTable];
        if (!LNOwnedActionOverlays) LNOwnedActionOverlays = [NSHashTable weakObjectsHashTable];
        [LNOwnedActionStates addObject:state];
        objc_setAssociatedObject(material, LNActionMaterialOwnerKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!state.glass) {
            state.glass = [[LNGlassPlatterView alloc] initWithFrame:CGRectZero];
            [LNOwnedActionOverlays addObject:state.glass];
            state.glass.userInteractionEnabled = NO;
            state.glass.accessibilityElementsHidden = YES;
            state.transparentMask = [CALayer layer];
        }
        LNGlassPlatterView *glass = state.glass;
        CGFloat shortSide = MIN(w, h);
        CGFloat radius = kind == LNActionQuickAction ? shortSide * 0.5 : material.layer.cornerRadius;
        if (!(radius > 0 && isfinite(radius)) && kind != LNActionClearAll)
            radius = LNActionReadRadius(control, kind == LNActionSwipe ? "cornerRadius" : "_cornerRadius");
        if (!(radius > 0 && isfinite(radius))) radius = control.layer.cornerRadius;
        if (!(radius > 0 && isfinite(radius))) radius = shortSide * (kind == LNActionToggle ? 0.5 : 0.24);
        radius = MIN(radius, shortSide * 0.5);
        state.cachedCornerRadius = radius;
        glass.continuousCapsule = (kind == LNActionQuickAction || kind == LNActionToggle ||
                                   radius >= shortSide * 0.49);
        if (fabs(glass.glassCornerRadius - radius) > 0.001) glass.glassCornerRadius = radius;
        CGRect glassBounds = CGRectMake(0, 0, w, h);
        if (!CGRectEqualToRect(glass.bounds, glassBounds)) glass.bounds = glassBounds;
        if (!CGPointEqualToPoint(glass.center, material.center)) glass.center = material.center;
        if (!CGAffineTransformEqualToTransform(glass.transform, material.transform)) glass.transform = material.transform;
        if (glass.hidden != material.hidden) glass.hidden = material.hidden;
        if (fabs(glass.alpha - material.alpha) > 0.001) glass.alpha = material.alpha;
        if (glass.layer.zPosition != material.layer.zPosition) glass.layer.zPosition = material.layer.zPosition;
        NSArray<UIView *> *siblings = parent.subviews;
        NSUInteger nativeIndex = [siblings indexOfObjectIdenticalTo:material];
        NSUInteger glassIndex = [siblings indexOfObjectIdenticalTo:glass];
        if (nativeIndex != NSNotFound && (glassIndex == NSNotFound || glassIndex + 1 != nativeIndex))
            [parent insertSubview:glass belowSubview:material];
        if (glass.superview == parent && material.layer.mask != state.transparentMask) {
            state.originalMask = material.layer.mask;
            material.layer.mask = state.transparentMask;
        }
        if (glass.superview == parent && material.layer.mask == state.transparentMask) {
            LNActionSetBackdropPaused(material, YES);
        }
        [glass ln_refreshGeometry];
        if (glass.superview == parent &&
            state.material.superview == parent &&
            material.layer.mask == state.transparentMask) state.fastPathValid = YES;
    }
    [CATransaction commit];
    state.updating = NO;
}

static void LNActionAfterMove(UIView *control) {
    if (!NSThread.isMainThread) return;
    LNActionGlassState *state = objc_getAssociatedObject(control, LNActionGlassKey);
    if (!LNBackboardIsReady()) { LNUpdateActionGlass(control); return; }
    state.fastPathValid = NO;
    if (control.window) [control setNeedsLayout];
    else LNUpdateActionGlass(control);
}

#define LN_DEFINE_ACTION_HOOKS(prefix) \
    static IMP prefix##OriginalLayout = NULL, prefix##OriginalMove = NULL; \
    static void prefix##Layout(id self, SEL cmd); \
    static void prefix##Move(id self, SEL cmd); \
    static void prefix##Layout(id self, SEL cmd) { \
        if (prefix##OriginalLayout) ((void (*)(id, SEL))prefix##OriginalLayout)(self, cmd); \
        LNUpdateActionGlass(self); \
    } \
    static void prefix##Move(id self, SEL cmd) { \
        if (prefix##OriginalMove) ((void (*)(id, SEL))prefix##OriginalMove)(self, cmd); \
        LNActionAfterMove(self); \
    }
LN_DEFINE_ACTION_HOOKS(LNSwipe)
LN_DEFINE_ACTION_HOOKS(LNToggle)
LN_DEFINE_ACTION_HOOKS(LNClearAll)
LN_DEFINE_ACTION_HOOKS(LNQuickAction)
#undef LN_DEFINE_ACTION_HOOKS

static void LNActionInstallMethod(Class cls, SEL selector, IMP replacement, IMP *original) {
    if (*original) return;
    Method method = class_getInstanceMethod(cls, selector);
    if (!method || method_getNumberOfArguments(method) != 2) return;
    char result[8] = {0};
    method_getReturnType(method, result, sizeof(result));
    if (strcmp(result, "v") != 0) return;
    IMP prior = method_getImplementation(method);
    const char *types = method_getTypeEncoding(method);
    if (!prior || prior == replacement || !types) return;
    *original = prior;
    if (!class_addMethod(cls, selector, replacement, types))
        *original = method_setImplementation(class_getInstanceMethod(cls, selector), replacement);
}

static void LNQuickSetSelected(id self, SEL cmd, BOOL value) {
    if (LNQuickOriginalSelected) ((void (*)(id, SEL, BOOL))LNQuickOriginalSelected)(self, cmd, value);
    LNUpdateActionGlass(self);
}

static void LNQuickSetHighlighted(id self, SEL cmd, BOOL value) {
    if (LNQuickOriginalHighlighted) ((void (*)(id, SEL, BOOL))LNQuickOriginalHighlighted)(self, cmd, value);
    LNUpdateActionGlass(self);
}

static void LNQuickInstallStateMethod(Class cls, SEL selector, IMP replacement, IMP *original) {
    if (*original) return;
    Method method = class_getInstanceMethod(cls, selector);
    if (!method || method_getNumberOfArguments(method) != 3) return;
    char result[8] = {0}, value[8] = {0};
    method_getReturnType(method, result, sizeof(result));
    method_getArgumentType(method, 2, value, sizeof(value));
    if (strcmp(result, "v") || strcmp(value, @encode(BOOL))) return;
    IMP prior = method_getImplementation(method);
    const char *types = method_getTypeEncoding(method);
    if (!prior || prior == replacement || !types) return;
    *original = prior;
    if (!class_addMethod(cls, selector, replacement, types))
        *original = method_setImplementation(class_getInstanceMethod(cls, selector), replacement);
}

static void LNActionInstallAvailable(unsigned retries) {
    if (!NSThread.isMainThread) return;
    const struct {
        const char *name;
        IMP layout, move;
        IMP *originalLayout, *originalMove;
    } hooks[] = {
        {"PLPlatterActionButton", (IMP)LNSwipeLayout, (IMP)LNSwipeMove, &LNSwipeOriginalLayout, &LNSwipeOriginalMove},
        {"NCToggleControl", (IMP)LNToggleLayout, (IMP)LNToggleMove, &LNToggleOriginalLayout, &LNToggleOriginalMove},
        {"NCClickInteractionPresentedControl", (IMP)LNClearAllLayout, (IMP)LNClearAllMove, &LNClearAllOriginalLayout, &LNClearAllOriginalMove},
        {"CSQuickActionsButton", (IMP)LNQuickActionLayout, (IMP)LNQuickActionMove, &LNQuickActionOriginalLayout, &LNQuickActionOriginalMove},
    };
    BOOL missing = NO;
    for (size_t i = 0; i < sizeof(hooks) / sizeof(hooks[0]); ++i) {
        Class cls = objc_lookUpClass(hooks[i].name);
        if (cls == Nil) { missing = YES; continue; }
        if (![cls isSubclassOfClass:UIControl.class]) continue;
        LNActionInstallMethod(cls, @selector(layoutSubviews), hooks[i].layout, hooks[i].originalLayout);
        LNActionInstallMethod(cls, @selector(didMoveToWindow), hooks[i].move, hooks[i].originalMove);
        if (strcmp(hooks[i].name, "CSQuickActionsButton") == 0) {
            LNQuickInstallStateMethod(cls, @selector(setSelected:), (IMP)LNQuickSetSelected, &LNQuickOriginalSelected);
            LNQuickInstallStateMethod(cls, @selector(setHighlighted:), (IMP)LNQuickSetHighlighted, &LNQuickOriginalHighlighted);
        }
    }
    if (missing && retries) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            LNActionInstallAvailable(retries - 1);
        });
    }
}

void LNRestoreAllActionGlass(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ LNRestoreAllActionGlass(); });
        return;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (LNActionGlassState *state in LNOwnedActionStates.allObjects) LNActionDetach(state);
    for (LNGlassPlatterView *glass in LNOwnedActionOverlays.allObjects) {
        [glass ln_deactivate];
        [glass removeFromSuperview];
    }
    [LNOwnedActionStates removeAllObjects];
    [LNOwnedActionOverlays removeAllObjects];
    [CATransaction commit];
}

void LNRefreshActionView(UIView *control) {
    if (!NSThread.isMainThread || !LNBackboardIsReady()) return;
    if (LNActionIsClass(control, "PLPlatterActionButton") ||
        LNActionIsClass(control, "NCToggleControl") ||
        LNActionIsClass(control, "NCClickInteractionPresentedControl") ||
        LNActionIsClass(control, "CSQuickActionsButton")) LNUpdateActionGlass(control);
}

void LNInstallActionGlassHooks(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        LNRegisterLegibilityChangeCallback(^{ LNActionOnLegibilityChanged(); });
        if (NSThread.isMainThread) LNActionInstallAvailable(12);
        else dispatch_async(dispatch_get_main_queue(), ^{ LNActionInstallAvailable(12); });
    });
}
