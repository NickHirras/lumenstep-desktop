// SPDX-License-Identifier: GPL-2.0-or-later
// What is left of each agent's limits, in Assistant: the Usage sheet, the chip in the header when the chosen agent or
// model runs low, and word to the broker whether anybody looks. The words and cards are in AssistantUsageCards.inc,
// which System Settings draws too. LumenAssistant.m includes this inside AssistantWindowController.

- (NSDictionary *)usage { return dictSub([AssistantBrokerClient shared]->state, @"usage"); }

- (void)sendUsage:(NSString *)op with:(id)value forKey:(NSString *)key {
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:op, @"op", value, key, nil]];
}

- (AssistantUsageSheet *)presentUsage {
    if ([LMReview activeIn:window] || awaitingState || dictBool([AssistantBrokerClient shared]->state, @"hide_conversations")) return nil;
    AssistantUsageSheet *sheet = [AssistantUsageSheet presentIn:window header:[self headerInset] title:@"Usage" explanation:@""
        confirm:nil target:self action:@selector(usageSheetFinished:)];
    if (!sheet) return nil;
    [sheet show:[self usage] agent:dictStr([self currentThread], @"provider")];
    [usageClock setAgents:usageAgents([self usage])];
    return sheet;
}

// Opening the sheet reads only what is older than a minute. Check Again reads everything now.
- (void)showUsage:(id)sender {
    if ([self presentUsage]) [self sendUsage:@"check_usage" with:[NSNumber numberWithBool:YES] forKey:@"opened"];
}

- (void)checkUsageAgain:(AssistantUsageSheet *)sheet {
    if (!dictBool([self usage], @"checking")) [self sendUsage:@"check_usage" with:nil forKey:nil];
}

// The sheet is over, or makes room for a question about an early reset and comes back after it.
- (void)usageSheetFinished:(AssistantUsageSheet *)sheet {
    [usageClock setAgents:nil];
    if ([sheet choseAlternative]) { [self sendUsage:@"open_settings" with:@"usage" forKey:@"tab"]; return; }
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSDictionary *agent = usageAt(usageAgentNamed([self usage], sheet->early), now);
    if (!usageOffersReset(agent)) return;
    LMReview *review = [LMReview presentIn:window header:[self headerInset] title:usageResetTitle(agent)
        explanation:usageResetReason(agent, now) confirm:@"Use Reset" target:self action:@selector(earlyResetAnswered:)];
    [review setConstructive:YES];
    [review setTextScale:assistantReadingScale() touch:NO rightToLeft:LMViewIsRTL(root)];
    [usageResetAgent release];
    usageResetAgent = review ? [sheet->early copy] : nil;
}

- (void)earlyResetAnswered:(LMReview *)review {
    if ([review confirmed] && [usageResetAgent length]) [self sendUsage:@"use_early_reset" with:usageResetAgent forKey:@"agent"];
    [usageResetAgent release]; usageResetAgent = nil;
    if ([review window] && [window isVisible]) [self presentUsage];   // to say what became of it
}

// Ages and passed resets in an open sheet, at most once a minute and only while somebody can see them.
- (void)usageAged {
    LMReview *sheet = [LMReview activeIn:window];
    BOOL open = [sheet isKindOfClass:[AssistantUsageSheet class]];
    if (open) [(AssistantUsageSheet *)sheet show:[self usage] agent:nil];
    [usageClock setAgents:open ? usageAgents([self usage]) : nil];
}
- (void)usageSeen { [(AssistantAppDelegate *)[NSApp delegate] watchUsage]; }

// The chip speaks for the agent and model chosen in this chat, and only when there is something to say.
- (void)updateUsage:(NSDictionary *)thread palette:(LMPalette)p {
    NSDictionary *alert = dictSub(thread, @"usage_alert");
    NSString *label = dictBool([AssistantBrokerClient shared]->state, @"hide_conversations") ? nil : usageAlertLabel(alert);
    [usageBtn setHidden:!label];
    if (label) {
        BOOL extra = [dictStr(alert, @"state") isEqual:@"over"], out = [dictStr(alert, @"state") isEqual:@"out"];
        NSDictionary *agent = [self providerForID:dictStr(thread, @"provider")];
        [usageBtn setIcon:extra ? LMIconPlus : LMIconWarning];
        [usageBtn setDestructive:out];
        [usageBtn setCautious:!out];
        [usageBtn configure:usageAlertWords(alert, dictStr(agent, @"name"), [[NSDate date] timeIntervalSince1970])
                      label:label selected:NO palette:p];
    }
    [usageClock follow:window];
    [self usageSeen];      // a broker that started again has heard nothing yet
    [self usageAged];
}

// A turn that ran into a limit says which and until when, in our words. nil when that is not known.
- (NSString *)usageErrorOf:(NSDictionary *)m agent:(NSString *)name {
    NSDictionary *hit = [dictStr(m, @"error_kind") isEqual:@"limit"] ? dictSub(m, @"error_limit") : nil;
    // Of the agent that hit it, which may not be the one the chat has now. An unknown one is left as it was given.
    for (NSDictionary *one in dictArr([AssistantBrokerClient shared]->state, @"providers"))
        if ([dictStr(one, @"id") isEqual:dictStr(hit, @"agent")] && [dictStr(one, @"name") length]) name = dictStr(one, @"name");
    return hit ? usageFailure(hit, name, [[NSDate date] timeIntervalSince1970]) : nil;
}
