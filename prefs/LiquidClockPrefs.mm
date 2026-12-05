#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreFoundation/CoreFoundation.h>
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>
#include <notify.h>
#include <math.h>

@interface PSSpecifier : NSObject
- (id)propertyForKey:(NSString *)key;
- (void)setProperty:(id)value forKey:(NSString *)key;
@end

@interface PSTableCell : UITableViewCell
@property(nonatomic, strong) PSSpecifier *specifier;
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier specifier:(PSSpecifier *)specifier;
- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier;
@end

@interface PSListController : UITableViewController {
    NSMutableArray *_specifiers;
}
- (NSBundle *)bundle;
- (NSArray *)loadSpecifiersFromPlistName:(NSString *)plistName target:(id)target;
- (id)readPreferenceValue:(PSSpecifier *)specifier;
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier;
- (void)reloadSpecifiers;
@end

static NSString *LQCPlistPath(NSString *domain) {
    NSString *plain = [NSString stringWithFormat:@"/var/mobile/Library/Preferences/%@.plist", domain];
    using RootFn = const char *(*)(const char *);
    RootFn rootFn = (RootFn)dlsym(RTLD_DEFAULT, "jbroot");
    const char *resolved = rootFn ? rootFn(plain.UTF8String) : nullptr;
    if (resolved && resolved[0]) return [NSString stringWithUTF8String:resolved];
    if ([NSFileManager.defaultManager fileExistsAtPath:@"/var/jb/var/mobile/Library/Preferences"]) {
        return [NSString stringWithFormat:@"/var/jb/var/mobile/Library/Preferences/%@.plist", domain];
    }
    return plain;
}

static id LQCReadPrefValue(NSString *domain, NSString *key) {
    if (!domain.length || !key.length) return nil;
    CFPreferencesAppSynchronize((__bridge CFStringRef)domain);
    id v = CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)domain));
    if (v) return v;
    NSDictionary *disk = [NSDictionary dictionaryWithContentsOfFile:LQCPlistPath(domain)];
    return [disk isKindOfClass:NSDictionary.class] ? disk[key] : nil;
}

static void LQCWritePrefValue(NSString *domain, NSString *key, id value) {
    if (!domain.length || !key.length) return;
    CFPreferencesSetAppValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)value, (__bridge CFStringRef)domain);
    CFPreferencesAppSynchronize((__bridge CFStringRef)domain);
    NSString *path = LQCPlistPath(domain);
    NSMutableDictionary *disk = [[NSDictionary dictionaryWithContentsOfFile:path] mutableCopy] ?: [NSMutableDictionary dictionary];
    if (value) disk[key] = value;
    else [disk removeObjectForKey:key];
    [disk writeToFile:path atomically:YES];
}

static void LQCPostPrefsChanged(void) {
    notify_post("com.ning.liquidclock/ReloadPrefs");
}

#include "LQCSliderCell.inc"
#include "LQCColorPreferences.inc"

@interface LiquidClockListController : PSListController {
    int _stateNotifyToken;
}
@end

@implementation LiquidClockListController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:@"重置默认"
        style:UIBarButtonItemStylePlain
        target:self
        action:@selector(resetDefaultsPressed)];

    __weak LiquidClockListController *weakSelf = self;
    notify_register_dispatch("com.ning.liquidclock/StateUpdated", &_stateNotifyToken, dispatch_get_main_queue(), ^(__unused int tok) {
        [weakSelf reloadSpecifiers];
    });
}

- (void)dealloc {
    if (_stateNotifyToken > 0) notify_cancel(_stateNotifyToken);
}

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [[self loadSpecifiersFromPlistName:@"LiquidClock" target:self] mutableCopy];
    }
    return _specifiers;
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *domain = [specifier propertyForKey:@"defaults"] ?: @"com.ning.liquidclock";
    NSString *key = [specifier propertyForKey:@"key"];
    id val = LQCReadPrefValue(domain, key);
    return val ?: [specifier propertyForKey:@"default"];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *domain = [specifier propertyForKey:@"defaults"] ?: @"com.ning.liquidclock";
    NSString *key = [specifier propertyForKey:@"key"];
    LQCWritePrefValue(domain, key, value);
    if ([key isEqualToString:@"LQC.Rainbow.Enabled"] && [value boolValue]) {
        LQCWritePrefValue(domain, @"LQC.CustomColor.Enabled", @NO);
        [self reloadSpecifiers];
    } else if ([key isEqualToString:@"LQC.CustomColor.Enabled"] && [value boolValue]) {
        LQCWritePrefValue(domain, @"LQC.Rainbow.Enabled", @NO);
        [self reloadSpecifiers];
    }
    LQCPostPrefsChanged();
}

- (void)resetDefaultsPressed {
    NSString *defsPath = [self.bundle pathForResource:@"Defaults" ofType:@"plist"];
    NSDictionary *defs = defsPath ? [NSDictionary dictionaryWithContentsOfFile:defsPath] : nil;
    NSArray<NSString *> *rainbowKeys = @[
        @"LQC.Rainbow.Color.0", @"LQC.Rainbow.Color.1",
        @"LQC.Rainbow.Color.2", @"LQC.Rainbow.Color.3", @"LQC.Rainbow.Color.4"
    ];
    for (NSString *k in rainbowKeys) {
        LQCWritePrefValue(@"com.ning.liquidclock", k, nil);
    }
    for (NSString *key in defs) {
        LQCWritePrefValue(@"com.ning.liquidclock", key, defs[key]);
    }
    LQCPostPrefsChanged();
    [self reloadSpecifiers];
}

@end
