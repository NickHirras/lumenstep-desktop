// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <AppKit/AppKit.h>
#import "../kit/LumenKit.h"
#import "../kit/LumenHelper.h"
#import "LMModels.h"
#import "LMListening.h"
#import "LMAudioEngine.h"
#import "LMTranscript.h"

typedef enum {
    LMViewHome, LMViewShows, LMViewRadio, LMViewDownloads, LMViewBooks, LMViewServices,
    LMViewAllSongs,
    LMViewAlbums,
    LMViewArtists,
    LMViewQueue,
    LMViewPlaylist
} LMViewSection;

typedef enum {
    LMRepeatOff = 0,
    LMRepeatAll,
    LMRepeatOne
} LMRepeatMode;

@class LMForm, LMProgress, LMLoadingIndicator, LMTransferStatus, LMSegments, LMMusicController, MusicList, PlayerBar, LMBarButton, LMActivity, LMCheckpoint, LMBarField;
@class LMFilePlayer, LMSuspendedQueue, LMTranscriptDrawer;

@interface LMMusicController : NSObject <LMAudioEngineDelegate, NSWindowDelegate> {
@public
    NSWindow *window, *mini, *fileWindow;
    LMFilePlayer *filePlayer;
    LMSuspendedQueue *suspendedQueue;
    NSMutableArray *addedFiles;
    NSMutableArray *awayFavorites, *awayPlaylists;  // on a drive that is not there, or not read yet
    BOOL queueIsLibrary;
    BOOL presentingFilePlayer;
    NSView *surface, *inspectorView;
    NSTextField *status;
    NSScrollView *stageScroll, *sideScroll, *tagScroll;
    MusicList *stageView, *sidebarView;
    PlayerBar *bar;
    LMBarField *searchField, *newPlaylistField;
    LMBarButton *browse, *tags, *newButton, *create, *cancel, *addFolder, *back;
    LMSegments *radioModeSegments, *radioScopeSegments, *guideScopeSegments, *showScopeSegments;
    LMBarButton *actions[6];
    LMBarField *fields[6];
    LMTrack *editing;
    BOOL dirtyTags, navigation, compact, restoring, checkpointPending;
    NSString *sectionName, *returnKey, *searchKey, *error, *statusToast;
    CGFloat scale, searchOffset;
    NSArray *tracks, *visibleIDs;
    NSMutableArray *queueIDs, *history, *future;
    NSUInteger generation;
    double pendingPosition;
    NSString *tagRevision;
    LMActivity *activity;
    LMCheckpoint *checkpoint;
    LMListening *listen;
    NSArray *programs;
    NSUInteger guideStationCount;
    BOOL guideOpen, partialGuide, cachedGuide;
    NSInteger radioScope, guideScope, showScope;
    NSMutableDictionary *radioBuckets, *showBuckets;
    NSString *radioSearchTerm, *showSearchTerm, *taskBucket;
    NSTimeInterval nextGuideChange;
    NSWindow *serverWindow;
    LMForm *serverForm;
    NSString *serverType, *serverKey, *serverTerm;
    NSMutableDictionary *serverAccount;
    NSArray *serverRows;
    LMTrack *serverShelf;
    NSInteger serverPage, requestedPage;
    LMTrack *openBook;
    BOOL viewingMarks;
    NSString *bookmarkTarget, *lastChapter;
    double bookmarkTime, resumeTime;
    NSInteger displayedSecond;
    void *worker;
    NSMutableData *reply;
    NSString *task, *taskTitle, *subject, *sourceError, *taskPlace, *unreached;
    NSDate *sleepUntil;
    NSTimeInterval lastProgress, jobStarted;
    LMBarButton *cancelJob;
    NSWindow *notesWindow, *transferWindow;
    LMActivity *transfer;
    LMBarButton *stopTransfer;
    LMProgress *transferProgress;
    LMLoadingIndicator *stageProgress, *centerLoader;
    LMTransferStatus *transferStatus;
    NSString *notesID, *lookupText;
    BOOL stopping;
    NSTextView *notesText;
    void *bus;
    NSTimer *uiTimer;
    LMLibraryStore *library;
    LMAudioEngine *engine;

    LMViewSection activeSection;
    LMPlaylist *activePlaylist;
    NSString *forwardGroupKey;
    NSMutableArray *detailBack, *detailForward;
    BOOL showOpenedFromList;
    NSString *selectedAlbumFilter;
    NSString *selectedArtistFilter;
    LMSortMode sortMode;
    NSString *searchQuery;

    NSMutableArray *playbackQueue;
    NSInteger queueIndex;
    LMTrack *selectedTrack;
    BOOL shuffleEnabled;
    LMRepeatMode repeatMode;
    BOOL inspectorVisible;
    BOOL newPlaylistBarVisible;

    LMTranscriptDrawer *drawer;
    LMTranscriptScope *transcript;  // What `phrases` or the running job covers
    NSArray *phrases;               // Nil until that audio has been transcribed
    NSString *transcriptNote;
    LMHelper *transcriber, *stager;
    NSDictionary *stagerReport;
    LMActivity *transcribing;
    BOOL transcriptOpen, transcriptCanceled;
    NSUInteger pickedAt;            // The generation in which a row was last chosen
    double requestedSeek;           // Applied once the audio has loaded, or -1
    NSString *castTargetId;
    NSString *castTargetName;
    BOOL castPaused;
    BOOL castSavedMuted;
    NSUInteger castAsked;           // counts casts asked for and stopped, so a late answer is known
    NSTimeInterval lastCastCheckTime;
}

- (void)startApplicationWithFiles:(NSArray *)files;
- (void)layoutViews;
- (void)loadStartupLibrary;
- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename;
- (BOOL)openURLs:(NSArray *)urls;
- (BOOL)openURLs:(NSArray *)urls at:(double)seconds;
- (void)showLibrary:(id)sender;
- (void)resumeLibraryQueue:(id)sender;
- (void)addCurrentFileToLibrary:(id)sender;
- (void)shutdown;

// Navigation
- (void)selectSection:(LMViewSection)section;
- (void)selectPlaylist:(LMPlaylist *)playlist;
- (void)openAlbum:(NSString *)albumName;
- (void)openArtist:(NSString *)artistName;
- (void)clearDrilldown;
- (void)recordDetailVisit;
- (void)cycleSortMode:(id)sender;

// Playback actions
- (void)playTrack:(LMTrack *)track inContext:(NSArray *)contextTracks;
- (void)playAllVisible:(id)sender;
- (void)shuffleAllVisible:(id)sender;
- (void)togglePlayPause:(id)sender;
- (void)stopPlayback:(id)sender;
- (void)previousTrack:(id)sender;
- (void)nextTrack:(id)sender;
- (void)seekForward:(id)sender;
- (void)seekBackward:(id)sender;
- (void)toggleShuffle:(id)sender;
- (void)cycleRepeatMode:(id)sender;
- (void)setVolumeLevel:(float)vol;
- (void)volumeUp:(id)sender;
- (void)volumeDown:(id)sender;
- (void)toggleMute:(id)sender;

// Library & Playlists
- (void)importFolderPanel:(id)sender;
- (void)openAudioFilePanel:(id)sender;
- (void)importPlaylistPanel:(id)sender;
- (void)exportActivePlaylistM3U:(id)sender;
- (void)exportActivePlaylistPLS:(id)sender;
- (void)showNewPlaylistPrompt:(id)sender;
- (void)confirmNewPlaylist:(id)sender;
- (void)cancelNewPlaylist:(id)sender;
- (void)rescanLibrary:(id)sender;

// Inspector & Search
- (void)toggleSidebar:(id)sender;
- (void)resetSidebar:(id)sender;
- (void)toggleInspector:(id)sender;
- (void)focusSearch:(id)sender;
- (void)selectTrack:(LMTrack *)track;
- (void)saveInspectorMetadata:(id)sender;

- (void)showToast:(NSString *)msg;
- (void)reloadUI;
- (void)loadIndex:(NSInteger)i context:(NSArray *)context play:(BOOL)play;
- (NSDictionary *)snapshot;
- (void)revealKey:(NSString *)key;
- (BOOL)saveState;
- (BOOL)canNext;
- (BOOL)allowed:(SEL)action;
- (void)fieldChanged:(NSNotification *)note;
- (void)raisePlayer:(id)sender;
- (void)closePlayer:(id)sender;
- (void)enqueue:(id)sender;
- (void)playNext:(id)sender;
- (void)moveUp:(id)sender;
- (void)moveDown:(id)sender;
- (void)removeEntry:(id)sender;
- (void)undoChange:(id)sender;
- (void)redoChange:(id)sender;
- (void)favorite:(id)sender;
- (void)addToPlaylist:(id)sender;
- (void)updatePlayer;
- (void)updateStatus;
- (void)checkpointSoon;
- (void)focusRegion:(BOOL)reverse;
- (void)showCastMenu:(id)sender;
- (void)castToDeviceItem:(NSMenuItem *)sender;
- (void)stopCasting:(id)sender;
- (void)openCastingSettings:(id)sender;
- (BOOL)isCastingActive;
- (void)escape;
- (void)setPace;
@end

@interface LMMusicController (Transcript) <LMHelperDelegate>
- (void)transcribe:(id)sender;
- (void)toggleTranscript:(id)sender;
- (void)showTranscript:(id)sender;
- (void)hideTranscript:(id)sender;
- (void)cancelTranscript:(id)sender;
- (void)saveQuote:(id)sender;
- (void)summarizeTranscript:(id)sender;
- (LMTranscriptScope *)transcriptTarget:(id)sender;
- (NSString *)transcriptCommandFor:(id)sender;
- (void)configureTranscriptButton:(LMBarButton *)control label:(NSString *)text;
- (NSArray *)quotedPhrases;
- (void)playPhrase:(NSUInteger)i;
- (void)hostTranscript;
- (void)sizeFilePlayer;
- (void)refreshTranscript;
- (void)followTranscript;
- (BOOL)transcriptEscape;
- (BOOL)seekTo:(double)seconds;
- (NSDictionary *)seekFile:(NSString *)file to:(double)seconds play:(BOOL)play;
- (void)applyRequestedSeek;
- (NSDictionary *)lumenMCPContext;
- (NSDictionary *)lumenMCPPerform:(NSString *)operation arguments:(NSDictionary *)args;
@end

@interface LMMusicController (Services)
- (void)goServices:(id)sender;
- (void)nowPlaying:(id)sender;
- (NSArray *)serviceRows;
- (void)serviceButtons:(NSString **)names commands:(SEL *)commands;
- (void)openService:(LMTrack *)track;
- (void)acceptServer:(NSDictionary *)result item:(LMTrack *)item;
- (void)serverRefused;
- (void)searchServer:(id)sender;
- (void)disconnectServer:(id)sender;
- (void)nextPage:(id)sender;
- (void)previousPage:(id)sender;
- (void)libraries:(id)sender;
@end

@interface LMMusicController (Sources)
- (NSString *)emptyTitle:(NSString **)detail;
- (void)beginSource:(NSString *)action title:(NSString *)title term:(NSString *)term item:(LMTrack *)item;
- (void)finishSource;
- (void)clearSourceSearch;
- (void)goHome:(id)sender;
- (void)goShows:(id)sender;
- (void)goRadio:(id)sender;
- (void)goGuide:(id)sender;
- (void)refreshGuide:(id)sender;
- (void)toggleLive:(id)sender;
- (void)toggleFollowing:(id)sender;
- (void)followProgram:(id)sender;
- (void)changeRadioMode:(id)sender;
- (void)changeRadioScope:(id)sender;
- (void)changeGuideScope:(id)sender;
- (void)changeShowScope:(id)sender;
- (void)refreshDirectory:(id)sender;
- (void)clearDirectorySearch:(id)sender;
- (void)toggleRowSaved:(LMTrack *)track;
- (void)supersedeLookupIfNeeded;
- (void)goDownloads:(id)sender;
- (void)startSources;
- (void)showTransfer:(id)sender;
- (void)pollSource;
- (void)cancelSource:(id)sender;
- (void)closeShow;
- (void)openPodcast:(LMTrack *)show fromList:(BOOL)fromList;
- (void)openSelection:(id)sender;
- (void)findSources:(id)sender;
- (void)toggleSaved:(id)sender;
- (void)refreshShow:(id)sender;
- (void)importShows:(id)sender;
- (void)saveEpisode:(id)sender;
- (void)episodeNotes:(id)sender;
- (void)toggleAutomatic:(id)sender;
- (void)toggleCleanup:(id)sender;
- (void)changeSpeed:(id)sender;
- (void)sleepTimer:(id)sender;
- (void)skipBack:(id)sender;
- (void)skipAhead:(id)sender;
- (NSArray *)sourceRows;
- (NSString *)sourceSummary;
- (void)rememberProgress;
- (void)sourceButtons:(NSString **)names commands:(SEL *)commands;
@end

@interface LMMusicController (Books)
- (void)goBooks:(id)sender;
- (void)addBook:(id)sender;
- (void)addBookFolder:(id)sender;
- (void)removeBook:(id)sender;
- (void)importBook:(NSString *)path;
- (void)acceptBook:(LMTrack *)book;
- (double)bookTime:(LMTrack *)book;
- (void)showChapters:(id)sender;
- (void)showBookmarks:(id)sender;
- (NSArray *)bookRows;
- (NSDictionary *)selectedPoint;
- (void)playPoint:(id)sender;
- (void)resumeBook:(id)sender;
- (void)addBookmark:(id)sender;
- (void)saveBookmark:(NSString *)name;
- (void)deleteBookmark:(id)sender;
- (void)changeBookmarkHistory:(BOOL)redo;
- (void)endChapter:(id)sender;
- (void)bookButtons:(NSString **)names commands:(SEL *)commands;
@end
