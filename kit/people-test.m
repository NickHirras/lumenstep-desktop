// SPDX-License-Identifier: LGPL-2.1-or-later
#import <LumenStep/LumenPeople.h>
#include <assert.h>

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    assert([LMPersonInitials(@"  a\u0301 Marie  Smith ") isEqual:@"A\u0301S"]);
    assert([LMPersonInitials(@"李") isEqual:@"李"]);
    assert([LMPersonInitials(@"Maya Brooks") isEqual:@"MB"]);
    assert([LMPersonInitials(@"maya@example.invalid") isEqual:@"M"]);
    assert([LMPersonInitials(@"maya.elise_brooks@example.invalid") isEqual:@"MB"]);
    assert([LMPersonInitials(@"") isEqual:@"?"]);
    assert([LMPersonInitials(nil) isEqual:@"?"]);
    assert([LMPersonDescription(nil,@" a@example.invalid ",nil) isEqual:@"a@example.invalid"]);
    assert([LMPersonDescription(nil,nil,nil) length]);
    NSString *one = LMPersonDescription(@"Jo", @"a@example.invalid", @"Home");
    assert(![one isEqual:LMPersonDescription(@"Jo", @"b@example.invalid", @"Home")]);
    assert(![one isEqual:LMPersonDescription(@"Jo", @"a@example.invalid", @"Work")]);
    assert([LMPersonFieldLabel(@"Email",1) isEqual:@"Email 2"]);
    [pool drain];
    return 0;
}
