// SPDX-License-Identifier: GPL-2.0-or-later

@interface LMFilePlayer : NSView {
    LMMusicController *controller;
    LMTransportButton *previous, *play, *next;
    LMBarButton *mute, *add, *transcript, *libraryButton;
    LMTransportSlider *volume;
    LMBarField *percent;
    NSTextField *titleField, *artistField, *queueField, *feedback;
    LMPlaybackTime *time;
    NSImage *cover;
    NSString *coverPath;
    GSubprocess *coverRequest;
}
- (id)initWithOwner:(LMMusicController *)owner;
- (NSSize)layout;
- (void)linkKeys;
- (void)refresh;
- (void)refreshFeedback;
- (void)refreshClock;
- (void)focusPlayback;
- (void)cancelScrub;
- (void)clearArtwork;
- (void)receiveArtwork:(GBytes *)bytes from:(GSubprocess *)request;
@end

static void finishFileArtwork(GObject *object, GAsyncResult *result, gpointer data) {
    LMFilePlayer *view=data;
    GSubprocess *request=G_SUBPROCESS(object);
    GBytes *bytes=NULL;
    gboolean read=g_subprocess_communicate_finish(request,result,&bytes,NULL,NULL);
    [view receiveArtwork:read && g_subprocess_get_successful(request)?bytes:NULL from:request];
    if (bytes) g_bytes_unref(bytes);
    [view release];
}

static NSTextField *fileLabel(NSView *host, Class type) {
    NSTextField *field=[[[type alloc] initWithFrame:NSZeroRect] autorelease];
    [field setBezeled:NO]; [field setDrawsBackground:NO];
    [field setEditable:NO]; [field setSelectable:NO];
    [[field cell] setLineBreakMode:NSLineBreakByTruncatingTail];
    [host addSubview:field];
    return field;
}

@implementation LMFilePlayer
- (id)initWithOwner:(LMMusicController *)owner {
    if (!(self=[super initWithFrame:NSZeroRect])) return nil;
    controller=owner;
    titleField=fileLabel(self,[NSTextField class]);
    artistField=fileLabel(self,[NSTextField class]);
    queueField=fileLabel(self,[NSTextField class]);
    feedback=fileLabel(self,[MusicStatus class]);

    time=[[[LMPlaybackTime alloc] initWithFrame:NSZeroRect] autorelease];
    [time setTarget:self]; [time setAction:@selector(seek:)];
    [time setToggleAction:@selector(toggle:)]; [self addSubview:time];
    LMTransportButton **buttons[]={&previous,&play,&next};
    SEL commands[]={@selector(previousTrack:),@selector(togglePlayPause:),@selector(nextTrack:)};
    for (int i=0;i<3;i++) {
        LMTransportButton *control=[[[LMTransportButton alloc] initWithFrame:NSZeroRect] autorelease];
        [control setTarget:controller]; [control setAction:commands[i]]; [self addSubview:control];
        *buttons[i]=control;
    }
    mute=button(self,controller,@selector(toggleMute:),@"Mute");
    volume=[[[LMTransportSlider alloc] initWithFrame:NSZeroRect] autorelease];
    [volume setMaxValue:100]; [volume setToolTip:@"Volume (%)"]; [volume setContinuous:YES];
    [volume setTarget:self]; [volume setAction:@selector(changeVolume:)]; [self addSubview:volume];
    percent=[[[LMBarField alloc] initWithFrame:NSZeroRect] autorelease];
    [percent setToolTip:@"Volume (0–100%)"];
    [percent setTarget:self]; [percent setAction:@selector(changeVolume:)]; [self addSubview:percent];
    add=button(self,controller,@selector(addCurrentFileToLibrary:),@"Add to Library");
    [add setIcon:LMIconPlus]; [add setTonal:YES];
    transcript=button(self,controller,@selector(toggleTranscript:),@"Transcript");
    [transcript setIcon:LMIconList];
    libraryButton=button(self,controller,@selector(showLibrary:),@"Open Library");
    [libraryButton setIcon:LMIconColumns];
    [self linkKeys];
    return self;
}
- (void)dealloc {
    [self clearArtwork]; [super dealloc];
}
- (void)linkKeys {
    LMTranscriptDrawer *d=controller->transcriptOpen && [controller->drawer superview]==self?controller->drawer:nil;
    NSView *order[]={time,previous,play,next,mute,volume,percent,add,transcript,libraryButton,
        d?d->search:nil,d?d->list:nil,d?d->stop:nil,d?d->quote:nil,d?d->summary:nil,d?d->close:nil};
    linkKeyViews(order,sizeof(order)/sizeof(*order),self);
}
- (BOOL)isFlipped { return YES; }
- (void)focusPlayback { [[self window] makeFirstResponder:time]; }
- (void)cancelScrub { [time cancelTrackingTime]; }
- (void)clearArtwork {
    if (coverRequest) {
        g_subprocess_force_exit(coverRequest); g_clear_object(&coverRequest);
    }
    [coverPath release]; coverPath=nil;
    [cover release]; cover=nil;
}
- (void)loadArtworkForPath:(NSString *)path {
    if ((!path && !coverPath) || [path isEqualToString:coverPath]) return;
    [self clearArtwork];
    if (!path) return;
    coverPath=[path copy];
    // Read one attached image from local media on a helper process. Its
    // dimensions and output are bounded and the sleeve is visible immediately.
    const char *arguments[]={"/usr/bin/ffmpeg","-nostdin","-v","error","-threads","1",
        "-filter_threads","1","-max_pixels","16777216","-protocol_whitelist","file",
        "-i",[path fileSystemRepresentation],"-map","0:v:disp:attached_pic","-frames:v","1",
        "-vf","scale=256:256:force_original_aspect_ratio=decrease","-threads","1",
        "-f","image2pipe","-c:v","mjpeg","pipe:1",NULL};
    coverRequest=g_subprocess_newv(arguments,G_SUBPROCESS_FLAGS_STDOUT_PIPE|G_SUBPROCESS_FLAGS_STDERR_SILENCE,NULL);
    if (coverRequest) g_subprocess_communicate_async(coverRequest,NULL,NULL,finishFileArtwork,[self retain]);
}
- (void)receiveArtwork:(GBytes *)bytes from:(GSubprocess *)request {
    if (request!=coverRequest) return;
    g_clear_object(&coverRequest);
    if (bytes) {
        gsize length=0;
        gconstpointer pixels=g_bytes_get_data(bytes,&length);
        if (length && length<=512*1024) cover=[[NSImage alloc] initWithData:[NSData dataWithBytes:pixels length:length]];
    }
    [self setNeedsDisplay:YES];
}
- (NSSize)layout {
    CGFloat s=controller->scale, padding=LMSpace6;
    CGFloat w=448+(s-1)*152, right=w-padding;
    CGFloat control=MAX(LMSizeTarget,LMTypeActionHeight*s+LMSpace2);
    CGFloat top=LMSizeHeader+LMSpace4, art=104;
    CGFloat hero=MAX(art,(LMTypeTitleHeight+LMTypeLabelHeight+LMTypeCaptionHeight)*s+LMSpace4);
    CGFloat textX=padding+art+LMSpace5;
    CGFloat y=top+(hero-(LMTypeTitleHeight+LMTypeLabelHeight+LMTypeCaptionHeight)*s-LMSpace2)/2;
    NSTextField *labels[]={titleField,artistField,queueField};
    CGFloat heights[]={LMTypeTitleHeight,LMTypeLabelHeight,LMTypeCaptionHeight};
    for (int i=0;i<3;i++) {
        [labels[i] setFrame:NSMakeRect(textX,y,right-textX,heights[i]*s)];
        y+=heights[i]*s+LMSpace1;
    }
    y=top+hero;
    [feedback setFrame:NSMakeRect(padding,y,right-padding,LMTypeCaptionHeight*s)];
    y+=NSHeight([feedback frame])-LMSpace1;
    CGFloat clock=52*s;
    [time setFrame:NSMakeRect(padding+clock,y,right-padding-2*clock,control)];
    y+=control+LMSpace1;
    CGFloat primary=MAX(LMSizeTouchTarget,control);
    [previous setFrame:NSMakeRect(padding,y+(primary-control)/2,control,control)];
    [play setFrame:NSMakeRect(padding+control+LMSpace1,y,primary,primary)];
    [next setFrame:NSMakeRect(NSMaxX([play frame])+LMSpace1,y+(primary-control)/2,control,control)];
    [mute setFont:LMFont(LMTypeActionSize*s,NO)];
    CGFloat numeric=48+24*(s-1), level=88+30*(s-1);
    CGFloat muteWidth=ceil(LMStableTextWidth(@"Unmute",LMTypeActionSize*s,LMTypeSemiBoldWeight))+2*LMSpace3;
    CGFloat soundY=y+(primary-control)/2;
    [percent setFrame:NSMakeRect(right-numeric,soundY,numeric,control)];
    [volume setFrame:NSMakeRect(NSMinX([percent frame])-level-LMSpace2,soundY,level,control)];
    [mute setFrame:NSMakeRect(NSMinX([volume frame])-muteWidth-LMSpace2,soundY,muteWidth,control)];
    y+=primary+2*LMSpace3+LMStrokeRule;
    [add setFont:LMFont(LMTypeActionSize*s,NO)]; [libraryButton setFont:[add font]];
    CGFloat addWidth=LMStableTextWidth(@"Add to Library",LMTypeActionSize*s,LMTypeSemiBoldWeight)+
        LMSizeIcon+LMSpace2+2*LMSpace3;
    [add setFrame:NSMakeRect(padding,y,ceil(addWidth),control)];
    CGFloat libraryWidth=ceil([libraryButton fittingSize].width);
    [libraryButton setFrame:NSMakeRect(right-libraryWidth,y,libraryWidth,control)];
    [transcript setFrame:NSMakeRect(NSMinX([libraryButton frame])-LMSpace2-control,y,control,control)];
    y+=control+LMSpace4;
    if (controller->transcriptOpen && [controller->drawer superview]==self) {
        NSScreen *screen=[[self window] screen]?:[NSScreen mainScreen];
        // The window opened in the middle of the screen and grows downward from there.
        CGFloat room=MAX(5*LMSizeRow*s,floor((NSHeight([screen visibleFrame])-y)/2)-LMSpace8);
        [controller->drawer setFrame:NSMakeRect(0,y,w,MIN(room,LMLayoutDetailMin*s))];
        y=NSMaxY([controller->drawer frame]);
    }
    [self linkKeys];
    return NSMakeSize(w,y);
}
- (void)refreshClock {
    LMAudioEngine *engine=controller->engine;
    [time displaySeconds:[engine positionSeconds] duration:[engine durationSeconds]
        identity:[NSNumber numberWithUnsignedInteger:controller->generation]];
    [self setNeedsDisplay:YES];
}
- (void)refreshFeedback {
    NSString *notice=controller->error?:controller->statusToast?:@"";
    LMPalette p=LMPaletteCurrent();
    [feedback setFont:LMFont(LMTypeCaptionSize*controller->scale,NO)];
    [feedback setTextColor:LMRawColor(controller->error?p.critical:p.mutedStrong)];
    [feedback setStringValue:notice]; [feedback setToolTip:notice]; [feedback setHidden:![notice length]];
}
- (void)refresh {
    LMAudioEngine *engine=controller->engine;
    LMTrack *track=[engine currentTrack];
    BOOL playing=[engine isPlaying];
    LMPalette p=LMPaletteCurrent();
    CGFloat s=controller->scale;
    NSString *title=[track title]?:@"Audio File";
    NSString *artist=[track artist]?:@"";
    [titleField setFont:LMFont(LMTypeTitleSize*s,YES)];
    [titleField setTextColor:LMRawColor(p.ink)]; [titleField setStringValue:title]; [titleField setToolTip:title];
    [artistField setFont:LMFont(LMTypeLabelSize*s,NO)];
    [artistField setTextColor:LMRawColor(p.mutedStrong)]; [artistField setStringValue:artist]; [artistField setToolTip:artist];
    NSUInteger count=[controller->playbackQueue count];
    NSString *position=count>1?[NSString stringWithFormat:@"%ld of %lu",(long)controller->queueIndex+1,(unsigned long)count]:@"";
    [queueField setFont:LMFont(LMTypeCaptionSize*s,NO)];
    [queueField setTextColor:LMRawColor(p.mutedStrong)]; [queueField setStringValue:position];
    [self refreshFeedback];

    [previous setSymbol:LMTransportPrevious name:@"Previous track (Ctrl+[)"];
    [previous setEnabled:track!=nil];
    [next setSymbol:LMTransportNext name:@"Next track (Ctrl+])"];
    [next setEnabled:[controller canNext]];
    [play setSymbol:playing?LMTransportPause:LMTransportPlay name:playing?@"Pause (Ctrl+P)":@"Play (Ctrl+P)"];
    [play setEnabled:track!=nil];

    NSString *sound=[engine isMuted]?@"Unmute":@"Mute";
    [mute configure:sound label:sound selected:[engine isMuted] palette:p];
    int value=round([engine volume]*100);
    [volume setIntValue:value];
    [percent setFont:LMFont(LMTypeActionSize*s,NO)];
    if (![percent currentEditor]) [percent setIntValue:value];

    BOOL included=track && [controller->library trackForPath:[track path]];
    NSString *addTitle=included?@"In Library":@"Add to Library";
    [add setIcon:included?-1:LMIconPlus];
    [add configure:addTitle label:addTitle selected:NO palette:p]; [add setEnabled:track && !included];
    [controller configureTranscriptButton:transcript label:@""];
    [libraryButton configure:@"Open Library" label:@"Open Library" selected:NO palette:p];
    [self loadArtworkForPath:[track path]];
    [self refreshClock];
}
- (void)toggle:(id)sender { [controller togglePlayPause:sender]; }
- (void)seek:(id)sender {
    [controller seekTo:[time doubleValue]];
}
- (void)changeVolume:(id)sender {
    [controller setVolumeLevel:MAX(0,MIN(100,[sender intValue]))/100.f];
    if (sender==percent) [[self window] makeFirstResponder:volume];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    [LMRawColor(p.windowBg) set]; NSRectFill(dirty);
    LMTrack *track=[controller->engine currentTrack];
    NSRect art=NSMakeRect(LMSpace6,LMSizeHeader+LMSpace4,104,104);
    if (track) {
        NSSize size=[cover size];
        if (size.width>0 && size.height>0) {
            CGFloat zoom=MAX(NSWidth(art)/size.width,NSHeight(art)/size.height);
            NSSize scaled=NSMakeSize(size.width*zoom,size.height*zoom);
            NSRect destination=NSMakeRect(NSMidX(art)-scaled.width/2,NSMidY(art)-scaled.height/2,scaled.width,scaled.height);
            [NSGraphicsContext saveGraphicsState];
            [[NSBezierPath bezierPathWithRoundedRect:art xRadius:LMRadiusControlSelected yRadius:LMRadiusControlSelected] addClip];
            [cover drawInRect:destination fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1 respectFlipped:YES hints:nil];
            [NSGraphicsContext restoreGraphicsState];
        } else {
            NSString *key=[[track album] isEqualToString:@"Single / Unknown Album"]?[track title]:[track album];
            drawAlbumArtwork(art,key,LMRadiusControlSelected);
        }
    }
    CGFloat width=NSWidth([self bounds]), caption=LMTypeCaptionSize*controller->scale;
    NSRect rail=[time frame];
    CGFloat right=width-LMSpace6;
    label(LMPlaybackClock([time doubleValue]),NSMakeRect(LMSpace6,NSMinY(rail),NSMinX(rail)-LMSpace6,NSHeight(rail)),caption,NO,p.mutedStrong);
    drawCenteredText(LMPlaybackClock([time maxValue]),NSMakeRect(NSMaxX(rail),NSMinY(rail),right-NSMaxX(rail),NSHeight(rail)),caption,NO,p.mutedStrong);
    [LMColorBorder() set];
    NSRectFill(NSMakeRect(0,NSMinY([add frame])-LMSpace3-LMStrokeRule,width,LMStrokeRule));
}
@end

@interface LMFilePlayerWindow : LMUtilityWindow
@end
@implementation LMFilePlayerWindow
- (void)resignKeyWindow {
    [(LMFilePlayer *)[self contentView] cancelScrub];
    [super resignKeyWindow];
}
- (void)sendEvent:(NSEvent *)event {
    if ([event type]==NSKeyDown && ![self attachedSheet] && ![NSApp modalWindow]) {
        NSString *chars=[event charactersIgnoringModifiers];
        unichar key=[chars length]?[chars characterAtIndex:0]:0;
        if (key==27 && [(LMMusicController *)[self delegate] transcriptEscape]) return;
        if (key=='\t' || key==NSBackTabCharacter) {
            if (([event modifierFlags]&NSShiftKeyMask) || key==NSBackTabCharacter) [self selectPreviousKeyView:nil];
            else [self selectNextKeyView:nil];
            return;
        }
    }
    [super sendEvent:event];
}
@end
