// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenNavigation.h"
#import "LNWorkspace.h"
#import "LNCollections.h"
#import "LNCanvas.h"
#import "../kit/LumenMenu.h"
#import "../kit/LumenFloating.inc"
#import "../kit/LumenFormats.h"
#import "../kit/LumenPaneDivider.inc"
#import "../kit/LumenScroll.inc"
#import "../kit/LumenForm.inc"
#import "../kit/LumenOpen.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"

@interface NSObject (LNWorkspaceActions)
- (NSMenu *)studioMenu;
- (void)workspaceAction:(NSString *)action value:(NSString *)value;
@end

@interface LNWorkspace (Navigation)
- (void)choose:(NSString *)key from:(LNRows *)rows enter:(BOOL)enter;
- (BOOL)singlePage;
- (NSArray *)navigationListKey;
- (NSArray *)navigationDetailKey;
- (void)appearance:(NSNotification *)note;
- (void)arrange;
- (void)refreshList;
- (void)pressed:(LMBarButton *)sender;
- (NSInteger)currentTip;
- (void)dismissInk;
- (void)pickInk:(LMBarButton *)sender;
- (void)pickRadial:(LMBarButton *)sender;
- (void)pickFavorite:(LMBarButton *)sender;
@end

static NSString *LNTrim(NSString *s) {
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static void LNPlace(NSView *view, NSRect frame) {
    BOOL hide = NSIsEmptyRect(frame);
    if (hide != [view isHidden]) [view setHidden:hide];
    if (!hide && !NSEqualRects([view frame], frame)) [view setFrame:frame];
}

// x is relative to the leading edge of the pane, y to its top.
static NSRect LNBox(NSRect pane, CGFloat x, CGFloat y, CGFloat w, CGFloat h, BOOL rtl) {
    return LMLogicalRect(pane, NSMakeRect(NSMinX(pane)+x, NSMinY(pane)+y, w, h), rtl);
}

@interface LNConnectionsButton : LMBarButton
@end
@implementation LNConnectionsButton
- (void)drawRect:(NSRect)rect {
    [super drawRect:rect];
    NSPoint center = NSMakePoint(NSMidX([self bounds]), NSMidY([self bounds]));
    NSBezierPath *path = [NSBezierPath bezierPath];
    [path setLineWidth:LMStrokeIcon];
    [path appendBezierPathWithOvalInRect:NSMakeRect(center.x-9,center.y-3,6,6)];
    for (NSInteger d=-1; d<=1; d+=2) {
        [path appendBezierPathWithOvalInRect:NSMakeRect(center.x+3,center.y+d*6-3,6,6)];
        [path moveToPoint:NSMakePoint(center.x-3,center.y+d)];
        [path lineToPoint:NSMakePoint(center.x+3,center.y+5*d)];
    }
    [LMColorInk() setStroke]; [path stroke];
}
@end

static LMBarButton *LNButton(NSView *host, NSString *name, NSString *title, NSInteger icon, id target) {
    LMBarButton *b = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [b configure:name label:title selected:NO palette:LMPaletteCurrent()];
    [b setIcon:icon];
    [b setTarget:target];
    [b setAction:@selector(pressed:)];
    [host addSubview:b];
    return b;
}

// Show the whole title in the field editor and a measured, single-line
// abbreviation while browsing. The field value itself is never shortened.
@interface LNTitleField : LMBarField
@end
@implementation LNTitleField
- (void)drawRect:(NSRect)dirty {
    if ([self currentEditor] || ![[self stringValue] length]) { [super drawRect:dirty]; return; }
    NSRect r = NSInsetRect([self bounds],LMSizeGroupGap,0);
    NSFont *font = [self font];
    CGFloat h = ceil([font defaultLineHeightForFont]);
    r.origin.y += floor((NSHeight(r)-h)/2);
    r.size.height = h;
    LMDrawLabel([self stringValue],r,font,[self textColor]);
}
@end

static NSTextField *LNHeading(NSView *host, NSString *text) {
    NSTextField *label = [[[LNTitleField alloc] initWithFrame:NSZeroRect] autorelease];
    [label setEditable:NO];
    [label setSelectable:NO];
    [label setBezeled:NO];
    [label setDrawsBackground:NO];
    [label setStringValue:text];
    [host addSubview:label];
    return label;
}

// Only the visible rows are drawn. The same stable keys drive arrows, Return,
// pointer activation and the accessible items exposed by LMRowList.
@interface LNRows : LMRowList {
    LNWorkspace *owner;
    BOOL navigation;
    CGFloat stride;
    NSArray *labels, *previews, *details;
    NSMutableIndexSet *headings;
    NSString *empty;
}
- (id)initIn:(LNWorkspace *)workspace navigation:(BOOL)nav;
- (void)present:(NSArray *)keys labels:(NSArray *)names previews:(NSArray *)lines
        details:(NSArray *)facts selected:(NSString *)key empty:(NSString *)message;
- (void)fit:(NSRect)frame scale:(CGFloat)scale;
- (NSString *)nameForKey:(NSString *)key;
- (void)reveal:(NSString *)key;
@end

@implementation LNRows
- (id)initIn:(LNWorkspace *)workspace navigation:(BOOL)nav {
    if ((self = [super initWithFrame:NSZeroRect])) {
        owner = workspace;
        navigation = nav;
        if (nav) headings = [NSMutableIndexSet new];
        stride = nav ? LMSizeRow : LMSizeMessageRow;
        [self setTracksHoveredRow:YES];
        LMScrollView *scroll = [[[LMScrollView alloc] initWithFrame:NSMakeRect(0,0,100,100)] autorelease];
        [scroll setBorderType:NSNoBorder];
        [scroll setDrawsBackground:NO];
        [scroll setHasVerticalScroller:YES];
        [scroll setAutohidesScrollers:YES];
        [scroll setDocumentView:self];
        [workspace addSubview:scroll];
    }
    return self;
}
- (void)dealloc {
    [labels release]; [previews release]; [details release]; [empty release]; [headings release];
    [super dealloc];
}
- (void)present:(NSArray *)keys labels:(NSArray *)names previews:(NSArray *)lines
        details:(NSArray *)facts selected:(NSString *)key empty:(NSString *)message {
    [labels release]; labels = [names copy];
    [previews release]; previews = [lines copy];
    [details release]; details = [facts copy];
    [empty release]; empty = [message copy];
    if (navigation) {
        [headings removeAllIndexes];
        NSString *previous = nil;
        for (NSUInteger i=0; i<[keys count]; i++) {
            NSString *heading = LNCollectionSection([keys objectAtIndex:i]);
            if (heading && ![heading isEqual:previous]) [headings addIndex:i];
            previous = heading;
        }
    }
    [self publishRows:keys selected:key];
}
- (NSString *)nameForKey:(NSString *)key {
    NSUInteger i = [[rowSelection keys] indexOfObject:key];
    return i < [labels count] ? [labels objectAtIndex:i] : nil;
}
- (NSString *)accessibilityLabel { return navigation ? @"Library" : empty ?: @"Notes"; }
- (NSString *)findTitleForRow:(NSUInteger)i { return i < [labels count] ? [labels objectAtIndex:i] : nil; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [labels count]) return nil;
    return [NSString stringWithFormat:@"%@, %@%@", [labels objectAtIndex:i],
        navigation ? @"" : [[previews objectAtIndex:i] stringByAppendingString:@", "], [details objectAtIndex:i]];
}
- (NSRect)rectForRow:(NSUInteger)i {
    CGFloat y = (i + [headings countOfIndexesInRange:NSMakeRange(0,i+1)]) * stride;
    return NSMakeRect(0, y, NSWidth([self bounds]), stride);
}
- (void)fit:(NSRect)frame scale:(CGFloat)scale {
    LMScrollView *scroll = (LMScrollView *)[self enclosingScrollView];
    LNPlace(scroll, frame);
    if (NSIsEmptyRect(frame)) return;
    [scroll setScrollTextScale:scale];
    stride = ceil((navigation ? LMSizeRow : LMSizeMessageRow) * scale);
    CGFloat height = NSMinY([self rectForRow:[labels count]]) + LMSpace2;
    // Tiling can return the width occupied by an auto-hidden scroller.
    NSSize size = [scroll contentSize];
    size.height = MAX(size.height, height);
    if (!NSEqualSizes(size, [self frame].size)) [self setFrameSize:size];
    if (size.width != [scroll contentSize].width) [self setFrameSize:NSMakeSize([scroll contentSize].width,size.height)];
}
- (void)reveal:(NSString *)key {
    NSUInteger i = key ? [[rowSelection keys] indexOfObject:key] : NSNotFound;
    if (i != NSNotFound) [self scrollRectToVisible:[self rectForRow:i]];
}
- (BOOL)chooseRow:(NSUInteger)i enter:(BOOL)enter {
    if (i >= [[rowSelection keys] count]) return NO;
    NSString *key = [[[[rowSelection keys] objectAtIndex:i] retain] autorelease];
    [owner choose:key from:self enter:enter];
    return YES;
}
- (BOOL)selectRow:(NSUInteger)i { return [self chooseRow:i enter:NO]; }
- (BOOL)activateRow:(NSUInteger)i { return [self chooseRow:i enter:YES]; }
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger i = floor(p.y / stride);
    for (NSUInteger j=[headings firstIndex]; navigation && j!=NSNotFound && j<=i; j=[headings indexGreaterThanIndex:j]) {
        if (i == j) return;
        i--;
    }
    if ([self lumenAccessibilityFocusAtIndex:i])
        [self chooseRow:i enter:[event clickCount] > 1 || [owner singlePage]];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(self);
    CGFloat s = stride / (navigation ? LMSizeRow : LMSizeMessageRow);
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b), margin = LMSpace5;
    if (!navigation && empty)
        LMDrawLabel(empty, NSInsetRect(b, margin, LMSpace4), LMFont(LMTypeLabelSize*s,NO), LMColorMuted());
    for (NSUInteger j=[headings firstIndex]; navigation && j!=NSNotFound; j=[headings indexGreaterThanIndex:j]) {
        CGFloat y = NSMinY([self rectForRow:j])-LMTypeHeadingHeight*s;
        LMDrawLabel(LNCollectionSection([[rowSelection keys] objectAtIndex:j]),
                    LNBox(b,margin,y,w-2*margin,LMTypeHeadingHeight*s,rtl),LMFont(LMTypeMetadataSize*s,YES), LMColorMuted());
    }
    NSUInteger first = MAX(0, floor(NSMinY(dirty)/stride) - [headings count]);
    for (NSUInteger i=first; i<[labels count]; i++) {
        NSRect r = [self rectForRow:i];
        if (NSMinY(r) > NSMaxY(dirty)) break;
        if (!NSIntersectsRect(dirty,r)) continue;
        [self drawSelectionForRow:i inRect:NSInsetRect(r,LMSpace2,LMSizeGroupGap)];
        BOOL selected = [[rowSelection indexes] containsIndex:i];
        NSString *name = [labels objectAtIndex:i], *fact = [details objectAtIndex:i];
        if (navigation) {
            NSString *key = [[rowSelection keys] objectAtIndex:i];
            LMIcon icon = i==0 ? LMIconDocument : i==1 ? LMIconArchive : i==2 ? LMIconChip :
                [key isEqual:@"open"] ? LMIconCheck : [key hasPrefix:@"saved/"] ? LMIconStar :
                [key hasPrefix:@"tag/"] ? LMIconTag : LMIconFolder;
            CGFloat indent = 0;
            if (icon==LMIconFolder) {
                NSArray *parts = [name componentsSeparatedByString:@"/"];
                if (![parts containsObject:@""]) {
                    indent = MIN(([parts count]-1)*LMSpace4, floor(w/4));
                    name = [parts lastObject];
                }
            }
            LMDrawIcon(icon, LNBox(r,margin+indent,(stride-LMSizeIcon)/2,LMSizeIcon,LMSizeIcon,rtl),
                       selected ? LMColorAccentText() : LMColorMuted(),rtl);
            NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:LMFont(LMTypeCaptionSize*s,NO),
                NSFontAttributeName,LMColorMuted(),NSForegroundColorAttributeName,nil];
            NSString *count = [fact integerValue] > 99 ? @"99+" : fact;
            CGFloat slot = ceil(LMMeasureTabularString(@"99+",attrs).width);
            CGFloat x = margin+indent+LMSizeIcon+LMSpace2;
            LMDrawLabel(name,LNBox(r,x,(stride-LMTypeLabelHeight*s)/2,w-x-margin-slot-LMSpace1,LMTypeHeadingHeight*s,rtl),
                        LMFont(LMTypeLabelSize*s,selected),selected ? LMColorAccentText() : LMColorInk());
            NSSize size = LMMeasureTabularString(count,attrs);
            LMDrawTabularString(count,LNBox(r,w-margin-size.width,round((stride-size.height)/2),size.width,size.height,rtl).origin,attrs);
        } else {
            CGFloat width = w-2*margin;
            LMDrawLabel(name,LNBox(r,margin,LMSpace2*s,width,LMTypeCardTitleHeight*s,rtl),
                        LMFont(LMTypeCardTitleSize*s,YES),LMColorInk());
            LMDrawLabel([previews objectAtIndex:i],LNBox(r,margin,(LMSpace2+LMTypeLabelHeight)*s,width,LMTypeLabelHeight*s,rtl),
                        LMFont(LMTypeMetadataSize*s,NO),LMRawColor(p.mutedStrong));
            LMDrawLabel(fact,LNBox(r,margin,LMSizePlateRow*s,width,LMTypeLabelHeight*s,rtl),
                        LMFont(LMTypeCaptionSize*s,NO),selected ? LMColorAccentText() : LMColorMuted());
        }
    }
}
@end

// Drawing-specific symbols share the bar's focus, press and selected states.
static NSString *const toolNames[] = {@"Pen",@"Highlighter",@"Eraser",@"Select",@"Text",@"Checklist",@"Shapes",@"Pan"};
static NSString *const toolIDs[] = {@"pen",@"highlighter",@"eraser",@"select",@"text",@"check",@"shapes",@"hand"};
static NSString *const shapeNames[] = {@"Rectangle",@"Ellipse",@"Diamond",@"Line",@"Arrow",@"Elbow Connector"};
static NSString *const shapeIDs[] = {@"rect",@"ellipse",@"diamond",@"line",@"arrow",@"elbow"};
static NSString *const tipNames[] = {@"Pen",@"Fountain Pen",@"Fineliner",@"Pencil",@"Brush",@"Highlighter"};
static NSString *const tipIDs[] = {@"pen",@"fountain",@"fineliner",@"pencil",@"brush",@"highlighter"};
static NSString *const inkNames[] = {@"Automatic",@"Midnight",@"Ocean",@"Teal",@"Leaf",@"Ochre",@"Coral",@"Violet",@"White"};
// Authored pigments stay the same across appearances.
static NSString *const pigments[] = {@"", @"#25324A",@"#2867D6",@"#007F83",@"#42844D",@"#D58C19",@"#D54350",@"#8951C3",@"#FFFFFF"};
enum {
    LNFavoriteCount = 4,
    LNTipCount = sizeof(tipIDs)/sizeof(*tipIDs),
    LNColorCount = sizeof(pigments)/sizeof(*pigments),
    LNShapeCount = sizeof(shapeIDs)/sizeof(*shapeIDs)
};

static NSInteger LNTip(NSString *name) {
    for (NSInteger i=0; i<LNTipCount; i++) if ([name isEqual:tipIDs[i]]) return i;
    return NSNotFound;
}

static NSColor *LNInkColor(NSString *hex, NSString *tip) {
    return [hex length] ? LMColorFromHex(hex) : [tip isEqual:@"highlighter"] ? LMColorAccent() : LMColorInk();
}

static NSString *LNInkLabel(NSString *name, NSFont *font, CGFloat available) {
    if ([font widthOfString:name]+LMSpace1<=available) return name;
    if ([name isEqual:@"Fountain Pen"]) return @"Fountain";
    if ([name isEqual:@"Highlighter"]) return @"Marker";
    return name;
}

static NSString *LNInkName(NSString *hex) {
    for (NSUInteger i=0; i<LNColorCount; i++) if ([hex isEqual:pigments[i]]) return inkNames[i];
    return hex;
}

static NSInteger LNWidthIndex(CGFloat width) {
    for (NSUInteger i=0; i<LNWidthCount; i++) if (width==[LNWidths[i] doubleValue]) return i;
    return NSNotFound;
}

static NSString *LNFavoriteTitle(NSDictionary *item) {
    NSString *tip = [item objectForKey:@"tool"];
    NSString *color = LNInkName([item objectForKey:@"color"]);
    NSString *size = LNWidthNames[LNWidthIndex([[item objectForKey:@"width"] doubleValue])];
    NSInteger angle = [[item objectForKey:@"nib"] integerValue];
    NSString *nib = [tip isEqual:@"fountain"] && angle>=0 ?
        [NSString stringWithFormat:@" %@°",LMFormatInteger(angle)] : @"";
    return [NSString stringWithFormat:@"%@%@ · %@ · %@",tipNames[LNTip(tip)],nib,size,color];
}

// Keep the order used for layout, arrow keys, Tab and assistive technology
// together. The kit still applies the language's own layout direction.
@interface LNToolBar : LMFloatingBar
- (void)mirror;
@end
@implementation LNToolBar
- (void)mirror {
    [entries setArray:[[entries reverseObjectEnumerator] allObjects]];
    [self layoutItems];
}
@end

@interface LNInkButton : LMBarButton {
    NSColor *swatch;
    NSString *symbol;
    CGFloat width;
}
- (void)setSymbol:(NSString *)name color:(NSColor *)value width:(CGFloat)size;
@end

@implementation LNInkButton
- (void)dealloc { [symbol release]; [swatch release]; [super dealloc]; }
- (void)setSymbol:(NSString *)name color:(NSColor *)value width:(CGFloat)size {
    [symbol release]; symbol = [name copy];
    width = size;
    [value retain]; [swatch release]; swatch = value;
    [self setNeedsDisplay:YES];
}
- (BOOL)lmDrawsSelectedStroke { return YES; }
- (void)keyDown:(NSEvent *)event {
    NSString *key = [event charactersIgnoringModifiers];
    unichar c = [key length] ? [key characterAtIndex:0] : 0;
    if (![[self superview] isKindOfClass:[LMFloatingBar class]]) { [super keyDown:event]; return; }
    NSArray *items = [(LMFloatingBar *)[self superview] accessibilityChildren];
    NSInteger index = [items indexOfObjectIdenticalTo:self], n = [items count];
    if (index == NSNotFound || !n) { [super keyDown:event]; return; }
    if (c == NSHomeFunctionKey) index = 0;
    else if (c == NSEndFunctionKey) index = n-1;
    else if (c == NSLeftArrowFunctionKey || c == NSRightArrowFunctionKey)
        index = (index+n+((c == NSLeftArrowFunctionKey) != LMViewIsRTL(self) ? -1 : 1))%n;
    else { [super keyDown:event]; return; }
    [[self window] makeFirstResponder:[items objectAtIndex:index]];
}
- (void)drawRect:(NSRect)damage {
    [super drawRect:damage];
    if ([self icon] >= 0 || [[self title] length]) return;
    NSRect box = NSMakeRect(NSMidX([self bounds])-LMSizeIcon/2,NSMidY([self bounds])-LMSizeIcon/2,LMSizeIcon,LMSizeIcon);
    NSColor *ink = [self accessibilitySelected] ? LMColorAccentText() : LMColorInk();
    if ([command isEqual:@"favorite"]) {
        box.origin.x -= LMSpace1;
        LMDrawStar(NSMakeRect(NSMaxX(box),NSMinY(box)-LMSpace1,LMSpace3,LMSpace3),
                   YES,palette,marked ? palette.accentSoft : palette.controlBg);
    }
    if ([command isEqual:@"Ink color"]) {
        NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:box];
        [LMColorMuted() setStroke]; [ring stroke];
        [swatch setFill]; [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(box,LMStrokeFocus,LMStrokeFocus)] fill];
        return;
    }
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *t = [NSAffineTransform transform];
    [t translateXBy:NSMinX(box) yBy:NSMinY(box)]; [t concat];
    NSBezierPath *path = [NSBezierPath bezierPath];
    [path setLineCapStyle:NSRoundLineCapStyle]; [path setLineJoinStyle:NSRoundLineJoinStyle];
    [path setLineWidth:LMStrokeIcon];
#define MOVE(x,y) [path moveToPoint:NSMakePoint(x,y)]
#define LINE(x,y) [path lineToPoint:NSMakePoint(x,y)]
    if ([command isEqual:@"pen"] || [command isEqual:@"favorite"]) {
        if ([symbol isEqual:@"fountain"]) {
            MOVE(3,15); LINE(5,6); LINE(11,4); LINE(16,9); LINE(14,15); LINE(3,15);
            MOVE(3,15); LINE(9,10); MOVE(12,2); LINE(18,8);
        } else if ([symbol isEqual:@"brush"]) {
            MOVE(7,9); LINE(15,1.5); LINE(18,4.5); LINE(11,12); [path closePath];
            MOVE(7,9);
            [path curveToPoint:NSMakePoint(2,15) controlPoint1:NSMakePoint(3,9) controlPoint2:NSMakePoint(5,14)];
            [path curveToPoint:NSMakePoint(11,12) controlPoint1:NSMakePoint(7,16) controlPoint2:NSMakePoint(10,15)];
        } else if ([symbol isEqual:@"highlighter"]) {
            MOVE(5,10); LINE(13,2); LINE(17,6); LINE(9,14); [path closePath];
            MOVE(6,11); LINE(3,14); LINE(7,14); LINE(8,13);
        } else if ([symbol isEqual:@"fineliner"]) {
            MOVE(3,15); LINE(6,12); MOVE(5,10); LINE(13,2); LINE(17,6); LINE(9,14);
            [path closePath]; MOVE(11,4); LINE(15,8);
        } else {
            MOVE(3,15); LINE(4,11); LINE(13,2); LINE(17,6); LINE(8,15);
            [path closePath]; MOVE(11,4); LINE(15,8);
            if ([symbol isEqual:@"pencil"]) { MOVE(4,11); LINE(8,15); }
        }
        // The nib stays legible even when the pigment matches the toolbar.
        CGFloat h = MIN(4,1+width/3);
        NSBezierPath *sample = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(3,18-h/2,14,h)
            xRadius:h/2 yRadius:h/2];
        [LMColorMuted() setStroke]; [sample stroke]; [swatch setFill]; [sample fill];
    } else if ([command isEqual:@"highlighter"]) {
        MOVE(5,11); LINE(13,3); LINE(17,7); LINE(9,15); [path closePath];
        MOVE(6,12); LINE(3,15); LINE(7,15); LINE(8,14); MOVE(3,18); LINE(16,18);
    } else if ([command isEqual:@"eraser"]) {
        MOVE(3,12); LINE(12,3); LINE(17,8); LINE(8,17); [path closePath];
        MOVE(7,8); LINE(12,13); MOVE(8,17); LINE(17,17);
    } else if ([command isEqual:@"select"]) {
        MOVE(4,3); LINE(17,10); LINE(11,11); LINE(8,17); [path closePath];
    } else if ([command isEqual:@"text"]) {
        MOVE(3,7); LINE(3,4); LINE(17,4); LINE(17,7); MOVE(10,4); LINE(10,16); MOVE(7,16); LINE(13,16);
    } else if ([symbol isEqual:@"rect"]) {
        [path appendBezierPathWithRoundedRect:NSMakeRect(2.5,4,15,12) xRadius:2 yRadius:2];
    } else if ([symbol isEqual:@"ellipse"]) {
        [path appendBezierPathWithOvalInRect:NSMakeRect(2.5,4,15,12)];
    } else if ([symbol isEqual:@"diamond"]) {
        MOVE(2,10); LINE(10,2); LINE(18,10); LINE(10,18); [path closePath];
    } else if ([symbol isEqual:@"arrow"] || [symbol isEqual:@"line"]) {
        MOVE(3,17); LINE(16,4);
        if ([symbol isEqual:@"arrow"]) { LINE(16,11); MOVE(16,4); LINE(9,4); }
    } else if ([symbol isEqual:@"elbow"]) {
        MOVE(3,16); LINE(3,8); LINE(17,8); MOVE(13,4); LINE(17,8); LINE(13,12);
    } else if ([command isEqual:@"shapes"]) {
        [path appendBezierPathWithOvalInRect:NSMakeRect(2,2,9,9)];
        [path appendBezierPathWithRoundedRect:NSMakeRect(9,9,9,9) xRadius:2 yRadius:2];
    } else if ([command isEqual:@"hand"]) {
        MOVE(6,11); LINE(6,5); LINE(8.5,5); LINE(8.5,10); LINE(8.5,3); LINE(11,3); LINE(11,10);
        LINE(11,4); LINE(13.5,4); LINE(13.5,10); LINE(13.5,6); LINE(16,6); LINE(16,14);
        LINE(13,17); LINE(8,17); LINE(2,10); LINE(4,9); LINE(6,11);
    }
#undef MOVE
#undef LINE
    [ink setStroke]; [path stroke];
    [NSGraphicsContext restoreGraphicsState];
}
@end

// Use the canvas decoder even for the smallest sample. Cache the two paths
// while the chooser is open so a hover or focus ring never rebuilds them.
@interface LNInkChoice : LMBarButton {
    NSArray *layers;
    NSColor *pigment;
    NSString *caption;
}
- (void)previewTip:(NSString *)tip width:(CGFloat)width smoothing:(NSInteger)level
             color:(NSString *)hex nib:(CGFloat)angle label:(NSString *)label;
@end

@implementation LNInkChoice
- (void)dealloc {
    [layers release]; [pigment release]; [caption release];
    [super dealloc];
}
- (BOOL)lmDrawsSelectedStroke { return YES; }
- (void)previewTip:(NSString *)tip width:(CGFloat)width smoothing:(NSInteger)level
             color:(NSString *)hex nib:(CGFloat)angle label:(NSString *)label {
    [caption release]; caption = [label copy];
    BOOL marker = [tip isEqual:@"highlighter"] && ![command isEqual:@"color"];
    NSColor *color = LNInkColor(hex,tip);
    [pigment release]; pigment = [(marker ? [color colorWithAlphaComponent:.32] : color) retain];
    if ([command isEqual:@"color"]) return;
    BOOL size = [command isEqual:@"width"];
    if (marker) width = size ? width*2 : MIN(LMSizeIcon, MAX(12,width*5));
    CGFloat span = NSWidth([self bounds])-2*LMSpace3;
    CGFloat cy = (NSHeight([self bounds]) - (label ? LMTypeCaptionHeight : 0))/2;
    NSMutableArray *points = [NSMutableArray array];
    for (NSInteger i=0; i<=32; i++) {
        CGFloat t = i/32., phase = 2*M_PI*t;
        CGFloat x = LMSpace3+span*t;
        CGFloat y = size ? cy : cy - sin(phase)*(marker ? LMSpace1 : LMSpace2);
        CGFloat pressure = size ? 1 : marker ? .85 : .55-.45*cos(phase);
        [points addObject:[NSArray arrayWithObjects:[NSNumber numberWithDouble:x],[NSNumber numberWithDouble:y],
            [NSNumber numberWithDouble:pressure],[NSNumber numberWithInt:18],[NSNumber numberWithInt:8],nil]];
    }
    NSNumber *nib = angle>=0 ? [NSNumber numberWithDouble:angle] : nil;
    NSDictionary *stroke = [NSDictionary dictionaryWithObjectsAndKeys:tip,@"brush",points,@"points",
        [NSNumber numberWithInteger:level],@"smoothing",nib,@"nibAngle",nil];
    [layers release]; layers = [LNInkLayers(stroke,width) retain];
}
- (void)drawRect:(NSRect)damage {
    [super drawRect:damage];
    NSRect b = [self bounds];
    if ([command isEqual:@"color"]) {
        CGFloat d = LMSpace6;
        NSRect dot = NSMakeRect(round(NSMidX(b)-d/2),round(NSMidY(b)-d/2),d,d);
        NSBezierPath *circle = [NSBezierPath bezierPathWithOvalInRect:dot];
        [pigment setFill]; [circle fill];
        if (![self tag]) {
            [NSGraphicsContext saveGraphicsState];
            [circle addClip];
            [LMColorSurfaceBg() setFill]; NSRectFill(NSMakeRect(NSMidX(dot),NSMinY(dot),d/2,d));
            [NSGraphicsContext restoreGraphicsState];
        }
        [LMColorMuted() setStroke]; [circle stroke];
        if (marked) {
            NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(dot,-LMSpace1,-LMSpace1)];
            [LMColorAccentText() setStroke]; [ring setLineWidth:LMStrokeFocus]; [ring stroke];
        }
        return;
    }
    [NSGraphicsContext saveGraphicsState];
    NSBezierPath *outline = [layers firstObject];
    // Keep white and very dark authored strokes visible on either appearance.
    unsigned rgb = lmPackRgb([pigment redComponent],[pigment greenComponent],[pigment blueComponent]);
    if (LMContrastRatio(rgb,palette.controlBg)<2) {
        NSRect sample = NSInsetRect(b,LMSpace2,LMSpace1+LMStrokeFocus);
        if (caption) sample.size.height -= LMTypeCaptionHeight;
        LMFill(sample,palette.ink,LMRadiusControl);
    }
    if ([layers count]==2) {
        [[pigment colorWithAlphaComponent:LNPencilBaseOpacity] setFill]; [outline fill]; [outline addClip];
        [[pigment colorWithAlphaComponent:LNPencilGrainOpacity] setFill]; [[layers lastObject] fill];
    } else { [pigment setFill]; [outline fill]; }
    [NSGraphicsContext restoreGraphicsState];
    if (caption) {
        CGFloat w = ceil([[self font] widthOfString:caption])+LMStrokeFocus;
        LMDrawLabel(caption,NSMakeRect(round(NSMidX(b)-w/2),NSMaxY(b)-LMTypeCaptionHeight-LMSpace1,
            w,LMTypeCaptionHeight),[self font],marked ? LMColorAccentText() : LMColorInk());
    }
}
@end

// The chooser and barrel menu both intercept an outside tap without
// passing it on to the canvas as a dot.
@interface LNInkOverlay : NSView {
    NSRect plate;
}
@end
@implementation LNInkOverlay
- (BOOL)isFlipped { return YES; }
- (BOOL)lumenBlocksScrollMomentum { return YES; }
- (NSString *)accessibilityRole { return NSAccessibilitySheetRole; }
- (void)mouseDown:(NSEvent *)event {
    if (!NSPointInRect([self convertPoint:[event locationInWindow] fromView:nil],plate))
        [(LNWorkspace *)[self superview] dismissInk];
}
- (void)rightMouseDown:(NSEvent *)event { [self mouseDown:event]; }
- (void)otherMouseDown:(NSEvent *)event { [self mouseDown:event]; }
- (void)scrollWheel:(NSEvent *)event {}
- (void)mouseMoved:(NSEvent *)event {}
- (void)cancelOperation:(id)sender { [(LNWorkspace *)[self superview] dismissInk]; }
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if ([[event charactersIgnoringModifiers] isEqual:@"\033"]) { [self cancelOperation:nil]; return YES; }
    return [super performKeyEquivalent:event];
}
- (void)keyDown:(NSEvent *)event {
    NSString *key = [event charactersIgnoringModifiers];
    unichar c = [key length] ? [key characterAtIndex:0] : 0;
    if (c==27) { [(LNWorkspace *)[self superview] dismissInk]; return; }
    id focus = [[self window] firstResponder];
    if (c==NSLeftArrowFunctionKey || c==NSRightArrowFunctionKey) {
        if ((c==NSLeftArrowFunctionKey)!=LMViewIsRTL(self)) [[self window] selectKeyViewPrecedingView:focus];
        else [[self window] selectKeyViewFollowingView:focus];
    } else [super keyDown:event];
}
@end

#import "LNRadialMenu.inc"

// A transient sibling of the canvas. Settings take effect immediately and
// can be combined with one hand before returning to the paper.
@interface LNInkChooser : LNInkOverlay {
    NSTextField *heading, *detail;
    LMBarButton *done, *aids, *smooth, *star;
    NSArray *buttons;
}
- (id)initIn:(LNWorkspace *)owner;
- (void)placeAbove:(NSRect)bar inPane:(NSRect)pane scale:(CGFloat)scale;
- (void)displayTip:(NSInteger)tip width:(CGFloat)width color:(NSString *)hex
         smoothing:(NSInteger)level title:(NSString *)title nib:(CGFloat)angle saved:(BOOL)saved;
- (void)focusTip:(NSInteger)tip;
@end

@implementation LNInkChooser
- (id)initIn:(LNWorkspace *)owner {
    if ((self = [super initWithFrame:[owner bounds]])) {
        heading = LNHeading(self,@"");
        detail = LNHeading(self,@"");
        NSMutableArray *items = [NSMutableArray array];
        for (NSInteger group=0; group<3; group++) {
            NSInteger count = group==0 ? LNTipCount : group==1 ? LNWidthCount : LNColorCount;
            for (NSInteger i=0; i<count; i++) {
                LNInkChoice *b = [[[LNInkChoice alloc] initWithFrame:NSZeroRect] autorelease];
                NSString *key = group==0 ? @"tool" : group==1 ? @"width" : @"color";
                [b configure:key label:@"" selected:NO palette:LMPaletteCurrent()];
                [b setTag:i];
                [b setToolTip:group==0 ? tipNames[i] : group==1 ? LNWidthNames[i] : inkNames[i]];
                [self addSubview:b]; [items addObject:b];
            }
        }
        smooth = LNButton(self,@"Smoothing",@"",LMIconChevronDown,owner);
        aids = LNButton(self,@"Drawing aids",@"Drawing aids",LMIconSliders,owner);
        done = LNButton(self,@"Done",@"Done",LMIconCheck,owner);
        [smooth setTonal:YES]; [aids setTonal:YES];
        star = LNButton(self,@"Favorites",@"",LMIconStar,owner);
        [items addObject:smooth]; [items addObject:aids]; [items addObject:star]; [items addObject:done];
        buttons = [items copy];
        NSView *previous = done;
        for (LMBarButton *b in buttons) {
            [b setTarget:owner]; [b setAction:@selector(pickInk:)];
            [previous setNextKeyView:b]; previous = b;
        }
        [owner addSubview:self];
        LMWindowRefreshOccludedTracking([owner window]);
    }
    return self;
}
- (void)dealloc { [buttons release]; [super dealloc]; }
- (NSString *)accessibilityLabel { return @"Ink"; }
- (void)placeAbove:(NSRect)bar inPane:(NSRect)pane scale:(CGFloat)scale {
    [self setFrame:[[self superview] bounds]];
    CGFloat gap = LMSpace1, pad = LMSpace3, row = LMSizeTouchTarget;
    if (NSWidth(pane)<LNTipCount*row+(LNTipCount-1)*gap+2*(pad+LMSpace2)) pad = LMSpace2;
    CGFloat w = MIN(LNColorCount*row+(LNColorCount-1)*gap,NSWidth(pane)-2*(pad+LMSpace2));
    BOOL wrap = w < LNColorCount*row+(LNColorCount-1)*gap;
    BOOL rtl = LMViewIsRTL(self);
    NSFont *small = LMFont(LMTypeCaptionSize*scale,NO);
    CGFloat tipHeight = row;
    BOOL labels = scale==1 && [small widthOfString:@"Fountain"]+2*gap <= (w-(LNTipCount-1)*gap)/LNTipCount;
    if (labels) tipHeight += LMTypeCaptionHeight;
    CGFloat h = 2*pad + (wrap ? 4 : 3)*(row+gap) + 2*tipHeight+gap;
    CGFloat x = round(NSMidX(pane)-w/2-pad), y = MAX(LMSpace2,NSMinY(bar)-LMSpace2-h);
    plate = NSMakeRect(x,y,w+2*pad,h);
    NSRect content = NSInsetRect(plate,pad,pad);
    [heading setFont:LMFont(LMTypeCardTitleSize*scale,YES)];
    [heading setTextColor:LMColorInk()];
    [detail setFont:LMFont(LMTypeMetadataSize*scale,NO)];
    [detail setTextColor:LMColorMuted()];
    for (LMBarButton *b in buttons) [b setFont:LMFont(LMTypeActionSize*scale,NO)];
    [done setTitle:wrap || scale>1 ? @"" : @"Done"];
    CGFloat end = MAX(row,[done fittingSize].width);
    CGFloat detailH = scale*(LMTypeMetadataHeight+LMTypeCardTitleHeight)<=row ? ceil(LMTypeMetadataHeight*scale) : 0;
    CGFloat textWidth = w-end-row-3*gap;
    LNPlace(heading,LNBox(content,gap,0,textWidth,row-detailH,rtl));
    LNPlace(detail,LNBox(content,gap,row-detailH,textWidth,detailH,rtl));
    LNPlace(star,LNBox(content,w-end-row-gap,0,row,row,rtl));
    LNPlace(done,LNBox(content,w-end,0,end,row,rtl));
    CGFloat top = row+gap;
    NSUInteger index = 0;
    for (NSInteger group=0; group<(wrap ? 4 : 3); group++) {
        NSInteger n = group==0 ? LNTipCount : group==1 ? LNWidthCount :
                      !wrap ? LNColorCount : group==2 ? 5 : LNColorCount-5;
        CGFloat height = group<2 ? tipHeight : row;
        CGFloat step = (w+gap)/n;
        for (NSInteger i=0; i<n; i++) {
            LMBarButton *b = [buttons objectAtIndex:index++];
            [b setFont:small];
            LNPlace(b,LNBox(content,round(i*step),top,round((i+1)*step)-round(i*step)-gap,height,rtl));
        }
        top += height+gap;
    }
    [aids setTitle:@"Drawing aids"];
    // Reserve the longest single value before deciding whether the second
    // button needs its icon-only form. Keep both targets still while picking.
    [smooth setTitle:@"Balanced"];
    if ([aids fittingSize].width + gap + [smooth fittingSize].width > w) [aids setTitle:@""];
    end = MAX(row,[aids fittingSize].width);
    LNPlace(smooth,LNBox(content,0,top,w-gap-end,row,rtl));
    LNPlace(aids,LNBox(content,w-end,top,end,row,rtl));
    [self setNeedsDisplay:YES];
}
- (void)displayTip:(NSInteger)tip width:(CGFloat)width color:(NSString *)hex
         smoothing:(NSInteger)level title:(NSString *)title nib:(CGFloat)angle saved:(BOOL)saved {
    [heading setStringValue:LNInkLabel(tipNames[tip],[heading font],NSWidth([heading bounds]))];
    [detail setStringValue:title];
    LMPalette p = LMPaletteCurrent();
    for (LNInkChoice *b in buttons) {
        if (b==smooth || b==aids || b==done || b==star) continue;
        NSInteger i = [b tag];
        BOOL brush = [[b command] isEqual:@"tool"], size = [[b command] isEqual:@"width"];
        BOOL chosen = brush ? tip==i : size ? width==[LNWidths[i] doubleValue] : [hex isEqual:pigments[i]];
        [b configure:[b command] label:@"" selected:chosen palette:p];
        NSString *label = NSHeight([b bounds])>LMSizeTouchTarget ? [b toolTip] : nil;
        if (label) label = LNInkLabel(label,[b font],NSWidth([b bounds]));
        [b previewTip:tipIDs[brush ? i : tip] width:size ? [LNWidths[i] doubleValue] : width
            smoothing:level color:brush || size ? hex : pigments[i] nib:angle label:label];
    }
    NSString *name = [@"Smoothing · " stringByAppendingString:smoothingNames[level]];
    [smooth configure:@"Smoothing" label:name selected:NO palette:p];
    if ([smooth fittingSize].width>NSWidth([smooth bounds])) [smooth setTitle:smoothingNames[level]];
    [smooth setToolTip:name];
    [aids configure:[aids command] label:[aids title] selected:NO palette:p];
    [star configure:[star command] label:@"" selected:saved palette:p];
    [done configure:[done command] label:[done title] selected:NO palette:p];
}
- (void)focusTip:(NSInteger)tip { [[self window] makeFirstResponder:[buttons objectAtIndex:tip]]; }
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    LMFill(plate,p.border,LMRadiusOverlay);
    LMFill(NSInsetRect(plate,LMStrokeRule,LMStrokeRule),p.controlBg,LMRadiusOverlay-LMStrokeRule);
}
@end

// Both overlays are siblings of the canvas. Long proposals remain selectable
// and scrollable, and a new message never resizes or replaces the editor.
@interface LNNotice : NSView {
    LMScrollView *scroll;
    NSTextView *body;
    LMBarButton *changes, *dismiss, *accept;
}
- (id)initIn:(LNWorkspace *)workspace review:(BOOL)review;
- (void)show:(NSString *)message;
- (BOOL)hasMessage;
- (void)placeIn:(NSRect)area scale:(CGFloat)scale;
- (NSArray *)keyViews;
@end

@implementation LNNotice
- (id)initIn:(LNWorkspace *)workspace review:(BOOL)review {
    if ((self = [super initWithFrame:NSZeroRect])) {
        scroll = [[[LMScrollView alloc] initWithFrame:NSMakeRect(0,0,200,60)] autorelease];
        [scroll setBorderType:NSNoBorder];
        [scroll setHasVerticalScroller:YES];
        [scroll setAutohidesScrollers:YES];
        [scroll setDrawsBackground:NO];
        body = [[[LMProseView alloc] initWithFrame:NSMakeRect(0,0,180,60)] autorelease];
        [body setEditable:NO]; [body setSelectable:YES]; [body setDrawsBackground:NO];
        [body setVerticallyResizable:YES]; [body setHorizontallyResizable:NO];
        [[body textContainer] setWidthTracksTextView:YES];
        [body setAutoresizingMask:NSViewWidthSizable];
        [scroll setDocumentView:body]; [self addSubview:scroll];
        dismiss = LNButton(self,review ? @"dismiss" : @"Close message",
                           review ? @"Dismiss" : @"",review ? -1 : (NSInteger)LMIconClose,workspace);
        if (review) {
            changes = LNButton(self,@"chooseChanges",@"Choose Changes…",-1,workspace);
            [changes setToolTip:[changes title]];
            [changes setTonal:YES];
            [dismiss setToolTip:@"Dismiss proposal"];
            [dismiss setTonal:YES];
            accept = LNButton(self,@"accept",@"Accept",-1,workspace);
            [accept setToolTip:@"Accept proposal"];
            [accept setPrimary:YES];
        }
        [self setHidden:YES];
        [workspace addSubview:self];
    }
    return self;
}
- (BOOL)isFlipped { return YES; }
- (void)show:(NSString *)message {
    if (![[body string] isEqual:message ?: @""]) {
        [body setString:message ?: @""];
        [body scrollRangeToVisible:NSMakeRange(0,0)];
    }
}
- (BOOL)hasMessage { return [[body string] length]>0; }
- (NSArray *)keyViews {
    return changes ? [NSArray arrayWithObjects:body,changes,dismiss,accept,nil]
                   : [NSArray arrayWithObjects:body,dismiss,nil];
}
- (void)placeIn:(NSRect)area scale:(CGFloat)s {
    if (![self hasMessage] || NSIsEmptyRect(area)) { [self setHidden:YES]; return; }
    CGFloat inset = LMSpace3, w = MIN(NSWidth(area)-2*inset,LMLayoutSettingsFormMax);
    CGFloat h = MAX(accept ? LMSizeTouchTarget : LMSizeTarget,ceil(LMTypeLabelHeight*s)+LMSpace2);
    BOOL rtl = LMViewIsRTL(self);
    for (LMBarButton *b in [NSArray arrayWithObjects:dismiss,accept,changes,nil]) {
        [b setFont:LMFont(LMTypeActionSize*s,NO)];
        [b configure:[b command] label:[b title] selected:NO palette:LMPaletteCurrent()];
    }
    CGFloat room = w-2*inset, gap = LMSpace2;
    CGFloat acceptW = 0, dismissW = 0, changesW = 0;
    BOOL stacked = NO;
    if (accept) {
        acceptW = MAX(LMSizeButtonMinWidth,[accept fittingSize].width);
        dismissW = MAX(LMSizeButtonMinWidth,[dismiss fittingSize].width);
        [changes setTitle:[changes toolTip]];
        if ([changes fittingSize].width+acceptW+dismissW+2*gap>room) [changes setTitle:@"Changes"];
        changesW = [changes fittingSize].width;
        stacked = changesW+acceptW+dismissW+2*gap>room;
    }
    CGFloat buttonH = accept ? (stacked ? 2 : 1)*(h+gap) : 0;
    NSFont *font = LMFont(LMTypeLabelSize*s,NO);
    CGFloat textW = room-(accept ? 0 : h+LMSpace1);
    CGFloat line = ceil(LMTypeLabelHeight*s);
    CGFloat textH = MIN(4*line,LMTextHeight([body string],font,textW-LMSpace2)+LMSpace1);
    // Keep the canvas fit target and its margins visible above the review.
    CGFloat paper = accept ? LMSizeTouchTarget+2*LMSpace6 : 0;
    textH = MAX(accept ? line : h,MIN(textH,NSHeight(area)-paper-buttonH-2*inset));
    CGFloat height = textH+buttonH+2*inset;
    LNPlace(self,NSMakeRect(round(NSMidX(area)-w/2),NSMaxY(area)-height,w,height));
    NSRect b = [self bounds];
    if (accept) {
        CGFloat y = height-inset-h;
        LNPlace(changes,LNBox(b,inset,stacked ? y-h-gap : y,stacked ? room : changesW,h,rtl));
        LNPlace(dismiss,LNBox(b,w-inset-acceptW-gap-dismissW,y,dismissW,h,rtl));
        LNPlace(accept,LNBox(b,w-inset-acceptW,y,acceptW,h,rtl));
    } else LNPlace(dismiss,LNBox(b,w-inset-h,inset,h,h,rtl));
    LNPlace(scroll,LNBox(b,inset,inset,textW,textH,rtl));
    [scroll setScrollTextScale:s];
    [body setFont:font];
    [body setTextColor:LMColorInk()];
    [body setMinSize:NSMakeSize(0,textH)];
    [body setMaxSize:NSMakeSize(FLT_MAX,FLT_MAX)];
    [body setFrameSize:NSMakeSize([scroll contentSize].width,MAX(textH,NSHeight([body frame])))];
    [body sizeToFit];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect([self bounds],.5,.5)
                                                           xRadius:LMRadiusPlate yRadius:LMRadiusPlate];
    [LMColorSurfaceBg() setFill]; [plate fill];
    [LMColorBorder() setStroke]; [plate stroke];
}
@end

@implementation LNWorkspace
- (LMBarField *)field:(NSString *)label {
    Class fieldClass = [label isEqual:@"Note title"] ? [LNTitleField class] : [LMBarField class];
    LMBarField *field = [[[fieldClass alloc] initWithFrame:NSMakeRect(0,0,160,LMSizeControl)] autorelease];
    [field setToolTip:label];
    [[field cell] setPlaceholderString:label];
    [[field cell] setScrollable:YES];
    [[field cell] setWraps:NO];
    [field setDelegate:self];
    [self addSubview:field];
    return field;
}
// Keep the key loop closed across every reflow. GNUstep walks from the
// current responder when hiding a view and skips hidden controls itself.
- (void)connectKeyViews {
    NSMutableArray *order = [NSMutableArray arrayWithObjects:folders,browse,create,search,searchOptions,list,back,returnLink,titleField,connections,projectStatus,studio,
                             details,focus,file,collection,add,paper,share,canvas,nil];
    [order addObjectsFromArray:[palette controls]];
    [order addObjectsFromArray:[review keyViews]];
    [order addObjectsFromArray:[notice keyViews]];
    NSView *first = nil, *previous = nil;
    for (NSView *v in order) {
        if (![v isKindOfClass:[NSControl class]] && ![v acceptsFirstResponder]) continue;
        if (!first) first = v;
        [previous setNextKeyView:v]; previous = v;
    }
    [previous setNextKeyView:first];
}
- (NSDictionary *)currentFavorite {
    NSString *tip = tipIDs[[self currentTip]];
    NSInteger i = LNWidthIndex(strokeWidth);
    if (i==NSNotFound) return nil;
    NSInteger angle = [tip isEqual:@"fountain"] ? [(LNCanvas *)canvas nibAngle] : -1;
    return [NSDictionary dictionaryWithObjectsAndKeys:tip,@"tool",ink,@"color",LNWidths[i],@"width",
        [NSString stringWithFormat:@"%ld",(long)angle],@"nib",nil];
}
- (void)loadFavorites {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    leftHanded = [defaults boolForKey:@"LeftHanded"];
    favorites = [NSMutableArray new];
    NSArray *widths = [NSArray arrayWithObjects:LNWidths count:LNWidthCount];
    NSArray *colors = [NSArray arrayWithObjects:pigments count:LNColorCount];
    for (NSDictionary *item in [defaults arrayForKey:@"InkFavorites"]) {
        if (![item isKindOfClass:[NSDictionary class]] || [item count]!=4) continue;
        NSString *nib = [item objectForKey:@"nib"];
        if (LNTip([item objectForKey:@"tool"])==NSNotFound ||
            ![widths containsObject:[item objectForKey:@"width"]] ||
            ![colors containsObject:[item objectForKey:@"color"]] ||
            ![nib isKindOfClass:[NSString class]] || [nib integerValue]<-1 || [nib integerValue]>=180 ||
            [favorites containsObject:item]) continue;
        [favorites addObject:item];
        if ([favorites count]==LNFavoriteCount) break;
    }
}
- (void)configureFavorite:(LNInkButton *)button at:(NSUInteger)i {
    NSDictionary *item = [favorites objectAtIndex:i];
    NSString *tip = [item objectForKey:@"tool"], *hex = [item objectForKey:@"color"];
    BOOL active = [tool isEqual:tip] && [item isEqual:[self currentFavorite]];
    [button configure:@"favorite" label:@"" selected:active palette:LMPaletteCurrent()];
    [button setTag:i];
    [button setToolTip:[@"Favorite, " stringByAppendingString:LNFavoriteTitle(item)]];
    [button setSymbol:tip color:LNInkColor(hex,tip) width:[[item objectForKey:@"width"] doubleValue]];
}
- (void)favoritesChanged {
    [[NSUserDefaults standardUserDefaults] setObject:favorites forKey:@"InkFavorites"];
    if (!chooser) [self refreshInk];
    [self arrange];
}
- (void)saveFavorite:(id)sender {
    NSDictionary *item = [self currentFavorite];
    if (!item || [favorites containsObject:item]) return;
    if (penMenu) [self dismissInk];
    if ([favorites count]==LNFavoriteCount) {
        [self dismissInk];
        [self showMessage:@"Remove a favorite in Ink → Favorites to make room for another."];
        return;
    }
    [favorites insertObject:item atIndex:0];
    [self favoritesChanged];
}
- (void)useFavorite:(NSUInteger)i {
    if (i>=[favorites count]) return;
    NSDictionary *item = [favorites objectAtIndex:i];
    [self dismissInk];
    if ([[item objectForKey:@"tool"] isEqual:@"fountain"])
        [delegate workspaceAction:@"nib" value:[item objectForKey:@"nib"]];
    for (NSString *key in [NSArray arrayWithObjects:@"width",@"color",@"tool",nil])
        [delegate workspaceAction:key value:[item objectForKey:key]];
}
- (void)pickFavorite:(LMBarButton *)sender { [self useFavorite:[sender tag]]; }
- (BOOL)isLeftHanded { return leftHanded; }
- (void)toggleHandedness:(id)sender {
    leftHanded = !leftHanded;
    [[NSUserDefaults standardUserDefaults] setBool:leftHanded forKey:@"LeftHanded"];
    [(LNToolBar *)palette mirror];
    [self connectKeyViews];
    [self arrange];
}
- (void)makePalette {
    [self loadFavorites];
    palette = [[[LNToolBar alloc] initWithFrame:NSZeroRect] autorelease];
    [palette setBarLabel:@"Note tools"];
    [self addSubview:palette];
    NSMutableArray *buttons = [NSMutableArray array];
    for (NSUInteger i=0; i<sizeof(toolIDs)/sizeof(*toolIDs); i++) {
        LNInkButton *b = [[[LNInkButton alloc] initWithFrame:NSZeroRect] autorelease];
        [b configure:toolIDs[i] label:@"" selected:NO palette:LMPaletteCurrent()];
        if (i==5) [b setIcon:LMIconCheck];
        [b setToolTip:toolNames[i]];
        [b setTarget:self]; [b setAction:@selector(pressed:)];
        [buttons addObject:b]; [palette addControl:b];
    }
    tools = [buttons copy];
    [buttons removeAllObjects];
    for (NSUInteger i=0; i<LNFavoriteCount; i++) {
        LNInkButton *b = [[[LNInkButton alloc] initWithFrame:NSZeroRect] autorelease];
        [b setHidden:YES];
        [b setTarget:self]; [b setAction:@selector(pickFavorite:)];
        [buttons addObject:b]; [palette addControl:b];
    }
    favoriteButtons = [buttons copy];
    more = [palette addItemWithTitle:@"" icon:LMIconEllipsis command:@"More tools" target:self action:@selector(pressed:)];
    color = [[[LNInkButton alloc] initWithFrame:NSZeroRect] autorelease];
    [color configure:@"Ink color" label:@"" selected:NO palette:LMPaletteCurrent()];
    [color setTarget:self]; [color setAction:@selector(pressed:)];
    [palette addControl:color];
    undo = [palette addItemWithTitle:@"" icon:LMIconUndo command:@"Undo" target:self action:@selector(pressed:)];
    redo = [palette addItemWithTitle:@"" icon:LMIconRedo command:@"Redo" target:self action:@selector(pressed:)];
    selection = [palette addItemWithTitle:@"" icon:LMIconSliders command:@"Selection actions"
                                    target:self action:@selector(pressed:)];
    [selection setHidden:YES];
    if (leftHanded) [(LNToolBar *)palette mirror];
    drawingOptions = [NSMutableSet new];
    smoothing = LMInkBalanced;
    strokeWidth = 2.5;
    [self setInkColor:@""];
    [self setTool:@"pen"];
}
- (id)initWithFrame:(NSRect)frame canvas:(NSView *)view delegate:(id)owner {
    if ((self = [super initWithFrame:frame])) {
        delegate = owner;
        filter = @"all"; query = @"";
        positions = [NSMutableDictionary new];
        library = [[LNCollections alloc] initWithDefaults:[NSUserDefaults standardUserDefaults]];
        page = LMDetail;
        [self setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
        canvas = view;
        [self addSubview:canvas];
        libraryHeading = LNHeading(self,@"Library");
        listHeading = LNHeading(self,@"All Notes");
        folders = [[[LNRows alloc] initIn:self navigation:YES] autorelease];
        list = [[[LNRows alloc] initIn:self navigation:NO] autorelease];
        search = [self field:@"Search notes"];
        [search setSearchMode:YES]; [search setShowsClearButton:YES];
        searchOptions = LNButton(self,@"Search options",@"",LMIconStar,self);
        [searchOptions setToolTip:@"Search options"];
        create = LNButton(self,@"New Note",@"New Note",LMIconPlus,self);
        [create setPrimary:YES];
        browse = LNButton(self,@"Collections",@"Collections",LMIconBack,self);
        back = LNButton(self,@"Back to notes",@"Notes",LMIconBack,self);
        returnLink = LNButton(self,@"Return to previous note",@"",LMIconArrowUpLeft,self);
        connections = [[[LNConnectionsButton alloc] initWithFrame:NSZeroRect] autorelease];
        [connections configure:@"Connections" label:@"" selected:NO palette:LMPaletteCurrent()];
        [connections setTarget:self]; [connections setAction:@selector(pressed:)];
        [connections setToolTip:@"Connections"];
        [self addSubview:connections];
        studio=LNButton(self,@"Notebook Tools",@"",LMIconGrid,self);
        [studio setToolTip:@"Notebook Tools"];
        projectStatus=LNButton(self,@"Project Sources",@"",LMIconFolder,self);
        titleField = [self field:@"Note title"];
        [titleField setBezeled:NO]; [titleField setBordered:NO]; [titleField setDrawsBackground:NO];
        focus = LNButton(self,@"Focus mode",@"Focus",LMIconColumns,self);
        details = LNButton(self,@"Note details",@"",LMIconSliders,self);
        file = LNButton(self,@"Manage collections",@"",LMIconFolder,self);
        collection = [self field:@"Add to collection"];
        [collection setToolTip:@"Use a slash for a nested collection, like Travel/Routes."];
        add = LNButton(self,@"Add to collection",@"",LMIconPlus,self);
        [add setTonal:YES]; [add setEnabled:NO];
        paper = LNButton(self,@"Paper",@"Plain",LMIconDocument,self);
        share = LNButton(self,@"Allow Agent Access",@"Allow Agent Access",LMIconLock,self);
        [self makePalette];
        notice = [[[LNNotice alloc] initIn:self review:NO] autorelease];
        review = [[[LNNotice alloc] initIn:self review:YES] autorelease];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appearance:)
            name:LMAppearanceDidChangeNotification object:nil];
        navDivider = [[[LMPaneDivider alloc] initWithOwner:self pane:LMNavigation] autorelease];
        listDivider = [[[LMPaneDivider alloc] initWithOwner:self pane:LMList] autorelease];
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        panes.navigationWidth = [defaults doubleForKey:@"CollectionsWidth"];
        panes.listWidth = [defaults doubleForKey:@"NotesWidth"];
        panes.navigationHidden = [defaults boolForKey:@"CollectionsHidden"];
        panes.listHidden = [defaults boolForKey:@"NotesHidden"];
        [self connectKeyViews];
        [self appearance:nil];
    }
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [search setDelegate:nil]; [titleField setDelegate:nil]; [collection setDelegate:nil];
    [statusText release]; [layerName release];
    [library release]; [notes release]; [currentID release]; [filter release]; [memberships release];
    [favorites release]; [favoriteButtons release];
    [drawingOptions release]; [tools release]; [tool release]; [ink release]; [positions release]; [query release];
    [navigationListVisit release]; [navigationDetailVisit release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [super resizeSubviewsWithOldSize:old];
    if (review) {
        if ([collection currentEditor]) detailsOpen=YES;
        [self arrange];
    }
}
- (void)appearance:(NSNotification *)note {
    scale = MAX(1,MIN(2,[[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]));
    for (NSView *view in [self subviews]) {
        if ([view isKindOfClass:[LMBarButton class]]) {
            LMBarButton *b = (LMBarButton *)view;
            [b configure:[b command] label:[b title] selected:[b accessibilitySelected] palette:LMPaletteCurrent()];
            [b setFont:LMFont(LMTypeActionSize*scale,NO)];
        } else if ([view isKindOfClass:[NSTextField class]]) {
            NSTextField *f = (NSTextField *)view;
            BOOL heading = f==libraryHeading || f==listHeading;
            [f setTextColor:LMColorInk()]; [f setBackgroundColor:LMColorFieldBg()];
            [f setFont:LMFont((heading ? LMTypeHeadingSize : f==titleField ? LMTypeTitleSize : LMTypeLabelSize)*scale,
                              heading || f==titleField)];
        }
    }
    if (penMenu) [self dismissInk];
    if (!chooser) [self refreshInk];
    [list setNeedsDisplay:YES]; [folders setNeedsDisplay:YES];
    [self arrange];
}
- (NSInteger)currentTip {
    return [tool isEqual:@"highlighter"] ? LNTipCount-1 : penTip;
}
- (void)refreshInk {
    NSInteger tip = [self currentTip];
    NSString *name = LNInkName(ink);
    NSInteger width = LNWidthIndex(strokeWidth);
    NSString *size = width==NSNotFound ? @"" : LNWidthNames[width];
    NSString *summary = [NSString stringWithFormat:@"%@ · %@",size,name];
    [(LNInkButton *)color setSymbol:nil color:LNInkColor(ink,tipIDs[tip]) width:strokeWidth];
    [color setToolTip:[NSString stringWithFormat:@"Ink color, %@ · %@ · %@ · %@",name,tipNames[tip],size,smoothingNames[smoothing]]];
    LNInkButton *pen = [tools firstObject];
    [pen setSymbol:tipIDs[penTip] color:LNInkColor(ink,tipIDs[penTip]) width:strokeWidth];
    [pen setToolTip:[NSString stringWithFormat:@"%@ · %@ · %@",tipNames[penTip],size,name]];
    for (NSUInteger i=0; i<[favorites count]; i++)
        [self configureFavorite:[favoriteButtons objectAtIndex:i] at:i];
    if (chooser) [chooser displayTip:tip width:strokeWidth color:ink smoothing:smoothing title:summary
        nib:[(LNCanvas *)canvas nibAngle] saved:[favorites containsObject:[self currentFavorite]]];
}
- (void)setInkWidth:(CGFloat)width { strokeWidth=width; [self refreshInk]; }
- (void)setInkColor:(NSString *)hex {
    NSString *next = [hex uppercaseString] ?: @"";
    [next retain]; [ink release]; ink = next;
    [self refreshInk];
}
- (void)setSmoothing:(NSInteger)level {
    smoothing = MAX(LMInkRaw,MIN(LMInkSteady,level));
    [self refreshInk];
}
- (void)setOption:(NSString *)option enabled:(BOOL)enabled {
    if (enabled) [drawingOptions addObject:option]; else [drawingOptions removeObject:option];
}
- (void)setTool:(NSString *)name {
    if ([tool isEqual:name]) return;
    [tool release]; tool = [name copy];
    NSInteger tip = LNTip(tool);
    NSString *active = tool;
    if (tip!=NSNotFound && ![tool isEqual:@"highlighter"]) { penTip=tip; active=@"pen"; }
    NSString *shapesTitle = @"Shapes";
    for (NSInteger i=0; i<LNShapeCount; i++) if ([tool isEqual:shapeIDs[i]]) {
        active=@"shapes"; shapesTitle=[@"Shapes, " stringByAppendingString:shapeNames[i]];
    }
    for (LNInkButton *b in tools) {
        [b configure:[b command] label:@"" selected:[active isEqual:[b command]] palette:LMPaletteCurrent()];
        if ([[b command] isEqual:@"shapes"]) {
            [b setSymbol:[b accessibilitySelected] ? tool : nil color:nil width:0];
            [b setToolTip:shapesTitle];
        }
    }
    if (review) [self arrange];
    if (!chooser) [self refreshInk];
}
// Keep these actions in the responder chain ahead of the window's own
// undo manager. An active text editor still gets the first chance.
- (void)undo:(id)sender { [delegate workspaceAction:@"undo" value:nil]; }
- (void)redo:(id)sender { [delegate workspaceAction:@"redo" value:nil]; }
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (sel_isEqual([item action],@selector(undo:))) return [undo isEnabled];
    if (sel_isEqual([item action],@selector(redo:))) return [redo isEnabled];
    return YES;
}
- (void)setCanUndo:(BOOL)canUndo redo:(BOOL)canRedo {
    [undo setEnabled:canUndo]; [redo setEnabled:canRedo];
}
- (void)setHasSelection:(BOOL)selected {
    if (selectedObjects==selected) return;
    if (penMenu) [self dismissInk];
    selectedObjects=selected;
    [self arrange];
}
- (CGFloat)canvasBottomInset {
    NSView *bottom = [review isHidden] ? (NSView *)palette : review;
    return MAX(0,NSMaxY([canvas frame])-NSMinY([bottom frame]));
}
- (void)showProposal:(NSString *)message draftTitle:(NSString *)title {
    if ([message length]) [self dismissInk];
    if (draftPreview || title) {
        draftPreview = title != nil;
        [titleField setEditable:!draftPreview];
        NSString *name = title ?: [list nameForKey:currentID] ?: @"";
        [titleField setStringValue:name];
        [titleField setToolTip:name];
    }
    [review show:message];
    [create setPrimary:![message length]];
    [self arrange];
}
- (void)showMessage:(NSString *)message {
    [notice show:message];
    [self arrange];
}

- (void)refreshList {
    NSMutableArray *ids = [NSMutableArray array], *names = [NSMutableArray array];
    NSMutableArray *lines = [NSMutableArray array], *facts = [NSMutableArray array];
    for (NSDictionary *note in notes) {
        NSArray *groups = [note objectForKey:@"collections"];
        BOOL allowed = [[note objectForKey:@"shared"] boolValue];
        NSString *preview = [library preview:note scope:filter query:query];
        if (!preview) continue;
        NSString *title = [note objectForKey:@"title"];
        NSString *labels = [groups componentsJoinedByString:@", "];
        NSArray *objects = [note objectForKey:@"objects"];
        if ([preview length] > 160) preview = [preview substringToIndex:NSMaxRange([preview rangeOfComposedCharacterSequenceAtIndex:159])];
        preview = LNTrim([[preview componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]
                          componentsJoinedByString:@" "]);
        [ids addObject:[note objectForKey:@"id"]];
        [names addObject:[title length] ? title : @"Untitled"];
        [lines addObject:[preview length] ? preview : [objects count] ? @"Drawing" : @"Blank note"];
        NSString *fact = [labels length] ? labels : @"Unfiled";
        if ([note objectForKey:@"source"]) fact = [@"Linked  ·  " stringByAppendingString:fact];
        [facts addObject:allowed ? [@"Agent access  ·  " stringByAppendingString:fact] : fact];
    }
    NSString *empty = [ids count] ? nil : [query length] ? @"No matching notes" : @"No notes here";
    [list present:ids labels:names previews:lines details:facts selected:currentID empty:empty];
    if (navigationListVisit && ![navigationListVisit isEqual:[self navigationListKey]]) {
        [navigationListVisit release]; navigationListVisit = nil;
    }
    if (navigationDetailVisit && (![ids containsObject:currentID] ||
        ![navigationDetailVisit isEqual:[self navigationDetailKey]])) {
        [navigationDetailVisit release]; navigationDetailVisit = nil;
    }
    [listHeading setStringValue:[folders nameForKey:filter] ?: @"All Notes"];
    [listHeading setToolTip:[listHeading stringValue]];
    [self arrange];
}
- (void)updateNotes:(NSArray *)values current:(NSString *)identifier {
    BOOL changed = ![currentID isEqual:identifier];
    [values retain]; [notes release]; notes = values;
    NSString *next = [identifier copy]; [currentID release]; currentID = next;
    [library update:notes];
    NSArray *keys = [library keys];
    NSMutableArray *names = [NSMutableArray array], *facts = [NSMutableArray array];
    for (NSString *key in keys) {
        [names addObject:[library title:key]];
        [facts addObject:LMFormatInteger([library count:key])];
    }
    NSDictionary *current = nil;
    for (NSDictionary *note in notes) if ([[note objectForKey:@"id"] isEqual:currentID]) { current=note; break; }
    captured = [current objectForKey:@"capture"] != nil;
    if (![keys containsObject:filter]) { [filter release]; filter = @"all"; }
    [folders present:keys labels:names previews:nil details:facts selected:filter empty:nil];
    if (changed) {
        [self dismissInk];
        if ([titleField currentEditor]) [titleField abortEditing];
        if ([collection currentEditor]) [collection abortEditing];
        [collection setStringValue:@""];
        [add setEnabled:NO];
        [review show:nil]; [create setPrimary:YES];
    }
    if (changed || ![titleField currentEditor]) [titleField setStringValue:[current objectForKey:@"title"] ?: @""];
    [titleField setToolTip:[current objectForKey:@"title"] ?: @"Note title"];
    [memberships release]; memberships = [[current objectForKey:@"collections"] copy];
    [file setToolTip:[memberships count] ? [memberships componentsJoinedByString:@", "] : @"Manage collections"];
    shared = [[current objectForKey:@"shared"] boolValue];
    [share configure:@"Allow Agent Access" label:[share title] selected:shared palette:LMPaletteCurrent()];
    [share setIcon:shared ? LMIconChip : LMIconLock];
    [share setToolTip:shared ? @"Agent access is on. Agents can read text and geometry, render selected shapes and suggest changes. Click to turn off."
                            : @"Allow Agent Access to share text and geometry, render selected shapes and review suggested edits."];
    NSString *active=[current objectForKey:@"activeLayer"] ?: @"base";
    NSString *layerTitle=nil;
    for (NSDictionary *row in [current objectForKey:@"layers"])
        if ([[row objectForKey:@"id"] isEqual:active]) layerTitle=[row objectForKey:@"title"];
    [layerName release]; layerName=[layerTitle copy];
    [studio setToolTip:layerName ? [@"Notebook Tools · " stringByAppendingString:layerName] : @"Notebook Tools"];
    NSString *style = [current objectForKey:@"paper"] ?: @"plain";
    NSString *name = [[style componentsSeparatedByString:@":"] lastObject];
    name = [name capitalizedString];
    [paper configure:style label:name selected:NO palette:LMPaletteCurrent()];
    [paper setIcon:[style isEqual:@"grid"] ? LMIconGrid : [style isEqual:@"ruled"] ? LMIconList : LMIconDocument];
    NSString *kind = [style hasPrefix:@"notebook:"] ? @"Paper, Notebook · " : @"Paper, ";
    [paper setToolTip:[kind stringByAppendingString:name]];
    if (changed && current && !selecting) {
        // Keep a collection open when creating or following a link within it.
        if (![filter hasPrefix:@"folder/"] || ![library preview:current scope:filter query:nil]) {
            [filter release]; filter = @"all";
            [folders publishRows:keys selected:filter];
        }
        [query release]; query = @"";
        [search setStringValue:@""];
    }
    if (!current) { focused = NO; page = LMList; }
    [self refreshList];
    if (changed && current) [list reveal:currentID];
}

- (LMColumnOptions)columnOptions {
    return (LMColumnOptions){.hasNavigation=!focused,.hasList=!focused,.rtl=LMViewIsRTL(self),
        .page=page,.navigationMin=ceil(LMLayoutNavigationMin*scale),
        .listMin=ceil(LMLayoutListMin*scale),.detailMin=ceil(LMLayoutDetailMin*scale)};
}
- (BOOL)singlePage {
    return !focused && LMSinglePage([self bounds],[self columnOptions],YES);
}
// Reference replaces the two browsing columns until the reader explicitly
// unfolds them. Never persist this automatic transition as a preference.
- (void)setReadingBeside:(BOOL)reading {
    if (reading && !panes.listHidden) {
        foldedForReference=YES;
        panes.listHidden=YES;
    } else if (!reading && foldedForReference) {
        foldedForReference=NO;
        panes.listHidden=NO;
    }
    [self showDetail];
}
- (void)savePanes {
    foldedForReference=NO;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setDouble:panes.navigationWidth forKey:@"CollectionsWidth"];
    [defaults setDouble:panes.listWidth forKey:@"NotesWidth"];
    [defaults setBool:panes.navigationHidden forKey:@"CollectionsHidden"];
    [defaults setBool:panes.listHidden forKey:@"NotesHidden"];
}
- (void)resizePane:(LMPane)pane by:(CGFloat)delta finished:(BOOL)finished {
    BOOL nav = pane==LMNavigation;
    LMColumnOptions o = [self columnOptions];
    if (resizing && pane!=resizingPane) return;
    if (!resizing) {
        if (finished || delta) return;
        resizing=YES;
        resizingPane=pane;
        dragStart = panes;
        startWidth = NSWidth(nav ? columns.navigation : columns.list);
        maxWidth = NSWidth([self bounds])-o.detailMin-NSWidth(nav ? columns.list : columns.navigation);
    }
    CGFloat limit = nav ? LMLayoutNavigationMax : LMLayoutListMax;
    panes = LMTrackPane(self,self,@selector(arrange),dragStart,pane,startWidth,delta,
        nav ? o.navigationMin : o.listMin,MIN(maxWidth,limit),finished);
    if (finished) { resizing=NO; if (delta) [self savePanes]; }
    [self arrange];
}
- (void)resetSidebar {
    panes = (LMPanePreferences){0};
    [self savePanes];
    focused = NO;
    [self showDetail];
}
- (void)toggleSidebar {
    if (focused) { [self toggleFocus]; return; }
    if ([self singlePage]) {
        if (page==LMDetail) [self goBack]; else [self showDetail];
        return;
    }
    BOOL restore = panes.listHidden || panes.navigationHidden;
    panes.listHidden = !restore;
    panes.navigationHidden = NO;
    [self savePanes];
    [self showDetail];
}
- (void)layoutPalette:(NSRect)stage {
    if (!currentID || NSIsEmptyRect(stage)) return;
    [palette setHidden:NO];
    // At the minimum width, six touch targets still fit with compact margins.
    CGFloat inset = NSWidth(stage) < LMLayoutDetailMin ? LMSpace3 : LMSpace4;
    CGFloat room = NSWidth(stage)-2*inset;
    [palette setTouchTargets:YES];
    [selection setHidden:!selectedObjects];
    [more setHidden:YES];
    for (LMBarButton *b in tools) [b setHidden:NO];
    // Saved inks have fixed slots. At compact widths they remain available
    // under the star, leaving the active tool and Undo within reach.
    for (LNInkButton *b in favoriteButtons) [b setHidden:YES];
    for (NSUInteger i=0; i<[favorites count]; i++) {
        LNInkButton *b = [favoriteButtons objectAtIndex:i];
        [b setHidden:NO];
        if ([palette fittingSize].width>room) { [b setHidden:YES]; break; }
    }
    // Keep the chosen tool on the bar even when it came from the menu.
    for (LMBarButton *b in [tools reverseObjectEnumerator]) {
        if ([palette fittingSize].width <= room) break;
        if ([b accessibilitySelected]) continue;
        [more setHidden:NO];
        [b setHidden:YES];
    }
    if ([palette fittingSize].width>room) [selection setHidden:YES];
    [palette placeInBounds:stage inset:inset];
    [palette layoutItems];
    [penMenu placeIn:stage above:[palette frame]];
    if (chooser) {
        [chooser placeAbove:[palette frame] inPane:stage scale:scale];
        [self refreshInk];
    }
}
- (void)layoutList:(NSRect)r height:(CGFloat)h rtl:(BOOL)rtl {
    BOOL visible = !NSIsEmptyRect(r);
    BOOL collapsed = NSIsEmptyRect(columns.navigation);
    [listHeading setHidden:!visible]; [search setHidden:!visible]; [searchOptions setHidden:!visible]; [create setHidden:!visible];
    [browse setHidden:!visible || !collapsed];
    if (!visible) { [list fit:NSZeroRect scale:scale]; return; }
    CGFloat w = NSWidth(r), inset = LMSpace4, y = LMSpace3;
    CGFloat available = w-2*inset;
    [browse setIcon:[self singlePage] ? LMIconBack : LMIconFolder];
    [create setTitle:@"New Note"];
    if ([create fittingSize].width + LMSpace2 + (collapsed ? [browse fittingSize].width : LMSizeButtonMinWidth*scale) > available)
        [create setTitle:@""];
    CGFloat cw = MAX(h,[create fittingSize].width);
    LNPlace(create,LNBox(r,w-inset-cw,y,cw,h,rtl));
    if (collapsed) {
        LNPlace(browse,LNBox(r,inset,y,MIN([browse fittingSize].width,available-cw-LMSpace2),h,rtl));
        y += h+LMSpace1;
    }
    CGFloat headingH = ceil(LMTypeHeadingHeight*scale);
    LNPlace(listHeading,LNBox(r,inset,y+floor((h-headingH)/2),available-(collapsed ? 0 : cw+LMSpace2),headingH,rtl));
    y += h+LMSpace2;
    CGFloat sw = available-h-LMSpace1;
    CGFloat fieldH = MAX(LMSizeControl,ceil(LMTypeLabelHeight*scale)+LMSpace3);
    NSString *hint = @"Search notes or #tags";
    if ([[search font] widthOfString:hint]+2*LMSizeControl>sw) hint = @"Search notes";
    [[search cell] setPlaceholderString:hint];
    LNPlace(search,LNBox(r,inset,y+floor((h-fieldH)/2),sw,fieldH,rtl));
    LNPlace(searchOptions,LNBox(r,w-inset-h,y,h,h,rtl));
    y += h+LMSpace2;
    [list fit:LNBox(r,0,y,w-LMStrokeRule,NSHeight(r)-y,rtl) scale:scale];
}
- (void)setProjectStatus:(NSString *)status {
    if (statusText==status || [statusText isEqual:status]) return;
    [statusText release]; statusText=[status copy];
    BOOL changed=status && ![status isEqual:@"Sources unchanged"] && ![status isEqual:@"Project sources"];
    [projectStatus configure:@"Project Sources" label:status ?: @"" selected:changed palette:LMPaletteCurrent()];
    [projectStatus setIcon:changed ? LMIconUpdates : LMIconFolder];
    [projectStatus setToolTip:status ?: @"Project Sources"];
    [self arrange];
}
- (void)layoutDetail:(NSRect)r height:(CGFloat)h rtl:(BOOL)rtl {
    BOOL visible = !NSIsEmptyRect(r) && currentID;
    BOOL compact = [self singlePage];
    // On one page, give a review the same room as a new draft. At large
    // text sizes the editing tools would otherwise cover the entire preview.
    BOOL previewing = draftPreview || ([review hasMessage] && (compact || focused));
    BOOL metadata = !previewing && !focused && (!compact || detailsOpen);
    BOOL pageButton = !metadata && !previewing && [[paper command] hasPrefix:@"notebook:"] &&
        (focused || NSWidth(r)>=2*LMSpace3+(5+canReturn)*(h+LMSpace1)-LMSpace1);
    [details setHidden:!visible || !compact || previewing];
    [back setHidden:!visible || focused];
    [connections setHidden:!visible || previewing];
    [studio setHidden:YES]; [projectStatus setHidden:YES];
    [returnLink setHidden:!visible || !canReturn || previewing];
    [focus setHidden:!visible]; [titleField setHidden:!visible];
    for (NSView *v in [NSArray arrayWithObjects:file,collection,add,paper,share,nil]) [v setHidden:!visible || !metadata];
    [canvas setHidden:!visible]; [palette setHidden:!visible];
    if (!visible) { [self dismissInk]; [review setHidden:YES]; return; }
    CGFloat w = NSWidth(r), inset = LMSpace3, x = inset, end = w-inset;
    CGFloat y = LMSpace2, titleH = MAX(h,ceil(LMTypeTitleHeight*scale)+LMSpace2);
    CGFloat buttonY = y + floor((titleH-h)/2);
    CGFloat reserved = (previewing ? 1 : 2 + compact + canReturn + pageButton)*(h+LMSpace1);
    if (!focused) {
        BOOL reveal = panes.navigationHidden || panes.listHidden;
        NSString *label = compact ? @"Back to notes" : reveal ? @"Show Sidebar" : @"Hide Sidebar";
        [back configure:label label:compact ? @"Notes" : @"" selected:!compact && !reveal palette:LMPaletteCurrent()];
        [back setIcon:compact ? LMIconBack : LMIconSidebarLeading];
        [back setToolTip:[label stringByAppendingString:@" (Ctrl+B)"]];
        CGFloat bw = MAX(h,[back fittingSize].width);
        if (compact && end-x-bw < LMSizeTabHeaderMin*scale+reserved) { [back setTitle:@""]; bw=h; }
        LNPlace(back,LNBox(r,x,buttonY,bw,h,rtl)); x += bw+LMSpace1;
    }
    if (canReturn && !previewing) {
        LNPlace(returnLink,LNBox(r,x,buttonY,h,h,rtl)); x += h+LMSpace1;
    }
    if (compact && !previewing) {
        [details configure:@"Note details" label:@"" selected:detailsOpen palette:LMPaletteCurrent()];
        [details setToolTip:shared ? @"Note details, agent access is on" : @"Note details"];
        [details setIcon:shared ? LMIconChip : LMIconSliders];
        end -= h;
        LNPlace(details,LNBox(r,end,buttonY,h,h,rtl));
        end -= LMSpace1;
    }
    if (pageButton) {
        [paper setTitle:@""];
        end -= h;
        LNPlace(paper,LNBox(r,end,buttonY,h,h,rtl));
        end -= LMSpace1;
    }
    [focus configure:focused ? @"Leave focus mode" : @"Focus mode" label:focused ? @"Done" : @"Focus"
            selected:focused palette:LMPaletteCurrent()];
    if (end-x < LMSizeTabHeaderMin*scale+[focus fittingSize].width+h+LMSpace1) [focus setTitle:@""];
    CGFloat focusWidth = MAX(h,[focus fittingSize].width);
    end -= focusWidth;
    LNPlace(focus,LNBox(r,end,buttonY,focusWidth,h,rtl));
    if (!previewing) {
        end -= h+LMSpace1;
        LNPlace(connections,LNBox(r,end,buttonY,h,h,rtl));
    }
    if (!previewing && !focused) {
        CGFloat room=end-x-LMSizeButtonMinWidth*scale-LMSpace1;
        for (LMBarButton *button in [NSArray arrayWithObjects:studio,projectStatus,nil]) {
            if (room<h+LMSpace1 || (button==projectStatus && !statusText)) break;
            NSString *label=button==studio ? layerName : statusText;
            [button setTitle:label ?: @""];
            CGFloat width=MAX(h,[button fittingSize].width);
            CGFloat reserve=button==studio && statusText ? h+LMSpace1 : 0;
            if (width+LMSpace1+reserve>room || width>LMSizeTabHeaderMin*2 || compact) {
                width=h; [button setTitle:@""];
            }
            [button setHidden:NO];
            end-=width+LMSpace1; room-=width+LMSpace1;
            LNPlace(button,LNBox(r,end,buttonY,width,h,rtl));
        }
    }
    if (end-x-LMSpace1<LMSizeButtonMinWidth*scale) {
        x = inset; end = w-inset;
        y += titleH+LMSpace1;
    }
    LNPlace(titleField,LNBox(r,x,y,end-x-LMSpace1,titleH,rtl));
    y += titleH+LMSpace2;
    if (metadata) {
        CGFloat gap = LMSpace1;
        end = w-inset;
        [share setTitle:shared ? @"Agent Access On" : @"Allow Agent Access"];
        NSString *style = [[[paper command] componentsSeparatedByString:@":"] lastObject];
        [paper setTitle:[style capitalizedString]];
        NSString *first = [memberships count] ? [memberships objectAtIndex:0] : @"";
        [file setTitle:first];
        CGFloat minimum = 2*h+LMSizeButtonMinWidth*scale+4*gap;
        if (NSWidth(r)-2*inset < minimum+[paper fittingSize].width+[share fittingSize].width) [share setTitle:@""];
        if (NSWidth(r)-2*inset < minimum+LMSpace7+[paper fittingSize].width+MAX(h,[share fittingSize].width)) [paper setTitle:@""];
        CGFloat sw = MAX(h,[share fittingSize].width), pw = MAX(h,[paper fittingSize].width);
        end -= sw; LNPlace(share,LNBox(r,end,y,sw,h,rtl));
        end -= gap+pw; LNPlace(paper,LNBox(r,end,y,pw,h,rtl));
        end -= gap+h; LNPlace(add,LNBox(r,end,y,h,h,rtl));
        if ([file fittingSize].width+LMSizeTabHeaderMin*scale+2*gap > end-inset) [file setTitle:@""];
        CGFloat fw = MAX(h,[file fittingSize].width);
        LNPlace(file,LNBox(r,inset,y,fw,h,rtl));
        x = inset+fw+gap;
        CGFloat available = MIN(LMLayoutSettingsFormMax,end-x-gap);
        NSString *prompt = @"Add to collection";
        if ([[collection font] widthOfString:prompt]+2*LMSizeFieldPad > available) prompt = @"Collection";
        if ([[collection font] widthOfString:prompt]+2*LMSizeFieldPad > available) prompt = @"Add";
        [[collection cell] setPlaceholderString:prompt];
        CGFloat fieldH = MAX(LMSizeControl,ceil(LMTypeLabelHeight*scale)+LMSpace3);
        LNPlace(collection,LNBox(r,x,y+floor((h-fieldH)/2),available,fieldH,rtl));
        y += h+LMSpace3;
    }
    NSRect stage = LNBox(r,0,y,w,MAX(1,NSHeight(r)-y),rtl);
    // A fitted canvas reads both overlays during its resize callback.
    // Place them first so a rotation never reserves the old window height.
    NSRect available = stage;
    if (previewing) {
        [self dismissInk];
        [palette setHidden:YES];
        available.size.height = MAX(1,NSHeight(stage)-LMSpace4);
    } else {
        [self layoutPalette:stage];
        available.size.height = MAX(1,NSMinY([palette frame])-NSMinY(stage)-LMSpace2);
    }
    [review placeIn:available scale:scale];
    LNPlace(canvas,stage);
}
- (void)arrange {
    BOOL rtl = LMViewIsRTL(self);
    LMColumnOptions options = [self columnOptions];
    NSRect bounds = [self bounds];
    columns = LMAnimatedColumns(self,self,@selector(arrange),bounds,options,panes,YES);
    BOOL split = !focused && ![self singlePage];
    BOOL canRestoreNav = split && !panes.listHidden && panes.navigationHidden &&
        NSWidth(bounds)>=options.navigationMin+options.listMin+options.detailMin;
    if (canRestoreNav) [navDivider placeFoldedInBounds:bounds rtl:rtl];
    else [navDivider placeAt:rtl ? NSMinX(columns.navigation) : NSMaxX(columns.navigation)
                     inBounds:bounds rtl:rtl visible:split && !NSIsEmptyRect(columns.navigation)];
    if (split && panes.listHidden) [listDivider placeFoldedInBounds:bounds rtl:rtl];
    else [listDivider placeAt:rtl ? NSMinX(columns.list) : NSMaxX(columns.list)
                      inBounds:bounds rtl:rtl visible:split && !NSIsEmptyRect(columns.list)];
    CGFloat h = MAX([self singlePage] ? LMSizeTouchTarget : LMSizeControl,ceil(LMTypeLabelHeight*scale)+LMSpace3);
    NSRect nav = columns.navigation;
    CGFloat header = ceil(LMTypeHeadingHeight*scale);
    LNPlace(libraryHeading,LNBox(nav,LMSpace4,LMSpace3+floor((h-header)/2),NSWidth(nav)-2*LMSpace4,header,rtl));
    CGFloat top = LMSpace3+h+LMSpace2;
    [folders fit:LNBox(nav,0,top,NSWidth(nav)-LMStrokeRule,NSHeight(nav)-top,rtl) scale:scale];
    [self layoutList:columns.list height:h rtl:rtl];
    [self layoutDetail:columns.detail height:h rtl:rtl];
    NSRect area = NSIsEmptyRect(columns.detail) ? [self bounds] : columns.detail;
    area.size.height -= LMSpace4;
    if (![palette isHidden]) area.size.height = NSMinY([palette frame])-LMSpace2;
    if (![review isHidden]) area.size.height = NSMinY([review frame])-LMSpace2;
    [notice placeIn:area scale:scale];

    id responder = [[self window] firstResponder];
    if ([responder isKindOfClass:[NSView class]] && [responder isDescendantOf:self] &&
        [responder isHiddenOrHasHiddenAncestor]) {
        NSView *destination = ![canvas isHidden] ? canvas : ![list isHiddenOrHasHiddenAncestor] ? list : folders;
        [[self window] makeFirstResponder:destination];
    }
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    [LMColorWindowBg() setFill]; NSRectFill(dirty);
    BOOL rtl = LMViewIsRTL(self);
    NSRect panels[] = {columns.navigation,columns.list};
    for (int i=0; i<2; i++) {
        NSRect r = panels[i];
        if (NSIsEmptyRect(r)) continue;
        [(i ? LMColorSurfaceBg() : LMColorSidebarBg()) setFill]; NSRectFill(r);
        [LMColorBorder() setFill];
        NSRectFill(LNBox(r,NSWidth(r)-LMStrokeRule,0,LMStrokeRule,NSHeight(r),rtl));
    }
    if (![canvas isHidden]) {
        NSRect r = [canvas frame];
        [LMColorBorder() setFill]; NSRectFill(NSMakeRect(NSMinX(r),NSMinY(r)-LMStrokeRule,NSWidth(r),LMStrokeRule));
    } else if (!NSIsEmptyRect(columns.detail)) {
        NSRect r = columns.detail;
        LMDrawLabel(@"Choose a note or create a new one.",NSInsetRect(r,LMSpace6,LMSpace6),
                    LMFont(LMTypeBodySize*scale,NO),LMColorMuted());
    }
}

- (void)showInbox {
    [filter release]; filter = [LNFolderKey(@"Inbox") copy];
    [query release]; query = @"";
    [search setStringValue:@""];
    [folders publishRows:[folders lumenAccessibilityItemIDs] selected:filter];
    [self refreshList]; [list reveal:currentID];
    [self showDetail];
}
- (void)setReturnTitle:(NSString *)title {
    BOOL wasVisible = canReturn;
    canReturn = title!=nil;
    if (canReturn) [returnLink setToolTip:[NSString stringWithFormat:@"Return to %@", title]];
    if (wasVisible!=canReturn) [self arrange];
}
- (BOOL)canSaveSearch { return [library canSave:query scope:filter]; }
- (void)saveSearch {
    NSString *key = [library save:query scope:filter];
    if (!key) return;
    [self updateNotes:notes current:currentID];
    [self choose:key from:folders enter:YES];
    [folders reveal:key];
}
- (void)focusSearch {
    focused = NO; page = LMList;
    if (![self singlePage] && panes.listHidden) { panes.listHidden=NO; [self savePanes]; }
    [self arrange];
    [[self window] makeFirstResponder:search];
    [search selectText:self];
}
- (void)showDetail {
    if (!currentID) return;
    [navigationDetailVisit release]; navigationDetailVisit = nil;
    page = LMDetail;
    [self arrange];
    [[self window] makeFirstResponder:canvas];
}
- (void)toggleFocus {
    if (!currentID) return;
    focused = !focused;
    [self showDetail];
}
- (BOOL)navigationOverlayOpen { return chooser || penMenu; }
- (BOOL)showingNoteDetail { return ![self singlePage] || page == LMDetail; }
- (NSArray *)navigationListKey {
    return [NSArray arrayWithObjects:filter ?: @"", query ?: @"", nil];
}
- (NSArray *)navigationDetailKey {
    return currentID ? [[self navigationListKey] arrayByAddingObject:currentID] : nil;
}
- (id)navigationIdentity {
    return [NSArray arrayWithObjects:[NSNumber numberWithInteger:page], [NSNumber numberWithBool:focused],
        [self navigationDetailKey] ?: [self navigationListKey], nil];
}
- (NSString *)paneNavigationTitle:(NSInteger)direction {
    if (resizing) return nil;
    if (focused) return direction == LMNavigateBack ? @"Browse Notes" : nil;
    if (direction == LMNavigateBack && [self singlePage]) {
        if (page == LMDetail) return @"Notes";
        if (page == LMList) return @"Collections";
    }
    if (direction == LMNavigateForward) {
        if (page == LMNavigation && [navigationListVisit isEqual:[self navigationListKey]]) return @"Notes";
        if (page == LMList && [navigationDetailVisit isEqual:[self navigationDetailKey]])
            return [list nameForKey:currentID];
    }
    return nil;
}
- (void)navigatePane:(NSInteger)direction {
    if (![self paneNavigationTitle:direction]) return;
    if (direction == LMNavigateBack) {
        if (focused) { [self toggleFocus]; return; }
        if (page == LMDetail) {
            [navigationDetailVisit release];
            navigationDetailVisit = [list nameForKey:currentID] ? [[self navigationDetailKey] copy] : nil;
            page = LMList;
        } else {
            [navigationListVisit release];
            navigationListVisit = [[self navigationListKey] copy];
            page = LMNavigation;
        }
    } else if (page == LMNavigation) {
        [navigationListVisit release]; navigationListVisit = nil;
        page = LMList;
    } else {
        [self showDetail];
        return;
    }
    [self arrange];
    [[self window] makeFirstResponder:page == LMNavigation ? folders : list];
    if (page == LMNavigation) [folders reveal:filter]; else [list reveal:currentID];
}
- (BOOL)goBack {
    if (chooser || penMenu) { [self dismissInk]; return YES; }
    if ([self paneNavigationTitle:LMNavigateBack] && ![search currentEditor]) {
        [self navigatePane:LMNavigateBack];
        return YES;
    }
    if (![self singlePage] && panes.listHidden) { [self toggleSidebar]; return YES; }
    if ([search currentEditor] && [query length]) {
        [search setStringValue:@""];
        [[search currentEditor] setString:@""];
        [self controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:search]];
        return YES;
    }
    if (page == LMNavigation && [self singlePage]) return NO;
    if (([self singlePage] && page == LMList) || [[self window] firstResponder] == list) {
        if (NSIsEmptyRect(columns.navigation) && ![self singlePage]) return NO;
        page = LMNavigation;
        [self arrange];
        [[self window] makeFirstResponder:folders];
        [folders reveal:filter];
    } else {
        page = LMList;
        [self arrange];
        [[self window] makeFirstResponder:list];
        [list reveal:currentID];
    }
    return YES;
}
- (void)keyDown:(NSEvent *)event {
    NSString *key = [event charactersIgnoringModifiers];
    unichar c = [key length] ? [key characterAtIndex:0] : 0;
    if (c == NSF6FunctionKey) {
        NSWindow *window = [self window];
        NSMutableArray *views = [NSMutableArray array];
        for (NSView *v in [NSArray arrayWithObjects:folders,list,canvas,nil])
            if (![v isHiddenOrHasHiddenAncestor]) [views addObject:v];
        NSInteger n = [views count];
        if (!n) return;
        NSInteger i = [views indexOfObjectIdenticalTo:[window firstResponder]];
        if (i == NSNotFound) i = [search currentEditor] ? [views indexOfObjectIdenticalTo:list] : n-1;
        [window makeFirstResponder:[views objectAtIndex:(i+n+(([event modifierFlags]&NSShiftKeyMask) ? -1 : 1))%n]];
        return;
    }
    if (c == 27 && [self goBack]) return;
    [super keyDown:event];
}
- (void)choose:(NSString *)key from:(LNRows *)rows enter:(BOOL)enter {
    if (rows == folders) {
        if (![filter isEqual:key]) {
            [positions setObject:[NSValue valueWithPoint:[list visibleRect].origin] forKey:filter];
            [filter release]; filter = [key copy];
            [folders publishRows:[folders lumenAccessibilityItemIDs] selected:filter];
            [query release]; query = @"";
            [search setStringValue:@""];
            [self refreshList];
            NSValue *position = [positions objectForKey:filter];
            [list scrollPoint:position ? [position pointValue] : NSZeroPoint];
        }
        if (enter) {
            [navigationListVisit release]; navigationListVisit = nil;
            [navigationDetailVisit release]; navigationDetailVisit = nil;
            page = LMList;
            [self arrange];
            [[self window] makeFirstResponder:list];
        }
    } else {
        page = LMList;
        if (![key isEqual:currentID]) {
            selecting = YES;
            [delegate workspaceAction:@"open" value:key];
            selecting = NO;
        }
        if (enter && [currentID isEqual:key]) [self showDetail];
    }
}
- (void)controlTextDidChange:(NSNotification *)note {
    if ([note object] == collection) [add setEnabled:[LNTrim([collection stringValue]) length]>0];
    if ([note object] != search) return;
    NSString *s = LNTrim([search stringValue]);
    if ([query isEqual:s]) return;
    if (![query length]) [positions setObject:[NSValue valueWithPoint:[list visibleRect].origin] forKey:filter];
    [query release]; query = [s copy];
    [self refreshList];
    NSValue *position = [positions objectForKey:filter];
    [list scrollPoint:[query length] || !position ? NSZeroPoint : [position pointValue]];
}
- (void)controlTextDidEndEditing:(NSNotification *)note {
    if ([note object] == titleField && currentID) {
        NSString *name = LNTrim([titleField stringValue]);
        for (NSDictionary *row in notes) {
            if (![[row objectForKey:@"id"] isEqual:currentID]) continue;
            NSString *old = [row objectForKey:@"title"];
            if (![name length] || [name isEqual:old]) [titleField setStringValue:old ?: @""];
            else [delegate workspaceAction:@"title" value:name];
            break;
        }
    }
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)editor doCommandBySelector:(SEL)selector {
    if (sel_isEqual(selector,@selector(cancelOperation:))) {
        if (control==search) return [self goBack];
        if (control==titleField || control==collection) {
            [control abortEditing];
            [[self window] makeFirstResponder:canvas];
            return YES;
        }
    }
    BOOL enter = sel_isEqual(selector,@selector(insertNewline:));
    if (control==search && (enter || sel_isEqual(selector,@selector(moveDown:)))) {
        if ([[list lumenAccessibilityItemIDs] count]) {
            if ([list lumenAccessibilityFocusAtIndex:0]) {
                if (enter) [list activateRow:0];
                else [list selectRow:0];
            }
        }
        return YES;
    }
    if (enter && control==collection) { [self pressed:add]; return YES; }
    if (enter && control==titleField) { [[self window] makeFirstResponder:canvas]; return YES; }
    return NO;
}

- (void)addEntry:(NSString *)label to:(NSMenu *)menu action:(NSString *)action value:(NSString *)value checked:(BOOL)checked {
    NSMenuItem *item = [menu addItemWithTitle:label action:@selector(menuChoice:) keyEquivalent:@""];
    [item setTarget:self];
    [item setRepresentedObject:[NSArray arrayWithObjects:action,value,currentID,nil]];
    if (checked) [item setState:NSOnState];
}
- (void)menuChoice:(NSMenuItem *)item {
    NSArray *args = [item representedObject];
    NSString *action = [args objectAtIndex:0], *value = [args objectAtIndex:1];
    if ([action isEqual:@"saveSearch"]) { [self saveSearch]; return; }
    if ([action isEqual:@"removeSearch"]) {
        [library remove:value];
        [self updateNotes:notes current:currentID];
        [folders reveal:filter];
        return;
    }
    if ([action isEqual:@"insertFilter"]) {
        NSString *text = [query length] ? [NSString stringWithFormat:@"%@ %@",query,value] : value;
        [search setStringValue:text];
        [[search currentEditor] setString:text];
        [self controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:search]];
        [[self window] makeFirstResponder:search];
        [[search currentEditor] setSelectedRange:NSMakeRange([text length],0)];
        return;
    }
    if ([action isEqual:@"browse"]) {
        if ([folders nameForKey:value]) [self choose:value from:folders enter:YES];
        return;
    }
    if ([args count]<3 || ![[args objectAtIndex:2] isEqual:currentID]) return;
    if ([action isEqual:@"saveFavorite"]) { [self saveFavorite:item]; return; }
    if ([action isEqual:@"useFavorite"]) { [self useFavorite:[value integerValue]]; return; }
    if ([action isEqual:@"removeFavorite"]) {
        NSUInteger i = [value integerValue];
        if (i<[favorites count]) { [favorites removeObjectAtIndex:i]; [self favoritesChanged]; }
        return;
    }
    if ([action isEqual:@"leftHanded"]) { [self toggleHandedness:item]; return; }
    if ([action isEqual:@"penMenu"]) {
        NSRect area = [canvas bounds];
        [self showPenMenuAt:NSMakePoint(NSMidX(area),NSMidY(area))];
        return;
    }
    if ([action isEqual:@"writingZoom"] ||
        [action isEqual:@"advanceLine"] || [action isEqual:@"ruler"]) [self dismissInk];
    [delegate workspaceAction:action value:value];
    if ([action isEqual:@"nib"]) [self refreshInk];
}
- (void)dismissInk {
    if (penMenu) {
        LNRadialMenu *closing = penMenu; penMenu = nil;
        if (![canvas isHiddenOrHasHiddenAncestor]) [[self window] makeFirstResponder:canvas];
        [[closing retain] autorelease];
        [closing removeFromSuperview];
        LMWindowRefreshOccludedTracking([self window]);
    }
    if (!chooser) return;
    LNInkChooser *closing = chooser; chooser = nil;
    if ([inkInvoker isHiddenOrHasHiddenAncestor]) inkInvoker = color;
    if (![inkInvoker isHiddenOrHasHiddenAncestor]) [[self window] makeFirstResponder:inkInvoker];
    inkInvoker = nil;
    [color lumenMenuSetOpen:NO];
    [[closing retain] autorelease];
    [closing removeFromSuperview];
    LMWindowRefreshOccludedTracking([self window]);
}
- (void)openInkFrom:(LMBarButton *)sender {
    if (chooser) return;
    inkInvoker = sender;
    chooser = [[[LNInkChooser alloc] initIn:self] autorelease];
    [color lumenMenuSetOpen:YES];
    [chooser placeAbove:[palette frame] inPane:[canvas frame] scale:scale];
    [self refreshInk];
    [chooser focusTip:[self currentTip]];
}
- (void)showPenMenuAt:(NSPoint)point {
    if (draftPreview || [review hasMessage] || !currentID || [canvas isHiddenOrHasHiddenAncestor] || ![self window]) return;
    [self dismissInk];
    penMenu = [[[LNRadialMenu alloc] initIn:self at:point] autorelease];
    LNInkButton *pen = [penMenu add:@"pen" name:[(LMBarButton *)[tools firstObject] toolTip]
        selected:[tool isEqual:tipIDs[penTip]]];
    [pen setTag:penTip];
    [pen setSymbol:tipIDs[penTip] color:LNInkColor(ink,tipIDs[penTip]) width:strokeWidth];
    for (NSInteger i=1; i<=3; i++)
        [penMenu add:toolIDs[i] name:toolNames[i] selected:[tool isEqual:toolIDs[i]]];
    LNInkButton *dot = [penMenu add:@"Ink color" name:@"Choose Ink" selected:NO];
    [dot setSymbol:nil color:LNInkColor(ink,tipIDs[[self currentTip]]) width:strokeWidth];
    BOOL zoom = [(LNCanvas *)canvas isWritingZoom];
    [[penMenu add:@"writingZoom" name:zoom ? @"End Writing Zoom" : @"Writing Zoom" selected:zoom]
        setIcon:LMIconSearch];
    // Keep the two newest favorites closest to the pen stop. Fill unused
    // positions with alternative tips, never a duplicate of the active pen.
    NSInteger alternative = LNTip(@"brush");
    for (NSUInteger i=0; i<2; i++) {
        if (i<[favorites count]) {
            [self configureFavorite:[penMenu add:@"favorite" name:@"" selected:NO] at:i];
        } else {
            if (alternative==penTip) alternative--;
            NSString *tip = tipIDs[alternative];
            LNInkButton *b = [penMenu add:@"pen" name:tipNames[alternative] selected:NO];
            [b setTag:alternative];
            [b setSymbol:tip color:LNInkColor(ink,tip) width:strokeWidth];
            alternative--;
        }
    }
    if (selectedObjects) [penMenu addSelectionActionsAtScale:scale];
    [[penMenu add:@"cancel" name:@"Close Pen Menu" selected:NO] setIcon:LMIconClose];
    [penMenu placeIn:[canvas frame] above:[palette frame]];
    [penMenu focusFirst];
    LMWindowRefreshOccludedTracking([self window]);
}
- (void)pickRadial:(LMBarButton *)sender {
    NSString *key = [sender command];
    [self dismissInk];
    if ([key isEqual:@"cancel"]) return;
    if ([key isEqual:@"Ink color"]) [self openInkFrom:color];
    else if ([key isEqual:@"favorite"]) [self pickFavorite:sender];
    else if ([key isEqual:@"writingZoom"] || [key isEqual:@"askInk"] || [key isEqual:@"convert.text"])
        [delegate workspaceAction:key value:nil];
    else {
        if ([key isEqual:@"pen"]) key = tipIDs[[sender tag]];
        [delegate workspaceAction:@"tool" value:key];
    }
}
- (void)fillFavorites:(NSMenu *)menu {
    NSDictionary *selected = [self currentFavorite];
    if (selected && ![favorites containsObject:selected] && [favorites count]<LNFavoriteCount)
        [self addEntry:@"Save Favorite" to:menu action:@"saveFavorite" value:@"" checked:NO];
    for (NSUInteger i=0; i<[favorites count]; i++) {
        NSDictionary *item = [favorites objectAtIndex:i];
        [self addEntry:LNFavoriteTitle(item) to:menu action:@"useFavorite"
            value:[NSString stringWithFormat:@"%lu",(unsigned long)i] checked:[item isEqual:selected]];
    }
    if ([favorites count]) {
        [menu addItem:[NSMenuItem separatorItem]];
        NSMenu *remove = LMSubmenu(menu,@"Remove Favorite");
        for (NSUInteger i=0; i<[favorites count]; i++)
            [self addEntry:LNFavoriteTitle([favorites objectAtIndex:i]) to:remove action:@"removeFavorite"
                value:[NSString stringWithFormat:@"%lu",(unsigned long)i] checked:NO];
    }
}
- (void)fillAids:(NSMenu *)menu {
    LNCanvas *view = (LNCanvas *)canvas;
    BOOL zoom = [view isWritingZoom];
    [self addEntry:@"Writing Zoom" to:menu action:@"writingZoom" value:@"" checked:zoom];
    if (zoom) [self addEntry:@"Next Writing Line" to:menu action:@"advanceLine" value:@"" checked:NO];
    for (NSString *key in [NSArray arrayWithObjects:@"nib",@"ruler",nil]) {
        BOOL nib = [key isEqual:@"nib"];
        CGFloat angle = nib ? [view nibAngle] : [view rulerAngle];
        NSMenu *angles = LMSubmenu(menu,nib ? @"Fountain Nib" : @"Straightedge");
        [self addEntry:nib ? @"Follow Tilt" : @"Off" to:angles action:key value:@"-1" checked:angle<0];
        for (NSString *value in [NSArray arrayWithObjects:@"0",@"30",@"45",@"60",@"90",@"120",@"135",@"150",nil]) {
            NSString *label = [LMFormatInteger([value integerValue]) stringByAppendingString:@"°"];
            [self addEntry:label to:angles action:key value:value checked:angle==[value integerValue]];
        }
    }
    [menu addItem:[NSMenuItem separatorItem]];
    for (NSUInteger i=0; i<sizeof(optionIDs)/sizeof(*optionIDs); i++) {
        BOOL on = [drawingOptions containsObject:optionIDs[i]];
        [self addEntry:optionNames[i] to:menu action:optionIDs[i] value:on ? @"0" : @"1" checked:on];
    }
    [menu addItem:[NSMenuItem separatorItem]];
    [self addEntry:@"Left-Handed Layout" to:menu action:@"leftHanded" value:@"" checked:leftHanded];
    [self addEntry:@"Pen Menu" to:menu action:@"penMenu" value:@"" checked:NO];
}
- (void)pickInk:(LMBarButton *)sender {
    NSString *key = [sender command];
    if ([key isEqual:@"Done"]) { [self dismissInk]; return; }
    if ([key isEqual:@"Smoothing"] || [key isEqual:@"Drawing aids"] || [key isEqual:@"Favorites"]) {
        NSMenu *menu = [[[NSMenu alloc] initWithTitle:key] autorelease];
        if ([key isEqual:@"Smoothing"]) {
            for (NSInteger i=LMInkRaw; i<=LMInkSteady; i++)
                [self addEntry:smoothingNames[i] to:menu action:@"smoothing"
                    value:[NSString stringWithFormat:@"%ld",(long)i] checked:smoothing==i];
        } else if ([key isEqual:@"Favorites"]) [self fillFavorites:menu];
        else [self fillAids:menu];
        [sender showMenu:menu];
        return;
    }
    NSInteger i = [sender tag];
    NSString *value = [key isEqual:@"tool"] ? tipIDs[i] : [key isEqual:@"width"] ? LNWidths[i] : pigments[i];
    [delegate workspaceAction:key value:value];
    if (chooser) [[self window] makeFirstResponder:sender];
}
- (void)fillShapes:(NSMenu *)menu {
    for (NSUInteger i=0; i<LNShapeCount; i++)
        [self addEntry:shapeNames[i] to:menu action:@"tool" value:shapeIDs[i] checked:[tool isEqual:shapeIDs[i]]];
    [menu addItem:[NSMenuItem separatorItem]];
    for (NSUInteger i=0; i<sizeof(stencilIDs)/sizeof(*stencilIDs); i++)
        [self addEntry:stencilNames[i] to:menu action:@"stencil" value:stencilIDs[i] checked:NO];
}
- (void)fillPaper:(NSMenu *)menu {
    NSString *style = [paper command];
    NSDictionary *note = nil;
    for (NSDictionary *entry in notes) if ([[entry objectForKey:@"id"] isEqual:currentID]) {
        note = entry; break;
    }
    BOOL imported = [note objectForKey:@"document"]!=nil;
    LNCanvas *view = (LNCanvas *)canvas;
    if ([style hasPrefix:@"notebook:"]) {
        NSUInteger number = [view currentPage], total = [view pageCount];
        NSArray *marks = [note objectForKey:@"bookmarks"];
        NSString *title = [NSString stringWithFormat:@"Page %@ of %@",LMFormatInteger(number),LMFormatInteger(total)];
        NSMenu *pages = LMSubmenu(menu,title);
        // Bound the popup even when an object sits thousands of pages away.
        NSUInteger start = number>4 ? number-4 : 1, end = MIN(total,start+8);
        if (start>1) [self addEntry:@"First Page" to:pages action:@"goPage" value:@"1" checked:NO];
        for (NSUInteger i=start; i<=end; i++) {
            NSString *label = [@"Page " stringByAppendingString:LMFormatInteger(i)];
            [self addEntry:label to:pages action:@"goPage" value:[[NSNumber numberWithUnsignedInteger:i] stringValue]
                checked:i==number];
        }
        if (end<total) [self addEntry:@"Last Page" to:pages action:@"goPage"
            value:[[NSNumber numberWithUnsignedInteger:total] stringValue] checked:NO];
        if (number>1) [self addEntry:@"Previous Page" to:menu action:@"prevPage" value:@"" checked:NO];
        if (number<total) [self addEntry:@"Next Page" to:menu action:@"nextPage" value:@"" checked:NO];
        [self addEntry:@"Fit Page" to:menu action:@"fitPage" value:@"" checked:NO];
        [self addEntry:@"Add Page" to:menu action:@"addPage" value:@"" checked:NO];
        BOOL marked = [marks containsObject:[NSNumber numberWithUnsignedInteger:number]];
        [self addEntry:marked ? @"Remove Bookmark" : @"Bookmark Page" to:menu action:@"bookmark" value:@"" checked:NO];
        if ([marks count]) {
            NSMenu *bookmarks = LMSubmenu(menu,@"Bookmarks");
            for (NSNumber *mark in marks)
                [self addEntry:[@"Page " stringByAppendingString:LMFormatInteger([mark integerValue])] to:bookmarks
                    action:@"goPage" value:[mark stringValue] checked:[mark unsignedIntegerValue]==number];
        }
        [menu addItem:[NSMenuItem separatorItem]];
    }
    if (imported) [self addEntry:[view annotationsHidden] ? @"Show Annotations" : @"Hide Annotations"
        to:menu action:@"annotations" value:@"" checked:NO];
    NSMenu *notebook = LMSubmenu(menu,@"Notebook");
    NSMenu *infinite = LMSubmenu(menu,@"Infinite Canvas");
    NSArray *basic = [NSArray arrayWithObjects:@"plain",@"ruled",@"grid",@"dots",nil];
    NSArray *extra = [NSArray arrayWithObjects:@"cornell",@"engineering",@"music",@"storyboard",
                                     imported ? @"document" : nil,nil];
    for (NSString *name in [basic arrayByAddingObjectsFromArray:extra]) {
        NSString *value = [@"notebook:" stringByAppendingString:name];
        [self addEntry:[name capitalizedString] to:notebook action:@"paper" value:value checked:[style isEqual:value]];
    }
    for (NSString *name in basic)
        [self addEntry:[name capitalizedString] to:infinite action:@"paper" value:name checked:[style isEqual:name]];
    [menu addItem:[NSMenuItem separatorItem]];
    BOOL narrow = NSWidth([self bounds])<=LMLayoutCompactMin;
    [self addEntry:narrow ? @"Import…" : @"Import Document…" to:menu action:@"import" value:@"" checked:NO];
    [self addEntry:narrow ? @"Reference…" : @"Open Reference…" to:menu action:@"reference" value:@"" checked:NO];
}
- (void)openMenu:(LMBarButton *)sender {
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:[sender toolTip]] autorelease];
    if (sender==searchOptions) {
        if ([self canSaveSearch]) [self addEntry:@"Save Search" to:menu action:@"saveSearch" value:@"" checked:NO];
        if ([filter hasPrefix:@"saved/"]) [self addEntry:@"Remove Saved Search" to:menu action:@"removeSearch" value:filter checked:NO];
        if ([menu numberOfItems]) [menu addItem:[NSMenuItem separatorItem]];
        [self addEntry:@"Open Tasks" to:menu action:@"insertFilter" value:@"is:open" checked:NO];
        [self addEntry:@"Completed Tasks" to:menu action:@"insertFilter" value:@"is:done" checked:NO];
        [self addEntry:@"With Ink" to:menu action:@"insertFilter" value:@"has:ink" checked:NO];
        [self addEntry:@"With Images" to:menu action:@"insertFilter" value:@"has:image" checked:NO];
    } else if (sender==share) {
        [self addEntry:@"Allow Agent Access" to:menu action:@"share" value:shared ? @"0" : @"1" checked:shared];
    } else if (sender==selection) {
        menu = [delegate selectionMenu];
    } else if ([[sender command] isEqual:@"shapes"]) {
        [self fillShapes:menu];
    } else if (sender==more) {
        if ([studio isHidden]) {
            [menu setSubmenu:[delegate studioMenu] forItem:[menu addItemWithTitle:@"Notebook Tools" action:NULL keyEquivalent:@""]];
            [menu addItem:[NSMenuItem separatorItem]];
        }
        if (selectedObjects && [selection isHidden]) {
            [menu setSubmenu:[delegate selectionMenu] forItem:[menu addItemWithTitle:@"Selection" action:NULL keyEquivalent:@""]];
            [menu addItem:[NSMenuItem separatorItem]];
        }
        for (NSUInteger i=0; i<[tools count]; i++) {
            if ([toolIDs[i] isEqual:@"shapes"]) [self fillShapes:LMSubmenu(menu,@"Shapes")];
            else {
                NSString *name = i==0 ? tipNames[penTip] : toolNames[i];
                NSString *value = i==0 ? tipIDs[penTip] : toolIDs[i];
                [self addEntry:name to:menu action:@"tool" value:value checked:[tool isEqual:value]];
            }
        }
        [menu addItem:[NSMenuItem separatorItem]];
        [self fillFavorites:LMSubmenu(menu,@"Favorites")];
    } else if (sender==paper) {
        [self fillPaper:menu];
    } else {
        if (sender==file && captured) {
            [self addEntry:@"Capture Details…" to:menu action:@"captureDetails" value:@"" checked:NO];
            [menu addItem:[NSMenuItem separatorItem]];
        }
        for (NSString *key in [folders lumenAccessibilityItemIDs]) {
            NSString *name = [folders nameForKey:key];
            if (sender==browse) [self addEntry:name to:menu action:@"browse" value:key checked:[key isEqual:filter]];
            else if ([key hasPrefix:@"folder/"]) {
                BOOL member = [memberships containsObject:name];
                [self addEntry:name to:menu action:member ? @"unfile" : @"collection" value:name checked:member];
            }
        }
        if (![menu numberOfItems]) { [[self window] makeFirstResponder:collection]; return; }
    }
    [sender showMenu:menu];
}
- (void)pressed:(LMBarButton *)sender {
    if (sender==back) [self toggleSidebar];
    else if (sender==studio) [studio showMenu:[delegate studioMenu]];
    else if (sender==projectStatus) [delegate workspaceAction:@"project.status" value:nil];
    else if (sender==connections) [delegate workspaceAction:@"connections" value:nil];
    else if (sender==returnLink) [delegate workspaceAction:@"returnLink" value:nil];
    else if (sender==searchOptions) [self openMenu:sender];
    else if (sender==focus) [self toggleFocus];
    else if (sender==details) { detailsOpen=!detailsOpen; [self arrange]; }
    else if (sender==create) {
        NSString *name = [filter hasPrefix:@"folder/"] ? [folders nameForKey:filter] : nil;
        [delegate workspaceAction:@"new" value:[[name retain] autorelease]];
    }
    else if (sender==browse && [self singlePage]) {
        [self navigatePane:LMNavigateBack];
    } else if (sender==color || (sender==[tools firstObject] && [sender accessibilitySelected])) {
        [self openInkFrom:sender];
    } else if (sender==more || sender==selection || sender==file || sender==paper || sender==browse ||
               [[sender command] isEqual:@"shapes"]) {
        [self openMenu:sender];
    } else if (sender==add) {
        NSString *name = [[LNTrim([collection stringValue]) copy] autorelease];
        if (![name length]) return;
        [[self window] makeFirstResponder:canvas];
        [collection setStringValue:@""]; [add setEnabled:NO];
        [delegate workspaceAction:@"collection" value:name];
    } else if (sender==share) {
        // A lock icon alone does not explain which permission will change.
        if (![[share title] length]) [self openMenu:share];
        else [delegate workspaceAction:@"share" value:shared ? @"0" : @"1"];
    }
    else if ([tools containsObject:sender]) {
        [delegate workspaceAction:@"tool" value:sender==[tools firstObject] ? tipIDs[penTip] : [sender command]];
    } else if ([sender superview] == notice) [self showMessage:nil];
    else if ([sender superview] == review) {
        [delegate workspaceAction:[sender command] value:nil];
    } else {
        [delegate workspaceAction:sender==undo ? @"undo" : @"redo" value:nil];
    }
}
@end
