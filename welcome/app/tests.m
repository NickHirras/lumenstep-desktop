// SPDX-License-Identifier: GPL-2.0-or-later
// Welcome's decisions, checked without a display: which steps are offered and
// in what order, which accounts count as added, and what the last page says.
// Run by welcome/app/unit-test.
#import "LWModel.h"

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

static NSDictionary *State(NSArray *pages, NSString *name, BOOL picture);
// The same answer from a computer with a camera.
static NSDictionary *StateWithCamera(NSArray *pages, id camera) {
    NSMutableDictionary *state = [NSMutableDictionary dictionaryWithDictionary:State(pages, @"Alex", NO)];
    [state setObject:camera forKey:@"camera"];
    return state;
}

static NSDictionary *State(NSArray *pages, NSString *name, BOOL picture) {
    // A one-pixel PNG, as the helper would send a picture.
    NSString *photo = @"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==";
    return [NSDictionary dictionaryWithObjectsAndKeys:@"state", @"event", pages, @"pages", name, @"name",
        @"A", @"initial", [NSNumber numberWithBool:picture], @"picture", picture ? photo : @"", @"photo", nil];
}

// Google accounts, each with Google Drive on, off or, with an empty word, not there to turn on.
static NSDictionary *AccountsWithDrive(NSArray *addresses, NSString *drive) {
    NSMutableArray *listed = [NSMutableArray array];
    for (NSString *address in addresses)
        [listed addObject:[NSDictionary dictionaryWithObjectsAndKeys:address, @"email", @"Google", @"provider",
            drive, @"drive", nil]];
    return [NSDictionary dictionaryWithObjectsAndKeys:@"accounts", @"event", listed, @"accounts", nil];
}

static NSDictionary *Accounts(NSArray *addresses) { return AccountsWithDrive(addresses, @""); }

// The whole flow as a line of page names, walked forward.
static NSString *Walk(LWModel *model) {
    NSMutableArray *pages = [NSMutableArray array];
    for (NSString *page = LWWelcome; page; page = [model pageAfter:page]) [pages addObject:page];
    return [pages componentsJoinedByString:@" "];
}

static NSString *Lines(NSArray *lines) {
    return [[lines valueForKey:@"description"] componentsJoinedByString:@" "];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSArray *all = [NSArray arrayWithObjects:@"report", @"assistant", @"accounts", @"picture", @"fingerprint", nil];
    NSArray *offline = [all arrayByAddingObject:@"internet"];

    // Every step this computer offers, in Welcome's order, whatever order they arrive in.
    LWModel *model = [[LWModel new] autorelease];
    CHECK([model takeState:State(all, @"Alex", NO)]);
    SAME(Walk(model), @"welcome picture accounts assistant report way done");
    SAME(model->name, @"Alex");
    SAME(model->initial, @"A");
    CHECK(!model->hasPicture && !model->photo);
    SAME([model pageBefore:LWDone], LWWay);
    SAME([model pageBefore:LWWay], LWReport);
    SAME([model pageBefore:LWPicture], LWWelcome);
    CHECK(![model pageBefore:LWWelcome] && ![model pageAfter:LWDone] && ![model pageAfter:@"elsewhere"]);

    // Offline with Wi-Fi to join, the network comes first, before the picture.
    CHECK([model takeState:State(offline, @"Alex", NO)]);
    SAME(Walk(model), @"welcome internet picture accounts assistant report way done");
    SAME([model pageBefore:LWPicture], LWInternet);
    SAME([model pageBefore:LWInternet], LWWelcome);
    // Found online after all by the time its page is reached, it is left out like any other step.
    [model withdraw:LWInternet];
    SAME(Walk(model), @"welcome picture accounts assistant report way done");
    // On a computer that offers nothing else it is still a step, with the way and the last page after it.
    CHECK([model takeState:State([NSArray arrayWithObject:@"internet"], @"Alex", NO)]);
    SAME(Walk(model), @"welcome internet way done");
    SAME(Lines([model later]), @"done.later.internet");
    model->internetOn = YES;
    SAME(Lines([model did]), @"done.did.internet");
    SAME(Lines([model later]), @"");
    model->internetOn = NO;
    // A step this computer cannot do is not shown, and the way back skips it too.
    CHECK([model takeState:State([NSArray arrayWithObjects:@"picture", @"assistant", nil], @"", NO)]);
    SAME(Walk(model), @"welcome picture assistant way done");
    SAME([model pageBefore:LWAssistant], LWPicture);
    CHECK(!model->name && ![model offers:LWAccounts] && [model offers:LWAssistant]);
    // A report that could not be put together is left out once that is known.
    CHECK([model takeState:State(all, @"Alex", NO)]);
    [model withdraw:LWReport];
    SAME(Walk(model), @"welcome picture accounts assistant way done");
    SAME([model pageBefore:LWWay], LWAssistant);
    // The way around the desktop is not a step: it is offered nothing, and cannot be asked for or left out.
    CHECK(![model offers:LWWay]);
    CHECK([model takeState:State([NSArray arrayWithObjects:@"way", @"picture", nil], @"Alex", NO)]);
    SAME(Walk(model), @"welcome picture way done");
    // A report this account has already sent is not named by the helper, so it is neither asked for nor left for later.
    CHECK([model takeState:State([NSArray arrayWithObjects:@"picture", @"accounts", @"assistant", nil], @"Alex", NO)]);
    SAME(Walk(model), @"welcome picture accounts assistant way done");
    SAME(Lines([model later]), @"done.later.picture done.later.accounts done.later.assistant");
    // With nothing to set up there is one page, and it is the last.
    CHECK([model takeState:State([NSArray array], @"Alex", NO)]);
    SAME(Walk(model), @"welcome");
    // Anything that is not the helper's answer is refused, and changes nothing.
    CHECK(![model takeState:[NSDictionary dictionaryWithObject:@"problem" forKey:@"event"]]);
    CHECK(![model takeState:[NSDictionary dictionaryWithObjectsAndKeys:@"state", @"event", @"picture", @"pages", nil]]);
    SAME(Walk(model), @"welcome");

    // A camera is offered for the picture, and only for the picture.
    model = [[LWModel new] autorelease];
    CHECK([model takeState:State(all, @"Alex", NO)] && !model->camera);
    CHECK([model takeState:StateWithCamera(all, @"/dev/video0")]);
    SAME(model->camera, @"/dev/video0");
    CHECK([model takeState:StateWithCamera(all, @"")] && !model->camera);
    CHECK([model takeState:StateWithCamera(all, [NSNumber numberWithBool:YES])] && !model->camera);
    CHECK([model takeState:StateWithCamera([NSArray arrayWithObjects:@"accounts", @"report", nil], @"/dev/video0")]
        && !model->camera);
    // Taking a photo happens inside the picture step. Its two pages are no steps of their own:
    // the camera leads to the photo, using the photo leads back to the pictures, and so does giving it up.
    CHECK([model takeState:StateWithCamera(all, @"/dev/video0")]);
    SAME(Walk(model), @"welcome picture accounts assistant report way done");
    SAME([model pageAfter:LWPhoto], LWTaken);
    SAME([model pageAfter:LWTaken], LWPicture);
    SAME([model pageBefore:LWPhoto], LWPicture);
    SAME([model pageBefore:LWTaken], LWPicture);
    SAME([model pageAfter:LWPicture], LWAccounts);

    // Skipping everything: the last page says where each step lives, and claims nothing.
    model = [[LWModel new] autorelease];
    [model takeState:State(all, @"Alex", NO)];
    SAME([model takeAccounts:Accounts([NSArray array])], [NSArray array]);
    SAME(Lines([model did]), @"");
    SAME(Lines([model later]), @"done.later.picture done.later.accounts done.later.assistant done.later.report");

    // Doing everything.
    model->pictureSet = model->assistantOpened = model->reportSent = YES;
    SAME([model takeAccounts:Accounts([NSArray arrayWithObject:@"alex@example.com"])],
        [NSArray arrayWithObject:@"alex@example.com"]);
    SAME(Lines([model did]), @"done.did.picture done.did.account(alex@example.com) done.did.assistant done.did.report");
    SAME(Lines([model later]), @"");
    // The same list again adds nothing. A second account is counted, not named.
    SAME([model takeAccounts:Accounts([NSArray arrayWithObject:@"alex@example.com"])], [NSArray array]);
    NSArray *two = [NSArray arrayWithObjects:@"alex@example.com", @"alex@work.example", nil];
    SAME([model takeAccounts:Accounts(two)], [NSArray arrayWithObject:@"alex@work.example"]);
    SAME([model accountsAdded], two);
    CHECK([Lines([model did]) rangeOfString:@"done.did.accounts(2)"].location != NSNotFound);

    // The network is the first thing the last page speaks of, joined or left for later. A computer
    // that was online, or has no Wi-Fi, was offered none, and the page says nothing about it.
    model = [[LWModel new] autorelease];
    [model takeState:State(offline, @"Alex", NO)];
    [model takeAccounts:Accounts([NSArray array])];
    SAME(Lines([model later]),
        @"done.later.internet done.later.picture done.later.accounts done.later.assistant done.later.report");
    model->internetOn = model->pictureSet = YES;
    SAME(Lines([model did]), @"done.did.internet done.did.picture");
    SAME(Lines([model later]), @"done.later.accounts done.later.assistant done.later.report");
    [model withdraw:LWInternet];
    SAME(Lines([model did]), @"done.did.picture");

    // Opened again later: what was already there is neither claimed nor left for later.
    model = [[LWModel new] autorelease];
    [model takeState:State(all, @"Alex", YES)];
    CHECK(model->hasPicture && [model->photo length] > 20);
    SAME([model takeAccounts:Accounts([NSArray arrayWithObject:@"alex@example.com"])], [NSArray array]);
    SAME([model accountsAdded], [NSArray array]);
    SAME(Lines([model did]), @"");
    SAME(Lines([model later]), @"done.later.assistant done.later.report");
    // Google Drive is a switch on an account that is connected, from now or from before.
    // While it is off the last page says where it is, and not once it is on.
    NSArray *alex = [NSArray arrayWithObject:@"alex@example.com"];
    [model takeAccounts:AccountsWithDrive(alex, @"off")];
    SAME(Lines([model later]), @"done.later.drive done.later.assistant done.later.report");
    SAME(Lines([model did]), @"");
    [model takeAccounts:AccountsWithDrive(alex, @"on")];
    SAME(Lines([model later]), @"done.later.assistant done.later.report");
    [model takeAccounts:AccountsWithDrive(alex, @"off")];
    [model takeAccounts:Accounts([NSArray array])];
    CHECK(!model->driveOff);
    [model takeAccounts:Accounts(alex)];
    // A step this computer does not offer is not left for later either.
    [model withdraw:LWReport];
    SAME(Lines([model later]), @"done.later.assistant");
    // An account with no address is listed by its service, once.
    NSDictionary *unnamed = [NSDictionary dictionaryWithObjectsAndKeys:@"accounts", @"event",
        [NSArray arrayWithObjects:[NSDictionary dictionaryWithObject:@"Nextcloud" forKey:@"provider"],
            [NSDictionary dictionaryWithObject:@"Nextcloud" forKey:@"provider"], @"stray", nil], @"accounts", nil];
    SAME([model takeAccounts:unnamed], [NSArray arrayWithObject:@"Nextcloud"]);
    CHECK(![model takeAccounts:[NSDictionary dictionaryWithObject:@"problem" forKey:@"event"]]);
    SAME(model->accounts, [NSArray arrayWithObject:@"Nextcloud"]);

    [pool drain];
    if (failures) { fprintf(stderr, "%d Welcome checks failed\n", failures); return 1; }
    printf("Welcome step order, accounts and summary passed\n");
    return 0;
}
