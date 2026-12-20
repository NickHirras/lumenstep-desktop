// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenTransition.inc"

// A small split view beside the duration shows the geometry at the playhead.
@interface MotionPane : NSView @end
@implementation MotionPane
- (void)drawRect:(NSRect)dirty {
    NSRect b=[self bounds];
    BOOL source=[[self superview] isKindOfClass:[LMRevealView class]];
    fill(b,LMRadiusSelection,source?accentFill:selected);
    for (int i=0;i<2;i++)
        fill(R(LMSpace2,LMSpace2+i*LMSpace2,(NSWidth(b)-2*LMSpace2)*(i?.62:1),LMSpace1),
             LMStrokeFocus,source?onAccent:accent);
}
@end

// Plot the actual kit response. The time scale is local to this instrument,
// leaving the buttons, switches and the rest of the app at desktop speed.
@interface MotionPlot : Card {
    NSSegmentedControl *curve;
    NSSwitch *slow;
    NSButton *play;
    NSTextField *duration;
    NSSlider *scrubber;
    double start, seconds, position;
    NSTimer *timer;
    NSView *sample, *marker;
    LMTransition *split;
}
- (void)build;
@end
@implementation MotionPlot
- (LMSpringSpec)springSpec {
    switch ([curve selectedSegment]) {
        case 1: return LMSpringEffectsFast;
        case 2: return LMSpringSpatialDefault;
        case 3: return LMSpringEffectsDefault;
        case 4: return LMSpringSpatialSlow;
        default: return LMSpringSpatialFast;
    }
}
- (double)windowMs {
    switch ([curve selectedSegment]) {
        case 1: return 180;
        case 2: return 300;
        case 3: return 260;
        case 4: return 420;
        case 5: return LMScrollFlingDuration(2000.0) * 1000.0;
        default: return 260;
    }
}
- (double)response:(double)fraction {
    if ([curve selectedSegment] == 5) {
        double posFrac = 0.0;
        LMScrollSplineSample(fraction, &posFrac, NULL);
        return posFrac;
    }
    LMSpring spring={0};
    LMSpringTargetSpec(&spring,1.0,0,[self springSpec],NO);
    LMSpringAdvance(&spring,fraction*[self windowMs]/1000.0);
    return spring.value;
}
- (void)dealloc {
    [split release];
    [super dealloc];
}
- (void)presentSample {
    [sample setHidden:[curve selectedSegment]!=4];
    if (![sample isHidden]) [split seek:position];
    [marker setHidden:[sample isHidden] || NSWidth([self bounds])<432];
    [self setNeedsDisplay:YES];
}
- (void)stop {
    [timer invalidate];
    timer=nil;
}
- (void)viewWillMoveToWindow:(NSWindow *)owner {
    if (!owner) [self stop];
    [super viewWillMoveToWindow:owner];
}
- (void)advance:(NSTimer *)clock {
    position=seconds?MIN(1,(LMMotionNow()-start)/seconds):1;
    if (position==1) [self stop];
    [scrubber setDoubleValue:position];
    [self presentSample];
}
- (void)replay:(id)sender {
    [self stop];
    LMSpringSpec spec=[self springSpec];
    double ms=[self windowMs];
    if ([curve selectedSegment] == 5)
        [duration setStringValue:[NSString stringWithFormat:@"v₀ 2000 · %.0f u · %.2f s",
            LMScrollFlingDistance(2000.0), ms / 1000.0]];
    else
        [duration setStringValue:[NSString stringWithFormat:@"ω %.0f · ζ %.2f",spec.omega,spec.damping]];
    start=LMMotionNow();
    seconds=LMReducedMotion()?0:ms*([slow state]?5:1)/1000;
    if (seconds) timer=[NSTimer scheduledTimerWithTimeInterval:1./60 target:self
        selector:@selector(advance:) userInfo:nil repeats:YES];
    [self advance:nil];
    if (getenv("LUMEN_TEST")) NSLog(@"Motion %.0f ms ×%d %@",ms,seconds?([slow state]?5:1):0,[curve labelForSegment:[curve selectedSegment]]);
}
- (void)scrub:(id)sender {
    [self stop];
    position=[scrubber doubleValue];
    [self presentSample];
}
- (void)build {
    curve=add(self,[NSSegmentedControl class],NSZeroRect);
    [curve setSegmentCount:6];
    NSArray *names=items(@"Switch|Release|Pane|Sheet|Mode|Flick");
    for (int i=0;i<6;i++) [curve setLabel:[names objectAtIndex:i] forSegment:i];
    [curve setSelectedSegment:0];
    [curve setTarget:self]; [curve setAction:@selector(replay:)];
    slow=toggle(self,0,0,NO);
    [slow setToolTip:@"Play at one fifth speed"];
    [slow setTarget:self]; [slow setAction:@selector(replay:)];
    label(self,@"Slow motion",0,0,120,LMTypeLabelSize,NO,ink);
    duration=label(self,[NSString stringWithFormat:@"ω %.0f · ζ %.2f",LMSpringSpatialFast.omega,LMSpringSpatialFast.damping],0,0,320,LMTypeTitleSize,YES,ink);
    play=button(self,@"Replay",NSZeroRect,self,@selector(replay:));
    [play setKeyEquivalent:@"\r"];
    scrubber=add(self,[NSSlider class],NSZeroRect);
    [scrubber setMaxValue:1]; [scrubber setDoubleValue:1]; [scrubber setContinuous:YES];
    [scrubber setTarget:self]; [scrubber setAction:@selector(scrub:)];
    [scrubber setToolTip:@"Scrub through the response"];
    sample=add(self,[NSView class],NSZeroRect);
    LMRevealView *panel=add(sample,[LMRevealView class],NSZeroRect);
    add(panel,[MotionPane class],R(0,0,44,28));
    NSView *work=add(sample,[MotionPane class],NSZeroRect);
    marker=add(self,[NSView class],NSZeroRect);
    LMSelectionMark *mark=add(marker,[LMSelectionMark class],NSZeroRect);
    split=[LMTransition new];
    [split move:mark from:R(0,0,60,28) to:R(60,0,60,28)];
    [split reveal:panel frame:R(0,0,44,28) edge:NSMinXEdge];
    [split move:work from:R(0,0,120,28) to:R(48,0,72,28)];
    position=1;
    [self presentSample];
}
- (void)fitSample:(NSRect)rect {
    [self setFrame:rect];
    CGFloat w=NSWidth(rect), h=NSHeight(rect), space=w-32;
    CGFloat controls=MIN(space,618);
    [curve setFrame:R(16,8,controls,36)];
    for (int i=0;i<6;i++) [curve setWidth:floor((controls-18)/6) forSegment:i];
    [duration setFrame:R(16,62,320,36)];
    [sample setFrame:R(w-136,66,120,28)];
    [marker setFrame:R(w-280,66,120,28)];
    [self presentSample];
    [scrubber setFrame:R(16,h-108,space,32)];
    [play setFrame:R(16,h-56,100,36)];
    [slow setFrame:R(w-62,h-54,46,32)];
    for (NSView *v in [self subviews]) if ([v isKindOfClass:[Label class]] && v!=duration)
        [v setFrame:R(w-166,h-49,104,26)];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=colors();
    CGFloat w=NSWidth([self bounds])-64, h=NSHeight([self bounds])-280, base=NSHeight([self bounds])-146;
    // A family of traces makes acceleration and settling visible at rest.
    // The upper trace is displacement, the lower traces use smaller distances.
    double samples[129];
    for (int j=0;j<=128;j++) samples[j]=[self response:j/128.];
    for (int i=0;i<=18;i++) {
        double level=i/18.;
        NSBezierPath *path=[NSBezierPath bezierPath];
        for (int j=0;j<=128;j++) {
            double t=j/128.;
            NSPoint point=P(32+w*t,base-h*level*samples[j]);
            if (j) [path lineToPoint:point]; else [path moveToPoint:point];
        }
        [LMRawColor(LMMixHex(p.windowBg,p.accentText,.14+.86*level*level)) setStroke];
        [path setLineWidth:i==18?4:LMStrokeIcon];
        [path setLineCapStyle:NSRoundLineCapStyle];
        [path stroke];
    }
    CGFloat x=32+w*position, y=base-h*[self response:position];
    fill(R(x-1,y+3,2,MAX(0,base-y)),1,accent);
    fill(R(x-15,y-15,30,30),15,canvas);
    fill(R(x-11,y-11,22,22),11,accentFill);
    fill(R(x-4,y-4,8,8),4,onAccent);
}
@end
