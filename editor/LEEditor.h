// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "LESession.h"
#import "LETools.h"
#import "LEMarkdown.h"
#import "../kit/LumenKit.h"
#import "../kit/LumenUtility.h"
#import "../kit/LumenBar.h"
#import "../kit/LumenForm.h"
#define F(...) [NSString stringWithFormat:__VA_ARGS__]
#define List(...) [NSArray arrayWithObjects:__VA_ARGS__, nil]
#import "../kit/LumenVersions.h"
#import "../kit/LumenComparison.h"
#import "../kit/LumenTransition.h"
#import "../kit/LumenProgress.h"
enum { LETabMinimum = 160, LETabTools = 2*LMSizeTarget + 3*LMSpace1 };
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
- (BOOL)isAnimating;
- (CGFloat)leftEdge;
- (CGFloat)rightEdge;
- (double)leftVelocity;
- (double)rightVelocity;
@end
// Analytical pixel-space spring disclosure that retains instantaneous
// position and velocity across mid-flight height changes (0 <-> 44 <-> 88).
@interface LESpringDisclosure : NSObject {
    id<LMTransitionLayout> owner;
    LMSpring spring;
    NSTimer *clock;
    CGFloat targetHeight;
    BOOL presented;
}
- (id)initWithLayoutDelegate:(id<LMTransitionLayout>)delegate;
- (void)setHeight:(CGFloat)destination animated:(BOOL)animated;
- (CGFloat)height;
- (CGFloat)destinationHeight;
- (double)velocity;
- (BOOL)isRunning;
- (void)settle;
- (void)invalidate;
@end
@interface LEWindow : LMDocumentWindow
@end
@interface LEPanel : NSView {
  @public
    LEEditor *owner;
    NSMutableDictionary *buttons;
    NSMutableArray *order;
    LEBarMark *mark;
    LMSegmentMark segmentMark;
    NSRect caption, active, segmentTrack, segmentTarget;
    CGFloat lastWidth;
    BOOL markPresented;
    NSString *info;
    NSUInteger activeIndex;
}
- (BOOL)isRTL;
- (BOOL)cancelTabDrag;
- (void)arrange;
- (void)acknowledge:(NSString *)key;
- (void)invoke:(LMBarButton *)button;
@end
@interface LEText : NSTextView {
  @public
    LEEditor *owner;
    CGFloat zoomSteps;
}
- (NSRect)lineRectAt:(NSUInteger)character; // page-relative, in view coordinates
- (BOOL)selectionIsMatch;
- (unsigned)matchFill:(NSRange)range;
@end
@interface LEEditor : NSObject <LMTransitionLayout> {
  @public
    LEEditor *root, *front;
    NSMutableArray *windows;
    NSString *windowID;
    LMVersions *versions;
    LMComparison *comparison;
    NSResponder *returnFocus;
    NSArray *reviewed;
    NSUInteger comparedRevision;
    LESpringDisclosure *reveal, *toolbarReveal;
    LMRevealView *findClip, *toolbarClip;
    LMProgress *searchProgress;
    LESession *session;
    NSMutableArray *tabs;
    LETab *tab;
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
    NSString *recoveryError, *historyError;
    BOOL detached, jumping, loading, showFind, quitting, pending, busy, saving;
    NSUInteger pageLength, flags, revision, firstTab, searchGeneration;
    NSString *notice, *mode, *pageText;
    NSMenu *recent;
    NSOperationQueue *queue, *writer;
    NSUInteger writeGeneration;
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
- (void)layout;
- (void)updateChrome;
- (NSString *)titleForTab:(LETab *)item;
- (void)moveTab:(LETab *)item to:(NSUInteger)index;
- (void)activate:(LETab *)next;
- (void)zoom:(NSInteger)percent at:(NSPoint)point;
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
- (NSString *)prepareSave:(LETab *)item file:(NSString *)file automatic:(BOOL)automatic error:(NSString **)error;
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
- (void)recents:(NSString *)path;
- (void)updateMatchCount:(id)sender;
- (void)search:(NSString *)name;
- (void)start;
- (BOOL)save:(LETab *)target as:(BOOL)saveAs;
- (BOOL)checkpoint;
@end
NSArray *LEZooms(void);
NSInteger LEStep(NSInteger zoom, NSInteger direction);
