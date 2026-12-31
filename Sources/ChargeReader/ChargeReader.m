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
- (BOOL)setMCLLimit:(unsigned char)limit error:(NSError **)error;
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
        if (!cls || !matches(cls, @selector(isMCLCurrentlyEnabled:), "Q24@0:8^@16")) return -1;
        NSError *error = nil;
        NSUInteger mode = [client isMCLCurrentlyEnabled:&error];
        if (!error && mode <= 3) return (int)mode;
    } @catch (NSException *exception) {}
    return -1;
}

// nil yalnızca istek kabul edildiğinde döner. Sonucu ayrıca PowerUI'dan oku.
static NSString *writeError(NSString *method, BOOL accepted, NSError *error) {
    if (error) {
        return [NSString stringWithFormat:@"%@ — %@ (%@ %ld)", method, error.localizedDescription,
                error.domain, (long)error.code];
    }
    return accepted ? nil : [NSString stringWithFormat:@"macOS %@ isteğini reddetti.", method];
}

NSString *PilgecStartTemporaryCharge(int expectedLimit) {
    @try {
        if (expectedLimit < 80 || expectedLimit >= 100 || expectedLimit % 5 ||
            PilgecManualLimit() != expectedLimit || PilgecManualMode() != 1)
            return @"Etkin şarj sınırı doğrulanamadı.";
        if (!matches([client class], @selector(temporarilyDisableMCL:), "B24@0:8^@16"))
            return @"PowerUI temporarilyDisableMCL: desteklenmiyor.";
        CFTypeRef info = IOPSCopyPowerSourcesInfo();
        if (!info) return @"Güç kaynağı okunamadı.";
        CFStringRef source = IOPSGetProvidingPowerSourceType(info);
        BOOL connected = source && CFEqual(source, CFSTR(kIOPSACPowerValue));
        CFRelease(info);
        if (!connected) return @"Geçici tam şarj için adaptör bağlayın.";
        NSError *error = nil;
        BOOL accepted = [client temporarilyDisableMCL:&error];
        return writeError(@"temporarilyDisableMCL:", accepted, error);
    } @catch (NSException *exception) {
        return [@"temporarilyDisableMCL: " stringByAppendingString:exception.name];
    }
}

NSString *PilgecSetManualLimit(int limit, int expectedLimit, bool expectedTemporary) {
    @try {
        if (limit < 80 || limit > 100 || limit % 5) return @"Geçersiz şarj sınırı.";
        int current = PilgecManualLimit();
        int mode = PilgecManualMode();
        if (current != expectedLimit || mode < 0 || (mode == 3) != expectedTemporary ||
            (current < 100 && mode != 1)) return @"Şarj sınırı değişti veya doğrulanamadı.";
        if (!matches([client class], @selector(setMCLLimit:error:), "B28@0:8C16^@20"))
            return @"PowerUI setMCLLimit:error: desteklenmiyor.";
        NSError *error = nil;
        BOOL accepted = [client setMCLLimit:(unsigned char)limit error:&error];
        return writeError(@"setMCLLimit:error:", accepted, error);
    } @catch (NSException *exception) {
        return [@"setMCLLimit:error: " stringByAppendingString:exception.name];
    }
}
