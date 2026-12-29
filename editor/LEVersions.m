// SPDX-License-Identifier: GPL-2.0-or-later
#import "LEEditor.h"
#import "../kit/LumenVersions.inc"
#import "../kit/LumenComparison.inc"

@interface LEComparisonVeil : NSView {
  @public
    LMSpring fade;
    NSTimeInterval requested;
}
- (void)beginReveal:(BOOL)animated;
@end

@implementation LEComparisonVeil
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point { return nil; }
- (void)beginReveal:(BOOL)animated {
    if (!animated || LMReducedMotion()) {
        fade = (LMSpring){.value = 0.0, .destination = 0.0, .spec = LMSpringEffectsDefault};
        [self setHidden:YES];
        return;
    }
    NSTimeInterval now = LMMotionNow();
    fade = (LMSpring){.value = 0.48, .destination = 0.48, .spec = LMSpringEffectsDefault};
    LMSpringTargetSpec(&fade, 0.0, now, LMSpringEffectsDefault, NO);
    [self setHidden:NO];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    BOOL moving = LMSpringAdvance(&fade, LMMotionNow());
    CGFloat alpha = MIN(1.0, MAX(0.0, fade.value));
    if (alpha <= 0.005) {
        [self setHidden:YES];
        return;
    }
    [[LMRawColor(LMPaletteCurrent().windowBg) colorWithAlphaComponent:alpha] setFill];
    NSRectFillUsingOperation([self bounds], NSCompositeSourceOver);
    if (moving) LMRequestFrame(self, &requested);
    else [self setHidden:YES];
}
@end

@interface LEComparisonView : LMComparison {
  @public
    LEComparisonVeil *veil;
    LMValueMotion statusMotion;
}
- (void)beginEntrance:(BOOL)animated;
@end

@implementation LEComparisonView
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection {
    return [Preferences boolForKey:@"LumenRightToLeft"]
        ? NSUserInterfaceLayoutDirectionRightToLeft
        : [super userInterfaceLayoutDirection];
}
- (LMBarButton *)button:(NSString *)name {
    LEBarButton *button = [[[LEBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [button configure:name label:name selected:NO palette:LMPaletteCurrent()];
    if ([name isEqual:@"Restore This Version"]) [button setPrimary:YES];
    [button setTarget:self];
    [button setAction:@selector(activate:)];
    [self addSubview:button];
    return button;
}
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        veil = [[[LEComparisonVeil alloc] initWithFrame:[self bounds]] autorelease];
        [veil setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
        [veil setHidden:YES];
        [self addSubview:veil];
    }
    return self;
}
- (void)beginEntrance:(BOOL)animated {
    [veil setFrame:[self bounds]];
    [veil beginReveal:animated];
}
- (void)setStatus:(NSString *)message {
    LMValueChanged(&statusMotion, self);
    [super setStatus:message];
}
- (void)drawRect:(NSRect)dirty {
    [super drawRect:dirty];
    // Advance status value motion so accessibility/visual status updates settle calmly.
    (void)LMValueOffset(&statusMotion, self);
}
@end

static NSString *Contents(LEBuffer *buffer) {
    return [buffer substringWithRange:NSMakeRange(0,[buffer length])];
}
static NSDictionary *Payload(LEBuffer *buffer) {
    return [NSDictionary dictionaryWithObjectsAndKeys:Contents(buffer),@"text",
        buffer.encoding,@"encoding",buffer.eol,@"eol",nil];
}
@implementation LEEditor (Versions)
- (NSString *)historyKey:(LEDocument *)document error:(NSString **)error {
    if (!document->versionKey) {
        NSString *key = document->path ? [root->versions keyForPath:document->path
            fingerprint:document->buffer.fingerprint error:error] : document->identity;
        document->versionKey = [key copy];
    }
    return document->versionKey;
}
// Capture the durable predecessor, including the destination of Save As.
// Keep the exact fingerprint on the buffer until the guarded replacement.
// `chosen` when the person picked the file in a panel, which asked about replacing it.
- (NSString *)prepareSave:(LETab *)item file:(NSString *)file chosen:(BOOL)chosen
                automatic:(BOOL)automatic error:(NSString **)error {
    LEDocument *document = item->doc;
    BOOL same = [file isEqual:document->path];
    BOOL exists = [[NSFileManager defaultManager] fileExistsAtPath:file];
    if (!exists) {
        if (same && !chosen) { *error = LEMissingOnDisk; return nil; }
        document->buffer.fingerprint = @""; // require a new file
        if (same) return [self historyKey:document error:error];
        return document->path ? [[NSUUID UUID] UUIDString] : document->identity;
    }
    LEBuffer *prior = [LEBuffer openPath:file encoding:same ? document->diskEncoding : nil error:error];
    if (!prior) return nil;
    if (same && !chosen && ![prior.fingerprint isEqual:document->buffer.fingerprint]) {
        *error = LEChangedOnDisk;
        return nil;
    }
    if (!same || chosen) document->buffer.fingerprint = prior.fingerprint;
    LMVersions *store = root->versions;
    if (!store && !session) return document->identity;
    NSString *key = same ? [self historyKey:document error:error] :
        [store keyForPath:file fingerprint:prior.fingerprint error:error];
    if (!key) return nil;
    LEBuffer *buffer = document->buffer;
    if ([prior.encoding isEqual:buffer.encoding] && [prior.eol isEqual:buffer.eol] &&
        [prior isEqualToString:buffer]) return key;
    NSString *reason = automatic ? @"Before Auto Save" : @"Before Save";
    return [store preserve:Payload(prior) forKey:key reason:reason automatic:automatic error:error] ? key : nil;
}
- (void)historyFailure:(NSString *)problem {
    if (comparison) [self endHistory];
    [historyError release];
    historyError = [problem ?: @"Version history unavailable" copy];
    [self updateChrome];
    NSAccessibilityPostNotificationWithUserInfo(text,NSAccessibilityAnnouncementRequestedNotification,
        [NSDictionary dictionaryWithObject:historyError forKey:NSAccessibilityAnnouncementKey]);
}
- (BOOL)preserveWorkingCopy:(NSString *)reason {
    if (!session && !root->versions) return YES;
    NSString *error = nil;
    NSString *key = [self historyKey:tab->doc error:&error];
    if (key && [root->versions preserve:Payload(tab->doc->buffer) forKey:key
        reason:reason automatic:NO error:&error]) return YES;
    [self historyFailure:error];
    return NO;
}
- (BOOL)canRevealTab:(LETab *)target {
    return target && target->doc && [target->doc->path isAbsolutePath] &&
           !busy && !comparison && ![LMReview activeIn:window] && ![LMPrintSheet activeIn:window];
}
- (void)revealTab:(LETab *)target {
    if (![self canRevealTab:target]) return;
    NSString *path = target->doc->path;
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        [self message:LEMissingOnDisk];
        return;
    }
    const char *recordPath = getenv("LUMEN_TEST_REVEAL_FILE");
    if (recordPath && recordPath[0]) {
        [path writeToFile:[NSString stringWithUTF8String:recordPath]
               atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        return;
    }
    NSString *uri = [[[NSURL fileURLWithPath:path] absoluteString]
        stringByReplacingOccurrencesOfString:@"'" withString:@"%27"];
    NSTask *task = [[[NSTask alloc] init] autorelease];
    [task setLaunchPath:@"/usr/bin/gdbus"];
    [task setArguments:[NSArray arrayWithObjects:
        @"call", @"--session",
        @"--dest", @"org.freedesktop.FileManager1",
        @"--object-path", @"/org/freedesktop/FileManager1",
        @"--method", @"org.freedesktop.FileManager1.ShowItems",
        [NSString stringWithFormat:@"['%@']", uri], @"", nil]];
    [task setStandardOutput:[NSFileHandle fileHandleWithNullDevice]];
    [task setStandardError:[NSFileHandle fileHandleWithNullDevice]];
    @try {
        [task launch];
    } @catch (NSException *exception) {
        (void)exception;
        NSTask *fallback = [[[NSTask alloc] init] autorelease];
        [fallback setLaunchPath:@"/usr/bin/xdg-open"];
        [fallback setArguments:[NSArray arrayWithObject:[path stringByDeletingLastPathComponent]]];
        [fallback setStandardOutput:[NSFileHandle fileHandleWithNullDevice]];
        [fallback setStandardError:[NSFileHandle fileHandleWithNullDevice]];
        @try { [fallback launch]; } @catch (NSException *ignored) { (void)ignored; }
    }
}
- (NSDictionary *)version:(NSString *)identifier {
    if (!identifier || !tab) return nil;
    NSString *key = [self historyKey:tab->doc error:NULL];
    NSDictionary *value = [root->versions contentsFor:key version:identifier filePath:tab->doc->path error:NULL];
    if (![[value objectForKey:@"text"] isKindOfClass:[NSString class]] ||
        ![[LEBuffer encodings] containsObject:[value objectForKey:@"encoding"]] ||
        ![List(@"LF",@"CRLF",@"CR") containsObject:[value objectForKey:@"eol"]]) return nil;
    return value;
}
- (NSString *)comparisonText:(NSString *)identifier {
    return [[self version:identifier] objectForKey:@"text"];
}
- (void)showHistory {
    if (busy || !tab || LMWindowHasActiveSheet(window)) return;
    NSString *error = nil;
    NSString *key = [self historyKey:tab->doc error:&error];
    NSArray *entries = key ? [root->versions versionsFor:key filePath:tab->doc->path error:&error] : nil;
    if (!entries) { [self historyFailure:error]; return; }
    [historyError release];
    historyError = nil;
    [reviewed release];
    reviewed = [entries copy];
    comparedRevision = tab->doc->editRevision;
    revision++;
    if (!comparison) {
        [self clearSearchActivity];
        [toolbarReveal settle];
        [reveal settle];
        returnFocus = [window firstResponder];
        for (NSTextField *field in List(query,replacement,jump))
            if ([field currentEditor] == returnFocus) returnFocus = field;
        [returnFocus retain];
        CGFloat top = LMHeaderClass() ? LMSizeHeader : 0;
        NSRect frame = [surface bounds];
        frame.origin.y = top;
        frame.size.height -= top;
        LEComparisonView *view = [[LEComparisonView alloc] initWithFrame:frame];
        comparison = view;
        [comparison setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
        [surface addSubview:comparison];
        [window makeFirstResponder:nil];
        LMLayoutHeaderStrip(surface,strip,NO,0,0,0);
        for (NSView *item in List(toolbarClip,toolbar,scroll,findClip,gutter,overview,status)) [item setHidden:YES];
        [view beginEntrance:[window isVisible]];
    }
    [comparison configureTitle:[tab title] current:Contents(tab->doc->buffer) versions:entries target:self];
    [comparison focusSelection];
}
// The version in the file goes into the history, and the history opens on it:
// what differs, the whole of either text, Restore and Save a Copy are there.
- (void)reviewOtherVersion {
    LEDocument *document = tab->doc;
    NSString *error = nil, *key = [self historyKey:document error:&error];
    LEBuffer *other = key ? [LEBuffer openPath:document->path encoding:document->diskEncoding error:&error] : nil;
    if (!other || ![root->versions preserve:Payload(other) forKey:key reason:@"From another app" automatic:NO error:&error]) {
        [self historyFailure:error];
        return;
    }
    [self showHistory];
}
- (void)endHistory {
    if (!comparison) return;
    [window makeFirstResponder:nil];
    [comparison removeFromSuperview];
    [comparison autorelease];
    comparison = nil;
    [reviewed release];
    reviewed = nil;
    for (NSView *view in List(scroll,status)) [view setHidden:NO];
    suppressMotion = YES;
    [self refresh];
    suppressMotion = NO;
    if (!returnFocus || ([returnFocus isKindOfClass:[NSView class]] && [(NSView *)returnFocus isHiddenOrHasHiddenAncestor])
        || ![window makeFirstResponder:returnFocus]) {
        [window makeFirstResponder:text];
    }
    [returnFocus release];
    returnFocus = nil;
    [self scheduleSave:tab];
}
- (void)clearDecision:(LMReview *)sheet {
    if (![sheet confirmed]) return;
    NSString *error = nil;
    if (![root->versions clear:tab->doc->versionKey matching:reviewed error:&error]) {
        [self historyFailure:error];
        return;
    }
    [self showHistory];
}
- (void)comparisonCommand:(NSString *)command version:(NSString *)identifier {
    if (!comparison || LMWindowHasActiveSheet(window)) return;
    if ([command isEqual:@"Done"]) { [self endHistory]; return; }
    if ([command isEqual:@"Clear History…"]) {
        NSUInteger localCount = 0;
        for (NSDictionary *row in reviewed) {
            NSString *rid = [row objectForKey:@"id"];
            if (![rid isKindOfClass:[NSString class]] || ![rid hasPrefix:@"history:"]) localCount++;
        }
        if (!localCount) {
            [comparison setStatus:@"Only read-only File History snapshots are available."];
            return;
        }
        [LMReview presentIn:window header:LMHeaderClass() ? LMSizeHeader : 0
            title:@"Permanently clear local history?"
            explanation:F(@"This removes all %lu earlier version%@ of “%@” saved by Editor on this device. Your current work stays intact. This cannot be undone.",
                (unsigned long)localCount, localCount == 1 ? @"" : @"s", [tab title])
            confirm:@"Clear History" target:self action:@selector(clearDecision:)];
        return;
    }
    NSDictionary *value = [self version:identifier];
    if (!value) { [self showHistory]; return; }
    NSString *string = [value objectForKey:@"text"], *encoding = [value objectForKey:@"encoding"];
    NSString *eol = [value objectForKey:@"eol"];
    if ([command isEqual:@"Save a Copy…"]) {
        LEBuffer *buffer = [[[LEBuffer alloc] initWithString:string] autorelease];
        buffer.encoding = encoding;
        buffer.eol = eol;
        LETab *copy = [[[LETab alloc] initWithBuffer:buffer path:nil] autorelease];
        if ([self save:copy as:YES]) [comparison setStatus:@"Copy saved"];
        else if (copy->doc->saveError) [comparison setStatus:copy->doc->saveError];
        return;
    }
    if (![command isEqual:@"Restore This Version"]) return;
    LEDocument *doc = tab->doc;
    if (comparedRevision != doc->editRevision) {
        [self showHistory];
        [comparison setStatus:@"Current text changed. Review before restoring."];
        return;
    }
    if (![self preserveWorkingCopy:@"Before Restore"]) return;
    [doc->history beginUndoGrouping];
    [doc replaceText:string encoding:encoding eol:eol];
    [doc->history setActionName:@"Restore Version"];
    [doc->history endUndoGrouping];
    tab->selection = NSMakeRange(0,0);
    tab->base = 0;
    tab->anchored = NO;
    tab->scroll = NSZeroPoint;
    [self endHistory];
    [self modified];
    [self message:@"Restored · Save to update the file"];
    [self checkpoint];
}
@end
