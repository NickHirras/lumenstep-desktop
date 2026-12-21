// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenBar.inc"
#import "../kit/LumenSegments.inc"
#import "../kit/LumenTransport.inc"

@interface PowerControls : NSObject {
    LayerWindow *window;
    int serial;
}
- (void)receive:(NSDictionary *)message;
- (void)close:(NSString *)action;
- (void)syncOutputs:(NSDictionary *)walls;
@end

@interface PowerCard : NSView {
    PowerControls *owner;
    NSDictionary *state;
    NSTextField *source, *summary, *modeLabel, *label;
    LMSegments *modeSegments;
    NSArray *modeTitles;
    LMTransportSlider *slider;
    LMBarField *exact;
    LMBarButton *settings;
    NSRect card, batteryBar;
    int batteryPercent;
    BOOL hasBatteryPercent, batteryCharging;
}
- (id)initWithPowerOwner:(PowerControls *)controls;
- (void)update:(NSDictionary *)message;
@end

static BOOL parseBatteryGauge(NSDictionary *state, int *outPercent, BOOL *outCharging) {
    NSString *summary = [state objectForKey:@"summary"] ?: @"";
    NSString *source = [state objectForKey:@"source"] ?: @"";
    id explicitCharging = [state objectForKey:@"charging"];
    BOOL charging = NO;
    if (explicitCharging && explicitCharging != [NSNull null]) {
        charging = [explicitCharging boolValue];
    } else {
        BOOL notCharging = [summary rangeOfString:@"Not charging" options:NSCaseInsensitiveSearch].location != NSNotFound;
        BOOL discharging = [summary rangeOfString:@"Discharging" options:NSCaseInsensitiveSearch].location != NSNotFound
            || [summary rangeOfString:@" left" options:NSCaseInsensitiveSearch].location != NSNotFound;
        charging = (!notCharging && !discharging &&
                    ([summary rangeOfString:@"Charging" options:NSCaseInsensitiveSearch].location != NSNotFound
                     || [summary rangeOfString:@"until full" options:NSCaseInsensitiveSearch].location != NSNotFound))
            || [summary rangeOfString:@"Full" options:NSCaseInsensitiveSearch].location != NSNotFound
            || ([source rangeOfString:@"Plugged in" options:NSCaseInsensitiveSearch].location != NSNotFound &&
                !notCharging && !discharging);
    }
    if (outCharging) *outCharging = charging;

    id explicitPct = [state objectForKey:@"percentage"] ?: [state objectForKey:@"capacity"];
    if (explicitPct && explicitPct != [NSNull null]) {
        int val = [explicitPct intValue];
        if (val >= 0 && val <= 100) {
            if (outPercent) *outPercent = val;
            return YES;
        }
    }
    NSRange pctRange = [summary rangeOfString:@"%"];
    if (pctRange.location == NSNotFound || pctRange.location == 0) return NO;
    NSUInteger end = pctRange.location;
    NSUInteger start = end;
    while (start > 0) {
        unichar c = [summary characterAtIndex:start - 1];
        if (c >= '0' && c <= '9') start--;
        else break;
    }
    if (start == end) return NO;
    if (start > 0) {
        unichar prev = [summary characterAtIndex:start - 1];
        if (prev != ' ' && prev != '\t' && prev != '(' && prev != ':') return NO;
    }
    int parsed = [[summary substringWithRange:NSMakeRange(start, end - start)] intValue];
    if (parsed < 0 || parsed > 100) return NO;
    if (outPercent) *outPercent = parsed;
    return YES;
}

@implementation PowerControls
- (void)close:(NSString *)action {
    if (!window) return;
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"powerControls",@"kind",action,@"action",
        [NSNumber numberWithInt:serial],@"serial",nil]);
    [window setKeyboardActive:NO];
    [window close];
    [window autorelease];
    window = nil;
}
- (void)syncOutputs:(NSDictionary *)walls {
    if (window && ![walls objectForKey:[window output]]) [self close:@"dismiss"];
}
- (void)receive:(NSDictionary *)message {
    int next = number(message,@"serial");
    if (!number(message,@"present")) { [self close:@"dismiss"]; return; }
    if (serial == next) {
        [(PowerCard *)[window contentView] update:message];
        return;
    }
    [self close:@"dismiss"];
    serial = next;
    NSString *output = [message objectForKey:@"output"];
    if (![[GSCurrentServer() desktopOutputs] containsObject:output]) return;
    PowerCard *view = [[PowerCard alloc] initWithPowerOwner:self];
    [view update:message];
    window = [[LayerWindow alloc] initOn:output view:view role:@"lumenstep-menu"
        layer:Overlay anchors:AllEdges zone:-1 bottom:0];
    [window setKeyboardActive:YES];
    [window makeKeyWindow];
    [window setAcceptsMouseMovedEvents:YES];
    [window makeFirstResponder:[window initialFirstResponder]];
    [view release];
}
@end

@implementation PowerCard
- (BOOL)isFlipped { return YES; }
- (NSString *)accessibilityLabel { return @"Power"; }
- (NSTextField *)caption:(int)size bold:(BOOL)bold {
    NSTextField *field = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [field setEditable:NO]; [field setSelectable:NO]; [field setBezeled:NO];
    [field setDrawsBackground:NO]; [field setFont:LMFont(size,bold)];
    [self addSubview:field];
    return field;
}
- (id)initWithPowerOwner:(PowerControls *)controls {
    self = [super initWithFrame:NSMakeRect(0,0,2,2)];
    owner = controls;
    source = [self caption:LMTypeLabelSize bold:NO];
    summary = [self caption:LMTypeHeadingSize bold:YES];
    modeLabel = [self caption:LMTypeLabelSize bold:NO];
    [modeLabel setStringValue:@"Power mode"];
    [modeLabel setHidden:YES];
    label = [self caption:LMTypeLabelSize bold:NO];
    slider = [[[LMTransportSlider alloc] initWithFrame:NSZeroRect] autorelease];
    [slider setMinValue:1]; [slider setMaxValue:100]; [slider setContinuous:NO];
    exact = [[[LMBarField alloc] initWithFrame:NSZeroRect] autorelease];
    [exact setAlignment:NSCenterTextAlignment];
    settings = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [settings configure:@"Power Settings…" label:@"Power Settings…" selected:NO palette:LMPaletteCurrent()];
    [settings setOutlined:YES];
    for (NSControl *control in [NSArray arrayWithObjects:slider,exact,settings,nil]) {
        [self addSubview:control]; [control setTarget:self];
        [control setAction:@selector(activate:)];
        if (control != settings) [control setToolTip:@"Display brightness, percent, 1 to 100"];
    }
    return self;
}
- (void)chooseMode:(id)sender {
    if (!number(state,@"profileEditable") || !modeSegments) return;
    NSArray *profiles = [state objectForKey:@"profiles"];
    NSInteger idx = [modeSegments selectedIndex];
    if (![profiles isKindOfClass:[NSArray class]] || idx < 0 || idx >= (NSInteger)[profiles count]) return;
    NSString *chosen = [profiles objectAtIndex:idx];
    if (![chosen isKindOfClass:[NSString class]]) return;
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"powerControls",@"kind",@"profile",@"action",
        chosen,@"profile",[state objectForKey:@"serial"],@"serial",nil]);
}
- (void)activate:(id)sender {
    if (sender == settings) { [owner close:@"settings"]; return; }
    if (!number(state,@"editable")) return;
    int value = round([slider doubleValue]);
    if (sender == exact) {
        NSScanner *scanner = [NSScanner scannerWithString:[exact stringValue]];
        if (![scanner scanInt:&value] || ![scanner isAtEnd] || value < 1 || value > 100) {
            [label setStringValue:@"Enter 1 to 100 (%)"];
            [exact selectText:self];
            LMSyncTextFieldEditor(exact);
            return;
        }
    }
    [label setStringValue:@"Display brightness (%)"];
    [slider setIntValue:value]; [exact setIntValue:value];
    LMSyncTextFieldEditor(exact);
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"powerControls",@"kind",@"brightness",@"action",
        [state objectForKey:@"device"],@"device",[state objectForKey:@"serial"],@"serial",
        [NSNumber numberWithInt:value],@"value",nil]);
}
- (void)place {
    CGFloat w = MIN(LMSizePopover, NSWidth([self bounds])-2*LMSpace2);
    if (w <= 0) return;
    CGFloat x = MAX(LMSpace2, MIN(number(state,@"x")-w/2,NSWidth([self bounds])-w-LMSpace2));
    CGFloat y = LMSizePanel+LMSpace2;
    CGFloat left = x+LMSpace4, inner = w-2*LMSpace4;
    CGFloat top = y+LMSpace3;
    NSFont *headingFont = LMFont(LMTypeHeadingSize, YES);
    CGFloat summaryWidth = [[summary stringValue] sizeWithAttributes:
        [NSDictionary dictionaryWithObject:headingFont forKey:NSFontAttributeName]].width;
    [summary setFont:summaryWidth > inner ? LMFont(LMTypeLabelSize, YES) : headingFont];
    [source setFrame:NSMakeRect(left,top,inner,LMTypeLabelHeight)];
    top += LMTypeLabelHeight;
    [summary setFrame:NSMakeRect(left,top,inner,LMTypeHeadingHeight)];
    if (hasBatteryPercent) {
        top += LMTypeHeadingHeight+LMSpace2;
        batteryBar = NSMakeRect(left, top, inner, LMSpace2);
        top += LMSpace2+LMSpace4;
    } else {
        batteryBar = NSZeroRect;
        top += LMTypeHeadingHeight+LMSpace4;
    }
    if (modeSegments && ![modeSegments isHidden]) {
        [modeLabel setFrame:NSMakeRect(left,top,inner,LMTypeLabelHeight)];
        top += LMTypeLabelHeight+LMSpace1;
        [modeSegments setFrame:NSMakeRect(left-LMStrokeFocus,top,inner+2*LMStrokeFocus,LMSizeControl)];
        top += LMSizeControl+LMSpace3;
    }
    [label setFrame:NSMakeRect(left,top,inner,LMTypeLabelHeight)];
    top += LMTypeLabelHeight+LMSpace1;
    if (number(state,@"editable")) {
        [slider setFrame:NSMakeRect(left,top,inner-LMSpace10-LMSpace2,LMSizeControl)];
        [exact setFrame:NSMakeRect(left+inner-LMSpace10,top,LMSpace10,LMSizeControl)];
        top += LMSizeControl+LMSpace2;
    }
    [settings setFrame:NSMakeRect(left-LMStrokeFocus,top,inner+2*LMStrokeFocus,LMSizeRow)];
    card = NSMakeRect(x,y,w,top+LMSizeRow+LMSpace3-y);
}
- (void)resizeSubviewsWithOldSize:(NSSize)size { [self place]; }
- (void)update:(NSDictionary *)message {
    BOOL editable = number(message,@"editable");
    BOOL changed = ![[state objectForKey:@"device"] isEqual:[message objectForKey:@"device"]]
        || editable != number(state,@"editable");
    [state release]; state = [message retain];
    LMPalette pal = LMPaletteCurrent();
    hasBatteryPercent = parseBatteryGauge(state, &batteryPercent, &batteryCharging);
    [source setStringValue:[state objectForKey:@"source"] ?: @""]; [source setTextColor:LMColorMuted()];
    [summary setStringValue:[state objectForKey:@"summary"] ?: @""]; [summary setTextColor:LMColorInk()];
    [modeLabel setTextColor:LMColorInk()];
    NSArray *profiles = [state objectForKey:@"profiles"];
    NSArray *labels = [state objectForKey:@"profileLabels"];
    BOOL hasModes = [profiles isKindOfClass:[NSArray class]] && [labels isKindOfClass:[NSArray class]]
        && [profiles count] >= 2 && [profiles count] == [labels count];
    if (hasModes) {
        if (!modeSegments || ![modeTitles isEqualToArray:labels]) {
            BOOL hadFocus = modeSegments && [[self window] firstResponder] == [modeSegments selectedButton];
            [modeSegments removeFromSuperview];
            [modeTitles release];
            modeTitles = [labels copy];
            modeSegments = [[[LMSegments alloc] initWithFrame:NSMakeRect(0,0,120,LMSizeControl)
                                                       labels:labels target:self action:@selector(chooseMode:)] autorelease];
            [modeSegments setSegmentFont:LMFont(LMTypeCaptionSize, NO)];
            [self addSubview:modeSegments];
            if (hadFocus) [[self window] makeFirstResponder:[modeSegments selectedButton]];
        }
        NSString *active = [state objectForKey:@"profile"];
        NSUInteger idx = active ? [profiles indexOfObject:active] : NSNotFound;
        if (idx != NSNotFound) [modeSegments setSelectedIndex:(NSInteger)idx];
        [modeSegments setEnabled:number(state,@"profileEditable")];
        [modeLabel setHidden:NO];
        [modeSegments setHidden:NO];
    } else {
        [modeLabel setHidden:YES];
        [modeSegments setHidden:YES];
    }
    [label setTextColor:LMColorInk()];
    [exact setTextColor:LMColorInk()];
    [exact setBackgroundColor:LMColorSurfaceBg()];
    [settings configure:@"Power Settings…" label:@"Power Settings…" selected:NO palette:pal];
    [settings setOutlined:YES];
    int value = number(state,@"brightness");
    [label setStringValue:editable ? @"Display brightness (%)" : value ?
        [NSString stringWithFormat:@"Display brightness · %d%%",value] : @"Display brightness unavailable"];
    [slider setHidden:!editable]; [exact setHidden:!editable];
    [slider setEnabled:editable]; [exact setEnabled:editable];
    [slider setIntValue:value];
    if (changed) [[self window] makeFirstResponder:editable ? (NSView *)slider : settings];
    if (![exact currentEditor]) [exact setIntValue:value];
    LMSyncTextFieldEditor(exact);
    [self place];
    [self setNeedsDisplay:YES];
}
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [[self window] setInitialFirstResponder:number(state,@"editable") ? (NSView *)slider : settings];
}
// Let AppKit handle control tracking and field editing on this layer.
- (BOOL)consumeLayerEvent:(NSEvent *)event {
    if ([event type] == NSLeftMouseDown || [event type] == NSRightMouseDown) {
        if (!NSPointInRect([self convertPoint:[event locationInWindow] fromView:nil], card)) {
            [owner close:@"dismiss"];
            return YES;
        }
    }
    if ([event type] != NSKeyDown) return NO;
    NSString *chars = [event charactersIgnoringModifiers];
    if (![chars length]) return NO;
    unichar key = [chars characterAtIndex:0];
    if (key == 27) { [owner close:@"dismiss"]; return YES; }
    if ([[self window] firstResponder] == settings && (key == 13 || key == NSEnterCharacter)) {
        if (![event isARepeat]) {
            [settings acknowledgePress];
            [self activate:settings];
        }
        return YES;
    }
    if (key == '\t' || key == NSBackTabCharacter) {
        NSMutableArray *stops = [NSMutableArray array];
        if (modeSegments && ![modeSegments isHidden] && [modeSegments isEnabled])
            [stops addObject:[modeSegments selectedButton]];
        if (number(state,@"editable")) {
            [stops addObject:slider];
            [stops addObject:exact];
        }
        [stops addObject:settings];
        id first = [[self window] firstResponder];
        if ([first isKindOfClass:[NSText class]] && [(NSText *)first delegate] == exact) first = exact;
        NSUInteger cur = [stops indexOfObject:first];
        BOOL back = ([event modifierFlags] & NSShiftKeyMask) || key == NSBackTabCharacter;
        NSUInteger nextIdx = cur == NSNotFound ? 0 : (cur + (back ? [stops count] - 1 : 1)) % [stops count];
        id target = [stops objectAtIndex:nextIdx];
        if (target == exact) {
            [exact selectText:self];
            LMSyncTextFieldEditor(exact);
        } else [[self window] makeFirstResponder:target];
        [self setNeedsDisplay:YES];
        return YES;
    }
    return NO;
}
- (void)drawRect:(NSRect)dirty {
    NSRectFillUsingOperation(dirty,NSCompositeClear);
    if (NSIsEmptyRect(card)) return;
    LMPalette pal = LMPaletteCurrent();
    [settings configure:@"Power Settings…" label:@"Power Settings…" selected:NO palette:pal];
    NSBezierPath *body = [NSBezierPath bezierPathWithRoundedRect:card
                                                         xRadius:LMRadiusOverlay yRadius:LMRadiusOverlay];
    [NSGraphicsContext saveGraphicsState];
    NSShadow *shadow = [[[NSShadow alloc] init] autorelease];
    [shadow setShadowColor:[NSColor colorWithCalibratedWhite:0 alpha:.22]];
    [shadow setShadowOffset:NSMakeSize(0,-3)];
    [shadow setShadowBlurRadius:LMSpace3];
    [shadow set];
    [LMColorSurfaceBg() setFill];
    [body fill];
    [NSGraphicsContext restoreGraphicsState];
    [LMColorBorder() setStroke];
    [body stroke];
    if (hasBatteryPercent && !NSIsEmptyRect(batteryBar)) {
        CGFloat r = NSHeight(batteryBar) * 0.5;
        [LMRawColor(pal.track) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:batteryBar xRadius:r yRadius:r] fill];
        if (batteryPercent > 0) {
            CGFloat fillW = MIN(NSWidth(batteryBar),
                                MAX(NSHeight(batteryBar), round(NSWidth(batteryBar) * (batteryPercent / 100.0))));
            unsigned fillHex = batteryCharging ? pal.success :
                (batteryPercent <= LMPowerCriticalPercent ? pal.critical :
                 (batteryPercent <= LMPowerLowPercent ? pal.warning : pal.accentFill));
            NSRect fillRect = NSMakeRect(NSMinX(batteryBar), NSMinY(batteryBar), fillW, NSHeight(batteryBar));
            [LMRawColor(fillHex) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:fillRect xRadius:r yRadius:r] fill];
        }
    }
    [LMColorBorder() setFill];
    NSRectFill(NSMakeRect(NSMinX([label frame]),NSMinY([label frame])-LMSpace2,NSWidth([label frame]),LMStrokeRule));
}
- (void)dealloc { [modeTitles release]; [state release]; [super dealloc]; }
@end
