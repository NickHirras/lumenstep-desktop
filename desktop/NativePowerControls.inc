// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenBar.inc"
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
    NSTextField *source, *summary, *label;
    LMTransportSlider *slider;
    LMBarField *exact;
    NSButton *settings;
    NSRect card;
}
- (id)initWithPowerOwner:(PowerControls *)controls;
- (void)update:(NSDictionary *)message;
@end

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
    label = [self caption:LMTypeLabelSize bold:NO];
    slider = [[[LMTransportSlider alloc] initWithFrame:NSZeroRect] autorelease];
    [slider setMinValue:1]; [slider setMaxValue:100]; [slider setContinuous:NO];
    exact = [[[LMBarField alloc] initWithFrame:NSZeroRect] autorelease];
    [exact setAlignment:NSCenterTextAlignment];
    settings = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [settings setTitle:@"Power Settings…"];
    for (NSControl *control in [NSArray arrayWithObjects:slider,exact,settings,nil]) {
        [self addSubview:control]; [control setTarget:self];
        [control setAction:@selector(activate:)];
        if (control != settings) [control setToolTip:@"Display brightness, percent, 1 to 100"];
    }
    return self;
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
            return;
        }
    }
    [label setStringValue:@"Display brightness (%)"];
    [slider setIntValue:value]; [exact setIntValue:value];
    sendEvent([NSDictionary dictionaryWithObjectsAndKeys:@"powerControls",@"kind",@"brightness",@"action",
        [state objectForKey:@"device"],@"device",[state objectForKey:@"serial"],@"serial",
        [NSNumber numberWithInt:value],@"value",nil]);
}
- (void)place {
    CGFloat w = MIN(LMSizePopover, NSWidth([self bounds])-2*LMSpace2);
    if (w <= 0) return;
    CGFloat x = MAX(LMSpace2, MIN(number(state,@"x")-w/2,NSWidth([self bounds])-w-LMSpace2));
    CGFloat y = LMSizePanel+LMSpace1;
    CGFloat left = x+LMSpace4, inner = w-2*LMSpace4;
    CGFloat top = y+LMSpace3;
    [source setFrame:NSMakeRect(left,top,inner,LMTypeLabelHeight)];
    top += LMTypeLabelHeight;
    [summary setFrame:NSMakeRect(left,top,inner,LMTypeHeadingHeight)];
    top += LMTypeHeadingHeight+LMSpace4;
    [label setFrame:NSMakeRect(left,top,inner,LMTypeLabelHeight)];
    top += LMTypeLabelHeight+LMSpace1;
    if (number(state,@"editable")) {
        [slider setFrame:NSMakeRect(left,top,inner-LMSpace10-LMSpace2,LMSizeControl)];
        [exact setFrame:NSMakeRect(left+inner-LMSpace10,top,LMSpace10,LMSizeControl)];
        top += LMSizeControl+LMSpace2;
    }
    [settings setFrame:NSMakeRect(left,top,inner,LMSizeControl)];
    card = NSMakeRect(x,y,w,top+LMSizeControl+LMSpace3-y);
}
- (void)resizeSubviewsWithOldSize:(NSSize)size { [self place]; }
- (void)update:(NSDictionary *)message {
    BOOL editable = number(message,@"editable");
    BOOL changed = ![[state objectForKey:@"device"] isEqual:[message objectForKey:@"device"]]
        || editable != number(state,@"editable");
    [state release]; state = [message retain];
    [source setStringValue:[state objectForKey:@"source"]]; [source setTextColor:LMColorMuted()];
    [summary setStringValue:[state objectForKey:@"summary"]]; [summary setTextColor:LMColorInk()];
    [summary setFont:LMFont([[summary stringValue] length]>27 ? LMTypeLabelSize : LMTypeHeadingSize,YES)];
    [label setTextColor:LMColorInk()];
    int value = number(state,@"brightness");
    [label setStringValue:editable ? @"Display brightness (%)" : value ?
        [NSString stringWithFormat:@"Display brightness · %d%%",value] : @"Display brightness unavailable"];
    [slider setHidden:!editable]; [exact setHidden:!editable];
    [slider setEnabled:editable]; [exact setEnabled:editable];
    [slider setIntValue:value];
    if (changed) [[self window] makeFirstResponder:editable ? (NSView *)slider : settings];
    if (![exact currentEditor]) [exact setIntValue:value];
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
        if (![event isARepeat]) [self activate:settings];
        return YES;
    }
    if (key == '\t' || key == NSBackTabCharacter) {
        id first = [[self window] firstResponder];
        int index = first == slider ? 0 : first == settings ? 2 : 1;
        index = (index+(([event modifierFlags] & NSShiftKeyMask) || key == NSBackTabCharacter ? 2 : 1))%3;
        if (!number(state,@"editable")) index = 2;
        if (index == 1) [exact selectText:self];
        else [[self window] makeFirstResponder:index ? (NSView *)settings : slider];
        [self setNeedsDisplay:YES];
        return YES;
    }
    return NO;
}
- (void)drawRect:(NSRect)dirty {
    NSRectFillUsingOperation(dirty,NSCompositeClear);
    [LMColorBorder() setFill];
    [[NSBezierPath bezierPathWithRoundedRect:card xRadius:LMRadiusOverlay yRadius:LMRadiusOverlay] fill];
    [LMColorWindowBg() setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(card,LMStrokeRule,LMStrokeRule)
        xRadius:LMRadiusOverlay yRadius:LMRadiusOverlay] fill];
    [LMColorBorder() setFill];
    NSRectFill(NSMakeRect(NSMinX([label frame]),NSMinY([label frame])-LMSpace2,NSWidth([label frame]),LMStrokeRule));
}
- (void)dealloc { [state release]; [super dealloc]; }
@end
