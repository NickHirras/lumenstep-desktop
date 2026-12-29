// SPDX-License-Identifier: GPL-2.0-or-later
// Coding teams explicitly grant one fresh checkout to each independent Safe Mode agent.
- (void)startCodingTeam:(id)sender {
    if ([LMReview activeIn:window] || ![privacyLabel isHidden]) return;
    [self requestTeam:[NSArray arrayWithObjects:@"coding", @"choices", nil]];
}

- (void)codingAssignments:(LMFormSheet *)sheet {
    if (![sheet confirmed] || ![privacyLabel isHidden] || ![teamThreadID isEqual:dictStr([self currentThread], @"id")]) return;
    NSInteger project = [(LMChoice *)[sheet controlForKey:@"project"] indexOfSelectedItem];
    NSArray *paths = dictArr(teamCatalog, @"projects");
    if (project < 0 || (NSUInteger)project >= [paths count]) return;
    NSCharacterSet *space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSMutableArray *args = [NSMutableArray arrayWithObjects:@"coding", @"review", dictStr(teamCatalog, @"revision"),
        [paths objectAtIndex:project], [[sheet stringForKey:@"goal"] stringByTrimmingCharactersInSet:space], nil];
    for (NSUInteger i = 1; i <= 3; ++i) {
        NSString *key = [NSString stringWithFormat:@"task%lu", (unsigned long)i];
        NSString *task = [[sheet stringForKey:key] stringByTrimmingCharactersInSet:space];
        if (i == 3 && ![task length]) break;
        LMChoice *choice = (LMChoice *)[sheet controlForKey:[NSString stringWithFormat:@"model%lu", (unsigned long)i]];
        [args addObject:[NSString stringWithFormat:@"%ld", (long)[choice indexOfSelectedItem]]];
        [args addObject:task];
    }
    [self setNotice:@"Checking the project and preparing assignments…"]; [self layoutInterface];
    [self requestTeam:args];
}

- (void)codingOptions:(NSDictionary *)reply {
    [teamCatalog release]; teamCatalog = [reply retain];
    LMFormSheet *sheet = [LMFormSheet presentFormIn:window header:[self headerInset] title:@"Start Coding Team"
        explanation:@"Give each agent a separate task. Each gets its own branch and Safe Mode chat. Leave the third task blank for two agents."
        confirm:@"Review Assignments" target:self action:@selector(codingAssignments:)];
    [sheet addField:@"goal" label:@"Shared goal" required:YES value:[composerText string]
        help:nil remedy:@"Enter a shared goal."];
    LMChoice *projects = [[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
    for (NSString *path in dictArr(reply, @"projects")) [projects addItemWithTitle:path];
    [sheet addControl:@"project" label:@"Git project" control:projects help:@"Each branch starts from the current commit."];
    for (NSUInteger i = 1; i <= 3; ++i) {
        NSString *key = [NSString stringWithFormat:@"task%lu", (unsigned long)i];
        NSString *label = [NSString stringWithFormat:@"Task %lu%@", (unsigned long)i, i == 3 ? @" (optional)" : @""];
        [sheet addField:key label:label required:i != 3 value:@"" help:nil remedy:@"Describe this assignment."];
        LMChoice *choice = [[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
        for (NSDictionary *option in dictArr(reply, @"options"))
            [choice addItemWithTitle:[NSString stringWithFormat:@"%ld. %@", (long)[choice numberOfItems]+1, [self modelDescription:option]]];
        [choice selectItemAtIndex:0];
        [sheet addControl:[NSString stringWithFormat:@"model%lu", (unsigned long)i]
            label:[NSString stringWithFormat:@"Agent %lu", (unsigned long)i] control:choice help:nil];
    }
    [sheet focusFieldForKey:@"goal" selectingRange:NSMakeRange(0, [[sheet stringForKey:@"goal"] length])];
}

- (void)codingReview:(NSDictionary *)reply {
    [self setNotice:nil]; [self layoutInterface];
    NSMutableString *document = [NSMutableString stringWithFormat:@"%@\n%@ · %@",
        dictStr(reply, @"project"), dictStr(reply, @"start"), dictStr(reply, @"head")];
    for (NSDictionary *member in dictArr(reply, @"members")) {
        [document appendFormat:@"\n\n%@\n%@\n%@\n\n%@", [self modelDescription:dictSub(member, @"option")],
            dictStr(member, @"branch"), dictStr(member, @"path"), dictStr(member, @"prompt")];
    }
    NSString *external = [dictArr(teamCatalog, @"external") componentsJoinedByString:@", "];
    NSString *details = [NSString stringWithFormat:@"Create %lu worktrees and send these prompts in parallel. Agents can edit and commit locally. Uncommitted changes stay in your project. Each request may use quota. Desktop tools %@. External tools %@.",
        (unsigned long)[dictArr(reply, @"members") count], dictBool(teamCatalog, @"mcp") ? @"on" : @"off",
        [external length] ? external : @"off"];
    if (dictBool([AssistantBrokerClient shared]->state, @"auto_remove_worktrees"))
        details = [details stringByAppendingString:@" Assistant can remove clean, unused worktrees after a verified push. It keeps the branches and chats."];
    [teamArgs release]; teamArgs = [[NSArray alloc] initWithObjects:@"coding", @"send", dictStr(reply, @"token"), nil];
    LMReview *sheet = [LMReview presentIn:window header:[self headerInset] title:@"Start these assignments?"
        explanation:details confirm:@"Start Team" target:self action:@selector(teamSendConfirmed:)];
    [sheet setDocument:document];
    [sheet setConstructive:YES];
}
