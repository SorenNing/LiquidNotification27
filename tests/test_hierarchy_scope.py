#!/usr/bin/env python3
"""Execute extracted Notification 27 production hierarchy predicates with Linux libobjc stand-ins."""
from pathlib import Path
import glob, re, subprocess, tempfile

P = Path(__file__).resolve().parents[1]
STANDINS = r'''
#include <objc/runtime.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <assert.h>
typedef unsigned long NSUInteger;
#define NS_ENUM(t,n) t n; enum
#define __unused __attribute__((unused))
__attribute__((objc_root_class))
@interface NSObject { Class isa; }
+ (id)new;
+ (Class)class;
- (Class)class;
- (BOOL)isKindOfClass:(Class)cls;
@end
@implementation NSObject
+ (id)new { return class_createInstance(self, 0); }
+ (Class)class { return self; }
- (Class)class { return object_getClass(self); }
- (BOOL)isKindOfClass:(Class)cls {
    for (Class c = object_getClass(self); c; c = class_getSuperclass(c)) if (c == cls) return YES;
    return NO;
}
@end
@interface NSString : NSObject { @public const char *bytes; unsigned int length; }
@property(readonly) const char *UTF8String;
- (BOOL)isEqualToString:(NSString *)other;
- (BOOL)containsString:(NSString *)other;
@end
@implementation NSString
- (const char *)UTF8String { return bytes; }
- (BOOL)isEqualToString:(NSString *)other { return other && strcmp(bytes, other->bytes) == 0; }
- (BOOL)containsString:(NSString *)other { return other && strstr(bytes, other->bytes) != NULL; }
@end
typedef struct { unsigned long state; id *itemsPtr; unsigned long *mutationsPtr; unsigned long extra[5]; } NSFastEnumerationState;
@interface NSArray<__covariant Element> : NSObject { @public id entries[64]; NSUInteger used; }
+ (id)arrayWithObjects:(const id [])objects count:(NSUInteger)count;
- (NSUInteger)count;
- (NSUInteger)countByEnumeratingWithState:(NSFastEnumerationState *)state objects:(id *)buffer count:(NSUInteger)len;
@end
@implementation NSArray
+ (id)arrayWithObjects:(const id [])objects count:(NSUInteger)count {
    assert(count < 64); NSArray *a = [self new]; a->used = count;
    for (NSUInteger i = 0; i < count; ++i) a->entries[i] = objects[i]; return a;
}
- (NSUInteger)count { return used; }
- (NSUInteger)countByEnumeratingWithState:(NSFastEnumerationState *)state objects:(id *)buffer count:(NSUInteger)len {
    (void)buffer; (void)len; static unsigned long mutation;
    if (state->state) return 0;
    state->state = 1; state->itemsPtr = entries; state->mutationsPtr = &mutation; return used;
}
@end
@interface CALayer : NSObject
- (NSString *)description;
@end
@implementation CALayer
- (NSString *)description { return @"MTMaterialLayer NCNotification platters"; }
@end
@interface UIView : NSObject {
    UIView *_superview, *_window;
    NSArray<UIView *> *_subviews;
    NSString *_accessibilityIdentifier;
}
@property(assign) UIView *superview;
@property(assign) UIView *window;
@property(assign) NSArray<UIView *> *subviews;
@property(assign) NSString *accessibilityIdentifier;
- (CALayer *)layer;
- (BOOL)isDescendantOfView:(UIView *)other;
@end
@implementation UIView
@synthesize superview = _superview, window = _window, subviews = _subviews, accessibilityIdentifier = _accessibilityIdentifier;
- (CALayer *)layer { return [CALayer new]; }
- (BOOL)isDescendantOfView:(UIView *)other {
    for (UIView *v = self; v; v = v.superview) if (v == other) return YES;
    return NO;
}
@end
#define VIEW_CLASS(n,p) @interface n : p @end @implementation n @end
@interface UIControl : UIView { BOOL _selected, _highlighted; }
@property(assign) BOOL selected;
@property(assign) BOOL highlighted;
@end
@implementation UIControl
@synthesize selected = _selected, highlighted = _highlighted;
@end
VIEW_CLASS(UIButton, UIControl)
VIEW_CLASS(UILabel, UIView)
VIEW_CLASS(UIImageView, UIView)
VIEW_CLASS(UIVisualEffectView, UIView)
VIEW_CLASS(CSQuickActionsButton, UIControl)
VIEW_CLASS(CSQuickActionsView, UIView)
VIEW_CLASS(NCNotificationListView, UIView)
VIEW_CLASS(NCNotificationListCell, UIView)
VIEW_CLASS(NCNotificationShortLookView, UIView)
VIEW_CLASS(NCNotificationSummaryPlatterContainingView, UIView)
VIEW_CLASS(NCNotificationSummaryPlatterView, UIView)
VIEW_CLASS(NCDimmableView, UIView)
VIEW_CLASS(PLPlatterView, UIView)
VIEW_CLASS(MTMaterialView, UIView)
VIEW_CLASS(PLPlatterCustomContentView, UIView)
VIEW_CLASS(CSActivityItemContentView, UIView)
VIEW_CLASS(NCNotificationListSupplementaryHostingView, UIView)
static void add(UIView *parent, UIView *child) {
    if (!parent.subviews) parent.subviews = [NSArray new];
    assert(parent.subviews->used < 64);
    parent.subviews->entries[parent.subviews->used++] = child;
    child.superview = parent;
}
static UIView *LNActionReadView(UIView *v, const char *s) { (void)v; (void)s; return nil; }
static UIView *LNActionReadIvarView(UIView *v, const char *s) { (void)v; (void)s; return nil; }
@interface NSException : NSObject @end
@implementation NSException @end
'''


def extract(source, name):
    m = re.search(r'^static [^\n]*\b' + name + r'\([^\n]*\) \{', source, re.M)
    if not m:
        raise AssertionError('Production function not found: ' + name)
    return source[m.start():source.index('\n}', m.end()) + 2]


def main():
    actions = (P / 'src/LNActionGlass.mm').read_text()
    hooks = (P / 'src/LNNotificationHooks.mm').read_text()
    pieces = [STANDINS]
    start = actions.index('typedef NS_ENUM(NSUInteger, LNActionKind)')
    pieces.append(actions[start:actions.index('\n};', start) + 3])
    for name in ('LNActionIsClass', 'LNActionAncestor', 'LNActionDirectMaterialView',
                 'LNActionContainsForegroundGraphic', 'LNActionQuickBackground',
                 'LNActionKindForControl', 'LNActionBackground'):
        pieces.append(extract(actions, name))
    for name in ('LNAncestorWithClass', 'LNHasClassInAncestors', 'LNFindLiveActivityContent',
                 'LNContainsLiveActivityContent', 'LNIsSummaryPlatter',
                 'LNMaterialPlatterHost', 'LNIsTargetPlatter', 'LNIsTargetMaterial'):
        pieces.append(extract(hooks, name))
    pieces.append(r'''
#define CHECK(x) do { ++checks; if (!(x)) { fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #x); abort(); } } while (0)
int main(void) {
    unsigned checks = 0;
    // Lock-screen flashlight / camera orb tests
    UIView *quick = [CSQuickActionsView new];
    UIView *button = [CSQuickActionsButton new];
    button.accessibilityIdentifier = @"camera-orb-button";
    add(quick, button);
    UIView *wrapper = [UIView new], *effect = [UIVisualEffectView new];
    add(button, wrapper); add(wrapper, effect); add(wrapper, [UIImageView new]);
    CHECK(LNActionKindForControl(button) == LNActionQuickAction);
    CHECK(LNActionBackground(button, LNActionQuickAction) == effect);
    button.accessibilityIdentifier = @"flashlight-orb-button";
    for (unsigned s = 0; s < 2; ++s) {
        for (unsigned h = 0; h < 2; ++h) {
            ((UIControl *)button).selected = s;
            ((UIControl *)button).highlighted = h;
            CHECK(LNActionKindForControl(button) == LNActionQuickAction);
            CHECK(LNActionBackground(button, LNActionQuickAction) == effect);
        }
    }
    button.accessibilityIdentifier = @"unrelated";
    CHECK(LNActionKindForControl(button) == LNActionNone);

    // Banner hierarchy test
    UIView *dimmable = [NCDimmableView new];
    UIView *bannerShort = [NCNotificationShortLookView new];
    UIView *bannerPlatter = [PLPlatterView new];
    UIView *bannerMat = [MTMaterialView new];
    add(dimmable, bannerShort); add(bannerShort, bannerPlatter); add(bannerPlatter, bannerMat);
    CHECK(LNIsTargetPlatter(bannerPlatter));
    CHECK(LNIsTargetMaterial(bannerMat));

    // Live Activity hierarchy test
    UIView *laCell = [NCNotificationListCell new];
    UIView *laHost = [NCNotificationListSupplementaryHostingView new];
    UIView *laPlatter = [PLPlatterView new];
    UIView *laMat = [MTMaterialView new];
    add(laCell, laHost); add(laHost, laPlatter); add(laPlatter, laMat);
    add(laPlatter, [PLPlatterCustomContentView new]);
    add(laPlatter, [CSActivityItemContentView new]);
    CHECK(LNIsTargetPlatter(laPlatter));
    CHECK(LNIsTargetMaterial(laMat));

    // Focus summary hierarchy test
    UIView *list = [NCNotificationListView new], *cell = [NCNotificationListCell new];
    UIView *shortlook = [NCNotificationShortLookView new], *platter = [PLPlatterView new];
    UIView *containing = [NCNotificationSummaryPlatterContainingView new];
    UIView *summary = [NCNotificationSummaryPlatterView new];
    UIView *material = [MTMaterialView new], *content = [PLPlatterCustomContentView new];
    add(list, cell); add(cell, shortlook); add(shortlook, platter);
    add(platter, containing); add(containing, summary); add(summary, material); add(summary, content);
    summary.window = [UIView new];
    CHECK(LNIsSummaryPlatter(summary));
    CHECK(LNAncestorWithClass(summary, @"NCNotificationListCell") == cell);
    CHECK(LNHasClassInAncestors(summary, @"NCNotificationListCell"));
    CHECK(LNIsTargetPlatter(summary));
    CHECK(LNIsTargetMaterial(material));
    UIView *nested = [MTMaterialView new]; add(content, nested);
    CHECK(!LNIsTargetMaterial(nested));
    printf("HIERARCHY SCOPE OK: %u production checks passed\n", checks);
    return 0;
}
''')
    headers = glob.glob('/usr/lib/gcc/*/*/include/objc/runtime.h')
    if not headers:
        raise SystemExit('Linux libobjc headers required')
    with tempfile.TemporaryDirectory(prefix='ln-hier-') as tmp:
        src = Path(tmp) / 'scope.m'
        exe = Path(tmp) / 'scope'
        src.write_text('\n\n'.join(pieces))
        subprocess.run([
            'clang', '-x', 'objective-c', '-fobjc-runtime=gcc', '-fobjc-exceptions',
            '-fconstant-string-class=NSString', '-Wall', '-Wextra', '-Werror',
            '-I' + str(Path(headers[0]).parent.parent), str(src), '-lobjc', '-o', str(exe),
        ], check=True)
        subprocess.run([str(exe)], check=True)


if __name__ == '__main__':
    main()
