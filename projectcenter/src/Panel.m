// SPDX-License-Identifier: GPL-2.0-or-later
#import "Core.h"

static const CGFloat Head=36, ResultHeight=28;

@implementation LPCResults
- (id)initWithFrame:(NSRect)frame workspace:(LPCWorkspace *)value placeholder:(NSString *)text {
    if ((self=[super initWithFrame:frame])) { workspace=value; placeholder=[text copy]; selected=-1; }
    return self;
}
- (void)dealloc { [issues release]; [placeholder release]; [super dealloc]; }
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

- (void)setIssues:(NSArray *)value {
    [issues autorelease];
    issues=[value copy];
    selected=-1;
    NSSize size=[[self enclosingScrollView] contentSize];
    [self setFrameSize:NSMakeSize(size.width,MAX(size.height,[issues count]*ResultHeight+6))];
    [self setNeedsDisplay:YES];
}
- (void)resizeWithOldSuperviewSize:(NSSize)old {
    NSSize size=[[self enclosingScrollView] contentSize];
    [self setFrameSize:NSMakeSize(size.width,MAX(size.height,[issues count]*ResultHeight+6))];
}

- (void)drawRect:(NSRect)dirty {
    static const int icons[]={IconError,IconWarning,IconNote,IconSearch}, tints[]={Red,Amber,Faint,Faint};
    CGFloat w=NSWidth([self bounds]);
    LMFill(dirty,0xffffff,0);
    if (![issues count]) { LMLabel(placeholder,18,14,w-36,12,NO,Muted); return; }
    for (NSInteger i=MAX(0,floor((NSMinY(dirty)-3)/ResultHeight)); i<(NSInteger)[issues count]; i++) {
        LPCIssue *issue=[issues objectAtIndex:i];
        CGFloat y=3+i*ResultHeight;
        if (y>NSMaxY(dirty)) break;
        if (i==selected) LMFill(NSMakeRect(8,y,w-16,ResultHeight-1),Selected,6);
        CGFloat x=issue->level==2 ? 36 : 18;
        LPCDrawIcon(icons[issue->level],x,y+7,13,tints[issue->level]);
        CGFloat placeWidth=issue->path ? MIN(220,w*.34) : 0;
        LMLabel(issue->message,x+22,y+6,w-x-placeWidth-50,12,NO,issue->level==2?Muted:Ink);
        if (issue->path) {
            NSString *place=[NSString stringWithFormat:@"%@:%ld",[issue->path lastPathComponent],(long)issue->line];
            CGFloat width=MIN(placeWidth,ceil([place sizeWithAttributes:[NSDictionary
                dictionaryWithObject:LMFont(12,NO) forKey:NSFontAttributeName]].width)+3);
            LMLabel(place,w-18-width,y+6,width,12,NO,SelectedText);
        }
    }
}

- (void)choose:(NSInteger)index {
    if (index<0 || index>=(NSInteger)[issues count]) return;
    selected=index;
    [self scrollRectToVisible:NSMakeRect(0,index*ResultHeight,10,ResultHeight+3)];
    [self setNeedsDisplay:YES];
    [workspace showIssue:[issues objectAtIndex:index]];
}
- (void)mouseDown:(NSEvent *)event {
    [self choose:floor(([self convertPoint:[event locationInWindow] fromView:nil].y-3)/ResultHeight)];
}
@end

@implementation LPCPanel

- (NSScrollView *)scrollWithDocument:(NSView *)view {
    NSScrollView *scroll=[[[NSScrollView alloc] initWithFrame:NSMakeRect(0,Head,NSWidth([self bounds]),
        NSHeight([self bounds])-Head)] autorelease];
    [scroll setDocumentView:view];
    return scroll;
}

- (void)adoptLog:(NSTextView *)view page:(PanelTab)page {
    NSScrollView *scroll=[view enclosingScrollView];
    if (!scroll) return;
    [[scroll retain] autorelease];
    [scroll removeFromSuperview];
    [scroll setFrame:NSMakeRect(0,Head,NSWidth([self bounds]),NSHeight([self bounds])-Head)];
    [view setFont:[NSFont fontWithName:@"DejaVuSansMono" size:12] ?: [NSFont userFixedPitchFontOfSize:12]];
    [view setTextColor:LPCTextColor(0x3a475b)];
    [view setTextContainerInset:NSMakeSize(12,8)];
    [view setEditable:NO];
    pages[page]=scroll;
}

- (id)initWithFrame:(NSRect)frame workspace:(LPCWorkspace *)value {
    if (!(self=[super initWithFrame:frame])) return nil;
    workspace=value;
    PCProject *project=[value project];
    issueList=[[[LPCResults alloc] initWithFrame:NSMakeRect(0,0,100,100) workspace:value
        placeholder:@"No issues. Build the project to check it."] autorelease];
    searchList=[[[LPCResults alloc] initWithFrame:NSMakeRect(0,0,100,100) workspace:value
        placeholder:@"Type a word above and press Return to search every project file."] autorelease];
    pages[PanelIssues]=[self scrollWithDocument:issueList];
    pages[PanelSearch]=[self scrollWithDocument:searchList];
    // The build and run logs stay the text views that upstream writes to.
    [[project projectBuilder] componentView];
    [[project projectLauncher] componentView];
    [self adoptLog:LPCGet([project projectBuilder],"logOutput") page:PanelBuild];
    [self adoptLog:LPCGet([project projectLauncher],"stdOut") page:PanelOutput];
    for (int i=0; i<PanelCount; i++) {
        NSScrollView *page=pages[i];
        [page setBorderType:NSNoBorder];
        [page setHasVerticalScroller:YES];
        [page setHasHorizontalScroller:NO];
        [page setAutohidesScrollers:YES];
        [page setDrawsBackground:YES];
        [page setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
        [page setHidden:YES];
        if (page) [self addSubview:page];
    }
    query=[[[NSTextField alloc] initWithFrame:NSMakeRect(NSWidth(frame)-300,3,220,30)] autorelease];
    [[query cell] setPlaceholderString:@"Find in project"];
    [query setFont:LMFont(12,NO)];
    [query setDelegate:(id)self];
    [query setAutoresizingMask:NSViewMinXMargin];
    [self addSubview:query];
    [self showTab:PanelIssues];
    [self applyColors];
    return self;
}

- (void)applyColors {
    for (int i=0; i<PanelCount; i++) {
        [pages[i] setBackgroundColor:LMColorSurfaceBg()];
        NSTextView *log=[pages[i] documentView];
        if ([log isKindOfClass:[NSTextView class]]) { [log setBackgroundColor:LMColorSurfaceBg()]; LPCRecolorText([log textStorage]); }
    }
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (PanelTab)tab { return tab; }

- (void)showTab:(PanelTab)value {
    tab=value;
    for (int i=0; i<PanelCount; i++) [pages[i] setHidden:i!=(int)value];
    [query setHidden:value!=PanelSearch];
    [self setNeedsDisplay:YES];
}

- (void)focusSearch {
    [self showTab:PanelSearch];
    NSTextView *view=[workspace textView];
    NSRange range=[view selectedRange];
    if (range.length && range.length<80 && ![[[view string] substringWithRange:range] rangeOfString:@"\n"].length)
        [query setStringValue:[[view string] substringWithRange:range]];
    [[self window] makeFirstResponder:query];
    [query selectText:nil];
}

- (void)refresh {
    [issueList setIssues:[workspace issues]];
    [searchList setIssues:[workspace matches]];
    [self setNeedsDisplay:YES];
}

- (NSString *)titleForTab:(int)index {
    if (index==PanelIssues) {
        NSInteger count=[workspace errorCount]+[workspace warningCount];
        return count ? [NSString stringWithFormat:@"Issues %ld",(long)count] : @"Issues";
    }
    return index==PanelBuild ? @"Build log" : index==PanelOutput ? @"Output" : @"Search";
}
- (NSRect)rectForTab:(int)index {
    CGFloat x=12;
    for (int i=0; ; i++) {
        CGFloat width=ceil([[self titleForTab:i] sizeWithAttributes:[NSDictionary
            dictionaryWithObject:LMFont(12,YES) forKey:NSFontAttributeName]].width)+22;
        if (i==index) return NSMakeRect(x,5,width,26);
        x+=width+4;
    }
}

- (void)drawRect:(NSRect)dirty {
    CGFloat w=NSWidth([self bounds]);
    LMFill([self bounds],0xffffff,0);
    LMFill(NSMakeRect(0,0,w,Head),Bar,0);
    LMFill(NSMakeRect(0,0,w,1),0xd9e0e9,0);
    LMFill(NSMakeRect(0,Head-1,w,1),Border,0);
    for (int i=0; i<PanelCount; i++) {
        NSRect r=[self rectForTab:i];
        if (i==(int)tab) LMFill(r,Selected,7);
        int color=i==(int)tab ? SelectedText : 0x55637a;
        if (i==PanelIssues && [workspace errorCount]) color=Red;
        LMLabel([self titleForTab:i],NSMinX(r)+11,NSMinY(r)+5,NSWidth(r)-10,12,YES,color);
    }
    LPCDrawIcon(IconTrash,w-62,10,15,0x6b7a90);
    LPCDrawIcon(IconClose,w-32,10,15,0x6b7a90);
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
    dragStart=-1;
    if (p.y>Head) return;
    for (int i=0; i<PanelCount; i++) if (NSPointInRect(p,[self rectForTab:i])) { [workspace showPanelTab:i]; return; }
    CGFloat w=NSWidth([self bounds]);
    if (p.x>w-40) { [workspace togglePanel:self]; return; }
    if (p.x>w-70) {
        if (tab==PanelBuild || tab==PanelOutput) [(NSTextView *)[pages[tab] documentView] setString:@""];
        else if (tab==PanelSearch) [query setStringValue:@""], [workspace searchFor:@""];
        return;
    }
    dragStart=[event locationInWindow].y;
    dragHeight=[workspace panelHeight];
}
- (void)mouseDragged:(NSEvent *)event {
    if (dragStart>=0) [workspace setPanelHeight:dragHeight+[event locationInWindow].y-dragStart];
}
- (void)resetCursorRects {
    [self addCursorRect:NSMakeRect(0,0,NSWidth([self bounds]),5) cursor:[NSCursor resizeUpDownCursor]];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)action {
    if (sel_isEqual(action,@selector(insertNewline:))) { [workspace searchFor:[view string]]; return YES; }
    if (LPCIsCancel(action)) { [[self window] makeFirstResponder:[workspace textView]]; return YES; }
    return NO;
}
@end
