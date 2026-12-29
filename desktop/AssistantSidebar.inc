// SPDX-License-Identifier: GPL-2.0-or-later
// What a chat's row in the list says without the chat being opened. Every word here is the
// window's own or the person's: never the chat's status or a tool's label, which an agent writes
// and which can be a whole command or a path, secrets and all.

// The window that has the keyboard as the theme says it, 0 when another app has it, -1 until
// told. AppKit does not know, and goes on calling the last window key.
static NSInteger assistantKeyboardWindow = -1;

// A whole number from the broker, or 0 for anything else.
static long assistantWhole(NSDictionary *d, NSString *key) {
    id value = [d objectForKey:key];
    if (![value isKindOfClass:[NSNumber class]]) return 0;
    double number = [value doubleValue];
    return number >= 1 && number <= 1000000 && number == (long)number ? (long)number : 0;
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
}

- (BOOL)isBeingRead {
    return [window isKeyWindow] && (assistantKeyboardWindow < 0 || assistantKeyboardWindow == [window windowNumber]) &&
        [window isVisible] && ![window isMiniaturized];
}

// The open chat counts as seen only while its window is on screen and has the keyboard.
- (void)readCurrentChat:(NSDictionary *)state {
    NSDictionary *cur = [self currentThread];
    NSString *unread = dictStr(cur, @"unread");
    NSString *receipt = !dictBool(state, @"hide_conversations") && [self isBeingRead] && [unread length]
        ? [NSString stringWithFormat:@"%@/%@", dictStr(cur, @"id"), unread] : nil;
    // A failed save can broadcast the same unread message again.
    if (receipt != readReceipt && ![receipt isEqual:readReceipt]) {
        [readReceipt release]; readReceipt = [receipt copy];
        if (receipt) [self sendThreadOp:@"mark_read" value:unread forKey:@"message_id"];
    }
}

- (void)readerMoved:(NSNotification *)note {
    if ([[note name] isEqual:@"LumenKeyboardFocus"]) assistantKeyboardWindow = [[note object] integerValue];
    NSDictionary *state = [AssistantBrokerClient shared]->state;
    if (state && !awaitingState) [self readCurrentChat:state];
}

- (LMRowStatus *)tabStatusForID:(NSInteger)key {
    NSDictionary *t = [self tabForNumber:key];
    if (!t) return nil;
    id stamp = [t objectForKey:@"activity_at"];
    if (![stamp isKindOfClass:[NSNumber class]]) stamp = [t objectForKey:@"updated_at"];
    NSTimeInterval active = [stamp isKindOfClass:[NSNumber class]] ? [stamp doubleValue] : 0;
    if (dictSub(t, @"pending_approval") || dictSub(t, @"pending_question"))
        return [LMRowStatus statusWithState:LMRowNeedsYou since:active
            words:dictSub(t, @"pending_approval") ? @"Needs approval" : @"Needs answer" detail:nil];
    if (dictBool(t, @"running")) {
        id start = [t objectForKey:@"turn_started"];
        return [LMRowStatus statusWithState:LMRowWorking
            since:[start isKindOfClass:[NSNumber class]] ? [start doubleValue] : 0 words:@"Working"
            detail:assistantActivity(t)];
    }
    NSString *unread = dictStr(t, @"unread");
    BOOL seen = [dictStr(t, @"id") isEqual:selectedThreadID] && [self isBeingRead];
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
