#import "LNPrefsHeaders.h"
#import "LNNotificationIPC.h"
#import "LNNotificationPrefs.h"
#import <CoreFoundation/CoreFoundation.h>
#include <math.h>
#include <notify.h>
#include <stddef.h>

@interface LNPrefsController : PSListController
- (void)resetToDefaults:(PSSpecifier *)specifier;
@end

typedef struct LNPrefKeyMap {
    const char *key;
    size_t offset;
} LNPrefKeyMap;

static const LNPrefKeyMap kLNPrefKeyMap[] = {
    {"blurStrength",          offsetof(LNNotificationPrefs, blurStrength)},
    {"blurOpacity",           offsetof(LNNotificationPrefs, blurOpacity)},
    {"innerRefraction",       offsetof(LNNotificationPrefs, innerRefraction)},
    {"innerRefractionHeight", offsetof(LNNotificationPrefs, innerRefractionHeight)},
    {"outerRefraction",       offsetof(LNNotificationPrefs, outerRefraction)},
    {"edgeWidth",             offsetof(LNNotificationPrefs, edgeWidth)},
    {"chromaticSpread",       offsetof(LNNotificationPrefs, chromaticSpread)},
    {"faceLift",              offsetof(LNNotificationPrefs, faceLift)},
    {"colorSaturation",       offsetof(LNNotificationPrefs, colorSaturation)},
    {"faceFillTint",          offsetof(LNNotificationPrefs, faceFillTint)},
    {"edgeGlowStrength",      offsetof(LNNotificationPrefs, edgeGlowStrength)},
    {"highlightBoost",        offsetof(LNNotificationPrefs, highlightBoost)},
    {"edgeDarkStrength",      offsetof(LNNotificationPrefs, edgeDarkStrength)},
    {"innerSoftShade",        offsetof(LNNotificationPrefs, innerSoftShade)},
    {"shadowOpacity",         offsetof(LNNotificationPrefs, shadowOpacity)},
    {"shadowRadius",          offsetof(LNNotificationPrefs, shadowRadius)},
    {"shadowOffsetY",         offsetof(LNNotificationPrefs, shadowOffsetY)},
};

static const size_t kLNPrefKeyCount = sizeof(kLNPrefKeyMap) / sizeof(kLNPrefKeyMap[0]);

// Forward declarations for all static helpers
static CFStringRef LNPrefsDomainCF(void);
static const LNPrefKeyMap *LNFindPrefKey(NSString *key);
static uint8_t LNReadFieldFromPrefs(const LNNotificationPrefs *prefs, size_t offset);
static void LNWriteFieldToPrefs(LNNotificationPrefs *prefs, size_t offset, uint8_t value);
static LNNotificationPrefs LNBuildCurrentPrefsSnapshot(void);
static void LNPostPrefsChangedNotification(void);

static CFStringRef LNPrefsDomainCF(void) {
    return CFSTR(LN_NOTIF_PREFS_DOMAIN);
}

static const LNPrefKeyMap *LNFindPrefKey(NSString *key) {
    if (!key.length) return NULL;
    const char *utf8 = key.UTF8String;
    if (!utf8) return NULL;
    for (size_t i = 0; i < kLNPrefKeyCount; ++i) {
        if (strcmp(utf8, kLNPrefKeyMap[i].key) == 0) return &kLNPrefKeyMap[i];
    }
    return NULL;
}

static uint8_t LNReadFieldFromPrefs(const LNNotificationPrefs *prefs, size_t offset) {
    uint8_t value = 50;
    memcpy(&value, (const uint8_t *)prefs + offset, sizeof(value));
    return LNClampSliderValue((int)value);
}

static void LNWriteFieldToPrefs(LNNotificationPrefs *prefs, size_t offset, uint8_t value) {
    uint8_t clamped = LNClampSliderValue((int)value);
    memcpy((uint8_t *)prefs + offset, &clamped, sizeof(clamped));
}

static LNNotificationPrefs LNBuildCurrentPrefsSnapshot(void) {
    LNNotificationPrefs prefs = LNNotificationLoadPrefs();
    CFStringRef domain = LNPrefsDomainCF();
    for (size_t i = 0; i < kLNPrefKeyCount; ++i) {
        NSString *nsKey = [NSString stringWithUTF8String:kLNPrefKeyMap[i].key];
        CFPropertyListRef cfVal = CFPreferencesCopyAppValue((__bridge CFStringRef)nsKey, domain);
        if (cfVal) {
            id obj = CFBridgingRelease(cfVal);
            if ([obj respondsToSelector:@selector(doubleValue)]) {
                int v = (int)lround([obj doubleValue]);
                LNWriteFieldToPrefs(&prefs, kLNPrefKeyMap[i].offset, LNClampSliderValue(v));
            }
        }
    }
    LNNotificationSanitizePrefs(&prefs);
    return prefs;
}

static void LNPostPrefsChangedNotification(void) {
    notify_post(LN_NOTIF_PREFS_CHANGED_NOTIFY);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         CFSTR(LN_NOTIF_PREFS_CHANGED_NOTIFY),
                                         NULL, NULL, true);
}

@implementation LNPrefsController

- (NSMutableArray *)specifiers {
    // Use KVC to access PSListController's cache without linking its private ivar symbol.
    NSMutableArray *specifiers = [self valueForKey:@"_specifiers"];
    if (!specifiers) {
        specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
        [self setValue:specifiers forKey:@"_specifiers"];
    }
    return specifiers;
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key.length) return [specifier propertyForKey:@"default"] ?: @50;

    CFPropertyListRef cfVal = CFPreferencesCopyAppValue((__bridge CFStringRef)key, LNPrefsDomainCF());
    if (cfVal) {
        id obj = CFBridgingRelease(cfVal);
        if ([obj respondsToSelector:@selector(doubleValue)]) {
            int clamped = (int)LNClampSliderValue((int)lround([obj doubleValue]));
            return @(clamped);
        }
    }

    const LNPrefKeyMap *entry = LNFindPrefKey(key);
    if (entry) {
        LNNotificationPrefs snapshot = LNNotificationLoadPrefs();
        return @(LNReadFieldFromPrefs(&snapshot, entry->offset));
    }
    return [specifier propertyForKey:@"default"] ?: @50;
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key.length || !value || ![value respondsToSelector:@selector(doubleValue)]) return;

    uint8_t clamped = LNClampSliderValue((int)lround([value doubleValue]));
    NSNumber *stored = @(clamped);

    CFStringRef domain = LNPrefsDomainCF();
    CFPreferencesSetAppValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)stored, domain);
    CFPreferencesAppSynchronize(domain);

    LNNotificationPrefs snapshot = LNBuildCurrentPrefsSnapshot();
    const LNPrefKeyMap *entry = LNFindPrefKey(key);
    if (entry) {
        LNWriteFieldToPrefs(&snapshot, entry->offset, clamped);
    }
    snapshot.generation += 1u;
    LNNotificationSavePrefs(&snapshot);
    LNPostPrefsChangedNotification();
}

- (void)resetToDefaults:(__unused PSSpecifier *)specifier {
    CFStringRef domain = LNPrefsDomainCF();
    LNNotificationPrefs defaults = LNNotificationDefaultPrefs();
    LNNotificationPrefs current = LNNotificationLoadPrefs();
    defaults.generation = current.generation + 1u;

    for (size_t i = 0; i < kLNPrefKeyCount; ++i) {
        NSString *nsKey = [NSString stringWithUTF8String:kLNPrefKeyMap[i].key];
        CFPreferencesSetAppValue((__bridge CFStringRef)nsKey, (__bridge CFPropertyListRef)@50, domain);
    }
    CFPreferencesAppSynchronize(domain);
    LNNotificationSavePrefs(&defaults);
    LNPostPrefsChangedNotification();
    [self reloadSpecifiers];
}

@end
