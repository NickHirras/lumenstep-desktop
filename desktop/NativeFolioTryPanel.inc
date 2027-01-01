// SPDX-License-Identifier: GPL-2.0-or-later
@interface FolioTryPanel : NSPanel {
    LMBarButton *returnButton;
    LMBarButton *saveButton;
}
- (instancetype)initWithTarget:(id)target scale:(CGFloat)scale;
- (void)refreshFolioAppearance;
@end

@implementation FolioTryPanel
- (instancetype)initWithTarget:(id)target scale:(CGFloat)scale {
    CGFloat inset=LMSpace4*scale, gap=LMSpace2*scale;
    CGFloat height=ceil(LMSizeControl*scale), fontSize=LMTypeActionSize*scale;
    CGFloat backWidth=ceil(LMStableTextWidth(@"Return to Studio",fontSize,LMTypeMediumWeight)+2*LMSizeButtonPad*scale);
    CGFloat saveWidth=ceil(LMStableTextWidth(@"Save & Apply",fontSize,LMTypeMediumWeight)+2*LMSizeButtonPad*scale);
    NSRect rect=NSMakeRect(0,0,2*inset+backWidth+gap+saveWidth,2*inset+height+ceil(3*fontSize));
    self=[super initWithContentRect:rect styleMask:NSTitledWindowMask|NSClosableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    if (!self) return nil;
    [self setTitle:@"Try on Desktop"];
    [self setReleasedWhenClosed:NO];
    [self setFloatingPanel:YES];
    [self setHidesOnDeactivate:NO];
    [self setContentMinSize:rect.size];
    [self setContentMaxSize:rect.size];

    NSView *content=[self contentView];
    returnButton=[[[LMBarButton alloc] initWithFrame:NSMakeRect(inset,inset,backWidth,height)] autorelease];
    [returnButton setFont:LMFont(fontSize,NO)];
    [returnButton setTarget:target];
    [returnButton setAction:@selector(returnFromFolioTry:)];
    [content addSubview:returnButton];

    saveButton=[[[LMBarButton alloc] initWithFrame:NSMakeRect(inset+backWidth+gap,inset,saveWidth,height)] autorelease];
    [saveButton setFont:LMFont(fontSize,NO)];
    [saveButton setTarget:target];
    [saveButton setAction:@selector(saveFromFolioTry:)];
    [saveButton setPrimary:YES];
    [saveButton setAutoresizingMask:NSViewMinXMargin];
    [content addSubview:saveButton];

    [returnButton setNextKeyView:saveButton];
    [saveButton setNextKeyView:returnButton];
    [self setInitialFirstResponder:returnButton];
    [self refreshFolioAppearance];
    return self;
}
- (void)refreshFolioAppearance {
    LMPalette palette=LMPaletteCurrent();
    [returnButton configure:@"Return to Studio" label:@"Return to Studio" selected:NO palette:palette];
    [saveButton configure:@"Save & Apply" label:@"Save & Apply" selected:NO palette:palette];
}
- (void)sendEvent:(NSEvent *)event {
    if ([event type]==NSKeyDown && [[event charactersIgnoringModifiers] isEqual:@"\033"]) {
        if (![event isARepeat]) [returnButton performClick:nil];
        return;
    }
    [super sendEvent:event];
}
- (void)performClose:(id)sender { [returnButton performClick:sender]; }
@end
