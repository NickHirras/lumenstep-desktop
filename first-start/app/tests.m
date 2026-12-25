// SPDX-License-Identifier: GPL-2.0-or-later
// The first-start pages' decisions, checked without a display: the order of
// the questions, what each answer from first-start/ask means for the flow,
// and what the saved details leave out. Run by first-start/app/unit-test.
#import "LFModel.h"

static int failures;

#define CHECK(...) do { \
    if (!(__VA_ARGS__)) { failures++; fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #__VA_ARGS__); } \
} while (0)

#define SAME(actual, ...) do { \
    id a_ = (actual), e_ = (__VA_ARGS__); \
    if (!(a_ == e_ || [a_ isEqual:e_])) { \
        failures++; \
        fprintf(stderr, "%s:%d: %s is \"%s\", expected \"%s\"\n", __FILE__, __LINE__, #actual, \
            [[a_ description] UTF8String], [[e_ description] UTF8String]); \
    } \
} while (0)

static NSArray *Said(NSString *lines) {
    NSMutableArray *reports = [NSMutableArray array];
    for (NSString *line in [lines componentsSeparatedByString:@"\n"]) {
        id report = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding]
                                                    options:0 error:NULL];
        if (report) [reports addObject:report];
    }
    return reports;
}

static void testOrder(void) {
    NSArray *offline = [NSArray arrayWithObjects:LFHello, LFInternet, LFPlace, LFName, LFPassword, nil];
    NSArray *online = [NSArray arrayWithObjects:LFHello, LFPlace, LFName, LFPassword, nil];
    SAME(LFSteps(NO), offline);
    // A computer that is online already is not asked for a network.
    SAME(LFSteps(YES), online);
    for (int connected = 0; connected < 2; connected++) {
        NSArray *steps = connected ? online : offline;
        for (NSUInteger i = 0; i < [steps count]; i++) {
            NSString *next = i + 1 < [steps count] ? [steps objectAtIndex:i + 1] : nil;
            NSString *before = i ? [steps objectAtIndex:i - 1] : nil;
            SAME(LFStepFrom([steps objectAtIndex:i], 1, connected), next);
            SAME(LFStepFrom([steps objectAtIndex:i], -1, connected), before);
        }
    }
    // The network page joined a network, or a cable went in while it showed:
    // the way on from it is the same, and the way back from the next page skips it.
    SAME(LFStepFrom(LFInternet, 1, YES), LFPlace);
    SAME(LFStepFrom(LFInternet, -1, YES), LFHello);
    SAME(LFStepFrom(LFPlace, -1, YES), LFHello);
    // The first page has no way back, and the last no way on but making the account.
    CHECK(LFStepFrom(LFHello, -1, NO) == nil);
    CHECK(LFStepFrom(LFPassword, 1, NO) == nil);
    CHECK(LFStepFrom(@"elsewhere", 1, NO) == nil);
}

static void testZone(void) {
    SAME(LFZoneFromLink(@"/usr/share/zoneinfo/America/Chicago"), @"America/Chicago");
    SAME(LFZoneFromLink(@"../usr/share/zoneinfo/Europe/Berlin"), @"Europe/Berlin");
    SAME(LFZoneFromLink(@"/usr/share/zoneinfo/Etc/UTC"), @"Etc/UTC");
    CHECK(LFZoneFromLink(nil) == nil);
    CHECK(LFZoneFromLink(@"") == nil);
    CHECK(LFZoneFromLink(@"/etc/somewhere") == nil);
    CHECK(LFZoneFromLink(@"/usr/share/zoneinfo/") == nil);
    CHECK(LFZoneFromLink(@"/usr/share/zoneinfo/../../etc/passwd") == nil);

    LMPlaces *places = [[[LMPlaces alloc] initWithTable:
        @"Chicago\tIllinois\tUnited States\tUS\tAmerica/Chicago\n"
        @"Berlin\t\tGermany\tDE\tEurope/Berlin\n" locale:@"en_US"] autorelease];
    CHECK([places count] == 2);
    SAME(LFCountryForLayout(places, @"de"), @"DE");
    // Two layouts are named together. The first is the one in use.
    SAME(LFCountryForLayout(places, @"us,de"), @"US");
    CHECK(LFCountryForLayout(places, @"latam") == nil);
    CHECK(LFCountryForLayout(places, nil) == nil);
    CHECK(LFCountryForLayout(places, @"") == nil);
}

static void testStatus(void) {
    CHECK(LFStatusFrom(Said(@"{\"event\": \"status\", \"armed\": true}")) == LFStatusDue);
    // Somebody has an account.
    CHECK(LFStatusFrom(Said(@"{\"event\": \"failed\", \"code\": \"refused\"}")) == LFStatusDone);
    CHECK(LFStatusFrom(Said(@"{\"event\": \"status\", \"armed\": false}")) == LFStatusDone);
    // Only a plain yes keeps the flow going.
    CHECK(LFStatusFrom(Said(@"{\"event\": \"status\", \"armed\": \"yes\"}")) == LFStatusDone);
    CHECK(LFStatusFrom(Said(@"{\"event\": \"status\"}")) == LFStatusDone);
    // No helper answered, or nothing was said at all.
    CHECK(LFStatusFrom(Said(@"{\"event\": \"failed\", \"code\": \"unavailable\"}")) == LFStatusUnknown);
    CHECK(LFStatusFrom(Said(@"{\"event\": \"failed\"}")) == LFStatusUnknown);
    CHECK(LFStatusFrom([NSArray array]) == LFStatusUnknown);
    CHECK(LFStatusFrom(nil) == LFStatusUnknown);
    CHECK(LFStatusFrom([NSArray arrayWithObject:@"armed"]) == LFStatusUnknown);
}

static void testRequest(void) {
    NSData *data = LFFinishRequest(@"  Maya   Lin ", @"maya", @"correct horse", @"America/Chicago");
    NSDictionary *request = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    NSDictionary *wanted = [NSDictionary dictionaryWithObjectsAndKeys:@"Maya Lin", @"name", @"maya", @"login",
        @"correct horse", @"password", @"America/Chicago", @"timezone", nil];
    SAME(request, wanted);
    // Nothing is asked of the helper that its own rules would turn down.
    CHECK(LFFinishRequest(@"", @"maya", @"correct horse", @"America/Chicago") == nil);
    CHECK(LFFinishRequest(@":::", @"maya", @"correct horse", @"America/Chicago") == nil);
    CHECK(LFFinishRequest(@"Maya", @"Maya", @"correct horse", @"America/Chicago") == nil);
    CHECK(LFFinishRequest(@"Maya", @"", @"correct horse", @"America/Chicago") == nil);
    CHECK(LFFinishRequest(@"Maya", nil, @"correct horse", @"America/Chicago") == nil);
    CHECK(LFFinishRequest(@"Maya", @"maya", @"short", @"America/Chicago") == nil);
    CHECK(LFFinishRequest(@"Maya", @"maya", @"two\nlines of it", @"America/Chicago") == nil);
    CHECK(LFFinishRequest(@"Maya", @"maya", nil, @"America/Chicago") == nil);
    CHECK(LFFinishRequest(@"Maya", @"maya", @"correct horse", nil) == nil);
    CHECK(LFFinishRequest(@"Maya", @"maya", @"correct horse", @"") == nil);
    // A name in another script keeps its letters, and signs in under a plain name.
    data = LFFinishRequest(@"山田 花子", LMAccountLoginFromName(@"山田 花子", nil), @"correct horse", @"Asia/Tokyo");
    request = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    SAME([request objectForKey:@"name"], @"山田 花子");
    SAME([request objectForKey:@"login"], @"user");
}

static void testFinish(void) {
    NSString *made = @"{\"event\": \"finished\", \"login\": \"maya\", \"home\": \"new\", \"copy\": \"saved\"}\n";
    // Signed in: nothing went wrong.
    CHECK(LFFinishCode(Said([made stringByAppendingString:@"{\"event\": \"signed-in\"}"])) == nil);
    // The account exists and signing in failed.
    SAME(LFFinishCode(Said([made stringByAppendingString:@"{\"event\": \"failed\", \"code\": \"sign-in\"}"])), @"sign-in");
    SAME(LFFinishCode(Said(@"{\"event\": \"failed\", \"code\": \"taken\"}")), @"taken");
    // A helper that died part way said nothing, or half of it.
    SAME(LFFinishCode([NSArray array]), @"failed");
    SAME(LFFinishCode(nil), @"failed");
    SAME(LFFinishCode(Said(made)), @"failed");
    SAME(LFFinishCode(Said(@"{\"event\": \"failed\"}")), @"failed");
    SAME(LFFinishCode(Said(@"{\"event\": \"failed\", \"code\": 7}")), @"failed");
    SAME(LFFinishCode([NSArray arrayWithObject:@"signed-in"]), @"failed");

    CHECK(!LFFinishNeedsStatus(@"sign-in"));
    for (NSString *code in LFFinishCodes())
        if (![code isEqual:@"sign-in"]) CHECK(LFFinishNeedsStatus(code));
}

// One sentence: it ends once, and says nothing after that.
static BOOL OneSentence(NSString *text) {
    NSString *body = [text substringToIndex:[text length] - 1];
    return [text hasSuffix:@"."] && [body rangeOfString:@". "].location == NSNotFound
        && [body rangeOfString:@"\n"].location == NSNotFound;
}

static void testFailures(NSDictionary *words) {
    NSDictionary *answers = [NSDictionary dictionaryWithObjectsAndKeys:
        LFName, @"name", LFName, @"login", LFName, @"taken", LFName, @"home", LFPassword, @"password", nil];
    NSMutableSet *sentences = [NSMutableSet set];
    for (NSString *code in LFFinishCodes()) {
        // With an account in place, or without knowing, the flow is over
        // whatever went wrong: the sign-in screen has someone to offer.
        for (int status = LFStatusDone; status <= LFStatusUnknown; status++) {
            LFFailure *over = [LFFailure failureForCode:code status:(LFStatus)status];
            CHECK(over->exits && !over->step && !over->sentence && !over->stop);
        }
        LFFailure *failure = [LFFailure failureForCode:code status:LFStatusDue];
        SAME(failure->code, code);
        if ([code isEqual:@"sign-in"]) {
            // The account exists by definition.
            CHECK(failure->exits);
            continue;
        }
        CHECK(!failure->exits);
        NSString *step = [answers objectForKey:code];
        if (step) {
            // One answer was at fault: its question comes back, with one
            // plain sentence that has words of its own.
            SAME(failure->step, step);
            CHECK(failure->stop == nil);
            NSString *sentence = failure->sentence ? [words objectForKey:failure->sentence] : nil;
            CHECK(sentence != nil);
            if (sentence) {
                CHECK(OneSentence(sentence));
                CHECK(![sentences containsObject:sentence]);
                [sentences addObject:sentence];
            }
            // A sign-in name that was turned down needs its field to be seen.
            BOOL about = [code isEqual:@"login"] || [code isEqual:@"taken"] || [code isEqual:@"home"];
            CHECK(failure->signInName == about);
        } else {
            // Nothing the person typed was at fault: the page stops, with a
            // reason, one next step and words for both.
            CHECK(failure->stop != nil && failure->sentence == nil);
            for (NSString *part in [NSArray arrayWithObjects:@".title", @".message", @".next", nil]) {
                NSString *text = failure->stop ? [words objectForKey:[failure->stop stringByAppendingString:part]] : nil;
                CHECK(text != nil);
            }
            // Only a time zone the computer does not know leads back to a question.
            SAME(failure->step, [code isEqual:@"timezone"] ? LFPlace : nil);
        }
    }
    SAME([LFFailure failureForCode:LFCodeSlow status:LFStatusDue]->stop, @"stop.slow");
    SAME([LFFailure failureForCode:@"account" status:LFStatusDue]->stop, @"stop.account");
    // A code nobody has heard of, and no code at all, stop like any other failure.
    SAME([LFFailure failureForCode:@"novel" status:LFStatusDue]->stop, @"stop.account");
    SAME([LFFailure failureForCode:nil status:LFStatusDue]->code, @"failed");
    SAME([LFFailure failureForCode:nil status:LFStatusDue]->stop, @"stop.account");
}

static void testDetails(void) {
    NSArray *events = [NSArray arrayWithObjects:
        [NSDictionary dictionaryWithObjectsAndKeys:@"page", @"event", @"name", @"page", nil],
        [NSDictionary dictionaryWithObjectsAndKeys:@"finished", @"event", @"maya", @"login", @"new", @"home", nil],
        [NSDictionary dictionaryWithObjectsAndKeys:@"asked", @"event", @"Maya Lin", @"name",
            @"correct horse", @"password", [NSArray arrayWithObject:
                [NSDictionary dictionaryWithObjectsAndKeys:@"deeper", @"password", @"kept", @"code", nil]], @"within", nil],
        [NSDictionary dictionaryWithObjectsAndKeys:@"failed", @"event", @"taken", @"code", nil], nil];
    NSString *text = LFDetails(events);
    CHECK([text hasPrefix:@"LumenStep first start details\n"]);
    // However the lines are spaced, what is not an answer is kept.
    NSString *flat = [text stringByReplacingOccurrencesOfString:@" " withString:@""];
    CHECK([flat rangeOfString:@"\"code\":\"taken\""].location != NSNotFound);
    CHECK([flat rangeOfString:@"\"home\":\"new\""].location != NSNotFound);
    CHECK([flat rangeOfString:@"\"code\":\"kept\""].location != NSNotFound);
    for (NSString *typed in [NSArray arrayWithObjects:@"correct horse", @"deeper", @"Maya Lin", @"maya", nil])
        CHECK([text rangeOfString:typed].location == NSNotFound);
    CHECK([LFDetails(nil) hasPrefix:@"LumenStep first start details\n"]);
}

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *catalog = argc > 1 ? [NSString stringWithFormat:@"%s/English.lproj/Localizable.strings", argv[1]] : nil;
    NSDictionary *words = [[NSString stringWithContentsOfFile:catalog encoding:NSUTF8StringEncoding error:NULL]
        propertyListFromStringsFileFormat];
    CHECK([words count] > 0);
    testOrder();
    testZone();
    testStatus();
    testRequest();
    testFinish();
    testFailures(words);
    testDetails();
    if (failures) fprintf(stderr, "%d first-start check%s failed\n", failures, failures == 1 ? "" : "s");
    else printf("First start decisions passed\n");
    [pool drain];
    return failures ? 1 : 0;
}
