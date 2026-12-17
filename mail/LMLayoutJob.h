// SPDX-License-Identifier: GPL-2.0-or-later
#import <Foundation/Foundation.h>

// One cancellable, private pipe pair per message. No mail in files or argv.
@interface LMLayoutJob : NSOperation {
    id receiver;
    NSDictionary *payload;
    NSTask *worker;
    NSArray *key;
    NSDictionary *result;
}
- (id)initWithTarget:(id)target key:(NSArray *)identifier row:(NSDictionary *)row pictures:(BOOL)allow;
- (NSArray *)key;
- (NSDictionary *)result;
@end
