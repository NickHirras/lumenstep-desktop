// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNWorkspace.h"
#import "../kit/LumenFloating.inc"
#import "../kit/LumenFormats.h"
#import "../kit/LumenPaneDivider.inc"
#import "../kit/LumenScroll.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"

@interface NSObject (LNWorkspaceActions)
- (void)workspaceAction:(NSString *)action value:(NSString *)value;
@end

@interface LNWorkspace (Navigation)
- (void)choose:(NSString *)key from:(LNRows *)rows enter:(BOOL)enter;
- (BOOL)singlePage;
- (void)appearance:(NSNotification *)note;
- (void)arrange;
- (void)refreshList;
- (void)pressed:(LMBarButton *)sender;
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
    [labels release]; [previews release]; [details release]; [empty release];
    [super dealloc];
}
- (void)present:(NSArray *)keys labels:(NSArray *)names previews:(NSArray *)lines
        details:(NSArray *)facts selected:(NSString *)key empty:(NSString *)message {
    [labels release]; labels = [names copy];
    [previews release]; previews = [lines copy];
    [details release]; details = [facts copy];
    [empty release]; empty = [message copy];
    [self publishRows:keys selected:key];
}
- (NSString *)nameForKey:(NSString *)key {
    NSUInteger i = [[rowSelection keys] indexOfObject:key];
    return i < [labels count] ? [labels objectAtIndex:i] : nil;
}
- (NSString *)accessibilityLabel { return navigation ? @"Library" : empty ?: @"Notes"; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [labels count]) return nil;
    return [NSString stringWithFormat:@"%@, %@%@", [labels objectAtIndex:i],
        navigation ? @"" : [[previews objectAtIndex:i] stringByAppendingString:@", "], [details objectAtIndex:i]];
}
- (NSRect)rectForRow:(NSUInteger)i {
    CGFloat y = i * stride + (navigation && i >= 3 ? stride : 0);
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
    if (navigation && i >= 3) {
        if (i == 3) return;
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
    if (navigation && [labels count] > 3)
        LMDrawLabel(@"Collections", LNBox(b,margin,4*stride-LMTypeHeadingHeight*s,w-2*margin,LMTypeHeadingHeight*s,rtl),
                    LMFont(LMTypeMetadataSize*s,YES), LMColorMuted());
    NSUInteger first = MAX(0, floor(NSMinY(dirty)/stride) - (navigation ? 1 : 0));
    for (NSUInteger i=first; i<[labels count]; i++) {
        NSRect r = [self rectForRow:i];
        if (NSMinY(r) > NSMaxY(dirty)) break;
        if (!NSIntersectsRect(dirty,r)) continue;
        [self drawSelectionForRow:i inRect:NSInsetRect(r,LMSpace2,LMSizeGroupGap)];
        BOOL selected = [[rowSelection indexes] containsIndex:i];
        NSString *name = [labels objectAtIndex:i], *fact = [details objectAtIndex:i];
        if (navigation) {
            LMIcon icon = i==0 ? LMIconDocument : i==1 ? LMIconArchive : i==2 ? LMIconChip : LMIconFolder;
            LMDrawIcon(icon, LNBox(r,margin,(stride-LMSizeIcon)/2,LMSizeIcon,LMSizeIcon,rtl),
                       selected ? LMColorAccentText() : LMColorMuted(),rtl);
            NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:LMFont(LMTypeCaptionSize*s,NO),
                NSFontAttributeName,LMColorMuted(),NSForegroundColorAttributeName,nil];
            NSString *count = [fact integerValue] > 99 ? @"99+" : fact;
            CGFloat slot = ceil(LMMeasureTabularString(@"99+",attrs).width);
            CGFloat x = margin+LMSizeIcon+LMSpace2;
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
@interface LNInkButton : LMBarButton {
    NSColor *swatch;
}
- (void)setSwatch:(NSColor *)value;
@end

@implementation LNInkButton
- (void)dealloc { [swatch release]; [super dealloc]; }
- (void)setSwatch:(NSColor *)value {
    [value retain]; [swatch release]; swatch = value;
    [self setNeedsDisplay:YES];
}
- (BOOL)lmDrawsSelectedStroke { return YES; }
- (void)keyDown:(NSEvent *)event {
    NSString *key = [event charactersIgnoringModifiers];
    unichar c = [key length] ? [key characterAtIndex:0] : 0;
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
    if ([self icon] >= 0) return;
    NSRect box = NSMakeRect(NSMidX([self bounds])-LMSizeIcon/2,NSMidY([self bounds])-LMSizeIcon/2,LMSizeIcon,LMSizeIcon);
    NSColor *ink = [self accessibilitySelected] ? LMColorAccentText() : LMColorInk();
    if (swatch) {
        NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:box];
        [LMColorMuted() setStroke]; [ring stroke];
        [swatch setFill]; [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(box,2,2)] fill];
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
    if ([command isEqual:@"highlighter"]) {
        MOVE(5,11); LINE(13,3); LINE(17,7); LINE(9,15); [path closePath];
        MOVE(6,12); LINE(3,15); LINE(7,15); LINE(8,14); MOVE(3,18); LINE(16,18);
    } else if ([command isEqual:@"eraser"]) {
        MOVE(3,12); LINE(12,3); LINE(17,8); LINE(8,17); [path closePath];
        MOVE(7,8); LINE(12,13); MOVE(8,17); LINE(17,17);
    } else if ([command isEqual:@"select"]) {
        MOVE(4,3); LINE(17,10); LINE(11,11); LINE(8,17); [path closePath];
    } else if ([command isEqual:@"text"]) {
        MOVE(3,7); LINE(3,4); LINE(17,4); LINE(17,7); MOVE(10,4); LINE(10,16); MOVE(7,16); LINE(13,16);
    } else if ([command isEqual:@"rect"]) {
        [path appendBezierPathWithRoundedRect:NSMakeRect(2.5,4,15,12) xRadius:2 yRadius:2];
    } else if ([command isEqual:@"ellipse"]) {
        [path appendBezierPathWithOvalInRect:NSMakeRect(2.5,4,15,12)];
    } else if ([command isEqual:@"arrow"]) {
        MOVE(3,17); LINE(16,4); LINE(16,11); MOVE(16,4); LINE(9,4);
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

// Both overlays are siblings of the canvas. Long proposals remain selectable
// and scrollable, and a new message never resizes or replaces the editor.
@interface LNNotice : NSView {
    LMScrollView *scroll;
    NSTextView *body;
    LMBarButton *dismiss, *accept;
}
- (id)initIn:(LNWorkspace *)workspace review:(BOOL)review;
- (void)show:(NSString *)message;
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
        body = [[[NSTextView alloc] initWithFrame:NSMakeRect(0,0,180,60)] autorelease];
        [body setEditable:NO]; [body setSelectable:YES]; [body setDrawsBackground:NO];
        [body setVerticallyResizable:YES]; [body setHorizontallyResizable:NO];
        [[body textContainer] setWidthTracksTextView:YES];
        [body setAutoresizingMask:NSViewWidthSizable];
        [scroll setDocumentView:body]; [self addSubview:scroll];
        dismiss = LNButton(self,review ? @"Dismiss proposal" : @"Close message",
                           review ? @"Dismiss" : @"",review ? -1 : (NSInteger)LMIconClose,workspace);
        if (review) {
            [dismiss setTonal:YES];
            accept = LNButton(self,@"Accept proposal",@"Accept",-1,workspace);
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
- (NSArray *)keyViews { return [NSArray arrayWithObjects:body,dismiss,accept,nil]; }
- (void)placeIn:(NSRect)area scale:(CGFloat)s {
    if (![[body string] length] || NSIsEmptyRect(area)) { [self setHidden:YES]; return; }
    CGFloat inset = LMSpace3, w = MIN(NSWidth(area)-2*inset,LMLayoutSettingsFormMax);
    CGFloat h = MAX(LMSizeTarget,ceil(LMTypeLabelHeight*s)+LMSpace2);
    BOOL rtl = LMViewIsRTL(self);
    for (LMBarButton *b in [NSArray arrayWithObjects:dismiss,accept,nil]) {
        [b setFont:LMFont(LMTypeActionSize*s,NO)];
        [b configure:[b command] label:[b title] selected:NO palette:LMPaletteCurrent()];
    }
    BOOL multiline = [[body string] rangeOfString:@"\n"].location != NSNotFound;
    CGFloat textH = MAX(h,ceil((multiline ? 4 : 2)*LMTypeLabelHeight*s));
    CGFloat buttonH = accept ? h+LMSpace2 : 0;
    textH = MAX(h,MIN(textH,NSHeight(area)-buttonH-2*inset));
    CGFloat height = textH+buttonH+2*inset;
    LNPlace(self,NSMakeRect(round(NSMidX(area)-w/2),NSMaxY(area)-height,w,height));
    NSRect b = [self bounds];
    CGFloat end = w-inset;
    if (accept) {
        CGFloat a = MAX(LMSizeButtonMinWidth,[accept fittingSize].width);
        end -= a; LNPlace(accept,LNBox(b,end,height-inset-h,a,h,rtl));
        end -= LMSpace2;
    }
    CGFloat d = accept ? MAX(LMSizeButtonMinWidth,[dismiss fittingSize].width) : h;
    LNPlace(dismiss,LNBox(b,end-d,accept ? height-inset-h : inset,d,h,rtl));
    LNPlace(scroll,LNBox(b,inset,inset,w-2*inset-(accept ? 0 : h+LMSpace1),textH,rtl));
    [scroll setScrollTextScale:s];
    [body setFont:LMFont(LMTypeLabelSize*s,NO)];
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

static NSString *const toolNames[] = {@"Pen",@"Highlighter",@"Eraser",@"Select",@"Text",@"Checklist",
    @"Rectangle",@"Ellipse",@"Arrow",@"Pan"};
static NSString *const toolIDs[] = {@"pen",@"highlighter",@"eraser",@"select",@"text",@"check",
    @"rect",@"ellipse",@"arrow",@"hand"};
static NSString *const inkNames[] = {@"Midnight",@"Ocean",@"Teal",@"Leaf",@"Ochre",@"Coral",@"Violet",@"White"};
// Authored pigments stay the same across appearances.
static NSString *const pigments[] = {@"#25324A",@"#2867D6",@"#007F83",@"#42844D",@"#D58C19",@"#D54350",@"#8951C3",@"#FFFFFF"};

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
    NSMutableArray *order = [NSMutableArray arrayWithObjects:folders,browse,create,search,list,back,titleField,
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
- (void)makePalette {
    palette = [[[LMFloatingBar alloc] initWithFrame:NSZeroRect] autorelease];
    [palette setBarLabel:@"Note tools"];
    [self addSubview:palette];
    NSMutableArray *buttons = [NSMutableArray array];
    for (NSUInteger i=0; i<sizeof(toolIDs)/sizeof(*toolIDs); i++) {
        LNInkButton *b = [[[LNInkButton alloc] initWithFrame:NSZeroRect] autorelease];
        [b configure:toolIDs[i] label:@"" selected:NO palette:LMPaletteCurrent()];
        if (i==0) [b setIcon:LMIconEdit];
        if (i==5) [b setIcon:LMIconCheck];
        [b setToolTip:toolNames[i]];
        [b setTarget:self]; [b setAction:@selector(pressed:)];
        [buttons addObject:b]; [palette addControl:b];
    }
    tools = [buttons copy];
    more = [palette addItemWithTitle:@"" icon:LMIconEllipsis command:@"More tools" target:self action:@selector(pressed:)];
    [palette addSeparator];
    color = [[[LNInkButton alloc] initWithFrame:NSZeroRect] autorelease];
    [color configure:@"Ink color" label:@"" selected:NO palette:LMPaletteCurrent()];
    [color setTarget:self]; [color setAction:@selector(pressed:)];
    [palette addControl:color];
    [palette addSeparator];
    undo = [palette addItemWithTitle:@"" icon:LMIconUndo command:@"Undo" target:self action:@selector(pressed:)];
    redo = [palette addItemWithTitle:@"" icon:LMIconRedo command:@"Redo" target:self action:@selector(pressed:)];
    keep = [palette addItemWithTitle:@"" icon:LMIconPin command:@"Keep selection as a linked note" target:self action:@selector(pressed:)];
    ask = [palette addItemWithTitle:@"" icon:LMIconChip command:@"Ask Assistant about selection" target:self action:@selector(pressed:)];
    [keep setHidden:YES]; [ask setHidden:YES];
    strokeWidth = 2.5;
    [self setInkColor:@""];
    [self setTool:@"pen"];
}
- (id)initWithFrame:(NSRect)frame canvas:(NSView *)view delegate:(id)owner {
    if ((self = [super initWithFrame:frame])) {
        delegate = owner;
        filter = @"all"; query = @"";
        positions = [NSMutableDictionary new];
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
        create = LNButton(self,@"New Note",@"New Note",LMIconPlus,self);
        [create setPrimary:YES];
        browse = LNButton(self,@"Collections",@"Collections",LMIconBack,self);
        back = LNButton(self,@"Back to notes",@"Notes",LMIconBack,self);
        titleField = [self field:@"Note title"];
        [titleField setBezeled:NO]; [titleField setBordered:NO]; [titleField setDrawsBackground:NO];
        focus = LNButton(self,@"Focus mode",@"Focus",LMIconColumns,self);
        details = LNButton(self,@"Note details",@"",LMIconSliders,self);
        file = LNButton(self,@"Manage collections",@"",LMIconFolder,self);
        collection = [self field:@"Add to collection"];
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
    [notes release]; [currentID release]; [filter release]; [memberships release];
    [tools release]; [tool release]; [ink release]; [positions release]; [query release];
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
    [self setInkColor:ink];
    [list setNeedsDisplay:YES]; [folders setNeedsDisplay:YES];
    [self arrange];
}
- (void)setInkWidth:(CGFloat)width { strokeWidth=width; }
- (void)setInkColor:(NSString *)hex {
    NSString *next = [hex uppercaseString];
    [next retain]; [ink release]; ink = next;
    [(LNInkButton *)color setSwatch:[ink length] ? LMColorFromHex(ink) : LMColorInk()];
    NSString *name = [ink length] ? ink : @"Automatic";
    for (NSUInteger i=0; i<sizeof(pigments)/sizeof(*pigments); i++)
        if ([ink isEqual:pigments[i]]) name = inkNames[i];
    [color setToolTip:[NSString stringWithFormat:@"Ink color, %@ · Pen and stroke width",name]];
}
- (void)setTool:(NSString *)name {
    if ([tool isEqual:name]) return;
    [tool release]; tool = [name copy];
    BOOL tip = [tool isEqual:@"pencil"] || [tool isEqual:@"fineliner"];
    for (LMBarButton *b in tools)
        [b configure:[b command] label:@"" selected:[(tip ? @"pen" : tool) isEqual:[b command]] palette:LMPaletteCurrent()];
    [[tools firstObject] setToolTip:tip ? [tool capitalizedString] : @"Pen"];
    if (review) [self arrange];
}
- (void)setCanUndo:(BOOL)canUndo redo:(BOOL)canRedo {
    [undo setEnabled:canUndo]; [redo setEnabled:canRedo];
}
- (void)setHasSelection:(BOOL)selected {
    if (selectedObjects==selected) return;
    selectedObjects=selected;
    [self arrange];
}
- (CGFloat)canvasBottomInset {
    NSView *bottom = [review isHidden] ? (NSView *)palette : review;
    return MAX(0,NSMaxY([canvas frame])-NSMinY([bottom frame]));
}
- (void)showProposal:(NSString *)message {
    [review show:message];
    [create setPrimary:![message length]];
    [self arrange];
}
- (void)showMessage:(NSString *)message {
    [notice show:message];
    [self arrange];
}

static BOOL LNContains(NSString *s, NSString *needle) {
    return [s length] && [s rangeOfString:needle options:NSCaseInsensitiveSearch].location != NSNotFound;
}
static NSString *LNFolderKey(NSString *name) { return [@"folder/" stringByAppendingString:name]; }


- (void)refreshList {
    NSMutableArray *ids = [NSMutableArray array], *names = [NSMutableArray array];
    NSMutableArray *lines = [NSMutableArray array], *facts = [NSMutableArray array];
    NSString *folder = [filter hasPrefix:@"folder/"] ? [folders nameForKey:filter] : nil;
    for (NSDictionary *note in notes) {
        NSArray *groups = [note objectForKey:@"collections"];
        BOOL allowed = [[note objectForKey:@"shared"] boolValue];
        if ((folder && ![groups containsObject:folder]) || ([filter isEqual:@"unfiled"] && [groups count]) ||
            ([filter isEqual:@"shared"] && !allowed)) continue;
        NSString *title = [note objectForKey:@"title"];
        NSString *labels = [groups componentsJoinedByString:@", "];
        BOOL matches = ![query length] || LNContains(title,query) || LNContains(labels,query);
        NSString *preview = nil;
        NSArray *objects = [note objectForKey:@"objects"];
        for (NSDictionary *obj in objects) {
            NSString *text = [obj objectForKey:@"text"];
            if (![text isKindOfClass:[NSString class]] || ![text length]) continue;
            if (!preview || LNContains(text,query)) preview = text;
            if (matches || LNContains(text,query)) { matches = YES; break; }
        }
        if (!matches) continue;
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
    [listHeading setStringValue:[folders nameForKey:filter] ?: @"All Notes"];
    [listHeading setToolTip:[listHeading stringValue]];
    [self arrange];
}
- (void)updateNotes:(NSArray *)values current:(NSString *)identifier {
    BOOL changed = ![currentID isEqual:identifier];
    [values retain]; [notes release]; notes = values;
    NSString *next = [identifier copy]; [currentID release]; currentID = next;
    NSMutableDictionary *counts = [NSMutableDictionary dictionary];
    NSUInteger unfiled = 0, allowed = 0;
    NSDictionary *current = nil;
    for (NSDictionary *note in notes) {
        if ([[note objectForKey:@"id"] isEqual:currentID]) current = note;
        NSArray *names = [note objectForKey:@"collections"];
        if (![names count]) unfiled++;
        if ([[note objectForKey:@"shared"] boolValue]) allowed++;
        for (NSString *name in names)
            [counts setObject:[NSNumber numberWithInteger:[[counts objectForKey:name] integerValue]+1] forKey:name];
    }
    NSMutableArray *keys = [NSMutableArray arrayWithObjects:@"all",@"unfiled",@"shared",nil];
    NSMutableArray *names = [NSMutableArray arrayWithObjects:@"All Notes",@"Unfiled",@"Agent Access",nil];
    NSMutableArray *facts = [NSMutableArray arrayWithObjects:LMFormatInteger([notes count]),LMFormatInteger(unfiled),LMFormatInteger(allowed),nil];
    for (NSString *name in [[counts allKeys] sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)]) {
        [keys addObject:LNFolderKey(name)]; [names addObject:name]; [facts addObject:LMFormatInteger([[counts objectForKey:name] integerValue])];
    }
    if (![keys containsObject:filter]) { [filter release]; filter = @"all"; }
    [folders present:keys labels:names previews:nil details:facts selected:filter empty:nil];
    if (changed) {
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
    [share setToolTip:shared ? @"Agent access is on. Agents can read this note and propose additions. Click to turn off."
                            : @"Allow Agent Access so agents can read this note and propose additions."];
    NSString *style = [current objectForKey:@"paper"] ?: @"plain";
    [paper configure:style label:[style capitalizedString] selected:NO palette:LMPaletteCurrent()];
    [paper setIcon:[style isEqual:@"grid"] ? LMIconGrid : [style isEqual:@"ruled"] ? LMIconList : LMIconDocument];
    [paper setToolTip:[@"Paper, " stringByAppendingString:[style capitalizedString]]];
    if (changed && current && !selecting) {
        // Keep a collection open when creating or following a link within it.
        if (![filter hasPrefix:@"folder/"] || ![memberships containsObject:[folders nameForKey:filter]]) {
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
- (void)savePanes {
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
    panes = LMResizePane(dragStart,pane,startWidth,delta,nav ? o.navigationMin : o.listMin,MIN(maxWidth,limit));
    if (finished) { resizing=NO; [self savePanes]; }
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
    CGFloat room = NSWidth(stage)-2*LMSpace4;
    [palette setTouchTargets:NSHeight([self bounds])>NSWidth([self bounds])];
    [keep setHidden:!selectedObjects]; [ask setHidden:!selectedObjects];
    [more setHidden:YES];
    for (LMBarButton *b in tools) [b setHidden:NO];
    // Keep the chosen tool on the bar even when it came from the menu.
    for (LMBarButton *b in [tools reverseObjectEnumerator]) {
        if ([palette fittingSize].width <= room) break;
        if ([b accessibilitySelected]) continue;
        [more setHidden:NO];
        [b setHidden:YES];
    }
    if ([palette fittingSize].width>room) { [keep setHidden:YES]; [ask setHidden:YES]; }
    if ([palette fittingSize].width>room) [palette setTouchTargets:NO];
    [palette placeInBounds:stage inset:LMSpace4];
    [palette layoutItems];
}
- (void)layoutList:(NSRect)r height:(CGFloat)h rtl:(BOOL)rtl {
    BOOL visible = !NSIsEmptyRect(r);
    BOOL collapsed = NSIsEmptyRect(columns.navigation);
    [listHeading setHidden:!visible]; [search setHidden:!visible]; [create setHidden:!visible];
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
    LNPlace(search,LNBox(r,inset,y,available,h,rtl));
    y += h+LMSpace2;
    [list fit:LNBox(r,0,y,w-LMStrokeRule,NSHeight(r)-y,rtl) scale:scale];
}
- (void)layoutDetail:(NSRect)r height:(CGFloat)h rtl:(BOOL)rtl {
    BOOL visible = !NSIsEmptyRect(r) && currentID;
    BOOL compact = [self singlePage];
    BOOL metadata = !focused && (!compact || detailsOpen);
    [details setHidden:!visible || !compact];
    [back setHidden:!visible || focused];
    [focus setHidden:!visible]; [titleField setHidden:!visible];
    for (NSView *v in [NSArray arrayWithObjects:file,collection,add,paper,share,nil]) [v setHidden:!visible || !metadata];
    [canvas setHidden:!visible]; [palette setHidden:!visible];
    if (!visible) { [review setHidden:YES]; return; }
    CGFloat w = NSWidth(r), inset = LMSpace3, x = inset, end = w-inset;
    CGFloat y = LMSpace2, titleH = MAX(h,ceil(LMTypeTitleHeight*scale)+LMSpace2);
    CGFloat buttonY = y + floor((titleH-h)/2);
    if (!focused) {
        BOOL reveal = panes.navigationHidden || panes.listHidden;
        NSString *label = compact ? @"Back to notes" : reveal ? @"Show Sidebar" : @"Hide Sidebar";
        [back configure:label label:compact ? @"Notes" : @"" selected:NO palette:LMPaletteCurrent()];
        [back setIcon:compact ? LMIconBack : LMIconList];
        [back setToolTip:[label stringByAppendingString:@" (Ctrl+B)"]];
        CGFloat bw = MAX(h,[back fittingSize].width);
        if (compact && end-x-bw < LMSizeTabHeaderMin*scale+h) { [back setTitle:@""]; bw=h; }
        LNPlace(back,LNBox(r,x,buttonY,bw,h,rtl)); x += bw+LMSpace1;
    }
    if (compact) {
        [details configure:@"Note details" label:@"" selected:detailsOpen palette:LMPaletteCurrent()];
        [details setToolTip:shared ? @"Note details, agent access is on" : @"Note details"];
        [details setIcon:shared ? LMIconChip : LMIconSliders];
        end -= h;
        LNPlace(details,LNBox(r,end,buttonY,h,h,rtl));
        end -= LMSpace1;
    }
    [focus configure:focused ? @"Leave focus mode" : @"Focus mode" label:focused ? @"Done" : @"Focus"
            selected:focused palette:LMPaletteCurrent()];
    if (end-x < LMSizeTabHeaderMin*scale+[focus fittingSize].width) [focus setTitle:@""];
    end -= MAX(h,[focus fittingSize].width);
    LNPlace(focus,LNBox(r,end,buttonY,w-inset-end,h,rtl));
    LNPlace(titleField,LNBox(r,x,y,end-x-LMSpace1,titleH,rtl));
    y += titleH+LMSpace2;
    if (metadata) {
        CGFloat gap = LMSpace1;
        end = w-inset;
        [share setTitle:shared ? @"Agent Access On" : @"Allow Agent Access"];
        [paper setTitle:[[paper command] capitalizedString]];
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
    LNPlace(canvas,stage);
    [self layoutPalette:stage];
    stage.size.height = MAX(1,NSMinY([palette frame])-NSMinY(stage)-LMSpace2);
    [review placeIn:stage scale:scale];
}
- (void)arrange {
    BOOL rtl = LMViewIsRTL(self);
    LMColumnOptions options = [self columnOptions];
    NSRect bounds = [self bounds];
    columns = LMAdaptiveColumns(bounds,options,panes,YES);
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

- (void)focusSearch {
    focused = NO; page = LMList;
    if (![self singlePage] && panes.listHidden) { panes.listHidden=NO; [self savePanes]; }
    [self arrange];
    [[self window] makeFirstResponder:search];
    [search selectText:self];
}
- (void)showDetail {
    if (!currentID) return;
    page = LMDetail;
    [self arrange];
    [[self window] makeFirstResponder:canvas];
}
- (void)toggleFocus {
    if (!currentID) return;
    focused = !focused;
    [self showDetail];
}
- (BOOL)goBack {
    if (focused) { [self toggleFocus]; return YES; }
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
    if ((c == 27 || (c == NSLeftArrowFunctionKey && ([event modifierFlags]&NSAlternateKeyMask))) && [self goBack]) return;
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
    if ([action isEqual:@"browse"]) {
        if ([folders nameForKey:value]) [self choose:value from:folders enter:YES];
        return;
    }
    if ([args count]<3 || ![[args objectAtIndex:2] isEqual:currentID]) return;
    if ([action isEqual:@"tool"]) [self setTool:value];
    if ([action isEqual:@"color"]) [self setInkColor:value];
    [delegate workspaceAction:action value:value];
}
- (void)openMenu:(LMBarButton *)sender {
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:[sender toolTip]] autorelease];
    if (sender==share) {
        [self addEntry:@"Allow Agent Access" to:menu action:@"share" value:shared ? @"0" : @"1" checked:shared];
    } else if (sender==more) {
        for (NSUInteger i=0; i<[tools count]; i++)
            [self addEntry:toolNames[i] to:menu action:@"tool" value:toolIDs[i] checked:[tool isEqual:toolIDs[i]]];
        if (selectedObjects && [keep isHidden]) {
            [menu addItem:[NSMenuItem separatorItem]];
            [self addEntry:@"Keep Selection as Linked Note" to:menu action:@"keep" value:@"" checked:NO];
            [self addEntry:@"Ask Assistant About Selection…" to:menu action:@"ask" value:@"" checked:NO];
        }
    } else if (sender==color) {
        for (NSString *name in [NSArray arrayWithObjects:@"pen",@"fineliner",@"pencil",@"highlighter",nil])
            [self addEntry:[name capitalizedString] to:menu action:@"tool" value:name checked:[tool isEqual:name]];
        [menu addItem:[NSMenuItem separatorItem]];
        for (NSUInteger i=0;i<LNWidthCount;i++)
            [self addEntry:LNWidthNames[i] to:menu action:@"width" value:LNWidths[i] checked:strokeWidth==[LNWidths[i] doubleValue]];
        [menu addItem:[NSMenuItem separatorItem]];
        [self addEntry:@"Automatic" to:menu action:@"color" value:@"" checked:![ink length]];
        for (NSUInteger i=0; i<sizeof(pigments)/sizeof(*pigments); i++)
            [self addEntry:inkNames[i] to:menu action:@"color" value:pigments[i] checked:[ink isEqual:pigments[i]]];
    } else if (sender==paper) {
        for (NSString *style in [NSArray arrayWithObjects:@"plain",@"ruled",@"grid",@"dots",nil])
            [self addEntry:[style capitalizedString] to:menu action:@"paper" value:style checked:[[paper command] isEqual:style]];
    } else {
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
    else if (sender==focus) [self toggleFocus];
    else if (sender==details) { detailsOpen=!detailsOpen; [self arrange]; }
    else if (sender==create) {
        NSString *name = [filter hasPrefix:@"folder/"] ? [folders nameForKey:filter] : nil;
        [delegate workspaceAction:@"new" value:[[name retain] autorelease]];
    }
    else if (sender==browse && [self singlePage]) {
        page = LMNavigation; [self arrange]; [[self window] makeFirstResponder:folders];
    } else if (sender==more || sender==color || sender==file || sender==paper || sender==browse) {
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
        [self setTool:[sender command]];
        [delegate workspaceAction:@"tool" value:[sender command]];
    } else if ([sender superview] == notice) [self showMessage:nil];
    else if ([sender superview] == review) {
        [delegate workspaceAction:[[sender command] isEqual:@"Accept proposal"] ? @"accept" : @"dismiss" value:nil];
    } else {
        NSString *action = sender==undo ? @"undo" : sender==redo ? @"redo" : sender==ask ? @"ask" : @"keep";
        [delegate workspaceAction:action value:nil];
    }
}
@end
