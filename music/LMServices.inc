// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenForm.inc"
#include <sys/socket.h>
#include <sys/un.h>

@interface LMMusicController (Connection) <LMFormDelegate>
@end

@implementation LMMusicController (Services)
- (void)goServices:(id)sender { [self selectSection:LMViewServices]; }
- (void)nowPlaying:(id)sender {
    const char *path=getenv("LUMEN_MEDIA_KEYS_SOCK");
    struct sockaddr_un addr={.sun_family=AF_UNIX};
    const char *runtime=getenv("LUMEN_RUN")?:getenv("XDG_RUNTIME_DIR");
    int n=path?snprintf(addr.sun_path,sizeof(addr.sun_path),"%s",path):
        snprintf(addr.sun_path,sizeof(addr.sun_path),"%s/media-keys.sock",runtime?:"");
    int fd=socket(AF_UNIX,SOCK_DGRAM|SOCK_NONBLOCK|SOCK_CLOEXEC,0);
    if (fd<0 || n>=sizeof(addr.sun_path) || sendto(fd,"now-playing",11,0,(void *)&addr,sizeof(addr))!=11)
        [self showToast:@"Now Playing requires the LumenStep desktop"];
    if (fd>=0) close(fd);
}
- (NSArray *)serviceRows {
    if (serverAccount) return serverRows;
    NSString *names[]={@"Spotify",@"Apple Music",@"YouTube Music",@"Audible",@"Navidrome",@"Jellyfin",@"Audiobookshelf"};
    NSString *descriptions[]={@"Music and podcasts",@"Music and radio",@"Music and videos",@"Audiobooks and podcasts",
        @"Stream your Subsonic music library",@"Browse music on your media server",@"Listen to books by chapter"};
    NSString *sites[]={@"https://open.spotify.com/",@"https://music.apple.com/",@"https://music.youtube.com/",@"https://www.audible.com/library"};
    NSMutableArray *rows=[NSMutableArray array];
    for (int i=0;i<7;i++) {
        NSDictionary *record=[NSDictionary dictionaryWithObjectsAndKeys:@"portal",@"kind",names[i],@"title",
            descriptions[i],@"artist",i<4?sites[i]:@"",@"url",i<4?@"Open in browser":@"Connect…",@"detail",
            [NSString stringWithFormat:@"%064d",i+1],@"id",nil];
        [rows addObject:[LMTrack source:record directory:nil]];
    }
    return rows;
}
- (void)serviceButtons:(NSString **)names commands:(SEL *)commands {
    if (!serverAccount) {
        names[0]=[[[selectedTrack source] objectForKey:@"url"] length]?@"Open in Browser":@"Connect…";
        commands[0]=@selector(openSelection:);
        names[1]=@"Now Playing"; commands[1]=@selector(nowPlaying:);
        return;
    }
    BOOL books=[[serverAccount objectForKey:@"service"] isEqual:@"Audiobookshelf"];
    names[0]=books?(serverShelf?@"Chapters":@"Browse"):@"Play"; commands[0]=@selector(openSelection:);
    if (!books || serverShelf) {
        names[1]=@"Search"; commands[1]=@selector(searchServer:);
        if (serverPage) { names[2]=@"Previous"; commands[2]=@selector(previousPage:); }
        if ([serverRows count]>=100 && !(books && [serverTerm length])) {
            names[3]=@"Next"; commands[3]=@selector(nextPage:);
        }
    }
    if (serverShelf) { names[4]=@"Libraries"; commands[4]=@selector(libraries:); }
    else if (!books) { names[4]=@"Queue"; commands[4]=@selector(enqueue:); }
    names[5]=@"Disconnect"; commands[5]=@selector(disconnectServer:);
}
- (void)browseServer:(LMTrack *)item page:(NSInteger)page {
    if (worker) { [self showToast:@"Finish or cancel the current request first"]; return; }
    requestedPage=page;
    [self beginSource:@"server" title:@"Loading library…" term:searchQuery item:item];
}
- (void)searchServer:(id)sender {
    if (!serverShelf && [[serverAccount objectForKey:@"service"] isEqual:@"Audiobookshelf"]) {
        [self showToast:@"Choose a library to search"]; return;
    }
    [self browseServer:serverShelf page:0];
}
- (void)previousPage:(id)sender { [self browseServer:serverShelf page:MAX(0,serverPage-1)]; }
- (void)nextPage:(id)sender { [self browseServer:serverShelf page:serverPage+1]; }
- (void)libraries:(id)sender { [self clearSourceSearch]; [self browseServer:nil page:0]; }
- (void)disconnectServer:(id)sender {
    if (worker) { [self showToast:@"Cancel the current request first"]; return; }
    if ([[[engine currentTrack] source] objectForKey:@"server"]) {
        [self rememberProgress]; pendingPosition=[engine positionSeconds]; [engine unload]; generation++;
    }
    // Queue history can retain old tracks. Invalidate their shared session too.
    [serverAccount removeAllObjects]; [serverAccount release]; serverAccount=nil;
    [serverKey release]; serverKey=nil; [serverTerm release]; serverTerm=nil;
    [serverRows release]; serverRows=nil; [serverShelf release]; serverShelf=nil;
    [self goServices:nil]; [self updatePlayer]; [window makeFirstResponder:stageView];
    [self showToast:@"Disconnected · Listening history kept"];
}
- (void)acceptServer:(NSDictionary *)result item:(LMTrack *)item {
    if (!serverAccount) {
        serverAccount=[[result objectForKey:@"account"] mutableCopy];
        serverKey=[[result objectForKey:@"server"] copy];
    }
    NSArray *ids=[listen accept:[result objectForKey:@"records"]];
    NSArray *rows=[listen ordered:ids results:nil];
    for (LMTrack *t in rows) [t setAccount:serverAccount];
    if ([[[item source] objectForKey:@"kind"] isEqual:@"volume"]) {
        LMTrack *book=[rows firstObject];
        if (![book isBook]) { [self sourceMessage:@"No playable chapters in this book"]; return; }
        if (activeSection==LMViewServices) {
            [self goBooks:nil]; [self revealKey:[book path]]; [self showChapters:nil];
        } else [self reloadUI];
        return;
    }
    [item retain]; [serverShelf release]; serverShelf=item;
    [serverRows release]; serverRows=[rows copy];
    serverPage=[[result objectForKey:@"page"] integerValue];
    [serverTerm release]; serverTerm=activeSection==LMViewServices?[searchQuery copy]:[@"" copy];
    [self reloadUI];
    if (activeSection==LMViewServices) {
        [stageView scrollPoint:NSZeroPoint];
        if ([ids count]) [self revealKey:[ids firstObject]];
        [window makeFirstResponder:stageView];
    }
}
- (void)openService:(LMTrack *)track {
    if (!getenv("LUMEN_PERSONAL")) { [self showToast:@"Services are offline in preview"]; return; }
    if (serverAccount) {
        if ([[[track source] objectForKey:@"kind"] isEqual:@"shelf"]) [self clearSourceSearch];
        [self browseServer:track page:0]; return;
    }
    // Only the built-in directory can supply browser destinations.
    NSString *url=[[track source] objectForKey:@"url"];
    if ([url length]) {
        if (![[[self serviceRows] valueForKeyPath:@"source.url"] containsObject:url]) return;
        GError *launchError=NULL;
        if (!g_app_info_launch_default_for_uri([url UTF8String],NULL,&launchError))
            [self showToast:@"Could not open service · Check your default browser"];
        else [self showToast:@"Opened in browser · Use Now Playing for compatible players"];
        g_clear_error(&launchError); return;
    }
    if ([serverWindow isVisible]) { [serverWindow makeKeyAndOrderFront:nil]; return; }
    [serverType release]; serverType=[[track title] copy];
    BOOL token=[serverType isEqual:@"Audiobookshelf"];
    CGFloat header=LMHeaderClass()?LMSizeHeader:0;
    NSRect rect=NSMakeRect(0,0,480,(token?385:465)+header);
    [serverWindow setDelegate:nil]; [serverWindow release];
    serverWindow=[[LMDocumentWindow alloc] initWithContentRect:rect styleMask:NSTitledWindowMask|NSClosableWindowMask|
        NSResizableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [serverWindow setTitle:@"Connect to Library"]; [serverWindow setReleasedWhenClosed:NO];
    [serverWindow setDelegate:self]; [serverWindow setContentMinSize:NSMakeSize(340,270)];
    rect.size.height-=header;
    LMForm *form=[[LMForm alloc] initWithFrame:rect title:serverType action:@"Connect"
        resultExample:@"Check the server address and try again." delegate:(id<LMFormDelegate>)self];
    NSTextField *address=[form addField:@"address" label:@"Server address" required:YES value:@""
        help:@"Use a trusted HTTPS server, including any base path." remedy:@"Enter the HTTPS address of your library."];
    if (!token) [form addField:@"user" label:@"Username" required:YES value:@""
        help:@"Your account on this server." remedy:@"Enter your username."];
    [form addSecureField:@"secret" label:token?@"API token":@"Password"
        help:@"Kept in memory until disconnect or quit." remedy:token?@"Enter your API token.":@"Enter your password."];
    [form setTextScale:scale touch:NO];
    serverForm=form;
    [form setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    [[serverWindow contentView] addSubview:form]; [form release];
    if (header) [LMHeaderClass() attachTo:[serverWindow contentView] title:@"Connect to Library" menuX:0];
    [serverWindow setInitialFirstResponder:address];
    [serverWindow center]; [serverWindow makeKeyAndOrderFront:nil]; [serverWindow makeFirstResponder:address];
}
- (BOOL)form:(LMForm *)form acceptsValue:(NSString *)value forKey:(NSString *)key {
    return ![key isEqual:@"address"] || [value hasPrefix:@"https://"] ||
        (getenv("LUMEN_LISTEN_FIXTURES") && [value hasPrefix:@"http://127.0.0.1:"]);
}
- (void)submitForm:(LMForm *)form {
    if (worker) { [form showResult:@"Finish or cancel the current request first."]; return; }
    [self goServices:nil];
    serverAccount=[[NSMutableDictionary alloc] initWithObjectsAndKeys:serverType,@"service",
        [form stringForKey:@"address"],@"address",[form stringForKey:@"user"]?:@"",@"user",
        [form stringForKey:@"secret"],@"secret",newID(),@"device",nil];
    [self browseServer:nil page:0];
    [serverAccount release]; serverAccount=nil;
    [serverWindow close]; [window makeKeyAndOrderFront:nil];
}
@end
