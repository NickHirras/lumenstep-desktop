// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNConnections.h"
#import "../kit/LumenBar.h"
#import "../kit/LumenIcons.h"
#import "../kit/LumenLayout.h"
#import "../kit/LumenRowList.h"
#import "../kit/LumenScroll.h"

@interface NSObject (LNConnectionActions)
- (void)followConnection:(NSDictionary *)connection;
- (void)placeLink:(id)sender;
@end

enum { Backlinks, Outgoing, Related, GroupCount };
static NSString *const groupNames[] = {@"Backlinks", @"Outgoing links", @"Related notes"};
static NSString *const groupKeys[] = {@"incoming", @"outgoing", @"related"};

typedef struct {
    NSRange rows;
    NSUInteger visibleNodes;
    NSRect first, overflow;
} LNBranch;

// Navigation uses one accessible collection even when the first few results
// fan out into columns. Each destination is reachable exactly once per group.
@interface LNConnectionMap : LMRowList {
    id owner;
    NSString *title;
    NSArray *results, *unresolved;
    LNBranch groups[GroupCount];
    NSRect current, footer;
    CGFloat scale, stride, labelH;
    BOOL wide, rtl;
}
- (id)initWithTitle:(NSString *)name connections:(NSDictionary *)snapshot owner:(id)delegate;
- (void)fit:(NSRect)frame scale:(CGFloat)s;
@end

@implementation LNConnectionMap
- (id)initWithTitle:(NSString *)name connections:(NSDictionary *)snapshot owner:(id)delegate {
    if ((self = [super initWithFrame:NSZeroRect])) {
        owner = delegate;
        title = [name copy];
        unresolved = [[snapshot objectForKey:@"unresolved"] copy];
        NSMutableArray *keys = [NSMutableArray array], *rows = [NSMutableArray array];
        for (int g = 0; g < GroupCount; g++) {
            NSArray *items = [snapshot objectForKey:groupKeys[g]];
            groups[g].rows = NSMakeRange([rows count], [items count]);
            for (NSDictionary *item in items) {
                [rows addObject:item];
                [keys addObject:[NSString stringWithFormat:@"%@/%@",groupKeys[g],[item objectForKey:@"id"]]];
            }
        }
        results = [rows copy];
        [self setTracksHoveredRow:YES];
        [self publishRows:keys selected:[keys firstObject]];
    }
    return self;
}
- (void)dealloc {
    [results release]; [unresolved release]; [title release];
    [super dealloc];
}
- (NSString *)accessibilityLabel {
    NSString *name = [@"Connections for " stringByAppendingString:title];
    if (![results count]) name = [name stringByAppendingString:@", no connections yet"];
    if ([unresolved count])
        name = [name stringByAppendingFormat:@", unresolved links, %@",[unresolved componentsJoinedByString:@", "]];
    return name;
}
- (NSString *)findTitleForRow:(NSUInteger)i { return i < [results count] ? [[results objectAtIndex:i] objectForKey:@"title"] : nil; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [results count]) return nil;
    NSDictionary *item = [results objectAtIndex:i];
    int g = i < groups[Outgoing].rows.location ? Backlinks : i < groups[Related].rows.location ? Outgoing : Related;
    return [NSString stringWithFormat:@"%@, %@, %@",groupNames[g],[item objectForKey:@"title"],[item objectForKey:@"reason"]];
}
- (BOOL)selectRow:(NSUInteger)i {
    if (i != NSNotFound && i >= [results count]) return NO;
    [self publishRows:[rowSelection keys] selected:i == NSNotFound ? nil : [[rowSelection keys] objectAtIndex:i]];
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i {
    if (i >= [results count]) return NO;
    [owner followConnection:[[[results objectAtIndex:i] retain] autorelease]];
    return YES;
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    for (NSUInteger i = 0; i < [results count]; i++)
        if (NSPointInRect(p,[self rectForRow:i])) { [self activateRow:i]; return; }
}
- (void)keyDown:(NSEvent *)event {
    if ([self findByTyping:event]) return;
    NSString *key = [event charactersIgnoringModifiers];
    unichar c = [key length] == 1 ? [key characterAtIndex:0] : 0;
    if (c == NSPageUpFunctionKey || c == NSPageDownFunctionKey) {
        NSRect r = [self visibleRect];
        CGFloat delta = NSHeight(r)*LMScrollPageFraction*(c == NSPageUpFunctionKey ? -1 : 1);
        [self scrollPoint:NSMakePoint(0,NSMinY(r)+delta)];
    } else if (wide && (c == NSLeftArrowFunctionKey || c == NSRightArrowFunctionKey)) {
        NSUInteger i = [self focusedRow], next = NSNotFound;
        BOOL forward = (c == NSRightArrowFunctionKey) != rtl;
        LNBranch side = groups[forward ? Backlinks : Outgoing], other = groups[forward ? Outgoing : Backlinks];
        NSRange across = NSMakeRange(side.rows.location,side.visibleNodes);
        NSRange related = NSMakeRange(groups[Related].rows.location,groups[Related].visibleNodes);
        if (NSLocationInRange(i,across) && other.visibleNodes)
            next = other.rows.location+MIN(i-side.rows.location,other.visibleNodes-1);
        else if (NSLocationInRange(i,related)) {
            next = i+(forward ? 1 : -1);
            if (!NSLocationInRange(next,related)) return;
        }
        if ([self lumenAccessibilityFocusAtIndex:next]) [self selectRow:next];
    } else if ([key isEqual:@" "]) {
        if (![event isARepeat]) [self activateRow:[self focusedRow]];
    } else [super keyDown:event];
}

// Work in logical coordinates. Mirror the cards and the edges together.
- (NSRect)rectForRow:(NSUInteger)i {
    for (int g = 0; g < GroupCount; g++) {
        LNBranch b = groups[g];
        if (!NSLocationInRange(i,b.rows)) continue;
        NSUInteger j = i - b.rows.location;
        NSRect r = b.first;
        if (j >= b.visibleNodes) r = NSOffsetRect(b.overflow,0,stride*(j-b.visibleNodes));
        else if (wide && g == Related) r.origin.x += j*(NSWidth(r)+LMSpace3);
        else r.origin.y += j*stride;
        return LMLogicalRect([self bounds],r,rtl);
    }
    return NSZeroRect;
}
- (CGFloat)layoutForWidth:(CGFloat)width {
    CGFloat gap = LMSpace10, pad = width < LMSizeSheet ? LMSpace3 : LMSpace6;
    CGFloat w = MIN(width-2*pad,3*LMSizeWidgetMedium*scale+2*gap);
    CGFloat x = floor((width-w)/2), y = pad;
    NSUInteger sides = !!groups[Backlinks].rows.length + !!groups[Outgoing].rows.length;
    wide = w >= (sides+1)*LMSizeTabMax*scale + sides*gap && w >= LMSizePrintSplitMin*scale;
    labelH = ceil(LMTypeLabelHeight*scale)+LMSpace2;
    CGFloat h = ceil(LMSizePlateRowDetail*scale);
    stride = h+LMSpace3;
    for (int g = 0; g < GroupCount; g++)
        groups[g].visibleNodes = wide ? MIN(3,groups[g].rows.length) : groups[g].rows.length;

    if (wide) {
        CGFloat col = floor((w-sides*gap)/(1+sides));
        NSUInteger depth = MAX(1,MAX(groups[Backlinks].visibleNodes,groups[Outgoing].visibleNodes));
        CGFloat centerY = y+(sides ? labelH : 0)+(depth*stride-LMSpace3)/2;
        CGFloat centerW = sides ? col : MIN(w,LMSizeWidgetMedium*scale);
        CGFloat centerX = !sides ? (width-centerW)/2 : groups[Backlinks].rows.length ? x+col+gap : x;
        current = NSMakeRect(centerX,centerY-h/2,centerW,h);
        for (int g = Backlinks; g <= Outgoing; g++) {
            CGFloat span = groups[g].visibleNodes*stride-LMSpace3;
            groups[g].first = NSMakeRect(g == Backlinks ? x : x+w-col, centerY-span/2, col,h);
        }
        y = centerY+(depth*stride-LMSpace3)/2;
        NSUInteger n = groups[Related].visibleNodes;
        if (n) {
            CGFloat node = MIN(LMSizeWidgetMedium*scale,floor((w-(n-1)*LMSpace3)/n));
            CGFloat lead = floor((width-n*node-(n-1)*LMSpace3)/2);
            groups[Related].first = NSMakeRect(lead,y+LMSpace10+labelH,node,h);
            y = NSMaxY(groups[Related].first);
        }
    } else {
        current = NSMakeRect(x,y,w,h);
        y += h;
        for (int g = 0; g < GroupCount; g++) {
            if (!groups[g].rows.length) continue;
            groups[g].first = NSMakeRect(x+LMSpace7,y+LMSpace5+labelH,w-LMSpace7,h);
            y = NSMinY(groups[g].first)+groups[g].rows.length*stride-LMSpace3;
        }
    }
    CGFloat listW = MIN(w,LMSizeFileSheet*scale), lead = floor((width-listW)/2);
    for (int g = 0; g < GroupCount; g++) {
        NSUInteger more = groups[g].rows.length-groups[g].visibleNodes;
        if (!more) continue;
        groups[g].overflow = NSMakeRect(lead,y+LMSpace6+labelH,listW,h);
        y = NSMinY(groups[g].overflow)+more*stride-LMSpace3;
    }
    footer = NSMakeRect(lead,y+LMSpace6,listW,labelH);
    if (![results count]) footer = NSMakeRect(NSMinX(current),y+LMSpace6,NSWidth(current),labelH);
    if ([unresolved count] || ![results count]) y = NSMaxY(footer)+MAX(1,[unresolved count])*labelH;
    return ceil(y+pad);
}
- (void)fit:(NSRect)frame scale:(CGFloat)s {
    NSUInteger focused = [self focusedRow];
    BOOL keepVisible = focused != NSNotFound && NSIntersectsRect([self visibleRect],[self rectForRow:focused]);
    scale = s;
    rtl = LMViewIsRTL(self);
    LMScrollView *scroll = (LMScrollView *)[self enclosingScrollView];
    [scroll setScrollTextScale:s];
    [scroll setFrame:frame];
    for (int pass = 0; pass < 2; pass++) {
        NSSize size = [scroll contentSize];
        CGFloat height = [self layoutForWidth:size.width];
        CGFloat inset = floor(MAX(0,size.height-height)/3);
        current.origin.y += inset;
        footer.origin.y += inset;
        for (int g = 0; g < GroupCount; g++) {
            groups[g].first.origin.y += inset;
            groups[g].overflow.origin.y += inset;
        }
        size.height = MAX(size.height,height);
        [self setFrameSize:size];
        if (size.width == [scroll contentSize].width) break;
    }
    if (keepVisible) [self scrollRectToVisible:[self rectForRow:focused]];
    [self setNeedsDisplay:YES];
}

// Solid arrows point at the destination. Suggestions never carry an arrow.
- (void)drawEdge:(int)g toNode:(NSRect)node {
    CGFloat dir = rtl ? -1 : 1;
    NSRect home = LMLogicalRect([self bounds],current,rtl);
    NSPoint end = NSMakePoint(rtl ? NSMaxX(node) : NSMinX(node),NSMidY(node));
    NSBezierPath *edge = [NSBezierPath bezierPath];
    if (!wide) {
        CGFloat trunk = end.x-dir*LMSpace5;
        [edge moveToPoint:NSMakePoint(trunk,end.y-LMSpace2)];
        [edge curveToPoint:NSMakePoint(trunk+dir*LMSpace2,end.y)
             controlPoint1:NSMakePoint(trunk,end.y) controlPoint2:NSMakePoint(trunk,end.y)];
        [edge lineToPoint:end];
    } else if (g == Related) {
        NSPoint start = NSMakePoint(NSMidX(home),NSMaxY(home));
        end = NSMakePoint(NSMidX(node),NSMinY(node));
        CGFloat fork = end.y-labelH-LMSpace7;
        start.y = fork-LMSpace6;
        [edge moveToPoint:start];
        [edge curveToPoint:end controlPoint1:NSMakePoint(start.x,fork) controlPoint2:NSMakePoint(end.x,fork)];
    } else {
        NSPoint start = NSMakePoint(rtl ? NSMinX(home) : NSMaxX(home),NSMidY(home));
        if (g == Backlinks) {
            start = NSMakePoint(rtl ? NSMinX(node) : NSMaxX(node),NSMidY(node));
            end = NSMakePoint(rtl ? NSMaxX(home) : NSMinX(home),NSMidY(home));
        }
        CGFloat middle = (start.x+end.x)/2;
        [edge moveToPoint:start];
        [edge curveToPoint:end controlPoint1:NSMakePoint(middle,start.y) controlPoint2:NSMakePoint(middle,end.y)];
    }
    if (g == Related) {
        CGFloat dash[] = {LMSpace1,LMSpace1};
        [edge setLineDash:dash count:2 phase:0];
        [LMColorMuted() setStroke];
    } else {
        if (!wide && g == Backlinks) { end.x -= dir*LMSpace3; dir *= -1; }
        [edge moveToPoint:NSMakePoint(end.x-dir*LMSpace2,end.y-LMSpace1)];
        [edge lineToPoint:end];
        [edge lineToPoint:NSMakePoint(end.x-dir*LMSpace2,end.y+LMSpace1)];
        [LMColorAccentText() setStroke];
    }
    [edge setLineWidth:LMStrokeIcon];
    [edge stroke];
}
- (void)drawCard:(NSRect)r index:(NSUInteger)i {
    BOOL home = i == NSNotFound;
    NSDictionary *item = home ? nil : [results objectAtIndex:i];
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:r xRadius:LMRadiusPlate yRadius:LMRadiusPlate];
    [(home ? LMColorAccentSoft() : LMColorSurfaceBg()) setFill];
    [plate fill];
    [(home ? LMColorAccentText() : LMColorBorder()) setStroke];
    [plate stroke];
    if (!home) [self drawSelectionForRow:i inRect:NSInsetRect(r,LMStrokeFocusGap,LMStrokeFocusGap)];
    CGFloat inset = LMSpace4;
    if (home && NSWidth(r) > LMSizeTabMax*scale) {
        NSRect icon = NSMakeRect(NSMinX(r)+inset,NSMidY(r)-LMSizeIcon/2,LMSizeIcon,LMSizeIcon);
        LMDrawIcon(LMIconDocument,LMLogicalRect(r,icon,rtl),LMColorAccentText(),rtl);
        inset += LMSizeIcon+LMSpace3;
    }
    CGFloat top = LMTypeCardTitleHeight*scale, bottom = LMTypeLabelHeight*scale;
    NSRect line = NSMakeRect(NSMinX(r)+inset,floor(NSMidY(r)-(top+bottom)/2),NSWidth(r)-inset-LMSpace3,top);
    line = LMLogicalRect(r,line,rtl);
    LMDrawLabel(home ? title : [item objectForKey:@"title"],line,LMFont(LMTypeCardTitleSize*scale,YES),LMColorInk());
    line.origin.y += top;
    line.size.height = bottom;
    LMDrawLabel(home ? @"Current note" : [item objectForKey:@"reason"],line,LMFont(LMTypeLabelSize*scale,NO),
                home ? LMColorAccentText() : LMColorMuted());
}
- (void)drawRect:(NSRect)dirty {
    [LMColorWindowBg() setFill]; NSRectFill(dirty);
    NSFont *font = LMFont(LMTypeLabelSize*scale,YES);
    CGFloat trunkY = NSMaxY(current);
    for (int g = 0; g < GroupCount; g++) {
        LNBranch b = groups[g];
        if (!b.visibleNodes) continue;
        if (!wide || g == Related) {
            CGFloat x = wide ? NSMidX(current) : NSMinX(current)+LMSpace3;
            if (rtl) x = NSWidth([self bounds])-x;
            CGFloat end = wide ? NSMinY(b.first)-labelH-LMSpace7-LMSpace6 :
                NSMidY(b.first)+(b.visibleNodes-1)*stride-LMSpace2;
            NSBezierPath *trunk = [NSBezierPath bezierPath];
            [trunk moveToPoint:NSMakePoint(x,trunkY)];
            [trunk lineToPoint:NSMakePoint(x,end)];
            if (g == Related) {
                CGFloat dash[] = {LMSpace1,LMSpace1};
                [trunk setLineDash:dash count:2 phase:0];
                [LMColorMuted() setStroke];
            } else [LMColorAccentText() setStroke];
            [trunk setLineWidth:LMStrokeIcon];
            [trunk stroke];
            trunkY = end;
        }
        for (NSUInteger j = 0; j < b.visibleNodes; j++) {
            NSRect node = [self rectForRow:b.rows.location+j];
            if (wide || NSIntersectsRect(dirty,NSInsetRect(node,-LMSpace7,0)))
                [self drawEdge:g toNode:node];
        }
    }
    [self drawCard:LMLogicalRect([self bounds],current,rtl) index:NSNotFound];
    for (int g = 0; g < GroupCount; g++) {
        LNBranch b = groups[g];
        if (!b.rows.length) continue;
        NSRect label = [self rectForRow:b.rows.location];
        label.origin.y -= labelH;
        label.size.height = labelH;
        if (wide && g == Related) {
            CGFloat w = ceil([font widthOfString:groupNames[g]])+LMSpace2;
            label.size.width = w; label.origin.x = floor((NSWidth([self bounds])-w)/2);
            [LMColorWindowBg() setFill]; NSRectFill(NSInsetRect(label,-LMSpace1,0));
        }
        LMDrawLabel(groupNames[g],label,font,LMColorMuted());
        if (b.rows.length > b.visibleNodes) {
            label = LMLogicalRect([self bounds],b.overflow,rtl);
            label.origin.y -= labelH;
            label.size.height = labelH;
            LMDrawLabel([@"More " stringByAppendingString:[groupNames[g] lowercaseString]],label,font,LMColorMuted());
        }
        for (NSUInteger i = b.rows.location; i < NSMaxRange(b.rows); i++) {
            NSRect r = [self rectForRow:i];
            if (NSIntersectsRect(dirty,NSInsetRect(r,-LMStrokeFocus,-LMStrokeFocus))) [self drawCard:r index:i];
        }
    }
    if ([unresolved count]) {
        LMDrawLabel(@"Unresolved links",footer,font,LMColorMuted());
        NSRect line = footer;
        for (NSString *text in unresolved) {
            line.origin.y += labelH;
            if (NSIntersectsRect(dirty,line))
                LMDrawLabel([NSString stringWithFormat:@"[[%@]]",text],line,LMFont(LMTypeLabelSize*scale,NO),LMColorInk());
        }
    } else if (![results count]) {
        LMDrawLabel(@"No connections yet",footer,font,LMColorInk());
        LMDrawLabel(@"Link with [[title]].",NSOffsetRect(footer,0,labelH),
                    LMFont(LMTypeLabelSize*scale,NO),LMColorMuted());
    }
}
@end

@interface LNConnectionsView (Presentation)
- (void)present:(NSString *)title connections:(NSDictionary *)snapshot owner:(id)delegate;
@end

@implementation LNConnectionsView
+ (instancetype)showIn:(NSView *)parent title:(NSString *)title connections:(NSDictionary *)snapshot owner:(id)owner {
    NSRect frame = [parent bounds];
    if (LMHeaderClass()) {
        frame.size.height -= LMSizeHeader;
        if ([parent isFlipped]) frame.origin.y += LMSizeHeader;
    }
    LNConnectionsView *view = [[[self alloc] initWithFrame:frame] autorelease];
    [view setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    [parent addSubview:view];
    [view present:title connections:snapshot owner:owner];
    return view;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [super dealloc];
}
- (void)closeMap:(id)sender { [owner followConnection:nil]; }
- (void)cancelOperation:(id)sender { [self closeMap:sender]; }
- (void)placeLink:(id)sender { [owner placeLink:nil]; }
- (void)keyDown:(NSEvent *)event {
    if ([[event charactersIgnoringModifiers] isEqual:@"\033"]) [self closeMap:nil];
    else [super keyDown:event];
}
- (NSFont *)headingFont {
    return LMFont((NSWidth([self bounds]) < LMSizeTabMax*scale ? LMTypeCardTitleSize : LMTypeHeadingSize)*scale,YES);
}
- (void)arrange {
    BOOL rtl = LMViewIsRTL(self);
    NSRect bounds = [self bounds];
    CGFloat w = NSWidth(bounds), inset = w < LMSizeSheet ? LMSpace1 : LMSpace2;
    CGFloat h = MAX(LMSizeTouchTarget,ceil(LMSizeControl*scale));
    [back setTitle:@"Done"];
    [place setTitle:@"Place Link…"];
    CGFloat left = MAX(h,[back fittingSize].width), right = MAX(h,[place fittingSize].width);
    NSDictionary *face = [NSDictionary dictionaryWithObject:[self headingFont] forKey:NSFontAttributeName];
    CGFloat desired = ceil([@"Connections" sizeWithAttributes:face].width);
    if (left+right+desired+4*inset>w) { [back setTitle:@""]; left = LMSizeTouchTarget; }
    if (left+right+desired+4*inset>w) { [place setTitle:@""]; h = right = LMSizeTouchTarget; }
    CGFloat bar = h+2*inset, backH = MIN(left,h);
    [back setFrame:LMLogicalRect(bounds,NSMakeRect(inset,floor((bar-backH)/2),left,backH),rtl)];
    [place setFrame:LMLogicalRect(bounds,NSMakeRect(w-inset-right,inset,right,h),rtl)];
    CGFloat textH = ceil(LMTypeHeadingHeight*scale);
    CGFloat textW = MIN(desired,w-left-right-4*inset);
    CGFloat start = MIN(w-right-2*inset-textW,MAX(left+2*inset,floor((w-textW)/2)));
    heading = LMLogicalRect(bounds,NSMakeRect(start,floor((bar-textH)/2),textW,textH),rtl);
    [map fit:NSMakeRect(0,bar,w,MAX(1,NSHeight(bounds)-bar)) scale:scale];
    [self setNeedsDisplay:YES];
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [super resizeSubviewsWithOldSize:old];
    if (map) [self arrange];
}
- (void)appearance:(NSNotification *)notification {
    scale = MAX(1,MIN(2,[[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]));
    [back configure:@"Done" label:@"Done" selected:NO palette:LMPaletteCurrent()];
    [place configure:@"Place Link…" label:@"Place Link…" selected:NO palette:LMPaletteCurrent()];
    [back setIcon:LMIconBack];
    [place setIcon:LMIconPlus];
    [place setTonal:YES];
    [back setFont:LMFont(LMTypeActionSize*scale,NO)];
    [place setFont:LMFont(LMTypeActionSize*scale,NO)];
    [self arrange];
}
- (void)present:(NSString *)title connections:(NSDictionary *)snapshot owner:(id)delegate {
    owner = delegate;
    back = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    place = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [back setTarget:self]; [back setAction:@selector(closeMap:)];
    [place setTarget:self]; [place setAction:@selector(placeLink:)];
    [self addSubview:back]; [self addSubview:place];
    map = [[[LNConnectionMap alloc] initWithTitle:title connections:snapshot owner:owner] autorelease];
    LMScrollView *scroll = [[[LMScrollView alloc] initWithFrame:[self bounds]] autorelease];
    [scroll setBorderType:NSNoBorder];
    [scroll setDrawsBackground:NO];
    [scroll setHasVerticalScroller:YES];
    [scroll setAutohidesScrollers:YES];
    [scroll setDocumentView:map];
    [self addSubview:scroll];
    [back setNextKeyView:place]; [place setNextKeyView:map]; [map setNextKeyView:back];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appearance:)
        name:LMAppearanceDidChangeNotification object:nil];
    [self appearance:nil];
    [[self window] makeFirstResponder:[[map lumenAccessibilityItemIDs] count] ? (NSView *)map : (NSView *)place];
}
- (void)drawRect:(NSRect)dirty {
    [LMColorWindowBg() setFill]; NSRectFill(dirty);
    LMDrawLabel(@"Connections",heading,[self headingFont],LMColorInk());
    [LMColorBorder() setFill];
    NSRectFill(NSMakeRect(0,NSMinY([[map enclosingScrollView] frame])-LMStrokeRule,NSWidth([self bounds]),LMStrokeRule));
}
@end
