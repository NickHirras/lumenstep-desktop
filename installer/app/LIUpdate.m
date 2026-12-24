// SPDX-License-Identifier: GPL-2.0-or-later
#import "LIUpdate.h"

const NSTimeInterval LIUpdateCheckLimit = 6;

static NSString *LIUpdateString(NSDictionary *report, NSString *key) {
    id value = [report isKindOfClass:[NSDictionary class]] ? [report objectForKey:key] : nil;
    return [value isKindOfClass:[NSString class]] ? value : nil;
}

BOOL LIUpdateVersionIsValid(NSString *version) {
    if (![version isKindOfClass:[NSString class]] || ![version length] || [version length] > 64) return NO;
    NSCharacterSet *digits = [NSCharacterSet characterSetWithCharactersInString:@"0123456789"];
    NSCharacterSet *others = [[NSCharacterSet characterSetWithCharactersInString:
        @"0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ.+~:-"] invertedSet];
    return [digits characterIsMember:[version characterAtIndex:0]]
        && [version rangeOfCharacterFromSet:others].location == NSNotFound;
}

@implementation LIUpdate
- (void)dealloc {
    [version release]; [heard release];
    [super dealloc];
}
- (LIUpdateState)state { return state; }
- (NSString *)version { return state == LIUpdateOffered || state == LIUpdateApplying ? version : nil; }

- (BOOL)begin {
    if (state != LIUpdateIdle) return NO;
    state = LIUpdateChecking;
    return YES;
}

- (void)checkReported:(NSDictionary *)report {
    if (state != LIUpdateChecking || ![LIUpdateString(report, @"event") isEqual:@"available"]) return;
    NSString *found = LIUpdateString(report, @"version");
    [heard release];
    heard = LIUpdateVersionIsValid(found) ? [found copy] : nil;
}

- (void)checkEnded {
    if (state != LIUpdateChecking) return;
    [version release];
    version = heard;
    heard = nil;
    state = version ? LIUpdateOffered : LIUpdateSettled;
}

- (void)settle {
    if (state != LIUpdateApplying) state = LIUpdateSettled;
}

- (NSDictionary *)request {
    if (state != LIUpdateOffered) return nil;
    state = LIUpdateApplying;
    updated = intact = NO;
    return [NSDictionary dictionaryWithObject:version forKey:@"version"];
}

- (void)applyReported:(NSDictionary *)report {
    if (state != LIUpdateApplying) return;
    NSString *event = LIUpdateString(report, @"event");
    if ([event isEqual:@"updated"]) updated = [LIUpdateString(report, @"version") isEqual:version];
    else if ([event isEqual:@"failed"]) intact = [LIUpdateString(report, @"installer") isEqual:@"intact"];
}

- (LIUpdateOutcome)applyEnded:(int)status {
    if (state != LIUpdateApplying) return LIUpdateKept;
    state = LIUpdateSettled;
    if (updated && status == 0) return LIUpdateDone;
    return intact && !updated ? LIUpdateKept : LIUpdateBroken;
}
@end

NSString *LIResumeNote(NSString *language, NSString *keyboard) {
    NSMutableDictionary *note = [NSMutableDictionary dictionaryWithObject:[NSNumber numberWithInt:1] forKey:@"resume"];
    if (language) [note setObject:language forKey:@"language"];
    if (keyboard) [note setObject:keyboard forKey:@"keyboard"];
    NSData *data = [NSJSONSerialization dataWithJSONObject:note options:0 error:NULL];
    return [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
}

NSDictionary *LIResumeAnswers(NSString *note) {
    NSData *data = [note dataUsingEncoding:NSUTF8StringEncoding];
    if (![data length] || [data length] > 1024) return nil;
    id read = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![read isKindOfClass:[NSDictionary class]]) return nil;
    id form = [read objectForKey:@"resume"];
    if (![form isKindOfClass:[NSNumber class]] || [form intValue] != 1) return nil;
    NSMutableDictionary *answers = [NSMutableDictionary dictionary];
    for (NSString *key in [NSArray arrayWithObjects:@"language", @"keyboard", nil]) {
        NSString *value = LIUpdateString(read, key);
        if ([value length] && [value length] <= 128) [answers setObject:value forKey:key];
    }
    return answers;
}
