// SPDX-License-Identifier: GPL-2.0-or-later
// Compiled only by online-test delivery. No provider contract or transport
// is added to the installed application. The private hub supplies the
// frozen recipient list and reports acceptance for each address separately.
- (BOOL)offerFixtureUpdate:(NSDictionary *)reply {
    NSDictionary *saved=[reply objectForKey:@"fixtureSaved"];
    NSArray *guests=[[item row] objectForKey:@"fixtureGuests"];
    if (!item || deleting || readOnly || [item restricted] ||
        ![guests isKindOfClass:[NSArray class]] || [guests count]!=2 ||
        ![saved isKindOfClass:[NSDictionary class]] || ![[saved objectForKey:@"fixtureGuests"] isEqual:guests] ||
        ![[saved objectForKey:@"source"] isEqual:source->key] || ![[saved objectForKey:@"account"] isEqual:baseAccount] ||
        ![[saved objectForKey:@"id"] isEqual:[[item row] objectForKey:@"id"]] || ![[saved objectForKey:@"version"] length] ||
        [[saved objectForKey:@"restricted"] boolValue]) return NO;
    savedInvitation=[[AgendaItem onlineRow:saved calendar:source] retain];
    if (!savedInvitation) return NO;
    remainingGuests=[guests copy];
    guestResults=[NSMutableDictionary new];
    [window makeFirstResponder:nil];
    [window setTitle:@"Simulated invitation update"];
    [self setBusy:YES message:@"Event saved. Review the addresses before sending." failed:NO];
    [editorProgress setWorkingDelayed:NO];
    saving=NO;
    readOnly=YES;
    NSView *content=[window contentView];
    for (NSView *control in [content subviews])
        if (control!=messageLabel && control!=cancelButton && control!=saveButton) [control setHidden:YES];
    LMPalette pal=LMPaletteCurrent();
    [cancelButton configure:@"Close" label:@"Close" selected:NO palette:pal];
    [cancelButton setEnabled:YES];
    [cancelButton setFrame:NSMakeRect(18,366,90,30)];
    [saveButton setFrame:NSMakeRect(256,366,194,30)];
    [saveButton configure:@"Send Update to 2" label:@"Send Update to 2" selected:NO palette:pal];
    [saveButton setAction:@selector(sendFixtureUpdate:)];
    [saveButton setKeyEquivalent:@""];
    [saveButton setEnabled:YES];
    [messageLabel setFrame:NSMakeRect(20,302,430,48)];
    NSArray *lines=[NSArray arrayWithObjects:[savedInvitation summary],
        [NSString stringWithFormat:@"Saved in %@ · %@",source->name,baseAccount],
        @"Guest updates · Simulation", [guests firstObject],[guests lastObject],@"Device reminders unchanged",nil];
    CGFloat origins[]={18,48,106,151,193,252};
    for (NSUInteger i=0;i<[lines count];i++) {
        NSTextField *label=[self labelAt:NSMakeRect(20,origins[i],430,28) text:[lines objectAtIndex:i]
            align:NSLeftTextAlignment bold:(i==0 || i==2)];
        [label setTextColor:LMColorInk()];
        [content addSubview:label];
        if (i==3 || i==4) guestLabels[i-3]=label;
    }
    [window makeFirstResponder:cancelButton];
    CalendarLog(@"Fixture saved, awaiting explicit guest confirmation");
    return YES;
}

- (void)sendFixtureUpdate:(id)sender {
    if (!savedInvitation || saving || ![remainingGuests count]) return;
    AgendaAccounts *accounts=[surface accounts];
    BOOL valid=[[accounts calendars] containsObject:source] && [source writable] && [baseAccount isEqual:source->account];
    BOOL found=NO;
    for (NSArray *rows in [source->byDay allValues]) for (AgendaItem *current in rows)
        if ([current isEqual:savedInvitation]) {
            found=[current editable] && [[[current row] objectForKey:@"version"] isEqual:[[savedInvitation row] objectForKey:@"version"]] &&
                [[[current row] objectForKey:@"fixtureGuests"] isEqual:[[savedInvitation row] objectForKey:@"fixtureGuests"]];
        }
    if (!valid || !found || source->error) {
        [messageLabel setStringValue:@"Saved. Reopen the event to check the account and version before sending."];
        return;
    }
    saving=YES;
    [saveButton setEnabled:NO]; [cancelButton setEnabled:NO];
    [messageLabel setStringValue:@"Event saved. Waiting for guest results…"];
    [accounts writeCalendar:source action:@"fixtureUpdate" item:savedInvitation values:remainingGuests target:self selector:@selector(fixtureResults:)];
}

- (void)fixtureResults:(NSDictionary *)reply {
    NSDictionary *results=[reply objectForKey:@"fixtureResults"];
    if (![results isKindOfClass:[NSDictionary class]] || [reply objectForKey:@"error"]) results=nil;
    NSMutableArray *failed=[NSMutableArray array];
    for (NSString *address in remainingGuests) {
        id state=[results objectForKey:address];
        if ([state isEqual:@"rejected"]) [failed addObject:address];
        [guestResults setObject:[state isEqual:@"accepted"]?@"Accepted":[state isEqual:@"rejected"]?@"Rejected · Try again":@"Unknown" forKey:address];
    }
    NSArray *all=[[savedInvitation row] objectForKey:@"fixtureGuests"];
    for (NSUInteger i=0;i<[all count];i++) {
        NSString *address=[all objectAtIndex:i];
        [guestLabels[i] setStringValue:[NSString stringWithFormat:@"%@     %@",address,[guestResults objectForKey:address]]];
    }
    [remainingGuests release]; remainingGuests=[failed copy];
    saving=NO;
    [cancelButton setEnabled:YES]; [saveButton setHidden:![failed count]];
    [saveButton setTitle:@"Retry Failed"]; [saveButton setEnabled:[failed count]>0];
    BOOL unknown=[[guestResults allValues] containsObject:@"Unknown"];
    [messageLabel setStringValue:unknown?@"Saved. Check unknown results with the provider before sending again.":
        [failed count]?@"Saved. Retry includes only the rejected address.":@"Saved. The simulated provider accepted both updates."];
    CalendarLog(@"Fixture results %@ · %@, %lu retryable",[guestResults objectForKey:[all firstObject]],
        [guestResults objectForKey:[all lastObject]],(unsigned long)[failed count]);
}
