// SPDX-License-Identifier: GPL-2.0-or-later
// Only simulations of the signed sample archive in store/batch-test. Emit
// the digest Store would hand to the helper, which the test runs separately.
#import "StoreAPTBackend.h"
#include <assert.h>

@interface BatchProbe : NSObject {
    BOOL done;
    StoreTransactionPreview *answer;
}
- (StoreTransactionPreview *)wait;
@end

@implementation BatchProbe
- (StoreTransactionPreview *)wait {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:30];
    while (!done && [limit timeIntervalSinceNow] > 0)
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:limit];
    assert(done);
    done = NO;
    return [answer autorelease];
}
- (void)backend:(StoreAPTBackend *)b didPreparePreview:(StoreTransactionPreview *)p {
    assert([NSThread isMainThread]);
    answer = [p retain];
    done = YES;
}
- (void)backend:(StoreAPTBackend *)b combinedPackagePreview:(StoreTransactionPreview *)p {
    [self backend:b didPreparePreview:p];
}
- (void)backend:(StoreAPTBackend *)b checked:(StoreTransactionPreview *)p current:(BOOL)current {
    [self backend:b didPreparePreview:current ? p : nil];
}
@end

int main(int argc, char **argv) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    assert(argc == 2);
    BatchProbe *probe = [BatchProbe new];
    StoreAPTBackend *backend = [[StoreAPTBackend alloc] initWithDelegate:(id)probe];
    NSString *action = [NSString stringWithUTF8String:argv[1]];
    NSArray *names = [NSArray arrayWithObjects:@"lumen-sample-atlas", @"lumen-sample-ledger", nil];
    NSMutableArray *reviews = [NSMutableArray array];
    for (NSString *name in names) {
        [backend previewPackageActionAsync:action packageName:name];
        StoreTransactionPreview *one = [probe wait];
        assert([one isOk]);
        [reviews addObject:one];
    }
    StoreTransactionPreview *atlas = [reviews firstObject];
    if ([action isEqual:@"install-pkg"]) {
        NSString *original = [[[atlas plan] copy] autorelease];
        // New operation, different removal, changed target, missing dependency
        // with a different version or architecture. None may join a run.
        NSArray *wrong = [NSArray arrayWithObjects:@"", [original stringByAppendingString:@"Remv old [1]\n"],
            [original stringByReplacingOccurrencesOfString:@"1.0" withString:@"1.1"],
            [original stringByAppendingString:@"Conf lumen-sample-engine (1.1 Sample [all])\n"],
            [original stringByAppendingString:@"Conf lumen-sample-engine (1.0 Sample [amd64])\n"], nil];
        for (NSString *plan in wrong) {
            [atlas setPlan:plan];
            [backend combinePackagePreviewsAsync:reviews];
            assert(![probe wait]);
            [backend checkTransactionAsync:atlas];
            assert(![probe wait]);
        }
        // The preceding install supplied exactly what Atlas needed.
        [atlas setPlan:[original stringByAppendingString:
            @"Inst lumen-sample-engine (1.0 Sample [all])\nConf lumen-sample-engine (1.0 Sample [all])\n"]];
        [backend combinePackagePreviewsAsync:reviews];
        assert([[probe wait] isOk]);
        [backend checkTransactionAsync:atlas];
        assert([probe wait] == atlas && [[atlas plan] isEqual:original]);
    }
    [backend combinePackagePreviewsAsync:reviews];
    StoreTransactionPreview *batch = [probe wait];
    assert([batch isOk] && [[batch batchTargets] isEqual:names] && [[batch action] isEqual:action]);
    [backend checkTransactionAsync:batch];
    assert([probe wait] == batch);
    puts([[batch planDigest] UTF8String]);
    [backend release];
    [probe release];
    [pool drain];
    return 0;
}
