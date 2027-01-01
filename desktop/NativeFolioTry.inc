// SPDX-License-Identifier: GPL-2.0-or-later
- (BOOL)folioTryIsActive { return [field(state,@"folioTrying") boolValue]; }

- (void)returnFromFolioTry:(id)sender {
    if ([self folioTryIsActive]) [self send:@"folio.return" value:@""];
}

- (void)saveFromFolioTry:(id)sender {
    if ([self folioTryIsActive]) [self folioAction:@"folio.save" control:nil];
}

- (void)raiseFolioTry {
    [[self window] orderOut:nil];
    [folioTryPanel makeKeyAndOrderFront:nil];
}

- (void)syncFolioTry {
    if (![self folioTryIsActive]) {
        if (folioTryPanel) {
            [folioTryPanel orderOut:nil];
            [folioTryPanel autorelease];
            folioTryPanel=nil;
            folioTryMessage=nil;
            [[self window] makeKeyAndOrderFront:nil];
        }
        return;
    }

    BOOL entering=folioTryPanel==nil;
    if (entering) {
        folioTryPanel=[[FolioTryPanel alloc] initWithTarget:self scale:scale];
        NSView *panelContent=[folioTryPanel contentView];
        NSRect bounds=[panelContent bounds];
        CGFloat inset=LMSpace4*scale, labelBottom=inset+ceil(LMSizeControl*scale)+LMSpace1*scale;
        folioTryMessage=[[[LMPreferenceLabel alloc] initWithFrame:NSMakeRect(inset,labelBottom,
            NSWidth(bounds)-2*inset,NSHeight(bounds)-inset-labelBottom)] autorelease];
        [folioTryMessage setEditable:NO];
        [folioTryMessage setSelectable:NO];
        [folioTryMessage setBordered:NO];
        [folioTryMessage setDrawsBackground:NO];
        [folioTryMessage setFont:LMFont(LMTypeLabelSize*scale,NO)];
        [[folioTryMessage cell] setWraps:YES];
        [folioTryMessage setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
        [panelContent addSubview:folioTryMessage];
        [folioTryPanel center];
    }

    [(FolioTryPanel *)folioTryPanel refreshFolioAppearance];
    [folioTryMessage setTextColor:LMRawColor(LMPaletteCurrent().ink)];
    NSString *message=text(state,@"folioMessage");
    [folioTryMessage setStringValue:[message length] ? message : @"Press Escape to return."];
    if (entering) [self raiseFolioTry];
}
