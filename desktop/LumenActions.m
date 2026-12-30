// SPDX-License-Identifier: GPL-2.0-or-later
// LumenStep Actions: searchable action palette & typed selection service client.
#define _GNU_SOURCE
#import "../kit/LumenUtility.inc"
#import "../kit/LumenForm.inc"
#import "../kit/LumenBar.inc"
#import "../kit/LumenSegments.inc"
#import "../kit/LumenProgress.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#import "../kit/LumenMenu.h"
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

// ============================================================================
// IPC Globals
// ============================================================================

static int gSourceFD = -1;
static BOOL gSourceInvalidated = NO;
static int gOutW = 0, gOutH = 0;
static int gTargetPID = 0;
static int gGeneration = 0;
static BOOL gAssistantAvailable = NO;
static NSString *gAppName = nil;
static NSString *gLockPath = nil;
static NSMutableData *gBrokerBuf = nil;

static NSMutableDictionary *gSelectionMeta = nil;
static NSMutableArray *gSelectionActions = nil;
static NSMutableArray *gAppActions = nil;
static NSMutableArray *gDesktopActions = nil;
static NSArray *gRecallActions = nil;
static BOOL gRecallAvailable = NO;
static NSMutableArray *gPendingMessages = nil;

static void sendBrokerJSON(NSDictionary *dict) {
    if (!dict) return;
    NSData *data = [NSJSONSerialization dataWithJSONObject:dict options:0 error:NULL];
    if (!data || ![data length]) return;
    const uint8_t *bytes = [data bytes];
    size_t len = [data length];
    size_t off = 0;
    while (off < len) {
        ssize_t n = send(0, bytes + off, len - off, MSG_NOSIGNAL);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            struct pollfd pfd = { .fd = 0, .events = POLLOUT };
            if (poll(&pfd, 1, 500) <= 0) return;
            continue;
        }
        if (n <= 0) return;
        off += (size_t)n;
    }
    uint8_t nl = '\n';
    send(0, &nl, 1, MSG_NOSIGNAL);
}

static NSDictionary *readBrokerLine(int timeoutMs) {
    if (!gBrokerBuf) gBrokerBuf = [NSMutableData new];
    NSTimeInterval deadline = [NSDate timeIntervalSinceReferenceDate] + (timeoutMs / 1000.0);
    for (;;) {
        const char *bytes = [gBrokerBuf bytes];
        NSUInteger len = [gBrokerBuf length];
        const char *nl = len ? memchr(bytes, '\n', len) : NULL;
        if (nl) {
            NSUInteger lineLen = (NSUInteger)(nl - bytes);
            NSData *line = [NSData dataWithBytes:bytes length:lineLen];
            [gBrokerBuf replaceBytesInRange:NSMakeRange(0, lineLen + 1) withBytes:NULL length:0];
            if (!lineLen) continue;
            id obj = [NSJSONSerialization JSONObjectWithData:line options:0 error:NULL];
            return [obj isKindOfClass:[NSDictionary class]] ? (NSDictionary *)obj : nil;
        }
        int remain = (timeoutMs < 0) ? -1 : (int)((deadline - [NSDate timeIntervalSinceReferenceDate]) * 1000.0);
        if (timeoutMs >= 0 && remain <= 0) return nil;
        struct pollfd pfd = { .fd = 0, .events = POLLIN };
        int rc = poll(&pfd, 1, remain);
        if (rc <= 0) return nil;
        if (pfd.revents & POLLIN) {
            char chunk[16384];
            ssize_t n = recv(0, chunk, sizeof(chunk), MSG_DONTWAIT);
            if (n > 0) [gBrokerBuf appendBytes:chunk length:(NSUInteger)n];
            else if (n == 0) return nil;
            else if (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) return nil;
        } else if (pfd.revents & (POLLHUP | POLLERR)) {
            return nil;
        }
    }
}

static NSDictionary *readBrokerOp(NSString *expectedOp, int timeoutMs) {
    NSTimeInterval deadline = [NSDate timeIntervalSinceReferenceDate] + (timeoutMs / 1000.0);
    for (;;) {
        int remain = (int)((deadline - [NSDate timeIntervalSinceReferenceDate]) * 1000.0);
        if (remain <= 0) return nil;
        NSDictionary *msg = readBrokerLine(remain);
        if (!msg) return nil;
        NSString *op = [msg objectForKey:@"op"];
        if ([op isEqualToString:expectedOp]) return msg;
        if ([op isEqualToString:@"dismiss"]) return msg;
        if (!gPendingMessages) gPendingMessages = [NSMutableArray new];
        [gPendingMessages addObject:msg];
    }
}

static NSArray *drainBrokerMessages(BOOL *eofOut) {
    if (eofOut) *eofOut = NO;
    if (!gBrokerBuf) gBrokerBuf = [NSMutableData new];
    char chunk[16384];
    for (;;) {
        ssize_t n = recv(0, chunk, sizeof(chunk), MSG_DONTWAIT);
        if (n > 0) {
            [gBrokerBuf appendBytes:chunk length:(NSUInteger)n];
        } else if (n == 0) {
            if (eofOut) *eofOut = YES;
            break;
        } else {
            if (errno == EINTR) continue;
            break;
        }
    }
    NSMutableArray *msgs = [NSMutableArray array];
    for (;;) {
        const char *bytes = [gBrokerBuf bytes];
        NSUInteger len = [gBrokerBuf length];
        const char *nl = len ? memchr(bytes, '\n', len) : NULL;
        if (!nl) break;
        NSUInteger lineLen = (NSUInteger)(nl - bytes);
        NSData *line = [NSData dataWithBytes:bytes length:lineLen];
        [gBrokerBuf replaceBytesInRange:NSMakeRange(0, lineLen + 1) withBytes:NULL length:0];
        if (!lineLen) continue;
        id obj = [NSJSONSerialization JSONObjectWithData:line options:0 error:NULL];
        if ([obj isKindOfClass:[NSDictionary class]]) [msgs addObject:obj];
    }
    return msgs;
}

// Long enough for a busy app to put a long text in. Giving up early would call a
// change that did happen a failure.
static const int ActionApplyTimeout = 3000;
// The largest text allowed, 32 KB, can take six times that once escaped.
static const int ActionSendBuffer = 256 * 1024;

static NSDictionary *sourceExchange(NSDictionary *req, int timeoutMs) {
    if (gSourceFD < 0) {
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:NO], @"ok",
            @"The source window is no longer connected.", @"reason", nil];
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:req options:0 error:NULL];
    if (!data || ![data length]) return nil;
    if (send(gSourceFD, [data bytes], [data length], MSG_NOSIGNAL) != (ssize_t)[data length]) {
        gSourceInvalidated = YES;
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:NO], @"ok",
            @"The source window disconnected.", @"reason", nil];
    }
    NSTimeInterval deadline = [NSDate timeIntervalSinceReferenceDate] + (timeoutMs / 1000.0);
    for (;;) {
        int remain = (int)((deadline - [NSDate timeIntervalSinceReferenceDate]) * 1000.0);
        if (remain <= 0) break;
        struct pollfd pfd = { .fd = gSourceFD, .events = POLLIN };
        int rc = poll(&pfd, 1, remain);
        if (rc <= 0) break;
        ssize_t n = recv(gSourceFD, NULL, 0, MSG_PEEK | MSG_TRUNC | MSG_DONTWAIT);
        NSMutableData *message = [NSMutableData dataWithLength:n > 0 ? (NSUInteger)n : 0];
        if (n > 0) n = recv(gSourceFD, [message mutableBytes], [message length], MSG_DONTWAIT);
        if (n <= 0) {
            gSourceInvalidated = YES;
            close(gSourceFD); gSourceFD = -1;
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                @"The source window disconnected.", @"reason", nil];
        }
        id obj = [NSJSONSerialization JSONObjectWithData:message options:0 error:NULL];
        if (![obj isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *dict = obj;
        if ([[dict objectForKey:@"event"] isEqualToString:@"invalidated"]) {
            gSourceInvalidated = YES;
            continue;
        }
        return dict;
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:NO], @"ok",
        @"Timed out waiting for the source window.", @"reason", nil];
}

static void drainSourceEvents(void) {
    if (gSourceFD < 0) return;
    char buf[4096];
    for (;;) {
        ssize_t n = recv(gSourceFD, buf, sizeof(buf) - 1, MSG_DONTWAIT);
        if (n > 0) {
            buf[n] = '\0';
            id obj = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:buf length:(NSUInteger)n]
                                                     options:0 error:NULL];
            if ([obj isKindOfClass:[NSDictionary class]] &&
                [[(NSDictionary *)obj objectForKey:@"event"] isEqualToString:@"invalidated"]) {
                gSourceInvalidated = YES;
            }
        } else if (n == 0) {
            close(gSourceFD); gSourceFD = -1;
            gSourceInvalidated = YES;
            break;
        } else {
            break;
        }
    }
}

static NSDictionary *connectSourceSelection(int targetPid) {
    if (targetPid <= 1) return nil;
    int fd = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
    if (fd < 0) return nil;
    struct sockaddr_un addr = { .sun_family = AF_UNIX };
    int len = snprintf(addr.sun_path + 1, sizeof(addr.sun_path) - 1, "lumen-actions-%d", targetPid);
    struct ucred peer;
    socklen_t psize = sizeof(peer);
    if (connect(fd, (struct sockaddr *)&addr, (socklen_t)(offsetof(struct sockaddr_un, sun_path) + 1 + len)) != 0 ||
        getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &peer, &psize) != 0 ||
        peer.pid != targetPid || peer.uid != getuid()) {
        close(fd);
        return nil;
    }
    struct pollfd pfd = { .fd = fd, .events = POLLIN };
    if (poll(&pfd, 1, 300) <= 0 || !(pfd.revents & POLLIN)) {
        close(fd);
        return nil;
    }
    char buf[8192];
    ssize_t n = recv(fd, buf, sizeof(buf) - 1, MSG_DONTWAIT);
    if (n <= 0) { close(fd); return nil; }
    buf[n] = '\0';
    id obj = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:buf length:(NSUInteger)n]
                                             options:0 error:NULL];
    if (![obj isKindOfClass:[NSDictionary class]]) { close(fd); return nil; }
    NSDictionary *meta = (NSDictionary *)obj;
    if ([[meta objectForKey:@"count"] intValue] > 0 && ![[meta objectForKey:@"protected"] boolValue]) {
        setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &ActionSendBuffer, sizeof(ActionSendBuffer));
        gSourceFD = fd;
    } else {
        close(fd);
    }
    return meta;
}

// ============================================================================
// Local Ranking & Display Rows
// ============================================================================

static int matchRankForItem(NSString *query, NSDictionary *item) {
    if (![query length]) return 0;
    NSString *q = [query lowercaseString];
    NSString *label = [(NSString *)([item objectForKey:@"label"] ?: @"") lowercaseString];
    NSString *secondary = [(NSString *)([item objectForKey:@"menu_path"] ?: [item objectForKey:@"provider"] ?: @"") lowercaseString];
    NSString *sc = [(NSString *)([item objectForKey:@"shortcut"] ?: @"") lowercaseString];

    if ([label isEqualToString:q] || ([sc length] && [sc isEqualToString:q])) return 0;
    NSCharacterSet *sep = [[NSCharacterSet alphanumericCharacterSet] invertedSet];
    for (NSString *w in [label componentsSeparatedByCharactersInSet:sep]) {
        if ([w length] && [w hasPrefix:q]) return 1;
    }
    for (NSString *w in [secondary componentsSeparatedByCharactersInSet:sep]) {
        if ([w length] && [w hasPrefix:q]) return 1;
    }
    if ([label rangeOfString:q].location != NSNotFound ||
        [secondary rangeOfString:q].location != NSNotFound ||
        [sc rangeOfString:q].location != NSNotFound) return 2;
    return -1;
}

@interface ActionDisplayRow : NSObject {
@public
    BOOL isHeader;
    BOOL isCommand;
    NSString *group;
    NSDictionary *item;
    NSString *itemId;
    NSString *label;
    NSString *subtitle;
    NSString *shortcut;
    NSString *location;
    BOOL enabled;
    BOOL checked;
    BOOL destructive;
    NSInteger rank;
    NSUInteger order;
}
- (BOOL)canReveal;
- (BOOL)canChangeShortcut;
@end

@implementation ActionDisplayRow
- (BOOL)canReveal {
    return isCommand && enabled && [[item objectForKey:@"menu_id"] length];
}
- (BOOL)canChangeShortcut {
    return isCommand && enabled && [[item objectForKey:@"can_change_shortcut"] boolValue];
}
- (void)dealloc {
    [group release]; [item release]; [itemId release];
    [label release]; [subtitle release]; [shortcut release]; [location release];
    [super dealloc];
}
@end

static NSComparisonResult compareActionRows(id a, id b, void *ctx) {
    ActionDisplayRow *ra = a, *rb = b;
    if (ra->rank != rb->rank) return ra->rank < rb->rank ? NSOrderedAscending : NSOrderedDescending;
    if (ra->order != rb->order) return ra->order < rb->order ? NSOrderedAscending : NSOrderedDescending;
    return NSOrderedSame;
}

static NSArray *filterAndGroupActions(NSArray *rawItems, NSString *groupName, NSString *query, BOOL commands) {
    NSMutableArray *matches = [NSMutableArray array];
    for (NSUInteger i = 0; i < [rawItems count]; i++) {
        NSDictionary *dict = [rawItems objectAtIndex:i];
        if (![dict isKindOfClass:[NSDictionary class]]) continue;
        int r = matchRankForItem(query, dict);
        if (r < 0) continue;
        ActionDisplayRow *row = [ActionDisplayRow new];
        row->isHeader = NO;
        row->isCommand = commands;
        row->group = [groupName copy];
        row->item = [dict retain];
        row->itemId = [[dict objectForKey:@"id"] copy];
        row->label = [[dict objectForKey:@"label"] copy] ?: @"";
        NSString *prov = [dict objectForKey:@"provider"];
        NSString *path = [dict objectForKey:@"menu_path"];
        row->enabled = [dict objectForKey:@"enabled"] ? [[dict objectForKey:@"enabled"] boolValue] : YES;
        row->checked = [[dict objectForKey:@"checked"] boolValue];
        row->destructive = [[dict objectForKey:@"destructive"] boolValue];
        row->shortcut = [[dict objectForKey:@"shortcut"] copy] ?: @"";
        row->location = [[dict objectForKey:@"location"] copy] ?: @"";
        NSString *reason = [dict objectForKey:@"disabled_reason"];
        if (!row->enabled && [reason length]) {
            row->subtitle = [[NSString stringWithFormat:@"%@ · %@", ([prov length] ? prov : ([path length] ? path : groupName)), reason] copy];
        } else if ([prov length]) {
            row->subtitle = [prov copy];
        } else if ([path length]) {
            row->subtitle = [path copy];
        } else {
            row->subtitle = [groupName copy];
        }
        row->rank = r;
        row->order = i;
        [matches addObject:row];
        [row release];
    }
    if ([query length]) [matches sortUsingFunction:compareActionRows context:NULL];
    return matches;
}

static void appendGroup(NSMutableArray *rows, NSString *name, NSArray *matched) {
    if (![matched count]) return;
    ActionDisplayRow *hdr = [ActionDisplayRow new];
    hdr->isHeader = YES;
    hdr->group = [name copy];
    hdr->label = [name copy];
    [rows addObject:hdr];
    [hdr release];
    [rows addObjectsFromArray:matched];
}

static NSArray *buildGroupedRows(NSArray *selectionItems, NSArray *appItems, NSString *appName,
                                 NSArray *desktopItems, NSArray *recallItems, NSString *rawQuery,
                                 BOOL includeAssistant, BOOL *outHadCommandMatch,
                                 NSString *preferredHighlightId, NSUInteger *outHighlightRow) {
    NSString *query = [rawQuery stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    NSMutableArray *rows = [NSMutableArray array];

    NSString *appTitle = [appName length] ? appName : @"Application";
    appendGroup(rows, @"Selection", filterAndGroupActions(selectionItems, @"Selection", query, NO));
    appendGroup(rows, appTitle, filterAndGroupActions(appItems, appTitle, query, YES));
    appendGroup(rows, @"Desktop", filterAndGroupActions(desktopItems, @"Desktop", query, YES));

    BOOL hadCommandMatch = ([rows count] > 0);
    if (outHadCommandMatch) *outHadCommandMatch = hadCommandMatch;

    // The broker already matched and ranked these against document contents.
    // They arrive late, so only a preferred identity ever highlights one.
    NSUInteger commandRows = [rows count];
    if ([query length]) appendGroup(rows, @"Recall", filterAndGroupActions(recallItems, @"Recall", @"", NO));

    NSUInteger highlight = NSNotFound;
    if ([preferredHighlightId length]) {
        for (NSUInteger i = 0; i < [rows count]; i++) {
            ActionDisplayRow *r = [rows objectAtIndex:i];
            if (!r->isHeader && r->enabled && [r->itemId isEqualToString:preferredHighlightId]) {
                highlight = i;
                break;
            }
        }
    }
    if (highlight == NSNotFound && [query length]) {
        for (NSUInteger i = 0; i < commandRows; i++) {
            ActionDisplayRow *r = [rows objectAtIndex:i];
            if (!r->isHeader && r->enabled && !r->destructive) {
                highlight = i;
                break;
            }
        }
    }

    if (includeAssistant && [query length]) {
        ActionDisplayRow *hdr = [ActionDisplayRow new];
        hdr->isHeader = YES;
        hdr->group = [@"Assistant" copy];
        hdr->label = [@"Assistant" copy];
        [rows addObject:hdr];
        [hdr release];

        NSString *sub = [NSString stringWithFormat:@"Open “%@” in Assistant", query];
        NSDictionary *asstItem = [NSDictionary dictionaryWithObjectsAndKeys:
            @"assistant:ask_query", @"id",
            @"Ask Assistant…", @"label",
            @"Assistant", @"group",
            sub, @"provider",
            @"Shift+Enter", @"shortcut",
            [NSNumber numberWithBool:YES], @"enabled",
            [NSNumber numberWithBool:NO], @"destructive",
            nil];
        ActionDisplayRow *ar = [ActionDisplayRow new];
        ar->isHeader = NO;
        ar->group = [@"Assistant" copy];
        ar->item = [asstItem retain];
        ar->itemId = [@"assistant:ask_query" copy];
        ar->label = [@"Ask Assistant…" copy];
        ar->subtitle = [sub copy];
        ar->shortcut = [@"Shift+Enter" copy];
        ar->location = [@"local" copy];
        ar->enabled = YES;
        ar->checked = NO;
        ar->destructive = NO;
        ar->rank = 3;
        ar->order = 9999;
        [rows addObject:ar];
        [ar release];

        if ([preferredHighlightId isEqualToString:@"assistant:ask_query"] ||
            (highlight == NSNotFound && !hadCommandMatch)) {
            highlight = [rows count] - 1;
        }
    }

    if (outHighlightRow) *outHighlightRow = highlight;
    return rows;
}

// ============================================================================
// UI Components
// ============================================================================

enum {
    ActionHeaderRowH = 24,
    ActionItemRowH = 44
};

typedef enum {
    AITransformHidden = 0,
    AITransformReview = 1,
    AITransformStreaming = 2,
    AITransformDone = 3,
    AITransformError = 4
} AITransformPhase;

static NSUInteger countWordsInText(NSString *text) {
    if (![text length]) return 0;
    NSArray *parts = [text componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSUInteger count = 0;
    for (NSString *w in parts) {
        if ([w length] > 0) count++;
    }
    return count;
}

static NSUInteger countLinesInText(NSString *text) {
    NSUInteger len = [text length];
    if (!len) return 0;
    NSUInteger lines = 0;
    for (NSUInteger i = 0; i < len; lines++) {
        i = NSMaxRange([text lineRangeForRange:NSMakeRange(i, 0)]);
    }
    return lines;
}

static NSString *formatSelectionDiffBadge(NSString *sourceText, NSString *resultText, BOOL isCaret) {
    NSUInteger resWords = countWordsInText(resultText);
    if (isCaret || ![sourceText length]) {
        return [NSString stringWithFormat:@"Proposed Text · +%lu %@",
                (unsigned long)resWords, (resWords == 1 ? @"word" : @"words")];
    }
    NSUInteger srcWords = countWordsInText(sourceText);
    if (srcWords == 0) {
        return [NSString stringWithFormat:@"0 → %lu %@",
                (unsigned long)resWords, (resWords == 1 ? @"word" : @"words")];
    }
    long pct = lround(((double)resWords - (double)srcWords) * 100.0 / (double)srcWords);
    NSString *pctPart = nil;
    if (pct < 0) pctPart = [NSString stringWithFormat:@"−%ld%%", -pct];
    else if (pct > 0) pctPart = [NSString stringWithFormat:@"+%ld%%", pct];
    else pctPart = @"0%";
    return [NSString stringWithFormat:@"%lu → %lu words · %@",
            (unsigned long)srcWords, (unsigned long)resWords, pctPart];
}

static BOOL copyTextViaWaylandClipboard(NSString *text) {
    if (!text) return NO;
    int pipefd[2];
    if (pipe2(pipefd, O_CLOEXEC) != 0) return NO;
    pid_t pid = fork();
    if (pid == 0) {
        dup2(pipefd[0], STDIN_FILENO);
        int dn = open("/dev/null", O_WRONLY | O_CLOEXEC);
        if (dn >= 0) { dup2(dn, STDOUT_FILENO); dup2(dn, STDERR_FILENO); }
        char *const argv[] = {"/usr/bin/wl-copy", "--type", "text/plain;charset=utf-8", NULL};
        execv(argv[0], argv);
        _exit(127);
    }
    close(pipefd[0]);
    if (pid <= 0) {
        close(pipefd[1]);
        return NO;
    }
    const char *u8 = [text UTF8String] ?: "";
    size_t rem = strlen(u8), off = 0;
    while (off < rem) {
        ssize_t w = write(pipefd[1], u8 + off, rem - off);
        if (w < 0 && errno == EINTR) continue;
        if (w <= 0) break;
        off += (size_t)w;
    }
    close(pipefd[1]);
    int st = 0;
    waitpid(pid, &st, 0);
    return WIFEXITED(st) && WEXITSTATUS(st) == 0;
}

@class ActionsView;

@interface AIPreviewTextView : NSTextView
@end

@implementation AIPreviewTextView
- (NSString *)accessibilityLabel {
    NSString *s = [self string];
    return [s length] ? s : @"Proposed text preview";
}
- (id)accessibilityValue {
    return [self string] ?: @"";
}
@end

@interface ActionsList : LMRowList {
@public
    NSArray *rows;
    NSArray *keys;
    NSUInteger maxFooterButtons;
    NSUInteger highlighted;
    NSUInteger pressedRow;
    id owner;
}
- (void)reloadRows:(NSArray *)newRows highlighted:(NSUInteger)hl;
- (CGFloat)contentHeight;
- (NSRect)rectForRow:(NSUInteger)i;
@end

@interface ActionsView : NSView <NSTextFieldDelegate> {
@public
    CGFloat headerH;
    LMBarField *search;
    LMScrollView *scroll;
    ActionsList *list;
    NSTextField *emptyLabel;
    LMBarButton *clearButton;
    LMBarButton *revealButton;
    LMBarButton *shortcutButton;
    NSTextField *footerLabel;
    NSString *highlightedId;
    int recallSeq;
    BOOL committing;
    BOOL waitingForResult;
    BOOL waitingForPreview;
    BOOL showingReview;
    BOOL closingAfterPreview;
    NSTimeInterval launchedAt;
    NSDictionary *pendingOnlineAction;
    NSString *pendingOnlineText;
    uint64_t pendingOnlineRev;
    NSString *pendingGeneratedText;
    uint64_t pendingGeneratedRev;
    BOOL pendingGeneratedCanReplace;
    NSTimer *pollTimer;

    // Inline "Help Me Write" Transform Review & Diff Card
    AITransformPhase aiPhase;
    NSDictionary *aiActionItem;
    NSString *aiSourceText;
    NSMutableString *aiResultText;
    NSString *aiErrorText;
    NSString *aiRequestId;
    NSString *aiSentInstruction;
    uint64_t aiRevision;
    BOOL aiEditable;
    BOOL aiIsCaret;
    BOOL aiIsOnline;
    BOOL aiSourceChanged;
    NSUInteger aiReqCounter;

    NSTextField *aiTitleLabel;
    NSTextField *aiProviderLabel;
    LMBarField *aiInstructionField;
    LMLoadingIndicator *aiLoading;
    NSTextField *aiDiffBadgeLabel;
    LMSegments *aiViewModeSegments;
    LMScrollView *aiPreviewScroll;
    NSTextView *aiPreviewText;
    LMBarButton *aiGenerateBtn;
    LMBarButton *aiReplaceBtn;
    LMBarButton *aiInsertBelowBtn;
    LMBarButton *aiCopyBtn;
    LMBarButton *aiOpenEditorBtn;
    LMBarButton *aiOpenAssistantBtn;
    LMBarButton *aiCancelBtn;
}
- (void)buildUI;
- (void)layoutUI;
- (void)updateFooter;
- (void)rebuildListPreservingId:(NSString *)keepId;
- (void)refreshAppearance:(NSNotification *)note;
- (void)activateRow:(NSUInteger)idx;
- (BOOL)handleKey:(NSEvent *)event;
- (void)showReadOnlyPreviewTitle:(NSString *)title body:(NSString *)body exitOnClose:(BOOL)exitAfter;
- (void)transferReviewed:(LMReview *)sheet;
- (void)generatedReviewed:(LMReview *)sheet;
- (void)keepResult:(NSString *)text reason:(NSString *)reason;
- (void)previewClosed:(LMReview *)sheet;
- (void)enterAITransformCard:(NSDictionary *)item sourceText:(NSString *)srcText revision:(uint64_t)rev;
- (void)updateAITransformUI;
- (void)refreshAIPreviewContent;
- (void)aiStartGeneration:(id)sender;
- (void)aiCommitReplace:(id)sender;
- (void)aiCommitInsertBelow:(id)sender;
- (void)aiCopyResult:(id)sender;
- (void)aiOpenInEditor:(id)sender;
- (void)aiOpenInAssistant:(id)sender;
- (void)aiCancelCard:(id)sender;
- (void)aiSegmentChanged:(id)sender;
@end

@implementation ActionsList
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        highlighted = NSNotFound;
        pressedRow = NSNotFound;
        [self setTracksHoveredRow:YES];
    }
    return self;
}
- (void)dealloc {
    [rows release]; [keys release];
    [super dealloc];
}
- (CGFloat)rowTop:(NSUInteger)i {
    CGFloat y = 0;
    for (NSUInteger k = 0; k < i && k < [rows count]; k++) {
        ActionDisplayRow *r = [rows objectAtIndex:k];
        y += r->isHeader ? ActionHeaderRowH : ActionItemRowH;
    }
    return y;
}
- (CGFloat)contentHeight {
    return [self rowTop:[rows count]];
}
- (NSRect)rectForRow:(NSUInteger)i {
    if (i >= [rows count]) return NSZeroRect;
    ActionDisplayRow *r = [rows objectAtIndex:i];
    CGFloat h = r->isHeader ? ActionHeaderRowH : ActionItemRowH;
    return NSMakeRect(0, [self rowTop:i], NSWidth([self bounds]), h);
}
- (NSUInteger)indexAtPoint:(NSPoint)p {
    for (NSUInteger i = 0; i < [rows count]; i++) {
        if (NSPointInRect(p, [self rectForRow:i])) return i;
    }
    return NSNotFound;
}
- (void)reloadRows:(NSArray *)newRows highlighted:(NSUInteger)hl {
    [rows release];
    rows = [newRows retain];
    maxFooterButtons = 0;
    NSMutableArray *newKeys = [NSMutableArray arrayWithCapacity:[rows count]];
    for (NSUInteger i = 0; i < [rows count]; i++) {
        ActionDisplayRow *r = [rows objectAtIndex:i];
        NSUInteger buttons = [r canReveal] + [r canChangeShortcut];
        maxFooterButtons = MAX(maxFooterButtons, buttons);
        [newKeys addObject:r->isHeader ? [NSString stringWithFormat:@"hdr:%lu:%@", (unsigned long)i, r->group]
                                       : (r->itemId ?: [NSString stringWithFormat:@"row:%lu", (unsigned long)i])];
    }
    [keys release];
    keys = [newKeys retain];
    highlighted = hl;
    [self publishRows:keys selected:(hl != NSNotFound && hl < [keys count]) ? [keys objectAtIndex:hl] : nil];
    [self setNeedsDisplay:YES];
}
- (NSString *)accessibilityLabel { return @"Actions"; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [rows count]) return nil;
    ActionDisplayRow *r = [rows objectAtIndex:i];
    if (r->isHeader) return r->group;
    NSString *avail = r->enabled ? @"Available" : @"Unavailable";
    NSMutableString *desc = [NSMutableString stringWithFormat:@"%@, %@, %@, %@", r->group, r->label, avail, r->subtitle];
    if ([r->shortcut length]) [desc appendFormat:@", %@", r->shortcut];
    if ([r canReveal]) [desc appendString:@", Ctrl+Enter to reveal in menu"];
    if ([r canChangeShortcut]) [desc appendString:@", Ctrl+Shift+Enter to change shortcut"];
    return desc;
}
- (BOOL)selectRow:(NSUInteger)i {
    if (i >= [rows count]) return NO;
    ActionDisplayRow *r = [rows objectAtIndex:i];
    if (r->isHeader || !r->enabled) return NO;
    highlighted = i;
    ActionsView *av = owner;
    if (av) {
        [av->highlightedId release];
        av->highlightedId = [r->itemId copy];
        [av updateFooter];
    }
    [self publishRows:keys selected:[keys objectAtIndex:i]];
    [self scrollRectToVisible:[self rectForRow:i]];
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i {
    if (![self selectRow:i]) return NO;
    [(ActionsView *)owner activateRow:i];
    return YES;
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger i = [self indexAtPoint:p];
    pressedRow = NSNotFound;
    if (i != NSNotFound && i < [rows count]) {
        ActionDisplayRow *r = [rows objectAtIndex:i];
        if (!r->isHeader && r->enabled) {
            pressedRow = i;
            [self selectRow:i];
        }
    }
}
- (void)mouseUp:(NSEvent *)event {
    NSUInteger armed = pressedRow;
    pressedRow = NSNotFound;
    if (armed == NSNotFound) return;
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    NSUInteger i = [self indexAtPoint:p];
    if (i == armed && i < [rows count]) {
        ActionDisplayRow *r = [rows objectAtIndex:i];
        if (!r->isHeader && r->enabled) {
            [(ActionsView *)owner activateRow:i];
        }
    }
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    for (NSUInteger i = 0; i < [rows count]; i++) {
        NSRect row = [self rectForRow:i];
        if (!NSIntersectsRect(row, dirty)) continue;
        ActionDisplayRow *r = [rows objectAtIndex:i];
        if (r->isHeader) {
            LMDrawLabel([r->group uppercaseString],
                        NSMakeRect(LMSpace3 + 4.0, NSMinY(row) + 6, NSWidth(row) - 2 * LMSpace3 - 4.0, 14),
                        LMFontWeight(11, LMTypeSemiBoldWeight), LMRawColor(p.muted));
            continue;
        }
        BOOL isHL = (highlighted == i) && r->enabled;
        if (isHL) {
            NSRect bg = NSInsetRect(row, 4, 2);
            NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:bg xRadius:LMRadiusSelection yRadius:LMRadiusSelection];
            [LMRawColor(p.accentSoft) setFill];
            [bp fill];
            [LMRawColor(p.accentBorder) setStroke];
            [bp setLineWidth:LMStrokeRule];
            [bp stroke];
            CGFloat barInset = 8.0;
            NSRect bar = NSMakeRect(NSMinX(bg) + 2, NSMinY(bg) + barInset, LMStrokeFocus, NSHeight(bg) - 2 * barInset);
            [LMRawColor(p.accentText) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:bar xRadius:LMStrokeFocus / 2.0 yRadius:LMStrokeFocus / 2.0] fill];
        } else if (lmTracksHover && i == lmHoverRow && r->enabled && [[self window] isKeyWindow]) {
            NSRect bg = NSInsetRect(row, 4, 2);
            [[LMRawColor(p.ink) colorWithAlphaComponent:LMOpacityHover] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:bg xRadius:LMRadiusSelection yRadius:LMRadiusSelection] fill];
        }
        CGFloat leftX = LMSpace3 + 4.0;
        CGFloat scW = 0;
        if ([r->shortcut length]) {
            NSDictionary *sa = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFontWeight(11, LMTypeRegularWeight), NSFontAttributeName,
                LMRawColor(r->enabled ? (isHL ? p.accentText : p.muted) : p.disabledText), NSForegroundColorAttributeName, nil];
            NSSize ssz = [r->shortcut sizeWithAttributes:sa];
            scW = ceil(ssz.width) + 10.0;
            [r->shortcut drawAtPoint:NSMakePoint(NSWidth(row) - LMSpace3 - ceil(ssz.width), NSMinY(row) + 9)
                      withAttributes:sa];
        }
        NSString *displayTitle = r->checked ? [@"✓ " stringByAppendingString:r->label] : r->label;
        unsigned int titleColor = r->enabled ? (isHL ? p.accentText : p.ink) : p.disabledText;
        CGFloat titleW = MAX(60.0, NSWidth(row) - leftX - scW - LMSpace3);
        LMDrawLabel(displayTitle, NSMakeRect(leftX, NSMinY(row) + 7, titleW, LMTypeLabelHeight + 2),
                    LMFontWeight(LMTypeLabelSize, LMTypeMediumWeight), LMRawColor(titleColor));
        unsigned int subColor = !r->enabled ? p.disabledText
            : ([r->location isEqualToString:@"online"] ? p.warning : p.muted);
        LMDrawLabel(r->subtitle, NSMakeRect(leftX, NSMinY(row) + 25, MAX(60.0, NSWidth(row) - leftX - LMSpace3), LMTypeCaptionHeight + 2),
                    LMFontWeight(LMTypeCaptionSize, LMTypeRegularWeight), LMRawColor(subColor));
    }
}
@end

@interface ActionsWindow : LMUtilityWindow
@end
@implementation ActionsWindow
- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSKeyDown && ![LMReview activeIn:self] &&
        [(ActionsView *)[self contentView] handleKey:event]) return;
    [super sendEvent:event];
}
@end

@implementation ActionsView
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        launchedAt = [NSDate timeIntervalSinceReferenceDate];
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:self selector:@selector(refreshAppearance:)
            name:LMAppearanceDidChangeNotification object:nil];
        [nc addObserver:self selector:@selector(refreshAppearance:)
            name:GSThemeDidActivateNotification object:nil];
        pollTimer = [[NSTimer scheduledTimerWithTimeInterval:0.02 target:self
            selector:@selector(pollIPC:) userInfo:nil repeats:YES] retain];
    }
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [pollTimer invalidate]; [pollTimer release];
    [highlightedId release];
    [pendingOnlineAction release]; [pendingOnlineText release];
    [pendingGeneratedText release];
    [aiActionItem release];
    [aiSourceText release];
    [aiResultText release];
    [aiErrorText release];
    [aiRequestId release];
    [aiSentInstruction release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.windowBg) setFill];
    NSRectFill([self bounds]);
    NSView *framedScroll = (aiPhase != AITransformHidden) ? (NSView *)aiPreviewScroll : (NSView *)scroll;
    if (framedScroll && ![framedScroll isHidden]) {
        NSRect card = NSInsetRect([framedScroll frame], -LMStrokeRule * 0.5, -LMStrokeRule * 0.5);
        NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:card
            xRadius:LMRadiusControl yRadius:LMRadiusControl];
        [LMRawColor(p.controlBg) setFill];
        [path fill];
        [LMRawColor(p.border) setStroke];
        [path setLineWidth:LMStrokeRule];
        [path stroke];
    }
    if (revealButton && (![revealButton isHidden] || ![shortcutButton isHidden])) {
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(LMTypeCaptionSize, LMTypeMediumWeight), NSFontAttributeName,
            LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
        for (LMBarButton *button in [NSArray arrayWithObjects:revealButton, shortcutButton, nil]) {
            if ([button isHidden]) continue;
            NSString *key = button == revealButton ? @"Ctrl+Enter" : @"Ctrl+Shift+Enter";
            NSRect frame = [button frame];
            CGFloat x = round(NSMidX(frame) - [key sizeWithAttributes:attrs].width / 2);
            [key drawAtPoint:NSMakePoint(x, NSMaxY(frame)) withAttributes:attrs];
        }
    }
}
- (CGFloat)layoutFooterButtons:(NSRect)area {
    // Keep the list still while moving through these results. A press on the
    // last row must not move it out from under the pointer before release.
    if (!list->maxFooterButtons) return LMSizeTarget;
    CGFloat revealW = [revealButton fittingSize].width;
    CGFloat shortcutW = [shortcutButton fittingSize].width;
    BOOL stack = list->maxFooterButtons == 2 && revealW + LMSpace2 + shortcutW > NSWidth(area);
    CGFloat rowH = LMSizeTarget + LMTypeCaptionHeight;
    CGFloat height = stack ? 2 * rowH + LMSpace2 : rowH;
    NSRect frame = NSMakeRect(NSMinX(area), NSMaxY(area) - height, NSWidth(area), LMSizeTarget);
    if ([revealButton isHidden] || [shortcutButton isHidden]) {
        frame.origin.y += (height - rowH) / 2;
        [revealButton setFrame:frame];
        [shortcutButton setFrame:frame];
    } else if (stack) {
        [revealButton setFrame:frame];
        [shortcutButton setFrame:NSOffsetRect(frame, 0, rowH + LMSpace2)];
    } else {
        CGFloat width = floor((NSWidth(area) - LMSpace2 + revealW - shortcutW) / 2);
        BOOL rtl = LMViewIsRTL(self);
        frame.size.width = width;
        [revealButton setFrame:LMLogicalRect(area, frame, rtl)];
        frame.origin.x += width + LMSpace2;
        frame.size.width = NSMaxX(area) - NSMinX(frame);
        [shortcutButton setFrame:LMLogicalRect(area, frame, rtl)];
    }
    return height;
}
- (void)layoutUI {
    CGFloat w = NSWidth([self bounds]), h = NSHeight([self bounds]);
    CGFloat pad = LMSpace3;
    CGFloat topY = headerH + pad;
    CGFloat colW = MAX(200.0, w - 2 * pad);

    if (aiPhase != AITransformHidden) {
        CGFloat y = topY;
        [aiTitleLabel setFrame:NSMakeRect(pad, y, colW, 18)];
        y += 19;
        [aiProviderLabel setFrame:NSMakeRect(pad, y, colW, 16)];
        y += 20;
        [aiInstructionField setFrame:NSMakeRect(pad, y, colW, LMSizeTarget)];
        y += LMSizeTarget + 6;

        if (aiPhase == AITransformStreaming) {
            [aiLoading setFrame:NSMakeRect(pad, y, 18, 18)];
            [aiDiffBadgeLabel setFrame:NSMakeRect(pad + 24, y, MAX(80.0, colW - 24), 18)];
        } else {
            [aiDiffBadgeLabel setFrame:NSMakeRect(pad, y, colW, 18)];
        }
        y += 22;

        BOOL showSegs = (aiPhase == AITransformDone && !aiIsCaret && [aiSourceText length] > 0 && [aiResultText length] > 0);
        [aiViewModeSegments setHidden:!showSegs];
        if (showSegs) {
            [aiViewModeSegments setFrame:NSMakeRect(pad, y, colW, LMSizeTarget)];
            y += LMSizeTarget + 6;
        }

        BOOL twoFooterRows = (aiPhase == AITransformDone);
        CGFloat footerTotalH = twoFooterRows ? (2 * LMSizeTarget + 6 + pad) : (LMSizeTarget + pad);
        CGFloat previewH = MAX(64.0, h - footerTotalH - y - 6);
        [aiPreviewScroll setFrame:NSMakeRect(pad, y, colW, previewH)];
        NSSize pcs = [aiPreviewScroll contentSize];
        [aiPreviewText setMinSize:NSMakeSize(pcs.width, pcs.height)];
        [aiPreviewText setMaxSize:NSMakeSize(pcs.width, 100000.0)];
        [[aiPreviewText textContainer] setContainerSize:NSMakeSize(MAX(80.0, pcs.width - 8.0), 100000.0)];
        [aiPreviewText setFrame:NSMakeRect(0, 0, pcs.width, MAX(pcs.height, NSHeight([aiPreviewText frame])))];
        [aiPreviewText sizeToFit];

        CGFloat row1Y = h - footerTotalH;
        CGFloat row2Y = row1Y + LMSizeTarget + 6;

        if (aiPhase == AITransformReview || aiPhase == AITransformError) {
            CGFloat cancelW = 92.0;
            CGFloat genW = MAX(100.0, colW - cancelW - 8.0);
            [aiCancelBtn setFrame:NSMakeRect(pad, row1Y, cancelW, LMSizeTarget)];
            [aiGenerateBtn setFrame:NSMakeRect(pad + cancelW + 8.0, row1Y, genW, LMSizeTarget)];
        } else if (aiPhase == AITransformStreaming) {
            [aiCancelBtn setFrame:NSMakeRect(pad, row1Y, colW, LMSizeTarget)];
        } else if (aiPhase == AITransformDone) {
            if (aiEditable && !aiSourceChanged) {
                if (!aiIsCaret) {
                    CGFloat repW = floor((colW - 8.0) * 0.54);
                    CGFloat insW = colW - repW - 8.0;
                    [aiReplaceBtn setFrame:NSMakeRect(pad, row1Y, repW, LMSizeTarget)];
                    [aiInsertBelowBtn setFrame:NSMakeRect(pad + repW + 8.0, row1Y, insW, LMSizeTarget)];

                    CGFloat copyW = 74.0;
                    CGFloat canW = 64.0;
                    CGFloat asstW = MAX(100.0, colW - copyW - canW - 12.0);
                    [aiCopyBtn setFrame:NSMakeRect(pad, row2Y, copyW, LMSizeTarget)];
                    [aiOpenAssistantBtn setFrame:NSMakeRect(pad + copyW + 6.0, row2Y, asstW, LMSizeTarget)];
                    [aiCancelBtn setFrame:NSMakeRect(pad + copyW + 6.0 + asstW + 6.0, row2Y, canW, LMSizeTarget)];
                } else {
                    CGFloat repW = floor((colW - 8.0) * 0.61);
                    CGFloat copyW = colW - repW - 8.0;
                    [aiReplaceBtn setFrame:NSMakeRect(pad, row1Y, repW, LMSizeTarget)];
                    [aiCopyBtn setFrame:NSMakeRect(pad + repW + 8.0, row1Y, copyW, LMSizeTarget)];

                    CGFloat canW = 72.0;
                    CGFloat asstW = MAX(100.0, colW - canW - 8.0);
                    [aiOpenAssistantBtn setFrame:NSMakeRect(pad, row2Y, asstW, LMSizeTarget)];
                    [aiCancelBtn setFrame:NSMakeRect(pad + asstW + 8.0, row2Y, canW, LMSizeTarget)];
                }
            } else {
                CGFloat halfW = floor((colW - 8.0) * 0.5);
                [aiCopyBtn setFrame:NSMakeRect(pad, row1Y, halfW, LMSizeTarget)];
                [aiOpenEditorBtn setFrame:NSMakeRect(pad + halfW + 8.0, row1Y, colW - halfW - 8.0, LMSizeTarget)];

                CGFloat canW = 72.0;
                CGFloat asstW = MAX(100.0, colW - canW - 8.0);
                [aiOpenAssistantBtn setFrame:NSMakeRect(pad, row2Y, asstW, LMSizeTarget)];
                [aiCancelBtn setFrame:NSMakeRect(pad + asstW + 8.0, row2Y, canW, LMSizeTarget)];
            }
        }
        [self setNeedsDisplay:YES];
        return;
    }

    [search setFrame:NSMakeRect(pad, topY, colW, 34)];
    CGFloat noticeH = [[gSelectionMeta objectForKey:@"protected"] boolValue] ? 24 : 0;
    CGFloat footerH = noticeH + LMSpace3 + [self layoutFooterButtons:NSMakeRect(pad, 0, colW, h - noticeH - LMSpace2)];
    CGFloat listY = topY + 42;
    CGFloat listH = MAX(80.0, h - footerH - listY);
    NSRect sf = NSMakeRect(pad, listY, colW, listH);
    [scroll setFrame:sf];
    NSSize cs = [scroll contentSize];
    CGFloat ch = MAX(cs.height, [list contentHeight]);
    [list setFrameSize:NSMakeSize(cs.width, ch)];

    CGFloat emptyY = listY + floor((listH - 68) * 0.5);
    [emptyLabel setFrame:NSMakeRect(pad + LMSpace2, emptyY, colW - 2 * LMSpace2, 22)];
    if ([scroll isHidden]) {
        [clearButton setFrame:NSMakeRect(pad + floor((colW - 120) * 0.5), emptyY + 30, 120, LMSizeTarget)];
        [footerLabel setFrame:NSMakeRect(pad, h - 24, colW, 18)];
    } else if (![clearButton isHidden]) {
        [clearButton setFrame:NSMakeRect(w - pad - 108, h - 29, 108, 24)];
        [footerLabel setFrame:NSMakeRect(pad, h - 24, MAX(60.0, colW - 114), 18)];
    } else {
        [footerLabel setFrame:NSMakeRect(pad, h - 24, colW, 18)];
    }
    [self setNeedsDisplay:YES];
}
- (void)refreshAppearance:(NSNotification *)note {
    LMAppearanceRefresh();
    LMPalette p = LMPaletteCurrent();
    if ([self window]) [[self window] setBackgroundColor:LMRawColor(p.windowBg)];
    [search setDrawsBackground:YES];
    [search setTextColor:LMRawColor(p.ink)];
    [search setBackgroundColor:LMRawColor(p.controlBg)];
    LMSyncTextFieldEditor(search);
    [search setNeedsDisplay:YES];
    [emptyLabel setTextColor:LMRawColor(p.muted)];
    [clearButton configure:@"Clear Search" label:@"Clear Search" selected:NO palette:p];
    [revealButton configure:@"Reveal in Menu" label:@"Reveal in Menu" selected:NO palette:p];
    [shortcutButton configure:@"Change Shortcut…" label:@"Change Shortcut…" selected:NO palette:p];
    BOOL isProtected = [[gSelectionMeta objectForKey:@"protected"] boolValue];
    [footerLabel setTextColor:LMRawColor(isProtected ? p.warning : p.muted)];
    if (list && aiPhase == AITransformHidden) [self layoutUI];
    [list setNeedsDisplay:YES];

    if (aiTitleLabel) {
        [aiTitleLabel setTextColor:LMRawColor(p.ink)];
        [aiProviderLabel setTextColor:LMRawColor(aiIsOnline ? p.warning : p.muted)];
        [aiInstructionField setDrawsBackground:YES];
        [aiInstructionField setTextColor:LMRawColor(p.ink)];
        [aiInstructionField setBackgroundColor:LMRawColor(p.controlBg)];
        LMSyncTextFieldEditor(aiInstructionField);
        [aiInstructionField setNeedsDisplay:YES];
        [aiPreviewText setBackgroundColor:LMRawColor(p.controlBg)];
        [aiPreviewText setTextColor:LMRawColor(p.ink)];
        if (aiPhase != AITransformHidden) {
            [self updateAITransformUI];
            [self refreshAIPreviewContent];
        }
    }
    [self setNeedsDisplay:YES];
}
- (void)updateFooter {
    BOOL isProtected = [[gSelectionMeta objectForKey:@"protected"] boolValue];
    ActionDisplayRow *row = list->highlighted < [list->rows count]
        ? [list->rows objectAtIndex:list->highlighted] : nil;
    BOOL reveal = [row canReveal] && aiPhase == AITransformHidden;
    BOOL change = [row canChangeShortcut] && aiPhase == AITransformHidden;
    BOOL wasPair = ![revealButton isHidden] && ![shortcutButton isHidden];
    id focus = [[self window] firstResponder];
    if (aiPhase == AITransformHidden && ((focus == revealButton && !reveal) ||
                                          (focus == shortcutButton && !change)))
        [[self window] makeFirstResponder:search];
    [revealButton setHidden:!reveal];
    [shortcutButton setHidden:!change];
    if (wasPair != (reveal && change)) [self layoutUI];
    [self setNeedsDisplay:YES];
    [footerLabel setHidden:((reveal || change) && !isProtected) || aiPhase != AITransformHidden];
    NSArray *types = [gSelectionMeta objectForKey:@"types"];
    NSString *msg = @"Escape to cancel";
    if (isProtected) {
        msg = @"Protected field — selection hidden";
    } else if ([types containsObject:@"date"]) {
        msg = @"Selected date · On this device";
    } else if ([types containsObject:@"email"]) {
        msg = @"Selected email · On this device";
    } else if ([types containsObject:@"terminal_error"]) {
        msg = @"Selected error · On this device";
    } else if ([types containsObject:@"word"]) {
        msg = @"Selected word · On this device";
    } else if ([types containsObject:@"caret"] && [gSelectionActions count] > 0) {
        msg = @"Insertion point · Escape to cancel";
    } else if ([types containsObject:@"text"] && [[gSelectionMeta objectForKey:@"count"] intValue] > 0) {
        msg = @"Selected text · On this device";
    }
    [footerLabel setStringValue:msg];
}
- (void)rebuildListPreservingId:(NSString *)keepId {
    NSString *query = [search stringValue] ?: @"";
    NSString *trimmed = [query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    NSUInteger hl = NSNotFound;
    BOOL hadCommandMatch = NO;
    NSArray *rows = buildGroupedRows(gSelectionActions, gAppActions, gAppName, gDesktopActions, gRecallActions,
                                     query, gAssistantAvailable, &hadCommandMatch, keepId, &hl);
    [highlightedId release];
    highlightedId = nil;
    if (hl != NSNotFound && hl < [rows count]) {
        ActionDisplayRow *r = [rows objectAtIndex:hl];
        highlightedId = [r->itemId copy];
    }
    [list reloadRows:rows highlighted:hl];
    [self updateFooter];
    BOOL empty = ([rows count] == 0);
    [scroll setHidden:empty];
    [emptyLabel setHidden:!empty];
    [clearButton setHidden:!empty && (hadCommandMatch || ![trimmed length])];
    [self layoutUI];
    if (hl != NSNotFound) [list scrollRectToVisible:[list rectForRow:hl]];
    else [scroll scrollPoint:NSZeroPoint];
}
- (void)requestRecall {
    sendBrokerJSON([NSDictionary dictionaryWithObjectsAndKeys:
        @"recall_query", @"op",
        [[[search stringValue] copy] autorelease] ?: @"", @"query",
        [NSNumber numberWithInt:recallSeq], @"seq", nil]);
}
- (void)queryChanged {
    // Drop results of the previous query at once so none can be opened by mistake.
    recallSeq++;
    [gRecallActions release];
    gRecallActions = nil;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(requestRecall) object:nil];
    NSString *dense = [[[search stringValue] componentsSeparatedByCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] componentsJoinedByString:@""];
    if (gRecallAvailable && [dense length] >= 3) {
        [self performSelector:@selector(requestRecall) withObject:nil afterDelay:0.12];
    }
    [self rebuildListPreservingId:nil];
}
- (void)controlTextDidChange:(NSNotification *)note {
    if ([note object] == search && aiPhase == AITransformHidden) [self queryChanged];
}
- (void)clearSearch:(id)sender {
    [search setStringValue:@""];
    [self queryChanged];
    [[self window] makeFirstResponder:search];
}
- (void)exitCleanly {
    committing = YES;
    if (aiPhase == AITransformStreaming) {
        sendBrokerJSON([NSDictionary dictionaryWithObject:@"ai_transform_cancel" forKey:@"op"]);
    }
    if (gSourceFD >= 0) { close(gSourceFD); gSourceFD = -1; }
    [[self window] orderOut:nil];
    _exit(0);
}
- (void)checkAISourceValidity {
    if (aiPhase == AITransformHidden || aiSourceChanged) return;
    drainSourceEvents();
    if (gSourceInvalidated || gSourceFD < 0) {
        aiSourceChanged = YES;
        if (aiPhase == AITransformDone) {
            [self updateAITransformUI];
        }
    }
}
- (void)refreshAIPreviewContent {
    if (!aiPreviewText) return;
    LMPalette p = LMPaletteCurrent();
    NSTextStorage *ts = [aiPreviewText textStorage];
    NSDictionary *bodyAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(LMTypeBodySize, NO), NSFontAttributeName,
        LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
    NSDictionary *mutedAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(LMTypeCaptionSize, NO), NSFontAttributeName,
        LMRawColor(p.muted), NSForegroundColorAttributeName, nil];

    if (aiPhase == AITransformReview) {
        NSString *dest = [aiActionItem objectForKey:@"destination"] ?: ([aiActionItem objectForKey:@"provider"] ?: @"Assistant");
        if (aiIsCaret) {
            NSString *hint = aiIsOnline
                ? [NSString stringWithFormat:@"Destination: %@\n\nNothing leaves this device until you choose Generate. Describe what to write above and press Return.", dest]
                : @"Describe what to draft at the cursor above and press Return (Generate).";
            NSAttributedString *as = [[[NSAttributedString alloc] initWithString:hint attributes:mutedAttrs] autorelease];
            [ts setAttributedString:as];
        } else {
            NSString *header = [NSString stringWithFormat:@"Destination: %@\nExact selected text to send:\n\n", dest];
            NSMutableAttributedString *mas = [[[NSMutableAttributedString alloc] initWithString:header attributes:mutedAttrs] autorelease];
            NSAttributedString *src = [[[NSAttributedString alloc] initWithString:(aiSourceText ?: @"") attributes:bodyAttrs] autorelease];
            [mas appendAttributedString:src];
            [ts setAttributedString:mas];
        }
    } else if (aiPhase == AITransformError) {
        NSString *errBody = [NSString stringWithFormat:@"%@\n\nYour selection was kept unchanged.",
                             ([aiErrorText length] ? aiErrorText : @"Something went wrong before the answer was finished. Try again.")];
        NSAttributedString *as = [[[NSAttributedString alloc] initWithString:errBody attributes:bodyAttrs] autorelease];
        [ts setAttributedString:as];
    } else if (aiPhase == AITransformStreaming) {
        NSString *cur = [aiResultText length] ? (NSString *)aiResultText : @"";
        NSAttributedString *as = [[[NSAttributedString alloc] initWithString:cur attributes:bodyAttrs] autorelease];
        [ts setAttributedString:as];
    } else if (aiPhase == AITransformDone) {
        NSInteger mode = [aiViewModeSegments isHidden] ? 0 : [aiViewModeSegments selectedIndex];
        if (mode == 2 && [aiSourceText length]) {
            NSAttributedString *as = [[[NSAttributedString alloc] initWithString:aiSourceText attributes:bodyAttrs] autorelease];
            [ts setAttributedString:as];
        } else if (mode == 1 && [aiSourceText length]) {
            NSDictionary *delAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(LMTypeBodySize, NO), NSFontAttributeName,
                LMRawColor(p.muted), NSForegroundColorAttributeName,
                [NSNumber numberWithInt:NSUnderlineStyleSingle], NSStrikethroughStyleAttributeName, nil];
            NSDictionary *addAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
                LMFontWeight(LMTypeBodySize, LMTypeMediumWeight), NSFontAttributeName,
                LMRawColor(p.accentText), NSForegroundColorAttributeName, nil];
            NSMutableAttributedString *mas = [[[NSMutableAttributedString alloc] init] autorelease];
            NSArray *srcLines = [aiSourceText componentsSeparatedByString:@"\n"];
            NSArray *resLines = [((NSString *)aiResultText ?: @"") componentsSeparatedByString:@"\n"];
            NSUInteger maxL = MAX([srcLines count], [resLines count]);
            for (NSUInteger i = 0; i < maxL; i++) {
                NSString *sl = (i < [srcLines count]) ? [srcLines objectAtIndex:i] : nil;
                NSString *rl = (i < [resLines count]) ? [resLines objectAtIndex:i] : nil;
                if (sl && rl && [sl isEqualToString:rl]) {
                    NSString *same = [NSString stringWithFormat:@"  %@%@", sl, (i + 1 < maxL ? @"\n" : @"")];
                    [mas appendAttributedString:[[[NSAttributedString alloc] initWithString:same attributes:bodyAttrs] autorelease]];
                } else {
                    if (sl != nil && ([sl length] > 0 || rl == nil)) {
                        NSString *rem = [NSString stringWithFormat:@"− %@\n", sl];
                        [mas appendAttributedString:[[[NSAttributedString alloc] initWithString:rem attributes:delAttrs] autorelease]];
                    }
                    if (rl != nil && ([rl length] > 0 || sl == nil)) {
                        NSString *add = [NSString stringWithFormat:@"+ %@%@", rl, (i + 1 < maxL ? @"\n" : @"")];
                        [mas appendAttributedString:[[[NSAttributedString alloc] initWithString:add attributes:addAttrs] autorelease]];
                    }
                }
            }
            [ts setAttributedString:mas];
        } else {
            NSAttributedString *as = [[[NSAttributedString alloc] initWithString:((NSString *)aiResultText ?: @"") attributes:bodyAttrs] autorelease];
            [ts setAttributedString:as];
        }
    }
    [aiPreviewText sizeToFit];
    [aiPreviewText setNeedsDisplay:YES];
}
- (void)updateAITransformUI {
    LMPalette p = LMPaletteCurrent();
    BOOL inCard = (aiPhase != AITransformHidden);
    [search setHidden:inCard];
    [scroll setHidden:inCard || ([list->rows count] == 0)];
    [emptyLabel setHidden:inCard || ([list->rows count] > 0)];
    if (inCard) [clearButton setHidden:YES];
    [self updateFooter];

    [aiTitleLabel setHidden:!inCard];
    [aiProviderLabel setHidden:!inCard];
    [aiInstructionField setHidden:!inCard];
    [aiDiffBadgeLabel setHidden:!inCard];
    [aiPreviewScroll setHidden:!inCard];

    if (!inCard) {
        [aiLoading setActive:NO];
        [aiLoading setHidden:YES];
        [aiViewModeSegments setHidden:YES];
        [aiGenerateBtn setHidden:YES];
        [aiReplaceBtn setHidden:YES];
        [aiInsertBelowBtn setHidden:YES];
        [aiCopyBtn setHidden:YES];
        [aiOpenEditorBtn setHidden:YES];
        [aiOpenAssistantBtn setHidden:YES];
        [aiCancelBtn setHidden:YES];
        [self layoutUI];
        return;
    }

    NSString *cleanTitle = [([aiActionItem objectForKey:@"label"] ?: @"Transform")
        stringByReplacingOccurrencesOfString:@"…" withString:@""];
    [aiTitleLabel setStringValue:cleanTitle];
    [aiProviderLabel setStringValue:([aiActionItem objectForKey:@"provider"] ?: @"Assistant")];
    [aiProviderLabel setTextColor:LMRawColor(aiIsOnline ? p.warning : p.muted)];
    [aiInstructionField setEditable:(aiPhase != AITransformStreaming)];

    if (aiPhase == AITransformStreaming) {
        [aiLoading setHidden:NO];
        [aiLoading setActive:YES];
        [aiLoading setWorking:YES];
        NSUInteger curWords = countWordsInText(aiResultText);
        NSString *prog = curWords > 0
            ? [NSString stringWithFormat:@"Generating… (%lu %@)", (unsigned long)curWords, (curWords == 1 ? @"word" : @"words")]
            : @"Generating proposed text…";
        [aiDiffBadgeLabel setStringValue:prog];
        [aiDiffBadgeLabel setTextColor:LMRawColor(p.muted)];
    } else {
        [aiLoading setWorking:NO];
        [aiLoading setActive:NO];
        [aiLoading setHidden:YES];
        if (aiPhase == AITransformReview) {
            if (aiIsCaret) {
                [aiDiffBadgeLabel setStringValue:(aiIsOnline ? @"Review prompt before sending online" : @"Draft new text at cursor")];
            } else {
                NSUInteger sw = countWordsInText(aiSourceText);
                NSUInteger sc = [aiSourceText length];
                NSUInteger sl = countLinesInText(aiSourceText);
                [aiDiffBadgeLabel setStringValue:[NSString stringWithFormat:@"Scope: %lu %@ · %lu chars · %lu %@",
                    (unsigned long)sw, (sw == 1 ? @"word" : @"words"),
                    (unsigned long)sc,
                    (unsigned long)sl, (sl == 1 ? @"line" : @"lines")]];
            }
            [aiDiffBadgeLabel setTextColor:LMRawColor(aiIsOnline ? p.warning : p.muted)];
        } else if (aiPhase == AITransformError) {
            [aiDiffBadgeLabel setStringValue:@"Not finished"];
            [aiDiffBadgeLabel setTextColor:LMRawColor(p.warning)];
        } else if (aiPhase == AITransformDone) {
            if (aiSourceChanged) {
                [aiDiffBadgeLabel setStringValue:@"Document changed while generating"];
                [aiDiffBadgeLabel setTextColor:LMRawColor(p.warning)];
            } else {
                [aiDiffBadgeLabel setStringValue:formatSelectionDiffBadge(aiSourceText, aiResultText, aiIsCaret)];
                [aiDiffBadgeLabel setTextColor:LMRawColor(p.accentText)];
            }
        }
    }

    NSString *genTitle = (aiPhase == AITransformError) ? @"Retry" : @"Generate";
    [aiGenerateBtn setPrimary:YES];
    [aiGenerateBtn configure:genTitle label:genTitle selected:NO palette:p];

    NSString *repName = aiIsCaret ? @"Insert at Caret" : @"Replace Selection";
    [aiReplaceBtn setPrimary:YES];
    [aiReplaceBtn configure:repName label:repName selected:NO palette:p];

    [aiInsertBelowBtn setTonal:YES];
    [aiInsertBelowBtn configure:@"Insert Below" label:@"Insert Below" selected:NO palette:p];

    BOOL copyIsPrimary = (!aiEditable || aiSourceChanged);
    [aiCopyBtn setPrimary:copyIsPrimary];
    [aiCopyBtn setTonal:(!copyIsPrimary && aiIsCaret)];
    [aiCopyBtn setOutlined:(!copyIsPrimary && !aiIsCaret)];
    NSString *copyVis = (!copyIsPrimary && !aiIsCaret) ? @"Copy" : @"Copy Result";
    [aiCopyBtn configure:@"Copy Result" label:copyVis selected:NO palette:p];

    [aiOpenEditorBtn setTonal:YES];
    [aiOpenEditorBtn configure:@"Open in Editor" label:@"Open in Editor" selected:NO palette:p];

    [aiOpenAssistantBtn setOutlined:YES];
    [aiOpenAssistantBtn configure:@"Open in Assistant…" label:@"Open in Assistant…" selected:NO palette:p];

    [aiCancelBtn setOutlined:YES];
    [aiCancelBtn configure:@"Cancel" label:@"Cancel" selected:NO palette:p];

    BOOL showGen = (aiPhase == AITransformReview || aiPhase == AITransformError);
    BOOL showDone = (aiPhase == AITransformDone);
    BOOL canApply = (showDone && aiEditable && !aiSourceChanged);

    [aiGenerateBtn setHidden:!showGen];
    [aiReplaceBtn setHidden:!canApply];
    [aiInsertBelowBtn setHidden:!(canApply && !aiIsCaret)];
    [aiCopyBtn setHidden:!showDone];
    [aiOpenEditorBtn setHidden:!(showDone && (!aiEditable || aiSourceChanged))];
    [aiOpenAssistantBtn setHidden:(!showDone || [[aiActionItem objectForKey:@"private_context"] boolValue])];
    [aiCancelBtn setHidden:NO];

    [self layoutUI];
}
- (void)enterAITransformCard:(NSDictionary *)item sourceText:(NSString *)srcText revision:(uint64_t)rev {
    [aiActionItem release];
    aiActionItem = [item retain];
    [aiSourceText release];
    aiSourceText = [(srcText ?: @"") copy];
    if (!aiResultText) aiResultText = [NSMutableString new];
    [aiResultText setString:@""];
    [aiErrorText release]; aiErrorText = nil;
    [aiSentInstruction release]; aiSentInstruction = nil;

    aiRevision = rev;
    NSString *cid = [item objectForKey:@"id"] ?: @"";
    aiIsCaret = [cid isEqualToString:@"org.lumenstep.ai:draft-caret"];
    aiEditable = [[gSelectionMeta objectForKey:@"editable"] boolValue];
    aiIsOnline = [[item objectForKey:@"location"] isEqualToString:@"online"];
    aiSourceChanged = NO;
    [aiViewModeSegments setSelectedIndex:0];
    [aiInstructionField setStringValue:@""];

    NSString *placeholder = @"Optional instruction (e.g. shorter)…";
    if (aiIsCaret) {
        placeholder = @"Describe what to write at the cursor…";
    } else if ([cid isEqualToString:@"org.lumenstep.ai:translate"]) {
        placeholder = @"Target language (default: English)…";
    }
    [[aiInstructionField cell] setPlaceholderString:placeholder];
    [aiInstructionField setToolTip:placeholder];

    waitingForResult = YES;
    sendBrokerJSON([NSDictionary dictionaryWithObject:@"ai_enter_card" forKey:@"op"]);

    // Always gate Online transfers before anything leaves the device, and wait for prompt input on Draft at Caret.
    if (aiIsOnline || aiIsCaret || [[item objectForKey:@"private_context"] boolValue]) {
        aiPhase = AITransformReview;
        [self updateAITransformUI];
        [self refreshAIPreviewContent];
        [[self window] makeFirstResponder:aiInstructionField];
    } else {
        aiPhase = AITransformReview;
        [self updateAITransformUI];
        [self aiStartGeneration:nil];
    }
}
- (void)aiStartGeneration:(id)sender {
    if (!aiActionItem) return;
    NSString *inst = [[aiInstructionField stringValue] stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    if (aiIsCaret && ![inst length]) {
        LMPalette p = LMPaletteCurrent();
        [aiDiffBadgeLabel setStringValue:@"Enter what to draft above first"];
        [aiDiffBadgeLabel setTextColor:LMRawColor(p.warning)];
        [[self window] makeFirstResponder:aiInstructionField];
        return;
    }
    [self checkAISourceValidity];
    [aiResultText setString:@""];
    [aiErrorText release]; aiErrorText = nil;
    [aiSentInstruction release];
    aiSentInstruction = [inst copy];
    aiReqCounter++;
    [aiRequestId release];
    aiRequestId = [[NSString stringWithFormat:@"xf-%d-%lu", (int)getpid(), (unsigned long)aiReqCounter] retain];
    aiPhase = AITransformStreaming;
    [aiViewModeSegments setSelectedIndex:0];
    [self updateAITransformUI];
    [self refreshAIPreviewContent];
    [[self window] makeFirstResponder:aiCancelBtn];

    sendBrokerJSON([NSDictionary dictionaryWithObjectsAndKeys:
        @"ai_transform_start", @"op",
        [aiActionItem objectForKey:@"id"] ?: @"", @"action_id",
        aiSourceText ?: @"", @"text",
        inst, @"instruction",
        [NSNumber numberWithUnsignedLongLong:aiRevision], @"revision",
        [NSNumber numberWithBool:aiIsOnline], @"confirmed_transfer",
        [aiActionItem objectForKey:@"target"] ?: [NSArray array], @"target",
        aiRequestId, @"request_id", nil]);
}
- (void)aiApplyEditOperation:(NSString *)editOp {
    NSString *genText = [[aiResultText copy] autorelease];
    if (![genText length]) return;

    drainSourceEvents();
    NSDictionary *peek = (!gSourceInvalidated && gSourceFD >= 0)
        ? sourceExchange([NSDictionary dictionaryWithObject:@"peek" forKey:@"op"], 250)
        : nil;
    BOOL validBeforeCommit = (peek && [[peek objectForKey:@"ok"] boolValue] &&
                              [[peek objectForKey:@"revision"] unsignedLongLongValue] == aiRevision);
    if (!validBeforeCommit) {
        aiSourceChanged = YES;
        NSString *reason = @"Document changed while generating";
        sendBrokerJSON([NSDictionary dictionaryWithObjectsAndKeys:
            @"apply_done", @"op",
            [NSNumber numberWithBool:NO], @"ok",
            reason, @"reason",
            genText, @"preserved_result", nil]);
        [self updateAITransformUI];
        [[self window] makeFirstResponder:aiCopyBtn];
        return;
    }

    committing = YES;
    [[self window] orderOut:nil];
    sendBrokerJSON([NSDictionary dictionaryWithObject:@"commit_edit" forKey:@"op"]);
    NSDictionary *commitReply = readBrokerOp(@"commit_ok", 1200);
    if (!commitReply || ![[commitReply objectForKey:@"ok"] boolValue]) {
        committing = NO;
        aiSourceChanged = YES;
        NSString *reason = @"Document changed while generating";
        sendBrokerJSON([NSDictionary dictionaryWithObjectsAndKeys:
            @"apply_done", @"op",
            [NSNumber numberWithBool:NO], @"ok",
            reason, @"reason",
            genText, @"preserved_result", nil]);
        [[self window] makeKeyAndOrderFront:nil];
        [self updateAITransformUI];
        [[self window] makeFirstResponder:aiCopyBtn];
        return;
    }

    NSDictionary *repReply = sourceExchange([NSDictionary dictionaryWithObjectsAndKeys:
        editOp, @"op",
        [NSNumber numberWithUnsignedLongLong:aiRevision], @"revision",
        genText, @"text", nil], ActionApplyTimeout);
    if ([[repReply objectForKey:@"ok"] boolValue]) {
        sendBrokerJSON([NSDictionary dictionaryWithObjectsAndKeys:
            @"apply_done", @"op", [NSNumber numberWithBool:YES], @"ok", nil]);
        [self exitCleanly];
        return;
    }

    committing = NO;
    aiSourceChanged = YES;
    NSString *reason = @"Document changed while generating";
    sendBrokerJSON([NSDictionary dictionaryWithObjectsAndKeys:
        @"apply_done", @"op",
        [NSNumber numberWithBool:NO], @"ok",
        reason, @"reason",
        genText, @"preserved_result", nil]);
    [[self window] makeKeyAndOrderFront:nil];
    [self updateAITransformUI];
    [[self window] makeFirstResponder:aiCopyBtn];
}
- (void)aiCommitReplace:(id)sender {
    if (aiPhase != AITransformDone || !aiEditable || aiSourceChanged) return;
    [self aiApplyEditOperation:@"replace"];
}
- (void)aiCommitInsertBelow:(id)sender {
    if (aiPhase != AITransformDone || !aiEditable || aiIsCaret || aiSourceChanged) return;
    [self aiApplyEditOperation:@"insert_below"];
}
- (void)aiCopyResult:(id)sender {
    if (aiPhase != AITransformDone || ![aiResultText length]) return;
    copyTextViaWaylandClipboard(aiResultText);
    sendBrokerJSON([NSDictionary dictionaryWithObjectsAndKeys:
        @"apply_done", @"op", [NSNumber numberWithBool:YES], @"ok", nil]);
    [self exitCleanly];
}
- (void)aiOpenInEditor:(id)sender {
    if (aiPhase != AITransformDone || ![aiResultText length]) return;
    committing = YES;
    [[self window] orderOut:nil];
    sendBrokerJSON([NSDictionary dictionaryWithObjectsAndKeys:
        @"ai_open_editor", @"op",
        [[aiResultText copy] autorelease], @"text", nil]);
    NSDictionary *reply = readBrokerOp(@"done", 800);
    if (reply && ![[reply objectForKey:@"ok"] boolValue]) {
        // Not saved, so the result stays here to be copied.
        committing = NO;
        [[self window] makeKeyAndOrderFront:nil];
        [aiDiffBadgeLabel setStringValue:@"Couldn’t save it. Copy the result instead."];
        [aiDiffBadgeLabel setTextColor:LMRawColor(LMPaletteCurrent().warning)];
        [[self window] makeFirstResponder:aiCopyBtn];
        return;
    }
    [self exitCleanly];
}
- (void)aiOpenInAssistant:(id)sender {
    if (aiPhase != AITransformDone || [[aiActionItem objectForKey:@"private_context"] boolValue]) return;
    committing = YES;
    [[self window] orderOut:nil];
    NSString *inst = [[aiInstructionField stringValue] stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    sendBrokerJSON([NSDictionary dictionaryWithObjectsAndKeys:
        @"ai_open_assistant", @"op",
        ([aiActionItem objectForKey:@"id"] ?: @""), @"action_id",
        ([aiActionItem objectForKey:@"label"] ?: @"Selection Transform"), @"action_label",
        (aiSourceText ?: @""), @"source_text",
        ([[aiResultText copy] autorelease] ?: @""), @"result_text",
        inst, @"instruction", nil]);
    readBrokerOp(@"done", 800);
    [self exitCleanly];
}
- (void)aiCancelCard:(id)sender {
    if (aiPhase == AITransformStreaming) {
        sendBrokerJSON([NSDictionary dictionaryWithObject:@"ai_transform_cancel" forKey:@"op"]);
        aiPhase = AITransformHidden;
    }
    sendBrokerJSON([NSDictionary dictionaryWithObject:@"dismiss_clean" forKey:@"op"]);
    [self exitCleanly];
}
- (void)aiSegmentChanged:(id)sender {
    [self refreshAIPreviewContent];
}
- (void)handleIncomingMessage:(NSDictionary *)msg {
    NSString *op = [msg objectForKey:@"op"];
    if (![op isKindOfClass:[NSString class]]) return;
    if ([op isEqualToString:@"dismiss"]) {
        [self exitCleanly];
        return;
    }
    if ([op isEqualToString:@"update_commands"]) {
        NSString *name = [msg objectForKey:@"app_name"];
        if ([name isKindOfClass:[NSString class]]) { [gAppName release]; gAppName = [name copy]; }
        if ([msg objectForKey:@"generation"]) gGeneration = [[msg objectForKey:@"generation"] intValue];
        NSArray *apps = [msg objectForKey:@"app_commands"];
        if ([apps isKindOfClass:[NSArray class]]) {
            [gAppActions release]; gAppActions = [apps mutableCopy];
        }
        NSArray *desk = [msg objectForKey:@"desktop_commands"];
        if ([desk isKindOfClass:[NSArray class]]) {
            [gDesktopActions release]; gDesktopActions = [desk mutableCopy];
        }
        if (!showingReview && !waitingForResult && !committing && aiPhase == AITransformHidden) {
            [self rebuildListPreservingId:highlightedId];
        }
        return;
    }
    if ([op isEqualToString:@"recall_results"]) {
        NSArray *items = [msg objectForKey:@"items"];
        if ([[msg objectForKey:@"seq"] intValue] != recallSeq || ![items isKindOfClass:[NSArray class]]) return;
        [gRecallActions release];
        gRecallActions = [items copy];
        if ([items count] && !showingReview && !waitingForResult && !committing && aiPhase == AITransformHidden) {
            [self rebuildListPreservingId:highlightedId];
        }
        return;
    }
    if ([op isEqualToString:@"ai_transform_delta"]) {
        NSString *rid = [msg objectForKey:@"request_id"];
        if (aiPhase == AITransformStreaming && aiRequestId && [rid isKindOfClass:[NSString class]] && [rid isEqualToString:aiRequestId]) {
            NSString *delta = [msg objectForKey:@"delta"];
            if ([delta isKindOfClass:[NSString class]] && [delta length]) {
                [aiResultText appendString:delta];
                [self updateAITransformUI];
                [self refreshAIPreviewContent];
            }
        }
        return;
    }
    if ([op isEqualToString:@"ai_transform_done"]) {
        NSString *rid = [msg objectForKey:@"request_id"];
        if (aiRequestId && [rid isKindOfClass:[NSString class]] && ![rid isEqualToString:aiRequestId]) {
            return;
        }
        BOOL ok = [[msg objectForKey:@"ok"] boolValue];
        if (!ok) {
            [aiErrorText release];
            aiErrorText = [([msg objectForKey:@"error"] ?: @"Something went wrong before the answer was finished. Try again.") copy];
            aiPhase = AITransformError;
            [self updateAITransformUI];
            [self refreshAIPreviewContent];
            [[self window] makeFirstResponder:aiGenerateBtn];
            return;
        }
        NSString *finalText = [msg objectForKey:@"text"];
        if ([finalText isKindOfClass:[NSString class]]) {
            [aiResultText setString:finalText];
        }
        drainSourceEvents();
        if (!gSourceInvalidated && gSourceFD >= 0) {
            NSDictionary *peek = sourceExchange([NSDictionary dictionaryWithObject:@"peek" forKey:@"op"], 200);
            if (!peek || ![[peek objectForKey:@"ok"] boolValue] ||
                [[peek objectForKey:@"revision"] unsignedLongLongValue] != aiRevision) {
                aiSourceChanged = YES;
            }
        } else {
            aiSourceChanged = YES;
        }
        aiPhase = AITransformDone;
        [self updateAITransformUI];
        [self refreshAIPreviewContent];
        if (aiEditable && !aiSourceChanged) {
            [[self window] makeFirstResponder:aiReplaceBtn];
        } else {
            [[self window] makeFirstResponder:aiCopyBtn];
        }
        return;
    }
    if ([op isEqualToString:@"show_preview"]) {
        waitingForPreview = NO;
        waitingForResult = NO;
        [self updateFooter];
        NSString *title = [msg objectForKey:@"title"] ?: @"Result";
        NSString *body = [msg objectForKey:@"body"] ?: @"";
        [[self window] makeKeyAndOrderFront:nil];
        [self showReadOnlyPreviewTitle:title body:body exitOnClose:YES];
        return;
    }
    if ([op isEqualToString:@"review_generated"]) {
        waitingForPreview = NO;
        waitingForResult = NO;
        [self updateFooter];
        NSString *title = [msg objectForKey:@"title"] ?: @"Proposed Text · On this device";
        NSString *body = [msg objectForKey:@"body"] ?: @"";
        BOOL canRep = [[msg objectForKey:@"can_replace"] boolValue];
        uint64_t rev = [[msg objectForKey:@"revision"] unsignedLongLongValue];
        [pendingGeneratedText release];
        pendingGeneratedText = [body copy];
        pendingGeneratedRev = rev;
        pendingGeneratedCanReplace = canRep;
        showingReview = YES;
        [[self window] makeKeyAndOrderFront:nil];
        NSString *confirmTitle = canRep ? @"Replace Selection" : @"Copy Result";
        LMReview *sheet = [LMReview presentIn:[self window] header:headerH
            title:title explanation:body confirm:confirmTitle target:self action:@selector(generatedReviewed:)];
        [sheet setConstructive:YES];
        if (!sheet) {
            showingReview = NO;
            [pendingGeneratedText release]; pendingGeneratedText = nil;
            [self exitCleanly];
        }
        return;
    }
    if ([op isEqualToString:@"apply_result"]) {
        waitingForResult = NO;
        NSString *resText = [msg objectForKey:@"text"] ?: @"";
        uint64_t rev = [[msg objectForKey:@"revision"] unsignedLongLongValue];
        drainSourceEvents();
        if (gSourceInvalidated || gSourceFD < 0) {
            NSString *reason = @"The source text changed while waiting for the result. Your edits were kept.";
            sendBrokerJSON([NSDictionary dictionaryWithObjectsAndKeys:
                @"apply_done", @"op",
                [NSNumber numberWithBool:NO], @"ok",
                reason, @"reason",
                resText, @"preserved_result", nil]);
            [self keepResult:resText reason:reason];
            return;
        }
        NSDictionary *reply = sourceExchange([NSDictionary dictionaryWithObjectsAndKeys:
            @"replace", @"op",
            [NSNumber numberWithUnsignedLongLong:rev], @"revision",
            resText, @"text", nil], ActionApplyTimeout);
        if ([[reply objectForKey:@"ok"] boolValue]) {
            sendBrokerJSON([NSDictionary dictionaryWithObjectsAndKeys:
                @"apply_done", @"op", [NSNumber numberWithBool:YES], @"ok", nil]);
            [self exitCleanly];
            return;
        }
        NSString *reason = [reply objectForKey:@"reason"] ?: @"The source text changed before the result could be applied. Your edits were kept.";
        sendBrokerJSON([NSDictionary dictionaryWithObjectsAndKeys:
            @"apply_done", @"op",
            [NSNumber numberWithBool:NO], @"ok",
            reason, @"reason",
            resText, @"preserved_result", nil]);
        [self keepResult:resText reason:reason];
        return;
    }
    if ([op isEqualToString:@"done"]) {
        if (!waitingForPreview && !waitingForResult && !showingReview) {
            [self exitCleanly];
        }
    }
}
- (void)pollIPC:(NSTimer *)timer {
    if (gLockPath && access([gLockPath fileSystemRepresentation], F_OK) == 0) {
        [self exitCleanly];
        return;
    }
    drainSourceEvents();
    if (aiPhase != AITransformHidden) {
        [self checkAISourceValidity];
    }
    BOOL eof = NO;
    NSArray *msgs = drainBrokerMessages(&eof);
    for (NSDictionary *msg in msgs) [self handleIncomingMessage:msg];
    if (eof) [self exitCleanly];
}
- (void)showReadOnlyPreviewTitle:(NSString *)title body:(NSString *)body exitOnClose:(BOOL)exitAfter {
    showingReview = YES;
    closingAfterPreview = exitAfter;
    LMReview *sheet = [LMReview presentIn:[self window] header:headerH
        title:title explanation:body confirm:nil target:self action:@selector(previewClosed:)];
    if (!sheet) {
        showingReview = NO;
        if (exitAfter) [self exitCleanly];
    }
}
// A result that could not go into the document. This panel holds the only copy.
- (void)keepResult:(NSString *)text reason:(NSString *)reason {
    showingReview = YES;
    closingAfterPreview = YES;
    [pendingGeneratedText release];
    pendingGeneratedText = [text copy];
    [[self window] makeKeyAndOrderFront:nil];
    LMReview *sheet = [LMReview presentIn:[self window] header:headerH title:@"Couldn’t Replace Selection"
        explanation:reason confirm:@"Copy Result" target:self action:@selector(keptResultReviewed:)];
    if (!sheet) { [self exitCleanly]; return; }
    [sheet setConstructive:YES];
    [sheet setDismissTitle:@"Close"];
    [sheet setDocument:text];
}
- (void)keptResultReviewed:(LMReview *)sheet {
    showingReview = NO;
    if ([sheet confirmed]) copyTextViaWaylandClipboard(pendingGeneratedText);
    [self exitCleanly];
}
- (void)previewClosed:(LMReview *)sheet {
    showingReview = NO;
    if (closingAfterPreview) {
        [self exitCleanly];
    } else {
        [[self window] makeFirstResponder:search];
    }
}
- (void)generatedReviewed:(LMReview *)sheet {
    showingReview = NO;
    NSString *genText = [[pendingGeneratedText retain] autorelease];
    uint64_t rev = pendingGeneratedRev;
    BOOL canRep = pendingGeneratedCanReplace;
    [pendingGeneratedText release];
    pendingGeneratedText = nil;
    if (![sheet confirmed] || ![genText length]) {
        // Closing a preview leaves the source unchanged per docs/hig/actions.md.
        [self exitCleanly];
        return;
    }
    if (!canRep) {
        copyTextViaWaylandClipboard(genText);
        sendBrokerJSON([NSDictionary dictionaryWithObjectsAndKeys:
            @"apply_done", @"op", [NSNumber numberWithBool:YES], @"ok", nil]);
        [self exitCleanly];
        return;
    }
    drainSourceEvents();
    if (gSourceInvalidated || gSourceFD < 0) {
        NSString *reason = @"The source text changed while reviewing the result. Your edits were kept.";
        sendBrokerJSON([NSDictionary dictionaryWithObjectsAndKeys:
            @"apply_done", @"op",
            [NSNumber numberWithBool:NO], @"ok",
            reason, @"reason",
            genText, @"preserved_result", nil]);
        [self keepResult:genText reason:reason];
        return;
    }
    committing = YES;
    [[self window] orderOut:nil];
    sendBrokerJSON([NSDictionary dictionaryWithObject:@"commit_edit" forKey:@"op"]);
    NSDictionary *commitReply = readBrokerOp(@"commit_ok", 1200);
    if (!commitReply || ![[commitReply objectForKey:@"ok"] boolValue]) {
        committing = NO;
        NSString *reason = @"Focus did not return to the original editor. Your edits were kept.";
        sendBrokerJSON([NSDictionary dictionaryWithObjectsAndKeys:
            @"apply_done", @"op",
            [NSNumber numberWithBool:NO], @"ok",
            reason, @"reason",
            genText, @"preserved_result", nil]);
        [self keepResult:genText reason:reason];
        return;
    }
    NSDictionary *repReply = sourceExchange([NSDictionary dictionaryWithObjectsAndKeys:
        @"replace", @"op",
        [NSNumber numberWithUnsignedLongLong:rev], @"revision",
        genText, @"text", nil], ActionApplyTimeout);
    if ([[repReply objectForKey:@"ok"] boolValue]) {
        sendBrokerJSON([NSDictionary dictionaryWithObjectsAndKeys:
            @"apply_done", @"op", [NSNumber numberWithBool:YES], @"ok", nil]);
        [self exitCleanly];
        return;
    }
    committing = NO;
    NSString *reason = [repReply objectForKey:@"reason"] ?: @"The source text changed. Your edits were kept.";
    sendBrokerJSON([NSDictionary dictionaryWithObjectsAndKeys:
        @"apply_done", @"op",
        [NSNumber numberWithBool:NO], @"ok",
        reason, @"reason",
        genText, @"preserved_result", nil]);
    [self keepResult:genText reason:reason];
}
- (void)transferReviewed:(LMReview *)sheet {
    showingReview = NO;
    NSDictionary *act = [[pendingOnlineAction retain] autorelease];
    NSString *text = [[pendingOnlineText retain] autorelease];
    uint64_t rev = pendingOnlineRev;
    [pendingOnlineAction release]; pendingOnlineAction = nil;
    [pendingOnlineText release]; pendingOnlineText = nil;
    if (![sheet confirmed] || !act || !text) {
        [[self window] makeFirstResponder:search];
        return;
    }
    NSString *actionId = [act objectForKey:@"id"];
    NSString *effect = [act objectForKey:@"effect"] ?: @"draft";
    if ([effect isEqualToString:@"edit"]) {
        waitingForResult = YES;
        committing = NO;
        [[self window] orderOut:nil];
    } else {
        waitingForPreview = YES;
    }
    sendBrokerJSON([NSDictionary dictionaryWithObjectsAndKeys:
        @"invoke_selection", @"op",
        actionId, @"action_id",
        text, @"text",
        [NSNumber numberWithUnsignedLongLong:rev], @"revision",
        [NSNumber numberWithBool:YES], @"confirmed_transfer", nil]);
}
- (void)commitCommand:(ActionDisplayRow *)row operation:(NSString *)op {
    committing = YES;
    NSMutableDictionary *request = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        op, @"op",
        row->itemId, @"id", row->group, @"group",
        [NSNumber numberWithInt:gGeneration], @"generation", nil];
    NSString *path = [row->item objectForKey:@"menu_path"];
    if (path && ![op isEqualToString:@"invoke_command"]) [request setObject:path forKey:@"menu_path"];
    [[self window] orderOut:nil];
    sendBrokerJSON(request);
    readBrokerOp(@"done", 1200);
    [self exitCleanly];
}
- (void)performFooterAction:(id)sender {
    if (committing || waitingForResult || waitingForPreview || showingReview ||
        aiPhase != AITransformHidden || list->highlighted >= [list->rows count]) return;
    ActionDisplayRow *row = [list->rows objectAtIndex:list->highlighted];
    if (sender == revealButton && [row canReveal])
        [self commitCommand:row operation:@"reveal_command"];
    else if (sender == shortcutButton && [row canChangeShortcut])
        [self commitCommand:row operation:@"change_shortcut"];
}
- (void)activateRow:(NSUInteger)idx {
    if (committing || waitingForResult || waitingForPreview || showingReview) return;
    if (idx >= [list->rows count]) return;
    ActionDisplayRow *r = [list->rows objectAtIndex:idx];
    if (r->isHeader || !r->enabled) return;
    NSDictionary *item = r->item;
    NSString *group = r->group;
    NSString *cid = r->itemId;

    if ([cid isEqualToString:@"assistant:ask_query"]) {
        NSString *q = [[search stringValue] stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        if (![q length]) return;
        committing = YES;
        [[self window] orderOut:nil];
        sendBrokerJSON([NSDictionary dictionaryWithObjectsAndKeys:
            @"ask_assistant", @"op",
            q, @"query", nil]);
        readBrokerOp(@"done", 800);
        [self exitCleanly];
        return;
    }

    if (![group isEqualToString:@"Selection"]) {
        [self commitCommand:r operation:@"invoke_command"];
        return;
    }

    // Selection service actions
    BOOL isInlineAI = [[item objectForKey:@"inline_ai"] boolValue] || [cid hasPrefix:@"org.lumenstep.ai:"];
    BOOL requiresReview = [[item objectForKey:@"requires_review"] boolValue];
    BOOL isFormat = [cid hasPrefix:@"org.lumenstep.format:"];
    BOOL isExplain = [cid isEqualToString:@"org.lumenstep.docs:explain-error"];

    if (isInlineAI) {
        NSDictionary *peek = sourceExchange([NSDictionary dictionaryWithObject:@"peek" forKey:@"op"], 300);
        if (![[peek objectForKey:@"ok"] boolValue]) {
            [self showReadOnlyPreviewTitle:@"Selection Unavailable"
                                      body:[peek objectForKey:@"reason"] ?: @"The selection changed."
                               exitOnClose:NO];
            return;
        }
        NSString *selText = [peek objectForKey:@"text"] ?: @"";
        uint64_t rev = [[peek objectForKey:@"revision"] unsignedLongLongValue];
        [self enterAITransformCard:item sourceText:selText revision:rev];
        return;
    }

    if (requiresReview) {
        NSDictionary *peek = sourceExchange([NSDictionary dictionaryWithObject:@"peek" forKey:@"op"], 300);
        if (![[peek objectForKey:@"ok"] boolValue]) {
            [self showReadOnlyPreviewTitle:@"Selection Unavailable"
                                      body:[peek objectForKey:@"reason"] ?: @"The selection changed."
                               exitOnClose:NO];
            return;
        }
        NSString *selText = [peek objectForKey:@"text"] ?: @"";
        uint64_t rev = [[peek objectForKey:@"revision"] unsignedLongLongValue];
        NSString *dest = [item objectForKey:@"destination"] ?: @"Online service";
        NSString *purpose = [item objectForKey:@"purpose"] ?: [item objectForKey:@"label"];
        NSString *excerpt = [selText length] > 280 ? [[selText substringToIndex:280] stringByAppendingString:@"…"] : selText;
        NSString *msg = [NSString stringWithFormat:
            @"Destination: %@\nPurpose: %@\n\nSelected text to send:\n“%@”",
            dest, purpose, excerpt];
        [pendingOnlineAction release]; pendingOnlineAction = [item retain];
        [pendingOnlineText release]; pendingOnlineText = [selText copy];
        pendingOnlineRev = rev;
        showingReview = YES;
        LMReview *sheet = [LMReview presentIn:[self window] header:headerH
            title:[NSString stringWithFormat:@"Send to %@?", [item objectForKey:@"provider"] ?: @"Online"]
            explanation:msg confirm:@"Send Online" target:self action:@selector(transferReviewed:)];
        [sheet setConstructive:YES];
        if (!sheet) {
            showingReview = NO;
            [pendingOnlineAction release]; pendingOnlineAction = nil;
            [pendingOnlineText release]; pendingOnlineText = nil;
        }
        return;
    }

    if (isFormat) {
        NSDictionary *peek = sourceExchange([NSDictionary dictionaryWithObject:@"peek" forKey:@"op"], 300);
        if (![[peek objectForKey:@"ok"] boolValue]) {
            [self showReadOnlyPreviewTitle:@"Couldn’t Format Selection"
                                      body:[peek objectForKey:@"reason"] ?: @"The selection changed."
                               exitOnClose:NO];
            return;
        }
        NSString *selText = [peek objectForKey:@"text"] ?: @"";
        uint64_t rev = [[peek objectForKey:@"revision"] unsignedLongLongValue];
        sendBrokerJSON([NSDictionary dictionaryWithObjectsAndKeys:
            @"format_compute", @"op",
            cid, @"action_id",
            selText, @"text", nil]);
        NSDictionary *fmtReply = readBrokerOp(@"format_result", 500);
        if (!fmtReply || ![[fmtReply objectForKey:@"ok"] boolValue]) {
            [self showReadOnlyPreviewTitle:@"Couldn’t Format Selection"
                                      body:[fmtReply objectForKey:@"reason"] ?: @"Formatting failed."
                               exitOnClose:NO];
            return;
        }
        NSString *transformed = [fmtReply objectForKey:@"text"] ?: selText;
        committing = YES;
        [[self window] orderOut:nil];
        sendBrokerJSON([NSDictionary dictionaryWithObject:@"commit_edit" forKey:@"op"]);
        NSDictionary *commitReply = readBrokerOp(@"commit_ok", 1200);
        if (!commitReply || ![[commitReply objectForKey:@"ok"] boolValue]) {
            committing = NO;
            [[self window] makeKeyAndOrderFront:nil];
            [self showReadOnlyPreviewTitle:@"Couldn’t Replace Selection"
                                      body:@"Focus did not return to the original editor. Your edits were kept."
                               exitOnClose:YES];
            return;
        }
        NSDictionary *repReply = sourceExchange([NSDictionary dictionaryWithObjectsAndKeys:
            @"replace", @"op",
            [NSNumber numberWithUnsignedLongLong:rev], @"revision",
            transformed, @"text", nil], ActionApplyTimeout);
        if ([[repReply objectForKey:@"ok"] boolValue]) {
            [self exitCleanly];
            return;
        }
        committing = NO;
        [[self window] makeKeyAndOrderFront:nil];
        [self showReadOnlyPreviewTitle:@"Couldn’t Replace Selection"
                                  body:[repReply objectForKey:@"reason"] ?: @"The source text changed. Your edits were kept."
                           exitOnClose:YES];
        return;
    }

    // Single-use local read/draft provider
    NSDictionary *consumed = sourceExchange([NSDictionary dictionaryWithObject:@"consume" forKey:@"op"], 300);
    if (![[consumed objectForKey:@"ok"] boolValue]) {
        [self showReadOnlyPreviewTitle:@"Selection Unavailable"
                                  body:[consumed objectForKey:@"reason"] ?: @"The selection changed."
                           exitOnClose:NO];
        return;
    }
    NSString *selText = [consumed objectForKey:@"text"] ?: @"";
    uint64_t rev = [[consumed objectForKey:@"revision"] unsignedLongLongValue];
    if (isExplain) {
        waitingForPreview = YES;
    } else {
        committing = YES;
        [[self window] orderOut:nil];
    }
    sendBrokerJSON([NSDictionary dictionaryWithObjectsAndKeys:
        @"invoke_selection", @"op",
        cid, @"action_id",
        selText, @"text",
        [NSNumber numberWithUnsignedLongLong:rev], @"revision",
        [NSNumber numberWithBool:NO], @"confirmed_transfer", nil]);
    if (!isExplain) {
        readBrokerOp(@"done", 600);
        [self exitCleanly];
    }
}
- (void)moveHighlight:(NSInteger)delta {
    NSUInteger n = [list->rows count];
    if (!n) return;
    NSInteger start = (list->highlighted == NSNotFound) ? (delta > 0 ? -1 : (NSInteger)n) : (NSInteger)list->highlighted;
    for (NSInteger step = 1; step <= (NSInteger)n; step++) {
        NSInteger idx = start + delta * step;
        if (idx < 0 || idx >= (NSInteger)n) break;
        ActionDisplayRow *r = [list->rows objectAtIndex:(NSUInteger)idx];
        if (!r->isHeader && r->enabled) {
            [list selectRow:(NSUInteger)idx];
            return;
        }
    }
}
- (BOOL)handleKey:(NSEvent *)event {
    id fr = [[self window] firstResponder];
    if ([fr isKindOfClass:[NSTextView class]] && [(NSTextView *)fr hasMarkedText]) return NO;
    NSString *chars = [event charactersIgnoringModifiers];
    if ([chars length] != 1) return NO;
    unichar c = [chars characterAtIndex:0];

    if (aiPhase != AITransformHidden) {
        if (c == 27) {
            [self aiCancelCard:nil];
            return YES;
        }
        if (c == '\r' || c == 3) {
            if ([event isARepeat]) return YES;
            if ([fr isKindOfClass:[LMBarButton class]] && [(LMBarButton *)fr isEnabled] && ![(LMBarButton *)fr isHidden]) {
                return NO;
            }
            if (aiPhase == AITransformReview || aiPhase == AITransformError) {
                [self aiStartGeneration:nil];
                return YES;
            }
            if (aiPhase == AITransformDone) {
                NSString *curInst = [[aiInstructionField stringValue] stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
                if (fr == [aiInstructionField currentEditor] &&
                    ![curInst isEqualToString:(aiSentInstruction ?: @"")]) {
                    [self aiStartGeneration:nil];
                    return YES;
                }
                if (aiEditable && !aiSourceChanged) {
                    [self aiCommitReplace:nil];
                } else {
                    [self aiCopyResult:nil];
                }
                return YES;
            }
            return YES;
        }
        return NO;
    }

    if (c == 27) {
        [self exitCleanly];
        return YES;
    }
    if (c == NSDownArrowFunctionKey) {
        [self moveHighlight:1];
        return YES;
    }
    if (c == NSUpArrowFunctionKey) {
        [self moveHighlight:-1];
        return YES;
    }
    if (c == '\r' || c == 3) {
        if (![event isARepeat]) {
            NSUInteger mods = [event modifierFlags];
            if (mods & (NSCommandKeyMask | NSControlKeyMask)) {
                if (!(mods & NSAlternateKeyMask))
                    [self performFooterAction:(mods & NSShiftKeyMask) ? shortcutButton : revealButton];
                return YES;
            }
            if ((mods & NSShiftKeyMask) && gAssistantAvailable) {
                for (NSUInteger i = 0; i < [list->rows count]; i++) {
                    ActionDisplayRow *r = [list->rows objectAtIndex:i];
                    if (!r->isHeader && [r->itemId isEqualToString:@"assistant:ask_query"]) {
                        [self activateRow:i];
                        return YES;
                    }
                }
            }
            if ((fr == revealButton || fr == shortcutButton || fr == clearButton) && ![fr isHidden])
                return NO; // LMBarButton handles Return on the focused control.
            if (list->highlighted != NSNotFound) {
                [self activateRow:list->highlighted];
            }
        }
        return YES;
    }
    return NO;
}
- (void)windowDidResignKey:(NSNotification *)note {
    if (committing || waitingForResult || waitingForPreview || showingReview || aiPhase != AITransformHidden) return;
    if ([NSDate timeIntervalSinceReferenceDate] - launchedAt < 0.25) return;
    [self exitCleanly];
}
- (void)windowWillClose:(NSNotification *)note {
    if (!committing) [self exitCleanly];
}
- (void)buildUI {
    LMPalette p = LMPaletteCurrent();
    headerH = LMHeaderClass() ? LMSizeHeader : 0;
    if (LMHeaderClass()) [LMHeaderClass() attachTo:self title:@"Actions"];

    search = [[[LMBarField alloc] initWithFrame:NSZeroRect] autorelease];
    [search setFont:LMFont(LMTypeLabelSize, NO)];
    [[search cell] setPlaceholderString:@"Find an action"];
    [search setToolTip:@"Find an action"];
    [search setDelegate:self];
    [self addSubview:search];

    scroll = [[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [scroll setBorderType:NSNoBorder];
    [scroll setHasVerticalScroller:YES];
    [scroll setDrawsBackground:NO];
    [scroll setVerticalLineScroll:ActionItemRowH];
    list = [[[ActionsList alloc] initWithFrame:NSZeroRect] autorelease];
    list->owner = self;
    [scroll setDocumentView:list];
    [self addSubview:scroll];

    emptyLabel = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [emptyLabel setEditable:NO]; [emptyLabel setSelectable:NO];
    [emptyLabel setBezeled:NO]; [emptyLabel setDrawsBackground:NO];
    [emptyLabel setAlignment:NSCenterTextAlignment];
    [emptyLabel setStringValue:@"No matching actions"];
    [emptyLabel setFont:LMFont(LMTypeLabelSize, NO)];
    [emptyLabel setTextColor:LMRawColor(p.muted)];
    [self addSubview:emptyLabel];

    clearButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [clearButton setOutlined:YES];
    [clearButton configure:@"Clear Search" label:@"Clear Search" selected:NO palette:p];
    [clearButton setTarget:self]; [clearButton setAction:@selector(clearSearch:)];
    [self addSubview:clearButton];

    revealButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [revealButton setOutlined:YES];
    [revealButton setTarget:self]; [revealButton setAction:@selector(performFooterAction:)];
    [self addSubview:revealButton];

    shortcutButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [shortcutButton setOutlined:YES];
    [shortcutButton setTarget:self]; [shortcutButton setAction:@selector(performFooterAction:)];
    [self addSubview:shortcutButton];
    [search setNextKeyView:revealButton];
    [revealButton setNextKeyView:shortcutButton];
    [shortcutButton setNextKeyView:clearButton];
    [clearButton setNextKeyView:search];

    footerLabel = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [footerLabel setEditable:NO]; [footerLabel setSelectable:NO];
    [footerLabel setBezeled:NO]; [footerLabel setDrawsBackground:NO];
    [footerLabel setFont:LMFontWeight(LMTypeCaptionSize, LMTypeMediumWeight)];
    [footerLabel setTextColor:LMRawColor(p.muted)];
    [self addSubview:footerLabel];

    // Inline Transform Review & Diff Card controls (initially hidden)
    aiTitleLabel = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [aiTitleLabel setEditable:NO]; [aiTitleLabel setSelectable:NO];
    [aiTitleLabel setBezeled:NO]; [aiTitleLabel setDrawsBackground:NO];
    [aiTitleLabel setFont:LMFontWeight(LMTypeLabelSize, LMTypeSemiBoldWeight)];
    [aiTitleLabel setTextColor:LMRawColor(p.ink)];
    [aiTitleLabel setHidden:YES];
    [self addSubview:aiTitleLabel];

    aiProviderLabel = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [aiProviderLabel setEditable:NO]; [aiProviderLabel setSelectable:NO];
    [aiProviderLabel setBezeled:NO]; [aiProviderLabel setDrawsBackground:NO];
    [aiProviderLabel setFont:LMFontWeight(LMTypeCaptionSize, LMTypeRegularWeight)];
    [aiProviderLabel setTextColor:LMRawColor(p.muted)];
    [aiProviderLabel setHidden:YES];
    [self addSubview:aiProviderLabel];

    aiInstructionField = [[[LMBarField alloc] initWithFrame:NSZeroRect] autorelease];
    [aiInstructionField setFont:LMFont(LMTypeLabelSize, NO)];
    [[aiInstructionField cell] setPlaceholderString:@"Optional instruction…"];
    [aiInstructionField setToolTip:@"Custom instruction"];
    [aiInstructionField setDelegate:self];
    [aiInstructionField setHidden:YES];
    [self addSubview:aiInstructionField];

    aiLoading = [[[LMLoadingIndicator alloc] initWithFrame:NSMakeRect(0, 0, 18, 18)] autorelease];
    [aiLoading setLabel:@"Generating proposed text"];
    [aiLoading setActive:NO];
    [aiLoading setHidden:YES];
    [self addSubview:aiLoading];

    aiDiffBadgeLabel = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
    [aiDiffBadgeLabel setEditable:NO]; [aiDiffBadgeLabel setSelectable:NO];
    [aiDiffBadgeLabel setBezeled:NO]; [aiDiffBadgeLabel setDrawsBackground:NO];
    [aiDiffBadgeLabel setFont:LMFontWeight(LMTypeCaptionSize, LMTypeSemiBoldWeight)];
    [aiDiffBadgeLabel setTextColor:LMRawColor(p.accentText)];
    [aiDiffBadgeLabel setHidden:YES];
    [self addSubview:aiDiffBadgeLabel];

    aiViewModeSegments = [[[LMSegments alloc] initWithFrame:NSZeroRect
        labels:[NSArray arrayWithObjects:@"Proposed", @"Compare", @"Original", nil]
        target:self action:@selector(aiSegmentChanged:)] autorelease];
    [aiViewModeSegments setSegmentFont:LMFontWeight(LMTypeCaptionSize, LMTypeMediumWeight)];
    [aiViewModeSegments setHidden:YES];
    [self addSubview:aiViewModeSegments];

    aiPreviewScroll = [[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [aiPreviewScroll setBorderType:NSNoBorder];
    [aiPreviewScroll setHasVerticalScroller:YES];
    [aiPreviewScroll setDrawsBackground:NO];
    aiPreviewText = [[[AIPreviewTextView alloc] initWithFrame:NSMakeRect(0, 0, 260, 120)] autorelease];
    [aiPreviewText setEditable:NO];
    [aiPreviewText setSelectable:YES];
    [aiPreviewText setRichText:YES];
    [aiPreviewText setDrawsBackground:YES];
    [aiPreviewText setBackgroundColor:LMRawColor(p.controlBg)];
    [aiPreviewText setTextColor:LMRawColor(p.ink)];
    [aiPreviewText setTextContainerInset:NSMakeSize(6.0, 6.0)];
    [aiPreviewText setHorizontallyResizable:NO];
    [aiPreviewText setVerticallyResizable:YES];
    [[aiPreviewText textContainer] setWidthTracksTextView:YES];
    [aiPreviewScroll setDocumentView:aiPreviewText];
    [aiPreviewScroll setHidden:YES];
    [self addSubview:aiPreviewScroll];

    aiGenerateBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [aiGenerateBtn setPrimary:YES];
    [aiGenerateBtn configure:@"Generate" label:@"Generate" selected:NO palette:p];
    [aiGenerateBtn setTarget:self]; [aiGenerateBtn setAction:@selector(aiStartGeneration:)];
    [aiGenerateBtn setHidden:YES];
    [self addSubview:aiGenerateBtn];

    aiReplaceBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [aiReplaceBtn setPrimary:YES];
    [aiReplaceBtn configure:@"Replace Selection" label:@"Replace Selection" selected:NO palette:p];
    [aiReplaceBtn setTarget:self]; [aiReplaceBtn setAction:@selector(aiCommitReplace:)];
    [aiReplaceBtn setHidden:YES];
    [self addSubview:aiReplaceBtn];

    aiInsertBelowBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [aiInsertBelowBtn setTonal:YES];
    [aiInsertBelowBtn configure:@"Insert Below" label:@"Insert Below" selected:NO palette:p];
    [aiInsertBelowBtn setTarget:self]; [aiInsertBelowBtn setAction:@selector(aiCommitInsertBelow:)];
    [aiInsertBelowBtn setHidden:YES];
    [self addSubview:aiInsertBelowBtn];

    aiCopyBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [aiCopyBtn setOutlined:YES];
    [aiCopyBtn configure:@"Copy Result" label:@"Copy Result" selected:NO palette:p];
    [aiCopyBtn setTarget:self]; [aiCopyBtn setAction:@selector(aiCopyResult:)];
    [aiCopyBtn setHidden:YES];
    [self addSubview:aiCopyBtn];

    aiOpenEditorBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [aiOpenEditorBtn setTonal:YES];
    [aiOpenEditorBtn configure:@"Open in Editor" label:@"Open in Editor" selected:NO palette:p];
    [aiOpenEditorBtn setTarget:self]; [aiOpenEditorBtn setAction:@selector(aiOpenInEditor:)];
    [aiOpenEditorBtn setHidden:YES];
    [self addSubview:aiOpenEditorBtn];

    aiOpenAssistantBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [aiOpenAssistantBtn setOutlined:YES];
    [aiOpenAssistantBtn configure:@"Open in Assistant…" label:@"Open in Assistant…" selected:NO palette:p];
    [aiOpenAssistantBtn setTarget:self]; [aiOpenAssistantBtn setAction:@selector(aiOpenInAssistant:)];
    [aiOpenAssistantBtn setHidden:YES];
    [self addSubview:aiOpenAssistantBtn];

    aiCancelBtn = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [aiCancelBtn setOutlined:YES];
    [aiCancelBtn configure:@"Cancel" label:@"Cancel" selected:NO palette:p];
    [aiCancelBtn setTarget:self]; [aiCancelBtn setAction:@selector(aiCancelCard:)];
    [aiCancelBtn setHidden:YES];
    [self addSubview:aiCancelBtn];

    [self updateFooter];
    [self rebuildListPreservingId:nil];
    [[self window] makeFirstResponder:search];
    [self refreshAppearance:nil];
    if (gPendingMessages) {
        for (NSDictionary *msg in gPendingMessages) [self handleIncomingMessage:msg];
        [gPendingMessages release]; gPendingMessages = nil;
    }
}
@end

@interface ActionsApp : NSObject
@end
@implementation ActionsApp
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSRect screen = [[NSScreen mainScreen] visibleFrame];
    CGFloat maxW = gOutW ? (CGFloat)gOutW - 24.0 : NSWidth(screen) - 24.0;
    CGFloat maxH = gOutH ? (CGFloat)gOutH - 96.0 : NSHeight(screen) - 96.0;
    CGFloat w = MAX(280.0, MIN(320.0, maxW));
    CGFloat h = MAX(320.0, MIN(444.0, maxH));
    NSRect r = NSMakeRect(0, 0, w, h);
    ActionsWindow *window = [[ActionsWindow alloc] initWithContentRect:r
        styleMask:NSTitledWindowMask | NSClosableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setContentMinSize:r.size];
    [window setContentMaxSize:r.size];
    [window setTitle:@"Actions"];
    [window setAcceptsMouseMovedEvents:YES];
    ActionsView *view = [[ActionsView alloc] initWithFrame:r];
    [window setContentView:view];
    [window setDelegate:view];
    LMUtilityMenu(@"Actions", @"Actions", YES);
    [window center];
    [window makeKeyAndOrderFront:nil];
    [view buildUI];
}
@end

static int runRankCLI(const char *queryCStr) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSMutableData *input = [NSMutableData data];
    char buf[4096];
    ssize_t n;
    while ((n = read(STDIN_FILENO, buf, sizeof(buf))) > 0) {
        [input appendBytes:buf length:(NSUInteger)n];
    }
    id obj = [NSJSONSerialization JSONObjectWithData:input options:0 error:NULL];
    NSDictionary *root = [obj isKindOfClass:[NSDictionary class]] ? (NSDictionary *)obj : [NSDictionary dictionary];
    NSString *query = [NSString stringWithUTF8String:queryCStr ?: ""];
    BOOL incAsst = [[root objectForKey:@"assistant_available"] boolValue];
    NSUInteger hl = NSNotFound;
    NSArray *rows = buildGroupedRows([root objectForKey:@"selection"],
                                     [root objectForKey:@"app"],
                                     [root objectForKey:@"app_name"],
                                     [root objectForKey:@"desktop"],
                                     [root objectForKey:@"recall"],
                                     query, incAsst, NULL, nil, &hl);
    NSMutableArray *outItems = [NSMutableArray array];
    for (ActionDisplayRow *r in rows) {
        if (r->isHeader) continue;
        [outItems addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            r->itemId ?: @"", @"id",
            r->label ?: @"", @"label",
            r->group ?: @"", @"group",
            [NSNumber numberWithBool:r->enabled], @"enabled",
            [NSNumber numberWithBool:r->destructive], @"destructive", nil]];
    }
    id hlId = [NSNull null];
    if (hl != NSNotFound && hl < [rows count]) {
        hlId = (id)((ActionDisplayRow *)[rows objectAtIndex:hl])->itemId ?: (id)[NSNull null];
    }
    NSDictionary *res = [NSDictionary dictionaryWithObjectsAndKeys:
        outItems, @"items",
        hlId, @"highlighted_id", nil];
    NSData *out = [NSJSONSerialization dataWithJSONObject:res options:0 error:NULL];
    fwrite([out bytes], 1, [out length], stdout);
    fputc('\n', stdout);
    [pool drain];
    return 0;
}

int main(int argc, char **argv) {
    if (argc >= 3 && strcmp(argv[1], "--rank") == 0) {
        return runRankCLI(argv[2]);
    }
    if (argc >= 4 && strcmp(argv[1], "--diff-badge") == 0) {
        NSAutoreleasePool *pool = [NSAutoreleasePool new];
        NSString *src = [NSString stringWithUTF8String:argv[2]];
        NSString *res = [NSString stringWithUTF8String:argv[3]];
        BOOL caret = (argc >= 5 && strcmp(argv[4], "--caret") == 0);
        NSString *badge = formatSelectionDiffBadge(src, res, caret);
        printf("%s\n", [badge UTF8String]);
        [pool drain];
        return 0;
    }
    prctl(PR_SET_PDEATHSIG, SIGKILL);
    signal(SIGPIPE, SIG_IGN);

    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    const char *runtime = getenv("LUMEN_RUN") ?: getenv("XDG_RUNTIME_DIR");
    if (runtime && *runtime) {
        gLockPath = [[[NSString stringWithUTF8String:runtime] stringByAppendingPathComponent:@"locked"] retain];
        if (access([gLockPath fileSystemRepresentation], F_OK) == 0) _exit(0);
    }

    gBrokerBuf = [NSMutableData new];
    gSelectionActions = [NSMutableArray new];
    gAppActions = [NSMutableArray new];
    gDesktopActions = [NSMutableArray new];
    gSelectionMeta = [NSMutableDictionary new];

    NSDictionary *cfg = readBrokerLine(2000);
    if (!cfg) _exit(0);
    gTargetPID = [[cfg objectForKey:@"target_pid"] intValue];
    gGeneration = [[cfg objectForKey:@"generation"] intValue];
    gOutW = [[cfg objectForKey:@"width"] intValue];
    gOutH = [[cfg objectForKey:@"height"] intValue];
    gAssistantAvailable = [[cfg objectForKey:@"assistant_available"] boolValue];
    gRecallAvailable = [[cfg objectForKey:@"recall_available"] boolValue];
    gAppName = [[cfg objectForKey:@"app_name"] copy] ?: @"";
    NSArray *apps = [cfg objectForKey:@"app_commands"];
    if ([apps isKindOfClass:[NSArray class]]) [gAppActions addObjectsFromArray:apps];
    NSArray *desk = [cfg objectForKey:@"desktop_commands"];
    if ([desk isKindOfClass:[NSArray class]]) [gDesktopActions addObjectsFromArray:desk];

    NSDictionary *meta = connectSourceSelection(gTargetPID);
    if (meta) [gSelectionMeta addEntriesFromDictionary:meta];
    else {
        [gSelectionMeta setObject:[NSNumber numberWithBool:NO] forKey:@"protected"];
        [gSelectionMeta setObject:[NSArray array] forKey:@"types"];
        [gSelectionMeta setObject:[NSNumber numberWithInt:0] forKey:@"count"];
        [gSelectionMeta setObject:[NSNumber numberWithBool:NO] forKey:@"editable"];
    }

    // Send classification metadata only. One exception follows: a short word.
    NSMutableDictionary *metaMsg = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"selection_meta", @"op",
        [gSelectionMeta objectForKey:@"protected"] ?: [NSNumber numberWithBool:NO], @"protected",
        [gSelectionMeta objectForKey:@"types"] ?: [NSArray array], @"types",
        [gSelectionMeta objectForKey:@"count"] ?: [NSNumber numberWithInt:0], @"count",
        [gSelectionMeta objectForKey:@"editable"] ?: [NSNumber numberWithBool:NO], @"editable",
        [gSelectionMeta objectForKey:@"revision"] ?: [NSNumber numberWithInt:0], @"revision",
        [gSelectionMeta objectForKey:@"line_count"] ?: [NSNumber numberWithInt:1], @"line_count",
        [gSelectionMeta objectForKey:@"char_count"] ?: [NSNumber numberWithInt:0], @"char_count", nil];
    // The local shell shows this word's offline definition. It never stores, logs or forwards it.
    if ([[gSelectionMeta objectForKey:@"types"] containsObject:@"word"] &&
        ![[gSelectionMeta objectForKey:@"protected"] boolValue]) {
        NSDictionary *peek = sourceExchange([NSDictionary dictionaryWithObject:@"peek" forKey:@"op"], 250);
        NSString *word = [peek objectForKey:@"text"];
        if ([[peek objectForKey:@"ok"] boolValue] && [word isKindOfClass:[NSString class]] && [word length] <= 48)
            [metaMsg setObject:word forKey:@"word"];
    }
    sendBrokerJSON(metaMsg);

    for (int i = 0; i < 8; i++) {
        NSDictionary *reply = readBrokerLine(1000);
        if (!reply) break;
        if ([[reply objectForKey:@"op"] isEqualToString:@"init_actions"]) {
            NSArray *selActs = [reply objectForKey:@"selection_actions"];
            if ([selActs isKindOfClass:[NSArray class]]) [gSelectionActions addObjectsFromArray:selActs];
            break;
        }
        if (!gPendingMessages) gPendingMessages = [NSMutableArray new];
        [gPendingMessages addObject:reply];
    }

    [NSApplication sharedApplication];
    [NSApp setDelegate:[ActionsApp new]];
    [NSApp run];
    [pool drain];
    return 0;
}
