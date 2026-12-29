// New Thread in Worktree. The broker creates the linked checkout only after
// the owner reviews its exact path and starting branch.
- (void)showWorktreeChoices:(NSString *)path {
    NSDictionary *thread = [self currentThread];
    if ([LMReview activeIn:window] || ![privacyLabel isHidden] ||
        ![dictArr(thread, @"attached_folders") containsObject:path]) return;
    static NSInteger serial;
    worktreeRequest = ++serial;
    NSString *source = [[path copy] autorelease];
    [worktreePath release]; worktreePath = [source copy];
    [gitPath release]; gitPath = [source copy];
    [worktreeReview release]; worktreeReview = nil;
    [self setNotice:@"Checking local branches…"];
    [self layoutInterface];
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"worktree_choices", @"op", dictStr(thread, @"id"), @"thread_id", path, @"path",
        [NSNumber numberWithInteger:worktreeRequest], @"request", nil]];
}

- (void)newThreadInWorktree:(id)sender {
    if ([LMReview activeIn:window] || ![privacyLabel isHidden]) return;
    NSArray *folders = dictArr([self currentThread], @"attached_folders");
    if (![folders count]) {
        [self setNotice:@"Attach a Git project folder first."];
        [self layoutInterface];
        return;
    }
    if ([folders count] == 1) { [self showWorktreeChoices:[folders objectAtIndex:0]]; return; }
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Choose a project"] autorelease];
    for (NSString *path in folders) {
        NSMenuItem *item = [menu addItemWithTitle:path action:@selector(chooseWorktreeProject:) keyEquivalent:@""];
        [item setRepresentedObject:path]; [item setTarget:self];
    }
    [gitButton showMenu:menu];
}

- (void)chooseWorktreeProject:(id)sender {
    [self showWorktreeChoices:[sender representedObject]];
}

- (void)requestWorktreeReview:(NSString *)branch newBranch:(BOOL)newBranch start:(NSString *)start {
    NSDictionary *thread = [self currentThread];
    if (![worktreePath length] || ![dictArr(thread, @"attached_folders") containsObject:worktreePath]) return;
    static NSInteger serial;
    worktreeRequest = ++serial;
    [self setNotice:@"Checking the selected branch…"];
    [self layoutInterface];
    NSMutableDictionary *msg = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"worktree_review", @"op", dictStr(thread, @"id"), @"thread_id", worktreePath, @"path",
        branch, @"branch", [NSNumber numberWithBool:newBranch], @"new_branch",
        [NSNumber numberWithInteger:worktreeRequest], @"request", nil];
    if ([start length]) [msg setObject:start forKey:@"start_branch"];
    [[AssistantBrokerClient shared] sendOp:msg];
}

- (void)startNewBranchFrom:(NSString *)start {
    [worktreeReview release];
    worktreeReview = [[NSDictionary alloc] initWithObjectsAndKeys:start, @"start_branch", nil];
    LMFormSheet *sheet = [LMFormSheet presentFormIn:window header:[self headerInset]
        title:@"Name the new branch"
        explanation:[NSString stringWithFormat:@"It starts from %@ and gets its own checkout.", start]
        confirm:@"Continue" target:self action:@selector(newWorktreeBranchSubmitted:)];
    if (!sheet) return;
    [sheet addField:@"branch" label:@"Branch name" required:YES value:@""
        help:@"Use letters, numbers, dots, underscores, dashes or slashes."
        remedy:@"Enter a branch name to continue."];
    [sheet requireExplicitConfirmation];
}

- (void)newWorktreeBranchSubmitted:(LMFormSheet *)sheet {
    if (![sheet confirmed]) return;
    NSString *branch = [[sheet stringForKey:@"branch"] stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *start = dictStr(worktreeReview, @"start_branch");
    [self requestWorktreeReview:branch newBranch:YES start:start];
}

- (void)worktreeChoicesReply:(NSDictionary *)reply {
    if (!worktreeRequest || dictInt(reply, @"request") != worktreeRequest) return;
    worktreeRequest = 0;
    NSDictionary *thread = [self currentThread];
    if (![privacyLabel isHidden] || ![dictStr(thread, @"id") isEqual:dictStr(reply, @"thread_id")] ||
        ![worktreePath isEqual:dictStr(reply, @"path")] ||
        ![dictArr(thread, @"attached_folders") containsObject:worktreePath]) return;
    if (!dictBool(reply, @"ok")) {
        [self setNotice:dictStr(reply, @"error")]; [self layoutInterface]; return;
    }
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Start the worktree"] autorelease];
    NSArray *branches = dictArr(reply, @"branches");
    for (NSDictionary *item in branches) {
        NSString *name = dictStr(item, @"name");
        if (!dictBool(item, @"available")) continue;
        NSMenuItem *use = [menu addItemWithTitle:[NSString stringWithFormat:@"Use %@", name]
            action:@selector(chooseExistingWorktreeBranch:) keyEquivalent:@""];
        [use setRepresentedObject:name]; [use setTarget:self];
    }
    for (NSDictionary *item in branches) {
        NSString *name = dictStr(item, @"name");
        NSMenuItem *create = [menu addItemWithTitle:[NSString stringWithFormat:@"New branch from %@…", name]
            action:@selector(chooseNewWorktreeBranch:) keyEquivalent:@""];
        [create setRepresentedObject:name]; [create setTarget:self];
    }
    if (![menu numberOfItems]) {
        [self setNotice:@"Create a committed local branch before adding a worktree."];
        [self layoutInterface]; return;
    }
    [gitButton showMenu:menu];
}

- (void)chooseExistingWorktreeBranch:(id)sender {
    [self requestWorktreeReview:[sender representedObject] newBranch:NO start:nil];
}

- (void)chooseNewWorktreeBranch:(id)sender {
    [self startNewBranchFrom:[sender representedObject]];
}

- (void)worktreeReviewReply:(NSDictionary *)reply {
    if (!worktreeRequest || dictInt(reply, @"request") != worktreeRequest) return;
    worktreeRequest = 0;
    NSDictionary *thread = [self currentThread];
    if (![privacyLabel isHidden] || ![dictStr(thread, @"id") isEqual:dictStr(reply, @"thread_id")] ||
        ![worktreePath isEqual:dictStr(reply, @"path")] ||
        ![dictArr(thread, @"attached_folders") containsObject:worktreePath]) return;
    if (!dictBool(reply, @"ok")) {
        [self setNotice:dictStr(reply, @"error")]; [self layoutInterface]; return;
    }
    [worktreeReview release]; worktreeReview = [reply copy];
    NSString *details = [NSString stringWithFormat:
        @"Project root: %@\nNew checkout: %@\nBranch: %@\nStarts from: %@\n\n%@",
        displayFolderLabel(dictStr(reply, @"project_root")), dictStr(reply, @"worktree_path"),
        dictStr(reply, @"branch"), dictStr(reply, @"start_branch"), dictStr(reply, @"warning")];
    if (dictBool(reply, @"new_branch") && dictBool([AssistantBrokerClient shared]->state, @"auto_remove_worktrees"))
        details = [details stringByAppendingString:@" After a verified push, Assistant can remove the clean, unused worktree. It keeps the branch and chat. Change this in Threads."];
    gitSheet = [LMReview presentIn:window header:[self headerInset] title:@"Create a new thread in this worktree?"
        explanation:details confirm:@"Create Worktree" target:self action:@selector(worktreeReviewDismissed:)];
    [gitSheet setConstructive:YES];
    [gitSheet setDismissTitle:@"Cancel"];
}

- (void)worktreeReviewDismissed:(LMReview *)sheet {
    gitSheet = nil;
    if (![sheet confirmed] || ![worktreeReview isKindOfClass:[NSDictionary class]] ||
        ![privacyLabel isHidden]) return;
    NSDictionary *thread = [self currentThread];
    if (![dictArr(thread, @"attached_folders") containsObject:worktreePath]) return;
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"create_worktree", @"op", dictStr(thread, @"id"), @"thread_id", worktreePath, @"path",
        dictStr(worktreeReview, @"branch"), @"branch",
        [NSNumber numberWithBool:dictBool(worktreeReview, @"new_branch")], @"new_branch",
        dictStr(worktreeReview, @"start_branch"), @"start_branch",
        dictStr(worktreeReview, @"worktree_path"), @"destination",
        dictStr(worktreeReview, @"review_id"), @"review_id",
        dictStr(worktreeReview, @"head"), @"expected_head", nil]];
    [self setNotice:@"Creating the reviewed worktree…"];
    [self layoutInterface];
}

- (void)worktreeCreatedReply:(NSDictionary *)reply {
    NSDictionary *thread = [self currentThread];
    if (![dictStr(thread, @"id") isEqual:dictStr(reply, @"thread_id")]) return;
    if (!dictBool(reply, @"ok")) {
        [self setNotice:dictStr(reply, @"error")]; [self layoutInterface]; return;
    }
    NSString *newID = dictStr(reply, @"new_thread_id");
    if ([newID length]) {
        [restoringThreadID release]; restoringThreadID = [newID copy];
        NSDictionary *state = [AssistantBrokerClient shared]->state;
        for (NSDictionary *item in dictArr(state, @"threads")) {
            if ([dictStr(item, @"id") isEqual:newID]) { [self applyBrokerState:state]; break; }
        }
    }
    [worktreeReview release]; worktreeReview = nil;
    [self setNotice:@"Worktree created. A new Safe Mode thread is opening with this checkout attached."];
    [self layoutInterface];
}

- (void)copyWorktreePath:(id)sender {
    NSDictionary *thread = [self currentThread];
    NSString *path = dictStr(thread, @"cwd");
    if (![privacyLabel isHidden] || ![dictArr(thread, @"attached_folders") containsObject:path]) return;
    NSPasteboard *board = [NSPasteboard generalPasteboard];
    [board declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
    [board setString:path forType:NSStringPboardType];
    [self setNotice:@"Worktree path copied."];
    [self layoutInterface];
}

- (void)copyWorktreeBranch:(id)sender {
    NSDictionary *t = [self currentThread];
    NSString *path = dictStr(t, @"cwd");
    if (![privacyLabel isHidden] || ![dictArr(t, @"attached_folders") containsObject:path]) return;
    NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:path action:NULL keyEquivalent:@""] autorelease];
    [item setRepresentedObject:path];
    [self inspectFolder:item];
    copyBranchAfterInspection = YES;
}

- (void)assistantWorktreeAction:(NSString *)action {
    NSDictionary *thread = [self currentThread];
    NSString *path = dictStr(thread, @"cwd");
    if ([LMReview activeIn:window] || ![privacyLabel isHidden] ||
        ![dictStr(thread, @"worktree_branch") length] ||
        ![dictArr(thread, @"attached_folders") containsObject:path]) return;
    static NSInteger serial;
    worktreeRequest = ++serial;
    [worktreePath release]; worktreePath = [path copy];
    [worktreeReview release]; worktreeReview = nil;
    [self setNotice:@"Checking both worktrees…"]; [self layoutInterface];
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"worktree_action_review", @"op", dictStr(thread, @"id"), @"thread_id", path, @"path",
        action, @"action", [NSNumber numberWithInteger:worktreeRequest], @"request", nil]];
}

- (void)mergeAssistantWorktree:(id)sender {
    [self assistantWorktreeAction:@"merge"];
}

- (void)cleanupAssistantWorktree:(id)sender {
    [self assistantWorktreeAction:@"cleanup"];
}

- (void)worktreeActionReviewReply:(NSDictionary *)reply {
    if (!worktreeRequest || dictInt(reply, @"request") != worktreeRequest) return;
    worktreeRequest = 0;
    NSDictionary *thread = [self currentThread];
    if (![privacyLabel isHidden] || ![dictStr(thread, @"id") isEqual:dictStr(reply, @"thread_id")] ||
        ![worktreePath isEqual:dictStr(reply, @"path")] ||
        ![dictArr(thread, @"attached_folders") containsObject:worktreePath]) return;
    if (!dictBool(reply, @"ok")) {
        [self setNotice:dictStr(reply, @"error")]; [self layoutInterface]; return;
    }
    [worktreeReview release]; worktreeReview = [reply copy];
    NSString *action = dictStr(reply, @"action");
    [self setNotice:nil]; [self layoutInterface];
    NSString *effect = [action isEqual:@"cleanup"] ?
        @"Remove this checkout and clear its schedule and agent session. The branch and chat will stay." :
        [dictStr(reply, @"kind") isEqual:@"fast-forward"] ?
        @"Move the original branch forward to this commit." :
        @"Create a local merge commit on the original branch.";
    NSString *details = [NSString stringWithFormat:
        @"%@\n\nWorktree · %@ (%@)\n%@\n\nOriginal · %@ (%@)\n%@",
        effect, dictStr(reply, @"branch"), [dictStr(reply, @"head") substringToIndex:MIN(10, [dictStr(reply, @"head") length])], dictStr(reply, @"path"),
        dictStr(reply, @"target_branch"), [dictStr(reply, @"target_head") substringToIndex:MIN(10, [dictStr(reply, @"target_head") length])], dictStr(reply, @"project_root")];
    NSString *title = [action isEqual:@"merge"] ? @"Merge this worktree?" : @"Remove this merged worktree?";
    NSString *confirm = [action isEqual:@"merge"] ? @"Merge Worktree" : @"Remove Worktree";
    gitSheet = [LMReview presentIn:window header:[self headerInset] title:title
        explanation:details confirm:confirm target:self action:@selector(worktreeActionReviewDismissed:)];
    [gitSheet setConstructive:YES];
    [gitSheet setDismissTitle:@"Cancel"];
}

- (void)worktreeActionReviewDismissed:(LMReview *)sheet {
    gitSheet = nil;
    if (![sheet confirmed] || ![worktreeReview isKindOfClass:[NSDictionary class]] ||
        ![privacyLabel isHidden]) return;
    NSDictionary *thread = [self currentThread];
    if (![dictStr(thread, @"id") isEqual:dictStr(worktreeReview, @"thread_id")] ||
        ![dictArr(thread, @"attached_folders") containsObject:worktreePath]) return;
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:
        @"worktree_action_apply", @"op", dictStr(thread, @"id"), @"thread_id", worktreePath, @"path",
        dictStr(worktreeReview, @"action"), @"action", dictStr(worktreeReview, @"review_id"), @"review_id",
        dictStr(worktreeReview, @"head"), @"expected_head",
        dictStr(worktreeReview, @"target_branch"), @"target_branch",
        dictStr(worktreeReview, @"target_head"), @"target_head",
        dictStr(worktreeReview, @"kind"), @"kind", nil]];
    [self setNotice:@"Applying the reviewed worktree action…"];
    [self layoutInterface];
}

- (void)worktreeActionAppliedReply:(NSDictionary *)reply {
    if (![dictStr([self currentThread], @"id") isEqual:dictStr(reply, @"thread_id")]) return;
    if (!dictBool(reply, @"ok")) {
        [self setNotice:dictStr(reply, @"error")]; [self layoutInterface]; return;
    }
    [worktreeReview release]; worktreeReview = nil;
    if ([dictStr(reply, @"action") isEqual:@"merge"])
        [self setNotice:@"Worktree merged into the original checkout."];
    else
        [self setNotice:@"Merged worktree removed. Its branch was kept."];
    [self layoutInterface];
}
