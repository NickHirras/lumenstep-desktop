// SPDX-License-Identifier: GPL-2.0-or-later
#import "GormWorkspaceParts.h"
#import "GormViewEditor.h"
#import "GormPlacement.h"

@interface GormRow : NSObject {
    @public
    id object;
    NSString *title, *detail, *kind;
    int depth;
    BOOL parent;
}
@end
@implementation GormRow
- (void)dealloc { [title release]; [detail release]; [kind release]; [super dealloc]; }
@end

static const CGFloat RowHeight=26;
static NSInteger orderTop(id a, id b, void *context);
static NSInteger reading(id a, id b, void *context);

// Editors sit between a view and its subviews while a document is open.
static id unwrap(id view) {
    return [view isKindOfClass:[GormViewEditor class]] ? [view editedObject] : view;
}

@implementation GormNavigator
- (id)initWithWorkspace:(GormWorkspace *)owner {
    if (!(self=[super initWithFrame:NSMakeRect(0,0,240,200)])) return nil;
    workspace=owner;
    rows=[NSMutableArray new];
    closed=[NSMutableSet new];
    hoveredRow=-1;
    [self registerForDraggedTypes:[NSArray arrayWithObject:GormLinkPboardType]];
    return self;
}
- (void)dealloc {
    if (hoverTracking) [self removeTrackingRect:hoverTracking];
    [rows release]; [closed release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }

- (GormRow *)add:(id)object depth:(int)depth title:(NSString *)title kind:(NSString *)kind {
    GormRow *row=[[GormRow new] autorelease];
    NSString *name=[workspace->document nameForObject:object], *class=[object className];
    NSString *custom=[[workspace->document classManager] customClassForName:name];
    row->object=object;
    row->depth=depth;
    row->kind=[(kind ?: GormKindForObject(object)) copy];
    row->detail=[(custom ?: GormClassLabel(class)) copy];
    row->title=[([title length] ? title : GormClassLabel(class)) copy];
    if ([row->title isEqual:row->detail]) { [row->detail release]; row->detail=nil; }
    [rows addObject:row];
    return row;
}
- (NSString *)titleOf:(id)view {
    NSString *s=nil;
    if ([view isKindOfClass:[NSPopUpButton class]]) s=[view titleOfSelectedItem];
    else if ([view isKindOfClass:[NSButton class]] || ([view isKindOfClass:[NSBox class]] && [view titlePosition]!=NSNoTitle)) s=[view title];
    else if ([view isKindOfClass:[NSTextField class]]) s=[[view stringValue] length] ? [view stringValue] : [[view cell] placeholderString];
    return s;
}
- (void)addMenu:(NSMenu *)menu depth:(int)depth {
    for (NSMenuItem *item in [menu itemArray]) {
        GormRow *row=[self add:item depth:depth title:[item isSeparatorItem]?@"Separator":[item title] kind:[item hasSubmenu]?@"menu":@"item"];
        [row->detail release];
        row->detail=nil;
        if (![item hasSubmenu]) continue;
        row->parent=YES;
        // Submenus start folded, so a full menu bar does not push the windows out of sight.
        if ([closed containsObject:[NSValue valueWithPointer:item]]) [self addMenu:[item submenu] depth:depth+1];
    }
}
- (void)addViews:(id)view depth:(int)depth {
    NSArray *subviews=[view subviews];
    if ([view isKindOfClass:[NSBox class]]) subviews=[view contentView] ? [NSArray arrayWithObject:[view contentView]] : nil;
    else if ([view isKindOfClass:[NSScrollView class]]) subviews=[view documentView] ? [NSArray arrayWithObject:[view documentView]] : nil;
    else if ([view isKindOfClass:[NSTabView class]]) {
        id shown=[[view selectedTabViewItem] view];
        subviews=shown ? [NSArray arrayWithObject:shown] : nil;
    } else if ([view isKindOfClass:[NSControl class]] || [view isKindOfClass:[NSText class]]) return;
    for (id sub in subviews) {
        sub=unwrap(sub);
        BOOL plain=[sub class]==[NSView class] && ([view isKindOfClass:[NSBox class]] || [view isKindOfClass:[NSTabView class]]);
        if (plain || ![workspace->document nameForObject:sub]) { [self addViews:sub depth:depth]; continue; }
        GormRow *row=[self add:sub depth:depth title:[self titleOf:sub] kind:nil];
        NSUInteger before=[rows count];
        BOOL shut=[closed containsObject:[NSValue valueWithPointer:sub]];
        [self addViews:sub depth:depth+1];
        row->parent=[rows count]>before;
        if (shut && row->parent) [rows removeObjectsInRange:NSMakeRange(before,[rows count]-before)];
    }
}
- (void)reload {
    GormDocument *document=workspace->document;
    [rows removeAllObjects];
    GormRow *row=[self add:[document filesOwner] depth:0 title:@"File's Owner" kind:@"owner"];
    [row->detail release];
    row->detail=[[[document filesOwner] className] copy];
    row=[self add:[document firstResponder] depth:0 title:@"First Responder" kind:@"first"];
    [row->detail release];
    row->detail=nil;
    NSArray *top=[[[document topLevelObjects] allObjects] sortedArrayUsingFunction:(NSInteger (*)(id,id,void *))orderTop context:document];
    for (id object in top) {
        if (object==[document filesOwner] || object==[document firstResponder] || ![document nameForObject:object]) continue;
        BOOL shut=[closed containsObject:[NSValue valueWithPointer:object]];
        if ([object isKindOfClass:[NSMenu class]]) {
            row=[self add:object depth:0 title:[[document nameForObject:object] isEqual:@"NSMenu"]?@"Main Menu":[object title] kind:@"menu"];
            row->parent=[object numberOfItems]>0;
            if (!shut) [self addMenu:object depth:1];
        } else if ([object isKindOfClass:[NSWindow class]]) {
            row=[self add:object depth:0 title:[object title] kind:@"window"];
            row->parent=YES;
            if (!shut) [self addViews:unwrap([object contentView]) depth:1];
        } else if ([object isKindOfClass:[NSView class]]) {
            row=[self add:object depth:0 title:[document nameForObject:object] kind:nil];
            NSUInteger before=[rows count];
            [self addViews:object depth:1];
            row->parent=[rows count]>before;
            if (shut) [rows removeObjectsInRange:NSMakeRange(before,[rows count]-before)];
        } else [self add:object depth:0 title:[document nameForObject:object] kind:nil];
    }
    CGFloat room=[[self enclosingScrollView] contentSize].height;
    [self setFrameSize:NSMakeSize(NSWidth([[self enclosingScrollView] frame])-[NSScroller scrollerWidth]-3,MAX(room,[rows count]*RowHeight+8))];
    [self setNeedsDisplay:YES];
}
// Windows first, then menus and the remaining objects, each by name.
static NSInteger orderTop(id a, id b, void *context) {
    int ra=[a isKindOfClass:[NSWindow class]]?0:[a isKindOfClass:[NSMenu class]]?1:2;
    int rb=[b isKindOfClass:[NSWindow class]]?0:[b isKindOfClass:[NSMenu class]]?1:2;
    if (ra!=rb) return ra<rb?NSOrderedAscending:NSOrderedDescending;
    return [([(GormDocument *)context nameForObject:a] ?: @"") compare:([(GormDocument *)context nameForObject:b] ?: @"")];
}

- (NSRect)rectAt:(NSUInteger)index { return NSMakeRect(8,4+index*RowHeight,NSWidth([self bounds])-16,RowHeight); }
- (NSUInteger)indexOf:(id)object {
    for (NSUInteger i=0;i<[rows count];i++) if (((GormRow *)[rows objectAtIndex:i])->object==object) return i;
    return NSNotFound;
}
- (GormRow *)rowAt:(NSPoint)p {
    NSInteger index=floor((p.y-4)/RowHeight);
    return index>=0 && index<(NSInteger)[rows count] ? [rows objectAtIndex:index] : nil;
}
- (BOOL)getRect:(NSRect *)r forObject:(id)object {
    NSUInteger index=[self indexOf:object];
    if (index==NSNotFound) return NO;
    *r=[self convertRect:NSIntersectionRect([self rectAt:index],[self visibleRect]) toView:nil];
    return !NSIsEmptyRect(*r);
}
- (void)reveal:(id)object {
    NSUInteger index=[self indexOf:object];
    if (index!=NSNotFound) [self scrollRectToVisible:[self rectAt:index]];
    [self setNeedsDisplay:YES];
}

- (void)refreshHoverTracking {
    if (hoverTracking) { [self removeTrackingRect:hoverTracking]; hoverTracking=0; }
    if ([self window] && !NSIsEmptyRect([self visibleRect]))
        hoverTracking=[self addTrackingRect:[self visibleRect] owner:self userData:NULL assumeInside:NO];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    [self refreshHoverTracking];
}
- (void)updateHover:(NSEvent *)e {
    NSPoint p=[self convertPoint:[e locationInWindow] fromView:nil];
    NSInteger idx=floor((p.y-4)/RowHeight);
    NSInteger next=(idx>=0 && idx<(NSInteger)[rows count] && NSPointInRect(p,[self rectAt:idx])) ? idx : -1;
    if (next!=hoveredRow) {
        hoveredRow=next;
        LMSpringTargetSpec(&hoverWash,next<0 ? 0 : LMOpacityHover,LMMotionNow(),LMSpringEffectsFast,LMReducedMotion());
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseEntered:(NSEvent *)e { [self updateHover:e]; }
- (void)mouseMoved:(NSEvent *)e { [self updateHover:e]; }
- (void)mouseExited:(NSEvent *)e {
    if (hoveredRow<0) return;
    hoveredRow=-1;
    LMSpringTargetSpec(&hoverWash,0,LMMotionNow(),LMSpringEffectsFast,LMReducedMotion());
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty {
    LMFill(dirty,GormSide,0);
    LMPalette p=LMPaletteCurrent();
    NSArray *selection=[[(id<IB>)[NSApp delegate] selectionOwner] selection];
    if ([GormWorkspace activeWorkspace]!=workspace) selection=nil;
    BOOL keyWin=[[self window] isKeyWindow];
    NSInteger firstSelected=-1;
    for (NSUInteger i=0;i<[rows count];i++) {
        GormRow *row=[rows objectAtIndex:i];
        if (selection && [selection indexOfObjectIdenticalTo:row->object]!=NSNotFound) { firstSelected=(NSInteger)i; break; }
    }
    if (firstSelected<0) markReady=NO;
    for (NSUInteger i=0;i<[rows count];i++) {
        NSRect r=[self rectAt:i];
        if (!NSIntersectsRect(r,dirty)) continue;
        GormRow *row=[rows objectAtIndex:i];
        BOOL on=selection && [selection indexOfObjectIdenticalTo:row->object]!=NSNotFound;
        NSRect pill=NSInsetRect(r,0,1);
        if (on) {
            [LMRawColor(LMSelectionOnSurface(&p,p.sidebarBg,keyWin)) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
        } else if ((NSInteger)i==hoveredRow && keyWin) {
            if (LMSpringAdvance(&hoverWash,LMMotionNow())) LMRequestFrame(self,&hoverRequested);
            if (hoverWash.value>0.001) {
                [[LMRawColor(p.ink) colorWithAlphaComponent:hoverWash.value] setFill];
                [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
            }
        }
        CGFloat x=NSMinX(r)+6+row->depth*14;
        if (row->parent) {
            BOOL shut=[closed containsObject:[NSValue valueWithPointer:row->object]];
            if ([row->object isKindOfClass:[NSMenuItem class]]) shut=!shut;
            GormGlyph(shut?@"right":@"down",NSMakeRect(x-2,NSMidY(r)-5,10,10),GormMuted);
        }
        GormGlyph(row->kind,NSMakeRect(x+12,NSMidY(r)-7,14,14),on ? GormAccent : 0x5d6d88);
        CGFloat left=x+33, right=NSMaxX(r)-6;
        CGFloat wide=[row->title sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(12,on) forKey:NSFontAttributeName]].width;
        LMLabel(row->title,left,NSMidY(r)-8,right-left,12,on,GormInk);
        if (row->detail && left+wide+8<right-24) LMLabel(row->detail,left+wide+8,NSMidY(r)-7,right-left-wide-8,11,NO,0x94a0b3);
    }
    if (firstSelected>=0 && keyWin) {
        NSRect selRect=NSInsetRect([self rectAt:firstSelected],0,1);
        NSTimeInterval now=LMMotionNow();
        BOOL snap=!markReady || [self isHiddenOrHasHiddenAncestor] || LMReducedMotion();
        markReady=YES;
        LMSpringTargetSpatial(&markY,NSMinY(selRect),now,LMSpringSpatialDefault,0.25,snap);
        if (LMSpringAdvance(&markY,now)) LMRequestFrame(self,&markRequested);
        BOOL rtl=LMViewIsRTL(self);
        CGFloat inset=5;
        CGFloat barH=MAX(LMStrokeFocus*2,NSHeight(selRect)-2*inset);
        CGFloat bx=rtl ? NSMaxX(selRect)-LMStrokeFocus-2 : NSMinX(selRect)+2;
        NSRect bar=NSMakeRect(bx,round(markY.value)+inset,LMStrokeFocus,barH);
        [LMRawColor(p.accentText) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:bar xRadius:LMStrokeFocus/2.0 yRadius:LMStrokeFocus/2.0] fill];
    }
}
- (void)mouseDown:(NSEvent *)e {
    NSPoint p=[self convertPoint:[e locationInWindow] fromView:nil];
    GormRow *row=[self rowAt:p];
    if (!row) { [workspace selectObject:nil]; return; }
    id object=row->object;
    if (row->parent && p.x<NSMinX([self rectAt:0])+16+row->depth*14) {
        NSValue *key=[NSValue valueWithPointer:object];
        if ([closed containsObject:key]) [closed removeObject:key];
        else [closed addObject:key];
        [self reload];
        return;
    }
    [workspace selectObject:object];
    if ([e modifierFlags]&NSControlKeyMask) [GormLocalDrag linkFrom:object view:self document:workspace->document event:e];
}
- (NSMenu *)menuForEvent:(NSEvent *)e { return nil; }
- (void)keyDown:(NSEvent *)e {
    unichar key=[[e charactersIgnoringModifiers] length] ? [[e charactersIgnoringModifiers] characterAtIndex:0] : 0;
    NSUInteger index=[self indexOf:[workspace selectedObject]];
    if (key==NSUpArrowFunctionKey && index!=NSNotFound && index>0) index--;
    else if (key==NSDownArrowFunctionKey && index!=NSNotFound && index+1<[rows count]) index++;
    else if (key==NSDeleteCharacter || key==NSBackspaceCharacter || key==NSDeleteFunctionKey) {
        [NSApp sendAction:@selector(delete:) to:nil from:self];
        return;
    } else { [super keyDown:e]; return; }
    [workspace selectObject:((GormRow *)[rows objectAtIndex:index])->object];
    [[self window] makeFirstResponder:self];
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender { return [self draggingUpdated:sender]; }
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender {
    GormRow *row=[self rowAt:[self convertPoint:[sender draggingLocation] fromView:nil]];
    id delegate=[NSApp delegate];
    link=row ? row->object : nil;
    if (link==[delegate connectSource]) link=nil;
    [delegate displayConnectionBetween:[delegate connectSource] and:link];
    return link ? NSDragOperationLink : NSDragOperationNone;
}
- (void)draggingExited:(id<NSDraggingInfo>)sender {
    link=nil;
    [[NSApp delegate] displayConnectionBetween:[[NSApp delegate] connectSource] and:nil];
}
- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)sender { return link!=nil; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    [[NSApp delegate] displayConnectionBetween:[[NSApp delegate] connectSource] and:link];
    [[NSApp delegate] startConnecting];
    return YES;
}
@end

@interface GormTile : NSObject {
    @public
    NSView *view;
    NSString *name, *kind, *type;
    NSRect rect;
}
@end
@implementation GormTile
- (void)dealloc { [name release]; [kind release]; [type release]; [super dealloc]; }
@end

@implementation GormLibrary
- (id)initWithWorkspace:(GormWorkspace *)owner {
    if (!(self=[super initWithFrame:NSMakeRect(0,0,240,200)])) return nil;
    workspace=owner;
    sections=[NSMutableArray new];
    filter=@"";
    return self;
}
- (void)dealloc {
    if (hoverTracking) [self removeTrackingRect:hoverTracking];
    [sections release]; [filter release]; [message release]; [dragName release]; [board release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (NSString *)dragName { return dragName; }
- (void)setFilter:(NSString *)text {
    ASSIGNCOPY(filter,text);
    DESTROY(message);
    match=0;
    [self reload];
    [self scrollPoint:NSZeroPoint];
}
- (GormTile *)currentTile {
    NSUInteger i=match;
    for (NSArray *section in sections) {
        if (i<[section count]-1) return [section objectAtIndex:i+1];
        i-=[section count]-1;
    }
    return nil;
}
- (void)moveMatch:(NSInteger)step {
    DESTROY(message);
    if (step<0 && match>0) match--;
    if (step>0 && match+1<[self count]) match++;
    GormTile *tile=[self currentTile];
    if (tile) [self scrollRectToVisible:NSInsetRect(tile->rect,-2,-2)];
    [self setNeedsDisplay:YES];
}
- (NSUInteger)count {
    NSUInteger n=0;
    for (NSArray *section in sections) n+=[section count]-1;
    return n;
}
- (NSString *)nameOf:(NSView *)view object:(id)object kind:(NSString *)kind {
    if ([view isKindOfClass:[NSButton class]] && object!=view) {
        NSString *s=[[(NSButton *)view title] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if ([s length]) return s;
    }
    if ([object isKindOfClass:[NSBox class]]) {
        NSBox *box=(NSBox *)object;
        NSRect bf=[box frame];
        if ([box boxType]==NSBoxSeparator || NSHeight(bf)<=6.0 || NSWidth(bf)<=6.0)
            return NSHeight(bf)>NSWidth(bf) ? @"V. Line" : @"H. Line";
        if ([box titlePosition]==NSNoTitle) return @"Plain Box";
        return @"Group Box";
    }
    if ([kind isEqual:@"label"] && [object isKindOfClass:[NSTextField class]]) {
        NSTextField *tf=(NSTextField *)object;
        CGFloat pt=[tf font] ? [[tf font] pointSize] : 12.0;
        NSString *val=[[tf stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (pt>=15.0 || [val caseInsensitiveCompare:@"Title"]==NSOrderedSame) return @"Title";
        if (pt>0.0 && pt<=10.5) return @"Small Label";
        if ([tf alignment]==NSRightTextAlignment) return @"Right Label";
        if ([tf alignment]==NSCenterTextAlignment) return @"Center Label";
        if ([tf font] && [[[tf font] fontName] rangeOfString:@"Bold" options:NSCaseInsensitiveSearch].location!=NSNotFound)
            return @"Bold Label";
        return @"Label";
    }
    if ([object isKindOfClass:[NSSlider class]] && NSHeight([object frame])>NSWidth([object frame]))
        return @"V. Slider";
    NSDictionary *names=[NSDictionary dictionaryWithObjectsAndKeys:@"Check Box",@"check", @"Radio Group",@"radio", @"Label",@"label",
        @"Color Well",@"color", @"Progress",@"progress", @"Custom View",@"view", nil];
    NSString *s=[names objectForKey:kind];
    if ([[object className] isEqual:@"NSPopUpButton"]) s=@"Pop-Up";
    return s ?: GormClassLabel([object className]);
}
- (void)reload {
    GormPalettesManager *manager=[(id<GormAppDelegate>)[NSApp delegate] palettesManager];
    [sections removeAllObjects];
    CGFloat width=NSWidth([[self enclosingScrollView] frame])-[NSScroller scrollerWidth]-3;
    CGFloat y=6, w=floor((width-20)/3);
    // Controls come first; menus are mostly edited in the menu bar itself.
    NSMutableArray *palettes=[NSMutableArray arrayWithArray:[manager palettes]];
    for (NSUInteger i=0;i<2 && [palettes count]>2;i++) {
        [palettes addObject:[palettes objectAtIndex:i?0:1]];
        [palettes removeObjectAtIndex:i?0:1];
    }
    for (IBPalette *palette in palettes) {
        NSMutableArray *section=[NSMutableArray arrayWithObject:[[palette originalWindow] title] ?: @"Other"];
        NSMutableSet *seenNames=[NSMutableSet set];
        NSArray *views=[[[[palette originalWindow] contentView] subviews] sortedArrayUsingFunction:(NSInteger (*)(id,id,void *))reading context:NULL];
        for (NSView *view in views) {
            GormTile *tile=[[GormTile new] autorelease];
            id object=[IBPalette objectForView:view];
            tile->view=view;
            tile->type=[[IBPalette typeForView:view] copy];
            tile->kind=[([object isKindOfClass:[NSView class]] || [tile->type isEqual:IBMenuPboardType] ?
                ([object isKindOfClass:[NSMenuItem class]] && [object hasSubmenu] ? @"menu" : GormKindForObject(object)) :
                [tile->type isEqual:IBWindowPboardType] ? ([[(id)view title] isEqual:@"Drawer"] ? @"drawer" : @"window") : GormKindForObject(object)) copy];
            NSString *baseName=[self nameOf:view object:object kind:tile->kind];
            NSString *uniqueName=baseName;
            if ([seenNames containsObject:uniqueName]) {
                if ([tile->kind isEqual:@"label"]) uniqueName=@"Text Label";
                else if ([tile->kind isEqual:@"box"]) uniqueName=@"Divider";
                else if ([tile->kind isEqual:@"button"]) uniqueName=@"Push Button";
                if ([seenNames containsObject:uniqueName]) {
                    for (int suffix=2; suffix<=9; suffix++) {
                        NSString *cand=[NSString stringWithFormat:@"%@ %d", baseName, suffix];
                        if (![seenNames containsObject:cand]) { uniqueName=cand; break; }
                    }
                }
            }
            [seenNames addObject:uniqueName];
            tile->name=[uniqueName copy];
            if ([filter length] && ![tile->name rangeOfString:filter options:NSCaseInsensitiveSearch].length &&
                ![[object className] rangeOfString:filter options:NSCaseInsensitiveSearch].length) continue;
            NSUInteger i=[section count]-1;
            tile->rect=NSMakeRect(12+(i%3)*w,y+24+(i/3)*62,w-4,58);
            [section addObject:tile];
        }
        if ([section count]<2) continue;
        [sections addObject:section];
        y+=24+(([section count]+1)/3)*62+6;
    }
    [self setFrameSize:NSMakeSize(width,MAX([[self enclosingScrollView] contentSize].height,y+4))];
    [self setNeedsDisplay:YES];
}
static NSInteger reading(id a, id b, void *context) {
    NSRect ra=[a frame], rb=[b frame];
    if (fabs(NSMidY(ra)-NSMidY(rb))>14) return NSMidY(ra)>NSMidY(rb)?NSOrderedAscending:NSOrderedDescending;
    return NSMinX(ra)<NSMinX(rb)?NSOrderedAscending:NSOrderedDescending;
}
- (void)refreshHoverTracking {
    if (hoverTracking) { [self removeTrackingRect:hoverTracking]; hoverTracking=0; }
    if ([self window] && !NSIsEmptyRect([self visibleRect]))
        hoverTracking=[self addTrackingRect:[self visibleRect] owner:self userData:NULL assumeInside:NO];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    [self refreshHoverTracking];
}
- (void)updateHover:(NSEvent *)e {
    NSPoint p=[self convertPoint:[e locationInWindow] fromView:nil];
    GormTile *hit=nil;
    for (NSArray *section in sections) for (NSUInteger i=1;i<[section count];i++) {
        GormTile *cand=[section objectAtIndex:i];
        if (NSPointInRect(p,cand->rect)) { hit=cand; break; }
    }
    if (hit!=hovered) {
        hovered=hit;
        LMSpringTargetSpec(&hoverWash,hit ? LMOpacityHover : 0,LMMotionNow(),LMSpringEffectsFast,LMReducedMotion());
        [self setNeedsDisplay:YES];
    }
}
- (void)mouseEntered:(NSEvent *)e { [self updateHover:e]; }
- (void)mouseMoved:(NSEvent *)e { [self updateHover:e]; }
- (void)mouseExited:(NSEvent *)e {
    if (!hovered) return;
    hovered=nil;
    LMSpringTargetSpec(&hoverWash,0,LMMotionNow(),LMSpringEffectsFast,LMReducedMotion());
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty {
    LMFill(dirty,GormSide,0);
    LMPalette palette=LMPaletteCurrent();
    GormTile *current=[filter length] && [workspace->search currentEditor] ? [self currentTile] : nil;
    if (![sections count]) LMLabel(@"No matching items",16,14,200,12,NO,palette.mutedStrong);
    for (NSArray *section in sections) {
        GormTile *first=[section objectAtIndex:1];
        NSString *heading=[[section objectAtIndex:0] uppercaseString];
        if (section==[sections firstObject] && message) heading=message;
        LMLabel(heading,16,NSMinY(first->rect)-20,NSWidth([self bounds])-20,12,YES,
                heading==message ? palette.critical : palette.mutedStrong);
        for (NSUInteger i=1;i<[section count];i++) {
            GormTile *tile=[section objectAtIndex:i];
            NSRect r=tile->rect;
            if (!NSIntersectsRect(r,dirty)) continue;
            BOOL on=tile==current || tile==pressed;
            CGFloat rad=tile==pressed ? LMRadiusControlPressed : LMRadiusControl;
            if (tile==current) LMFill(NSInsetRect(r,-1,-1),palette.accentFill,rad);
            LMFill(r,on?palette.accentFill:palette.border,rad);
            NSRect inner=NSInsetRect(r,1,1);
            LMFill(inner,on?palette.accentSoft:palette.controlBg,MAX(1,rad-1));
            if (!on && tile==hovered && [[self window] isKeyWindow]) {
                if (LMSpringAdvance(&hoverWash,LMMotionNow())) LMRequestFrame(self,&hoverRequested);
                if (hoverWash.value>0.001) {
                    [[LMRawColor(palette.ink) colorWithAlphaComponent:hoverWash.value] setFill];
                    [[NSBezierPath bezierPathWithRoundedRect:inner xRadius:MAX(1,rad-1) yRadius:MAX(1,rad-1)] fill];
                }
            }
            NSDictionary *font=[NSDictionary dictionaryWithObject:LMFont(12,NO) forKey:NSFontAttributeName];
            CGFloat width=NSWidth(r)-6;
            NSArray *lines=[NSArray arrayWithObject:tile->name];
            NSRange space=[tile->name rangeOfString:@" "];
            if ([tile->name sizeWithAttributes:font].width>width && space.length)
                lines=[NSArray arrayWithObjects:[tile->name substringToIndex:space.location],
                    [tile->name substringFromIndex:NSMaxRange(space)],nil];
            BOOL wrapped=[lines count]>1;
            CGFloat gScale=(tile==pressed && !LMReducedMotion()) ? (1.0-LMSpringCompression) : 1.0;
            CGFloat gInset=20.0*(1.0-gScale)*0.5;
            NSRect gRect=NSInsetRect(NSMakeRect(NSMidX(r)-10,NSMinY(r)+(wrapped?4:9),20,20),gInset,gInset);
            GormGlyph(tile->kind,gRect,GormAccent);
            CGFloat y=NSMinY(r)+(wrapped?24:36);
            for (NSString *line in lines) {
                NSString *s=LMFit(line,width,font);
                LMLabel(s,NSMidX(r)-[s sizeWithAttributes:font].width/2,y,NSWidth(r),12,NO,palette.ink);
                y+=16;
            }
        }
    }
}

// A real picture of the control, taken from its palette window.
- (NSImage *)pictureOf:(GormTile *)tile {
    NSWindow *window=[tile->view window];
    NSRect r=[tile->view convertRect:[tile->view bounds] toView:nil];
    NSImage *image=[[[NSImage alloc] initWithSize:r.size] autorelease];
    NSView *root=[[window contentView] superview];
    [root display];
    // A larger control may now overlap a neighbour in the hidden palette.
    // Paint this view last so only its own content appears in the drag.
    [tile->view displayRectIgnoringOpacity:[tile->view bounds]];
    [root lockFocus];
    NSBitmapImageRep *rep=[[[NSBitmapImageRep alloc] initWithFocusedViewRect:r] autorelease];
    [root unlockFocus];
    if (rep) [image addRepresentation:rep];
    return image;
}
- (void)showMessage:(NSString *)text {
    ASSIGNCOPY(message,text);
    [self scrollPoint:NSZeroPoint];
    [self setNeedsDisplay:YES];
    NSBeep();
}
- (void)useTile:(GormTile *)tile dragEvent:(NSEvent *)event {
    DESTROY(message);
    if (!tile) { NSBeep(); return; }
    id object=[IBPalette objectForView:tile->view];
    BOOL control=[tile->type isEqual:IBViewPboardType] && [object isKindOfClass:[NSView class]];
    NSSize original=control ? [object frame].size : NSZeroSize;
    NSSize size=control ? GormControlSize(object) : NSZeroSize;
    id editor=[workspace contentEditor];
    NSView *parent=nil;
    NSRect r=NSZeroRect;
    if (!event && control) {
        if (workspace->page || ![editor isKindOfClass:[GormViewWithSubviewsEditor class]]) {
            [self showMessage:@"Open a window in Design first"];
            return;
        }
        parent=[editor editedObject];
        r=GormFreeSpace(parent,size);
        if (NSIsEmptyRect(r)) { [self showMessage:@"Make space or drag to place"]; return; }
    }
    ASSIGN(board,[NSPasteboard pasteboardWithName:NSDragPboard]);
    NSImage *image=nil;
    // Capture and archive the same native prototype. Restore it before
    // entering the event loop, even when the pasteboard refuses the copy.
    BOOL resize=control && !NSEqualSizes(original,size);
    @try {
        if (resize) [object setFrameSize:size];
        if (![workspace->document copyObject:object type:tile->type toPasteboard:board]) return;
        if (event) image=[self pictureOf:tile];
    } @finally {
        if (resize) [object setFrameSize:original];
    }
    if (event) {
        ASSIGNCOPY(dragName,control ? tile->name : nil);
        NSPoint base=[event locationInWindow];
        [GormLocalDrag dragImage:image at:NSMakePoint(floor(base.x-[image size].width/2),floor(base.y-[image size].height/2))
            event:event pasteboard:board source:self window:[self window]];
        DESTROY(dragName);
    } else if (control) {
        if ([GormLocalDrag drop:board on:editor frame:r window:[self window]]) {
            [parent scrollRectToVisible:r];
            [[self window] makeFirstResponder:editor];
        }
    } else [self draggedImage:nil endedAt:NSZeroPoint deposited:NO];
}
- (void)insertMatch:(id)sender {
    NSEvent *e=[NSApp currentEvent];
    if (![filter length] || ([e type]==NSKeyDown && [e isARepeat])) return;
    [self useTile:[self currentTile] dragEvent:nil];
    [self setNeedsDisplay:YES];
}
- (void)mouseDown:(NSEvent *)e {
    NSPoint start=[self convertPoint:[e locationInWindow] fromView:nil], p=start;
    GormTile *tile=nil;
    for (NSArray *section in sections) for (NSUInteger i=1;i<[section count];i++)
        if (NSPointInRect(start,((GormTile *)[section objectAtIndex:i])->rect)) tile=[section objectAtIndex:i];
    if (!tile) return;
    pressed=tile;
    [self display];
    BOOL twice=[e clickCount]==2;
    while (hypot(p.x-start.x,p.y-start.y)<LMDragThreshold) {
        e=[[self window] nextEventMatchingMask:NSLeftMouseUpMask|NSLeftMouseDraggedMask];
        if ([e type]==NSLeftMouseUp) break;
        p=[self convertPoint:[e locationInWindow] fromView:nil];
    }
    pressed=nil;
    [self setNeedsDisplay:YES];
    BOOL drag=[e type]!=NSLeftMouseUp;
    if (!drag && !twice) return;
    [self useTile:tile dragEvent:drag ? e : nil];
}
- (NSDragOperation)draggingSourceOperationMaskForLocal:(BOOL)flag { return NSDragOperationCopy; }
// As in Gorm, windows and menus are made when nothing else takes the drop.
- (void)draggedImage:(NSImage *)image endedAt:(NSPoint)screen deposited:(BOOL)done {
    NSString *type=[[board types] lastObject];
    BOOL window=[type isEqual:IBWindowPboardType], menu=[type isEqual:IBMenuPboardType];
    if (done || !(window || menu)) return;
    if (image) {
        NSPoint p=[self convertPoint:[[self window] convertScreenToBase:screen] fromView:nil];
        if (NSPointInRect(p,[self visibleRect])) return;
    }
    // Loose items join the menu bar, where the column for them opens.
    if (menu && workspace->strip->menu) {
        NSArray *items=[workspace->document pasteType:type fromPasteboard:board parent:workspace->strip->menu];
        for (id item in items) if ([item isKindOfClass:[NSMenuItem class]]) [workspace->strip->menu addItem:item];
        if ([[items lastObject] isKindOfClass:[NSMenuItem class]]) [workspace selectMenuItem:[items lastObject]];
        return;
    }
    NSArray *made=[workspace->document pasteType:type fromPasteboard:board parent:nil];
    if (window) [workspace selectObject:[made lastObject]];
    [workspace reloadSoon];
}
@end
