// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMSource.h"
#include <float.h>
#import "../kit/LumenProgress.inc"

@interface LMNotesScrollView : LMScrollView
@end
@implementation LMNotesScrollView
- (void)applyReadingMeasure {
    NSTextView *text = (NSTextView *)[self documentView];
    if (![text isKindOfClass:[NSTextView class]]) return;
    NSSize area = [self contentSize];
    if (area.width <= 0) return;
    NSFont *font = [text font] ?: LMFont(LMTypeLabelSize, NO);
    CGFloat measure = LMReadingWidth(MAX(1, area.width - 2 * LMLayoutPageInset), font,
        @"The morning tide uncovered a long stretch of sand at the foot of the cliffs.");
    CGFloat side = MAX(16.0, floor((area.width - measure) / 2.0));
    [text setTextContainerInset:NSMakeSize(side, 16.0)];
    [[text textContainer] setWidthTracksTextView:YES];
    if (NSWidth([text frame]) != area.width) {
        [text setFrameSize:NSMakeSize(area.width, MAX(area.height, NSHeight([text frame])))];
    }
}
- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [super resizeSubviewsWithOldSize:oldSize];
    [self applyReadingMeasure];
}
@end

@implementation LMMusicController (Sources)
- (void)goHome:(id)sender { [self selectSection:LMViewHome]; }
- (void)goShows:(id)sender { [self selectSection:LMViewShows]; }
- (void)goRadio:(id)sender { [self selectSection:LMViewRadio]; }
- (void)goGuide:(id)sender {
    if (worker) return;
    [self selectSection:LMViewRadio];
    guideOpen=YES;
    liveOnly=followedOnly=NO;
    [self reloadUI];
    [self beginSource:@"guide" title:@"Loading program listings…" term:nil item:nil];
}
- (void)refreshGuide:(id)sender {
    if (guideOpen) [self beginSource:@"guide" title:@"Refreshing program listings…" term:@"refresh" item:nil];
}
- (void)toggleLive:(id)sender { liveOnly=!liveOnly; [self reloadUI]; }
- (void)toggleFollowing:(id)sender { followedOnly=!followedOnly; [self reloadUI]; }
- (void)followProgram:(id)sender {
    if (![selectedTrack isProgram]) return;
    NSString *series=[[selectedTrack source] objectForKey:@"series"];
    if ([listen->following containsObject:series]) [listen->following removeObject:series];
    else [listen->following addObject:series];
    [self reloadUI];
}
- (NSArray *)guideRows {
    NSMutableArray *rows=[NSMutableArray array];
    double now=[[NSDate date] timeIntervalSince1970];
    nextGuideChange=DBL_MAX;
    for (LMTrack *row in programs) {
        NSDictionary *info=[row source];
        double start=[[info objectForKey:@"start"] doubleValue], end=[[info objectForKey:@"end"] doubleValue];
        if (end<=now) continue;
        nextGuideChange=MIN(nextGuideChange,start>now?start:end);
        if (liveOnly && start>now) continue;
        if (followedOnly && ![listen->following containsObject:[info objectForKey:@"series"]]) continue;
        [rows addObject:row];
    }
    return rows;
}
- (void)goDownloads:(id)sender { [self selectSection:LMViewDownloads]; }
- (void)closeShow {
    [openBook release]; openBook=nil; viewingMarks=NO;
    [listen->show release]; listen->show=nil;
}
- (NSArray *)sourceRows {
    if (activeSection==LMViewServices) return [self serviceRows];
    if (activeSection==LMViewBooks) return [listen ordered:listen->books results:nil];
    if (activeSection==LMViewHome) return [listen home:library];
    if (guideOpen) return [self guideRows];
    if (activeSection==LMViewRadio) return [listen ordered:listen->favorites results:listen->stations];
    if (activeSection==LMViewShows) {
        if (listen->show) return [listen episodes:listen->show];
        return [listen ordered:listen->subscriptions results:listen->shows];
    }
    NSMutableArray *files=[NSMutableArray array];
    for (LMTrack *t in [listen->catalog allValues]) if ([t downloaded]) [files addObject:t];
    [files sortUsingDescriptors:[NSArray arrayWithObject:[NSSortDescriptor sortDescriptorWithKey:@"title" ascending:YES]]];
    return files;
}
- (NSString *)sourceSummary {
    if (activeSection==LMViewServices) {
        if (!serverAccount) {
            if (!getenv("LUMEN_PERSONAL")) return @"Offline preview · Services require a personal session";
            return compact?@"Web players and personal servers":@"Sign in on the official site or connect to your own server";
        }
        if (!serverShelf && [[serverAccount objectForKey:@"service"] isEqual:@"Audiobookshelf"]) return @"Choose a library to browse its books";
        return [NSString stringWithFormat:@"%@  ·  Page %ld  ·  Press Return to search the server",
            [serverTerm length]?serverTerm:@"Library",(long)serverPage+1];
    }
    if (openBook) return [NSString stringWithFormat:@"%@  ·  %@  ·  %@",viewingMarks?@"Bookmarks":@"Chapters",
        [listen detail:openBook],[openBook byline]];
    if (activeSection==LMViewBooks) return @"Choose a DRM-free book or a folder of chapters";
    if (guideOpen) {
        if (!getenv("LUMEN_PERSONAL")) return @"Offline preview · Sample listings";
        if (!guideStationCount) return @"US radio · Local times";
        return [NSString stringWithFormat:@"%lu US station%@ · Local times%@%@",
            (unsigned long)guideStationCount,guideStationCount==1?@"":@"s",
            cachedGuide?@" · Cached listings":@"",partialGuide?@" · Some stations unavailable":@""];
    }
    if (!getenv("LUMEN_PERSONAL") && activeSection!=LMViewDownloads)
        return @"Offline preview · Sample shows and stations";
    if (activeSection==LMViewHome) return [tracks count]?@"Recently played, latest episodes and favorites":@"Find a podcast, tune in or add your music";
    if (activeSection==LMViewRadio) return @"Radio Browser · Try a call sign, state:Illinois or tag:jazz";
    if (activeSection==LMViewDownloads) return @"Saved episodes · Available offline";
    if (listen->show) return [NSString stringWithFormat:@"%lu episodes  ·  %@",
        (unsigned long)[tracks count],[listen->subscriptions containsObject:listen->show]?@"Subscribed":@"Preview"];
    return @"Search Apple Podcasts or paste a feed URL and press Return";
}
- (void)sourceButtons:(NSString **)names commands:(SEL *)commands {
    if (activeSection==LMViewServices) { [self serviceButtons:names commands:commands]; return; }
    if (activeSection==LMViewBooks) { [self bookButtons:names commands:commands]; return; }
    LMTrack *t=selectedTrack;
    if (guideOpen) {
        names[0]=[t isLiveProgram]?@"Listen Live":@"Details"; commands[0]=@selector(openSelection:);
        names[1]=@"Stations"; commands[1]=@selector(goRadio:);
        names[2]=[listen->following containsObject:[[t source] objectForKey:@"series"]?:@""]?@"Unfollow":@"Follow";
        commands[2]=@selector(followProgram:);
        names[3]=@"On Now"; commands[3]=@selector(toggleLive:);
        names[4]=@"Following"; commands[4]=@selector(toggleFollowing:);
        names[5]=@"Refresh"; commands[5]=@selector(refreshGuide:);
        return;
    }
    BOOL sub=[listen->subscriptions containsObject:listen->show?:[t path]?:@""];
    if (getenv("LUMEN_PERSONAL") && !listen->show && (activeSection==LMViewShows || activeSection==LMViewRadio)) {
        BOOL radio=activeSection==LMViewRadio;
        names[4]=radio?@"AM":@"History"; commands[4]=@selector(topic:);
        names[5]=radio?@"FM":@"Comedy"; commands[5]=@selector(topic:);
    }
    if (activeSection==LMViewHome) {
        names[0]=t?@"Play":@"Podcasts"; commands[0]=t?@selector(openSelection:):@selector(goShows:);
        names[1]=t?@"Podcasts":@"Radio"; commands[1]=t?@selector(goShows:):@selector(goRadio:);
        names[2]=t?@"Radio":@"Add Folder"; commands[2]=t?@selector(goRadio:):@selector(importFolderPanel:);
        names[4]=@"Audiobooks"; commands[4]=@selector(goBooks:);
        if (t) { names[3]=@"Downloads"; commands[3]=@selector(goDownloads:); }
    } else if (activeSection==LMViewShows && !listen->show) {
        names[0]=getenv("LUMEN_PERSONAL")?([searchQuery length]?@"Find Shows":@"Explore Science"):@"Search"; commands[0]=@selector(findSources:);
        names[1]=@"Episodes"; commands[1]=@selector(openSelection:);
        names[2]=sub?@"Unsubscribe":@"Subscribe"; commands[2]=@selector(toggleSaved:);
        names[3]=@"Import OPML…"; commands[3]=@selector(importShows:);
    } else if (activeSection==LMViewRadio) {
        names[0]=getenv("LUMEN_PERSONAL")?@"Find Stations":@"Search"; commands[0]=@selector(findSources:);
        names[1]=@"Program Guide"; commands[1]=@selector(goGuide:);
        names[3]=@"Play"; commands[3]=@selector(openSelection:);
        names[2]=[listen->favorites containsObject:[t path]?:@""]?@"Unfavorite":@"Favorite"; commands[2]=@selector(toggleSaved:);
    } else {
        names[0]=@"Play"; commands[0]=@selector(openSelection:);
        names[1]=[t downloaded]?@"Remove Download":@"Download"; commands[1]=@selector(saveEpisode:);
        names[2]=@"Notes"; commands[2]=@selector(episodeNotes:);
        if (listen->show) {
            names[3]=sub?@"Unsubscribe":@"Subscribe"; commands[3]=@selector(toggleSaved:);
            names[4]=@"Refresh"; commands[4]=@selector(refreshShow:);
            names[5]=[listen->automatic containsObject:listen->show]?@"Auto On":@"Auto Off";
            commands[5]=@selector(toggleAutomatic:);
        }
    }
}
- (void)sourceMessage:(NSString *)text {
    [sourceError release]; sourceError=[text copy]; [self updateStatus];
}
- (void)updateTransfer:(NSString *)message failed:(BOOL)failed {
    [transferStatus setMessage:message error:failed];
    [stopTransfer setEnabled:worker && !stopping];
    [transferProgress setCompleted:0 total:0 label:message];
    [transferProgress setActive:worker!=NULL];
    [transferProgress setWorking:worker!=NULL];
}
- (void)showTransfer:(id)sender {
    if (!transferWindow) {
        transferWindow=[[LMDocumentWindow alloc] initWithContentRect:NSMakeRect(0,0,440,146)
            styleMask:NSTitledWindowMask|NSClosableWindowMask backing:NSBackingStoreBuffered defer:NO];
        [transferWindow setReleasedWhenClosed:NO]; [transferWindow setTitle:@"Listen Activity"];
        [transferWindow setContentMinSize:NSMakeSize(440,146)];
        [transferWindow setContentMaxSize:NSMakeSize(440,146)];
        NSView *host=[transferWindow contentView];
        transferStatus=[[[LMTransferStatus alloc] initWithFrame:NSMakeRect(16,96,408,32)] autorelease];
        transferProgress=[[[LMProgress alloc] initWithFrame:NSMakeRect(16,66,408,24)] autorelease];
        [host addSubview:transferStatus]; [host addSubview:transferProgress];
        [button(host,self,@selector(raisePlayer:),@"Library") setFrame:NSMakeRect(16,16,94,32)];
        stopTransfer=button(host,self,@selector(cancelSource:),@"Cancel");
        [stopTransfer setFrame:NSMakeRect(336,16,88,32)];
        [transferWindow center];
    }
    if (worker) [self updateTransfer:taskTitle failed:NO];
    [transferWindow makeKeyAndOrderFront:nil];
}
- (void)beginSource:(NSString *)action title:(NSString *)title term:(NSString *)term item:(LMTrack *)item {
    if (worker) { [self showToast:@"Finish or cancel the current task first"]; return; }
    NSDictionary *request=[NSDictionary dictionaryWithObjectsAndKeys:action,@"action",term?:@"",@"term",
        [item source]?:[NSDictionary dictionary],@"item",[library dataDirectory],@"directory",nil];
    if ([action isEqual:@"server"]) {
        NSMutableDictionary *query=[NSMutableDictionary dictionaryWithDictionary:request];
        [query setObject:serverAccount forKey:@"account"];
        [query setObject:[NSNumber numberWithInteger:requestedPage] forKey:@"page"];
        request=query;
    }
    worker=sourceWorker(request);
    if (!worker) { [self sourceMessage:@"Could not start Listen helper"]; return; }
    lookupText=[searchQuery copy];
    if ([action isEqual:@"download"]) {
        transfer=[LMActivity begin:title owner:self show:@selector(showTransfer:) stop:@selector(cancelSource:)];
        [self checkpointSoon];
    }
    [self updateTransfer:title failed:NO];
    reply=[NSMutableData new]; task=[action copy]; taskTitle=[title copy]; subject=[[item path] copy];
    jobStarted=[NSDate timeIntervalSinceReferenceDate];
    [self sourceMessage:nil]; [self layoutViews];
}
- (void)startSources {
    NSUserDefaults *defaults=[NSUserDefaults standardUserDefaults];
    NSString *file=[defaults stringForKey:@"GSFilePath"];
    if (isBookPath(file)) {
        if (!worker) [self importBook:file];
        return;
    }
    if (!getenv("LUMEN_PERSONAL")) [self beginSource:@"samples" title:@"Loading samples…" term:nil item:nil];
}
- (void)finishSource {
    GSubprocess *child=worker;
    stopWorker(&child); worker=NULL;
    [transfer finish]; transfer=nil;
    [lookupText release]; lookupText=nil;
    [reply release]; reply=nil;
    [task release]; task=nil; [taskTitle release]; taskTitle=nil; [subject release]; subject=nil;
}
- (void)cancelSource:(id)sender {
    if (!worker || stopping) return;
    stopping=YES;
    [taskTitle release]; taskTitle=[@"Canceling…" copy];
    [self updateTransfer:taskTitle failed:NO]; [self updateStatus];
    g_subprocess_force_exit(worker);
}
- (void)clearSourceSearch {
    [searchField setStringValue:@""];
    [searchQuery release]; searchQuery=[@"" copy];
}
- (void)showNotes:(NSString *)text forTrack:(LMTrack *)track {
    if (!notesWindow) {
        notesWindow=[[LMDocumentWindow alloc] initWithContentRect:NSMakeRect(0,0,500,480)
            styleMask:NSTitledWindowMask|NSClosableWindowMask|NSResizableWindowMask
            backing:NSBackingStoreBuffered defer:NO];
        [notesWindow setReleasedWhenClosed:NO];
        [notesWindow setContentMinSize:NSMakeSize(LMLayoutCompactMin,280)];
        LMNotesScrollView *scroll=[[[LMNotesScrollView alloc] initWithFrame:[[notesWindow contentView] bounds]] autorelease];
        [scroll setHasVerticalScroller:YES];
        notesText=[[[NSTextView alloc] initWithFrame:NSMakeRect(0,0,[scroll contentSize].width,420)] autorelease];
        [notesText setTextContainerInset:NSMakeSize(16,16)];
        [notesText setEditable:NO]; [notesText setSelectable:YES];
        [notesText setAutoresizingMask:NSViewWidthSizable];
        [notesText setVerticallyResizable:YES];
        [[notesText textContainer] setWidthTracksTextView:YES];
        [scroll setDocumentView:notesText]; [notesWindow setContentView:scroll]; [notesWindow center];
    }
    [notesID release]; notesID=[[track path] copy];
    [notesWindow setTitle:[track title]];
    LMPalette p = LMPaletteCurrent();
    [notesText setBackgroundColor:LMRawColor(p.controlBg)];
    [notesText setTextColor:LMRawColor(p.ink)];
    LMConfigureTextViewLinks(notesText, p);
    [notesText setString:[text length]?text:@"No show notes provided"];
    [notesText setFont:LMFont(LMTypeLabelSize*scale,NO)];
    [(LMNotesScrollView *)[notesWindow contentView] applyReadingMeasure];
    [notesText scrollRangeToVisible:NSMakeRange(0,0)];
    [notesWindow makeKeyAndOrderFront:nil];
}
- (void)pollSource {
    if (!worker) return;
    char buffer[32768];
    BOOL failed=[NSDate timeIntervalSinceReferenceDate]-jobStarted>([task isEqual:@"download"]?1800:[task isEqual:@"book"]?300:50);
    if (!failed) {
        for (int n=0;n<16;n++) {
            gssize size=readWorker(worker,buffer,sizeof(buffer));
            if (size==-2) return;
            if (size<=0) { failed=size<0; break; }
            [reply appendBytes:buffer length:size];
            if ([reply length]>8*1024*1024) { failed=YES; break; }
            if (n==15) return;
        }
    }
    id result=failed || ![reply length]?nil:[[NSJSONSerialization JSONObjectWithData:reply options:0 error:NULL] objectForKey:@"result"];
    NSString *op=[[task retain] autorelease];
    LMTrack *item=[listen->catalog objectForKey:subject?:@""];
    BOOL current=[lookupText isEqual:searchQuery];
    BOOL canceled=stopping; stopping=NO;
    [self finishSource];
    if ([op isEqual:@"guide"] && (!guideOpen || canceled)) {
        [self updateTransfer:canceled?@"Canceled":@"Guide closed" failed:NO];
        [self layoutViews]; return;
    }
    if ([op isEqual:@"server"]) {
        [self layoutViews];
        if (canceled) { [self showToast:@"Canceled"]; return; }
        if (!result) { [self sourceMessage:@"Library unavailable · Check address, credentials and access, then retry"]; return; }
        if (serverAccount && (activeSection!=LMViewServices || !current)) return;
        [self acceptServer:result item:item];
        return;
    }
    if (canceled && !result && !([op isEqual:@"download"] && [item downloaded])) {
        [self updateTransfer:@"Canceled · No new items" failed:NO];
        [self reloadUI]; [self showToast:@"Canceled"];
        return;
    }
    if ([op isEqual:@"download"] && [item downloaded]) result=[NSArray array];
    [self updateTransfer:result?@"Completed":@"Failed · Check the source and try again" failed:!result];
    if (!result) {
        [self sourceMessage:[op isEqual:@"download"]?@"Download failed · Check storage or connection and retry":
            [op isEqual:@"guide"]?@"Guide unavailable · Check the connection and refresh":
            [op isEqual:@"book"]?@"Could not read book · Choose a playable file or folder without DRM":
            [op isEqual:@"opml"]?@"Import failed · Choose an OPML file with 1–500 valid feeds":
            @"Source unavailable · Check the address or connection and retry"];
        [self layoutViews]; return;
    }
    if ([op isEqual:@"guide"]) {
        [listen accept:[result objectForKey:@"stations"]];
        NSMutableArray *rows=[NSMutableArray array];
        for (NSDictionary *record in [result objectForKey:@"programs"]) {
            LMTrack *row=[LMTrack source:record directory:[library dataDirectory]];
            if ([row isProgram]) [rows addObject:row];
        }
        guideStationCount=[[result objectForKey:@"stations"] count];
        cachedGuide=[[result objectForKey:@"cached"] boolValue];
        partialGuide=[[result objectForKey:@"missing"] boolValue];
        [programs release]; programs=[rows copy];
        [self reloadUI];
        return;
    }
    if ([op isEqual:@"details"]) {
        [self layoutViews];
        if ([notesWindow isVisible] && [notesID isEqual:[item path]]) [self showNotes:result forTrack:item];
        return;
    }
    if (!current && ([op isEqual:@"radio"] || [op isEqual:@"shows"])) {
        [self layoutViews]; return;
    }
    NSArray *ids=[listen accept:result];
    LMTrack *first=[listen->catalog objectForKey:[ids firstObject]?:@""];
    if ([op isEqual:@"book"]) {
        if ([first isBook]) [self acceptBook:first];
        else [self sourceMessage:@"Invalid book · Check the original files"];
        return;
    }
    BOOL newFeed=[first isShow] && [ids count]>1 && [[listen->catalog objectForKey:[ids objectAtIndex:1]] isEpisode];
    if ([op isEqual:@"samples"]) {
        NSMutableArray *shows=[NSMutableArray array], *stations=[NSMutableArray array];
        for (NSString *key in ids) {
            LMTrack *track=[listen->catalog objectForKey:key];
            if ([track isShow]) [shows addObject:key];
            if ([track isStation]) [stations addObject:key];
        }
        if (![listen->subscriptions count] && ![listen->favorites count]) {
            [listen->subscriptions addObjectsFromArray:shows];
            [listen->favorites addObjectsFromArray:stations];
        }
        [listen->shows release]; listen->shows=[shows copy];
        [listen->stations release]; listen->stations=[stations copy];
    } else if ([op isEqual:@"opml"]) {
        NSUInteger before=[listen->subscriptions count];
        for (NSString *key in ids) if (![listen->subscriptions containsObject:key]) [listen->subscriptions addObject:key];
        [self showToast:[NSString stringWithFormat:@"Imported %lu shows · Open a show to load episodes",
            (unsigned long)([listen->subscriptions count]-before)]];
    } else if ([op isEqual:@"download"]) {
        [self showToast:@"Episode saved in Downloads"];
        if (![window isVisible]) [self saveState];
    } else if (newFeed) {
        if (activeSection==LMViewShows && current && (!item || [listen->show isEqual:[item path]])) {
            [self closeShow]; listen->show=[[first path] copy];
            [self clearSourceSearch];
        }
        LMTrack *latest=[listen->catalog objectForKey:[ids objectAtIndex:1]];
        if ([listen->automatic containsObject:[first path]] && ![latest downloaded] &&
            ![listen->positions objectForKey:[latest path]])
            [self beginSource:@"download" title:@"Downloading latest episode…" term:nil item:latest];
    } else {
        BOOL radio=[op isEqual:@"radio"];
        NSArray **target=radio?&listen->stations:&listen->shows;
        [*target release]; *target=[ids copy];
        if (activeSection==(radio?LMViewRadio:LMViewShows)) [self clearSourceSearch];
        if (![ids count]) [self showToast:@"No directory matches · Try another search"];
    }
    [self reloadUI];
    if (first && !newFeed && ![op isEqual:@"samples"]) [self revealKey:[first path]];
}
- (void)topic:(id)sender {
    NSString *query=[[sender title] lowercaseString];
    if (activeSection==LMViewRadio) query=[sender title];
    [searchField setStringValue:query]; [self fieldChanged:nil];
    [self findSources:sender]; [window makeFirstResponder:stageView];
}
- (void)findSources:(id)sender {
    if (guideOpen) return;
    if (!getenv("LUMEN_PERSONAL")) { [self focusSearch:sender]; return; }
    if (activeSection==LMViewShows && !listen->show)
        [self beginSource:@"shows" title:@"Finding podcasts…" term:searchQuery item:nil];
    else if (activeSection==LMViewRadio)
        [self beginSource:@"radio" title:@"Finding stations…" term:searchQuery item:nil];
}
- (void)refreshShow:(id)sender {
    LMTrack *show=[listen->catalog objectForKey:listen->show?:@""];
    if (!show || [[show source] objectForKey:@"sample"]) return;
    if (getenv("LUMEN_PERSONAL")) [self beginSource:@"feed" title:@"Refreshing episodes…" term:[[show source] objectForKey:@"url"] item:show];
}
- (void)openSelection:(id)sender {
    LMTrack *t=selectedTrack;
    if (!t) return;
    if ([t isProgram]) {
        if (![t isLiveProgram]) {
            [self showNotes:[NSString stringWithFormat:@"%@ · %@\n\n%@",[t artist],[listen detail:t],
                [[t source] objectForKey:@"notes"]] forTrack:t];
            return;
        }
        t=[listen->catalog objectForKey:[[t source] objectForKey:@"station"]];
        if (![t isStation]) return;
    }
    if ([t isNavigation]) { [self openService:t]; return; }
    if (openBook) { [self playPoint:sender]; return; }
    if ([t isBook] && activeSection==LMViewBooks) { [self showChapters:sender]; return; }
    if ([t isShow]) {
        if (worker) { [self showToast:@"Finish or cancel the current request first"]; return; }
        [self closeShow]; listen->show=[[t path] copy];
        [self clearSourceSearch]; [self reloadUI];
        [stageView scrollPoint:NSZeroPoint];
        [window makeFirstResponder:stageView];
        if (![tracks count] || [listen->subscriptions containsObject:listen->show]) [self refreshShow:nil];
    } else if ([t path] && [[t path] isEqual:[[engine currentTrack] path]]) {
        if (![engine isPlaying]) [self togglePlayPause:nil];
    } else if (activeSection==LMViewServices) {
        [self playTrack:t inContext:tracks];
    } else if (![t source]) {
        [self playTrack:t inContext:[library allTracks]];
    } else {
        [self loadIndex:0 context:[NSArray arrayWithObject:t] play:YES];
    }
}
- (void)toggleSaved:(id)sender {
    if (guideOpen) { [self followProgram:sender]; return; }
    LMTrack *t=listen->show?[listen->catalog objectForKey:listen->show]:selectedTrack;
    if (![t isStation] && ![t isShow]) return;
    NSMutableArray *saved=[t isStation]?listen->favorites:listen->subscriptions;
    if ([saved containsObject:[t path]]) {
        [saved removeObject:[t path]];
        [listen->automatic removeObject:[t path]];
        [self showToast:[t isStation]?@"Removed from favorites":@"Unsubscribed · Downloads kept"];
    } else {
        [saved insertObject:[t path] atIndex:0];
        [self showToast:[t isStation]?@"Station saved":@"Subscribed"];
        if ([t isShow] && !listen->show) [self openSelection:nil];
    }
    [self reloadUI];
}
- (void)importShows:(id)sender {
    NSOpenPanel *panel=[NSOpenPanel openPanel];
    [panel setTitle:@"Import Podcast Subscriptions"]; [panel setAllowsMultipleSelection:NO];
    [panel setCanChooseFiles:YES]; [panel setCanChooseDirectories:NO];
    if ([panel runModal]==NSOKButton)
        [self beginSource:@"opml" title:@"Importing subscriptions…" term:[panel filename] item:nil];
}
- (void)saveEpisode:(id)sender {
    if (![selectedTrack isEpisode]) return;
    if ([selectedTrack downloaded]) {
        if (![[NSFileManager defaultManager] removeItemAtPath:[selectedTrack downloadPath] error:NULL])
            [self sourceMessage:@"Could not remove download · Check permissions"];
        else [self showToast:@"Download removed · Progress kept"];
        [self reloadUI];
    } else [self beginSource:@"download" title:@"Downloading episode…" term:nil item:selectedTrack];
}
- (void)episodeNotes:(id)sender {
    LMTrack *t=selectedTrack;
    if (![t isEpisode]) return;
    [self showNotes:[[t source] objectForKey:@"notes"] forTrack:t];
    if ([[t source] objectForKey:@"transcript"] || [[t source] objectForKey:@"chapters"])
        [self beginSource:@"details" title:@"Loading episode details…" term:nil item:t];
}
- (void)toggleAutomatic:(id)sender {
    if (!listen->show || ![listen->subscriptions containsObject:listen->show]) return;
    if ([listen->automatic containsObject:listen->show]) {
        [listen->automatic removeObject:listen->show]; [self showToast:@"Automatic downloads off"];
    } else {
        [listen->automatic addObject:listen->show];
        [self showToast:@"Opening or refreshing this show downloads its latest unplayed episode"];
    }
    [self reloadUI];
}
- (void)toggleCleanup:(id)sender {
    listen->removeFinished=!listen->removeFinished;
    [self showToast:listen->removeFinished?@"Finished downloads will be removed":@"Finished downloads will be kept"];
    [self checkpointSoon];
}
- (void)changeSpeed:(id)sender {
    [self rememberProgress];
    BOOL book=[[engine currentTrack] isBook];
    double rate=(book?listen->bookSpeed:listen->speed)+.25;
    if (rate>3) rate=.5;
    if (book) listen->bookSpeed=rate; else listen->speed=rate;
    [surface setNeedsDisplay:YES]; [stageView setNeedsDisplay:YES];
    [engine setSpokenSpeed:rate]; [bar refresh]; [self checkpointSoon];
    [self showToast:[NSString stringWithFormat:@"%@ speed · %g×",book?@"Book":@"Podcast",rate]];
}
- (void)sleepTimer:(id)sender {
    if ([engine hasPauseBoundary]) { [self endChapter:nil]; return; }
    if (sleepUntil) { [sleepUntil release]; sleepUntil=nil; [self showToast:@"Sleep timer canceled"]; }
    else { sleepUntil=[[NSDate dateWithTimeIntervalSinceNow:1800] retain]; [self showToast:@"Playback will pause in 30 minutes"]; }
    [bar refresh];
}
- (void)skipBack:(id)sender { [engine seekByDelta:-15]; [bar refresh]; }
- (void)skipAhead:(id)sender { [engine seekByDelta:30]; [bar refresh]; }
- (void)rememberProgress {
    LMTrack *track=[engine currentTrack];
    if ([track isSpoken] && ([engine positionSeconds]>0 || [engine isPlaying]) && [engine state]!=LMPlaybackStopped)
        [listen->positions setObject:[NSNumber numberWithDouble:[engine positionSeconds]] forKey:[track path]];
}
@end
