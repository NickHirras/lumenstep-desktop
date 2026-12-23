// SPDX-License-Identifier: GPL-2.0-or-later
// Photo text, codes and the Assistant hand-off. A child process does the
// recognition, so the window stays responsive and originals are only read.

static NSString *photoTextHelper(void) {
    const char *override = getenv("LUMEN_CAMERA_MCP_HELPER");
    NSString *build = [[[NSBundle mainBundle] bundlePath] stringByDeletingLastPathComponent];
    NSArray *candidates = [NSArray arrayWithObjects:
        override ? [NSString stringWithUTF8String:override] : @"",
        @"/usr/lib/lumenstep/desktop/camera_mcp.py", @"/desktop/camera_mcp.py", @"/work/desktop/camera_mcp.py",
        [[build stringByAppendingPathComponent:@"../../desktop/camera_mcp.py"] stringByStandardizingPath], nil];
    for (NSString *path in candidates)
        if ([path length] && [[NSFileManager defaultManager] isReadableFileAtPath:path]) return path;
    return nil;
}
static NSString *photoTextKey(LCPhotoItem *item) {
    return [NSString stringWithFormat:@"%@\n%@",[item itemId],[item sha256]];
}

- (LCPhotoText *)focusedText {
    LCPhotoItem *item = [self focusedItem];
    return item ? [photoTexts objectForKey:photoTextKey(item)] : nil;
}
- (BOOL)isReadingFocusedPhoto {
    return textTask && [[self focusedItem] isEqual:textItem];
}
- (BOOL)canReadText {
    return !worker && !scanning && viewMode!=LCModeWebcam && [[[self focusedItem] sourcePath] length];
}

- (void)cancelTextJob {
    if (!textTask) return;
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center removeObserver:self name:NSFileHandleReadToEndOfFileCompletionNotification object:textOutput];
    if ([textTask isRunning]) [textTask terminate];
    [textTask release]; textTask=nil;
    [textOutput release]; textOutput=nil;
    [textItem release]; textItem=nil;
}
// Hold each task until it has ended, or a canceled child is never reaped.
- (void)textTaskEnded:(NSNotification *)note {
    [[NSNotificationCenter defaultCenter] removeObserver:self name:NSTaskDidTerminateNotification object:[note object]];
    [textTasks removeObject:[note object]];
}
- (void)startTextJob:(NSString *)option message:(NSString *)message {
    LCPhotoItem *item = [self focusedItem];
    if (![self canReadText]) {
        if (item && !worker && !scanning && viewMode!=LCModeWebcam)
            [self setBanner:@"Import this photo to read its text" isError:NO];
        return;
    }
    NSString *helper = photoTextHelper();
    if (!helper) { [self setBanner:@"Text recognition is not installed" isError:YES]; return; }
    [self cancelTextJob];
    NSPipe *pipe = [NSPipe pipe];
    textTask = [NSTask new];
    textOutput = [[pipe fileHandleForReading] retain];
    textItem = [item retain];
    [textTask setLaunchPath:@"/usr/bin/python3"];
    [textTask setArguments:[NSArray arrayWithObjects:@"-B",helper,option,[item sourcePath],nil]];
    [textTask setStandardInput:[NSFileHandle fileHandleWithNullDevice]];
    [textTask setStandardOutput:pipe];
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(textJobFinished:)
        name:NSFileHandleReadToEndOfFileCompletionNotification object:textOutput];
    [center addObserver:self selector:@selector(textTaskEnded:) name:NSTaskDidTerminateNotification object:textTask];
    @try {
        [textTask launch];
        [textTasks addObject:textTask];
        [textOutput readToEndOfFileInBackgroundAndNotify];
        [self setBanner:[NSString stringWithFormat:message,[item filename]] isError:NO];
    } @catch (NSException *exception) {
        [center removeObserver:self name:NSTaskDidTerminateNotification object:textTask];
        [self cancelTextJob];
        [self setBanner:@"Text recognition could not start" isError:YES];
    }
    [self layoutViews];
}
- (void)textJobFinished:(NSNotification *)note {
    if (!textTask || [note object]!=textOutput) return;
    LCPhotoText *found = [LCPhotoText textFromHelperOutput:
        [[note userInfo] objectForKey:NSFileHandleNotificationDataItem]];
    LCPhotoItem *item = [[textItem retain] autorelease];
    [self cancelTextJob];
    NSString *name = [item filename];
    if ([found error]) {
        [self setBanner:[found error] isError:YES];
        [self layoutViews];
        return;
    }
    [photoTexts setObject:found forKey:photoTextKey(item)];
    if ([found isStaged]) {
        [self setBanner:@"Draft ready in Assistant. Nothing was sent." isError:NO];
        [self layoutViews];
        return;
    }
    NSUInteger codes = [[found codes] count];
    NSString *outcome = ![[found plainText] length] ? @"No text or codes found in %@" :
        !codes ? @"Found text in %@" : [[found text] length] ? @"Found text and codes in %@" : @"Found codes in %@";
    [self setBanner:[NSString stringWithFormat:outcome,name] isError:NO];
    // Do not pull someone away from another photo or view they opened meanwhile.
    if ([[self focusedItem] isEqual:item] && viewMode!=LCModeWebcam && !locationsPage) {
        if (![self isInspectorVisible]) [self toggleInspector:self];
        [self layoutViews];
        [inspector scrollRectToVisible:NSMakeRect(0,LCInspectorTextTop,1,
            MIN(NSHeight([inspector bounds])-LCInspectorTextTop,NSHeight([infoScroll bounds])))];
    } else [self layoutViews];
}

- (void)extractText:(id)sender {
    if ([self isReadingFocusedPhoto]) {
        [self cancelTextJob];
        [self setBanner:@"Text recognition canceled" isError:NO];
        [self layoutViews];
    } else [self startTextJob:@"--extract-json" message:@"Reading text in %@…"];
}
- (void)extractTextFromLoupe:(id)sender { [self extractText:sender]; }
- (void)askAssistant:(id)sender {
    [self startTextJob:@"--ask-assistant" message:@"Preparing %@ for Assistant…"];
}
- (void)copyPhotoText:(id)sender {
    NSView *source = [sender isKindOfClass:[NSView class]] ? sender : photoText;
    BOOL ok = LMCopyPlainText([[self focusedText] plainText],source,[source bounds]);
    [self setBanner:ok ? @"Text copied" : @"Could not copy the text" isError:!ok];
}
- (void)openPhotoTextInEditor:(id)sender {
    NSString *reason = nil;
    NSString *draft = [[self focusedText] writeDraftForPhotoNamed:[[self focusedItem] filename] error:&reason];
    if (!draft) { [self setBanner:reason ?: @"Could not save the draft" isError:YES]; return; }
    for (NSString *editor in [@"/usr/bin/lumen-editor|/usr/lib/lumenstep/work/editor/start-installed|/work/editor/start"
            componentsSeparatedByString:@"|"]) {
        if (![[NSFileManager defaultManager] isExecutableFileAtPath:editor]) continue;
        @try {
            [NSTask launchedTaskWithLaunchPath:editor arguments:[NSArray arrayWithObject:draft]];
            [self setBanner:[NSString stringWithFormat:@"Opened %@ in Editor",[draft lastPathComponent]] isError:NO];
            return;
        } @catch (NSException *exception) { (void)exception; }
    }
    [self setBanner:[NSString stringWithFormat:@"Editor is not available. Saved %@",
        [draft stringByAbbreviatingWithTildeInPath]] isError:YES];
}

- (LMBarButton *)readButton:(SEL)action in:(NSView *)parent rect:(NSRect)rect title:(NSString *)title {
    BOOL reading = [self isReadingFocusedPhoto];
    return [self button:reading ? @"Cancel text recognition" : @"Extract Text & Codes"
        label:reading ? @"Cancel" : title action:action in:parent rect:rect
        icon:reading ? LMIconClose : LMIconDocument outlined:YES marked:NO enabled:[self canReadText]];
}
// Wraps the text at this width and returns the height the Inspector needs.
- (CGFloat)photoTextBottomAtWidth:(CGFloat)w {
    LCPhotoText *found = [self focusedText];
    NSString *plain = [found plainText];
    if (![plain length]) return LCInspectorTextTop + (found ? 70 : 0);
    if (![[photoText string] isEqual:plain]) [photoText setString:plain];
    [[photoText textContainer] setContainerSize:NSMakeSize(w-32,1e7)];
    [[photoText layoutManager] glyphRangeForTextContainer:[photoText textContainer]];
    CGFloat height = ceil(NSHeight([[photoText layoutManager] usedRectForTextContainer:[photoText textContainer]]))+4;
    [photoText setFrame:NSMakeRect(16,LCInspectorTextTop+76,w-32,height)];
    return NSMaxY([photoText frame]) + ([found isTruncated] ? 42 : 16);
}
- (void)layoutPhotoTextAtWidth:(CGFloat)w palette:(LMPalette)p {
    LCPhotoText *found = [self focusedText];
    BOOL some = [[found plainText] length]>0;
    [[labels objectForKey:@"textHeading"] setHidden:!found];
    [[labels objectForKey:@"textNote"] setHidden:YES];
    [photoText setHidden:!some];
    if (!found) return;
    CGFloat y = LCInspectorTextTop;
    [self text:@"Text in photo" key:@"textHeading" in:inspector rect:NSMakeRect(16,y,w-32,24)
        size:LMTypeHeadingSize bold:YES color:p.ink];
    if (some) {
        CGFloat half = (w-40)/2;
        [self button:@"Copy Text" label:@"Copy Text" action:@selector(copyPhotoText:) in:inspector
            rect:NSMakeRect(16,y+32,half,LMSizeControl) icon:-1 outlined:YES marked:NO enabled:YES];
        [self button:@"Open in Editor" label:@"Open in Editor" action:@selector(openPhotoTextInEditor:) in:inspector
            rect:NSMakeRect(24+half,y+32,half,LMSizeControl) icon:-1 outlined:YES marked:NO enabled:YES];
        [photoText setTextColor:LMRawColor(p.ink)];
        [stops addObject:photoText];
    }
    if (!some || [found isTruncated])
        [self text:some ? @"Only the first part is shown" : @"No text or codes found" key:@"textNote" in:inspector
            rect:NSMakeRect(16,some ? NSMaxY([photoText frame])+4 : y+32,w-32,22) size:14 bold:NO color:p.mutedStrong];
}
