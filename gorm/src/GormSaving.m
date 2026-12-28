// SPDX-License-Identifier: GPL-2.0-or-later
#import "GormSaving.h"
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

static NSString *reasonFor(int code) {
    switch (code) {
        case ENOSPC: case EDQUOT: return @"There is no space left on this drive. Make some space, or choose File → Save As… and save somewhere else.";
        case EACCES: case EPERM: case EROFS: return @"This folder can’t be changed. Choose File → Save As… and save somewhere else.";
        case ENOENT: return @"The folder it was in has moved or is gone. Choose File → Save As… and save somewhere else.";
        default: return @"The drive did not take it. Check that it is connected, or choose File → Save As… and save somewhere else.";
    }
}
static BOOL writeWhole(NSString *path, NSData *data) {
    int fd = open([path fileSystemRepresentation],O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0666);
    if (fd < 0) return NO;
    const char *bytes = [data bytes];
    size_t left = [data length];
    while (left) {
        ssize_t n = write(fd,bytes,left);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { if (!n) errno = EIO; break; }
        bytes += n; left -= n;
    }
    BOOL ok = !left && !fsync(fd);
    int code = errno;
    if (close(fd) && ok) { ok = NO; code = errno; }
    if (!ok) unlink([path fileSystemRepresentation]);
    errno = code;
    return ok;
}
static void syncFolder(NSString *directory) {
    int fd = open([directory fileSystemRepresentation],O_RDONLY|O_DIRECTORY|O_CLOEXEC);
    if (fd >= 0) { fsync(fd); close(fd); }
}
static NSString *stage(NSString *name) { return [@".lumen-" stringByAppendingString:name]; }

@implementation GormSaving
+ (NSError *)error:(NSString *)title because:(NSString *)reason {
    return [NSError errorWithDomain:NSCocoaErrorDomain code:0 userInfo:[NSDictionary dictionaryWithObjectsAndKeys:
        title,NSLocalizedDescriptionKey,reason,NSLocalizedRecoverySuggestionErrorKey,nil]];
}
+ (NSString *)stampOfPath:(NSString *)path {
    struct stat st;
    if (!path || stat([path fileSystemRepresentation],&st)) return nil;
    NSArray *names = [NSArray arrayWithObject:@""];
    if (S_ISDIR(st.st_mode)) names = [[[NSFileManager defaultManager] contentsOfDirectoryAtPath:path error:NULL]
        sortedArrayUsingSelector:@selector(compare:)];
    NSMutableString *stamp = [NSMutableString string];
    for (NSString *name in names) {
        if ([name hasPrefix:@"."] || stat([[path stringByAppendingPathComponent:name] fileSystemRepresentation],&st)
            || !S_ISREG(st.st_mode)) continue;
        [stamp appendFormat:@"%@ %lld %lld %ld\n",name,(long long)st.st_size,(long long)st.st_mtim.tv_sec,(long)st.st_mtim.tv_nsec];
    }
    return stamp;
}
+ (BOOL)write:(NSFileWrapper *)wrapper toPath:(NSString *)path error:(NSError **)error {
    NSFileManager *files = [NSFileManager defaultManager];
    NSString *title = [NSString stringWithFormat:@"“%@” was not saved",[path lastPathComponent]];
    path = [path stringByResolvingSymlinksInPath];
    BOOL isFolder = NO, exists = [files fileExistsAtPath:path isDirectory:&isFolder], folder = [wrapper isDirectory];
    if (exists && isFolder != folder) {
        if (error) *error = [self error:title because:@"Something else has that name. Choose File → Save As… and another name."];
        return NO;
    }
    // Folders inside the package belong to other tools, such as version control. They stay as they are.
    NSString *home = folder ? path : [path stringByDeletingLastPathComponent];
    NSMutableDictionary *contents = [NSMutableDictionary dictionary];
    if (folder) {
        NSDictionary *inside = [wrapper fileWrappers];
        for (NSString *name in inside)
            if ([[inside objectForKey:name] isRegularFile]) [contents setObject:[[inside objectForKey:name] regularFileContents] forKey:name];
    } else if ([wrapper regularFileContents]) [contents setObject:[wrapper regularFileContents] forKey:[path lastPathComponent]];

    BOOL ok = [contents count] && (exists || !folder || !mkdir([path fileSystemRepresentation],0777));
    int code = ok ? 0 : [contents count] ? errno : EIO;
    for (NSString *name in contents) {
        if (!ok) break;
        NSString *staged = [home stringByAppendingPathComponent:stage(name)], *final = [home stringByAppendingPathComponent:name];
        struct stat st;
        // Left by a save that was cut off.
        unlink([staged fileSystemRepresentation]);
        ok = writeWhole(staged,[contents objectForKey:name]);
        if (!ok) code = errno;
        else if (!stat([final fileSystemRepresentation],&st)) chmod([staged fileSystemRepresentation],st.st_mode & 0777);
    }
    if (ok) {
        // The objects come last: until then the package opens as it was.
        NSMutableArray *names = [NSMutableArray arrayWithArray:[[contents allKeys] sortedArrayUsingSelector:@selector(compare:)]];
        if ([names containsObject:@"objects.gorm"]) { [names removeObject:@"objects.gorm"]; [names addObject:@"objects.gorm"]; }
        for (NSString *name in names)
            if (rename([[home stringByAppendingPathComponent:stage(name)] fileSystemRepresentation],
                       [[home stringByAppendingPathComponent:name] fileSystemRepresentation])) { ok = NO; code = errno; break; }
        syncFolder(home);
    }
    if (!ok) {
        for (NSString *name in contents) unlink([[home stringByAppendingPathComponent:stage(name)] fileSystemRepresentation]);
        if (!exists && folder) rmdir([path fileSystemRepresentation]);
        if (error) *error = [self error:title because:reasonFor(code)];
        return NO;
    }
    // Pictures and sounds that were taken out of the interface.
    if (folder && exists) for (NSString *name in [files contentsOfDirectoryAtPath:path error:NULL]) {
        NSString *old = [path stringByAppendingPathComponent:name];
        struct stat st;
        if (![name hasPrefix:@"."] && ![contents objectForKey:name] && !lstat([old fileSystemRepresentation],&st) && S_ISREG(st.st_mode))
            unlink([old fileSystemRepresentation]);
    }
    return YES;
}
+ (BOOL)keepOtherVersionOf:(NSString *)path error:(NSError **)error {
    NSFileManager *files = [NSFileManager defaultManager];
    NSString *stem = [path stringByDeletingPathExtension], *beside = nil;
    for (int i=2; i<1000 && !beside; i++) {
        NSString *name = [[stem stringByAppendingFormat:@" (%d)",i] stringByAppendingPathExtension:[path pathExtension]];
        if (![files fileExistsAtPath:name]) beside = name;
    }
    if (!beside) return NO;
    if (NSRunAlertPanel([NSString stringWithFormat:@"Another app also changed “%@”",[path lastPathComponent]],
        @"Save puts your version in the file, and keeps the other one beside it as “%@”.",@"Save",@"Cancel",nil,
        [beside lastPathComponent]) != NSAlertDefaultReturn) {
        if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil];
        return NO;
    }
    NSError *problem = nil;
    if ([files copyItemAtPath:path toPath:beside error:&problem]) return YES;
    int code = errno;
    [files removeItemAtPath:beside error:NULL];
    if (error) *error = [self error:[NSString stringWithFormat:@"“%@” was not saved",[path lastPathComponent]] because:reasonFor(code)];
    return NO;
}
@end
