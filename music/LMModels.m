// SPDX-License-Identifier: GPL-2.0-or-later
// Lumen Music models, TagLib/libsndfile metadata reader/writer, and
// M3U/PLS playlist archiver.
//
// Portions adapted from GNUstep Cynthiune (GPL-2.0-or-later):
//   - M3UArchiver.m / PLSArchiver.m, Copyright (C) 2005 Wolfgang Sourdeau
//   - Bundles/Taglib/Taglib.m, Copyright (C) 2005 Wolfgang Sourdeau

#import "LMModels.h"
#import "../kit/LumenDisk.h"
#import "../kit/LumenFormats.h"
#include <sndfile.h>
#define BOOL BOOL
#include <taglib/tag_c.h>
#include <string.h>
#include <sys/stat.h>
#include <pthread.h>

NSString *LMFormatDuration(double seconds) {
    if (seconds < 0 || seconds != seconds) seconds = 0;
    NSInteger total = (NSInteger)(seconds + 0.5);
    NSInteger hours = total / 3600;
    NSInteger mins = (total % 3600) / 60;
    NSInteger secs = total % 60;
    if (hours > 0) {
        return [NSString stringWithFormat:@"%ld:%02ld:%02ld",
            (long)hours, (long)mins, (long)secs];
    }
    return [NSString stringWithFormat:@"%ld:%02ld", (long)mins, (long)secs];
}

static NSString *trimStr(const char *raw) {
    if (!raw || !raw[0]) return @"";
    NSString *s = [NSString stringWithUTF8String:raw];
    if (!s) return @"";
    // A tag can hold megabytes, which would stall every redraw, or line breaks,
    // which would add entries to a saved playlist.
    if ([s length] > 1024) s = [s substringToIndex:[s rangeOfComposedCharacterSequenceAtIndex:1024].location];
    if ([s rangeOfCharacterFromSet:[NSCharacterSet newlineCharacterSet]].length)
        s = [[s componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]] componentsJoinedByString:@" "];
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSString *formatNameForPathAndSF(NSString *path, int sfFormat) {
    NSString *ext = [[path pathExtension] lowercaseString];
    if ([ext isEqualToString:@"flac"]) return @"FLAC";
    if ([ext isEqualToString:@"ogg"] || [ext isEqualToString:@"oga"]) return @"OGG";
    if ([ext isEqualToString:@"opus"]) return @"OPUS";
    if ([ext isEqualToString:@"mp3"]) return @"MP3";
    if ([ext isEqualToString:@"wav"]) return @"WAV";
    if ([ext isEqualToString:@"aif"] || [ext isEqualToString:@"aiff"]) return @"AIFF";
    int major = sfFormat & SF_FORMAT_TYPEMASK;
    if (major == SF_FORMAT_FLAC) return @"FLAC";
    if (major == SF_FORMAT_OGG) return @"OGG";
    if (major == SF_FORMAT_WAV) return @"WAV";
    if (major == SF_FORMAT_MPEG) return @"MP3";
    return [[ext uppercaseString] length] ? [ext uppercaseString] : @"AUDIO";
}

// ============================================================================
// LMTrack
// ============================================================================

@implementation LMTrack

+ (LMTrack *)source:(NSDictionary *)item directory:(NSString *)directory {
    if (![item isKindOfClass:[NSDictionary class]]) return nil;
    for (NSString *key in [NSArray arrayWithObjects:@"id",@"title",@"artist",@"url",@"kind",nil])
        if (![[item objectForKey:key] isKindOfClass:[NSString class]]) return nil;
    NSString *key=[item objectForKey:@"id"];
    if ([key length]!=64 || [key rangeOfCharacterFromSet:[[NSCharacterSet
        characterSetWithCharactersInString:@"0123456789abcdef"] invertedSet]].location!=NSNotFound) return nil;
    LMTrack *t=[[[LMTrack alloc] init] autorelease];
    t->source=[item copy]; t->cacheDirectory=[directory copy];
    t->path=[key copy]; t->title=[[item objectForKey:@"title"] copy];
    t->artist=[[item objectForKey:@"artist"] copy];
    t->album=[([[item objectForKey:@"album"] length]?[item objectForKey:@"album"]:[t isEpisode]?t->artist:t->title) copy];
    t->format=[([t isBook]?@"Audiobook":[t isEpisode]?@"Podcast":[t isStation]?@"Radio":[item objectForKey:@"service"]?:@"Show") copy];
    if ([item objectForKey:@"duration"]) t->duration=[[item objectForKey:@"duration"] doubleValue];
    return t;
}
- (NSDictionary *)source { return source; }
- (NSDictionary *)account { return account; }
- (void)setAccount:(NSDictionary *)value { [value retain]; [account release]; account=value; }
- (BOOL)isProgram { return [[source objectForKey:@"kind"] isEqual:@"program"]; }
- (BOOL)isLiveProgram {
    double now=[[NSDate date] timeIntervalSince1970];
    return [self isProgram] && [[source objectForKey:@"start"] doubleValue]<=now &&
        now<[[source objectForKey:@"end"] doubleValue];
}
- (BOOL)isNavigation {
    NSString *kind=[source objectForKey:@"kind"];
    return [self isProgram] || [kind isEqual:@"portal"] || [kind isEqual:@"shelf"] || [kind isEqual:@"volume"];
}
- (NSString *)cacheDirectory { return cacheDirectory; }
- (BOOL)isStation { return [[source objectForKey:@"kind"] isEqual:@"station"]; }
- (BOOL)isShow { return [[source objectForKey:@"kind"] isEqual:@"show"]; }
- (BOOL)isEpisode { return [[source objectForKey:@"kind"] isEqual:@"episode"]; }
- (BOOL)isBook { return [[source objectForKey:@"kind"] isEqual:@"book"]; }
- (BOOL)isSong { return !source || [[source objectForKey:@"kind"] isEqual:@"song"]; }
- (BOOL)isSpoken { return [self isBook] || [self isEpisode]; }
- (NSString *)byline {
    NSString *narrator=[source objectForKey:@"narrator"];
    return [narrator length]?[NSString stringWithFormat:@"%@ · Read by %@",artist,narrator]:artist;
}
- (NSDictionary *)chapterAt:(double)seconds {
    if (![self isBook]) return nil;
    NSArray *chapters=[source objectForKey:@"chapters"];
    for (NSDictionary *chapter in chapters)
        if (llround(seconds*48000)<llround([[chapter objectForKey:@"end"] doubleValue]*48000)) return chapter;
    return [chapters lastObject];
}
- (NSString *)downloadPath {
    return [[cacheDirectory stringByAppendingPathComponent:@"Downloads"] stringByAppendingPathComponent:path];
}
- (BOOL)downloaded { return [self isEpisode] && [[NSFileManager defaultManager] fileExistsAtPath:[self downloadPath]]; }


+ (BOOL)isSupportedAudioPath:(NSString *)filePath {
    NSString *ext = [[filePath pathExtension] lowercaseString];
    static NSSet *exts = nil;
    if (!exts) {
        exts = [[NSSet alloc] initWithObjects:
            @"flac", @"ogg", @"oga", @"opus", @"mp3", @"wav", @"aif", @"aiff", @"au", nil];
    }
    return [exts containsObject:ext];
}

+ (LMTrack *)trackFromFile:(NSString *)filePath {
    if (![filePath length]) return nil;
    LMTrack *t = [[[LMTrack alloc] init] autorelease];
    t->path = [[filePath stringByStandardizingPath] copy];
    if (![t reloadMetadata]) return nil;
    return t;
}

+ (LMTrack *)unavailableTrack:(NSString *)filePath {
    LMTrack *t = [[[LMTrack alloc] init] autorelease];
    t->path = [filePath copy];
    t->title = [[filePath lastPathComponent] copy];
    t->artist = [@"File unavailable" copy];
    t->album = [@"" copy];
    t->genre = [@"" copy];
    t->format = [@"" copy];
    return t;
}

- (NSString *)fileRevision { return fileRevision; }

- (void)dealloc {
    [account release]; [source release]; [cacheDirectory release];
    [fileRevision release];
    [path release];
    [title release];
    [artist release];
    [album release];
    [genre release];
    [format release];
    [super dealloc];
}

static NSString *revisionOf(const struct stat *st) {
    return [NSString stringWithFormat:@"%llu-%llu-%lld-%ld-%llu",
        (unsigned long long)st->st_dev, (unsigned long long)st->st_ino,
        (long long)st->st_mtim.tv_sec, st->st_mtim.tv_nsec, (unsigned long long)st->st_size];
}

// What -reloadMetadata found, to be had again without opening the file.
- (NSArray *)record {
    if (!fileRevision || source) return nil;
    return [NSArray arrayWithObjects:fileRevision, title, artist, album, genre, format,
        [NSNumber numberWithInteger:year], [NSNumber numberWithInteger:trackNumber],
        [NSNumber numberWithDouble:duration], [NSNumber numberWithInteger:sampleRate],
        [NSNumber numberWithInteger:channels], [NSNumber numberWithInteger:bitrate], nil];
}

+ (LMTrack *)trackFromFile:(NSString *)filePath record:(NSArray *)record {
    struct stat st;
    if (![record isKindOfClass:[NSArray class]] || [record count] != 12 ||
        stat([filePath fileSystemRepresentation], &st) != 0 || !S_ISREG(st.st_mode)) return nil;
    for (NSUInteger i = 0; i < 12; i++)
        if (![[record objectAtIndex:i] isKindOfClass:i < 6 ? [NSString class] : [NSNumber class]]) return nil;
    if (![[record objectAtIndex:0] isEqual:revisionOf(&st)]) return nil;
    LMTrack *t = [[[LMTrack alloc] init] autorelease];
    t->path = [filePath copy];
    t->fileSize = (unsigned long long)st.st_size;
    t->fileRevision = [[record objectAtIndex:0] copy];
    t->title = [[record objectAtIndex:1] copy]; t->artist = [[record objectAtIndex:2] copy];
    t->album = [[record objectAtIndex:3] copy]; t->genre = [[record objectAtIndex:4] copy];
    t->format = [[record objectAtIndex:5] copy];
    t->year = [[record objectAtIndex:6] integerValue]; t->trackNumber = [[record objectAtIndex:7] integerValue];
    t->duration = [[record objectAtIndex:8] doubleValue]; t->sampleRate = [[record objectAtIndex:9] integerValue];
    t->channels = [[record objectAtIndex:10] integerValue]; t->bitrate = [[record objectAtIndex:11] integerValue];
    return t;
}

- (BOOL)reloadMetadata {
    const char *cpath = [path fileSystemRepresentation];
    if (!cpath || !cpath[0]) return NO;

    struct stat st;
    if (stat(cpath, &st) != 0 || !S_ISREG(st.st_mode)) return NO;
    fileSize = (unsigned long long)st.st_size;

    NSString *newTitle = @"";
    NSString *newArtist = @"";
    NSString *newAlbum = @"";
    NSString *newGenre = @"";
    NSInteger newYear = 0;
    NSInteger newTrack = 0;
    double newDuration = 0.0;
    NSInteger newSampleRate = 0;
    NSInteger newChannels = 0;
    NSInteger newBitrate = 0;
    int sfFormat = 0;

    // 1. Read audio properties & fallback strings via libsndfile
    SF_INFO sfinfo;
    memset(&sfinfo, 0, sizeof(sfinfo));
    SNDFILE *sf = sf_open(cpath, SFM_READ, &sfinfo);
    if (sf) {
        sfFormat = sfinfo.format;
        if (sfinfo.samplerate > 0) {
            newSampleRate = sfinfo.samplerate;
            newChannels = sfinfo.channels;
            if (sfinfo.frames > 0) {
                newDuration = (double)sfinfo.frames / (double)sfinfo.samplerate;
            }
        }
        newTitle = trimStr(sf_get_string(sf, SF_STR_TITLE));
        newArtist = trimStr(sf_get_string(sf, SF_STR_ARTIST));
        newAlbum = trimStr(sf_get_string(sf, SF_STR_ALBUM));
        newGenre = trimStr(sf_get_string(sf, SF_STR_GENRE));
        NSString *dateStr = trimStr(sf_get_string(sf, SF_STR_DATE));
        if ([dateStr length] >= 4) newYear = [[dateStr substringToIndex:4] integerValue];
        NSString *trStr = trimStr(sf_get_string(sf, SF_STR_TRACKNUMBER));
        if ([trStr length]) newTrack = [trStr integerValue];
        sf_close(sf);
    }

    // 2. Read rich tags via TagLib C API (Cynthiune Bundles/Taglib pattern)
    TagLib_File *tfile = taglib_file_new(cpath);
    if (tfile) {
        if (taglib_file_is_valid(tfile)) {
            TagLib_Tag *tag = taglib_file_tag(tfile);
            if (tag) {
                // TagLib keeps the strings it hands out in one list for the whole
                // process, and a file a person opens is read off the main thread.
                static pthread_mutex_t strings = PTHREAD_MUTEX_INITIALIZER;
                pthread_mutex_lock(&strings);
                NSString *t = trimStr(taglib_tag_title(tag));
                NSString *a = trimStr(taglib_tag_artist(tag));
                NSString *al = trimStr(taglib_tag_album(tag));
                NSString *g = trimStr(taglib_tag_genre(tag));
                unsigned int y = taglib_tag_year(tag);
                unsigned int tr = taglib_tag_track(tag);
                if ([t length]) newTitle = t;
                if ([a length]) newArtist = a;
                if ([al length]) newAlbum = al;
                if ([g length]) newGenre = g;
                if (y > 0) newYear = (NSInteger)y;
                if (tr > 0) newTrack = (NSInteger)tr;
                taglib_tag_free_strings();
                pthread_mutex_unlock(&strings);
            }
            const TagLib_AudioProperties *props = taglib_file_audioproperties(tfile);
            if (props) {
                int len = taglib_audioproperties_length(props);
                int sr = taglib_audioproperties_samplerate(props);
                int ch = taglib_audioproperties_channels(props);
                int br = taglib_audioproperties_bitrate(props);
                if (newDuration <= 0.0 && len > 0) newDuration = (double)len;
                if (newSampleRate <= 0 && sr > 0) newSampleRate = sr;
                if (newChannels <= 0 && ch > 0) newChannels = ch;
                if (br > 0) newBitrate = br;
            }
        }
        taglib_file_free(tfile);
    }

    if (newSampleRate <= 0 && newDuration <= 0.0) {
        // Neither libsndfile nor TagLib recognized this as valid audio
        return NO;
    }

    if (newBitrate <= 0 && newDuration > 0.1) {
        newBitrate = (NSInteger)(((double)fileSize * 8.0) / (newDuration * 1000.0));
    }

    if (![newTitle length]) {
        newTitle = [[path lastPathComponent] stringByDeletingPathExtension];
    }
    if (![newArtist length]) newArtist = @"Unknown Artist";
    if (![newAlbum length]) newAlbum = @"Single / Unknown Album";
    if (![newGenre length]) newGenre = @"Music";

    [title release]; title = [newTitle copy];
    [artist release]; artist = [newArtist copy];
    [album release]; album = [newAlbum copy];
    [genre release]; genre = [newGenre copy];
    [format release]; format = [formatNameForPathAndSF(path, sfFormat) copy];
    year = newYear;
    trackNumber = newTrack;
    [fileRevision release];
    fileRevision = [revisionOf(&st) copy];
    duration = newDuration;
    sampleRate = newSampleRate;
    channels = newChannels;
    bitrate = newBitrate;
    return YES;
}

- (BOOL)saveMetadataError:(NSString **)errorOut {
    const char *cpath = [path fileSystemRepresentation];
    if (!cpath || !cpath[0]) {
        if (errorOut) *errorOut = @"Invalid file path";
        return NO;
    }
    TagLib_File *tfile = taglib_file_new(cpath);
    if (!tfile || !taglib_file_is_valid(tfile)) {
        if (tfile) taglib_file_free(tfile);
        if (errorOut) *errorOut = @"TagLib cannot write metadata to this file format";
        return NO;
    }
    TagLib_Tag *tag = taglib_file_tag(tfile);
    if (!tag) {
        taglib_file_free(tfile);
        if (errorOut) *errorOut = @"No writable tag container available";
        return NO;
    }
    taglib_tag_set_title(tag, [title ?: @"" UTF8String]);
    taglib_tag_set_artist(tag, [artist ?: @"" UTF8String]);
    taglib_tag_set_album(tag, [album ?: @"" UTF8String]);
    taglib_tag_set_genre(tag, [genre ?: @"" UTF8String]);
    taglib_tag_set_year(tag, year > 0 ? (unsigned int)year : 0);
    taglib_tag_set_track(tag, trackNumber > 0 ? (unsigned int)trackNumber : 0);
    BOOL ok = taglib_file_save(tfile) != 0;
    taglib_file_free(tfile);
    if (!ok && errorOut) {
        *errorOut = @"Could not save tags (check file permissions)";
    }
    return ok;
}

- (NSString *)formattedDuration { return LMFormatDuration(duration); }

- (NSString *)formattedFileSize {
    if (fileSize >= 1024ULL * 1024ULL)
        return [NSString stringWithFormat:@"%@ MB", LMFormatNumber((double)fileSize / (1024.0 * 1024.0), 1)];
    if (fileSize >= 1024ULL) return [NSString stringWithFormat:@"%@ KB", LMFormatNumber((double)fileSize / 1024.0, 0)];
    return [NSString stringWithFormat:@"%@ B", LMFormatInteger((long long)fileSize)];
}

- (NSUInteger)artworkPaletteIndex {
    NSString *key = [album length] ? album : (title ?: @"");
    NSUInteger hash = 5381;
    for (NSUInteger i = 0; i < [key length]; i++) {
        hash = ((hash << 5) + hash) + [key characterAtIndex:i];
    }
    return hash % 6;
}

- (NSString *)path { return path; }
- (NSString *)title { return title; }
- (void)setTitle:(NSString *)value { [value retain]; [title release]; title = value; }
- (NSString *)artist { return artist; }
- (void)setArtist:(NSString *)value { [value retain]; [artist release]; artist = value; }
- (NSString *)album { return album; }
- (void)setAlbum:(NSString *)value { [value retain]; [album release]; album = value; }
- (NSString *)genre { return genre; }
- (void)setGenre:(NSString *)value { [value retain]; [genre release]; genre = value; }
- (NSInteger)year { return year; }
- (void)setYear:(NSInteger)value { year = value; }
- (NSInteger)trackNumber { return trackNumber; }
- (void)setTrackNumber:(NSInteger)value { trackNumber = value; }
- (NSString *)format { return format; }
- (double)duration { return duration; }
- (NSInteger)sampleRate { return sampleRate; }
- (NSInteger)channels { return channels; }
- (NSInteger)bitrate { return bitrate; }
- (unsigned long long)fileSize { return fileSize; }
- (BOOL)isFavorite { return favorite; }
- (void)setFavorite:(BOOL)value { favorite = value; }
@end

// ============================================================================
// LMPlaylist
// ============================================================================

@interface LMTrack (LMRemembered)
- (NSArray *)record;
+ (LMTrack *)trackFromFile:(NSString *)filePath record:(NSArray *)record;
@end

@interface LMLibraryStore (LMScan)
- (NSDictionary *)known;
- (void)finishScan:(NSArray *)lists;
- (NSUInteger)scan:(NSString *)directory wait:(BOOL)wait;
@end

@implementation LMPlaylist

- (id)initWithName:(NSString *)aName filePath:(NSString *)aPath {
    self = [super init];
    if (!self) return nil;
    static NSUInteger nextId = 1;
    playlistId = [[NSString stringWithFormat:@"pl-%lu", (unsigned long)(nextId++)] retain];
    name = [aName copy];
    filePath = [aPath copy];
    tracks = [[NSMutableArray alloc] init];
    return self;
}

- (void)dealloc {
    [playlistId release];
    [name release];
    [filePath release];
    [tracks release];
    [super dealloc];
}

- (NSString *)playlistId { return playlistId; }
- (NSString *)name { return name; }
- (void)setName:(NSString *)aName { [aName retain]; [name release]; name = [aName copy]; [aName release]; }
- (NSString *)filePath { return filePath; }
- (void)setFilePath:(NSString *)aPath { [aPath retain]; [filePath release]; filePath = [aPath copy]; [aPath release]; }
- (NSMutableArray *)tracks { return tracks; }

- (void)addTrack:(LMTrack *)track {
    if (!track) return;
    [tracks addObject:track];
}

- (void)removeTrackAtIndex:(NSUInteger)index {
    if (index < [tracks count]) {
        [tracks removeObjectAtIndex:index];
    }
}

- (double)totalDuration {
    double sum = 0.0;
    for (LMTrack *t in tracks) sum += [t duration];
    return sum;
}
@end

// ============================================================================
// LMPlaylistArchiver (Adapted from Cynthiune M3UArchiver.m & PLSArchiver.m)
// ============================================================================

@implementation LMPlaylistArchiver

+ (NSString *)resolvePath:(NSString *)entry relativeToDir:(NSString *)baseDir {
    NSString *trimmed = [entry stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    // No path is this long, and tidying a very long one takes minutes.
    if (![trimmed length] || [trimmed length] > 12288) return nil;
    if ([trimmed hasPrefix:@"file://"]) {
        trimmed = [[trimmed substringFromIndex:7]
            stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
    }
    if ([trimmed hasPrefix:@"/"]) {
        return [trimmed stringByStandardizingPath];
    }
    return [[baseDir stringByAppendingPathComponent:trimmed] stringByStandardizingPath];
}

+ (NSArray *)loadTrackPathsFromPlaylistFile:(NSString *)path {
    // Anything can be called .m3u. No playlist is this large, and a pipe never ends.
    struct stat st;
    if (stat([path fileSystemRepresentation], &st) || !S_ISREG(st.st_mode) || st.st_size > 8 << 20) return [NSArray array];
    NSData *data = [NSData dataWithContentsOfFile:path];
    NSString *content = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    if (!content) content = [[[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding] autorelease];
    if (!content) return [NSArray array];

    NSString *baseDir = [path stringByDeletingLastPathComponent];
    NSString *ext = [[path pathExtension] lowercaseString];
    NSMutableArray *result = [NSMutableArray array];
    NSArray *lines = [content componentsSeparatedByCharactersInSet:
        [NSCharacterSet newlineCharacterSet]];

    if ([ext isEqualToString:@"pls"]) {
        // Cynthiune PLSArchiver format: File1=..., File2=...
        NSMutableDictionary *indexed = [NSMutableDictionary dictionary];
        for (NSString *raw in lines) {
            NSString *line = [raw stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (![line length] || [line hasPrefix:@"["]) continue;
            NSRange eq = [line rangeOfString:@"="];
            if (eq.location == NSNotFound) continue;
            NSString *key = [[line substringToIndex:eq.location] lowercaseString];
            NSString *val = [line substringFromIndex:eq.location + 1];
            if ([key hasPrefix:@"file"] && [key length] > 4) {
                NSInteger idx = [[key substringFromIndex:4] integerValue];
                NSString *resolved = [self resolvePath:val relativeToDir:baseDir];
                if (idx > 0 && resolved && [indexed count] < 100000) {
                    [indexed setObject:resolved forKey:[NSNumber numberWithInteger:idx]];
                }
            }
        }
        NSArray *keys = [[indexed allKeys] sortedArrayUsingSelector:@selector(compare:)];
        for (NSNumber *k in keys) {
            [result addObject:[indexed objectForKey:k]];
        }
    } else {
        // Cynthiune M3UArchiver format: #EXTM3U, #EXTINF comments, paths
        for (NSString *raw in lines) {
            NSString *line = [raw stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (![line length] || [line hasPrefix:@"#"]) continue;
            NSString *resolved = [self resolvePath:line relativeToDir:baseDir];
            if (resolved) [result addObject:resolved];
            // Far more than anyone lists, and as many as open without a long wait.
            if ([result count] == 100000) break;
        }
    }
    return result;
}

+ (NSString *)entryPath:(NSString *)trackPath forPlaylistDir:(NSString *)baseDir relative:(BOOL)relative {
    if (!relative || ![baseDir length]) return trackPath;
    NSString *prefix = [baseDir hasSuffix:@"/"] ? baseDir : [baseDir stringByAppendingString:@"/"];
    if ([trackPath hasPrefix:prefix]) {
        return [trackPath substringFromIndex:[prefix length]];
    }
    return trackPath;
}

+ (BOOL)savePlaylist:(LMPlaylist *)playlist toM3UFile:(NSString *)path relativeToBase:(BOOL)relative {
    if (!playlist || ![path length]) return NO;
    NSString *baseDir = [path stringByDeletingLastPathComponent];
    NSMutableString *out = [NSMutableString stringWithString:@"#EXTM3U\n"];
    for (LMTrack *t in [playlist tracks]) {
        NSInteger dur = (NSInteger)([t duration] + 0.5);
        [out appendFormat:@"#EXTINF:%ld,%@ - %@\n",
            (long)dur, [t artist] ?: @"", [t title] ?: @""];
        [out appendFormat:@"%@\n", [self entryPath:[t path] forPlaylistDir:baseDir relative:relative]];
    }
    NSError *err = nil;
    return [out writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&err];
}

+ (BOOL)savePlaylist:(LMPlaylist *)playlist toPLSFile:(NSString *)path relativeToBase:(BOOL)relative {
    if (!playlist || ![path length]) return NO;
    NSString *baseDir = [path stringByDeletingLastPathComponent];
    NSMutableString *out = [NSMutableString stringWithString:@"[playlist]\n"];
    NSArray *list = [playlist tracks];
    for (NSUInteger i = 0; i < [list count]; i++) {
        LMTrack *t = [list objectAtIndex:i];
        unsigned long n = (unsigned long)(i + 1);
        [out appendFormat:@"File%lu=%@\n", n,
            [self entryPath:[t path] forPlaylistDir:baseDir relative:relative]];
        [out appendFormat:@"Title%lu=%@ - %@\n", n, [t artist] ?: @"", [t title] ?: @""];
        [out appendFormat:@"Length%lu=%ld\n", n, (long)([t duration] + 0.5)];
    }
    [out appendFormat:@"NumberOfEntries=%lu\nVersion=2\n", (unsigned long)[list count]];
    NSError *err = nil;
    return [out writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&err];
}

@end

// ============================================================================
// Album & Artist Groups
// ============================================================================

@implementation LMAlbumGroup
- (id)initWithAlbum:(NSString *)anAlbum artist:(NSString *)anArtist year:(NSInteger)aYear {
    self = [super init];
    if (!self) return nil;
    album = [anAlbum copy];
    artist = [anArtist copy];
    year = aYear;
    tracks = [[NSMutableArray alloc] init];
    return self;
}
- (void)dealloc {
    [album release];
    [artist release];
    [tracks release];
    [super dealloc];
}
- (NSString *)album { return album; }
- (NSString *)artist { return artist; }
- (NSInteger)year { return year; }
- (NSMutableArray *)tracks { return tracks; }
- (double)totalDuration {
    double s = 0;
    for (LMTrack *t in tracks) s += [t duration];
    return s;
}
@end

@implementation LMArtistGroup
- (id)initWithArtist:(NSString *)anArtist {
    self = [super init];
    if (!self) return nil;
    artist = [anArtist copy];
    tracks = [[NSMutableArray alloc] init];
    albumNames = [[NSMutableSet alloc] init];
    return self;
}
- (void)dealloc {
    [artist release];
    [tracks release];
    [albumNames release];
    [super dealloc];
}
- (NSString *)artist { return artist; }
- (NSMutableArray *)tracks { return tracks; }
- (NSUInteger)albumCount { return [albumNames count]; }
- (void)addTrack:(LMTrack *)track {
    if (!track) return;
    [tracks addObject:track];
    if ([[track album] length]) [albumNames addObject:[track album]];
}
@end

// ============================================================================
// LMLibraryStore
// ============================================================================

static NSComparisonResult compareTracksAlbum(id a, id b, void *ctx) {
    LMTrack *t1 = a, *t2 = b;
    NSComparisonResult r = [[t1 album] localizedCaseInsensitiveCompare:[t2 album]];
    if (r != NSOrderedSame) return r;
    if ([t1 trackNumber] != [t2 trackNumber]) {
        return [t1 trackNumber] < [t2 trackNumber] ? NSOrderedAscending : NSOrderedDescending;
    }
    return [[t1 title] localizedCaseInsensitiveCompare:[t2 title]];
}

static NSComparisonResult compareTracksTitle(id a, id b, void *ctx) {
    return [[(LMTrack *)a title] localizedCaseInsensitiveCompare:[(LMTrack *)b title]];
}

static NSComparisonResult compareTracksArtist(id a, id b, void *ctx) {
    LMTrack *t1 = a, *t2 = b;
    NSComparisonResult r = [[t1 artist] localizedCaseInsensitiveCompare:[t2 artist]];
    if (r != NSOrderedSame) return r;
    return compareTracksAlbum(a, b, ctx);
}

static NSComparisonResult compareTracksDuration(id a, id b, void *ctx) {
    double d1 = [(LMTrack *)a duration], d2 = [(LMTrack *)b duration];
    if (d1 == d2) return NSOrderedSame;
    return d1 < d2 ? NSOrderedAscending : NSOrderedDescending;
}

@implementation LMLibraryStore

- (id)initWithDataDirectory:(NSString *)dir {
    self = [super init];
    if (!self) return nil;
    tracks = [[NSMutableArray alloc] init];
    tracksByPath = [[NSMutableDictionary alloc] init];
    playlists = [[NSMutableArray alloc] init];
    libraryRoots = [[NSMutableArray alloc] init];
    unread = [NSMutableArray new]; unreadPlaylists = [NSMutableArray new];
    dataDir = [dir copy];
    if ([dataDir length]) {
        NSString *plDir = [dataDir stringByAppendingPathComponent:@"playlists"];
        [[NSFileManager defaultManager] createDirectoryAtPath:plDir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:NULL];
    }
    return self;
}

- (void)dealloc {
    [tracks release];
    [tracksByPath release];
    [playlists release];
    [libraryRoots release];
    [known release]; [unread release]; [unreadPlaylists release];
    [dataDir release];
    [super dealloc];
}

- (NSString *)dataDirectory { return dataDir; }
- (NSArray *)libraryRoots { return libraryRoots; }
- (NSArray *)allTracks { return tracks; }
- (NSArray *)playlists { return playlists; }
- (LMTrack *)trackForPath:(NSString *)path {
    return [tracksByPath objectForKey:[path stringByStandardizingPath]];
}

- (LMTrack *)importSingleFile:(NSString *)path {
    NSString *std = [path stringByStandardizingPath];
    LMTrack *existing = [tracksByPath objectForKey:std];
    if (existing) return existing;
    if (![LMTrack isSupportedAudioPath:std]) return nil;
    LMTrack *t = [LMTrack trackFromFile:std record:[[self known] objectForKey:std]];
    if (!t && (t = [LMTrack trackFromFile:std])) knownChanged = YES;
    if (t) [self includeTrack:t];
    return t;
}

- (void)includeTrack:(LMTrack *)track {
    NSString *path = [track path];
    if ([tracksByPath objectForKey:path]) return;
    [tracks addObject:track];
    [tracksByPath setObject:track forKey:path];
}

- (LMPlaylist *)importPlaylistFile:(NSString *)path {
    NSString *std = [path stringByStandardizingPath];
    for (LMPlaylist *existing in playlists) {
        if ([[existing filePath] isEqualToString:std]) return existing;
    }
    NSArray *entries = [LMPlaylistArchiver loadTrackPathsFromPlaylistFile:std];
    NSString *name = [[std lastPathComponent] stringByDeletingPathExtension];
    LMPlaylist *pl = [[[LMPlaylist alloc] initWithName:name filePath:std] autorelease];
    for (NSString *entryPath in entries) {
        LMTrack *t = [self importSingleFile:entryPath];
        if (!t && [LMTrack isSupportedAudioPath:entryPath]) t = [LMTrack unavailableTrack:entryPath];
        if (t) [pl addTrack:t];
    }
    [playlists addObject:pl];
    return pl;
}

- (NSString *)knownPath { return [dataDir length] ? [dataDir stringByAppendingPathComponent:@"songs.plist"] : nil; }

- (NSDictionary *)known {
    if (!known) {
        NSData *data = [self knownPath] ? [NSData dataWithContentsOfFile:[self knownPath]] : nil;
        id read = data ? [NSPropertyListSerialization propertyListWithData:data
            options:NSPropertyListImmutable format:NULL error:NULL] : nil;
        known = [[read isKindOfClass:[NSDictionary class]] ? read : [NSDictionary dictionary] retain];
    }
    return known;
}

- (void)rememberSongs {
    if (!knownChanged || ![self knownPath]) return;
    NSMutableDictionary *all = [NSMutableDictionary dictionaryWithCapacity:[tracks count]];
    // A drive that is not plugged in keeps its songs for when it is back.
    for (NSString *path in [self known]) {
        NSString *root = nil;
        for (NSString *one in libraryRoots) if ([path hasPrefix:[one stringByAppendingString:@"/"]]) root = one;
        if (root && ![[NSFileManager defaultManager] fileExistsAtPath:root]) [all setObject:[known objectForKey:path] forKey:path];
    }
    for (LMTrack *track in tracks) {
        NSArray *record = [track record];
        if (record) [all setObject:record forKey:[track path]];
    }
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:all
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
    if (![data writeToFile:[self knownPath] atomically:YES]) return;
    [known release]; known = [all copy];
    knownChanged = NO;
}

+ (NSArray *)readFiles:(NSArray *)paths ask:(id)ask {
    NSMutableArray *read = [NSMutableArray array];
    for (NSString *path in paths) {
        if ([ask isCancelled]) return nil;
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        LMTrack *track = [LMTrack trackFromFile:path];
        if (track) [read addObject:track];
        [pool drain];
    }
    return read;
}

static BOOL isPlaylistPath(NSString *path) {
    NSString *ext = [[path pathExtension] lowercaseString];
    return [ext isEqualToString:@"m3u"] || [ext isEqualToString:@"m3u8"] || [ext isEqualToString:@"pls"];
}

// The folder's songs and playlists by name, or nil when it is not there.
static BOOL listDirectory(NSString *root, NSMutableArray *audio, NSMutableArray *lists, id ask) {
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:root isDirectory:&isDir] || !isDir) return NO;
    NSDirectoryEnumerator *en = [fm enumeratorAtPath:root];
    NSString *rel;
    while ((rel = [en nextObject]) != nil) {
        if ([ask isCancelled]) return NO;
        if ([[rel lastPathComponent] hasPrefix:@"."]) continue;
        BOOL song = [LMTrack isSupportedAudioPath:rel];
        if (!song && !isPlaylistPath(rel)) continue;
        NSString *full = [root stringByAppendingPathComponent:rel];
        BOOL subDir = NO;
        if (![fm fileExistsAtPath:full isDirectory:&subDir] || subDir) continue;
        [song ? audio : lists addObject:full];
    }
    [audio sortUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    [lists sortUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    return YES;
}

+ (NSDictionary *)readDirectory:(NSString *)directory except:(NSSet *)paths ask:(id)ask {
    NSString *root = [directory stringByStandardizingPath];
    NSMutableArray *audio = [NSMutableArray array], *lists = [NSMutableArray array];
    if (!listDirectory(root, audio, lists, ask)) return nil;
    NSMutableArray *new = [NSMutableArray array];
    for (NSString *path in audio) if (![paths containsObject:path]) [new addObject:path];
    NSArray *read = [self readFiles:new ask:ask];
    return read ? [NSDictionary dictionaryWithObjectsAndKeys:root, @"root", read, @"tracks", lists, @"playlists", nil] : nil;
}

- (NSUInteger)includeRead:(NSDictionary *)read {
    NSString *root = [read objectForKey:@"root"];
    if (root && ![libraryRoots containsObject:root]) [libraryRoots addObject:root];
    NSUInteger before = [tracks count];
    for (LMTrack *track in [read objectForKey:@"tracks"]) [self includeTrack:track];
    NSUInteger added = [tracks count] - before;
    if (added) knownChanged = YES;
    [unread removeAllObjects];
    NSArray *lists = [unreadPlaylists arrayByAddingObjectsFromArray:[read objectForKey:@"playlists"] ?: [NSArray array]];
    [unreadPlaylists removeAllObjects];
    [self finishScan:lists];
    return added;
}

- (void)finishScan:(NSArray *)lists {
    for (NSString *p in lists) [self importPlaylistFile:p];
    [tracks sortUsingFunction:compareTracksAlbum context:NULL];
    // And the playlists a person made here.
    if ([dataDir length]) {
        NSString *plDir = [dataDir stringByAppendingPathComponent:@"playlists"];
        NSArray *saved = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:plDir error:NULL];
        for (NSString *name in [saved sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)])
            if (isPlaylistPath(name)) [self importPlaylistFile:[plDir stringByAppendingPathComponent:name]];
    }
    [self rememberSongs];
}

- (NSArray *)unreadFiles { return unread; }
- (NSUInteger)scanDirectory:(NSString *)directory { return [self scan:directory wait:YES]; }
- (NSUInteger)scanAtLaunch:(NSString *)directory { return [self scan:directory wait:NO]; }

- (NSUInteger)scan:(NSString *)directory wait:(BOOL)wait {
    NSString *root = [directory stringByStandardizingPath];
    NSMutableArray *audio = [NSMutableArray array], *lists = [NSMutableArray array];
    BOOL there = listDirectory(root, audio, lists, nil);
    // A folder on a drive that is not plugged in is still the person's library.
    if ((there || !wait) && [root length] && ![libraryRoots containsObject:root]) [libraryRoots addObject:root];
    if (!there) return 0;

    NSUInteger before = [tracks count];
    NSMutableArray *new = [NSMutableArray array];
    for (NSString *path in audio) {
        if ([tracksByPath objectForKey:path]) continue;
        LMTrack *track = [LMTrack trackFromFile:path record:[[self known] objectForKey:path]];
        if (track) [self includeTrack:track];
        else [new addObject:path];
    }
    if (!wait && [new count] > 48) {
        [unread addObjectsFromArray:new];
        [unreadPlaylists addObjectsFromArray:lists];
        [tracks sortUsingFunction:compareTracksAlbum context:NULL];
    } else {
        for (LMTrack *track in [LMLibraryStore readFiles:new ask:nil]) { [self includeTrack:track]; knownChanged = YES; }
        [self finishScan:lists];
    }
    return [tracks count] - before;
}

- (LMPlaylist *)createPlaylistNamed:(NSString *)name {
    NSString *clean = [name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![clean length]) clean = @"Untitled Playlist";
    NSString *safe = [[clean stringByReplacingOccurrencesOfString:@"/" withString:@"-"]
        stringByAppendingString:@".m3u"];
    NSString *filePath = [dataDir length]
        ? [[dataDir stringByAppendingPathComponent:@"playlists"] stringByAppendingPathComponent:safe]
        : nil;
    if (filePath && [[NSFileManager defaultManager] fileExistsAtPath:filePath]) return nil;
    LMPlaylist *pl = [[[LMPlaylist alloc] initWithName:clean filePath:filePath] autorelease];
    if (filePath && ![self persistPlaylist:pl]) return nil;
    [playlists addObject:pl];
    return pl;
}

- (void)deletePlaylist:(LMPlaylist *)playlist {
    if (!playlist) return;
    NSString *p = [playlist filePath];
    if ([p length] && [dataDir length] && [p hasPrefix:dataDir]) {
        [[NSFileManager defaultManager] removeItemAtPath:p error:NULL];
    }
    [playlists removeObject:playlist];
}

- (BOOL)persistPlaylist:(LMPlaylist *)playlist {
    NSString *p = [playlist filePath];
    if (![p length]) return NO;
    if ([[[p pathExtension] lowercaseString] isEqualToString:@"pls"]) {
        return [LMPlaylistArchiver savePlaylist:playlist toPLSFile:p relativeToBase:NO];
    } else {
        return [LMPlaylistArchiver savePlaylist:playlist toM3UFile:p relativeToBase:NO];
    }
}

- (NSArray *)tracksMatchingQuery:(NSString *)query
                          source:(NSArray *)sourceTracks
                        sortMode:(LMSortMode)sortMode {
    NSArray *base = sourceTracks ?: tracks;
    NSString *q = [[query ?: @"" stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    NSMutableArray *filtered = [NSMutableArray arrayWithCapacity:[base count]];
    for (LMTrack *t in base) {
        if (![q length]
            || [[[t title] lowercaseString] rangeOfString:q].location != NSNotFound
            || [[[t byline] lowercaseString] rangeOfString:q].location != NSNotFound
            || ([t isProgram] && [[[[t source] objectForKey:@"notes"] lowercaseString] rangeOfString:q].location != NSNotFound)
            || [[[t album] lowercaseString] rangeOfString:q].location != NSNotFound
            || ([t genre] && [[[t genre] lowercaseString] rangeOfString:q].location != NSNotFound)
            || [[[t format] lowercaseString] rangeOfString:q].location != NSNotFound) {
            [filtered addObject:t];
        }
    }
    switch (sortMode) {
        case LMSortOriginal: break;
        case LMSortByTitle:
            [filtered sortUsingFunction:compareTracksTitle context:NULL];
            break;
        case LMSortByArtist:
            [filtered sortUsingFunction:compareTracksArtist context:NULL];
            break;
        case LMSortByDuration:
            [filtered sortUsingFunction:compareTracksDuration context:NULL];
            break;
        case LMSortByAlbumTrack:
        default:
            [filtered sortUsingFunction:compareTracksAlbum context:NULL];
            break;
    }
    return filtered;
}

- (NSArray *)albumGroupsFromTracks:(NSArray *)sourceTracks {
    NSArray *base = sourceTracks ?: tracks;
    NSMutableDictionary *map = [NSMutableDictionary dictionary];
    NSMutableArray *groups = [NSMutableArray array];
    for (LMTrack *t in base) {
        NSString *key = [NSString stringWithFormat:@"%@::%@", [t album] ?: @"", [t artist] ?: @""];
        LMAlbumGroup *g = [map objectForKey:key];
        if (!g) {
            g = [[[LMAlbumGroup alloc] initWithAlbum:[t album] artist:[t artist] year:[t year]] autorelease];
            [map setObject:g forKey:key];
            [groups addObject:g];
        }
        [[g tracks] addObject:t];
    }
    return groups;
}

- (NSArray *)artistGroupsFromTracks:(NSArray *)sourceTracks {
    NSArray *base = sourceTracks ?: tracks;
    NSMutableDictionary *map = [NSMutableDictionary dictionary];
    NSMutableArray *groups = [NSMutableArray array];
    for (LMTrack *t in base) {
        NSString *key = [t artist] ?: @"Unknown Artist";
        LMArtistGroup *g = [map objectForKey:key];
        if (!g) {
            g = [[[LMArtistGroup alloc] initWithArtist:key] autorelease];
            [map setObject:g forKey:key];
            [groups addObject:g];
        }
        [g addTrack:t];
    }
    return groups;
}

@end
