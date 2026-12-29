// SPDX-License-Identifier: GPL-2.0-or-later
// Copying, moving, renaming and deleting against the things that go wrong:
// links that lead out of a folder, a disk without room, a folder that is
// closed, a disk that cannot promise a free name, a late arrival and a stop
// half way. Run only inside the disposable files/run test container, as root,
// with a 2 MB disk at /small and a 48 MB one at /stick.
#define _GNU_SOURCE
#include <stdio.h>
#include <errno.h>
// Shares and online drives have no rename that refuses to replace.
static int withoutPromise;
static int testRename(int a, const char *from, int b, const char *to, unsigned flags)
{
    if (withoutPromise && flags) { errno = EINVAL; return -1; }
    return renameat2(a,from,b,to,flags);
}
#define renameat2 testRename
#ifdef __linux__
#include <stdarg.h>
#include <sys/ioctl.h>
#include <unistd.h>
#ifndef FICLONE
#define FICLONE 0x40049409
#endif
// 0: real ioctl, 1: simulated FICLONE success, <0: fail with errno = -mode.
static int ficloneMode;
static int ficloneAttempts;
static int ficloneSuccesses;
static int testIoctl(int fd, unsigned long request, ...)
{
    va_list ap;
    va_start(ap, request);
    if (request == (unsigned long)FICLONE) {
        int inFd = va_arg(ap, int);
        va_end(ap);
        ficloneAttempts++;
        if (ficloneMode == 0) return ioctl(fd, request, inFd);
        if (ficloneMode < 0) { errno = -ficloneMode; return -1; }
        char buf[65536];
        off_t pos = 0;
        for (;;) {
            ssize_t n = pread(inFd, buf, sizeof buf, pos);
            if (n < 0 && errno == EINTR) continue;
            if (n < 0) return -1;
            if (!n) break;
            for (ssize_t put = 0; put < n; ) {
                ssize_t m = pwrite(fd, buf + put, (size_t)(n - put), pos + put);
                if (m < 0 && errno == EINTR) continue;
                if (m <= 0) return -1;
                put += m;
            }
            pos += n;
        }
        ficloneSuccesses++;
        return 0;
    }
    void *arg = va_arg(ap, void *);
    va_end(ap);
    return ioctl(fd, request, arg);
}
#define ioctl testIoctl
#endif
#include <time.h>
static time_t later;
#define time(at) (time(at) + later)
#import "../kit/LumenKit.h"
#import "../kit/LumenSelection.h"
#import "LMFSNode.h"
#import "LMFSNode.inc"
#import "FilesTypes.inc"
#import "FilesTransfer.inc"
#include <assert.h>

static NSString *base;
static NSString *at(NSString *name) { return [base stringByAppendingPathComponent:name]; }
static void sh(NSString *command)
{
    int status = system([[NSString stringWithFormat:@"set -e; cd '%@'; %@",base,command] UTF8String]);
    assert(!status);
}
static FilesTransfer *job(FilesOperation kind, NSString *from, NSString *to)
{
    return [FilesTransfer from:from to:to operation:kind];
}
static BOOL says(NSString *text, NSString *part) { return text && [text rangeOfString:part].location != NSNotFound; }
static BOOL there(NSString *path) { return fileStamp(path,YES) != nil; }
static mode_t modeOf(NSString *path) { struct stat st; assert(!lstat([path fileSystemRepresentation],&st)); return st.st_mode & 07777; }
static NSUInteger countIn(NSString *path) { return [[[NSFileManager defaultManager] contentsOfDirectoryAtPath:path error:NULL] count]; }

static void stopAfter(void *context)
{
    FilesTransfer *item = context;
    if (item->tree) item->subCompleted = item->tree->done;
    if (item->subCompleted) g_cancellable_cancel(item->cancel);
}

static void testLinks(void)
{
    // A link in a folder is copied as it is. What it leads to is another
    // person's business: it keeps its permissions, date and contents.
    sh(@"mkdir -p trip/days; echo key > private; chmod 600 private; touch -d 2020-01-02 private; ln -s ../private trip/out;"
        "ln -s .. trip/days/loop; ln -s nowhere trip/dead; echo one > trip/days/one; chmod 640 trip/days/one;"
        "touch -d 2021-03-04 trip/days/one trip/days; mkfifo trip/pipe; echo x > trip/run; chmod 4755 trip/run");
    NSString *before = fileStamp(at(@"private"),NO);
    assert(![job(FilesCopy,at(@"trip"),at(@"copy")) run]);
    assert([fileStamp(at(@"private"),NO) isEqual:before] && modeOf(at(@"private")) == 0600);
    sh(@"test \"$(readlink copy/out)\" = ../private; test \"$(readlink copy/days/loop)\" = ..; test -L copy/dead;"
        "test \"$(stat -c %a%Y copy/days/one)\" = \"$(stat -c %a%Y trip/days/one)\";"
        "test \"$(stat -c %Y copy/days)\" = \"$(stat -c %Y trip/days)\"; test \"$(stat -c %a copy/run)\" = 755; test ! -e copy/pipe");
}

// A drive pulled out while something was copied to it keeps a hidden half of
// it. The next copy into that folder clears it away, and nothing else.
static void testLeftBehind(void)
{
    #define STAGE(n) ".lumen-transfer-0A000000-0000-4000-8000-00000000000" #n
    sh(@"mkdir left; cd left; echo one > one; mkdir keep; echo mine > keep/file; ln -s ../keep link;"
        "for n in 1 2 3 4 5; do mkdir -p " STAGE() "$n/data; echo half > " STAGE() "$n/data/a; done;"
        "touch " STAGE(1) "/held " STAGE(2) "/held " STAGE(3) "/held; ln -s ../../../keep " STAGE(1) "/data/out;"
        "chmod 0 " STAGE(1) "/data/a; echo letter > " STAGE(3) "/letter; ln -s keep " STAGE(6) "; ln -s ../keep " STAGE(5) "/held;"
        "mkdir .lumen-transfer-mine .lumen-rename-0A000000-0000-4000-8000-000000000001; echo x > " STAGE(7));
    int busy = treeOpenFolder(AT_FDCWD,[at(@"left/" STAGE(2)) fileSystemRepresentation]);
    assert(busy >= 0 && !flock(busy,LOCK_EX|LOCK_NB));  // another Files is copying
    assert(![job(FilesCopy,at(@"left/one"),at(@"left/two")) run]);
    // 1 was held and is not any more. 4 is from before folders were held.
    sh(@"cd left; test ! -e " STAGE(1) "; test -e " STAGE(2) "/data/a; test -e " STAGE(3) "/letter; test -e " STAGE(4) "/data/a;"
        "test -L " STAGE(6) "; test -f " STAGE(7) "; test -d .lumen-transfer-mine; test -d .lumen-rename-*1; test -e keep/file; test -e two");
    // Once is enough while all goes well, and a copy that fails has another look.
    sh(@"mkdir left/" STAGE(1) "; touch left/" STAGE(1) "/held");
    assert(![job(FilesCopy,at(@"left/one"),at(@"left/three")) run] && there(at(@"left/" STAGE(1))));
    FilesTransfer *stopped = job(FilesCopy,at(@"left/one"),at(@"left/four"));
    g_cancellable_cancel(stopped->cancel);
    assert([stopped copyAndVerify:NO]);
    later = 25 * 60 * 60;
    assert(![job(FilesCopy,at(@"left/one"),at(@"left/four")) run]);
    later = 0;
    sh(@"cd left; test ! -e " STAGE(1) "; test ! -e " STAGE(4) "; test -e " STAGE(2) "/data/a; test -e keep/file; test \"$(cat four)\" = one");
    close(busy);
}

// Names from an older system, and names that pretend to be something else.
static LMFSNode *named(NSString *name) { return [[[LMFSNode alloc] initInFolder:base name:name type:DT_REG] autorelease]; }
static void testStrangeNames(void)
{
    assert([LMFSReadableName("Caf\xe9.txt") isEqual:@"Café.txt"] && [LMFSReadableName("\xc3\xa9\xe9\x81.txt") isEqual:@"éé_.txt"]);
    sh(@"mkdir odd; cd odd; echo menu > \"$(printf 'Caf\\351.txt')\"; echo other > Café.txt; mkdir \"$(printf '\\377dir')\"; echo in > \"$(printf '\\377dir')/a\"");
    LMDiskAsk *ask = [[LMDiskAsk new] autorelease];
    LMFSListing *listing = lmFSListWork(at(@"odd"),nil,ask);
    assert([listing->nodes count] == 1 && [listing->unreadable count] == 2 && [listing->unreadable containsObject:@"Café.txt"]);
    // They are renamed, each to a name of its own, and nothing else changes.
    NSArray *renamed = [filesReadableWork(at(@"odd"),nil,ask) objectAtIndex:0];
    assert([renamed count] == 2);
    listing = lmFSListWork(at(@"odd"),nil,ask);
    assert([listing->nodes count] == 3 && ![listing->unreadable count]);
    sh(@"cd odd; test \"$(cat Café.txt)\" = other; test \"$(cat 'Café copy.txt')\" = menu; test \"$(cat ÿdir/a)\" = in");
    // In Trash, where it came from goes along.
    sh(@"cd data/Trash; echo x > \"$(printf 'files/\\351')\"; printf '[Trash Info]\\nPath=/x\\n' > \"$(printf 'info/\\351.trashinfo')\"");
    assert([[filesReadableWork(at(@"data/Trash/files"),nil,ask) objectAtIndex:0] count] == 1);
    sh(@"cd data/Trash; test -e files/é; grep -q Path=/x info/é.trashinfo; rm files/é info/é.trashinfo");

    assert([[named(@"invoice\u202efdp.exe") shownName] isEqual:@"invoicefdp.exe"] && [named(@"invoice\u202efdp.exe") nameMisleads]);
    assert([[named(@"photo.jpg            .exe") shownName] isEqual:@"photo.jpg … .exe"] && [named(@"photo.jpg            .exe") nameMisleads]);
    assert([named(@"photo.jpg.desktop") nameMisleads] && [[named(@"photo.jpg.desktop") shownName] isEqual:@"photo.jpg.desktop"]);
    for (NSString *name in [NSArray arrayWithObjects:@"photo.jpg", @"backup.tar.gz", @"notes.txt.bak", @"Report v1.2.pdf", @"setup.sh",
            @"a  b.txt", @"Wait … what.txt", @"\u200fשלום.txt", @"jpg.desktop", @"👨\u200d👩.png", nil])
        assert(![named(name) nameMisleads]);
}

// Emptying Trash takes links and hidden items too, and never what a link leads to.
static void testTrashLinks(void)
{
    sh(@"cd data/Trash/files; echo secret > .hidden; ln -s ../../../trip out; ln -s /etc etc; ln -s nowhere dead");
    for (NSString *name in [NSArray arrayWithObjects:@".hidden", @"out", @"etc", @"dead", nil]) {
        NSString *said = [job(FilesDelete,at([@"data/Trash/files/" stringByAppendingString:name]),nil) run];
        if (said) puts([said UTF8String]);
        assert(!said);
    }
    assert(!countIn(at(@"data/Trash/files")) && there(at(@"trip/days/one")) && there(@"/etc/passwd"));
    // Anywhere else a link stays out of reach, as before.
    assert([job(FilesTrash,at(@"trip/out"),nil) run] && there(at(@"trip/out")));
}

static void testMoves(void)
{
    // A folder goes to another drive whole, and comes back with Undo.
    NSString *stick = @"/stick/trip";
    FilesTransfer *move = job(FilesMove,at(@"trip"),stick);
    NSString *said = [move run];
    if (said) printf("%s\n",[said UTF8String]);
    assert(!said && !there(at(@"trip")) && there(@"/stick/trip/days/one") && countIn(@"/stick") == 1);
    FilesTransfer *back = move->undo;
    assert(back && ![back run] && there(at(@"trip/days/one")) && !there(stick));
    // One that changed or arrived while it was being moved stays behind.
    sh(@"mkdir -p busy/in; echo 1 > busy/1; echo 2 > busy/in/2");
    move = job(FilesMove,at(@"busy"),@"/stick/busy");
    g_cancellable_reset(move->cancel);
    struct stat st;
    assert(![move copyAndVerify:NO] && !lstat("/stick/busy",&st));
    move->committed = [fileStamp(@"/stick/busy",NO) copy];
    FilesTree seen = { 0 };
    int dir = treeFolderOf(at(@"busy"));
    assert(treeMeasure(dir,"busy",&seen) && seen.items == 4 && seen.bytes == 4);
    close(dir);
    move->lastChange = seen.newest;
    usleep(20000);
    sh(@"echo 3 > busy/in/3; echo changed > busy/1");
    said = [move execute];
    assert(says(said,@"was copied. Some of the original is still") && !there(at(@"busy/in/2")));
    sh(@"grep -qx changed busy/1; grep -qx 3 busy/in/3; grep -qx 1 /stick/busy/1; rm -r /stick/busy busy");
}

static void testRoom(void)
{
    // A drive without the room says so before anything is written, and one
    // that fills up meanwhile leaves nothing half done under the name.
    sh(@"mkdir photos; head -c 3000000 /dev/zero > photos/1; head -c 1500000 /dev/zero > small");
    NSString *said = [job(FilesCopy,at(@"photos"),@"/small/photos") run];
    assert(says(said,@"“photos” needs 2.9 MB and “small” has 2.0 MB free.") && !countIn(@"/small"));
    said = [job(FilesMove,at(@"photos/1"),@"/small/1") run];
    assert(says(said,@"Free some space") && there(at(@"photos/1")) && !countIn(@"/small"));
    assert([filesTrouble(ENOSPC,NO,@"1",@"small") isEqual:@"There isn’t enough room in “small”. Free some space there, then try again."]);
    FilesTree t = { 0 };
    int from = treeFolderOf(at(@"photos")), to = open("/small",O_RDONLY|O_DIRECTORY);
    assert(!treeCopy(from,"photos",to,"photos",&t) && t.code == ENOSPC && !t.reading && !strcmp(t.name,"1"));
    close(from); close(to);
    treeDiscard(@"/small/photos");
    assert(!countIn(@"/small"));
}

static void testStops(void)
{
    // Cancel ends a folder in the middle, not after it.
    sh(@"mkdir film; for i in 1 2 3 4 5 6; do head -c 6000000 /dev/zero > film/$i; done");
    FilesTransfer *copy = job(FilesCopy,at(@"film"),@"/stick/film");
    FilesTree t = { .cancel = copy->cancel };
    int from = treeFolderOf(copy->source), to = open("/stick",O_RDONLY|O_DIRECTORY);
    [copy startTree:&t total:36000000 bytes:YES];
    t.moved = stopAfter;
    assert(!treeCopy(from,"film",to,"film",&t) && t.code == FilesTreeStopped && t.done && t.done < 36000000);
    close(from); close(to);
    treeDiscard(@"/stick/film");
    assert(!there(@"/stick/film"));
    copy->tree = NULL;
    assert([[copy run] isEqual:@"Canceled"] && !countIn(@"/stick"));
    g_cancellable_reset(copy->cancel);
    assert(![copy run] && copy->subCompleted == 36000000 && copy->subTotal == 36000000);
    sh(@"diff -r film /stick/film; rm -r /stick/film");
}

static void testNames(void)
{
    // Without the kernel's promise of a free name, nothing is replaced either.
    withoutPromise = 1;
    sh(@"echo new > new; echo old > taken; mkdir -p full empty; echo in > full/in");
    assert(!publishPath(at(@"new"),at(@"taken")) && errno == EEXIST);
    assert(!publishPath(at(@"empty"),at(@"full")) && errno == EEXIST);
    assert(!publishPath(at(@"full"),at(@"empty")) && errno == EEXIST);
    sh(@"grep -qx old taken; grep -qx new new; grep -qx in full/in");
    assert(![job(FilesCopy,at(@"new"),at(@"beside")) run] && ![job(FilesCopy,at(@"full"),at(@"full2")) run]);
    assert(![job(FilesMove,at(@"beside"),at(@"moved")) run] && there(at(@"moved")) && !there(at(@"beside")));
    withoutPromise = 0;
    // Both ways to write an accent are two names on this disk, and each keeps its own contents.
    sh(@"mkdir words; echo 1 > \"words/$(printf 'caf\\303\\251')\"; echo 2 > \"words/$(printf 'cafe\\314\\201')\"");
    for (LMFSNode *node in [LMFSNode nodesInFolder:at(@"words")]) {
        assert(![job(FilesCopy,[node path],[@"/stick" stringByAppendingPathComponent:[node name]]) run]);
    }
    sh(@"diff -r words /stick; rm -r words /stick/*");
    // A copy of a very long name still has a name.
    NSString *length = [[@"" stringByPaddingToLength:125 withString:@"é" startingAtIndex:0] stringByAppendingString:@".txt"];
    assert([[@"x" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:at(length) atomically:NO]);
    NSString *free = uniqueDestinationPath(base,length);
    assert([free hasSuffix:@"é copy.txt"] && strlen([[free lastPathComponent] fileSystemRepresentation]) <= 255);
    assert(![job(FilesCopy,at(length),free) run]);
    // A name held by a link that leads nowhere is not free.
    sh(@"ln -s nowhere held.txt");
    assert([[uniqueDestinationPath(base,@"held.txt") lastPathComponent] isEqual:@"held copy.txt"]);
    // Renaming gives back what Undo needs, and says why when it cannot.
    LMDiskAsk *ask = [[LMDiskAsk new] autorelease];
    NSArray *now = filesRenameWork(at(@"new"),[NSArray arrayWithObjects:at(@"renamed"),[NSNull null],nil],ask);
    assert([now count] == 2 && ![ask failureCode]);
    FilesTransfer *back = [FilesTransfer from:at(@"renamed") to:at(@"new") operation:FilesMove
        revision:[now objectAtIndex:0] destinationID:[now objectAtIndex:1]];
    assert([[back phrase:2] isEqual:@"Renamed to “new”"]);
    assert(![back run] && there(at(@"new")));
    assert([nameWithOneEnding(@"Sunset.jpg.JPG",@"IMG_1.JPG") isEqual:@"Sunset.jpg"] && [nameWithOneEnding(@"a.tar.gz",@"b.gz") isEqual:@"a.tar.gz"]);
    assert([nameWithOneEnding(@"a.md.md",@"b.md.md") isEqual:@"a.md.md"] && [nameWithOneEnding(@"Sunset",@"a.jpg") isEqual:@"Sunset"]);
    assert([nameWithOneEnding(@".md.md",@"b.md") isEqual:@".md.md"]);
    assert(!filesRenameWork(at(@"new"),[NSArray arrayWithObjects:at(@"taken"),[NSNull null],nil],ask) && [ask failureCode] == EEXIST);
    // Another name of the same file is a name in use, not another spelling of this one.
    sh(@"echo a > letter; ln letter Letter");
    ask = [[LMDiskAsk new] autorelease];
    assert(!filesRenameWork(at(@"letter"),[NSArray arrayWithObjects:at(@"Letter"),[NSNull null],nil],ask) &&
        [ask failureCode] == EEXIST && there(at(@"letter")) && there(at(@"Letter")));
}

static void testTrash(void)
{
    NSString *trash = trashFolder();
    // A folder in Trash is deleted with all it holds, and with nothing it leads to.
    sh(@"mkdir -p old/deep/shut; echo keep > keep; ln -s ../keep old/link; echo 1 > old/deep/1; ln old/deep/1 old/one;"
        "echo 2 > old/deep/shut/2; chmod 500 old/deep/shut");
    FilesTransfer *gone = job(FilesTrash,at(@"old"),nil);
    assert(![gone run] && gone->undo && [gone->target isEqual:[trash stringByAppendingPathComponent:@"old"]]);
    FilesTransfer *forever = job(FilesDelete,gone->target,nil);
    assert(forever->heldItems == 6 && ![forever run] && !there(gone->target) && !there(trashInfo(gone->target)));
    sh(@"grep -qx keep keep");
    // What arrives after the question was asked is not part of the answer.
    sh(@"mkdir -p old/in; echo 1 > old/in/1");
    gone = job(FilesTrash,at(@"old"),nil);
    assert(![gone run]);
    forever = job(FilesDelete,gone->target,nil);
    usleep(20000);
    assert([[@"late" dataUsingEncoding:NSUTF8StringEncoding]
        writeToFile:[gone->target stringByAppendingPathComponent:@"in/late"] atomically:NO]);
    assert(says([forever run],@"changed after you were asked") && there([gone->target stringByAppendingPathComponent:@"in/late"]) &&
        there(trashInfo(gone->target)));
    // Restore still finds it, and says so when its folder is gone.
    assert([originalPath(gone->target) isEqual:at(@"old")]);
    // Many files of one folder go in the time a few do.
    sh(@"mkdir many; for i in $(seq 1 1500); do : > many/$i; done");
    double began = lmDiskNow();
    for (int i = 1; i <= 1500; i++) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        FilesTransfer *item = job(FilesTrash,at([NSString stringWithFormat:@"many/%d",i]),nil);
        assert(![item run] && item->undo);
        [pool drain];
    }
    printf("1500 files to Trash in %.0f ms\n",(lmDiskNow() - began) * 1000);
}

static void testClosed(void)
{
    // As a person without the rights, not as root.
    sh(@"mkdir closed open; echo x > closed/x; chmod 555 closed; mkdir open/locked; echo s > open/locked/s; chmod 0 open/locked/s;"
        "echo y > y; chown -R 1000:1000 . ; chown root:root open/locked/s closed");
    assert(!seteuid(1000));
    NSString *said = [job(FilesCopy,at(@"y"),at(@"closed/y")) run];
    assert([said isEqual:@"You don’t have permission to change “closed”. Choose another folder."]);
    said = [job(FilesCopy,at(@"open"),at(@"open2")) run];
    assert([said isEqual:@"You don’t have permission to open “s”."] && !there(at(@"open2")));
    // The same after nothing of it was left lying about.
    for (NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:base error:NULL])
        assert(![name hasPrefix:@".lumen-"]);
    // A folder nobody may write in is copied with everything in it.
    sh(@"mkdir sealed; echo z > sealed/z; chmod 555 sealed");
    assert(![job(FilesCopy,at(@"sealed"),at(@"sealed2")) run] && there(at(@"sealed2/z")) && modeOf(at(@"sealed2")) == 0555);
    assert(!seteuid(0));
}

static void testFiclone(void)
{
#ifdef __linux__
    sh(@"mkdir -p clone; head -c 262144 /dev/urandom > clone/data.bin; chmod 640 clone/data.bin;"
        "touch -d 2022-05-06 clone/data.bin; echo '#!/bin/sh' > clone/tool; chmod 4755 clone/tool");
    BOOL hasXattr = (setxattr([at(@"clone/data.bin") fileSystemRepresentation], "user.note", "ok", 2, 0) == 0);

    // 1. Pass-through mode attempts FICLONE and falls back cleanly on tmpfs/non-CoW storage.
    ficloneMode = 0; ficloneAttempts = 0; ficloneSuccesses = 0;
    assert(![job(FilesCopy, at(@"clone/data.bin"), at(@"clone/pass.bin")) run]);
    assert(ficloneAttempts > 0);
    sh(@"cmp clone/data.bin clone/pass.bin; test \"$(stat -c %a%Y clone/pass.bin)\" = \"$(stat -c %a%Y clone/data.bin)\"");
    if (hasXattr) {
        char val[16] = {0};
        ssize_t n = getxattr([at(@"clone/pass.bin") fileSystemRepresentation], "user.note", val, sizeof val);
        assert(n == 2 && !memcmp(val, "ok", 2));
    }

    // 2. Simulated FICLONE success preserves bytes, xattrs, mtime, strips setuid, and supports Undo.
    ficloneMode = 1; ficloneAttempts = 0; ficloneSuccesses = 0;
    FilesTransfer *copy = job(FilesCopy, at(@"clone"), at(@"clone-cow"));
    assert(![copy run]);
    assert(ficloneAttempts >= 2 && ficloneSuccesses >= 2);
    sh(@"cmp clone/data.bin clone-cow/data.bin; test \"$(stat -c %a%Y clone-cow/data.bin)\" = \"$(stat -c %a%Y clone/data.bin)\";"
        "test \"$(stat -c %a clone-cow/tool)\" = 755");
    if (hasXattr) {
        char val[16] = {0};
        ssize_t n = getxattr([at(@"clone-cow/data.bin") fileSystemRepresentation], "user.note", val, sizeof val);
        assert(n == 2 && !memcmp(val, "ok", 2));
    }
    assert(copy->undo && ![copy->undo run] && !there(at(@"clone-cow")));

    // 3. Fallback errnos copy cleanly without failing.
    int fallbacks[] = { EXDEV, EOPNOTSUPP, EINVAL, EPERM };
    for (size_t i = 0; i < sizeof fallbacks / sizeof *fallbacks; i++) {
        ficloneMode = -fallbacks[i]; ficloneAttempts = 0; ficloneSuccesses = 0;
        NSString *dst = at([NSString stringWithFormat:@"clone/fb-%zu.bin", i]);
        assert(![job(FilesCopy, at(@"clone/data.bin"), dst) run]);
        assert(ficloneAttempts == 1 && ficloneSuccesses == 0);
        sh([NSString stringWithFormat:@"cmp clone/data.bin clone/fb-%zu.bin", i]);
    }

    // 4. Space exhaustion stops immediately with a plain-language error and leaves no stage folder.
    ficloneMode = -ENOSPC; ficloneAttempts = 0; ficloneSuccesses = 0;
    NSString *said = [job(FilesCopy, at(@"clone/data.bin"), at(@"clone/full.bin")) run];
    assert(ficloneAttempts == 1 && ficloneSuccesses == 0);
    assert(says(said, @"There isn’t enough room") && !there(at(@"clone/full.bin")));
    for (NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:at(@"clone") error:NULL])
        assert(![name hasPrefix:@".lumen-"]);
    ficloneMode = 0;
    sh(@"rm -r clone");
#endif
}

int main(void)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    char folder[] = "/tmp/tree-XXXXXX";
    assert(mkdtemp(folder) && !chmod(folder,0755));
    base = [[NSString alloc] initWithUTF8String:folder];
    setenv("XDG_DATA_HOME",[at(@"data") fileSystemRepresentation],1);
    setenv("LUMEN_TRASH",[at(@"data/Trash/files") fileSystemRepresentation],1);
    sh(@"mkdir -p data/Trash/files data/Trash/info");
    testLinks();
    testLeftBehind();
    testStrangeNames();
    testTrashLinks();
    testMoves();
    testRoom();
    testStops();
    testNames();
    testTrash();
    testFiclone();
    testClosed();
    treeDiscard(base);
    assert(!there(base));
    puts("Links, other drives, room, stopping, names, Trash and closed folders passed");
    [pool drain];
    return 0;
}
