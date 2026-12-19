// SPDX-License-Identifier: GPL-2.0-or-later
// The editor owns typed values. Neither leaving a field nor opening the
// picker is permission to normalize an invalid time or commit the event.
- (NSTimeZone *)zone {
    return [NSTimeZone timeZoneWithName:[zonePop titleOfSelectedItem]]?:[NSTimeZone localTimeZone];
}
- (void)chooseDay:(NSButton *)sender {
    if (readOnly || saving) return;
    dateTarget=[sender tag]?endDayField:startDayField;
    LMDatePicker *picker=[[[LMDatePicker alloc] init] autorelease];
    [picker openFrom:sender day:LMParseCivilDay([dateTarget stringValue]) target:self action:@selector(dayPicked:)];
}
- (void)dayPicked:(LMDatePicker *)picker {
    [dateTarget setStringValue:isoDay([picker civilDay])];
    if (dateTarget==startDayField) [self startChanged:nil];
    else [self endChanged:nil];
    [self markDraftDirty];
}
- (NSArray *)matches:(BOOL)start {
    NSTextField *field=start?startDayField:endDayField;
    NSInteger h=[[(start?startHour:endHour) selectedItem] tag]%12;
    NSInteger m=[[(start?startMinute:endMinute) selectedItem] tag];
    if ([[(start?startPeriod:endPeriod) selectedItem] tag]) h+=12;
    return LMWallTimes(LMParseCivilDay([field stringValue]),h,m,[self zone]);
}
- (void)refreshOffsets:(BOOL)start preserving:(NSDate *)date {
    NSPopUpButton *choice=start?startFold:endFold;
    NSArray *times=[allDayButton state]==NSOnState?nil:[self matches:start];
    [choice removeAllItems];
    [choice setHidden:[times count]<2];
    if ([times count]<2) return;
    [choice addItemWithTitle:start?@"Start offset…":@"End offset…"];
    for (NSCalendarDate *candidate in times) {
        [choice addItemWithTitle:LMUTCOffset(candidate)];
        if (date && [candidate isEqual:date]) [choice selectItemAtIndex:[choice numberOfItems]-1];
    }
    [choice setEnabled:!readOnly && !saving];
    refreshPopUpChevron(choice);
}
- (NSCalendarDate *)resolveStart:(BOOL)start {
    NSTextField *field=start?startDayField:endDayField;
    NSCalendarDate *day=LMParseCivilDay([field stringValue]);
    if (!day || [day yearOfCommonEra]<1900 || [day yearOfCommonEra]>2200) return nil;
    if ([allDayButton state]==NSOnState) return midnight(day);
    NSArray *times=[self matches:start];
    if ([times count]==1) return [times firstObject];
    NSInteger i=[(start?startFold:endFold) indexOfSelectedItem]-1;
    return i>=0 && i<(NSInteger)[times count]?[times objectAtIndex:i]:nil;
}
- (NSString *)timeProblem:(BOOL)start {
    NSTextField *field=start?startDayField:endDayField;
    NSString *label=start?@"Start":@"End";
    [window makeFirstResponder:field];
    NSCalendarDate *day=LMParseCivilDay([field stringValue]);
    if (!day || [day yearOfCommonEra]<1900 || [day yearOfCommonEra]>2200 || [allDayButton state]==NSOnState)
        return [NSString stringWithFormat:@"%@ date must be in 1900–2200. Try 2026-12-14.",label];
    if ([[self matches:start] count]==2) {
        [window makeFirstResponder:start?startFold:endFold];
        return [NSString stringWithFormat:@"%@ time occurs twice. Choose its UTC offset.",label];
    }
    return [NSString stringWithFormat:@"%@ time doesn’t exist in %@. Choose a time outside the clock change.",label,[[self zone] name]];
}
- (void)zoneChanged:(id)sender {
    [self refreshOffsets:YES preserving:nil];
    [self refreshOffsets:NO preserving:nil];
    [lastStart release]; lastStart=[[self resolveStart:YES] retain];
    [self markDraftDirty];
}
- (void)installDateControls:(NSView *)content {
    LMPalette pal=LMPaletteCurrent();
    for (int i=0;i<2;i++) {
        NSString *tip=i?@"Choose end date":@"Choose start date";
        LMBarButton *pick=[[[LMBarButton alloc] initWithFrame:NSMakeRect(422,125+36*i,LMSizeControl,LMSizeControl)] autorelease];
        [pick setOutlined:YES];
        [pick configure:tip label:@"…" selected:NO palette:pal];
        [pick setTag:i];
        [pick setToolTip:tip];
        [pick setTarget:self]; [pick setAction:@selector(chooseDay:)];
        [pick setEnabled:!readOnly]; [content addSubview:pick];
        [chrome addObject:pick];
    }
    NSTextField *label=[self labelAt:NSMakeRect(8,242,82,20) text:@"Time zone" align:NSRightTextAlignment bold:YES];
    [content addSubview:label]; [labels addObject:label];
    zonePop=[self popupAt:NSMakeRect(98,238,318,28) action:@selector(zoneChanged:)];
    NSString *local=[[NSTimeZone localTimeZone] name];
    [zonePop addItemWithTitle:local];
    for (NSString *name in [[NSTimeZone knownTimeZoneNames] sortedArrayUsingSelector:@selector(compare:)])
        if (![name isEqual:local]) [zonePop addItemWithTitle:name];
    [zonePop setToolTip:@"Time zone"];
    [content addSubview:zonePop];
    startFold=[self popupAt:NSMakeRect(98,273,154,28) action:@selector(startChanged:)];
    endFold=[self popupAt:NSMakeRect(262,273,154,28) action:@selector(endChanged:)];
    [startFold setToolTip:@"Start UTC offset"]; [endFold setToolTip:@"End UTC offset"];
    [content addSubview:startFold]; [content addSubview:endFold];
}
