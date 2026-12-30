// SPDX-License-Identifier: GPL-2.0-or-later
// Lumen Watch (IPTV) — HIG Views, Transport, Stage, Recordings, Source Sheet, and Main Controller.
#import "LWViews.h"
#import <GNUstepGUI/GSDisplayServer.h>
#import "../kit/LumenUtility.inc"
#import "../kit/LumenScroll.inc"
#import "../kit/LumenBar.inc"
#define LM_SIDEBAR_CUSTOM_MENU 1
#import "../kit/LumenSidebar.inc"
#import "../kit/LumenValue.inc"
#import "../kit/LumenTransport.inc"
#import "../kit/LumenSegments.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#import "../kit/LumenProgress.inc"
#import "../kit/LumenCheckpoint.inc"
#import "../kit/LumenField.inc"
#import "../kit/LumenFormats.h"
#import "../kit/LumenChoice.h"
#import "../kit/LumenSend.inc"
#include <math.h>
#include <stdlib.h>
#include <sys/stat.h>

NSString *const LWMoviePresentationDidChangeNotification = @"LWMoviePresentationDidChange";

static NSArray *LWVideoExtensions(void) {
    return [NSArray arrayWithObjects:@"mp4", @"mkv", @"webm", @"mov", @"qt", @"m4v", @"avi", @"ogv",
            @"mpeg", @"mpg", @"mpe", @"ts", @"m2ts", @"mts", @"wmv", @"flv", @"3gp", @"3g2", nil];
}

static NSString *LWMovieFileRevision(NSString *path) {
    struct stat info;
    if (stat([path fileSystemRepresentation], &info) != 0 || !S_ISREG(info.st_mode)) return nil;
    return [NSString stringWithFormat:@"%llu:%llu:%llu:%lld:%ld",
        (unsigned long long)info.st_dev, (unsigned long long)info.st_ino,
        (unsigned long long)info.st_size, (long long)info.st_mtim.tv_sec, info.st_mtim.tv_nsec];
}

static NSDictionary *LWWrappedText(CGFloat size, BOOL bold, NSColor *color, NSTextAlignment alignment) {
    NSMutableParagraphStyle *para = [[[NSMutableParagraphStyle alloc] init] autorelease];
    [para setLineBreakMode:NSLineBreakByWordWrapping];
    [para setAlignment:alignment];
    return [NSDictionary dictionaryWithObjectsAndKeys:LMFont(size, bold), NSFontAttributeName,
        color, NSForegroundColorAttributeName, para, NSParagraphStyleAttributeName, nil];
}

static NSColor *LWStageColor(CGFloat alpha) {
    return [NSColor colorWithCalibratedRed:0x0b/255.0 green:0x0e/255.0 blue:0x14/255.0 alpha:alpha];
}

static unsigned int LWChannelBadgeHex(NSUInteger index) {
    static const unsigned int palette[8] = {
        0x3b66e8, 0x0f766e, 0xb45309, 0xbe185d,
        0x6d28d9, 0x1d4ed8, 0x15803d, 0xc2410c
    };
    return palette[index % 8];
}

static void LWDrawChannelBadgeArt(NSRect rect, LWChannel *channel, CGFloat radius) {
    if (NSIsEmptyRect(rect)) return;
    unsigned int bgHex = LWChannelBadgeHex(channel ? [channel badgePaletteIndex] : 0);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius];
    [LMRawColor(bgHex) setFill];
    [path fill];

    NSString *mono = channel ? [channel monogram] : @"TV";
    if (![mono length]) mono = @"TV";
    CGFloat fontSize = MAX(10.0, floor(NSHeight(rect) * 0.40));
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(fontSize, YES), NSFontAttributeName,
        [NSColor whiteColor], NSForegroundColorAttributeName, nil];
    NSSize sz = [mono sizeWithAttributes:attrs];
    NSPoint pt = NSMakePoint(round(NSMidX(rect) - sz.width * 0.5),
                             round(NSMidY(rect) - sz.height * 0.5));
    [mono drawAtPoint:pt withAttributes:attrs];
}

#include "LWMediaSession.inc"
#include "LWGuideView.inc"

@interface LWFlippedView : NSView
@end
@implementation LWFlippedView
- (BOOL)isFlipped { return YES; }
@end

#include "LWDirectoryView.inc"

@class LWRootView;
@class LWNavListView;
@class LWChannelListView;
@class LWVideoStageView;
@class LWTransportBarView;
@class LWEPGScheduleCardView;
@class LWGuideSplitterView;
@class LWRecordingsContainerView;
@class LWRecordingsListView;
@class LWSourceSheetView;
@class LWToastView;
@class LWActivityView;

@interface LWWatchController (LWPrivate)
- (LWRootView *)rootView;
- (LWActivityView *)activityContentView;
- (void)layoutViews;
- (void)focusWorkingPane;
- (void)compactBackAction:(id)sender;
- (void)reloadAllData;
- (void)reloadChannelList;
- (void)updateHeaderTitle;
- (BOOL)hasLanguages;
- (void)findLanguages;
- (void)syncLanguageChoice;
- (NSString *)noChannelsInLanguage:(NSString *)where;
- (void)learnLanguageFromStream;
- (void)updateTransportAndEPG;
- (void)updateLifetimeActivities;
- (void)syncAppearance;
- (void)showToast:(NSString *)message;
- (void)checkpointSoon;
- (void)restoreCheckpointState;
- (void)startPlaybackServices;
- (BOOL)isFirstRun;
- (void)pollEvery:(NSTimeInterval)seconds;
- (BOOL)isPictureShown;
- (BOOL)isLoadingFirstChannels;
- (void)explainNoChannels:(NSString **)title hint:(NSString **)hint;
- (void)finishRecording:(LWRecording *)finished;
- (void)seedDefaultSourceIfNeeded;
- (void)rememberMoviePosition;
- (void)clearMoviePlayback;
- (void)presentMovieWindow;
- (void)leaveWatchFullScreen;
- (void)updateMoviePlayback;
- (void)setMoviePresentation:(BOOL)flag;
- (BOOL)openMoviePath:(NSString *)path;
- (void)updateRecordButton:(LMBarButton *)button palette:(LMPalette)p;
- (BOOL)canToggleRecording;
- (void)selectScopeKey:(NSString *)scopeKey fromSidebar:(BOOL)fromSidebar;
- (void)selectChannelId:(NSString *)channelId;
- (void)dismissSourceSheet:(id)sender;
- (void)revealTheatreControls;
- (void)updateTheatreControls;
- (BOOL)isChannelBadgeShown;
- (void)refreshSingleSource:(LWSource *)source;
- (void)removeSource:(LWSource *)source;
- (void)startRecordingChannel:(LWChannel *)channel programTitle:(NSString *)progTitle;
- (void)stopBackgroundWork:(id)sender;
- (void)drawLogoOrBadgeForChannel:(LWChannel *)ch inRect:(NSRect)rect radius:(CGFloat)radius;
@end

@interface NSWindow (LWFullScreenSupport)
- (void)toggleFullScreen:(id)sender;
@end

@interface GSDisplayServer (LWPipWindowSupport)
- (void)moveToplevel:(int)win;
- (void)showWindowMenu:(int)win atPoint:(NSPoint)point;
@end

@class LWPipIconButton;
@class LWPipContentView;
@class LWPipWindow;

// ---- Custom Flipped Container & Window ----

@interface LMWatchWindow : LMDocumentWindow
@end

@interface LWRootView : NSView {
@public
    LWWatchController *controller; // non-owning
    LMBarButton *sidebarBtn;
    LMBarButton *backBtn;
    LMSegments *modeSegments;
    LMBarField *searchField;
    LMLoadingIndicator *refreshSpinner;
    LMBarButton *refreshBtn;
    LMBarButton *directoryBtn;
    LMBarButton *addSourceBtn;
    LMBarButton *recordBtn;

    LMScrollView *navScroll;
    LWNavListView *navList;
    LMScrollView *channelScroll;
    LWChannelListView *channelList;
    LMChoice *languageChoice; // over the channels, or in the bar of the guide

    LWStarterCatalogView *starterView;
    LWVideoStageView *videoStage;
    LWTransportBarView *transportBar;
    LWEPGScheduleCardView *epgCard;
    LWGuideSplitterView *guideSplitter;

    LWGuideGridView *guideView;
    LWRecordingsContainerView *recordingsView;
    LWTransportBarView *miniTransportBar;

    LWSourceSheetView *sourceSheet;
    LWDirectorySheetView *directorySheet;
    LWToastView *toastView;

    NSRect toolbarRect;
    BOOL toolbarHidden;
    // Theatre and full screen: the controls lie over the picture and leave when nothing happens.
    BOOL theatreControlsVisible;
    BOOL theatreKeyboardControls;
    NSTimeInterval lastTheatreInteraction;
    NSMutableDictionary *logoCache;
}
@end

// ---- Navigation Sidebar List ----

@interface LWNavListView : LMRowList {
@public
    LWWatchController *controller; // non-owning
    NSMutableArray *rowTitles;
    NSMutableArray *rowCounts;
    NSUInteger firstSourceIndex;
    NSUInteger firstGroupIndex;
}
- (void)rebuildRows;
- (void)updateRecentCount:(NSUInteger)count;
@end

// ---- Channel List ----

@interface LWChannelListView : LMRowList {
@public
    LWWatchController *controller; // non-owning
    NSArray *channels;
}
- (void)reloadChannels:(NSArray *)list selectedId:(NSString *)selId;
- (void)sizeToRows;
- (void)updateSelectedChannelId:(NSString *)selId;
@end

// ---- Video Stage ----

@interface LWVideoStageView : NSView {
@public
    LWWatchController *controller; // non-owning
    BOOL movieSurface;
    CGFloat subtitleInset;
    LMLoadingIndicator *connectingSpinner;
    LMBarButton *watchLiveBtn;
    LMBarButton *retryBtn;
    LMBarButton *nextBtn;
    // The compositor shows the film under the window (LumenPicture.h): where, and of what size.
    BOOL pictureShown;
    NSRect pictureRect;
    int pictureWidth, pictureHeight;
}
- (void)syncControls;
- (NSRect)stageCardRect;
- (BOOL)showNextPicture;
- (void)hidePicture;
@end

// ---- Transport Bar ----

@interface LWTransportBarView : NSView {
@public
    LWWatchController *controller; // non-owning
    BOOL compactMini;
    BOOL movieTransport;
    LMTransportButton *prevBtn;
    LMTransportButton *playBtn;
    LMTransportButton *nextBtn;
    LMPlaybackTime *timeSlider;
    NSTextField *clockLabel;
    LMBarButton *muteBtn;
    LMLevelSlider *volSlider;
    BOOL laidOutSeekable;
    LMBarButton *audioBtn;
    LMBarButton *ccBtn;
    LMBarButton *castBtn;
    LMBarButton *recordBtn;
    LMBarButton *theatreBtn;
    LWPipIconButton *pipBtn;
    LMBarButton *fullScreenBtn;
    LMBarButton *showWatchBtn;
}
- (id)initWithFrame:(NSRect)frame controller:(LWWatchController *)ctrl mini:(BOOL)isMini movie:(BOOL)isMovie;
- (void)refreshState;
- (void)syncClockAndSliderOnly;
// Someone points at a control, holds one, has a menu of one open or, coming by keyboard, has one focused.
- (BOOL)isInUseByKeyboard:(BOOL)keyboard;
@end

// ---- Picture-in-Picture Icon Button & Floating Window ----

@interface LWPipIconButton : LMBarButton {
@public
    BOOL returning;
}
- (void)setReturning:(BOOL)flag;
@end

@interface LWPipWindow : LMWindow {
@public
    LWWatchController *controller; // non-owning
}
@end

@interface LWPipContentView : NSView {
@public
    LWWatchController *controller; // non-owning
    LMTransportButton *playBtn;
    LMBarButton *muteBtn;
    LWPipIconButton *returnBtn;
    LMBarButton *closeBtn;
    NSTextField *titleLabel;
    NSPoint dragStart;
    BOOL draggingWindow;
}
- (id)initWithFrame:(NSRect)frame controller:(LWWatchController *)ctrl;
- (void)refreshState;
- (void)layoutControls;
@end

// ---- Now & Next EPG Schedule Card ----

@interface LWEPGScheduleCardView : NSView {
@public
    LWWatchController *controller; // non-owning
    LMProgress *programProgress;
    LMBarButton *watchSelectedBtn;
    LMBarButton *backToPlayingBtn;
}
- (void)layoutSubviews;
- (void)refreshState;
@end

// ---- Adjustable Horizontal Split Divider for Guide Mode ----

@interface LWGuideSplitterView : NSView {
@public
    LWWatchController *controller; // non-owning
    BOOL dragging;
    BOOL hovering;
    NSTrackingRectTag trackingTag;
    CGFloat dragStartRootY;
    CGFloat dragStartGuideH;
    CGFloat dragDetailH;
}
- (id)initWithFrame:(NSRect)frame controller:(LWWatchController *)ctrl;
@end

// ---- Recordings View ----

@interface LWRecordingsListView : LMRowList {
@public
    LWWatchController *controller; // non-owning
    NSArray *recordings;
}
- (void)reloadRecordings:(NSArray *)list selectedId:(NSString *)selId;
- (LWRecording *)selectedRecording;
@end

@interface LWRecordingsContainerView : NSView {
@public
    LWWatchController *controller; // non-owning
    NSTextField *summaryLabel;
    LMBarButton *playBtn;
    LMBarButton *stopBtn;
    LMBarButton *revealBtn;
    LMBarButton *trashBtn;
    LMScrollView *scrollView;
    LWRecordingsListView *listView;
}
- (void)reloadData;
- (void)refreshTheme;
@end

// ---- In-Window Add Source Sheet ----

@interface LWSourceSheetView : NSView <NSTextFieldDelegate> {
@public
    LWWatchController *controller; // non-owning
    LWSource *editingSource;
    NSView *panel;
    NSTextField *headingLabel;
    NSTextField *nameLabel;
    LMLabeledField *nameField;
    NSTextField *m3uLabel;
    LMLabeledField *m3uField;
    LMBarButton *m3uBrowseBtn;
    NSTextField *epgLabel;
    LMLabeledField *epgField;
    LMBarButton *epgBrowseBtn;
    NSTextField *errorLabel;
    LMBarButton *directorySwitchBtn;
    LMBarButton *removeBtn;
    LMBarButton *cancelBtn;
    LMBarButton *submitBtn;
    NSResponder *previousResponder;
}
- (void)configureForAdd;
- (void)configureForEditSource:(LWSource *)source;
- (void)resetFields;
- (void)focusFirstField;
- (void)syncTheme;
- (void)submitAction:(id)sender;
- (void)cancelAction:(id)sender;
@end

// ---- Non-Shifting Overlay Toast ----

@interface LWToastView : NSView {
@public
    NSString *message;
    BOOL hovering;
    NSTrackingRectTag trackingTag;
    NSTimer *dismissTimer;
}
- (void)showMessage:(NSString *)text;
- (CGFloat)heightForWidth:(CGFloat)width;
- (void)hideNow;
@end

// ---- Background Activity Window View ----

@interface LWActivityView : NSView {
@public
    LWWatchController *controller; // non-owning
    NSTextField *titleLabel;
    NSTextField *detailLabel;
    LMBarButton *openBtn;
    LMBarButton *stopBtn;
}
- (void)refresh;
@end

// =====================================================================
// Implementations
// =====================================================================

@implementation LMWatchWindow
- (void)sendEvent:(NSEvent *)event {
    LWWatchController *c = (LWWatchController *)[self delegate];
    LWRootView *root = [c rootView];
    BOOL sheetOpen = (root && ((root->sourceSheet && ![root->sourceSheet isHidden]) ||
                               (root->directorySheet && ![root->directorySheet isHidden]))) ||
                     LMWindowHasActiveSheet(self);
    BOOL fullStage = c && root && (c->theatreMode || c->fullScreenMode);
    if (fullStage && ([event type] == NSMouseMoved || [event type] == NSLeftMouseDown)) {
        root->theatreKeyboardControls = NO;
        [c revealTheatreControls];
    }
    if ([event type] == NSKeyDown && ![self attachedSheet] && ![NSApp modalWindow]) {
        NSString *chars = [event charactersIgnoringModifiers];
        unichar k = [chars length] ? [chars characterAtIndex:0] : 0;
        NSUInteger mods = [event modifierFlags];
        BOOL inText = [[self firstResponder] isKindOfClass:[NSText class]];

        // An open list of languages takes every key: F goes to French, Escape closes it.
        if (root && [root->languageChoice accessibilityExpanded]) {
            [super sendEvent:event];
            return;
        }

        if (root && root->sourceSheet && ![root->sourceSheet isHidden]) {
            if (k == 27) {
                [c dismissSourceSheet:self];
                return;
            }
            if ((k == '\r' || k == '\003') && ![[self firstResponder] isKindOfClass:[NSButton class]]) {
                [root->sourceSheet submitAction:self];
                return;
            }
            [super sendEvent:event];
            return;
        }

        if (root && root->directorySheet && ![root->directorySheet isHidden]) {
            if (k == 27) {
                [c dismissDirectorySheet:self];
                return;
            }
            if ((k == '\r' || k == '\003') &&
                ![[self firstResponder] isKindOfClass:[NSButton class]] &&
                [self firstResponder] != root->directorySheet->listView) {
                [c dismissDirectorySheet:self];
                return;
            }
            [super sendEvent:event];
            return;
        }

        if (!inText && !sheetOpen && root && ![root->backBtn isHidden] &&
            [root->channelScroll isHidden] && [root->navScroll isHidden] &&
            k == NSLeftArrowFunctionKey && (mods & NSAlternateKeyMask)) {
            [c compactBackAction:self];
            return;
        }
        if (k == 27) {
            if (c->theatreMode || c->fullScreenMode) {
                if (c->fullScreenMode) [c toggleFullScreen:self];
                else [c toggleTheatreMode:self];
                return;
            }
            if (root && ([[root->searchField stringValue] length] > 0 || [root->searchField currentEditor])) {
                [c clearSearch:self];
                return;
            }
            if (c && [c playingChannel] && c->selectedChannelId &&
                ![c->selectedChannelId isEqualToString:[[c playingChannel] channelId]]) {
                [c returnToPlayingChannel:self];
                return;
            }
        }
        if ((mods & (NSCommandKeyMask | NSControlKeyMask)) &&
            [[chars lowercaseString] isEqualToString:@"z"] && !inText) {
            if (mods & NSShiftKeyMask) [c redoAction:self];
            else [c undoAction:self];
            return;
        }
        if ((mods & (NSCommandKeyMask | NSControlKeyMask)) &&
            [[chars lowercaseString] isEqualToString:@"w"]) {
            [self performClose:self];
            return;
        }
        if ((mods & (NSCommandKeyMask | NSControlKeyMask)) && !inText) {
            if (k == '{' || ((mods & NSShiftKeyMask) && k == '[')) {
                [c shrinkGuideSplit:self];
                return;
            }
            if (k == '}' || ((mods & NSShiftKeyMask) && k == ']')) {
                [c expandGuideSplit:self];
                return;
            }
        }
        if (k == ' ' && !inText &&
            ![[self firstResponder] isKindOfClass:[NSButton class]] &&
            ![[self firstResponder] isKindOfClass:[LMValueSlider class]]) {
            if (![event isARepeat]) [c togglePlayPause:self];
            return;
        }
        if (!inText && !(mods & (NSCommandKeyMask | NSControlKeyMask | NSAlternateKeyMask)) && ![event isARepeat]) {
            if (k == 'c' || k == 'C') {
                NSArray *subs = [c->engine subtitleTracks];
                if ([subs count] > 0) {
                    NSInteger cur = [c->engine currentSubtitleTrack];
                    NSInteger next = (cur + 1 >= (NSInteger)[subs count]) ? -1 : (cur + 1);
                    [c->engine selectSubtitleTrack:next];
                    [c updateTransportAndEPG];
                }
                return;
            }
            if (k == 'f' || k == 'F') {
                [c toggleTheatreMode:self];
                return;
            }
        }
        if (k == '\t' || k == NSBackTabCharacter) {
            if (fullStage && !sheetOpen) {
                BOOL hidden = !root->theatreControlsVisible;
                root->theatreKeyboardControls = YES;
                [c revealTheatreControls];
                if (hidden) {
                    [self makeFirstResponder:root->transportBar->playBtn];
                    return;
                }
            }
            if ((mods & NSShiftKeyMask) || k == NSBackTabCharacter) [self selectPreviousKeyView:nil];
            else [self selectNextKeyView:nil];
            return;
        }
    }
    [super sendEvent:event];
}

- (void)resignKeyWindow {
    LWWatchController *c = (LWWatchController *)[self delegate];
    LWRootView *root = [c rootView];
    if (root && root->transportBar) [root->transportBar->timeSlider cancelTrackingTime];
    if (root && root->miniTransportBar) [root->miniTransportBar->timeSlider cancelTrackingTime];
    [super resignKeyWindow];
}
@end

@implementation LWRootView
- (BOOL)isFlipped { return YES; }

- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        logoCache = [[NSMutableDictionary alloc] init];
    }
    return self;
}

- (void)dealloc {
    [logoCache release];
    [super dealloc];
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [super resizeSubviewsWithOldSize:oldSize];
    [controller layoutViews];
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    [LMRawColor(p.windowBg) setFill];
    NSRectFill(b);

    if (!toolbarHidden && !NSIsEmptyRect(toolbarRect)) {
        [LMRawColor(p.headerBg) setFill];
        NSRectFill(toolbarRect);
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(NSMinX(toolbarRect), NSMaxY(toolbarRect) - 1.0, NSWidth(toolbarRect), 1.0));
    }
}
@end

@implementation LWNavListView
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        rowTitles = [[NSMutableArray alloc] init];
        rowCounts = [[NSMutableArray alloc] init];
        firstSourceIndex = NSNotFound;
        firstGroupIndex = NSNotFound;
        [self setTracksHoveredRow:YES];
    }
    return self;
}

- (void)dealloc {
    [rowTitles release];
    [rowCounts release];
    [super dealloc];
}

- (NSString *)accessibilityLabel { return @"Watch Navigation"; }

- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [rowTitles count]) return nil;
    return [NSString stringWithFormat:@"%@, %@ items",
        [rowTitles objectAtIndex:i], [rowCounts objectAtIndex:i]];
}

- (void)rebuildRows {
    if (!controller) return;
    LWLibrary *lib = controller->library;
    NSMutableArray *keys = [NSMutableArray array];
    [rowTitles removeAllObjects];
    [rowCounts removeAllObjects];

    [keys addObject:@"scope:all"];
    [rowTitles addObject:@"All Channels"];
    [rowCounts addObject:[NSNumber numberWithUnsignedInteger:[[lib allChannels] count]]];

    [keys addObject:@"scope:favorites"];
    [rowTitles addObject:@"Favorites"];
    [rowCounts addObject:[NSNumber numberWithUnsignedInteger:[[lib favoriteIds] count]]];

    [keys addObject:@"scope:recent"];
    [rowTitles addObject:@"Recent"];
    [rowCounts addObject:[NSNumber numberWithUnsignedInteger:[[lib recentIds] count]]];

    [keys addObject:@"scope:recordings"];
    [rowTitles addObject:@"Recordings"];
    [rowCounts addObject:[NSNumber numberWithUnsignedInteger:[[lib recordings] count]]];

    NSArray *srcs = [lib sources];
    firstSourceIndex = [srcs count] ? [keys count] : NSNotFound;
    for (LWSource *src in srcs) {
        [keys addObject:[NSString stringWithFormat:@"source:%@", [src sourceId]]];
        [rowTitles addObject:[src name] ?: @"My Channels"];
        [rowCounts addObject:[NSNumber numberWithUnsignedInteger:[src channelCount]]];
    }

    NSArray *groups = [lib groupTitles];
    NSDictionary *gCounts = [lib groupCounts];
    firstGroupIndex = [groups count] ? [keys count] : NSNotFound;
    for (NSString *grp in groups) {
        [keys addObject:[NSString stringWithFormat:@"group:%@", grp]];
        [rowTitles addObject:grp];
        NSNumber *cnt = [gCounts objectForKey:grp];
        [rowCounts addObject:(cnt ?: [NSNumber numberWithUnsignedInteger:0])];
    }

    NSString *selKey = nil;
    if (controller->workingMode == LWModeRecordings) {
        selKey = @"scope:recordings";
    } else if ([controller->selectedScope hasPrefix:@"source:"] ||
               [controller->selectedScope hasPrefix:@"group:"]) {
        selKey = controller->selectedScope;
    } else {
        selKey = [NSString stringWithFormat:@"scope:%@", controller->selectedScope ?: @"all"];
    }
    if (![keys containsObject:selKey]) selKey = @"scope:all";

    CGFloat totalH = LMSpace2;
    for (NSUInteger i = 0; i < [keys count]; i++) {
        if (i == firstSourceIndex || i == firstGroupIndex) totalH += 26.0;
        totalH += LMSizeRow;
    }
    totalH += LMSpace3;
    NSSize parentSz = [[self superview] bounds].size;
    [self setFrameSize:NSMakeSize(MAX(100.0, parentSz.width), MAX(parentSz.height, totalH))];
    [self publishRows:keys selected:selKey];
}

- (void)updateRecentCount:(NSUInteger)count {
    NSArray *keys = [rowSelection keys];
    if ([keys count] > 2 && [[keys objectAtIndex:2] isEqualToString:@"scope:recent"] && [rowCounts count] > 2) {
        NSNumber *cur = [rowCounts objectAtIndex:2];
        if ([cur unsignedIntegerValue] != count) {
            [rowCounts replaceObjectAtIndex:2 withObject:[NSNumber numberWithUnsignedInteger:count]];
            [self setNeedsDisplay:YES];
        }
    }
}

- (NSRect)rectForRow:(NSUInteger)i {
    NSUInteger count = [[rowSelection keys] count];
    if (i >= count) return NSZeroRect;
    CGFloat y = LMSpace2;
    for (NSUInteger idx = 0; idx <= i; idx++) {
        if (idx == firstSourceIndex || idx == firstGroupIndex) y += 26.0;
        if (idx == i) {
            return NSMakeRect(LMSpace2, y, MAX(1.0, NSWidth([self bounds]) - 2.0 * LMSpace2), LMSizeRow);
        }
        y += LMSizeRow;
    }
    return NSZeroRect;
}

- (BOOL)selectRow:(NSUInteger)i {
    NSArray *keys = [rowSelection keys];
    if (i == NSNotFound || i >= [keys count]) return NO;
    NSString *key = [keys objectAtIndex:i];
    // In a stack, arrows browse categories and Return opens the chosen one.
    if (controller->compactPane == LMNavigation) {
        [self publishRows:keys selected:key];
        return YES;
    }
    return [self activateRow:i];
}

- (BOOL)activateRow:(NSUInteger)i {
    NSArray *keys = [rowSelection keys];
    if (i >= [keys count]) return NO;
    [controller selectScopeKey:[keys objectAtIndex:i] fromSidebar:YES];
    return YES;
}

- (void)lmUpdateHoverFromEvent:(NSEvent *)event {
    [super lmUpdateHoverFromEvent:event];
    NSArray *keys = [rowSelection keys];
    if (lmHoverRow != NSNotFound && lmHoverRow < [rowTitles count] && lmHoverRow < [keys count]) {
        NSString *key = [keys objectAtIndex:lmHoverRow];
        NSString *title = [rowTitles objectAtIndex:lmHoverRow];
        if ([key hasPrefix:@"source:"]) {
            LWSource *src = [controller->library sourceForId:[key substringFromIndex:7]];
            NSString *loc = [src m3uLocation] ?: @"";
            [self setToolTip:[NSString stringWithFormat:@"%@\n%@\nDouble-click or right-click to rename, edit or remove",
                title, loc]];
        } else {
            [self setToolTip:title];
        }
    } else {
        [self setToolTip:nil];
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSArray *keys = [rowSelection keys];
    NSUInteger count = [keys count];
    for (NSUInteger i = 0; i < count; i++) {
        if (NSPointInRect(p, [self rectForRow:i])) {
            [self lumenAccessibilityFocusAtIndex:i];
            [self activateRow:i];
            if ([event clickCount] == 2) {
                NSString *key = [keys objectAtIndex:i];
                if ([key hasPrefix:@"source:"]) {
                    LWSource *src = [controller->library sourceForId:[key substringFromIndex:7]];
                    if (src) [controller showEditSourceSheet:src];
                }
            }
            return;
        }
    }
}

- (NSMenu *)contextMenuAtEvent:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSArray *keys = [rowSelection keys];
    for (NSUInteger i = 0; i < [keys count]; i++) {
        if (!NSPointInRect(p, [self rectForRow:i])) continue;
        NSString *key = [keys objectAtIndex:i];
        if (![key hasPrefix:@"source:"]) return nil;
        [rowSelection contextIndex:i];
        [self setNeedsDisplay:YES];
        NSString *srcId = [key substringFromIndex:7];
        LWSource *src = [controller->library sourceForId:srcId];
        if (!src) return nil;
        NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Channel List"] autorelease];
        NSMenuItem *edit = [menu addItemWithTitle:@"Edit…" action:@selector(menuEditSource:) keyEquivalent:@""];
        [edit setTarget:self];
        [edit setRepresentedObject:src];
        NSMenuItem *ref = [menu addItemWithTitle:@"Refresh" action:@selector(menuRefreshSource:) keyEquivalent:@""];
        [ref setTarget:self];
        [ref setRepresentedObject:src];
        NSMenuItem *cpy = [menu addItemWithTitle:@"Copy Link" action:@selector(menuCopySourceURL:) keyEquivalent:@""];
        [cpy setTarget:self];
        [cpy setRepresentedObject:src];
        [menu addItem:[NSMenuItem separatorItem]];
        NSMenuItem *rem = [menu addItemWithTitle:@"Remove" action:@selector(menuRemoveSource:) keyEquivalent:@""];
        [rem setTarget:self];
        [rem setRepresentedObject:src];
        return menu;
    }
    return nil;
}

- (NSMenu *)menuForEvent:(NSEvent *)event { return [self contextMenuAtEvent:event]; }
- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event { return [self contextMenuAtEvent:event]; }
- (NSRect)lumenContextMenuAnchor {
    NSUInteger idx = [[rowSelection indexes] firstIndex];
    return idx != NSNotFound ? NSIntersectionRect([self visibleRect], [self rectForRow:idx]) : [self visibleRect];
}

- (void)menuEditSource:(NSMenuItem *)item {
    LWSource *src = [item representedObject];
    if (src) [controller showEditSourceSheet:src];
}

- (void)menuCopySourceURL:(NSMenuItem *)item {
    LWSource *src = [item representedObject];
    if (src && [[src m3uLocation] length]) {
        LMCopyPlainText([src m3uLocation], self, [self lumenContextMenuAnchor]);
        [controller showToast:@"Link copied"];
    }
}

- (void)menuRefreshSource:(NSMenuItem *)item {
    LWSource *src = [item representedObject];
    if (src) [controller refreshSingleSource:src];
}

- (void)menuRemoveSource:(NSMenuItem *)item {
    LWSource *src = [item representedObject];
    if (src) [controller removeSource:src];
}

- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.sidebarBg) setFill];
    NSRectFill(dirty);

    NSArray *keys = [rowSelection keys];
    if (firstSourceIndex != NSNotFound && firstSourceIndex < [keys count]) {
        NSRect r = [self rectForRow:firstSourceIndex];
        LMDrawLabel(@"My Channel Lists", NSMakeRect(LMSpace3, NSMinY(r) - 21.0, NSWidth([self bounds]) - 24.0, 18.0),
            LMFont(LMTypeCaptionSize, YES), LMRawColor(p.mutedStrong));
    }
    if (firstGroupIndex != NSNotFound && firstGroupIndex < [keys count]) {
        NSRect r = [self rectForRow:firstGroupIndex];
        LMDrawLabel(@"Categories", NSMakeRect(LMSpace3, NSMinY(r) - 21.0, NSWidth([self bounds]) - 24.0, 18.0),
            LMFont(LMTypeCaptionSize, YES), LMRawColor(p.mutedStrong));
    }

    BOOL rtl = LMViewIsRTL(self);
    for (NSUInteger i = 0; i < [keys count]; i++) {
        NSRect r = [self rectForRow:i];
        if (!NSIntersectsRect(dirty, r)) continue;
        [self drawSelectionForRow:i inRect:r];

        BOOL selected = [[rowSelection indexes] containsIndex:i];
        NSString *key = [keys objectAtIndex:i];
        NSString *title = [rowTitles objectAtIndex:i];
        NSUInteger countVal = [[rowCounts objectAtIndex:i] unsignedIntegerValue];
        NSString *countStr = [NSString stringWithFormat:@"%lu", (unsigned long)countVal];

        CGFloat x = NSMinX(r) + LMSpace2 + 2.0;
        CGFloat cy = NSMidY(r);
        NSRect iconRect = NSMakeRect(x, cy - 8.0, 16.0, 16.0);
        unsigned int inkHex = selected ? p.accentText : p.ink;
        unsigned int iconHex = selected ? p.accentText : p.mutedStrong;

        if ([key isEqualToString:@"scope:favorites"]) {
            LMDrawStar(iconRect, YES, p, selected ? p.accentSoft : p.sidebarBg);
        } else if ([key isEqualToString:@"scope:recent"]) {
            LMDrawIcon(LMIconPlay, iconRect, LMRawColor(iconHex), rtl);
        } else if ([key isEqualToString:@"scope:recordings"]) {
            LMDrawIcon(LMIconVideo, iconRect, LMRawColor(iconHex), rtl);
        } else if ([key hasPrefix:@"source:"]) {
            LMDrawIcon(LMIconList, iconRect, LMRawColor(iconHex), rtl);
        } else if ([key hasPrefix:@"group:"]) {
            LMDrawIcon(LMIconFolder, iconRect, LMRawColor(iconHex), rtl);
        } else {
            LMDrawIcon(LMIconGrid, iconRect, LMRawColor(iconHex), rtl);
        }

        CGFloat countW = 34.0;
        CGFloat textX = x + 22.0;
        CGFloat textW = MAX(20.0, NSMaxX(r) - LMSpace2 - countW - textX);
        LMDrawLabel(title, NSMakeRect(textX, cy - 9.0, textW, 18.0),
            LMFont(LMTypeLabelSize, selected), LMRawColor(inkHex));

        NSDictionary *cAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(LMTypeCaptionSize, NO), NSFontAttributeName,
            LMRawColor(selected ? p.accentText : p.muted), NSForegroundColorAttributeName, nil];
        NSSize cSz = [countStr sizeWithAttributes:cAttrs];
        [countStr drawAtPoint:NSMakePoint(NSMaxX(r) - LMSpace2 - ceil(cSz.width), round(cy - cSz.height * 0.5))
               withAttributes:cAttrs];
    }
}
@end

// =====================================================================

static const CGFloat kLWChannelRowHeight = 52.0;

@implementation LWChannelListView
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        channels = [[NSArray alloc] init];
        [self setTracksHoveredRow:YES];
    }
    return self;
}

- (void)dealloc {
    [channels release];
    [super dealloc];
}

- (NSString *)accessibilityLabel { return @"Channels"; }

- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [channels count]) return nil;
    LWChannel *ch = [channels objectAtIndex:i];
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    LWProgram *prog = [controller->library currentProgramForChannel:ch at:now];
    BOOL fav = [controller->library isFavoriteChannelId:[ch channelId]];
    BOOL playing = [[controller playingChannel] isEqual:ch] && [controller->engine isPlaying];
    return [NSString stringWithFormat:@"%@, %@%@%@",
        LWChannelAndLanguage(ch),
        [prog title] ?: ([ch groupTitle] ?: @"Live"),
        fav ? @", Favorite" : @"",
        playing ? @", Playing" : @""];
}

- (void)reloadChannels:(NSArray *)list selectedId:(NSString *)selId {
    [channels release];
    channels = [(list ?: [NSArray array]) copy];
    NSMutableArray *keys = [NSMutableArray arrayWithCapacity:[channels count]];
    for (LWChannel *ch in channels) {
        [keys addObject:[ch channelId] ?: @""];
    }
    [self sizeToRows];
    [self publishRows:keys selected:selId];
}

- (void)sizeToRows {
    CGFloat totalH = LMSpace2 + [channels count] * kLWChannelRowHeight + LMSpace2;
    NSSize parentSz = [[self superview] bounds].size;
    [self setFrameSize:NSMakeSize(MAX(120.0, parentSz.width), MAX(parentSz.height, totalH))];
}

- (void)updateSelectedChannelId:(NSString *)selId {
    NSArray *keys = [rowSelection keys];
    NSUInteger i = (selId && [keys count]) ? [keys indexOfObject:selId] : NSNotFound;
    if ([[rowSelection indexes] firstIndex] != i) {
        [rowSelection setIndexes:(i == NSNotFound ? [NSIndexSet indexSet] : [NSIndexSet indexSetWithIndex:i])];
        if (i != NSNotFound) {
            [rowSelection focusIndex:i];
            if (![self isHiddenOrHasHiddenAncestor]) {
                [self scrollRectToVisible:[self rectForRow:i]];
            }
        } else {
            markReady = NO;
        }
        LMAccessibilityCollectionDidChange(self);
    }
    [self setNeedsDisplay:YES];
}

- (NSRect)rectForRow:(NSUInteger)i {
    if (i >= [channels count]) return NSZeroRect;
    return NSMakeRect(LMSpace2, LMSpace2 + i * kLWChannelRowHeight,
                      MAX(1.0, NSWidth([self bounds]) - 2.0 * LMSpace2), kLWChannelRowHeight);
}

- (NSInteger)rowIndexAtPoint:(NSPoint)p {
    NSUInteger count = [channels count];
    if (!count || p.y < LMSpace2) return NSNotFound;
    NSInteger idx = (NSInteger)floor((p.y - LMSpace2) / kLWChannelRowHeight);
    if (idx < 0 || (NSUInteger)idx >= count) return NSNotFound;
    if (!NSPointInRect(p, [self rectForRow:(NSUInteger)idx])) return NSNotFound;
    return idx;
}

- (NSRect)starRectForRowRect:(NSRect)r {
    return NSMakeRect(NSMaxX(r) - 34.0, NSMinY(r) + (NSHeight(r) - 28.0) * 0.5, 28.0, 28.0);
}

- (NSRect)tuneRectForRowRect:(NSRect)r {
    return NSMakeRect(NSMaxX(r) - 64.0, NSMinY(r) + (NSHeight(r) - 26.0) * 0.5, 26.0, 26.0);
}

- (void)lmUpdateHoverFromEvent:(NSEvent *)event {
    if (!lmTracksHover) return;
    LWRootView *root = [controller rootView];
    BOOL sheetOpen = (root && ((root->sourceSheet && ![root->sourceSheet isHidden]) ||
                               (root->directorySheet && ![root->directorySheet isHidden])));
    if (![[self window] isKeyWindow] || sheetOpen || LMWindowHasActiveSheet([self window]) ||
        !LMViewAcceptsPointerAtWindowPoint(self, [event locationInWindow])) {
        if (lmHoverRow != NSNotFound) {
            NSUInteger prev = lmHoverRow;
            lmHoverRow = NSNotFound;
            LMSpringTargetSpec(&lmHoverWash, 0, LMMotionNow(), LMSpringEffectsFast, LMReducedMotion());
            [self setNeedsDisplayInRect:NSInsetRect([self rectForRow:prev], -2.0, -2.0)];
        }
        return;
    }
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger idx = [self rowIndexAtPoint:p];
    NSUInteger found = (idx >= 0 && (NSUInteger)idx < [channels count]) ? (NSUInteger)idx : NSNotFound;
    if (found != lmHoverRow) {
        NSUInteger prev = lmHoverRow;
        lmHoverRow = found;
        LMSpringTargetSpec(&lmHoverWash, found == NSNotFound ? 0 : LMOpacityHover,
                           LMMotionNow(), LMSpringEffectsFast, LMReducedMotion());
        if (prev != NSNotFound) [self setNeedsDisplayInRect:NSInsetRect([self rectForRow:prev], -2.0, -2.0)];
        if (found != NSNotFound) [self setNeedsDisplayInRect:NSInsetRect([self rectForRow:found], -2.0, -2.0)];
    }
}

- (BOOL)selectRow:(NSUInteger)i {
    if (i == NSNotFound) {
        [self publishRows:[rowSelection keys] selected:nil];
        [controller selectChannelId:nil];
        return YES;
    }
    if (i >= [channels count]) return NO;
    LWChannel *ch = [channels objectAtIndex:i];
    [self publishRows:[rowSelection keys] selected:[ch channelId]];
    [controller selectChannelId:[ch channelId]];
    return YES;
}

- (BOOL)activateRow:(NSUInteger)i {
    if (![self selectRow:i]) return NO;
    LWChannel *ch = [channels objectAtIndex:i];
    [controller playChannel:ch];
    return YES;
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger hit = [self rowIndexAtPoint:p];
    if (hit < 0 || (NSUInteger)hit >= [channels count]) return;
    NSUInteger i = (NSUInteger)hit;
    NSRect r = [self rectForRow:i];
    LWChannel *ch = [channels objectAtIndex:i];
    if (NSPointInRect(p, [self starRectForRowRect:r])) {
        [controller->library toggleFavoriteForChannelId:[ch channelId]];
        [controller reloadAllData];
        [controller checkpointSoon];
        return;
    }
    LWChannel *playingCh = [controller playingChannel];
    BOOL isPlaying = playingCh && [[playingCh channelId] isEqualToString:[ch channelId]] &&
                     ([controller->engine isPlaying] || [controller isPlaybackConnecting] || [controller->engine isPaused]);
    BOOL selected = [[rowSelection indexes] containsIndex:i];
    if (!isPlaying && (selected || i == lmHoverRow) && NSPointInRect(p, [self tuneRectForRowRect:r])) {
        [self lumenAccessibilityFocusAtIndex:i];
        [self activateRow:i];
        return;
    }
    [self lumenAccessibilityFocusAtIndex:i];
    if ([event clickCount] == 2) [self activateRow:i];
    else [self selectRow:i];
}

- (NSMenu *)contextMenuAtEvent:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSInteger hit = [self rowIndexAtPoint:p];
    if (hit < 0 || (NSUInteger)hit >= [channels count]) return nil;
    NSUInteger i = (NSUInteger)hit;
    [rowSelection contextIndex:i];
    LWChannel *ch = [channels objectAtIndex:i];
    [controller selectChannelId:[ch channelId]];
    [self setNeedsDisplayInRect:NSInsetRect([self rectForRow:i], -2.0, -2.0)];
    return [controller contextMenuForChannel:ch];
}

- (NSMenu *)menuForEvent:(NSEvent *)event { return [self contextMenuAtEvent:event]; }
- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event { return [self contextMenuAtEvent:event]; }
- (NSRect)lumenContextMenuAnchor {
    NSUInteger idx = [[rowSelection indexes] firstIndex];
    return idx != NSNotFound ? NSIntersectionRect([self visibleRect], [self rectForRow:idx]) : [self visibleRect];
}

- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.canvas) setFill];
    NSRectFill(dirty);

    if (![channels count]) {
        NSString *title = nil, *hint = nil;
        [controller explainNoChannels:&title hint:&hint];
        NSRect r = NSInsetRect([self visibleRect], LMSpace4, LMSpace4);
        LMDrawLabel(title, NSMakeRect(NSMinX(r), NSMinY(r), NSWidth(r), 22.0),
            LMFont(LMTypeBodySize, YES), LMRawColor(p.ink));
        [hint drawInRect:NSMakeRect(NSMinX(r), NSMinY(r) + 26.0, MAX(40.0, NSWidth(r)), 120.0)
            withAttributes:LWWrappedText(LMTypeLabelSize, NO, LMRawColor(p.mutedStrong), NSLeftTextAlignment)];
        return;
    }

    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    LWChannel *playingCh = [controller playingChannel];
    BOOL engineActive = ([controller->engine isPlaying] || [controller isPlaybackConnecting] || [controller->engine isPaused]);
    BOOL rtl = LMViewIsRTL(self);

    NSInteger firstRow = MAX(0, (NSInteger)floor((NSMinY(dirty) - LMSpace2) / kLWChannelRowHeight));
    NSInteger lastRow = MIN((NSInteger)[channels count] - 1, (NSInteger)ceil((NSMaxY(dirty) - LMSpace2) / kLWChannelRowHeight));

    for (NSInteger rIdx = firstRow; rIdx <= lastRow; rIdx++) {
        NSUInteger i = (NSUInteger)rIdx;
        NSRect r = [self rectForRow:i];
        if (!NSIntersectsRect(dirty, r)) continue;

        [self drawSelectionForRow:i inRect:NSInsetRect(r, 0.0, 1.0)];
        LWChannel *ch = [channels objectAtIndex:i];
        BOOL selected = [[rowSelection indexes] containsIndex:i];
        BOOL isPlaying = engineActive && playingCh && [[playingCh channelId] isEqualToString:[ch channelId]];
        BOOL isFav = [controller->library isFavoriteChannelId:[ch channelId]];
        BOOL showInlineTune = !isPlaying && (selected || i == lmHoverRow);

        NSRect badgeRect = NSMakeRect(NSMinX(r) + LMSpace2 + 2.0, NSMinY(r) + 12.0, 28.0, 28.0);
        [controller drawLogoOrBadgeForChannel:ch inRect:badgeRect radius:LMRadiusSelection];

        NSRect starRect = [self starRectForRowRect:r];
        NSRect tuneRect = [self tuneRectForRowRect:r];
        CGFloat textX = NSMaxX(badgeRect) + LMSpace2 + 2.0;
        CGFloat rightEdge = (showInlineTune ? NSMinX(tuneRect) : NSMinX(starRect)) - LMSpace1;

        if (isPlaying) {
            NSRect playRect = NSMakeRect(rightEdge - 16.0, NSMinY(r) + 10.0, 14.0, 14.0);
            LMDrawIcon(LMIconPlay, playRect, LMRawColor(p.accentText), rtl);
            rightEdge -= 20.0;
        }

        CGFloat titleX = textX;
        if ([[ch channelNumber] length]) {
            NSString *num = [ch channelNumber];
            NSDictionary *numAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(LMTypeCaptionSize, YES), NSFontAttributeName, nil];
            CGFloat numW = MIN(34.0, ceil([num sizeWithAttributes:numAttrs].width) + 4.0);
            LMDrawLabel(num, NSMakeRect(titleX, NSMinY(r) + 9.0, numW, 18.0),
                LMFont(LMTypeCaptionSize, YES), LMRawColor(p.mutedStrong));
            titleX += numW + 4.0;
        }

        LMDrawLabel([ch name] ?: @"Channel",
            NSMakeRect(titleX, NSMinY(r) + 7.0, MAX(20.0, rightEdge - titleX), 20.0),
            LMFont(LMTypeLabelSize, selected || isPlaying),
            LMRawColor(selected ? p.accentText : p.ink));

        LWProgram *prog = [controller->library currentProgramForChannel:ch at:now];
        NSString *sub = [prog title] ? [prog title] : ([[ch groupTitle] length] ? [ch groupTitle] : @"Live TV");
        CGFloat subRight = showInlineTune ? (NSMinX(tuneRect) - LMSpace1) : (NSMinX(starRect) - LMSpace1);
        // The language keeps its place at the end of the line, and what is on gives way to it.
        CGFloat subW = subRight - textX;
        NSString *language = [ch shortLanguage];
        if (language) {
            NSDictionary *face = [NSDictionary dictionaryWithObject:LMFont(LMTypeCaptionSize, NO) forKey:NSFontAttributeName];
            CGFloat languageW = MIN(floor(subW * 0.5), ceil([language sizeWithAttributes:face].width) + 2.0);
            LMDrawLabel(language, NSMakeRect(subRight - languageW, NSMinY(r) + 27.0, languageW, 16.0),
                LMFont(LMTypeCaptionSize, NO), LMRawColor(p.mutedStrong));
            subW -= languageW + LMSpace2;
        }
        LMDrawLabel(sub,
            NSMakeRect(textX, NSMinY(r) + 27.0, MAX(20.0, subW), 16.0),
            LMFont(LMTypeCaptionSize, NO),
            LMRawColor(p.mutedStrong));

        if (prog) {
            double frac = [prog progressAt:now];
            CGFloat barW = MAX(20.0, subRight - textX);
            NSRect trackR = NSMakeRect(textX, NSMaxY(r) - 6.0, barW, 2.0);
            [LMRawColor(p.track) setFill];
            NSRectFill(trackR);
            if (frac > 0.0) {
                [LMRawColor(p.accentFill) setFill];
                NSRectFill(NSMakeRect(textX, NSMaxY(r) - 6.0, round(barW * frac), 2.0));
            }
        }

        if (showInlineTune) {
            NSRect pill = NSInsetRect(tuneRect, 1.0, 1.0);
            NSBezierPath *tp = [NSBezierPath bezierPathWithRoundedRect:pill xRadius:7.0 yRadius:7.0];
            [LMRawColor(p.accentFill) setFill];
            [tp fill];
            LMDrawIcon(LMIconPlay, NSInsetRect(pill, 5.0, 5.0), [NSColor whiteColor], rtl);
        }

        unsigned int rowSurface = selected ? p.accentSoft : p.canvas;
        LMDrawStar(NSInsetRect(starRect, 5.0, 5.0), isFav, p, rowSurface);
    }
}
@end

// =====================================================================

@implementation LWVideoStageView
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        connectingSpinner = [[[LMLoadingIndicator alloc] initWithFrame:NSMakeRect(0, 0, LMSizeLoadingContainer, LMSizeLoadingContainer)] autorelease];
        [connectingSpinner setContained:YES];
        [connectingSpinner setLabel:@"Opening channel"];
        [connectingSpinner setActive:NO];
        [self addSubview:connectingSpinner];

        watchLiveBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [watchLiveBtn setPrimary:YES];
        [watchLiveBtn setIcon:LMIconPlay];
        [self addSubview:watchLiveBtn];

        retryBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [retryBtn setPrimary:YES];
        [retryBtn setIcon:LMIconRefresh];
        [self addSubview:retryBtn];

        nextBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [nextBtn setOutlined:YES];
        [self addSubview:nextBtn];
    }
    return self;
}

- (void)setController:(LWWatchController *)ctrl {
    controller = ctrl;
    [watchLiveBtn setTarget:ctrl];
    [watchLiveBtn setAction:@selector(startSelectedAction:)];
    [retryBtn setTarget:ctrl];
    [retryBtn setAction:@selector(retryCurrentStream:)];
    [nextBtn setTarget:ctrl];
    [self syncControls];
}

- (NSString *)busyText {
    LWStreamEngine *engine = controller->engine;
    if (!movieSurface && [controller isLoadingFirstChannels]) return @"Getting your channels…";
    if ([engine isReconnecting]) return @"The channel dropped out. Reconnecting…";
    if ([engine isWaiting]) return @"Waiting for the picture…";
    NSString *name = [[controller playingChannel] name];
    return [name length] ? [NSString stringWithFormat:@"Opening %@…", name] : @"Opening…";
}

- (void)drawBusyText {
    NSRect b = [self bounds];
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(LMTypeLabelSize, YES), NSFontAttributeName, [NSColor whiteColor], NSForegroundColorAttributeName, nil];
    NSString *text = LMFit([self busyText], MAX(60.0, NSWidth(b) - 64.0), attrs);
    NSSize sz = [text sizeWithAttributes:attrs];
    // Over the last picture the words need a ground of their own.
    NSRect plate = NSMakeRect(round(NSMidX(b) - sz.width * 0.5) - LMSpace3, round(NSMidY(b) + 18.0) - LMSpace1,
                              ceil(sz.width) + 2.0 * LMSpace3, ceil(sz.height) + 2.0 * LMSpace1);
    [LWStageColor(0.78) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:plate xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
    [text drawAtPoint:NSMakePoint(NSMinX(plate) + LMSpace3, NSMinY(plate) + LMSpace1) withAttributes:attrs];
}

// What happened, what to do about it, and room for the buttons.
- (void)drawNotice:(NSString *)title advice:(NSString *)advice {
    NSRect card = [self stageCardRect];
    BOOL roomy = NSHeight(card) > 120.0;
    CGFloat w = NSWidth(card);
    NSDictionary *titleAttrs = LWWrappedText(roomy ? LMTypeHeadingSize : LMTypeLabelSize, YES,
                                             [NSColor colorWithCalibratedWhite:0.96 alpha:1.0], NSCenterTextAlignment);
    CGFloat titleH = ceil(NSHeight([title boundingRectWithSize:NSMakeSize(w, 1000.0)
                                                       options:NSStringDrawingUsesLineFragmentOrigin attributes:titleAttrs]));
    titleH = MIN(titleH, MAX(18.0, NSHeight(card) - LMSizeTarget - LMSpace1));
    if (!roomy) {
        [title drawInRect:NSMakeRect(NSMinX(card), NSMinY(card), w, titleH) withAttributes:titleAttrs];
        return;
    }
    [title drawInRect:NSMakeRect(NSMinX(card), NSMinY(card) + LMSpace4, w, titleH) withAttributes:titleAttrs];
    CGFloat top = NSMinY(card) + LMSpace4 + titleH + LMSpace2;
    [advice drawInRect:NSMakeRect(NSMinX(card), top, w, MAX(0.0, NSMaxY(card) - LMSpace4 - LMSizeTarget - LMSpace2 - top))
        withAttributes:LWWrappedText(LMTypeLabelSize, NO, [NSColor colorWithCalibratedWhite:0.80 alpha:1.0], NSCenterTextAlignment)];
}

- (NSRect)stageCardRect {
    NSRect b = [self bounds];
    CGFloat cw = MIN(400.0, MAX(220.0, NSWidth(b) - 32.0));
    BOOL showsLogo = !movieSurface && [controller->engine state] == LWPlayerStopped && [controller selectedChannel];
    CGFloat ch = MIN(showsLogo ? 210.0 : 170.0, MAX(LMSizeTarget, NSHeight(b) - 24.0));
    return NSMakeRect(round((NSWidth(b) - cw) * 0.5), round((NSHeight(b) - ch) * 0.5), cw, ch);
}

- (void)syncControls {
    if (!controller) return;
    LWStreamEngine *engine = controller->engine;
    LWPlayerState st = [engine state];
    LMPalette p = LMPaletteCurrent();
    NSRect card = [self stageCardRect];

    BOOL connecting = [controller isPlaybackConnecting];
    BOOL loadingChannels = !movieSurface && [controller isLoadingFirstChannels];
    BOOL busy = connecting || loadingChannels || [engine isWaiting];
    [connectingSpinner setFrame:NSMakeRect(round(NSMidX([self bounds]) - LMSizeLoadingContainer * 0.5),
                                           round(NSMidY([self bounds]) - LMSizeLoadingContainer * 0.5 - 14.0),
                                           LMSizeLoadingContainer, LMSizeLoadingContainer)];
    [connectingSpinner setLabel:[self busyText]];
    [connectingSpinner setActive:busy];
    [connectingSpinner setWorking:busy];

    LWChannel *selCh = [controller selectedChannel];
    LWChannel *playingCh = [controller playingChannel];
    LWRecording *playingRec = [controller playingRecording];
    BOOL differentSelected = (!movieSurface && selCh != nil && playingCh != nil &&
                              ![[selCh channelId] isEqualToString:[playingCh channelId]]);
    BOOL failed = (st == LWPlayerError && !connecting);
    BOOL noChannels = (!movieSurface && st == LWPlayerStopped && !busy && ![controller playingMovieName] &&
                       !playingRec && ![[controller->library allChannels] count] && [[controller->library sources] count]);
    BOOL idle = (st == LWPlayerStopped && !busy && !noChannels && selCh != nil && ![controller playingMovieName]);

    // Two ways on at most: the first is what most people want next.
    [watchLiveBtn setHidden:!(idle || (failed && differentSelected))];
    [retryBtn setHidden:!(failed || noChannels)];
    [nextBtn setHidden:!((failed && !movieSurface && !differentSelected && playingCh) || noChannels)];
    [watchLiveBtn configure:@"Watch the selected channel" label:failed ? @"Watch Selected" : @"Watch" selected:NO palette:p];
    [retryBtn setPrimary:!differentSelected];
    [retryBtn setOutlined:differentSelected];
    [retryBtn setAction:noChannels ? @selector(refreshSources:) : @selector(retryCurrentStream:)];
    [retryBtn configure:@"Try again" label:@"Try Again" selected:NO palette:p];
    [nextBtn setAction:noChannels ? @selector(showDirectorySheet:) : @selector(nextChannel:)];
    [nextBtn configure:noChannels ? @"Find free channels" : @"Watch the next channel"
                 label:noChannels ? @"Find Channels…" : @"Next Channel" selected:NO palette:p];

    CGFloat widths[3] = { failed ? 148.0 : 116.0, 116.0, 136.0 };
    NSView *buttons[3] = { watchLiveBtn, retryBtn, nextBtn };
    CGFloat total = -LMSpace2;
    for (int i = 0; i < 3; i++) if (![buttons[i] isHidden]) total += widths[i] + LMSpace2;
    CGFloat x = round(NSMidX(card) - total * 0.5);
    CGFloat y = NSMaxY(card) - LMSizeTarget - (NSHeight(card) > 120.0 ? LMSpace4 : 0.0);
    for (int i = 0; i < 3; i++) {
        if ([buttons[i] isHidden]) continue;
        [buttons[i] setFrame:NSMakeRect(x, y, widths[i], LMSizeTarget)];
        x += widths[i] + LMSpace2;
    }
    [self setNeedsDisplay:YES];
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    (void)oldSize;
    [self syncControls];
}

- (void)mouseDown:(NSEvent *)event {
    if (!controller) return;
    [[self window] makeFirstResponder:self];
    if (movieSurface) {
        if ([event clickCount] == 2) [controller toggleFullScreen:self];
        return;
    }
    if ([event clickCount] == 2) {
        [controller toggleTheatreMode:self];
        return;
    }
    if (![controller playingMovieName] && [controller->engine state] == LWPlayerStopped && ![controller isPlaybackConnecting]) {
        LWChannel *sel = [controller selectedChannel];
        if (sel) [controller playChannel:sel];
    }
}

- (NSRect)fittedVideoRectForImageSize:(NSSize)imgSize inBounds:(NSRect)b aspect:(LWAspectMode)mode {
    if (imgSize.width <= 0.0 || imgSize.height <= 0.0 || NSWidth(b) <= 0.0 || NSHeight(b) <= 0.0) {
        return NSZeroRect;
    }
    double targetAspect = imgSize.width / imgSize.height;
    if (mode == LWAspect16By9) targetAspect = 16.0 / 9.0;
    else if (mode == LWAspect4By3) targetAspect = 4.0 / 3.0;

    double boxAspect = NSWidth(b) / NSHeight(b);
    if (mode == LWAspectFill) {
        double drawW, drawH;
        if (boxAspect > targetAspect) {
            drawW = NSWidth(b);
            drawH = drawW / targetAspect;
        } else {
            drawH = NSHeight(b);
            drawW = drawH * targetAspect;
        }
        return NSMakeRect(round(NSMidX(b) - drawW * 0.5), round(NSMidY(b) - drawH * 0.5),
                          round(drawW), round(drawH));
    }
    double drawW, drawH;
    if (boxAspect > targetAspect) {
        drawH = NSHeight(b);
        drawW = drawH * targetAspect;
    } else {
        drawW = NSWidth(b);
        drawH = drawW / targetAspect;
    }
    return NSMakeRect(round(NSMidX(b) - drawW * 0.5), round(NSMidY(b) - drawH * 0.5),
                      round(drawW), round(drawH));
}

// The next picture of the film, when nothing else on the stage has changed: the compositor is given it
// and nothing is drawn. NO when the stage draws the film itself, or has to be drawn again.
- (BOOL)showNextPicture {
    LWStreamEngine *engine = controller ? controller->engine : nil;
    if (!pictureShown || [engine frameWidth] != pictureWidth || [engine frameHeight] != pictureHeight) return NO;
    pictureShown = LMPictureShow(self, pictureRect, [engine framePixels], pictureWidth, pictureHeight,
                                 pictureWidth * 4, [engine frameSerial]);
    return pictureShown;
}

- (void)hidePicture {
    if (!pictureShown) return;
    pictureShown = NO;
    LMPictureHide([self window]);
}

- (void)viewWillMoveToWindow:(NSWindow *)newWindow {
    [self hidePicture];
    [super viewWillMoveToWindow:newWindow];
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    NSRect b = [self bounds];
    NSColor *stageColor = movieSurface ? [NSColor blackColor]
        : [NSColor colorWithCalibratedRed:0x0b/255.0 green:0x0e/255.0 blue:0x14/255.0 alpha:1.0];
    [stageColor setFill];
    NSRectFill(b);
    if (!controller) return;

    LWStreamEngine *engine = controller->engine;
    LWPlayerState st = [engine state];
    int frameWidth = [engine frameWidth], frameHeight = [engine frameHeight];
    BOOL pictured = NO;

    if (frameWidth > 0 && (st == LWPlayerPlaying || st == LWPlayerPaused || [engine isReconnecting])) {
        NSRect dst = [self fittedVideoRectForImageSize:NSMakeSize(frameWidth, frameHeight) inBounds:b
                                                aspect:movieSurface ? LWAspectFit : controller->aspectMode];
        if (!NSIsEmptyRect(dst)) {
            // The compositor shows the film under the window where it can, and the stage is left clear
            // there. Otherwise it is drawn here.
            pictured = LMPictureShow(self, dst, [engine framePixels], frameWidth, frameHeight, frameWidth * 4,
                                     [engine frameSerial]);
            pictureRect = dst;
            pictureWidth = frameWidth;
            pictureHeight = frameHeight;
            if (pictured) {
                LMPictureClear(self, dst);
            } else {
                [NSGraphicsContext saveGraphicsState];
                NSRectClip(b);
                NSAffineTransform *xf = [NSAffineTransform transform];
                [xf translateXBy:0.0 yBy:NSMinY(dst) + NSMaxY(dst)];
                [xf scaleXBy:1.0 yBy:-1.0];
                [xf concat];
                [[engine currentFrame] drawInRect:dst];
                [NSGraphicsContext restoreGraphicsState];
            }
        }
    } else if ([controller isPlaybackConnecting] || (!movieSurface && [controller isLoadingFirstChannels])) {
        // The words are drawn below, over whatever is here.
    } else if (st == LWPlayerError) {
        LWChannel *failedCh = [controller playingChannel];
        NSString *name = [failedCh name] ?: ([controller playingMovieName] ?: [[controller playingRecording] programTitle]);
        BOOL channel = [engine isLiveStream];
        [self drawNotice:LWProblemTitle([engine problem], channel, name) advice:LWProblemAdvice([engine problem], channel)];
    } else if (![controller playingMovieName]) {
        NSRect card = [self stageCardRect];
        LWChannel *selCh = [controller selectedChannel];
        if (selCh) {
            BOOL roomy = NSHeight(card) > 180.0;
            NSRect badgeR = NSMakeRect(round(NSMidX(card) - 24.0), NSMinY(card) + 20.0, 48.0, 48.0);
            if (roomy) [controller drawLogoOrBadgeForChannel:selCh inRect:badgeR radius:10.0];

            NSMutableParagraphStyle *centerPara = [[[NSMutableParagraphStyle alloc] init] autorelease];
            [centerPara setAlignment:NSCenterTextAlignment];
            [centerPara setLineBreakMode:NSLineBreakByTruncatingTail];

            NSDictionary *titleAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(LMTypeHeadingSize, YES), NSFontAttributeName,
                [NSColor colorWithCalibratedWhite:0.96 alpha:1.0], NSForegroundColorAttributeName,
                centerPara, NSParagraphStyleAttributeName, nil];
            [[selCh name] ?: @"Channel" drawInRect:NSMakeRect(NSMinX(card) + 16.0, NSMinY(card) + (roomy ? 78.0 : 0.0), NSWidth(card) - 32.0, 26.0)
                                    withAttributes:titleAttrs];

            NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
            LWProgram *prog = [controller->library currentProgramForChannel:selCh at:now];
            NSString *sub = prog ? [NSString stringWithFormat:@"%@ · %@", [prog title], [prog formattedTimeRange]]
                                 : ([selCh groupTitle] ?: @"");
            NSDictionary *subAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(LMTypeCaptionSize, NO), NSFontAttributeName,
                [NSColor colorWithCalibratedWhite:0.74 alpha:1.0], NSForegroundColorAttributeName,
                centerPara, NSParagraphStyleAttributeName, nil];
            if (roomy) [sub drawInRect:NSMakeRect(NSMinX(card) + 16.0, NSMinY(card) + 108.0, NSWidth(card) - 32.0, 36.0)
             withAttributes:subAttrs];
        } else {
            NSString *title = nil, *hint = nil;
            [controller explainNoChannels:&title hint:&hint];
            [self drawNotice:title advice:hint];
        }
    }

    if (pictured) pictureShown = YES;
    else [self hidePicture];

    if ([controller isPlaybackConnecting] || [engine isWaiting] || (!movieSurface && [controller isLoadingFirstChannels])) {
        [self drawBusyText];
    }

    // Top-left status pill when playing or paused. Over a bare picture it comes and goes with the controls.
    if ([controller isChannelBadgeShown] && ![controller playingMovieName] && (st == LWPlayerPlaying || st == LWPlayerPaused)) {
        NSMutableString *pillText = [NSMutableString string];
        [pillText appendString:[engine isLiveStream] ? @"LIVE" : @"Recording"];
        LWChannel *activeCh = [controller playingChannel];
        LWRecording *activeRecItem = activeCh ? nil : [controller playingRecording];
        NSString *activeName = [[activeCh name] length]
            ? [activeCh name]
            : ([[activeRecItem programTitle] length] ? [activeRecItem programTitle] : [activeRecItem channelName]);
        if ([activeName length]) {
            [pillText appendFormat:@" · %@", activeName];
        }
        if (controller->aspectMode == LWAspectFill) [pillText appendString:@"  Fill"];
        else if (controller->aspectMode == LWAspect16By9) [pillText appendString:@"  16:9"];
        else if (controller->aspectMode == LWAspect4By3) [pillText appendString:@"  4:3"];

        NSDictionary *pAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(LMTypeCaptionSize, YES), NSFontAttributeName,
            [NSColor whiteColor], NSForegroundColorAttributeName, nil];
        CGFloat maxTextW = MAX(80.0, NSWidth(b) - ([controller->recorder isRecording] ? 168.0 : 56.0));
        NSString *fittedPill = LMFit(pillText, maxTextW, pAttrs);
        NSSize pSz = [fittedPill sizeWithAttributes:pAttrs];
        CGFloat dotReserve = 16.0;
        NSRect pillRect = NSMakeRect(12.0, 12.0, ceil(pSz.width) + dotReserve + 18.0, 24.0);
        [[NSColor colorWithCalibratedRed:0x0b/255.0 green:0x0e/255.0 blue:0x14/255.0 alpha:0.78] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:pillRect xRadius:12.0 yRadius:12.0] fill];

        NSColor *dotColor = [engine isLiveStream]
            ? (st == LWPlayerPlaying
                ? [NSColor colorWithCalibratedRed:0x22/255.0 green:0xc5/255.0 blue:0x5e/255.0 alpha:1.0]
                : [NSColor colorWithCalibratedRed:0xf5/255.0 green:0x9e/255.0 blue:0x0b/255.0 alpha:1.0])
            : [NSColor colorWithCalibratedRed:0x60/255.0 green:0xa5/255.0 blue:0xfa/255.0 alpha:1.0];
        [dotColor setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMinX(pillRect) + 9.0, NSMinY(pillRect) + 8.0, 8.0, 8.0)] fill];
        [fittedPill drawAtPoint:NSMakePoint(NSMinX(pillRect) + 22.0, round(NSMinY(pillRect) + (24.0 - pSz.height) * 0.5))
                 withAttributes:pAttrs];
    }

    // Top-right REC pill
    if (!movieSurface && [controller->recorder isRecording]) {
        LWRecording *rec = [controller->recorder activeRecording];
        NSString *recStr = [NSString stringWithFormat:@"Recording %@", [rec formattedDuration] ?: @"0:00"];
        NSDictionary *rAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(LMTypeCaptionSize, YES), NSFontAttributeName,
            [NSColor whiteColor], NSForegroundColorAttributeName, nil];
        NSSize rSz = [recStr sizeWithAttributes:rAttrs];
        CGFloat pw = ceil(rSz.width) + 32.0;
        NSRect recRect = NSMakeRect(NSWidth(b) - pw - 12.0, 12.0, pw, 24.0);
        [[NSColor colorWithCalibratedRed:0xb9/255.0 green:0x1c/255.0 blue:0x1c/255.0 alpha:0.92] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:recRect xRadius:12.0 yRadius:12.0] fill];
        [[NSColor whiteColor] setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMinX(recRect) + 9.0, NSMinY(recRect) + 8.0, 8.0, 8.0)] fill];
        [recStr drawAtPoint:NSMakePoint(NSMinX(recRect) + 22.0, round(NSMinY(recRect) + (24.0 - rSz.height) * 0.5))
             withAttributes:rAttrs];
    }

    // Subtitle / Closed Caption overlay
    NSString *subText = [engine currentSubtitleText];
    if ([subText length] && (st == LWPlayerPlaying || st == LWPlayerPaused)) {
        CGFloat maxSubW = MAX(120.0, NSWidth(b) - 48.0);
        NSMutableParagraphStyle *subPara = [[[NSMutableParagraphStyle alloc] init] autorelease];
        [subPara setAlignment:NSCenterTextAlignment];
        [subPara setLineBreakMode:NSLineBreakByWordWrapping];
        NSDictionary *subAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(LMTypeBodySize, YES), NSFontAttributeName,
            [NSColor whiteColor], NSForegroundColorAttributeName,
            subPara, NSParagraphStyleAttributeName, nil];
        NSRect measured = [subText boundingRectWithSize:NSMakeSize(maxSubW - 24.0, 120.0)
                                                options:NSStringDrawingUsesLineFragmentOrigin
                                             attributes:subAttrs];
        CGFloat plateW = MIN(maxSubW, ceil(NSWidth(measured)) + 28.0);
        CGFloat plateH = ceil(NSHeight(measured)) + 14.0;
        NSRect plate = NSMakeRect(round((NSWidth(b) - plateW) * 0.5),
                                  MAX(movieSurface ? LMSpace4 : 44.0, NSHeight(b) - plateH - MAX(LMSpace4, subtitleInset)),
                                  plateW, plateH);
        [[NSColor colorWithCalibratedRed:0x0b/255.0 green:0x0e/255.0 blue:0x14/255.0 alpha:0.92] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:plate xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
        [subText drawInRect:NSInsetRect(plate, 14.0, 7.0) withAttributes:subAttrs];
    }
}
@end

// =====================================================================

@interface LWMovieMuteButton : LMBarButton {
@public
    BOOL muted;
}
@end

@implementation LWMovieMuteButton
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    CGFloat x = round(NSMidX([self bounds]));
    CGFloat y = round(NSMidY([self bounds]));
    NSBezierPath *speaker = [NSBezierPath bezierPath];
    [speaker moveToPoint:NSMakePoint(x - 8, y - 3)];
    [speaker lineToPoint:NSMakePoint(x - 5, y - 3)];
    [speaker lineToPoint:NSMakePoint(x - 1, y - 7)];
    [speaker lineToPoint:NSMakePoint(x - 1, y + 7)];
    [speaker lineToPoint:NSMakePoint(x - 5, y + 3)];
    [speaker lineToPoint:NSMakePoint(x - 8, y + 3)];
    [speaker closePath];
    if (muted) {
        [speaker moveToPoint:NSMakePoint(x + 3, y - 3)];
        [speaker lineToPoint:NSMakePoint(x + 8, y + 3)];
        [speaker moveToPoint:NSMakePoint(x + 8, y - 3)];
        [speaker lineToPoint:NSMakePoint(x + 3, y + 3)];
    } else {
        [speaker moveToPoint:NSMakePoint(x + 2, y - 3)];
        [speaker curveToPoint:NSMakePoint(x + 2, y + 3)
                controlPoint1:NSMakePoint(x + 5, y - 2) controlPoint2:NSMakePoint(x + 5, y + 2)];
        [speaker moveToPoint:NSMakePoint(x + 5, y - 6)];
        [speaker curveToPoint:NSMakePoint(x + 5, y + 6)
                controlPoint1:NSMakePoint(x + 10, y - 3) controlPoint2:NSMakePoint(x + 10, y + 3)];
    }
    [speaker setLineWidth:LMStrokeIcon];
    [speaker setLineCapStyle:NSRoundLineCapStyle];
    [speaker setLineJoinStyle:NSRoundLineJoinStyle];
    [LMRawColor(LMPaletteCurrent().ink) setStroke];
    [speaker stroke];
}
@end

@interface LWFullScreenButton : LMBarButton
@end

@implementation LWFullScreenButton
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    NSRect bounds = [self bounds];
    CGFloat x = round(NSMidX(bounds));
    CGFloat y = round(NSMidY(bounds));
    BOOL full = LMWindowIsFullScreen([self window]);
    CGFloat elbow = full ? 3.0 : 7.0;
    CGFloat edge = full ? 7.0 : 3.0;
    NSBezierPath *glyph = [NSBezierPath bezierPath];
    for (int dx = -1; dx <= 1; dx += 2) {
        for (int dy = -1; dy <= 1; dy += 2) {
            [glyph moveToPoint:NSMakePoint(x + dx * edge, y + dy * elbow)];
            [glyph lineToPoint:NSMakePoint(x + dx * elbow, y + dy * elbow)];
            [glyph lineToPoint:NSMakePoint(x + dx * elbow, y + dy * edge)];
        }
    }
    [glyph setLineWidth:LMStrokeIcon];
    [glyph setLineCapStyle:NSRoundLineCapStyle];
    [glyph setLineJoinStyle:NSRoundLineJoinStyle];
    LMPalette p = LMPaletteCurrent();
    [LMRawColor([self isEnabled] ? p.ink : p.mutedStrong) setStroke];
    [glyph stroke];
}
@end

@implementation LWTransportBarView
- (BOOL)isFlipped { return YES; }

- (id)initWithFrame:(NSRect)frame controller:(LWWatchController *)ctrl mini:(BOOL)isMini movie:(BOOL)isMovie {
    if ((self = [super initWithFrame:frame])) {
        controller = ctrl;
        compactMini = isMini;
        movieTransport = isMovie;

        playBtn = [[[LMTransportButton alloc] initWithFrame:NSZeroRect] autorelease];
        [playBtn setSymbol:LMTransportPlay name:@"Play"];
        [playBtn setTarget:ctrl];
        [playBtn setAction:@selector(togglePlayPause:)];
        [self addSubview:playBtn];

        timeSlider = [[[LMPlaybackTime alloc] initWithFrame:NSZeroRect] autorelease];
        [timeSlider setTarget:ctrl];
        [timeSlider setAction:@selector(seekSliderChanged:)];
        [timeSlider setToggleAction:@selector(togglePlayPause:)];
        [self addSubview:timeSlider];

        clockLabel = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
        [clockLabel setEditable:NO];
        [clockLabel setSelectable:NO];
        [clockLabel setBezeled:NO];
        [clockLabel setDrawsBackground:NO];
        [clockLabel setFont:LMFont(LMTypeCaptionSize, YES)];
        [self addSubview:clockLabel];

        Class muteClass = movieTransport ? [LWMovieMuteButton class] : [LMBarButton class];
        muteBtn = [[[muteClass alloc] initWithFrame:NSZeroRect] autorelease];
        [muteBtn setTarget:ctrl];
        [muteBtn setAction:@selector(toggleMute:)];
        [muteBtn setOutlined:YES];
        [self addSubview:muteBtn];

        volSlider = [[[LMLevelSlider alloc] initWithFrame:NSZeroRect] autorelease];
        [volSlider setToolTip:@"Volume"];
        [volSlider setTarget:ctrl];
        [volSlider setAction:@selector(volumeSliderChanged:)];
        [self addSubview:volSlider];

        audioBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [audioBtn setTarget:ctrl];
        [audioBtn setAction:@selector(showAudioTrackMenu:)];
        [audioBtn setOutlined:YES];
        [self addSubview:audioBtn];

        ccBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [ccBtn setTarget:ctrl];
        [ccBtn setAction:@selector(showSubtitleTrackMenu:)];
        [ccBtn setOutlined:YES];
        [self addSubview:ccBtn];

        castBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [castBtn setTarget:ctrl];
        [castBtn setAction:@selector(showCastMenu:)];
        [castBtn setOutlined:YES];
        [castBtn setIcon:LMIconCast];
        [castBtn setToolTip:@"Cast to Device\u2026"];
        [self addSubview:castBtn];

        if (!movieTransport) {
            prevBtn = [[[LMTransportButton alloc] initWithFrame:NSZeroRect] autorelease];
            [prevBtn setSymbol:LMTransportPrevious name:@"Previous Channel"];
            [prevBtn setTarget:ctrl];
            [prevBtn setAction:@selector(previousChannel:)];
            [self addSubview:prevBtn];

            nextBtn = [[[LMTransportButton alloc] initWithFrame:NSZeroRect] autorelease];
            [nextBtn setSymbol:LMTransportNext name:@"Next Channel"];
            [nextBtn setTarget:ctrl];
            [nextBtn setAction:@selector(nextChannel:)];
            [self addSubview:nextBtn];

            recordBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
            [recordBtn setTarget:ctrl];
            [recordBtn setAction:@selector(toggleRecording:)];
            [recordBtn setOutlined:YES];
            [self addSubview:recordBtn];

            theatreBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
            [theatreBtn setTarget:ctrl];
            [theatreBtn setAction:@selector(toggleTheatreMode:)];
            [theatreBtn setOutlined:YES];
            [self addSubview:theatreBtn];
        }

        pipBtn = [[[LWPipIconButton alloc] initWithFrame:NSZeroRect] autorelease];
        [pipBtn setTarget:ctrl];
        [pipBtn setAction:@selector(togglePictureInPicture:)];
        [pipBtn setOutlined:YES];
        [pipBtn setToolTip:@"Picture in Picture (Ctrl+Shift+P)"];
        [self addSubview:pipBtn];

        if (movieTransport) {
            fullScreenBtn = [[[LWFullScreenButton alloc] initWithFrame:NSZeroRect] autorelease];
            [fullScreenBtn setTarget:ctrl];
            [fullScreenBtn setAction:@selector(toggleFullScreen:)];
            [fullScreenBtn setOutlined:YES];
            [self addSubview:fullScreenBtn];

            showWatchBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
            [showWatchBtn setTarget:ctrl];
            [showWatchBtn setAction:@selector(showWatch:)];
            [showWatchBtn setToolTip:@"Show Watch"];
            [showWatchBtn setOutlined:YES];
            [self addSubview:showWatchBtn];

            [clockLabel setAlignment:NSRightTextAlignment];
            [audioBtn setIcon:LMIconAudio];
            [audioBtn setToolTip:@"Audio tracks"];
            [ccBtn setToolTip:@"Subtitles and closed captions"];
            [playBtn setNextKeyView:timeSlider];
            [timeSlider setNextKeyView:muteBtn];
            [muteBtn setNextKeyView:volSlider];
            [volSlider setNextKeyView:audioBtn];
            [audioBtn setNextKeyView:ccBtn];
            [ccBtn setNextKeyView:castBtn];
            [castBtn setNextKeyView:pipBtn];
            [pipBtn setNextKeyView:fullScreenBtn];
            [fullScreenBtn setNextKeyView:showWatchBtn];
        }
        [self refreshState];
    }
    return self;
}

- (void)layoutMovieControls {
    CGFloat width = NSWidth([self bounds]);
    CGFloat side = LMSizeTarget;
    CGFloat x = LMSpace2;
    CGFloat y = LMSizeTarget + LMSpace1;
    CGFloat clockWidth = 114.0;
    [timeSlider setFrame:NSMakeRect(x, LMSpace1, MAX(0, width - clockWidth - 3 * x), side)];
    [clockLabel setFrame:NSMakeRect(width - clockWidth - x, LMSpace3, clockWidth, LMTypeLabelHeight)];

    [playBtn setFrame:NSMakeRect(x, y, side, side)];
    x += side + LMSpace1;
    [muteBtn setFrame:NSMakeRect(x, y, side, side)];
    x += side + LMSpace1;

    CGFloat right = width - LMSpace2;
    CGFloat showWatchWidth = 68.0;
    right -= showWatchWidth;
    [showWatchBtn setFrame:NSMakeRect(right, y, showWatchWidth, side)];
    for (LMBarButton *button in [NSArray arrayWithObjects:fullScreenBtn, pipBtn, castBtn, ccBtn, audioBtn, nil]) {
        right -= side + LMSpace1;
        [button setFrame:NSMakeRect(right, y, side, side)];
    }
    BOOL showsVolume = right - x >= 84.0;
    [volSlider setHidden:!showsVolume];
    if (showsVolume) {
        [volSlider setFrame:NSMakeRect(x, y, MIN(120.0, right - x - LMSpace2), side)];
    }
}

- (void)layoutSubviews {
    if (movieTransport) {
        [self layoutMovieControls];
        return;
    }
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b);
    CGFloat y = round((NSHeight(b) - 32.0) * 0.5);

    CGFloat x = LMSpace2;
    [prevBtn setFrame:NSMakeRect(x, y, 32.0, 32.0)]; x += 34.0;
    [playBtn setFrame:NSMakeRect(x, y - 2.0, 36.0, 36.0)]; x += 38.0;
    [nextBtn setFrame:NSMakeRect(x, y, 32.0, 32.0)]; x += 38.0;

    CGFloat rx = w - LMSpace2;
    BOOL showPip = (!compactMini && w >= 440.0);
    BOOL showCast = (!compactMini && w >= 480.0);
    BOOL showTheatre = (!compactMini && w >= 556.0);
    BOOL showTracks = (!compactMini && w >= 600.0);
    // Live TV often has no place to seek to, and its volume takes that room.
    BOOL seekable = controller && [controller->engine isSeekable];
    laidOutSeekable = seekable;
    BOOL showVol = seekable ? w >= 720.0 : showTracks;
    // The toolbar has Record too, so in a narrow pane its room goes to those.
    BOOL showRecord = w >= 510.0 && (!showTracks || w >= 760.0);
    BOOL showMute = (w >= 390.0);

    [pipBtn setHidden:!showPip];
    if (showPip) {
        rx -= 32.0;
        [pipBtn setFrame:NSMakeRect(rx, y, 32.0, 32.0)];
        rx -= LMSpace1;
    }

    [castBtn setHidden:!showCast];
    if (showCast) {
        rx -= 32.0;
        [castBtn setFrame:NSMakeRect(rx, y, 32.0, 32.0)];
        rx -= LMSpace1;
    }

    [theatreBtn setHidden:!showTheatre];
    if (showTheatre) {
        CGFloat tw = 68.0;
        rx -= tw;
        [theatreBtn setFrame:NSMakeRect(rx, y, tw, 32.0)];
        rx -= LMSpace1;
    }

    [recordBtn setHidden:!showRecord];
    if (showRecord) {
        CGFloat rw = [controller->recorder isRecording] ? 106.0 : 68.0;
        rx -= rw;
        [recordBtn setFrame:NSMakeRect(rx, y, rw, 32.0)];
        rx -= LMSpace1;
    }

    [ccBtn setHidden:!showTracks];
    [audioBtn setHidden:!showTracks];
    if (showTracks) {
        rx -= 40.0;
        [ccBtn setFrame:NSMakeRect(rx, y, 40.0, 32.0)];
        rx -= (LMSpace1 + 56.0);
        [audioBtn setFrame:NSMakeRect(rx, y, 56.0, 32.0)];
        rx -= LMSpace1;
    }

    [volSlider setHidden:!showVol];
    if (showVol) {
        CGFloat vw = 128.0;
        rx -= vw;
        [volSlider setFrame:NSMakeRect(rx, y, vw, 32.0)];
        rx -= LMSpace1;
    }

    [muteBtn setHidden:!showMute];
    if (showMute) {
        CGFloat mw = 54.0;
        rx -= mw;
        [muteBtn setFrame:NSMakeRect(rx, y, mw, 32.0)];
        rx -= LMSpace2;
    }

    CGFloat clockW = (w >= 340.0) ? 74.0 : 0.0;
    [clockLabel setHidden:(clockW == 0.0)];
    if (clockW > 0.0) {
        rx -= clockW;
        [clockLabel setFrame:NSMakeRect(rx, round((NSHeight(b) - 18.0) * 0.5), clockW, 18.0)];
        rx -= LMSpace1;
    }

    CGFloat sliderW = rx - x;
    if (sliderW >= 44.0 && (seekable || !showVol)) {
        [timeSlider setHidden:NO];
        [timeSlider setFrame:NSMakeRect(x, y, sliderW, 32.0)];
    } else {
        [timeSlider setHidden:YES];
    }
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    (void)oldSize;
    [self layoutSubviews];
}

- (BOOL)isInUseByKeyboard:(BOOL)keyboard {
    NSWindow *window = [self window];
    if ([self isHidden] || ![window isKeyWindow]) return NO;
    NSPoint point = [self convertPoint:[window mouseLocationOutsideOfEventStream] fromView:nil];
    NSResponder *focus = [window firstResponder];
    return NSPointInRect(point, [self bounds]) ||
        (keyboard && [focus isKindOfClass:[NSView class]] && [(NSView *)focus isDescendantOf:self]) ||
        [timeSlider isTrackingTime] || [audioBtn isMenuOpen] || [ccBtn isMenuOpen] || [castBtn isMenuOpen] ||
        [volSlider isEditingLevel];
}

- (void)refreshState {
    if (!controller) return;
    LMPalette p = LMPaletteCurrent();
    LWStreamEngine *engine = controller->engine;
    BOOL playing = [engine isPlaying];
    BOOL connecting = [controller isPlaybackConnecting];

    [prevBtn setEnabled:[controller canGoPreviousChannel]];
    [nextBtn setEnabled:[controller canGoNextChannel]];
    [playBtn setEnabled:[controller canTogglePlayback]];
    [playBtn setSymbol:(playing || connecting) ? LMTransportPause : LMTransportPlay
                  name:(playing || connecting) ? @"Pause" : @"Play"];

    [self syncClockAndSliderOnly];
    [clockLabel setTextColor:LMRawColor(p.mutedStrong)];

    BOOL muted = [engine isMuted];
    [muteBtn configure:muted ? @"Unmute" : @"Mute"
                 label:movieTransport ? @"" : (muted ? @"Muted" : @"Mute")
              selected:muted palette:p];
    if (movieTransport) {
        ((LWMovieMuteButton *)muteBtn)->muted = muted;
        [muteBtn setToolTip:muted ? @"Unmute" : @"Mute"];
    }
    [volSlider displayLevel:(NSInteger)llround([engine volume] * 100.0)
                      muted:muted
                   identity:@"watch-volume"];

    BOOL hasStream = ([engine state] == LWPlayerPlaying || [engine state] == LWPlayerPaused);
    [audioBtn setEnabled:hasStream && [[engine audioTracks] count] > 0];
    [audioBtn configure:@"Audio tracks" label:movieTransport ? @"" : @"Audio" selected:NO palette:p];
    [ccBtn setEnabled:hasStream && [[engine subtitleTracks] count] > 0];
    [ccBtn configure:@"Subtitles and closed captions" label:@"CC"
              selected:([engine currentSubtitleTrack] >= 0) palette:p];
    if (castBtn) {
        BOOL casting = [controller isCastingActive];
        NSString *castTip = casting
            ? [NSString stringWithFormat:@"Casting to %@", [controller castTargetName] ?: @"Device"]
            : @"Cast to Device\u2026";
        [castBtn setToolTip:castTip];
        [castBtn setEnabled:(LMCastRuntimeDir() != nil) || casting];
        [castBtn configure:castTip label:@"" selected:casting palette:p];
    }

    BOOL isRec = [controller->recorder isRecording];
    LWRecording *activeRec = [controller->recorder activeRecording];
    NSString *recLabel = isRec
        ? [NSString stringWithFormat:@"Stop %@", [activeRec formattedDuration] ?: @"0:00"]
        : @"Record";
    [recordBtn setEnabled:[controller canToggleRecording]];
    [recordBtn configure:isRec ? @"Stop recording" : @"Record this channel" label:recLabel selected:isRec palette:p];

    [theatreBtn configure:controller->theatreMode ? @"Show the channel list again" : @"Hide everything but the picture"
                    label:controller->theatreMode ? @"Exit" : @"Theatre"
                 selected:controller->theatreMode palette:p];
    if (pipBtn) {
        BOOL inPip = [controller isInPictureInPicture];
        [pipBtn setReturning:inPip];
        [pipBtn setEnabled:inPip || ![controller playingMovieName] || (hasStream && [engine videoWidth] > 0)];
        [pipBtn configure:[controller->pipSession toggleActionAccessibilityLabel]
                    label:@""
                 selected:inPip
                  palette:p];
    }
    if (movieTransport) {
        BOOL full = LMWindowIsFullScreen([self window]);
        NSString *fullTitle = full ? @"Exit Full Screen" : @"Enter Full Screen";
        [fullScreenBtn setEnabled:LMWindowSupportsFullScreen()];
        [fullScreenBtn configure:fullTitle label:@"" selected:full palette:p];
        [fullScreenBtn setToolTip:fullTitle];
        [showWatchBtn configure:@"Show Watch" label:@"Watch" selected:NO palette:p];
    }
    [self layoutSubviews];
    [self setNeedsDisplay:YES];
}

- (void)syncClockAndSliderOnly {
    if (!controller) return;
    LWStreamEngine *engine = controller->engine;
    BOOL playing = [engine isPlaying];
    BOOL seekable = [engine isSeekable] && [engine durationSeconds] > 0.0;
    if (!movieTransport && laidOutSeekable != [engine isSeekable]) [self layoutSubviews];
    double pos = [engine positionSeconds];
    double dur = seekable ? [engine durationSeconds] : 0.0;
    id ident = [engine currentURI] ? [NSNumber numberWithUnsignedInteger:controller->loadGeneration] : nil;
    [timeSlider displaySeconds:pos duration:dur identity:ident];
    NSString *nextClock = nil;
    if (([controller playingRecording] || [controller playingMovieName]) && seekable) {
        nextClock = [NSString stringWithFormat:@"%@ / %@", LMPlaybackClock(pos), LMPlaybackClock(dur)];
    } else if (playing || [engine isPaused]) {
        nextClock = LMPlaybackClock(pos);
    } else {
        nextClock = @"--:--";
    }
    if (![[clockLabel stringValue] isEqualToString:nextClock]) {
        [clockLabel setStringValue:nextClock];
    }
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    if (movieTransport) {
        NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 0.5, 0.5)
                                                              xRadius:LMRadiusOverlay yRadius:LMRadiusOverlay];
        [LMRawColor(p.controlBg) setFill];
        [plate fill];
        [LMRawColor(p.border) setStroke];
        [plate stroke];
        return;
    }
    [LMRawColor(p.controlBg) setFill];
    NSRectFill(b);
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(0.0, 0.0, NSWidth(b), 1.0));
    NSRectFill(NSMakeRect(0.0, NSHeight(b) - 1.0, NSWidth(b), 1.0));
}
@end

// In full screen the pointer leaves with the controls and returns when it moves. It stays while
// another window has the keyboard, or while it is over one, such as a menu or another display's.
static void LWHidePointerInFullScreen(NSWindow *window) {
    if (!LMWindowIsFullScreen(window) || ![window isKeyWindow] || [NSCursor isHiddenUntilMouseMoves]) return;
    int under = 0;
    [GSCurrentServer() mouseLocationOnScreen:[[window screen] screenNumber] window:&under];
    if (under == [window windowNumber]) [NSCursor setHiddenUntilMouseMoves:YES];
}

#include "LWMovieView.inc"

// =====================================================================
// Picture-in-Picture Icon Button, Floating Window & Content View
// =====================================================================

@implementation LWPipIconButton
- (void)setReturning:(BOOL)flag {
    if (returning == flag) return;
    returning = flag;
    [self setToolTip:flag ? @"Return to Full Window (Ctrl+Shift+P)" : @"Enter Picture in Picture (Ctrl+Shift+P)"];
    [self setNeedsDisplay:YES];
}

- (NSString *)accessibilityLabel {
    return returning ? @"Return to Full Window" : @"Enter Picture in Picture";
}

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    CGFloat side = 18.0;
    NSRect box = NSMakeRect(round(NSMidX(b) - side * 0.5),
                            round(NSMidY(b) - side * 0.5), side, side);
    CGFloat s = side / 20.0;
    NSColor *ink = [self isEnabled] ? LMRawColor(p.ink) : LMRawColor(p.muted);
    NSBezierPath *frame = [NSBezierPath bezierPathWithRoundedRect:
        NSMakeRect(NSMinX(box) + 2.0 * s, NSMinY(box) + 3.5 * s, 16.0 * s, 13.0 * s)
        xRadius:2.0 * s yRadius:2.0 * s];
    [frame setLineWidth:LMStrokeIcon * s];
    [ink setStroke];
    [frame stroke];

    if (returning) {
        // Inner-to-outer arrow symbolizing return to full window
        NSBezierPath *arr = [NSBezierPath bezierPath];
        [arr setLineWidth:LMStrokeIcon * s];
        [arr setLineCapStyle:NSRoundLineCapStyle];
        [arr setLineJoinStyle:NSRoundLineJoinStyle];
        [arr moveToPoint:NSMakePoint(NSMinX(box) + 12.5 * s, NSMinY(box) + 12.0 * s)];
        [arr lineToPoint:NSMakePoint(NSMinX(box) + 7.5 * s, NSMinY(box) + 7.0 * s)];
        [arr moveToPoint:NSMakePoint(NSMinX(box) + 7.5 * s, NSMinY(box) + 11.2 * s)];
        [arr lineToPoint:NSMakePoint(NSMinX(box) + 7.5 * s, NSMinY(box) + 7.0 * s)];
        [arr lineToPoint:NSMakePoint(NSMinX(box) + 11.7 * s, NSMinY(box) + 7.0 * s)];
        [arr stroke];
    } else {
        // Filled lower-trailing inset representing the floating PiP surface
        NSRect inset = NSMakeRect(NSMinX(box) + 10.0 * s, NSMinY(box) + 9.5 * s, 6.0 * s, 4.8 * s);
        NSBezierPath *pip = [NSBezierPath bezierPathWithRoundedRect:inset xRadius:1.0 * s yRadius:1.0 * s];
        [LMRawColor(p.accentText) setFill];
        [pip fill];
    }
}
@end

@implementation LWPipWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }

- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSKeyDown && controller) {
        NSString *chars = [event charactersIgnoringModifiers];
        unichar k = [chars length] ? [chars characterAtIndex:0] : 0;
        NSUInteger mods = [event modifierFlags];
        if (k == 27) {
            [controller exitPictureInPicture:self];
            return;
        }
        if ((mods & (NSCommandKeyMask | NSControlKeyMask)) &&
            [[chars lowercaseString] isEqualToString:@"w"]) {
            [self performClose:self];
            return;
        }
        if ((mods & (NSCommandKeyMask | NSControlKeyMask)) &&
            [[chars lowercaseString] isEqualToString:@"q"]) {
            [NSApp terminate:self];
            return;
        }
        if ((mods & (NSCommandKeyMask | NSControlKeyMask)) && (mods & NSShiftKeyMask) &&
            [[chars lowercaseString] isEqualToString:@"p"] && ![event isARepeat]) {
            [controller exitPictureInPicture:self];
            return;
        }
        if (k == ' ' && ![[self firstResponder] isKindOfClass:[NSButton class]] && ![event isARepeat]) {
            [controller togglePlayPause:self];
            return;
        }
        if (!(mods & (NSCommandKeyMask | NSControlKeyMask | NSAlternateKeyMask)) &&
            (k == 'm' || k == 'M') && ![event isARepeat]) {
            [controller toggleMute:self];
            return;
        }
        if (k == '\t' || k == NSBackTabCharacter) {
            if ((mods & NSShiftKeyMask) || k == NSBackTabCharacter) [self selectPreviousKeyView:nil];
            else [self selectNextKeyView:nil];
            return;
        }
    }
    [super sendEvent:event];
}
@end

@implementation LWPipContentView
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

- (id)initWithFrame:(NSRect)frame controller:(LWWatchController *)ctrl {
    if ((self = [super initWithFrame:frame])) {
        controller = ctrl;

        playBtn = [[[LMTransportButton alloc] initWithFrame:NSZeroRect] autorelease];
        [playBtn setSymbol:LMTransportPause name:@"Pause"];
        [playBtn setTarget:ctrl];
        [playBtn setAction:@selector(togglePlayPause:)];
        [self addSubview:playBtn];

        muteBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [muteBtn setOutlined:YES];
        [muteBtn setTarget:ctrl];
        [muteBtn setAction:@selector(toggleMute:)];
        [self addSubview:muteBtn];

        titleLabel = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
        [titleLabel setEditable:NO];
        [titleLabel setSelectable:NO];
        [titleLabel setBezeled:NO];
        [titleLabel setDrawsBackground:NO];
        [titleLabel setFont:LMFont(LMTypeCaptionSize, YES)];
        [[titleLabel cell] setLineBreakMode:NSLineBreakByTruncatingTail];
        [self addSubview:titleLabel];

        returnBtn = [[[LWPipIconButton alloc] initWithFrame:NSZeroRect] autorelease];
        [returnBtn setOutlined:YES];
        [returnBtn setReturning:YES];
        [returnBtn setTarget:ctrl];
        [returnBtn setAction:@selector(exitPictureInPicture:)];
        [self addSubview:returnBtn];

        closeBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [closeBtn setOutlined:YES];
        [closeBtn setIcon:LMIconClose];
        [closeBtn setTarget:ctrl];
        [closeBtn setAction:@selector(closePipWindowAction:)];
        [self addSubview:closeBtn];

        [playBtn setNextKeyView:muteBtn];
        [muteBtn setNextKeyView:returnBtn];
        [returnBtn setNextKeyView:closeBtn];
        [closeBtn setNextKeyView:playBtn];

        [self refreshState];
    }
    return self;
}

- (CGFloat)barHeight { return 40.0; }

- (void)layoutControls {
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b);
    CGFloat bh = [self barHeight];
    CGFloat by = NSHeight(b) - bh + round((bh - 32.0) * 0.5);

    CGFloat lx = LMSpace2;
    [playBtn setFrame:NSMakeRect(lx, by, 32.0, 32.0)];
    lx += 36.0;
    CGFloat muteW = (w >= 340.0) ? 58.0 : 48.0;
    [muteBtn setFrame:NSMakeRect(lx, by, muteW, 32.0)];
    lx += muteW + LMSpace2;

    CGFloat rx = w - LMSpace2;
    rx -= 32.0;
    [closeBtn setFrame:NSMakeRect(rx, by, 32.0, 32.0)];
    rx -= (LMSpace1 + 32.0);
    [returnBtn setFrame:NSMakeRect(rx, by, 32.0, 32.0)];
    rx -= LMSpace2;

    CGFloat availTitle = rx - lx;
    if (availTitle >= 48.0) {
        [titleLabel setHidden:NO];
        [titleLabel setFrame:NSMakeRect(lx, NSHeight(b) - bh + round((bh - 18.0) * 0.5), availTitle, 18.0)];
    } else {
        [titleLabel setHidden:YES];
    }
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    (void)oldSize;
    [self layoutControls];
}

- (void)refreshState {
    if (!controller) return;
    LMPalette p = LMPaletteCurrent();
    LWStreamEngine *engine = controller->engine;
    BOOL playing = ([engine isPlaying] || [controller isPlaybackConnecting]);
    [playBtn setSymbol:playing ? LMTransportPause : LMTransportPlay
                  name:playing ? @"Pause" : @"Play"];
    [playBtn setEnabled:[controller canTogglePlayback]];

    BOOL muted = [engine isMuted];
    [muteBtn configure:muted ? @"Unmute" : @"Mute"
                 label:muted ? @"Muted" : @"Mute"
              selected:muted
               palette:p];

    [returnBtn setReturning:YES];
    [returnBtn configure:@"Return to Full Window" label:@"" selected:NO palette:p];
    [closeBtn configure:@"Close Picture in Picture" label:@"" selected:NO palette:p];

    LWChannel *ch = [controller playingChannel];
    LWRecording *rec = ch ? nil : [controller playingRecording];
    NSString *lbl = [[ch name] length] ? [ch name]
        : ([[rec programTitle] length] ? [rec programTitle]
                                     : ([rec channelName] ?: ([controller playingMovieName] ?: @"Watch")));
    [titleLabel setStringValue:lbl];
    [titleLabel setTextColor:LMRawColor(p.ink)];
    [titleLabel setToolTip:lbl];

    [self layoutControls];
    [self setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    dragStart = [event locationInWindow];
    draggingWindow = NO;
    if (p.y < NSHeight([self bounds]) - [self barHeight] && [event clickCount] == 2) {
        [controller exitPictureInPicture:self];
    }
}

- (void)mouseDragged:(NSEvent *)event {
    if (draggingWindow) return;
    NSPoint p = [event locationInWindow];
    if (hypot(p.x - dragStart.x, p.y - dragStart.y) >= LMDragThreshold) {
        draggingWindow = YES;
        GSDisplayServer *server = GSCurrentServer();
        if ([server respondsToSelector:@selector(moveToplevel:)]) {
            [server moveToplevel:(int)[[self window] windowNumber]];
        }
    }
}

- (void)mouseUp:(NSEvent *)event {
    (void)event;
    draggingWindow = NO;
}

- (void)rightMouseDown:(NSEvent *)event {
    GSDisplayServer *server = GSCurrentServer();
    if ([server respondsToSelector:@selector(showWindowMenu:atPoint:)]) {
        [server showWindowMenu:(int)[[self window] windowNumber] atPoint:[event locationInWindow]];
    }
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    NSRect b = [self bounds];
    CGFloat bh = [self barHeight];
    NSRect stage = NSMakeRect(0.0, 0.0, NSWidth(b), MAX(0.0, NSHeight(b) - bh));
    [[NSColor colorWithCalibratedRed:0x0b/255.0 green:0x0e/255.0 blue:0x14/255.0 alpha:1.0] setFill];
    NSRectFill(stage);

    if (controller) {
        LWStreamEngine *engine = controller->engine;
        LWPlayerState st = [engine state];
        NSBitmapImageRep *frame = [engine currentFrame];
        if (frame && (st == LWPlayerPlaying || st == LWPlayerPaused)) {
            NSSize imgSz = NSMakeSize([frame pixelsWide], [frame pixelsHigh]);
            if (imgSz.width <= 0.0) imgSz = [frame size];
            double imgAspect = imgSz.height > 0.0 ? (imgSz.width / imgSz.height) : (16.0 / 9.0);
            double boxAspect = NSHeight(stage) > 0.0 ? (NSWidth(stage) / NSHeight(stage)) : (16.0 / 9.0);
            double dw, dh;
            if (boxAspect > imgAspect) {
                dh = NSHeight(stage);
                dw = dh * imgAspect;
            } else {
                dw = NSWidth(stage);
                dh = dw / imgAspect;
            }
            NSRect dst = NSMakeRect(round(NSMidX(stage) - dw * 0.5),
                                    round(NSMidY(stage) - dh * 0.5),
                                    round(dw), round(dh));
            [NSGraphicsContext saveGraphicsState];
            NSRectClip(stage);
            NSAffineTransform *xf = [NSAffineTransform transform];
            [xf translateXBy:0.0 yBy:NSMinY(dst) + NSMaxY(dst)];
            [xf scaleXBy:1.0 yBy:-1.0];
            [xf concat];
            [frame drawInRect:dst];
            [NSGraphicsContext restoreGraphicsState];
        } else {
            NSMutableParagraphStyle *cp = [[[NSMutableParagraphStyle alloc] init] autorelease];
            [cp setAlignment:NSCenterTextAlignment];
            NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(LMTypeLabelSize, YES), NSFontAttributeName,
                [NSColor colorWithCalibratedWhite:0.90 alpha:1.0], NSForegroundColorAttributeName,
                cp, NSParagraphStyleAttributeName, nil];
            NSString *msg = [controller isPlaybackConnecting] ? @"Opening…" : @"Nothing is playing";
            if (st == LWPlayerError) {
                msg = LWProblemTitle([engine problem], [engine isLiveStream], [[controller playingChannel] name] ?: [controller playingMovieName]);
            }
            [msg drawInRect:NSMakeRect(16.0, round(NSMidY(stage) - 10.0), NSWidth(stage) - 32.0, 22.0)
             withAttributes:attrs];
        }

        // Compact top-left channel and recording badge
        if (![controller playingMovieName] && (st == LWPlayerPlaying || st == LWPlayerPaused)) {
            NSString *badge = [engine isLiveStream] ? @"LIVE" : @"Recording";
            NSDictionary *pAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(10.0, YES), NSFontAttributeName,
                [NSColor whiteColor], NSForegroundColorAttributeName, nil];
            NSSize pSz = [badge sizeWithAttributes:pAttrs];
            NSRect pr = NSMakeRect(10.0, 10.0, ceil(pSz.width) + 22.0, 20.0);
            [[NSColor colorWithCalibratedRed:0x0b/255.0 green:0x0e/255.0 blue:0x14/255.0 alpha:0.78] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:pr xRadius:10.0 yRadius:10.0] fill];
            NSColor *dot = [engine isLiveStream]
                ? (st == LWPlayerPlaying
                    ? [NSColor colorWithCalibratedRed:0x22/255.0 green:0xc5/255.0 blue:0x5e/255.0 alpha:1.0]
                    : [NSColor colorWithCalibratedRed:0xf5/255.0 green:0x9e/255.0 blue:0x0b/255.0 alpha:1.0])
                : [NSColor colorWithCalibratedRed:0x60/255.0 green:0xa5/255.0 blue:0xfa/255.0 alpha:1.0];
            [dot setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMinX(pr) + 7.0, NSMinY(pr) + 6.5, 7.0, 7.0)] fill];
            [badge drawAtPoint:NSMakePoint(NSMinX(pr) + 17.0, round(NSMinY(pr) + (20.0 - pSz.height) * 0.5))
                withAttributes:pAttrs];
        }

        // Closed captions plate above the control bar
        NSString *subText = [engine currentSubtitleText];
        if ([subText length] && (st == LWPlayerPlaying || st == LWPlayerPaused)) {
            CGFloat maxW = MAX(100.0, NSWidth(stage) - 24.0);
            NSMutableParagraphStyle *sp = [[[NSMutableParagraphStyle alloc] init] autorelease];
            [sp setAlignment:NSCenterTextAlignment];
            [sp setLineBreakMode:NSLineBreakByWordWrapping];
            NSDictionary *sAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(LMTypeCaptionSize, YES), NSFontAttributeName,
                [NSColor whiteColor], NSForegroundColorAttributeName,
                sp, NSParagraphStyleAttributeName, nil];
            NSRect m = [subText boundingRectWithSize:NSMakeSize(maxW - 16.0, 60.0)
                                             options:NSStringDrawingUsesLineFragmentOrigin
                                          attributes:sAttrs];
            CGFloat pw = MIN(maxW, ceil(NSWidth(m)) + 18.0);
            CGFloat ph = ceil(NSHeight(m)) + 8.0;
            NSRect pl = NSMakeRect(round((NSWidth(stage) - pw) * 0.5),
                                   MAX(34.0, NSHeight(stage) - ph - 8.0), pw, ph);
            [[NSColor colorWithCalibratedRed:0x0b/255.0 green:0x0e/255.0 blue:0x14/255.0 alpha:0.90] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:pl xRadius:6.0 yRadius:6.0] fill];
            [subText drawInRect:NSInsetRect(pl, 9.0, 4.0) withAttributes:sAttrs];
        }
    }

    // Opaque raised control bar plate
    LMPalette p = LMPaletteCurrent();
    NSRect bar = NSMakeRect(0.0, NSHeight(b) - bh, NSWidth(b), bh);
    [LMRawColor(p.headerBg) setFill];
    NSRectFill(bar);
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(0.0, NSMinY(bar), NSWidth(b), 1.0));
}
@end

// =====================================================================

@implementation LWEPGScheduleCardView
- (BOOL)isFlipped { return YES; }

- (id)initWithFrame:(NSRect)frame controller:(LWWatchController *)ctrl {
    if ((self = [super initWithFrame:frame])) {
        controller = ctrl;
        programProgress = [[[LMProgress alloc] initWithFrame:NSZeroRect] autorelease];
        [programProgress setWavy:NO];
        [programProgress setThickness:4.0];
        [programProgress setWorking:NO];
        [programProgress setActive:NO];
        [self addSubview:programProgress];

        watchSelectedBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [watchSelectedBtn setPrimary:YES];
        [watchSelectedBtn setTarget:ctrl];
        [watchSelectedBtn setAction:@selector(startSelectedAction:)];
        [self addSubview:watchSelectedBtn];

        backToPlayingBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [backToPlayingBtn setOutlined:YES];
        [backToPlayingBtn setTarget:ctrl];
        [backToPlayingBtn setAction:@selector(returnToPlayingChannel:)];
        [backToPlayingBtn setHidden:YES];
        [self addSubview:backToPlayingBtn];
    }
    return self;
}

- (BOOL)isPreviewingOtherChannel {
    if (!controller) return NO;
    LWChannel *playing = [controller playingChannel];
    LWChannel *sel = [controller selectedChannel];
    BOOL active = (playing != nil && ([controller->engine state] != LWPlayerStopped || [controller->engine isConnecting]));
    return (active && sel != nil && ![[playing channelId] isEqualToString:[sel channelId]]);
}

- (void)refreshState {
    if (!controller) return;
    LMPalette p = LMPaletteCurrent();
    LWChannel *sel = [controller selectedChannel];
    LWChannel *playing = [controller playingChannel];
    BOOL previewOther = [self isPreviewingOtherChannel];
    BOOL showWatchBtn = (sel != nil && (previewOther || !playing || [controller->engine state] == LWPlayerStopped));
    [watchSelectedBtn setHidden:!showWatchBtn];
    if (showWatchBtn) {
        [watchSelectedBtn configure:@"Tune selected channel"
                              label:previewOther ? @"Switch Channel" : @"Watch Live"
                           selected:NO
                            palette:p];
    }
    [backToPlayingBtn setHidden:!previewOther];
    if (previewOther) {
        [backToPlayingBtn configure:@"Return details to the actively playing channel (Esc)"
                              label:@"Back to Live"
                           selected:NO
                            palette:p];
    }
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    LWProgram *cur = sel ? [controller->library currentProgramForChannel:sel at:now] : nil;
    if (cur) {
        NSUInteger pct = (NSUInteger)llround([cur progressAt:now] * 100.0);
        [programProgress setActive:YES];
        [programProgress setCompleted:pct total:100 label:[cur title] ?: @"Program progress"];
    } else {
        [programProgress setActive:NO];
    }
    [self layoutSubviews];
    [self setNeedsDisplay:YES];
}

- (void)layoutSubviews {
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b);
    CGFloat inset = LMPageInset(w);
    BOOL previewOther = [self isPreviewingOtherChannel];
    CGFloat topOffset = previewOther ? 34.0 : 0.0;
    if (previewOther) {
        [backToPlayingBtn setFrame:NSMakeRect(MAX(inset, w - inset - 104.0), 4.0, 104.0, 26.0)];
    }
    CGFloat watchW = previewOther ? 126.0 : 104.0;
    [watchSelectedBtn setFrame:NSMakeRect(MAX(inset, w - inset - watchW), topOffset + 12.0, watchW, 30.0)];
    [programProgress setFrame:NSMakeRect(inset, topOffset + 66.0, MAX(40.0, w - 2.0 * inset), 8.0)];
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    (void)oldSize;
    [self layoutSubviews];
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    [LMRawColor(p.windowBg) setFill];
    NSRectFill(b);
    if (!controller) return;

    CGFloat w = NSWidth(b);
    CGFloat inset = LMPageInset(w);
    LWChannel *sel = [controller selectedChannel];
    if (!sel) {
        NSString *movie = [controller playingMovieName];
        LMDrawLabel(movie ?: @"Select a channel to view its live schedule.",
            NSMakeRect(inset, LMSpace4, MAX(40.0, w - 2.0 * inset), LMTypeBodyHeight),
            LMFont(LMTypeLabelSize, movie != nil), LMRawColor(movie ? p.ink : p.muted));
        if (movie) {
            LMDrawLabel(@"View → Show Movie Window  (Ctrl+Shift+M)",
                NSMakeRect(inset, LMSpace5 + LMTypeBodyHeight, MAX(40.0, w - 2.0 * inset), LMTypeBodyHeight),
                LMFont(LMTypeLabelSize, NO), LMRawColor(p.mutedStrong));
        }
        return;
    }

    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    BOOL previewOther = [self isPreviewingOtherChannel];
    CGFloat topOffset = 0.0;

    if (previewOther) {
        topOffset = 34.0;
        LWChannel *playing = [controller playingChannel];
        LWProgram *playingProg = playing ? [controller->library currentProgramForChannel:playing at:now] : nil;
        [LMRawColor(p.controlBg) setFill];
        NSRectFill(NSMakeRect(0.0, 0.0, w, 34.0));
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(0.0, 33.0, w, 1.0));

        NSString *nowLine = [[playingProg title] length]
            ? [NSString stringWithFormat:@"Now Playing: %@ — %@", [playing name] ?: @"Live", [playingProg title]]
            : [NSString stringWithFormat:@"Now Playing: %@", [playing name] ?: @"Live"];
        CGFloat anchorRight = [backToPlayingBtn isHidden] ? (w - inset) : (NSMinX([backToPlayingBtn frame]) - LMSpace2);
        LMDrawLabel(nowLine, NSMakeRect(inset, 8.0, MAX(40.0, anchorRight - inset), 18.0),
            LMFont(LMTypeCaptionSize, YES), LMRawColor(p.ink));
    }

    LWProgram *cur = [controller->library currentProgramForChannel:sel at:now];
    CGFloat titleRight = [watchSelectedBtn isHidden] ? (w - inset) : (NSMinX([watchSelectedBtn frame]) - LMSpace2);
    CGFloat availW = MAX(40.0, titleRight - inset);

    if (previewOther) {
        NSString *badge = @"PREVIEW";
        NSDictionary *bAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(LMTypeCaptionSize, YES), NSFontAttributeName, nil];
        CGFloat badgeW = ceil([badge sizeWithAttributes:bAttrs].width) + 14.0;
        NSRect chipR = NSMakeRect(inset, topOffset + 14.0, badgeW, 18.0);
        [LMRawColor(p.accentSoft) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:chipR xRadius:5.0 yRadius:5.0] fill];
        LMDrawLabel(badge, NSMakeRect(NSMinX(chipR) + 7.0, topOffset + 15.0, badgeW - 10.0, 16.0),
            LMFont(LMTypeCaptionSize, YES), LMRawColor(p.accentText));

        NSString *header = [NSString stringWithFormat:@"%@ · Not playing yet", LWChannelAndLanguage(sel)];
        LMDrawLabel(header, NSMakeRect(NSMaxX(chipR) + LMSpace2, topOffset + 14.0,
                                       MAX(20.0, titleRight - NSMaxX(chipR) - LMSpace2), 20.0),
            LMFont(LMTypeCaptionSize, YES), LMRawColor(p.mutedStrong));
    } else {
        BOOL active = ([controller playingChannel] &&
                       [[[controller playingChannel] channelId] isEqualToString:[sel channelId]] &&
                       ([controller->engine state] != LWPlayerStopped || [controller->engine isConnecting]));
        NSString *header = [NSString stringWithFormat:@"%@ · %@",
            LWChannelAndLanguage(sel), active ? @"Now on Air" : @"Ready to Watch"];
        if (!cur) header = LWChannelAndLanguage(sel);
        LMDrawLabel(header, NSMakeRect(inset, topOffset + 14.0, availW, 20.0),
            LMFont(LMTypeCaptionSize, YES), LMRawColor(p.accentText));
    }

    if (cur) {
        NSString *line = [NSString stringWithFormat:@"%@  (%@)",
            [cur title] ?: @"Live Program", [cur formattedTimeRange] ?: @""];
        LMDrawLabel(line, NSMakeRect(inset, topOffset + 36.0, availW, 24.0),
            LMFont(LMTypeBodySize, YES), LMRawColor(p.ink));

        CGFloat synY = topOffset + 80.0;
        NSString *syn = [[cur synopsis] length] ? [cur synopsis] : ([cur subtitle] ?: @"");
        if ([syn length] && NSHeight(b) - topOffset >= 120.0) {
            NSMutableParagraphStyle *para = [[[NSMutableParagraphStyle alloc] init] autorelease];
            [para setLineBreakMode:NSLineBreakByTruncatingTail];
            NSDictionary *synAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(LMTypeCaptionSize, NO), NSFontAttributeName,
                LMRawColor(p.mutedStrong), NSForegroundColorAttributeName,
                para, NSParagraphStyleAttributeName, nil];
            [syn drawInRect:NSMakeRect(inset, synY, MAX(40.0, w - 2.0 * inset), 34.0)
             withAttributes:synAttrs];
            synY += 38.0;
        }

        // Up Next rows
        NSArray *upcoming = [controller->library programsForChannel:sel from:now to:now + 12.0 * 3600.0];
        NSMutableArray *nextOnes = [NSMutableArray array];
        for (LWProgram *pr in upcoming) {
            if ([pr startTimestamp] > [cur startTimestamp] && ![pr isAiringAt:now]) {
                [nextOnes addObject:pr];
                if ([nextOnes count] >= 3) break;
            }
        }
        if ([nextOnes count] && synY + 24.0 < NSHeight(b)) {
            LMDrawLabel(@"Up Next", NSMakeRect(inset, synY, 120.0, 18.0),
                LMFont(LMTypeCaptionSize, YES), LMRawColor(p.mutedStrong));
            synY += 20.0;
            for (LWProgram *np in nextOnes) {
                if (synY + 20.0 > NSHeight(b) - 4.0) break;
                NSString *rowTxt = [NSString stringWithFormat:@"%@  %@",
                    [np formattedTimeRange] ?: @"", [np title] ?: @""];
                LMDrawLabel(rowTxt, NSMakeRect(inset, synY, MAX(40.0, w - 2.0 * inset), 18.0),
                    LMFont(LMTypeCaptionSize, NO), LMRawColor(p.ink));
                synY += 20.0;
            }
        }
    } else {
        LMDrawLabel([[sel groupTitle] length] ? [sel groupTitle] : @"Live TV",
            NSMakeRect(inset, topOffset + 38.0, availW, 24.0),
            LMFont(LMTypeBodySize, YES), LMRawColor(p.ink));
        NSString *why = [[controller->library sourceForId:[sel sourceId]] lastError];
        LMDrawLabel([why length] ? why : @"There’s no TV guide for this channel.",
            NSMakeRect(inset, topOffset + 68.0, MAX(40.0, w - 2.0 * inset), 20.0),
            LMFont(LMTypeCaptionSize, NO), LMRawColor(p.mutedStrong));
    }
}
@end

// =====================================================================

@implementation LWGuideSplitterView
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { [self setNeedsDisplay:YES]; return YES; }

- (id)initWithFrame:(NSRect)frame controller:(LWWatchController *)ctrl {
    if ((self = [super initWithFrame:frame])) {
        controller = ctrl;
        [self setToolTip:@"Drag to resize video stage and Program Guide (double-click to reset)"];
    }
    return self;
}

- (void)dealloc {
    if (trackingTag) [self removeTrackingRect:trackingTag];
    [super dealloc];
}

- (void)refreshTracking {
    if (trackingTag) { [self removeTrackingRect:trackingTag]; trackingTag = 0; }
    if ([self window] && !NSIsEmptyRect([self bounds])) {
        trackingTag = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
    }
}

- (void)resetCursorRects {
    [super resetCursorRects];
    [self addCursorRect:[self bounds] cursor:[NSCursor resizeUpDownCursor]];
    [self refreshTracking];
}

- (void)setFrame:(NSRect)frame { [super setFrame:frame]; if (trackingTag) [self refreshTracking]; }
- (void)setFrameSize:(NSSize)size { [super setFrameSize:size]; if (trackingTag) [self refreshTracking]; }

- (void)mouseEntered:(NSEvent *)event { (void)event; hovering = YES; [self setNeedsDisplay:YES]; }
- (void)mouseExited:(NSEvent *)event { (void)event; hovering = NO; [self setNeedsDisplay:YES]; }

- (NSString *)accessibilityRole { return @"AXSplitter"; }
- (NSString *)accessibilityLabel { return @"Program Guide Split"; }
- (NSString *)accessibilityValue {
    int pct = controller ? (int)llround([controller guideSplitRatio] * 100.0) : 54;
    return [NSString stringWithFormat:@"%d%% Program Guide", pct];
}

- (void)mouseDown:(NSEvent *)event {
    if (!controller) return;
    if ([event clickCount] == 2) {
        [controller resetGuideSplit:self];
        return;
    }
    LWRootView *root = [controller rootView];
    if (!root) return;
    dragging = YES;
    NSPoint rootPt = [root convertPoint:[event locationInWindow] fromView:nil];
    dragStartRootY = rootPt.y;
    dragStartGuideH = NSHeight([root->guideView frame]);
    dragDetailH = NSHeight([root->videoStage frame]) + NSHeight([root->transportBar frame]) +
                  NSHeight([self frame]) + dragStartGuideH;
    [self setNeedsDisplay:YES];
}

- (void)mouseDragged:(NSEvent *)event {
    if (!dragging || !controller || dragDetailH <= 120.0) return;
    LWRootView *root = [controller rootView];
    if (!root) return;
    NSPoint rootPt = [root convertPoint:[event locationInWindow] fromView:nil];
    CGFloat deltaY = rootPt.y - dragStartRootY;
    // In flipped coordinates, dragging downward (+deltaY) grows videoStage and shrinks guideView.
    CGFloat nextGuideH = dragStartGuideH - deltaY;
    [controller setGuideSplitRatio:(nextGuideH / dragDetailH)];
}

- (void)mouseUp:(NSEvent *)event {
    (void)event;
    if (!dragging) return;
    dragging = NO;
    [self setNeedsDisplay:YES];
    [controller checkpointSoon];
}

- (void)keyDown:(NSEvent *)event {
    if (!controller) { [super keyDown:event]; return; }
    NSString *chars = [event charactersIgnoringModifiers];
    unichar k = [chars length] ? [chars characterAtIndex:0] : 0;
    if (k == NSUpArrowFunctionKey) {
        [controller expandGuideSplit:self];
        return;
    }
    if (k == NSDownArrowFunctionKey) {
        [controller shrinkGuideSplit:self];
        return;
    }
    if (k == '0' || k == NSHomeFunctionKey) {
        [controller resetGuideSplit:self];
        return;
    }
    [super keyDown:event];
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    BOOL focused = ([[self window] firstResponder] == self && [[self window] isKeyWindow]);
    unsigned bgHex = (dragging || hovering) ? LMMixHex(p.controlBg, p.accentFill, 0.10) : p.controlBg;
    [LMRawColor(bgHex) setFill];
    NSRectFill(b);
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(0.0, NSHeight(b) - 1.0, NSWidth(b), 1.0));

    CGFloat pillW = 36.0;
    CGFloat pillH = 4.0;
    NSRect grip = NSMakeRect(round((NSWidth(b) - pillW) * 0.5),
                             round((NSHeight(b) - pillH) * 0.5),
                             pillW, pillH);
    unsigned gripHex = (dragging || focused) ? p.accentFocus : (hovering ? p.mutedStrong : p.borderStrong);
    [LMRawColor(gripHex) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:grip xRadius:2.0 yRadius:2.0] fill];
}
@end

// =====================================================================

static const CGFloat kLWRecordingRowHeight = 56.0;

@implementation LWRecordingsListView
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        recordings = [[NSArray alloc] init];
        [self setTracksHoveredRow:YES];
    }
    return self;
}

- (void)dealloc {
    [recordings release];
    [super dealloc];
}

- (NSString *)accessibilityLabel { return @"Recordings"; }

- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [recordings count]) return nil;
    LWRecording *rec = [recordings objectAtIndex:i];
    return [NSString stringWithFormat:@"%@, %@, %@, %@",
        [rec programTitle] ?: [rec channelName] ?: @"Recording",
        [rec channelName] ?: @"",
        [rec formattedDuration] ?: @"",
        [rec formattedByteSize] ?: @""];
}

- (void)reloadRecordings:(NSArray *)list selectedId:(NSString *)selId {
    [recordings release];
    recordings = [(list ?: [NSArray array]) copy];
    NSMutableArray *keys = [NSMutableArray arrayWithCapacity:[recordings count]];
    for (LWRecording *r in recordings) {
        [keys addObject:[r recordingId] ?: @""];
    }
    NSString *targetSel = selId;
    if (!targetSel && [keys count]) targetSel = [keys objectAtIndex:0];
    CGFloat totalH = LMSpace2 + [recordings count] * kLWRecordingRowHeight + LMSpace2;
    NSSize parentSz = [[self superview] bounds].size;
    [self setFrameSize:NSMakeSize(MAX(120.0, parentSz.width), MAX(parentSz.height, totalH))];
    [self publishRows:keys selected:targetSel];
}

- (LWRecording *)selectedRecording {
    NSUInteger idx = [[rowSelection indexes] firstIndex];
    return idx < [recordings count] ? [recordings objectAtIndex:idx] : nil;
}

- (NSRect)rectForRow:(NSUInteger)i {
    if (i >= [recordings count]) return NSZeroRect;
    return NSMakeRect(LMSpace3, LMSpace2 + i * kLWRecordingRowHeight,
                      MAX(1.0, NSWidth([self bounds]) - 2.0 * LMSpace3), kLWRecordingRowHeight);
}

- (BOOL)selectRow:(NSUInteger)i {
    if (i == NSNotFound) {
        [self publishRows:[rowSelection keys] selected:nil];
        return YES;
    }
    if (i >= [recordings count]) return NO;
    LWRecording *rec = [recordings objectAtIndex:i];
    [self publishRows:[rowSelection keys] selected:[rec recordingId]];
    [[controller rootView]->recordingsView reloadData];
    return YES;
}

- (BOOL)activateRow:(NSUInteger)i {
    if (![self selectRow:i]) return NO;
    [controller playRecording:[recordings objectAtIndex:i]];
    return YES;
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    for (NSUInteger i = 0; i < [recordings count]; i++) {
        if (!NSPointInRect(p, [self rectForRow:i])) continue;
        [self lumenAccessibilityFocusAtIndex:i];
        if ([event clickCount] == 2) [self activateRow:i];
        else [self selectRow:i];
        return;
    }
}

- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    unichar k = [chars length] ? [chars characterAtIndex:0] : 0;
    if (k == NSDeleteCharacter || k == NSDeleteFunctionKey) {
        [controller trashSelectedRecording:self];
        return;
    }
    [super keyDown:event];
}

- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.canvas) setFill];
    NSRectFill(dirty);

    if (![recordings count]) {
        NSRect r = NSInsetRect([self visibleRect], LMSpace4, LMSpace4);
        LMDrawLabel(@"No recordings yet", NSMakeRect(NSMinX(r), NSMinY(r), NSWidth(r), 22.0),
            LMFont(LMTypeBodySize, YES), LMRawColor(p.ink));
        [@"Choose Record while you watch a channel. It keeps recording when you change channels or close the window."
            drawInRect:NSMakeRect(NSMinX(r), NSMinY(r) + 26.0, NSWidth(r), 60.0)
            withAttributes:LWWrappedText(LMTypeLabelSize, NO, LMRawColor(p.mutedStrong), NSLeftTextAlignment)];
        return;
    }

    for (NSUInteger i = 0; i < [recordings count]; i++) {
        NSRect r = [self rectForRow:i];
        if (!NSIntersectsRect(dirty, r)) continue;
        [self drawSelectionForRow:i inRect:NSInsetRect(r, 0.0, 2.0)];

        LWRecording *rec = [recordings objectAtIndex:i];
        BOOL selected = [[rowSelection indexes] containsIndex:i];
        NSString *title = [[rec programTitle] length] ? [rec programTitle] : ([rec channelName] ?: @"Recording");
        NSString *sub = [NSString stringWithFormat:@"%@ · %@",
            [rec channelName] ?: @"Channel", [rec formattedStartedAt] ?: @""];

        NSString *why = [rec status] == LWRecordingActive ? nil : [rec errorMessage];
        if ([why length]) sub = [sub stringByAppendingFormat:@" · %@", why];

        NSString *badgeText = [why length] ? @"Stopped early" : @"Saved";
        unsigned int badgeColor = p.success;
        if ([rec status] == LWRecordingActive) { badgeText = @"Recording…"; badgeColor = p.critical; }
        else if ([rec status] == LWRecordingFailed) { badgeText = @"Nothing saved"; badgeColor = p.critical; }
        else if ([rec status] == LWRecordingCanceled) { badgeText = @"Canceled"; badgeColor = p.mutedStrong; }

        NSString *metrics = [NSString stringWithFormat:@"%@ · %@",
            [rec formattedDuration] ?: @"0:00", [rec formattedByteSize] ?: @"0 B"];

        CGFloat rightX = NSMaxX(r) - LMSpace3;
        NSDictionary *bAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(LMTypeCaptionSize, YES), NSFontAttributeName, nil];
        CGFloat badgeW = ceil([badgeText sizeWithAttributes:bAttrs].width) + 16.0;
        NSRect badgeR = NSMakeRect(rightX - badgeW, NSMinY(r) + 10.0, badgeW, 20.0);
        [LMRawColor(LMMixHex(p.controlBg, badgeColor, p.dark ? 0.24 : 0.12)) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:badgeR xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
        LMDrawLabel(badgeText, NSMakeRect(NSMinX(badgeR) + 8.0, NSMinY(badgeR) + 2.0, badgeW - 16.0, 16.0),
            LMFont(LMTypeCaptionSize, YES), LMRawColor(badgeColor));

        LMDrawLabel(metrics, NSMakeRect(rightX - 180.0, NSMinY(r) + 33.0, 180.0, 16.0),
            LMFont(LMTypeCaptionSize, NO), LMRawColor(p.mutedStrong));

        CGFloat textW = MAX(40.0, NSMinX(badgeR) - LMSpace3 - (NSMinX(r) + LMSpace3));
        LMDrawLabel(title, NSMakeRect(NSMinX(r) + LMSpace3, NSMinY(r) + 8.0, textW, 22.0),
            LMFont(LMTypeBodySize, selected), LMRawColor(selected ? p.accentText : p.ink));
        LMDrawLabel(sub, NSMakeRect(NSMinX(r) + LMSpace3, NSMinY(r) + 31.0, MAX(40.0, rightX - 190.0 - NSMinX(r) - LMSpace3), 18.0),
            LMFont(LMTypeCaptionSize, NO), LMRawColor(p.mutedStrong));
    }
}
@end

@implementation LWRecordingsContainerView
- (BOOL)isFlipped { return YES; }

- (id)initWithFrame:(NSRect)frame controller:(LWWatchController *)ctrl {
    if ((self = [super initWithFrame:frame])) {
        controller = ctrl;

        summaryLabel = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
        [summaryLabel setEditable:NO];
        [summaryLabel setSelectable:NO];
        [summaryLabel setBezeled:NO];
        [summaryLabel setDrawsBackground:NO];
        [summaryLabel setFont:LMFont(LMTypeLabelSize, YES)];
        [self addSubview:summaryLabel];

        playBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [playBtn setPrimary:YES];
        [playBtn setIcon:LMIconPlay];
        [playBtn setTarget:ctrl];
        [playBtn setAction:@selector(playSelectedRecording:)];
        [self addSubview:playBtn];

        stopBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [stopBtn setOutlined:YES];
        [stopBtn setIcon:LMIconStop];
        [stopBtn setTarget:ctrl];
        [stopBtn setAction:@selector(stopActiveRecording:)];
        [self addSubview:stopBtn];

        revealBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [revealBtn setOutlined:YES];
        [revealBtn setIcon:LMIconFolder];
        [revealBtn setTarget:ctrl];
        [revealBtn setAction:@selector(revealSelectedRecording:)];
        [self addSubview:revealBtn];

        trashBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [trashBtn setOutlined:YES];
        [trashBtn setIcon:LMIconTrash];
        [trashBtn setTarget:ctrl];
        [trashBtn setAction:@selector(trashSelectedRecording:)];
        [self addSubview:trashBtn];

        listView = [[[LWRecordingsListView alloc] initWithFrame:NSZeroRect] autorelease];
        listView->controller = ctrl;

        scrollView = [[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
        [scrollView setBorderType:NSNoBorder];
        [scrollView setHasVerticalScroller:YES];
        [scrollView setDrawsBackground:NO];
        [scrollView setDocumentView:listView];
        [self addSubview:scrollView];

        [self refreshTheme];
    }
    return self;
}

- (void)refreshTheme {
    LMPalette p = LMPaletteCurrent();
    [summaryLabel setTextColor:LMRawColor(p.ink)];
    [playBtn configure:@"Play selected recording" label:@"Play Recording" selected:NO palette:p];
    [stopBtn configure:@"Stop active recording" label:@"Stop Recording" selected:NO palette:p];
    [revealBtn configure:@"Reveal recording in Files" label:@"Reveal in Files" selected:NO palette:p];
    [trashBtn configure:@"Move recording to Trash" label:@"Move to Trash" selected:NO palette:p];
    [listView setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
}

- (void)layoutSubviews {
    NSRect b = [self bounds];
    CGFloat w = NSWidth(b);
    BOOL compact = (w < 620.0);
    CGFloat barH = compact ? 76.0 : 44.0;

    [playBtn setTitle:(w < 460.0) ? @"Play" : @"Play Recording"];
    [stopBtn setTitle:(w < 460.0) ? @"Stop" : @"Stop Recording"];
    [revealBtn setTitle:(w < 460.0) ? @"Reveal" : @"Reveal in Files"];
    [trashBtn setTitle:(w < 460.0) ? @"Trash" : @"Move to Trash"];

    if (compact) {
        [summaryLabel setFrame:NSMakeRect(LMSpace3, 8.0, MAX(40.0, w - 2.0 * LMSpace3), 20.0)];
        CGFloat y2 = 34.0;
        CGFloat x = LMSpace2;
        CGFloat bw = (w < 460.0) ? 72.0 : 120.0;
        [playBtn setFrame:NSMakeRect(x, y2, bw, 32.0)]; x += bw + LMSpace1;
        if (![stopBtn isHidden]) {
            [stopBtn setFrame:NSMakeRect(x, y2, bw, 32.0)]; x += bw + LMSpace1;
        }
        [revealBtn setFrame:NSMakeRect(x, y2, bw, 32.0)]; x += bw + LMSpace1;
        [trashBtn setFrame:NSMakeRect(x, y2, bw, 32.0)];
    } else {
        CGFloat rx = w - LMSpace3;
        rx -= 142.0;
        [trashBtn setFrame:NSMakeRect(rx, 6.0, 142.0, 32.0)];
        rx -= (LMSpace2 + 146.0);
        [revealBtn setFrame:NSMakeRect(rx, 6.0, 146.0, 32.0)];
        if (![stopBtn isHidden]) {
            rx -= (LMSpace2 + 146.0);
            [stopBtn setFrame:NSMakeRect(rx, 6.0, 146.0, 32.0)];
        }
        rx -= (LMSpace2 + 146.0);
        [playBtn setFrame:NSMakeRect(rx, 6.0, 146.0, 32.0)];
        [summaryLabel setFrame:NSMakeRect(LMSpace3, 12.0, MAX(40.0, rx - LMSpace3 - LMSpace2), 20.0)];
    }

    [scrollView setFrame:NSMakeRect(0.0, barH, w, MAX(0.0, NSHeight(b) - barH))];
    NSSize cs = [scrollView contentSize];
    if (cs.width > 0.0) {
        [listView setFrameSize:NSMakeSize(cs.width, MAX(cs.height, NSHeight([listView frame])))];
    }
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    (void)oldSize;
    [self layoutSubviews];
}

- (void)reloadData {
    NSArray *recs = [controller->library recordings];
    LWRecording *prev = [listView selectedRecording];
    [listView reloadRecordings:recs selectedId:[prev recordingId]];

    LWRecording *sel = [listView selectedRecording];
    BOOL isRec = [controller->recorder isRecording];
    [stopBtn setHidden:!isRec];
    [playBtn setEnabled:(sel != nil && [[sel filePath] length] > 0)];
    [revealBtn setEnabled:(sel != nil && [[sel filePath] length] > 0)];
    [trashBtn setEnabled:(sel != nil && [sel status] != LWRecordingActive)];

    NSUInteger count = [recs count];
    [summaryLabel setStringValue:[NSString stringWithFormat:@"%lu %@",
        (unsigned long)count, count == 1 ? @"recording" : @"recordings"]];
    [self refreshTheme];
    [self layoutSubviews];
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.headerBg) setFill];
    CGFloat barH = (NSWidth([self bounds]) < 620.0) ? 76.0 : 44.0;
    NSRectFill(NSMakeRect(0.0, 0.0, NSWidth([self bounds]), barH));
    [LMRawColor(p.border) setFill];
    NSRectFill(NSMakeRect(0.0, barH - 1.0, NSWidth([self bounds]), 1.0));
}
@end

// =====================================================================

@implementation LWSourceSheetView
- (BOOL)isFlipped { return YES; }

- (NSTextField *)makeCaptionLabel:(NSString *)text {
    NSTextField *lbl = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [lbl setEditable:NO];
    [lbl setSelectable:NO];
    [lbl setBezeled:NO];
    [lbl setDrawsBackground:NO];
    [lbl setFont:LMFont(LMTypeLabelSize, YES)];
    [lbl setStringValue:text];
    [panel addSubview:lbl];
    return lbl;
}

- (LMLabeledField *)makeInputWithLabel:(NSTextField *)lbl placeholder:(NSString *)ph {
    LMLabeledField *f = [[[LMLabeledField alloc] initWithFrame:NSZeroRect] autorelease];
    [f setDrawsBackground:YES];
    [f setFont:LMFont(LMTypeLabelSize, NO)];
    [[f cell] setPlaceholderString:ph];
    [f setFieldLabel:lbl];
    [f setDelegate:self];
    [panel addSubview:f];
    return f;
}

- (id)initWithFrame:(NSRect)frame controller:(LWWatchController *)ctrl {
    if ((self = [super initWithFrame:frame])) {
        controller = ctrl;
        panel = [[[LWFlippedView alloc] initWithFrame:NSZeroRect] autorelease];
        [self addSubview:panel];

        headingLabel = [self makeCaptionLabel:@"Add Your Own Channels"];
        [headingLabel setFont:LMFont(LMTypeHeadingSize, YES)];

        nameLabel = [self makeCaptionLabel:@"Name (Optional)"];
        nameField = [self makeInputWithLabel:nameLabel placeholder:@"Watch picks one if you leave this empty"];

        m3uLabel = [self makeCaptionLabel:@"Link or File"];
        m3uField = [self makeInputWithLabel:m3uLabel placeholder:@"Paste the link from your TV provider"];
        m3uBrowseBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [m3uBrowseBtn setOutlined:YES];
        [m3uBrowseBtn setTarget:self];
        [m3uBrowseBtn setAction:@selector(browseM3U:)];
        [panel addSubview:m3uBrowseBtn];

        epgLabel = [self makeCaptionLabel:@"TV Guide (Optional)"];
        epgField = [self makeInputWithLabel:epgLabel placeholder:@"Only if you were given a separate link for it"];
        epgBrowseBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [epgBrowseBtn setOutlined:YES];
        [epgBrowseBtn setTarget:self];
        [epgBrowseBtn setAction:@selector(browseEPG:)];
        [panel addSubview:epgBrowseBtn];

        errorLabel = [self makeCaptionLabel:@""];
        [errorLabel setFont:LMFont(LMTypeCaptionSize, NO)];

        directorySwitchBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [directorySwitchBtn setOutlined:YES];
        [directorySwitchBtn setTarget:ctrl];
        [directorySwitchBtn setAction:@selector(showDirectorySheet:)];
        [panel addSubview:directorySwitchBtn];

        removeBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        // Removes the source and its channels at once: the destructive alternative to Save.
        [removeBtn setOutlined:YES];
        [removeBtn setDestructive:YES];
        [removeBtn setTarget:self];
        [removeBtn setAction:@selector(removeEditingSourceAction:)];
        [removeBtn setHidden:YES];
        [panel addSubview:removeBtn];

        cancelBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [cancelBtn setOutlined:YES];
        [cancelBtn setTarget:self];
        [cancelBtn setAction:@selector(cancelAction:)];
        [panel addSubview:cancelBtn];

        submitBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [submitBtn setPrimary:YES];
        [submitBtn setTarget:self];
        [submitBtn setAction:@selector(submitAction:)];
        [panel addSubview:submitBtn];

        [nameField setNextKeyView:m3uField];
        [m3uField setNextKeyView:m3uBrowseBtn];
        [m3uBrowseBtn setNextKeyView:epgField];
        [epgField setNextKeyView:epgBrowseBtn];
        [epgBrowseBtn setNextKeyView:directorySwitchBtn];
        [directorySwitchBtn setNextKeyView:cancelBtn];
        [removeBtn setNextKeyView:cancelBtn];
        [cancelBtn setNextKeyView:submitBtn];
        [submitBtn setNextKeyView:nameField];

        [self syncTheme];
    }
    return self;
}

- (void)dealloc {
    [editingSource release];
    [previousResponder release];
    [super dealloc];
}

- (void)updateNamePlaceholder {
    NSString *m3u = [[[m3uField currentValue] ?: @"" stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] retain];
    if ([m3u length]) {
        NSString *autoName = [LWSource suggestedNameForM3ULocation:m3u];
        if ([autoName length] && ![autoName isEqualToString:@"Playlist"]) {
            [[nameField cell] setPlaceholderString:[NSString stringWithFormat:@"%@", autoName]];
            [m3u release];
            return;
        }
    }
    [m3u release];
    [[nameField cell] setPlaceholderString:@"Watch picks one if you leave this empty"];
}

- (void)syncTheme {
    LMPalette p = LMPaletteCurrent();
    BOOL isEdit = (editingSource != nil);
    [headingLabel setStringValue:isEdit ? @"Edit Channel List" : @"Add Your Own Channels"];
    [nameLabel setStringValue:isEdit ? @"Name" : @"Name (Optional)"];
    [headingLabel setTextColor:LMRawColor(p.ink)];
    [nameLabel setTextColor:LMRawColor(p.ink)];
    [m3uLabel setTextColor:LMRawColor(p.ink)];
    [epgLabel setTextColor:LMRawColor(p.ink)];
    [errorLabel setTextColor:LMRawColor(p.critical)];

    for (LMLabeledField *f in [NSArray arrayWithObjects:nameField, m3uField, epgField, nil]) {
        [f setBackgroundColor:LMRawColor(p.windowBg)];
        [f setTextColor:LMRawColor(p.ink)];
        LMSyncTextFieldEditor(f);
    }
    [m3uBrowseBtn configure:@"Choose a file with channels" label:@"Browse…" selected:NO palette:p];
    [epgBrowseBtn configure:@"Choose a file with a TV guide" label:@"Browse…" selected:NO palette:p];
    [directorySwitchBtn setHidden:isEdit];
    [removeBtn setHidden:!isEdit];
    [epgBrowseBtn setNextKeyView:isEdit ? removeBtn : directorySwitchBtn];
    [directorySwitchBtn configure:@"Find free channels" label:@"Free Channels…" selected:NO palette:p];
    [removeBtn configure:@"Remove this channel list" label:@"Remove" selected:NO palette:p];
    [cancelBtn configure:@"Cancel" label:@"Cancel" selected:NO palette:p];
    [submitBtn configure:isEdit ? @"Save changes" : @"Add channels"
                   label:isEdit ? @"Save" : @"Add"
                selected:NO
                 palette:p];
    [self setNeedsDisplay:YES];
}

- (void)configureForAdd {
    [editingSource release];
    editingSource = nil;
    [self resetFields];
    [self updateNamePlaceholder];
    [self syncTheme];
}

- (void)configureForEditSource:(LWSource *)source {
    [source retain];
    [editingSource release];
    editingSource = source;
    [nameField setStringValue:[source name] ?: @""];
    [m3uField setStringValue:[source m3uLocation] ?: @""];
    [epgField setStringValue:[source epgLocation] ?: @""];
    [errorLabel setStringValue:@""];
    [self updateNamePlaceholder];
    [self syncTheme];
}

- (void)resetFields {
    [nameField setStringValue:@""];
    [m3uField setStringValue:@""];
    [epgField setStringValue:@""];
    [errorLabel setStringValue:@""];
    [self updateNamePlaceholder];
}

- (void)focusFirstField {
    [[self window] makeFirstResponder:editingSource ? nameField : m3uField];
}

- (void)controlTextDidChange:(NSNotification *)note {
    if ([[errorLabel stringValue] length]) [errorLabel setStringValue:@""];
    if ([note object] == m3uField) {
        [self updateNamePlaceholder];
        [nameField setNeedsDisplay:YES];
    }
}

- (void)removeEditingSourceAction:(id)sender {
    (void)sender;
    LWSource *target = [[editingSource retain] autorelease];
    [controller dismissSourceSheet:self];
    if (target) [controller removeSource:target];
}

- (void)browseM3U:(id)sender {
    (void)sender;
    NSOpenPanel *panelOpen = [NSOpenPanel openPanel];
    [panelOpen setCanChooseFiles:YES];
    [panelOpen setCanChooseDirectories:NO];
    [panelOpen setAllowsMultipleSelection:NO];
    [panelOpen setAllowedFileTypes:[NSArray arrayWithObjects:@"m3u", @"m3u8", @"ts", nil]];
    if ([panelOpen runModal] == NSOKButton && [[panelOpen filenames] count]) {
        [m3uField setStringValue:[[panelOpen filenames] objectAtIndex:0]];
        [errorLabel setStringValue:@""];
        [self updateNamePlaceholder];
    }
}

- (void)browseEPG:(id)sender {
    (void)sender;
    NSOpenPanel *panelOpen = [NSOpenPanel openPanel];
    [panelOpen setCanChooseFiles:YES];
    [panelOpen setCanChooseDirectories:NO];
    [panelOpen setAllowsMultipleSelection:NO];
    [panelOpen setAllowedFileTypes:[NSArray arrayWithObjects:@"xml", @"gz", nil]];
    if ([panelOpen runModal] == NSOKButton && [[panelOpen filenames] count]) {
        [epgField setStringValue:[[panelOpen filenames] objectAtIndex:0]];
        [errorLabel setStringValue:@""];
    }
}

- (void)cancelAction:(id)sender {
    (void)sender;
    [controller dismissSourceSheet:self];
}

- (void)submitAction:(id)sender {
    (void)sender;
    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *name = [[nameField currentValue] stringByTrimmingCharactersInSet:ws];
    NSString *m3u = [[m3uField currentValue] stringByTrimmingCharactersInSet:ws];
    NSString *epg = [[epgField currentValue] stringByTrimmingCharactersInSet:ws];

    if (![m3u length]) {
        [errorLabel setStringValue:@"Paste a link, or choose a file."];
        [[self window] makeFirstResponder:m3uField];
        return;
    }

    // "example.com/tv" is how people say an address.
    if ([m3u rangeOfString:@"://"].location == NSNotFound && ![m3u hasPrefix:@"/"] && ![m3u hasPrefix:@"~"] &&
        [m3u rangeOfString:@"."].location != NSNotFound) {
        m3u = [@"https://" stringByAppendingString:m3u];
    }

    if (![name length]) {
        name = [LWSource suggestedNameForM3ULocation:m3u];
    }

    if (editingSource) {
        NSString *oldM3U = [editingSource m3uLocation] ?: @"";
        NSString *oldEPG = [editingSource epgLocation] ?: @"";
        BOOL urlsChanged = (![oldM3U isEqualToString:m3u] || ![oldEPG isEqualToString:epg]);
        [editingSource setName:name];
        [editingSource setM3uLocation:m3u];
        [editingSource setEpgLocation:[epg length] ? epg : nil];
        if (urlsChanged) [editingSource setAutoEPGLocation:nil];
        [controller->library addOrUpdateSource:editingSource];
        LWSource *updated = [[editingSource retain] autorelease];
        [controller dismissSourceSheet:self];
        if (urlsChanged) {
            [controller refreshSingleSource:updated];
        } else {
            [controller reloadAllData];
            [controller showToast:[NSString stringWithFormat:@"Renamed to “%@”", name]];
            [controller checkpointSoon];
        }
        return;
    }

    NSString *srcId = [[NSUUID UUID] UUIDString];
    LWSource *src = [LWSource sourceWithId:srcId
                                      name:name
                               m3uLocation:m3u
                               epgLocation:[epg length] ? epg : nil];
    [controller->library addOrUpdateSource:src];
    [controller dismissSourceSheet:self];
    [controller refreshSingleSource:src];
}

- (void)layoutSubviews {
    NSRect b = [self bounds];
    CGFloat pw = MIN(480.0, MAX(280.0, NSWidth(b) - 32.0));
    CGFloat pad = 20.0;
    CGFloat fw = pw - 2.0 * pad;
    BOOL stackedButtons = (fw < 148.0 + 88.0 + 116.0 + 16.0);
    CGFloat ph = stackedButtons ? 370.0 : 332.0;
    CGFloat px = round((NSWidth(b) - pw) * 0.5);
    [panel setFrame:NSMakeRect(px, 0.0, pw, ph)];

    CGFloat y = 18.0;

    [headingLabel setFrame:NSMakeRect(pad, y, fw, 24.0)]; y += 34.0;
    [nameLabel setFrame:NSMakeRect(pad, y, fw, 18.0)]; y += 22.0;
    [nameField setFrame:NSMakeRect(pad, y, fw, 32.0)]; y += 42.0;

    [m3uLabel setFrame:NSMakeRect(pad, y, fw, 18.0)]; y += 22.0;
    [m3uField setFrame:NSMakeRect(pad, y, MAX(40.0, fw - 92.0), 32.0)];
    [m3uBrowseBtn setFrame:NSMakeRect(pad + fw - 84.0, y, 84.0, 32.0)]; y += 42.0;

    [epgLabel setFrame:NSMakeRect(pad, y, fw, 18.0)]; y += 22.0;
    [epgField setFrame:NSMakeRect(pad, y, MAX(40.0, fw - 92.0), 32.0)];
    [epgBrowseBtn setFrame:NSMakeRect(pad + fw - 84.0, y, 84.0, 32.0)]; y += 40.0;

    [errorLabel setFrame:NSMakeRect(pad, y, fw, 20.0)]; y += 28.0;

    if (!stackedButtons) {
        [directorySwitchBtn setFrame:NSMakeRect(pad, y, 148.0, 32.0)];
        [removeBtn setFrame:NSMakeRect(pad, y, 136.0, 32.0)];
        [submitBtn setFrame:NSMakeRect(pw - pad - 116.0, y, 116.0, 32.0)];
        [cancelBtn setFrame:NSMakeRect(pw - pad - 116.0 - 88.0 - 8.0, y, 88.0, 32.0)];
    } else {
        [directorySwitchBtn setFrame:NSMakeRect(pad, y, MIN(148.0, fw), 32.0)];
        [removeBtn setFrame:NSMakeRect(pad, y, MIN(136.0, fw), 32.0)];
        [submitBtn setFrame:NSMakeRect(pw - pad - 116.0, y + 38.0, 116.0, 32.0)];
        [cancelBtn setFrame:NSMakeRect(pw - pad - 116.0 - 88.0 - 8.0, y + 38.0, 88.0, 32.0)];
    }
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    (void)oldSize;
    [self layoutSubviews];
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    if (!NSPointInRect(pt, [panel frame])) {
        [controller dismissSourceSheet:self];
    }
}
- (void)rightMouseDown:(NSEvent *)event { (void)event; }
- (void)otherMouseDown:(NSEvent *)event { (void)event; }
- (void)scrollWheel:(NSEvent *)event { (void)event; }
- (void)mouseMoved:(NSEvent *)event { (void)event; }
- (NSString *)accessibilityRole { return NSAccessibilitySheetRole; }

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    double scrimAlpha = p.dark ? LMOpacityScrimDark : LMOpacityScrimLight;
    [[[NSColor blackColor] colorWithAlphaComponent:scrimAlpha] setFill];
    NSRectFillUsingOperation([self bounds], NSCompositeSourceOver);

    NSRect pr = [panel frame];
    CGFloat r = LMRadiusOverlay;
    NSBezierPath *path = [NSBezierPath bezierPath];
    [path moveToPoint:NSMakePoint(NSMinX(pr), NSMinY(pr))];
    [path lineToPoint:NSMakePoint(NSMaxX(pr), NSMinY(pr))];
    [path lineToPoint:NSMakePoint(NSMaxX(pr), NSMaxY(pr) - r)];
    [path appendBezierPathWithArcWithCenter:NSMakePoint(NSMaxX(pr) - r, NSMaxY(pr) - r)
                                     radius:r startAngle:0.0 endAngle:90.0 clockwise:NO];
    [path lineToPoint:NSMakePoint(NSMinX(pr) + r, NSMaxY(pr))];
    [path appendBezierPathWithArcWithCenter:NSMakePoint(NSMinX(pr) + r, NSMaxY(pr) - r)
                                     radius:r startAngle:90.0 endAngle:180.0 clockwise:NO];
    [path closePath];
    [LMRawColor(p.controlBg) setFill];
    [path fill];
    [LMRawColor(p.border) setStroke];
    [path setLineWidth:1.0];
    [path stroke];
}
@end

// =====================================================================

@implementation LWToastView
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)aPoint {
    (void)aPoint;
    return nil;
}

- (void)dealloc {
    [dismissTimer invalidate];
    [dismissTimer release];
    if (trackingTag) [self removeTrackingRect:trackingTag];
    [message release];
    [super dealloc];
}

- (void)refreshTracking {
    if (trackingTag) { [self removeTrackingRect:trackingTag]; trackingTag = 0; }
    if ([self window] && !NSIsEmptyRect([self bounds])) {
        trackingTag = [self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
    }
}
- (void)resetCursorRects { [super resetCursorRects]; [self refreshTracking]; }
- (void)setFrame:(NSRect)frame { [super setFrame:frame]; if (trackingTag) [self refreshTracking]; }

- (void)scheduleDismiss {
    [dismissTimer invalidate];
    [dismissTimer release];
    dismissTimer = [[NSTimer scheduledTimerWithTimeInterval:LMTimeToast / 1000.0
                                                     target:self
                                                   selector:@selector(timerFired:)
                                                   userInfo:nil
                                                    repeats:NO] retain];
}

- (void)timerFired:(NSTimer *)t {
    (void)t;
    if (hovering) return;
    [self hideNow];
}

- (void)mouseEntered:(NSEvent *)event {
    (void)event;
    hovering = YES;
    [dismissTimer invalidate];
    [dismissTimer release];
    dismissTimer = nil;
}

- (void)mouseExited:(NSEvent *)event {
    (void)event;
    hovering = NO;
    if (![self isHidden]) [self scheduleDismiss];
}

- (CGFloat)heightForWidth:(CGFloat)width {
    NSRect r = [message ?: @"" boundingRectWithSize:NSMakeSize(MAX(40.0, width - 28.0), 1000.0)
                                            options:NSStringDrawingUsesLineFragmentOrigin
                                         attributes:LWWrappedText(LMTypeLabelSize, YES, [NSColor blackColor], NSCenterTextAlignment)];
    return MAX(38.0, ceil(NSHeight(r)) + 18.0);
}

- (void)showMessage:(NSString *)text {
    [message release];
    message = [text copy];
    [self setHidden:![message length]];
    if ([message length]) {
        [self scheduleDismiss];
        [self setNeedsDisplay:YES];
    }
}

- (void)hideNow {
    [dismissTimer invalidate];
    [dismissTimer release];
    dismissTimer = nil;
    if (trackingTag) { [self removeTrackingRect:trackingTag]; trackingTag = 0; }
    hovering = NO;
    [self setHidden:YES];
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    if (![message length]) return;
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 0.5, 0.5)
                                                         xRadius:LMRadiusOverlay
                                                         yRadius:LMRadiusOverlay];
    [LMRawColor(p.controlBg) setFill];
    [pill fill];
    [LMRawColor(p.borderStrong) setStroke];
    [pill setLineWidth:1.0];
    [pill stroke];

    [message drawInRect:NSInsetRect(b, 14.0, 9.0)
         withAttributes:LWWrappedText(LMTypeLabelSize, YES, LMRawColor(p.ink), NSCenterTextAlignment)];
}
@end

// =====================================================================

@implementation LWActivityView
- (BOOL)isFlipped { return YES; }

- (id)initWithFrame:(NSRect)frame controller:(LWWatchController *)ctrl {
    if ((self = [super initWithFrame:frame])) {
        controller = ctrl;
        CGFloat topY = LMHeaderClass() ? LMSizeHeader : 0.0;

        titleLabel = [[[NSTextField alloc] initWithFrame:NSMakeRect(16, topY + 14, 328, 22)] autorelease];
        [titleLabel setEditable:NO];
        [titleLabel setSelectable:NO];
        [titleLabel setBezeled:NO];
        [titleLabel setDrawsBackground:NO];
        [titleLabel setFont:LMFont(LMTypeBodySize, YES)];
        [self addSubview:titleLabel];

        detailLabel = [[[NSTextField alloc] initWithFrame:NSMakeRect(16, topY + 40, 328, 20)] autorelease];
        [detailLabel setEditable:NO];
        [detailLabel setSelectable:NO];
        [detailLabel setBezeled:NO];
        [detailLabel setDrawsBackground:NO];
        [detailLabel setFont:LMFont(LMTypeCaptionSize, NO)];
        [self addSubview:detailLabel];

        openBtn = [[[LMBarButton alloc] initWithFrame:NSMakeRect(16, topY + 78, 132, 32)] autorelease];
        [openBtn setPrimary:YES];
        [openBtn setTarget:ctrl];
        [openBtn setAction:@selector(raisePlayer:)];
        [self addSubview:openBtn];

        stopBtn = [[[LMBarButton alloc] initWithFrame:NSMakeRect(244, topY + 78, 100, 32)] autorelease];
        [stopBtn setOutlined:YES];
        [stopBtn setTarget:ctrl];
        [stopBtn setAction:@selector(stopBackgroundWork:)];
        [self addSubview:stopBtn];

        [self refresh];
    }
    return self;
}

- (void)refresh {
    if (!controller) return;
    LMPalette p = LMPaletteCurrent();
    BOOL rec = [controller->recorder isRecording];
    BOOL play = ([controller->engine isPlaying] || [controller isPlaybackConnecting]);
    LWChannel *ch = [controller playingChannel];
    LWRecording *activeRec = [controller->recorder activeRecording];

    if (rec && activeRec) {
        [titleLabel setStringValue:[NSString stringWithFormat:@"Recording %@", [activeRec channelName] ?: @"Live TV"]];
        [detailLabel setStringValue:[NSString stringWithFormat:@"Duration %@ · %@",
            [activeRec formattedDuration] ?: @"0:00", [activeRec formattedByteSize] ?: @"0 B"]];
    } else if (play) {
        NSString *name = ch ? [ch name] : ([[controller playingRecording] programTitle] ?: @"Playback");
        [titleLabel setStringValue:[NSString stringWithFormat:@"Playing %@", name ?: @"Watch"]];
        [detailLabel setStringValue:@"Live background playback active"];
    } else {
        [titleLabel setStringValue:@"Watch Activity"];
        [detailLabel setStringValue:@"No active playback or recording"];
    }

    [titleLabel setTextColor:LMRawColor(p.ink)];
    [detailLabel setTextColor:LMRawColor(p.mutedStrong)];
    [openBtn configure:@"Open Watch" label:@"Open Watch" selected:NO palette:p];
    [stopBtn configure:@"Stop active work" label:@"Stop" selected:NO palette:p];
    [stopBtn setEnabled:(rec || play)];
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    [LMRawColor(LMPaletteCurrent().windowBg) setFill];
    NSRectFill([self bounds]);
}
@end

// =====================================================================
// LWWatchController
// =====================================================================

@implementation LWWatchController

- (id)initWithStateDirectory:(NSString *)stateDir
         recordingsDirectory:(NSString *)recDir {
    if ((self = [super init])) {
        stateDirectory = [stateDir copy];
        recordingsDirectory = [recDir copy];
        moviePositions = [[NSMutableDictionary alloc] init];
        library = [[LWLibrary alloc] init];
        fetcher = [[LWSourceFetcher alloc] initWithDelegate:self];
        if (getenv("LUMEN_TV_OFFLINE")) {
            [fetcher setOfflineOnly:YES];
        }
        engine = [[LWStreamEngine alloc] init];
        recorder = [[LWStreamRecorder alloc] init];
        pipSession = [[LWPipSession alloc] init];
        checkpoint = [[LMCheckpoint alloc] initWithPath:[stateDirectory stringByAppendingPathComponent:@"watch.plist"]
                                              byteLimit:64 * 1024 * 1024];

        workingMode = LWModeLive;
        aspectMode = LWAspectFit;
        compactPane = LMList;
        savedGuideRatio = 0.54;
        selectedScope = [@"all" copy];
        searchQuery = [@"" copy];

        [self restoreCheckpointState];
    }
    return self;
}

- (void)cancelPendingChannelOpen {
    if (channelOpenTimer) {
        [channelOpenTimer invalidate];
        [channelOpenTimer release];
        channelOpenTimer = nil;
    }
    [pendingOpenChannelId release];
    pendingOpenChannelId = nil;
}

- (void)shutdownForTermination {
    [self cancelPendingChannelOpen];
    [self flushCheckpointSilently];
    [pollTimer invalidate];
    [pollTimer release];
    pollTimer = nil;
    [fetcher setDelegate:nil];
    [fetcher cancelAll];
    if ([recorder isRecording]) {
        LWRecording *fin = [recorder stopRecordingCanceled:NO];
        if (fin) {
            [library addOrUpdateRecording:fin];
            [self flushCheckpointSilently];
        }
    }
    if (castTargetId) {
        [LMSend cast:LMCastStopCommand() target:nil then:NULL];
        [castTargetId release]; castTargetId = nil;
        [castTargetName release]; castTargetName = nil;
        castPaused = NO;
    }
    [engine stop];
    if (playActivity) {
        [playActivity finish];
        [playActivity release];
        playActivity = nil;
    }
    if (recordActivity) {
        [recordActivity finish];
        [recordActivity release];
        recordActivity = nil;
    }
    LWEndMediaSession((LWMediaSession *)mprisSession);
    mprisSession = NULL;
}

- (void)dealloc {
    [self cancelPendingChannelOpen];
    [self flushCheckpointSilently];
    [pollTimer invalidate];
    [pollTimer release];
    pollTimer = nil;
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    LWEndMediaSession((LWMediaSession *)mprisSession);
    mprisSession = NULL;

    [playActivity finish];
    [playActivity release];
    playActivity = nil;
    [recordActivity finish];
    [recordActivity release];
    recordActivity = nil;

    [fetcher setDelegate:nil];
    [fetcher cancelAll];
    [fetcher release];
    if (castTargetId) {
        [LMSend cast:LMCastStopCommand() target:nil then:NULL];
        [castTargetId release]; castTargetId = nil;
        [castTargetName release]; castTargetName = nil;
        castPaused = NO;
    }
    [engine stop];
    [engine release];
    if ([recorder isRecording]) [recorder stopRecordingCanceled:NO];
    [recorder release];
    [library release];
    [checkpoint release];

    [selectedScope release];
    [selectedChannelId release];
    [playingChannelId release];
    [playingRecordingId release];
    [playingMoviePath release];
    [playingMovieRevision release];
    [castTargetId release];
    [castTargetName release];
    [moviePositions release];
    [searchQuery release];
    [languageFilter release];
    [languageChoicesFor release];
    [cachedFilterLanguage release];
    [preSearchChannelId release];
    [cachedFilteredChannels release];
    [cachedFilterScope release];
    [cachedFilterQuery release];
    [recordingsDirectory release];
    [stateDirectory release];

    [activityWindow setDelegate:nil];
    [activityWindow release];
    [pipWindow setDelegate:nil];
    [pipWindow release];
    [pipSession release];
    [movieWindow setDelegate:nil];
    [movieWindow release];
    [mainWindow setDelegate:nil];
    [mainWindow release];
    [super dealloc];
}

- (LWRootView *)rootView {
    NSView *cv = [mainWindow contentView];
    if ([cv isKindOfClass:[LWRootView class]]) return (LWRootView *)cv;
    if ([cv respondsToSelector:@selector(surface)]) {
        id s = [cv performSelector:@selector(surface)];
        if ([s isKindOfClass:[LWRootView class]]) return (LWRootView *)s;
    }
    if ([cv isKindOfClass:[NSScrollView class]]) {
        id doc = [(NSScrollView *)cv documentView];
        if ([doc isKindOfClass:[LWRootView class]]) return (LWRootView *)doc;
        if ([doc isKindOfClass:[NSView class]]) {
            for (NSView *sub in [(NSView *)doc subviews]) {
                if ([sub isKindOfClass:[LWRootView class]]) return (LWRootView *)sub;
            }
        }
    }
    return nil;
}

- (LMDocumentWindow *)mainWindow { return mainWindow; }
- (LWLibrary *)library { return library; }
- (LWStreamEngine *)engine { return engine; }
- (LWStreamRecorder *)recorder { return recorder; }

- (NSString *)channelsCacheFilePath {
    return [stateDirectory length]
        ? [stateDirectory stringByAppendingPathComponent:@"channels-cache.json"]
        : nil;
}

- (void)writeChannelsCacheIfNeeded {
    NSUInteger curRev = [library channelsPersistRevision];
    if (curRev == savedChannelsPersistRevision) return;
    NSString *cachePath = [self channelsCacheFilePath];
    if (![cachePath length]) return;
    NSData *jsonData = [library channelsCacheJSONData];
    if ([jsonData length] && LMWriteCheckpoint(jsonData, cachePath)) {
        savedChannelsPersistRevision = curRev;
    }
}

- (NSDictionary *)snapshotDictionary {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    if ([moviePositions count]) {
        [d setObject:[[moviePositions copy] autorelease] forKey:@"moviePositions"];
    }
    NSDictionary *libDict = [library metadataCheckpointDictionary];
    if (libDict) [d setObject:libDict forKey:@"library"];
    if (selectedScope) [d setObject:selectedScope forKey:@"selectedScope"];
    if (selectedChannelId) [d setObject:selectedChannelId forKey:@"selectedChannelId"];
    if (languageFilter) [d setObject:languageFilter forKey:@"languageFilter"];
    [d setObject:[NSNumber numberWithInt:(int)workingMode] forKey:@"workingMode"];
    [d setObject:[NSNumber numberWithInt:(int)aspectMode] forKey:@"aspectMode"];
    // A movie can open without creating the library. Keep the old settings
    // until that window has had a chance to migrate them to LumenKit.
    if (!mainWindow) {
        [d setObject:[NSNumber numberWithBool:!legacySidebar.navigationHidden] forKey:@"prefersSidebar"];
        [d setObject:[NSNumber numberWithDouble:legacySidebar.navigationWidth] forKey:@"navWidth"];
        [d setObject:[NSNumber numberWithDouble:legacySidebar.listWidth] forKey:@"listWidth"];
    }
    [d setObject:[NSNumber numberWithDouble:(double)savedGuideRatio] forKey:@"guideSplitRatio"];
    [d setObject:[NSNumber numberWithDouble:[engine volume]] forKey:@"volume"];
    [d setObject:[NSNumber numberWithBool:[engine isMuted]] forKey:@"muted"];
    if (mainWindow) {
        [d setObject:[mainWindow utilityGeometry] forKey:@"geometry"];
    }
    return d;
}

- (void)restoreCheckpointState {
    NSDictionary *saved = [checkpoint restore];
    if (![saved isKindOfClass:[NSDictionary class]]) return;
    id savedMovies = [saved objectForKey:@"moviePositions"];
    if ([savedMovies isKindOfClass:[NSDictionary class]] && [savedMovies count] <= 100) {
        for (NSString *path in savedMovies) {
            id entry = [savedMovies objectForKey:path];
            if ([entry isKindOfClass:[NSDictionary class]] &&
                [[entry objectForKey:@"seconds"] isKindOfClass:[NSNumber class]] &&
                [[entry objectForKey:@"revision"] isKindOfClass:[NSString class]] &&
                [[entry objectForKey:@"updated"] isKindOfClass:[NSDate class]]) {
                [moviePositions setObject:entry forKey:path];
            }
        }
    }
    id libDict = [saved objectForKey:@"library"];
    if ([libDict isKindOfClass:[NSDictionary class]]) {
        [library restoreFromCheckpointDictionary:libDict];
        if (![(NSDictionary *)libDict objectForKey:@"channels"]) {
            NSString *cachePath = [self channelsCacheFilePath];
            NSData *jsonData = [cachePath length] ? [NSData dataWithContentsOfFile:cachePath] : nil;
            if ([jsonData length]) {
                [library restoreChannelsFromJSONData:jsonData];
            }
        }
        savedChannelsPersistRevision = [library channelsPersistRevision];
    }
    id scope = [saved objectForKey:@"selectedScope"];
    if ([scope isKindOfClass:[NSString class]] && [scope length]) {
        [selectedScope release];
        selectedScope = [scope copy];
    }
    id spoken = [saved objectForKey:@"languageFilter"];
    if ([spoken isKindOfClass:[NSString class]] && [spoken length]) languageFilter = [spoken copy];
    id selCh = [saved objectForKey:@"selectedChannelId"];
    if ([selCh isKindOfClass:[NSString class]] && [selCh length]) {
        [selectedChannelId release];
        selectedChannelId = [selCh copy];
    }
    id asp = [saved objectForKey:@"aspectMode"];
    if ([asp isKindOfClass:[NSNumber class]]) {
        int v = [asp intValue];
        if (v >= LWAspectFit && v <= LWAspect4By3) aspectMode = (LWAspectMode)v;
    }
    id sb = [saved objectForKey:@"prefersSidebar"];
    if ([sb isKindOfClass:[NSNumber class]]) legacySidebar.navigationHidden = ![sb boolValue];
    id nw = [saved objectForKey:@"navWidth"];
    if ([nw isKindOfClass:[NSNumber class]]) {
        double v = [nw doubleValue];
        if (isfinite(v) && v >= LMLayoutNavigationMin && v <= 360.0) legacySidebar.navigationWidth = (CGFloat)v;
    }
    id lw = [saved objectForKey:@"listWidth"];
    if ([lw isKindOfClass:[NSNumber class]]) {
        double v = [lw doubleValue];
        if (isfinite(v) && v >= LMLayoutListMin && v <= LMLayoutListMax) legacySidebar.listWidth = (CGFloat)v;
    }
    id gr = [saved objectForKey:@"guideSplitRatio"];
    if ([gr isKindOfClass:[NSNumber class]]) {
        double rv = [gr doubleValue];
        if (isfinite(rv) && rv >= 0.15 && rv <= 0.85) {
            savedGuideRatio = (CGFloat)MIN(0.78, MAX(0.22, rv));
        }
    }
    id vol = [saved objectForKey:@"volume"];
    if ([vol isKindOfClass:[NSNumber class]]) [engine setVolume:[vol doubleValue]];
    id mut = [saved objectForKey:@"muted"];
    if ([mut isKindOfClass:[NSNumber class]]) [engine setMuted:[mut boolValue]];
}

- (void)checkpointSoon {
    if (!checkpointPending) {
        checkpointPending = YES;
        [self performSelector:@selector(writePendingCheckpoint)
                   withObject:nil
                   afterDelay:LMTimeCheckpoint / 1000.0];
    }
}

- (void)writePendingCheckpoint {
    checkpointPending = NO;
    [self rememberMoviePosition];
    [self writeChannelsCacheIfNeeded];
    [checkpoint enqueue:[self snapshotDictionary]];
}

- (void)flushCheckpointSilently {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(writePendingCheckpoint) object:nil];
    checkpointPending = NO;
    [self rememberMoviePosition];
    [self writeChannelsCacheIfNeeded];
    [checkpoint flush:[self snapshotDictionary]];
}

- (void)buildMainWindowIfNeeded {
    if (mainWindow) return;

    NSRect frame = NSMakeRect(0.0, 0.0, 1180.0, 740.0);
    mainWindow = [[LMWatchWindow alloc] initWithContentRect:frame
                                                  styleMask:(NSTitledWindowMask | NSClosableWindowMask |
                                                             NSMiniaturizableWindowMask | NSResizableWindowMask)
                                                    backing:NSBackingStoreBuffered
                                                      defer:NO];
    [mainWindow setTitle:@"Watch"];
    [mainWindow setReleasedWhenClosed:NO];
    [mainWindow setContentMinSize:NSMakeSize(LMLayoutCompactMin, 440.0)];
    [mainWindow setAcceptsMouseMovedEvents:YES];
    [mainWindow setDelegate:self];

    LWRootView *root = [[[LWRootView alloc] initWithFrame:frame] autorelease];
    [mainWindow setContentView:root];

    // Toolbar controls
    root->sidebarBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [root->sidebarBtn setIcon:LMIconColumns];
    [root->sidebarBtn setTarget:self];
    [root->sidebarBtn setAction:@selector(toggleSidebar:)];
    [root addSubview:root->sidebarBtn];

    root->backBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [root->backBtn setIcon:LMIconBack];
    [root->backBtn setTarget:self];
    [root->backBtn setAction:@selector(compactBackAction:)];
    [root addSubview:root->backBtn];

    root->modeSegments = [[[LMSegments alloc] initWithFrame:NSZeroRect
                                                     labels:[NSArray arrayWithObjects:@"Live", @"Guide", @"Recordings", nil]
                                                     target:self
                                                     action:@selector(modeSegmentChanged:)] autorelease];
    [root addSubview:root->modeSegments];

    root->searchField = [[[LMBarField alloc] initWithFrame:NSZeroRect] autorelease];
    [root->searchField setSearchMode:YES];
    [root->searchField setToolTip:@"Search channels & programs (Ctrl+F)"];
    [root->searchField setFont:LMFont(LMTypeLabelSize, NO)];
    [[root->searchField cell] setPlaceholderString:@"Search channels & programs"];
    [root->searchField setDelegate:self];
    [root addSubview:root->searchField];

    root->refreshSpinner = [[[LMLoadingIndicator alloc] initWithFrame:NSMakeRect(0, 0, LMSizeLoading, LMSizeLoading)] autorelease];
    [root->refreshSpinner setLabel:@"Refreshing guide and channels"];
    [root->refreshSpinner setActive:NO];
    [root addSubview:root->refreshSpinner];

    root->refreshBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [root->refreshBtn setIcon:LMIconRefresh];
    [root->refreshBtn setOutlined:YES];
    [root->refreshBtn setTarget:self];
    [root->refreshBtn setAction:@selector(refreshButtonClicked:)];
    [root addSubview:root->refreshBtn];

    root->directoryBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [root->directoryBtn setOutlined:YES];
    [root->directoryBtn setTarget:self];
    [root->directoryBtn setAction:@selector(showDirectorySheet:)];
    [root addSubview:root->directoryBtn];

    root->addSourceBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [root->addSourceBtn setIcon:LMIconPlus];
    [root->addSourceBtn setOutlined:YES];
    [root->addSourceBtn setTarget:self];
    [root->addSourceBtn setAction:@selector(showAddSourceSheet:)];
    [root addSubview:root->addSourceBtn];

    root->recordBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [root->recordBtn setOutlined:YES];
    [root->recordBtn setTarget:self];
    [root->recordBtn setAction:@selector(toggleRecording:)];
    [root addSubview:root->recordBtn];

    // Columns
    root->navList = [[[LWNavListView alloc] initWithFrame:NSZeroRect] autorelease];
    root->navList->controller = self;
    root->navScroll = [[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [root->navScroll setBorderType:NSNoBorder];
    [root->navScroll setHasVerticalScroller:YES];
    [root->navScroll setDrawsBackground:NO];
    [root->navScroll setDocumentView:root->navList];
    [root addSubview:root->navScroll];

    root->channelList = [[[LWChannelListView alloc] initWithFrame:NSZeroRect] autorelease];
    root->channelList->controller = self;
    root->channelScroll = [[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [root->channelScroll setBorderType:NSNoBorder];
    [root->channelScroll setHasVerticalScroller:YES];
    [root->channelScroll setDrawsBackground:NO];
    [root->channelScroll setDocumentView:root->channelList];
    [root addSubview:root->channelScroll];

    // Shared Stage, Transport, Starter, EPG Card & Guide Splitter
    root->starterView = [[[LWStarterCatalogView alloc] initWithFrame:NSZeroRect controller:self] autorelease];
    [root->starterView setHidden:YES];
    [root addSubview:root->starterView];

    root->videoStage = [[[LWVideoStageView alloc] initWithFrame:NSZeroRect] autorelease];
    [root->videoStage setController:self];
    [root addSubview:root->videoStage];

    root->transportBar = [[[LWTransportBarView alloc] initWithFrame:NSZeroRect controller:self mini:NO movie:NO] autorelease];
    [root addSubview:root->transportBar];

    root->epgCard = [[[LWEPGScheduleCardView alloc] initWithFrame:NSZeroRect controller:self] autorelease];
    [root addSubview:root->epgCard];

    root->guideSplitter = [[[LWGuideSplitterView alloc] initWithFrame:NSZeroRect controller:self] autorelease];
    [root->guideSplitter setHidden:YES];
    [root addSubview:root->guideSplitter];

    // Guide & Recordings
    root->guideView = [[[LWGuideGridView alloc] initWithFrame:NSZeroRect controller:self] autorelease];
    [root->guideView setHidden:YES];
    [root addSubview:root->guideView];

    root->recordingsView = [[[LWRecordingsContainerView alloc] initWithFrame:NSZeroRect controller:self] autorelease];
    [root->recordingsView setHidden:YES];
    [root addSubview:root->recordingsView];

    root->miniTransportBar = [[[LWTransportBarView alloc] initWithFrame:NSZeroRect controller:self mini:YES movie:NO] autorelease];
    [root->miniTransportBar setHidden:YES];
    [root addSubview:root->miniTransportBar];

    root->languageChoice = [[[LMChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
    [root->languageChoice setFont:LMFont(LMTypeLabelSize, NO)];
    [root->languageChoice setToolTip:@"Language"];
    [root->languageChoice setShowsNotes:YES];
    [root->languageChoice setTarget:self];
    [root->languageChoice setAction:@selector(chooseLanguage:)];
    [root->languageChoice setHidden:YES];
    [root addSubview:root->languageChoice];

    // Source Sheet, Directory Sheet & Toast
    root->sourceSheet = [[[LWSourceSheetView alloc] initWithFrame:NSZeroRect controller:self] autorelease];
    [root->sourceSheet setHidden:YES];
    [root addSubview:root->sourceSheet];

    root->directorySheet = [[[LWDirectorySheetView alloc] initWithFrame:NSZeroRect controller:self] autorelease];
    [root->directorySheet setHidden:YES];
    [root addSubview:root->directorySheet];

    root->toastView = [[[LWToastView alloc] initWithFrame:NSZeroRect] autorelease];
    [root->toastView setHidden:YES];
    [root addSubview:root->toastView];

    if (LMHeaderClass()) {
        [LMHeaderClass() attachTo:root title:@"Watch"];
    }

    LMSidebarSeed(root,legacySidebar);
    root->controller = self;
    NSDictionary *saved = [checkpoint restore];
    if ([saved isKindOfClass:[NSDictionary class]] && [saved objectForKey:@"geometry"]) {
        [mainWindow restoreUtilityGeometry:[saved objectForKey:@"geometry"]];
    }

    [self startPlaybackServices];
    [self syncAppearance];
    [self reloadAllData];
    [self seedDefaultSourceIfNeeded];
    // Channels kept from before Watch knew about languages.
    if (![fetcher isFetching] && ![self hasLanguages]) [self findLanguages];
}

// Thirty times a second while there is a picture to keep up with, ten while something plays or records out of sight.
// With nothing on, the engine says when it begins.
#define LW_POLL_SHOWING 0.033
#define LW_POLL_RESTING 0.1
#define LW_POLL_IDLE 1.0

- (void)startPlaybackServices {
    if (pollTimer) return;
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(appearanceDidChange:) name:LMAppearanceDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(appearanceDidChange:) name:GSThemeDidActivateNotification object:nil];
    [center addObserver:self selector:@selector(playbackBegins:) name:LWEngineWillBeginNotification object:engine];
    [[LMLifetime shared] handleTerminationOnMainThread];
    mprisSession = LWStartMediaSession(self);
    [self pollEvery:LW_POLL_SHOWING];
}

- (void)playbackBegins:(NSNotification *)note {
    (void)note;
    if (pollTimer) [self pollEvery:LW_POLL_SHOWING];
}

- (void)pollEvery:(NSTimeInterval)seconds {
    if (pollTimer && [pollTimer timeInterval] == seconds) return;
    [pollTimer invalidate];
    [pollTimer release];
    pollTimer = [[NSTimer scheduledTimerWithTimeInterval:seconds target:self
        selector:@selector(pollTick:) userInfo:nil repeats:YES] retain];
}

- (BOOL)isPictureShown {
    if ([self isMovieWindowVisible] && ![movieWindow isMiniaturized]) return YES;
    if (pipMode && [pipWindow isVisible]) return YES;
    LWRootView *root = [self rootView];
    return root && [mainWindow isVisible] && ![mainWindow isMiniaturized] && ![root->videoStage isHidden];
}

- (void)seedDefaultSourceIfNeeded {
    const char *seed = getenv("LUMEN_TV_SEED_M3U");
    if ([[library sources] count] || !seed || !*seed) return;
    NSString *m3uPath = [NSString stringWithUTF8String:seed];
    NSFileManager *files = [NSFileManager defaultManager];
    if (![files fileExistsAtPath:m3uPath]) return;

    const char *epg = getenv("LUMEN_TV_SEED_EPG");
    NSString *epgPath = epg && *epg ? [NSString stringWithUTF8String:epg] : nil;
    if (!epgPath) {
        NSString *folder = [m3uPath stringByDeletingLastPathComponent];
        for (NSString *name in [NSArray arrayWithObjects:@"guide.xml", @"guide.xml.gz", nil]) {
            NSString *candidate = [folder stringByAppendingPathComponent:name];
            if ([files fileExistsAtPath:candidate]) {
                epgPath = candidate;
                break;
            }
        }
    }
    LWSource *source = [LWSource sourceWithId:@"seed-demo" name:@"Demo TV" m3uLocation:m3uPath epgLocation:epgPath];
    [library addOrUpdateSource:source];
    [self refreshSources:nil];
}

- (void)showMainWindow {
    [self buildMainWindowIfNeeded];
    [mainWindow center];
    [mainWindow makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [self layoutViews];
    LWSyncTraySession((LWMediaSession *)mprisSession, self);
    [self focusWorkingPane];
}

- (void)raisePlayer:(id)sender {
    if (pipMode && pipWindow) {
        [self exitPictureInPicture:sender];
        return;
    }
    if (moviePresentation) {
        [self presentMovieWindow];
        return;
    }
    [self buildMainWindowIfNeeded];
    if ([mainWindow isMiniaturized]) [mainWindow deminiaturize:nil];
    [mainWindow makeKeyAndOrderFront:nil];
    [[LMLifetime shared] openWindow:mainWindow];
    [NSApp activateIgnoringOtherApps:YES];
    if (activityWindow && [activityWindow isVisible]) {
        [activityWindow close];
        [[LMLifetime shared] retireWindow:activityWindow];
    }
    LWSyncTraySession((LWMediaSession *)mprisSession, self);
    [self layoutViews];
}

// ---- Appearance & Layout ----

- (void)appearanceDidChange:(NSNotification *)note {
    (void)note;
    [self syncAppearance];
}

- (void)syncAppearance {
    if (movieWindow) [movieWindow->movieView refreshState];
    LWRootView *root = [self rootView];
    if (!root) return;
    LMPalette p = LMPaletteCurrent();

    [root->searchField setBackgroundColor:LMRawColor(p.controlBg)];
    [root->searchField setTextColor:LMRawColor(p.ink)];
    LMSyncTextFieldEditor(root->searchField);

    [root->refreshBtn configure:@"Refresh guide and channels" label:@"" selected:NO palette:p];
    BOOL showDirLabel = (NSWidth([root bounds]) >= 900.0);
    [root->directoryBtn setIcon:showDirLabel ? -1 : LMIconGrid];
    [root->directoryBtn configure:@"Find free channels"
                            label:showDirLabel ? @"Find Channels…" : @""
                         selected:NO
                          palette:p];
    [root->addSourceBtn configure:@"Add your own channels" label:@"Add Link…" selected:NO palette:p];

    [self updateRecordButton:root->recordBtn palette:p];

    [root->modeSegments setSelectedIndex:(NSInteger)workingMode];
    [root->navList setNeedsDisplay:YES];
    [root->channelList setNeedsDisplay:YES];
    [root->videoStage syncControls];
    [root->transportBar refreshState];
    [root->epgCard refreshState];
    [root->guideSplitter setNeedsDisplay:YES];
    [root->guideView refreshTheme];
    [root->recordingsView refreshTheme];
    [root->miniTransportBar refreshState];
    [root->starterView refreshTheme];
    [root->sourceSheet syncTheme];
    [root->directorySheet syncTheme];
    [root->toastView setNeedsDisplay:YES];
    if (pipWindow) {
        LWPipContentView *pv = (LWPipContentView *)[pipWindow contentView];
        if ([pv isKindOfClass:[LWPipContentView class]]) [pv refreshState];
    }
    if (activityWindow) [[self activityContentView] refresh];
    [self layoutViews];
}

- (BOOL)isFirstRun {
    return [[library sources] count] == 0 && !playingMoviePath && [self playingRecording] == nil &&
        [engine state] == LWPlayerStopped && ![self isPlaybackConnecting];
}

- (BOOL)isLoadingFirstChannels {
    return [fetcher isFetching] && ![[library allChannels] count] && [engine state] == LWPlayerStopped;
}

// Why the list is empty, and what to do about it.
- (void)explainNoChannels:(NSString **)title hint:(NSString **)hint {
    NSArray *sources = [library sources];
    if ([searchQuery length]) {
        *title = languageFilter ? [self noChannelsInLanguage:@"found"] : @"No channels found";
        *hint = languageFilter ? @"Try another name or language, or press Esc to clear the search."
                               : @"Try another name, or press Esc to see them all.";
    } else if (![sources count]) {
        *title = @"No channels yet";
        *hint = @"Choose Find Channels to add free TV.";
    } else if (languageFilter && [[library languagesInScope:selectedScope] count]) {
        *title = [self noChannelsInLanguage:@"here"];
        *hint = @"Choose All Languages to see the others.";
    } else if ([[library allChannels] count] && ![selectedScope hasPrefix:@"source:"]) {
        BOOL favorites = [selectedScope isEqualToString:@"favorites"];
        *title = favorites ? @"No favorites yet" : @"Nothing here yet";
        *hint = favorites ? @"Choose the star next to a channel to keep it here."
                          : ([selectedScope isEqualToString:@"recent"] ? @"Channels you watch appear here." : @"Choose another category.");
    } else if ([fetcher isFetching]) {
        *title = @"Getting your channels…";
        *hint = @"This can take a minute the first time.";
    } else {
        NSString *why = nil;
        LWSource *chosen = [selectedScope hasPrefix:@"source:"] ? [library sourceForId:[selectedScope substringFromIndex:7]] : nil;
        if (chosen) sources = [NSArray arrayWithObject:chosen];
        for (LWSource *src in sources) if (!why) why = [src lastError];
        *title = @"Your channels didn’t load";
        *hint = [why length] ? why : @"Choose Refresh to try again.";
    }
}

- (void)layoutViews {
    LWRootView *root = [self rootView];
    if (!root || !root->controller) return;
    NSResponder *before = [mainWindow firstResponder];

    NSRect b = [root bounds];
    CGFloat w = NSWidth(b);
    CGFloat h = NSHeight(b);
    BOOL fullStage = (theatreMode || fullScreenMode);
    BOOL hideToolbar = fullStage;
    root->toolbarHidden = hideToolbar;

    CGFloat headerH = LMHeaderClass() ? LMSizeHeader : 0.0;
    BOOL compactToolbar = (w < 640.0);
    CGFloat tbHeight = compactToolbar ? 84.0 : 44.0;
    if (hideToolbar) {
        root->toolbarRect = NSZeroRect;
    } else {
        root->toolbarRect = NSMakeRect(0.0, headerH, w, tbHeight);
    }

    NSArray *tbControls = [NSArray arrayWithObjects:
        root->sidebarBtn, root->backBtn, root->modeSegments, root->searchField,
        root->refreshSpinner, root->refreshBtn, root->directoryBtn, root->addSourceBtn, root->recordBtn, nil];
    for (NSView *v in tbControls) {
        [v setHidden:hideToolbar];
    }

    if (!hideToolbar) {
        CGFloat y1 = headerH + 6.0;
        CGFloat x = LMSpace2;
        [root->sidebarBtn setFrame:NSMakeRect(x, y1, 32.0, 32.0)];
        x += 36.0;

        // Back button will be toggled below after LMColumns calculates compact collapse
        CGFloat backReserve = 36.0;
        CGFloat segW = (w < 440.0) ? 216.0 : 304.0;
        [root->modeSegments setFrame:NSMakeRect(x + backReserve, y1, segW, 32.0)];

        BOOL isRec = [recorder isRecording];
        [root->directoryBtn setIcon:(w < 900.0) ? LMIconGrid : -1];
        [root->directoryBtn setTitle:(w < 900.0) ? @"" : @"Find Channels…"];
        CGFloat dirW = (w < 900.0) ? 32.0 : 126.0;
        [root->addSourceBtn setTitle:(w < 820.0) ? @"" : @"Add Link…"];
        CGFloat addW = (w < 820.0) ? 32.0 : 112.0;
        CGFloat recW = isRec ? 106.0 : ((w < 460.0) ? 68.0 : 84.0);

        if (compactToolbar) {
            CGFloat rx = w - LMSpace2;
            rx -= recW;
            [root->recordBtn setFrame:NSMakeRect(rx, y1 + 40.0, recW, 32.0)];
            rx -= (LMSpace1 + addW);
            [root->addSourceBtn setFrame:NSMakeRect(rx, y1 + 40.0, addW, 32.0)];
            rx -= (LMSpace1 + dirW);
            [root->directoryBtn setFrame:NSMakeRect(rx, y1 + 40.0, dirW, 32.0)];
            rx -= (LMSpace1 + 32.0);
            [root->refreshBtn setFrame:NSMakeRect(rx, y1 + 40.0, 32.0, 32.0)];
            rx -= (LMSpace1 + LMSizeLoading);
            [root->refreshSpinner setFrame:NSMakeRect(rx, y1 + 46.0, LMSizeLoading, LMSizeLoading)];
            [root->searchField setFrame:NSMakeRect(LMSpace2, y1 + 40.0, MIN(360.0, MAX(60.0, rx - LMSpace2 - LMSpace1)), 32.0)];
        } else {
            CGFloat rx = w - LMSpace2;
            rx -= recW;
            [root->recordBtn setFrame:NSMakeRect(rx, y1, recW, 32.0)];
            rx -= (LMSpace1 + addW);
            [root->addSourceBtn setFrame:NSMakeRect(rx, y1, addW, 32.0)];
            rx -= (LMSpace1 + dirW);
            [root->directoryBtn setFrame:NSMakeRect(rx, y1, dirW, 32.0)];
            rx -= (LMSpace1 + 32.0);
            [root->refreshBtn setFrame:NSMakeRect(rx, y1, 32.0, 32.0)];
            rx -= (LMSpace1 + LMSizeLoading);
            [root->refreshSpinner setFrame:NSMakeRect(rx, y1 + 6.0, LMSizeLoading, LMSizeLoading)];
            CGFloat sx = NSMaxX([root->modeSegments frame]) + LMSpace2;
            CGFloat sw = MIN(280.0, MAX(80.0, rx - sx - LMSpace2));
            [root->searchField setFrame:NSMakeRect(rx - sw - LMSpace2, y1, sw, 32.0)];
        }
    }

    if (![fetcher isFetching]) {
        [root->refreshSpinner setHidden:YES];
    }

    // Until there are channels, the window is one page that asks what to watch.
    BOOL firstRun = !fullStage && workingMode != LWModeRecordings && [self isFirstRun];
    if (!hideToolbar) {
        for (NSView *v in [NSArray arrayWithObjects:root->sidebarBtn, root->searchField, root->refreshBtn,
                                                    root->directoryBtn, root->addSourceBtn, root->recordBtn, nil]) {
            [v setHidden:firstRun];
        }
    }

    CGFloat workTop = fullStage ? 0.0 : (headerH + tbHeight);
    NSRect workRect = NSMakeRect(0.0, workTop, w, MAX(0.0, h - workTop));

    NSRect languageRect = NSZeroRect;
    BOOL hasLanguages = !fullStage && !firstRun && (languageFilter || [self hasLanguages]);
    if (fullStage) {
        LMSidebarSuspend(root);
        [root->sidebarBtn setHidden:YES];
        [root->backBtn setHidden:YES];
        [root->navScroll setHidden:YES];
        [root->channelScroll setHidden:YES];
        [root->starterView setHidden:YES];
        [root->epgCard setHidden:YES];
        [root->guideSplitter setHidden:YES];
        [root->guideView setHidden:YES];
        [root->recordingsView setHidden:YES];
        [root->miniTransportBar setHidden:YES];

        // The controls come and go over the picture, which keeps its size. Captions make room for them.
        CGFloat barHeight = 48.0;
        [root->videoStage setHidden:NO];
        [root->videoStage setFrame:workRect];
        root->videoStage->subtitleInset = root->theatreControlsVisible ? barHeight + LMSpace4 : 0.0;
        [root->videoStage setNeedsDisplay:YES];
        [root->transportBar setHidden:!root->theatreControlsVisible];
        [root->transportBar setFrame:NSMakeRect(0.0, NSHeight(workRect) - barHeight, NSWidth(workRect), barHeight)];
    } else {
        root->videoStage->subtitleInset = 0.0;
        BOOL hasList = (workingMode == LWModeLive) && !firstRun;
        LMColumnOptions opts = {
            .hasNavigation = !firstRun, .hasList = hasList,
            .rtl = LMViewIsRTL(root), .page = compactPane
        };
        LMLayout cols = LMSidebarColumns(root,self,@selector(layoutViews),workRect,opts);
        BOOL navVisible = !NSIsEmptyRect(cols.navigation);
        BOOL listVisible = !NSIsEmptyRect(cols.list);
        if (workingMode != LWModeLive || !navVisible || listVisible)
            forwardToChannels = NO;
        BOOL detailVisible = !NSIsEmptyRect(cols.detail);
        BOOL showBack = !firstRun && ((hasList && !listVisible) || !navVisible);
        [root->sidebarBtn configure:@"Toggle Sidebar" label:@"" selected:navVisible || listVisible palette:LMPaletteCurrent()];
        [root->backBtn configure:hasList && !listVisible ? @"Back to Channels" : @"Back to Categories"
                           label:@"" selected:NO palette:LMPaletteCurrent()];
        [root->backBtn setHidden:!showBack];
        if (showBack) {
            [root->backBtn setFrame:NSMakeRect(NSMaxX([root->sidebarBtn frame]) + 4.0, headerH + 6.0, 32.0, 32.0)];
        } else if (!hideToolbar) {
            [root->modeSegments setFrameOrigin:NSMakePoint(NSMaxX([root->sidebarBtn frame]) + 6.0, headerH + 6.0)];
        }

        [root->navScroll setHidden:!navVisible];
        if (navVisible) {
            [root->navScroll setFrame:cols.navigation];
            NSSize ncs = [root->navScroll contentSize];
            [root->navList setFrameSize:NSMakeSize(ncs.width, MAX(ncs.height, NSHeight([root->navList frame])))];
        }

        [root->channelScroll setHidden:!listVisible];
        if (listVisible) {
            NSRect listRect = cols.list;
            if (hasLanguages) {
                CGFloat strip = kLWLanguageHeight + LMSpace2;
                languageRect = NSMakeRect(NSMinX(listRect) + LMSpace2, NSMinY(listRect) + LMSpace1,
                                          MAX(1.0, NSWidth(listRect) - 2.0 * LMSpace2), kLWLanguageHeight);
                listRect.origin.y += strip;
                listRect.size.height = MAX(0.0, NSHeight(listRect) - strip);
            }
            [root->channelScroll setFrame:listRect];
            [root->channelList sizeToRows];
        }

        BOOL showStarter = firstRun;
        BOOL showMini = (detailVisible && workingMode == LWModeRecordings &&
                         ([engine isPlaying] || [engine isPaused] || [self isPlaybackConnecting] || [recorder isRecording]));
        [root->miniTransportBar setHidden:!showMini];

        if (!detailVisible) {
            [root->starterView setHidden:YES];
            [root->videoStage setHidden:YES];
            [root->transportBar setHidden:YES];
            [root->epgCard setHidden:YES];
            [root->guideSplitter setHidden:YES];
            [root->guideView setHidden:YES];
            [root->recordingsView setHidden:YES];
        } else if (workingMode == LWModeLive) {
            [root->guideSplitter setHidden:YES];
            [root->guideView setHidden:YES];
            [root->recordingsView setHidden:YES];

            CGFloat dx = NSMinX(cols.detail);
            CGFloat dy = NSMinY(cols.detail);
            CGFloat dw = NSWidth(cols.detail);
            CGFloat dh = NSHeight(cols.detail);
            [root->starterView setHidden:!showStarter];
            if (showStarter) {
                [root->starterView setFrame:cols.detail];
                [root->videoStage setHidden:YES];
                [root->transportBar setHidden:YES];
                [root->epgCard setHidden:YES];
            } else {
                CGFloat transH = 48.0;
                CGFloat epgH = MIN(232.0, MAX(120.0, round(dh * 0.34)));
                if (dh < 340.0) epgH = MAX(92.0, dh - 140.0 - transH);
                CGFloat stageH = MAX(100.0, dh - transH - epgH);

                [root->videoStage setHidden:NO];
                [root->videoStage setFrame:NSMakeRect(dx, dy, dw, stageH)];
                [root->transportBar setHidden:NO];
                [root->transportBar setFrame:NSMakeRect(dx, dy + stageH, dw, transH)];
                [root->epgCard setHidden:NO];
                [root->epgCard setFrame:NSMakeRect(dx, dy + stageH + transH, dw, MAX(0.0, dh - stageH - transH))];
            }
        } else if (workingMode == LWModeGuide) {
            [root->epgCard setHidden:YES];
            [root->recordingsView setHidden:YES];

            CGFloat dx = NSMinX(cols.detail);
            CGFloat dy = NSMinY(cols.detail);
            CGFloat dw = NSWidth(cols.detail);
            CGFloat dh = NSHeight(cols.detail);
            [root->starterView setHidden:!showStarter];
            if (showStarter) {
                [root->starterView setFrame:cols.detail];
                [root->videoStage setHidden:YES];
                [root->transportBar setHidden:YES];
                [root->guideSplitter setHidden:YES];
                [root->guideView setHidden:YES];
            } else {
                CGFloat transH = 48.0;
                CGFloat splitH = 8.0;
                // Minimum guide height fits top bar + ruler + ~3.2 channel rows + compact detail strip (~260 px).
                // Maximum guide height expands to ~77% of workspace height while preserving a live upper video stage.
                CGFloat minGuideH = MIN(260.0, floor(dh * 0.44));
                CGFloat minUpperH = MIN(MAX(132.0, round(dh * 0.22)), floor(dh * 0.50));
                CGFloat maxGuideH = MAX(minGuideH, dh - splitH - minUpperH);
                CGFloat guideH = MIN(maxGuideH, MAX(minGuideH, round(dh * savedGuideRatio)));
                CGFloat upperH = MAX(transH + 40.0, dh - splitH - guideH);
                CGFloat stageH = MAX(40.0, upperH - transH);

                [root->videoStage setHidden:NO];
                [root->videoStage setFrame:NSMakeRect(dx, dy, dw, stageH)];
                [root->transportBar setHidden:NO];
                [root->transportBar setFrame:NSMakeRect(dx, dy + stageH, dw, transH)];
                [root->guideSplitter setHidden:NO];
                [root->guideSplitter setFrame:NSMakeRect(dx, dy + stageH + transH, dw, splitH)];
                [root->guideView setHidden:NO];
                root->guideView->hasLanguages = hasLanguages;
                [root->guideView setFrame:NSMakeRect(dx, dy + stageH + transH + splitH,
                                                     dw, MAX(0.0, dh - stageH - transH - splitH))];
                [root->guideView layoutSubviews];
                if (hasLanguages) {
                    languageRect = NSOffsetRect(root->guideView->languageRect,
                        NSMinX([root->guideView frame]), NSMinY([root->guideView frame]));
                }
            }
        } else {
            [root->starterView setHidden:YES];
            [root->videoStage setHidden:YES];
            [root->transportBar setHidden:YES];
            [root->epgCard setHidden:YES];
            [root->guideSplitter setHidden:YES];
            [root->guideView setHidden:YES];
            [root->recordingsView setHidden:NO];

            CGFloat miniH = showMini ? 48.0 : 0.0;
            NSRect detMain = NSMakeRect(NSMinX(cols.detail), NSMinY(cols.detail),
                                        NSWidth(cols.detail), MAX(0.0, NSHeight(cols.detail) - miniH));
            [root->recordingsView setFrame:detMain];
            if (showMini) {
                [root->miniTransportBar setFrame:NSMakeRect(NSMinX(cols.detail), NSMaxY(detMain),
                                                            NSWidth(cols.detail), miniH)];
            }
        }
    }

    // Once, at the end: a control that is hidden for a moment loses the keyboard.
    if (!NSIsEmptyRect(languageRect)) [root->languageChoice setFrame:languageRect];
    [root->languageChoice setHidden:NSIsEmptyRect(languageRect)];

    if (root->sourceSheet && ![root->sourceSheet isHidden]) {
        [root->sourceSheet setFrame:NSMakeRect(0.0, headerH, w, MAX(0.0, h - headerH))];
    }

    if (root->directorySheet && ![root->directorySheet isHidden]) {
        [root->directorySheet setFrame:NSMakeRect(0.0, headerH, w, MAX(0.0, h - headerH))];
    }

    if (root->toastView && ![root->toastView isHidden]) {
        CGFloat tw = MIN((CGFloat)LMSizeToast, MAX(180.0, w - 32.0));
        CGFloat th = [root->toastView heightForWidth:tw];
        [root->toastView setFrame:NSMakeRect(round((w - tw) * 0.5), MAX(16.0, h - 16.0 - th), tw, th)];
    }

    if (![root->sourceSheet isHidden] || ![root->directorySheet isHidden]) {
        LMSidebarSuspend(root);
    } else if ([before isKindOfClass:[NSView class]] && [(NSView *)before isHiddenOrHasHiddenAncestor]) {
        [self focusWorkingPane];
    }
    [root setNeedsDisplay:YES];
}

// ---- Data Reload & Selection ----

- (NSArray *)currentFilteredChannels {
    NSString *scope = selectedScope ?: @"all";
    NSUInteger libRev = [scope isEqualToString:@"recent"] ? [library revision] : [library catalogRevision];
    NSString *query = searchQuery ?: @"";
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];

    if (cachedFilteredChannels &&
        cachedFilterRevision == libRev &&
        cachedFilterScope && [cachedFilterScope isEqualToString:scope] &&
        cachedFilterQuery && [cachedFilterQuery isEqualToString:query] &&
        (cachedFilterLanguage == languageFilter || [cachedFilterLanguage isEqualToString:languageFilter]) &&
        (![query length] || (now - cachedFilterAt) < 15.0)) {
        return cachedFilteredChannels;
    }

    NSArray *fresh = [library channelsMatchingScope:scope query:query language:languageFilter] ?: [NSArray array];
    [cachedFilterLanguage release];
    cachedFilterLanguage = [languageFilter copy];
    [cachedFilteredChannels release];
    cachedFilteredChannels = [fresh retain];
    cachedFilterRevision = libRev;
    [cachedFilterScope release];
    cachedFilterScope = [scope copy];
    [cachedFilterQuery release];
    cachedFilterQuery = [query copy];
    cachedFilterAt = now;
    return cachedFilteredChannels;
}

- (NSArray *)guideVisibleChannels {
    return [self currentFilteredChannels];
}

- (LWChannel *)selectedChannel {
    if (selectedChannelId) {
        LWChannel *ch = [library channelForId:selectedChannelId];
        if (ch) return ch;
    }
    NSArray *visible = [self currentFilteredChannels];
    return [visible count] ? [visible objectAtIndex:0] : nil;
}

- (LWChannel *)playingChannel {
    return playingChannelId ? [library channelForId:playingChannelId] : nil;
}

- (LWRecording *)playingRecording {
    return playingRecordingId ? [library recordingForId:playingRecordingId] : nil;
}

- (void)reloadChannelList {
    LWRootView *root = [self rootView];
    if (!root) return;
    [self syncLanguageChoice];
    NSArray *visible = [self currentFilteredChannels];
    if (!selectedChannelId && [visible count]) {
        selectedChannelId = [[[visible objectAtIndex:0] channelId] copy];
    }
    [root->channelList reloadChannels:visible selectedId:selectedChannelId];
    [root->guideView reloadData];
    [self updateTransportAndEPG];
}

- (void)reloadAllData {
    LWRootView *root = [self rootView];
    if (!root) return;
    [root->navList rebuildRows];
    [self reloadChannelList];
    [root->recordingsView reloadData];
    [root->starterView refreshState];
    [root->directorySheet refreshState];
    [self updateHeaderTitle];
    [self layoutViews];
}

// ---- Languages ----

- (NSString *)languageFilter { return languageFilter; }

- (NSString *)noChannelsInLanguage:(NSString *)where {
    if ([languageFilter isEqualToString:LWLanguageNotListed]) {
        return [NSString stringWithFormat:@"No channels without a language %@", where];
    }
    return [NSString stringWithFormat:@"No %@ channels %@", languageFilter, where];
}

- (BOOL)hasLanguages {
    for (LWChannel *ch in [library allChannels]) if ([[ch languages] count]) return YES;
    return NO;
}

- (void)findLanguages {
    if (![stateDirectory length]) return;
    NSMutableSet *identifiers = [NSMutableSet set];
    for (LWChannel *ch in [library allChannels]) {
        // The public list's identifiers end in a country: "ert1.gr", "euronews.fr@English".
        if (![ch languagesFromList] && [[ch tvgId] rangeOfString:@"."].location != NSNotFound) [identifiers addObject:[ch tvgId]];
    }
    // Someone who only has lists of their own never asked for anything from the public one.
    BOOL published = NO;
    for (LWSource *src in [library sources]) published = published || [LWPublicCatalog publishesList:[src m3uLocation]];
    [fetcher findLanguagesOf:identifiers
                   tablePath:[stateDirectory stringByAppendingPathComponent:@"channel-languages.tsv"]
                 mayDownload:published];
}

- (void)sourceFetcher:(LWSourceFetcher *)f didFindLanguages:(NSDictionary *)byIdentifier {
    (void)f;
    if (![library applyLanguages:byIdentifier]) return;
    [self reloadAllData];
    [self checkpointSoon];
}

// A channel nobody gives a language for may name the ones of its sound once it plays.
- (void)learnLanguageFromStream {
    LWChannel *ch = [self playingChannel];
    if (!ch || [[ch languages] count] || ![engine isPlaying]) return;
    // It would leave the list while someone watches it.
    if ([languageFilter isEqualToString:LWLanguageNotListed]) return;
    NSMutableArray *names = [NSMutableArray array];
    for (LWTrackInfo *track in [engine audioTracks]) {
        NSString *name = LWLanguageName([track language]);
        if (name && ![names containsObject:name]) [names addObject:name];
    }
    if (![library setLanguages:names ofUnlistedChannel:ch]) return;
    [self reloadAllData];
    [self checkpointSoon];
}

- (void)syncLanguageChoice {
    LWRootView *root = [self rootView];
    if (!root) return;
    NSString *scope = selectedScope ?: @"all";
    NSString *made = [NSString stringWithFormat:@"%lu/%@/%@", (unsigned long)([scope isEqualToString:@"recent"]
        ? [library revision] : [library catalogRevision]), scope, languageFilter ?: @""];
    if ([made isEqualToString:languageChoicesFor]) return;
    [languageChoicesFor release];
    languageChoicesFor = [made copy];

    NSCountedSet *spoken = [library languagesInScope:scope];
    NSMutableSet *names = [NSMutableSet setWithSet:spoken];
    if (languageFilter) [names addObject:languageFilter];
    [names removeObject:LWLanguageNotListed];
    NSMutableArray *order = [NSMutableArray arrayWithArray:[[names allObjects] sortedArrayUsingSelector:@selector(caseInsensitiveCompare:)]];
    if ([spoken countForObject:LWLanguageNotListed] || [languageFilter isEqualToString:LWLanguageNotListed]) {
        [order addObject:LWLanguageNotListed];
    }
    LMChoice *choice = root->languageChoice;
    [choice removeAllItems];
    [choice addItemWithTitle:@"All Languages"];
    for (NSString *name in order) {
        [choice addItemWithTitle:name];
        [[choice lastItem] setRepresentedObject:[NSString stringWithFormat:@"%lu", (unsigned long)[spoken countForObject:name]]];
    }
    [choice selectItemAtIndex:languageFilter ? (NSInteger)[order indexOfObject:languageFilter] + 1 : 0];
    [choice setNeedsDisplay:YES];
}

- (void)setLanguageFilter:(NSString *)language {
    if (![language length]) language = nil;
    if (language == languageFilter || [language isEqualToString:languageFilter]) return;
    NSString *chosen = [language copy];
    [languageFilter release];
    languageFilter = chosen;
    // What the details and the commands are about must be in the list. The channel that plays keeps playing.
    NSArray *visible = [self currentFilteredChannels];
    LWChannel *selected = selectedChannelId ? [library channelForId:selectedChannelId] : nil;
    if ([visible count] && (!selected || ![visible containsObject:selected])) {
        [selectedChannelId release];
        selectedChannelId = [[[visible objectAtIndex:0] channelId] copy];
    }
    [self reloadAllData];
    [self checkpointSoon];
}

- (void)chooseLanguage:(id)sender {
    LMChoice *choice = [self rootView]->languageChoice;
    if (sender == choice) {
        NSInteger index = [choice indexOfSelectedItem];
        [self setLanguageFilter:index > 0 ? [choice itemTitleAtIndex:index] : nil];
        return;
    }
    // From the menu bar: the choice opens where it stands.
    if ([choice isHidden]) {
        if (fullScreenMode) [self toggleFullScreen:sender];
        else if (theatreMode) [self toggleTheatreMode:sender];
        if (workingMode == LWModeRecordings) [self switchToLiveMode:nil];
        if (workingMode == LWModeLive) compactPane = LMList;
        [self layoutViews];
    }
    if (![choice isHidden]) [choice mouseDown:nil];
}

- (void)updateHeaderTitle {
    NSString *movieName = [self playingMovieName];
    if (movieName) [movieWindow setTitle:[NSString stringWithFormat:@"Watch — %@", movieName]];
    if (!mainWindow) return;
    LWChannel *ch = [self playingChannel];
    LWRecording *rec = [self playingRecording];
    NSString *title = @"Watch";
    if (ch) {
        title = [NSString stringWithFormat:@"Watch — %@", [ch name] ?: @"Live"];
    } else if (rec) {
        NSString *rName = [[rec programTitle] length] ? [rec programTitle] : [rec channelName];
        title = [NSString stringWithFormat:@"Watch — %@", rName ?: @"Recording"];
    } else if (movieName) {
        title = [NSString stringWithFormat:@"Watch — %@", movieName];
    }
    if (castTargetName) {
        title = [NSString stringWithFormat:@"%@ · Casting to %@", title, castTargetName];
    }
    [mainWindow setTitle:title];
}

- (void)updateTransportAndEPG {
    if (movieWindow) [movieWindow->movieView refreshState];
    if (activityWindow && [activityWindow isVisible]) {
        [[self activityContentView] refresh];
    }
    if (pipWindow && [pipWindow isVisible]) {
        LWPipContentView *pv = (LWPipContentView *)[pipWindow contentView];
        if ([pv isKindOfClass:[LWPipContentView class]]) [pv refreshState];
    }
    LWRootView *root = [self rootView];
    if (!root) return;
    [root->videoStage syncControls];
    [root->transportBar refreshState];
    [root->miniTransportBar refreshState];
    [root->epgCard refreshState];
    LMPalette p = LMPaletteCurrent();
    [self updateRecordButton:root->recordBtn palette:p];
}

- (void)selectScopeKey:(NSString *)scopeKey fromSidebar:(BOOL)fromSidebar {
    if ([scopeKey isEqualToString:@"scope:recordings"]) {
        [self switchToRecordingsMode:nil];
        return;
    }
    NSString *normalized = scopeKey;
    if ([scopeKey hasPrefix:@"scope:"]) {
        normalized = [scopeKey substringFromIndex:6];
    }
    if (![normalized isEqualToString:selectedScope]) {
        [selectedScope release];
        selectedScope = [normalized copy];
    }
    if (workingMode == LWModeRecordings) {
        workingMode = LWModeLive;
        [[self rootView]->modeSegments setSelectedIndex:LWModeLive];
    }
    if (fromSidebar) {
        compactPane = (workingMode == LWModeLive) ? LMList : LMDetail;
    }
    [self reloadAllData];
    [self layoutViews];
    [self checkpointSoon];
}

- (void)selectChannelId:(NSString *)channelId {
    if (channelId == selectedChannelId || [channelId isEqualToString:selectedChannelId]) return;
    [selectedChannelId release];
    selectedChannelId = [channelId copy];
    [self updateTransportAndEPG];
    [self checkpointSoon];
}

- (void)guideDidSelectChannel:(LWChannel *)channel {
    [self selectChannelId:[channel channelId]];
}

- (void)guideToggleFavorite:(LWChannel *)channel {
    if (!channel) return;
    [library toggleFavoriteForChannelId:[channel channelId]];
    [self reloadAllData];
    [self checkpointSoon];
}

- (void)guideRecordChannel:(LWChannel *)channel program:(LWProgram *)program {
    if (!channel) return;
    [self selectChannelId:[channel channelId]];
    if ([recorder isRecording]) {
        [self stopActiveRecording:nil];
    } else {
        [self startRecordingChannel:channel programTitle:[program title]];
    }
}

// ---- Playback & Recording ----

static const NSTimeInterval kLWChannelSwitchSettleSeconds = 0.10;

- (BOOL)hasPendingChannelOpen {
    return (pendingOpenChannelId != nil && [pendingOpenChannelId length] > 0);
}

- (BOOL)isPlaybackConnecting {
    return ([engine isConnecting] || [self hasPendingChannelOpen]);
}

- (void)syncAfterChannelSwitch:(BOOL)switchedFromRecordings {
    LWRootView *root = [self rootView];
    if (!root) return;

    BOOL recentScope = [selectedScope isEqualToString:@"recent"];
    if (switchedFromRecordings || recentScope) {
        [self reloadAllData];
        return;
    }

    [root->navList updateRecentCount:[[library recentIds] count]];
    [root->channelList updateSelectedChannelId:selectedChannelId];
    if (workingMode == LWModeGuide) {
        [root->guideView reloadData];
    }
    [self updateHeaderTitle];
    [self updateTransportAndEPG];
    if (compactPane != LMDetail) {
        compactPane = LMDetail;
        [self layoutViews];
    }
}

- (void)commitPendingChannelOpenTimer:(NSTimer *)timer {
    (void)timer;
    if (channelOpenTimer) {
        [channelOpenTimer invalidate];
        [channelOpenTimer release];
        channelOpenTimer = nil;
    }
    if (!pendingOpenChannelId) return;
    NSString *cid = [pendingOpenChannelId retain];
    [pendingOpenChannelId release];
    pendingOpenChannelId = nil;

    LWChannel *ch = [library channelForId:cid];
    [cid release];
    if (!ch || ![[ch streamURI] length]) {
        [self updateTransportAndEPG];
        [self updateLifetimeActivities];
        LWPublishMediaSession((LWMediaSession *)mprisSession, self);
        return;
    }

    [engine openURI:[ch streamURI]
          userAgent:[ch userAgent]
           referrer:[ch httpReferrer]
             isLive:YES
           autoPlay:YES];
    [self updateHeaderTitle];
    [self updateTransportAndEPG];
    [self updateLifetimeActivities];
    LWPublishMediaSession((LWMediaSession *)mprisSession, self);
}

- (BOOL)playChannelWithCoalescing:(LWChannel *)channel coalesce:(BOOL)coalesce {
    if (!channel || ![[channel streamURI] length]) return NO;

    if (moviePresentation) [self showWatch:nil];
    [self clearMoviePlayback];
    [self cancelPendingChannelOpen];
    // Silence and detach any prior stream immediately (< 0.2 ms non-blocking).
    if (castTargetId) {
        [LMSend cast:LMCastStopCommand() target:nil then:NULL];
        [castTargetId release]; castTargetId = nil;
        [castTargetName release]; castTargetName = nil;
        castPaused = NO;
    }
    [engine stop];

    loadGeneration++;
    [playingRecordingId release];
    playingRecordingId = nil;
    [playingChannelId release];
    playingChannelId = [[channel channelId] copy];
    [selectedChannelId release];
    selectedChannelId = [[channel channelId] copy];

    [library recordRecentChannelId:[channel channelId]];

    BOOL switchedFromRecordings = (workingMode == LWModeRecordings);
    if (switchedFromRecordings) {
        workingMode = LWModeLive;
        [[self rootView]->modeSegments setSelectedIndex:LWModeLive];
        compactPane = LMDetail;
    }

    BOOL ok = YES;
    if (coalesce) {
        pendingOpenChannelId = [[channel channelId] copy];
        channelOpenTimer = [[NSTimer timerWithTimeInterval:kLWChannelSwitchSettleSeconds
                                                    target:self
                                                  selector:@selector(commitPendingChannelOpenTimer:)
                                                  userInfo:nil
                                                   repeats:NO] retain];
        [[NSRunLoop currentRunLoop] addTimer:channelOpenTimer forMode:NSDefaultRunLoopMode];
        [[NSRunLoop currentRunLoop] addTimer:channelOpenTimer forMode:NSRunLoopCommonModes];
    } else {
        ok = [engine openURI:[channel streamURI]
                   userAgent:[channel userAgent]
                    referrer:[channel httpReferrer]
                      isLive:YES
                    autoPlay:YES];
    }

    [self syncAfterChannelSwitch:switchedFromRecordings];
    [self updateLifetimeActivities];
    LWPublishMediaSession((LWMediaSession *)mprisSession, self);
    [self checkpointSoon];
    return ok;
}

- (BOOL)playChannel:(LWChannel *)channel {
    return [self playChannelWithCoalescing:channel coalesce:YES];
}

- (BOOL)playChannelImmediate:(LWChannel *)channel {
    return [self playChannelWithCoalescing:channel coalesce:NO];
}

- (BOOL)playRecording:(LWRecording *)recording {
    if (!recording || ![[recording filePath] length]) return NO;
    if (![[NSFileManager defaultManager] fileExistsAtPath:[recording filePath]]) {
        [self showToast:@"Recording file is no longer on disk"];
        return NO;
    }
    if (moviePresentation) [self showWatch:nil];
    [self clearMoviePlayback];
    [self cancelPendingChannelOpen];
    loadGeneration++;
    [playingChannelId release];
    playingChannelId = nil;
    [playingRecordingId release];
    playingRecordingId = [[recording recordingId] copy];

    BOOL ok = [engine openURI:[recording filePath]
                    userAgent:nil
                     referrer:nil
                       isLive:NO
                     autoPlay:YES];
    workingMode = LWModeLive;
    [[self rootView]->modeSegments setSelectedIndex:LWModeLive];
    compactPane = LMDetail;
    [self reloadAllData];
    [self layoutViews];
    [self updateLifetimeActivities];
    LWPublishMediaSession((LWMediaSession *)mprisSession, self);
    return ok;
}

- (void)startSelectedAction:(id)sender {
    (void)sender;
    LWChannel *ch = [self selectedChannel];
    if (ch) [self playChannelImmediate:ch];
}

- (void)retryCurrentStream:(id)sender {
    (void)sender;
    if (playingMoviePath) {
        [self openMoviePath:playingMoviePath];
        return;
    }
    LWChannel *ch = [self playingChannel] ?: [self selectedChannel];
    if (ch) { [self playChannelImmediate:ch]; return; }
    LWRecording *rec = [self playingRecording];
    if (rec) [self playRecording:rec];
}

- (void)togglePlayPause:(id)sender {
    if (castTargetId) {
        [[LMSend cast:LMCastPlaybackCommand(@"toggle", 0.0) target:self then:@selector(castToggled:)]
            setContext:[NSNumber numberWithUnsignedInteger:castAsked]];
        return;
    }
    if (playingMoviePath && ([engine state] == LWPlayerStopped || [engine state] == LWPlayerError)) {
        [self retryCurrentStream:sender];
        return;
    }
    if ([self hasPendingChannelOpen]) {
        LWChannel *ch = [library channelForId:pendingOpenChannelId];
        [self cancelPendingChannelOpen];
        if (ch && [[ch streamURI] length]) {
            [engine openURI:[ch streamURI]
                  userAgent:[ch userAgent]
                   referrer:[ch httpReferrer]
                     isLive:YES
                   autoPlay:NO];
        }
        [self updateTransportAndEPG];
        [self updateLifetimeActivities];
        LWPublishMediaSession((LWMediaSession *)mprisSession, self);
        return;
    }
    if ([engine state] == LWPlayerStopped && ![engine isConnecting]) {
        LWChannel *ch = [self playingChannel] ?: [self selectedChannel];
        if (ch) { [self playChannelImmediate:ch]; return; }
        LWRecording *rec = [self playingRecording];
        if (rec) { [self playRecording:rec]; return; }
        return;
    }
    [engine togglePlayPause];
    [self updateTransportAndEPG];
    [self updateLifetimeActivities];
    LWPublishMediaSession((LWMediaSession *)mprisSession, self);
}

- (void)stopPlayback:(id)sender {
    (void)sender;
    if (castTargetId) {
        [self stopCasting:sender];
    }
    [self rememberMoviePosition];
    pendingMoviePosition = 0.0;
    if (playingMoviePath) [self checkpointSoon];
    [self cancelPendingChannelOpen];
    [engine stop];
    [playingChannelId release];
    playingChannelId = nil;
    [playingRecordingId release];
    playingRecordingId = nil;
    [self updateHeaderTitle];
    [self updateTransportAndEPG];
    [self layoutViews];
    [self updateLifetimeActivities];
    LWPublishMediaSession((LWMediaSession *)mprisSession, self);
}

- (BOOL)canGoNextChannel {
    if (playingMoviePath) return NO;
    NSArray *list = [self currentFilteredChannels];
    if ([list count] < 2) return NO;
    LWChannel *cur = [self playingChannel] ?: [self selectedChannel];
    if (!cur) return [list count] > 0;
    NSUInteger idx = [list indexOfObject:cur];
    return idx != NSNotFound && idx + 1 < [list count];
}

- (BOOL)canGoPreviousChannel {
    if (playingMoviePath) return NO;
    NSArray *list = [self currentFilteredChannels];
    if ([list count] < 2) return NO;
    LWChannel *cur = [self playingChannel] ?: [self selectedChannel];
    if (!cur) return NO;
    NSUInteger idx = [list indexOfObject:cur];
    return idx != NSNotFound && idx > 0;
}

- (void)nextChannel:(id)sender {
    (void)sender;
    if (playingMoviePath) return;
    NSArray *list = [self currentFilteredChannels];
    if (![list count]) return;
    LWChannel *cur = [self playingChannel] ?: [self selectedChannel];
    NSUInteger idx = cur ? [list indexOfObject:cur] : NSNotFound;
    NSUInteger nextIdx = (idx == NSNotFound) ? 0 : (idx + 1 < [list count] ? idx + 1 : 0);
    [self playChannel:[list objectAtIndex:nextIdx]];
}

- (void)previousChannel:(id)sender {
    (void)sender;
    if (playingMoviePath) return;
    NSArray *list = [self currentFilteredChannels];
    if (![list count]) return;
    LWChannel *cur = [self playingChannel] ?: [self selectedChannel];
    NSUInteger idx = cur ? [list indexOfObject:cur] : NSNotFound;
    NSUInteger prevIdx = (idx == NSNotFound || idx == 0) ? ([list count] - 1) : (idx - 1);
    [self playChannel:[list objectAtIndex:prevIdx]];
}

- (BOOL)seekMovieOrStreamToSeconds:(double)seconds {
    if (castTargetId) {
        [LMSend cast:LMCastPlaybackCommand(@"seek", MAX(0.0, seconds)) target:nil then:NULL];
        return YES;
    }
    if (![engine isSeekable]) return NO;
    pendingMoviePosition = 0.0;
    BOOL moved = playingMoviePath ? [engine seekAccuratelyToSeconds:seconds] : [engine seekToSeconds:seconds];
    if (moved) [self updateTransportAndEPG];
    return moved;
}

- (void)seekSliderChanged:(id)sender {
    [self seekMovieOrStreamToSeconds:[sender doubleValue]];
}

- (void)seekForward:(id)sender {
    (void)sender;
    [self seekMovieOrStreamToSeconds:[engine positionSeconds] + LMMediaSeekStepMs / 1000.0];
}

- (void)seekBackward:(id)sender {
    (void)sender;
    [self seekMovieOrStreamToSeconds:[engine positionSeconds] - LMMediaSeekStepMs / 1000.0];
}

- (void)volumeSliderChanged:(id)sender {
    double v = MAX(0.0, MIN(1.0, [sender doubleValue] / 100.0));
    [engine setVolume:v];
    if (!playingMoviePath && v > 0.0 && [engine isMuted]) [engine setMuted:NO];
    [self updateTransportAndEPG];
    [self checkpointSoon];
}

- (void)volumeUp:(id)sender {
    (void)sender;
    [engine setVolume:MIN(1.0, [engine volume] + 0.05)];
    if (!playingMoviePath && [engine isMuted]) [engine setMuted:NO];
    [self updateTransportAndEPG];
    [self checkpointSoon];
}

- (void)volumeDown:(id)sender {
    (void)sender;
    [engine setVolume:MAX(0.0, [engine volume] - 0.05)];
    [self updateTransportAndEPG];
    [self checkpointSoon];
}

- (void)toggleMute:(id)sender {
    (void)sender;
    [engine setMuted:![engine isMuted]];
    [self updateTransportAndEPG];
    [self checkpointSoon];
}

- (void)showTrackMenu:(NSMenu *)menu from:(id)sender subtitles:(BOOL)subtitles {
    LMBarButton *anchor = [sender isKindOfClass:[LMBarButton class]] ? sender : nil;
    if (!anchor && [self isMovieWindowVisible]) {
        [movieWindow->movieView revealControls];
        LWTransportBarView *transport = movieWindow->movieView->transport;
        anchor = subtitles ? transport->ccBtn : transport->audioBtn;
    }
    LWRootView *root = [self rootView];
    if (!anchor && root && [mainWindow isVisible]) {
        [self revealTheatreControls];
        anchor = subtitles ? root->transportBar->ccBtn : root->transportBar->audioBtn;
    }
    if (anchor && ![anchor isHidden]) {
        [anchor showMenu:menu];
    } else if ([NSApp currentEvent] && [NSApp keyWindow]) {
        [NSMenu popUpContextMenu:menu withEvent:[NSApp currentEvent] forView:[[NSApp keyWindow] contentView]];
    }
}

- (void)showAudioTrackMenu:(id)sender {
    NSArray *tracks = [engine audioTracks];
    if (![tracks count]) {
        [self showToast:@"No alternate audio tracks"];
        return;
    }
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Audio Tracks"] autorelease];
    NSInteger cur = [engine currentAudioTrack];
    for (LWTrackInfo *t in tracks) {
        NSMenuItem *item = [menu addItemWithTitle:[t displayLabel] ?: @"Audio"
                                           action:@selector(selectAudioTrackItem:)
                                    keyEquivalent:@""];
        [item setTarget:self];
        [item setTag:[t index]];
        [item setState:([t index] == cur) ? NSOnState : NSOffState];
    }
    [self showTrackMenu:menu from:sender subtitles:NO];
}

- (void)selectAudioTrackItem:(NSMenuItem *)item {
    [engine selectAudioTrack:[item tag]];
    [self updateTransportAndEPG];
}

- (void)showSubtitleTrackMenu:(id)sender {
    NSArray *tracks = [engine subtitleTracks];
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Subtitles / CC"] autorelease];
    NSInteger cur = [engine currentSubtitleTrack];

    NSMenuItem *offItem = [menu addItemWithTitle:@"Off" action:@selector(selectSubtitleTrackItem:) keyEquivalent:@""];
    [offItem setTarget:self];
    [offItem setTag:-1];
    [offItem setState:(cur < 0) ? NSOnState : NSOffState];

    for (LWTrackInfo *t in tracks) {
        NSMenuItem *item = [menu addItemWithTitle:[t displayLabel] ?: @"Subtitles"
                                           action:@selector(selectSubtitleTrackItem:)
                                    keyEquivalent:@""];
        [item setTarget:self];
        [item setTag:[t index]];
        [item setState:([t index] == cur) ? NSOnState : NSOffState];
    }
    [self showTrackMenu:menu from:sender subtitles:YES];
}

static NSString *LMCastContentTypeForPath(NSString *pathOrURL) {
    NSString *lower = [[pathOrURL lowercaseString] pathExtension];
    if ([lower isEqual:@"m3u8"]) return @"application/vnd.apple.mpegurl";
    if ([lower isEqual:@"ts"] || [lower isEqual:@"m2ts"] || [lower isEqual:@"mts"]) return @"video/mp2t";
    if ([lower isEqual:@"webm"]) return @"video/webm";
    if ([lower isEqual:@"mkv"]) return @"video/x-matroska";
    if ([lower isEqual:@"mov"] || [lower isEqual:@"qt"]) return @"video/quicktime";
    if ([lower isEqual:@"avi"]) return @"video/x-msvideo";
    if ([lower isEqual:@"ogv"]) return @"video/ogg";
    return @"video/mp4";
}

- (BOOL)isCastingActive {
    return [castTargetId length] > 0;
}

- (NSString *)castTargetName {
    return castTargetName;
}

- (BOOL)resolveCastSource:(NSString **)outSource
              contentType:(NSString **)outType
                    title:(NSString **)outTitle
                 subtitle:(NSString **)outSubtitle
                   isLive:(BOOL *)outLive
             startSeconds:(double *)outStart {
    if (playingMoviePath && [[NSFileManager defaultManager] fileExistsAtPath:playingMoviePath]) {
        if (outSource) *outSource = playingMoviePath;
        if (outType) *outType = LMCastContentTypeForPath(playingMoviePath);
        if (outTitle) *outTitle = [playingMoviePath lastPathComponent];
        if (outSubtitle) *outSubtitle = @"Watch";
        if (outLive) *outLive = NO;
        if (outStart) *outStart = [engine positionSeconds];
        return YES;
    }
    LWRecording *rec = [self playingRecording];
    if (rec && [[rec filePath] length]) {
        if (outSource) *outSource = [rec filePath];
        if (outType) *outType = @"video/mp2t";
        if (outTitle) *outTitle = [[rec programTitle] length] ? [rec programTitle] : ([rec channelName] ?: @"Recording");
        if (outSubtitle) *outSubtitle = [rec channelName] ?: @"Recording";
        if (outLive) *outLive = NO;
        if (outStart) *outStart = [engine positionSeconds];
        return YES;
    }
    LWChannel *ch = [self playingChannel] ?: [self selectedChannel];
    if (ch && [[ch streamURI] length]) {
        if (outSource) *outSource = [ch streamURI];
        if (outType) *outType = LMCastContentTypeForPath([ch streamURI]);
        if (outTitle) *outTitle = [ch name] ?: @"Live Channel";
        if (outSubtitle) *outSubtitle = [ch groupTitle] ?: @"Live TV";
        if (outLive) *outLive = YES;
        if (outStart) *outStart = 0.0;
        return YES;
    }
    return NO;
}

- (void)showCastMenu:(id)sender {
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Cast to Device"] autorelease];
    LMCastPopulateMenu(menu, YES, self,
                       @selector(castToDeviceItem:),
                       @selector(stopCasting:),
                       @selector(openCastingSettings:));
    LMBarButton *anchor = [sender isKindOfClass:[LMBarButton class]] ? sender : nil;
    if (!anchor && [self isMovieWindowVisible]) {
        [movieWindow->movieView revealControls];
        anchor = movieWindow->movieView->transport->castBtn;
    }
    LWRootView *root = [self rootView];
    if (!anchor && root && [mainWindow isVisible]) {
        [self revealTheatreControls];
        anchor = root->transportBar->castBtn;
    }
    if (anchor && ![anchor isHidden]) {
        [anchor showMenu:menu];
    } else if ([NSApp currentEvent] && [NSApp keyWindow]) {
        [NSMenu popUpContextMenu:menu withEvent:[NSApp currentEvent] forView:[[NSApp keyWindow] contentView]];
    }
}

- (void)castToDeviceItem:(NSMenuItem *)sender {
    NSDictionary *dev = [sender representedObject];
    if (![dev isKindOfClass:[NSDictionary class]]) return;
    NSString *tid = [dev objectForKey:@"id"];
    NSString *tName = [dev objectForKey:@"name"] ?: @"Device";
    NSString *source = nil, *ctype = nil, *title = nil, *subtitle = nil;
    BOOL isLive = NO;
    double startSec = 0.0;
    if (![self resolveCastSource:&source contentType:&ctype title:&title subtitle:&subtitle isLive:&isLive startSeconds:&startSec]) {
        [self showToast:@"Select a channel, recording or video to cast"];
        return;
    }
    // A television may take a while to answer: say so, and keep playing here until it has.
    castAsked++;
    [self showToast:[NSString stringWithFormat:@"Connecting to %@\u2026", tName]];
    [[LMSend cast:LMCastMediaCommand(tid, source, ctype, title, subtitle, isLive, startSec)
           target:self then:@selector(castStarted:)]
        setContext:[NSArray arrayWithObjects:tid, tName, [NSNumber numberWithUnsignedInteger:castAsked], nil]];
}

- (void)castStarted:(LMSend *)sent {
    NSArray *asked = [sent context];
    if ([[asked objectAtIndex:2] unsignedIntegerValue] != castAsked) return;   // stopped, or cast elsewhere since
    NSString *tName = [asked objectAtIndex:1];
    if (![sent ok]) {
        [self showToast:[NSString stringWithFormat:@"Could not cast to %@", tName]];
        return;
    }
    if (!castTargetId) castSavedMuted = [engine isMuted];
    [castTargetId release]; castTargetId = [[asked objectAtIndex:0] copy];
    [castTargetName release]; castTargetName = [tName copy];
    castPaused = NO;
    [engine setMuted:YES];
    if ([engine isPlaying]) [engine togglePlayPause];
    [self updateHeaderTitle];
    [self updateTransportAndEPG];
    [self showToast:[NSString stringWithFormat:@"Casting to %@", tName]];
}

- (void)castToggled:(LMSend *)sent {
    if (![sent ok] || !castTargetId || [[sent context] unsignedIntegerValue] != castAsked) return;
    castPaused = !castPaused;
    [self updateTransportAndEPG];
    [self showToast:castPaused
        ? [NSString stringWithFormat:@"Paused on %@", castTargetName ?: @"Device"]
        : [NSString stringWithFormat:@"Casting to %@", castTargetName ?: @"Device"]];
}

- (void)stopCasting:(id)sender {
    (void)sender;
    castAsked++;                    // a cast on its way is not taken up when it answers
    [LMSend cast:LMCastStopCommand() target:nil then:NULL];
    if (castTargetId) {
        [castTargetId release]; castTargetId = nil;
        [castTargetName release]; castTargetName = nil;
        castPaused = NO;
        [engine setMuted:castSavedMuted];
        if ([engine isPaused]) [engine togglePlayPause];
        [self updateHeaderTitle];
        [self updateTransportAndEPG];
        [self showToast:@"Stopped casting"];
    }
}

- (void)openCastingSettings:(id)sender {
    (void)sender;
    [LMSend openCastSettings];
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    if ([[menu title] isEqual:@"Cast to Device"]) {
        LMCastPopulateMenu(menu, YES, self,
                           @selector(castToDeviceItem:),
                           @selector(stopCasting:),
                           @selector(openCastingSettings:));
    }
}

- (void)selectSubtitleTrackItem:(NSMenuItem *)item {
    [engine selectSubtitleTrack:[item tag]];
    [self updateTransportAndEPG];
}

// ---- DVR Recording ----

- (void)startRecordingChannel:(LWChannel *)channel programTitle:(NSString *)progTitle {
    if (!channel || [recorder isRecording]) return;
    if (![progTitle length]) {
        LWProgram *p = [library currentProgramForChannel:channel at:[[NSDate date] timeIntervalSince1970]];
        progTitle = [p title];
    }
    NSString *err = nil;
    LWRecording *rec = [recorder startRecordingChannel:channel
                                          programTitle:progTitle
                                             streamURI:[channel streamURI]
                                             userAgent:[channel userAgent]
                                              referrer:[channel httpReferrer]
                                       outputDirectory:recordingsDirectory
                                                 error:&err];
    if (!rec) {
        [self showToast:err ?: @"Could not start recording"];
        return;
    }
    [self pollEvery:LW_POLL_RESTING];
    [library addOrUpdateRecording:rec];
    [self showToast:[NSString stringWithFormat:@"Recording %@", [channel name] ?: @"channel"]];
    [self reloadAllData];
    [self updateTransportAndEPG];
    [self layoutViews];
    [self updateLifetimeActivities];
    [self checkpointSoon];
}

- (void)toggleRecording:(id)sender {
    (void)sender;
    if ([recorder isRecording]) {
        [self stopActiveRecording:nil];
        return;
    }
    LWChannel *ch = [self playingChannel] ?: [self selectedChannel];
    if (!ch) {
        [self showToast:@"Select a live channel to record"];
        return;
    }
    [self startRecordingChannel:ch programTitle:nil];
}

- (void)stopActiveRecording:(id)sender {
    (void)sender;
    if (![recorder isRecording]) return;
    [self finishRecording:[recorder stopRecordingCanceled:NO]];
}

- (void)finishRecording:(LWRecording *)finished {
    if (finished) {
        [library addOrUpdateRecording:finished];
        NSString *why = [finished errorMessage];
        if (![finished byteSize]) [self showToast:[NSString stringWithFormat:@"Nothing was recorded. %@", why ?: @""]];
        else if ([why length]) [self showToast:[NSString stringWithFormat:@"Recording ended and saved. %@", why]];
        else [self showToast:@"Recording saved"];
    }
    [self reloadAllData];
    [self updateTransportAndEPG];
    [self layoutViews];
    [self updateLifetimeActivities];
    [self checkpointSoon];
}

- (void)playSelectedRecording:(id)sender {
    (void)sender;
    LWRootView *root = [self rootView];
    LWRecording *rec = [root->recordingsView->listView selectedRecording];
    if (rec) [self playRecording:rec];
}

- (void)revealSelectedRecording:(id)sender {
    (void)sender;
    LWRootView *root = [self rootView];
    LWRecording *rec = [root->recordingsView->listView selectedRecording];
    NSString *path = [rec filePath];
    if (![path length]) return;

    NSString *uri = [[NSURL fileURLWithPath:path] absoluteString];
    NSTask *task = [[[NSTask alloc] init] autorelease];
    [task setLaunchPath:@"/usr/bin/gdbus"];
    [task setArguments:[NSArray arrayWithObjects:
        @"call", @"--session",
        @"--dest", @"org.freedesktop.FileManager1",
        @"--object-path", @"/org/freedesktop/FileManager1",
        @"--method", @"org.freedesktop.FileManager1.ShowItems",
        [NSString stringWithFormat:@"['%@']", uri], @"", nil]];
    @try {
        [task launch];
    } @catch (NSException *ex) {
        (void)ex;
        NSString *dir = [path stringByDeletingLastPathComponent];
        NSTask *openDir = [[[NSTask alloc] init] autorelease];
        [openDir setLaunchPath:@"/usr/bin/xdg-open"];
        [openDir setArguments:[NSArray arrayWithObject:dir]];
        @try { [openDir launch]; } @catch (NSException *ex2) { (void)ex2; }
    }
}

- (void)trashSelectedRecording:(id)sender {
    (void)sender;
    LWRootView *root = [self rootView];
    LWRecording *rec = [root->recordingsView->listView selectedRecording];
    if (!rec) return;
    if ([rec status] == LWRecordingActive) {
        [self showToast:@"Stop the recording first, then move it to the Trash"];
        return;
    }
    NSString *trashDir = [stateDirectory stringByAppendingPathComponent:@"Trash"];
    NSString *err = nil;
    if ([library trashRecordingId:[rec recordingId] trashDirectory:trashDir error:&err]) {
        [self reloadAllData];
        [self showToast:@"Moved recording to Trash"];
        [self checkpointSoon];
    } else {
        [self showToast:err ?: @"Could not move recording to Trash"];
    }
}

// ---- Poll Tick & Activity Lifecycle ----

- (void)pollTick:(NSTimer *)timer {
    (void)timer;
    LWPumpMediaSession((LWMediaSession *)mprisSession);

    LWEnginePollFlags ev = [engine pollEvents];
    [self updateMoviePlayback];
    BOOL shown = [self isPictureShown];
    [engine setVideoHidden:!shown];
    BOOL on = [engine isPlaying] || [self isPlaybackConnecting];
    [self pollEvery:on && shown ? LW_POLL_SHOWING
        : on || [engine isPaused] || [recorder isRecording] ? LW_POLL_RESTING : LW_POLL_IDLE];
    BOOL recChanged = [recorder poll];
    LWRootView *root = [self rootView];

    if (root && root->videoStage && [root->videoStage isHidden]) [root->videoStage hidePicture];
    if (ev & LWEnginePollFrame) {
        // A new picture alone goes to the compositor and the stage is not drawn. New words over it, a new
        // state and a recording's time are drawn, and so is the whole stage once a second, for whatever
        // else it shows. A stage that draws the film itself draws the newest picture when the compositor
        // has shown the last one, so none is drawn that nobody sees.
        NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
        BOOL redraw = (ev & (LWEnginePollState | LWEnginePollCaption)) || recChanged || now - stageDrawnAt >= 1.0;
        if (redraw) stageDrawnAt = now;
        if ([self isMovieWindowVisible]) {
            LWVideoStageView *stage = movieWindow->movieView->stage;
            if (redraw) [stage setNeedsDisplay:YES];
            else if (![stage showNextPicture]) LMRedrawAtFrame(stage);
        }
        if (root && [mainWindow isVisible] && root->videoStage && ![root->videoStage isHidden]) {
            if (redraw) [root->videoStage setNeedsDisplay:YES];
            else if (![root->videoStage showNextPicture]) LMRedrawAtFrame(root->videoStage);
        }
        if (pipMode && [pipWindow isVisible]) {
            if (redraw) [[pipWindow contentView] setNeedsDisplay:YES];
            else LMRedrawAtFrame([pipWindow contentView]);
        }
    }

    if (ev & LWEnginePollState) {
        if (playingMoviePath && [engine isPaused]) [self checkpointSoon];
        [self learnLanguageFromStream];
        [self updateHeaderTitle];
        [self updateTransportAndEPG];
        [self updateLifetimeActivities];
        if (root && root->starterView) {
            BOOL showStarter = workingMode != LWModeRecordings && [self isFirstRun];
            if ([root->starterView isHidden] == showStarter) {
                [self layoutViews];
            }
        }
        LWPublishMediaSession((LWMediaSession *)mprisSession, self);
    } else if (ev & LWEnginePollPosition) {
        if ([self isMovieWindowVisible]) [movieWindow->movieView->transport syncClockAndSliderOnly];
        if (root && root->transportBar && ![root->transportBar isHidden]) {
            [root->transportBar syncClockAndSliderOnly];
        }
        if (root && root->miniTransportBar && ![root->miniTransportBar isHidden]) {
            [root->miniTransportBar syncClockAndSliderOnly];
        }
        NSTimeInterval now = LMMotionNow();
        if (now - lastEPGTickTime >= 15.0) {
            lastEPGTickTime = now;
            if (root && root->epgCard && ![root->epgCard isHidden]) {
                [root->epgCard refreshState];
            }
            LWPublishMediaSession((LWMediaSession *)mprisSession, self);
        }
    }

    if (recChanged) {
        LWRecording *activeRec = [recorder activeRecording];
        if (activeRec) [library addOrUpdateRecording:activeRec];
        if (activeRec && ![recorder isRecording]) {
            // It ended by itself. Say so, and why.
            [self finishRecording:[recorder stopRecordingCanceled:NO]];
        } else {
            [self updateTransportAndEPG];
            if (workingMode == LWModeRecordings && root && root->recordingsView) [root->recordingsView reloadData];
            [self updateLifetimeActivities];
        }
    }

    [self updateTheatreControls];

    if (castTargetId) {
        NSTimeInterval now = LMMotionNow();
        if (now - lastCastCheckTime >= 1.0) {
            lastCastCheckTime = now;
            NSDictionary *active = LMCastActiveSession();
            if (!active || ![[active objectForKey:@"targetId"] isEqual:castTargetId]) {
                [castTargetId release]; castTargetId = nil;
                [castTargetName release]; castTargetName = nil;
                castPaused = NO;
                [engine setMuted:castSavedMuted];
                [self updateHeaderTitle];
                [self updateTransportAndEPG];
            } else {
                castPaused = [[active objectForKey:@"paused"] boolValue];
            }
        }
    }
}

- (void)updateLifetimeActivities {
    BOOL playing = ([engine isPlaying] || [self isPlaybackConnecting] || [engine isPaused]);
    BOOL recording = [recorder isRecording];

    if (playing && !playActivity) {
        playActivity = [[LMActivity begin:@"Watch playback"
                                     owner:self
                                      show:@selector(raisePlayer:)
                                      stop:@selector(stopPlayback:)] retain];
    } else if (!playing && playActivity) {
        [playActivity finish];
        [playActivity release];
        playActivity = nil;
    }

    if (recording && !recordActivity) {
        recordActivity = [[LMActivity begin:@"Watch recording"
                                       owner:self
                                        show:@selector(raisePlayer:)
                                        stop:@selector(stopActiveRecording:)] retain];
    } else if (!recording && recordActivity) {
        [recordActivity finish];
        [recordActivity release];
        recordActivity = nil;
    }

    LWSyncTraySession((LWMediaSession *)mprisSession, self);

    if ((mainWindow || movieWindow) && !playing && !recording && ![self isMovieWindowVisible] &&
        ![mainWindow isVisible] && ![pipWindow isVisible]) {
        if (activityWindow && [activityWindow isVisible]) {
            [activityWindow close];
            [[LMLifetime shared] retireWindow:activityWindow];
        }
        [[LMLifetime shared] exitIfIdle];
    }
}

- (void)syncBackgroundTrayAfterClose {
    LWSyncTraySession((LWMediaSession *)mprisSession, self);
    LWPumpMediaSession((LWMediaSession *)mprisSession);
    if (![mainWindow isVisible] && ![self isMovieWindowVisible] && ![pipWindow isVisible] &&
        ([recorder isRecording] || [engine isPlaying] || [self isPlaybackConnecting]) &&
        !LWTrayHasHost((LWMediaSession *)mprisSession)) {
        // Fallback only on non-LumenStep desktops with no StatusNotifierWatcher tray host.
        [self showActivityWindow:nil];
    }
}

- (void)showActivityWindow:(id)sender {
    (void)sender;
    if (!activityWindow) {
        CGFloat headerH = LMHeaderClass() ? LMSizeHeader : 0.0;
        NSRect frame = NSMakeRect(0.0, 0.0, 360.0, 126.0 + headerH);
        activityWindow = [[LMWindow alloc] initWithContentRect:frame
                                                     styleMask:(NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask)
                                                       backing:NSBackingStoreBuffered
                                                         defer:NO];
        [activityWindow setTitle:@"Watch Activity"];
        [activityWindow setReleasedWhenClosed:NO];
        [activityWindow setContentMinSize:frame.size];
        [activityWindow setContentMaxSize:frame.size];
        [activityWindow setDelegate:self];
        LWActivityView *view = [[[LWActivityView alloc] initWithFrame:frame controller:self] autorelease];
        [activityWindow setContentView:view];
        if (LMHeaderClass()) {
            [LMHeaderClass() attachTo:view title:@"Watch Activity"];
        }
    }
    LWActivityView *av = [self activityContentView];
    if (av) [av refresh];
    [activityWindow center];
    [activityWindow makeKeyAndOrderFront:nil];
    [[LMLifetime shared] openWindow:activityWindow];
}

- (LWActivityView *)activityContentView {
    if (!activityWindow) return nil;
    NSView *cv = [activityWindow contentView];
    if ([cv isKindOfClass:[LWActivityView class]]) return (LWActivityView *)cv;
    if ([cv respondsToSelector:@selector(surface)]) {
        id s = [cv performSelector:@selector(surface)];
        if ([s isKindOfClass:[LWActivityView class]]) return (LWActivityView *)s;
    }
    return nil;
}

- (void)stopBackgroundWork:(id)sender {
    (void)sender;
    if ([recorder isRecording]) [self stopActiveRecording:nil];
    if ([engine isPlaying] || [self isPlaybackConnecting] || [engine isPaused]) [self stopPlayback:nil];
    LWActivityView *av = [self activityContentView];
    if (av) [av refresh];
    LWSyncTraySession((LWMediaSession *)mprisSession, self);
    if (mainWindow != nil && ![mainWindow isVisible] && !(pipWindow && [pipWindow isVisible])) {
        if (activityWindow && [activityWindow isVisible]) {
            [activityWindow close];
            [[LMLifetime shared] retireWindow:activityWindow];
        }
        [[LMLifetime shared] exitIfIdle];
    }
}

- (NSSize)windowWillResize:(NSWindow *)sender toSize:(NSSize)frameSize {
    if (sender == pipWindow && pipSession) {
        return [pipSession fittedSizeForProposedSize:frameSize];
    }
    return frameSize;
}

- (BOOL)windowShouldClose:(id)sender {
    if (sender == movieWindow) {
        [self clearMoviePlayback];
        [self stopPlayback:nil];
        [self setMoviePresentation:NO];
        [self flushCheckpointSilently];
        if ([recorder isRecording]) {
            [self performSelector:@selector(syncBackgroundTrayAfterClose) withObject:nil afterDelay:0.03];
        }
        return YES;
    }
    if (sender == pipWindow) {
        BOOL localMovie = playingMoviePath != nil;
        BOOL hasActive = ([engine isPlaying] || [self isPlaybackConnecting] || [engine isPaused]);
        BOOL shouldStop = NO;
        [pipSession closePipWithActivePlayback:hasActive shouldStopPlayback:&shouldStop];
        pipMode = NO;
        if (shouldStop || localMovie) {
            [self clearMoviePlayback];
            [self stopPlayback:nil];
            [self setMoviePresentation:NO];
        }
        [self flushCheckpointSilently];
        if ([recorder isRecording]) {
            [self performSelector:@selector(syncBackgroundTrayAfterClose) withObject:nil afterDelay:0.03];
        }
        [[LMLifetime shared] retireWindow:pipWindow];
        [self updateLifetimeActivities];
        return YES;
    }
    if (sender == mainWindow) {
        LWRootView *root = [self rootView];
        if (root && root->sourceSheet && ![root->sourceSheet isHidden]) {
            [self dismissSourceSheet:nil];
            return NO;
        }
        if (root && root->directorySheet && ![root->directorySheet isHidden]) {
            [self dismissDirectorySheet:nil];
            return NO;
        }
        if (playingMoviePath) {
            [self clearMoviePlayback];
            [self stopPlayback:nil];
        }
        [self flushCheckpointSilently];
        if ([recorder isRecording] || [engine isPlaying] || [self isPlaybackConnecting]) {
            [self performSelector:@selector(syncBackgroundTrayAfterClose) withObject:nil afterDelay:0.03];
        }
        return YES;
    }
    if (sender == activityWindow) {
        if (![mainWindow isVisible] && ![self isMovieWindowVisible] && ![pipWindow isVisible] && !LWTrayHasHost((LWMediaSession *)mprisSession)) {
            if ([recorder isRecording]) [self stopActiveRecording:nil];
            if ([engine isPlaying] || [self isPlaybackConnecting]) [self stopPlayback:nil];
        }
        return YES;
    }
    return YES;
}

- (void)windowDidResize:(NSNotification *)note {
    if ([note object] == mainWindow) [self layoutViews];
}

// ---- Modes, Sidebar, Theatre, Search ----

- (void)modeSegmentChanged:(id)sender {
    LWWorkingMode next = (LWWorkingMode)[sender selectedIndex];
    if (next == LWModeLive) [self switchToLiveMode:sender];
    else if (next == LWModeGuide) [self switchToGuideMode:sender];
    else if (next == LWModeRecordings) [self switchToRecordingsMode:sender];
}

- (void)focusWorkingPane {
    LWRootView *root = [self rootView];
    if (!root) return;
    NSView *next = root->videoStage;
    if (![root->starterView isHidden]) next = root->starterView->starterBtn;
    else if (![root->navScroll isHidden] && compactPane == LMNavigation) next = root->navList;
    else if (![root->channelScroll isHidden]) next = root->channelList;
    else if (![root->recordingsView isHidden]) next = root->recordingsView->listView;
    else if (![root->guideView isHidden]) { [root->guideView focusGrid]; return; }
    if (![mainWindow makeFirstResponder:next]) [mainWindow makeFirstResponder:nil];
}

- (void)showWorkingPage:(NSResponder *)before {
    [self layoutViews];
    if ([mainWindow firstResponder] != before || before == mainWindow) [self focusWorkingPane];
}

- (void)switchToLiveMode:(id)sender {
    (void)sender;
    if (moviePresentation) [self showWatch:nil];
    NSResponder *before = [mainWindow firstResponder];
    workingMode = LWModeLive;
    if (compactPane == LMNavigation) compactPane = LMList;
    [[self rootView]->modeSegments setSelectedIndex:LWModeLive];
    [self reloadAllData];
    [self showWorkingPage:before];
    [self checkpointSoon];
}

- (void)switchToGuideMode:(id)sender {
    (void)sender;
    if (moviePresentation) [self showWatch:nil];
    workingMode = LWModeGuide;
    compactPane = LMDetail;
    [[self rootView]->modeSegments setSelectedIndex:LWModeGuide];
    [[self rootView]->guideView reloadData];
    [self layoutViews];
    [[self rootView]->guideView focusGrid];
    [self checkpointSoon];
}

- (void)switchToRecordingsMode:(id)sender {
    (void)sender;
    if (moviePresentation) [self showWatch:nil];
    NSResponder *before = [mainWindow firstResponder];
    workingMode = LWModeRecordings;
    compactPane = LMDetail;
    [[self rootView]->modeSegments setSelectedIndex:LWModeRecordings];
    [[self rootView]->recordingsView reloadData];
    [[self rootView]->navList rebuildRows];
    [self showWorkingPage:before];
    [self checkpointSoon];
}

- (void)sidebarShowPage:(LMPane)pane { compactPane = pane; }

- (void)toggleSidebar:(id)sender {
    LWRootView *root = [self rootView];
    if (!root || [root->sidebarBtn isHidden]) return;
    BOOL returnToChannels = [root->channelScroll isHidden] && [mainWindow firstResponder] == root->videoStage;
    LMSidebarToggle(root);
    if (returnToChannels && ![root->channelScroll isHidden]) [mainWindow makeFirstResponder:root->channelList];
}

- (void)resetSidebar:(id)sender { [LMSidebarFor([self rootView],NO) reset]; }

- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point {
    LWRootView *root = [self rootView];
    if ([NSApp keyWindow] != mainWindow || !root || workingMode != LWModeLive ||
        [root->sidebarBtn isHidden] || ![root->sourceSheet isHidden] ||
        ![root->directorySheet isHidden]) return nil;
    LMColumnOptions pages = {.hasNavigation=YES, .hasList=YES};
    if (!LMSinglePage([root bounds], pages, YES)) return nil;
    BOOL categories = ![root->navScroll isHidden];
    BOOL channels = ![root->channelScroll isHidden];
    if (direction < 0 && channels && !categories) return @"Categories";
    if (direction > 0 && categories && !channels && forwardToChannels) return @"Channels";
    return nil;
}
- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point {
    if (![self lumenNavigationTitle:direction at:point]) return;
    if (direction < 0) [self compactBackAction:nil];
    else {
        forwardToChannels = NO;
        compactPane = LMList;
        [self layoutViews];
        [self focusWorkingPane];
    }
}

- (void)compactBackAction:(id)sender {
    LWRootView *root = [self rootView];
    forwardToChannels = workingMode == LWModeLive && ![root->channelScroll isHidden] &&
                        [root->navScroll isHidden];
    compactPane = workingMode == LWModeLive && [root->channelScroll isHidden] ? LMList : LMNavigation;
    [self layoutViews];
    [self focusWorkingPane];
}

- (void)revealTheatreControls {
    LWRootView *root = [self rootView];
    if (!root) return;
    root->lastTheatreInteraction = LMMotionNow();
    [self updateTheatreControls];
}

- (BOOL)isChannelBadgeShown {
    return !(theatreMode || fullScreenMode) || [self rootView]->theatreControlsVisible;
}

// The controls stay while they are used or nothing plays, and leave after a while of watching.
- (void)updateTheatreControls {
    LWRootView *root = [self rootView];
    if (!root || !(theatreMode || fullScreenMode)) return;
    BOOL sheetOpen = ![root->sourceSheet isHidden] || ![root->directorySheet isHidden] || LMWindowHasActiveSheet(mainWindow);
    BOOL visible = !sheetOpen && (![engine isPlaying] ||
        LMMotionNow() - root->lastTheatreInteraction < LMMediaControlsIdleMs / 1000.0 ||
        [root->transportBar isInUseByKeyboard:root->theatreKeyboardControls]);
    if (!visible && !sheetOpen) LWHidePointerInFullScreen(mainWindow);
    if (root->theatreControlsVisible == visible) return;
    NSResponder *focus = [mainWindow firstResponder];
    if (!visible && [focus isKindOfClass:[NSView class]] && [(NSView *)focus isDescendantOf:root->transportBar]) {
        [mainWindow makeFirstResponder:root->videoStage];
    }
    root->theatreControlsVisible = visible;
    [self layoutViews];
}

- (void)toggleTheatreMode:(id)sender {
    (void)sender;
    theatreMode = !theatreMode;
    LWRootView *root = [self rootView];
    if (fullScreenMode && !theatreMode) {
        [self toggleFullScreen:nil];
        return;
    }
    [self syncAppearance];
    if (root) root->theatreKeyboardControls = NO;
    [self revealTheatreControls]; // They show the way back, then leave.
    [self layoutViews];
}

- (void)toggleFullScreen:(id)sender {
    (void)sender;
    if (moviePresentation) {
        if ([self isMovieWindowVisible]) {
            LMWindowSetFullScreen(movieWindow, !LMWindowIsFullScreen(movieWindow));
        }
        return;
    }
    fullScreenMode = !fullScreenMode;
    theatreMode = fullScreenMode;
    if (!fullScreenMode) [NSCursor setHiddenUntilMouseMoves:NO];
    LWRootView *root = [self rootView];
    if (root) root->theatreKeyboardControls = NO;
    [self revealTheatreControls];
    if (LMWindowSupportsFullScreen()) {
        LMWindowSetFullScreen(mainWindow, fullScreenMode);
    } else if ([mainWindow respondsToSelector:@selector(toggleFullScreen:)]) {
        [mainWindow toggleFullScreen:nil];
    } else if (![mainWindow utilityMaximized] && fullScreenMode) {
        [mainWindow maximizeAfterMap];
    } else if ([mainWindow utilityMaximized] && !fullScreenMode) {
        [mainWindow maximizeAfterMap];
    }
    [self syncAppearance];
    [self layoutViews];
}

// ---- Picture in Picture Mode ----

- (BOOL)isInPictureInPicture {
    return pipMode && [pipSession isActive];
}

- (void)closePipWindowAction:(id)sender {
    (void)sender;
    if (pipWindow) {
        [pipWindow performClose:sender];
    }
}

- (void)buildPipWindowIfNeeded {
    if (pipWindow) return;
    NSSize defSz = [pipSession defaultSize];
    NSRect frame = NSMakeRect(0.0, 0.0, defSz.width, defSz.height);
    LWPipWindow *win = [[LWPipWindow alloc] initWithContentRect:frame
                                                      styleMask:(NSTitledWindowMask | NSClosableWindowMask |
                                                                 NSMiniaturizableWindowMask | NSResizableWindowMask)
                                                        backing:NSBackingStoreBuffered
                                                          defer:NO];
    win->controller = self;
    [win setTitle:[pipSession windowTitle]];
    [win setLevel:NSFloatingWindowLevel];
    [win setReleasedWhenClosed:NO];
    [win setContentMinSize:[pipSession minSize]];
    [win setContentMaxSize:[pipSession maxSize]];
    [win setContentAspectRatio:NSMakeSize(16.0, 9.0)];
    [win setDelegate:self];
    LWPipContentView *content = [[[LWPipContentView alloc] initWithFrame:frame controller:self] autorelease];
    [win setContentView:content];
    [win recalculateKeyViewLoop];
    pipWindow = win;
}

- (void)enterPictureInPicture:(id)sender {
    (void)sender;
    if (pipMode && pipWindow && [pipWindow isVisible]) {
        [pipWindow makeKeyAndOrderFront:nil];
        return;
    }
    if (playingMoviePath && ([engine videoWidth] <= 0 ||
        !([engine isPlaying] || [engine isPaused]))) return;
    if (!playingMoviePath && [engine state] == LWPlayerStopped && ![self isPlaybackConnecting]) {
        LWChannel *sel = [self selectedChannel];
        if (sel) [self playChannel:sel];
    }
    if (fullScreenMode) [self leaveWatchFullScreen];
    if ([self isMovieWindowVisible] && LMWindowIsFullScreen(movieWindow)) {
        LMWindowSetFullScreen(movieWindow, NO);
    }
    theatreMode = NO;
    [self buildPipWindowIfNeeded];
    [pipSession enterPip];
    pipMode = YES;
    LWPipContentView *pv = (LWPipContentView *)[pipWindow contentView];
    if ([pv isKindOfClass:[LWPipContentView class]]) [pv refreshState];
    [pipWindow makeKeyAndOrderFront:nil];
    [[LMLifetime shared] openWindow:pipWindow];
    if ([self isMovieWindowVisible]) {
        [movieWindow orderOut:nil];
        [[LMLifetime shared] retireWindow:movieWindow];
    }
    if (mainWindow) {
        [mainWindow orderOut:nil];
        [[LMLifetime shared] retireWindow:mainWindow];
    }
    [self updateTransportAndEPG];
    [self updateLifetimeActivities];
}

- (void)exitPictureInPicture:(id)sender {
    (void)sender;
    if (!pipMode && !(pipWindow && [pipWindow isVisible])) return;
    if (moviePresentation) {
        [self presentMovieWindow];
        [self updateLifetimeActivities];
        return;
    }
    [pipSession returnToFullWindow];
    pipMode = NO;
    [self buildMainWindowIfNeeded];
    if ([mainWindow isMiniaturized]) [mainWindow deminiaturize:nil];
    [mainWindow makeKeyAndOrderFront:nil];
    [[LMLifetime shared] openWindow:mainWindow];
    [NSApp activateIgnoringOtherApps:YES];
    if (pipWindow) {
        [pipWindow orderOut:nil];
        [[LMLifetime shared] retireWindow:pipWindow];
    }
    [self layoutViews];
    [self updateTransportAndEPG];
    [self updateLifetimeActivities];
}

- (void)togglePictureInPicture:(id)sender {
    if ([self isInPictureInPicture]) [self exitPictureInPicture:sender];
    else [self enterPictureInPicture:sender];
}

- (void)cycleAspectMode:(id)sender {
    (void)sender;
    aspectMode = (LWAspectMode)((aspectMode + 1) % 4);
    NSString *names[] = { @"Fit", @"Fill", @"16:9", @"4:3" };
    [self showToast:[NSString stringWithFormat:@"Aspect ratio: %@", names[aspectMode]]];
    [self updateTransportAndEPG];
    [self checkpointSoon];
}

- (CGFloat)guideSplitRatio {
    return savedGuideRatio;
}

- (void)setGuideSplitRatio:(CGFloat)ratio {
    CGFloat clamped = MIN(0.78, MAX(0.22, ratio));
    if (fabs(clamped - savedGuideRatio) < 0.001) return;
    savedGuideRatio = clamped;
    [self layoutViews];
    LWRootView *root = [self rootView];
    if (root && root->guideSplitter) {
        NSAccessibilityPostNotification(root->guideSplitter, NSAccessibilityValueChangedNotification);
    }
}

- (void)expandGuideSplit:(id)sender {
    (void)sender;
    [self setGuideSplitRatio:(savedGuideRatio + 0.08)];
    [self checkpointSoon];
}

- (void)shrinkGuideSplit:(id)sender {
    (void)sender;
    [self setGuideSplitRatio:(savedGuideRatio - 0.08)];
    [self checkpointSoon];
}

- (void)resetGuideSplit:(id)sender {
    (void)sender;
    [self setGuideSplitRatio:0.54];
    [self checkpointSoon];
}

- (void)returnToPlayingChannel:(id)sender {
    (void)sender;
    LWChannel *playing = [self playingChannel];
    if (!playing) return;
    NSString *pid = [playing channelId];
    if (![pid length]) return;
    [selectedChannelId release];
    selectedChannelId = [pid copy];
    LWRootView *root = [self rootView];
    if (root) {
        NSArray *visible = [self currentFilteredChannels];
        [root->channelList reloadChannels:visible selectedId:selectedChannelId];
        NSUInteger idx = [visible indexOfObject:playing];
        if (idx != NSNotFound) {
            [root->channelList scrollRectToVisible:[root->channelList rectForRow:idx]];
        }
        [root->guideView reloadData];
    }
    [self updateTransportAndEPG];
    [self checkpointSoon];
}

- (void)focusSearch:(id)sender {
    (void)sender;
    LWRootView *root = [self rootView];
    if (!root) return;
    // The search field and what it finds are not on a stage that is only the picture.
    if (fullScreenMode) [self toggleFullScreen:sender];
    else if (theatreMode) [self toggleTheatreMode:sender];
    if (workingMode == LWModeLive && [root->channelScroll isHidden]) {
        compactPane = LMList;
        [self layoutViews];
    }
    [mainWindow makeFirstResponder:root->searchField];
}

- (void)clearSearch:(id)sender {
    (void)sender;
    LWRootView *root = [self rootView];
    if (!root) return;
    [root->searchField setStringValue:@""];
    [searchQuery release];
    searchQuery = [@"" copy];
    if (preSearchChannelId) {
        [selectedChannelId release];
        selectedChannelId = [preSearchChannelId copy];
        [preSearchChannelId release];
        preSearchChannelId = nil;
    }
    [self reloadChannelList];
    [self focusWorkingPane];
}

- (void)controlTextDidChange:(NSNotification *)note {
    LWRootView *root = [self rootView];
    if (!root || [note object] != root->searchField) return;
    NSString *val = [root->searchField currentEditor]
        ? [[root->searchField currentEditor] string]
        : [root->searchField stringValue];
    if (![searchQuery length] && [val length] && !preSearchChannelId) {
        preSearchChannelId = [selectedChannelId copy];
    }
    if (workingMode == LWModeLive && [root->channelScroll isHidden] && !theatreMode && !fullScreenMode) {
        compactPane = LMList;
        [self layoutViews];
    }
    [searchQuery release];
    searchQuery = [(val ?: @"") copy];
    if (![searchQuery length] && preSearchChannelId) {
        [selectedChannelId release];
        selectedChannelId = [preSearchChannelId copy];
        [preSearchChannelId release];
        preSearchChannelId = nil;
    }
    [self reloadChannelList];
}

// ---- Sources, Add Sheet, Import/Export ----

- (LWSource *)activeManagedSource {
    if ([selectedScope hasPrefix:@"source:"]) {
        return [library sourceForId:[selectedScope substringFromIndex:7]];
    }
    NSArray *srcs = [library sources];
    if ([srcs count] == 1) return [srcs objectAtIndex:0];
    return nil;
}

- (void)showAddSourceSheet:(id)sender {
    (void)sender;
    [self buildMainWindowIfNeeded];
    LWRootView *root = [self rootView];
    if (!root) return;
    if (root->directorySheet && ![root->directorySheet isHidden]) {
        [self dismissDirectorySheet:nil];
    }
    [root->sourceSheet->previousResponder release];
    root->sourceSheet->previousResponder = [[mainWindow firstResponder] retain];
    [root->sourceSheet configureForAdd];
    [root->sourceSheet setHidden:NO];
    [self layoutViews];
    [root->sourceSheet focusFirstField];
}

- (void)showEditSourceSheet:(LWSource *)source {
    if (!source) return;
    [self buildMainWindowIfNeeded];
    LWRootView *root = [self rootView];
    if (!root) return;
    if (root->directorySheet && ![root->directorySheet isHidden]) {
        [self dismissDirectorySheet:nil];
    }
    [root->sourceSheet->previousResponder release];
    root->sourceSheet->previousResponder = [[mainWindow firstResponder] retain];
    [root->sourceSheet configureForEditSource:source];
    [root->sourceSheet setHidden:NO];
    [self layoutViews];
    [root->sourceSheet focusFirstField];
}

- (void)editSelectedSource:(id)sender {
    (void)sender;
    LWSource *src = [self activeManagedSource];
    if (src) [self showEditSourceSheet:src];
}

- (void)removeSelectedSource:(id)sender {
    (void)sender;
    LWSource *src = [self activeManagedSource];
    if (src) [self removeSource:src];
}

- (void)dismissSourceSheet:(id)sender {
    (void)sender;
    LWRootView *root = [self rootView];
    if (!root || [root->sourceSheet isHidden]) return;
    [root->sourceSheet setHidden:YES];
    NSResponder *prev = root->sourceSheet->previousResponder;
    if (prev && [prev acceptsFirstResponder] && (![prev isKindOfClass:[NSView class]] || ![(NSView *)prev isHiddenOrHasHiddenAncestor])) {
        [mainWindow makeFirstResponder:prev];
    } else {
        [self focusWorkingPane];
    }
    [root->sourceSheet->previousResponder release];
    root->sourceSheet->previousResponder = nil;
    [self layoutViews];
}

- (void)showDirectorySheet:(id)sender {
    (void)sender;
    [self buildMainWindowIfNeeded];
    LWRootView *root = [self rootView];
    if (!root) return;
    NSResponder *savedPrev = nil;
    if (root->sourceSheet && ![root->sourceSheet isHidden]) {
        savedPrev = [root->sourceSheet->previousResponder retain];
        [self dismissSourceSheet:nil];
    } else {
        savedPrev = [[mainWindow firstResponder] retain];
    }
    [root->directorySheet->previousResponder release];
    root->directorySheet->previousResponder = savedPrev;
    [root->directorySheet refreshState];
    [root->directorySheet setHidden:NO];
    [self layoutViews];
    [root->directorySheet focusList];
}

- (void)dismissDirectorySheet:(id)sender {
    (void)sender;
    LWRootView *root = [self rootView];
    if (!root || [root->directorySheet isHidden]) return;
    [root->directorySheet setHidden:YES];
    NSResponder *prev = root->directorySheet->previousResponder;
    if (prev && [prev acceptsFirstResponder] && (![prev isKindOfClass:[NSView class]] || ![(NSView *)prev isHiddenOrHasHiddenAncestor])) {
        [mainWindow makeFirstResponder:prev];
    } else {
        [self focusWorkingPane];
    }
    [root->directorySheet->previousResponder release];
    root->directorySheet->previousResponder = nil;
    [self layoutViews];
}

// The page that asked is gone, so the keyboard goes to the channels.
- (void)leaveFirstRun {
    LWRootView *root = [self rootView];
    BOOL asked = root && ![root->starterView isHidden];
    [self reloadAllData];
    [self layoutViews];
    if (asked && [root->starterView isHidden]) [self focusWorkingPane];
}

- (void)installRecommendedStarterBundle:(id)sender {
    (void)sender;
    NSArray *entries = [LWPublicCatalog recommendedStarterEntries];
    NSMutableArray *added = [NSMutableArray array];
    for (LWCatalogEntry *entry in entries) {
        if (![library sourceForId:[entry entryId]]) {
            LWSource *src = [entry toSource];
            if (src) {
                [library addOrUpdateSource:src];
                [added addObject:src];
            }
        }
    }
    if (![added count]) {
        [self showToast:@"You already have these channels"];
        return;
    }
    [self refreshSources:nil];
    [self leaveFirstRun];
    [self checkpointSoon];
}

- (void)toggleCatalogEntry:(LWCatalogEntry *)entry {
    if (!entry) return;
    NSString *eid = [entry entryId];
    LWSource *existing = [library sourceForId:eid];
    if (existing) {
        [fetcher cancelSourceId:eid];
        [library removeSourceId:eid];
        LWRootView *root = [self rootView];
        if (![fetcher isFetching] && root) {
            [root->refreshSpinner setWorkingDelayed:NO];
        }
        [self reloadAllData];
        [self checkpointSoon];
        [self showToast:[NSString stringWithFormat:@"Removed %@", [entry name] ?: @"channels"]];
    } else {
        LWSource *src = [entry toSource];
        if (!src) return;
        [library addOrUpdateSource:src];
        [self refreshSingleSource:src];
        [self leaveFirstRun];
        [self checkpointSoon];
        [self showToast:[NSString stringWithFormat:@"Getting %@…", [entry name] ?: @"channels"]];
    }
}

- (void)openPlaylistOrStreamPanel:(id)sender {
    (void)sender;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseFiles:YES];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:NO];
    [panel setAllowedFileTypes:[LWVideoExtensions() arrayByAddingObjectsFromArray:[NSArray arrayWithObjects:@"m3u", @"m3u8", nil]]];
    if ([panel runModal] == NSOKButton && [[panel filenames] count]) {
        NSString *path = [[panel filenames] objectAtIndex:0];
        [self lumenOpenURLs:[NSArray arrayWithObject:path] action:nil options:nil];
    }
}

- (void)exportPlaylistPanel:(id)sender {
    (void)sender;
    NSArray *list = [self currentFilteredChannels];
    if (![list count]) {
        [self showToast:@"There are no channels to save"];
        return;
    }
    NSSavePanel *panel = [NSSavePanel savePanel];
    [panel setAllowedFileTypes:[NSArray arrayWithObject:@"m3u8"]];
    [panel setNameFieldStringValue:@"watch-channels.m3u8"];
    if ([panel runModal] == NSOKButton) {
        NSString *content = [LWM3UParser exportM3UForChannels:list];
        BOOL ok = [content writeToFile:[panel filename] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        [self showToast:ok ? @"Channel list saved" : @"The list couldn’t be saved there"];
    }
}

- (void)refreshButtonClicked:(id)sender {
    if ([fetcher isFetching]) [self cancelRefresh:sender];
    else [self refreshSources:sender];
}

- (void)refreshSingleSource:(LWSource *)source {
    if (!source) return;
    LWRootView *root = [self rootView];
    [root->refreshSpinner setWorkingDelayed:YES];
    [fetcher fetchSource:source];
}

- (void)removeSource:(LWSource *)source {
    if (!source) return;
    NSString *sid = [source sourceId];
    [fetcher cancelSourceId:sid];
    if ([library removeSourceId:sid]) {
        [self reloadAllData];
        [self showToast:[NSString stringWithFormat:@"Removed “%@”", [source name] ?: @"channels"]];
        [self checkpointSoon];
    }
}

- (void)refreshSources:(id)sender {
    (void)sender;
    NSArray *srcs = [library sources];
    if (![srcs count]) {
        [self showToast:@"There are no channels to refresh yet"];
        return;
    }
    LWRootView *root = [self rootView];
    if (root) [root->refreshSpinner setWorkingDelayed:YES];
    for (LWSource *src in srcs) {
        if ([src isEnabled]) [fetcher fetchSource:src];
    }
}

- (void)cancelRefresh:(id)sender {
    (void)sender;
    [fetcher cancelAll];
    LWRootView *root = [self rootView];
    if (root) [root->refreshSpinner setWorkingDelayed:NO];
    [self showToast:@"Refresh stopped"];
}

- (void)sourceFetcher:(LWSourceFetcher *)f
     didFinishSourceId:(NSString *)sourceId
              playlist:(LWM3UParseResult *)playlist
                 guide:(LWXMLTVParseResult *)guide
                 error:(NSString *)errorMessage {
    (void)f;
    LWSource *src = [library sourceForId:sourceId];
    if (!src) {
        LWRootView *r = [self rootView];
        if (![fetcher isFetching] && r) [r->refreshSpinner setWorkingDelayed:NO];
        return;
    }

    [src setLastError:errorMessage];
    if (playlist) {
        [library replaceChannels:[playlist channels] forSourceId:sourceId];
        if ([[playlist playlistTitle] length] &&
            ([[src name] isEqualToString:@"Playlist"] || [LWSource isGenericAutoHostName:[src name]])) {
            [src setName:[playlist playlistTitle]];
        }
        if ([[playlist embeddedEPGURL] length]) {
            [src setAutoEPGLocation:[playlist embeddedEPGURL]];
        }
        [src setLastRefreshed:[[NSDate date] timeIntervalSince1970]];
    } else if (errorMessage) {
        // The channels from the last time stay: a website that is down now may be back in an hour.
        [self showToast:[NSString stringWithFormat:@"%@: %@", [src name] ?: @"Your channels", errorMessage]];
    }
    if (guide) [library mergeEPGResult:guide forSourceId:sourceId];

    [library addOrUpdateSource:src];
    if (![fetcher isFetching]) {
        LWRootView *r = [self rootView];
        if (r) [r->refreshSpinner setWorkingDelayed:NO];
    }
    [self reloadAllData];
    [self checkpointSoon];
    if (![fetcher isFetching]) [self findLanguages];
}

// ---- Channels, Favorites, Clipboard, Undo/Redo ----

- (NSMenu *)contextMenuForChannel:(LWChannel *)channel {
    if (!channel) return nil;
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Channel"] autorelease];
    BOOL isFav = [library isFavoriteChannelId:[channel channelId]];

    NSMenuItem *watchItem = [menu addItemWithTitle:@"Watch Channel" action:@selector(menuWatchChannel:) keyEquivalent:@""];
    [watchItem setTarget:self];
    [watchItem setRepresentedObject:channel];

    NSMenuItem *favItem = [menu addItemWithTitle:isFav ? @"Remove from Favorites" : @"Add to Favorites"
                                          action:@selector(menuToggleFavoriteChannel:)
                                   keyEquivalent:@""];
    [favItem setTarget:self];
    [favItem setRepresentedObject:channel];

    if ([selectedScope isEqualToString:@"favorites"] && isFav) {
        NSMenuItem *upItem = [menu addItemWithTitle:@"Move Favorite Up" action:@selector(moveFavoriteUp:) keyEquivalent:@""];
        [upItem setTarget:self];
        NSMenuItem *downItem = [menu addItemWithTitle:@"Move Favorite Down" action:@selector(moveFavoriteDown:) keyEquivalent:@""];
        [downItem setTarget:self];
    }

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *recItem = [menu addItemWithTitle:[recorder isRecording] ? @"Stop Recording" : @"Record"
                                          action:@selector(menuRecordChannel:)
                                   keyEquivalent:@""];
    [recItem setTarget:self];
    [recItem setRepresentedObject:channel];

    NSMenuItem *copyItem = [menu addItemWithTitle:@"Copy Channel Link" action:@selector(menuCopyStreamAddress:) keyEquivalent:@""];
    [copyItem setTarget:self];
    [copyItem setRepresentedObject:channel];

    return menu;
}

- (void)menuWatchChannel:(NSMenuItem *)item {
    LWChannel *ch = [item representedObject];
    if (ch) [self playChannel:ch];
}

- (void)menuToggleFavoriteChannel:(NSMenuItem *)item {
    LWChannel *ch = [item representedObject];
    if (!ch) return;
    [library toggleFavoriteForChannelId:[ch channelId]];
    [self reloadAllData];
    [self checkpointSoon];
}

- (void)menuRecordChannel:(NSMenuItem *)item {
    LWChannel *ch = [item representedObject];
    if ([recorder isRecording]) [self stopActiveRecording:nil];
    else if (ch) [self startRecordingChannel:ch programTitle:nil];
}

- (void)menuCopyStreamAddress:(NSMenuItem *)item {
    LWChannel *ch = [item representedObject];
    if (!ch || ![[ch streamURI] length]) return;
    LWRootView *root = [self rootView];
    LMCopyPlainText([ch streamURI], root->channelList, [root->channelList lumenContextMenuAnchor]);
    [self showToast:@"Link copied"];
}

- (void)toggleFavoriteSelected:(id)sender {
    (void)sender;
    LWChannel *ch = [self selectedChannel];
    if (!ch) return;
    [library toggleFavoriteForChannelId:[ch channelId]];
    [self reloadAllData];
    [self checkpointSoon];
}

- (void)moveFavoriteUp:(id)sender {
    (void)sender;
    LWChannel *ch = [self selectedChannel];
    if (ch && [library moveFavoriteChannelId:[ch channelId] byOffset:-1]) {
        [self reloadAllData];
        [self checkpointSoon];
    }
}

- (void)moveFavoriteDown:(id)sender {
    (void)sender;
    LWChannel *ch = [self selectedChannel];
    if (ch && [library moveFavoriteChannelId:[ch channelId] byOffset:1]) {
        [self reloadAllData];
        [self checkpointSoon];
    }
}

- (void)restoreDefaultFavorites:(id)sender {
    (void)sender;
    [library restoreDefaultFavoritesFromChannels:[library allChannels]];
    [self reloadAllData];
    [self showToast:@"Restored default favorites"];
    [self checkpointSoon];
}

- (void)copyStreamAddress:(id)sender {
    (void)sender;
    LWChannel *ch = [self playingChannel] ?: [self selectedChannel];
    if (!ch || ![[ch streamURI] length]) return;
    LWRootView *root = [self rootView];
    LMCopyPlainText([ch streamURI], root->channelList, [root->channelList lumenContextMenuAnchor]);
    [self showToast:@"Link copied"];
}

- (void)undoAction:(id)sender {
    (void)sender;
    if (![library canUndo]) return;
    NSString *name = [library undoActionName];
    if ([library performUndo]) {
        [self reloadAllData];
        [self showToast:[NSString stringWithFormat:@"Undid %@", name ?: @"change"]];
        [self checkpointSoon];
    }
}

- (void)redoAction:(id)sender {
    (void)sender;
    if (![library canRedo]) return;
    NSString *name = [library redoActionName];
    if ([library performRedo]) {
        [self reloadAllData];
        [self showToast:[NSString stringWithFormat:@"Redid %@", name ?: @"change"]];
        [self checkpointSoon];
    }
}

// ---- Menu Validation ----

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    SEL a = [item action];
    if (sel_isEqual(a,@selector(toggleSidebar:)) || sel_isEqual(a,@selector(resetSidebar:))) {
        LWRootView *root = [self rootView];
        return root && ![root->sidebarBtn isHidden] && [root->sourceSheet isHidden] && [root->directorySheet isHidden];
    }
    if (sel_isEqual(a, @selector(undoAction:))) {
        return [library canUndo];
    }
    if (sel_isEqual(a, @selector(redoAction:))) {
        return [library canRedo];
    }
    if (sel_isEqual(a, @selector(togglePlayPause:))) {
        return [self canTogglePlayback];
    }
    if (sel_isEqual(a, @selector(showMovie:))) return playingMoviePath && !moviePresentation;
    if (sel_isEqual(a, @selector(showMovieControls:))) return [self isMovieWindowVisible];
    if (sel_isEqual(a, @selector(toggleFullScreen:)) && moviePresentation) {
        [item setTitle:LMWindowIsFullScreen(movieWindow) ? @"Exit Full Screen" : @"Enter Full Screen"];
        return [self isMovieWindowVisible] && LMWindowSupportsFullScreen();
    }
    if (sel_isEqual(a, @selector(chooseLanguage:))) {
        LWRootView *root = [self rootView];
        return root && ![self isFirstRun] && [root->sourceSheet isHidden] && [root->directorySheet isHidden] &&
            (languageFilter || [self hasLanguages]);
    }
    if (sel_isEqual(a, @selector(showAudioTrackMenu:))) return [[engine audioTracks] count] > 0;
    if (sel_isEqual(a, @selector(showSubtitleTrackMenu:))) return [[engine subtitleTracks] count] > 0;
    if (sel_isEqual(a, @selector(stopPlayback:))) {
        return ([engine state] != LWPlayerStopped || [self isPlaybackConnecting]);
    }
    if (sel_isEqual(a, @selector(nextChannel:))) {
        return [self canGoNextChannel];
    }
    if (sel_isEqual(a, @selector(previousChannel:))) {
        return [self canGoPreviousChannel];
    }
    if (sel_isEqual(a, @selector(seekForward:)) || sel_isEqual(a, @selector(seekBackward:))) {
        return [engine isSeekable];
    }
    if (sel_isEqual(a, @selector(toggleRecording:))) {
        [item setTitle:[recorder isRecording] ? @"Stop Recording" : @"Record"];
        return [self canToggleRecording];
    }
    if (sel_isEqual(a, @selector(toggleFavoriteSelected:))) {
        LWChannel *ch = [self selectedChannel];
        if (ch) {
            [item setTitle:[library isFavoriteChannelId:[ch channelId]]
                ? @"Remove from Favorites"
                : @"Add to Favorites"];
            return YES;
        }
        return NO;
    }
    if (sel_isEqual(a, @selector(moveFavoriteUp:)) || sel_isEqual(a, @selector(moveFavoriteDown:))) {
        LWChannel *ch = [self selectedChannel];
        return ch && [library isFavoriteChannelId:[ch channelId]];
    }
    if (sel_isEqual(a, @selector(copyStreamAddress:))) {
        return (([self playingChannel] ?: [self selectedChannel]) != nil);
    }
    if (sel_isEqual(a, @selector(togglePictureInPicture:))) {
        [item setTitle:[self isInPictureInPicture]
            ? @"Return to Full Window"
            : @"Picture in Picture"];
        return [self isInPictureInPicture] || !playingMoviePath ||
            (([engine isPlaying] || [engine isPaused]) && [engine videoWidth] > 0);
    }
    if (sel_isEqual(a, @selector(expandGuideSplit:)) ||
        sel_isEqual(a, @selector(shrinkGuideSplit:)) ||
        sel_isEqual(a, @selector(resetGuideSplit:))) {
        return (workingMode == LWModeGuide && !theatreMode && !fullScreenMode);
    }
    if (sel_isEqual(a, @selector(editSelectedSource:)) ||
        sel_isEqual(a, @selector(removeSelectedSource:))) {
        LWSource *src = [self activeManagedSource];
        if (src && sel_isEqual(a, @selector(editSelectedSource:))) {
            [item setTitle:[NSString stringWithFormat:@"Edit “%@”…", [src name] ?: @"Channel List"]];
        } else if (sel_isEqual(a, @selector(editSelectedSource:))) {
            [item setTitle:@"Edit Channel List…"];
        }
        return (src != nil);
    }
    return YES;
}

// ---- Logo / Badge Helper ----

- (void)drawLogoOrBadgeForChannel:(LWChannel *)ch inRect:(NSRect)rect radius:(CGFloat)radius {
    if (!ch || NSIsEmptyRect(rect)) return;
    LWRootView *root = [self rootView];
    NSString *loc = [ch logoLocation];
    if ([loc length] && ![loc containsString:@"://"]) {
        NSImage *img = [root->logoCache objectForKey:loc];
        if (!img && root) {
            // A missing or unreadable logo is remembered too, or every redraw would look for it again.
            NSDictionary *attrs = [[NSFileManager defaultManager] fileAttributesAtPath:loc traverseLink:YES];
            if ([[attrs fileType] isEqualToString:NSFileTypeRegular] && [attrs fileSize] < 4 * 1024 * 1024) {
                img = [[[NSImage alloc] initWithContentsOfFile:loc] autorelease];
            }
            if ([root->logoCache count] >= 400) [root->logoCache removeAllObjects];
            [root->logoCache setObject:img ? (id)img : (id)[NSNull null] forKey:loc];
        }
        if ((id)img == [NSNull null]) img = nil;
        if (img) {
            [NSGraphicsContext saveGraphicsState];
            [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius] addClip];
            [img drawInRect:rect fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1.0 respectFlipped:YES hints:nil];
            [NSGraphicsContext restoreGraphicsState];
            return;
        }
    }
    LWDrawChannelBadgeArt(rect, ch, radius);
}

// ---- Toast ----

- (void)showToast:(NSString *)message {
    LWRootView *root = [self rootView];
    if (!root || !root->toastView) return;
    [root->toastView showMessage:message];
    [self layoutViews];
}

// ---- CLI & Single-Instance Forwarding ----

- (BOOL)canToggleRecording {
    return [recorder isRecording] || [self playingChannel] != nil || [self selectedChannel] != nil;
}

- (void)updateRecordButton:(LMBarButton *)button palette:(LMPalette)p {
    BOOL recording = [recorder isRecording];
    NSString *label = recording
        ? [NSString stringWithFormat:@"Stop %@", [[recorder activeRecording] formattedDuration] ?: @"0:00"]
        : @"Record";
    [button configure:recording ? @"Stop recording" : @"Record this channel"
                label:label selected:recording palette:p];
    [button setEnabled:[self canToggleRecording]];
}

- (NSString *)playingMovieName {
    return [playingMoviePath lastPathComponent];
}

- (BOOL)canTogglePlayback {
    return playingMoviePath || [self playingChannel] || [self playingRecording] ||
        [engine isPlaying] || [engine isPaused] || [self isPlaybackConnecting] || [self selectedChannel];
}

- (BOOL)isMovieWindowVisible {
    return [movieWindow isVisible];
}

- (void)setMoviePresentation:(BOOL)flag {
    if (moviePresentation == flag) return;
    moviePresentation = flag;
    [[NSNotificationCenter defaultCenter] postNotificationName:LWMoviePresentationDidChangeNotification
                                                        object:self];
}

- (void)rememberMoviePosition {
    if (!playingMovieRevision || pendingMoviePosition > 0 || ![engine isSeekable]) return;
    double seconds = [engine positionSeconds];
    double duration = [engine durationSeconds];
    if (!isfinite(seconds) || !isfinite(duration) || duration <= 0) return;

    if (seconds < 1.0 || seconds >= duration - 0.25) {
        [moviePositions removeObjectForKey:playingMoviePath];
        return;
    }

    NSDictionary *saved = [moviePositions objectForKey:playingMoviePath];
    if ([[saved objectForKey:@"revision"] isEqual:playingMovieRevision] &&
        fabs([[saved objectForKey:@"seconds"] doubleValue] - seconds) < 0.1) return;
    if (!saved && [moviePositions count] >= 100) {
        NSString *oldest = nil;
        NSDate *earliest = [NSDate distantFuture];
        for (NSString *path in moviePositions) {
            NSDate *updated = [[moviePositions objectForKey:path] objectForKey:@"updated"];
            if ([updated compare:earliest] == NSOrderedAscending) {
                oldest = path;
                earliest = updated;
            }
        }
        if (oldest) [moviePositions removeObjectForKey:oldest];
    }
    [moviePositions setObject:[NSDictionary dictionaryWithObjectsAndKeys:
        playingMovieRevision, @"revision", [NSNumber numberWithDouble:seconds], @"seconds",
        [NSDate date], @"updated", nil] forKey:playingMoviePath];
}

- (void)clearMoviePlayback {
    if (!playingMoviePath) return;
    [self rememberMoviePosition];
    [playingMoviePath release];
    playingMoviePath = nil;
    [playingMovieRevision release];
    playingMovieRevision = nil;
    pendingMoviePosition = 0;
    [self checkpointSoon];
}

- (void)presentMovieWindow {
    [self startPlaybackServices];
    if (!movieWindow) movieWindow = [[LWMovieWindow alloc] initWithController:self];
    [self setMoviePresentation:YES];
    [self updateHeaderTitle];
    [movieWindow->movieView revealControls];
    if ([movieWindow isMiniaturized]) [movieWindow deminiaturize:nil];
    [movieWindow makeKeyAndOrderFront:nil];
    [movieWindow makeFirstResponder:movieWindow->movieView->stage];
    [movieWindow->movieView refreshState];
    [NSApp activateIgnoringOtherApps:YES];
    if (mainWindow) {
        if (fullScreenMode) [self leaveWatchFullScreen];
        [mainWindow orderOut:nil];
        [[LMLifetime shared] retireWindow:mainWindow];
    }
    if (pipMode) {
        [pipSession returnToFullWindow];
        pipMode = NO;
        [pipWindow orderOut:nil];
        [[LMLifetime shared] retireWindow:pipWindow];
    }
    if ([activityWindow isVisible]) [activityWindow close];
    LWSyncTraySession((LWMediaSession *)mprisSession, self);
}

- (void)leaveWatchFullScreen {
    fullScreenMode = NO;
    theatreMode = NO;
    [NSCursor setHiddenUntilMouseMoves:NO];
    if (LMWindowSupportsFullScreen()) LMWindowSetFullScreen(mainWindow, NO);
    else if ([mainWindow respondsToSelector:@selector(toggleFullScreen:)]) [mainWindow toggleFullScreen:nil];
    else if ([mainWindow utilityMaximized]) [mainWindow maximizeAfterMap];
    [self layoutViews];
}

- (void)showWatch:(id)sender {
    BOOL wasMovie = moviePresentation;
    [self setMoviePresentation:NO];
    if (wasMovie && playingMoviePath) {
        workingMode = LWModeLive;
        compactPane = LMDetail;
    }
    [self raisePlayer:sender];
    if (movieWindow && wasMovie) {
        if (LMWindowIsFullScreen(movieWindow)) LMWindowSetFullScreen(movieWindow, NO);
        [movieWindow orderOut:nil];
        [[LMLifetime shared] retireWindow:movieWindow];
        [self reloadAllData];
        [self updateTransportAndEPG];
        LWSyncTraySession((LWMediaSession *)mprisSession, self);
    }
}

- (void)showMovie:(id)sender {
    (void)sender;
    if (playingMoviePath) [self presentMovieWindow];
}

- (void)showMovieControls:(id)sender {
    (void)sender;
    if ([self isMovieWindowVisible]) [movieWindow focusPlaybackControls];
}

- (BOOL)openMoviePath:(NSString *)path {
    // The retry command can supply the currently owned path.
    NSString *filePath = [[path copy] autorelease];
    [self clearMoviePlayback];
    [self cancelPendingChannelOpen];
    [playingChannelId release];
    playingChannelId = nil;
    [playingRecordingId release];
    playingRecordingId = nil;
    loadGeneration++;

    playingMoviePath = [filePath copy];
    playingMovieRevision = [LWMovieFileRevision(playingMoviePath) copy];
    NSDictionary *mark = [moviePositions objectForKey:playingMoviePath];
    double seconds = [[mark objectForKey:@"seconds"] doubleValue];
    if (isfinite(seconds) && seconds > 0 && [playingMovieRevision isEqual:[mark objectForKey:@"revision"]]) {
        pendingMoviePosition = seconds;
    }
    lastMovieCheckpoint = LMMotionNow();
    [self presentMovieWindow];
    NSString *uri = [[NSURL fileURLWithPath:playingMoviePath] absoluteString];
    BOOL ok = [engine openURI:uri userAgent:nil referrer:nil isLive:NO autoPlay:YES];
    [self updateHeaderTitle];
    [self updateTransportAndEPG];
    [self updateLifetimeActivities];
    LWPublishMediaSession((LWMediaSession *)mprisSession, self);
    return ok;
}

- (void)updateMoviePlayback {
    if (!playingMoviePath) return;
    double duration = [engine durationSeconds];
    if (pendingMoviePosition > 0 && [engine isSeekable] && duration > 0) {
        if (pendingMoviePosition < duration - 0.25) {
            if (![engine seekAccuratelyToSeconds:pendingMoviePosition]) return;
            if ([self isMovieWindowVisible]) [movieWindow->movieView->transport syncClockAndSliderOnly];
        }
        pendingMoviePosition = 0;
    }
    if ([self isMovieWindowVisible]) [movieWindow->movieView updateControlVisibility];
    NSTimeInterval now = LMMotionNow();
    if (now - lastMovieCheckpoint >= 10.0 && [engine isPlaying]) {
        lastMovieCheckpoint = now;
        [self checkpointSoon];
    }
}

- (BOOL)openCommandLineArguments:(NSArray *)args {
    BOOL literal = NO;
    NSMutableArray *urls = [NSMutableArray array];
    for (NSUInteger i = 1; i < [args count]; i++) {
        NSString *arg = [args objectAtIndex:i];
        if (!literal && [arg isEqualToString:@"--"]) { literal = YES; continue; }
        if (!literal && [arg hasPrefix:@"-"]) {
            if (([arg hasPrefix:@"-GS"] || [arg hasPrefix:@"-NS"] || [arg hasPrefix:@"-Lumen"]) &&
                i + 1 < [args count]) {
                i++;
            }
            continue;
        }
        if ([arg length]) [urls addObject:arg];
    }
    if (![urls count]) return NO;
    [self lumenOpenURLs:urls action:nil options:nil];
    return YES;
}

- (void)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options {
    (void)action; (void)options;
    if (![urls count]) return;
    for (NSString *raw in urls) {
        if (![raw isKindOfClass:[NSString class]] || ![raw length]) continue;
        NSString *loc = raw;
        BOOL local = ![raw containsString:@"://"] || [raw isAbsolutePath];
        if ([raw hasPrefix:@"file:"]) {
            NSURL *url = [NSURL URLWithString:raw];
            if ([url isFileURL] && [[url path] length]) {
                loc = [url path];
                local = YES;
            }
        }
        NSString *ext = [[loc pathExtension] lowercaseString];
        if (local && [LWVideoExtensions() containsObject:ext]) {
            NSString *path = [loc stringByStandardizingPath];
            if (![path isAbsolutePath]) {
                path = [[[NSFileManager defaultManager] currentDirectoryPath] stringByAppendingPathComponent:path];
            }
            [self openMoviePath:[path stringByStandardizingPath]];
            continue;
        }

        [self showWatch:nil];
        if ([ext isEqualToString:@"m3u"] || [ext isEqualToString:@"m3u8"]) {
            // Check if this M3U is already a source, or add it
            LWSource *existing = nil;
            for (LWSource *s in [library sources]) {
                if ([[s m3uLocation] isEqualToString:loc]) { existing = s; break; }
            }
            if (existing) {
                [self refreshSingleSource:existing];
            } else {
                NSString *name = [[loc lastPathComponent] stringByDeletingPathExtension];
                LWSource *src = [LWSource sourceWithId:[[NSUUID UUID] UUIDString]
                                                  name:[name length] ? name : @"Playlist"
                                           m3uLocation:loc
                                           epgLocation:nil];
                [library addOrUpdateSource:src];
                [self refreshSingleSource:src];
            }
        } else {
            // Direct stream URL or an unrecognized local file.
            [self clearMoviePlayback];
            [self cancelPendingChannelOpen];
            loadGeneration++;
            [playingChannelId release];
            playingChannelId = nil;
            [playingRecordingId release];
            playingRecordingId = nil;
            BOOL isLive = ([loc containsString:@"://"] && ![ext isEqualToString:@"ts"] && ![ext isEqualToString:@"mp4"]);
            [engine openURI:loc userAgent:nil referrer:nil isLive:isLive autoPlay:YES];
            [self updateHeaderTitle];
            [self updateTransportAndEPG];
            [self updateLifetimeActivities];
            LWPublishMediaSession((LWMediaSession *)mprisSession, self);
        }
    }
}

- (void)lumenActivateWithOptions:(NSDictionary *)options {
    (void)options;
    [self raisePlayer:nil];
}

// ---- Desktop MCP (`org.lumenstep.MCP`) Live App Bridge ----

- (NSDictionary *)mcpProgramDictionary:(LWProgram *)prog at:(NSTimeInterval)now {
    if (!prog) return nil;
    return [NSDictionary dictionaryWithObjectsAndKeys:
        ([prog programId] ?: @""), @"program_id",
        ([prog title] ?: @""), @"title",
        ([prog subtitle] ?: @""), @"subtitle",
        ([prog category] ?: @""), @"category",
        ([prog synopsis] ?: @""), @"synopsis",
        ([prog episodeNumber] ?: @""), @"episode",
        ([prog formattedTimeRange] ?: @""), @"time_range",
        [NSNumber numberWithDouble:[prog startTimestamp]], @"start_timestamp",
        [NSNumber numberWithDouble:[prog stopTimestamp]], @"stop_timestamp",
        [NSNumber numberWithDouble:[prog progressAt:now]], @"progress",
        nil];
}

- (NSDictionary *)mcpChannelDictionary:(LWChannel *)ch at:(NSTimeInterval)now {
    if (!ch) return nil;
    LWSource *src = [[ch sourceId] length] ? [library sourceForId:[ch sourceId]] : nil;
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        ([ch channelId] ?: @""), @"channel_id",
        ([ch name] ?: @""), @"name",
        ([ch channelNumber] ?: @""), @"number",
        ([ch groupTitle] ?: @""), @"group",
        ([ch languages] ?: [NSArray array]), @"languages",
        ([ch sourceId] ?: @""), @"source_id",
        ([src name] ?: @""), @"source_name",
        ([ch tvgId] ?: @""), @"tvg_id",
        [NSNumber numberWithBool:[library isFavoriteChannelId:[ch channelId]]], @"favorite",
        [NSNumber numberWithBool:[ch isRadio]], @"radio",
        nil];
    LWProgram *cur = [library currentProgramForChannel:ch at:now];
    if (cur) {
        [d setObject:[self mcpProgramDictionary:cur at:now] forKey:@"current_program"];
    }
    LWProgram *nxt = [library nextProgramForChannel:ch at:now];
    if (nxt) {
        [d setObject:[self mcpProgramDictionary:nxt at:now] forKey:@"next_program"];
    }
    return d;
}

- (NSDictionary *)mcpRecordingDictionary:(LWRecording *)rec {
    if (!rec) return nil;
    const char *statusStr = "completed";
    switch ([rec status]) {
        case LWRecordingActive: statusStr = "active"; break;
        case LWRecordingCompleted: statusStr = "completed"; break;
        case LWRecordingFailed: statusStr = "failed"; break;
        case LWRecordingCanceled: statusStr = "canceled"; break;
    }
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        ([rec recordingId] ?: @""), @"recording_id",
        ([rec channelId] ?: @""), @"channel_id",
        ([rec channelName] ?: @""), @"channel_name",
        ([rec programTitle] ?: @""), @"program_title",
        ([rec filePath] ?: @""), @"file_path",
        [NSString stringWithUTF8String:statusStr], @"status",
        [NSNumber numberWithDouble:[rec startedAt]], @"started_at",
        [NSNumber numberWithDouble:[rec durationSeconds]], @"duration_seconds",
        ([rec formattedDuration] ?: @"0:00"), @"formatted_duration",
        [NSNumber numberWithUnsignedLongLong:[rec byteSize]], @"byte_size",
        ([rec formattedByteSize] ?: @"0 B"), @"formatted_size",
        nil];
    if ([[rec errorMessage] length]) {
        [d setObject:(LWRedactStreamURL([rec errorMessage]) ?: @"") forKey:@"error_message"];
    }
    return d;
}

- (NSString *)mcpPlayerStateString {
    if ([self isPlaybackConnecting]) return @"connecting";
    switch ([engine state]) {
        case LWPlayerPlaying: return @"playing";
        case LWPlayerConnecting: return @"connecting";
        case LWPlayerPaused: return @"paused";
        case LWPlayerError: return @"error";
        case LWPlayerStopped:
        default: return @"stopped";
    }
}

- (LWChannel *)mcpResolveChannelFromArguments:(NSDictionary *)args {
    NSString *cid = [[args objectForKey:@"channel_id"] isKindOfClass:[NSString class]]
        ? [[args objectForKey:@"channel_id"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : nil;
    if ([cid length]) {
        LWChannel *exact = [library channelForId:cid];
        if (exact) return exact;
    }

    id rawNum = [args objectForKey:@"channel_number"];
    NSString *cnum = nil;
    if ([rawNum isKindOfClass:[NSString class]]) {
        cnum = [rawNum stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    } else if ([rawNum respondsToSelector:@selector(stringValue)]) {
        cnum = [rawNum stringValue];
    }
    if ([cnum length]) {
        for (LWChannel *ch in [library allChannels]) {
            if ([[ch channelNumber] isEqualToString:cnum]) return ch;
        }
    }

    NSString *q = [[args objectForKey:@"query"] isKindOfClass:[NSString class]]
        ? [[args objectForKey:@"query"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : nil;
    if ([q length]) {
        NSString *qLow = [q lowercaseString];
        LWChannel *prefixHit = nil;
        for (LWChannel *ch in [library allChannels]) {
            NSString *nm = [[ch name] lowercaseString] ?: @"";
            if ([nm isEqualToString:qLow] || [[[ch tvgId] lowercaseString] isEqualToString:qLow]) {
                return ch;
            }
            if (!prefixHit && [nm hasPrefix:qLow]) {
                prefixHit = ch;
            }
        }
        if (prefixHit) return prefixHit;
        NSArray *matches = [library channelsMatchingScope:@"all" query:q];
        if ([matches count]) return [matches objectAtIndex:0];
    }
    return nil;
}

- (NSDictionary *)lumenMCPContext {
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSString *modeStr = moviePresentation ? @"movie" : ((workingMode == LWModeGuide) ? @"guide"
        : (workingMode == LWModeRecordings ? @"recordings" : @"live"));

    NSMutableArray *aTracks = [NSMutableArray array];
    for (LWTrackInfo *t in [engine audioTracks]) {
        [aTracks addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithInteger:[t index]], @"index",
            ([t displayLabel] ?: @""), @"label",
            ([t language] ?: @""), @"language",
            ([t codec] ?: @""), @"codec",
            nil]];
    }
    NSMutableArray *sTracks = [NSMutableArray array];
    for (LWTrackInfo *t in [engine subtitleTracks]) {
        [sTracks addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithInteger:[t index]], @"index",
            ([t displayLabel] ?: @""), @"label",
            ([t language] ?: @""), @"language",
            ([t codec] ?: @""), @"codec",
            nil]];
    }

    NSMutableDictionary *ctx = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:YES], @"running",
        modeStr, @"view_mode",
        [NSNumber numberWithBool:[self isInPictureInPicture]], @"pip_active",
        [NSNumber numberWithBool:([mainWindow isVisible] || [self isMovieWindowVisible])], @"window_visible",
        [NSNumber numberWithBool:[self isMovieWindowVisible]], @"movie_window_visible",
        [NSNumber numberWithBool:([self isMovieWindowVisible] &&
            ![movieWindow->movieView->transport isHidden])], @"movie_controls_visible",
        [NSNumber numberWithBool:([self isMovieWindowVisible] && LMWindowIsFullScreen(movieWindow))], @"movie_full_screen",
        [NSNumber numberWithBool:[NSCursor isHiddenUntilMouseMoves]], @"pointer_hidden",
        [NSNumber numberWithBool:theatreMode || fullScreenMode], @"theatre",
        [NSNumber numberWithBool:((theatreMode || fullScreenMode) &&
            ![[self rootView]->transportBar isHidden])], @"theatre_controls_visible",
        [NSNumber numberWithBool:[self isChannelBadgeShown]], @"channel_badge_visible",
        (selectedScope ?: @"all"), @"selected_scope",
        (searchQuery ?: @""), @"search_query",
        (languageFilter ?: @""), @"language_filter",
        [NSNumber numberWithUnsignedInteger:[[self currentFilteredChannels] count]], @"visible_channel_count",
        [self mcpPlayerStateString], @"player_state",
        [NSNumber numberWithBool:[self hasPendingChannelOpen]], @"pending_switch",
        (LWRedactStreamURL([engine errorMessage]) ?: @""), @"error_message",
        [NSNumber numberWithInteger:(NSInteger)llround([engine volume] * 100.0)], @"volume",
        [NSNumber numberWithBool:[engine isMuted]], @"muted",
        [NSNumber numberWithBool:[engine isSeekable]], @"seekable",
        [NSNumber numberWithDouble:[engine positionSeconds]], @"position_seconds",
        [NSNumber numberWithDouble:[engine durationSeconds]], @"duration_seconds",
        [NSNumber numberWithInt:[engine videoWidth]], @"video_width",
        [NSNumber numberWithInt:[engine videoHeight]], @"video_height",
        ([engine videoCodec] ?: @""), @"video_codec",
        ([engine audioCodec] ?: @""), @"audio_codec",
        [NSNumber numberWithUnsignedLongLong:[engine framesRendered]], @"frames_rendered",
        [NSNumber numberWithInteger:[engine currentAudioTrack]], @"current_audio_track",
        aTracks, @"audio_tracks",
        [NSNumber numberWithInteger:[engine currentSubtitleTrack]], @"current_subtitle_track",
        sTracks, @"subtitle_tracks",
        ([engine currentSubtitleText] ?: @""), @"current_subtitle_text",
        [NSNumber numberWithUnsignedInteger:[[library sources] count]], @"source_count",
        [NSNumber numberWithUnsignedInteger:[[library allChannels] count]], @"channel_count",
        [NSNumber numberWithUnsignedInteger:[[library favoriteIds] count]], @"favorite_count",
        [NSNumber numberWithUnsignedInteger:[[library recordings] count]], @"recording_count",
        ([library groupTitles] ?: [NSArray array]), @"groups",
        nil];

    if (playingMoviePath) [ctx setObject:[self playingMovieName] forKey:@"playing_movie"];
    LWChannel *pCh = [self playingChannel];
    if (pCh) [ctx setObject:[self mcpChannelDictionary:pCh at:now] forKey:@"playing_channel"];
    LWChannel *sCh = [self selectedChannel];
    if (sCh) [ctx setObject:[self mcpChannelDictionary:sCh at:now] forKey:@"selected_channel"];
    LWRecording *pRec = [self playingRecording];
    if (pRec) [ctx setObject:[self mcpRecordingDictionary:pRec] forKey:@"playing_recording"];
    LWRecording *aRec = [recorder isRecording] ? [recorder activeRecording] : nil;
    if (aRec) [ctx setObject:[self mcpRecordingDictionary:aRec] forKey:@"active_recording"];

    return ctx;
}

- (NSDictionary *)lumenMCPPerform:(NSString *)op arguments:(NSDictionary *)args {
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSDictionary *safeArgs = [args isKindOfClass:[NSDictionary class]] ? args : [NSDictionary dictionary];

    if ([op isEqualToString:@"search_channels"]) {
        NSString *scope = [[safeArgs objectForKey:@"scope"] isKindOfClass:[NSString class]]
            ? [safeArgs objectForKey:@"scope"] : @"all";
        NSString *groupFilter = [[safeArgs objectForKey:@"group"] isKindOfClass:[NSString class]]
            ? [[safeArgs objectForKey:@"group"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
            : nil;
        BOOL favOnly = [[safeArgs objectForKey:@"favorites_only"] respondsToSelector:@selector(boolValue)]
            && [[safeArgs objectForKey:@"favorites_only"] boolValue];
        if (favOnly && (![scope length] || [scope isEqualToString:@"all"])) {
            scope = @"favorites";
        }
        NSString *query = [[safeArgs objectForKey:@"query"] isKindOfClass:[NSString class]]
            ? [safeArgs objectForKey:@"query"] : nil;
        NSInteger maxRes = [[safeArgs objectForKey:@"max_results"] respondsToSelector:@selector(integerValue)]
            ? [[safeArgs objectForKey:@"max_results"] integerValue] : 30;
        if (maxRes < 1) maxRes = 1;
        if (maxRes > 100) maxRes = 100;

        NSString *spoken = [[safeArgs objectForKey:@"language"] isKindOfClass:[NSString class]]
            ? [safeArgs objectForKey:@"language"] : nil;
        NSArray *languages = LWLanguageNames(spoken);

        NSArray *matched = [library channelsMatchingScope:scope query:query language:
            [languages count] ? [languages objectAtIndex:0] : spoken];
        NSString *grpLow = [groupFilter length] ? [groupFilter lowercaseString] : nil;
        NSMutableArray *items = [NSMutableArray array];
        NSUInteger totalMatched = 0;
        for (LWChannel *ch in matched) {
            if (favOnly && ![library isFavoriteChannelId:[ch channelId]]) continue;
            if (grpLow) {
                NSString *cg = [[ch groupTitle] lowercaseString] ?: @"";
                if ([cg rangeOfString:grpLow].location == NSNotFound) continue;
            }
            totalMatched++;
            if ((NSInteger)[items count] < maxRes) {
                [items addObject:[self mcpChannelDictionary:ch at:now]];
            }
        }
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ok",
            [NSNumber numberWithUnsignedInteger:totalMatched], @"total_matches",
            items, @"channels",
            nil];
    }

    if ([op isEqualToString:@"get_schedule"]) {
        LWChannel *ch = [self mcpResolveChannelFromArguments:safeArgs];
        if (!ch) ch = [self playingChannel] ?: [self selectedChannel];
        if (!ch) {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                @"No matching channel found for schedule lookup.", @"error",
                nil];
        }
        double hours = [[safeArgs objectForKey:@"hours"] respondsToSelector:@selector(doubleValue)]
            ? [[safeArgs objectForKey:@"hours"] doubleValue] : 6.0;
        if (hours < 0.5) hours = 0.5;
        if (hours > 24.0) hours = 24.0;

        NSArray *progs = [library programsForChannel:ch from:(now - 1800.0) to:(now + hours * 3600.0)];
        NSMutableArray *outProgs = [NSMutableArray arrayWithCapacity:[progs count]];
        for (LWProgram *p in progs) {
            [outProgs addObject:[self mcpProgramDictionary:p at:now]];
        }
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ok",
            [self mcpChannelDictionary:ch at:now], @"channel",
            outProgs, @"programs",
            nil];
    }

    if ([op isEqualToString:@"list_recordings"]) {
        [recorder poll];
        LWRecording *act = [recorder activeRecording];
        if (act) [library addOrUpdateRecording:act];
        NSArray *recs = [library recordings];
        NSMutableArray *items = [NSMutableArray arrayWithCapacity:[recs count]];
        for (LWRecording *r in recs) {
            [items addObject:[self mcpRecordingDictionary:r]];
        }
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ok",
            items, @"recordings",
            nil];
    }

    if ([op isEqualToString:@"play_channel"]) {
        NSString *recId = [[safeArgs objectForKey:@"recording_id"] isKindOfClass:[NSString class]]
            ? [[safeArgs objectForKey:@"recording_id"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
            : nil;
        if ([recId length]) {
            LWRecording *rec = [library recordingForId:recId];
            if (!rec) {
                return [NSDictionary dictionaryWithObjectsAndKeys:
                    [NSNumber numberWithBool:NO], @"ok",
                    [NSString stringWithFormat:@"Recording not found: %@", recId], @"error",
                    nil];
            }
            BOOL ok = [self playRecording:rec];
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:ok], @"ok",
                [self mcpPlayerStateString], @"player_state",
                [self mcpRecordingDictionary:rec], @"playing_recording",
                nil];
        }

        LWChannel *ch = [self mcpResolveChannelFromArguments:safeArgs];
        if (!ch) {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                @"No matching channel found in Watch.", @"error",
                nil];
        }
        BOOL ok = [self playChannelImmediate:ch];
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:ok], @"ok",
            [self mcpPlayerStateString], @"player_state",
            (LWRedactStreamURL([engine errorMessage]) ?: @""), @"error_message",
            [self mcpChannelDictionary:ch at:now], @"channel",
            nil];
    }

    if ([op isEqualToString:@"control_playback"]) {
        NSString *act = [[safeArgs objectForKey:@"action"] isKindOfClass:[NSString class]]
            ? [[safeArgs objectForKey:@"action"] lowercaseString] : @"";
        if ([act isEqualToString:@"play"]) {
            if (![engine isPlaying] && ![self isPlaybackConnecting]) [self togglePlayPause:nil];
        } else if ([act isEqualToString:@"pause"]) {
            if ([engine isPlaying] || [self isPlaybackConnecting]) [self togglePlayPause:nil];
        } else if ([act isEqualToString:@"toggle_play_pause"]) {
            [self togglePlayPause:nil];
        } else if ([act isEqualToString:@"stop"]) {
            [self stopPlayback:nil];
        } else if ([act isEqualToString:@"next_channel"]) {
            NSArray *list = [self currentFilteredChannels];
            if ([list count]) {
                LWChannel *cur = [self playingChannel] ?: [self selectedChannel];
                NSUInteger idx = cur ? [list indexOfObject:cur] : NSNotFound;
                NSUInteger nextIdx = (idx == NSNotFound) ? 0 : (idx + 1 < [list count] ? idx + 1 : 0);
                [self playChannelImmediate:[list objectAtIndex:nextIdx]];
            }
        } else if ([act isEqualToString:@"previous_channel"]) {
            NSArray *list = [self currentFilteredChannels];
            if ([list count]) {
                LWChannel *cur = [self playingChannel] ?: [self selectedChannel];
                NSUInteger idx = cur ? [list indexOfObject:cur] : NSNotFound;
                NSUInteger prevIdx = (idx == NSNotFound || idx == 0) ? ([list count] - 1) : (idx - 1);
                [self playChannelImmediate:[list objectAtIndex:prevIdx]];
            }
        } else if ([act isEqualToString:@"mute"]) {
            [engine setMuted:YES];
            [self updateTransportAndEPG];
            [self checkpointSoon];
        } else if ([act isEqualToString:@"unmute"]) {
            [engine setMuted:NO];
            [self updateTransportAndEPG];
            [self checkpointSoon];
        } else if ([act isEqualToString:@"toggle_mute"]) {
            [self toggleMute:nil];
        } else if ([act isEqualToString:@"set_volume"]) {
            if (![[safeArgs objectForKey:@"volume"] respondsToSelector:@selector(doubleValue)]) {
                return [NSDictionary dictionaryWithObjectsAndKeys:
                    [NSNumber numberWithBool:NO], @"ok",
                    @"volume (0..100) is required for set_volume.", @"error", nil];
            }
            double v = [[safeArgs objectForKey:@"volume"] doubleValue] / 100.0;
            if (v < 0.0) v = 0.0;
            if (v > 1.0) v = 1.0;
            [engine setVolume:v];
            if (!playingMoviePath && v > 0.0 && [engine isMuted]) [engine setMuted:NO];
            [self updateTransportAndEPG];
            [self checkpointSoon];
        } else if ([act isEqualToString:@"seek"]) {
            if (![engine isSeekable] || ![[safeArgs objectForKey:@"position_seconds"] respondsToSelector:@selector(doubleValue)]) {
                return [NSDictionary dictionaryWithObjectsAndKeys:
                    [NSNumber numberWithBool:NO], @"ok",
                    @"Current stream is not seekable or position_seconds is missing.", @"error", nil];
            }
            double seconds = [[safeArgs objectForKey:@"position_seconds"] doubleValue];
            if (![self seekMovieOrStreamToSeconds:seconds]) {
                return [NSDictionary dictionaryWithObjectsAndKeys:
                    [NSNumber numberWithBool:NO], @"ok", @"Could not seek to that position.", @"error", nil];
            }
        } else if ([act isEqualToString:@"select_audio_track"]) {
            if (![[safeArgs objectForKey:@"track_index"] respondsToSelector:@selector(integerValue)]) {
                return [NSDictionary dictionaryWithObjectsAndKeys:
                    [NSNumber numberWithBool:NO], @"ok",
                    @"track_index is required for select_audio_track.", @"error", nil];
            }
            [engine selectAudioTrack:[[safeArgs objectForKey:@"track_index"] integerValue]];
            [self updateTransportAndEPG];
        } else if ([act isEqualToString:@"select_subtitle_track"]) {
            if (![[safeArgs objectForKey:@"track_index"] respondsToSelector:@selector(integerValue)]) {
                return [NSDictionary dictionaryWithObjectsAndKeys:
                    [NSNumber numberWithBool:NO], @"ok",
                    @"track_index (-1 for Off) is required for select_subtitle_track.", @"error", nil];
            }
            [engine selectSubtitleTrack:[[safeArgs objectForKey:@"track_index"] integerValue]];
            [self updateTransportAndEPG];
        } else if ([act isEqualToString:@"set_view_mode"]) {
            NSString *vm = [[safeArgs objectForKey:@"view_mode"] isKindOfClass:[NSString class]]
                ? [[safeArgs objectForKey:@"view_mode"] lowercaseString] : @"";
            if ([vm isEqualToString:@"guide"]) [self switchToGuideMode:nil];
            else if ([vm isEqualToString:@"recordings"]) [self switchToRecordingsMode:nil];
            else [self switchToLiveMode:nil];
        } else if ([act isEqualToString:@"enter_pip"]) {
            [self enterPictureInPicture:nil];
        } else if ([act isEqualToString:@"exit_pip"]) {
            [self exitPictureInPicture:nil];
        } else if ([act isEqualToString:@"raise"]) {
            [self raisePlayer:nil];
        } else if ([act isEqualToString:@"toggle_favorite"]) {
            LWChannel *ch = [self mcpResolveChannelFromArguments:safeArgs];
            if (!ch) ch = [self playingChannel] ?: [self selectedChannel];
            if (!ch) {
                return [NSDictionary dictionaryWithObjectsAndKeys:
                    [NSNumber numberWithBool:NO], @"ok",
                    @"No channel selected to toggle favorite.", @"error", nil];
            }
            [library toggleFavoriteForChannelId:[ch channelId]];
            [self reloadAllData];
            [self checkpointSoon];
        } else {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                [NSString stringWithFormat:@"Unknown Watch playback action: %@", act], @"error",
                nil];
        }
        return [self lumenMCPContext];
    }

    if ([op isEqualToString:@"record_stream"]) {
        NSString *act = [[safeArgs objectForKey:@"action"] isKindOfClass:[NSString class]]
            ? [[safeArgs objectForKey:@"action"] lowercaseString] : @"start";
        if ([act isEqualToString:@"stop"]) {
            if (![recorder isRecording]) {
                return [NSDictionary dictionaryWithObjectsAndKeys:
                    [NSNumber numberWithBool:NO], @"ok",
                    @"No recording to stop.", @"error",
                    nil];
            }
            LWRecording *finished = [recorder stopRecordingCanceled:NO];
            if (finished) [library addOrUpdateRecording:finished];
            [self reloadAllData];
            [self updateTransportAndEPG];
            [self layoutViews];
            [self updateLifetimeActivities];
            [self checkpointSoon];
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:YES], @"ok",
                (finished ? [self mcpRecordingDictionary:finished] : [NSDictionary dictionary]), @"recording",
                nil];
        }

        if ([recorder isRecording]) {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                @"Watch is already recording.", @"error",
                [self mcpRecordingDictionary:[recorder activeRecording]], @"active_recording",
                nil];
        }
        LWChannel *ch = [self mcpResolveChannelFromArguments:safeArgs];
        if (!ch) ch = [self playingChannel] ?: [self selectedChannel];
        if (!ch) {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                @"No live channel selected to record.", @"error",
                nil];
        }
        NSString *progTitle = [[safeArgs objectForKey:@"program_title"] isKindOfClass:[NSString class]]
            ? [safeArgs objectForKey:@"program_title"] : nil;
        [self startRecordingChannel:ch programTitle:progTitle];
        BOOL started = [recorder isRecording];
        NSMutableDictionary *res = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:started], @"ok",
            nil];
        if (started && [recorder activeRecording]) {
            [res setObject:[self mcpRecordingDictionary:[recorder activeRecording]] forKey:@"recording"];
        } else {
            [res setObject:@"Could not start ffmpeg DVR recording." forKey:@"error"];
        }
        return res;
    }

    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:NO], @"ok",
        [NSString stringWithFormat:@"Unknown Watch MCP operation: %@", op ?: @""], @"error",
        nil];
}

@end
