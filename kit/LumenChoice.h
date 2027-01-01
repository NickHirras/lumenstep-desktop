// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenKit.h"
#import "LumenIcons.h"
#import "LumenLayout.h"
#import "LumenScroll.h"
#import "LumenAccessibleCollection.h"
#import "LumenTypeToFind.h"

@class LMChoice;

// Keep pop-up selection in the owning Wayland surface. A transient menu
// window cannot assume a global screen position or grab the pointer.
// Typing goes to an item by its name. A list of more than LMLayoutChoiceSearch
// items has a search field over its rows and shows only what matches.
@interface LMChoiceMenu : NSView <LMAccessibleCollection> {
    LMChoice *button;
    NSArray *items, *names;       // as the control had them last, and folded for the search
    NSMutableArray *rows, *rowIDs; // the numbers of the items to show, and their identities
    NSInteger first, highlight, count; // the first row in view, the highlighted item and how many rows fit
    NSInteger restFirst, restHighlight; // before the search
    CGFloat scale, rowHeight, rowOffset, restRowOffset;
    NSRect box, field;            // no field in a short list
    NSString *query;
    LMTypeToFind find;
    BOOL cursorPushed, wantsKeyboard, fieldPressed;
}
- (void)open:(LMChoice *)sender;
- (void)finish:(BOOL)apply;
- (BOOL)isSearchable;
- (NSString *)query;
- (void)setQuery:(NSString *)text;
@end

// GNUstep sizes the title frame to the title, so a long one runs under the arrows.
@interface NSCell (LMChoiceText)
- (void)_drawText:(NSString *)text inFrame:(NSRect)frame;
@end
@interface LMChoiceCell : NSPopUpButtonCell
@end
@implementation LMChoiceCell
- (void)_drawText:(NSString *)text inFrame:(NSRect)frame {
    // From the leading edge as far as the words in a field, or nearer where they only just fit.
    NSRect box=[[self controlView] bounds];
    NSDictionary *face=[NSDictionary dictionaryWithObject:[self font] forKey:NSFontAttributeName];
    CGFloat near=LMSpace1, room=NSWidth(box)-LMSpace6-near, taken=ceil([text sizeWithAttributes:face].width)+1;
    CGFloat lead=near+MAX(0,MIN(LMSpace3-near,room-taken));
    frame.size.width=MAX(0,MIN(taken,room));
    frame.origin.x=LMViewIsRTL([self controlView]) ? NSMaxX(box)-lead-NSWidth(frame) : NSMinX(box)+lead;
    [super _drawText:LMFit(text,NSWidth(frame),face) inFrame:frame];
}
@end

@interface LMChoice : NSPopUpButton {
    BOOL showsNotes;
}
// Whether a text in an item's representedObject stands after its title, as a few words in a pill such as Unplugged or
// Sign in. It is spoken with the title. Off, a representedObject is the owner's own and never shown.
- (void)setShowsNotes:(BOOL)flag;
- (NSString *)noteAtIndex:(NSInteger)index;
// Override both to attach the list to another control, such as an editable field.
- (NSRect)choiceRect; // the list hangs from this rectangle and uses its width as a minimum
- (NSView *)choiceFocus; // takes the keyboard when the list closes
- (BOOL)accessibilityExpanded; // its option list is open
- (BOOL)accessibilityPerformPress;
@end

@implementation LMChoice
+ (Class)cellClass { return [LMChoiceCell class]; }
- (void)setShowsNotes:(BOOL)flag { showsNotes=flag; }
- (NSString *)noteAtIndex:(NSInteger)index {
    id note=showsNotes ? [[self itemAtIndex:index] representedObject] : nil;
    return [note isKindOfClass:[NSString class]] && [note length] ? note : nil;
}
- (NSRect)choiceRect { return [self bounds]; }
- (NSView *)choiceFocus { return self; }
- (void)mouseDown:(NSEvent *)event {
    if (![self isEnabled] || ![self numberOfItems] || [self accessibilityExpanded]) return;
    LMChoiceMenu *menu=[LMChoiceMenu new];
    [menu open:self]; [menu release];
}
- (void)keyDown:(NSEvent *)event {
    NSString *key=[event charactersIgnoringModifiers];
    unichar c=[key length] ? [key characterAtIndex:0] : 0;
    // Tab moves on. A letter opens the list and is the first one typed in it. Escape and commands are not for the list.
    if (c==NSBackTabCharacter || (c==NSTabCharacter && ([event modifierFlags]&NSShiftKeyMask)))
        [[self window] selectKeyViewPrecedingView:self];
    else if (c==NSTabCharacter) [[self window] selectKeyViewFollowingView:self];
    else if (c==' ' || c=='\r' || c=='\n' || c=='\003' || c==NSUpArrowFunctionKey || c==NSDownArrowFunctionKey)
        [self mouseDown:event];
    else if (LMFindText(event)) {
        [self mouseDown:event];
        if ([self accessibilityExpanded]) [[[self window] firstResponder] keyDown:event];
    } else [[self nextResponder] keyDown:event];
}
- (BOOL)accessibilityExpanded {
    id menu=[[self window] firstResponder];
    return [menu isKindOfClass:[LMChoiceMenu class]] && [menu lumenAccessibilityMenuOwner]==self;
}
// NSPopUpButton's own press opens a separate menu window.
- (BOOL)accessibilityPerformPress {
    if (![self isEnabled] || ![self numberOfItems]) return NO;
    [self mouseDown:nil]; return YES;
}
@end

@implementation LMChoiceMenu
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (NSUInteger)lumenTouchScrollAxes { return (NSInteger)[rows count]>count ? 1 : 0; }
- (BOOL)lumenDefersTouchClick { return YES; }
static NSString *lmChoiceTitle(id owner, NSInteger index) {
    NSMenuItem *item=[(NSArray *)owner objectAtIndex:index];
    return [item isEnabled] && ![item isSeparatorItem] ? [item title] : nil;
}
- (BOOL)isSearchable { return !NSIsEmptyRect(field); }
- (NSString *)query { return query ?: @""; }

// ---- Items and rows ----

- (NSInteger)itemAtRow:(NSInteger)row {
    return row>=0 && row<(NSInteger)[rows count] ? [[rows objectAtIndex:row] integerValue] : -1;
}
- (NSInteger)rowOfItem:(NSInteger)index {
    NSUInteger row=index<0 ? NSNotFound : [rows indexOfObject:[NSNumber numberWithInteger:index]];
    return row==NSNotFound ? -1 : (NSInteger)row;
}
- (BOOL)canChoose:(NSInteger)index {
    return index>=0 && index<(NSInteger)[items count] && lmChoiceTitle(items,index);
}
// The next row that can be chosen, or `from`.
- (NSInteger)step:(NSInteger)dir from:(NSInteger)from {
    for (NSInteger row=from+dir;row>=0 && row<(NSInteger)[rows count];row+=dir)
        if ([self canChoose:[self itemAtRow:row]]) return row;
    return from;
}
- (void)scrollTo:(NSInteger)row {
    if (row>=0) { first=MAX(row-count+1,MIN(first,row)); rowOffset=0; }
    first=MAX(0,MIN(first,(NSInteger)[rows count]-count));
    if (first+count>=(NSInteger)[rows count]) rowOffset=0;
}
// The rows that answer the search, in the order of the list. A name that only has the letters inside
// a word is shown when no word begins with them. The highlight goes to the best one.
- (void)filter {
    NSString *typed=LMFindFold([[self query] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]);
    NSInteger n=[items count], best=-1;
    LMFindRank least=LMFindNone, top=LMFindNone;
    [rows removeAllObjects]; [rowIDs release];
    if ([typed length]) {
        if (!names) {
            NSMutableArray *folded=[NSMutableArray arrayWithCapacity:n];
            for (NSMenuItem *item in items) [folded addObject:[item isSeparatorItem] ? @"" : LMFindFold([item title])];
            names=[folded copy];
        }
        least=LMFindInside;
        for (NSString *name in names) if (LMFindRankOf(name,typed)>=LMFindWord) { least=LMFindWord; break; }
    }
    for (NSInteger i=0;i<n;i++) {
        LMFindRank rank=least ? LMFindRankOf([names objectAtIndex:i],typed) : LMFindNone;
        if (rank<least) continue;
        [rows addObject:[NSNumber numberWithInteger:i]];
        if (rank>top && [self canChoose:i]) { top=rank; best=i; }
    }
    if (least) highlight=best;
    NSMutableArray *shown=[NSMutableArray arrayWithCapacity:[rows count]];
    for (NSNumber *row in rows) [shown addObject:[items objectAtIndex:[row integerValue]]];
    rowIDs=[LMAccessibilityMenuItemIDs(shown) mutableCopy];
}
- (void)take:(NSArray *)list {
    [items release]; items=[list copy];
    [names release]; names=nil;
}
// An app can fill the control again while its list is open. Stay at the item of the same name.
- (void)sync {
    NSArray *now=[button itemArray];
    if (!items || [items isEqualToArray:now]) return;
    NSString *title=highlight>=0 && highlight<(NSInteger)[items count] ? [[[[items objectAtIndex:highlight] title] copy] autorelease] : nil;
    [self take:now];
    [self filter];
    highlight=title ? [button indexOfItemWithTitle:title] : -1;
    if ([self rowOfItem:highlight]<0 || ![self canChoose:highlight]) highlight=[self itemAtRow:[self step:1 from:-1]];
    restHighlight=highlight; restFirst=0; restRowOffset=0;
    [self scrollTo:[self rowOfItem:highlight]];
}
- (void)changed {
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
}
- (void)announce:(NSString *)text {
    NSAccessibilityPostNotificationWithUserInfo(self,NSAccessibilityAnnouncementRequestedNotification,
        [NSDictionary dictionaryWithObject:text forKey:NSAccessibilityAnnouncementKey]);
}
- (NSString *)result {
    NSUInteger n=[rows count];
    return !n ? @"No matches" : n==1 ? @"1 match" : [NSString stringWithFormat:@"%lu matches",(unsigned long)n];
}
- (void)setQuery:(NSString *)text {
    if (![self isSearchable]) return;
    // Nothing begins with a space.
    while ([text hasPrefix:@" "]) text=[text substringFromIndex:1];
    if ([text length]>64) return;
    if ([[self query] isEqual:text ?: @""]) return;
    if (![query length]) { restFirst=first; restRowOffset=rowOffset; restHighlight=highlight; }
    [query release]; query=[text copy];
    [self filter];
    if ([query length]) { first=0; [self scrollTo:[self rowOfItem:highlight]]; }
    else { first=restFirst; rowOffset=restRowOffset; highlight=restHighlight; [self scrollTo:-1]; }
    [self changed];
    [self announce:[query length] ? [self result] : [NSString stringWithFormat:@"All %lu shown",(unsigned long)[rows count]]];
}

// ---- Place ----

- (void)place {
    // The rows follow the text of a control that is drawn larger.
    CGFloat size=[[button font] pointSize]/LMTypeLabelSize;
    scale=size>=1.15 ? MIN(2.0,size) : 1.0;
    rowHeight=ceil(31*scale);
    NSInteger n=[items count];
    CGFloat search=n>LMLayoutChoiceSearch ? ceil(LMSizeControl*scale)+LMSpace1 : 0;
    NSRect r=[self convertRect:[button choiceRect] fromView:button];
    // Keep the field visible, including in short appointment editors.
    CGFloat below=NSHeight([self bounds])-NSMaxY(r)-9, above=NSMinY(r)-9;
    BOOL up=below<MIN(11,n)*rowHeight+search+8 && above>below;
    CGFloat room=(up?above:below)-8;
    // A search takes the place of rows only where some remain.
    if (room-search<3*rowHeight) search=0;
    count=MIN(MIN(11,MAX(1,(NSInteger)((room-search)/rowHeight))),n);
    CGFloat height=count*rowHeight+search+8;
    CGFloat width=MAX(NSWidth(r),search ? LMSizeTextMenu*scale : 88);
    // A compact trigger can be much narrower than its commands. Reserve
    // the checkmark and both title weights so hovering never clips a label.
    CGFloat limit=MIN(LMSizeMenuMax*scale,NSWidth([self bounds])-16);
    for (NSInteger i=0;i<n && width<limit;i++) {
        NSString *note=[button noteAtIndex:i];
        CGFloat needed=LMStableTextWidth([[items objectAtIndex:i] title],13*scale,LMTypeSemiBoldWeight);
        needed+=43*scale+2;
        if (note) needed+=14*scale+ceil([LMFont(10.5*scale,YES) widthOfString:note]);
        width=MAX(width,MIN(limit,ceil(needed)));
    }
    width=MIN(width,NSWidth([self bounds])-16);
    CGFloat x=LMViewIsRTL(button) ? NSMaxX(r)-width : NSMinX(r);
    x=MAX(8,MIN(x,NSWidth([self bounds])-width-8));
    CGFloat y=up?NSMinY(r)-height-1:NSMaxY(r)+1;
    box=NSMakeRect(x,MAX(8,MIN(y,NSHeight([self bounds])-height-8)),width,height);
    // The box keeps its size and place while the rows are filtered, and the field stays at its top.
    field=search ? NSMakeRect(x+LMSpace1,NSMinY(box)+LMSpace1,width-2*LMSpace1,search-LMSpace1) : NSZeroRect;
}
- (CGFloat)rowsTop { return NSMinY(box)+LMSpace1+([self isSearchable] ? NSHeight(field)+LMSpace1 : 0); }
- (NSRect)rowsRect {
    return NSMakeRect(NSMinX(box),[self rowsTop],NSWidth(box),count*rowHeight);
}
- (BOOL)lumenCanScrollMomentumAtPoint:(NSPoint)point {
    return [self lumenTouchScrollAxes] &&
        NSPointInRect([self convertPoint:point fromView:nil], [self rowsRect]);
}
- (void)open:(LMChoice *)sender {
    button=[sender retain];
    // Opened with a key, there is something to type on. A finger gets the on-screen keyboard from the field.
    wantsKeyboard=[[NSApp currentEvent] type]==NSKeyDown;
    NSView *root=[[sender window] contentView];
    [self setFrame:[root bounds]];
    [self setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [root addSubview:self];
    LMWindowRefreshOccludedTracking([sender window]);
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(ownerDidResize:)
        name:NSWindowDidResizeNotification object:[sender window]];
    rows=[NSMutableArray new];
    [self take:[sender itemArray]];
    [self filter];
    [self place];
    highlight=[sender indexOfSelectedItem];
    if (![self canChoose:highlight]) highlight=[self itemAtRow:[self step:1 from:-1]];
    first=MAX(0,highlight)-count/2;
    [self scrollTo:-1];
    NSWindow *win=[sender window];
    [win setAcceptsMouseMovedEvents:YES];
    if (!cursorPushed) {
        [[NSCursor arrowCursor] push];
        cursorPushed=YES;
    }
    [win invalidateCursorRectsForView:self];
    [win makeFirstResponder:self];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    [self addCursorRect:[self bounds] cursor:[NSCursor arrowCursor]];
}
// The on-screen keyboard makes the window smaller once someone asks to type. Other times the list closes.
- (void)replace {
    if (![button window] || [button isHiddenOrHasHiddenAncestor]) { [self finish:NO]; return; }
    [self place];
    [self scrollTo:[self rowOfItem:highlight]];
    [self changed];
}
- (void)ownerDidResize:(NSNotification *)note {
    (void)note;
    if (!fieldPressed) { [self finish:NO]; return; }
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [self performSelector:@selector(replace) withObject:nil afterDelay:0];
}
- (void)dealloc {
    if (cursorPushed) {
        cursorPushed=NO;
        [NSCursor pop];
    }
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    LMTypeToFindReset(&find);
    [items release]; [names release]; [rows release]; [rowIDs release]; [query release];
    [button release];
    [super dealloc];
}
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (rows) LMAccessibilityCollectionDidChange(self);
}

// ---- Drawing ----

- (NSRect)clearRect {
    if (![query length]) return NSZeroRect;
    CGFloat side=round(18*scale), inset=round((NSHeight(field)-side)/2);
    return LMLogicalRect(field,NSMakeRect(NSMaxX(field)-side-inset,NSMinY(field)+inset,side,side),LMViewIsRTL(button));
}
// A search bar with the keyboard in it, as the HIG's shape table has it.
- (void)drawField:(LMPalette)p mirrored:(BOOL)rtl {
    CGFloat side=round(LMSpace4*scale), radius=NSHeight(field)/2;
    LMFill(field,p.accentFocus,radius);
    LMFill(NSInsetRect(field,LMStrokeFocus,LMStrokeFocus),p.canvas,radius-LMStrokeFocus);
    LMDrawIcon(LMIconSearch,LMLogicalRect(field,NSMakeRect(NSMinX(field)+10*scale,round(NSMidY(field)-side/2),side,side),rtl),
        LMRawColor(p.accentText),rtl);
    NSRect clear=[self clearRect];
    if (!NSIsEmptyRect(clear)) {
        [[LMRawColor(p.ink) colorWithAlphaComponent:p.dark ? 0.14 : 0.08] setFill];
        [[NSBezierPath bezierPathWithOvalInRect:clear] fill];
        LMDrawIcon(LMIconClose,NSInsetRect(clear,3.5*scale,3.5*scale),LMRawColor(p.mutedStrong),rtl);
    }
    BOOL typed=[query length]>0;
    NSDictionary *face=[NSDictionary dictionaryWithObjectsAndKeys:LMFont(13*scale,NO),NSFontAttributeName,
        LMRawColor(typed ? p.ink : p.muted),NSForegroundColorAttributeName,nil];
    CGFloat lead=10*scale+side+LMSpace2, room=MAX(0,NSWidth(field)-lead-(typed ? NSHeight(field) : LMSpace3)-LMStrokeFocus);
    // The end of a long search stays in view.
    NSString *words=typed ? query : LMFit(@"Search",room,face);
    while ([words length] && [words sizeWithAttributes:face].width>room)
        words=[words substringFromIndex:NSMaxRange([words rangeOfComposedCharacterSequenceAtIndex:0])];
    NSSize taken=[words sizeWithAttributes:face];
    NSRect at=LMLogicalRect(field,NSMakeRect(NSMinX(field)+lead,round(NSMidY(field)-taken.height/2),ceil(taken.width),taken.height),rtl);
    [words drawAtPoint:at.origin withAttributes:face];
    // The caret stands after what was typed: at the left of letters that are read from the right.
    unichar last=typed && [words length] ? [words characterAtIndex:[words length]-1] : 0;
    BOOL left=typed ? (last>=0x590 && last<0x900) || (last>=0xfb1d && last<0xfe00) || (last>=0xfe70 && last<0xfeff) : !rtl;
    CGFloat tall=round(LMSpace4*scale);
    [LMRawColor(p.accentText) setFill];
    NSRectFill(NSMakeRect(left ? NSMinX(at)-LMStrokeFocus : NSMaxX(at),round(NSMidY(field)-tall/2),LMStrokeRule*scale,tall));
}
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    [self sync];
    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(button ?: (NSView *)self);
    [[[NSColor blackColor] colorWithAlphaComponent:p.dark ? 0.28 : 0.10] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSOffsetRect(NSInsetRect(box, -1, -1), 0, 3)
        xRadius:LMRadiusOverlay + 1 yRadius:LMRadiusOverlay + 1] fill];
    LMFill(NSInsetRect(box,-1,-1),p.border,LMRadiusOverlay);
    LMFill(box,p.controlBg,LMRadiusOverlay - 1);
    if ([self isSearchable]) [self drawField:p mirrored:rtl];
    unsigned selBg = LMSelectionOnSurface(&p, p.controlBg, YES);
    CGFloat start=[self rowsTop], s=scale;
    NSInteger shown=[rows count];
    if (!shown) {
        NSDictionary *face=[NSDictionary dictionaryWithObjectsAndKeys:LMFont(13*s,NO),NSFontAttributeName,
            LMRawColor(p.muted),NSForegroundColorAttributeName,nil];
        NSString *none=LMFit([self result],NSWidth(box)-2*LMSpace3,face);
        NSSize size=[none sizeWithAttributes:face];
        [none drawAtPoint:NSMakePoint(round(NSMidX(box)-size.width/2),round(start+(rowHeight-size.height)/2)) withAttributes:face];
    }
    [NSGraphicsContext saveGraphicsState];
    NSRectClip([self rowsRect]);
    for (NSInteger i=0;i<count+(rowOffset>0) && first+i<shown;i++) {
        CGFloat top=start+i*rowHeight-rowOffset;
        NSInteger index=[self itemAtRow:first+i];
        NSMenuItem *item=[items objectAtIndex:index];
        BOOL enabled=[item isEnabled];
        // A rule before the first item of an unavailable group. Matches from all over have no groups.
        if (![query length] && !enabled && index>0 && [[items objectAtIndex:index-1] isEnabled]) {
            [[LMColorBorder() colorWithAlphaComponent:0.85] setFill];
            NSRectFill(NSMakeRect(box.origin.x+10,top,MAX(0.0,box.size.width-20),LMStrokeRule));
        }
        if (enabled && index==highlight)
            LMFill(NSMakeRect(box.origin.x+4,top,box.size.width-8,rowHeight),selBg,LMRadiusControl);
        if (index==[button indexOfSelectedItem]) {
            NSRect chk = LMLogicalRect(box, NSMakeRect(box.origin.x+8*s, top+8*s, 15*s, 15*s), rtl);
            LMDrawIcon(LMIconCheck, chk, LMRawColor(enabled ? p.accentText : p.disabledText), rtl);
        }
        CGFloat trailing=43.0*s;
        NSString *badge=[button noteAtIndex:index];
        if (badge) {
            NSDictionary *ba=[NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(10.5*s,YES),NSFontAttributeName,
                LMRawColor(enabled?p.mutedStrong:p.disabledText),NSForegroundColorAttributeName,nil];
            NSSize bs=[badge sizeWithAttributes:ba];
            CGFloat pw=ceil(bs.width)+14.0*s, ph=18.0*s;
            NSRect pr=LMLogicalRect(box,NSMakeRect(NSMaxX(box)-10.0*s-pw,round(top+15.5*s-ph*0.5),pw,ph),rtl);
            NSBezierPath *pill=[NSBezierPath bezierPathWithRoundedRect:pr xRadius:ph*0.5 yRadius:ph*0.5];
            [[LMRawColor(p.ink) colorWithAlphaComponent:0.045] setFill]; [pill fill];
            [[LMRawColor(p.outline) colorWithAlphaComponent:0.42] setStroke];
            [pill setLineWidth:LMStrokeRule]; [pill stroke];
            [badge drawAtPoint:NSMakePoint(round(NSMidX(pr)-bs.width*0.5),round(NSMidY(pr)-bs.height*0.5))
                withAttributes:ba];
            trailing=25.0*s+pw+18.0*s;
        }
        // From the leading edge, after the check mark. A label is drawn from the left of its rectangle, so mirrored it
        // gets one as wide as its words.
        NSFont *face=LMFont(13*s,enabled && index==highlight);
        NSString *words=[item title];
        CGFloat room=MAX(0.0,box.size.width-trailing-2);
        if (rtl) room=MIN(room,ceil([words sizeWithAttributes:[NSDictionary dictionaryWithObject:face forKey:NSFontAttributeName]].width)+2);
        LMDrawLabel(words,LMLogicalRect(box,NSMakeRect(box.origin.x+27*s,top+7*s,room,19*s),rtl),face,
            LMRawColor(enabled ? p.ink : p.disabledText));
    }
    [NSGraphicsContext restoreGraphicsState];
    if (shown>count) {
        CGFloat top=[self isSearchable] ? start : NSMinY(box), tall=NSMaxY(box)-top;
        LMFill(LMLogicalRect(box,NSMakeRect(NSMaxX(box)-8,top+(first+rowOffset/rowHeight)*tall/shown,4,tall*count/shown),rtl),p.muted,2);
    }
}
- (void)finish:(BOOL)apply {
    [self retain];
    [self sync];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    NSWindow *win=[self window];
    LMChoice *owner=[button retain];
    if (cursorPushed) {
        cursorPushed=NO;
        [NSCursor pop];
    }
    [win makeFirstResponder:[owner choiceFocus]];
    if ([win respondsToSelector:@selector(lumenForgetScroll:)]) [win lumenForgetScroll:self];
    [self removeFromSuperview];
    if (win && [win contentView]) {
        [win invalidateCursorRectsForView:[win contentView]];
    }
    if (apply && [self canChoose:highlight]) {
        [owner selectItemAtIndex:highlight];
        [owner setNeedsDisplay:YES];
        [owner displayIfNeeded];
        [win flushWindow];
        [owner sendAction:[owner action] to:[owner target]];
    } else if (win) {
        [win flushWindow];
    }
    [owner release];
    [self autorelease];
}

// ---- Pointer ----

// The item under the pointer, or -1.
- (NSInteger)itemForEvent:(NSEvent *)event {
    NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
    CGFloat y=p.y-[self rowsTop];
    if (!NSPointInRect(p,box) || y<0 || y>=count*rowHeight) return -1;
    return [self itemAtRow:first+(NSInteger)((y+rowOffset)/rowHeight)];
}
- (BOOL)isOutside:(NSEvent *)event {
    return !NSPointInRect([self convertPoint:[event locationInWindow] fromView:nil],box);
}
- (void)mouseDown:(NSEvent *)event {
    if ([self isOutside:event]) { [self finish:NO]; return; }
    NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
    if ([self isSearchable] && p.y<[self rowsTop]) {
        wantsKeyboard=fieldPressed=YES;
        // The whole end of the field clears it.
        NSRect clear=[self clearRect];
        if (!NSIsEmptyRect(clear) && fabs(p.x-NSMidX(clear))<=NSHeight(field)/2) [self setQuery:@""];
        return;
    }
    NSInteger clicked=[self itemForEvent:event];
    if (![self canChoose:clicked]) return;
    highlight=clicked;
    [self finish:YES];
}
- (void)rightMouseDown:(NSEvent *)event { if ([self isOutside:event]) [self finish:NO]; }
- (void)otherMouseDown:(NSEvent *)event { if ([self isOutside:event]) [self finish:NO]; }
- (void)updateHoverForEvent:(NSEvent *)event {
    [[NSCursor arrowCursor] set];
    if (!event || !button) return;
    NSInteger hovered=[self itemForEvent:event];
    if (hovered!=highlight && [self canChoose:hovered]) {
        highlight=hovered;
        [self changed];
    }
}
- (void)mouseMoved:(NSEvent *)event { [self updateHoverForEvent:event]; }
- (void)mouseDragged:(NSEvent *)event { [self updateHoverForEvent:event]; }
- (void)scrollWheel:(NSEvent *)event {
    if (![self lumenTouchScrollAxes]) return;
    BOOL precise=LMScrollIsPrecise(event);
    if (precise && ![self lumenCanScrollMomentumAtPoint:[event locationInWindow]]) return;
    LMTrackFingerScroll(self,event);
    CGFloat delta=precise ? [event lumenSurfaceDeltaY] :
        rowHeight*(([event deltaY]>0)-([event deltaY]<0));
    if (!delta) return;
    CGFloat offset=MAX(0,MIN(((NSInteger)[rows count]-count)*rowHeight,
                             first*rowHeight+rowOffset-delta));
    first=floor(offset/rowHeight);
    rowOffset=offset-first*rowHeight;
    NSInteger row=MAX(first,MIN(first+count-1,[self rowOfItem:highlight]));
    if (![self canChoose:[self itemAtRow:row]]) {
        NSInteger next=[self step:-1 from:row];
        if (next<first || ![self canChoose:[self itemAtRow:next]]) next=[self step:1 from:first-1];
        row=next>=first && next<first+count && [self canChoose:[self itemAtRow:next]] ? next : -1;
    }
    if (row>=0) highlight=[self itemAtRow:row];
    [self changed];
}

// ---- Keys ----

// Every key without a modifier is the open list's, whatever the window does with it at other times. The theme hands
// them over before the window sees them.
- (BOOL)lumenTakesKey:(NSEvent *)event {
    NSString *s=[event charactersIgnoringModifiers];
    unichar c=[s length] ? [s characterAtIndex:0] : 0;
    if (!c || ([event modifierFlags]&(NSCommandKeyMask|NSControlKeyMask|NSAlternateKeyMask))) return NO;
    return c<0xf700 || c>0xf8ff || c==NSUpArrowFunctionKey || c==NSDownArrowFunctionKey || c==NSLeftArrowFunctionKey ||
        c==NSRightArrowFunctionKey || c==NSHomeFunctionKey || c==NSEndFunctionKey || c==NSPageUpFunctionKey ||
        c==NSPageDownFunctionKey || c==NSDeleteFunctionKey;
}
- (void)keyDown:(NSEvent *)event {
    NSString *s=[event charactersIgnoringModifiers];
    if (![s length]) return;
    [self sync];
    NSInteger row=[self rowOfItem:highlight], n=[rows count];
    switch ([s characterAtIndex:0]) {
        case 27:
            if ([query length]) [self setQuery:@""];
            else [self finish:NO];
            return;
        case '\r': case '\n': case '\003':
            if ([self canChoose:highlight]) [self finish:YES];
            return;
        case NSUpArrowFunctionKey: row=[self step:-1 from:row<0 ? n : row]; break;
        case NSDownArrowFunctionKey: row=[self step:1 from:row]; break;
        case NSHomeFunctionKey: row=[self step:1 from:-1]; break;
        case NSEndFunctionKey: row=[self step:-1 from:n]; break;
        case NSPageUpFunctionKey: row=[self step:1 from:MAX(0,row-count+1)-1]; break;
        case NSPageDownFunctionKey: row=[self step:-1 from:MIN(n-1,row+count-1)+1]; break;
        default: {
            if ([self isSearchable]) {
                NSString *text=LMFindText(event);
                if (text) { wantsKeyboard=YES; [self setQuery:[[self query] stringByAppendingString:text]]; }
                else if (LMFindIsBackspace(event)) [self setQuery:LMFindWithoutLast(query)];
                return;
            }
            BOOL used;
            NSInteger to=LMTypeToFindKey(&find,event,highlight,[items count],lmChoiceTitle,items,&used);
            if (!used) return;
            highlight=to;
            [self scrollTo:[self rowOfItem:highlight]];
            [self changed];
            return;
        }
    }
    LMTypeToFindReset(&find);
    if ([self canChoose:[self itemAtRow:row]]) highlight=[self itemAtRow:row];
    [self scrollTo:[self rowOfItem:highlight]];
    [self changed];
}
// Input methods and the on-screen keyboard write in the search. See wayland/TextInput.inc.
- (int)lumenTextInputPurpose { return [self isSearchable] && wantsKeyboard ? 0 : -1; }
- (void)lumenInsertCommittedText:(NSString *)text {
    if ([text length]) [self setQuery:[[self query] stringByAppendingString:text]];
}

// The bridge reports an open menu. The selected item carries the check mark.
- (NSString *)accessibilityLabel {
    NSString *name=[button toolTip] ?: [button title];
    if (![self isSearchable]) return name;
    return [query length] ? [NSString stringWithFormat:@"%@, search: %@, %@",name,query,[self result]] :
        [NSString stringWithFormat:@"%@, type to search",name];
}
- (NSView *)lumenAccessibilityMenuOwner { return button; }
// Only what the search shows.
- (NSArray *)lumenAccessibilityItemIDs { [self sync]; return rowIDs; }
- (NSMenuItem *)lumenAccessibilityMenuItemAtIndex:(NSUInteger)i {
    NSInteger index=[self itemAtRow:i];
    return index<0 ? nil : [items objectAtIndex:index];
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    NSString *title=[[self lumenAccessibilityMenuItemAtIndex:i] title], *note=title ? [button noteAtIndex:[self itemAtRow:i]] : nil;
    return note ? [NSString stringWithFormat:@"%@, %@",title,note] : title;
}
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)i {
    NSInteger row=(NSInteger)i-first;
    if (row<0 || row>count || i>=[rows count]) return NSZeroRect;
    return NSIntersectionRect([self rowsRect],
        NSMakeRect(NSMinX(box)+4,[self rowsTop]+row*rowHeight-rowOffset,NSWidth(box)-8,rowHeight));
}
- (NSUInteger)lumenAccessibilityFocusIndex {
    NSInteger row=[self canChoose:highlight] ? [self rowOfItem:highlight] : -1;
    return row<0 ? NSNotFound : (NSUInteger)row;
}
- (NSIndexSet *)lumenAccessibilitySelection {
    NSUInteger i=[self lumenAccessibilityFocusIndex];
    return i==NSNotFound ? [NSIndexSet indexSet] : [NSIndexSet indexSetWithIndex:i];
}
- (BOOL)lumenAccessibilityAllowsMultipleSelection { return NO; }
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes {
    return [indexes count]==1 && [self lumenAccessibilityFocusAtIndex:[indexes firstIndex]];
}
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)i {
    if (![self superview] || ![self canChoose:[self itemAtRow:i]]) return NO;
    highlight=[self itemAtRow:i];
    [self scrollTo:i];
    [self changed];
    return YES;
}
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)i {
    if (![self lumenAccessibilityFocusAtIndex:i]) return NO;
    [self finish:YES];
    return YES;
}
@end
