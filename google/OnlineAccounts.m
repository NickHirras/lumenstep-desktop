// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenChoice.h"

#import "../kit/LumenViewport.h"

// The panel receives account metadata and source identifiers only. GOA owns login.
@interface OnlineAccounts : NSObject {
    NSWindow *window;
    NSView *form;
    NSPopUpButton *accounts, *calendar, *contacts;
    NSButton *services[4], *start, *syncNow, *mount, *remove;
    NSTextField *note, *status;
    NSArray *records;
    NSString *active;
    BOOL busy;
}
@end

@implementation OnlineAccounts
- (id)add:(id)view frame:(NSRect)frame {
    [view setFrame:frame];
    if (frame.origin.x>=318) [view setAutoresizingMask:NSViewMinXMargin];
    else if (frame.size.width>=382) [view setAutoresizingMask:NSViewWidthSizable];
    [form addSubview:view];
    return [view autorelease];
}
- (NSTextField *)text:(NSString *)text y:(int)y size:(int)size {
    NSTextField *field=[self add:[NSTextField new] frame:NSMakeRect(28,y,565,26)];
    [field setBezeled:NO]; [field setEditable:NO]; [field setSelectable:NO]; [field setDrawsBackground:NO];
    [field setFont:size>16 ? [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size]];
    [field setStringValue:text];
    return field;
}
- (NSButton *)button:(NSString *)title x:(int)x y:(int)y width:(int)w action:(SEL)action {
    NSButton *button=[self add:[NSButton new] frame:NSMakeRect(x,y,w,32)];
    [button setTitle:title]; [button setTarget:self]; [button setAction:action];
    return button;
}
- (NSDictionary *)selected {
    NSInteger index=[accounts indexOfSelectedItem];
    return index>=0 && index<[records count] ? [records objectAtIndex:index] : nil;
}
- (NSString *)service:(NSInteger)i {
    return [[NSArray arrayWithObjects:@"mail",@"calendar",@"contacts",@"files",nil] objectAtIndex:i];
}
- (void)select:(id)sender {
    NSDictionary *account=[self selected];
    BOOL running=[active length]>0;
    BOOL current=running && [active isEqual:[account objectForKey:@"id"]];
    [accounts setEnabled:!busy && [records count]>0];
    for (int i=0;i<4;i++) {
        NSString *key=[self service:i];
        BOOL on=[[account objectForKey:@"enabled"] containsObject:key];
        BOOL available=on || [[account objectForKey:@"disabled"] containsObject:key];
        [services[i] setState:on ? NSOnState : NSOffState];
        [services[i] setEnabled:!busy && !running && available && ![[account objectForKey:@"locked"] boolValue]];
        if (i==1 || i==2) {
            NSPopUpButton *box=i==1 ? calendar : contacts;
            id previous=[[[box selectedItem] representedObject] retain];
            [box removeAllItems];
            for (NSDictionary *entry in [account objectForKey:key]) {
                NSString *title=[entry objectForKey:@"name"];
                if ([box indexOfItemWithTitle:title]>=0)
                    title=[NSString stringWithFormat:@"%@ (%ld)",title,(long)[box numberOfItems]+1];
                [box addItemWithTitle:title];
                [[box lastItem] setRepresentedObject:[entry objectForKey:@"id"]];
                if ([previous isEqual:[entry objectForKey:@"id"]]) [box selectItem:[box lastItem]];
            }
            [previous release];
            if (![box numberOfItems]) [box addItemWithTitle:on ? @"Waiting for Evolution · Reload" : @"Disabled"];
            [box setEnabled:!busy && on && !running];
        }
    }
    [start setTitle:running ? @"Stop sync" : @"Start sync"];
    [start setEnabled:!busy && (running || account!=nil)];
    [syncNow setEnabled:!busy && current];
    BOOL backend=[[account objectForKey:@"drive_backend"] boolValue];
    [mount setTitle:account && !backend ? @"Backend missing" : @"Mount in Files"];
    [mount setEnabled:!busy && backend && [services[3] state]==NSOnState];
    [remove setEnabled:!busy && !running && account && ![[account objectForKey:@"locked"] boolValue]];
    if (!account) [note setStringValue:@"Add a Google account, then choose Reload."];
    else if ([[account objectForKey:@"attention"] boolValue]) [note setStringValue:@"Sign in again through Manage Accounts."];
    else if (running && !current) [note setStringValue:@"Stop the active account before switching."];
    else if (sender) [note setStringValue:@"Service switches also affect other apps using this account."];
}
- (void)complete:(NSDictionary *)result {
    busy=NO;
    if ([result objectForKey:@"accounts"]) {
        NSString *previous=[[[self selected] objectForKey:@"id"] retain];
        [records release]; records=[[result objectForKey:@"accounts"] copy];
        [active release]; active=[[result objectForKey:@"active"] copy];
        [accounts removeAllItems];
        for (NSDictionary *record in records) {
            NSString *name=[record objectForKey:@"email"];
            if ([accounts indexOfItemWithTitle:name]>=0)
                name=[NSString stringWithFormat:@"%@ (%ld)",name,(long)[accounts numberOfItems]+1];
            [accounts addItemWithTitle:name];
            if ([(previous ?: active) isEqual:[record objectForKey:@"id"]]) [accounts selectItem:[accounts lastItem]];
        }
        [previous release];
        if (![records count]) [accounts addItemWithTitle:@"No connected Google accounts"];
        [status setStringValue:[result objectForKey:@"status"] ?: @""];
    }
    [self select:nil];
    NSString *message=[result objectForKey:@"error"] ?: [result objectForKey:@"note"];
    if ([message length]) [note setStringValue:message];
    else if ([records count]) [self select:self];
}
- (void)execute:(NSArray *)arguments {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    id result=nil;
    @try {
        NSTask *task=[[[NSTask alloc] init] autorelease];
        NSPipe *pipe=[NSPipe pipe];
        [task setLaunchPath:@"/usr/bin/python3"];
        [task setArguments:[[NSArray arrayWithObjects:@"-B",@"-E",@"-s",
            @"/usr/lib/lumenstep/google/goa_control.py",nil] arrayByAddingObjectsFromArray:arguments]];
        [task setStandardOutput:pipe];
        [task launch];
        NSData *data=[[pipe fileHandleForReading] readDataToEndOfFile];
        [task waitUntilExit];
        if ([data length]) result=[NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    } @catch (NSException *error) { result=nil; }
    if (![result isKindOfClass:[NSDictionary class]])
        result=[NSDictionary dictionaryWithObject:@"Unable to start the Online Accounts service." forKey:@"error"];
    [self performSelectorOnMainThread:@selector(complete:) withObject:result waitUntilDone:YES];
    [pool drain];
}
- (void)request:(NSArray *)args {
    if (busy) return;
    busy=YES; [self select:nil];
    [note setStringValue:@"Checking account services…"];
    [self performSelectorInBackground:@selector(execute:) withObject:args];
}
- (void)reload:(id)sender { [self request:[NSArray arrayWithObject:@"list"]]; }
- (void)manage:(id)sender {
    [NSTask launchedTaskWithLaunchPath:@"/usr/bin/gnome-online-accounts-gtk" arguments:[NSArray array]];
    [note setStringValue:@"Finish sign-in in Online Accounts, then choose Reload."];
}
- (void)action:(id)sender {
    NSString *key=[[self selected] objectForKey:@"id"];
    if (sender==start && [active length]) [self request:[NSArray arrayWithObject:@"stop"]];
    else if (sender==start) [self request:[NSArray arrayWithObjects:@"start",key,
        [[calendar selectedItem] representedObject] ?: @"",[[contacts selectedItem] representedObject] ?: @"",nil]];
    else if (sender==syncNow) [self request:[NSArray arrayWithObject:@"refresh"]];
    else if (sender==mount) [self request:[NSArray arrayWithObjects:@"mount",key,nil]];
    else if (sender==remove) {
        if (NSRunAlertPanel(@"Remove this Google account?",@"This disconnects %@ from all apps using GNOME Online Accounts and erases LumenStep’s local queue. Google data stays online.",
            @"Cancel",@"Remove",nil,[[self selected] objectForKey:@"email"])==NSAlertAlternateReturn)
            [self request:[NSArray arrayWithObjects:@"remove",key,nil]];
    } else [self request:[NSArray arrayWithObjects:@"toggle",key,[self service:[sender tag]],
                                                       [sender state]==NSOnState ? @"on" : @"off",nil]];
}
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    window=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,620,538)
        styleMask:NSTitledWindowMask|NSClosableWindowMask|NSResizableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"System Settings — Online Accounts"];
    [window setReleasedWhenClosed:NO];
    [window setContentMinSize:NSMakeSize(400,260)];
    NSRect bounds=[[window contentView] bounds];
    form=[[[NSView alloc] initWithFrame:bounds] autorelease];
    [window setContentView:[[[LMViewport alloc] initWithSurface:form
        minimum:bounds.size limit:900] autorelease]];
    [self text:@"Online Accounts" y:484 size:22];
    NSButton *manage=[self button:@"Manage Accounts…" x:318 y:482 width:176 action:@selector(manage:)];
    [self button:@"Reload" x:502 y:482 width:90 action:@selector(reload:)];
    accounts=[self add:[LMChoice new] frame:NSMakeRect(28,432,564,34)];
    [accounts setTarget:self]; [accounts setAction:@selector(select:)];
    NSArray *names=[NSArray arrayWithObjects:@"Mail",@"Calendar",@"Contacts",@"Google Drive",nil];
    for (int i=0;i<4;i++) {
        services[i]=[self button:[names objectAtIndex:i] x:28 y:374-i*48 width:176 action:@selector(action:)];
        [services[i] setButtonType:NSSwitchButton]; [services[i] setTag:i];
    }
    calendar=[self add:[LMChoice new] frame:NSMakeRect(210,326,382,32)];
    contacts=[self add:[LMChoice new] frame:NSMakeRect(210,278,382,32)];
    mount=[self button:@"Mount in Files" x:210 y:230 width:172 action:@selector(action:)];
    note=[self text:@"" y:172 size:13]; [note setFrameSize:NSMakeSize(564,44)];
    status=[self text:@"" y:78 size:13]; [status setFrameSize:NSMakeSize(564,82)];
    start=[self button:@"Start sync" x:28 y:26 width:130 action:@selector(action:)];
    syncNow=[self button:@"Sync now" x:168 y:26 width:130 action:@selector(action:)];
    remove=[self button:@"Remove account…" x:414 y:26 width:178 action:@selector(action:)];
    [window setInitialFirstResponder:manage];
    [window center]; [window makeKeyAndOrderFront:nil]; [self reload:nil];
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app { return YES; }
@end

int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    [NSApplication sharedApplication];
    OnlineAccounts *delegate=[OnlineAccounts new];
    [NSApp setDelegate:delegate];
    [NSApp run];
    [delegate release]; [pool drain]; return 0;
}
