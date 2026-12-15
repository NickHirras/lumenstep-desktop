// SPDX-License-Identifier: GPL-2.0-or-later
// Compiled into each presentation bundle. The host is the only OAuth client.
#import <AppKit/AppKit.h>

#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

@interface LMGoogleView : NSObject {
    NSArray *rows, *visible, *fields;
    NSString *kind, *file, *caption;
    NSDate *changed;
    NSWindow *editor;
    NSMutableArray *inputs;
    NSDictionary *editing;
    NSButton *first, *second;
    NSWindow *window;
    NSTableView *table;
    NSTextView *detail;
    NSTextField *search;
}
+ (void)install:(NSString *)service title:(NSString *)title;
@end

@implementation LMGoogleView
- (NSDictionary *)selection {
    NSInteger index=[table selectedRow];
    return index>=0 && index<[visible count] ? [visible objectAtIndex:index] : nil;
}
- (NSButton *)button:(NSString *)label inView:(NSView *)parent x:(CGFloat)x action:(SEL)action {
    NSButton *button=[[[NSButton alloc] initWithFrame:NSMakeRect(x,10,116,32)] autorelease];
    [button setTitle:label];
    [button setTarget:self];
    [button setAction:action];
    [parent addSubview:button];
    return button;
}
- (void)refresh:(id)sender {
    if (![window isVisible]) return;
    NSDictionary *attrs=[[NSFileManager defaultManager] attributesOfItemAtPath:file error:NULL];
    if ([changed isEqual:[attrs fileModificationDate]]) return;
    NSData *data=[NSData dataWithContentsOfFile:file];
    if (!data) return;
    NSDictionary *snapshot=[NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![snapshot isKindOfClass:[NSDictionary class]] ||
        ![[snapshot objectForKey:@"rows"] isKindOfClass:[NSArray class]]) return;
    [changed release];
    changed=[[attrs fileModificationDate] copy];
    [window setTitle:[NSString stringWithFormat:@"%@ — %@ · %@ · %@",caption,
        [snapshot objectForKey:@"account"],[snapshot objectForKey:@"status"],[snapshot objectForKey:@"fetched"]]];
    if ([rows isEqual:[snapshot objectForKey:@"rows"]]) return;
    NSString *selected=[[[[self selection] objectForKey:@"id"] copy] autorelease];
    [rows release];
    rows=[[snapshot objectForKey:@"rows"] copy];
    [self controlTextDidChange:nil];
    for (NSInteger i=0;i<[visible count];i++) {
        if ([selected isEqual:[[visible objectAtIndex:i] objectForKey:@"id"]]) {
            [table selectRow:i byExtendingSelection:NO];
            [table scrollRowToVisible:i];
            break;
        }
    }
}
- (BOOL)request:(NSString *)action item:(NSDictionary *)item values:(NSArray *)values {
    NSMutableDictionary *cmd=[NSMutableDictionary dictionaryWithObjectsAndKeys:
        kind,@"service",action,@"action",nil];
    if (item) {
        [cmd setObject:[item objectForKey:@"id"] forKey:@"id"];
        [cmd setObject:[item objectForKey:@"version"] forKey:@"version"];
    }
    if (values) [cmd setObject:values forKey:@"values"];
    NSMutableData *data=[NSMutableData dataWithData:[NSJSONSerialization dataWithJSONObject:cmd options:0 error:NULL]];
    [data appendBytes:"\n" length:1];
    int fd=socket(AF_UNIX,SOCK_STREAM|SOCK_CLOEXEC,0);
    BOOL accepted=NO;
    if (fd>=0) {
        struct sockaddr_un address={.sun_family=AF_UNIX};
        NSString *socketPath=[[file stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"accounts.sock"];
        const char *path=[socketPath fileSystemRepresentation];
        if (strlen(path)>=sizeof(address.sun_path)) { close(fd); return NO; }
        strcpy(address.sun_path,path);
        struct timeval limit={1,0};
        setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&limit,sizeof(limit));
        setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&limit,sizeof(limit));
        char response[3];
        accepted=connect(fd,(struct sockaddr *)&address,sizeof(address))==0 &&
            send(fd,[data bytes],[data length],MSG_NOSIGNAL)==[data length] &&
            recv(fd,response,3,MSG_WAITALL)==3 && !memcmp(response,"OK\n",3);
        close(fd);
    }
    if (!accepted) {
        NSRunAlertPanel(@"Online Accounts",@"Could not confirm the request. Check the fields, sync status and outbox before trying again.",@"OK",nil,nil);
    } else {
        [window setTitle:[caption stringByAppendingString:[action isEqual:@"sync"] ?
            @" — Refresh requested" : @" — Queued for host review"]];
        [changed release]; changed=nil;
    }
    return accepted;
}
- (void)syncNow:(id)sender { [self request:@"sync" item:nil values:nil]; }
- (void)toggle:(id)sender {
    NSDictionary *item=[self selection];
    if (!item || [[item objectForKey:@"restricted"] boolValue]) return;
    NSString *action=@"delete";
    if ([kind isEqual:@"mail"]) {
        if (sender==first) action=[[item objectForKey:@"unread"] boolValue] ? @"read" : @"unread";
        else action=[[item objectForKey:@"star"] boolValue] ? @"unstar" : @"star";
    }
    [self request:action item:item values:nil];
}
- (void)save:(id)sender {
    NSMutableArray *values=[NSMutableArray array];
    for (id field in inputs) {
        [values addObject:[field isKindOfClass:[NSTextView class]] ? [field string] : [field stringValue]];
    }
    NSString *action=[kind isEqual:@"mail"] ? @"send" : (editing ? @"edit" : @"create");
    if ([self request:action item:editing values:values]) [editor close];
}
- (void)compose:(id)sender {
    if ([editor isVisible]) { [editor makeKeyAndOrderFront:nil]; return; }
    [editing release];
    editing=sender==first ? [[self selection] retain] : nil;
    if (sender==first && (!editing || [[editing objectForKey:@"restricted"] boolValue])) return;
    BOOL mail=[kind isEqual:@"mail"];
    if (!editor) {
        editor=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,590,330)
            styleMask:NSTitledWindowMask|NSClosableWindowMask backing:NSBackingStoreBuffered defer:NO];
        [editor setReleasedWhenClosed:NO];
        inputs=[[NSMutableArray alloc] init];
        NSView *root=[editor contentView];
        for (NSInteger i=0;i<[fields count];i++) {
            CGFloat y=274-i*54;
            NSTextField *label=[[[NSTextField alloc] initWithFrame:NSMakeRect(16,y,114,26)] autorelease];
            [label setEditable:NO]; [label setBezeled:NO]; [label setDrawsBackground:NO];
            [label setStringValue:[fields objectAtIndex:i]];
            [root addSubview:label];
            if (mail && i==2) {
                NSScrollView *scroll=[[[NSScrollView alloc] initWithFrame:NSMakeRect(132,55,440,142)] autorelease];
                [scroll setHasVerticalScroller:YES];
                NSTextView *body=[[[NSTextView alloc] initWithFrame:[[scroll contentView] bounds]] autorelease];
                [body setRichText:NO];
                [scroll setDocumentView:body]; [root addSubview:scroll]; [inputs addObject:body];
            } else {
                NSTextField *field=[[[NSTextField alloc] initWithFrame:NSMakeRect(132,y,440,30)] autorelease];
                if ([kind isEqual:@"calendar"] && (i==1 || i==2))
                    [[field cell] setPlaceholderString:@"YYYY-MM-DD or 2027-01-15T14:00:00-06:00"];
                [root addSubview:field]; [inputs addObject:field];
            }
        }
        [self button:mail ? @"Queue send" : @"Queue save" inView:root x:456 action:@selector(save:)];
        [editor center];
    }
    [editor setTitle:[NSString stringWithFormat:@"%@ — %@",caption,editing ? @"Edit" : @"New"]];
    for (NSInteger i=0;i<[inputs count];i++) {
        id field=[inputs objectAtIndex:i];
        if ([field isKindOfClass:[NSTextView class]]) [field setString:@""];
        else [field setStringValue:editing ? [[editing objectForKey:@"values"] objectAtIndex:i] : @""];
    }
    [editor makeKeyAndOrderFront:nil];
    [editor makeFirstResponder:[inputs firstObject]];
}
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
    NSDictionary *item=[self selection];
    BOOL enabled=item && ![[item objectForKey:@"restricted"] boolValue];
    [first setEnabled:enabled]; [second setEnabled:enabled];
    if ([kind isEqual:@"mail"]) {
        [first setTitle:[[item objectForKey:@"unread"] boolValue] ? @"Mark read" : @"Mark unread"];
        [second setTitle:[[item objectForKey:@"star"] boolValue] ? @"Unstar" : @"Star"];
    }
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
    if (fields) [self refresh:nil];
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
    fields=[[snapshot objectForKey:@"fields"] copy];
    if (fields) {
        BOOL mail=[kind isEqual:@"mail"];
        [self button:@"Sync now" inView:root x:16 action:@selector(syncNow:)];
        [self button:mail ? @"Compose" : @"New" inView:root x:144 action:@selector(compose:)];
        first=[self button:mail ? @"Mark read" : @"Edit" inView:root x:272
                    action:mail ? @selector(toggle:) : @selector(compose:)];
        second=[self button:mail ? @"Star" : @"Delete" inView:root x:400 action:@selector(toggle:)];
        [first setEnabled:NO]; [second setEnabled:NO];
        [NSTimer scheduledTimerWithTimeInterval:2 target:self selector:@selector(refresh:) userInfo:nil repeats:YES];
    }
    search=[[[NSTextField alloc] initWithFrame:NSMakeRect(16,494,708,30)] autorelease];
    [[search cell] setPlaceholderString:fields ? @"Search Google data" : @"Search this snapshot"];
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

    NSScrollView *reader=[[[NSScrollView alloc] initWithFrame:NSMakeRect(16,fields ? 54 : 16,708,fields ? 226 : 264)] autorelease];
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
    const char *base=getenv("LUMEN_GOOGLE_DIR");
    NSString *dir=base ? [NSString stringWithUTF8String:base] : @"/run/lumen-google";
    NSString *path=[dir stringByAppendingPathComponent:[service stringByAppendingString:@".json"]];
    NSData *data=[NSData dataWithContentsOfFile:path];
    if (!data) return;
    id snapshot=[NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![snapshot isKindOfClass:[NSDictionary class]] ||
        ![[snapshot objectForKey:@"rows"] isKindOfClass:[NSArray class]]) return;
    // NSMenuItem doesn't retain its target. Keep one viewer for the app lifetime.
    static LMGoogleView *viewer;
    if (viewer) return;
    if ([snapshot objectForKey:@"fields"] && [service isEqual:@"mail"]) title=@"Gmail Inbox and Sent";
    viewer=[[self alloc] init];
    viewer->kind=[service copy];
    viewer->file=[path copy];
    viewer->caption=[title copy];
    [viewer build:snapshot title:title];
    NSMenu *menu=[[[NSMenu alloc] initWithTitle:@"Google"] autorelease];
    id item=[menu addItemWithTitle:title action:@selector(show:) keyEquivalent:@""];
    [item setTarget:viewer];
    NSMenu *main=[NSApp mainMenu];
    id parent=[main addItemWithTitle:@"Google" action:NULL keyEquivalent:@""];
    [main setSubmenu:menu forItem:parent];
}
@end
