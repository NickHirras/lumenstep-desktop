// SPDX-License-Identifier: GPL-2.0-or-later
// Shared declarations for the LumenStep interface to ProjectCenter 0.7.
#import <AppKit/AppKit.h>
#import <ProjectCenter/PCProjectManager.h>
#import <ProjectCenter/PCProject.h>
#import <ProjectCenter/PCProjectWindow.h>
#import <ProjectCenter/PCProjectBrowser.h>
#import <ProjectCenter/PCProjectBuilder.h>
#import <ProjectCenter/PCProjectLauncher.h>
#import <ProjectCenter/PCProjectEditor.h>
#import <ProjectCenter/PCFileManager.h>
#import <ProjectCenter/PCDefines.h>
#import <LumenStep/LumenKit.h>
#import <LumenStep/LumenIcons.h>
#import <LumenStep/LumenLayout.h>
#import <LumenStep/LumenMotion.h>
#import <LumenStep/LumenBar.h>
#import <LumenStep/LumenTabStrip.h>
#import <LumenStep/LumenProgress.h>
#import <LumenStep/LumenTransition.h>
#import <LumenStep/LumenSelection.h>
#import <LumenStep/LumenRowList.h>
#import <LumenStep/LumenScroll.h>
#import <LumenStep/LumenForm.h>
#import <LumenStep/LumenLifetime.h>
#import <objc/runtime.h>

enum {
    Ink=0x242c39, Muted=0x697488, Faint=0x98a3b5, Blue=0x1272ce, Border=0xe2e7ee,
    Side=0xeef2f7, Selected=0xdceafd, SelectedText=0x175da4, Bar=0xf9fbfd,
    Red=0xcf3e4a, Amber=0xc77b12, Green=0x2c8f57
};

typedef enum {
    IconPlay, IconStop, IconBuild, IconPlus, IconMinus, IconPanel, IconInfo, IconSearch,
    IconClose, IconRight, IconDown, IconError, IconWarning, IconCheck, IconFolder,
    IconPrevious, IconNext, IconTrash, IconLibrary, IconNote
} IconName;

BOOL LPCWriteInterface(NSString *directory, NSString *name);
BOOL LPCCanOpenGorm(NSString *path);
void LPCOpenExternal(NSString *path);
void LPCDrawIcon(IconName name, CGFloat x, CGFloat y, CGFloat size, int color);
void LPCDrawIconColor(IconName name, CGFloat x, CGFloat y, CGFloat size, NSColor *ink);
// A small tile that identifies a file by its extension.
void LPCDrawFileTile(NSString *file, CGFloat x, CGFloat y, CGFloat size);

@interface LPCBarButton : LMBarButton {
    NSInteger customIcon;
}
- (void)setCustomIcon:(NSInteger)symbol;
- (NSInteger)customIcon;
@end

// Upstream keeps these values in instance variables without accessors.
id LPCGet(id object, const char *name);
void LPCSet(id object, const char *name, id value);
// Replaces a method and returns the implementation it had, inherited or not.
IMP LPCHook(Class target, SEL action, IMP replacement);
// Decodes complete UTF-8 sequences and leaves a split one in the buffer.
NSString *LPCTakeString(NSMutableData *buffer);

@interface LPCIssue : NSObject {
@public
    NSString *path, *message;
    NSInteger line, column;
    int level;      // 0 error, 1 warning, 2 note, 3 search result
}
+ (LPCIssue *)issueFromCompilerLine:(NSString *)line directory:(NSString *)directory;
@end

@interface LPCSymbol : NSObject {
@public
    NSString *name;
    NSRange range;
    NSInteger line;
    int kind;       // 0 type, 1 method, 2 function, 3 mark
}
+ (NSArray *)symbolsInString:(NSString *)text;
@end

@class LPCWorkspace, LPCTree, LPCStatusPill;

@interface LPCNavigator : NSView {
    LPCWorkspace *workspace;
    NSScrollView *scroll;
    LPCTree *list;
    LMBarField *filter;
    LPCBarButton *addButton, *removeButton;
    NSMutableArray *rows, *rowKeys;
    NSMutableSet *closed;
    NSInteger selected;
}
- (id)initWithFrame:(NSRect)frame workspace:(LPCWorkspace *)owner;
- (void)reload;
- (void)syncActiveFile;
- (void)applyColors;
- (void)focusFilter;
- (NSArray *)rows;
@end

@interface LPCTabs : NSView <LMTabStripDragDelegate> {
    LPCWorkspace *workspace;
    LMTabScrollView *tabScroll;
    LMTabDocumentView *docView;
    LMPillMark *mark;
    NSMutableArray *tabButtons;
    NSMutableArray *closeButtons;
    LMBarButton *plusButton;
    LMTabOverflowButton *allTabsButton;
    CGFloat stride, lastWidth;
    NSInteger hoveredIndex, dropIndex;
    NSUInteger lastTabCount;
    NSString *lastActivePath;
}
- (id)initWithFrame:(NSRect)frame workspace:(LPCWorkspace *)owner;
- (void)syncMarkAnimated:(BOOL)animated;
- (void)applyColors;
- (BOOL)cancelTabDrag;
@end

@interface LPCFindBar : NSView {
    LPCWorkspace *workspace;
    LMBarField *query, *replacement;
    NSTextField *count;
    LMBarButton *prevButton, *nextButton, *replaceButton, *replaceAllButton, *closeButton;
}
- (id)initWithFrame:(NSRect)frame workspace:(LPCWorkspace *)owner;
- (void)focus;
- (void)updateCount;
- (void)applyColors;
- (void)findNext:(id)sender;
- (void)findPrevious:(id)sender;
@end

@interface LPCResults : LMRowList {
    LPCWorkspace *workspace;
    NSArray *issues;
    NSMutableArray *rowKeys;
    NSInteger selected;
    NSString *placeholder, *listLabel;
}
- (id)initWithFrame:(NSRect)frame workspace:(LPCWorkspace *)owner
        placeholder:(NSString *)text label:(NSString *)name;
- (void)setIssues:(NSArray *)value;
@end

typedef enum { PanelIssues, PanelBuild, PanelOutput, PanelSearch, PanelCount } PanelTab;

@interface LPCPanel : NSView {
    LPCWorkspace *workspace;
    NSScrollView *pages[PanelCount];
    LPCResults *issueList, *searchList;
    LMBarButton *tabButtons[PanelCount], *clearButton, *closeButton;
    LMPillMark *tabMark;
    LMBarField *query;
    PanelTab tab;
    CGFloat dragStart, dragHeight;
}
- (id)initWithFrame:(NSRect)frame workspace:(LPCWorkspace *)owner;
- (void)showTab:(PanelTab)value;
- (void)showTab:(PanelTab)value animated:(BOOL)animated;
- (PanelTab)tab;
- (void)refresh;
- (void)applyColors;
- (void)focusSearch;
@end

@interface LPCGutter : NSView {
    NSTextView *text;
    NSString *path;
    NSMutableData *lineStarts;
    NSFont *normalFont;
    CGFloat zoom, zoomStart;
    LMTextAnchor zoomAnchor;
    NSPoint zoomOrigin;
}
- (id)initWithFrame:(NSRect)frame textView:(NSTextView *)view path:(NSString *)file;
- (NSInteger)lineForIndex:(NSUInteger)index;
- (void)invalidate;
- (CGFloat)zoom;
- (void)setZoom:(CGFloat)scale at:(NSPoint)point phase:(NSInteger)phase;
@end

typedef enum { PhaseIdle, PhaseBuilding, PhaseCleaning, PhaseRunning, PhaseDebugging } Phase;

@class LMPaneDivider;
@interface LPCWorkspace : NSView <LMFormDelegate, LMTransitionLayout, LMSplitButtonMenuProvider> {
    PCProject *project;
    PCProjectWindow *owner;
    NSView *host;
    LPCNavigator *navigator;
    LMPaneDivider *sidebarDivider;
    LMBarButton *sidebarButton;
    LMPanePreferences sidebarState, sidebarStart;
    CGFloat sidebarWidth, sidebarStartWidth, sidebarExtent;
    BOOL sidebarShown;
    BOOL sidebarDragging, sidebarTemporary;
    LPCTabs *tabs;
    NSView *findClip, *panelClip;
    LPCFindBar *findBar;
    LPCPanel *panel;
    LMDisclosure *findReveal, *panelReveal;
    NSMutableArray *files;          // open editor paths, in tab order
    NSMutableArray *issues;
    NSArray *matches, *symbols;
    NSView *preview;
    LMSplitButton *runButton;
    LPCBarButton *stopButton, *panelButton, *infoButton;
    LMBarButton *designButton, *searchButton;
    LPCStatusPill *statusPill;
    NSTextField *zoomLabel;
    LMProgress *activityProgress;
    NSString *status, *symbolName;
    NSMutableData *outBuffer, *errorBuffer, *runOutput, *runErrors;
    NSDate *started;
    Phase phase;
    LMActivity *activity;
    NSWindow *activityWindow;
    NSTask *debugTask;
    BOOL panelOpen, findOpen, runAfterBuild, runAfterStop, failed;
    CGFloat panelHeight;
    NSInteger compiled, compileTotal;
    NSRect symbolsRect;
}
+ (LPCWorkspace *)workspaceForProject:(PCProject *)project;
+ (LPCWorkspace *)current;
+ (void)installInWindow:(PCProjectWindow *)window project:(PCProject *)project;
- (id)initWithFrame:(NSRect)frame owner:(PCProjectWindow *)window project:(PCProject *)project;
- (PCProject *)project;
- (PCProject *)activeProject;
- (id<CodeEditor>)editor;
- (NSTextView *)textView;
- (NSArray *)files;
- (NSArray *)issues;
- (NSArray *)matches;
- (NSArray *)symbols;
- (Phase)phase;
- (BOOL)showActivityIfBusy;
- (void)debug:(id)sender;
- (void)restoreProject:(id)sender;
- (NSString *)activePath;
- (NSString *)designPath;
- (void)design:(id)sender;
- (NSInteger)errorCount;
- (NSInteger)warningCount;

- (void)openFile:(NSString *)path category:(NSString *)categoryPath;
- (void)openPath:(NSString *)path line:(NSInteger)line column:(NSInteger)column;
- (void)activatePath:(NSString *)path;
- (void)closePath:(NSString *)path;
- (void)moveFile:(NSString *)path toIndex:(NSUInteger)index;
- (void)selectSymbol:(LPCSymbol *)symbol;
- (void)showIssue:(LPCIssue *)issue;
- (void)searchFor:(NSString *)text;
- (void)restoreFiles;

- (void)setHostedView:(NSView *)view;
- (void)setStatus:(NSString *)text;
- (void)editorZoomChanged;
- (void)showPanelTab:(PanelTab)value;
- (void)setPanelHeight:(CGFloat)height;
- (CGFloat)panelHeight;
- (void)togglePanel:(id)sender;
- (void)toggleSidebar:(id)sender;
- (void)resetSidebar:(id)sender;
- (void)focusSidebar;
- (void)showFind:(id)sender;
- (void)hideFind:(id)sender;
- (void)openSearch:(id)sender;
- (void)openProjectSettings:(id)sender;
- (LPCFindBar *)findBar;
- (LPCPanel *)panel;
- (LPCNavigator *)navigator;
- (void)editorTextChanged;
- (void)selectionChanged;

- (void)build:(id)sender;
- (void)clean:(id)sender;
- (void)run:(id)sender;
- (void)stop:(id)sender;
- (void)buildStartedCleaning:(BOOL)cleaning;
- (void)buildData:(NSData *)data error:(BOOL)error;
- (void)buildFinished:(NSString *)message;
- (void)runStarted;
- (void)runData:(NSData *)data error:(BOOL)error;
- (void)runFinishedWithStatus:(int)code signalled:(BOOL)signalled;
- (void)appearanceChanged;
- (void)detach;
@end

@interface LPCWelcome : NSView {
    NSMutableArray *actions;
    BOOL hasGorm;
    NSArray *recents;
}
+ (void)show;
+ (void)hide;
- (void)reload;
+ (BOOL)openProjectAt:(NSString *)path;
+ (void)openSample;
@end

@interface LPCNewProject : NSView <LMFormDelegate> {
    LMForm *form;
    NSPopUpButton *kind;
}
+ (void)show;
+ (void)showVisual;
- (void)focusName;
- (void)updateTemplate:(id)sender;
+ (PCProject *)createNamed:(NSString *)name inFolder:(NSString *)folder type:(NSString *)type error:(NSString **)error;
@end

@interface LPCNewFile : NSView {
    LMBarField *name;
    NSTextField *error;
    NSButton *pair;
    PCProject *project;
    NSInteger type;
}
+ (void)showForProject:(PCProject *)project;
- (void)applyColors;
@end

// A fixed-size window for a panel that draws its own background.
NSWindow *LPCPanelWindow(NSView *view, NSString *title);
void LPCDrawCard(NSRect rect, BOOL selected);

@interface LPCCommands : NSObject
+ (LPCCommands *)shared;
- (void)install;
- (NSUndoManager *)undoManager;
- (NSString *)counterpart;
@end

void LPCActivityEnded(void);
void LPCStopFailed(void);
BOOL LPCCancelReview(NSWindow *window);
BOOL LPCReviewing(NSWindow *window);
PCProjectManager *LPCManager(void);
id LPCMenuController(void);
void LPCInstallEditorHooks(void);
void LPCInstallMenus(void);
void LPCInstallSafeProject(void);
void LPCInstallSafeEditor(void);
// The text of a file that upstream would show empty, or nil when upstream can read it.
NSString *LPCOlderText(NSString *path);
void LPCStartMCP(void);
void LPCStopMCP(void);
NSDictionary *LPCMCPGetContext(void);
NSDictionary *LPCMCPPerform(NSString *operation, NSDictionary *arguments);
// Softens the rules, wells and gray labels of an upstream panel.
void LPCPolish(NSView *view);
// A text color that follows later changes of the desktop appearance.
NSColor *LPCTextColor(int hex);
void LPCRecolorText(NSTextStorage *text);
void LPCRememberColors(void);
void LPCStyleEditor(NSTextView *view);
// GNUstep binds Escape to complete: in field editors.
static inline BOOL LPCIsCancel(SEL action) {
    return sel_isEqual(action,@selector(cancelOperation:)) || sel_isEqual(action,@selector(complete:));
}
LPCGutter *LPCGutterFor(NSTextView *view);
void LPCZoomEditor(NSTextView *view, NSInteger steps);
void LPCMarkEdited(NSTextView *view, NSRange range, NSString *replacement);
NSUInteger LPCIndentWidth(NSString *text);
