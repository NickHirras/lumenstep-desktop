// SPDX-License-Identifier: GPL-2.0-or-later
// What is left of each agent's limits, in Assistant: the Usage sheet, the chip in the header when the chosen agent or
// model runs low, and word to the broker whether anybody looks. The words and cards are in AssistantUsageCards.inc,
// which System Settings draws too. LumenAssistant.m includes this inside AssistantWindowController.

- (NSDictionary *)usage { return [AssistantBrokerClient shared]->usage; }

- (void)sendUsage:(NSString *)op with:(id)value forKey:(NSString *)key {
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:op, @"op", value, key, nil]];
}

- (AssistantUsageSheet *)presentUsage {
    if ([LMReview activeIn:window] || awaitingState || dictBool([AssistantBrokerClient shared]->state, @"hide_conversations")) return nil;
    AssistantUsageSheet *sheet = [AssistantUsageSheet presentIn:window header:[self headerInset] title:@"Usage" explanation:@""
        confirm:nil target:self action:@selector(usageSheetFinished:)];
    if (!sheet) return nil;
    [sheet show:[self usage] agent:dictStr([self currentThread], @"provider")];
    [self planUsage];
    return sheet;
}

// Opening the sheet reads only what is older than a minute. Check Again reads everything now.
- (void)showUsage:(id)sender {
    if ([self presentUsage]) [self sendUsage:@"check_usage" with:[NSNumber numberWithBool:YES] forKey:@"opened"];
}

- (void)checkUsageAgain:(AssistantUsageSheet *)sheet {
    if (!usageNumber([self usage], @"checking")) [self sendUsage:@"check_usage" with:nil forKey:nil];
}

// The sheet is over, or makes room for a question about an early reset and comes back after it.
- (void)usageSheetFinished:(AssistantUsageSheet *)sheet {
    [self planUsage];
    if ([sheet choseAlternative]) { [self sendUsage:@"open_settings" with:@"usage" forKey:@"tab"]; return; }
    if (!sheet->early) return;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSDictionary *agent = usageAt(usageAgentNamed([self usage], sheet->early), now);
    if (!usageOffersReset(agent)) { [[self presentUsage] tell:UsageOfferChanged]; return; }
    LMReview *review = [LMReview presentIn:window header:[self headerInset] title:usageResetTitle(agent)
        explanation:usageResetReason(agent, now) confirm:@"Use Reset" target:self action:@selector(earlyResetAnswered:)];
    [review setConstructive:YES];
    [review setTextScale:assistantReadingScale() touch:NO rightToLeft:LMViewIsRTL(root)];
    [usageOffer release];
    usageOffer = review ? [agent retain] : nil;
}

// Only what the question said is used. When the offer changed under it, nothing is sent and the sheet says so.
- (void)earlyResetAnswered:(LMReview *)review {
    NSDictionary *offer = [usageOffer autorelease];
    usageOffer = nil;
    NSString *aid = dictStr(offer, @"id");
    BOOL stands = usageSameOffer(offer, usageAgentNamed([self usage], aid), [[NSDate date] timeIntervalSince1970]);
    if ([review confirmed] && stands) [self sendUsage:@"use_early_reset" with:aid forKey:@"agent"];
    // Back to the figures, to say what became of it. With Reduce Motion the question has left the window already.
    if ([review closedWithWindow] || ![window isVisible]) return;
    AssistantUsageSheet *sheet = [self presentUsage];
    if ([review confirmed] && !stands) [sheet tell:UsageOfferChanged];
}

- (AssistantUsageSheet *)usageSheet {
    LMReview *sheet = [LMReview activeIn:window];
    return [sheet isKindOfClass:[AssistantUsageSheet class]] ? (AssistantUsageSheet *)sheet : nil;
}
// The chip and the agent menu wait for the next reset. Ages are only in the sheet.
- (void)planUsage {
    NSDictionary *alert = [usageBtn isHidden] ? nil : usageCleanAlert([[self currentThread] objectForKey:@"usage_alert"]);
    [usageClock setAgents:usageAgents([self usage]) ages:[self usageSheet] != nil until:usageNumber(alert, @"back")];
}
// A limit reset, or an age in the sheet reads differently. Only while somebody can see it.
- (void)usageAged {
    NSString *chip = [[usageChip retain] autorelease];
    [self noteProviders];
    [self showUsageChip:LMPaletteCurrent()];
    if (chip != usageChip && ![chip isEqual:usageChip]) [self layoutInterface];
    [[self usageSheet] show:[self usage] agent:nil];
    [self planUsage];
}
- (void)usageSeen { [(AssistantAppDelegate *)[NSApp delegate] watchUsage]; }

// The chip speaks for the agent and model chosen in this chat, and only when there is something to say.
- (void)showUsageChip:(LMPalette)p {
    NSDictionary *thread = [self currentThread];
    NSString *provider = dictStr(thread, @"provider");
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSDictionary *alert = usageAlertAt(usageCleanAlert([thread objectForKey:@"usage_alert"]), usageAgentNamed([self usage], provider), now);
    NSString *label = dictBool([AssistantBrokerClient shared]->state, @"hide_conversations") ? nil : usageAlertLabel(alert);
    [usageChip release]; usageChip = [label copy];
    [usageBtn setHidden:!label];
    if (!label) return;
    [usageBtn setIcon:usageAlertIcon(alert)];
    [usageBtn setStatus:[usageText(alert, @"state") isEqual:@"out"] ? LMBarStatusCritical : LMBarStatusCaution];
    [usageBtn configure:usageAlertWords(alert, dictStr([self providerForID:provider], @"name"), now) label:label selected:NO palette:p];
}
- (void)updateUsage:(LMPalette)p {
    [self showUsageChip:p];
    [usageClock follow:window];
    [self usageSeen];      // a broker that started again has heard nothing yet
    [[self usageSheet] show:[self usage] agent:nil];
    [self planUsage];
}

// A turn that ran into a limit says which and until when, in our words. nil when that is not known.
- (NSString *)usageErrorOf:(NSDictionary *)m agent:(NSString *)name {
    NSDictionary *hit = [dictStr(m, @"error_kind") isEqual:@"limit"] ? usageCleanError([m objectForKey:@"error_limit"]) : nil;
    // Of the agent that hit it, which may not be the one the chat has now. An unknown one is left as it was given.
    for (NSDictionary *one in dictArr([AssistantBrokerClient shared]->state, @"providers"))
        if ([dictStr(one, @"id") isEqual:dictStr(hit, @"agent")] && [dictStr(one, @"name") length]) name = dictStr(one, @"name");
    return hit ? usageFailure(hit, name, [[NSDate date] timeIntervalSince1970]) : nil;
}
