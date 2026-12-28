// SPDX-License-Identifier: GPL-2.0-or-later
// One focus order for keyboard and AT-SPI. The selected day is the entry
// point to its agenda, including events collapsed into an overflow badge.
- (NSArray *)filters {
    if (!side) return [NSArray array];
    return [[self localCalendars] arrayByAddingObjectsFromArray:[accounts calendars]?:[NSArray array]];
}

- (void)focusFilter:(NSInteger)index {
    NSArray *filters=[self filters];
    filterIndex=MIN((NSInteger)[filters count]-1,MAX(0,index));
    agendaFocus=NO;
    if (filterIndex>=0) {
        AgendaCalendar *calendar=[filters objectAtIndex:filterIndex];
        for (NSDictionary *row in [self calendarRows:NULL]) {
            AgendaCalendar *candidate=[row objectForKey:@"calendar"];
            if (candidate && [candidate->key isEqual:calendar->key])
                [[sidebarScroll documentView] scrollRectToVisible:NSMakeRect(0,[[row objectForKey:@"y"] doubleValue]-62,1,LMSizeRow)];
        }
    }
    [[sidebarScroll documentView] setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
}

- (void)enterAgenda:(NSInteger)index {
    NSArray *events=[self eventsOn:selectedDay];
    if (![events count]) return;
    filterIndex=-1;
    agendaFocus=YES;
    index=MAX(0,MIN(index,(NSInteger)[events count]-1));
    [self selectDay:selectedDay event:[events objectAtIndex:index]];
    [self scrollTimelineToSensibleHour];
}

- (NSString *)accessibilityLabel {
    if ([self activeReminder]) return [NSString stringWithFormat:@"%@. %lu due. S to snooze five minutes, Escape to dismiss.",
        reminderText([self activeReminder]),(unsigned long)[[reminders waiting] count]];
    if (remindersOpen && [selectedEvent event]) return [NSString stringWithFormat:
        @"Reminder for %@. 1 none, 2 at start, 3 ten minutes, 4 fifteen minutes, 5 thirty minutes, 6 one hour before. C for custom.",
        [selectedEvent summary]];
    BOOL failed, retry;
    NSString *message=[self bannerMessage:&failed retry:&retry];
    return message?[NSString stringWithFormat:@"Calendar and agenda. %@%@",message,retry?@" F5 to retry.":@""]:@"Calendar and agenda";
}
- (BOOL)lumenAccessibilityAllowsMultipleSelection { return NO; }
- (NSArray *)lumenAccessibilityItemIDs {
    if (!selectedDay) return [NSArray array];
    NSMutableArray *keys=[NSMutableArray arrayWithObject:isoDay(selectedDay)];
    for (AgendaItem *ev in [self eventsOn:selectedDay]) [keys addObject:[ev itemKey]];
    for (AgendaCalendar *c in [self filters]) [keys addObject:[@"filter:" stringByAppendingString:c->key]];
    return keys;
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    NSArray *events=[self eventsOn:selectedDay];
    if (!i) return [NSString stringWithFormat:@"%@, %lu events",format(selectedDay,@"%A, %B %e, %Y"),(unsigned long)[events count]];
    if (i<=[events count]) {
        AgendaItem *ev=[events objectAtIndex:i-1];
        return [NSString stringWithFormat:@"%@, %@, %@, %@%@, %@",[ev summary],eventTimeRange(ev),
            [ev calendarName],[ev isOnline]?[ev accountName]:@"On this device",[ev editable]?@"":@", read only",
            reminderSummary(ev)?:@"No local reminder"];
    }
    i-=[events count]+1;
    NSArray *filters=[self filters];
    if (i>=[filters count]) return nil;
    AgendaCalendar *c=[filters objectAtIndex:i];
    return [NSString stringWithFormat:@"%@, %@, %@",c->name,c->account?:@"On this computer",[c visible]?@"Shown":@"Hidden"];
}
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)i {
    BOOL rtl=LMViewIsRTL(self);
    if (!i) {
        NSRect status=NSMakeRect(compact?0:side,[self statusY],compact?side:NSWidth([self bounds])-side,LMSizeRow);
        return LMLogicalRect([self bounds],status,rtl && !compact);
    }
    CGFloat y=[self agendaListTop],h=0;
    for (AgendaItem *ev in [self eventsOn:selectedDay]) {
        h=[self agendaRowHeight:ev];
        if (!--i) break;
        y+=h;
    }
    if (i) for (NSDictionary *row in [self calendarRows:NULL]) {
        if ([row objectForKey:@"calendar"] && !--i) {
            y=[[row objectForKey:@"y"] doubleValue]; h=[[row objectForKey:@"h"] doubleValue]; break;
        }
    }
    if (i) return NSZeroRect;
    NSRect frame=[self convertRect:NSMakeRect(0,y-62,side,h) fromView:[sidebarScroll documentView]];
    return NSIntersectionRect(frame,[sidebarScroll frame]);
}
- (NSUInteger)lumenAccessibilityFocusIndex {
    NSArray *events=[self eventsOn:selectedDay];
    if (filterIndex>=0 && filterIndex<(NSInteger)[[self filters] count]) return [events count]+1+filterIndex;
    NSUInteger index=selectedEvent?[events indexOfObject:selectedEvent]:NSNotFound;
    return index==NSNotFound?0:index+1;
}
- (NSIndexSet *)lumenAccessibilitySelection {
    if (filterIndex>=0) return [NSIndexSet indexSet];
    return [NSIndexSet indexSetWithIndex:[self lumenAccessibilityFocusIndex]];
}
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)i {
    if (i>=[[self lumenAccessibilityItemIDs] count]) return NO;
    [[self window] makeFirstResponder:self];
    NSUInteger count=[[self eventsOn:selectedDay] count];
    if (i>count) [self focusFilter:i-count-1];
    else if (i) [self enterAgenda:i-1];
    else { filterIndex=-1; agendaFocus=NO; [self selectDay:selectedDay event:nil]; }
    return YES;
}
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes {
    if ([indexes count]>1) return NO;
    return [self lumenAccessibilityFocusAtIndex:[indexes count]?[indexes firstIndex]:0];
}
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)i {
    if (![self lumenAccessibilityFocusAtIndex:i]) return NO;
    if (filterIndex>=0) {
        AgendaCalendar *c=[[self filters] objectAtIndex:filterIndex];
        [self setCalendar:c visible:![c visible]];
    } else if (i) [self editSelected];
    else [self enterAgenda:0];
    return YES;
}
