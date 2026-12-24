// SPDX-License-Identifier: GPL-2.0-or-later
#import "LumenUtility.inc"
#import "LumenMenu.h"
#import "LumenBar.inc"
#import "LumenTransport.inc"
#import "LumenProgress.inc"
#import "LumenSelection.inc"
#import "LumenRowList.inc"
#import "LumenScroll.inc"
#import "LumenClipboard.h"
#import <GNUstepGUI/GSTheme.h>
#import "Media.inc"

typedef struct {
    int start, end; // frame boundaries, exclusive end
    NSRect crop;    // even source pixels from the top left
} Selection;

static BOOL same(Selection a, Selection b) {
    return a.start==b.start && a.end==b.end && NSEqualRects(a.crop,b.crop);
}
static int bound(int n, int lo, int hi) { return MAX(lo,MIN(hi,n)); }
static NSString *number(int n) { return [NSString stringWithFormat:@"%d",n]; }
static NSString *clockText(int frame, double fps) {
    long ms = lround(frame*1000./fps);
    return [NSString stringWithFormat:@"%ld:%02ld.%03ld",ms/60000,ms/1000%60,ms%1000];
}

static NSString *phraseClock(NSDictionary *phrase) {
    long s = [[phrase objectForKey:@"start_ms"] longValue]/1000;
    return s<3600 ? [NSString stringWithFormat:@"%02ld:%02ld",s/60,s%60] :
        [NSString stringWithFormat:@"%ld:%02ld:%02ld",s/3600,s/60%60,s%60];
}
static int phraseStart(NSDictionary *phrase) { return [[phrase objectForKey:@"start_frame"] intValue]; }
static int phraseEnd(NSDictionary *phrase) { return [[phrase objectForKey:@"end_frame"] intValue]; }

typedef enum {
    ClipGlyphNone = 0,
    ClipGlyphTrimIn,
    ClipGlyphTrimOut
} ClipGlyph;

// Tactile outlined/primary bar button supporting trim-bracket and history glyphs
// with squircle corner morphing and center-anchored 6% press compression.
@interface ClipButton : LMBarButton {
    ClipGlyph clipGlyph;
}
- (void)setClipGlyph:(ClipGlyph)g;
@end

static void drawClipGlyph(ClipGlyph g, NSRect slot, NSColor *color, CGFloat scale, BOOL rtl) {
    if (g == ClipGlyphNone || NSIsEmptyRect(slot)) return;
    [NSGraphicsContext saveGraphicsState];
    CGFloat cx = NSMidX(slot), cy = NSMidY(slot);
    NSAffineTransform *tx = [NSAffineTransform transform];
    [tx translateXBy:cx yBy:cy];
    [tx scaleXBy:(rtl ? -scale : scale) yBy:scale];
    [tx translateXBy:-8.0 yBy:-8.0];
    [tx concat];

    [color setStroke];
    [color setFill];
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:1.6];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];

    switch (g) {
        case ClipGlyphTrimIn:
            [p moveToPoint:NSMakePoint(7.5, 2.5)];
            [p lineToPoint:NSMakePoint(3.5, 2.5)];
            [p lineToPoint:NSMakePoint(3.5, 13.5)];
            [p lineToPoint:NSMakePoint(7.5, 13.5)];
            [p moveToPoint:NSMakePoint(6.5, 8.0)];
            [p lineToPoint:NSMakePoint(13.0, 8.0)];
            [p moveToPoint:NSMakePoint(10.0, 5.2)];
            [p lineToPoint:NSMakePoint(13.0, 8.0)];
            [p lineToPoint:NSMakePoint(10.0, 10.8)];
            [p stroke];
            break;
        case ClipGlyphTrimOut:
            [p moveToPoint:NSMakePoint(8.5, 2.5)];
            [p lineToPoint:NSMakePoint(12.5, 2.5)];
            [p lineToPoint:NSMakePoint(12.5, 13.5)];
            [p lineToPoint:NSMakePoint(8.5, 13.5)];
            [p moveToPoint:NSMakePoint(3.0, 8.0)];
            [p lineToPoint:NSMakePoint(9.5, 8.0)];
            [p moveToPoint:NSMakePoint(6.5, 5.2)];
            [p lineToPoint:NSMakePoint(9.5, 8.0)];
            [p lineToPoint:NSMakePoint(6.5, 10.8)];
            [p stroke];
            break;
        default:
            break;
    }
    [NSGraphicsContext restoreGraphicsState];
}

@implementation ClipButton
- (void)setClipGlyph:(ClipGlyph)g { clipGlyph = g; [self setNeedsDisplay:YES]; }
- (void)drawRect:(NSRect)dirtyRect {
    if (clipGlyph == ClipGlyphNone) {
        [super drawRect:dirtyRect];
        return;
    }
    NSRect box = [self bounds];
    BOOL enabled = [self isEnabled];
    LMControlUpdate(&motion, self, enabled, hover, held || [[self cell] isHighlighted], marked);
    NSRect face = NSInsetRect(box, LMStrokeFocus, LMStrokeFocus);
    CGFloat press = MAX(0.0, motion.press.value);
    CGFloat baseRadius = marked ? LMRadiusControlSelected : LMRadiusControl;
    CGFloat activeRadius = marked ? LMRadiusControl : LMRadiusControlPressed;
    CGFloat radius = LMInterpolateRadius(baseRadius, activeRadius, press);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:face xRadius:radius yRadius:radius];
    BOOL fillSelected = marked && !hideSelectedBg;
    if (primary && enabled) {
        [LMRawColor(barDestructive ? palette.criticalFill : palette.accentFill) set]; [path fill];
        [[[NSColor blackColor] colorWithAlphaComponent:motion.wash.value] set]; [path fill];
    } else {
        if (barOutlined && !fillSelected) {
            [LMRawColor(enabled ? palette.controlBg : palette.disabledButtonBg) set]; [path fill];
        } else if (fillSelected) {
            [LMRawColor(palette.accentSoft) set]; [path fill];
        }
        if (motion.wash.value > 0.0) {
            unsigned washHex = barDestructive ? palette.critical : palette.ink;
            [[LMRawColor(washHex) colorWithAlphaComponent:motion.wash.value] set]; [path fill];
        }
        if (barOutlined && !fillSelected) {
            unsigned edgeHex = !enabled ? palette.disabledButtonBorder :
                (barDestructive ? LMMixHex(palette.outline, palette.critical, 0.35) : palette.outline);
            [LMRawColor(edgeHex) setStroke]; [path setLineWidth:LMStrokeRule]; [path stroke];
        }
    }
    if ([[self window] isKeyWindow] && [[self window] firstResponder] == self) {
        if (primary) path = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(box, 1, 1)
            xRadius:LMRadiusControl yRadius:LMRadiusControl];
        [LMRawColor(primary ? palette.ink : (barDestructive ? palette.critical : palette.accentText)) set];
        [path setLineWidth:LMStrokeFocus]; [path stroke];
    }
    unsigned ink = !enabled ? palette.disabledText : primary ? palette.onAccent :
        barDestructive ? palette.critical : marked ? palette.accentText : palette.ink;
    BOOL rtl = LMViewIsRTL(self);
    CGFloat iconScale = 1.0 - (LMReducedMotion() ? 0.0 : LMSpringCompression * press);
    NSString *title = [self title] ?: @"";
    NSFont *font = marked ? LMFont([[self font] pointSize], YES) : [self font];
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName, LMRawColor(ink), NSForegroundColorAttributeName, nil];
    CGFloat glyphSide = 16.0;
    BOOL showGlyph = NSWidth(box) >= 72.0;
    CGFloat iconReserve = showGlyph ? glyphSide + 6.0 : 0.0;
    NSString *s = LMFit(title, MAX(0, NSWidth(box) - iconReserve - LMSpace2), attrs);
    NSSize size = [s sizeWithAttributes:attrs];
    CGFloat totalW = iconReserve + size.width;
    CGFloat startX = round(NSMidX(box) - totalW / 2.0);
    if (showGlyph) {
        NSRect slot = LMLogicalRect(box, NSMakeRect(startX, NSMidY(box) - glyphSide / 2.0, glyphSide, glyphSide), rtl);
        drawClipGlyph(clipGlyph, slot, LMRawColor(ink), iconScale, rtl);
        NSRect labelRect = LMLogicalRect(box, NSMakeRect(startX + iconReserve, round(NSMidY(box) - size.height / 2.0), size.width, size.height), rtl);
        [s drawAtPoint:labelRect.origin withAttributes:attrs];
    } else {
        [s drawAtPoint:NSMakePoint(startX, round(NSMidY(box) - size.height / 2.0)) withAttributes:attrs];
    }
}
@end

typedef enum { Idle, Scrub, TrimStart, TrimEnd, MoveCrop, DrawCrop, ResizeCrop } Gesture;
typedef enum { HoverNone = 0, HoverStart, HoverEnd, HoverPlayhead } TimelineHover;

@class Timeline, TranscriptList;
@interface Clip : NSView <ClipReceiver> {
    NSString *path, *token, *saved, *savedToken;
    int width, height, frames, position, displayed, requested;
    double fps;
    Selection edit, original, exported, before;
    NSMutableArray *undoStack, *redoStack;
    Gesture gesture;
    int anchorFrame, horizontal, vertical;
    NSPoint anchor;
    NSImage *image;
    Timeline *timeline;
    LMTransportButton *play;
    ClipButton *markIn, *markOut, *undo, *reset;
    LMBarButton *copy, *save;
    NSTextField *clockLabel, *summary;
    LMTransferStatus *status;
    LMProgress *progress;
    LMLoadingIndicator *busyLoader;
    ClipRequest *request;
    LMActivity *activity;
    LMSpring cropGridSpring;
    NSTimeInterval cropAnimRequested;
    BOOL cropSpringReady;
    // The transcript uses a second request, so editing continues meanwhile.
    ClipRequest *words;
    LMActivity *transcribing;
    NSArray *phrases; // nil until this recording has been transcribed
    NSString *note;   // shown in place of phrases
    TranscriptList *list;
    LMScrollView *listScroll;
    LMProgress *wordsProgress;
    LMBarButton *transcript, *phraseIn, *phraseOut, *phraseBoth, *chapters, *subtitles, *closeTranscript;
    NSRect panel;
    int followed;
    BOOL transcriptOpen, wordsCancelled, wordsReceived;
    BOOL playing, pending, cancelling, received, failed, quitting, audio, opening, copyingClip;
}
- (void)refresh;
- (void)layoutClip;
- (void)seek:(int)frame;
- (void)stopPreview;
- (void)cancel:(id)sender;
- (void)toggle:(id)sender;
- (void)mark:(id)sender;
- (void)cancelGesture;
- (void)begin:(Gesture)kind;
- (void)commit;
- (void)dragTime:(int)frame;
- (Selection)selection;
- (Gesture)activeGesture;
- (BOOL)isPlaying;
- (NSString *)timeDescription;
- (void)layoutTranscript;
- (void)wordsFinished;
- (void)requestFinished;
- (void)cancelTranscription:(id)sender;
- (BOOL)readStart:(id)start end:(id)end into:(Selection *)range;
- (void)open:(NSString *)file;
- (void)goToPhrase:(NSUInteger)i;
- (void)trimToPhrase:(id)sender;
@end

@interface TranscriptList : LMRowList {
    NSArray *phrases;
    NSMutableArray *rows;
    CGFloat laidOut;
}
- (void)setPhrases:(NSArray *)items;
- (void)fitWidth:(CGFloat)width;
- (NSUInteger)selectedPhrase;
@end
@implementation TranscriptList
- (id)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) {
        rows=[[NSMutableArray alloc] init];
        [self setTracksHoveredRow:YES];
    }
    return self;
}
- (void)dealloc { [phrases release]; [rows release]; [super dealloc]; }
- (NSString *)accessibilityLabel { return @"Transcript"; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i>=[phrases count]) return nil;
    NSDictionary *phrase=[phrases objectAtIndex:i];
    return [NSString stringWithFormat:@"%@, %@",phraseClock(phrase),[phrase objectForKey:@"text"]];
}
- (NSUInteger)selectedPhrase { return [[self lumenAccessibilitySelection] firstIndex]; }
- (NSRect)rectForRow:(NSUInteger)i {
    return i<[rows count] ? [[rows objectAtIndex:i] rectValue] : NSZeroRect;
}
- (NSDictionary *)style:(unsigned)color {
    return [NSDictionary dictionaryWithObjectsAndKeys:LMFont(LMTypeLabelSize,NO),NSFontAttributeName,
        LMRawColor(color),NSForegroundColorAttributeName,nil];
}
- (CGFloat)textInset {
    NSString *widest=[phrases count]?phraseClock([phrases lastObject]):@"";
    return LMSpace3+ceil(LMMeasureTabularString(widest,[self style:0]).width)+LMSpace3;
}
- (void)fitWidth:(CGFloat)width {
    if (width==laidOut) return;
    laidOut=width;
    [rows removeAllObjects];
    CGFloat y=LMSpace1, inset=[self textInset], text=MAX(40,width-2*LMSpace1-inset-LMSpace2);
    NSDictionary *style=[self style:0];
    for (NSDictionary *phrase in phrases) {
        CGFloat h=ceil(NSHeight([[phrase objectForKey:@"text"] boundingRectWithSize:NSMakeSize(text,2000)
            options:NSStringDrawingUsesLineFragmentOrigin attributes:style]));
        h=MAX(LMSizeRow,h+LMSpace3);
        [rows addObject:[NSValue valueWithRect:NSMakeRect(LMSpace1,y,width-2*LMSpace1,h)]];
        y+=h;
    }
    [self setFrameSize:NSMakeSize(width,y+LMSpace1)];
    [self setNeedsDisplay:YES];
}
- (void)setPhrases:(NSArray *)items {
    if (items==phrases) return;
    [phrases release]; phrases=[items retain];
    CGFloat width=laidOut ?: NSWidth([self bounds]);
    laidOut=0;
    [self fitWidth:width];
    NSMutableArray *keys=[NSMutableArray array];
    for (NSUInteger i=0; i<[phrases count]; i++) [keys addObject:number(i)];
    [self publishRows:keys selected:nil];
}
- (BOOL)selectRow:(NSUInteger)i {
    [self publishRows:[self lumenAccessibilityItemIDs] selected:i<[phrases count]?number(i):nil];
    if (i<[phrases count]) [self scrollRectToVisible:[self rectForRow:i]];
    [(Clip *)[[self window] contentView] refresh];
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i {
    if (i>=[phrases count] || ![self selectRow:i]) return NO;
    [(Clip *)[[self window] contentView] goToPhrase:i];
    return YES;
}
- (void)mouseDown:(NSEvent *)event {
    [[self window] makeFirstResponder:self];
    NSPoint at=[self convertPoint:[event locationInWindow] fromView:nil];
    for (NSUInteger i=0; i<[rows count]; i++) if (NSPointInRect(at,[self rectForRow:i])) {
        [self lumenAccessibilityActivateAtIndex:i];
        return;
    }
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    [LMRawColor(p.windowBg) set]; NSRectFill(dirty);
    CGFloat inset=[self textInset];
    NSUInteger selected=[self selectedPhrase];
    for (NSUInteger i=0; i<[rows count]; i++) {
        NSRect row=[self rectForRow:i];
        if (!NSIntersectsRect(row,dirty)) continue;
        [self drawSelectionForRow:i inRect:row];
        NSDictionary *phrase=[phrases objectAtIndex:i];
        LMDrawTabularString(phraseClock(phrase),NSMakePoint(NSMinX(row)+LMSpace3,NSMinY(row)+LMSpace2),
            [self style:i==selected?p.accentText:p.mutedStrong]);
        [[phrase objectForKey:@"text"] drawInRect:NSMakeRect(NSMinX(row)+inset,NSMinY(row)+LMSpace2,
            NSWidth(row)-inset-LMSpace2,NSHeight(row)-LMSpace2) withAttributes:[self style:p.ink]];
    }
}
@end

static NSBezierPath *handlePath(NSRect r, CGFloat outerR, CGFloat innerR, BOOL leftHandle) {
    CGFloat tl = leftHandle ? outerR : innerR;
    CGFloat bl = leftHandle ? outerR : innerR;
    CGFloat tr = leftHandle ? innerR : outerR;
    CGFloat br = leftHandle ? innerR : outerR;
    CGFloat x0 = NSMinX(r), y0 = NSMinY(r), x1 = NSMaxX(r), y1 = NSMaxY(r);
    CGFloat maxR = MIN(NSWidth(r), NSHeight(r)) * 0.5;
    tl = MIN(maxR, MAX(0, tl)); tr = MIN(maxR, MAX(0, tr));
    br = MIN(maxR, MAX(0, br)); bl = MIN(maxR, MAX(0, bl));

    NSBezierPath *p = [NSBezierPath bezierPath];
    [p moveToPoint:NSMakePoint(x0 + tl, y0)];
    [p lineToPoint:NSMakePoint(x1 - tr, y0)];
    if (tr > 0) [p appendBezierPathWithArcWithCenter:NSMakePoint(x1 - tr, y0 + tr) radius:tr startAngle:270 endAngle:360 clockwise:NO];
    [p lineToPoint:NSMakePoint(x1, y1 - br)];
    if (br > 0) [p appendBezierPathWithArcWithCenter:NSMakePoint(x1 - br, y1 - br) radius:br startAngle:0 endAngle:90 clockwise:NO];
    [p lineToPoint:NSMakePoint(x0 + bl, y1)];
    if (bl > 0) [p appendBezierPathWithArcWithCenter:NSMakePoint(x0 + bl, y1 - bl) radius:bl startAngle:90 endAngle:180 clockwise:NO];
    [p lineToPoint:NSMakePoint(x0, y0 + tl)];
    if (tl > 0) [p appendBezierPathWithArcWithCenter:NSMakePoint(x0 + tl, y0 + tl) radius:tl startAngle:180 endAngle:270 clockwise:NO];
    [p closePath];
    return p;
}

// The handles sit outside the selected span, even for a one-frame range.
// Hover and drag springs morph handle squircles and playhead caps analytically
// while keeping frame boundaries coupled 1:1 to pointer input (0 ms under Reduce Motion).
@interface Timeline : LMTransportSlider {
    CGFloat grab;
    TimelineHover hovered;
    NSTrackingRectTag tracking;
    LMSpring startHover, startDrag;
    LMSpring endHover, endDrag;
    LMSpring headHover, headDrag;
    NSTimeInterval animRequested;
    BOOL springsReady;
}
@end
@implementation Timeline
- (void)dealloc {
    if (tracking) [self removeTrackingRect:tracking];
    [super dealloc];
}
- (Clip *)editor { return (Clip *)[self target]; }
- (NSString *)accessibilityLabel { return @"Recording timeline"; }
- (NSString *)accessibilityValue { return [[self editor] timeDescription]; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder {
    [[self editor] cancelGesture];
    [self setNeedsDisplay:YES]; return YES;
}
- (CGFloat)span { return MAX(1.0, NSWidth([self bounds]) - 2 * LMSizeTarget); }
- (CGFloat)xAt:(double)frame {
    return LMSizeTarget + [self span] * frame / ([self maxValue] + 1);
}
- (void)refreshTracking {
    if (tracking) { [self removeTrackingRect:tracking]; tracking = 0; }
    if ([self window] && !NSIsEmptyRect([self bounds]))
        tracking = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
}
- (void)setFrame:(NSRect)frame {
    [super setFrame:frame];
    if (tracking) [self refreshTracking];
}
- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    if (tracking) [self refreshTracking];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    [self refreshTracking];
    hovered = HoverNone;
}
- (TimelineHover)partAtPoint:(NSPoint)pt {
    if (![self isEnabled]) return HoverNone;
    Selection s = [[self editor] selection];
    if (!s.end) return HoverNone;
    CGFloat l = [self xAt:s.start], r = [self xAt:s.end];
    if (pt.x >= l - LMSizeTarget && pt.x <= l) return HoverStart;
    if (pt.x >= r && pt.x <= r + LMSizeTarget) return HoverEnd;
    CGFloat hx = [self xAt:[self doubleValue]];
    if (fabs(pt.x - hx) <= LMSpace3) return HoverPlayhead;
    return HoverNone;
}
- (void)updateHoverForEvent:(NSEvent *)event {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    TimelineHover next = NSPointInRect(pt, [self bounds]) ? [self partAtPoint:pt] : HoverNone;
    if (next != hovered) {
        hovered = next;
        if (hovered == HoverStart || hovered == HoverEnd) [[NSCursor resizeLeftRightCursor] set];
        else [[NSCursor arrowCursor] set];
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseEntered:(NSEvent *)event { [self updateHoverForEvent:event]; }
- (void)mouseMoved:(NSEvent *)event { [self updateHoverForEvent:event]; }
- (void)mouseExited:(NSEvent *)event {
    if (hovered != HoverNone) {
        hovered = HoverNone;
        [[NSCursor arrowCursor] set];
        [self setNeedsDisplay:YES];
    }
}
- (void)drawRect:(NSRect)dirty {
    Selection s = [[self editor] selection];
    if (!s.end) return;
    NSRect b = [self bounds];
    LMPalette p = LMPaletteCurrent();
    BOOL enabled = [self isEnabled];
    Gesture g = [[self editor] activeGesture];
    BOOL instant = !springsReady || !enabled || LMReducedMotion();
    NSTimeInterval now = LMMotionNow();

    double tStartHov = (enabled && !g && hovered == HoverStart) ? 1.0 : 0.0;
    double tEndHov   = (enabled && !g && hovered == HoverEnd) ? 1.0 : 0.0;
    double tHeadHov  = (enabled && !g && hovered == HoverPlayhead) ? 1.0 : 0.0;
    double tStartDrg = (enabled && g == TrimStart) ? 1.0 : 0.0;
    double tEndDrg   = (enabled && g == TrimEnd) ? 1.0 : 0.0;
    double tHeadDrg  = (enabled && g == Scrub) ? 1.0 : 0.0;

    LMSpringTargetSpec(&startHover, tStartHov, now, LMSpringEffectsFast, instant);
    LMSpringTargetSpec(&endHover,   tEndHov,   now, LMSpringEffectsFast, instant);
    LMSpringTargetSpec(&headHover,  tHeadHov,  now, LMSpringEffectsFast, instant);
    LMSpringTargetSpec(&startDrag,  tStartDrg, now, LMSpringSpatialFast, instant);
    LMSpringTargetSpec(&endDrag,    tEndDrg,   now, LMSpringSpatialFast, instant);
    LMSpringTargetSpec(&headDrag,   tHeadDrg,  now, LMSpringSpatialFast, instant);
    springsReady = YES;

    BOOL moving = LMSpringAdvance(&startHover, now);
    moving |= LMSpringAdvance(&endHover, now);
    moving |= LMSpringAdvance(&headHover, now);
    moving |= LMSpringAdvance(&startDrag, now);
    moving |= LMSpringAdvance(&endDrag, now);
    moving |= LMSpringAdvance(&headDrag, now);

    CGFloat y = NSMidY(b), left = round([self xAt:s.start]), right = round([self xAt:s.end]);
    NSRect track = NSMakeRect(LMSizeTarget, y - LMSpace3, [self span], 2 * LMSpace3);
    NSBezierPath *trackPath = [NSBezierPath bezierPathWithRoundedRect:track xRadius:LMRadiusSelection yRadius:LMRadiusSelection];
    [LMRawColor(p.surfaceAltBg) setFill];
    [trackPath fill];
    [LMRawColor(p.border) setStroke];
    [trackPath setLineWidth:LMStrokeRule];
    [trackPath stroke];

    NSRect activeSpan = NSMakeRect(left, NSMinY(track), MAX(1.0, right - left), NSHeight(track));
    [LMRawColor(p.accentSoft) setFill];
    NSRectFill(activeSpan);

    int ticks = MAX(1, floor([self span] / LMSpace3));
    for (int i = 0; i <= ticks; i++) {
        CGFloat tx = round(LMSizeTarget + i * [self span] / ticks);
        CGFloat th = (i % 5 ? LMSpace1 : LMSpace2);
        BOOL inSpan = (tx >= left && tx <= right);
        [(inSpan ? [LMRawColor(p.accentText) colorWithAlphaComponent:0.35] : LMRawColor(p.borderStrong)) setFill];
        NSRectFill(NSMakeRect(tx, y - th / 2.0, LMStrokeRule, th));
    }

    // Top and bottom bracket rails joining [start, end).
    [LMRawColor(p.accentFill) setFill];
    NSRectFill(NSMakeRect(left, NSMinY(track), MAX(1.0, right - left), LMStrokeFocus));
    NSRectFill(NSMakeRect(left, NSMaxY(track) - LMStrokeFocus, MAX(1.0, right - left), LMStrokeFocus));

    // [start, end) trim handles with squircle morphing and 6% grip compression.
    for (int i = 0; i < 2; i++) {
        BOOL isEnd = (i == 1);
        CGFloat hov = MAX(0.0, isEnd ? endHover.value : startHover.value);
        CGFloat drg = MAX(0.0, isEnd ? endDrag.value : startDrag.value);
        CGFloat hw = round(LMSizeThumb + 2.0 * hov + 2.0 * MIN(1.2, drg));
        CGFloat hh = round(LMSizeTarget + 2.0 * hov + 4.0 * MIN(1.2, drg));
        CGFloat hx = isEnd ? right : (left - hw);
        NSRect hRect = NSMakeRect(hx, round(y - hh / 2.0), hw, hh);

        CGFloat outerR = LMInterpolateRadius(LMRadiusControl, LMRadiusControlPressed, MIN(1.0, drg));
        NSBezierPath *hp = handlePath(hRect, outerR, 2.0, !isEnd);
        unsigned fillHex = LMMixHex(p.accentFill, p.accentPressed, MIN(1.0, drg));
        [LMRawColor(enabled ? fillHex : p.disabledButtonBg) setFill];
        [hp fill];
        if (hov > 0.01 && drg < 0.5) {
            [[LMRawColor(p.onAccent) colorWithAlphaComponent:0.12 * MIN(1.0, hov)] setFill];
            [hp fill];
        }

        CGFloat gripScale = 1.0 - (LMReducedMotion() ? 0.0 : LMSpringCompression * MIN(1.0, drg));
        CGFloat gripH = round(LMSizeThumb * gripScale);
        [LMRawColor(enabled ? p.onAccent : p.disabledText) setFill];
        if (!isEnd) {
            // Inclusive start: solid grip bar.
            NSRect grip = NSMakeRect(round(NSMidX(hRect) - 1.0), round(y - gripH / 2.0), LMStrokeFocus, gripH);
            [[NSBezierPath bezierPathWithRoundedRect:grip xRadius:1.0 yRadius:1.0] fill];
        } else {
            // Exclusive end: paired boundary ticks indicating half-open [start, end).
            CGFloat gx = round(NSMidX(hRect));
            NSRectFill(NSMakeRect(gx - 2.0, round(y - gripH / 2.0), 1.5, gripH));
            NSRectFill(NSMakeRect(gx + 1.0, round(y - gripH / 2.0 + 2.0), 1.5, MAX(4.0, gripH - 4.0)));
        }
    }

    // Playhead stem + spring-responsive squircle cap.
    CGFloat px = round([self xAt:[self doubleValue]]);
    CGFloat hHov = MAX(0.0, headHover.value), hDrg = MAX(0.0, headDrag.value);
    NSRect stem = NSMakeRect(px - 1.0, round(y - LMSpace4 - 2.0 * hDrg), LMStrokeFocus, round(LMSizeTarget + 4.0 * hDrg));
    [[LMRawColor(p.windowBg) colorWithAlphaComponent:0.75] setFill];
    NSRectFill(NSInsetRect(stem, -1.0, 0.0));
    [LMRawColor(p.ink) setFill];
    NSRectFill(stem);

    CGFloat capW = round(10.0 + 2.0 * hHov + 4.0 * MIN(1.2, hDrg));
    CGFloat capH = round(10.0 + 1.0 * hHov + 2.0 * MIN(1.2, hDrg));
    CGFloat capR = LMInterpolateRadius(capH / 2.0, 4.0, MIN(1.0, hDrg));
    NSRect cap = NSMakeRect(round(px - capW / 2.0), round(y + LMSpace3 - 1.0), capW, capH);
    NSBezierPath *capPath = [NSBezierPath bezierPathWithRoundedRect:cap xRadius:capR yRadius:capR];
    [LMRawColor(hDrg > 0.2 ? p.accentFill : p.ink) setFill];
    [capPath fill];
    [LMRawColor(p.windowBg) setStroke];
    [capPath setLineWidth:1.0];
    [capPath stroke];

    if ([[self window] firstResponder] == self && [[self window] isKeyWindow]) {
        [LMRawColor(p.accentFocus) setStroke];
        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 1, 1)
            xRadius:LMRadiusControl yRadius:LMRadiusControl];
        [ring setLineWidth:LMStrokeFocus];
        [ring stroke];
    }
    if (moving) LMRequestFrame(self, &animRequested);
}
- (void)mouseDown:(NSEvent *)event {
    if (![self isEnabled] || ![[self window] makeFirstResponder:self]) return;
    Selection s = [[self editor] selection];
    CGFloat x = [self convertPoint:[event locationInWindow] fromView:nil].x;
    CGFloat l = [self xAt:s.start], r = [self xAt:s.end];
    Gesture kind = x>=l-LMSizeTarget && x<=l ? TrimStart :
                   x>=r && x<=r+LMSizeTarget ? TrimEnd : Scrub;
    grab = kind==Scrub ? 0 : x-(kind==TrimStart ? l : r);
    [[self editor] begin:kind];
    [self mouseDragged:event];
    [self setNeedsDisplay:YES];
}
- (void)mouseDragged:(NSEvent *)event {
    CGFloat x = [self convertPoint:[event locationInWindow] fromView:nil].x;
    [[self editor] dragTime:lround((x-grab-LMSizeTarget)*([self maxValue]+1)/[self span])];
}
- (void)mouseUp:(NSEvent *)event {
    [self mouseDragged:event];
    [[self editor] commit];
    [self updateHoverForEvent:event];
    [self setNeedsDisplay:YES];
}
- (void)keyDown:(NSEvent *)event {
    NSString *raw = [event charactersIgnoringModifiers];
    NSString *key = [raw lowercaseString];
    if ([key isEqual:@" "] || [key isEqual:@"i"] || [key isEqual:@"o"] || [key isEqual:@"["] ||
        [key isEqual:@"]"] || [key isEqual:@"\033"]) {
        [[self editor] keyDown:event];
        return;
    }
    unichar ch = [raw length] ? [raw characterAtIndex:0] : 0;
    if (ch == NSLeftArrowFunctionKey || ch == NSRightArrowFunctionKey ||
        ch == NSUpArrowFunctionKey || ch == NSDownArrowFunctionKey ||
        ch == NSHomeFunctionKey || ch == NSEndFunctionKey) {
        // HIG: Step one project frame while paused. Pause before stepping.
        if ([[self editor] isPlaying]) [[self editor] stopPreview];
    }
    [super keyDown:event];
}
@end

// As in Calculator, distinguish the shifted shortcut before GNUstep's
// case-insensitive menu matching can dispatch the unshifted command.
@interface ClipWindow : LMUtilityWindow
@end
@implementation ClipWindow
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    NSUInteger flags=[event modifierFlags];
    if ((flags & (NSControlKeyMask|NSCommandKeyMask)) && (flags & NSShiftKeyMask)
        && [[[event charactersIgnoringModifiers] lowercaseString] isEqual:@"z"]) {
        NSMenu *menu=[[[NSApp mainMenu] itemAtIndex:1] submenu];
        [menu performActionForItemAtIndex:[menu indexOfItemWithTitle:@"Redo"]];
        return YES;
    }
    if ([[event charactersIgnoringModifiers] isEqual:@"\033"]) {
        [[self contentView] keyDown:event];
        return YES;
    }
    return [super performKeyEquivalent:event];
}
@end

@implementation Clip
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [path release]; [token release]; [saved release]; [savedToken release];
    [undoStack release]; [redoStack release]; [image release]; [request release];
    [words release]; [phrases release]; [note release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { [self cancelGesture]; [self setNeedsDisplay:YES]; return YES; }
- (Selection)selection { return edit; }
- (Gesture)activeGesture { return gesture; }
- (BOOL)isPlaying { return playing; }
- (NSString *)timeDescription {
    return [NSString stringWithFormat:@"Frame %d at %.3g fps. Start %d, exclusive end %d, duration %@",
        position,fps,edit.start,edit.end,clockText(edit.end-edit.start,fps)];
}
- (NSString *)accessibilityLabel {
    return [NSString stringWithFormat:@"Crop from %.0f, %.0f. %.0f by %.0f pixels",
        NSMinX(edit.crop),NSMinY(edit.crop),NSWidth(edit.crop),NSHeight(edit.crop)];
}
// The area above the timeline that the transcript leaves for the frame.
- (NSRect)stage {
    CGFloat top = LMHeaderClass() ? LMSizeHeader : 0, w = NSWidth([self bounds]);
    CGFloat bottom = NSMinY([timeline frame]) - LMSpace1;
    if (transcriptOpen) {
        if (NSWidth(panel) < w) w = NSMinX(panel);
        else bottom = NSMinY(panel);
    }
    return NSMakeRect(0, top, w, MAX(0, bottom - top));
}
- (NSRect)picture {
    NSRect stage = [self stage];
    CGFloat inset = LMSpace4, top = NSMinY(stage);
    NSSize area = NSMakeSize(MAX(1, NSWidth(stage)-2*inset), MAX(1, NSHeight(stage)-2*inset));
    CGFloat scale = MIN(area.width/MAX(1,width),area.height/MAX(1,height));
    return NSMakeRect(inset+(area.width-width*scale)/2,top+inset+(area.height-height*scale)/2,
                      width*scale,height*scale);
}
- (void)drawTranscript:(LMPalette)p {
    if (NSWidth(panel) < NSWidth([self bounds]))
        NSRectFill(NSMakeRect(NSMinX(panel),NSMinY(panel),LMStrokeRule,NSHeight(panel)));
    else NSRectFill(NSMakeRect(0,NSMinY(panel),NSWidth(panel),LMStrokeRule));
    if (![closeTranscript isHidden])
        LMDrawLabel(@"Transcript",NSMakeRect(NSMinX(panel)+LMSpace4,NSMinY(panel)+LMSpace3,
            NSWidth(panel)-LMSpace4-3*LMSizeTarget-LMSpace4,LMTypeActionHeight),LMFont(LMTypeActionSize,YES),LMRawColor(p.ink));
    if ([phrases count]) return;
    [(transcribing ? @"Transcribing on this computer…" : note ?: @"") drawInRect:NSMakeRect(NSMinX(panel)+LMSpace4,
        NSMinY(panel)+LMSizeHeader+(transcribing?LMSpace4:0),NSWidth(panel)-2*LMSpace4,NSHeight(panel)-LMSizeHeader)
        withAttributes:[NSDictionary dictionaryWithObjectsAndKeys:LMFont(LMTypeLabelSize,NO),NSFontAttributeName,
            LMRawColor(p.mutedStrong),NSForegroundColorAttributeName,nil]];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRect bounds = [self bounds];
    [LMRawColor(p.windowBg) set]; NSRectFill(bounds);
    CGFloat top = LMHeaderClass() ? LMSizeHeader : 0;
    if (top > 0) {
        [LMRawColor(p.headerBg) set];
        NSRectFill(NSMakeRect(0, 0, NSWidth(bounds), top));
    }
    NSRect stage = [self stage];
    [LMRawColor(p.surfaceAltBg) set]; NSRectFill(stage);
    [LMRawColor(p.border) set];
    if (top > 0) NSRectFill(NSMakeRect(0, top - LMStrokeRule, NSWidth(bounds), LMStrokeRule));
    NSRectFill(NSMakeRect(0, NSMinY([timeline frame]) - LMSpace1, NSWidth(bounds), LMStrokeRule));
    if (transcriptOpen) [self drawTranscript:p];
    if (NSHeight(stage) < LMSizeTarget) return;

    if ([[self window] firstResponder]==self && [[self window] isKeyWindow]) {
        [LMRawColor(p.accentFocus) set];
        NSFrameRectWithWidth(NSInsetRect(stage, 1, 1), LMStrokeFocus);
    }
    if (!image) {
        NSString *message = failed ? [status stringValue] : @"Loading preview…";
        LMLabel(message,LMSpace4,NSMidY(stage)-LMTypeBodyHeight/2,NSWidth(stage)-2*LMSpace4,
            LMTypeBodySize,NO,failed ? p.critical : p.mutedStrong);
        return;
    }

    NSTimeInterval now = LMMotionNow();
    BOOL editingCrop = (gesture == DrawCrop || gesture == ResizeCrop || gesture == MoveCrop);
    LMSpringTargetSpec(&cropGridSpring, editingCrop ? 1.0 : 0.0, now, LMSpringEffectsFast,
                       !cropSpringReady || LMReducedMotion());
    cropSpringReady = YES;
    BOOL gridAnimating = LMSpringAdvance(&cropGridSpring, now);

    NSRect box = [self picture];
    [image drawInRect:box fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1
        respectFlipped:YES hints:nil];
    CGFloat scale = NSWidth(box)/MAX(1,width);
    NSRect r = NSMakeRect(NSMinX(box)+NSMinX(edit.crop)*scale,NSMinY(box)+NSMinY(edit.crop)*scale,
                          NSWidth(edit.crop)*scale,NSHeight(edit.crop)*scale);
    NSBezierPath *shade = [NSBezierPath bezierPathWithRect:box];
    [shade appendBezierPathWithRect:r]; [shade setWindingRule:NSEvenOddWindingRule];
    [[[NSColor blackColor] colorWithAlphaComponent:LMOpacityScrimDark] set]; [shade fill];
    [[NSColor blackColor] set]; NSFrameRectWithWidth(NSInsetRect(r,-1,-1),LMStrokeFocus);
    [[NSColor whiteColor] set]; NSFrameRectWithWidth(r,LMStrokeRule);
    if (cropGridSpring.value > 0.01) {
        [[[NSColor whiteColor] colorWithAlphaComponent:LMOpacityScrimDark * MIN(1.0, cropGridSpring.value)] set];
        for (int i=1; i<3; i++) {
            NSRectFillUsingOperation(NSMakeRect(NSMinX(r)+i*NSWidth(r)/3,NSMinY(r),1,NSHeight(r)),NSCompositeSourceOver);
            NSRectFillUsingOperation(NSMakeRect(NSMinX(r),NSMinY(r)+i*NSHeight(r)/3,NSWidth(r),1),NSCompositeSourceOver);
        }
    }
    for (int i=0; i<=2; i++) for (int j=0; j<=2; j++) {
        if ((i==1 && j==1) || (i==1 && NSWidth(r)<LMSizeTarget) || (j==1 && NSHeight(r)<LMSizeTarget)) continue;
        CGFloat x = NSMinX(r)+i*NSWidth(r)/2, y = NSMinY(r)+j*NSHeight(r)/2;
        NSRect knob = NSMakeRect(round(x - LMSpace1), round(y - LMSpace1), LMSpace2, LMSpace2);
        NSRect rim = NSInsetRect(knob, -2.0, -2.0);
        [LMRawColor(p.accentFill) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:rim xRadius:4.0 yRadius:4.0] fill];
        [[NSColor whiteColor] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:knob xRadius:2.5 yRadius:2.5] fill];
    }
    if (gridAnimating) LMRequestFrame(self, &cropAnimRequested);
}
- (NSPoint)sourcePoint:(NSEvent *)event {
    NSPoint at = [self convertPoint:[event locationInWindow] fromView:nil];
    NSRect box = [self picture];
    CGFloat unit = NSWidth(box)/width*2;
    return NSMakePoint(2*lround((at.x-NSMinX(box))/unit),2*lround((at.y-NSMinY(box))/unit));
}
static int edge(CGFloat p, CGFloat lo, CGFloat hi, CGFloat tolerance) {
    CGFloat a = fabs(p-lo), b = fabs(p-hi);
    return MIN(a,b)>tolerance ? 0 : a<b ? -1 : 1;
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint at = [self convertPoint:[event locationInWindow] fromView:nil];
    if (!image || activity || !NSPointInRect(at,[self stage]) || ![[self window] makeFirstResponder:self]) return;
    NSRect box = [self picture];
    if (!NSPointInRect(at,NSInsetRect(box,-LMSpace4,-LMSpace4))) return;
    anchor = [self sourcePoint:event];
    CGFloat tolerance = LMSpace4*width/NSWidth(box);
    NSRect r = edit.crop;
    horizontal = edge(anchor.x,NSMinX(r),NSMaxX(r),tolerance);
    vertical = edge(anchor.y,NSMinY(r),NSMaxY(r),tolerance);
    BOOL near = NSPointInRect(anchor,NSInsetRect(r,-tolerance,-tolerance));
    [self begin:near && (horizontal || vertical) ? ResizeCrop :
        NSPointInRect(anchor,r) && !NSEqualRects(r,original.crop) ? MoveCrop : DrawCrop];
    [self setNeedsDisplay:YES];
}
- (void)adjustCrop:(NSPoint)delta xEdge:(int)dx yEdge:(int)dy from:(NSRect)r {
    int x=NSMinX(r), y=NSMinY(r), w=NSWidth(r), h=NSHeight(r);
    if (!dx && !dy) {
        x=bound(x+delta.x,0,width-w); y=bound(y+delta.y,0,height-h);
    } else {
        if (dx<0) { int right=x+w; x=bound(x+delta.x,0,right-16); w=right-x; }
        if (dy<0) { int bottom=y+h; y=bound(y+delta.y,0,bottom-16); h=bottom-y; }
        if (dx>0) w=bound(w+delta.x,16,width-x);
        if (dy>0) h=bound(h+delta.y,16,height-y);
    }
    edit.crop=NSMakeRect(x,y,w,h);
}
- (void)mouseDragged:(NSEvent *)event {
    if (gesture<MoveCrop) return;
    NSPoint point=[self sourcePoint:event];
    NSPoint delta=NSMakePoint(point.x-anchor.x,point.y-anchor.y);
    if (gesture==DrawCrop) {
        int x=bound(anchor.x,0,width), y=bound(anchor.y,0,height);
        int x2=bound(point.x,0,width), y2=bound(point.y,0,height);
        if (abs(x-x2)<16 || abs(y-y2)<16) return;
        edit.crop=NSMakeRect(MIN(x,x2),MIN(y,y2),abs(x-x2),abs(y-y2));
    } else [self adjustCrop:delta xEdge:gesture==MoveCrop?0:horizontal
                      yEdge:gesture==MoveCrop?0:vertical from:before.crop];
    [self refresh];
}
- (void)mouseUp:(NSEvent *)event { [self mouseDragged:event]; [self commit]; }

- (void)begin:(Gesture)kind {
    if (activity || !frames || gesture) return;
    if (playing) [self stopPreview];
    before=edit; anchorFrame=position; gesture=kind;
    [timeline setNeedsDisplay:YES];
}
- (void)dragTime:(int)frame {
    if (gesture==TrimStart) edit.start=bound(frame,0,edit.end-1);
    else if (gesture==TrimEnd) edit.end=bound(frame,edit.start+1,frames);
    else if (gesture!=Scrub) return;
    [self seek:gesture==TrimStart?edit.start:gesture==TrimEnd?edit.end-1:frame];
}
- (void)cancelGesture {
    if (!gesture) return;
    gesture=Idle; edit=before;
    [self seek:anchorFrame];
}
- (void)commit {
    if (!gesture) return;
    gesture=Idle;
    if (!same(edit,before)) {
        [undoStack addObject:[NSValue value:&before withObjCType:@encode(Selection)]];
        [redoStack removeAllObjects];
        [status setMessage:@"Save a new MP4 beside the original" error:NO];
    }
    [self refresh];
}
- (void)history:(id)sender {
    if (activity || gesture) return;
    BOOL back=[sender tag]==0;
    NSMutableArray *from=back?undoStack:redoStack, *to=back?redoStack:undoStack;
    if (![from count]) return;
    if (back && sender != undo) [undo acknowledgePress];
    [to addObject:[NSValue value:&edit withObjCType:@encode(Selection)]];
    [[from lastObject] getValue:&edit]; [from removeLastObject];
    [status setMessage:saved && same(edit,exported) ? [@"Saved " stringByAppendingString:[saved lastPathComponent]] :
        @"Save a new MP4 beside the original" error:NO];
    [self seek:bound(position,edit.start,edit.end-1)];
}
- (void)reset:(id)sender {
    if (!frames || activity || gesture) return;
    if (sender != reset) [reset acknowledgePress];
    [self begin:Scrub]; edit=original; [self commit]; [self seek:0];
}
- (void)mark:(id)sender {
    if (!frames || activity || gesture) return;
    BOOL first=sender==markIn || [sender tag]==1;
    if (first ? position>=edit.end : position<edit.start) return;
    if (first && sender != markIn) [markIn acknowledgePress];
    if (!first && sender != markOut) [markOut acknowledgePress];
    [self begin:first?TrimStart:TrimEnd];
    [self dragTime:position+(first?0:1)];
    [self commit];
}
// One Undo for both boundaries.
- (void)setStart:(int)start end:(int)end show:(int)frame {
    if (!frames || activity || gesture) return;
    [self begin:Scrub];
    edit.start=bound(start,0,frames-1);
    edit.end=bound(end,edit.start+1,frames);
    [self commit];
    [self seek:frame];
}

// Transcript. Phrases stay with this recording until the window closes.
- (NSDictionary *)phrase {
    NSUInteger i=[list selectedPhrase];
    return i<[phrases count] ? [phrases objectAtIndex:i] : nil;
}
- (void)goToPhrase:(NSUInteger)i {
    if (i<[phrases count] && !gesture) [self seek:phraseStart([phrases objectAtIndex:i])];
}
- (void)followPlayhead {
    if (followed==position || ![phrases count]) return;
    followed=position;
    NSDictionary *current=[self phrase];
    if (current && position>=phraseStart(current) && position<phraseEnd(current)) return;
    // Neighbors can share a frame. Prefer the phrase that starts there.
    for (NSUInteger i=[phrases count]; i--;) {
        NSDictionary *phrase=[phrases objectAtIndex:i];
        if (position<phraseStart(phrase) || position>=phraseEnd(phrase)) continue;
        [list publishRows:[list lumenAccessibilityItemIDs] selected:number(i)];
        [list scrollRectToVisible:[list rectForRow:i]];
        return;
    }
}
// Trimming past the other boundary moves it too, so the phrase is always kept.
- (void)trimPhraseStart:(id)sender {
    NSDictionary *phrase=[self phrase];
    if (!phrase) return;
    int start=phraseStart(phrase);
    if (sender!=phraseIn) [phraseIn acknowledgePress];
    [self setStart:start end:start<edit.end?edit.end:frames show:start];
}
- (void)trimPhraseEnd:(id)sender {
    NSDictionary *phrase=[self phrase];
    if (!phrase) return;
    int end=phraseEnd(phrase);
    if (sender!=phraseOut) [phraseOut acknowledgePress];
    [self setStart:end>edit.start?edit.start:0 end:end show:end-1];
}
- (void)trimToPhrase:(id)sender {
    NSDictionary *phrase=[self phrase];
    if (!phrase) return;
    if (sender!=phraseBoth) [phraseBoth acknowledgePress];
    [self setStart:phraseStart(phrase) end:phraseEnd(phrase) show:phraseStart(phrase)];
}
- (void)showTranscript:(BOOL)open {
    if (transcriptOpen==open) return;
    id first=[[self window] firstResponder];
    BOOL inside=[first isKindOfClass:[NSView class]] && first!=self &&
        NSPointInRect([self convertPoint:NSZeroPoint fromView:first],panel);
    transcriptOpen=open;
    if (!open && inside) [[self window] makeFirstResponder:transcript];
    [self layoutClip]; [self refresh];
}
- (void)hideTranscript:(id)sender { [self showTranscript:NO]; }
- (void)setNote:(NSString *)text { [note autorelease]; note=[text copy]; }
- (void)launchWords:(NSArray *)args input:(id)input {
    wordsReceived=wordsCancelled=NO;
    words=[[ClipRequest alloc] initWithArguments:args input:input receiver:self];
    if (!words) [self wordsFinished];
}
- (BOOL)startTranscription {
    if (words || !frames || !audio || phrases) return NO;
    [self setNote:nil];
    transcribing=[LMActivity begin:@"Transcribing recording" owner:self show:@selector(show:)
        stop:@selector(cancelTranscription:)];
    [wordsProgress setCompleted:0 total:0 label:@"Transcribing recording"];
    [wordsProgress setWorking:YES]; [wordsProgress setActive:YES];
    [self launchWords:[NSArray arrayWithObjects:@"transcribe",path,token,nil] input:nil];
    [self showTranscript:YES]; [self layoutClip]; [self refresh];
    return YES;
}
- (void)transcribe:(id)sender {
    if (transcribing) [self cancelTranscription:nil];
    else if (phrases) [self showTranscript:!transcriptOpen];
    else [self startTranscription];
}
- (void)cancelTranscription:(id)sender {
    if (!transcribing || wordsCancelled) return;
    wordsCancelled=YES;
    [words cancel];
    [self refresh];
}
- (void)exportSubtitles:(id)sender {
    if (words || ![phrases count] || activity || gesture) return;
    [self stopPreview];
    NSString *stem=[[path lastPathComponent] stringByDeletingPathExtension];
    if (edit.start || edit.end<frames) stem=[stem stringByAppendingString:@" - Clip"];
    NSSavePanel *sheet=[NSSavePanel savePanel];
    [sheet setTitle:@"Export Subtitles"];
    [sheet setAllowedFileTypes:[NSArray arrayWithObjects:@"vtt",@"srt",nil]];
    if ([sheet runModalForDirectory:[path stringByDeletingLastPathComponent]
                               file:[stem stringByAppendingPathExtension:@"vtt"]]!=NSOKButton) return;
    [self launchWords:[NSArray arrayWithObjects:@"subtitles",path,token,number(edit.start),number(edit.end),
        [sheet filename],nil] input:phrases];
    [self refresh];
}
- (void)copyChapters:(id)sender {
    if (words || ![phrases count] || activity || gesture) return;
    [self launchWords:[NSArray arrayWithObjects:@"chapters",path,token,number(edit.start),number(edit.end),nil]
                input:phrases];
    [self refresh];
}
- (void)wordsEvent:(NSDictionary *)event {
    NSString *error=[event objectForKey:@"error"];
    NSArray *found=[event objectForKey:@"segments"];
    if (wordsCancelled) return;
    if (error) {
        wordsReceived=YES;
        if (transcribing) [self setNote:error];
        else [status setMessage:error error:YES];
    } else if ([event objectForKey:@"transcribed"]) {
        int done=[[event objectForKey:@"transcribed"] intValue];
        [wordsProgress setCompleted:done total:100 label:@"Transcribing recording"];
        [transcribing setProgressCompleted:done total:100];
    } else if (found) {
        wordsReceived=YES;
        phrases=[found copy];
        [self setNote:[event objectForKey:@"note"]];
        [list setPhrases:phrases];
        followed=-1;
    } else if ([event objectForKey:@"exported"]) {
        wordsReceived=YES;
        [status setMessage:[@"Saved " stringByAppendingString:[[event objectForKey:@"exported"] lastPathComponent]] error:NO];
    } else if ([event objectForKey:@"chapters"]) {
        wordsReceived=YES;
        BOOL ok=LMCopyPlainText([event objectForKey:@"chapters"],chapters,[chapters bounds]);
        [status setMessage:ok?@"Copied chapters · Ready to paste":@"Could not copy chapters. Try again." error:!ok];
    }
    [self refresh];
}
- (void)wordsFinished {
    [words release]; words=nil;
    BOOL job=transcribing!=nil;
    [transcribing finish]; transcribing=nil;
    [wordsProgress setWorking:NO]; [wordsProgress setActive:NO];
    if (wordsCancelled) {
        [status setMessage:@"Transcription cancelled" error:NO];
        [self showTranscript:NO];
    } else if (!wordsReceived) {
        NSString *text=@"Could not finish. Try again.";
        if (job) [self setNote:text];
        else [status setMessage:text error:YES];
    }
    [self layoutClip]; [self refresh];
}

- (void)keyDown:(NSEvent *)event {
    NSString *chars=[[event charactersIgnoringModifiers] lowercaseString];
    unichar c=[chars length]?[chars characterAtIndex:0]:0;
    if (c=='\t' || c==NSBackTabCharacter) {
        if (c==NSBackTabCharacter || [event modifierFlags]&NSShiftKeyMask)
            [[self window] selectPreviousKeyView:nil];
        else [[self window] selectNextKeyView:nil];
        return;
    }
    if (c==27) {
        if (activity) [self cancel:nil];
        else if (gesture) [self cancelGesture];
        else [self stopPreview];
        return;
    }
    if (!frames || activity || gesture) return;
    if (c==' ') { if (![event isARepeat]) [self toggle:nil]; return; }
    if (transcriptOpen && c=='[') { [self trimPhraseStart:nil]; return; }
    if (transcriptOpen && c==']') { [self trimPhraseEnd:nil]; return; }
    if (c=='i' || c=='o') { [self mark:c=='i'?markIn:markOut]; return; }
    if (c>=NSUpArrowFunctionKey && c<=NSRightArrowFunctionKey) {
        NSPoint d=NSMakePoint(c==NSLeftArrowFunctionKey?-2:c==NSRightArrowFunctionKey?2:0,
                              c==NSUpArrowFunctionKey?-2:c==NSDownArrowFunctionKey?2:0);
        int edge=([event modifierFlags]&NSShiftKeyMask)?1:([event modifierFlags]&NSAlternateKeyMask)?-1:0;
        [self begin:ResizeCrop];
        [self adjustCrop:d xEdge:edge yEdge:edge from:edit.crop]; [self commit];
        return;
    }
    [super keyDown:event];
}

- (void)launch:(NSArray *)args {
    received=failed=NO;
    request=[[ClipRequest alloc] initWithArguments:args input:nil receiver:self];
    if (!request) [self requestFinished];
}
- (void)showFrame {
    pending=NO;
    if (!playing && displayed==position) return;
    requested=position;
    [self launch:[NSArray arrayWithObjects:@"preview",path,token,number(position),
        number(playing ? edit.end : position+1),nil]];
}
- (void)stopPreview {
    if (activity || !frames) return;
    playing=pending=NO;
    if (request) { [request cancel]; [request release]; request=nil; }
    [self refresh];
}
- (void)seek:(int)n {
    if (!frames || activity) return;
    if (playing) [self stopPreview];
    position=bound(n,0,frames-1);
    // Coalesce rapid drag updates. Only the last requested position can paint.
    if (request) pending=(requested!=position);
    else [self showFrame];
    [self refresh];
}
- (void)step:(Timeline *)sender {
    if (!gesture) [self seek:lround([sender doubleValue])];
}
- (void)toggle:(id)sender {
    if (activity || gesture || !frames) return;
    if (sender != play) [play acknowledgePress];
    BOOL pause=playing;
    [self stopPreview];
    if (pause) return;
    if (position<edit.start || position>=edit.end-1) position=edit.start;
    playing=YES;
    [self showFrame]; [self refresh];
}
- (void)show:(id)sender { [[self window] makeKeyAndOrderFront:nil]; }
- (void)cancel:(id)sender {
    if (activity && !cancelling && !received) {
        cancelling=YES;
        [progress setWorking:NO];
        [busyLoader setWorking:NO];
        [request cancel];
        [status setMessage:@"Cancelling…" error:NO]; [self refresh];
    }
}
- (void)showForOpen {
    if (opening && !image && !failed && !activity) {
        [busyLoader setLabel:@"Opening recording"];
        [busyLoader setWorking:YES];
        [busyLoader setActive:YES];
        [self layoutClip];
    }
}
- (void)showForActivity {
    if (activity) {
        if (copyingClip) [busyLoader setActive:YES];
        else [progress setActive:YES];
        [self layoutClip];
    }
}
- (void)save:(id)sender {
    if (activity || !frames || gesture) return;
    if (sender != save) [save acknowledgePress];
    [self stopPreview];
    copyingClip=NO;
    [busyLoader setActive:NO];
    activity=[LMActivity begin:@"Saving clip" owner:self show:@selector(show:) stop:@selector(cancel:)];
    [status setMessage:@"Saving MP4…" error:NO];
    [progress setWavy:YES];
    [progress setWorking:YES];
    [progress setCompleted:0 total:edit.end-edit.start label:@"Saving clip"];
    [self performSelector:@selector(showForActivity) withObject:nil afterDelay:LMTimeActivityDelay/1000.];
    [self launch:[NSArray arrayWithObjects:@"save",path,token,number(edit.start),number(edit.end),
        number(NSMinX(edit.crop)),number(NSMinY(edit.crop)),number(NSWidth(edit.crop)),number(NSHeight(edit.crop)),nil]];
    [self refresh];
}
- (void)copyClip:(id)sender {
    if (activity || !saved || !same(exported,edit) || gesture) return;
    if (sender != copy) [copy acknowledgePress];
    [self stopPreview];
    copyingClip=YES;
    [progress setActive:NO];
    activity=[LMActivity begin:@"Copying clip" owner:self show:@selector(show:) stop:@selector(cancel:)];
    [status setMessage:@"Copying clip…" error:NO];
    [busyLoader setLabel:@"Copying clip"];
    [busyLoader setWorking:YES];
    [self performSelector:@selector(showForActivity) withObject:nil afterDelay:LMTimeActivityDelay/1000.];
    [self launch:[NSArray arrayWithObjects:@"copy",saved,savedToken,nil]];
    [self refresh];
}
- (void)request:(ClipRequest *)job event:(NSDictionary *)event {
    if (job==words) { [self wordsEvent:event]; return; }
    if (job!=request || pending) return;
    NSString *error=[event objectForKey:@"error"];
    if (error) {
        failed=YES;
        opening=NO;
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showForOpen) object:nil];
        if (!activity) { [progress setWorking:NO]; [progress setActive:NO]; [busyLoader setWorking:NO]; [busyLoader setActive:NO]; }
        [status setMessage:error error:YES];
    } else if ([event objectForKey:@"frames"]) {
        width=[[event objectForKey:@"width"] intValue]&~1;
        height=[[event objectForKey:@"height"] intValue]&~1;
        frames=[[event objectForKey:@"frames"] intValue];
        fps=[[event objectForKey:@"fps"] doubleValue];
        audio=[[event objectForKey:@"audio"] boolValue];
        original=edit=(Selection){0,frames,NSMakeRect(0,0,width,height)};
        token=[[event objectForKey:@"token"] copy];
        NSDictionary *flags=[[NSUserDefaults standardUserDefaults] volatileDomainForName:NSArgumentDomain];
        [self readStart:[flags objectForKey:@"StartSeconds"] end:[flags objectForKey:@"EndSeconds"] into:&edit];
        position=edit.start;
        [timeline setMaxValue:frames-1];
        [status setMessage:@"Drag to crop  ·  I / O set the range" error:NO];
        received=pending=YES;
        [timeline setEnabled:YES]; [[self window] makeFirstResponder:timeline];
    } else if ([event objectForKey:@"image"]) {
        NSData *data=[[[NSData alloc] initWithBase64EncodedString:[event objectForKey:@"image"] options:0] autorelease];
        NSImage *next=[[NSImage alloc] initWithData:data];
        if (!next) return;
        [image release]; image=next;
        position=displayed=[[event objectForKey:@"frame"] intValue];
        if (opening) {
            opening = NO;
            [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showForOpen) object:nil];
            if (!activity) { [progress setWorking:NO]; [progress setActive:NO]; [busyLoader setWorking:NO]; [busyLoader setActive:NO]; [self layoutClip]; }
        }
    } else if ([event objectForKey:@"completed"]) {
        if (cancelling) return;
        int total=edit.end-edit.start;
        int count=bound([[event objectForKey:@"completed"] intValue],0,total);
        [progress setCompleted:count total:total label:@"Saving clip"];
        [progress setWorking:count < total];
        NSString *label=count==total ? @"Checking MP4…" :
            [NSString stringWithFormat:@"Saving MP4 · %d%%",(int)(100.*count/total)];
        [status setMessage:label error:NO];
    } else if ([event objectForKey:@"saved"]) {
        [saved release]; [savedToken release];
        saved=[[event objectForKey:@"saved"] copy];
        savedToken=[[event objectForKey:@"token"] copy];
        exported=edit; received=YES;
        [status setMessage:[@"Saved " stringByAppendingString:[saved lastPathComponent]] error:NO];
    } else if ([event objectForKey:@"copied"]) {
        received=YES;
        [status setMessage:@"Copied clip · Ready to paste" error:NO];
    } else if ([event objectForKey:@"done"]) received=YES;
    [self refresh];
}
- (void)finished:(ClipRequest *)job {
    if (job==words) [self wordsFinished];
    else if (job==request) [self requestFinished];
    // No input event follows, so tell assistive technology about the result.
    [[self window] update];
}
- (void)requestFinished {
    [request release]; request=nil;
    if (pending) { [self showFrame]; return; }
    opening = NO;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showForOpen) object:nil];
    if (!received && cancelling) [status setMessage:@"Cancelled" error:NO];
    else if (!received && !failed) {
        failed=YES;
        [status setMessage:@"Could not finish. Try again." error:YES];
    }
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showForActivity) object:nil];
    [progress setWorking:NO];
    [progress setActive:NO];
    [busyLoader setWorking:NO];
    [busyLoader setActive:NO];
    copyingClip=NO;
    BOOL wasBusy=activity!=nil;
    [activity finish]; activity=nil;
    cancelling=playing=NO;
    [self layoutClip];
    [self refresh];
    if (quitting) [NSApp terminate:nil];
    else if (wasBusy && displayed!=position) [self showFrame];
}
- (BOOL)windowShouldClose:(id)sender {
    if (!activity) {
        // Nothing here is worth keeping without its window.
        [self cancelTranscription:nil];
        [transcribing finish]; transcribing=nil;
        return YES;
    }
    // This window is the operation's only visible Cancel and recovery surface.
    [[self window] makeFirstResponder:save];
    return NO;
}
- (void)windowDidResignKey:(NSNotification *)note { [self cancelGesture]; }
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    [words cancel];
    if (activity) { quitting=YES; [self cancel:nil]; return NSTerminateCancel; }
    [request cancel];
    return NSTerminateNow;
}

- (void)refreshTranscript:(LMPalette)p {
    [self followPlayhead];
    BOOL compact=[closeTranscript isHidden], editable=frames && !activity && !gesture;
    BOOL usable=editable && !words && [phrases count];
    BOOL full=NSWidth([transcript frame])>LMSizeTouchTarget;
    [transcript setOutlined:YES];
    [transcript setIcon:transcribing?LMIconClose:LMIconList];
    [transcript configure:!frames || audio ? transcribing?@"Cancel transcription (Ctrl+T)":
        phrases?@"Show or hide transcript (Ctrl+T)":@"Transcribe speech on this computer (Ctrl+T)":
        @"Recording has no audio track."
              label:!full?@"":transcribing?@"Cancel":phrases?@"Transcript":@"Transcribe"
           selected:phrases && transcriptOpen palette:p];
    [transcript setEnabled:transcribing ? !wordsCancelled : frames && audio && (phrases || !words)];
    struct { LMBarButton *button; NSString *name, *label, *brief; LMIcon icon; BOOL on; } items[]={
        {phraseIn,@"Set start at this phrase ([)",@"Trim Start",@"Start",0,editable && [self phrase]},
        {phraseOut,@"Set end after this phrase (])",@"Trim End",@"End",0,editable && [self phrase]},
        {phraseBoth,@"Trim to phrase",@"Trim to Phrase",@"Phrase",0,editable && [self phrase]},
        {chapters,@"Copy chapters",@"",@"",LMIconCopy,usable},
        {subtitles,@"Export subtitles (Ctrl+E)",@"",@"",LMIconDown,usable},
        {closeTranscript,@"Hide transcript",@"",@"",LMIconClose,YES}};
    for (NSUInteger i=0; i<sizeof(items)/sizeof(*items); i++) {
        if (i<3) [items[i].button setOutlined:YES];
        else [items[i].button setIcon:items[i].icon];
        [items[i].button configure:items[i].name label:compact?items[i].brief:items[i].label selected:NO palette:p];
        [items[i].button setEnabled:items[i].on];
    }
}
- (void)refresh {
    LMPalette p=LMPaletteCurrent();
    [self refreshTranscript:p];
    BOOL enabled=frames && !activity;
    [timeline setEnabled:enabled]; [timeline setDoubleValue:position]; [timeline setNeedsDisplay:YES];
    [play setSymbol:playing?LMTransportPause:LMTransportPlay
              name:playing?@"Pause":@"Play selection without sound (Space)"];
    [play setEnabled:enabled];
    [clockLabel setTextColor:LMRawColor(p.ink)];
    [summary setTextColor:LMRawColor(p.mutedStrong)];
    [clockLabel setStringValue:frames?clockText(position,fps):@"—"];
    [summary setStringValue:frames?[NSString stringWithFormat:@"%@  ·  %.0f × %.0f",
        clockText(edit.end-edit.start,fps),NSWidth(edit.crop),NSHeight(edit.crop)]:@""];
    [summary setToolTip:audio?@"Selection duration and output size. Audio included in copy.":@"Selection duration and output size. No audio."];

    [markIn setClipGlyph:ClipGlyphTrimIn];
    [markIn setOutlined:YES];
    [markIn configure:@"Set start at this frame (I)" label:frames?
        [@"Start  " stringByAppendingString:clockText(edit.start,fps)]:@"Start" selected:NO palette:p];
    [markOut setClipGlyph:ClipGlyphTrimOut];
    [markOut setOutlined:YES];
    [markOut configure:@"Include this frame (O). End time is exclusive." label:frames?
        [@"End (excl.) " stringByAppendingString:clockText(edit.end,fps)]:@"End" selected:NO palette:p];
    [markIn setEnabled:enabled && position<edit.end];
    [markOut setEnabled:enabled && position>=edit.start];

    [undo setClipGlyph:ClipGlyphNone];
    [undo setIcon:LMIconUndo];
    [undo setOutlined:YES];
    [undo configure:@"Undo (Ctrl+Z)" label:@"Undo" selected:NO palette:p];
    [undo setEnabled:enabled && [undoStack count]];

    [reset setClipGlyph:ClipGlyphNone];
    [reset setIcon:LMIconRefresh];
    [reset setOutlined:YES];
    [reset configure:@"Reset crop and trim" label:@"Reset" selected:NO palette:p];
    [reset setEnabled:enabled && !same(edit,original)];

    [copy setIcon:LMIconCopy];
    [copy setOutlined:YES];
    [copy configure:@"Copy saved clip (Ctrl+C)" label:@"Copy" selected:NO palette:p];
    [copy setEnabled:enabled && saved && same(edit,exported)];

    BOOL compactSave = NSWidth([self bounds]) < LMLayoutDetailMin;
    [save setPrimary:!activity];
    [save setOutlined:activity != nil];
    [save setIcon:activity ? LMIconClose : LMIconDown];
    [save configure:activity?@"Cancel operation":@"Save a new MP4 beside the original (Ctrl+S)"
              label:activity?@"Cancel":(compactSave?@"Save":@"Save Copy") selected:NO palette:p];
    [save setEnabled:activity?!cancelling:enabled];
    [save setAction:activity?@selector(cancel:):@selector(save:)];
    [self setNeedsDisplay:YES];
}
// Beside the frame when both fit, otherwise under it. A very short window
// shows the transcript in place of the frame.
- (void)layoutTranscript {
    CGFloat w=NSWidth([self bounds]), top=LMHeaderClass()?LMSizeHeader:0;
    CGFloat bottom=NSMinY([timeline frame])-LMSpace1, room=MAX(0,bottom-top);
    BOOL side=w>=LMLayoutDetailMin+LMLayoutInspector, some=[phrases count]>0;
    CGFloat h=side || room<2*LMSizeMessageRow+LMSizeHeader ? room : MAX(room/2,2*LMSizeMessageRow);
    CGFloat pw=side?LMLayoutInspector:w;
    panel=NSMakeRect(w-pw,bottom-h,pw,h);
    BOOL compact=some && h<LMLayoutListMin, hidden=!transcriptOpen;
    CGFloat x=NSMinX(panel)+LMSpace3, inner=pw-2*LMSpace3, gap=LMSpace1, y=NSMinY(panel)+LMSpace2;
    [closeTranscript setHidden:hidden || compact];
    [chapters setHidden:hidden || !some]; [subtitles setHidden:hidden || !some];
    [phraseIn setHidden:hidden || !some]; [phraseOut setHidden:hidden || !some];
    [phraseBoth setHidden:hidden || !some]; [listScroll setHidden:hidden || !some];
    CGFloat right=NSMaxX(panel)-LMSpace3-LMSizeTarget;
    [closeTranscript setFrame:NSMakeRect(right,y,LMSizeTarget,LMSizeTarget)];
    if (!compact) right-=LMSizeTarget+gap;
    [subtitles setFrame:NSMakeRect(right,y,LMSizeTarget,LMSizeTarget)];
    [chapters setFrame:NSMakeRect(right-LMSizeTarget-gap,y,LMSizeTarget,LMSizeTarget)];
    [wordsProgress setFrame:NSMakeRect(x+LMSpace1,NSMinY(panel)+LMSizeHeader,inner-2*LMSpace1,LMSizeProgressHeight)];
    CGFloat first=NSMinY(panel)+LMSizeHeader, last=NSMaxY(panel);
    if (compact) {
        CGFloat unit=floor((NSMinX([chapters frame])-x-3*gap)/3);
        [phraseIn setFrame:NSMakeRect(x,y,unit,LMSizeControl)];
        [phraseOut setFrame:NSMakeRect(x+unit+gap,y,unit,LMSizeControl)];
        [phraseBoth setFrame:NSMakeRect(x+2*(unit+gap),y,unit,LMSizeControl)];
    } else {
        CGFloat unit=floor((inner-LMSpace2)/2), row=last-LMSpace3-LMSizeControl;
        if (pw>LMLayoutDetailMin) {
            unit=floor((inner-2*LMSpace2)/3);
            [phraseBoth setFrame:NSMakeRect(x+2*(unit+LMSpace2),row,unit,LMSizeControl)];
        } else {
            [phraseBoth setFrame:NSMakeRect(x,row,inner,LMSizeControl)];
            row-=LMSizeControl+LMSpace2;
        }
        [phraseIn setFrame:NSMakeRect(x,row,unit,LMSizeControl)];
        [phraseOut setFrame:NSMakeRect(x+unit+LMSpace2,row,unit,LMSizeControl)];
        last=row-LMSpace2;
    }
    NSRect area=NSMakeRect(NSMinX(panel)+LMStrokeRule,first,pw-LMStrokeRule,MAX(1,last-first));
    if (!NSEqualRects(area,[listScroll frame])) [listScroll setFrame:area];
    [list fitWidth:[listScroll contentSize].width];
}
- (void)layoutClip {
    CGFloat w=NSWidth([self bounds]), h=NSHeight([self bounds]), pad=LMSpace3;
    BOOL narrow=w<LMSizeFileSheet, small=w<LMLayoutDetailMin;
    CGFloat gap = narrow ? 6.0 : LMSpace2;
    CGFloat bottom=h-pad-LMSizeControl;
    CGFloat statusBand = narrow ? (LMSizeControl + LMSpace2) : 0;
    CGFloat time=bottom-statusBand-LMSizeHeader-(narrow?LMSizeControl+LMSpace2:0)-(small?LMTypeBodyHeight:0);
    CGFloat marks=narrow ? time+LMSizeTouchTarget+(small?LMTypeBodyHeight:0)+LMSpace1 : time+LMSpace1;

    [timeline setFrame:NSMakeRect(pad,time-LMSizeHeader-LMSpace1,w-2*pad,LMSizeHeader)];
    [play setFrame:NSMakeRect(pad,time,LMSizeTouchTarget,LMSizeTouchTarget)];
    [clockLabel setFont:LMFont(LMTypeLabelSize, YES)];
    [clockLabel setFrame:NSMakeRect(pad+LMSizeTouchTarget+LMSpace2,time+LMSpace3,94,LMTypeBodyHeight)];

    CGFloat x = narrow ? pad : (pad + LMSizeTouchTarget + LMSpace2 + 98);
    CGFloat m = narrow ? floor((w - 2*pad - gap)/2.0) : 178.0;
    [markIn setFont:LMFont(small?LMTypeCaptionSize:LMTypeLabelSize,NO)];
    [markOut setFont:LMFont(small?LMTypeCaptionSize:LMTypeLabelSize,NO)];
    [markIn setFrame:NSMakeRect(x,marks,m,LMSizeControl)];
    [markOut setFrame:NSMakeRect(x+m+gap,marks,narrow ? (w - 2*pad - m - gap) : (m + 10.0),LMSizeControl)];

    if (small) {
        [summary setFrame:NSMakeRect(pad,time+LMSizeTouchTarget,w-2*pad,LMTypeBodyHeight)];
        [summary setAlignment:NSCenterTextAlignment];
    } else {
        CGFloat sumLeft = narrow ? (pad + LMSizeTouchTarget + 106) : (x + 2*m + gap + 18);
        CGFloat sumW = MAX(120.0, w - pad - sumLeft);
        CGFloat toggle = narrow ? (w<LMSizeFileSheet-200 ? LMSizeTarget : 116.0) + gap : 0;
        [summary setFrame:NSMakeRect(w - pad - sumW, time + LMSpace3, sumW - toggle, LMTypeBodyHeight)];
        [summary setAlignment:NSRightTextAlignment];
    }

    if (narrow) {
        CGFloat saveW = small ? 88.0 : 108.0;
        CGFloat rem = MAX(120.0, w - 2*pad - saveW - 3*gap);
        CGFloat unit = floor(rem / 3.0);
        [undo setFrame:NSMakeRect(pad, bottom, unit, LMSizeControl)];
        [reset setFrame:NSMakeRect(pad + unit + gap, bottom, unit, LMSizeControl)];
        [copy setFrame:NSMakeRect(w - pad - saveW - gap - (rem - 2*unit), bottom, rem - 2*unit, LMSizeControl)];
        [save setFrame:NSMakeRect(w - pad - saveW, bottom, saveW, LMSizeControl)];
        CGFloat toggle = !small && w<LMSizeFileSheet-200 ? LMSizeTarget : 116.0;
        [transcript setFrame:NSMakeRect(w - pad - toggle, time + 6.0, toggle, LMSizeControl)];

        CGFloat sy = bottom - statusBand + 2.0;
        BOOL spin = ![busyLoader isHidden];
        CGFloat lead = spin ? (LMSizeLoading + LMSpace2) : 0.0;
        if (spin) [busyLoader setFrame:NSMakeRect(pad, sy, LMSizeLoading, LMSizeLoading)];
        [status setFrame:NSMakeRect(pad + lead, sy, MAX(1.0, w - 2*pad - lead), 20.0)];
        [progress setFrame:NSMakeRect(pad, sy + 20.0, w - 2*pad, LMSizeProgressHeight)];
    } else {
        CGFloat unit = 82.0, copyW = 86.0, saveW = 122.0;
        [undo setFrame:NSMakeRect(pad, bottom, unit, LMSizeControl)];
        [reset setFrame:NSMakeRect(pad + unit + gap, bottom, unit, LMSizeControl)];
        [copy setFrame:NSMakeRect(w - pad - saveW - gap - copyW, bottom, copyW, LMSizeControl)];
        [save setFrame:NSMakeRect(w - pad - saveW, bottom, saveW, LMSizeControl)];

        [transcript setFrame:NSMakeRect(pad + 2*(unit + gap), bottom, 116.0, LMSizeControl)];

        CGFloat sx = pad + 2*(unit + gap) + 116.0 + LMSpace3;
        CGFloat sw = MAX(80.0, (w - pad - saveW - gap - copyW - LMSpace3) - sx);
        BOOL barVisible = ![progress isHidden];
        BOOL spin = ![busyLoader isHidden];
        CGFloat lead = spin ? (LMSizeLoading + LMSpace2) : 0.0;
        if (spin) [busyLoader setFrame:NSMakeRect(sx, bottom + 6.0, LMSizeLoading, LMSizeLoading)];
        [status setFrame:NSMakeRect(sx + lead, barVisible ? (bottom - 2.0) : (bottom + 6.0), MAX(1.0, sw - lead), 20.0)];
        [progress setFrame:NSMakeRect(sx, bottom + 20.0, sw, LMSizeProgressHeight)];
    }
    [self layoutTranscript];
    [self setNeedsDisplay:YES];
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [super resizeSubviewsWithOldSize:old];
    [self layoutClip];
    [self refresh];
}
- (void)appearanceChanged:(NSNotification *)note {
    LMAppearanceRefresh();
    [self refresh];
    for (NSView *v in [self subviews]) [v setNeedsDisplay:YES];
    [list setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
}
- (id)control:(Class)cls action:(SEL)action {
    id item=[[[cls alloc] initWithFrame:NSMakeRect(0,0,LMSizeTarget,LMSizeTarget)] autorelease];
    if (action) { [item setTarget:self]; [item setAction:action]; }
    [self addSubview:item];
    return item;
}
- (NSTextField *)label {
    NSTextField *label=[self control:[NSTextField class] action:NULL];
    [label setBezeled:NO]; [label setEditable:NO]; [label setSelectable:NO]; [label setBordered:NO]; [label setDrawsBackground:NO];
    [label setFont:LMFont(LMTypeLabelSize,NO)];
    return label;
}
- (BOOL)validateMenuItem:(id<NSMenuItem>)item {
    SEL action=[item action];
    if (sel_isEqual(action,@selector(cancel:))) return activity && !cancelling;
    if (sel_isEqual(action,@selector(transcribe:))) {
        [(NSMenuItem *)item setTitle:transcribing?@"Cancel Transcription":!phrases?@"Transcribe":
            transcriptOpen?@"Hide Transcript":@"Show Transcript"];
        return [transcript isEnabled];
    }
    if (!frames || activity || gesture) return NO;
    if (sel_isEqual(action,@selector(trimPhraseStart:)) || sel_isEqual(action,@selector(trimPhraseEnd:)) ||
        sel_isEqual(action,@selector(trimToPhrase:))) return transcriptOpen && [phraseIn isEnabled];
    if (sel_isEqual(action,@selector(exportSubtitles:))) return [subtitles isEnabled];
    if (sel_isEqual(action,@selector(copyChapters:))) return [chapters isEnabled];
    if (sel_isEqual(action,@selector(history:))) return [([item tag]?redoStack:undoStack) count]>0;
    if (sel_isEqual(action,@selector(mark:))) return [([item tag]==1?markIn:markOut) isEnabled];
    if (sel_isEqual(action,@selector(copyClip:))) return [copy isEnabled];
    if (sel_isEqual(action,@selector(reset:))) return [reset isEnabled];
    return YES;
}
- (void)loadLumenTheme {
    GSTheme *current = [GSTheme theme];
    if (current && [NSStringFromClass([current class]) isEqualToString:@"LumenTheme"]) return;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *bundleParent = [[[NSBundle mainBundle] bundlePath] stringByDeletingLastPathComponent];
    NSArray *candidates = [NSArray arrayWithObjects:
        [[NSUserDefaults standardUserDefaults] stringForKey:@"GSTheme"] ?: @"",
        @"/work/build/Lumen.theme",
        @"/theme/Lumen.theme",
        @"/usr/lib/GNUstep/Themes/Lumen.theme",
        [bundleParent stringByAppendingPathComponent:@"Lumen.theme"],
        nil];
    for (NSString *candidate in candidates) {
        if (![candidate length] || ![fm fileExistsAtPath:candidate]) continue;
        GSTheme *t = [GSTheme loadThemeNamed:candidate];
        if (t && [NSStringFromClass([t class]) isEqualToString:@"LumenTheme"]) {
            [[NSUserDefaults standardUserDefaults] registerDefaults:
                [NSDictionary dictionaryWithObject:candidate forKey:@"GSTheme"]];
            [GSTheme setTheme:t];
            break;
        }
    }
}
// Seconds come from other programs. Ignore anything that is not a position.
- (BOOL)readStart:(id)start end:(id)end into:(Selection *)range {
    double from=[start respondsToSelector:@selector(doubleValue)]?[start doubleValue]:0;
    double to=[end respondsToSelector:@selector(doubleValue)]?[end doubleValue]:0;
    double length=frames/fps;
    if (!isfinite(from) || !isfinite(to)) return NO;
    range->start=bound(floor(MIN(length,MAX(0,from))*fps+.001),0,frames-1);
    range->end=to>0 ? bound(ceil(MIN(length,to)*fps-.001),0,frames) : frames;
    if (range->end<=range->start) range->end=frames;
    return YES;
}

// Desktop MCP, over the application's D-Bus name.
- (NSDictionary *)lumenMCPContext {
    NSString *state=!frames?@"":!audio?@"no audio":transcribing?@"transcribing":phrases?@"ready":@"none";
    #define N(value) [NSNumber numberWithDouble:round((value)*1000)/1000]
    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:YES],@"running",
        [NSNumber numberWithBool:frames>0],@"ready",
        path ?: @"",@"path", [path lastPathComponent] ?: @"",@"filename",
        N(frames/fps),@"duration_seconds", N(position/fps),@"position_seconds",
        N(edit.start/fps),@"start_seconds", N(edit.end/fps),@"end_seconds",
        [NSNumber numberWithBool:audio],@"audio", state,@"transcript",
        [NSNumber numberWithUnsignedInteger:[phrases count]],@"phrases",
        [NSNumber numberWithBool:activity!=nil],@"busy",nil];
    #undef N
}
- (NSDictionary *)lumenMCPPerform:(NSString *)op arguments:(NSDictionary *)args {
    #define FAIL(text) [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO],@"ok",text,@"error",nil]
    // Each window edits one recording. A caller naming another opens its own.
    id wanted=[args objectForKey:@"path"];
    if (wanted && (![wanted isKindOfClass:[NSString class]] ||
            ![[wanted stringByResolvingSymlinksInPath] isEqual:[path stringByResolvingSymlinksInPath]])) {
        NSMutableDictionary *other=[NSMutableDictionary dictionaryWithDictionary:FAIL(@"Clip has another recording open.")];
        [other setObject:[NSNumber numberWithBool:YES] forKey:@"other_recording"];
        return other;
    }
    if (!frames) return FAIL(failed?[status stringValue]:@"Clip is still opening the recording. Try again.");
    if (activity || gesture) return FAIL(@"Clip is busy. Try again when it finishes.");
    if ([op isEqual:@"seek_seconds"]) {
        Selection at=edit;
        if (![[args objectForKey:@"seconds"] isKindOfClass:[NSNumber class]] ||
            ![self readStart:[args objectForKey:@"seconds"] end:nil into:&at]) return FAIL(@"Give seconds as a number.");
        [self seek:at.start];
    } else if ([op isEqual:@"set_trim_seconds"]) {
        Selection range=edit;
        if (![self readStart:[args objectForKey:@"start_seconds"] end:[args objectForKey:@"end_seconds"] into:&range])
            return FAIL(@"Give start_seconds and end_seconds as numbers.");
        [self setStart:range.start end:range.end show:range.start];
    } else if ([op isEqual:@"transcribe"]) {
        if (!audio) return FAIL(@"Recording has no audio track.");
        if (phrases) [self showTranscript:YES];
        else if (!transcribing && ![self startTranscription]) return FAIL(@"Clip is busy. Try again when it finishes.");
    } else if (![op isEqual:@"show"]) return FAIL([@"Unsupported Clip operation: " stringByAppendingString:op ?: @""]);
    #undef FAIL
    [[self window] makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    NSMutableDictionary *result=[NSMutableDictionary dictionaryWithDictionary:[self lumenMCPContext]];
    [result setObject:[NSNumber numberWithBool:YES] forKey:@"ok"];
    return result;
}

- (void)open:(NSString *)file {
    [self loadLumenTheme];
    path=[file copy]; fps=1; displayed=followed=-1; opening=YES;
    undoStack=[[NSMutableArray alloc] init]; redoStack=[[NSMutableArray alloc] init];
    NSMenu *menu=LMUtilityMenu(@"Clip",@"Recording",NO);
    NSMenu *editMenu=[[[NSApp mainMenu] itemAtIndex:1] submenu];
    while ([editMenu numberOfItems]) [editMenu removeItemAtIndex:0];
    #define COMMAND(menu,title,verb,key,tagValue) { \
        id item=[menu addItemWithTitle:title action:@selector(verb:) keyEquivalent:key]; \
        [item setTarget:self]; [item setTag:tagValue]; }
    COMMAND(editMenu,@"Undo",history,@"z",0)
    COMMAND(editMenu,@"Redo",history,@"Z",1)
    [[editMenu itemWithTitle:@"Redo"] setKeyEquivalentModifierMask:NSCommandKeyMask|NSShiftKeyMask];
    COMMAND(editMenu,@"Reset",reset,@"",0)
    COMMAND(editMenu,@"Copy Saved Clip",copyClip,@"c",0)
    COMMAND(menu,@"Play or Pause Selection",toggle,@"p",0)
    COMMAND(menu,@"Set Start",mark,@"i",1)
    COMMAND(menu,@"Set Exclusive End After Frame",mark,@"o",2)
    COMMAND(menu,@"Transcribe",transcribe,@"t",0)
    COMMAND(menu,@"Set Start at Phrase",trimPhraseStart,@"",0)
    COMMAND(menu,@"Set End After Phrase",trimPhraseEnd,@"",0)
    COMMAND(menu,@"Trim to Phrase",trimToPhrase,@"",0)
    COMMAND(menu,@"Copy Chapters",copyChapters,@"",0)
    COMMAND(menu,@"Export Subtitles…",exportSubtitles,@"e",0)
    COMMAND(menu,@"Save Copy",save,@"s",0)
    COMMAND(menu,@"Cancel",cancel,@"",0)
    #undef COMMAND
    timeline=[self control:[Timeline class] action:@selector(step:)];
    [timeline setToolTip:@"Drag the ends to trim. Left and Right step one frame. End is exclusive."];
    play=[self control:[LMTransportButton class] action:@selector(toggle:)];
    clockLabel=[self label]; summary=[self label];
    markIn=[self control:[ClipButton class] action:@selector(mark:)];
    markOut=[self control:[ClipButton class] action:@selector(mark:)];
    undo=[self control:[ClipButton class] action:@selector(history:)];
    reset=[self control:[ClipButton class] action:@selector(reset:)];
    copy=[self control:[LMBarButton class] action:@selector(copyClip:)];
    save=[self control:[LMBarButton class] action:@selector(save:)];
    [save setPrimary:YES];
    transcript=[self control:[LMBarButton class] action:@selector(transcribe:)];
    phraseIn=[self control:[LMBarButton class] action:@selector(trimPhraseStart:)];
    phraseOut=[self control:[LMBarButton class] action:@selector(trimPhraseEnd:)];
    phraseBoth=[self control:[LMBarButton class] action:@selector(trimToPhrase:)];
    chapters=[self control:[LMBarButton class] action:@selector(copyChapters:)];
    subtitles=[self control:[LMBarButton class] action:@selector(exportSubtitles:)];
    closeTranscript=[self control:[LMBarButton class] action:@selector(hideTranscript:)];
    for (LMBarButton *button in [NSArray arrayWithObjects:transcript,phraseIn,phraseOut,phraseBoth,nil])
        [button setFont:LMFont(LMTypeLabelSize,NO)];
    listScroll=[self control:[LMScrollView class] action:NULL];
    [listScroll setHasVerticalScroller:YES]; [listScroll setAutohidesScrollers:YES];
    [listScroll setDrawsBackground:NO];
    list=[[[TranscriptList alloc] initWithFrame:NSMakeRect(0,0,LMLayoutInspector,LMSizeRow)] autorelease];
    [listScroll setDocumentView:list];
    wordsProgress=[self control:[LMProgress class] action:NULL];
    [wordsProgress setActive:NO];
    status=[self control:[LMTransferStatus class] action:NULL];
    progress=[self control:[LMProgress class] action:NULL];
    [progress setWavy:YES];
    [progress setActive:NO];
    busyLoader=[self control:[LMLoadingIndicator class] action:NULL];
    [busyLoader setActive:NO];
    [status setMessage:@"Opening recording…" error:NO];
    [self setToolTip:@"Arrows move the crop. Shift adjusts bottom or right. Alt adjusts top or left."];
    LMUtilityWindow *window=[[ClipWindow alloc] initWithContentRect:[self bounds]
        styleMask:NSTitledWindowMask|NSClosableWindowMask|NSMiniaturizableWindowMask|NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setDelegate:self]; [window setReleasedWhenClosed:NO];
    [window setAcceptsMouseMovedEvents:YES];
    NSString *title=[@"Edit Recording · " stringByAppendingString:[path lastPathComponent]];
    [window setTitle:title]; [window setContentView:self];
    [self setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    [LMHeaderClass() attachTo:self title:title];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin,LMLayoutDetailMin)];
    NSView *order[]={self,list,phraseIn,phraseOut,phraseBoth,chapters,subtitles,closeTranscript,
        timeline,play,markIn,markOut,undo,reset,transcript,copy,save,self};
    for (NSUInteger i=1; i<sizeof(order)/sizeof(*order); i++) [order[i-1] setNextKeyView:order[i]];
    [window restoreUtilityGeometry:nil];
    [self layoutClip]; [self refresh];
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(appearanceChanged:)
        name:LMAppearanceDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(appearanceChanged:)
        name:@"GSThemeDidActivateNotification" object:nil];
    [center addObserver:self selector:@selector(appearanceChanged:)
        name:NSSystemColorsDidChangeNotification object:nil];
    [window center]; [window makeKeyAndOrderFront:nil];
    [[LMLifetime shared] handleTerminationOnMainThread];
    [self performSelector:@selector(showForOpen) withObject:nil afterDelay:LMTimeActivityDelay/1000.];
    [self launch:[NSArray arrayWithObjects:@"open",path,nil]];
}
// GNUstep delivers argv[1] as an open request before launch completes.
- (BOOL)application:(NSApplication *)app openFile:(NSString *)file {
    return [file isEqual:[[[NSProcessInfo processInfo] arguments] objectAtIndex:1]];
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    [self open:[[[NSProcessInfo processInfo] arguments] objectAtIndex:1]];
}
@end

int main(int argc, const char **argv) {
    if (argc<2 || argv[1][0]!='/') return 2;
    // Desktop MCP finds the app here, whichever program opened it.
    setenv("LUMEN_APP_ID","org.lumenstep.clip",1);
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    NSMutableDictionary *defs = [NSMutableDictionary dictionaryWithObject:@"YES" forKey:@"GSSuppressAppIcon"];
    if (getenv("LUMEN_DESKTOP")) {
        [defs setObject:@"NSWindows95InterfaceStyle" forKey:@"NSInterfaceStyleDefault"];
        [defs setObject:@"NSWindows95InterfaceStyle" forKey:@"NSMenuInterfaceStyle"];
    }
    [[NSUserDefaults standardUserDefaults] registerDefaults:defs];
    [NSApplication sharedApplication];
    Clip *clip=[[Clip alloc] initWithFrame:NSMakeRect(0,0,896,704)];
    [NSApp setDelegate:clip]; [NSApp run];
    [clip release]; [pool drain];
    return 0;
}
