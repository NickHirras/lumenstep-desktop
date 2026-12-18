// SPDX-License-Identifier: GPL-2.0-or-later
#import "StoreAPTBackend.h"
#import "StorePlan.h"
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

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
        [task waitUntilExit];
        res->status = [task terminationStatus];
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

static NSString *sourcePath(NSString *repo) {
    return [NSString stringWithFormat:@"/etc/apt/sources.list.d/lumen-store-%@.sources", repo];
}

static StoreTaskResult *simulation(NSString *action, NSString *target) {
    NSMutableArray *args = [NSMutableArray arrayWithObjects:@"-s", @"--no-show-upgraded",
        @"-o", @"APT::Get::AllowUnauthenticated=false",
        @"-o", @"Acquire::AllowInsecureRepositories=false",
        @"-o", @"Acquire::AllowDowngradeToInsecureRepositories=false", nil];
    if ([action isEqual:@"upgrade-pkg"]) [args addObject:@"--only-upgrade"];
    [args addObject:[action isEqual:@"remove-pkg"] ? @"remove" : @"install"];
    [args addObject:@"--"];
    [args addObject:target];
    return [StoreTaskResult runExecutable:@"/usr/bin/apt-get" arguments:args];
}

static NSString *planRecords(NSString *output) {
    NSMutableString *plan = [NSMutableString string];
    for (NSString *line in [output componentsSeparatedByString:@"\n"])
        if (store_plan_record([line UTF8String])) [plan appendFormat:@"%@\n", line];
    return plan;
}

static void parseAptSimulation(StoreTaskResult *result, StoreTransactionPreview *preview) {
    NSString *output = [result combinedOutput];
    [preview setPlan:planRecords([result stdoutString])];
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
        if (![errors count]) [errors addObject:[output length] ? output : @"APT could not calculate a plan. Reload the catalog."];
    } else if (!([installs count] + [removes count] + [upgrades count])) {
        [errors addObject:@"APT proposed no package changes. Reload the catalog and check the installed version."];
    } else if ([[preview plan] lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > STORE_PLAN_LIMIT) {
        [errors addObject:@"This plan is too large to review safely here. Ask your administrator to review it in APT."];
    }
    [preview setOk:![errors count]];
    if ([errors count]) {
        [preview setErrorMessage:[errors componentsJoinedByString:@"\n"]];
    }
}

@implementation StoreAPTBackend

- (id)initWithDelegate:(id <StoreAPTBackendDelegate>)del {
    self = [super init];
    if (!self) return nil;
    delegate = del;

    NSFileManager *fm = [NSFileManager defaultManager];
    helperPath = [@"/usr/libexec/lumen-store-helper" retain];

    const char *xdgCache = getenv("XDG_CACHE_HOME");
    NSString *baseCache = (xdgCache && xdgCache[0] == '/')
        ? [NSString stringWithUTF8String:xdgCache]
        : @"/tmp/lumen-store-cache";
    cacheDir = [[baseCache stringByAppendingPathComponent:@"lumen-store/screenshots"] retain];
    [fm createDirectoryAtPath:cacheDir withIntermediateDirectories:YES attributes:nil error:NULL];

    struct stat st;
    allowFileRepos = (lstat("/etc/lumen-store/allow-file-repos", &st) == 0 &&
                      S_ISREG(st.st_mode) && st.st_uid == 0 && (st.st_mode & 0022) == 0);
    return self;
}

- (void)dealloc {
    [helperPath release];
    [cacheDir release];
    [super dealloc];
}

- (BOOL)allowFileRepos { return allowFileRepos; }
- (NSString *)helperPath { return helperPath; }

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
                [repos addObject:r];
            }
        } else {
            for (NSString *rawLine in [content componentsSeparatedByString:@"\n"]) {
                NSString *line = trimWhitespace(rawLine);
                if (![line length] || [line hasPrefix:@"#"]) continue;
                if (![line hasPrefix:@"deb "] && ![line hasPrefix:@"deb-src "]) continue;
                NSString *signedBy = @"System trusted keyring";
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
                [repos addObject:r];
            }
        }
    }
    return repos;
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

    // 1. Read installed packages via dpkg-query (fast, authoritative).
    StoreTaskResult *dpkgRes = [StoreTaskResult runExecutable:@"/usr/bin/dpkg-query"
        arguments:[NSArray arrayWithObjects:
            @"-W",
            @"-f=${Package}\t${Version}\t${Status}\t${Section}\t${Installed-Size}\t${Architecture}\t${Maintainer}\t${Homepage}\t${binary:Summary}\n",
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

    // Fast C stanza parser over availData bytes.
    if (availData && [availData length] > 0) {
        const char *bytes = (const char *)[availData bytes];
        const char *end = bytes + [availData length];
        const char *p = bytes;

        const char *pkgPtr = NULL; size_t pkgLen = 0;
        const char *verPtr = NULL; size_t verLen = 0;
        const char *secPtr = NULL; size_t secLen = 0;
        const char *archPtr = NULL; size_t archLen = 0;
        const char *maintPtr = NULL; size_t maintLen = 0;
        const char *homePtr = NULL; size_t homeLen = 0;
        const char *descPtr = NULL; size_t descLen = 0;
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
                } else if (lineLen > 16 && strncmp(p, "Installed-Size: ", 16) == 0) {
                    instSize = strtoll(p + 16, NULL, 10);
                } else if (lineLen > 6 && strncmp(p, "Size: ", 6) == 0) {
                    dlSize = strtoll(p + 6, NULL, 10);
                }
            } else {
                if (pkgPtr && pkgLen > 0) {
                    NSString *pkgName = makeStringFromBytes(pkgPtr, pkgLen);
                    StorePackage *existing = [byName objectForKey:pkgName];
                    if (!existing) {
                        StorePackage *pkg = [[[StorePackage alloc] init] autorelease];
                        [pkg setName:pkgName];
                        [pkg setDisplayName:[StoreValidators humanDisplayNameForPackage:pkgName]];
                        if (verPtr) [pkg setVersion:makeStringFromBytes(verPtr, verLen)];
                        if (secPtr) [pkg setSection:makeStringFromBytes(secPtr, secLen)];
                        if (archPtr) [pkg setArchitecture:makeStringFromBytes(archPtr, archLen)];
                        if (maintPtr) [pkg setMaintainer:makeStringFromBytes(maintPtr, maintLen)];
                        if (homePtr) [pkg setHomepage:makeStringFromBytes(homePtr, homeLen)];
                        if (descPtr) [pkg setSummary:makeStringFromBytes(descPtr, descLen)];
                        [pkg setInstalledSizeKB:instSize];
                        [pkg setDownloadSizeBytes:dlSize];
                        [pkg setFeatured:[featuredSet containsObject:pkgName]];
                        [pkg setCategory:[StoreValidators categoryForSection:[pkg section] packageName:pkgName]];
                        [byName setObject:pkg forKey:pkgName];
                    } else {
                        if (verPtr && ![[existing version] length]) {
                            [existing setVersion:makeStringFromBytes(verPtr, verLen)];
                        } else if (verPtr && [existing isInstalled]) {
                            // Keep latest candidate version from APT lists
                            [existing setVersion:makeStringFromBytes(verPtr, verLen)];
                        }
                        if (descPtr && ![[existing summary] length])
                            [existing setSummary:makeStringFromBytes(descPtr, descLen)];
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
                instSize = 0; dlSize = 0;
            }
            if (!nl) break;
            p = nl + 1;
        }
        [innerPool drain];
    }

    // 3. Check upgradable packages safely via apt-get -s upgrade (read-only).
    NSUInteger upgradableCount = 0;
    StoreTaskResult *upRes = [StoreTaskResult runExecutable:@"/usr/bin/apt-get"
        arguments:[NSArray arrayWithObjects:@"-s", @"--no-show-upgraded", @"upgrade", nil]];
    if ([upRes status] == 0) {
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
                    }
                }
            }
        }
    }

    if ([dpkgRes status] || ![availData length] || [upRes status]) {
        NSString *reason = [dpkgRes status] ? @"Could not read installed packages." :
            (![availData length] ? @"No package indexes available." : @"Could not check for upgrades.");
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

    NSDictionary *result = [NSDictionary dictionaryWithObjectsAndKeys:
        ordered, @"packages",
        byName, @"byName",
        repos, @"repositories",
        [NSNumber numberWithUnsignedInteger:installedCount], @"installedCount",
        [NSNumber numberWithUnsignedInteger:upgradableCount], @"upgradableCount",
        nil];

    [self performSelectorOnMainThread:@selector(deliverCatalog:) withObject:result waitUntilDone:NO];
    [pool drain];
}

- (void)catalogFailed:(NSString *)reason { [delegate backend:self didFailCatalog:reason]; }

- (void)deliverCatalog:(NSDictionary *)catalog {
    [delegate backend:self didLoadCatalog:catalog];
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
        arguments:[NSArray arrayWithObjects:@"show", @"--", pkgName, nil]];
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

    if ([fm fileExistsAtPath:jsonPath]) {
        jsonData = [NSData dataWithContentsOfFile:jsonPath];
    } else if (!offline) {
        NSString *apiURL = [NSString stringWithFormat:@"https://screenshots.debian.net/json/package/%@", pkgName];
        jsonData = [self downloadHttpsURL:apiURL maxBytes:262144];
        if (jsonData && [jsonData length] > 0) {
            [fm createDirectoryAtPath:pkgCacheDir withIntermediateDirectories:YES attributes:nil error:NULL];
            [jsonData writeToFile:jsonPath atomically:YES];
        } else {
            statusMsg = @"No screenshots available on screenshots.debian.net for this package.";
        }
    } else {
        statusMsg = @"Offline mode: screenshots.debian.net preview unavailable.";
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
                    NSString *ver = [item objectForKey:@"version"] ?: @"";
                    if (![StoreValidators isValidScreenshotURL:smallURL]) continue;
                    if (fullURL && ![StoreValidators isValidScreenshotURL:fullURL]) fullURL = smallURL;

                    NSString *imgPath = [pkgCacheDir stringByAppendingPathComponent:
                        [NSString stringWithFormat:@"small-%lu.png", (unsigned long)i]];
                    NSData *imgData = nil;
                    if ([fm fileExistsAtPath:imgPath]) {
                        imgData = [NSData dataWithContentsOfFile:imgPath];
                    } else if (!offline) {
                        imgData = [self downloadHttpsURL:smallURL maxBytes:4194304];
                        if (imgData && [imgData length] > 0) {
                            [fm createDirectoryAtPath:pkgCacheDir withIntermediateDirectories:YES attributes:nil error:NULL];
                            [imgData writeToFile:imgPath atomically:YES];
                        }
                    }
                    NSImage *img = imgData ? [[[NSImage alloc] initWithData:imgData] autorelease] : nil;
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
        statusMsg = @"No screenshots available on screenshots.debian.net for this package.";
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
            [[NSFileManager defaultManager] createDirectoryAtPath:pkgCacheDir
                                      withIntermediateDirectories:YES attributes:nil error:NULL];
            [data writeToFile:imgPath atomically:YES];
            img = [[[NSImage alloc] initWithData:data] autorelease];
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
        else if ([line hasPrefix:@"Depends: "]) [pkg setDepends:trimWhitespace([line substringFromIndex:9])];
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
    [preview setTitle:[NSString stringWithFormat:@"Install local package %@", [pkg name]]];
    [preview setTargetName:[pkg name]];
    [preview setTargetPath:realPath];

    [preview setDigest:digest];
    parseAptSimulation(simulation([preview action], realPath), preview);
    if (![digest isEqual:fileDigest(realPath, 512LL << 20)]) {
        [preview setOk:NO];
        [preview setErrorMessage:@"The archive changed during inspection. Open the file again."];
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
        [preview setErrorMessage:@"Package name failed strict Debian validation."];
        [self performSelectorOnMainThread:@selector(deliverPreview:) withObject:preview waitUntilDone:NO];
        [pool drain];
        return;
    }

    NSString *verb = [action isEqual:@"install-pkg"] ? @"Install" :
        [action isEqual:@"upgrade-pkg"] ? @"Update" : [action isEqual:@"remove-pkg"] ? @"Remove" : nil;
    if (verb) {
        [preview setTitle:[NSString stringWithFormat:@"%@ %@", verb, pkgName]];
        parseAptSimulation(simulation(action, pkgName), preview);
    } else [preview setErrorMessage:@"Unsupported package action."];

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
    [preview setTitle:[NSString stringWithFormat:@"Add signed repository %@", repoId]];
    [preview setRepoId:repoId];
    [preview setRepoURI:uri];
    [preview setRepoSuite:suite];
    [preview setRepoKeyringPath:keyring];

    NSString *normCSV = nil;
    NSString *digest = fileDigest(keyring, 1 << 20);
    if (![StoreValidators isValidRepoId:repoId]) {
        [preview setOk:NO];
        [preview setErrorMessage:@"Repository ID must be 2–48 lowercase letters, digits, or hyphens."];
    } else if (![StoreValidators isValidRepoURI:uri allowFile:allowFileRepos]) {
        [preview setOk:NO];
        [preview setErrorMessage:allowFileRepos
            ? @"Repository URI must use https:// (or file:/// in this disposable test sandbox)."
            : @"Repository URI must use https:// with no whitespace or special characters."];
    } else if (![StoreValidators isValidSuite:suite]) {
        [preview setOk:NO];
        [preview setErrorMessage:@"Suite must be a valid Debian distribution suite name (e.g. trixie)."];
    } else if (![StoreValidators isValidComponents:components normalizedCSV:&normCSV]) {
        [preview setOk:NO];
        [preview setErrorMessage:@"Specify one or more valid components (e.g. main or main contrib)."];
    } else if (!digest) {
        [preview setOk:NO];
        [preview setErrorMessage:@"A signing OpenPGP keyring file (.gpg or .asc) is required. Unauthenticated repositories are not permitted."];
    } else {
        [preview setDigest:digest];
        [preview setRepoComponents:normCSV];
        StoreTaskResult *gpgRes = [StoreTaskResult runExecutable:@"/usr/bin/gpg"
            arguments:[NSArray arrayWithObjects:@"--batch", @"--no-tty", @"--show-keys", @"--with-fingerprint", keyring, nil]];
        if (![[preview digest] isEqual:fileDigest(keyring, 1 << 20)] || [gpgRes status] != 0 || [[gpgRes stdoutString] rangeOfString:@"pub "].location == NSNotFound) {
            [preview setOk:NO];
            [preview setErrorMessage:@"Selected keyring file does not contain a valid OpenPGP public key."];
        } else {
            [preview setKeySummary:trimWhitespace([gpgRes stdoutString])];
            [preview setRawOutput:[NSString stringWithFormat:
                @"Will install the selected keyring to /etc/apt/keyrings/lumen-store-%@.gpg\n"
                @"Will write Deb822 source /etc/apt/sources.list.d/lumen-store-%@.sources\n"
                @"URIs: %@\nSuites: %@\nComponents: %@\n\nKeyring details:\n%@",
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
    [preview setTitle:[NSString stringWithFormat:@"Remove repository %@", repoId]];
    if ([StoreValidators isValidRepoId:repoId])
        [preview setDigest:fileDigest(sourcePath(repoId), 1 << 20)];
    if ([preview digest]) {
        NSString *source = [NSString stringWithContentsOfFile:sourcePath(repoId)
            encoding:NSUTF8StringEncoding error:NULL];
        [preview setRepoURI:source];
        [preview setOk:[source length] && [[preview digest] isEqual:fileDigest(sourcePath(repoId), 1 << 20)]];
        if (![preview isOk]) [preview setErrorMessage:@"Source changed. Reload the catalog."];
        [preview setRawOutput:[NSString stringWithFormat:
            @"Will remove /etc/apt/sources.list.d/lumen-store-%@.sources and its keyring, then refresh APT.", repoId]];
    } else {
        [preview setOk:NO];
        [preview setErrorMessage:@"Invalid repository identifier."];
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
    if ([action isEqual:@"add-repo"] || [action isEqual:@"remove-repo"]) {
        NSString *path = [action isEqual:@"add-repo"] ? [preview repoKeyringPath] : sourcePath([preview repoId]);
        current &= [[preview digest] isEqual:fileDigest(path, 1 << 20)];
    } else {
        BOOL local = [action isEqual:@"install-deb"];
        if (local) current &= [[preview digest] isEqual:fileDigest([preview targetPath], 512LL << 20)];
        if (current) {
            StoreTaskResult *sim = simulation(action, local ? [preview targetPath] : [preview targetName]);
            current = ![sim status] && [[preview plan] isEqual:planRecords([sim stdoutString])];
        }
    }
    [self performSelectorOnMainThread:@selector(checked:) withObject:
        [NSArray arrayWithObjects:preview, [NSNumber numberWithBool:current], nil] waitUntilDone:NO];
    [pool drain];
}
- (void)checked:(NSArray *)result {
    [delegate backend:self checked:[result firstObject] current:[[result lastObject] boolValue]];
}

// --- Privileged Execution (Scoped Helper Boundary) ---

- (void)executeTransactionAsync:(StoreTransactionPreview *)preview {
    [NSThread detachNewThreadSelector:@selector(executeTransactionWorker:)
                             toTarget:self
                           withObject:preview];
}

- (void)executeTransactionWorker:(StoreTransactionPreview *)preview {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *action = [preview action];
    NSMutableArray *helperArgs = [NSMutableArray array];

    if ([action isEqual:@"install-pkg"] || [action isEqual:@"remove-pkg"] || [action isEqual:@"upgrade-pkg"]) {
        [helperArgs addObject:action];
        [helperArgs addObject:[preview targetName]];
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
    }

    if ([preview digest]) [helperArgs addObject:[preview digest]];
    if ([preview plan]) [helperArgs addObject:[preview plan]];
    NSString *execPath = nil;
    NSMutableArray *execArgs = [NSMutableArray array];

    // Privilege boundary:
    // 1. Inside a disposable container already running as UID 0, invoke scoped helper directly.
    // 2. On an unprivileged desktop session, invoke through Polkit (pkexec).
    // Never invoke sudo or bypass Polkit.
    if (getenv("LUMEN_STORE_PREVIEW") || ![preview isOk]) {
        [helperArgs removeAllObjects];
    } else if (geteuid() == 0) {
        execPath = helperPath;
        [execArgs addObjectsFromArray:helperArgs];
    } else if ([[NSFileManager defaultManager] isExecutableFileAtPath:@"/usr/bin/pkexec"]) {
        execPath = @"/usr/bin/pkexec";
        [execArgs addObject:helperPath];
        [execArgs addObjectsFromArray:helperArgs];
    }

    int exitCode = 126;
    NSString *output = nil;
    if (!execPath) {
        output = @"Administrator privilege boundary unavailable: Polkit (pkexec) is required to run lumen-store-helper.";
    } else {
        StoreTaskResult *res = [StoreTaskResult runExecutable:execPath arguments:execArgs];
        exitCode = [res status];
        output = [res combinedOutput];
        if (![output length]) {
            output = (exitCode == 0) ? @"Transaction completed successfully." : @"Transaction failed or was cancelled.";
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

- (void)deliverTransactionResult:(NSDictionary *)payload {
    [delegate backend:self
 didFinishTransaction:[payload objectForKey:@"preview"]
               status:[[payload objectForKey:@"status"] intValue]
               output:[payload objectForKey:@"output"]];
}

@end
