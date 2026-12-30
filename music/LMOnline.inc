// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMSource.h"
#include <float.h>
#import "../kit/LumenForm.h"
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

static NSString *radioBucketKey(NSInteger scope) {
    return scope==1?@"popular":scope==2?@"am":scope==3?@"fm":nil;
}
static NSString *showBucketKey(NSInteger scope) {
    return scope==1?@"science":scope==2?@"history":scope==3?@"comedy":nil;
}

@implementation LMMusicController (Sources)
- (void)supersedeLookupIfNeeded {
    if (worker && ([task isEqual:@"radio"] || [task isEqual:@"shows"] || [task isEqual:@"guide"])) {
        stopping=NO;
        [self finishSource];
    }
}
- (void)goHome:(id)sender { [self selectSection:LMViewHome]; }
- (void)goShows:(id)sender { [self selectSection:LMViewShows]; }
- (void)goRadio:(id)sender {
    if (worker && [task isEqual:@"guide"]) [self supersedeLookupIfNeeded];
    [self selectSection:LMViewRadio];
}
- (void)goGuide:(id)sender {
    [self supersedeLookupIfNeeded];
    if (worker) { [self showToast:@"Finish or cancel the current task first"]; [self reloadUI]; return; }
    [self selectSection:LMViewRadio];
    guideOpen=YES;
    guideScope=0;
    [self reloadUI];
    if (![programs count]) [self beginSource:@"guide" title:@"Loading program listings…" term:nil item:nil];
}
- (void)refreshGuide:(id)sender {
    if (!guideOpen) return;
    [self supersedeLookupIfNeeded];
    if (!worker) [self beginSource:@"guide" title:@"Refreshing program listings…" term:@"refresh" item:nil];
}
- (void)changeRadioMode:(id)sender {
    if ([radioModeSegments selectedIndex]==1) [self goGuide:sender];
    else [self goRadio:sender];
}
- (void)loadRadioScope:(NSInteger)scope force:(BOOL)force {
    radioScope=scope;
    [radioSearchTerm release]; radioSearchTerm=nil;
    [self clearSourceSearch];
    [self supersedeLookupIfNeeded];
    NSString *bucket=radioBucketKey(scope);
    if (bucket && getenv("LUMEN_PERSONAL") && (force || ![radioBuckets objectForKey:bucket])) {
        if (worker) { [self showToast:@"Finish or cancel the current task first"]; [self reloadUI]; return; }
        if (force) [radioBuckets removeObjectForKey:bucket];
        NSString *term=scope==2?@"AM":scope==3?@"FM":@"";
        NSString *title=scope==2?@"Finding AM stations…":scope==3?@"Finding FM stations…":@"Finding popular stations…";
        [self reloadUI];
        [self beginSource:@"radio" title:title term:term item:nil];
        if (worker) { [taskBucket release]; taskBucket=[bucket copy]; }
        return;
    }
    [self reloadUI];
}
- (void)changeRadioScope:(id)sender {
    [self loadRadioScope:[radioScopeSegments selectedIndex] force:NO];
}
- (void)loadShowScope:(NSInteger)scope force:(BOOL)force {
    showScope=scope;
    [showSearchTerm release]; showSearchTerm=nil;
    [self clearSourceSearch];
    [self supersedeLookupIfNeeded];
    NSString *bucket=showBucketKey(scope);
    if (bucket && getenv("LUMEN_PERSONAL") && (force || ![showBuckets objectForKey:bucket])) {
        if (worker) { [self showToast:@"Finish or cancel the current task first"]; [self reloadUI]; return; }
        if (force) [showBuckets removeObjectForKey:bucket];
        NSString *title=[NSString stringWithFormat:@"Finding %@ podcasts…",bucket];
        [self reloadUI];
        [self beginSource:@"shows" title:title term:bucket item:nil];
        if (worker) { [taskBucket release]; taskBucket=[bucket copy]; }
        return;
    }
    [self reloadUI];
}
- (void)changeShowScope:(id)sender {
    [self loadShowScope:[showScopeSegments selectedIndex] force:NO];
}
- (void)changeGuideScope:(id)sender {
    guideScope=[guideScopeSegments selectedIndex];
    [self reloadUI];
}
- (void)toggleLive:(id)sender { guideScope=(guideScope==1)?0:1; [self reloadUI]; }
- (void)toggleFollowing:(id)sender { guideScope=(guideScope==2)?0:2; [self reloadUI]; }
- (void)refreshDirectory:(id)sender {
    if (guideOpen) { [self refreshGuide:sender]; return; }
    if (activeSection==LMViewRadio) {
        if ([radioSearchTerm length]) {
            [searchField setStringValue:radioSearchTerm];
            [searchQuery release]; searchQuery=[radioSearchTerm copy];
            [self findSources:sender];
        } else if (radioScope>0) [self loadRadioScope:radioScope force:YES];
    } else if (activeSection==LMViewShows && !listen->show) {
        if ([showSearchTerm length]) {
            [searchField setStringValue:showSearchTerm];
            [searchQuery release]; searchQuery=[showSearchTerm copy];
            [self findSources:sender];
        } else if (showScope>0) [self loadShowScope:showScope force:YES];
    }
}
- (void)clearDirectorySearch:(id)sender {
    if (activeSection==LMViewRadio && !guideOpen) { [radioSearchTerm release]; radioSearchTerm=nil; }
    if (activeSection==LMViewShows && !listen->show) { [showSearchTerm release]; showSearchTerm=nil; }
    [self supersedeLookupIfNeeded];
    [self clearSourceSearch];
    [self reloadUI];
}
- (void)followProgram:(id)sender {
    if (![selectedTrack isProgram]) return;
    [self toggleRowSaved:selectedTrack];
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
        if (guideScope==1 && start>now) continue;
        if (guideScope==2 && ![listen->following containsObject:[info objectForKey:@"series"]]) continue;
        [rows addObject:row];
    }
    return rows;
}
- (void)goDownloads:(id)sender { [self selectSection:LMViewDownloads]; }
- (void)closeShow {
    [openBook release]; openBook=nil; viewingMarks=NO;
    [listen->show release]; listen->show=nil; showOpenedFromList=NO;
}
- (NSArray *)sourceRows {
    if (activeSection==LMViewServices) return [self serviceRows];
    if (activeSection==LMViewBooks) return [listen ordered:listen->books results:nil];
    if (activeSection==LMViewHome) return [listen home:library];
    if (guideOpen) return [self guideRows];
    if (activeSection==LMViewRadio) {
        if (!getenv("LUMEN_PERSONAL")) return [listen ordered:listen->favorites results:listen->stations];
        if ([radioSearchTerm length]) return [listen ordered:nil results:[radioBuckets objectForKey:@"search"]];
        if (radioScope==0) return [listen ordered:listen->favorites results:nil];
        return [listen ordered:nil results:[radioBuckets objectForKey:radioBucketKey(radioScope)]];
    }
    if (activeSection==LMViewShows) {
        if (listen->show) return [listen episodes:listen->show];
        if (!getenv("LUMEN_PERSONAL")) return [listen ordered:listen->subscriptions results:listen->shows];
        if ([showSearchTerm length]) return [listen ordered:nil results:[showBuckets objectForKey:@"search"]];
        if (showScope==0) return [listen ordered:listen->subscriptions results:nil];
        return [listen ordered:nil results:[showBuckets objectForKey:showBucketKey(showScope)]];
    }
    NSMutableArray *files=[NSMutableArray array];
    for (LMTrack *t in [listen->catalog allValues]) if ([t downloaded]) [files addObject:t];
    [files sortUsingDescriptors:[NSArray arrayWithObject:[NSSortDescriptor sortDescriptorWithKey:@"title" ascending:YES]]];
    return files;
}
// The page the person is on, so that a failure stays with the page it left empty.
- (NSString *)sourcePlace {
    if (guideOpen) return @"guide";
    BOOL radio=activeSection==LMViewRadio;
    if (!radio && activeSection!=LMViewShows) return nil;
    if (!radio && listen->show) return listen->show;
    NSString *term=radio?radioSearchTerm:showSearchTerm;
    if ([term length]) return [NSString stringWithFormat:@"%d/search/%@",radio,term];
    return [NSString stringWithFormat:@"%d/%@",radio,(radio?radioBucketKey(radioScope):showBucketKey(showScope))?:@""];
}
- (BOOL)sourceUnreached { return !worker && unreached && [unreached isEqual:[self sourcePlace]]; }
// What an empty page says: what happened or is missing, then what to do.
- (NSString *)emptyTitle:(NSString **)detail {
    BOOL online=getenv("LUMEN_PERSONAL")!=NULL;
    BOOL radio=activeSection==LMViewRadio && !guideOpen, shows=activeSection==LMViewShows && !listen->show;
    NSString *term=radio?radioSearchTerm:shows?showSearchTerm:nil;
    if ([self sourceUnreached]) {
        if ([term hasPrefix:@"http"]) {
            *detail=@"Check the address and your internet connection, then choose Try Again.";
            return @"Could not open this address";
        }
        *detail=@"Check your internet connection, then choose Try Again.";
        return guideOpen?@"Could not load the program guide":radio?@"Could not load stations":
            shows?@"Could not load podcasts":@"Could not load episodes";
    }
    if ([searchQuery length] && ![searchQuery isEqual:term?:@""] && activeSection!=LMViewServices) {
        if (online && (radio || shows)) {
            BOOL address=[searchQuery hasPrefix:@"http"];
            *detail=address?(radio?@"Press Return to listen to the station at this address.":@"Press Return to open the podcast at this address."):
                radio?@"Press Return to look for stations.":@"Press Return to look for podcasts.";
            return address?@"Open this address":[NSString stringWithFormat:@"Search for “%@”",searchQuery];
        }
        *detail=@"Press Esc to clear the search.";
        return [NSString stringWithFormat:@"Nothing found for “%@”",searchQuery];
    }
    if (viewingMarks) {
        *detail=@"Choose Add Bookmark while you listen to keep your place in a passage.";
        return @"No bookmarks yet";
    }
    if (guideOpen) {
        if (guideScope==2) {
            BOOL any=[listen->following count]>0;
            *detail=any?@"Choose All to see what else is coming up.":@"Choose All, then click the star beside a show to follow it.";
            return any?@"None of the shows you follow is on soon":@"You do not follow any shows yet";
        }
        *detail=guideScope==1?@"Choose All to see what is coming up.":@"Choose Refresh to look again.";
        return guideScope==1?@"Nothing is on right now":@"No programs to show";
    }
    switch (activeSection) {
    case LMViewRadio:
        if ([term length]) {
            *detail=@"Check the spelling, or try the name of a station, a state or a kind of music.";
            return [NSString stringWithFormat:@"No stations found for “%@”",term];
        }
        *detail=radioScope?@"Choose Refresh to look again.":@"Choose Popular or search for a station, then click the star beside it to keep it here.";
        return radioScope?@"No stations to show":@"No saved stations yet";
    case LMViewShows:
        if (listen->show) { *detail=@"Choose Refresh to look again."; return @"No episodes to show"; }
        if ([term length]) {
            *detail=@"Check the spelling, or paste the address of the podcast.";
            return [NSString stringWithFormat:@"No podcasts found for “%@”",term];
        }
        *detail=showScope?@"Choose Refresh to look again.":@"Choose a topic above or search for a podcast by name, then subscribe to keep it here.";
        return showScope?@"No podcasts to show":@"No podcasts yet";
    case LMViewDownloads:
        *detail=@"Episodes you download appear here and play without the internet.";
        return @"No downloads yet";
    case LMViewBooks:
        *detail=@"Choose Add Book for one file, or Add Folder for a book in several files.";
        return @"No audiobooks yet";
    case LMViewServices:
        *detail=@"Try another word, then press Return.";
        return @"Nothing found";
    case LMViewQueue:
        *detail=@"Choose Play Next or Queue on a song to add it.";
        return @"Nothing is waiting to play";
    case LMViewPlaylist:
        *detail=@"Select a song in your music and choose Add to Playlist.";
        return @"This playlist is empty";
    default:
        *detail=@"Choose Add Folder to add the music on this computer.";
        return @"No music yet";
    }
}
- (NSString *)sourceSummary {
    if (activeSection==LMViewServices) {
        if (!serverAccount) {
            if (!getenv("LUMEN_PERSONAL")) return @"Offline preview · Services require a personal session";
            return compact?@"Personal media servers":@"Stream music and audiobooks from your own server";
        }
        if (!serverShelf && [[serverAccount objectForKey:@"service"] isEqual:@"Audiobookshelf"]) return @"Choose a library to browse its books";
        return [NSString stringWithFormat:@"%@  ·  Page %ld  ·  Press Return to search the server",
            [serverTerm length]?serverTerm:@"Library",(long)serverPage+1];
    }
    if (openBook) return [NSString stringWithFormat:@"%@  ·  %@  ·  %@",viewingMarks?@"Bookmarks":@"Chapters",
        [listen detail:openBook],[openBook byline]];
    if (activeSection==LMViewBooks) return @"Add a book you own as an audio file, or a folder with its chapters";
    if (guideOpen) {
        if (!getenv("LUMEN_PERSONAL")) return @"Offline preview · Sample broadcast schedule";
        if (!guideStationCount) return worker?@"Loading schedules from 37 US public radio stations…":@"US radio · Local times";
        NSString *scopeText=guideScope==1?[NSString stringWithFormat:@"%lu airing live now",(unsigned long)[tracks count]]:
            guideScope==2?([listen->following count]?[NSString stringWithFormat:@"%lu followed show%@",(unsigned long)[listen->following count],[listen->following count]==1?@"":@"s"]:@"Click the star beside a show to follow it"):
            @"Live & upcoming in local time";
        return [NSString stringWithFormat:@"%lu US station%@ · %@%@%@",
            (unsigned long)guideStationCount,guideStationCount==1?@"":@"s",scopeText,
            cachedGuide?@" · Cached listings":@"",partialGuide?@" · Some stations unavailable":@""];
    }
    if (!getenv("LUMEN_PERSONAL") && activeSection!=LMViewDownloads)
        return @"Offline preview · Sample shows and stations";
    if (activeSection==LMViewHome) return [tracks count]?@"Recently played, latest episodes and favorites":@"Find a podcast, tune in or add your music";
    if (activeSection==LMViewRadio) {
        NSUInteger n=[tracks count];
        if ([radioSearchTerm length])
            return worker?[NSString stringWithFormat:@"Searching stations for “%@”…",radioSearchTerm]:
                [self sourceUnreached]?[NSString stringWithFormat:@"Search for “%@”",radioSearchTerm]:
                [NSString stringWithFormat:@"Results for “%@” · %lu station%@",radioSearchTerm,(unsigned long)n,n==1?@"":@"s"];
        if (radioScope==0)
            return n?[NSString stringWithFormat:@"%lu saved station%@ · Click the star beside one to add or remove it",(unsigned long)n,n==1?@"":@"s"]:
                @"Stations you save appear here";
        if (worker && !n) return taskTitle?:@"Finding stations…";
        NSString *bandName=radioScope==2?@"AM radio":radioScope==3?@"FM radio":@"Popular live stations";
        return [NSString stringWithFormat:@"%@ · %lu station%@",bandName,(unsigned long)n,n==1?@"":@"s"];
    }
    if (activeSection==LMViewDownloads) return @"Saved episodes · Available offline";
    if (listen->show) return [NSString stringWithFormat:@"%lu episodes  ·  %@",
        (unsigned long)[tracks count],[listen->subscriptions containsObject:listen->show]?@"Subscribed":@"Preview"];
    if ([showSearchTerm length])
        return worker?[NSString stringWithFormat:@"Searching podcasts for “%@”…",showSearchTerm]:
            [self sourceUnreached]?[NSString stringWithFormat:@"Search for “%@”",showSearchTerm]:
            [NSString stringWithFormat:@"Results for “%@” · %lu show%@",showSearchTerm,(unsigned long)[tracks count],[tracks count]==1?@"":@"s"];
    if (showScope==0)
        return [tracks count]?[NSString stringWithFormat:@"%lu subscribed show%@ · Open a show for episodes",(unsigned long)[tracks count],[tracks count]==1?@"":@"s"]:
            @"Podcasts you subscribe to appear here";
    if (worker && ![tracks count]) return taskTitle?:@"Finding podcasts…";
    NSString *topicName=showScope==2?@"History":showScope==3?@"Comedy":@"Science";
    return [NSString stringWithFormat:@"%@ podcasts · %lu show%@",topicName,(unsigned long)[tracks count],[tracks count]==1?@"":@"s"];
}
- (void)sourceButtons:(NSString **)names commands:(SEL *)commands {
    if (activeSection==LMViewServices) { [self serviceButtons:names commands:commands]; return; }
    if (activeSection==LMViewBooks) { [self bookButtons:names commands:commands]; return; }
    LMTrack *t=selectedTrack;
    if (guideOpen) {
        names[0]=[self sourceUnreached]?@"Try Again":@"Refresh"; commands[0]=@selector(refreshGuide:);
        if (t) {
            names[1]=[t isLiveProgram]?@"Listen Live":@"Details"; commands[1]=@selector(openSelection:);
            names[2]=[listen->following containsObject:[[t source] objectForKey:@"series"]?:@""]?@"Unfollow":@"Follow";
            commands[2]=@selector(followProgram:);
        }
        return;
    }
    BOOL sub=[listen->subscriptions containsObject:listen->show?:[t path]?:@""];
    if (activeSection==LMViewHome) {
        names[0]=t?@"Play":@"Podcasts"; commands[0]=t?@selector(openSelection:):@selector(goShows:);
        names[1]=t?@"Podcasts":@"Radio"; commands[1]=t?@selector(goShows:):@selector(goRadio:);
        names[2]=t?@"Radio":@"Add Folder"; commands[2]=t?@selector(goRadio:):@selector(importFolderPanel:);
        names[4]=@"Audiobooks"; commands[4]=@selector(goBooks:);
        if (t) { names[3]=@"Downloads"; commands[3]=@selector(goDownloads:); }
    } else if (activeSection==LMViewShows && !listen->show) {
        BOOL dirtyQuery=getenv("LUMEN_PERSONAL") && [searchQuery length] && ![searchQuery isEqualToString:showSearchTerm?:@""];
        NSInteger slot=0;
        if (dirtyQuery) { names[slot]=@"Search"; commands[slot++]=@selector(findSources:); }
        else if ([self sourceUnreached]) { names[slot]=@"Try Again"; commands[slot++]=@selector(refreshDirectory:); }
        else if ([showSearchTerm length]) { names[slot]=@"Clear Search"; commands[slot++]=@selector(clearDirectorySearch:); }
        else if (getenv("LUMEN_PERSONAL") && showScope>0) { names[slot]=@"Refresh"; commands[slot++]=@selector(refreshDirectory:); }
        names[slot]=@"Import Podcasts…"; commands[slot++]=@selector(importShows:);
        if (t) {
            names[slot]=@"Episodes"; commands[slot++]=@selector(openSelection:);
            names[slot]=sub?@"Unsubscribe":@"Subscribe"; commands[slot++]=@selector(toggleSaved:);
        }
    } else if (activeSection==LMViewRadio) {
        BOOL dirtyQuery=getenv("LUMEN_PERSONAL") && [searchQuery length] && ![searchQuery isEqualToString:radioSearchTerm?:@""];
        NSInteger slot=0;
        if (dirtyQuery) { names[slot]=@"Search"; commands[slot++]=@selector(findSources:); }
        else if ([self sourceUnreached]) { names[slot]=@"Try Again"; commands[slot++]=@selector(refreshDirectory:); }
        else if ([radioSearchTerm length]) { names[slot]=@"Clear Search"; commands[slot++]=@selector(clearDirectorySearch:); }
        else if (getenv("LUMEN_PERSONAL") && radioScope>0) { names[slot]=@"Refresh"; commands[slot++]=@selector(refreshDirectory:); }
        if (t) {
            names[slot]=@"Play"; commands[slot++]=@selector(openSelection:);
            names[slot]=[listen->favorites containsObject:[t path]?:@""]?@"Unfavorite":@"Favorite";
            commands[slot++]=@selector(toggleSaved:);
        }
    } else {
        names[0]=@"Play"; commands[0]=@selector(openSelection:);
        names[1]=[t downloaded]?@"Remove Download":@"Download"; commands[1]=@selector(saveEpisode:);
        names[2]=@"Notes"; commands[2]=@selector(episodeNotes:);
        if (listen->show) {
            names[3]=sub?@"Unsubscribe":@"Subscribe"; commands[3]=@selector(toggleSaved:);
            names[4]=[self sourceUnreached]?@"Try Again":@"Refresh"; commands[4]=@selector(refreshShow:);
            names[5]=[listen->automatic containsObject:listen->show]?@"Stop Auto-Download":@"Auto-Download";
            commands[5]=@selector(toggleAutomatic:);
        } else if (t) {
            names[3]=[self transcriptCommandFor:actions[3]]; commands[3]=@selector(transcribe:);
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
    if (!worker) { [self sourceMessage:@"Could not start loading · Try again"]; return; }
    [self setPace];
    lookupText=[searchQuery copy];
    if ([action isEqual:@"download"]) {
        transfer=[LMActivity begin:title owner:self show:@selector(showTransfer:) stop:@selector(cancelSource:)];
        [self checkpointSoon];
    }
    [self updateTransfer:title failed:NO];
    reply=[NSMutableData new]; task=[action copy]; taskTitle=[title copy]; subject=[[item path] copy];
    jobStarted=[NSDate timeIntervalSinceReferenceDate];
    BOOL lookup=[action isEqual:@"radio"] || [action isEqual:@"shows"] || [action isEqual:@"guide"] || [action isEqual:@"feed"];
    if (lookup) { [unreached release]; unreached=nil; }
    [taskPlace release]; taskPlace=lookup?[[self sourcePlace] copy]:nil;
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
    [taskBucket release]; taskBucket=nil; [taskPlace release]; taskPlace=nil;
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
    NSString *bucket=[[taskBucket retain] autorelease], *place=[[taskPlace retain] autorelease];
    // Accepting the reply may replace the catalog entry before the selection check.
    LMTrack *item=[[[listen->catalog objectForKey:subject?:@""] retain] autorelease];
    BOOL current=[lookupText isEqual:searchQuery];
    BOOL canceled=stopping; stopping=NO;
    [self finishSource];
    if ([op isEqual:@"guide"] && (!guideOpen || canceled)) {
        [self updateTransfer:canceled?@"Canceled":@"Guide closed" failed:NO];
        [self layoutViews]; return;
    }
    if ([op isEqual:@"server"]) {
        [self layoutViews];
        BOOL connecting=!serverAccount && [serverWindow isVisible];
        if (canceled) {
            if (connecting) [[serverForm primaryButton] setEnabled:YES];
            [self showToast:@"Canceled"]; return;
        }
        if (!result) {
            [self sourceMessage:@"Library unavailable · Check address, credentials and access, then retry"];
            if (connecting) [self serverRefused];
            return;
        }
        if (serverAccount && (activeSection!=LMViewServices || !current)) return;
        [self acceptServer:result item:item];
        if (connecting) { [serverWindow close]; [window makeKeyAndOrderFront:nil]; }
        return;
    }
    if ([op isEqual:@"book"] && !result) requestedSeek=-1;
    if (canceled && !result && !([op isEqual:@"download"] && [item downloaded])) {
        if ([bucket isEqual:@"search"]) {
            if ([op isEqual:@"radio"] && ![[radioBuckets objectForKey:@"search"] count]) { [radioSearchTerm release]; radioSearchTerm=nil; }
            if ([op isEqual:@"shows"] && ![[showBuckets objectForKey:@"search"] count]) { [showSearchTerm release]; showSearchTerm=nil; }
        }
        [self updateTransfer:@"Canceled · No new items" failed:NO];
        [self reloadUI]; [self showToast:@"Canceled"];
        return;
    }
    if ([op isEqual:@"download"] && [item downloaded]) result=[NSArray array];
    [self updateTransfer:result?@"Completed":@"Failed · Check the source and try again" failed:!result];
    if (!result) {
        if (place) { [unreached release]; unreached=[place copy]; }
        [self sourceMessage:[op isEqual:@"download"]?@"Could not download the episode · Check your internet connection and free space, then try again":
            [op isEqual:@"guide"]?@"Could not load the program guide · Check your internet connection, then try again":
            [op isEqual:@"book"]?@"Could not open this book · It may be copy-protected or damaged":
            [op isEqual:@"opml"]?@"Could not import podcasts · Choose the subscriptions file (OPML) another podcast app exported":
            @"Could not connect · Check your internet connection, then try again"];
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
    if ([bucket isEqual:@"search"] && !current && ([op isEqual:@"radio"] || [op isEqual:@"shows"])) {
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
        if (activeSection==LMViewShows && current && !item && !listen->show) {
            [showSearchTerm release]; showSearchTerm=nil;
            [self clearSourceSearch]; [self reloadUI];
            [self revealKey:[first path]];
            [self openPodcast:first fromList:NO];
        }
        LMTrack *latest=[listen->catalog objectForKey:[ids objectAtIndex:1]];
        if ([listen->automatic containsObject:[first path]] && ![latest downloaded] &&
            ![listen->positions objectForKey:[latest path]])
            [self beginSource:@"download" title:@"Downloading latest episode…" term:nil item:latest];
    } else {
        BOOL radio=[op isEqual:@"radio"];
        NSArray **target=radio?&listen->stations:&listen->shows;
        [*target release]; *target=[ids copy];
        NSMutableDictionary *store=radio?radioBuckets:showBuckets;
        [store setObject:ids forKey:bucket?:@"search"];
    }
    [self reloadUI];
    if (first && !newFeed && ![op isEqual:@"samples"]) [self revealKey:[first path]];
}
- (void)findSources:(id)sender {
    if (guideOpen) return;
    if (!getenv("LUMEN_PERSONAL")) { [self focusSearch:sender]; return; }
    NSString *term=[searchQuery stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [self supersedeLookupIfNeeded];
    if (worker) { [self showToast:@"Finish or cancel the current task first"]; return; }
    if (activeSection==LMViewShows && !listen->show) {
        if (![term length]) { [self loadShowScope:showScope>0?showScope:1 force:YES]; return; }
        [showSearchTerm release]; showSearchTerm=[term copy];
        [searchField setStringValue:term]; [searchQuery release]; searchQuery=[term copy];
        [showBuckets removeObjectForKey:@"search"];
        [self reloadUI];
        [self beginSource:@"shows" title:[term hasPrefix:@"http"]?@"Loading podcast feed…":
            [NSString stringWithFormat:@"Searching podcasts for “%@”…",term] term:term item:nil];
        if (worker) { [taskBucket release]; taskBucket=[@"search" copy]; }
    } else if (activeSection==LMViewRadio) {
        if (![term length]) { [self loadRadioScope:radioScope>0?radioScope:1 force:YES]; return; }
        [radioSearchTerm release]; radioSearchTerm=[term copy];
        [searchField setStringValue:term]; [searchQuery release]; searchQuery=[term copy];
        [radioBuckets removeObjectForKey:@"search"];
        [self reloadUI];
        [self beginSource:@"radio" title:[term hasPrefix:@"http"]?@"Opening radio stream…":
            [NSString stringWithFormat:@"Searching stations for “%@”…",term] term:term item:nil];
        if (worker) { [taskBucket release]; taskBucket=[@"search" copy]; }
    }
}
- (void)refreshShow:(id)sender {
    LMTrack *show=[listen->catalog objectForKey:listen->show?:@""];
    if (!show || [[show source] objectForKey:@"sample"]) return;
    if (getenv("LUMEN_PERSONAL")) [self beginSource:@"feed" title:@"Refreshing episodes…" term:[[show source] objectForKey:@"url"] item:show];
}
- (void)openPodcast:(LMTrack *)show fromList:(BOOL)fromList {
    if (activeSection!=LMViewShows) {
        [self goShows:nil];
        [self revealKey:[show path]];
        fromList=[visibleIDs containsObject:[show path]];
    }
    [self recordDetailVisit];
    listen->show=[[show path] copy];
    showOpenedFromList=fromList;
    [showSearchTerm release]; showSearchTerm=nil;
    [self clearSourceSearch]; [self reloadUI];
    [stageView scrollPoint:NSZeroPoint];
    [window makeFirstResponder:stageView];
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
        BOOL fromList=activeSection==LMViewShows;
        [t retain];
        [self openPodcast:t fromList:fromList];
        [t release];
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
- (void)toggleRowSaved:(LMTrack *)t {
    if (!t) return;
    if ([t isProgram]) {
        NSString *series=[[t source] objectForKey:@"series"];
        if (![series length]) return;
        BOOL had=[listen->following containsObject:series];
        if (had) [listen->following removeObject:series];
        else [listen->following addObject:series];
        [self showToast:[NSString stringWithFormat:@"%@ “%@”",had?@"Unfollowed":@"Following",[t title]]];
        [self reloadUI];
        return;
    }
    if (![t isStation] && ![t isShow]) return;
    NSMutableArray *saved=[t isStation]?listen->favorites:listen->subscriptions;
    if ([saved containsObject:[t path]]) {
        [saved removeObject:[t path]];
        [listen->automatic removeObject:[t path]];
        [self showToast:[t isStation]?@"Removed from saved stations":@"Unsubscribed · Downloads kept"];
    } else {
        [saved insertObject:[t path] atIndex:0];
        [self showToast:[t isStation]?@"Saved station":@"Subscribed"];
    }
    [self reloadUI];
}
- (void)toggleSaved:(id)sender {
    if (guideOpen) { [self followProgram:sender]; return; }
    LMTrack *t=listen->show?[listen->catalog objectForKey:listen->show]:selectedTrack;
    if (![t isStation] && ![t isShow]) return;
    BOOL adding=![([t isStation]?listen->favorites:listen->subscriptions) containsObject:[t path]];
    [self toggleRowSaved:t];
    if (adding && [t isShow] && !listen->show) [self openSelection:nil];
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
