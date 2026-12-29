// SPDX-License-Identifier: GPL-2.0-or-later
#define _GNU_SOURCE
#import "LNProject.h"
#import "LNLibrary.h"
#import "LNKnowledge.h"
#import "LNArtboard.h"
#import "../kit/LumenFormats.h"
#import "../kit/LumenNames.h"
#include <glib.h>
#include <dirent.h>
#include <fcntl.h>
#include <linux/openat2.h>
#include <sys/syscall.h>
#include <unistd.h>

// Never run Git, parse project files, follow links or open a device for
// reading. Pin each component before examining it. Keep only a digest, not
// a list of filenames, for a folder. Refuse a partial or unstable walk.
enum { entryLimit = 16384, depthLimit = 24 };
static int pin(int parent, const char *name, int flags) {
    struct open_how how = { .flags = flags | O_CLOEXEC, .resolve = RESOLVE_NO_SYMLINKS };
    if (parent != AT_FDCWD) how.resolve |= RESOLVE_NO_XDEV;
    return syscall(SYS_openat2,parent,name,&how,sizeof(how));
}

static void fingerprint(GChecksum *sum, const struct stat *s) {
    gint64 fields[] = { s->st_dev, s->st_ino, s->st_size, s->st_mtim.tv_sec,
                        s->st_mtim.tv_nsec, s->st_ctim.tv_sec, s->st_ctim.tv_nsec };
    g_checksum_update(sum,(const guchar *)fields,sizeof(fields));
}

static int compareNames(const void *a, const void *b) {
    return strcmp(*(char *const *)a,*(char *const *)b);
}

static int scan(int fd, GChecksum *sum, int depth, int *left, LMDiskAsk *ask) {
    if (depth > depthLimit) return E2BIG;
    int reader=pin(fd,".",O_DIRECTORY|O_RDONLY);
    if (reader<0) return errno;
    DIR *dir=fdopendir(reader);
    if (!dir) { int error=errno; close(reader); return error; }
    GPtrArray *names=g_ptr_array_new_with_free_func(g_free);
    int error=0;
    for (;;) {
        errno=0;
        struct dirent *entry=readdir(dir);
        if (!entry) { error=errno; break; }
        if (!strcmp(entry->d_name,".") || !strcmp(entry->d_name,"..")) continue;
        if (--*left<0) { error=E2BIG; break; }
        if (entry->d_name[0]!='.') g_ptr_array_add(names,g_strdup(entry->d_name));
    }
    closedir(dir);
    g_ptr_array_sort(names,compareNames);
    for (guint i=0; !error && i<names->len; i++) {
        if ([ask isCancelled]) { error=ECANCELED; break; }
        const char *name=g_ptr_array_index(names,i);
        int child=pin(fd,name,O_PATH|O_NOFOLLOW);
        if (child<0) {
            if (errno!=EXDEV) error=errno;
            continue;
        }
        struct stat s;
        if (fstat(child,&s)) error=errno;
        else if (S_ISREG(s.st_mode) || S_ISDIR(s.st_mode)) {
            g_checksum_update(sum,(const guchar *)name,strlen(name)+1);
            if (S_ISREG(s.st_mode)) fingerprint(sum,&s);
            else {
                error=scan(child,sum,depth+1,left,ask);
                g_checksum_update(sum,(const guchar *)"/",1);
            }
        }
        close(child);
    }
    g_ptr_array_free(names,TRUE);
    return error;
}

id LNProjectProbe(NSString *path, id context, LMDiskAsk *ask) {
    if (![path isKindOfClass:[NSString class]] || ![path isAbsolutePath] || [path length]<2 ||
        [[path pathComponents] containsObject:@".."] || ![LMNameWithoutMarks(path) isEqual:path] ||
        [path rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].length ||
        [[LMDisk shared] mayAnswerLate:path]) {
        [ask fail:EINVAL reason:@"Choose a file or project folder on this computer."];
        return nil;
    }
    int fd=pin(AT_FDCWD,[path fileSystemRepresentation],O_PATH);
    if (fd<0) {
        int error=errno;
        [ask fail:error reason:error==ELOOP ? @"Choose the original file or folder instead of a link." : nil];
        return nil;
    }
    struct stat s, after;
    int error=fstat(fd,&s) ? errno : 0;
    int left=entryLimit;
    GChecksum *sum=g_checksum_new(G_CHECKSUM_SHA256);
    if (!error) {
        if (S_ISREG(s.st_mode)) fingerprint(sum,&s);
        else if (S_ISDIR(s.st_mode)) {
            error=scan(fd,sum,0,&left,ask);
            if (error==ENOENT) error=EAGAIN;
            if (!error && (fstat(fd,&after) || s.st_ctim.tv_sec!=after.st_ctim.tv_sec ||
                           s.st_ctim.tv_nsec!=after.st_ctim.tv_nsec)) error=EAGAIN;
        } else error=EINVAL;
    }
    close(fd);
    NSDictionary *result=nil;
    if (!error) result=[NSDictionary dictionaryWithObjectsAndKeys:
        [NSString stringWithFormat:@"%llu:%llu",(unsigned long long)s.st_dev,(unsigned long long)s.st_ino],@"identity",
        [NSNumber numberWithBool:S_ISDIR(s.st_mode)],@"folder",
        [NSString stringWithUTF8String:g_checksum_get_string(sum)],@"version",nil];
    else [ask fail:error reason:error==E2BIG ? @"Choose a smaller folder or link the relevant files."
        : @"Couldn’t check this source. Choose a readable local file or folder and try again."];
    g_checksum_free(sum);
    return result;
}

NSArray *LNProjectLink(NSArray *sources, NSString *path, NSArray *ids, NSDictionary *version) {
    if (!version || [sources count]>=LNProjectSourceLimit) return nil;
    for (NSDictionary *source in sources)
        if ([[source objectForKey:@"path"] isEqual:path] &&
            [[NSSet setWithArray:[source objectForKey:@"ids"]] isEqual:[NSSet setWithArray:ids]]) return nil;
    NSDictionary *link=[NSDictionary dictionaryWithObjectsAndKeys:path,@"path",ids,@"ids",version,@"baseline",nil];
    return [(sources ?: [NSArray array]) arrayByAddingObject:link];
}

NSArray *LNProjectDecisions(NSDictionary *note) {
    NSMutableArray *out=[NSMutableArray array];
    for (NSDictionary *item in LNVisibleArtwork(note))
        if ([[item objectForKey:@"type"] isEqual:@"check"] && ![[item objectForKey:@"checked"] boolValue])
            [out addObject:item];
    return out;
}

NSArray *LNProjectReviewIDs(NSDictionary *note, NSArray *selection) {
    NSSet *selected=[selection count] ? [NSSet setWithArray:selection] : nil;
    NSMutableArray *ids=[NSMutableArray array];
    for (NSDictionary *item in LNVisibleArtwork(note))
        if (!selected || [selected containsObject:LNKey(item)]) [ids addObject:LNKey(item)];
    return ids;
}

// Deliberately independent of the report. No paths, linked pages or names
// get copied into the draft, even when a note has agent access.
NSString *LNProjectPrompt(void) {
    return @"Review this notebook against the current implementation in the project folder I attach. "
        "Ask me to attach it first if it’s missing. Show what changed, what’s missing and what needs updating. "
        "Cite each file and line you checked, distinguish guesses from evidence, and list outstanding decisions. "
        "Suggest updates for review in Notes. Leave the implementation untouched.";
}

static id checkSources(NSString *path, id context, LMDiskAsk *ask) {
    NSMutableArray *result=[NSMutableArray array];
    for (NSDictionary *source in context) {
        if ([ask isCancelled]) return nil;
        id snapshot=LNProjectProbe([source objectForKey:@"path"],nil,ask);
        [result addObject:snapshot ?: ([ask failureCode]==ENOENT ? @"Missing" : @"Unavailable")];
    }
    return result;
}

@interface NSObject (LNProjectOwner)
- (void)projectChecked:(LNProject *)project;
@end

@implementation LNProject
- (id)initWithNote:(NSDictionary *)note {
    if ((self=[super init])) {
        noteID=[[note objectForKey:@"id"] copy];
        sources=[[note objectForKey:@"project"] copy];
    }
    return self;
}
- (void)dealloc {
    [self cancel];
    [noteID release]; [sources release]; [observed release];
    [super dealloc];
}
- (BOOL)matches:(NSDictionary *)note {
    return [noteID isEqual:[note objectForKey:@"id"]] && [sources isEqual:[note objectForKey:@"project"]];
}
- (void)cancel {
    [pending cancel]; [pending release]; pending=nil; owner=nil;
}
- (void)checked:(LMDiskAsk *)ask {
    if ([ask isCancelled]) return;
    [pending release]; pending=nil;
    [observed release]; observed=[[ask answer] copy];
    id target=owner; owner=nil;
    [target projectChecked:self];
}
- (void)check:(id)target {
    [self cancel];
    owner=target;
    if (![sources count]) return;
    LMDiskAsk *ask=[[LMDisk shared] carryOut:checkSources path:[[sources firstObject] objectForKey:@"path"]
        context:sources target:self then:@selector(checked:)];
    if (owner) pending=[ask retain];
}
- (BOOL)checking { return pending!=nil; }
- (NSArray *)sources { return sources; }
- (NSString *)state:(NSUInteger)index {
    if (index>=[observed count]) return @"Checking";
    id version=[observed objectAtIndex:index];
    if ([version isKindOfClass:[NSString class]]) return version;
    NSDictionary *base=[[sources objectAtIndex:index] objectForKey:@"baseline"];
    if ([base isEqual:version]) return @"Unchanged";
    return [[base objectForKey:@"identity"] isEqual:[version objectForKey:@"identity"]] ? @"Changed" : @"Replaced";
}
- (NSString *)status {
    if (![sources count]) return nil;
    if (![observed count]) return @"Project sources";
    NSString *result=@"Sources unchanged";
    for (NSUInteger i=0; i<[sources count]; i++) {
        NSString *state=[self state:i];
        if ([state isEqual:@"Missing"]) return @"Source missing";
        if ([state isEqual:@"Unavailable"]) result=@"Source unavailable";
        else if (![state isEqual:@"Unchanged"] && [result isEqual:@"Sources unchanged"]) result=@"Sources changed";
    }
    return result;
}
// Advance only versions the author actually saw. Never swallow a newer
// observation, a missing file or an unavailable drive.
- (NSArray *)reviewed {
    NSMutableArray *next=nil;
    for (NSUInteger i=0; i<[observed count]; i++) {
        id version=[observed objectAtIndex:i];
        if (![version isKindOfClass:[NSDictionary class]] || [[self state:i] isEqual:@"Unchanged"]) continue;
        if (!next) next=[[sources mutableCopy] autorelease];
        NSMutableDictionary *source=[[[sources objectAtIndex:i] mutableCopy] autorelease];
        [source setObject:version forKey:@"baseline"];
        [next replaceObjectAtIndex:i withObject:source];
    }
    return next;
}
- (NSArray *)affectedIDs:(NSDictionary *)note {
    NSMutableSet *affected=[NSMutableSet set];
    for (NSUInteger i=0; i<[observed count]; i++)
        if (![[self state:i] isEqual:@"Unchanged"]) [affected addObjectsFromArray:[[sources objectAtIndex:i] objectForKey:@"ids"]];
    NSMutableArray *result=[NSMutableArray array];
    for (NSDictionary *o in LNVisibleArtwork(note))
        if ([affected containsObject:[o objectForKey:@"id"]]) [result addObject:[o objectForKey:@"id"]];
    return result;
}

static NSString *label(NSString *text) {
    NSString *line=[[LMNameWithoutMarks(text) componentsSeparatedByCharactersInSet:
        [NSCharacterSet controlCharacterSet]] componentsJoinedByString:@" "];
    if (![line length]) return @"Untitled";
    if ([line length]<=128) return line;
    return [[line substringToIndex:[line rangeOfComposedCharacterSequenceAtIndex:128].location]
        stringByAppendingString:@"…"];
}

NSString *LNProjectScope(NSDictionary *link, NSArray *visible) {
    NSArray *ids=[link objectForKey:@"ids"];
    if (![ids count]) return @"Entire note";
    NSSet *selected=[NSSet setWithArray:ids];
    NSMutableArray *names=[NSMutableArray array];
    NSUInteger found=0;
    for (NSDictionary *item in visible) {
        if (![selected containsObject:LNKey(item)]) continue;
        found++;
        if ([names count]<3) [names addObject:label([item objectForKey:@"text"] ?: LNKind(item))];
    }
    NSString *scope=[names componentsJoinedByString:@" · "];
    if (found>[names count]) scope=[scope stringByAppendingString:@" …"];
    if (found<[ids count]) scope=[scope stringByAppendingFormat:@" (%@ hidden or removed)",LMFormatInteger([ids count]-found)];
    return scope;
}

- (NSString *)report:(NSArray *)library {
    NSDictionary *note=LNFind(library,noteID);
    if (!note) return @"This note is unavailable.";
    NSMutableArray *lines=[NSMutableArray array];
    NSArray *objects=LNVisibleArtwork(note);
    for (NSUInteger i=0; i<[sources count]; i++) {
        NSDictionary *link=[sources objectAtIndex:i];
        NSString *scope=LNProjectScope(link,objects);
        [lines addObject:[NSString stringWithFormat:@"%@ · %@\n%@\n%@",[self state:i],
            [[[link objectForKey:@"baseline"] objectForKey:@"folder"] boolValue] ? @"Folder" : @"File",
            [link objectForKey:@"path"],scope]];
    }

    NSArray *tasks=LNProjectDecisions(note);
    NSMutableString *decisions=[NSMutableString stringWithFormat:@"Open decisions and tasks · %@",LMFormatInteger([tasks count])];
    for (NSDictionary *task in tasks) {
        if ([decisions length]>4096) { [decisions appendString:@"\n…"]; break; }
        [decisions appendFormat:@"\n• %@",label([task objectForKey:@"text"])];
    }
    [lines addObject:decisions];
    // Ask Connections about visible cards and wiki labels only. Leave the
    // real binding index alone, including labels on hidden layers.
    NSMutableDictionary *visible=[[note mutableCopy] autorelease];
    [visible setObject:objects forKey:@"objects"];
    NSMutableArray *pages=[[library mutableCopy] autorelease];
    [pages replaceObjectAtIndex:[pages indexOfObjectIdenticalTo:note] withObject:visible];
    NSDictionary *connections=LNConnections(pages,noteID);
    NSMutableString *links=[NSMutableString string];
    for (NSDictionary *row in [connections objectForKey:@"outgoing"]) {
        if ([links length]>4096) { [links appendString:@"\n…"]; break; }
        [links appendFormat:@"\n%@ · %@",[row objectForKey:@"reason"],label([row objectForKey:@"title"])];
    }
    for (NSString *name in [connections objectForKey:@"unresolved"]) {
        if ([links length]>4096) break;
        [links appendFormat:@"\nUnresolved · %@",label(name)];
    }
    if ([links length]) [lines addObject:[@"Linked notes" stringByAppendingString:links]];
    return [lines componentsJoinedByString:@"\n\n"];
}
@end
