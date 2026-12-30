// SPDX-License-Identifier: GPL-3.0-or-later
- (NSString *)scopeTitle {
    return [[store feedWithId:selectedFeedId] title] ?: folder ?: @"All feeds";
}
- (void)transition:(LMTransition *)change layoutAtProgress:(CGFloat)p {
    if (change == readingTransition) {
        readingProgress = p;
    } else if (change == formTransition) {
        formProgress = p;
        if (![self isOverlayOpen] && ![formTransition isRunning] && p <= 0.001) {
            [departingOverlay removeFromSuperview];
            [departingOverlay release];
            departingOverlay = nil;
        }
    }
    if (more) [self layoutAll];
}
- (BOOL)hasEmptyStatusLine {
    return saveFailed || bannerIsError || [bannerText length] > 0 || (!opening && [store libraryUnreadable]);
}
- (void)drawSurface {
    LMPalette p = LMPaletteCurrent();
    NSRect b = [surface bounds];
    [LMRawColor(p.headerBg) set]; NSRectFill(b);
    BOOL overlayOpaque = [self isOverlayOpen] && ![formTransition isRunning] && formProgress >= 1.0;
    if (overlayOpaque) {
        [LMRawColor(p.border) set];
        NSRectFill(NSMakeRect(0,LMSizeHeader-1,NSWidth(b),1));
        return;
    }
    if ([self shouldShowEmptyOnboarding]) {
        BOOL showStatus = [self hasEmptyStatusLine];
        CGFloat statusReserve = showStatus ? (target + LMSpace1) : 0.0;
        [LMRawColor(p.windowBg) set];
        NSRectFill(NSMakeRect(0, LMSizeHeader, NSWidth(b), MAX(0, NSHeight(b) - LMSizeHeader - statusReserve)));
        [LMRawColor(p.border) set];
        NSRectFill(NSMakeRect(0, LMSizeHeader - 1, NSWidth(b), 1));
        if (showStatus) NSRectFill(NSMakeRect(0, NSHeight(b) - statusReserve, NSWidth(b), 1));
        return;
    }
    NSRect detail = layout.detail;
    if (!NSIsEmptyRect(detail)) {
        NSRect paper = detail;
        paper.origin.y += barHeight; paper.size.height -= barHeight;
        [LMRawColor([LRHTMLRenderer paletteForTheme:readerTheme].paper) set]; NSRectFill(paper);
    }
    [LMRawColor(p.border) set];
    NSRectFill(NSMakeRect(0,LMSizeHeader-1,NSWidth(b),1));
    NSRectFill(NSMakeRect(0,NSHeight(b)-target-LMSpace1,NSWidth(b),1));
    if (!NSIsEmptyRect(detail)) NSRectFill(NSMakeRect(NSMinX(detail),NSMinY(detail)+barHeight-1,NSWidth(detail),1));
}
- (void)place:(LRBarButton *)b rect:(NSRect)rect title:(NSString *)title selected:(BOOL)selected {
    [b setHidden:NSIsEmptyRect(rect)];
    if ([b isHidden]) return;
    [b setFrame:rect];
    [b setFont:LMFont(LMTypeActionSize*scale,NO)];
    [b configure:[b command] label:title ?: [b command] selected:selected palette:LMPaletteCurrent()];
    [b setEnabled:[self available:[b action]]];
}
- (void)sidebarShowPage:(LMPane)pane { page = pane; }
- (void)toggleSidebar:(id)sender { LMSidebarToggle(surface); }
- (void)layoutAll {
    if (layingOut || !more) return;
    // Every change of article, feed, folder or filter ends in a new layout.
    if ([summaryCard isShown] && ![summaryKey isEqual:[self articleKey]]) { [self endSummary]; return; }
    layingOut = YES;
    LMTextCapture(articleTextView,&anchor);
    NSRect b = [surface bounds];
    CGFloat w = NSWidth(b), gap = LMSpace2;
    CGFloat navMin = LMLayoutNavigationMin*scale, listMin = LMLayoutListMin*scale, detailMin = LMLayoutDetailMin*scale;
    BOOL stacked = w < LMLayoutListMin+LMLayoutDetailMin || target > LMSizeTarget;
    CGFloat top = LMSizeHeader + (stacked ? barHeight : 0);
    CGFloat workH = MAX(1,NSHeight(b)-top-target-LMSpace1);
    NSRect work = NSMakeRect(0,top,w,workH);

    BOOL overlayActive = [self isOverlayOpen];
    BOOL overlayOpaque = overlayActive && ![formTransition isRunning] && formProgress >= 1.0;
    BOOL showEmpty = !overlayOpaque && [self shouldShowEmptyOnboarding];
    BOOL showEmptyStatus = showEmpty && [self hasEmptyStatusLine];

    LMColumnOptions openOpts = {
        .hasNavigation=YES, .hasList=YES, .rtl=rtl,
        .page=readingMode ? LMDetail : page,
        .navigationWidth=MAX(LMLayoutNavigationInitial,floor(w*0.22)),
        .listWidth=MAX(LMLayoutListInitial,floor(w*0.29)),
        .navigationMin=navMin, .listMin=listMin, .detailMin=detailMin
    };
    LMLayout openLayout = LMSidebarColumns(surface,self,@selector(layoutAll),work,openOpts);
    if (readingMode || [readingTransition isRunning] || overlayActive || [formTransition isRunning] || [self isTypePopoverOpen] || showEmpty)
        LMSidebarSuspend(surface);
    layout = openLayout;
    if (navigationListVisit && (page != LMNavigation || ![navigationListVisit isEqual:[self navigationListKey]])) {
        [navigationListVisit release]; navigationListVisit = nil;
    }
    if (navigationDetailVisit && (page == LMDetail || ![navigationDetailVisit isEqual:[self navigationDetailKey]])) {
        [navigationDetailVisit release]; navigationDetailVisit = nil;
    }
    // Focus clips the existing panes without changing their saved widths or folds.
    if ((readingMode || [readingTransition isRunning]) && !NSIsEmptyRect(openLayout.detail)) {
        CGFloat openNavW = NSWidth(openLayout.navigation), openColW = NSWidth(openLayout.list);
        CGFloat totalLead = openNavW + openColW;
        double t = [readingTransition isRunning] ? MIN(1.0, MAX(0.0, readingProgress)) : (readingMode ? 1.0 : 0.0);
        CGFloat lead = round(totalLead * (1.0 - t));
        CGFloat visColW = MIN(openColW, lead);
        CGFloat visNavW = MAX(0, lead - visColW);
        CGFloat detailW = MAX(0, w - lead);
        layout = (LMLayout){0};
        if (!rtl) {
            if (visNavW > 0) layout.navigation = NSMakeRect(0, top, visNavW, workH);
            if (visColW > 0) layout.list = NSMakeRect(visNavW, top, visColW, workH);
            if (detailW > 0) layout.detail = NSMakeRect(lead, top, detailW, workH);
        } else {
            if (detailW > 0) layout.detail = NSMakeRect(0, top, detailW, workH);
            if (visColW > 0) layout.list = NSMakeRect(detailW, top, visColW, workH);
            if (visNavW > 0) layout.navigation = NSMakeRect(detailW + visColW, top, visNavW, workH);
        }
    }

    NSRect nav = layout.navigation, col = layout.list, detail = layout.detail;
    NSRect openNav = openLayout.navigation, openCol = openLayout.list;
    BOOL navEmpty = NSIsEmptyRect(nav), listEmpty = NSIsEmptyRect(col), detailHidden = NSIsEmptyRect(detail);
    BOOL wantNav = !overlayOpaque && !showEmpty && ((!readingMode && !NSIsEmptyRect(openNav)) || !navEmpty);
    BOOL wantList = !overlayOpaque && !showEmpty && ((!readingMode && !NSIsEmptyRect(openCol)) || !listEmpty);

    id before = [window firstResponder];
    BOOL wasInEmpty = [before isKindOfClass:[NSView class]] && [(NSView *)before isDescendantOf:emptyOnboardingView];
    BOOL moveFocus = (!wantNav && before == sidebar) || (!wantList && (before == list || [searchField currentEditor])) ||
        ((detailHidden || showEmpty) && (before == articleTextView || [summaryCard hasFocus])) ||
        (!showEmpty && wasInEmpty);
    if (!showEmpty && wasInEmpty) [window makeFirstResponder:nil];
    [navPane setAcceptingInput:!readingMode && !overlayActive && !showEmpty && !NSIsEmptyRect(openNav)];
    [listPane setAcceptingInput:!readingMode && !overlayActive && !showEmpty && !NSIsEmptyRect(openCol)];
    [navPane setHidden:!wantNav];
    [listPane setHidden:!wantList];
    [sidebarScroll setHidden:!wantNav];
    [listScroll setHidden:!wantList];
    [articleScroll setHidden:detailHidden || overlayOpaque || showEmpty];
    [searchField setHidden:!wantList];
    [filterMark setHidden:!wantList];

    if (detailHidden || overlayActive || showEmpty) [self dismissTypePopover:NO];

    CGFloat headerReserve = LMHeaderClass() ? (LMHeaderControlsInset() + LMSizeDragMin) : gap;
    CGFloat right = w - (stacked ? gap : headerReserve);
    CGFloat y = (stacked ? LMSizeHeader : 0) + gap;
    CGFloat start = stacked ? gap : LMLayoutNavigationMin;
    BOOL needBack = !overlayOpaque && !showEmpty && (readingMode ? NO : NSIsEmptyRect(openCol));
    BOOL needFolders = !overlayOpaque && !showEmpty && !readingMode && NSIsEmptyRect(openNav) && !NSIsEmptyRect(openCol);
    BOOL showToggle = !overlayOpaque && !showEmpty && !readingMode && !NSIsEmptyRect(openLayout.detail) &&
        !LMSinglePage(b,openOpts,YES);
    [self place:toggleSidebar rect:showToggle ? LMLogicalRect(b,NSMakeRect(start,y,target,target),rtl) : NSZeroRect
          title:@"" selected:!NSIsEmptyRect(openCol)];
    if (showToggle) start += target+gap;
    CGFloat side = MIN(w/2,ceil(90*scale));
    CGFloat reserved = start + (needBack || needFolders ? side+gap : 0);
    LRBarButton *tools[] = {more,focus,refresh,subscribe,mark};
    for (int i=0;i<5;i++) {
        LRBarButton *button = tools[i];
        CGFloat width = ceil([LMFont(LMTypeActionSize*scale,YES) widthOfString:[button command]])+2*LMSpace3;
        BOOL allowTool = !overlayOpaque && (!showEmpty || button == more) && (!readingMode || i < 2);
        BOOL show = allowTool && right-width >= reserved;
        [self place:button rect:show ? LMLogicalRect(b,NSMakeRect(right-width,y,width,target),rtl) : NSZeroRect
              title:button == focus && readingMode ? @"Exit" : nil selected:button == focus && readingMode];
        if (show) right -= width+gap;
    }
    [self place:back rect:needBack ? LMLogicalRect(b,NSMakeRect(start,y,side,target),rtl) : NSZeroRect title:nil selected:NO];
    [self place:folders rect:needFolders ? LMLogicalRect(b,NSMakeRect(start,y,side,target),rtl) : NSZeroRect title:nil selected:NO];

    if (showEmpty) {
        CGFloat statusReserve = showEmptyStatus ? (target + LMSpace1) : 0.0;
        CGFloat emptyTop = stacked ? (LMSizeHeader + barHeight) : LMSizeHeader;
        if (stacked && !overlayOpaque) {
            // Put More on the header row itself when onboarding is showing.
            CGFloat mw = ceil([LMFont(LMTypeActionSize*scale,YES) widthOfString:[more command]])+2*LMSpace3;
            [self place:more rect:LMLogicalRect(b, NSMakeRect(w - headerReserve - mw, gap, mw, target), rtl) title:nil selected:NO];
            emptyTop = LMSizeHeader;
        }
        [emptyOnboardingView setFrame:NSMakeRect(0, emptyTop, w, MAX(1, NSHeight(b) - emptyTop - statusReserve))];
        [emptyOnboardingView setHidden:NO];
        [emptyOnboardingView refreshAppearanceAndLayout];
    } else {
        [emptyOnboardingView setHidden:YES];
    }

    if (wantNav) {
        CGFloat openNavW = MAX(1, NSWidth(openNav));
        ((LRPaneView *)navPane)->openWidth = openNavW;
        NSRect paneRect = navEmpty ? NSMakeRect(rtl ? w - 1 : 0, top, 1, workH) : nav;
        [navPane setFrame:paneRect];
        [navPane setBoundsOrigin:NSMakePoint(rtl ? 0 : (openNavW - NSWidth(paneRect)), 0)];
        NSRect footer = NSMakeRect(gap, workH - target - gap, MAX(0, openNavW - 2*gap), target);
        [self place:importButton rect:LMGridCell(footer,2,1,rtl, gap) title:nil selected:NO];
        [self place:exportButton rect:LMGridCell(footer,2,1,!rtl,gap) title:nil selected:NO];
        [sidebarScroll setFrame:NSMakeRect(rtl ? 1 : 0, barHeight, MAX(1, openNavW - 1), MAX(1, workH - 2*barHeight))];
        [sidebar resize:scale rtl:rtl target:target];
        [navPane setNeedsDisplay:YES];
    } else {
        [self place:importButton rect:NSZeroRect title:nil selected:NO];
        [self place:exportButton rect:NSZeroRect title:nil selected:NO];
    }

    if (wantList) {
        CGFloat openColW = MAX(1, NSWidth(openCol));
        ((LRPaneView *)listPane)->openWidth = openColW;
        NSRect paneRect = listEmpty ? NSMakeRect(rtl ? w - 1 : 0, top, 1, workH) : col;
        [listPane setFrame:paneRect];
        [listPane setBoundsOrigin:NSMakePoint(rtl ? 0 : (openColW - NSWidth(paneRect)), 0)];
        NSRect strip = NSMakeRect(gap, barHeight, MAX(1, openColW - 2*gap), target);
        BOOL tight = NSWidth(strip) < LMLayoutListMin*scale;
        for (int i=0;i<3;i++) {
            NSRect slot = LMGridCell(strip,3,1,i,gap);
            if (tight) {
                CGFloat edge = floor((NSWidth(strip)-2*gap)/4);
                slot.origin.x = NSMinX(strip)+(i==0 ? 0 : i==1 ? edge+gap : NSWidth(strip)-edge);
                slot.size.width = i==1 ? NSWidth(strip)-2*(edge+gap) : edge;
            }
            [self place:filters[i] rect:LMLogicalRect(strip,slot,rtl)
                title:nil selected:i == activeFilter];
            if (i == 2) [filters[i] setGlyph:tight ? LRGlyphStar : LRGlyphNone];
        }
        [searchField setFrame:NSMakeRect(gap, gap, MAX(1, openColW - 2*gap), target)];
        NSString *hint = [NSString stringWithFormat:@"Search %@",[self scopeTitle]];
        [[searchField cell] setPlaceholderString:hint]; [searchField setToolTip:hint];
        BOOL snapFilter = (fabs(NSWidth(strip) - lastFilterStripWidth) > 0.5) || LMReducedMotion();
        lastFilterStripWidth = NSWidth(strip);
        [filterMark setFrame:strip];
        [filterMark selectRect:NSOffsetRect([filters[activeFilter] frame],-strip.origin.x,-strip.origin.y)
                          color:LMPaletteCurrent().accentFocus animated:!snapFilter];
        [listScroll setFrame:NSMakeRect(rtl ? 1 : 0, 2*barHeight - gap, MAX(1, openColW - 1), MAX(1, workH - 2*barHeight + gap))];
        [list resize:scale rtl:rtl target:target];
        [listPane setNeedsDisplay:YES];
    } else {
        for (int i=0;i<3;i++) [self place:filters[i] rect:NSZeroRect title:nil selected:NO];
    }

    LRArticle *a = [self selectedArticle];
    CGFloat width = LMReadingWidth(MAX(1,NSWidth(detail)-2*LMPageInset(NSWidth(detail))),
        LMFont(readerFontSize*scale,NO),@"The morning tide uncovered a long stretch of sand at the foot of the cliffs.");
    // The bar follows the text column and grows past it where every action fits.
    CGFloat sizes[] = {target,target,target,LMSpace9*scale,(LMSizeDockSlot+gap)*scale,120*scale,96*scale,96*scale};
    CGFloat toolWidth = 7*gap;
    for (int i=0;i<8;i++) toolWidth += sizes[i];
    toolWidth = MIN(NSWidth(detail)-2*gap,MAX(toolWidth,MAX(width,LMLayoutDetailMin)*scale));
    NSRect line = NSMakeRect(round(NSMidX(detail)-toolWidth/2),top+gap,toolWidth,target);
    CGFloat x = NSMinX(line);
    LRBarButton *actions[] = {prev,next,favorite,type,open,read,summarize,copyLink};
    NSString *titles[] = {@"‹",@"›",@"Favorite",
        @"Aa", @"Open", [a isRead] ? @"Mark Unread" : @"Mark Read", @"Summarize", @"Copy Link"};
    BOOL typeOpen = [self isTypePopoverOpen];
    for (int i=0;i<8;i++) {
        CGFloat size = sizes[i];
        BOOL show = !detailHidden && !overlayOpaque && !showEmpty && x+size <= NSMaxX(line);
        BOOL sel = (i == 2 && [a isFavorite]) || (i == 3 && typeOpen);
        [self place:actions[i] rect:show ? LMLogicalRect(line,NSMakeRect(x,top+gap,size,target),rtl) : NSZeroRect
              title:titles[i] selected:sel];
        if (show && i<3) [actions[i] setFont:LMFont(LMTypeHeadingSize*scale,YES)];
        if (show) x += size+gap;
    }
    if (!detailHidden && !overlayOpaque && !showEmpty) {
        CGFloat paperTop = top+barHeight, paperHeight = NSHeight(detail)-barHeight, card = 0;
        if ([summaryCard isShown]) {
            // Beside the article's scroller the card lines up with the text column.
            CGFloat bar = NSWidth(detail) > LMLayoutDetailMin*scale ? [NSScroller scrollerWidth] : 0;
            CGFloat cardWidth = MIN(NSWidth(detail)-bar-2*LMSpace3,MAX(width,LMLayoutDetailMin));
            [summaryCard setPalette:[self summaryPalette] textScale:scale controlHeight:target rightToLeft:rtl];
            CGFloat cardHeight = [summaryCard layoutForWidth:cardWidth limit:floor(paperHeight*.6)];
            [summaryCard setFrame:NSMakeRect(round(NSMidX(detail)-(cardWidth+bar)/2),paperTop+LMSpace3,cardWidth,cardHeight)];
            card = LMSpace3+cardHeight;
        }
        [articleScroll setFrame:NSMakeRect(NSMinX(detail),paperTop+card,NSWidth(detail),MAX(1,paperHeight-card))];
        NSSize area = [articleScroll contentSize];
        [articleTextView setTextContainerInset:NSMakeSize(MAX(gap,floor((area.width-width)/2)),LMSpace6)];
        [articleTextView setMinSize:NSMakeSize(0,area.height)];
        [articleTextView setFrameSize:NSMakeSize(area.width,MAX(area.height,NSHeight([articleTextView frame])))];
        [articleTextView sizeToFit];
        LMTextRestore(articleTextView,&anchor);
    }

    [summaryCard setHidden:detailHidden || overlayOpaque || showEmpty || ![summaryCard isShown]];

    CGFloat fullFormH = MAX(1, NSHeight(b) - LMSizeHeader);
    NSView *visibleOverlay = overlayActive ? ((NSView *)addFeedsView ?: (NSView *)form) : departingOverlay;
    BOOL showFormHost = visibleOverlay != nil && (overlayActive || [formTransition isRunning] || formProgress > 0.001);
    [formHost setHidden:!showFormHost];
    if (showFormHost) {
        double ft = [formTransition isRunning] ? MIN(1.0, MAX(0.0, formProgress)) : (overlayActive ? 1.0 : 0.0);
        CGFloat clipH = overlayActive && ft < 0.01 ? 1.0 : round(fullFormH * ft);
        [formHost setFrame:NSMakeRect(0, LMSizeHeader, w, MAX(0, clipH))];
        CGFloat travelOffset = round((ft - 1.0) * LMSpace5);
        [visibleOverlay setFrame:NSMakeRect(0, MIN(0, travelOffset), w, fullFormH)];
        if (visibleOverlay == addFeedsView) [addFeedsView layoutSubviews];
        [formHost setNeedsDisplay:YES];
    }

    if (typeOpen) [typePopover layoutPopover];

    BOOL hideStatus = overlayOpaque || (showEmpty && !showEmptyStatus);
    [status setHidden:hideStatus];
    CGFloat bottom = NSHeight(b)-target-2;
    CGFloat actionWidth = MIN(100*scale,w/2);
    [statusAction setFrame:LMLogicalRect(b,NSMakeRect(w-actionWidth-gap,bottom,actionWidth,target),rtl)];
    [progress setFrame:NSMakeRect(0,bottom-LMSizeProgressHeight/2,w,LMSizeProgressHeight)];
    if (hideStatus) {
        [statusAction setHidden:YES];
        [progress setActive:NO];
        [feedLoader setActive:NO];
    } else {
        [self updateStatus];
    }
    [surface setNeedsDisplay:YES];
    if (moveFocus && !overlayActive && ![readingTransition isRunning]) {
        if (showEmpty) {
            [emptyOnboardingView focusPrimaryControl];
        } else {
            NSView *destination = page == LMNavigation && wantNav ? (NSView *)sidebar :
                (wantList && (page == LMList || detailHidden)) ? (NSView *)list : (NSView *)articleTextView;
            [window makeFirstResponder:destination];
        }
    }
    layingOut = NO;
}
