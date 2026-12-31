// SPDX-License-Identifier: GPL-2.0-or-later
// Paper on the Stylus tab to try the pen on as it is set. See "Try the pen where it is set" in
// docs/hig/pen.md. The ink goes by itself after LMTimeInkTrial, along each stroke at the pace it was
// written, so the paper is always ready for the next try and there is nothing to clear. Nothing
// written here is kept, read or sent anywhere.
#import "../kit/LumenInk.h"

enum { PenTrialInk, PenTrialErase, PenTrialSelect };
enum { PenTrialEraser = 2*LMSizeInkCursorRing };

@interface PenTrialStroke : NSObject {
@public
    LMInkSample *samples;
    NSTimeInterval *times;          // when each sample was written, on the clock of LMMotionNow
    NSUInteger count, room, first;  // the samples before `first` have gone
    BOOL open;                      // the tip is still down
    NSBezierPath *whole;            // the outline, while none of it is going
}
- (void)add:(NSPoint)point pressure:(CGFloat)pressure at:(NSTimeInterval)time;
@end

@implementation PenTrialStroke
- (void)dealloc {
    free(samples); free(times);
    [whole release];
    [super dealloc];
}
- (void)add:(NSPoint)point pressure:(CGFloat)pressure at:(NSTimeInterval)time {
    if (count==room) {
        NSUInteger more=room ? room*2 : 64;
        LMInkSample *s=realloc(samples,more*sizeof(*s));
        if (!s) return;
        samples=s;
        NSTimeInterval *t=realloc(times,more*sizeof(*t));
        if (!t) return;
        times=t; room=more;
    }
    samples[count]=(LMInkSample){point,pressure};
    times[count++]=time;
    [whole release]; whole=nil;
}
@end

static BOOL penTrialCrosses(NSPoint a, NSPoint b, NSPoint c, NSPoint d) {
    CGFloat ab1=(b.x-a.x)*(c.y-a.y)-(b.y-a.y)*(c.x-a.x), ab2=(b.x-a.x)*(d.y-a.y)-(b.y-a.y)*(d.x-a.x);
    CGFloat cd1=(d.x-c.x)*(a.y-c.y)-(d.y-c.y)*(a.x-c.x), cd2=(d.x-c.x)*(b.y-c.y)-(d.y-c.y)*(b.x-c.x);
    return ab1*ab2<0 && cd1*cd2<0;
}

@interface PenTrialView : NSView {
    NSMutableArray *strokes;
    PenTrialStroke *live;           // in strokes
    NSBezierPath *lasso;
    NSTimer *wake;
    NSTimeInterval frameRequested;
    NSString *buttonWords[2];
    BOOL held[2], selects, erases;
    int mode;                       // the tool is the one held at tip-down, whatever is let go later
    BOOL near, contact, eraserEnd, byMouse;
    NSPoint tip, tilt, last;
    CGFloat textScale;
    BOOL rtl;
}
- (void)configureLower:(NSString *)lower upper:(NSString *)upper scale:(CGFloat)s rtl:(BOOL)rightToLeft;
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s;
@end

@implementation PenTrialView
- (id)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) {
        strokes=[NSMutableArray new];
        textScale=1;
    }
    return self;
}
- (void)dealloc {
    [wake invalidate];
    [strokes release]; [lasso release];
    [buttonWords[0] release]; [buttonWords[1] release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)viewWillMoveToWindow:(NSWindow *)window {
    // The page is laid out again whenever a setting changes, and the ink stays through that.
    // A timer would keep a view that has left for good.
    [wake invalidate]; wake=nil;
    [super viewWillMoveToWindow:window];
}
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [self setNeedsDisplay:YES];
}
- (void)configureLower:(NSString *)lower upper:(NSString *)upper scale:(CGFloat)s rtl:(BOOL)rightToLeft {
    NSString *names[2]={lower,upper};
    for (int i=0;i<2;i++) {
        // “Secondary click (Select in Notes)” is “Secondary click” here.
        NSString *name=names[i] ?: @"";
        NSRange aside=[name rangeOfString:@" ("];
        if (aside.length) name=[name substringToIndex:aside.location];
        [buttonWords[i] autorelease]; buttonWords[i]=[name copy];
    }
    textScale=MAX(1.0,s); rtl=rightToLeft;
    [self setNeedsDisplay:YES];
}

// Layout: the paper, a rule, and under it what each side button is set to.
- (NSFont *)captionFont:(BOOL)bold { return LMFont(LMTypeCaptionSize*textScale,bold); }
- (CGFloat)lineHeight { return ceil(LMTypeCaptionHeight*textScale)+LMSpace2; }
// Measured as it is drawn: large text is wider than its font alone says.
- (CGFloat)width:(NSString *)words bold:(BOOL)bold {
    return ceil([words sizeWithAttributes:[NSDictionary dictionaryWithObject:[self captionFont:bold]
                                                                     forKey:NSFontAttributeName]].width);
}
- (CGFloat)buttonWidth:(int)i {
    NSString *label=i ? @"Upper button" : @"Lower button";
    return LMSpace2+LMSizeInkCursorRing+LMSpace2+[self width:label bold:NO]
        +LMSpace2+[self width:buttonWords[i] ?: @"" bold:YES]+LMSpace1+LMSpace3;
}
- (BOOL)buttonsShareLine:(CGFloat)width {
    return [self buttonWidth:0]+LMSpace2+[self buttonWidth:1]<=width-2*LMSpace2;
}
- (CGFloat)footerHeight:(CGFloat)width {
    return LMSpace2+([self buttonsShareLine:width] ? 1 : 2)*[self lineHeight]
        +([self buttonsShareLine:width] ? 0 : LMSpace1)+LMSpace2;
}
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s {
    textScale=MAX(1.0,s);
    return LMSizeInkTrial+LMStrokeRule+[self footerHeight:width];
}
- (NSRect)paper {
    NSRect b=[self bounds];
    return NSMakeRect(0,0,NSWidth(b),MAX(0,NSHeight(b)-LMStrokeRule-[self footerHeight:NSWidth(b)]));
}
- (NSRect)buttonRect:(int)i {
    NSRect b=[self bounds];
    CGFloat w=NSWidth(b), top=NSMaxY([self paper])+LMStrokeRule+LMSpace2, line=[self lineHeight];
    BOOL share=[self buttonsShareLine:w];
    CGFloat x=LMSpace2+(share && i ? [self buttonWidth:0]+LMSpace2 : 0);
    CGFloat y=top+(share || !i ? 0 : line+LMSpace1);
    return LMLogicalRect(b,NSMakeRect(x,y,MIN([self buttonWidth:i],w-2*LMSpace2),line),rtl);
}

// What a press would do now, before the tip is down: the back of the pen and a button set to erase
// rub out, a button set to select selects.
- (int)pendingMode {
    return eraserEnd || erases ? PenTrialErase : selects ? PenTrialSelect : PenTrialInk;
}

// Lets go of the ink whose time has passed. Returns when to look again: 0 while a stroke is
// narrowing, a time on the clock of LMMotionNow, or -1 when nothing is left to go.
- (NSTimeInterval)prune:(NSTimeInterval)now {
    NSTimeInterval life=LMTimeInkTrial/1000., fade=LMTimeInkTrialFade/1000., next=-1;
    BOOL reduced=LMReducedMotion();
    for (NSInteger i=(NSInteger)[strokes count]-1;i>=0;i--) {
        PenTrialStroke *s=[strokes objectAtIndex:i];
        NSTimeInterval due;
        if (reduced) {
            // Nothing travels: a stroke stays whole and then is gone, counted from the lift.
            if (s->open || !s->count) continue;
            due=s->times[s->count-1]+life;
            if (due<=now) { [strokes removeObjectAtIndex:i]; continue; }
        } else {
            while (s->first<s->count && s->times[s->first]+life<=now) s->first++;
            if (s->first==s->count) {
                if (!s->open) [strokes removeObjectAtIndex:i];
                continue;
            }
            due=s->times[s->first]+life-fade;
            if (due<=now) due=0;
        }
        if (next<0 || due<next) next=due;
    }
    return next;
}
- (void)wakeAt:(NSTimeInterval)time now:(NSTimeInterval)now {
    [wake invalidate];
    wake=[NSTimer scheduledTimerWithTimeInterval:MAX(0.01,time-now) target:self
        selector:@selector(woke:) userInfo:nil repeats:NO];
}
- (void)woke:(NSTimer *)timer {
    wake=nil;
    [self setNeedsDisplay:YES];
}
- (void)drawStroke:(PenTrialStroke *)s now:(NSTimeInterval)now {
    NSTimeInterval life=LMTimeInkTrial/1000., fade=LMTimeInkTrialFade/1000.;
    BOOL reduced=LMReducedMotion();
    NSUInteger from=reduced ? 0 : s->first, n=s->count-from;
    if (!n) return;
    BOOL going=!reduced && s->times[from]+life-now<fade;
    NSBezierPath *path=going || reduced ? nil : s->whole;
    if (!path) {
        CGFloat *weights=going ? malloc(n*sizeof(*weights)) : NULL;
        if (weights) for (NSUInteger i=0;i<n;i++) weights[i]=(s->times[from+i]+life-now)/fade;
        path=LMInkWeightedOutline(s->samples+from,n,LMSizeInkTrialNib,NULL,nil,NO,LMInkBalanced,weights);
        free(weights);
        if (!going && !reduced && !s->open) { [s->whole release]; s->whole=[path retain]; }
    }
    [path fill];
}
- (void)drawButton:(int)i palette:(LMPalette)p {
    NSRect r=[self buttonRect:i];
    BOOL on=held[i];
    if (on) {
        [LMRawColor(p.accentSoft) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:r xRadius:NSHeight(r)/2 yRadius:NSHeight(r)/2] fill];
    }
    // A lamp that fills, so a press is never told by color alone.
    CGFloat d=LMSizeInkCursorRing;
    NSRect lamp=LMLogicalRect(r,NSMakeRect(NSMinX(r)+LMSpace2,floor(NSMidY(r)-d/2),d,d),rtl);
    NSBezierPath *ring=[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(lamp,LMStrokeRule/2.,LMStrokeRule/2.)];
    if (on) { [LMRawColor(p.accentText) set]; [ring fill]; }
    else [LMRawColor(p.muted) setStroke];
    [ring setLineWidth:LMStrokeRule];
    [ring stroke];

    NSString *label=i ? @"Upper button" : @"Lower button";
    NSFont *plain=[self captionFont:NO], *bold=[self captionFont:YES];
    NSDictionary *labelAttrs=[NSDictionary dictionaryWithObjectsAndKeys:plain,NSFontAttributeName,
        LMRawColor(p.muted),NSForegroundColorAttributeName,nil];
    NSDictionary *valueAttrs=[NSDictionary dictionaryWithObjectsAndKeys:bold,NSFontAttributeName,
        LMRawColor(on ? p.accentText : p.ink),NSForegroundColorAttributeName,nil];
    CGFloat labelW=[self width:label bold:NO], x=NSMinX(r)+LMSpace2+d+LMSpace2;
    // Slack, so words that were measured to fit are never cut.
    CGFloat room=MAX(0,NSMaxX(r)-LMSpace3-(x+labelW+LMSpace2));
    NSString *value=LMFit(buttonWords[i] ?: @"",room,valueAttrs);
    CGFloat valueW=ceil([value sizeWithAttributes:valueAttrs].width);
    CGFloat y=NSMinY(r)+floor((NSHeight(r)-ceil(LMTypeCaptionHeight*textScale))/2);
    [label drawAtPoint:LMLogicalRect(r,NSMakeRect(x,y,labelW,1),rtl).origin withAttributes:labelAttrs];
    [value drawAtPoint:LMLogicalRect(r,NSMakeRect(x+labelW+LMSpace2,y,valueW,1),rtl).origin withAttributes:valueAttrs];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    NSRect b=[self bounds], paper=[self paper];
    NSTimeInterval now=LMMotionNow(), next=[self prune:now];
    NSBezierPath *plate=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b,LMStrokeRule/2.,LMStrokeRule/2.)
        xRadius:LMRadiusPlate yRadius:LMRadiusPlate];
    [LMRawColor(p.controlBg) setFill];
    [plate fill];

    [NSGraphicsContext saveGraphicsState];
    [plate addClip];
    [NSBezierPath clipRect:paper];
    if (![strokes count] && !contact) {
        NSFont *font=LMFont(LMTypeLabelSize*textScale,NO), *small=[self captionFont:NO];
        NSString *invite=@"Write or draw here";
        NSString *note=[NSString stringWithFormat:@"Ink fades after %d seconds",LMTimeInkTrial/1000];
        CGFloat line=ceil(LMTypeLabelHeight*textScale), low=ceil(LMTypeCaptionHeight*textScale);
        NSRect words=NSInsetRect(paper,LMSpace3,0);
        words.origin.y=floor(NSMidY(paper)-(line+low)/2); words.size.height=line;
        aboutDrawWrapped(LMFit(invite,NSWidth(words),[NSDictionary dictionaryWithObject:font forKey:NSFontAttributeName]),
            words,font,LMRawColor(p.muted),NSCenterTextAlignment);
        words.origin.y+=line; words.size.height=low;
        aboutDrawWrapped(LMFit(note,NSWidth(words),[NSDictionary dictionaryWithObject:small forKey:NSFontAttributeName]),
            words,small,LMRawColor(p.muted),NSCenterTextAlignment);
    }
    [LMRawColor(p.ink) setFill];
    for (PenTrialStroke *s in strokes) [self drawStroke:s now:now];
    if (lasso) {
        CGFloat dash[2]={LMSpace1,LMSpace1};
        [lasso setLineDash:dash count:2 phase:0];
        [lasso setLineWidth:LMStrokeFocus];
        [lasso setLineCapStyle:NSRoundLineCapStyle];
        [lasso setLineJoinStyle:NSRoundLineJoinStyle];
        [LMRawColor(p.accentText) setStroke];
        [lasso stroke];
    }
    [NSGraphicsContext restoreGraphicsState];

    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(0,NSMaxY(paper),NSWidth(b),LMStrokeRule));
    for (int i=0;i<2;i++) [self drawButton:i palette:p];
    [LMRawColor(p.border) setStroke];
    [plate setLineWidth:LMStrokeRule];
    [plate stroke];

    // The tip, where the mark will start. Ink takes its place at contact, the eraser's reach stays.
    if (near && (!contact || mode==PenTrialErase)) {
        int tool=contact ? mode : [self pendingMode];
        [NSGraphicsContext saveGraphicsState];
        [NSBezierPath clipRect:b];
        if (!NSPointInRect(tip,paper) || tool==PenTrialSelect)
            LMDrawInkCursor(LMInkCursorArrow,tip,0,NSZeroPoint,LMRawColor(p.ink));
        else if (tool==PenTrialErase)
            LMDrawInkCursor(LMInkCursorEraser,tip,PenTrialEraser,tilt,LMRawColor(p.ink));
        else LMDrawInkCursor(LMInkCursorPen,tip,LMSizeInkTrialNib,tilt,LMRawColor(p.ink));
        [NSGraphicsContext restoreGraphicsState];
    }

    if (next==0) LMRequestFrame(self,&frameRequested);
    else if (next>0 && [self window]) [self wakeAt:next now:now];
}

// The tip, whether it is a pen's or a mouse's.
- (void)eraseFrom:(NSPoint)a to:(NSPoint)b {
    CGFloat reach=(PenTrialEraser+LMSizeInkTrialNib)/2.;
    for (NSInteger k=(NSInteger)[strokes count]-1;k>=0;k--) {
        PenTrialStroke *s=[strokes objectAtIndex:k];
        BOOL hit=NO;
        for (NSUInteger i=s->first;i<s->count && !hit;i++) {
            NSPoint here=s->samples[i].point, after=s->samples[MIN(i+1,s->count-1)].point;
            hit=LMInkDistanceToSegment(here,a,b)<=reach || LMInkDistanceToSegment(a,here,after)<=reach
                || LMInkDistanceToSegment(b,here,after)<=reach || penTrialCrosses(a,b,here,after);
        }
        if (hit) [strokes removeObjectAtIndex:k];
    }
}
- (void)tipDown:(NSPoint)point pressure:(CGFloat)pressure {
    if (contact || !NSPointInRect(point,[self paper])) return;
    contact=YES; mode=[self pendingMode]; last=point;
    if (mode==PenTrialErase) [self eraseFrom:point to:point];
    else if (mode==PenTrialSelect) {
        lasso=[NSBezierPath new];
        [lasso moveToPoint:point];
    } else {
        live=[[PenTrialStroke new] autorelease];
        live->open=YES;
        [live add:point pressure:pressure at:LMMotionNow()];
        [strokes addObject:live];
    }
}
- (void)tipMoved:(NSPoint)point pressure:(CGFloat)pressure {
    if (!contact) return;
    if (mode==PenTrialErase) [self eraseFrom:last to:point];
    else if (mode==PenTrialSelect) [lasso lineToPoint:point];
    else [live add:point pressure:pressure at:LMMotionNow()];
    last=point;
}
// A stroke that was canceled leaves nothing, as on any paper.
- (void)tipUp:(BOOL)canceled {
    if (!contact) return;
    contact=NO;
    if (live) {
        live->open=NO;
        if (canceled) [strokes removeObjectIdenticalTo:live];
        live=nil;
    }
    [lasso release]; lasso=nil;
}

- (BOOL)lumenAcceptsPen { return YES; }
- (BOOL)lumenDrawsPenCursor { return YES; }
- (void)lumenPen:(NSString *)phase point:(NSPoint)windowPoint pressure:(CGFloat)pressure
            tilt:(NSPoint)angle eraser:(BOOL)eraser time:(NSTimeInterval)time {
    NSPoint point=[self convertPoint:windowPoint fromView:nil];
    BOOL canceled=[phase isEqual:@"cancel"];
    if (canceled || [phase isEqual:@"leave"]) {
        [self tipUp:canceled];
        near=NO; held[0]=held[1]=selects=erases=NO;
    } else {
        near=YES; tip=point; tilt=angle; eraserEnd=eraser;
        if ([phase isEqual:@"down"]) [self tipDown:point pressure:pressure];
        else if ([phase isEqual:@"move"]) [self tipMoved:point pressure:pressure];
        else if ([phase isEqual:@"up"]) [self tipUp:NO];
    }
    [self setNeedsDisplay:YES];
}
// Which side button is down, as far as the compositor lets anyone know: it sends the click a button
// is set to, so two buttons set alike light together, and one that is set to nothing lights nothing.
- (void)lumenPenSideButton:(NSInteger)button pressed:(BOOL)pressed {
    if (button<1 || button>2) return;
    held[button-1]=pressed;
    [self setNeedsDisplay:YES];
}
// The tool a held button stands for on paper, as in Notes: 1 selects and 2 erases.
- (void)lumenPenButton:(NSInteger)button pressed:(BOOL)pressed point:(NSPoint)point {
    if (button==1) selects=pressed;
    if (button==2) erases=pressed;
    [self setNeedsDisplay:YES];
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint point=[self convertPoint:[event locationInWindow] fromView:nil];
    if (contact || !NSPointInRect(point,[self paper])) return;
    byMouse=YES;
    [self tipDown:point pressure:1];
    [self setNeedsDisplay:YES];
}
- (void)mouseDragged:(NSEvent *)event {
    if (!byMouse) return;
    [self tipMoved:[self convertPoint:[event locationInWindow] fromView:nil] pressure:1];
    [self setNeedsDisplay:YES];
}
- (void)mouseUp:(NSEvent *)event {
    if (!byMouse) return;
    byMouse=NO;
    [self tipUp:NO];
    [self setNeedsDisplay:YES];
}

- (NSString *)accessibilityRole { return NSAccessibilityGroupRole; }
- (NSString *)accessibilityLabel { return @"Pen test area"; }
- (NSString *)accessibilityValue {
    NSMutableString *says=[NSMutableString string];
    for (int i=0;i<2;i++)
        [says appendFormat:@"%@: %@%@. ",i ? @"Upper button" : @"Lower button",buttonWords[i] ?: @"",
            held[i] ? @", pressed" : @""];
    [says appendFormat:@"Ink fades after %d seconds.",LMTimeInkTrial/1000];
    return says;
}
@end
