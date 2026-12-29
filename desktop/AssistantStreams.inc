// SPDX-License-Identifier: GPL-2.0-or-later
// Organization changes presentation only. A project always follows the granted checkout.
- (NSDictionary *)tabForNumber:(NSInteger)key {
    return [tabsByNumber objectForKey:[NSNumber numberWithInteger:key]];
}

- (BOOL)hasProjectFolder:(NSDictionary *)t {
    for (NSString *path in dictArr(t, @"attached_folders"))
        if (![path isEqual:NSHomeDirectory()]) return YES;
    return NO;
}

- (NSString *)projectForTab:(NSDictionary *)t {
    NSArray *paths = dictArr(t, @"attached_folders");
    if (![paths count]) return nil;
    NSString *projectRoot = dictStr(t, @"project_root");
    if ([projectRoot length]) return projectRoot;
    return [paths containsObject:dictStr(t, @"cwd")] ? dictStr(t, @"cwd") : [paths firstObject];
}

- (LMTabActivity)tabActivityForID:(NSInteger)key {
    NSDictionary *t = [self tabForNumber:key];
    if (dictSub(t, @"pending_approval") || dictSub(t, @"pending_question")) return LMTabNeedsAttention;
    return dictBool(t, @"running") ? LMTabWorking : LMTabIdle;
}

- (NSString *)tabGroupIDForID:(NSInteger)key {
    NSDictionary *t = [self tabForNumber:key];
    if (!t || dictBool(t, @"archived")) return nil;
    if ([dictStr(t, @"group_id") length]) return dictStr(t, @"group_id");
    if ([[NSUserDefaults standardUserDefaults] boolForKey:@"AssistantHideProjects"]) return nil;
    NSString *path = [self projectForTab:t];
    if ([path length]) for (NSDictionary *other in [tabsByNumber allValues])
        if (other != t && !dictBool(other, @"archived") && ![dictStr(other, @"group_id") length]
                && [[self projectForTab:other] isEqual:path]) return [@"project:" stringByAppendingString:path];
    return nil;
}

- (NSString *)tabGroupTitleForID:(NSInteger)key {
    NSDictionary *t = [self tabForNumber:key];
    NSString *group = dictStr(t, @"group_id");
    if ([group length]) {
        if ([dictStr(t, @"group_title") length]) return dictStr(t, @"group_title");
        if ([dictStr(t, @"auto_group_title") length]) return dictStr(t, @"auto_group_title");
        for (NSDictionary *member in [dictArr([AssistantBrokerClient shared]->state, @"threads") reverseObjectEnumerator])
            if ([dictStr(member, @"group_id") isEqual:group] && !dictBool(member, @"archived"))
                return dictStr(member, @"title");
        return dictStr(t, @"title");
    }
    NSString *project = [self projectForTab:t];
    return [project length] ? [@"Project · " stringByAppendingString:[project lastPathComponent]] : nil;
}

- (void)tabSidebar:(LMTabSidebar *)sb searchChanged:(NSString *)queryText {
    static NSInteger serial;
    [archiveHits release]; archiveHits = nil;
    [archiveQuery release]; archiveQuery = [queryText copy];
    archiveSearchRequest = 0;
    if (![queryText length] || ![privacyLabel isHidden]) return;
    archiveSearchRequest = ++serial;
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:@"search_archive", @"op",
        queryText, @"query", [NSNumber numberWithInteger:archiveSearchRequest], @"request", nil]];
}

- (NSString *)tabSearchTextForID:(NSInteger)key {
    NSDictionary *t = [self tabForNumber:key];
    if (dictBool(t, @"archived")) return [archiveHits containsObject:dictStr(t, @"id")] ? archiveQuery : @"";
    NSMutableString *text = [NSMutableString stringWithString:dictStr(t, @"group_title")];
    if (![text length]) [text appendString:dictStr(t, @"auto_group_title")];
    [text appendFormat:@"\n%@", [self projectForTab:t] ?: @""];
    for (NSDictionary *message in dictArr(t, @"messages"))
        if ([dictStr(message, @"role") isEqual:@"user"] || [dictStr(message, @"role") isEqual:@"assistant"])
            [text appendFormat:@"\n%@", dictStr(message, @"text")];
    return text;
}

- (NSArray *)orderedTabs:(NSArray *)tabs {
    NSMutableArray *order = [NSMutableArray array], *result = [NSMutableArray array];
    NSMutableDictionary *buckets = [NSMutableDictionary dictionary];
    for (int pass = 0; pass < 2; pass++) {
        for (NSDictionary *t in tabs) {
            if (dictBool(t, @"favorite") != (pass == 0)) continue;
            NSString *key = [self tabGroupIDForID:dictInt(t, @"numeric_id")] ?: dictStr(t, @"id");
            NSMutableArray *bucket = [buckets objectForKey:key];
            if (!bucket) {
                [order addObject:key];
                bucket = [NSMutableArray array];
                [buckets setObject:bucket forKey:key];
            }
            [bucket addObject:t];
        }
    }
    for (NSString *key in order) [result addObjectsFromArray:[buckets objectForKey:key]];
    return result;
}

- (void)tabSidebar:(LMTabSidebar *)sb moveID:(NSInteger)source ontoID:(NSInteger)target {
    if (source == target || ![privacyLabel isHidden] || [LMReview activeIn:window]) return;
    NSDictionary *from = [self tabForNumber:source], *to = [self tabForNumber:target];
    if (!from || !to || dictBool(from, @"archived") || dictBool(to, @"archived")) return;
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"group_with", @"op", dictStr(from, @"id"), @"thread_id", dictStr(to, @"id"), @"target", nil]];
}

- (void)tabSidebar:(LMTabSidebar *)sb ungroupID:(NSInteger)source {
    NSDictionary *t = [self tabForNumber:source];
    if (![privacyLabel isHidden] || [LMReview activeIn:window] || ![dictStr(t, @"group_id") length]) return;
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"leave_group", @"op", dictStr(t, @"id"), @"thread_id", dictStr(t, @"group_id"), @"group", nil]];
}

// Resolve the menu's identity again on activation. The selected chat may be elsewhere.
- (NSMenuItem *)tabRenameItemForID:(NSInteger)key {
    NSDictionary *t = [self tabForNumber:key];
    if (!t || dictBool(t, @"archived")) return nil;
    NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:@"Rename Chat…" action:@selector(renameChat:) keyEquivalent:@""] autorelease];
    [item setTarget:self]; [item setRepresentedObject:dictStr(t, @"id")];
    return item;
}

- (NSMenuItem *)tabRenameItemForGroup:(NSString *)group {
    if ([group hasPrefix:@"project:"]) return nil;
    NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:@"Rename Group…" action:@selector(renameGroup:) keyEquivalent:@""] autorelease];
    [item setTarget:self]; [item setRepresentedObject:group];
    return item;
}

- (void)showRename:(NSString *)identity group:(BOOL)group {
    if (![identity length] || ![privacyLabel isHidden] || [LMReview activeIn:window]) return;
    for (NSDictionary *t in dictArr([AssistantBrokerClient shared]->state, @"threads")) {
        if (dictBool(t, @"archived") || ![dictStr(t, group ? @"group_id" : @"id") isEqual:identity]) continue;
        [organizing release]; organizing = [t retain];
        NSString *name = dictStr(t, group ? @"group_title" : @"title");
        LMFormSheet *sheet = [LMFormSheet presentFormIn:window header:[self headerInset]
            title:group ? @"Rename Group" : @"Rename Chat" explanation:nil
            confirm:@"Rename" target:self action:@selector(renamed:)];
        [sheet setValidator:self];
        [sheet addField:group ? @"label" : @"title" label:group ? @"Group name" : @"Chat name"
            required:!group value:name help:group ? @"Leave blank to name this group automatically." : nil
            remedy:@"Use up to 64 characters on one line."];
        return;
    }
}

- (void)renameChat:(NSMenuItem *)sender { [self showRename:[sender representedObject] group:NO]; }
- (void)renameGroup:(NSMenuItem *)sender { [self showRename:[sender representedObject] group:YES]; }

- (BOOL)formSheet:(LMFormSheet *)sheet acceptsValue:(NSString *)value forKey:(NSString *)key {
    NSString *name = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([key isEqual:@"title"] && [name isEqual:@"New Thread"]) return NO;
    return [name lengthOfBytesUsingEncoding:NSUTF32LittleEndianStringEncoding] <= 64 * 4 &&
        [name rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location == NSNotFound;
}

- (NSString *)formSheet:(LMFormSheet *)sheet remedyForKey:(NSString *)key value:(NSString *)value {
    if ([key isEqual:@"title"] && [[value stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]] isEqual:@"New Thread"])
        return @"Choose a name other than “New Thread”.";
    return nil;
}

- (void)renamed:(LMFormSheet *)sheet {
    NSDictionary *t = [organizing autorelease]; organizing = nil;
    if (![sheet confirmed] || ![privacyLabel isHidden]) return;
    BOOL group = [sheet fieldForKey:@"label"] != nil;
    NSString *name = [[sheet stringForKey:group ? @"label" : @"title"]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([name isEqual:dictStr(t, group ? @"group_title" : @"title")]) return;
    if (group) {
        [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
            @"label_group", @"op", dictStr(t, @"id"), @"thread_id", dictStr(t, @"group_id"), @"group",
            dictStr(t, @"group_title"), @"expected_label", name, @"label", nil]];
    } else {
        [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
            @"organize", @"op", dictStr(t, @"id"), @"thread_id", dictStr(t, @"library_revision"), @"revision",
            name, @"title", [NSNumber numberWithBool:dictBool(t, @"favorite")], @"favorite",
            @"keep", @"action", dictStr(t, @"group_id"), @"group", nil]];
    }
}

- (void)organizeThread:(id)sender {
    if (![privacyLabel isHidden] || [LMReview activeIn:window]) return;
    NSDictionary *t = [self currentThread];
    [organizing release]; organizing = [t retain];
    LMFormSheet *sheet = [LMFormSheet presentFormIn:window header:[self headerInset] title:@"Organize Thread"
        explanation:@"Drag a chat onto another to group them. Groups can span projects and never change folder access."
        confirm:@"Save" target:self action:@selector(organized:)];
    [sheet addField:@"title" label:@"Thread" required:YES value:dictStr(t, @"title") help:nil remedy:@"Enter a thread title."];
    LMChoice *favorite = [[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
    [favorite addItemWithTitle:@"Normal"]; [favorite addItemWithTitle:@"Favorite"];
    [favorite selectItemAtIndex:dictBool(t, @"favorite") ? 1 : 0];
    [sheet addControl:@"favorite" label:@"Position" control:favorite help:@"Favorites appear first."];
    LMChoice *group = [[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
    NSString *current = dictStr(t, @"group_id");
    [group addItemWithTitle:[current length] ? @"Keep group" : @"No group"];
    [group addItemWithTitle:@"New group"];
    if ([current length]) {
        [group addItemWithTitle:@"Remove from group"];
        [group addItemWithTitle:@"Ungroup everyone"];
    }
    NSMutableSet *listed = [NSMutableSet set];
    for (NSDictionary *other in dictArr([AssistantBrokerClient shared]->state, @"threads")) {
        NSString *gid = dictStr(other, @"group_id");
        if (dictBool(other, @"archived") || [dictStr(other, @"id") isEqual:dictStr(t, @"id")]) continue;
        if (![gid length]) {
            [group addItemWithTitle:[NSString stringWithFormat:@"Group with %@ (%ld)", dictStr(other, @"title"), (long)[group numberOfItems]]];
            [[group lastItem] setRepresentedObject:dictStr(other, @"id")];
            continue;
        }
        if ([gid isEqual:current] || [listed containsObject:gid]) continue;
        [listed addObject:gid];
        NSString *name = [self tabGroupTitleForID:dictInt(other, @"numeric_id")];
        [group addItemWithTitle:[NSString stringWithFormat:@"Join %@ · %@ (%ld)", name, dictStr(other, @"title"), (long)[group numberOfItems]]];
        [[group lastItem] setRepresentedObject:dictStr(other, @"id")];
    }
    [sheet addControl:@"group" label:@"Group" control:group help:nil];
    [sheet addField:@"label" label:@"Group name" required:NO value:dictStr(t, @"group_title")
        help:@"Leave blank to name this group automatically." remedy:@"Use a single line."];
}

- (void)organized:(LMFormSheet *)sheet {
    NSDictionary *t = [organizing autorelease]; organizing = nil;
    if (![sheet confirmed] || ![privacyLabel isHidden] || ![dictStr(t, @"id") isEqual:dictStr([self currentThread], @"id")]) return;
    LMChoice *group = (LMChoice *)[sheet controlForKey:@"group"];
    NSInteger index = [group indexOfSelectedItem];
    NSString *target = [[group selectedItem] representedObject];
    NSString *action = [target length] ? @"group_with" : index == 1 ? @"new_group" :
        index == 2 ? @"leave_group" : index == 3 ? @"dissolve_group" :
        [dictStr(t, @"group_id") length] ? @"label_group" : @"keep";
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"organize", @"op", dictStr(t, @"id"), @"thread_id", dictStr(t, @"library_revision"), @"revision",
        [sheet stringForKey:@"title"], @"title", [NSNumber numberWithBool:
            [(LMChoice *)[sheet controlForKey:@"favorite"] indexOfSelectedItem] == 1], @"favorite",
        action, @"action", target ?: @"", @"target", dictStr(t, @"group_id"), @"group",
        [sheet stringForKey:@"label"] ?: @"", @"label", dictStr(t, @"group_title"), @"expected_label", nil]];
}

- (void)toggleProjects:(id)sender {
    NSUserDefaults *prefs = [NSUserDefaults standardUserDefaults];
    [prefs setBool:![prefs boolForKey:@"AssistantHideProjects"] forKey:@"AssistantHideProjects"];
    [self applyBrokerState:[AssistantBrokerClient shared]->state];
}

- (void)showHistoryReview:(id)sender { [self showChangesReviewScope:@"Since Start"]; }

- (void)queueFollowUp:(id)sender {
    NSDictionary *t = [self currentThread];
    if (![privacyLabel isHidden] || [LMReview activeIn:window]) return;
    if ([dictStr(t, @"queued") length]) {
        [self sendThreadOp:@"queue" value:@"" forKey:@"text"];
        return;
    }
    if (!dictBool(t, @"running") || ![[composerText string] length]) {
        [self setNotice:@"Type a follow-up while the agent is working, then choose Queue Follow-up."];
        [self layoutInterface]; return;
    }
    [queueThreadID release]; queueThreadID = [dictStr(t, @"id") copy];
    LMReview *sheet = [LMReview presentIn:window header:[self headerInset] title:@"Queue this follow-up?"
        explanation:[NSString stringWithFormat:@"Send to %@ · %@ after this reply succeeds. Uses the same Safe Mode access and may use quota. Cancel or edit from Threads.",
        dictStr(t, @"provider"), dictStr(t, @"model_label")] confirm:@"Queue" target:self action:@selector(queueConfirmed:)];
    [sheet setDocument:[composerText string]];
    [sheet setConstructive:YES];
}

- (void)queueConfirmed:(LMReview *)sheet {
    if ([sheet confirmed] && [privacyLabel isHidden] && [queueThreadID isEqual:dictStr([self currentThread], @"id")])
        [self sendThreadOp:@"queue" value:[sheet document] forKey:@"text"];
}

- (void)scheduleDraft:(id)sender {
    if (![privacyLabel isHidden] || [LMReview activeIn:window]) return;
    NSDictionary *t = [self currentThread], *schedule = dictSub(t, @"schedule");
    [scheduleThreadID release]; scheduleThreadID = [dictStr(t, @"id") copy];
    [scheduleReview release]; scheduleReview = nil;
    NSString *details = dictBool(schedule, @"paused") ?
        [NSString stringWithFormat:@"Automatic prompts paused. %@", dictStr(schedule, @"error")] :
        @"The first prompt is due after one interval. Prompts wait while the session is locked or this chat is busy.";
    LMFormSheet *sheet = [LMFormSheet presentFormIn:window header:[self headerInset] title:@"Schedule a Prompt"
        explanation:details
        confirm:@"Save Schedule" target:self action:@selector(scheduleConfirmed:)];
    LMChoice *interval = [[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
    for (NSString *name in [NSArray arrayWithObjects:@"Off", @"Hourly", @"Daily", @"Weekly", nil]) [interval addItemWithTitle:name];
    NSInteger seconds = dictInt(schedule, @"interval");
    [interval selectItemAtIndex:seconds == 3600 ? 1 : seconds == 604800 ? 3 : 2];
    [sheet addControl:@"interval" label:@"Repeat" control:interval help:@"Choose Off to remove this schedule."];
    LMChoice *mode = [[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
    [mode addItemWithTitle:@"Prepare a draft for review"];
    [mode addItemWithTitle:@"Send automatically (Safe Mode)"];
    [mode selectItemAtIndex:[dictStr(schedule, @"mode") isEqual:@"automatic"] ? 1 : 0];
    [sheet addControl:@"mode" label:@"Action" control:mode help:@"Automatic prompts require confirmation and may use quota."];
    if ([dictStr(schedule, @"mode") isEqual:@"automatic"])
        [sheet setConstructive:YES];
    [sheet addField:@"text" label:@"Prompt" required:NO value:schedule ? dictStr(schedule, @"text") : [composerText string]
        help:@"Expand playbooks before sending automatically." remedy:@"Use a single line."];
}

- (void)scheduleConfirmed:(LMFormSheet *)sheet {
    if (![sheet confirmed] || ![privacyLabel isHidden] || ![scheduleThreadID isEqual:dictStr([self currentThread], @"id")]) return;
    NSInteger seconds[] = {0, 3600, 86400, 604800};
    NSInteger i = [(LMChoice *)[sheet controlForKey:@"interval"] indexOfSelectedItem];
    NSInteger mode = [(LMChoice *)[sheet controlForKey:@"mode"] indexOfSelectedItem];
    NSDictionary *t = [self currentThread];
    if (i < 0 || i > 3 || mode < 0 || mode > 1) return;
    NSString *text = [[sheet stringForKey:@"text"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *sourceDraft = [dictStr(t, @"draft_text") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (mode == 1 && i > 0) {
        static NSInteger request;
        [scheduleReview release];
        scheduleReview = [[NSDictionary alloc] initWithObjectsAndKeys:
            @"schedule_review", @"op", scheduleThreadID, @"thread_id", text, @"text",
            [NSNumber numberWithInteger:seconds[i]], @"interval", sourceDraft, @"source_draft",
            dictStr(t, @"provider"), @"provider", dictStr(t, @"model"), @"model",
            [NSNumber numberWithInteger:++request], @"request", nil];
        [[AssistantBrokerClient shared] sendOp:scheduleReview];
        return;
    }
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"schedule", @"op", scheduleThreadID, @"thread_id", text, @"text",
        [NSNumber numberWithInteger:seconds[i]], @"interval", @"draft", @"mode", nil]];
}

- (void)scheduleReviewReply:(NSDictionary *)reply {
    if (![privacyLabel isHidden] || !scheduleReview || [LMReview activeIn:window]
            || dictInt(reply, @"request") != dictInt(scheduleReview, @"request")
            || ![dictStr([self currentThread], @"id") isEqual:dictStr(reply, @"thread_id")]
            || ![dictStr(scheduleReview, @"thread_id") isEqual:dictStr(reply, @"thread_id")]) return;
    NSString *token = dictStr(reply, @"token"), *error = dictStr(reply, @"error");
    if (![token length]) {
        [self setNotice:[error length] ? error : @"Could not prepare the automatic prompt review."];
        [self layoutInterface];
        [scheduleReview release]; scheduleReview = nil;
        return;
    }
    NSString *cadence = dictInt(reply, @"interval") == 3600 ? @"hour" :
        dictInt(reply, @"interval") == 86400 ? @"day" : @"week";
    NSMutableString *detail = [NSMutableString stringWithFormat:@"Send every %@ with %@ · %@ (%@). Access: %@. Quota may be used.",
        cadence, [dictStr(reply, @"provider_name") length] ? dictStr(reply, @"provider_name") : dictStr(reply, @"provider"),
        [dictStr(reply, @"model_label") length] ? dictStr(reply, @"model_label") : dictStr(reply, @"model"),
        dictStr(reply, @"effort"), dictStr(reply, @"location")];
    for (NSString *path in dictArr(reply, @"folders")) [detail appendFormat:@"\nFolder: %@", path];
    for (NSString *name in dictArr(reply, @"external_mcp")) [detail appendFormat:@"\nConnected tool: %@", name];
    if (dictBool(reply, @"mcp")) [detail appendString:@"\nDesktop tools are enabled."];
    LMReview *review = [LMReview presentIn:window header:[self headerInset] title:@"Enable automatic prompts?"
        explanation:detail confirm:@"Enable Automatic Prompts" target:self action:@selector(scheduleReviewConfirmed:)];
    [review setDocument:dictStr(reply, @"text")];
    [review setConstructive:YES];
    NSMutableDictionary *pending = [NSMutableDictionary dictionaryWithDictionary:scheduleReview];
    [pending setObject:token forKey:@"review_token"];
    [scheduleReview release]; scheduleReview = [pending copy];
}

- (void)scheduleReviewConfirmed:(LMReview *)review {
    NSDictionary *pending = [scheduleReview autorelease]; scheduleReview = nil;
    if (![review confirmed] || ![privacyLabel isHidden]
            || ![dictStr(pending, @"thread_id") isEqual:dictStr([self currentThread], @"id")]) return;
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"schedule", @"op", dictStr(pending, @"thread_id"), @"thread_id",
        dictStr(pending, @"text"), @"text", [pending objectForKey:@"interval"], @"interval",
        @"automatic", @"mode", dictStr(pending, @"review_token"), @"review_token",
        dictStr(pending, @"source_draft"), @"source_draft", dictStr(pending, @"provider"), @"provider",
        dictStr(pending, @"model"), @"model", nil]];
}

- (void)stopCI:(id)sender {
    if ([privacyLabel isHidden]) [self sendThreadOp:@"watch_ci" value:nil forKey:nil];
}

- (void)toggleWorktreeCleanup:(NSMenuItem *)sender {
    if ([privacyLabel isHidden]) [self sendThreadOp:@"set_auto_remove_worktrees"
        value:[NSNumber numberWithBool:[sender state] != NSOnState] forKey:@"enabled"];
}

- (void)showThreads:(id)sender {
    if ([LMReview activeIn:window] || ![privacyLabel isHidden]) return;
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Threads"] autorelease];
    NSDictionary *t = [self currentThread];
    [menu setAutoenablesItems:NO];
    [[menu addItemWithTitle:@"Organize Thread…" action:@selector(organizeThread:) keyEquivalent:@""] setTarget:self];
    NSMenuItem *projects = [menu addItemWithTitle:@"Group by Project" action:@selector(toggleProjects:) keyEquivalent:@""];
    [projects setTarget:self];
    [projects setState:[[NSUserDefaults standardUserDefaults] boolForKey:@"AssistantHideProjects"] ? NSOffState : NSOnState];
    if (dictBool(t, @"watching_ci"))
        [[menu addItemWithTitle:@"Stop Watching CI" action:@selector(stopCI:) keyEquivalent:@""] setTarget:self];
    if ([self hasProjectFolder:t]) {
        [[menu addItemWithTitle:@"Start Coding Team…" action:@selector(startCodingTeam:) keyEquivalent:@""] setTarget:self];
        if ([dictStr(t, @"worktree_origin_thread_id") length]) {
            NSMenuItem *merge = [menu addItemWithTitle:@"Merge Worktree…" action:@selector(mergeAssistantWorktree:) keyEquivalent:@""];
            NSMenuItem *remove = [menu addItemWithTitle:@"Remove Worktree…" action:@selector(cleanupAssistantWorktree:) keyEquivalent:@""];
            [merge setTarget:self]; [remove setTarget:self];
            [merge setEnabled:!dictBool(t, @"busy")]; [remove setEnabled:!dictBool(t, @"busy")];
        }
        NSMenuItem *cleanup = [menu addItemWithTitle:@"Automatically Remove Pushed Worktrees"
            action:@selector(toggleWorktreeCleanup:) keyEquivalent:@""];
        [cleanup setTarget:self];
        [cleanup setState:dictBool([AssistantBrokerClient shared]->state, @"auto_remove_worktrees") ? NSOnState : NSOffState];
        [[menu addItemWithTitle:@"Copy Worktree Path" action:@selector(copyWorktreePath:) keyEquivalent:@""] setTarget:self];
        [[menu addItemWithTitle:@"Copy Worktree Branch" action:@selector(copyWorktreeBranch:) keyEquivalent:@""] setTarget:self];
        [[menu addItemWithTitle:@"New Thread in Worktree…" action:@selector(newThreadInWorktree:) keyEquivalent:@""] setTarget:self];
    }
    [[menu addItemWithTitle:@"Review Last Turn…" action:@selector(showChangesReview:) keyEquivalent:@""] setTarget:self];
    [[menu addItemWithTitle:@"Review Since Start…" action:@selector(showHistoryReview:) keyEquivalent:@""] setTarget:self];
    [menu addItem:[NSMenuItem separatorItem]];
    [[menu addItemWithTitle:@"Agents…" action:@selector(showAgents:) keyEquivalent:@""] setTarget:self];
    [[menu addItemWithTitle:@"Compare Models…" action:@selector(compareModels:) keyEquivalent:@""] setTarget:self];
    [[menu addItemWithTitle:@"Ask a Team…" action:@selector(askTeam:) keyEquivalent:@""] setTarget:self];
    if ([dictArr(t, @"team_refs") count])
        [[menu addItemWithTitle:@"Combine Team Replies…" action:@selector(combineTeam:) keyEquivalent:@""] setTarget:self];
    [menu addItem:[NSMenuItem separatorItem]];
    if (dictBool(t, @"running"))
        [[menu addItemWithTitle:[dictStr(t, @"queued") length] ? @"Edit or Cancel Follow-up" : @"Queue Follow-up…"
            action:@selector(queueFollowUp:) keyEquivalent:@""] setTarget:self];
    [[menu addItemWithTitle:dictSub(t, @"schedule") ? @"Manage Schedule…" : @"Schedule…" action:@selector(scheduleDraft:) keyEquivalent:@""] setTarget:self];
    [(LMBarButton *)([threadsButton isHidden] ? attachBtn : threadsButton) showMenu:menu];
}
