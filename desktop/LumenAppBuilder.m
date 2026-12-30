// SPDX-License-Identifier: GPL-2.0-or-later
// LumenAppBuilder: VB-style conversational + visual personal app studio for ~/Apps/
#define _GNU_SOURCE
#import "../kit/LumenUtility.inc"
#import "../kit/LumenBar.inc"
#import "../kit/LumenSegments.inc"
#import "../kit/LumenForm.inc"
#import "../kit/LumenRowList.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenChoice.h"
#import "../kit/LumenMenu.h"
#import "../kit/LumenIcons.h"
#import "../kit/LumenProgress.inc"
#include "app-icons.h"
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

static NSString *bStr(id d, NSString *key) {
    if (![d isKindOfClass:[NSDictionary class]]) return @"";
    id v = [(NSDictionary *)d objectForKey:key];
    if ([v isKindOfClass:[NSString class]]) return (NSString *)v;
    if ([v respondsToSelector:@selector(stringValue)]) return [v stringValue];
    return @"";
}

static NSArray *bArr(id d, NSString *key) {
    if (![d isKindOfClass:[NSDictionary class]]) return [NSArray array];
    id v = [(NSDictionary *)d objectForKey:key];
    return [v isKindOfClass:[NSArray class]] ? (NSArray *)v : [NSArray array];
}

static BOOL bBool(id d, NSString *key) {
    if (![d isKindOfClass:[NSDictionary class]]) return NO;
    id v = [(NSDictionary *)d objectForKey:key];
    return [v respondsToSelector:@selector(boolValue)] ? [v boolValue] : NO;
}

static NSString *bDesktopDir(void) {
    NSArray *cands = [NSArray arrayWithObjects:
        @"/desktop",
        @"/usr/lib/lumenstep/desktop",
        [[[NSFileManager defaultManager] currentDirectoryPath] stringByAppendingPathComponent:@"desktop"],
        nil];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *dir in cands) {
        if ([fm fileExistsAtPath:[dir stringByAppendingPathComponent:@"app_builder_backend.py"]])
            return dir;
    }
    return @"/usr/lib/lumenstep/desktop";
}

static NSDictionary *bCallBackend(NSDictionary *request) {
    NSData *payload = [NSJSONSerialization dataWithJSONObject:request options:0 error:NULL];
    if (!payload) return [NSDictionary dictionaryWithObject:@"Invalid request" forKey:@"error"];
    NSString *script = [bDesktopDir() stringByAppendingPathComponent:@"app_builder_backend.py"];
    NSTask *task = [[[NSTask alloc] init] autorelease];
    [task setLaunchPath:@"/usr/bin/python3"];
    [task setArguments:[NSArray arrayWithObjects:@"-B", script, nil]];
    NSPipe *inPipe = [NSPipe pipe];
    NSPipe *outPipe = [NSPipe pipe];
    [task setStandardInput:inPipe];
    [task setStandardOutput:outPipe];
    [task launch];
    [[inPipe fileHandleForWriting] writeData:payload];
    [[inPipe fileHandleForWriting] closeFile];
    NSData *outData = [[outPipe fileHandleForReading] readDataToEndOfFile];
    [task waitUntilExit];
    id parsed = [NSJSONSerialization JSONObjectWithData:outData options:0 error:NULL];
    return [parsed isKindOfClass:[NSDictionary class]]
        ? (NSDictionary *)parsed
        : [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok", @"Backend failed", @"error", nil];
}

static LMBarButton *bMakeButton(NSString *label, NSString *tip, id target, SEL action, NSRect frame) {
    LMBarButton *btn = [[[LMBarButton alloc] initWithFrame:frame] autorelease];
    [btn configure:label ?: @"" label:label ?: @"" selected:NO palette:LMPaletteCurrent()];
    [btn setTarget:target];
    [btn setAction:action];
    if ([tip length]) [btn setToolTip:tip];
    return btn;
}

@interface LMBuilderFlipped : NSView
@end
@implementation LMBuilderFlipped
- (BOOL)isFlipped { return YES; }
@end

@interface LMBuilderList : LMRowList {
    NSArray *rows;
    NSString *selectedKey;
    NSString *listTitle;
    id owner;
    SEL selectSel;
}
@property (nonatomic, assign) id owner;
@property (nonatomic, assign) SEL selectSel;
@property (nonatomic, copy) NSString *listTitle;
- (void)setRows:(NSArray *)newRows selected:(NSString *)sel;
@end
@implementation LMBuilderList
@synthesize owner, selectSel, listTitle;
- (BOOL)isFlipped { return YES; }
- (void)dealloc { [rows release]; [selectedKey release]; [listTitle release]; [super dealloc]; }
- (void)setRows:(NSArray *)newRows selected:(NSString *)sel {
    [rows release]; rows = [(newRows ?: [NSArray array]) copy];
    [selectedKey release]; selectedKey = [(sel ?: @"") copy];
    NSMutableArray *keys = [NSMutableArray array];
    for (NSDictionary *r in rows) [keys addObject:bStr(r, @"key")];
    [self publishRows:keys selected:[selectedKey length] ? selectedKey : nil];
    [self setNeedsDisplay:YES];
}
- (NSString *)accessibilityLabel { return listTitle ?: @"Items"; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [rows count]) return @"";
    NSDictionary *r = [rows objectAtIndex:i];
    return [NSString stringWithFormat:@"%@ %@", bStr(r, @"title"), bStr(r, @"detail")];
}
- (NSRect)rectForRow:(NSUInteger)i { return NSMakeRect(0, (CGFloat)i * 44.0, NSWidth([self bounds]), 42.0); }
- (BOOL)selectRow:(NSUInteger)i {
    if (i == NSNotFound || i >= [rows count]) return YES;
    NSDictionary *r = [rows objectAtIndex:i];
    NSString *k = bStr(r, @"key");
    [selectedKey release]; selectedKey = [k copy];
    [self publishRows:[rowSelection keys] selected:k];
    if (owner && selectSel) [owner performSelector:selectSel withObject:k];
    [self setNeedsDisplay:YES];
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i { return [self selectRow:i]; }
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    for (NSUInteger i = 0; i < [rows count]; i++) {
        NSRect r = [self rectForRow:i];
        [self drawSelectionForRow:i inRect:r];
        NSDictionary *row = [rows objectAtIndex:i];
        NSDictionary *ta = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(13, 500), NSFontAttributeName, LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
        NSDictionary *da = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(11, 400), NSFontAttributeName, LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
        [bStr(row, @"title") drawInRect:NSMakeRect(10, NSMinY(r) + 5, MAX(0, NSWidth(r) - 20), 17) withAttributes:ta];
        [bStr(row, @"detail") drawInRect:NSMakeRect(10, NSMinY(r) + 23, MAX(0, NSWidth(r) - 20), 15) withAttributes:da];
    }
}
@end

@interface LMAppBuilderController : NSObject <NSApplicationDelegate, NSWindowDelegate, LMFormDelegate> {
    LMDocumentWindow *window;
    NSView *contentHost;
    LMBuilderList *appsList;
    LMBarButton *newAppBtn;
    LMSegments *modeSegments;
    LMBarButton *runBtn;
    LMBarButton *undoBtn;
    LMBarButton *redoBtn;
    LMBarButton *shareBtn;
    LMBarButton *filesBtn;
    NSTextField *statusLabel;

    // Build mode
    NSView *buildPane;
    NSTextView *chatView;
    NSTextView *promptView;
    LMBarButton *sendPromptBtn;
    NSTextField *agentStamp;
    LMChoice *authorChoice;
    LMLoadingIndicator *aiSpinner;

    // Inspector mode
    NSView *inspectorPane;
    LMBuilderList *outlineList;
    LMForm *propForm;
    LMChoice *roleChoice;
    LMChoice *iconChoice;
    NSButton *destructiveSwitch;
    LMBarButton *applyNodeBtn;

    // Code mode
    NSView *codePane;
    LMSegments *fileSegments;
    NSTextView *codeView;
    LMBarButton *saveCodeBtn;
    LMBuilderList *diagList;

    NSMutableArray *apps;
    NSArray *authorsCatalog;
    NSArray *templates;
    NSArray *icons;
    NSArray *outlineNodes;
    NSArray *diagnostics;
    NSMutableArray *undoStack;
    NSMutableArray *redoStack;
    NSMutableString *chatLog;
    NSString *currentAppPath;
    NSString *currentManifestText;
    NSString *currentAppPy;
    NSString *selectedNodeID;
    NSString *authorLabel;
    NSString *pendingBundlePath;
    NSDictionary *pendingFixError;
    NSString *initialArgPath;
    NSString *initialErrorPath;
    NSString *lastSentPrompt;
    NSString *aiProgressPath;
    NSTimer *aiProgressTimer;
    NSInteger activeMode;
    NSInteger activeCodeFile;
    BOOL buildingPrompt;
}
- (id)initWithOpenPath:(NSString *)path fixError:(NSString *)errPath;
- (void)syncActionButtons;
- (void)pollAIProgress:(NSTimer *)timer;
- (void)applyLoadedAppResult:(NSDictionary *)res;
- (void)finishStartupLoad:(NSDictionary *)bundle;
- (void)finishAITurn:(NSDictionary *)res;
- (void)loadAppAtPath:(NSString *)path;
- (void)syncInspectorOutline;
- (void)populateInspectorForNodeID:(NSString *)nid;
- (void)syncCodeView;
- (void)updateDiagnosticsFromValidation:(NSDictionary *)validation;
- (void)layoutAll;
- (void)presentBundleReview:(NSString *)bundlePath;
@end

@implementation LMAppBuilderController

- (id)initWithOpenPath:(NSString *)path fixError:(NSString *)errPath {
    if ((self = [super init])) {
        apps = [NSMutableArray new];
        undoStack = [NSMutableArray new];
        redoStack = [NSMutableArray new];
        chatLog = [NSMutableString new];
        initialArgPath = [path copy];
        initialErrorPath = [errPath copy];
        selectedNodeID = [@"" copy];
        authorLabel = [@"" copy];
    }
    return self;
}

- (void)dealloc {
    [apps release]; [authorsCatalog release]; [templates release]; [icons release]; [outlineNodes release];
    [diagnostics release]; [undoStack release]; [redoStack release]; [chatLog release];
    [currentAppPath release]; [currentManifestText release]; [currentAppPy release];
    [selectedNodeID release]; [authorLabel release]; [pendingBundlePath release];
    [pendingFixError release]; [initialArgPath release]; [initialErrorPath release]; [lastSentPrompt release];
    [super dealloc];
}

- (void)appendChat:(NSString *)speaker text:(NSString *)body {
    if ([chatLog length]) [chatLog appendString:@"\n\n"];
    [chatLog appendFormat:@"%@:\n%@", speaker, body ?: @""];
    [chatView setString:chatLog];
    [chatView setFont:LMFontWeight(14, 400)];
    [chatView setTextColor:LMRawColor(LMPaletteCurrent().ink)];
    [chatView scrollRangeToVisible:NSMakeRange([chatLog length], 0)];
}

- (void)pushUndoSnapshot {
    if (!currentManifestText || !currentAppPy) return;
    [undoStack addObject:[NSDictionary dictionaryWithObjectsAndKeys:
        currentManifestText, @"manifest_text",
        currentAppPy, @"app_py", nil]];
    if ([undoStack count] > 20) [undoStack removeObjectAtIndex:0];
    [redoStack removeAllObjects];
    [undoBtn setEnabled:YES];
    [redoBtn setEnabled:NO];
}

- (void)applyListResult:(NSDictionary *)res selectPath:(NSString *)selectPath loadResult:(NSDictionary *)loadRes {
    [apps setArray:bArr(res, @"apps")];
    [templates release]; templates = [bArr(res, @"templates") retain];
    [icons release]; icons = [bArr(res, @"icons") retain];
    [authorsCatalog release];
    authorsCatalog = [bArr(res, @"authors") retain];
    NSDictionary *author = [res objectForKey:@"author"];
    [authorLabel release];
    if ([authorsCatalog count] > 0) {
        [authorChoice removeAllItems];
        NSString *activeKey = bStr(author, @"key");
        NSInteger selIdx = 0;
        for (NSUInteger i = 0; i < [authorsCatalog count]; i++) {
            NSDictionary *a = [authorsCatalog objectAtIndex:i];
            NSString *lbl = bStr(a, @"label");
            if (![lbl length]) {
                lbl = [NSString stringWithFormat:@"%@ · %@", bStr(a, @"provider_name"), bStr(a, @"model_label")];
            }
            [authorChoice addItemWithTitle:lbl];
            if ([activeKey length] && [bStr(a, @"key") isEqualToString:activeKey]) {
                selIdx = (NSInteger)i;
            }
        }
        [authorChoice selectItemAtIndex:selIdx];
        [authorChoice setHidden:NO];
        NSDictionary *selAuthor = [authorsCatalog objectAtIndex:(NSUInteger)selIdx];
        authorLabel = [bStr(selAuthor, @"label") copy];
        if (![authorLabel length]) {
            [authorLabel release];
            authorLabel = [[NSString stringWithFormat:@"%@ · %@", bStr(author, @"provider_name"), bStr(author, @"model_label")] copy];
        }
        [agentStamp setStringValue:@"Model:"];
    } else if ([author isKindOfClass:[NSDictionary class]]) {
        [authorChoice setHidden:YES];
        authorLabel = [[NSString stringWithFormat:@"%@ · %@", bStr(author, @"provider_name"), bStr(author, @"model_label")] copy];
        [agentStamp setStringValue:authorLabel];
    } else {
        [authorChoice setHidden:YES];
        authorLabel = [@"" copy];
        [agentStamp setStringValue:@"Starters, Inspector and Code work offline. Connect an agent in System Settings → Actions & AI for AI edits."];
    }
    [self layoutAll];
    NSMutableArray *listRows = [NSMutableArray array];
    NSString *pick = selectPath ?: currentAppPath;
    for (NSDictionary *a in apps) {
        [listRows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            bStr(a, @"path"), @"key",
            bStr(a, @"name"), @"title",
            [bStr(a, @"origin") isEqualToString:@"imported"] ? @"Shared app" : @"My app", @"detail", nil]];
    }
    if (![pick length] && [apps count]) pick = bStr([apps objectAtIndex:0], @"path");
    [appsList setRows:listRows selected:pick];
    if (loadRes && [loadRes isKindOfClass:[NSDictionary class]]) {
        [self applyLoadedAppResult:loadRes];
    } else if ([pick length] && ![pick isEqualToString:currentAppPath]) {
        [self loadAppAtPath:pick];
    } else if (![currentAppPath length]) {
        [statusLabel setStringValue:@"Ready — describe a new app above or click New App…"];
    }
    [self syncActionButtons];
}

- (void)refreshAppsCatalogAndSelect:(NSString *)selectPath {
    NSDictionary *res = bCallBackend([NSDictionary dictionaryWithObject:@"list" forKey:@"op"]);
    [self applyListResult:res selectPath:selectPath loadResult:nil];
}

- (void)startupLoadThread:(id)unused {
    (void)unused;
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSDictionary *listRes = bCallBackend([NSDictionary dictionaryWithObject:@"list" forKey:@"op"]);
    NSString *pick = nil;
    if (initialArgPath && ![[[initialArgPath pathExtension] lowercaseString] isEqualToString:@"lumenapp"]) {
        pick = initialArgPath;
    } else {
        NSArray *listApps = bArr(listRes, @"apps");
        if ([listApps count]) pick = bStr([listApps objectAtIndex:0], @"path");
    }
    NSDictionary *loadRes = nil;
    if ([pick length]) {
        loadRes = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
            @"load", @"op", pick, @"path", nil]);
    }
    NSMutableDictionary *bundle = [NSMutableDictionary dictionaryWithObject:listRes forKey:@"list"];
    if (pick) [bundle setObject:pick forKey:@"pick"];
    if (loadRes) [bundle setObject:loadRes forKey:@"load"];
    [self performSelectorOnMainThread:@selector(finishStartupLoad:) withObject:bundle waitUntilDone:NO];
    [pool drain];
}

- (void)finishStartupLoad:(NSDictionary *)bundle {
    NSDictionary *listRes = [bundle objectForKey:@"list"];
    NSString *pick = bStr(bundle, @"pick");
    NSDictionary *loadRes = [bundle objectForKey:@"load"];
    if (initialArgPath && [[[initialArgPath pathExtension] lowercaseString] isEqualToString:@"lumenapp"]) {
        [self applyListResult:listRes selectPath:nil loadResult:loadRes];
        [self presentBundleReview:initialArgPath];
    } else {
        [self applyListResult:listRes selectPath:pick loadResult:loadRes];
        if (initialErrorPath && [[NSFileManager defaultManager] fileExistsAtPath:initialErrorPath]) {
            NSData *ed = [NSData dataWithContentsOfFile:initialErrorPath];
            id err = ed ? [NSJSONSerialization JSONObjectWithData:ed options:0 error:NULL] : nil;
            if ([err isKindOfClass:[NSDictionary class]]) {
                pendingFixError = [err retain];
                if (![[[promptView textStorage] string] length]) {
                    [promptView setString:[NSString stringWithFormat:@"Fix the %@ error on line %ld: %@",
                        bStr(err, @"exc_type"), (long)[[err objectForKey:@"line"] integerValue], bStr(err, @"message")]];
                }
                [self appendChat:@"Runtime Problem" text:bStr(err, @"message")];
            }
        }
    }
}

- (void)applyLoadedAppResult:(NSDictionary *)res {
    if (!bBool(res, @"ok")) {
        [statusLabel setStringValue:bStr(res, @"error")];
        return;
    }
    BOOL firstLoad = ![currentAppPath length];
    [currentAppPath release]; currentAppPath = [bStr(res, @"path") copy];
    [currentManifestText release]; currentManifestText = [bStr(res, @"manifest_text") copy];
    [currentAppPy release]; currentAppPy = [bStr(res, @"app_py") copy];
    [outlineNodes release]; outlineNodes = [bArr(res, @"outline") retain];
    [undoStack removeAllObjects]; [redoStack removeAllObjects];
    [undoBtn setEnabled:NO]; [redoBtn setEnabled:NO];
    NSString *name = [currentAppPath lastPathComponent];
    [window setTitle:[NSString stringWithFormat:@"%@ — App Builder", name]];
    [self syncActionButtons];
    [self syncInspectorOutline];
    [self syncCodeView];
    [self updateDiagnosticsFromValidation:[res objectForKey:@"validation"]];
    [statusLabel setStringValue:[NSString stringWithFormat:@"Loaded %@", name]];
    if (firstLoad) {
        [self appendChat:@"Project Ready"
                    text:[NSString stringWithFormat:@"Loaded %@ (%lu controls). Describe a change below, edit properties in Inspector, inspect app.json/app.py in Code, or press Run (Ctrl+R).",
                        name, (unsigned long)[outlineNodes count]]];
    }
}

- (void)loadAppAtPath:(NSString *)path {
    if (![path length]) return;
    NSDictionary *res = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
        @"load", @"op", path, @"path", nil]);
    [self applyLoadedAppResult:res];
}

- (void)syncInspectorOutline {
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *n in outlineNodes) {
        NSInteger depth = (NSInteger)[[n objectForKey:@"depth"] integerValue];
        NSMutableString *pad = [NSMutableString string];
        for (NSInteger d = 0; d < depth; d++) [pad appendString:@"  "];
        [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            bStr(n, @"id"), @"key",
            [NSString stringWithFormat:@"%@%@", pad, bStr(n, @"label")], @"title",
            [NSString stringWithFormat:@"%@%@ · %@", pad, bStr(n, @"type"), bStr(n, @"id")], @"detail", nil]];
    }
    if (![selectedNodeID length] && [outlineNodes count]) {
        [selectedNodeID release];
        selectedNodeID = [bStr([outlineNodes objectAtIndex:0], @"id") copy];
    }
    [outlineList setRows:rows selected:selectedNodeID];
    [self populateInspectorForNodeID:selectedNodeID];
}

- (void)populateInspectorForNodeID:(NSString *)nid {
    NSDictionary *found = nil;
    for (NSDictionary *n in outlineNodes) {
        if ([bStr(n, @"id") isEqualToString:nid]) { found = n; break; }
    }
    if (!found) return;
    [[propForm fieldForKey:@"label"] setStringValue:bStr(found, @"label")];
    [[propForm fieldForKey:@"action"] setStringValue:bStr(found, @"action")];
    [[propForm fieldForKey:@"placeholder"] setStringValue:bStr(found, @"placeholder")];
    NSString *role = bStr(found, @"role");
    NSInteger ridx = [roleChoice indexOfItemWithTitle:[role length] ? role : @"tonal"];
    if (ridx != NSNotFound) [roleChoice selectItemAtIndex:ridx];
    NSString *ic = bStr(found, @"icon");
    NSInteger iidx = [iconChoice indexOfItemWithTitle:[ic length] ? ic : @"box"];
    if (iidx != NSNotFound) [iconChoice selectItemAtIndex:iidx];
    [destructiveSwitch setState:bBool(found, @"destructive") ? NSOnState : NSOffState];
}

- (void)syncCodeView {
    NSString *src = (activeCodeFile == 0) ? currentManifestText : currentAppPy;
    [codeView setString:src ?: @""];
}

- (void)updateDiagnosticsFromValidation:(NSDictionary *)validation {
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *err in bArr(validation, @"errors")) {
        [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            bStr(err, @"path"), @"key",
            bStr(err, @"error"), @"title",
            bStr(err, @"fix"), @"detail", nil]];
    }
    for (NSDictionary *warn in bArr(validation, @"warnings")) {
        [rows addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            bStr(warn, @"path"), @"key",
            bStr(warn, @"warning"), @"title",
            @"Warning", @"detail", nil]];
    }
    [diagnostics release]; diagnostics = [rows retain];
    [diagList setRows:rows selected:nil];
}

- (void)selectAppRow:(NSString *)path {
    [self loadAppAtPath:path];
}

- (void)selectOutlineRow:(NSString *)nid {
    [selectedNodeID release]; selectedNodeID = [nid copy];
    [self populateInspectorForNodeID:nid];
}

- (void)selectDiagnosticRow:(NSString *)diagKey {
    [modeSegments setSelectedIndex:2];
    activeMode = 2;
    if ([diagKey hasPrefix:@"app.py"]) activeCodeFile = 1;
    else activeCodeFile = 0;
    [fileSegments setSelectedIndex:activeCodeFile];
    [self syncCodeView];
    [self layoutAll];
}

- (void)modeChanged:(id)sender {
    activeMode = [modeSegments selectedIndex];
    [self layoutAll];
    NSView *start = activeMode == 2 ? (NSView *)codeView : activeMode == 1 ? (NSView *)outlineList : (NSView *)promptView;
    [window makeFirstResponder:[currentAppPath length] ? start : newAppBtn];
}

- (void)codeFileChanged:(id)sender {
    if (activeCodeFile == 0) { [currentManifestText release]; currentManifestText = [[[codeView textStorage] string] copy]; }
    else { [currentAppPy release]; currentAppPy = [[[codeView textStorage] string] copy]; }
    activeCodeFile = [fileSegments selectedIndex];
    [self syncCodeView];
}

- (void)runCurrentApp:(id)sender {
    if (![currentAppPath length]) return;
    NSDictionary *res = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
        @"run", @"op", currentAppPath, @"path", nil]);
    if (bBool(res, @"ok")) {
        NSString *mode = bStr(res, @"mode");
        [statusLabel setStringValue:[mode isEqualToString:@"reloaded"]
            ? [NSString stringWithFormat:@"Reloaded in %.0f ms", [[res objectForKey:@"reload_ms"] doubleValue]]
            : @"Running beside App Builder"];
    } else {
        [statusLabel setStringValue:bStr(res, @"error")];
    }
}

- (void)showNewAppSheet:(id)sender {
    LMFormSheet *sheet = [LMFormSheet presentFormIn:window
                                             header:LMSizeHeader
                                              title:@"New Personal App"
                                        explanation:@"Creates a live folder in ~/Apps/ using one of the built-in starters."
                                            confirm:@"Create App"
                                             target:self
                                             action:@selector(newAppSheetDone:)];
    [sheet addField:@"name" label:@"App Name" required:YES value:@"MyTracker" help:@"Letters, numbers and spaces." remedy:@"Enter a short app name."];
    NSMutableArray *tplLabels = [NSMutableArray array];
    for (NSDictionary *t in templates) [tplLabels addObject:bStr(t, @"title")];
    LMChoice *picker = [[[LMChoice alloc] initWithFrame:NSMakeRect(0, 0, 280, 32)] autorelease];
    [picker addItemsWithTitles:tplLabels];
    if ([tplLabels count]) [picker selectItemAtIndex:0];
    [sheet addControl:@"template" label:@"Starter" control:picker help:@"You can customize everything afterwards with AI, Inspector or Code."];
}

- (void)newAppSheetDone:(LMFormSheet *)sheet {
    if (![sheet confirmed]) return;
    NSString *nm = [sheet stringForKey:@"name"];
    LMChoice *picker = (LMChoice *)[sheet controlForKey:@"template"];
    NSInteger idx = [picker isKindOfClass:[LMChoice class]] ? [picker indexOfSelectedItem] : 0;
    NSString *tid = (idx >= 0 && idx < (NSInteger)[templates count]) ? bStr([templates objectAtIndex:(NSUInteger)idx], @"id") : @"tracker";
    NSDictionary *res = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
        @"create", @"op", nm, @"name", tid, @"template_id", nil]);
    if (!bBool(res, @"ok")) {
        [statusLabel setStringValue:bStr(res, @"error")];
        return;
    }
    [self refreshAppsCatalogAndSelect:bStr(res, @"path")];
    [self appendChat:@"App Builder" text:[NSString stringWithFormat:@"Created %@ in ~/Apps/. Press Run (Ctrl+R) to open it.", nm]];
}

- (void)applyNodeChanges:(id)sender {
    if (![currentAppPath length] || ![selectedNodeID length]) return;
    [self pushUndoSnapshot];
    NSDictionary *patch = [NSDictionary dictionaryWithObjectsAndKeys:
        [propForm stringForKey:@"label"] ?: @"", @"label",
        [propForm stringForKey:@"action"] ?: @"", @"action",
        [propForm stringForKey:@"placeholder"] ?: @"", @"placeholder",
        [roleChoice titleOfSelectedItem] ?: @"tonal", @"role",
        [iconChoice titleOfSelectedItem] ?: @"box", @"icon",
        [NSNumber numberWithBool:([destructiveSwitch state] == NSOnState)], @"destructive", nil];
    NSDictionary *res = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
        @"patch_node", @"op", currentAppPath, @"path", selectedNodeID, @"id", patch, @"patch", nil]);
    if (!bBool(res, @"ok")) {
        [self updateDiagnosticsFromValidation:[res objectForKey:@"validation"]];
        [statusLabel setStringValue:bStr(res, @"error")];
        return;
    }
    [currentManifestText release]; currentManifestText = [bStr(res, @"manifest_text") copy];
    [outlineNodes release]; outlineNodes = [bArr(res, @"outline") retain];
    [self syncInspectorOutline];
    [self syncCodeView];
    [self updateDiagnosticsFromValidation:[res objectForKey:@"validation"]];
    [statusLabel setStringValue:bBool(res, @"reloaded") ? @"Applied and hot-reloaded live window" : @"Saved app.json"];
}

- (void)submitForm:(LMForm *)form { [self applyNodeChanges:form]; }

- (void)saveCodeChanges:(id)sender {
    if (![currentAppPath length]) return;
    if (activeCodeFile == 0) { [currentManifestText release]; currentManifestText = [[[codeView textStorage] string] copy]; }
    else { [currentAppPy release]; currentAppPy = [[[codeView textStorage] string] copy]; }
    [self pushUndoSnapshot];
    NSDictionary *res = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
        @"save", @"op", currentAppPath, @"path",
        currentManifestText ?: @"{}", @"manifest_text",
        currentAppPy ?: @"", @"app_py", nil]);
    [self updateDiagnosticsFromValidation:[res objectForKey:@"validation"]];
    if (bBool(res, @"ok")) {
        [statusLabel setStringValue:bBool(res, @"reloaded") ? @"Saved and hot-reloaded" : @"Saved"];
    } else {
        [statusLabel setStringValue:bStr(res, @"error")];
    }
}

- (void)undoRevision:(id)sender {
    if (![undoStack count] || ![currentAppPath length]) return;
    [redoStack addObject:[NSDictionary dictionaryWithObjectsAndKeys:
        currentManifestText ?: @"{}", @"manifest_text", currentAppPy ?: @"", @"app_py", nil]];
    NSDictionary *snap = [[[undoStack lastObject] retain] autorelease];
    [undoStack removeLastObject];
    NSDictionary *res = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
        @"save", @"op", currentAppPath, @"path",
        bStr(snap, @"manifest_text"), @"manifest_text",
        bStr(snap, @"app_py"), @"app_py", nil]);
    if (bBool(res, @"ok")) {
        [currentManifestText release]; currentManifestText = [bStr(snap, @"manifest_text") copy];
        [currentAppPy release]; currentAppPy = [bStr(snap, @"app_py") copy];
        [self syncCodeView];
        [self loadAppAtPath:currentAppPath];
        [statusLabel setStringValue:@"Undid last change"];
    }
    [undoBtn setEnabled:[undoStack count] > 0];
    [redoBtn setEnabled:[redoStack count] > 0];
}

- (void)redoRevision:(id)sender {
    if (![redoStack count] || ![currentAppPath length]) return;
    [undoStack addObject:[NSDictionary dictionaryWithObjectsAndKeys:
        currentManifestText ?: @"{}", @"manifest_text", currentAppPy ?: @"", @"app_py", nil]];
    NSDictionary *snap = [[[redoStack lastObject] retain] autorelease];
    [redoStack removeLastObject];
    NSDictionary *res = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
        @"save", @"op", currentAppPath, @"path",
        bStr(snap, @"manifest_text"), @"manifest_text",
        bStr(snap, @"app_py"), @"app_py", nil]);
    if (bBool(res, @"ok")) {
        [currentManifestText release]; currentManifestText = [bStr(snap, @"manifest_text") copy];
        [currentAppPy release]; currentAppPy = [bStr(snap, @"app_py") copy];
        [self syncCodeView];
        [self loadAppAtPath:currentAppPath];
        [statusLabel setStringValue:@"Redid change"];
    }
    [undoBtn setEnabled:[undoStack count] > 0];
    [redoBtn setEnabled:[redoStack count] > 0];
}

- (void)syncActionButtons {
    BOOL hasApp = ([currentAppPath length] > 0);
    [runBtn setEnabled:hasApp && !buildingPrompt];
    [shareBtn setEnabled:hasApp && !buildingPrompt];
    [filesBtn setEnabled:hasApp];
    [sendPromptBtn setEnabled:!buildingPrompt];
    [authorChoice setEnabled:!buildingPrompt && [authorsCatalog count] > 0];
    [sendPromptBtn setTitle:hasApp ? @"Update" : @"Build"];
}

- (void)authorChoiceChanged:(id)sender {
    (void)sender;
    NSInteger idx = [authorChoice indexOfSelectedItem];
    if (idx < 0 || idx >= (NSInteger)[authorsCatalog count]) return;
    NSDictionary *item = [authorsCatalog objectAtIndex:(NSUInteger)idx];
    NSString *akey = bStr(item, @"key");
    [authorLabel release];
    authorLabel = [bStr(item, @"label") copy];
    if (![authorLabel length]) {
        [authorLabel release];
        authorLabel = [[NSString stringWithFormat:@"%@ · %@", bStr(item, @"provider_name"), bStr(item, @"model_label")] copy];
    }
    if ([akey length]) {
        bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
            @"select_author", @"op", akey, @"author_key", nil]);
    }
}

- (void)pollAIProgress:(NSTimer *)timer {
    (void)timer;
    if (!buildingPrompt || ![aiProgressPath length]) return;
    NSString *msg = [NSString stringWithContentsOfFile:aiProgressPath encoding:NSUTF8StringEncoding error:NULL];
    if ([msg length]) {
        msg = [msg stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([msg length]) [statusLabel setStringValue:msg];
    }
}

- (void)sendAIPrompt:(id)sender {
    NSString *prompt = [[[promptView textStorage] string] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![prompt length] || buildingPrompt) return;
    buildingPrompt = YES;
    [aiSpinner setWorking:YES];
    [aiSpinner setHidden:NO];
    [self syncActionButtons];
    [self appendChat:@"You" text:prompt];
    [lastSentPrompt release];
    lastSentPrompt = [prompt copy];
    [promptView setString:@""];

    const char *runEnv = getenv("XDG_RUNTIME_DIR");
    NSString *baseDir = (runEnv && *runEnv) ? [NSString stringWithUTF8String:runEnv] : @"/tmp";
    [aiProgressPath release];
    aiProgressPath = [[baseDir stringByAppendingPathComponent:
        [NSString stringWithFormat:@"lumen-builder-progress-%d.txt", getpid()]] copy];
    unlink([aiProgressPath UTF8String]);
    [aiProgressTimer invalidate];
    aiProgressTimer = [NSTimer scheduledTimerWithTimeInterval:0.4
                                                       target:self
                                                     selector:@selector(pollAIProgress:)
                                                     userInfo:nil
                                                      repeats:YES];

    NSMutableDictionary *req = [NSMutableDictionary dictionary];
    [req setObject:aiProgressPath forKey:@"progress_file"];
    NSInteger aidx = [authorChoice isHidden] ? -1 : [authorChoice indexOfSelectedItem];
    if (aidx >= 0 && aidx < (NSInteger)[authorsCatalog count]) {
        NSString *akey = bStr([authorsCatalog objectAtIndex:(NSUInteger)aidx], @"key");
        if ([akey length]) [req setObject:akey forKey:@"author_key"];
    }
    if (![currentAppPath length]) {
        [statusLabel setStringValue:@"Building your new app in ~/Apps…"];
        [req setObject:@"ai_create" forKey:@"op"];
        [req setObject:prompt forKey:@"prompt"];
    } else {
        [statusLabel setStringValue:@"Generating app update…"];
        [self pushUndoSnapshot];
        [req setObject:@"ai_turn" forKey:@"op"];
        [req setObject:currentAppPath forKey:@"path"];
        [req setObject:prompt forKey:@"prompt"];
        if (pendingFixError) {
            [req setObject:pendingFixError forKey:@"error_context"];
            [pendingFixError release]; pendingFixError = nil;
        }
    }
    [NSThread detachNewThreadSelector:@selector(aiTurnThread:) toTarget:self withObject:req];
}

- (void)aiTurnThread:(NSDictionary *)req {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSDictionary *res = bCallBackend(req);
    [self performSelectorOnMainThread:@selector(finishAITurn:) withObject:res waitUntilDone:NO];
    [pool drain];
}

- (void)finishAITurn:(NSDictionary *)res {
    buildingPrompt = NO;
    [aiProgressTimer invalidate]; aiProgressTimer = nil;
    if ([aiProgressPath length]) {
        unlink([aiProgressPath UTF8String]);
        [aiProgressPath release]; aiProgressPath = nil;
    }
    [aiSpinner setWorking:NO];
    [aiSpinner setHidden:YES];
    [self syncActionButtons];
    if (!bBool(res, @"ok")) {
        NSString *errText = bStr(res, @"error");
        NSString *detail = bStr(res, @"detail");
        if ([detail length]) {
            errText = [NSString stringWithFormat:@"%@\n%@", errText, detail];
        }
        [self appendChat:@"App Builder" text:errText];
        if (![[[promptView textStorage] string] length] && [lastSentPrompt length]) {
            [promptView setString:lastSentPrompt];
        }
        [statusLabel setStringValue:bStr(res, @"error")];
        return;
    }
    if (bBool(res, @"created") && [bStr(res, @"path") length]) {
        NSString *newPath = bStr(res, @"path");
        [currentAppPath release]; currentAppPath = [newPath copy];
        [currentManifestText release]; currentManifestText = [bStr(res, @"manifest_text") copy];
        [currentAppPy release]; currentAppPy = [bStr(res, @"app_py") copy];
        [outlineNodes release]; outlineNodes = [bArr(res, @"outline") retain];
        [window setTitle:[NSString stringWithFormat:@"%@ — App Builder", [newPath lastPathComponent]]];
        [self syncInspectorOutline];
        [self syncCodeView];
        [self updateDiagnosticsFromValidation:[res objectForKey:@"validation"]];
        NSString *summary = bStr(res, @"summary");
        if (bBool(res, @"repaired")) summary = [summary stringByAppendingString:@" (auto-repaired after checks)"];
        [self appendChat:bStr(res, @"agent") text:summary];
        [self refreshAppsCatalogAndSelect:newPath];
        [self syncActionButtons];
        [statusLabel setStringValue:[NSString stringWithFormat:@"Created %@ in ~/Apps/. Press Run (Ctrl+R) to open it.", [newPath lastPathComponent]]];
        return;
    }
    [currentManifestText release]; currentManifestText = [bStr(res, @"manifest_text") copy];
    [currentAppPy release]; currentAppPy = [bStr(res, @"app_py") copy];
    [outlineNodes release]; outlineNodes = [bArr(res, @"outline") retain];
    [self syncInspectorOutline];
    [self syncCodeView];
    [self updateDiagnosticsFromValidation:[res objectForKey:@"validation"]];
    NSString *summary = bStr(res, @"summary");
    if (bBool(res, @"repaired")) summary = [summary stringByAppendingString:@" (auto-repaired after checks)"];
    [self appendChat:bStr(res, @"agent") text:summary];
    [statusLabel setStringValue:bBool(res, @"reloaded") ? @"Updated and hot-reloaded live window" : @"Updated"];
}

- (void)shareCurrentApp:(id)sender {
    if (![currentAppPath length]) return;
    NSSavePanel *panel = [NSSavePanel savePanel];
    [panel setTitle:@"Share App"];
    [panel setAllowedFileTypes:[NSArray arrayWithObject:@"lumenapp"]];
    [panel setNameFieldStringValue:[NSString stringWithFormat:@"%@.lumenapp", [currentAppPath lastPathComponent]]];
    if ([panel runModal] != NSOKButton) return;
    NSString *dest = [[panel URL] path];
    NSDictionary *res = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
        @"export", @"op", currentAppPath, @"path", dest, @"dest", nil]);
    [statusLabel setStringValue:bBool(res, @"ok")
        ? [NSString stringWithFormat:@"Exported %@ (personal data stripped)", [dest lastPathComponent]]
        : bStr(res, @"error")];
}

- (void)importBundlePrompt:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setTitle:@"Import App Bundle"];
    [panel setAllowedFileTypes:[NSArray arrayWithObject:@"lumenapp"]];
    if ([panel runModal] != NSOKButton) return;
    [self presentBundleReview:[[panel URL] path]];
}

- (void)presentBundleReview:(NSString *)bundlePath {
    NSDictionary *info = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
        @"inspect_bundle", @"op", bundlePath, @"bundle", nil]);
    if (!bBool(info, @"ok")) {
        [statusLabel setStringValue:bStr(info, @"error")];
        return;
    }
    [pendingBundlePath release]; pendingBundlePath = [bundlePath copy];
    NSDictionary *caps = [info objectForKey:@"capabilities"];
    NSMutableArray *notes = [NSMutableArray array];
    if (bBool(caps, @"uses_database")) [notes addObject:@"Local SQLite database inside its own folder"];
    if (bBool(caps, @"uses_files")) [notes addObject:@"Open/Save files you choose"];
    if (bBool(caps, @"uses_network")) [notes addObject:@"Network access (off unless you allow it)"];
    if (![notes count]) [notes addObject:@"Runs offline in its own folder"];
    NSString *desc = [NSString stringWithFormat:@"%@\n\nCapabilities:\n• %@",
        bStr(info, @"description"), [notes componentsJoinedByString:@"\n• "]];
    LMReview *sheet = [LMReview presentIn:window
                                   header:LMSizeHeader
                                    title:[NSString stringWithFormat:@"Add “%@” to My Apps?", bStr(info, @"name")]
                              explanation:desc
                                  confirm:@"Add to My Apps"
                                   target:self
                                   action:@selector(bundleReviewDone:)];
    [sheet setConstructive:YES];
}

- (void)bundleReviewDone:(LMReview *)sheet {
    if (![sheet confirmed] || ![pendingBundlePath length]) return;
    NSDictionary *res = bCallBackend([NSDictionary dictionaryWithObjectsAndKeys:
        @"install_bundle", @"op", pendingBundlePath, @"bundle", [NSNumber numberWithBool:NO], @"allow_network", nil]);
    [pendingBundlePath release]; pendingBundlePath = nil;
    if (!bBool(res, @"ok")) {
        [statusLabel setStringValue:bStr(res, @"error")];
        return;
    }
    [self refreshAppsCatalogAndSelect:bStr(res, @"path")];
    [self runCurrentApp:nil];
}

- (void)showInFiles:(id)sender {
    if (![currentAppPath length]) return;
    [NSTask launchedTaskWithLaunchPath:@"/usr/bin/xdg-open" arguments:[NSArray arrayWithObject:currentAppPath]];
}

- (void)layoutAll {
    NSRect b = [contentHost bounds];
    CGFloat W = NSWidth(b), H = NSHeight(b);
    CGFloat topH = LMHeaderClass() ? (CGFloat)LMSizeHeader : 0.0;
    CGFloat sbW = 216.0;
    [appsList setFrame:NSMakeRect(12, topH + 56, sbW - 24, MAX(120, H - topH - 108))];
    [newAppBtn setFrame:NSMakeRect(12, topH + 12, sbW - 24, 34)];

    CGFloat dx = sbW + 16, dw = MAX(320, W - dx - 16);
    [modeSegments setFrame:NSMakeRect(dx, topH + 12, 260, 32)];
    [undoBtn setFrame:NSMakeRect(dx + 272, topH + 12, 32, 32)];
    [redoBtn setFrame:NSMakeRect(dx + 308, topH + 12, 32, 32)];
    [shareBtn setFrame:NSMakeRect(W - 260, topH + 12, 128, 32)];
    [runBtn setFrame:NSMakeRect(W - 124, topH + 12, 108, 32)];
    [filesBtn setFrame:NSMakeRect(12, H - 44, sbW - 24, 32)];
    [statusLabel setFrame:NSMakeRect(dx, H - 30, dw, 20)];

    NSRect body = NSMakeRect(dx, topH + 56, dw, MAX(200, H - topH - 94));
    [buildPane setFrame:body];
    [buildPane setHidden:(activeMode != 0)];
    [inspectorPane setFrame:body];
    [inspectorPane setHidden:(activeMode != 1)];
    [codePane setFrame:body];
    [codePane setHidden:(activeMode != 2)];

    CGFloat bw = NSWidth(body), bh = NSHeight(body);
    NSScrollView *chatScroll = [chatView enclosingScrollView];
    CGFloat promptH = 76.0;
    CGFloat chatH = MAX(120, bh - promptH - 46);
    [chatScroll setFrame:NSMakeRect(0, 0, bw, chatH)];
    [chatView setFrame:NSMakeRect(0, 0, MAX(120, bw - 28), chatH)];
    [[chatView textContainer] setContainerSize:NSMakeSize(MAX(100, bw - 36), 1e7)];
    NSScrollView *promptScroll = [promptView enclosingScrollView];
    CGFloat py = bh - promptH - 36;
    [promptScroll setFrame:NSMakeRect(0, py, MAX(120, bw - 134), promptH)];
    [promptView setFrame:NSMakeRect(0, 0, MAX(100, bw - 154), promptH)];
    [[promptView textContainer] setContainerSize:NSMakeSize(MAX(96, bw - 158), 1e7)];
    [aiSpinner setFrame:NSMakeRect(bw - 124, py + 28, 20, 20)];
    [sendPromptBtn setFrame:NSMakeRect(bw - 98, py + 21, 98, 34)];
    if ([authorsCatalog count] > 0) {
        [agentStamp setFrame:NSMakeRect(0, bh - 25, 48, 20)];
        [authorChoice setFrame:NSMakeRect(50, bh - 30, MIN(380, MAX(180, bw - 54)), 28)];
    } else {
        [agentStamp setFrame:NSMakeRect(0, bh - 24, bw, 20)];
    }

    CGFloat outW = MIN(260, floor(bw * 0.38));
    [outlineList setFrame:NSMakeRect(0, 0, outW, bh)];
    CGFloat fx = outW + 16, fw = MAX(200, bw - fx);
    [propForm setFrame:NSMakeRect(fx, 0, fw, 240)];
    [roleChoice setFrame:NSMakeRect(fx, 250, 150, 32)];
    [iconChoice setFrame:NSMakeRect(fx + 162, 250, 150, 32)];
    [destructiveSwitch setFrame:NSMakeRect(fx, 294, 180, 28)];
    [applyNodeBtn setFrame:NSMakeRect(fx, 334, 148, 34)];

    [fileSegments setFrame:NSMakeRect(0, 0, 200, 32)];
    [saveCodeBtn setFrame:NSMakeRect(bw - 130, 0, 130, 32)];
    NSScrollView *codeScrollView = [codeView enclosingScrollView];
    CGFloat codeH = MAX(120, bh - 160);
    [codeScrollView setFrame:NSMakeRect(0, 42, bw, codeH)];
    [codeView setFrame:NSMakeRect(0, 0, MAX(120, bw - 20), codeH)];
    [[codeView textContainer] setContainerSize:NSMakeSize(MAX(100, bw - 24), 1e7)];
    [diagList setFrame:NSMakeRect(0, bh - 108, bw, 108)];
}

- (void)windowDidResize:(NSNotification *)note { [self layoutAll]; }

// GNUstep delivers positional paths (app folder or .lumenapp bundle) as openFile: before launch completes.
- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename {
    (void)app;
    if (!window) return YES;
    if ([[[filename pathExtension] lowercaseString] isEqualToString:@"lumenapp"]) {
        [self presentBundleReview:filename];
    } else if ([filename length]) {
        [self refreshAppsCatalogAndSelect:filename];
    }
    [window makeKeyAndOrderFront:nil];
    return YES;
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    [[LMLifetime shared] handleTerminationOnMainThread];
    NSMenu *task = LMUtilityMenu(@"App Builder", @"Apps", YES);
    [[task addItemWithTitle:@"New Personal App…" action:@selector(showNewAppSheet:) keyEquivalent:@"n"] setTarget:self];
    [[task addItemWithTitle:@"Run / Reload" action:@selector(runCurrentApp:) keyEquivalent:@"r"] setTarget:self];
    [[task addItemWithTitle:@"Share App…" action:@selector(shareCurrentApp:) keyEquivalent:@"e"] setTarget:self];
    [[task addItemWithTitle:@"Import App Bundle…" action:@selector(importBundlePrompt:) keyEquivalent:@"i"] setTarget:self];

    CGFloat topH = LMHeaderClass() ? (CGFloat)LMSizeHeader : 0.0;
    NSRect frame = NSMakeRect(0, 0, 960, 640 + topH);
    window = [[LMDocumentWindow alloc] initWithContentRect:frame
        styleMask:NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"App Builder"];
    [window setDelegate:self];
    [window setContentMinSize:NSMakeSize(760, 520 + topH)];
    [[LMLifetime shared] openWindow:window];

    contentHost = [[[LMBuilderFlipped alloc] initWithFrame:frame] autorelease];
    [window setContentView:contentHost];
    if (LMHeaderClass()) [LMHeaderClass() attachTo:contentHost title:@"App Builder"];

    newAppBtn = bMakeButton(@"New App…", @"Create a new app in ~/Apps/", self, @selector(showNewAppSheet:), NSZeroRect);
    [newAppBtn setIcon:LMIconPlus];
    [newAppBtn setTonal:YES];
    [contentHost addSubview:newAppBtn];

    appsList = [[[LMBuilderList alloc] initWithFrame:NSZeroRect] autorelease];
    [appsList setTracksHoveredRow:YES];
    [appsList setOwner:self];
    [appsList setSelectSel:@selector(selectAppRow:)];
    [appsList setListTitle:@"My Apps"];
    [contentHost addSubview:appsList];

    filesBtn = bMakeButton(@"Show in Files", @"Open app folder in Files", self, @selector(showInFiles:), NSZeroRect);
    [filesBtn setIcon:LMIconFolder];
    [filesBtn setOutlined:YES];
    [contentHost addSubview:filesBtn];

    modeSegments = [[[LMSegments alloc] initWithFrame:NSZeroRect
                                               labels:[NSArray arrayWithObjects:@"Build", @"Inspector", @"Code", nil]
                                               target:self
                                               action:@selector(modeChanged:)] autorelease];
    [contentHost addSubview:modeSegments];

    undoBtn = bMakeButton(@"", @"Undo revision", self, @selector(undoRevision:), NSZeroRect);
    [undoBtn setIcon:LMIconUndo]; [undoBtn setEnabled:NO];
    [contentHost addSubview:undoBtn];
    redoBtn = bMakeButton(@"", @"Redo revision", self, @selector(redoRevision:), NSZeroRect);
    [redoBtn setIcon:LMIconRedo]; [redoBtn setEnabled:NO];
    [contentHost addSubview:redoBtn];
    shareBtn = bMakeButton(@"Share App…", @"Export .lumenapp without personal data", self, @selector(shareCurrentApp:), NSZeroRect);
    [shareBtn setIcon:LMIconSend]; [shareBtn setOutlined:YES];
    [contentHost addSubview:shareBtn];
    runBtn = bMakeButton(@"Run", @"Run or hot-reload app", self, @selector(runCurrentApp:), NSZeroRect);
    [runBtn setIcon:LMIconPlay]; [runBtn setPrimary:YES];
    [contentHost addSubview:runBtn];

    statusLabel = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [statusLabel setEditable:NO]; [statusLabel setBezeled:NO]; [statusLabel setDrawsBackground:NO];
    [statusLabel setFont:LMFontWeight(12, 400)];
    [statusLabel setTextColor:LMRawColor(LMPaletteCurrent().muted)];
    [contentHost addSubview:statusLabel];

    // Build Pane
    buildPane = [[[LMBuilderFlipped alloc] initWithFrame:NSZeroRect] autorelease];
    NSScrollView *csv = [[[NSScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [csv setHasVerticalScroller:YES];
    LMPalette pal = LMPaletteCurrent();
    chatView = [[[NSTextView alloc] initWithFrame:NSZeroRect] autorelease];
    [chatView setEditable:NO]; [chatView setSelectable:YES];
    [chatView setFont:LMFontWeight(14, 400)];
    [chatView setDrawsBackground:YES];
    [chatView setBackgroundColor:LMRawColor(pal.controlBg)];
    [chatView setTextColor:LMRawColor(pal.ink)];
    [chatView setVerticallyResizable:YES];
    [chatView setHorizontallyResizable:NO];
    [chatView setTextContainerInset:NSMakeSize(14, 14)];
    [[chatView textContainer] setWidthTracksTextView:YES];
    [chatView setAutoresizingMask:NSViewWidthSizable];
    [csv setDocumentView:chatView];
    [buildPane addSubview:csv];

    NSScrollView *psv = [[[NSScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [psv setHasVerticalScroller:YES];
    [psv setBorderType:NSBezelBorder];
    promptView = [[[NSTextView alloc] initWithFrame:NSZeroRect] autorelease];
    [promptView setEditable:YES];
    [promptView setRichText:NO];
    [promptView setFont:LMFontWeight(14, 400)];
    [promptView setDrawsBackground:YES];
    [promptView setBackgroundColor:LMRawColor(pal.controlBg)];
    [promptView setTextColor:LMRawColor(pal.ink)];
    [promptView setVerticallyResizable:YES];
    [promptView setHorizontallyResizable:NO];
    [promptView setTextContainerInset:NSMakeSize(8, 8)];
    [[promptView textContainer] setWidthTracksTextView:YES];
    [promptView setAutoresizingMask:NSViewWidthSizable];
    [promptView setToolTip:@"Describe a new app or a change to the current app"];
    [psv setDocumentView:promptView];
    [buildPane addSubview:psv];

    aiSpinner = [[[LMLoadingIndicator alloc] initWithFrame:NSZeroRect] autorelease];
    [aiSpinner setHidden:YES];
    [buildPane addSubview:aiSpinner];

    sendPromptBtn = bMakeButton(@"Build", @"Build a new app or apply changes with AI", self, @selector(sendAIPrompt:), NSZeroRect);
    [sendPromptBtn setPrimary:YES];
    [buildPane addSubview:sendPromptBtn];

    agentStamp = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [agentStamp setEditable:NO]; [agentStamp setBezeled:NO]; [agentStamp setDrawsBackground:NO];
    [agentStamp setFont:LMFontWeight(12, 400)];
    [agentStamp setTextColor:LMRawColor(LMPaletteCurrent().muted)];
    [buildPane addSubview:agentStamp];
    authorChoice = [[[LMChoice alloc] initWithFrame:NSZeroRect] autorelease];
    [authorChoice setTarget:self];
    [authorChoice setAction:@selector(authorChoiceChanged:)];
    [authorChoice setToolTip:@"AI agent and model for building apps"];
    [authorChoice setHidden:YES];
    [buildPane addSubview:authorChoice];
    [contentHost addSubview:buildPane];

    // Inspector Pane
    inspectorPane = [[[LMBuilderFlipped alloc] initWithFrame:NSZeroRect] autorelease];
    outlineList = [[[LMBuilderList alloc] initWithFrame:NSZeroRect] autorelease];
    [outlineList setTracksHoveredRow:YES]; [outlineList setOwner:self];
    [outlineList setSelectSel:@selector(selectOutlineRow:)];
    [outlineList setListTitle:@"Control Outline"];
    [inspectorPane addSubview:outlineList];

    propForm = [[[LMForm alloc] initWithFrame:NSMakeRect(0, 0, 320, 220) title:@"Control Properties" action:@"Apply" resultExample:@"" delegate:self] autorelease];
    [propForm setHosted:YES];
    [propForm addField:@"label" label:@"Label / Title" required:NO value:@"" help:@"" remedy:@"Enter a display label or title."];
    [propForm addField:@"action" label:@"Action Handler" required:NO value:@"" help:@"Matches @app.action in app.py." remedy:@"Enter an @app.action handler name."];
    [propForm addField:@"placeholder" label:@"Placeholder" required:NO value:@"" help:@"" remedy:@"Enter placeholder hint text."];
    [inspectorPane addSubview:propForm];

    roleChoice = [[[LMChoice alloc] initWithFrame:NSZeroRect] autorelease];
    [roleChoice addItemsWithTitles:[NSArray arrayWithObjects:@"primary", @"tonal", @"outlined", @"subtle", nil]];
    [inspectorPane addSubview:roleChoice];

    iconChoice = [[[LMChoice alloc] initWithFrame:NSZeroRect] autorelease];
    [iconChoice addItemsWithTitles:[NSArray arrayWithObjects:@"box", @"gauge", @"table", @"notes", @"folder", @"camera", @"mic", @"share", @"chart", @"contacts", @"calendar", @"globe", @"code", @"layers", @"check", @"plus", @"search", @"trash", @"edit", @"play", @"settings", @"sparkles", @"mail", nil]];
    [inspectorPane addSubview:iconChoice];

    destructiveSwitch = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [destructiveSwitch setButtonType:NSSwitchButton];
    [destructiveSwitch setTitle:@"Destructive action"];
    [inspectorPane addSubview:destructiveSwitch];

    applyNodeBtn = bMakeButton(@"Apply Changes", @"Save app.json and reload live window", self, @selector(applyNodeChanges:), NSZeroRect);
    [applyNodeBtn setPrimary:YES];
    [inspectorPane addSubview:applyNodeBtn];
    [contentHost addSubview:inspectorPane];

    // Code Pane
    codePane = [[[LMBuilderFlipped alloc] initWithFrame:NSZeroRect] autorelease];
    fileSegments = [[[LMSegments alloc] initWithFrame:NSZeroRect
                                               labels:[NSArray arrayWithObjects:@"app.json", @"app.py", nil]
                                               target:self
                                               action:@selector(codeFileChanged:)] autorelease];
    [codePane addSubview:fileSegments];
    saveCodeBtn = bMakeButton(@"Save & Reload", @"Validate, save and reload app", self, @selector(saveCodeChanges:), NSZeroRect);
    [saveCodeBtn setPrimary:YES];
    [codePane addSubview:saveCodeBtn];

    NSScrollView *codeScroll = [[[NSScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [codeScroll setHasVerticalScroller:YES];
    codeView = [[[NSTextView alloc] initWithFrame:NSZeroRect] autorelease];
    [codeView setEditable:YES]; [codeView setRichText:NO];
    [codeView setFont:[NSFont userFixedPitchFontOfSize:13]];
    [codeView setDrawsBackground:YES];
    [codeView setBackgroundColor:LMRawColor(pal.controlBg)];
    [codeView setTextColor:LMRawColor(pal.ink)];
    [codeView setVerticallyResizable:YES];
    [codeView setHorizontallyResizable:NO];
    [codeView setTextContainerInset:NSMakeSize(12, 12)];
    [[codeView textContainer] setWidthTracksTextView:YES];
    [codeView setAutoresizingMask:NSViewWidthSizable];
    [codeScroll setDocumentView:codeView];
    [codePane addSubview:codeScroll];

    diagList = [[[LMBuilderList alloc] initWithFrame:NSZeroRect] autorelease];
    [diagList setOwner:self]; [diagList setSelectSel:@selector(selectDiagnosticRow:)];
    [diagList setListTitle:@"Validation Diagnostics"];
    [codePane addSubview:diagList];
    [contentHost addSubview:codePane];

    [self layoutAll];
    [self syncActionButtons];
    [statusLabel setStringValue:@"Loading ~/Apps…"];
    [self appendChat:@"App Builder" text:@"Describe a new app below and click Build, pick an app on the left, or click New App… to start from a template."];

    BOOL edit = [initialArgPath length] && ![[[initialArgPath pathExtension] lowercaseString] isEqual:@"lumenapp"];
    [window setInitialFirstResponder:edit ? (NSView *)promptView : newAppBtn];
    [window center];
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [NSThread detachNewThreadSelector:@selector(startupLoadThread:) toTarget:self withObject:nil];
}

@end

static void __attribute__((constructor)) bConfigureInstalledRuntime(void) {
    const char *cfg = getenv("GNUSTEP_CONFIG_FILE");
    if ((!cfg || !*cfg) && access("/usr/lib/lumenstep/runtime.conf", R_OK) == 0) {
        setenv("GNUSTEP_CONFIG_FILE", "/usr/lib/lumenstep/runtime.conf", 1);
        setenv("LUMEN_INSTALLED", "1", 0);
    }
    const char *inst = getenv("LUMEN_INSTALLED");
    if (inst && *inst) {
        setenv("LUMEN_PERSONAL", "1", 0);
    }
    const char *wl = getenv("WAYLAND_DISPLAY");
    const char *nat = getenv("LUMEN_NATIVE");
    if ((wl && *wl) || (nat && *nat)) {
        setenv("LUMEN_NATIVE", "1", 0);
        setenv("LUMEN_DESKTOP", "1", 0);
    }
}

static NSString *bResolveThemePath(void) {
    NSArray *cands = [NSArray arrayWithObjects:
        @"/usr/lib/lumenstep/work/build/Lumen.theme",
        @"/work/build/Lumen.theme",
        @"/theme/Lumen.theme",
        @"/usr/lib/GNUstep/Themes/Lumen.theme",
        @"/usr/local/lib/GNUstep/Themes/Lumen.theme",
        nil];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *path in cands) {
        BOOL isDir = NO;
        if ([fm fileExistsAtPath:path isDirectory:&isDir] && isDir) return path;
    }
    return nil;
}

int main(int argc, const char *argv[]) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *openPath = nil, *errPath = nil;
    for (int i = 1; i < argc; i++) {
        NSString *arg = [NSString stringWithUTF8String:argv[i]];
        if ([arg isEqualToString:@"--fix"] && i + 2 < argc) {
            openPath = [NSString stringWithUTF8String:argv[++i]];
            errPath = [NSString stringWithUTF8String:argv[++i]];
        } else if ([arg hasPrefix:@"-"]) {
            if (([arg hasPrefix:@"-GS"] || [arg hasPrefix:@"-NS"] || [arg hasPrefix:@"-Lumen"]) && i + 1 < argc) {
                i++;
            }
        } else if (!openPath) {
            openPath = arg;
        }
    }
    const char *wl = getenv("WAYLAND_DISPLAY");
    const char *disp = getenv("DISPLAY");
    const char *nat = getenv("LUMEN_NATIVE");
    if ((!wl || !*wl) && (!disp || !*disp)) {
        fprintf(stderr, "lumen-app-builder: No Wayland session found (WAYLAND_DISPLAY is not set). Run inside a LumenStep Wayland session.\n");
        [pool drain];
        return 1;
    }
    [[NSProcessInfo processInfo] setProcessName:@"LumenAppBuilder"];
    NSMutableDictionary *defs = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"YES", @"GSSuppressAppIcon",
        @"NSWindows95InterfaceStyle", @"NSInterfaceStyleDefault",
        @"NSWindows95InterfaceStyle", @"NSMenuInterfaceStyle",
        nil];
    if ((wl && *wl) || (nat && *nat) || (!disp || !*disp)) {
        [defs setObject:@"libgnustep-wayland" forKey:@"GSBackend"];
    }
    NSString *themePath = bResolveThemePath();
    if ([themePath length]) {
        [defs setObject:themePath forKey:@"GSTheme"];
    }
    [[NSUserDefaults standardUserDefaults] registerDefaults:defs];
    NSApplication *app = [NSApplication sharedApplication];
    LMAppBuilderController *ctrl = [[LMAppBuilderController alloc] initWithOpenPath:openPath fixError:errPath];
    [app setDelegate:ctrl];
    [app run];
    [ctrl release];
    [pool drain];
    return 0;
}
