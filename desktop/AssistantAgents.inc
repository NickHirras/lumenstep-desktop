// SPDX-License-Identifier: GPL-2.0-or-later
// Reviewed fan-out and synthesis share the console's catalog, validation and approval tokens.
- (NSString *)usageSummary:(NSDictionary *)message {
    NSDictionary *usage = dictSub(message, @"usage");
    NSMutableArray *parts = [NSMutableArray array];
    if ([usage objectForKey:@"input_tokens"]) [parts addObject:[NSString stringWithFormat:@"%@ in", dictStr(usage, @"input_tokens")]];
    if ([usage objectForKey:@"output_tokens"]) [parts addObject:[NSString stringWithFormat:@"%@ out", dictStr(usage, @"output_tokens")]];
    if ([usage objectForKey:@"cost_usd"]) [parts addObject:[NSString stringWithFormat:@"US$%.4f", [[usage objectForKey:@"cost_usd"] doubleValue]]];
    return [parts componentsJoinedByString:@" · "];
}

- (void)showAgents:(id)sender {
    if ([LMReview activeIn:window] || ![privacyLabel isHidden]) return;
    LMFormSheet *sheet = [LMFormSheet presentFormIn:window header:[self headerInset] title:@"Agents"
        explanation:@"Choose a conversation to review its reply, answer a question or stop that agent. Usage appears when reported."
        confirm:@"Open Thread" target:self action:@selector(agentSelected:)];
    agentSheet = sheet;
    LMChoice *choice = [[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
    [sheet addControl:@"agent" label:@"Thread" control:choice help:nil];
    [sheet setConstructive:YES];
    [self refreshAgents:sheet];
}

- (void)refreshAgents:(LMFormSheet *)sheet {
    LMChoice *choice = (LMChoice *)[sheet controlForKey:@"agent"];
    NSString *selected = [[[[choice selectedItem] representedObject] retain] autorelease];
    NSMutableArray *rows = [NSMutableArray array];
    NSMutableArray *lines = [NSMutableArray array];
    for (NSInteger priority = 0; priority < 4; priority++) {
        for (NSDictionary *t in dictArr([AssistantBrokerClient shared]->state, @"threads")) {
            if (dictBool(t, @"archived")) continue;
            NSDictionary *last = [dictArr(t, @"messages") lastObject];
            BOOL pending = dictSub(t, @"pending_approval") || dictSub(t, @"pending_question");
            NSInteger rank = pending ? 0 : dictBool(t, @"running") ? 1 : [dictStr(last, @"error") length] ? 2 : 3;
            if (rank != priority) continue;
            NSString *status = pending ? @"Needs you" : rank == 1 ? @"Running" : rank == 2 ? @"Failed" :
                dictBool(last, @"stopped") ? @"Stopped" : !last ? @"New" : @"Completed";
            NSString *label = [NSString stringWithFormat:@"%@ · %@",status,dictStr(t, @"title")];
            [rows addObject:[NSArray arrayWithObjects:label,dictStr(t, @"id"),nil]];
            NSDictionary *source = [dictStr(last, @"provider") length] ? last : t;
            NSString *pid = dictStr(source, @"provider");
            NSString *agent = dictStr([self providerForID:pid], @"name");
            NSMutableArray *details = [NSMutableArray arrayWithObject:[agent length] ? agent : pid];
            if ([dictStr(source, @"model_label") length]) [details addObject:dictStr(source, @"model_label")];
            NSString *usage = [self usageSummary:last];
            if ([usage length]) [details addObject:usage];
            [lines addObject:[NSString stringWithFormat:@"%@\n%@", label, [details componentsJoinedByString:@" · "]]];
        }
    }
    NSString *document = [lines componentsJoinedByString:@"\n\n"];
    if ([[sheet document] isEqual:document]) return;
    [choice removeAllItems];
    for (NSArray *row in rows) {
        [choice addItemWithTitle:[NSString stringWithFormat:@"%ld. %@", (long)[choice numberOfItems]+1, [row firstObject]]];
        [[choice lastItem] setRepresentedObject:[row lastObject]];
        if ([selected isEqual:[row lastObject]]) [choice selectItemAtIndex:[choice numberOfItems]-1];
    }
    [sheet setDocument:document];
}

- (void)agentSelected:(LMFormSheet *)sheet {
    agentSheet = nil;
    if (![sheet confirmed] || ![privacyLabel isHidden]) return;
    NSString *tid = [[(LMChoice *)[sheet controlForKey:@"agent"] selectedItem] representedObject];
    for (NSDictionary *t in [tabsByNumber allValues])
        if ([dictStr(t, @"id") isEqual:tid] && !dictBool(t, @"archived")) {
            [self selectTabID:dictInt(t, @"numeric_id")]; break;
        }
}

- (void)requestTeam:(NSArray *)args {
    static NSInteger serial;
    teamRequest = ++serial;
    NSArray *next = [args copy];
    [teamArgs release]; teamArgs = next;
    [teamThreadID release]; teamThreadID = [dictStr([self currentThread], @"id") copy];
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:@"team", @"op",
        teamThreadID, @"thread_id", teamArgs, @"args", [NSNumber numberWithInteger:teamRequest], @"request", nil]];
}

- (void)compareModels:(id)sender {
    [self requestTeam:[NSArray arrayWithObjects:@"compare", @"choices", nil]];
}
- (void)askTeam:(id)sender {
    if (![LMReview activeIn:window] && [privacyLabel isHidden]) [self requestTeam:[NSArray arrayWithObjects:@"team", @"choices", nil]];
}
- (void)combineTeam:(id)sender {
    NSMutableArray *args = [NSMutableArray arrayWithObjects:@"team", @"synthesis-review", nil];
    for (NSArray *pair in dictArr([self currentThread], @"team_refs")) [args addObjectsFromArray:pair];
    [self requestTeam:args];
}

- (NSString *)modelDescription:(NSDictionary *)option {
    return [NSString stringWithFormat:@"%@ · %@ · %@ · %@", dictStr(option, @"name"), dictStr(option, @"label"),
        [dictStr(option, @"effort") length] ? dictStr(option, @"effort") : @"Default", dictStr(option, @"location")];
}

#include "AssistantCoding.inc"

- (void)teamOptionsSelected:(LMFormSheet *)sheet {
    if (![sheet confirmed] || ![privacyLabel isHidden] || ![teamThreadID isEqual:dictStr([self currentThread], @"id")]) return;
    NSMutableArray *args = [NSMutableArray arrayWithObjects:[teamArgs firstObject], @"review", dictStr(teamCatalog, @"revision"),
        [[sheet stringForKey:@"question"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]], nil];
    for (int i = 0; i < 3; i++) {
        NSInteger index = [(LMChoice *)[sheet controlForKey:[NSString stringWithFormat:@"member%d",i]] indexOfSelectedItem];
        if (i == 2) index--;
        if (index >= 0) [args addObject:[NSString stringWithFormat:@"%ld",(long)index]];
    }
    [self requestTeam:args];
}

- (void)teamSendConfirmed:(LMReview *)sheet {
    if (![sheet confirmed] || ![privacyLabel isHidden] || ![teamThreadID isEqual:dictStr([self currentThread], @"id")]) return;
    if ([[teamArgs firstObject] isEqual:@"coding"]) {
        [self setNotice:@"Creating worktrees and starting agents…"]; [self layoutInterface];
    }
    [self requestTeam:teamArgs];
}

- (void)teamReply:(NSDictionary *)reply {
    if (!teamRequest || dictInt(reply, @"request") != teamRequest) return;
    teamRequest = 0;
    if (![teamThreadID isEqual:dictStr([self currentThread], @"id")] || ![privacyLabel isHidden] || [LMReview activeIn:window]) return;
    NSString *action = [teamArgs objectAtIndex:1];
    BOOL team = [[teamArgs firstObject] isEqual:@"team"];
    if ([dictStr(reply, @"error") length]) {
        if ([dictArr(reply, @"paths") count]) {
            LMReview *sheet = [LMReview presentIn:window header:[self headerInset] title:@"Team setup interrupted"
                explanation:dictStr(reply, @"error") confirm:nil target:nil action:NULL];
            [sheet setDocument:[dictArr(reply, @"paths") componentsJoinedByString:@"\n"]];
            [self setNotice:nil];
        } else [self setNotice:dictStr(reply, @"error")];
        [self layoutInterface]; return;
    }
    if ([[teamArgs firstObject] isEqual:@"coding"]) {
        if ([action isEqual:@"choices"]) { [self codingOptions:reply]; return; }
        if ([action isEqual:@"review"]) { [self codingReview:reply]; return; }
        [self setNotice:nil]; [self layoutInterface];
    }
    if ([action isEqual:@"choices"]) {
        [teamCatalog release]; teamCatalog = [reply retain];
        LMFormSheet *sheet = [LMFormSheet presentFormIn:window header:[self headerInset]
            title:team ? @"Ask a Team" : @"Compare Models"
            explanation:@"Choose two or three different models. Only the question goes to new Safe Mode chats. Review the exact prompts before sending."
            confirm:@"Review" target:self action:@selector(teamOptionsSelected:)];
        [sheet addField:@"question" label:@"Question" required:YES value:[composerText string] help:nil remedy:@"Enter a question."];
        for (int i = 0; i < 3; i++) {
            LMChoice *choice = [[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
            if (i == 2) [choice addItemWithTitle:@"None"];
            for (NSDictionary *option in dictArr(reply, @"options")) [choice addItemWithTitle:[self modelDescription:option]];
            [choice selectItemAtIndex:i == 1 ? 1 : 0];
            [sheet addControl:[NSString stringWithFormat:@"member%d",i] label:team ? [dictArr(reply, @"roles") objectAtIndex:i] :
                [NSString stringWithFormat:@"Model %d",i+1] control:choice help:nil];
        }
        [sheet focusFieldForKey:@"question" selectingRange:NSMakeRange(0, [[sheet stringForKey:@"question"] length])];
    } else if ([action isEqual:@"review"] || [action isEqual:@"synthesis-review"]) {
        BOOL merge = [action isEqual:@"synthesis-review"];
        NSDictionary *catalog = merge ? reply : teamCatalog;
        NSMutableArray *parts = [NSMutableArray array];
        if (merge) {
            [parts addObject:[self modelDescription:dictSub(reply, @"destination")]];
            [parts addObject:dictStr(reply, @"prompt")];
        } else {
            for (NSUInteger i = 4; i < [teamArgs count]; i++) {
                NSDictionary *option = [dictArr(catalog, @"options") objectAtIndex:[[teamArgs objectAtIndex:i] integerValue]];
                [parts addObject:[self modelDescription:option]];
                [parts addObject:team ? [dictArr(reply, @"prompts") objectAtIndex:i-4] : [teamArgs objectAtIndex:3]];
            }
        }
        NSMutableArray *send = [NSMutableArray arrayWithArray:teamArgs];
        [send replaceObjectAtIndex:1 withObject:merge ? @"synthesize" : @"send"];
        if (merge) [send insertObject:dictStr(reply, @"token") atIndex:2];
        else [send replaceObjectAtIndex:2 withObject:dictStr(reply, @"token")];
        [teamArgs release]; teamArgs = [send copy];
        NSString *external = [dictArr(catalog, @"external") componentsJoinedByString:@", "];
        NSString *details = [NSString stringWithFormat:@"Each request may use quota. New chats start in separate scratch folders. Desktop tools %@. External tools %@.",
            dictBool(catalog, @"mcp") ? @"on for supported agents" : @"off", [external length] ? external : @"off"];
        LMReview *sheet = [LMReview presentIn:window header:[self headerInset] title:merge ? @"Combine Team Replies?" : @"Send these prompts?"
            explanation:details confirm:@"Send" target:self action:@selector(teamSendConfirmed:)];
        [sheet setDocument:[parts componentsJoinedByString:@"\n\n"]];
        [sheet setConstructive:YES];
    } else {
        NSString *tid = [[dictArr(reply, @"refs") firstObject] firstObject];
        if ([tid length]) {
            [restoringThreadID release]; restoringThreadID = [tid copy];
            [self applyBrokerState:[AssistantBrokerClient shared]->state];
        }
    }
}
