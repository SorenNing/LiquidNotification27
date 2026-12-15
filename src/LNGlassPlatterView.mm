#import "LNGlassPlatterView.h"
#import "LNNotificationIPC.h"
#import "LNNotificationPrefs.h"
#include "LNNotificationSlots.h"
#include "LNBannerRimMath.h"
#include <stdlib.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <notify.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

@class LNGlassBinding;
@class LNBackdropView;

@interface LNGlassPlatterView (LNPrefsInternal)
- (void)ln_applyShadowPrefs;
- (void)ln_reloadPrefs;
- (void)ln_updateBannerWithBounds:(CGRect)bounds radius:(CGFloat)radius dark:(BOOL)dark;
@end

static bool LNUsedSlots[LN_NOTIF_MAX_SLOTS] = {};
static char LNLayerBindingKey;
static LNNotificationPrefs LNFrontPrefs;
static BOOL LNFrontPrefsLoaded = NO;

static IMP LNOriginalFilters = NULL;
static IMP LNOriginalEnabled = NULL;
static IMP LNOriginalScale = NULL;
static IMP LNOriginalIgnoresScreenClip = NULL;
static IMP LNOriginalMarginWidth = NULL;
static IMP LNOriginalZoom = NULL;
static IMP LNOriginalAllowsInPlace = NULL;
static IMP LNOriginalReducesCaptureBitDepth = NULL;
static IMP LNOriginalGroupName = NULL;
static IMP LNOriginalGroupNamespace = NULL;
static IMP LNOriginalUsesGlobalGroupNamespace = NULL;

static int LNReadyToken = -1;
static BOOL LNReadyChecked = NO;
static uint64_t LNReadyCachedValue = LN_NOTIF_READY_OFF;
static NSMutableArray<dispatch_block_t> *LNStateCallbacks = nil;
static NSMutableArray<dispatch_block_t> *LNLegibilityCallbacks = nil;
static NSInteger LNWallpaperLegibilityCached = 0;
static const void *LNOrigOverrideStyleKey = &LNOrigOverrideStyleKey;
static NSHashTable<LNGlassPlatterView *> *LNLiveViews = nil;

// Forward declarations for all static helpers
static Class LNBackdropLayerClass(void);
static Class LNFilterClass(void);
static SEL LNTypeSelector(void);
static SEL LNFilterWithTypeSelector(void);
static SEL LNGroupNameSelector(void);
static BOOL LNCheckMethodSignature(Method method, unsigned argCount);
static LNGlassBinding *LNAssociatedBinding(id object);
static void LNSetWeakBinding(id object, LNGlassBinding *binding);
static void LNSetIfChanged(CALayer *layer, NSString *key, id value);
static BOOL LNHasOwnFilters(NSArray *filters);
static BOOL LNApplyBackdropFilter(LNGlassBinding *binding, NSString *name, BOOL probe);
static void LNReleaseSlotDeferred(uint32_t slot, int token);
static void LNSetFiltersHook(CALayer *layer, SEL cmd, NSArray *filters);
static void LNSetEnabledHook(CALayer *layer, SEL cmd, BOOL enabled);
static void LNSetScaleHook(CALayer *layer, SEL cmd, double scale);
static void LNSetIgnoresScreenClipHook(CALayer *layer, SEL cmd, BOOL ignores);
static void LNSetMarginWidthHook(CALayer *layer, SEL cmd, double width);
static void LNSetZoomHook(CALayer *layer, SEL cmd, double zoom);
static void LNSetAllowsInPlaceHook(CALayer *layer, SEL cmd, BOOL allows);
static void LNSetReducesCaptureBitDepthHook(CALayer *layer, SEL cmd, BOOL reduces);
static void LNSetGroupNameHook(CALayer *layer, SEL cmd, NSString *name);
static void LNSetGroupNamespaceHook(CALayer *layer, SEL cmd, NSString *ns);
static void LNSetUsesGlobalGroupNamespaceHook(CALayer *layer, SEL cmd, BOOL usesGlobal);
static void LNInstallBackdropLayerHooks(void);
static void LNRefreshReadyStateFromNotify(void);
static void LNBackboardStateDarwinCallback(CFNotificationCenterRef center, void *observer,
                                           CFStringRef name, const void *object,
                                           CFDictionaryRef userInfo);
static void LNPrefsChangedDarwinCallback(CFNotificationCenterRef center, void *observer,
                                         CFStringRef name, const void *object,
                                         CFDictionaryRef userInfo);
static void LNEnsureBackboardObserver(void);
static NSInteger LNParseLegibilitySettings(id settings);

static Class LNBackdropLayerClass(void) {
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cls = NSClassFromString(@"CABackdropLayer"); });
    return cls;
}

static Class LNFilterClass(void) {
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cls = NSClassFromString(@"CAFilter"); });
    return cls;
}

static SEL LNTypeSelector(void) {
    static SEL sel;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ sel = NSSelectorFromString(@"type"); });
    return sel;
}

static SEL LNFilterWithTypeSelector(void) {
    static SEL sel;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ sel = NSSelectorFromString(@"filterWithType:"); });
    return sel;
}

static SEL LNGroupNameSelector(void) {
    static SEL sel;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ sel = NSSelectorFromString(@"groupName"); });
    return sel;
}

static BOOL LNCheckMethodSignature(Method method, unsigned argCount) {
    if (!method || method_getNumberOfArguments(method) != argCount) return NO;
    char ret[8] = {0};
    method_getReturnType(method, ret, sizeof(ret));
    return strcmp(ret, "v") == 0;
}

@interface LNBackdropView : UIView
@end

@implementation LNBackdropView
+ (Class)layerClass {
    return LNBackdropLayerClass() ?: CALayer.class;
}
@end

@interface LNGlassBinding : NSObject
@property(nonatomic) uint32_t slot;
@property(nonatomic) BOOL hasSlot;
@property(nonatomic) int token;
@property(nonatomic) uint64_t packed;
@property(nonatomic) uint8_t variant;
@property(nonatomic) uint8_t appliedVariant;
@property(nonatomic) BOOL appliedIsDark;
@property(nonatomic) BOOL active;
@property(nonatomic) BOOL needsConfigSync;
@property(nonatomic) BOOL probe;
@property(nonatomic) BOOL applying;
@property(nonatomic, weak) CALayer *backdrop;
@property(nonatomic, copy) NSString *filterName;
@property(nonatomic, copy) NSString *groupName;
@property(nonatomic, copy) NSString *notifyKey;
@property(nonatomic, strong) id cachedFilter;
@end

@implementation LNGlassBinding
- (instancetype)init {
    self = [super init];
    if (self) {
        _token = -1;
        _needsConfigSync = YES;
    }
    return self;
}
@end

@interface LNWeakBindingBox : NSObject
@property(nonatomic, weak) LNGlassBinding *binding;
@end

@implementation LNWeakBindingBox
@end

static LNGlassBinding *LNAssociatedBinding(id object) {
    if (!object) return nil;
    return ((LNWeakBindingBox *)objc_getAssociatedObject(object, &LNLayerBindingKey)).binding;
}

static void LNSetWeakBinding(id object, LNGlassBinding *binding) {
    if (!object) return;
    LNWeakBindingBox *box = nil;
    if (binding) {
        box = [LNWeakBindingBox new];
        box.binding = binding;
    }
    objc_setAssociatedObject(object, &LNLayerBindingKey, box, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void LNSetIfChanged(CALayer *layer, NSString *key, id value) {
    @try {
        id current = [layer valueForKey:key];
        if (current == value) return;
        if (current && value && [current isEqual:value]) return;
        [layer setValue:value forKey:key];
    } @catch (__unused NSException *exception) {}
}

static BOOL LNHasOwnFilters(NSArray *filters) {
    if (filters.count != 1) return NO;
    @try {
        id type = [filters.firstObject valueForKey:@"type"];
        return [type isKindOfClass:NSString.class] && [type hasPrefix:@LN_NOTIF_FILTER_PREFIX];
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

static BOOL LNApplyBackdropFilter(LNGlassBinding *binding, NSString *name, BOOL probe) {
    CALayer *layer = binding.backdrop;
    if (!layer || binding.applying || !name) return NO;

    // Steady-state fast path: skip CATransaction and KVC queries when active
    // filter identity and isolated groupName remain intact.
    if (binding.active && !binding.needsConfigSync && binding.probe == probe &&
        binding.cachedFilter && [binding.filterName isEqualToString:name]) {
        NSArray *existingFilters = layer.filters;
        BOOL filterIntact = existingFilters.count == 1 && existingFilters.firstObject == binding.cachedFilter;
        BOOL groupIntact = YES;
        SEL groupSel = LNGroupNameSelector();
        if ([layer respondsToSelector:groupSel]) {
            id currentGroup = ((id (*)(id, SEL))objc_msgSend)(layer, groupSel);
            groupIntact = [currentGroup isKindOfClass:NSString.class] &&
                [currentGroup isEqualToString:binding.groupName];
        } else {
            @try {
                id currentGroup = [layer valueForKey:@"groupName"];
                groupIntact = [currentGroup isKindOfClass:NSString.class] &&
                    [currentGroup isEqualToString:binding.groupName];
            } @catch (__unused NSException *exception) {}
        }
        if (filterIntact && groupIntact) return YES;
        if (!groupIntact) binding.needsConfigSync = YES;
    }

    binding.applying = YES;
    BOOL success = NO;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    @try {
        if (binding.needsConfigSync) {
            LNSetIfChanged(layer, @"enabled", @YES);
            // 0.1.2 low-power backdrop capture: scale=0.5 (4x fewer shaded/captured pixels;
            // CoreAnimation masksToBounds continuous corners & foreground text stay native @3x)
            // + reducesCaptureBitDepth=@YES (32-bit BGRA8Unorm, halving memory bandwidth again).
            LNSetIfChanged(layer, @"scale", @0.5);
            // Keep ignoresScreenClip = NO so QuartzCore hardware-clips offscreen
            // screen edges instead of feeding (0,0,0) black pixels into inward refraction.
            LNSetIfChanged(layer, @"ignoresScreenClip", @NO);
            LNSetIfChanged(layer, @"marginWidth", @0);
            LNSetIfChanged(layer, @"zoom", @0);
            LNSetIfChanged(layer, @"allowsInPlaceFiltering", @NO);
            LNSetIfChanged(layer, @"reducesCaptureBitDepth", @YES);
            LNSetIfChanged(layer, @"zoomEnabled", @NO);
            LNSetIfChanged(layer, @"usesGlobalGroupNamespace", @NO);
            LNSetIfChanged(layer, @"layerUsesCoreImageFilters", @NO);
            LNSetIfChanged(layer, @"windowServerAware", @NO);
            LNSetIfChanged(layer, @"groupName", binding.groupName);
            LNSetIfChanged(layer, @"groupNamespace", @"com.ning.liquidnotification.glass");
        }
        NSArray *filters = layer.filters;
        id current = filters.count == 1 ? filters.firstObject : nil;
        SEL typeSel = LNTypeSelector();
        BOOL matches = binding.probe == probe &&
            ((binding.cachedFilter && current == binding.cachedFilter) ||
             ([current respondsToSelector:typeSel] &&
              [((id (*)(id, SEL))objc_msgSend)(current, typeSel) isEqualToString:name]));
        if (!matches) {
            Class cls = LNFilterClass();
            SEL filterSel = LNFilterWithTypeSelector();
            id filter = [cls respondsToSelector:filterSel]
                ? ((id (*)(id, SEL, id))objc_msgSend)(cls, filterSel, name)
                : nil;
            if (filter) {
                if (probe) [filter setValue:@0.01 forKey:@"inputRadius"];
                layer.filters = @[filter];
                binding.cachedFilter = filter;
                matches = YES;
            }
        } else if (!binding.cachedFilter && current) {
            binding.cachedFilter = current;
        }
        if (matches) {
            binding.filterName = name;
            binding.probe = probe;
            binding.active = YES;
            binding.needsConfigSync = NO;
            success = YES;
        }
    } @catch (__unused NSException *exception) {
    } @finally {
        [CATransaction commit];
        binding.applying = NO;
    }
    return success;
}

static void LNReleaseSlotDeferred(uint32_t slot, int token) {
    // Wait until the layer-removal CA transaction commits before recycling the slot.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (token >= 0) {
            notify_set_state(token, 0ULL);
            notify_cancel(token);
        }
        LNNotificationReleaseSlot(LNUsedSlots, LN_NOTIF_MAX_SLOTS, slot);
    });
}

static void LNSetFiltersHook(CALayer *layer, SEL cmd, NSArray *filters) {
    LNGlassBinding *binding = LNAssociatedBinding(layer);
    if (NSThread.isMainThread && binding.active && !binding.applying &&
        binding.backdrop == layer && !LNHasOwnFilters(filters)) {
        return;
    }
    if (LNOriginalFilters) ((void (*)(id, SEL, id))LNOriginalFilters)(layer, cmd, filters);
}

static void LNSetEnabledHook(CALayer *layer, SEL cmd, BOOL enabled) {
    LNGlassBinding *binding = LNAssociatedBinding(layer);
    if (binding.active && !binding.applying && binding.backdrop == layer) {
        if (LNOriginalEnabled) ((void (*)(id, SEL, BOOL))LNOriginalEnabled)(layer, cmd, YES);
        return;
    }
    if (LNOriginalEnabled) ((void (*)(id, SEL, BOOL))LNOriginalEnabled)(layer, cmd, enabled);
}

static void LNSetScaleHook(CALayer *layer, SEL cmd, double scale) {
    LNGlassBinding *binding = LNAssociatedBinding(layer);
    if (binding.active && !binding.applying && binding.backdrop == layer) {
        if (LNOriginalScale) ((void (*)(id, SEL, double))LNOriginalScale)(layer, cmd, 0.5);
        return;
    }
    if (LNOriginalScale) ((void (*)(id, SEL, double))LNOriginalScale)(layer, cmd, scale);
}

static void LNSetIgnoresScreenClipHook(CALayer *layer, SEL cmd, BOOL ignores) {
    LNGlassBinding *binding = LNAssociatedBinding(layer);
    if (binding.active && !binding.applying && binding.backdrop == layer) {
        if (LNOriginalIgnoresScreenClip)
            ((void (*)(id, SEL, BOOL))LNOriginalIgnoresScreenClip)(layer, cmd, NO);
        return;
    }
    if (LNOriginalIgnoresScreenClip)
        ((void (*)(id, SEL, BOOL))LNOriginalIgnoresScreenClip)(layer, cmd, ignores);
}

static void LNSetMarginWidthHook(CALayer *layer, SEL cmd, double width) {
    LNGlassBinding *binding = LNAssociatedBinding(layer);
    if (binding.active && !binding.applying && binding.backdrop == layer) {
        if (LNOriginalMarginWidth) ((void (*)(id, SEL, double))LNOriginalMarginWidth)(layer, cmd, 0.0);
        return;
    }
    if (LNOriginalMarginWidth) ((void (*)(id, SEL, double))LNOriginalMarginWidth)(layer, cmd, width);
}

static void LNSetZoomHook(CALayer *layer, SEL cmd, double zoom) {
    LNGlassBinding *binding = LNAssociatedBinding(layer);
    if (binding.active && !binding.applying && binding.backdrop == layer) {
        if (LNOriginalZoom) ((void (*)(id, SEL, double))LNOriginalZoom)(layer, cmd, 0.0);
        return;
    }
    if (LNOriginalZoom) ((void (*)(id, SEL, double))LNOriginalZoom)(layer, cmd, zoom);
}

static void LNSetAllowsInPlaceHook(CALayer *layer, SEL cmd, BOOL allows) {
    LNGlassBinding *binding = LNAssociatedBinding(layer);
    if (binding.active && !binding.applying && binding.backdrop == layer) {
        if (LNOriginalAllowsInPlace) ((void (*)(id, SEL, BOOL))LNOriginalAllowsInPlace)(layer, cmd, NO);
        return;
    }
    if (LNOriginalAllowsInPlace) ((void (*)(id, SEL, BOOL))LNOriginalAllowsInPlace)(layer, cmd, allows);
}

static void LNSetReducesCaptureBitDepthHook(CALayer *layer, SEL cmd, BOOL reduces) {
    LNGlassBinding *binding = LNAssociatedBinding(layer);
    if (binding.active && !binding.applying && binding.backdrop == layer) {
        if (LNOriginalReducesCaptureBitDepth)
            ((void (*)(id, SEL, BOOL))LNOriginalReducesCaptureBitDepth)(layer, cmd, YES);
        return;
    }
    if (LNOriginalReducesCaptureBitDepth)
        ((void (*)(id, SEL, BOOL))LNOriginalReducesCaptureBitDepth)(layer, cmd, reduces);
}

static void LNSetGroupNameHook(CALayer *layer, SEL cmd, NSString *name) {
    LNGlassBinding *binding = LNAssociatedBinding(layer);
    if (binding.active && !binding.applying && binding.backdrop == layer && binding.groupName) {
        if (LNOriginalGroupName)
            ((void (*)(id, SEL, id))LNOriginalGroupName)(layer, cmd, binding.groupName);
        return;
    }
    if (LNOriginalGroupName) ((void (*)(id, SEL, id))LNOriginalGroupName)(layer, cmd, name);
}

static void LNSetGroupNamespaceHook(CALayer *layer, SEL cmd, NSString *ns) {
    LNGlassBinding *binding = LNAssociatedBinding(layer);
    if (binding.active && !binding.applying && binding.backdrop == layer) {
        if (LNOriginalGroupNamespace)
            ((void (*)(id, SEL, id))LNOriginalGroupNamespace)(layer, cmd, @"com.ning.liquidnotification.glass");
        return;
    }
    if (LNOriginalGroupNamespace) ((void (*)(id, SEL, id))LNOriginalGroupNamespace)(layer, cmd, ns);
}

static void LNSetUsesGlobalGroupNamespaceHook(CALayer *layer, SEL cmd, BOOL usesGlobal) {
    LNGlassBinding *binding = LNAssociatedBinding(layer);
    if (binding.active && !binding.applying && binding.backdrop == layer) {
        if (LNOriginalUsesGlobalGroupNamespace)
            ((void (*)(id, SEL, BOOL))LNOriginalUsesGlobalGroupNamespace)(layer, cmd, NO);
        return;
    }
    if (LNOriginalUsesGlobalGroupNamespace)
        ((void (*)(id, SEL, BOOL))LNOriginalUsesGlobalGroupNamespace)(layer, cmd, usesGlobal);
}

static void LNInstallBackdropLayerHooks(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class cls = LNBackdropLayerClass();
        if (!cls) return;
        struct {
            const char *selName;
            IMP replacement;
            IMP *original;
        } hooks[] = {
            {"setFilters:", (IMP)LNSetFiltersHook, &LNOriginalFilters},
            {"setEnabled:", (IMP)LNSetEnabledHook, &LNOriginalEnabled},
            {"setScale:", (IMP)LNSetScaleHook, &LNOriginalScale},
            {"setIgnoresScreenClip:", (IMP)LNSetIgnoresScreenClipHook, &LNOriginalIgnoresScreenClip},
            {"setMarginWidth:", (IMP)LNSetMarginWidthHook, &LNOriginalMarginWidth},
            {"setZoom:", (IMP)LNSetZoomHook, &LNOriginalZoom},
            {"setAllowsInPlaceFiltering:", (IMP)LNSetAllowsInPlaceHook, &LNOriginalAllowsInPlace},
            {"setReducesCaptureBitDepth:", (IMP)LNSetReducesCaptureBitDepthHook, &LNOriginalReducesCaptureBitDepth},
            {"setGroupName:", (IMP)LNSetGroupNameHook, &LNOriginalGroupName},
            {"setGroupNamespace:", (IMP)LNSetGroupNamespaceHook, &LNOriginalGroupNamespace},
            {"setUsesGlobalGroupNamespace:", (IMP)LNSetUsesGlobalGroupNamespaceHook, &LNOriginalUsesGlobalGroupNamespace},
        };
        for (size_t i = 0; i < sizeof(hooks) / sizeof(hooks[0]); ++i) {
            if (*(hooks[i].original) != NULL) continue;
            SEL sel = sel_registerName(hooks[i].selName);
            Method method = class_getInstanceMethod(cls, sel);
            if (!LNCheckMethodSignature(method, 3)) continue;
            const char *types = method_getTypeEncoding(method);
            IMP prior = method_getImplementation(method);
            if (!types || !prior || prior == hooks[i].replacement) continue;
            *(hooks[i].original) = prior;
            if (!class_addMethod(cls, sel, hooks[i].replacement, types)) {
                *(hooks[i].original) = method_setImplementation(class_getInstanceMethod(cls, sel), hooks[i].replacement);
            }
        }
    });
}

static void LNRefreshReadyStateFromNotify(void) {
    if (LNReadyToken < 0) {
        int token = -1;
        if (notify_register_check(LN_NOTIF_BACKBOARD_READY_STATE, &token) == NOTIFY_STATUS_OK) {
            LNReadyToken = token;
        }
    }
    if (LNReadyToken >= 0) {
        uint64_t val = LN_NOTIF_READY_OFF;
        if (notify_get_state(LNReadyToken, &val) == NOTIFY_STATUS_OK) {
            LNReadyCachedValue = val;
            LNReadyChecked = YES;
        }
    }
}

static void LNBackboardStateDarwinCallback(__unused CFNotificationCenterRef center,
                                           __unused void *observer,
                                           __unused CFStringRef name,
                                           __unused const void *object,
                                           __unused CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{
        LNRefreshReadyStateFromNotify();
        NSArray<dispatch_block_t> *callbacks = [LNStateCallbacks copy];
        for (dispatch_block_t cb in callbacks) cb();
        for (LNGlassPlatterView *view in LNLiveViews.allObjects) {
            if (LNBackboardIsReady()) [view ln_refreshGeometry];
            else [view ln_deactivate];
        }
    });
}

static void LNPrefsChangedDarwinCallback(__unused CFNotificationCenterRef center,
                                         __unused void *observer,
                                         __unused CFStringRef name,
                                         __unused const void *object,
                                         __unused CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{
        LNFrontPrefs = LNNotificationLoadPrefs();
        LNFrontPrefsLoaded = YES;
        for (LNGlassPlatterView *view in LNLiveViews.allObjects) {
            [view ln_reloadPrefs];
        }
    });
}

static void LNEnsureBackboardObserver(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        LNLiveViews = [NSHashTable weakObjectsHashTable];
        LNStateCallbacks = [NSMutableArray array];
        LNLegibilityCallbacks = [NSMutableArray array];
        LNFrontPrefs = LNNotificationLoadPrefs();
        LNFrontPrefsLoaded = YES;
        LNRefreshReadyStateFromNotify();
        CFNotificationCenterRef darwin = CFNotificationCenterGetDarwinNotifyCenter();
        CFNotificationCenterAddObserver(darwin, &LNReadyToken, LNBackboardStateDarwinCallback,
                                        CFSTR(LN_NOTIF_BACKBOARD_READY_NOTIFY), NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(darwin, &LNReadyToken, LNBackboardStateDarwinCallback,
                                        CFSTR(LN_NOTIF_BACKBOARD_SAFEMODE_NOTIFY), NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(darwin, &LNReadyToken, LNPrefsChangedDarwinCallback,
                                        CFSTR(LN_NOTIF_PREFS_CHANGED_NOTIFY), NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);
    });
}

static NSInteger LNParseLegibilitySettings(id settings) {
    if (!settings) return 0;
    Class cls = object_getClass(settings);
    if (!cls) return 0;
    // Primary check: _UILegibilitySettings.primaryColor luminance directly tells us whether
    // iOS draws white foreground (dark wallpaper -> 1) or black foreground (light wallpaper -> 2).
    SEL colorSel = @selector(primaryColor);
    Method colorMethod = class_getInstanceMethod(cls, colorSel);
    if (colorMethod && method_getNumberOfArguments(colorMethod) == 2) {
        char ret[16] = {0};
        method_getReturnType(colorMethod, ret, sizeof(ret));
        if (ret[0] == '@') {
            id colorObj = ((id (*)(id, SEL))objc_msgSend)(settings, colorSel);
            if ([colorObj isKindOfClass:UIColor.class]) {
                UIColor *color = (UIColor *)colorObj;
                CGFloat r = 0, g = 0, b = 0, w = 0, a = 0;
                CGFloat lum = -1.0;
                if ([color getRed:&r green:&g blue:&b alpha:&a]) {
                    lum = 0.2126 * r + 0.7152 * g + 0.0722 * b;
                } else if ([color getWhite:&w alpha:&a]) {
                    lum = w;
                }
                if (lum >= 0.0) {
                    if (lum > 0.55) return 1;
                    if (lum < 0.45) return 2;
                }
            }
        }
    }
    // Fallback check: _UILegibilitySettings.style (1 = lightContent/white, 2 = darkContent/black).
    SEL styleSel = @selector(style);
    Method styleMethod = class_getInstanceMethod(cls, styleSel);
    if (styleMethod && method_getNumberOfArguments(styleMethod) == 2) {
        char ret[16] = {0};
        method_getReturnType(styleMethod, ret, sizeof(ret));
        if (ret[0] == 'q' || ret[0] == 'l' || ret[0] == 'i') {
            NSInteger s = ((NSInteger (*)(id, SEL))objc_msgSend)(settings, styleSel);
            if (s == 1 || s == 2) return s;
        }
    }
    return 0;
}

NSInteger LNWallpaperLegibilityStyle(void) {
    return LNWallpaperLegibilityCached;
}

BOOL LNUpdateWallpaperLegibilityFromSettings(id legibilitySettings) {
    NSInteger parsed = LNParseLegibilitySettings(legibilitySettings);
    if (parsed == 0 || parsed == LNWallpaperLegibilityCached) return NO;
    LNWallpaperLegibilityCached = parsed;
    LNEnsureBackboardObserver();
    dispatch_block_t notifyBlock = ^{
        NSArray<dispatch_block_t> *callbacks = [LNLegibilityCallbacks copy];
        for (dispatch_block_t cb in callbacks) cb();
    };
    if (NSThread.isMainThread) notifyBlock();
    else dispatch_async(dispatch_get_main_queue(), notifyBlock);
    return YES;
}

void LNRegisterLegibilityChangeCallback(dispatch_block_t callback) {
    if (!callback) return;
    LNEnsureBackboardObserver();
    if (NSThread.isMainThread) {
        [LNLegibilityCallbacks addObject:[callback copy]];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [LNLegibilityCallbacks addObject:[callback copy]];
        });
    }
}

static const void *LNSyncedVisualStyleKey = &LNSyncedVisualStyleKey;

static void LNSyncVisualStylingForView(UIView *view, UIUserInterfaceStyle style) {
    if (!view || style == UIUserInterfaceStyleUnspecified) return;
    NSNumber *synced = objc_getAssociatedObject(view, LNSyncedVisualStyleKey);
    if (synced && synced.integerValue == (NSInteger)style) return;
    objc_setAssociatedObject(view, LNSyncedVisualStyleKey, @((NSInteger)style), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    static Class providerCls = Nil;
    static SEL providerSel = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        providerCls = objc_lookUpClass("MTVisualStylingProvider");
        providerSel = sel_registerName("_visualStylingProviderForRecipe:category:andUserInterfaceStyle:");
    });
    if (!providerCls || !providerSel || ![providerCls respondsToSelector:providerSel]) return;

    // Resolve NCNotificationShortLookView.notificationContentView when available.
    UIView *content = nil;
    SEL contentSel = sel_registerName("notificationContentView");
    if ([view respondsToSelector:contentSel]) {
        id obj = ((id (*)(id, SEL))objc_msgSend)(view, contentSel);
        if ([obj isKindOfClass:UIView.class]) content = (UIView *)obj;
    }
    SEL setProvSel = sel_registerName("setVisualStylingProvider:forCategory:");
    SEL catsSel = sel_registerName("requiredVisualStyleCategories");
    if (content && [content respondsToSelector:setProvSel]) {
        long long recipe = 1;
        SEL recipeSel = sel_registerName("materialRecipe");
        if ([view respondsToSelector:recipeSel]) {
            long long r = ((long long (*)(id, SEL))objc_msgSend)(view, recipeSel);
            if (r > 0) recipe = r;
        }
        NSArray<NSNumber *> *cats = nil;
        if ([content respondsToSelector:catsSel]) {
            id c = ((id (*)(id, SEL))objc_msgSend)(content, catsSel);
            if ([c isKindOfClass:NSArray.class]) cats = (NSArray<NSNumber *> *)c;
        }
        if (!cats.count) cats = @[@1];
        for (NSNumber *cat in cats) {
            long long catVal = cat.longLongValue;
            id provider = ((id (*)(id, SEL, long long, long long, long long))objc_msgSend)(
                providerCls, providerSel, recipe, catVal, (long long)style);
            if (provider) {
                ((void (*)(id, SEL, id, long long))objc_msgSend)(content, setProvSel, provider, catVal);
            }
        }
    }
    SEL updateToggleSel = sel_registerName("_updateTitleLabelVisualStyling");
    if ([view respondsToSelector:updateToggleSel]) {
        ((void (*)(id, SEL))objc_msgSend)(view, updateToggleSel);
    }
}

void LNApplyWallpaperContrastToView(UIView *view, BOOL allowDarkOverride) {
    if (!view || !NSThread.isMainThread) return;
    UIUserInterfaceStyle systemStyle = view.window
        ? view.window.traitCollection.userInterfaceStyle
        : UIScreen.mainScreen.traitCollection.userInterfaceStyle;
    UIUserInterfaceStyle desiredOverride = UIUserInterfaceStyleUnspecified;
    if (allowDarkOverride) {
        if (LNWallpaperLegibilityCached == 1 && systemStyle != UIUserInterfaceStyleDark) {
            desiredOverride = UIUserInterfaceStyleDark;
        } else if (LNWallpaperLegibilityCached == 2 && systemStyle == UIUserInterfaceStyleDark) {
            desiredOverride = UIUserInterfaceStyleLight;
        }
    }
    if (desiredOverride != UIUserInterfaceStyleUnspecified) {
        if (!objc_getAssociatedObject(view, LNOrigOverrideStyleKey)) {
            objc_setAssociatedObject(view, LNOrigOverrideStyleKey,
                                     @(view.overrideUserInterfaceStyle),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        BOOL changed = (view.overrideUserInterfaceStyle != desiredOverride);
        if (changed) {
            view.overrideUserInterfaceStyle = desiredOverride;
        }
        LNSyncVisualStylingForView(view, desiredOverride);
    } else {
        LNRestoreWallpaperContrastForView(view);
    }
}

void LNRestoreWallpaperContrastForView(UIView *view) {
    if (!view || !NSThread.isMainThread) return;
    NSNumber *orig = objc_getAssociatedObject(view, LNOrigOverrideStyleKey);
    if (!orig) return;
    UIUserInterfaceStyle target = (UIUserInterfaceStyle)orig.integerValue;
    objc_setAssociatedObject(view, LNOrigOverrideStyleKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(view, LNSyncedVisualStyleKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (view.overrideUserInterfaceStyle != target) {
        view.overrideUserInterfaceStyle = target;
    }
    UIUserInterfaceStyle effective = (target != UIUserInterfaceStyleUnspecified)
        ? target
        : (view.window ? view.window.traitCollection.userInterfaceStyle
                       : UIScreen.mainScreen.traitCollection.userInterfaceStyle);
    LNSyncVisualStylingForView(view, effective);
    objc_setAssociatedObject(view, LNSyncedVisualStyleKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

uint64_t LNBackboardReadyState(void) {
    LNEnsureBackboardObserver();
    if (!LNReadyChecked && LNReadyToken >= 0) {
        LNRefreshReadyStateFromNotify();
    }
    return LNReadyCachedValue;
}

BOOL LNBackboardIsReady(void) {
    uint64_t state = LNBackboardReadyState();
    return state == LN_NOTIF_READY_IDENTITY_HOOKED || state == LN_NOTIF_READY_PROBE_FALLBACK;
}

void LNRegisterBackboardStateChangeCallback(dispatch_block_t callback) {
    if (!callback) return;
    LNEnsureBackboardObserver();
    if (NSThread.isMainThread) {
        [LNStateCallbacks addObject:[callback copy]];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [LNStateCallbacks addObject:[callback copy]];
        });
    }
}

@interface LNGlassPlatterView ()
@property(nonatomic, strong) LNBackdropView *backdropView;
@property(nonatomic, strong) CALayer *clearRim;
@property(nonatomic, strong) UIVisualEffectView *clearMaterial;
@property(nonatomic) BOOL clearMaterialDark;
@property(nonatomic, copy) NSArray<UIBezierPath *> *clearCoverPaths;
@property(nonatomic) CGRect clearMaskFrame;
@property(nonatomic, strong) CAShapeLayer *clearMask;
@property(nonatomic, strong) CALayer *bannerShade;
@property(nonatomic, strong) CALayer *bannerGlow;
@property(nonatomic, strong) UIBezierPath *bannerShadowPath;
@property(nonatomic) CGRect bannerFrame;
@property(nonatomic) CGFloat bannerRadius;
@property(nonatomic) CGFloat bannerScale;
@property(nonatomic) BOOL bannerDark;
@property(nonatomic, strong) CALayer *rearStackLayer;
@property(nonatomic, strong) CAShapeLayer *rearMaskLayer;
@property(nonatomic, strong) LNGlassBinding *binding;
@property(nonatomic) CGRect lastShadowBounds;
@property(nonatomic) CGFloat lastShadowRadius;
@property(nonatomic) CGRect lastRearBounds;
@property(nonatomic) CGFloat lastRearRadius;
@property(nonatomic) BOOL lastRearIsDark;
@property(nonatomic) NSUInteger lastRearDepth;
@property(nonatomic) CGRect rearCutoutRect;
@property(nonatomic) CGFloat rearCutoutRadius;
@property(nonatomic) CGRect lastRearMaskBounds;
@property(nonatomic) CGRect lastRearMaskCutout;
@property(nonatomic) CGFloat lastRearMaskRadius;
@end

// Cached, premultiplied rim only: no body fill, backdrop capture or blur.
static NSArray *LNBannerRimImages(CGSize size, CGFloat radius, CGFloat scale, BOOL dark) {
    const size_t w = (size_t)llround(size.width * scale), h = (size_t)llround(size.height * scale);
    if (!w || !h || w > 3072 || h > 3072 || w*h > 1000000) return nil;
    static NSCache<NSString *, NSArray *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; cache.countLimit = 12; cache.totalCostLimit = 8*1024*1024; });
    NSString *key = [NSString stringWithFormat:@"%a:%a:%a:%a:%d", (double)size.width,
                     (double)size.height, (double)radius, (double)scale, (int)dark];
    NSArray *images = [cache objectForKey:key];
    if (images) return images;
    NSMutableArray *output = [NSMutableArray arrayWithCapacity:2];
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    if (!space) return nil;
    NSMutableData *shade = [NSMutableData dataWithLength:w*h*4];
    NSMutableData *glow = [NSMutableData dataWithLength:w*h*4];
    uint8_t *a = (uint8_t *)shade.mutableBytes, *b = (uint8_t *)glow.mutableBytes;
    const double hw = (size.width/2 - 1.0 - LN_BR_SIDE_INSET - LN_BR_BODY_INSET) * scale;
    const double hh = (size.height/2 - 1.0 + LN_BR_OUTSET - LN_BR_BODY_INSET) * scale;
    const double r = LNBRRadius(hw*2, hh*2, (radius - LN_BR_BODY_INSET)*scale);
    for (size_t y = 0; y < h; y++) {
        const double dy = y + 0.5 - h*0.5;
        for (size_t x = 0; x < (w+1)/2; x++) {
            const double dx = x + 0.5 - w*0.5;
            LNBRRimBytes px = LNBRSampleRim(LNBRRim(dx, dy, hw, hh, r), dark);
            const size_t columns[] = {x, w-1-x};
            for (size_t col : columns) {
                const size_t i = (y*w+col)*4;
                a[i+3] = px.shade;
                b[i] = b[i+1] = b[i+2] = b[i+3] = px.glow;
            }
        }
    }
    for (NSData *data in @[shade, glow]) {
        CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
        CGImageRef image = provider ? CGImageCreate(w,h,8,32,w*4,space,
            kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst,provider,NULL,false,kCGRenderingIntentDefault) : NULL;
        if (provider) CGDataProviderRelease(provider);
        if (image) [output addObject:CFBridgingRelease(image)];
    }
    CGColorSpaceRelease(space);
    if (output.count != 2) return nil;
    images = [output copy];
    [cache setObject:images forKey:key cost:w*h*8];
    return images;
}

@implementation LNGlassPlatterView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        LNInstallBackdropLayerHooks();
        LNEnsureBackboardObserver();
        self.backgroundColor = UIColor.clearColor;
        self.opaque = NO;
        self.clipsToBounds = NO;
        self.userInteractionEnabled = NO;
        self.accessibilityElementsHidden = YES;

        // Live configurable external shadow on unclipped host layer (default = Folder 27 0.1.14).
        self.layer.shadowColor = UIColor.blackColor.CGColor;
        [self ln_applyShadowPrefs];

        _backdropView = [[LNBackdropView alloc] initWithFrame:self.bounds];
        _backdropView.backgroundColor = UIColor.clearColor;
        _backdropView.opaque = NO;
        _backdropView.userInteractionEnabled = NO;
        _backdropView.layer.masksToBounds = YES;
        _backdropView.layer.cornerCurve = kCACornerCurveContinuous;
        [self addSubview:_backdropView];

        _binding = [LNGlassBinding new];
        _binding.backdrop = _backdropView.layer;
        LNSetWeakBinding(_backdropView.layer, _binding);

        _lastShadowBounds = CGRectNull;
        _lastShadowRadius = -1.0;
        _lastRearBounds = CGRectNull;
        _lastRearRadius = -1.0;
        _rearCutoutRect = CGRectNull;
        _rearCutoutRadius = 0.0;
        _lastRearMaskBounds = CGRectNull;
        _lastRearMaskCutout = CGRectNull;
        _lastRearMaskRadius = -1.0;

        [LNLiveViews addObject:self];
    }
    return self;
}

- (void)dealloc {
    LNGlassBinding *binding = _binding;
    if (binding) {
        binding.active = NO;
        LNSetWeakBinding(binding.backdrop, nil);
        if (binding.hasSlot) {
            uint32_t slot = binding.slot;
            int token = binding.token;
            binding.hasSlot = NO;
            binding.token = -1;
            LNReleaseSlotDeferred(slot, token);
        }
    }
}

- (void)ln_applyShadowPrefs {
    if (_transparentGlass && _notificationStackDepth == 0) {
        self.layer.shadowOpacity = LN_BR_SHADOW_OPACITY;
        self.layer.shadowRadius = LN_BR_SHADOW_SIGMA;
        self.layer.shadowOffset = CGSizeMake(0, LN_BR_SHADOW_OFFSET);
        return;
    }
    if (!LNFrontPrefsLoaded) {
        LNFrontPrefs = LNNotificationLoadPrefs();
        LNFrontPrefsLoaded = YES;
    }
    if (_notificationStackDepth > 0) {
        self.layer.shadowOpacity = 0.0f;
        self.layer.shadowPath = NULL;
        return;
    }
    float opacity = LNPrefsShadowOpacity(&LNFrontPrefs);
    self.layer.shadowOpacity = opacity;
    self.layer.shadowRadius = (CGFloat)LNPrefsShadowRadiusPt(&LNFrontPrefs);
    self.layer.shadowOffset = CGSizeMake(0.0, (CGFloat)LNPrefsShadowOffsetYPt(&LNFrontPrefs));
    if (opacity <= 0.001f) {
        self.layer.shadowPath = NULL;
    } else {
        _lastShadowBounds = CGRectNull;
    }
}

- (void)ln_setRearStackCutoutRect:(CGRect)cutoutRect cornerRadius:(CGFloat)cornerRadius {
    if (!isfinite(cornerRadius) || cornerRadius < 0.0) cornerRadius = 0.0;
    BOOL valid = !CGRectIsNull(cutoutRect) && !CGRectIsEmpty(cutoutRect) &&
                 isfinite(cutoutRect.origin.x) && isfinite(cutoutRect.origin.y) &&
                 isfinite(cutoutRect.size.width) && isfinite(cutoutRect.size.height);
    CGRect next = valid ? cutoutRect : CGRectNull;
    BOOL sameRect = (CGRectIsNull(_rearCutoutRect) && CGRectIsNull(next)) ||
                    (!CGRectIsNull(_rearCutoutRect) && !CGRectIsNull(next) &&
                     fabs(_rearCutoutRect.origin.x - next.origin.x) <= 0.25 &&
                     fabs(_rearCutoutRect.origin.y - next.origin.y) <= 0.25 &&
                     fabs(_rearCutoutRect.size.width - next.size.width) <= 0.25 &&
                     fabs(_rearCutoutRect.size.height - next.size.height) <= 0.25);
    if (sameRect && fabs(_rearCutoutRadius - cornerRadius) <= 0.1) return;
    _rearCutoutRect = next;
    _rearCutoutRadius = cornerRadius;
    if (_notificationStackDepth > 0 && !CGRectIsEmpty(self.bounds)) {
        BOOL isDark = (self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
        CGFloat w = CGRectGetWidth(self.bounds);
        CGFloat h = CGRectGetHeight(self.bounds);
        CGFloat halfShort = MIN(w, h) * 0.5;
        CGFloat radius = self.glassCornerRadius;
        if (!(radius > 0.0 && isfinite(radius))) radius = MIN(w, h) * 0.24;
        if (radius > halfShort) radius = halfShort;
        [self ln_updateRearStackAppearanceWithBounds:self.bounds radius:radius isDark:isDark];
    }
}

- (void)ln_setClearStackCoverPaths:(NSArray<UIBezierPath *> *)paths {
    BOOL equal = paths.count == _clearCoverPaths.count;
    for (NSUInteger i = 0; equal && i < paths.count; ++i)
        equal = CGPathEqualToPath(paths[i].CGPath, _clearCoverPaths[i].CGPath);
    if (equal) return;
    _clearCoverPaths = [paths copy];
    _clearMaskFrame = CGRectNull;
    if (_notificationStackDepth > 0) [self ln_refreshGeometry];
}

- (BOOL)ln_maskClearRearRim:(CGRect)bounds {
    if (!_clearCoverPaths.count) return NO;
    CGRect frame = CGRectInset(bounds, -1.0, -1.0);
    if (_clearRim.mask == _clearMask && _clearMask && CGRectEqualToRect(frame, _clearMaskFrame)) return YES;
    CGPathRef visible = CGPathCreateWithRect(frame, NULL);
    // Successive subtraction removes the union; overlapping holes must not cancel.
    for (UIBezierPath *cover in _clearCoverPaths) {
        if (!visible) break;
        CGPathRef next = CGPathCreateCopyBySubtractingPath(visible, cover.CGPath, false);
        CGPathRelease(visible);
        visible = next;
    }
    if (!visible) return NO;
    if (!_clearMask) _clearMask = [CAShapeLayer layer];
    _clearMask.frame = frame;
    _clearMask.bounds = frame;
    _clearMask.fillColor = UIColor.blackColor.CGColor;
    _clearMask.path = visible;
    CGPathRelease(visible);
    _clearRim.mask = _clearMask;
    _clearMaskFrame = frame;
    return YES;
}

- (void)ln_updateRearStackMaskWithBounds:(CGRect)bounds {
    CALayer *target = _rearStackLayer;
    if (!target) return;
    if (CGRectIsNull(_rearCutoutRect) || CGRectIsEmpty(_rearCutoutRect)) {
        if (target.mask) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            target.mask = nil;
            [CATransaction commit];
        }
        _lastRearMaskBounds = CGRectNull;
        _lastRearMaskCutout = CGRectNull;
        _lastRearMaskRadius = -1.0;
        return;
    }
    if (target.mask == _rearMaskLayer &&
        CGRectEqualToRect(_lastRearMaskBounds, bounds) &&
        !CGRectIsNull(_lastRearMaskCutout) &&
        fabs(_lastRearMaskCutout.origin.x - _rearCutoutRect.origin.x) <= 0.25 &&
        fabs(_lastRearMaskCutout.origin.y - _rearCutoutRect.origin.y) <= 0.25 &&
        fabs(_lastRearMaskCutout.size.width - _rearCutoutRect.size.width) <= 0.25 &&
        fabs(_lastRearMaskCutout.size.height - _rearCutoutRect.size.height) <= 0.25 &&
        fabs(_lastRearMaskRadius - _rearCutoutRadius) <= 0.1) {
        return;
    }
    if (!_rearMaskLayer) {
        _rearMaskLayer = [CAShapeLayer layer];
        _rearMaskLayer.fillRule = kCAFillRuleEvenOdd;
        _rearMaskLayer.fillColor = UIColor.blackColor.CGColor;
    }
    // Inset the front-card cutout slightly by 0.5pt to avoid 1px antialiased seam along the front rim.
    CGRect hole = CGRectInset(_rearCutoutRect, 0.5, 0.5);
    if (hole.size.width <= 1.0 || hole.size.height <= 1.0) {
        if (target.mask) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            target.mask = nil;
            [CATransaction commit];
        }
        return;
    }
    CGFloat maxHoleRadius = MIN(CGRectGetWidth(hole), CGRectGetHeight(hole)) * 0.5;
    CGFloat holeRadius = MIN(MAX(_rearCutoutRadius - 0.5, 0.0), maxHoleRadius);
    UIBezierPath *maskPath = [UIBezierPath bezierPathWithRect:bounds];
    UIBezierPath *holePath = [UIBezierPath bezierPathWithRoundedRect:hole cornerRadius:holeRadius];
    [maskPath appendPath:holePath];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _rearMaskLayer.frame = bounds;
    _rearMaskLayer.path = maskPath.CGPath;
    if (target.mask != _rearMaskLayer) target.mask = _rearMaskLayer;
    [CATransaction commit];
    _lastRearMaskBounds = bounds;
    _lastRearMaskCutout = _rearCutoutRect;
    _lastRearMaskRadius = _rearCutoutRadius;
}

- (void)ln_updateRearStackAppearanceWithBounds:(CGRect)bounds radius:(CGFloat)radius isDark:(BOOL)isDark {
    if (_rearStackLayer && !_rearStackLayer.hidden &&
        CGRectEqualToRect(_lastRearBounds, bounds) &&
        fabs(_lastRearRadius - radius) <= 0.001 &&
        _lastRearIsDark == isDark &&
        _lastRearDepth == _notificationStackDepth) {
        [self ln_updateRearStackMaskWithBounds:bounds];
        return;
    }
    if (!_rearStackLayer) {
        _rearStackLayer = [CALayer layer];
        _rearStackLayer.cornerCurve = kCACornerCurveContinuous;
        _rearStackLayer.masksToBounds = YES;
        _rearStackLayer.borderWidth = 0.5;
        [self.layer addSublayer:_rearStackLayer];
    }
    BOOL deep = (_notificationStackDepth >= 2);
    // Clean, subtle translucent rear-card tint (zero CABackdropLayer / zero double-refraction).
    UIColor *fill = isDark
        ? [UIColor colorWithRed:0.14 green:0.16 blue:0.20 alpha:(deep ? 0.16 : 0.24)]
        : [UIColor colorWithRed:0.95 green:0.97 blue:1.00 alpha:(deep ? 0.18 : 0.26)];
    UIColor *border = isDark
        ? [UIColor colorWithWhite:1.0 alpha:(deep ? 0.16 : 0.26)]
        : [UIColor colorWithWhite:1.0 alpha:(deep ? 0.28 : 0.42)];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _rearStackLayer.hidden = NO;
    if (!CGRectEqualToRect(_rearStackLayer.frame, bounds)) _rearStackLayer.frame = bounds;
    if (fabs(_rearStackLayer.cornerRadius - radius) > 0.001) _rearStackLayer.cornerRadius = radius;
    _rearStackLayer.backgroundColor = fill.CGColor;
    _rearStackLayer.borderColor = border.CGColor;
    [CATransaction commit];
    _lastRearBounds = bounds;
    _lastRearRadius = radius;
    _lastRearIsDark = isDark;
    _lastRearDepth = _notificationStackDepth;
    [self ln_updateRearStackMaskWithBounds:bounds];
}

- (void)setViewportCulled:(BOOL)viewportCulled {
    if (_viewportCulled == viewportCulled) return;
    _viewportCulled = viewportCulled;
    if (viewportCulled) {
        [self ln_deactivate];
    } else {
        [self ln_refreshGeometry];
    }
}

- (void)setNotificationStackDepth:(NSUInteger)notificationStackDepth {
    NSUInteger clamped = MIN(notificationStackDepth, (NSUInteger)2);
    if (_notificationStackDepth == clamped) return;
    _notificationStackDepth = clamped;
    if (clamped == 0) {
        _rearCutoutRect = CGRectNull;
        _rearCutoutRadius = 0.0;
        _lastRearMaskBounds = CGRectNull;
        _lastRearMaskCutout = CGRectNull;
        _lastRearMaskRadius = -1.0;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        if (_rearStackLayer) {
            _rearStackLayer.mask = nil;
            _rearStackLayer.hidden = YES;
        }
        _clearRim.mask = nil;
        _clearCoverPaths = nil;
        _backdropView.hidden = _transparentGlass;
        [self ln_applyShadowPrefs];
        [CATransaction commit];
    } else {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _backdropView.hidden = YES;
        self.layer.shadowOpacity = 0.0f;
        self.layer.shadowPath = NULL;
        [CATransaction commit];
    }
    [self ln_refreshGeometry];
}

- (void)ln_reloadPrefs {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [self ln_applyShadowPrefs];
    [CATransaction commit];
    if (self.binding && self.binding.active) {
        self.binding.variant ^= 1u;
        self.binding.needsConfigSync = YES;
        [self ln_refreshGeometry];
    }
}

- (void)setGlassCornerRadius:(CGFloat)glassCornerRadius {
    if (!isfinite(glassCornerRadius) || glassCornerRadius < 0.0) glassCornerRadius = 0.0;
    if (fabs(_glassCornerRadius - glassCornerRadius) <= 0.001) return;
    _glassCornerRadius = glassCornerRadius;
    [self ln_refreshGeometry];
}

- (void)setContinuousCapsule:(BOOL)continuousCapsule {
    if (_continuousCapsule == continuousCapsule) return;
    _continuousCapsule = continuousCapsule;
    [self ln_refreshGeometry];
}

- (void)setHidden:(BOOL)hidden {
    BOOL wasHidden = self.hidden;
    [super setHidden:hidden];
    if (hidden) {
        [self ln_deactivate];
    } else if (wasHidden) {
        [self ln_refreshGeometry];
    }
}

- (void)setAlpha:(CGFloat)alpha {
    CGFloat prev = self.alpha;
    [super setAlpha:alpha];
    if (alpha <= 0.01) {
        [self ln_deactivate];
    } else if (prev <= 0.01) {
        [self ln_refreshGeometry];
    }
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) {
        [self ln_refreshGeometry];
    } else {
        [self ln_deactivate];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self ln_refreshGeometry];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (previousTraitCollection.userInterfaceStyle != self.traitCollection.userInterfaceStyle ||
        fabs(previousTraitCollection.displayScale - self.traitCollection.displayScale) > 0.01) {
        [self ln_refreshGeometry];
    }
}

- (void)ln_deactivate {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self ln_deactivate]; });
        return;
    }
    LNGlassBinding *binding = self.binding;
    if (!binding) return;
    if (!binding.active && !binding.hasSlot) return;

    binding.active = NO;
    binding.applying = YES;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    @try {
        CALayer *layer = binding.backdrop;
        if (layer) {
            layer.filters = nil;
            LNSetIfChanged(layer, @"enabled", @NO);
        }
    } @catch (__unused NSException *exception) {
    } @finally {
        [CATransaction commit];
        binding.applying = NO;
    }

    binding.cachedFilter = nil;
    binding.filterName = nil;
    binding.packed = 0ULL;
    binding.needsConfigSync = YES;

    if (binding.hasSlot) {
        uint32_t slot = binding.slot;
        int token = binding.token;
        binding.hasSlot = NO;
        binding.token = -1;
        binding.groupName = nil;
        binding.notifyKey = nil;
        LNReleaseSlotDeferred(slot, token);
    }
}

- (void)setTransparentGlass:(BOOL)transparentGlass {
    if (_transparentGlass == transparentGlass) return;
    [self ln_deactivate];
    _transparentGlass = transparentGlass;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _clearRim.hidden = !transparentGlass;
    if (!transparentGlass) {
        [_clearMaterial removeFromSuperview];
        _clearMaterial = nil;
    }
    _clearRim.mask = nil;
    _rearStackLayer.mask = nil;
    _backdropView.hidden = transparentGlass || _notificationStackDepth > 0;
    self.layer.shadowPath = NULL;
    _lastShadowBounds = CGRectNull;
    [self ln_applyShadowPrefs];
    [CATransaction commit];
    [self ln_refreshGeometry];
}

- (void)ln_updateBannerWithBounds:(CGRect)bounds radius:(CGFloat)radius dark:(BOOL)dark {
    CGFloat scale = self.traitCollection.displayScale;
    if (!isfinite(scale) || scale <= 0 || scale > 4) scale = 2;
    CGRect frame = CGRectInset(bounds, -1, -1);
    if (_bannerShade && CGRectEqualToRect(frame, _bannerFrame) && radius == _bannerRadius &&
        scale == _bannerScale && dark == _bannerDark) return;
    NSArray *images = LNBannerRimImages(frame.size, radius, scale, dark);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (!_bannerShade) {
        _clearRim = [CALayer layer];
        _clearRim.zPosition = 1.0;
        [self.layer addSublayer:_clearRim];
        _bannerShade = [CALayer layer];
        _bannerGlow = [CALayer layer];
        _bannerGlow.compositingFilter = @"plusL";
        [_clearRim addSublayer:_bannerShade];
        [_clearRim addSublayer:_bannerGlow];
    }
    _clearRim.frame = bounds;
    _clearRim.bounds = bounds;
    _bannerShade.frame = _bannerGlow.frame = frame;
    _bannerShade.contentsScale = _bannerGlow.contentsScale = scale;
    _bannerShade.contents = images.count == 2 ? images[0] : nil;
    _bannerGlow.contents = images.count == 2 ? images[1] : nil;
    CGRect body = CGRectInset(bounds, LN_BR_SIDE_INSET + LN_BR_BODY_INSET, LN_BR_BODY_INSET - LN_BR_OUTSET);
    _bannerShadowPath = [UIBezierPath bezierPathWithRoundedRect:body cornerRadius:MAX(0, radius-LN_BR_BODY_INSET)];
    _bannerFrame = frame;
    _bannerRadius = radius;
    _bannerScale = scale;
    _bannerDark = dark;
    [CATransaction commit];
}

- (void)ln_updateClearMaterialInBounds:(CGRect)bounds radius:(CGFloat)radius dark:(BOOL)dark {
    if (!_clearMaterial) {
        _clearMaterial = [[UIVisualEffectView alloc] initWithEffect:nil];
        _clearMaterial.backgroundColor = UIColor.clearColor;
        _clearMaterial.userInteractionEnabled = NO;
        _clearMaterial.accessibilityElementsHidden = YES;
        _clearMaterial.clipsToBounds = YES;
        _clearMaterial.layer.cornerCurve = kCACornerCurveContinuous;
    }
    if (_clearMaterial.superview != self) [self insertSubview:_clearMaterial atIndex:0];
    if (!CGRectEqualToRect(_clearMaterial.frame, bounds)) _clearMaterial.frame = bounds;
    if (_clearMaterial.layer.cornerRadius != radius) _clearMaterial.layer.cornerRadius = radius;
    if (!_clearMaterial.effect || _clearMaterialDark != dark) {
        _clearMaterialDark = dark;
        _clearMaterial.effect = [UIBlurEffect effectWithStyle:dark ? UIBlurEffectStyleSystemUltraThinMaterialDark : UIBlurEffectStyleSystemUltraThinMaterialLight];
    }
}

- (void)ln_refreshGeometry {
    if (!NSThread.isMainThread) return;
    uint64_t readyState = LNBackboardReadyState();
    BOOL ready = (readyState == LN_NOTIF_READY_IDENTITY_HOOKED ||
                  readyState == LN_NOTIF_READY_PROBE_FALLBACK);
    CGRect bounds = self.bounds;
    CGFloat w = CGRectGetWidth(bounds);
    CGFloat h = CGRectGetHeight(bounds);
    UIWindow *win = self.window;
    if (!ready || !win || win.hidden || win.alpha <= 0.01 ||
        self.hidden || self.alpha <= 0.01 || _viewportCulled ||
        !isfinite(w) || !isfinite(h) || w <= 2.0 || h <= 2.0) {
        if (_clearMaterial.superview) [_clearMaterial removeFromSuperview];
        [self ln_deactivate];
        return;
    }

    CGFloat halfShort = MIN(w, h) * 0.5;
    CGFloat radius = self.glassCornerRadius;
    if (!(radius > 0.0 && isfinite(radius))) radius = MIN(w, h) * 0.24;
    if (radius > halfShort) radius = halfShort;

    BOOL isDark = (self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
    if (_transparentGlass) {
        [self ln_updateBannerWithBounds:bounds radius:radius dark:isDark];
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        if (_rearStackLayer && !_rearStackLayer.hidden) _rearStackLayer.hidden = YES;
        if (_notificationStackDepth > 0) {
            // Rear cards contribute only their exposed rim, never a second live backdrop.
            if (_clearMaterial.superview) [_clearMaterial removeFromSuperview];
            _clearRim.opacity = 0.56f;
            _clearRim.hidden = ![self ln_maskClearRearRim:bounds];
        } else {
            [self ln_updateClearMaterialInBounds:bounds radius:radius dark:isDark];
            if (_clearRim.opacity != 1.0f) _clearRim.opacity = 1.0f;
            if (_clearRim.mask) _clearRim.mask = nil;
            if (_clearRim.hidden) _clearRim.hidden = NO;
            if (self.layer.shadowPath != _bannerShadowPath.CGPath) self.layer.shadowPath = _bannerShadowPath.CGPath;
        }
        [CATransaction commit];
        return;
    }
    if (_notificationStackDepth > 0) {
        [self ln_deactivate];
        if (!_backdropView.hidden) _backdropView.hidden = YES;
        [self ln_updateRearStackAppearanceWithBounds:bounds radius:radius isDark:isDark];
        return;
    }
    if (_rearStackLayer && !_rearStackLayer.hidden) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _rearStackLayer.hidden = YES;
        _backdropView.hidden = NO;
        [CATransaction commit];
    }

    CGFloat screenScale = self.traitCollection.displayScale;
    if (screenScale < 1.0) screenScale = self.window.screen.scale;
    if (screenScale < 1.0) screenScale = 3.0;
    BOOL isCapsule = self.continuousCapsule || (radius >= halfShort - 0.5);
    BOOL probe = (readyState == LN_NOTIF_READY_PROBE_FALLBACK);

    uint64_t packed = LNNotificationPackGeometryState((float)w, (float)h, (float)radius,
                                                      (float)screenScale, isDark ? true : false,
                                                      isCapsule ? true : false);
    if (packed == 0ULL) return;

    BOOL frameDirty = !CGRectEqualToRect(_backdropView.frame, bounds);
    BOOL radiusDirty = fabs(_backdropView.layer.cornerRadius - radius) > 0.001;
    BOOL wantShadow = self.layer.shadowOpacity > 0.001f;
    BOOL shadowDirty = wantShadow &&
        (!CGRectEqualToRect(_lastShadowBounds, bounds) || fabs(_lastShadowRadius - radius) > 0.01);

    LNGlassBinding *binding = self.binding;
    // Zero-allocation steady-state fast path: when geometry, theme, variant, and
    // layer state are all unchanged, skip CATransaction, NSString, and filter checks.
    if (binding.active && !binding.needsConfigSync && binding.hasSlot &&
        !frameDirty && !radiusDirty && !shadowDirty &&
        packed == binding.packed &&
        binding.appliedIsDark == isDark &&
        binding.appliedVariant == binding.variant &&
        binding.probe == probe) {
        return;
    }

    if (frameDirty || radiusDirty || shadowDirty) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        if (frameDirty) _backdropView.frame = bounds;
        if (radiusDirty) _backdropView.layer.cornerRadius = radius;
        if (shadowDirty) {
            _lastShadowBounds = bounds;
            _lastShadowRadius = radius;
            self.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:bounds cornerRadius:radius].CGPath;
        }
        [CATransaction commit];
    }

    if (!binding.hasSlot) {
        int acquired = LNNotificationAcquireSlot(LNUsedSlots, LN_NOTIF_MAX_SLOTS);
        if (acquired < 0) return;
        binding.slot = (uint32_t)acquired;
        binding.hasSlot = YES;
        binding.groupName = [NSString stringWithFormat:@"com.ning.liquidnotification.slot.%u", binding.slot];
        binding.notifyKey = [NSString stringWithFormat:@LN_NOTIF_STATE_SLOT_PREFIX "%u", binding.slot];
        binding.filterName = nil;
        int token = -1;
        if (notify_register_check(binding.notifyKey.UTF8String, &token) == NOTIFY_STATUS_OK) {
            binding.token = token;
        }
        binding.needsConfigSync = YES;
    }

    BOOL geometryChanged = (packed != binding.packed);
    if (geometryChanged) {
        binding.packed = packed;
        if (binding.token >= 0) {
            notify_set_state(binding.token, packed);
            if (binding.notifyKey) notify_post(binding.notifyKey.UTF8String);
        }
        // Never flip binding.variant on geometry resize: QuartzCore is already
        // re-rendering the resizing layer, and keeping the same CAFilter atom
        // avoids destroying/rebuilding the filter pipeline on every frame.
        // Variant flips happen only in ln_reloadPrefs (user slider change).
    }

    NSString *filterName = binding.filterName;
    if (!filterName || binding.appliedIsDark != isDark || binding.appliedVariant != binding.variant) {
        filterName = [NSString stringWithFormat:@LN_NOTIF_FILTER_PREFIX "%u.%s.v%u",
                      binding.slot, isDark ? "dark" : "light", (unsigned)binding.variant];
    }
    if (LNApplyBackdropFilter(binding, filterName, probe)) {
        binding.appliedIsDark = isDark;
        binding.appliedVariant = binding.variant;
    }
}

@end
