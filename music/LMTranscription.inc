// SPDX-License-Identifier: GPL-2.0-or-later
// Transcribing local audio, using its phrases, and requests to move playback.
// desktop/listen_mcp.py recognizes the speech in a child process.
#import "../kit/LumenHelper.inc"

static NSString *const LMRemoteAudio=@"Download the episode first or choose a local audio file.";

static NSString *listenHelper(void) {
    const char *override=getenv("LUMEN_LISTEN_MCP_HELPER");
    NSString *build=[[[NSBundle mainBundle] bundlePath] stringByDeletingLastPathComponent];
    NSArray *candidates=[NSArray arrayWithObjects:override?[NSString stringWithUTF8String:override]:@"",
        @"/usr/lib/lumenstep/desktop/listen_mcp.py",@"/desktop/listen_mcp.py",@"/work/desktop/listen_mcp.py",
        [[build stringByAppendingPathComponent:@"../../desktop/listen_mcp.py"] stringByStandardizingPath],nil];
    for (NSString *path in candidates)
        if ([path length] && [[NSFileManager defaultManager] isReadableFileAtPath:path]) return path;
    return nil;
}
static LMHelper *startHelper(LMMusicController *owner, NSArray *arguments, NSData *input) {
    NSString *script=listenHelper();
    LMHelper *helper=[[LMHelper alloc] initWithName:@"Listen transcript" delegate:owner];
    if (script && [helper launch:[[NSArray arrayWithObjects:@"/usr/bin/python3",@"-B",script,nil]
        arrayByAddingObjectsFromArray:arguments] input:input]) return helper;
    [helper release];
    return nil;
}
static BOOL sessionLocked(void) {
    const char *runtime=getenv("LUMEN_RUN")?:getenv("XDG_RUNTIME_DIR");
    return runtime && *runtime && [[NSFileManager defaultManager] fileExistsAtPath:
        [[NSString stringWithUTF8String:runtime] stringByAppendingPathComponent:@"locked"]];
}
static NSDictionary *refusal(NSString *reason) {
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO],@"ok",reason,@"error",nil];
}

@implementation LMMusicController (Transcript)
// Choosing what to transcribe

- (LMTranscriptScope *)selectedScope {
    if (presentingFilePlayer || !selectedTrack) return nil;
    NSDictionary *point=[self selectedPoint];
    return [LMTranscriptScope scopeForTrack:openBook?:selectedTrack
        at:point?[[point objectForKey:@"start"] doubleValue]:[self bookTime:selectedTrack]];
}
// Buttons beside a row act on that row and the one in the player on what plays.
// The command prefers a row picked since playback began, then what is playing or
// is alone in the compact player.
- (LMTranscriptScope *)transcriptTarget:(id)sender {
    LMTranscriptScope *chosen=[self selectedScope];
    LMTranscriptScope *current=[LMTranscriptScope scopeForTrack:[engine currentTrack] at:[engine positionSeconds]];
    for (int i=0;i<6;i++) if (sender && sender==actions[i]) return chosen;
    if (bar && sender==bar->transcript) return current?:chosen;
    if (chosen && pickedAt==generation) return chosen;
    if (current && ([engine isPlaying] || presentingFilePlayer)) return current;
    if (transcriptOpen && transcript) return transcript;
    return chosen?:current;
}
- (BOOL)hasTranscriptFor:(LMTranscriptScope *)scope { return [phrases count] && [transcript covers:scope]; }
- (NSString *)transcriptCommandFor:(id)sender {
    if (transcriber) return @"Cancel Transcription";
    LMTranscriptScope *target=[self transcriptTarget:sender];
    if ([self hasTranscriptFor:target]) return transcriptOpen?@"Hide Transcript":@"Show Transcript";
    return target?[@"Transcribe " stringByAppendingString:[target kind]]:@"Transcribe Episode / Chapter";
}
- (void)configureTranscriptButton:(LMBarButton *)control label:(NSString *)text {
    LMTranscriptScope *target=[self transcriptTarget:control];
    NSString *name=transcriptOpen?@"Hide transcript":transcriber || [self hasTranscriptFor:target]?@"Show transcript":
        target?[NSString stringWithFormat:@"Transcribe %@ on this computer (Ctrl+T)",[[target kind] lowercaseString]]:LMRemoteAudio;
    [control configure:name label:text selected:transcriptOpen palette:LMPaletteCurrent()];
    [control setEnabled:transcriptOpen || transcriber || target];
}

// The drawer

- (void)hostTranscript {
    NSView *host=presentingFilePlayer?(NSView *)filePlayer:surface;
    if (!host || (!drawer && !transcriptOpen)) return;
    if (!drawer) drawer=[[LMTranscriptDrawer alloc] initWithOwner:self];
    if ([drawer superview]!=host) { [drawer removeFromSuperview]; [host addSubview:drawer]; }
    [drawer setHidden:!transcriptOpen];
}
- (void)refreshTranscript {
    if (transcriptOpen && drawer) [drawer refresh];
}
- (void)layoutTranscript {
    [self hostTranscript];
    if (presentingFilePlayer) { [self sizeFilePlayer]; [filePlayer refresh]; }
    else { [self layoutViews]; [bar refresh]; }
    [self refreshTranscript];
    [self followTranscript];
}
- (void)sizeFilePlayer {
    NSSize size=[filePlayer layout];
    if (!NSEqualSizes(size,[filePlayer frame].size)) [fileWindow setContentSize:size];
}
- (void)showTranscript:(id)sender {
    NSWindow *host=presentingFilePlayer?fileWindow:window;
    if (![host isVisible] || [host isMiniaturized]) [self raisePlayer:nil];
    transcriptOpen=YES; inspectorVisible=NO; navigation=NO;
    [self setPace];
    [self layoutTranscript];
    [drawer focusContent];
}
- (void)hideTranscript:(id)sender {
    if (!transcriptOpen) return;
    BOOL focused=[drawer holdsFocus];
    transcriptOpen=NO;
    if (focused) {
        if (presentingFilePlayer) [filePlayer focusPlayback];
        else [window makeFirstResponder:stageView];
    }
    [self layoutTranscript];
}
- (BOOL)transcriptEscape {
    if (!transcriptOpen || ![drawer holdsFocus]) return NO;
    if ([[drawer->search stringValue] length]) {
        [[drawer window] makeFirstResponder:drawer->list];
        [drawer->search setStringValue:@""]; [drawer searchChanged:nil];
        [self followTranscript];
    } else [self hideTranscript:nil];
    return YES;
}
- (void)followTranscript {
    if (!transcriptOpen || ![phrases count] || ![[drawer window] isVisible] || [[drawer window] isMiniaturized]) return;
    BOOL loaded=[engine state]!=LMPlaybackStopped && [[[engine currentTrack] path] isEqual:[transcript->track path]];
    NSUInteger current=loaded?LMPhraseAt(phrases,[engine positionSeconds]):NSNotFound;
    if (current==drawer->list->playing) return;
    [drawer->list setPlaying:current];
    [drawer->quote setEnabled:[self allowed:@selector(saveQuote:)]];
}

// Transcribing

- (void)setTranscriptNote:(NSString *)text { [transcriptNote autorelease]; transcriptNote=[text copy]; }
- (BOOL)startTranscript:(LMTranscriptScope *)scope {
    if (transcriber || !scope) return NO;
    [scope retain]; [transcript release]; transcript=scope;
    [phrases release]; phrases=nil;
    [self setTranscriptNote:nil]; transcriptCanceled=NO;
    [self hostTranscript];
    transcriber=startHelper(self,[[NSArray arrayWithObject:@"--transcribe-stream"]
        arrayByAddingObjectsFromArray:[scope helperArguments]],nil);
    if (transcriber) {
        transcribing=[LMActivity begin:[@"Transcribing " stringByAppendingString:[scope title]] owner:self
            show:@selector(showTranscript:) stop:@selector(cancelTranscript:)];
        [transcribing setAppIdentifier:@"org.lumenstep.music"];
    } else [self setTranscriptNote:@"Transcription is not installed. Reinstall LumenStep and try again."];
    [self showTranscript:nil];
    [drawer->search setStringValue:@""]; [drawer->list show:nil matching:nil];
    [drawer->progress setCompleted:0 total:0 label:@"Transcribing"];
    [drawer->progress setActive:transcriber!=nil]; [drawer->progress setWorkingDelayed:transcriber!=nil];
    return transcriber!=nil;
}
- (void)transcribe:(id)sender {
    if (transcriber) { [self cancelTranscript:sender]; return; }
    LMTranscriptScope *target=[self transcriptTarget:sender];
    if (!target) { [self showToast:LMRemoteAudio]; return; }
    if (![self hasTranscriptFor:target]) [self startTranscript:target];
    else if (transcriptOpen) [self hideTranscript:sender];
    else [self showTranscript:sender];
}
- (void)toggleTranscript:(id)sender {
    if (transcriptOpen) [self hideTranscript:sender];
    else if (transcriber) [self showTranscript:sender];
    else [self transcribe:sender];
}
- (void)cancelTranscript:(id)sender {
    if (!transcriber || transcriptCanceled) return;
    transcriptCanceled=YES;
    [transcriber requestCancellation];
    [self refreshTranscript];
}
- (void)task:(LMHelper *)helper report:(NSDictionary *)report {
    if (helper==stager) { [stagerReport autorelease]; stagerReport=[report retain]; return; }
    if (helper!=transcriber || transcriptCanceled) return;
    id percent=[report objectForKey:@"progress"], problem=[report objectForKey:@"error"];
    if ([percent isKindOfClass:[NSNumber class]]) {
        int done=[percent intValue];
        if (done<=0) return;
        [drawer->progress setCompleted:done total:100 label:@"Transcribing"];
        [transcribing setProgressCompleted:done total:100];
    } else if ([problem isKindOfClass:[NSString class]]) [self setTranscriptNote:problem];
    else {
        [phrases release]; phrases=[[transcript phrasesFromReport:report] copy];
        if (phrases && ![phrases count]) [self setTranscriptNote:@"No speech found."];
    }
}
- (void)task:(LMHelper *)helper finished:(int)status {
    if (helper==stager) {
        id problem=[stagerReport objectForKey:@"error"];
        BOOL staged=[[stagerReport objectForKey:@"staged"] boolValue];
        [self showToast:staged?@"Draft ready in Assistant. Nothing was sent.":
            [problem isKindOfClass:[NSString class]]?problem:@"Could not reach Assistant. Try again."];
        [stager autorelease]; stager=nil; [stagerReport release]; stagerReport=nil;
        [self refreshTranscript];
        return;
    }
    if (helper!=transcriber) return;
    BOOL waiting=[[drawer window] firstResponder]==drawer->stop;
    [transcriber autorelease]; transcriber=nil;
    [drawer->progress setWorkingDelayed:NO]; [drawer->progress setActive:NO];
    if (!phrases && !transcriptNote) [self setTranscriptNote:@"Could not finish the transcript. Try again."];
    [drawer->list show:phrases matching:nil];
    if (transcriptCanceled) [self hideTranscript:nil];
    if (transcriptCanceled || [phrases count] || !transcriptOpen)   // An open drawer explains a failure itself.
        [self showToast:transcriptCanceled?@"Transcription canceled":[phrases count]?@"Transcript ready":transcriptNote];
    transcriptCanceled=NO;
    [self layoutTranscript];
    if (waiting && transcriptOpen) [drawer focusContent];
    [transcribing finish]; transcribing=nil;
}

// Using phrases

- (BOOL)loadForSeeking:(LMTrack *)track {
    if ([[track path] isEqual:[[engine currentTrack] path]]) return YES;
    NSUInteger i=0;
    while (i<[playbackQueue count] && ![[[playbackQueue objectAtIndex:i] path] isEqual:[track path]]) i++;
    if (i<[playbackQueue count]) [self loadIndex:i context:nil play:NO];
    else {
        BOOL compactPlayer=presentingFilePlayer;
        [self loadIndex:0 context:[NSArray arrayWithObject:track] play:NO external:compactPlayer];
    }
    return [[track path] isEqual:[[engine currentTrack] path]];
}
- (BOOL)seekTo:(double)seconds {
    if ([[engine currentTrack] isStation] || ![engine seekToSeconds:seconds]) return NO;
    [bar refresh];
    if ([fileWindow isVisible]) [filePlayer refreshClock];
    if ([[engine currentTrack] isBook]) [self updatePlayer];
    announceSeek(bus,[engine positionSeconds]);
    [self followTranscript];
    return YES;
}
- (void)playPhrase:(NSUInteger)i {
    if (i>=[phrases count]) return;
    BOOL loaded=[[[engine currentTrack] path] isEqual:[transcript->track path]];
    if (![self loadForSeeking:transcript->track]) { [self showToast:@"Audio unavailable · Restore the file and try again"]; return; }
    [error release]; error=nil;
    if (![self seekTo:phraseStart([phrases objectAtIndex:i])]) { [self showToast:@"Could not move to this phrase"]; return; }
    if (!loaded || [engine state]==LMPlaybackStopped) [engine play];
}
- (NSArray *)quotedPhrases {
    if (!transcriptOpen || transcriber || ![phrases count]) return nil;
    LMTranscriptList *list=drawer->list;
    NSUInteger selected=[list selectedPhrase];
    if (selected!=NSNotFound) return [NSArray arrayWithObject:[phrases objectAtIndex:selected]];
    if ([[drawer->search stringValue] length]) {
        NSMutableArray *found=[NSMutableArray array];
        for (NSNumber *n in list->shown) [found addObject:[phrases objectAtIndex:[n unsignedIntegerValue]]];
        return [found count]?found:nil;
    }
    return list->playing<[phrases count]?[NSArray arrayWithObject:[phrases objectAtIndex:list->playing]]:nil;
}
- (void)saveQuote:(id)sender {
    NSArray *quoted=[self quotedPhrases];
    if (!quoted) return;
    NSString *file=LMSaveQuote(transcript,quoted);
    if (!file) { [self showToast:@"Could not save the quote · Check free space and try again"]; return; }
    for (NSString *editor in [NSArray arrayWithObjects:@"/usr/bin/lumen-editor",
        @"/usr/lib/lumenstep/work/editor/start-installed",@"/work/editor/start",nil]) {
        if (![[NSFileManager defaultManager] isExecutableFileAtPath:editor]) continue;
        NSTask *opener=[[NSTask new] autorelease];
        // Editor's launcher would otherwise hand the file back to Listen.
        NSMutableDictionary *environment=[[[[NSProcessInfo processInfo] environment] mutableCopy] autorelease];
        [environment removeObjectForKey:@"LUMEN_APP_ID"];
        [opener setEnvironment:environment]; [opener setLaunchPath:editor];
        [opener setArguments:[NSArray arrayWithObject:file]];
        @try {
            [opener launch];
            [self showToast:[NSString stringWithFormat:@"Opened “%@” in Editor",[file lastPathComponent]]];
            return;
        } @catch (NSException *exception) { (void)exception; }
    }
    [self showToast:[@"Editor is not available. Saved " stringByAppendingString:[file stringByAbbreviatingWithTildeInPath]]];
}
- (void)summarizeTranscript:(id)sender {
    if (![self allowed:@selector(summarizeTranscript:)]) return;
    stager=startHelper(self,[NSArray arrayWithObjects:@"--summarize-assistant",transcript->file,
        @"--title",[transcript title],@"--transcript-json",@"-",nil],[transcript helperInputForPhrases:phrases]);
    [self showToast:stager?@"Preparing a draft for Assistant…":@"Could not reach Assistant. Try again."];
    [self refreshTranscript];
}

// Requests from -SeekSeconds and org.lumenstep.MCP

- (LMTrack *)trackContaining:(NSString *)file from:(double *)start {
    NSMutableArray *known=[NSMutableArray array];
    if ([engine currentTrack]) [known addObject:[engine currentTrack]];
    [known addObjectsFromArray:playbackQueue]; [known addObjectsFromArray:[listen->catalog allValues]];
    for (LMTrack *track in known) {
        *start=LMStartOfFileInTrack(file,track);
        if (*start>=0) return track;
    }
    return nil;
}
- (NSDictionary *)openFile:(NSString *)file at:(double)seconds refusal:(NSString *)problem {
    if (![self openURLs:[NSArray arrayWithObject:file] at:seconds]) return refusal(problem);
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES],@"ok",
        [NSNumber numberWithDouble:seconds],@"seconds",[NSNumber numberWithBool:requestedSeek>=0],@"opening",nil];
}
- (NSDictionary *)seekFile:(NSString *)file to:(double)seconds play:(BOOL)play {
    LMTrack *track=[engine currentTrack];
    double start=0;
    if ([file length]) {
        NSString *type=[[[NSFileManager defaultManager] attributesOfItemAtPath:file error:NULL] fileType];
        NSString *problem=[NSString stringWithFormat:@"Listen cannot open %@.",LMShareableText([file lastPathComponent])];
        if (![file isAbsolutePath] || ![type isEqual:NSFileTypeRegular]) return refusal(problem);
        track=[self trackContaining:file from:&start];
        if (!track) return [self openFile:file at:seconds refusal:problem];
        [[track retain] autorelease];
        // A song opens in the compact player, as it does without a position.
        BOOL open=[engine isPlaying] || [window isVisible] || [fileWindow isVisible];
        if (![track isBook] && ![track isEpisode] && !(open && [[track path] isEqual:[[engine currentTrack] path]]))
            return [self openFile:file at:seconds refusal:problem];
        play=play || ![[track path] isEqual:[[engine currentTrack] path]];
        if (![self loadForSeeking:track]) return refusal(problem);
        seconds+=start;
    }
    if (!track) return refusal(@"Nothing is open in Listen. Give the path of an audio file.");
    if ([track isStation]) return refusal(@"Live radio has no position to move to.");
    if ([engine durationSeconds]>0 && seconds>[engine durationSeconds]) return refusal([NSString stringWithFormat:
        @"That is after the end of %@.",LMShareableText([track title])]);
    if (![self seekTo:seconds]) return refusal(@"Listen cannot move in this audio.");
    if (play && ![engine isPlaying]) [engine play];
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES],@"ok",
        [NSNumber numberWithDouble:seconds-start],@"seconds",LMShareableText([track title]),@"title",nil];
}
- (void)applyRequestedSeek {
    if (requestedSeek<0) return;
    double seconds=requestedSeek;
    requestedSeek=-1;
    if (![engine currentTrack] && queueIndex>=0) { pendingPosition=seconds; return; }
    NSDictionary *result=[self seekFile:nil to:seconds play:NO];
    if (![[result objectForKey:@"ok"] boolValue]) [self showToast:[result objectForKey:@"error"]];
}

- (NSDictionary *)lumenMCPContext {
    if (sessionLocked()) return refusal(@"Session is locked.");
    LMTrack *track=[engine currentTrack];
    BOOL playing=[engine isPlaying], paused=[engine isPaused];
    double position=track?[engine positionSeconds]:0, length=track?[engine durationSeconds]:0;
    NSMutableDictionary *context=[NSMutableDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:YES],@"ok",
        [NSNumber numberWithBool:playing],@"playing",[NSNumber numberWithBool:paused],@"paused",
        playing?@"Playing":paused?@"Paused":@"Stopped",@"status",
        LMShareableText([track title]),@"title",LMShareableText([track artist]),@"artist",
        LMShareableText([track album]),@"album",
        presentingFilePlayer?@"Audio File":LMShareableText(sectionName),@"section",
        [NSNumber numberWithDouble:position],@"position_seconds",[NSNumber numberWithDouble:length],@"duration_seconds",
        [NSNumber numberWithBool:track && ![track isStation] && length>0],@"can_seek",
        [NSNumber numberWithBool:transcriptOpen],@"transcript_open",
        [NSNumber numberWithBool:transcriber!=nil],@"transcribing",
        [NSNumber numberWithUnsignedInteger:[phrases count]],@"transcript_segment_count",nil];
    NSString *chapter=[[track chapterAt:position] objectForKey:@"title"];
    if (chapter) [context setObject:LMShareableText(chapter) forKey:@"chapter"];
    NSString *file=LMLocalAudioPath(track,position);
    if (file) [context setObject:file forKey:@"local_path"];
    return context;
}
- (NSDictionary *)lumenMCPPerform:(NSString *)operation arguments:(NSDictionary *)args {
    if (sessionLocked()) return refusal(@"Session is locked.");
    if (![args isKindOfClass:[NSDictionary class]]) args=[NSDictionary dictionary];
    if ([operation isEqual:@"get_status"]) return [self lumenMCPContext];
    if ([NSApp modalWindow] || [window attachedSheet]) return refusal(@"Finish the open dialog in Listen first.");
    if ([operation isEqual:@"seek_seconds"]) {
        id where=[args objectForKey:@"seconds"], file=[args objectForKey:@"path"], query=[args objectForKey:@"query"];
        BOOL given=[where isKindOfClass:[NSNumber class]];
        double seconds=given?[where doubleValue]:0;
        if (!isfinite(seconds) || seconds<0) return refusal(@"Give a position in seconds.");
        if ([query isKindOfClass:[NSString class]] && [query length]) {
            // The first match from there on, in the transcript that is open.
            NSIndexSet *found=LMPhrasesMatching(phrases,query);
            NSUInteger i=[found firstIndex];
            while (i!=NSNotFound && phraseStart([phrases objectAtIndex:i])<seconds) i=[found indexGreaterThanIndex:i];
            if (i==NSNotFound) return refusal(@"No phrase in the open transcript matches.");
            [self playPhrase:i];
            [self raisePlayer:nil];
            return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES],@"ok",
                [phrases objectAtIndex:i],@"phrase",[[phrases objectAtIndex:i] objectForKey:@"start"],@"seconds",nil];
        }
        if (!given) return refusal(@"Give a position in seconds.");
        NSDictionary *result=[self seekFile:[file isKindOfClass:[NSString class]]?file:nil to:seconds
            play:[[args objectForKey:@"play"] isKindOfClass:[NSNumber class]] && [[args objectForKey:@"play"] boolValue]];
        if ([[result objectForKey:@"ok"] boolValue]) [self raisePlayer:nil];
        return result;
    }
    if ([operation isEqual:@"transcribe"] || [operation isEqual:@"open_transcript"]) {
        LMTranscriptScope *target=[self transcriptTarget:nil];
        if (!transcriber) {
            if (!target) return refusal([engine currentTrack]?LMRemoteAudio:@"Open an audio file in Listen first.");
            if ([self hasTranscriptFor:target]) [self showTranscript:nil];
            else if (![self startTranscript:target]) return refusal(transcriptNote);
        } else [self showTranscript:nil];
        return [self lumenMCPContext];
    }
    return refusal(@"Unknown Listen operation.");
}
@end
