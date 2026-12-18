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
// A small tile that identifies a file by its extension.
void LPCDrawFileTile(NSString *file, CGFloat x, CGFloat y, CGFloat size);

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

@class LPCWorkspace;

@interface LPCNavigator : NSView {
    LPCWorkspace *workspace;
    NSScrollView *scroll;
    NSView *list;
    NSTextField *filter;
    NSMutableArray *rows;
    NSMutableSet *closed;
    NSInteger selected;
}
- (id)initWithFrame:(NSRect)frame workspace:(LPCWorkspace *)owner;
- (void)reload;
- (void)applyColors;
- (void)focusFilter;
- (NSArray *)rows;
@end

@interface LPCTabs : NSView {
    LPCWorkspace *workspace;
    NSInteger pressed, hover;
    NSTrackingRectTag tracking;
}
- (id)initWithFrame:(NSRect)frame workspace:(LPCWorkspace *)owner;
@end

@interface LPCFindBar : NSView {
    LPCWorkspace *workspace;
    NSTextField *query, *replacement, *count;
}
- (id)initWithFrame:(NSRect)frame workspace:(LPCWorkspace *)owner;
- (void)focus;
- (void)updateCount;
- (void)findNext:(id)sender;
- (void)findPrevious:(id)sender;
@end

@interface LPCResults : NSView {
    LPCWorkspace *workspace;
    NSArray *issues;
    NSInteger selected;
    NSString *placeholder;
}
- (id)initWithFrame:(NSRect)frame workspace:(LPCWorkspace *)owner placeholder:(NSString *)text;
- (void)setIssues:(NSArray *)value;
@end

typedef enum { PanelIssues, PanelBuild, PanelOutput, PanelSearch, PanelCount } PanelTab;

@interface LPCPanel : NSView {
    LPCWorkspace *workspace;
    NSScrollView *pages[PanelCount];
    LPCResults *issueList, *searchList;
    NSTextField *query;
    PanelTab tab;
    CGFloat dragStart, dragHeight;
}
- (id)initWithFrame:(NSRect)frame workspace:(LPCWorkspace *)owner;
- (void)showTab:(PanelTab)value;
- (PanelTab)tab;
- (void)refresh;
- (void)applyColors;
- (void)focusSearch;
@end

@interface LPCGutter : NSView {
    NSTextView *text;
    NSString *path;
    NSMutableData *lineStarts;
}
- (id)initWithFrame:(NSRect)frame textView:(NSTextView *)view path:(NSString *)file;
- (NSInteger)lineForIndex:(NSUInteger)index;
- (void)invalidate;
@end

typedef enum { PhaseIdle, PhaseBuilding, PhaseCleaning, PhaseRunning, PhaseDebugging } Phase;

@interface LPCWorkspace : NSView <LMFormDelegate> {
    PCProject *project;
    PCProjectWindow *owner;
    NSView *host;
    LPCNavigator *navigator;
    LPCTabs *tabs;
    LPCFindBar *findBar;
    LPCPanel *panel;
    NSMutableArray *files;          // open editor paths, in tab order
    NSMutableArray *issues;
    NSArray *matches, *symbols;
    NSView *preview;
    NSButton *designButton;
    NSString *status, *symbolName;
    NSMutableData *outBuffer, *errorBuffer, *runOutput, *runErrors;
    NSDate *started;
    Phase phase;
    LMActivity *activity;
    NSWindow *activityWindow;
    NSTask *debugTask;
    BOOL panelOpen, findOpen, runAfterBuild, runAfterStop, failed, sidebarHidden;
    CGFloat panelHeight;
    NSInteger compiled, compileTotal, pressedTool;
    NSRect toolRects[8];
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
- (void)selectSymbol:(LPCSymbol *)symbol;
- (void)showIssue:(LPCIssue *)issue;
- (void)searchFor:(NSString *)text;
- (void)restoreFiles;

- (void)setHostedView:(NSView *)view;
- (void)setStatus:(NSString *)text;
- (void)showPanelTab:(PanelTab)value;
- (void)setPanelHeight:(CGFloat)height;
- (CGFloat)panelHeight;
- (void)togglePanel:(id)sender;
- (void)toggleSidebar:(id)sender;
- (void)showFind:(id)sender;
- (void)hideFind:(id)sender;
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
    NSTextField *name, *error;
    NSButton *pair;
    PCProject *project;
    NSInteger type;
}
+ (void)showForProject:(PCProject *)project;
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
void LPCMarkEdited(NSTextView *view, NSRange range, NSString *replacement);
NSUInteger LPCIndentWidth(NSString *text);
