// SPDX-License-Identifier: GPL-2.0-or-later
// Disk images against a stand-in for UDisks (files/disk-test runs it), or one
// real request in a disposable machine (files/disk-vm-test does that).
#define _GNU_SOURCE
#import "../kit/LumenKit.h"
#import "LMFSNode.h"
#import "LMFSNode.inc"
#import "FilesTypes.inc"
#import "FilesTransfer.inc"
#include <assert.h>
#include <signal.h>

static NSString *dir;
static NSString *at(NSString *name) { return [dir stringByAppendingPathComponent:name]; }
static void setState(NSString *json)
{
    json = [json stringByReplacingOccurrencesOfString:@"@" withString:dir];
    assert([json writeToFile:at(@"state.json") atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
}
static FilesDrive *named(NSString *title)
{
    for (FilesDrive *drive in attachedDrives(NULL)) if ([drive->title isEqual:title]) return drive;
    return nil;
}
static NSString *requests(void)
{
    NSString *log = [NSString stringWithContentsOfFile:at(@"log") encoding:NSUTF8StringEncoding error:NULL] ?: @"";
    unlink([at(@"log") fileSystemRepresentation]);
    return [[log componentsSeparatedByString:@"\n"] componentsJoinedByString:@" "];
}
static BOOL has(NSString *text, NSString *part)
{
    // Sizes keep their unit on the same line with a no-break space.
    text = [text stringByReplacingOccurrencesOfString:@"\u00a0" withString:@" "];
    BOOL found = text && [text rangeOfString:part].location != NSNotFound;
    if (!found && getenv("LUMEN_DISK_VERBOSE")) NSLog(@"no “%@” in “%@”",part,text);
    return found;
}
static NSMutableData *pattern(NSUInteger length, unsigned x)
{
    NSMutableData *data = [NSMutableData dataWithLength:length];
    unsigned *words = [data mutableBytes];
    for (NSUInteger i = 0; i < length / 4; i++) { x ^= x << 13; x ^= x >> 17; x ^= x << 5; words[i] = x; }
    return data;
}
static NSData *front(NSString *path, NSUInteger length)
{
    NSFileHandle *file = [NSFileHandle fileHandleForReadingAtPath:path];
    return [file readDataOfLength:length];
}

// Acts on a running job once it reaches a stage.
@interface Meddler : NSObject { @public FilesTransfer *item; FilesDiskStage stage; NSString *spoil; volatile BOOL done; }
@end
@implementation Meddler
- (void)run:(id)unused
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    while (item->diskStage != stage || (stage == FilesDiskCopying && !item->subCompleted)) if (done) break; else g_usleep(200);
    if (done) { [pool drain]; return; }
    if (!spoil) g_cancellable_cancel(item->cancel);
    else {
        int fd = open([spoil fileSystemRepresentation],O_WRONLY);
        lseek(fd,MIN(96LL << 20,lseek(fd,0,SEEK_END) / 4 * 3) - 1,SEEK_SET);
        assert(write(fd,"!",1) == 1);
        close(fd);
    }
    [pool drain];
    done = YES;
}
@end
static NSString *runWith(FilesTransfer *item, FilesDiskStage stage, NSString *spoil)
{
    Meddler *meddler = [[Meddler new] autorelease];
    meddler->item = item; meddler->stage = stage; meddler->spoil = spoil;
    [NSThread detachNewThreadSelector:@selector(run:) toTarget:meddler withObject:nil];
    NSString *result = [item execute];
    meddler->done = YES;
    g_usleep(2000);
    return result;
}

static int request(int argc, char **argv)
{
    NSString *verb = [NSString stringWithUTF8String:argv[1]];
    if (getenv("LUMEN_FAT_LIMIT")) { fatFileLimit = atoll(getenv("LUMEN_FAT_LIMIT")); splitPartSize = 4; }
    NSString *path = argc > 2 ? [NSString stringWithUTF8String:argv[2]] : nil, *failure = nil;
    if ([verb isEqual:@"list"]) {
        for (FilesDrive *drive in attachedDrives(&failure)) printf("%s | %s\n",[drive->device UTF8String],[[drive label] UTF8String]);
    } else if ([verb isEqual:@"open"]) {
        NSString *folder = openDiskImage(path,NULL,&failure);
        if (folder) printf("%s\n",[folder UTF8String]);
    } else {
        FilesDrive *drive = nil;
        for (FilesDrive *each in attachedDrives(&failure)) if ([each->device isEqual:path]) drive = each;
        NSString *file = [NSString stringWithUTF8String:argv[3]];
        if (!drive) failure = @"no such drive";
        else if ([verb isEqual:@"write"]) {
            FilesInstaller *installer = installerInImage(file);
            if (installer) printf("installer\n");
            failure = [drive refusalForImage:file installer:installer] ?: [[FilesTransfer writeImage:file toDrive:drive installer:installer] execute];
        }
        else if ([verb isEqual:@"format"]) {
            // format DEVICE TYPE NAME, with the file system as UDisks names it.
            const FilesFormat *use = NULL;
            for (NSNumber *each in [drive formats]) if (!strcmp(argv[3],diskFormats[[each intValue]].type)) use = &diskFormats[[each intValue]];
            NSString *name = use && argc > 4 ? formatVolumeName(use,[NSString stringWithUTF8String:argv[4]],&failure) : nil;
            if (!use) failure = @"not offered for this drive";
            else if (name) failure = [drive refusalForFormat] ?: [[FilesTransfer formatDrive:drive for:use name:name] execute];
        }
        else failure = [[FilesTransfer imageOfDrive:drive to:file] execute];
    }
    if (failure) printf("%s\n",[failure UTF8String]);
    return failure ? 1 : 0;
}

int main(int argc, char **argv)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    if (argc > 1) return request(argc,argv);
    dir = [[NSString stringWithUTF8String:getenv("LUMEN_DISK_TEST")] retain];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSData *body = pattern((96 << 20) + 700,1);   // not a whole number of chunks or sectors
    NSString *image = at(@"live.iso"), *stick = at(@"stick");
    NSMutableData *disc = [[body mutableCopy] autorelease];
    unsigned char *bytes = [disc mutableBytes];
    memset(bytes,0,40960);
    bytes[32768] = 1; memcpy(bytes + 32769,"CD001",5);
    unsigned blocks = 1000;                     // claims 2,048,000 bytes
    memcpy(bytes + 32768 + 80,&blocks,4);
    bytes[32768 + 129] = 8;
    assert([disc writeToFile:image atomically:NO]);
    FilesImageTraits traits = imageTraitsAtPath(image);
    assert(traits.disc && !traits.startsFromDrive && traits.discBytes == 2048000);
    bytes[510] = 0x55; bytes[511] = 0xaa; bytes[446 + 4] = 0x17;
    assert([disc writeToFile:image atomically:NO] && imageTraitsAtPath(image).startsFromDrive);
    assert(!imageTraitsAtPath(at(@"missing")).disc);
    NSString *plain = at(@"card.img");
    assert([pattern(4096,2) writeToFile:plain atomically:NO] && !imageTraitsAtPath(plain).disc);

    // What is offered: never an internal drive, nor one the system runs from.
    NSString *drives = @"{\"drives\":["
        "{\"name\":\"Fixed\",\"bus\":\"\",\"removable\":false,\"system\":true,\"size\":9000000000,\"file\":\"@/none\"},"
        "{\"name\":\"Live USB\",\"size\":9000000000,\"file\":\"@/none\",\"volumes\":{\"root\":\"/\"}},"
        "{\"name\":\"Ultra\",\"vendor\":\"SanDisk\",\"size\":134217728,\"file\":\"@/stick\",\"volumes\":{\"Field Recorder\":\"/media/me/Field\"}},"
        "{\"name\":\"Tiny\",\"size\":1000,\"file\":\"@/none\"},"
        "{\"name\":\"Locked\",\"size\":9000000000,\"file\":\"@/none\",\"readonly\":true},"
        "{\"name\":\"Burner\",\"bus\":\"\",\"optical\":\"optical_dvd_r\",\"blank\":true,\"device\":\"/dev/sr0\",\"path\":\"@/disc\",\"size\":0,\"file\":\"@/disc\"},"
        "{\"name\":\"Player\",\"optical\":\"optical_cd\",\"device\":\"/dev/sr1\",\"path\":\"@/player\",\"size\":100664000,\"file\":\"@/player\"},"
        "{\"name\":\"Album\",\"optical\":\"optical_cd\",\"audio\":9,\"data\":0,\"device\":\"/dev/sr2\",\"size\":600000000,\"file\":\"@/none\"},"
        "{\"name\":\"Empty\",\"optical\":\"optical_cd\",\"present\":false,\"device\":\"/dev/sr3\",\"size\":0,\"file\":\"@/none\"}]}";
    setState(drives);
    NSArray *titles = [attachedDrives(NULL) valueForKey:@"title"];
    NSArray *wanted = [NSArray arrayWithObjects:@"SanDisk Ultra",@"Tiny",@"Locked",@"Burner",@"Player",@"Album",nil];
    assert([[NSSet setWithArray:titles] isEqual:[NSSet setWithArray:wanted]] && [titles count] == 6);
    FilesDrive *ultra = named(@"SanDisk Ultra"), *burner = named(@"Burner");
    // An account that needs no password to be root gets the drive without asking UDisks, which would ask for one.
    // Only the device that was chosen is handed over, and everyone else goes to UDisks.
    NSString *root = at(@"as-root"), *refused = nil;
    FilesDrive *mine = named(@"SanDisk Ultra");
    [mine->device release]; mine->device = [plain copy];
    [mine->numbers release]; mine->numbers = [[NSArray alloc] initWithObjects:[NSNumber numberWithInt:0],nil];
    setenv("LUMEN_AS_ROOT",[root fileSystemRepresentation],1);
    assert([@"#!/bin/sh\nshift\nexec \"$@\"\n" writeToFile:root atomically:NO encoding:NSUTF8StringEncoding error:NULL] &&
        !chmod([root fileSystemRepresentation],0755));
    requests();
    char first[16];
    int given = openDrive(mine,NO,NULL,&refused);
    assert(given >= 0 && !refused && read(given,first,16) == 16 && !memcmp(first,[pattern(4096,2) bytes],16));
    assert((fcntl(given,F_GETFD) & FD_CLOEXEC) && !has(requests(),@"OpenDevice"));
    close(given);
    [mine->numbers release]; mine->numbers = [[NSArray alloc] initWithObjects:[NSNumber numberWithInt:7],nil];
    assert(openDriveUnasked(mine,NO,O_EXCL) < 0);
    assert([@"#!/bin/sh\nexit 125\n" writeToFile:root atomically:NO encoding:NSUTF8StringEncoding error:NULL]);
    assert(openDriveUnasked(mine,NO,O_EXCL) < 0);
    unsetenv("LUMEN_AS_ROOT");
    assert(![ultra refusalForImage:image installer:nil] && has([ultra label],@"134.2 MB · Field Recorder"));
    assert(has([named(@"Tiny") refusalForImage:image installer:nil],@"needs 100.7 MB"));
    assert(has([named(@"Locked") refusalForImage:image installer:nil],@"write-protected"));
    assert(![burner refusalForImage:image installer:nil] && has([burner label],@"Blank DVD-R"));
    assert(has([burner refusalForImage:plain installer:nil],@"needs a disc image"));
    assert(has([named(@"Player") refusalForImage:image installer:nil],@"isn’t blank") && ![named(@"Player") refusalAsSource]);
    assert(has([named(@"Album") refusalAsSource],@"audio") && has([burner refusalAsSource],@"blank"));

    // Write, check, and leave the rest of the drive alone.
    NSMutableData *old = pattern(134217728,3);
    assert([old writeToFile:stick atomically:NO]);
    requests();
    FilesTransfer *write = [FilesTransfer writeImage:image toDrive:ultra installer:nil];
    assert(![write execute] && write->diskStage == FilesDiskChecking);
    NSString *log = requests();
    assert(has(log,@"Unmount sdx1 OpenDevice sdx") && !has(log,@" Mount"));
    assert([front(stick,[disc length]) isEqual:disc]);
    NSUInteger rest = [old length] - [disc length];
    assert([[[NSData dataWithContentsOfMappedFile:stick] subdataWithRange:NSMakeRange([disc length],rest)]
        isEqual:[old subdataWithRange:NSMakeRange([disc length],rest)]]);
    write->complete = YES;
    assert(![write inverse] && ![write canRetry] && has([write phrase:2],@"Written and checked on “SanDisk Ultra”"));

    // Refusals and a changed drive write nothing at all.
    assert([old writeToFile:stick atomically:NO]);
    write = [FilesTransfer writeImage:image toDrive:named(@"SanDisk Ultra") installer:nil];
    setState([drives stringByReplacingOccurrencesOfString:@"\"Ultra\"," withString:@"\"Ultra\",\"detected\":2,"]);
    assert(has([write execute],@"removed or changed") && !has(requests(),@"OpenDevice"));
    setState([drives stringByReplacingOccurrencesOfString:@"{\"drives\"" withString:@"{\"deny\":true,\"drives\""]);
    write = [FilesTransfer writeImage:image toDrive:named(@"SanDisk Ultra") installer:nil];
    assert(has([write execute],@"Permission was not given"));
    assert(has(requests(),@"OpenDevice sdx Mount sdx1"));       // put back as it was
    setState([drives stringByReplacingOccurrencesOfString:@"{\"drives\"" withString:@"{\"busy\":true,\"drives\""]);
    write = [FilesTransfer writeImage:image toDrive:named(@"SanDisk Ultra") installer:nil];
    assert(has([write execute],@"is in use") && !has(requests(),@"OpenDevice"));
    setState(drives);
    write = [FilesTransfer writeImage:image toDrive:named(@"SanDisk Ultra") installer:nil];
    bytes[70000] ^= 1;
    g_usleep(20000);
    assert([disc writeToFile:image atomically:NO] && has([write execute],@"image changed") && !has(requests(),@"OpenDevice"));
    assert([[NSData dataWithContentsOfMappedFile:stick] isEqual:old]);

    // Stopped half way, and a drive that forgets what it was given.
    write = [FilesTransfer writeImage:image toDrive:named(@"SanDisk Ultra") installer:nil];
    assert(has(runWith(write,FilesDiskCopying,nil),@"incomplete") && ![front(stick,[disc length]) isEqual:disc]);
    write = [FilesTransfer writeImage:image toDrive:named(@"SanDisk Ultra") installer:nil];
    assert(has(runWith(write,FilesDiskChecking,stick),@"did not keep"));
    assert(truncate([stick fileSystemRepresentation],0) == 0 && symlink("/dev/full",[at(@"full") fileSystemRepresentation]) == 0);
    setState([drives stringByReplacingOccurrencesOfString:@"@/stick" withString:@"@/full"]);
    write = [FilesTransfer writeImage:image toDrive:named(@"SanDisk Ultra") installer:nil];
    assert(has([write execute],@"stopped accepting data"));

    // An image of a drive is exact, leaves holes for zeros and opens the drive again.
    NSMutableData *sparse = [NSMutableData dataWithLength:134217728];
    [sparse replaceBytesInRange:NSMakeRange(5 << 20,9000) withBytes:[old bytes]];
    assert([sparse writeToFile:stick atomically:NO]);
    setState(drives);
    requests();
    NSString *saved = at(@"saved.img");
    FilesTransfer *read = [FilesTransfer imageOfDrive:named(@"SanDisk Ultra") to:saved];
    assert(![read execute] && [[NSData dataWithContentsOfMappedFile:saved] isEqual:sparse]);
    assert(has(requests(),@"Unmount sdx1 OpenDevice sdx Mount sdx1"));
    struct stat st;
    assert(!stat([saved fileSystemRepresentation],&st) && st.st_blocks * 512LL < 8 << 20 && (st.st_mode & 0777) == 0644);
    read->complete = YES;
    read->committed = [fileStamp(saved,NO) copy];
    assert([read inverse] && [read inverse]->operation == FilesTrash);
    read = [FilesTransfer imageOfDrive:named(@"SanDisk Ultra") to:saved];
    assert([read execute] && read->collision && [read canRetry] == NO);
    read = [FilesTransfer imageOfDrive:named(@"SanDisk Ultra") to:at(@"stopped.img")];
    assert([runWith(read,FilesDiskCopying,nil) isEqual:@"Canceled"] && ![fm fileExistsAtPath:at(@"stopped.img")]);
    // A disc's unreadable end is dropped only past the length it claims.
    assert([[disc subdataWithRange:NSMakeRange(0,2048000 + 4096)] writeToFile:at(@"player") atomically:NO]);
    read = [FilesTransfer imageOfDrive:named(@"Player") to:at(@"copy.iso")];
    assert(![read execute] && [[NSData dataWithContentsOfFile:at(@"copy.iso")] length] == 2048000 + 4096);
    assert([[disc subdataWithRange:NSMakeRange(0,2000000)] writeToFile:at(@"player") atomically:NO]);
    read = [FilesTransfer imageOfDrive:named(@"Player") to:at(@"short.iso")];
    assert(has([read execute],@"can’t be read") && ![fm fileExistsAtPath:at(@"short.iso")]);
    for (NSString *name in [fm contentsOfDirectoryAtPath:dir error:NULL]) assert(![name hasPrefix:@".lumen-transfer"]);

    // The real disc writer, with a file for a disc.
    FilesTransfer *burn = [FilesTransfer writeImage:image toDrive:named(@"Burner") installer:nil];
    NSString *burnt = [burn execute];
    if (burnt) NSLog(@"%@",burnt);
    assert(!burnt && [front(at(@"disc"),[disc length]) isEqual:disc]);
    assert(truncate([at(@"disc") fileSystemRepresentation],0) == 0);
    // Collected before Files could see how the writer ended: never called done.
    struct sigaction lose = { .sa_handler = SIG_DFL, .sa_flags = SA_NOCLDWAIT }, keep;
    sigaction(SIGCHLD,&lose,&keep);
    burn = [FilesTransfer writeImage:image toDrive:named(@"Burner") installer:nil];
    assert(has([burn execute],@"couldn’t confirm that the disc"));
    sigaction(SIGCHLD,&keep,NULL);
    assert(truncate([at(@"disc") fileSystemRepresentation],0) == 0);
    setenv("LUMEN_DISC_SLOW","1",1);
    burn = [FilesTransfer writeImage:image toDrive:named(@"Burner") installer:nil];
    assert(has(runWith(burn,FilesDiskCopying,nil),@"Canceled. The disc"));
    unsetenv("LUMEN_DISC_SLOW");
    setState([drives stringByReplacingOccurrencesOfString:@"@/disc\"" withString:@"@/gone/disc\""]);
    burn = [FilesTransfer writeImage:image toDrive:named(@"Burner") installer:nil];
    assert(has([burn execute],@"in use or can’t write discs"));

    // Opening: a new image, one already open, and one with nothing to show.
    NSString *failure = nil, *folder = at(@"Live");
    assert([fm createDirectoryAtPath:folder withIntermediateDirectories:NO attributes:nil error:NULL]);
    setState([NSString stringWithFormat:@"{\"drives\":[],\"images\":{\"%@\":\"%@\"}}",image,folder]);
    requests();
    assert([openDiskImage(image,NULL,&failure) isEqual:folder] && !failure);
    assert(has(requests(),@"LoopSetup Manager Mount loop0 SetAutoclear loop0"));
    assert([openDiskImage(image,NULL,&failure) isEqual:folder] && !has(requests(),@"LoopSetup"));
    assert(!openDiskImage(plain,NULL,&failure) && has(failure,@"no files that can be shown") && has(requests(),@"Delete loop1"));
    assert(!openDiskImage(at(@"missing.iso"),NULL,&failure) && has(failure,@"can’t be read"));

    assert(closeVolumeAt(folder));
    // A Windows installer becomes a volume with its files, and a large
    // install.wim becomes parts that hold the same.
    NSString *windows = at(@"Windows"), *made = at(@"made");
    int built = system([[NSString stringWithFormat:@"set -e; mkdir -p '%@/sources' '%@/efi/boot' '%@/wim' '%@'; cd '%@'; "
        "head -c 9000000 /dev/urandom >wim/a; head -c 9000000 /dev/urandom >wim/b; echo boot >Windows/bootmgr; "
        "echo efi >Windows/efi/boot/bootx64.efi; head -c 5000001 /dev/urandom >Windows/sources/boot.wim; : >Windows/sources/empty; "
        "wimlib-imagex capture wim Windows/sources/install.wim >/dev/null 2>&1",windows,windows,dir,made,dir] UTF8String]);
    assert(!built);
    assert(!windowsInstaller(at(@"wim")) && windowsInstaller(windows) && !windowsInstaller(windows)->split);
    fatFileLimit = 8 << 20;
    splitPartSize = 4;
    bytes[510] = 0;     // no partition table, so it can't start from a drive as it is
    assert([disc writeToFile:image atomically:NO]);
    NSString *plugged = [NSString stringWithFormat:@"{\"drives\":[{\"name\":\"Ultra\",\"size\":134217728,\"file\":\"@/stick\","
        "\"format\":\"@/made\",\"volumes\":{\"Old\":\"/media/me/Old\"}},{\"name\":\"Tiny\",\"size\":50000000,\"file\":\"@/stick\"}],"
        "\"images\":{\"%@\":\"@/Windows\"}}",image];
    setState(plugged);
    FilesInstaller *installer = installerInImage(image);
    assert(installer && installer->split && !installer->obstacle && installer->needs > installer->bytes);
    assert(![named(@"Ultra") refusalForImage:image installer:installer]);
    assert(has([named(@"Tiny") refusalForImage:image installer:installer],@"“Tiny” holds 50.0 MB. The image needs"));
    #define CLEAR() assert(!system([[NSString stringWithFormat:@"rm -rf '%@'/*",made] UTF8String]))
    requests();
    write = [FilesTransfer writeImage:image toDrive:named(@"Ultra") installer:installer];
    failure = [write execute];
    if (failure) NSLog(@"%@",failure);
    log = requests();
    assert(!failure && has(log,@"Unmount sdv1 Format sdv CreatePartitionAndFormat sdv Mount sdv1 Unmount sdv1") && !has(log,@"OpenDevice"));
    assert(!system([[NSString stringWithFormat:@"cd '%@' && test -f sources/install2.swm && ! test -e sources/install.wim && "
        "diff -r -x 'install*' . ../Windows && wimlib-imagex apply sources/install.swm 1 ../out --ref='sources/install*.swm' >/dev/null 2>&1 && "
        "diff -r ../out ../wim",made] UTF8String]));
    CLEAR();
    setState(plugged);
    sigaction(SIGCHLD,&lose,NULL);
    write = [FilesTransfer writeImage:image toDrive:named(@"Ultra") installer:installer];
    assert(has([write execute],@"couldn’t confirm that the image on “Ultra”"));
    sigaction(SIGCHLD,&keep,NULL);
    // Stopped, denied, swapped, and a drive that forgets.
    CLEAR();
    setState(plugged);
    write = [FilesTransfer writeImage:image toDrive:named(@"Ultra") installer:installer];
    assert(has(runWith(write,FilesDiskCopying,nil),@"Canceled. The image on “Ultra” is incomplete"));
    CLEAR();
    setState(plugged);
    write = [FilesTransfer writeImage:image toDrive:named(@"Ultra") installer:installer];
    assert(has(runWith(write,FilesDiskChecking,[made stringByAppendingPathComponent:@"sources/install2.swm"]),@"did not keep"));
    CLEAR();
    setState([plugged stringByReplacingOccurrencesOfString:@"{\"drives\"" withString:@"{\"deny\":true,\"drives\""]);
    write = [FilesTransfer writeImage:image toDrive:named(@"Ultra") installer:installer];
    assert(has([write execute],@"Nothing was changed") && write->diskStage == FilesDiskPreparing && has(requests(),@"Format sdv Mount sdv1"));
    write = [FilesTransfer writeImage:image toDrive:named(@"Ultra") installer:installer];
    setState([plugged stringByReplacingOccurrencesOfString:@"\"Ultra\"," withString:@"\"Ultra\",\"detected\":2,"]);
    requests();
    assert(has([write execute],@"removed or changed") && !has(requests(),@"Format"));
    assert(![[fm contentsOfDirectoryAtPath:made error:NULL] count]);
    // A large file that can't be split is refused before anything is erased.
    assert(!rename([[windows stringByAppendingPathComponent:@"sources/install.wim"] fileSystemRepresentation],
        [[windows stringByAppendingPathComponent:@"sources/install.esd"] fileSystemRepresentation]));
    installer = installerInImage(image);
    assert(installer && !installer->split && has([named(@"Ultra") refusalForImage:image installer:installer],@"“install.esd”"));

    // Formatting. A name is held to what the chosen use can carry.
    const FilesFormat *anywhere = &diskFormats[FilesFormatAnywhere], *devices = &diskFormats[FilesFormatDevices];
    const FilesFormat *forWindows = &diskFormats[FilesFormatWindows], *forLinux = &diskFormats[FilesFormatLinux];
    NSString *problem = nil;
    assert([formatVolumeName(anywhere,@"  Holiday photos ",NULL) isEqual:@"Holiday photos"]);
    assert(!formatVolumeName(anywhere,@"Sixteen letters!",&problem) && has(problem,@"up to 15"));
    assert(!formatVolumeName(anywhere,@"a/b",&problem) && has(problem,@"can’t include"));
    assert([formatVolumeName(devices,@"my stick",NULL) isEqual:@"MY STICK"]);
    assert(!formatVolumeName(devices,@"Twelve chars",&problem) && has(problem,@"up to 11"));
    assert(!formatVolumeName(devices,@"Café",&problem) && has(problem,@"letters, numbers"));
    assert(formatVolumeName(forWindows,@"A name of thirty-two characters!",NULL) && !formatVolumeName(forWindows,@"A name of thirty-three characters",NULL));
    assert([formatVolumeName(forLinux,@"Sixteen letters!",NULL) length] == 16);
    assert(!formatVolumeName(forLinux,@"ÄÄÄÄÄÄÄÄÄ",&problem) && has(problem,@"shorter"));
    assert(!formatVolumeName(forLinux,@" ",&problem) && has(problem,@"Enter a name"));
    // What can be formatted, and for what.
    NSString *sticks = @"{\"drives\":[{\"name\":\"Ultra\",\"size\":134217728,\"file\":\"@/stick\",\"format\":\"@/made\","
        "\"volumes\":{\"Old\":\"/media/me/Old\"}},{\"name\":\"Vault\",\"size\":4000000000000,\"file\":\"@/none\",\"format\":\"@/made\"},"
        "{\"name\":\"Tiny\",\"size\":1000,\"file\":\"@/none\"},{\"name\":\"Locked\",\"size\":9000000000,\"file\":\"@/none\",\"readonly\":true},"
        "{\"name\":\"Burner\",\"bus\":\"\",\"optical\":\"optical_dvd_r\",\"blank\":true,\"device\":\"/dev/sr0\",\"size\":0,\"file\":\"@/disc\"}]}";
    setState(sticks);
    assert(![named(@"Ultra") refusalForFormat] && ![named(@"Vault") refusalForFormat]);
    assert(has([named(@"Tiny") refusalForFormat],@"too small") && has([named(@"Locked") refusalForFormat],@"write-protected"));
    assert(has([named(@"Burner") refusalForFormat],@"holds a disc"));
    NSArray *all = [NSArray arrayWithObjects:[NSNumber numberWithInt:FilesFormatAnywhere],[NSNumber numberWithInt:FilesFormatDevices],
        [NSNumber numberWithInt:FilesFormatWindows],[NSNumber numberWithInt:FilesFormatLinux],nil];
    assert([[named(@"Ultra") formats] isEqual:all]);
    // FAT ends at 2 TB, and a use whose tool is missing isn't offered.
    assert(![[named(@"Vault") formats] containsObject:[NSNumber numberWithInt:FilesFormatDevices]] && [[named(@"Vault") formats] count] == 3);
    const char *tools[FilesFormatCount];
    for (int i = 0; i < FilesFormatCount; i++) tools[i] = diskFormats[i].tool;
    diskFormats[FilesFormatWindows].tool = "/missing/mkfs.ntfs";
    assert(![[named(@"Ultra") formats] containsObject:[NSNumber numberWithInt:FilesFormatWindows]] && ![named(@"Ultra") refusalForFormat]);
    for (int i = 0; i < FilesFormatCount; i++) diskFormats[i].tool = "/missing";
    assert(has([named(@"Ultra") refusalForFormat],@"can’t be formatted on this computer"));
    for (int i = 0; i < FilesFormatCount; i++) diskFormats[i].tool = tools[i];
    // Each use asks UDisks for its own table, partition and file system.
    #define FORMATTED() ({ NSString *path = at(@"log.formats"), *text = [NSString stringWithContentsOfFile:path \
        encoding:NSUTF8StringEncoding error:NULL] ?: @""; unlink([path fileSystemRepresentation]); text; })
    struct { const FilesFormat *use; NSString *drive, *name, *asked; } cases[] = {
        { anywhere, @"Ultra", @"Holiday", @"sdv dos 0x07 0 exfat [Holiday]\n" },
        { devices, @"Ultra", @"CARD", @"sdv dos 0x0e 0 vfat [CARD]\n" },
        { forWindows, @"Ultra", @"Work", @"sdv dos 0x07 0 ntfs [Work]\n" },
        { forLinux, @"Ultra", @"Backup", @"sdv dos 0x83 0 ext4 [Backup] take-ownership\n" },
        { anywhere, @"Vault", @"Vault", @"sdw gpt " GPT_DATA " 0 exfat [Vault]\n" },
        { forLinux, @"Vault", @"Vault", @"sdw gpt " GPT_LINUX " 0 ext4 [Vault] take-ownership\n" } };
    FORMATTED();
    for (unsigned i = 0; i < sizeof cases / sizeof *cases; i++) {
        setState(sticks);
        requests();
        FilesTransfer *format = [FilesTransfer formatDrive:named(cases[i].drive) for:cases[i].use name:cases[i].name];
        failure = [format execute];
        NSString *asked = FORMATTED();
        if (failure || ![asked isEqual:cases[i].asked]) NSLog(@"%@ %@",failure,asked);
        assert(!failure && [asked isEqual:cases[i].asked] && format->diskStage == FilesDiskFinishing);
        log = requests();
        BOOL ultra = [cases[i].drive isEqual:@"Ultra"];
        assert(has(log,ultra ? @"Unmount sdv1 Format sdv CreatePartitionAndFormat sdv Mount sdv1" : @"Format sdw CreatePartitionAndFormat sdw Mount sdw1"));
        assert(!has(log,@"OpenDevice"));
        assert([[format phrase:2] isEqual:[NSString stringWithFormat:@"Formatted as “%@”",cases[i].name]] && ![format canRetry]);
    }
    // A drive of ordinary size holds FAT32 itself, and a Windows installer on
    // a drive past 2 TB keeps the older table and one volume of that size.
    setState([sticks stringByReplacingOccurrencesOfString:@"134217728" withString:@"32000000000"]);
    assert(![[FilesTransfer formatDrive:named(@"Ultra") for:devices name:@"CARD"] execute] && [FORMATTED() isEqual:@"sdv dos 0x0c 0 vfat [CARD]\n"]);
    setState(sticks);
    BOOL began = NO;
    assert(formatDrive(named(@"Vault"),devices,@"WINDOWS",&began,NULL,&failure) && began);
    assert([FORMATTED() isEqual:@"sdw dos 0x0c 2000000000000 vfat [WINDOWS]\n"]);
    // In use, denied and swapped: nothing is erased and the volume opens again.
    #define WITH(key) [sticks stringByReplacingOccurrencesOfString:@"{\"drives\"" withString:@"{" key ",\"drives\""]
    setState(WITH("\"busy\":true"));
    requests();
    FilesTransfer *format = [FilesTransfer formatDrive:named(@"Ultra") for:anywhere name:@"Holiday"];
    assert(has([format execute],@"“Ultra” is in use") && format->diskStage == FilesDiskPreparing && !has(requests(),@"Format"));
    setState(WITH("\"deny\":true"));
    format = [FilesTransfer formatDrive:named(@"Ultra") for:anywhere name:@"Holiday"];
    assert(has([format execute],@"Nothing was changed") && format->diskStage == FilesDiskPreparing);
    assert(has(requests(),@"Unmount sdv1 Format sdv Mount sdv1") && [named(@"Ultra")->volumes isEqual:[NSArray arrayWithObject:@"Old"]]);
    format = [FilesTransfer formatDrive:named(@"Ultra") for:anywhere name:@"Holiday"];
    setState([sticks stringByReplacingOccurrencesOfString:@"\"Ultra\"," withString:@"\"Ultra\",\"detected\":2,"]);
    requests();
    assert(has([format execute],@"removed or changed") && !has(requests(),@"mount"));
    // Stopped or failed once erasing began: the drive is said to need formatting again.
    setState(WITH("\"slow\":1"));
    format = [FilesTransfer formatDrive:named(@"Ultra") for:anywhere name:@"Holiday"];
    assert(has(runWith(format,FilesDiskErasing,nil),@"Canceled. Format “Ultra” again") && format->diskStage == FilesDiskErasing);
    g_usleep(1200000);      // the stand-in answers one request at a time
    setState(WITH("\"fails\":true"));
    format = [FilesTransfer formatDrive:named(@"Ultra") for:anywhere name:@"Holiday"];
    assert(has([format execute],@"“Ultra” could not be formatted") && format->diskStage == FilesDiskErasing && ![FORMATTED() length]);

    puts("Drive listing, writing, checking, images of drives, discs, opening images, Windows installers and formatting passed");
    [pool drain];
    return 0;
}
