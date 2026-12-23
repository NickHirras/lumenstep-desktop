// SPDX-License-Identifier: GPL-2.0-or-later
#import "GormWorkspaceParts.h"
#import "GormDocumentWindow.h"
#import "GormViewEditor.h"
#import "LumenTokens.h"
#import "GormViewWindow.h"
#import "GormDocumentController.h"
#import "GormViewWithSubviewsEditor.h"
#import <GNUstepGUI/GSTheme.h>

static const CGFloat Header=LMSizeHeader, Left=256, Right=300;
static NSMutableArray *workspaces;

@implementation GormDocumentWindow (LumenHeaderDocument)
- (NSString *)lumenDocumentTitle {
    GormWorkspace *w=[GormWorkspace workspaceForDocument:_document];
    NSString *name=w && w->document ? [w->document displayName] : nil;
    return [name length] ? name : @"Interface Builder";
}
@end

@interface GormInspectorsManager (LumenWorkspace)
- (NSArray *)modeNames;
- (NSInteger)modeIndex;
- (NSString *)inspectorTitle;
- (NSView *)inspectorBox;
- (NSView *)buttonBox;
@end
@implementation GormInspectorsManager (LumenWorkspace)
- (NSArray *)modeNames {
    NSMutableArray *names=[NSMutableArray array];
    for (NSMenuItem *item in [popup itemArray])
        [names addObject:[[item title] isEqual:@"Custom Class"] ? @"Class" : [item title]];
    return names;
}
- (NSInteger)modeIndex { return current; }
- (NSString *)inspectorTitle { return [panel title]; }
- (NSView *)inspectorBox { return inspectorView; }
- (NSView *)buttonBox { return buttonView; }
@end

// Scroll views own the column backgrounds, so short content does not show a seam.
static NSScrollView *scroller(NSView *content, NSRect frame, int hex, unsigned mask) {
    NSScrollView *scroll=[[[NSScrollView alloc] initWithFrame:frame] autorelease];
    [scroll setHasVerticalScroller:YES];
    [scroll setAutohidesScrollers:YES];
    [scroll setBorderType:NSNoBorder];
    [scroll setDrawsBackground:YES];
    [scroll setBackgroundColor:LMColor(hex)];
    [scroll setAutoresizingMask:mask];
    [scroll setDocumentView:content];
    return scroll;
}

@interface GormWorkspace (Private)
- (void)buildInWindow:(NSWindow *)window pages:(NSBox *)box;
- (void)layoutHeaderControls;
- (void)showInspector:(GormInspectorsManager *)manager;
- (void)layoutMenus;
- (BOOL)holds:(NSWindow *)window;
- (NSDate *)dateOnDisk;
- (void)noteFileDate;
@end

@interface GormColumn : NSView
@end
@implementation GormColumn
- (BOOL)isFlipped { return YES; }
@end

// Gorm's inspector files keep their layout. Only the drawing of groups and forms changes.
@interface GormCard : NSBox
@end
@implementation GormCard
- (void)drawRect:(NSRect)dirty {
    if ([self boxType]==NSBoxSeparator) { LMFill([self borderRect],GormRule,0); return; }
    if ([self borderType]==NSNoBorder && [self titlePosition]==NSNoTitle) return;
    NSRect r=[self borderRect];
    LMFill(r,0xdde4ef,8);
    LMFill(NSInsetRect(r,1,1),0xffffff,7);
    if ([self titlePosition]==NSNoTitle) return;
    NSRect t=[self titleRect];
    CGFloat w=[[self title] sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(11,YES) forKey:NSFontAttributeName]].width;
    LMFill(NSMakeRect(NSMinX(r)+9,NSMaxY(r)-5,w+8,5),0xffffff,0);
    LMFill(NSMakeRect(NSMinX(r)+9,NSMaxY(r),w+8,5),0xfafbfe,0);
    LMLabel([self title],NSMinX(r)+13,NSMinY(t),w+8,11,YES,0x5d6a80);
}
@end
@interface GormFormCell : NSFormCell
@end
@implementation GormFormCell
- (void)_drawBorderAndBackgroundWithFrame:(NSRect)frame inView:(NSView *)view {
    frame.origin.x+=_displayedTitleWidth+3;
    frame.size.width-=_displayedTitleWidth+3;
    LMFill(frame,0xcbd2e0,5);
    LMFill(NSInsetRect(frame,1,1),0xffffff,4);
}
@end

static void fitTitle(NSButtonCell *cell, CGFloat width) {
    if (![cell respondsToSelector:@selector(imagePosition)] || ![[cell title] length]) return;
    for (CGFloat size=[[cell font] pointSize];size>9 && [cell cellSize].width>width;size-=.5)
        [cell setFont:[NSFont systemFontOfSize:size-.5]];
}
static void restyle(NSView *view) {
    if ([view class]==[NSBox class]) object_setClass(view,[GormCard class]);
    if ([view isKindOfClass:[NSForm class]])
        for (id cell in [(NSMatrix *)view cells]) if ([cell class]==[NSFormCell class]) object_setClass(cell,[GormFormCell class]);
    if ([view isKindOfClass:[NSMatrix class]])
        for (id cell in [(NSMatrix *)view cells]) fitTitle(cell,[(NSMatrix *)view cellSize].width);
    else if ([view isKindOfClass:[NSButton class]] && ![view isKindOfClass:[NSPopUpButton class]]) fitTitle([(NSButton *)view cell],NSWidth([view bounds]));
    else if ([view isKindOfClass:[NSTextField class]] && ![(NSTextField *)view isEditable]) {
        NSTextField *tf=(NSTextField *)view;
        NSString *txt=[[tf stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([txt caseInsensitiveCompare:@"Not Applicable"]==NSOrderedSame ||
            [txt isEqualToString:@"Select an object to inspect"]) {
            [tf setStringValue:@"Select an object to inspect"];
            [tf setAlignment:NSCenterTextAlignment];
            [tf setFont:LMFont(12,NO)];
            [tf setTextColor:LMColorMuted()];
            NSView *sv=[tf superview];
            if (sv && NSWidth([sv bounds])>48) {
                NSRect f=[tf frame];
                f.origin.x=12;
                f.size.width=NSWidth([sv bounds])-24;
                if (f.size.height<26) f.size.height=26;
                [tf setFrame:f];
            }
        }
    }
    for (NSView *sub in [view subviews]) restyle(sub);
}

@implementation GormWorkspace
+ (NSColor *)accentColor { return LMColor(GormAccent); }
+ (BOOL)isEnabled {
    id delegate=[NSApp delegate];
    if ([delegate respondsToSelector:@selector(isInTool)]) return ![delegate isInTool];
    return ![[[NSProcessInfo processInfo] processName] isEqual:@"gormtool"];
}
// The compositor's unified header rule matches this suffix.
+ (NSString *)windowTitle:(NSString *)title {
    return ![self isEnabled] || [title hasSuffix:@" — Interface Builder"] ? title : [title stringByAppendingString:@" — Interface Builder"];
}
+ (GormWorkspace *)workspaceForDocument:(id)document {
    for (GormWorkspace *w in workspaces) if (w->document==document) return w;
    return nil;
}
+ (GormWorkspace *)activeWorkspace { return [self workspaceForDocument:[(id<IB>)[NSApp delegate] activeDocument]]; }
+ (void)installInDocument:(GormDocument *)document window:(NSWindow *)window pages:(NSBox *)box {
    if (![self isEnabled] || [self workspaceForDocument:document]) return;
    if (!workspaces) workspaces=[NSMutableArray new];
    GormWorkspace *w=[[[self alloc] initWithFrame:NSMakeRect(0,0,1360,800)] autorelease];
    w->document=document;
    [workspaces addObject:w];
    [w buildInWindow:window pages:box];
}

// Returns YES when the workspace shows the window itself and nothing should be mapped.
+ (BOOL)orderWindow:(NSWindow *)window place:(NSWindowOrderingMode)place {
    if (![self isEnabled]) return NO;
    GormDocument *document=(GormDocument *)[(id<IB>)[NSApp delegate] documentForObject:window];
    if (!document && [window isKindOfClass:[GormViewWindow class]])
        document=(GormDocument *)[(id<IB>)[NSApp delegate] documentForObject:[(GormViewWindow *)window view]];
    GormWorkspace *w=[self workspaceForDocument:document];
    if (place==NSWindowOut) { if (w && w->canvas->edited==window) [w->canvas showWindow:nil]; }
    else if (w) {
        BOOL same=w->canvas->edited==window;
        [w->canvas showWindow:window];
        if (!same) [w reloadSoon];
    }
    return YES;
}
+ (id)contentViewOfWindow:(NSWindow *)window {
    for (GormWorkspace *w in workspaces) if (w->canvas->edited==window) return [[w->canvas->holder subviews] lastObject];
    return nil;
}
+ (GormWorkspace *)workspaceHolding:(NSView *)editor {
    for (GormWorkspace *w in workspaces) if ([editor superview]==w->canvas->holder) return w;
    return nil;
}
+ (void)editorDidActivate:(NSView *)editor {
    for (GormWorkspace *w in workspaces) {
        NSWindow *window=w->canvas->edited;
        if (window && [[editor superview] window]==window && [window contentView]==editor) [w->canvas showWindow:window];
    }
}
+ (void)editorWillDeactivate:(NSView *)editor {
    GormWorkspace *w=[self workspaceHolding:editor];
    if (w) [w->canvas release:w->canvas->edited];
}
+ (BOOL)showConnectionFrom:(id)source to:(id)destination {
    GormWorkspace *w=[self activeWorkspace];
    if (!w) return NO;
    [w->overlay setSource:source destination:destination];
    return YES;
}
+ (void)sizeInspector:(NSBox *)box for:(NSView *)view {
    if (![self isEnabled]) return;
    [box setBorderType:NSNoBorder];
    [box setTitlePosition:NSNoTitle];
    [box setContentViewMargins:NSZeroSize];
    [box setAutoresizingMask:0];
    [box setFrameSize:[view frame].size];
    restyle(view);
}
// Selects every control beside the current one, or all in the window.
+ (void)selectAll {
    id editor=[[self activeWorkspace] contentEditor];
    if (![editor isKindOfClass:[GormViewWithSubviewsEditor class]]) return;
    NSMutableArray *editors=[NSMutableArray array];
    for (id view in [[editor editedObject] subviews]) if ([view isKindOfClass:[GormViewEditor class]]) [editors addObject:view];
    if ([editors count]) [editor selectObjects:editors];
}
+ (void)inspectorDidChange:(GormInspectorsManager *)manager { [[self activeWorkspace] showInspector:manager]; }

- (GormDocument *)document { return document; }
- (NSWindow *)editedWindow { return canvas->edited; }
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (id)selectedObject {
    NSArray *selection=[[(id<IB>)[NSApp delegate] selectionOwner] selection];
    return [GormWorkspace activeWorkspace]==self && [selection count]==1 ? [selection lastObject] : nil;
}

- (void)buildInWindow:(NSWindow *)window pages:(NSBox *)box {
    NSRect screen=[[NSScreen mainScreen] visibleFrame];
    CGFloat w=MIN(1360,NSWidth(screen)-40), h=MIN(800,NSHeight(screen)-60);
    [window setMinSize:NSMakeSize(980,560)];
    [box retain];
    [box removeFromSuperview];
    [window setContentSize:NSMakeSize(w,h)];
    [self setFrame:NSMakeRect(0,0,w,h)];
    [window setContentView:self];
    h=NSHeight([self bounds]);
    w=NSWidth([self bounds]);
    panes=[NSMutableArray new];

    navigator=[[[GormNavigator alloc] initWithWorkspace:self] autorelease];
    library=[[[GormLibrary alloc] initWithWorkspace:self] autorelease];
    canvas=[[[GormCanvas alloc] initWithWorkspace:self] autorelease];
    CGFloat split=floor((h-Header)*.46)+Header;
    CGFloat inner=Left-4-[NSScroller scrollerWidth];
    [navigator setFrameSize:NSMakeSize(inner,100)];
    [library setFrameSize:NSMakeSize(inner,100)];
    navigatorScroll=scroller(navigator,NSMakeRect(0,Header+30,Left-1,split-Header-30),GormSide,NSViewHeightSizable);
    libraryScroll=scroller(library,NSMakeRect(0,split+76,Left-1,h-split-76),GormSide,NSViewMinYMargin);
    canvasScroll=scroller(canvas,NSMakeRect(Left,Header+36,w-Left-Right,h-Header-36),0xeef2f9,NSViewWidthSizable|NSViewHeightSizable);
    [canvasScroll setHasHorizontalScroller:YES];
    [[canvasScroll contentView] setCopiesOnScroll:NO];
    [[canvasScroll contentView] setPostsFrameChangedNotifications:YES];
    GormColumn *column=[[[GormColumn alloc] initWithFrame:NSMakeRect(0,0,Right-1,100)] autorelease];
    inspectorScroll=scroller(column,NSMakeRect(w-Right+1,Header+102,Right-1,h-Header-102),0xfafbfe,NSViewMinXMargin|NSViewHeightSizable);
    strip=[[[GormMenuPane alloc] initWithWorkspace:self strip:YES] autorelease];
    [strip setFrame:NSMakeRect(Left,Header,w-Left-Right,36)];
    [strip setAutoresizingMask:NSViewWidthSizable];
    for (NSView *v in [NSArray arrayWithObjects:navigatorScroll,libraryScroll,canvasScroll,inspectorScroll,strip,nil]) [self addSubview:v];

    pages=box;
    preferencesHeight=NSHeight([[document viewWithTag:4] frame]);
    [pages setBorderType:NSNoBorder];
    [pages setTitlePosition:NSNoTitle];
    [pages setContentViewMargins:NSZeroSize];
    [pages setFrame:NSMakeRect(Left+14,Header+14,w-Left-Right-28,h-Header-28)];
    [pages setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    [pages setHidden:YES];
    [self addSubview:pages];
    [pages release];

    tabs=[[[GormSegments alloc] initWithFrame:NSZeroRect] autorelease];
    [tabs setTitles:[NSArray arrayWithObjects:@"Design",@"Classes",@"Images",@"Sounds",@"File",nil]];
    [tabs setTarget:self action:@selector(choosePage:)];
    [self addSubview:tabs];
    test=[[[GormPill alloc] initWithTitle:@"Test" kind:@"play" primary:YES target:self action:@selector(testInterface:)] autorelease];
    [self addSubview:test];
    [self layoutHeaderControls];

    search=[[[LMBarField alloc] initWithFrame:NSMakeRect(12,split+36,Left-25,LMSizeControl)] autorelease];
    [[search cell] setPlaceholderString:@"Search controls   Ctrl+F"];
    [search setFont:LMFont(14,NO)];
    [search setToolTip:@"Search controls (Ctrl+F). Use Up and Down to choose, Return to insert."];
    [search setTarget:library];
    [search setAction:@selector(insertMatch:)];
    [search setDelegate:(id)self];
    [search setAutoresizingMask:NSViewMinYMargin];
    [self addSubview:search];
    modes=[[[GormSegments alloc] initWithFrame:NSMakeRect(w-Right+13,Header+62,Right-25,30)] autorelease];
    [modes setAutoresizingMask:NSViewMinXMargin];
    [modes setTarget:self action:@selector(chooseMode:)];
    [self addSubview:modes];
    overlay=[[[GormOverlay alloc] initWithFrame:[self bounds]] autorelease];
    [overlay setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    overlay->document=document;
    [self addSubview:overlay];
    [LMHeaderClass() attachTo:self title:@"Interface Builder"];

    NSNotificationCenter *center=[NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(selectionChanged:) name:IBSelectionChangedNotification object:nil];
    [center addObserver:self selector:@selector(reloadSoon) name:IBInspectorDidModifyObjectNotification object:nil];
    [center addObserver:self selector:@selector(reloadSoon) name:GormDidDetachObjectFromDocumentNotification object:nil];
    [center addObserver:self selector:@selector(libraryChanged:) name:@"GormPalettesDidChange" object:nil];
    [center addObserver:self selector:@selector(clipChanged:) name:NSViewFrameDidChangeNotification object:[canvasScroll contentView]];
    [center addObserver:self selector:@selector(closed:) name:IBWillCloseDocumentNotification object:document];
    [center addObserver:self selector:@selector(closed:) name:NSWindowWillCloseNotification object:window];
    [center addObserver:self selector:@selector(testBegan:) name:IBDidBeginTestingInterfaceNotification object:nil];
#ifdef LMAppearanceDidChangeNotification
    [center addObserver:self selector:@selector(appearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];
#endif
    [center addObserver:self selector:@selector(appearanceChanged:) name:GSThemeDidActivateNotification object:nil];
    [center addObserver:self selector:@selector(appearanceChanged:) name:NSSystemColorsDidChangeNotification object:nil];
    [self appearanceChanged:nil];
    [library reload];
    [self reloadSoon];
    [self performSelector:@selector(didOpen) withObject:nil afterDelay:0];
}
- (void)didOpen {
    [self noteFileDate];
    // Begin with a window that the app shows at launch, not one that it keeps for later.
    if (canvas->edited && [document objectIsVisibleAtLaunch:canvas->edited]) return;
    for (id object in [document topLevelObjects])
        if ([object isKindOfClass:[NSWindow class]] && [document objectIsVisibleAtLaunch:object]) {
            [canvas showWindow:object];
            [self reloadSoon];
            return;
        }
}
- (void)layoutHeaderControls {
    CGFloat w=NSWidth([self bounds]);
    if (w<=0) return;
    BOOL rtl=LMViewIsRTL(self);
    CGFloat h=LMSizeControl;
    CGFloat y=floor((Header-h)/2.0);
    CGFloat testW=NSWidth([test frame]);
    CGFloat trailingLimit=w-LMHeaderControlsInset()-LMSizeDragMin;
    NSRect testRect=NSMakeRect(trailingLimit-testW,y,testW,h);
    CGFloat tw=[tabs naturalWidth]+30;
    CGFloat minTabsX=LMHeaderLeadingInset()+148;
    CGFloat maxTabsRight=NSMinX(testRect)-LMSpace4;
    CGFloat fitW=MIN(tw,MAX(120,maxTabsRight-minTabsX));
    CGFloat tabsX=MIN(MAX(minTabsX,floor((w-fitW)/2.0)),MAX(minTabsX,maxTabsRight-fitW));
    NSRect tabsRect=NSMakeRect(tabsX,y,fitW,h);
    [tabs setFrame:LMLogicalRect([self bounds],tabsRect,rtl)];
    [test setFrame:LMLogicalRect([self bounds],testRect,rtl)];
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [super resizeSubviewsWithOldSize:old];
    [self layoutHeaderControls];
}
- (void)appearanceChanged:(NSNotification *)note {
    if (note) LMAppearanceRefresh();
    [navigatorScroll setBackgroundColor:LMColor(GormSide)];
    [libraryScroll setBackgroundColor:LMColor(GormSide)];
    [canvasScroll setBackgroundColor:LMColor(0xeef2f9)];
    [inspectorScroll setBackgroundColor:LMColor(0xfafbfe)];
    [search setBackgroundColor:LMColorSurfaceBg()];
    [search setTextColor:LMColorInk()];
    restyle([inspectorScroll documentView]);
    [self layoutHeaderControls];
    [[self window] setViewsNeedDisplay:YES];
    [self setNeedsDisplay:YES];
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [panes release];
    [buttons release];
    [fileDate release];
    [super dealloc];
}
- (void)closed:(NSNotification *)note {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [canvas showWindow:nil];
    [overlay setSource:nil destination:nil];
    overlay->document=nil;
    document=nil;
    [[self retain] autorelease];
    [workspaces removeObjectIdenticalTo:self];
}

- (void)drawRect:(NSRect)dirty {
    NSRect b=[self bounds];
    CGFloat w=NSWidth(b), h=NSHeight(b), split=NSMinY([libraryScroll frame])-76;
    LMFill(b,0xffffff,0);
    LMFill(NSMakeRect(0,Header,Left-1,h-Header),GormSide,0);
    LMFill(NSMakeRect(w-Right,Header,Right,h-Header),0xfafbfe,0);
    LMFill(NSMakeRect(Left-1,Header,1,h-Header),GormRule,0);
    LMFill(NSMakeRect(w-Right,Header,1,h-Header),GormRule,0);
    if (!LMHeaderClass()) {
        LMPalette p=LMPaletteCurrent();
        [LMRawColor(p.headerBg) setFill];
        NSRectFill(NSMakeRect(0,0,w,Header));
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(0,Header-LMStrokeRule,w,LMStrokeRule));
        NSString *name=[document displayName] ?: @"Interface Builder";
        CGFloat room=MAX(0,NSMinX([tabs frame])-LMHeaderLeadingInset()-LMSpace4);
        LMLabel(name,LMHeaderLeadingInset(),edited?8:14,room,14,YES,GormInk);
        if (edited) LMLabel(@"Edited",LMHeaderLeadingInset(),27,room,11,NO,GormMuted);
    }
    LMLabel(@"INTERFACE",16,Header+12,160,10,YES,0x8592a7);
    LMFill(NSMakeRect(0,split,Left-1,1),GormRule,0);
    LMLabel(@"Library",16,split+14,120,13,YES,GormInk);
    LMLabel([NSString stringWithFormat:[library count]==1 ? @"%lu item" : @"%lu items",(unsigned long)[library count]],Left-76,split+15,64,11,NO,GormMuted);

    NSArray *selection=[GormWorkspace activeWorkspace]==self ? [[(id<IB>)[NSApp delegate] selectionOwner] selection] : nil;
    id object=[selection lastObject];
    NSString *title=@"No Selection", *detail=@"Select an object to edit it", *kind=@"view";
    if ([selection count]>1) {
        title=[NSString stringWithFormat:@"%lu Objects",(unsigned long)[selection count]];
        detail=@"Use the Layout menu to align or group them";
    } else if (object) {
        NSString *id_=[document nameForObject:object];
        title=GormClassLabel([object className]);
        kind=GormKindForObject(object);
        detail=[id_ length] ? id_ : [object className];
        if (object==[document filesOwner]) { title=@"File's Owner"; detail=[object className]; kind=@"owner"; }
        else if (object==[document firstResponder]) { title=@"First Responder"; detail=@"Actions sent up the responder chain"; kind=@"first"; }
        else if (page==1) { title=[object className]; detail=@"Class"; kind=@"object"; }
    }
    LMFill(NSMakeRect(w-Right+16,Header+14,36,36),object?GormTint:0xebeff6,9);
    GormGlyph(kind,NSMakeRect(w-Right+25,Header+23,18,18),object?GormAccent:0x94a0b3);
    LMLabel(title,w-Right+63,Header+14,Right-76,14,YES,GormInk);
    LMLabel(detail,w-Right+63,Header+33,Right-76,11,NO,GormMuted);
}

- (NSDate *)dateOnDisk {
    NSString *file=[[document documentPath] stringByAppendingPathComponent:@"objects.gorm"];
    return [[[NSFileManager defaultManager] attributesOfItemAtPath:file error:NULL] fileModificationDate];
}
- (void)noteFileDate { ASSIGN(fileDate,[self dateOnDisk]); }
- (void)setEdited:(BOOL)flag {
    // Gorm clears the flag just before it writes the file.
    if (edited && !flag) [self performSelector:@selector(noteFileDate) withObject:nil afterDelay:0];
    edited=flag;
    [self setNeedsDisplayInRect:NSMakeRect(0,0,NSWidth([self bounds]),Header)];
}
- (void)reloadSoon {
    if (pending || !document) return;
    pending=YES;
    [self performSelector:@selector(reload) withObject:nil afterDelay:0
        inModes:[NSArray arrayWithObjects:NSDefaultRunLoopMode,NSModalPanelRunLoopMode,nil]];
}
- (void)reload {
    pending=NO;
    if (!document || [(id)[NSApp delegate] isTestingInterface]) return;
    if (canvas->edited && ![self holds:canvas->edited]) [canvas showWindow:nil];
    if (!canvas->edited) for (id object in [document topLevelObjects])
        if ([object isKindOfClass:[NSWindow class]]) { [canvas showWindow:object]; break; }
    [navigator reload];
    [canvas tile];
    [self layoutMenus];
    [overlay setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
}
- (BOOL)holds:(NSWindow *)window {
    id object=[window isKindOfClass:[GormViewWindow class]] ? (id)[(GormViewWindow *)window view] : window;
    return [document nameForObject:object]!=nil;
}
- (void)clipChanged:(NSNotification *)note { [canvas tile]; [self reloadSoon]; }
- (void)libraryChanged:(NSNotification *)note { [library reload]; [self setNeedsDisplay:YES]; }
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (([event modifierFlags] & (NSCommandKeyMask|NSControlKeyMask)) &&
        !([event modifierFlags] & (NSShiftKeyMask|NSAlternateKeyMask)) &&
        [[event charactersIgnoringModifiers] isEqual:@"f"] && page==0) {
        [search selectText:self];
        return YES;
    }
    return [super performKeyEquivalent:event];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)command {
    if (control!=search || ![[search stringValue] length]) return NO;
    if (sel_isEqual(command,@selector(moveUp:))) [library moveMatch:-1];
    else if (sel_isEqual(command,@selector(moveDown:))) [library moveMatch:1];
    else if (sel_isEqual(command,@selector(cancelOperation:)) || sel_isEqual(command,@selector(complete:))) {
        [search setStringValue:@""];
        [library setFilter:@""];
        [self setNeedsDisplay:YES];
    } else return NO;
    return YES;
}
- (void)controlTextDidBeginEditing:(NSNotification *)note { [library setNeedsDisplay:YES]; }
- (void)controlTextDidEndEditing:(NSNotification *)note { [library setNeedsDisplay:YES]; }
- (void)controlTextDidChange:(NSNotification *)note { [library setFilter:[search stringValue]]; [self setNeedsDisplay:YES]; }

- (void)selectionChanged:(NSNotification *)note {
    if ([GormWorkspace activeWorkspace]!=self) { [navigator setNeedsDisplay:YES]; return; }
    id object=[self selectedObject], owner=[note object], editor=[[canvas->holder subviews] lastObject];
    // A view editor keeps its handles until told that the selection moved elsewhere.
    if ([editor isKindOfClass:[GormViewWithSubviewsEditor class]] && (![owner isKindOfClass:[NSView class]] || ![owner isDescendantOf:editor])) {
        [editor silentlyResetSelection];
        [editor makeSubeditorResign];
    }
    [canvas setNeedsDisplay:YES];
    [navigator reveal:object];
    [self layoutMenus];
    [self setNeedsDisplay:YES];
    [overlay setNeedsDisplay:YES];
}
- (void)documentDidActivate {
    GormInspectorsManager *manager=[(id<GormAppDelegate>)[NSApp delegate] inspectorsManager];
    if (!canvas->edited) [self reloadSoon];
    [self showInspector:manager];
}

- (void)choosePage:(GormSegments *)sender {
    static const int tags[]={0,3,1,2,4};
    [document changeToViewWithTag:tags[[sender selected]]];
}
- (void)refreshOverlay {
    if ([overlay source] && [self needsDisplay]) [overlay setNeedsDisplay:YES];
}
- (void)documentDidShowPage:(int)tag {
    static const int order[]={0,2,3,1,4};
    if (tag<0 || tag>4) return;
    page=order[tag];
    [tabs setSelected:page];
    // File settings keep their designed height instead of spreading over the window.
    NSRect area=NSMakeRect(Left+14,Header+14,NSWidth([self bounds])-Left-Right-28,NSHeight([self bounds])-Header-28);
    if (page==4) area.size.height=MIN(NSHeight(area),preferencesHeight);
    [pages setAutoresizingMask:NSViewWidthSizable|(page==4?NSViewMaxYMargin:NSViewHeightSizable)];
    [pages setFrame:area];
    [pages setHidden:page==0];
    [canvasScroll setHidden:page!=0];
    [strip setHidden:page!=0];
    [self layoutMenus];
    [self setNeedsDisplay:YES];
}

// The inspector view is shared by all documents, so it follows the active one.
- (void)chooseMode:(GormSegments *)sender {
    NSView *tag=[[[NSControl alloc] initWithFrame:NSZeroRect] autorelease];
    [(NSControl *)tag setTag:[sender selected]+1];
    [[(id<GormAppDelegate>)[NSApp delegate] inspectorsManager] setCurrentInspector:tag];
}
- (void)showInspector:(GormInspectorsManager *)manager {
    NSView *box=[manager inspectorBox], *column=[inspectorScroll documentView], *next=[manager buttonBox];
    if (!box) return;
    if ([box superview]!=column) {
        for (NSView *old in [[[column subviews] copy] autorelease]) [old removeFromSuperview];
        [column addSubview:box];
    }
    restyle(box);
    if (buttons && buttons!=next && [buttons superview]==column) [buttons removeFromSuperview];
    ASSIGN(buttons,next);
    CGFloat wide=NSWidth([column frame]), high=NSHeight([box frame]);
    [box setFrameOrigin:NSMakePoint(floor((wide-NSWidth([box frame]))/2),4)];
    if (next) {
        if ([next superview]!=column) [column addSubview:next];
        [next setAutoresizingMask:0];
        [next setFrame:NSMakeRect(14,high+10,wide-28,42)];
        high+=58;
    }
    [column setFrameSize:NSMakeSize(wide,MAX([inspectorScroll contentSize].height,high+12))];
    [column setNeedsDisplay:YES];
    NSArray *selection=[[(id<IB>)[NSApp delegate] selectionOwner] selection];
    [modes setTitles:[manager modeNames]];
    [modes setSelected:[manager modeIndex]];
    [modes setEnabled:[selection count]==1];
    [self setNeedsDisplay:YES];
}

- (void)layoutMenus {
    NSMenu *main=[document objectForName:@"NSMenu"], *root=nil;
    id object=[self selectedObject];
    NSMutableArray *chain=[NSMutableArray array];
    NSMenuItem *item=[object isKindOfClass:[NSMenuItem class]] ? object : nil;
    if (item && [item hasSubmenu]) [chain addObject:[item submenu]];
    for (NSMenu *m=item ? [item menu] : [object isKindOfClass:[NSMenu class]] ? object : nil;m;m=[m supermenu]) {
        [chain insertObject:m atIndex:0];
        root=m;
        if (m==main) break;
    }
    if (main && root==main) [chain removeObjectIdenticalTo:main];
    if (page) [chain removeAllObjects];

    [strip setMenu:main selected:item];
    if (root==main && [chain count]) for (NSMenuItem *i in [main itemArray]) if ([i submenu]==[chain objectAtIndex:0]) [strip setMenu:main selected:i];
    while ([panes count]>[chain count]) { [[panes lastObject] removeFromSuperview]; [panes removeLastObject]; }
    while ([panes count]<[chain count]) {
        GormMenuPane *pane=[[[GormMenuPane alloc] initWithWorkspace:self strip:NO] autorelease];
        [self addSubview:pane positioned:NSWindowBelow relativeTo:overlay];
        [panes addObject:pane];
    }
    NSPoint at=NSMakePoint(Left+20,NSMaxY([strip frame])+10);
    if (root && root!=main) for (id view in [document objects])
        if ([view isKindOfClass:[NSPopUpButton class]] && [(NSPopUpButton *)view menu]==root && [view window]==[self window]) {
            NSRect r=[self convertRect:[view bounds] fromView:view];
            at=NSMakePoint(NSMinX(r),NSMaxY(r)+6);
        }
    for (NSUInteger i=0;i<[chain count];i++) {
        GormMenuPane *pane=[panes objectAtIndex:i], *from=i ? [panes objectAtIndex:i-1] : root==main ? strip : nil;
        NSMenu *m=[chain objectAtIndex:i];
        NSMenuItem *mark=item;
        for (NSMenuItem *each in [m itemArray]) if (i+1<[chain count] && [each submenu]==[chain objectAtIndex:i+1]) mark=each;
        [pane setMenu:m selected:[m indexOfItem:mark]>=0 ? mark : nil];
        if (from) for (NSMenuItem *each in [from->menu itemArray]) if ([each submenu]==m) {
            NSRect r=[self convertRect:[from rectOfItem:each] fromView:from];
            at=from==strip ? NSMakePoint(NSMinX(r),NSMaxY([strip frame])+4) : NSMakePoint(NSMaxX([from frame])+4,NSMinY(r)-6);
        }
        CGFloat limit=NSWidth([self bounds])-Right-226;
        [pane setFrame:NSMakeRect(MAX(Left+6,MIN(at.x,limit)),at.y,220,[pane naturalHeight])];
        at.x+=224;
    }
    [canvas setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
}
- (void)showMenu:(NSMenu *)menu {
    id editor=[document editorForObject:menu create:YES];
    [editor selectObjects:[NSArray array]];
    id owner=[document parentOfObject:menu];
    if ([owner isKindOfClass:[NSMenuItem class]]) [self selectMenuItem:owner];
    else [self selectObject:menu];
}
- (void)selectMenuItem:(NSMenuItem *)item {
    if (page) [document changeToViewWithTag:0];
    id editor=[document editorForObject:[item menu] create:YES];
    [editor selectObjects:[NSArray array]];
    [editor selectObjects:[NSArray arrayWithObject:item]];
    [self reloadSoon];
}
- (void)addMainMenu {
    NSMenu *menu=[[[NSMenu allocSubstitute] initWithTitle:@"Main Menu"] autorelease];
    NSMenuItem *item=(NSMenuItem *)[menu addItemWithTitle:@"File" action:NULL keyEquivalent:@""];
    NSMenu *sub=[[[NSMenu allocSubstitute] initWithTitle:@"File"] autorelease];
    [sub addItemWithTitle:@"Quit" action:@selector(terminate:) keyEquivalent:@"q"];
    [item setSubmenu:sub];
    [document attachObject:menu toParent:nil];
    [self selectMenuItem:item];
}

- (id)contentEditor {
    id object=[self selectedObject], editor=[[(id)[NSApp delegate] selectionOwner] isKindOfClass:[GormInternalViewEditor class]] ? [(id)[NSApp delegate] selectionOwner] : nil;
    if ([editor window]==[self window] && object) return editor;
    editor=[[canvas->holder subviews] lastObject];
    if ([editor isKindOfClass:[GormViewEditor class]]) return editor;
    for (id sub in [editor subviews]) if ([sub isKindOfClass:[GormViewWithSubviewsEditor class]]) return sub;
    return nil;
}
- (void)selectObject:(id)object {
    id top=[document valueForKey:@"objectsView"];
    if (page) [document changeToViewWithTag:0];
    if (!object) { [document setSelectionFromEditor:nil]; [self reloadSoon]; return; }
    if ([object isKindOfClass:[NSMenuItem class]]) { [self selectMenuItem:object]; return; }
    if ([object isKindOfClass:[NSWindow class]]) [canvas showWindow:object];
    if (![object isKindOfClass:[NSView class]] || [document isTopLevelObject:object]) {
        if ([object isKindOfClass:[NSView class]]) {
            id editor=[document editorForObject:object create:YES];
            [editor resetObject:object];
        }
        [top selectObjects:[NSArray arrayWithObject:object]];
        [self reloadSoon];
        return;
    }
    // Bring the window holding this view forward, then select through its own editor.
    id owner=object;
    for (int i=0;owner && i<64 && ![owner isKindOfClass:[NSWindow class]];i++) owner=[document parentOfObject:owner];
    if ([owner isKindOfClass:[NSWindow class]] && owner!=canvas->edited) [canvas showWindow:owner];
    id editor=[document editorForObject:object create:NO], parent=editor ? [document parentEditorForEditor:editor] : nil;
    if ([parent isKindOfClass:[GormViewWithSubviewsEditor class]]) [parent selectObjects:[NSArray arrayWithObject:editor]];
    else if (editor) [document setSelectionFromEditor:editor];
    [object scrollRectToVisible:[object bounds]];
}
- (BOOL)getRect:(NSRect *)r forObject:(id)object {
    if ([object isKindOfClass:[NSMenuItem class]]) {
        NSMutableArray *all=[NSMutableArray arrayWithObject:strip];
        [all addObjectsFromArray:panes];
        for (GormMenuPane *pane in all) {
            NSRect item=[pane rectOfItem:object];
            if (!NSIsEmptyRect(item)) { *r=[pane convertRect:item toView:nil]; return YES; }
        }
    }
    if ([object isKindOfClass:[NSView class]] && [object window]==[self window]) return NO;
    if ([navigator getRect:r forObject:object]) return YES;
    *r=NSZeroRect;
    return ![object isKindOfClass:[NSView class]] && ![object isKindOfClass:[NSCell class]] && ![object isKindOfClass:[NSTableColumn class]];
}

- (void)testInterface:(id)sender {
    if (sender!=test) [test acknowledgePress];
    [(id)[NSApp delegate] testInterface:sender];
}
// The interface under test may have no menu, so a small window always offers the way back.
- (void)testBegan:(NSNotification *)note {
    if ([GormWorkspace activeWorkspace]!=self) return;
    GormPill *stop=[[[GormPill alloc] initWithTitle:@"Stop Testing" kind:@"stop" primary:YES target:self action:@selector(stopTest:)] autorelease];
    NSPanel *panel=[[NSPanel alloc] initWithContentRect:NSMakeRect(40,40,280,62)
        styleMask:NSTitledWindowMask backing:NSBackingStoreBuffered defer:NO];
    [panel setTitle:@"Testing Interface"];
    [panel setReleasedWhenClosed:YES];
    [stop setFrameOrigin:NSMakePoint(floor((280-NSWidth([stop frame]))/2),floor((62-NSHeight([stop frame]))/2))];
    [[panel contentView] addSubview:stop];
    [panel orderFront:self];
}
- (void)stopTest:(id)sender { [(id)[NSApp delegate] deferredEndTesting:sender]; }
@end

// MARK: Desktop bridge

static NSDictionary *bridgeError(NSString *reason) {
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", reason, @"error", nil];
}
static NSString *bridgeName(GormDocument *document, id object) {
    if (object==[document filesOwner]) return @"NSOwner";
    if (!object || object==[document firstResponder]) return @"NSFirst";
    if ([object isKindOfClass:[NSString class]]) return object;
    return [document nameForObject:object] ?: [object className];
}
static NSDictionary *bridgeObject(GormDocument *document, id object) {
    NSString *name=bridgeName(document,object);
    NSMutableDictionary *entry=[NSMutableDictionary dictionaryWithObjectsAndKeys:name, @"name",
        [[document classManager] customClassForName:name] ?: [object className], @"class", nil];
    if ([object respondsToSelector:@selector(title)] && [[object title] length]) [entry setObject:[object title] forKey:@"title"];
    return entry;
}

static NSArray *without(NSArray *names, NSArray *inherited) {
    NSMutableArray *own=[NSMutableArray arrayWithArray:names];
    [own removeObjectsInArray:inherited];
    return own;
}

@implementation GormAbstractDelegate (LumenWorkspace)
- (NSDictionary *)lumenMCPContext {
    static const NSUInteger limit=500;
    NSArray *pageNames=[NSArray arrayWithObjects:@"design",@"classes",@"images",@"sounds",@"file",nil];
    GormWorkspace *active=[GormWorkspace activeWorkspace] ?: [workspaces lastObject];
    NSMutableDictionary *context=[NSMutableDictionary dictionary];
    NSMutableArray *documents=[NSMutableArray array];
    for (GormWorkspace *w in workspaces)
        [documents addObject:[NSDictionary dictionaryWithObjectsAndKeys:[w->document documentPath] ?: @"", @"path",
            [w->document displayName] ?: @"", @"name", [NSNumber numberWithBool:[w->document isDocumentEdited]], @"edited",
            [NSNumber numberWithBool:w==active], @"active", nil]];
    [context setObject:documents forKey:@"documents"];
    [context setObject:[NSNumber numberWithBool:[self isTestingInterface]] forKey:@"testing"];
    if (!active) return context;

    GormDocument *document=active->document;
    GormClassManager *manager=[document classManager];
    [context setObject:[pageNames objectAtIndex:active->page] forKey:@"page"];
    NSMutableArray *objects=[NSMutableArray array], *selected=[NSMutableArray array];
    [objects addObject:bridgeObject(document,[document filesOwner])];
    // The document keeps a set, so sort for a stable answer.
    for (id object in [document topLevelObjects])
        if (![object isKindOfClass:[NSString class]]) [objects addObject:bridgeObject(document,object)];
    [objects sortUsingDescriptors:[NSArray arrayWithObject:[[[NSSortDescriptor alloc] initWithKey:@"name" ascending:YES] autorelease]]];
    [context setObject:objects forKey:@"objects"];
    if (active->page==0) for (id object in [[self selectionOwner] selection])
        if ([document nameForObject:object]) [selected addObject:bridgeObject(document,object)];
    [context setObject:selected forKey:@"selection"];

    NSMutableArray *classes=[NSMutableArray array];
    for (NSString *name in [[manager allCustomClassNames] sortedArrayUsingSelector:@selector(compare:)]) {
        NSString *parent=[manager superClassNameForClassNamed:name] ?: @"";
        [classes addObject:[NSDictionary dictionaryWithObjectsAndKeys:name, @"name", parent, @"super",
            without([manager allOutletsForClassNamed:name],[manager allOutletsForClassNamed:parent]), @"outlets",
            without([manager allActionsForClassNamed:name],[manager allActionsForClassNamed:parent]), @"actions", nil]];
    }
    [context setObject:classes forKey:@"custom_classes"];

    // Links that Gorm keeps for its own structure are not connections a person made.
    NSArray *internal=[NSArray arrayWithObjects:@"submenuAction:",@"_popUpItemAction:",nil];
    NSMutableArray *connections=[NSMutableArray array];
    BOOL truncated=NO;
    for (NSNibConnector *link in [document connections]) {
        BOOL outlet=[link isKindOfClass:[NSNibOutletConnector class]];
        if ((!outlet && ![link isKindOfClass:[NSNibControlConnector class]]) || [internal containsObject:[link label]]) continue;
        if ([connections count]==limit) { truncated=YES; break; }
        [connections addObject:[NSDictionary dictionaryWithObjectsAndKeys:outlet ? @"outlet" : @"action", @"kind",
            bridgeName(document,[link source]), @"source", bridgeName(document,[link destination]), @"destination",
            [link label] ?: @"", @"label", nil]];
    }
    [context setObject:connections forKey:@"connections"];
    if (truncated) [context setObject:[NSNumber numberWithBool:YES] forKey:@"truncated"];
    return context;
}

- (NSDictionary *)lumenMCPPerform:(NSString *)operation arguments:(NSDictionary *)arguments {
    if (![operation isEqual:@"open_gorm"]) return bridgeError(@"Interface Builder does not support this operation.");
    NSString *path=[arguments objectForKey:@"path"];
    BOOL folder=NO;
    if (![path isKindOfClass:[NSString class]] || ![path isAbsolutePath] || ![[path pathExtension] isEqual:@"gorm"])
        return bridgeError(@"Give the full path of a .gorm interface.");
    path=[path stringByStandardizingPath];
    if (![[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&folder] || !folder)
        return bridgeError([NSString stringWithFormat:@"%@ is no longer at that location.",[path lastPathComponent]]);
    // Gorm reports a damaged file in an alert, which would hold up the caller.
    NSFileHandle *archive=[NSFileHandle fileHandleForReadingAtPath:[path stringByAppendingPathComponent:@"objects.gorm"]];
    if (![[archive readDataOfLength:15] isEqual:[@"GNUstep archive" dataUsingEncoding:NSASCIIStringEncoding]])
        return bridgeError([NSString stringWithFormat:@"%@ is not a complete interface.",[path lastPathComponent]]);
    if ([self isTestingInterface]) return bridgeError(@"Stop testing the interface, then open another.");

    GormDocumentController *controller=[GormDocumentController sharedDocumentController];
    GormDocument *old=nil, *document=nil;
    GormWorkspace *workspace=nil;
    for (GormWorkspace *w in workspaces) if ([[[w->document documentPath] stringByStandardizingPath] isEqual:path]) workspace=w;
    BOOL changed=workspace && workspace->fileDate && ![workspace->fileDate isEqual:[workspace dateOnDisk]];
    NSString *problem=nil;
    @try {
        if (changed && ![workspace->document isDocumentEdited]) {
            // Open the new version first: Interface Builder quits when its last window closes.
            old=[[workspace->document retain] autorelease];
            document=[controller makeDocumentWithContentsOfFile:path ofType:[controller typeFromFileExtension:@"gorm"]];
            if (document) {
                [controller addDocument:document];
                [document makeWindowControllers];
                [document showWindows];
                [old close];
            }
        } else document=[controller openDocumentWithContentsOfFile:path display:YES];
    } @catch (NSException *error) { problem=[error reason]; }
    if (!document || problem)
        return bridgeError([NSString stringWithFormat:@"%@ could not be opened. %@",[path lastPathComponent],problem ?: @""]);
    [NSApp activateIgnoringOtherApps:YES];
    [[[GormWorkspace workspaceForDocument:document] window] makeKeyAndOrderFront:self];
    if (changed && !old) return bridgeError([NSString stringWithFormat:
        @"%@ changed on disk, but it has unsaved changes in Interface Builder. Save or close it first.",[path lastPathComponent]]);
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES], @"ok", path, @"path",
        [NSNumber numberWithBool:old!=nil], @"reloaded", nil];
}
@end

// The stock highlight is the solid accent under dark text, which is hard to read.
@implementation NSBrowserCell (GormWorkspace)
- (NSColor *)highlightColorInView:(NSView *)view {
    return [GormWorkspace isEnabled] ? LMColor(0xdbe8ff) : [NSColor selectedControlColor];
}
@end
