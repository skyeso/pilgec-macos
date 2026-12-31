#import "ChargeReader.h"
#import <Foundation/Foundation.h>
#import <IOKit/ps/IOPowerSources.h>
#import <IOKit/ps/IOPSKeys.h>
#import <dlfcn.h>
#import <objc/runtime.h>

@interface NSObject (PilgecPowerUI)
- (instancetype)initWithClientName:(NSString *)name;
- (unsigned char)getMCLLimitWithError:(NSError **)error;
- (NSUInteger)isMCLCurrentlyEnabled:(NSError **)error;
- (BOOL)temporarilyDisableMCL:(NSError **)error;
- (BOOL)enableMCL:(NSError **)error;
@end

// Tüm çağrılar aynı seri şarj kuyruğunda. Özel API değişirse denetimi macOS'a bırak.
static id client;

static BOOL matches(Class cls, SEL selector, const char *encoding) {
    Method method = class_getInstanceMethod(cls, selector);
    return method && strcmp(method_getTypeEncoding(method), encoding) == 0;
}

// currentChargeLimit: pilde çalışırken kayıtlı sınırdan farklı olabilir.
int PilgecManualLimit(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dlopen("/System/Library/PrivateFrameworks/PowerUI.framework/PowerUI", RTLD_LAZY | RTLD_LOCAL);
    });
    @try {
        if (!client) {
            Class cls = NSClassFromString(@"PowerUISmartChargeClient");
            if (!cls || !matches(cls, @selector(getMCLLimitWithError:), "C24@0:8^@16") ||
                !matches(cls, @selector(initWithClientName:), "@24@0:8@16")) return 0;
            client = [[cls alloc] initWithClientName:@"Pilgec"];
        }
        NSError *error = nil;
        int value = [client getMCLLimitWithError:&error];
        if (!error && value) return value;
    } @catch (NSException *exception) {}
    client = nil;
    return 0;
}

int PilgecManualMode(void) {
    @try {
        Class cls = [client class];
        if (!cls || !matches(cls, @selector(isMCLCurrentlyEnabled:), "Q24@0:8^@16") ||
            !matches(cls, @selector(temporarilyDisableMCL:), "B24@0:8^@16") ||
            !matches(cls, @selector(enableMCL:), "B24@0:8^@16")) return -1;
        NSError *error = nil;
        NSUInteger mode = [client isMCLCurrentlyEnabled:&error];
        if (!error && (mode == 1 || mode == 3)) return (int)mode;
    } @catch (NSException *exception) {}
    return -1;
}

// Yalnızca geçici istisnayı başlat veya macOS'un sakladığı sınırı yeniden etkinleştir.
// Kalıcı bir yüzde yazma. Eski bir ekran görüntüsüne dayanarak işlem yapma.
bool PilgecRequestTemporaryCharge(int expectedLimit, bool restore) {
    @try {
        if (PilgecManualLimit() != expectedLimit) return false;
        if (restore) {
            if (expectedLimit != 100 || PilgecManualMode() != 3) return false;
        } else {
            if (expectedLimit < 80 || expectedLimit >= 100 || expectedLimit % 5 ||
                PilgecManualMode() != 1) return false;
            CFTypeRef info = IOPSCopyPowerSourcesInfo();
            if (!info) return false;
            CFStringRef source = IOPSGetProvidingPowerSourceType(info);
            BOOL connected = source && CFEqual(source, CFSTR(kIOPSACPowerValue));
            CFRelease(info);
            if (!connected) return false;
        }
        NSError *error = nil;
        BOOL accepted = restore ? [client enableMCL:&error] : [client temporarilyDisableMCL:&error];
        return accepted && !error;
    } @catch (NSException *exception) {
        return false;
    }
}
