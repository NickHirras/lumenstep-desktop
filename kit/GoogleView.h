// SPDX-License-Identifier: GPL-2.0-or-later
// Compiled into each presentation bundle. The host is the only OAuth client.
#import <AppKit/AppKit.h>

@interface LMGoogleView : NSObject {
    NSArray *rows, *visible;
    NSWindow *window;
    NSTableView *table;
    NSTextView *detail;
    NSTextField *search;
}
+ (void)install:(NSString *)service title:(NSString *)title;
@end

@implementation LMGoogleView
- (NSInteger)numberOfRowsInTableView:(NSTableView *)sender {
    return [visible count];
}
- (id)tableView:(NSTableView *)sender objectValueForTableColumn:(NSTableColumn *)column
            row:(NSInteger)index {
    return [[visible objectAtIndex:index] objectForKey:[column identifier]];
}
- (void)tableViewSelectionDidChange:(NSNotification *)note {
    NSInteger i=[table selectedRow];
    NSString *value=i>=0 && i<[visible count] ?
        [[visible objectAtIndex:i] objectForKey:@"detail"] : @"";
    [detail setString:value];
    [detail scrollRangeToVisible:NSMakeRange(0,0)];
}
- (void)controlTextDidChange:(NSNotification *)note {
    NSString *query=[search stringValue];
    NSMutableArray *matches=[NSMutableArray array];
    for (NSDictionary *row in rows) {
        if (![query length] || [[row objectForKey:@"detail"] rangeOfString:query
            options:NSCaseInsensitiveSearch].location!=NSNotFound) [matches addObject:row];
    }
    [table deselectAll:nil];
    [visible release];
    visible=[matches copy];
    [table reloadData];
    if ([visible count]) {
        [table selectRow:0 byExtendingSelection:NO];
        [table scrollRowToVisible:0];
    } else {
        [detail setString:[rows count] ? @"No matches" : @"No items in this snapshot"];
    }
}
- (void)show:(id)sender {
    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:search];
}
- (void)build:(NSDictionary *)snapshot title:(NSString *)title {
    rows=[[snapshot objectForKey:@"rows"] copy];
    window=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,740,540)
        styleMask:NSTitledWindowMask|NSClosableWindowMask|NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO];
    [window setContentMinSize:NSMakeSize(560,400)];
    [window setTitle:[NSString stringWithFormat:@"%@ — Read only · %@",title,
        [snapshot objectForKey:@"fetched"]]];
    NSView *root=[window contentView];
    search=[[[NSTextField alloc] initWithFrame:NSMakeRect(16,494,708,30)] autorelease];
    [[search cell] setPlaceholderString:@"Search this snapshot"];
    [search setDelegate:(id)self];
    [search setAutoresizingMask:NSViewWidthSizable|NSViewMinYMargin];
    [root addSubview:search];

    NSScrollView *list=[[[NSScrollView alloc] initWithFrame:NSMakeRect(16,292,708,190)] autorelease];
    [list setAutoresizingMask:NSViewWidthSizable|NSViewMinYMargin];
    [list setHasVerticalScroller:YES];
    [list setHasHorizontalScroller:YES];
    table=[[[NSTableView alloc] initWithFrame:[[list contentView] bounds]] autorelease];
    [table setHeaderView:nil];
    [table setRowHeight:25];
    for (NSString *key in [NSArray arrayWithObjects:@"title",@"subtitle",nil]) {
        NSTableColumn *col=[[[NSTableColumn alloc] initWithIdentifier:key] autorelease];
        [col setWidth:336];
        [col setEditable:NO];
        [table addTableColumn:col];
    }
    [table setDataSource:self];
    [table setDelegate:self];
    [list setDocumentView:table];
    [root addSubview:list];

    NSScrollView *reader=[[[NSScrollView alloc] initWithFrame:NSMakeRect(16,16,708,264)] autorelease];
    [reader setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    [reader setHasVerticalScroller:YES];
    detail=[[[NSTextView alloc] initWithFrame:[[reader contentView] bounds]] autorelease];
    [detail setEditable:NO];
    [detail setRichText:NO];
    [detail setFont:[NSFont systemFontOfSize:15]];
    [detail setTextContainerInset:NSMakeSize(12,10)];
    [detail setAutoresizingMask:NSViewWidthSizable];
    [reader setDocumentView:detail];
    [root addSubview:reader];
    [window center];
    [self controlTextDidChange:nil];
}
+ (void)install:(NSString *)service title:(NSString *)title {
    if (!getenv("LUMEN_GOOGLE")) return;
    NSString *path=[NSString stringWithFormat:@"/run/lumen-google/%@.json",service];
    NSData *data=[NSData dataWithContentsOfFile:path];
    if (!data) return;
    id snapshot=[NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![snapshot isKindOfClass:[NSDictionary class]] ||
        ![[snapshot objectForKey:@"rows"] isKindOfClass:[NSArray class]]) return;
    // NSMenuItem doesn't retain its target. Keep one viewer for the app lifetime.
    static LMGoogleView *viewer;
    if (viewer) return;
    viewer=[[self alloc] init];
    [viewer build:snapshot title:title];
    NSMenu *menu=[[[NSMenu alloc] initWithTitle:@"Google"] autorelease];
    id item=[menu addItemWithTitle:title action:@selector(show:) keyEquivalent:@""];
    [item setTarget:viewer];
    NSMenu *main=[NSApp mainMenu];
    id parent=[main addItemWithTitle:@"Google" action:NULL keyEquivalent:@""];
    [main setSubmenu:menu forItem:parent];
}
@end
