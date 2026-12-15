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

@class LMMusicController;

@interface LMMusicController : NSObject <LMAudioEngineDelegate, NSWindowDelegate> {
    NSWindow *window;
    NSView *surface;
    NSView *sidebarView;
    NSScrollView *stageScroll;
    NSView *stageView;
    NSView *inspectorView;
    NSView *transportView;
    NSSearchField *searchField;
    NSView *addFolderBtn;
    NSView *newPlBtn;
    NSView *newPlaylistBar;
    NSTextField *newPlaylistField;

    // Inspector fields
    NSTextField *inspTitleField;
    NSTextField *inspArtistField;
    NSTextField *inspAlbumField;
    NSTextField *inspGenreField;
    NSTextField *inspYearField;
    NSTextField *inspTrackField;
    NSString *inspectorStatus;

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

    NSString *statusToast;
    NSTimer *uiTimer;
    NSUInteger animTick;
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
- (void)seekToFraction:(double)fraction;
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
- (void)addTrackToActiveOrFirstPlaylist:(LMTrack *)track;
- (void)toggleFavoriteTrack:(LMTrack *)track;
- (void)rescanLibrary:(id)sender;

// Inspector & Search
- (void)toggleInspector:(id)sender;
- (void)focusSearch:(id)sender;
- (void)selectTrack:(LMTrack *)track;
- (void)saveInspectorMetadata:(id)sender;

// Accessors for views
- (LMLibraryStore *)library;
- (LMAudioEngine *)engine;
- (LMViewSection)activeSection;
- (LMPlaylist *)activePlaylist;
- (NSString *)selectedAlbumFilter;
- (NSString *)selectedArtistFilter;
- (LMSortMode)sortMode;
- (NSArray *)visibleTracks;
- (NSArray *)playbackQueue;
- (LMTrack *)selectedTrack;
- (BOOL)isShuffleEnabled;
- (LMRepeatMode)repeatMode;
- (BOOL)isInspectorVisible;
- (NSString *)inspectorStatus;
- (NSString *)statusToast;
- (NSUInteger)animTick;
- (void)showToast:(NSString *)msg;
- (void)reloadUI;
@end
