// SPDX-License-Identifier: GPL-2.0-or-later
// Lumen Watch (IPTV) — HIG Views, Multi-Channel EPG Guide Grid, MPRIS2, and Main Controller.
#pragma once
#import <AppKit/AppKit.h>
#import "../kit/LumenKit.h"
#import "../kit/LumenTokens.h"
#import "../kit/LumenMotion.h"
#import "../kit/LumenIcons.h"
#import "../kit/LumenLayout.h"
#import "../kit/LumenBar.h"
#import "../kit/LumenSegments.h"
#import "../kit/LumenTransport.h"
#import "../kit/LumenSelection.h"
#import "../kit/LumenRowList.h"
#import "../kit/LumenProgress.h"
#import "../kit/LumenCheckpoint.h"
#import "../kit/LumenLifetime.h"
#import "../kit/LumenUtility.h"
#import "../kit/LumenForm.h"
#import "../kit/LumenScroll.h"
#import "../kit/LumenMenu.h"
#import "../kit/LumenClipboard.h"
#import "../kit/LumenPicture.h"
#import "LWModels.h"
#import "LWEngine.h"

typedef enum {
    LWModeLive = 0,
    LWModeGuide = 1,
    LWModeRecordings = 2
} LWWorkingMode;

@class LWWatchController;
@class LWGuideGridView;
@class LWVideoStageView;
@class LWMovieWindow;

extern NSString *const LWMoviePresentationDidChangeNotification;

@interface LWWatchController : NSObject <LWSourceFetcherDelegate, NSTextFieldDelegate, NSWindowDelegate> {
@public
    LWLibrary *library;
    LWSourceFetcher *fetcher;
    LWStreamEngine *engine;
    LWStreamRecorder *recorder;
    LMCheckpoint *checkpoint;

    LMDocumentWindow *mainWindow;
    LWMovieWindow *movieWindow;
    LMWindow *pipWindow;
    LMWindow *activityWindow;
    LWPipSession *pipSession;
    LMActivity *playActivity;
    LMActivity *recordActivity;
    void *mprisSession;

    BOOL forwardToChannels;
    LWWorkingMode workingMode;
    LWAspectMode aspectMode;
    BOOL theatreMode;
    BOOL moviePresentation;
    BOOL fullScreenMode;
    BOOL pipMode;
    NSTimeInterval stageDrawnAt; // when the stage was last drawn whole while the film played
    LMPane compactPane;
    LMPanePreferences legacySidebar;
    CGFloat savedGuideRatio;

    NSString *selectedScope;
    NSString *selectedChannelId;
    NSString *playingChannelId;
    NSString *playingRecordingId;
    NSString *playingMoviePath;
    NSString *playingMovieRevision;
    NSMutableDictionary *moviePositions;
    double pendingMoviePosition;
    NSTimeInterval lastMovieCheckpoint;
    NSString *searchQuery;
    NSString *languageFilter;       // a language's name, LWLanguageNotListed or nil for all
    NSString *languageChoicesFor;   // what the list of languages was last made from
    NSString *preSearchChannelId;
    NSUInteger loadGeneration;

    NSArray *cachedFilteredChannels;
    NSUInteger cachedFilterRevision;
    NSString *cachedFilterScope;
    NSString *cachedFilterQuery;
    NSString *cachedFilterLanguage;
    NSTimeInterval cachedFilterAt;

    NSTimer *channelOpenTimer;
    NSString *pendingOpenChannelId;
    NSUInteger savedChannelsPersistRevision;

    NSTimer *pollTimer;
    BOOL checkpointPending;
    NSTimeInterval lastInteractionTime;
    NSTimeInterval lastEPGTickTime;
    NSTimeInterval lastCastCheckTime;
    NSString *castTargetId;
    NSString *castTargetName;
    BOOL castPaused;
    BOOL castSavedMuted;
    NSUInteger castAsked;           // counts casts asked for and stopped, so a late answer is known
    NSString *recordingsDirectory;
    NSString *stateDirectory;
}

- (id)initWithStateDirectory:(NSString *)stateDir
         recordingsDirectory:(NSString *)recDir;
- (void)showMainWindow;
- (LMDocumentWindow *)mainWindow;
- (LWLibrary *)library;
- (LWStreamEngine *)engine;
- (LWStreamRecorder *)recorder;

// Single-instance & CLI open support
- (BOOL)openCommandLineArguments:(NSArray *)args;
- (void)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options;
- (void)lumenActivateWithOptions:(NSDictionary *)options;

// Menu & Toolbar Actions
- (void)showAddSourceSheet:(id)sender;
- (void)showEditSourceSheet:(LWSource *)source;
- (void)editSelectedSource:(id)sender;
- (void)removeSelectedSource:(id)sender;
- (void)showDirectorySheet:(id)sender;
- (void)dismissDirectorySheet:(id)sender;
- (void)installRecommendedStarterBundle:(id)sender;
- (void)toggleCatalogEntry:(LWCatalogEntry *)entry;
- (void)openPlaylistOrStreamPanel:(id)sender;
- (void)showWatch:(id)sender;
- (void)showMovie:(id)sender;
- (void)showMovieControls:(id)sender;
- (void)exportPlaylistPanel:(id)sender;
- (void)refreshSources:(id)sender;
- (void)cancelRefresh:(id)sender;

- (void)switchToLiveMode:(id)sender;
- (void)switchToGuideMode:(id)sender;
- (void)switchToRecordingsMode:(id)sender;
- (void)toggleSidebar:(id)sender;
- (void)resetSidebar:(id)sender;
- (void)toggleTheatreMode:(id)sender;
- (void)toggleFullScreen:(id)sender;
- (void)togglePictureInPicture:(id)sender;
- (void)enterPictureInPicture:(id)sender;
- (void)exitPictureInPicture:(id)sender;
- (BOOL)isInPictureInPicture;
- (void)cycleAspectMode:(id)sender;
- (void)expandGuideSplit:(id)sender;
- (void)shrinkGuideSplit:(id)sender;
- (void)resetGuideSplit:(id)sender;
- (void)setGuideSplitRatio:(CGFloat)ratio;
- (CGFloat)guideSplitRatio;
- (void)returnToPlayingChannel:(id)sender;
- (void)focusSearch:(id)sender;
- (void)clearSearch:(id)sender;
- (void)chooseLanguage:(id)sender;
- (void)setLanguageFilter:(NSString *)language;
- (NSString *)languageFilter;

- (void)togglePlayPause:(id)sender;
- (void)stopPlayback:(id)sender;
- (void)nextChannel:(id)sender;
- (void)previousChannel:(id)sender;
- (BOOL)seekMovieOrStreamToSeconds:(double)seconds;
- (void)seekForward:(id)sender;
- (void)seekBackward:(id)sender;
- (void)volumeUp:(id)sender;
- (void)volumeDown:(id)sender;
- (void)toggleMute:(id)sender;
- (void)showAudioTrackMenu:(id)sender;
- (void)showSubtitleTrackMenu:(id)sender;
- (void)showCastMenu:(id)sender;
- (void)castToDeviceItem:(NSMenuItem *)sender;
- (void)stopCasting:(id)sender;
- (void)openCastingSettings:(id)sender;
- (BOOL)isCastingActive;
- (NSString *)castTargetName;

- (void)toggleFavoriteSelected:(id)sender;
- (void)moveFavoriteUp:(id)sender;
- (void)moveFavoriteDown:(id)sender;
- (void)restoreDefaultFavorites:(id)sender;
- (void)copyStreamAddress:(id)sender;

- (void)toggleRecording:(id)sender;
- (void)stopActiveRecording:(id)sender;
- (void)playSelectedRecording:(id)sender;
- (void)revealSelectedRecording:(id)sender;
- (void)trashSelectedRecording:(id)sender;

- (void)undoAction:(id)sender;
- (void)redoAction:(id)sender;
- (void)showActivityWindow:(id)sender;
- (void)raisePlayer:(id)sender;

// Playback helpers used by UI, MPRIS and Desktop MCP
- (LWChannel *)playingChannel;
- (LWChannel *)selectedChannel;
- (LWRecording *)playingRecording;
- (NSString *)playingMovieName;
- (BOOL)canTogglePlayback;
- (BOOL)isMovieWindowVisible;
- (BOOL)isPlaybackConnecting;
- (BOOL)hasPendingChannelOpen;
- (BOOL)playChannel:(LWChannel *)channel;
- (BOOL)playChannelImmediate:(LWChannel *)channel;
- (BOOL)playRecording:(LWRecording *)recording;
- (BOOL)canGoNextChannel;
- (BOOL)canGoPreviousChannel;
- (void)pollTick:(NSTimer *)timer;
- (void)flushCheckpointSilently;
- (void)shutdownForTermination;
- (NSDictionary *)lumenMCPContext;
- (NSDictionary *)lumenMCPPerform:(NSString *)op arguments:(NSDictionary *)args;
@end
