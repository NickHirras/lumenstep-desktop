// SPDX-License-Identifier: GPL-2.0-or-later
// What the usage cards say, for every state the broker can send and for some it should not. Run by
// desktop/usage-ui-test. All figures are made up.
#import "../kit/LumenForm.inc"
#import "../kit/LumenProgress.inc"
#import "AssistantUsageCards.inc"

// What the sheet of LumenAssistant.m takes from around it.
static NSString *dictStr(NSDictionary *d, NSString *key) { return usageText(d, key); }
static CGFloat assistantReadingScale(void) { return 1; }
#import "AssistantUsageSheet.inc"

static int failures;
#define SAYS(got, want) do { NSString *g = (got), *w = (want); if (![(g ?: @"(nil)") isEqual:(w)]) { failures++; \
    fprintf(stderr, "line %d\n  said   %s\n  wanted %s\n", __LINE__, [[g description] UTF8String] ?: "(nil)", [w UTF8String]); } } while (0)
#define HOLDS(what) do { if (!(what)) { failures++; fprintf(stderr, "line %d: %s\n", __LINE__, #what); } } while (0)

static NSDictionary *json(NSString *text) {
    text = [text stringByReplacingOccurrencesOfString:@"'" withString:@"\""];
    id read = [NSJSONSerialization JSONObjectWithData:[text dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
    if (!read) { fprintf(stderr, "not JSON: %s\n", [text UTF8String]); exit(1); }
    return read;
}
static double at(int day, int hour, int minute) {
    // Day 1 is Monday 5 January 2026.
    return [[NSCalendarDate dateWithYear:2026 month:1 day:5 hour:hour minute:minute second:0 timeZone:[NSTimeZone localTimeZone]]
        timeIntervalSince1970] + (day - 1) * 86400;
}
static NSDictionary *agent(NSString *state, NSString *binding, NSString *limits, NSString *more) {
    return json([NSString stringWithFormat:@"{'id':'claude','name':'Claude Code','state':'%@','binding':'%@','limits':[%@]%@}",
        state, binding, limits, more ?: @""]);
}
static NSString *limit(NSString *identifier, NSString *kind, NSString *scope, int left, double resets, NSString *more) {
    long window = [kind isEqual:@"session"] ? 18000 : [kind isEqual:@"week"] ? 604800 : [kind isEqual:@"month"] ? 2592000 : 259200;
    return [NSString stringWithFormat:@"{'id':'%@','kind':'%@','scope':'%@','left':%d,'window':%ld,'resets':%.0f%@}",
        identifier, kind, scope, left, window, resets, more ?: @""];
}

static BOOL near(double a, double b) { return fabs(a - b) < .5; }
static void wait(double seconds) { [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]]; }

@interface AgentUsageCard (Checks)
- (UsageRun *)runOf:(NSString *)text;
- (LMMeter *)meter;
@end
@interface AgentUsageClock (Checks)
- (NSTimeInterval)due;
- (void)drewAt:(NSTimeInterval)when;
@end
@implementation AgentUsageCard (Checks)
- (UsageRun *)runOf:(NSString *)text {
    for (UsageRun *run in runs) if ([run->text isEqual:text]) return run;
    return nil;
}
- (LMMeter *)meter {
    for (NSView *view in [self subviews]) if ([view isKindOfClass:[LMMeter class]]) return (LMMeter *)view;
    return nil;
}
@end
@implementation AgentUsageClock (Checks)
- (NSTimeInterval)due { return due; }
- (void)drewAt:(NSTimeInterval)when { last = when; [self plan]; }
@end

@interface Owner : NSObject { @public int aged, asked; }
@end
@implementation Owner
- (void)aged { aged++; }
- (void)seen { asked++; }
- (void)checkUsageAgain:(id)sheet {}
- (void)answered:(id)sheet {}
@end

// What arrives from outside is held to what can be shown, once.
static void checkClean(double now) {
#define CLEAN(text) usageClean(json(text))
    HOLDS(!usageClean(nil) && !usageClean([NSArray array]) && !usageClean(@"usage"));
    HOLDS([usageAgents(CLEAN(@"{'checking':[],'agents':{}}")) count] == 0 && !usageNumber(CLEAN(@"{'checking':[],'agents':[]}"), @"checking"));
    HOLDS(usageNumber(CLEAN(@"{'checking':true,'agents':[]}"), @"checking"));
    // An agent has an ID of its own. The first of two with the same one counts.
    NSDictionary *clean = CLEAN(@"{'agents':[{'id':{}},{'id':7},{'id':''},{},3,{'id':'a','name':'A'},{'id':'a','name':'B'},{'id':'b\\n'}]}");
    HOLDS([usageAgents(clean) count] == 1);
    SAYS(usageText(usageAgentNamed(clean, @"a"), @"name"), @"A");
    // Names are plain and short, in every place that is shown.
    for (NSString *bad in [NSArray arrayWithObjects:@"Op\\u202eus", @"Op\\u2066us", @"Op\\u200fus", @"Op\\u0007us", @"Op\\nus", @"Op\\u200bus", @"Op\\ufeffus",
            @"Twenty-five characters ok", nil]) {
        clean = CLEAN(([NSString stringWithFormat:@"{'agents':[{'id':'a','name':'A','state':'ok','binding':'w','plan':'%@','note_version':'%@','scopes_out':['%@','Opus'],"
            @"'limits':[%@,{'id':'s','kind':'week','scope':'%@','left':50}]}]}", bad, bad, bad, limit(@"w", @"week", @"", 62, now + 9e4, nil), bad]));
        NSDictionary *one = usageAgentNamed(clean, @"a");
        HOLDS(![usageText(one, @"plan") length] && ![usageText(one, @"note_version") length]);
        SAYS([[one objectForKey:@"scopes_out"] componentsJoinedByString:@","], @"Opus");
        SAYS([[usageList(one, @"limits") valueForKey:@"id"] componentsJoinedByString:@","], @"w");
        SAYS(usageText(one, @"state"), @"ok");
        NSString *thread = [NSString stringWithFormat:@"{'state':'low','kind':'week','scope':'%@','left':9,'agent':'a'}", bad];
        HOLDS(!usageCleanAlert(json(thread)) && !usageCleanError(json(thread)));
    }
    SAYS(usageText(usageAgentNamed(CLEAN(@"{'agents':[{'id':'a','name':'Zoë’s Größe 日本語'}]}"), @"a"), @"name"), @"Zoë’s Größe 日本語");
    // A figure out of its range is no figure, and its limit is not shown. It is not bent into range either.
    for (NSString *bad in [NSArray arrayWithObjects:@"'left':171", @"'left':-1", @"'left':'50'", @"'left':true", @"'left':[]", @"'left':50,'resets':1e300",
            @"'left':50,'resets':-5", @"'left':50,'window':1e12", @"'left':50,'used_count':-3,'limit_count':9", @"'left':50,'runs_out':1e18", nil]) {
        clean = CLEAN(([NSString stringWithFormat:@"{'agents':[{'id':'a','state':'ok','binding':'w','limits':[%@,{'id':'s','kind':'session',%@}]}]}",
            limit(@"w", @"week", @"", 62, now + 9e4, nil), bad]));
        SAYS([[usageList(usageAgentNamed(clean, @"a"), @"limits") valueForKey:@"id"] componentsJoinedByString:@","], @"w");
    }
    HOLDS(!usageCleanAlert(json(@"{'state':'low','left':171}")) && !usageCleanAlert(json(@"{'state':'fine'}")) && !usageCleanAlert(json(@"[]")));
    HOLDS(!usageCleanError(json(@"{'resets':1e300}")) && usageCleanError(json(@"{}")));
    // Where that was the limit the state rests on, the state is not repeated and nothing is offered.
    clean = usageAgentNamed(CLEAN(@"{'agents':[{'id':'a','name':'A','state':'ok','binding':'w','early_resets':1,'early_reset_offer':true,'limits':[{'id':'w','left':171}]}]}"), @"a");
    SAYS(usageVerdict(clean, now, NO), @"Couldn’t check A. Its answer wasn’t understood.");
    HOLDS(!usageOffersReset(clean));
    // Down to a whole percent. Only what is used up says 0.
    clean = usageAgentNamed(CLEAN(@"{'agents':[{'id':'a','limits':[{'id':'x','left':99.9},{'id':'y','left':0.2},{'id':'z','left':0}]}]}"), @"a");
    SAYS([[usageList(clean, @"limits") valueForKey:@"left"] componentsJoinedByString:@","], @"99,1,0");
    // Doing it twice changes nothing, so an unchanged reading is known for one.
    clean = CLEAN(([NSString stringWithFormat:@"{'agents':[%@]}", @"{'id':'a','state':'low','binding':'w','limits':[{'id':'w','kind':'week','left':9.5}],'extra':{'on':true,'used':3}}"]));
    HOLDS([usageClean(clean) isEqual:clean]);
}

// Hundreds of limits cost next to nothing, and what a card says of them stays short.
static void checkMany(double now) {
    NSMutableArray *limits = [NSMutableArray array], *gone = [NSMutableArray array], *agents = [NSMutableArray array];
    for (int i = 0; i < 4000; i++) {
        NSString *scope = [NSString stringWithFormat:@"Model %d", i];
        [gone addObject:scope];
        [limits addObject:json(limit([NSString stringWithFormat:@"l%d", i], @"week", scope, 0, i < 2000 ? now - 5 : now + 9e4, nil))];
    }
    [limits addObject:json(limit(@"last", @"week", @"", 62, now + 9e4, nil))];
    for (int i = 0; i < 200; i++) [agents addObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSString stringWithFormat:@"a%d", i], @"id", @"ok", @"state",
        @"last", @"binding", limits, @"limits", gone, @"scopes_out", nil]];
    NSDictionary *whole = [NSDictionary dictionaryWithObject:agents forKey:@"agents"];
    NSDictionary *clean = usageClean(whole), *one = [usageAgents(clean) lastObject];
    HOLDS([usageAgents(clean) count] == UsageAgentsMost && [usageList(one, @"limits") count] == UsageLimitsMost);
    SAYS(usageText(one, @"binding"), @"last");
    HOLDS(usageLimit(one, @"last") && [usageScopesOut(one, now) length] < 200);
    // The words by themselves, of what was never cut.
    NSDictionary *raw = [agents lastObject];
    NSDate *start = [NSDate date];
    usageVerdict(usageAt(raw, now), now, NO);
    double took = -[start timeIntervalSinceNow];
    if (took > .25) { failures++; fprintf(stderr, "4000 limits took %.0f ms\n", took * 1000); }
}

static void checkCard(double now) {
    // The name is whole on as many lines as it takes, at any size.
    AgentUsageCard *card = [[[AgentUsageCard alloc] initWithFrame:NSMakeRect(0, 0, 280, 10)] autorelease];
    NSDictionary *long_ = json(@"{'id':'x','name':'Google Antigravity','state':'ok'}");
    [card configure:long_ at:now checking:NO all:NO scale:2 rtl:NO];
    [card preferredHeightForWidth:280 scale:2];
    UsageRun *name = [card runOf:@"Google Antigravity"];
    HOLDS(name && name->wraps && NSHeight(name->rect) > 1.8 * usageLine(name->font));
    // One column of meters down the page, whatever each card has to say.
    NSString *scoped = @"Claude and GPT models";
    NSArray *cards = [NSArray arrayWithObjects:[[AgentUsageCard new] autorelease], [[AgentUsageCard new] autorelease], nil];
    [[cards objectAtIndex:0] configure:agent(@"ok", @"w", limit(@"w", @"week", @"", 62, now + 9e4, nil), nil) at:now checking:NO all:NO scale:1 rtl:NO];
    [[cards objectAtIndex:1] configure:agent(@"ok", @"w", limit(@"w", @"week", scoped, 62, now + 9e4, nil), nil) at:now checking:NO all:NO scale:1 rtl:NO];
    HOLDS([AgentUsageCard align:cards] && ![AgentUsageCard align:cards]);
    for (NSNumber *wide in [NSArray arrayWithObjects:[NSNumber numberWithInt:860], [NSNumber numberWithInt:600], [NSNumber numberWithInt:300], nil]) {
        NSRect frames[2];
        for (int i = 0; i < 2; i++) {
            [[cards objectAtIndex:i] preferredHeightForWidth:[wide doubleValue] scale:1];
            frames[i] = [[[cards objectAtIndex:i] meter] frame];
        }
        // Between the two widths the long names stand on lines of their own, and the short ones keep their columns.
        if ([wide intValue] == 600) HOLDS(NSMinX(frames[0]) > 100 && NSMinX(frames[1]) < 20);
        else HOLDS(near(NSMinX(frames[0]), NSMinX(frames[1])) && near(NSWidth(frames[0]), NSWidth(frames[1])));
    }
}

// A reset is noticed when it happens, whatever else was drawn just before, and nothing waits while nobody looks.
static void checkClock(NSWindow *window) {
    Owner *owner = [[Owner new] autorelease];
    AgentUsageClock *clock = [[AgentUsageClock alloc] initWithOwner:owner aged:@selector(aged) seen:@selector(seen)];
    double now = [[NSDate date] timeIntervalSince1970];
    NSArray *agents = [NSArray arrayWithObject:agent(@"low", @"w", limit(@"w", @"week", @"", 12, 0, nil), nil)];
    NSMutableDictionary *one = [[[agents lastObject] mutableCopy] autorelease];
    [one setObject:[NSNumber numberWithDouble:now - 57] forKey:@"checked"];
    [one setObject:[NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:@"w", @"id", [NSNumber numberWithDouble:now + 20], @"resets", nil]] forKey:@"limits"];
    agents = [NSArray arrayWithObject:one];
    [clock setAgents:agents ages:YES until:0];
    HOLDS(![clock due]);                                     // nobody looks
    [clock follow:window];
    HOLDS([clock isSeen] && owner->asked == 1 && !owner->aged);    // not from inside the caller
    wait(.1);
    HOLDS(owner->aged == 1);
    [clock drewAt:now];
    HOLDS(near([clock due], now + 20));                    // the age waits for its minute, the reset does not
    [clock setAgents:agents ages:NO until:now + 9];
    HOLDS(near([clock due], now + 9));
    [clock setAgents:nil ages:NO until:now + 9];
    HOLDS(near([clock due], now + 9));
    [clock setAgents:agents ages:YES until:0];
    [one setObject:[NSArray array] forKey:@"limits"];
    [clock setAgents:agents ages:YES until:0];
    HOLDS(near([clock due], now + 60));
    int aged = owner->aged;
    now = [[NSDate date] timeIntervalSince1970];
    [clock setAgents:nil ages:NO until:now + .3];
    wait(.6);
    HOLDS(owner->aged == aged + 1 && ![clock due]);
    [clock setAgents:agents ages:YES until:0];
    HOLDS([clock due]);
    [clock follow:nil];
    HOLDS(![clock due] && owner->asked == 2);
    [clock stop];
    [clock release];
}

// The sheet keeps the keyboard on something, and drops the buttons it has no use for.
static NSButton *buttonIn(NSView *view, NSString *title) {
    for (NSView *one in [view subviews]) {
        if ([one isKindOfClass:[NSButton class]] && [[(NSButton *)one title] isEqual:title]) return (NSButton *)one;
        NSButton *found = buttonIn(one, title);
        if (found) return found;
    }
    return nil;
}
static void checkSheet(NSWindow *window, double now) {
    Owner *owner = [[Owner new] autorelease];
    AssistantUsageSheet *sheet = [AssistantUsageSheet presentIn:window header:0 title:@"Usage" explanation:@"" confirm:nil target:owner action:@selector(answered:)];
    NSString *week = limit(@"w", @"week", @"", 12, now + 9e4, nil), *text = @"{'agents':[{'id':'codex','name':'Codex','state':'low','binding':'w',"
        @"'limits':[%@],'early_resets':2,'early_reset_offer':%@}]}";
    [sheet show:usageClean(json([NSString stringWithFormat:text, week, @"true"])) agent:@"codex"];
    NSButton *reset = buttonIn(sheet, @"Use Early Reset…");
    HOLDS(reset && [sheet->buttons count] == 2);
    [window makeFirstResponder:reset];
    HOLDS([window firstResponder] == reset);
    // The offer goes and not a word of the card differs.
    [sheet show:usageClean(json([NSString stringWithFormat:text, week, @"false"])) agent:nil];
    HOLDS(!buttonIn(sheet, @"Use Early Reset…") && [sheet->buttons count] == 1);
    HOLDS([window firstResponder] == buttonIn(sheet, @"Check Again"));
    [sheet show:usageClean(json(@"{'agents':[]}")) agent:nil];
    HOLDS(![sheet->buttons count] && [window firstResponder] == buttonIn(sheet, @"Done"));
    [sheet tell:UsageOfferChanged];
    [sheet withdraw];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    double now = at(1, 10, 0), sunday = at(7, 9, 0);
#define V(a) usageVerdict(usageAt((a), now), now, NO)
    // Days
    SAYS(usageWhen(at(1, 15, 40), now), @"at 3:40 PM");
    SAYS(usageWhen(at(2, 9, 0), now), @"tomorrow at 9:00 AM");
    SAYS(usageWhen(sunday, now), @"Sunday at 9:00 AM");
    SAYS(usageWhen(at(8, 9, 0), now), @"on Jan 12 at 9:00 AM");        // a Monday, but not today
    SAYS(usageWhen(at(0, 9, 0), now), @"yesterday at 9:00 AM");
    SAYS(usageWhen(at(-7, 9, 0), now), @"on Dec 28 at 9:00 AM");
    SAYS(usageWhen(at(400, 9, 0), now), @"on Feb 8, 2027 at 9:00 AM");
    SAYS(usageUntil(at(1, 15, 40), now), @"until 3:40 PM");
    SAYS(usageUntil(at(8, 9, 0), now), @"until Jan 12 at 9:00 AM");
    SAYS(usageUntil(at(2, 9, 0), now), @"until tomorrow at 9:00 AM");
    SAYS(usageRoughly(at(1, 14, 17), now), @"around 2:10 PM");
    SAYS(usageRoughly(at(2, 8, 0), now), @"tomorrow morning");
    SAYS(usageRoughly(at(4, 18, 0), now), @"Thursday evening");
    SAYS(usageRoughly(at(4, 2, 0), now), @"early Thursday");
    SAYS(usageRoughly(at(12, 2, 0), now), @"around Jan 16");
    // Ages
    SAYS(usageAge(now - 30, now), @"Checked just now");
    SAYS(usageAge(now + 500, now), @"Checked just now");               // a clock that went back
    SAYS(usageAge(now - 130, now), @"Checked 2 minutes ago");
    SAYS(usageAge(now - 3700, now), @"Checked 1 hour ago");
    SAYS(usageAge(at(-7, 9, 0), now), @"Checked on Dec 28");
    SAYS(usageAge(0, now), @"");
    // Verdicts
    NSString *session = limit(@"s", @"session", @"", 88, at(1, 15, 40), nil), *week = limit(@"w", @"week", @"", 62, sunday, nil);
    SAYS(V(agent(@"ok", @"w", [NSString stringWithFormat:@"%@,%@", session, week], nil)), @"62% of this week left. Resets Sunday at 9:00 AM.");
    SAYS(V(agent(@"low", @"w", limit(@"w", @"week", @"", 12, sunday, [NSString stringWithFormat:@",'runs_out':%.0f", at(4, 18, 0)]), nil)),
        @"12% of this week left. Resets Sunday at 9:00 AM. At this rate it runs out Thursday evening, before it resets.");
    SAYS(V(agent(@"out", @"w", limit(@"w", @"week", @"", 0, sunday, nil), [NSString stringWithFormat:@",'back':%.0f", sunday])),
        @"This week’s limit is used up. Back Sunday at 9:00 AM.");
    SAYS(V(agent(@"out", @"s", limit(@"s", @"session", @"", 0, 0, nil), nil)), @"This session’s limit is used up.");
    SAYS(V(agent(@"over", @"w", limit(@"w", @"week", @"", 0, sunday, nil), @",'extra':{'on':true,'used':12.4,'limit':50,'currency':'USD'}")),
        @"This week’s limit is used up. Extra usage is on, so work continues and is billed. $12.40 of $50.00 so far.");
    SAYS(V(agent(@"over", @"w", limit(@"w", @"week", @"", 0, sunday, nil), @",'extra':{'on':true,'used':7}")),
        @"This week’s limit is used up. Extra usage is on, so work continues and is billed.");
    SAYS(V(agent(@"over", @"w", limit(@"w", @"month", @"", 0, sunday, nil), @",'extra':{'on':true,'used_count':17}")),
        @"This month’s limit is used up. Extra usage is on, so work continues and is billed. 17 extra requests so far.");
    NSString *opus = limit(@"o", @"week", @"Opus", 0, sunday, nil);
    SAYS(V(agent(@"ok", @"w", [NSString stringWithFormat:@"%@,%@", week, opus], @",'scopes_out':['Opus']")),
        @"Opus is used up until Sunday at 9:00 AM. Other models have room.");
    SAYS(V(agent(@"low", @"w", [NSString stringWithFormat:@"%@,%@", limit(@"w", @"week", @"", 9, sunday, nil), opus], @",'scopes_out':['Opus']")),
        @"9% of this week left. Resets Sunday at 9:00 AM. Opus is used up until Sunday at 9:00 AM.");
    SAYS(V(agent(@"ok", @"g", limit(@"g", @"week", @"Gemini Models", 12, sunday, nil), nil)),
        @"Gemini Models are running low. 12% of this week left for Gemini Models. Resets Sunday at 9:00 AM. Other models have room.");
    SAYS(V(agent(@"ok", @"g", limit(@"g", @"session", @"Gemini Models", 100, 0, @",'fresh':true"), nil)),
        @"100% of this session left for Gemini Models. Not used yet.");
    SAYS(V(agent(@"ok", @"", @"{'id':'m','kind':'month','scope':'','unlimited':true}", nil)), @"This plan has no limit.");
    SAYS(V(agent(@"unknown", @"", @"", @",'note':'after_next_reply'")), @"Shown after Claude Code’s next reply.");
    SAYS(V(agent(@"unknown", @"", @"", nil)), @"Not checked yet.");
    SAYS(usageVerdict(agent(@"unknown", @"", @"", nil), now, YES), @"Checking now.");
    SAYS(V(agent(@"unreported", @"", @"", @",'note':'not_shared'")), @"Claude Code doesn’t share its limits with other apps.");
    SAYS(V(agent(@"unreported", @"", @"", @",'note':'billed_by_use'")), @"This sign-in is billed by use and has no plan limits.");
    SAYS(V(agent(@"error", @"", @"", @",'note':'needs_update','note_version':'1.5.22'")), @"Couldn’t check Claude Code. It needs version 1.5.22 or newer.");
    SAYS(V(agent(@"error", @"w", week, @",'note':'no_answer'")), @"Couldn’t check Claude Code. It didn’t answer. This is the last reading.");
    // The reset has passed and nobody has looked since: no old figure is shown as if it were true.
    NSDictionary *past = agent(@"low", @"w", limit(@"w", @"week", @"", 12, at(0, 9, 0), nil), nil);
    SAYS(V(past), @"This week’s limit reset yesterday at 9:00 AM. Not checked since.");
    HOLDS([usageMark(usageAt(past, now)).word isEqual:@"Not checked"]);
    NSDictionary *half = usageAt(agent(@"out", @"s", [NSString stringWithFormat:@"%@,%@", limit(@"s", @"session", @"", 0, at(1, 9, 0), nil), week],
        [NSString stringWithFormat:@",'back':%.0f,'early_reset_offer':true,'early_resets':1", at(1, 9, 0)]), now);
    SAYS(usageVerdict(half, now, NO), @"62% of this week left. Resets Sunday at 9:00 AM.");
    SAYS(usageText(half, @"state"), @"ok");
    HOLDS(!usageOffersReset(half) && !usageNumber(half, @"back"));
    // Two groups of models, one used up: the agent goes on. When its session comes back, so does the group.
    NSString *groups = [NSString stringWithFormat:@"%@,%@,%@", limit(@"gs", @"session", @"Gemini Models", 0, at(1, 9, 0), nil),
        limit(@"gw", @"week", @"Gemini Models", 40, sunday, nil), limit(@"cw", @"week", @"Claude and GPT models", 15, sunday, nil)];
    NSDictionary *grouped = usageAt(agent(@"low", @"gs", groups, @",'scopes_out':['Gemini Models']"), now);
    SAYS(usageText(grouped, @"state"), @"ok");
    SAYS(usageText(grouped, @"binding"), @"cw");
    // Rows
    SAYS(usageSpoken(json(limit(@"w", @"week", @"", 12, sunday, nil)), now), @"This week, 12% left, resets Sunday at 9:00 AM");
    SAYS(usageSpoken(json(limit(@"w", @"week", @"Opus", 0, sunday, nil)), now), @"This week, Opus, used up, resets Sunday at 9:00 AM");
    SAYS(usageSpoken(json(limit(@"w", @"session", @"", 100, 0, @",'fresh':true")), now), @"Session, 100% left, not used yet");
    SAYS(usageSpoken(json(limit(@"w", @"month", @"", 29, at(28, 9, 0), @",'used_count':1212,'limit_count':1700")), now),
        @"This month, 29% left, 1,212 of 1,700 requests used, resets on Feb 1 at 9:00 AM");
    // One word for one request, and for the many that are allowed.
    SAYS(usageCountWords(json(@"{'used_count':1,'limit_count':1}")), @"1 of 1 request used");
    SAYS(usageCountWords(json(@"{'used_count':1,'limit_count':300}")), @"1 of 300 requests used");
    SAYS(usageLabel(json(limit(@"w", @"other", @"", 29, 0, nil))), @"Every 3 days");
    SAYS(usageLabelNote(json(session)), @"5 hours");
    // Summary
#define ONE(name, state, more) [NSString stringWithFormat:@"{'id':'%@','name':'%@','state':'%@'%@}", name, name, state, more]
#define LEFT(n) [NSString stringWithFormat:@",'binding':'w','limits':[%@]", limit(@"w", @"week", @"", n, sunday, nil)]
#define S(...) usageSummary(json([NSString stringWithFormat:@"{'agents':[%@]}", [[NSArray arrayWithObjects:__VA_ARGS__, nil] componentsJoinedByString:@","]]), now)
    SAYS(S(ONE(@"A", @"ok", LEFT(60)), ONE(@"B", @"ok", LEFT(65)), ONE(@"C", @"ok", LEFT(62)), ONE(@"D", @"ok", LEFT(61))), @"All four agents have room.");
    SAYS(S(ONE(@"A", @"ok", LEFT(60)), ONE(@"B", @"ok", LEFT(95))), @"Both agents have room. B has the most left.");
    SAYS(S(ONE(@"A", @"out", ([NSString stringWithFormat:@",'back':%.0f", at(1, 15, 40)])), ONE(@"B", @"ok", @""), ONE(@"C", @"ok", @""), ONE(@"D", @"ok", @"")),
        @"A is used up until 3:40 PM. B, C and D have room.");
    SAYS(S(ONE(@"A", @"low", @""), ONE(@"B", @"over", @""), ONE(@"C", @"error", @""), ONE(@"D", @"unreported", @""), ONE(@"E", @"ok", @"")),
        @"A is running low. B is on extra usage. E has room. Couldn’t check C.");
    SAYS(S(ONE(@"A", @"unknown", @"")), @"No limits have been read yet.");
    SAYS(S(ONE(@"A", @"unreported", @"")), @"This agent reports no plan limits.");
    SAYS(usageSummary(json(@"{'agents':[]}"), now), @"No agents are signed in. Sign in to one under AI Accounts to see its limits here.");
    // Early resets
    NSDictionary *codex = json([NSString stringWithFormat:@"{'id':'codex','name':'Codex','state':'low','binding':'w','limits':[%@],'early_resets':2,'early_reset_offer':true}",
        limit(@"w", @"week", @"", 4, sunday, nil)]);
    HOLDS(usageOffersReset(codex));
    SAYS(usageResetTitle(codex), @"Use an early reset for Codex?");
    SAYS(usageResetReason(codex, now), @"Its weekly limit resets now instead of Sunday at 9:00 AM. This uses one of your 2 early resets.");
    SAYS(usageResetsLeft(codex), @"2 early resets available");
    // A person said yes to these terms and to no others.
#define OFFER(kind, resets, count, offer) json([NSString stringWithFormat:@"{'id':'codex','state':'low','binding':'%@','limits':[%@],'early_resets':%d,'early_reset_offer':%@}", \
        kind, limit(kind, kind, @"", 4, resets, nil), count, offer])
    NSDictionary *terms = OFFER(@"week", sunday, 2, @"true");
    NSDictionary *still = [NSDictionary dictionaryWithObject:[NSArray arrayWithObject:terms] forKey:@"agents"];
    NSMutableDictionary *reads = [[still mutableCopy] autorelease];
    [reads setObject:[NSNumber numberWithBool:YES] forKey:@"checking"];
    HOLDS(!usageOfferRefused(terms, still, now));
    SAYS(usageOfferRefused(terms, reads, now), UsageOfferBusy);
    SAYS(usageOfferRefused(terms, nil, now), UsageOfferChanged);
    // The broker says the same when it took none.
    SAYS(usageResetResult(usageCleanAgent(json(@"{'id':'codex','early_reset_result':'busy'}"), @"codex")), UsageOfferBusy);
    SAYS(usageResetResult(usageCleanAgent(json(@"{'id':'codex','early_reset_result':'changed'}"), @"codex")), UsageOfferChanged);
    SAYS(usageResetResult(usageCleanAgent(json(@"{'id':'codex','early_reset_result':'whatever'}"), @"codex")), @"");
    HOLDS(usageSameOffer(terms, terms, now) && usageSameOffer(terms, OFFER(@"week", sunday + 20, 2, @"true"), now));
    HOLDS(!usageSameOffer(terms, nil, now) && !usageSameOffer(terms, OFFER(@"week", sunday, 2, @"false"), now));
    HOLDS(!usageSameOffer(terms, OFFER(@"week", sunday, 1, @"true"), now) && !usageSameOffer(terms, OFFER(@"session", sunday, 2, @"true"), now));
    HOLDS(!usageSameOffer(terms, OFFER(@"week", sunday + 3600, 2, @"true"), now) && !usageSameOffer(terms, terms, sunday + 1));
    // An offer made on the last good reading does not outlive its limit either.
    HOLDS(!usageOffersReset(usageAt(json([NSString stringWithFormat:@"{'id':'codex','state':'error','binding':'w','limits':[%@],'early_resets':2,'early_reset_offer':true}",
        limit(@"w", @"week", @"", 4, now - 5, nil)]), now)));
    // The chip goes with its limit. Each state has a picture of its own.
    NSDictionary *alert = usageCleanAlert(json([NSString stringWithFormat:@"{'state':'out','limit':'w','kind':'week','left':0,'back':%.0f}", now + 60]));
    HOLDS(usageAlertAt(alert, nil, now) && !usageAlertAt(alert, nil, now + 61));
    alert = usageCleanAlert(json(@"{'state':'low','limit':'w','kind':'week','left':9,'back':0}"));
    HOLDS(usageAlertAt(alert, terms, now) && usageAlertAt(alert, agent(@"low", @"w", limit(@"w", @"week", @"", 9, now + 60, nil), nil), now));
    HOLDS(!usageAlertAt(alert, agent(@"low", @"w", limit(@"w", @"week", @"", 9, now + 60, nil), nil), now + 61));
    HOLDS(usageMark(agent(@"low", @"", @"", nil)).icon != usageMark(agent(@"out", @"", @"", nil)).icon);
    HOLDS(usageAlertIcon(json(@"{'state':'low'}")) != usageAlertIcon(json(@"{'state':'out'}")) &&
        usageAlertIcon(json(@"{'state':'over'}")) != usageAlertIcon(json(@"{'state':'out'}")));
    checkClean(now);
    checkMany(now);
    checkCard(now);
    NSWindow *window = [[[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 700, 600) styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO] autorelease];
    [window setReleasedWhenClosed:NO];
    [window orderFront:nil];
    checkClock(window);
    checkSheet(window, [[NSDate date] timeIntervalSince1970]);
    // Assistant's menu and its failure card
    SAYS(usageMenuState(agent(@"out", @"s", limit(@"s", @"session", @"", 0, at(1, 15, 40), nil), ([NSString stringWithFormat:@",'back':%.0f", at(1, 15, 40)])), now),
        @"Used up until 3:40 PM");
    HOLDS(!usageMenuState(agent(@"ok", @"w", week, nil), now) && !usageMenuState(agent(@"error", @"", @"", nil), now));
    SAYS(usageFailure(json([NSString stringWithFormat:@"{'kind':'week','resets':%.0f}", sunday]), @"Claude Code", now),
        @"Claude Code’s weekly limit is used up. It resets Sunday at 9:00 AM.");
    SAYS(usageFailure(json([NSString stringWithFormat:@"{'kind':'session','resets':%.0f}", at(0, 9, 0)]), @"Claude Code", now),
        @"Claude Code’s session limit was used up. It reset yesterday at 9:00 AM.");
    SAYS(usageFailure(json(@"{'kind':'week','scope':'Opus'}"), @"Claude Code", now), @"Claude Code’s weekly limit for Opus is used up.");
    SAYS(usageFailure(json(@"{}"), @"Codex", now), @"Codex’s limit is used up.");
    // Only a web page of the table is opened.
#define PAGE(note, page) usagePage(json([NSString stringWithFormat:@"{'state':'unreported','note':'%@','page':'%@'}", note, page]))
    HOLDS(PAGE(@"not_shared", @"https://example.com/usage") && PAGE(@"not_shared", @"https://example.com/?_s=billing"));
    for (NSString *page in [NSArray arrayWithObjects:@"file:///etc/passwd", @"http://example.com", @"https://", @"https:///usage", @"https://someone@example.com/",
            @"https://someone:secret@example.com/", @"https://example.com:8443/", @"https://example.com:443/", @"https://[::1]/", @"https://example.com%40example.org/",
            [@"https://example.com/" stringByPaddingToLength:201 withString:@"a" startingAtIndex:0], nil])
        if (PAGE(@"not_shared", page)) { failures++; fprintf(stderr, "opens %s\n", [page UTF8String]); }
    HOLDS(PAGE(@"not_shared", ([@"https://example.com/" stringByPaddingToLength:200 withString:@"a" startingAtIndex:0])));
    HOLDS(!PAGE(@"billed_by_use", @"https://example.com/usage") && !PAGE(@"", @"https://example.com/usage"));
    HOLDS(!usagePage(json(@"{'state':'ok','note':'not_shared','page':'https://example.com/usage'}")));
    // Many limits: the one that matters is always among the first five, in the agent's order.
    NSMutableArray *many = [NSMutableArray array];
    for (int i = 0; i < 9; i++) [many addObject:limit([NSString stringWithFormat:@"l%d", i], @"week", i ? [NSString stringWithFormat:@"Model %d", i] : @"", i == 7 ? 3 : 80, sunday, nil)];
    NSDictionary *crowd = agent(@"ok", @"l7", [many componentsJoinedByString:@","], nil);
    SAYS([[usageShown(crowd, NO) valueForKey:@"id"] componentsJoinedByString:@" "], @"l0 l1 l2 l3 l7");
    HOLDS([usageShown(crowd, YES) count] == 9 && usageMoreLimits(crowd) == 4);
    // Values nobody should send draw nothing wrong and stop nothing.
    NSArray *odd = [NSArray arrayWithObjects:@"{}", @"{'state':7,'limits':'x','name':null,'scopes_out':3,'extra':[]}",
        @"{'state':'low','binding':'q','limits':[3,null,{'left':'12'},{'id':'q','left':-5,'resets':1e300}],'scopes_out':[1,'Z']}",
        @"{'state':'over','extra':{'on':1,'used':1e308,'currency':'usd'},'limits':[{}]}", nil];
    AgentUsageCard *card = [[[AgentUsageCard alloc] initWithFrame:NSMakeRect(0, 0, 300, 10)] autorelease];
    for (NSString *text in odd) {
        NSDictionary *d = json(text);
        [card configure:d at:now checking:NO all:NO scale:2 rtl:YES];
        HOLDS([card preferredHeightForWidth:300 scale:2] > 40 && [[card accessibilityLabel] length]);
        usageSummary([NSDictionary dictionaryWithObject:[NSArray arrayWithObject:d] forKey:@"agents"], now);
        usageMenuState(d, now); usageFailure(d, nil, now);
    }
    // The same news again changes nothing. A new figure does, and keeps the view of its meter.
    NSDictionary *one = agent(@"ok", @"w", week, [NSString stringWithFormat:@",'checked':%.0f", now - 130]);
    HOLDS([card configure:one at:now checking:NO all:NO scale:1 rtl:NO]);
    HOLDS(![card configure:one at:now + 5 checking:NO all:NO scale:1 rtl:NO]);
    HOLDS([card configure:one at:now + 60 checking:NO all:NO scale:1 rtl:NO]);
    LMMeter *meter = nil;
    for (NSView *view in [card subviews]) if ([view isKindOfClass:[LMMeter class]]) meter = (LMMeter *)view;
    [card configure:agent(@"low", @"w", limit(@"w", @"week", @"", 11, sunday, nil), nil) at:now checking:NO all:NO scale:1 rtl:NO];
    HOLDS(meter && [meter superview] == card && [meter left] == 11);
    if (!failures) puts("Usage words, times, folded limits and unchanged cards passed");
    [pool drain];
    return failures != 0;
}
