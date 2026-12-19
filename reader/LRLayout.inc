// SPDX-License-Identifier: GPL-3.0-or-later
- (NSString *)scopeTitle {
    return [[store feedWithId:selectedFeedId] title] ?: folder ?: @"All feeds";
}
- (void)drawSurface {
    LMPalette p = LMPaletteCurrent();
    NSRect b = [surface bounds];
    [LMRawColor(p.headerBg) set]; NSRectFill(b);
    if (form) return;
    NSRect nav = layout.navigation, col = layout.list, detail = layout.detail;
    if (!NSIsEmptyRect(nav)) {
        [LMRawColor(p.sidebarBg) set]; NSRectFill(nav);
        label(@"Library",NSMakeRect(NSMinX(nav)+LMSpace4,NSMinY(nav),NSWidth(nav)-LMSpace7,barHeight),
              LMTypeHeadingSize*scale,YES,p.ink,rtl);
    }
    if (!NSIsEmptyRect(col)) { [LMRawColor(p.windowBg) set]; NSRectFill(col); }
    if (!NSIsEmptyRect(detail)) {
        NSRect paper = detail;
        paper.origin.y += barHeight; paper.size.height -= barHeight;
        [LMRawColor([LRHTMLRenderer paletteForTheme:readerTheme].paper) set]; NSRectFill(paper);
    }
    [LMRawColor(p.border) set];
    NSRectFill(NSMakeRect(0,LMSizeHeader-1,NSWidth(b),1));
    NSRectFill(NSMakeRect(0,NSHeight(b)-target-LMSpace1,NSWidth(b),1));
    if (!NSIsEmptyRect(nav)) NSRectFill(NSMakeRect(rtl ? NSMinX(nav) : NSMaxX(nav)-1,NSMinY(nav),1,NSHeight(nav)));
    if (!NSIsEmptyRect(col)) NSRectFill(NSMakeRect(rtl ? NSMinX(col) : NSMaxX(col)-1,NSMinY(col),1,NSHeight(col)));
    if (!NSIsEmptyRect(detail)) NSRectFill(NSMakeRect(NSMinX(detail),NSMinY(detail)+barHeight-1,NSWidth(detail),1));
}
- (void)place:(LMBarButton *)b rect:(NSRect)rect title:(NSString *)title selected:(BOOL)selected {
    [b setHidden:NSIsEmptyRect(rect)];
    if ([b isHidden]) return;
    [b setFrame:rect];
    [b setFont:LMFont(LMTypeActionSize*scale,NO)];
    [b configure:[b command] label:title ?: [b command] selected:selected palette:LMPaletteCurrent()];
    [b setEnabled:[self available:[b action]]];
}
- (void)layoutAll {
    if (layingOut || !more) return;
    layingOut = YES;
    LMTextCapture(articleTextView,&anchor);
    NSRect b = [surface bounds];
    CGFloat w = NSWidth(b), gap = LMSpace2;
    BOOL stacked = w < LMLayoutListMin+LMLayoutDetailMin || target > LMSizeTarget;
    CGFloat top = LMSizeHeader + (stacked ? barHeight : 0);
    NSRect work = NSMakeRect(0,top,w,MAX(1,NSHeight(b)-top-target-LMSpace1));
    LMColumnOptions options = {.hasNavigation=!readingMode,.hasList=!readingMode,.rtl=rtl,.page=page,
        .navigationWidth=MAX(LMLayoutNavigationInitial,floor(w*0.22)),.listWidth=MAX(LMLayoutListInitial,floor(w*0.29)),
        .navigationMin=LMLayoutNavigationMin*scale,.listMin=LMLayoutListMin*scale,.detailMin=LMLayoutDetailMin*scale};
    layout = LMColumns(work,options);
    // At intermediate widths Folders temporarily takes the leading list slot.
    if (!readingMode && page == LMNavigation && NSIsEmptyRect(layout.navigation)) {
        layout.navigation = layout.list;
        layout.list = NSZeroRect;
    }
    NSRect nav = layout.navigation, col = layout.list, detail = layout.detail;
    BOOL navHidden = NSIsEmptyRect(nav), listHidden = NSIsEmptyRect(col), detailHidden = NSIsEmptyRect(detail);
    [sidebarScroll setHidden:navHidden || form]; [listScroll setHidden:listHidden || form];
    [articleScroll setHidden:detailHidden || form];
    [searchField setHidden:listHidden || form]; [filterMark setHidden:listHidden || form];
    CGFloat right = w-(stacked ? gap : (LMHeaderClass() ? LMHeaderControlsInset()+gap : gap));
    CGFloat y = (stacked ? LMSizeHeader : 0)+gap;
    CGFloat start = stacked ? gap : LMLayoutNavigationInitial;
    BOOL needBack = !form && listHidden && !readingMode;
    BOOL needFolders = !form && navHidden && !listHidden;
    CGFloat side = MIN(w/2,ceil(90*scale));
    CGFloat reserved = start + (needBack || needFolders ? side+gap : 0);
    LMBarButton *tools[] = {more,focus,refresh,subscribe,mark};
    for (int i=0;i<5;i++) {
        LMBarButton *button = tools[i];
        CGFloat width = ceil([LMFont(LMTypeActionSize*scale,YES) widthOfString:[button command]])+2*LMSpace3;
        BOOL show = !form && right-width >= reserved && (!readingMode || i < 2);
        [self place:button rect:show ? LMLogicalRect(b,NSMakeRect(right-width,y,width,target),rtl) : NSZeroRect
              title:button == focus && readingMode ? @"Exit" : nil selected:button == focus && readingMode];
        if (show) right -= width+gap;
    }
    [self place:back rect:needBack ? LMLogicalRect(b,NSMakeRect(start,y,side,target),rtl) : NSZeroRect title:nil selected:NO];
    [self place:folders rect:needFolders ? LMLogicalRect(b,NSMakeRect(start,y,side,target),rtl) : NSZeroRect title:nil selected:NO];
    NSRect footer = NSMakeRect(NSMinX(nav)+gap,NSMaxY(nav)-target-gap,NSWidth(nav)-2*gap,target);
    [self place:importButton rect:navHidden || form ? NSZeroRect : LMGridCell(footer,2,1,rtl, gap) title:nil selected:NO];
    [self place:exportButton rect:navHidden || form ? NSZeroRect : LMGridCell(footer,2,1,!rtl,gap) title:nil selected:NO];
    if (!navHidden && !form) {
        [sidebarScroll setFrame:NSMakeRect(NSMinX(nav)+rtl,top+barHeight,NSWidth(nav)-1,MAX(1,NSHeight(nav)-2*barHeight))];
        [sidebar resize:scale rtl:rtl target:target];
    }
    NSRect strip = NSMakeRect(NSMinX(col)+gap,top+barHeight,NSWidth(col)-2*gap,target);
    BOOL tight = NSWidth(strip)<LMLayoutListMin*scale;
    for (int i=0;i<3;i++) {
        NSRect slot = LMGridCell(strip,3,1,i,gap);
        if (tight) {
            CGFloat edge = floor((NSWidth(strip)-2*gap)/4);
            slot.origin.x = NSMinX(strip)+(i==0 ? 0 : i==1 ? edge+gap : NSWidth(strip)-edge);
            slot.size.width = i==1 ? NSWidth(strip)-2*(edge+gap) : edge;
        }
        [self place:filters[i] rect:listHidden || form ? NSZeroRect : LMLogicalRect(strip,slot,rtl)
            title:i == 2 && tight ? @"★" : nil selected:i == activeFilter];
    }
    if (!listHidden && !form) {
        [searchField setFrame:NSMakeRect(NSMinX(col)+gap,top+gap,NSWidth(col)-2*gap,target)];
        NSString *hint = [NSString stringWithFormat:@"Search %@",[self scopeTitle]];
        [[searchField cell] setPlaceholderString:hint]; [searchField setToolTip:hint];
        [filterMark setFrame:strip];
        [filterMark selectRect:NSOffsetRect([filters[activeFilter] frame],-strip.origin.x,-strip.origin.y)
                          color:LMPaletteCurrent().accentText animated:animatingFilter];
        [listScroll setFrame:NSMakeRect(NSMinX(col)+rtl,top+2*barHeight-gap,NSWidth(col)-1,MAX(1,NSHeight(col)-2*barHeight+gap))];
        [list resize:scale rtl:rtl target:target];
    }
    LRArticle *a = [self selectedArticle];
    CGFloat width = LMReadingWidth(MAX(1,NSWidth(detail)-2*LMPageInset(NSWidth(detail))),
        LMFont(readerFontSize*scale,NO),@"The morning tide uncovered a long stretch of sand at the foot of the cliffs.");
    CGFloat toolWidth = MIN(NSWidth(detail)-2*gap,MAX(width,LMLayoutDetailMin)*scale);
    NSRect line = NSMakeRect(round(NSMidX(detail)-toolWidth/2),top+gap,toolWidth,target);
    CGFloat x = NSMinX(line);
    LMBarButton *actions[] = {prev,next,favorite,type,open,read,copyLink};
    NSString *titles[] = {rtl ? @"›" : @"‹",rtl ? @"‹" : @"›",[a isFavorite] ? @"★" : @"☆",
        @"Aa", @"Open", [a isRead] ? @"Mark Unread" : @"Mark Read", @"Copy Link"};
    for (int i=0;i<7;i++) {
        CGFloat size = i<3 ? target : (i == 3 ? LMSpace9 : i == 4 ? LMSizeDockSlot+gap : i == 5 ? 120 : 96)*scale;
        BOOL show = !detailHidden && !form && x+size <= NSMaxX(line);
        [self place:actions[i] rect:show ? LMLogicalRect(line,NSMakeRect(x,top+gap,size,target),rtl) : NSZeroRect
              title:titles[i] selected:i==2 && [a isFavorite]];
        if (show && i<3) [actions[i] setFont:LMFont(LMTypeHeadingSize*scale,YES)];
        if (show) x += size+gap;
    }
    if (!detailHidden && !form) {
        [articleScroll setFrame:NSMakeRect(NSMinX(detail),top+barHeight,NSWidth(detail),MAX(1,NSHeight(detail)-barHeight))];
        NSSize area = [articleScroll contentSize];
        [articleTextView setTextContainerInset:NSMakeSize(MAX(gap,floor((area.width-width)/2)),LMSpace6)];
        [articleTextView setMinSize:NSMakeSize(0,area.height)];
        [articleTextView setFrameSize:NSMakeSize(area.width,MAX(area.height,NSHeight([articleTextView frame])))];
        [articleTextView sizeToFit];
        LMTextRestore(articleTextView,&anchor);
    }
    [form setFrame:NSMakeRect(0,LMSizeHeader,w,NSHeight(b)-LMSizeHeader)];
    [status setHidden:form != nil];
    CGFloat bottom = NSHeight(b)-target-2;
    CGFloat actionWidth = MIN(100*scale,w/2);
    [statusAction setFrame:LMLogicalRect(b,NSMakeRect(w-actionWidth-gap,bottom,actionWidth,target),rtl)];
    [progress setFrame:NSMakeRect(0,bottom-LMSizeProgressHeight/2,w,LMSizeProgressHeight)];
    [self updateStatus];
    [surface setNeedsDisplay:YES];
    layingOut = NO;
}
