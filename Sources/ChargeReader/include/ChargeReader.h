#import <Foundation/Foundation.h>
#include <notify.h>
#include <stdbool.h>

int PilgecManualLimit(void);
int PilgecManualMode(void);
NSString * _Nullable PilgecStartTemporaryCharge(int expectedLimit);
NSString * _Nullable PilgecSetManualLimit(int limit, int expectedLimit, bool expectedTemporary);
