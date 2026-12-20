// SPDX-License-Identifier: GPL-2.0-or-later
// Test bundle only. Reject one explicit local save without touching a real book.
#import "LMAddresses.h"
#import <objc/runtime.h>
#include <unistd.h>

@interface ContactSaveFixture : NSObject
@end
@implementation ContactSaveFixture
- (id)init {
    self = [super init];
    Class cls = [[NSClassFromString(@"ADAddressBook") sharedAddressBook] class];
    Method save = class_getInstanceMethod(cls,@selector(save));
    Method fake = class_getInstanceMethod([self class],@selector(failOnce));
    if (save && fake && class_addMethod(cls,@selector(failOnce),method_getImplementation(fake),method_getTypeEncoding(fake)))
        method_exchangeImplementations(save,class_getInstanceMethod(cls,@selector(failOnce)));
    return self;
}
- (BOOL)failOnce {
    if (!unlink("/tmp/contacts-refuse-save")) { NSLog(@"Fixture refused save"); return NO; }
    return [self failOnce];
}
@end
