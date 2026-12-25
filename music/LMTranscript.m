// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMTranscript.h"
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>

static BOOL regularFile(NSString *path) {
    struct stat info;
    return [path isAbsolutePath] && !lstat([path fileSystemRepresentation],&info) && S_ISREG(info.st_mode);
}
static double number(NSDictionary *row, NSString *key) {
    id value=[row objectForKey:key];
    return [value isKindOfClass:[NSNumber class]] && isfinite([value doubleValue])?[value doubleValue]:0;
}
static NSDictionary *partAt(LMTrack *book, double seconds) {
    NSArray *parts=[[book source] objectForKey:@"parts"];
    for (NSDictionary *part in parts)
        if (seconds<number(part,@"start")+number(part,@"duration")) return part;
    return [parts lastObject];
}

NSString *LMLocalAudioPath(LMTrack *track, double seconds) {
    NSString *file=nil;
    if (!track || [[track source] objectForKey:@"server"]) return nil;
    if (![track source]) file=[track path];
    else if ([track isEpisode]) file=[track downloadPath];
    else if ([track isBook]) file=[partAt(track,seconds) objectForKey:@"file"];
    return [file isKindOfClass:[NSString class]] && regularFile(file)?file:nil;
}
double LMStartOfFileInTrack(NSString *file, LMTrack *track) {
    if (![file length] || !track || [[track source] objectForKey:@"server"]) return -1;
    NSString *wanted=[file stringByResolvingSymlinksInPath];
    if ([track isBook]) {
        for (NSDictionary *part in [[track source] objectForKey:@"parts"])
            if ([[[part objectForKey:@"file"] stringByResolvingSymlinksInPath] isEqual:wanted]) return number(part,@"start");
        return -1;
    }
    NSString *own=LMLocalAudioPath(track,0);
    return [[own stringByResolvingSymlinksInPath] isEqual:wanted]?0:-1;
}

NSString *LMTranscriptClock(double seconds) {
    long whole=seconds>0?(long)seconds:0;
    if (whole>=3600) return [NSString stringWithFormat:@"%ld:%02ld:%02ld",whole/3600,whole/60%60,whole%60];
    return [NSString stringWithFormat:@"%02ld:%02ld",whole/60,whole%60];
}
NSUInteger LMPhraseAt(NSArray *phrases, double seconds) {
    // Phrases are in order. Find the last one that has started. Moving to a phrase
    // rounds to a sample and may land just before it.
    seconds+=.01;
    NSUInteger low=0, high=[phrases count];
    while (low<high) {
        NSUInteger middle=(low+high)/2;
        if (number([phrases objectAtIndex:middle],@"start")<=seconds) low=middle+1; else high=middle;
    }
    if (!low || seconds>=number([phrases objectAtIndex:low-1],@"end")) return NSNotFound;
    return low-1;
}
// GNUstep's rangeOfString: heeds case again once it is asked to ignore accents.
static NSString *searchable(NSString *text) {
    return [[[[text lowercaseString] decomposedStringWithCanonicalMapping]
        componentsSeparatedByCharactersInSet:[NSCharacterSet nonBaseCharacterSet]] componentsJoinedByString:@""];
}
NSIndexSet *LMPhrasesMatching(NSArray *phrases, NSString *query) {
    query=[query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![query length]) return [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0,[phrases count])];
    query=searchable(query);
    NSMutableIndexSet *found=[NSMutableIndexSet indexSet];
    NSUInteger i=0;
    for (NSDictionary *phrase in phrases) {
        if ([searchable([phrase objectForKey:@"text"]) rangeOfString:query].length) [found addIndex:i];
        i++;
    }
    return found;
}
NSString *LMShareableText(NSString *text) {
    static NSRegularExpression *address, *secret;
    if (!address) {
        address=[[NSRegularExpression alloc] initWithPattern:@"\\b[a-z][a-z0-9+.-]*://\\S+"
            options:NSRegularExpressionCaseInsensitive error:NULL];
        secret=[[NSRegularExpression alloc] initWithPattern:
            @"\\b(token|api_?key|password|passwd|auth|salt)=[^\\s&\"']+"
            options:NSRegularExpressionCaseInsensitive error:NULL];
    }
    if (![text length]) return @"";
    text=[address stringByReplacingMatchesInString:text options:0 range:NSMakeRange(0,[text length])
        withTemplate:@"[address hidden]"];
    return [secret stringByReplacingMatchesInString:text options:0 range:NSMakeRange(0,[text length])
        withTemplate:@"$1=[hidden]"];
}

@implementation LMTranscriptScope
+ (LMTranscriptScope *)scopeForTrack:(LMTrack *)track at:(double)seconds {
    NSString *file=LMLocalAudioPath(track,seconds);
    if (!file) return nil;
    LMTranscriptScope *scope=[[[LMTranscriptScope alloc] init] autorelease];
    scope->track=[track retain]; scope->file=[file copy];
    if (![track isBook]) return scope;
    NSDictionary *part=partAt(track,seconds), *chapter=[track chapterAt:seconds];
    scope->partStart=number(part,@"start");
    double end=scope->partStart+number(part,@"duration");
    // A chapter that runs on into another file stops at the end of this one.
    double from=MAX(scope->partStart,number(chapter,@"start")), to=MIN(end,number(chapter,@"end"));
    if (to>from) {
        scope->start=from-scope->partStart; scope->length=to-from;
        scope->chapter=[[chapter objectForKey:@"title"] copy];
    }
    return scope;
}
- (void)dealloc { [track release]; [file release]; [chapter release]; [super dealloc]; }
- (BOOL)covers:(LMTranscriptScope *)other {
    return other && [file isEqual:other->file] && [[track path] isEqual:[other->track path]] &&
        fabs(start-other->start)<.001 && fabs(length-other->length)<.001;
}
- (NSString *)title {
    return [chapter length]?[NSString stringWithFormat:@"%@ · %@",[track title],chapter]:[track title];
}
- (NSString *)byline {
    if ([track isBook] || [track isEpisode]) return [track byline];
    BOOL album=[[track album] length] && ![[track album] isEqual:@"Single / Unknown Album"];
    BOOL artist=[[track artist] length] && ![[track artist] isEqual:@"Unknown Artist"];
    if (album && artist) return [NSString stringWithFormat:@"%@ · %@",[track artist],[track album]];
    return artist?[track artist]:album?[track album]:@"";
}
- (NSString *)kind { return [track isBook]?@"Chapter":[track isEpisode]?@"Episode":@"Track"; }
- (NSArray *)helperArguments {
    NSMutableArray *arguments=[NSMutableArray arrayWithObject:file];
    if (start>0) [arguments addObjectsFromArray:
        [NSArray arrayWithObjects:@"--start-seconds",[NSString stringWithFormat:@"%.3f",start],nil]];
    if (length>0) [arguments addObjectsFromArray:
        [NSArray arrayWithObjects:@"--duration-seconds",[NSString stringWithFormat:@"%.3f",length],nil]];
    return arguments;
}
- (NSArray *)phrasesFromReport:(NSDictionary *)report {
    NSArray *segments=[report objectForKey:@"segments"];
    if (![[report objectForKey:@"ok"] isKindOfClass:[NSNumber class]] || ![[report objectForKey:@"ok"] boolValue] ||
        ![segments isKindOfClass:[NSArray class]]) return nil;
    NSMutableArray *phrases=[NSMutableArray array];
    double last=0;
    for (NSDictionary *segment in segments) {
        if (![segment isKindOfClass:[NSDictionary class]]) continue;
        NSString *text=[segment objectForKey:@"text"];
        double from=partStart+number(segment,@"start_ms")/1000, to=partStart+number(segment,@"end_ms")/1000;
        if (![text isKindOfClass:[NSString class]] || ![text length] || from<last || to<=from) continue;
        last=from;
        [phrases addObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithDouble:from],@"start",
            [NSNumber numberWithDouble:to],@"end",text,@"text",nil]];
    }
    return phrases;
}
- (NSData *)helperInputForPhrases:(NSArray *)phrases {
    NSMutableArray *segments=[NSMutableArray array];
    for (NSDictionary *phrase in phrases)
        [segments addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithLongLong:llround(number(phrase,@"start")*1000)],@"start_ms",
            [NSNumber numberWithLongLong:llround(number(phrase,@"end")*1000)],@"end_ms",
            [phrase objectForKey:@"text"],@"text",nil]];
    return [NSJSONSerialization dataWithJSONObject:[NSDictionary dictionaryWithObject:segments forKey:@"segments"]
        options:0 error:NULL];
}
@end

static NSString *oneLine(NSString *text) {
    NSMutableArray *words=[NSMutableArray array];
    for (NSString *word in [text componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]])
        if ([word length]) [words addObject:word];
    return [words componentsJoinedByString:@" "];
}
NSString *LMQuoteMarkdown(LMTranscriptScope *scope, NSArray *phrases) {
    NSMutableString *text=[NSMutableString stringWithFormat:@"# %@\n",oneLine(LMShareableText([scope title]))];
    NSString *byline=oneLine(LMShareableText([scope byline]));
    if ([byline length]) [text appendFormat:@"\n%@\n",byline];
    NSString *gap=@"\n";
    for (NSDictionary *phrase in phrases) {
        [text appendFormat:@"%@> [%@] %@\n",gap,LMTranscriptClock(number(phrase,@"start")),
            oneLine([phrase objectForKey:@"text"])];
        gap=@">\n";
    }
    return text;
}
static NSString *quoteFolder(void) {
    const char *personal=getenv("LUMEN_PERSONAL");
    if (personal && !strcmp(personal,"1")) {
        const char *state=getenv("XDG_STATE_HOME");
        NSString *root=state && state[0]=='/'?[NSString stringWithUTF8String:state]:
            [NSHomeDirectory() stringByAppendingPathComponent:@".local/state"];
        return [root stringByAppendingPathComponent:@"lumenstep/listen-quotes"];
    }
    const char *runtime=getenv("LUMEN_RUN")?:getenv("XDG_RUNTIME_DIR");
    NSString *root=runtime && runtime[0]=='/'?[NSString stringWithUTF8String:runtime]:
        [NSString stringWithFormat:@"/tmp/lumen-runtime-%u",getuid()];
    return [root stringByAppendingPathComponent:@"lumen-listen-quotes"];
}
// A name that sorts by title and position and is valid on any drive.
static NSString *quoteName(LMTranscriptScope *scope, NSArray *phrases) {
    NSMutableCharacterSet *kept=[NSMutableCharacterSet alphanumericCharacterSet];
    [kept addCharactersInString:@" -_'"];
    NSArray *pieces=[LMShareableText([scope title]) componentsSeparatedByCharactersInSet:[kept invertedSet]];
    NSString *title=oneLine([pieces componentsJoinedByString:@" "]);
    if ([title length]>60) {
        NSUInteger end=[title rangeOfComposedCharacterSequenceAtIndex:60].location;
        title=oneLine([title substringToIndex:end]);
    }
    NSString *clock=LMTranscriptClock(number([phrases objectAtIndex:0],@"start"));
    return [NSString stringWithFormat:@"%@ %@",[title length]?title:@"Quote",
        [clock stringByReplacingOccurrencesOfString:@":" withString:@"."]];
}
NSString *LMSaveQuote(LMTranscriptScope *scope, NSArray *phrases) {
    if (!scope || ![phrases count]) return nil;
    NSString *folder=quoteFolder();
    [[NSFileManager defaultManager] createDirectoryAtPath:folder withIntermediateDirectories:YES
        attributes:[NSDictionary dictionaryWithObject:[NSNumber numberWithInt:0700] forKey:NSFilePosixPermissions] error:NULL];
    int directory=open([folder fileSystemRepresentation],O_DIRECTORY|O_RDONLY|O_NOFOLLOW|O_CLOEXEC);
    if (directory<0) return nil;
    fchmod(directory,0700);
    NSString *base=quoteName(scope,phrases), *file=nil;
    int fd=-1;
    for (int copy=1;copy<1000;copy++) {
        file=copy>1?[NSString stringWithFormat:@"%@ %d.md",base,copy]:[base stringByAppendingString:@".md"];
        fd=openat(directory,[file fileSystemRepresentation],O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);
        if (fd>=0 || errno!=EEXIST) break;
    }
    if (fd<0) { close(directory); return nil; }
    NSData *body=[LMQuoteMarkdown(scope,phrases) dataUsingEncoding:NSUTF8StringEncoding];
    const char *bytes=[body bytes];
    size_t left=[body length];
    while (left) {
        ssize_t wrote=write(fd,bytes,left);
        if (wrote<0 && errno==EINTR) continue;
        if (wrote<=0) break;
        bytes+=wrote; left-=wrote;
    }
    BOOL saved=!left && !fsync(fd);
    if (close(fd)) saved=NO;
    if (!saved) unlinkat(directory,[file fileSystemRepresentation],0);
    close(directory);
    return saved?[folder stringByAppendingPathComponent:file]:nil;
}
