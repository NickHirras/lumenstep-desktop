// SPDX-License-Identifier: GPL-2.0-or-later
// The same keys drive sorting, drawing, hit testing and accessible descriptions.
- (void)layoutList
{
    CGFloat width = [self bodyWidth];
    NSDictionary *sizes = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithInt:112],@"kind",[NSNumber numberWithInt:showTime ? 180 : 144],@"modified",
        [NSNumber numberWithInt:80],@"size",[NSNumber numberWithInt:132],@"permissions",
        [NSNumber numberWithInt:88],@"owner",[NSNumber numberWithInt:88],@"group",nil];
    [listColumns layoutWidth:width-LMSizeTarget preferred:sizes minimumPinned:184];
}

- (void)loadList:(NSDictionary *)saved
{
    [listColumns release];
    listColumns = [[LMTableColumns alloc] initWithKeys:listKeys()
        defaults:[listKeys() subarrayWithRange:NSMakeRange(0,3)] saved:saved];
    showTime = [[saved objectForKey:@"time"] respondsToSelector:@selector(boolValue)] &&
        [[saved objectForKey:@"time"] boolValue];
}

- (void)columnsChanged:(NSNotification *)note
{
    if ([note object] == self) return;
    [self loadList:[note userInfo]];
    [self layoutList];
    [self collectionChanged];
}

- (void)saveList
{
    NSMutableDictionary *state = [NSMutableDictionary dictionaryWithDictionary:[listColumns snapshot]];
    [state setObject:[NSNumber numberWithBool:showTime] forKey:@"time"];
    NSUserDefaults *prefs = [NSUserDefaults standardUserDefaults];
    if ([self shouldPersist]) {
        [prefs setObject:state forKey:@"LumenFilesListColumns"];
        [prefs synchronize];
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:@"FilesListChanged" object:self userInfo:state];
    [self collectionChanged];
}

- (void)changeColumn:(NSMenuItem *)sender
{
    [[self window] makeFirstResponder:self];
    NSString *key = [sender representedObject];
    switch ([sender tag]) {
        case 0: [listColumns toggle:key]; break;
        case 1:
            showTime = !showTime;
            if (![[listColumns visibleKeys] containsObject:@"modified"]) [listColumns toggle:@"modified"];
            [listColumns setWidth:0 forKey:@"modified"];
            break;
        case 2: [self loadList:nil]; break;
        case 3: case 4: [listColumns move:key by:[sender tag] == 3 ? -1 : 1]; break;
        case 5: case 6:
            [listColumns setWidth:[listColumns columnWidth:key]+([sender tag] == 5 ? -LMSizeTarget : LMSizeTarget) forKey:key];
            break;
        case 7: case 8:
            [listColumns scrollBy:([sender tag] == 7 ? -1 : 1)*MAX(LMSizeTarget,[self bodyWidth]-[listColumns pinnedWidth]-2*LMSizeTarget)];
            [self setNeedsDisplay:YES];
            return;
    }
    [self layoutList];
    if (key) [listColumns reveal:key];
    if (![[listColumns visibleKeys] containsObject:[listKeys() objectAtIndex:[self activeTab]->sortKey]])
        [self applySortKey:SortByName toggleIfSame:NO];
    [self saveList];
    LMAnnounce(self,[NSString stringWithFormat:@"Columns: %@",[[listColumns visibleKeys] componentsJoinedByString:@", "]]);
}

- (NSMenu *)listMenuFor:(NSString *)key
{
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"List Columns"] autorelease];
    [menu setAutoenablesItems:NO];
    NSArray *order = [listColumns visibleKeys];
    for (NSString *field in listKeys()) {
        if ([field isEqual:@"name"]) continue;
        id item = [menu addItemWithTitle:listTitle(field) action:@selector(changeColumn:) keyEquivalent:@""];
        [item setTarget:self]; [item setRepresentedObject:field]; [item setTag:0];
        [item setState:[order containsObject:field] ? NSOnState : NSOffState];
    }
    id time = [menu addItemWithTitle:@"Include Time" action:@selector(changeColumn:) keyEquivalent:@""];
    [time setTarget:self]; [time setTag:1]; [time setRepresentedObject:@"modified"];
    [time setState:showTime && [order containsObject:@"modified"] ? NSOnState : NSOffState];
    [menu addItem:[NSMenuItem separatorItem]];
    NSMenu *sort = [[[NSMenu alloc] initWithTitle:@"Sort By"] autorelease];
    [[menu addItemWithTitle:@"Sort By" action:NULL keyEquivalent:@""] setSubmenu:sort];
    for (NSString *field in order) {
        id item = [sort addItemWithTitle:listTitle(field) action:@selector(setSortMode:) keyEquivalent:@""];
        [item setTarget:self]; [item setTag:[listKeys() indexOfObject:field]];
        [item setState:[item tag] == [self activeTab]->sortKey ? NSOnState : NSOffState];
    }
    NSInteger i = [order indexOfObject:key];
    if (i != NSNotFound && [order count] > 1) {
        NSInteger tag = 3;
        for (NSString *format in [NSArray arrayWithObjects:@"Move %@ Left",@"Move %@ Right",@"Narrow %@",@"Widen %@",nil]) {
            if (i || tag > 4) {
                NSString *title = [NSString stringWithFormat:format,listTitle(key)];
                id item = [menu addItemWithTitle:title action:@selector(changeColumn:) keyEquivalent:@""];
                [item setTarget:self]; [item setTag:tag]; [item setRepresentedObject:key];
                [item setEnabled:!((tag == 3 && i <= 1) || (tag == 4 && i+1 == [order count]))];
            }
            tag++;
        }
    }
    if ([listColumns limit] > 0) {
        for (NSInteger tag=7; tag<=8; tag++) {
            id item = [menu addItemWithTitle:tag==7 ? @"Scroll Left" : @"Scroll Right" action:@selector(changeColumn:) keyEquivalent:@""];
            [item setTarget:self]; [item setTag:tag];
            [item setEnabled:tag==7 ? [listColumns offset]>0 : [listColumns offset]<[listColumns limit]];
        }
    }
    [menu addItem:[NSMenuItem separatorItem]];
    id reset = [menu addItemWithTitle:@"Restore Default Columns" action:@selector(changeColumn:) keyEquivalent:@""];
    [reset setTarget:self]; [reset setTag:2];
    return menu;
}

- (void)chooseColumns:(id)sender
{
    if ([self inRecents]) return;
    if (sender != columnButton) [columnButton acknowledgePress];
    if ([self activeTab]->viewMode != ViewList) [self switchViewMode:ViewList];
    [self layoutList];
    [columnButton showMenu:[self listMenuFor:[listKeys() objectAtIndex:[self activeTab]->sortKey]]];
}

- (NSString *)listKeyAt:(CGFloat)x
{
    x -= [self contentStartX];
    if (x < [listColumns pinnedWidth]) return @"name";
    for (NSString *key in [listColumns visibleKeys])
        if (x < [listColumns originForKey:key]+[listColumns columnWidth:key]) return key;
    return nil;
}

- (void)drawListFields:(FSNode *)node at:(CGFloat)y keys:(NSArray *)order
{
    LMPalette p = LMPaletteCurrent();
    CGFloat x = [self contentStartX], pin = [listColumns pinnedWidth];
    NSString *sorted = [listKeys() objectAtIndex:[self activeTab]->sortKey];
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(NSMakeRect(x+pin,y,MAX(0,[self bodyWidth]-pin-LMSizeTarget),LMSizeTarget));
    // The file being opened says so on its own row, in its first column.
    BOOL opens = node && openingShown && [self isOpeningPath:[node path]];
    for (NSString *key in order) {
        if ([key isEqual:@"name"]) continue;
        CGFloat left = x+[listColumns originForKey:key], width = [listColumns columnWidth:key];
        if (MIN(left+width,x+[self bodyWidth]-LMSizeTarget)-MAX(left,x+pin) <= LMSizeTarget) continue;
        if (node) {
            NSString *value = opens ? @"Opening…" : listValue(node,[listKeys() indexOfObject:key],showTime);
            LMDrawLabel(value, NSMakeRect(left+9, y+12, width-16, 18),
                        LMFont(LMTypeCaptionSize, opens), LMRawColor(opens ? p.accentText : p.mutedStrong));
            opens = NO;
        } else {
            BOOL active = [key isEqual:sorted];
            [LMRawColor(p.border) setFill];
            NSRectFill(NSMakeRect(left, y+10, LMStrokeRule, 14));
            LMDrawLabel(listTitle(key), NSMakeRect(left+9, y+10, width-(active ? 26 : 14), 17),
                        LMFont(11, YES), LMRawColor(active ? p.ink : p.mutedStrong));
            if (active) [self drawSortIndicatorAtX:left+width-14 y:y+13 ascending:[self activeTab]->sortAscending];
        }
    }
    [NSGraphicsContext restoreGraphicsState];
}
