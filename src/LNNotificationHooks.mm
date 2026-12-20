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

static char stateKey, buttonMaterialKey, controlBackgroundKey, quickGlyphKey;
static IMP originalLayout, originalMove, originalAlpha, originalHidden;

@interface LNMaterialState : NSObject
@property(nonatomic,strong) UIView *glass;
@property(nonatomic,strong) CALayer *emptyMask;
@end
@implementation LNMaterialState
@end

@interface LNQuickGlyphState : NSObject
@property(nonatomic,weak) UIImageView *imageView;
@property(nonatomic,strong) UIColor *originalTintColor;
@property(nonatomic,strong) UIColor *appliedTintColor;
@property(nonatomic) BOOL savedTint;
@property(nonatomic,strong) UIImage *originalImage;
@property(nonatomic,strong) UIImage *templatedImage;
@end
@implementation LNQuickGlyphState
@end

// Forward declarations for all static helpers (strict C/C++ order safety).
static BOOL LNNameIs(UIView *view, const char *name);
static BOOL LNIsKindOfClassName(UIView *view, const char *name);
static UIView *LNAncestor(UIView *view, const char *name);
static UIView *LNReadView(UIView *owner, const char *name);
static UIView *LNReadIvarView(UIView *owner, const char *name);
static CGFloat LNReadRadius(UIView *owner, const char *name);
static BOOL LNIsBackgroundOnly(UIView *view, unsigned depth);
static BOOL LNIsNotificationMaterial(UIView *material);
static void LNRestore(UIView *material, LNMaterialState *state);
static UIImageView *LNFindUniqueImageView(UIView *root, UIView *excluded, unsigned depth, BOOL *ambiguous);
static UIImageView *LNQuickGlyphView(UIView *control, UIView *background);
static void LNRestoreQuickGlyph(UIView *control);
static void LNUpdateQuickGlyph(UIView *control, UIView *background, LNTone tone);
static void LNSyncBackground(UIView *material, UIView *control, BOOL roundButton);
static void LNSyncDirectMaterialsInPlatter(UIView *platter);
static UIView *LNUniqueDirectMaterial(UIView *control);
static UIView *LNQuickBackground(UIView *control);
static UIView *LNSelectButtonBackground(UIView *control, BOOL *roundButton);
static void LNUpdateButton(UIView *control);
static void LNInstall(Class cls, SEL selector, IMP hook, IMP *original);
static void LNScanViewTree(UIView *view, unsigned depth);
static void LNScanVisibleWindows(void);
static void LNExpandedSync(UIView *view);
static BOOL LNInstallPlatterHooks(void);
static BOOL LNInstallButtonHooks(void);
static void LNInstallMaterialHooks(unsigned retries);

static BOOL LNNameIs(UIView *view, const char *name) {
    return view && strcmp(object_getClassName(view), name) == 0;
}

static BOOL LNIsKindOfClassName(UIView *view, const char *name) {
    if (!view) return NO;
    Class cls = objc_lookUpClass(name);
    return cls != Nil && [view isKindOfClass:cls];
}

static UIView *LNAncestor(UIView *view, const char *name) {
    for (UIView *v = view.superview; v; v = v.superview) {
        if (LNNameIs(v, name)) return v;
    }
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

static UIView *LNReadIvarView(UIView *owner, const char *name) {
    if (!owner || !name) return nil;
    Ivar ivar = class_getInstanceVariable(object_getClass(owner), name);
    if (!ivar) return nil;
    const char *encoding = ivar_getTypeEncoding(ivar);
    if (!encoding || encoding[0] != '@') return nil;
    id found = object_getIvar(owner, ivar);
    return [found isKindOfClass:UIView.class] ? found : nil;
}

static CGFloat LNReadRadius(UIView *owner, const char *name) {
    if (!owner || !name) return 0;
    SEL selector = sel_registerName(name);
    Method method = class_getInstanceMethod(object_getClass(owner), selector);
    char encoding[8] = {};
    if (!method || method_getNumberOfArguments(method) != 2) return 0;
    method_getReturnType(method, encoding, sizeof(encoding));
    if (strcmp(encoding, @encode(CGFloat)) != 0) return 0;
    return ((CGFloat (*)(id, SEL))objc_msgSend)(owner, selector);
}

static BOOL LNIsBackgroundOnly(UIView *view, unsigned depth) {
    if ([view isKindOfClass:UIControl.class] || [view isKindOfClass:UILabel.class] ||
        [view isKindOfClass:UIImageView.class] || view.layer.contents != nil) return NO;
    if (!depth) return view.subviews.count == 0;
    for (UIView *child in view.subviews) {
        if (!LNIsBackgroundOnly(child, depth - 1)) return NO;
    }
    return YES;
}

static BOOL LNIsNotificationMaterial(UIView *material) {
    if (!LNNameIs(material, "MTMaterialView")) return NO;
    UIView *parent = material.superview;
    if (!parent) return NO;

    // Long-press expanded notification action sheet background.
    if (LNIsKindOfClassName(parent, "PLExpandedPlatterView")) {
        return material == LNReadIvarView(parent, "_actionsBackgroundView") && LNIsBackgroundOnly(material, 5);
    }

    // Standard notification cards, floating banners, Lock Screen media player,
    // Live Activities, summary/digest platters, and Lock Screen discovery cards
    // all host their direct MTMaterialView inside a PLPlatterView (or subclass).
    if (!LNIsKindOfClassName(parent, "PLPlatterView")) return NO;
    if (!LNIsBackgroundOnly(material, 5)) return NO;

    UIView *platter = parent;
    BOOL shortLook = NO, cell = NO, dimmable = NO, listView = NO;
    BOOL supplementary = NO, adjunct = NO, summary = NO, discovery = NO;
    for (UIView *v = platter; v; v = v.superview) {
        if ([v isKindOfClass:UIControl.class] ||
            LNNameIs(v, "CSPasscodeBackgroundView") ||
            LNNameIs(v, "SBLockScreenPasscodeView")) return NO;
        shortLook |= LNNameIs(v, "NCNotificationShortLookView");
        cell |= LNNameIs(v, "NCNotificationListCell");
        dimmable |= LNNameIs(v, "NCDimmableView");
        listView |= LNNameIs(v, "NCNotificationListView");
        supplementary |= LNNameIs(v, "NCNotificationListSupplementaryHostingView");
        adjunct |= LNNameIs(v, "CSAdjunctItemView");
        summary |= LNIsKindOfClassName(v, "NCNotificationSummaryPlatterView") ||
                   LNIsKindOfClassName(v, "NCDigestSummaryPlatterView") ||
                   LNNameIs(v, "NCNotificationSummaryPlatterContainingView");
        discovery |= LNIsKindOfClassName(v, "PLPlatterDiscoveryView");
    }
    if (shortLook && (cell || dimmable || listView)) return YES;
    if (shortLook) return YES;
    if (adjunct || summary) return YES;
    if (supplementary && (cell || listView)) return YES;
    if (discovery && (cell || listView)) return YES;
    return listView;
}

static void LNRestore(UIView *material, LNMaterialState *state) {
    if (!state) return;
    objc_setAssociatedObject(material, &stateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (material.layer.mask == state.emptyMask) material.layer.mask = nil;
    [state.glass removeFromSuperview];
}

static UIImageView *LNFindUniqueImageView(UIView *root, UIView *excluded, unsigned depth, BOOL *ambiguous) {
    if (!root || root == excluded || *ambiguous) return nil;
    UIImageView *match = nil;
    for (UIView *child in root.subviews) {
        if (child == excluded) continue;
        UIImageView *found = nil;
        if ([child isKindOfClass:UIImageView.class]) {
            found = (UIImageView *)child;
        } else if (depth > 0) {
            found = LNFindUniqueImageView(child, excluded, depth - 1, ambiguous);
        }
        if (*ambiguous) return nil;
        if (found) {
            if (match && match != found) { *ambiguous = YES; return nil; }
            match = found;
        }
    }
    return match;
}

static UIImageView *LNQuickGlyphView(UIView *control, UIView *background) {
    UIView *ivarView = LNReadIvarView(control, "_contentView");
    if ([ivarView isKindOfClass:UIImageView.class] && ivarView != background) {
        return (UIImageView *)ivarView;
    }
    BOOL ambiguous = NO;
    return LNFindUniqueImageView(control, background, 2, &ambiguous);
}

static void LNRestoreQuickGlyph(UIView *control) {
    if (!control) return;
    LNQuickGlyphState *gstate = objc_getAssociatedObject(control, &quickGlyphKey);
    if (!gstate) return;
    UIImageView *glyph = gstate.imageView;
    if (glyph) {
        if (gstate.originalImage && glyph.image == gstate.templatedImage) {
            glyph.image = gstate.originalImage;
        }
        if (gstate.savedTint && gstate.appliedTintColor && [glyph.tintColor isEqual:gstate.appliedTintColor]) {
            glyph.tintColor = gstate.originalTintColor;
        }
    }
    objc_setAssociatedObject(control, &quickGlyphKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void LNUpdateQuickGlyph(UIView *control, UIView *background, LNTone tone) {
    if (!LNNameIs(control, "CSQuickActionsButton")) return;
    const BOOL isDark = control.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    const BOOL wantDarkGlyph = (tone == LNQuickIdle) && !isDark;
    if (!wantDarkGlyph) {
        LNRestoreQuickGlyph(control);
        return;
    }
    UIImageView *glyph = LNQuickGlyphView(control, background);
    if (!glyph) {
        LNRestoreQuickGlyph(control);
        return;
    }
    LNQuickGlyphState *gstate = objc_getAssociatedObject(control, &quickGlyphKey);
    if (gstate && gstate.imageView != glyph) {
        LNRestoreQuickGlyph(control);
        gstate = nil;
    }
    if (!gstate) {
        gstate = [LNQuickGlyphState new];
        gstate.imageView = glyph;
        gstate.originalTintColor = glyph.tintColor;
        gstate.savedTint = YES;
        objc_setAssociatedObject(control, &quickGlyphKey, gstate, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (glyph.image && glyph.image != gstate.templatedImage &&
        glyph.image.renderingMode != UIImageRenderingModeAlwaysTemplate) {
        gstate.originalImage = glyph.image;
        gstate.templatedImage = [glyph.image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        glyph.image = gstate.templatedImage;
    }
    UIColor *darkInk = [UIColor colorWithWhite:0.12 alpha:0.92];
    gstate.appliedTintColor = darkInk;
    if (![glyph.tintColor isEqual:darkInk]) glyph.tintColor = darkInk;
}

static void LNSyncBackground(UIView *material, UIView *control, BOOL roundButton) {
    if (!NSThread.isMainThread) return;
    LNMaterialState *state = objc_getAssociatedObject(material, &stateKey);
    UIView *parent = material.superview;
    CGRect bounds = material.bounds;
    if (!parent || !material.window || !isfinite(bounds.size.width) || !isfinite(bounds.size.height) ||
        bounds.size.height <= 2 || bounds.size.width <= 2 ||
        (!control && !LNIsNotificationMaterial(material)) ||
        (material.layer.mask && material.layer.mask != state.emptyMask)) {
        LNRestore(material, state);
        if (control) LNRestoreQuickGlyph(control);
        return;
    }
    CALayer *shape = material.layer;
    BOOL continuous = [shape.cornerCurve isEqualToString:kCACornerCurveContinuous];
    if (shape.cornerRadius <= 0 && parent.layer.cornerRadius > 0 &&
        fabs(material.frame.size.width - parent.bounds.size.width) <= 1.0 &&
        fabs(material.frame.size.height - parent.bounds.size.height) <= 1.0 &&
        CGAffineTransformIsIdentity(material.transform)) {
        shape = parent.layer;
        continuous = [shape.cornerCurve isEqualToString:kCACornerCurveContinuous];
    }
    CGFloat nativeRadius = shape.cornerRadius;
    if (!control && nativeRadius <= 0 && LNIsKindOfClassName(parent, "PLPlatterView")) {
        CGFloat platterContinuous = LNReadRadius(parent, "_continuousCornerRadius");
        if (platterContinuous > 0) {
            nativeRadius = platterContinuous;
            continuous = YES;
        } else {
            nativeRadius = LNReadRadius(parent, "cornerRadius");
        }
    }
    if (control && nativeRadius <= 0) {
        const char *radiusSelector = LNNameIs(control, "PLPlatterActionButton") ? "cornerRadius" : "_cornerRadius";
        nativeRadius = LNReadRadius(control, radiusSelector);
        if (nativeRadius <= 0 && control.layer.cornerRadius > 0) {
            shape = control.layer;
            nativeRadius = shape.cornerRadius;
            continuous = [shape.cornerCurve isEqualToString:kCACornerCurveContinuous];
        }
        if (nativeRadius <= 0 && roundButton) {
            nativeRadius = fmin(bounds.size.width, bounds.size.height) * 0.5;
        }
    }
    if (!isfinite(nativeRadius) || nativeRadius <= 0 ||
        shape.maskedCorners != (kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner | kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner)) {
        LNRestore(material, state);
        if (control) LNRestoreQuickGlyph(control);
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
    LNSetGlassPlatterRadius((__bridge void *)glass, nativeRadius, continuous ? 1 : 0);
    LNTone tone = LNStandard;
    if ((LNNameIs(control, "CSQuickActionsButton") || LNNameIs(control, "CSFocusActivityIndicator")) &&
        [control isKindOfClass:UIControl.class]) {
        tone = [(UIControl *)control isSelected] ? LNQuickSelected : LNQuickIdle;
    }
    LNSetGlassPlatterTone((__bridge void *)glass, tone);
    if (glass.layer.zPosition != material.layer.zPosition) glass.layer.zPosition = material.layer.zPosition;
    if (glass.alpha != material.alpha) glass.alpha = material.alpha;
    if (glass.hidden != material.hidden) glass.hidden = material.hidden;
    NSArray<UIView *> *siblings = parent.subviews;
    NSUInteger nativeIndex = [siblings indexOfObjectIdenticalTo:material];
    NSUInteger glassIndex = [siblings indexOfObjectIdenticalTo:glass];
    if (nativeIndex == NSNotFound) {
        LNRestore(material, state);
        if (control) LNRestoreQuickGlyph(control);
        return;
    }
    if (glassIndex == NSNotFound || glassIndex + 1 != nativeIndex) [parent insertSubview:glass belowSubview:material];
    if (glass.superview == parent && !material.layer.mask) material.layer.mask = state.emptyMask;
    if (control) LNUpdateQuickGlyph(control, material, tone);
}

static void LNSyncDirectMaterialsInPlatter(UIView *platter) {
    if (!NSThread.isMainThread || !platter || !platter.window) return;
    for (UIView *child in platter.subviews) {
        if (LNNameIs(child, "MTMaterialView") && LNIsNotificationMaterial(child)) {
            LNSyncBackground(child, nil, NO);
        }
    }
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
    UIView *ivarBg = LNReadIvarView(control, "_backgroundEffectView");
    if (ivarBg && ([ivarBg isKindOfClass:UIVisualEffectView.class] || LNNameIs(ivarBg, "MTMaterialView")) &&
        LNIsBackgroundOnly(ivarBg, 5)) {
        return ivarBg;
    }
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
        BOOL named = [key isEqualToString:@"flashlight-orb-button"] || [key isEqualToString:@"camera-orb-button"];
        if (!LNAncestor(control, "CSQuickActionsView") || (key.length > 0 && !named)) return nil;
        *roundButton = YES;
        return LNQuickBackground(control);
    }
    if (LNNameIs(control, "CSFocusActivityIndicator")) {
        if (!LNAncestor(control, "CSFocusActivityView")) return nil;
        *roundButton = YES;
        return LNQuickBackground(control);
    }
    UIView *candidate = nil;
    if (LNNameIs(control, "PLPlatterActionButton")) {
        UIView *buttons = LNAncestor(control, "PLPlatterActionButtonsView");
        UIView *presenter = LNAncestor(buttons, "PLActionButtonsPresentingView");
        if (!buttons || (!LNAncestor(presenter, "NCNotificationListCell") && !LNAncestor(buttons, "NCNotificationListView"))) return nil;
        candidate = LNReadView(control, "backgroundView");
    } else if (LNNameIs(control, "NCClickInteractionPresentedControl")) {
        BOOL isClearAll = [control.accessibilityIdentifier isEqualToString:@"clear-all-button"];
        BOOL inPortal = LNAncestor(control, "NCClickInteractionPortalView") != nil ||
                        LNAncestor(control, "NCNotificationListView") != nil ||
                        LNAncestor(control, "NCNotificationListSectionHeaderView") != nil ||
                        LNAncestor(control, "NCNotificationSummaryExpandedHeaderView") != nil;
        if (!isClearAll && !inPortal) return nil;
        *roundButton = YES;
    } else if (LNNameIs(control, "NCToggleControl")) {
        UIView *pair = LNAncestor(control, "NCToggleControlPair");
        UIView *group = LNAncestor(pair, "NCNotificationListCoalescingControlsView");
        UIView *section = LNAncestor(control, "NCNotificationListSectionHeaderView");
        UIView *summaryHeader = LNAncestor(control, "NCNotificationSummaryExpandedHeaderView");
        UIView *secClear = section ? (LNReadView(section, "clearButton") ?: LNReadIvarView(section, "_clearButton")) : nil;
        UIView *secCollapse = section ? (LNReadView(section, "collapseButton") ?: LNReadIvarView(section, "_collapseButton")) : nil;
        BOOL inSection = section && (secClear == control || secCollapse == control || (secClear == nil && secCollapse == nil));
        if (!LNAncestor(group, "NCNotificationListView") && !inSection && !summaryHeader) return nil;
        *roundButton = YES;
    } else if (LNNameIs(control, "PLGlyphControl")) {
        UIView *expanded = LNAncestor(control, "PLExpandedPlatterView");
        UIView *summaryHeader = LNAncestor(control, "NCNotificationSummaryExpandedHeaderView");
        BOOL isDismiss = expanded && (LNReadView(expanded, "dismissControl") == control ||
                                      LNAncestor(control, "PLExpandedPlatterPresentationView") != nil);
        BOOL isSummaryCollapse = summaryHeader && (LNReadIvarView(summaryHeader, "_collapseControl") == control);
        if (!isDismiss && !isSummaryCollapse) return nil;
        *roundButton = YES;
    } else { return nil; }
    if (!candidate) candidate = LNReadView(control, "backgroundMaterialView");
    if (!candidate) candidate = LNReadView(control, "_backgroundMaterialView");
    if (!candidate) candidate = LNUniqueDirectMaterial(control);
    if (!LNNameIs(candidate, "MTMaterialView") || candidate.superview != control || !LNIsBackgroundOnly(candidate, 5)) return nil;
    return candidate;
}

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
    } else {
        LNRestoreQuickGlyph(control);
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
LN_BUTTON_HOOKS(LNFocus)
#undef LN_BUTTON_HOOKS

static IMP LNGlyphLayoutOriginal, LNGlyphMoveOriginal;
static void LNGlyphLayout(UIView *view, SEL cmd) {
    ((void (*)(UIView *, SEL))LNGlyphLayoutOriginal)(view, cmd);
    if (LNNameIs(view, "PLGlyphControl")) LNUpdateButton(view);
}
static void LNGlyphMove(UIView *view, SEL cmd) {
    ((void (*)(UIView *, SEL))LNGlyphMoveOriginal)(view, cmd);
    if (LNNameIs(view, "PLGlyphControl")) LNUpdateButton(view);
}

static IMP quickHighlighted, quickSelected, quickEnabled, quickUpdateStyle, quickTraitChanged;
static void LNQuickHighlight(UIView *view, SEL cmd, BOOL value) {
    ((void (*)(UIView *, SEL, BOOL))quickHighlighted)(view, cmd, value);
    LNUpdateButton(view);
}
static void LNQuickSelect(UIView *view, SEL cmd, BOOL value) {
    ((void (*)(UIView *, SEL, BOOL))quickSelected)(view, cmd, value);
    LNUpdateButton(view);
}
static void LNQuickEnabled(UIView *view, SEL cmd, BOOL value) {
    ((void (*)(UIView *, SEL, BOOL))quickEnabled)(view, cmd, value);
    LNUpdateButton(view);
}
static void LNQuickUpdateStyle(UIView *view, SEL cmd) {
    ((void (*)(UIView *, SEL))quickUpdateStyle)(view, cmd);
    LNUpdateButton(view);
}
static void LNQuickTraitChanged(UIView *view, SEL cmd, UITraitCollection *previous) {
    ((void (*)(UIView *, SEL, UITraitCollection *))quickTraitChanged)(view, cmd, previous);
    LNUpdateButton(view);
}

static IMP focusHighlighted, focusSelected, focusEnabled, focusUpdateStyle;
static void LNFocusHighlight(UIView *view, SEL cmd, BOOL value) {
    ((void (*)(UIView *, SEL, BOOL))focusHighlighted)(view, cmd, value);
    LNUpdateButton(view);
}
static void LNFocusSelect(UIView *view, SEL cmd, BOOL value) {
    ((void (*)(UIView *, SEL, BOOL))focusSelected)(view, cmd, value);
    LNUpdateButton(view);
}
static void LNFocusEnabled(UIView *view, SEL cmd, BOOL value) {
    ((void (*)(UIView *, SEL, BOOL))focusEnabled)(view, cmd, value);
    LNUpdateButton(view);
}
static void LNFocusUpdateStyle(UIView *view, SEL cmd) {
    ((void (*)(UIView *, SEL))focusUpdateStyle)(view, cmd);
    LNUpdateButton(view);
}

static IMP platterLayoutOriginal, platterMoveOriginal;
static void LNPlatterLayout(UIView *view, SEL cmd) {
    ((void (*)(UIView *, SEL))platterLayoutOriginal)(view, cmd);
    LNSyncDirectMaterialsInPlatter(view);
}
static void LNPlatterMove(UIView *view, SEL cmd) {
    ((void (*)(UIView *, SEL))platterMoveOriginal)(view, cmd);
    LNSyncDirectMaterialsInPlatter(view);
}

static IMP adjunctLayoutOriginal, adjunctMoveOriginal;
static void LNAdjunctLayout(UIView *view, SEL cmd) {
    ((void (*)(UIView *, SEL))adjunctLayoutOriginal)(view, cmd);
    LNSyncDirectMaterialsInPlatter(LNReadView(view, "platterView"));
}
static void LNAdjunctMove(UIView *view, SEL cmd) {
    ((void (*)(UIView *, SEL))adjunctMoveOriginal)(view, cmd);
    LNSyncDirectMaterialsInPlatter(LNReadView(view, "platterView"));
}

static IMP suppLayoutOriginal, suppMoveOriginal;
static void LNSuppLayout(UIView *view, SEL cmd) {
    ((void (*)(UIView *, SEL))suppLayoutOriginal)(view, cmd);
    LNSyncDirectMaterialsInPlatter(LNReadView(view, "platterView"));
}
static void LNSuppMove(UIView *view, SEL cmd) {
    ((void (*)(UIView *, SEL))suppMoveOriginal)(view, cmd);
    LNSyncDirectMaterialsInPlatter(LNReadView(view, "platterView"));
}

static IMP expandedLayoutOriginal, expandedMoveOriginal;
static void LNExpandedSync(UIView *view) {
    if (!NSThread.isMainThread || !view.window) return;
    UIView *actionsBg = LNReadIvarView(view, "_actionsBackgroundView");
    if (actionsBg && LNIsNotificationMaterial(actionsBg)) LNSyncBackground(actionsBg, nil, NO);
    UIView *dismiss = LNReadView(view, "dismissControl");
    if (dismiss) LNUpdateButton(dismiss);
}
static void LNExpandedLayout(UIView *view, SEL cmd) {
    ((void (*)(UIView *, SEL))expandedLayoutOriginal)(view, cmd);
    LNExpandedSync(view);
}
static void LNExpandedMove(UIView *view, SEL cmd) {
    ((void (*)(UIView *, SEL))expandedMoveOriginal)(view, cmd);
    LNExpandedSync(view);
}

static BOOL LNInstallPlatterHooks(void) {
    const struct {
        const char *name;
        IMP layout, move;
        IMP *originalLayout, *originalMove;
    } routes[] = {
        {"PLPlatterView", (IMP)LNPlatterLayout, (IMP)LNPlatterMove, &platterLayoutOriginal, &platterMoveOriginal},
        {"CSAdjunctItemView", (IMP)LNAdjunctLayout, (IMP)LNAdjunctMove, &adjunctLayoutOriginal, &adjunctMoveOriginal},
        {"NCNotificationListSupplementaryHostingView", (IMP)LNSuppLayout, (IMP)LNSuppMove, &suppLayoutOriginal, &suppMoveOriginal},
        {"PLExpandedPlatterView", (IMP)LNExpandedLayout, (IMP)LNExpandedMove, &expandedLayoutOriginal, &expandedMoveOriginal},
    };
    BOOL ready = YES;
    for (const auto &route : routes) {
        Class cls = objc_lookUpClass(route.name);
        if (!cls) { ready = NO; continue; }
        LNInstall(cls, @selector(layoutSubviews), route.layout, route.originalLayout);
        LNInstall(cls, @selector(didMoveToWindow), route.move, route.originalMove);
    }
    return ready;
}

static BOOL LNInstallButtonHooks(void) {
    const struct {
        const char *name;
        IMP layout, move;
        IMP *originalLayout, *originalMove;
    } routes[] = {
        {"PLPlatterActionButton", (IMP)LNSwipeLayout, (IMP)LNSwipeMove, &LNSwipeLayoutOriginal, &LNSwipeMoveOriginal},
        {"NCClickInteractionPresentedControl", (IMP)LNClearLayout, (IMP)LNClearMove, &LNClearLayoutOriginal, &LNClearMoveOriginal},
        {"PLGlyphControl", (IMP)LNGlyphLayout, (IMP)LNGlyphMove, &LNGlyphLayoutOriginal, &LNGlyphMoveOriginal},
        {"NCToggleControl", (IMP)LNToggleLayout, (IMP)LNToggleMove, &LNToggleLayoutOriginal, &LNToggleMoveOriginal},
        {"CSQuickActionsButton", (IMP)LNQuickLayout, (IMP)LNQuickMove, &LNQuickLayoutOriginal, &LNQuickMoveOriginal},
        {"CSFocusActivityIndicator", (IMP)LNFocusLayout, (IMP)LNFocusMove, &LNFocusLayoutOriginal, &LNFocusMoveOriginal},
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
            LNInstall(cls, @selector(setEnabled:), (IMP)LNQuickEnabled, &quickEnabled);
            LNInstall(cls, sel_registerName("_updateStyle"), (IMP)LNQuickUpdateStyle, &quickUpdateStyle);
            LNInstall(cls, sel_registerName("traitCollectionDidChange:"), (IMP)LNQuickTraitChanged, &quickTraitChanged);
        } else if (!strcmp(route.name, "CSFocusActivityIndicator")) {
            LNInstall(cls, @selector(setHighlighted:), (IMP)LNFocusHighlight, &focusHighlighted);
            LNInstall(cls, @selector(setSelected:), (IMP)LNFocusSelect, &focusSelected);
            LNInstall(cls, @selector(setEnabled:), (IMP)LNFocusEnabled, &focusEnabled);
            LNInstall(cls, sel_registerName("_updateStyle"), (IMP)LNFocusUpdateStyle, &focusUpdateStyle);
        }
    }
    return ready;
}

static void LNScanViewTree(UIView *view, unsigned depth) {
    if (!view || depth > 24) return;
    if (LNNameIs(view, "CSQuickActionsButton") ||
        LNNameIs(view, "CSFocusActivityIndicator") ||
        LNNameIs(view, "PLPlatterActionButton") ||
        LNNameIs(view, "NCClickInteractionPresentedControl") ||
        LNNameIs(view, "NCToggleControl") ||
        LNNameIs(view, "PLGlyphControl")) {
        LNUpdateButton(view);
    } else if (LNNameIs(view, "MTMaterialView") && LNIsNotificationMaterial(view)) {
        LNSyncBackground(view, nil, NO);
    }
    for (UIView *child in view.subviews) {
        LNScanViewTree(child, depth + 1);
    }
}

static void LNScanVisibleWindows(void) {
    if (!NSThread.isMainThread) return;
    UIApplication *app = UIApplication.sharedApplication;
    if (!app) return;
    for (UIScene *scene in app.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        for (UIWindow *window in windowScene.windows) {
            if (!window.hidden && window.alpha > 0.01) LNScanViewTree(window, 0);
        }
    }
}

static void LNInstallMaterialHooks(unsigned retries) {
    Class cls = objc_lookUpClass("MTMaterialView");
    BOOL plattersReady = LNInstallPlatterHooks();
    BOOL buttonsReady = LNInstallButtonHooks();
    if ((!cls || !plattersReady || !buttonsReady) && retries)
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ LNInstallMaterialHooks(retries - 1); });
    if (cls) {
        LNInstall(cls, @selector(layoutSubviews), (IMP)LNLayout, &originalLayout);
        LNInstall(cls, @selector(didMoveToWindow), (IMP)LNMove, &originalMove);
        LNInstall(cls, @selector(setAlpha:), (IMP)LNAlpha, &originalAlpha);
        LNInstall(cls, @selector(setHidden:), (IMP)LNHidden, &originalHidden);
    }
    LNScanVisibleWindows();
}

__attribute__((constructor)) static void LNInit(void) {
    @autoreleasepool {
        if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.springboard"]) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            LNInstallMaterialHooks(8);
            [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                            object:nil
                                                             queue:NSOperationQueue.mainQueue
                                                        usingBlock:^(__unused NSNotification *note) {
                LNInstallMaterialHooks(2);
            }];
        });
    }
}
