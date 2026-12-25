// SPDX-License-Identifier: GPL-2.0-or-later
#import "LFModel.h"
#import "../../kit/LumenAccount.inc"
#import "../../kit/LumenPlaces.inc"

NSString *const LFHello = @"hello", *const LFInternet = @"internet", *const LFPlace = @"place",
    *const LFName = @"name", *const LFPassword = @"password";
NSString *const LFCodeSlow = @"slow";

NSArray *LFSteps(BOOL online) {
    return online ? [NSArray arrayWithObjects:LFHello, LFPlace, LFName, LFPassword, nil]
                  : [NSArray arrayWithObjects:LFHello, LFInternet, LFPlace, LFName, LFPassword, nil];
}

NSString *LFStepFrom(NSString *step, NSInteger direction, BOOL online) {
    // From a step that is left out now, such as the network page after a
    // cable was plugged in, the neighbors are the ones it had.
    NSArray *all = LFSteps(NO), *shown = LFSteps(online);
    NSUInteger at = [all indexOfObject:step];
    if (at == NSNotFound) return nil;
    for (NSInteger i = (NSInteger)at + direction; i >= 0 && i < (NSInteger)[all count]; i += direction) {
        if ([shown containsObject:[all objectAtIndex:i]]) return [all objectAtIndex:i];
    }
    return nil;
}

NSString *LFZoneFromLink(NSString *target) {
    NSRange tables = [target rangeOfString:@"/zoneinfo/" options:NSBackwardsSearch];
    if (tables.location == NSNotFound) return nil;
    NSString *zone = [target substringFromIndex:NSMaxRange(tables)];
    if (![zone length] || [zone hasPrefix:@"/"] || [zone rangeOfString:@".."].location != NSNotFound) return nil;
    return zone;
}

NSString *LFCountryForLayout(LMPlaces *places, NSString *layouts) {
    // A session with two layouts names them together. The first is the one in use.
    NSString *layout = [[(layouts ?: @"") componentsSeparatedByString:@","] objectAtIndex:0];
    NSString *code = [layout uppercaseString];
    return [places knowsCountry:code] ? code : nil;
}

static NSString *LFWord(NSDictionary *report, NSString *key) {
    id value = [report isKindOfClass:[NSDictionary class]] ? [report objectForKey:key] : nil;
    return [value isKindOfClass:[NSString class]] ? value : nil;
}

LFStatus LFStatusFrom(NSArray *reports) {
    for (NSDictionary *report in reports) {
        NSString *event = LFWord(report, @"event");
        if ([event isEqual:@"status"]) {
            id armed = [report objectForKey:@"armed"];
            // Only a plain yes keeps the flow going.
            return [armed isKindOfClass:[NSNumber class]] && [armed boolValue] ? LFStatusDue : LFStatusDone;
        }
        if ([event isEqual:@"failed"])
            return [LFWord(report, @"code") isEqual:@"refused"] ? LFStatusDone : LFStatusUnknown;
    }
    return LFStatusUnknown;
}

NSData *LFFinishRequest(NSString *name, NSString *login, NSString *password, NSString *zone) {
    NSString *full = LMAccountPlainName(name);
    if (![full length] || !LMAccountLoginIsValid(login, nil) || !LMAccountPasswordIsValid(password) || ![zone length])
        return nil;
    return [NSJSONSerialization dataWithJSONObject:[NSDictionary dictionaryWithObjectsAndKeys:
        full, @"name", login, @"login", password, @"password", zone, @"timezone", nil] options:0 error:NULL];
}

NSString *LFFinishCode(NSArray *reports) {
    NSString *code = nil;
    for (NSDictionary *report in reports) {
        NSString *event = LFWord(report, @"event");
        if ([event isEqual:@"signed-in"]) return nil;
        // The last word counts: "finished" may be followed by a failed sign-in.
        if ([event isEqual:@"failed"]) code = LFWord(report, @"code") ?: @"failed";
    }
    return code ?: @"failed";
}

BOOL LFFinishNeedsStatus(NSString *code) { return ![code isEqual:@"sign-in"]; }

NSArray *LFFinishCodes(void) {
    return [NSArray arrayWithObjects:@"name", @"login", @"password", @"taken", @"timezone", @"home", @"account",
        @"rules", @"refused", @"unavailable", @"bad-request", @"sign-in", @"failed", LFCodeSlow, nil];
}

@implementation LFFailure
- (void)dealloc {
    [code release]; [step release]; [sentence release]; [stop release];
    [super dealloc];
}
+ (LFFailure *)failureForCode:(NSString *)code status:(LFStatus)status {
    LFFailure *failure = [[self new] autorelease];
    failure->code = [(code ?: @"failed") copy];
    code = failure->code;
    // Whatever went wrong, an account that exists ends first start: the
    // sign-in screen comes up with it. Not knowing is treated the same, and
    // the session starts the flow again if first start turns out to be due.
    if ([code isEqual:@"sign-in"] || status != LFStatusDue) {
        failure->exits = YES;
        return failure;
    }
    NSDictionary *answers = [NSDictionary dictionaryWithObjectsAndKeys:
        @"problem.name", @"name", @"problem.signIn", @"login", @"problem.taken", @"taken",
        @"problem.home", @"home", @"problem.password", @"password", nil];
    NSString *sentence = [answers objectForKey:code];
    if (sentence) {
        failure->sentence = [sentence copy];
        failure->step = [([code isEqual:@"password"] ? LFPassword : LFName) copy];
        failure->signInName = ![code isEqual:@"password"] && ![code isEqual:@"name"];
    } else if ([code isEqual:@"timezone"]) {
        failure->stop = @"stop.zone";
        failure->step = [LFPlace copy];
    } else {
        failure->stop = [code isEqual:LFCodeSlow] ? @"stop.slow" : @"stop.account";
    }
    return failure;
}
@end

static id LFScrub(id value) {
    if ([value isKindOfClass:[NSDictionary class]]) {
        NSSet *typed = [NSSet setWithObjects:@"password", @"name", @"login", nil];
        NSMutableDictionary *copy = [NSMutableDictionary dictionary];
        for (NSString *key in value) {
            if (![typed containsObject:key]) [copy setObject:LFScrub([value objectForKey:key]) forKey:key];
        }
        return copy;
    }
    if ([value isKindOfClass:[NSArray class]]) {
        NSMutableArray *copy = [NSMutableArray array];
        for (id item in value) [copy addObject:LFScrub(item)];
        return copy;
    }
    return value;
}

NSString *LFDetails(NSArray *events) {
    NSMutableString *text = [NSMutableString stringWithString:@"LumenStep first start details\n\n"];
    [text appendString:@"This report has no passwords, no names and no sign-in names.\n\n"];
    [text appendString:@"What the pages saw\n"];
    for (id event in events) {
        NSData *data = [NSJSONSerialization dataWithJSONObject:LFScrub(event) options:0 error:NULL];
        if (data) [text appendFormat:@"%@\n",
            [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease]];
    }
    return text;
}
