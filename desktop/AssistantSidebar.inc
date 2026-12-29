// SPDX-License-Identifier: GPL-2.0-or-later
// What a chat's row in the list says without the chat being opened. Every word here is the
// window's own or the person's: never the chat's status or a tool's label, which an agent writes
// and which can be a whole command or a path, secrets and all.

// The window that has the keyboard as the theme says it, 0 when another app has it or nothing has
// been said yet: what is not announced is not focus. AppKit does not know, and goes on calling the
// last window key.
static NSInteger assistantKeyboardWindow = 0;
// Whether this process has been told about the keyboard at all. On a touch-only tablet, or where
// no notice is passed on, a person's own press, finger or key is what says they are at a window.
static BOOL assistantKeyboardTold = NO;

static NSString *assistantReceipt(NSDictionary *t) {
    return [NSString stringWithFormat:@"%@/%@", dictStr(t, @"id"), dictStr(t, @"unread")];
}

// JSON's true and false are numbers to Foundation, and would count as 1 and 0.
static BOOL assistantIsNumber(id value) {
    return [value isKindOfClass:[NSNumber class]] && ![value isKindOfClass:[[NSNumber numberWithBool:YES] class]];
}

// A whole number from the broker, or 0 for anything else.
static long assistantWhole(NSDictionary *d, NSString *key) {
    id value = [d objectForKey:key];
    if (!assistantIsNumber(value)) return 0;
    double number = [value doubleValue];
    return number >= 1 && number <= 1000000 && number == (long)number ? (long)number : 0;
}

// Seconds since 1970 from the broker, or 0 for unknown: no number, not finite, negative or more
// than a day ahead of this clock.
static NSTimeInterval assistantTime(NSDictionary *d, NSString *key) {
    id value = [d objectForKey:key];
    double when = assistantIsNumber(value) ? [value doubleValue] : 0;
    return isfinite(when) && when >= 0 && when <= [[NSDate date] timeIntervalSince1970] + 86400 ? when : 0;
}

// What a running turn is doing, worded from the broker's closed set. Nil for just working.
static NSString *assistantActivity(NSDictionary *t) {
    NSDictionary *activity = dictSub(t, @"activity");
    NSString *kind = dictStr(activity, @"kind");
    if ([kind isEqual:@"summarizing"]) {
        long part = assistantWhole(activity, @"part"), of = assistantWhole(activity, @"of");
        return part && part <= of ? [NSString stringWithFormat:@"Summarizing section %ld of %ld", part, of] : nil;
    }
    return [[NSDictionary dictionaryWithObjectsAndKeys:@"Starting", @"starting", @"Resuming", @"resuming",
        @"Responding", @"responding", @"Using a tool", @"tool", @"Question skipped", @"skipped",
        @"Permission denied", @"denied", nil] objectForKey:kind];
}

- (void)followReader {
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(readerMoved:) name:@"LumenKeyboardFocus" object:nil];
    [center addObserver:self selector:@selector(readerMoved:) name:NSWindowDidBecomeKeyNotification object:window];
    [center addObserver:self selector:@selector(readerMoved:) name:NSWindowDidDeminiaturizeNotification object:window];
    [center addObserver:self selector:@selector(readerMoved:) name:LMStatusLeftScreens object:window];
    [center addObserver:self selector:@selector(readerMoved:) name:LMStatusEnteredScreens object:window];
}

// Whether the outcome of this chat, were it the one open here, is in front of the person.
- (BOOL)isBeingRead:(NSDictionary *)t {
    if (![window isVisible] || [window isMiniaturized] || lmOffScreens(window)) return NO;
    if (assistantKeyboardTold) return [window isKeyWindow] && assistantKeyboardWindow == [window windowNumber];
    // Never told: only what had arrived when they last acted here. Key in AppKit proves nothing.
    return [actedOn containsObject:assistantReceipt(t)];
}

// A press, a finger or a key from the person, delivered to this window.
- (void)personActed {
    if (assistantKeyboardTold) return;
    NSMutableSet *arrived = [NSMutableSet set];
    for (NSDictionary *t in dictArr([AssistantBrokerClient shared]->state, @"threads"))
        if ([dictStr(t, @"unread") length]) [arrived addObject:assistantReceipt(t)];
    [actedOn release];
    actedOn = [arrived copy];
    [self readerMoved:nil];
}

// The open chat counts as seen only while it is in front of the person.
- (void)readCurrentChat:(NSDictionary *)state {
    NSDictionary *cur = [self currentThread];
    NSString *unread = dictStr(cur, @"unread");
    NSString *receipt = !dictBool(state, @"hide_conversations") && [unread length] && [self isBeingRead:cur]
        ? assistantReceipt(cur) : nil;
    // A failed save can broadcast the same unread message again.
    if (receipt != readReceipt && ![receipt isEqual:readReceipt]) {
        [readReceipt release]; readReceipt = [receipt copy];
        if (receipt) [self sendThreadOp:@"mark_read" value:unread forKey:@"message_id"];
    }
}

- (void)readerMoved:(NSNotification *)note {
    if ([[note name] isEqual:@"LumenKeyboardFocus"]) {
        assistantKeyboardTold = YES;
        assistantKeyboardWindow = [[note object] integerValue];
    } else if ([[note name] isEqual:LMStatusLeftScreens] || [[note name] isEqual:LMStatusEnteredScreens])
        lmNoteScreens(note);
    NSDictionary *state = [AssistantBrokerClient shared]->state;
    if (state && !awaitingState) [self readCurrentChat:state];
}

- (LMRowStatus *)tabStatusForID:(NSInteger)key {
    NSDictionary *t = [self tabForNumber:key];
    if (!t) return nil;
    NSTimeInterval active = assistantTime(t, @"activity_at") ?: assistantTime(t, @"updated_at");
    NSDictionary *approval = dictSub(t, @"pending_approval"), *request = approval ?: dictSub(t, @"pending_question");
    if (request)  // as old as the request, not as anything that has happened to the chat since
        return [LMRowStatus statusWithState:LMRowNeedsYou since:assistantTime(request, @"asked_at") ?: active
            words:approval ? @"Needs approval" : @"Needs answer" detail:nil];
    if (dictBool(t, @"running"))
        return [LMRowStatus statusWithState:LMRowWorking since:assistantTime(t, @"turn_started") words:@"Working"
            detail:assistantActivity(t)];
    NSString *unread = dictStr(t, @"unread");
    BOOL seen = [dictStr(t, @"id") isEqual:selectedThreadID] && [self isBeingRead:t];
    if ([unread length] && !seen) {
        NSDictionary *last = [dictArr(t, @"messages") lastObject];
        LMRowState state = LMRowFinished;
        NSString *words = @"Finished";
        if ([unread isEqual:@"ci"]) {
            NSString *outcome = dictStr(t, @"ci_outcome");  // empty: the runs were never read
            if ([outcome isEqual:@"passed"]) words = @"CI passed";
            else if ([outcome isEqual:@"failed"]) { state = LMRowFailed; words = @"CI failed"; }
            else {
                state = LMRowStopped;
                words = [outcome isEqual:@"unfinished"] ? @"CI did not finish" : @"CI watch ended";
            }
        } else if ([unread isEqual:@"schedule"]) {
            if (dictBool(dictSub(t, @"schedule"), @"paused")) { state = LMRowStopped; words = @"Prompts paused"; }
            else words = @"Draft ready";
        } else if (dictBool(last, @"stopped")) {
            state = LMRowStopped; words = @"Stopped";
        } else if ([dictStr(last, @"error") length]) {
            state = LMRowFailed; words = @"Failed";
        }
        return [LMRowStatus statusWithState:state since:active words:words detail:nil];
    }
    return [LMRowStatus statusWithState:LMRowQuiet since:active
        words:dictStr([self providerForID:dictStr(t, @"provider")], @"name") detail:nil];
}

// Search Tabs also finds a chat by its agent's name. The kit adds the words the row shows.
- (NSString *)tabDetailForID:(NSInteger)key {
    NSDictionary *t = [self tabForNumber:key];
    if (!t) return @"";
    if (dictBool(t, @"archived")) return @"Archived · Restore thread";
    return dictStr([self providerForID:dictStr(t, @"provider")], @"name");
}
