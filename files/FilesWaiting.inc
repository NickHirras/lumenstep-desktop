// SPDX-License-Identifier: GPL-2.0-or-later
// What Files shows while a disk has not answered. Every folder is read
// through LMFSNode, which never keeps the main thread waiting. A folder that
// answers at once is shown as before. One that is late goes through the
// phases below, and each late answer makes the window ask again about what
// it shows now. See the HIG, "Never wait for a disk".

// The drive or account a path is on, as its sidebar row names it. nil for
// the computer's own disk.
static NSString *filesPlaceName(NSString *path)
{
    NSString *root = driveRoot(path);
    if (!root) return volumeName(path);
    NSString *label = [driveNames objectForKey:root];
    NSRange account = [label rangeOfString:@" · "];
    return account.location == NSNotFound ? label : [label substringToIndex:account.location];
}

// A drive that was unplugged or a mount that went away, as opposed to one
// folder that cannot be read.
static BOOL filesPlaceIsGone(int failure)
{
    return failure == ENOTCONN || failure == ENODEV || failure == ENXIO || failure == ENOMEDIUM || failure == ESTALE;
}

static BOOL filesPlaceIsUnreachable(int failure)
{
    return failure == ETIMEDOUT || failure == ENETUNREACH || failure == EHOSTUNREACH || failure == ENETDOWN ||
        failure == ECONNREFUSED || failure == ECONNRESET || failure == EHOSTDOWN;
}

// How one folder stands, for the pane or column that shows it.
- (FilesFolderPhase)phaseOfFolder:(NSString *)folder since:(double)since failure:(int *)failure waited:(NSTimeInterval *)waited
{
    if (failure) *failure = 0;
    if (waited) *waited = 0;
    if (![folder length] || [folder isEqual:FilesRecents]) return FolderReady;
    NSString *archive = nil;
    BOOL inArchive = LMArchiveParseVirtualPath(folder, &archive, NULL);
    LMFSNode *node = [LMFSNode nodeWithPath:inArchive ? archive : folder];
    LMFSFolderState state = [LMFSNode stateOfFolder:folder];
    int refused = ![node isPending] && ![node leadsSomewhere] ? ([node failure] ?: ENOENT)
                : ![node isPending] && !inArchive && ![node leadsToDirectory] ? ENOTDIR : state.failure;
    if (refused) {
        if (failure) *failure = refused;
        return FolderFailed;
    }
    if (!state.loading && ![node isPending]) return FolderReady;
    NSTimeInterval late = state.loading ? state.waited : LMMotionNow() - since;
    if (waited) *waited = late;
    // What was shown before stays while the folder is read again. When the
    // place stops answering, that is said beside it.
    if (state.refreshing) return late >= LMDiskSilence ? FolderSilent : FolderArriving;
    if (state.arrived) return FolderArriving;
    return late >= LMDiskSilence ? FolderSilent : late * 1000.0 >= LMTimeActivityDelay ? FolderOpening : FolderQuiet;
}

- (NSString *)waitingHeading
{
    NSString *cur = [self currentPath];
    NSString *name = [self favoriteName:cur], *place = filesPlaceName(cur);
    switch (folderPhase) {
    case FolderOpening:
        return [NSString stringWithFormat:@"Opening “%@”…", name];
    case FolderSilent:
        return place ? [NSString stringWithFormat:@"%@ is not answering", place] : @"This folder is not answering";
    case FolderFailed:
        if (filesPlaceIsGone(folderFailure))
            return place ? [NSString stringWithFormat:@"%@ was disconnected", place] : @"The drive was disconnected";
        if (filesPlaceIsUnreachable(folderFailure))
            return place ? [NSString stringWithFormat:@"%@ could not be reached", place] : @"This folder could not be reached";
        if (folderFailure == ENOENT || folderFailure == ENOTDIR)
            return [NSString stringWithFormat:@"“%@” is no longer here", name];
        if (folderFailure == EACCES || folderFailure == EPERM)
            return [NSString stringWithFormat:@"You don’t have permission to open “%@”", name];
        return [NSString stringWithFormat:@"“%@” could not be read", name];
    default:
        return nil;
    }
}

- (NSString *)waitingHint
{
    NSString *cur = [self currentPath];
    NSString *place = filesPlaceName(cur);
    BOOL online = driveRoot(cur) != nil;
    switch (folderPhase) {
    case FolderOpening:
        return @"Press Esc to go back.";
    case FolderSilent:
        if (networkRoot(cur)) return @"Files is still trying. Check your network connection, or go back.";
        if (online) return @"Files is still trying, and will show this folder as soon as it can.\nCheck the internet connection, or go back.";
        if (place) return @"Files is still trying, and will show this folder as soon as it can.\nThe drive may be busy or failing. You can go back.";
        return @"Files is still trying, and will show this folder as soon as it can.\nYou can go back and carry on.";
    case FolderFailed:
        // Not "turn it on again": a Drive that stopped is tried again by itself, and one that was turned off
        // can only be turned on where Online Accounts still offers Drive. The page says which.
        if (filesPlaceIsGone(folderFailure)) return online ? @"Check Drive in System Settings → Online Accounts." : @"Connect it again to see its files.";
        if (filesPlaceIsUnreachable(folderFailure)) return @"Check the internet connection, then try again.";
        if (folderFailure == ENOENT || folderFailure == ENOTDIR) return @"It may have been moved, renamed or deleted.";
        if (folderFailure == EACCES || folderFailure == EPERM) return @"";
        if (networkRoot(cur)) return @"Check your network connection, then try again.";
        if (online) return [NSString stringWithFormat:@"%@ reported a problem. Try again in a moment.", place ?: @"The account"];
        if (place) return [NSString stringWithFormat:@"%@ reported a problem reading it. Try again, or check the drive for damage.", place];
        return @"The disk reported a problem reading it. Try again.";
    default:
        return nil;
    }
}

- (void)folderPhaseTick
{
    [self readFolderPhase];
}

// Where the folder in view stands now. Called whenever the folder is read,
// and once more when a quiet wait becomes one worth showing.
- (void)readFolderPhase
{
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(folderPhaseTick) object:nil];
    FilesFolderPhase was = folderPhase;
    NSTimeInterval waited = 0;
    folderPhase = [self phaseOfFolder:resolveBrowsePath([self currentPath]) since:folderSince
                              failure:&folderFailure waited:&waited];
    BOOL reading = folderPhase == FolderQuiet || folderPhase == FolderOpening || folderPhase == FolderArriving;
    BOOL shown = folderPhase == FolderOpening || folderPhase == FolderSilent ||
        (folderPhase == FolderArriving && waited * 1000.0 >= LMTimeActivityDelay);
    if (reading) {
        // The bar along the top of the folder appears after the same delay.
        [directoryProgress setWavy:YES];
        [directoryProgress setCompleted:0 total:0 label:@"Opening folder"];
        [directoryProgress setWorkingDelayed:YES];
        NSTimeInterval next = waited * 1000.0 < LMTimeActivityDelay ? LMTimeActivityDelay / 1000.0 - waited
                            : LMDiskSilence - waited;
        if (next > 0) [self performSelector:@selector(folderPhaseTick) withObject:nil afterDelay:next + 0.01];
    } else {
        if (connecting) [directoryProgress setCompleted:0 total:0 label:@"Connecting"];
        [directoryProgress setWorkingDelayed:connecting != nil];
    }
    if (shown && !waitingShown && getenv("LUMEN_FILES_TEST"))
        NSLog(@"FilesLoading: shown %@", displayPathName([self currentPath]));
    waitingShown = shown;
    if (folderPhase == was) return;
    if (folderPhase == FolderOpening || folderPhase == FolderSilent || folderPhase == FolderFailed) {
        LMAnnounce(self, [self waitingHeading]);
        if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesLoading: %@", [self waitingHeading]);
    }
    [self layoutControls];
    [self setNeedsDisplay:YES];
}

// The two ways on from a folder that did not open, under the words that say so.
- (void)layoutWaitingControls:(LMPalette)p
{
    FilesTab *tab = [self activeTab];
    BOOL stuck = (folderPhase == FolderSilent || folderPhase == FolderFailed) && ![items count] &&
        tab && tab->viewMode != ViewColumns && ![self inRecents];
    BOOL again = stuck && folderPhase == FolderFailed;
    [waitingRetryButton setHidden:!again];
    [waitingBackButton setHidden:!stuck];
    if (!stuck) return;
    BOOL grid = tab->viewMode == ViewGrid;
    CGFloat x = [self contentItemsStartX] + 26 + 54, y = [self contentTop] + (grid ? 1 : 34) + 34 + 70;
    BOOL rtl = LMViewIsRTL(self);
    NSRect bounds = [self bounds];
    CGFloat width = 104;
    if (again) {
        [waitingRetryButton configure:@"Try opening this folder again" label:@"Try Again" selected:NO palette:p];
        [waitingRetryButton setFrame:LMLogicalRect(bounds, NSMakeRect(x, y, width, LMSizeControl), rtl)];
        x += width + 8;
    }
    [waitingBackButton configure:@"Go back to the previous folder" label:@"Go Back" selected:NO palette:p];
    [waitingBackButton setFrame:LMLogicalRect(bounds, NSMakeRect(x, y, width, LMSizeControl), rtl)];
}

// Leave a folder that has shown nothing yet, for the one that was in view
// before. The way forward to it goes too: the person did not arrive.
- (BOOL)leaveUnopenedFolder
{
    if ([self inRecents] || [items count]) return NO;
    if (folderPhase != FolderQuiet && folderPhase != FolderOpening && folderPhase != FolderSilent && folderPhase != FolderFailed)
        return NO;
    FilesTab *tab = [self activeTab];
    if (!tab) return NO;
    NSString *left = [[[self currentPath] retain] autorelease];
    if (tab->historyIndex > 0) {
        NSUInteger abandoned = (NSUInteger)tab->historyIndex;
        [self step:-1];
        if (tab->historyIndex < (NSInteger)abandoned && abandoned < [tab->history count] &&
            [[tab->history objectAtIndex:abandoned] isEqual:left]) {
            for (NSNumber *key in [tab->visits allKeys])
                if ([key unsignedIntegerValue] >= abandoned) [tab->visits removeObjectForKey:key];
            [tab->history removeObjectsInRange:NSMakeRange(abandoned, [tab->history count] - abandoned)];
        }
    } else {
        if ([left isEqual:documentsRoot()]) return NO;
        [self navigate:documentsRoot() record:NO];
    }
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesLoading: left %@", displayPathName(left));
    [self layoutControls];
    return YES;
}

- (void)waitingGoBack:(id)sender
{
    (void)sender;
    if (![self leaveUnopenedFolder]) [self goBack:self];
    [[self window] makeFirstResponder:self];
}

- (void)waitingTryAgain:(id)sender
{
    (void)sender;
    [[LMDisk shared] forget:resolveBrowsePath([self currentPath])];
    folderSince = LMMotionNow();
    [self reloadFolder:self];
    [[self window] makeFirstResponder:self];
}

// A late answer arrived. Whatever it was about, ask again about what is in
// view: the answers that have come are there at once, and an answer about a
// folder the person has left is never asked for.
- (void)diskAnswered:(NSNotification *)note
{
    (void)note;
    if (closingWindow || answersQueued) return;
    answersQueued = YES;
    [self performSelector:@selector(takeDiskAnswers) withObject:nil afterDelay:0.05];
}

- (void)takeDiskAnswers
{
    answersQueued = NO;
    if (closingWindow) return;
    // Leave a name being typed and a drag under way alone until they finish.
    if (pathEditing || renamingPath != nil || dragArmed || ([self window] && LMWindowHasActiveSheet([self window]))) {
        answersQueued = YES;
        [self performSelector:@selector(takeDiskAnswers) withObject:nil afterDelay:0.25];
        [self readFolderPhase];
        [self setNeedsDisplay:YES];
        return;
    }
    if ([self inRecents]) { [self setNeedsDisplay:YES]; return; }
    answering = YES;
    [self refresh];
    answering = NO;
    [self takePendingReveal];
}

// A file to select once its folder has said what it holds.
- (void)revealWhenListed:(NSString *)path
{
    [pendingReveal release];
    pendingReveal = [path copy];
    [self takePendingReveal];
}

- (void)takePendingReveal
{
    if (!pendingReveal) return;
    NSString *folder = [pendingReveal stringByDeletingLastPathComponent];
    if (![resolveBrowsePath([self currentPath]) isEqual:resolveBrowsePath(folder)]) {
        [pendingReveal release]; pendingReveal = nil;
        return;
    }
    for (NSUInteger i = 0; i < [items count]; i++) {
        FSNode *n = [items objectAtIndex:i];
        if (![[[n path] lastPathComponent] isEqual:[pendingReveal lastPathComponent]]) continue;
        [self select:n];
        [self scrollSelectionIntoView:i];
        [pendingReveal release]; pendingReveal = nil;
        if (renameRevealed) { renameRevealed = NO; [self beginRenameSelected:self]; }
        return;
    }
    if (folderPhase == FolderReady || folderPhase == FolderFailed) {
        [pendingReveal release]; pendingReveal = nil;
        renameRevealed = NO;
    }
}

// ---- Changes the disk makes on a reader thread --------------------------------

// The stamp of each of several files, for -revisionsForPaths:.
static NSString *const FilesStampsArrived = @"arrived";
static id filesStampsWork(NSString *first, id context, LMDiskAsk *ask)
{
    (void)first; (void)ask;
    NSMutableDictionary *stamps = [NSMutableDictionary dictionaryWithObject:@"" forKey:FilesStampsArrived];
    for (NSString *path in [context objectAtIndex:0]) {
        NSString *stamp = fileStamp(path, NO);
        if (stamp) [stamps setObject:stamp forKey:path];
    }
    return stamps;
}

static id filesStampWork(NSString *path, id context, LMDiskAsk *ask)
{
    (void)context; (void)ask;
    return fileStamp(path, NO);
}

// context: the new path, then the stamp taken when the name was opened for
// editing, or NSNull when the disk had not said by then.
static id filesRenameWork(NSString *oldPath, id context, LMDiskAsk *ask)
{
    NSString *newPath = [context objectAtIndex:0];
    id stamp = [context objectAtIndex:1];
    struct stat taken;
    if (!lstat([newPath fileSystemRepresentation], &taken)) { [ask fail:EEXIST reason:nil]; return nil; }
    if ((stamp != [NSNull null] && ![stamp isEqual:fileStamp(oldPath, NO)]) || !plainPath(oldPath) ||
        !publishPath(oldPath, newPath)) {
        [ask fail:EIO reason:nil];
        return nil;
    }
    return fileStamp(newPath, NO) ?: @"";
}

// context: this reader's own handle on the watch list, then which list it is.
static id filesWatchWork(NSString *path, id context, LMDiskAsk *ask)
{
    int handle = [[context objectAtIndex:0] intValue];
    int wd = inotify_add_watch(handle, [path fileSystemRepresentation],
        IN_CREATE | IN_DELETE | IN_MOVED_FROM | IN_MOVED_TO | IN_CLOSE_WRITE | IN_ATTRIB |
        IN_DELETE_SELF | IN_MOVE_SELF | IN_DONT_FOLLOW | IN_ONLYDIR);
    int problem = errno;
    close(handle);
    if (wd < 0) { [ask fail:problem reason:nil]; return nil; }
    return [NSNumber numberWithInt:wd];
}

// Answers with the new folder's path and what it is, for Undo.
static id filesNewFolderWork(NSString *dir, id context, LMDiskAsk *ask)
{
    (void)context;
    NSString *target = uniqueNewFolderPath(dir);
    if (mkdir([target fileSystemRepresentation], 0777)) { [ask fail:errno reason:nil]; return nil; }
    return [NSArray arrayWithObjects:target, fileStamp(target, NO) ?: @"", nil];
}

// ---- A file being opened -----------------------------------------------------

- (BOOL)isOpeningPath:(NSString *)path
{
    return opening && [[opening path] isEqual:path];
}

- (void)beginOpening:(NSString *)path
{
    [self stopOpening:nil];
    opening = [[LMOpener openPath:path owner:[self window] header:[self reviewHeaderHeight]
                           target:self action:@selector(opened:)] retain];
    // Most files are with their app before anything needs saying.
    [self performSelector:@selector(showOpening) withObject:nil afterDelay:LMTimeActivityDelay / 1000.0];
}

- (void)showOpening
{
    if (!opening || [opening isFinished]) return;
    openingShown = YES;
    NSString *name = displayPathName([opening path]);
    LMAnnounce(self, [NSString stringWithFormat:@"Opening %@", name]);
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesOpening: shown %@", name);
    [self layoutControls];
    [self setNeedsDisplay:YES];
}

- (void)endOpening
{
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showOpening) object:nil];
    [opening autorelease]; opening = nil;
    openingShown = NO;
    [self layoutControls];
    [self setNeedsDisplay:YES];
}

- (void)opened:(LMOpener *)opener
{
    if (opener != opening) return;
    NSString *path = [[[opener path] retain] autorelease];
    LMOpenResult result = [opener result];
    [self endOpening];
    if (result == LMOpenOpened) LMRecentRecord(path, @"Files");
    else if (result == LMOpenUnavailable) {
        GError *error = NULL;
        gchar *uri = g_filename_to_uri([path fileSystemRepresentation], NULL, &error);
        if (uri && g_app_info_launch_default_for_uri(uri, NULL, &error))
            LMRecentRecord(path, @"Files");
        else [self showStatus:@"Could not open file."];
        g_clear_error(&error);
        g_free(uri);
    }
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesOpen: result=%d path=%@", (int)result, path);
}

- (void)stopOpening:(id)sender
{
    if (!opening) return;
    NSString *name = displayPathName([opening path]);
    [opening stop];
    [self endOpening];
    if (sender) {
        [self showStatus:[NSString stringWithFormat:@"Stopped opening %@", name]];
        if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesOpening: stopped %@", name);
    }
}
