// SPDX-License-Identifier: GPL-2.0-or-later
#import "FontViews.h"
#import "../kit/LumenBar.inc"
#import "../kit/LumenSidebar.inc"
#import "../kit/LumenSegments.inc"
#import "../kit/LumenProgress.inc"
#import "../kit/LumenValue.inc"
#import "../kit/LumenMenu.h"
#import "../kit/LumenUtility.inc"
#import "../kit/LumenScroll.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#define LUMEN_PRINT_EXTERNAL_PROGRESS 1
#import "../kit/LumenPrint.inc"
#import "../kit/LumenClipboard.h"
#import <GNUstepGUI/GSTheme.h>
#include <unistd.h>

static NSString *const collections[] = {@"All Fonts", @"Favorites", @"User Installed",
    @"Sans-Serif", @"Serif", @"Monospace", @"Display"};
static NSString *const views[] = {@"Sample", @"Sizes", @"Characters", @"Info"};
static NSString *const presets[] = {@"Pangram", @"Alphabet", @"Editorial", @"Code"};
static NSString *const samples[] = {
    @"The quick brown fox jumps over the lazy dog. 0123456789",
    @"ABCDEFGHIJKLMNOPQRSTUVWXYZ  abcdefghijklmnopqrstuvwxyz  0123456789",
    @"Typography is what language looks like — clear forms, balanced rhythm, quiet legibility.",
    @"const char *msg = \"LumenStep 0.32 -> Wayland [OK] != 0\";"
};
static const int DefaultSpecimenSize = 32;

static void lfDrawStar(NSRect slot, BOOL filled, LMPalette palette, unsigned surfaceHex,
                       unsigned strokeHex, CGFloat scaleFactor) {
    if (NSIsEmptyRect(slot)) return;
    CGFloat side = MIN(NSWidth(slot), NSHeight(slot)) * scaleFactor;
    CGFloat u = side / 20.0;
    CGFloat cx = NSMidX(slot), cy = NSMidY(slot);
    CGFloat outer = 7.4 * u, inner = 3.25 * u;
    NSBezierPath *star = [NSBezierPath bezierPath];
    for (int k = 0; k < 10; k++) {
        double angle = -M_PI / 2.0 + k * (M_PI / 5.0);
        CGFloat r = (k % 2 == 0) ? outer : inner;
        NSPoint pt = NSMakePoint(cx + r * cos(angle), cy + r * sin(angle));
        if (k == 0) [star moveToPoint:pt];
        else [star lineToPoint:pt];
    }
    [star closePath];
    [star setLineJoinStyle:NSRoundLineJoinStyle];
    [star setLineCapStyle:NSRoundLineCapStyle];
    if (filled) {
        [LMRawColor(palette.star) setFill];
        [star fill];
        unsigned rim = LMEnsureContrast(palette.star, surfaceHex, palette.dark, 2.4);
        [LMRawColor(rim) setStroke];
        [star setLineWidth:MAX(1.0, 1.15 * u)];
        [star stroke];
    } else {
        [LMRawColor(strokeHex) setStroke];
        [star setLineWidth:LMStrokeIcon * u];
        [star stroke];
    }
}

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
- (void)revealProgress;
- (void)message:(NSString *)text error:(BOOL)error;
- (void)showList:(id)sender;
- (void)selectMode:(id)sender;
- (void)segmentModeChanged:(LMSegments *)sender;
- (void)switchToMode:(LFPreviewMode)nextMode animated:(BOOL)animated focusSegments:(BOOL)focusSeg;
- (void)updateStage;
- (NSString *)showFamily:(NSString *)name;
- (void)syncStageMotion;
- (CGFloat)specimenZoom;
- (void)zoomSpecimen:(CGFloat)value at:(NSPoint)point phase:(NSInteger)phase;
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

@interface LFStageView : LFPage {
@public
    LFFontsController *owner;
    NSMutableArray *baseOffsets;
}
@end
@implementation LFStageView
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) baseOffsets = [NSMutableArray new];
    return self;
}
- (void)dealloc { [baseOffsets release]; [super dealloc]; }
- (void)drawRect:(NSRect)dirty {
    [super drawRect:dirty];
    [owner syncStageMotion];
}
@end

@interface LFSpecimen : NSTextView {
@public
    LFFontsController *owner;
}
@end
@implementation LFSpecimen
- (CGFloat)lumenZoomScale { return [owner specimenZoom]; }
- (void)lumenSetZoom:(CGFloat)value at:(NSPoint)point phase:(NSInteger)phase {
    [owner zoomSpecimen:value at:point phase:phase];
}
@end

@interface LFSurface : LFPage {
@public
    NSRect sidebar, toolbar, footerRect;
    BOOL dragging, splitVisible;
}
@end
@implementation LFSurface
- (void)drawRect:(NSRect)dirty {
    [super drawRect:dirty];
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.sidebarBg) set]; NSRectFill(sidebar);
    [LMRawColor(p.windowBg) set]; NSRectFill(toolbar);
    [LMRawColor(p.windowBg) set]; NSRectFill(footerRect);
    [LMRawColor(p.border) set];
    NSRectFill(NSMakeRect(0,NSMaxY(toolbar)-1,NSWidth(toolbar),1));
    if (!NSIsEmptyRect(footerRect))
        NSRectFill(NSMakeRect(0,NSMinY(footerRect),NSWidth(footerRect),1));
    if (splitVisible && !NSIsEmptyRect(sidebar)) {
        BOOL rtl = LMViewIsRTL(self);
        CGFloat seamX = rtl ? NSMinX(sidebar) : NSMaxX(sidebar) - 1;
        NSRectFill(NSMakeRect(seamX, NSMinY(sidebar), 1, NSHeight(sidebar)));
    }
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
    BOOL compact, rtl, hoveredStar, starInside;
    NSUInteger hoveredRow, activeRow;
    NSString *pressedStarKey, *poppedStarKey;
    LMControlMotion rowMotion, starMotion;
    LMSpring starPop;
    NSTimeInterval starPopRequested;
    NSTrackingRectTag hoverTracking;
}
- (void)pulseStarForFamily:(NSString *)familyName;
@end
@implementation LFFamilies
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        hoveredRow = activeRow = NSNotFound;
    }
    return self;
}
- (void)dealloc {
    if (hoverTracking) { [self removeTrackingRect:hoverTracking]; hoverTracking = 0; }
    [pressedStarKey release];
    [poppedStarKey release];
    [super dealloc];
}
- (void)viewWillMoveToWindow:(NSWindow *)newWindow {
    if (!newWindow && hoverTracking) {
        [self removeTrackingRect:hoverTracking];
        hoverTracking = 0;
        hoveredRow = NSNotFound;
        hoveredStar = NO;
    }
    [super viewWillMoveToWindow:newWindow];
}
- (NSString *)accessibilityLabel { return @"Font families"; }
- (NSString *)findTitleForRow:(NSUInteger)i { return i < [items count] ? [(LFTypefaceFamily *)[items objectAtIndex:i] name] : nil; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [items count]) return nil;
    LFTypefaceFamily *item = [items objectAtIndex:i];
    return [NSString stringWithFormat:@"%@, %@, %lu styles%@",[item name],[item classificationLabel],
        (unsigned long)[[item faces] count],[catalog isFavoriteFamily:[item name]] ? @", favorite" : @""];
}
- (NSRect)rectForRow:(NSUInteger)i {
    return NSMakeRect(LMSpace2,i*step+2,NSWidth([self bounds])-2*LMSpace2,step-4);
}
- (NSRect)star:(NSRect)r {
    return LMLogicalRect(r,NSMakeRect(NSMaxX(r)-target-LMSpace1,NSMidY(r)-target/2,target,target),rtl);
}
- (void)resetCursorRects {
    [super resetCursorRects];
    if (hoverTracking) [self removeTrackingRect:hoverTracking];
    hoverTracking = [self addTrackingRect:[self visibleRect] owner:self userData:NULL assumeInside:NO];
}
- (void)updateHover:(NSEvent *)event {
    if (!step) return;
    if (LMWindowHasActiveSheet([self window]) ||
        !LMViewAcceptsPointerAtWindowPoint(self, [event locationInWindow])) {
        if (hoveredRow != NSNotFound || hoveredStar) {
            hoveredRow = NSNotFound;
            hoveredStar = NO;
            [self setNeedsDisplay:YES];
        }
        return;
    }
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger idx = floor(p.y / step);
    NSUInteger nextRow = (idx >= 0 && (NSUInteger)idx < [items count] &&
        NSPointInRect(p, [self rectForRow:(NSUInteger)idx])) ? (NSUInteger)idx : NSNotFound;
    BOOL nextStar = (nextRow != NSNotFound) && NSPointInRect(p, [self star:[self rectForRow:nextRow]]);
    if (nextRow == hoveredRow && nextStar == hoveredStar) return;
    hoveredRow = nextRow;
    hoveredStar = nextStar;
    if (hoveredRow != NSNotFound && hoveredRow != activeRow && !pressedStarKey) {
        activeRow = hoveredRow;
        rowMotion = (LMControlMotion){0};
        starMotion = (LMControlMotion){0};
    }
    [self setNeedsDisplay:YES];
}
- (void)mouseEntered:(NSEvent *)event {
    [[self window] setAcceptsMouseMovedEvents:YES];
    [self updateHover:event];
}
- (void)mouseMoved:(NSEvent *)event { [self updateHover:event]; }
- (void)mouseExited:(NSEvent *)event {
    if (hoveredRow != NSNotFound || hoveredStar) {
        hoveredRow = NSNotFound;
        hoveredStar = NO;
        [self setNeedsDisplay:YES];
    }
}
- (void)pulseStarForFamily:(NSString *)familyName {
    if (![familyName length]) return;
    [poppedStarKey release];
    poppedStarKey = [familyName copy];
    if (LMReducedMotion()) {
        starPop = (LMSpring){0};
    } else {
        starPop.value = 1.0;
        starPop.velocity = 0;
        LMSpringTargetSpec(&starPop, 0.0, LMMotionNow(), LMSpringSpatialFast, NO);
    }
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMColorSidebarBg() set]; NSRectFill(dirty);
    if (!step) return;
    NSTimeInterval now = LMMotionNow();
    if (LMSpringAdvance(&starPop, now)) LMRequestFrame(self, &starPopRequested);
    BOOL rowHoverActive = (hoveredRow != NSNotFound && hoveredRow == activeRow && !hoveredStar && !pressedStarKey);
    LMControlUpdate(&rowMotion, self, YES, rowHoverActive, NO, NO);
    BOOL starHoverActive = (hoveredRow != NSNotFound && hoveredRow == activeRow && hoveredStar);
    BOOL starPressActive = (pressedStarKey != nil && starInside);
    LMControlUpdate(&starMotion, self, YES, starHoverActive, starPressActive, NO);

    for (NSUInteger i=MAX(0,floor(NSMinY(dirty)/step)); i<[items count] && i*step<NSMaxY(dirty); i++) {
        LFTypefaceFamily *item = [items objectAtIndex:i];
        NSString *famName = [item name];
        BOOL fav = [catalog isFavoriteFamily:famName];
        BOOL selected = [[rowSelection indexes] containsIndex:i];
        NSRect r = [self rectForRow:i];
        if (!selected && i == activeRow && rowMotion.wash.value > 0.001) {
            CGFloat press = MAX(0, rowMotion.press.value);
            CGFloat rad = LMInterpolateRadius(LMRadiusSelection, LMRadiusControlPressed, press);
            [[LMRawColor(p.ink) colorWithAlphaComponent:rowMotion.wash.value] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:r xRadius:rad yRadius:rad] fill];
        }
        [self drawSelectionForRow:i inRect:r];
        CGFloat lead = LMSpace3;
        if (NSWidth(r) >= 250*scale) {
            NSRect monogram = NSMakeRect(NSMinX(r)+LMSpace1,NSMinY(r),LMSpace9*scale,NSHeight(r));
            CGFloat monoScale = (i == activeRow && !LMReducedMotion())
                ? (1.0 - LMSpringCompression * MAX(0, rowMotion.press.value)) : 1.0;
            label(@"Aa",[[item defaultFace] appKitFontOfSize:LMTypeTitleSize*scale*monoScale],p.ink,
                LMLogicalRect(r,monogram,rtl),YES,rtl);
            lead += LMSpace9*scale;
        }
        NSRect text = NSMakeRect(NSMinX(r)+lead,NSMidY(r)-LMTypeLabelHeight*scale,
            NSWidth(r)-lead-target-LMSpace2,LMTypeLabelHeight*scale);
        label(famName,LMFont(LMTypeLabelSize*scale,YES),p.ink,LMLogicalRect(r,text,rtl),NO,rtl);
        NSUInteger count = [[item faces] count];
        NSString *detail = [NSString stringWithFormat:@"%lu %@  ·  %@",(unsigned long)count,
            count==1 ? @"style" : @"styles",[item classificationLabel]];
        text.origin.y = NSMidY(r);
        label(detail,LMFont(LMTypeCaptionSize*scale,NO),p.mutedStrong,LMLogicalRect(r,text,rtl),NO,rtl);

        NSRect starBox = [self star:r];
        BOOL activeStarRow = (pressedStarKey && [pressedStarKey isEqual:famName]) ||
                             (!pressedStarKey && i == activeRow);
        if (activeStarRow && starMotion.wash.value > 0.001) {
            NSRect pill = NSInsetRect(starBox, 2, 2);
            CGFloat sRad = LMInterpolateRadius(LMRadiusControl, LMRadiusControlPressed, MAX(0, starMotion.press.value));
            [[LMRawColor(p.ink) colorWithAlphaComponent:starMotion.wash.value] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:sRad yRadius:sRad] fill];
        }
        CGFloat starScale = 1.0;
        if (!LMReducedMotion()) {
            if (activeStarRow) starScale -= LMSpringCompression * MAX(0, starMotion.press.value);
            if (poppedStarKey && [poppedStarKey isEqual:famName]) starScale += 0.16 * starPop.value;
        }
        starScale = MAX(0.76, MIN(1.24, starScale));
        unsigned surf = selected ? LMSelectionOnSurface(&p, p.sidebarBg, [[self window] isKeyWindow]) : p.sidebarBg;
        lfDrawStar(starBox, fav, p, surf, p.mutedStrong, starScale * 0.62);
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
    [pressedStarKey release]; pressedStarKey = nil;
    starInside = NO;
    if (!step) return;
    NSInteger idx = floor(p.y / step);
    if (idx < 0 || (NSUInteger)idx >= [items count]) return;
    NSUInteger i = (NSUInteger)idx;
    NSRect r = [self rectForRow:i];
    activeRow = i;
    if (NSPointInRect(p,[self star:r])) {
        pressedStarKey = [[[items objectAtIndex:i] name] copy];
        starInside = YES;
        starMotion = (LMControlMotion){0};
        [self setNeedsDisplay:YES];
        return;
    }
    LMControlActivate(&rowMotion, self);
    [self lumenAccessibilityFocusAtIndex:i];
    [owner chooseFamily:i open:compact || [event clickCount]>1];
}
- (void)mouseDragged:(NSEvent *)event {
    if (!pressedStarKey || !step) return;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger idx = floor(p.y / step);
    BOOL inside = NO;
    if (idx >= 0 && (NSUInteger)idx < [items count]) {
        NSUInteger i = (NSUInteger)idx;
        inside = NSPointInRect(p, [self star:[self rectForRow:i]]) &&
                 [pressedStarKey isEqual:[[items objectAtIndex:i] name]];
    }
    if (inside != starInside) {
        starInside = inside;
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseUp:(NSEvent *)event {
    if (!pressedStarKey) return;
    NSString *key = [[pressedStarKey retain] autorelease];
    [pressedStarKey release]; pressedStarKey = nil;
    BOOL commit = starInside;
    starInside = NO;
    [self setNeedsDisplay:YES];
    if (!commit) return;
    for (LFTypefaceFamily *item in items) {
        if ([[item name] isEqual:key]) {
            BOOL willFav = ![catalog isFavoriteFamily:key];
            [owner toggle:item];
            if (willFav) [self pulseStarForFamily:key];
            break;
        }
    }
}
@end

@interface LFGrid : LMRowList {
@public
    LFFontsController *owner;
    LFTypefaceFace *face;
    LMCollectionLayout layout;
    unichar current;
    NSUInteger hoveredCell, activeCell;
    LMControlMotion cellMotion;
    NSTrackingRectTag hoverTracking;
}
- (void)rebuild;
@end
@implementation LFGrid
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        hoveredCell = activeCell = NSNotFound;
    }
    return self;
}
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
- (NSString *)accessibilityLabel { return @"Characters"; }
- (NSRect)rectForRow:(NSUInteger)i { return LMCollectionRect(layout,i); }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i>=layout.count) return nil;
    NSString *key = [[rowSelection keys] objectAtIndex:i];
    unichar c = [key characterAtIndex:0];
    return [NSString stringWithFormat:@"%@ U+%04X%@",key,c,[face covers:c] ? @"" : @", missing"];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    if (hoverTracking) [self removeTrackingRect:hoverTracking];
    hoverTracking = [self addTrackingRect:[self visibleRect] owner:self userData:NULL assumeInside:NO];
}
- (void)dealloc {
    if (hoverTracking) { [self removeTrackingRect:hoverTracking]; hoverTracking = 0; }
    [super dealloc];
}
- (void)viewWillMoveToWindow:(NSWindow *)newWindow {
    if (!newWindow && hoverTracking) {
        [self removeTrackingRect:hoverTracking];
        hoverTracking = 0;
        hoveredCell = NSNotFound;
    }
    [super viewWillMoveToWindow:newWindow];
}
- (void)updateHoveredCell:(NSEvent *)event {
    if (LMWindowHasActiveSheet([self window]) ||
        !LMViewAcceptsPointerAtWindowPoint(self, [event locationInWindow])) {
        if (hoveredCell != NSNotFound) { hoveredCell = NSNotFound; [self setNeedsDisplay:YES]; }
        return;
    }
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger next = LMCollectionIndexAtPoint(layout, p);
    if (next >= layout.count) next = NSNotFound;
    if (next == hoveredCell) return;
    hoveredCell = next;
    if (hoveredCell != NSNotFound && hoveredCell != activeCell) {
        activeCell = hoveredCell;
        cellMotion = (LMControlMotion){0};
    }
    [self setNeedsDisplay:YES];
}
- (void)mouseEntered:(NSEvent *)event {
    [[self window] setAcceptsMouseMovedEvents:YES];
    [self updateHoveredCell:event];
}
- (void)mouseMoved:(NSEvent *)event { [self updateHoveredCell:event]; }
- (void)mouseExited:(NSEvent *)event {
    if (hoveredCell != NSNotFound) {
        hoveredCell = NSNotFound;
        [self setNeedsDisplay:YES];
    }
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.canvas) set]; NSRectFill(dirty);
    LMControlUpdate(&cellMotion, self, YES, hoveredCell != NSNotFound && hoveredCell == activeCell, NO, NO);
    NSFont *font = [face appKitFontOfSize:LMTypeTitleSize];
    for (NSUInteger i=0;i<layout.count;i++) {
        NSRect r = [self rectForRow:i];
        if (!NSIntersectsRect(r,dirty)) continue;
        [LMRawColor(p.border) set]; NSFrameRect(r);
        BOOL selected = [[rowSelection indexes] containsIndex:i];
        if (!selected && i == activeCell && cellMotion.wash.value > 0.001) {
            NSRect washBox = NSInsetRect(r, 2, 2);
            [[LMRawColor(p.ink) colorWithAlphaComponent:cellMotion.wash.value] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:washBox xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
        }
        [self drawSelectionForRow:i inRect:r];
        NSString *key = [[rowSelection keys] objectAtIndex:i];
        BOOL present = [face covers:[key characterAtIndex:0]];
        CGFloat pressScale = (i == activeCell && !LMReducedMotion())
            ? (1.0 - LMSpringCompression * MAX(0, cellMotion.press.value)) : 1.0;
        NSFont *glyphFont = present
            ? (fabs(pressScale - 1.0) > 0.002 ? [face appKitFontOfSize:LMTypeTitleSize * pressScale] : font)
            : LMFont(LMTypeLabelSize * pressScale, NO);
        label(present ? key : @"×", glyphFont, present ? p.ink : p.mutedStrong, r, YES, NO);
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
    if (i < layout.count) {
        activeCell = i;
        LMControlActivate(&cellMotion, self);
    }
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

// The interface font has no small triangle, so the arrow of a menu is drawn.
@interface LFMenuButton : LMBarButton
@end
@implementation LFMenuButton
- (void)drawRect:(NSRect)area {
    [super drawRect:area];
    NSRect b = [self bounds];
    CGFloat side = MIN(LMSpace4,ceil(LMTypeCaptionSize*MAX(1,[[self font] pointSize]/LMTypeLabelSize)));
    BOOL rtl = [self userInterfaceLayoutDirection]==NSUserInterfaceLayoutDirectionRightToLeft;
    NSRect arrow = NSMakeRect(NSMaxX(b)-side-LMSpace2,floor(NSMidY(b)-side/2),side,side);
    LMPalette p = LMPaletteCurrent();
    LMDrawIcon(LMIconChevronDown,LMLogicalRect(b,arrow,rtl),LMRawColor([self isEnabled] ? p.mutedStrong : p.border),rtl);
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

// The theme sets a large label in the interface font in its display cut, which
// is upright. A sample must show the very font and style it is about.
@interface LFSampleCell : NSTextFieldCell
@end
@implementation LFSampleCell
- (void)setFont:(NSFont *)font {
    IMP base = [NSCell instanceMethodForSelector:@selector(setFont:)];
    ((void(*)(id,SEL,id))base)(self,@selector(setFont:),font);
}
@end
static NSTextField *sampleCaption(NSView *parent) {
    NSTextField *v = caption(parent);
    LFSampleCell *cell = [[[LFSampleCell alloc] initTextCell:@""] autorelease];
    [cell setLineBreakMode:NSLineBreakByTruncatingTail];
    [v setCell:cell];
    [v setEditable:NO]; [v setBezeled:NO]; [v setBordered:NO]; [v setDrawsBackground:NO];
    return v;
}

static NSString *lfDecodeLocalPath(NSString *entry) {
    if (![entry isKindOfClass:[NSString class]] || ![entry length]) return nil;
    if ([entry rangeOfString:@"file://" options:NSCaseInsensitiveSearch | NSAnchoredSearch].location != NSNotFound) {
        NSURL *url = [NSURL URLWithString:entry];
        if ([url isFileURL]) {
            NSString *host = [url host];
            if ([host length] && [host caseInsensitiveCompare:@"localhost"] != NSOrderedSame) return nil;
            NSString *path = [url path];
            return [path isAbsolutePath] ? path : nil;
        }
        NSString *rest = [entry substringFromIndex:7];
        if ([rest rangeOfString:@"localhost/" options:NSCaseInsensitiveSearch | NSAnchoredSearch].location != NSNotFound) {
            rest = [rest substringFromIndex:9];
        } else if (![rest hasPrefix:@"/"]) {
            return nil;
        }
        NSString *decoded = [rest stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
        return [decoded isAbsolutePath] ? decoded : nil;
    }
    if ([entry rangeOfString:@"://"].location != NSNotFound) return nil;
    if (![entry isAbsolutePath]) {
        NSString *caller = [[[NSProcessInfo processInfo] environment] objectForKey:@"LUMEN_CALLER_PWD"];
        NSString *base = [caller isAbsolutePath] ? caller : [[NSFileManager defaultManager] currentDirectoryPath];
        return [[base stringByAppendingPathComponent:entry] stringByStandardizingPath];
    }
    return entry;
}

static BOOL sessionLocked(void) {
    const char *runtime = getenv("LUMEN_RUN") ?: getenv("XDG_RUNTIME_DIR");
    if (!runtime || !*runtime) return NO;
    return !access([[[NSString stringWithUTF8String:runtime] stringByAppendingPathComponent:@"locked"]
        fileSystemRepresentation],F_OK);
}

static NSDictionary *refusal(NSString *reason) {
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO],@"ok",reason,@"error",nil];
}

// Read the launch flag itself. User defaults parse values and may hold a saved one.
static NSString *launchArgument(NSString *flag) {
    NSArray *arguments = [[NSProcessInfo processInfo] arguments];
    NSUInteger i = [arguments indexOfObject:flag];
    return i!=NSNotFound && i+1<[arguments count] ? [arguments objectAtIndex:i+1] : nil;
}

// One printable line of at most limit characters, or nil when nothing is left.
static NSString *cleanLine(id value, NSUInteger limit) {
    if (![value isKindOfClass:[NSString class]]) return nil;
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *part in [value componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]) {
        part = [[part componentsSeparatedByCharactersInSet:[NSCharacterSet controlCharacterSet]] componentsJoinedByString:@""];
        if ([part length]) [parts addObject:part];
    }
    NSString *line = [parts componentsJoinedByString:@" "];
    if ([line length]>limit)
        line = [line substringToIndex:[line rangeOfComposedCharacterSequenceAtIndex:limit].location];
    return [line length] ? line : nil;
}

// A whole size the slider accepts, or 0. Launch flags and the dispatcher send text.
static int specimenSize(id value) {
    int points = 0;
    if ([value isKindOfClass:[NSNumber class]]) points = [value intValue];
    else if ([value isKindOfClass:[NSString class]]) {
        NSScanner *scanner = [NSScanner scannerWithString:value];
        if (![scanner scanInt:&points] || ![scanner isAtEnd]) return 0;
    }
    return points>=12 && points<=68 ? points : 0;
}

@implementation LFFontsController
- (void)dealloc {
    [navigationDetailVisit release];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [pendingFile release]; [activeTask release];
    [metadata cancelAllOperations]; [metadata release]; [pendingInfo release];
    [window release]; [catalog release]; [results release]; [faces release]; [lines release];
    [focusOrder release]; [preferredFamily release]; [preferredPath release]; [retryDirectory release];
    [requestedFamily release];
    [super dealloc];
}
- (void)menus {
    NSMenu *font = LMUtilityMenu(@"Fonts",@"Font",YES);
    command(font,@"Install Font…",self,@selector(openInstallPanel:),@"i",0);
    command(font,@"Refresh Fonts",self,@selector(refresh:),@"r",0);
    command(font,@"Find Font…",self,@selector(find:),@"f",0);
    [font addItem:[NSMenuItem separatorItem]];
    command(font,@"Toggle Favorite",self,@selector(favorite:),@"d",0);
    command(font,@"Copy Font Name",self,@selector(copy:),@"",0);
    command(font,@"Copy Sample Text",self,@selector(copy:),@"",1);
    command(font,@"Copy Character",self,@selector(copy:),@"",2);
    [font addItem:[NSMenuItem separatorItem]];
    command(font,@"Print Sample…",self,@selector(printSpecimen:),@"p",0);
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
    if ([LMPrintSheet activeIn:window]) return NO;
    SEL action = [item action];
    if (sel_isEqual(action,@selector(printSpecimen:))) return face != nil;
    if (sel_isEqual(action,@selector(zoom:))) return [self specimenZoom]>0;
    if (sel_isEqual(action,@selector(trash:))) return !job && !retryDirectory && [face isUserInstalled];
    if (sel_isEqual(action,@selector(refresh:))) return !job;
    if (sel_isEqual(action,@selector(openInstallPanel:))) return !job && !retryDirectory;
    if (sel_isEqual(action,@selector(copy:))) return face && ([item tag]!=2 ||
        (mode==LFViewRepertoire && [face covers:grid->current]));
    if (sel_isEqual(action,@selector(favorite:))) return family && !job;
    if (sel_isEqual(action,@selector(selectMode:))) [item setState:[item tag]==mode];
    if (sel_isEqual(action,@selector(scope:))) [item setState:[item tag]==scope];
    return YES;
}
- (LMBarButton *)button:(NSString *)name in:(NSView *)parent action:(SEL)action {
    Class kind = sel_isEqual(action,@selector(popup:)) ? [LFMenuButton class] : [LMBarButton class];
    LMBarButton *b = [[[kind alloc] initWithFrame:NSZeroRect] autorelease];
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
    [window setAcceptsMouseMovedEvents:YES];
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
    stage = [[[LFStageView alloc] initWithFrame:NSZeroRect] autorelease];
    stage->owner = self;
    stageScroll = [self scroll:stage];
    grid = [[[LFGrid alloc] initWithFrame:NSZeroRect] autorelease];
    grid->owner = self; [stage addSubview:grid]; [grid rebuild];
    metadata = [NSOperationQueue new]; [metadata setMaxConcurrentOperationCount:1];
    lines = [NSMutableArray new];

    // Add toolbar controls AFTER stageScroll so AT-SPI walks LFGrid ("Characters")
    // directly after LFFamilies ("Font families") before modeSegments.
    collection = [self button:@"Collections" in:surface action:@selector(popup:)];
    [collection setOutlined:YES];
    install = [self button:@"Install…" in:surface action:@selector(openInstallPanel:)];
    [install setPrimary:YES];
    [install setIcon:LMIconPlus];
    refresh = [self button:@"Refresh" in:surface action:@selector(refresh:)];
    [refresh setOutlined:YES];
    back = [self button:@"Families" in:surface action:@selector(showList:)];
    [back setOutlined:YES];
    [back setIcon:LMIconBack];
    modeSegments = [[[LMSegments alloc] initWithFrame:NSZeroRect
        labels:[NSArray arrayWithObjects:views[0], views[1], views[2], views[3], nil]
        target:self action:@selector(segmentModeChanged:)] autorelease];
    [surface addSubview:modeSegments];
    modeMenu = [self button:@"View" in:surface action:@selector(popup:)];
    [modeMenu setOutlined:YES];
    progress = [[[LMLoadingIndicator alloc] initWithFrame:NSMakeRect(0, 0, LMSizeLoading, LMSizeLoading)] autorelease];
    [progress setActive:NO];
    [surface addSubview:progress];
    search = [self field:@"Find fonts" in:surface];
    [search setSearchMode:YES];
    summary = caption(surface); status = caption(surface); empty = caption(surface);
    title = caption(stage);
    style = [self button:@"Style" in:stage action:@selector(popup:)];
    [style setOutlined:YES];
    favorite = [self button:@"Favorite" in:stage action:@selector(favorite:)];
    [favorite setOutlined:YES];
    remove = [self button:@"Move to Trash" in:stage action:@selector(trash:)];
    [remove setOutlined:YES];
    [remove setIcon:LMIconTrash];
    copyName = [self button:@"Copy name" in:stage action:@selector(copy:)];
    [copyName setOutlined:YES];
    [copyName setIcon:LMIconCopy];
    copyGlyph = [self button:@"Copy" in:stage action:@selector(copy:)]; [copyGlyph setTag:2];
    [copyGlyph setOutlined:YES];
    preset = [self button:@"Presets" in:stage action:@selector(popup:)];
    [preset setOutlined:YES];
    sample = [self field:@"Sample text" in:stage];
    [sample setStringValue:cleanLine(launchArgument(@"-SampleText"),160) ?: samples[0]];
    LFSpecimen *preview = [[[LFSpecimen alloc] initWithFrame:NSZeroRect] autorelease];
    preview->owner = self;
    specimen = preview;
    [specimen setEditable:NO]; [specimen setSelectable:NO];
    [specimen setDrawsBackground:NO]; [specimen setTextContainerInset:NSZeroSize];
    [[specimen textContainer] setLineFragmentPadding:0];
    [[specimen textContainer] setWidthTracksTextView:NO];
    [[specimen textContainer] setHeightTracksTextView:NO];
    [stage addSubview:specimen];
    slider = [[[LMValueSlider alloc] initWithFrame:NSMakeRect(0,0,200,32)] autorelease];
    [slider setMinValue:12]; [slider setMaxValue:68]; [slider setContinuous:YES];
    [slider setIntValue:specimenSize(launchArgument(@"-SpecimenSize")) ?: DefaultSpecimenSize];
    specimenZoom = (CGFloat)[slider intValue]/DefaultSpecimenSize;
    [slider setTarget:self]; [slider setAction:@selector(sizeChanged:)];
    [slider setToolTip:@"Sample size in points"]; [stage addSubview:slider];
    size = [self field:@"Size in points, 12 to 68" in:stage]; [size setIntValue:[slider intValue]];
    [size setTarget:self]; [size setAction:@selector(sizeChanged:)];
    unit = caption(stage); [unit setStringValue:@"pt"];
    inspect = caption(stage); glyph = sampleCaption(stage);
    NSString *initial = [[ud stringForKey:@"View"] lowercaseString];
    if ([initial isEqual:@"waterfall"]) mode = LFViewWaterfall;
    if ([initial isEqual:@"repertoire"] || [initial isEqual:@"glyphs"]) mode = LFViewRepertoire;
    if ([initial isEqual:@"metadata"] || [initial isEqual:@"info"]) mode = LFViewMetadata;
    [modeSegments setSelectedIndex:mode];
    preferredFamily = [@"Google Sans Flex" copy];
    requestedFamily = [cleanLine(launchArgument(@"-SelectFamily"),200) copy];
    page = initial || requestedFamily ? LMDetail : LMList;
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(appearance:) name:LMAppearanceDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(appearance:) name:GSThemeDidActivateNotification object:nil];
    [self appearance:nil]; [window center]; [self showWindow:nil];
    // Only an explicit launch argument may start a write, never a saved default.
    NSArray *arguments = [[NSProcessInfo processInfo] arguments];
    NSUInteger flag = [arguments indexOfObject:@"-InstallFont"];
    NSString *rawPath = flag!=NSNotFound && flag+1<[arguments count] ? [arguments objectAtIndex:flag+1] : nil;
    NSString *path = lfDecodeLocalPath(rawPath);
    if (!path && !pendingFile && page == LMList && ![search isHiddenOrHasHiddenAncestor])
        [window makeFirstResponder:search];
    [self begin:path ?: pendingFile];
    [pendingFile release]; pendingFile=nil;
}
- (void)showWindow:(id)sender {
    if ([window isMiniaturized]) [window deminiaturize:nil];
    [window makeKeyAndOrderFront:nil]; [NSApp activateIgnoringOtherApps:YES];
}
- (BOOL)windowShouldClose:(id)sender {
    (void)sender;
    if ([LMPrintSheet cancelActiveIn:window]) return NO;
    return YES;
}
- (void)windowWillClose:(NSNotification *)note {
    [[NSUserDefaults standardUserDefaults] setObject:[window utilityGeometry] forKey:@"FontsWindow"];
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(id)app {
    if ([LMPrintSheet activeIn:window]) return NSTerminateCancel;
    quitting = job!=nil;
    if (job) [job stop:self];
    return quitting ? NSTerminateLater : NSTerminateNow;
}
- (void)appearance:(id)note {
    LMAppearanceRefresh();
    LMPalette pal = LMPaletteCurrent();
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    scale = MAX(1,MIN(2,[ud doubleForKey:@"LumenTextScale"]));
    target = MAX([ud boolForKey:@"LumenTouch"] ? LMSizeTouchTarget : LMSizeTarget,ceil(LMTypeLabelHeight*scale)+LMSpace3);
    rtl = [surface userInterfaceLayoutDirection]==NSUserInterfaceLayoutDirectionRightToLeft;
    for (NSView *parent in [NSArray arrayWithObjects:surface,stage,nil])
        for (id v in [parent subviews]) {
            if ([v isKindOfClass:[LMBarButton class]]) {
                [v setFont:LMFont(LMTypeLabelSize*scale,NO)];
                [v configure:[v command] label:[v title] selected:[v accessibilitySelected] palette:pal];
            } else if ([v isKindOfClass:[NSTextField class]]) {
                [v setFont:LMFont(([v isEditable] ? LMTypeLabelSize : LMTypeCaptionSize)*scale,NO)];
                [v setTextColor:LMColorInk()]; [v setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
                if ([v isEditable]) {
                    [v setBackgroundColor:LMColorSurfaceBg()];
                    LMSyncTextFieldEditor(v);
                }
            }
        }
    for (int i = 0; i < 4; i++)
        [[modeSegments buttonAtIndex:i] setFont:LMFont(LMTypeLabelSize*scale,NO)];
    [modeSegments setSelectedIndex:mode];
    [modeSegments setNeedsDisplay:YES];
    [status setTextColor:LMRawColor(failed ? pal.critical : pal.mutedStrong)];
    [summary setTextColor:LMRawColor(pal.mutedStrong)];
    [empty setTextColor:LMRawColor(pal.mutedStrong)];
    [unit setTextColor:LMRawColor(pal.mutedStrong)];
    [title setFont:LMFont(LMTypeTitleSize*scale,YES)];
    [familyScroll setBackgroundColor:LMColorSidebarBg()];
    [stageScroll setBackgroundColor:LMRawColor(pal.canvas)];
    [familyScroll setScrollTextScale:scale]; [stageScroll setScrollTextScale:scale];
    [rows setNeedsDisplay:YES];
    [grid setNeedsDisplay:YES];
    [stage setNeedsDisplay:YES];
    [progress setNeedsDisplay:YES];
    [surface setNeedsDisplay:YES];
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
            if ([next alreadyInstalled]) [reply setObject:@"" forKey:@"already"];
            if (problem) [reply setObject:[next userFontsDirectory] forKey:@"retry"];
        }
    } else if (source) {
        if ([next removeUserFontFace:source error:&problem]) {
            [reply setObject:[source filePath] forKey:@"removed"];
            if (problem) [reply setObject:[[source filePath] stringByDeletingLastPathComponent] forKey:@"retry"];
        }
    } else if (retry && ![next refreshCache:retry]) {
        [reply setObject:retry forKey:@"retry"];
        problem = @"Other apps don’t see the change yet. Press Ctrl+R to try again.";
    }
    if ([next reloadCatalog]) [reply setObject:next forKey:@"catalog"];
    else if (!problem) problem = path ? @"Installed. Press Ctrl+R to see it." :
        [reply objectForKey:@"removed"] ? @"Moved to Trash. Press Ctrl+R to update the list." : @"Couldn’t read the fonts. Press Ctrl+R to try again.";
    if (problem) [reply setObject:problem forKey:@"error"];
    [self performSelectorOnMainThread:@selector(finished:) withObject:reply waitUntilDone:YES];
    [pool drain];
}
- (void)revealProgress {
    if (!job) return;
    progressVisible = YES;
    [progress setLabel:activeTask ?: @"Working"];
    [progress setActive:YES];
    [progress setWorking:[refresh isEnabled]];
    [self layout];
}
- (void)begin:(id)source {
    if (job || (source && retryDirectory)) return;
    NSMutableDictionary *request = [NSMutableDictionary dictionary];
    if ([source isKindOfClass:[NSString class]]) source = [[source copy] autorelease];
    if (source) [request setObject:source forKey:@"source"];
    else if (retryDirectory) [request setObject:retryDirectory forKey:@"retry"];
    NSString *task = source ? ([source isKindOfClass:[NSString class]] ? @"Installing font…" : @"Moving file to Trash…") : @"Reading fonts…";
    [activeTask release]; activeTask = [task copy];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(revealProgress) object:nil];
    progressVisible = NO;
    [progress setWorking:NO];
    [progress setActive:NO];
    worker = [[[LFFontCatalog alloc] init] autorelease];
    [request setObject:worker forKey:@"worker"];
    job = [LMActivity begin:task owner:self show:@selector(showWindow:) stop:@selector(stop:)];
    if (source || retryDirectory) {
        [self revealProgress];
    } else {
        [self performSelector:@selector(revealProgress) withObject:nil
            afterDelay:LMTimeActivityDelay / 1000.0
            inModes:[NSArray arrayWithObject:NSRunLoopCommonModes]];
    }
    [self message:task error:NO]; [self layout];
    [NSThread detachNewThreadSelector:@selector(work:) toTarget:self withObject:request];
}
- (void)finished:(NSDictionary *)reply {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(revealProgress) object:nil];
    progressVisible = NO;
    [progress setWorking:NO];
    [progress setActive:NO];
    [activeTask release]; activeTask = nil;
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
    NSString *result = path ? [NSString stringWithFormat:[reply objectForKey:@"already"] ? @"%@ is already installed." :
            @"Installed %@.",[path lastPathComponent]] :
        [reply objectForKey:@"removed"] ? @"Moved to Trash. Files can restore it." :
        [NSString stringWithFormat:@"%lu styles",(unsigned long)[catalog totalFaceCount]];
    if (path && ![[face filePath] isEqual:path] && !problem) problem = @"Installed. Press Ctrl+R to see it.";
    if (requestedFamily && catalog && !path) {
        NSString *wanted = [requestedFamily autorelease];
        requestedFamily = nil;
        if (![self showFamily:wanted] && !problem) problem = [NSString stringWithFormat:@"“%@” isn’t installed.",wanted];
    }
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
- (BOOL)lumenActivateWithOptions:(NSDictionary *)options {
    (void)options;
    if (!window) return NO;
    [self showWindow:nil];
    return YES;
}
- (BOOL)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options {
    (void)action; (void)options;
    if (!window) return NO;
    [self showWindow:nil];
    if (![urls count]) return YES;
    BOOL opened = NO;
    for (NSString *entry in urls) {
        NSString *path = lfDecodeLocalPath(entry);
        if ([path length] && [self application:NSApp openFile:path]) opened = YES;
    }
    return opened;
}
- (void)stop:(id)sender {
    [worker cancel];
    [refresh setEnabled:NO];
    [progress setWorking:NO];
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
    BOOL changed = item != family;
    [preferredFamily release]; preferredFamily = [[item name] copy];
    if (changed) { [preferredPath release]; preferredPath = nil; }
    if (open) page = LMDetail;
    if (changed && mode != LFViewRepertoire) LMValueChanged(&stageArrival, stage);
    [self filter];
    if (open) {
        [stage scrollPoint:NSZeroPoint];
        [window makeFirstResponder:mode==LFViewRepertoire ? (id)grid : (id)style];
        if (mode==LFViewRepertoire) [grid scrollRectToVisible:[grid rectForRow:[grid lumenAccessibilityFocusIndex]]];
    }
}
// Families named by a launch flag or org.lumenstep.MCP. Returns the family shown, or nil.
- (NSString *)showFamily:(NSString *)name {
    LFTypefaceFamily *match = nil;
    for (LFTypefaceFamily *item in [catalog allFamilies])
        if ([[item name] caseInsensitiveCompare:name]==NSOrderedSame) { match=item; break; }
    if (!match) return nil;
    if (![[catalog familiesInCollection:scope matchingQuery:[search stringValue]] containsObject:match]) {
        scope = LFCollectionAll;
        [search setStringValue:@""];
        [[search currentEditor] setString:@""];
    }
    [self filter];
    [self chooseFamily:[results indexOfObject:match] open:YES];
    return [match name];
}

// org.lumenstep.MCP. LumenMenus exports these on the session bus.
- (NSDictionary *)lumenMCPContext {
    if (sessionLocked()) return refusal(@"Session is locked.");
    NSMutableDictionary *context = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:YES],@"running",[NSNumber numberWithBool:!catalog],@"loading",
        collections[scope],@"collection",[search stringValue],@"query",[views[mode] lowercaseString],@"view",
        [sample stringValue],@"sample_text",[NSNumber numberWithInt:[slider intValue]],@"size",
        [NSNumber numberWithUnsignedInteger:[results count]],@"family_count",
        [NSNumber numberWithUnsignedInteger:[catalog totalFaceCount]],@"font_count",nil];
    if (!family || !face) return context;
    NSMutableOrderedSet *styles = [NSMutableOrderedSet orderedSet], *weights = [NSMutableOrderedSet orderedSet];
    for (LFTypefaceFace *f in [family faces]) {
        if ([f style]) [styles addObject:[f style]];
        if ([f weightLabel]) [weights addObject:[f weightLabel]];
    }
    [context setObject:[NSDictionary dictionaryWithObjectsAndKeys:[family name],@"family",
        [face style] ?: @"",@"style",[styles array],@"styles",[weights array],@"weights",
        [family classificationLabel],@"category",
        [NSNumber numberWithBool:[family classification]==LFCollectionMonospace],@"monospace",
        [NSNumber numberWithBool:[family classification]==LFCollectionSerif],@"serif",
        [NSNumber numberWithInteger:[face glyphCount]],@"glyph_count",nil] forKey:@"selected_family"];
    return context;
}
- (NSDictionary *)lumenMCPPerform:(NSString *)operation arguments:(NSDictionary *)args {
    if (sessionLocked()) return refusal(@"Session is locked.");
    if (![operation isEqual:@"open_specimen"]) return refusal(@"Unknown Fonts operation.");
    NSString *name = cleanLine([args objectForKey:@"family"],200), *text = cleanLine([args objectForKey:@"sample_text"],160);
    int points = specimenSize([args objectForKey:@"size"]);
    if (!name) return refusal(@"Give a font family.");
    if ([args objectForKey:@"size"] && !points) return refusal(@"Give a whole size from 12 to 68 points.");
    if ([LMPrintSheet activeIn:window] || [NSApp modalWindow]) return refusal(@"Finish the open dialog in Fonts first.");
    if (catalog && !(name = [self showFamily:name])) {
        NSMutableDictionary *missing = [NSMutableDictionary dictionaryWithDictionary:
            refusal([NSString stringWithFormat:@"“%@” isn’t installed.",cleanLine([args objectForKey:@"family"],200)])];
        [missing setObject:[NSNumber numberWithBool:YES] forKey:@"not_found"];
        return missing;
    }
    if (!catalog) { [requestedFamily release]; requestedFamily = [name copy]; page = LMDetail; }
    if (text) {
        [sample setStringValue:text];
        [[sample currentEditor] setString:text];
    }
    if (points) {
        [slider setIntValue:points]; [size setIntValue:points];
        specimenZoom = (CGFloat)points/DefaultSpecimenSize;
    }
    if (catalog) [self switchToMode:LFViewSpecimen animated:NO focusSegments:NO];
    [self updateStage];
    [self showWindow:nil];
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES],@"ok",name,@"family",
        [sample stringValue],@"sample_text",[NSNumber numberWithInt:[slider intValue]],@"size",
        [NSNumber numberWithBool:!catalog],@"opening",nil];
}
- (void)scope:(id)sender {
    scope = [sender tag]; page = LMList; [self filter]; [window makeFirstResponder:rows];
}
- (void)toggle:(LFTypefaceFamily *)item {
    if (!item || job) return;
    BOOL old = [catalog isFavoriteFamily:[item name]];
    BOOL nowFav = [catalog toggleFavoriteFamily:[item name]];
    if (nowFav==old) {
        [self message:@"Couldn’t save favorites. Check permissions." error:YES]; return;
    }
    if (nowFav) [rows pulseStarForFamily:[item name]];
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
    BOOL changed = choice != face;
    [preferredPath release]; preferredPath = [[choice filePath] copy]; preferredIndex = [choice faceIndex];
    [preferredFamily release]; preferredFamily = [[choice family] copy];
    face = choice;
    if (changed && mode != LFViewRepertoire) LMValueChanged(&stageArrival, stage);
    [self updateStage];
}
- (void)choosePreset:(id)sender {
    [window makeFirstResponder:sample]; [sample setStringValue:samples[[sender tag]]];
    [[sample currentEditor] setString:[sample stringValue]];
    LMValueChanged(&stageArrival, stage);
    [self updateStage];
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
        [status setStringValue:[NSString stringWithFormat:@"%lu styles",(unsigned long)[catalog totalFaceCount]]];
    if (family) [rows scrollRectToVisible:[rows rectForRow:[results indexOfObject:family]]];
}
- (NSArray *)navigationDetailKey {
    if (!family || !face) return nil;
    return [NSArray arrayWithObjects:[NSNumber numberWithInt:scope], [search stringValue], [family name],
            [face filePath], [NSNumber numberWithInteger:[face faceIndex]], nil];
}

- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point {
    if (job || failed || !compact || LMWindowHasActiveSheet(window)) return nil;
    if (direction == -1 && page == LMDetail && family) return @"Families";
    if (direction == 1 && page == LMList && [navigationDetailVisit isEqual:[self navigationDetailKey]])
        return @"Font Preview";
    return nil;
}

- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point {
    if (![self lumenNavigationTitle:direction at:point]) return;
    if (direction == -1) {
        [navigationDetailVisit release];
        navigationDetailVisit = [[self navigationDetailKey] copy];
        navigationStageOrigin = [[stageScroll contentView] bounds].origin;
        page = LMList;
        [self layout];
        [window makeFirstResponder:rows];
    } else {
        page = LMDetail;
        [self layout];
        [stage scrollPoint:navigationStageOrigin];
        [window makeFirstResponder:mode == LFViewRepertoire ? (id)grid : (id)style];
    }
}

- (void)find:(id)sender { [self showList:nil]; [search selectText:nil]; }
- (void)switchToMode:(LFPreviewMode)nextMode animated:(BOOL)animated focusSegments:(BOOL)focusSeg {
    if (!face) {
        [modeSegments setSelectedIndex:mode];
        [self find:nil];
        return;
    }
    if (mode==LFViewRepertoire && !job && !failed && !(compact && page==LMList))
        [status setStringValue:[NSString stringWithFormat:@"%lu styles",(unsigned long)[catalog totalFaceCount]]];
    BOOL changed = mode != nextMode;
    mode = nextMode;
    page = LMDetail;
    [modeSegments setSelectedIndex:mode];
    if (changed && animated && mode != LFViewRepertoire) LMValueChanged(&stageArrival, stage);
    else if (!animated) stageArrival = (LMValueMotion){0};
    [self layout];
    [stage scrollPoint:NSZeroPoint];
    if (mode==LFViewRepertoire && face) {
        [window makeFirstResponder:grid];
        [grid scrollRectToVisible:[grid rectForRow:[grid lumenAccessibilityFocusIndex]]];
    } else if (focusSeg) {
        [window makeFirstResponder:[modeSegments isHidden] ? (NSView *)modeMenu : (NSView *)[modeSegments selectedButton]];
    }
}
- (void)segmentModeChanged:(LMSegments *)sender {
    [self switchToMode:(LFPreviewMode)[sender selectedIndex] animated:YES focusSegments:YES];
}
- (void)selectMode:(id)sender {
    [self switchToMode:(LFPreviewMode)[sender tag] animated:YES focusSegments:YES];
}
- (CGFloat)specimenZoom {
    return mode==LFViewSpecimen && face && ![specimen isHiddenOrHasHiddenAncestor] ? specimenZoom : 0;
}
- (void)stepSpecimen:(NSInteger)points {
    if (![self specimenZoom]) return;
    NSRect visible=[specimen visibleRect];
    CGFloat next=points ? (CGFloat)([slider intValue]+points)/DefaultSpecimenSize : 1;
    [self zoomSpecimen:next at:NSMakePoint(NSMidX(visible),NSMidY(visible)) phase:LMZoomStep];
}
- (void)zoom:(id)sender { [self stepSpecimen:[sender tag]]; }

- (CGFloat)specimenLineAtCharacter:(NSUInteger)character {
    NSLayoutManager *layout = [specimen layoutManager];
    NSTextContainer *container = [specimen textContainer];
    NSUInteger index=MIN(character,[[specimen string] length]);
    return [layout insertionPointRectForCharacterIndex:index inTextContainer:container].origin.y
        + [specimen textContainerOrigin].y + NSMinY([specimen frame]);
}
- (void)zoomSpecimen:(CGFloat)value at:(NSPoint)point phase:(NSInteger)phase {
    if (![self specimenZoom]) { gestureZoom=0; return; }
    NSClipView *clip = [stageScroll contentView];
    if (phase==LMZoomBegin || phase==LMZoomStep) {
        specimenOrigin=[stage convertPoint:[clip bounds].origin fromView:clip];
        specimenAnchor=LMTextAnchorAtPoint(specimen,point);
        specimenAnchor.offset=[self specimenLineAtCharacter:specimenAnchor.character]-specimenOrigin.y;
        if (phase==LMZoomBegin) { gestureZoom=specimenZoom; return; }
    }
    if (phase==LMZoomEnd) { gestureZoom=0; return; }
    if ((phase==LMZoomChange || phase==LMZoomCancel) && !gestureZoom) return;
    CGFloat next=phase==LMZoomCancel ? gestureZoom : value;
    if (!isfinite(next)) return;
    // Sample measurements use whole points. Keep the fractional request so
    // successive small scroll deltas still add up to a visible change.
    next=MAX([slider minValue]/DefaultSpecimenSize,MIN([slider maxValue]/DefaultSpecimenSize,next));
    int points=lround(next*DefaultSpecimenSize);
    if (points!=[slider intValue]) {
        stageArrival=(LMValueMotion){0};
        [slider setIntValue:points];
        [self sizeChanged:slider];
        NSPoint origin=[stage convertPoint:[clip bounds].origin fromView:clip];
        origin.y=[self specimenLineAtCharacter:specimenAnchor.character]-specimenAnchor.offset;
        [stage scrollPoint:origin];
    }
    specimenZoom=next;
    if (phase==LMZoomCancel) { [stage scrollPoint:specimenOrigin]; gestureZoom=0; }
}
- (void)sizeChanged:(id)sender {
    if (sender==size) {
        NSScanner *scanner = [NSScanner scannerWithString:[size stringValue]];
        int value;
        if (![scanner scanInt:&value] || ![scanner isAtEnd] || value<12 || value>68) {
            [self message:@"Enter a whole size from 12 to 68 pt." error:YES]; [size selectText:nil]; return;
        }
        int prev = [slider intValue];
        [slider setIntValue:value];
        if (value != prev) LMValueChanged(&stageArrival, stage);
    } else {
        // Direct slider manipulation tracks input 1:1 without spring lag.
        if ([[NSApp currentEvent] type] == NSLeftMouseDragged) stageArrival = (LMValueMotion){0};
    }
    if ([[status stringValue] hasPrefix:@"Enter a whole"]) [self message:@"" error:NO];
    [slider setIntValue:lround([slider doubleValue])];
    specimenZoom = (CGFloat)[slider intValue]/DefaultSpecimenSize;
    [size setIntValue:[slider intValue]]; [self updateStage];
}
- (void)controlTextDidBeginEditing:(NSNotification *)note {
    page = [note object]==search ? LMList : LMDetail;
}
- (void)controlTextDidChange:(NSNotification *)note {
    if ([note object]==search) [self filter];
    if ([note object]==sample) {
        stageArrival = (LMValueMotion){0};
        [self updateStage];
    }
}
- (void)printSpecimen:(id)sender {
    (void)sender;
    if (!face || !family || [LMPrintSheet activeIn:window]) return;
    [face ensureMetadataLoaded];
    NSString *famName = [family name] ?: @"Typeface";
    NSString *styleName = [face style] ?: @"Regular";
    NSString *specTitle = [NSString stringWithFormat:@"%@ — %@", famName, styleName];
    NSString *sampleStr = [[sample stringValue] length] ? [sample stringValue] : samples[0];

    NSColor *ink = [NSColor colorWithCalibratedRed:0.10 green:0.13 blue:0.19 alpha:1.0];
    NSColor *muted = [NSColor colorWithCalibratedRed:0.36 green:0.41 blue:0.50 alpha:1.0];

    NSMutableAttributedString *waterfallDoc = [[[NSMutableAttributedString alloc] init] autorelease];
    NSMutableParagraphStyle *gapPara = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [gapPara setParagraphSpacing:6.0];
    [gapPara setLineSpacing:2.0];

    [waterfallDoc appendAttributedString:[[[NSAttributedString alloc]
        initWithString:[NSString stringWithFormat:@"%@\n", specTitle]
            attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(18.0, YES), NSFontAttributeName, ink, NSForegroundColorAttributeName, nil]] autorelease]];
    NSString *metaSub = [NSString stringWithFormat:@"%@   ·   %@   ·   %ld Unicode characters\n\n",
        [face fontFormat] ?: @"Font", [face weightLabel] ?: styleName, (long)[face glyphCount]];
    [waterfallDoc appendAttributedString:[[[NSAttributedString alloc]
        initWithString:metaSub
            attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(10.0, NO), NSFontAttributeName, muted, NSForegroundColorAttributeName, nil]] autorelease]];

    [waterfallDoc appendAttributedString:[[[NSAttributedString alloc]
        initWithString:[NSString stringWithFormat:@"%@\n\n", sampleStr]
            attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                ([face appKitFontOfSize:26.0] ?: LMFont(26.0, NO)), NSFontAttributeName,
                ink, NSForegroundColorAttributeName, gapPara, NSParagraphStyleAttributeName, nil]] autorelease]];

    NSString *charset = @"ABCDEFGHIJKLMNOPQRSTUVWXYZ\nabcdefghijklmnopqrstuvwxyz\n0123456789   ! ? @ # $ % & * ( ) — – … « »\n\n";
    [waterfallDoc appendAttributedString:[[[NSAttributedString alloc]
        initWithString:@"CHARACTER SET\n"
            attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(9.0, YES), NSFontAttributeName, muted, NSForegroundColorAttributeName, nil]] autorelease]];
    [waterfallDoc appendAttributedString:[[[NSAttributedString alloc]
        initWithString:charset
            attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                ([face appKitFontOfSize:15.0] ?: LMFont(15.0, NO)), NSFontAttributeName,
                ink, NSForegroundColorAttributeName, gapPara, NSParagraphStyleAttributeName, nil]] autorelease]];

    [waterfallDoc appendAttributedString:[[[NSAttributedString alloc]
        initWithString:@"OPTICAL WATERFALL\n"
            attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(9.0, YES), NSFontAttributeName, muted, NSForegroundColorAttributeName, nil]] autorelease]];
    static const int sizes[] = { 10, 12, 14, 18, 24, 32, 42 };
    for (size_t i = 0; i < sizeof(sizes) / sizeof(sizes[0]); i++) {
        [waterfallDoc appendAttributedString:[[[NSAttributedString alloc]
            initWithString:[NSString stringWithFormat:@"%d pt   ", sizes[i]]
                attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                    LMFont(9.5, YES), NSFontAttributeName, muted, NSForegroundColorAttributeName, nil]] autorelease]];
        [waterfallDoc appendAttributedString:[[[NSAttributedString alloc]
            initWithString:[NSString stringWithFormat:@"%@\n", sampleStr]
                attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                    ([face appKitFontOfSize:(CGFloat)sizes[i]] ?: LMFont((CGFloat)sizes[i], NO)), NSFontAttributeName,
                    ink, NSForegroundColorAttributeName, gapPara, NSParagraphStyleAttributeName, nil]] autorelease]];
    }

    NSMutableAttributedString *infoDoc = [[waterfallDoc mutableCopy] autorelease];
    [infoDoc appendAttributedString:[[[NSAttributedString alloc]
        initWithString:@"\nTECHNICAL METADATA\n"
            attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(9.0, YES), NSFontAttributeName, muted, NSForegroundColorAttributeName, nil]] autorelease]];
    NSArray *keys = [NSArray arrayWithObjects:@"PostScript", @"Foundry", @"Version", @"Spacing", @"Designer", @"License", nil];
    NSArray *vals = [NSArray arrayWithObjects:
        [face postscriptName] ?: @"—", [face foundry] ?: @"—", [face versionString] ?: @"—",
        [face spacingLabel] ?: @"—", [face designer] ?: @"—", [face licenseInfo] ?: @"—", nil];
    for (NSUInteger i = 0; i < [keys count]; i++) {
        NSString *v = [vals objectAtIndex:i];
        if (![v length]) v = @"—";
        [infoDoc appendAttributedString:[[[NSAttributedString alloc]
            initWithString:[NSString stringWithFormat:@"%@: ", [keys objectAtIndex:i]]
                attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                    LMFont(10.0, YES), NSFontAttributeName, muted, NSForegroundColorAttributeName, nil]] autorelease]];
        [infoDoc appendAttributedString:[[[NSAttributedString alloc]
            initWithString:[NSString stringWithFormat:@"%@\n", v]
                attributes:[NSDictionary dictionaryWithObjectsAndKeys:
                    LMFont(10.0, NO), NSFontAttributeName, ink, NSForegroundColorAttributeName, nil]] autorelease]];
    }

    LMTextPrintSource *src = [LMTextPrintSource sourceWithTitle:specTitle
                                                 attributedText:waterfallDoc
                                                       subtitle:[family classificationLabel]];
    [src setAlternateAttributedText:infoDoc
                        optionLabel:@"Sample"
                       primaryTitle:@"Sizes and Characters"
                     alternateTitle:@"Include Font Details"
                       defaultIndex:(mode == LFViewMetadata ? 1 : 0)];
    LMPrintSheet *ps = [LMPrintSheet presentIn:window
                                        header:(LMHeaderClass() ? LMSizeHeader : 0)
                                        source:src
                                      delegate:nil];
    if (ps) [ps setTextScale:scale touch:[[NSUserDefaults standardUserDefaults] boolForKey:@"LumenTouch"] rightToLeft:rtl];
}

- (BOOL)handleKey:(NSEvent *)event {
    LMPrintSheet *printSheet = [LMPrintSheet activeIn:window];
    if (printSheet) {
        NSString *k = [[event charactersIgnoringModifiers] lowercaseString];
        if (([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask)) && [k isEqual:@"w"]) {
            [printSheet cancel:self];
            return YES;
        }
        return [printSheet performKeyEquivalent:event];
    }
    NSString *key = [event charactersIgnoringModifiers];
    if (![key length]) return NO;
    unichar c = [key characterAtIndex:0];
    NSUInteger flags = [event modifierFlags];
    NSResponder *focus = [window firstResponder];
    if (flags & NSAlternateKeyMask) return NO;
    if (flags & (NSControlKeyMask|NSCommandKeyMask)) {
        if (c=='r') { if (!job && ![event isARepeat]) [self refresh:nil]; return YES; }
        if (c=='p' && !(flags & NSShiftKeyMask)) { if (![event isARepeat]) [self printSpecimen:nil]; return YES; }
        if (c=='i') { if (![event isARepeat]) [self openInstallPanel:nil]; return YES; }
        if (c=='f') { [self find:nil]; return YES; }
        if (c=='d') { if (![event isARepeat]) [self favorite:nil]; return YES; }
        if (c>='1' && c<='4') {
            [self switchToMode:(LFPreviewMode)(c-'1') animated:YES focusSegments:YES];
            return YES;
        }
        NSInteger steps=LMZoomKey(event);
        if (steps>=-1 && steps<=1 && [self specimenZoom]) {
            [self stepSpecimen:steps*4];
            return YES;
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
    if ((focus==modeMenu || focus==[modeSegments selectedButton]) &&
        (c==NSLeftArrowFunctionKey || c==NSRightArrowFunctionKey)) {
        LFPreviewMode next = (LFPreviewMode)((mode + (((c==NSLeftArrowFunctionKey)^rtl) ? 3 : 1)) % 4);
        [self switchToMode:next animated:YES focusSegments:YES];
        return YES;
    }
    if (c==NSPageUpFunctionKey || c==NSPageDownFunctionKey) {
        NSView *document = focus==rows ? (NSView *)rows : stage;
        NSRect r = [document visibleRect];
        [document scrollPoint:NSMakePoint(0,NSMinY(r)+(c==NSPageUpFunctionKey ? -1 : 1)*NSHeight(r)*.85)];
        return YES;
    }
    return NO;
}

- (void)sidebarShowPage:(LMPane)pane { page = pane; }

- (void)layout {
    NSResponder *focus = [window firstResponder];
    if ([search currentEditor]) focus = search;
    else if ([sample currentEditor]) focus = sample;
    else if ([size currentEditor]) focus = size;
    LMPalette p = LMPaletteCurrent();
    CGFloat header = LMHeaderClass() ? LMSizeHeader : 0;
    NSRect b = [surface bounds];
    CGFloat bar = target+2*LMSpace2, top = header+bar;
    LFSurface *root = (LFSurface *)surface;
    root->toolbar = NSMakeRect(0,header,NSWidth(b),bar);
    root->footerRect = NSMakeRect(0,NSHeight(b)-bar,NSWidth(b),bar);
    LMColumnOptions options = {.hasList=YES,.page=page,.listMin=LMLayoutListMin*scale,
        .detailMin=LMLayoutDetailMin*scale,.rtl=rtl};
    NSRect work = NSMakeRect(0,top,NSWidth(b),NSHeight(b)-top-bar);
    LMLayout panes = LMSidebarColumns(surface,self,@selector(layout),work,options);
    if (header) LMSidebarHeaderButtons(surface,@"Fonts",nil,@"Font List");
    NSRect left = panes.list, right = panes.detail;
    root->sidebar = left;
    BOOL list = !NSIsEmptyRect(left), detail = !NSIsEmptyRect(right);
    compact = !list || !detail;
    if (navigationDetailVisit && (page == LMDetail || ![navigationDetailVisit isEqual:[self navigationDetailKey]])) {
        [navigationDetailVisit release]; navigationDetailVisit = nil;
    }
    root->splitVisible = list && detail;
    CGFloat y = header+LMSpace2, x = NSMinX(left)+LMSpace2, w = NSWidth(left)-LMSpace4;
    CGFloat installW = MIN(w*.46,ceil(106*scale));
    [install setIcon:installW >= 96*scale ? LMIconPlus : -1];
    put(collection,list ? LMLogicalRect(left,NSMakeRect(x,y,w-installW-LMSpace2,target),rtl) : NSZeroRect);
    [collection configure:[NSString stringWithFormat:@"Collection, %@",collections[scope]] label:collections[scope] selected:NO palette:p];
    put(install,list ? LMLogicalRect(left,NSMakeRect(x+w-installW,y,installW,target),rtl) : NSZeroRect);
    [install setEnabled:!job && !retryDirectory];
    put(search,list ? NSMakeRect(x,top+LMSpace2,w,target) : NSZeroRect);
    CGFloat rule = root->splitVisible ? LMStrokeRule : 0;
    put(familyScroll,list ? NSMakeRect(NSMinX(left)+(rtl ? rule : 0),top+bar,NSWidth(left)-rule,NSHeight(left)-bar) : NSZeroRect);
    rows->step = ceil(LMTypeLabelHeight*2*scale)+LMSpace4;
    rows->target = target; rows->scale = scale; rows->compact = compact; rows->rtl = rtl;
    NSSize viewport = [familyScroll contentSize];
    [rows setFrameSize:NSMakeSize(viewport.width,MAX(viewport.height,[results count]*rows->step))];
    [rows setNeedsDisplay:YES];
    put(empty,list && !family ? NSMakeRect(x+LMSpace2,top+bar+LMSpace4,w-LMSpace4,target) : NSZeroRect);
    [empty setStringValue:job ? @"Reading fonts…" : [search stringValue].length ? @"No matches. Esc clears search." :
        scope==LFCollectionFavorites ? @"Choose Favorite on a font to keep it here." : @"No fonts in this collection."];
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
    CGFloat availW = MAX(0, end-start-refreshW-LMSpace2);
    BOOL showProg = progressVisible && job != nil && availW >= 96*scale;
    CGFloat side = showProg ? round(LMSizeLoading * scale) : 0;
    put(progress, showProg ? NSMakeRect(end-refreshW-LMSpace2-side,
        footer+floor((target-side)/2.0), side, side) : NSZeroRect);
    CGFloat statusW = showProg ? MAX(0, availW-side-LMSpace2) : availW;
    put(status,NSMakeRect(start,footer+MAX(0,(target-LMTypeCaptionHeight*scale)/2),statusW,target));
    if ([status toolTip]) {
        NSDictionary *attrs = [NSDictionary dictionaryWithObject:[status font] forKey:NSFontAttributeName];
        [status setStringValue:LMFit([status toolTip],MAX(0,statusW-LMSpace2),attrs)];
    }
    x = NSMinX(right)+LMSpace2; w = NSWidth(right)-LMSpace4;
    CGFloat backW = MIN(w*.32,108*scale);
    [back setIcon:backW >= 78*scale ? LMIconBack : -1];
    [back configure:@"Back to families" label:backW<94*scale ? @"Back" : @"Families" selected:NO palette:p];
    put(back,compact && detail ? NSMakeRect(x,y,backW,target) : NSZeroRect);
    if (compact) { x+=backW+LMSpace1; w=MAX(0,w-backW-LMSpace1); }
    BOOL tabs = detail && w>=368*scale;
    put(modeMenu,detail && !tabs ? NSMakeRect(x,y,w,target) : NSZeroRect);
    [modeMenu configure:@"Choose view" label:views[mode] selected:NO palette:p];
    put(modeSegments,tabs ? NSMakeRect(x,y,MIN(460*scale,w),target) : NSZeroRect);
    if (tabs && [modeSegments selectedIndex] != mode) [modeSegments setSelectedIndex:mode];
    put(stageScroll,detail && face ? right : NSZeroRect);
    if (face) [self updateStage];
    [surface setNeedsDisplay:YES];
    NSMutableArray *order = [NSMutableArray array];
    NSView *modeStop = tabs ? (NSView *)[modeSegments selectedButton] : (NSView *)modeMenu;
    for (NSView *v in [NSArray arrayWithObjects:collection,install,search,rows,back,modeStop,
         style,favorite,copyName,remove,sample,preset,slider,size,grid,copyGlyph,refresh,nil]) {
        if (![v isHiddenOrHasHiddenAncestor] && (![v isKindOfClass:[NSControl class]] || [(NSControl *)v isEnabled]))
            [order addObject:v];
    }
    [focusOrder release]; focusOrder = [order copy];
    if ([focus isKindOfClass:[NSView class]] && [(NSView *)focus isHiddenOrHasHiddenAncestor])
        [window makeFirstResponder:list ? (id)rows : face ? (id)style : (id)back];
}

- (void)syncStageMotion {
    CGFloat offset = LMValueOffset(&stageArrival, stage);
    NSUInteger count = MIN([lines count], [stage->baseOffsets count]);
    for (NSUInteger i = 0; i < count; i++) {
        NSTextField *v = [lines objectAtIndex:i];
        CGFloat baseY = [[stage->baseOffsets objectAtIndex:i] doubleValue];
        NSRect f = [v frame];
        if (fabs(f.origin.y - (baseY + offset)) > 0.25) {
            f.origin.y = baseY + offset;
            [v setFrame:f];
        }
    }
}

// Measured lines are real accessibility children. Reuse pooled NSTextFields so
// continuous LMValueSlider drags never allocate or churn views per frame.
- (CGFloat)line:(NSString *)text font:(NSFont *)font color:(unsigned)ink
             at:(NSRect)box wrap:(BOOL)wrap slot:(NSUInteger *)slot {
    NSUInteger idx = *slot;
    NSTextField *v = nil;
    if (idx < [lines count]) {
        v = [lines objectAtIndex:idx];
    } else {
        v = sampleCaption(stage);
        [lines addObject:v];
    }
    (*slot)++;
    [v setFont:font]; [v setTextColor:LMRawColor(ink)];
    [v setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
    [[v cell] setWraps:wrap];
    [[v cell] setLineBreakMode:wrap ? NSLineBreakByWordWrapping : NSLineBreakByTruncatingTail];
    NSString *display = text ?: @"—";
    if (!wrap) {
        display = LMFit(display,MAX(1,NSWidth(box)-LMSpace2),
            [NSDictionary dictionaryWithObject:font forKey:NSFontAttributeName]);
    }
    [v setStringValue:display];
    NSDictionary *attributes = [NSDictionary dictionaryWithObject:font forKey:NSFontAttributeName];
    CGFloat height = ceil([display boundingRectWithSize:NSMakeSize(NSWidth(box)-LMSpace3,100000)
        options:wrap ? NSStringDrawingUsesLineFragmentOrigin : 0 attributes:attributes].size.height)+LMSpace1;
    box.size.height = MAX(height,NSHeight(box));
    CGFloat baseY = box.origin.y;
    if (idx < [stage->baseOffsets count])
        [stage->baseOffsets replaceObjectAtIndex:idx withObject:[NSNumber numberWithDouble:baseY]];
    else
        [stage->baseOffsets addObject:[NSNumber numberWithDouble:baseY]];
    CGFloat offset = stageArrival.travel.end ? round(LMSpace2 * stageArrival.travel.value) : 0;
    box.origin.y = baseY + offset;
    [v setFrame:box];
    return baseY + NSHeight(box);
}
- (void)trimLinesFrom:(NSUInteger)used {
    while ([lines count] > used) {
        [[lines lastObject] removeFromSuperview];
        [lines removeLastObject];
    }
    while ([stage->baseOffsets count] > used) {
        [stage->baseOffsets removeLastObject];
    }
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
    CGFloat ctrlW = MIN(w, ceil(760.0 * scale));
    CGFloat gap = LMSpace2, h = LMTypeTitleHeight*scale;
    BOOL tight = ctrlW<490*scale, user = [face isUserInstalled];
    NSUInteger usedLines = 0;
    [title setStringValue:[family name]]; [title setToolTip:[face fullName]];
    put(title,NSMakeRect(x,y,w,h));
    y+=h+gap;
    BOOL tiny = ctrlW<240*scale;
    CGFloat actions = MIN(ctrlW,244*scale);
    NSRect group = NSMakeRect(tight ? x : x+ctrlW-actions, tight ? y+target+gap : y, tight ? ctrlW : actions, target);
    NSRect copySlot = LMGridCell(group,2,1,1,gap);
    [copyName setIcon:NSWidth(copySlot) >= 98*scale ? LMIconCopy : -1];
    [copyName configure:@"Copy font name" label:tiny ? @"Copy" : @"Copy name" selected:NO palette:p];
    BOOL saved = [catalog isFavoriteFamily:[family name]];
    [favorite configure:saved ? @"Remove from Favorites" : @"Add to Favorites"
        label:saved ? @"Saved" : tiny ? @"Save" : @"Favorite" selected:saved palette:p];
    [favorite setEnabled:!job]; [remove setEnabled:!job && !retryDirectory];
    [remove setToolTip:[NSString stringWithFormat:@"Move %@ and all its styles to Trash",[[face filePath] lastPathComponent]]];
    NSString *choice = [NSString stringWithFormat:@"%@%@",[face style],user ? @" · User" : @""];
    [style configure:[NSString stringWithFormat:@"Style, %@%@",[face style],user ? @" · User" : @""] label:choice selected:NO palette:p];
    put(style,NSMakeRect(x,y,tight ? ctrlW : ctrlW-actions-gap,target));
    if (tight) y+=target+gap;
    put(favorite,LMGridCell(group,2,1,0,gap)); put(copyName,copySlot);
    y+=target+gap;
    CGFloat removeW = MIN(ctrlW,172*scale);
    [remove setIcon:removeW >= 152*scale ? LMIconTrash : -1];
    put(remove,user ? NSMakeRect(x,y,removeW,target) : NSZeroRect);
    if (user) {
        CGFloat lead = removeW+gap;
        if (ctrlW-lead<150*scale) { lead=0; y+=target; }
        y=[self line:[NSString stringWithFormat:@"%@  ·  Entire file",[[face filePath] lastPathComponent]]
            font:LMFont(LMTypeCaptionSize*scale,NO) color:p.mutedStrong at:NSMakeRect(x+lead,y,ctrlW-lead,target) wrap:YES slot:&usedLines]+gap;
    }
    BOOL sampleMode = mode==LFViewSpecimen, editable = sampleMode || mode==LFViewWaterfall, repertoire = mode==LFViewRepertoire;
    CGFloat presetW = MIN(ctrlW*.44,100*scale);
    put(sample,editable ? NSMakeRect(x,y,ctrlW-presetW-gap,target) : NSZeroRect);
    put(preset,editable ? NSMakeRect(x+ctrlW-presetW,y,presetW,target) : NSZeroRect);
    [preset configure:@"Text presets" label:tiny ? @"Text" : @"Presets" selected:NO palette:p];
    if (editable) y+=target+gap;
    CGFloat sizeW = 54*scale, unitW = 24*scale;
    put(slider,sampleMode ? NSMakeRect(x,y,ctrlW-sizeW-unitW-2*gap,target) : NSZeroRect);
    put(size,sampleMode ? NSMakeRect(x+ctrlW-sizeW-unitW-gap,y,sizeW,target) : NSZeroRect);
    put(unit,sampleMode ? NSMakeRect(x+ctrlW-unitW,y+gap,unitW,target) : NSZeroRect);
    if (sampleMode) y+=target+gap;
    [specimen setHidden:!sampleMode];
    y+=gap;
    put(glyph,repertoire ? NSMakeRect(x,y,LMSpace10,LMTypeDisplayHeight+gap) : NSZeroRect);
    put(inspect,repertoire ? NSMakeRect(x+LMSpace10,y+LMSpace6,ctrlW-LMSpace10-62*scale,target) : NSZeroRect);
    put(copyGlyph,repertoire ? NSMakeRect(x+ctrlW-62*scale,y+LMSpace4,62*scale,target) : NSZeroRect);
    [grid setHidden:!repertoire]; grid->face = face;
    NSFont *small = LMFont(LMTypeCaptionSize*scale,YES);
    NSString *text = [[sample stringValue] length] ? [sample stringValue] : samples[0];
    if (editable) {
        if (sampleMode) {
            if (![[specimen string] isEqual:text]) [specimen setString:text];
            NSFont *font=[face appKitFontOfSize:[slider intValue]];
            if (![[specimen font] isEqual:font]) [specimen setFont:font];
            NSColor *ink=LMRawColor(p.ink);
            if (![[specimen textColor] isEqual:ink]) [specimen setTextColor:ink];
            NSTextAlignment alignment=rtl ? NSRightTextAlignment : NSLeftTextAlignment;
            if ([specimen alignment]!=alignment) [specimen setAlignment:alignment];
            NSTextContainer *container=[specimen textContainer];
            [container setContainerSize:NSMakeSize(w,100000)];
            NSLayoutManager *layout=[specimen layoutManager];
            [layout ensureLayoutForTextContainer:container];
            CGFloat height=ceil(NSHeight([layout usedRectForTextContainer:container]))+LMSpace1;
            put(specimen,NSMakeRect(x,y,w,height));
            y+=height+LMSpace5;
            CGFloat offset = w >= 560 ? 164 : 0;
            if (offset) {
                [self line:@"Ag" font:[face appKitFontOfSize:96] color:p.accentText
                    at:NSMakeRect(x,y,offset,0) wrap:NO slot:&usedLines];
            }
            y = [self line:@"Character set" font:small color:p.accentText at:NSMakeRect(x+offset,y,w-offset,0) wrap:NO slot:&usedLines]+gap;
            for (NSString *s in [NSArray arrayWithObjects:@"ABCDEFGHIJKLMNOPQRSTUVWXYZ",
                @"abcdefghijklmnopqrstuvwxyz",@"0123456789    ! ? @ # $ % & * ( ) — – … « »",nil])
                y = [self line:s font:[face appKitFontOfSize:20] color:p.ink at:NSMakeRect(x+offset,y,w-offset,0) wrap:YES slot:&usedLines];
            y+=LMSpace4;
            y = [self line:@"Sizes" font:small color:p.accentText at:NSMakeRect(x,y,w,0) wrap:NO slot:&usedLines]+gap;
        }
        int points[] = {24,16,12,11,13,16,20,26,34,44,56};
        for (int i=sampleMode ? 0 : 3;i<(sampleMode ? 3 : 11);i++) {
            CGFloat lead = 58*scale, lineH = MAX(LMTypeLabelHeight*scale,ceil(points[i]*1.35));
            [self line:[NSString stringWithFormat:@"%d pt",points[i]] font:small color:p.mutedStrong
                at:NSMakeRect(x,y+MAX(0,(lineH-LMTypeLabelHeight*scale)/2),lead,0) wrap:NO slot:&usedLines];
            y = [self line:text font:[face appKitFontOfSize:points[i]] color:p.ink
                at:NSMakeRect(x+lead,y,w-lead,lineH) wrap:NO slot:&usedLines]+gap;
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
            [self trimLinesFrom:usedLines];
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
                at:NSMakeRect(x,y,tight ? ctrlW : lead,0) wrap:NO slot:&usedLines];
            y = [self line:[value length] ? value : @"—" font:LMFont(LMTypeLabelSize*scale,NO) color:p.ink
                at:NSMakeRect(x+lead,tight ? end : y,ctrlW-lead,0) wrap:YES slot:&usedLines]+gap;
        }
    }
    [self trimLinesFrom:usedLines];
    [stage setFrameSize:NSMakeSize(viewport.width,MAX(viewport.height,y+inset))];
    [stage setNeedsDisplay:YES];
}
@end
