// SPDX-License-Identifier: GPL-2.0-or-later
// Automated unit & safety tests for Lumen Camera (EXIF, non-destructive import,
// SHA-256 deduplication, collision safety, libgphoto2 no-hardware guard, opt-in webcam).
#import <AppKit/AppKit.h>
#import "LCModels.h"
#import "LCDigitalCamera.h"
#import "LCWebcam.h"
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>

static int gFailures = 0;
@interface FixtureCamera : LCDigitalCamera {
@public NSData *payload;
    BOOL cancelTransfer;
}
@end
@implementation FixtureCamera
- (NSData *)originalDataForFile:(LCDigitalCameraFile *)file {
    if (cancelTransfer) [[NSThread currentThread] cancel];
    return payload;
}
@end

@interface CancellationProbe : NSObject {
@public LCImportEngine *engine;
    NSArray *photos;
    LCImportResult *outcome;
}
@end
@implementation CancellationProbe
- (void)run:(id)sender {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    outcome = [[engine importItems:photos] retain];
    [pool drain];
}
- (void)dealloc { [outcome release]; [super dealloc]; }
@end


#define EXPECT(cond, fmt, ...) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: " fmt "\n", __FILE__, __LINE__, ##__VA_ARGS__); \
        gFailures++; \
    } else { \
        printf("PASS: " fmt "\n", ##__VA_ARGS__); \
    } \
} while (0)

// A webcam whose device has gone: reading it gives nothing.
@interface UnpluggedWebcam : LCWebcamController
@end
@implementation UnpluggedWebcam
- (id)init {
    if ((self = [super init])) {
        deviceFd = open("/dev/null", O_RDWR);
        frameWidth = 4; frameHeight = 4; active = YES;
    }
    return self;
}
@end

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    if (argc < 2) {
        fprintf(stderr, "Usage: lumen-camera-tests <dcim-card-dir>\n");
        return 2;
    }

    // Ensure no host hardware access in tests
    setenv("LUMEN_CAMERA_NO_HARDWARE", "1", 1);

    NSString *cardDir = [NSString stringWithUTF8String:argv[1]];
    NSString *destDir = @"/tmp/lumen-camera-test-imports";
    NSString *dataDir = @"/tmp/lumen-camera-test-data";
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm removeItemAtPath:destDir error:NULL];
    [fm removeItemAtPath:dataDir error:NULL];

    // 1. Scan DCIM removable card fixture & verify real libexif metadata
    LCPhotoSource *card = [[[LCPhotoSource alloc] initFolderSourceNamed:@"EOS_DIGITAL"
                                                                   path:cardDir
                                                                   kind:LCSourceKindFolder] autorelease];
    NSUInteger count = [card reloadItems];
    EXPECT(count == 6, "Scanned 6 DCIM fixture photos (got %lu)", (unsigned long)count);

    LCPhotoItem *first = [[card items] objectAtIndex:0];
    EXPECT([[first filename] isEqualToString:@"IMG_0412.JPG"], "First photo is IMG_0412.JPG");
    EXPECT([[first cameraMake] isEqualToString:@"Fujifilm"] && [[first cameraModel] isEqualToString:@"X-T5"],
           "Parsed real libexif Make/Model: %s", [[first cameraDisplayName] UTF8String]);
    EXPECT([[first lensModel] isEqualToString:@"XF 23mm f/1.4 R LM WR"],
           "Parsed real libexif LensModel: %s", [[first lensModel] UTF8String]);
    EXPECT([[first isoSpeed] isEqualToString:@"ISO 125"], "Parsed real libexif ISO: %s", [[first isoSpeed] UTF8String]);
    EXPECT([[first captureDateDay] isEqualToString:@"2026-12-12"],
           "Parsed real libexif DateTimeOriginal day: %s", [[first captureDateDay] UTF8String]);
    EXPECT([first pixelWidth] == 1200 && [first pixelHeight] == 800,
           "Parsed JPEG dimensions: %ldx%ld", (long)[first pixelWidth], (long)[first pixelHeight]);
    EXPECT([[first sha256] length] == 64, "Computed 64-hex SHA-256 digest: %s...", [[first shortHash] UTF8String]);

    // Record source integrity snapshot BEFORE import
    NSMutableDictionary *origHashes = [NSMutableDictionary dictionary];
    NSMutableDictionary *origMtimes = [NSMutableDictionary dictionary];
    for (LCPhotoItem *it in [card items]) {
        struct stat st;
        stat([[it sourcePath] fileSystemRepresentation], &st);
        [origHashes setObject:LCComputeFileSHA256([it sourcePath]) forKey:[it sourcePath]];
        [origMtimes setObject:[NSNumber numberWithLongLong:(long long)st.st_mtime] forKey:[it sourcePath]];
    }

    // 2. Safe non-destructive atomic import of first 3 photos
    LCImportEngine *eng = [[[LCImportEngine alloc] initWithDestination:destDir dataDirectory:dataDir] autorelease];
    NSArray *batch1 = [[card items] subarrayWithRange:NSMakeRange(0, 3)];
    LCImportResult *res1 = [eng importItems:batch1];
    EXPECT([res1 importedCount] == 3 && [res1 failedCount] == 0 && [res1 skippedDuplicates] == 0,
           "Imported 3 photos atomically (imported=%lu skipped=%lu failed=%lu)",
           (unsigned long)[res1 importedCount],
           (unsigned long)[res1 skippedDuplicates],
           (unsigned long)[res1 failedCount]);

    // Verify date subfolder organization & exact SHA-256 match
    NSString *imp0 = [[res1 importedPaths] objectAtIndex:0];
    EXPECT([imp0 rangeOfString:@"/2026-12-12/"].location != NSNotFound,
           "Organized imported file into YYYY-MM-DD date subfolder: %s", [imp0 UTF8String]);
    EXPECT([LCComputeFileSHA256(imp0) isEqualToString:[first sha256]],
           "Imported file SHA-256 matches source exactly");

    // Verify ALL 6 originals on removable card remain 100% untouched (non-destructive)
    BOOL allUntouched = YES;
    for (NSString *srcPath in origHashes) {
        if (![fm fileExistsAtPath:srcPath]) { allUntouched = NO; break; }
        struct stat st;
        stat([srcPath fileSystemRepresentation], &st);
        if (![LCComputeFileSHA256(srcPath) isEqualToString:[origHashes objectForKey:srcPath]] ||
            (long long)st.st_mtime != [[origMtimes objectForKey:srcPath] longLongValue]) {
            allUntouched = NO;
            break;
        }
    }
    EXPECT(allUntouched, "All 6 source photos remain completely untouched (non-destructive verified)");

    // 3. Duplicate detection skips already-imported photos
    LCImportResult *res2 = [eng importItems:batch1];
    EXPECT([res2 importedCount] == 0 && [res2 skippedDuplicates] == 3,
           "Re-importing same 3 photos skipped all 3 duplicates via SHA-256");

    // 4. Collision-safe naming never overwrites a different file with the same name
    LCPhotoItem *fourth = [[card items] objectAtIndex:3]; // IMG_0415.JPG, 2026-12-13
    NSString *collisionDir = [destDir stringByAppendingPathComponent:[fourth captureDateDay]];
    [fm createDirectoryAtPath:collisionDir withIntermediateDirectories:YES attributes:nil error:NULL];
    NSString *existingFile = [collisionDir stringByAppendingPathComponent:[fourth filename]];
    [@"EXISTING-DIFFERENT-CONTENT" writeToFile:existingFile atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    NSString *existingHashBefore = LCComputeFileSHA256(existingFile);

    LCImportResult *res3 = [eng importItems:[NSArray arrayWithObject:fourth]];
    EXPECT([res3 importedCount] == 1, "Imported colliding filename safely");
    NSString *collisionSaved = [[res3 importedPaths] objectAtIndex:0];
    EXPECT([collisionSaved hasSuffix:@"IMG_0415_2.JPG"],
           "Collision renamed safely to %s", [[collisionSaved lastPathComponent] UTF8String]);
    EXPECT([LCComputeFileSHA256(existingFile) isEqualToString:existingHashBefore],
           "Pre-existing destination file was NOT overwritten");

    // 5. libgphoto2 honors no-hardware guard cleanly
    // The camera stub returns only in-memory fixture bytes. Simulate
    // disconnect, short transfer, retry, duplicate and cancellation.
    FixtureCamera *device = [[[FixtureCamera alloc] initWithName:@"Fixture" atPort:@"mock" gpCamera:NULL gpContext:NULL] autorelease];
    LCPhotoItem *fifth = [[card items] objectAtIndex:4];
    LCPhotoItem *sixth = [[card items] objectAtIndex:5];
    LCDigitalCameraFile *remote = [[[LCDigitalCameraFile alloc] initWithFilename:@"DEVICE.JPG"
        inFolder:@"/DCIM" fileSize:[sixth fileSize]] autorelease];
    LCPhotoItem *usb = [LCPhotoItem itemFromGPhotoCamera:device file:remote];
    NSArray *mixed = [NSArray arrayWithObjects:fifth,first,usb,nil];
    LCImportResult *partial = [eng importItems:mixed];
    EXPECT(partial->failedCount==1 && partial->importedCount==1 && partial->skippedDuplicates==1 &&
        [[partial->failedItems firstObject] isEqual:usb] && [[partial->details firstObject] hasPrefix:@"DEVICE.JPG"] &&
        [[partial summaryMessage] rangeOfString:@"1 failed"].length, "Partial success keeps disconnect first and counts duplicates separately");
    device->payload = [NSData dataWithBytes:"short" length:5];
    EXPECT([eng importItems:partial->failedItems]->failedCount==1,"Incomplete transfer rejected");
    device->payload = [NSData dataWithContentsOfFile:[sixth sourcePath]];
    LCImportResult *retry = [eng importItems:partial->failedItems];
    EXPECT(retry->importedCount==1 && [LCComputeFileSHA256([retry->importedPaths firstObject]) isEqual:[sixth sha256]],
        "Retry only disconnected photo, verified original bytes");
    EXPECT([eng importItems:partial->failedItems]->skippedDuplicates==1,"Device duplicate skipped");
    [eng setSkipDuplicates:NO];
    device->cancelTransfer=YES;
    CancellationProbe *probe = [CancellationProbe new];
    probe->engine=eng;
    probe->photos=[NSArray arrayWithObjects:first,usb,fifth,nil];
    NSThread *thread = [[[NSThread alloc] initWithTarget:probe selector:@selector(run:) object:nil] autorelease];
    [thread start];
    while (![thread isFinished]) [NSThread sleepForTimeInterval:.01];
    EXPECT(probe->outcome && probe->outcome->importedCount==1 && probe->outcome->canceledCount==2 &&
        !probe->outcome->failedCount,"Cancellation during transfer preserves committed copy and skips remainder");
    [probe release];
    BOOL clean=YES;
    for (NSString *rel in [fm enumeratorAtPath:destDir]) if ([[rel lastPathComponent] hasPrefix:@".camera-"]) clean=NO;
    EXPECT(clean,"No staging files remain after failure or cancellation");
    [eng setSkipDuplicates:YES];
    [@"changed" writeToFile:[[res1 importedPaths] objectAtIndex:1] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    EXPECT([eng importItems:[NSArray arrayWithObject:[batch1 objectAtIndex:1]]]->importedCount==1,"Changed destination cannot cause a false duplicate");
    [eng setDestinationDirectory:[cardDir stringByAppendingPathComponent:@"copies"]];
    EXPECT([eng importItems:[NSArray arrayWithObject:first]]->failedCount==1 && ![fm fileExistsAtPath:[eng destinationDirectory]],
        "Reject nested destination before writing to card");
    [eng setDestinationDirectory:@"/tmp/other-imports"];
    [eng setReadOnlyRoots:[NSArray arrayWithObject:cardDir]];
    EXPECT([eng importItems:[NSArray arrayWithObject:first]]->importedCount==1,"New destination ignores old manifest paths");
    for (NSString *src in origHashes) {
        struct stat st;
        EXPECT(!stat([src fileSystemRepresentation],&st) && [LCComputeFileSHA256(src) isEqual:[origHashes objectForKey:src]]
            && st.st_mtime==[[origMtimes objectForKey:src] longLongValue],"Source unchanged after recovery: %s",[[src lastPathComponent] UTF8String]);
    }

    NSString *gpStatus = nil;
    NSArray *cams = [LCDigitalCamera autodetectCamerasStatus:&gpStatus];
    EXPECT([cams count] == 0 && [gpStatus length] > 0,
           "libgphoto2 no-hardware guard returned 0 cameras cleanly (%s)", [gpStatus UTF8String]);

    // Recognized text from the helper, and private Editor drafts
    LCPhotoText *read = [LCPhotoText textFromHelperOutput:[
        @"{\"ok\":true,\"text\":\" Agenda\\nRoom 4 \",\"truncated\":true,\"codes\":[{\"type\":\"QR-Code\",\"data\":\"https://example.org\"},7,{\"type\":1}]}"
        dataUsingEncoding:NSUTF8StringEncoding]];
    EXPECT(![read error] && [[read text] isEqual:@"Agenda\nRoom 4"] && [[read codes] count]==1 && [read isTruncated] && ![read isStaged] &&
        [[read plainText] isEqual:@"Agenda\nRoom 4\n\nQR-Code: https://example.org"],"Helper output becomes text and well-formed codes");
    for (NSString *broken in [@"|[]|{\"text\":\"x\"}|Traceback" componentsSeparatedByString:@"|"])
        EXPECT([[[LCPhotoText textFromHelperOutput:[broken dataUsingEncoding:NSUTF8StringEncoding]] error] length],
            "Broken helper output is an error: '%s'",[broken UTF8String]);
    EXPECT([[[LCPhotoText textFromHelperOutput:[@"{\"ok\":false,\"error\":\"No photo\"}" dataUsingEncoding:NSUTF8StringEncoding]]
        error] isEqual:@"No photo"],"Helper errors keep their reason");
    NSString *state = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
    setenv("XDG_STATE_HOME",[state fileSystemRepresentation],1);
    NSString *why = nil, *draftA = [read writeDraftForPhotoNamed:@"IMG_1.JPG" error:&why];
    NSString *draftB = [read writeDraftForPhotoNamed:@"IMG_1.JPG" error:&why];
    struct stat draftInfo, folderInfo;
    EXPECT(draftA && draftB && ![draftA isEqual:draftB] && !stat([draftA fileSystemRepresentation],&draftInfo) &&
        !stat([[draftA stringByDeletingLastPathComponent] fileSystemRepresentation],&folderInfo) &&
        (draftInfo.st_mode & 0777)==0600 && (folderInfo.st_mode & 0777)==0700 && [[draftA lastPathComponent] hasPrefix:@"photo-ocr-"],
        "Drafts are private and never overwrite each other");
    EXPECT([[NSString stringWithContentsOfFile:draftA encoding:NSUTF8StringEncoding error:NULL]
        isEqual:@"# Text from IMG_1.JPG\n\nAgenda\nRoom 4\n\n- QR-Code: https://example.org\n"],"Draft holds the text and codes");
    [fm removeItemAtPath:state error:NULL];

    // 6. Webcam is strictly OFF by default and refuses hardware access in no-hardware sandbox
    LCWebcamController *wc = [[[LCWebcamController alloc] init] autorelease];
    EXPECT(![wc isActive], "Webcam starts strictly OFF by default");
    NSString *wcErr = nil;
    BOOL wcActivated = [wc activateWithUserConsentError:&wcErr];
    EXPECT(!wcActivated && ![wc isActive] && [wcErr length] > 0,
           "Webcam opt-in refused cleanly under no-hardware guard (%s)", [wcErr UTF8String]);

    // 7. An unplugged webcam is let go and says what to do, with no real device.
    UnpluggedWebcam *gone = [[[UnpluggedWebcam alloc] init] autorelease];
    NSString *goneErr = nil;
    NSImage *none = [gone captureFrameImageAndSaveJPEGTo:nil error:&goneErr];
    EXPECT(!none && ![gone isActive] && [goneErr rangeOfString:@"Plug it in"].location != NSNotFound,
           "An unplugged webcam turns off and says what to do (%s)", [goneErr UTF8String]);

    [pool drain];
    if (gFailures > 0) {
        fprintf(stderr, "LumenCamera tests failed (%d failures)\n", gFailures);
        return 1;
    }
    printf("ALL LUMEN CAMERA TESTS PASSED\n");
    return 0;
}
