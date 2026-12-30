// SPDX-License-Identifier: GPL-2.0-or-later
#import "Core.h"

typedef enum { RowProject, RowCategory, RowFile, RowSymbol, RowSubproject } RowKind;

@interface LPCRow : NSObject {
@public
    RowKind kind;
    NSString *title, *path, *category, *key;    // category is the upstream browser path
    LPCSymbol *symbol;
    NSInteger count;
    int depth;
    BOOL open;
}
@end
@implementation LPCRow
- (void)dealloc { [title release]; [path release]; [category release]; [key release]; [symbol release]; [super dealloc]; }
@end

static const CGFloat RowHeight=26, Footer=38, Filter=56;

@interface LPCTree : LMRowList {
@public
    LPCNavigator *navigator;
    LPCWorkspace *workspace;
}
@end

@interface LPCNavigator (Tree)
- (NSInteger)selected;
- (void)select:(NSInteger)index;
- (void)activate:(NSInteger)index double:(BOOL)twice;
- (void)setRow:(LPCRow *)row open:(BOOL)open;
- (NSMenu *)menuForRow:(NSInteger)index;
- (void)addDroppedFiles:(NSArray *)paths;
- (void)removeSelectedFile:(id)sender;
@end

@implementation LPCTree
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

- (NSString *)accessibilityLabel { return @"Project Navigator"; }

- (NSString *)findTitleForRow:(NSUInteger)i {
    NSArray *items=[navigator rows];
    return i<[items count] ? ((LPCRow *)[items objectAtIndex:i])->title : nil;
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    NSArray *items=[navigator rows];
    if (i>=[items count]) return nil;
    LPCRow *row=[items objectAtIndex:i];
    if (row->kind==RowCategory && row->count)
        return [NSString stringWithFormat:@"%@, %ld items",row->title,(long)row->count];
    if (row->kind==RowFile) {
        PCProjectEditor *editors=[[workspace project] projectEditor];
        BOOL dirty=![row->key isEqual:PCLibraries] && [[editors editorForFile:row->path] isEdited];
        return dirty ? [NSString stringWithFormat:@"%@, Modified",row->title] : row->title;
    }
    return row->title;
}

- (NSRect)rectForRow:(NSUInteger)i {
    return NSMakeRect(6,i*RowHeight+1,MAX(0,NSWidth([self bounds])-12),RowHeight-2);
}

- (BOOL)selectRow:(NSUInteger)i {
    if (i==NSNotFound || i>=[[navigator rows] count]) {
        [navigator select:-1];
        return YES;
    }
    [navigator select:(NSInteger)i];
    return YES;
}

- (BOOL)activateRow:(NSUInteger)i {
    if (i>=[[navigator rows] count]) return NO;
    [navigator select:(NSInteger)i];
    [navigator activate:(NSInteger)i double:NO];
    return YES;
}

- (NSInteger)rowAt:(NSEvent *)event {
    NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger index=floor(p.y/RowHeight);
    return index>=0 && index<(NSInteger)[[navigator rows] count] ? index : -1;
}

- (void)drawRect:(NSRect)dirty {
    CGFloat w=NSWidth([self bounds]);
    LMPalette p=LMPaletteCurrent();
    [LMRawColor(p.sidebarBg) setFill];
    NSRectFill(dirty);
    NSArray *rows=[navigator rows];
    if (![rows count]) return;
    NSString *active=[workspace activePath];
    PCProjectEditor *editors=[[workspace project] projectEditor];
    NSInteger sel=[navigator selected];
    NSInteger last=MIN((NSInteger)[rows count]-1,(NSInteger)floor(NSMaxY(dirty)/RowHeight));
    for (NSInteger i=MAX(0,floor(NSMinY(dirty)/RowHeight)); i<=last; i++) {
        LPCRow *row=[rows objectAtIndex:i];
        CGFloat y=i*RowHeight, x=12+row->depth*15;
        NSRect rowRect=[self rectForRow:(NSUInteger)i];
        BOOL current=row->kind==RowFile && [row->path isEqual:active];
        if (current && i!=sel) {
            [[LMRawColor(p.ink) colorWithAlphaComponent:p.dark ? 0.08 : 0.05] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:rowRect xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
        }
        [self drawSelectionForRow:(NSUInteger)i inRect:rowRect];
        if (row->kind==RowProject || row->kind==RowSubproject || (row->kind==RowCategory && row->count))
            LPCDrawIcon(row->open?IconDown:IconRight,x-1,y+6,13,0x76849a);
        CGFloat right=w-16;
        if (row->kind==RowProject || row->kind==RowSubproject) {
            LPCDrawIconColor(IconBuild,x+16,y+5,16,LMRawColor(p.accentText));
            LMLabel(row->title,x+38,y+4,right-x-38,13,YES,Ink);
        } else if (row->kind==RowCategory) {
            NSString *count=[NSString stringWithFormat:@"%ld",(long)row->count];
            CGFloat width=[count sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(11,NO)
                forKey:NSFontAttributeName]].width;
            if (row->count) LMLabel(count,right-width-4,y+5,width+4,11,NO,Faint);
            LMLabel(row->title,x+17,y+5,right-x-34,12,YES,row->count?0x55637a:Faint);
        } else if (row->kind==RowFile) {
            LPCDrawFileTile(row->title,x+15,y+5,16);
            if (![row->key isEqual:PCLibraries] && [[editors editorForFile:row->path] isEdited]) {
                [LMRawColor(p.accentText) setFill];
                [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(right-9,y+9.5,7,7)] fill];
                right-=16;
            }
            int worst=3;
            for (LPCIssue *issue in [workspace issues])
                if ([issue->path isEqual:row->path]) worst=MIN(worst,issue->level);
            if (worst<2) { LPCDrawIcon(worst?IconWarning:IconError,right-13,y+7,12,worst?Amber:Red); right-=18; }
            BOOL highlight=current || i==sel;
            LMLabel(row->title,x+38,y+4,right-x-38,13,highlight,Ink);
        } else {
            static const int tints[]={0x8a63c8,0x3a7bd5,0x2b9188,Faint};
            static NSString *const letters[]={@"C",@"M",@"F",@"—"};
            LMLabel(letters[row->symbol->kind],x+18,y+6,14,10,YES,tints[row->symbol->kind]);
            LMLabel(row->title,x+33,y+5,right-x-33,12,row->symbol->kind==0,0x4c5a70);
        }
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSInteger index=[self rowAt:event];
    [[self window] makeFirstResponder:self];
    if (index<0) return;
    LPCRow *row=[[navigator rows] objectAtIndex:index];
    [navigator select:index];
    if (row->kind!=RowFile && row->kind!=RowSymbol) [navigator setRow:row open:!row->open];
    else [navigator activate:index double:[event clickCount]>1];
}

- (NSMenu *)menuForEvent:(NSEvent *)event {
    NSInteger index=[self rowAt:event];
    if (index>=0) [navigator select:index];
    return [navigator menuForRow:index];
}
- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event { return [self menuForEvent:event]; }
- (NSRect)lumenContextMenuAnchor {
    NSInteger sel=[navigator selected];
    return sel>=0 && sel<(NSInteger)[[navigator rows] count] ? [self rectForRow:(NSUInteger)sel] : [self visibleRect];
}

- (void)keyDown:(NSEvent *)event {
    // First, so that Backspace takes back a letter of a name and does not remove the file.
    if ([self findByTyping:event]) return;
    NSArray *rows=[navigator rows];
    NSInteger index=[navigator selected];
    unichar key=[[event charactersIgnoringModifiers] length] ? [[event charactersIgnoringModifiers] characterAtIndex:0] : 0;
    LPCRow *row=index>=0 && index<(NSInteger)[rows count] ? [rows objectAtIndex:index] : nil;
    if (key==NSLeftArrowFunctionKey) { if (row) [navigator setRow:row open:NO]; return; }
    if (key==NSRightArrowFunctionKey) { if (row) [navigator setRow:row open:YES]; return; }
    if (key==NSDeleteFunctionKey || key==NSDeleteCharacter || key==NSBackspaceCharacter) {
        if (row && row->kind==RowFile) [navigator removeSelectedFile:self];
        return;
    }
    [super keyDown:event];
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    return [[sender draggingPasteboard] availableTypeFromArray:[NSArray arrayWithObject:NSFilenamesPboardType]]
        ? NSDragOperationCopy : NSDragOperationNone;
}
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender { return [self draggingEntered:sender]; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    [navigator addDroppedFiles:[[sender draggingPasteboard] propertyListForType:NSFilenamesPboardType]];
    return YES;
}
@end

@implementation LPCNavigator

- (id)initWithFrame:(NSRect)frame workspace:(LPCWorkspace *)owner {
    if (!(self=[super initWithFrame:frame])) return nil;
    workspace=owner;
    rows=[NSMutableArray new];
    rowKeys=[NSMutableArray new];
    closed=[[NSMutableSet alloc] initWithObjects:@"Supporting Files",@"Libraries",@"Non Project Files",nil];
    selected=-1;
    filter=[[[LMBarField alloc] initWithFrame:NSMakeRect(12,12,NSWidth(frame)-24,LMSizeControl)] autorelease];
    [[filter cell] setPlaceholderString:@"Filter files"];
    [filter setToolTip:@"Filter files (Ctrl+P)"];
    [filter setFont:LMFont(12.5,NO)];
    [filter setDelegate:(id)self];
    [filter setAutoresizingMask:NSViewWidthSizable];
    [self addSubview:filter];
    scroll=[[[NSScrollView alloc] initWithFrame:NSMakeRect(0,Filter,NSWidth(frame)-1,
        NSHeight(frame)-Filter-Footer)] autorelease];
    [scroll setBorderType:NSNoBorder];
    [scroll setHasVerticalScroller:YES];
    [scroll setAutohidesScrollers:YES];
    [scroll setDrawsBackground:YES];
    [scroll setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    LPCTree *tree=[[[LPCTree alloc] initWithFrame:NSMakeRect(0,0,NSWidth(frame)-1,10)] autorelease];
    tree->navigator=self;
    tree->workspace=owner;
    [tree setTracksHoveredRow:YES];
    [tree setAutoresizingMask:NSViewWidthSizable];
    [tree registerForDraggedTypes:[NSArray arrayWithObject:NSFilenamesPboardType]];
    list=tree;
    [scroll setDocumentView:tree];
    [self addSubview:scroll];

    CGFloat fy=NSHeight(frame)-Footer+floor((Footer-LMSizeControl)/2.0);
    addButton=[[[LPCBarButton alloc] initWithFrame:NSMakeRect(8,fy,LMSizeControl,LMSizeControl)] autorelease];
    [addButton setIcon:LMIconPlus];
    [addButton setAutoresizingMask:NSViewMinYMargin];
    [addButton setTarget:self];
    [addButton setAction:@selector(addNewFile:)];
    [self addSubview:addButton];

    removeButton=[[[LPCBarButton alloc] initWithFrame:NSMakeRect(42,fy,LMSizeControl,LMSizeControl)] autorelease];
    [removeButton setCustomIcon:IconMinus];
    [removeButton setAutoresizingMask:NSViewMinYMargin];
    [removeButton setTarget:self];
    [removeButton setAction:@selector(removeSelectedFile:)];
    [removeButton setEnabled:NO];
    [self addSubview:removeButton];

    [self applyColors];
    return self;
}

- (void)dealloc { [rows release]; [rowKeys release]; [closed release]; [super dealloc]; }
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (NSArray *)rows { return rows; }
- (NSInteger)selected { return selected; }
- (void)focusFilter { [[self window] makeFirstResponder:filter]; [filter selectText:nil]; }

- (void)addProject:(PCProject *)project depth:(int)depth prefix:(NSString *)prefix matching:(NSString *)query {
    LPCRow *top=[[LPCRow new] autorelease];
    top->kind=depth?RowSubproject:RowProject;
    top->title=[[project projectName] copy];
    top->category=[prefix copy];
    top->depth=depth;
    NSString *name=[@"project:" stringByAppendingString:prefix];
    top->key=[name copy];
    top->open=[query length] || ![closed containsObject:name];
    [rows addObject:top];
    if (!top->open) return;
    for (NSString *title in [project rootCategories]) {
        NSString *key=[project keyForCategory:title];
        NSArray *files=[[project projectDict] objectForKey:key];
        if (![files isKindOfClass:[NSArray class]]) files=nil;
        NSMutableArray *shown=[NSMutableArray array];
        for (NSString *file in files)
            if ([file length] && (![query length] || [file rangeOfString:query options:NSCaseInsensitiveSearch].length))
                [shown addObject:file];
        if (![shown count]) continue;
        LPCRow *group=[[LPCRow new] autorelease];
        group->kind=RowCategory;
        group->title=[title copy];
        group->category=[[prefix stringByAppendingPathComponent:title] copy];
        group->key=[(depth ? group->category : title) copy];
        group->count=[shown count];
        group->depth=depth+1;
        group->open=[query length] || ![closed containsObject:group->key];
        // Subprojects start from the same quiet default as the main project.
        [rows addObject:group];
        if (!group->open) continue;
        for (NSString *file in shown) {
            NSString *category=[group->category stringByAppendingPathComponent:file];
            if ([key isEqual:PCSubprojects]) {
                PCProject *child=[project subprojectWithName:file];
                if (child) { [self addProject:child depth:depth+2 prefix:category matching:query]; continue; }
            }
            LPCRow *row=[[LPCRow new] autorelease];
            row->kind=RowFile;
            row->title=[file copy];
            row->path=[[project pathForFile:file forKey:key] copy];
            row->category=[category copy];
            row->key=[key copy];
            row->depth=depth+2;
            [rows addObject:row];
            if ([query length] || ![row->path isEqual:[workspace activePath]]) continue;
            for (LPCSymbol *symbol in [workspace symbols]) {
                if (symbol->kind==3) continue;
                LPCRow *item=[[LPCRow new] autorelease];
                item->kind=RowSymbol;
                item->title=[symbol->name copy];
                item->symbol=[symbol retain];
                item->depth=depth+3;
                [rows addObject:item];
            }
        }
    }
}

- (void)updateFooterButtons {
    LPCRow *row=selected>=0 && selected<(NSInteger)[rows count] ? [rows objectAtIndex:selected] : nil;
    BOOL removable=row && row->kind==RowFile && ![row->key isEqual:PCLibraries];
    [removeButton setEnabled:removable];
}

- (void)applyColors {
    LMPalette p=LMPaletteCurrent();
    [scroll setBackgroundColor:LMRawColor(p.sidebarBg)];
    [filter setBackgroundColor:LMColorSurfaceBg()];
    [filter setTextColor:LMColorInk()];
    [addButton configure:@"New File…" label:@"" selected:NO palette:p];
    [removeButton configure:@"Remove Selected File…" label:@"" selected:NO palette:p];
    [self updateFooterButtons];
    [list setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
}

- (NSString *)uniqueKeyForRow:(LPCRow *)row seen:(NSMutableSet *)seen {
    NSString *base=nil;
    if (row->kind==RowProject || row->kind==RowSubproject) base=row->key ?: [@"project:" stringByAppendingString:row->title ?: @""];
    else if (row->kind==RowCategory) base=[@"cat:" stringByAppendingString:row->category ?: row->title ?: @""];
    else if (row->kind==RowFile) base=[@"file:" stringByAppendingString:row->category ?: row->path ?: row->title ?: @""];
    else base=[NSString stringWithFormat:@"sym:%@:%ld:%@",[workspace activePath] ?: @"",
        row->symbol ? (long)row->symbol->line : 0L,row->title ?: @""];
    NSString *cand=base;
    NSUInteger n=2;
    while ([seen containsObject:cand]) cand=[NSString stringWithFormat:@"%@#%lu",base,(unsigned long)n++];
    [seen addObject:cand];
    return cand;
}

- (void)reload {
    NSString *previousKey=(selected>=0 && selected<(NSInteger)[rowKeys count])
        ? [[[rowKeys objectAtIndex:selected] retain] autorelease] : nil;
    [rows removeAllObjects];
    [rowKeys removeAllObjects];
    PCProject *project=[workspace project];
    if (project) [self addProject:project depth:0 prefix:@"/" matching:[filter stringValue]];
    NSMutableSet *seen=[NSMutableSet setWithCapacity:[rows count]];
    for (LPCRow *r in rows) [rowKeys addObject:[self uniqueKeyForRow:r seen:seen]];
    selected=-1;
    if (previousKey) {
        NSUInteger idx=[rowKeys indexOfObject:previousKey];
        if (idx!=NSNotFound) selected=(NSInteger)idx;
    }
    if (selected<0 && [workspace activePath]) {
        NSString *active=[workspace activePath];
        for (NSUInteger i=0; i<[rows count]; i++) {
            LPCRow *r=[rows objectAtIndex:i];
            if (r->kind==RowFile && [r->path isEqual:active]) { selected=(NSInteger)i; break; }
        }
    }
    NSSize size=[scroll contentSize];
    [list setFrameSize:NSMakeSize(size.width,MAX(size.height,[rows count]*RowHeight+6))];
    NSString *selKey=(selected>=0 && selected<(NSInteger)[rowKeys count]) ? [rowKeys objectAtIndex:selected] : nil;
    [list publishRows:rowKeys selected:selKey];
    [self updateFooterButtons];
    [list setNeedsDisplay:YES];
}

- (void)syncActiveFile {
    NSString *active=[workspace activePath];
    if (!active) return;
    if ([[self window] firstResponder]==list && selected>=0 && selected<(NSInteger)[rows count]) {
        LPCRow *cur=[rows objectAtIndex:selected];
        if (cur->kind==RowSymbol) return;
    }
    for (NSUInteger i=0; i<[rows count]; i++) {
        LPCRow *r=[rows objectAtIndex:i];
        if (r->kind==RowFile && [r->path isEqual:active]) {
            if (selected!=(NSInteger)i) {
                selected=(NSInteger)i;
                NSString *selKey=(selected>=0 && selected<(NSInteger)[rowKeys count]) ? [rowKeys objectAtIndex:selected] : nil;
                [list publishRows:rowKeys selected:selKey];
                [self updateFooterButtons];
            }
            break;
        }
    }
    [list setNeedsDisplay:YES];
}

- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [super resizeSubviewsWithOldSize:old];
    CGFloat w=NSWidth([self bounds]), h=NSHeight([self bounds]);
    [filter setFrame:NSMakeRect(12,12,MAX(40,w-24),LMSizeControl)];
    [scroll setFrame:NSMakeRect(0,Filter,MAX(1,w-1),MAX(1,h-Filter-Footer))];
    CGFloat fy=h-Footer+floor((Footer-LMSizeControl)/2.0);
    BOOL rtl=LMViewIsRTL(self);
    [addButton setFrame:LMLogicalRect([self bounds],NSMakeRect(8,fy,LMSizeControl,LMSizeControl),rtl)];
    [removeButton setFrame:LMLogicalRect([self bounds],NSMakeRect(42,fy,LMSizeControl,LMSizeControl),rtl)];
    NSSize size=[scroll contentSize];
    [list setFrameSize:NSMakeSize(size.width,MAX(size.height,[rows count]*RowHeight+6))];
}

- (void)select:(NSInteger)index {
    selected=(index>=0 && index<(NSInteger)[rows count]) ? index : -1;
    NSString *selKey=(selected>=0 && selected<(NSInteger)[rowKeys count]) ? [rowKeys objectAtIndex:selected] : nil;
    [list publishRows:rowKeys selected:selKey];
    [self updateFooterButtons];
    if (selected<0) { [list setNeedsDisplay:YES]; return; }
    LPCRow *row=[rows objectAtIndex:selected];
    [list scrollRectToVisible:NSMakeRect(0,selected*RowHeight,10,RowHeight)];
    [list setNeedsDisplay:YES];
    // Upstream add, rename and remove commands act on the browser selection.
    if (row->kind==RowFile || row->kind==RowCategory || row->kind==RowSubproject)
        [[[workspace project] projectBrowser] setPath:row->category];
}

- (void)setRow:(LPCRow *)row open:(BOOL)open {
    if (row->kind!=RowProject && row->kind!=RowSubproject && row->kind!=RowCategory) return;
    if (open) [closed removeObject:row->key]; else [closed addObject:row->key];
    [self reload];
}

- (void)activate:(NSInteger)index double:(BOOL)twice {
    LPCRow *row=[[[rows objectAtIndex:index] retain] autorelease];
    if (row->kind==RowSymbol) [workspace selectSymbol:row->symbol];
    else if (row->kind!=RowFile) [self setRow:row open:!row->open];
    else if ([row->key isEqual:PCLibraries]) return;
    else if (twice && ![[[workspace project] projectEditor] editorForFile:row->path])
        LPCOpenExternal(row->path);
    else if (!twice) [workspace openFile:row->path category:row->category];
}

- (void)openSelected:(id)sender { if (selected>=0) [self activate:selected double:NO]; }
- (void)openInWindow:(id)sender {
    LPCRow *row=selected>=0 ? [rows objectAtIndex:selected] : nil;
    if (row && row->kind==RowFile) [[LPCManager() editorManager] openEditorForFile:row->path editable:YES windowed:YES],
        [[LPCManager() editorManager] orderFrontEditorForFile:row->path];
}
- (void)reveal:(id)sender {
    LPCRow *row=selected>=0 ? [rows objectAtIndex:selected] : nil;
    NSString *path=row && row->path ? row->path : [[workspace project] projectPath];
    [[NSWorkspace sharedWorkspace] selectFile:path inFileViewerRootedAtPath:[path stringByDeletingLastPathComponent]];
}

- (NSMenu *)menuForRow:(NSInteger)index {
    NSMenu *menu=[[[NSMenu alloc] initWithTitle:@"Project"] autorelease];
    LPCRow *row=index>=0 ? [rows objectAtIndex:index] : nil;
    if (row && row->kind==RowFile && ![row->key isEqual:PCLibraries]) {
        [[menu addItemWithTitle:@"Open" action:@selector(openSelected:) keyEquivalent:@""] setTarget:self];
        [[menu addItemWithTitle:@"Show in Files" action:@selector(reveal:) keyEquivalent:@""] setTarget:self];
        [menu addItem:[NSMenuItem separatorItem]];
        [[menu addItemWithTitle:@"Rename…" action:@selector(fileRename:) keyEquivalent:@""] setTarget:LPCMenuController()];
        [[menu addItemWithTitle:@"Remove…" action:@selector(projectRemoveFiles:) keyEquivalent:@""] setTarget:LPCMenuController()];
        [menu addItem:[NSMenuItem separatorItem]];
    }
    [[menu addItemWithTitle:@"New File…" action:@selector(fileNew:) keyEquivalent:@""] setTarget:LPCMenuController()];
    [[menu addItemWithTitle:@"Add Files…" action:@selector(projectAddFiles:) keyEquivalent:@""] setTarget:LPCMenuController()];
    return menu;
}

- (void)addDroppedFiles:(NSArray *)paths {
    PCProject *project=[workspace activeProject];
    NSMutableDictionary *groups=[NSMutableDictionary dictionary];
    for (NSString *path in paths) {
        NSString *key=[project categoryKeyForFileType:[path pathExtension]];
        if (!key) key=PCOtherResources;
        if (![groups objectForKey:key]) [groups setObject:[NSMutableArray array] forKey:key];
        [[groups objectForKey:key] addObject:path];
    }
    for (NSString *key in groups) [project addAndCopyFiles:[groups objectForKey:key] forKey:key];
    [workspace setStatus:[NSString stringWithFormat:@"Added %lu file%@",(unsigned long)[paths count],[paths count]==1?@"":@"s"]];
}

- (void)controlTextDidChange:(NSNotification *)note { [self reload]; }
- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)action {
    if (LPCIsCancel(action)) { [filter setStringValue:@""]; [self reload]; return YES; }
    if (sel_isEqual(action,@selector(insertNewline:))) {
        for (NSUInteger i=0; i<[rows count]; i++)
            if (((LPCRow *)[rows objectAtIndex:i])->kind==RowFile) { [self activate:i double:NO]; break; }
        return YES;
    }
    return NO;
}

- (void)addNewFile:(id)sender {
    if (sender!=addButton) [addButton acknowledgePress];
    [NSApp sendAction:@selector(fileNew:) to:LPCMenuController() from:self];
}
- (void)removeSelectedFile:(id)sender {
    if (selected<0 || selected>=(NSInteger)[rows count]) return;
    LPCRow *row=[rows objectAtIndex:selected];
    if (row->kind!=RowFile || [row->key isEqual:PCLibraries]) return;
    if (sender!=removeButton) [removeButton acknowledgePress];
    [NSApp sendAction:@selector(projectRemoveFiles:) to:LPCMenuController() from:self];
}

- (void)drawRect:(NSRect)dirty {
    CGFloat w=NSWidth([self bounds]), h=NSHeight([self bounds]);
    LMPalette p=LMPaletteCurrent();
    [LMRawColor(p.sidebarBg) setFill];
    NSRectFill([self bounds]);
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(w-1,0,1,h));
    NSRectFill(NSMakeRect(0,h-Footer,w-1,1));
    NSUInteger open=[[workspace files] count];
    BOOL rtl=LMViewIsRTL(self);
    NSRect countRect=LMLogicalRect([self bounds],NSMakeRect(w-74,h-Footer+11,62,16),rtl);
    LMDrawLabel([NSString stringWithFormat:@"%lu open",(unsigned long)open],countRect,LMFont(11,NO),LMRawColor(p.muted));
}
@end
