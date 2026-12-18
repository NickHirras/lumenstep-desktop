// SPDX-License-Identifier: GPL-2.0-or-later
#import "LumenUtility.inc"
#import "LumenMenu.h"
#import "LumenBar.inc"
#import "LumenTransport.inc"
#import "LumenProgress.inc"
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

typedef enum { Idle, Scrub, TrimStart, TrimEnd, MoveCrop, DrawCrop, ResizeCrop } Gesture;
@class Timeline;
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
    LMBarButton *markIn, *markOut, *undo, *reset, *copy, *save;
    NSTextField *clockLabel, *summary;
    LMTransferStatus *status;
    LMProgress *progress;
    ClipRequest *request;
    LMActivity *activity;
    BOOL playing, pending, cancelling, received, failed, quitting, audio;
}
- (void)refresh;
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
- (NSString *)timeDescription;
- (void)open:(NSString *)file;
@end

// The handles sit outside the selected span, even for a one-frame range.
@interface Timeline : LMTransportSlider {
    CGFloat grab;
}
@end
@implementation Timeline
- (Clip *)editor { return (Clip *)[self target]; }
- (NSString *)accessibilityLabel { return @"Recording timeline"; }
- (NSString *)accessibilityValue { return [[self editor] timeDescription]; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder {
    [[self editor] cancelGesture];
    [self setNeedsDisplay:YES]; return YES;
}
- (CGFloat)span { return NSWidth([self bounds])-2*LMSizeTarget; }
- (CGFloat)xAt:(double)frame {
    return LMSizeTarget+[self span]*frame/([self maxValue]+1);
}
- (void)drawRect:(NSRect)dirty {
    Selection s = [[self editor] selection];
    if (!s.end) return;
    NSRect b = [self bounds];
    LMPalette p = LMPaletteCurrent();
    CGFloat y = NSMidY(b), left = [self xAt:s.start], right = [self xAt:s.end];
    NSRect track = NSMakeRect(LMSizeTarget,y-LMSpace3,[self span],2*LMSpace3);
    [LMRawColor(p.surfaceAltBg) set]; NSRectFill(track);
    [LMRawColor(p.accentSoft) set]; NSRectFill(NSMakeRect(left,NSMinY(track),right-left,NSHeight(track)));
    int ticks = MAX(1,floor([self span]/LMSpace3));
    [LMRawColor(p.borderStrong) set];
    for (int i=0; i<=ticks; i++) {
        CGFloat h = (i%5 ? LMSpace1 : LMSpace2);
        NSRectFill(NSMakeRect(round(LMSizeTarget+i*[self span]/ticks),y-h/2,LMStrokeRule,h));
    }
    [LMRawColor(p.accentFill) set];
    NSFrameRectWithWidth(NSMakeRect(left,NSMinY(track),right-left,NSHeight(track)),LMStrokeFocus);
    for (int i=0; i<2; i++) {
        CGFloat x = i ? right : left-LMSizeThumb;
        [LMRawColor(p.accentFill) set];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x,y-LMSizeThumb,LMSizeThumb,LMSizeTarget)
            xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
        [LMRawColor(p.onAccent) set];
        NSRectFill(NSMakeRect(x+LMSizeThumb/2-1,y-LMSpace2,LMStrokeFocus,LMSizeThumb));
    }
    CGFloat x = round([self xAt:[self doubleValue]]);
    [LMRawColor(p.ink) set];
    NSRectFill(NSMakeRect(x-1,y-LMSpace4,LMStrokeFocus,LMSizeTarget));
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x-LMSpace1,y+LMSpace3,LMSpace2,LMSpace2)] fill];
    if ([[self window] firstResponder]==self && [[self window] isKeyWindow]) {
        [LMRawColor(p.accentFocus) set];
        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b,1,1)
            xRadius:LMRadiusControl yRadius:LMRadiusControl];
        [ring setLineWidth:LMStrokeFocus]; [ring stroke];
    }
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
}
- (void)mouseDragged:(NSEvent *)event {
    CGFloat x = [self convertPoint:[event locationInWindow] fromView:nil].x;
    [[self editor] dragTime:lround((x-grab-LMSizeTarget)*([self maxValue]+1)/[self span])];
}
- (void)mouseUp:(NSEvent *)event { [self mouseDragged:event]; [[self editor] commit]; }
- (void)keyDown:(NSEvent *)event {
    NSString *key = [[event charactersIgnoringModifiers] lowercaseString];
    if ([key isEqual:@" "] || [key isEqual:@"i"] || [key isEqual:@"o"] || [key isEqual:@"\033"])
        [[self editor] keyDown:event];
    else [super keyDown:event];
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
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { [self cancelGesture]; [self setNeedsDisplay:YES]; return YES; }
- (Selection)selection { return edit; }
- (NSString *)timeDescription {
    return [NSString stringWithFormat:@"Frame %d at %.3g fps. Start %d, exclusive end %d, duration %@",
        position,fps,edit.start,edit.end,clockText(edit.end-edit.start,fps)];
}
- (NSString *)accessibilityLabel {
    return [NSString stringWithFormat:@"Crop from %.0f, %.0f. %.0f by %.0f pixels",
        NSMinX(edit.crop),NSMinY(edit.crop),NSWidth(edit.crop),NSHeight(edit.crop)];
}
- (NSRect)picture {
    CGFloat inset = LMSpace4, top = LMHeaderClass() ? LMSizeHeader : 0;
    NSSize area = NSMakeSize(NSWidth([self bounds])-2*inset,NSMinY([timeline frame])-top-2*inset);
    CGFloat scale = MIN(area.width/width,area.height/height);
    return NSMakeRect(inset+(area.width-width*scale)/2,top+inset+(area.height-height*scale)/2,
                      width*scale,height*scale);
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.windowBg) set]; NSRectFill([self bounds]);
    CGFloat top = LMHeaderClass() ? LMSizeHeader : 0;
    NSRect stage = NSMakeRect(0,top,NSWidth([self bounds]),NSMinY([timeline frame])-top);
    [LMRawColor(p.surfaceAltBg) set]; NSRectFill(stage);
    if ([[self window] firstResponder]==self && [[self window] isKeyWindow]) {
        [LMRawColor(p.accentFocus) set]; NSFrameRectWithWidth(stage,LMStrokeFocus);
    }
    if (!image) {
        NSString *message = failed ? [status stringValue] : @"Loading preview…";
        LMLabel(message,LMSpace4,NSMidY(stage)-LMTypeBodyHeight/2,NSWidth(stage)-2*LMSpace4,
            LMTypeBodySize,NO,p.mutedStrong);
        return;
    }
    NSRect box = [self picture];
    [image drawInRect:box fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1
        respectFlipped:YES hints:nil];
    CGFloat scale = NSWidth(box)/width;
    NSRect r = NSMakeRect(NSMinX(box)+NSMinX(edit.crop)*scale,NSMinY(box)+NSMinY(edit.crop)*scale,
                          NSWidth(edit.crop)*scale,NSHeight(edit.crop)*scale);
    NSBezierPath *shade = [NSBezierPath bezierPathWithRect:box];
    [shade appendBezierPathWithRect:r]; [shade setWindingRule:NSEvenOddWindingRule];
    [[[NSColor blackColor] colorWithAlphaComponent:LMOpacityScrimDark] set]; [shade fill];
    [[NSColor blackColor] set]; NSFrameRectWithWidth(NSInsetRect(r,-1,-1),LMStrokeFocus);
    [[NSColor whiteColor] set]; NSFrameRectWithWidth(r,LMStrokeRule);
    if (gesture==DrawCrop || gesture==ResizeCrop || gesture==MoveCrop) {
        [[[NSColor whiteColor] colorWithAlphaComponent:LMOpacityScrimDark] set];
        for (int i=1; i<3; i++) {
            NSRectFillUsingOperation(NSMakeRect(NSMinX(r)+i*NSWidth(r)/3,NSMinY(r),1,NSHeight(r)),NSCompositeSourceOver);
            NSRectFillUsingOperation(NSMakeRect(NSMinX(r),NSMinY(r)+i*NSHeight(r)/3,NSWidth(r),1),NSCompositeSourceOver);
        }
    }
    for (int i=0; i<=2; i++) for (int j=0; j<=2; j++) {
        if ((i==1 && j==1) || (i==1 && NSWidth(r)<LMSizeTarget) || (j==1 && NSHeight(r)<LMSizeTarget)) continue;
        CGFloat x = NSMinX(r)+i*NSWidth(r)/2, y = NSMinY(r)+j*NSHeight(r)/2;
        NSRect knob = NSMakeRect(x-LMSpace1,y-LMSpace1,LMSpace2,LMSpace2);
        [LMRawColor(p.accentFill) set]; NSRectFill(NSInsetRect(knob,-2,-2));
        [[NSColor whiteColor] set]; NSRectFill(knob);
    }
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
    if (!image || activity || ![[self window] makeFirstResponder:self]) return;
    NSRect box = [self picture];
    NSPoint at = [self convertPoint:[event locationInWindow] fromView:nil];
    if (!NSPointInRect(at,NSInsetRect(box,-LMSpace4,-LMSpace4))) return;
    anchor = [self sourcePoint:event];
    CGFloat tolerance = LMSpace4*width/NSWidth(box);
    NSRect r = edit.crop;
    horizontal = edge(anchor.x,NSMinX(r),NSMaxX(r),tolerance);
    vertical = edge(anchor.y,NSMinY(r),NSMaxY(r),tolerance);
    BOOL near = NSPointInRect(anchor,NSInsetRect(r,-tolerance,-tolerance));
    [self begin:near && (horizontal || vertical) ? ResizeCrop :
        NSPointInRect(anchor,r) && !NSEqualRects(r,original.crop) ? MoveCrop : DrawCrop];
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
    [to addObject:[NSValue value:&edit withObjCType:@encode(Selection)]];
    [[from lastObject] getValue:&edit]; [from removeLastObject];
    [status setMessage:saved && same(edit,exported) ? [@"Saved " stringByAppendingString:[saved lastPathComponent]] :
        @"Save a new MP4 beside the original" error:NO];
    [self seek:bound(position,edit.start,edit.end-1)];
}
- (void)reset:(id)sender {
    if (!frames || activity || gesture) return;
    [self begin:Scrub]; edit=original; [self commit]; [self seek:0];
}
- (void)mark:(id)sender {
    if (!frames || activity || gesture) return;
    BOOL first=sender==markIn || [sender tag]==1;
    if (first ? position>=edit.end : position<edit.start) return;
    [self begin:first?TrimStart:TrimEnd];
    [self dragTime:position+(first?0:1)];
    [self commit];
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
    request=[[ClipRequest alloc] initWithArguments:args receiver:self];
    if (!request) [self finished:nil];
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
        [request cancel];
        [status setMessage:@"Cancelling…" error:NO]; [self refresh];
    }
}
- (void)showForActivity { if (activity) [progress setActive:YES]; }
- (void)save:(id)sender {
    if (activity || !frames || gesture) return;
    [self stopPreview];
    activity=[LMActivity begin:@"Saving clip" owner:self show:@selector(show:) stop:@selector(cancel:)];
    [status setMessage:@"Saving MP4…" error:NO];
    [progress setCompleted:0 total:edit.end-edit.start label:@"Saving clip"];
    [self performSelector:@selector(showForActivity) withObject:nil afterDelay:LMTimeActivityDelay/1000.];
    [self launch:[NSArray arrayWithObjects:@"save",path,token,number(edit.start),number(edit.end),
        number(NSMinX(edit.crop)),number(NSMinY(edit.crop)),number(NSWidth(edit.crop)),number(NSHeight(edit.crop)),nil]];
    [self refresh];
}
- (void)copyClip:(id)sender {
    if (activity || !saved || !same(exported,edit) || gesture) return;
    [self stopPreview];
    activity=[LMActivity begin:@"Copying clip" owner:self show:@selector(show:) stop:@selector(cancel:)];
    [status setMessage:@"Copying clip…" error:NO];
    [self launch:[NSArray arrayWithObjects:@"copy",saved,savedToken,nil]];
    [self refresh];
}
- (void)request:(ClipRequest *)job event:(NSDictionary *)event {
    if (job!=request || pending) return;
    NSString *error=[event objectForKey:@"error"];
    if (error) {
        failed=YES;
        [status setMessage:error error:YES];
    } else if ([event objectForKey:@"frames"]) {
        width=[[event objectForKey:@"width"] intValue]&~1;
        height=[[event objectForKey:@"height"] intValue]&~1;
        frames=[[event objectForKey:@"frames"] intValue];
        fps=[[event objectForKey:@"fps"] doubleValue];
        audio=[[event objectForKey:@"audio"] boolValue];
        original=edit=(Selection){0,frames,NSMakeRect(0,0,width,height)};
        token=[[event objectForKey:@"token"] copy];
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
    } else if ([event objectForKey:@"completed"]) {
        if (cancelling) return;
        int total=edit.end-edit.start;
        int count=bound([[event objectForKey:@"completed"] intValue],0,total);
        [progress setCompleted:count total:total label:@"Saving clip"];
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
    if (request!=job) return;
    [request release]; request=nil;
    if (pending) { [self showFrame]; return; }
    if (!received && cancelling) [status setMessage:@"Cancelled" error:NO];
    else if (!received && !failed) {
        failed=YES;
        [status setMessage:@"Could not finish. Try again." error:YES];
    }
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showForActivity) object:nil];
    [progress setActive:NO];
    BOOL wasBusy=activity!=nil;
    [activity finish]; activity=nil;
    cancelling=playing=NO;
    [self refresh];
    if (quitting) [NSApp terminate:nil];
    else if (wasBusy && displayed!=position) [self showFrame];
}
- (BOOL)windowShouldClose:(id)sender {
    if (!activity) return YES;
    // This window is the operation's only visible Cancel and recovery surface.
    [[self window] makeFirstResponder:save];
    return NO;
}
- (void)windowDidResignKey:(NSNotification *)note { [self cancelGesture]; }
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    if (activity) { quitting=YES; [self cancel:nil]; return NSTerminateCancel; }
    [request cancel];
    return NSTerminateNow;
}

- (void)refresh {
    LMPalette p=LMPaletteCurrent();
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
    [markIn configure:@"Set start at this frame (I)" label:frames?
        [@"Start  " stringByAppendingString:clockText(edit.start,fps)]:@"Start" selected:NO palette:p];
    [markOut configure:@"Include this frame (O). End time is exclusive." label:frames?
        [@"End (excl.) " stringByAppendingString:clockText(edit.end,fps)]:@"End" selected:NO palette:p];
    [markIn setEnabled:enabled && position<edit.end]; [markOut setEnabled:enabled && position>=edit.start];
    [undo configure:@"Undo (Ctrl+Z)" label:@"Undo" selected:NO palette:p];
    [undo setEnabled:enabled && [undoStack count]];
    [reset configure:@"Reset crop and trim" label:@"Reset" selected:NO palette:p];
    [reset setEnabled:enabled && !same(edit,original)];
    [copy configure:@"Copy saved clip (Ctrl+C)" label:@"Copy" selected:NO palette:p];
    [copy setEnabled:enabled && saved && same(edit,exported)];
    [save configure:activity?@"Cancel operation":@"Save a new MP4 beside the original (Ctrl+S)"
              label:activity?@"Cancel":@"Save Copy" selected:NO palette:p];
    [save setEnabled:activity?!cancelling:enabled];
    [save setAction:activity?@selector(cancel:):@selector(save:)];
    [self setNeedsDisplay:YES];
}
- (void)layoutClip {
    CGFloat w=NSWidth([self bounds]), h=NSHeight([self bounds]), pad=LMSpace3;
    BOOL narrow=w<LMSizeFileSheet, small=w<LMLayoutDetailMin;
    CGFloat bottom=h-pad-LMSizeControl;
    CGFloat time=bottom-LMSizeHeader-(narrow?2*LMSizeRow:0)-(small?LMTypeBodyHeight:0);
    CGFloat marks=narrow ? time+LMSizeHeader+(small?LMTypeBodyHeight:0) : time+LMSpace1;
    [timeline setFrame:NSMakeRect(pad,time-LMSizeHeader,w-2*pad,LMSizeHeader)];
    [play setFrame:NSMakeRect(pad,time,LMSizeTouchTarget,LMSizeTouchTarget)];
    [clockLabel setFrame:NSMakeRect(pad+LMSizeTouchTarget+LMSpace1,time+LMSpace3,96,LMTypeBodyHeight)];
    CGFloat x=narrow?pad:LMSizeHeader*3+pad;
    CGFloat m=narrow?(w-2*pad)/2:168;
    [markOut setFont:LMFont(small?LMTypeCaptionSize:LMTypeLabelSize,NO)];
    [markIn setFrame:NSMakeRect(x,marks,m,LMSizeControl)];
    [markOut setFrame:NSMakeRect(x+m,marks,m,LMSizeControl)];
    [summary setFrame:NSMakeRect(w-pad-200,time+LMSpace3,200,LMTypeBodyHeight)];
    if (small) {
        [summary setFrame:NSMakeRect(pad,time+LMSizeTouchTarget,w-2*pad,LMTypeBodyHeight)];
        [summary setAlignment:NSCenterTextAlignment];
    } else [summary setAlignment:NSRightTextAlignment];
    CGFloat unit=MIN(LMSpace10,(w-2*pad)/5);
    [undo setFrame:NSMakeRect(pad,bottom,unit,LMSizeControl)];
    [reset setFrame:NSMakeRect(pad+unit,bottom,unit,LMSizeControl)];
    [copy setFrame:NSMakeRect(w-pad-unit-100,bottom,unit,LMSizeControl)];
    [save setFrame:NSMakeRect(w-pad-100,bottom,100,LMSizeControl)];
    CGFloat sx=narrow?pad:pad+2*unit+LMSpace2;
    CGFloat sw=narrow?w-2*pad:w-sx-pad-unit-100-LMSpace2;
    CGFloat sy=narrow?bottom-LMSizeControl:bottom+LMSpace2;
    [status setFrame:NSMakeRect(sx,sy,sw,LMTypeBodyHeight)];
    [progress setFrame:NSMakeRect(sx,sy+LMTypeLabelHeight,sw,LMSizeProgressHeight)];
    [self setNeedsDisplay:YES];
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [super resizeSubviewsWithOldSize:old];
    [self layoutClip];
}
- (void)appearanceChanged:(NSNotification *)note { [self refresh]; [status setNeedsDisplay:YES]; }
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
    if (!frames || activity || gesture) return NO;
    if (sel_isEqual(action,@selector(history:))) return [([item tag]?redoStack:undoStack) count]>0;
    if (sel_isEqual(action,@selector(mark:))) return [([item tag]==1?markIn:markOut) isEnabled];
    if (sel_isEqual(action,@selector(copyClip:))) return [copy isEnabled];
    if (sel_isEqual(action,@selector(reset:))) return [reset isEnabled];
    return YES;
}
- (void)open:(NSString *)file {
    path=[file copy]; fps=1; displayed=-1;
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
    COMMAND(menu,@"Save Copy",save,@"s",0)
    COMMAND(menu,@"Cancel",cancel,@"",0)
    #undef COMMAND
    timeline=[self control:[Timeline class] action:@selector(step:)];
    [timeline setToolTip:@"Drag the ends to trim. Left and Right step one frame. End is exclusive."];
    play=[self control:[LMTransportButton class] action:@selector(toggle:)];
    clockLabel=[self label]; summary=[self label];
    markIn=[self control:[LMBarButton class] action:@selector(mark:)];
    markOut=[self control:[LMBarButton class] action:@selector(mark:)];
    undo=[self control:[LMBarButton class] action:@selector(history:)];
    reset=[self control:[LMBarButton class] action:@selector(reset:)];
    copy=[self control:[LMBarButton class] action:@selector(copyClip:)];
    save=[self control:[LMBarButton class] action:@selector(save:)];
    [save setPrimary:YES];
    status=[self control:[LMTransferStatus class] action:NULL];
    progress=[self control:[LMProgress class] action:NULL]; [progress setActive:NO];
    [status setMessage:@"Opening recording…" error:NO];
    [self setToolTip:@"Arrows move the crop. Shift adjusts bottom or right. Alt adjusts top or left."];
    LMUtilityWindow *window=[[ClipWindow alloc] initWithContentRect:[self bounds]
        styleMask:NSTitledWindowMask|NSClosableWindowMask|NSMiniaturizableWindowMask|NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setDelegate:self]; [window setReleasedWhenClosed:NO];
    NSString *title=[@"Edit Recording · " stringByAppendingString:[path lastPathComponent]];
    [window setTitle:title]; [window setContentView:self];
    [self setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    [LMHeaderClass() attachTo:self title:title];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin,LMLayoutDetailMin)];
    NSView *order[]={self,timeline,play,markIn,markOut,undo,reset,copy,save,self};
    for (NSUInteger i=1; i<sizeof(order)/sizeof(*order); i++) [order[i-1] setNextKeyView:order[i]];
    [window restoreUtilityGeometry:nil];
    [self layoutClip]; [self refresh];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appearanceChanged:)
        name:LMAppearanceDidChangeNotification object:nil];
    [window center]; [window makeKeyAndOrderFront:nil];
    [[LMLifetime shared] handleTerminationOnMainThread];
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
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    [NSApplication sharedApplication];
    Clip *clip=[[Clip alloc] initWithFrame:NSMakeRect(0,0,896,704)];
    [NSApp setDelegate:clip]; [NSApp run];
    [clip release]; [pool drain];
    return 0;
}
