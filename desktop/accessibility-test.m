// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenAccessibleCollection.h"
#import "../kit/LumenBar.inc"
#import "../kit/LumenProgress.inc"
#import "../kit/LumenChoice.h"

// Just three visible items in a potentially large model. Never publish the
// private identifiers. Real controls can coexist with the painted rows.
@interface Collection : NSView <LMAccessibleCollection> {
    NSArray *ids;
    NSIndexSet *selection;
    NSUInteger cursor, first, largeQueries;
    BOOL grid, disabled, byDate;
    NSTextField *search;
}
@end
// LumenKit reviews are child views with this role.
@interface Sheet : NSView
@end
@implementation Sheet
- (NSString *)accessibilityRole { return NSAccessibilitySheetRole; }
- (NSString *)accessibilityLabel { return @"Review"; }
@end
static LMChoice *fruit(NSRect frame) {
    LMChoice *choice = [[[LMChoice alloc] initWithFrame:frame pullsDown:NO] autorelease];
    [choice setAutoenablesItems:NO];
    [choice setToolTip:@"Fruit"];
    [choice addItemsWithTitles:[NSArray arrayWithObjects:@"Apple", @"Banana", @"Cherry", nil]];
    [[choice itemAtIndex:1] setEnabled:NO];
    return choice;
}
@implementation Collection
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        ids = [[NSArray alloc] initWithObjects:@"private-fixture-A", @"private-fixture-B",
            @"private-fixture-C", @"private-fixture-D", nil];
        selection = [[NSIndexSet alloc] initWithIndex:0];
        search = [[NSTextField alloc] initWithFrame:NSMakeRect(10, 130, 230, 28)];
        [search setToolTip:@"Search samples"];
        [self addSubview:search];
        [search release];
        [search setHidden:YES];
    }
    return self;
}
- (void)dealloc {
    [selection release];
    [ids release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)isEnabled { return !disabled; }
- (NSString *)accessibilityLabel { return @"Samples"; }
- (NSArray *)lumenAccessibilityItemIDs { return ids; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    // An eager walk (including one triggered by the AT-SPI cache) fails.
    if ([ids count] == 10000 && ++largeQueries > 500) abort();
    return [NSString stringWithFormat:@"Sample %@",
            [[ids objectAtIndex:i] substringFromIndex:[@"private-fixture-" length]]];
}
- (NSRect)lumenAccessibilityFrameAtIndex:(NSUInteger)i {
    if (i < first || i >= first + 3) return NSZeroRect;
    return grid ? NSMakeRect(10 + (i-first)*108, 8, 104, 100) : NSMakeRect(10, 8 + (i-first)*38, 320, 36);
}
- (NSIndexSet *)lumenAccessibilitySelection { return selection; }
- (NSUInteger)lumenAccessibilityFocusIndex { return cursor; }
- (BOOL)lumenAccessibilityIsGrid { return grid; }
- (void)changed {
    [self setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(self);
}
- (BOOL)lumenAccessibilitySetSelection:(NSIndexSet *)indexes {
    [selection release];
    selection = [indexes copy];
    [self changed];
    return YES;
}
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)i {
    if (![[self window] makeFirstResponder:self]) return NO;
    cursor = i;
    if (i < first || i >= first + 3) first = i;
    [self changed];
    return YES;
}
- (BOOL)lumenAccessibilityActivateAtIndex:(NSUInteger)i {
    [[self window] setTitle:[@"Opened " stringByAppendingString:[self lumenAccessibilityLabelAtIndex:i]]];
    return YES;
}
// Shift+F10 opens this through the theme. The menu keeps the keyboard focus here.
- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event {
    BOOL inSheet = [[self superview] isKindOfClass:[Sheet class]];
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Sample actions"] autorelease];
    NSMenu *sort = [[[NSMenu alloc] initWithTitle:@"Sort By"] autorelease];
    [menu setAutoenablesItems:NO];
    [sort setAutoenablesItems:NO];
    [[menu addItemWithTitle:inSheet ? @"Close Review" : @"Review" action:inSheet ? @selector(closeReview:) :
        @selector(review:) keyEquivalent:@""] setTarget:self];
    [menu addItem:[NSMenuItem separatorItem]];
    [[menu addItemWithTitle:@"Unavailable" action:@selector(review:) keyEquivalent:@""] setEnabled:NO];
    [menu setSubmenu:sort forItem:[menu addItemWithTitle:@"Sort By" action:NULL keyEquivalent:@""]];
    for (NSString *name in [NSArray arrayWithObjects:@"Name", @"Date", nil]) {
        NSMenuItem *item = [sort addItemWithTitle:name action:@selector(sort:) keyEquivalent:@""];
        [item setTarget:self];
        [item setState:[name isEqual:@"Date"] == byDate ? NSOnState : NSOffState];
    }
    return menu;
}
- (void)sort:(NSMenuItem *)item { byDate = [[item title] isEqual:@"Date"]; }
- (void)review:(id)sender {
    NSView *content = [[self window] contentView];
    Sheet *sheet = [[[Sheet alloc] initWithFrame:[content bounds]] autorelease];
    Collection *view = [[[Collection alloc] initWithFrame:NSMakeRect(14, 130, 352, 180)] autorelease];
    [sheet addSubview:view];
    [sheet addSubview:fruit(NSMakeRect(14, 90, 160, 28))];
    [content addSubview:sheet];
    [[self window] makeFirstResponder:view];
}
- (void)closeReview:(id)sender {
    NSView *sheet = [self superview], *content = [sheet superview];
    [[self window] makeFirstResponder:[[content subviews] objectAtIndex:0]];
    [sheet removeFromSuperview];
}
- (void)keyDown:(NSEvent *)event {
    NSString *key = [event charactersIgnoringModifiers];
    if ([key length] && [key characterAtIndex:0] == NSDownArrowFunctionKey) {
        [self lumenAccessibilityFocusAtIndex:MIN(cursor+1, [ids count]-1)];
    } else if ([key isEqual:@"g"]) grid = !grid;
    else if ([key isEqual:@"d"]) disabled = !disabled;
    else if ([key isEqual:@"s"]) [search setHidden:![search isHidden]];
    else if ([key isEqual:@"r"]) {
        NSArray *old = ids;
        ids = [[[old reverseObjectEnumerator] allObjects] retain];
        cursor = [ids count]-cursor-1;
        first = 0;
        NSMutableIndexSet *next = [NSMutableIndexSet indexSet];
        NSUInteger i;
        for (i = [selection firstIndex]; i != NSNotFound; i = [selection indexGreaterThanIndex:i])
            [next addIndex:[ids count]-i-1];
        [self lumenAccessibilitySetSelection:next];
        [old release];
    } else if ([key isEqual:@"x"]) {
        NSMutableArray *next = [ids mutableCopy];
        [next removeObjectAtIndex:cursor];
        [ids release];
        ids = next;
        first = cursor = 0;
        [self lumenAccessibilitySetSelection:[NSIndexSet indexSet]];
    } else if ([key isEqual:@"u"]) {
        [ids release];
        ids = [[NSArray alloc] initWithObjects:@"private-fixture-A", @"private-fixture-A", nil];
    } else if ([key isEqual:@"l"]) {
        NSMutableArray *next = [NSMutableArray array];
        NSUInteger i;
        for (i = 0; i < 10000; i++)
            [next addObject:[NSString stringWithFormat:@"private-fixture-%lu", (unsigned long)i]];
        [ids release];
        ids = [next copy];
        first = cursor = 0;
    }
    [self changed];
}
- (void)drawRect:(NSRect)dirty {
    NSUInteger i;
    for (i = first; i < MIN(first+3, [ids count]); i++) {
        NSRect frame = [self lumenAccessibilityFrameAtIndex:i];
        if ([selection containsIndex:i]) {
            [[NSColor selectedControlColor] set];
            NSRectFill(frame);
        }
        if (cursor == i && [[self window] firstResponder] == self) {
            [[NSColor keyboardFocusIndicatorColor] set];
            NSFrameRectWithWidth(frame, 2);
        }
        [[self lumenAccessibilityLabelAtIndex:i] drawAtPoint:NSMakePoint(frame.origin.x+10, frame.origin.y+9)
            withAttributes:nil];
    }
}
@end

// Exercise the shared field editor with a real secure cell.
@interface Fixture : NSObject <NSTextFieldDelegate, LMSplitButtonMenuProvider> {
    NSWindow *fixtureWindow;
    LMSplitButton *exportSplit;
}
@end
@implementation Fixture
- (void)exportPrimary:(id)sender { [fixtureWindow setTitle:@"Exported Primary"]; }
- (void)exportCSV:(id)sender { [fixtureWindow setTitle:@"Exported CSV"]; }
- (void)exportArchive:(id)sender { [fixtureWindow setTitle:@"Exported Archive"]; }
- (void)saveCopy:(id)sender { [fixtureWindow setTitle:@"Saved Copy"]; }
- (NSMenu *)menuForSplitButton:(LMSplitButton *)splitButton {
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Export options"] autorelease];
    [menu setAutoenablesItems:NO];
    NSMenuItem *csv = [menu addItemWithTitle:@"Export CSV" action:@selector(exportCSV:) keyEquivalent:@"e"];
    [csv setTarget:self];
    NSMenuItem *arc = [menu addItemWithTitle:@"Export Archive" action:@selector(exportArchive:) keyEquivalent:@""];
    [arc setTarget:self];
    [arc setEnabled:NO];
    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *copy = [menu addItemWithTitle:@"Save Copy…" action:@selector(saveCopy:) keyEquivalent:@"S"];
    [copy setTarget:self];
    return menu;
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 360, 200)
        styleMask:NSTitledWindowMask | NSClosableWindowMask backing:NSBackingStoreBuffered defer:NO];
    fixtureWindow = window;
    [window setTitle:@"Secure fixture"];
    NSSecureTextField *password = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(16, 80, 300, 36)];
    [password setDelegate:self];
    [password setTarget:self];
    [password setAction:@selector(showCollection:)];
    [password setStringValue:@"private-fixture"];
    [password setToolTip:@"private-fixture"];
    [[window contentView] addSubview:password];
    [window center];
    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:password];
    [password release];
}
- (void)showCollection:(id)sender {
    NSWindow *window = [sender window];
    [window setContentSize:NSMakeSize(380, 364)];
    NSView *content = [[[NSView alloc] initWithFrame:NSMakeRect(0, 0, 380, 364)] autorelease];
    Collection *view = [[[Collection alloc] initWithFrame:NSMakeRect(14, 130, 352, 180)] autorelease];
    [content addSubview:view];
    exportSplit = [[[LMSplitButton alloc] initWithFrame:NSMakeRect(24, 320, 148, 32)
        title:@"Export" target:self action:@selector(exportPrimary:)] autorelease];
    [exportSplit setPrimary:YES];
    [exportSplit setPrimaryLabel:@"Export sample"];
    [exportSplit setMenuLabel:@"Export options"];
    [exportSplit setMenuProvider:self];
    [content addSubview:exportSplit];
    NSTableView *table = [[[NSTableView alloc] initWithFrame:NSMakeRect(24, 12, 320, 108)] autorelease];
    [table setRowHeight:32];
    [table setHeaderView:nil];
    for (NSString *name in [NSArray arrayWithObjects:@"City", @"Password", @"Hidden", nil]) {
        NSTableColumn *column = [[[NSTableColumn alloc] initWithIdentifier:name] autorelease];
        [column setWidth:[name isEqual:@"City"] ? 180 : 60];
        if ([name isEqual:@"Password"])
            [column setDataCell:[[[NSSecureTextFieldCell alloc] initTextCell:@""] autorelease]];
        if ([name isEqual:@"Hidden"]) {
            [column setMinWidth:0];
            [column setWidth:0];
            [column setHidden:YES];
        }
        [table addTableColumn:column];
    }
    [table setDataSource:(id)self];
    [content addSubview:table];
    LMProgress *progress = [[[LMProgress alloc] initWithFrame:NSMakeRect(24,120,320,10)] autorelease];
    [progress setCompleted:2 total:5 label:@"Copy files"];
    [content addSubview:progress];
    [window setContentView:content];
    [window setTitle:@"Collections"];
    [window makeFirstResponder:view];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table { return 3; }
- (id)tableView:(NSTableView *)table objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)i {
    return [[column identifier] isEqual:@"City"] ?
        [[NSArray arrayWithObjects:@"Oslo", @"Zürich", @"Kyoto", nil] objectAtIndex:i] : @"private-fixture";
}
- (void)controlTextDidChange:(NSNotification *)notification {
    [[[notification object] window] setTitle:@"Input received"];
}
@end

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    [NSApp setDelegate:[Fixture new]];
    [NSApp run];
    [pool drain];
    return 0;
}
