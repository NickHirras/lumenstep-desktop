// SPDX-License-Identifier: GPL-2.0-or-later
// Assistant's Usage sheet: the summary, Check Again and one card for each agent, as in System Settings. The agent of the
// open chat comes first and the others keep the order of AI Accounts for as long as the sheet is open.

@interface LMReview (AssistantUsageLayout)
- (NSButton *)button:(NSString *)title action:(SEL)selector;
- (CGFloat)measureBody:(CGFloat)width;
- (NSArray *)bodyControls;
@end

@class AssistantUsageSheet;
@protocol AssistantUsageOwner
- (void)checkUsageAgain:(AssistantUsageSheet *)sheet;
@end

@interface AssistantUsageSheet : LMReview {
@public
    NSString *early;               // the agent whose early reset was asked for
    NSString *first;
    NSArray *order;                // agents' ids, top to bottom
    NSDictionary *usage;
    AgentUsageHeader *head;
    NSMutableDictionary *cards, *buttons;
    NSMutableSet *open;            // agents whose every limit is shown
    NSMutableSet *wanted;          // the keys of the buttons this reading has a use for
    NSString *said;                // by the header, to leave an unchanged sheet as it is
}
- (void)show:(NSDictionary *)reading agent:(NSString *)chosen;
- (void)tell:(NSString *)words;    // above the figures, and aloud
@end

@implementation AssistantUsageSheet
- (void)dealloc {
    [early release]; [first release]; [order release]; [usage release];
    [cards release]; [buttons release]; [open release]; [wanted release]; [said release];
    [super dealloc];
}

- (NSButton *)button:(NSString *)title key:(NSString *)key action:(SEL)selector {
    NSButton *button = [buttons objectForKey:key];
    [wanted addObject:key];
    if (!button) {
        button = [self button:title action:selector];
        [button removeFromSuperview];      // the card or the header takes it
        [buttons setObject:button forKey:key];
    }
    [button setTitle:title];
    [button setFont:LMFont(LMTypeLabelSize * textScale, NO)];
    return button;
}
- (NSString *)agentOf:(NSButton *)button {
    NSString *key = [[buttons allKeysForObject:button] lastObject];
    return [key substringFromIndex:NSMaxRange([key rangeOfString:@"."])];
}

- (void)show:(NSDictionary *)reading agent:(NSString *)chosen {
    if (dismissed) return;
    if (!cards) {
        cards = [NSMutableDictionary new]; buttons = [NSMutableDictionary new]; open = [NSMutableSet new]; wanted = [NSMutableSet new];
        first = [chosen copy];
        head = [[[AgentUsageHeader alloc] initWithFrame:NSZeroRect] autorelease];
        [[body documentView] addSubview:head];
        alternativeButton = [self button:@"Open Usage Settings…" action:@selector(selectAlternative:)];
        if ([alternativeButton superview] != [cancelButton superview]) [[cancelButton superview] addSubview:alternativeButton];
        textScale = assistantReadingScale();
        rtl = LMViewIsRTL([[self window] contentView]);
    }
    if (reading != usage) { [usage release]; usage = [reading retain]; }
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    BOOL checking = usageNumber(usage, @"checking") != 0, moved = NO;
    // Which of the sheet's own buttons has the keyboard, before one of them goes.
    NSString *focus = [[[[buttons allKeysForObject:[[self window] firstResponder]] lastObject] retain] autorelease];
    [wanted removeAllObjects];
    NSMutableArray *ids = [NSMutableArray array];
    NSMutableDictionary *kept = [NSMutableDictionary dictionary];
    for (NSDictionary *agent in usageAgents(usage)) {
        NSString *aid = dictStr(agent, @"id");
        if ([aid isEqual:first]) [ids insertObject:aid atIndex:0]; else [ids addObject:aid];
        NSDictionary *current = usageAt(agent, now);
        BOOL all = [open containsObject:aid];
        AgentUsageCard *card = [cards objectForKey:aid];
        if (!card) card = [[[AgentUsageCard alloc] initWithFrame:NSZeroRect] autorelease];
        [kept setObject:card forKey:aid];
        NSButton *more = nil, *web = nil, *reset = nil;
        if (usageMoreLimits(current)) {
            more = [self button:usageMoreTitle(current, all) key:[@"more." stringByAppendingString:aid] action:@selector(toggleLimits:)];
            [more setToolTip:[NSString stringWithFormat:@"%@ for %@", [more title], usageName(current)]];
        }
        if (usagePage(current)) {
            web = [self button:@"Open Usage Page" key:[@"page." stringByAppendingString:aid] action:@selector(openPage:)];
            [web setToolTip:[NSString stringWithFormat:@"Open %@’s usage page in the browser", usageName(current)]];
        }
        if (usageOffersReset(current)) {
            reset = [self button:@"Use Early Reset…" key:[@"reset." stringByAppendingString:aid] action:@selector(askForReset:)];
            [reset setToolTip:[NSString stringWithFormat:@"Use an early reset for %@", usageName(current)]];
        }
        moved |= [card configure:agent at:now checking:checking all:all scale:textScale rtl:rtl];
        moved |= [card setReset:reset page:web more:more];
    }
    moved |= [AgentUsageCard align:[kept allValues]];
    BOOL nobody = usage && ![ids count];
    NSString *summary = usageSummary(usage, now), *next = [NSString stringWithFormat:@"%d %@", checking, summary];
    moved |= ![said isEqual:next];
    [said release]; said = [next copy];
    [head configure:summary checking:checking
        button:nobody ? nil : [self button:checking ? @"Checking…" : @"Check Again" key:@"check." action:@selector(checkAgain:)] scale:textScale rtl:rtl];
    for (NSString *aid in [cards allKeys])
        if (![kept objectForKey:aid]) { [[cards objectForKey:aid] removeFromSuperview]; moved = YES; }
    [cards setDictionary:kept];
    moved |= ![order isEqual:ids];
    [order release]; order = [ids copy];
    // A button without a use would be offered again with an old name.
    for (NSString *key in [buttons allKeys]) if (![wanted containsObject:key]) {
        [[buttons objectForKey:key] removeFromSuperview];
        [buttons removeObjectForKey:key];
        moved = YES;
    }
    if (!moved) return;
    // Reading order is the order of the views.
    for (NSString *aid in order) {
        NSView *card = [cards objectForKey:aid];
        if ([card superview] != [body documentView]) [[body documentView] addSubview:card];
    }
    [self setTextScale:textScale touch:touch rightToLeft:rtl];
    // The button that had the keyboard may be gone, as after an early reset. Another one of its agent takes it.
    if (!focus || [buttons objectForKey:focus]) return;
    NSString *aid = [focus substringFromIndex:NSMaxRange([focus rangeOfString:@"."])];
    NSButton *heir = [buttons objectForKey:[@"more." stringByAppendingString:aid]] ?: [buttons objectForKey:[@"page." stringByAppendingString:aid]] ?:
        [buttons objectForKey:@"check."] ?: cancelButton;
    [[self window] makeFirstResponder:heir];
    if (heir != cancelButton) [heir scrollRectToVisible:NSInsetRect([heir bounds], -LMSpace1, -LMSpace1)];
}
- (void)tell:(NSString *)words {
    [explanation setStringValue:words];
    [self setTextScale:textScale touch:touch rightToLeft:rtl];
    LMAnnounce(self, words);
}

- (CGFloat)measureBody:(CGFloat)width {
    CGFloat y = [super measureBody:width];
    if (!head) return y;
    CGFloat h = [head preferredHeightForWidth:width scale:textScale];
    [head setFrame:NSMakeRect(0, y + LMSpace3, width, h)];
    y += LMSpace3 + h + LMSpace1;
    for (NSString *aid in order) {
        AgentUsageCard *card = [cards objectForKey:aid];
        h = [card preferredHeightForWidth:width scale:textScale];
        [card setFrame:NSMakeRect(0, y + LMSpace3, width, h)];
        y += LMSpace3 + h;
    }
    return y;
}

- (NSArray *)bodyControls {
    NSMutableArray *found = [NSMutableArray array];
    if ([[buttons objectForKey:@"check."] isDescendantOf:head]) [found addObject:[buttons objectForKey:@"check."]];
    for (NSString *aid in order)
        for (NSView *view in [[cards objectForKey:aid] subviews])
            if ([view isKindOfClass:[NSButton class]] && ![view isHidden]) [found addObject:view];
    return found;
}

- (void)checkAgain:(id)sender {
    if (usageNumber(usage, @"checking")) return;       // it is under way
    [head personAsked];
    [explanation setStringValue:@""];                  // the person does what it said
    [self setTextScale:textScale touch:touch rightToLeft:rtl];
    [(id<AssistantUsageOwner>)target checkUsageAgain:self];
}
- (void)toggleLimits:(NSButton *)sender {
    NSString *aid = [self agentOf:sender];
    if ([open containsObject:aid]) [open removeObject:aid]; else [open addObject:aid];
    [self show:usage agent:nil];
}
- (void)openPage:(NSButton *)sender {
    if (![usagePage(usageAgentNamed(usage, [self agentOf:sender])) openAddress])
        [self tell:@"The page couldn’t be opened. Check the default browser in Default Apps."];
}
- (void)askForReset:(NSButton *)sender {
    early = [[self agentOf:sender] copy];
    [self cancel:sender];
}
@end
