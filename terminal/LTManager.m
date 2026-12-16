// SPDX-License-Identifier: GPL-2.0-or-later
#import "LTManager.h"
#import "LTSessionStore.h"
#import "../kit/LumenKit.h"

static NSTextField *managerField(NSView *parent, NSRect rect, NSString *label) {
    NSTextField *field = [[[NSTextField alloc] initWithFrame:rect] autorelease];
    [field setFont:LMFont(13, NO)];
    if (label) {
        [field setEditable:NO];
        [field setSelectable:NO];
        [field setBordered:NO];
        [field setBezeled:NO];
        [field setDrawsBackground:NO];
        [field setTextColor:LMColorMuted()];
        [field setStringValue:label];
        [[field cell] setLineBreakMode:NSLineBreakByTruncatingMiddle];
    }
    [parent addSubview:field];
    return field;
}

static NSButton *managerButton(NSView *parent, NSRect rect, NSString *title, id target, SEL action) {
    NSButton *button = [[[NSButton alloc] initWithFrame:rect] autorelease];
    [button setTitle:title];
    [button setFont:LMFont(13, NO)];
    [button setBezelStyle:NSRoundedBezelStyle];
    [button setTarget:target];
    [button setAction:action];
    [parent addSubview:button];
    return button;
}

static NSScrollView *managerScroll(NSView *parent, NSRect rect) {
    NSScrollView *scroll = [[[NSScrollView alloc] initWithFrame:rect] autorelease];
    [scroll setBorderType:NSLineBorder];
    [scroll setHasVerticalScroller:YES];
    [parent addSubview:scroll];
    return scroll;
}

@interface LTManager (Private)
- (void)tableViewSelectionDidChange:(NSNotification *)note;
@end

@implementation LTManager

- (id)initWithDelegate:(id)appDelegate {
    self = [super init];
    if (!self) return nil;
    delegate = appDelegate;
    queries = [[NSOperationQueue alloc] init];
    [queries setMaxConcurrentOperationCount:2];
    window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 760, 568)
        styleMask:NSTitledWindowMask | NSClosableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setReleasedWhenClosed:NO];
    [window setTitle:@"Running Sessions"];
    [window setBackgroundColor:LMColorWindowBg()];
    [window setDelegate:(id)self];
    [window center];
    NSView *content = [window contentView];
    managerButton(content, NSMakeRect(16, 518, 142, 32), @"This Computer", self, @selector(local:));
    managerField(content, NSMakeRect(176, 521, 38, 22), @"SSH");
    hostField = managerField(content, NSMakeRect(218, 520, 256, 28), nil);
    [[hostField cell] setPlaceholderString:@"user@host or SSH alias"];
    [hostField setDelegate:(id)self];
    [hostField setTarget:self];
    [hostField setAction:@selector(connect:)];
    managerButton(content, NSMakeRect(480, 518, 114, 32), @"Connect", self, @selector(connect:));
    managerButton(content, NSMakeRect(602, 518, 142, 32), @"Refresh", self, @selector(refresh:));
    status = managerField(content, NSMakeRect(18, 484, 724, 24), @"");
    [status setFont:LMFont(13, YES)];
    [status setTextColor:LMColorInk()];

    NSScrollView *list = managerScroll(content, NSMakeRect(18, 314, 724, 164));
    table = [[[NSTableView alloc] initWithFrame:(NSRect){NSZeroPoint, [list contentSize]}] autorelease];
    [table setRowHeight:26];
    [table setAllowsMultipleSelection:NO];
    [table setGridStyleMask:NSTableViewGridNone];
    NSString *keys[] = {@"name", @"command", @"status", @"created"};
    NSString *titles[] = {@"Session", @"Command", @"State", @"Age"};
    CGFloat widths[] = {208, 158, 222, 88};
    for (int i = 0; i < 4; i++) {
        NSTableColumn *column = [[[NSTableColumn alloc] initWithIdentifier:keys[i]] autorelease];
        [[column headerCell] setStringValue:titles[i]];
        [[column dataCell] setFont:LMFont(13, i == 0)];
        [[column dataCell] setLineBreakMode:NSLineBreakByTruncatingTail];
        [column setWidth:widths[i]];
        [column setEditable:NO];
        [table addTableColumn:column];
    }
    [list setDocumentView:table];
    [table setDataSource:(id)self];
    [table setDelegate:(id)self];
    [table setTarget:self];
    [table setDoubleAction:@selector(resume:)];
    detail = managerField(content, NSMakeRect(18, 278, 724, 24), @"");
    NSScrollView *output = managerScroll(content, NSMakeRect(18, 138, 724, 136));
    preview = [[[NSTextView alloc] initWithFrame:(NSRect){NSZeroPoint, [output contentSize]}] autorelease];
    [preview setEditable:NO];
    [preview setRichText:NO];
    [preview setFont:[NSFont userFixedPitchFontOfSize:12]];
    [preview setBackgroundColor:LMRawColor(0x141820)];
    [preview setTextColor:LMRawColor(0xdfe6f0)];
    [preview setTextContainerInset:NSMakeSize(8, 6)];
    [output setDocumentView:preview];

    managerField(content, NSMakeRect(18, 94, 58, 24), @"Name");
    nameField = managerField(content, NSMakeRect(76, 94, 254, 28), nil);
    [nameField setTarget:self];
    [nameField setAction:@selector(rename:)];
    renameButton = managerButton(content, NSMakeRect(338, 92, 112, 32), @"Rename", self, @selector(rename:));
    endButton = managerButton(content, NSMakeRect(608, 92, 136, 32), @"End Session…", self, @selector(end:));
    keepButton = managerButton(content, NSMakeRect(16, 26, 404, 30),
        @"Always keep sessions running when closing", self, @selector(changeKeep:));
    [keepButton setButtonType:NSSwitchButton];
    newButton = managerButton(content, NSMakeRect(436, 24, 162, 36), @"New Session", self, @selector(create:));
    openButton = managerButton(content, NSMakeRect(606, 24, 138, 36), @"Resume", self, @selector(resume:));
    return self;
}

- (void)dealloc {
    [queries cancelAllOperations];
    [queries release];
    [hostField setDelegate:nil];
    [table setDelegate:nil];
    [table setDataSource:nil];
    [window setDelegate:nil];
    [window release];
    [sessions release];
    [host release];
    [super dealloc];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)sender {
    return [sessions count];
}

- (id)tableView:(NSTableView *)sender objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    if (row < 0 || (NSUInteger)row >= [sessions count]) return nil;
    NSDictionary *session = [sessions objectAtIndex:(NSUInteger)row];
    NSString *key = [column identifier];
    id value = [session objectForKey:key];
    if ([key isEqual:@"status"]) {
        NSString *state = [[session objectForKey:@"attached"] boolValue] ? @"Open" : @"Background";
        return [NSString stringWithFormat:@"%@ · %@", state, value];
    }
    if ([key isEqual:@"created"]) {
        NSInteger seconds = MAX(0, [[NSDate date] timeIntervalSince1970] - [value doubleValue]);
        if (seconds < 60) return @"< 1 min";
        if (seconds < 3600) return [NSString stringWithFormat:@"%ld min", (long)(seconds / 60)];
        return [NSString stringWithFormat:@"%ldh %ldm", (long)(seconds / 3600), (long)(seconds % 3600 / 60)];
    }
    return value;
}

- (NSDictionary *)selection {
    NSInteger row = [table selectedRow];
    if (row < 0 || (NSUInteger)row >= [sessions count]) return nil;
    return [sessions objectAtIndex:(NSUInteger)row];
}

// SSH and local session commands run off the event thread. Never apply a
// delayed response to a different host or a different selection.
- (void)performQuery:(NSMutableDictionary *)request {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *action = [request objectForKey:@"action"];
    NSString *sid = [request objectForKey:@"id"];
    NSString *server = [request objectForKey:@"host"];
    NSString *error = nil;
    if ([action isEqual:@"preview"]) {
        NSString *text = [LTSessionStore previewSession:sid host:server];
        // capture-pane includes all unused rows below the shell prompt.
        text = [text stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]];
        if ([text length] > 8192) text = [text substringFromIndex:[text length] - 8192];
        [request setObject:text ?: @"Preview unavailable" forKey:@"preview"];
    } else {
        if ([action isEqual:@"rename"] &&
            ![LTSessionStore renameSession:sid host:server name:[request objectForKey:@"name"]])
            error = @"Could not rename the session. Check the name and try again.";
        if ([action isEqual:@"end"] && ![LTSessionStore endDetachedSession:sid host:server])
            error = @"Could not end the session. It may have been resumed elsewhere.";
        if (!error) {
            NSArray *rows = [LTSessionStore sessionsForHost:server error:&error];
            if (rows) [request setObject:rows forKey:@"rows"];
        }
        if (error) [request setObject:error forKey:@"error"];
    }
    [self performSelectorOnMainThread:@selector(finishQuery:) withObject:request waitUntilDone:NO];
    [pool drain];
}

- (void)clearList {
    [sessions release];
    sessions = nil;
    [table deselectAll:nil];
    [table reloadData];
    [self tableViewSelectionDidChange:nil];
}

- (void)controlTextDidChange:(NSNotification *)note {
    // Never leave actions for a previous machine beside a newly typed host.
    generation++;
    [self clearList];
    [newButton setEnabled:NO];
    [status setStringValue:@"Choose Connect to list sessions on this SSH host, or choose This Computer."];
}

- (void)query:(NSString *)action {
    NSMutableDictionary *request = [NSMutableDictionary dictionary];
    [request setObject:action forKey:@"action"];
    [request setObject:[NSNumber numberWithUnsignedInteger:++generation] forKey:@"generation"];
    if (host) [request setObject:host forKey:@"host"];
    NSString *sid = [[self selection] objectForKey:@"id"];
    if (sid) [request setObject:sid forKey:@"id"];
    if ([action isEqual:@"rename"]) [request setObject:[nameField stringValue] forKey:@"name"];
    if (![action isEqual:@"preview"]) {
        [self clearList];
        [status setStringValue:host ? [NSString stringWithFormat:@"Connecting to %@…", host] : @"Loading sessions…"];
    }
    NSInvocationOperation *op = [[[NSInvocationOperation alloc] initWithTarget:self
        selector:@selector(performQuery:) object:request] autorelease];
    [queries addOperation:op];
}

- (void)tableViewSelectionDidChange:(NSNotification *)note {
    NSDictionary *row = [self selection];
    [nameField setStringValue:[row objectForKey:@"name"] ?: @""];
    [detail setStringValue:[row objectForKey:@"cwd"] ?: @""];
    [nameField setEnabled:row != nil];
    [renameButton setEnabled:row != nil];
    [openButton setEnabled:row != nil];
    BOOL attached = [[row objectForKey:@"attached"] boolValue];
    [openButton setTitle:attached ? @"Bring Here" : @"Resume"];
    [openButton setToolTip:attached ? @"Focus this session or transfer it from its current terminal." : nil];
    [endButton setEnabled:row != nil && !attached];
    [preview setString:row ? @"Loading preview…" : @""];
    if (row) [self query:@"preview"];
}

- (void)finishQuery:(NSDictionary *)request {
    if ([[request objectForKey:@"generation"] unsignedIntegerValue] != generation) return;
    NSString *text = [request objectForKey:@"preview"];
    if (text) {
        if (![[[self selection] objectForKey:@"id"] isEqual:[request objectForKey:@"id"]]) return;
        [preview setString:text];
        [preview scrollRangeToVisible:NSMakeRange([text length], 0)];
        return;
    }
    NSString *error = [request objectForKey:@"error"];
    if (error) {
        [status setStringValue:error];
        [detail setStringValue:host ? @"Session lookup requires a trusted SSH host and key-based login." : @"Try refreshing the list."];
        return;
    }
    NSString *sid = [request objectForKey:@"id"];
    if ([request objectForKey:@"name"] && [delegate respondsToSelector:@selector(session:host:didRename:)])
        [delegate session:sid host:host didRename:[request objectForKey:@"name"]];
    [sessions release];
    sessions = [[request objectForKey:@"rows"] copy];
    [status setStringValue:[NSString stringWithFormat:@"%@  ·  %@", host ?: @"This Computer",
        [sessions count] ? @"Select a session to preview its output" : @"No running sessions"]];
    [table reloadData];
    if ([sessions count]) {
        NSUInteger row = [[sessions valueForKey:@"id"] indexOfObject:sid ?: @""];
        if (row == NSNotFound) row = 0;
        [table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
        [table scrollRowToVisible:row];
    }
}

- (void)refresh:(id)sender {
    [hostField setStringValue:host ?: @""];
    [newButton setEnabled:YES];
    [newButton setTitle:host ? @"New SSH Session" : @"New Session"];
    [self query:@"list"];
}

- (void)local:(id)sender {
    [host release];
    host = nil;
    [self refresh:nil];
}

- (void)connect:(id)sender {
    NSString *input = [[hostField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![input length] || ![LTSessionStore isValidHost:input]) {
        [status setStringValue:@"Enter a valid SSH host or alias."];
        return;
    }
    [host release];
    host = [input copy];
    [self refresh:nil];
}

- (void)changeKeep:(id)sender {
    [[NSUserDefaults standardUserDefaults] setBool:([keepButton state] == NSOnState) forKey:@"LTKeepOnClose"];
}

- (void)show:(id)sender {
    [keepButton setState:[[NSUserDefaults standardUserDefaults] boolForKey:@"LTKeepOnClose"] ? NSOnState : NSOffState];
    [window makeKeyAndOrderFront:nil];
    [self local:nil];
}

- (void)windowWillClose:(NSNotification *)note {
    generation++;
    [preview setString:@""];
}

- (void)create:(id)sender {
    [delegate openSession:nil host:host directory:nil];
    [window close];
}

- (void)resume:(id)sender {
    NSString *sid = [[self selection] objectForKey:@"id"];
    if (!sid) return;
    [delegate openSession:sid host:host directory:nil];
    [window close];
}

- (void)rename:(id)sender {
    if (![self selection]) return;
    NSString *value = [[nameField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![value length] || [value length] > 80 || [value rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].length) {
        [status setStringValue:@"Enter a name with 1 to 80 printable characters."];
        return;
    }
    [nameField setStringValue:value];
    [self query:@"rename"];
}

- (void)end:(id)sender {
    NSDictionary *row = [self selection];
    if (!row || [[row objectForKey:@"attached"] boolValue]) return;
    NSInteger answer = NSRunAlertPanel(@"End Session?", @"Ending “%@” stops its programs and discards its output.",
        @"Cancel", @"End Session", nil, [row objectForKey:@"name"]);
    if (answer == NSAlertAlternateReturn && row == [self selection]) [self query:@"end"];
}
@end
