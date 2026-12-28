// SPDX-License-Identifier: GPL-2.0-or-later
#import "StoreAPTBackend.h"
#import "StorePlan.h"
#import "../kit/LumenFormats.h"
#import "../kit/LumenTask.h"
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <unistd.h>

// Guarantee standard file descriptors 0..2 are occupied before GNUstep
// initializes NSThread's performSelectorOnMainThread wakeup pipe. If a session
// launcher leaves fd 0 closed, pipe() would otherwise assign fd 0 to GNUstep's
// internal non-blocking pipe, where any child inheriting stdin (such as
// libapt-pkg's SetNonBlock(0, true)) could strip O_NONBLOCK and deadlock main.
__attribute__((constructor))
static void storeEnsureStandardDescriptors(void) {
    for (int fd = 0; fd <= 2; fd++) {
        if (fcntl(fd, F_GETFD) < 0 && errno == EBADF) {
            int nullFd = open("/dev/null", fd == 0 ? O_RDONLY : O_WRONLY);
            if (nullFd >= 0 && nullFd != fd) {
                dup2(nullFd, fd);
                close(nullFd);
            }
        }
    }
}

@interface StoreTaskResult : NSObject {
    int status;
    NSData *stdoutData;
    NSData *stderrData;
}
- (int)status;
- (NSData *)stdoutData;
- (NSData *)stderrData;
- (NSString *)stdoutString;
- (NSString *)combinedOutput;
+ (StoreTaskResult *)runExecutable:(NSString *)path arguments:(NSArray *)args;
+ (StoreTaskResult *)runOnce:(NSString *)path arguments:(NSArray *)args;
@end

@implementation StoreTaskResult
- (void)dealloc {
    [stdoutData release];
    [stderrData release];
    [super dealloc];
}
- (int)status { return status; }
- (NSData *)stdoutData { return stdoutData ?: [NSData data]; }
- (NSData *)stderrData { return stderrData ?: [NSData data]; }
- (NSString *)stdoutString {
    if (![stdoutData length]) return @"";
    NSString *s = [[[NSString alloc] initWithData:stdoutData encoding:NSUTF8StringEncoding] autorelease];
    if (!s) s = [[[NSString alloc] initWithData:stdoutData encoding:NSISOLatin1StringEncoding] autorelease];
    return s ?: @"";
}
- (NSString *)combinedOutput {
    NSMutableString *out = [NSMutableString string];
    NSString *o = [self stdoutString];
    if ([o length]) [out appendString:o];
    if ([stderrData length]) {
        NSString *e = [[[NSString alloc] initWithData:stderrData encoding:NSUTF8StringEncoding] autorelease];
        if (!e) e = [[[NSString alloc] initWithData:stderrData encoding:NSISOLatin1StringEncoding] autorelease];
        if ([e length]) {
            if ([out length] && ![out hasSuffix:@"\n"]) [out appendString:@"\n"];
            [out appendString:e];
        }
    }
    return out;
}

+ (StoreTaskResult *)runExecutable:(NSString *)path arguments:(NSArray *)args {
    // Everything run here only reads, so what got lost is asked again.
    StoreTaskResult *res = nil;
    for (int tries = 0; tries < 5 && (!res || res->status < 0); tries++) res = [self runOnce:path arguments:args];
    return res;
}

+ (StoreTaskResult *)runOnce:(NSString *)path arguments:(NSArray *)args {
    StoreTaskResult *res = [[[StoreTaskResult alloc] init] autorelease];
    res->status = 127;
    if (!path || ![[NSFileManager defaultManager] isExecutableFileAtPath:path]) {
        NSString *msg = [NSString stringWithFormat:@"Executable not found: %@", path ?: @"(null)"];
        res->stderrData = [[msg dataUsingEncoding:NSUTF8StringEncoding] retain];
        return res;
    }

    NSTask *task = [[[NSTask alloc] init] autorelease];
    NSPipe *outPipe = [NSPipe pipe];
    NSPipe *errPipe = [NSPipe pipe];
    [task setLaunchPath:path];
    [task setArguments:args ?: [NSArray array]];
    [task setStandardInput:[NSFileHandle fileHandleWithNullDevice]];
    [task setStandardOutput:outPipe];
    [task setStandardError:errPipe];
    NSMutableDictionary *env = [NSMutableDictionary dictionaryWithDictionary:[[NSProcessInfo processInfo] environment]];
    [env setObject:@"C.UTF-8" forKey:@"LC_ALL"];
    [env setObject:@"C.UTF-8" forKey:@"LANG"];
    [env setObject:@"noninteractive" forKey:@"DEBIAN_FRONTEND"];
    [task setEnvironment:env];

    NS_DURING
        [task launch];
        // Drain both pipes concurrently using poll/read on file descriptors to prevent deadlocks
        // on large outputs (e.g. 59 MB APT Packages catalog).
        int outFd = [[outPipe fileHandleForReading] fileDescriptor];
        int errFd = [[errPipe fileHandleForReading] fileDescriptor];
        NSMutableData *outBuf = [NSMutableData data];
        NSMutableData *errBuf = [NSMutableData data];
        BOOL outOpen = YES, errOpen = YES;
        char chunk[65536];
        while (outOpen || errOpen) {
            fd_set rfds;
            FD_ZERO(&rfds);
            int maxfd = -1;
            if (outOpen) { FD_SET(outFd, &rfds); if (outFd > maxfd) maxfd = outFd; }
            if (errOpen) { FD_SET(errFd, &rfds); if (errFd > maxfd) maxfd = errFd; }
            int ready = select(maxfd + 1, &rfds, NULL, NULL, NULL);
            if (ready < 0) {
                if (errno == EINTR) continue;
                break;
            }
            if (outOpen && FD_ISSET(outFd, &rfds)) {
                ssize_t n = read(outFd, chunk, sizeof(chunk));
                if (n > 0) [outBuf appendBytes:chunk length:(NSUInteger)n];
                else outOpen = NO;
            }
            if (errOpen && FD_ISSET(errFd, &rfds)) {
                ssize_t n = read(errFd, chunk, sizeof(chunk));
                if (n > 0) [errBuf appendBytes:chunk length:(NSUInteger)n];
                else errOpen = NO;
            }
        }
        res->status = LMTaskEnded(task) ? [task terminationStatus] : -1;
        res->stdoutData = [outBuf retain];
        res->stderrData = [errBuf retain];
    NS_HANDLER
        NSString *msg = [NSString stringWithFormat:@"Failed to run %@: %@", path, [localException reason]];
        res->stderrData = [[msg dataUsingEncoding:NSUTF8StringEncoding] retain];
        res->status = 127;
    NS_ENDHANDLER
    return res;
}
@end

static NSString *trimWhitespace(NSString *s) {
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSString *stripSimpleHtml(NSString *raw) {
    if (![raw isKindOfClass:[NSString class]] || ![raw length]) return @"";
    NSMutableString *work = [NSMutableString stringWithString:raw];
    [work replaceOccurrencesOfString:@"<li>" withString:@"\n• " options:NSCaseInsensitiveSearch range:NSMakeRange(0, [work length])];
    [work replaceOccurrencesOfString:@"</p>" withString:@"\n" options:NSCaseInsensitiveSearch range:NSMakeRange(0, [work length])];
    [work replaceOccurrencesOfString:@"<br>" withString:@"\n" options:NSCaseInsensitiveSearch range:NSMakeRange(0, [work length])];
    [work replaceOccurrencesOfString:@"<br/>" withString:@"\n" options:NSCaseInsensitiveSearch range:NSMakeRange(0, [work length])];
    [work replaceOccurrencesOfString:@"<br />" withString:@"\n" options:NSCaseInsensitiveSearch range:NSMakeRange(0, [work length])];
    NSMutableString *out = [NSMutableString stringWithCapacity:[work length]];
    BOOL inTag = NO;
    for (NSUInteger i = 0; i < [work length]; i++) {
        unichar c = [work characterAtIndex:i];
        if (c == '<') { inTag = YES; continue; }
        if (c == '>') { inTag = NO; continue; }
        if (!inTag) [out appendFormat:@"%C", c];
    }
    [out replaceOccurrencesOfString:@"&amp;" withString:@"&" options:0 range:NSMakeRange(0, [out length])];
    [out replaceOccurrencesOfString:@"&lt;" withString:@"<" options:0 range:NSMakeRange(0, [out length])];
    [out replaceOccurrencesOfString:@"&gt;" withString:@">" options:0 range:NSMakeRange(0, [out length])];
    [out replaceOccurrencesOfString:@"&quot;" withString:@"\"" options:0 range:NSMakeRange(0, [out length])];
    [out replaceOccurrencesOfString:@"&#39;" withString:@"'" options:0 range:NSMakeRange(0, [out length])];
    NSMutableArray *lines = [NSMutableArray array];
    for (NSString *line in [out componentsSeparatedByString:@"\n"]) {
        NSString *t = trimWhitespace(line);
        if ([t length]) [lines addObject:t];
    }
    return [lines componentsJoinedByString:@"\n"];
}

static NSString *jsonString(NSDictionary *dict, NSString *key) {
    id val = [dict objectForKey:key];
    return [val isKindOfClass:[NSString class]] ? trimWhitespace(val) : @"";
}

static void applyFirmwareFlagsAndProblems(StoreFirmwareDevice *dev, NSDictionary *dict) {
    NSArray *flags = [dict objectForKey:@"Flags"];
    if ([flags isKindOfClass:[NSArray class]]) {
        for (id item in flags) {
            if (![item isKindOfClass:[NSString class]]) continue;
            NSString *f = [(NSString *)item lowercaseString];
            if ([f isEqual:@"updatable"] || [f isEqual:@"updatable-hidden"] || [f isEqual:@"supported"])
                [dev setUpdatable:YES];
            if ([f isEqual:@"needs-reboot"] || [f isEqual:@"only-offline"])
                [dev setNeedsReboot:YES];
            if ([f isEqual:@"needs-shutdown"]) {
                [dev setNeedsShutdown:YES];
                [dev setNeedsReboot:YES];
            }
            if ([f isEqual:@"require-ac"])
                [dev setRequiresAC:YES];
        }
    }
    NSArray *probs = [dict objectForKey:@"Problems"];
    if ([probs isKindOfClass:[NSArray class]]) {
        NSMutableArray *clean = [NSMutableArray array];
        for (id item in probs) {
            if (![item isKindOfClass:[NSString class]]) continue;
            NSString *p = [(NSString *)item lowercaseString];
            if ([p length]) [clean addObject:p];
            if ([p rangeOfString:@"ac-power"].location != NSNotFound || [p isEqual:@"power-too-low"]) {
                [dev setRequiresAC:YES];
                [dev setACPowerMissing:YES];
            }
        }
        if ([clean count]) [dev setProblems:clean];
    }
}

static void applyFirmwareRelease(StoreFirmwareDevice *dev, NSDictionary *rel) {
    if (![rel isKindOfClass:[NSDictionary class]]) return;
    NSString *ver = jsonString(rel, @"Version");
    if (![ver length]) return;
    [dev setUpdateVersion:ver];
    [dev setUpdatable:YES];
    NSString *sum = jsonString(rel, @"Summary");
    NSString *desc = stripSimpleHtml(jsonString(rel, @"Description"));
    if ([sum length] && [desc length] && ![desc isEqual:sum]) {
        [dev setUpdateSummary:[NSString stringWithFormat:@"%@\n%@", sum, desc]];
    } else if ([desc length]) {
        [dev setUpdateSummary:desc];
    } else if ([sum length]) {
        [dev setUpdateSummary:sum];
    }
    NSString *urg = jsonString(rel, @"Urgency");
    if ([urg length]) [dev setUpdateUrgency:urg];
    NSString *rem = jsonString(rel, @"RemoteId");
    if ([rem length]) [dev setUpdateRemote:rem];
    id sz = [rel objectForKey:@"Size"];
    if ([sz respondsToSelector:@selector(longLongValue)]) [dev setUpdateSizeBytes:[sz longLongValue]];
    NSArray *checks = [rel objectForKey:@"Checksum"];
    if ([checks isKindOfClass:[NSArray class]]) {
        for (id c in checks) {
            if ([c isKindOfClass:[NSString class]] && [(NSString *)c length] == 64) {
                [dev setUpdateChecksum:c];
                break;
            }
        }
        if (![[dev updateChecksum] length] && [checks count] && [[checks objectAtIndex:0] isKindOfClass:[NSString class]]) {
            [dev setUpdateChecksum:[checks objectAtIndex:0]];
        }
    }
    applyFirmwareFlagsAndProblems(dev, rel);
}

static StoreFirmwareDevice *firmwareDeviceFromJSON(NSDictionary *dict) {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    NSString *devId = jsonString(dict, @"DeviceId");
    NSString *name = jsonString(dict, @"Name");
    if (![name length] || ![devId length]) return nil;
    StoreFirmwareDevice *dev = [[[StoreFirmwareDevice alloc] init] autorelease];
    [dev setDeviceId:devId];
    [dev setName:name];
    [dev setVendor:jsonString(dict, @"Vendor")];
    [dev setSummary:jsonString(dict, @"Summary")];
    [dev setPlugin:jsonString(dict, @"Plugin")];
    NSArray *protos = [dict objectForKey:@"Protocols"];
    if ([protos isKindOfClass:[NSArray class]] && [protos count] && [[protos objectAtIndex:0] isKindOfClass:[NSString class]]) {
        [dev setProtocol:[protos objectAtIndex:0]];
    }
    [dev setCurrentVersion:jsonString(dict, @"Version")];
    applyFirmwareFlagsAndProblems(dev, dict);
    NSArray *releases = [dict objectForKey:@"Releases"];
    if ([releases isKindOfClass:[NSArray class]] && [releases count]) {
        applyFirmwareRelease(dev, [releases objectAtIndex:0]);
    }
    return dev;
}

static BOOL isBenignFwupdEnvironmentOutput(NSString *text) {
    NSString *low = [(text ?: @"") lowercaseString];
    return [low rangeOfString:@"no updatable devices"].location != NSNotFound ||
           [low rangeOfString:@"no supported devices"].location != NSNotFound ||
           [low rangeOfString:@"no devices found"].location != NSNotFound ||
           [low rangeOfString:@"no updates"].location != NSNotFound ||
           [low rangeOfString:@"nothing to do"].location != NSNotFound ||
           [low rangeOfString:@"failed to connect to daemon"].location != NSNotFound ||
           [low rangeOfString:@"could not connect"].location != NSNotFound ||
           [low rangeOfString:@"org.freedesktop.fwupd"].location != NSNotFound ||
           [low rangeOfString:@"system bus"].location != NSNotFound ||
           [low rangeOfString:@"dbus"].location != NSNotFound;
}

static NSInteger compareFirmwareByDeviceId(id a, id b, void *ctx) {
    (void)ctx;
    return [[(StoreFirmwareDevice *)a deviceId] compare:[(StoreFirmwareDevice *)b deviceId]];
}

static NSInteger compareFirmwareForDisplay(id a, id b, void *ctx) {
    (void)ctx;
    StoreFirmwareDevice *da = (StoreFirmwareDevice *)a;
    StoreFirmwareDevice *db = (StoreFirmwareDevice *)b;
    if ([da hasUpdate] != [db hasUpdate]) return [da hasUpdate] ? NSOrderedAscending : NSOrderedDescending;
    NSComparisonResult cmp = [[da name] caseInsensitiveCompare:[db name]];
    if (cmp != NSOrderedSame) return cmp;
    return [[da deviceId] compare:[db deviceId]];
}

static NSString *canonicalFirmwarePlan(NSArray *devices) {
    NSArray *sorted = [devices sortedArrayUsingFunction:compareFirmwareByDeviceId context:NULL];
    NSMutableString *plan = [NSMutableString string];
    for (StoreFirmwareDevice *dev in sorted) {
        if (![dev hasUpdate]) continue;
        if (![StoreValidators isValidFirmwareDeviceId:[dev deviceId]] ||
            ![StoreValidators isValidFirmwareVersion:[dev currentVersion]] ||
            ![StoreValidators isValidFirmwareVersion:[dev updateVersion]]) continue;
        [plan appendFormat:@"Fwupd %@ %@ %@\n", [dev deviceId], [dev currentVersion], [dev updateVersion]];
    }
    return plan;
}

static NSString *makeStringFromBytes(const char *p, size_t len) {
    while (len > 0 && (*p == ' ' || *p == '\t')) { p++; len--; }
    while (len > 0 && (p[len - 1] == '\r' || p[len - 1] == '\n' || p[len - 1] == ' ')) { len--; }
    if (len == 0) return @"";
    NSString *s = [[[NSString alloc] initWithBytes:p length:len encoding:NSUTF8StringEncoding] autorelease];
    if (!s) s = [[[NSString alloc] initWithBytes:p length:len encoding:NSISOLatin1StringEncoding] autorelease];
    return s ?: @"";
}

static NSString *fileDigest(NSString *path, off_t limit) {
    struct stat st;
    if (![path isAbsolutePath] || lstat([path fileSystemRepresentation], &st) ||
        !S_ISREG(st.st_mode) || st.st_size <= 0 || st.st_size > limit) return nil;
    StoreTaskResult *r = [StoreTaskResult runExecutable:@"/usr/bin/sha256sum"
        arguments:[NSArray arrayWithObjects:@"--", path, nil]];
    NSString *sum = [r stdoutString];
    if ([r status] || [sum length] < 64 || [sum hasPrefix:@"\\"]) return nil;
    return [sum substringToIndex:64];
}

// Pictures come from outside, and a small file can claim to be a picture of any
// size. Its header is read first: only a PNG or JPEG of up to 16 million
// points is handed to the decoder.
NSImage *StoreBoundedImage(NSData *data) {
    const unsigned char *b = [data bytes];
    NSUInteger length = [data length];
    unsigned long long wide = 0, high = 0;
    if (length > 24 && !memcmp(b, "\x89PNG\r\n\x1a\n", 8) && !memcmp(b + 12, "IHDR", 4)) {
        wide = ((unsigned long long)b[16] << 24) | b[17] << 16 | b[18] << 8 | b[19];
        high = ((unsigned long long)b[20] << 24) | b[21] << 16 | b[22] << 8 | b[23];
    } else if (length > 4 && b[0] == 0xff && b[1] == 0xd8) {
        for (NSUInteger at = 2; at + 9 < length && b[at] == 0xff;) {
            unsigned char kind = b[at + 1];
            if (kind == 0xff) { at++; continue; }
            if (kind >= 0xc0 && kind <= 0xcf && kind != 0xc4 && kind != 0xc8 && kind != 0xcc) {
                high = b[at + 5] << 8 | b[at + 6];
                wide = b[at + 7] << 8 | b[at + 8];
                break;
            }
            at += 2 + (b[at + 2] << 8 | b[at + 3]);
        }
    }
    if (!wide || !high || wide * high > 16000000) return nil;
    return [[[NSImage alloc] initWithData:data] autorelease];
}

// This account's own cache folder, never a shared one: another account must
// not be able to choose what Store shows or where it writes.
static NSString *pictureCache(void) {
    const char *given = getenv("XDG_CACHE_HOME");
    const char *home = getenv("HOME");
    NSString *base = given && given[0] == '/' ? [NSString stringWithUTF8String:given]
        : [home && home[0] == '/' ? [NSString stringWithUTF8String:home] : NSHomeDirectory()
            stringByAppendingPathComponent:@".cache"];
    return [base stringByAppendingPathComponent:@"lumenstep/store/screenshots"];
}

static NSTimeInterval fileAge(NSString *path) {
    NSDate *changed = [[[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL] fileModificationDate];
    return changed ? -[changed timeIntervalSinceNow] : 0;
}

static NSString *sourcePath(NSString *repo) {
    return [NSString stringWithFormat:@"/etc/apt/sources.list.d/lumen-store-%@.sources", repo];
}

// Whether another program is changing packages at this moment: it holds the
// lock every package manager takes first. Only root may open that file, but
// anyone may see its number and the kernel's list of locks. The file system
// is not compared, because Btrfs names it differently in the two places.
static BOOL packageSystemBusy(void) {
    struct stat lock;
    if (stat("/var/lib/dpkg/lock-frontend", &lock)) return NO;
    NSString *number = [NSString stringWithFormat:@"%llu", (unsigned long long)lock.st_ino];
    NSString *locks = [NSString stringWithContentsOfFile:@"/proc/locks" encoding:NSUTF8StringEncoding error:NULL];
    for (NSString *line in [locks componentsSeparatedByString:@"\n"])
        for (NSString *word in [line componentsSeparatedByString:@" "]) {
            NSArray *file = [word componentsSeparatedByString:@":"];
            if ([file count] == 3 && [[file lastObject] isEqual:number]) return YES;
        }
    return NO;
}

// An installation that was cut off, by a power cut or a crash, as dpkg's own
// records tell it. Nil when the packages are whole, and nil while another
// program is at work, because half-way is then where they should be.
//   journal  dpkg's note of a run that never ended: until it is cleared,
//            APT refuses every change
//   setUp    packages that are unpacked and were never set up, or whose
//            setup did not end. Setting them up finishes them.
//   repair   packages that setting up cannot finish, named as APT is told of
//            them: "name" is only partly there and is installed again,
//            "name-" was being removed and is removed
// The helper reads the same records as root and decides by them, not by this.
static NSDictionary *unfinishedState(void) {
    BOOL journal = NO;
    NSCharacterSet *other = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet];
    for (NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:@"/var/lib/dpkg/updates" error:NULL])
        journal |= [name length] && [name rangeOfCharacterFromSet:other].location == NSNotFound;
    StoreTaskResult *listed = [StoreTaskResult runExecutable:@"/usr/bin/dpkg-query"
        arguments:[NSArray arrayWithObjects:@"-W", @"-f=${db:Status-Abbrev}\t${binary:Package}\n", nil]];
    NSMutableArray *setUp = [NSMutableArray array], *repair = [NSMutableArray array];
    for (NSString *line in [[listed stdoutString] componentsSeparatedByString:@"\n"]) {
        // Three letters: what is wanted, what is there, and R for "install again".
        NSRange tab = [line rangeOfString:@"\t"];
        if (tab.location < 3 || tab.location == NSNotFound) continue;
        unichar want = [line characterAtIndex:0], state = [line characterAtIndex:1];
        NSString *name = [line substringFromIndex:NSMaxRange(tab)];
        BOOL pending = state == 'U' || state == 'F' || state == 'W' || state == 't';
        BOOL again = [line characterAtIndex:2] == 'R';
        BOOL leaving = !again && (want == 'r' || want == 'p') && (pending || state == 'H');
        if (leaving) [repair addObject:[name stringByAppendingString:@"-"]];
        else if (again || state == 'H') [repair addObject:name];
        else if (pending) [setUp addObject:name];
    }
    if ((!journal && ![setUp count] && ![repair count]) || packageSystemBusy()) return nil;
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:journal], @"journal",
        setUp, @"setUp", repair, @"repair", nil];
}

static StoreTaskResult *simulateTargets(NSString *action, NSArray *targets) {
    NSMutableArray *args = [NSMutableArray arrayWithObjects:@"-s", @"--no-show-upgraded",
        @"-o", @"APT::Get::AllowUnauthenticated=false",
        @"-o", @"Acquire::AllowInsecureRepositories=false",
        @"-o", @"Acquire::AllowDowngradeToInsecureRepositories=false", nil];
    NSArray *repair = [action isEqual:@"repair"] || [action isEqual:@"install-deb"]
        ? [unfinishedState() objectForKey:@"repair"] : nil;
    // What setting up could not finish, put right by APT: the packages named
    // are installed again or removed, and it decides the rest. The helper
    // names them from its own reading of dpkg's records.
    if ([action isEqual:@"repair"]) {
        [args addObject:@"--fix-broken"];
        if ([repair count]) [args addObject:@"--reinstall"];
        [args addObject:@"install"];
        if ([repair count]) [args addObject:@"--"];
        [args addObjectsFromArray:repair];
        return [StoreTaskResult runExecutable:@"/usr/bin/apt-get" arguments:args];
    }
    // A package that is only partly there and that no source has can be
    // installed again from its file, if APT is told the file is not "already
    // the newest version". The helper adds this by the same rule.
    for (NSString *name in repair) if (![name hasSuffix:@"-"]) {
        [args addObject:@"--reinstall"];
        break;
    }
    // Update All: every update at once, and APT's upgrade never removes a package.
    if ([action isEqual:@"upgrade-all"]) {
        [args addObjectsFromArray:[NSArray arrayWithObjects:@"--no-remove", @"--with-new-pkgs", @"upgrade", nil]];
        return [StoreTaskResult runExecutable:@"/usr/bin/apt-get" arguments:args];
    }
    if ([action isEqual:@"upgrade-pkg"]) [args addObject:@"--only-upgrade"];
    [args addObject:[action isEqual:@"remove-pkg"] ? @"remove" : @"install"];
    [args addObject:@"--"];
    [args addObjectsFromArray:targets];
    return [StoreTaskResult runExecutable:@"/usr/bin/apt-get" arguments:args];
}

static StoreTaskResult *simulation(NSString *action, NSString *target) {
    return simulateTargets(action, target ? [NSArray arrayWithObject:target] : nil);
}

static NSString *planRecords(NSString *output) {
    NSMutableString *plan = [NSMutableString string];
    for (NSString *line in [output componentsSeparatedByString:@"\n"])
        if (store_plan_record([line UTF8String])) [plan appendFormat:@"%@\n", line];
    return plan;
}

// Updates APT leaves alone in an upgrade, because installing them would remove
// something. apt-get names them on indented lines under one heading.
static NSArray *keptBackPackages(NSString *output) {
    NSMutableArray *names = [NSMutableArray array];
    BOOL listing = NO;
    for (NSString *line in [output componentsSeparatedByString:@"\n"]) {
        if ([line hasPrefix:@"The following packages have been kept back:"] || [line hasPrefix:@"Not upgrading:"]) {
            listing = YES;
        } else if (listing && [line hasPrefix:@"  "]) {
            for (NSString *name in [line componentsSeparatedByString:@" "])
                if ([StoreValidators isValidPackageName:name]) [names addObject:name];
        } else listing = NO;
    }
    return names;
}

// "name [old] (new source [arch])" from an Inst record.
static NSString *entryName(NSString *entry) {
    return [[entry componentsSeparatedByString:@" "] firstObject] ?: @"";
}
static NSString *entryArchitecture(NSString *entry) {
    NSRange open = [entry rangeOfString:@"[" options:NSBackwardsSearch];
    NSRange close = [entry rangeOfString:@"]" options:NSBackwardsSearch];
    if (open.location == NSNotFound || close.location == NSNotFound || close.location < open.location) return @"";
    return [entry substringWithRange:NSMakeRange(NSMaxRange(open), close.location - NSMaxRange(open))];
}

static void parseAptSimulation(StoreTaskResult *result, StoreTransactionPreview *preview) {
    NSString *output = [result combinedOutput];
    [preview setPlan:planRecords([result stdoutString])];
    // From the bytes APT wrote, as the helper will work it out from its own.
    char digest[65];
    store_plan_digest([[result stdoutData] bytes], [[result stdoutData] length], digest);
    [preview setPlanDigest:[NSString stringWithUTF8String:digest]];
    NSMutableArray *installs = [NSMutableArray array];
    NSMutableArray *upgrades = [NSMutableArray array];
    NSMutableArray *removes = [NSMutableArray array];
    NSMutableArray *errors = [NSMutableArray array];
    NSString *downloadLine = @"";
    NSString *diskLine = @"";

    NSArray *lines = [output componentsSeparatedByString:@"\n"];
    for (NSString *raw in lines) {
        NSString *line = trimWhitespace(raw);
        if ([line hasPrefix:@"Inst "]) {
            NSString *rest = [line substringFromIndex:5];
            NSArray *parts = [rest componentsSeparatedByString:@" "];
            NSString *pkg = [parts count] > 0 ? [parts objectAtIndex:0] : @"";
            if ([pkg length]) {
                NSRange br = [rest rangeOfString:@" ["];
                NSRange par = [rest rangeOfString:@" ("];
                BOOL isUpgrade = (br.location != NSNotFound &&
                                  par.location != NSNotFound &&
                                  br.location < par.location);
                if (isUpgrade) {
                    [upgrades addObject:rest];
                } else {
                    [installs addObject:rest];
                }
            }
        } else if ([line hasPrefix:@"Remv "] || [line hasPrefix:@"Purg "]) {
            NSString *rest = [line substringFromIndex:5];
            if ([rest length]) [removes addObject:rest];
        } else if ([line hasPrefix:@"Need to get "]) {
            downloadLine = line;
        } else if ([line hasPrefix:@"After this operation"]) {
            diskLine = line;
        } else if ([line hasPrefix:@"E: "] || [line hasPrefix:@"Err:"]) {
            [errors addObject:line];
        }
    }
    [preview setToInstall:installs];
    [preview setToUpgrade:upgrades];
    [preview setToRemove:removes];
    [preview setDownloadSummary:downloadLine];
    [preview setDiskSummary:diskLine];
    [preview setRawOutput:output];
    if ([result status] || [errors count]) {
        if (![errors count]) [errors addObject:[output length] ? output : @"Store could not work out what needs to change."];
    } else if (!([installs count] + [removes count] + [upgrades count])) {
        [errors addObject:@"Nothing needs to change. It may already be installed."];
    }
    [preview setOk:![errors count]];
    if ([errors count]) {
        // What APT printed stays in rawOutput, for Show Details.
        NSString *said = [errors componentsJoinedByString:@"\n"];
        BOOL own = ![said hasPrefix:@"E: "] && ![said hasPrefix:@"Err:"] && ![said isEqual:output];
        [preview setErrorMessage:[StoreValidators plainReason:output] ?: [StoreValidators plainReason:said] ?:
            own ? said : @"Store could not work out what needs to change."];
    }
}

@implementation StoreAPTBackend

- (id)initWithDelegate:(id <StoreAPTBackendDelegate>)del {
    self = [super init];
    if (!self) return nil;
    delegate = del;

    NSFileManager *fm = [NSFileManager defaultManager];
    helperPath = [@"/usr/libexec/lumen-store-helper" retain];

    cacheDir = [pictureCache() retain];
    [fm createDirectoryAtPath:cacheDir withIntermediateDirectories:YES
        attributes:[NSDictionary dictionaryWithObject:[NSNumber numberWithInt:0700] forKey:NSFilePosixPermissions] error:NULL];

    struct stat st;
    allowFileRepos = (lstat("/etc/lumen-store/allow-file-repos", &st) == 0 &&
                      S_ISREG(st.st_mode) && st.st_uid == 0 && (st.st_mode & 0022) == 0);
    txLock = [[NSLock alloc] init];
    return self;
}

- (void)dealloc {
    [txLock release];
    [helperPath release];
    [cacheDir release];
    [super dealloc];
}

- (BOOL)allowFileRepos { return allowFileRepos; }
- (NSString *)helperPath { return helperPath; }

- (BOOL)requiresPolkitAuthorization {
    return [self authorizationRoute] == StoreAuthRoutePolkit;
}

- (BOOL)canCancelPendingAuthorization {
    BOOL canCancel = NO;
    [txLock lock];
    canCancel = (activeTxTask != nil && !activeTxHelperStarted && !activeTxAuthCanceled);
    [txLock unlock];
    return canCancel;
}

- (BOOL)cancelPendingAuthorization {
    NSTask *toTerminate = nil;
    [txLock lock];
    if (activeTxTask != nil && !activeTxHelperStarted && !activeTxAuthCanceled) {
        activeTxAuthCanceled = YES;
        toTerminate = [[activeTxTask retain] autorelease];
    }
    [txLock unlock];
    if (!toTerminate) return NO;
    NS_DURING
        [toTerminate terminate];
    NS_HANDLER
    NS_ENDHANDLER
    return YES;
}

// A byte on the helper's line, once it has begun to set packages up, asks it
// to end the step that is running now and go on with the rest. The helper
// decides what that step is. A helper that has gone is no error here.
- (BOOL)stopSetupStep {
    BOOL asked = NO;
    [txLock lock];
    if (activeTxTask != nil && activeTxCommitted && activeTxCancelLine >= 0) {
        int flags = fcntl(activeTxCancelLine, F_GETFL);
        if (flags >= 0) fcntl(activeTxCancelLine, F_SETFL, flags | O_NONBLOCK);
        sig_t earlier = signal(SIGPIPE, SIG_IGN);
        asked = write(activeTxCancelLine, "S", 1) == 1;
        signal(SIGPIPE, earlier);
    }
    [txLock unlock];
    return asked;
}

// Closing the line is all there is to it. Nothing is assumed about the answer.
- (BOOL)cancelWaitingHelper {
    BOOL asked = NO;
    [txLock lock];
    if (activeTxTask != nil && activeTxListening && activeTxCancelLine >= 0) {
        close(activeTxCancelLine);
        activeTxCancelLine = -1;
        asked = YES;
    }
    [txLock unlock];
    return asked;
}

- (BOOL)didLastTransactionStartHelper { return lastTxHelperStarted; }
- (BOOL)didLastTransactionStartCommit { return lastTxCommitted; }
- (BOOL)wasLastTransactionCanceledBeforeAuth { return lastTxAuthCanceled && !lastTxHelperStarted; }

- (NSString *)fwupdmgrPath {
    if (getenv("LUMEN_STORE_TEST")) {
        const char *override = getenv("LUMEN_STORE_FWUPDMGR");
        if (override) {
            if (!strcmp(override, "none") || !override[0]) return nil;
            NSString *p = [NSString stringWithUTF8String:override];
            return [[NSFileManager defaultManager] isExecutableFileAtPath:p] ? p : nil;
        }
    }
    return [[NSFileManager defaultManager] isExecutableFileAtPath:@"/usr/bin/fwupdmgr"]
        ? @"/usr/bin/fwupdmgr" : nil;
}

- (BOOL)isFwupdInstalled {
    return [self fwupdmgrPath] != nil;
}

// --- Repository Parsing ---

- (NSArray *)readRepositories {
    NSMutableArray *repos = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray *paths = [NSMutableArray array];
    if ([fm fileExistsAtPath:@"/etc/apt/sources.list"]) {
        [paths addObject:@"/etc/apt/sources.list"];
    }
    NSArray *dirEntries = [fm contentsOfDirectoryAtPath:@"/etc/apt/sources.list.d" error:NULL];
    dirEntries = [dirEntries sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *entry in dirEntries) {
        if ([entry hasSuffix:@".sources"] || [entry hasSuffix:@".list"]) {
            [paths addObject:[@"/etc/apt/sources.list.d" stringByAppendingPathComponent:entry]];
        }
    }

    for (NSString *path in paths) {
        NSString *content = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
        if (!content) continue;
        NSString *fileName = [path lastPathComponent];
        BOOL managed = ([fileName hasPrefix:@"lumen-store-"] && [fileName hasSuffix:@".sources"]);
        NSString *repoId = @"";
        if (managed && [fileName length] > 20) {
            repoId = [fileName substringWithRange:NSMakeRange(12, [fileName length] - 20)];
        }

        if ([path hasSuffix:@".sources"]) {
            NSArray *stanzas = [content componentsSeparatedByString:@"\n\n"];
            for (NSString *stanza in stanzas) {
                NSMutableDictionary *fields = [NSMutableDictionary dictionary];
                NSString *lastKey = nil;
                for (NSString *rawLine in [stanza componentsSeparatedByString:@"\n"]) {
                    NSString *line = trimWhitespace(rawLine);
                    if (![line length] || [line hasPrefix:@"#"]) continue;
                    NSRange colon = [rawLine rangeOfString:@":"];
                    if (colon.location != NSNotFound && ![rawLine hasPrefix:@" "] && ![rawLine hasPrefix:@"\t"]) {
                        NSString *k = [trimWhitespace([rawLine substringToIndex:colon.location]) lowercaseString];
                        NSString *v = trimWhitespace([rawLine substringFromIndex:colon.location + 1]);
                        [fields setObject:v forKey:k];
                        lastKey = k;
                    } else if (lastKey) {
                        NSString *prev = [fields objectForKey:lastKey] ?: @"";
                        [fields setObject:[prev stringByAppendingFormat:@" %@", line] forKey:lastKey];
                    }
                }
                if (![[fields objectForKey:@"uris"] length]) continue;
                StoreRepository *r = [[[StoreRepository alloc] init] autorelease];
                [r setRepoId:repoId];
                [r setFilePath:path];
                [r setFormat:@"Deb822"];
                [r setUris:[fields objectForKey:@"uris"] ?: @""];
                [r setSuites:[fields objectForKey:@"suites"] ?: @""];
                [r setComponents:[fields objectForKey:@"components"] ?: @""];
                [r setSignedBy:[fields objectForKey:@"signed-by"] ?: @""];
                NSString *en = [[fields objectForKey:@"enabled"] lowercaseString];
                [r setEnabled:!(en && [en isEqual:@"no"])];
                [r setManagedByStore:managed];
                [r setSourceCode:[[fields objectForKey:@"types"] isEqual:@"deb-src"]];
                [repos addObject:r];
            }
        } else {
            for (NSString *rawLine in [content componentsSeparatedByString:@"\n"]) {
                NSString *line = trimWhitespace(rawLine);
                if (![line length] || [line hasPrefix:@"#"]) continue;
                if (![line hasPrefix:@"deb "] && ![line hasPrefix:@"deb-src "]) continue;
                NSString *signedBy = @"Signing keys the system trusts";
                NSString *rest = line;
                NSRange ob = [line rangeOfString:@"["];
                NSRange cb = [line rangeOfString:@"]"];
                if (ob.location != NSNotFound && cb.location != NSNotFound && cb.location > ob.location) {
                    NSString *opts = [line substringWithRange:NSMakeRange(ob.location + 1, cb.location - ob.location - 1)];
                    NSRange sb = [opts rangeOfString:@"signed-by="];
                    if (sb.location != NSNotFound) {
                        NSString *after = [opts substringFromIndex:NSMaxRange(sb)];
                        NSArray *toks = [after componentsSeparatedByString:@" "];
                        if ([toks count]) signedBy = [toks objectAtIndex:0];
                    }
                    rest = [NSString stringWithFormat:@"%@ %@",
                            trimWhitespace([line substringToIndex:ob.location]),
                            trimWhitespace([line substringFromIndex:cb.location + 1])];
                }
                NSMutableArray *toks = [NSMutableArray array];
                for (NSString *t in [rest componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]) {
                    if ([t length]) [toks addObject:t];
                }
                if ([toks count] < 3) continue;
                StoreRepository *r = [[[StoreRepository alloc] init] autorelease];
                [r setFilePath:path];
                [r setFormat:@"APT list"];
                [r setUris:[toks objectAtIndex:1]];
                [r setSuites:[toks objectAtIndex:2]];
                if ([toks count] > 3) {
                    [r setComponents:[[toks subarrayWithRange:NSMakeRange(3, [toks count] - 3)] componentsJoinedByString:@" "]];
                }
                [r setSignedBy:signedBy];
                [r setEnabled:YES];
                [r setManagedByStore:NO];
                [r setSourceCode:[line hasPrefix:@"deb-src "]];
                [repos addObject:r];
            }
        }
    }
    return repos;
}

// Check a complete dependency group, excluding alternatives and similarly
// named packages. The catalog worker need not retain 80,000 dependency lists.
static BOOL requiresSnapd(const char *p, size_t length) {
    const char *end = p + length;
    while (p < end) {
        const char *comma = memchr(p, ',', end - p);
        const char *stop = comma ?: end;
        while (p < stop && (*p == ' ' || *p == '\t')) p++;
        if (stop - p >= 5 && !memcmp(p, "snapd", 5) &&
            (stop - p == 5 || p[5] == ' ' || p[5] == '(' || p[5] == ':') &&
            !memchr(p, '|', stop - p)) return YES;
        if (!comma) break;
        p = comma + 1;
    }
    return NO;
}
static BOOL requiresSnapdInString(NSString *text) {
    const char *bytes = [text UTF8String];
    return bytes && requiresSnapd(bytes, strlen(bytes));
}

// --- Catalog Loading (Async) ---

- (void)loadCatalogAsync {
    [NSThread detachNewThreadSelector:@selector(loadCatalogWorker:) toTarget:self withObject:nil];
}

- (void)loadCatalogWorker:(id)unused {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];

    NSMutableDictionary *byName = [NSMutableDictionary dictionaryWithCapacity:70000];
    NSSet *featuredSet = [NSSet setWithArray:[StoreValidators featuredPackageNames]];
    NSUInteger installedCount = 0;
    // Packages their owner told dpkg to hold are not offered as updates.
    NSMutableSet *onHold = [NSMutableSet set];

    // 1. Read installed packages via dpkg-query (fast, authoritative).
    StoreTaskResult *dpkgRes = [StoreTaskResult runExecutable:@"/usr/bin/dpkg-query"
        arguments:[NSArray arrayWithObjects:
            @"-W",
            @"-f=${Package}\t${Version}\t${Status}\t${Section}\t${Installed-Size}\t${Architecture}\t${Maintainer}\t${Homepage}\t${binary:Summary}\t${Pre-Depends}, ${Depends}\n",
            nil]];

    if ([dpkgRes status] == 0) {
        NSArray *lines = [[dpkgRes stdoutString] componentsSeparatedByString:@"\n"];
        for (NSString *line in lines) {
            if (![line length]) continue;
            NSArray *cols = [line componentsSeparatedByString:@"\t"];
            if ([cols count] < 9) continue;
            NSString *statusStr = [cols objectAtIndex:2];
            if (![statusStr hasSuffix:@" ok installed"]) continue;
            NSString *pkgName = [cols objectAtIndex:0];
            if (![pkgName length]) continue;
            if ([statusStr hasPrefix:@"hold "]) [onHold addObject:pkgName];

            StorePackage *pkg = [[[StorePackage alloc] init] autorelease];
            [pkg setName:pkgName];
            [pkg setDisplayName:[StoreValidators humanDisplayNameForPackage:pkgName]];
            [pkg setInstalledVersion:[cols objectAtIndex:1]];
            [pkg setVersion:[cols objectAtIndex:1]];
            [pkg setSection:[cols objectAtIndex:3]];
            [pkg setInstalledSizeKB:[[cols objectAtIndex:4] longLongValue]];
            [pkg setArchitecture:[cols objectAtIndex:5]];
            [pkg setMaintainer:[cols objectAtIndex:6]];
            [pkg setHomepage:[cols objectAtIndex:7]];
            [pkg setSummary:[cols objectAtIndex:8]];
            if ([cols count] > 9) [pkg setRequiresSnapd:requiresSnapdInString([cols objectAtIndex:9])];
            [pkg setInstalled:YES];
            [pkg setFeatured:[featuredSet containsObject:pkgName]];
            [pkg setCategory:[StoreValidators categoryForSection:[pkg section] packageName:pkgName]];
            [byName setObject:pkg forKey:pkgName];
            installedCount++;
        }
    }

    // 2. Read real available APT packages from /var/lib/apt/lists/*_Packages* using apt-helper cat-file
    // (handles lz4/gz/xz/uncompressed in ~40ms) with fallback to apt-cache dumpavail.
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray *listFiles = [fm contentsOfDirectoryAtPath:@"/var/lib/apt/lists" error:NULL];
    NSMutableArray *pkgListPaths = [NSMutableArray array];
    for (NSString *fn in listFiles) {
        if ([fn rangeOfString:@"_Packages"].location != NSNotFound) {
            [pkgListPaths addObject:[@"/var/lib/apt/lists" stringByAppendingPathComponent:fn]];
        }
    }

    NSData *availData = nil;
    if ([pkgListPaths count] && [fm isExecutableFileAtPath:@"/usr/lib/apt/apt-helper"]) {
        NSMutableArray *args = [NSMutableArray arrayWithObject:@"cat-file"];
        [args addObjectsFromArray:pkgListPaths];
        StoreTaskResult *catRes = [StoreTaskResult runExecutable:@"/usr/lib/apt/apt-helper" arguments:args];
        if ([catRes status] == 0 && [[catRes stdoutData] length] > 0) {
            availData = [catRes stdoutData];
        }
    }
    if (!availData) {
        StoreTaskResult *dumpRes = [StoreTaskResult runExecutable:@"/usr/bin/apt-cache"
                                                        arguments:[NSArray arrayWithObject:@"dumpavail"]];
        if ([dumpRes status] == 0) {
            availData = [dumpRes stdoutData];
        }
    }

    // A publisher can offer a native package under the same name as
    // Ubuntu's Snap installer. Resolve disagreements together against
    // local APT policy, so the order of files cannot pick the destination.
    NSMutableSet *conflicts = [NSMutableSet set];
    NSData *records = availData;
    for (int pass = 0; pass < 2 && [records length]; pass++) {
        const char *bytes = (const char *)[records bytes];
        const char *end = bytes + [records length];
        const char *p = bytes;

        const char *pkgPtr = NULL; size_t pkgLen = 0;
        const char *verPtr = NULL; size_t verLen = 0;
        const char *secPtr = NULL; size_t secLen = 0;
        const char *archPtr = NULL; size_t archLen = 0;
        const char *maintPtr = NULL; size_t maintLen = 0;
        const char *homePtr = NULL; size_t homeLen = 0;
        const char *descPtr = NULL; size_t descLen = 0;
        BOOL snapDependency = NO;
        long long instSize = 0;
        long long dlSize = 0;

        NSAutoreleasePool *innerPool = [[NSAutoreleasePool alloc] init];
        int stanzaCounter = 0;

        while (p <= end) {
            const char *nl = (p < end) ? memchr(p, '\n', (size_t)(end - p)) : NULL;
            const char *lineEnd = nl ? nl : end;
            size_t lineLen = (size_t)(lineEnd - p);
            if (lineLen > 0 && p[lineLen - 1] == '\r') lineLen--;

            BOOL isBlank = (lineLen == 0) || (p == end);
            if (!isBlank) {
                if (lineLen > 9 && strncmp(p, "Package: ", 9) == 0) {
                    pkgPtr = p + 9; pkgLen = lineLen - 9;
                } else if (lineLen > 9 && strncmp(p, "Version: ", 9) == 0) {
                    verPtr = p + 9; verLen = lineLen - 9;
                } else if (lineLen > 9 && strncmp(p, "Section: ", 9) == 0) {
                    secPtr = p + 9; secLen = lineLen - 9;
                } else if (lineLen > 14 && strncmp(p, "Architecture: ", 14) == 0) {
                    archPtr = p + 14; archLen = lineLen - 14;
                } else if (lineLen > 12 && strncmp(p, "Maintainer: ", 12) == 0) {
                    maintPtr = p + 12; maintLen = lineLen - 12;
                } else if (lineLen > 10 && strncmp(p, "Homepage: ", 10) == 0) {
                    homePtr = p + 10; homeLen = lineLen - 10;
                } else if (lineLen > 13 && strncmp(p, "Description: ", 13) == 0) {
                    descPtr = p + 13; descLen = lineLen - 13;
                } else if (lineLen > 16 && strncmp(p, "Description-en: ", 16) == 0 && !descPtr) {
                    descPtr = p + 16; descLen = lineLen - 16;
                } else if (lineLen > 9 && !strncmp(p, "Depends: ", 9)) {
                    snapDependency |= requiresSnapd(p + 9, lineLen - 9);
                } else if (lineLen > 13 && !strncmp(p, "Pre-Depends: ", 13)) {
                    snapDependency |= requiresSnapd(p + 13, lineLen - 13);
                } else if (lineLen > 16 && strncmp(p, "Installed-Size: ", 16) == 0) {
                    instSize = strtoll(p + 16, NULL, 10);
                } else if (lineLen > 6 && strncmp(p, "Size: ", 6) == 0) {
                    dlSize = strtoll(p + 6, NULL, 10);
                }
            } else {
                if (pkgPtr && pkgLen > 0) {
                    NSString *pkgName = makeStringFromBytes(pkgPtr, pkgLen);
                    StorePackage *existing = [byName objectForKey:pkgName];
                    if (!existing || pass == 1) {
                        StorePackage *pkg = existing ?: [[[StorePackage alloc] init] autorelease];
                        [pkg setName:pkgName];
                        [pkg setDisplayName:[StoreValidators humanDisplayNameForPackage:pkgName]];
                        if (verPtr) [pkg setVersion:makeStringFromBytes(verPtr, verLen)];
                        if (secPtr) [pkg setSection:makeStringFromBytes(secPtr, secLen)];
                        if (archPtr) [pkg setArchitecture:makeStringFromBytes(archPtr, archLen)];
                        if (maintPtr) [pkg setMaintainer:makeStringFromBytes(maintPtr, maintLen)];
                        if (homePtr) [pkg setHomepage:makeStringFromBytes(homePtr, homeLen)];
                        if (descPtr) [pkg setSummary:makeStringFromBytes(descPtr, descLen)];
                        [pkg setRequiresSnapd:snapDependency];
                        [pkg setInstalledSizeKB:instSize];
                        [pkg setDownloadSizeBytes:dlSize];
                        [pkg setFeatured:[featuredSet containsObject:pkgName]];
                        [pkg setCategory:[StoreValidators categoryForSection:[pkg section] packageName:pkgName]];
                        [byName setObject:pkg forKey:pkgName];
                    } else {
                        if (snapDependency != [existing requiresSnapd] && [StoreValidators isValidPackageName:pkgName])
                            [conflicts addObject:pkgName];
                        if (verPtr && ![[existing version] length]) {
                            [existing setVersion:makeStringFromBytes(verPtr, verLen)];
                        } else if (verPtr && [existing isInstalled]) {
                            // Keep latest candidate version from APT lists
                            [existing setVersion:makeStringFromBytes(verPtr, verLen)];
                        }
                        if (descPtr && ![[existing summary] length]) {
                            [existing setSummary:makeStringFromBytes(descPtr, descLen)];
                            [existing setRequiresSnapd:snapDependency];
                        }
                        if (homePtr && ![[existing homepage] length])
                            [existing setHomepage:makeStringFromBytes(homePtr, homeLen)];
                        if (dlSize > 0) [existing setDownloadSizeBytes:dlSize];
                    }
                    stanzaCounter++;
                    if ((stanzaCounter & 4095) == 0) {
                        [innerPool drain];
                        innerPool = [[NSAutoreleasePool alloc] init];
                    }
                }
                pkgPtr = verPtr = secPtr = archPtr = maintPtr = homePtr = descPtr = NULL;
                pkgLen = verLen = secLen = archLen = maintLen = homeLen = descLen = 0;
                snapDependency = NO;
                instSize = 0; dlSize = 0;
            }
            if (!nl) break;
            p = nl + 1;
        }
        [innerPool drain];
        if (pass || ![conflicts count]) break;
        NSMutableArray *args = [NSMutableArray arrayWithObjects:@"show", @"--no-all-versions", @"--", nil];
        [args addObjectsFromArray:[conflicts allObjects]];
        StoreTaskResult *chosen = [StoreTaskResult runExecutable:@"/usr/bin/apt-cache" arguments:args];
        records = [chosen stdoutData];
    }

    // 3. Check upgradable packages safely via apt-get -s upgrade (read-only).
    NSUInteger upgradableCount = 0;
    StoreTaskResult *upRes = [StoreTaskResult runExecutable:@"/usr/bin/apt-get"
        arguments:[NSArray arrayWithObjects:@"-s", @"--no-show-upgraded", @"--with-new-pkgs", @"upgrade", nil]];
    NSUInteger batchCount = 0;
    if ([upRes status] == 0) {
        // An update that would remove something is left out of an upgrade. It
        // is still an update, to be reviewed by itself where the removal shows.
        for (NSString *pkgName in keptBackPackages([upRes stdoutString])) {
            StorePackage *pkg = [byName objectForKey:pkgName];
            if (!pkg || ![pkg isInstalled] || [onHold containsObject:pkgName]) continue;
            [pkg setUpgradable:YES];
            [pkg setHeldBack:YES];
            upgradableCount++;
        }
        for (NSString *raw in [[upRes stdoutString] componentsSeparatedByString:@"\n"]) {
            if ([raw hasPrefix:@"Inst "]) {
                NSArray *parts = [[raw substringFromIndex:5] componentsSeparatedByString:@" "];
                if ([parts count] > 0) {
                    NSString *pkgName = [parts objectAtIndex:0];
                    StorePackage *pkg = [byName objectForKey:pkgName];
                    if (pkg && [pkg isInstalled]) {
                        NSRange start = [raw rangeOfString:@" ("];
                        if (start.location != NSNotFound) {
                            NSString *candidate = [[[raw substringFromIndex:NSMaxRange(start)]
                                componentsSeparatedByString:@" "] firstObject];
                            if ([candidate length]) [pkg setVersion:candidate];
                        }
                        [pkg setUpgradable:YES];
                        upgradableCount++;
                        batchCount++;
                    }
                }
            }
        }
    }

    // A new installation has no lists at all. That is a catalog still to be
    // downloaded, with the installed packages already known, and not a failure.
    BOOL unreadable = [pkgListPaths count] && ![availData length];
    // Looked at with the same reading of the computer as the lists it is shown
    // beside. APT plans no upgrade while a package is half-way and needs
    // something: that is then what there is to say, not a failure to look.
    NSDictionary *unfinished = [self unfinishedInstallation];
    // Every package can be whole and one still lack what it needs, if it was
    // installed by force. APT says that with a command to type. Here it is the
    // same offer, with nothing to set up and a repair to review.
    if (!unfinished && [upRes status] && !packageSystemBusy() &&
        [[upRes combinedOutput] rangeOfString:@"--fix-broken install"].location != NSNotFound)
        unfinished = [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"journal",
            [NSArray array], @"setUp", [NSArray array], @"repair", nil];
    if ([dpkgRes status] || unreadable || ([upRes status] && !unfinished)) {
        NSString *reason = [dpkgRes status] ? @"Could not read installed packages." :
            (unreadable ? @"No package indexes available." : @"Could not check for upgrades.");
        [self performSelectorOnMainThread:@selector(catalogFailed:) withObject:reason waitUntilDone:NO];
        [pool drain];
        return;
    }

    // 4. Read configured APT repositories.
    NSArray *repos = [self readRepositories];

    // 5. Build sorted package array (alphabetical by Debian package name).
    NSArray *sortedKeys = [[byName allKeys] sortedArrayUsingSelector:@selector(compare:)];
    NSMutableArray *ordered = [NSMutableArray arrayWithCapacity:[sortedKeys count]];
    for (NSString *k in sortedKeys) {
        [ordered addObject:[byName objectForKey:k]];
    }

    NSMutableDictionary *result = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        ordered, @"packages",
        byName, @"byName",
        repos, @"repositories",
        [NSNumber numberWithUnsignedInteger:installedCount], @"installedCount",
        [NSNumber numberWithUnsignedInteger:upgradableCount], @"upgradableCount",
        [NSNumber numberWithUnsignedInteger:batchCount], @"batchCount",
        nil];
    if (unfinished) [result setObject:unfinished forKey:@"unfinished"];

    [self performSelectorOnMainThread:@selector(deliverCatalog:) withObject:result waitUntilDone:NO];
    [pool drain];
}

- (void)catalogFailed:(NSString *)reason { [delegate backend:self didFailCatalog:reason]; }

- (void)deliverCatalog:(NSDictionary *)catalog {
    [delegate backend:self didLoadCatalog:catalog];
}

// --- Firmware Inspection (Async Read-Only via fwupdmgr) ---

- (NSDictionary *)queryFirmwareSnapshot {
    NSString *bin = [self fwupdmgrPath];
    if (!bin) {
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:NO], @"installed",
            [NSArray array], @"devices",
            [NSNumber numberWithUnsignedInteger:0], @"updateCount",
            nil];
    }

    BOOL offline = (getenv("LUMEN_STORE_OFFLINE") != NULL && strcmp(getenv("LUMEN_STORE_OFFLINE"), "1") == 0);
    NSMutableDictionary *byId = [NSMutableDictionary dictionary];
    NSMutableArray *order = [NSMutableArray array];
    NSString *statusMsg = nil;
    NSString *errorMsg = nil;

    StoreTaskResult *devRes = [StoreTaskResult runExecutable:bin
        arguments:[NSArray arrayWithObjects:
            @"--json", @"--no-unreported-check", @"--no-metadata-check", @"--no-remote-check",
            @"get-devices", nil]];
    int devCode = [devRes status];
    if (devCode == 0 && [[devRes stdoutData] length] > 0) {
        id parsed = [NSJSONSerialization JSONObjectWithData:[devRes stdoutData] options:0 error:NULL];
        if ([parsed isKindOfClass:[NSDictionary class]]) {
            NSArray *arr = [parsed objectForKey:@"Devices"];
            if ([arr isKindOfClass:[NSArray class]]) {
                for (id entry in arr) {
                    StoreFirmwareDevice *dev = firmwareDeviceFromJSON(entry);
                    if (!dev) continue;
                    // Keep updatable / firmware-capable devices and filter out inert topology leaves.
                    if (![dev isUpdatable] && ![dev hasUpdate] && ![[dev currentVersion] length]) continue;
                    if (![byId objectForKey:[dev deviceId]]) {
                        [byId setObject:dev forKey:[dev deviceId]];
                        [order addObject:[dev deviceId]];
                    }
                }
            }
        }
    } else if (devCode != 0 && devCode != 2 && devCode != 3) {
        NSString *out = trimWhitespace([devRes combinedOutput]);
        if (isBenignFwupdEnvironmentOutput(out)) {
            statusMsg = @"Store could not reach the service that updates devices. Restart the computer, then check again.";
        } else {
            errorMsg = @"Store could not read this computer’s devices. Restart the computer, then check again.";
        }
    }

    if (!errorMsg && !statusMsg) {
        StoreTaskResult *upRes = [StoreTaskResult runExecutable:bin
            arguments:[NSArray arrayWithObjects:
                @"--json", @"--no-unreported-check", @"--no-metadata-check", @"--no-remote-check",
                @"get-updates", nil]];
        int upCode = [upRes status];
        if (upCode == 0 && [[upRes stdoutData] length] > 0) {
            id parsed = [NSJSONSerialization JSONObjectWithData:[upRes stdoutData] options:0 error:NULL];
            if ([parsed isKindOfClass:[NSDictionary class]]) {
                NSArray *arr = [parsed objectForKey:@"Devices"];
                if ([arr isKindOfClass:[NSArray class]]) {
                    for (id entry in arr) {
                        if (![entry isKindOfClass:[NSDictionary class]]) continue;
                        NSString *devId = jsonString(entry, @"DeviceId");
                        if (![devId length]) continue;
                        StoreFirmwareDevice *existing = [byId objectForKey:devId];
                        if (existing) {
                            applyFirmwareFlagsAndProblems(existing, entry);
                            if (![[existing currentVersion] length]) {
                                [existing setCurrentVersion:jsonString(entry, @"Version")];
                            }
                            NSArray *rels = [entry objectForKey:@"Releases"];
                            if ([rels isKindOfClass:[NSArray class]] && [rels count]) {
                                applyFirmwareRelease(existing, [rels objectAtIndex:0]);
                            }
                        } else {
                            StoreFirmwareDevice *dev = firmwareDeviceFromJSON(entry);
                            if (dev) {
                                [byId setObject:dev forKey:devId];
                                [order addObject:devId];
                            }
                        }
                    }
                }
            }
        } else if (upCode != 0 && upCode != 2 && upCode != 3) {
            NSString *out = trimWhitespace([upRes combinedOutput]);
            if (isBenignFwupdEnvironmentOutput(out)) {
                if (![byId count]) {
                    statusMsg = @"Nothing in this computer gets its updates this way.";
                }
            } else {
                errorMsg = [out length] ? out : @"Could not inspect available firmware updates.";
            }
        }
    }

    NSMutableArray *devices = [NSMutableArray arrayWithCapacity:[order count]];
    NSUInteger updateCount = 0;
    for (NSString *devId in order) {
        StoreFirmwareDevice *dev = [byId objectForKey:devId];
        if (!dev) continue;
        if ([dev hasUpdate]) updateCount++;
        [devices addObject:dev];
    }
    [devices sortUsingFunction:compareFirmwareForDisplay context:NULL];

    if (offline && !statusMsg && !errorMsg) {
        statusMsg = @"You’re offline. This is what Store knew when it last checked.";
    }

    NSMutableDictionary *payload = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:YES], @"installed",
        devices, @"devices",
        [NSNumber numberWithUnsignedInteger:updateCount], @"updateCount",
        nil];
    if ([statusMsg length]) [payload setObject:statusMsg forKey:@"status"];
    if ([errorMsg length]) [payload setObject:errorMsg forKey:@"error"];
    return payload;
}

- (void)loadFirmwareAsync {
    [NSThread detachNewThreadSelector:@selector(loadFirmwareWorker:) toTarget:self withObject:nil];
}

- (void)loadFirmwareWorker:(id)unused {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSDictionary *snapshot = [self queryFirmwareSnapshot];
    [self performSelectorOnMainThread:@selector(deliverFirmware:) withObject:snapshot waitUntilDone:NO];
    [pool drain];
}

- (void)deliverFirmware:(NSDictionary *)firmware {
    [delegate backend:self didLoadFirmware:firmware];
}

// --- Package Details (Async) ---

- (void)loadDetailsForPackageAsync:(NSString *)pkgName generation:(NSInteger)gen {
    if (![StoreValidators isValidPackageName:pkgName]) return;
    [NSThread detachNewThreadSelector:@selector(loadDetailsWorker:) toTarget:self withObject:[NSArray arrayWithObjects:pkgName, [NSNumber numberWithInteger:gen], nil]];
}

- (void)loadDetailsWorker:(NSArray *)request {
    NSString *pkgName = [request firstObject];
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    StoreTaskResult *res = [StoreTaskResult runExecutable:@"/usr/bin/apt-cache"
        arguments:[NSArray arrayWithObjects:@"show", @"--no-all-versions", @"--", pkgName, nil]];
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    [info setObject:pkgName forKey:@"package"];
    [info setObject:[request lastObject] forKey:@"generation"];

    if ([res status] == 0) {
        NSString *out = [res stdoutString];
        // Use first stanza (highest priority candidate).
        NSRange sep = [out rangeOfString:@"\n\n"];
        NSString *stanza = (sep.location != NSNotFound) ? [out substringToIndex:sep.location] : out;
        NSMutableString *desc = [NSMutableString string];
        BOOL inDesc = NO;
        for (NSString *line in [stanza componentsSeparatedByString:@"\n"]) {
            if (inDesc) {
                if ([line hasPrefix:@" "] || [line hasPrefix:@"\t"]) {
                    NSString *body = trimWhitespace(line);
                    if ([body isEqual:@"."]) {
                        [desc appendString:@"\n\n"];
                    } else {
                        if ([desc length] && ![desc hasSuffix:@"\n"]) [desc appendString:@" "];
                        [desc appendString:body];
                    }
                    continue;
                } else {
                    inDesc = NO;
                }
            }
            if ([line hasPrefix:@"Description-en: "] || [line hasPrefix:@"Description: "]) {
                NSRange c = [line rangeOfString:@": "];
                [desc setString:trimWhitespace([line substringFromIndex:NSMaxRange(c)])];
                [desc appendString:@"\n\n"];
                inDesc = YES;
            } else if ([line hasPrefix:@"Depends: "]) {
                [info setObject:trimWhitespace([line substringFromIndex:9]) forKey:@"depends"];
            } else if ([line hasPrefix:@"Homepage: "]) {
                [info setObject:trimWhitespace([line substringFromIndex:10]) forKey:@"homepage"];
            } else if ([line hasPrefix:@"Maintainer: "]) {
                [info setObject:trimWhitespace([line substringFromIndex:12]) forKey:@"maintainer"];
            } else if ([line hasPrefix:@"Version: "]) {
                [info setObject:trimWhitespace([line substringFromIndex:9]) forKey:@"version"];
            } else if ([line hasPrefix:@"Section: "]) {
                [info setObject:trimWhitespace([line substringFromIndex:9]) forKey:@"section"];
            } else if ([line hasPrefix:@"Installed-Size: "]) {
                [info setObject:[NSNumber numberWithLongLong:[[line substringFromIndex:16] longLongValue]]
                         forKey:@"installedSizeKB"];
            }
        }
        if ([desc length]) {
            [info setObject:trimWhitespace(desc) forKey:@"fullDescription"];
        }
    }
    [self performSelectorOnMainThread:@selector(deliverDetails:) withObject:info waitUntilDone:NO];
    [pool drain];
}

- (void)deliverDetails:(NSDictionary *)info {
    [delegate backend:self didLoadDetails:info forPackage:[info objectForKey:@"package"] generation:[[info objectForKey:@"generation"] integerValue]];
}

// --- Debian Screenshots (Async + Cached) ---

- (NSData *)downloadHttpsURL:(NSString *)url maxBytes:(NSUInteger)maxBytes {
    if (![StoreValidators isValidScreenshotURL:url]) return nil;
    StoreTaskResult *res = [StoreTaskResult runExecutable:@"/usr/bin/curl"
        arguments:[NSArray arrayWithObjects:
            @"-fsSL",
            @"--proto", @"=https",
            @"--proto-redir", @"=https",
            @"--connect-timeout", @"4",
            @"--max-time", @"10",
            @"--max-filesize", [NSString stringWithFormat:@"%lu", (unsigned long)maxBytes],
            @"--", url, nil]];
    if ([res status] != 0) return nil;
    return [res stdoutData];
}

- (void)fetchScreenshotsForPackageAsync:(NSString *)pkgName generation:(NSInteger)gen {
    if (![StoreValidators isValidPackageName:pkgName]) return;
    NSDictionary *req = [NSDictionary dictionaryWithObjectsAndKeys:
        pkgName, @"package",
        [NSNumber numberWithInteger:gen], @"gen",
        nil];
    [NSThread detachNewThreadSelector:@selector(fetchScreenshotsWorker:) toTarget:self withObject:req];
}

- (void)fetchScreenshotsWorker:(NSDictionary *)req {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *pkgName = [req objectForKey:@"package"];
    NSNumber *genNum = [req objectForKey:@"gen"];
    BOOL offline = (getenv("LUMEN_STORE_OFFLINE") != NULL && strcmp(getenv("LUMEN_STORE_OFFLINE"), "1") == 0);

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *pkgCacheDir = [cacheDir stringByAppendingPathComponent:pkgName];
    NSString *jsonPath = [pkgCacheDir stringByAppendingPathComponent:@"meta.json"];
    NSData *jsonData = nil;
    NSString *statusMsg = @"";

    // What has not been looked at for a month goes, so the folder stays small.
    static BOOL tidied;
    if (!__sync_lock_test_and_set(&tidied, YES))
        for (NSString *old in [fm contentsOfDirectoryAtPath:cacheDir error:NULL]) {
            NSString *path = [cacheDir stringByAppendingPathComponent:old];
            if (fileAge(path) > 30 * 86400) [fm removeItemAtPath:path error:NULL];
        }

    if ([fm fileExistsAtPath:jsonPath] && (offline || fileAge(jsonPath) < 30 * 86400)) {
        jsonData = [NSData dataWithContentsOfFile:jsonPath];
    } else if (!offline) {
        NSString *apiURL = [NSString stringWithFormat:@"https://screenshots.debian.net/json/package/%@", pkgName];
        jsonData = [self downloadHttpsURL:apiURL maxBytes:262144];
        if (jsonData && [jsonData length] > 0) {
            [fm createDirectoryAtPath:pkgCacheDir withIntermediateDirectories:YES attributes:nil error:NULL];
            [jsonData writeToFile:jsonPath atomically:YES];
        } else {
            statusMsg = @"No pictures of this app were found.";
        }
    } else {
        statusMsg = @"You’re offline, so pictures can’t be shown.";
    }

    NSMutableArray *shots = [NSMutableArray array];
    if (jsonData && [jsonData length] > 0) {
        id parsed = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:NULL];
        if ([parsed isKindOfClass:[NSDictionary class]]) {
            NSArray *arr = [parsed objectForKey:@"screenshots"];
            if ([arr isKindOfClass:[NSArray class]]) {
                NSUInteger limit = MIN([arr count], (NSUInteger)4);
                for (NSUInteger i = 0; i < limit; i++) {
                    id item = [arr objectAtIndex:i];
                    if (![item isKindOfClass:[NSDictionary class]]) continue;
                    NSString *smallURL = [item objectForKey:@"small_image_url"];
                    NSString *fullURL = [item objectForKey:@"screenshot_image_url"];
                    NSString *ver = [item objectForKey:@"version"];
                    if (![ver isKindOfClass:[NSString class]]) ver = @"";
                    if (![StoreValidators isValidScreenshotURL:smallURL]) continue;
                    if (fullURL && ![StoreValidators isValidScreenshotURL:fullURL]) fullURL = smallURL;

                    NSString *imgPath = [pkgCacheDir stringByAppendingPathComponent:
                        [NSString stringWithFormat:@"small-%lu.png", (unsigned long)i]];
                    NSData *imgData = nil;
                    if ([fm fileExistsAtPath:imgPath]) {
                        imgData = [NSData dataWithContentsOfFile:imgPath];
                    } else if (!offline) {
                        imgData = [self downloadHttpsURL:smallURL maxBytes:4194304];
                        // A connection that is gone would keep each of the others waiting as long.
                        if (!imgData) break;
                        if ([imgData length] > 0) {
                            [fm createDirectoryAtPath:pkgCacheDir withIntermediateDirectories:YES attributes:nil error:NULL];
                            [imgData writeToFile:imgPath atomically:YES];
                        }
                    }
                    NSImage *img = StoreBoundedImage(imgData);
                    if (img) {
                        StoreScreenshot *shot = [[[StoreScreenshot alloc] init] autorelease];
                        [shot setVersion:ver];
                        [shot setSmallURL:smallURL];
                        [shot setFullURL:fullURL ?: smallURL];
                        [shot setSmallImage:img];
                        [shots addObject:shot];
                    }
                }
            }
        }
    }
    if (![shots count] && ![statusMsg length]) {
        statusMsg = @"No pictures of this app were found.";
    }

    NSDictionary *payload = [NSDictionary dictionaryWithObjectsAndKeys:
        shots, @"shots",
        pkgName, @"package",
        genNum, @"gen",
        statusMsg, @"status",
        nil];
    [self performSelectorOnMainThread:@selector(deliverScreenshots:) withObject:payload waitUntilDone:NO];
    [pool drain];
}

- (void)deliverScreenshots:(NSDictionary *)payload {
    [delegate backend:self
     didLoadScreenshots:[payload objectForKey:@"shots"]
             forPackage:[payload objectForKey:@"package"]
             generation:[[payload objectForKey:@"gen"] integerValue]
                 status:[payload objectForKey:@"status"]];
}

- (void)fetchFullScreenshotAsync:(StoreScreenshot *)shot packageName:(NSString *)pkgName {
    if (!shot || ![StoreValidators isValidScreenshotURL:[shot fullURL]]) return;
    NSDictionary *req = [NSDictionary dictionaryWithObjectsAndKeys:
        shot, @"shot",
        pkgName ?: @"pkg", @"package",
        nil];
    [NSThread detachNewThreadSelector:@selector(fetchFullScreenshotWorker:) toTarget:self withObject:req];
}

- (void)fetchFullScreenshotWorker:(NSDictionary *)req {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    StoreScreenshot *shot = [req objectForKey:@"shot"];
    NSString *pkgName = [req objectForKey:@"package"];
    BOOL offline = (getenv("LUMEN_STORE_OFFLINE") != NULL && strcmp(getenv("LUMEN_STORE_OFFLINE"), "1") == 0);

    NSImage *img = [shot fullImage];
    if (!img && !offline) {
        NSString *url = [shot fullURL];
        NSString *key = [NSString stringWithFormat:@"full-%lx.png", (unsigned long)[url hash]];
        NSString *pkgCacheDir = [cacheDir stringByAppendingPathComponent:pkgName];
        NSString *imgPath = [pkgCacheDir stringByAppendingPathComponent:key];
        NSData *data = [[NSFileManager defaultManager] fileExistsAtPath:imgPath]
            ? [NSData dataWithContentsOfFile:imgPath]
            : [self downloadHttpsURL:url maxBytes:8388608];
        if (data && [data length] > 0) {
            if (![[NSFileManager defaultManager] fileExistsAtPath:imgPath]) {
                [[NSFileManager defaultManager] createDirectoryAtPath:pkgCacheDir
                                          withIntermediateDirectories:YES attributes:nil error:NULL];
                [data writeToFile:imgPath atomically:YES];
            }
            img = StoreBoundedImage(data);
        }
    }
    if (!img) img = [shot smallImage];

    NSDictionary *payload = [NSDictionary dictionaryWithObjectsAndKeys:
        shot, @"shot",
        img ?: (id)[NSNull null], @"image",
        nil];
    [self performSelectorOnMainThread:@selector(deliverFullScreenshot:) withObject:payload waitUntilDone:NO];
    [pool drain];
}

- (void)deliverFullScreenshot:(NSDictionary *)payload {
    id img = [payload objectForKey:@"image"];
    if (img == [NSNull null]) img = nil;
    StoreScreenshot *shot = [payload objectForKey:@"shot"];
    if (img) [shot setFullImage:img];
    [delegate backend:self didLoadFullImage:img forScreenshot:shot];
}

// --- Local .deb Inspection (Async) ---

- (void)inspectLocalDebAsync:(NSString *)path {
    [NSThread detachNewThreadSelector:@selector(inspectLocalDebWorker:)
                             toTarget:self
                           withObject:[[(path ?: @"") copy] autorelease]];
}

- (void)inspectLocalDebWorker:(NSString *)rawPath {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSMutableDictionary *payload = [NSMutableDictionary dictionary];

    char resolved[PATH_MAX];
    if (![rawPath length] || !realpath([rawPath UTF8String], resolved)) {
        [payload setObject:@"Selected file could not be found." forKey:@"error"];
        [self performSelectorOnMainThread:@selector(deliverLocalDeb:) withObject:payload waitUntilDone:NO];
        [pool drain];
        return;
    }
    NSString *realPath = [NSString stringWithUTF8String:resolved];
    if (![[realPath lowercaseString] hasSuffix:@".deb"]) {
        [payload setObject:@"Only Debian package files (.deb) can be installed here." forKey:@"error"];
        [self performSelectorOnMainThread:@selector(deliverLocalDeb:) withObject:payload waitUntilDone:NO];
        [pool drain];
        return;
    }

    NSString *digest = fileDigest(realPath, 512LL << 20);
    if (!digest) {
        [payload setObject:@"Choose a readable .deb file up to 512 MiB." forKey:@"error"];
        [self performSelectorOnMainThread:@selector(deliverLocalDeb:) withObject:payload waitUntilDone:NO];
        [pool drain];
        return;
    }
    StoreTaskResult *fieldRes = [StoreTaskResult runExecutable:@"/usr/bin/dpkg-deb"
        arguments:[NSArray arrayWithObjects:@"--field", @"--", realPath, nil]];
    if ([fieldRes status] != 0) {
        [payload setObject:[NSString stringWithFormat:@"Invalid Debian package archive:\n%@",
                            [fieldRes combinedOutput]] forKey:@"error"];
        [self performSelectorOnMainThread:@selector(deliverLocalDeb:) withObject:payload waitUntilDone:NO];
        [pool drain];
        return;
    }

    StorePackage *pkg = [[[StorePackage alloc] init] autorelease];
    [pkg setLocalDebPath:realPath];
    NSMutableString *desc = [NSMutableString string];
    BOOL inDesc = NO;
    for (NSString *line in [[fieldRes stdoutString] componentsSeparatedByString:@"\n"]) {
        if (inDesc) {
            if ([line hasPrefix:@" "] || [line hasPrefix:@"\t"]) {
                NSString *b = trimWhitespace(line);
                if ([b isEqual:@"."]) [desc appendString:@"\n\n"];
                else {
                    if ([desc length] && ![desc hasSuffix:@"\n"]) [desc appendString:@" "];
                    [desc appendString:b];
                }
                continue;
            }
            inDesc = NO;
        }
        if ([line hasPrefix:@"Package: "]) [pkg setName:trimWhitespace([line substringFromIndex:9])];
        else if ([line hasPrefix:@"Version: "]) [pkg setVersion:trimWhitespace([line substringFromIndex:9])];
        else if ([line hasPrefix:@"Architecture: "]) [pkg setArchitecture:trimWhitespace([line substringFromIndex:14])];
        else if ([line hasPrefix:@"Section: "]) [pkg setSection:trimWhitespace([line substringFromIndex:9])];
        else if ([line hasPrefix:@"Maintainer: "]) [pkg setMaintainer:trimWhitespace([line substringFromIndex:12])];
        else if ([line hasPrefix:@"Homepage: "]) [pkg setHomepage:trimWhitespace([line substringFromIndex:10])];
        else if ([line hasPrefix:@"Depends: "] || [line hasPrefix:@"Pre-Depends: "]) {
            NSString *value = trimWhitespace([line substringFromIndex:NSMaxRange([line rangeOfString:@": "])]);
            if ([line hasPrefix:@"Depends: "]) [pkg setDepends:value];
            if (requiresSnapdInString(value)) [pkg setRequiresSnapd:YES];
        }
        else if ([line hasPrefix:@"Installed-Size: "]) [pkg setInstalledSizeKB:[[line substringFromIndex:16] longLongValue]];
        else if ([line hasPrefix:@"Description: "]) {
            NSString *sum = trimWhitespace([line substringFromIndex:13]);
            [pkg setSummary:sum];
            [desc setString:sum];
            [desc appendString:@"\n\n"];
            inDesc = YES;
        }
    }
    [pkg setDisplayName:[StoreValidators humanDisplayNameForPackage:[pkg name]]];
    [pkg setFullDescription:trimWhitespace(desc)];
    [pkg setCategory:[StoreValidators categoryForSection:[pkg section] packageName:[pkg name]]];

    // Inspect archive contents (first 30 lines)
    StoreTaskResult *contentsRes = [StoreTaskResult runExecutable:@"/usr/bin/dpkg-deb"
        arguments:[NSArray arrayWithObjects:@"--contents", @"--", realPath, nil]];
    if ([contentsRes status] == 0) {
        NSArray *lines = [[contentsRes stdoutString] componentsSeparatedByString:@"\n"];
        NSUInteger limit = MIN([lines count], (NSUInteger)30);
        NSString *joined = [[lines subarrayWithRange:NSMakeRange(0, limit)] componentsJoinedByString:@"\n"];
        [pkg setDebContents:trimWhitespace(joined)];
    }

    // Run read-only apt-get -s install simulation for real dependency preview
    StoreTransactionPreview *preview = [[[StoreTransactionPreview alloc] init] autorelease];
    [preview setAction:@"install-deb"];
    [preview setTitle:[NSString stringWithFormat:@"Install %@", [pkg name]]];
    [preview setTargetName:[pkg name]];
    [preview setTargetPath:realPath];

    [preview setDigest:digest];
    parseAptSimulation(simulation([preview action], realPath), preview);
    if (![digest isEqual:fileDigest(realPath, 512LL << 20)]) {
        [preview setOk:NO];
        [preview setErrorMessage:@"The file changed while Store was checking it. Open it again."];
    }

    [payload setObject:pkg forKey:@"package"];
    [payload setObject:preview forKey:@"preview"];
    [self performSelectorOnMainThread:@selector(deliverLocalDeb:) withObject:payload waitUntilDone:NO];
    [pool drain];
}

- (void)deliverLocalDeb:(NSDictionary *)payload {
    [delegate backend:self
     didInspectLocalDeb:[payload objectForKey:@"package"]
                preview:[payload objectForKey:@"preview"]
                  error:[payload objectForKey:@"error"]];
}

// --- Transaction Previews (Async Read-Only) ---

- (void)previewPackageActionAsync:(NSString *)action packageName:(NSString *)pkgName {
    NSDictionary *req = [NSDictionary dictionaryWithObjectsAndKeys:
        action ?: @"", @"action",
        pkgName ?: @"", @"package",
        nil];
    [NSThread detachNewThreadSelector:@selector(previewPackageWorker:) toTarget:self withObject:req];
}

static NSString *packageVerb(NSString *action) {
    return [action isEqual:@"install-pkg"] ? @"Install" :
        [action isEqual:@"upgrade-pkg"] ? @"Update" : [action isEqual:@"remove-pkg"] ? @"Remove" : nil;
}

// One of the preceding requests may have installed a shared dependency
// while this one waited. Accept a missing Inst or Conf only when dpkg says
// that exact package, version and architecture are fully installed. Never
// discount a requested target, a removal, or any new or changed operation.
static BOOL matchesReviewed(NSString *plan, NSMutableSet *reviewed, NSArray *targets) {
    for (NSString *line in [plan componentsSeparatedByString:@"\n"]) {
        if (![line length]) continue;
        if (![reviewed containsObject:line]) return NO;
        [reviewed removeObject:line];
    }
    if (![reviewed count]) return YES;
    NSMutableSet *missing = [NSMutableSet set];
    for (NSString *line in reviewed) {
        if (![line hasPrefix:@"Inst "] && ![line hasPrefix:@"Conf "]) return NO;
        NSString *entry = [line substringFromIndex:5], *name = entryName(entry);
        if (![StoreValidators isValidPackageName:name] || [targets containsObject:name]) return NO;
        NSRange open = [entry rangeOfString:@" ("];
        if (open.location == NSNotFound || ![entry hasSuffix:@"])"]) return NO;
        NSString *version = entryName([entry substringFromIndex:NSMaxRange(open)]);
        NSString *arch = entryArchitecture(entry);
        if (![arch length] || ![version length]) return NO;
        [missing addObject:[NSString stringWithFormat:@"%@\t%@\t%@\tinstall ok installed", name, version, arch]];
    }
    StoreTaskResult *inventory = [StoreTaskResult runExecutable:@"/usr/bin/dpkg-query"
        arguments:[NSArray arrayWithObjects:@"-W", @"-f=${Package}\t${Version}\t${Architecture}\t${Status}\n", nil]];
    if ([inventory status]) return NO;
    for (NSString *entry in [[inventory stdoutString] componentsSeparatedByString:@"\n"])
        [missing removeObject:entry];
    return ![missing count];
}

// APT can reorder operations and install a shared dependency just once.
// Otherwise fall back to separate requests and their individual rechecks.
static StoreTransactionPreview *combinedPreview(NSArray *previews) {
    if ([previews count] < 2 || [previews count] > STORE_BATCH_LIMIT) return nil;
    StoreTransactionPreview *first = [previews firstObject];
    NSString *action = [first action], *verb = packageVerb(action);
    if (!verb) return nil;
    NSMutableArray *targets = [NSMutableArray array];
    NSMutableSet *reviewed = [NSMutableSet set];
    for (StoreTransactionPreview *one in previews) {
        NSString *name = [one targetName];
        if (![one isOk] || ![[one action] isEqual:action] || [one batchTargets] ||
            ![StoreValidators isValidPackageName:name] || [targets containsObject:name]) return nil;
        NSString *operation = [action isEqual:@"remove-pkg"] ? @"Remv" : @"Inst";
        NSString *prefix = [NSString stringWithFormat:@"%@ %@ ", operation, name];
        NSUInteger hits = 0;
        for (NSString *line in [[one plan] componentsSeparatedByString:@"\n"]) {
            if ([line hasPrefix:prefix]) hits++;
            if ([line length]) [reviewed addObject:line];
        }
        if (hits != 1) return nil;
        [targets addObject:name];
    }
    StoreTransactionPreview *combined = [[[StoreTransactionPreview alloc] init] autorelease];
    parseAptSimulation(simulateTargets(action, targets), combined);
    if (![combined isOk] || !matchesReviewed([combined plan], reviewed, targets)) return nil;
    [combined setAction:action];
    [combined setTargetName:[targets firstObject]];
    [combined setBatchTargets:targets];
    [combined setTitle:[NSString stringWithFormat:@"%@ %@", verb, [targets componentsJoinedByString:@", "]]];
    return combined;
}

- (void)combinePackagePreviewsAsync:(NSArray *)previews {
    [NSThread detachNewThreadSelector:@selector(combinePackageWorker:) toTarget:self
                          withObject:[[previews copy] autorelease]];
}
- (void)combinePackageWorker:(NSArray *)previews {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [self performSelectorOnMainThread:@selector(deliverCombinedPreview:) withObject:combinedPreview(previews)
                        waitUntilDone:NO];
    [pool drain];
}
- (void)deliverCombinedPreview:(StoreTransactionPreview *)preview {
    [delegate backend:self combinedPackagePreview:preview];
}

- (void)previewPackageWorker:(NSDictionary *)req {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *action = [req objectForKey:@"action"];
    NSString *pkgName = [req objectForKey:@"package"];

    StoreTransactionPreview *preview = [[[StoreTransactionPreview alloc] init] autorelease];
    [preview setAction:action];
    [preview setTargetName:pkgName];

    if (![StoreValidators isValidPackageName:pkgName]) {
        [preview setTitle:@"Invalid package name"];
        [preview setOk:NO];
        [preview setErrorMessage:@"Store doesn’t know an app by that name."];
        [self performSelectorOnMainThread:@selector(deliverPreview:) withObject:preview waitUntilDone:NO];
        [pool drain];
        return;
    }

    NSString *verb = packageVerb(action);
    if (verb) {
        [preview setTitle:[NSString stringWithFormat:@"%@ %@", verb, pkgName]];
        parseAptSimulation(simulation(action, pkgName), preview);
        if ([preview isOk]) [self reviewAuthorizationRoute];
    } else [preview setErrorMessage:@"Store can’t make this change."];

    [self performSelectorOnMainThread:@selector(deliverPreview:) withObject:preview waitUntilDone:NO];
    [pool drain];
}

+ (NSString *)desktopEntryForPackage:(NSString *)name architecture:(NSString *)architecture {
    if (![name length] || [name rangeOfString:@"/"].location != NSNotFound) return nil;
    for (NSString *key in [NSArray arrayWithObjects:name,
            [NSString stringWithFormat:@"%@:%@", name, architecture ?: @""], nil]) {
        if ([key rangeOfString:@"/"].location != NSNotFound) continue;
        NSString *list = [NSString stringWithFormat:@"/var/lib/dpkg/info/%@.list", key];
        NSString *files = [NSString stringWithContentsOfFile:list encoding:NSUTF8StringEncoding error:NULL];
        NSString *candidate = nil;
        for (NSString *path in [files componentsSeparatedByString:@"\n"]) {
            if (![[path stringByDeletingLastPathComponent] isEqual:@"/usr/share/applications"] ||
                ![path hasSuffix:@".desktop"]) continue;
            NSString *entry = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
            BOOL mainGroup = NO, executable = NO, hidden = NO;
            for (NSString *line in [entry componentsSeparatedByString:@"\n"]) {
                if ([line hasPrefix:@"["]) mainGroup = [line isEqual:@"[Desktop Entry]"];
                if (!mainGroup) continue;
                if ([line hasPrefix:@"Exec="] && [line length] > 5) executable = YES;
                if ([line isEqual:@"Hidden=true"] || [line isEqual:@"NoDisplay=true"]) hidden = YES;
            }
            if (!executable || hidden) continue;
            // A package can ship a preferences launcher before its main app.
            NSString *stem = [[path lastPathComponent] stringByDeletingPathExtension];
            if ([stem isEqual:name] || [stem hasSuffix:[@"." stringByAppendingString:name]]) return path;
            if (!candidate) candidate = path;
        }
        if (candidate) return candidate;
    }
    return nil;
}

+ (NSString *)nameInDesktopEntry:(NSString *)path {
    NSString *entry = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    BOOL mainGroup = NO;
    for (NSString *line in [entry componentsSeparatedByString:@"\n"]) {
        if ([line hasPrefix:@"["]) mainGroup = [line isEqual:@"[Desktop Entry]"];
        if (mainGroup && [line hasPrefix:@"Name="] && [line length] > 5)
            return trimWhitespace([line substringFromIndex:5]);
    }
    return nil;
}

// The name a person knows an installed app by, or nil for a package that is
// not an app of its own.
+ (NSString *)appNameForPackage:(NSString *)name architecture:(NSString *)architecture {
    NSString *launcher = [self desktopEntryForPackage:name architecture:architecture];
    if (!launcher) return nil;
    NSString *known = [StoreValidators humanDisplayNameForPackage:name];
    if (![known isEqual:name]) return known;
    NSString *shown = [self nameInDesktopEntry:launcher];
    return [shown length] ? shown : name;
}

- (NSDictionary *)unfinishedInstallation { return unfinishedState(); }

- (void)previewRepairAsync {
    [NSThread detachNewThreadSelector:@selector(previewRepairWorker:) toTarget:self withObject:nil];
}

// The plan for what setting up could not finish. It is a repair only if it
// installs or removes something: the helper refuses any other.
- (void)previewRepairWorker:(id)unused {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    StoreTransactionPreview *preview = [[[StoreTransactionPreview alloc] init] autorelease];
    [preview setAction:@"repair"];
    [preview setTitle:@"Finish Installing"];
    parseAptSimulation(simulation(@"repair", nil), preview);
    if ([preview isOk] && ![[preview toInstall] count] && ![[preview toUpgrade] count] && ![[preview toRemove] count]) {
        [preview setOk:NO];
        [preview setErrorMessage:@"Nothing can be installed again or removed to finish it."];
    }
    [self performSelectorOnMainThread:@selector(deliverPreview:) withObject:preview waitUntilDone:NO];
    [pool drain];
}

- (void)previewUpdateAllAsync {
    [NSThread detachNewThreadSelector:@selector(previewUpdateAllWorker:) toTarget:self withObject:nil];
}

- (void)previewUpdateAllWorker:(id)unused {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    StoreTransactionPreview *preview = [[[StoreTransactionPreview alloc] init] autorelease];
    [preview setAction:@"upgrade-all"];
    [preview setTitle:@"Update System Software"];
    StoreTaskResult *result = simulation(@"upgrade-all", nil);
    parseAptSimulation(result, preview);
    // Kept back because the update would remove something. A package an
    // administrator put on hold is kept back too, and is nobody's question here.
    NSMutableArray *kept = [NSMutableArray arrayWithArray:keptBackPackages([result stdoutString])];
    StoreTaskResult *holds = [StoreTaskResult runExecutable:@"/usr/bin/apt-mark"
        arguments:[NSArray arrayWithObject:@"showhold"]];
    [kept removeObjectsInArray:[[holds stdoutString] componentsSeparatedByString:@"\n"]];
    NSUInteger updates = [[preview toUpgrade] count];
    NSMutableArray *keptNames = [NSMutableArray array];
    for (NSString *name in kept) [keptNames addObject:[StoreAPTBackend appNameForPackage:name architecture:nil] ?: name];
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithObject:keptNames forKey:@"keptNames"];

    if (![result status] && [[preview toRemove] count]) {
        // APT's upgrade does not remove packages. If one day it proposes to,
        // this is where it stops: the helper would refuse the plan as well.
        NSMutableArray *names = [NSMutableArray array];
        for (NSString *entry in [preview toRemove]) [names addObject:entryName(entry)];
        [preview setOk:NO];
        [info setObject:names forKey:@"blocked"];
        [preview setErrorMessage:[NSString stringWithFormat:
            @"Updating everything at once would remove %@. Update System Software never removes software, so nothing was changed. Update apps one at a time to decide.",
            [names componentsJoinedByString:@", "]]];
    } else if (![result status] && !updates && ![[preview toInstall] count]) {
        [preview setOk:NO];
        [preview setErrorMessage:[kept count]
            ? @"The updates that are left each need a review of their own. Open one in Updates to see what it would change."
            : @"Everything is up to date. Nothing was changed."];
    } else if ([preview isOk]) {
        // The apps a person would know by name, in alphabetical order.
        NSMutableArray *apps = [NSMutableArray array];
        NSUInteger appPackages = 0;
        BOOL lumenstep = NO;
        for (NSString *entry in [preview toUpgrade]) {
            NSString *name = entryName(entry);
            if ([name hasPrefix:@"lumenstep-"]) { lumenstep = YES; appPackages++; continue; }
            NSString *shown = [StoreAPTBackend appNameForPackage:name architecture:entryArchitecture(entry)];
            if (!shown) continue;
            appPackages++;
            if (![apps containsObject:shown]) [apps addObject:shown];
        }
        [apps sortUsingSelector:@selector(caseInsensitiveCompare:)];
        if (lumenstep) [apps insertObject:@"LumenStep" atIndex:0];
        [info setObject:apps forKey:@"apps"];
        [info setObject:[NSNumber numberWithUnsignedInteger:appPackages] forKey:@"appPackages"];
        [preview setTitle:updates == 1 ? @"Install 1 update" :
            [NSString stringWithFormat:@"Install %@ updates", LMFormatInteger(updates)]];
        [preview setTargetName:[NSString stringWithFormat:@"%@ updates", LMFormatInteger(updates)]];
    }
    [preview setBatch:info];
    [self performSelectorOnMainThread:@selector(deliverPreview:) withObject:preview waitUntilDone:NO];
    [pool drain];
}

- (void)previewAddRepoAsync:(NSString *)repoId
                        uri:(NSString *)uri
                      suite:(NSString *)suite
                 components:(NSString *)components
                keyringPath:(NSString *)keyringPath {
    NSDictionary *req = [NSDictionary dictionaryWithObjectsAndKeys:
        repoId ?: @"", @"id",
        uri ?: @"", @"uri",
        suite ?: @"", @"suite",
        components ?: @"", @"components",
        keyringPath ?: @"", @"keyring",
        nil];
    [NSThread detachNewThreadSelector:@selector(previewAddRepoWorker:) toTarget:self withObject:req];
}

- (void)previewAddRepoWorker:(NSDictionary *)req {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *repoId = trimWhitespace([req objectForKey:@"id"]);
    NSString *uri = trimWhitespace([req objectForKey:@"uri"]);
    NSString *suite = trimWhitespace([req objectForKey:@"suite"]);
    NSString *components = trimWhitespace([req objectForKey:@"components"]);
    NSString *keyring = trimWhitespace([req objectForKey:@"keyring"]);

    StoreTransactionPreview *preview = [[[StoreTransactionPreview alloc] init] autorelease];
    [preview setAction:@"add-repo"];
    [preview setTitle:[NSString stringWithFormat:@"Add the app source %@", repoId]];
    [preview setRepoId:repoId];
    [preview setRepoURI:uri];
    [preview setRepoSuite:suite];
    [preview setRepoKeyringPath:keyring];

    NSString *normCSV = nil;
    NSString *digest = fileDigest(keyring, 1 << 20);
    if (![StoreValidators isValidRepoId:repoId]) {
        [preview setOk:NO];
        [preview setErrorMessage:@"The short name can have 2 to 48 lowercase letters, numbers and hyphens."];
    } else if (![StoreValidators isValidRepoURI:uri allowFile:allowFileRepos]) {
        [preview setOk:NO];
        [preview setErrorMessage:allowFileRepos
            ? @"The address must start with https:// (or file:/// in this test)."
            : @"The address must start with https:// and have no spaces."];
    } else if (![StoreValidators isValidSuite:suite]) {
        [preview setOk:NO];
        [preview setErrorMessage:@"Enter the release as its publisher writes it, such as stable."];
    } else if (![StoreValidators isValidComponents:components normalizedCSV:&normCSV]) {
        [preview setOk:NO];
        [preview setErrorMessage:@"Enter at least one section, such as main."];
    } else if (!digest) {
        [preview setOk:NO];
        [preview setErrorMessage:@"Choose the publisher’s key file (.gpg or .asc). Store needs it to check that downloads are genuine."];
    } else {
        [preview setDigest:digest];
        [preview setRepoComponents:normCSV];
        StoreTaskResult *gpgRes = [StoreTaskResult runExecutable:@"/usr/bin/gpg"
            arguments:[NSArray arrayWithObjects:@"--batch", @"--no-tty", @"--show-keys", @"--with-fingerprint", keyring, nil]];
        if (![[preview digest] isEqual:fileDigest(keyring, 1 << 20)] || [gpgRes status] != 0 || [[gpgRes stdoutString] rangeOfString:@"pub "].location == NSNotFound) {
            [preview setOk:NO];
            [preview setErrorMessage:@"This file isn’t a key Store can use. Get the publisher’s key again."];
        } else {
            [preview setKeySummary:trimWhitespace([gpgRes stdoutString])];
            [preview setRawOutput:[NSString stringWithFormat:
                @"Will install the selected signing key to /etc/apt/keyrings/lumen-store-%@.gpg\n"
                @"Will write Deb822 source /etc/apt/sources.list.d/lumen-store-%@.sources\n"
                @"URIs: %@\nSuites: %@\nComponents: %@\n\nSigning key details:\n%@",
                repoId, repoId, uri, suite, normCSV, [preview keySummary]]];
            [preview setOk:YES];
        }
    }

    [self performSelectorOnMainThread:@selector(deliverPreview:) withObject:preview waitUntilDone:NO];
    [pool drain];
}

- (void)deliverPreview:(StoreTransactionPreview *)preview {
    [delegate backend:self didPreparePreview:preview];
}

- (void)previewRemoveRepoAsync:(NSString *)repoId {
    [NSThread detachNewThreadSelector:@selector(removeWorker:) toTarget:self withObject:repoId];
}

- (void)removeWorker:(NSString *)repoId {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    StoreTransactionPreview *preview = [[[StoreTransactionPreview alloc] init] autorelease];
    [preview setAction:@"remove-repo"];
    [preview setRepoId:repoId];
    [preview setTitle:[NSString stringWithFormat:@"Remove the app source %@", repoId]];
    if ([StoreValidators isValidRepoId:repoId])
        [preview setDigest:fileDigest(sourcePath(repoId), 1 << 20)];
    if ([preview digest]) {
        NSString *source = [NSString stringWithContentsOfFile:sourcePath(repoId)
            encoding:NSUTF8StringEncoding error:NULL];
        [preview setRepoURI:source];
        [preview setOk:[source length] && [[preview digest] isEqual:fileDigest(sourcePath(repoId), 1 << 20)]];
        if (![preview isOk]) [preview setErrorMessage:@"This source has changed. Reload, then try again."];
        [preview setRawOutput:[NSString stringWithFormat:
            @"Will remove /etc/apt/sources.list.d/lumen-store-%@.sources and its signing key, then refresh APT.", repoId]];
    } else {
        [preview setOk:NO];
        [preview setErrorMessage:@"Store can’t remove this source."];
    }
    [self performSelectorOnMainThread:@selector(deliverPreview:) withObject:preview waitUntilDone:NO];
    [pool drain];
}

- (void)previewFirmwareRefreshAsync {
    [NSThread detachNewThreadSelector:@selector(previewFirmwareRefreshWorker:) toTarget:self withObject:nil];
}

- (void)previewFirmwareRefreshWorker:(id)unused {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    StoreTransactionPreview *preview = [[[StoreTransactionPreview alloc] init] autorelease];
    [preview setAction:@"fwupd-refresh"];
    [preview setTitle:@"Check for device updates"];
    [preview setTargetName:@"the list of device updates"];
    BOOL offline = (getenv("LUMEN_STORE_OFFLINE") != NULL && strcmp(getenv("LUMEN_STORE_OFFLINE"), "1") == 0);
    if (![self isFwupdInstalled]) {
        [preview setOk:NO];
        [preview setErrorMessage:@"Set up device updates first."];
    } else if (offline) {
        [preview setOk:NO];
        [preview setErrorMessage:@"You’re offline. Connect, then check again."];
    } else {
        [preview setOk:YES];
        [preview setRawOutput:@"Will download signed firmware metadata from configured fwupd remotes (LVFS) via fwupdmgr refresh --force."];
    }
    [self performSelectorOnMainThread:@selector(deliverPreview:) withObject:preview waitUntilDone:NO];
    [pool drain];
}

- (void)previewFirmwareUpdateAsync:(StoreFirmwareDevice *)device {
    NSString *devId = [[device deviceId] copy];
    [NSThread detachNewThreadSelector:@selector(previewFirmwareUpdateWorker:)
                             toTarget:self
                           withObject:[devId autorelease]];
}

- (void)previewFirmwareUpdateWorker:(NSString *)deviceId {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    StoreTransactionPreview *preview = [[[StoreTransactionPreview alloc] init] autorelease];
    [preview setAction:@"fwupd-update"];
    [preview setTitle:@"Update a device"];
    [preview setFirmwareDeviceId:deviceId];

    if (![StoreValidators isValidFirmwareDeviceId:deviceId]) {
        [preview setOk:NO];
        [preview setErrorMessage:@"Store can’t update this device."];
        [self performSelectorOnMainThread:@selector(deliverPreview:) withObject:preview waitUntilDone:NO];
        [pool drain];
        return;
    }

    NSDictionary *snap = [self queryFirmwareSnapshot];
    if (![[snap objectForKey:@"installed"] boolValue]) {
        [preview setOk:NO];
        [preview setErrorMessage:@"Set up device updates first."];
    } else if ([[snap objectForKey:@"error"] length]) {
        [preview setOk:NO];
        [preview setErrorMessage:[snap objectForKey:@"error"]];
    } else {
        StoreFirmwareDevice *matched = nil;
        for (StoreFirmwareDevice *dev in [snap objectForKey:@"devices"]) {
            if ([[dev deviceId] isEqual:deviceId]) { matched = dev; break; }
        }
        if (!matched || ![matched hasUpdate]) {
            [preview setOk:NO];
            [preview setErrorMessage:@"This update is no longer offered. Check for device updates again."];
        } else if (![StoreValidators isValidFirmwareVersion:[matched currentVersion]] ||
                   ![StoreValidators isValidFirmwareVersion:[matched updateVersion]]) {
            [preview setOk:NO];
            [preview setErrorMessage:@"The details of this update don’t look right, so Store will not use it."];
        } else {
            [preview setTitle:[NSString stringWithFormat:@"Update %@", [matched name]]];
            [preview setTargetName:[matched name]];
            [preview setFirmwareDeviceId:[matched deviceId]];
            [preview setFirmwareVendor:[matched vendor]];
            [preview setFirmwareCurrentVersion:[matched currentVersion]];
            [preview setFirmwareTargetVersion:[matched updateVersion]];
            [preview setFirmwareUpdateSummary:[matched updateSummary]];
            [preview setFirmwareRemote:[matched updateRemote]];
            [preview setFirmwareNeedsReboot:[matched needsReboot]];
            [preview setFirmwareNeedsShutdown:[matched needsShutdown]];
            [preview setFirmwareRequiresAC:[matched requiresAC]];
            [preview setFirmwareACMissing:[matched isACPowerMissing]];
            [preview setDownloadSummary:[matched formattedUpdateSize]];
            [preview setPlan:[NSString stringWithFormat:@"Fwupd %@ %@ %@\n",
                [matched deviceId], [matched currentVersion], [matched updateVersion]]];
            [preview setOk:YES];
        }
    }
    [self performSelectorOnMainThread:@selector(deliverPreview:) withObject:preview waitUntilDone:NO];
    [pool drain];
}

- (void)previewFirmwareUpdateAllAsync:(NSArray *)devices {
    (void)devices;
    [NSThread detachNewThreadSelector:@selector(previewFirmwareUpdateAllWorker:) toTarget:self withObject:nil];
}

- (void)previewFirmwareUpdateAllWorker:(id)unused {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    StoreTransactionPreview *preview = [[[StoreTransactionPreview alloc] init] autorelease];
    [preview setAction:@"fwupd-update-all"];
    [preview setTitle:@"Update all devices"];

    NSDictionary *snap = [self queryFirmwareSnapshot];
    if (![[snap objectForKey:@"installed"] boolValue]) {
        [preview setOk:NO];
        [preview setErrorMessage:@"Set up device updates first."];
    } else if ([[snap objectForKey:@"error"] length]) {
        [preview setOk:NO];
        [preview setErrorMessage:[snap objectForKey:@"error"]];
    } else {
        NSMutableArray *updatable = [NSMutableArray array];
        NSMutableArray *lines = [NSMutableArray array];
        BOOL anyReboot = NO, anyShutdown = NO, anyAC = NO, anyACMissing = NO;
        for (StoreFirmwareDevice *dev in [snap objectForKey:@"devices"]) {
            if (![dev hasUpdate]) continue;
            if (![StoreValidators isValidFirmwareDeviceId:[dev deviceId]] ||
                ![StoreValidators isValidFirmwareVersion:[dev currentVersion]] ||
                ![StoreValidators isValidFirmwareVersion:[dev updateVersion]]) continue;
            [updatable addObject:dev];
            anyReboot |= [dev needsReboot];
            anyShutdown |= [dev needsShutdown];
            anyAC |= [dev requiresAC];
            anyACMissing |= [dev isACPowerMissing];
            NSString *vendor = [[dev vendor] length] ? [NSString stringWithFormat:@" (%@)", [dev vendor]] : @"";
            [lines addObject:[NSString stringWithFormat:@"%@%@\n  Device ID: %@\n  Version: %@ → %@",
                [dev name], vendor, [dev deviceId], [dev currentVersion], [dev updateVersion]]];
        }
        NSString *plan = canonicalFirmwarePlan(updatable);
        if (![updatable count] || ![plan length]) {
            [preview setOk:NO];
            [preview setErrorMessage:@"There are no device updates right now."];
        } else {
            [preview setTitle:[NSString stringWithFormat:@"Update %lu devices",
                (unsigned long)[updatable count]]];
            [preview setTargetName:[NSString stringWithFormat:@"%lu devices", (unsigned long)[updatable count]]];
            [preview setFirmwareUpdateCount:[updatable count]];
            [preview setFirmwarePlanItems:lines];
            [preview setFirmwareNeedsReboot:anyReboot];
            [preview setFirmwareNeedsShutdown:anyShutdown];
            [preview setFirmwareRequiresAC:anyAC];
            [preview setFirmwareACMissing:anyACMissing];
            [preview setPlan:plan];
            [preview setOk:YES];
        }
    }
    [self performSelectorOnMainThread:@selector(deliverPreview:) withObject:preview waitUntilDone:NO];
    [pool drain];
}

- (void)checkTransactionAsync:(StoreTransactionPreview *)preview {
    [NSThread detachNewThreadSelector:@selector(checkWorker:) toTarget:self withObject:preview];
}

- (void)checkWorker:(StoreTransactionPreview *)preview {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSString *action = [preview action];
    BOOL current = [preview isOk];
    StoreTransactionPreview *reduced = nil;
    if ([action isEqual:@"add-repo"] || [action isEqual:@"remove-repo"]) {
        NSString *path = [action isEqual:@"add-repo"] ? [preview repoKeyringPath] : sourcePath([preview repoId]);
        current &= [[preview digest] isEqual:fileDigest(path, 1 << 20)];
    } else if ([action isEqual:@"fwupd-refresh"]) {
        BOOL offline = (getenv("LUMEN_STORE_OFFLINE") != NULL && strcmp(getenv("LUMEN_STORE_OFFLINE"), "1") == 0);
        current &= [self isFwupdInstalled] && !offline;
    } else if ([action isEqual:@"fwupd-update"]) {
        NSDictionary *snap = [self queryFirmwareSnapshot];
        BOOL matched = NO;
        if ([[snap objectForKey:@"installed"] boolValue] && ![[snap objectForKey:@"error"] length]) {
            for (StoreFirmwareDevice *dev in [snap objectForKey:@"devices"]) {
                if ([[dev deviceId] isEqual:[preview firmwareDeviceId]] &&
                    [[dev currentVersion] isEqual:[preview firmwareCurrentVersion]] &&
                    [[dev updateVersion] isEqual:[preview firmwareTargetVersion]]) {
                    matched = YES;
                    break;
                }
            }
        }
        current &= matched;
    } else if ([action isEqual:@"fwupd-update-all"]) {
        NSDictionary *snap = [self queryFirmwareSnapshot];
        BOOL matched = NO;
        if ([[snap objectForKey:@"installed"] boolValue] && ![[snap objectForKey:@"error"] length]) {
            NSString *livePlan = canonicalFirmwarePlan([snap objectForKey:@"devices"]);
            matched = [livePlan length] && [livePlan isEqual:[preview plan]];
        }
        current &= matched;
    } else {
        BOOL local = [action isEqual:@"install-deb"];
        if (local) current &= [[preview digest] isEqual:fileDigest([preview targetPath], 512LL << 20)];
        if (current) {
            StoreTaskResult *sim = [preview batchTargets] ? simulateTargets(action, [preview batchTargets])
                : simulation(action, local ? [preview targetPath] : [preview targetName]);
            current = ![sim status] && [[preview plan] isEqual:planRecords([sim stdoutString])];
            if (!current && ![sim status] && packageVerb(action)) {
                NSMutableSet *reviewed = [NSMutableSet setWithArray:[[preview plan] componentsSeparatedByString:@"\n"]];
                [reviewed removeObject:@""];
                NSArray *targets = [preview batchTargets] ?: [NSArray arrayWithObject:[preview targetName]];
                reduced = [[[StoreTransactionPreview alloc] init] autorelease];
                parseAptSimulation(sim, reduced);
                current = [reduced isOk] && matchesReviewed([reduced plan], reviewed, targets);
            }
        }
    }
    [self performSelectorOnMainThread:@selector(checked:) withObject:
        [NSArray arrayWithObjects:preview, [NSNumber numberWithBool:current], reduced, nil] waitUntilDone:NO];
    [pool drain];
}
- (void)checked:(NSArray *)result {
    StoreTransactionPreview *preview = [result firstObject];
    BOOL current = [[result objectAtIndex:1] boolValue];
    if (current && [result count] > 2) {
        // Keep the object the controller owns. Only its remaining work goes
        // to the helper, which compares the full digest under both locks.
        StoreTransactionPreview *remaining = [result lastObject];
        [preview setPlan:[remaining plan]];
        [preview setPlanDigest:[remaining planDigest]];
        [preview setToInstall:[remaining toInstall]];
        [preview setToUpgrade:[remaining toUpgrade]];
        [preview setToRemove:[remaining toRemove]];
    }
    [delegate backend:self checked:preview current:current];
}

// --- Privileged Execution (Scoped Helper Boundary with Live Telemetry) ---

static double monotonicSecondsNow(void) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return (double)tv.tv_sec + (double)tv.tv_usec / 1e6;
}

// Parse one line from lumen-store-helper or APT/dpkg output.
// Returns YES if rawLine is an internal @@LUMEN_STORE: control marker that
// should be omitted from the human-facing transaction log.
+ (BOOL)parseTelemetryLine:(NSString *)rawLine intoState:(NSMutableDictionary *)state {
    if (![rawLine length] || !state) return NO;
    NSString *line = [rawLine stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    if ([line hasPrefix:@"@@LUMEN_STORE:"]) {
        NSString *payload = [line substringFromIndex:14];
        [state setObject:[NSNumber numberWithBool:YES] forKey:@"helperStarted"];
        if ([payload hasPrefix:@"STAGE:"]) {
            NSString *stage = [payload substringFromIndex:6];
            if ([stage isEqual:@"verifying"]) {
                [state setObject:[NSNumber numberWithInt:StoreTxPhaseVerifying] forKey:@"phase"];
                [state setObject:@"Checking once more…" forKey:@"step"];
                [state removeObjectForKey:@"lockHolder"];
            } else if ([stage isEqual:@"committing"]) {
                [state setObject:[NSNumber numberWithBool:YES] forKey:@"committed"];
                [state removeObjectForKey:@"listening"];
                StoreTxPhase cur = [[state objectForKey:@"phase"] intValue];
                if (cur < StoreTxPhaseDownloading) {
                    [state setObject:[NSNumber numberWithInt:StoreTxPhaseApplying] forKey:@"phase"];
                }
                if (![[state objectForKey:@"step"] length] ||
                    [[state objectForKey:@"step"] hasPrefix:@"Checking once"]) {
                    [state setObject:@"Starting…" forKey:@"step"];
                }
            } else if ([stage isEqual:@"refreshing"]) {
                [state setObject:[NSNumber numberWithBool:YES] forKey:@"committed"];
                [state setObject:[NSNumber numberWithInt:StoreTxPhaseDownloading] forKey:@"phase"];
                [state setObject:@"Reading the software lists…" forKey:@"step"];
                [state removeObjectForKey:@"lockHolder"];
            }
            return YES;
        }
        // The helper has a cancel line and will honor it until it says "committing".
        if ([payload isEqual:@"CANCEL:listening"]) {
            [state setObject:[NSNumber numberWithBool:YES] forKey:@"listening"];
            return YES;
        }
        if ([payload hasPrefix:@"LOCK:"]) {
            NSString *rest = [payload substringFromIndex:5];
            NSRange sep = [rest rangeOfString:@":"];
            NSString *pidStr = (sep.location != NSNotFound) ? [rest substringToIndex:sep.location] : rest;
            NSString *comm = (sep.location != NSNotFound) ? [rest substringFromIndex:sep.location + 1] : @"apt";
            NSString *holder = ([pidStr length] && [comm length])
                ? [NSString stringWithFormat:@"%@ (PID %@)", comm, pidStr]
                : ([comm length] ? comm : @"another package manager");
            [state setObject:holder forKey:@"lockHolder"];
            [state setObject:[NSNumber numberWithInt:StoreTxPhaseWaitingLock] forKey:@"phase"];
            [state setObject:@"Waiting for another program to finish"
                      forKey:@"step"];
            return YES;
        }
        if ([payload hasPrefix:@"APT_STATUS:"]) {
            [state setObject:[NSNumber numberWithBool:YES] forKey:@"committed"];
            [state removeObjectForKey:@"lockHolder"];
            NSString *aptLine = [payload substringFromIndex:11];
            // Format: <kind>:<pkg_or_id>:<percent>:<human_message>
            NSArray *parts = [aptLine componentsSeparatedByString:@":"];
            // dpkg's own lines, when it sets up what an earlier run left:
            // "processing: configure: NAME" and "status: NAME: installed".
            NSString *first = [parts firstObject];
            if ([first isEqual:@"processing"] && [parts count] >= 3 &&
                [trimWhitespace([parts objectAtIndex:1]) isEqual:@"configure"]) {
                NSString *unit = trimWhitespace([parts objectAtIndex:2]);
                [state setObject:[NSNumber numberWithInt:StoreTxPhaseApplying] forKey:@"phase"];
                if ([StoreValidators isValidPackageName:unit]) {
                    [state setObject:unit forKey:@"unit"];
                    [state setObject:[NSString stringWithFormat:@"Setting up %@", unit] forKey:@"step"];
                }
            } else if ([first isEqual:@"status"] && [parts count] >= 3 &&
                       [trimWhitespace([parts lastObject]) isEqual:@"installed"]) {
                [state setObject:[NSNumber numberWithInteger:
                    [[state objectForKey:@"unitsDone"] integerValue] + 1] forKey:@"unitsDone"];
                [state removeObjectForKey:@"unit"];
            } else if ([parts count] >= 4) {
                NSString *kind = [parts objectAtIndex:0];
                double pct = [[parts objectAtIndex:2] doubleValue];
                NSInteger clamped = (NSInteger)llround(pct < 0.0 ? 0.0 : (pct > 100.0 ? 100.0 : pct));
                NSString *msg = trimWhitespace([[parts subarrayWithRange:NSMakeRange(3, [parts count] - 3)]
                    componentsJoinedByString:@":"]);
                if ([kind isEqual:@"dlstatus"]) {
                    [state setObject:[NSNumber numberWithInt:StoreTxPhaseDownloading] forKey:@"phase"];
                    [state setObject:[NSNumber numberWithInteger:clamped] forKey:@"completed"];
                    [state setObject:[NSNumber numberWithInteger:100] forKey:@"total"];
                    if ([msg length]) [state setObject:msg forKey:@"step"];
                } else if ([kind isEqual:@"pmstatus"] || [kind isEqual:@"pmconffile"]) {
                    [state setObject:[NSNumber numberWithInt:StoreTxPhaseApplying] forKey:@"phase"];
                    [state setObject:[NSNumber numberWithInteger:clamped] forKey:@"completed"];
                    [state setObject:[NSNumber numberWithInteger:100] forKey:@"total"];
                    if ([msg length]) [state setObject:msg forKey:@"step"];
                    // One "Installed" per package: how many are done, and which is under way.
                    NSString *unit = [[[parts objectAtIndex:1] componentsSeparatedByString:@":"] firstObject];
                    if ([StoreValidators isValidPackageName:unit]) {
                        if ([msg hasPrefix:@"Installed "]) {
                            [state setObject:[NSNumber numberWithInteger:
                                [[state objectForKey:@"unitsDone"] integerValue] + 1] forKey:@"unitsDone"];
                        } else [state setObject:unit forKey:@"unit"];
                    }
                } else if ([kind isEqual:@"pmerror"]) {
                    [state setObject:[NSNumber numberWithInt:StoreTxPhaseApplying] forKey:@"phase"];
                    if ([msg length]) [state setObject:msg forKey:@"step"];
                }
            }
            return YES;
        }
        if ([payload hasPrefix:@"PROGRESS:"]) {
            [state setObject:[NSNumber numberWithBool:YES] forKey:@"committed"];
            [state removeObjectForKey:@"lockHolder"];
            NSString *rest = [payload substringFromIndex:9];
            NSArray *parts = [rest componentsSeparatedByString:@":"];
            if ([parts count] >= 3) {
                NSInteger done = [[parts objectAtIndex:0] integerValue];
                NSInteger tot = [[parts objectAtIndex:1] integerValue];
                NSString *msg = trimWhitespace([[parts subarrayWithRange:NSMakeRange(2, [parts count] - 2)]
                    componentsJoinedByString:@":"]);
                [state setObject:[NSNumber numberWithInt:StoreTxPhaseApplying] forKey:@"phase"];
                [state setObject:[NSNumber numberWithInteger:MAX(0, done)] forKey:@"completed"];
                [state setObject:[NSNumber numberWithInteger:MAX(0, tot)] forKey:@"total"];
                if ([msg length]) [state setObject:msg forKey:@"step"];
            }
            return YES;
        }
        return YES;
    }

    NSString *trimmed = trimWhitespace(line);
    if (![trimmed length]) return NO;

    // Detect APT's own human-readable lock wait notice if another process grabbed the lock mid-flight.
    if ([trimmed rangeOfString:@"Waiting for cache lock:"].location != NSNotFound ||
        [trimmed rangeOfString:@"Could not get lock "].location != NSNotFound) {
        NSString *holder = @"another package manager";
        NSRange held = [trimmed rangeOfString:@"held by process "];
        if (held.location != NSNotFound) {
            NSString *tail = trimWhitespace([trimmed substringFromIndex:NSMaxRange(held)]);
            if ([tail hasSuffix:@"."]) tail = [tail substringToIndex:[tail length] - 1];
            if ([tail length]) holder = [NSString stringWithFormat:@"PID %@", tail];
        }
        [state setObject:holder forKey:@"lockHolder"];
        [state setObject:[NSNumber numberWithInt:StoreTxPhaseWaitingLock] forKey:@"phase"];
        [state setObject:@"Waiting for another program to finish"
                  forKey:@"step"];
        return NO;
    }

    // Fallback human-readable step extraction from apt-get / dpkg / fwupdmgr stdout.
    if ([trimmed hasPrefix:@"Get:"]) {
        [state removeObjectForKey:@"lockHolder"];
        if ([[state objectForKey:@"phase"] intValue] != StoreTxPhaseApplying) {
            [state setObject:[NSNumber numberWithInt:StoreTxPhaseDownloading] forKey:@"phase"];
        }
        if (![[state objectForKey:@"total"] integerValue]) {
            [state setObject:trimmed forKey:@"step"];
        }
    } else if ([trimmed hasPrefix:@"Unpacking "] ||
               [trimmed hasPrefix:@"Preparing to unpack "] ||
               [trimmed hasPrefix:@"Setting up "] ||
               [trimmed hasPrefix:@"Removing "] ||
               [trimmed hasPrefix:@"Purging "] ||
               [trimmed hasPrefix:@"Processing triggers for "] ||
               [trimmed hasPrefix:@"Validating signed repository "] ||
               [trimmed hasPrefix:@"Updated firmware "]) {
        [state removeObjectForKey:@"lockHolder"];
        [state setObject:[NSNumber numberWithInt:StoreTxPhaseApplying] forKey:@"phase"];
        if (![[state objectForKey:@"total"] integerValue]) {
            [state setObject:trimmed forKey:@"step"];
        }
    }
    return NO;
}

static void consumeStreamLines(NSMutableData *pendingBytes,
                               NSMutableArray *logLines,
                               NSMutableString *fullOutput,
                               NSMutableDictionary *telemetryState,
                               BOOL flushRemainder,
                               BOOL *outStateChanged,
                               BOOL *outLogChanged) {
    for (;;) {
        const char *bytes = (const char *)[pendingBytes bytes];
        NSUInteger len = [pendingBytes length];
        if (len == 0) break;
        const char *nl = memchr(bytes, '\n', len);
        NSUInteger take = 0;
        NSUInteger consume = 0;
        if (nl) {
            take = (NSUInteger)(nl - bytes);
            consume = take + 1;
        } else if (flushRemainder) {
            take = len;
            consume = len;
        } else {
            break;
        }
        NSString *line = nil;
        if (take > 0) {
            NSUInteger cleanLen = take;
            if (bytes[cleanLen - 1] == '\r') cleanLen--;
            line = [[[NSString alloc] initWithBytes:bytes length:cleanLen encoding:NSUTF8StringEncoding] autorelease];
            if (!line) {
                line = [[[NSString alloc] initWithBytes:bytes length:cleanLen encoding:NSISOLatin1StringEncoding] autorelease];
            }
        } else {
            line = @"";
        }
        [pendingBytes replaceBytesInRange:NSMakeRange(0, consume) withBytes:NULL length:0];

        NSDictionary *before = [[telemetryState copy] autorelease];
        BOOL isControl = [StoreAPTBackend parseTelemetryLine:line intoState:telemetryState];
        if (![before isEqualToDictionary:telemetryState] && outStateChanged) {
            *outStateChanged = YES;
        }
        if (!isControl) {
            if ([fullOutput length] > 0) [fullOutput appendString:@"\n"];
            [fullOutput appendString:line ?: @""];
            if ([line length] > 0) {
                [logLines addObject:line];
                if ([logLines count] > 80) {
                    [logLines removeObjectsInRange:NSMakeRange(0, [logLines count] - 80)];
                }
                if (outLogChanged) *outLogChanged = YES;
            }
        }
    }
}

- (void)executeTransactionAsync:(StoreTransactionPreview *)preview {
    [NSThread detachNewThreadSelector:@selector(executeTransactionWorker:)
                             toTarget:self
                           withObject:[NSArray arrayWithObjects:preview, [NSNumber numberWithInt:[self authorizationRoute]], nil]];
}

- (void)executeTransactionWorker:(NSArray *)request {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    StoreTransactionPreview *preview = [request firstObject];
    NSString *action = [preview action];
    NSMutableArray *helperArgs = [NSMutableArray array];
    BOOL appendTrailingPlan = YES;

    if (packageVerb(action)) {
        [helperArgs addObject:action];
        if ([preview batchTargets]) [helperArgs addObjectsFromArray:[preview batchTargets]];
        else [helperArgs addObject:[preview targetName]];
    } else if ([action isEqual:@"upgrade-all"] || [action isEqual:@"finish"] || [action isEqual:@"repair"]) {
        // "finish" has no plan and so no digest: the helper takes no argument for it.
        [helperArgs addObject:action];
    } else if ([action isEqual:@"install-deb"]) {
        [helperArgs addObject:@"install-deb"];
        [helperArgs addObject:[preview targetPath]];
    } else if ([action isEqual:@"add-repo"]) {
        [helperArgs addObject:@"add-repo"];
        [helperArgs addObject:[preview repoId]];
        [helperArgs addObject:[preview repoURI]];
        [helperArgs addObject:[preview repoSuite]];
        [helperArgs addObject:[preview repoComponents]];
        [helperArgs addObject:[preview repoKeyringPath]];
    } else if ([action isEqual:@"remove-repo"]) {
        [helperArgs addObject:@"remove-repo"];
        [helperArgs addObject:[preview repoId]];
    } else if ([action isEqual:@"refresh"]) {
        [helperArgs addObject:@"refresh"];
    } else if ([action isEqual:@"fwupd-refresh"]) {
        [helperArgs addObject:@"fwupd-refresh"];
        appendTrailingPlan = NO;
    } else if ([action isEqual:@"fwupd-update"]) {
        [helperArgs addObject:@"fwupd-update"];
        [helperArgs addObject:[preview firmwareDeviceId]];
        [helperArgs addObject:[preview firmwareCurrentVersion]];
        [helperArgs addObject:[preview firmwareTargetVersion]];
        appendTrailingPlan = NO;
    } else if ([action isEqual:@"fwupd-update-all"]) {
        [helperArgs addObject:@"fwupd-update-all"];
        [helperArgs addObject:[preview plan]];
        appendTrailingPlan = NO;
    }

    // A reviewed file goes by its digest, and so does an APT plan: the helper
    // compares it with the digest of its own simulation, so a plan of any
    // length is 64 characters here.
    if (appendTrailingPlan) {
        if ([preview digest]) [helperArgs addObject:[preview digest]];
        if ([preview planDigest]) [helperArgs addObject:[preview planDigest]];
    }
    // Privilege boundary. The helper is the only program that runs as root,
    // and the route only decides who vouches for the request:
    // 1. Store is root already, in a disposable container: run it directly.
    // 2. sudo's own rules let this account be root without a password: sudo -n.
    // 3. Otherwise pkexec, where polkit decides and asks when it must.
    // The helper's first argument is the class that selects the polkit action.
    StoreAuthRoute route = [[request lastObject] intValue];
    NSString *helperClass = [StoreAPTBackend helperClassForAction:action];
    NSArray *command = nil;
    if (helperClass && [preview isOk] && [helperArgs count]) {
        [helperArgs insertObject:helperClass atIndex:0];
        command = [self helperCommand:helperArgs route:route];
    }
    NSString *execPath = [command firstObject];
    NSArray *execArgs = [command count] ? [command subarrayWithRange:NSMakeRange(1, [command count] - 1)] : nil;
    BOOL usesPolkit = command && route == StoreAuthRoutePolkit;
    // sudo and pkexec may still refuse, so the helper has started only once it says so.
    BOOL direct = route == StoreAuthRouteRoot;

    [txLock lock];
    activeTxTask = nil;
    activeTxHelperStarted = !usesPolkit;
    activeTxCommitted = !usesPolkit;
    activeTxAuthCanceled = NO;
    activeTxCancelLine = -1;
    activeTxListening = NO;
    lastTxHelperStarted = NO;
    lastTxCommitted = NO;
    lastTxAuthCanceled = NO;
    [txLock unlock];

    int exitCode = 126;
    NSString *output = nil;
    if (!execPath || ![[NSFileManager defaultManager] isExecutableFileAtPath:execPath]) {
        output = @"Administrator privilege boundary unavailable: Polkit (pkexec) is required to run lumen-store-helper.";
    } else {
        NSTask *task = [[[NSTask alloc] init] autorelease];
        NSPipe *outPipe = [NSPipe pipe];
        NSPipe *errPipe = [NSPipe pipe];
        [task setLaunchPath:execPath];
        [task setArguments:execArgs];
        // The helper's standard input is its cancel line. Nothing is written
        // to it. Both ends close on exec, so no other program Store starts
        // can hold the line open by accident.
        int cancelLine[2] = { -1, -1 };
        NSFileHandle *helperInput = [NSFileHandle fileHandleWithNullDevice];
        if (pipe(cancelLine) == 0) {
            fcntl(cancelLine[0], F_SETFD, FD_CLOEXEC);
            fcntl(cancelLine[1], F_SETFD, FD_CLOEXEC);
            helperInput = [[[NSFileHandle alloc] initWithFileDescriptor:cancelLine[0] closeOnDealloc:YES] autorelease];
        }
        [task setStandardInput:helperInput];
        [task setStandardOutput:outPipe];
        [task setStandardError:errPipe];
        NSMutableDictionary *env = [NSMutableDictionary dictionaryWithDictionary:[[NSProcessInfo processInfo] environment]];
        [env setObject:@"C.UTF-8" forKey:@"LC_ALL"];
        [env setObject:@"C.UTF-8" forKey:@"LANG"];
        [env setObject:@"noninteractive" forKey:@"DEBIAN_FRONTEND"];
        [task setEnvironment:env];

        NSMutableDictionary *telemetry = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithInt:usesPolkit ? StoreTxPhaseAuthorizing : StoreTxPhaseVerifying], @"phase",
            [NSNumber numberWithBool:direct], @"helperStarted",
            [NSNumber numberWithBool:NO], @"committed",
            [NSNumber numberWithInteger:0], @"completed",
            [NSNumber numberWithInteger:0], @"total",
            usesPolkit ? @"Waiting for administrator password…" : @"Checking once more…", @"step",
            nil];
        NSMutableData *outPending = [NSMutableData data];
        NSMutableData *errPending = [NSMutableData data];
        NSMutableArray *recentLines = [NSMutableArray array];
        NSMutableString *cleanOutput = [NSMutableString string];

        NS_DURING
            [task launch];
            [txLock lock];
            activeTxTask = [task retain];
            activeTxCancelLine = cancelLine[1];
            [txLock unlock];

            int outFd = [[outPipe fileHandleForReading] fileDescriptor];
            int errFd = [[errPipe fileHandleForReading] fileDescriptor];
            BOOL outOpen = YES, errOpen = YES;
            char chunk[16384];
            StoreTxPhase lastDeliveredPhase = [[telemetry objectForKey:@"phase"] intValue];
            double lastDeliverAt = 0.0;
            // What was read and not yet passed on. A step that then says
            // nothing for minutes must not keep its own name back.
            BOOL undelivered = NO;

            while (outOpen || errOpen) {
                fd_set rfds;
                FD_ZERO(&rfds);
                int maxfd = -1;
                if (outOpen) { FD_SET(outFd, &rfds); if (outFd > maxfd) maxfd = outFd; }
                if (errOpen) { FD_SET(errFd, &rfds); if (errFd > maxfd) maxfd = errFd; }
                struct timeval tv = { .tv_sec = 0, .tv_usec = 250000 };
                int ready = select(maxfd + 1, &rfds, NULL, NULL, &tv);
                if (ready < 0) {
                    if (errno == EINTR) continue;
                    break;
                }
                BOOL stateChanged = NO, logChanged = NO;
                if (ready > 0 && outOpen && FD_ISSET(outFd, &rfds)) {
                    ssize_t n = read(outFd, chunk, sizeof(chunk));
                    if (n > 0) {
                        [outPending appendBytes:chunk length:(NSUInteger)n];
                        consumeStreamLines(outPending, recentLines, cleanOutput, telemetry, NO,
                                           &stateChanged, &logChanged);
                    } else {
                        outOpen = NO;
                    }
                }
                if (ready > 0 && errOpen && FD_ISSET(errFd, &rfds)) {
                    ssize_t n = read(errFd, chunk, sizeof(chunk));
                    if (n > 0) {
                        [errPending appendBytes:chunk length:(NSUInteger)n];
                        consumeStreamLines(errPending, recentLines, cleanOutput, telemetry, NO,
                                           &stateChanged, &logChanged);
                    } else {
                        errOpen = NO;
                    }
                }

                BOOL helperNow = [[telemetry objectForKey:@"helperStarted"] boolValue];
                BOOL committedNow = [[telemetry objectForKey:@"committed"] boolValue];
                BOOL listeningNow = [[telemetry objectForKey:@"listening"] boolValue];
                if (helperNow || committedNow || listeningNow) {
                    [txLock lock];
                    if (helperNow) activeTxHelperStarted = YES;
                    if (committedNow) activeTxCommitted = YES;
                    activeTxListening = listeningNow && !committedNow;
                    [txLock unlock];
                }

                StoreTxPhase curPhase = [[telemetry objectForKey:@"phase"] intValue];
                double now = monotonicSecondsNow();
                undelivered |= stateChanged || logChanged;
                if (undelivered &&
                    (curPhase != lastDeliveredPhase || (now - lastDeliverAt) >= 0.10)) {
                    undelivered = NO;
                    lastDeliveredPhase = curPhase;
                    lastDeliverAt = now;
                    NSMutableDictionary *snap = [NSMutableDictionary dictionaryWithDictionary:telemetry];
                    [snap setObject:preview forKey:@"preview"];
                    [snap setObject:[recentLines componentsJoinedByString:@"\n"] forKey:@"liveOutput"];
                    [self performSelectorOnMainThread:@selector(deliverTransactionUpdate:)
                                           withObject:snap
                                        waitUntilDone:NO];
                }
            }

            BOOL tailState = NO, tailLog = NO;
            consumeStreamLines(outPending, recentLines, cleanOutput, telemetry, YES, &tailState, &tailLog);
            consumeStreamLines(errPending, recentLines, cleanOutput, telemetry, YES, &tailState, &tailLog);
            if (tailState || tailLog) {
                NSMutableDictionary *snap = [NSMutableDictionary dictionaryWithDictionary:telemetry];
                [snap setObject:preview forKey:@"preview"];
                [snap setObject:[recentLines componentsJoinedByString:@"\n"] forKey:@"liveOutput"];
                [self performSelectorOnMainThread:@selector(deliverTransactionUpdate:)
                                       withObject:snap
                                    waitUntilDone:NO];
            }

            if (LMTaskEnded(task)) {
                exitCode = ([task terminationReason] == NSTaskTerminationReasonUncaughtSignal)
                    ? (128 + [task terminationStatus])
                    : [task terminationStatus];
                output = [[cleanOutput copy] autorelease];
            } else {
                exitCode = 127;
                output = @"Couldn’t confirm the change. Reload to check what’s installed.";
            }
        NS_HANDLER
            output = [NSString stringWithFormat:@"Failed to run %@: %@", execPath, [localException reason]];
            exitCode = 127;
        NS_ENDHANDLER

        [txLock lock];
        lastTxHelperStarted = [[telemetry objectForKey:@"helperStarted"] boolValue];
        lastTxCommitted = [[telemetry objectForKey:@"committed"] boolValue];
        lastTxAuthCanceled = activeTxAuthCanceled;
        if (activeTxCancelLine >= 0) close(activeTxCancelLine);
        else if (cancelLine[1] >= 0 && !activeTxTask) close(cancelLine[1]);
        activeTxCancelLine = -1;
        activeTxListening = NO;
        [activeTxTask release];
        activeTxTask = nil;
        activeTxHelperStarted = NO;
        activeTxCommitted = NO;
        activeTxAuthCanceled = NO;
        [txLock unlock];

        if (![output length]) {
            if (exitCode == 0) output = @"Transaction completed successfully.";
            else if (lastTxAuthCanceled && !lastTxHelperStarted) output = @"Canceled before administrator authorization.";
            else output = @"Transaction failed or was canceled.";
        }
    }

    NSDictionary *payload = [NSDictionary dictionaryWithObjectsAndKeys:
        preview, @"preview",
        [NSNumber numberWithInt:exitCode], @"status",
        output, @"output",
        nil];
    [self performSelectorOnMainThread:@selector(deliverTransactionResult:) withObject:payload waitUntilDone:NO];
    [pool drain];
}

- (void)deliverTransactionUpdate:(NSDictionary *)payload {
    if ([delegate respondsToSelector:@selector(backend:didUpdateTransaction:info:)]) {
        [delegate backend:self
     didUpdateTransaction:[payload objectForKey:@"preview"]
                     info:payload];
    }
}

- (void)deliverTransactionResult:(NSDictionary *)payload {
    [delegate backend:self
 didFinishTransaction:[payload objectForKey:@"preview"]
               status:[[payload objectForKey:@"status"] intValue]
               output:[payload objectForKey:@"output"]];
}

@end
