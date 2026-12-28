// SPDX-License-Identifier: GPL-2.0-or-later
// Actions that belong only to one guest screen. No other screen or library
// selection participates in a clipboard review or receives its result.
- (void)clearNotice:(NSString *)message {
    if (message != noticeText) return;
    Replace(&noticeText,nil);
    [self layout];
}
- (void)notice:(NSString *)message {
    Replace(&noticeText,message);
    [self layout];
    LMAnnounce(surface,message);
    [self performSelector:@selector(clearNotice:) withObject:noticeText afterDelay:LMTimeToast/1000.0];
}
- (void)toggleSound:(id)sender {
    if (![self allows:_cmd]) return;
    soundOn = !soundOn;
    [display setSoundEnabled:soundOn];
    [self notice:soundOn ? @"Sound on" : @"Sound off"];
}
- (void)toggleResize:(id)sender {
    if (![self allows:_cmd]) return;
    resizeOn = !resizeOn;
    [display setAutomaticResize:resizeOn];
    [self notice:resizeOn ? @"The screen follows the window, if the machine can" : @"The screen keeps its size"];
}
- (void)screenshotDone:(NSString *)path {
    [captureActivity finish]; captureActivity = nil;
    if (closing) return;
    if ([path length]) [self notice:[NSString stringWithFormat:@"Saved %@ in %@",[path lastPathComponent],
        [[path stringByDeletingLastPathComponent] lastPathComponent]]];
    else [self showProblem:@"Couldn’t save the screenshot. Check your Pictures folder."];
}
- (void)writeScreenshot:(NSBitmapImageRep *)frame {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *path = nil;
    @try {
        NSData *png = [frame representationUsingType:NSPNGFileType properties:[NSDictionary dictionary]];
        if ([png length]) {
            NSTask *task = [[[NSTask alloc] init] autorelease];
            [task setLaunchPath:@"/usr/bin/python3"];
            [task setArguments:[NSArray arrayWithObjects:@"-I",
                @"/usr/lib/lumenstep/work/virtual-machines/vm_screenshot.py",nil]];
            NSPipe *data = [NSPipe pipe], *result = [NSPipe pipe];
            [task setStandardInput:data];
            [task setStandardOutput:result];
            [task launch];
            @try { [[data fileHandleForWriting] writeData:png]; }
            @finally { [[data fileHandleForWriting] closeFile]; }
            NSData *response = [[result fileHandleForReading] readDataToEndOfFile];
            // The helper names the file once it is saved.
            if ((!LMTaskEnded(task) || ![task terminationStatus]) && [response length])
                path = [[NSJSONSerialization JSONObjectWithData:response options:0 error:NULL] objectForKey:@"path"];
        }
    } @catch (NSException *error) { path = nil; }
    [self performSelectorOnMainThread:@selector(screenshotDone:) withObject:path waitUntilDone:NO];
    [pool drain];
}
- (void)saveScreenshot:(id)sender {
    if (![self allows:_cmd]) return;
    NSBitmapImageRep *frame = [display snapshot];
    if (!frame) { [self showProblem:@"Wait for the screen to appear, then try again."]; return; }
    captureActivity = [LMActivity begin:@"Saving a picture of the screen" owner:owner show:@selector(showWindow:) stop:NULL];
    [self layout];
    [captureActivity setAppIdentifier:@"org.lumenstep.virtual-machines"];
    [NSThread detachNewThreadSelector:@selector(writeScreenshot:) toTarget:self withObject:frame];
}
- (void)sharingHelp:(id)sender {
    [display releaseInput];
    [LMReview presentIn:window header:[self inset] title:@"Sharing with this machine"
        explanation:@"Shut this machine down, then open its Settings and turn on Share Text or Send Files.\n\nEach time, choose from Machine Actions which text or file to send. No folders are shared.\n\nIf nothing arrives, sign in to the machine’s desktop and try again. Some systems first need a helper program, which Linux calls “spice-vdagent”. Install it inside the machine, then restart it."
        confirm:nil target:nil action:NULL];
}
- (void)reviewTransfer:(NSString *)verb heading:(NSString *)heading details:(NSString *)message confirm:(NSString *)confirm {
    Replace(&reviewed,selected);
    Replace(&transferVerb,verb);
    LMReview *sheet = [LMReview presentIn:window header:[self inset]
        title:heading explanation:message confirm:confirm target:self action:@selector(confirmTransfer:)];
    [sheet setConstructive:YES];
}
- (void)sendFile:(id)sender {
    if (![self allows:_cmd]) return;
    [display releaseInput];
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setTitle:@"Choose a File to Send"];
    [panel setPrompt:@"Choose"];
    [panel setCanChooseDirectories:NO];
    [panel setCanChooseFiles:YES];
    [panel setAllowsMultipleSelection:NO];
    [panel setResolvesAliases:NO];
    if ([panel runModalForTypes:nil] != NSOKButton || closing || ![self allows:_cmd]) return;
    NSString *path = [panel filename];
    struct stat st;
    if (![path isAbsolutePath] || lstat([path fileSystemRepresentation],&st) || !S_ISREG(st.st_mode)
        || st.st_size < 0 || st.st_size > 512LL*1024*1024) {
        [self showProblem:@"Choose a file up to 512 MB. Links and devices can’t be sent."];
        return;
    }
    Replace(&source,path);
    Replace(&fingerprint,VMFingerprint(st));
    [self reviewTransfer:@"send-file"
        heading:[NSString stringWithFormat:@"Send a file to “%@”?",VMName([self items],selected)]
        details:[NSString stringWithFormat:@"Send a copy of “%@” (%@). Look in the machine’s Downloads folder. No other files will be shared.",
            [path lastPathComponent],VMSize([NSNumber numberWithLongLong:st.st_size])] confirm:@"Send File"];
}
- (void)sendText:(id)sender {
    if (![self allows:_cmd]) return;
    [display releaseInput];
    NSString *text = [[NSPasteboard generalPasteboard] stringForType:NSStringPboardType];
    NSData *bytes = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (![bytes length] || [bytes length] > 65536) {
        [self showProblem:@"Copy some text on this computer first. It can be up to 64 KB."];
        return;
    }
    Replace(&input,bytes);
    [self reviewTransfer:@"send-text" heading:[NSString stringWithFormat:@"Send text to “%@”?",VMName([self items],selected)]
        details:[NSString stringWithFormat:@"Share the text you just copied (%@) once. Any app in the machine could read it. Choose Send Text, then paste inside the machine within 30 seconds.",
            VMSize([NSNumber numberWithUnsignedInteger:[input length]])] confirm:@"Send Text"];
}
- (void)receiveText:(id)sender {
    if (![self allows:_cmd]) return;
    [display releaseInput];
    [self reviewTransfer:@"receive-text" heading:[NSString stringWithFormat:@"Get text from “%@”?",VMName([self items],selected)]
        details:@"Choose Continue, then copy the text inside the machine within 30 seconds. You’ll see it before it replaces what you last copied here." confirm:@"Continue"];
}
- (void)confirmTransfer:(LMReview *)sheet {
    if ([sheet confirmed]) {
        NSMutableArray *args = [NSMutableArray arrayWithObject:@"--yes"];
        if (source) [args addObjectsFromArray:[NSArray arrayWithObjects:@"--path",source,@"--if-source",fingerprint,@"--progress",nil]];
        [self run:transferVerb machine:reviewed extra:args];
    } else Replace(&transferVerb,nil);
    Replace(&input,nil); Replace(&source,nil); Replace(&fingerprint,nil); Replace(&reviewed,nil);
}
- (void)copyReceivedText:(LMReview *)sheet {
    if ([sheet confirmed] && transferText) {
        NSPasteboard *board = [NSPasteboard generalPasteboard];
        [board declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
        if ([board setString:transferText forType:NSStringPboardType]) [self notice:@"Copied to this computer"];
        else [self showProblem:@"Couldn’t copy the text. Try again."];
    }
    Replace(&transferText,nil);
}
- (void)stopTransfer:(id)sender {
    if (!job || !transferVerb || canceling) return;
    canceling = YES;
    [job requestCancellation];
    [self layout];
}
- (void)transferFinished:(NSDictionary *)result success:(BOOL)success {
    Replace(&transferVerb,nil);
    [self layout];
    // Stopping can come after the last of it went over, so look at the answer.
    if (canceling && !success) [self notice:@"Stopped. Check the machine before you try again"];
    else if (!success) {
        [display releaseInput];
        [LMReview presentIn:window header:[self inset] title:@"Couldn’t finish sharing"
            explanation:[result objectForKey:@"error"] ?: @"The machine didn’t answer. Check that it has finished starting, then try again."
            confirm:nil target:nil action:NULL];
    } else if ([result objectForKey:@"text"]) {
        [display releaseInput];
        Replace(&transferText,[result objectForKey:@"text"]);
        // Keep untrusted guest content out of the heading and action names.
        NSString *sample = transferText;
        if ([sample length] > 512) sample = [[sample substringWithRange:
            [sample rangeOfComposedCharacterSequencesForRange:NSMakeRange(0,512)]] stringByAppendingString:@"…"];
        LMReview *sheet = [LMReview presentIn:window header:[self inset] title:@"Replace this computer’s clipboard?"
            explanation:[NSString stringWithFormat:@"Text from “%@” (%@)\n\n%@",VMName([self items],selected),
                VMSize([NSNumber numberWithUnsignedInteger:[transferText lengthOfBytesUsingEncoding:NSUTF8StringEncoding]]),sample]
            confirm:@"Copy Text" target:self action:@selector(copyReceivedText:)];
        [sheet setConstructive:YES];
    } else [self notice:@"Sent to the machine"];
    canceling = NO;
}
