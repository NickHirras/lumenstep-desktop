// SPDX-License-Identifier: GPL-2.0-or-later
// Changes & Review sheet for Assistant. Included inside AssistantWindowController.

- (void)showChangesReview:(id)sender {
    (void)sender;
    [self showChangesReviewScope:@"Last Turn"];
}

- (void)showChangesReviewScope:(NSString *)scope {
    NSDictionary *thread = [self currentThread];
    NSString *tid = dictStr(thread, @"id");
    if (![tid length] || ![privacyLabel isHidden] || [LMReview activeIn:window]) return;

    NSMutableArray *items = [NSMutableArray array];
    NSString *lastUserText = @"";
    for (NSDictionary *message in dictArr(thread, @"messages")) {
        if ([dictStr(message, @"role") isEqualToString:@"user"]) {
            lastUserText = dictStr(message, @"text");
            continue;
        }
        if ([scope isEqual:@"Last Turn"]) [items removeAllObjects];
        NSDictionary *saved = dictSub(message, @"checkpoint");
        if (!dictInt(saved, @"files_changed")) continue;
        NSMutableArray *activity = [NSMutableArray array];
        for (NSDictionary *tool in dictArr(message, @"tools"))
            [activity addObject:[NSString stringWithFormat:@"%@ · %@",dictStr(tool, @"label"),dictStr(tool, @"state")]];
        [items addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            dictStr(message, @"id"), @"message_id", saved, @"checkpoint",
            lastUserText, @"turn_text", activity, @"activity", nil]];
    }
    [changesReviewThreadID release]; changesReviewThreadID = [tid copy];
    [changesReviewScope release]; changesReviewScope = [(scope ?: @"Last Turn") copy];
    [changesReviewCheckpoints release]; changesReviewCheckpoints = [items copy];

    if (![items count]) {
        [LMReview presentIn:window header:[self headerInset] title:@"No file changes to review"
            explanation:@"There are no saved file changes for this selection."
            confirm:@"Done" target:nil action:NULL];
        return;
    }

    // The broker omits patches and per-file diffs from ordinary state updates. Load the
    // selected checkpoint through the same private, thread-bound operation as its feed card.
    for (NSDictionary *entry in items) {
        NSString *mid = dictStr(entry, @"message_id");
        AssistantCheckpointCard *card = [self checkpointCardForMessage:mid];
        if (dictBool(dictSub(entry, @"checkpoint"), @"expired") || (card && card->diffs)) continue;
        if (card) [self sendCheckpointOp:@"get_checkpoint" card:card key:nil value:nil];
    }
    [self finishChangesReviewWhenLoaded];
}

- (void)changesReviewCheckpointLoaded:(AssistantCheckpointCard *)card {
    if (![privacyLabel isHidden] || ![changesReviewThreadID isEqualToString:dictStr([self currentThread], @"id")]) return;
    for (NSDictionary *entry in changesReviewCheckpoints)
        if ([dictStr(entry, @"message_id") isEqualToString:card->messageID]) {
            if (!card->diffs) {
                [LMReview presentIn:window header:[self headerInset] title:@"Changes could not be loaded"
                    explanation:@"The saved file diffs are unavailable right now. The turn cards in this conversation remain available to try again."
                    confirm:@"Done" target:nil action:NULL];
                [changesReviewThreadID release]; changesReviewThreadID = nil;
                [changesReviewScope release]; changesReviewScope = nil;
                [changesReviewCheckpoints release]; changesReviewCheckpoints = nil;
                return;
            }
            [self finishChangesReviewWhenLoaded];
            return;
        }
}

- (void)finishChangesReviewWhenLoaded {
    if (![privacyLabel isHidden] || ![changesReviewThreadID isEqualToString:dictStr([self currentThread], @"id")]
        || ![changesReviewCheckpoints count] || [LMReview activeIn:window]) return;
    NSMutableString *document = [NSMutableString string];
    NSUInteger total = 0;
    NSMutableArray *openable = [NSMutableArray array];
    for (NSDictionary *entry in changesReviewCheckpoints) {
        NSString *mid = dictStr(entry, @"message_id");
        AssistantCheckpointCard *card = [self checkpointCardForMessage:mid];
        if (!card) return;
        if (dictBool(card->checkpoint, @"expired")) {
            [document appendFormat:@"%@ · Saved diff expired.\n", dictStr(entry, @"turn_text")];
            continue;
        }
        if (!card->diffs) return;
        NSDictionary *checkpoint = card->checkpoint;
        NSArray *files = dictArr(checkpoint, @"files");
        if (![files count]) continue;
        total += [files count];
        NSString *turnText = dictStr(entry, @"turn_text");
        if ([turnText length] > 160) turnText = [[turnText substringToIndex:157] stringByAppendingString:@"…"];
        [document appendFormat:@"%@ · %@%@\n", changesReviewScope,
            assistantFileCount(dictInt(checkpoint, @"files_changed")), dictBool(checkpoint, @"reverted") ? @" · Reverted" : @""];
        for (NSString *line in dictArr(entry, @"activity")) [document appendFormat:@"%@\n", line];
        if ([turnText length]) [document appendFormat:@"Request: %@\n", turnText];
        [document appendString:@"\n"];
        for (NSUInteger i = 0; i < [files count]; i++) {
            NSDictionary *file = [files objectAtIndex:i];
            NSString *path = dictStr(file, @"path"), *relative = dictStr(file, @"rel_path");
            if ([path length] && ![dictStr(file, @"status") isEqualToString:@"deleted"])
                [openable addObject:[NSDictionary dictionaryWithObjectsAndKeys:path, @"path", mid, @"message_id", relative, @"rel_path", nil]];
            NSString *status = [dictStr(file, @"status") isEqualToString:@"added"] ? @"Added"
                : [dictStr(file, @"status") isEqualToString:@"deleted"] ? @"Deleted" : @"Modified";
            [document appendFormat:@"%@ · %@ · +%ld −%ld\n", relative, status,
                (long)dictInt(file, @"added_lines"), (long)dictInt(file, @"removed_lines")];
            NSString *diff = i < [card->diffs count] ? [[card->diffs objectAtIndex:i] description] : @"";
            if ([diff length]) {
                NSUInteger remaining = 48000 - MIN((NSUInteger)48000, [document length]);
                if (remaining > 40) {
                    NSUInteger amount = MIN([diff length], remaining - 32);
                    [document appendString:[diff substringToIndex:amount]];
                    if (amount < [diff length]) [document appendString:@"\n… Diff shortened for this review. Open the file to inspect the rest.\n"];
                }
            } else if ([dictArr(card->previews, [NSString stringWithFormat:@"%lu", (unsigned long)i]) count] == 2)
                [document appendString:@"See Before and After on the turn card.\n"];
            else if (dictBool(file, @"binary")) [document appendString:@"Binary file. Text diff unavailable.\n"];
            else if (dictBool(file, @"too_large")) [document appendString:@"Saved copy unavailable. Text diff cannot be shown.\n"];
            [document appendString:@"\n"];
            if ([document length] >= 48000) {
                [document appendString:@"\nMore changes are available from the turn cards in this conversation.\n"];
                break;
            }
        }
        if ([document length] >= 48000) break;
    }
    [changesReviewFiles release]; changesReviewFiles = [openable copy];
    NSString *summary = [NSString stringWithFormat:@"%@ · %@ across %lu turn%@. Comments go to your draft.",
        changesReviewScope, assistantFileCount((NSInteger)total), (unsigned long)[changesReviewCheckpoints count],
        [changesReviewCheckpoints count] == 1 ? @"" : @"s"];
    LMFormSheet *sheet = [LMFormSheet presentFormIn:window header:[self headerInset] title:@"Changes & Review"
        explanation:summary confirm:@"Ask about changes" target:self action:@selector(changesReviewFinished:)];
    [sheet setConstructive:YES];
    [sheet setDocument:document];
    if ([openable count]) {
        LMChoice *choice = [[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
        for (NSDictionary *file in openable)
            [choice addItemWithTitle:[NSString stringWithFormat:@"%ld. %@", (long)[choice numberOfItems]+1, dictStr(file, @"rel_path")]];
        [sheet addControl:@"changed_file" label:@"File" control:choice
            help:@"Open this file or add a comment to your draft."];
        [sheet offerAlternative:@"Open selected file"];
    }
    [sheet addField:@"comment" label:@"Comment" required:NO value:@"" help:@"Optional. Review your draft before sending." remedy:@"Use a single line."];
    [sheet setDismissTitle:@"Done"];
}

- (void)changesReviewFinished:(LMFormSheet *)sheet {
    BOOL sameThread = [privacyLabel isHidden] && [changesReviewThreadID isEqualToString:dictStr([self currentThread], @"id")];
    LMChoice *choice = (LMChoice *)[sheet controlForKey:@"changed_file"];
    NSInteger index = choice ? [choice indexOfSelectedItem] : -1;
    NSDictionary *selected = index >= 0 && (NSUInteger)index < [changesReviewFiles count]
        ? [changesReviewFiles objectAtIndex:(NSUInteger)index] : nil;
    if (sameThread && [sheet choseAlternative] && selected) {
        AssistantCheckpointCard *card = [self checkpointCardForMessage:dictStr(selected, @"message_id")];
        if (card && card->checkpoint)
            [self sendCheckpointOp:@"open_checkpoint_file" card:card key:@"path" value:dictStr(selected, @"path")];
    } else if (sameThread && [sheet confirmed] && [changesReviewCheckpoints count]) {
        NSMutableArray *names = [NSMutableArray array];
        for (NSDictionary *entry in changesReviewCheckpoints) {
            AssistantCheckpointCard *card = [self checkpointCardForMessage:dictStr(entry, @"message_id")];
            if (!card) continue;
            for (NSDictionary *file in dictArr(card->checkpoint, @"files")) {
                NSString *name = dictStr(file, @"rel_path");
                if ([name length] && ![names containsObject:name]) [names addObject:name];
                if ([names count] >= 12) break;
            }
            if ([names count] >= 12) break;
        }
        NSString *prompt = [NSString stringWithFormat:@"Review the file changes from %@. Explain the key changes and point out anything I should inspect next: %@.",
            [changesReviewScope lowercaseString], [names componentsJoinedByString:@", "]];
        NSString *comment = [[sheet stringForKey:@"comment"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([comment length]) prompt = [NSString stringWithFormat:@"About the changes to %@ — %@",
            selected ? dictStr(selected, @"rel_path") : [names componentsJoinedByString:@", "], comment];
        NSString *existing = [composerText string] ?: @"";
        NSString *staged = [existing length] ? [NSString stringWithFormat:@"%@\n\n%@", existing, prompt] : prompt;
        [composerText setString:staged];
        [composerText setSelectedRange:NSMakeRange([staged length], 0)];
        [self composerTextDidChange:staged];
        [window makeFirstResponder:composerText];
    }
    [changesReviewThreadID release]; changesReviewThreadID = nil;
    [changesReviewScope release]; changesReviewScope = nil;
    [changesReviewCheckpoints release]; changesReviewCheckpoints = nil;
    [changesReviewFiles release]; changesReviewFiles = nil;
}
