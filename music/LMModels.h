// SPDX-License-Identifier: GPL-2.0-or-later
// Lumen Music models, library store, TagLib metadata, and Cynthiune-adapted
// M3U/PLS playlist archiver.
#pragma once
#import <Foundation/Foundation.h>

@interface LMTrack : NSObject {
    NSDictionary *source, *account;
    NSString *cacheDirectory;
    NSString *path;
    NSString *fileRevision;
    NSString *title;
    NSString *artist;
    NSString *album;
    NSString *genre;
    NSInteger year;
    NSInteger trackNumber;
    NSString *format;
    double duration;
    NSInteger sampleRate;
    NSInteger channels;
    NSInteger bitrate;
    unsigned long long fileSize;
    BOOL favorite;
}

+ (LMTrack *)source:(NSDictionary *)item directory:(NSString *)directory;
- (NSDictionary *)source;
- (NSDictionary *)account;
- (void)setAccount:(NSDictionary *)value;
- (BOOL)isProgram;
- (BOOL)isLiveProgram;
- (BOOL)isNavigation;
- (NSString *)cacheDirectory;
- (BOOL)isEpisode;
- (BOOL)isBook;
- (BOOL)isSpoken;
- (BOOL)isSong;
- (NSString *)byline;
- (NSDictionary *)chapterAt:(double)seconds;
- (BOOL)isStation;
- (BOOL)isShow;
- (NSString *)downloadPath;
- (BOOL)downloaded;
+ (BOOL)isSupportedAudioPath:(NSString *)filePath;
+ (LMTrack *)trackFromFile:(NSString *)filePath;
+ (LMTrack *)unavailableTrack:(NSString *)filePath;
- (NSString *)fileRevision;

- (BOOL)reloadMetadata;
- (BOOL)saveMetadataError:(NSString **)errorOut;
- (NSString *)formattedDuration;
- (NSString *)formattedFileSize;
- (NSUInteger)artworkPaletteIndex;

- (NSString *)path;
- (NSString *)title;
- (void)setTitle:(NSString *)value;
- (NSString *)artist;
- (void)setArtist:(NSString *)value;
- (NSString *)album;
- (void)setAlbum:(NSString *)value;
- (NSString *)genre;
- (void)setGenre:(NSString *)value;
- (NSInteger)year;
- (void)setYear:(NSInteger)value;
- (NSInteger)trackNumber;
- (void)setTrackNumber:(NSInteger)value;
- (NSString *)format;
- (double)duration;
- (NSInteger)sampleRate;
- (NSInteger)channels;
- (NSInteger)bitrate;
- (unsigned long long)fileSize;
- (BOOL)isFavorite;
- (void)setFavorite:(BOOL)value;
@end

@interface LMPlaylist : NSObject {
    NSString *playlistId;
    NSString *name;
    NSString *filePath;
    NSMutableArray *tracks;
}

- (id)initWithName:(NSString *)aName filePath:(NSString *)aPath;
- (NSString *)playlistId;
- (NSString *)name;
- (void)setName:(NSString *)aName;
- (NSString *)filePath;
- (void)setFilePath:(NSString *)aPath;
- (NSMutableArray *)tracks;
- (void)addTrack:(LMTrack *)track;
- (void)removeTrackAtIndex:(NSUInteger)index;
- (double)totalDuration;
@end

// Adapted from GNUstep Cynthiune M3UArchiver & PLSArchiver (GPL-2.0-or-later)
@interface LMPlaylistArchiver : NSObject
+ (NSArray *)loadTrackPathsFromPlaylistFile:(NSString *)path;
+ (BOOL)savePlaylist:(LMPlaylist *)playlist toM3UFile:(NSString *)path relativeToBase:(BOOL)relative;
+ (BOOL)savePlaylist:(LMPlaylist *)playlist toPLSFile:(NSString *)path relativeToBase:(BOOL)relative;
@end

@interface LMAlbumGroup : NSObject {
    NSString *album;
    NSString *artist;
    NSInteger year;
    NSMutableArray *tracks;
}
- (id)initWithAlbum:(NSString *)anAlbum artist:(NSString *)anArtist year:(NSInteger)aYear;
- (NSString *)album;
- (NSString *)artist;
- (NSInteger)year;
- (NSMutableArray *)tracks;
- (double)totalDuration;
@end

@interface LMArtistGroup : NSObject {
    NSString *artist;
    NSMutableArray *tracks;
    NSMutableSet *albumNames;
}
- (id)initWithArtist:(NSString *)anArtist;
- (NSString *)artist;
- (NSMutableArray *)tracks;
- (NSUInteger)albumCount;
- (void)addTrack:(LMTrack *)track;
@end

typedef enum {
    LMSortByAlbumTrack = 0,
    LMSortByTitle,
    LMSortByArtist,
    LMSortByDuration, LMSortOriginal
} LMSortMode;

@interface LMLibraryStore : NSObject {
    NSMutableArray *tracks;
    NSMutableDictionary *tracksByPath;
    NSMutableArray *playlists;
    NSMutableArray *libraryRoots;
    NSString *dataDir;
    NSDictionary *known;
    NSMutableArray *unread, *unreadPlaylists;
    BOOL knownChanged;
}

- (id)initWithDataDirectory:(NSString *)dir;
- (NSString *)dataDirectory;
- (NSArray *)libraryRoots;
- (NSArray *)allTracks;
- (NSArray *)playlists;
- (LMTrack *)trackForPath:(NSString *)path;

// Songs read before are taken from the store's list while their file is unchanged.
- (NSUInteger)scanDirectory:(NSString *)directory;
// The same for a first look at a launch: more new songs than a person would wait for
// are left in -unreadFiles, for a reader thread and -includeRead:.
- (NSUInteger)scanAtLaunch:(NSString *)directory;
- (NSArray *)unreadFiles;
// What a folder holds, read on any thread. `ask` is an LMDiskAsk, or nil.
+ (NSDictionary *)readDirectory:(NSString *)directory except:(NSSet *)paths ask:(id)ask;
+ (NSArray *)readFiles:(NSArray *)paths ask:(id)ask;
- (NSUInteger)includeRead:(NSDictionary *)read;
- (void)rememberSongs;
- (LMTrack *)importSingleFile:(NSString *)path;
- (void)includeTrack:(LMTrack *)track;
- (LMPlaylist *)importPlaylistFile:(NSString *)path;
- (LMPlaylist *)createPlaylistNamed:(NSString *)name;
- (void)deletePlaylist:(LMPlaylist *)playlist;
- (BOOL)persistPlaylist:(LMPlaylist *)playlist;

- (NSArray *)tracksMatchingQuery:(NSString *)query
                          source:(NSArray *)sourceTracks
                        sortMode:(LMSortMode)sortMode;
- (NSArray *)albumGroupsFromTracks:(NSArray *)sourceTracks;
- (NSArray *)artistGroupsFromTracks:(NSArray *)sourceTracks;
@end

NSString *LMFormatDuration(double seconds);
