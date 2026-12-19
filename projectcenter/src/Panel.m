// SPDX-License-Identifier: GPL-2.0-or-later
#import "Core.h"

static const CGFloat Head=36, ResultHeight=28;

@implementation LPCResults
- (id)initWithFrame:(NSRect)frame workspace:(LPCWorkspace *)value
        placeholder:(NSString *)text label:(NSString *)name {
    if ((self=[super initWithFrame:frame])) {
        workspace=value;
        placeholder=[text copy];
        listLabel=[name copy];
        rowKeys=[NSMutableArray new];
        selected=-1;
        [self setTracksHoveredRow:YES];
    }
    return self;
}
- (void)dealloc {
    [issues release]; [rowKeys release]; [placeholder release]; [listLabel release];
    [super dealloc];
}
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (NSString *)accessibilityLabel { return listLabel ?: @"Results"; }

- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i>=[issues count]) return nil;
    LPCIssue *issue=[issues objectAtIndex:i];
    static NSString *const kinds[]={@"Error",@"Warning",@"Note",@"Match"};
    NSString *prefix=issue->level>=0 && issue->level<4 ? kinds[issue->level] : @"Result";
    if (issue->path)
        return [NSString stringWithFormat:@"%@: %@, %@ line %ld",prefix,issue->message ?: @"",
            [issue->path lastPathComponent],(long)issue->line];
    return [NSString stringWithFormat:@"%@: %@",prefix,issue->message ?: @""];
}

- (NSRect)rectForRow:(NSUInteger)i {
    return NSMakeRect(8,3+i*ResultHeight,MAX(0,NSWidth([self bounds])-16),ResultHeight-1);
}

- (BOOL)selectRow:(NSUInteger)i {
    if (i==NSNotFound || i>=[issues count]) {
        selected=-1;
        [self publishRows:rowKeys selected:nil];
        return YES;
    }
    selected=(NSInteger)i;
    [self publishRows:rowKeys selected:[rowKeys objectAtIndex:i]];
    [self scrollRectToVisible:NSMakeRect(0,i*ResultHeight,10,ResultHeight+3)];
    [self setNeedsDisplay:YES];
    return YES;
}

- (BOOL)activateRow:(NSUInteger)i {
    if (i>=[issues count]) return NO;
    [self selectRow:i];
    [workspace showIssue:[issues objectAtIndex:i]];
    return YES;
}

- (void)setIssues:(NSArray *)value {
    [issues autorelease];
    issues=[value copy];
    [rowKeys removeAllObjects];
    NSMutableSet *seen=[NSMutableSet setWithCapacity:[issues count]];
    for (LPCIssue *issue in issues) {
        NSString *base=[NSString stringWithFormat:@"%d:%@:%ld:%ld:%@",issue->level,
            issue->path ?: @"",(long)issue->line,(long)issue->column,issue->message ?: @""];
        NSString *cand=base;
        NSUInteger n=2;
        while ([seen containsObject:cand]) cand=[NSString stringWithFormat:@"%@#%lu",base,(unsigned long)n++];
        [seen addObject:cand];
        [rowKeys addObject:cand];
    }
    selected=-1;
    NSSize size=[[self enclosingScrollView] contentSize];
    [self setFrameSize:NSMakeSize(size.width,MAX(size.height,[issues count]*ResultHeight+6))];
    [self publishRows:rowKeys selected:nil];
    [self setNeedsDisplay:YES];
}
- (void)resizeWithOldSuperviewSize:(NSSize)old {
    NSSize size=[[self enclosingScrollView] contentSize];
    [self setFrameSize:NSMakeSize(size.width,MAX(size.height,[issues count]*ResultHeight+6))];
}

- (void)drawRect:(NSRect)dirty {
    static const int icons[]={IconError,IconWarning,IconNote,IconSearch}, tints[]={Red,Amber,Faint,Faint};
    CGFloat w=NSWidth([self bounds]);
    LMPalette p=LMPaletteCurrent();
    [LMRawColor(p.controlBg) setFill];
    NSRectFill(dirty);
    if (![issues count]) {
        LMDrawLabel(placeholder,NSMakeRect(18,12,MAX(0,w-36),18),LMFont(12,NO),LMRawColor(p.muted));
        return;
    }
    for (NSInteger i=MAX(0,floor((NSMinY(dirty)-3)/ResultHeight)); i<(NSInteger)[issues count]; i++) {
        LPCIssue *issue=[issues objectAtIndex:i];
        CGFloat y=3+i*ResultHeight;
        if (y>NSMaxY(dirty)) break;
        [self drawSelectionForRow:(NSUInteger)i inRect:[self rectForRow:(NSUInteger)i]];
        CGFloat x=issue->level==2 ? 36 : 18;
        LPCDrawIcon(icons[issue->level],x,y+7,13,tints[issue->level]);
        CGFloat placeWidth=issue->path ? MIN(220,w*.34) : 0;
        LMLabel(issue->message,x+22,y+6,w-x-placeWidth-50,12,i==selected,issue->level==2?Muted:Ink);
        if (issue->path) {
            NSString *place=[NSString stringWithFormat:@"%@:%ld",[issue->path lastPathComponent],(long)issue->line];
            CGFloat width=MIN(placeWidth,ceil([place sizeWithAttributes:[NSDictionary
                dictionaryWithObject:LMFont(12,NO) forKey:NSFontAttributeName]].width)+3);
            LMDrawLabel(place,NSMakeRect(w-18-width,y+6,width,18),LMFont(12,NO),LMRawColor(p.accentText));
        }
    }
}

- (void)mouseDown:(NSEvent *)event {
    [[self window] makeFirstResponder:self];
    NSInteger hit=floor(([self convertPoint:[event locationInWindow] fromView:nil].y-3)/ResultHeight);
    if (hit>=0 && hit<(NSInteger)[issues count]) [self activateRow:(NSUInteger)hit];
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

- (NSString *)titleForTab:(int)index {
    if (index==PanelIssues) {
        NSInteger count=[workspace errorCount]+[workspace warningCount];
        return count ? [NSString stringWithFormat:@"Issues %ld",(long)count] : @"Issues";
    }
    return index==PanelBuild ? @"Build log" : index==PanelOutput ? @"Output" : @"Search";
}

- (void)layoutHeaderAnimated:(BOOL)animated {
    CGFloat w=NSWidth([self bounds]);
    BOOL rtl=LMViewIsRTL(self);
    LMPalette p=LMPaletteCurrent();
    [tabMark setFrame:NSMakeRect(0,0,w,Head)];
    CGFloat x=8;
    for (int i=0; i<PanelCount; i++) {
        NSString *label=[self titleForTab:i];
        BOOL selected=i==(int)tab;
        BOOL hasErrors=(i==PanelIssues && [workspace errorCount]>0);
        [tabButtons[i] setDestructive:hasErrors && !selected];
        [tabButtons[i] configure:label label:label selected:selected palette:p];
        CGFloat bw=ceil([label sizeWithAttributes:[NSDictionary
            dictionaryWithObject:LMFont(12.5,YES) forKey:NSFontAttributeName]].width)+2*LMSpace3;
        NSRect logical=NSMakeRect(x,2,bw,LMSizeControl);
        [tabButtons[i] setFrame:LMLogicalRect([self bounds],logical,rtl)];
        x+=bw+2;
    }
    if ((int)tab>=0 && (int)tab<PanelCount)
        [tabMark selectRect:[tabButtons[tab] frame] palette:p animated:animated];

    [closeButton configure:@"Hide Lower Panel (Ctrl+J)" label:@"" selected:NO palette:p];
    [closeButton setFrame:LMLogicalRect([self bounds],NSMakeRect(w-38,2,LMSizeControl,LMSizeControl),rtl)];

    BOOL canClear=(tab==PanelBuild || tab==PanelOutput || tab==PanelSearch);
    [clearButton setHidden:!canClear];
    [clearButton configure:tab==PanelSearch ? @"Clear Search" : @"Clear Log" label:@"" selected:NO palette:p];
    [clearButton setFrame:LMLogicalRect([self bounds],NSMakeRect(w-74,2,LMSizeControl,LMSizeControl),rtl)];

    CGFloat queryRight=canClear ? w-82 : w-46;
    CGFloat queryW=MIN(224,MAX(110,queryRight-x-LMSpace3));
    [query setFrame:LMLogicalRect([self bounds],NSMakeRect(queryRight-queryW,2,queryW,LMSizeControl),rtl)];
}

- (id)initWithFrame:(NSRect)frame workspace:(LPCWorkspace *)value {
    if (!(self=[super initWithFrame:frame])) return nil;
    workspace=value;
    dragStart=-1;
    PCProject *project=[value project];
    issueList=[[[LPCResults alloc] initWithFrame:NSMakeRect(0,0,100,100) workspace:value
        placeholder:@"No issues. Build the project to check it." label:@"Issues"] autorelease];
    searchList=[[[LPCResults alloc] initWithFrame:NSMakeRect(0,0,100,100) workspace:value
        placeholder:@"Type a word above and press Return to search every project file."
        label:@"Search Results"] autorelease];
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

    tabMark=[[[LMPillMark alloc] initWithFrame:NSMakeRect(0,0,NSWidth(frame),Head)] autorelease];
    [self addSubview:tabMark];
    for (int i=0; i<PanelCount; i++) {
        LMBarButton *btn=[[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [btn setTag:i];
        [btn setFont:LMFont(12.5,NO)];
        [btn setDrawsSelectedBackground:NO];
        [btn setTarget:self];
        [btn setAction:@selector(chooseTab:)];
        tabButtons[i]=btn;
        [self addSubview:btn];
    }

    clearButton=[[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [clearButton setIcon:LMIconTrash];
    [clearButton setTarget:self];
    [clearButton setAction:@selector(clearActiveTab:)];
    [self addSubview:clearButton];

    closeButton=[[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [closeButton setIcon:LMIconClose];
    [closeButton setTarget:workspace];
    [closeButton setAction:@selector(togglePanel:)];
    [self addSubview:closeButton];

    query=[[[LMBarField alloc] initWithFrame:NSMakeRect(NSWidth(frame)-300,2,220,LMSizeControl)] autorelease];
    [[query cell] setPlaceholderString:@"Find in project"];
    [query setToolTip:@"Find in project (Ctrl+Shift+F)"];
    [query setFont:LMFont(12.5,NO)];
    [query setDelegate:(id)self];
    [self addSubview:query];

    [self showTab:PanelIssues animated:NO];
    [self applyColors];
    return self;
}

- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [super resizeSubviewsWithOldSize:old];
    CGFloat w=NSWidth([self bounds]), h=NSHeight([self bounds]);
    for (int i=0; i<PanelCount; i++) [pages[i] setFrame:NSMakeRect(0,Head,w,MAX(0,h-Head))];
    [self layoutHeaderAnimated:NO];
}

- (void)applyColors {
    for (int i=0; i<PanelCount; i++) {
        [pages[i] setBackgroundColor:LMColorSurfaceBg()];
        NSTextView *log=[pages[i] documentView];
        if ([log isKindOfClass:[NSTextView class]]) {
            [log setBackgroundColor:LMColorSurfaceBg()];
            LPCRecolorText([log textStorage]);
        }
    }
    [query setBackgroundColor:LMColorSurfaceBg()];
    [query setTextColor:LMColorInk()];
    [self layoutHeaderAnimated:NO];
    [issueList setNeedsDisplay:YES];
    [searchList setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (PanelTab)tab { return tab; }

- (void)chooseTab:(LMBarButton *)sender {
    [workspace showPanelTab:(PanelTab)[sender tag]];
}
- (void)clearActiveTab:(id)sender {
    if (tab==PanelBuild || tab==PanelOutput) [(NSTextView *)[pages[tab] documentView] setString:@""];
    else if (tab==PanelSearch) { [query setStringValue:@""]; [workspace searchFor:@""]; }
}

- (void)showTab:(PanelTab)value { [self showTab:value animated:YES]; }
- (void)showTab:(PanelTab)value animated:(BOOL)animated {
    BOOL changed=(tab!=value);
    tab=value;
    for (int i=0; i<PanelCount; i++) [pages[i] setHidden:i!=(int)value];
    [query setHidden:value!=PanelSearch];
    [self layoutHeaderAnimated:animated && changed];
    [self setNeedsDisplay:YES];
}

- (void)focusSearch {
    [self showTab:PanelSearch animated:YES];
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
    [self layoutHeaderAnimated:[tabMark isAnimating]];
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty {
    CGFloat w=NSWidth([self bounds]);
    LMPalette p=LMPaletteCurrent();
    [LMRawColor(p.controlBg) setFill];
    NSRectFill([self bounds]);
    [LMRawColor(p.windowBg) setFill];
    NSRectFill(NSMakeRect(0,0,w,Head));
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(0,0,w,1));
    NSRectFill(NSMakeRect(0,Head-1,w,1));
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
    dragStart=-1;
    if (p.y>Head) return;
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
