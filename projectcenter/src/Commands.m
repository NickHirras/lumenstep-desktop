// SPDX-License-Identifier: GPL-2.0-or-later
#import "Core.h"

@interface NSObject (LPCUpstreamMenu)
- (void)showPrefWindow:(id)sender;
- (void)showInfoPanel:(id)sender;
- (void)showLogPanel:(id)sender;
- (void)show:(NSRect)builderFrame;
@end

// The Wayland backend reports Ctrl+Shift+F as "f" plus the Shift flag, while
// GNUstep menus match Shift by the uppercase key. Give the menu what it expects.
@interface LPCMainMenu : NSMenu
@end
@implementation LPCMainMenu
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    NSString *key=[event type]==NSKeyDown ? [event charactersIgnoringModifiers] : nil;
    NSInteger zoomKey=key ? LMZoomKey(event) : LMZoomNoKey;
    if (zoomKey>=-1 && zoomKey<=1) {
        LPCWorkspace *space=[LPCWorkspace current];
        NSWindow *window=[NSApp keyWindow];
        if (space && window==[space window] && !LPCReviewing(window) && ![window attachedSheet]) {
            NSTextView *view=[space textView];
            if (view && [window firstResponder]==view) {
                LPCZoomEditor(view,zoomKey);
                return YES;
            }
            if (zoomKey==0) {
                [space toggleSidebar:self];
                return YES;
            }
            return NO;
        }
    }
    if (([event modifierFlags]&(NSCommandKeyMask|NSShiftKeyMask))==(NSCommandKeyMask|NSShiftKeyMask) &&
        [key length]==1 && ![key isEqual:[key uppercaseString]])
        event=[NSEvent keyEventWithType:NSKeyDown location:[event locationInWindow] modifierFlags:[event modifierFlags]
            timestamp:[event timestamp] windowNumber:[event windowNumber] context:[event context]
            characters:[key uppercaseString] charactersIgnoringModifiers:[key uppercaseString]
            isARepeat:[event isARepeat] keyCode:[event keyCode]];
    return [super performKeyEquivalent:event];
}
@end

@implementation LPCCommands

+ (LPCCommands *)shared {
    static LPCCommands *one;
    if (!one) one=[self new];
    return one;
}

- (NSMenu *)submenu:(NSString *)title in:(NSMenu *)menu {
    NSMenu *child=[[[NSMenu alloc] initWithTitle:title] autorelease];
    [menu setSubmenu:child forItem:[menu addItemWithTitle:title action:NULL keyEquivalent:@""]];
    return child;
}
- (NSMenuItem *)add:(NSString *)title to:(NSMenu *)menu action:(SEL)action key:(NSString *)key target:(id)target {
    NSMenuItem *item=(NSMenuItem *)[menu addItemWithTitle:title action:action keyEquivalent:key];
    [item setTarget:target];
    return item;
}

- (void)install {
    id classic=LPCMenuController();
    NSMenu *main=[[[LPCMainMenu alloc] initWithTitle:@"ProjectCenter"] autorelease], *m;

    m=[self submenu:@"ProjectCenter" in:main];
    [self add:@"About ProjectCenter" to:m action:@selector(showInfoPanel:) key:@"" target:classic];
    [self add:@"Preferences…" to:m action:@selector(showPrefWindow:) key:@"," target:classic];
    [m addItem:[NSMenuItem separatorItem]];
    [self add:@"Welcome" to:m action:@selector(showWelcome:) key:@"" target:self];
    [self add:@"Activity Log" to:m action:@selector(showLogPanel:) key:@"" target:classic];
    [m addItem:[NSMenuItem separatorItem]];
    [self add:@"Quit" to:m action:@selector(terminate:) key:@"q" target:NSApp];

    m=[self submenu:@"File" in:main];
    [self add:@"New Project…" to:m action:@selector(newProject:) key:@"N" target:self];
    [self add:@"New Visual App…" to:m action:@selector(newVisual:) key:@"" target:self];
    [self add:@"Open Project…" to:m action:@selector(openProject:) key:@"o" target:self];
    [self add:@"Open Sample Project" to:m action:@selector(openSample:) key:@"" target:self];
    [m addItem:[NSMenuItem separatorItem]];
    [self add:@"New File…" to:m action:@selector(fileNew:) key:@"n" target:classic];
    [self add:@"Open File…" to:m action:@selector(fileOpen:) key:@"O" target:classic];
    [m addItem:[NSMenuItem separatorItem]];
    [self add:@"Save" to:m action:@selector(save:) key:@"s" target:self];
    [self add:@"Save All" to:m action:@selector(saveAll:) key:@"S" target:self];
    [self add:@"Save As…" to:m action:@selector(fileSaveAs:) key:@"" target:classic];
    [self add:@"Revert to Saved" to:m action:@selector(fileRevertToSaved:) key:@"" target:classic];
    [self add:@"Rename…" to:m action:@selector(fileRename:) key:@"" target:classic];
    [m addItem:[NSMenuItem separatorItem]];
    [self add:@"Close Tab" to:m action:@selector(closeTab:) key:@"w" target:self];

    m=[self submenu:@"Edit" in:main];
    [self add:@"Undo" to:m action:@selector(undoEdit:) key:@"z" target:self];
    [self add:@"Redo" to:m action:@selector(redoEdit:) key:@"Z" target:self];
    [m addItem:[NSMenuItem separatorItem]];
    [self add:@"Cut" to:m action:@selector(cut:) key:@"x" target:nil];
    [self add:@"Copy" to:m action:@selector(copy:) key:@"c" target:nil];
    [self add:@"Paste" to:m action:@selector(paste:) key:@"v" target:nil];
    [self add:@"Select All" to:m action:@selector(selectAll:) key:@"a" target:nil];
    [m addItem:[NSMenuItem separatorItem]];
    [self add:@"Find…" to:m action:@selector(find:) key:@"f" target:self];
    [self add:@"Find Next" to:m action:@selector(findNext:) key:@"g" target:self];
    [self add:@"Find Previous" to:m action:@selector(findPrevious:) key:@"G" target:self];
    [self add:@"Find in Project…" to:m action:@selector(findInProject:) key:@"F" target:self];
    [m addItem:[NSMenuItem separatorItem]];
    [self add:@"Toggle Comment" to:m action:@selector(toggleComment:) key:@"/" target:nil];

    m=[self submenu:@"View" in:main];
    [self add:@"Toggle Sidebar" to:m action:@selector(toggleSidebar:) key:@"" target:self];
    [self add:@"Reset Sidebar" to:m action:@selector(resetSidebar:) key:@"" target:self];
    [m addItem:[NSMenuItem separatorItem]];
    [[self add:@"Zoom In" to:m action:@selector(zoomSource:) key:@"+" target:self] setTag:1];
    [[self add:@"Zoom Out" to:m action:@selector(zoomSource:) key:@"-" target:self] setTag:-1];
    [[self add:@"Actual Size" to:m action:@selector(zoomSource:) key:@"0" target:self] setTag:0];
    [m addItem:[NSMenuItem separatorItem]];
    [self add:@"Show or Hide Lower Panel" to:m action:@selector(togglePanel:) key:@"j" target:self];
    [self add:@"Filter Files" to:m action:@selector(filterFiles:) key:@"p" target:self];
    [m addItem:[NSMenuItem separatorItem]];
    NSArray *panels=[NSArray arrayWithObjects:@"Issues",@"Build Log",@"Output",@"Search Results",nil];
    for (NSUInteger i=0; i<[panels count]; i++)
        [[self add:[panels objectAtIndex:i] to:m action:@selector(showPanel:)
            key:[NSString stringWithFormat:@"%lu",(unsigned long)i+1] target:self] setTag:i];
    [m addItem:[NSMenuItem separatorItem]];
    [self add:@"Next Tab" to:m action:@selector(nextTab:) key:@"]" target:self];
    [self add:@"Previous Tab" to:m action:@selector(previousTab:) key:@"[" target:self];
    [self add:@"Move Tab Left" to:m action:@selector(moveTabLeft:) key:@"" target:self];
    [self add:@"Move Tab Right" to:m action:@selector(moveTabRight:) key:@"" target:self];
    [self add:@"Go to Line…" to:m action:@selector(performGoToLinePanelAction:) key:@"l" target:nil];
    [self add:@"Switch Header and Source" to:m action:@selector(switchCounterpart:) key:@"e" target:self];

    m=[self submenu:@"Project" in:main];
    [self add:@"Run" to:m action:@selector(run:) key:@"r" target:self];
    [self add:@"Design in Interface Builder" to:m action:@selector(design:) key:@"D" target:self];
    [self add:@"Build" to:m action:@selector(build:) key:@"b" target:self];
    [self add:@"Stop" to:m action:@selector(stop:) key:@"." target:self];
    [self add:@"Clean" to:m action:@selector(clean:) key:@"K" target:self];
    [self add:@"Debug" to:m action:@selector(debug:) key:@"" target:self];
    [m addItem:[NSMenuItem separatorItem]];
    [self add:@"Add Files…" to:m action:@selector(projectAddFiles:) key:@"" target:classic];
    [self add:@"Remove Files…" to:m action:@selector(projectRemoveFiles:) key:@"" target:classic];
    [self add:@"New Subproject…" to:m action:@selector(subprojectNew:) key:@"" target:classic];
    [self add:@"Add Subproject…" to:m action:@selector(subprojectAdd:) key:@"" target:classic];
    [m addItem:[NSMenuItem separatorItem]];
    [self add:@"Build Options…" to:m action:@selector(buildOptions:) key:@"" target:self];
    [self add:@"Project Settings…" to:m action:@selector(projectSettings:) key:@"i" target:self];
    [self add:@"Save Project" to:m action:@selector(projectSave:) key:@"" target:classic];

    m=[self submenu:@"Window" in:main];
    [self add:@"Minimize" to:m action:@selector(performMiniaturize:) key:@"m" target:nil];
    [self add:@"Close Window" to:m action:@selector(closeWindow:) key:@"W" target:self];

    [NSApp setMainMenu:main];
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    SEL action=[item action];
    if (LPCReviewing([NSApp keyWindow])) return NO;
    LPCWorkspace *space=[LPCWorkspace current];
    if (sel_isEqual(action,@selector(showWelcome:)) || sel_isEqual(action,@selector(newProject:)) || sel_isEqual(action,@selector(openProject:)) ||
        sel_isEqual(action,@selector(openSample:))) return YES;
    if (sel_isEqual(action,@selector(undoEdit:))) return [[self undoManager] canUndo];
    if (sel_isEqual(action,@selector(redoEdit:))) return [[self undoManager] canRedo];
    if (sel_isEqual(action,@selector(newVisual:))) return LPCCanOpenGorm(@"MainMenu.gorm");
    if (sel_isEqual(action,@selector(closeTab:)) || sel_isEqual(action,@selector(closeWindow:))) {
        if (sel_isEqual(action,@selector(closeTab:)))
            [item setTitle:[NSApp keyWindow]==[space window] && [[space files] count]>1 ? @"Close Tab" : @"Close"];
        return ([[NSApp keyWindow] styleMask] & NSClosableWindowMask)!=0;
    }
    if (!space || [NSApp keyWindow]!=[space window]) return NO;
    if (sel_isEqual(action,@selector(zoomSource:))) return [space textView]!=nil;
    if (sel_isEqual(action,@selector(design:))) return [space designPath]!=nil;
    BOOL busy=[space phase]==PhaseBuilding || [space phase]==PhaseCleaning;
    if (sel_isEqual(action,@selector(run:))) return !busy && [space phase]!=PhaseDebugging && [[space project] isExecutable];
    if (sel_isEqual(action,@selector(debug:))) return ([space phase]==PhaseIdle || [space phase]==PhaseDebugging) && [[space project] isExecutable];
    if (sel_isEqual(action,@selector(build:)) || sel_isEqual(action,@selector(clean:))) return [space phase]==PhaseIdle;
    if (sel_isEqual(action,@selector(stop:))) return [space phase]!=PhaseIdle;
    if (sel_isEqual(action,@selector(save:))) return [[space editor] isEdited];
    if (sel_isEqual(action,@selector(saveAll:))) return [[[space project] projectEditor] hasModifiedFiles];
    if (sel_isEqual(action,@selector(nextTab:)) || sel_isEqual(action,@selector(previousTab:))) return [[space files] count]>1;
    if (sel_isEqual(action,@selector(moveTabLeft:))) {
        NSUInteger idx = [[space files] indexOfObject:[space activePath] ?: @""];
        return idx != NSNotFound && idx > 0;
    }
    if (sel_isEqual(action,@selector(moveTabRight:))) {
        NSArray *f = [space files];
        NSUInteger idx = [f indexOfObject:[space activePath] ?: @""];
        return idx != NSNotFound && idx + 1 < [f count];
    }
    if (sel_isEqual(action,@selector(find:)) || sel_isEqual(action,@selector(findNext:)) || sel_isEqual(action,@selector(findPrevious:))) return [space textView]!=nil;
    if (sel_isEqual(action,@selector(switchCounterpart:))) return [self counterpart]!=nil;
    return YES;
}

- (NSUndoManager *)undoManager {
    NSWindow *window=[NSApp keyWindow];
    return [[window firstResponder] undoManager] ?: [window undoManager];
}
- (void)undoEdit:(id)sender { [[self undoManager] undo]; }
- (void)redoEdit:(id)sender { [[self undoManager] redo]; }

- (void)showWelcome:(id)sender { [LPCWelcome show]; }
- (void)newVisual:(id)sender { [LPCNewProject showVisual]; }
- (void)design:(id)sender { [[LPCWorkspace current] design:sender]; }
- (void)newProject:(id)sender { [LPCNewProject show]; }
- (void)openProject:(id)sender { [LPCManager() openProject]; if ([[LPCManager() loadedProjects] count]) [LPCWelcome hide]; }
- (void)openSample:(id)sender { [LPCWelcome openSample]; }

- (void)save:(id)sender { [LPCManager() saveFile]; }
- (void)saveAll:(id)sender { [[[[LPCWorkspace current] project] projectEditor] saveAllFiles]; }
- (void)closeWindow:(id)sender { [[NSApp keyWindow] performClose:sender]; }
- (void)closeTab:(id)sender {
    LPCWorkspace *space=[LPCWorkspace current];
    if ([NSApp keyWindow]!=[space window] || [[space files] count]<=1) [self closeWindow:sender];
    else if ([space activePath]) [space closePath:[[[space activePath] copy] autorelease]];
}
- (void)step:(NSInteger)offset {
    LPCWorkspace *space=[LPCWorkspace current];
    NSArray *files=[space files];
    NSUInteger index=[files indexOfObject:[space activePath]];
    if (index!=NSNotFound) [space activatePath:[files objectAtIndex:(index+offset+[files count])%[files count]]];
}
- (void)nextTab:(id)sender { [self step:1]; }
- (void)previousTab:(id)sender { [self step:-1]; }
- (void)moveTabLeft:(id)sender {
    (void)sender;
    LPCWorkspace *space=[LPCWorkspace current];
    NSString *cur=[space activePath];
    NSUInteger idx=[[space files] indexOfObject:cur ?: @""];
    if (cur && idx!=NSNotFound && idx>0) [space moveFile:cur toIndex:idx-1];
}
- (void)moveTabRight:(id)sender {
    (void)sender;
    LPCWorkspace *space=[LPCWorkspace current];
    NSString *cur=[space activePath];
    NSArray *f=[space files];
    NSUInteger idx=[f indexOfObject:cur ?: @""];
    if (cur && idx!=NSNotFound && idx+1<[f count]) [space moveFile:cur toIndex:idx+1];
}

- (NSString *)counterpart {
    NSString *path=[[LPCWorkspace current] activePath], *extension=[path pathExtension];
    NSArray *others=[extension isEqual:@"h"] ? [NSArray arrayWithObjects:@"m",@"mm",@"c",nil] :
        [NSArray arrayWithObjects:@"h",nil];
    for (NSString *other in others) {
        NSString *file=[[path stringByDeletingPathExtension] stringByAppendingPathExtension:other];
        if (![other isEqual:extension] && [[NSFileManager defaultManager] fileExistsAtPath:file]) return file;
    }
    return nil;
}
- (void)switchCounterpart:(id)sender {
    NSString *file=[self counterpart];
    if (file) [[LPCWorkspace current] openPath:file line:0 column:0];
}

- (void)find:(id)sender { [[LPCWorkspace current] showFind:sender]; }
- (void)findNext:(id)sender { [[[LPCWorkspace current] findBar] findNext:sender]; }
- (void)findPrevious:(id)sender { [[[LPCWorkspace current] findBar] findPrevious:sender]; }
- (void)findInProject:(id)sender { [[LPCWorkspace current] openSearch:sender]; }
- (void)projectSettings:(id)sender { [[LPCWorkspace current] openProjectSettings:sender]; }
- (void)filterFiles:(id)sender { [[LPCWorkspace current] focusSidebar]; }
- (void)toggleSidebar:(id)sender { [[LPCWorkspace current] toggleSidebar:sender]; }
- (void)zoomSource:(id)sender { LPCZoomEditor([[LPCWorkspace current] textView],[sender tag]); }
- (void)resetSidebar:(id)sender { [[LPCWorkspace current] resetSidebar:sender]; }
- (void)togglePanel:(id)sender { [[LPCWorkspace current] togglePanel:sender]; }
- (void)showPanel:(id)sender { [[LPCWorkspace current] showPanelTab:[sender tag]]; }

- (void)run:(id)sender { [[LPCWorkspace current] run:sender]; }
- (void)build:(id)sender { [[LPCWorkspace current] build:sender]; }
- (void)clean:(id)sender { [[LPCWorkspace current] clean:sender]; }
- (void)stop:(id)sender { [[LPCWorkspace current] stop:sender]; }
- (void)debug:(id)sender { [[LPCWorkspace current] debug:sender]; }
- (void)buildOptions:(id)sender {
    PCProjectBuilder *builder=[[[LPCWorkspace current] project] projectBuilder];
    [builder componentView];
    [LPCGet(builder,"buildOptions") show:[[[LPCWorkspace current] window] frame]];
}
@end
