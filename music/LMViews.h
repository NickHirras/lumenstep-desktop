// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <AppKit/AppKit.h>
#import "../kit/LumenKit.h"
#import "LMModels.h"
#import "LMAudioEngine.h"

typedef enum {
    LMViewAllSongs = 0,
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

@class LMMusicController, MusicList, PlayerBar, LMBarButton, LMActivity, LMCheckpoint, LMBarField;

@interface LMMusicController : NSObject <LMAudioEngineDelegate, NSWindowDelegate> {
@public
    NSWindow *window, *mini;
    NSView *surface, *inspectorView;
    NSTextField *status;
    NSScrollView *stageScroll, *sideScroll, *tagScroll;
    MusicList *stageView, *sidebarView;
    PlayerBar *bar;
    LMBarField *searchField, *newPlaylistField;
    LMBarButton *browse, *tags, *newButton, *create, *cancel, *addFolder, *back;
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
    void *bus;
    NSTimer *uiTimer;
    LMLibraryStore *library;
    LMAudioEngine *engine;

    LMViewSection activeSection;
    LMPlaylist *activePlaylist;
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

}

- (void)startApplication;
- (void)layoutViews;
- (void)loadStartupLibrary;
- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename;
- (void)shutdown;

// Navigation
- (void)selectSection:(LMViewSection)section;
- (void)selectPlaylist:(LMPlaylist *)playlist;
- (void)openAlbum:(NSString *)albumName;
- (void)openArtist:(NSString *)artistName;
- (void)clearDrilldown;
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
- (void)undoQueue:(id)sender;
- (void)redoQueue:(id)sender;
- (void)favorite:(id)sender;
- (void)addToPlaylist:(id)sender;
- (void)updatePlayer;
- (void)focusRegion:(BOOL)reverse;
- (void)escape;
@end
