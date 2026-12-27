// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenTransport.h"
#import "LumenValue.inc"

static NSString *LMPlaybackClock(double seconds) {
    NSInteger n = MAX(0,seconds);
    if (n >= 3600) return [NSString stringWithFormat:@"%ld:%02ld:%02ld",n/3600,n/60%60,n%60];
    return [NSString stringWithFormat:@"%ld:%02ld",n/60,n%60];
}

static inline NSSize LMMeasurePlaybackClock(double seconds, NSFont *font) {
    NSFont *resolved = font ?: LMFont(LMTypeCaptionSize, NO);
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:resolved forKey:NSFontAttributeName];
    return LMMeasureTabularString(LMPlaybackClock(seconds), attrs);
}

static inline void LMDrawPlaybackClock(double seconds, NSPoint point, NSDictionary *attrs) {
    LMDrawTabularString(LMPlaybackClock(seconds), point, attrs);
}

@implementation LMTransportSlider
@end

@implementation LMPlaybackTime
- (double)lumenAccessibilityStep { return LMMediaSeekStepMs/1000.; }
- (BOOL)lumenAccessibilitySetValue:(double)value {
    return !trackingTime && [super lumenAccessibilitySetValue:value];
}
- (void)dealloc { [identity release]; [super dealloc]; }
- (BOOL)acceptsFirstResponder { return [self isEnabled]; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { [self cancelTrackingTime]; [self setNeedsDisplay:YES]; return YES; }
- (NSString *)accessibilityLabel { return @"Playback position"; }
- (NSString *)accessibilityValue {
    return [NSString stringWithFormat:@"%@ of %@",LMPlaybackClock([self doubleValue]),LMPlaybackClock([self maxValue])];
}
- (void)setToggleAction:(SEL)action { toggle = action; }
- (void)displaySeconds:(double)value duration:(double)duration identity:(id)key {
    if (![key isEqual:identity] || duration != [self maxValue]) {
        trackingTime = NO;
        LMChosenForget(&chosen);
        [key retain]; [identity release]; identity = key;
        [self setMaxValue:MAX(0,duration)];
        [self setEnabled:key && duration > 0];
    }
    clockValue = value;
    if (trackingTime) return;
    // After a seek the player still reports the old place for a moment. The
    // clock moves on by itself, so a place near the chosen one is the new one.
    if (!LMChosenOutranks(&chosen,value,LMMediaSeekStepMs/2000.,LMMotionNow())) [self setDoubleValue:value];
    else [self lmSettleLater];
}
- (void)cancelTrackingTime {
    trackingTime = NO;
    [self setDoubleValue:clockValue];
}
- (BOOL)isTrackingTime { return trackingTime; }
- (void)previewPoint:(NSEvent *)event {
    CGFloat x = [self convertPoint:[event locationInWindow] fromView:nil].x;
    double fraction = (x-LMSizeThumb/2)/MAX(1,NSWidth([self bounds])-LMSizeThumb);
    [self setDoubleValue:[self maxValue]*MAX(0,MIN(1,fraction))];
}
- (void)mouseDown:(NSEvent *)event {
    if (![self isEnabled] || ![[self window] makeFirstResponder:self]) return;
    trackingTime = YES;
    [self previewPoint:event];
}
- (void)mouseDragged:(NSEvent *)event { if (trackingTime) [self previewPoint:event]; }
- (void)mouseUp:(NSEvent *)event {
    if (!trackingTime) return;
    [self previewPoint:event];
    trackingTime = NO;
    [self sendAction:[self action] to:[self target]];
}
- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    unichar key = [chars length] ? [chars characterAtIndex:0] : 0;
    if (key==27 && trackingTime) { [self cancelTrackingTime]; return; }
    if (![self isEnabled] || trackingTime) return;
    if (key==' ' && toggle) {
        if (![event isARepeat]) [self sendAction:toggle to:[self target]];
        return;
    }
    [super keyDown:event];
}
- (void)drawRect:(NSRect)region {
    NSRect b = [self bounds];
    CGFloat y = round(NSMidY(b)), w = MAX(0,NSWidth(b)-LMSizeThumb);
    CGFloat x = [self maxValue]>0 ? round(w*[self doubleValue]/[self maxValue]) : 0;
    NSRect line = NSMakeRect(LMSizeThumb/2,y-LMSizeSliderTrack/2,w,LMSizeSliderTrack);
    CGFloat tr = LMSizeSliderTrack/2.0;
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.track) set];
    [[NSBezierPath bezierPathWithRoundedRect:line xRadius:tr yRadius:tr] fill];
    if (![self isEnabled]) return;
    [LMRawColor(p.accentFill) set];
    line.size.width = x;
    if (x > 0) [[NSBezierPath bezierPathWithRoundedRect:line xRadius:tr yRadius:tr] fill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x,y-LMSizeThumb/2,LMSizeThumb,LMSizeThumb)] fill];
    if ([[self window] firstResponder]==self && [[self window] isKeyWindow]) {
        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b,1,1)
            xRadius:LMRadiusControl yRadius:LMRadiusControl];
        [ring setLineWidth:LMStrokeFocus]; [ring stroke];
    }
}
@end

@implementation LMTransportButton
- (void)setSymbol:(LMTransportSymbol)value name:(NSString *)name {
    symbol = value;
    [self configure:name label:@"" selected:NO palette:LMPaletteCurrent()];
}
- (void)drawRect:(NSRect)region {
    [super drawRect:region];
    NSRect b = [self bounds];
    BOOL mainButton = symbol==LMTransportPlay || symbol==LMTransportPause;
    NSColor *ink = [self isEnabled] ? LMColorInk() : LMRawColor(palette.disabledText);
    CGFloat press = MAX(0, motion.press.value);
    if (mainButton && [self isEnabled]) {
        NSRect pillRect = NSInsetRect(b, LMSpace1, LMSpace1);
        CGFloat inset = NSWidth(pillRect) * (LMSpringCompression * 0.5) * press;
        pillRect = NSInsetRect(pillRect, inset, inset);
        CGFloat radius = LMInterpolateRadius(NSWidth(pillRect)/2.0, LMRadiusControlSelected, press);
        [LMRawColor(press>0 ? palette.accentPressed : palette.accentFill) set];
        [[NSBezierPath bezierPathWithRoundedRect:pillRect xRadius:radius yRadius:radius] fill];
        ink = LMColorOnAccent();
    }
    [ink set];
    CGFloat cx = round(NSMidX(b)), cy = round(NSMidY(b));
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *tx = [NSAffineTransform transform];
    [tx translateXBy:cx yBy:cy];
    [tx scaleBy:1 - LMSpringCompression * press];
    [tx translateXBy:-cx yBy:-cy];
    [tx concat];
    if (symbol==LMTransportPause) {
        for (int i=-1;i<=1;i+=2) NSRectFill(NSMakeRect(cx+i*4-2,cy-7,4,14));
        [NSGraphicsContext restoreGraphicsState];
        return;
    }
    CGFloat d = symbol==LMTransportPrevious ? -1 : 1;
    if (!mainButton) NSRectFill(NSMakeRect(cx+6*d-1,cy-7,2,14));
    NSBezierPath *path = [NSBezierPath bezierPath];
    [path moveToPoint:NSMakePoint(cx-5*d,cy-7)];
    [path lineToPoint:NSMakePoint(cx+(mainButton?7:5)*d,cy)];
    [path lineToPoint:NSMakePoint(cx-5*d,cy+7)];
    [path closePath]; [path fill];
    [NSGraphicsContext restoreGraphicsState];
}
@end

@implementation LMLevelSlider
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        [self setMinValue:0];
        [self setMaxValue:100];
        [self setEnabled:NO];
    }
    return self;
}
- (void)dealloc { [route release]; [super dealloc]; }
- (BOOL)isFlipped { return YES; }
- (BOOL)isEditingLevel { return trackingLevel || digits; }
- (void)setMaximumLevel:(NSInteger)maximum {
    NSInteger cap = MAX(1, maximum);
    [self setMaxValue:(double)cap];
    confirmed = MAX(0, MIN(cap, confirmed));
    if (![self isEditingLevel]) [self setIntegerValue:confirmed];
    [self setNeedsDisplay:YES];
}
- (NSInteger)maximumLevel {
    double raw = [self maxValue];
    return isfinite(raw) && raw >= 1.0 ? (NSInteger)llround(raw) : 100;
}
- (void)cancelLevel {
    trackingLevel = NO;
    digits = 0;
    [self setIntegerValue:confirmed];
    [self setNeedsDisplay:YES];
}
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { [self cancelLevel]; return YES; }
- (void)showReading:(double)value {
    confirmed = MAX(0, MIN([self maximumLevel], (NSInteger)llround(value)));
    if (![self isEditingLevel]) [self setIntegerValue:confirmed];
    [self setNeedsDisplay:YES];
}
- (void)displayLevel:(NSInteger)value muted:(BOOL)state identity:(id)key {
    NSInteger level = MAX(0, MIN([self maximumLevel], value));
    if (![key isEqual:route]) {
        [key retain]; [route release]; route = key;
        [self forgetChosenValue];
        confirmed = level;
        [self cancelLevel];
        LMSpringTarget(&position, confirmed, LMMotionNow(), YES);
    }
    [self setEnabled:route != nil];
    muted = state;
    [self displayReading:level];
    [self setNeedsDisplay:YES];
}
- (NSString *)accessibilityLabel { return [self toolTip]; }
- (NSString *)accessibilityValue {
    return [NSString stringWithFormat:@"%ld%%%@", (long)[self integerValue], muted ? @", muted" : @""];
}
- (BOOL)lumenAccessibilitySetValue:(double)value {
    if (![self isEnabled] || !isfinite(value) || trackingLevel) return NO;
    NSInteger cap = [self maximumLevel];
    digits = 0;
    confirmed = round(MAX(0, MIN(cap, value)));
    return [super lumenAccessibilitySetValue:confirmed];
}
- (NSRect)rail {
    NSRect b = NSInsetRect([self bounds], LMSpace3, 0);
    return NSMakeRect(NSMinX(b), NSMidY(b)-LMSizeSliderTrack/2,
                      MAX(1, NSWidth(b)-LMSpace9-LMSpace2), LMSizeSliderTrack);
}
- (void)mouseDragged:(NSEvent *)event {
    if (!trackingLevel) return;
    NSInteger cap = [self maximumLevel];
    NSRect r = [self rail];
    CGFloat x = [self convertPoint:[event locationInWindow] fromView:nil].x;
    NSInteger level = round(MAX(0, MIN(cap, (x-NSMinX(r))*cap/NSWidth(r))));
    if (cap > 100 && labs(level - 100) <= 2) level = 100;
    [self setIntegerValue:level];
    LMSpringTarget(&position, [self integerValue], LMMotionNow(), YES);
    [self setNeedsDisplay:YES];
}
- (void)mouseDown:(NSEvent *)event {
    if (![self isEnabled]) return;
    [[self window] makeFirstResponder:self];
    if ([self convertPoint:[event locationInWindow] fromView:nil].x > NSMaxX([self rail])+LMSpace4) {
        digits = -1;  // Select the number for replacement without changing gain.
        [self setNeedsDisplay:YES];
        return;
    }
    digits = 0;
    trackingLevel = YES;
    [self mouseDragged:event];
}
- (void)mouseUp:(NSEvent *)event {
    if (!trackingLevel) return;
    [self mouseDragged:event];
    trackingLevel = NO;
    [self lumenAccessibilitySetValue:[self integerValue]];
    [self setNeedsDisplay:YES];
}
- (void)scrollWheel:(NSEvent *)event {
    if ([event deltaY]) [self lumenAccessibilitySetValue:[self integerValue]+([event deltaY]>0 ? 5 : -5)];
}
- (void)keyDown:(NSEvent *)event {
    NSString *keys = [event charactersIgnoringModifiers];
    if (![keys length] || ![self isEnabled]) return;
    NSInteger cap = [self maximumLevel];
    unichar c = [keys characterAtIndex:0];
    if (c == 27) [self cancelLevel];
    else if (trackingLevel) return;
    else if (c >= '0' && c <= '9') {
        if (digits <= 0 || digits == 3) digits = draft = 0;
        draft = MIN(cap, draft*10+c-'0');
        digits++;
    } else if (c == NSDeleteCharacter || c == NSBackspaceCharacter) {
        if (digits > 0) { digits--; draft /= 10; }
    } else if (c == '\r' || c == '\n') {
        if (digits > 0) [self lumenAccessibilitySetValue:draft];
        else digits = -1;
    } else [super keyDown:event];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    BOOL enabled = [self isEnabled], reduced = LMReducedMotion();
    NSInteger cap = [self maximumLevel];
    NSTimeInterval now = LMMotionNow();
    LMSpringTarget(&position, [self integerValue], now, trackingLevel || reduced);
    LMSpringTarget(&grip, trackingLevel, now, reduced);
    if (position.end || grip.end) LMRequestFrame(self, &requested);
    NSRect r = [self rail];
    double clampedPos = MAX(0.0, MIN((double)cap, position.value));
    CGFloat x = round(NSMinX(r)+NSWidth(r)*clampedPos/(double)cap);
    CGFloat y = NSMidY(r), radius = NSHeight(r)/2;
    NSColor *ink = muted ? LMColorMuted() : LMColorAccent();
    [LMRawColor(p.track) set];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] fill];
    if (enabled) {
        [ink set];
        NSRect fill = r; fill.size.width = x-NSMinX(r);
        if (!NSIsEmptyRect(fill)) [[NSBezierPath bezierPathWithRoundedRect:fill xRadius:radius yRadius:radius] fill];
        // Fixed graduations indicate gain (10% steps when maxLevel == 150 so 100% unity lands on tick 10).
        int ticks = (cap == 150) ? 15 : LMMediaLevelTicks;
        for (int i=0; i<=ticks; i++) {
            CGFloat tick = round(NSMinX(r)+NSWidth(r)*i/ticks);
            BOOL unityTick = (cap > 100 && i * cap == 100 * ticks);
            [(tick <= x ? ink : (unityTick ? LMColorMuted() : LMRawColor(p.outline))) set];
            if (unityTick) {
                NSRectFill(NSMakeRect(tick, y - LMSpace1 - 3, MAX(1.5, LMStrokeRule), 3));
                NSRectFill(NSMakeRect(tick, y + LMSpace1, MAX(1.5, LMStrokeRule), 6));
            } else {
                NSRectFill(NSMakeRect(tick, y + LMSpace1, LMStrokeRule, i%5 ? 2 : 4));
            }
        }
        CGFloat d = LMSizeThumb+LMSpace1*grip.value;
        NSRect thumb = NSMakeRect(x-d/2,y-d/2,d,d);
        [ink set];
        [[NSBezierPath bezierPathWithOvalInRect:thumb] fill];
        [LMColorSurfaceBg() set];
        [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(thumb,LMSpace1,LMSpace1)] fill];
    }
    NSString *label = enabled ? [NSString stringWithFormat:@"%ld%%",
        (long)(digits>0 ? draft : [self integerValue])] : @"–";
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(LMTypeActionSize, LMTypeSemiBoldWeight), NSFontAttributeName,
        digits ? LMColorAccentText() : (enabled ? LMColorInk() : LMColorMuted()),
        NSForegroundColorAttributeName, nil];
    NSSize size = LMMeasureTabularString(label, attrs);
    if (digits) {
        [LMColorAccentSoft() set];
        NSRect field = NSMakeRect(NSMaxX(r)+LMSpace4,y-LMSpace3,LMSpace9,LMSpace6);
        [[NSBezierPath bezierPathWithRoundedRect:field xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
    }
    LMDrawTabularString(label,
        NSMakePoint(NSMaxX([self bounds])-LMSpace2-ceil(size.width), round(y-size.height/2)),
        attrs);
    if ([[self window] firstResponder] == self) {
        NSBezierPath *outline = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect([self bounds],1,1)
            xRadius:LMRadiusControl yRadius:LMRadiusControl];
        [outline setLineWidth:LMStrokeFocus]; [LMColorAccentText() set]; [outline stroke];
    }
}
@end

@implementation LMPeakMeter
- (NSString *)accessibilityRole { return NSAccessibilityProgressIndicatorRole; }
- (void)reset {
    measured = NO;
    last = hold = level = peak = 0;
    [self setNeedsDisplay:YES];
}
- (double)level { return level; }
- (double)peak { return peak; }
- (NSString *)accessibilityLabel { return [self toolTip]; }
- (NSString *)accessibilityValue {
    return measured ? [NSString stringWithFormat:@"Peak %.0f%%",100*peak] : @"Waiting for signal";
}
- (void)observePeak:(double)value at:(NSTimeInterval)time {
    if (!isfinite(value) || !isfinite(time) || time < last) return;
    double sample = MAX(0, MIN(1, value)), rate = 1000./LMMediaPeakDecayMs;
    double previous = level, marker = peak;
    level = LMReducedMotion() ? sample : MAX(sample,level-(time-last)*rate);
    if (sample >= peak) {
        peak = sample;
        hold = time+LMMediaPeakHoldMs/1000.;
    } else if (time > hold) {
        peak = MAX(level,peak-(time-MAX(last,hold))*rate);
    }
    if (!measured || previous != level || marker != peak) [self setNeedsDisplay:YES];
    last = time;
    measured = YES;
}
- (void)drawRect:(NSRect)dirty {
    NSRect b = [self bounds];
    CGFloat step = NSWidth(b)/LMMediaLevelTicks;
    for (int i=0; i<LMMediaLevelTicks; i++) {
        BOOL held = measured && peak>0 && i==ceil(peak*LMMediaLevelTicks)-1;
        [(held ? LMColorInk() : i<level*LMMediaLevelTicks ?
          LMRawColor(LMPaletteCurrent().success) : LMRawColor(LMPaletteCurrent().track)) set];
        NSRect cell = NSMakeRect(round(i*step),NSMidY(b)-LMSpace2,MAX(1,floor(step)-2),LMSpace4);
        [[NSBezierPath bezierPathWithRoundedRect:cell xRadius:2 yRadius:2] fill];
    }
}
@end
