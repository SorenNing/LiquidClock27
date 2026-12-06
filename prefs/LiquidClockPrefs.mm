#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreFoundation/CoreFoundation.h>
#include <notify.h>

@interface PSSpecifier : NSObject
- (id)propertyForKey:(NSString *)key;
- (void)setProperty:(id)value forKey:(NSString *)key;
@end

@interface PSListController : UIViewController {
    NSArray *_specifiers;
}
- (NSArray *)loadSpecifiersFromPlistName:(NSString *)name target:(id)target;
- (id)readPreferenceValue:(PSSpecifier *)specifier;
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier;
- (void)reloadSpecifiers;
@end

static NSString * const kLC27Domain = @"com.ning.liquidclock";

// Forward declarations
static void LC27PostChanged(void);
static NSString *LC27QueryEngineStatusLabel(void);

static void LC27PostChanged(void) {
    CFPreferencesAppSynchronize((__bridge CFStringRef)kLC27Domain);
    notify_post("com.ning.liquidclock/PrefsChanged");
}

static NSString *LC27QueryEngineStatusLabel(void) {
    int tok = -1;
    if (notify_register_check("com.ning.liquidglass.engine/StatusSlot", &tok) != NOTIFY_STATUS_OK || tok < 0) {
        return @"未检测到独立引擎";
    }
    uint64_t raw = 0;
    uint32_t st = notify_get_state(tok, &raw);
    notify_cancel(tok);
    if (st != NOTIFY_STATUS_OK) return @"未检测到独立引擎";
    uint32_t ver = (uint32_t)((raw >> 16) & 0xFFFFu);
    if (ver != 1u) return @"未运行（需装引擎并重启用户空间）";
    uint32_t code = (uint32_t)(raw & 0xFFu);
    uint32_t pid = (uint32_t)(raw >> 32);
    switch (code) {
        case 1u: return [NSString stringWithFormat:@"已连接 (PID %u)", pid];
        case 2u: return @"引擎处于安全模式";
        case 3u: return @"引擎总开关已关闭";
        default: return @"未运行";
    }
}

__attribute__((visibility("default")))
@interface LC27PrefsListController : PSListController
@end

@implementation LC27PrefsListController

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"LiquidClock" target:self];
    }
    return _specifiers;
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key.length) return [super readPreferenceValue:specifier];
    CFPropertyListRef v = CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)kLC27Domain);
    if (v) return CFBridgingRelease(v);
    return [specifier propertyForKey:@"default"];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (key.length) {
        CFPreferencesSetAppValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)value, (__bridge CFStringRef)kLC27Domain);
        LC27PostChanged();
    } else {
        [super setPreferenceValue:value specifier:specifier];
    }
}

- (NSString *)engineStatusText:(PSSpecifier *)specifier {
    (void)specifier;
    return LC27QueryEngineStatusLabel();
}

- (void)resetDefaults {
    NSBundle *bundle = [NSBundle bundleForClass:self.class];
    NSString *path = [bundle pathForResource:@"Defaults" ofType:@"plist"];
    NSDictionary *defaults = path ? [NSDictionary dictionaryWithContentsOfFile:path] : nil;
    if ([defaults isKindOfClass:NSDictionary.class]) {
        for (NSString *key in defaults) {
            CFPreferencesSetAppValue((__bridge CFStringRef)key,
                                     (__bridge CFPropertyListRef)defaults[key],
                                     (__bridge CFStringRef)kLC27Domain);
        }
    }
    LC27PostChanged();
    [self reloadSpecifiers];
}

@end
