// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenBar.h"
#import "LumenIcons.h"
#import "LumenMotion.h"
#import "LumenProgress.h"
#import "LumenRowList.h"
#import "LumenScroll.h"

// A setup flow asks one question per page and keeps three places stable: what
// the page is about, the one decision, and the way forward and back. See
// "Setup flows" in docs/hig/workflows.md. Import LumenSetup.inc once per app.

// A flow follows the large text setting, 1 to 2, in its words, its rows and its
// buttons. A body of the app's own asks these for its fonts and line heights.
static inline CGFloat LMSetupTextScale(void) {
    return MAX(1.0, MIN(2.0, [[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]));
}
static inline NSFont *LMSetupFont(CGFloat size, BOOL bold) { return LMFont(size * LMSetupTextScale(), bold); }
static inline CGFloat LMSetupLine(CGFloat height) { return ceil(height * LMSetupTextScale()); }
// The height of a button or a field.
static inline CGFloat LMSetupControl(void) { return MAX(LMSpace8, LMSetupLine(LMTypeActionHeight) + LMSpace3); }
// The size a flow's window opens at, without its header: larger for large text, and never larger than the screen.
static inline NSSize LMSetupWindowSize(CGFloat header) {
    NSRect screen = [[NSScreen mainScreen] visibleFrame];
    CGFloat scale = LMSetupTextScale(), wide = LMLayoutSetupWidth, high = LMLayoutSetupHeight;
    if (scale > 1 && NSWidth(screen) > wide) wide = MIN(NSWidth(screen), ceil(wide * scale));
    if (scale > 1 && NSHeight(screen) > high + header) high = MIN(NSHeight(screen) - header, ceil(high * scale));
    return NSMakeSize(wide, high);
}

typedef enum {
    LMSetupTonePlain,        // A question or a statement.
    LMSetupToneConsequence,  // The last page before something is lost for good.
    LMSetupToneDone,         // The outcome.
    LMSetupToneStopped,      // The flow cannot continue. The page names the next step.
    LMSetupToneCommit        // The last page before a change that loses nothing but cannot be stopped part way.
} LMSetupTone;

typedef enum { LMSetupActionPrimary, LMSetupActionLeading, LMSetupActionSecondary } LMSetupAction;

// One choice. A long title or detail wraps. A disabled option gives its reason as the detail.
@interface LMOption : NSObject {
@public
    NSString *key, *title, *detail, *note, *terms;
    NSInteger icon;   // LMIcon, or -1 for none
    BOOL disabled;
    NSImage *image;   // Optional picture on a grid tile or in place of a list icon.
}
+ (instancetype)optionWithKey:(NSString *)key title:(NSString *)title detail:(NSString *)detail;
@end

// A radio group drawn as rows: one Tab stop, arrows select, and the mark shows
// the choice without color. Compact rows suit long lists inside LMOptionPicker.
@interface LMOptionList : LMRowList {
    NSArray *options;
    NSMutableArray *rowRects;
    NSString *listName;
    id target;
    SEL changed, activated;
    BOOL compact;
    NSUInteger candidate;
    LMSpring bloom;
    NSTimeInterval bloomRequested;
    CGFloat measuredWidth;
}
- (void)setName:(NSString *)name;
- (void)setCompact:(BOOL)flag;
- (void)setOptions:(NSArray *)list selected:(NSString *)key;
- (NSArray *)options;
- (LMOption *)selectedOption;
- (NSString *)selectedKey;
// changed follows every selection. activated follows a double click or Return.
- (void)setTarget:(id)receiver changed:(SEL)change activated:(SEL)activation;
// A highlighted row that typing in a search field offers, before it is chosen.
- (void)setCandidate:(NSUInteger)row;
- (NSUInteger)candidate;
// YES while the list has the keyboard and none of its rows does: it arrived
// with nothing chosen and no arrow has been pressed. The focus ring is then
// around the whole list, so no row looks chosen for the person.
- (BOOL)holdsFocusWithoutRow;
// The height every row needs at this width. A long title or detail wraps.
- (CGFloat)heightForWidth:(CGFloat)width;
// Sets that height. Call when the enclosing width changes.
- (CGFloat)fitWidth:(CGFloat)width;
- (NSRect)rectForKey:(NSString *)key;
// NO while the list is too narrow for icon tiles. The words take their room.
- (BOOL)showsIcons;
@end

// A radio group drawn as picture tiles, for a choice people make by eye. One
// Tab stop, arrows move across and down, and the chosen tile carries a check
// mark as well as its ring. A tile shows its option's image. With no image it
// shows the option's note in large type on a tonal plate, such as someone's
// initial. The title names the tile to a screen reader and is not drawn.
@interface LMOptionGrid : LMRowList {
    NSArray *options;
    NSMutableDictionary *thumbnails;
    NSString *gridName;
    id target;
    SEL changed, activated;
    NSUInteger columns;
    CGFloat tile, measuredWidth;
    LMSpring bloom;
    NSTimeInterval bloomRequested;
}
- (void)setName:(NSString *)name;
- (void)setOptions:(NSArray *)list selected:(NSString *)key;
- (NSArray *)options;
- (LMOption *)selectedOption;
- (NSString *)selectedKey;
// changed follows every selection. activated follows a double click or Return.
- (void)setTarget:(id)receiver changed:(SEL)change activated:(SEL)activation;
// The height every tile needs at this width. Tiles shrink before a row drops below five.
- (CGFloat)heightForWidth:(CGFloat)width;
// Sets that height. Call when the enclosing width changes.
- (CGFloat)fitWidth:(CGFloat)width;
- (NSUInteger)columns;
@end

// A search field over a scrolling option list. Typing filters and highlights
// the best match. Return chooses the highlight before the page can continue.
@interface LMOptionPicker : NSView {
    NSTextField *search, *prompt, *empty;
    LMScrollView *scroll;
    LMOptionList *list;
    NSArray *all;
    NSString *chosen, *hint, *missing;
    LMOption *picked;
    id target, source;
    SEL changed, asked;
    BOOL searchable;
}
- (id)initWithFrame:(NSRect)frame name:(NSString *)name searchable:(BOOL)flag compact:(BOOL)compact;
- (LMOptionList *)list;
- (NSTextField *)searchField;
- (void)setPlaceholder:(NSString *)prompt empty:(NSString *)none;
- (void)setOptions:(NSArray *)options selected:(NSString *)key;
// For a set too large to list, such as every town. The source answers each
// search with the options to show, best first, through a method of the form
// - (NSArray *)optionsFor:(NSString *)typed. It decides what to suggest
// before anything is typed and how many matches are worth listing. hint is
// shown in the list's place while nothing is typed and nothing is suggested.
- (void)setSource:(id)provider options:(SEL)optionsForSearch hint:(NSString *)text;
// Ask the source again, after something its answers go by has changed.
- (void)reload;
// Choose an option from outside, whether or not the list shows it now.
- (void)choose:(LMOption *)option;
- (void)setTarget:(id)receiver changed:(SEL)change;
- (NSString *)selectedKey;
- (LMOption *)selectedOption;
// The height at which every option shows, so a line about the choice can sit
// under a short list. A searchable picker fills the room it is given, because
// its list changes while typing.
- (CGFloat)restingHeightForWidth:(CGFloat)width;
// The search field and enough rows to choose from. The rest scrolls.
- (CGFloat)leastHeightForWidth:(CGFloat)width;
// YES when Return chose the highlighted match instead of leaving the page.
- (BOOL)lumenSetupConsumeReturn;
// Move the highlight a row from the search field, as its arrows do. A host
// that sees key events before the field calls this for Up and Down, because
// a field's editor keeps those keys to itself. NO when nothing is listed.
- (BOOL)moveCandidateDown:(BOOL)down;
// The same for a setup flow, which asks its page's body: YES when the search
// field has the keyboard and the highlight moved.
- (BOOL)lumenSetupMoveCandidateDown:(BOOL)down;
@end

// The page's symbol on a tonal shape. Shape and symbol morph between pages.
@interface LMSetupEmblem : NSView {
    NSInteger fromShape, toShape, fromIcon, toIcon;
    unsigned fromFill, toFill, fromInk, toInk;
    LMSetupTone tone;
    LMSpring morph, fade;
    double fromAngle, toAngle;
    NSTimeInterval requested;
    BOOL ready;
}
- (void)setShape:(NSInteger)shape icon:(NSInteger)icon tone:(LMSetupTone)value animated:(BOOL)animated;
@end

// One page. The flow shows a title, a short explanation and at most one body.
@interface LMSetupPage : NSObject {
@public
    NSString *identifier, *title, *message;
    NSView *body;     // The one decision, or nil for a statement.
    NSView *focus;    // First responder on arrival. Defaults to the safe action.
    NSInteger shape;  // 0-6, the loading indicator's shape family.
    NSInteger icon;   // LMIcon
    LMSetupTone tone;
    // Action labels. nil hides the button. Primary is the way forward and
    // leading the way back on every page. On a consequence or commit page
    // primary is the act the page confirms and leading is the safe default
    // that holds focus, Return and Escape. Only a consequence page, which
    // confirms a loss, paints the act as a destructive confirm.
    NSString *primary, *leading, *secondary;
}
+ (instancetype)pageWithIdentifier:(NSString *)identifier title:(NSString *)title
                           message:(NSString *)message;
@end

@class LMSetupFlow;
@protocol LMSetupFlowDelegate <NSObject>
- (void)setupFlow:(LMSetupFlow *)flow perform:(LMSetupAction)action;
@optional
- (void)setupFlowDidSettle:(LMSetupFlow *)flow;
@end

// An element that continues from one page into the next, such as the chosen
// item becoming the subject of a confirmation. Progress runs from 0 to 1 and
// can overshoot slightly.
@protocol LMSetupCarried
- (void)setCarryProgress:(CGFloat)progress;
@end

@class LMSetupSheet, LMSetupVeil;
@interface LMSetupFlow : NSView {
@public
    id<LMSetupFlowDelegate> delegate;
    LMSetupEmblem *emblem;
    NSView *stage;
    LMSetupVeil *veil;
    LMSetupSheet *current, *outgoing;
    LMSetupPage *page;
    LMBarButton *primaryButton, *leadingButton, *secondaryButton;
    LMSpring fade, travel, carry;
    NSTimer *clock;
    NSView *carried;
    NSRect carryFrom, carryTo, followed;
    int phase, direction;
    NSTimer *armTimer;
    BOOL busy, layingOut, armed, arriving;
}
- (id)initWithFrame:(NSRect)frame delegate:(id<LMSetupFlowDelegate>)owner;
- (void)present:(LMSetupPage *)next forward:(BOOL)forward animated:(BOOL)animated;
- (LMSetupPage *)page;
- (LMBarButton *)buttonFor:(LMSetupAction)action;
// Refresh labels after changing the current page's action titles.
- (void)refreshActions;
// A short check is running. Actions stay in place and stop responding.
- (void)setBusy:(BOOL)flag;
- (BOOL)isBusy;
// Where the body of a page will rest, in the flow's coordinates.
- (NSRect)bodyFrameForPage:(LMSetupPage *)target;
// Call before present:. The view flies from one rectangle to the other, both
// in the flow's coordinates, and is removed when the page settles.
- (void)carry:(NSView *)view from:(NSRect)start to:(NSRect)end;
- (BOOL)isMoving;
- (void)settle;
@end

// Page bodies. A page shows one of these, or a view of the app's own.
//
// A body says how low it can be and still do its job through
// - (CGFloat)lumenSetupLeastHeightForWidth:(CGFloat)width. Large text or a
// small window can leave less. The whole page then scrolls above the actions,
// which stay where they are, and follows the keyboard. A body that does not
// answer is given three rows of a list.
//
// In one column the page's symbol stays while the body has three rows of a
// list. A body that needs more to do its job, such as a text to read, says so
// through - (CGFloat)lumenSetupNeededHeightForWidth:(CGFloat)width, and the
// symbol gives way before the body gets less.

typedef enum { LMSetupRoleInk, LMSetupRoleMuted, LMSetupRoleAttention } LMSetupRole;

// A page body that lays itself out and follows the appearance.
@interface LMSetupPane : NSView {
    NSMutableArray *labels, *roles;
}
- (NSTextField *)label:(NSString *)text font:(NSFont *)font role:(LMSetupRole)role;
- (void)setRole:(LMSetupRole)role forLabel:(NSTextField *)label;
- (CGFloat)place:(NSTextField *)label x:(CGFloat)x y:(CGFloat)y width:(CGFloat)width minimum:(CGFloat)line;
// The height a pane of fixed content needs at a width. A page scrolls before
// a pane gets less than this.
- (CGFloat)heightForWidth:(CGFloat)width;
- (CGFloat)lumenSetupLeastHeightForWidth:(CGFloat)width;
- (void)arrange;
// Call after changing words that can need more room than the pane has.
- (void)fitPage;
@end

// A short wait with its reason beside it.
@interface LMSetupWaiting : LMSetupPane {
    LMLoadingIndicator *indicator;
    NSTextField *reason;
}
- (void)setReason:(NSString *)text working:(BOOL)working;
@end

// A list to choose from, a line under it for what the choice means or what is
// missing, and room for one extra control. The line's space is always kept, so
// showing it never moves the list.
@interface LMSetupChooser : LMSetupPane {
    LMOptionPicker *picker;
    LMSetupWaiting *waiting;
    NSTextField *caption;
    LMSetupPane *extra;
}
- (id)initWithName:(NSString *)name searchable:(BOOL)searchable compact:(BOOL)compact;
- (LMOptionPicker *)picker;
- (void)setOptions:(NSArray *)options selected:(NSString *)key;
- (void)setCaption:(NSString *)text attention:(BOOL)attention;
- (void)setExtra:(LMSetupPane *)view;
- (void)setWaiting:(NSString *)reason;
- (BOOL)lumenSetupConsumeReturn;
- (BOOL)lumenSetupMoveCandidateDown:(BOOL)down;
@end

// Pictures to choose from, one or two quiet actions under them for a picture
// of the person's own, such as choosing a file or taking a photo, and a line
// for what just happened. The actions share a row while both fit and stack
// when they do not. The grid scrolls only when it cannot fit, and the line's
// space is always kept.
@interface LMSetupGallery : LMSetupPane {
    LMScrollView *scroll;
    LMOptionGrid *grid;
    LMBarButton *action, *second;
    NSTextField *caption;
}
- (id)initWithName:(NSString *)name;
- (LMOptionGrid *)grid;
- (void)setOptions:(NSArray *)options selected:(NSString *)key;
- (LMBarButton *)setAction:(NSString *)title target:(id)target selector:(SEL)selector;
// The action after the first. A nil title takes it away again.
- (LMBarButton *)setSecondAction:(NSString *)title target:(id)target selector:(SEL)selector;
- (void)setCaption:(NSString *)text attention:(BOOL)attention;
@end

// Something to read in full before answering, such as exactly what would be
// sent: plain text that scrolls in place, with the choice under it and one
// short line for what is happening, such as Sending…. The text can be selected
// and copied, never edited. It asks the page for eight lines of the text, and
// on a page too short for four the choice takes compact rows.
@interface LMSetupDocument : LMSetupPane {
    LMScrollView *scroll;
    NSTextView *reader;
    LMOptionList *list;
    NSTextField *caption;
}
- (id)initWithName:(NSString *)name text:(NSString *)body;
- (void)setText:(NSString *)body;
- (NSString *)text;
- (LMOptionList *)list;
- (void)setOptions:(NSArray *)options selected:(NSString *)key;
- (void)setCaption:(NSString *)text attention:(BOOL)attention;
- (CGFloat)lumenSetupNeededHeightForWidth:(CGFloat)width;
@end

// A statement: one or two paragraphs, and a line for something that just happened.
@interface LMSetupNote : LMSetupPane {
    NSTextField *heading, *text, *status;
    LMBarButton *action;
    LMSetupWaiting *waiting;
}
- (id)initWithHeading:(NSString *)title text:(NSString *)body;
// New words, when what the page reports has changed while it is shown.
- (void)setHeading:(NSString *)title text:(NSString *)body;
- (void)setStatus:(NSString *)message attention:(BOOL)attention;
// One quiet action under the text, such as saving the details.
- (LMBarButton *)setAction:(NSString *)title target:(id)target selector:(SEL)selector;
- (void)setWaiting:(NSString *)reason;
@end
