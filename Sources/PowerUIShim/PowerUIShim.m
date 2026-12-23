#import "PowerUIShim.h"
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <notify.h>
#import <unistd.h>

static NSString *const kFramework = @"/System/Library/PrivateFrameworks/PowerUI.framework/PowerUI";
static CFStringRef const kDomain = CFSTR("com.apple.smartcharging.topoffprotection");
static const char *const kChanged = "com.apple.smartcharging.defaultschanged";

/// Declared only so that the compiler knows how to call them. Nothing here
/// implements them, and `matches` checks that the framework does.
@interface NSObject (WattDropPowerUI)
- (instancetype)initWithClientName:(NSString *)name;
- (unsigned char)getMCLLimitWithError:(NSError **)error;
@end

/// Whether the method is there with the types it is about to be called with.
/// A method that kept its name and changed its result would crash the caller.
static BOOL matches(Class class, SEL selector, const char *result, NSUInteger arguments) {
    if (![class instancesRespondToSelector:selector]) return NO;
    NSMethodSignature *signature = [class instanceMethodSignatureForSelector:selector];
    return signature != nil
        && strcmp(signature.methodReturnType, result) == 0
        && signature.numberOfArguments == arguments + 2;   // self and _cmd
}

/// Nil when this macOS has no such client.
static id makeClient(void) {
    if (dlopen(kFramework.fileSystemRepresentation, RTLD_LAZY) == NULL) return nil;
    Class class = NSClassFromString(@"PowerUISmartChargeClient");
    if (class == Nil
        || !matches(class, @selector(initWithClientName:), "@", 1)
        || !matches(class, @selector(getMCLLimitWithError:), "C", 1)) return nil;
    return [[class alloc] initWithClientName:@"WattDrop"];
}

/// Kept between calls. Dropped after an error, in case its connection died.
static id sharedClient = nil;

int wd_charge_limit_read(void) {
    @autoreleasepool {
        @try {
            @synchronized (kFramework) {
                if (sharedClient == nil) sharedClient = makeClient();
                if (sharedClient == nil) return WD_LIMIT_UNAVAILABLE;
                NSError *error = nil;
                unsigned char percent = [sharedClient getMCLLimitWithError:&error];
                if (error != nil || percent < 1 || percent > 100) {
                    sharedClient = nil;
                    return WD_LIMIT_NO_ANSWER;
                }
                return percent;
            }
        } @catch (NSException *exception) {
            return WD_LIMIT_UNAVAILABLE;
        }
    }
}

int wd_charge_limit_write(int percent) {
    if (percent < 20 || percent > 100) return WD_LIMIT_OUT_OF_RANGE;
    if (geteuid() != 0) return WD_LIMIT_NOT_ROOT;
    // A preference can always be written. Without a limit to read back there is
    // no telling whether anything still listens to it.
    int present = wd_charge_limit_read();
    if (present < 0) return present == WD_LIMIT_NO_ANSWER ? WD_LIMIT_NOT_ASKED : present;
    @autoreleasepool {
        @try {
            NSDictionary *values = @{ @"MCLFeatureState" : @1, @"mclLimitValue" : @(percent) };
            CFPreferencesSetMultiple((__bridge CFDictionaryRef)values, NULL, kDomain,
                                     kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
            if (!CFPreferencesSynchronize(kDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)) {
                return WD_LIMIT_NOT_SAVED;
            }
            return notify_post(kChanged) == NOTIFY_STATUS_OK ? WD_LIMIT_OK : WD_LIMIT_NO_ANSWER;
        } @catch (NSException *exception) {
            return WD_LIMIT_NOT_SAVED;
        }
    }
}
