// SPDX-License-Identifier: GPL-2.0-or-later
// Interactive Quick Look preview window (images, text/RTF/Markdown, folders, packages, video & audio)
// for the Lumen Files viewer.

// Each line of a text costs the window time before it can answer again. A log of
// a megabyte would hold it for over a second, and a file of short lines for good.
enum { FilesQuickLookLines = 3000 };

@interface NSObject (LumenQuickLookHost)
- (void)moveSelectionBy:(NSInteger)delta;
- (void)quickLookClose;
- (void)moveSelectionByRow:(NSInteger)direction;
- (void)quickLookActivateCurrent;
@end

@interface NSObject (LumenQuickLookMetaHost)
- (void)quickLookMediaMetadataDidChange;
@end

// --- Shared media transport vector icons ---

static void drawPlayGlyph(NSRect r, NSColor *color)
{
    CGFloat cx = NSMidX(r), cy = NSMidY(r);
    CGFloat s = MIN(NSWidth(r), NSHeight(r)) * 0.38;
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p moveToPoint:NSMakePoint(cx - s * 0.65, cy - s)];
    [p lineToPoint:NSMakePoint(cx + s * 0.95, cy)];
    [p lineToPoint:NSMakePoint(cx - s * 0.65, cy + s)];
    [p closePath];
    [color setFill];
    [p fill];
}

static void drawPauseGlyph(NSRect r, NSColor *color)
{
    CGFloat cx = NSMidX(r), cy = NSMidY(r);
    CGFloat h = MIN(NSWidth(r), NSHeight(r)) * 0.44;
    CGFloat bw = MAX(2.5, h * 0.28);
    CGFloat gap = MAX(2.5, bw * 0.9);
    [color setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cx - gap * 0.5 - bw, cy - h * 0.5, bw, h) xRadius:1 yRadius:1] fill];
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cx + gap * 0.5, cy - h * 0.5, bw, h) xRadius:1 yRadius:1] fill];
}

static void drawSpeakerGlyph(NSRect r, BOOL muted, double volume, NSColor *color)
{
    CGFloat cx = NSMidX(r), cy = NSMidY(r);
    NSBezierPath *body = [NSBezierPath bezierPath];
    [body moveToPoint:NSMakePoint(cx - 7, cy - 2.5)];
    [body lineToPoint:NSMakePoint(cx - 3.5, cy - 2.5)];
    [body lineToPoint:NSMakePoint(cx + 0.5, cy - 6.0)];
    [body lineToPoint:NSMakePoint(cx + 0.5, cy + 6.0)];
    [body lineToPoint:NSMakePoint(cx - 3.5, cy + 2.5)];
    [body lineToPoint:NSMakePoint(cx - 7, cy + 2.5)];
    [body closePath];
    [color setFill];
    [body fill];

    [color setStroke];
    if (muted || volume <= 0.01) {
        NSBezierPath *x = [NSBezierPath bezierPath];
        [x setLineWidth:1.5];
        [x setLineCapStyle:NSRoundLineCapStyle];
        [x moveToPoint:NSMakePoint(cx + 2.5, cy - 3.0)];
        [x lineToPoint:NSMakePoint(cx + 7.5, cy + 3.0)];
        [x moveToPoint:NSMakePoint(cx + 7.5, cy - 3.0)];
        [x lineToPoint:NSMakePoint(cx + 2.5, cy + 3.0)];
        [x stroke];
    } else {
        NSBezierPath *w1 = [NSBezierPath bezierPath];
        [w1 setLineWidth:1.4];
        [w1 setLineCapStyle:NSRoundLineCapStyle];
        [w1 appendBezierPathWithArcWithCenter:NSMakePoint(cx + 1.0, cy) radius:3.6 startAngle:-46 endAngle:46 clockwise:NO];
        [w1 stroke];
        if (volume > 0.45) {
            NSBezierPath *w2 = [NSBezierPath bezierPath];
            [w2 setLineWidth:1.4];
            [w2 setLineCapStyle:NSRoundLineCapStyle];
            [w2 appendBezierPathWithArcWithCenter:NSMakePoint(cx + 1.0, cy) radius:6.4 startAngle:-46 endAngle:46 clockwise:NO];
            [w2 stroke];
        }
    }
}

// --- macOS-inspired Quick Look Media View (Video + Audio) ---

@interface LumenQuickLookMediaView : NSView
{
@public
    id metaDelegate;
    FSNode *node;
    LumenMediaPlayer *player;
    NSTimer *pollTimer;

    BOOL draggingScrub;
    BOOL draggingVolume;
    double scrubPreviewTime;
    double lastScrubSeekTs;
    double lastInteractionTs;
    BOOL hudVisible;

    NSRect playBtnRect;
    NSRect scrubTrackRect;
    NSRect scrubHitRect;
    NSRect muteBtnRect;
    NSRect volumeTrackRect;
    NSRect volumeHitRect;
    NSRect hudRect;
    NSString *tempMediaPath;
}
- (id)initWithFrame:(NSRect)frame delegate:(id)del;
- (void)loadNode:(FSNode *)aNode isVideo:(BOOL)videoFlag;
- (void)stopPlayback;
- (void)togglePlayPause;
- (void)toggleMute;
- (void)seekByDelta:(double)delta;
- (NSString *)formattedHeaderMeta;
@end

@implementation LumenQuickLookMediaView

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }

- (id)initWithFrame:(NSRect)frame delegate:(id)del
{
    self = [super initWithFrame:frame];
    if (!self) return nil;
    metaDelegate = del;
    player = [[LumenMediaPlayer alloc] init];
    hudVisible = YES;
    return self;
}

- (void)dealloc
{
    [self stopPlayback];
    [player release];
    [node release];
    [super dealloc];
}

static double lumenMonotonicSeconds(void)
{
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) == 0) {
        return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
    }
    return 0.0;
}

- (void)noteInteraction
{
    lastInteractionTs = lumenMonotonicSeconds();
    if (!hudVisible) {
        hudVisible = YES;
        [self setNeedsDisplay:YES];
    }
}

static NSString *lumenQuickLookTempDir(void)
{
    const char *run = getenv("LUMEN_RUN") ?: getenv("XDG_RUNTIME_DIR");
    NSString *base = (run && run[0] == '/') ? [NSString stringWithUTF8String:run] : NSTemporaryDirectory();
    NSString *dir = [base stringByAppendingPathComponent:
        [NSString stringWithFormat:@"lumen-files-ql-%d-%d", (int)getuid(), (int)getpid()]];
    mkdir([dir fileSystemRepresentation], 0700);
    chmod([dir fileSystemRepresentation], 0700);
    return dir;
}

static void lumenCleanupQuickLookTempDir(void)
{
    const char *run = getenv("LUMEN_RUN") ?: getenv("XDG_RUNTIME_DIR");
    NSString *base = (run && run[0] == '/') ? [NSString stringWithUTF8String:run] : NSTemporaryDirectory();
    NSString *dir = [base stringByAppendingPathComponent:
        [NSString stringWithFormat:@"lumen-files-ql-%d-%d", (int)getuid(), (int)getpid()]];
    [[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
}

- (void)stopPlayback
{
    if (pollTimer) {
        [pollTimer invalidate];
        [pollTimer release];
        pollTimer = nil;
    }
    [player stop];
    if (tempMediaPath) {
        unlink([tempMediaPath fileSystemRepresentation]);
        [tempMediaPath release];
        tempMediaPath = nil;
    }
    draggingScrub = NO;
    draggingVolume = NO;
}

- (void)loadNode:(FSNode *)aNode isVideo:(BOOL)videoFlag
{
    [self stopPlayback];
    [aNode retain]; [node release]; node = aNode;
    hudVisible = YES;
    lastInteractionTs = lumenMonotonicSeconds();
    if (!aNode) return;

    NSString *openPath = [aNode path];
    if ([aNode isVirtualArchiveEntry]) {
        LMArchiveIndex *idx = [LMArchiveIndex indexForArchiveAtPath:[aNode virtualArchiveFilePath] error:NULL];
        NSString *ext = [[aNode name] pathExtension];
        NSString *tmpName = [ext length]
            ? [NSString stringWithFormat:@"ql-%@.%@", [[NSUUID UUID] UUIDString], ext]
            : [NSString stringWithFormat:@"ql-%@", [[NSUUID UUID] UUIDString]];
        NSString *tmpFile = [lumenQuickLookTempDir() stringByAppendingPathComponent:tmpName];
        NSString *extErr = nil;
        if (!idx || ![idx extractEntryAtInnerPath:[aNode virtualArchiveInnerPath]
                                           toPath:tmpFile
                                         maxBytes:(64ULL * 1024ULL * 1024ULL)
                                       cancelFlag:NULL
                                            error:&extErr]) {
            player->isVideo = videoFlag;
            player->hasError = YES;
            [player->errorMessage release];
            player->errorMessage = [(extErr ?: @"Extract this archive entry to play media.") copy];
            [self setNeedsDisplay:YES];
            return;
        }
        tempMediaPath = [tmpFile copy];
        openPath = tempMediaPath;
    }

    [player openFile:openPath isVideo:videoFlag autoPlay:YES];
    pollTimer = [[NSTimer scheduledTimerWithTimeInterval:(1.0 / 30.0)
                                                  target:self
                                                selector:@selector(pollTick:)
                                                userInfo:nil
                                                 repeats:YES] retain];
    [self setNeedsDisplay:YES];
}

- (void)togglePlayPause
{
    [self noteInteraction];
    [player togglePlayPause];
    [self setNeedsDisplay:YES];
}

- (void)toggleMute
{
    [self noteInteraction];
    [player setMuted:!player->muted];
    [self setNeedsDisplay:YES];
}

- (void)seekByDelta:(double)delta
{
    [self noteInteraction];
    [player seekByDelta:delta];
    [self setNeedsDisplay:YES];
}

- (NSString *)formattedHeaderMeta
{
    if (!node) return @"";
    NSString *sizeDesc = [[node sizeDescription] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] ?: @"";
    NSMutableArray *parts = [NSMutableArray array];
    [parts addObject:kind(node)];
    if (player && player->isVideo && player->videoWidth > 0 && player->videoHeight > 0) {
        [parts addObject:[NSString stringWithFormat:@"%d × %d", player->videoWidth, player->videoHeight]];
    }
    if (player && player->duration > 0.0) {
        [parts addObject:formatMediaDuration(player->duration)];
    }
    if ([sizeDesc length]) [parts addObject:sizeDesc];
    return [parts componentsJoinedByString:@"  ·  "];
}

- (void)pollTick:(NSTimer *)timer
{
    (void)timer;
    int prevW = player->videoWidth, prevH = player->videoHeight;
    double prevDur = player->duration;

    BOOL changed = [player poll];

    // Auto-hide the video HUD during idle playback (keep visible when paused, scrubbing, or in tests)
    if (player->isVideo && player->playing && !draggingScrub && !draggingVolume &&
        !player->hasError && !getenv("LUMEN_FILES_TEST")) {
        double idle = lumenMonotonicSeconds() - lastInteractionTs;
        if (idle > LMMediaControlsIdleMs / 1000.0 && hudVisible) {
            hudVisible = NO;
            changed = YES;
        }
    } else if (!hudVisible && (!player->isVideo || !player->playing || player->hasError)) {
        hudVisible = YES;
        changed = YES;
    }

    if (player->videoWidth != prevW || player->videoHeight != prevH || fabs(player->duration - prevDur) > 0.4) {
        if ([metaDelegate respondsToSelector:@selector(quickLookMediaMetadataDidChange)]) {
            [metaDelegate quickLookMediaMetadataDidChange];
        }
    }

    if (changed) {
        [self setNeedsDisplay:YES];
    }
}

- (void)computeControlRectsForPill:(NSRect)pill
{
    hudRect = pill;
    CGFloat x = NSMinX(pill) + 10;
    CGFloat midY = NSMidY(pill);
    CGFloat rightEdge = NSMaxX(pill) - 12;

    playBtnRect = NSMakeRect(x, midY - 16, 32, 32);
    x += 36;

    BOOL showVolSlider = NSWidth(pill) >= 360;
    CGFloat volW = showVolSlider ? 56 : 0;
    if (showVolSlider) {
        volumeTrackRect = NSMakeRect(rightEdge - volW, midY - 2, volW, 4);
        volumeHitRect = NSMakeRect(NSMinX(volumeTrackRect) - 4, midY - 12, NSWidth(volumeTrackRect) + 8, 24);
        rightEdge -= (volW + 8);
    } else {
        volumeTrackRect = NSZeroRect;
        volumeHitRect = NSZeroRect;
    }

    muteBtnRect = NSMakeRect(rightEdge - 26, midY - 13, 26, 26);
    rightEdge -= 32;

    BOOL longDur = (player && player->duration >= 3600.0);
    CGFloat leftTimeW = longDur ? 46 : 30;
    CGFloat rightTimeW = longDur ? 52 : 34;
    CGFloat scrubStart = x + leftTimeW + 6;
    CGFloat scrubEnd = rightEdge - rightTimeW - 8;
    if (scrubEnd < scrubStart + 36) scrubEnd = scrubStart + 36;
    scrubTrackRect = NSMakeRect(scrubStart, midY - 2, scrubEnd - scrubStart, 4);
    scrubHitRect = NSMakeRect(scrubStart - 4, midY - 13, (scrubEnd - scrubStart) + 8, 26);
}

- (void)drawTransportBarInRect:(NSRect)pill darkGlass:(BOOL)darkGlass
{
    [self computeControlRectsForPill:pill];

    double dur = player->duration;
    double cur = draggingScrub ? scrubPreviewTime : player->position;
    if (cur < 0.0) cur = 0.0;
    if (dur > 0.0 && cur > dur) cur = dur;
    double frac = (dur > 0.0) ? (cur / dur) : 0.0;
    double rem = (dur > 0.0) ? MAX(0.0, dur - cur) : 0.0;

    NSColor *fgColor = nil;
    NSColor *mutedColor = nil;
    NSColor *trackBg = nil;
    NSColor *trackFill = nil;
    NSColor *knobColor = nil;

    if (darkGlass) {
        [[NSColor colorWithCalibratedRed:0.07 green:0.09 blue:0.12 alpha:0.84] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:11 yRadius:11] fill];
        [[NSColor colorWithCalibratedWhite:1.0 alpha:0.16] setStroke];
        NSBezierPath *border = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(pill, 0.5, 0.5) xRadius:10.5 yRadius:10.5];
        [border setLineWidth:1.0];
        [border stroke];

        fgColor = [NSColor colorWithCalibratedWhite:0.97 alpha:1.0];
        mutedColor = [NSColor colorWithCalibratedRed:0.75 green:0.80 blue:0.87 alpha:1.0];
        trackBg = [NSColor colorWithCalibratedWhite:1.0 alpha:0.24];
        trackFill = [NSColor colorWithCalibratedWhite:0.96 alpha:0.95];
        knobColor = [NSColor whiteColor];

        if (player->playing) drawPauseGlyph(playBtnRect, fgColor);
        else drawPlayGlyph(playBtnRect, fgColor);
    } else {
        // Integrated macOS-style audio card transport bar (Light/Dark/Tinted aware via LumenKit)
        fgColor = LMColorInk();
        mutedColor = LMColorMuted();
        trackBg = LMColor(Border);
        trackFill = LMColorAccent();
        knobColor = LMColorAccent();

        NSRect btnCircle = NSInsetRect(playBtnRect, 1, 1);
        [LMColorAccent() setFill];
        [[NSBezierPath bezierPathWithOvalInRect:btnCircle] fill];
        NSColor *onAcc = LMColorOnAccent();
        if (player->playing) drawPauseGlyph(btnCircle, onAcc);
        else drawPlayGlyph(btnCircle, onAcc);
    }

    // Time labels
    NSString *elapsedStr = formatMediaDuration(cur);
    NSString *remStr = (dur > 0.0) ? [@"-" stringByAppendingString:formatMediaDuration(rem)] : @"--:--";
    NSDictionary *timeAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(11, NO), NSFontAttributeName,
        mutedColor, NSForegroundColorAttributeName, nil];
    CGFloat textY = NSMidY(pill) - 7;
    [elapsedStr drawAtPoint:NSMakePoint(NSMaxX(playBtnRect) + 6, textY) withAttributes:timeAttrs];
    NSSize remSz = [remStr sizeWithAttributes:timeAttrs];
    CGFloat remRight = NSMinX(muteBtnRect) - 8;
    [remStr drawAtPoint:NSMakePoint(MAX(NSMaxX(scrubTrackRect) + 6, remRight - remSz.width), textY) withAttributes:timeAttrs];

    // Scrubber track + fill + knob
    [trackBg setFill];
    [[NSBezierPath bezierPathWithRoundedRect:scrubTrackRect xRadius:2 yRadius:2] fill];
    if (frac > 0.0) {
        NSRect filled = NSMakeRect(NSMinX(scrubTrackRect), NSMinY(scrubTrackRect),
                                   NSWidth(scrubTrackRect) * frac, NSHeight(scrubTrackRect));
        [trackFill setFill];
        [[NSBezierPath bezierPathWithRoundedRect:filled xRadius:2 yRadius:2] fill];
    }
    CGFloat knobD = draggingScrub ? 12.0 : 10.0;
    CGFloat knobX = NSMinX(scrubTrackRect) + NSWidth(scrubTrackRect) * frac - knobD * 0.5;
    CGFloat knobY = NSMidY(scrubTrackRect) - knobD * 0.5;
    [knobColor setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(knobX, knobY, knobD, knobD)] fill];

    // Mute button
    drawSpeakerGlyph(muteBtnRect, player->muted, player->volume, fgColor);

    // Volume slider
    if (!NSIsEmptyRect(volumeTrackRect)) {
        double effVol = player->muted ? 0.0 : player->volume;
        [trackBg setFill];
        [[NSBezierPath bezierPathWithRoundedRect:volumeTrackRect xRadius:2 yRadius:2] fill];
        if (effVol > 0.0) {
            NSRect vf = NSMakeRect(NSMinX(volumeTrackRect), NSMinY(volumeTrackRect),
                                   NSWidth(volumeTrackRect) * effVol, NSHeight(volumeTrackRect));
            [trackFill setFill];
            [[NSBezierPath bezierPathWithRoundedRect:vf xRadius:2 yRadius:2] fill];
        }
        CGFloat vkD = draggingVolume ? 10.0 : 8.5;
        CGFloat vkX = NSMinX(volumeTrackRect) + NSWidth(volumeTrackRect) * effVol - vkD * 0.5;
        CGFloat vkY = NSMidY(volumeTrackRect) - vkD * 0.5;
        [knobColor setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(vkX, vkY, vkD, vkD)] fill];
    }
}

- (void)drawVideoInBounds:(NSRect)bounds
{
    CGFloat w = NSWidth(bounds), h = NSHeight(bounds);
    // Theater canvas stays deep dark regardless of Light/Dark mode (matching macOS Quick Look)
    [LMRawColor(0x0d1016) setFill];
    NSRectFill(bounds);

    if (player->hasError) {
        NSRect card = NSMakeRect(MAX(28, (w - 360) * 0.5), MAX(28, (h - 150) * 0.5),
                                 MIN(360, w - 56), 150);
        [[NSColor colorWithCalibratedRed:0.12 green:0.14 blue:0.18 alpha:0.95] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:card xRadius:12 yRadius:12] fill];
        [[NSColor colorWithCalibratedWhite:1.0 alpha:0.12] setStroke];
        [[NSBezierPath bezierPathWithRoundedRect:card xRadius:12 yRadius:12] stroke];
        if (node) nodeIcon(node, NSMidX(card) - 22, NSMinY(card) + 20, 44);
        NSDictionary *tAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(13, YES), NSFontAttributeName, [NSColor whiteColor], NSForegroundColorAttributeName, nil];
        NSDictionary *mAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(11.5, NO), NSFontAttributeName, [NSColor colorWithCalibratedWhite:0.78 alpha:1.0], NSForegroundColorAttributeName, nil];
        NSString *hdr = @"Unable to play video";
        NSSize hs = [hdr sizeWithAttributes:tAttrs];
        [hdr drawAtPoint:NSMakePoint(NSMidX(card) - hs.width * 0.5, NSMinY(card) + 76) withAttributes:tAttrs];
        NSString *msg = player->errorMessage ?: @"Missing codec or unsupported format.";
        [msg drawInRect:NSMakeRect(NSMinX(card) + 18, NSMinY(card) + 98, NSWidth(card) - 36, 40) withAttributes:mAttrs];
        return;
    }

    if (player->currentFrame) {
        NSSize fsz = [player->currentFrame size];
        if (fsz.width > 0 && fsz.height > 0) {
            CGFloat scale = MIN(w / fsz.width, h / fsz.height);
            CGFloat dw = fsz.width * scale;
            CGFloat dh = fsz.height * scale;
            NSRect dest = NSMakeRect((w - dw) * 0.5, (h - dh) * 0.5, dw, dh);
            // Draw NSBitmapImageRep directly to avoid per-frame offscreen SHM image caches.
            [NSGraphicsContext saveGraphicsState];
            NSAffineTransform *xf = [NSAffineTransform transform];
            [xf translateXBy:NSMinX(dest) yBy:NSMaxY(dest)];
            [xf scaleXBy:1.0 yBy:-1.0];
            [xf concat];
            [player->currentFrame drawInRect:NSMakeRect(0, 0, dw, dh)];
            [NSGraphicsContext restoreGraphicsState];
        }
    } else {
        // Brief loading/preroll state before first frame arrives
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(12, NO), NSFontAttributeName,
            [NSColor colorWithCalibratedWhite:0.72 alpha:1.0], NSForegroundColorAttributeName, nil];
        NSString *loading = @"Loading video…";
        NSSize ls = [loading sizeWithAttributes:attrs];
        [loading drawAtPoint:NSMakePoint((w - ls.width) * 0.5, (h - ls.height) * 0.5) withAttributes:attrs];
    }

    // Center translucent Play overlay when paused (macOS Quick Look convention)
    if (!player->playing && !draggingScrub && player->currentFrame) {
        NSRect badge = NSMakeRect((w - 58) * 0.5, (h - 58) * 0.5 - 12, 58, 58);
        [[NSColor colorWithCalibratedRed:0.08 green:0.10 blue:0.14 alpha:0.72] setFill];
        [[NSBezierPath bezierPathWithOvalInRect:badge] fill];
        [[NSColor colorWithCalibratedWhite:1.0 alpha:0.24] setStroke];
        [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(badge, 0.5, 0.5)] stroke];
        drawPlayGlyph(NSInsetRect(badge, 4, 4), [NSColor whiteColor]);
    }

    // Floating macOS-style dark glass transport HUD
    if (hudVisible) {
        CGFloat pillW = MIN(w - 32, 468);
        if (pillW < 240) pillW = MAX(180, w - 16);
        NSRect pill = NSMakeRect((w - pillW) * 0.5, h - 44 - 16, pillW, 44);
        [self drawTransportBarInRect:pill darkGlass:YES];
    }
}

- (void)drawAudioInBounds:(NSRect)bounds
{
    CGFloat w = NSWidth(bounds), h = NSHeight(bounds);
    LMFill(bounds, 0xf5f8fc, 0);

    CGFloat marginX = MAX(20, (w - 460) * 0.5);
    CGFloat cardW = w - marginX * 2;
    CGFloat cardH = MIN(h - 32, 268);
    CGFloat cardY = MAX(16, (h - cardH) * 0.5);
    NSRect card = NSMakeRect(marginX, cardY, cardW, cardH);

    LMFill(card, 0xffffff, 12);
    [[LMColor(Border) colorWithAlphaComponent:1.0] setStroke];
    [[NSBezierPath bezierPathWithRoundedRect:card xRadius:12 yRadius:12] stroke];

    CGFloat barH = 56;
    CGFloat upperH = NSHeight(card) - barH;
    CGFloat artSize = MIN(124, upperH - 36);
    if (artSize < 76) artSize = 76;
    NSRect artRect = NSMakeRect(NSMinX(card) + 22, NSMinY(card) + (upperH - artSize) * 0.5, artSize, artSize);

    // Artwork platter (embedded album art or stylized macOS-like audio cover tile)
    if (player->coverArt) {
        LMFill(NSInsetRect(artRect, -1, -1), Border, 11);
        [NSGraphicsContext saveGraphicsState];
        [[NSBezierPath bezierPathWithRoundedRect:artRect xRadius:10 yRadius:10] addClip];
        [player->coverArt drawInRect:artRect fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1.0 respectFlipped:YES hints:nil];
        [NSGraphicsContext restoreGraphicsState];
    } else {
        LMFill(artRect, 0xe4f5f4, 10);
        // Subtle concentric acoustic rings
        CGFloat cx = NSMidX(artRect), cy = NSMidY(artRect);
        CGFloat pulse = player->playing ? (1.0 + player->levelRms * 0.10) : 1.0;
        [[LMColor(0x167c78) colorWithAlphaComponent:0.14] setStroke];
        NSBezierPath *r1 = [NSBezierPath bezierPathWithOvalInRect:
            NSMakeRect(cx - artSize * 0.34 * pulse, cy - artSize * 0.34 * pulse,
                       artSize * 0.68 * pulse, artSize * 0.68 * pulse)];
        [r1 setLineWidth:1.5];
        [r1 stroke];
        NSBezierPath *r2 = [NSBezierPath bezierPathWithOvalInRect:
            NSMakeRect(cx - artSize * 0.22, cy - artSize * 0.22, artSize * 0.44, artSize * 0.44)];
        [r2 setLineWidth:1.2];
        [r2 stroke];
        if (node) {
            CGFloat iconSz = artSize * 0.48;
            nodeIcon(node, cx - iconSz * 0.5, cy - iconSz * 0.5, iconSz);
        }
    }

    // Track metadata column
    CGFloat tx = NSMaxX(artRect) + 20;
    CGFloat tw = MAX(80, NSMaxX(card) - tx - 20);
    CGFloat ty = NSMinY(artRect) + 4;

    NSString *title = [player->tagTitle length]
        ? player->tagTitle
        : [[node name] stringByDeletingPathExtension];
    LMLabel(title, tx, ty, tw, 16, YES, Ink);

    NSString *subtitle = nil;
    if ([player->tagArtist length] && [player->tagAlbum length]) {
        subtitle = [NSString stringWithFormat:@"%@  —  %@", player->tagArtist, player->tagAlbum];
    } else if ([player->tagArtist length]) {
        subtitle = player->tagArtist;
    } else if ([player->tagAlbum length]) {
        subtitle = player->tagAlbum;
    } else {
        subtitle = kind(node);
    }
    LMLabel(subtitle, tx, ty + 24, tw, 12.5, NO, Muted);

    // Format / error detail line
    if (player->hasError) {
        LMLabel(player->errorMessage ?: @"Unable to play audio", tx, ty + 46, tw, 11.5, NO, 0xc63a5c);
    } else {
        NSMutableArray *details = [NSMutableArray array];
        if ([player->audioCodec length]) [details addObject:player->audioCodec];
        else [details addObject:kind(node)];
        if (player->audioBitrate >= 1000) {
            [details addObject:[NSString stringWithFormat:@"%u kbps", player->audioBitrate / 1000]];
        }
        LMLabel([details componentsJoinedByString:@"  ·  "], tx, ty + 46, tw, 11, NO, Muted);
    }

    // Live 16-bar equalizer visualizer
    CGFloat vizTop = ty + 72;
    CGFloat vizMaxH = MAX(22, NSMaxY(artRect) - vizTop - 2);
    CGFloat barW = 5.0, barGap = 4.0;
    int bars = LUMEN_VIZ_BARS;
    while (bars > 6 && (bars * barW + (bars - 1) * barGap) > tw) bars--;
    NSColor *barColor = [LMColor(0x167c78) colorWithAlphaComponent:(player->playing ? 0.85 : 0.30)];
    [barColor setFill];
    for (int i = 0; i < bars; i++) {
        float lv = player->vizBars[i];
        CGFloat bh = MAX(3.5, vizMaxH * lv);
        CGFloat bx = tx + i * (barW + barGap);
        CGFloat by = vizTop + (vizMaxH - bh);
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(bx, by, barW, bh) xRadius:2.2 yRadius:2.2] fill];
    }

    // Divider & integrated transport bar
    CGFloat barY = NSMaxY(card) - barH;
    LMLine(NSMinX(card) + 14, barY, NSMaxX(card) - 14, barY, Border, 1);
    NSRect pill = NSMakeRect(NSMinX(card) + 6, barY + 6, NSWidth(card) - 12, barH - 12);
    [self drawTransportBarInRect:pill darkGlass:NO];
}

- (void)drawRect:(NSRect)dirty
{
    (void)dirty;
    NSRect bounds = [self bounds];
    if (!node || !player) {
        LMFill(bounds, 0xf5f8fc, 0);
        return;
    }
    if (player->isVideo) [self drawVideoInBounds:bounds];
    else [self drawAudioInBounds:bounds];
}

// --- Pointer interaction for Play/Pause, Scrubbing, Mute & Volume ---

- (void)applyScrubAtX:(CGFloat)x finalSeek:(BOOL)finalSeek
{
    if (NSWidth(scrubTrackRect) <= 1.0 || player->duration <= 0.0) return;
    double frac = (x - NSMinX(scrubTrackRect)) / NSWidth(scrubTrackRect);
    if (frac < 0.0) frac = 0.0;
    if (frac > 1.0) frac = 1.0;
    scrubPreviewTime = frac * player->duration;

    double now = lumenMonotonicSeconds();
    if (finalSeek || (now - lastScrubSeekTs) >= 0.065) {
        lastScrubSeekTs = now;
        [player seekToSeconds:scrubPreviewTime accurate:finalSeek];
    }
    [self setNeedsDisplay:YES];
}

- (void)applyVolumeAtX:(CGFloat)x
{
    if (NSWidth(volumeTrackRect) <= 1.0) return;
    double frac = (x - NSMinX(volumeTrackRect)) / NSWidth(volumeTrackRect);
    if (frac < 0.0) frac = 0.0;
    if (frac > 1.0) frac = 1.0;
    if (frac > 0.01 && player->muted) [player setMuted:NO];
    [player setVolume:frac];
    [self setNeedsDisplay:YES];
}

- (void)mouseMoved:(NSEvent *)event
{
    (void)event;
    if (player->isVideo) [self noteInteraction];
}

- (void)mouseDown:(NSEvent *)event
{
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    [self noteInteraction];

    if (hudVisible && NSPointInRect(pt, playBtnRect)) {
        [self togglePlayPause];
        return;
    }
    if (hudVisible && NSPointInRect(pt, scrubHitRect)) {
        draggingScrub = YES;
        [self applyScrubAtX:pt.x finalSeek:NO];
        return;
    }
    if (hudVisible && NSPointInRect(pt, muteBtnRect)) {
        [self toggleMute];
        return;
    }
    if (hudVisible && !NSIsEmptyRect(volumeHitRect) && NSPointInRect(pt, volumeHitRect)) {
        draggingVolume = YES;
        [self applyVolumeAtX:pt.x];
        return;
    }
    // Clicking the video surface outside the HUD toggles play/pause (like macOS Quick Look)
    if (player->isVideo && !NSPointInRect(pt, hudRect)) {
        [self togglePlayPause];
    }
}

- (void)mouseDragged:(NSEvent *)event
{
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    [self noteInteraction];
    if (draggingScrub) {
        [self applyScrubAtX:pt.x finalSeek:NO];
    } else if (draggingVolume) {
        [self applyVolumeAtX:pt.x];
    }
}

- (void)mouseUp:(NSEvent *)event
{
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    if (draggingScrub) {
        draggingScrub = NO;
        [self applyScrubAtX:pt.x finalSeek:YES];
    }
    draggingVolume = NO;
}

@end

// --- Quick Look Window Chrome (Header, Footer, Static Previews) ---

@interface LumenQuickLookChrome : NSView
{
    FSNode *node;
    NSArray *folderChildren;
    NSString *metaSummary;
    NSString *archiveDetail;
    NSString *archiveError;
    BOOL isTextMode;
    BOOL isMediaMode;
    BOOL isPictureMode;
    LMBarButton *zoomButton;
}
- (void)configureWithNode:(FSNode *)aNode picture:(BOOL)picture
           folderChildren:(NSArray *)children metaSummary:(NSString *)summary
            archiveDetail:(NSString *)arcDetail archiveError:(NSString *)arcErr
               isTextMode:(BOOL)textMode isMediaMode:(BOOL)mediaMode;
- (void)setMetaSummary:(NSString *)summary;
- (void)setZoomScale:(CGFloat)scale fitted:(BOOL)fitted;
@end

@implementation LumenQuickLookChrome

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }

- (void)dealloc
{
    [node release];
    [zoomButton release];
    [folderChildren release];
    [metaSummary release];
    [archiveDetail release];
    [archiveError release];
    [super dealloc];
}

- (void)configureWithNode:(FSNode *)aNode picture:(BOOL)picture
           folderChildren:(NSArray *)children metaSummary:(NSString *)summary
            archiveDetail:(NSString *)arcDetail archiveError:(NSString *)arcErr
               isTextMode:(BOOL)textMode isMediaMode:(BOOL)mediaMode
{
    [aNode retain]; [node release]; node = aNode;
    [children retain]; [folderChildren release]; folderChildren = children;
    [summary retain]; [metaSummary release]; metaSummary = summary;
    [arcDetail retain]; [archiveDetail release]; archiveDetail = arcDetail;
    [arcErr retain]; [archiveError release]; archiveError = arcErr;
    isTextMode = textMode;
    isMediaMode = mediaMode;
    isPictureMode = picture;
    [self setNeedsDisplay:YES];
}

- (void)setZoomScale:(CGFloat)scale fitted:(BOOL)fitted
{
    BOOL visible = scale > 0 && (scale != 1 || fitted);
    if (!zoomButton && visible) {
        zoomButton = [[LMBarButton alloc] initWithFrame:NSMakeRect(NSWidth([self bounds]) - 114, 5, 100, LMSizeControl)];
        [zoomButton setAutoresizingMask:NSViewMinXMargin | NSViewMaxYMargin];
        [zoomButton setTarget:[self window]];
        [zoomButton setAction:@selector(resetZoom:)];
        [zoomButton setOutlined:YES];
        [zoomButton setFont:LMFont(LMTypeCaptionSize, YES)];
        [self addSubview:zoomButton];
    }
    if (zoomButton && !visible && [[self window] firstResponder] == zoomButton)
        [[self window] makeFirstResponder:nil];
    [zoomButton setHidden:!visible];
    if (visible) {
        NSString *label = fitted ? [NSString stringWithFormat:@"Fit %@", LMZoomLabel(scale)] : LMZoomLabel(scale);
        [zoomButton configure:[NSString stringWithFormat:@"%@ zoom. Reset Zoom (Ctrl+0)", label]
                        label:label selected:NO palette:LMPaletteCurrent()];
    }
    [self setNeedsDisplay:YES];
}

- (void)setMetaSummary:(NSString *)summary
{
    if ([summary isEqual:metaSummary]) return;
    [summary retain]; [metaSummary release]; metaSummary = summary;
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty
{
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    NSRect bounds = [self bounds];
    CGFloat w = NSWidth(bounds), h = NSHeight(bounds);
    const CGFloat headerH = 42, footerH = 30;
    LMFill(bounds, p.canvas, 0);

    // Header strip
    LMFill(NSMakeRect(0, 0, w, headerH), p.windowBg, 0);
    LMLine(0, headerH - 0.5, w, headerH - 0.5, p.border, 1);
    if (node) {
        nodeIcon(node, 14, 9, 24);
        CGFloat right = zoomButton && ![zoomButton isHidden] ? NSMinX([zoomButton frame]) - 12 : w - 14;
        CGFloat metaW = MIN(MAX(0, right - 186),
            [metaSummary sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(11, NO) forKey:NSFontAttributeName]].width + 8);
        LMLabel([node name], 46, 12, MAX(0, right - 54 - metaW), 14, YES, p.ink);
        if (metaW > 0) {
            LMLabel(metaSummary, right - metaW, 14, metaW, 11, NO, p.mutedStrong);
        }
    }

    // Footer hint strip
    CGFloat fy = h - footerH;
    LMFill(NSMakeRect(0, fy, w, footerH), p.windowBg, 0);
    LMLine(0, fy + 0.5, w, fy + 0.5, p.border, 1);
    LMLabel(@"Space or Esc to close", 16, fy + 8, 180, 11, NO, p.mutedStrong);
    NSString *navHint = isMediaMode
        ? @"P to play or pause  ·  M to mute  ·  Arrow keys to browse"
        : ((node && [node isArchive])
            ? @"Return to look inside  ·  Arrow keys to browse"
            : ((node && [node isDirectory]) ? @"Return to open  ·  Arrow keys to browse" : @"Arrow keys to browse"));
    CGFloat navW = [navHint sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(11, NO) forKey:NSFontAttributeName]].width + 6;
    LMLabel(navHint, w - 14 - navW, fy + 8, navW, 11, NO, p.mutedStrong);

    if (isTextMode || isMediaMode || isPictureMode || !node) return;

    NSRect body = NSMakeRect(0, headerH, w, fy - headerH);
    if ([node isDirectory] || [node isArchive]) {
        BOOL isArc = [node isArchive];
        LMFill(body, p.surfaceAltBg, 0);
        NSRect card = NSMakeRect(20, headerH + 16, w - 40, NSHeight(body) - 32);
        LMFill(card, p.canvas, 10);
        [[LMRawColor(p.border) colorWithAlphaComponent:1] setStroke];
        [[NSBezierPath bezierPathWithRoundedRect:card xRadius:10 yRadius:10] stroke];

        nodeIcon(node, NSMinX(card) + 20, NSMinY(card) + 18, 48);
        LMLabel([node name], NSMinX(card) + 82, NSMinY(card) + 20, NSWidth(card) - 102, 16, YES, p.ink);
        NSString *sub = isArc
            ? (archiveDetail ?: [NSString stringWithFormat:@"%@  ·  %@", kind(node), [node sizeDescription]])
            : [NSString stringWithFormat:@"Folder  ·  %lu %@  ·  Modified %@",
                (unsigned long)[folderChildren count],
                [folderChildren count] == 1 ? @"item" : @"items",
                formatDate(node, YES)];
        LMLabel(sub, NSMinX(card) + 82, NSMinY(card) + 44, NSWidth(card) - 102, 12, NO, p.mutedStrong);
        LMLine(NSMinX(card) + 18, NSMinY(card) + 80, NSMaxX(card) - 18, NSMinY(card) + 80, p.border, 1);

        CGFloat y = NSMinY(card) + 92;
        if (isArc && [archiveError length]) {
            LMLabel(archiveError, NSMinX(card) + 22, y + 6, NSWidth(card) - 44, 13, NO, p.critical);
        } else if (![folderChildren count]) {
            LMLabel(isArc ? @"This archive is empty" : @"This folder is empty",
                    NSMinX(card) + 22, y + 6, NSWidth(card) - 44, 13, NO, p.mutedStrong);
        } else {
            NSUInteger shown = 0;
            unsigned stripeHex = LMMixHex(p.canvas, p.surfaceAltBg, p.dark ? 0.45 : 0.65);
            for (FSNode *child in folderChildren) {
                if (y + 30 > NSMaxY(card) - 14) break;
                if (shown % 2 == 1) {
                    LMFill(NSMakeRect(NSMinX(card) + 14, y - 3, NSWidth(card) - 28, 28), stripeHex, 5);
                }
                nodeIcon(child, NSMinX(card) + 22, y + 1, 20);
                LMLabel([child name], NSMinX(card) + 50, y + 3, NSWidth(card) - 200, 12, NO, p.ink);
                NSString *trail = [child isDirectory] ? @"Folder" : [child sizeDescription];
                LMLabel(isArc ? trail : kind(child), NSMaxX(card) - 134, y + 4, 112, 11, NO, p.mutedStrong);
                y += 30;
                shown++;
            }
            if ([folderChildren count] > shown) {
                NSString *more = [NSString stringWithFormat:@"+ %lu more items",
                    (unsigned long)([folderChildren count] - shown)];
                LMLabel(more, NSMinX(card) + 22, NSMaxY(card) - 26, NSWidth(card) - 44, 11, NO, p.mutedStrong);
            }
        }
        return;
    }

    // Package / binary / non-text file summary card
    LMFill(body, p.surfaceAltBg, 0);
    NSRect card = NSMakeRect(34, headerH + 26, w - 68, NSHeight(body) - 52);
    LMFill(card, p.canvas, 12);
    [[LMRawColor(p.border) colorWithAlphaComponent:1] setStroke];
    [[NSBezierPath bezierPathWithRoundedRect:card xRadius:12 yRadius:12] stroke];

    nodeIcon(node, NSMidX(card) - 34, NSMinY(card) + 24, 68);
    NSString *title = [node name];
    CGFloat tw = [title sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(16, YES) forKey:NSFontAttributeName]].width + 6;
    LMLabel(title, MAX(NSMinX(card) + 18, NSMidX(card) - tw / 2), NSMinY(card) + 104, NSWidth(card) - 36, 16, YES, p.ink);
    NSString *k = kind(node);
    CGFloat kw = [k sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(12, NO) forKey:NSFontAttributeName]].width + 6;
    LMLabel(k, MAX(NSMinX(card) + 18, NSMidX(card) - kw / 2), NSMinY(card) + 128, NSWidth(card) - 36, 12, NO, p.mutedStrong);
    LMLine(NSMinX(card) + 24, NSMinY(card) + 158, NSMaxX(card) - 24, NSMinY(card) + 158, p.border, 1);

    CGFloat rowY = NSMinY(card) + 174;
    NSArray *labels = [NSArray arrayWithObjects:@"Size", @"Modified", @"Location", @"Permissions", nil];
    NSString *sizeTrim = [[node sizeDescription] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] ?: @"—";
    NSArray *values = [NSArray arrayWithObjects:
        sizeTrim,
        formatDate(node, YES),
        relativeDisplayPath([[node path] stringByDeletingLastPathComponent]),
        formatPermissions(node),
        nil];
    for (NSUInteger i = 0; i < [labels count]; i++) {
        LMLabel([labels objectAtIndex:i], NSMinX(card) + 28, rowY, 96, 12, NO, p.mutedStrong);
        LMLabel([values objectAtIndex:i], NSMinX(card) + 132, rowY, NSWidth(card) - 160, 12, NO, p.ink);
        rowY += 24;
    }
}

@end

@interface NSWindow (FilesQuickLookZoom)
- (CGFloat)zoomScale;
- (void)zoomContent:(CGFloat)scale at:(NSPoint)point phase:(NSInteger)phase;
- (void)panPictureBy:(NSPoint)translation;
@end

@interface FilesLookText : LumenMarkdownTextView
@end

@implementation FilesLookText
- (CGFloat)lumenZoomScale { return [[self window] zoomScale]; }
- (void)lumenSetZoom:(CGFloat)scale at:(NSPoint)point phase:(NSInteger)phase
{
    [[self window] zoomContent:scale at:point phase:phase];
}
@end

@interface FilesLookPicture : NSView
{
    NSImage *image;
    NSRect page;
}
- (void)setImage:(NSImage *)picture;
- (NSSize)imageSize;
- (NSRect)page;
- (void)layoutAtScale:(CGFloat)scale fitted:(BOOL)fitted;
@end

@implementation FilesLookPicture
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (void)dealloc { [image release]; [super dealloc]; }
- (NSSize)imageSize { return image ? [image size] : NSZeroSize; }
- (NSRect)page { return page; }
- (CGFloat)lumenZoomScale { return [[self window] zoomScale]; }
- (void)lumenSetZoom:(CGFloat)scale at:(NSPoint)point phase:(NSInteger)phase
{
    [[self window] zoomContent:scale at:point phase:phase];
}
- (void)lumenPanZoomBy:(NSPoint)translation { [[self window] panPictureBy:translation]; }
- (void)setImage:(NSImage *)picture
{
    [picture retain];
    [image release];
    image = picture;
}
- (void)layoutAtScale:(CGFloat)scale fitted:(BOOL)fitted
{
    NSScrollView *scroll = [self enclosingScrollView];
    NSSize frame = [scroll frame].size, size = [self imageSize];
    size = NSMakeSize(size.width * scale, size.height * scale);
    NSSize padded = NSMakeSize(ceil(size.width) + 44, ceil(size.height) + 44);
    CGFloat bar = [NSScroller scrollerWidth];
    BOOL horizontal = !fitted && padded.width > frame.width;
    BOOL vertical = !fitted && padded.height > frame.height - (horizontal ? bar : 0);
    horizontal = horizontal || (!fitted && vertical && padded.width > frame.width - bar);
    if (horizontal != [scroll hasHorizontalScroller]) [scroll setHasHorizontalScroller:horizontal];
    if (vertical != [scroll hasVerticalScroller]) [scroll setHasVerticalScroller:vertical];
    NSSize view = [scroll contentSize];
    [self setFrameSize:NSMakeSize(fitted ? view.width : MAX(view.width, padded.width),
                                  fitted ? view.height : MAX(view.height, padded.height))];
    page = NSMakeRect(NSMidX([self bounds]) - size.width / 2, NSMidY([self bounds]) - size.height / 2,
                      size.width, size.height);
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty
{
    LMPalette palette = LMPaletteCurrent();
    LMFill(dirty, palette.surfaceAltBg, 0);
    if (!image || !NSIntersectsRect(dirty, NSInsetRect(page, -4, -4))) return;
    LMFill(NSInsetRect(page, -4, -4), palette.controlBg, 6);
    NSSize size = [image size];
    [NSGraphicsContext saveGraphicsState];
    if (size.width <= 320 && size.height <= 320)
        [[NSGraphicsContext currentContext] setImageInterpolation:NSImageInterpolationNone];
    [image drawInRect:page fromRect:NSZeroRect operation:NSCompositeSourceOver
             fraction:1 respectFlipped:YES hints:nil];
    [NSGraphicsContext restoreGraphicsState];
}
@end

@interface LumenQuickLookWindow : NSWindow
{
@public
    id filesOwner;
    LumenQuickLookChrome *chrome;
    NSScrollView *textScroll;
    NSTextView *textView;
    NSScrollView *pictureScroll;
    FilesLookPicture *pictureView;
    NSAttributedString *unscaledText;
    NSString *previewPath;
    NSMutableDictionary *previewZooms;
    NSString *markdownSource;
    LumenQuickLookMediaView *mediaView;
    BOOL textMode;
    BOOL rtfMode;
    BOOL mediaMode;
    BOOL pictureMode, pictureFit, gestureFit, zoomGesture;
    NSInteger pdfPageCount;
    CGFloat contentZoom, pictureFloor, gestureScale;
    NSPoint gestureOrigin, gesturePointer, gesturePage;
    LMTextAnchor gestureText;
}
- (id)initWithOwner:(id)owner;
- (void)displayNode:(FSNode *)node image:(NSImage *)image folderChildren:(NSArray *)children;
- (void)stopMedia;
- (CGFloat)zoomScale;
- (BOOL)canZoomTo:(CGFloat)scale;
- (void)zoomBy:(NSInteger)steps;
- (BOOL)canFitPicture;
- (void)fitPicture:(id)sender;
- (void)resetZoom:(id)sender;
@end

@implementation LumenQuickLookWindow

- (CGFloat)zoomScale { return textMode || pictureMode ? contentZoom : 0; }

- (CGFloat)fitScale
{
    NSSize frame = [pictureScroll frame].size;
    return LMCanvasFit(NSMakeSize(frame.width - 44, frame.height - 44), [pictureView imageSize], NO);
}

- (BOOL)canFitPicture { return pictureMode && [self fitScale] > 0; }

- (CGFloat)boundedZoom:(CGFloat)scale
{
    return pictureMode ? MAX(pictureFloor, MIN(LMZoomMax, scale)) : LMZoomTextScale(scale);
}

- (BOOL)canZoomTo:(CGFloat)scale
{
    return [self zoomScale] && [self boundedZoom:scale] != contentZoom;
}

- (void)zoomFeedback
{
    [chrome setZoomScale:[self zoomScale] fitted:pictureMode && pictureFit];
}

- (void)rememberZoom
{
    if (!previewPath || ![self zoomScale]) return;
    if ((pictureMode && pictureFit) || (textMode && contentZoom == 1))
        [previewZooms removeObjectForKey:previewPath];
    else
        [previewZooms setObject:[NSNumber numberWithDouble:contentZoom] forKey:previewPath];
}

- (void)resizePicture:(NSNotification *)note
{
    if (!pictureMode) return;
    if (pictureFit) {
        contentZoom = [self fitScale];
        pictureFloor = MIN(contentZoom, LMZoomMin);
    }
    [pictureView layoutAtScale:contentZoom fitted:pictureFit];
    if (pictureFit) [pictureView scrollPoint:NSZeroPoint];
    [self zoomFeedback];
}

- (void)fitPicture:(id)sender
{
    if (![self canFitPicture]) return;
    pictureFit = YES;
    [self resizePicture:nil];
    [self rememberZoom];
}

- (NSPoint)pictureGestureOrigin
{
    return LMZoomOrigin(gestureOrigin, gesturePointer, gesturePage,
                        [pictureView page].origin, contentZoom / gestureScale);
}

- (void)panPictureBy:(NSPoint)translation
{
    if (!pictureMode || !zoomGesture || pictureFit) return;
    NSPoint target = [self pictureGestureOrigin];
    [pictureView scrollPoint:NSMakePoint(target.x - translation.x, target.y - translation.y)];
}

- (void)applyTextZoom
{
    NSRange selection = [textView selectedRange];
    NSAttributedString *source = markdownSource ? renderMarkdownAs(markdownSource, contentZoom, nil) : nil;
    if (!source) {
        NSMutableAttributedString *scaled = [[unscaledText mutableCopy] autorelease];
        if (contentZoom != 1) {
            NSFontManager *manager = [NSFontManager sharedFontManager];
            NSUInteger i = 0;
            while (i < [unscaledText length]) {
                NSRange run;
                NSFont *font = [unscaledText attribute:NSFontAttributeName atIndex:i effectiveRange:&run];
                if (!font) font = LMFont(14, NO);
                NSFont *bigger = [manager convertFont:font toSize:[font pointSize] * contentZoom];
                if (bigger) [scaled addAttribute:NSFontAttributeName value:bigger range:run];
                i = NSMaxRange(run);
            }
        }
        source = scaled;
    }
    if (!source) return;
    [[textView textStorage] setAttributedString:source];
    selection.location = MIN(selection.location, [source length]);
    selection.length = MIN(selection.length, [source length] - selection.location);
    [textView setSelectedRange:selection];
}

- (void)zoomContent:(CGFloat)scale at:(NSPoint)point phase:(NSInteger)phase
{
    if (phase == LMZoomEnd) {
        if (zoomGesture && pictureMode && contentZoom >= LMZoomMin) pictureFloor = LMZoomMin;
        if (zoomGesture) [self rememberZoom];
        zoomGesture = NO;
        return;
    }
    if (![self zoomScale] || !isfinite(scale)) return;
    if ((phase == LMZoomChange || phase == LMZoomCancel) && !zoomGesture) return;
    if (phase == LMZoomCancel && pictureMode && gestureFit) {
        zoomGesture = NO;
        [self fitPicture:self];
        return;
    }
    CGFloat next = [self boundedZoom:scale];
    if (phase == LMZoomStep && next == contentZoom) return;
    if (pictureMode) {
        NSPoint origin = [[pictureScroll contentView] bounds].origin;
        NSPoint pointer = NSMakePoint(point.x - origin.x, point.y - origin.y);
        NSPoint page = [pictureView page].origin;
        if (phase == LMZoomBegin) {
            zoomGesture = YES;
            gestureFit = pictureFit;
            gestureOrigin = origin;
            gesturePointer = pointer;
            gesturePage = page;
            gestureScale = contentZoom;
            return;
        }
        if (phase == LMZoomChange && pictureFit && next == contentZoom) return;
        pictureFit = NO;
        CGFloat old = contentZoom;
        contentZoom = next;
        if (old != next || phase == LMZoomStep) [pictureView layoutAtScale:contentZoom fitted:NO];
        NSPoint target = LMZoomOrigin(origin, pointer, page, [pictureView page].origin, contentZoom / old);
        if (phase == LMZoomChange || phase == LMZoomCancel) target = [self pictureGestureOrigin];
        [pictureView scrollPoint:target];
        if (phase == LMZoomStep && contentZoom >= LMZoomMin) pictureFloor = LMZoomMin;
    } else {
        LMTextAnchor anchor = (phase == LMZoomChange || phase == LMZoomCancel)
            ? gestureText : LMTextAnchorAtPoint(textView, point);
        if (phase == LMZoomBegin) {
            zoomGesture = YES;
            gestureText = anchor;
            return;
        }
        if (contentZoom != next) {
            contentZoom = next;
            [self applyTextZoom];
            LMTextRestore(textView, &anchor);
        }
    }
    if (phase == LMZoomCancel) zoomGesture = NO;
    if (phase == LMZoomStep) [self rememberZoom];
    [self zoomFeedback];
    if (getenv("LUMEN_FILES_TEST"))
        NSLog(@"FilesZoom: %@ %@", pictureMode ? @"picture" : @"text", LMZoomLabel(contentZoom));
}

- (void)zoomBy:(NSInteger)steps
{
    if (![self zoomScale]) return;
    if (!steps && pictureMode && pictureFit && contentZoom == 1) {
        pictureFit = NO;
        [self rememberZoom];
        [self zoomFeedback];
        return;
    }
    NSView *view = pictureMode ? (NSView *)pictureView : (NSView *)textView;
    NSRect visible = [[[view enclosingScrollView] contentView] bounds];
    [self zoomContent:steps ? LMZoomBySteps(contentZoom, steps) : 1
                   at:NSMakePoint(NSMidX(visible), NSMidY(visible)) phase:LMZoomStep];
}

- (void)resetZoom:(id)sender { [self zoomBy:0]; }

- (void)applyTextAppearance
{
    NSColor *bg = rtfMode ? LMRawColor(0xffffff) : LMColorSurfaceBg();
    [textScroll setDrawsBackground:YES];
    [textScroll setBackgroundColor:bg];
    NSClipView *clip = [textScroll contentView];
    if ([clip isKindOfClass:[NSClipView class]]) {
        [clip setDrawsBackground:YES];
        [clip setBackgroundColor:bg];
    }
    [textView setDrawsBackground:YES];
    [textView setBackgroundColor:bg];
    if (markdownSource) {
        // Fonts and colors are baked into the rendered text.
        LMTextAnchor anchor = {0};
        LMTextCapture(textView, &anchor);
        [self applyTextZoom];
        LMTextRestore(textView, &anchor);
    } else if (!rtfMode) {
        NSColor *ink = LMColorInk();
        [textView setTextColor:ink];
        [textView setInsertionPointColor:ink];
        NSTextStorage *storage = [textView textStorage];
        if (storage && [storage length] > 0) {
            [storage addAttribute:NSForegroundColorAttributeName
                            value:ink
                            range:NSMakeRange(0, [storage length])];
        }
    }
    [textView setNeedsDisplay:YES];
    [textScroll setNeedsDisplay:YES];
}

- (void)appearanceChanged:(NSNotification *)note
{
    (void)note;
    LMAppearanceRefresh();
    if (textMode) [self applyTextAppearance];
    [mediaView setNeedsDisplay:YES];
    [pictureView setNeedsDisplay:YES];
    [self zoomFeedback];
    [chrome setNeedsDisplay:YES];
}

- (id)initWithOwner:(id)owner
{
    NSRect r = NSMakeRect(0, 0, 560, 440);
    self = [super initWithContentRect:r
                            styleMask:NSTitledWindowMask | NSClosableWindowMask | NSResizableWindowMask
                              backing:NSBackingStoreBuffered
                                defer:NO];
    if (!self) return nil;
    filesOwner = owner;
    previewZooms = [NSMutableDictionary new];
    [self setReleasedWhenClosed:NO];
    [self setMinSize:NSMakeSize(380, 300)];
    [self setAcceptsMouseMovedEvents:YES];

    NSView *content = [self contentView];
    chrome = [[LumenQuickLookChrome alloc] initWithFrame:[content bounds]];
    [chrome setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [content addSubview:chrome];

    NSRect bodyRect = NSMakeRect(0, 42, NSWidth(r), NSHeight(r) - 72);
    textScroll = [[NSScrollView alloc] initWithFrame:bodyRect];
    [textScroll setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [textScroll setHasVerticalScroller:YES];
    [textScroll setBorderType:NSNoBorder];
    textView = [[FilesLookText alloc] initWithFrame:[[textScroll contentView] bounds]];
    [textView setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [textView setEditable:NO];
    [textView setSelectable:YES];
    // Keep padding out of the container. GNUstep measures indents from its edge.
    [[textView textContainer] setLineFragmentPadding:0];
    [textView setTextContainerInset:NSMakeSize(25, 16)];
    [textScroll setDocumentView:textView];
    [textScroll setHidden:YES];
    [chrome addSubview:textScroll];

    pictureScroll = [[NSScrollView alloc] initWithFrame:bodyRect];
    [pictureScroll setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [pictureScroll setBorderType:NSNoBorder];
    [pictureScroll setAutohidesScrollers:NO];
    pictureView = [[FilesLookPicture alloc] initWithFrame:[[pictureScroll contentView] bounds]];
    [pictureScroll setDocumentView:pictureView];
    [pictureScroll setHidden:YES];
    [chrome addSubview:pictureScroll];

    mediaView = [[LumenQuickLookMediaView alloc] initWithFrame:bodyRect delegate:self];
    [mediaView setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [mediaView setHidden:YES];
    [chrome addSubview:mediaView];

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:LMAppearanceDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:@"GSThemeDidActivateNotification" object:nil];
    [nc addObserver:self selector:@selector(appearanceChanged:) name:NSSystemColorsDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(resizePicture:) name:NSWindowDidResizeNotification object:self];

    return self;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [mediaView stopPlayback];
    [mediaView release];
    [chrome release];
    [textScroll release];
    [textView release];
    [pictureScroll release];
    [pictureView release];
    [previewPath release];
    [previewZooms release];
    [unscaledText release];
    [markdownSource release];
    [super dealloc];
}

- (void)stopMedia
{
    [mediaView stopPlayback];
}

- (void)close
{
    [self stopMedia];
    lumenCleanupQuickLookTempDir();
    [super close];
}

- (void)quickLookMediaMetadataDidChange
{
    if (mediaMode && mediaView) {
        [chrome setMetaSummary:[mediaView formattedHeaderMeta]];
    }
}

- (void)displayNode:(FSNode *)node image:(NSImage *)image folderChildren:(NSArray *)children
{
    if (!node) return;
    [self setTitle:[node name]];

    BOOL sameItem = [previewPath isEqual:[node path]];
    BOOL hadPicture = pictureMode;
    BOOL hadText = textMode;
    NSPoint priorPicturePoint = [[pictureScroll contentView] bounds].origin;
    LMTextAnchor priorText = {0};
    NSRange priorSelection = [textView selectedRange];
    if (sameItem && hadText) LMTextCapture(textView, &priorText);
    [previewPath release]; previewPath = [[node path] copy];
    [unscaledText release]; unscaledText = nil;
    zoomGesture = NO;
    NSString *ext = extension(node);
    NSString *sizeDesc = [[node sizeDescription] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] ?: @"";
    NSString *meta = @"";
    NSString *arcDetail = nil;
    NSString *arcErr = nil;
    textMode = NO;
    rtfMode = NO;
    mediaMode = NO;
    pictureMode = NO;
    [markdownSource release];
    markdownSource = nil;

    [mediaView stopPlayback];
    [mediaView setHidden:YES];

    if ([node isArchive]) {
        LMArchiveIndex *idx = LMFSArchive([node path], &arcErr, NULL);
        if (idx) {
            NSString *counts = ([idx folderCount] > 0)
                ? [NSString stringWithFormat:@"%lu %@, %lu %@",
                    (unsigned long)[idx fileCount], [idx fileCount] == 1 ? @"file" : @"files",
                    (unsigned long)[idx folderCount], [idx folderCount] == 1 ? @"folder" : @"folders"]
                : [NSString stringWithFormat:@"%lu %@",
                    (unsigned long)[idx fileCount], [idx fileCount] == 1 ? @"file" : @"files"];
            meta = [NSString stringWithFormat:@"%@  ·  %@  ·  %@", [idx formatLabel], counts, sizeDesc];
            arcDetail = [NSString stringWithFormat:@"%@  ·  %@  ·  %@ (%@ unpacked)",
                [idx formatLabel], counts, sizeDesc, formatByteSize([idx totalUncompressedBytes])];
        } else {
            meta = [NSString stringWithFormat:@"%@  ·  %@", kind(node), sizeDesc];
            arcDetail = [NSString stringWithFormat:@"%@  ·  %@", kind(node), sizeDesc];
        }
        [textScroll setHidden:YES];
    } else if ([node isDirectory]) {
        meta = [NSString stringWithFormat:@"%lu %@", (unsigned long)[children count],
            [children count] == 1 ? @"item" : @"items"];
        [textScroll setHidden:YES];
    } else if (isVideoExtension(ext) || isAudioExtension(ext)) {
        mediaMode = YES;
        [textScroll setHidden:YES];
        [mediaView setHidden:NO];
        [mediaView loadNode:node isVideo:isVideoExtension(ext)];
        meta = [mediaView formattedHeaderMeta];
    } else if (image && [image size].width > 0 && [image size].height > 0) {
        NSSize sz = [image size];
        pictureMode = YES;
        if (isPDFExtension(ext) && pdfPageCount > 0) {
            meta = [NSString stringWithFormat:@"%@  ·  %ld %@  ·  %@",
                kind(node), (long)pdfPageCount, pdfPageCount == 1 ? @"page" : @"pages", sizeDesc];
        } else {
            meta = [NSString stringWithFormat:@"%@  ·  %.0f × %.0f  ·  %@",
                kind(node), sz.width, sz.height, sizeDesc];
        }
        [textScroll setHidden:YES];
    } else {
        NSData *data = readBoundedNodeData(node, 1024 * 1024);
        if ([ext isEqual:@"rtf"] && data) {
            textMode = YES;
            rtfMode = YES;
            NSAttributedString *rich = [[[NSAttributedString alloc] initWithRTF:data documentAttributes:NULL] autorelease];
            NSUInteger end = 0, lines = filesLineCount([rich string], FilesQuickLookLines, &end);
            [textView setString:@""];
            [textView setFont:LMFont(14, NO)];
            if (rich) [[textView textStorage] setAttributedString:[rich attributedSubstringFromRange:NSMakeRange(0, end)]];
            // Pin uncolored and \cf0 (dynamic textColor) RTF runs to fixed dark ink
            // so they remain legible on white paper in Dark Mode and across live switches.
            NSTextStorage *s = [textView textStorage];
            NSUInteger i = 0, n = [s length];
            NSColor *paperInk = LMRawColor(0x1f2c42);
            NSColor *sysText = [NSColor textColor];
            while (i < n) {
                NSRange run;
                NSColor *c = [s attribute:NSForegroundColorAttributeName atIndex:i effectiveRange:&run];
                NSUInteger next = NSMaxRange(run);
                BOOL isDefault = (!c || [c isEqual:sysText] ||
                    ([[c colorSpaceName] isEqualToString:NSNamedColorSpace] &&
                     [[c colorNameComponent] isEqualToString:@"textColor"]));
                if (isDefault) {
                    [s addAttribute:NSForegroundColorAttributeName value:paperInk range:run];
                }
                i = next;
            }
            meta = lines > FilesQuickLookLines ? [NSString stringWithFormat:@"Rich text  ·  first %@ of %@ lines  ·  %@",
                LMFormatInteger(FilesQuickLookLines), LMFormatInteger(lines), sizeDesc] : [NSString stringWithFormat:@"Rich text  ·  %@", sizeDesc];
            [textScroll setHidden:NO];
        } else if (data) {
            NSString *plain = filesTextIn(data);
            NSUInteger end = 0, lines = filesLineCount(plain, FilesQuickLookLines, &end);
            if (plain) {
                plain = [plain substringToIndex:end];
                textMode = YES;
                rtfMode = NO;
                NSFont *font = isCodeExtension(ext)
                    ? LMCodeFont(12.5, NO)
                    : LMFont(14, NO);
                if (isMarkdownExtension(ext)) {
                    markdownSource = [plain copy];
                    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesQuickLook: markdown %@", [node name]);
                }
                // Replace the storage so no layout carries over from a formatted document.
                [[textView textStorage] setAttributedString:[[[NSAttributedString alloc] initWithString:plain
                    attributes:[NSDictionary dictionaryWithObject:font forKey:NSFontAttributeName]] autorelease]];
                NSString *much = lines > FilesQuickLookLines
                    ? [NSString stringWithFormat:@"first %@ of %@ lines", LMFormatInteger(FilesQuickLookLines), LMFormatInteger(lines)]
                    : [NSString stringWithFormat:@"%@ line%s", LMFormatInteger(lines), lines == 1 ? "" : "s"];
                meta = [NSString stringWithFormat:@"%@  ·  %@  ·  %@", kind(node), much, sizeDesc];
                [textScroll setHidden:NO];
            } else {
                meta = [NSString stringWithFormat:@"%@  ·  %@", kind(node), sizeDesc];
                [textScroll setHidden:YES];
            }
        } else {
            meta = [NSString stringWithFormat:@"%@  ·  %@", kind(node), sizeDesc];
            [textScroll setHidden:YES];
        }
    }

    [pictureScroll setHidden:!pictureMode];
    [pictureView setImage:pictureMode ? image : nil];
    if (pictureMode) {
        if (!sameItem || !hadPicture) {
            NSNumber *saved = [previewZooms objectForKey:previewPath];
            pictureFit = saved == nil;
            if (saved) {
                contentZoom = [saved doubleValue];
                pictureFloor = MIN(contentZoom, LMZoomMin);
            }
        }
        [self resizePicture:nil];
        if (!pictureFit)
            [pictureView scrollPoint:sameItem && hadPicture ? priorPicturePoint : NSZeroPoint];
    } else if (textMode) {
        if (!sameItem || !hadText) {
            NSNumber *saved = [previewZooms objectForKey:previewPath];
            contentZoom = saved ? LMZoomTextScale([saved doubleValue]) : 1;
        }
        unscaledText = [[NSAttributedString alloc] initWithAttributedString:[textView textStorage]];
        [self applyTextAppearance];
        if (!markdownSource && contentZoom != 1) [self applyTextZoom];
        if (sameItem && hadText) {
            NSUInteger length = [[textView string] length];
            priorSelection.location = MIN(length, priorSelection.location);
            priorSelection.length = MIN(length - priorSelection.location, priorSelection.length);
            [textView setSelectedRange:priorSelection];
            LMTextRestore(textView, &priorText);
        } else [textView scrollPoint:NSZeroPoint];
    }
    // Its disk is still handing the file over. The owner shows it again when it has.
    if (filesPreviewPending && !textMode && !mediaMode && !image && ![node isDirectory]) meta = @"Loading preview…";
    [chrome configureWithNode:node picture:pictureMode folderChildren:children metaSummary:meta
                archiveDetail:arcDetail archiveError:arcErr
                   isTextMode:textMode isMediaMode:mediaMode];
    [self zoomFeedback];
}

- (void)sendEvent:(NSEvent *)event
{
    if ([event type] == NSScrollWheel && LMRouteZoomWheel(self, event)) return;
    if ([event type] == NSKeyDown) {
        NSInteger zoomKey = LMZoomKey(event);
        if (zoomKey == 9 && [self canFitPicture]) {
            [self fitPicture:self];
            return;
        }
        if (zoomKey >= -1 && zoomKey <= 1 && [self zoomScale]) {
            [self zoomBy:zoomKey];
            return;
        }
        NSString *chars = [event charactersIgnoringModifiers];
        NSUInteger mods = [event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask | NSAlternateKeyMask);
        BOOL shift = ([event modifierFlags] & NSShiftKeyMask) != 0;
        if ([chars length] && mods == 0) {
            unichar c = [chars characterAtIndex:0];
            if (c == ' ' || c == 0x1b) {
                [filesOwner quickLookClose];
                return;
            }
            if (mediaMode && mediaView) {
                if (c == 'p' || c == 'P' || c == 'k' || c == 'K') {
                    [mediaView togglePlayPause];
                    return;
                }
                if (c == 'm' || c == 'M') {
                    [mediaView toggleMute];
                    return;
                }
                if (c == 'j' || c == 'J' || (shift && c == NSLeftArrowFunctionKey)) {
                    [mediaView seekByDelta:-5.0];
                    return;
                }
                if (c == 'l' || c == 'L' || (shift && c == NSRightArrowFunctionKey)) {
                    [mediaView seekByDelta:5.0];
                    return;
                }
            }
            if (c == NSLeftArrowFunctionKey) {
                [filesOwner moveSelectionBy:-1];
                return;
            }
            if (c == NSRightArrowFunctionKey) {
                [filesOwner moveSelectionBy:1];
                return;
            }
            if (c == NSUpArrowFunctionKey) {
                [filesOwner moveSelectionByRow:-1];
                return;
            }
            if (c == NSDownArrowFunctionKey) {
                [filesOwner moveSelectionByRow:1];
                return;
            }
            if (c == NSCarriageReturnCharacter || c == NSEnterCharacter) {
                [filesOwner quickLookActivateCurrent];
                return;
            }
        }
    }
    [super sendEvent:event];
}

@end
