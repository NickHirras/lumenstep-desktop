// SPDX-License-Identifier: GPL-2.0-or-later
#import "GormWorkspaceParts.h"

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
- (void)runFrom:(NSEvent *)event {
    GormWorkspace *workspace=[GormWorkspace workspaceForDocument:[(id<IB>)[NSApp delegate] activeDocument]];
    GormOverlay *overlay=workspace ? workspace->overlay : nil;
    BOOL linking=[[board types] containsObject:GormLinkPboardType], cancelled=NO;
    NSPoint start=[event locationInWindow], offset=NSMakePoint(imagePoint.x-start.x,imagePoint.y-start.y);
    NSDragOperation accepted=NSDragOperationNone;
    for (;;) {
        NSAutoreleasePool *pool=[NSAutoreleasePool new];
        event=[NSApp nextEventMatchingMask:NSLeftMouseUpMask|NSLeftMouseDraggedMask|NSMouseMovedMask|NSKeyDownMask
            untilDate:[NSDate distantFuture] inMode:NSEventTrackingRunLoopMode dequeue:YES];
        BOOL up=[event type]==NSLeftMouseUp;
        if ([event type]==NSKeyDown) cancelled=[[event characters] isEqual:@"\e"];
        else {
            point=[event locationInWindow];
            imagePoint=NSMakePoint(point.x+offset.x,point.y+offset.y);
            id next=[self target];
            if (next!=destination) {
                if ([destination respondsToSelector:@selector(draggingExited:)]) [destination draggingExited:self];
                destination=next;
                accepted=[next respondsToSelector:@selector(draggingEntered:)] ? [next draggingEntered:self] : NSDragOperationNone;
            } else if ([next respondsToSelector:@selector(draggingUpdated:)]) accepted=[next draggingUpdated:self];
            if (linking) [overlay setLinking:YES cursor:point];
            else [overlay setImage:image at:imagePoint];
            [window displayIfNeeded];
            [window flushWindow];
        }
        [pool release];
        if (up || cancelled) break;
    }
    [overlay setImage:nil at:NSZeroPoint];
    [overlay setLinking:NO cursor:NSZeroPoint];
    BOOL done=!cancelled && accepted!=NSDragOperationNone && [self drop];
    if (!done && [destination respondsToSelector:@selector(draggingExited:)]) [destination draggingExited:self];
    if (!done && linking) [(id<GormAppDelegate>)[NSApp delegate] stopConnecting];
    // The inspector was filled when the drag began, before there was a destination.
    if (done && linking) [[(id)[NSApp delegate] inspectorsManager] updateSelection];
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
+ (BOOL)drop:(NSPasteboard *)pasteboard on:(id)target imageRect:(NSRect)rect window:(NSWindow *)w {
    GormLocalDrag *drag=[self drag:pasteboard image:nil at:rect.origin source:nil window:w];
    drag->point=NSMakePoint(NSMidX(rect),NSMidY(rect));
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
- (void)dealloc { [image release]; [super dealloc]; }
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
    if (image) [image drawInRect:[self imageRect] fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:.85];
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
