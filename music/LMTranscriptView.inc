// SPDX-License-Identifier: GPL-2.0-or-later
// The transcript drawer, shown beside the library or under the compact player.

static double phraseStart(NSDictionary *phrase) { return [[phrase objectForKey:@"start"] doubleValue]; }

@interface LMTranscriptList : LMRowList {
@public
    LMMusicController *c;
    NSArray *phrases;
    NSMutableArray *shown, *rows;   // Matching phrase numbers and their frames
    NSMutableDictionary *heights;   // Wrapped heights at this width, by phrase
    CGFloat laidOut;
    NSUInteger playing;
}
- (void)show:(NSArray *)items matching:(NSString *)query;
- (void)fitWidth:(CGFloat)width;
- (void)setPlaying:(NSUInteger)phrase;
- (NSUInteger)selectedPhrase;
@end

@implementation LMTranscriptList
- (id)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) {
        shown=[NSMutableArray new]; rows=[NSMutableArray new]; heights=[NSMutableDictionary new];
        playing=NSNotFound;
        [self setTracksHoveredRow:YES];
    }
    return self;
}
- (void)dealloc { [phrases release]; [shown release]; [rows release]; [heights release]; [super dealloc]; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (NSString *)accessibilityLabel { return @"Transcript"; }
- (NSUInteger)phraseAtRow:(NSUInteger)i {
    return i<[shown count]?[[shown objectAtIndex:i] unsignedIntegerValue]:NSNotFound;
}
- (NSUInteger)rowOfPhrase:(NSUInteger)i {
    return i==NSNotFound?NSNotFound:[shown indexOfObject:[NSNumber numberWithUnsignedInteger:i]];
}
- (NSUInteger)selectedPhrase { return [self phraseAtRow:[[self lumenAccessibilitySelection] firstIndex]]; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    NSUInteger n=[self phraseAtRow:i];
    if (n==NSNotFound) return nil;
    NSDictionary *phrase=[phrases objectAtIndex:n];
    return [NSString stringWithFormat:@"%@, %@%@",LMTranscriptClock(phraseStart(phrase)),
        [phrase objectForKey:@"text"],n==playing?@", Playing":@""];
}
- (NSRect)rectForRow:(NSUInteger)i { return i<[rows count]?[[rows objectAtIndex:i] rectValue]:NSZeroRect; }
- (NSDictionary *)style:(unsigned)color bold:(BOOL)bold {
    return [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(LMTypeLabelSize*c->scale,bold?LMTypeSemiBoldWeight:LMTypeRegularWeight),NSFontAttributeName,
        LMRawColor(color),NSForegroundColorAttributeName,nil];
}
- (CGFloat)textInset {
    NSString *widest=[phrases count]?LMTranscriptClock(phraseStart([phrases lastObject])):@"";
    return 2*LMSpace3+ceil(LMMeasureTabularString(widest,[self style:0 bold:YES]).width);
}
- (void)fitWidth:(CGFloat)width {
    if (width!=laidOut) [heights removeAllObjects];
    laidOut=width;
    [rows removeAllObjects];
    CGFloat y=LMSpace1, text=MAX(40,width-2*LMSpace1-[self textInset]-LMSpace2);
    NSDictionary *style=[self style:0 bold:NO];
    for (NSNumber *n in shown) {
        NSNumber *height=[heights objectForKey:n];
        if (!height) {
            CGFloat h=ceil(NSHeight([[[phrases objectAtIndex:[n unsignedIntegerValue]] objectForKey:@"text"]
                boundingRectWithSize:NSMakeSize(text,4000) options:NSStringDrawingUsesLineFragmentOrigin attributes:style]));
            height=[NSNumber numberWithDouble:MAX(LMSizeRow*c->scale,h+2*LMSpace2)];
            [heights setObject:height forKey:n];
        }
        [rows addObject:[NSValue valueWithRect:NSMakeRect(LMSpace1,y,width-2*LMSpace1,[height doubleValue])]];
        y+=[height doubleValue];
    }
    [self setFrameSize:NSMakeSize(width,y+LMSpace1)];
    [self setNeedsDisplay:YES];
}
- (void)show:(NSArray *)items matching:(NSString *)query {
    if (items!=phrases) {
        [phrases release]; phrases=[items retain];
        [heights removeAllObjects]; playing=NSNotFound;
    }
    NSIndexSet *found=LMPhrasesMatching(phrases,query);
    [shown removeAllObjects];
    for (NSUInteger i=[found firstIndex];i!=NSNotFound;i=[found indexGreaterThanIndex:i])
        [shown addObject:[NSNumber numberWithUnsignedInteger:i]];
    NSMutableArray *keys=[NSMutableArray array];
    for (NSNumber *n in shown) [keys addObject:[n stringValue]];
    NSUInteger selected=[[rowSelection indexes] firstIndex];
    NSString *key=selected<[[rowSelection keys] count]?[[rowSelection keys] objectAtIndex:selected]:nil;
    [self publishRows:keys selected:key && [keys containsObject:key]?[[key retain] autorelease]:nil];
    if (laidOut) [self fitWidth:laidOut];
}
- (void)setPlaying:(NSUInteger)phrase {
    if (phrase==playing) return;
    NSUInteger before=[self rowOfPhrase:playing], row=[self rowOfPhrase:phrase];
    // Follow along until someone scrolls away from the phrase being spoken.
    BOOL follow=before==NSNotFound || NSIntersectsRect([self visibleRect],[self rectForRow:before]);
    playing=phrase;
    if (row!=NSNotFound && follow) [self scrollRectToVisible:NSInsetRect([self rectForRow:row],0,-LMSpace2)];
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
}
- (BOOL)selectRow:(NSUInteger)i {
    [self publishRows:[self lumenAccessibilityItemIDs]
        selected:i<[shown count]?[[self lumenAccessibilityItemIDs] objectAtIndex:i]:nil];
    if (i<[shown count]) [self scrollRectToVisible:[self rectForRow:i]];
    [c refreshTranscript];
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i {
    NSUInteger phrase=[self phraseAtRow:i];
    if (phrase==NSNotFound || ![self selectRow:i]) return NO;
    [c playPhrase:phrase];
    return YES;
}
- (void)mouseDown:(NSEvent *)event {
    [[self window] makeFirstResponder:self];
    NSPoint at=[self convertPoint:[event locationInWindow] fromView:nil];
    for (NSUInteger i=0;i<[rows count];i++) if (NSPointInRect(at,[self rectForRow:i])) {
        [self lumenAccessibilityActivateAtIndex:i];
        return;
    }
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    [LMRawColor(p.windowBg) set]; NSRectFill(dirty);
    CGFloat inset=[self textInset];
    for (NSUInteger i=0;i<[rows count];i++) {
        NSRect row=[self rectForRow:i];
        if (NSMinY(row)>NSMaxY(dirty)) break;
        if (!NSIntersectsRect(row,dirty)) continue;
        NSUInteger n=[self phraseAtRow:i];
        BOOL current=n==playing;
        if (current) {
            [LMRawColor(p.accentSoft) set];
            [[NSBezierPath bezierPathWithRoundedRect:row xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
        }
        [self drawSelectionForRow:i inRect:row];
        NSDictionary *phrase=[phrases objectAtIndex:n];
        LMDrawTabularString(LMTranscriptClock(phraseStart(phrase)),NSMakePoint(NSMinX(row)+LMSpace3,NSMinY(row)+LMSpace2),
            [self style:current?p.accentText:p.mutedStrong bold:current]);
        [[phrase objectForKey:@"text"] drawInRect:NSMakeRect(NSMinX(row)+inset,NSMinY(row)+LMSpace2,
            NSWidth(row)-inset-LMSpace2,NSHeight(row)-LMSpace2) withAttributes:[self style:p.ink bold:NO]];
    }
}
@end

@interface LMTranscriptDrawer : NSView {
@public
    LMMusicController *c;
    LMTranscriptList *list;
    LMScrollView *scroll;
    LMBarField *search;
    LMBarButton *close, *stop, *quote, *summary;
    LMProgress *progress;
    MusicStatus *message;
}
- (id)initWithOwner:(LMMusicController *)owner;
- (void)refresh;
- (BOOL)holdsFocus;
- (void)focusContent;
@end

@implementation LMTranscriptDrawer
- (BOOL)isFlipped { return YES; }
- (id)initWithOwner:(LMMusicController *)owner {
    if (!(self=[super initWithFrame:NSMakeRect(0,0,LMLayoutInspector,LMLayoutListInitial)])) return nil;
    c=owner;
    close=button(self,c,@selector(hideTranscript:),@"Hide transcript");
    [close setIcon:LMIconClose]; [close setOutlined:NO];
    search=[[[LMBarField alloc] initWithFrame:NSZeroRect] autorelease];
    [[search cell] setPlaceholderString:@"Search transcript…"]; [search setToolTip:@"Search transcript"];
    [search setTarget:self]; [search setAction:@selector(focusContent)];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(searchChanged:)
        name:NSControlTextDidChangeNotification object:search];
    [self addSubview:search];
    list=[[[LMTranscriptList alloc] initWithFrame:NSMakeRect(0,0,LMLayoutInspector,LMSizeRow)] autorelease];
    list->c=c;
    scroll=pane(self,list);
    message=[[[MusicStatus alloc] initWithFrame:NSZeroRect] autorelease];
    [message setEditable:NO]; [message setSelectable:NO]; [message setBezeled:NO]; [message setDrawsBackground:NO];
    [[message cell] setWraps:YES]; [self addSubview:message];
    progress=[[[LMProgress alloc] initWithFrame:NSMakeRect(0,0,200,LMSizeProgressHeight)] autorelease];
    [self addSubview:progress];
    stop=button(self,c,@selector(cancelTranscript:),@"Cancel");
    quote=button(self,c,@selector(saveQuote:),@"Save Quote to Editor");
    summary=button(self,c,@selector(summarizeTranscript:),@"Summarize in Assistant…");
    return self;
}
- (void)dealloc { [[NSNotificationCenter defaultCenter] removeObserver:self]; [super dealloc]; }
- (void)searchChanged:(id)note {
    [list show:c->phrases matching:[search stringValue]];
    [list scrollPoint:NSZeroPoint];
    [self refresh];
}
- (BOOL)holdsFocus {
    id first=[[self window] firstResponder];
    return [first isKindOfClass:[NSView class]] && [first isDescendantOf:self];
}
- (void)focusContent {
    [[self window] makeFirstResponder:c->transcriber?(NSView *)stop:[scroll isHidden]?(NSView *)close:(NSView *)list];
}
- (void)arrange {
    CGFloat w=NSWidth([self bounds]), h=NSHeight([self bounds]), s=c->scale;
    CGFloat pad=w>LMLayoutDetailMin?LMSpace6:LMSpace3, inner=w-2*pad;
    CGFloat control=MAX(LMSizeControl,LMTypeActionHeight*s+LMSpace2);
    BOOL running=c->transcriber!=nil, some=[c->phrases count]>0 && !running;
    place(close,NSMakeRect(w-pad-control,LMSpace2,control,control));
    CGFloat y=LMSpace2+MAX(control,(LMTypeActionHeight+LMTypeCaptionHeight)*s)+LMSpace2, bottom=h-LMSpace3;

    NSString *names[]={@"Save Quote to Editor",@"Summarize in Assistant…"}, *brief[]={@"Save Quote",@"Summarize…"};
    LMBarButton *buttons[]={quote,summary};
    CGFloat widths[2];
    for (int i=0;i<2;i++) {
        [buttons[i] setFont:LMFont(LMTypeActionSize*s,NO)];
        widths[i]=ceil(LMStableTextWidth(names[i],LMTypeActionSize*s,LMTypeSemiBoldWeight))+2*LMSpace3;
    }
    BOOL row=widths[0]+widths[1]+LMSpace2<=inner, tight=!row && h<LMLayoutDetailMin;
    CGFloat half=floor((inner-LMSpace2)/2);
    for (int i=0;i<2;i++) {
        [buttons[i] configure:names[i] label:tight?brief[i]:names[i] selected:NO palette:LMPaletteCurrent()];
        NSRect frame=row?NSMakeRect(pad+i*(widths[0]+LMSpace2),bottom-control,widths[i],control):
            tight?NSMakeRect(pad+i*(half+LMSpace2),bottom-control,half,control):
            NSMakeRect(pad,bottom-(2-i)*control-(1-i)*LMSpace2,inner,control);
        place(buttons[i],some?frame:NSZeroRect);
    }
    if (some) bottom-=(row||tight?control:2*control+LMSpace2)+LMSpace2;
    [search setFont:LMFont(LMTypeLabelSize*s,NO)];
    place(search,some?NSMakeRect(pad,y,inner,control):NSZeroRect);
    if (some) y+=control+LMSpace2;
    BOOL rows=some && [list->shown count];
    place(scroll,rows?NSMakeRect(pad-LMSpace1,y,inner+2*LMSpace1,MAX(1,bottom-y)):NSZeroRect);
    if (rows) {
        // Reserve the scroller before wrapping, or its appearance would rewrap every phrase.
        CGFloat width=NSWidth([scroll frame])-[NSScroller scrollerWidth];
        if (list->laidOut!=width) [list fitWidth:width];
    }
    [progress setHidden:!running];
    [progress setFrame:NSMakeRect(pad,y,inner,LMSizeProgressHeight)];
    CGFloat text=running?y+LMSizeProgressHeight+LMSpace2:y;
    place(message,rows?NSZeroRect:NSMakeRect(pad-2,text,inner+4,MAX(LMTypeLabelHeight*s,
        MIN(4*LMTypeLabelHeight*s,bottom-text-(running?control+LMSpace2:0)))));
    [stop setFont:[quote font]];
    CGFloat stopWidth=ceil(LMStableTextWidth(@"Cancel",LMTypeActionSize*s,LMTypeSemiBoldWeight))+2*LMSpace3;
    place(stop,running?NSMakeRect(pad,text+LMTypeLabelHeight*s+LMSpace2,stopWidth,control):NSZeroRect);
}
- (void)setFrame:(NSRect)frame { [super setFrame:frame]; [self arrange]; }
- (void)refresh {
    LMPalette p=LMPaletteCurrent();
    BOOL running=c->transcriber!=nil, focused=[self holdsFocus];
    [self arrange];
    [message setFont:LMFont(LMTypeLabelSize*c->scale,NO)]; [message setTextColor:LMRawColor(p.mutedStrong)];
    [message setStringValue:running?(c->transcriptCanceled?@"Canceling…":@"Transcribing on this computer…"):
        c->transcriptNote?:[c->phrases count]?@"No matches":@""];
    [message setToolTip:[message stringValue]];
    LMAccessibilityCollectionDidChange(list);   // Read out a finished or failed job, which no event announces.
    [close configure:@"Hide transcript" label:@"" selected:NO palette:p];
    [stop configure:@"Cancel transcription" label:@"Cancel" selected:NO palette:p];
    [stop setEnabled:!c->transcriptCanceled];
    [quote setEnabled:[c allowed:@selector(saveQuote:)]];
    [summary setEnabled:[c allowed:@selector(summarizeTranscript:)]];
    [scroll setNeedsDisplay:YES]; [self setNeedsDisplay:YES];
    // A control that just disappeared must not keep the keyboard.
    if (focused && [(NSView *)[[self window] firstResponder] isHiddenOrHasHiddenAncestor]) [self focusContent];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    CGFloat w=NSWidth([self bounds]), s=c->scale, pad=w>LMLayoutDetailMin?LMSpace6:LMSpace3;
    [LMRawColor(p.windowBg) set]; NSRectFill(dirty);
    [LMColorBorder() set];
    if ([self superview]==c->surface) NSRectFill(NSMakeRect(0,0,LMStrokeRule,NSHeight([self bounds])));
    else NSRectFill(NSMakeRect(0,0,w,LMStrokeRule));
    CGFloat end=NSMinX([close frame])-LMSpace2;
    NSUInteger all=[c->phrases count], found=[list->shown count];
    NSString *heading=!all?@"Transcript":[[search stringValue] length]?
        [NSString stringWithFormat:@"Transcript · %lu of %lu",(unsigned long)found,(unsigned long)all]:
        [NSString stringWithFormat:@"Transcript · %lu %@",(unsigned long)all,all==1?@"phrase":@"phrases"];
    label(heading,NSMakeRect(pad,LMSpace2,end-pad,LMTypeActionHeight*s),LMTypeActionSize*s,YES,p.ink);
    label([c->transcript title],NSMakeRect(pad,LMSpace2+LMTypeActionHeight*s,end-pad,LMTypeCaptionHeight*s),
        LMTypeCaptionSize*s,NO,p.mutedStrong);
}
@end
