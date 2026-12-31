// SPDX-License-Identifier: LGPL-2.1-or-later
// Loaded once by the theme. A tap is resolved only after the backend has
// ruled out a swipe, a pinch and a scroll. A handle takes the whole contact.
#import "LumenTouchText.h"

@interface NSObject (LMTouchPurpose)
- (int)lumenTextInputPurpose;
- (int)lumenTextInputHints;
@end

typedef enum { LMContact, LMInsertion, LMExtent, LMCommand, LMRest } LMTouchPart;

@interface LMTouchAction : NSButton
@end
@implementation LMTouchAction
- (BOOL)acceptsFirstResponder { return NO; }
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    if ([[self cell] isHighlighted])
        pillOpt(NSInsetRect([self bounds],LMSpace1,LMSpace1), LMRadiusButton, p.accentSoft, 0);
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:[self font], NSFontAttributeName,
        rgb(p.ink), NSForegroundColorAttributeName, nil];
    NSSize size = [[self title] sizeWithAttributes:attrs];
    [[self title] drawAtPoint:NSMakePoint(round((NSWidth([self bounds])-size.width)/2),
        round((NSHeight([self bounds])-size.height)/2)) withAttributes:attrs];
}
@end

@interface LMTouchSelection : NSView {
@public
    NSView *source;
    NSTextView *editor;
    NSPoint down, last, offset;
    NSRect start, finish, bar, lens;
    NSRange shown, initial;
    NSUInteger anchor, moving;
    NSInteger taps;
    LMTouchPart part;
    BOOL ownsSource, extended, dragging, internal, sensitive;
    LMTouchAction *button;
    NSTimer *scrollTimer;
}
- (void)dismiss;
- (void)moveTo:(NSPoint)p;
- (void)present:(BOOL)commands;
@end

static LMTouchSelection *LMTouchControls(NSWindow *window) {
    for (NSView *view in [[[window contentView] subviews] reverseObjectEnumerator])
        if ([view isKindOfClass:[LMTouchSelection class]]) return (id)view;
    return nil;
}

static NSRect LMHandleDot(NSRect caret, CGFloat height) {
    if (NSHeight(caret) <= 0) return NSZeroRect;
    CGFloat d = LMSizeSelectionHandle;
    CGFloat y = NSMaxY(caret)+d > height ? NSMinY(caret)-d : NSMaxY(caret);
    return NSMakeRect(round(NSMidX(caret)-d/2),y,d,d);
}

@implementation LMTouchSelection
- (BOOL)isFlipped { return YES; }
// Pointer, pen and keyboard interaction immediately return to the document.
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (ownsSource) [source release];
    [super dealloc];
}
- (void)stopScrolling {
    [scrollTimer invalidate];
    scrollTimer = nil;
}
- (void)viewWillMoveToWindow:(NSWindow *)window {
    if (!window) [self stopScrolling];
    [super viewWillMoveToWindow:window];
}
- (void)dismiss {
    [self stopScrolling];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self removeFromSuperview];
}
- (void)changed:(NSNotification *)note {
    if (internal) return;
    // GNUstep also announces a selection that is set again unchanged.
    // Keep the finger's anchor and controls through that notification.
    if ([[note name] isEqual:NSTextViewDidChangeSelectionNotification] &&
        NSEqualRanges([editor selectedRange], shown)) return;
    [self dismiss];
}
- (void)bind:(NSView *)view {
    if (ownsSource) [source release];
    source = view;
    ownsSource = source != [self superview];
    if (ownsSource) [source retain];
    editor = [source isKindOfClass:[NSTextView class]] ? (id)source : nil;
}
- (BOOL)valid {
    return [self window] && [source window] == [self window] && ![source isHiddenOrHasHiddenAncestor] &&
        ![[self window] attachedSheet] && (editor || [source isKindOfClass:[NSTextField class]] ||
        [source lumenTouchTextEnabled]);
}
- (NSRange)range {
    return editor ? [editor selectedRange] : [source lumenTouchTextRange];
}
- (NSRect)caret:(NSUInteger)i {
    if (i == NSNotFound) return NSZeroRect;
    NSRect r;
    if (editor) {
        if (i > [[editor string] length]) return NSZeroRect;
        r = [[editor layoutManager] insertionPointRectForCharacterIndex:i inTextContainer:[editor textContainer]];
        NSPoint o = [editor textContainerOrigin];
        r = NSOffsetRect(r,o.x,o.y);
    } else r = [source lumenTouchTextCaret:i];
    r.size.width = MAX(r.size.width,LMStrokeFocus);
    if (!NSIntersectsRect(NSInsetRect([source visibleRect],-LMStrokeFocus,0),r)) return NSZeroRect;
    return [self convertRect:r fromView:source];
}
- (void)select:(NSRange)range {
    internal = YES;
    if (editor) {
        [editor setSelectionGranularity:NSSelectByCharacter];
        [editor setSelectedRange:range affinity:moving < anchor ? NSSelectionAffinityUpstream :
            NSSelectionAffinityDownstream stillSelecting:NO];
    } else [source lumenTouchTextSelect:range];
    internal = NO;
}
- (BOOL)activate:(BOOL)hold {
    if (![self valid]) return NO;
    NSWindow *w = [self window];
    BOOL entering = [source isKindOfClass:[NSTextField class]] && ![(NSTextField *)source currentEditor];
    if ([source isKindOfClass:[NSTextField class]]) {
        if (entering && ![w makeFirstResponder:source]) return NO;
        NSView *fieldEditor = (id)[(NSTextField *)source currentEditor];
        if (![fieldEditor isKindOfClass:[NSTextView class]]) return NO;
        [self bind:fieldEditor];
    }
    NSPoint p = [source convertPoint:down fromView:nil];
    NSInteger count = hold ? 2 : taps;
    if (editor) {
        if ([w firstResponder] != editor && ![w makeFirstResponder:editor]) return NO;
        id field = [editor isFieldEditor] ? [editor delegate] : editor;
        int purpose = [field respondsToSelector:@selector(lumenTextInputPurpose)] ? [field lumenTextInputPurpose] : LMInputNormal;
        int hints = [field respondsToSelector:@selector(lumenTextInputHints)] ? [field lumenTextInputHints] : LMInputNoHints;
        sensitive = protectedEditor(editor) || purpose == LMInputPassword || purpose == LMInputPIN ||
            (hints & (LMInputSensitive | LMInputHidden));
        if ([editor isFieldEditor] && !sensitive && [editor isEditable]) [editor setAllowsUndo:YES];
        NSUInteger i = textIndexAt(editor,p,NSMakeRange(0,0));
        initial = [editor selectedRange];
        BOOL existing = !entering && NSLocationInRange(i,initial);
        NSRange r = NSMakeRange(i,0);
        if (existing && (count==1 || hold)) r = initial;
        else if (count > 1 && !sensitive && [[editor string] length]) {
            NSUInteger pos = MIN(i,[[editor string] length]-1);
            r = [editor selectionRangeForProposedRange:NSMakeRange(pos,0)
                granularity:count==2 ? NSSelectByWord : NSSelectByParagraph];
            if (r.length) r = NSUnionRange(textCluster([editor string],r.location),
                textCluster([editor string],NSMaxRange(r)-1));
        }
        moving = NSMaxRange(r);
        anchor = r.location;
        [self select:r];
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        for (NSString *name in [NSArray arrayWithObjects:NSTextDidChangeNotification,
             NSTextDidEndEditingNotification,NSTextViewDidChangeSelectionNotification,nil])
            [nc addObserver:self selector:@selector(changed:) name:name object:editor];
    } else {
        initial = [self range];
        [source lumenTouchTextTap:p count:count];
        if (![self valid]) return NO;
    }
    shown = [self range];
    anchor = shown.location;
    moving = NSMaxRange(shown);
    part = shown.length ? LMExtent : LMInsertion;
    return YES;
}
- (BOOL)allows:(SEL)action {
    if (sensitive && !sel_isEqual(action,@selector(paste:)) && !sel_isEqual(action,@selector(selectAll:))) return NO;
    if (sel_isEqual(action,@selector(textMenu:))) return editor && !sensitive &&
        (standardEditor(editor) || [editor respondsToSelector:@selector(lumenTextMenuForEvent:)] ||
         [editor respondsToSelector:@selector(lumenContextMenuForEvent:)]);
    if (editor) return canEditText(editor,action);
    if (sel_isEqual(action,@selector(cut:)) || ![source respondsToSelector:action]) return NO;
    if (!shown.length && (sel_isEqual(action,@selector(copy:)) ||
        sel_isEqual(action,@selector(lumenTouchHighlight:)))) return NO;
    return ![source respondsToSelector:@selector(validateMenuItem:)] ||
        [(id)source validateMenuItem:[[[NSMenuItem alloc] initWithTitle:@"" action:action keyEquivalent:@""] autorelease]];
}
- (void)performAction:(NSButton *)sender {
    if (![self valid] || !NSEqualRanges(shown,[self range])) { [self dismiss]; return; }
    SEL action = NSSelectorFromString([[sender cell] representedObject]);
    if (![self allows:action]) { [self dismiss]; return; }
    [[self retain] autorelease];
    if (sel_isEqual(action,@selector(selectAll:))) {
        internal = YES;
        [(id)source selectAll:nil];
        internal = NO;
        if ([self valid]) [self present:YES];
        return;
    }
    NSWindow *w = [self window];
    [self dismiss];
    if (sel_isEqual(action,@selector(textMenu:))) {
        NSEvent *e = [NSEvent keyEventWithType:NSKeyDown location:down modifierFlags:NSShiftKeyMask
            timestamp:0 windowNumber:[w windowNumber] context:nil characters:@"" charactersIgnoringModifiers:@""
            isARepeat:NO keyCode:0];
        textMenu(w,e);
    } else if (editor) performTextAction(editor,action);
    else [source performSelector:action withObject:nil];
}
- (NSRect)place:(NSSize)size above:(NSRect)target {
    CGFloat w = MIN(size.width,NSWidth([self bounds])-2*LMSpace1);
    CGFloat x = MAX(LMSpace1,MIN(NSMidX(target)-w/2,NSWidth([self bounds])-w-LMSpace1));
    CGFloat y = NSMinY(target)-LMSpace3-size.height;
    if (y < LMSpace1) y = NSMaxY(target)+LMSizeTouchTarget;
    y = MIN(y,NSHeight([self bounds])-size.height-LMSpace1);
    return NSMakeRect(round(x),round(MAX(LMSpace1,y)),w,size.height);
}
- (void)present:(BOOL)commands {
    for (NSView *v in [[[self subviews] copy] autorelease]) [v removeFromSuperview];
    button = nil;
    bar = lens = NSZeroRect;
    shown = [self range];
    start = [self caret:shown.location];
    finish = shown.length ? [self caret:NSMaxRange(shown)] : NSZeroRect;
    NSRect target = NSHeight(finish) ? finish : start;
    if (!NSHeight(target)) target = NSMakeRect(last.x,last.y,1,1);
    if (dragging && !sensitive) {
        NSRect focus = moving == shown.location ? start : finish;
        if (NSHeight(focus)) lens = [self place:NSMakeSize(LMSizeSelectionLens,MAX(LMSizeTouchTarget,
            LMSizeSelectionZoom*NSHeight(focus)+LMSpace2)) above:focus];
    } else if (commands) {
        SEL actions[] = {@selector(cut:), @selector(copy:), @selector(paste:), @selector(lumenTouchHighlight:),
                         @selector(selectAll:), @selector(textMenu:)};
        NSString *titles[] = {@"Cut",@"Copy",@"Paste",@"Highlight",@"Select All",@"More"};
        NSFont *font = LMFont(LMTypeLabelSize,YES);
        CGFloat width = 0;
        for (int i=0; i<6; i++) {
            if (![self allows:actions[i]]) continue;
            CGFloat size = MAX(LMSizeTouchTarget,ceil([titles[i] sizeWithAttributes:
                [NSDictionary dictionaryWithObject:font forKey:NSFontAttributeName]].width)+2*LMSpace3);
            LMTouchAction *b = [[[LMTouchAction alloc] initWithFrame:NSMakeRect(width,0,size,LMSizeTouchTarget)] autorelease];
            [b setTitle:titles[i]]; [b setFont:font]; [b setBordered:NO];
            [b setTarget:self]; [b setAction:@selector(performAction:)];
            [[b cell] setRepresentedObject:NSStringFromSelector(actions[i])];
            [self addSubview:b];
            width += size;
        }
        CGFloat maxWidth = NSWidth([self bounds])-2*LMSpace1;
        NSInteger lines = 1;
        CGFloat x = 0, widest = 0;
        for (NSView *b in [self subviews]) {
            if (x && x+NSWidth([b frame]) > maxWidth) { lines++; x = 0; }
            [b setFrameOrigin:NSMakePoint(x,(lines-1)*LMSizeTouchTarget)];
            x += NSWidth([b frame]);
            widest = MAX(x,widest);
        }
        if (width) bar = [self place:NSMakeSize(widest,lines*LMSizeTouchTarget) above:target];
        for (NSView *b in [self subviews]) [b setFrame:NSOffsetRect([b frame],NSMinX(bar),NSMinY(bar))];
    }
    [self setNeedsDisplay:YES];
}
- (BOOL)take:(NSPoint)p count:(NSInteger)count {
    if (part == LMRest || part == LMContact || ![self valid] || !NSEqualRanges([self range],shown)) return NO;
    initial = shown;
    last = [self convertPoint:p fromView:nil];
    down = p;
    for (LMTouchAction *b in [self subviews]) {
        if (!NSPointInRect(last,[b frame])) continue;
        button = b;
        [button highlight:YES];
        part = LMCommand;
        return YES;
    }
    NSRect left = LMHandleDot(start,NSHeight([self bounds]));
    NSRect right = LMHandleDot(finish,NSHeight([self bounds]));
    // Slop must not swallow a second tap on the word under a new caret.
    if (count > 1 && !NSPointInRect(last,left) && !NSPointInRect(last,right)) return NO;
    CGFloat pad = (LMSizeSelectionHandle-LMSizeTouchTarget)/2;
    BOOL a = !NSIsEmptyRect(left) && NSPointInRect(last,NSInsetRect(left,pad,pad));
    BOOL b = !NSIsEmptyRect(right) && NSPointInRect(last,NSInsetRect(right,pad,pad));
    if (!a && !b) return NO;
    if (a && b) a = hypot(last.x-NSMidX(left),last.y-NSMidY(left)) <
        hypot(last.x-NSMidX(right),last.y-NSMidY(right));
    NSRect r = a ? start : finish;
    offset = NSMakePoint(NSMidX(r)-last.x,NSMidY(r)-last.y);
    anchor = a ? NSMaxRange(shown) : shown.location;
    moving = a ? shown.location : NSMaxRange(shown);
    part = shown.length ? LMExtent : LMInsertion;
    extended = YES;
    dragging = YES;
    [self present:NO];
    return YES;
}
- (void)scrollTick:(NSTimer *)timer {
    if (![self valid] || !dragging) { [self dismiss]; return; }
    [self moveTo:last];
}
- (void)moveTo:(NSPoint)p {
    if (part == LMCommand) { [button highlight:NSPointInRect(p,[button frame])]; return; }
    if (!dragging || ![self valid]) return;
    last = p;
    NSPoint pt = NSMakePoint(p.x+offset.x,p.y+offset.y);
    NSRect viewport = [self convertRect:[source visibleRect] fromView:source];
    CGFloat edge = MIN(LMDragEdgeWidth, NSHeight(viewport)/5);
    NSInteger dir = pt.y < NSMinY(viewport)+edge ? -1 : pt.y > NSMaxY(viewport)-edge ? 1 : 0;
    if (dir && !(editor && [editor isFieldEditor])) {
        if (editor) {
            NSRect r = [editor visibleRect];
            r.origin.y += dir*LMDragEdgeSpeedMax/30.0;
            [editor scrollPoint:r.origin];
        } else [source lumenTouchTextScroll:dir];
        if (!scrollTimer) scrollTimer = [NSTimer scheduledTimerWithTimeInterval:1.0/30
            target:self selector:@selector(scrollTick:) userInfo:nil repeats:YES];
    } else [self stopScrolling];
    if (editor && !NSIsEmptyRect(viewport)) {
        // The finger drives edge scrolling even outside the window. Hit-test
        // the visible text there so the moving caret and lens stay in view.
        pt.y = MAX(NSMinY(viewport),MIN(pt.y,NSMaxY(viewport)-1));
    }
    NSPoint local = [source convertPoint:pt fromView:self];
    NSUInteger i = editor ? textIndexAt(editor,local,NSMakeRange(0,0)) : [source lumenTouchTextIndex:local];
    if (i == NSNotFound) return;
    if (!extended && shown.length) {
        if (i >= shown.location && i <= NSMaxRange(shown)) return;
        anchor = i < shown.location ? NSMaxRange(shown) : shown.location;
        extended = YES;
    }
    if (part == LMInsertion) anchor = i;
    moving = i;
    NSRange range = NSMakeRange(MIN(anchor,i),MAX(anchor,i)-MIN(anchor,i));
    if (!NSEqualRanges(range,shown)) [self select:range];
    if (editor && [editor isFieldEditor]) [editor scrollRangeToVisible:NSMakeRange(i,0)];
    [self present:NO];
}
- (void)drawHandle:(NSRect)r {
    if (!NSHeight(r)) return;
    CGFloat d = LMSizeSelectionHandle;
    NSRect dot = LMHandleDot(r,NSHeight([self bounds]));
    LMPalette p = LMPaletteCurrent();
    [rgb(p.accentFill) setFill];
    NSRectFill(NSMakeRect(round(NSMidX(r))-LMStrokeRule,NSMinY(r),LMStrokeFocus,NSHeight(r)));
    pillOpt(dot,d/2,p.accentFill,p.canvas);
}
- (void)drawLens {
    if (![self valid] || sensitive || moving == NSNotFound || !NSEqualRanges(shown,[self range])) return;
    NSUInteger cursor = 0;
    NSString *sample;
    NSFont *font = nil;
    if (editor) {
        NSString *s = [editor string];
        if (moving > [s length]) return;
        NSUInteger first = moving, end = moving;
        for (int n=0; n<10 && first && [s characterAtIndex:first-1]!='\n'; n++)
            first = textCluster(s,first-1).location;
        for (int n=0; n<10 && end<[s length] && [s characterAtIndex:end]!='\n'; n++)
            end = NSMaxRange(textCluster(s,end));
        sample = [s substringWithRange:NSMakeRange(first,end-first)];
        cursor = moving-first;
        font = [editor font];
    } else sample = [source lumenTouchTextSample:moving caret:&cursor];
    if (!sample || cursor > [sample length]) return;
    CGFloat size = (font ? [font pointSize] : LMTypeLabelSize)*LMSizeSelectionZoom;
    NSFont *large = font ? [NSFont fontWithName:[font fontName] size:size] : [NSFont userFixedPitchFontOfSize:size];
    LMPalette p = LMPaletteCurrent();
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:large ?: LMFont(size,NO),NSFontAttributeName,
        rgb(p.ink),NSForegroundColorAttributeName,nil];
    CGFloat x = round(NSMidX(lens)), y = round(NSMidY(lens)-[sample sizeWithAttributes:attrs].height/2);
    CGFloat before = [[sample substringToIndex:cursor] sizeWithAttributes:attrs].width;
    pillOpt(lens,LMRadiusOverlay,p.canvas,p.accentBorder);
    [NSGraphicsContext saveGraphicsState];
    NSRect inside = NSInsetRect(lens,LMSpace2,LMSpace1);
    NSRectClip(inside);
    if (shown.length) {
        NSRect selected = inside;
        BOOL atStart = moving == shown.location;
        CGFloat width = NSWidth(inside)/2;
        if (editor) {
            NSUInteger length = MIN(shown.length, atStart ? [sample length]-cursor : cursor);
            NSRange visible = NSMakeRange(atStart ? cursor : cursor-length,length);
            width = MIN(width,[[sample substringWithRange:visible] sizeWithAttributes:attrs].width);
        }
        selected.size.width = width;
        selected.origin.x = atStart ? x : x-width;
        [rgb(p.accentSoft) setFill];
        NSRectFill(selected);
    }
    [sample drawAtPoint:NSMakePoint(x-before,y) withAttributes:attrs];
    [rgb(p.accentFill) setFill];
    NSRectFill(NSMakeRect(x,NSMinY(inside),LMStrokeFocus,NSHeight(inside)));
    [NSGraphicsContext restoreGraphicsState];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    if (part == LMRest) {
        [rgb(p.accentFill) setStroke];
        NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(last.x-LMSizeTouchTarget/2,
            last.y-LMSizeTouchTarget/2,LMSizeTouchTarget,LMSizeTouchTarget)];
        [ring setLineWidth:LMStrokeFocus]; [ring stroke];
        return;
    }
    [self drawHandle:start]; [self drawHandle:finish];
    if (!NSIsEmptyRect(bar)) pillOpt(bar,LMRadiusOverlay,p.controlBg,p.accentBorder);
    if (!NSIsEmptyRect(lens)) [self drawLens];
}
@end

static LMTouchSelection *LMTouchCreate(NSWindow *w, NSPoint point) {
    NSView *root = [w contentView];
    LMTouchSelection *s = [[[LMTouchSelection alloc] initWithFrame:[root bounds]] autorelease];
    [s setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    [root addSubview:s];
    s->down = point;
    s->last = [s convertPoint:point fromView:nil];
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    for (NSString *name in [NSArray arrayWithObjects:NSWindowDidResignKeyNotification,NSWindowWillCloseNotification,nil])
        [nc addObserver:s selector:@selector(changed:) name:name object:w];
    return s;
}

@implementation NSWindow (LMTouchTextInput)
- (void)lumenTouchHeldAt:(NSPoint)point active:(BOOL)active {
    LMTouchSelection *old = LMTouchControls(self);
    if (old && old->part == LMRest) [old dismiss];
    if (active && [self contentView]) LMTouchCreate(self,point)->part = LMRest;
}
- (NSInteger)lumenTouchTextBegin:(NSPoint)p count:(NSInteger)count {
    LMTouchSelection *old = LMTouchControls(self);
    if ([old take:p count:count]) return 2;
    [old dismiss];
    if ([self attachedSheet] || ([NSApp modalWindow] && [NSApp modalWindow]!=self)) return 0;
    NSView *root = [self contentView];
    NSView *hit = [root hitTest:[[root superview] convertPoint:p fromView:nil]];
    if (!hit) return 0;
    NSPoint local = [hit convertPoint:p fromView:nil];
    if ([hit respondsToSelector:@selector(lumenTouchTextAt:)] && ![hit lumenTouchTextAt:local]) return 0;
    if ([hit isKindOfClass:[NSTextField class]]) {
        if (![(NSTextField *)hit isSelectable] || ![(NSTextField *)hit isEnabled]) return 0;
    } else if ([hit isKindOfClass:[NSTextView class]]) {
        NSTextView *text = (id)hit;
        if (![text isSelectable]) return 0;
        NSUInteger i = textIndexAt(text,local,NSMakeRange(0,0));
        if (i < [[text string] length] && [[text textStorage] attribute:NSLinkAttributeName atIndex:i effectiveRange:NULL])
            return 0;
    } else if (![hit respondsToSelector:@selector(lumenTouchTextEnabled)] || ![hit lumenTouchTextEnabled]) return 0;
    LMTouchSelection *s = LMTouchCreate(self,p);
    [s bind:hit];
    s->taps = count;
    return 1;
}
- (void)lumenTouchTextHold {
    LMTouchSelection *s = [[LMTouchControls(self) retain] autorelease];
    if (![s activate:YES]) { [s dismiss]; return; }
    s->dragging = YES;
    [s present:NO];
}
- (void)lumenTouchTextMove:(NSPoint)p {
    LMTouchSelection *s = [[LMTouchControls(self) retain] autorelease];
    [s moveTo:[s convertPoint:p fromView:nil]];
}
- (void)lumenTouchTextEnd:(NSPoint)p cancel:(BOOL)cancel {
    LMTouchSelection *s = [[LMTouchControls(self) retain] autorelease];
    if (!s) return;
    [s stopScrolling];
    if (cancel || ![s valid]) {
        if (cancel && s->dragging && [s valid] && NSEqualRanges(s->shown,[s range])) [s select:s->initial];
        [s dismiss];
        return;
    }
    if (s->part == LMCommand) {
        [s->button highlight:NO];
        if (NSPointInRect([s convertPoint:p fromView:nil],[s->button frame])) [s performAction:s->button];
        return;
    }
    BOOL held = s->dragging;
    if (!held && ![s activate:NO]) { [s dismiss]; return; }
    s->dragging = NO;
    if (!held && !s->editor && !s->shown.length) { [s dismiss]; return; }
    [s present:held || s->shown.length || s->taps>1];
}
@end
