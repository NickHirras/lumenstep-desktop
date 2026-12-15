// SPDX-License-Identifier: GPL-2.0-or-later
// The Cocoa preferences nib uses an NSDecimalNumberHandler decoder
// unavailable in GNUstep Base. Expose the supported defaults directly.
- (void)loadWindow {
    NSPanel *panel=[[[NSPanel alloc] initWithContentRect:NSMakeRect(0,0,396,245)
        styleMask:NSTitledWindowMask|NSClosableWindowMask backing:NSBackingStoreBuffered defer:NO] autorelease];
    [panel setTitle:@"TextEdit Preferences"];
    NSArray *names=[NSArray arrayWithObjects:@"Start new documents in rich text",@"Show the ruler in rich text documents",@"Use smart copy and paste",@"Show page breaks",nil];
    NSArray *keys=[NSArray arrayWithObjects:RichText,ShowRuler,SmartCopyPaste,ShowPageBreaks,nil];
    for (NSInteger i=0;i<[keys count];i++) {
        NSButton *b=[[[NSButton alloc] initWithFrame:NSMakeRect(26,152-39*i,350,30)] autorelease];
        [b setButtonType:NSSwitchButton]; [b setFont:[NSFont fontWithName:@"Inter-Regular" size:15]];
        [b setTitle:[names objectAtIndex:i]]; [b setState:[[NSUserDefaults standardUserDefaults] boolForKey:[keys objectAtIndex:i]]];
        [b setTarget:self]; [b setAction:@selector(lumenSetOption:)];
        [b setIdentifier:[keys objectAtIndex:i]];
        [[panel contentView] addSubview:b];
    }
    NSTextField *title=[[[NSTextField alloc] initWithFrame:NSMakeRect(23,194,348,29)] autorelease];
    [title setBezeled:NO]; [title setDrawsBackground:NO]; [title setEditable:NO]; [title setSelectable:NO];
    [title setFont:[NSFont fontWithName:@"Inter-SemiBold" size:18]];
    [title setStringValue:@"New documents"]; [[panel contentView] addSubview:title];
    [panel center]; [self setWindow:panel];
}
- (void)lumenSetOption:(NSButton *)sender {
    [[NSUserDefaults standardUserDefaults] setBool:[sender state] forKey:[sender identifier]];
}
