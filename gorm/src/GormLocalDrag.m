// SPDX-License-Identifier: GPL-2.0-or-later
#import "GormWorkspaceParts.h"
#import "GormPlacement.h"

@implementation GormLocalDrag
- (void)dealloc { [image release]; [board release]; [super dealloc]; }
- (NSWindow *)draggingDestinationWindow { return window; }
- (NSPoint)draggingLocation { return point; }
- (NSPasteboard *)draggingPasteboard { return board; }
- (NSInteger)draggingSequenceNumber { return 1; }
- (id)draggingSource { return source; }
- (NSDragOperation)draggingSourceOperationMask { return operation; }
- (NSImage *)draggedImage { return image; }
- (NSPoint)draggedImageLocation { return imagePoint; }
- (void)slideDraggedImageTo:(NSPoint)p {}
- (NSArray *)namesOfPromisedFilesDroppedAtDestination:(NSURL *)url { return nil; }

// The deepest view accepting one of the types, then the window itself, as NSWindow does.
- (id)target {
    NSArray *types=[board types];
    NSView *view=[[[window contentView] superview] hitTest:point];
    while (view && ![types firstObjectCommonWithArray:[view registeredDraggedTypes]]) view=[view superview];
    return view ?: (id)window;
}
- (BOOL)drop {
    BOOL done=[destination prepareForDragOperation:self] && [destination performDragOperation:self];
    if (done && [destination respondsToSelector:@selector(concludeDragOperation:)]) [destination concludeDragOperation:self];
    return done;
}
// The target consumes draggedImageLocation in its own coordinate system.
// Use exactly the origin shown here, including for a flipped parent.
- (NSDragOperation)preview:(GormOverlay *)overlay name:(NSString *)name
                 accepted:(NSDragOperation)accepted snap:(BOOL)snap {
    NSPoint base=imagePoint;
    NSSize size=[image size];
    overlay->guideParent=nil;
    BOOL overlap=NO;
    BOOL freeform=[destination isKindOfClass:[GormViewWithSubviewsEditor class]] &&
        ![[destination editedObject] isKindOfClass:[NSSplitView class]];
    if (accepted && freeform) {
        NSView *parent=[destination editedObject];
        NSPoint center=[parent convertPoint:point fromView:nil], guides;
        NSRect frame=GormPlace(parent,size,center,snap,&guides);
        if (NSIsEmptyRect(frame)) accepted=NSDragOperationNone;
        else {
            imagePoint=[parent convertPoint:frame.origin toView:nil];
            base=[parent convertRect:frame toView:nil].origin;
            // Even an empty status label can occupy space in the archive.
            for (NSView *sibling in [parent subviews])
                if (NSIntersectsRect(frame,[sibling frame])) { overlap=YES; break; }
            overlay->guideParent=parent;
            NSPoint g=[overlay convertPoint:NSMakePoint(isnan(guides.x)?0:guides.x,isnan(guides.y)?0:guides.y) fromView:parent];
            overlay->guides=NSMakePoint(isnan(guides.x)?NAN:g.x,isnan(guides.y)?NAN:g.y);
        }
    }
    overlay->forbidden=!accepted;
    NSString *label=accepted ? [NSString stringWithFormat:@"+  %@   %g × %g%@",name,size.width,size.height,
        overlap ? @"   Overlap" : @""] : @"Cannot drop here";
    ASSIGN(overlay->badge,label);
    [overlay setImage:image at:base];
    [overlay setNeedsDisplay:YES];
    return accepted;
}

static CGFloat edgeSpeed(CGFloat distance) {
    return LMDragEdgeSpeedMax*MAX(0,1-distance/LMDragEdgeWidth);
}
static NSPoint scrollVelocity(NSView *canvas, NSPoint point) {
    NSRect r=[canvas visibleRect];
    NSPoint p=[canvas convertPoint:point fromView:nil];
    if (!NSPointInRect(p,r)) return NSZeroPoint;
    return NSMakePoint(edgeSpeed(NSMaxX(r)-p.x)-edgeSpeed(p.x-NSMinX(r)),
                       edgeSpeed(NSMaxY(r)-p.y)-edgeSpeed(p.y-NSMinY(r)));
}

- (void)runFrom:(NSEvent *)event {
    GormWorkspace *workspace=[GormWorkspace workspaceForDocument:[(id<IB>)[NSApp delegate] activeDocument]];
    NSString *name=workspace && source==workspace->library ? [workspace->library dragName] : nil;
    GormCanvas *canvas=name ? workspace->canvas : nil;
    NSWindow *edited=canvas ? canvas->edited : nil;
    NSPoint velocity=NSZeroPoint, remainder=NSZeroPoint;
    NSTimeInterval last=[NSDate timeIntervalSinceReferenceDate];
    BOOL snap=YES;
    GormOverlay *overlay=workspace ? workspace->overlay : nil;
    BOOL linking=[[board types] containsObject:GormLinkPboardType], cancelled=NO;
    point=[event locationInWindow];
    NSPoint start=point, offset=NSMakePoint(imagePoint.x-start.x,imagePoint.y-start.y);
    NSDragOperation accepted=NSDragOperationNone;
    for (;;) {
        NSAutoreleasePool *pool=[NSAutoreleasePool new];
        BOOL scrolling=!NSEqualPoints(velocity,NSZeroPoint);
        NSUInteger mask=NSLeftMouseUpMask|NSLeftMouseDraggedMask|NSMouseMovedMask|NSKeyDownMask;
        if (name) mask|=NSFlagsChangedMask;
        event=[NSApp nextEventMatchingMask:mask
            untilDate:scrolling ? [NSDate dateWithTimeIntervalSinceNow:1.0/60] : [NSDate distantFuture]
            inMode:NSEventTrackingRunLoopMode dequeue:YES];
        BOOL up=[event type]==NSLeftMouseUp;
        if (name && (!workspace->document || canvas->edited!=edited || ![window isKeyWindow])) cancelled=YES;
        else if ([event type]==NSKeyDown) cancelled=[[event characters] isEqual:@"\e"];
        else {
            if (event) {
                snap=([event modifierFlags]&NSShiftKeyMask)==0;
                if ([event type]!=NSFlagsChanged) point=[event locationInWindow];
            }
            if (canvas) {
                NSTimeInterval now=[NSDate timeIntervalSinceReferenceDate];
                NSPoint v=scrollVelocity(canvas,point);
                if (scrolling && !up && !NSEqualPoints(v,NSZeroPoint)) {
                    CGFloat dt=MIN(.05,MAX(0,now-last));
                    remainder.x+=velocity.x*dt;
                    remainder.y+=velocity.y*dt;
                    NSPoint origin=[canvas visibleRect].origin;
                    [canvas scrollPoint:NSMakePoint(origin.x+trunc(remainder.x),origin.y+trunc(remainder.y))];
                    remainder.x-=trunc(remainder.x);
                    remainder.y-=trunc(remainder.y);
                } else remainder=NSZeroPoint;
                velocity=v;
                last=now;
            }
            imagePoint=NSMakePoint(point.x+offset.x,point.y+offset.y);
            id next=[self target];
            if (next!=destination) {
                if ([destination respondsToSelector:@selector(draggingExited:)]) [destination draggingExited:self];
                destination=next;
                accepted=[next respondsToSelector:@selector(draggingEntered:)] ? [next draggingEntered:self] : NSDragOperationNone;
            } else if ([next respondsToSelector:@selector(draggingUpdated:)]) accepted=[next draggingUpdated:self];
            if (linking) [overlay setLinking:YES cursor:point];
            else if (name) accepted=[self preview:overlay name:name accepted:accepted snap:snap];
            else [overlay setImage:image at:imagePoint];
            [window displayIfNeeded];
            [window flushWindow];
        }
        [pool release];
        if (up || cancelled) break;
    }
    if (name) {
        DESTROY(overlay->badge);
        overlay->guideParent=nil;
    }
    [overlay setImage:nil at:NSZeroPoint];
    [overlay setLinking:NO cursor:NSZeroPoint];
    BOOL done=!cancelled && accepted!=NSDragOperationNone && [self drop];
    if (!done && [destination respondsToSelector:@selector(draggingExited:)]) [destination draggingExited:self];
    if (!done && linking) [(id<GormAppDelegate>)[NSApp delegate] stopConnecting];
    // The inspector was filled when the drag began, before there was a destination.
    if (done && linking) [[(id)[NSApp delegate] inspectorsManager] updateSelection];
    if (done && name) [window makeFirstResponder:destination];
    if (!cancelled && [source respondsToSelector:@selector(draggedImage:endedAt:deposited:)])
        [source draggedImage:image endedAt:[window convertBaseToScreen:point] deposited:done];
    [window setViewsNeedDisplay:YES];
    [[window contentView] setNeedsDisplay:YES];
}
+ (GormLocalDrag *)drag:(NSPasteboard *)pasteboard image:(NSImage *)picture at:(NSPoint)base source:(id)sender window:(NSWindow *)w {
    GormLocalDrag *drag=[[self new] autorelease];
    drag->window=w;
    drag->board=[pasteboard retain];
    drag->image=[picture retain];
    drag->source=sender;
    drag->imagePoint=base;
    drag->operation=[sender respondsToSelector:@selector(draggingSourceOperationMaskForLocal:)] ?
        [sender draggingSourceOperationMaskForLocal:YES] : NSDragOperationCopy;
    return drag;
}
+ (void)dragImage:(NSImage *)picture at:(NSPoint)base event:(NSEvent *)event
    pasteboard:(NSPasteboard *)pasteboard source:(id)sender window:(NSWindow *)w {
    [[self drag:pasteboard image:picture at:base source:sender window:w] runFrom:event];
}
+ (BOOL)drop:(NSPasteboard *)pasteboard on:(id)target frame:(NSRect)rect window:(NSWindow *)w {
    NSView *parent=[target editedObject];
    NSPoint base=[parent convertPoint:rect.origin toView:nil];
    GormLocalDrag *drag=[self drag:pasteboard image:nil at:base source:nil window:w];
    drag->point=[parent convertPoint:NSMakePoint(NSMidX(rect),NSMidY(rect)) toView:nil];
    drag->destination=target;
    return [drag drop];
}
+ (void)linkFrom:(id)object view:(NSView *)view document:(GormDocument *)document event:(NSEvent *)event {
    NSString *name=[document nameForObject:object];
    if (!name || [name isEqual:@"NSFirst"]) return;
    id delegate=[NSApp delegate];
    NSPasteboard *pb=[NSPasteboard pasteboardWithName:NSDragPboard];
    [pb declareTypes:[NSArray arrayWithObject:GormLinkPboardType] owner:nil];
    [pb setString:name forType:GormLinkPboardType];
    [delegate displayConnectionBetween:object and:nil];
    [delegate startConnecting];
    [self dragImage:[delegate linkImage] at:[event locationInWindow] event:event pasteboard:pb source:nil window:[view window]];
}
@end

@implementation GormOverlay
- (void)dealloc { [image release]; [badge release]; [super dealloc]; }
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (BOOL)isOpaque { return NO; }
- (NSRect)imageRect { NSSize s=[image size]; return image ? NSMakeRect(origin.x,origin.y,s.width,s.height) : NSZeroRect; }
- (void)setImage:(NSImage *)picture at:(NSPoint)base {
    if (image) [self setNeedsDisplayInRect:NSInsetRect([self imageRect],-3,-3)];
    ASSIGN(image,picture);
    origin=[self convertPoint:base fromView:nil];
    if (image) [self setNeedsDisplayInRect:NSInsetRect([self imageRect],-3,-3)];
}
- (BOOL)rect:(NSRect *)r of:(id)object {
    if (!object || ![document windowAndRect:r forObject:object] || NSIsEmptyRect(*r)) return NO;
    *r=[self convertRect:*r fromView:nil];
    return YES;
}
- (void)setLinking:(BOOL)flag cursor:(NSPoint)base {
    linking=flag;
    cursor=[self convertPoint:base fromView:nil];
    [self setNeedsDisplay:YES];
}
- (id)source { return source; }
- (void)setSource:(id)from destination:(id)to {
    if (source==from && destination==to) return;
    source=from;
    destination=to;
    [self setNeedsDisplay:YES];
}
- (void)frame:(NSRect)r color:(int)hex {
    NSBezierPath *path=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r,-2.5,-2.5) xRadius:6 yRadius:6];
    [path setLineWidth:2.5];
    [LMColor(hex) set];
    [path stroke];
}
- (void)drawRect:(NSRect)dirty {
    NSRect r=[self imageRect];
    NSRect guideArea=guideParent ? [self convertRect:[guideParent visibleRect] fromView:guideParent] : NSZeroRect;
    if (!NSIsEmptyRect(guideArea) && (isfinite(guides.x) || isfinite(guides.y))) {
        // A centre guide through a button title looks like struck-out text.
        [NSGraphicsContext saveGraphicsState];
        NSBezierPath *mask=[NSBezierPath bezierPathWithRect:guideArea];
        for (NSView *sibling in [guideParent subviews])
            [mask appendBezierPathWithRect:[self convertRect:[sibling frame] fromView:guideParent]];
        [mask setWindingRule:NSEvenOddWindingRule];
        [mask addClip];
        [LMColorAccentText() set];
        if (isfinite(guides.x)) NSRectFill(NSMakeRect(floor(guides.x),NSMinY(guideArea),1,NSHeight(guideArea)));
        if (isfinite(guides.y)) NSRectFill(NSMakeRect(NSMinX(guideArea),floor(guides.y),NSWidth(guideArea),1));
        [NSGraphicsContext restoreGraphicsState];
    }
    if (image) [image drawInRect:r fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:badge && forbidden ? .4 : .95];
    if (badge) {
        LMPalette palette=LMPaletteCurrent();
        [LMRawColor(forbidden ? palette.critical : palette.accentText) set];
        NSFrameRectWithWidth(NSInsetRect(r,-2,-2),2);
        NSDictionary *attrs=[NSDictionary dictionaryWithObjectsAndKeys:LMFont(12,YES),NSFontAttributeName,
            LMRawColor(forbidden ? palette.critical : palette.accentText),NSForegroundColorAttributeName,nil];
        NSSize size=[badge sizeWithAttributes:attrs];
        CGFloat w=ceil(size.width)+24, h=ceil(size.height)+8;
        CGFloat x=MAX(0,MIN(floor(NSMidX(r)-w/2),NSWidth([self bounds])-w));
        CGFloat y=NSMaxY(r)+LMSpace2;
        if (y+h>NSHeight([self bounds]) || (guideParent && NSMinY(r)-NSMinY(guideArea)<h+LMSpace2))
            y=MAX(0,NSMinY(r)-LMSpace2-h);
        NSBezierPath *pill=[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x,y,w,h) xRadius:8 yRadius:8];
        [LMColorSurfaceBg() setFill];
        [pill fill];
        [pill stroke];
        [badge drawAtPoint:NSMakePoint(x+12,y+4) withAttributes:attrs];
    }
    NSRect a,b=NSZeroRect;
    if (!source || ![self rect:&a of:source]) return;
    BOOL end=[self rect:&b of:destination];
    if (end || linking) {
        NSPoint from=NSMakePoint(NSMidX(a),NSMidY(a)), to=end ? NSMakePoint(NSMidX(b),NSMidY(b)) : cursor;
        CGFloat dx=MAX(40,fabs(to.x-from.x)/2)*(to.x<from.x?-1:1);
        NSBezierPath *path=[NSBezierPath bezierPath];
        [path moveToPoint:from];
        [path curveToPoint:to controlPoint1:NSMakePoint(from.x+dx,from.y) controlPoint2:NSMakePoint(to.x-dx,to.y)];
        [path setLineWidth:5];
        [LMColor(0xffffff) set];
        [path stroke];
        [path setLineWidth:2.5];
        [LMColor(0x7857e8) set];
        [path stroke];
        for (int i=0;i<2;i++) {
            NSPoint p=i?to:from;
            LMFill(NSMakeRect(p.x-6,p.y-6,12,12),0xffffff,6);
            LMFill(NSMakeRect(p.x-4,p.y-4,8,8),i?0x7857e8:0x1f9d68,4);
        }
    }
    [self frame:a color:0x1f9d68];
    if (end) [self frame:b color:0x7857e8];
}
@end
