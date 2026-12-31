// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNWorkspace.h"
#import "LNProject.h"
#import "LNAssets.h"
#import "LNHistory.h"
#import "LNBundle.h"
#import "LNPresentation.h"
#import "LNLayerModel.h"
#import "LNAgent.h"
#import "LNChangeReview.h"
#import "LNConversion.h"
#import "LNReviewPlan.h"
#import "LNExport.h"
#import "LNImport.h"
#import "LNAudio.h"
#import "LNNotebook.h"
#import "LNReferencePane.h"
#import "LNPages.h"

#import "LNConnections.h"
#import "LNReferences.h"
#import "LNKnowledge.h"
#import "../kit/LumenChoice.h"
#import "LNCanvas.h"
#import "LNControl.h"
#import "LNLibrary.h"
#import "LNJobs.h"
#import "LNCapture.h"
#import "LNArrange.h"
#import "LNRecording.h"
#import "LNRecognition.h"
#import "../kit/LumenForm.h"
#import "../kit/LumenOpen.h"
#import "../kit/LumenUtility.inc"
#import "../kit/LumenScroll.h"
#import "../kit/LumenMenu.h"
#import "../kit/LumenFormats.h"
#import "../kit/LumenKit.h"
#import "../kit/LumenNavigation.h"
#include <signal.h>
#include <unistd.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <sys/file.h>

#import "LNInkReview.inc"

static NSString *keyOf(NSDictionary *note) { return [note objectForKey:@"id"]; }
static NSArray *contents(NSDictionary *note) { return [note objectForKey:@"objects"]; }
static NSDictionary *success(void) {
    return [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
}
static BOOL isRead(NSString *action) {
    return [action isEqual:@"list"] || [action isEqual:@"read"] || [action isEqual:@"search"];
}
static BOOL isDraft(NSDictionary *request) {
    NSString *action=[request objectForKey:@"action"];
    return [action isEqual:@"table"] || [action isEqual:@"wireframe"] || [action isEqual:@"draft"] || [action isEqual:@"compose"] ||
        ([action isEqual:@"diagram"] && !keyOf(request));
}
static BOOL isAssistantAction(NSString *action) {
    return [action isEqual:@"ask"] || [action isEqual:@"wireframe"] ||
        [action isEqual:@"diagram"] || [action isEqual:@"checklist"] ||
        [action isEqual:@"summarize"] || [action isEqual:@"transcribe"];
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
@interface LNDocumentWindow : LMDocumentWindow {
@public
    LNCanvas *zoomCanvas;
}
@end

@implementation LNDocumentWindow
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (![self attachedSheet] && zoomCanvas) {
        switch (LMZoomKey(event)) {
            case 1: [zoomCanvas zoomIn:self]; return YES;
            case -1: [zoomCanvas zoomOut:self]; return YES;
            case 0: [zoomCanvas actualSize:self]; return YES;
            case 9: [zoomCanvas zoomToFit:self]; return YES;
        }
        NSUInteger flags = [event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask | NSShiftKeyMask | NSAlternateKeyMask);
        if ((flags == NSCommandKeyMask || flags == NSControlKeyMask) &&
            [[event charactersIgnoringModifiers] isEqual:@"1"]) {
            [zoomCanvas actualSize:self];
            return YES;
        }
    }
    return [super performKeyEquivalent:event];
}
@end

@interface LNApp : NSObject <LNCanvasDelegate, LMFormSheetValidator> {
    LMDocumentWindow *window;
    LNWorkspace *workspace;
    NSView *host;
    LNReferencePane *reference;
    LNAudio *audio;
    NSString *referenceID, *articleText;
    BOOL choosingReference;
    LNCanvas *canvas;
    NSArray *library, *proposal, *allChanges, *readingSelection;
    BOOL convertingInk;
    NSString *readingPurpose;
    BOOL requiresGrant, indexing;
    NSString *current, *proposalRevision, *draftTitle;
    LNWriter *writer;
    NSMutableArray *waypoints, *forwardWaypoints;
    NSMutableDictionary *previews;
    LNConnectionsView *connections;
    LMFormSheet *destinationSheet, *layerSheet;
    LNProject *project;
    NSDictionary *projectReview, *assetRequest, *historyRequest;
    BOOL historyBusy;
    NSArray *bundleCopies;
    NSArray *excerptIDs;
    NSMutableArray *past, *future;
    NSMutableDictionary *viewports;
    BOOL finger, saveFailed, draftInbox, recognizing;
    NSDictionary *reading, *reviewedCapture;
    LMOpener *opener;
    CGFloat strokeWidth;
}
- (NSDictionary *)handleRequest:(NSDictionary *)request;
- (BOOL)installCaptures:(NSArray *)requests;
- (void)updateReturn;
- (void)closeReference:(id)sender;
- (void)openReference:(NSDictionary *)source;
- (void)recognitionFinished:(NSDictionary *)result;
- (void)syncProject;
- (void)add:(NSMenu *)menu title:(NSString *)title key:(NSString *)key action:(NSString *)action;
- (void)workspaceAction:(NSString *)action value:(NSString *)value;
@end

@interface LNApp (History)
- (BOOL)historyAction:(NSString *)action;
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
    [allChanges release]; allChanges=nil;
    convertingInk=NO;
    requiresGrant=NO;
    [proposalRevision release]; proposalRevision=nil;
    [draftTitle release]; draftTitle=nil; draftInbox=NO;
    [workspace showProposal:nil draftTitle:nil];
    if (!saveFailed) [self message:nil];
    [canvas showProposedObjects:nil];
}
- (void)refresh {
    [workspace updateNotes:LNVisible(library) current:current];
    if ([waypoints count]) [self updateReturn];
    [workspace setCanUndo:[past count]>0 redo:[future count]>0];
    [workspace setHasSelection:[[canvas selectedIDs] count]>0];
}
- (void)display:(NSString *)key reset:(BOOL)reset {
    NSString *copy = [key copy];
    BOOL changed = ![current isEqual:copy];
    if (changed && current) [viewports setObject:[canvas viewport] forKey:current];
    if (changed) {
        [previews removeAllObjects];
        [audio stop];
        [canvas setAnnotationsHidden:NO];
        if ([canvas isWritingZoom]) [canvas toggleWritingZoom:nil];
        if ([referenceID isEqual:key]) [self closeReference:nil];
    }
    [current release]; current=copy;
    if (changed) {
        [[NSUserDefaults standardUserDefaults] setObject:current forKey:@"CurrentNote"];
        [canvas selectIDs:[NSArray array]];
        [canvas resetViewport];
    }
    NSDictionary *note = [self note];
    [canvas setLayers:[note objectForKey:@"layers"] active:LNActiveLayer(note)];
    [canvas showObjects:contents(note) paper:[note objectForKey:@"paper"]];
    [canvas setMinimumPages:[[note objectForKey:@"pages"] unsignedIntegerValue]];
    [self refresh];
    if (changed && [viewports objectForKey:current]) [canvas restoreViewport:[viewports objectForKey:current]];
    else if (reset && [canvas pageCount]) [canvas goToPage:1];
    else if (reset && [note objectForKey:@"source"]) [canvas revealContents];
    [self syncProject];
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
    next=LNBindLinks(next,library);
    // A pen lift on this page seldom changes a source. Keep its measured
    // preview until the source snapshot changes or we leave this page.
    if ([previews count] && [key isEqual:current]) {
        for (NSString *source in [previews allKeys]) {
            if (LNFind(library,source)!=LNFind(next,source)) {
                [previews removeAllObjects];
                [canvas setNeedsDisplay:YES];
                break;
            }
        }
    }
    BOOL invalid = proposal && ![proposalRevision isEqual:[LNFind(next,current) objectForKey:@"revision"]];
    if (invalid || ![key isEqual:current]) [self clearProposal];
    if (referenceID && LNFind(next,referenceID)!=LNFind(library,referenceID)) {
        NSDictionary *source=LNFind(next,referenceID);
        if (!source || [source objectForKey:@"trash"]) [self closeReference:nil];
        else [reference refreshSource:source];
    }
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
    if (connections || [LMReview activeIn:window] || [LNPresentation activeInView:host]) return;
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
    NSArray *next=LNEdit(library,current,objects);
    if ([audio isPlaying] && [objects count]>[contents([self note]) count] &&
        [LNKind([objects lastObject]) isEqual:@"ink"]) {
        double at=[audio positionForURI:LNAudioURI([self note])];
        if (at>=0) next=LNLinkAudio(next,current,[NSArray arrayWithObject:keyOf([objects lastObject])],at);
    }
    [self edit:next select:current];
}
// Navigation is independent of undo. Each waypoint also remembers the selection
// so returning from a diagram detail restores the original working context.
- (NSDictionary *)waypoint {
    if (!current) return nil;
    return [NSDictionary dictionaryWithObjectsAndKeys:current,@"id",[canvas tool],@"tool",
        [canvas selectedIDs],@"ids",[canvas viewport],@"viewport",nil];
}
- (void)rememberPage {
    LMNavigationPush(waypoints,[self waypoint]);
    [forwardWaypoints removeAllObjects];
}
- (NSDictionary *)usableWaypointIn:(NSMutableArray *)stack {
    for (NSDictionary *entry in [stack reverseObjectEnumerator]) {
        NSDictionary *note=LNFind(library,keyOf(entry));
        if (note && ![note objectForKey:@"trash"] && ![current isEqual:keyOf(note)]) return entry;
    }
    return nil;
}
- (void)updateReturn {
    NSDictionary *previous=LNFind(library,keyOf([self usableWaypointIn:waypoints]));
    [workspace setReturnTitle:[previous objectForKey:@"title"]];
}
- (void)clearWaypoints {
    [waypoints removeAllObjects];
    [forwardWaypoints removeAllObjects];
    [self updateReturn];
}
- (void)visit:(NSDictionary *)entry returning:(BOOL)returning {
    NSString *key=keyOf(entry);
    NSDictionary *target=LNFind(library,key);
    if (!target || [target objectForKey:@"trash"]) {
        [self message:@"That note is unavailable. Check Trash or choose another link."];
        return;
    }
    if (!returning && ![key isEqual:current]) {
        [canvas finishEditing];
        [self rememberPage];
    }
    [self open:key];
    [workspace showDetail];
    if (returning) [canvas restoreViewport:[entry objectForKey:@"viewport"]];
    NSArray *ids=[entry objectForKey:@"ids"];
    NSString *tool=returning ? [entry objectForKey:@"tool"] : ([ids count] ? @"select" : nil);
    if (tool) { [canvas setTool:tool]; [workspace setTool:tool]; }
    if ([ids count]) {
        [canvas selectIDs:ids];
        if (!returning && [[canvas selectedIDs] count]) [canvas zoomToSelection:nil];
        else if (![[canvas selectedIDs] count]) {
            NSDictionary *item=LNFind(contents(target),[ids firstObject]);
            if ([[item objectForKey:@"locked"] boolValue]) [canvas goToPage:[[item objectForKey:@"page"] unsignedIntegerValue]];
            else [self message:@"The original selection was removed."];
        }
    }
    [window makeFirstResponder:canvas];
}
- (BOOL)canNavigateNotes {
    return !connections && !proposal && !draftTitle && ![canvas navigationInteractionActive]
        && ![workspace navigationOverlayOpen] && !LMWindowHasActiveSheet(window)
        && ![LMReview activeIn:window] && ![LNPresentation activeInView:host];
}
- (id)lumenNavigationIdentity {
    return [workspace navigationIdentity];
}
- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point {
    if (![self canNavigateNotes]) return nil;
    // The canvas already uses Alt+arrows to nudge selected objects.
    if (point.x == -1 && point.y == -1 && [window firstResponder] == canvas
        && [[canvas selectedIDs] count]) return nil;
    NSString *paneTitle = [workspace paneNavigationTitle:direction];
    if (![workspace showingNoteDetail] || (direction == LMNavigateForward && paneTitle))
        return paneTitle;
    if (direction == LMNavigateBack && paneTitle && ![self usableWaypointIn:waypoints])
        return paneTitle;
    NSDictionary *entry=[self usableWaypointIn:direction < 0 ? waypoints : forwardWaypoints];
    return entry ? ([LNFind(library,keyOf(entry)) objectForKey:@"title"] ?: @"Untitled") : nil;
}
- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point {
    if (![self lumenNavigationTitle:direction at:point]) return;
    if (direction == LMNavigateForward && [workspace paneNavigationTitle:direction]) {
        [workspace navigatePane:direction];
        return;
    }
    NSMutableArray *stack=direction < 0 ? waypoints : forwardWaypoints;
    NSDictionary *entry=[workspace showingNoteDetail] ? [self usableWaypointIn:stack] : nil;
    if (entry) {
        while ([stack lastObject] != entry) LMNavigationPop(stack);
        entry=LMNavigationPop(stack);
        [canvas finishEditing];
        LMNavigationPush(direction < 0 ? forwardWaypoints : waypoints,[self waypoint]);
        [self visit:entry returning:YES];
        [self updateReturn];
    } else {
        [workspace navigatePane:direction];
    }
}
- (void)returnToNote {
    [self lumenNavigate:-1 at:NSZeroPoint];
}
- (void)followConnection:(NSDictionary *)entry {
    entry=[[entry retain] autorelease];
    [connections removeFromSuperview]; connections=nil;
    [host setHidden:NO];
    [window makeFirstResponder:canvas];
    if (entry) [self visit:entry returning:NO];
}
- (NSDictionary *)previewForCard:(NSDictionary *)card {
    NSString *target=[card objectForKey:@"target"];
    if (!target) return nil;
    if (!previews) previews=[NSMutableDictionary new];
    NSMutableDictionary *cards=[previews objectForKey:target];
    if (!cards) {
        cards=[NSMutableDictionary dictionary];
        [previews setObject:cards forKey:target];
    }
    id result=[cards objectForKey:keyOf(card)];
    if (!result) {
        result=LNReferencePreview(card,LNFind(library,target));
        if (!result) result=[NSNull null];
        [cards setObject:result forKey:keyOf(card)];
    }
    return result==[NSNull null] ? nil : result;
}
- (void)openCanvasItem:(NSDictionary *)item label:(NSString *)label {
    if (proposal || connections || [LMReview activeIn:window]) return;
    NSString *target=label ? LNWikiTarget([self note],keyOf(item),label) : [item objectForKey:@"target"];
    if (!target) {
        [self message:@"No unique note matches this link. Check the title or use Place Link."];
        return;
    }
    [self visit:[NSDictionary dictionaryWithObjectsAndKeys:target,@"id",[item objectForKey:@"ids"],@"ids",nil] returning:NO];
}
- (void)filterDestinations:(NSNotification *)event {
    NSString *term=[[destinationSheet stringForKey:@"query"]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    LMChoice *choice=(LMChoice *)[destinationSheet controlForKey:@"destination"];
    [choice removeAllItems];
    NSMutableArray *exact=[NSMutableArray array], *matches=[NSMutableArray array];
    for (NSDictionary *note in LNVisible(library)) {
        if ([current isEqual:keyOf(note)]) continue;
        NSString *name=[note objectForKey:@"title"];
        if ([term length] && [term caseInsensitiveCompare:name]==NSOrderedSame) [exact addObject:note];
        else if (![term length] || [name rangeOfString:term options:NSCaseInsensitiveSearch].length ||
            [[[note objectForKey:@"collections"] componentsJoinedByString:@", "]
                rangeOfString:term options:NSCaseInsensitiveSearch].length) [matches addObject:note];
    }
    // Populate a short menu, even for a library with thousands of pages.
    // Exact titles stay reachable when a substring matches many notes.
    const NSUInteger limit=50;
    for (NSDictionary *note in [exact arrayByAddingObjectsFromArray:matches]) {
        if ([choice numberOfItems]>=limit && [choice numberOfItems]>=[exact count]) break;
        NSString *name=[note objectForKey:@"title"];
        NSString *folder=[[note objectForKey:@"collections"] componentsJoinedByString:@", "];
        if ([folder length]) name=[NSString stringWithFormat:@"%@ · %@",name,folder];
        NSString *title=name;
        for (NSInteger i=2; [choice itemWithTitle:title]; i++)
            title=[NSString stringWithFormat:@"%@ (%@)",name,LMFormatInteger(i)];
        [choice addItemWithTitle:title];
        [[choice lastItem] setRepresentedObject:keyOf(note)];
    }
    [destinationSheet setHelp:([choice numberOfItems]<[exact count]+[matches count]
        ? @"Type more of the title to narrow the list." : nil) forKey:@"destination"];
    if (!choosingReference && ([excerptIDs count] || [term length])) {
        NSString *title=[term length] ? term : @"Dashboard";
        NSString *label=[NSString stringWithFormat:@"New note “%@”",title];
        while ([choice itemWithTitle:label]) label=[label stringByAppendingString:@"…"];
        [choice addItemWithTitle:label];
    } else if (![choice numberOfItems]) [choice addItemWithTitle:choosingReference ? @"No matching note" : @"Type a new note title"];
    [choice selectItemAtIndex:0];
}
- (void)choseDestination:(LMFormSheet *)sheet {
    [[NSNotificationCenter defaultCenter] removeObserver:self name:NSControlTextDidChangeNotification
        object:[sheet fieldForKey:@"query"]];
    destinationSheet=nil;
    BOOL beside=choosingReference; choosingReference=NO;
    NSArray *ids=[excerptIDs autorelease]; excerptIDs=nil;
    if (![sheet confirmed]) return;
    LMChoice *choice=(LMChoice *)[sheet controlForKey:@"destination"];
    NSString *key=[[choice selectedItem] representedObject];
    NSArray *next=library;
    NSDictionary *other=LNFind(library,key);
    if (beside) {
        if (other) [self openReference:other];
        else [self message:@"Choose an existing note to open beside this one."];
        return;
    }
    if (!key) {
        NSString *title=[[sheet stringForKey:@"query"]
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (![title length] && ![ids count]) { [self message:@"Enter a title to create a linked note."]; return; }
        other=LNBlank([title length] ? title : @"Dashboard", [NSArray array]);
        next=[library arrayByAddingObject:other];
    }
    NSDictionary *destination=[ids count] ? other : [self note];
    NSDictionary *source=[ids count] ? [self note] : other;
    NSDictionary *card=LNReferenceCard(source,ids,destination);
    if (!card) { [self message:@"Select original objects to place a live excerpt."]; return; }
    if ([ids count] && ![current isEqual:keyOf(destination)]) [self rememberPage];
    [self edit:LNEdit(next,keyOf(destination),[contents(destination) arrayByAddingObject:card]) select:keyOf(destination)];
    [workspace showDetail];
    [canvas setTool:@"select"]; [workspace setTool:@"select"];
    [canvas selectIDs:[NSArray arrayWithObject:keyOf(card)]];
    // Leave Fit active so a portrait dashboard reflows on the next turn.
    [canvas zoomToFit:nil];
    [window makeFirstResponder:canvas];
}
- (void)chooseDestination:(BOOL)excerpt {
    if (proposal || [LMReview activeIn:window]) return;
    NSArray *ids=excerpt ? [canvas selectedIDs] : [NSArray array];
    if (excerpt) {
        NSSet *selected=[NSSet setWithArray:ids];
        for (NSDictionary *item in contents([self note]))
            if ([selected containsObject:keyOf(item)] && [[item objectForKey:@"type"] isEqual:@"reference"]) {
                [self message:@"Select original objects only. An excerpt can’t contain another link card."];
                return;
            }
    }
    if (excerpt && ![ids count]) { [self message:@"Select part of this note first."]; return; }
    excerptIDs=[ids copy];
    destinationSheet=[LMFormSheet presentFormIn:window header:LMHeaderClass()?LMSizeHeader:0
        title:choosingReference ? @"Open Reference" : excerpt ? @"Place Live Excerpt" : @"Place Link"
        explanation:choosingReference ? @"Choose a note or document to read alongside this page." : excerpt ? @"Choose where to show this selection. Changes to the original appear there automatically."
                            : @"Choose a note to open from this page, or type a new title."
        confirm:choosingReference ? @"Open" : @"Place" target:self action:@selector(choseDestination:)];
    NSTextField *field=[destinationSheet addField:@"query" label:choosingReference ? @"Find a note" : @"Find or create a note" required:NO value:@""
        help:nil remedy:@"Check the note title."];
    LMChoice *choice=[[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
    [destinationSheet addControl:@"destination" label:choosingReference ? @"Reference" : excerpt ? @"Place in" : @"Link to" control:choice help:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(filterDestinations:)
        name:NSControlTextDidChangeNotification object:field];
    [self filterDestinations:nil];
    [destinationSheet focusFieldForKey:@"query" selectingRange:NSMakeRange(0,0)];
}
#import "LNNotebookActions.inc"
- (void)placeLink:(id)sender {
    if (connections) [self followConnection:nil];
    [self chooseDestination:NO];
}
#import "LNReviewActions.inc"
- (BOOL)captureDrops:(NSArray *)requests {
    for (NSDictionary *request in requests) if (!LNValidCapture(request)) return NO;
    return [self installCaptures:requests];
}
- (BOOL)installCaptures:(NSArray *)requests {
    if (![requests count] || proposal || LNLocked() || [LMReview activeIn:window]) return NO;
    NSMutableArray *notes=[NSMutableArray array];
    for (NSDictionary *request in requests) {
        NSMutableDictionary *note=[NSMutableDictionary dictionaryWithDictionary:LNInboxCapture(request)];
        [note setObject:[canvas sizedAdditions:contents(note)] forKey:@"objects"];
        [notes addObject:note];
    }
    if (LNLocked()) return NO;
    [window makeFirstResponder:canvas]; [canvas finishEditing];
    [self edit:[notes arrayByAddingObjectsFromArray:library] select:keyOf([notes firstObject])];
    [workspace showInbox];
    [canvas setTool:@"pen"]; [workspace setTool:@"pen"];
    if ([[requests.firstObject objectForKey:@"kind"] isEqual:@"image"]) [canvas revealContents];
    return YES;
}
- (BOOL)capture:(NSDictionary *)request {
    if ([[request objectForKey:@"kind"] isEqual:@"clipboard"]) {
        NSPasteboard *board=[NSPasteboard generalPasteboard];
        BOOL image=[[board types] containsObject:@"image/png"];
        id data=image ? (id)[board dataForType:@"image/png"] : [board stringForType:NSStringPboardType];
        if (![data length] || (image && [data length]>16*1024*1024)) return NO;
        request=[NSDictionary dictionaryWithObjectsAndKeys:@"capture",@"action",@"Clipboard",@"source",
            image ? @"image" : @"text",@"kind",image ? [data base64EncodedStringWithOptions:0] : data,
            image ? @"png" : @"text",nil];
        if (!LNValidCapture(request)) return NO;
    }
    // The control worker has already validated external pictures off the UI thread.
    return [self installCaptures:[NSArray arrayWithObject:request]];
}
- (void)opened:(LMOpener *)sender {
    if ([sender result]==LMOpenUnavailable) [self message:@"Couldn’t open the file. Check its location in Files."];
    [opener release]; opener=nil;
}
- (void)openCapture:(LMReview *)sheet {
    NSDictionary *metadata=[reviewedCapture autorelease]; reviewedCapture=nil;
    if (![sheet confirmed] || LNLocked() || ![metadata isEqual:[[self note] objectForKey:@"capture"]]) return;
    NSString *uri=[metadata objectForKey:@"uri"];
    NSString *destination=LNCaptureDestination(uri);
    if (!destination) { [self message:@"This source is unavailable."]; return; }
    if (LNIsRecordingURI(uri)) LNOpenRecording(uri,self);
    else if ([uri hasPrefix:@"file:"]) {
        [opener stop]; [opener release];
        opener=[[LMOpener openPath:destination owner:window header:LMHeaderClass()?LMSizeHeader:0
            target:self action:@selector(opened:)] retain];
    } else {
        @try {
            NSTask *task=[[[NSTask alloc] init] autorelease];
            [task setLaunchPath:[[NSFileManager defaultManager] isExecutableFileAtPath:@"/usr/bin/lumen-mail"] ?
                @"/usr/bin/lumen-mail" : @"/work/mail/start"];
            NSMutableDictionary *env=[NSMutableDictionary dictionaryWithDictionary:[[NSProcessInfo processInfo] environment]];
            [env setObject:@"org.lumenstep.mail" forKey:@"LUMEN_APP_ID"];
            [task setEnvironment:env];
            [task setArguments:[NSArray arrayWithObjects:@"-SelectMessage",destination,nil]];
            [task launch];
        } @catch (NSException *error) { [self message:@"Couldn’t open the message. Try opening Mail."]; }
    }
}
- (void)captureDetails {
    NSDictionary *meta=[[self note] objectForKey:@"capture"];
    if (!meta || reviewedCapture) return;
    reviewedCapture=[meta copy];
    NSString *uri=[meta objectForKey:@"uri"];
    NSDate *date=[NSDate dateWithTimeIntervalSince1970:[[meta objectForKey:@"time"] doubleValue]];
    NSString *description=[NSString stringWithFormat:@"%@ · %@",[meta objectForKey:@"source"],LMFormatDateTime(date,nil,LMDateYear)];
    if ([uri hasPrefix:@"file:"]) description=[description stringByAppendingFormat:@"\n%@",LNCaptureDestination(uri)];
    for (NSString *field in [NSArray arrayWithObjects:@"url",@"revision",nil])
        if ([meta objectForKey:field]) description=[description stringByAppendingFormat:@"\n%@",[meta objectForKey:field]];
    NSString *verb=LNIsRecordingURI(uri) ? @"Open in Recorder" : [uri hasPrefix:@"file:"] ? @"Open File" : uri ? @"Open in Mail" : nil;
    LMReview *sheet=[LMReview presentIn:window header:LMHeaderClass()?LMSizeHeader:0 title:@"Capture Details"
        explanation:description confirm:verb target:self action:@selector(openCapture:)];
    [sheet setConstructive:YES];
}
- (BOOL)currentReading:(NSDictionary *)result {
    return !LNLocked() && !proposal && [current isEqual:keyOf(result)] &&
        [[[self note] objectForKey:@"revision"] isEqual:[result objectForKey:@"revision"]] &&
        [LNInkIDs([self note],[canvas selectedIDs]) isEqual:[result objectForKey:@"ids"]];
}
- (BOOL)formSheet:(LMFormSheet *)sheet acceptsValue:(NSString *)value forKey:(NSString *)key {
    if ([key isEqual:@"assetName"]) return LNAssetNameValid(value);
    if ([key isEqual:@"layerTitle"]) {
        NSString *name=[value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSString *editing=[[(LMChoice *)[sheet controlForKey:@"layer"] selectedItem] representedObject];
        for (NSDictionary *row in LNLayerList([self note]))
            if (![LNKey(row) isEqual:editing] && [[row objectForKey:@"title"] caseInsensitiveCompare:name]==NSOrderedSame) return NO;
        return [name length]>0 && [name length]<=64 && [name rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location==NSNotFound;
    }
    double number;
    if ([key isEqual:@"opacity"]) return LMParseNumber(value,&number) && number>=1 && number<=100;
    if ([key hasPrefix:@"pos"]) return LMParseNumber(value,&number) && fabs(number)<=100000 &&
        ([key isEqual:@"posX"] || [key isEqual:@"posY"] || number>=.1);
    return [value length]<=LNInkTextLimit;
}
#import "LNReadingActions.inc"
#import "LNProjectActions.inc"
#import "LNBundleActions.inc"
#import "LNAssetActions.inc"
#import "LNStudioActions.inc"
- (void)workspaceAction:(NSString *)action value:(NSString *)value {
    if (connections || [LMReview activeIn:window] || [LNPresentation activeInView:host]) return;
    // Finishing the field editor can itself commit a revision.
    NSString *arg = [[value copy] autorelease];
    if ([action isEqual:@"open"]) { [self clearWaypoints]; if (draftTitle) [self clearProposal]; [self open:arg]; return; }
    if ([action isEqual:@"chooseChanges"]) { [self chooseChanges]; return; }
    if (draftTitle && ![action isEqual:@"accept"] && ![action isEqual:@"dismiss"] &&
        ![action isEqual:@"new"]) {
        [self message:@"Finish reviewing this draft before editing a note."];
        return;
    }
    [canvas finishEditing];
    if (!saveFailed) [self message:nil];
    if (!proposal) {
        if ([action hasPrefix:@"project."]) { if ([self canProject:action]) [self projectAction:action]; return; }
        if ([action hasPrefix:@"bundle."]) { [self bundleAction:action]; return; }
        if ([action isEqual:@"layers"] || [action isEqual:@"newLayer"]) {
            [self showLayers:[action isEqual:@"newLayer"]]; return;
        }
        if ([action isEqual:@"positionArt"]) { [self positionArtwork]; return; }
        if ([action isEqual:@"group"] || [action isEqual:@"ungroup"]) {
            [canvas groupSelection:[action isEqual:@"group"]]; return;
        }
        if ([action isEqual:@"presentNote"]) {
            [LNPresentation presentNote:[self note] inView:host page:[canvas currentPage]]; return;
        }
        if ([self historyAction:action] || [self assetAction:action] || [self notebookAction:action value:arg]) return;
    }
    if ([action isEqual:@"connections"] || [action isEqual:@"returnLink"] ||
        [action isEqual:@"placeLink"] || [action isEqual:@"excerpt"]) {
        if (proposal) { [self message:@"Finish reviewing this proposal first."]; return; }
        if ([action isEqual:@"returnLink"]) [self returnToNote];
        else if ([action isEqual:@"placeLink"]) [self placeLink:nil];
        else if ([action isEqual:@"excerpt"]) [self chooseDestination:YES];
        else {
            [host setHidden:YES];
            connections=[LNConnectionsView showIn:[window contentView] title:[[self note] objectForKey:@"title"]
                connections:LNConnections(library,current) owner:self];
        }
        return;
    }
    if ([action isEqual:@"new"]) {
        [self clearWaypoints];
        NSDictionary *blank = LNBlank(@"Untitled", [arg length] ? [NSArray arrayWithObject:arg] : [NSArray array]);
        [self edit:[[NSArray arrayWithObject:blank] arrayByAddingObjectsFromArray:library] select:keyOf(blank)];
        [workspace showDetail]; [window makeFirstResponder:canvas];
    } else if ([action isEqual:@"title"] || [action isEqual:@"paper"]) {
        if ([arg length] && ![[[self note] objectForKey:action] isEqual:arg])
            [self edit:LNChange(library,current,action,arg) select:current];
        if ([action isEqual:@"paper"]) {
            if ([canvas pageCount]) [canvas fitPage:nil];
            else [canvas revealContents];
        }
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
    } else if ([action isEqual:@"quick"] || [action isEqual:@"clipboard"]) {
        NSDictionary *request=[NSDictionary dictionaryWithObjectsAndKeys:@"capture",@"action",action,@"kind",nil];
        if (![self capture:request]) [self message:@"Check the clipboard and finish any open proposal first."];
    } else if ([action isEqual:@"captureDetails"]) [self captureDetails];
    else if ([action isEqual:@"indexLibrary"]) {
        if (!indexing && !proposal) [LMReview presentIn:window header:LMHeaderClass()?LMSizeHeader:0
            title:@"Search Handwriting Across Notes?"
            explanation:@"Read unindexed handwriting on this device. Search words stay private. Review or correct them by selecting ink. Undo removes this batch."
            confirm:@"Index" target:self action:@selector(startIndex:)];
    } else if ([action isEqual:@"recognize"] || [action hasPrefix:@"convert."] || [action isEqual:@"askInk"]) {
        [self readSelection:action];
    } else if ([action isEqual:@"create"]) LNCreateWithAssistant(self);
    else if (isAssistantAction(action)) {
        NSArray *selection = LNKeep(library,current,[canvas selectedIDs]);
        if (selection!=library) LNShareSelection([selection firstObject],[self note],action,self);
        else [self message:@"Select part of the note first."];
    } else if ([action isEqual:@"tool"]) {
        [canvas setAnnotationsHidden:NO];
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
    if ([LNPresentation activeInView:host]) return;
    NSString *action=[sender representedObject];
    if (connections) {
        if ([action isEqual:@"connections"] || [action isEqual:@"back"]) [self followConnection:nil];
        return;
    }
    if ([LMReview activeIn:window]) return;
    [canvas finishEditing];
    if ([action isEqual:@"focus"]) [workspace toggleFocus];
    else if ([action isEqual:@"sidebar"]) [workspace toggleSidebar];
    else if ([action isEqual:@"resetSidebar"]) [workspace resetSidebar];
    else if ([action isEqual:@"search"]) [workspace focusSearch];
    else if ([action isEqual:@"saveSearch"]) [workspace saveSearch];
    else if ([action isEqual:@"back"]) [self workspaceAction:@"returnLink" value:nil];
    else if ([action isEqual:@"refine"]) [canvas refineSelection:nil];
    else if ([action isEqual:@"restoreInk"]) [canvas restoreInk:nil];
    else if ([action isEqual:@"showTarget"] && !proposal) {
        NSDictionary *item=LNFind(contents([self note]),[[canvas selectedIDs] firstObject]);
        NSString *target=[item objectForKey:@"anchor"];
        if (target && LNFind(contents([self note]),target)) {
            [canvas selectIDs:[NSArray arrayWithObject:target]];
            [canvas zoomToSelection:nil];
        }
    }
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
    if (connections) return [action isEqual:@"connections"] || [action isEqual:@"back"];
    if ([LMReview activeIn:window] || [LNPresentation activeInView:host]) return NO;
    if ([action hasPrefix:@"project."]) return [self canProject:action];
    if ([action hasPrefix:@"bundle."]) return !proposal && ![[LMLoad loadsIn:window] count];
    if ([action isEqual:@"versionHistory"] || [action isEqual:@"nameVersion"]) return !proposal && !historyBusy;
    if ([action isEqual:@"group"]) return !proposal && [canvas canGroupSelection];
    if ([action isEqual:@"ungroup"]) return !proposal && [canvas canUngroupSelection];
    if ([action isEqual:@"saveTemplate"]) return !proposal && [canvas pageCount]>0;
    if ([action isEqual:@"saveSymbol"] || [action isEqual:@"positionArt"]) return !proposal && [[canvas selectedIDs] count]>0;
    if ([action isEqual:@"newLayer"] || [action isEqual:@"layers"] || [action isEqual:@"presentNote"] ||
        [action isEqual:@"insertSymbol"] || [action isEqual:@"newFromTemplate"]) return !proposal;
    if ([action isEqual:@"closeReference"]) return reference!=nil;
    if ([action isEqual:@"annotateFile"]) return !proposal && [[[[self note] objectForKey:@"capture"] objectForKey:@"uri"] hasPrefix:@"file:"];
    if ([action hasPrefix:@"audio."]) return LNAudioURI([self note]) && !proposal &&
        (!([action isEqual:@"audio.link"] || [action isEqual:@"audio.seek"]) || [[canvas selectedIDs] count]);
    if ([action isEqual:@"annotations"]) {
        [item setTitle:[canvas annotationsHidden] ? @"Show Annotations" : @"Hide Annotations"];
        return !proposal && [[self note] objectForKey:@"document"];
    }
    if ([action isEqual:@"prevPage"]) return [canvas currentPage]>1;
    if ([action isEqual:@"nextPage"]) return [canvas currentPage]<[canvas pageCount];
    if ([action isEqual:@"nextBookmark"]) return [canvas pageCount] && [[[self note] objectForKey:@"bookmarks"] count];
    if ([action isEqual:@"bookmark"] || [action isEqual:@"fitPage"] || [action isEqual:@"addPage"])
        return !proposal && [canvas pageCount];
    if ([action isEqual:@"advanceLine"]) return [canvas isWritingZoom];
    if ([action isEqual:@"saveSearch"]) return [workspace canSaveSearch];
    if ([action isEqual:@"excerpt"]) return !proposal && [[canvas selectedIDs] count]>0;
    if ([action isEqual:@"placeLink"] || [action isEqual:@"connections"]) return !proposal;
    if (draftTitle && ([action isEqual:@"captureDetails"] || [action isEqual:@"trash"] ||
        [action hasPrefix:@"export."] || [action isEqual:@"source"])) return NO;
    if ([action isEqual:@"captureDetails"]) return [[self note] objectForKey:@"capture"]!=nil;
    if ([action isEqual:@"chooseChanges"]) return proposal!=nil;
    if ([action isEqual:@"indexLibrary"]) return !proposal && !indexing && !recognizing;
    if ([action isEqual:@"askInk"]) return !proposal && !recognizing && [[canvas selectedIDs] count];
    if ([action isEqual:@"recognize"] || [action hasPrefix:@"convert."]) return !proposal && !recognizing && [LNInkIDs([self note],[canvas selectedIDs]) count]>0;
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
    if ([action isEqual:@"keep"] || isAssistantAction(action) || [action isEqual:@"refine"])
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
- (void)assistantCommands:(NSMenu *)menu {
    [self add:menu title:@"Ask Assistant About Selection…" key:@"" action:@"ask"];
    [self add:menu title:@"Make Diagram…" key:@"" action:@"diagram"];
    [self add:menu title:@"Make Checklist…" key:@"" action:@"checklist"];
    [self add:menu title:@"Summarize…" key:@"" action:@"summarize"];
    [self add:menu title:@"Transcribe…" key:@"" action:@"transcribe"];
    [self add:menu title:@"Design in ProjectCenter…" key:@"" action:@"wireframe"];
}
- (void)conversionCommands:(NSMenu *)menu {
    [self add:menu title:@"Editable Text…" key:@"8" action:@"convert.text"];
    [self add:menu title:@"Checklist…" key:@"9" action:@"convert.checklist"];
    [self add:menu title:@"Table…" key:@"" action:@"convert.table"];
    [self add:menu title:@"Diagram…" key:@"" action:@"convert.diagram"];
    [self add:menu title:@"Math…" key:@"" action:@"convert.math"];
}
- (NSMenu *)selectionMenu {
    NSMenu *menu=[[[NSMenu alloc] initWithTitle:@"Selection"] autorelease];
    if ([LNInkIDs([self note],[canvas selectedIDs]) count])
        [self conversionCommands:LMSubmenu(menu,@"Convert Ink")];
    NSArray *selected=[canvas selectedIDs];
    if ([selected count]==1) {
        NSDictionary *item=LNFind(contents([self note]),[selected firstObject]);
        NSString *source=[item objectForKey:@"attribution"], *anchor=[item objectForKey:@"anchor"];
        if ([source length]) [menu addItemWithTitle:source action:NULL keyEquivalent:@""];
        if (anchor && LNFind(contents([self note]),anchor))
            [self add:menu title:@"Show Related Object" key:@"" action:@"showTarget"];
    }
    [self add:menu title:@"Ask with Selection…" key:@"" action:@"askInk"];
    if ([[[self note] objectForKey:@"document"] isEqual:@"image"])
        [self add:menu title:@"Label Length in Pixels" key:@"" action:@"measure"];
    if (LNAudioURI([self note])) {
        [self add:menu title:@"Link Selection to This Moment" key:@"" action:@"audio.link"];
        [self add:menu title:@"Play from Selection" key:@"" action:@"audio.seek"];
    }
    [self add:menu title:@"Place Live Excerpt…" key:@"" action:@"excerpt"];
    [self add:menu title:@"Keep Selection as Linked Note" key:@"" action:@"keep"];
    [self add:menu title:@"Zoom to Selection" key:@"" action:@"zoomSelection"];
    [self arrangementCommands:LMSubmenu(menu,@"Arrange")];
    [self precisionCommands:menu];
    [self add:menu title:@"Save Selection as Symbol…" key:@"" action:@"saveSymbol"];
    [self add:menu title:@"Link File or Folder…" key:@"" action:@"project.link"];
    [self add:menu title:@"Refine Selection" key:@"" action:@"refine"];
    if ([canvas canRestoreInk]) [self add:menu title:@"Restore Original Ink" key:@"" action:@"restoreInk"];
    if ([LNInkIDs([self note],[canvas selectedIDs]) count])
        [self add:menu title:@"Make Handwriting Searchable…" key:@"" action:@"recognize"];
    [self assistantCommands:LMSubmenu(menu,@"Assistant")];
    [menu addItem:[NSMenuItem separatorItem]];
    [[menu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@""] setTarget:canvas];
    [[menu addItemWithTitle:@"Delete" action:@selector(delete:) keyEquivalent:@""] setTarget:canvas];
    return menu;
}
- (void)menus {
    NSMenu *note=LMUtilityMenu(@"Notes",@"Note",YES);
    NSMenu *tools=LMSubmenu([NSApp mainMenu],@"Tools"), *view=LMSubmenu([NSApp mainMenu],@"View");
    [self add:note title:@"New Note" key:@"n" action:@"new"];
    [self add:note title:@"New Notebook" key:@"" action:@"newBook"];
    [self add:note title:@"Import Notebook…" key:@"" action:@"bundle.import"];
    [self sampleCommands:LMSubmenu(note,@"Sample Notebooks")];
    [self projectCommands:LMSubmenu(note,@"Project")];
    NSMenu *versions=LMSubmenu(note,@"Versions");
    [self add:versions title:@"Name Version…" key:@"" action:@"nameVersion"];
    [self add:versions title:@"Version History…" key:@"h" action:@"versionHistory"];
    [self add:tools title:@"Layers…" key:@"l" action:@"layers"];
    [[tools itemAtIndex:[tools numberOfItems]-1] setKeyEquivalentModifierMask:NSCommandKeyMask|NSShiftKeyMask];
    [self add:tools title:@"New Layer…" key:@"" action:@"newLayer"];
    [self assetCommands:LMSubmenu(tools,@"Symbols and Templates")];
    [self add:view title:@"Present" key:@"p" action:@"presentNote"];
    [self add:note title:@"Import Document…" key:@"o" action:@"import"];
    [self add:note title:@"Annotate Captured File" key:@"7" action:@"annotateFile"];
    [self add:note title:@"Clip Article from Clipboard…" key:@"" action:@"clip"];
    [self add:note title:@"Open Reference…" key:@"j" action:@"reference"];
    [self add:note title:@"Close Reference" key:@"" action:@"closeReference"];
    NSMenu *recording=LMSubmenu(note,@"Recording");
    [self add:recording title:@"Play or Resume" key:@"" action:@"audio.play"];
    [self add:recording title:@"Pause" key:@"" action:@"audio.pause"];
    [self add:recording title:@"Back 10 Seconds" key:@"" action:@"audio.rewind"];
    [self add:recording title:@"Forward 10 Seconds" key:@"" action:@"audio.forward"];
    [self add:recording title:@"Link Selection to This Moment" key:@"" action:@"audio.link"];
    [self add:recording title:@"Play from Selection" key:@"" action:@"audio.seek"];
    NSMenu *page=LMSubmenu([NSApp mainMenu],@"Page");
    [self add:page title:@"Add Page" key:@"" action:@"addPage"];
    [self add:page title:@"Previous Page" key:@"" action:@"prevPage"];
    [self add:page title:@"Next Page" key:@"]" action:@"nextPage"];
    [self add:page title:@"Fit Page" key:@"3" action:@"fitPage"];
    [self add:page title:@"Toggle Bookmark" key:@"" action:@"bookmark"];
    [self add:page title:@"Next Bookmark" key:@"" action:@"nextBookmark"];
    [self add:page title:@"Hide Annotations" key:@"4" action:@"annotations"];
    [self add:tools title:@"Pen Menu" key:@"6" action:@"penMenu"];
    [self add:tools title:@"Save Favorite" key:@"" action:@"favorite"];
    [self add:tools title:@"Left-Handed Layout" key:@"" action:@"leftHanded"];
    [self add:tools title:@"Writing Zoom" key:@"5" action:@"writingZoom"];
    [self add:tools title:@"Advance Line" key:@"" action:@"advanceLine"];
    [self add:note title:@"Place Link…" key:@"l" action:@"placeLink"];
    [self add:note title:@"Place Live Excerpt…" key:@"e" action:@"excerpt"];
    [self add:note title:@"Keep Selection as Linked Note" key:@"k" action:@"keep"];
    [self add:note title:@"Show Original" key:@"" action:@"source"];
    [self add:note title:@"Quick Note" key:@"" action:@"quick"];
    [self add:note title:@"Save Clipboard to Notes" key:@"" action:@"clipboard"];
    [self add:note title:@"Capture Details…" key:@"i" action:@"captureDetails"];
    [self add:note title:@"Make Handwriting Searchable…" key:@"r" action:@"recognize"];
    [self add:note title:@"Create with Assistant…" key:@"" action:@"create"];
    [self assistantCommands:LMSubmenu(note,@"Assistant")];
    [self conversionCommands:LMSubmenu(tools,@"Convert Ink")];
    [self add:tools title:@"Index Library Handwriting…" key:@"" action:@"indexLibrary"];
    [self add:tools title:@"Ask with Selection…" key:@"u" action:@"askInk"];
    [self add:note title:@"Choose Changes…" key:@"y" action:@"chooseChanges"];
    [self add:note title:@"Accept Proposal" key:@"" action:@"accept"];
    [self add:note title:@"Dismiss Proposal" key:@"" action:@"dismiss"];
    NSMenu *formats = LMSubmenu(note,@"Export");
    [self add:formats title:@"Editable Notebook…" key:@"" action:@"bundle.export"];
    for (NSString *format in [NSArray arrayWithObjects:@"png",@"pdf",@"svg",@"md",@"json",nil])
        [self add:formats title:[([format isEqual:@"md"] ? @"Markdown" : [format uppercaseString])
            stringByAppendingString:@"…"] key:@"" action:[@"export." stringByAppendingString:format]];
    [self add:note title:@"Retry Save" key:@"" action:@"retry"];
    [self add:note title:@"Move to Trash" key:@"" action:@"trash"];
    [self add:note title:@"Restore from Trash" key:@"" action:@"restore"];
    [self add:view title:@"Connections" key:@"g" action:@"connections"];
    [self add:view title:@"Save Search" key:@"" action:@"saveSearch"];
    [self add:view title:@"Find Notes…" key:@"f" action:@"search"];
    [self add:view title:@"Toggle Sidebar" key:@"b" action:@"sidebar"];
    [self add:view title:@"Reset Sidebar" key:@"" action:@"resetSidebar"];
    [self add:view title:@"Focus Mode" key:@"." action:@"focus"];
    [self add:view title:@"Back" key:@"[" action:@"back"];
    [[view addItemWithTitle:@"Zoom In" action:@selector(zoomIn:) keyEquivalent:@"="] setTarget:canvas];
    [[view addItemWithTitle:@"Zoom Out" action:@selector(zoomOut:) keyEquivalent:@"-"] setTarget:canvas];
    [[view addItemWithTitle:@"Fit" action:@selector(zoomToFit:) keyEquivalent:@"9"] setTarget:canvas];
    [[view addItemWithTitle:@"Actual Size" action:@selector(actualSize:) keyEquivalent:@"0"] setTarget:canvas];
    [self add:view title:@"Zoom to Selection" key:@"2" action:@"zoomSelection"];
    [self add:view title:@"Next Underlined Heading" key:@"" action:@"nextHeading"];
    [self add:view title:@"Previous Underlined Heading" key:@"" action:@"previousHeading"];
    for (NSString *name in [NSArray arrayWithObjects:@"pen",@"fountain",@"fineliner",@"brush",@"pencil",@"highlighter",@"eraser",@"select",@"text",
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
    NSMenu *arrange=LMSubmenu([NSApp mainMenu],@"Arrange");
    [self precisionCommands:arrange];
    [arrange addItem:[NSMenuItem separatorItem]];
    [self arrangementCommands:arrange];
    [self add:tools title:@"Restore Original Ink" key:@"" action:@"restoreInk"];
    [self add:tools title:@"Draw with Finger" key:@"" action:@"finger"];
    [self add:tools title:@"Refine Selection" key:@"" action:@"refine"];
}
- (NSDictionary *)handleRequest:(NSDictionary *)request {
    NSString *action = [request objectForKey:@"action"];
    if (LNLocked() || !writer) return LNError(@"Notes is unavailable.");
    if (isRead(action)) return LNRead(library,request);
    BOOL draft=isDraft(request), show=[action isEqual:@"show"], capture=[action isEqual:@"capture"];
    if (!show && [LNPresentation activeInView:host]) return LNError(@"End the presentation in Notes first.");
    if (!show && connections) return LNError(@"Close Connections in Notes first.");
    if (!show && [LMReview activeIn:window]) return LNError(@"Finish the open sheet in Notes first.");
    BOOL agentAction=LNAgentAction(action);
    if (!agentAction && !draft && !show && !capture && ![action isEqual:@"open"] && ![action isEqual:@"propose"] && ![action isEqual:@"diagram"])
        return LNError(@"Unknown Notes command.");
    if (!show && proposal) return LNError(@"Finish reviewing the open proposal in Notes first.");
    NSDictionary *n = LNFind(library,keyOf(request));
    NSDictionary *plan=nil;
    if (agentAction) {
        BOOL live=[action isEqual:@"selection"] || [action isEqual:@"render"];
        plan=LNAgentRequest(request,live ? [self note] : n,live ? [canvas selectedIDs] : nil);
        if (![plan objectForKey:@"additions"]) return plan;
    }
    if (!draft && !show && !capture && !accessible(n,request)) return LNError(@"That note is unavailable.");
    if (capture) {
        if (![self capture:request]) return LNError(@"Couldn’t capture that item. Try text or a smaller PNG.");
    } else if (agentAction || draft || [action isEqual:@"propose"] || [action isEqual:@"diagram"]) {
        NSArray *additions=plan ? [[plan objectForKey:@"replacements"] arrayByAddingObjectsFromArray:
            [plan objectForKey:@"additions"]] : LNAdditions(request);
        if (!additions) return LNError(@"Check the proposed additions.");
        [window makeFirstResponder:canvas];
        [canvas finishEditing];
        n = LNFind(library,keyOf(request));
        if (!draft && (!accessible(n,request) || ![[n objectForKey:@"revision"] isEqual:
                [request objectForKey:@"revision"]])) return LNError(@"The note changed. Read it again.");
        if (!draft) [self open:keyOf(n)];
        if (!draft && !LNWritableLayer(LNLayerForID(n,LNActiveLayer(n))))
            return LNError(@"Choose an editable layer in Notes first.");
        if (!draft && [action isEqual:@"diagram"] && [contents(n) count]) {
            NSRect old=NSZeroRect, fresh=NSZeroRect;
            for (NSDictionary *item in contents(n)) old=NSUnionRect(old,LNFrame(item));
            for (NSDictionary *item in additions) fresh=NSUnionRect(fresh,LNFrame(item));
            NSRect target=NSOffsetRect(fresh,NSMaxX(old)+2*LMSpace6-NSMinX(fresh),NSMinY(old)-NSMinY(fresh));
            additions=LNScaleSelection(additions,[NSSet setWithArray:[additions valueForKey:@"id"]],fresh,target);
        }
        requiresGrant=!draft && (agentAction || [[request objectForKey:@"agent"] boolValue]);
        if (draft) {
            draftTitle=[[request objectForKey:@"title"] copy];
            draftInbox=[[request objectForKey:@"inbox"] boolValue];
        }
        [self stageChanges:additions];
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
    waypoints=[NSMutableArray new];
    forwardWaypoints=[NSMutableArray new];
    past=[NSMutableArray new]; future=[NSMutableArray new];
    window=[[LNDocumentWindow alloc] initWithContentRect:NSMakeRect(0,0,1260,800)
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
    ((LNDocumentWindow *)window)->zoomCanvas = canvas;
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
    host=[[[NSView alloc] initWithFrame:frame] autorelease];
    [host setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    [root addSubview:host]; [host addSubview:workspace];
    audio=[[LNAudio alloc] initWithOwner:self];
    if ([defaults objectForKey:@"NibAngle"]) [canvas setNibAngle:[defaults doubleForKey:@"NibAngle"]];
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
- (void)load { NSArray *notes=LNLoad(LNPath()); library=notes ? [LNBindLinks(notes,nil) retain] : nil; }
- (BOOL)canLeave {
    if (historyBusy) { [self message:@"Wait for version history to finish, then close Notes."]; return NO; }
    [audio stop]; [LMLoad stopIn:window];
    [window makeFirstResponder:canvas]; [canvas finishEditing];
    if (writer && ![writer flush]) {
        [window makeKeyAndOrderFront:nil]; [self saveStatus:[NSNumber numberWithBool:NO]];
        return NO;
    }
    [[NSUserDefaults standardUserDefaults] setObject:[window utilityGeometry] forKey:@"Window"];
    return YES;
}
- (BOOL)windowShouldClose:(id)sender {
    if (connections) { [self followConnection:nil]; return NO; }
    return ![LMReview cancelActiveIn:window] && [self canLeave];
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    return [self canLeave] ? NSTerminateNow : NSTerminateCancel;
}
- (void)applicationWillTerminate:(NSNotification *)n { [opener stop]; LNControlStop(); }
@end

#import "LNHistoryActions.inc"

// A cold read needs neither a display nor an application launch. A request
// requiring review always travels through the same user-visible owner.
static NSDictionary *command(int argc, char **argv) {
    if (LNLocked()) return LNError(@"Unlock the screen first.");
    NSMutableData *input=[NSMutableData data];
    char buf[8192]; size_t count;
    while ((count=fread(buf,1,sizeof(buf),stdin))) {
        if ([input length]+count>LNRequestLimit) return LNError(@"Notes request too large.");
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
    BOOL capture=[action isEqual:@"capture"];
    if (capture && !LNValidCapture(req)) return LNError(@"Check the capture and unlock Notes.");
    if (!capture && [input length]>LNCommandLimit) return LNError(@"Notes request too large.");
    BOOL advanced=LNAgentAction(action);
    if (!advanced && !read && !capture && ![action isEqual:@"open"] && !isDraft(req) &&
        ![action isEqual:@"diagram"] && ![action isEqual:@"propose"])
        return LNError(@"Unknown Notes command.");
    NSDictionary *reply=LNControlSend(req);
    if (LNLocked()) return LNError(@"Unlock the session to use Notes.");
    if (reply && [action isEqual:@"render"] && [[reply objectForKey:@"ok"] boolValue]) {
        // Render only the authorized structural projection, in the client
        // process. No window capture, page pixels or private ink can enter it.
        NSData *data=LNRegionPNG(contents(reply));
        if (!data || LNLocked()) return LNError(@"Select a smaller diagram and try again.");
        NSMutableDictionary *out=[[reply mutableCopy] autorelease];
        [out removeObjectForKey:@"objects"];
        [out setObject:[data base64EncodedStringWithOptions:0] forKey:@"png"];
        return out;
    }
    if (reply) return reply;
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
    if (advanced) {
        if ([action isEqual:@"selection"] || [action isEqual:@"render"]) return LNError(@"Open Notes and select items first.");
        NSDictionary *result=LNAgentRequest(req,LNFind(disk,keyOf(req)),nil);
        if (![result objectForKey:@"additions"]) return result;
    }
    if (!capture && !isDraft(req) && !accessible(LNFind(disk,keyOf(req)),req))
        return LNError(@"That note is unavailable.");
    if (!advanced && !capture && ![action isEqual:@"open"] && !LNAdditions(req)) return LNError(@"Check the proposed additions.");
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
