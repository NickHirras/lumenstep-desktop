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

// Short segment titles need their full names for tooltips and AT-SPI.
@interface PowerSegments : LMSegments {
    NSString *group;
    NSArray *names;
}
- (id)initWithGroup:(NSString *)title labels:(NSArray *)labels names:(NSArray *)full target:(id)target action:(SEL)action;
@end

@implementation PowerSegments
- (id)initWithGroup:(NSString *)title labels:(NSArray *)labels names:(NSArray *)full target:(id)target action:(SEL)action {
    self = [super initWithFrame:NSMakeRect(0,0,120,LMSizeControl) labels:labels target:target action:action];
    if (!self) return nil;
    group = [title copy]; names = [full copy];
    [self setSegmentFont:LMFont(LMTypeCaptionSize, NO)];
    [self setSelectedIndex:0];
    return self;
}
- (void)setSelectedIndex:(NSInteger)index {
    [super setSelectedIndex:index];
    for (NSUInteger i = 0; i < [names count]; i++)
        [[self buttonAtIndex:i] setToolTip:[NSString stringWithFormat:@"%@: %@",group,[names objectAtIndex:i]]];
}
- (void)dealloc { [group release]; [names release]; [super dealloc]; }
@end

@interface PowerCard : NSView {
    PowerControls *owner;
    NSDictionary *state;
    NSTextField *source, *summary, *stayLabel, *stayDetail, *modeLabel, *label;
    PowerSegments *staySegments, *durationSegments, *modeSegments;
    NSArray *modeTitles;
    LiveSlider *slider;
    LMBarField *exact;
    LMBarButton *saver, *settings;
    NSRect card, batteryBar;
    CGFloat ruleY;
    int batteryPercent;
    BOOL hasBatteryPercent, batteryCharging;
}
- (id)initWithPowerOwner:(PowerControls *)controls;
- (void)update:(NSDictionary *)message;
- (NSArray *)stops;
- (id)focusedStop;
@end

static NSArray *stayAwakeModes(void) { return [NSArray arrayWithObjects:@"off",@"awake",@"unlocked",nil]; }
static NSArray *stayAwakeNames(void) {
    return [NSArray arrayWithObjects:@"Suspend and lock as usual",@"Keep Awake",@"Keep Unlocked",nil];
}
static NSArray *stayAwakeDurations(void) {
    return [NSArray arrayWithObjects:@"30m",@"1h",@"2h",@"agents",@"indefinite",nil];
}

// The short words on the segments, and the whole ones for tooltips and assistive tools.
static NSArray *stayAwakeDurationTitles(void) {
    return [NSArray arrayWithObjects:@"30 min",@"1 hr",@"2 hr",@"AI work",@"Always",nil];
}
static NSArray *stayAwakeDurationNames(void) {
    return [NSArray arrayWithObjects:@"30 minutes",@"1 hour",@"2 hours",@"Until AI agents finish",@"Until you turn it off",nil];
}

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
    stayLabel = [self caption:LMTypeLabelSize bold:NO];
    stayDetail = [self caption:LMTypeCaptionSize bold:NO];
    [[stayDetail cell] setLineBreakMode:NSLineBreakByTruncatingTail];
    staySegments = [[[PowerSegments alloc] initWithGroup:@"Stay awake"
        labels:[NSArray arrayWithObjects:@"Off",@"Awake",@"Unlocked",nil] names:stayAwakeNames()
        target:self action:@selector(chooseStayAwake:)] autorelease];
    durationSegments = [[[PowerSegments alloc] initWithGroup:@"Stay awake duration"
        labels:stayAwakeDurationTitles() names:stayAwakeDurationNames()
        target:self action:@selector(chooseStayAwake:)] autorelease];
    [self addSubview:staySegments]; [self addSubview:durationSegments];
    label = [self caption:LMTypeLabelSize bold:NO];
    slider = [[[LiveSlider alloc] initWithFrame:NSZeroRect] autorelease];
    [slider setMinValue:1]; [slider setMaxValue:100];
    exact = [[[LMBarField alloc] initWithFrame:NSZeroRect] autorelease];
    [exact setAlignment:NSCenterTextAlignment];
    settings = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [settings configure:@"Power Settings…" label:@"Power Settings…" selected:NO palette:LMPaletteCurrent()];
    [settings setOutlined:YES];
    saver = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [saver setOutlined:YES];
    for (NSControl *control in [NSArray arrayWithObjects:saver,slider,exact,settings,nil]) {
        [self addSubview:control]; [control setTarget:self];
        [control setAction:@selector(activate:)];
        if (control == slider || control == exact) [control setToolTip:@"Display brightness, percent, 1 to 100"];
    }
    return self;
}
- (void)chooseStayAwake:(id)sender {
    if (!number(state,@"sessionEditable")) return;
    NSString *mode = [stayAwakeModes() objectAtIndex:[staySegments selectedIndex]];
    NSString *duration = [stayAwakeDurations() objectAtIndex:[durationSegments selectedIndex]];
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"powerControls",@"kind",@"stayAwake",@"action",
        mode,@"mode",duration,@"duration",[state objectForKey:@"serial"],@"serial",nil]);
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
    if (sender == saver) {
        BOOL enabled = !(number(state,@"saverActive") || number(state,@"manualSaver"));
        sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"powerControls",@"kind",@"batterySaver",@"action",
            [NSNumber numberWithBool:enabled],@"enabled",[state objectForKey:@"serial"],@"serial",nil]);
        return;
    }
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
    if (sender == exact) [slider setIntValue:value]; else [exact setIntValue:value];
    LMSyncTextFieldEditor(exact);
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"powerControls",@"kind",@"brightness",@"action",
        [state objectForKey:@"device"],@"device",[state objectForKey:@"serial"],@"serial",
        [NSNumber numberWithInt:value],@"value",nil]);
}
- (void)sliderSettled:(LiveSlider *)sender {
    if (![exact currentEditor]) [exact setIntValue:[sender intValue]];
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
        top += LMSpace2+LMSpace3;
    } else {
        batteryBar = NSZeroRect;
        top += LMTypeHeadingHeight+LMSpace3;
    }
    ruleY = top;
    top += LMSpace3;
    [stayLabel setFrame:NSMakeRect(left,top,inner,LMTypeLabelHeight)];
    top += LMTypeLabelHeight+LMSpace1;
    for (PowerSegments *group in [NSArray arrayWithObjects:staySegments,durationSegments,nil]) {
        if ([group isHidden]) continue;
        [group setFrame:NSMakeRect(left-LMStrokeFocus,top,inner+2*LMStrokeFocus,LMSizeControl)];
        top += LMSizeControl+LMSpace2;
    }
    if (![stayDetail isHidden]) {
        [stayDetail setFrame:NSMakeRect(left,top,inner,LMTypeCaptionHeight)];
        top += LMTypeCaptionHeight+LMSpace2;
    }
    top += LMSpace1;
    if (modeSegments && ![modeSegments isHidden]) {
        [modeLabel setFrame:NSMakeRect(left,top,inner,LMTypeLabelHeight)];
        top += LMTypeLabelHeight+LMSpace1;
        [modeSegments setFrame:NSMakeRect(left-LMStrokeFocus,top,inner+2*LMStrokeFocus,LMSizeControl)];
        top += LMSizeControl+LMSpace3;
    }
    if (![saver isHidden]) {
        [saver setFrame:NSMakeRect(left-LMStrokeFocus,top,inner+2*LMStrokeFocus,LMSizeRow)];
        top += LMSizeRow+LMSpace3;
    }
    if (![label isHidden]) {
        [label setFrame:NSMakeRect(left,top,inner,LMTypeLabelHeight)];
        top += LMTypeLabelHeight+LMSpace1;
    }
    if (number(state,@"editable")) {
        [slider setFrame:NSMakeRect(left,top,inner-LMSpace10-LMSpace2,LMSizeControl)];
        [exact setFrame:NSMakeRect(left+inner-LMSpace10,top,LMSpace10,LMSizeControl)];
        top += LMSizeControl+LMSpace2;
    }
    [settings setFrame:NSMakeRect(left-LMStrokeFocus,top,inner+2*LMStrokeFocus,LMSizeRow)];
    card = NSMakeRect(x,y,w,top+LMSizeRow+LMSpace3-y);
}
- (void)resizeSubviewsWithOldSize:(NSSize)size { [self place]; }
- (void)updateStayAwake {
    BOOL editable = number(state,@"sessionEditable");
    NSString *mode = [state objectForKey:@"stayAwakeMode"], *detail = [state objectForKey:@"stayAwakeDetail"];
    NSUInteger chosen = [stayAwakeModes() indexOfObject:mode ?: @"off"];
    if (chosen == NSNotFound) chosen = 0;
    NSUInteger duration = [stayAwakeDurations() indexOfObject:[state objectForKey:@"stayAwakeDuration"] ?: @"1h"];
    [staySegments setSelectedIndex:chosen];
    if (duration != NSNotFound) [durationSegments setSelectedIndex:duration];
    [staySegments setHidden:!editable];
    [durationSegments setHidden:!editable || !chosen];
    [stayLabel setTextColor:LMColorInk()];
    [stayLabel setStringValue:editable ? @"Stay awake" :
        [NSString stringWithFormat:@"Stay awake · %@",[stayAwakeNames() objectAtIndex:chosen]]];
    if (![detail isKindOfClass:[NSString class]]) detail = @"";
    [stayDetail setTextColor:LMColorMuted()];
    [stayDetail setStringValue:detail];
    [stayDetail setToolTip:[detail length] ? detail : nil];
    [stayDetail setHidden:![detail length]];
}
- (void)update:(NSDictionary *)message {
    BOOL editable = number(message,@"editable"), hasBattery = number(message,@"hasBattery");
    [state release]; state = [message retain];
    LMPalette pal = LMPaletteCurrent();
    hasBatteryPercent = hasBattery && parseBatteryGauge(state, &batteryPercent, &batteryCharging);
    NSString *caption = [state objectForKey:@"source"] ?: @"";
    id watts = [state objectForKey:@"powerWatts"];
    if ([watts isKindOfClass:[NSNumber class]] && [watts doubleValue] > 0)
        caption = [caption stringByAppendingFormat:@" · %.1f W",[watts doubleValue]];
    [source setStringValue:caption]; [source setTextColor:LMColorMuted()];
    [self updateStayAwake];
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
            modeSegments = [[[PowerSegments alloc] initWithGroup:@"Power mode" labels:labels names:labels
                target:self action:@selector(chooseMode:)] autorelease];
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
    [saver setHidden:!hasBattery || hasModes];
    [saver setEnabled:number(state,@"sessionEditable")];
    [saver configure:@"Battery Saver" label:@"Battery Saver"
        selected:number(state,@"saverActive") || number(state,@"manualSaver") palette:pal];
    [label setTextColor:LMColorInk()];
    [exact setTextColor:LMColorInk()];
    [exact setBackgroundColor:LMColorSurfaceBg()];
    [settings configure:@"Power Settings…" label:@"Power Settings…" selected:NO palette:pal];
    [settings setOutlined:YES];
    int value = number(state,@"brightness");
    [label setStringValue:editable ? @"Display brightness (%)" : value ?
        [NSString stringWithFormat:@"Display brightness · %d%%",value] : @"Display brightness unavailable"];
    [label setHidden:!hasBattery && !editable && !value];
    [slider setHidden:!editable]; [exact setHidden:!editable];
    [slider setEnabled:editable]; [exact setEnabled:editable];
    [slider showLevel:value];
    if (![exact currentEditor]) [exact setIntValue:[slider intValue]];
    LMSyncTextFieldEditor(exact);
    [self place];
    // A row that just disappeared must not keep the keyboard.
    if ([self window] && ![[self stops] containsObject:[self focusedStop]])
        [[self window] makeFirstResponder:[[self stops] objectAtIndex:0]];
    [self setNeedsDisplay:YES];
}
- (NSArray *)stops {
    NSMutableArray *stops = [NSMutableArray array];
    for (PowerSegments *group in [NSArray arrayWithObjects:staySegments,durationSegments,modeSegments,nil])
        if (![group isHidden] && [group isEnabled]) [stops addObject:[group selectedButton]];
    if (![saver isHidden] && [saver isEnabled]) [stops addObject:saver];
    if (number(state,@"editable")) {
        [stops addObject:slider];
        [stops addObject:exact];
    }
    [stops addObject:settings];
    return stops;
}
- (id)focusedStop {
    id first = [[self window] firstResponder];
    return [first isKindOfClass:[NSText class]] && [(NSText *)first delegate] == (id)exact ? (id)exact : first;
}
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [[self window] setInitialFirstResponder:[[self stops] objectAtIndex:0]];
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
    id focused = [self focusedStop];
    if ((focused == settings || focused == saver) && (key == 13 || key == NSEnterCharacter)) {
        if (![event isARepeat]) {
            [focused acknowledgePress];
            [self activate:focused];
        }
        return YES;
    }
    if (key == '\t' || key == NSBackTabCharacter) {
        NSArray *stops = [self stops];
        NSUInteger cur = [stops indexOfObject:focused];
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
    NSRectFill(NSMakeRect(NSMinX([settings frame])+LMStrokeFocus,ruleY,NSWidth([settings frame])-2*LMStrokeFocus,LMStrokeRule));
}
- (void)dealloc { [modeTitles release]; [state release]; [super dealloc]; }
@end
