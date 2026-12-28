// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNWorkspace.h"
#import "LNCanvas.h"
#import "LNControl.h"
#import "LNLibrary.h"
#import "LNJobs.h"
#import "../kit/LumenUtility.inc"
#import "../kit/LumenMenu.h"
#import "../kit/LumenFormats.h"
#import "../kit/LumenKit.h"
#include <signal.h>
#include <unistd.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <sys/file.h>

static NSString *keyOf(NSDictionary *note) { return [note objectForKey:@"id"]; }
static NSArray *contents(NSDictionary *note) { return [note objectForKey:@"objects"]; }
static NSDictionary *success(void) {
    return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
}
static BOOL isRead(NSString *action) {
    return [action isEqual:@"list"] || [action isEqual:@"read"] || [action isEqual:@"search"];
}
static BOOL accessible(NSDictionary *note, NSDictionary *request) {
    return note && ![note objectForKey:@"trash"] &&
        (![[request objectForKey:@"agent"] boolValue] || [[note objectForKey:@"shared"] boolValue]);
}
static BOOL drawingOption(NSString *action) {
    for (NSUInteger i=0; i<sizeof(optionIDs)/sizeof(*optionIDs); i++)
        if ([action isEqual:optionIDs[i]]) return YES;
    return NO;
}
@interface LNApp : NSObject <LNCanvasDelegate> {
    LMDocumentWindow *window;
    LNWorkspace *workspace;
    LNCanvas *canvas;
    NSArray *library, *proposal;
    NSString *current, *proposalRevision, *draftTitle;
    LNWriter *writer;
    NSMutableArray *past, *future;
    NSMutableDictionary *viewports;
    BOOL finger, saveFailed;
    CGFloat strokeWidth;
}
- (NSDictionary *)handleRequest:(NSDictionary *)request;
- (void)workspaceAction:(NSString *)action value:(NSString *)value;
@end

@implementation LNApp
- (NSDictionary *)note { return LNFind(library,current); }
- (void)message:(NSString *)text { [workspace showMessage:text]; }
- (void)jobMessage:(NSString *)text { [self message:text]; }
- (void)saveStatus:(NSNumber *)ok {
    saveFailed = ![ok boolValue];
    [self message:saveFailed ? @"Couldn’t save. Check free space, then choose Note → Retry Save." : nil];
}
- (void)clearProposal {
    [proposal release]; proposal=nil;
    [proposalRevision release]; proposalRevision=nil;
    [draftTitle release]; draftTitle=nil;
    [workspace showProposal:nil];
    [canvas showProposedObjects:nil];
}
- (void)refresh {
    [workspace updateNotes:LNVisible(library) current:current];
    [workspace setCanUndo:[past count]>0 redo:[future count]>0];
    [workspace setHasSelection:[[canvas selectedIDs] count]>0];
}
- (void)display:(NSString *)key reset:(BOOL)reset {
    NSString *copy = [key copy];
    BOOL changed = ![current isEqual:copy];
    if (changed && current) [viewports setObject:[canvas viewport] forKey:current];
    [current release]; current=copy;
    if (changed) {
        [[NSUserDefaults standardUserDefaults] setObject:current forKey:@"CurrentNote"];
        [canvas selectIDs:[NSArray array]];
        [canvas resetViewport];
    }
    NSDictionary *note = [self note];
    [canvas showObjects:contents(note) paper:[note objectForKey:@"paper"]];
    [self refresh];
    if (changed && [viewports objectForKey:current]) [canvas restoreViewport:[viewports objectForKey:current]];
    else if (reset && [note objectForKey:@"source"]) [canvas revealContents];
}
- (void)open:(NSString *)key {
    if (![key isEqual:current]) {
        [canvas finishEditing];
        [self clearProposal];
        [self display:key reset:YES];
    }
}
- (NSArray *)state { return [NSArray arrayWithObjects:library,current,nil]; }
- (void)install:(NSArray *)next select:(NSString *)key {
    BOOL invalid = proposal && ![proposalRevision isEqual:[LNFind(next,current) objectForKey:@"revision"]];
    if (invalid || ![key isEqual:current]) [self clearProposal];
    [next retain]; [library release]; library=next;
    [writer save:library];
    [self display:key reset:![key isEqual:current]];
    if (invalid) [self message:@"The note changed. Ask for a fresh proposal."];
}
- (void)edit:(NSArray *)next select:(NSString *)key {
    if (next==library) return;
    [past addObject:[self state]];
    if ([past count]>100) [past removeObjectAtIndex:0];
    [future removeAllObjects];
    [self install:next select:key];
}
- (void)restoreFrom:(NSMutableArray *)from to:(NSMutableArray *)to {
    [canvas finishEditing];
    if (![from count]) return;
    [to addObject:[self state]];
    NSArray *state = [[[from lastObject] retain] autorelease];
    [from removeLastObject];
    [self install:LNReissue([state objectAtIndex:0],library) select:[state objectAtIndex:1]];
}
- (void)undo:(id)sender { [self restoreFrom:past to:future]; }
- (void)redo:(id)sender { [self restoreFrom:future to:past]; }
- (void)canvasSelectionChanged:(LNCanvas *)view { [workspace setHasSelection:[[view selectedIDs] count]>0]; }
- (void)canvas:(LNCanvas *)view replaceObjects:(NSArray *)objects {
    [self edit:LNEdit(library,current,objects) select:current];
}
- (void)accept {
    [canvas finishEditing];
    if (!proposal || LNLocked()) return;
    if (![proposalRevision isEqual:[[self note] objectForKey:@"revision"]]) {
        [self clearProposal]; [self message:@"That version changed. Ask for a fresh proposal."]; return;
    }
    NSArray *additions = [[proposal retain] autorelease];
    NSString *title = [[draftTitle retain] autorelease];
    [self clearProposal];
    if (title) {
        NSDictionary *note = LNBlank(title,[NSArray array]);
        NSArray *newLibrary = [[NSArray arrayWithObject:note] arrayByAddingObjectsFromArray:library];
        [self edit:LNEdit(newLibrary,keyOf(note),additions) select:keyOf(note)];
    } else {
        [self edit:LNEdit(library,current,[contents([self note]) arrayByAddingObjectsFromArray:additions]) select:current];
    }
    [canvas setTool:@"select"]; [workspace setTool:@"select"];
    [canvas selectIDs:[additions valueForKey:@"id"]];
    [canvas revealContents];
}
- (void)workspaceAction:(NSString *)action value:(NSString *)value {
    // Finishing the field editor can itself commit a revision.
    NSString *arg = [[value copy] autorelease];
    if ([action isEqual:@"open"]) { [self open:arg]; return; }
    [canvas finishEditing];
    if (!saveFailed) [self message:nil];
    if ([action isEqual:@"new"]) {
        NSDictionary *blank = LNBlank(@"Untitled", [arg length] ? [NSArray arrayWithObject:arg] : [NSArray array]);
        [self edit:[[NSArray arrayWithObject:blank] arrayByAddingObjectsFromArray:library] select:keyOf(blank)];
        [workspace showDetail]; [window makeFirstResponder:canvas];
    } else if ([action isEqual:@"title"] || [action isEqual:@"paper"]) {
        if ([arg length] && ![[[self note] objectForKey:action] isEqual:arg])
            [self edit:LNChange(library,current,action,arg) select:current];
    } else if ([action isEqual:@"collection"] || [action isEqual:@"unfile"]) {
        NSArray *old = [[self note] objectForKey:@"collections"];
        NSMutableArray *names = [NSMutableArray arrayWithArray:old];
        [names removeObject:arg];
        if ([action isEqual:@"collection"] && [arg length]) [names addObject:arg];
        if (![names isEqual:old]) [self edit:LNChange(library,current,@"collections",names) select:current];
    } else if ([action isEqual:@"share"]) {
        [self install:LNChange(library,current,@"shared",[NSNumber numberWithBool:[arg boolValue]]) select:current];
    } else if ([action isEqual:@"keep"]) {
        NSArray *next = LNKeep(library,current,[canvas selectedIDs]);
        if (next!=library) {
            [self edit:next select:keyOf([next firstObject])];
            [workspace showDetail];
            NSDictionary *source = LNFind(library,[[self note] objectForKey:@"source"]);
            [self message:[[source objectForKey:@"shared"] boolValue] ?
                @"Edits here also appear in the original, which agents can read." :
                @"Edits here also change the original. Use Note → Show Original to return."];
        }
    } else if ([action isEqual:@"ask"] || [action isEqual:@"wireframe"]) {
        NSArray *selection = LNKeep(library,current,[canvas selectedIDs]);
        if (selection!=library) LNShareSelection([selection firstObject],[action isEqual:@"wireframe"],self);
        else [self message:@"Select part of the note first."];
    } else if ([action isEqual:@"tool"]) {
        [canvas setTool:arg]; [workspace setTool:arg]; [window makeFirstResponder:canvas];
    } else if ([action isEqual:@"stencil"]) {
        [canvas setTool:@"select"]; [workspace setTool:@"select"];
        [window makeFirstResponder:canvas];
        [canvas insertStencil:arg];
    } else if ([action isEqual:@"smoothing"]) {
        [canvas setSmoothing:[arg integerValue]];
        [workspace setSmoothing:[canvas smoothing]];
        [[NSUserDefaults standardUserDefaults] setInteger:[canvas smoothing] forKey:@"InkSmoothing"];
    } else if (drawingOption(action)) {
        BOOL enabled = arg ? [arg boolValue] : ![canvas optionEnabled:action];
        [canvas setOption:action enabled:enabled]; [workspace setOption:action enabled:enabled];
        [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:[@"Drawing." stringByAppendingString:action]];
    } else if ([action isEqual:@"color"]) {
        [canvas setInkColor:[arg length] ? arg : nil]; [workspace setInkColor:arg];
    } else if ([action isEqual:@"width"]) {
        strokeWidth=[arg doubleValue]; [canvas setInkWidth:strokeWidth]; [workspace setInkWidth:strokeWidth];
    } else if ([action isEqual:@"undo"]) [self undo:nil];
    else if ([action isEqual:@"redo"]) [self redo:nil];
    else if ([action isEqual:@"accept"]) [self accept];
    else if ([action isEqual:@"dismiss"]) [self clearProposal];
}
- (void)trash {
    [canvas finishEditing];
    NSArray *next = LNChange(library,current,@"trash",[[NSDate date] description]);
    NSArray *visible = LNVisible(next);
    if (![visible count]) {
        NSDictionary *blank = LNBlank(@"Untitled",[NSArray array]);
        next = [[NSArray arrayWithObject:blank] arrayByAddingObjectsFromArray:next];
        visible = LNVisible(next);
    }
    [self edit:next select:keyOf([visible firstObject])];
    [self message:@"Moved to Trash. Choose Note → Restore from Trash to bring it back."];
}
- (void)restoreTrash {
    NSString *latest = nil;
    NSDictionary *found = nil;
    for (NSDictionary *n in library) if ([n objectForKey:@"trash"] &&
        (!latest || [(NSString *)[n objectForKey:@"trash"] compare:latest]==NSOrderedDescending)) {
        latest=[n objectForKey:@"trash"]; found=n;
    }
    if (!found) { [self message:@"Trash is empty."]; return; }
    NSMutableArray *next = [NSMutableArray arrayWithArray:library];
    NSMutableDictionary *restored = [NSMutableDictionary dictionaryWithDictionary:found];
    [restored removeObjectForKey:@"trash"];
    [restored setObject:LNID() forKey:@"revision"];
    [restored setObject:[NSNumber numberWithBool:NO] forKey:@"shared"];
    [next replaceObjectAtIndex:[next indexOfObjectIdenticalTo:found] withObject:restored];
    [self edit:next select:keyOf(restored)];
}
- (void)command:(NSMenuItem *)sender {
    NSString *action=[sender representedObject];
    [canvas finishEditing];
    if ([action isEqual:@"focus"]) [workspace toggleFocus];
    else if ([action isEqual:@"sidebar"]) [workspace toggleSidebar];
    else if ([action isEqual:@"resetSidebar"]) [workspace resetSidebar];
    else if ([action isEqual:@"search"]) [workspace focusSearch];
    else if ([action isEqual:@"back"]) [workspace goBack];
    else if ([action isEqual:@"refine"]) [canvas refineSelection:nil];
    else if ([action isEqual:@"restoreInk"]) [canvas restoreInk:nil];
    else if ([action isEqual:@"zoomSelection"]) [canvas zoomToSelection:nil];
    else if ([action isEqual:@"nextHeading"] || [action isEqual:@"previousHeading"]) {
        if (![canvas visitHeadingForward:[action isEqual:@"nextHeading"]])
            [self message:@"To mark a heading, underline handwriting and hold the tip still."];
        else {
            [canvas setTool:@"select"]; [workspace setTool:@"select"];
            [window makeFirstResponder:canvas];
        }
    }
    else if ([action hasPrefix:@"arrange."]) [canvas arrangeSelection:[action substringFromIndex:8]];
    else if ([action hasPrefix:@"stencil."]) [self workspaceAction:@"stencil" value:[action substringFromIndex:8]];
    else if ([action hasPrefix:@"smoothing."]) [self workspaceAction:@"smoothing" value:[action substringFromIndex:10]];
    else if ([action isEqual:@"trash"]) [self trash];
    else if ([action isEqual:@"restore"]) [self restoreTrash];
    else if ([action isEqual:@"retry"]) [writer save:library];
    else if ([action isEqual:@"source"]) {
        NSString *source=[[self note] objectForKey:@"source"];
        if (LNFind(LNVisible(library),source)) {
            NSArray *ids = [contents([self note]) valueForKey:@"id"];
            [self open:source]; [canvas selectIDs:ids]; [canvas revealContents];
        } else [self message:@"The original is in Trash."];
    } else if ([action isEqual:@"finger"]) { finger=!finger; [canvas setFingerDrawing:finger]; }
    else if ([action hasPrefix:@"width."]) [self workspaceAction:@"width" value:[action substringFromIndex:6]];
    else if ([action hasPrefix:@"tool."]) [self workspaceAction:@"tool" value:[action substringFromIndex:5]];
    else if ([action hasPrefix:@"export."]) LNExportNote([self note],[action substringFromIndex:7],window,self);
    else [self workspaceAction:action value:nil];
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    NSString *action=[item representedObject];
    if ([action isEqual:@"restoreInk"]) return [canvas canRestoreInk];
    if ([action isEqual:@"zoomSelection"]) return [[canvas selectedIDs] count]>0;
    if ([action hasPrefix:@"arrange."]) {
        NSUInteger count = [[canvas selectedIDs] count];
        if ([action hasPrefix:@"arrange.distribute"]) return count>=3;
        if ([action isEqual:@"arrange.duplicate"] || [action isEqual:@"arrange.front"] ||
            [action isEqual:@"arrange.back"]) return count>0;
        return count>=2;
    }
    if (drawingOption(action)) [item setState:[canvas optionEnabled:action]?NSOnState:NSOffState];
    if ([action hasPrefix:@"tool."]) [item setState:[[canvas tool] isEqual:[action substringFromIndex:5]]?NSOnState:NSOffState];
    if ([action hasPrefix:@"smoothing."]) [item setState:[canvas smoothing]==[[action substringFromIndex:10] integerValue]?NSOnState:NSOffState];
    if ([action hasPrefix:@"width."]) [item setState:strokeWidth==[[action substringFromIndex:6] doubleValue]?NSOnState:NSOffState];
    if ([action isEqual:@"finger"]) [item setState:finger?NSOnState:NSOffState];
    if ([action isEqual:@"source"]) return [[self note] objectForKey:@"source"]!=nil;
    if ([action isEqual:@"retry"]) return saveFailed;
    if ([action isEqual:@"accept"] || [action isEqual:@"dismiss"]) return proposal!=nil;
    if ([action isEqual:@"keep"] || [action isEqual:@"ask"] || [action isEqual:@"wireframe"] || [action isEqual:@"refine"])
        return [[canvas selectedIDs] count]>0;
    if (sel_isEqual([item action],@selector(undo:))) return [past count]>0;
    if (sel_isEqual([item action],@selector(redo:))) return [future count]>0;
    return YES;
}
- (void)add:(NSMenu *)menu title:(NSString *)title key:(NSString *)key action:(NSString *)action {
    id item = [menu addItemWithTitle:title action:@selector(command:) keyEquivalent:key];
    [item setRepresentedObject:action]; [item setTarget:self];
}
- (void)arrangementCommands:(NSMenu *)menu {
    [self add:menu title:@"Duplicate" key:@"d" action:@"arrange.duplicate"];
    [self add:menu title:@"Bring to Front" key:@"" action:@"arrange.front"];
    [self add:menu title:@"Send to Back" key:@"" action:@"arrange.back"];
    [menu addItem:[NSMenuItem separatorItem]];
    [self add:menu title:@"Align Left" key:@"" action:@"arrange.left"];
    [self add:menu title:@"Align Horizontal Centers" key:@"" action:@"arrange.centerX"];
    [self add:menu title:@"Align Right" key:@"" action:@"arrange.right"];
    [self add:menu title:@"Align Top" key:@"" action:@"arrange.top"];
    [self add:menu title:@"Align Vertical Centers" key:@"" action:@"arrange.centerY"];
    [self add:menu title:@"Align Bottom" key:@"" action:@"arrange.bottom"];
    [menu addItem:[NSMenuItem separatorItem]];
    [self add:menu title:@"Space Evenly Across" key:@"" action:@"arrange.distributeX"];
    [self add:menu title:@"Space Evenly Down" key:@"" action:@"arrange.distributeY"];
}
- (NSMenu *)selectionMenu {
    NSMenu *menu=[[[NSMenu alloc] initWithTitle:@"Selection"] autorelease];
    [self add:menu title:@"Keep Selection as Linked Note" key:@"" action:@"keep"];
    [self add:menu title:@"Zoom to Selection" key:@"" action:@"zoomSelection"];
    [self arrangementCommands:LMSubmenu(menu,@"Arrange")];
    [self add:menu title:@"Refine Selection" key:@"" action:@"refine"];
    if ([canvas canRestoreInk]) [self add:menu title:@"Restore Original Ink" key:@"" action:@"restoreInk"];
    [self add:menu title:@"Ask Assistant About Selection…" key:@"" action:@"ask"];
    [self add:menu title:@"Design in ProjectCenter with Assistant…" key:@"" action:@"wireframe"];
    [menu addItem:[NSMenuItem separatorItem]];
    [[menu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@""] setTarget:canvas];
    [[menu addItemWithTitle:@"Delete" action:@selector(delete:) keyEquivalent:@""] setTarget:canvas];
    return menu;
}
- (void)menus {
    NSMenu *note=LMUtilityMenu(@"Notes",@"Note",YES);
    NSMenu *tools=LMSubmenu([NSApp mainMenu],@"Tools"), *view=LMSubmenu([NSApp mainMenu],@"View");
    [self add:note title:@"New Note" key:@"n" action:@"new"];
    [self add:note title:@"Keep Selection as Linked Note" key:@"k" action:@"keep"];
    [self add:note title:@"Show Original" key:@"" action:@"source"];
    [self add:note title:@"Ask Assistant About Selection…" key:@"" action:@"ask"];
    [self add:note title:@"Design in ProjectCenter with Assistant…" key:@"" action:@"wireframe"];
    [self add:note title:@"Accept Proposal" key:@"" action:@"accept"];
    [self add:note title:@"Dismiss Proposal" key:@"" action:@"dismiss"];
    NSMenu *formats = LMSubmenu(note,@"Export");
    for (NSString *format in [NSArray arrayWithObjects:@"png",@"pdf",@"svg",@"md",@"json",nil])
        [self add:formats title:[([format isEqual:@"md"] ? @"Markdown" : [format uppercaseString])
            stringByAppendingString:@"…"] key:@"" action:[@"export." stringByAppendingString:format]];
    [self add:note title:@"Retry Save" key:@"" action:@"retry"];
    [self add:note title:@"Move to Trash" key:@"" action:@"trash"];
    [self add:note title:@"Restore from Trash" key:@"" action:@"restore"];
    [self add:view title:@"Find Notes…" key:@"f" action:@"search"];
    [self add:view title:@"Toggle Sidebar" key:@"b" action:@"sidebar"];
    [self add:view title:@"Reset Sidebar" key:@"" action:@"resetSidebar"];
    [self add:view title:@"Focus Mode" key:@"." action:@"focus"];
    [self add:view title:@"Back" key:@"[" action:@"back"];
    [[view addItemWithTitle:@"Zoom In" action:@selector(zoomIn:) keyEquivalent:@"+"] setTarget:canvas];
    [[view addItemWithTitle:@"Zoom Out" action:@selector(zoomOut:) keyEquivalent:@"-"] setTarget:canvas];
    [[view addItemWithTitle:@"Fit" action:@selector(zoomToFit:) keyEquivalent:@"0"] setTarget:canvas];
    [[view addItemWithTitle:@"Actual Size" action:@selector(actualSize:) keyEquivalent:@"1"] setTarget:canvas];
    [self add:view title:@"Zoom to Selection" key:@"2" action:@"zoomSelection"];
    [self add:view title:@"Next Underlined Heading" key:@"" action:@"nextHeading"];
    [self add:view title:@"Previous Underlined Heading" key:@"" action:@"previousHeading"];
    for (NSString *name in [NSArray arrayWithObjects:@"pen",@"fountain",@"fineliner",@"pencil",@"highlighter",@"eraser",@"select",@"text",
            @"check",@"rect",@"ellipse",@"diamond",@"line",@"arrow",@"elbow",@"hand",nil]) {
        NSString *title=[name isEqual:@"check"] ? @"Checklist" : [name isEqual:@"rect"] ? @"Rectangle" :
            [name isEqual:@"fountain"] ? @"Fountain Pen" : [name isEqual:@"elbow"] ? @"Elbow Connector" :
            [name isEqual:@"hand"] ? @"Pan" : [name capitalizedString];
        [self add:tools title:title key:@"" action:[@"tool." stringByAppendingString:name]];
    }
    NSMenu *widths=LMSubmenu(tools,@"Stroke Width");
    for (NSUInteger i=0; i<LNWidthCount; i++)
        [self add:widths title:LNWidthNames[i] key:@"" action:[@"width." stringByAppendingString:LNWidths[i]]];
    NSMenu *smooth=LMSubmenu(tools,@"Ink Smoothing");
    for (NSUInteger i=0; i<sizeof(smoothingNames)/sizeof(*smoothingNames); i++)
        [self add:smooth title:smoothingNames[i] key:@"" action:[NSString stringWithFormat:@"smoothing.%lu",(unsigned long)i]];
    NSMenu *drawing=LMSubmenu(tools,@"Drawing Options");
    for (NSUInteger i=0; i<sizeof(optionIDs)/sizeof(*optionIDs); i++)
        [self add:drawing title:optionNames[i] key:@"" action:optionIDs[i]];
    NSMenu *stencils=LMSubmenu(tools,@"Wireframes");
    for (NSUInteger i=0; i<sizeof(stencilIDs)/sizeof(*stencilIDs); i++)
        [self add:stencils title:stencilNames[i] key:@"" action:[@"stencil." stringByAppendingString:stencilIDs[i]]];
    [self arrangementCommands:LMSubmenu([NSApp mainMenu],@"Arrange")];
    [self add:tools title:@"Restore Original Ink" key:@"" action:@"restoreInk"];
    [self add:tools title:@"Draw with Finger" key:@"" action:@"finger"];
    [self add:tools title:@"Refine Selection" key:@"" action:@"refine"];
}
- (NSDictionary *)handleRequest:(NSDictionary *)request {
    NSString *action = [request objectForKey:@"action"];
    if (LNLocked() || !writer) return LNError(@"Notes is unavailable.");
    if (isRead(action)) return LNRead(library,request);
    BOOL draft=[action isEqual:@"draft"], show=[action isEqual:@"show"];
    if (!draft && !show && ![action isEqual:@"open"] && ![action isEqual:@"propose"])
        return LNError(@"Unknown Notes command.");
    if (!show && proposal) return LNError(@"Finish reviewing the open proposal in Notes first.");
    NSDictionary *n = LNFind(library,keyOf(request));
    if (!draft && !show && !accessible(n,request)) return LNError(@"That note is unavailable.");
    if (draft || [action isEqual:@"propose"]) {
        NSArray *additions=LNAdditions(request);
        if (!additions) return LNError(@"Check the proposed additions.");
        [window makeFirstResponder:canvas];
        [canvas finishEditing];
        n = LNFind(library,keyOf(request));
        if (!draft && (!accessible(n,request) || ![[n objectForKey:@"revision"] isEqual:
                [request objectForKey:@"revision"]])) return LNError(@"The note changed. Read it again.");
        if (!draft) [self open:keyOf(n)];
        proposal=[[canvas sizedAdditions:additions] copy];
        proposalRevision=[[[self note] objectForKey:@"revision"] copy];
        if (draft) draftTitle=[[request objectForKey:@"title"] copy];
        [workspace showDetail];
        NSString *message = draft ? [NSString stringWithFormat:@"New note · %@\n%@",draftTitle,
            [request objectForKey:@"text"]] :
            [NSString stringWithFormat:@"Add %@ to “%@”? You can undo this in one step.",
            [proposal count]==1 ? @"one item" : [LMFormatInteger([proposal count]) stringByAppendingString:@" items"],
            [n objectForKey:@"title"]];
        [workspace showProposal:message];
        [canvas showProposedObjects:proposal]; [canvas showProposalBounds];
    } else if (!show) {
        [self open:keyOf(n)]; [workspace showDetail];
    }
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    return success();
}
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    [[LMLifetime shared] handleTerminationOnMainThread];
    viewports=[NSMutableDictionary new];
    past=[NSMutableArray new]; future=[NSMutableArray new];
    window=[[LMDocumentWindow alloc] initWithContentRect:NSMakeRect(0,0,1260,800)
        styleMask:NSTitledWindowMask|NSClosableWindowMask|NSMiniaturizableWindowMask|NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"Notes"]; [window setReleasedWhenClosed:NO]; [window setDelegate:self];
    [window setContentMinSize:NSMakeSize(320,440)];
    NSUserDefaults *defaults=[NSUserDefaults standardUserDefaults];
    [window restoreUtilityGeometry:[defaults dictionaryForKey:@"Window"]];
    [window center];
    NSView *root=[window contentView];
    NSRect frame=[root bounds];
    if (LMHeaderClass()) frame.size.height -= LMSizeHeader;
    canvas=[[LNCanvas alloc] initWithFrame:frame]; [canvas setDelegate:self];
    workspace=[[LNWorkspace alloc] initWithFrame:frame canvas:canvas delegate:self];
    [canvas setSmoothing:[defaults objectForKey:@"InkSmoothing"] ? [defaults integerForKey:@"InkSmoothing"] : LMInkBalanced];
    [workspace setSmoothing:[canvas smoothing]];
    for (NSUInteger i=0; i<sizeof(optionIDs)/sizeof(*optionIDs); i++) {
        NSString *option = optionIDs[i], *key = [@"Drawing." stringByAppendingString:option];
        BOOL enabled = [defaults objectForKey:key] ? [defaults boolForKey:key] :
            ([option isEqual:@"hold"] || [option isEqual:@"snap"]);
        [canvas setOption:option enabled:enabled]; [workspace setOption:option enabled:enabled];
    }
    [workspace setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    [root addSubview:workspace];
    [LMHeaderClass() attachTo:root title:@"Notes"];
    [self menus];
    if (!library) {
        NSRunAlertPanel(@"Couldn’t open Notes", @"Your saved library could not be read. Check its permissions and available space, then try again.",@"Close",nil,nil);
        [NSApp terminate:nil]; return;
    }
    writer=[[LNWriter alloc] initWithPath:LNPath() library:library target:self];
    NSArray *visible=LNVisible(library);
    if (![visible count]) {
        NSDictionary *blank=LNBlank(@"Untitled",[NSArray array]);
        NSArray *next=[[NSArray arrayWithObject:blank] arrayByAddingObjectsFromArray:library];
        [library release]; library=[next retain]; visible=LNVisible(library);
        // An untouched sheet is not a saved note until the first edit.
    }
    NSDictionary *note=LNFind(visible,[defaults stringForKey:@"CurrentNote"]) ?: [visible firstObject];
    [self display:keyOf(note) reset:YES];
    strokeWidth=2.5;
    [canvas setTool:@"pen"]; [workspace setTool:@"pen"];
    [window makeKeyAndOrderFront:nil]; [window makeFirstResponder:canvas];
    [NSApp activateIgnoringOtherApps:YES];
}
- (void)load { library=[LNLoad(LNPath()) retain]; }
- (BOOL)canLeave {
    [window makeFirstResponder:canvas]; [canvas finishEditing];
    if (writer && ![writer flush]) {
        [window makeKeyAndOrderFront:nil]; [self saveStatus:[NSNumber numberWithBool:NO]];
        return NO;
    }
    [[NSUserDefaults standardUserDefaults] setObject:[window utilityGeometry] forKey:@"Window"];
    return YES;
}
- (BOOL)windowShouldClose:(id)sender { return [self canLeave]; }
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    return [self canLeave] ? NSTerminateNow : NSTerminateCancel;
}
- (void)applicationWillTerminate:(NSNotification *)n { LNControlStop(); }
@end

// A cold read needs neither a display nor an application launch. A request
// requiring review always travels through the same user-visible owner.
static NSDictionary *command(int argc, char **argv) {
    if (LNLocked()) return LNError(@"Unlock the screen first.");
    NSMutableData *input=[NSMutableData data];
    char buf[8192]; size_t count;
    while ((count=fread(buf,1,sizeof(buf),stdin))) {
        if ([input length]+count>2*1024*1024) return LNError(@"Notes request too large.");
        [input appendBytes:buf length:count];
    }
    id obj = [NSJSONSerialization JSONObjectWithData:input options:0 error:NULL];
    if (![obj isKindOfClass:[NSDictionary class]]) return LNError(@"Expected a Notes request.");
    NSMutableDictionary *req=[NSMutableDictionary dictionaryWithDictionary:obj];
    if (getenv("LUMEN_MCP_SESSION_TOKEN")) [req setObject:[NSNumber numberWithBool:YES] forKey:@"agent"];
    if ([req objectForKey:@"agent"] && ![[req objectForKey:@"agent"] isKindOfClass:[NSNumber class]])
        return LNError(@"Invalid audience.");
    NSString *action=[req objectForKey:@"action"];
    BOOL read=isRead(action);
    if (!read && ![action isEqual:@"open"] && ![action isEqual:@"draft"] && ![action isEqual:@"propose"])
        return LNError(@"Unknown Notes command.");
    NSDictionary *reply=LNControlSend(req);
    if (reply || LNLocked()) return reply;
    // Don't replay an interrupted request or bypass a running app's newer
    // sharing decision. Check its ownership lock before reading from disk.
    const char *dir=getenv("LUMEN_RUN") ?: getenv("XDG_RUNTIME_DIR");
    if (!dir || *dir!='/') return LNError(@"Start a LumenStep session first.");
    NSString *file=[[NSString stringWithUTF8String:dir] stringByAppendingPathComponent:@"lumen-notes.lock"];
    int fd=open([file fileSystemRepresentation],O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK);
    if (fd>=0) {
        BOOL busy = flock(fd,LOCK_SH|LOCK_NB)!=0;
        close(fd);
        if (busy) return LNError(@"Notes is busy. Try again.");
    } else if (errno!=ENOENT) return LNError(@"Check the desktop session.");
    NSArray *disk=LNLoad(LNPath());
    if (!disk) return LNError(@"Couldn’t read Notes.");
    if (read) return LNRead(disk,req);
    if (![action isEqual:@"draft"] && !accessible(LNFind(disk,keyOf(req)),req))
        return LNError(@"That note is unavailable.");
    if (![action isEqual:@"open"] && !LNAdditions(req)) return LNError(@"Check the proposed additions.");
    NSTask *app=[[[NSTask alloc] init] autorelease];
    // GNUstep derives the app name and its defaults domain from argv[0].
    NSString *binary=[[NSFileManager defaultManager] pathContentOfSymbolicLinkAtPath:@"/proc/self/exe"];
    if (![binary isAbsolutePath]) return LNError(@"Couldn’t locate Notes.");
    [app setLaunchPath:binary];
    [app setArguments:[[[NSProcessInfo processInfo] arguments] subarrayWithRange:NSMakeRange(2,argc-2)]];
    NSMutableDictionary *env=[NSMutableDictionary dictionaryWithDictionary:[[NSProcessInfo processInfo] environment]];
    [env removeObjectForKey:@"LUMEN_MCP_SESSION_TOKEN"]; [app setEnvironment:env];
    [app setStandardInput:[NSFileHandle fileHandleWithNullDevice]];
    [app setStandardOutput:[NSFileHandle fileHandleWithNullDevice]];
    [app setStandardError:[NSFileHandle fileHandleWithNullDevice]];
    [app launch];
    for (int i=0; i<75 && !LNLocked(); i++) {
        usleep(30000);
        reply=LNControlSend(req);
        if (reply) return reply;
        if (![app isRunning]) break;
    }
    return LNError(@"Couldn’t open Notes.");
}
int main(int argc,char **argv) {
    umask(0077);
    signal(SIGPIPE,SIG_IGN);
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    if (argc>1 && !strcmp(argv[1],"--json")) {
        NSDictionary *result=nil;
        @try { result=command(argc,argv); } @catch (NSException *error) { result=nil; }
        if (!result || LNLocked()) result=LNError(@"Couldn’t complete that request.");
        NSData *data=[NSJSONSerialization dataWithJSONObject:result options:0 error:NULL];
        fwrite([data bytes],1,[data length],stdout); fputc('\n',stdout);
        int status=[[result objectForKey:@"ok"] boolValue] ? 0 : 1;
        [pool drain]; return status;
    }
    LNApp *controller=[LNApp new];
    int state=LNControlStart(controller);
    if (state<0) { NSLog(@"Notes requires a private, unlocked desktop session."); return 1; }
    if (!state) {
        NSDictionary *reply=LNControlSend([NSDictionary dictionaryWithObject:@"show" forKey:@"action"]);
        return [[reply objectForKey:@"ok"] boolValue] ? 0 : 1;
    }
    [controller load];
    [NSApplication sharedApplication]; [NSApp setDelegate:controller]; [NSApp run];
    LNControlStop(); [pool drain];
    return 0;
}
