// SPDX-License-Identifier: GPL-2.0-or-later
// The worker's side of writing and making disk images, inside FilesTransfer.

- (void)disk:(FilesDiskStage)stage done:(unsigned long long)done of:(unsigned long long)total
{
    BOOL changed = diskStage != stage;
    diskStage = stage;
    subCompleted = done;
    subTotal = total;
    subBytes = YES;
    if (changed) lastProgressNotify = 0;
    [self progressed];
}

- (NSString *)driveChanged
{
    return [NSString stringWithFormat:@"“%@” was removed or changed. Choose it again.",drive->title];
}

- (int)openReviewedImage
{
    int fd = open([source fileSystemRepresentation],O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK);
    struct stat opened, named;
    if (fd < 0) return -1;
    if (fstat(fd,&opened) || !S_ISREG(opened.st_mode) || lstat([source fileSystemRepresentation],&named) ||
        opened.st_dev != named.st_dev || opened.st_ino != named.st_ino || ![revision isEqual:fileStamp(source,NO)]) {
        close(fd);
        return -1;
    }
    return fd;
}

// The last look before a drive is changed, after everything that can wait.
- (NSString *)changedSinceReview
{
    if (!sameDrive(drive)) return [self driveChanged];
    if (![revision isEqual:fileStamp(source,NO)]) return @"The image changed. Select it again.";
    return g_cancellable_is_cancelled(cancel) ? @"Canceled" : nil;
}

// What became of a run of bytes.
typedef enum { FilesPoured, FilesPourStopped, FilesPourUnread, FilesPourUnwritten, FilesPourDiffers, FilesPourUnseen } FilesPour;

- (NSString *)sentenceFor:(FilesPour)result
{
    switch (result) {
        case FilesPourStopped: return [NSString stringWithFormat:@"Canceled. The image on “%@” is incomplete.",drive->title];
        case FilesPourUnwritten: return [NSString stringWithFormat:@"“%@” stopped accepting data. The image on it is incomplete.",drive->title];
        case FilesPourDiffers: return [NSString stringWithFormat:@"“%@” did not keep what was written. The drive may be failing.",drive->title];
        case FilesPourUnread: return [NSString stringWithFormat:
            @"The image changed or could not be read. The copy on “%@” is incomplete.",drive->title];
        case FilesPourUnseen: return [NSString stringWithFormat:
            @"Files couldn’t confirm that the image on “%@” is complete. Write it again.",drive->title];
        default: return nil;
    }
}

enum { FilesPourChunk = 4 << 20 };

// Copy size bytes onto the drive itself, counting from done.
- (FilesPour)pour:(int)from into:(int)to size:(off_t)size done:(unsigned long long)done of:(unsigned long long)total
{
    char *data = malloc(FilesPourChunk);
    FilesPour result = data ? FilesPoured : FilesPourUnwritten;
    off_t offset = 0;
    while (offset < size && result == FilesPoured) {
        if (g_cancellable_is_cancelled(cancel)) { result = FilesPourStopped; break; }
        ssize_t got = pread(from,data,MIN((off_t)FilesPourChunk,size - offset),offset);
        if (got < 0 && errno == EINTR) continue;
        if (got <= 0) { result = FilesPourUnread; break; }
        for (ssize_t put = 0; put < got;) {
            ssize_t wrote = pwrite(to,data + put,got - put,offset + put);
            if (wrote < 0 && errno == EINTR) continue;
            if (wrote <= 0) { result = FilesPourUnwritten; break; }
            put += wrote;
        }
        if (result != FilesPoured) break;
        // Keep two chunks in flight. Memory would otherwise take the whole
        // image at once and progress would stop at the end for minutes.
        sync_file_range(to,offset,got,SYNC_FILE_RANGE_WRITE);
        off_t settled = MAX((off_t)0,offset - FilesPourChunk);
        if (offset && sync_file_range(to,settled,offset - settled,
            SYNC_FILE_RANGE_WAIT_BEFORE|SYNC_FILE_RANGE_WRITE|SYNC_FILE_RANGE_WAIT_AFTER)) result = FilesPourUnwritten;
        [self disk:FilesDiskCopying done:done + offset of:total];
        offset += got;
    }
    free(data);
    if (result == FilesPoured && fsync(to)) result = FilesPourUnwritten;
    // What is read back later comes from the drive, not from memory.
    posix_fadvise(to,0,0,POSIX_FADV_DONTNEED);
    return result;
}

- (FilesPour)compare:(int)from with:(int)to size:(off_t)size done:(unsigned long long)done of:(unsigned long long)total
{
    char *data = malloc(FilesPourChunk), *copy = malloc(FilesPourChunk);
    FilesPour result = data && copy ? FilesPoured : FilesPourUnread;
    for (off_t offset = 0; offset < size && result == FilesPoured;) {
        if (g_cancellable_is_cancelled(cancel)) { result = FilesPourStopped; break; }
        [self disk:FilesDiskChecking done:done + offset of:total];
        ssize_t a = pread(from,data,MIN((off_t)FilesPourChunk,size - offset),offset);
        if (a < 0 && errno == EINTR) continue;
        if (a <= 0) { result = FilesPourUnread; break; }
        ssize_t b;
        do b = pread(to,copy,a,offset); while (b < 0 && errno == EINTR);
        if (b != a || memcmp(data,copy,a)) result = FilesPourDiffers;
        offset += a;
    }
    free(data); free(copy);
    return result;
}

- (NSString *)executeWriteDrive
{
    [self disk:FilesDiskPreparing done:0 of:0];
    FilesDrive *now = sameDrive(drive);
    if (!now) return [self driveChanged];
    int in = [self openReviewedImage];
    if (in < 0) return @"The image changed or is unavailable. Select it again.";
    NSString *failure = [now refusalForImage:source installer:nil] ?: closeVolumes(now,cancel);
    int out = failure ? -1 : openDrive(now,YES,cancel,&failure);
    // A password can take a while. Look once more before the first byte.
    if (!failure) failure = [self changedSinceReview];
    if (failure) {
        if (out >= 0) close(out);
        close(in);
        reopenVolumes(now);
        return failure;
    }
    struct stat st;
    fstat(in,&st);
    unsigned long long size = st.st_size;
    FilesPour result = [self pour:in into:out size:size done:0 of:2 * size];
    if (result == FilesPoured) result = [self compare:in with:out size:size done:size of:2 * size];
    if (result == FilesPoured && ![revision isEqual:fileStamp(source,NO)]) result = FilesPourUnread;
    if (close(out) && result == FilesPoured) result = FilesPourUnwritten;
    close(in);
    return [self sentenceFor:result];
}

// Wait for a writer to end. No when nobody saw how: the main run loop can
// collect it first while Files runs another program, and that is not a success.
static BOOL sawEnd(GPid child, int *status)
{
    pid_t ended;
    while ((ended = waitpid(child,status,0)) < 0 && errno == EINTR) {}
    g_spawn_close_pid(child);
    return ended == child;
}

typedef struct { int folder; } FilesChildPlace;
static void enterPlace(gpointer data)
{
    // Runs between fork and exec, so only plain system calls belong here.
    if (fchdir(((FilesChildPlace *)data)->folder)) _exit(126);
    dup2(1,2);
}

// Let wimlib split or check install.wim in a folder of the drive.
- (FilesPour)runWimTool:(const char **)arguments in:(int)folder writing:(BOOL)writing
    done:(unsigned long long)done share:(unsigned long long)share of:(unsigned long long)total
{
    gchar **environment = g_environ_setenv(g_get_environ(),"LC_ALL","C.UTF-8",TRUE);
    FilesChildPlace place = { folder };
    GPid child = 0;
    int output = -1;
    GError *error = NULL;
    gboolean started = g_spawn_async_with_pipes(NULL,(gchar **)arguments,environment,G_SPAWN_DO_NOT_REAP_CHILD,
        enterPlace,&place,&child,NULL,&output,NULL,&error);
    g_strfreev(environment);
    if (!started) {
        NSLog(@"Files: cannot start wimlib: %s",error->message);
        g_clear_error(&error);
        return writing ? FilesPourUnwritten : FilesPourDiffers;
    }
    NSMutableString *log = [NSMutableString string];
    char line[512];
    size_t length = 0;
    BOOL asked = NO, lost = NO;
    unsigned long long reached = done;
    FilesDiskStage stage = writing ? FilesDiskCopying : FilesDiskChecking;
    for (;;) {
        if (!asked && (lost || g_cancellable_is_cancelled(cancel))) { kill(child,SIGTERM); asked = YES; }
        struct pollfd wait = { output, POLLIN, 0 };
        int ready = poll(&wait,1,100);
        if (ready < 0 && errno != EINTR) break;
        if (ready > 0) {
            char bytes[512];
            ssize_t got = read(output,bytes,sizeof bytes);
            if (got < 0 && errno == EINTR) continue;
            if (got <= 0) break;
            for (ssize_t i = 0; i < got; i++) {
                if (bytes[i] != '\n' && bytes[i] != '\r') { if (length + 1 < sizeof line) line[length++] = bytes[i]; continue; }
                line[length] = 0;
                length = 0;
                const char *percent = strstr(line,"%)");
                while (percent && percent > line && percent[-1] >= '0' && percent[-1] <= '9') percent--;
                if (percent) reached = done + share / 100 * MIN(100,atoi(percent));
                else if (line[0] && strncmp(line,"[WARNING]",9) && [log length] < 4000)
                    [log appendFormat:@"%@\n",[[[NSString alloc] initWithCString:line encoding:NSISOLatin1StringEncoding] autorelease]];
            }
        }
        // It writes faster than a stick can take. Hold it while memory drains,
        // so progress stays true and Cancel never waits for gigabytes.
        if (writing && !asked) {
            kill(child,SIGSTOP);
            if (syncfs(folder)) lost = YES;
            kill(child,SIGCONT);
        }
        [self disk:stage done:reached of:total];
    }
    close(output);
    int status = 0;
    BOOL seen = sawEnd(child,&status);
    if (g_cancellable_is_cancelled(cancel)) return FilesPourStopped;
    if (!lost && !seen) return FilesPourUnseen;
    if (!lost && WIFEXITED(status) && !WEXITSTATUS(status)) return FilesPoured;
    NSLog(@"Files: wimlib failed: %@",log);
    return writing ? FilesPourUnwritten : FilesPourDiffers;
}

// Copy or compare every file of an open installer. The drive's side is reached
// only through its folder's descriptor, so nothing lands beside it if it goes.
- (FilesPour)installerFrom:(NSString *)folder to:(int)place checking:(BOOL)checking
{
    NSArray *files = installerFiles(folder);
    unsigned long long done = checking ? installer->bytes : 0, total = 2 * installer->bytes;
    FilesPour result = files ? FilesPoured : FilesPourUnread;
    for (NSArray *file in files) {
        if (result != FilesPoured) break;
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        NSString *path = [file objectAtIndex:0], *from = [folder stringByAppendingPathComponent:path];
        const char *to = [path fileSystemRepresentation];
        unsigned long long size = [[file objectAtIndex:2] unsignedLongLongValue];
        if ([[file objectAtIndex:1] boolValue]) {
            if (!checking && mkdirat(place,to,0755) && errno != EEXIST) result = FilesPourUnwritten;
        } else if (installer->split && isInstallWim(path)) {
            NSString *sources = [path stringByDeletingLastPathComponent];
            int parts = openat(place,[sources fileSystemRepresentation],O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW);
            char limit[16];
            snprintf(limit,sizeof limit,"%u",splitPartSize);
            const char *split[] = { WIM_TOOL, "split", [from fileSystemRepresentation], "install.swm", limit, NULL };
            const char *check[] = { WIM_TOOL, "verify", "install.swm", "--ref=install*.swm", NULL };
            result = parts < 0 ? FilesPourUnwritten : [self runWimTool:checking ? check : split in:parts writing:!checking
                done:done share:size of:total];
            // As with the other files, the check has to reach the drive.
            for (int i = 1; !checking && result == FilesPoured; i++) {
                char name[32];
                if (i == 1) strcpy(name,"install.swm"); else snprintf(name,sizeof name,"install%d.swm",i);
                int part = openat(parts,name,O_RDONLY|O_CLOEXEC|O_NOFOLLOW);
                if (part < 0) { if (i == 1) result = FilesPourUnwritten; break; }
                if (fsync(part)) result = FilesPourUnwritten;
                posix_fadvise(part,0,0,POSIX_FADV_DONTNEED);
                close(part);
            }
            if (parts >= 0) close(parts);
        } else {
            int in = open([from fileSystemRepresentation],O_RDONLY|O_CLOEXEC|O_NOFOLLOW);
            int out = openat(place,to,checking ? O_RDONLY|O_CLOEXEC|O_NOFOLLOW : O_RDWR|O_CREAT|O_EXCL|O_CLOEXEC|O_NOFOLLOW,0644);
            struct stat st;
            if (in < 0) result = FilesPourUnread;
            else if (out < 0) result = checking ? FilesPourDiffers : FilesPourUnwritten;
            else if (!checking) result = [self pour:in into:out size:size done:done of:total];
            else if (fstat(out,&st) || (unsigned long long)st.st_size != size) result = FilesPourDiffers;
            else result = [self compare:in with:out size:size done:done of:total];
            if (out >= 0 && close(out) && result == FilesPoured) result = FilesPourUnwritten;
            if (in >= 0) close(in);
        }
        done += size;
        [pool drain];
    }
    if (result == FilesPoured && !checking && syncfs(place)) result = FilesPourUnwritten;
    return result;
}

// A Windows installer: a FAT32 volume with the image's files on it, and an
// install.wim too large for one split into the parts that Windows Setup reads.
- (NSString *)executeWriteInstaller
{
    [self disk:FilesDiskPreparing done:0 of:0];
    FilesDrive *now = sameDrive(drive);
    if (!now) return [self driveChanged];
    if (![revision isEqual:fileStamp(source,NO)]) return @"The image changed or is unavailable. Select it again.";
    BOOL opened = NO, erased = NO;
    NSString *failure = [now refusalForImage:source installer:installer];
    NSString *folder = failure ? nil : openDiskImage(source,&opened,&failure);
    if (!failure) failure = closeVolumes(now,cancel);
    if (!failure) failure = [self changedSinceReview];
    NSString *volume = nil, *place = nil;
    if (!failure) {
        [self disk:FilesDiskErasing done:0 of:0];
        volume = formatDrive(now,&diskFormats[FilesFormatDevices],@"WINDOWS",&erased,cancel,&failure);
        if (!erased) [self disk:FilesDiskPreparing done:0 of:0];
    }
    if (volume) place = openVolume(volume,drive->title,&failure);
    if (erased && !place) failure = [self sentenceFor:g_cancellable_is_cancelled(cancel) ? FilesPourStopped : FilesPourUnwritten];
    if (place) {
        int root = open([place fileSystemRepresentation],O_RDONLY|O_DIRECTORY|O_CLOEXEC);
        struct stat st;
        FilesPour result = root < 0 || fstat(root,&st) || st.st_dev != volumeNumber(volume) ? FilesPourUnwritten : FilesPoured;
        if (result == FilesPoured) result = [self installerFrom:folder to:root checking:NO];
        if (result == FilesPoured) result = [self installerFrom:folder to:root checking:YES];
        if (result == FilesPoured && ![revision isEqual:fileStamp(source,NO)]) result = FilesPourUnread;
        [self disk:FilesDiskFinishing done:0 of:0];
        if (root >= 0) close(root);
        // Everything is on the drive already. Closing it lets it be unplugged.
        closeVolumeAt(place);
        failure = [self sentenceFor:result];
    }
    if (!erased) reopenVolumes(now);
    if (opened) closeVolumeAt(folder);
    return failure;
}

// Erase a drive and give it one empty volume, opened like a drive just plugged in.
- (NSString *)executeFormat
{
    [self disk:FilesDiskPreparing done:0 of:0];
    FilesDrive *now = sameDrive(drive);
    if (!now) return [self driveChanged];
    NSString *failure = [now refusalForFormat] ?: closeVolumes(now,cancel);
    // Closing can take a while. Look once more before anything is erased.
    if (!failure && !sameDrive(drive)) failure = [self driveChanged];
    if (!failure && g_cancellable_is_cancelled(cancel)) failure = @"Canceled";
    BOOL erased = NO;
    NSString *volume = nil;
    if (!failure) {
        [self disk:FilesDiskErasing done:0 of:0];
        volume = formatDrive(now,format,volumeName,&erased,cancel,&failure);
    }
    if (!erased) {
        [self disk:FilesDiskPreparing done:0 of:0];
        reopenVolumes(now);
        return failure;
    }
    if (!volume) return [NSString stringWithFormat:g_cancellable_is_cancelled(cancel) ?
        @"Canceled. Format “%@” again before using it." : @"“%@” could not be formatted. Try again, or try another drive.",drive->title];
    [self disk:FilesDiskFinishing done:0 of:0];
    // The drive is ready whether or not it opens here: the desktop opens it too.
    if (!openVolume(volume,volumeName,&failure)) NSLog(@"Files: formatted %@ but could not open it: %@",drive->device,failure);
    return nil;
}

- (NSString *)executeReadImage
{
    enum { Chunk = 1 << 20, Sector = 2048 };
    [self disk:FilesDiskPreparing done:0 of:0];
    NSString *parent = [target stringByDeletingLastPathComponent];
    if (!plainPath(parent) || !isInsideRoot(parent) || ![destinationID isEqual:fileStamp(parent,YES)] || isTrashDirectory(parent))
        return @"Destination missing, changed or unsafe.";
    if (fileStamp(target,YES)) { collision = YES; return @"That name is already in use"; }
    FilesDrive *now = sameDrive(drive);
    if (!now) return [self driveChanged];
    NSString *failure = [now refusalAsSource];
    if (failure) return failure;
    if ([now holds:parent]) return @"Choose a folder that isn’t on the same drive.";
    // A disc is read-only and stays open. A drive has to hold still.
    int in = now->optical ? open([now->device fileSystemRepresentation],O_RDONLY|O_CLOEXEC|O_NONBLOCK) : -1;
    if (in < 0) {
        if (!now->optical) failure = closeVolumes(now,cancel);
        if (!failure) in = openDrive(now,NO,cancel,&failure);
    }
    if (!failure && !sameDrive(drive)) failure = [self driveChanged];
    NSString *tmp = [parent stringByAppendingPathComponent:[@".lumen-transfer-" stringByAppendingString:[[NSUUID UUID] UUIDString]]];
    NSString *stage = [tmp stringByAppendingPathComponent:@"data"];
    int out = -1, held = -1;
    if (!failure) treeSweepFolder(parent,destinationID,cancel);
    if (!failure && ((held = treeStage(tmp)) < 0 ||
        (out = open([stage fileSystemRepresentation],O_WRONLY|O_CREAT|O_EXCL|O_CLOEXEC,0666)) < 0))
        failure = @"Cannot save an image in this folder.";
    char *data = malloc(Chunk);
    unsigned long long size = now->size, offset = 0;
    // The last sectors of many discs can't be read, and none of them belong
    // to a file. The length the disc claims for itself says where that is.
    unsigned long long claimed = !failure && now->optical ? imageTraits(in).discBytes : 0;
    size_t step = Chunk;
    if (!failure) [self disk:FilesDiskCopying done:0 of:size];
    while (!failure && offset < size) {
        if (g_cancellable_is_cancelled(cancel)) { failure = @"Canceled"; break; }
        ssize_t got = pread(in,data,MIN((unsigned long long)step,size - offset),offset);
        if (got < 0 && errno == EINTR) continue;
        if (got <= 0) {
            if (step > Sector) { step = Sector; continue; }
            if (claimed && offset >= claimed) { size = offset; break; }
            failure = [NSString stringWithFormat:@"Part of “%@” can’t be read. No image was saved.",drive->title];
            break;
        }
        // Unused space on a drive is mostly zeros, so leave holes for it.
        BOOL empty = !data[0] && !memcmp(data,data + 1,got - 1);
        for (ssize_t put = 0; !empty && !failure && put < got;) {
            ssize_t wrote = pwrite(out,data + put,got - put,offset + put);
            if (wrote < 0 && errno == EINTR) continue;
            if (wrote <= 0) failure = errno == ENOSPC || errno == EDQUOT ? @"There isn’t enough space for the image." :
                errno == EFBIG ? @"This folder’s drive can’t hold a file that large." : @"The image could not be saved.";
            else put += wrote;
        }
        offset += got;
        [self disk:FilesDiskCopying done:offset of:size];
    }
    free(data);
    if (!failure) [self disk:FilesDiskFinishing done:size of:size];
    if (!failure && (ftruncate(out,size) || fsync(out))) failure = @"The image could not be saved.";
    if (out >= 0 && close(out) && !failure) failure = @"The image could not be saved.";
    if (in >= 0) close(in);
    if (!now->optical) reopenVolumes(now);
    if (!failure && (![destinationID isEqual:fileStamp(parent,YES)] || !plainPath(parent))) failure = @"The folder it was going to has moved. Open it again, then try once more.";
    if (!failure && !publishPath(stage,target)) {
        collision = errno == EEXIST;
        failure = collision ? @"That name is already in use" : @"The image could not be saved.";
    }
    if (held >= 0) close(held);
    treeDiscard(tmp);
    if (failure) treeSweepAgain();
    return failure;
}

// xorriso knows the write strategy of each kind of disc. It is only ever
// asked to stop, never killed, so the burner is left in a sane state.
- (NSString *)executeWriteDisc
{
    [self disk:FilesDiskPreparing done:0 of:0];
    FilesDrive *now = sameDrive(drive);
    if (!now) return [self driveChanged];
    int in = [self openReviewedImage];
    if (in < 0) return @"The image changed or is unavailable. Select it again.";
    struct stat st;
    fstat(in,&st);
    close(in);
    NSString *failure = [now refusalForImage:source installer:nil] ?: closeVolumes(now,cancel);
    if (failure) return failure;
    if (g_cancellable_is_cancelled(cancel)) return @"Canceled";
    NSString *device = [@"dev=" stringByAppendingString:now->device];
    const char *arguments[] = { [discWriter() fileSystemRepresentation], "-no_rc", "-as", "cdrecord", "-v",
        [device fileSystemRepresentation], "blank=as_needed", "-eject", [source fileSystemRepresentation], NULL };
    gchar **environment = g_environ_setenv(g_get_environ(),"LC_ALL","C",TRUE);
    GPid child = 0;
    int err = -1;
    GError *error = NULL;
    gboolean started = g_spawn_async_with_pipes("/",(gchar **)arguments,environment,
        G_SPAWN_DO_NOT_REAP_CHILD|G_SPAWN_STDOUT_TO_DEV_NULL,NULL,NULL,&child,NULL,NULL,&err,&error);
    g_strfreev(environment);
    if (!started) {
        NSLog(@"Files: cannot start the disc writer: %s",error->message);
        g_clear_error(&error);
        return @"The disc writer could not be started.";
    }
    NSMutableString *log = [NSMutableString string];
    char line[512];
    size_t length = 0;
    BOOL asked = NO, writing = NO;
    for (;;) {
        if (!asked && g_cancellable_is_cancelled(cancel)) { kill(child,SIGTERM); asked = YES; }
        struct pollfd wait = { err, POLLIN, 0 };
        int ready = poll(&wait,1,200);
        if (ready < 0 && errno != EINTR) break;
        if (ready <= 0) continue;
        char bytes[512];
        ssize_t got = read(err,bytes,sizeof bytes);
        if (got < 0 && errno == EINTR) continue;
        if (got <= 0) break;
        for (ssize_t i = 0; i < got; i++) {
            if (bytes[i] != '\n' && bytes[i] != '\r' && length + 1 < sizeof line) { line[length++] = bytes[i]; continue; }
            line[length] = 0;
            length = 0;
            unsigned long long written = 0, total = 0;
            const char *update = strstr(line,"UPDATE :");
            if (update && sscanf(update,"UPDATE : %llu of %llu MB written",&written,&total) == 2) {
                writing = YES;
                written <<= 20;
                [self disk:written < (unsigned long long)st.st_size ? FilesDiskCopying : FilesDiskFinishing
                    done:MIN(written,(unsigned long long)st.st_size) of:st.st_size];
            } else if (update && !writing && (strstr(line,"Blanking") || strstr(line,"Formatting")))
                [self disk:FilesDiskErasing done:0 of:0];
            else if (strstr(line,"Beginning to write")) [self disk:FilesDiskCopying done:0 of:st.st_size];
            else if (!update && line[0]) {
                NSString *text = [[[NSString alloc] initWithCString:line encoding:NSISOLatin1StringEncoding] autorelease];
                if (strstr(line,"FAILURE") || strstr(line,"SORRY") || strstr(line,"FATAL")) [log appendFormat:@"%@\n",text];
            }
        }
    }
    close(err);
    int status = 0;
    BOOL seen = sawEnd(child,&status);
    if (seen && WIFEXITED(status) && !WEXITSTATUS(status)) return nil;
    if (asked) return diskStage == FilesDiskPreparing ? @"Canceled" :
        [NSString stringWithFormat:@"Canceled. The disc in “%@” is incomplete.",drive->title];
    NSLog(@"Files: disc writer failed: %@",log);
    if ([log rangeOfString:@"exceeds free space"].location != NSNotFound) return @"The image is larger than the disc.";
    if ([log rangeOfString:@"Cannot acquire drive"].location != NSNotFound)
        return [NSString stringWithFormat:@"“%@” is in use or can’t write discs.",drive->title];
    if (!seen && ![log length]) return @"Files couldn’t confirm that the disc is complete. Check it before you use it.";
    return writing ? @"The disc could not be finished. Try another one." : @"The disc could not be written.";
}
