// SPDX-License-Identifier: GPL-2.0-or-later
// What a chat's row in the list says without the chat being opened. Only generic words belong
// here: a tool's name can be a whole command or a path, and commands can hold secrets.

// The theme says which window has the keyboard, and 0 when another app does. AppKit does not know.
static BOOL assistantKeyboardAway;

- (void)followReader {
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(readerMoved:) name:@"LumenKeyboardFocus" object:nil];
    [center addObserver:self selector:@selector(readerMoved:) name:NSWindowDidBecomeKeyNotification object:window];
    [center addObserver:self selector:@selector(readerMoved:) name:NSWindowDidDeminiaturizeNotification object:window];
}

- (BOOL)isBeingRead {
    return !assistantKeyboardAway && [window isKeyWindow] && ![window isMiniaturized];
}

// The open chat counts as seen only while its window is the one being used.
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
    if ([[note name] isEqual:@"LumenKeyboardFocus"]) assistantKeyboardAway = ![[note object] integerValue];
    NSDictionary *state = [AssistantBrokerClient shared]->state;
    if (state && !awaitingState) [self readCurrentChat:state];
}

// The words the broker itself writes while a turn runs. Anything else may quote a tool.
- (NSString *)activityWords:(NSDictionary *)t {
    NSString *status = dictStr(t, @"status");
    for (NSString *generic in [NSArray arrayWithObjects:@"Starting…", @"Responding…", @"Working…", @"Resuming…",
            @"Reading text in the image on this device…", @"Question skipped", @"Permission denied", nil])
        if ([status isEqual:generic]) return status;
    if ([status hasPrefix:@"Summarizing section "]) return status;
    for (NSDictionary *tool in dictArr([dictArr(t, @"messages") lastObject], @"tools"))
        if ([dictStr(tool, @"state") isEqual:@"running"]) return @"Using a tool…";
    return @"Working…";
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
        NSString *doing = [self activityWords:t];
        return [LMRowStatus statusWithState:LMRowWorking
            since:[start isKindOfClass:[NSNumber class]] ? [start doubleValue] : 0 words:@"Working"
            detail:[doing isEqual:@"Working…"] ? nil : [doing stringByReplacingOccurrencesOfString:@"…" withString:@""]];
    }
    NSString *unread = dictStr(t, @"unread");
    BOOL seen = [dictStr(t, @"id") isEqual:selectedThreadID] && [self isBeingRead];
    if ([unread length] && !seen) {
        NSDictionary *last = [dictArr(t, @"messages") lastObject];
        LMRowState state = LMRowFinished;
        NSString *words = @"Finished";
        if ([unread isEqual:@"ci"]) {
            NSString *checks = dictStr(t, @"ci_status");
            if ([checks rangeOfString:@"failure"].length) { state = LMRowFailed; words = @"CI failed"; }
            else if ([checks rangeOfString:@"success"].length) words = @"CI passed";
            else { state = LMRowStopped; words = @"CI watch ended"; }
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

// Search Tabs also finds a chat by these words.
- (NSString *)tabDetailForID:(NSInteger)key {
    NSDictionary *t = [self tabForNumber:key];
    if (!t) return @"";
    if (dictBool(t, @"archived")) return @"Archived · Restore thread";
    if (dictSub(t, @"pending_approval")) return @"Needs approval";
    if (dictSub(t, @"pending_question")) return @"Needs answer";
    if (dictBool(t, @"running")) return [self activityWords:t];
    return dictStr([self providerForID:dictStr(t, @"provider")], @"name");
}
