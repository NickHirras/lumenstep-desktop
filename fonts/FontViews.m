// SPDX-License-Identifier: GPL-2.0-or-later
#import "FontViews.h"
#import "../kit/LumenBar.inc"
#import "../kit/LumenValue.inc"
#import "../kit/LumenMenu.h"
#import "../kit/LumenUtility.inc"
#import "../kit/LumenScroll.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#import "../kit/LumenClipboard.h"

static NSString *const collections[] = {@"All Fonts", @"Favorites", @"User Installed",
    @"Sans-Serif", @"Serif", @"Monospace", @"Display"};
static NSString *const views[] = {@"Specimen", @"Waterfall", @"Glyphs", @"Info"};
static NSString *const presets[] = {@"Pangram", @"Alphabet", @"Editorial", @"Code"};
static NSString *const samples[] = {
    @"The quick brown fox jumps over the lazy dog. 0123456789",
    @"ABCDEFGHIJKLMNOPQRSTUVWXYZ  abcdefghijklmnopqrstuvwxyz  0123456789",
    @"Typography is what language looks like — clear forms, balanced rhythm, quiet legibility.",
    @"const char *msg = \"LumenStep 0.32 -> Wayland [OK] != 0\";"
};

@interface LFFontsController (Navigation)
- (BOOL)handleKey:(NSEvent *)event;
- (void)chooseFamily:(NSUInteger)i open:(BOOL)open;
- (void)toggle:(LFTypefaceFamily *)item;
- (void)inspectGlyph;
- (void)layout;
- (void)appearance:(id)note;
- (void)sizeChanged:(id)sender;
- (void)filter;
- (void)begin:(id)source;
- (void)message:(NSString *)text error:(BOOL)error;
- (void)showList:(id)sender;
- (void)selectMode:(id)sender;
- (void)updateStage;
@end

@interface LFWindow : LMUtilityWindow
@end
@implementation LFWindow
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (([event modifierFlags] & (NSCommandKeyMask|NSControlKeyMask)) &&
        [(LFFontsController *)[self delegate] handleKey:event]) return YES;
    return [super performKeyEquivalent:event];
}
- (void)sendEvent:(NSEvent *)event {
    if ([event type]==NSKeyDown && [(LFFontsController *)[self delegate] handleKey:event]) return;
    [super sendEvent:event];
}
@end

@interface LFPage : NSView
@end
@implementation LFPage
- (BOOL)isFlipped { return YES; }
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"LumenRightToLeft"] ?
        NSUserInterfaceLayoutDirectionRightToLeft : [super userInterfaceLayoutDirection];
}
- (void)drawRect:(NSRect)dirty {
    [LMRawColor(LMPaletteCurrent().canvas) set]; NSRectFill(dirty);
}
@end

@interface LFSurface : LFPage {
@public
    NSRect sidebar, toolbar;
    BOOL dragging;
}
@end
@implementation LFSurface
- (void)drawRect:(NSRect)dirty {
    [super drawRect:dirty];
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.sidebarBg) set]; NSRectFill(sidebar);
    [LMRawColor(p.windowBg) set]; NSRectFill(toolbar);
    [LMRawColor(p.border) set];
    NSRectFill(NSMakeRect(0,NSMaxY(toolbar)-1,NSWidth(toolbar),1));
    if (dragging) { [LMColorAccentText() set]; NSFrameRectWithWidth([self bounds],LMStrokeFocus); }
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    NSArray *files = [[sender draggingPasteboard] propertyListForType:NSFilenamesPboardType];
    dragging = [files count]==1 && [[NSArray arrayWithObjects:@"ttf",@"otf",@"ttc",nil]
        containsObject:[[[files firstObject] pathExtension] lowercaseString]];
    [self setNeedsDisplay:YES];
    return dragging ? NSDragOperationCopy : NSDragOperationNone;
}
- (void)draggingExited:(id)sender { dragging = NO; [self setNeedsDisplay:YES]; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    [self draggingExited:sender];
    NSArray *files = [[sender draggingPasteboard] propertyListForType:NSFilenamesPboardType];
    return [files count]==1 && [(LFFontsController *)[[self window] delegate] application:NSApp openFile:[files firstObject]];
}
@end

static void label(NSString *text, NSFont *font, unsigned color, NSRect box, BOOL center, BOOL rtl) {
    NSDictionary *a = [NSDictionary dictionaryWithObjectsAndKeys:font,NSFontAttributeName,
        LMRawColor(color),NSForegroundColorAttributeName,nil];
    NSString *fit = LMFit(text,NSWidth(box),a);
    NSSize extent = [fit sizeWithAttributes:a];
    CGFloat x = center ? NSMidX(box)-extent.width/2 : rtl ? NSMaxX(box)-extent.width : NSMinX(box);
    [fit drawAtPoint:NSMakePoint(round(x),round(NSMidY(box)-extent.height/2)) withAttributes:a];
}

@interface LFFamilies : LMRowList {
@public
    LFFontsController *owner;
    NSArray *items;
    LFFontCatalog *catalog;
    CGFloat step, scale, target;
    BOOL compact, rtl;
}
@end
@implementation LFFamilies
- (NSString *)accessibilityLabel { return @"Font families"; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [items count]) return nil;
    LFTypefaceFamily *item = [items objectAtIndex:i];
    return [NSString stringWithFormat:@"%@, %@, %lu faces%@",[item name],[item classificationLabel],
        (unsigned long)[[item faces] count],[catalog isFavoriteFamily:[item name]] ? @", favorite" : @""];
}
- (NSRect)rectForRow:(NSUInteger)i {
    return NSMakeRect(LMSpace2,i*step+2,NSWidth([self bounds])-2*LMSpace2,step-4);
}
- (NSRect)star:(NSRect)r {
    return LMLogicalRect(r,NSMakeRect(NSMaxX(r)-target-LMSpace1,NSMidY(r)-target/2,target,target),rtl);
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMColorSidebarBg() set]; NSRectFill(dirty);
    if (!step) return;
    for (NSUInteger i=MAX(0,floor(NSMinY(dirty)/step)); i<[items count] && i*step<NSMaxY(dirty); i++) {
        LFTypefaceFamily *item = [items objectAtIndex:i];
        BOOL fav = [catalog isFavoriteFamily:[item name]];
        NSRect r = [self rectForRow:i];
        [self drawSelectionForRow:i inRect:r];
        CGFloat lead = LMSpace3;
        if (NSWidth(r) >= 250*scale) {
            NSRect monogram = NSMakeRect(NSMinX(r)+LMSpace1,NSMinY(r),LMSpace9*scale,NSHeight(r));
            label(@"Aa",[[item defaultFace] appKitFontOfSize:LMTypeTitleSize*scale],p.ink,
                LMLogicalRect(r,monogram,rtl),YES,rtl);
            lead += LMSpace9*scale;
        }
        NSRect text = NSMakeRect(NSMinX(r)+lead,NSMidY(r)-LMTypeLabelHeight*scale,
            NSWidth(r)-lead-target-LMSpace2,LMTypeLabelHeight*scale);
        label([item name],LMFont(LMTypeLabelSize*scale,YES),p.ink,LMLogicalRect(r,text,rtl),NO,rtl);
        NSUInteger count = [[item faces] count];
        NSString *detail = [NSString stringWithFormat:@"%lu %@  ·  %@",(unsigned long)count,
            count==1 ? @"face" : @"faces",[item classificationLabel]];
        text.origin.y = NSMidY(r);
        label(detail,LMFont(LMTypeCaptionSize*scale,NO),p.mutedStrong,LMLogicalRect(r,text,rtl),NO,rtl);
        label(fav ? @"★" : @"☆",LMFont(LMTypeHeadingSize,NO),fav ? p.accentText : p.mutedStrong,[self star:r],YES,NO);
    }
}
- (BOOL)selectRow:(NSUInteger)i {
    if (i >= [items count]) return NO;
    [owner chooseFamily:i open:NO]; return YES;
}
- (BOOL)activateRow:(NSUInteger)i {
    if (i >= [items count]) return NO;
    [owner chooseFamily:i open:YES]; return YES;
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger i = floor(p.y/step);
    if (i >= [items count]) return;
    NSRect r = [self rectForRow:i];
    if (NSPointInRect(p,[self star:r])) { [owner toggle:[items objectAtIndex:i]]; return; }
    [self lumenAccessibilityFocusAtIndex:i];
    [owner chooseFamily:i open:compact || [event clickCount]>1];
}
@end

@interface LFGrid : LMRowList {
@public
    LFFontsController *owner;
    LFTypefaceFace *face;
    LMCollectionLayout layout;
    unichar current;
}
- (void)rebuild;
@end
@implementation LFGrid
- (void)rebuild {
    NSMutableArray *keys = [NSMutableArray array];
    for (unichar c=33;c<=255;c++)
        if (c<=126 || c>=161) [keys addObject:[NSString stringWithCharacters:&c length:1]];
    [keys addObjectsFromArray:[@"– — “ ” • … € ← → ∞ ≠" componentsSeparatedByString:@" "]];
    current = 'A';
    layout.count = [keys count];
    [self publishRows:keys selected:@"A"];
}
- (BOOL)lumenAccessibilityIsGrid { return YES; }
- (NSString *)accessibilityLabel { return @"Glyphs"; }
- (NSRect)rectForRow:(NSUInteger)i { return LMCollectionRect(layout,i); }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i>=layout.count) return nil;
    NSString *key = [[rowSelection keys] objectAtIndex:i];
    unichar c = [key characterAtIndex:0];
    return [NSString stringWithFormat:@"%@ U+%04X%@",key,c,[face covers:c] ? @"" : @", missing"];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.canvas) set]; NSRectFill(dirty);
    NSFont *font = [face appKitFontOfSize:LMTypeTitleSize];
    for (NSUInteger i=0;i<layout.count;i++) {
        NSRect r = [self rectForRow:i];
        if (!NSIntersectsRect(r,dirty)) continue;
        [LMRawColor(p.border) set]; NSFrameRect(r);
        [self drawSelectionForRow:i inRect:r];
        NSString *key = [[rowSelection keys] objectAtIndex:i];
        BOOL present = [face covers:[key characterAtIndex:0]];
        label(present ? key : @"×",present ? font : LMFont(LMTypeLabelSize,NO),
            present ? p.ink : p.mutedStrong,r,YES,NO);
    }
}
- (BOOL)selectRow:(NSUInteger)i {
    if (i>=layout.count) return NO;
    NSString *key = [[rowSelection keys] objectAtIndex:i];
    current = [key characterAtIndex:0];
    [self publishRows:[rowSelection keys] selected:key];
    [owner inspectGlyph];
    [self scrollRectToVisible:[self rectForRow:i]];
    return YES;
}
- (void)mouseDown:(NSEvent *)event {
    NSUInteger i = LMCollectionIndexAtPoint(layout,[self convertPoint:[event locationInWindow] fromView:nil]);
    if ([self lumenAccessibilityFocusAtIndex:i]) [self selectRow:i];
}
- (void)keyDown:(NSEvent *)event {
    NSString *s = [event charactersIgnoringModifiers];
    unichar c = [s length] ? [s characterAtIndex:0] : 0;
    NSUInteger i;
    if (LMCollectionNavigate(layout,[rowSelection focusIndex],c,&i)) {
        if ([self lumenAccessibilityFocusAtIndex:i] && !([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask)))
            [self selectRow:i];
    } else [super keyDown:event];
}
@end

static NSMenuItem *command(NSMenu *menu, NSString *title, id owner, SEL action, NSString *key, NSInteger tag) {
    NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:key];
    [item setTarget:owner]; [item setTag:tag];
    return item;
}
static void put(NSView *view, NSRect rect) {
    [view setHidden:NSIsEmptyRect(rect)];
    if (!NSIsEmptyRect(rect)) [view setFrame:rect];
}
static NSTextField *caption(NSView *parent) {
    NSTextField *v = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [v setEditable:NO]; [v setBezeled:NO]; [v setBordered:NO]; [v setDrawsBackground:NO];
    [[v cell] setLineBreakMode:NSLineBreakByTruncatingTail];
    [parent addSubview:v]; return v;
}

@implementation LFFontsController
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [pendingFile release];
    [metadata cancelAllOperations]; [metadata release]; [pendingInfo release];
    [window release]; [catalog release]; [results release]; [faces release]; [lines release];
    [focusOrder release]; [preferredFamily release]; [preferredPath release]; [retryDirectory release];
    [super dealloc];
}
- (void)menus {
    NSMenu *font = LMUtilityMenu(@"Fonts",@"Font",YES);
    command(font,@"Install Font…",self,@selector(openInstallPanel:),@"i",0);
    command(font,@"Refresh Catalog",self,@selector(refresh:),@"r",0);
    command(font,@"Find Font…",self,@selector(find:),@"f",0);
    [font addItem:[NSMenuItem separatorItem]];
    command(font,@"Toggle Favorite",self,@selector(favorite:),@"d",0);
    command(font,@"Copy Font Name",self,@selector(copy:),@"",0);
    command(font,@"Copy Specimen Text",self,@selector(copy:),@"",1);
    command(font,@"Copy Character",self,@selector(copy:),@"",2);
    [font addItem:[NSMenuItem separatorItem]];
    command(font,@"Move Font File to Trash",self,@selector(trash:),@"",0);
    NSMenu *view = LMSubmenu([NSApp mainMenu],@"View");
    for (int i=0;i<4;i++) command(view,views[i],self,@selector(selectMode:),[NSString stringWithFormat:@"%d",i+1],i);
    [view addItem:[NSMenuItem separatorItem]];
    command(view,@"Increase Preview Size",self,@selector(zoom:),@"+",4);
    command(view,@"Decrease Preview Size",self,@selector(zoom:),@"-",-4);
    command(view,@"Reset Preview Size",self,@selector(zoom:),@"0",0);
    NSMenu *scopes = LMSubmenu([NSApp mainMenu],@"Collections");
    for (int i=0;i<7;i++) command(scopes,collections[i],self,@selector(scope:),@"",i);
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    SEL action = [item action];
    if (sel_isEqual(action,@selector(trash:))) return !job && !retryDirectory && [face isUserInstalled];
    if (sel_isEqual(action,@selector(refresh:))) return !job;
    if (sel_isEqual(action,@selector(openInstallPanel:))) return !job && !retryDirectory;
    if (sel_isEqual(action,@selector(copy:))) return face && ([item tag]!=2 ||
        (mode==LFViewRepertoire && [face covers:grid->current]));
    if (sel_isEqual(action,@selector(favorite:))) return family && !job;
    return YES;
}
- (LMBarButton *)button:(NSString *)name in:(NSView *)parent action:(SEL)action {
    LMBarButton *b = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [b configure:name label:name selected:NO palette:LMPaletteCurrent()];
    [b setTarget:self]; [b setAction:action]; [parent addSubview:b]; return b;
}
- (LMBarField *)field:(NSString *)name in:(NSView *)parent {
    LMBarField *f = [[[LMBarField alloc] initWithFrame:NSMakeRect(0,0,100,32)] autorelease];
    [f setToolTip:name]; [[f cell] setPlaceholderString:name]; [f setDelegate:(id)self];
    [parent addSubview:f]; return f;
}
- (LMScrollView *)scroll:(NSView *)document {
    LMScrollView *v = [[[LMScrollView alloc] initWithFrame:NSMakeRect(0,0,320,400)] autorelease];
    [v setBorderType:NSNoBorder]; [v setHasVerticalScroller:YES];
    [v setDocumentView:document]; [surface addSubview:v]; return v;
}
- (void)applicationDidFinishLaunching:(NSNotification *)note { [self startApplication]; }
// GNUstep can request Quit after a close in Windows interface mode.
// LMLifetime rechecks live jobs and reopened windows before exiting.
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(id)app { return NO; }
- (BOOL)applicationShouldHandleReopen:(id)app hasVisibleWindows:(BOOL)visible {
    [self showWindow:nil];
    return YES;
}
- (void)startApplication {
    [self menus];
    [[LMLifetime shared] handleTerminationOnMainThread];
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    window = [[LFWindow alloc] initWithContentRect:NSMakeRect(0,0,1140,740)
        styleMask:NSTitledWindowMask|NSClosableWindowMask|NSMiniaturizableWindowMask|NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"Fonts"]; [window setReleasedWhenClosed:NO];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin,360)];
    [window restoreUtilityGeometry:[ud dictionaryForKey:@"FontsWindow"]];
    [window setDelegate:(id)self];
    surface = [[[LFSurface alloc] initWithFrame:[[window contentView] bounds]] autorelease];
    [surface setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    [window setContentView:surface];
    [surface registerForDraggedTypes:[NSArray arrayWithObject:NSFilenamesPboardType]];
    if (LMHeaderClass()) [LMHeaderClass() attachTo:surface title:@"Fonts"];
    rows = [[[LFFamilies alloc] initWithFrame:NSZeroRect] autorelease];
    rows->owner = self;
    familyScroll = [self scroll:rows];
    stage = [[[LFPage alloc] initWithFrame:NSZeroRect] autorelease];
    stageScroll = [self scroll:stage];
    grid = [[[LFGrid alloc] initWithFrame:NSZeroRect] autorelease];
    grid->owner = self; [stage addSubview:grid]; [grid rebuild];
    metadata = [NSOperationQueue new]; [metadata setMaxConcurrentOperationCount:1];
    lines = [NSMutableArray new];
    collection = [self button:@"Collections" in:surface action:@selector(popup:)];
    install = [self button:@"Install…" in:surface action:@selector(openInstallPanel:)];
    [install setPrimary:YES];
    refresh = [self button:@"Refresh" in:surface action:@selector(refresh:)];
    back = [self button:@"Families" in:surface action:@selector(showList:)];
    for (int i=0;i<4;i++) {
        modes[i] = [self button:views[i] in:surface action:@selector(selectMode:)];
        [modes[i] setTag:i];
    }
    modeMenu = [self button:@"View" in:surface action:@selector(popup:)];
    mark = [[[LMBarMark alloc] initWithFrame:NSZeroRect] autorelease]; [surface addSubview:mark];
    search = [self field:@"Find fonts" in:surface];
    summary = caption(surface); status = caption(surface); empty = caption(surface);
    title = caption(stage);
    style = [self button:@"Style" in:stage action:@selector(popup:)];
    favorite = [self button:@"Favorite" in:stage action:@selector(favorite:)];
    remove = [self button:@"Move to Trash" in:stage action:@selector(trash:)];
    copyName = [self button:@"Copy name" in:stage action:@selector(copy:)];
    copyGlyph = [self button:@"Copy" in:stage action:@selector(copy:)]; [copyGlyph setTag:2];
    preset = [self button:@"Presets" in:stage action:@selector(popup:)];
    sample = [self field:@"Specimen text" in:stage];
    [sample setStringValue:[ud stringForKey:@"SampleText"] ?: samples[0]];
    slider = [[[LMValueSlider alloc] initWithFrame:NSMakeRect(0,0,200,32)] autorelease];
    [slider setMinValue:12]; [slider setMaxValue:68]; [slider setIntValue:32]; [slider setContinuous:YES];
    [slider setTarget:self]; [slider setAction:@selector(sizeChanged:)];
    [slider setToolTip:@"Specimen size in points"]; [stage addSubview:slider];
    size = [self field:@"Size in points, 12 to 68" in:stage]; [size setStringValue:@"32"];
    [size setTarget:self]; [size setAction:@selector(sizeChanged:)];
    unit = caption(stage); [unit setStringValue:@"pt"];
    inspect = caption(stage); glyph = caption(stage);
    NSString *initial = [[ud stringForKey:@"View"] lowercaseString];
    if ([initial isEqual:@"waterfall"]) mode = LFViewWaterfall;
    if ([initial isEqual:@"repertoire"] || [initial isEqual:@"glyphs"]) mode = LFViewRepertoire;
    if ([initial isEqual:@"metadata"] || [initial isEqual:@"info"]) mode = LFViewMetadata;
    preferredFamily = [([ud stringForKey:@"SelectFamily"] ?: @"Inter") copy];
    page = initial || [ud stringForKey:@"SelectFamily"] ? LMDetail : LMList;
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appearance:)
        name:LMAppearanceDidChangeNotification object:nil];
    [self appearance:nil]; [window center]; [self showWindow:nil];
    // Only an explicit launch argument may start a write, never a saved default.
    NSArray *arguments = [[NSProcessInfo processInfo] arguments];
    NSUInteger flag = [arguments indexOfObject:@"-InstallFont"];
    NSString *path = flag!=NSNotFound && flag+1<[arguments count] ? [arguments objectAtIndex:flag+1] : nil;
    [self begin:path ?: pendingFile];
    [pendingFile release]; pendingFile=nil;
}
- (void)showWindow:(id)sender {
    [window makeKeyAndOrderFront:nil]; [NSApp activateIgnoringOtherApps:YES];
}
- (void)windowWillClose:(NSNotification *)note {
    [[NSUserDefaults standardUserDefaults] setObject:[window utilityGeometry] forKey:@"FontsWindow"];
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(id)app {
    quitting = job!=nil;
    if (job) [job stop:self];
    return quitting ? NSTerminateLater : NSTerminateNow;
}
- (void)appearance:(id)note {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    scale = MAX(1,MIN(2,[ud doubleForKey:@"LumenTextScale"]));
    target = MAX([ud boolForKey:@"LumenTouch"] ? LMSizeTouchTarget : LMSizeTarget,ceil(LMTypeLabelHeight*scale)+LMSpace3);
    rtl = [surface userInterfaceLayoutDirection]==NSUserInterfaceLayoutDirectionRightToLeft;
    for (NSView *parent in [NSArray arrayWithObjects:surface,stage,nil])
        for (id v in [parent subviews]) {
            if ([v isKindOfClass:[LMBarButton class]]) {
                [v setFont:LMFont(LMTypeLabelSize*scale,NO)];
                [v configure:[v command] label:[v title] selected:NO palette:LMPaletteCurrent()];
            } else if ([v isKindOfClass:[NSTextField class]]) {
                [v setFont:LMFont(([v isEditable] ? LMTypeLabelSize : LMTypeCaptionSize)*scale,NO)];
                [v setTextColor:LMColorInk()]; [v setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
                if ([v isEditable]) [v setBackgroundColor:LMColorSurfaceBg()];
            }
        }
    [status setTextColor:LMRawColor(failed ? LMPaletteCurrent().critical : LMPaletteCurrent().mutedStrong)];
    [title setFont:LMFont(LMTypeTitleSize*scale,YES)];
    [familyScroll setBackgroundColor:LMColorSidebarBg()];
    [stageScroll setBackgroundColor:LMRawColor(LMPaletteCurrent().canvas)];
    [familyScroll setScrollTextScale:scale]; [stageScroll setScrollTextScale:scale];
    [self layout];
}
- (void)windowDidResize:(id)note { if (status && scale) [self layout]; }
- (void)message:(NSString *)text error:(BOOL)error {
    failed = error;
    [status setToolTip:text];
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:[status font] forKey:NSFontAttributeName];
    [status setStringValue:LMFit(text ?: @"",MAX(0,NSWidth([status frame])-LMSpace2),attrs)];
    [status setTextColor:LMRawColor(error ? LMPaletteCurrent().critical : LMPaletteCurrent().mutedStrong)];
    if ([text length]) NSAccessibilityPostNotificationWithUserInfo(status,NSAccessibilityAnnouncementRequestedNotification,
        [NSDictionary dictionaryWithObject:text forKey:NSAccessibilityAnnouncementKey]);
}

// One operation owns an immutable source (or a face with its file revision).
// Keep the old snapshot browsable until a complete replacement is available.
- (void)work:(NSDictionary *)request {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    LFFontCatalog *next = [request objectForKey:@"worker"];
    NSMutableDictionary *reply = [NSMutableDictionary dictionary];
    id source = [request objectForKey:@"source"];
    NSString *retry = [request objectForKey:@"retry"], *problem = nil, *path = nil, *name = nil;
    if ([source isKindOfClass:[NSString class]]) {
        if ([next installFontFileAtPath:source installedFamily:&name installedPath:&path error:&problem]) {
            [reply setObject:name forKey:@"name"]; [reply setObject:path forKey:@"path"];
            if (problem) [reply setObject:[next userFontsDirectory] forKey:@"retry"];
        }
    } else if (source) {
        if ([next removeUserFontFace:source error:&problem]) {
            [reply setObject:[source filePath] forKey:@"removed"];
            if (problem) [reply setObject:[[source filePath] stringByDeletingLastPathComponent] forKey:@"retry"];
        }
    } else if (retry && ![next refreshCache:retry]) {
        [reply setObject:retry forKey:@"retry"];
        problem = @"Cache unavailable. Check permissions and refresh.";
    }
    if ([next reloadCatalog]) [reply setObject:next forKey:@"catalog"];
    else if (!problem) problem = path ? @"Installed. Refresh to see the file." :
        [reply objectForKey:@"removed"] ? @"Moved to Trash. Refresh the list." : @"Catalog unavailable. Try Refresh.";
    if (problem) [reply setObject:problem forKey:@"error"];
    [self performSelectorOnMainThread:@selector(finished:) withObject:reply waitUntilDone:YES];
    [pool drain];
}
- (void)begin:(id)source {
    if (job || (source && retryDirectory)) return;
    NSMutableDictionary *request = [NSMutableDictionary dictionary];
    if ([source isKindOfClass:[NSString class]]) source = [[source copy] autorelease];
    if (source) [request setObject:source forKey:@"source"];
    else if (retryDirectory) [request setObject:retryDirectory forKey:@"retry"];
    NSString *task = source ? ([source isKindOfClass:[NSString class]] ? @"Installing font…" : @"Moving file to Trash…") : @"Reading fonts…";
    worker = [[[LFFontCatalog alloc] init] autorelease];
    [request setObject:worker forKey:@"worker"];
    job = [LMActivity begin:task owner:self show:@selector(showWindow:) stop:@selector(stop:)];
    [self message:task error:NO]; [self layout];
    [NSThread detachNewThreadSelector:@selector(work:) toTarget:self withObject:request];
}
- (void)finished:(NSDictionary *)reply {
    BOOL initial = !catalog;
    NSString *path = [reply objectForKey:@"path"], *problem = [reply objectForKey:@"error"];
    if ([reply objectForKey:@"catalog"]) {
        [catalog release]; catalog = [[reply objectForKey:@"catalog"] retain];
    }
    [retryDirectory release]; retryDirectory = [[reply objectForKey:@"retry"] copy];
    if (path) {
        scope = LFCollectionAll; page = LMDetail;
        [search setStringValue:@""];
        [preferredFamily release]; preferredFamily = [[reply objectForKey:@"name"] copy];
        [preferredPath release]; preferredPath = [path copy]; preferredIndex = 0;
    }
    [job finish]; job = nil; worker = nil;
    [self filter];
    NSString *result = path ? [NSString stringWithFormat:@"Installed %@ for you.",[path lastPathComponent]] :
        [reply objectForKey:@"removed"] ? @"Moved to Trash. Restore in Files." :
        [NSString stringWithFormat:@"%lu faces",(unsigned long)[catalog totalFaceCount]];
    if (path && ![[face filePath] isEqual:path] && !problem) problem = @"Installed. Refresh to see the new face.";
    [self message:problem ?: result error:problem!=nil];
    if (path) [stage scrollPoint:NSZeroPoint];
    if (initial && ([window firstResponder]==window || [window firstResponder]==collection))
        [window makeFirstResponder:[rows isHiddenOrHasHiddenAncestor] ? (id)style : (id)rows];
    if (quitting) [NSApp replyToApplicationShouldTerminate:YES];
}
- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename {
    if (job || retryDirectory || pendingFile || ![filename length]) return NO;
    if (!window) { pendingFile = [filename copy]; return YES; }
    [self showWindow:nil]; [self begin:filename]; return YES;
}
- (void)stop:(id)sender {
    [worker cancel];
    [refresh setEnabled:NO];
    [self message:@"Stopping…" error:NO];
}
- (void)refresh:(id)sender {
    if (job) [job stop:sender];
    else [self begin:nil];
}
- (void)trash:(id)sender { if ([face isUserInstalled]) [self begin:face]; }
- (void)openInstallPanel:(id)sender {
    if (job || retryDirectory) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setTitle:@"Install Font for This User"]; [panel setPrompt:@"Install"];
    [panel setCanChooseFiles:YES]; [panel setCanChooseDirectories:NO]; [panel setAllowsMultipleSelection:NO];
    if ([panel runModalForTypes:[NSArray arrayWithObjects:@"ttf",@"otf",@"ttc",nil]]==NSOKButton && [panel filename])
        [self begin:[panel filename]];
}
- (void)filter {
    NSArray *next = [catalog familiesInCollection:scope matchingQuery:[search stringValue]] ?: [NSArray array];
    NSArray *keys = [next valueForKey:@"name"];
    NSUInteger i = [keys indexOfObject:preferredFamily];
    if (i==NSNotFound && family) i = [keys indexOfObject:[family name]];
    if (i==NSNotFound && [next count]) i=0;
    family = i<[next count] ? [next objectAtIndex:i] : nil;
    NSMutableArray *choices = [NSMutableArray array];
    face = nil;
    for (LFTypefaceFace *f in [family faces]) {
        if (scope==LFCollectionUser && ![f isUserInstalled]) continue;
        [choices addObject:f];
        if ([[f filePath] isEqual:preferredPath] && [f faceIndex]==preferredIndex) face = f;
    }
    NSString *query = [[search stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([query length] && [[family name] rangeOfString:query options:NSCaseInsensitiveSearch].location==NSNotFound &&
        ![face matches:query]) {
        for (LFTypefaceFace *candidate in choices)
            if ([candidate matches:query]) { face=candidate; break; }
    }
    if (!face) face = [choices firstObject];
    [faces release]; faces = [choices copy];
    [results release]; results = [next retain];
    rows->items = results; rows->catalog = catalog;
    [rows publishRows:keys selected:[family name]];
    [self layout];
    if (family) [rows scrollRectToVisible:[rows rectForRow:i]];
}
- (void)chooseFamily:(NSUInteger)i open:(BOOL)open {
    if (i>=[results count]) return;
    LFTypefaceFamily *item = [results objectAtIndex:i];
    [preferredFamily release]; preferredFamily = [[item name] copy];
    if (item!=family) { [preferredPath release]; preferredPath = nil; }
    if (open) page = LMDetail;
    [self filter];
    if (open) {
        [stage scrollPoint:NSZeroPoint];
        [window makeFirstResponder:mode==LFViewRepertoire ? (id)grid : (id)style];
        if (mode==LFViewRepertoire) [grid scrollRectToVisible:[grid rectForRow:[grid lumenAccessibilityFocusIndex]]];
    }
}
- (void)scope:(id)sender {
    scope = [sender tag]; page = LMList; [self filter]; [window makeFirstResponder:rows];
}
- (void)toggle:(LFTypefaceFamily *)item {
    if (!item || job) return;
    BOOL old = [catalog isFavoriteFamily:[item name]];
    if ([catalog toggleFavoriteFamily:[item name]]==old) {
        [self message:@"Couldn’t save favorites. Check permissions." error:YES]; return;
    }
    if (scope==LFCollectionFavorites && item==family && [results count]>1) {
        NSUInteger i = [results indexOfObject:item];
        [preferredFamily release];
        preferredFamily = [[[results objectAtIndex:i+1<[results count] ? i+1 : i-1] name] copy];
    }
    [self filter];
    if (!family) [self showList:nil];
}
- (void)favorite:(id)sender { [self toggle:family]; }
- (void)copy:(id)sender {
    NSString *text = [sender tag]==1 ? [sample stringValue] : [sender tag]==2 ?
        [NSString stringWithCharacters:&grid->current length:1] : [face fullName];
    NSView *anchor = [sender tag]==2 ? copyGlyph : copyName;
    LMCopyPlainText(text,anchor,[anchor bounds]);
}
- (void)chooseStyle:(id)sender {
    LFTypefaceFace *choice = [sender representedObject];
    if (![faces containsObject:choice]) return;
    [preferredPath release]; preferredPath = [[choice filePath] copy]; preferredIndex = [choice faceIndex];
    [preferredFamily release]; preferredFamily = [[choice family] copy];
    face = choice; [self updateStage];
}
- (void)choosePreset:(id)sender {
    [window makeFirstResponder:sample]; [sample setStringValue:samples[[sender tag]]];
    [[sample currentEditor] setString:[sample stringValue]]; [self updateStage];
}
- (void)popup:(LMBarButton *)sender {
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:[sender command]] autorelease];
    if (sender==style) {
        for (LFTypefaceFace *f in faces) {
            NSString *name = [f isUserInstalled] ? [NSString stringWithFormat:@"%@ · %@",[f style],
                [[f filePath] lastPathComponent]] : [f style];
            NSMenuItem *item = command(menu,name,self,@selector(chooseStyle:),@"",0);
            [item setRepresentedObject:f]; [item setState:f==face];
        }
    } else {
        for (int i=0;i<(sender==collection ? 7 : 4);i++) {
            NSString *name = sender==collection ? [NSString stringWithFormat:@"%@   %lu",collections[i],
                (unsigned long)[catalog countForCollection:i]] : sender==preset ? presets[i] : views[i];
            SEL action = sender==collection ? @selector(scope:) : sender==preset ? @selector(choosePreset:) : @selector(selectMode:);
            [command(menu,name,self,action,@"",i) setState:sender==collection ? scope==i :
                sender==preset ? [[sample stringValue] isEqual:samples[i]] : mode==i];
        }
    }
    [sender showMenu:menu];
}
- (void)showList:(id)sender {
    page=LMList; [self layout]; [window makeFirstResponder:rows];
    if (compact && !job && !failed)
        [status setStringValue:[NSString stringWithFormat:@"%lu faces",(unsigned long)[catalog totalFaceCount]]];
    if (family) [rows scrollRectToVisible:[rows rectForRow:[results indexOfObject:family]]];
}
- (void)find:(id)sender { [self showList:nil]; [search selectText:nil]; }
- (void)selectMode:(id)sender {
    if (!face) { [self find:nil]; return; }
    if (mode==LFViewRepertoire && !job && !failed && !(compact && page==LMList))
        [status setStringValue:[NSString stringWithFormat:@"%lu faces",(unsigned long)[catalog totalFaceCount]]];
    animate = mode!=[sender tag]; mode = [sender tag]; page=LMDetail;
    [self layout]; [stage scrollPoint:NSZeroPoint];
    if (mode==LFViewRepertoire && face) {
        [window makeFirstResponder:grid];
        [grid scrollRectToVisible:[grid rectForRow:[grid lumenAccessibilityFocusIndex]]];
    }
    else [window makeFirstResponder:[mark isHidden] ? modeMenu : modes[mode]];
}
- (void)zoom:(id)sender {
    [slider setIntValue:[sender tag] ? [slider intValue]+[sender tag] : 32]; [self sizeChanged:slider];
}
- (void)sizeChanged:(id)sender {
    if (sender==size) {
        NSScanner *scanner = [NSScanner scannerWithString:[size stringValue]];
        int value;
        if (![scanner scanInt:&value] || ![scanner isAtEnd] || value<12 || value>68) {
            [self message:@"Enter a whole size from 12 to 68 pt." error:YES]; [size selectText:nil]; return;
        }
        [slider setIntValue:value];
    }
    if ([[status stringValue] hasPrefix:@"Enter a whole"]) [self message:@"" error:NO];
    [slider setIntValue:lround([slider doubleValue])];
    [size setIntValue:[slider intValue]]; [self updateStage];
}
- (void)controlTextDidChange:(NSNotification *)note {
    if ([note object]==search) [self filter];
    if ([note object]==sample) [self updateStage];
}
- (BOOL)handleKey:(NSEvent *)event {
    NSString *key = [event charactersIgnoringModifiers];
    if (![key length]) return NO;
    unichar c = [key characterAtIndex:0];
    NSUInteger flags = [event modifierFlags];
    NSResponder *focus = [window firstResponder];
    if (flags & NSAlternateKeyMask) {
        if (c==NSLeftArrowFunctionKey && compact && page==LMDetail) { [self showList:nil]; return YES; }
        return NO;
    }
    if (flags & (NSControlKeyMask|NSCommandKeyMask)) {
        if (c=='r') { if (!job && ![event isARepeat]) [self refresh:nil]; return YES; }
        if (c=='i') { if (![event isARepeat]) [self openInstallPanel:nil]; return YES; }
        if (c=='f') { [self find:nil]; return YES; }
        if (c=='d') { if (![event isARepeat]) [self favorite:nil]; return YES; }
        if (c>='1' && c<='4') { [self selectMode:modes[c-'1']]; return YES; }
        if (c=='=' || c=='+' || c=='-' || c=='0') {
            [slider setIntValue:c=='0' ? 32 : [slider intValue]+(c=='-' ? -4 : 4)];
            [self sizeChanged:slider]; return YES;
        }
        if (c=='c' && focus==grid && [copyGlyph isEnabled]) { [self copy:copyGlyph]; return YES; }
        return NO;
    }
    if (c==NSF6FunctionKey) {
        if (focus!=rows && focus!=collection && focus!=install && focus!=(id)[search currentEditor]) [self showList:nil];
        else if (family) [self chooseFamily:[results indexOfObject:family] open:YES];
        return YES;
    }
    if (c=='\t' || c==NSBackTabCharacter) {
        NSUInteger n = [focusOrder count];
        if (!n) return NO;
        NSInteger i = [focusOrder indexOfObjectIdenticalTo:focus];
        for (NSUInteger k=0;k<n;k++)
            if ([[focusOrder objectAtIndex:k] isKindOfClass:[NSTextField class]] &&
                [[focusOrder objectAtIndex:k] currentEditor]==(id)focus) i=k;
        BOOL previous = (flags & NSShiftKeyMask) || c==NSBackTabCharacter;
        NSView *v = [focusOrder objectAtIndex:i==NSNotFound ? 0 : (i+n+(previous ? -1 : 1))%n];
        if (v==rows && family) [rows scrollRectToVisible:[rows rectForRow:[results indexOfObject:family]]];
        else if (v==grid) [grid scrollRectToVisible:[grid rectForRow:[grid lumenAccessibilityFocusIndex]]];
        else [v scrollRectToVisible:[v bounds]];
        [window makeFirstResponder:v];
        return YES;
    }
    if (focus && focus==(id)[search currentEditor]) {
        if (c==27) { [search setStringValue:@""]; [self filter]; [window makeFirstResponder:rows]; return YES; }
        if (c=='\r' || c==NSDownArrowFunctionKey) {
            [window makeFirstResponder:rows];
            if (c=='\r' && family) [self chooseFamily:[results indexOfObject:family] open:YES];
            return YES;
        }
    }
    if (c==27) {
        if (focus==[size currentEditor]) [size setIntValue:[slider intValue]];
        if ([focus isKindOfClass:[NSText class]]) [window makeFirstResponder:style];
        else [self showList:nil];
        return YES;
    }
    if (focus==slider) return [(LMValueSlider *)slider adjustForKey:c];
    if ([focus isKindOfClass:[NSText class]]) return NO;
    if (focus==rows && c==' ') { if (![event isARepeat]) [self favorite:nil]; return YES; }
    if ((focus==modeMenu || (focus==modes[mode])) && (c==NSLeftArrowFunctionKey || c==NSRightArrowFunctionKey)) {
        [self selectMode:modes[(mode+((c==NSLeftArrowFunctionKey)^rtl ? 3 : 1))%4]]; return YES;
    }
    if (c==NSPageUpFunctionKey || c==NSPageDownFunctionKey) {
        NSView *document = focus==rows ? (NSView *)rows : stage;
        NSRect r = [document visibleRect];
        [document scrollPoint:NSMakePoint(0,NSMinY(r)+(c==NSPageUpFunctionKey ? -1 : 1)*NSHeight(r)*.85)];
        return YES;
    }
    return NO;
}

- (void)layout {
    LMPalette p = LMPaletteCurrent();
    CGFloat header = LMHeaderClass() ? LMSizeHeader : 0;
    NSRect b = [surface bounds];
    CGFloat bar = target+2*LMSpace2, top = header+bar;
    LFSurface *root = (LFSurface *)surface;
    root->toolbar = NSMakeRect(0,header,NSWidth(b),bar);
    LMColumnOptions options = {.hasList=YES,.page=page,.listMin=LMLayoutListMin*scale,
        .detailMin=LMLayoutDetailMin*scale,.rtl=rtl};
    LMLayout panes = LMColumns(NSMakeRect(0,top,NSWidth(b),NSHeight(b)-top-bar),options);
    NSRect left = panes.list, right = panes.detail;
    root->sidebar = left;
    BOOL list = !NSIsEmptyRect(left), detail = !NSIsEmptyRect(right);
    compact = !list || !detail;
    CGFloat y = header+LMSpace2, x = NSMinX(left)+LMSpace2, w = NSWidth(left)-LMSpace4;
    CGFloat installW = MIN(w*.44,ceil(92*scale));
    put(collection,list ? NSMakeRect(x,y,w-installW-LMSpace2,target) : NSZeroRect);
    [collection configure:[NSString stringWithFormat:@"Collection, %@",collections[scope]] label:[collections[scope] stringByAppendingString:@"  ▾"] selected:NO palette:p];
    put(install,list ? NSMakeRect(x+w-installW,y,installW,target) : NSZeroRect);
    [install setEnabled:!job && !retryDirectory];
    put(search,list ? NSMakeRect(x,top+LMSpace2,w,target) : NSZeroRect);
    put(familyScroll,list ? NSMakeRect(NSMinX(left),top+bar,NSWidth(left),NSHeight(left)-bar) : NSZeroRect);
    rows->step = ceil(LMTypeLabelHeight*2*scale)+LMSpace4;
    rows->target = target; rows->scale = scale; rows->compact = compact; rows->rtl = rtl;
    NSSize viewport = [familyScroll contentSize];
    [rows setFrameSize:NSMakeSize(viewport.width,MAX(viewport.height,[results count]*rows->step))];
    [rows setNeedsDisplay:YES];
    put(empty,list && !family ? NSMakeRect(x+LMSpace2,top+bar+LMSpace4,w-LMSpace4,target) : NSZeroRect);
    [empty setStringValue:job ? @"Reading fonts…" : [search stringValue].length ? @"No matches. Esc clears search." :
        scope==LFCollectionFavorites ? @"Use ☆ to save a family." : @"No fonts in this collection."];
    CGFloat footer = NSHeight(b)-bar+LMSpace2;
    put(summary,compact ? NSZeroRect : NSMakeRect(x+LMSpace2,footer+LMSpace2,w-LMSpace4,target));
    [summary setStringValue:[NSString stringWithFormat:@"%lu %@",(unsigned long)[results count],
        [results count]==1 ? @"family" : @"families"]];
    CGFloat start = compact ? LMSpace2 : NSMinX(right)+LMSpace4;
    CGFloat end = compact ? NSWidth(b)-LMSpace2 : NSMaxX(right)-LMSpace2;
    CGFloat refreshW = MIN((end-start)*.38,88*scale);
    put(refresh,NSMakeRect(end-refreshW,footer,refreshW,target));
    [refresh configure:job ? @"Stop" : @"Refresh" label:job ? @"Stop" : @"Refresh" selected:NO palette:p];
    [refresh setEnabled:!job || [job canStop]];
    CGFloat statusW = end-start-refreshW-LMSpace2;
    put(status,NSMakeRect(start,footer+MAX(0,(target-LMTypeCaptionHeight*scale)/2),statusW,target));
    x = NSMinX(right)+LMSpace2; w = NSWidth(right)-LMSpace4;
    CGFloat backW = MIN(w*.32,100*scale);
    [back configure:@"Back to families" label:backW<90*scale ? @"Back" : @"Families" selected:NO palette:p];
    put(back,compact && detail ? NSMakeRect(x,y,backW,target) : NSZeroRect);
    if (compact) { x+=backW; w-=backW; }
    BOOL tabs = detail && w>=368*scale;
    put(modeMenu,detail && !tabs ? NSMakeRect(x,y,w,target) : NSZeroRect);
    [modeMenu configure:@"Choose view" label:[views[mode] stringByAppendingString:@"  ▾"] selected:NO palette:p];
    NSRect tabsRect = NSMakeRect(x,y,MIN(460*scale,w),target+LMSpace2);
    put(mark,tabs ? tabsRect : NSZeroRect);
    for (int i=0;i<4;i++) {
        NSRect slot = LMGridCell(NSMakeRect(x,y,NSWidth(tabsRect),target),4,1,rtl ? 3-i : i,0);
        put(modes[i],tabs ? slot : NSZeroRect);
        [modes[i] configure:views[i] label:views[i] selected:i==mode palette:p];
        if (tabs && i==mode) [mark selectRect:NSOffsetRect(slot,-x,-y+LMSpace2) color:p.accentText animated:animate];
    }
    animate = NO;
    put(stageScroll,detail && face ? right : NSZeroRect);
    if (face) [self updateStage];
    [surface setNeedsDisplay:YES];
    NSMutableArray *order = [NSMutableArray array];
    for (NSView *v in [NSArray arrayWithObjects:collection,install,search,rows,back,tabs ? modes[mode] : modeMenu,
         style,favorite,copyName,remove,sample,preset,slider,size,grid,copyGlyph,refresh,nil]) {
        if (![v isHiddenOrHasHiddenAncestor] && (![v isKindOfClass:[NSControl class]] || [(NSControl *)v isEnabled]))
            [order addObject:v];
    }
    [focusOrder release]; focusOrder = [order copy];
    NSResponder *focus = [window firstResponder];
    if ([focus isKindOfClass:[NSView class]] && [(NSView *)focus isHiddenOrHasHiddenAncestor])
        [window makeFirstResponder:list ? (id)rows : (id)back];
}

// Measured lines are real accessibility children. The preview uses the
// selected face at its actual point size, independent of interface scale.
- (CGFloat)line:(NSString *)text font:(NSFont *)font color:(unsigned)ink at:(NSRect)box wrap:(BOOL)wrap {
    NSTextField *v = caption(stage);
    [lines addObject:v]; [v setFont:font]; [v setTextColor:LMRawColor(ink)];
    [v setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
    [v setStringValue:text ?: @"—"];
    if (!wrap) {
        [v setStringValue:LMFit([v stringValue],MAX(1,NSWidth(box)-LMSpace2),
            [NSDictionary dictionaryWithObject:font forKey:NSFontAttributeName])];
    }
    if (wrap) {
        [[v cell] setWraps:YES]; [[v cell] setLineBreakMode:NSLineBreakByWordWrapping];
    }
    NSDictionary *attributes = [NSDictionary dictionaryWithObject:font forKey:NSFontAttributeName];
    CGFloat height = ceil([[v stringValue] boundingRectWithSize:NSMakeSize(NSWidth(box)-LMSpace3,100000)
        options:wrap ? NSStringDrawingUsesLineFragmentOrigin : 0 attributes:attributes].size.height)+LMSpace1;
    box.size.height = MAX(height,NSHeight(box));
    [v setFrame:box];
    return NSMaxY(box);
}
- (void)inspectGlyph {
    unichar c = grid->current;
    BOOL present = [face covers:c];
    [glyph setStringValue:present ? [NSString stringWithCharacters:&c length:1] : @"×"];
    [glyph setFont:present ? [face appKitFontOfSize:LMTypeDisplaySize] : LMFont(LMTypeTitleSize,NO)];
    [glyph setTextColor:LMColorAccentText()];
    [inspect setStringValue:NSWidth([inspect frame])<200*scale ? [NSString stringWithFormat:@"U+%04X",c] :
        [NSString stringWithFormat:@"U+%04X   ·   %u%@",c,c,present ? @"" : @"   Missing"]];
    [copyGlyph setEnabled:present];
    if (mode==LFViewRepertoire && !job && !failed && !(compact && page==LMList))
        [status setStringValue:[NSString stringWithFormat:@"U+%04X%@",c,present ? @"" : @"   Missing"]];
}
- (void)readInfo:(LFTypefaceFace *)item {
    [item ensureMetadataLoaded];
    [self performSelectorOnMainThread:@selector(infoReady:) withObject:item waitUntilDone:NO];
}
- (void)infoReady:(LFTypefaceFace *)item {
    if (item!=pendingInfo) return;
    [pendingInfo release]; pendingInfo=nil;
    if (mode==LFViewMetadata && item==face) [self updateStage];
}
- (void)updateStage {
    if (!face) return;
    LMPalette p = LMPaletteCurrent();
    NSSize viewport = [stageScroll contentSize];
    CGFloat inset = LMPageInset(viewport.width), x = inset, y = inset, w = MAX(1,viewport.width-2*inset);
    CGFloat gap = LMSpace2, h = LMTypeTitleHeight*scale;
    BOOL tight = w<490*scale, user = [face isUserInstalled];
    [lines makeObjectsPerformSelector:@selector(removeFromSuperview)]; [lines removeAllObjects];
    [title setStringValue:[family name]]; [title setToolTip:[face fullName]];
    put(title,NSMakeRect(x,y,w,h));
    y+=h+gap;
    BOOL tiny = w<240*scale;
    [copyName configure:@"Copy font name" label:tiny ? @"Copy" : @"Copy name" selected:NO palette:p];
    BOOL saved = [catalog isFavoriteFamily:[family name]];
    [favorite configure:saved ? @"Remove from Favorites" : @"Add to Favorites"
        label:tiny ? (saved ? @"★" : @"☆") : saved ? @"★ Saved" : @"☆ Favorite" selected:saved palette:p];
    [favorite setEnabled:!job]; [remove setEnabled:!job && !retryDirectory];
    [remove setToolTip:[NSString stringWithFormat:@"Move %@ and all its faces to Trash",[[face filePath] lastPathComponent]]];
    NSString *choice = [NSString stringWithFormat:@"%@%@  ▾",[face style],user ? @" · User" : @""];
    [style configure:[NSString stringWithFormat:@"Style, %@%@",[face style],user ? @" · User" : @""] label:choice selected:NO palette:p];
    CGFloat actions = MIN(w,220*scale);
    put(style,NSMakeRect(x,y,tight ? w : w-actions-gap,target));
    if (tight) y+=target+gap;
    NSRect group = NSMakeRect(tight ? x : x+w-actions,y,tight ? w : actions,target);
    put(favorite,LMGridCell(group,2,1,0,gap)); put(copyName,LMGridCell(group,2,1,1,gap));
    y+=target+gap;
    put(remove,user ? NSMakeRect(x,y,MIN(w,156*scale),target) : NSZeroRect);
    if (user) {
        CGFloat lead = MIN(w,156*scale)+gap;
        if (w-lead<150*scale) { lead=0; y+=target; }
        y=[self line:[NSString stringWithFormat:@"%@  ·  Entire file",[[face filePath] lastPathComponent]]
            font:LMFont(LMTypeCaptionSize*scale,NO) color:p.mutedStrong at:NSMakeRect(x+lead,y,w-lead,target) wrap:YES]+gap;
    }
    BOOL specimen = mode==LFViewSpecimen, editable = specimen || mode==LFViewWaterfall, repertoire = mode==LFViewRepertoire;
    CGFloat presetW = MIN(w*.44,100*scale);
    put(sample,editable ? NSMakeRect(x,y,w-presetW-gap,target) : NSZeroRect);
    put(preset,editable ? NSMakeRect(x+w-presetW,y,presetW,target) : NSZeroRect);
    [preset configure:@"Text presets" label:tiny ? @"Text ▾" : @"Presets ▾" selected:NO palette:p];
    if (editable) y+=target+gap;
    CGFloat sizeW = 54*scale, unitW = 24*scale;
    put(slider,specimen ? NSMakeRect(x,y,w-sizeW-unitW-2*gap,target) : NSZeroRect);
    put(size,specimen ? NSMakeRect(x+w-sizeW-unitW-gap,y,sizeW,target) : NSZeroRect);
    put(unit,specimen ? NSMakeRect(x+w-unitW,y+gap,unitW,target) : NSZeroRect);
    if (specimen) y+=target+gap;
    y+=gap;
    put(glyph,repertoire ? NSMakeRect(x,y,LMSpace10,LMTypeDisplayHeight+gap) : NSZeroRect);
    put(inspect,repertoire ? NSMakeRect(x+LMSpace10,y+LMSpace6,w-LMSpace10-62*scale,target) : NSZeroRect);
    put(copyGlyph,repertoire ? NSMakeRect(x+w-62*scale,y+LMSpace4,62*scale,target) : NSZeroRect);
    [grid setHidden:!repertoire]; grid->face = face;
    NSFont *small = LMFont(LMTypeCaptionSize*scale,YES);
    NSString *text = [[sample stringValue] length] ? [sample stringValue] : samples[0];
    if (editable) {
        if (specimen) {
            y = [self line:text font:[face appKitFontOfSize:[slider intValue]] color:p.ink at:NSMakeRect(x,y,w,0) wrap:YES]+LMSpace5;
            CGFloat offset = w >= 560 ? 164 : 0;
            if (offset) {
                [self line:@"Ag" font:[face appKitFontOfSize:96] color:p.accentText
                    at:NSMakeRect(x,y,offset,0) wrap:NO];
            }
            y = [self line:@"Character set" font:small color:p.accentText at:NSMakeRect(x+offset,y,w-offset,0) wrap:NO]+gap;
            for (NSString *s in [NSArray arrayWithObjects:@"ABCDEFGHIJKLMNOPQRSTUVWXYZ",
                @"abcdefghijklmnopqrstuvwxyz",@"0123456789    ! ? @ # $ % & * ( ) — – … « »",nil])
                y = [self line:s font:[face appKitFontOfSize:20] color:p.ink at:NSMakeRect(x+offset,y,w-offset,0) wrap:YES];
            y+=LMSpace4;
            y = [self line:@"Optical scale" font:small color:p.accentText at:NSMakeRect(x,y,w,0) wrap:NO]+gap;
        }
        int points[] = {24,16,12,11,13,16,20,26,34,44,56};
        for (int i=specimen ? 0 : 3;i<(specimen ? 3 : 11);i++) {
            CGFloat lead = 58*scale, lineH = MAX(LMTypeLabelHeight*scale,ceil(points[i]*1.35));
            [self line:[NSString stringWithFormat:@"%d pt",points[i]] font:small color:p.mutedStrong
                at:NSMakeRect(x,y+MAX(0,(lineH-LMTypeLabelHeight*scale)/2),lead,0) wrap:NO];
            y = [self line:text font:[face appKitFontOfSize:points[i]] color:p.ink
                at:NSMakeRect(x+lead,y,w-lead,lineH) wrap:NO]+gap;
        }
    } else if (repertoire) {
        [self inspectGlyph]; y+=LMTypeDisplayHeight+LMSpace4;
        NSUInteger columns = MAX(1,floor(w/MAX(target,LMSpace8)));
        CGFloat cell = floor(w/columns);
        grid->layout.columns = columns; grid->layout.cell = grid->layout.stride = NSMakeSize(cell,cell);
        CGFloat height = ceil((double)grid->layout.count/columns)*cell;
        put(grid,NSMakeRect(x,y,w,height)); [grid setNeedsDisplay:YES]; y+=height;
    } else {
        if (![face metadataLoaded]) {
            if (pendingInfo!=face) {
                [metadata cancelAllOperations]; [pendingInfo release]; pendingInfo=[face retain];
                [metadata addOperation:[[[NSInvocationOperation alloc] initWithTarget:self
                    selector:@selector(readInfo:) object:face] autorelease]];
            }
            [stage setFrameSize:viewport];
            return;
        }
        NSArray *names = [@"Family|Style|Full name|PostScript|Format|Weight|Slant|Spacing|Foundry|Version|Coverage|Scope|File size|File|Designer|Manufacturer|Locales|Copyright|License" componentsSeparatedByString:@"|"];
        NSArray *values = [NSArray arrayWithObjects:[face family],[face style],[face fullName],[face postscriptName],
            [face fontFormat],[face weightLabel],[face slantLabel],[face spacingLabel],[face foundry],[face versionString],
            [NSString stringWithFormat:@"%ld Unicode characters",(long)[face glyphCount]],
            user ? @"User installed" : @"System",[face formattedFileSize],[face filePath],
            [face designer] ?: @"",[face manufacturer] ?: @"",[[face languages] componentsJoinedByString:@", "],
            [face copyrightNotice] ?: @"",[face licenseInfo] ?: @"",nil];
        for (NSUInteger i=0;i<[names count];i++) {
            NSString *value = [values objectAtIndex:i];
            CGFloat lead = tight ? 0 : 145*scale;
            CGFloat end = [self line:[names objectAtIndex:i] font:small color:p.accentText
                at:NSMakeRect(x,y,tight ? w : lead,0) wrap:NO];
            y = [self line:[value length] ? value : @"—" font:LMFont(LMTypeLabelSize*scale,NO) color:p.ink
                at:NSMakeRect(x+lead,tight ? end : y,w-lead,0) wrap:YES]+gap;
        }
    }
    [stage setFrameSize:NSMakeSize(viewport.width,MAX(viewport.height,y+inset))];
    [stage setNeedsDisplay:YES];
}
@end
