// SPDX-License-Identifier: GPL-2.0-or-later
// A source check never marks anything reviewed or sends a draft. Only the
// observed versions captured when the author opened the sheet can be saved.
- (void)projectChecked:(LNProject *)snapshot {
    if (snapshot==project && [project matches:[self note]]) [workspace setProjectStatus:[project status]];
}
- (void)syncProject {
    NSDictionary *note=[self note];
    if ([project matches:note] || (!project && ![[note objectForKey:@"project"] count])) return;
    [project cancel]; [project release]; project=nil;
    if ([[note objectForKey:@"project"] count]) {
        project=[[LNProject alloc] initWithNote:note];
        [project check:self];
    }
    [workspace setProjectStatus:[project status]];
}
- (void)applicationDidBecomeActive:(NSNotification *)notification {
    if (project && ![project checking] && ![LMReview activeIn:window]) [project check:self];
}
- (BOOL)canProject:(NSString *)action {
    if (connections || proposal || [LMReview activeIn:window]) return NO;
    if ([action isEqual:@"project.link"]) return ![[LMLoad loadsIn:window] count];
    if ([action isEqual:@"project.status"]) return YES;
    if ([action isEqual:@"project.review"]) return ![canvas annotationsHidden] && [contents([self note]) count]>0;
    if ([action isEqual:@"project.accept"]) return ![project checking] && [project reviewed]!=nil;
    return [[project sources] count]>0;
}

- (void)linkedProjectSource:(LMLoad *)load {
    if ([load isStopped] || LNLocked()) return;
    NSDictionary *request=[load context];
    if (![[request objectForKey:@"revision"] isEqual:[[self note] objectForKey:@"revision"]] ||
        connections || proposal || [LMReview activeIn:window]) {
        [self message:@"The note changed. Choose Link File or Folder again."];
        return;
    }
    if (![load result]) { [self message:[load failureMessage]]; return; }
    NSArray *links=LNProjectLink([project sources],[load path],[request objectForKey:@"ids"],[load result]);
    if (!links) { [self message:@"This source is already linked here."]; return; }
    [self edit:LNChange(library,current,@"project",links) select:current];
    [self message:@"Source linked privately. Open Project Sources to check it."];
}
- (void)linkProjectSource {
    if ([[project sources] count]>=LNProjectSourceLimit) {
        [self message:@"Unlink a source before adding another."]; return;
    }
    NSArray *ids=[canvas selectedIDs];
    NSDictionary *request=[NSDictionary dictionaryWithObjectsAndKeys:
        [[self note] objectForKey:@"revision"],@"revision",ids,@"ids",nil];
    NSOpenPanel *panel=[NSOpenPanel openPanel];
    [panel setTitle:[ids count] ? @"Link File or Folder to Selection" : @"Link File or Folder to Note"];
    [panel setPrompt:@"Link"];
    [panel setCanChooseFiles:YES]; [panel setCanChooseDirectories:YES];
    [panel setAllowsMultipleSelection:NO]; [panel setAllowedFileTypes:nil];
    if ([panel runModal]!=NSOKButton || LNLocked()) return;
    NSString *path=[[panel filenames] firstObject];
    if (path) [LMLoad open:path work:LNProjectProbe context:request in:window
        target:self action:@selector(linkedProjectSource:)];
}

- (void)answeredProject:(LMReview *)sheet {
    NSDictionary *snapshot=[projectReview autorelease]; projectReview=nil;
    if (![sheet confirmed] && ![sheet choseAlternative]) return;
    if (LNLocked() || proposal || ![[snapshot objectForKey:@"note"] isEqual:[self note]]) {
        [self message:@"The note changed. Open Project Sources again."]; return;
    }
    NSString *action=[snapshot objectForKey:@"action"];
    NSArray *ids=[snapshot objectForKey:@"ids"];
    if ([action isEqual:@"project.status"]) {
        if ([sheet choseAlternative]) ids=[LNProjectDecisions([self note]) valueForKey:@"id"];
        if (![ids count]) { [self linkProjectSource]; return; }
        [workspace showDetail];
        [workspace setTool:@"select"]; [canvas setTool:@"select"];
        [canvas selectIDs:ids]; [canvas zoomToSelection:nil];
        [window makeFirstResponder:canvas];
    } else if ([action isEqual:@"project.review"]) {
        NSArray *selected=LNKeep(library,current,ids);
        if (selected!=library) LNAskInk([selected firstObject],[self note],[sheet document],self);
    } else if ([action isEqual:@"project.accept"]) {
        [self edit:LNChange(library,current,@"project",[snapshot objectForKey:@"reviewed"]) select:current];
    } else if ([action isEqual:@"project.remove"]) {
        LMChoice *choice=(LMChoice *)[(LMFormSheet *)sheet controlForKey:@"source"];
        NSUInteger index=[choice indexOfSelectedItem];
        NSMutableArray *links=[[[project sources] mutableCopy] autorelease];
        if (index>=[links count]) return;
        [links removeObjectAtIndex:index];
        [self edit:LNChange(library,current,@"project",links) select:current];
    }
}
- (void)projectAction:(NSString *)action {
    if (![self canProject:action] || LNLocked() || projectReview) return;
    if ([action isEqual:@"project.link"]) { [self linkProjectSource]; return; }
    if ([action isEqual:@"project.refresh"]) {
        [project check:self];
        [self message:[project checking] ? @"Checking project sources…" : [project status]];
        return;
    }
    CGFloat inset=LMHeaderClass()?LMSizeHeader:0;
    NSDictionary *note=[self note];
    NSMutableDictionary *snapshot=[NSMutableDictionary dictionaryWithObjectsAndKeys:note,@"note",action,@"action",nil];
    LMReview *sheet=nil;
    if ([action isEqual:@"project.remove"]) {
        LMFormSheet *form=[LMFormSheet presentFormIn:window header:inset title:@"Unlink Source"
            explanation:@"The original file or folder and all your notes will stay in place."
            confirm:@"Unlink" target:self action:@selector(answeredProject:)];
        LMChoice *choice=[[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
        NSMutableArray *paths=[NSMutableArray array];
        NSArray *visible=LNVisibleArtwork(note);
        for (NSDictionary *source in [project sources]) {
            NSString *path=[source objectForKey:@"path"], *number=LMFormatInteger([paths count]+1);
            [choice addItemWithTitle:[NSString stringWithFormat:@"%@ · %@",number,[path lastPathComponent]]];
            [paths addObject:[NSString stringWithFormat:@"%@ · %@ — %@",number,path,LNProjectScope(source,visible)]];
        }
        [form addControl:@"source" label:@"Source" control:choice help:[paths componentsJoinedByString:@"\n"]];
        [form requireExplicitConfirmation];
        sheet=form;
    } else if ([action isEqual:@"project.review"]) {
        NSArray *selected=[canvas selectedIDs], *ids=LNProjectReviewIDs(note,selected);
        if (![ids count]) { [self message:@"Show a layer with content to review."]; return; }
        NSString *scope=[selected count] ? @"your selection" : @"this note’s visible layers";
        [snapshot setObject:ids forKey:@"ids"];
        NSString *hint=[NSString stringWithFormat:@"Open an unsent draft with a picture of %@ and the question below. "
            "Links appear as placeholders. Source paths and files stay private. Attach a folder separately in Assistant.",scope];
        sheet=[LMReview presentIn:window header:inset title:@"Review with Assistant" explanation:hint
            confirm:@"Open Assistant" target:self action:@selector(answeredProject:)];
        [sheet setDocument:LNProjectPrompt()];
    } else if ([action isEqual:@"project.accept"]) {
        [snapshot setObject:[project reviewed] forKey:@"reviewed"];
        sheet=[LMReview presentIn:window header:inset title:@"Mark changes reviewed?"
            explanation:@"Compare against the changed and replaced sources below from now on. Missing and unavailable sources keep their previous versions."
            confirm:@"Mark Reviewed" target:self action:@selector(answeredProject:)];
        [sheet setDocument:[project report:library]];
    } else {
        LNProject *page=project ?: [[[LNProject alloc] initWithNote:note] autorelease];
        NSArray *ids=[page affectedIDs:note];
        [snapshot setObject:ids forKey:@"ids"];
        NSString *hint=[page checking] ? @"Checking sources. Reopen this report for the latest results." :
            project ? @"Changes since your last review may affect linked items. Use Check Sources to refresh." :
            @"Link a local file or folder to the selection or the whole note. Notes checks for changes when you return.";
        sheet=[LMReview presentIn:window header:inset title:@"Project Sources" explanation:hint
            confirm:[ids count] ? @"Show Affected Items" : @"Link Source…" target:self action:@selector(answeredProject:)];
        [sheet setDocument:[page report:library]];
        [sheet setDismissTitle:@"Done"];
        if ([LNProjectDecisions(note) count]) [sheet offerAlternative:@"Show Tasks"];
    }
    [sheet setConstructive:YES];
    if (sheet) projectReview=[snapshot copy];
}
