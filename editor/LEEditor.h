// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "LESession.h"
#import "LETools.h"
#import "LEMarkdown.h"
#import "LETable.h"
#import "../kit/LumenKit.h"
#import "../kit/LumenUtility.h"
#import "../kit/LumenBar.h"
#import "../kit/LumenForm.h"
#import "../kit/LumenFormats.h"
#define F(...) [NSString stringWithFormat:__VA_ARGS__]
#define List(...) [NSArray arrayWithObjects:__VA_ARGS__, nil]
#import "../kit/LumenVersions.h"
#import "../kit/LumenComparison.h"
#import "../kit/LumenTransition.h"
#import "../kit/LumenProgress.h"
#import "../kit/LumenTabStrip.h"
#import "../kit/LumenPrint.h"
#import "../kit/LumenLoad.h"
enum { LETabTools = 2*LMSizeTarget + LMSpace3 + 2*LMSpace1 };
typedef enum {
    LEIconNone = 0,
    LEIconClose,
    LEIconPlus,
    LEIconChevronDown,
    LEIconUp,
    LEIconDown,
    LEIconDisclosure,
    LEIconEllipsis
} LEButtonIcon;
@class LEEditor;
@interface LEBarButton : LMBarButton {
  @public
    LEButtonIcon icon;
    LEBarButton *segmentPeer;
    BOOL modeSegment, trailingChevron, compactIcon;
}
- (void)acknowledge;
- (CGFloat)currentPress;
- (CGFloat)currentWash;
@end
@interface LEBarMark : LMBarMark {
  @public
    BOOL tabStyle;
    CGFloat trackWidth;
}
@end
@interface LEWindow : LMDocumentWindow
@end
@interface LEPanel : NSView <LMTabStripDragDelegate> {
  @public
    LEEditor *owner;
    NSMutableDictionary *buttons;
    NSMutableArray *order;
    LMTabScrollView *tabScroll;
    LMTabDocumentView *tabDoc;
    NSMutableArray *tabButtons;
    NSMutableArray *tabCloseButtons;
    LMBarButton *tabAddBtn;
    LMTabOverflowButton *allTabsBtn;
    LMBarMark *mark;
    LMSegmentMark segmentMark;
    NSRect caption, active, segmentTrack, segmentTarget;
    CGFloat lastWidth, tabStride;
    NSInteger tabHovered, tabDrop;
    NSUInteger lastTabCount;
    LETab *lastActiveTab;
    BOOL markPresented;
    NSString *info;
    NSUInteger activeIndex;
}
- (BOOL)isRTL;
- (BOOL)cancelTabDrag;
- (CGFloat)pinnedStripTrailingWidthForCount:(NSUInteger)count;
- (void)syncTabFadeSurface;
- (void)arrange;
- (void)acknowledge:(NSString *)key;
- (void)invoke:(LMBarButton *)button;
@end
typedef struct {
    NSUInteger character;
    NSPoint displacement;
} LEZoomAnchor;

@interface LEText : NSTextView {
  @public
    LEEditor *owner;
    BOOL pinching;
    CGFloat pinchZoom;
    NSPoint pinchScroll;
    LEZoomAnchor pinchAnchor;
}
- (NSRect)lineRectAt:(NSUInteger)character; // page-relative, in view coordinates
- (BOOL)selectionIsMatch;
- (unsigned)matchFill:(NSRange)range;
@end
@interface LEEditor : NSObject <LMTransitionLayout, LMPrintSheetDelegate> {
  @public
    LEEditor *root, *front;
    NSMutableArray *windows;
    NSString *windowID;
    LMVersions *versions;
    LMComparison *comparison;
    NSResponder *returnFocus;
    NSArray *reviewed;
    NSUInteger comparedRevision;
    LMDisclosure *reveal, *toolbarReveal;
    LMRevealView *findClip, *toolbarClip;
    LMLoadingIndicator *searchProgress;
    LESession *session;
    NSMutableArray *tabs;
    LETab *tab;
    LETab *placeholder; // Not retained: the empty tab of a window whose document is still being read.
    NSWindow *window;
    LEPanel *surface, *strip, *status, *gutter, *find, *toolbar;
    LEMarkdown *markdown;
    NSScrollView *scroll;
    NSScroller *overview;
    LEText *text;
    NSTextField *query, *replacement, *jump;
    LMPalette palette;
    BOOL replacing, closing, lastReplacing, lastJumping;
    BOOL inResize, suppressMotion, searchPending, showSearchProgress;
    NSDictionary *closingRevisions;
    NSArray *closingTabs;
    NSDictionary *contested;
    NSString *recoveryError, *historyError;
    BOOL detached, jumping, loading, showFind, quitting, pending, busy, saving;
    BOOL discardTerminates, discardRecovery;
    NSUInteger pageLength, flags, revision, searchGeneration;
    NSString *notice, *mode, *pageText;
    NSMenu *recent;
    NSTimeInterval recentReloadTime;
    NSOperationQueue *queue, *writer;
    NSUInteger writeGeneration;
    NSTimeInterval recoveryTried; // when a draft was last written or refused
    BOOL writing;
    NSString *zeroQuery;
    NSUInteger zeroRevision, zeroLocation, zeroFlags;
    // Find results on the page starting at matchBase, as absolute NSRanges.
    NSData *matches;
    NSUInteger matchBase;
}
- (BOOL)offersFormatting;
- (BOOL)showsMarkdownControls;
- (NSRange)documentRange:(NSRange)range;
// Formatted checkboxes, as source ranges on the page. The selected ones are
// those of its lines, or the nearest one on the caret's line.
- (NSArray *)selectedCheckboxes;
- (void)toggleCheckboxes:(NSArray *)boxes;
- (void)layout;
- (void)updateChrome;
- (NSString *)titleForTab:(LETab *)item;
- (void)moveTab:(LETab *)item to:(NSUInteger)index;
- (void)activate:(LETab *)next;
- (void)zoom:(CGFloat)percent at:(NSPoint)point;
- (void)zoom:(CGFloat)percent keeping:(LEZoomAnchor)anchor;
- (LEZoomAnchor)zoomAnchorAt:(NSPoint)point;
- (void)browse:(NSUInteger)offset;
- (void)page:(NSInteger)direction;
- (void)focusLost;
- (void)showSelection;
- (void)refresh;
- (void)theme:(id)sender;
- (void)message:(NSString *)value;
- (void)clearSearchActivity;
- (void)build;
- (void)modified;
- (BOOL)autocorrectBefore:(NSUInteger)offset inserted:(NSString *)insert;
- (void)scheduleSave:(LETab *)target;
@end
@interface LEEditor (Navigation)
- (BOOL)navigateBars:(NSEvent *)event;
@end
@interface LEEditor (Workspace)
- (LEEditor *)anotherWindow;
- (void)retireWindow;
- (void)restoreWindows:(NSArray *)items active:(NSUInteger)index;
- (void)openWindowFor:(LETab *)item beside:(BOOL)beside;
- (NSArray *)allTabs;
- (void)refreshPeers:(LEDocument *)document;
@end
@interface LEEditor (Versions)
- (void)showHistory;
- (void)endHistory;
- (void)comparisonCommand:(NSString *)command version:(NSString *)identifier;
- (BOOL)preserveWorkingCopy:(NSString *)reason;
- (NSString *)prepareSave:(LETab *)item file:(NSString *)file chosen:(BOOL)chosen
                automatic:(BOOL)automatic error:(NSString **)error;
@end
@interface LEEditor (Commands)
- (BOOL)autoSave:(LETab *)item;
- (void)requestClose:(NSArray *)targets;
- (void)closeWindow;
- (void)closeTab;
- (BOOL)spell;
- (void)command:(NSString *)name;
- (void)action:(id)item;
- (void)open:(NSString *)path;
- (void)open:(NSString *)path encoding:(NSString *)name;
- (NSMenu *)context;
- (NSMenu *)options:(NSString *)name;
- (void)menus;
- (void)recordFileActivity:(NSString *)path;
- (void)updateMatchCount:(id)sender;
- (void)search:(NSString *)name;
- (void)start;
- (void)keyboardMoved:(NSNotification *)note;
- (void)printDocument;
- (BOOL)save:(LETab *)target as:(BOOL)saveAs;
// Save, asked for by the person. A file that another app changed or removed
// meanwhile leads to the question of what to keep.
- (BOOL)savePressed:(LETab *)target;
- (BOOL)checkpoint;
- (void)enqueueCheckpoint;
- (void)checkDisk;
@end
NSArray *LEZooms(void);
CGFloat LEStep(CGFloat zoom, NSInteger direction);
