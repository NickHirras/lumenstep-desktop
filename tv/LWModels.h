// SPDX-License-Identifier: GPL-2.0-or-later
// Lumen Watch (IPTV) — Playlist, Channel, XMLTV EPG, DVR Recording, and Library Models.
#pragma once
#import <Foundation/Foundation.h>

typedef enum {
    LWRecordingActive = 0,
    LWRecordingCompleted = 1,
    LWRecordingFailed = 2,
    LWRecordingCanceled = 3
} LWRecordingStatus;

// ---- Languages ----

// A language in English from its code, with or without a region ("es", "spa", "es-MX"). nil for no language or no code.
NSString *LWLanguageName(NSString *code);
// The languages in what a list says of a channel: codes or names between semicolons or commas.
NSArray *LWLanguageNames(NSString *list);
// What Watch keeps of the public list of feeds, and what that says of these identifiers (tvg-id), in small letters.
NSData *LWLanguageTable(NSData *feedsJSON);
NSDictionary *LWLanguagesInTable(NSData *table, NSSet *identifiers);
// Stands for the channels nobody gives a language for.
extern NSString *const LWLanguageNotListed;

@interface LWSource : NSObject {
    NSString *sourceId;
    NSString *name;
    NSString *m3uLocation;
    NSString *epgLocation;
    NSString *autoEPGLocation;
    NSTimeInterval lastRefreshed;
    NSString *lastError;
    NSUInteger channelCount;
    NSUInteger programCount;
    BOOL enabled;
    BOOL ignoreEmbeddedEPG;
}
+ (LWSource *)sourceWithId:(NSString *)ident
                      name:(NSString *)title
               m3uLocation:(NSString *)m3u
               epgLocation:(NSString *)epg;
+ (NSString *)suggestedNameForM3ULocation:(NSString *)m3uLocation;
+ (BOOL)isGenericAutoHostName:(NSString *)candidate;
+ (LWSource *)fromPropertyList:(NSDictionary *)plist;
- (NSDictionary *)propertyList;

- (NSString *)sourceId;
- (void)setSourceId:(NSString *)value;
- (NSString *)name;
- (void)setName:(NSString *)value;
- (NSString *)m3uLocation;
- (void)setM3uLocation:(NSString *)value;
- (NSString *)epgLocation;
- (void)setEpgLocation:(NSString *)value;
- (NSString *)autoEPGLocation;
- (void)setAutoEPGLocation:(NSString *)value;
- (NSString *)effectiveEPGLocation;
- (NSTimeInterval)lastRefreshed;
- (void)setLastRefreshed:(NSTimeInterval)value;
- (NSString *)lastError;
- (void)setLastError:(NSString *)value;
- (NSUInteger)channelCount;
- (void)setChannelCount:(NSUInteger)value;
- (NSUInteger)programCount;
- (void)setProgramCount:(NSUInteger)value;
- (BOOL)isEnabled;
- (void)setEnabled:(BOOL)value;
- (BOOL)ignoreEmbeddedEPG;
- (void)setIgnoreEmbeddedEPG:(BOOL)value;
@end

@interface LWCatalogEntry : NSObject {
    NSString *entryId;
    NSString *name;
    NSString *category;
    NSString *summary;
    NSString *m3uURL;
    NSString *epgURL;
    BOOL starterRecommended;
    BOOL ignoreEmbeddedEPG;
}
+ (LWCatalogEntry *)entryWithId:(NSString *)ident
                           name:(NSString *)title
                       category:(NSString *)cat
                        summary:(NSString *)desc
                         m3uURL:(NSString *)m3u
                         epgURL:(NSString *)epg
             starterRecommended:(BOOL)recommended
              ignoreEmbeddedEPG:(BOOL)ignoreEmbedded;
- (NSString *)entryId;
- (NSString *)name;
- (NSString *)category;
- (NSString *)summary;
- (NSString *)m3uURL;
- (NSString *)epgURL;
- (BOOL)hasProgramGuide;
- (BOOL)isStarterRecommended;
- (BOOL)ignoreEmbeddedEPG;
- (LWSource *)toSource;
@end

@interface LWPublicCatalog : NSObject
+ (NSArray *)allEntries;
+ (NSArray *)regionalEntries;
+ (NSArray *)topicEntries;
+ (NSArray *)recommendedStarterEntries;
+ (LWCatalogEntry *)entryForId:(NSString *)entryId;
// Which languages the channels of these lists have is published apart from the lists.
+ (NSString *)languagesURL;
+ (BOOL)publishesList:(NSString *)location;
@end

@class LWProgram;

@interface LWChannel : NSObject {
    NSString *channelId;
    NSString *sourceId;
    NSString *name;
    NSString *tvgId;
    NSString *tvgName;
    NSString *channelNumber;
    NSString *groupTitle;
    NSString *logoLocation;
    NSString *streamURI;
    NSString *userAgent;
    NSString *httpReferrer;
    NSString *searchFold;
    char *searchFoldUTF8;
    NSString *cachedEPGKey;
    NSUInteger cachedEPGGeneration;
    LWProgram *cachedProgram;
    NSUInteger cachedProgramGeneration;
    NSTimeInterval cachedProgramValidFrom;
    NSTimeInterval cachedProgramValidUntil;
    NSInteger catchupDays;
    BOOL radio;
    NSArray *languages;
    BOOL languagesFromList;
}
+ (LWChannel *)fromPropertyList:(NSDictionary *)plist;
- (NSDictionary *)propertyList;
- (NSUInteger)badgePaletteIndex;
- (NSString *)monogram;
- (NSString *)searchFold;
- (const char *)searchFoldUTF8;
- (NSString *)cachedEPGKeyForGeneration:(NSUInteger)gen hit:(BOOL *)hitOut;
- (void)setCachedEPGKey:(NSString *)key generation:(NSUInteger)gen;
- (LWProgram *)cachedProgramForGeneration:(NSUInteger)gen at:(NSTimeInterval)timestamp hit:(BOOL *)hitOut;
- (void)setCachedProgram:(LWProgram *)prog
              generation:(NSUInteger)gen
               validFrom:(NSTimeInterval)validFrom
              validUntil:(NSTimeInterval)validUntil;

- (NSString *)channelId;
- (void)setChannelId:(NSString *)value;
- (NSString *)sourceId;
- (void)setSourceId:(NSString *)value;
- (NSString *)name;
- (void)setName:(NSString *)value;
- (NSString *)tvgId;
- (void)setTvgId:(NSString *)value;
- (NSString *)tvgName;
- (void)setTvgName:(NSString *)value;
- (NSString *)channelNumber;
- (void)setChannelNumber:(NSString *)value;
- (NSString *)groupTitle;
- (void)setGroupTitle:(NSString *)value;
- (NSString *)logoLocation;
- (void)setLogoLocation:(NSString *)value;
- (NSString *)streamURI;
- (void)setStreamURI:(NSString *)value;
- (NSString *)userAgent;
- (void)setUserAgent:(NSString *)value;
- (NSString *)httpReferrer;
- (void)setHttpReferrer:(NSString *)value;
- (NSInteger)catchupDays;
- (void)setCatchupDays:(NSInteger)value;
- (BOOL)isRadio;
- (void)setRadio:(BOOL)value;
// Names in English, the first language first. nil when nobody says. What the list itself says is never replaced.
- (NSArray *)languages;
- (BOOL)languagesFromList;
- (void)setLanguages:(NSArray *)value fromList:(BOOL)own;
- (NSString *)languageLine;  // "French, English"
- (NSString *)shortLanguage; // "French +1"
@end

@interface LWProgram : NSObject {
    NSString *programId;
    NSString *channelTvgId;
    NSString *title;
    char *titleFoldUTF8;
    NSString *subtitle;
    NSString *synopsis;
    NSString *category;
    NSString *episodeNumber;
    NSTimeInterval startTimestamp;
    NSTimeInterval stopTimestamp;
}
- (BOOL)isAiringAt:(NSTimeInterval)timestamp;
- (double)progressAt:(NSTimeInterval)timestamp;
- (NSString *)formattedTimeRange;
- (const char *)titleFoldUTF8;

- (NSString *)programId;
- (void)setProgramId:(NSString *)value;
- (NSString *)channelTvgId;
- (void)setChannelTvgId:(NSString *)value;
- (NSString *)title;
- (void)setTitle:(NSString *)value;
- (NSString *)subtitle;
- (void)setSubtitle:(NSString *)value;
- (NSString *)synopsis;
- (void)setSynopsis:(NSString *)value;
- (NSString *)category;
- (void)setCategory:(NSString *)value;
- (NSString *)episodeNumber;
- (void)setEpisodeNumber:(NSString *)value;
- (NSTimeInterval)startTimestamp;
- (void)setStartTimestamp:(NSTimeInterval)value;
- (NSTimeInterval)stopTimestamp;
- (void)setStopTimestamp:(NSTimeInterval)value;
@end

@interface LWRecording : NSObject {
    NSString *recordingId;
    NSString *channelId;
    NSString *channelName;
    NSString *programTitle;
    NSString *filePath;
    NSTimeInterval startedAt;
    NSTimeInterval endedAt;
    double durationSeconds;
    unsigned long long byteSize;
    LWRecordingStatus status;
    NSString *errorMessage;
}
+ (LWRecording *)fromPropertyList:(NSDictionary *)plist;
- (NSDictionary *)propertyList;
- (NSString *)formattedDuration;
- (NSString *)formattedByteSize;
- (NSString *)formattedStartedAt;

- (NSString *)recordingId;
- (void)setRecordingId:(NSString *)value;
- (NSString *)channelId;
- (void)setChannelId:(NSString *)value;
- (NSString *)channelName;
- (void)setChannelName:(NSString *)value;
- (NSString *)programTitle;
- (void)setProgramTitle:(NSString *)value;
- (NSString *)filePath;
- (void)setFilePath:(NSString *)value;
- (NSTimeInterval)startedAt;
- (void)setStartedAt:(NSTimeInterval)value;
- (NSTimeInterval)endedAt;
- (void)setEndedAt:(NSTimeInterval)value;
- (double)durationSeconds;
- (void)setDurationSeconds:(double)value;
- (unsigned long long)byteSize;
- (void)setByteSize:(unsigned long long)value;
- (LWRecordingStatus)status;
- (void)setStatus:(LWRecordingStatus)value;
- (NSString *)errorMessage;
- (void)setErrorMessage:(NSString *)value;
@end

@interface LWM3UParseResult : NSObject {
    NSArray *channels;
    NSString *embeddedEPGURL;
    NSString *playlistTitle;
    NSArray *warnings;
}
- (NSArray *)channels;
- (void)setChannels:(NSArray *)value;
- (NSString *)embeddedEPGURL;
- (void)setEmbeddedEPGURL:(NSString *)value;
- (NSString *)playlistTitle;
- (void)setPlaylistTitle:(NSString *)value;
- (NSArray *)warnings;
- (void)setWarnings:(NSArray *)value;
@end

@interface LWM3UParser : NSObject
+ (LWM3UParseResult *)parseData:(NSData *)data
                       sourceId:(NSString *)sourceId
                       basePath:(NSString *)basePath
                        baseURL:(NSString *)baseURL;
+ (NSString *)exportM3UForChannels:(NSArray *)channels;
@end

@interface LWXMLTVParseResult : NSObject {
    NSDictionary *programsByChannelId;
    NSDictionary *channelDisplayNames;
    NSDictionary *channelIcons;
    NSUInteger totalPrograms;
}
- (NSDictionary *)programsByChannelId;
- (void)setProgramsByChannelId:(NSDictionary *)value;
- (NSDictionary *)channelDisplayNames;
- (void)setChannelDisplayNames:(NSDictionary *)value;
- (NSDictionary *)channelIcons;
- (void)setChannelIcons:(NSDictionary *)value;
- (NSUInteger)totalPrograms;
- (void)setTotalPrograms:(NSUInteger)value;
@end

@interface LWXMLTVParser : NSObject
// Parses raw XMLTV UTF-8 data or gzip-compressed (.xml.gz) data safely without XXE.
+ (LWXMLTVParseResult *)parseData:(NSData *)data error:(NSString **)errorOut;
+ (NSTimeInterval)parseXMLTVTimestamp:(NSString *)raw valid:(BOOL *)validOut;
@end

@class LWSourceFetcher;

// Everything is downloaded and read on a thread of its own. playlist is nil when there are no channels to show, and
// errorMessage then says why. With a playlist, errorMessage is about its guide. Both are sentences for a person.
@protocol LWSourceFetcherDelegate <NSObject>
- (void)sourceFetcher:(LWSourceFetcher *)fetcher
     didFinishSourceId:(NSString *)sourceId
              playlist:(LWM3UParseResult *)playlist
                 guide:(LWXMLTVParseResult *)guide
                 error:(NSString *)errorMessage;
@optional
// Names of languages by the identifier (tvg-id) in small letters.
- (void)sourceFetcher:(LWSourceFetcher *)fetcher didFindLanguages:(NSDictionary *)byIdentifier;
@end

@class LWSourceFetchJob;

@interface LWSourceFetcher : NSObject {
    id<LWSourceFetcherDelegate> delegate; // non-owning
    NSMutableDictionary *activeTasks;
    LWSourceFetchJob *languageJob;
    BOOL offlineOnly;
}
- (id)initWithDelegate:(id<LWSourceFetcherDelegate>)aDelegate;
- (void)setDelegate:(id<LWSourceFetcherDelegate>)aDelegate;
- (BOOL)isOfflineOnly;
- (void)setOfflineOnly:(BOOL)flag;
- (void)fetchSource:(LWSource *)source;
- (void)cancelSourceId:(NSString *)sourceId;
- (void)cancelAll;
- (BOOL)isFetching;
// Looks channels up in the table kept at path. mayDownload fetches the table when there is none or it is old.
- (void)findLanguagesOf:(NSSet *)identifiers tablePath:(NSString *)path mayDownload:(BOOL)mayDownload;
+ (NSData *)loadLocationSynchronously:(NSString *)location
                          offlineOnly:(BOOL)offlineOnly
                         resolvedPath:(NSString **)resolvedOut
                                error:(NSString **)errorOut;
@end

@interface LWLibrary : NSObject {
    NSMutableArray *sources;
    NSMutableArray *channels;
    NSMutableDictionary *channelById;
    NSMutableArray *favoriteIds;
    NSMutableArray *recentIds;
    NSMutableArray *recordings;
    NSMutableArray *undoStack;
    NSMutableArray *redoStack;
    NSMutableDictionary *programsByTvgId;
    NSMutableDictionary *normalizedNameToTvgId;
    NSArray *cachedGroupTitles;
    NSDictionary *cachedGroupCounts;
    NSUInteger cachedGroupRevision;
    NSUInteger revision;
    NSUInteger catalogRevision;
    NSUInteger channelsPersistRevision;
    NSUInteger epgGeneration;
    NSUInteger filterEvaluationCount;
}
- (NSUInteger)revision;
- (NSUInteger)catalogRevision;
- (NSUInteger)channelsPersistRevision;
- (NSUInteger)filterEvaluationCount;
- (void)resetFilterEvaluationCount;
- (NSArray *)sources;
- (LWSource *)sourceForId:(NSString *)sourceId;
- (void)addOrUpdateSource:(LWSource *)source;
- (BOOL)removeSourceId:(NSString *)sourceId;

- (void)replaceChannels:(NSArray *)newChannels forSourceId:(NSString *)sourceId;
- (void)mergeEPGResult:(LWXMLTVParseResult *)epg forSourceId:(NSString *)sourceId;

- (NSArray *)allChannels;
- (LWChannel *)channelForId:(NSString *)channelId;
- (NSArray *)groupTitles;
- (NSDictionary *)groupCounts;
- (NSArray *)channelsMatchingScope:(NSString *)scopeKey query:(NSString *)query;
- (NSArray *)channelsMatchingScope:(NSString *)scopeKey query:(NSString *)query language:(NSString *)language;
- (NSArray *)channelsInScope:(NSString *)scopeKey;
- (NSCountedSet *)languagesInScope:(NSString *)scopeKey; // with LWLanguageNotListed for the channels without one
- (BOOL)applyLanguages:(NSDictionary *)byIdentifier;
- (BOOL)setLanguages:(NSArray *)names ofUnlistedChannel:(LWChannel *)channel; // only where nobody gives one

- (NSArray *)favoriteIds;
- (BOOL)isFavoriteChannelId:(NSString *)channelId;
- (void)setFavorite:(BOOL)fav forChannelId:(NSString *)channelId;
- (void)toggleFavoriteForChannelId:(NSString *)channelId;
- (BOOL)moveFavoriteChannelId:(NSString *)channelId byOffset:(NSInteger)delta;
- (void)restoreDefaultFavoritesFromChannels:(NSArray *)seedChannels;

- (NSArray *)recentIds;
- (void)recordRecentChannelId:(NSString *)channelId;

- (NSString *)resolvedEPGKeyForChannel:(LWChannel *)channel;
- (LWProgram *)currentProgramForChannel:(LWChannel *)channel at:(NSTimeInterval)timestamp;
- (LWProgram *)nextProgramForChannel:(LWChannel *)channel at:(NSTimeInterval)timestamp;
- (NSArray *)programsForChannel:(LWChannel *)channel
                           from:(NSTimeInterval)startTime
                             to:(NSTimeInterval)endTime;

- (NSArray *)recordings;
- (LWRecording *)recordingForId:(NSString *)recordingId;
- (void)addOrUpdateRecording:(LWRecording *)rec;
- (BOOL)trashRecordingId:(NSString *)recordingId trashDirectory:(NSString *)trashDir error:(NSString **)errorOut;

- (BOOL)canUndo;
- (BOOL)canRedo;
- (NSString *)undoActionName;
- (NSString *)redoActionName;
- (BOOL)performUndo;
- (BOOL)performRedo;

- (NSDictionary *)checkpointDictionary;
- (NSDictionary *)metadataCheckpointDictionary;
- (NSData *)channelsCacheJSONData;
- (BOOL)restoreChannelsFromJSONData:(NSData *)jsonData;
- (void)restoreFromCheckpointDictionary:(NSDictionary *)dict;
@end

// ---- Picture-in-Picture State & Geometry Contract ----

extern const CGFloat LWPipDefaultWidth;
extern const CGFloat LWPipDefaultHeight;
extern const CGFloat LWPipMinWidth;
extern const CGFloat LWPipMinHeight;
extern const CGFloat LWPipMaxWidth;
extern const CGFloat LWPipMaxHeight;
extern NSString *const LWPipWindowTitle;

@interface LWPipSession : NSObject {
    BOOL active;
    NSSize currentSize;
}
- (BOOL)isActive;
- (NSString *)windowTitle;
- (NSString *)toggleActionAccessibilityLabel;
- (NSSize)defaultSize;
- (NSSize)minSize;
- (NSSize)maxSize;
- (NSSize)currentSize;
- (NSSize)fittedSizeForProposedSize:(NSSize)proposed;
- (void)enterPip;
- (void)returnToFullWindow;
- (void)closePipWithActivePlayback:(BOOL)hasActivePlayback
                shouldStopPlayback:(BOOL *)shouldStopOut;
@end
