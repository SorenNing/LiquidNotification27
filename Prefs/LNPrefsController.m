#import <UIKit/UIKit.h>
#import <CoreFoundation/CoreFoundation.h>
#import <notify.h>

@interface PSSpecifier : NSObject
- (id)propertyForKey:(NSString *)key;
@end

@interface PSListController : UIViewController {
    NSArray *_specifiers;
}
- (NSArray *)loadSpecifiersFromPlistName:(NSString *)name target:(id)target;
- (void)reloadSpecifiers;
@end

@interface LNPrefsController : PSListController
@end

@implementation LNPrefsController

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return _specifiers;
}

- (NSUserDefaults *)store {
    return [[NSUserDefaults alloc] initWithSuiteName:@"com.ning.liquidnotification"];
}

- (void)notifyChanged {
    CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(),
        CFSTR("com.ning.liquidnotification/changed"),
        NULL, NULL, true
    );
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key.length) return nil;
    id val = [self.store objectForKey:key];
    return val ?: [specifier propertyForKey:@"default"];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key.length) return;
    NSUserDefaults *defaults = self.store;
    [defaults setObject:value forKey:key];
    [defaults synchronize];
    [self notifyChanged];
}

- (void)resetDefaults {
    NSUserDefaults *defaults = self.store;
    [defaults removePersistentDomainForName:@"com.ning.liquidnotification"];
    [defaults synchronize];
    [self notifyChanged];
    [self reloadSpecifiers];
}

@end
