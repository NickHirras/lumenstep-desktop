// SPDX-License-Identifier: GPL-2.0-or-later
// Open Image, Write Image to Drive… and Create Disk Image… in LumenFiles.

- (NSString *)selectedDiskImage
{
    NSArray *sel = [self selectedNodes];
    if (!installedSession() || [sel count] != 1 || [self isBrowsingArchive]) return nil;
    FSNode *node = [sel firstObject];
    return [node isDiskImage] ? [[node path] stringByResolvingSymlinksInPath] : nil;
}

- (NSString *)writableDiskImage
{
    NSString *image = isTrashDirectory([self currentPath]) ? nil : [self selectedDiskImage];
    return image && !driveRoot(image) ? image : nil;
}

// Drives answer from another process, so never ask on the main thread.
- (void)findDrives:(NSMutableDictionary *)request
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *failure = nil;
    NSArray *drives = attachedDrives(&failure);
    if (drives) [request setObject:drives forKey:@"drives"];
    if (failure) [request setObject:failure forKey:@"failure"];
    if ([[request objectForKey:@"next"] isEqual:@"presentWriteImage:"] && [drives count]) {
        FilesInstaller *installer = installerInImage([request objectForKey:@"path"]);
        if (installer) [request setObject:installer forKey:@"installer"];
    }
    [self performSelectorOnMainThread:NSSelectorFromString([request objectForKey:@"next"]) withObject:request waitUntilDone:NO];
    [pool drain];
}

- (void)findDrivesFor:(NSString *)path then:(SEL)next
{
    if (findingDrives || LMWindowHasActiveSheet([self window])) return;
    if ([FilesActivity shared]->registration) { [self showActivity:self]; return; }
    findingDrives = YES;
    [NSThread detachNewThreadSelector:@selector(findDrives:) toTarget:self withObject:
        [NSMutableDictionary dictionaryWithObjectsAndKeys:NSStringFromSelector(next),@"next",path,@"path",nil]];
}

- (void)clearImageSheet
{
    imageSheet = nil;
    imageDriveChoice = imageFolderChoice = nil;
    [imageDrives release]; imageDrives = nil;
    [imageFolders release]; imageFolders = nil;
    [imagePath release]; imagePath = nil;
    [imageInstaller release]; imageInstaller = nil;
}

- (BOOL)canPresentImageSheet { return [self window] && !LMWindowHasActiveSheet([self window]) && ![FilesActivity shared]->registration; }

- (FilesDrive *)chosenImageDrive
{
    NSInteger i = [imageDriveChoice indexOfSelectedItem];
    return i >= 0 && (NSUInteger)i < [imageDrives count] ? [imageDrives objectAtIndex:i] : nil;
}

- (LMChoice *)imageChoice:(NSArray *)titles selected:(NSUInteger)index
{
    LMChoice *choice = [[[LMChoice alloc] initWithFrame:NSMakeRect(0,0,260,LMSizeControl)] autorelease];
    // addItemsWithTitles: drops a repeated title, and two sticks can be alike.
    for (NSString *title in titles) {
        NSString *label = title;
        for (int n = 2; [choice indexOfItemWithTitle:label] >= 0; n++) label = [title stringByAppendingFormat:@" (%d)",n];
        [choice addItemWithTitle:label];
    }
    [choice selectItemAtIndex:index];
    return choice;
}

// --- Open ---

- (void)openDiskImageWorker:(NSString *)path
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *failure = nil, *folder = openDiskImage(path,NULL,&failure);
    [self performSelectorOnMainThread:@selector(diskImageOpened:) withObject:[NSDictionary dictionaryWithObjectsAndKeys:
        path,@"path",folder ?: @"",@"folder",failure ?: @"",@"failure",nil] waitUntilDone:NO];
    [pool drain];
}

- (void)openDiskImageAtPath:(NSString *)path
{
    if (openingImage) return;
    if (driveRoot(path)) { [self showStatus:@"Copy this image to your computer to open it"]; return; }
    openingImage = YES;
    [self showStatus:[NSString stringWithFormat:@"Opening %@…",[path lastPathComponent]]];
    [NSThread detachNewThreadSelector:@selector(openDiskImageWorker:) toTarget:self withObject:path];
}

- (void)diskImageOpened:(NSDictionary *)result
{
    openingImage = NO;
    NSString *path = [result objectForKey:@"path"], *folder = [result objectForKey:@"folder"];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesImage: opened %@ at %@ %@",path,folder,[result objectForKey:@"failure"]);
    if (![folder length]) { [self showStatus:[result objectForKey:@"failure"]]; return; }
    LMRecentRecord(path,@"Files");
    [self checkDrives:nil];
    if ([self window] && !LMWindowHasActiveSheet([self window])) [self navigate:folder record:YES];
}

- (void)openSelectedImage:(id)sender
{
    (void)sender;
    NSString *image = [self selectedDiskImage];
    if (image) [self openDiskImageAtPath:image];
}

// Enter opens an image here unless the user gave images to another app.
- (BOOL)opensDiskImage:(FSNode *)node
{
    if (!installedSession() || ![node isDiskImage]) return NO;
    NSString *type = filesContentTypeForNode(node), *owner = nil;
    if ([type length]) filesHandlersForContentType(type,&owner,NULL);
    return ![owner length] || [owner isEqual:@"org.lumenstep.files.desktop"];
}

// --- Write ---

- (void)writeSelectedImage:(id)sender
{
    (void)sender;
    NSString *image = [self writableDiskImage];
    if (image) [self findDrivesFor:image then:@selector(presentWriteImage:)];
}

- (void)presentWriteImage:(NSDictionary *)found
{
    findingDrives = NO;
    if (![self canPresentImageSheet]) return;
    NSString *image = [found objectForKey:@"path"], *name = [image lastPathComponent];
    FilesInstaller *installer = [found objectForKey:@"installer"];
    NSMutableArray *usable = [NSMutableArray array], *refused = [NSMutableArray array];
    for (FilesDrive *drive in [found objectForKey:@"drives"]) {
        NSString *why = [drive refusalForImage:image installer:installer];
        if (!why) [usable addObject:drive]; else if (![refused containsObject:why]) [refused addObject:why];
    }
    NSString *reasons = [refused componentsJoinedByString:@"\n"];
    if (![usable count]) {
        NSString *message = [found objectForKey:@"failure"];
        if (!message) message = [@"Connect a USB drive or insert a blank disc, then choose Write Image to Drive again."
            stringByAppendingString:[refused count] ? [@"\n\n" stringByAppendingString:reasons] : @""];
        [LMReview presentIn:[self window] header:[self reviewHeaderHeight] title:@"No drive to write to"
            explanation:message confirm:nil target:nil action:NULL];
        return;
    }
    struct stat st;
    unsigned long long size = stat([image fileSystemRepresentation],&st) ? 0 : st.st_size;
    NSString *message = [NSString stringWithFormat:@"The image takes %@. You can check what will be erased before anything is written.%@%@",
        diskSize(installer ? installer->needs : size),[refused count] ? @"\n\n" : @"",reasons];
    LMFormSheet *sheet = [LMFormSheet presentFormIn:[self window] header:[self reviewHeaderHeight]
        title:[NSString stringWithFormat:@"Write “%@” to a drive",name] explanation:message
        confirm:@"Continue" target:self action:@selector(writeImageChosen:)];
    if (!sheet) return;
    imageSheet = sheet;
    imagePath = [image copy];
    imageInstaller = [installer retain];
    imageDrives = [usable copy];
    imageDriveChoice = [self imageChoice:[usable valueForKey:@"label"] selected:0];
    [sheet addControl:@"drive" label:@"Write to" control:imageDriveChoice help:nil];
    [[self window] makeFirstResponder:imageDriveChoice];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesImage: write sheet %@",[[usable valueForKey:@"label"] componentsJoinedByString:@" | "]);
    [[[self window] contentView] setNeedsDisplay:YES];
}

- (void)writeImageChosen:(LMFormSheet *)sheet
{
    FilesDrive *drive = [[[self chosenImageDrive] retain] autorelease];
    FilesInstaller *installer = [[imageInstaller retain] autorelease];
    NSString *image = [[imagePath retain] autorelease], *name = [image lastPathComponent];
    [self clearImageSheet];
    if (![sheet confirmed] || !drive) return;
    [reviewedImage release];
    // Both ends are fixed here. The review and the job use this same item.
    reviewedImage = [[FilesTransfer writeImage:image toDrive:drive installer:installer] retain];
    BOOL erases = !drive->blank;
    NSMutableString *message = [NSMutableString string];
    if (!erases) [message appendFormat:@"The blank %@ will be filled with this image.",drive->media];
    else if ([drive->volumes count])
        [message appendFormat:@"Everything on %@ will be lost, including “%@”. This can’t be undone.",
            drive->optical ? @"the disc" : @"this drive",[drive->volumes componentsJoinedByString:@"”, “"]];
    else [message appendFormat:@"Everything on %@ will be lost. This can’t be undone.",drive->optical ? @"the disc" : @"this drive"];
    [message appendFormat:@"\n\nDrive\n%@\n%@\n\nImage\n%@",[drive label],drive->device,image];
    FilesImageTraits traits = imageTraitsAtPath(image);
    if (reviewedImage->installer)
        [message appendString:@"\n\nThis is a Windows installer. Its files are set up so that a PC can start from the drive. "
            "PCs without UEFI, mostly from before 2012, can’t."];
    else if (!drive->optical && traits.disc && !traits.startsFromDrive)
        [message appendString:@"\n\nThis image is made for a disc. A computer may not start from it on a USB drive."];
    if (!drive->optical && !reviewedImage->installer) [message appendString:@"\n\nYou may be asked for your password."];
    LMReview *review = [LMReview presentIn:[self window] header:[self reviewHeaderHeight]
        title:erases ? [NSString stringWithFormat:@"Erase “%@” and write “%@”?",drive->title,name]
            : [NSString stringWithFormat:@"Write “%@” to the disc?",name]
        explanation:message confirm:erases ? @"Erase and Write" : @"Write Disc" target:self action:@selector(writeImageReviewed:)];
    if (!erases) [review setConstructive:YES];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesImage: review %@",drive->device);
}

- (void)writeImageReviewed:(LMReview *)review
{
    FilesTransfer *item = [reviewedImage autorelease];
    reviewedImage = nil;
    if (![review confirmed] || !item) return;
    if ([item->drive holds:[self currentPath]]) [self navigate:NSHomeDirectory() record:YES];
    [self startBatch:[NSArray arrayWithObject:item] name:@"Write Image" history:0];
}

// --- Create ---

- (void)createDiskImage:(id)sender
{
    (void)sender;
    [self findDrivesFor:[self currentPath] then:@selector(presentCreateImage:)];
}
- (void)createContextDiskImage:(id)sender
{
    (void)sender;
    [self findDrivesFor:contextTargetPath then:@selector(presentCreateImage:)];
}

- (NSString *)imageNameFor:(FilesDrive *)drive
{
    NSString *stem = [drive->volumes count] == 1 ? [drive->volumes firstObject] : drive->title;
    stem = [[stem stringByReplacingOccurrencesOfString:@"/" withString:@"-"] stringByTrimmingCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:@". "]];
    return [([stem length] ? stem : @"Drive") stringByAppendingPathExtension:drive->optical ? @"iso" : @"img"];
}

- (NSString *)chosenImageFolder
{
    NSInteger i = [imageFolderChoice indexOfSelectedItem];
    return i >= 0 && (NSUInteger)i < [imageFolders count] ? [imageFolders objectAtIndex:i] : nil;
}

- (void)offerImageName
{
    FilesDrive *drive = [self chosenImageDrive];
    NSString *folder = [self chosenImageFolder];
    if (!drive || !folder) return;
    NSString *name = [uniqueDestinationPath(folder,[self imageNameFor:drive]) lastPathComponent];
    [imageSheet setString:name forKey:@"name"];
    [imageSheet revalidateKey:@"name"];
}
- (void)imageDriveChanged:(id)sender { (void)sender; [self offerImageName]; }
- (void)imageFolderChanged:(id)sender { (void)sender; [imageSheet revalidateKey:@"name"]; }

- (NSString *)imageFormErrorForKey:(NSString *)key value:(NSString *)value
{
    FilesDrive *drive = [self chosenImageDrive];
    NSString *folder = [self chosenImageFolder];
    if (![key isEqual:@"name"] || !drive) return nil;
    NSString *name = [value ?: @"" stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *extension = drive->optical ? @"iso" : @"img";
    if ([name rangeOfString:@"/"].location != NSNotFound) return @"A name can’t include slashes.";
    if (![[[name pathExtension] lowercaseString] isEqual:extension] || ![[name stringByDeletingPathExtension] length])
        return [NSString stringWithFormat:@"Enter a name that ends in .%@.",extension];
    if (!folder || ![self isWritableExtractionDirectory:folder]) return @"Files can’t be saved in that folder.";
    if ([drive holds:folder]) return @"Save the image somewhere other than the drive it is made from.";
    struct statfs space;
    if (!statfs([folder fileSystemRepresentation],&space)) {
        unsigned long long available = (unsigned long long)space.f_bavail * space.f_bsize;
        if (available < drive->size)
            return [NSString stringWithFormat:@"The image needs %@ and this folder has %@ available.",diskSize(drive->size),diskSize(available)];
        if (space.f_type == 0x4d44 && drive->size >= 1ULL << 32) return @"That folder’s drive can’t hold files over 4 GB.";
    }
    if (fileStamp([folder stringByAppendingPathComponent:name],YES))
        return [NSString stringWithFormat:@"“%@” already exists in %@.",name,[self favoriteName:folder]];
    return nil;
}

- (void)presentCreateImage:(NSDictionary *)found
{
    findingDrives = NO;
    if (![self canPresentImageSheet]) return;
    NSMutableArray *usable = [NSMutableArray array], *refused = [NSMutableArray array];
    NSUInteger preferred = 0;
    for (FilesDrive *drive in [found objectForKey:@"drives"]) {
        NSString *why = [drive refusalAsSource];
        if (why) { [refused addObject:why]; continue; }
        if ([drive holds:[found objectForKey:@"path"]]) preferred = [usable count];
        [usable addObject:drive];
    }
    NSString *reasons = [refused componentsJoinedByString:@"\n"];
    if (![usable count]) {
        NSString *message = [found objectForKey:@"failure"];
        if (!message) message = [@"Connect a USB drive or insert a disc, then choose Create Disk Image again."
            stringByAppendingString:[refused count] ? [@"\n\n" stringByAppendingString:reasons] : @""];
        [LMReview presentIn:[self window] header:[self reviewHeaderHeight] title:@"No drive to make an image of"
            explanation:message confirm:nil target:nil action:NULL];
        return;
    }
    NSArray *folders = nil;
    NSArray *labels = [self writableDestinationLabelsWithPreferred:nil preferredNote:nil outPaths:&folders];
    if (![folders count]) { [self showStatus:@"No writable folder is available"]; return; }
    LMFormSheet *sheet = [LMFormSheet presentFormIn:[self window] header:[self reviewHeaderHeight]
        title:@"Create a disk image" explanation:[@"The image is an exact copy of the whole drive in one file, including space that looks "
            "empty. The drive closes while it is copied, and nothing on it changes." stringByAppendingString:
            [refused count] ? [@"\n\n" stringByAppendingString:reasons] : @""]
        confirm:@"Create Image" target:self action:@selector(createImageChosen:)];
    if (!sheet) return;
    imageSheet = sheet;
    imageDrives = [usable copy];
    imageFolders = [folders copy];
    [sheet setValidator:self];
    imageDriveChoice = [self imageChoice:[usable valueForKey:@"label"] selected:preferred];
    [imageDriveChoice setTarget:self];
    [imageDriveChoice setAction:@selector(imageDriveChanged:)];
    [sheet addControl:@"drive" label:@"Drive" control:imageDriveChoice help:nil];
    [sheet addField:@"name" label:@"Image name" required:YES value:@"" help:nil remedy:@"Enter a name for the image."];
    NSUInteger folder = 0;
    while (folder + 1 < [folders count] && [[self chosenImageDrive] holds:[folders objectAtIndex:folder]]) folder++;
    imageFolderChoice = [self imageChoice:labels selected:folder];
    [imageFolderChoice setTarget:self];
    [imageFolderChoice setAction:@selector(imageFolderChanged:)];
    [sheet addControl:@"folder" label:@"Save in" control:imageFolderChoice help:nil];
    [self offerImageName];
    [sheet focusFieldForKey:@"name" selectingRange:NSMakeRange(0,[[[sheet stringForKey:@"name"] stringByDeletingPathExtension] length])];
    if (getenv("LUMEN_FILES_TEST")) NSLog(@"FilesImage: create sheet %@ as %@",[[self chosenImageDrive] label],[sheet stringForKey:@"name"]);
    [[[self window] contentView] setNeedsDisplay:YES];
}

- (void)createImageChosen:(LMFormSheet *)sheet
{
    FilesDrive *drive = [[[self chosenImageDrive] retain] autorelease];
    NSString *folder = [[[self chosenImageFolder] retain] autorelease];
    NSString *name = [[sheet stringForKey:@"name"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [self clearImageSheet];
    if (![sheet confirmed] || !drive || !folder || ![name length]) return;
    if (!drive->optical && [drive holds:[self currentPath]]) [self navigate:folder record:YES];
    [self startBatch:[NSArray arrayWithObject:[FilesTransfer imageOfDrive:drive to:[folder stringByAppendingPathComponent:name]]]
        name:@"Create Image" history:0];
}
