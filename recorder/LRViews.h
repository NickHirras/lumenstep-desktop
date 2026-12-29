// SPDX-License-Identifier: GPL-2.0-or-later
// Lumen Recorder native AppKit + LumenKit views, click-to-scrub transcript list,
// purposeful lifetime integration, and Desktop MCP (`org.lumenstep.MCP`) controller.
#pragma once
#import <AppKit/AppKit.h>
#import "LRModels.h"
#import "../kit/LumenKit.h"
#import "../kit/LumenUtility.h"
#import "../kit/LumenBar.h"
#import "../kit/LumenSegments.h"
#import "../kit/LumenTransport.h"
#import "../kit/LumenRowList.h"
#import "../kit/LumenScroll.h"
#import "../kit/LumenLayout.h"
#import "../kit/LumenLifetime.h"
#import "../kit/LumenProgress.h"

@class LRRecorderController;

@interface LRRecorderWindow : LMDocumentWindow
@end

@interface LRRecordingListView : LMRowList {
    LRRecorderController *controller; // non-owning
    NSArray *items;
    NSString *highlightQuery;
}
- (void)setController:(LRRecorderController *)ctrl;
- (void)reloadWithRecordings:(NSArray *)list
                  selectedId:(NSString *)selectedId
                       query:(NSString *)query;
@end

@interface LRTranscriptListView : LMRowList {
    LRRecorderController *controller; // non-owning
    NSArray *segments;
    NSMutableArray *rowRects;
    NSString *activeSegmentId;
    NSString *highlightQuery;
    CGFloat cachedLayoutWidth;

    // Said in place of the words when there are none.
    LMBarButton *noticeButton;
    LMProgress *noticeProgress;
    NSRect noticeTextRect, noticeDetailRect;
}
- (void)setController:(LRRecorderController *)ctrl;
- (void)reloadWithSegments:(NSArray *)segs
           activeSegmentId:(NSString *)activeId
                     query:(NSString *)query
                  forWidth:(CGFloat)width;
- (void)setActiveSegmentId:(NSString *)activeId scrollVisible:(BOOL)scroll;
- (void)reloadNotice;
@end

@interface LRWaveformView : NSView {
    LRRecorderController *controller; // non-owning
    NSArray *peaks;
    double liveLevel;
    double progressFraction;
    double elapsedSeconds;
    double durationSeconds;
    BOOL recordingActive;
    BOOL recordingPaused;
    NSString *statusBadge;
    BOOL scrubbing;
}
- (void)setController:(LRRecorderController *)ctrl;
- (void)updateWithPeaks:(NSArray *)waveformPeaks
              liveLevel:(double)level
                elapsed:(double)elapsed
               duration:(double)duration
              recording:(BOOL)isRec
                 paused:(BOOL)isPaused
                  badge:(NSString *)badge;
@end

@interface LRRecorderController : NSObject <NSWindowDelegate, NSTextFieldDelegate,
                                            LRCaptureSessionDelegate, LRPlayerDelegate,
                                            LRTranscriptionDelegate, LMSplitButtonMenuProvider> {
    LRStore *store;
    LRCaptureSession *capture;
    LRPlayer *player;
    LMActivity *recordingActivity;
    LMActivity *notesActivity;
    NSMutableArray *transcriptions; // LRTranscription; the first one runs
    LMActivity *transcriptActivity;
    NSDictionary *backend;          // looked up now and then, not on every draw

    LRCaptureSource selectedSource;
    NSString *forwardRecordingId;
    NSString *selectedRecordingId;
    NSString *searchQuery;
    LMPane compactPage;
    BOOL compactLayout;
    BOOL headlessTestMode;

    LRRecorderWindow *mainWindow;
    NSView *rootSurface;

    // Sidebar views
    NSView *sidebarPane;
    LMBarField *searchField;
    LMBarButton *newRecordButton;
    LMScrollView *recordingScroll;
    LRRecordingListView *recordingListView;

    // Detail views
    NSView *detailPane;
    LMBarButton *backToListButton;
    LMSegments *sourceSegments;
    NSTextField *titleLabel;
    NSTextField *metaLabel;
    LMBarField *renameField;
    BOOL renamingTitle;

    LRWaveformView *waveformView;

    // Transport bar
    LMBarButton *recordButton;
    LMBarButton *stopRecordButton;
    LMTransportButton *playPauseButton;
    LMBarButton *skipBackButton;
    LMBarButton *skipForwardButton;
    LMPlaybackTime *playbackSlider;

    // 1-click actions bar
    LMBarButton *copyTranscriptButton;
    LMBarButton *openEditorButton;
    LMBarButton *exportMarkdownButton;
    LMSplitButton *notesButton;
    LMBarButton *summarizeAssistantButton;

    // Transcript pane
    LMScrollView *transcriptScroll;
    LRTranscriptListView *transcriptListView;

    // Non-shifting overlay toast
    NSView *toastOverlay;
    NSString *toastMessage;
    NSTimer *toastTimer;

    // Test / inspection state for last Assistant stage
    NSDictionary *lastAssistantStagePayload;
    NSString *lastEditorOpenedPath;
}

- (instancetype)initWithStore:(LRStore *)aStore headless:(BOOL)headless;
- (LRStore *)store;
- (LRCaptureSession *)capture;
- (LRPlayer *)player;
- (NSWindow *)mainWindow;
- (LRRecording *)selectedRecording;
- (NSString *)noticeText;
- (LRCaptureSource)selectedSource;
- (NSString *)searchQuery;
- (NSDictionary *)lastAssistantStagePayload;
- (NSString *)lastEditorOpenedPath;

- (void)showWindow;
- (void)layoutInterface;
- (void)reloadRecordingsAndPreserveSelection;
- (BOOL)selectRecording:(LRRecording *)rec moveToDetail:(BOOL)toDetail;
- (void)scrubToSegmentAtIndex:(NSUInteger)index autoPlay:(BOOL)autoPlay;
- (void)scrubToFraction:(double)fraction;
- (BOOL)handleWindowKeyEvent:(NSEvent *)event;

// Menu & button actions
- (void)showAbout:(id)sender;
- (void)focusSearch:(id)sender;
- (void)clearSearch:(id)sender;
- (void)navigateBackToList:(id)sender;
- (void)sourceSegmentChanged:(id)sender;
- (void)selectSourceMicrophone:(id)sender;
- (void)selectSourceSystemAudio:(id)sender;
- (void)selectSourceMeeting:(id)sender;

- (void)startOrToggleRecord:(id)sender;
- (void)setCaptureSource:(LRCaptureSource)source;
- (void)startNewRecording:(id)sender;
- (void)pauseOrResumeRecording:(id)sender;
- (void)stopRecording:(id)sender;

// Transcripts
- (void)makeTranscript:(id)sender;
- (void)cancelTranscript:(id)sender;
// What the transcript area says when there are no words: "text", and maybe
// "detail", "button" and, while words are being made, "percent" and "running".
- (NSDictionary *)transcriptNotice;
- (void)transcriptNoticeAction:(id)sender;

- (void)togglePlayPause:(id)sender;
- (void)stopPlayback:(id)sender;
- (void)skipBackward15:(id)sender;
- (void)skipForward15:(id)sender;
- (void)jumpToBeginning:(id)sender;
- (void)playbackTimeScrubbed:(id)sender;

- (void)beginRenameRecording:(id)sender;
- (void)deleteSelectedRecording:(id)sender;
- (void)copyTranscript:(id)sender;
- (void)copySelectedSegment:(id)sender;
- (void)openTranscriptInEditor:(id)sender;
- (void)exportMarkdown:(id)sender;
- (void)addToNotes:(id)sender;
- (void)addWithTranscriptToNotes:(id)sender;
- (void)keepOnDesktop:(id)sender;
- (void)summarizeInAssistant:(id)sender;
- (void)showHelp:(id)sender;

// CLI & Desktop Integration
- (void)applyCommandLineArguments:(NSArray *)args;
- (void)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options;
- (void)lumenActivateWithOptions:(NSDictionary *)options;
- (BOOL)prepareForSessionExit;

// Desktop MCP (`org.lumenstep.MCP`)
- (NSDictionary *)lumenMCPContext;
- (NSDictionary *)lumenMCPPerform:(NSString *)op arguments:(NSDictionary *)args;
@end
