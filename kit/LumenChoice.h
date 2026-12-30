// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenKit.h"
#import "LumenIcons.h"
#import "LumenLayout.h"
#import "LumenAccessibleCollection.h"

@class LMChoice;

// Keep pop-up selection in the owning Wayland surface. A transient menu
// window cannot assume a global screen position or grab the pointer.
@interface LMChoiceMenu : NSView <LMAccessibleCollection> {
    LMChoice *button;
    NSInteger first, highlight, count;
    NSRect box;
    BOOL cursorPushed;
}
- (void)open:(LMChoice *)sender;
- (void)finish:(BOOL)apply;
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
- (NSRect)choiceRect; // the list hangs from this rectangle and takes its width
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
    // Tab moves on. Any other key opens the list.
    if (c==NSBackTabCharacter || (c==NSTabCharacter && ([event modifierFlags]&NSShiftKeyMask)))
        [[self window] selectKeyViewPrecedingView:self];
    else if (c==NSTabCharacter) [[self window] selectKeyViewFollowingView:self];
    else [self mouseDown:event];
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
- (BOOL)lumenBlocksScrollMomentum { return YES; }
static BOOL lmChoiceEnabled(NSPopUpButton *b, NSInteger idx) {
    return idx >= 0 && idx < [b numberOfItems] && [[b itemAtIndex:idx] isEnabled];
}
static NSInteger lmChoiceStep(NSPopUpButton *b, NSInteger from, NSInteger dir) {
    NSInteger n = [b numberOfItems];
    NSInteger cur = from;
    for (NSInteger step = 0; step < n; step++) {
        cur += dir;
        if (cur < 0 || cur >= n) break;
        if (lmChoiceEnabled(b, cur)) return cur;
    }
    return from;
}
- (void)open:(LMChoice *)sender {
    button=[sender retain];
    NSView *root=[[sender window] contentView];
    [self setFrame:[root bounds]];
    [self setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [root addSubview:self];
    LMWindowRefreshOccludedTracking([sender window]);
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(ownerDidResize:)
        name:NSWindowDidResizeNotification object:[sender window]];
    NSRect r=[self convertRect:[sender choiceRect] fromView:sender];
    // Keep the field visible, including in short appointment editors.
    CGFloat below=NSHeight([self bounds])-NSMaxY(r)-9, above=NSMinY(r)-9;
    BOOL up=below<MIN(11,[sender numberOfItems])*31+8 && above>below;
    NSInteger capacity=MAX(1,(NSInteger)(((up?above:below)-8)/31));
    count=MIN(MIN(11,capacity),[sender numberOfItems]);
    highlight=MAX(0,[sender indexOfSelectedItem]);
    if (!lmChoiceEnabled(sender, highlight)) {
        highlight = lmChoiceStep(sender, -1, 1);
    }
    first=MAX(0,MIN(MAX(0,highlight)-count/2,[sender numberOfItems]-count));
    CGFloat height=count*31+8;
    CGFloat width=MAX(NSWidth(r),88);
    // A narrow field does not squeeze a title that has a note after it.
    for (NSInteger i=0;i<[sender numberOfItems];i++) {
        NSString *note=[sender noteAtIndex:i];
        if (note) width=MAX(width,MIN(LMSizeMenuMax,27+ceil([LMFont(13,YES) widthOfString:[sender itemTitleAtIndex:i]])
            +ceil([LMFont(10.5,YES) widthOfString:note])+14+27));
    }
    width=MIN(width,NSWidth([self bounds])-16);
    CGFloat x=MAX(8,MIN(NSMinX(r),NSWidth([self bounds])-width-8));
    CGFloat y=up?NSMinY(r)-height-1:NSMaxY(r)+1;
    box=NSMakeRect(x,MAX(8,MIN(y,NSHeight([self bounds])-height-8)),width,height);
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
- (void)ownerDidResize:(NSNotification *)note {
    (void)note;
    [self finish:NO];
}
- (void)dealloc {
    if (cursorPushed) {
        cursorPushed=NO;
        [NSCursor pop];
    }
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [button release];
    [super dealloc];
}
- (void)changed {
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
}
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    LMAccessibilityCollectionDidChange(self);
}
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(button ?: (NSView *)self);
    [[[NSColor blackColor] colorWithAlphaComponent:p.dark ? 0.28 : 0.10] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSOffsetRect(NSInsetRect(box, -1, -1), 0, 3)
        xRadius:LMRadiusOverlay + 1 yRadius:LMRadiusOverlay + 1] fill];
    LMFill(NSInsetRect(box,-1,-1),p.border,LMRadiusOverlay);
    LMFill(box,p.controlBg,LMRadiusOverlay - 1);
    unsigned selBg = LMSelectionOnSurface(&p, p.controlBg, YES);
    for (NSInteger i=0;i<count;i++) {
        CGFloat top=NSMinY(box)+4+i*31;
        NSInteger index=first+i;
        NSMenuItem *item=[button itemAtIndex:index];
        BOOL enabled=[item isEnabled];
        if (!enabled && index>0 && [[button itemAtIndex:index-1] isEnabled]) {
            [[LMColorBorder() colorWithAlphaComponent:0.85] setFill];
            NSRectFill(NSMakeRect(box.origin.x+10,top,MAX(0.0,box.size.width-20),LMStrokeRule));
        }
        if (enabled && index==highlight)
            LMFill(NSMakeRect(box.origin.x+4,top,box.size.width-8,31),selBg,LMRadiusControl);
        if (index==[button indexOfSelectedItem]) {
            NSRect chk = LMLogicalRect(box, NSMakeRect(box.origin.x+8, top+8, 15, 15), rtl);
            LMDrawIcon(LMIconCheck, chk, LMRawColor(enabled ? p.accentText : p.disabledText), rtl);
        }
        CGFloat trailing=43.0;
        NSString *badge=[button noteAtIndex:index];
        if (badge) {
            NSDictionary *ba=[NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(10.5,YES),NSFontAttributeName,
                LMRawColor(enabled?p.mutedStrong:p.disabledText),NSForegroundColorAttributeName,nil];
            NSSize bs=[badge sizeWithAttributes:ba];
            CGFloat pw=ceil(bs.width)+14.0, ph=18.0;
            NSRect pr=LMLogicalRect(box,NSMakeRect(NSMaxX(box)-10.0-pw,round(top+15.5-ph*0.5),pw,ph),rtl);
            NSBezierPath *pill=[NSBezierPath bezierPathWithRoundedRect:pr xRadius:ph*0.5 yRadius:ph*0.5];
            [[LMRawColor(p.ink) colorWithAlphaComponent:0.045] setFill]; [pill fill];
            [[LMRawColor(p.outline) colorWithAlphaComponent:0.42] setStroke];
            [pill setLineWidth:LMStrokeRule]; [pill stroke];
            [badge drawAtPoint:NSMakePoint(round(NSMidX(pr)-bs.width*0.5),round(NSMidY(pr)-bs.height*0.5))
                withAttributes:ba];
            trailing=25.0+pw+18.0;
        }
        // From the leading edge, after the check mark. A label is drawn from the left of its rectangle, so mirrored it
        // gets one as wide as its words.
        NSFont *face=LMFont(13,enabled && index==highlight);
        NSString *words=[button itemTitleAtIndex:index];
        CGFloat room=MAX(0.0,box.size.width-trailing-2);
        if (rtl) room=MIN(room,ceil([words sizeWithAttributes:[NSDictionary dictionaryWithObject:face forKey:NSFontAttributeName]].width)+2);
        LMDrawLabel(words,LMLogicalRect(box,NSMakeRect(box.origin.x+27,top+7,room,19),rtl),face,
            LMRawColor(enabled ? p.ink : p.disabledText));
    }
    if ([button numberOfItems]>count) {
        CGFloat h=box.size.height*count/[button numberOfItems];
        LMFill(LMLogicalRect(box,NSMakeRect(NSMaxX(box)-8,box.origin.y+first*box.size.height/[button numberOfItems],4,h),rtl),p.muted,2);
    }
}
- (void)finish:(BOOL)apply {
    [self retain];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    NSWindow *win=[self window];
    LMChoice *owner=[button retain];
    if (cursorPushed) {
        cursorPushed=NO;
        [NSCursor pop];
    }
    [win makeFirstResponder:[owner choiceFocus]];
    [self removeFromSuperview];
    if (win && [win contentView]) {
        [win invalidateCursorRectsForView:[win contentView]];
    }
    if (apply && lmChoiceEnabled(owner, highlight)) {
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
- (void)mouseDown:(NSEvent *)event {
    NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
    if (!NSPointInRect(p,NSInsetRect(box,0,4))) { [self finish:NO]; return; }
    NSInteger clicked=first+(NSInteger)((p.y-box.origin.y-4)/31);
    if (clicked<0 || clicked>=[button numberOfItems]) { [self finish:NO]; return; }
    if (!lmChoiceEnabled(button, clicked)) return;
    highlight=clicked;
    [self finish:YES];
}
- (void)rightMouseDown:(NSEvent *)event {
    NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
    if (!NSPointInRect(p,NSInsetRect(box,0,4))) [self finish:NO];
}
- (void)otherMouseDown:(NSEvent *)event {
    NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
    if (!NSPointInRect(p,NSInsetRect(box,0,4))) [self finish:NO];
}
- (void)updateHoverForEvent:(NSEvent *)event {
    [[NSCursor arrowCursor] set];
    if (!event || !button) return;
    NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
    if (!NSPointInRect(p,NSInsetRect(box,0,4))) return;
    NSInteger hovered=first+(NSInteger)((p.y-box.origin.y-4)/31);
    if (hovered>=0 && hovered<[button numberOfItems] && lmChoiceEnabled(button, hovered) && hovered!=highlight) {
        highlight=hovered;
        [self changed];
    }
}
- (void)mouseMoved:(NSEvent *)event { [self updateHoverForEvent:event]; }
- (void)mouseDragged:(NSEvent *)event { [self updateHoverForEvent:event]; }
- (void)scrollWheel:(NSEvent *)event {
    first=MAX(0,MIN(first+([event deltaY]>0 ? -1 : 1),[button numberOfItems]-count));
    highlight=MAX(first,MIN(first+count-1,highlight));
    if (!lmChoiceEnabled(button, highlight)) {
        NSInteger next=lmChoiceStep(button, highlight, -1);
        if (next<first || !lmChoiceEnabled(button, next)) next=lmChoiceStep(button, first-1, 1);
        if (next>=first && next<first+count && lmChoiceEnabled(button, next)) highlight=next;
    }
    [self changed];
}
- (void)keyDown:(NSEvent *)event {
    NSString *s=[event charactersIgnoringModifiers];
    if (![s length]) return;
    switch ([s characterAtIndex:0]) {
        case 27: [self finish:NO]; return;
        case '\r': case '\n':
            if (lmChoiceEnabled(button, highlight)) [self finish:YES];
            return;
        case NSUpArrowFunctionKey: highlight=lmChoiceStep(button, highlight, -1); break;
        case NSDownArrowFunctionKey: highlight=lmChoiceStep(button, highlight, 1); break;
        case NSHomeFunctionKey: highlight=lmChoiceStep(button, -1, 1); break;
        case NSEndFunctionKey: highlight=lmChoiceStep(button, [button numberOfItems], -1); break;
        default:
            for (NSInteger i=1;i<=[button numberOfItems];i++) {
                NSInteger index=(MAX(0,highlight)+i)%[button numberOfItems];
                if (lmChoiceEnabled(button, index) &&
                    [[[button itemTitleAtIndex:index] lowercaseString] hasPrefix:[s lowercaseString]]) {
                    highlight=index; break;
                }
            }
    }
    if (highlight >= 0) {
        highlight=MAX(0,MIN(highlight,[button numberOfItems]-1));
        first=MAX(highlight-count+1,MIN(first,highlight));
    }
    [self changed];
}
// The bridge reports an open menu. The selected item carries the check mark.
- (NSString *)accessibilityLabel { return [button toolTip] ?: [button title]; }
- (NSView *)lumenAccessibilityMenuOwner { return button; }
- (NSArray *)lumenAccessibilityItemIDs { return LMAccessibilityMenuItemIDs([button itemArray]); }
- (NSMenuItem *)lumenAccessibilityMenuItemAtIndex:(NSUInteger)i { return [button itemAtIndex:i]; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    NSString *title=[button itemTitleAtIndex:i], *note=[button noteAtIndex:i];
    return note ? [NSString stringWithFormat:@"%@, %@",title,note] : title;
}
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)i {
    NSInteger row=(NSInteger)i-first;
    if (row<0 || row>=count) return NSZeroRect;
    return NSMakeRect(NSMinX(box)+4,NSMinY(box)+4+row*31,NSWidth(box)-8,31);
}
- (NSUInteger)lumenAccessibilityFocusIndex {
    return lmChoiceEnabled(button,highlight) ? (NSUInteger)highlight : NSNotFound;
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
    if (![self superview] || !lmChoiceEnabled(button,i)) return NO;
    highlight=i;
    first=MAX(highlight-count+1,MIN(first,highlight));
    [self changed];
    return YES;
}
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)i {
    if (![self lumenAccessibilityFocusAtIndex:i]) return NO;
    [self finish:YES];
    return YES;
}
@end
