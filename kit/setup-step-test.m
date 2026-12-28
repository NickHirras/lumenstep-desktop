// SPDX-License-Identifier: LGPL-2.1-or-later
// The steps several setup flows share: their views, their words, and the
// Wi-Fi and time zone steps against stand-in helpers. No network is asked and
// no clock is read but this process's own.
#import <LumenStep/LumenPlaces.inc>
#import <LumenStep/LumenHelper.inc>
#import <LumenStep/LumenConnect.inc>
#import <LumenStep/LumenTimeZone.inc>

static NSString *folder;

static void put(NSString *name, NSString *text) {
    NSCAssert([text writeToFile:[folder stringByAppendingPathComponent:name] atomically:YES
                       encoding:NSUTF8StringEncoding error:NULL], @"%@ written", name);
}
static NSString *got(NSString *name) {
    return [NSString stringWithContentsOfFile:[folder stringByAppendingPathComponent:name]
                                     encoding:NSUTF8StringEncoding error:NULL];
}

// The app's side of a step: it shows the pages and keeps what it is told.
@interface Owner : NSObject <LMSetupFlowDelegate, LMConnectOwner> {
@public
    LMSetupFlow *flow;
    NSMutableArray *shown, *outcomes, *heard, *asked;
    NSUInteger checks;
}
@end
@implementation Owner
- (void)setupFlow:(LMSetupFlow *)view perform:(LMSetupAction)action {}
- (void)setupStep:(id)step present:(LMSetupPage *)page forward:(BOOL)forward {
    [shown addObject:[NSString stringWithFormat:@"%@%@", forward ? @"" : @"<", page->identifier]];
    [flow setBusy:NO];
    [flow present:page forward:forward animated:NO];
}
- (void)setupStep:(id)step finished:(LMSetupStepOutcome)outcome {
    [outcomes addObject:outcome == LMSetupStepForward ? @"forward" : @"back"];
}
- (void)setupStep:(id)step heard:(NSDictionary *)report { [heard addObject:report]; }
- (NSArray *)connectStep:(LMConnectStep *)step commandFor:(NSString *)action {
    [asked addObject:action];
    return [NSArray arrayWithObjects:@"/bin/sh", [folder stringByAppendingPathComponent:@"helper"], action, nil];
}
- (void)connectStepDidCheck:(LMConnectStep *)step { checks++; }
- (void)saveDetails:(id)sender {}
@end

#define WAIT(condition) do { \
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:10]; \
    while (!(condition) && [limit timeIntervalSinceNow] > 0) \
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]]; \
    NSCAssert(condition, @"waited for: %s", #condition); \
} while (0)

static NSString *at(LMSetupFlow *flow) { return [flow page]->identifier; }
static BOOL says(NSString *have, NSString *want) { return have == want || [have isEqual:want]; }

// Words that say which role they fill, with the places the step fills in.
static NSDictionary *wordsFor(NSArray *roles) {
    NSMutableDictionary *words = [NSMutableDictionary dictionary];
    NSSet *one = [NSSet setWithObjects:@"passwordMessage", @"connecting", @"failed", @"sameAs", @"zoneOnly", nil];
    NSSet *two = [NSSet setWithObjects:@"detail", @"town", @"where", @"time", nil];
    for (NSString *role in roles) {
        [words setObject:[one containsObject:role] ? [role stringByAppendingString:@" %@"]
            : [two containsObject:role] ? [role stringByAppendingString:@" %@ | %@"] : [role uppercaseString]
                  forKey:role];
    }
    return words;
}

static NSString *const HELPER =
    @"dir=$(dirname \"$0\")\n"
    @"echo \"$1\" >>\"$dir/calls\"\n"
    @"case $1 in\n"
    @"status) cat \"$dir/status\" ;;\n"
    @"scan) cat \"$dir/networks\" ;;\n"
    @"zone) cat \"$dir/zone\" ;;\n"
    @"join) request=$(cat); printf '%s' \"$request\" >\"$dir/request\"\n"
    @"    case $request in\n"
    @"    *'correct horse'*|*Guest*) echo '{\"event\":\"joined\"}' ;;\n"
    @"    *Workshop*) echo '{\"event\":\"failed\",\"code\":\"failed\"}'; exit 1 ;;\n"
    @"    *Lighthouse*) echo '{\"event\":\"failed\",\"code\":\"refused\"}'; exit 1 ;;\n"
    @"    *) echo '{\"event\":\"failed\",\"code\":\"password\"}'; exit 1 ;;\n"
    @"    esac ;;\n"
    @"esac\n";
static NSString *const OFFLINE = @"{\"event\":\"status\",\"online\":false,\"wifi\":false,\"connection\":\"\",\"kind\":\"\"}\n";
static NSString *const WIFI = @"{\"event\":\"status\",\"online\":false,\"wifi\":true,\"connection\":\"\",\"kind\":\"\"}\n";
static NSString *const CABLE =
    @"{\"event\":\"status\",\"online\":true,\"wifi\":true,\"connection\":\"Wired connection 1\",\"kind\":\"ethernet\"}\n";
static NSString *const NETWORKS = @"{\"event\":\"networks\",\"networks\":["
    @"{\"ssid\":\"Harbor House\",\"signal\":86,\"bars\":4,\"mode\":\"password\"},"
    @"{\"ssid\":\"Tidewater Guest\",\"signal\":61,\"bars\":3,\"mode\":\"open\"},"
    @"{\"ssid\":\"Fieldwork-Staff\",\"signal\":58,\"bars\":3,\"mode\":\"editor\"},"
    @"{\"ssid\":\"Workshop\",\"signal\":22,\"bars\":1,\"mode\":\"open\"},"
    @"{\"ssid\":\"Lighthouse\",\"signal\":20,\"bars\":1,\"mode\":\"open\"},"
    @"{\"ssid\":\"\"}, 7]}\n";

static LMSetupChooser *chooser(LMSetupFlow *flow) {
    NSCAssert([[flow page]->body isKindOfClass:[LMSetupChooser class]], @"the page is a list");
    return (LMSetupChooser *)[flow page]->body;
}
static NSUInteger listed(LMSetupFlow *flow) { return [[[[chooser(flow) picker] list] options] count]; }
// Choose a row the way someone does: highlight it and press Return.
static void pick(LMSetupFlow *flow, NSString *key) {
    LMOptionPicker *picker = [chooser(flow) picker];
    NSUInteger row = 0;
    for (LMOption *option in [[picker list] options]) {
        if ([option->key isEqual:key]) break;
        row++;
    }
    NSCAssert(row < listed(flow), @"%@ is listed", key);
    [[picker list] setCandidate:row];
    NSCAssert([picker lumenSetupConsumeReturn] && [[picker selectedKey] isEqual:key], @"%@ is chosen", key);
}
// Whether a line of text is on show somewhere in a view.
static BOOL shows(NSView *view, NSString *text) {
    if ([view isKindOfClass:[NSTextField class]] && ![view isHidden] && [[(NSTextField *)view stringValue] isEqual:text])
        return YES;
    for (NSView *inner in [view subviews]) if (shows(inner, text)) return YES;
    return NO;
}
static NSEvent *key(unichar c) {
    NSString *s = [NSString stringWithCharacters:&c length:1];
    return [NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0
        windowNumber:0 context:nil characters:s charactersIgnoringModifiers:s isARepeat:NO keyCode:0];
}
static void spin(NSTimeInterval seconds) {
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}
static LMForm *passwordForm(LMSetupFlow *flow) {
    NSCAssert([[flow page]->body isKindOfClass:[LMSetupFormPane class]], @"the page is a form");
    return [(LMSetupFormPane *)[flow page]->body form];
}

static void testViews(void) {
    // The clock: a time over its zone, or the zone alone in larger type.
    LMSetupClock *clock = [[[LMSetupClock alloc] initWithFrame:NSMakeRect(0, 0, 420, 200)] autorelease];
    [clock setTime:@"10:05 AM" zone:@"Central Time"];
    [clock arrange];
    NSTextField *time = [[clock subviews] objectAtIndex:0], *zone = [[clock subviews] objectAtIndex:1];
    NSCAssert(![time isHidden] && [[time stringValue] isEqual:@"10:05 AM"], @"the time shows");
    NSCAssert(NSMinY([time frame]) == 0 && NSHeight([time frame]) >= LMTypeDisplayHeight, @"the time leads");
    NSCAssert(NSMinY([zone frame]) == NSMaxY([time frame]) + LMSpace1, @"the zone sits under the time");
    NSCAssert(NSWidth([time frame]) == 420 && NSWidth([zone frame]) == 420, @"both span the pane");
    NSCAssert([[zone font] pointSize] == LMTypeHeadingSize, @"under a time the zone is a heading");
    CGFloat timed = [clock heightForWidth:420];
    NSCAssert(timed == NSMaxY([zone frame]), @"the height asked for is the height used");
    [clock setTime:nil zone:@"Central Time"];
    NSCAssert([time isHidden] && NSMinY([zone frame]) == 0, @"without a time the zone stands alone");
    NSCAssert([[zone font] pointSize] == LMTypeTitleSize && NSHeight([zone frame]) >= LMTypeTitleHeight,
              @"alone the zone is larger");
    NSCAssert([clock heightForWidth:420] < timed && [clock heightForWidth:420] == NSMaxY([zone frame]),
              @"and the pane is shorter");

    // The field to try something out in: label, field, help, in the form's measures.
    LMSetupTryField *try = [[[LMSetupTryField alloc] initWithTitle:@"Try it here"
        help:@"Type a few characters to check the layout."] autorelease];
    CGFloat widths[] = {420, 160};
    for (int i = 0; i < 2; i++) {
        CGFloat w = widths[i], height = [try heightForWidth:w];
        [try setFrame:NSMakeRect(0, 0, w, height)];
        [try arrange];
        NSRect field = [[try field] frame];
        NSCAssert(NSMinY(field) == LMTypeLabelHeight + LMSpace1 && NSHeight(field) == LMSizeControl
                  && NSWidth(field) == w, @"the field is a control's height under its label at %g", w);
        CGFloat lowest = 0;
        for (NSView *view in [try subviews]) lowest = MAX(lowest, NSMaxY([view frame]));
        NSCAssert(lowest == height, @"the help ends where the pane does at %g: %g of %g", w, lowest, height);
    }
    NSCAssert([try heightForWidth:160] > [try heightForWidth:420], @"help wraps in a narrow pane");
    NSCAssert([[try field] isEditable], @"the field takes typing");

    // The form with a line under it for what is happening to the answer.
    LMForm *form = [[[LMForm alloc] initWithFrame:NSZeroRect title:@"" action:@"" resultExample:nil delegate:nil]
        autorelease];
    [form setHosted:YES];
    [form addSecureField:@"wifi" label:@"Password" help:@"At least 8 characters." remedy:@"Check the password."];
    LMSetupFormPane *pane = [[[LMSetupFormPane alloc] initWithForm:form] autorelease];
    [pane setFrame:NSMakeRect(0, 0, 420, 240)];
    [pane arrange];
    NSCAssert([pane form] == form && [form superview] == pane, @"the pane holds the form");
    NSCAssert(NSHeight([form frame]) == 240 - LMSizeLoadingContainer - LMSpace2 && NSWidth([form frame]) == 420,
              @"the line's room is kept under the form");
    NSCAssert(![pane isWaiting], @"nothing is happening yet");
    [pane setWaiting:@"Connecting to Harbor House…"];
    NSCAssert([pane isWaiting], @"the line shows");
    [pane arrange];
    NSCAssert(NSHeight([form frame]) == 240 - LMSizeLoadingContainer - LMSpace2, @"and the form does not move");
    [pane setWaiting:nil];
    NSCAssert(![pane isWaiting], @"the line goes");
    // What became of the answer takes the line's place, and ends a wait.
    [pane setWaiting:@"Making your account…"];
    [pane setStatus:@"That sign-in name is already in use. Choose another." attention:YES];
    NSTextField *said = [[pane subviews] lastObject];
    NSCAssert(![pane isWaiting] && [[said stringValue] hasPrefix:@"That sign-in name"], @"a status ends the wait");
    NSCAssert(NSHeight([form frame]) == 240 - LMSizeLoadingContainer - LMSpace2, @"a sentence that fits moves nothing");
    NSCAssert([form contentHeight] < 200 && NSMinY([said frame]) == [form contentHeight] + LMSpace2,
              @"it sits under the last field");
    // Where it wraps and the pane is short, its lines come from the form, which scrolls.
    [pane setFrame:NSMakeRect(0, 0, 150, 120)];
    [pane arrange];
    NSCAssert(NSHeight([said frame]) > LMSizeLoadingContainer && NSMaxY([said frame]) == 120
              && NSMaxY([form frame]) + LMSpace2 == NSMinY([said frame]), @"a long sentence is shown whole");
    [pane setFrame:NSMakeRect(0, 0, 420, 240)];
    [pane arrange];
    [pane setStatus:nil attention:NO];
    NSCAssert(![[said stringValue] length] && NSHeight([form frame]) == 240 - LMSizeLoadingContainer - LMSpace2,
              @"and the room goes back when it is cleared");
    [pane setFrame:NSMakeRect(0, 0, 420, 240)];
    [pane arrange];
}

static void testWords(void) {
    NSArray *roles = [LMConnectStep roles], *zoneRoles = [LMTimeZoneStep roles];
    NSCAssert([roles count] == [[NSSet setWithArray:roles] count], @"each Wi-Fi role once");
    NSCAssert([zoneRoles count] == [[NSSet setWithArray:zoneRoles] count], @"each time zone role once");
    for (NSString *role in [roles arrayByAddingObjectsFromArray:zoneRoles])
        NSCAssert([role rangeOfString:@"."].location == NSNotFound, @"%@ is a role, not a catalog key", role);
    NSMutableDictionary *words = [NSMutableDictionary dictionaryWithDictionary:wordsFor(roles)];
    NSCAssert(![LMSetupWordsMissing(words, roles) count], @"complete words miss nothing");
    [words removeObjectForKey:@"passwordHelp"];
    [words setObject:[NSNull null] forKey:@"cable"];
    NSArray *missing = LMSetupWordsMissing(words, roles);
    NSSet *gone = [NSSet setWithObjects:@"passwordHelp", @"cable", nil];
    NSCAssert([[NSSet setWithArray:missing] isEqual:gone], @"missing words are named: %@", missing);
    NSCAssert([LMSetupWord(words, @"title") isEqual:@"TITLE"], @"a word by its role");
    NSCAssert([LMSetupWord(words, @"passwordHelp") isEqual:@""] && [LMSetupWord(words, @"cable") isEqual:@""]
              && [LMSetupWord(nil, @"title") isEqual:@""], @"a missing word shows nothing, never its role");
}

static void testConnect(Owner *owner) {
    LMSetupFlow *flow = owner->flow;
    NSDictionary *words = wordsFor([LMConnectStep roles]);
    LMConnectStep *step = [[LMConnectStep alloc] initWithFlow:flow owner:owner words:words];
    [step setOfflineAction:@"Save Details…" target:owner selector:@selector(saveDetails:)];
    NSCAssert(![step isOnline] && ![step hasWifi] && ![step usesCable] && ![step isChecking], @"nothing known yet");

    // No Wi-Fi: the step states the fact, and looks again when asked.
    put(@"status", OFFLINE);
    [step check];
    NSCAssert([step isChecking], @"looking");
    WAIT(owner->checks == 1);
    NSCAssert(![step isChecking] && ![step isOnline] && ![step hasWifi], @"offline, no Wi-Fi");
    NSCAssert([owner->heard count] == 1, @"the first look is kept");
    [step enter:YES];
    NSCAssert(says(at(flow), LMConnectPageOffline) && [step owns:[flow page]], @"no Wi-Fi means no list");
    LMSetupPage *page = [flow page];
    NSCAssert(says(page->title, @"OFFLINETITLE") && says(page->message, @"OFFLINEMESSAGE"), @"offline words");
    NSCAssert(says(page->primary, @"OFFLINECONTINUE") && says(page->secondary, @"OFFLINERETRY")
              && says(page->leading, @"BACK"), @"offline actions");
    NSCAssert([page->body isKindOfClass:[LMSetupNote class]], @"a statement, with what to do next");
    BOOL offered = NO;
    for (NSView *view in [page->body subviews])
        if ([view isKindOfClass:[LMBarButton class]] && [(LMBarButton *)view target] == owner) offered = YES;
    NSCAssert(offered, @"the app's quiet action sits on the statement");
    [step perform:LMSetupActionSecondary];
    NSCAssert([flow isBusy], @"trying again holds the flow");
    WAIT(owner->checks == 2);
    NSCAssert(![flow isBusy] && says(at(flow), LMConnectPageOffline) && ![owner->outcomes count], @"still offline");
    NSCAssert([owner->heard count] == 2, @"a look someone asked for is kept");

    // Wi-Fi turns up: trying again leads to the list.
    put(@"status", WIFI);
    put(@"networks", NETWORKS);
    [step perform:LMSetupActionSecondary];
    WAIT(says(at(flow), LMConnectPageList));
    page = [flow page];
    NSCAssert(says(page->title, @"TITLE") && says(page->primary, @"CONNECT") && says(page->secondary, @"SKIP")
              && says(page->leading, @"BACK"), @"list words");
    WAIT(listed(flow) == 5);
    NSCAssert([[flow window] firstResponder] == [[chooser(flow) picker] list],
              @"the list takes the keyboard when it arrives, though it was hidden while the page looked");
    NSArray *options = [[[chooser(flow) picker] list] options];
    LMOption *harbor = [options objectAtIndex:0], *staff = [options objectAtIndex:2], *shop = [options objectAtIndex:3];
    NSCAssert(says(harbor->key, @"Harbor House") && says(harbor->detail, @"detail STRONG | SECURED") && !harbor->disabled,
              @"a secured network: %@", harbor->detail);
    NSCAssert(says(((LMOption *)[options objectAtIndex:1])->detail, @"detail GOOD | OPEN"), @"an open network");
    NSCAssert(staff->disabled && says(staff->detail, @"UNSUPPORTED"), @"a network this page cannot join");
    NSCAssert(says(shop->detail, @"detail WEAK | OPEN"), @"a weak network");

    // Nothing chosen: nothing is joined. The keyboard is in the list as a
    // whole, which is where its ring is, and no row is marked for anyone.
    LMOptionList *list = [[chooser(flow) picker] list];
    NSCAssert([list holdsFocusWithoutRow] && ![list selectedKey] && [list lumenAccessibilityFocusIndex] == NSNotFound,
              @"the list arrives with the keyboard and no row");
    [step perform:LMSetupActionPrimary];
    NSCAssert(says(at(flow), LMConnectPageList) && ![owner->outcomes count] && !got(@"request"), @"choose first");
    NSCAssert([list holdsFocusWithoutRow], @"asking for a choice chooses nothing");
    // The first arrow goes to the first row, and the ring with it.
    [list keyDown:key(NSDownArrowFunctionKey)];
    NSCAssert(says([list selectedKey], @"Harbor House") && [list lumenAccessibilityFocusIndex] == 0
              && ![list holdsFocusWithoutRow], @"Down chooses the first network");
    [list keyDown:key(NSDownArrowFunctionKey)];
    NSCAssert(says([list selectedKey], ((LMOption *)[options objectAtIndex:1])->key), @"and then the next");

    // A secured network asks for its password.
    pick(flow, @"Harbor House");
    [step perform:LMSetupActionPrimary];
    NSCAssert(says(at(flow), LMConnectPagePassword), @"the password is asked for");
    page = [flow page];
    NSCAssert(says(page->title, @"PASSWORDTITLE") && says(page->message, @"passwordMessage Harbor House")
              && says(page->primary, @"CONNECT") && !page->secondary && says(page->leading, @"BACK"), @"password words");
    LMForm *form = passwordForm(flow);
    NSCAssert(page->focus == [form fieldForKey:@"wifi"], @"the field has the keyboard");
    NSUInteger heard = [owner->heard count];
    // Too short to be a Wi-Fi password, or more than one line: never sent.
    for (NSString *bad in [NSArray arrayWithObjects:@"", @"short", @"two\nlines here",
            [@"" stringByPaddingToLength:65 withString:@"x" startingAtIndex:0], nil]) {
        [[form fieldForKey:@"wifi"] setStringValue:bad];
        [step perform:LMSetupActionPrimary];
        NSCAssert(![flow isBusy] && !got(@"request"), @"“%@” is not sent", bad);
        // Only one that is too short hears how long a password is.
        BOOL brief = [bad length] < 8;
        NSCAssert(shows(form, brief ? @"PASSWORDSHORT" : @"PASSWORDREMEDY")
                  && !shows(form, brief ? @"PASSWORDREMEDY" : @"PASSWORDSHORT"), @"what is said about “%@”", bad);
    }
    // The wrong one: the form says so and keeps the page.
    [[form fieldForKey:@"wifi"] setStringValue:@"wrong battery staple"];
    [step perform:LMSetupActionPrimary];
    NSCAssert([flow isBusy] && [(LMSetupFormPane *)page->body isWaiting], @"joining holds the flow and says so");
    WAIT([owner->heard count] == heard + 1);
    WAIT(![flow isBusy]);
    NSDictionary *request = [NSJSONSerialization JSONObjectWithData:[got(@"request") dataUsingEncoding:NSUTF8StringEncoding]
                                                            options:0 error:NULL];
    NSDictionary *wanted = [NSDictionary dictionaryWithObjectsAndKeys:@"Harbor House", @"ssid",
        @"wrong battery staple", @"password", nil];
    NSCAssert([request isEqual:wanted], @"the request goes to the helper's input: %@", request);
    NSCAssert(says(at(flow), LMConnectPagePassword) && ![(LMSetupFormPane *)page->body isWaiting]
              && ![owner->outcomes count] && ![step isOnline], @"a wrong password stays on its page");
    NSCAssert(shows(form, @"PASSWORDREMEDY") && !shows(form, @"PASSWORDSHORT"),
              @"one the network refused was long enough, and is not told a length");
    // Cut down to a few letters and tried again, it is the length that is wrong now.
    [[form fieldForKey:@"wifi"] setStringValue:@"wrong"];
    [step perform:LMSetupActionPrimary];
    NSCAssert(![flow isBusy] && shows(form, @"PASSWORDSHORT") && !shows(form, @"PASSWORDREMEDY"),
              @"the words follow what is wrong with the password now");
    [[form fieldForKey:@"wifi"] setStringValue:@"wrong battery staple"];
    // The same one again is not worth another try.
    [[NSFileManager defaultManager] removeItemAtPath:[folder stringByAppendingPathComponent:@"request"] error:NULL];
    [step perform:LMSetupActionPrimary];
    NSCAssert(![flow isBusy] && !got(@"request"), @"a refused password is not sent twice");
    // Back keeps the list, and the page looks for a cable again.
    [step perform:LMSetupActionLeading];
    NSCAssert(says(at(flow), LMConnectPageList) && says([owner->shown lastObject], @"<internet"), @"back to the list");
    // The right one.
    pick(flow, @"Harbor House");
    [step perform:LMSetupActionPrimary];
    [[passwordForm(flow) fieldForKey:@"wifi"] setStringValue:@"correct horse"];
    [step perform:LMSetupActionPrimary];
    WAIT([owner->outcomes count] == 1);
    NSCAssert(says([owner->outcomes lastObject], @"forward") && [step isOnline] && ![flow isBusy], @"joined");
    for (NSDictionary *report in owner->heard) {
        NSString *text = [report description];
        NSCAssert([text rangeOfString:@"battery"].location == NSNotFound
                  && [text rangeOfString:@"correct horse"].location == NSNotFound, @"no report holds a password");
    }
    NSCAssert(says([[owner->heard lastObject] objectForKey:@"event"], @"joined"), @"the join is kept");

    // An open network is joined from the list, and one that fails says so there.
    [step enter:NO];
    NSCAssert(listed(flow) == 5, @"the networks found before are still listed");
    pick(flow, @"Workshop");
    [[NSFileManager defaultManager] removeItemAtPath:[folder stringByAppendingPathComponent:@"request"] error:NULL];
    [step perform:LMSetupActionPrimary];
    NSCAssert([flow isBusy], @"joining an open network holds the flow");
    WAIT(![flow isBusy]);
    request = [NSJSONSerialization JSONObjectWithData:[got(@"request") dataUsingEncoding:NSUTF8StringEncoding]
                                              options:0 error:NULL];
    wanted = [NSDictionary dictionaryWithObject:@"Workshop" forKey:@"ssid"];
    NSCAssert([request isEqual:wanted], @"an open network has no password: %@", request);
    NSCAssert(says(at(flow), LMConnectPageList) && [owner->outcomes count] == 1, @"a failed join stays on the list");
    // A join the system's rules refuse reads as any other that failed, until the app has words for it.
    pick(flow, @"Lighthouse");
    [step perform:LMSetupActionPrimary];
    WAIT(![flow isBusy]);
    NSCAssert(shows(chooser(flow), @"failed Lighthouse"), @"a refusal without words of its own");
    NSMutableDictionary *more = [NSMutableDictionary dictionaryWithDictionary:words];
    [more setObject:@"REFUSED" forKey:@"refused"];
    [step setWords:more];
    [step enter:NO];
    WAIT(listed(flow) == 5);
    pick(flow, @"Lighthouse");
    [step perform:LMSetupActionPrimary];
    WAIT(![flow isBusy]);
    NSCAssert(shows(chooser(flow), @"REFUSED") && says(at(flow), LMConnectPageList) && [owner->outcomes count] == 1,
              @"a refusal says so in the app's words, and the list stays");
    [step setWords:words];
    [step enter:NO];
    WAIT(listed(flow) == 5);
    pick(flow, @"Tidewater Guest");
    [step perform:LMSetupActionPrimary];
    WAIT([owner->outcomes count] == 2);
    NSCAssert(says([owner->outcomes lastObject], @"forward"), @"an open network joins");

    // New words: the pages are made again, what is known is kept.
    NSMutableDictionary *other = [NSMutableDictionary dictionaryWithDictionary:words];
    [other setObject:@"Mit dem Internet verbinden" forKey:@"title"];
    [step setWords:other];
    NSCAssert([step isOnline] && [step hasWifi], @"the connection is still known");
    [step enter:YES];
    NSCAssert(says([flow page]->title, @"Mit dem Internet verbinden"), @"the list speaks the new words");

    // A cable plugged in: the list offers to continue, and one action is enough.
    put(@"status", CABLE);
    NSUInteger checks = owner->checks;
    [step check];
    WAIT(owner->checks == checks + 1);
    page = [flow page];
    NSCAssert([step usesCable] && says(page->primary, @"CONTINUE") && !page->secondary,
              @"a cable is an answer: %@ %@", page->primary, page->secondary);
    // Choosing a network instead asks to connect again.
    WAIT(listed(flow) == 5);
    pick(flow, @"Harbor House");
    NSCAssert(says(page->primary, @"CONNECT") && says(page->secondary, @"SKIP"), @"a chosen network is asked for");
    // Unless it is the one already joined, which leaves nothing to ask for.
    put(@"networks", [NETWORKS stringByReplacingOccurrencesOfString:@"\"bars\":4,\"mode\":\"password\""
                                                         withString:@"\"bars\":4,\"mode\":\"connected\""]);
    [step enter:YES];
    WAIT(says([flow page]->primary, @"CONTINUE"));
    NSCAssert(![flow page]->secondary && says([[chooser(flow) picker] selectedKey], @"Harbor House"),
              @"the joined network, chosen, is a way forward");
    put(@"networks", NETWORKS);
    [step setWords:words];
    [step enter:YES];
    [step perform:LMSetupActionPrimary];
    NSCAssert([owner->outcomes count] == 3 && says([owner->outcomes lastObject], @"forward"), @"continue on a cable");

    // Going on without, and going back, are the app's to act on.
    put(@"status", WIFI);
    checks = owner->checks;
    [step check];
    WAIT(owner->checks == checks + 1);
    [step enter:YES];
    [step perform:LMSetupActionSecondary];
    NSCAssert([owner->outcomes count] == 4 && says([owner->outcomes lastObject], @"forward") && ![step isOnline],
              @"skipping goes forward, offline");
    [step enter:NO];
    [step perform:LMSetupActionLeading];
    NSCAssert([owner->outcomes count] == 5 && says([owner->outcomes lastObject], @"back"), @"back leaves the step");

    // Nothing in reach: the statement, without being asked.
    [step stop];
    put(@"networks", @"{\"event\":\"networks\",\"networks\":[]}\n");
    LMConnectStep *bare = [[LMConnectStep alloc] initWithFlow:flow owner:owner words:words];
    checks = owner->checks;
    [bare check];
    WAIT(owner->checks == checks + 1);
    [bare enter:YES];
    NSCAssert(says(at(flow), LMConnectPageList), @"Wi-Fi hardware means a list at first");
    WAIT(says(at(flow), LMConnectPageOffline));
    [bare perform:LMSetupActionPrimary];
    NSCAssert([owner->outcomes count] == 6 && says([owner->outcomes lastObject], @"forward") && ![bare isOnline],
              @"installing without is a way forward");
    [bare perform:LMSetupActionLeading];
    NSCAssert(says([owner->outcomes lastObject], @"back"), @"and back is back");

    // A step that is stopped hears nothing more.
    put(@"status", CABLE);
    checks = owner->checks;
    [bare check];
    [bare stop];
    NSCAssert(![bare isChecking], @"stopped");
    spin(0.4);
    NSCAssert(owner->checks == checks && ![bare isOnline], @"a stopped step reports nothing");
    [bare release];
    [step release];
}

static void testTimeZone(Owner *owner) {
    LMSetupFlow *flow = owner->flow;
    NSString *table = @"Chicago\tIllinois\tUnited States\tUS\tAmerica/Chicago\n"
        @"Denver\tColorado\tUnited States\tUS\tAmerica/Denver\n"
        @"New York\tNew York\tUnited States\tUS\tAmerica/New_York\n"
        @"Paris\t\tFrance\tFR\tEurope/Paris\n"
        @"Lyon\t\tFrance\tFR\tEurope/Paris\n"
        @"Pensacola\tFlorida\tUnited States\tUS\tAmerica/Chicago\n";
    LMPlaces *places = [[[LMPlaces alloc] initWithTable:table locale:@"en_US"] autorelease];
    NSDictionary *words = wordsFor([LMTimeZoneStep roles]);
    NSString *mark = [folder stringByAppendingPathComponent:@"synchronized"];
    [owner->outcomes removeAllObjects];
    [owner->heard removeAllObjects];
    [owner->shown removeAllObjects];

    LMTimeZoneStep *step = [[LMTimeZoneStep alloc] initWithFlow:flow owner:owner];
    [step setClockMark:mark];
    [step setPlaces:places locale:@"en_US" words:words];

    // No estimate, and a country that keeps one time: its zone arrives chosen.
    [step setCountry:@"FR"];
    [step enter:YES];
    NSCAssert(says(at(flow), LMTimeZonePageSearch) && [step owns:[flow page]], @"without an estimate, the search");
    LMSetupPage *page = [flow page];
    NSCAssert(says(page->title, @"TITLE") && says(page->primary, @"CONTINUE") && says(page->leading, @"BACK")
              && !page->secondary, @"search words");
    LMOptionPicker *picker = [chooser(flow) picker];
    NSCAssert(page->focus == [picker searchField], @"the search has the keyboard");
    NSCAssert(says(LMPlaceZone([picker selectedKey]), @"Europe/Paris"), @"one zone is the answer: %@", [picker selectedKey]);
    // With no time to tell, the line under the list never repeats the chosen row.
    NSCAssert(!shows(chooser(flow), [@"zoneOnly " stringByAppendingString:[picker selectedOption]->title]),
              @"the zone is said once");
    [step perform:LMSetupActionPrimary];
    NSCAssert(says([step zone], @"Europe/Paris") && says([owner->outcomes lastObject], @"forward"), @"accepted");

    // A country with several: nothing is chosen for anyone, and nothing passes unchosen.
    [step setPlaces:places locale:@"en_US" words:words];
    [step setCountry:@"US"];
    [step enter:YES];
    picker = [chooser(flow) picker];
    NSCAssert(![picker selectedKey], @"several zones, none chosen");
    NSUInteger ended = [owner->outcomes count];
    [step perform:LMSetupActionPrimary];
    NSCAssert([owner->outcomes count] == ended && says(at(flow), LMTimeZonePageSearch), @"choose first");
    // The rows are the kit's, in the app's words.
    NSArray *rows = [[picker list] options];
    NSCAssert([rows count] == 3, @"the country's zones are offered: %lu", (unsigned long)[rows count]);
    LMOption *row = [rows objectAtIndex:0];
    NSCAssert([row->note hasPrefix:@"sameAs "], @"a zone's note in the app's words: %@", row->note);
    pick(flow, @"America/Denver");
    [step perform:LMSetupActionPrimary];
    NSCAssert(says([step zone], @"America/Denver") && [owner->outcomes count] == ended + 1, @"a chosen zone");
    // Coming back, the choice is still there.
    [step enter:NO];
    NSCAssert(says(LMPlaceZone([[chooser(flow) picker] selectedKey]), @"America/Denver"), @"the choice is kept");
    [step perform:LMSetupActionLeading];
    NSCAssert(says([owner->outcomes lastObject], @"back"), @"back leaves the step");

    // An estimate from the helper: one this system has no zone for is no estimate.
    put(@"zone", @"{\"event\":\"zone\",\"zone\":\"Mars/Olympus_Mons\"}\n");
    NSArray *command = [NSArray arrayWithObjects:@"/bin/sh", [folder stringByAppendingPathComponent:@"helper"], @"zone", nil];
    LMTimeZoneStep *fresh = [[LMTimeZoneStep alloc] initWithFlow:flow owner:owner];
    [fresh setClockMark:mark];
    [fresh setPlaces:places locale:@"en_US" words:words];
    [fresh setCountry:@"FR"];
    NSCAssert(![fresh offerEstimate:@"Mars/Olympus_Mons"] && ![fresh offerEstimate:nil] && ![fresh estimate],
              @"not a zone");
    [owner->heard removeAllObjects];
    NSCAssert([fresh lookUp:command], @"the first lookup is made");
    NSCAssert(![fresh lookUp:command], @"one at a time");
    WAIT([owner->heard count] == 1);
    NSCAssert(![fresh estimate], @"an unknown zone is heard and not offered");
    // Two lookups without an answer are enough. The page asks for a town instead.
    BOOL again = NO;
    for (int i = 0; i < 300 && !again; i++) { spin(0.02); again = [fresh lookUp:command]; }
    NSCAssert(again, @"a second lookup is made once the first has ended");
    WAIT([owner->heard count] == 2);
    spin(0.3);
    NSCAssert(![fresh lookUp:command] && ![fresh estimate], @"and no third");
    [fresh release];
    fresh = [[LMTimeZoneStep alloc] initWithFlow:flow owner:owner];
    [fresh setClockMark:mark];
    [fresh setPlaces:places locale:@"en_US" words:words];
    [fresh setCountry:@"FR"];
    put(@"zone", @"{\"event\":\"zone\",\"zone\":\"America/Chicago\"}\n");
    NSCAssert([fresh lookUp:command], @"a new step asks");
    WAIT([fresh estimate] != nil);
    NSCAssert(says([fresh estimate], @"America/Chicago") && [owner->heard count] == 3, @"the helper's estimate");
    spin(0.2);
    NSCAssert(![fresh lookUp:command], @"with an estimate, nothing more is asked");

    // The estimate is confirmed, not searched for. The clock shows only once the network has set it.
    [fresh enter:YES];
    NSCAssert(says(at(flow), LMTimeZonePageGuess) && [fresh owns:[flow page]], @"an estimate to confirm");
    page = [flow page];
    NSCAssert(says(page->title, @"ZONETITLE") && says(page->message, @"ZONEMESSAGE") && says(page->secondary, @"CHANGE"),
              @"an unset clock asks about the zone: %@", page->title);
    NSCAssert([page->body isKindOfClass:[LMSetupClock class]], @"the body is the clock");
    NSTextField *time = [[page->body subviews] objectAtIndex:0], *zone = [[page->body subviews] objectAtIndex:1];
    NSCAssert([time isHidden] && says([zone stringValue], @"Central Time"), @"the zone alone: %@", [zone stringValue]);
    put(@"synchronized", @"");
    NSString *before = LMZoneClock(@"America/Chicago", nil, @"en_US");
    [fresh enter:YES];
    page = [flow page];
    NSCAssert(says(page->title, @"GUESSTITLE") && says(page->message, @"GUESSMESSAGE"), @"a set clock asks about the time");
    time = [[page->body subviews] objectAtIndex:0];
    NSCAssert(![time isHidden] && (says([time stringValue], before) || says([time stringValue],
              LMZoneClock(@"America/Chicago", nil, @"en_US"))), @"the time there: %@", [time stringValue]);
    ended = [owner->outcomes count];
    [fresh perform:LMSetupActionPrimary];
    NSCAssert(says([fresh zone], @"America/Chicago") && [owner->outcomes count] == ended + 1, @"the estimate accepted");

    // Turned down: the search, near the estimate's country, with nothing chosen for anyone.
    [fresh enter:YES];
    [fresh perform:LMSetupActionSecondary];
    NSCAssert(says(at(flow), LMTimeZonePageSearch), @"the search");
    picker = [chooser(flow) picker];
    NSCAssert(![picker selectedKey] && [[[picker list] options] count] == 3, @"the estimate's country, unchosen");
    // Back from the search is back to the estimate, not out of the step.
    [fresh perform:LMSetupActionLeading];
    NSCAssert(says(at(flow), LMTimeZonePageGuess) && says([owner->shown lastObject], @"<place.guess")
              && [owner->outcomes count] == ended + 1, @"back to the estimate");
    [fresh perform:LMSetupActionSecondary];
    picker = [chooser(flow) picker];
    before = LMZoneClock(@"America/New_York", nil, @"en_US");
    pick(flow, @"America/New_York");
    NSString *line = nil;
    for (NSView *view in [chooser(flow) subviews])
        if ([view isKindOfClass:[NSTextField class]] && [[(NSTextField *)view stringValue] hasPrefix:@"time "])
            line = [(NSTextField *)view stringValue];
    // The minute may turn between the two looks at the clock.
    NSCAssert(says(line, [@"time Eastern Time | " stringByAppendingString:before])
              || says(line, [@"time Eastern Time | " stringByAppendingString:LMZoneClock(@"America/New_York", nil, @"en_US")]),
              @"the line under the list tells the time there: %@", line);
    [fresh perform:LMSetupActionPrimary];
    NSCAssert(says([fresh zone], @"America/New_York"), @"a town's zone over the estimate");
    // Someone who chose is not asked to confirm the estimate again.
    [fresh enter:NO];
    NSCAssert(says(at(flow), LMTimeZonePageSearch), @"the choice stands");
    // A new language starts the question over, with the estimate kept.
    [fresh setPlaces:places locale:@"en_US" words:words];
    [fresh enter:YES];
    NSCAssert(says(at(flow), LMTimeZonePageGuess) && says([fresh estimate], @"America/Chicago"), @"asked again");
    [fresh perform:LMSetupActionLeading];
    NSCAssert(says([owner->outcomes lastObject], @"back"), @"back from the estimate leaves the step");
    [fresh stop];
    [fresh release];
    [step stop];
    [step release];
}

int main(void) {
    setenv("LUMEN_REDUCED_MOTION", "YES", 1);
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    char made[] = "/tmp/lumen-step-XXXXXX";
    NSCAssert(mkdtemp(made), @"a private folder");
    folder = [NSString stringWithUTF8String:made];
    put(@"helper", HELPER);

    testViews();
    testWords();

    Owner *owner = [Owner new];
    owner->shown = [NSMutableArray new];
    owner->outcomes = [NSMutableArray new];
    owner->heard = [NSMutableArray new];
    owner->asked = [NSMutableArray new];
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 960, 600)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:YES];
    owner->flow = [[LMSetupFlow alloc] initWithFrame:NSMakeRect(0, 0, 960, 600) delegate:owner];
    [window setContentView:owner->flow];

    testConnect(owner);
    testTimeZone(owner);

    [[NSFileManager defaultManager] removeItemAtPath:folder error:NULL];
    puts("LumenKit shared setup steps: views, words, Wi-Fi and time zone passed");
    [pool drain];
    return 0;
}
