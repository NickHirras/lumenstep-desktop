// SPDX-License-Identifier: GPL-2.0-or-later
// What the installer decides about a newer installer, checked without a
// display, a network or a package: when there is something to offer, when an
// update counts as done, and what the reopened app accepts. Run by
// installer/app/unit-test.
#import "LIUpdate.h"

static int failures;

#define CHECK(condition) do { \
    if (!(condition)) { failures++; fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #condition); } \
} while (0)

#define SAME(actual, expected) do { \
    id a_ = (actual), e_ = (expected); \
    if (!(a_ == e_ || [a_ isEqual:e_])) { \
        failures++; \
        fprintf(stderr, "%s:%d: %s is \"%s\", expected \"%s\"\n", __FILE__, __LINE__, #actual, \
            [[a_ description] UTF8String], [[e_ description] UTF8String]); \
    } \
} while (0)

static NSDictionary *Report(NSString *event, NSString *key, id value) {
    return [NSDictionary dictionaryWithObjectsAndKeys:event, @"event", value, key, nil];
}

static LIUpdate *Offered(NSString *version) {
    LIUpdate *update = [[LIUpdate new] autorelease];
    [update begin];
    [update checkReported:Report(@"available", @"version", version)];
    [update checkEnded];
    return update;
}

static void TestVersions(void) {
    for (NSString *good in [NSArray arrayWithObjects:@"0.11.0-1", @"0.12.0-1+local.20261224", @"1:2.0~rc1-3", nil])
        CHECK(LIUpdateVersionIsValid(good));
    for (id bad in [NSArray arrayWithObjects:@"", @"-1", @"v1.0", @"1.0 2", @"1.0;reboot", @"1.0\n", @"1.0/..",
                    [@"1" stringByPaddingToLength:65 withString:@"1" startingAtIndex:0],
                    [NSNumber numberWithInt:1], nil])
        CHECK(!LIUpdateVersionIsValid(bad));
}

static void TestCheck(void) {
    // Asked once. Nothing is on offer until the helper has said so and ended.
    LIUpdate *update = [[LIUpdate new] autorelease];
    CHECK([update state] == LIUpdateIdle && ![update version] && ![update request]);
    CHECK([update begin] && [update state] == LIUpdateChecking);
    CHECK(![update begin]);
    [update checkReported:Report(@"available", @"version", @"0.12.0-1")];
    CHECK([update state] == LIUpdateChecking && ![update version]);
    [update checkEnded];
    CHECK([update state] == LIUpdateOffered);
    SAME([update version], @"0.12.0-1");
    CHECK(![update begin]);

    // The newest one already, a failure, a helper that said nothing, and a
    // check that was given up on: all the same, nothing to offer.
    NSArray *quiet = [NSArray arrayWithObjects:Report(@"current", @"installed", @"0.11.0-1"),
        Report(@"failed", @"code", @"unsigned"), Report(@"failed", @"code", @"slow"), [NSDictionary dictionary], nil];
    for (NSDictionary *report in quiet) {
        update = [[LIUpdate new] autorelease];
        [update begin];
        [update checkReported:report];
        [update checkEnded];
        CHECK([update state] == LIUpdateSettled && ![update version] && ![update request] && ![update begin]);
    }

    // An offer is a well-formed version and nothing else.
    for (id version in [NSArray arrayWithObjects:@"", @"latest", @"1.0; rm -rf /", [NSNumber numberWithInt:12],
                        [NSNull null], nil])
        CHECK([Offered(version) state] == LIUpdateSettled);
    // A report that arrives after the answer changes nothing.
    update = Offered(@"0.12.0-1");
    [update checkReported:Report(@"available", @"version", @"9.9-9")];
    [update checkEnded];
    SAME([update version], @"0.12.0-1");
    update = [[LIUpdate new] autorelease];
    [update begin];
    [update checkEnded];
    [update checkReported:Report(@"available", @"version", @"0.12.0-1")];
    [update checkEnded];
    CHECK([update state] == LIUpdateSettled && ![update version]);

    // Not Now is final for this run.
    update = Offered(@"0.12.0-1");
    [update settle];
    CHECK([update state] == LIUpdateSettled && ![update version] && ![update request] && ![update begin]);
}

static void TestApply(void) {
    // The request names the version that was offered, once.
    LIUpdate *update = Offered(@"0.12.0-1");
    SAME([update request], [NSDictionary dictionaryWithObject:@"0.12.0-1" forKey:@"version"]);
    CHECK([update state] == LIUpdateApplying && ![update request]);
    // Nothing stops being an update because someone asks it to.
    [update settle];
    CHECK([update state] == LIUpdateApplying);
    [update applyReported:Report(@"progress", @"stage", @"download")];
    [update applyReported:Report(@"updated", @"version", @"0.12.0-1")];
    CHECK([update applyEnded:0] == LIUpdateDone && [update state] == LIUpdateSettled);

    // Done takes the helper's word for that version and a clean exit.
    update = Offered(@"0.12.0-1");
    [update request];
    [update applyReported:Report(@"updated", @"version", @"0.13.0-1")];
    CHECK([update applyEnded:0] == LIUpdateBroken);
    update = Offered(@"0.12.0-1");
    [update request];
    [update applyReported:Report(@"updated", @"version", @"0.12.0-1")];
    CHECK([update applyEnded:1] == LIUpdateBroken);
    update = Offered(@"0.12.0-1");
    [update request];
    CHECK([update applyEnded:0] == LIUpdateBroken);

    // A failure carries on only when the helper says the old installer is whole.
    update = Offered(@"0.12.0-1");
    [update request];
    [update applyReported:[NSDictionary dictionaryWithObjectsAndKeys:@"failed", @"event", @"download", @"code",
                           @"intact", @"installer", nil]];
    CHECK([update applyEnded:1] == LIUpdateKept && [update state] == LIUpdateSettled && ![update begin]);
    for (id word in [NSArray arrayWithObjects:@"unknown", @"", [NSNumber numberWithBool:YES], nil]) {
        update = Offered(@"0.12.0-1");
        [update request];
        [update applyReported:Report(@"failed", @"installer", word)];
        CHECK([update applyEnded:1] == LIUpdateBroken);
    }
    update = Offered(@"0.12.0-1");
    [update request];
    CHECK([update applyEnded:137] == LIUpdateBroken);
}

static void TestResume(void) {
    NSDictionary *answers = LIResumeAnswers(LIResumeNote(@"Deutsch", @"de:nodeadkeys"));
    SAME(answers, ([NSDictionary dictionaryWithObjectsAndKeys:@"Deutsch", @"language", @"de:nodeadkeys", @"keyboard", nil]));
    // An answer that was never given is simply not there.
    SAME(LIResumeAnswers(LIResumeNote(nil, @"us")), [NSDictionary dictionaryWithObject:@"us" forKey:@"keyboard"]);
    SAME(LIResumeAnswers(LIResumeNote(nil, nil)), [NSDictionary dictionary]);
    // Anything that is not a note from this app is no note at all.
    for (NSString *note in [NSArray arrayWithObjects:@"", @"yes", @"[]", @"{}", @"{\"resume\":2,\"keyboard\":\"us\"}",
                            @"{\"resume\":\"1\",\"keyboard\":\"us\"}", @"{\"keyboard\":\"us\"}", nil])
        CHECK(LIResumeAnswers(note) == nil);
    CHECK(LIResumeAnswers(nil) == nil);
    // Values of the wrong kind, or too long to be a name, are left out. A
    // password could not ride along: only these two answers are read.
    NSString *odd = [NSString stringWithFormat:@"{\"resume\":1,\"language\":7,\"keyboard\":\"%@\",\"password\":\"x\"}",
                     [@"k" stringByPaddingToLength:129 withString:@"k" startingAtIndex:0]];
    SAME(LIResumeAnswers(odd), [NSDictionary dictionary]);
    CHECK(LIResumeAnswers([@"{\"resume\":1,\"keyboard\":\"" stringByPaddingToLength:2000 withString:@"u" startingAtIndex:0]) == nil);
    CHECK([LIResumeNote(@"English", @"us") rangeOfString:@"\n"].location == NSNotFound);
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    CHECK(LIUpdateCheckLimit > 0 && LIUpdateCheckLimit <= 10);
    TestVersions();
    TestCheck();
    TestApply();
    TestResume();
    [pool release];
    if (failures) { fprintf(stderr, "%d installer update checks failed\n", failures); return 1; }
    printf("Installer update decisions passed\n");
    return 0;
}
