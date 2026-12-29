// SPDX-License-Identifier: GPL-2.0-or-later
// How much of each agent's limits is left: the words and the cards, for System Settings and for Assistant.
// The broker reads the agents (desktop/assistant_usage.py) and sends figures. Every word on screen comes from
// here, but for the names of plans and models. Follow docs/hig/assistant.md and docs/hig/controls.md, "Level meters".
#pragma once
#import "../kit/LumenFormats.h"
#import "../kit/LumenIcons.h"
#import "../kit/LumenLink.inc"
#import "../kit/LumenMeter.inc"
#import "../kit/LumenRowStatus.inc"

// MARK: Reading what the broker sent. A value of another type is a value that is not there.

static NSString *usageText(NSDictionary *d, NSString *key) {
    id v = [d isKindOfClass:[NSDictionary class]] ? [d objectForKey:key] : nil;
    return [v isKindOfClass:[NSString class]] ? v : @"";
}
static BOOL usageHas(NSDictionary *d, NSString *key) {
    return [d isKindOfClass:[NSDictionary class]] && [[d objectForKey:key] isKindOfClass:[NSNumber class]] &&
        isfinite([[d objectForKey:key] doubleValue]);
}
static double usageNumber(NSDictionary *d, NSString *key) { return usageHas(d, key) ? [[d objectForKey:key] doubleValue] : 0; }
static NSArray *usageList(NSDictionary *d, NSString *key) {
    id v = [d isKindOfClass:[NSDictionary class]] ? [d objectForKey:key] : nil;
    NSMutableArray *kept = [NSMutableArray array];
    if ([v isKindOfClass:[NSArray class]])
        for (id one in v) if ([one isKindOfClass:[NSDictionary class]]) [kept addObject:one];
    return kept;
}
static NSArray *usageAgents(NSDictionary *usage) { return usageList(usage, @"agents"); }
static NSDictionary *usageAgentNamed(NSDictionary *usage, NSString *identifier) {
    for (NSDictionary *agent in usageAgents(usage)) if ([usageText(agent, @"id") isEqual:identifier]) return agent;
    return nil;
}
static NSDictionary *usageLimit(NSDictionary *agent, NSString *identifier) {
    for (NSDictionary *limit in usageList(agent, @"limits"))
        if ([identifier length] && [usageText(limit, @"id") isEqual:identifier]) return limit;
    return nil;
}
static BOOL usageIsOut(NSDictionary *limit) {
    if (usageNumber(limit, @"unlimited") || usageNumber(limit, @"reset")) return NO;
    return [usageText(limit, @"state") isEqual:@"out"] || (usageHas(limit, @"left") && usageNumber(limit, @"left") <= 0);
}

// MARK: Holding it to what can be shown. Both apps do this once, as a reading arrives, and draw only what comes out.

enum { UsageAgentsMost = 24, UsageLimitsMost = 48, UsageNameMost = 24, UsageAgentNameMost = 80, UsageIDMost = 120, UsagePageMost = 200 };
#define UsageTimeLast 4102444800.0      // the year 2100

// A name that is fit to show or to speak, or @"". No controls, nothing that turns the reading direction or hides.
static NSString *usageFit(id value, NSUInteger most) {
    static NSCharacterSet *never;
    if (!never) {
        NSMutableCharacterSet *set = [[NSMutableCharacterSet new] autorelease];
        for (NSCharacterSet *one in [NSArray arrayWithObjects:[NSCharacterSet controlCharacterSet], [NSCharacterSet illegalCharacterSet], nil])
            [set formUnionWithCharacterSet:one];
        unsigned int ranges[][2] = { { 0x7f, 0x9f }, { 0xad, 0xad }, { 0x61c, 0x61c }, { 0x180e, 0x180e }, { 0x200b, 0x200f },
            { 0x2028, 0x202e }, { 0x2060, 0x206f }, { 0xe000, 0xf8ff }, { 0xfeff, 0xfeff }, { 0xfff9, 0xfffd } };
        for (size_t i = 0; i < sizeof ranges / sizeof *ranges; i++)
            [set addCharactersInRange:NSMakeRange(ranges[i][0], ranges[i][1] - ranges[i][0] + 1)];
        never = [set copy];
    }
    if (![value isKindOfClass:[NSString class]]) return @"";
    NSString *text = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    // Counted as characters, as the broker does, and not in units of UTF-16. Half a character counts as none.
    NSUInteger count = [text lengthOfBytesUsingEncoding:NSUTF32LittleEndianStringEncoding] / 4;
    return (count || ![text length]) && count <= most && [text rangeOfCharacterFromSet:never].location == NSNotFound ? text : @"";
}
// A figure between two ends. One that is there and is anything else sets `bad`. Yes and no are not figures.
static NSNumber *usageFigure(NSDictionary *d, NSString *key, double low, double high, BOOL *bad) {
    id v = [d objectForKey:key];
    if (!v || v == [NSNull null]) return nil;
    BOOL yes = v == (id)[NSNumber numberWithBool:YES] || v == (id)[NSNumber numberWithBool:NO];
    double n = [v isKindOfClass:[NSNumber class]] && !yes ? [v doubleValue] : NAN;
    if (n >= low && n <= high) return v;
    *bad = YES;
    return nil;
}
static NSString *usageWord(NSDictionary *d, NSString *key, NSString *known) {
    NSString *word = usageText(d, key);
    return [word length] && [[known componentsSeparatedByString:@" "] containsObject:word] ? word : @"";
}
static NSNumber *usageFlag(NSDictionary *d, NSString *key) {
    return [NSNumber numberWithBool:usageHas(d, key) && usageNumber(d, key) != 0];
}
static NSNumber *usageLeftFigure(NSNumber *left) {
    // Down to a whole percent, but only what is used up says 0.
    double n = [left doubleValue];
    return [NSNumber numberWithInt:n > 0 ? MAX(1, (int)n) : 0];
}
// nil for a limit that cannot be shown as it was meant: a figure out of its range, or a name that is not fit to show.
static NSDictionary *usageCleanLimit(NSDictionary *raw) {
    NSString *identifier = usageFit([raw objectForKey:@"id"], UsageIDMost), *kind = usageWord(raw, @"kind", @"session week month");
    NSString *scope = usageFit([raw objectForKey:@"scope"], UsageNameMost);
    id given = [raw objectForKey:@"scope"];
    if (![identifier length] || (given && given != [NSNull null] && ![given isEqual:@""] && ![scope length])) return nil;
    NSMutableDictionary *limit = [NSMutableDictionary dictionaryWithObjectsAndKeys:identifier, @"id", [kind length] ? kind : @"other", @"kind",
        scope, @"scope", usageWord(raw, @"state", @"ok low out"), @"state", usageFlag(raw, @"unlimited"), @"unlimited",
        usageFlag(raw, @"reset"), @"reset", usageFlag(raw, @"fresh"), @"fresh", nil];
    struct { NSString *key; double most; } figures[] = { { @"left", 100 }, { @"window", 400 * 86400 }, { @"resets", UsageTimeLast },
        { @"runs_out", UsageTimeLast }, { @"used_count", 1e9 }, { @"limit_count", 1e9 } };
    BOOL bad = NO;
    for (size_t i = 0; i < sizeof figures / sizeof *figures; i++) {
        NSNumber *figure = usageFigure(raw, figures[i].key, 0, figures[i].most, &bad);
        if (figure) [limit setObject:i ? figure : usageLeftFigure(figure) forKey:figures[i].key];
    }
    return bad ? nil : limit;
}
static NSDictionary *usageCleanAgent(NSDictionary *raw, NSString *identifier) {
    NSMutableDictionary *agent = [NSMutableDictionary dictionaryWithObjectsAndKeys:identifier, @"id",
        usageFit([raw objectForKey:@"name"], UsageAgentNameMost), @"name", usageFit([raw objectForKey:@"plan"], UsageNameMost), @"plan",
        usageWord(raw, @"note", @"after_next_reply not_shared billed_by_use needs_update no_answer not_understood"), @"note",
        usageFit([raw objectForKey:@"note_version"], UsageNameMost), @"note_version", usageFit([raw objectForKey:@"page"], UsagePageMost), @"page",
        usageWord(raw, @"early_reset_result", @"reset nothing_to_reset none_left already_used failed busy changed"), @"early_reset_result", nil];
    NSString *state = usageWord(raw, @"state", @"ok low out over unknown unreported error"), *binding = usageText(raw, @"binding");
    // Enough of the limits for any agent, and always the one that the state speaks about.
    NSMutableArray *limits = [NSMutableArray array];
    NSMutableSet *ids = [NSMutableSet set];
    BOOL bound = ![binding length];
    for (NSDictionary *given in usageList(raw, @"limits")) {
        BOOL matters = [binding length] && [usageText(given, @"id") isEqual:binding];
        if ([limits count] >= UsageLimitsMost - (bound ? 0 : 1) && !matters) continue;
        if ([limits count] >= UsageLimitsMost) break;
        NSDictionary *limit = usageCleanLimit(given);
        if (!limit || [ids containsObject:[limit objectForKey:@"id"]]) continue;
        [ids addObject:[limit objectForKey:@"id"]];
        [limits addObject:limit];
        bound = bound || matters;
    }
    BOOL claims = [[NSArray arrayWithObjects:@"ok", @"low", @"out", @"over", nil] containsObject:state], offers = !!usageNumber(raw, @"early_reset_offer");
    if (claims && !bound) {     // what the state rests on could not be read, so it is not repeated
        state = @"error"; offers = NO;
        [agent setObject:@"not_understood" forKey:@"note"];
    }
    [agent setObject:[state length] ? state : @"unknown" forKey:@"state"];
    [agent setObject:limits forKey:@"limits"];
    [agent setObject:[ids containsObject:binding] ? binding : @"" forKey:@"binding"];
    NSMutableArray *gone = [NSMutableArray array];
    id listed = [raw objectForKey:@"scopes_out"];
    if ([listed isKindOfClass:[NSArray class]]) for (id one in listed) {
        NSString *scope = usageFit(one, UsageNameMost);
        if ([gone count] >= UsageLimitsMost) break;
        if ([scope length] && ![gone containsObject:scope]) [gone addObject:scope];
    }
    [agent setObject:gone forKey:@"scopes_out"];
    BOOL bad = NO;
    NSNumber *none = [NSNumber numberWithInt:0], *resets = usageFigure(raw, @"early_resets", 0, 1000, &bad);
    [agent setObject:resets ?: none forKey:@"early_resets"];
    [agent setObject:[NSNumber numberWithBool:offers && !bad] forKey:@"early_reset_offer"];
    [agent setObject:usageFigure(raw, @"checked", 0, UsageTimeLast, &bad) ?: none forKey:@"checked"];
    [agent setObject:usageFigure(raw, @"back", 0, UsageTimeLast, &bad) ?: none forKey:@"back"];
    NSDictionary *bill = [raw objectForKey:@"extra"];
    if ([bill isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *extra = [NSMutableDictionary dictionaryWithObject:usageFlag(bill, @"on") forKey:@"on"];
        for (NSString *key in [NSArray arrayWithObjects:@"used", @"limit", @"used_count", nil]) {
            NSNumber *figure = usageFigure(bill, key, 0, 1e9, &bad);
            if (figure) [extra setObject:figure forKey:key];
        }
        [extra setObject:usageFit([bill objectForKey:@"currency"], 3) forKey:@"currency"];
        [agent setObject:extra forKey:@"extra"];
    }
    return agent;
}
// The whole of `usage`, or nil where there is none. An agent without an ID of its own could not be told from another.
static NSDictionary *usageClean(id raw) {
    if (![raw isKindOfClass:[NSDictionary class]]) return nil;
    NSMutableArray *agents = [NSMutableArray array];
    NSMutableSet *ids = [NSMutableSet set];
    for (NSDictionary *given in usageAgents(raw)) {
        NSString *identifier = usageFit([given objectForKey:@"id"], UsageIDMost);
        if (![identifier length] || [ids containsObject:identifier]) continue;
        if ([agents count] >= UsageAgentsMost) break;
        [ids addObject:identifier];
        [agents addObject:usageCleanAgent(given, identifier)];
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:usageFlag(raw, @"checking"), @"checking", agents, @"agents", nil];
}
// `usage_alert` of a chat, held the same way, or nil.
static inline NSDictionary *usageCleanAlert(id raw) {
    if (![raw isKindOfClass:[NSDictionary class]]) return nil;
    NSString *state = usageWord(raw, @"state", @"low out over"), *scope = usageFit([raw objectForKey:@"scope"], UsageNameMost);
    BOOL bad = [usageText(raw, @"scope") length] && ![scope length];
    NSNumber *left = usageFigure(raw, @"left", 0, 100, &bad), *back = usageFigure(raw, @"back", 0, UsageTimeLast, &bad);
    if (bad || ![state length]) return nil;
    NSMutableDictionary *alert = [NSMutableDictionary dictionaryWithObjectsAndKeys:state, @"state", scope, @"scope", usageText(raw, @"limit"), @"limit",
        usageWord(raw, @"kind", @"session week month"), @"kind", back ?: [NSNumber numberWithInt:0], @"back", nil];
    if (left) [alert setObject:usageLeftFigure(left) forKey:@"left"];
    return alert;
}
// `error_limit` of a reply, or nil: then the agent's own words stay.
static inline NSDictionary *usageCleanError(id raw) {
    if (![raw isKindOfClass:[NSDictionary class]]) return nil;
    NSString *scope = usageFit([raw objectForKey:@"scope"], UsageNameMost);
    BOOL bad = [usageText(raw, @"scope") length] && ![scope length];
    NSNumber *resets = usageFigure(raw, @"resets", 0, UsageTimeLast, &bad);
    return bad ? nil : [NSDictionary dictionaryWithObjectsAndKeys:usageText(raw, @"agent"), @"agent", scope, @"scope",
        usageWord(raw, @"kind", @"session week month"), @"kind", resets ?: [NSNumber numberWithInt:0], @"resets", nil];
}

// What is true now of a reading taken earlier. The broker does the same before it sends one. A limit whose reset
// passes while this window shows the old one must not go on saying what was left before it.
static NSDictionary *usageAt(NSDictionary *agent, NSTimeInterval now) {
    NSMutableArray *limits = [NSMutableArray array];
    BOOL changed = NO;
    for (NSDictionary *limit in usageList(agent, @"limits")) {
        double resets = usageNumber(limit, @"resets");
        if (resets > 0 && resets <= now && !usageNumber(limit, @"reset") && (usageHas(limit, @"left") || usageIsOut(limit))) {
            NSMutableDictionary *past = [[limit mutableCopy] autorelease];
            [past removeObjectsForKeys:[NSArray arrayWithObjects:@"left", @"state", @"runs_out", @"used_count", nil]];
            [past setObject:[NSNumber numberWithBool:YES] forKey:@"reset"];
            limit = past;
            changed = YES;
        }
        [limits addObject:limit];
    }
    if (!changed) return agent;
    NSMutableDictionary *next = [[agent mutableCopy] autorelease];
    [next setObject:limits forKey:@"limits"];
    NSString *state = usageText(agent, @"state");
    [next setObject:[NSNumber numberWithBool:NO] forKey:@"early_reset_offer"];
    if ([state isEqual:@"error"] || [state isEqual:@"unreported"]) return next;
    BOOL general = NO, known = NO;
    for (NSDictionary *limit in limits) general = general || ![usageText(limit, @"scope") length];
    NSDictionary *binding = nil;
    NSMutableArray *gone = [NSMutableArray array];
    NSMutableSet *went = [NSMutableSet set];
    NSMutableDictionary *scopes = [NSMutableDictionary dictionary];     // the least each group of models has left
    double most = -1, least = 101, back = 0;
    for (NSDictionary *limit in limits) {
        NSString *scope = usageText(limit, @"scope");
        BOOL out = usageIsOut(limit);
        if ([scope length] && out && ![went containsObject:scope]) { [went addObject:scope]; [gone addObject:scope]; }
        if (general && [scope length]) continue;
        if (usageNumber(limit, @"unlimited")) { known = YES; most = 100; continue; }
        if (!out && !usageHas(limit, @"left")) continue;
        known = YES;
        double left = out ? 0 : usageNumber(limit, @"left"), resets = usageNumber(limit, @"resets");
        NSNumber *had = [scopes objectForKey:scope];
        [scopes setObject:[NSNumber numberWithDouble:had ? MIN(left, [had doubleValue]) : left] forKey:scope];
        if (out) back = MAX(back, resets);
        BOOL first = !binding || (out ? !usageIsOut(binding) || resets > usageNumber(binding, @"resets")
            : left < least || (left == least && usageNumber(limit, @"window") > usageNumber(binding, @"window")));
        if (first) { binding = limit; least = left; }
    }
    for (NSNumber *left in [scopes objectEnumerator]) most = MAX(most, [left doubleValue]);
    BOOL over = [state isEqual:@"over"], used = general ? least <= 0 : most == 0;
    double measure = general ? least : most;
    [next setObject:!known ? @"unknown" : used && binding ? (over ? @"over" : @"out") :
        binding && measure <= LMPowerLowPercent ? @"low" : @"ok" forKey:@"state"];
    [next setObject:binding ? usageText(binding, @"id") : @"" forKey:@"binding"];
    [next setObject:gone forKey:@"scopes_out"];
    [next setObject:[NSNumber numberWithDouble:used ? back : 0] forKey:@"back"];
    [next setObject:[NSNumber numberWithBool:usageNumber(agent, @"early_reset_offer") && binding && measure <= LMPowerLowPercent]
        forKey:@"early_reset_offer"];
    return next;
}

// MARK: Times. They answer "when", so a day this week goes by its name.

static NSInteger usageDays(NSCalendarDate *day, NSTimeInterval now) {
    return [day dayOfCommonEra] - [LMFormatsDay([NSDate dateWithTimeIntervalSince1970:now], nil) dayOfCommonEra];
}
// The year only where the day and the month could mean another one.
static NSString *usageDate(NSCalendarDate *day, NSTimeInterval now) {
    return LMFormatDate(day, nil, labs(usageDays(day, now)) > 180 ? LMDateYear : 0);
}
// "at 3:40 PM", "tomorrow at 9:00 AM", "Sunday at 9:00 AM" or "on Jan 14 at 9:00 AM".
static NSString *usageWhen(double when, NSTimeInterval now) {
    NSCalendarDate *day = LMFormatsDay([NSDate dateWithTimeIntervalSince1970:when], nil);
    NSString *time = [@"at " stringByAppendingString:LMFormatTime(day, nil, NO)];
    NSInteger days = usageDays(day, now);
    NSString *name = days == 0 ? nil : days == 1 ? @"tomorrow" : days == -1 ? @"yesterday" :
        days > -7 && days < 7 ? [day descriptionWithCalendarFormat:@"%A"] :
        [@"on " stringByAppendingString:usageDate(day, now)];
    return name ? [NSString stringWithFormat:@"%@ %@", name, time] : time;
}
// The same after "until".
static NSString *usageUntil(double when, NSTimeInterval now) {
    NSString *text = usageWhen(when, now);
    if ([text hasPrefix:@"at "] || [text hasPrefix:@"on "]) text = [text substringFromIndex:3];
    return [@"until " stringByAppendingString:text];
}
// A guess is not said to the minute: "around 2:10 PM", "tomorrow morning", "Thursday evening" or "around Jan 14".
static NSString *usageRoughly(double when, NSTimeInterval now) {
    NSCalendarDate *day = LMFormatsDay([NSDate dateWithTimeIntervalSince1970:when], nil);
    NSInteger days = usageDays(day, now), hour = [day hourOfDay];
    if (days <= 0) {
        NSDate *ten = [NSDate dateWithTimeIntervalSince1970:floor(when / 600) * 600];
        return [@"around " stringByAppendingString:LMFormatTime(ten, nil, NO)];
    }
    if (days > 6) return [@"around " stringByAppendingString:usageDate(day, now)];
    NSString *name = days == 1 ? @"tomorrow" : [day descriptionWithCalendarFormat:@"%A"];
    if (hour < 5) return [@"early " stringByAppendingString:name];
    return [NSString stringWithFormat:@"%@ %@", name, hour < 12 ? @"morning" : hour < 17 ? @"afternoon" : hour < 21 ? @"evening" : @"night"];
}
static NSString *usageAge(double checked, NSTimeInterval now) {
    if (checked <= 0) return @"";
    long ago = LMRowSeconds(checked, now);
    if (ago < 60) return @"Checked just now";
    if (ago >= 7 * 86400) return [@"Checked on " stringByAppendingString:usageDate(
        LMFormatsDay([NSDate dateWithTimeIntervalSince1970:checked], nil), now)];
    return [NSString stringWithFormat:@"Checked %@ ago", LMRowDuration(ago)];
}

// MARK: Words

static NSString *usageCapital(NSString *text) {
    return [text length] ? [[[text substringToIndex:1] uppercaseString] stringByAppendingString:[text substringFromIndex:1]] : text;
}
// "5 hours", "3 days": the length of a window that has no name of its own.
static NSString *usageLength(double window) {
    long s = (long)window;
    if (s < 60) return @"";
    return s % 86400 == 0 ? LMRowCount(s / 86400, @"day") : s % 3600 == 0 ? LMRowCount(s / 3600, @"hour") : LMRowCount(s / 60, @"minute");
}
// "this week", and what a limit of any other length is called.
static NSString *usageSpan(NSDictionary *limit) {
    NSString *kind = usageText(limit, @"kind");
    if ([kind isEqual:@"session"]) return @"this session";
    if ([kind isEqual:@"week"]) return @"this week";
    if ([kind isEqual:@"month"]) return @"this month";
    return @"this limit";
}
static NSString *usageKind(NSString *kind) {
    return [kind isEqual:@"session"] ? @"session limit" : [kind isEqual:@"week"] ? @"weekly limit" :
        [kind isEqual:@"month"] ? @"monthly limit" : @"limit";
}
static NSString *usageLabel(NSDictionary *limit) {
    NSString *kind = usageText(limit, @"kind"), *scope = usageText(limit, @"scope");
    NSString *label = [kind isEqual:@"session"] ? @"Session" : usageCapital(usageSpan(limit));
    if ([label isEqual:@"This limit"]) {
        NSString *length = usageLength(usageNumber(limit, @"window"));
        label = [length length] ? [NSString stringWithFormat:@"Every %@", length] : @"Limit";
    }
    return [scope length] ? [NSString stringWithFormat:@"%@ · %@", label, scope] : label;
}
static NSString *usageLabelNote(NSDictionary *limit) {
    return [usageText(limit, @"kind") isEqual:@"session"] ? usageLength(usageNumber(limit, @"window")) : @"";
}
static NSString *usageLeftWords(NSDictionary *limit) {
    if (usageNumber(limit, @"unlimited")) return @"No limit";
    if (usageNumber(limit, @"reset")) return @"Not known";
    if (usageIsOut(limit)) return @"Used up";
    return usageHas(limit, @"left") ? [NSString stringWithFormat:@"%ld%% left", (long)usageNumber(limit, @"left")] : @"Not known";
}
static NSString *usageResetWords(NSDictionary *limit, NSTimeInterval now) {
    double resets = usageNumber(limit, @"resets");
    if (usageNumber(limit, @"unlimited")) return @"";
    if (usageNumber(limit, @"reset")) return resets > 0 ? [@"Reset " stringByAppendingString:usageWhen(resets, now)] : @"Has reset";
    if (usageNumber(limit, @"fresh")) return @"Not used yet";
    return resets > 0 ? [@"Resets " stringByAppendingString:usageWhen(resets, now)] : @"";
}
static NSString *usageCountWords(NSDictionary *limit) {
    if (!usageHas(limit, @"used_count") || usageNumber(limit, @"limit_count") <= 0) return @"";
    long long all = (long long)usageNumber(limit, @"limit_count");
    return [NSString stringWithFormat:@"%@ of %@ %@ used", LMFormatInteger((long long)usageNumber(limit, @"used_count")),
        LMFormatInteger(all), all == 1 ? @"request" : @"requests"];
}
// One sentence for the meter of a limit, which is one stop for a screen reader.
static NSString *usageSpoken(NSDictionary *limit, NSTimeInterval now) {
    NSMutableArray *said = [NSMutableArray arrayWithObject:[usageLabel(limit) stringByReplacingOccurrencesOfString:@" ·" withString:@","]];
    NSString *left = usageLeftWords(limit), *resets = usageResetWords(limit, now), *count = usageCountWords(limit);
    [said addObject:[left hasSuffix:@"% left"] ? left : [left lowercaseString]];
    if ([count length]) [said addObject:count];
    if ([resets length]) [said addObject:[[[resets substringToIndex:1] lowercaseString] stringByAppendingString:[resets substringFromIndex:1]]];
    return [said componentsJoinedByString:@", "];
}
static NSString *usageNames(NSArray *names) {
    NSUInteger n = [names count];
    if (n < 2) return [names lastObject] ?: @"";
    if (n == 2) return [names componentsJoinedByString:@" and "];
    return [NSString stringWithFormat:@"%@ and %@", [[names subarrayWithRange:NSMakeRange(0, n - 1)] componentsJoinedByString:@", "],
        [names lastObject]];
}
static NSString *usageMoney(double amount, NSString *currency) {
    NSString *figure = LMFormatNumber(amount, 2);
    NSDictionary *signs = [NSDictionary dictionaryWithObjectsAndKeys:@"$", @"USD", @"€", @"EUR", @"£", @"GBP", nil];
    NSString *sign = [signs objectForKey:currency];
    return sign ? [sign stringByAppendingString:figure] : [NSString stringWithFormat:@"%@ %@", figure, currency];
}
// "$12.40 of $50.00 so far", or "17 extra requests so far" of an agent that counts them. Nothing where a sum came
// without a currency: a bare figure could be anything.
static NSString *usageSpent(NSDictionary *agent) {
    NSDictionary *extra = [[agent objectForKey:@"extra"] isKindOfClass:[NSDictionary class]] ? [agent objectForKey:@"extra"] : nil;
    NSString *currency = usageText(extra, @"currency");
    long long count = (long long)usageNumber(extra, @"used_count");
    if (count > 0) return [NSString stringWithFormat:@"%@ extra %@ so far", LMFormatInteger(count), count == 1 ? @"request" : @"requests"];
    NSCharacterSet *other = [[NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZ"] invertedSet];
    if (!usageHas(extra, @"used") || [currency length] != 3 || [currency rangeOfCharacterFromSet:other].length) return @"";
    NSString *used = usageMoney(usageNumber(extra, @"used"), currency);
    return usageNumber(extra, @"limit") > 0 ? [NSString stringWithFormat:@"%@ of %@ so far", used,
        usageMoney(usageNumber(extra, @"limit"), currency)] : [used stringByAppendingString:@" so far"];
}
static BOOL usageExtraOn(NSDictionary *agent) {
    NSDictionary *extra = [agent objectForKey:@"extra"];
    return usageNumber(extra, @"on") != 0;
}

typedef struct { NSString *word; int icon; unsigned ink; } UsageMark;
// What stands beside an agent's name. The word says it, the picture and the color only repeat it.
static UsageMark usageMark(NSDictionary *agent) {
    LMPalette p = LMPaletteCurrent();
    NSString *state = usageText(agent, @"state");
    if ([state isEqual:@"ok"]) return (UsageMark){ @"Plenty left", LMIconCheck, p.success };
    if ([state isEqual:@"low"]) return (UsageMark){ @"Running low", LMIconWarning, p.warning };
    if ([state isEqual:@"out"]) return (UsageMark){ @"Used up", LMIconClock, p.critical };
    if ([state isEqual:@"over"]) return (UsageMark){ @"Extra usage", LMIconPlus, p.warning };
    if ([state isEqual:@"error"]) return (UsageMark){ @"Couldn’t check", LMIconInfo, p.muted };
    if ([state isEqual:@"unreported"])
        return [usageText(agent, @"note") isEqual:@"billed_by_use"] ? (UsageMark){ @"Billed by use", LMIconInfo, p.muted }
            : (UsageMark){ @"Not reported", LMIconInfo, p.muted };
    return (UsageMark){ @"Not checked", LMIconInfo, p.muted };
}

static NSString *usageName(NSDictionary *agent) {
    NSString *name = usageText(agent, @"name");
    return [name length] ? name : @"This agent";
}
// A name such as Gemini Models takes a plural.
static BOOL usagePlural(NSString *scope) { return [[scope lowercaseString] hasSuffix:@"models"]; }
// "Opus is used up until Sunday at 9:00 AM."
static NSString *usageScopesOut(NSDictionary *agent, NSTimeInterval now) {
    NSMutableArray *names = [NSMutableArray array];
    double until = 0;
    BOOL same = YES;
    id listed = [agent objectForKey:@"scopes_out"];
    if (![listed isKindOfClass:[NSArray class]] || ![listed count]) return @"";
    NSMutableDictionary *returns = [NSMutableDictionary dictionary];      // when each group of models is back
    for (NSDictionary *limit in usageList(agent, @"limits")) if (usageIsOut(limit)) {
        NSString *scope = usageText(limit, @"scope");
        double back = MAX(usageNumber(limit, @"resets"), [[returns objectForKey:scope] doubleValue]);
        [returns setObject:[NSNumber numberWithDouble:back] forKey:scope];
    }
    NSMutableSet *seen = [NSMutableSet set];
    for (NSString *scope in listed) {
        if (![scope isKindOfClass:[NSString class]] || ![scope length] || [seen containsObject:scope]) continue;
        [seen addObject:scope];
        double back = [[returns objectForKey:scope] doubleValue];
        same = same && back > 0 && (![names count] || back == until);
        until = back;
        [names addObject:scope];
    }
    if (![names count]) return @"";
    BOOL plural = [names count] > 1 || usagePlural([names lastObject]);
    // Three by name. The rows have the rest.
    NSUInteger more = [names count] > 4 ? [names count] - 3 : 0;
    if (more) [names replaceObjectsInRange:NSMakeRange(3, more)
        withObjectsFromArray:[NSArray arrayWithObject:[NSString stringWithFormat:@"%lu other models", (unsigned long)more]]];
    return [NSString stringWithFormat:@"%@ %@ used up%@.", usageNames(names), plural ? @"are" : @"is",
        same ? [@" " stringByAppendingString:usageUntil(until, now)] : @""];
}
// The answer in words: may I go on, and if not, until when.
static NSString *usageVerdict(NSDictionary *agent, NSTimeInterval now, BOOL checking) {
    NSString *state = usageText(agent, @"state"), *note = usageText(agent, @"note"), *name = usageName(agent);
    NSArray *limits = usageList(agent, @"limits");
    NSDictionary *limit = usageLimit(agent, usageText(agent, @"binding"));
    NSString *scope = usageText(limit, @"scope"), *of = [scope length] ? [@" for " stringByAppendingString:scope] : @"";
    double resets = usageNumber(limit, @"resets");
    if ([state isEqual:@"unreported"])
        return [note isEqual:@"billed_by_use"] ? @"This sign-in is billed by use and has no plan limits."
            : [NSString stringWithFormat:@"%@ doesn’t share its limits with other apps.", name];
    if ([state isEqual:@"error"]) {
        NSString *version = usageText(agent, @"note_version");
        NSString *why = [note isEqual:@"needs_update"] ? ([version length] ? [NSString stringWithFormat:@"It needs version %@ or newer.", version]
            : @"It needs a newer version.") : [note isEqual:@"not_understood"] ? @"Its answer wasn’t understood." : @"It didn’t answer.";
        return [NSString stringWithFormat:@"Couldn’t check %@. %@%@", name, why, [limits count] ? @" This is the last reading." : @""];
    }
    if ([state isEqual:@"out"] || [state isEqual:@"over"]) {
        NSString *span = [usageSpan(limit) isEqual:@"this limit"] ? nil : usageCapital(usageSpan(limit));
        NSString *used = !span ? [NSString stringWithFormat:@"%@’s limit%@ is used up.", name, of]
            : [NSString stringWithFormat:@"%@’s limit%@ is used up.", span, of];
        if ([state isEqual:@"over"]) {
            NSString *spent = usageSpent(agent);
            return [NSString stringWithFormat:@"%@ Extra usage is on, so work continues and is billed.%@", used,
                [spent length] ? [NSString stringWithFormat:@" %@.", spent] : @""];
        }
        if ([scope length]) used = @"Every model is used up.";
        double back = usageNumber(agent, @"back") ?: resets;
        return back > now ? [NSString stringWithFormat:@"%@ Back %@.", used, usageWhen(back, now)] : used;
    }
    if ([state isEqual:@"ok"] || [state isEqual:@"low"]) {
        NSString *gone = usageScopesOut(agent, now);
        if ([gone length] && [state isEqual:@"ok"]) return [gone stringByAppendingString:@" Other models have room."];
        NSMutableArray *said = [NSMutableArray array];
        if (usageHas(limit, @"left") && usageNumber(limit, @"fresh"))
            [said addObject:[NSString stringWithFormat:@"%ld%% of %@ left%@. Not used yet.", (long)usageNumber(limit, @"left"), usageSpan(limit), of]];
        else if (usageHas(limit, @"left")) {
            // An agent whose limits all belong to groups of models is as good as its best group.
            BOOL scarce = [scope length] && [state isEqual:@"ok"] && usageNumber(limit, @"left") <= LMPowerLowPercent;
            if (scarce) [said addObject:[NSString stringWithFormat:@"%@ %@ running low.", scope, usagePlural(scope) ? @"are" : @"is"]];
            [said addObject:[NSString stringWithFormat:@"%ld%% of %@ left%@.", (long)usageNumber(limit, @"left"), usageSpan(limit), of]];
            if (resets > now) [said addObject:[NSString stringWithFormat:@"Resets %@.", usageWhen(resets, now)]];
            if (scarce) [said addObject:@"Other models have room."];
        }
        double ends = usageNumber(limit, @"runs_out");
        if (ends > now && (resets <= 0 || ends < resets))
            [said addObject:[NSString stringWithFormat:@"At this rate it runs out %@, before it resets.", usageRoughly(ends, now)]];
        if ([gone length]) [said addObject:gone];
        if (![said count]) for (NSDictionary *one in limits) if (usageNumber(one, @"unlimited")) return @"This plan has no limit.";
        return [said count] ? [said componentsJoinedByString:@" "] : @"No limits were reported.";
    }
    // Nothing known is true any more. The longest limit is the one that matters.
    NSDictionary *past = nil;
    for (NSDictionary *one in limits)
        if (usageNumber(one, @"reset") && (!past || usageNumber(one, @"window") > usageNumber(past, @"window"))) past = one;
    if (past) {
        NSString *span = [usageSpan(past) isEqual:@"this limit"] ? name : usageCapital(usageSpan(past));
        double at = usageNumber(past, @"resets");
        return [NSString stringWithFormat:@"%@’s limit reset%@. Not checked since.", span,
            at > 0 ? [@" " stringByAppendingString:usageWhen(at, now)] : @""];
    }
    if ([note isEqual:@"after_next_reply"]) return [NSString stringWithFormat:@"Shown after %@’s next reply.", name];
    return checking ? @"Checking now." : @"Not checked yet.";
}

static NSString *usageCountName(NSUInteger n) {
    NSArray *names = [NSArray arrayWithObjects:@"No", @"One", @"Both", @"All three", @"All four", @"All five", @"All six", @"All seven",
        @"All eight", @"All nine", @"All ten", nil];
    return n < [names count] ? [names objectAtIndex:n] : [NSString stringWithFormat:@"All %lu", (unsigned long)n];
}
// The whole page in a sentence or two: who can work, who cannot, and which has the most left.
static NSString *usageSummary(NSDictionary *usage, NSTimeInterval now) {
    NSArray *agents = usageAgents(usage);
    if (![usage isKindOfClass:[NSDictionary class]]) return @"No limits have been read yet.";
    if (![agents count]) return @"No agents are signed in. Sign in to one under AI Accounts to see its limits here.";
    NSMutableArray *room = [NSMutableArray array], *said = [NSMutableArray array], *failed = [NSMutableArray array];
    NSUInteger low = 0;
    double best = -1, second = -1;
    NSString *leader = nil;
    for (NSDictionary *one in agents) {
        NSDictionary *agent = usageAt(one, now);
        NSString *state = usageText(agent, @"state"), *name = usageName(agent);
        double back = usageNumber(agent, @"back");
        if ([state isEqual:@"ok"]) {
            [room addObject:name];
            NSDictionary *limit = usageLimit(agent, usageText(agent, @"binding"));
            double left = usageHas(limit, @"left") ? usageNumber(limit, @"left") : -1;
            if (left > best) { second = best; best = left; leader = name; }
            else second = MAX(second, left);
        } else if ([state isEqual:@"low"]) { low++; [said addObject:[name stringByAppendingString:@" is running low."]]; }
        else if ([state isEqual:@"out"])
            [said addObject:[NSString stringWithFormat:@"%@ is used up%@.", name,
                back > now ? [@" " stringByAppendingString:usageUntil(back, now)] : @""]];
        else if ([state isEqual:@"over"]) [said addObject:[name stringByAppendingString:@" is on extra usage."]];
        else if ([state isEqual:@"error"]) [failed addObject:name];
    }
    NSUInteger n = [room count];
    if (n) [said addObject:n > 1 && n == [agents count]
        ? [usageCountName(n) stringByAppendingString:@" agents have room."]
        : [NSString stringWithFormat:@"%@ %@ room.", usageNames(room), n == 1 ? @"has" : @"have"]];
    // Only when it is plainly so. Plans differ in size, so this compares how much of its own limit each has left.
    if (n > 1 && second >= 0 && best - second >= 10) [said addObject:[leader stringByAppendingString:@" has the most left."]];
    if ([failed count]) [said addObject:[NSString stringWithFormat:@"Couldn’t check %@.", usageNames(failed)]];
    if ([said count]) return [said componentsJoinedByString:@" "];
    if (usageNumber(usage, @"checking")) return @"Checking your agents.";
    for (NSDictionary *agent in agents) if (![usageText(agent, @"state") isEqual:@"unreported"]) return @"No limits have been read yet.";
    return [agents count] > 1 ? @"None of these agents report plan limits." : @"This agent reports no plan limits.";
}

static BOOL usageOffersReset(NSDictionary *agent) {
    return usageNumber(agent, @"early_reset_offer") && usageNumber(agent, @"early_resets") > 0;
}
static NSString *usageResetsLeft(NSDictionary *agent) {
    long n = (long)usageNumber(agent, @"early_resets");
    return n > 0 ? [LMRowCount(n, @"early reset") stringByAppendingString:@" available"] : @"";
}
static NSString *usageResetTitle(NSDictionary *agent) {
    return [NSString stringWithFormat:@"Use an early reset for %@?", usageName(agent)];
}
static NSString *usageResetReason(NSDictionary *agent, NSTimeInterval now) {
    NSDictionary *limit = usageLimit(agent, usageText(agent, @"binding"));
    double resets = usageNumber(limit, @"resets");
    long n = (long)usageNumber(agent, @"early_resets");
    return [NSString stringWithFormat:@"Its %@ resets now%@. This uses %@.", usageKind(usageText(limit, @"kind")),
        resets > now ? [@" instead of " stringByAppendingString:usageWhen(resets, now)] : @"",
        n > 1 ? [NSString stringWithFormat:@"one of your %ld early resets", n] : @"your only early reset"];
}
// The offer a person said yes to must still be the one that stands. What it is about counts, not the last percent.
static inline BOOL usageSameOffer(NSDictionary *shown, NSDictionary *current, NSTimeInterval now) {
    shown = usageAt(shown, now); current = usageAt(current, now);
    if (!usageOffersReset(shown) || !usageOffersReset(current)) return NO;
    for (NSString *key in [NSArray arrayWithObjects:@"id", @"binding", nil])
        if (![usageText(shown, key) isEqual:usageText(current, key)]) return NO;
    NSDictionary *one = usageLimit(shown, usageText(shown, @"binding")), *other = usageLimit(current, usageText(current, @"binding"));
    return usageNumber(shown, @"early_resets") == usageNumber(current, @"early_resets") &&
        [usageText(one, @"kind") isEqual:usageText(other, @"kind")] && fabs(usageNumber(one, @"resets") - usageNumber(other, @"resets")) < 60;
}
#define UsageOfferChanged @"The offer changed, so no early reset was used. Check the limits before you try again."
#define UsageOfferBusy @"The limits are being checked, so no early reset was used. Try again in a moment."
// Why the offer a person said yes to is not used, or nil when it can be. The broker takes no request while it reads.
static inline NSString *usageOfferRefused(NSDictionary *shown, NSDictionary *usage, NSTimeInterval now) {
    if (!usageSameOffer(shown, usageAgentNamed(usage, usageText(shown, @"id")), now)) return UsageOfferChanged;
    return usageNumber(usage, @"checking") ? UsageOfferBusy : nil;
}
static NSString *usageResetResult(NSDictionary *agent) {
    NSString *result = usageText(agent, @"early_reset_result");
    if ([result isEqual:@"reset"]) return @"The early reset was used.";
    if ([result isEqual:@"nothing_to_reset"]) return @"There was nothing to reset, so no early reset was used.";
    if ([result isEqual:@"none_left"]) return @"No early resets are left.";
    if ([result isEqual:@"already_used"]) return @"This early reset was already used.";
    if ([result isEqual:@"failed"]) return @"The early reset couldn’t be confirmed. Check again before you try once more.";
    // The broker took no request: it was reading the agent, or the offer had gone by the time it looked.
    if ([result isEqual:@"busy"]) return UsageOfferBusy;
    if ([result isEqual:@"changed"]) return UsageOfferChanged;
    return @"";
}
// Beside an agent's name in a menu. Nothing while it has room.
static inline NSString *usageMenuState(NSDictionary *agent, NSTimeInterval now) {
    agent = usageAt(agent, now);
    NSString *state = usageText(agent, @"state");
    double back = usageNumber(agent, @"back");
    if ([state isEqual:@"low"]) return @"Running low";
    if ([state isEqual:@"over"]) return @"Extra usage";
    if (![state isEqual:@"out"]) return nil;
    return back > now ? [@"Used up " stringByAppendingString:usageUntil(back, now)] : @"Used up";
}
// What is true now of a chat's alert. nil once the limit it speaks of has reset: the next reading says what is left.
static inline NSDictionary *usageAlertAt(NSDictionary *alert, NSDictionary *agent, NSTimeInterval now) {
    double back = usageNumber(alert, @"back"), resets = usageNumber(usageLimit(agent, usageText(alert, @"limit")), @"resets");
    return (back > 0 && back <= now) || (resets > 0 && resets <= now) ? nil : alert;
}
// The chip for the agent and model of one chat, from the broker's `usage_alert`: its label, and all of it in words for
// a tooltip and a screen reader. nil when there is nothing to say.
static inline NSString *usageAlertLabel(NSDictionary *alert) {
    NSString *state = usageText(alert, @"state");
    return [state isEqual:@"low"] ? @"Usage · Low" : [state isEqual:@"out"] ? @"Usage · Used Up" : [state isEqual:@"over"] ? @"Extra Usage" : nil;
}
static inline int usageAlertIcon(NSDictionary *alert) {
    NSString *state = usageText(alert, @"state");
    return [state isEqual:@"over"] ? LMIconPlus : [state isEqual:@"out"] ? LMIconClock : LMIconWarning;
}
static inline NSString *usageAlertWords(NSDictionary *alert, NSString *name, NSTimeInterval now) {
    NSString *state = usageText(alert, @"state"), *left = usageHas(alert, @"left") ?
        [NSString stringWithFormat:@"%ld%% left", (long)usageNumber(alert, @"left")] : @"running low";
    double back = usageNumber(alert, @"back");
    if ([state isEqual:@"over"]) left = @"used up. Extra usage is on";
    if ([state isEqual:@"out"]) left = back > now ? [@"used up " stringByAppendingString:usageUntil(back, now)] : @"used up";
    return [NSString stringWithFormat:@"%@ usage: %@, %@", [name length] ? name : @"Agent", usageLabel(alert), left];
}
// What a turn that ran into a limit says.
static inline NSString *usageFailure(NSDictionary *error, NSString *name, NSTimeInterval now) {
    NSString *scope = usageText(error, @"scope");
    double resets = usageNumber(error, @"resets");
    BOOL over = resets > 0 && resets <= now;
    NSString *said = [NSString stringWithFormat:over ? @"%@’s %@%@ was used up." : @"%@’s %@%@ is used up.", [name length] ? name : @"This agent", usageKind(usageText(error, @"kind")),
        [scope length] ? [@" for " stringByAppendingString:scope] : @""];
    if (resets <= 0) return said;
    return [said stringByAppendingFormat:over ? @" It reset %@." : @" It resets %@.", usageWhen(resets, now)];
}

// Many limits: six are shown whole. Of more, five, starting with the one that matters, those for every model and those
// that are low, in the order the agent gave them. The rest is one press away.
enum { UsageRowsWhole = 6, UsageRowsFirst = 5 };
static NSUInteger usageMoreLimits(NSDictionary *agent) {
    NSUInteger n = [usageList(agent, @"limits") count];
    return n > UsageRowsWhole ? n - UsageRowsFirst : 0;
}
static NSString *usageMoreTitle(NSDictionary *agent, BOOL all) {
    return all ? @"Show Fewer Limits" : [NSString stringWithFormat:@"Show %lu More Limits", (unsigned long)usageMoreLimits(agent)];
}
static NSArray *usageShown(NSDictionary *agent, BOOL all) {
    NSArray *limits = usageList(agent, @"limits");
    if (all || !usageMoreLimits(agent)) return limits;
    NSMutableIndexSet *kept = [NSMutableIndexSet indexSet];
    for (int pass = 0; pass < 4; pass++)
        for (NSUInteger i = 0; i < [limits count] && [kept count] < UsageRowsFirst; i++) {
            NSDictionary *limit = [limits objectAtIndex:i];
            BOOL low = usageIsOut(limit) || (usageHas(limit, @"left") && usageNumber(limit, @"left") <= LMPowerLowPercent);
            if (pass == 0 ? [usageText(limit, @"id") isEqual:usageText(agent, @"binding")] :
                pass == 1 ? ![usageText(limit, @"scope") length] : pass == 2 ? low : YES) [kept addIndex:i];
        }
    return [limits objectsAtIndexes:kept];
}
// Where an agent that shares nothing says it itself. The address comes from the broker's own table. Only a plain web page
// is ever opened: https, without a user, a password or a port.
static LMLink *usagePage(NSDictionary *agent) {
    NSString *page = usageText(agent, @"page");
    if (![usageText(agent, @"state") isEqual:@"unreported"] || ![usageText(agent, @"note") isEqual:@"not_shared"]) return nil;
    if (![page hasPrefix:@"https://"] || [page length] > UsagePageMost) return nil;
    NSString *host = [page substringFromIndex:8];
    NSRange end = [host rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"/?#\\"]];
    if (end.location != NSNotFound) host = [host substringToIndex:end.location];
    if (![host length] || [host rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"@:%"]].length) return nil;
    LMLink *link = [LMLink linkTo:page from:nil];
    return [link kind] == LMLinkWeb ? link : nil;
}

// MARK: The card

// How wide the words beside the meters are. Shared by the cards of a page, so that their meters stand under each other.
typedef struct { CGFloat label, left, reset; } UsageColumns;

@interface AgentUsageCard : NSView {
    NSDictionary *agent;
    NSString *look;                  // everything drawn, to tell a new reading from the same one again
    NSMutableArray *runs;            // the words and where they stand
    NSMutableDictionary *meters;     // by the id of the limit, so a new reading keeps its view
    NSButton *resetButton, *pageButton, *moreButton;
    NSTimeInterval now;
    NSRect mark;
    CGFloat textScale, width, height;
    UsageColumns wanted, shared;
    BOOL checking, all, rtl;
}
// NO when it already shows just this. Nothing is drawn, moved or said again then.
- (BOOL)configure:(NSDictionary *)reading at:(NSTimeInterval)time checking:(BOOL)busy all:(BOOL)every
    scale:(CGFloat)scale rtl:(BOOL)right;
// Buttons belong to the owner, which gives them their targets, names and place in the Tab order. nil for none.
// YES when one came or went.
- (BOOL)setReset:(NSButton *)reset page:(NSButton *)page more:(NSButton *)more;
// Gives the cards of a page the same columns, after all of them were configured. YES when one of them moved.
+ (BOOL)align:(NSArray *)cards;
- (CGFloat)preferredHeightForWidth:(CGFloat)w scale:(CGFloat)s;
- (NSString *)accessibilityLabel;
@end

@interface AgentUsageCard (Parts)
- (void)arrange:(CGFloat)w;
- (void)measure;
- (BOOL)hasMeter:(NSDictionary *)limit;
- (CGFloat)widthOf:(NSButton *)button;
@end

@interface UsageRun : NSObject { @public NSString *text; NSFont *font; unsigned ink; NSRect rect; BOOL trailing, wraps; }
@end
@implementation UsageRun
- (void)dealloc { [text release]; [font release]; [super dealloc]; }
@end

// As it is drawn. A font's own widths come short at some sizes, and the last word would be lost.
static CGFloat usageWide(NSString *text, NSFont *font) {
    return [text length] ? ceil([text sizeWithAttributes:[NSDictionary dictionaryWithObject:font forKey:NSFontAttributeName]].width) + 2 : 0;
}
static CGFloat usageLine(NSFont *font) { return ceil([font defaultLineHeightForFont]); }

static NSComparisonResult usageDown(NSView *a, NSView *b, void *context) {
    CGFloat one = NSMinY([a frame]), other = NSMinY([b frame]);
    return one < other ? NSOrderedAscending : one > other ? NSOrderedDescending : NSOrderedSame;
}

@implementation AgentUsageCard
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame]))
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(colorsChanged:) name:LMAppearanceDidChangeNotification object:nil];
    return self;
}
- (void)colorsChanged:(NSNotification *)note {
    width = 0;
    [self arrange:NSWidth([self bounds])];
    [self setNeedsDisplay:YES];
}
- (BOOL)isFlipped { return YES; }
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [agent release]; [look release]; [runs release]; [meters release];
    [super dealloc];
}
- (NSArray *)limits { return usageShown(agent, all); }
- (BOOL)isKnown { return ![usageText(agent, @"state") isEqual:@"unreported"]; }
- (NSString *)age { return [self isKnown] ? usageAge(usageNumber(agent, @"checked"), now) : @""; }
// What stands under the limits, one line for each.
- (NSArray *)notes {
    NSMutableArray *notes = [NSMutableArray array];
    NSString *resets = usageResetsLeft(agent), *spent = usageSpent(agent);
    if ([resets length]) [notes addObject:resets];
    if (usageExtraOn(agent) && ![usageText(agent, @"state") isEqual:@"over"])
        [notes addObject:[spent length] ? [@"Extra usage is on · " stringByAppendingString:spent] : @"Extra usage is on"];
    return notes;
}
- (NSString *)accessibilityLabel {
    NSMutableArray *said = [NSMutableArray arrayWithObject:usageName(agent)];
    if ([usageText(agent, @"plan") length]) [said addObject:[usageText(agent, @"plan") stringByAppendingString:@" plan"]];
    [said addObject:usageMark(agent).word];
    NSMutableString *label = [NSMutableString stringWithFormat:@"%@. %@", [said componentsJoinedByString:@", "], usageVerdict(agent, now, checking)];
    // A limit without a meter has no stop of its own.
    for (NSDictionary *limit in [self limits]) if (![self hasMeter:limit]) [label appendFormat:@" %@.", usageSpoken(limit, now)];
    for (NSString *note in [self notes]) [label appendFormat:@" %@.", note];
    if ([usageResetResult(agent) length]) [label appendFormat:@" %@", usageResetResult(agent)];
    if ([[self age] length]) [label appendFormat:@" %@.", [self age]];
    return label;
}
- (BOOL)hasMeter:(NSDictionary *)limit {
    return !usageNumber(limit, @"unlimited") && !usageNumber(limit, @"reset") && (usageHas(limit, @"left") || usageIsOut(limit));
}
- (BOOL)configure:(NSDictionary *)reading at:(NSTimeInterval)time checking:(BOOL)busy all:(BOOL)every
    scale:(CGFloat)scale rtl:(BOOL)right {
    NSDictionary *next = [usageAt(reading, time) retain];
    [agent release]; agent = next;
    now = time; checking = busy; all = every;
    textScale = MAX(1, scale);
    BOOL turned = right != rtl;
    rtl = right;
    NSMutableString *shown = [NSMutableString stringWithFormat:@"%@|%@|%g|%d|", usageText(agent, @"id"), [self accessibilityLabel], textScale, rtl];
    for (NSDictionary *limit in [self limits]) [shown appendFormat:@"%@|%@|", usageText(limit, @"id"), usageSpoken(limit, now)];
    if (!turned && [shown isEqual:look]) return NO;
    [look release]; look = [shown copy];
    [self measure];
    width = 0;
    [self arrange:NSWidth([self bounds])];
    [self setNeedsDisplay:YES];
    return YES;
}
// Of every limit, also of those that are folded away: opening them moves no meter sideways.
- (void)measure {
    CGFloat s = textScale;
    NSFont *strong = LMFont(LMTypeLabelSize * s, YES), *caption = LMFont(LMTypeCaptionSize * s, NO);
    wanted = (UsageColumns){0};
    for (NSDictionary *limit in usageList(agent, @"limits")) {
        NSString *note = usageLabelNote(limit);
        wanted.label = MAX(wanted.label, usageWide(usageLabel(limit), strong) + ([note length] ? LMSpace2 + usageWide(note, caption) : 0));
        wanted.left = MAX(wanted.left, usageWide(usageLeftWords(limit), strong));
        wanted.reset = MAX(wanted.reset, usageWide(usageResetWords(limit, now), caption));
    }
    if (!wanted.label) return;
    wanted.left = MAX(wanted.left, usageWide(@"100% left", strong));
    wanted.reset = MAX(wanted.reset, usageWide(@"Resets Wednesday at 10:00 AM", caption));
}
+ (BOOL)align:(NSArray *)cards {
    UsageColumns wide = {0};
    BOOL moved = NO;
    for (AgentUsageCard *card in cards) {
        wide.label = MAX(wide.label, card->wanted.label);
        wide.left = MAX(wide.left, card->wanted.left);
        wide.reset = MAX(wide.reset, card->wanted.reset);
    }
    for (AgentUsageCard *card in cards) {
        if (card->shared.label == wide.label && card->shared.left == wide.left && card->shared.reset == wide.reset) continue;
        card->shared = wide;
        card->width = 0;
        [card arrange:NSWidth([card bounds])];
        [card setNeedsDisplay:YES];
        moved = YES;
    }
    return moved;
}
- (BOOL)setReset:(NSButton *)reset page:(NSButton *)page more:(NSButton *)more {
    BOOL same = resetButton == reset && pageButton == page && moreButton == more;
    resetButton = reset; pageButton = page; moreButton = more;
    for (NSButton *button in [NSArray arrayWithObjects:moreButton ?: (id)[NSNull null], pageButton ?: (id)[NSNull null], resetButton ?: (id)[NSNull null], nil])
        if ([button isKindOfClass:[NSButton class]] && [button superview] != self) [self addSubview:button];
    for (NSView *view in [[[self subviews] copy] autorelease])
        if ([view isKindOfClass:[NSButton class]] && view != reset && view != page && view != more) [view removeFromSuperview];
    if (same) return NO;
    width = 0;
    [self arrange:NSWidth([self bounds])];
    return YES;
}

- (NSRect)put:(NSString *)text at:(NSRect)rect font:(NSFont *)font ink:(unsigned)ink trailing:(BOOL)trailing {
    if (![text length]) return NSZeroRect;
    UsageRun *run = [[UsageRun new] autorelease];
    run->text = [text copy]; run->font = [font retain]; run->ink = ink; run->rect = rect; run->trailing = trailing;
    [runs addObject:run];
    return rect;
}
// Whole, on as many lines as it needs. Returns where the next thing starts.
- (CGFloat)wrap:(NSString *)text x:(CGFloat)x y:(CGFloat)y width:(CGFloat)w font:(NSFont *)font ink:(unsigned)ink {
    if (![text length]) return y;
    CGFloat h = (usageWide(text, font) <= w ? usageLine(font) : MAX(usageLine(font), LMTextHeight(text, font, w))) + 2;
    [self put:text at:NSMakeRect(x, y, w, h) font:font ink:ink trailing:NO];
    ((UsageRun *)[runs lastObject])->wraps = YES;
    return y + h;
}

// Everything in one pass, from the leading edge. LMLogicalRect mirrors it.
- (void)arrange:(CGFloat)w {
    if (w < 40 || w == width) return;
    width = w;
    LMPalette p = LMPaletteCurrent();
    if (!runs) runs = [NSMutableArray new];
    if (!meters) meters = [NSMutableDictionary new];
    [runs removeAllObjects];
    CGFloat s = textScale, pad = w < 400 ? LMSpace3 : LMSpace4, inner = w - 2 * pad, y = pad;
    NSFont *title = LMFont(LMTypeCardTitleSize * s, YES), *body = LMFont(LMTypeLabelSize * s, NO);
    NSFont *caption = LMFont(LMTypeCaptionSize * s, NO), *strongCaption = LMFont(LMTypeCaptionSize * s, YES);

    // Who, on which plan, and how it stands.
    UsageMark state = usageMark(agent);
    NSString *name = usageName(agent), *plan = usageText(agent, @"plan");
    CGFloat icon = round(LMTypeLabelSize * s), wordW = usageWide(state.word, strongCaption), markW = icon + LMSpace1 + wordW;
    CGFloat nameW = usageWide(name, title), planW = usageWide(plan, caption), line = usageLine(title);
    unsigned ink = LMEnsureContrast(state.ink, p.controlBg, p.dark, 4.5);
    BOOL beside = nameW + LMSpace3 + markW <= inner;
    CGFloat room = beside ? inner - markW - LMSpace3 : inner;
    CGFloat nameH = nameW <= room ? line : LMTextHeight(name, title, room);
    if (nameW <= room) [self put:name at:NSMakeRect(pad, y, nameW, nameH) font:title ink:p.ink trailing:NO];
    else nameH = [self wrap:name x:pad y:y width:room font:title ink:p.ink] - y;
    BOOL planBeside = nameW + LMSpace2 + planW <= room;
    CGFloat drop = floor((line - usageLine(caption)) * .72);     // on one baseline
    if (planBeside) [self put:plan at:NSMakeRect(pad + nameW + LMSpace2, y + drop, planW, usageLine(caption)) font:caption ink:p.muted trailing:NO];
    CGFloat markX = beside ? pad + inner - markW : pad, markY = y;
    if (!planBeside) nameH += [self wrap:plan x:pad y:y + nameH width:room font:caption ink:p.muted] - (y + nameH);
    if (!beside) markY = y + nameH + LMSpace1;
    CGFloat markLine = beside ? line : MAX(icon, usageLine(strongCaption));
    mark = NSMakeRect(markX, markY + floor((markLine - icon) / 2), icon, icon);
    [self put:state.word at:NSMakeRect(markX + icon + LMSpace1, markY + floor((markLine - usageLine(strongCaption)) / 2), wordW, usageLine(strongCaption))
         font:strongCaption ink:ink trailing:NO];
    y = (beside ? y + nameH : markY + markLine) + LMSpace2;

    // The answer.
    y = [self wrap:usageVerdict(agent, now, checking) x:pad y:y width:inner font:body ink:p.ink];

    // Each limit on a line of its own, in the same columns on every card, or stacked where that is too narrow.
    NSArray *limits = [self limits];
    NSString *binding = usageText(agent, @"binding");
    BOOL single = [limits count] < 2;
    // In the page's columns where a meter still fits between them, else in this card's own.
    CGFloat meterH = round(LMSizeMeterTrack * s), labelW = 0, leftW = 0, resetW = 0, meterW = 0;
    UsageColumns tries[] = { shared, wanted };
    for (int i = shared.label > 0 ? 0 : 1; i < 2 && meterW < 72 * s; i++) {
        labelW = MAX(floor(inner * .27), tries[i].label); leftW = tries[i].left; resetW = tries[i].reset;
        meterW = inner - labelW - leftW - resetW - 3 * LMSpace3;
    }
    BOOL columns = meterW >= 72 * s;
    NSMutableSet *kept = [NSMutableSet set];
    if ([limits count]) y += LMSpace3;
    for (NSDictionary *limit in limits) {
        BOOL strong = !single && [usageText(limit, @"id") isEqual:binding], known = [self hasMeter:limit];
        NSFont *font = LMFont(LMTypeLabelSize * s, strong);
        NSString *label = usageLabel(limit), *note = usageLabelNote(limit), *left = usageLeftWords(limit);
        NSString *resets = usageResetWords(limit, now), *count = usageCountWords(limit);
        NSInteger percent = usageIsOut(limit) ? 0 : (NSInteger)usageNumber(limit, @"left");
        LMMeterTone tone = known ? LMMeterToneFor(percent) : LMMeterPlenty;
        unsigned leftInk = !known ? p.muted : tone == LMMeterCritical ? p.critical : tone == LMMeterLow ? p.warning : p.ink;
        CGFloat h = usageLine(font), lw = usageWide(label, font), noteW = [note length] ? LMSpace2 + usageWide(note, caption) : 0;
        CGFloat small = floor((h - usageLine(caption)) * .72);
        NSRect track;
        if (columns) {
            [self put:label at:NSMakeRect(pad, y, lw, h) font:font ink:p.ink trailing:NO];
            [self put:note at:NSMakeRect(pad + lw + LMSpace2, y + small, noteW, usageLine(caption)) font:caption ink:p.muted trailing:NO];
            CGFloat x = pad + labelW + LMSpace3;
            track = NSMakeRect(x, y + floor((h - meterH) / 2) + 1, meterW, meterH);
            [self put:left at:NSMakeRect(x + meterW + LMSpace3, y, leftW, h) font:font ink:leftInk trailing:NO];
            [self put:resets at:NSMakeRect(pad + inner - resetW, y + small, resetW, usageLine(caption)) font:caption ink:p.muted trailing:NO];
            y += h;
            if ([count length]) y = [self wrap:count x:x y:y + 2 width:inner - labelW - LMSpace3 font:caption ink:p.muted];
        } else {
            CGFloat own = usageWide(left, font);
            if (lw + noteW + LMSpace3 + own <= inner) {
                [self put:label at:NSMakeRect(pad, y, lw, h) font:font ink:p.ink trailing:NO];
                [self put:note at:NSMakeRect(pad + lw + LMSpace2, y + small, noteW, usageLine(caption)) font:caption ink:p.muted trailing:NO];
                [self put:left at:NSMakeRect(pad + inner - own, y, own, h) font:font ink:leftInk trailing:YES];
                y += h;
            } else {
                y = [self wrap:label x:pad y:y width:inner font:font ink:p.ink];
                y = [self wrap:note x:pad y:y width:inner font:caption ink:p.muted];
                y = [self wrap:left x:pad y:y width:inner font:font ink:leftInk];
            }
            track = NSMakeRect(pad, y + LMSpace1, inner, meterH);
            if (known) y = NSMaxY(track);
            NSString *under = [count length] && [resets length] ? [NSString stringWithFormat:@"%@ · %@", count, resets] : [count length] ? count : resets;
            if ([under length]) y = [self wrap:under x:pad y:y + LMSpace1 width:inner font:caption ink:p.muted];
        }
        if (known) {
            NSString *key = usageText(limit, @"id");
            LMMeter *meter = [meters objectForKey:key];
            if (!meter) {
                meter = [[[LMMeter alloc] initWithFrame:NSZeroRect] autorelease];
                [meters setObject:meter forKey:key];
            }
            if ([meter superview] != self) [self addSubview:meter];
            [meter setLeft:percent];
            [meter setLabel:usageSpoken(limit, now)];
            [meter setRightToLeft:rtl];
            [meter setFrame:LMLogicalRect(NSMakeRect(0, 0, w, 0), track, rtl)];
            [kept addObject:key];
        }
        y += columns ? LMSpace2 : LMSpace3;
    }
    if ([limits count]) y -= columns ? LMSpace2 : LMSpace3;
    for (NSString *key in [meters allKeys]) if (![kept containsObject:key]) {
        [[meters objectForKey:key] removeFromSuperview];
        [meters removeObjectForKey:key];
    }

    CGFloat control = MAX(LMSizeControl, round(30 * s));
    if (moreButton) {
        y += LMSpace2;
        CGFloat bw = MIN(inner, [self widthOf:moreButton]);
        [moreButton setFrame:LMLogicalRect(NSMakeRect(0, 0, w, 0), NSMakeRect(pad, y, bw, control), rtl)];
        y += control;
    }
    NSArray *notes = [self notes];
    NSString *result = usageResetResult(agent);
    if ([notes count] || [result length]) y += LMSpace3;
    for (NSString *note in notes) y = [self wrap:note x:pad y:y width:inner font:caption ink:p.ink];
    y = [self wrap:result x:pad y:y width:inner font:strongCaption
              ink:[usageText(agent, @"early_reset_result") isEqual:@"failed"] ? p.critical : p.ink];

    // How old it is, and what can be done, on one line where both fit.
    NSString *age = [self age];
    NSButton *button = resetButton ?: pageButton;
    CGFloat ageW = usageWide(age, caption), ageH = usageLine(caption), buttonW = button ? MIN(inner, [self widthOf:button]) : 0;
    if (button && ageW + (ageW ? LMSpace3 : 0) + buttonW <= inner) {
        y += LMSpace2;
        [self put:age at:NSMakeRect(pad, y + floor((control - ageH) / 2), ageW, ageH) font:caption ink:p.muted trailing:NO];
        [button setFrame:LMLogicalRect(NSMakeRect(0, 0, w, 0), NSMakeRect(pad + inner - buttonW, y, buttonW, control), rtl)];
        y += control;
    } else {
        if ([age length]) y = [self wrap:age x:pad y:y + LMSpace3 width:inner font:caption ink:p.muted];
        if (button) {
            y += LMSpace2;
            CGFloat bh = MAX(control, LMTextHeight([button title], [button font], buttonW - LMSpace4) + LMSpace2);
            [button setFrame:LMLogicalRect(NSMakeRect(0, 0, w, 0), NSMakeRect(pad, y, buttonW, bh), rtl)];
            y += bh;
        }
    }
    height = ceil(y + pad);
    // A screen reader goes through the views in this order: from the top down.
    [self sortSubviewsUsingFunction:usageDown context:NULL];
}
- (CGFloat)widthOf:(NSButton *)button {
    NSFont *font = LMFont(LMTypeLabelSize * textScale, NO);
    if (![[button font] isEqual:font]) [button setFont:font];
    return MAX(LMSizeButtonMinWidth, usageWide([button title], font) + LMSpace6);
}
- (CGFloat)preferredHeightForWidth:(CGFloat)w scale:(CGFloat)s {
    if (MAX(1, s) != textScale) { textScale = MAX(1, s); [self measure]; width = 0; }
    [self arrange:w];
    return height;
}
- (void)setFrame:(NSRect)frame {
    [super setFrame:frame];
    [self arrange:NSWidth(frame)];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    NSBezierPath *card = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, .5, .5) xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [LMRawColor(p.controlBg) setFill]; [card fill];
    [LMRawColor(p.border) setStroke]; [card setLineWidth:LMStrokeRule]; [card stroke];
    for (UsageRun *run in runs) {
        NSMutableParagraphStyle *style = [[NSMutableParagraphStyle new] autorelease];
        [style setAlignment:run->trailing != rtl ? NSRightTextAlignment : NSLeftTextAlignment];
        [style setLineBreakMode:run->wraps ? NSLineBreakByWordWrapping : NSLineBreakByClipping];
        [run->text drawInRect:LMLogicalRect(b, run->rect, rtl) withAttributes:[NSDictionary dictionaryWithObjectsAndKeys:run->font, NSFontAttributeName,
            LMRawColor(run->ink), NSForegroundColorAttributeName, style, NSParagraphStyleAttributeName, nil]];
    }
    UsageMark state = usageMark(agent);
    LMDrawIcon((LMIcon)state.icon, LMLogicalRect(b, mark, rtl), LMRawColor(LMEnsureContrast(state.ink, p.controlBg, p.dark, 4.5)), rtl);
}
@end

// What stands above the cards: the answer for all of them, and Check Again. The button keeps its size and place and the
// keyboard while it works, and the indicator has its room from the start, so nothing under it ever moves.
@interface AgentUsageHeader : NSView {
    NSString *summary;
    NSTextField *words;
    LMLoadingIndicator *working;
    NSButton *check;                 // the owner's, or nil when there is nobody to ask
    CGFloat textScale;
    BOOL rtl, checking, asked;
}
- (void)configure:(NSString *)sentence checking:(BOOL)busy button:(NSButton *)button scale:(CGFloat)scale rtl:(BOOL)right;
- (void)personAsked;                 // The outcome of a press is announced. Later readings arrive quietly.
- (CGFloat)preferredHeightForWidth:(CGFloat)w scale:(CGFloat)s;
- (CGFloat)arrange:(CGFloat)w;
@end
@implementation AgentUsageHeader
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        textScale = 1;
        words = LMFormLabel(self, @"");
        working = [[[LMLoadingIndicator alloc] initWithFrame:NSZeroRect] autorelease];
        [working setLabel:@"Checking your agents"];
        [working setActive:NO];
        [working setWorking:NO];
        [self addSubview:working];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(colorsChanged:) name:LMAppearanceDidChangeNotification object:nil];
    }
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [working setWorkingDelayed:NO];
    [summary release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (void)colorsChanged:(NSNotification *)note { [words setTextColor:LMRawColor(LMPaletteCurrent().ink)]; }
- (void)personAsked { asked = YES; }
- (void)configure:(NSString *)sentence checking:(BOOL)busy button:(NSButton *)button scale:(CGFloat)scale rtl:(BOOL)right {
    if (![summary isEqual:sentence]) { [summary release]; summary = [sentence copy]; [words setStringValue:summary]; }
    textScale = MAX(1, scale);
    rtl = right;
    if (check && check != button) [check removeFromSuperview];
    check = button;
    if (check && [check superview] != self) [self addSubview:check];
    [check setTitle:busy ? @"Checking…" : @"Check Again"];
    if (busy != checking) [working setWorkingDelayed:busy];
    if (checking && !busy && asked) { asked = NO; LMAnnounce(self, summary); }
    checking = busy;
    [self colorsChanged:nil];
    [self arrange:NSWidth([self bounds])];
}
- (CGFloat)arrange:(CGFloat)w {
    NSFont *font = LMFont(LMTypeBodySize * textScale, NO), *own = LMFont(LMTypeLabelSize * textScale, NO);
    CGFloat control = MAX(LMSizeControl, round(30 * textScale)), side = round(LMSizeLoading * textScale), button = 0;
    if (check) {
        if (![[check font] isEqual:own]) [check setFont:own];
        button = MIN(w, MAX(usageWide(@"Check Again", own), usageWide(@"Checking…", own)) + LMSpace6);
    }
    CGFloat extra = check ? LMSpace3 + side + LMSpace2 + ceil(button) : 0;
    BOOL beside = w - extra >= 300 * textScale;
    CGFloat room = beside ? w - extra : w, h = LMTextHeight(summary ?: @"", font, room) + 2, y = beside ? MAX(0, floor((control - h) / 2)) : 0;
    NSRect box = NSMakeRect(0, 0, w, 0);
    if (![[words font] isEqual:font]) [words setFont:font];
    [words setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
    [words setFrame:LMLogicalRect(box, NSMakeRect(0, y, room, h), rtl)];
    if (!check) return h;
    CGFloat top = beside ? 0 : h + LMSpace2, x = beside ? w - ceil(button) : 0;
    [check setFrame:LMLogicalRect(box, NSMakeRect(x, top, ceil(button), control), rtl)];
    [working setFrame:LMLogicalRect(box, NSMakeRect(beside ? x - LMSpace2 - side : ceil(button) + LMSpace2, top + floor((control - side) / 2), side, side), rtl)];
    return beside ? MAX(control, y + h) : top + control;
}
- (CGFloat)preferredHeightForWidth:(CGFloat)w scale:(CGFloat)s { textScale = MAX(1, s); return [self arrange:w]; }
- (void)setFrame:(NSRect)frame { [super setFrame:frame]; [self arrange:NSWidth(frame)]; }
@end

// MARK: Being looked at

// Tells its owner when its window comes on screen or leaves it, and when something on show stops being true: at the moment
// a limit resets, and for an age that reads differently at most once a minute. It has one timer, and none while the window
// is minimized, covered whole or closed.
@interface AgentUsageClock : NSObject {
    id owner;                        // not retained
    SEL aged, seen;
    NSWindow *window;                // not retained
    NSArray *agents;
    NSTimeInterval last, due, back;
    BOOL wasSeen, ages, soon;        // soon: it wakes on the next turn of the loop
}
- (id)initWithOwner:(id)object aged:(SEL)tick seen:(SEL)look;
- (void)follow:(NSWindow *)next;     // nil when the owner's part of it is not showing
// After each reading or draw. Plans the next change. `shows` is whether their ages are on screen, and `when` one more
// moment to wake at, or 0.
- (void)setAgents:(NSArray *)shown ages:(BOOL)shows until:(double)when;
- (BOOL)isSeen;
- (void)stop;                        // before the owner goes
- (void)check;
@end
@implementation AgentUsageClock
- (id)initWithOwner:(id)object aged:(SEL)tick seen:(SEL)look {
    if ((self = [super init])) {
        owner = object; aged = tick; seen = look;
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        for (NSString *name in [NSArray arrayWithObjects:LMStatusLeftScreens, LMStatusEnteredScreens, NSWindowDidMiniaturizeNotification,
                NSWindowDidDeminiaturizeNotification, NSWindowDidBecomeKeyNotification, NSWindowWillCloseNotification, nil])
            [center addObserver:self selector:@selector(windowMoved:) name:name object:nil];
    }
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [agents release];
    [super dealloc];
}
- (BOOL)isSeen { return window && [window isVisible] && ![window isMiniaturized] && !lmOffScreens(window); }
- (void)cancel {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(tick) object:nil];
    due = 0; soon = NO;
}
- (void)stop {
    [self cancel];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    owner = nil; window = nil;
}
- (void)plan {
    if (!wasSeen || ![self isSeen]) { [self cancel]; return; }
    if (soon) return;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970], at = back > now ? back : 0, age = 0;
    for (NSDictionary *agent in agents) {
        NSTimeInterval one = ages ? LMRowNextChange(LMRowQuiet, usageNumber(agent, @"checked"), now) : 0;
        if (one && (!age || one < age)) age = one;
        for (NSDictionary *limit in usageList(agent, @"limits")) {
            one = usageNumber(limit, @"resets");
            if (one > now && (!at || one < at)) at = one;
        }
    }
    // An age can wait for the minute. A limit that resets cannot, and takes the ages along.
    if (age) { age = MAX(age, last + 60); at = at ? MIN(at, age) : age; }
    if (!at) { [self cancel]; return; }
    if (due && fabs(due - at) < .5) return;
    [self cancel];
    due = at;
    [self performSelector:@selector(tick) withObject:nil afterDelay:MAX(.05, at - now + .05)];
}
- (void)tick {
    due = 0; soon = NO;
    last = [[NSDate date] timeIntervalSince1970];
    [owner performSelector:aged];
    [window update];       // no event led here, and a screen reader hears of changes after one
    [self plan];
}
- (void)check {
    BOOL now = [self isSeen];
    if (now == wasSeen) { [self plan]; return; }
    wasSeen = now;
    [self cancel];
    // What stood there while nobody looked may be old. Not from inside the owner's own drawing.
    if (now) { soon = YES; [self performSelector:@selector(tick) withObject:nil afterDelay:0]; }
    if (seen) [owner performSelector:seen];
}
- (void)follow:(NSWindow *)next {
    window = next;
    [self check];
}
- (void)setAgents:(NSArray *)shown ages:(BOOL)shows until:(double)when {
    if (agents != shown) { [agents release]; agents = [shown retain]; }
    ages = shows; back = when;
    [self plan];
}
- (void)windowMoved:(NSNotification *)note {
    if ([[note name] isEqual:LMStatusLeftScreens] || [[note name] isEqual:LMStatusEnteredScreens]) lmNoteScreens(note);
    if (!window || [note object] != window) return;
    if ([[note name] isEqual:NSWindowWillCloseNotification]) window = nil;
    [self check];
}
@end
