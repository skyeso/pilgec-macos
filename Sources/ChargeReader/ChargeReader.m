#import "ChargeReader.h"
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <objc/runtime.h>

@interface NSObject (PilgecPowerUI)
- (instancetype)initWithClientName:(NSString *)name;
- (unsigned char)getMCLLimitWithError:(NSError **)error;
@end

// Called only on the serial charge queue. Do not substitute currentChargeLimit:
// it describes the active charging policy, which can be absent on battery.
int PilgecManualLimit(void) {
    static id client;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dlopen("/System/Library/PrivateFrameworks/PowerUI.framework/PowerUI", RTLD_LAZY | RTLD_LOCAL);
    });
    @try {
        if (!client) {
            Class cls = NSClassFromString(@"PowerUISmartChargeClient");
            Method method = class_getInstanceMethod(cls, @selector(getMCLLimitWithError:));
            if (!method || method_getNumberOfArguments(method) != 3 ||
                method_getTypeEncoding(method)[0] != 'C' ||
                ![cls instancesRespondToSelector:@selector(initWithClientName:)]) return 0;
            client = [[cls alloc] initWithClientName:@"Pilgec"];
        }
        NSError *error = nil;
        int value = [client getMCLLimitWithError:&error];
        if (!error && value) return value;
    } @catch (NSException *exception) {}
    client = nil;
    return 0;
}
