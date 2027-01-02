// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNReferencePane.h"
#import "LNCanvas.h"
#import "LNPages.h"
#import "../kit/LumenBar.h"
#import "../kit/LumenFormats.h"
#import "../kit/LumenIcons.h"

// LNWorkspace links the kit's implementation once for the whole app.
#define LM_PANE_DIVIDER_EXTERNAL
#import "../kit/LumenPaneDivider.inc"

@interface NSObject (LNReferenceActions)
- (void)closeReference:(id)sender;
- (void)placeReferenceIDs:(NSArray *)ids atWindowPoint:(NSPoint)point;
- (void)placeReferenceCrop:(NSRect)rect atWindowPoint:(NSPoint)point;
@end

@interface LNReferencePane (Interaction) <LNCanvasDelegate>
- (void)arrange;
- (void)updatePage;
- (void)placeAt:(NSPoint)windowPoint;
- (BOOL)canDropAt:(NSPoint)windowPoint;
@end

// Use the canvas's single input path for mouse and tablet, including palm
// rejection and cancellation. All stored selection geometry is on paper.
@interface LNCanvas (ReferenceInput)
- (void)begin:(NSPoint)point pressure:(CGFloat)pressure mode:(NSString *)mode clicks:(NSInteger)clicks;
- (void)drag:(NSPoint)point pressure:(CGFloat)pressure;
- (void)end:(NSPoint)point pressure:(CGFloat)pressure;
- (void)cancelGesture;
- (void)viewportChanged;
- (NSRect)viewRect:(NSRect)rect;
- (NSDictionary *)hit:(NSPoint)point;
@end

@interface LNExcerptBadge : NSView {
    BOOL accepted;
}
- (void)showAt:(NSPoint)point accepted:(BOOL)flag;
@end
@implementation LNExcerptBadge
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)showAt:(NSPoint)point accepted:(BOOL)flag {
    accepted = flag;
    NSRect area = [[self superview] bounds];
    NSSize size = [self frame].size;
    [self setFrameOrigin:NSMakePoint(MAX(NSMinX(area),MIN(NSMaxX(area)-size.width,point.x+LMSpace3)),
                                    MAX(NSMinY(area),MIN(NSMaxY(area)-size.height,point.y+LMSpace3)))];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    NSRect box = [self bounds];
    [(accepted ? LMColorAccent() : LMColorSurfaceBg()) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:box xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
    LMDrawIcon(accepted ? LMIconPlus : LMIconCopy,NSInsetRect(box,LMSpace2,LMSpace2),
               accepted ? LMColorOnAccent() : LMColorInk(),NO);
}
@end

@interface LNReferenceCanvas : LNCanvas {
    BOOL cropping;
    NSRect cropBounds, region, pending;
    LNExcerptBadge *badge;
}
- (BOOL)cropping;
- (void)setCropping:(BOOL)enabled;
- (NSRect)region;
@end

@implementation LNReferenceCanvas
- (NSString *)accessibilityLabel { return @"Reference, read only"; }
- (BOOL)cropping { return cropping; }
- (NSRect)region { return region; }
- (void)setCropping:(BOOL)enabled {
    [self cancelGesture];
    cropping = enabled;
    [self setFingerDrawing:enabled];
    region = NSZeroRect;
    [self selectIDs:nil];
}
- (void)selectIDs:(NSArray *)keys {
    if ([keys count] && cropping) {
        cropping = NO;
        region = NSZeroRect;
        [self setFingerDrawing:NO];
    }
    [super selectIDs:keys];
}
// Finger taps select an object. Motion still pans, except while the user
// has explicitly chosen Crop. The canvas cancels a crop on a second touch.
- (BOOL)followAt:(NSPoint)point {
    NSDictionary *hit = [self hit:point];
    [self selectIDs:hit ? [NSArray arrayWithObject:LNKey(hit)] : nil];
    return hit!=nil;
}
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)index {
    if (![self lumenAccessibilityFocusAtIndex:index]) return NO;
    [self selectIDs:[NSArray arrayWithObject:LNKey([objects objectAtIndex:index])]];
    return YES;
}
- (void)viewportChanged {
    [super viewportChanged];
    [(LNReferencePane *)delegate updatePage];
}
- (void)cancelGesture {
    [badge removeFromSuperview]; badge = nil;
    pending = NSZeroRect;
    [super cancelGesture];
}
- (void)begin:(NSPoint)p pressure:(CGFloat)pressure mode:(NSString *)mode clicks:(NSInteger)clicks {
    [self cancelGesture];
    [[self window] makeFirstResponder:self];
    NSPoint point = [self paperPoint:p];
    if (cropping) {
        if (!NSPointInRect(point,region)) {
            for (NSDictionary *o in objects) {
                if (![LNKind(o) isEqual:@"image"] || ![[o objectForKey:@"locked"] boolValue]) continue;
                cropBounds = LNFrame(o);
                if (!NSPointInRect(point,cropBounds)) continue;
                start = point;
                gesture = @"crop";
                return;
            }
            return;
        }
    } else {
        NSDictionary *hit = [self hit:point];
        // The space between strokes is part of a lasso's drag target.
        NSRect group = NSZeroRect;
        if ([selection count]>1 && (!hit || [[hit objectForKey:@"locked"] boolValue]))
            for (NSDictionary *o in objects)
                if ([selection containsObject:LNKey(o)]) group = NSUnionRect(group,LNFrame(o));
        if (!hit && !NSPointInRect(point,group)) {
            [super begin:p pressure:pressure mode:@"select" clicks:clicks];
            return;
        }
        NSString *key = LNKey(hit);
        if (hit && ([[NSApp currentEvent] modifierFlags] & NSShiftKeyMask)) {
            NSMutableSet *keys = [NSMutableSet setWithSet:selection];
            if ([keys containsObject:key]) [keys removeObject:key]; else [keys addObject:key];
            [self selectIDs:[keys allObjects]];
            return;
        }
        // A press on any member lifts the entire lasso, even on a PDF.
        if (!NSPointInRect(point,group) && ![selection containsObject:key])
            [self selectIDs:[NSArray arrayWithObject:key]];
    }
    start = p;
    gesture = @"excerpt";
}
- (void)drag:(NSPoint)p pressure:(CGFloat)pressure {
    if ([gesture isEqual:@"crop"]) {
        pending = NSIntersectionRect(cropBounds,LNBox(start,[self paperPoint:p]));
        [self setNeedsDisplay:YES];
    } else if ([gesture isEqual:@"excerpt"]) {
        if (!badge && hypot(p.x-start.x,p.y-start.y)<LMDragThreshold) return;
        NSView *host = [[self superview] superview];
        if (!badge) {
            badge = [[[LNExcerptBadge alloc] initWithFrame:NSMakeRect(0,0,LMSizeTarget,LMSizeTarget)] autorelease];
            [host addSubview:badge];
        }
        BOOL accept = [(LNReferencePane *)delegate canDropAt:[self convertPoint:p toView:nil]];
        [badge showAt:[self convertPoint:p toView:host] accepted:accept];
    } else [super drag:p pressure:pressure];
}
- (void)end:(NSPoint)p pressure:(CGFloat)pressure {
    if ([gesture isEqual:@"crop"]) {
        [self drag:p pressure:pressure];
        NSRect box = [self viewRect:pending];
        region = MIN(NSWidth(box),NSHeight(box))>=LMDragThreshold ? pending : NSZeroRect;
        [self cancelGesture];
        [delegate canvasSelectionChanged:self];
    } else if ([gesture isEqual:@"excerpt"]) {
        NSPoint point = [self convertPoint:p toView:nil];
        BOOL drop = (badge || hypot(p.x-start.x,p.y-start.y)>=LMDragThreshold) &&
                    [(LNReferencePane *)delegate canDropAt:point];
        [self cancelGesture];
        if (drop) [(LNReferencePane *)delegate placeAt:point];
    } else [super end:p pressure:pressure];
}
- (void)drawRect:(NSRect)dirty {
    [super drawRect:dirty];
    NSRect box = [gesture isEqual:@"crop"] ? pending : region;
    if (NSIsEmptyRect(box)) return;
    NSBezierPath *path = [NSBezierPath bezierPathWithRect:[self viewRect:box]];
    [[LMColorAccent() colorWithAlphaComponent:.15] setFill]; [path fill];
    [LMColorOnAccent() setStroke]; [path setLineWidth:LMStrokeFocus+2*LMStrokeRule]; [path stroke];
    [LMColorAccent() setStroke]; [path setLineWidth:LMStrokeFocus]; [path stroke];
}
- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    unichar c = [chars length] ? [chars characterAtIndex:0] : 0;
    if (c==27 && gesture) [self cancelGesture];
    else if (c==27 && cropping) [self setCropping:NO];
    else if (c==27 && ![selection count]) [(LNReferencePane *)delegate toggleDrawer];
    else if (c==NSCarriageReturnCharacter && (!NSIsEmptyRect(region) || [selection count])) {
        if (![event isARepeat]) [(LNReferencePane *)delegate placeAt:NSZeroPoint];
    } else if ((c==NSPageUpFunctionKey || c==NSPageDownFunctionKey) && [self pageCount]) {
        [self setCropping:cropping];
        [self goToPage:[self currentPage]+(c==NSPageUpFunctionKey ? -1 : 1)];
    } else [super keyDown:event];
}
@end

@implementation LNReferencePane
- (BOOL)isFlipped { return YES; }
- (NSString *)accessibilityLabel { return [NSString stringWithFormat:@"Reference, %@",title]; }
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [title release];
    [super dealloc];
}
- (void)canvas:(LNCanvas *)canvas replaceObjects:(NSArray *)objects {
    // A reference never writes back, including through responder actions.
}
- (NSDictionary *)previewForCard:(NSDictionary *)card {
    return [owner respondsToSelector:@selector(previewForCard:)] ? [owner previewForCard:card] : nil;
}
- (void)canvasSelectionChanged:(LNCanvas *)canvas {
    [place setEnabled:[reference cropping] ? !NSIsEmptyRect([reference region]) : [[reference selectedIDs] count]>0];
    [crop configure:@"Crop a page image" label:@"Crop" selected:[reference cropping] palette:LMPaletteCurrent()];
}
- (void)updatePage {
    NSUInteger page = [reference currentPage], count = [reference pageCount];
    [previous setEnabled:page>1];
    [next setEnabled:page<count];
    [self setNeedsDisplayInRect:indicator];
}
- (BOOL)canDropAt:(NSPoint)p {
    if (!writer || [writer isHiddenOrHasHiddenAncestor]) return NO;
    NSView *root = [[self window] contentView];
    return [root hitTest:[[root superview] convertPoint:p fromView:nil]]==writer;
}
- (void)placeAt:(NSPoint)p {
    BOOL image = [reference cropping];
    NSArray *keys = [reference selectedIDs];
    NSRect rect = [reference region];
    if (image ? NSIsEmptyRect(rect) : ![keys count]) return;
    if ([workspace isHidden]) [self toggleDrawer];
    if (image) [owner placeReferenceCrop:rect atWindowPoint:p];
    else [owner placeReferenceIDs:keys atWindowPoint:p];
}
- (void)pressed:(LMBarButton *)button {
    if (button==dismiss) [owner closeReference:self];
    else if (button==toggle) [self toggleDrawer];
    else if (button==place) [self placeAt:NSZeroPoint];
    else {
        if (button==crop) [reference setCropping:![reference cropping]];
        else if (button==fit) {
            if ([reference pageCount]) [reference fitPage:nil]; else [reference zoomToFit:nil];
        } else {
            [reference setCropping:[reference cropping]];
            [reference goToPage:[reference currentPage]+(button==next ? 1 : -1)];
        }
        [[self window] makeFirstResponder:reference];
    }
}
- (LMBarButton *)button:(NSString *)name label:(NSString *)label icon:(NSInteger)icon {
    LMBarButton *button = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [button configure:name label:label selected:NO palette:LMPaletteCurrent()];
    [button setIcon:icon];
    [button setTarget:self];
    [button setAction:@selector(pressed:)];
    [self addSubview:button];
    return button;
}
- (void)refreshSource:(NSDictionary *)note {
    NSString *name = [[note objectForKey:@"title"] copy];
    [title release]; title = name ?: @"Untitled";
    BOOL book = LNNotebook([note objectForKey:@"paper"]);
    BOOL changed = book != ([reference pageCount]>0);
    hasImages = NO;
    NSArray *objects = [note objectForKey:@"objects"];
    if ([owner respondsToSelector:@selector(placeReferenceCrop:atWindowPoint:)])
        for (NSDictionary *o in objects)
            if ([LNKind(o) isEqual:@"image"] && [[o objectForKey:@"locked"] boolValue]) {
                hasImages = YES; break;
            }
    if (!hasImages && [reference cropping]) [reference setCropping:NO];
    [reference setLayers:[note objectForKey:@"layers"] active:[note objectForKey:@"activeLayer"]];
    [reference showObjects:objects paper:[note objectForKey:@"paper"]];
    [reference setMinimumPages:[[note objectForKey:@"pages"] unsignedIntegerValue]];
    [self arrange];
    if (changed) [reference zoomToFit:nil];
    [self updatePage];
    [self canvasSelectionChanged:reference];
    [reference setNeedsDisplay:YES];
}
- (void)appearance:(NSNotification *)notification {
    scale = MAX(1,MIN(2,[[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]));
    for (LMBarButton *button in [NSArray arrayWithObjects:toggle,dismiss,place,crop,fit,previous,next,nil]) {
        [button configure:[button command] label:[button title] selected:button==crop && [reference cropping]
                   palette:LMPaletteCurrent()];
        [button setFont:LMFont(LMTypeActionSize*scale,NO)];
    }
    [self arrange];
}
- (void)hostResized:(NSNotification *)notification { [self arrange]; }
- (void)toggleDrawer {
    if (compact) folded = !folded;
    else widths.listHidden = !widths.listHidden;
    [self arrange];
    if (![reference isHidden]) [[self window] makeFirstResponder:reference];
    else if (writer && ![writer isHiddenOrHasHiddenAncestor]) [[self window] makeFirstResponder:writer];
}
- (void)resizePane:(LMPane)pane by:(CGFloat)delta finished:(BOOL)finished {
    if (!resizing) {
        if (finished || delta) return;
        resizing = YES;
        dragStart = widths;
        startWidth = NSWidth([self frame]);
        maxWidth = MIN(LMLayoutListMax,NSWidth([[self superview] bounds])-ceil(LMLayoutDetailMin*scale));
    }
    widths = LMTrackPane(self,self,@selector(arrange),dragStart,pane,startWidth,delta,
                         ceil(LMLayoutListMin*scale),maxWidth,finished);
    if (finished) {
        resizing = NO;
        [[NSUserDefaults standardUserDefaults] setDouble:widths.listWidth forKey:@"ReferenceWidth"];
    }
    [self arrange];
}
- (void)arrange {
    NSView *host = [self superview];
    if (!host) return;
    NSRect bounds = [host bounds];
    BOOL rtl = LMViewIsRTL(self);
    LMColumnOptions options = {.hasList=YES,.page=LMDetail,.rtl=rtl,
        .listMin=ceil(LMLayoutListMin*scale), .detailMin=ceil(LMLayoutDetailMin*scale),
        .listWidth=round(NSWidth(bounds)/3)};
    compact = LMSinglePage(bounds,options,YES);
    LMLayout layout = LMAnimatedColumns(self,self,@selector(arrange),bounds,options,widths,YES);
    BOOL hidden = compact ? folded : NSIsEmptyRect(layout.list);
    BOOL split = !compact && !hidden;
    BOOL book = [reference pageCount]>0;
    CGFloat gap = LMSpace2, h = MAX(LMSizeTouchTarget,ceil(LMTypeLabelHeight*scale)+LMSpace2);
    CGFloat header = h+2*LMSpace1;
    NSRect frame = layout.list, work = layout.detail;
    if (!split) {
        // Reserve a real strip above the paper, including when folded. On
        // very short windows the drawer becomes its own page until dismissed.
        CGFloat height = NSHeight(bounds);
        CGFloat extent = hidden ? header : MAX(floor(height*.4),3*header+3*LMSizeTouchTarget);
        if (!hidden && height-extent<LMLayoutCompactMin) extent = height;
        NSDivideRect(bounds,&frame,&work,MIN(height,extent),[host isFlipped] ? NSMinYEdge : NSMaxYEdge);
    }
    if (!NSEqualRects([self frame],frame)) [self setFrame:frame];
    if (!NSIsEmptyRect(work) && !NSEqualRects([workspace frame],work)) [workspace setFrame:work];
    [workspace setHidden:NSIsEmptyRect(work) || wasHidden];
    NSRect area = [self bounds];
    CGFloat w = NSWidth(area), height = NSHeight(area), y = LMSpace1;
    [toggle configure:hidden ? @"Show Reference" : @"Hide Reference" label:@"" selected:NO palette:LMPaletteCurrent()];
    [toggle setIcon:split ? LMIconBack : hidden ? LMIconDown : LMIconUp];
    [toggle setFrame:LMLogicalRect(area,NSMakeRect(gap,y,h,h),rtl)];
    [dismiss setFrame:LMLogicalRect(area,NSMakeRect(w-gap-h,y,h,h),rtl)];
    heading = NSMakeRect(2*gap+h,y,MAX(1,w-4*gap-2*h),h);
    if (hidden && ![reference isHidden]) {
        [reference cancelGesture];
        if ([[self window] firstResponder]==reference && writer && ![writer isHiddenOrHasHiddenAncestor])
            [[self window] makeFirstResponder:writer];
    }
    [reference setHidden:hidden];
    [fit setHidden:hidden];
    [place setHidden:hidden];
    [crop setHidden:hidden || !hasImages];
    [previous setHidden:hidden || !book];
    [next setHidden:hidden || !book];
    CGFloat edge = split ? LMSizeDividerHit : 0;
    [divider placeAt:rtl ? edge/2 : w-edge/2 inBounds:area rtl:rtl visible:split];
    indicator = NSZeroRect;
    if (!hidden) {
        CGFloat bottom = height;
        if (book) {
            bottom -= header;
            CGFloat py = bottom+LMSpace1;
            [previous setFrame:LMLogicalRect(area,NSMakeRect(gap,py,h,h),rtl)];
            [next setFrame:LMLogicalRect(area,NSMakeRect(w-gap-h,py,h,h),rtl)];
            indicator = NSMakeRect(2*gap+h,py,w-4*gap-2*h,h);
        }
        // Use one row when the title and all the labels fit. Preserve the
        // full excerpt action before shortening the Fit or Add labels.
        CGFloat cropWidth = hasImages ? MAX(LMSizeButtonMinWidth,[crop fittingSize].width)+gap : 0;
        [fit setTitle:@"Fit"];
        [place setTitle:@"Add Excerpt"];
        CGFloat fitWidth = MAX(h,[fit fittingSize].width);
        if (fitWidth+cropWidth+[place fittingSize].width+3*gap>w) {
            [fit setTitle:@""]; fitWidth = h;
        }
        CGFloat room = w-fitWidth-cropWidth-3*gap;
        if ([place fittingSize].width>room) [place setTitle:@"Add"];
        if ([place fittingSize].width>room) [place setTitle:@""];
        CGFloat width = MAX(h,[place fittingSize].width);
        CGFloat actions = fitWidth+cropWidth+width+gap;
        BOOL joined = NSWidth(heading)>=actions+gap+LMLayoutNavigationMin*scale;
        CGFloat x = joined ? NSMaxX(heading)-actions : gap;
        if (joined) heading.size.width -= actions+gap;
        else y = header;
        [fit setFrame:LMLogicalRect(area,NSMakeRect(x,y,fitWidth,h),rtl)];
        if (hasImages) [crop setFrame:LMLogicalRect(area,NSMakeRect(x+fitWidth+gap,y,cropWidth-gap,h),rtl)];
        [place setFrame:LMLogicalRect(area,NSMakeRect(joined ? x+actions-width : w-width-gap,y,width,h),rtl)];
        y = joined ? header : y+h+gap;
        NSRect stage = NSMakeRect(rtl ? edge : 0,y,w-edge,MAX(1,bottom-y-LMStrokeRule));
        if (!NSEqualRects([reference frame],stage)) [reference setFrame:stage];
    }
    id responder = [[self window] firstResponder];
    if ([responder isKindOfClass:[NSView class]] && [responder isHiddenOrHasHiddenAncestor])
        [[self window] makeFirstResponder:toggle];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    [LMColorSidebarBg() setFill]; NSRectFill(dirty);
    NSRect bounds = [self bounds];
    BOOL rtl = LMViewIsRTL(self);
    CGFloat size = LMSizeIcon;
    NSRect icon = NSMakeRect(NSMinX(heading),floor(NSMidY(heading)-size/2),size,size);
    LMDrawIcon(LMIconLock,LMLogicalRect(bounds,icon,rtl),LMColorMuted(),rtl);
    NSFont *font = LMFont(LMTypeLabelSize*scale,YES);
    NSRect text = NSInsetRect(heading,0,floor((NSHeight(heading)-[font defaultLineHeightForFont])/2));
    text.origin.x += size+LMSpace2; text.size.width -= size+LMSpace2;
    LMDrawLabel(title,LMLogicalRect(bounds,text,rtl),font,LMColorInk());
    if (!NSIsEmptyRect(indicator)) {
        NSString *pages = [NSString stringWithFormat:@"%@ / %@",LMFormatInteger([reference currentPage]),
                           LMFormatInteger([reference pageCount])];
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:font,NSFontAttributeName,
                               LMColorMuted(),NSForegroundColorAttributeName,nil];
        pages = LMFitTabular(pages,NSWidth(indicator),attrs);
        NSSize size = LMMeasureTabularString(pages,attrs);
        LMDrawTabularString(pages,NSMakePoint(floor(NSMidX(indicator)-size.width/2),
                                             floor(NSMidY(indicator)-size.height/2)),attrs);
    }
    [LMColorBorder() setFill];
    if (compact || [reference isHidden])
        NSRectFill(NSMakeRect(0,NSHeight(bounds)-LMStrokeRule,NSWidth(bounds),LMStrokeRule));
    else NSRectFill(NSMakeRect(rtl ? 0 : NSWidth(bounds)-LMStrokeRule,0,LMStrokeRule,NSHeight(bounds)));
}
- (void)present:(NSDictionary *)note workspace:(NSView *)view owner:(id)controller {
    owner = controller;
    workspace = view;
    NSView *host = [self superview];
    originalMask = [workspace autoresizingMask];
    originalFrame = [workspace frame];
    originalBounds = [host bounds];
    wasHidden = [workspace isHidden];
    wasPosting = [host postsFrameChangedNotifications];
    [workspace setAutoresizingMask:NSViewNotSizable];
    for (NSView *v in [workspace subviews])
        if ([v isKindOfClass:[LNCanvas class]]) { writer = (LNCanvas *)v; break; }
    reference = [[[LNReferenceCanvas alloc] initWithFrame:NSZeroRect] autorelease];
    [reference setReadOnly:YES];
    [reference unregisterDraggedTypes];
    [reference setTool:@"select"];
    [reference setDelegate:self];
    [self addSubview:reference];
    toggle = [self button:@"Hide Reference" label:@"" icon:LMIconBack];
    dismiss = [self button:@"Close Reference" label:@"" icon:LMIconClose];
    fit = [self button:@"Fit Reference" label:@"" icon:LMIconDocument];
    crop = [self button:@"Crop a page image" label:@"Crop" icon:-1];
    [crop setTonal:YES];
    place = [self button:@"Add Excerpt" label:@"Add Excerpt" icon:LMIconPlus];
    [place setTonal:YES];
    previous = [self button:@"Previous Reference Page" label:@"" icon:LMIconBack];
    next = [self button:@"Next Reference Page" label:@"" icon:LMIconForward];
    divider = [[[LMPaneDivider alloc] initWithOwner:self pane:LMList] autorelease];
    widths.listWidth = [[NSUserDefaults standardUserDefaults] doubleForKey:@"ReferenceWidth"];
    nextKey = [writer nextKeyView];
    [writer setNextKeyView:toggle];
    [toggle setNextKeyView:dismiss]; [dismiss setNextKeyView:fit]; [fit setNextKeyView:crop];
    [crop setNextKeyView:place]; [place setNextKeyView:reference]; [reference setNextKeyView:previous];
    [previous setNextKeyView:next]; [next setNextKeyView:nextKey ?: (NSView *)toggle];
    [host setPostsFrameChangedNotifications:YES];
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(hostResized:) name:NSViewFrameDidChangeNotification object:host];
    [center addObserver:self selector:@selector(appearance:) name:LMAppearanceDidChangeNotification object:nil];
    [self appearance:nil];
    [self refreshSource:note];
    if (![reference pageCount]) [reference zoomToFit:nil];
    if ([workspace isHidden]) [[self window] makeFirstResponder:reference];
}
+ (instancetype)showIn:(NSView *)host workspace:(NSView *)view source:(NSDictionary *)note owner:(id)controller {
    LNReferencePane *pane = [[[self alloc] initWithFrame:NSZeroRect] autorelease];
    [host addSubview:pane];
    [pane present:note workspace:view owner:controller];
    return pane;
}
- (void)close {
    NSView *host = [self superview];
    if (!host) return;
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [host setPostsFrameChangedNotifications:wasPosting];
    [reference cancelGesture];
    [reference setDelegate:nil];
    [writer setNextKeyView:nextKey];
    [next setNextKeyView:nil];
    [workspace setHidden:wasHidden];
    [workspace setFrame:NSEqualRects(originalFrame,originalBounds) ? [host bounds] : originalFrame];
    [workspace setAutoresizingMask:originalMask];
    id focus = [[self window] firstResponder];
    if ([focus isKindOfClass:[NSView class]] && [focus isDescendantOf:self])
        [[self window] makeFirstResponder:writer];
    owner = nil;
    [self removeFromSuperview];
}
@end
