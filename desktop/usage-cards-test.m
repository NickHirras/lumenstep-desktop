// SPDX-License-Identifier: GPL-2.0-or-later
// What the usage cards say, for every state the broker can send and for some it should not. Run by
// desktop/usage-ui-test. All figures are made up.
#import "../kit/LumenForm.inc"
#import "../kit/LumenProgress.inc"
#import "AssistantUsageCards.inc"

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
    SAYS(usageLabel(json(limit(@"w", @"other", @"", 29, 0, nil))), @"Every 3 days");
    SAYS(usageLabelNote(json(session)), @"5 hours");
    // Summary
#define ONE(name, state, more) [NSString stringWithFormat:@"{'id':'%@','name':'%@','state':'%@'%@}", name, name, state, more]
#define LEFT(n) [NSString stringWithFormat:@",'binding':'w','limits':[%@]", limit(@"w", @"week", @"", n, sunday, nil)]
#define S(...) usageSummary(json([NSString stringWithFormat:@"{'agents':[%@]}", [[NSArray arrayWithObjects:__VA_ARGS__, nil] componentsJoinedByString:@","]]), now)
    SAYS(S(ONE(@"A", @"ok", LEFT(60)), ONE(@"B", @"ok", LEFT(65)), ONE(@"C", @"ok", LEFT(62)), ONE(@"D", @"ok", LEFT(61))), @"All four agents have room.");
    SAYS(S(ONE(@"A", @"ok", LEFT(60)), ONE(@"B", @"ok", LEFT(95))), @"Both agents have room. B has the most of its limit left.");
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
    // Assistant's menu and its failure card
    SAYS(usageMenuState(agent(@"out", @"s", limit(@"s", @"session", @"", 0, at(1, 15, 40), nil), ([NSString stringWithFormat:@",'back':%.0f", at(1, 15, 40)])), now),
        @"Used up until 3:40 PM");
    HOLDS(!usageMenuState(agent(@"ok", @"w", week, nil), now) && !usageMenuState(agent(@"error", @"", @"", nil), now));
    SAYS(usageFailure(json([NSString stringWithFormat:@"{'kind':'week','resets':%.0f}", sunday]), @"Claude Code", now),
        @"Claude Code’s weekly limit is used up. It resets Sunday at 9:00 AM.");
    SAYS(usageFailure(json([NSString stringWithFormat:@"{'kind':'session','resets':%.0f}", at(0, 9, 0)]), @"Claude Code", now),
        @"Claude Code’s session limit is used up. It reset yesterday at 9:00 AM.");
    SAYS(usageFailure(json(@"{'kind':'week','scope':'Opus'}"), @"Claude Code", now), @"Claude Code’s weekly limit for Opus is used up.");
    SAYS(usageFailure(json(@"{}"), @"Codex", now), @"Codex’s limit is used up.");
    // Only a web page of the table is opened.
    HOLDS(usagePage(json(@"{'state':'unreported','page':'https://example.com/usage'}")));
    HOLDS(!usagePage(json(@"{'state':'unreported','page':'file:///etc/passwd'}")) && !usagePage(json(@"{'state':'unreported','page':'http://example.com'}")));
    HOLDS(!usagePage(json(@"{'state':'ok','page':'https://example.com/usage'}")));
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
