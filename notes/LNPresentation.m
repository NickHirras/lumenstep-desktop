// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNPresentation.h"
#import "LNCanvas.h"
#import "LNArtboard.h"
#import "LNPages.h"
#import "LNExport.h"
#import "../kit/LumenFloating.h"
#import "../kit/LumenFormats.h"

// Keep the ordinary canvas renderer and its accessibility descriptions.
// Pointer and keyboard input belongs to the stage, never to a drawing tool.
@interface LNSlideCanvas : LNCanvas
@end
@implementation LNSlideCanvas
- (NSView *)hitTest:(NSPoint)point { return nil; }
- (BOOL)acceptsFirstResponder { return NO; }
- (void)drawRect:(NSRect)dirty {
    if (![self pageCount]) { [super drawRect:dirty]; return; }
    [LMColorFieldBg() setFill];
    NSRectFill(dirty);
    NSRect page = LNPageRect([self currentPage]);
    NSRect visible = [self visiblePaperRect];
    if (NSIsEmptyRect(visible)) return;
    CGFloat scale = NSWidth([self bounds])/NSWidth(visible);
    NSRect sheet = NSMakeRect((NSMinX(page)-NSMinX(visible))*scale,
        (NSMinY(page)-NSMinY(visible))*scale,NSWidth(page)*scale,NSHeight(page)*scale);
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(sheet);
    [super drawRect:NSIntersectionRect(dirty,sheet)];
    [NSGraphicsContext restoreGraphicsState];
}
@end

static NSComparisonResult readingOrder(id a, id b, void *context) {
    NSRect first = LNFrame(a), second = LNFrame(b);
    if (NSMinY(first)!=NSMinY(second)) return NSMinY(first)<NSMinY(second) ? NSOrderedAscending : NSOrderedDescending;
    if (NSMinX(first)==NSMinX(second)) return NSOrderedSame;
    return NSMinX(first)<NSMinX(second) ? NSOrderedAscending : NSOrderedDescending;
}

// A freeform board starts with an overview. Each outer group is a section.
// Without groups, use the bands of writing separated by a generous blank
// space. Derive membership in reading order, then restore paint order.
static NSArray *boardSections(NSArray *artwork) {
    NSMutableArray *slides = [NSMutableArray arrayWithObject:artwork];
    NSMutableDictionary *groups = [NSMutableDictionary dictionary];
    NSArray *ordered = [artwork sortedArrayUsingFunction:readingOrder context:NULL];
    for (NSDictionary *item in ordered) {
        NSString *group = LNOuterGroup(item);
        if (!group || [groups objectForKey:group]) continue;
        NSMutableArray *members = [NSMutableArray array];
        [groups setObject:members forKey:group];
        [slides addObject:members];
    }
    if ([groups count]) {
        for (NSDictionary *item in artwork) {
            NSString *group = LNOuterGroup(item);
            if (group) [[groups objectForKey:group] addObject:item];
        }
    } else {
        CGFloat bottom = -CGFLOAT_MAX;
        NSMutableArray *band = nil;
        for (NSDictionary *item in ordered) {
            NSRect frame = LNFrame(item);
            if (!band || NSMinY(frame)>bottom+2*LNPageMargin) {
                band = [NSMutableArray array];
                [slides addObject:band];
            }
            [groups setObject:band forKey:LNKey(item)];
            bottom = MAX(bottom,NSMaxY(frame));
        }
        for (NSDictionary *item in artwork) [[groups objectForKey:LNKey(item)] addObject:item];
    }
    if ([slides count]==2 && [[slides lastObject] count]==[artwork count]) [slides removeLastObject];
    return slides;
}

@interface LNPresentation ()
- (void)configure:(NSDictionary *)note page:(NSUInteger)page;
- (NSString *)accessibilityLabel;
@end

@implementation LNPresentation
+ (LNPresentation *)activeInView:(NSView *)host {
    for (id view in [[host superview] subviews])
        if ([view isKindOfClass:self] && ((LNPresentation *)view)->editorHost==host) return view;
    return nil;
}
+ (void)presentNote:(NSDictionary *)note inView:(NSView *)host page:(NSUInteger)page {
    if (!note || ![host window] || [host isHidden] || [self activeInView:host]) return;
    LNPresentation *stage = [[[self alloc] initWithFrame:[host frame]] autorelease];
    stage->editorHost = [host retain];
    stage->returnFocus = [[[host window] firstResponder] retain];
    [stage setAutoresizingMask:[host autoresizingMask]];
    [[host superview] addSubview:stage];
    [stage configure:note page:page];
    [[host window] makeFirstResponder:stage];
    [host setHidden:YES];
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [returnFocus release];
    [editorHost release];
    [sections release];
    [book release];
    [paper release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (NSUInteger)currentSlide { return current; }
- (NSUInteger)slideCount { return total; }
- (void)close {
    if (![self superview]) return;
    [editorHost setHidden:NO];
    [[self window] makeFirstResponder:returnFocus];
    [[self retain] autorelease];
    [self removeFromSuperview];
}
- (void)cancelOperation:(id)sender { [self close]; }
- (NSDictionary *)counterAttributes {
    CGFloat scale = MAX(1,MIN(2,[[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]));
    return [NSDictionary dictionaryWithObjectsAndKeys:LMFont(LMTypeLabelSize*scale,NO),
        NSFontAttributeName,LMColorMuted(),NSForegroundColorAttributeName,nil];
}
- (void)arrange {
    NSRect bounds = [self bounds];
    [controls placeInBounds:bounds inset:LMSpace4];
    NSRect bar = [controls frame];
    CGFloat height = NSMinY(bar);
    // Reserve enough space for the last slide so the controls stay put.
    NSString *last = LMFormatInteger(total);
    NSSize size = LMMeasureTabularString([NSString stringWithFormat:@"%@ / %@",last,last],[self counterAttributes]);
    counter = NSMakeRect(LMSpace4,floor(NSMidY(bar)-size.height/2),ceil(size.width),ceil(size.height));
    if (NSMaxX(counter)+LMSpace2>NSMinX(bar)) {
        bar.origin.x = NSMaxX(bounds)-NSWidth(bar)-LMSpace4;
        if (NSMaxX(counter)+LMSpace2<=NSMinX(bar)) {
            [controls setFrame:LMLogicalRect(bounds,bar,LMViewIsRTL(self))];
        } else {
            counter.origin = NSMakePoint(floor(NSMidX(bounds)-size.width/2),height-LMSpace2-NSHeight(counter));
            height = NSMinY(counter);
        }
    }
    [canvas setFrame:NSMakeRect(0,0,NSWidth(bounds),MAX(1,height))];
    [self setNeedsDisplay:YES];
}
- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [super resizeSubviewsWithOldSize:oldSize];
    [self arrange];
}
- (void)showSlide:(NSUInteger)number {
    current = MAX((NSUInteger)1,MIN(number,total));
    if (sections) {
        [canvas showObjects:[sections objectAtIndex:current-1] paper:paper];
        [canvas zoomToFit:nil];
    } else {
        NSMutableArray *items = [NSMutableArray array];
        NSRect sheet = LNPageRect(current);
        for (NSDictionary *item in book)
            if (LNArtworkTouchesSheet(item,sheet)) [items addObject:item];
        [canvas showObjects:items paper:paper];
        [canvas goToPage:current];
    }
    [back setEnabled:current>1];
    [forward setEnabled:current<total];
    [controls setBarLabel:[self accessibilityLabel]];
    [self setNeedsDisplay:YES];
}
- (void)pressed:(id)sender {
    if (sender==exitButton) { [self close]; return; }
    [self showSlide:sender==back ? current-1 : current+1];
    [[self window] makeFirstResponder:self];
}
- (void)configure:(NSDictionary *)note page:(NSUInteger)page {
    paper = [[note objectForKey:@"paper"] copy];
    canvas = [[[LNSlideCanvas alloc] initWithFrame:[self bounds]] autorelease];
    [canvas setReadOnly:YES];
    [canvas unregisterDraggedTypes];
    [canvas setLayers:[note objectForKey:@"layers"] active:[note objectForKey:@"activeLayer"]];
    [self addSubview:canvas];
    NSArray *artwork = LNVisibleArtwork(note);
    if (LNNotebook(paper)) {
        book = [artwork copy];
        total = LNPageCount(book,[[note objectForKey:@"pages"] unsignedIntegerValue]);
        [canvas setMinimumPages:total];
    } else {
        sections = [boardSections(artwork) copy];
        total = [sections count];
        page = 1;
    }
    controls = [[[LMFloatingBar alloc] initWithFrame:NSZeroRect] autorelease];
    [self addSubview:controls];
    [controls setTouchTargets:YES];
    back = [controls addItemWithTitle:@"" icon:LMIconBack command:@"Previous slide" target:self action:@selector(pressed:)];
    forward = [controls addItemWithTitle:@"" icon:LMIconForward command:@"Next slide" target:self action:@selector(pressed:)];
    [controls addSeparator];
    exitButton = [controls addItemWithTitle:@"" icon:LMIconClose command:@"Exit presentation" target:self action:@selector(pressed:)];
    [self setNextKeyView:back];
    [back setNextKeyView:forward];
    [forward setNextKeyView:exitButton];
    [exitButton setNextKeyView:self];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appearanceChanged:)
        name:LMAppearanceDidChangeNotification object:nil];
    [self arrange];
    [self showSlide:page];
}
- (void)appearanceChanged:(NSNotification *)notification {
    [self arrange];
    [canvas setNeedsDisplay:YES];
}
- (NSString *)accessibilityLabel {
    return [NSString stringWithFormat:@"Slide %@ of %@",LMFormatInteger(current),LMFormatInteger(total)];
}
- (void)drawRect:(NSRect)dirty {
    [(sections ? LMRawColor(LMPaletteCurrent().canvas) : LMColorFieldBg()) setFill];
    NSRectFill(dirty);
    NSString *count = [NSString stringWithFormat:@"%@ / %@",LMFormatInteger(current),LMFormatInteger(total)];
    NSDictionary *attrs = [self counterAttributes];
    NSRect label = counter;
    label.size = LMMeasureTabularString(count,attrs);
    LMDrawTabularString(count,LMLogicalRect([self bounds],label,LMViewIsRTL(self)).origin,attrs);
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if (NSPointInRect(p,[canvas frame])) [self pressed:forward];
}
- (void)keyDown:(NSEvent *)event {
    NSString *key = [event charactersIgnoringModifiers];
    if ([event modifierFlags] & (NSCommandKeyMask|NSControlKeyMask|NSAlternateKeyMask) || ![key length]) {
        [super keyDown:event];
        return;
    }
    switch ([key characterAtIndex:0]) {
        case 27: [self close]; break;
        case NSHomeFunctionKey: [self showSlide:1]; break;
        case NSEndFunctionKey: [self showSlide:total]; break;
        case NSLeftArrowFunctionKey: [self pressed:LMViewIsRTL(self) ? forward : back]; break;
        case NSRightArrowFunctionKey: [self pressed:LMViewIsRTL(self) ? back : forward]; break;
        case NSUpArrowFunctionKey: case NSPageUpFunctionKey: [self pressed:back]; break;
        case NSDownArrowFunctionKey: case NSPageDownFunctionKey: case ' ': [self pressed:forward]; break;
        default: [super keyDown:event];
    }
}
@end
