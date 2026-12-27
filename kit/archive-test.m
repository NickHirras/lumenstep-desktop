// SPDX-License-Identifier: LGPL-2.1-or-later
#import <Foundation/Foundation.h>
#import <LumenStep/LumenArchive.inc>
#include <assert.h>

static void writeText(NSString *path, NSString *content) {
    NSString *dir = [path stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:NULL];
    NSData *d = [content dataUsingEncoding:NSUTF8StringEncoding];
    assert([d writeToFile:path atomically:YES]);
}

static NSString *readText(NSString *path) {
    NSData *d = [NSData dataWithContentsOfFile:path];
    if (!d) return nil;
    return [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] autorelease];
}

static void buildCraftedTar(NSString *tarPath, BOOL includeSafeFile) {
    LMArchiveLocaleGuard locGuard = lmArchiveEnterUTF8Locale();
    struct archive *a = archive_write_new();
    assert(a != NULL);
    assert(archive_write_set_format_pax_restricted(a) == ARCHIVE_OK);
    assert(archive_write_add_filter_gzip(a) == ARCHIVE_OK);
    assert(archive_write_open_filename(a, [tarPath fileSystemRepresentation]) == ARCHIVE_OK);

    // 1. Zip-slip relative traversal entry
    struct archive_entry *e1 = archive_entry_new();
    archive_entry_set_pathname_utf8(e1, "../../escaped-traversal.txt");
    archive_entry_set_filetype(e1, AE_IFREG);
    archive_entry_set_perm(e1, 0644);
    const char *evil1 = "traversal";
    archive_entry_set_size(e1, (la_int64_t)strlen(evil1));
    assert(archive_write_header(a, e1) == ARCHIVE_OK);
    assert(archive_write_data(a, evil1, strlen(evil1)) == (la_ssize_t)strlen(evil1));
    archive_entry_free(e1);

    // 2. Leading-slash absolute path entry
    struct archive_entry *e2 = archive_entry_new();
    archive_entry_set_pathname_utf8(e2, "/tmp/lumen-archive-abs-escape.txt");
    archive_entry_set_filetype(e2, AE_IFREG);
    archive_entry_set_perm(e2, 0644);
    const char *evil2 = "absolute";
    archive_entry_set_size(e2, (la_int64_t)strlen(evil2));
    assert(archive_write_header(a, e2) == ARCHIVE_OK);
    assert(archive_write_data(a, evil2, strlen(evil2)) == (la_ssize_t)strlen(evil2));
    archive_entry_free(e2);

    // 3. Symlink entry pointing outside
    struct archive_entry *e3 = archive_entry_new();
    archive_entry_set_pathname_utf8(e3, "link_out");
    archive_entry_set_filetype(e3, AE_IFLNK);
    archive_entry_set_perm(e3, 0777);
    archive_entry_set_symlink_utf8(e3, "/etc/passwd");
    archive_entry_set_size(e3, 0);
    assert(archive_write_header(a, e3) == ARCHIVE_OK);
    archive_entry_free(e3);

    if (includeSafeFile) {
        // 4. Implicit deep path with no directory header + __MACOSX wrapper noise
        struct archive_entry *em = archive_entry_new();
        archive_entry_set_pathname_utf8(em, "__MACOSX/._Note.md");
        archive_entry_set_filetype(em, AE_IFREG);
        archive_entry_set_perm(em, 0644);
        archive_entry_set_size(em, 2);
        assert(archive_write_header(a, em) == ARCHIVE_OK);
        assert(archive_write_data(a, "xx", 2) == 2);
        archive_entry_free(em);

        struct archive_entry *e4 = archive_entry_new();
        archive_entry_set_pathname_utf8(e4, "./Chapters/Intro/Résumé — 2026.md");
        archive_entry_set_filetype(e4, AE_IFREG);
        archive_entry_set_perm(e4, 04444); // read-only + setuid bit to test sanitization
        const char *good = "# Safe chapter\n";
        archive_entry_set_size(e4, (la_int64_t)strlen(good));
        assert(archive_write_header(a, e4) == ARCHIVE_OK);
        assert(archive_write_data(a, good, strlen(good)) == (la_ssize_t)strlen(good));
        archive_entry_free(e4);
    }

    assert(archive_write_close(a) == ARCHIVE_OK);
    archive_write_free(a);
    lmArchiveLeaveUTF8Locale(locGuard);
}

static void buildRawGzip(NSString *gzPath, NSString *payload) {
    struct archive *a = archive_write_new();
    assert(a != NULL);
    assert(archive_write_set_format_raw(a) == ARCHIVE_OK);
    assert(archive_write_add_filter_gzip(a) == ARCHIVE_OK);
    assert(archive_write_open_filename(a, [gzPath fileSystemRepresentation]) == ARCHIVE_OK);
    struct archive_entry *e = archive_entry_new();
    archive_entry_set_filetype(e, AE_IFREG);
    NSData *d = [payload dataUsingEncoding:NSUTF8StringEncoding];
    archive_entry_set_size(e, (la_int64_t)[d length]);
    assert(archive_write_header(a, e) == ARCHIVE_OK);
    assert(archive_write_data(a, [d bytes], [d length]) == (la_ssize_t)[d length]);
    archive_entry_free(e);
    assert(archive_write_close(a) == ARCHIVE_OK);
    archive_write_free(a);
}

static void addEntry(struct archive *a, const char *name, const char *link) {
    struct archive_entry *e = archive_entry_new();
    archive_entry_set_pathname_utf8(e, name);
    archive_entry_set_filetype(e, AE_IFREG);
    archive_entry_set_perm(e, 0644);
    archive_entry_set_size(e, 0);
    if (link) archive_entry_set_hardlink_utf8(e, link);
    assert(archive_write_header(a, e) == ARCHIVE_OK);
    archive_entry_free(e);
}
static struct archive *newTar(NSString *path) {
    struct archive *a = archive_write_new();
    assert(archive_write_set_format_pax_restricted(a) == ARCHIVE_OK);
    assert(archive_write_open_filename(a, [path fileSystemRepresentation]) == ARCHIVE_OK);
    return a;
}

// Archives nobody packed by hand: links that name each other, a name of
// thousands of folders, and one folder that holds everything.
static void hostileAndHuge(NSString *work) {
    LMArchiveLocaleGuard guard = lmArchiveEnterUTF8Locale();
    NSString *path = [work stringByAppendingPathComponent:@"loop.tar"], *error = nil;
    struct archive *a = newTar(path);
    addEntry(a, "one", "two");
    addEntry(a, "two", "one");
    size_t deep = 20000;
    char *name = malloc(deep * 2 + 2);
    for (size_t i = 0; i < deep; i++) memcpy(name + i * 2, "d/", 2);
    strcpy(name + deep * 2, "f");
    addEntry(a, name, NULL);
    free(name);
    archive_write_free(a);
    LMArchiveIndex *index = [LMArchiveIndex indexForArchiveAtPath:path error:&error];
    assert(index && [index fileCount] == 2 && [index folderCount] == 0 && [index skippedUnsafeCount] == 1);
    assert(![index dataForEntryAtInnerPath:@"one" maxBytes:1024 error:&error] && [error length]);

    enum { Many = 40000 };
    path = [work stringByAppendingPathComponent:@"camera.tar"];
    a = newTar(path);
    for (int i = 0; i < Many; i++) {
        char photo[64];
        snprintf(photo, sizeof photo, "Camera/IMG_%06d.jpg", i);
        addEntry(a, photo, NULL);
        snprintf(photo, sizeof photo, "__MACOSX/Camera/._IMG_%06d.jpg", i);
        addEntry(a, photo, NULL);
    }
    archive_write_free(a);
    lmArchiveLeaveUTF8Locale(guard);
    NSDate *start = [NSDate date];
    index = [LMArchiveIndex indexForArchiveAtPath:path error:&error];
    NSTimeInterval took = -[start timeIntervalSinceNow];
    printf("%d photos and their Mac companions listed in %.1f s\n", Many, took);
    assert([index fileCount] == Many && [index folderCount] == 1);
    assert([[index entriesInDirectory:@"Camera" includeHidden:YES] count] == Many);
    assert([[index topLevelPayloadEntries] count] == 1);
    assert(took < 15);
}

static unsigned long progressTicks = 0;
static void trackProgress(unsigned long long ce, unsigned long long te,
                          unsigned long long cb, unsigned long long tb, void *ctx) {
    (void)ce; (void)te; (void)cb; (void)tb; (void)ctx;
    progressTicks++;
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSFileManager *fm = [NSFileManager defaultManager];

    // 1. Filename, compound extension, stem & virtual path helpers
    assert(LMArchiveFormatForFilename(@"Photos.ZIP") == LMArchiveFormatZIP);
    assert(LMArchiveFormatForFilename(@"release-1.4.tar.gz") == LMArchiveFormatTarGz);
    assert(LMArchiveFormatForFilename(@"release-1.4.tgz") == LMArchiveFormatTarGz);
    assert(LMArchiveFormatForFilename(@"bundle.tar.xz") == LMArchiveFormatTarXz);
    assert(LMArchiveFormatForFilename(@"fast.tar.zst") == LMArchiveFormatTarZst);
    assert(LMArchiveFormatForFilename(@"backup.7z") == LMArchiveFormat7z);
    assert(LMArchiveFormatForFilename(@"legacy.rar") == LMArchiveFormatRAR);
    assert(LMArchiveFormatForFilename(@"notes.txt.gz") == LMArchiveFormatGzipStream);
    assert(!LMArchiveIsFilename(@"Report.pdf"));
    assert(!LMArchiveIsFilename(@"Document.odt"));

    assert([LMArchiveStemForFilename(@"release-1.4.tar.gz") isEqualToString:@"release-1.4"]);
    assert([LMArchiveStemForFilename(@"Archive.zip") isEqualToString:@"Archive"]);
    assert([LMArchiveStemForFilename(@"notes.txt.gz") isEqualToString:@"notes.txt"]);
    assert([LMArchiveApplyFormatToFilename(@"release-1.4.zip", LMArchiveFormatTarGz)
            isEqualToString:@"release-1.4.tar.gz"]);
    assert([LMArchiveApplyFormatToFilename(@"My Backup", LMArchiveFormat7z)
            isEqualToString:@"My Backup.7z"]);

    NSString *vroot = LMArchiveVirtualRootPath(@"/tmp/Studio/Photos.zip");
    NSString *vsub = LMArchiveVirtualPath(@"/tmp/Studio/Photos.zip", @"Day 1/Beach.png");
    NSString *parsedArc = nil, *parsedInner = nil;
    assert(LMArchiveParseVirtualPath(vroot, &parsedArc, &parsedInner));
    assert([parsedArc isEqualToString:@"/tmp/Studio/Photos.zip"]);
    assert([parsedInner isEqualToString:@""]);
    assert(LMArchiveParseVirtualPath(vsub, &parsedArc, &parsedInner));
    assert([parsedArc isEqualToString:@"/tmp/Studio/Photos.zip"]);
    assert([parsedInner isEqualToString:@"Day 1/Beach.png"]);
    assert(!LMArchiveIsVirtualPath(@"/tmp/Studio/Photos.zip/.lumen-archive/../escape"));

    // Workspace for round-trip tests
    NSString *work = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [@"lumen-archive-test-" stringByAppendingString:[[NSUUID UUID] UUIDString]]];
    assert([fm createDirectoryAtPath:work withIntermediateDirectories:YES attributes:nil error:NULL]);

    NSString *srcFolder = [work stringByAppendingPathComponent:@"Fieldwork"];
    writeText([srcFolder stringByAppendingPathComponent:@"Overview.md"], @"# North Shore\nTwo species observed.\n");
    writeText([srcFolder stringByAppendingPathComponent:@"Data/Café Readings.csv"], @"day,count\n1,14\n2,19\n");
    writeText([srcFolder stringByAppendingPathComponent:@".gitignore"], @"*.tmp\n");
    NSString *emptySub = [srcFolder stringByAppendingPathComponent:@"EmptyNotes"];
    assert([fm createDirectoryAtPath:emptySub withIntermediateDirectories:YES attributes:nil error:NULL]);
    NSString *looseFile = [work stringByAppendingPathComponent:@"Checklist.txt"];
    writeText(looseFile, @"1. Tripod\n2. Notebook\n");

    // 2. Round-trip multi-format archive creation + smart single-root extraction
    LMArchiveFormat formats[] = {
        LMArchiveFormatZIP,
        LMArchiveFormatTarGz,
        LMArchiveFormatTarXz,
        LMArchiveFormatTarZst,
        LMArchiveFormat7z
    };
    size_t i;
    for (i = 0; i < sizeof(formats) / sizeof(formats[0]); i++) {
        LMArchiveFormat fmt = formats[i];
        NSString *arcName = [NSString stringWithFormat:@"single-%lu.%@", (unsigned long)i, LMArchiveExtensionForFormat(fmt)];
        NSString *arcPath = [work stringByAppendingPathComponent:arcName];
        BOOL collision = NO;
        progressTicks = 0;
        NSString *err = LMArchiveCreate([NSArray arrayWithObject:srcFolder], arcPath, fmt, NULL, trackProgress, NULL, &collision);
        assert(err == nil && !collision);
        assert(progressTicks > 0);

        NSString *idxErr = nil;
        LMArchiveIndex *idx = [LMArchiveIndex indexForArchiveAtPath:arcPath error:&idxErr];
        assert(idx != nil && idxErr == nil);
        assert([[idx topLevelPayloadEntries] count] == 1);
        LMArchiveEntry *top = [[idx topLevelPayloadEntries] objectAtIndex:0];
        assert([[top name] isEqualToString:@"Fieldwork"] && [top isDirectory]);
        assert([[idx entriesInDirectory:@"Fieldwork" includeHidden:NO] count] == 3); // Overview.md, Data, EmptyNotes
        assert([[idx entriesInDirectory:@"Fieldwork" includeHidden:YES] count] == 4); // + .gitignore

        NSData *previewData = [idx dataForEntryAtInnerPath:@"Fieldwork/Data/Café Readings.csv" maxBytes:4096 error:&idxErr];
        assert(previewData != nil && idxErr == nil);
        NSString *previewStr = [[[NSString alloc] initWithData:previewData encoding:NSUTF8StringEncoding] autorelease];
        assert([previewStr isEqualToString:@"day,count\n1,14\n2,19\n"]);

        // Smart extraction of single root folder -> directly <dest>/Fieldwork (no double Fieldwork/Fieldwork!)
        NSString *outDir = [work stringByAppendingPathComponent:[NSString stringWithFormat:@"out-%lu", (unsigned long)i]];
        assert([fm createDirectoryAtPath:outDir withIntermediateDirectories:YES attributes:nil error:NULL]);
        LMArchiveExtractResult ex = LMArchiveExtractAll(arcPath, outDir, nil, NULL, trackProgress, NULL);
        assert(ex.ok && !ex.collision);
        assert([ex.publishedPath isEqualToString:[outDir stringByAppendingPathComponent:@"Fieldwork"]]);
        assert([readText([ex.publishedPath stringByAppendingPathComponent:@"Overview.md"])
                isEqualToString:@"# North Shore\nTwo species observed.\n"]);
        assert([readText([ex.publishedPath stringByAppendingPathComponent:@"Data/Café Readings.csv"])
                isEqualToString:@"day,count\n1,14\n2,19\n"]);
        assert([readText([ex.publishedPath stringByAppendingPathComponent:@".gitignore"])
                isEqualToString:@"*.tmp\n"]);
        BOOL isDir = NO;
        assert([fm fileExistsAtPath:[ex.publishedPath stringByAppendingPathComponent:@"EmptyNotes"] isDirectory:&isDir] && isDir);

        // Collision check: extracting again into same outDir reports collision without overwriting!
        writeText([ex.publishedPath stringByAppendingPathComponent:@"Overview.md"], @"EDITED LOCALLY");
        LMArchiveExtractResult collideEx = LMArchiveExtractAll(arcPath, outDir, nil, NULL, NULL, NULL);
        assert(!collideEx.ok && collideEx.collision);
        assert([readText([ex.publishedPath stringByAppendingPathComponent:@"Overview.md"]) isEqualToString:@"EDITED LOCALLY"]);

        // Keep Both explicitTargetPath extracts cleanly beside the edited original
        NSString *keepBothPath = [outDir stringByAppendingPathComponent:@"Fieldwork (2)"];
        LMArchiveExtractResult bothEx = LMArchiveExtractAll(arcPath, outDir, keepBothPath, NULL, NULL, NULL);
        assert(bothEx.ok && [bothEx.publishedPath isEqualToString:keepBothPath]);
        assert([readText([keepBothPath stringByAppendingPathComponent:@"Overview.md"])
                isEqualToString:@"# North Shore\nTwo species observed.\n"]);
    }

    // 3. Multi-root archive wraps automatically inside <ArchiveStem>/ (no tarbomb!)
    NSString *multiZip = [work stringByAppendingPathComponent:@"Summer Bundle.zip"];
    NSString *mErr = LMArchiveCreate([NSArray arrayWithObjects:srcFolder, looseFile, nil],
                                     multiZip, LMArchiveFormatZIP, NULL, NULL, NULL, NULL);
    assert(mErr == nil);
    NSString *multiOut = [work stringByAppendingPathComponent:@"multi-out"];
    assert([fm createDirectoryAtPath:multiOut withIntermediateDirectories:YES attributes:nil error:NULL]);
    LMArchiveExtractResult multiEx = LMArchiveExtractAll(multiZip, multiOut, nil, NULL, NULL, NULL);
    assert(multiEx.ok);
    assert([multiEx.publishedPath isEqualToString:[multiOut stringByAppendingPathComponent:@"Summer Bundle"]]);
    assert([readText([multiEx.publishedPath stringByAppendingPathComponent:@"Checklist.txt"])
            isEqualToString:@"1. Tripod\n2. Notebook\n"]);
    assert([readText([multiEx.publishedPath stringByAppendingPathComponent:@"Fieldwork/Overview.md"])
            isEqualToString:@"# North Shore\nTwo species observed.\n"]);

    // 4. Selective subtree extraction (dragging a nested file or subfolder out of an archive)
    NSString *subOut = [work stringByAppendingPathComponent:@"selective-out"];
    assert([fm createDirectoryAtPath:subOut withIntermediateDirectories:YES attributes:nil error:NULL]);
    LMArchiveExtractResult selFile = LMArchiveExtractSubtree(
        multiZip, @"Fieldwork/Data/Café Readings.csv",
        [subOut stringByAppendingPathComponent:@"Café Readings.csv"], NULL, NULL, NULL);
    assert(selFile.ok);
    assert([readText(selFile.publishedPath) isEqualToString:@"day,count\n1,14\n2,19\n"]);

    LMArchiveExtractResult selFolder = LMArchiveExtractSubtree(
        multiZip, @"Fieldwork/Data",
        [subOut stringByAppendingPathComponent:@"Data"], NULL, NULL, NULL);
    assert(selFolder.ok);
    assert([readText([selFolder.publishedPath stringByAppendingPathComponent:@"Café Readings.csv"])
            isEqualToString:@"day,count\n1,14\n2,19\n"]);

    // 5. Security: zip-slip traversal, leading slash, symlink, setuid sanitization & synthesized folders
    NSString *craftedTar = [work stringByAppendingPathComponent:@"crafted.tar.gz"];
    buildCraftedTar(craftedTar, YES);
    NSString *cErr = nil;
    LMArchiveIndex *cIdx = [LMArchiveIndex indexForArchiveAtPath:craftedTar error:&cErr];
    assert(cIdx != nil && cErr == nil);
    assert([cIdx skippedUnsafeCount] == 3);
    // __MACOSX wrapper filtered out; implicit Chapters/Intro folders synthesized!
    assert([[cIdx topLevelPayloadEntries] count] == 1);
    assert([[[[cIdx topLevelPayloadEntries] objectAtIndex:0] name] isEqualToString:@"Chapters"]);
    assert([cIdx entryForInnerPath:@"Chapters/Intro"] != nil && [[cIdx entryForInnerPath:@"Chapters/Intro"] isDirectory]);

    NSString *secOut = [work stringByAppendingPathComponent:@"sec-out"];
    assert([fm createDirectoryAtPath:secOut withIntermediateDirectories:YES attributes:nil error:NULL]);
    LMArchiveExtractResult secEx = LMArchiveExtractAll(craftedTar, secOut, nil, NULL, NULL, NULL);
    assert(secEx.ok);
    assert(![fm fileExistsAtPath:[work stringByAppendingPathComponent:@"escaped-traversal.txt"]]);
    assert(![fm fileExistsAtPath:@"/tmp/lumen-archive-abs-escape.txt"]);
    NSString *safeLeaf = [secOut stringByAppendingPathComponent:@"Chapters/Intro/Résumé — 2026.md"];
    assert([readText(safeLeaf) isEqualToString:@"# Safe chapter\n"]);
    struct stat leafSt;
    assert(lstat([safeLeaf fileSystemRepresentation], &leafSt) == 0);
    assert((leafSt.st_mode & 07000) == 0); // setuid stripped
    assert((leafSt.st_mode & 0600) == 0600); // owner rw guaranteed

    // Pure-unsafe archive fails cleanly with zero leftover files
    NSString *pureEvilTar = [work stringByAppendingPathComponent:@"evil-only.tar.gz"];
    buildCraftedTar(pureEvilTar, NO);
    NSString *evilOut = [work stringByAppendingPathComponent:@"evil-out"];
    assert([fm createDirectoryAtPath:evilOut withIntermediateDirectories:YES attributes:nil error:NULL]);
    LMArchiveExtractResult evilEx = LMArchiveExtractAll(pureEvilTar, evilOut, nil, NULL, NULL, NULL);
    assert(!evilEx.ok && [evilEx.errorMessage length] > 0);
    assert([[fm contentsOfDirectoryAtPath:evilOut error:NULL] count] == 0);

    // 6. Single-file raw .gz stream browsing & extraction + corrupt archive rejection
    NSString *rawGz = [work stringByAppendingPathComponent:@"Field Log.txt.gz"];
    buildRawGzip(rawGz, @"Harbour tide 1.4m\n");
    LMArchiveIndex *gzIdx = [LMArchiveIndex indexForArchiveAtPath:rawGz error:&cErr];
    assert(gzIdx != nil && [[gzIdx topLevelPayloadEntries] count] == 1);
    assert([[[[gzIdx topLevelPayloadEntries] objectAtIndex:0] name] isEqualToString:@"Field Log.txt"]);
    NSString *gzOut = [work stringByAppendingPathComponent:@"gz-out"];
    assert([fm createDirectoryAtPath:gzOut withIntermediateDirectories:YES attributes:nil error:NULL]);
    LMArchiveExtractResult gzEx = LMArchiveExtractAll(rawGz, gzOut, nil, NULL, NULL, NULL);
    assert(gzEx.ok && [readText([gzOut stringByAppendingPathComponent:@"Field Log.txt"]) isEqualToString:@"Harbour tide 1.4m\n"]);

    NSString *corruptZip = [work stringByAppendingPathComponent:@"broken.zip"];
    writeText(corruptZip, @"PK\x03\x04not-a-valid-zip-central-directory");
    NSString *badErr = nil;
    assert([LMArchiveIndex indexForArchiveAtPath:corruptZip error:&badErr] == nil);
    assert([badErr length] > 0);

    NSString *corruptGz = [work stringByAppendingPathComponent:@"broken.txt.gz"];
    writeText(corruptGz, @"plain uncompressed bytes pretending to be gzip");
    badErr = nil;
    assert([LMArchiveIndex indexForArchiveAtPath:corruptGz error:&badErr] == nil);
    assert([badErr length] > 0);

    // 7. Cancellation leaves zero partial archives
    volatile int cancelNow = 1;
    NSString *canceledZip = [work stringByAppendingPathComponent:@"canceled.zip"];
    NSString *canErr = LMArchiveCreate([NSArray arrayWithObject:srcFolder], canceledZip,
                                       LMArchiveFormatZIP, &cancelNow, NULL, NULL, NULL);
    assert([canErr isEqualToString:@"Canceled"]);
    assert(![fm fileExistsAtPath:canceledZip]);

    hostileAndHuge(work);

    [fm removeItemAtPath:work error:NULL];
    printf("LumenKit archive indexing, multi-format creation, smart extraction and security passed\n");
    [pool drain];
    return 0;
}
