// SPDX-License-Identifier: GPL-2.0-or-later
#import "LRViews.h"
#import "../kit/LumenUtility.inc"
#import "../kit/LumenScroll.inc"
#import "../kit/LumenBar.inc"
#import "../kit/LumenSidebar.inc"
#import "../kit/LumenSegments.inc"
#import "../kit/LumenTransport.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#import "../kit/LumenProgress.inc"
#import "../kit/LumenSend.inc"
#import "../kit/LumenNotesCapture.h"
#import "../notes/LNRecording.h"
#import "../kit/LumenClipboard.h"
#import "../kit/LumenIcons.h"
#include <errno.h>
#include <math.h>
#include <stddef.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

enum {
    LRRecordingRowHeight = 58,
    LRWaveformBarHeight = 56
};

// ---------------------------------------------------------------------------
// Assistant Socket Staging Helper ($XDG_RUNTIME_DIR/lumen-assistant.sock)
// ---------------------------------------------------------------------------

static BOOL lrSendAssistantStageOverSocket(NSString *socketPath, NSDictionary *payload) {
    if (![socketPath length] || !payload) return NO;
    NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
    if (![json length]) return NO;

    const char *cPath = [socketPath fileSystemRepresentation];
    size_t plen = strlen(cPath);
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    if (plen == 0 || plen >= sizeof(addr.sun_path)) return NO;

    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (fd < 0) return NO;
    struct timeval tv = { .tv_sec = 0, .tv_usec = 400000 };
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));

    addr.sun_family = AF_UNIX;
    memcpy(addr.sun_path, cPath, plen + 1);
    socklen_t addrLen = (socklen_t)(offsetof(struct sockaddr_un, sun_path) + plen + 1);
    if (connect(fd, (struct sockaddr *)&addr, addrLen) != 0) {
        close(fd);
        return NO;
    }

    // Drain initial state broadcast line non-fatally if already queued
    char sink[2048];
    recv(fd, sink, sizeof(sink), MSG_DONTWAIT);

    NSMutableData *wire = [NSMutableData dataWithData:json];
    [wire appendBytes:"\n" length:1];
    const uint8_t *ptr = (const uint8_t *)[wire bytes];
    NSUInteger rem = [wire length];
    BOOL sentOK = YES;
    while (rem > 0) {
        ssize_t n = send(fd, ptr, rem, MSG_NOSIGNAL);
        if (n <= 0) {
            if (n < 0 && errno == EINTR) continue;
            sentOK = NO;
            break;
        }
        ptr += (NSUInteger)n;
        rem -= (NSUInteger)n;
    }
    // Brief pause so broker thread reads the line before EOF
    usleep(25000);
    close(fd);
    return sentOK;
}

// ---------------------------------------------------------------------------
// Root Surface &Pane Views (Flipped, Semantic Palette, Non-Shifting Toast)
// ---------------------------------------------------------------------------

@interface LRSurfaceView : NSView {
    LRRecorderController *owner; // non-owning
}
- (void)setOwner:(LRRecorderController *)ctrl;
@end

@implementation LRSurfaceView
- (BOOL)isFlipped { return YES; }
- (void)setOwner:(LRRecorderController *)ctrl { owner = ctrl; }
- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [super resizeSubviewsWithOldSize:oldSize];
    [owner layoutInterface];
}
- (void)drawRect:(NSRect)dirtyRect {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.windowBg) setFill];
    NSRectFill(dirtyRect);
}
@end

@interface LRToastOverlayView : NSView {
    NSString *toastText;
}
- (void)setToastText:(NSString *)text;
@end

@implementation LRToastOverlayView
- (void)dealloc {
    [toastText release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point {
    (void)point;
    return nil;
}
- (void)setToastText:(NSString *)text {
    if (toastText != text) {
        [toastText release];
        toastText = [text copy];
        [self setHidden:![toastText length]];
        [self setNeedsDisplay:YES];
    }
}
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    if (![toastText length]) return;
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    NSFont *font = LMFontWeight(LMTypeCaptionSize, 500);
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName,
        LMRawColor(p.ink), NSForegroundColorAttributeName,
        nil];
    CGFloat maxW = MIN(360.0, MAX(120.0, NSWidth(b) - 32.0));
    NSSize sz = [toastText boundingRectWithSize:NSMakeSize(maxW - 28.0, 1000.0)
                                        options:NSStringDrawingUsesLineFragmentOrigin
                                     attributes:attrs].size;
    CGFloat pillW = MIN(maxW, ceil(sz.width) + 30.0);
    CGFloat pillH = MAX(34.0, ceil(sz.height) + 18.0);
    NSRect pill = NSMakeRect(round((NSWidth(b) - pillW) * 0.5),
                             MAX(8.0, NSHeight(b) - pillH - 16.0),
                             pillW, pillH);
    NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:pill xRadius:10.0 yRadius:10.0];
    [LMRawColor(p.controlBg) setFill];
    [bp fill];
    [LMRawColor(p.borderStrong) setStroke];
    [bp setLineWidth:1.0];
    [bp stroke];
    [toastText drawInRect:NSInsetRect(pill, 14.0, floor((pillH - ceil(sz.height)) * 0.5))
           withAttributes:attrs];
}
@end

@interface LRPaneContainerView : NSView {
    BOOL sidebarStyle;
    BOOL drawTrailingDivider;
}
- (void)setSidebarStyle:(BOOL)flag;
- (void)setDrawTrailingDivider:(BOOL)flag;
@end

@implementation LRPaneContainerView
- (BOOL)isFlipped { return YES; }
- (void)setSidebarStyle:(BOOL)flag { sidebarStyle = flag; [self setNeedsDisplay:YES]; }
- (void)setDrawTrailingDivider:(BOOL)flag { drawTrailingDivider = flag; [self setNeedsDisplay:YES]; }
- (void)drawRect:(NSRect)dirtyRect {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(sidebarStyle ? p.sidebarBg : p.windowBg) setFill];
    NSRectFill(dirtyRect);
    NSRect b = [self bounds];
    if (drawTrailingDivider && NSWidth(b) > 2) {
        BOOL rtl = LMViewIsRTL(self);
        CGFloat x = rtl ? 0.0 : (NSMaxX(b) - 1.0);
        [LMRawColor(p.border) setFill];
        NSRectFill(NSMakeRect(x, 0, 1.0, NSHeight(b)));
    }
}
@end

// ---------------------------------------------------------------------------
// LRRecorderWindow (Unified header document title + keyboard shortcuts)
// ---------------------------------------------------------------------------

@implementation LRRecorderWindow

- (NSString *)lumenDocumentTitle {
    id del = [self delegate];
    if ([del isKindOfClass:[LRRecorderController class]]) {
        LRRecorderController *ctrl = (LRRecorderController *)del;
        if ([[ctrl capture] isActive]) {
            NSString *stateWord = [[ctrl capture] isPaused] ? @"Paused" : @"Recording";
            return [NSString stringWithFormat:@"%@ · %@",
                    stateWord, LRFormatTimestamp([[ctrl capture] elapsedSeconds])];
        }
        LRRecording *sel = [ctrl selectedRecording];
        if (sel) return [sel title];
    }
    return @"Recorder";
}

- (BOOL)performKeyEquivalent:(NSEvent *)event {
    NSUInteger flags = [event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask | NSShiftKeyMask | NSAlternateKeyMask);
    NSString *chars = [[event charactersIgnoringModifiers] lowercaseString];
    if ((flags == NSControlKeyMask || flags == (NSControlKeyMask | NSShiftKeyMask) ||
         flags == (NSCommandKeyMask | NSShiftKeyMask) || flags == NSCommandKeyMask) &&
        [chars isEqualToString:@"w"]) {
        [self performClose:self];
        return YES;
    }
    id del = [self delegate];
    if ([del isKindOfClass:[LRRecorderController class]] &&
        [(LRRecorderController *)del handleWindowKeyEvent:event]) {
        return YES;
    }
    return [super performKeyEquivalent:event];
}

- (void)sendEvent:(NSEvent *)event {
    if ([event type] == NSKeyDown) {
        id del = [self delegate];
        if ([del isKindOfClass:[LRRecorderController class]] &&
            [(LRRecorderController *)del handleWindowKeyEvent:event]) {
            return;
        }
    }
    [super sendEvent:event];
}

@end

// ---------------------------------------------------------------------------
// LRRecordingListView (Sidebar LMRowList of Recordings + Search Snippets)
// ---------------------------------------------------------------------------

@implementation LRRecordingListView

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        [self setTracksHoveredRow:YES];
    }
    return self;
}

- (void)dealloc {
    [items release];
    [highlightQuery release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }
- (void)setController:(LRRecorderController *)ctrl { controller = ctrl; }

- (NSString *)accessibilityLabel {
    return @"Recordings";
}

- (void)reloadWithRecordings:(NSArray *)list
                  selectedId:(NSString *)selectedId
                       query:(NSString *)query {
    [items release];
    items = [list copy];
    [highlightQuery release];
    highlightQuery = [query copy];

    NSMutableArray *keys = [NSMutableArray arrayWithCapacity:[items count]];
    for (LRRecording *rec in items) {
        [keys addObject:[rec recordingId]];
    }

    CGFloat totalH = MAX(120.0, (CGFloat)[items count] * LRRecordingRowHeight + LMSpace3 * 2);
    CGFloat w = [self superview] ? NSWidth([[self superview] bounds]) : NSWidth([self frame]);
    [self setFrameSize:NSMakeSize(MAX(160.0, w), totalH)];
    [self publishRows:keys selected:selectedId];
    [self setNeedsDisplay:YES];
}

- (NSRect)rectForRow:(NSUInteger)i {
    if (i >= [items count]) return NSZeroRect;
    CGFloat w = MAX(120.0, NSWidth([self bounds]) - LMSpace2 * 2);
    return NSMakeRect(LMSpace2, LMSpace2 + (CGFloat)i * LRRecordingRowHeight, w, LRRecordingRowHeight - 2.0);
}

- (NSString *)findTitleForRow:(NSUInteger)i { return i < [items count] ? [(LRRecording *)[items objectAtIndex:i] title] : nil; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [items count]) return @"";
    LRRecording *rec = [items objectAtIndex:i];
    return [NSString stringWithFormat:@"%@, %@, %@",
            [rec title], LRCaptureSourceDisplayLabel([rec source]), [rec formattedDuration]];
}

- (BOOL)selectRow:(NSUInteger)i {
    if (i >= [items count]) return NO;
    LRRecording *rec = [items objectAtIndex:i];
    return [controller selectRecording:rec moveToDetail:NO];
}

- (BOOL)activateRow:(NSUInteger)i {
    if (i >= [items count]) return NO;
    LRRecording *rec = [items objectAtIndex:i];
    return [controller selectRecording:rec moveToDetail:YES];
}

- (void)mouseDown:(NSEvent *)event {
    [[self window] makeFirstResponder:self];
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    for (NSUInteger i = 0; i < [items count]; i++) {
        if (NSPointInRect(pt, [self rectForRow:i])) {
            [self activateRow:i];
            return;
        }
    }
    [super mouseDown:event];
}

- (void)drawRect:(NSRect)dirtyRect {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.sidebarBg) setFill];
    NSRectFill(dirtyRect);

    if (![items count]) {
        NSString *emptyMsg = [highlightQuery length]
            ? @"No recordings match your search."
            : @"No recordings yet. Press Record (Ctrl+R) to capture audio.";
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(LMTypeCaptionSize, NO), NSFontAttributeName,
            LMRawColor(p.muted), NSForegroundColorAttributeName,
            nil];
        NSRect r = NSInsetRect([self bounds], LMSpace4, LMSpace5);
        [emptyMsg drawInRect:r withAttributes:attrs];
        return;
    }

    NSString *selId = [[controller selectedRecording] recordingId];
    for (NSUInteger i = 0; i < [items count]; i++) {
        NSRect rowRect = [self rectForRow:i];
        if (!NSIntersectsRect(rowRect, dirtyRect)) continue;
        [self drawSelectionForRow:i inRect:rowRect];

        LRRecording *rec = [items objectAtIndex:i];
        BOOL isSel = [selId length] && [[rec recordingId] isEqualToString:selId];
        NSFont *titleFont = LMFontWeight(LMTypeBodySize, isSel ? 600 : 500);
        NSFont *subFont = LMFont(LMTypeCaptionSize, NO);

        CGFloat textX = NSMinX(rowRect) + LMSpace3;
        CGFloat textW = MAX(40.0, NSWidth(rowRect) - LMSpace3 * 2);

        LMDrawLabel([rec title],
                    NSMakeRect(textX, NSMinY(rowRect) + 8.0, textW, 20.0),
                    titleFont,
                    LMRawColor(p.ink));

        NSString *subText = [rec subtitleSummary];
        if ([highlightQuery length]) {
            NSIndexSet *hits = [rec matchingSegmentIndicesForQuery:highlightQuery];
            if ([hits count] > 0) {
                NSUInteger firstIdx = [hits firstIndex];
                if (firstIdx < [[rec segments] count]) {
                    LRTranscriptSegment *seg = [[rec segments] objectAtIndex:firstIdx];
                    subText = [seg formattedRowText];
                }
            }
        }
        LMDrawLabel(subText,
                    NSMakeRect(textX, NSMinY(rowRect) + 30.0, textW, 18.0),
                    subFont,
                    LMRawColor(isSel ? p.mutedStrong : p.muted));
    }
}

@end

// ---------------------------------------------------------------------------
// LRTranscriptListView (Timestamped [You]/[System] Rows + Click-to-Scrub)
// ---------------------------------------------------------------------------

@implementation LRTranscriptListView

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        rowRects = [[NSMutableArray alloc] init];
        [self setTracksHoveredRow:YES];

        noticeProgress = [[[LMProgress alloc] initWithFrame:NSZeroRect] autorelease];
        [noticeProgress setActive:NO];
        [self addSubview:noticeProgress];
        noticeButton = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
        [noticeButton setHidden:YES];
        [self addSubview:noticeButton];
    }
    return self;
}

- (void)dealloc {
    [segments release];
    [rowRects release];
    [activeSegmentId release];
    [highlightQuery release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }
- (void)setController:(LRRecorderController *)ctrl { controller = ctrl; }

- (NSString *)accessibilityLabel {
    if ([segments count]) return @"Transcript";
    NSDictionary *notice = [controller transcriptNotice];
    NSString *detail = [notice objectForKey:@"detail"];
    NSString *text = [notice objectForKey:@"text"] ?: @"Transcript";
    return detail ? [NSString stringWithFormat:@"%@ %@", text, detail] : text;
}

static CGFloat lrTextHeight(NSString *text, CGFloat width, NSDictionary *attrs) {
    if (!text) return 0.0;
    return ceil(NSHeight([text boundingRectWithSize:NSMakeSize(width, 2000.0)
                                            options:NSStringDrawingUsesLineFragmentOrigin
                                         attributes:attrs])) + 4.0;
}

- (void)layoutNotice {
    NSDictionary *notice = [controller transcriptNotice];
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:LMFont(LMTypeBodySize, NO)
                                                      forKey:NSFontAttributeName];
    CGFloat pad = cachedLayoutWidth < 420.0 ? LMSpace2 : LMSpace5;
    CGFloat width = MAX(100.0, cachedLayoutWidth - pad * 2);
    CGFloat y = pad;
    CGFloat h = lrTextHeight([notice objectForKey:@"text"], width, attrs);
    noticeTextRect = NSMakeRect(pad, y, width, h);
    y += h;
    h = lrTextHeight([notice objectForKey:@"detail"], width, attrs);
    noticeDetailRect = NSMakeRect(pad, y + LMSpace1, width, h);
    if (h > 0.0) y += h + LMSpace1;

    NSNumber *percent = [notice objectForKey:@"percent"];
    if (percent) {
        y += LMSpace2;
        [noticeProgress setFrame:NSMakeRect(pad, y, MIN(width, 320.0), LMSizeProgressHeight)];
        [noticeProgress setCompleted:[percent unsignedIntegerValue] total:100
                               label:@"Turning speech into words"];
        if ([[notice objectForKey:@"running"] boolValue]) {
            [noticeProgress setWorkingDelayed:YES];
        } else {
            [noticeProgress setWorking:NO];
            [noticeProgress setActive:YES];
        }
        y += LMSizeProgressHeight;
    } else {
        [noticeProgress setWorkingDelayed:NO];
    }

    NSString *label = [notice objectForKey:@"button"];
    if (label) {
        y += LMSpace2;
        [noticeButton configure:@"transcript_job" label:label selected:NO palette:LMPaletteCurrent()];
        [noticeButton setOutlined:YES];
        [noticeButton setTarget:controller];
        [noticeButton setAction:@selector(transcriptNoticeAction:)];
        [noticeButton setToolTip:[notice objectForKey:@"name"]];
        CGFloat buttonW = MIN(width, ceil([noticeButton fittingSize].width) + 4.0);
        [noticeButton setFrame:NSMakeRect(pad, y, MAX(96.0, buttonW), LMSizeTarget)];
        y += LMSizeTarget;
    }
    [noticeButton setHidden:label == nil];
    [self setFrameSize:NSMakeSize(cachedLayoutWidth, MAX(y + pad, NSHeight([[self superview] bounds])))];
}

- (void)reloadNotice {
    if ([segments count]) return;
    [self layoutNotice];
    [self setNeedsDisplay:YES];
}

- (void)recomputeLayoutForWidth:(CGFloat)width {
    if (width < 180.0) width = 180.0;
    cachedLayoutWidth = width;
    [rowRects removeAllObjects];
    if (![segments count]) {
        [self layoutNotice];
        return;
    }
    [noticeProgress setWorkingDelayed:NO];
    [noticeButton setHidden:YES];

    NSFont *bodyFont = LMFont(LMTypeBodySize, NO);
    NSDictionary *bodyAttrs = [NSDictionary dictionaryWithObject:bodyFont forKey:NSFontAttributeName];
    CGFloat rowW = MAX(140.0, width - LMSpace4 * 2);
    CGFloat proseXOffset = 148.0;
    if (rowW < 340.0) proseXOffset = 122.0;
    CGFloat proseW = MAX(80.0, rowW - proseXOffset - LMSpace3);

    CGFloat y = LMSpace3;
    for (LRTranscriptSegment *seg in segments) {
        NSRect bound = [[seg text] boundingRectWithSize:NSMakeSize(proseW, 2000.0)
                                                options:NSStringDrawingUsesLineFragmentOrigin
                                             attributes:bodyAttrs];
        CGFloat rowH = MAX(40.0, ceil(NSHeight(bound)) + 18.0);
        [rowRects addObject:[NSValue valueWithRect:NSMakeRect(LMSpace3, y, rowW, rowH)]];
        y += rowH + 4.0;
    }

    CGFloat totalH = MAX(160.0, y + LMSpace4);
    [self setFrameSize:NSMakeSize(width, totalH)];
}

- (void)reloadWithSegments:(NSArray *)segs
           activeSegmentId:(NSString *)activeId
                     query:(NSString *)query
                  forWidth:(CGFloat)width {
    [segments release];
    segments = [segs copy];
    [activeSegmentId release];
    activeSegmentId = [activeId copy];
    [highlightQuery release];
    highlightQuery = [query copy];

    [self recomputeLayoutForWidth:width];

    NSMutableArray *keys = [NSMutableArray arrayWithCapacity:[segments count]];
    for (LRTranscriptSegment *seg in segments) {
        [keys addObject:[seg segmentId]];
    }
    NSString *sel = ([activeSegmentId length] && [keys containsObject:activeSegmentId])
        ? activeSegmentId
        : ([keys count] ? [keys objectAtIndex:0] : nil);
    [self publishRows:keys selected:sel];
    [self setNeedsDisplay:YES];
}

- (void)setActiveSegmentId:(NSString *)activeId scrollVisible:(BOOL)scroll {
    if ((activeSegmentId == activeId) ||
        (activeSegmentId && activeId && [activeSegmentId isEqualToString:activeId])) {
        return;
    }
    [activeSegmentId release];
    activeSegmentId = [activeId copy];

    NSMutableArray *keys = [NSMutableArray arrayWithCapacity:[segments count]];
    NSUInteger foundIdx = NSNotFound;
    for (NSUInteger i = 0; i < [segments count]; i++) {
        NSString *sid = [[segments objectAtIndex:i] segmentId];
        [keys addObject:sid];
        if ([activeSegmentId length] && [sid isEqualToString:activeSegmentId]) {
            foundIdx = i;
        }
    }
    [self publishRows:keys selected:activeSegmentId];
    if (scroll && foundIdx != NSNotFound && foundIdx < [rowRects count]) {
        [self scrollRectToVisible:NSInsetRect([[rowRects objectAtIndex:foundIdx] rectValue], 0, -8.0)];
    }
    [self setNeedsDisplay:YES];
}

- (NSRect)rectForRow:(NSUInteger)i {
    if (i >= [rowRects count]) return NSZeroRect;
    return [[rowRects objectAtIndex:i] rectValue];
}

- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i >= [segments count]) return @"";
    return [[segments objectAtIndex:i] formattedRowText];
}

- (BOOL)selectRow:(NSUInteger)i {
    if (i >= [segments count]) return NO;
    LRTranscriptSegment *seg = [segments objectAtIndex:i];
    [self setActiveSegmentId:[seg segmentId] scrollVisible:YES];
    return YES;
}

- (BOOL)activateRow:(NSUInteger)i {
    if (i >= [segments count]) return NO;
    [controller scrubToSegmentAtIndex:i autoPlay:YES];
    return YES;
}

- (void)mouseDown:(NSEvent *)event {
    [[self window] makeFirstResponder:self];
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    for (NSUInteger i = 0; i < [rowRects count]; i++) {
        if (NSPointInRect(pt, [[rowRects objectAtIndex:i] rectValue])) {
            BOOL autoPlay = ([event modifierFlags] & NSShiftKeyMask) == 0;
            [controller scrubToSegmentAtIndex:i autoPlay:autoPlay];
            return;
        }
    }
    [super mouseDown:event];
}

- (void)drawRect:(NSRect)dirtyRect {
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.canvas) setFill];
    NSRectFill(dirtyRect);

    if (fabs(NSWidth([self bounds]) - cachedLayoutWidth) > 2.0 && [segments count] > 0) {
        [self recomputeLayoutForWidth:NSWidth([self bounds])];
    }

    if (![segments count]) {
        NSDictionary *notice = [controller transcriptNotice];
        NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(LMTypeBodySize, NO), NSFontAttributeName,
            LMRawColor(p.ink), NSForegroundColorAttributeName,
            nil];
        NSDictionary *quiet = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(LMTypeBodySize, NO), NSFontAttributeName,
            LMRawColor(p.muted), NSForegroundColorAttributeName,
            nil];
        [[notice objectForKey:@"text"] drawInRect:noticeTextRect
            withAttributes:([notice objectForKey:@"button"] ? attrs : quiet)];
        [[notice objectForKey:@"detail"] drawInRect:noticeDetailRect withAttributes:quiet];
        return;
    }

    NSFont *timeFont = LMFontWeight(LMTypeCaptionSize, 600);
    NSFont *badgeFont = LMFontWeight(LMTypeCaptionSize, 600);
    NSFont *bodyFont = LMFont(LMTypeBodySize, NO);
    NSString *qLow = [[highlightQuery lowercaseString]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];

    for (NSUInteger i = 0; i < [segments count] && i < [rowRects count]; i++) {
        NSRect row = [[rowRects objectAtIndex:i] rectValue];
        if (!NSIntersectsRect(row, dirtyRect)) continue;
        [self drawSelectionForRow:i inRect:row];

        LRTranscriptSegment *seg = [segments objectAtIndex:i];
        BOOL isActive = [activeSegmentId length] && [[seg segmentId] isEqualToString:activeSegmentId];
        BOOL isYou = [[seg speaker] isEqualToString:@"You"];
        BOOL queryHit = [qLow length] &&
            ([[[seg formattedRowText] lowercaseString] rangeOfString:qLow].location != NSNotFound);

        if (queryHit && !isActive) {
            NSBezierPath *hl = [NSBezierPath bezierPathWithRoundedRect:row xRadius:8.0 yRadius:8.0];
            [[LMRawColor(p.accentSoft) colorWithAlphaComponent:0.55] setFill];
            [hl fill];
        }

        // 1. Tabular timestamp ("00:12 ·")
        NSDictionary *timeAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            timeFont, NSFontAttributeName,
            LMRawColor(isActive ? p.accentText : p.mutedStrong), NSForegroundColorAttributeName,
            nil];
        NSString *tsStr = [NSString stringWithFormat:@"%@ ·", [seg formattedTimestamp]];
        LMDrawTabularString(tsStr, NSMakePoint(NSMinX(row) + 12.0, NSMinY(row) + 10.0), timeAttrs);

        // 2. Speaker badge
        NSString *spkText = [seg speaker];
        CGFloat badgeX = NSMinX(row) + (NSWidth(row) < 340.0 ? 60.0 : 68.0);
        CGFloat badgeW = (NSWidth(row) < 340.0) ? 56.0 : 68.0;
        NSRect badgeRect = NSMakeRect(badgeX, NSMinY(row) + 8.0, badgeW, 22.0);
        NSBezierPath *badgePath = [NSBezierPath bezierPathWithRoundedRect:badgeRect xRadius:6.0 yRadius:6.0];
        [LMRawColor(isYou ? p.accentSoft : p.surfaceAltBg) setFill];
        [badgePath fill];
        [LMRawColor(isYou ? p.accentBorder : p.border) setStroke];
        [badgePath setLineWidth:1.0];
        [badgePath stroke];

        NSDictionary *badgeAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            badgeFont, NSFontAttributeName,
            LMRawColor(isYou ? p.accentText : p.mutedStrong), NSForegroundColorAttributeName,
            nil];
        NSSize bSz = [spkText sizeWithAttributes:badgeAttrs];
        [spkText drawAtPoint:NSMakePoint(NSMinX(badgeRect) + round((badgeW - bSz.width) * 0.5),
                                         NSMinY(badgeRect) + round((22.0 - bSz.height) * 0.5))
              withAttributes:badgeAttrs];

        // 3. Transcript prose
        CGFloat proseX = NSMaxX(badgeRect) + 10.0;
        CGFloat proseW = MAX(60.0, NSMaxX(row) - proseX - 12.0);
        NSDictionary *bodyAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
            bodyFont, NSFontAttributeName,
            LMRawColor(p.ink), NSForegroundColorAttributeName,
            nil];
        [[seg text] drawInRect:NSMakeRect(proseX, NSMinY(row) + 9.0, proseW, NSHeight(row) - 14.0)
                withAttributes:bodyAttrs];
    }
}

@end

// ---------------------------------------------------------------------------
// LRWaveformView (Live Level & Scrubbable Waveform Bar)
// ---------------------------------------------------------------------------

@implementation LRWaveformView

- (void)dealloc {
    [peaks release];
    [statusBadge release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }
- (void)setController:(LRRecorderController *)ctrl { controller = ctrl; }

- (NSString *)accessibilityLabel {
    return recordingActive ? @"Sound being recorded" : @"Position in the recording";
}

- (void)updateWithPeaks:(NSArray *)waveformPeaks
              liveLevel:(double)level
                elapsed:(double)elapsed
               duration:(double)duration
              recording:(BOOL)isRec
                 paused:(BOOL)isPaused
                  badge:(NSString *)badge {
    [peaks release];
    peaks = [waveformPeaks copy];
    liveLevel = MIN(1.0, MAX(0.0, level));
    elapsedSeconds = MAX(0.0, elapsed);
    durationSeconds = MAX(0.0, duration);
    progressFraction = (durationSeconds > 0.0) ? MIN(1.0, MAX(0.0, elapsedSeconds / durationSeconds)) : 0.0;
    recordingActive = isRec;
    recordingPaused = isPaused;
    [statusBadge release];
    statusBadge = [badge copy];
    [self setNeedsDisplay:YES];
}

- (void)scrubWithEvent:(NSEvent *)event {
    if (recordingActive || durationSeconds <= 0.0) return;
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    NSRect waveArea = NSInsetRect([self bounds], 14.0, 8.0);
    waveArea.size.width = MAX(40.0, NSWidth(waveArea) - 116.0);
    double frac = (pt.x - NSMinX(waveArea)) / NSWidth(waveArea);
    frac = MIN(1.0, MAX(0.0, frac));
    [controller scrubToFraction:frac];
}

- (void)mouseDown:(NSEvent *)event {
    if (recordingActive || durationSeconds <= 0.0) return;
    scrubbing = YES;
    [self scrubWithEvent:event];
}

- (void)mouseDragged:(NSEvent *)event {
    if (scrubbing) [self scrubWithEvent:event];
}

- (void)mouseUp:(NSEvent *)event {
    if (scrubbing) {
        [self scrubWithEvent:event];
        scrubbing = NO;
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    LMPalette p = LMPaletteCurrent();
    NSRect b = [self bounds];
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:b xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [LMRawColor(p.surfaceAltBg) setFill];
    [plate fill];
    [LMRawColor(recordingActive && !recordingPaused ? p.critical : p.border) setStroke];
    [plate setLineWidth:1.0];
    [plate stroke];

    // Trailing tabular clock readout
    NSFont *clockFont = LMFontWeight(LMTypeBodySize, 600);
    NSString *clockStr = recordingActive
        ? LRFormatTimestamp(elapsedSeconds)
        : [NSString stringWithFormat:@"%@ / %@",
           LRFormatTimestamp(elapsedSeconds), LRFormatTimestamp(durationSeconds)];
    NSDictionary *clockAttrs = [NSDictionary dictionaryWithObjectsAndKeys:
        clockFont, NSFontAttributeName,
        LMRawColor(recordingActive && !recordingPaused ? p.critical : p.ink), NSForegroundColorAttributeName,
        nil];
    NSSize clockSz = LMMeasureTabularString(clockStr, clockAttrs);
    CGFloat clockX = MAX(16.0, NSMaxX(b) - clockSz.width - 14.0);
    LMDrawTabularString(clockStr,
                        NSMakePoint(clockX, round((NSHeight(b) - clockSz.height) * 0.5)),
                        clockAttrs);

    CGFloat leftX = 14.0;
    if (recordingActive) {
        // Recording status indicator dot
        NSRect dot = NSMakeRect(leftX, round((NSHeight(b) - 10.0) * 0.5), 10.0, 10.0);
        [LMRawColor(recordingPaused ? p.warning : p.critical) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:dot] fill];
        leftX += 18.0;

        if ([statusBadge length] && NSWidth(b) >= 420.0) {
            NSFont *bFont = LMFontWeight(LMTypeCaptionSize, 600);
            LMDrawLabel(statusBadge,
                        NSMakeRect(leftX, round((NSHeight(b) - 18.0) * 0.5), 130.0, 18.0),
                        bFont,
                        LMRawColor(recordingPaused ? p.warning : p.critical));
            leftX += 136.0;
        }
    }

    CGFloat barsRight = MAX(leftX + 32.0, clockX - 14.0);
    NSRect barsRect = NSMakeRect(leftX, 10.0, MAX(24.0, barsRight - leftX), MAX(16.0, NSHeight(b) - 20.0));
    NSUInteger barCount = (NSUInteger)MAX(12, MIN(64, floor(NSWidth(barsRect) / 5.0)));
    CGFloat step = NSWidth(barsRect) / (CGFloat)barCount;
    CGFloat barW = MAX(2.0, MIN(3.5, step - 2.0));

    NSUInteger peakCount = [peaks count];
    for (NSUInteger i = 0; i < barCount; i++) {
        double amp = 0.08;
        if (peakCount > 0) {
            if (recordingActive) {
                // Show most recent bars marching from left to right
                NSInteger srcIdx = (NSInteger)peakCount - (NSInteger)barCount + (NSInteger)i;
                if (srcIdx >= 0 && (NSUInteger)srcIdx < peakCount) {
                    amp = [[peaks objectAtIndex:(NSUInteger)srcIdx] doubleValue];
                } else {
                    amp = 0.06;
                }
            } else {
                NSUInteger srcIdx = (i * peakCount) / barCount;
                if (srcIdx < peakCount) {
                    amp = [[peaks objectAtIndex:srcIdx] doubleValue];
                }
            }
        }
        CGFloat bh = MAX(4.0, round(amp * NSHeight(barsRect)));
        CGFloat bx = NSMinX(barsRect) + round((CGFloat)i * step);
        CGFloat by = NSMinY(barsRect) + round((NSHeight(barsRect) - bh) * 0.5);
        NSRect br = NSMakeRect(bx, by, barW, bh);

        BOOL played = !recordingActive && durationSeconds > 0.0 &&
                      (((double)(i + 1) / (double)barCount) <= progressFraction + 0.005);
        NSColor *barColor = recordingActive
            ? LMRawColor(recordingPaused ? p.muted : p.critical)
            : LMRawColor(played ? p.accentFill : p.track);
        [barColor setFill];
        [[NSBezierPath bezierPathWithRoundedRect:br xRadius:barW * 0.5 yRadius:barW * 0.5] fill];
    }

    // Playhead indicator when loaded and not recording
    if (!recordingActive && durationSeconds > 0.0) {
        CGFloat px = NSMinX(barsRect) + round(progressFraction * NSWidth(barsRect));
        px = MIN(NSMaxX(barsRect) - 1.0, MAX(NSMinX(barsRect), px));
        [LMRawColor(p.accentText) setFill];
        NSRectFill(NSMakeRect(px, NSMinY(barsRect) - 2.0, 2.0, NSHeight(barsRect) + 4.0));
    }
}

@end

// ---------------------------------------------------------------------------
// LRRecorderController
// ---------------------------------------------------------------------------

@interface LRRecorderController (LRPrivate)
- (void)refreshControlsState;
- (BOOL)showsWords;
- (NSString *)activeSegmentIdForCurrentPosition;
- (void)commitRenameRecording:(id)sender;
- (NSDictionary *)backend;
- (BOOL)canMakeTranscriptOf:(LRRecording *)rec;
- (void)refreshNotesButton;
- (void)sendToNotesWithTranscript:(BOOL)words;
@end

@implementation LRRecorderController

- (instancetype)initWithStore:(LRStore *)aStore headless:(BOOL)headless {
    if ((self = [super init])) {
        store = aStore ? [aStore retain] : [[LRStore alloc] initWithDataDirectory:nil];
        headlessTestMode = headless;
        [store seedDemoRecordingsIfNeeded:NO];

        capture = [[LRCaptureSession alloc] init];
        [capture setDelegate:self];
        player = [[LRPlayer alloc] init];
        [player setDelegate:self];

        [store recoverUnsavedRecordings];
        transcriptions = [[NSMutableArray alloc] init];
        // Nothing is being turned into words yet, whatever an earlier run left.
        BOOL interrupted = NO;
        for (LRRecording *rec in [store allRecordings]) {
            if (![[rec transcriptionStatus] isEqualToString:@"transcribing"]) continue;
            [rec setTranscriptionStatus:@"canceled"];
            interrupted = YES;
        }
        if (interrupted) [store save:NULL];

        selectedSource = LRSourceMeetingDual;
        searchQuery = [@"" retain];
        compactPage = LMDetail;

        NSArray *all = [store allRecordings];
        if ([all count] > 0) {
            LRRecording *first = [all objectAtIndex:0];
            selectedRecordingId = [[first recordingId] copy];
            selectedSource = [first source];
            [player loadRecording:first audioPath:[store audioPathForRecording:first]];
        } else {
            compactPage = LMDetail;
        }

        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(appearanceDidChange:)
                                                     name:LMAppearanceDidChangeNotification
                                                   object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(applicationDidBecomeActive:)
                                                     name:NSApplicationDidBecomeActiveNotification
                                                   object:nil];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (toastTimer) { [toastTimer invalidate]; [toastTimer release]; toastTimer = nil; }
    if (recordingActivity) {
        [recordingActivity finish];
        [recordingActivity release];
        recordingActivity = nil;
    }
    for (LRTranscription *job in transcriptions) [job cancel];
    [transcriptions release];
    [transcriptActivity finish];
    [transcriptActivity release];
    [backend release];
    [capture setDelegate:nil];
    [capture cancelAndCleanup];
    [capture release];
    [player setDelegate:nil];
    [player stop];
    [player release];
    [store release];
    [forwardRecordingId release];
    [selectedRecordingId release];
    [searchQuery release];
    [toastMessage release];
    [lastAssistantStagePayload release];
    [lastEditorOpenedPath release];
    [mainWindow setDelegate:nil];
    [mainWindow release];
    [super dealloc];
}

- (LRStore *)store { return store; }
- (LRCaptureSession *)capture { return capture; }
- (LRPlayer *)player { return player; }
- (NSWindow *)mainWindow { return mainWindow; }
- (LRCaptureSource)selectedSource { return selectedSource; }
- (NSString *)searchQuery { return searchQuery ?: @""; }
- (NSDictionary *)lastAssistantStagePayload { return lastAssistantStagePayload; }
- (NSString *)lastEditorOpenedPath { return lastEditorOpenedPath; }

- (LRRecording *)selectedRecording {
    if (![selectedRecordingId length]) return nil;
    return [store recordingForId:selectedRecordingId];
}

- (void)appearanceDidChange:(NSNotification *)note {
    (void)note;
    [self refreshControlsState];
    [rootSurface setNeedsDisplay:YES];
    [sidebarPane setNeedsDisplay:YES];
    [detailPane setNeedsDisplay:YES];
    [recordingListView setNeedsDisplay:YES];
    [transcriptListView setNeedsDisplay:YES];
    [waveformView setNeedsDisplay:YES];
}

// ---------------------------------------------------------------------------
// Window Construction & Adaptive Layout
// ---------------------------------------------------------------------------

- (LMBarButton *)makeBarButtonWithCommand:(NSString *)cmd
                                    label:(NSString *)lbl
                                     icon:(NSInteger)icon
                                   action:(SEL)action
                                  tooltip:(NSString *)tip {
    LMPalette p = LMPaletteCurrent();
    LMBarButton *btn = [[[LMBarButton alloc] initWithFrame:NSMakeRect(0, 0, 96, LMSizeTarget)] autorelease];
    [btn configure:cmd label:lbl selected:NO palette:p];
    if (icon >= 0) [btn setIcon:icon];
    [btn setOutlined:YES];
    [btn setTarget:self];
    [btn setAction:action];
    if ([tip length]) [btn setToolTip:tip];
    return btn;
}

- (void)ensureWindowBuilt {
    if (mainWindow) return;

    NSUInteger style = NSTitledWindowMask | NSClosableWindowMask |
                       NSMiniaturizableWindowMask | NSResizableWindowMask;
    mainWindow = [[LRRecorderWindow alloc] initWithContentRect:NSMakeRect(120, 90, 960, 620)
                                                     styleMask:style
                                                       backing:NSBackingStoreBuffered
                                                         defer:NO];
    [mainWindow setReleasedWhenClosed:NO];
    [mainWindow setTitle:@"Recorder"];
    [mainWindow setContentMinSize:NSMakeSize(320, 480)];
    [mainWindow restoreUtilityGeometry:[[NSUserDefaults standardUserDefaults] dictionaryForKey:@"RecorderWindowGeometry"]];
    [mainWindow setDelegate:self];

    LRSurfaceView *surf = [[[LRSurfaceView alloc] initWithFrame:[[mainWindow contentView] bounds]] autorelease];
    [surf setOwner:self];
    [surf setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [mainWindow setContentView:surf];
    rootSurface = surf;

    Class hdr = LMHeaderClass();
    if ([hdr respondsToSelector:@selector(attachTo:title:)]) {
        [hdr attachTo:rootSurface title:@"Recorder"];
    }

    // --- Sidebar Pane ---
    LRPaneContainerView *sPane = [[[LRPaneContainerView alloc] initWithFrame:NSZeroRect] autorelease];
    [sPane setSidebarStyle:YES];
    [sPane setDrawTrailingDivider:YES];
    [rootSurface addSubview:sPane];
    sidebarPane = sPane;

    searchField = [[[LMBarField alloc] initWithFrame:NSMakeRect(0, 0, 180, LMSizeTarget)] autorelease];
    [searchField setSearchMode:YES];
    [[searchField cell] setPlaceholderString:@"Search recordings…"];
    [searchField setFont:LMFont(LMTypeBodySize, NO)];
    [searchField setDelegate:self];
    [searchField setToolTip:@"Search titles and spoken words (Ctrl+F)"];
    [sidebarPane addSubview:searchField];

    newRecordButton = [self makeBarButtonWithCommand:@"new_record"
                                               label:@"New"
                                                icon:LMIconPlus
                                              action:@selector(startNewRecording:)
                                             tooltip:@"Start New Recording (Ctrl+R)"];
    [newRecordButton setTonal:YES];
    [sidebarPane addSubview:newRecordButton];

    recordingScroll = [[[LMScrollView alloc] initWithFrame:NSMakeRect(0, 0, 260, 400)] autorelease];
    [recordingScroll setHasVerticalScroller:YES];
    [recordingScroll setHasHorizontalScroller:NO];
    [recordingScroll setDrawsBackground:NO];
    recordingListView = [[[LRRecordingListView alloc] initWithFrame:NSMakeRect(0, 0, 260, 400)] autorelease];
    [recordingListView setController:self];
    [recordingScroll setDocumentView:recordingListView];
    [sidebarPane addSubview:recordingScroll];

    // --- Main Detail Pane ---
    LRPaneContainerView *dPane = [[[LRPaneContainerView alloc] initWithFrame:NSZeroRect] autorelease];
    [dPane setSidebarStyle:NO];
    [dPane setDrawTrailingDivider:NO];
    [rootSurface addSubview:dPane];
    detailPane = dPane;

    backToListButton = [self makeBarButtonWithCommand:@"back_recordings"
                                                label:@"Recordings"
                                                 icon:LMIconBack
                                               action:@selector(navigateBackToList:)
                                              tooltip:@"Back to Recordings list (Alt+Left)"];
    [detailPane addSubview:backToListButton];

    sourceSegments = [[[LMSegments alloc] initWithFrame:NSMakeRect(0, 0, 380, LMSizeTarget)
                                                 labels:[NSArray arrayWithObjects:
                                                         @"Microphone",
                                                         @"System Audio",
                                                         @"Meeting",
                                                         nil]
                                                 target:self
                                                 action:@selector(sourceSegmentChanged:)] autorelease];
    [sourceSegments setSelectedIndex:(NSInteger)selectedSource];
    [detailPane addSubview:sourceSegments];

    titleLabel = [[[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 400, 28)] autorelease];
    [titleLabel setEditable:NO];
    [titleLabel setSelectable:NO];
    [titleLabel setBezeled:NO];
    [titleLabel setDrawsBackground:NO];
    [titleLabel setFont:LMFontWeight(20.0, 600)];
    [detailPane addSubview:titleLabel];

    renameField = [[[LMBarField alloc] initWithFrame:NSMakeRect(0, 0, 360, LMSizeTarget)] autorelease];
    [renameField setFont:LMFontWeight(15.0, 600)];
    [renameField setDelegate:self];
    [renameField setTarget:self];
    [renameField setAction:@selector(commitRenameRecording:)];
    [renameField setHidden:YES];
    [detailPane addSubview:renameField];

    metaLabel = [[[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 400, 20)] autorelease];
    [metaLabel setEditable:NO];
    [metaLabel setSelectable:NO];
    [metaLabel setBezeled:NO];
    [metaLabel setDrawsBackground:NO];
    [metaLabel setFont:LMFont(LMTypeCaptionSize, NO)];
    [detailPane addSubview:metaLabel];

    waveformView = [[[LRWaveformView alloc] initWithFrame:NSMakeRect(0, 0, 500, LRWaveformBarHeight)] autorelease];
    [waveformView setController:self];
    [detailPane addSubview:waveformView];

    // Transport Controls
    recordButton = [self makeBarButtonWithCommand:@"record"
                                            label:@"Record"
                                             icon:-1
                                           action:@selector(startOrToggleRecord:)
                                          tooltip:@"Start or Pause Recording (Ctrl+R)"];
    [recordButton setPrimary:YES];
    [detailPane addSubview:recordButton];

    stopRecordButton = [self makeBarButtonWithCommand:@"stop_recording"
                                                label:@"Stop"
                                                 icon:LMIconStop
                                               action:@selector(stopRecording:)
                                              tooltip:@"Stop Recording (Ctrl+.)"];
    [stopRecordButton setHidden:YES];
    [detailPane addSubview:stopRecordButton];

    playPauseButton = [[[LMTransportButton alloc] initWithFrame:NSMakeRect(0, 0, 36, LMSizeTarget)] autorelease];
    [playPauseButton setSymbol:LMTransportPlay name:@"Play (Space)"];
    [playPauseButton setOutlined:YES];
    [playPauseButton setTarget:self];
    [playPauseButton setAction:@selector(togglePlayPause:)];
    [detailPane addSubview:playPauseButton];

    skipBackButton = [self makeBarButtonWithCommand:@"skip_back"
                                              label:@"-15s"
                                               icon:-1
                                             action:@selector(skipBackward15:)
                                            tooltip:@"Skip Back 15 Seconds (Ctrl+[)"];
    [detailPane addSubview:skipBackButton];

    skipForwardButton = [self makeBarButtonWithCommand:@"skip_forward"
                                                 label:@"+15s"
                                                  icon:-1
                                                action:@selector(skipForward15:)
                                               tooltip:@"Skip Forward 15 Seconds (Ctrl+])"];
    [detailPane addSubview:skipForwardButton];

    playbackSlider = [[[LMPlaybackTime alloc] initWithFrame:NSMakeRect(0, 0, 240, LMSizeTarget)] autorelease];
    [playbackSlider setToolTip:@"Playback Position"];
    [playbackSlider setTarget:self];
    [playbackSlider setAction:@selector(playbackTimeScrubbed:)];
    [playbackSlider setToggleAction:@selector(togglePlayPause:)];
    [detailPane addSubview:playbackSlider];

    // 1-Click Action Buttons
    copyTranscriptButton = [self makeBarButtonWithCommand:@"copy_transcript"
                                                    label:@"Copy Transcript"
                                                     icon:LMIconCopy
                                                   action:@selector(copyTranscript:)
                                                  tooltip:@"Copy the words, with their times"];
    [detailPane addSubview:copyTranscriptButton];

    openEditorButton = [self makeBarButtonWithCommand:@"open_editor"
                                                label:@"Open in Editor"
                                                 icon:LMIconDocument
                                               action:@selector(openTranscriptInEditor:)
                                              tooltip:@"Open the words in Editor"];
    [detailPane addSubview:openEditorButton];

    exportMarkdownButton = [self makeBarButtonWithCommand:@"export_markdown"
                                                    label:@"Save Transcript…"
                                                     icon:LMIconDown
                                                   action:@selector(exportMarkdown:)
                                                  tooltip:@"Save the words as a text file"];
    [detailPane addSubview:exportMarkdownButton];

    notesButton = [[[LMSplitButton alloc] initWithFrame:NSZeroRect title:@"Add to Notes"
        target:self action:@selector(addToNotes:)] autorelease];
    [notesButton setPrimaryLabel:@"Add a recording link to the Inbox in Notes (Ctrl+Shift+N)"];
    [notesButton setMenuLabel:@"Choose whether to include the transcript"];
    [notesButton setMenuProvider:self];
    [notesButton setTonal:YES];
    [detailPane addSubview:notesButton];

    summarizeAssistantButton = [self makeBarButtonWithCommand:@"summarize_assistant"
                                                        label:@"Summarize in Assistant…"
                                                         icon:-1
                                                       action:@selector(summarizeInAssistant:)
                                                      tooltip:@"Put the words in Assistant. Nothing is sent until you press Send"];
    [summarizeAssistantButton setTonal:YES];
    [detailPane addSubview:summarizeAssistantButton];

    // Transcript Scroll + List
    transcriptScroll = [[[LMScrollView alloc] initWithFrame:NSMakeRect(0, 0, 500, 300)] autorelease];
    [transcriptScroll setHasVerticalScroller:YES];
    [transcriptScroll setHasHorizontalScroller:NO];
    [transcriptScroll setDrawsBackground:NO];
    transcriptListView = [[[LRTranscriptListView alloc] initWithFrame:NSMakeRect(0, 0, 500, 300)] autorelease];
    [transcriptListView setController:self];
    [transcriptScroll setDocumentView:transcriptListView];
    [detailPane addSubview:transcriptScroll];

    LRToastOverlayView *toastView = [[[LRToastOverlayView alloc] initWithFrame:NSZeroRect] autorelease];
    [toastView setHidden:YES];
    [rootSurface addSubview:toastView];
    toastOverlay = toastView;

    [self reloadRecordingsAndPreserveSelection];
    [self layoutInterface];
    [mainWindow recalculateKeyViewLoop];
    [mainWindow setInitialFirstResponder:[sidebarPane isHidden] ? (NSView *)transcriptListView : recordingListView];
}

- (void)showWindow {
    [self ensureWindowBuilt];
    if (!headlessTestMode) {
        [mainWindow makeKeyAndOrderFront:nil];
        [NSApp activateIgnoringOtherApps:YES];
    }
}

- (void)sidebarShowPage:(LMPane)pane { compactPage = pane; }

- (void)layoutInterface {
    if (!rootSurface) return;
    NSRect bounds = [rootSurface bounds];
    CGFloat top = LMHeaderClass() ? LMSizeHeader : 0.0;
    NSRect contentArea = NSMakeRect(0, top, NSWidth(bounds), MAX(120.0, NSHeight(bounds) - top));

    LMColumnOptions opts = {0};
    opts.hasNavigation = NO;
    opts.hasList = YES;
    opts.rtl = LMViewIsRTL(rootSurface);
    opts.page = compactPage;
    opts.listWidth = 276.0;
    opts.listMin = 236.0;
    opts.detailMin = 420.0;

    LMLayout cols = LMSidebarColumns(rootSurface,self,@selector(layoutInterface),contentArea,opts);
    if (top) LMSidebarHeaderButtons(rootSurface,@"Recorder",nil,@"Recordings");
    compactLayout = (NSIsEmptyRect(cols.list) || NSIsEmptyRect(cols.detail));

    NSResponder *focus = [mainWindow firstResponder];
    BOOL inList = [searchField currentEditor] || ([focus isKindOfClass:[NSView class]] &&
        [(NSView *)focus isDescendantOf:sidebarPane]);
    BOOL inDetail = [renameField currentEditor] || ([focus isKindOfClass:[NSView class]] &&
        [(NSView *)focus isDescendantOf:detailPane]);
    if (NSIsEmptyRect(cols.list)) {
        [sidebarPane setHidden:YES];
    } else {
        [sidebarPane setHidden:NO];
        [sidebarPane setFrame:cols.list];
        [(LRPaneContainerView *)sidebarPane setDrawTrailingDivider:!compactLayout];

        CGFloat sPad = LMSpace3;
        CGFloat newBtnW = 70.0;
        CGFloat fieldW = MAX(80.0, NSWidth(cols.list) - sPad * 2 - newBtnW - LMSpace2 - 1.0);
        [searchField setFrame:NSMakeRect(sPad, sPad, fieldW, LMSizeTarget)];
        [newRecordButton setFrame:NSMakeRect(sPad + fieldW + LMSpace2, sPad, newBtnW, LMSizeTarget)];

        CGFloat listY = sPad + LMSizeTarget + LMSpace2;
        CGFloat rule = compactLayout ? 0 : LMStrokeRule;
        [recordingScroll setFrame:NSMakeRect(opts.rtl ? rule : 0, listY, NSWidth(cols.list) - rule,
                                             MAX(80.0, NSHeight(cols.list) - listY))];
        [recordingListView setFrameSize:NSMakeSize(NSWidth([recordingScroll bounds]),
                                                   NSHeight([recordingListView frame]))];
    }

    if (NSIsEmptyRect(cols.detail)) {
        if (inDetail) [mainWindow makeFirstResponder:recordingListView];
        [detailPane setHidden:YES];
        return;
    }

    [detailPane setHidden:NO];
    [detailPane setFrame:cols.detail];
    if (toastOverlay) {
        [toastOverlay setFrame:cols.detail];
        if ([[rootSurface subviews] lastObject] != toastOverlay) {
            [toastOverlay retain];
            [toastOverlay removeFromSuperview];
            [rootSurface addSubview:toastOverlay];
            [toastOverlay release];
        }
    }

    CGFloat pad = NSWidth(cols.detail) < 460.0 ? LMSpace3 : LMSpace4;
    CGFloat availW = MAX(200.0, NSWidth(cols.detail) - pad * 2);
    CGFloat y = pad;

    // Use the spare end of the navigation row at phone widths. Another
    // wrapped action here would push the transcript below the window.
    CGFloat notesW = ceil([notesButton fittingSize].width);
    BOOL besideBack = compactLayout && notesW + LMSpace2 + 118.0 <= availW;
    if (compactLayout) {
        [backToListButton setHidden:NO];
        [backToListButton setFrame:LMLogicalRect([detailPane bounds], NSMakeRect(pad, y, 118.0, LMSizeTarget), opts.rtl)];
        if (besideBack) [notesButton setFrame:LMLogicalRect([detailPane bounds],
            NSMakeRect(pad + availW - notesW, y, notesW, LMSizeTarget), opts.rtl)];
        y += LMSizeTarget + LMSpace2;
    } else {
        [backToListButton setHidden:YES];
    }
    // Capture source selector
    CGFloat segW = MIN(availW, 512.0);
    [sourceSegments setFrame:NSMakeRect(pad, y, segW, LMSizeTarget)];
    y += LMSizeTarget + LMSpace3;

    // Title & metadata
    if (renamingTitle) {
        [titleLabel setHidden:YES];
        [renameField setHidden:NO];
        [renameField setFrame:NSMakeRect(pad, y - 2.0, MIN(availW, 460.0), LMSizeTarget)];
        y += LMSizeTarget + 4.0;
    } else {
        [renameField setHidden:YES];
        [titleLabel setHidden:NO];
        [titleLabel setFrame:NSMakeRect(pad, y, availW, 26.0)];
        y += 28.0;
    }
    if ((inList && [sidebarPane isHidden]) || (focus == backToListButton && !compactLayout))
        [mainWindow makeFirstResponder:renamingTitle ? (NSView *)renameField : transcriptListView];
    [metaLabel setFrame:NSMakeRect(pad, y, availW, 18.0)];
    y += 22.0;

    // Live level / waveform bar
    [waveformView setFrame:NSMakeRect(pad, y, availW, LRWaveformBarHeight)];
    y += LRWaveformBarHeight + LMSpace2;

    // Transport controls row
    BOOL recActive = [capture isActive];
    CGFloat tx = pad;
    CGFloat recBtnW = recActive ? 88.0 : 92.0;
    [recordButton setFrame:NSMakeRect(tx, y, recBtnW, LMSizeTarget)];
    tx += recBtnW + LMSpace2;

    if (recActive) {
        [stopRecordButton setHidden:NO];
        [stopRecordButton setFrame:NSMakeRect(tx, y, 78.0, LMSizeTarget)];
        tx += 78.0 + LMSpace2;
    } else {
        [stopRecordButton setHidden:YES];
    }

    [playPauseButton setFrame:NSMakeRect(tx, y, 36.0, LMSizeTarget)];
    tx += 36.0 + 6.0;

    if (availW >= 420.0) {
        [skipBackButton setHidden:NO];
        [skipForwardButton setHidden:NO];
        [skipBackButton setFrame:NSMakeRect(tx, y, 50.0, LMSizeTarget)];
        tx += 50.0 + 6.0;
        [skipForwardButton setFrame:NSMakeRect(tx, y, 50.0, LMSizeTarget)];
        tx += 50.0 + LMSpace2;
    } else {
        [skipBackButton setHidden:YES];
        [skipForwardButton setHidden:YES];
    }

    CGFloat sliderW = NSMaxX(cols.detail) - cols.detail.origin.x - pad - tx;
    if (sliderW >= 96.0) {
        [playbackSlider setFrame:NSMakeRect(tx, y, sliderW, LMSizeTarget)];
        y += LMSizeTarget + LMSpace2;
    } else {
        y += LMSizeTarget + 6.0;
        [playbackSlider setFrame:NSMakeRect(pad, y, availW, LMSizeTarget)];
        y += LMSizeTarget + LMSpace2;
    }

    // 1-Click Actions Row (uses intrinsic fittingSize so labels never truncate unnecessarily,
    // and wraps cleanly across lines at compact 320 widths!)
    NSArray *actionBtns = [NSArray arrayWithObjects:
        copyTranscriptButton, openEditorButton, exportMarkdownButton, notesButton, summarizeAssistantButton, nil];
    CGFloat ax = pad;
    BOOL words = [self showsWords];
    for (id btn in actionBtns) {
        BOOL visible = btn == notesButton ? recActive || [self selectedRecording] != nil : words;
        [btn setHidden:!visible];
        if (!visible || (btn == notesButton && besideBack)) continue;
        CGFloat naturalW = ceil([btn fittingSize].width) + 4.0;
        CGFloat bw = MIN(availW, MAX(96.0, naturalW));
        if (ax > pad && (ax + bw > pad + availW)) {
            ax = pad;
            y += LMSizeTarget + 6.0;
        }
        [btn setFrame:NSMakeRect(ax, y, bw, LMSizeTarget)];
        ax += bw + 6.0;
    }
    y += ax > pad ? LMSizeTarget + LMSpace3 : LMSpace1;

    // Transcript Scroll Area
    CGFloat transH = MAX(100.0, NSHeight(cols.detail) - y - pad);
    NSRect transFrame = NSMakeRect(pad, y, availW, transH);
    [transcriptScroll setFrame:transFrame];
    NSArray *visibleSegments = [capture isActive]
        ? [NSArray array]
        : ([[self selectedRecording] segments] ?: [NSArray array]);
    [transcriptListView reloadWithSegments:visibleSegments
                           activeSegmentId:[self activeSegmentIdForCurrentPosition]
                                     query:searchQuery
                                  forWidth:NSWidth([transcriptScroll bounds])];
}

// ---------------------------------------------------------------------------
// State Synchronization & Toast Feedback
// ---------------------------------------------------------------------------

- (BOOL)showsWords {
    return ![capture isActive] && [[[self selectedRecording] segments] count] > 0;
}

- (BOOL)canAddToNotesWithTranscript:(BOOL)words {
    if (notesActivity || renamingTitle || LMWindowHasActiveSheet(mainWindow)) return NO;
    if ([capture isActive]) return !words && [[capture recordingId] length];
    LRRecording *rec = [self selectedRecording];
    return rec && (![searchQuery length] || [rec matchesSearchQuery:searchQuery])
        && (!words || [self showsWords]);
}

- (void)refreshNotesButton {
    if (!notesButton) return;
    BOOL enabled = [self canAddToNotesWithTranscript:NO] && LMNotesAvailable();
    [notesButton setPrimaryEnabled:enabled];
    [notesButton setMenuEnabled:enabled && [self showsWords]];
}

- (NSString *)activeSegmentIdForCurrentPosition {
    LRRecording *rec = [self selectedRecording];
    if (!rec || ![[rec segments] count]) return nil;
    NSUInteger idx = [rec segmentIndexAtSeconds:[player positionSeconds]];
    if (idx == NSNotFound || idx >= [[rec segments] count]) return nil;
    return [[[rec segments] objectAtIndex:idx] segmentId];
}

- (void)showToast:(NSString *)message {
    [toastMessage release];
    toastMessage = [message copy];
    if ([toastOverlay isKindOfClass:[LRToastOverlayView class]]) {
        [(LRToastOverlayView *)toastOverlay setToastText:toastMessage];
    }
    if (toastTimer) {
        [toastTimer invalidate];
        [toastTimer release];
        toastTimer = nil;
    }
    if ([toastMessage length]) {
        toastTimer = [[NSTimer scheduledTimerWithTimeInterval:3.5
                                                       target:self
                                                     selector:@selector(dismissToast:)
                                                     userInfo:nil
                                                      repeats:NO] retain];
    }
}

// A problem stays until the next thing the person does in Recorder.
- (void)showProblem:(NSString *)message {
    [self showToast:message];
    [toastTimer invalidate];
    [toastTimer release];
    toastTimer = nil;
}

- (NSString *)noticeText { return toastMessage; }

- (void)dismissToast:(NSTimer *)timer {
    (void)timer;
    if (toastTimer) { [toastTimer invalidate]; [toastTimer release]; toastTimer = nil; }
    [toastMessage release];
    toastMessage = nil;
    if ([toastOverlay isKindOfClass:[LRToastOverlayView class]]) {
        [(LRToastOverlayView *)toastOverlay setToastText:nil];
    }
}

- (void)refreshControlsState {
    if (!rootSurface) return;
    LMPalette p = LMPaletteCurrent();
    BOOL recActive = [capture isActive];
    BOOL recPaused = [capture isPaused];
    LRRecording *sel = [self selectedRecording];
    BOOL hasSel = (sel != nil);

    [sourceSegments setEnabled:!recActive];
    if ((NSInteger)selectedSource != [sourceSegments selectedIndex]) {
        [sourceSegments setSelectedIndex:(NSInteger)selectedSource];
    }

    // Re-sync live palette across all LMBarButtons for Light <-> Dark transitions
    [newRecordButton configure:@"new_record" label:@"New" selected:NO palette:p];
    [newRecordButton setTonal:YES];
    [backToListButton configure:@"back_recordings" label:@"Recordings" selected:NO palette:p];
    [backToListButton setOutlined:YES];
    [skipBackButton configure:@"skip_back" label:@"-15s" selected:NO palette:p];
    [skipBackButton setOutlined:YES];
    [skipForwardButton configure:@"skip_forward" label:@"+15s" selected:NO palette:p];
    [skipForwardButton setOutlined:YES];
    [copyTranscriptButton configure:@"copy_transcript" label:@"Copy Transcript" selected:NO palette:p];
    [copyTranscriptButton setOutlined:YES];
    [openEditorButton configure:@"open_editor" label:@"Open in Editor" selected:NO palette:p];
    [openEditorButton setOutlined:YES];
    [exportMarkdownButton configure:@"export_markdown" label:@"Save Transcript…" selected:NO palette:p];
    [exportMarkdownButton setOutlined:YES];
    [summarizeAssistantButton configure:@"summarize_assistant" label:@"Summarize in Assistant…" selected:NO palette:p];
    [summarizeAssistantButton setTonal:YES];
    [playPauseButton configure:@"play_pause" label:@"" selected:NO palette:p];
    [playPauseButton setOutlined:YES];

    if (recActive) {
        NSString *recLbl = recPaused ? @"Resume" : @"Pause";
        [recordButton configure:@"record" label:recLbl selected:!recPaused palette:p];
        [recordButton setPrimary:recPaused];
        [recordButton setOutlined:!recPaused];
        [stopRecordButton configure:@"stop_recording" label:@"Stop" selected:NO palette:p];
        [stopRecordButton setHidden:NO];
    } else {
        [recordButton configure:@"record" label:@"Record" selected:NO palette:p];
        [recordButton setPrimary:YES];
        [stopRecordButton setHidden:YES];
    }

    [playPauseButton setEnabled:(!recActive && hasSel && [sel durationSeconds] > 0.0)];
    [playPauseButton setSymbol:([player isPlaying] ? LMTransportPause : LMTransportPlay)
                          name:([player isPlaying] ? @"Pause (Space)" : @"Play (Space)")];
    [skipBackButton setEnabled:(!recActive && hasSel && [sel durationSeconds] > 0.0)];
    [skipForwardButton setEnabled:(!recActive && hasSel && [sel durationSeconds] > 0.0)];

    if (!recActive && hasSel) {
        [playbackSlider displaySeconds:[player positionSeconds]
                              duration:[player durationSeconds]
                              identity:[sel recordingId]];
    } else {
        [playbackSlider displaySeconds:0.0 duration:0.0 identity:@"none"];
    }

    if ([copyTranscriptButton isHidden] == [self showsWords] ||
        [notesButton isHidden] == (recActive || hasSel)) [self layoutInterface];

    [titleLabel setTextColor:LMRawColor(p.ink)];
    [metaLabel setTextColor:LMRawColor(p.muted)];

    if (recActive) {
        [titleLabel setStringValue:(recPaused ? @"Recording Paused" : @"Recording in Progress…")];
        [metaLabel setStringValue:LRCaptureSourceDisplayLabel([capture source])];
        [waveformView updateWithPeaks:[capture waveformPeaksSnapshot]
                            liveLevel:[capture currentLevel]
                              elapsed:[capture elapsedSeconds]
                             duration:0.0
                            recording:YES
                               paused:recPaused
                                badge:(recPaused ? @"PAUSED" : @"RECORDING")];
    } else if (sel) {
        [titleLabel setStringValue:[sel title]];
        [metaLabel setStringValue:[NSString stringWithFormat:@"%@ · %@ · %@",
            [sel formattedDuration],
            LRCaptureSourceDisplayLabel([sel source]),
            [sel formattedDateShort]]];
        [waveformView updateWithPeaks:[sel waveformPeaks]
                            liveLevel:[player currentPlaybackLevel]
                              elapsed:[player positionSeconds]
                             duration:[player durationSeconds]
                            recording:NO
                               paused:NO
                                badge:nil];
    } else {
        [titleLabel setStringValue:@"Ready to Record"];
        [metaLabel setStringValue:LRCaptureSourceDisplayLabel(selectedSource)];
        [waveformView updateWithPeaks:[NSArray array]
                            liveLevel:0.0
                              elapsed:0.0
                             duration:0.0
                            recording:NO
                               paused:NO
                                badge:nil];
    }

    [transcriptListView reloadNotice];

    if (mainWindow) {
        NSString *winTitle = recActive
            ? [NSString stringWithFormat:@"Recorder — %@", [mainWindow lumenDocumentTitle]]
            : (sel ? [NSString stringWithFormat:@"Recorder — %@", [sel title]] : @"Recorder");
        [mainWindow setTitle:winTitle];
    }
}

- (void)reloadRecordingsAndPreserveSelection {
    NSArray *filtered = [store recordingsMatchingQuery:searchQuery];
    if ([selectedRecordingId length] && ![store recordingForId:selectedRecordingId]) {
        [selectedRecordingId release];
        selectedRecordingId = nil;
    }
    if (![selectedRecordingId length] && [filtered count] > 0) {
        selectedRecordingId = [[[filtered objectAtIndex:0] recordingId] copy];
    } else if ([searchQuery length] && [filtered count] > 0) {
        BOOL visibleHasSelection = NO;
        for (LRRecording *r in filtered) {
            if ([[r recordingId] isEqualToString:selectedRecordingId]) {
                visibleHasSelection = YES;
                break;
            }
        }
        if (!visibleHasSelection) {
            [selectedRecordingId release];
            selectedRecordingId = [[[filtered objectAtIndex:0] recordingId] copy];
        }
    }

    LRRecording *sel = [self selectedRecording];
    if (sel && ![[player loadedRecordingId] isEqualToString:[sel recordingId]]) {
        [player loadRecording:sel audioPath:[store audioPathForRecording:sel]];
    } else if (!sel) {
        [player stop];
    }

    if (recordingListView) {
        [recordingListView reloadWithRecordings:filtered
                                     selectedId:selectedRecordingId
                                          query:searchQuery];
    }
    if (transcriptListView) {
        CGFloat w = transcriptScroll ? NSWidth([transcriptScroll bounds]) : 480.0;
        NSArray *visibleSegments = [capture isActive]
            ? [NSArray array]
            : (sel ? [sel segments] : [NSArray array]);
        [transcriptListView reloadWithSegments:visibleSegments
                               activeSegmentId:[self activeSegmentIdForCurrentPosition]
                                         query:searchQuery
                                      forWidth:w];
    }
    [self refreshNotesButton];
    [self refreshControlsState];
}

- (BOOL)selectRecording:(LRRecording *)rec moveToDetail:(BOOL)toDetail {
    if (!rec) return NO;
    BOOL changed = ![selectedRecordingId isEqualToString:[rec recordingId]];
    BOOL endRename = changed && renamingTitle;
    if (changed) {
        [forwardRecordingId release]; forwardRecordingId = nil;
        renamingTitle = NO;
        [selectedRecordingId release];
        selectedRecordingId = [[rec recordingId] copy];
        if (![capture isActive]) {
            selectedSource = [rec source];
        }
        [player loadRecording:rec audioPath:[store audioPathForRecording:rec]];
    }
    if (toDetail) compactPage = LMDetail;
    if (endRename || (toDetail && compactLayout)) [self layoutInterface];
    [self reloadRecordingsAndPreserveSelection];
    return YES;
}

// ---------------------------------------------------------------------------
// Click-to-Scrub & Waveform Scrubbing
// ---------------------------------------------------------------------------

- (void)scrubToSegmentAtIndex:(NSUInteger)index autoPlay:(BOOL)autoPlay {
    LRRecording *sel = [self selectedRecording];
    if (!sel || index >= [[sel segments] count] || [capture isActive]) return;
    LRTranscriptSegment *seg = [[sel segments] objectAtIndex:index];
    if (![[player loadedRecordingId] isEqualToString:[sel recordingId]]) {
        [player loadRecording:sel audioPath:[store audioPathForRecording:sel]];
    }
    [player seekToSeconds:[seg startSeconds]];
    const char *noAuto = getenv("LUMEN_RECORDER_SCRUB_NO_AUTOPLAY");
    if (autoPlay && (!noAuto || strcmp(noAuto, "1") != 0) && ![player isPlaying]) {
        [player play];
    }
    [transcriptListView setActiveSegmentId:[seg segmentId] scrollVisible:YES];
    [self refreshControlsState];
}

- (void)scrubToFraction:(double)fraction {
    LRRecording *sel = [self selectedRecording];
    if (!sel || [capture isActive] || [sel durationSeconds] <= 0.0) return;
    double target = MIN([sel durationSeconds], MAX(0.0, fraction * [sel durationSeconds]));
    [player seekToSeconds:target];
    [transcriptListView setActiveSegmentId:[self activeSegmentIdForCurrentPosition] scrollVisible:NO];
    [self refreshControlsState];
}

// ---------------------------------------------------------------------------
// Keyboard & Menu Validation
// ---------------------------------------------------------------------------

- (BOOL)handleWindowKeyEvent:(NSEvent *)event {
    NSUInteger flags = [event modifierFlags] & (NSCommandKeyMask | NSControlKeyMask | NSShiftKeyMask | NSAlternateKeyMask);
    NSString *chars = [event charactersIgnoringModifiers];
    NSString *low = [chars lowercaseString];
    unichar key = [chars length] ? [chars characterAtIndex:0] : 0;

    BOOL ctrlOrCmd = (flags == NSControlKeyMask || flags == NSCommandKeyMask);
    BOOL ctrlShift = (flags == (NSControlKeyMask | NSShiftKeyMask) ||
                      flags == (NSCommandKeyMask | NSShiftKeyMask));

    if (ctrlOrCmd && [low isEqualToString:@"f"]) {
        [self focusSearch:nil];
        return YES;
    }
    if (ctrlOrCmd && [low isEqualToString:@"r"]) {
        [self startOrToggleRecord:nil];
        return YES;
    }
    if (ctrlOrCmd && [chars isEqualToString:@"."]) {
        if ([capture isActive]) [self stopRecording:nil];
        else [self stopPlayback:nil];
        return YES;
    }
    if (ctrlOrCmd && [chars isEqualToString:@"["]) {
        [self skipBackward15:nil];
        return YES;
    }
    if (ctrlOrCmd && [chars isEqualToString:@"]"]) {
        [self skipForward15:nil];
        return YES;
    }
    if (ctrlOrCmd && [chars isEqualToString:@"1"] && ![capture isActive]) {
        [self selectSourceMicrophone:nil];
        return YES;
    }
    if (ctrlOrCmd && [chars isEqualToString:@"2"] && ![capture isActive]) {
        [self selectSourceSystemAudio:nil];
        return YES;
    }
    if (ctrlOrCmd && [chars isEqualToString:@"3"] && ![capture isActive]) {
        [self selectSourceMeeting:nil];
        return YES;
    }
    if (ctrlOrCmd && [low isEqualToString:@"e"]) {
        [self openTranscriptInEditor:nil];
        return YES;
    }
    if (ctrlShift && [low isEqualToString:@"e"]) {
        [self exportMarkdown:nil];
        return YES;
    }
    if (ctrlShift && [low isEqualToString:@"c"]) {
        [self copyTranscript:nil];
        return YES;
    }
    if (ctrlShift && [low isEqualToString:@"a"]) {
        [self summarizeInAssistant:nil];
        return YES;
    }
    if (ctrlShift && [low isEqualToString:@"n"]) {
        if (![event isARepeat]) [self addToNotes:nil];
        return YES;
    }
    if (flags == 0 && key == NSF2FunctionKey) {
        [self beginRenameRecording:nil];
        return YES;
    }
    if (flags == 0 && key == 0x1b) { // Escape
        if (renamingTitle) {
            renamingTitle = NO;
            [self refreshNotesButton];
            [self layoutInterface];
            return YES;
        }
        if ([searchQuery length] || [[mainWindow firstResponder] isKindOfClass:[NSText class]]) {
            [self clearSearch:nil];
            compactPage = [detailPane isHidden] ? LMList : LMDetail;
            [mainWindow makeFirstResponder:compactPage == LMList ? (NSView *)recordingListView : transcriptListView];
            return YES;
        }
    }

    NSResponder *first = [mainWindow firstResponder];
    BOOL editingText = [first isKindOfClass:[NSText class]] || [first isKindOfClass:[NSTextField class]];
    if (!editingText && ![first isKindOfClass:[LMBarButton class]] &&
        flags == 0 && [chars isEqualToString:@" "]) {
        if ([capture isActive]) {
            [self pauseOrResumeRecording:nil];
        } else {
            [self togglePlayPause:nil];
        }
        return YES;
    }
    return NO;
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    SEL act = [item action];
    // sel_isEqual: == does not match a selector made in another file.
    BOOL recActive = [capture isActive];
    LRRecording *sel = [self selectedRecording];

    if (sel_isEqual(act, @selector(selectSourceMicrophone:))) {
        [item setState:(selectedSource == LRSourceMicrophone ? NSOnState : NSOffState)];
        return !recActive;
    }
    if (sel_isEqual(act, @selector(selectSourceSystemAudio:))) {
        [item setState:(selectedSource == LRSourceSystemAudio ? NSOnState : NSOffState)];
        return !recActive;
    }
    if (sel_isEqual(act, @selector(selectSourceMeeting:))) {
        [item setState:(selectedSource == LRSourceMeetingDual ? NSOnState : NSOffState)];
        return !recActive;
    }
    if (sel_isEqual(act, @selector(startNewRecording:))) return !recActive;
    if (sel_isEqual(act, @selector(addToNotes:))) {
        if ([[item keyEquivalent] length])
            [item setTitle:recActive ? @"Add Live Recording to Notes" : @"Add to Notes"];
        return [self canAddToNotesWithTranscript:NO] && LMNotesAvailable();
    }
    if (sel_isEqual(act, @selector(addWithTranscriptToNotes:)))
        return [self canAddToNotesWithTranscript:YES] && LMNotesAvailable();
    if (sel_isEqual(act, @selector(makeTranscript:))) return [self canMakeTranscriptOf:sel];
    if (sel_isEqual(act, @selector(pauseOrResumeRecording:))) {
        [item setTitle:([capture isPaused] ? @"Resume Recording" : @"Pause Recording")];
        return recActive;
    }
    if (sel_isEqual(act, @selector(stopRecording:))) return recActive;
    if (sel_isEqual(act, @selector(togglePlayPause:))) {
        [item setTitle:([player isPlaying] ? @"Pause" : @"Play")];
        return !recActive && sel != nil && [sel durationSeconds] > 0.0;
    }
    if (sel_isEqual(act, @selector(stopPlayback:)) ||
        sel_isEqual(act, @selector(skipBackward15:)) ||
        sel_isEqual(act, @selector(skipForward15:)) ||
        sel_isEqual(act, @selector(jumpToBeginning:))) {
        return !recActive && sel != nil && [sel durationSeconds] > 0.0;
    }
    if (sel_isEqual(act, @selector(copyTranscript:)) ||
        sel_isEqual(act, @selector(copySelectedSegment:)) ||
        sel_isEqual(act, @selector(openTranscriptInEditor:)) ||
        sel_isEqual(act, @selector(exportMarkdown:)) ||
        sel_isEqual(act, @selector(summarizeInAssistant:))) {
        return [self showsWords];
    }
    if (sel_isEqual(act, @selector(beginRenameRecording:)) ||
        sel_isEqual(act, @selector(deleteSelectedRecording:))) {
        return !recActive && sel != nil;
    }
    return YES;
}

// ---------------------------------------------------------------------------
// Actions: Search, Sources, Recording, Lifetime Activity, Playback
// ---------------------------------------------------------------------------

- (void)showAbout:(id)sender {
    (void)sender;
    [self showToast:@"Recorder records sound and turns speech into words on this computer"];
}

- (void)showHelp:(id)sender {
    (void)sender;
    [self showToast:@"Ctrl+R to record · Space to pause or play · Ctrl+. to stop · Click a line to hear it"];
}

- (void)focusSearch:(id)sender {
    (void)sender;
    [self ensureWindowBuilt];
    compactPage = LMList;
    if ([sidebarPane isHidden]) [self layoutInterface];
    [mainWindow makeFirstResponder:searchField];
}

- (void)clearSearch:(id)sender {
    (void)sender;
    [searchQuery release];
    searchQuery = [@"" retain];
    if (searchField) [searchField setStringValue:@""];
    [self reloadRecordingsAndPreserveSelection];
}

- (void)controlTextDidChange:(NSNotification *)note {
    if ([note object] == searchField) {
        compactPage = LMList;
        [searchQuery release];
        searchQuery = [[searchField stringValue] copy];
        [self reloadRecordingsAndPreserveSelection];
    }
}

- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point {
    LRRecording *rec = [self selectedRecording];
    if ([NSApp keyWindow] != mainWindow || !compactLayout || [capture isActive] ||
        renamingTitle || !rec) return nil;
    if (direction < 0 && compactPage == LMDetail) return @"Recordings";
    if (direction > 0 && compactPage == LMList &&
        [forwardRecordingId isEqual:[rec recordingId]]) return @"Recording";
    return nil;
}
- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point {
    if (![self lumenNavigationTitle:direction at:point]) return;
    if (direction < 0) [self navigateBackToList:nil];
    else {
        compactPage = LMDetail;
        [self layoutInterface];
        [mainWindow makeFirstResponder:transcriptListView];
    }
}

- (BOOL)lumenAllowsNavigationSwipeAt:(NSPoint)point {
    return [waveformView isHiddenOrHasHiddenAncestor] ||
        !NSPointInRect([waveformView convertPoint:point fromView:nil], [waveformView bounds]);
}

- (void)navigateBackToList:(id)sender {
    [forwardRecordingId release];
    forwardRecordingId = ![capture isActive] && !renamingTitle && compactPage == LMDetail
        ? [[[self selectedRecording] recordingId] copy] : nil;
    compactPage = LMList;
    [self layoutInterface];
    [mainWindow makeFirstResponder:recordingListView];
}

- (void)setCaptureSource:(LRCaptureSource)src {
    if ([capture isActive]) return;
    selectedSource = src;
    if (sourceSegments) [sourceSegments setSelectedIndex:(NSInteger)src];
    [self refreshControlsState];
}

- (void)sourceSegmentChanged:(id)sender {
    (void)sender;
    NSInteger idx = [sourceSegments selectedIndex];
    if (idx >= 0 && idx <= 2) {
        [self setCaptureSource:(LRCaptureSource)idx];
    }
}

- (void)selectSourceMicrophone:(id)sender { (void)sender; [self setCaptureSource:LRSourceMicrophone]; }
- (void)selectSourceSystemAudio:(id)sender { (void)sender; [self setCaptureSource:LRSourceSystemAudio]; }
- (void)selectSourceMeeting:(id)sender { (void)sender; [self setCaptureSource:LRSourceMeetingDual]; }

- (void)showRecorderFromActivity:(id)sender {
    (void)sender;
    [self showWindow];
}

- (void)beginLiveRecordingActivity {
    if (recordingActivity) {
        [recordingActivity finish];
        [recordingActivity release];
        recordingActivity = nil;
    }
    NSString *actTitle = [NSString stringWithFormat:@"Recording · %@",
                          LRCaptureSourceDisplayLabel(selectedSource)];
    recordingActivity = [[LMActivity begin:actTitle
                                     owner:self
                                      show:@selector(showRecorderFromActivity:)
                                      stop:@selector(stopRecording:)] retain];
    [recordingActivity setAppIdentifier:@"org.lumenstep.recorder"];
    [recordingActivity setActivityKind:@"recording"];
    [recordingActivity setStatusText:@"00:00"];
}

- (void)endLiveRecordingActivity {
    if (recordingActivity) {
        LMActivity *act = recordingActivity;
        recordingActivity = nil;
        [act finish];
        [act release];
    }
}

// ---------------------------------------------------------------------------
// Turning speech into words, one recording at a time
// ---------------------------------------------------------------------------

- (NSDictionary *)backend {
    if (!backend) backend = [[LRTranscriber discoverBackend] retain];
    return backend;
}

- (void)forgetBackend {
    [backend release];
    backend = nil;
}

- (void)applicationDidBecomeActive:(NSNotification *)note {
    (void)note;
    [self forgetBackend];
    [self refreshNotesButton];
    [transcriptListView reloadNotice];
}

- (LRTranscription *)transcriptionForId:(NSString *)recId {
    for (LRTranscription *job in transcriptions) {
        if ([[job recordingId] isEqualToString:recId]) return job;
    }
    return nil;
}

- (void)showTranscriptionPercent:(int)percent {
    [transcriptActivity setProgressCompleted:percent total:100];
    [transcriptActivity setStatusText:[NSString stringWithFormat:@"%d%%", percent]];
}

// Starts the first waiting job. Its activity begins before the last one ends,
// so a closed Recorder stays until all of them are done.
- (void)startNextTranscription {
    LRTranscription *job = [transcriptions count] ? [transcriptions objectAtIndex:0] : nil;
    if ([job isStarted]) return;
    LMActivity *old = transcriptActivity;
    transcriptActivity = nil;
    if (job) {
        transcriptActivity = [[LMActivity begin:@"Making a transcript"
                                          owner:self
                                           show:@selector(showRecorderFromActivity:)
                                           stop:@selector(cancelRunningTranscription:)] retain];
        [transcriptActivity setAppIdentifier:@"org.lumenstep.recorder"];
        [self showTranscriptionPercent:0];
        [job start];
    }
    [old finish];
    [old release];
}

- (void)transcribe:(LRRecording *)rec {
    LRTranscription *job = [[[LRTranscription alloc] initWithRecording:rec store:store
                                                               backend:[self backend]] autorelease];
    [job setDelegate:self];
    [transcriptions addObject:job];
    [self startNextTranscription];
}

// Ends a job without saying anything about its recording.
- (void)dropTranscriptionForId:(NSString *)recId {
    LRTranscription *job = [self transcriptionForId:recId];
    if (!job) return;
    [job cancel];
    [transcriptions removeObject:job];
    if (![transcriptions count] || ![[transcriptions objectAtIndex:0] isStarted]) {
        [self startNextTranscription];
    }
}

- (void)saveList {
    NSError *err = nil;
    if (![store save:&err]) NSLog(@"Recorder: could not save the list of recordings: %@", err);
}

// New words or a new state, without moving the selection or the playback.
- (void)transcriptChanged {
    [self saveList];
    [self reloadRecordingsAndPreserveSelection];
}

- (void)cancelTranscriptionForId:(NSString *)recId {
    if (![self transcriptionForId:recId]) return;
    [[store recordingForId:recId] setTranscriptionStatus:@"canceled"];
    [self dropTranscriptionForId:recId];
    [self transcriptChanged];
}

// Stop, in Live Activities.
- (void)cancelRunningTranscription:(id)sender {
    (void)sender;
    if ([transcriptions count]) {
        [self cancelTranscriptionForId:[[transcriptions objectAtIndex:0] recordingId]];
    }
}

- (void)cancelAllTranscriptions {
    if (![transcriptions count]) return;
    for (LRTranscription *job in transcriptions) {
        [job cancel];
        [[store recordingForId:[job recordingId]] setTranscriptionStatus:@"canceled"];
    }
    [transcriptions removeAllObjects];
    [self startNextTranscription]; // none left: ends the activity
    [self transcriptChanged];
}

- (void)transcriptionDidProgress:(LRTranscription *)job {
    [self showTranscriptionPercent:[job percent]];
    if ([[job recordingId] isEqualToString:selectedRecordingId]) [transcriptListView reloadNotice];
}

- (void)transcriptionDidFinish:(LRTranscription *)job {
    [[job retain] autorelease];
    // It may have been renamed since, so fetch it again.
    LRRecording *rec = [store recordingForId:[job recordingId]];
    [rec setEngineLabel:[job engineLabel]];
    if ([job failed]) {
        [rec setTranscriptionStatus:@"failed"];
    } else {
        [rec setSegments:[job segments]];
        [rec setTranscriptionStatus:[[job segments] count] ? @"completed"
                                    : [job heardAnotherLanguage] ? @"language" : @"none"];
    }
    [transcriptions removeObject:job];
    [self saveList];
    [self reloadRecordingsAndPreserveSelection];
    // Last: a closed, idle Recorder exits once no activity is left.
    [self startNextTranscription];
}

- (BOOL)canMakeTranscriptOf:(LRRecording *)rec {
    if (!rec || [capture isActive] || [[rec segments] count] ||
        [self transcriptionForId:[rec recordingId]]) return NO;
    NSDictionary *attrs = [[NSFileManager defaultManager]
        attributesOfItemAtPath:([store audioPathForRecording:rec] ?: @"") error:NULL];
    return [attrs fileSize] > 44 && [[[self backend] objectForKey:@"ready"] boolValue];
}

- (void)makeTranscript:(id)sender {
    (void)sender;
    [self forgetBackend];
    LRRecording *rec = [self selectedRecording];
    if (![self canMakeTranscriptOf:rec]) return;
    [rec setTranscriptionStatus:@"transcribing"];
    [self transcribe:rec];
    [self transcriptChanged];
}

- (void)cancelTranscript:(id)sender {
    (void)sender;
    [self cancelTranscriptionForId:selectedRecordingId];
}

- (void)transcriptNoticeAction:(id)sender {
    if ([self transcriptionForId:selectedRecordingId]) [self cancelTranscript:sender];
    else [self makeTranscript:sender];
}

- (NSDictionary *)transcriptNotice {
    LRRecording *rec = [self selectedRecording];
    if ([capture isActive]) {
        return [NSDictionary dictionaryWithObject:@"Recording… The words appear here after you stop."
                                           forKey:@"text"];
    }
    if (!rec) {
        return [NSDictionary dictionaryWithObject:@"Press Record to start. The words appear here after you stop."
                                           forKey:@"text"];
    }
    LRTranscription *job = [self transcriptionForId:[rec recordingId]];
    if (job) {
        BOOL running = [job isStarted];
        return [NSDictionary dictionaryWithObjectsAndKeys:
            (running ? [NSString stringWithFormat:@"Turning speech into words… %d%%", [job percent]]
                     : @"Waiting to turn speech into words…"), @"text",
            @"You can keep using Recorder and play the sound meanwhile.", @"detail",
            @"Cancel", @"button",
            @"Cancel the transcript", @"name",
            [NSNumber numberWithInt:[job percent]], @"percent",
            [NSNumber numberWithBool:running], @"running",
            nil];
    }
    if (![[[self backend] objectForKey:@"ready"] boolValue]) {
        return [NSDictionary dictionaryWithObject:
            @"Transcripts aren’t set up on this computer. The sound is saved and you can still play it."
                                           forKey:@"text"];
    }
    NSString *status = [rec transcriptionStatus];
    NSString *text = @"No words were heard in this recording.";
    NSString *button = @"Try Again", *name = @"Try making the transcript again";
    if ([status isEqualToString:@"canceled"]) {
        text = @"This recording has no transcript yet.";
        button = name = @"Make Transcript";
    } else if ([status isEqualToString:@"language"]) {
        text = @"Recorder can turn only English into words on this computer, and this recording is in another language. The sound is saved and you can still play it.";
    } else if ([status isEqualToString:@"failed"]) {
        text = @"Recorder couldn’t turn this recording into words. The sound is saved and you can still play it.";
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:
        text, @"text", button, @"button", name, @"name", nil];
}

- (void)startNewRecording:(id)sender {
    (void)sender;
    if ([capture isActive]) return;
    [self forgetBackend];
    [player stop];
    NSError *err = nil;
    if (![capture startWithSource:selectedSource inStore:store recordingId:nil error:&err]) {
        [self showProblem:([err localizedDescription] ?: @"Recording didn’t start. Press Record to try again.")];
        return;
    }
    [self showToast:nil];
    [self beginLiveRecordingActivity];
    compactPage = LMDetail;
    [self refreshNotesButton];
    [self layoutInterface];
    [self refreshControlsState];
}

- (void)pauseOrResumeRecording:(id)sender {
    (void)sender;
    if (![capture isActive]) return;
    if ([capture isPaused]) {
        [capture resume];
        if (recordingActivity) {
            [recordingActivity setStatusText:LRFormatTimestamp([capture elapsedSeconds])];
        }
    } else {
        [capture pause];
        if (recordingActivity) {
            [recordingActivity setStatusText:[NSString stringWithFormat:@"Paused · %@",
                                              LRFormatTimestamp([capture elapsedSeconds])]];
        }
    }
    [self refreshControlsState];
}

- (void)startOrToggleRecord:(id)sender {
    if ([capture isActive]) {
        [self pauseOrResumeRecording:sender];
    } else {
        [self startNewRecording:sender];
    }
}

- (void)stopRecording:(id)sender {
    (void)sender;
    if (![capture isActive]) return;
    NSError *err = nil;
    LRRecording *rec = [capture stopWithTitle:nil inStore:store error:&err];
    if (!rec) {
        [self endLiveRecordingActivity];
        [self showProblem:([err localizedDescription] ?: @"The recording wasn’t saved. Press Record to try again.")];
        [self refreshNotesButton];
        [self layoutInterface];
        [self refreshControlsState];
        return;
    }

    // The recording is listed and playable at once; the words come later.
    [self forgetBackend];
    BOOL ready = [[[self backend] objectForKey:@"ready"] boolValue];
    [rec setEngineLabel:([[self backend] objectForKey:@"label"] ?: @"")];
    if (!ready) [rec setTranscriptionStatus:@"canceled"];
    [self saveList];
    if (ready) [self transcribe:rec];

    [selectedRecordingId release];
    selectedRecordingId = [[rec recordingId] copy];
    [player loadRecording:rec audioPath:[store audioPathForRecording:rec]];

    [self layoutInterface];
    [self reloadRecordingsAndPreserveSelection];
    if ([capture interruption]) {
        [self showProblem:[capture interruption]];
    } else {
        [self showToast:[NSString stringWithFormat:@"Saved %@", [rec formattedDuration]]];
    }

    // Finishing the activity last lets LMLifetime exit cleanly if the window was closed mid-recording!
    [self endLiveRecordingActivity];
}

- (void)captureSessionWasInterrupted:(LRCaptureSession *)session {
    (void)session;
    [self stopRecording:nil];
    // A closed window would leave nobody told.
    if (!headlessTestMode) [self showWindow];
}

- (void)captureSession:(LRCaptureSession *)session
        didUpdateLevel:(double)peakLevel
        elapsedSeconds:(double)elapsed {
    if (recordingActivity && ![session isPaused]) {
        [recordingActivity setStatusText:[NSString stringWithFormat:@"%@ · %@",
            LRFormatTimestamp(elapsed), LRCaptureSourceDisplayLabel([session source])]];
    }
    if (waveformView && [mainWindow isVisible]) {
        [waveformView updateWithPeaks:[session waveformPeaksSnapshot]
                            liveLevel:peakLevel
                              elapsed:elapsed
                             duration:0.0
                            recording:YES
                               paused:[session isPaused]
                                badge:([session isPaused] ? @"PAUSED" : @"RECORDING")];
    }
}

- (void)togglePlayPause:(id)sender {
    (void)sender;
    if ([capture isActive]) return;
    LRRecording *sel = [self selectedRecording];
    if (!sel) return;
    NSString *path = [store audioPathForRecording:sel];
    NSFileHandle *file = path ? [NSFileHandle fileHandleForReadingAtPath:path] : nil;
    NSData *head = [file readDataOfLength:45];
    if (![player isPlaying] && ([head length] < 45 || memcmp([head bytes], "RIFF", 4) != 0)) {
        [self showProblem:@"This recording’s sound is missing or damaged. Choose another, or delete this one."];
        return;
    }
    if (![[player loadedRecordingId] isEqualToString:[sel recordingId]]) {
        [player loadRecording:sel audioPath:path];
    }
    [player togglePlayPause];
    [self refreshControlsState];
}

- (void)stopPlayback:(id)sender {
    (void)sender;
    [player stop];
    [transcriptListView setActiveSegmentId:[self activeSegmentIdForCurrentPosition] scrollVisible:NO];
    [self refreshControlsState];
}

- (void)skipBackward15:(id)sender {
    (void)sender;
    if ([capture isActive]) return;
    [player skipBySeconds:-15.0];
    [transcriptListView setActiveSegmentId:[self activeSegmentIdForCurrentPosition] scrollVisible:YES];
    [self refreshControlsState];
}

- (void)skipForward15:(id)sender {
    (void)sender;
    if ([capture isActive]) return;
    [player skipBySeconds:15.0];
    [transcriptListView setActiveSegmentId:[self activeSegmentIdForCurrentPosition] scrollVisible:YES];
    [self refreshControlsState];
}

- (void)jumpToBeginning:(id)sender {
    (void)sender;
    if ([capture isActive]) return;
    [player seekToSeconds:0.0];
    [transcriptListView setActiveSegmentId:[self activeSegmentIdForCurrentPosition] scrollVisible:YES];
    [self refreshControlsState];
}

- (void)playbackTimeScrubbed:(id)sender {
    if ([capture isActive]) return;
    double target = [sender respondsToSelector:@selector(doubleValue)] ? [sender doubleValue] : 0.0;
    [player seekToSeconds:target];
    [transcriptListView setActiveSegmentId:[self activeSegmentIdForCurrentPosition] scrollVisible:YES];
    [self refreshControlsState];
}

- (void)playerDidUpdatePosition:(LRPlayer *)aPlayer {
    (void)aPlayer;
    if ([capture isActive]) return;
    [transcriptListView setActiveSegmentId:[self activeSegmentIdForCurrentPosition] scrollVisible:[player isPlaying]];
    [self refreshControlsState];
}

- (void)playerDidFinishPlaying:(LRPlayer *)aPlayer {
    (void)aPlayer;
    [self refreshControlsState];
}

// ---------------------------------------------------------------------------
// Rename, Delete & 1-Click Actions (Copy, Editor, Export, Summarize in Assistant)
// ---------------------------------------------------------------------------

- (void)beginRenameRecording:(id)sender {
    (void)sender;
    LRRecording *sel = [self selectedRecording];
    if (!sel || [capture isActive]) return;
    renamingTitle = YES;
    [self refreshNotesButton];
    compactPage = LMDetail;
    [renameField setStringValue:[sel title]];
    [self layoutInterface];
    [mainWindow makeFirstResponder:renameField];
}

- (void)commitRenameRecording:(id)sender {
    (void)sender;
    if (!renamingTitle) return;
    LRRecording *sel = [self selectedRecording];
    NSString *nextTitle = [[renameField stringValue]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    renamingTitle = NO;
    if (sel && [nextTitle length]) {
        [store renameRecordingWithId:[sel recordingId] title:nextTitle];
    }
    [self layoutInterface];
    [self reloadRecordingsAndPreserveSelection];
}

- (void)deleteSelectedRecording:(id)sender {
    (void)sender;
    LRRecording *sel = [self selectedRecording];
    if (!sel || [capture isActive]) return;
    [player stop];
    NSString *removedTitle = [[[sel title] copy] autorelease];
    [self dropTranscriptionForId:[sel recordingId]];
    [store deleteRecordingWithId:[sel recordingId]];
    [selectedRecordingId release];
    selectedRecordingId = nil;
    [self reloadRecordingsAndPreserveSelection];
    [self showToast:[NSString stringWithFormat:@"Deleted “%@”", removedTitle]];
}

- (void)copyTranscript:(id)sender {
    (void)sender;
    LRRecording *sel = [self selectedRecording];
    if (!sel) return;
    NSString *plain = [sel plainTranscriptText];
    if (![plain length]) plain = [sel markdownDocument];
    if (LMCopyPlainText(plain, copyTranscriptButton, [copyTranscriptButton bounds])) {
        [copyTranscriptButton pulseSymbol];
        [self showToast:@"Transcript copied"];
    }
}

- (void)copySelectedSegment:(id)sender {
    (void)sender;
    LRRecording *sel = [self selectedRecording];
    if (!sel || ![[sel segments] count]) return;
    NSUInteger idx = [sel segmentIndexAtSeconds:[player positionSeconds]];
    if (idx >= [[sel segments] count]) idx = 0;
    NSString *line = [[[sel segments] objectAtIndex:idx] formattedRowText];
    if (LMCopyPlainText(line, transcriptListView, [transcriptListView rectForRow:idx])) {
        [self showToast:@"Line copied"];
    }
}

- (void)addToNotes:(id)sender { [self sendToNotesWithTranscript:NO]; }
- (void)addWithTranscriptToNotes:(id)sender { [self sendToNotesWithTranscript:YES]; }

- (NSMenu *)menuForSplitButton:(LMSplitButton *)button {
    if (button != notesButton) return nil;
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Add to Notes"] autorelease];
    [[menu addItemWithTitle:@"Add Link Only" action:@selector(addToNotes:) keyEquivalent:@""] setTarget:self];
    [[menu addItemWithTitle:@"Add Link and Transcript" action:@selector(addWithTranscriptToNotes:)
              keyEquivalent:@""] setTarget:self];
    return menu;
}

- (void)sendToNotesWithTranscript:(BOOL)words {
    if (![self canAddToNotesWithTranscript:words]) return;
    if (!LMNotesAvailable()) {
        [self showProblem:@"Notes is unavailable. Check that it’s installed and the screen is unlocked."];
        return;
    }
    // The previous selection remains in the sidebar during a take. Never
    // give its title or words to a link for the live recording.
    BOOL live = [capture isActive];
    LRRecording *rec = live ? nil : [self selectedRecording];
    NSString *rid = live ? [capture recordingId] : [rec recordingId];
    NSString *uri = [LNRecordingScheme stringByAppendingString:rid];
    NSString *title = live ? LRDefaultRecordingTitle([capture source], [[NSDate date] timeIntervalSince1970])
                           : [rec title];
    NSDictionary *link = LNIsRecordingURI(uri) ? LMNotesReference(title, @"Recorder", uri) : nil;
    if (!link) {
        [self showProblem:@"This recording has no usable link. You can still copy its transcript."];
        return;
    }
    NSMutableDictionary *request = [NSMutableDictionary dictionaryWithDictionary:link];
    if (words) {
        NSString *text = [rec plainTranscriptTextWithLimit:65536];
        if (![text length]) {
            [self showProblem:@"The transcript is too long. Choose File → Add to Notes for just the link."];
            return;
        }
        [request setObject:text forKey:@"text"];
    }
    notesActivity = [LMActivity begin:@"Adding to Notes" owner:self show:@selector(showRecorderFromActivity:) stop:NULL];
    [self refreshNotesButton];
    [notesActivity setAppIdentifier:@"org.lumenstep.recorder"];
    [LMSend notesCapture:request target:self then:@selector(sentToNotes:)];
}

- (void)sentToNotes:(LMSend *)sent {
    LMActivity *finished = notesActivity;
    notesActivity = nil;
    [self refreshNotesButton];
    if ([sent ok]) [self showToast:@"Added to the Inbox in Notes"];
    else [self showProblem:@"Couldn’t confirm the note. Check the Inbox in Notes before trying again."];
    [finished finish];
}

- (void)launchEditorWithDraftPath:(NSString *)draftPath {
    if (![draftPath length]) return;
    [lastEditorOpenedPath release];
    lastEditorOpenedPath = [draftPath copy];
    if (headlessTestMode || (getenv("LUMEN_RECORDER_TEST") && strcmp(getenv("LUMEN_RECORDER_TEST"), "1") == 0)) {
        return;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray *candidates = [NSArray arrayWithObjects:
        @"/usr/bin/lumen-editor",
        @"/usr/lib/lumenstep/work/editor/start-installed",
        @"/work/editor/start",
        [[[NSBundle mainBundle] bundlePath] stringByAppendingPathComponent:@"../../../editor/start"],
        @"/opt/LumenEditor.app/LumenEditor",
        nil];
    for (NSString *bin in candidates) {
        if ([fm isExecutableFileAtPath:bin]) {
            @try {
                [NSTask launchedTaskWithLaunchPath:bin
                                         arguments:[NSArray arrayWithObject:draftPath]];
                return;
            } @catch (NSException *ex) {
                (void)ex;
            }
        }
    }
}

- (void)openTranscriptInEditor:(id)sender {
    (void)sender;
    LRRecording *sel = [self selectedRecording];
    if (!sel) return;
    NSError *err = nil;
    NSString *draftPath = [store writeScratchMarkdownForRecording:sel error:&err];
    if (![draftPath length]) {
        [self showToast:([err localizedDescription] ?: @"The transcript could not be opened in Editor. Check your free space, then try again.")];
        return;
    }
    [self launchEditorWithDraftPath:draftPath];
    [self showToast:[NSString stringWithFormat:@"Opened %@ in Editor", [draftPath lastPathComponent]]];
}

// Keeps the selected recording, or a Quick Voice Memo card when there is none.
- (void)keepOnDesktop:(id)sender {
    (void)sender;
    LRRecording *sel = [self selectedRecording];
    NSMutableString *spoken = [NSMutableString string];
    for (LRTranscriptSegment *segment in [sel segments]) {
        if ([spoken length] >= 280) break;
        for (NSString *word in [[segment text] componentsSeparatedByCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]])
            if ([word length]) [spoken appendFormat:[spoken length] ? @" %@" : @"%@", word];
    }
    NSString *excerpt = [spoken length] > 280
        ? [spoken substringToIndex:[spoken rangeOfComposedCharacterSequenceAtIndex:280].location] : spoken;
    [LMSend widget:LMWidgetPinRequest(@"recording", [NSDictionary dictionaryWithObjectsAndKeys:
        sel ? [sel title] ?: @"" : @"Quick Voice Memo", @"title",
        [sel recordingId] ?: @"", @"recording_id",
        (sel ? [store audioPathForRecording:sel] : nil) ?: @"", @"path",
        [sel formattedDuration] ?: @"", @"duration", excerpt, @"excerpt", nil])
             target:self then:@selector(keptOnDesktop:)];
}

- (void)keptOnDesktop:(LMSend *)sent {
    [self showToast:LMWidgetSendMessage([sent widgetResult])];
}

- (void)exportMarkdown:(id)sender {
    (void)sender;
    LRRecording *sel = [self selectedRecording];
    if (!sel) return;

    const char *testExportPath = getenv("LUMEN_RECORDER_EXPORT_PATH");
    if (testExportPath && testExportPath[0]) {
        NSString *dest = [NSString stringWithUTF8String:testExportPath];
        NSData *utf8 = [[sel markdownDocument] dataUsingEncoding:NSUTF8StringEncoding];
        if (LRWriteDataAtomically0600(dest, utf8, NULL)) {
            [self showToast:[NSString stringWithFormat:@"Exported %@", [dest lastPathComponent]]];
        }
        return;
    }

    NSSavePanel *panel = [NSSavePanel savePanel];
    [panel setTitle:@"Save Transcript"];
    [panel setAllowedFileTypes:[NSArray arrayWithObject:@"md"]];
    NSString *defaultName = [NSString stringWithFormat:@"%@.md", [sel title]];
    if ([panel runModalForDirectory:NSHomeDirectory() file:defaultName] == NSOKButton) {
        NSString *chosen = [panel filename];
        if ([chosen length]) {
            NSData *utf8 = [[sel markdownDocument] dataUsingEncoding:NSUTF8StringEncoding];
            if (LRWriteDataAtomically0600(chosen, utf8, NULL)) {
                [self showToast:[NSString stringWithFormat:@"Exported %@", [chosen lastPathComponent]]];
            }
        }
    }
}

- (void)summarizeInAssistant:(id)sender {
    (void)sender;
    LRRecording *sel = [self selectedRecording];
    if (!sel) return;

    BOOL truncated = NO;
    NSString *boundedText = [sel mcpBoundedTranscriptWithMaxBytes:65536 truncated:&truncated];
    if (![boundedText length]) {
        boundedText = [sel markdownDocument];
    }

    NSDictionary *attachment = [NSDictionary dictionaryWithObjectsAndKeys:
        @"transcript", @"kind",
        [NSString stringWithFormat:@"%@ (%@)", [sel title], [sel formattedDuration]], @"title",
        boundedText, @"text",
        [sel recordingId], @"recording_id",
        nil];
    NSString *unsentPrompt = [NSString stringWithFormat:
        @"Summarize “%@” with key takeaways and action items citing [MM:SS] timestamps.",
        [sel title]];

    NSDictionary *payload = [NSDictionary dictionaryWithObjectsAndKeys:
        @"stage_attachment", @"op",
        [NSNumber numberWithBool:YES], @"new_thread",
        [NSNumber numberWithBool:NO], @"auto_send",
        unsentPrompt, @"prompt",
        attachment, @"attachment",
        nil];

    [lastAssistantStagePayload release];
    lastAssistantStagePayload = [payload retain];

    NSString *sockPath = nil;
    const char *explicitSock = getenv("LUMEN_ASSISTANT_SOCKET");
    if (explicitSock && explicitSock[0]) {
        sockPath = [NSString stringWithUTF8String:explicitSock];
    } else {
        const char *rt = getenv("LUMEN_RUN");
        if (!rt || !rt[0]) rt = getenv("XDG_RUNTIME_DIR");
        if (rt && rt[0]) {
            sockPath = [[NSString stringWithUTF8String:rt] stringByAppendingPathComponent:@"lumen-assistant.sock"];
        }
    }

    if ([sockPath length] && lrSendAssistantStageOverSocket(sockPath, payload)) {
        [self showToast:@"The transcript is in Assistant. Press Send there when you are ready"];
        return;
    }

    // Fallback: write 0600 scratch file and trigger show-assistant / lumen-assistant without auto-sending
    [store writeScratchMarkdownForRecording:sel error:NULL];
    const char *rt = getenv("LUMEN_RUN");
    if (!rt || !rt[0]) rt = getenv("XDG_RUNTIME_DIR");
    if (rt && rt[0]) {
        NSString *trigger = [[NSString stringWithUTF8String:rt] stringByAppendingPathComponent:@"show-assistant"];
        LRWriteDataAtomically0600(trigger, [@"1\n" dataUsingEncoding:NSUTF8StringEncoding], NULL);
    }
    if (!headlessTestMode && !(getenv("LUMEN_RECORDER_TEST") && strcmp(getenv("LUMEN_RECORDER_TEST"), "1") == 0)) {
        NSFileManager *fm = [NSFileManager defaultManager];
        if ([fm isExecutableFileAtPath:@"/usr/bin/lumen-assistant"]) {
            @try {
                [NSTask launchedTaskWithLaunchPath:@"/usr/bin/lumen-assistant" arguments:[NSArray array]];
            } @catch (NSException *ex) { (void)ex; }
        }
    }
    [self showToast:@"Opened Assistant"];
}

// ---------------------------------------------------------------------------
// Window Lifecycle & CLI / D-Bus Activation
// ---------------------------------------------------------------------------

- (void)saveWindowGeometry {
    if (!mainWindow) return;
    NSDictionary *geom = [mainWindow utilityGeometry];
    if (geom) {
        [[NSUserDefaults standardUserDefaults] setObject:geom forKey:@"RecorderWindowGeometry"];
    }
}

- (void)windowWillClose:(NSNotification *)note {
    if ([note object] == mainWindow) {
        if (![capture isActive]) {
            [player stop];
        }
        [self saveWindowGeometry];
        [store save:NULL];
    }
}

- (BOOL)prepareForSessionExit {
    if (![capture isActive]) {
        [player stop];
    }
    [self cancelAllTranscriptions];
    [self saveWindowGeometry];
    [store save:NULL];
    return YES;
}

- (void)openRecordingLink:(NSString *)uri {
    NSString *rid = LNIsRecordingURI(uri) ? [uri substringFromIndex:[LNRecordingScheme length]] : nil;
    if ([capture isActive]) {
        if ([[capture recordingId] isEqual:rid]) {
            compactPage = LMDetail;
            [self layoutInterface];
        } else {
            [self showProblem:@"Finish the current recording, then open the link again."];
        }
        return;
    }
    LRRecording *rec = [store recordingForId:rid];
    if (!rec) {
        [self showProblem:@"This recording is no longer in Recorder."];
        return;
    }
    if (renamingTitle && ![selectedRecordingId isEqual:rid]) {
        [self showProblem:@"Finish renaming this recording, then open the link again."];
        return;
    }
    if ([searchQuery length]) [self clearSearch:nil];
    [self dismissToast:nil];
    [self selectRecording:rec moveToDetail:YES];
}

- (void)applyCommandLineArguments:(NSArray *)args {
    if (![args count]) return;
    NSString *selectArg = nil;
    NSString *sourceArg = nil;
    BOOL hasSeek = NO;
    double seekSec = 0.0;

    for (NSUInteger i = 1; i < [args count]; i++) {
        NSString *a = [args objectAtIndex:i];
        if ([a hasPrefix:LNRecordingScheme]) {
            [self openRecordingLink:a];
            return;
        } else if ([a isEqualToString:@"-SelectRecording"] && i + 1 < [args count]) {
            selectArg = [args objectAtIndex:++i];
        } else if ([a isEqualToString:@"-SeekSeconds"] && i + 1 < [args count]) {
            seekSec = [[args objectAtIndex:++i] doubleValue];
            hasSeek = YES;
        } else if ([a isEqualToString:@"-CaptureSource"] && i + 1 < [args count]) {
            sourceArg = [args objectAtIndex:++i];
        }
    }

    if ([sourceArg length] && ![capture isActive]) {
        [self setCaptureSource:LRCaptureSourceFromString(sourceArg)];
    }
    if ([selectArg length]) {
        LRRecording *matched = [store resolveRecordingByIdOrQuery:selectArg];
        if (matched) {
            [self selectRecording:matched moveToDetail:YES];
        }
    }
    if (hasSeek && [self selectedRecording]) {
        [player seekToSeconds:seekSec];
        [transcriptListView setActiveSegmentId:[self activeSegmentIdForCurrentPosition] scrollVisible:YES];
        [self refreshControlsState];
    }
}

- (void)lumenOpenURLs:(NSArray *)urls action:(NSString *)action options:(NSDictionary *)options {
    (void)action;
    (void)options;
    if ([urls count]) {
        NSMutableArray *syntheticArgs = [NSMutableArray arrayWithObject:@"LumenRecorder"];
        [syntheticArgs addObjectsFromArray:urls];
        [self applyCommandLineArguments:syntheticArgs];
        if ([urls count] == 1 && ![[urls objectAtIndex:0] hasPrefix:@"-"] &&
            ![[urls objectAtIndex:0] hasPrefix:LNRecordingScheme]) {
            LRRecording *matched = [store resolveRecordingByIdOrQuery:[urls objectAtIndex:0]];
            if (matched) [self selectRecording:matched moveToDetail:YES];
        }
    }
    [self showWindow];
}

- (void)lumenActivateWithOptions:(NSDictionary *)options {
    (void)options;
    [self showWindow];
}

// ---------------------------------------------------------------------------
// Desktop MCP (`org.lumenstep.MCP`) Live App Bridge (`org.lumenstep.recorder`)
// ---------------------------------------------------------------------------

- (NSDictionary *)lumenMCPContext {
    NSMutableDictionary *ctx = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:YES], @"ok",
        [NSNumber numberWithBool:YES], @"running",
        [NSNumber numberWithBool:(mainWindow != nil && [mainWindow isVisible])], @"window_visible",
        [NSNumber numberWithBool:[capture isActive]], @"is_recording",
        [NSNumber numberWithBool:[capture isPaused]], @"is_paused",
        LRCaptureSourceKey([capture isActive] ? [capture source] : selectedSource), @"capture_source",
        LRCaptureSourceDisplayLabel([capture isActive] ? [capture source] : selectedSource), @"capture_source_label",
        [NSNumber numberWithDouble:round([capture elapsedSeconds] * 100.0) / 100.0], @"recording_elapsed_seconds",
        ([capture recordingId] ?: @""), @"active_recording_id",
        [NSNumber numberWithBool:LRMicPrivacyLeaseExists()], @"mic_privacy_lease_active",
        [NSNumber numberWithBool:[player isPlaying]], @"is_playing",
        [NSNumber numberWithDouble:round([player positionSeconds] * 100.0) / 100.0], @"position_seconds",
        [NSNumber numberWithDouble:round([player durationSeconds] * 100.0) / 100.0], @"duration_seconds",
        (searchQuery ?: @""), @"search_query",
        [NSNumber numberWithUnsignedInteger:[[store allRecordings] count]], @"recording_count",
        [self backend], @"whisper_backend",
        nil];
    LRRecording *sel = [self selectedRecording];
    if (sel) {
        [ctx setObject:[sel mcpSummaryDictionary] forKey:@"selected_recording"];
    }
    return ctx;
}

// A note names one recording. Resolve and act in the same main-loop turn:
// neither search fallback nor a separate seek/play can safely target a link.
static NSDictionary *playbackError(NSString *message) {
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:NO], @"ok",
        message, @"error", nil];
}

- (NSDictionary *)recordingPlayback:(NSDictionary *)args {
    NSString *uri = [args objectForKey:@"uri"];
    NSString *action = [args objectForKey:@"action"];
    BOOL play = [action isEqual:@"play"], skip = [action isEqual:@"skip"];
    id time = [args objectForKey:@"seconds"];
    if (!LNIsRecordingURI(uri) || (!play && !skip && ![action isEqual:@"pause"] && ![action isEqual:@"status"]) ||
        (skip && !time) || (time && ((!skip && !play) || ![time isKindOfClass:[NSNumber class]] ||
        !strcmp([time objCType], @encode(BOOL)) || !isfinite([time doubleValue]) || (play && [time doubleValue] < 0))))
        return playbackError(@"This recording link is invalid. Add the recording again from Recorder.");
    if ([capture isActive]) return playbackError(@"Finish recording in Recorder before playing a link.");
    NSString *rid = [uri substringFromIndex:[LNRecordingScheme length]];
    LRRecording *rec = [store recordingForId:rid];
    if (!rec) return playbackError(@"This recording is no longer in Recorder.");
    if (play && ![selectedRecordingId isEqual:rid]) {
        if (renamingTitle) return playbackError(@"Finish renaming in Recorder, then play the link again.");
        if ([searchQuery length]) [self clearSearch:nil];
        [self selectRecording:rec moveToDetail:YES];
    }
    if (![selectedRecordingId isEqual:rid] || ![[player loadedRecordingId] isEqual:rid])
        return playbackError(@"The selection changed in Recorder. Play the link again.");
    if ([action isEqual:@"pause"]) [player pause];
    if (skip) [player skipBySeconds:[time doubleValue]];
    if (play) {
        // Play normally restarts a finished recording. An explicit link at
        // the very end must instead play the tail, never the beginning.
        if (time) [player seekToSeconds:MIN([time doubleValue], MAX(0., [player durationSeconds] - 0.051))];
        if (![player isPlaying]) [self togglePlayPause:nil];
        if (![player isPlaying]) return playbackError(@"Couldn’t play the sound. Check the recording in Recorder.");
    }
    if (play || skip) {
        [transcriptListView setActiveSegmentId:[self activeSegmentIdForCurrentPosition] scrollVisible:YES];
        [self refreshControlsState];
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES], @"ok",
        uri, @"uri", [NSNumber numberWithBool:[player isPlaying]], @"is_playing",
        [NSNumber numberWithDouble:[player positionSeconds]], @"position_seconds",
        [NSNumber numberWithDouble:[player durationSeconds]], @"duration_seconds", nil];
}

- (NSDictionary *)lumenMCPPerform:(NSString *)op arguments:(NSDictionary *)args {
    NSDictionary *safeArgs = [args isKindOfClass:[NSDictionary class]] ? args : [NSDictionary dictionary];
    if ([op isEqual:@"recording_playback"]) return [self recordingPlayback:safeArgs];

    if ([op isEqualToString:@"search_recordings"] || [op isEqualToString:@"list_recordings"]) {
        NSString *q = [[safeArgs objectForKey:@"query"] isKindOfClass:[NSString class]]
            ? [safeArgs objectForKey:@"query"] : @"";
        NSString *srcFilter = [[safeArgs objectForKey:@"source"] isKindOfClass:[NSString class]]
            ? [[safeArgs objectForKey:@"source"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
            : @"";
        NSInteger maxRes = [[safeArgs objectForKey:@"max_results"] respondsToSelector:@selector(integerValue)]
            ? [[safeArgs objectForKey:@"max_results"] integerValue] : 25;
        if (maxRes < 1) maxRes = 1;
        if (maxRes > 100) maxRes = 100;

        NSArray *matched = [store recordingsMatchingQuery:q];
        NSMutableArray *items = [NSMutableArray array];
        NSUInteger totalMatched = 0;
        for (LRRecording *rec in matched) {
            if ([srcFilter length] && ![srcFilter isEqualToString:@"all"]) {
                LRCaptureSource wanted = LRCaptureSourceFromString(srcFilter);
                if ([rec source] != wanted) continue;
            }
            totalMatched++;
            if ((NSInteger)[items count] < maxRes) {
                [items addObject:[rec mcpSummaryDictionary]];
            }
        }
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ok",
            [NSNumber numberWithUnsignedInteger:totalMatched], @"total_matches",
            items, @"recordings",
            nil];
    }

    if ([op isEqualToString:@"read_transcript"]) {
        NSString *rid = [[safeArgs objectForKey:@"recording_id"] isKindOfClass:[NSString class]]
            ? [safeArgs objectForKey:@"recording_id"] : @"";
        NSString *q = [[safeArgs objectForKey:@"query"] isKindOfClass:[NSString class]]
            ? [safeArgs objectForKey:@"query"] : @"";
        LRRecording *rec = [rid length] ? [store recordingForId:rid] : nil;
        if (!rec && ([rid length] || [q length])) {
            rec = [store resolveRecordingByIdOrQuery:([rid length] ? rid : q)];
        }
        if (!rec) rec = [self selectedRecording];
        if (!rec) {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                @"Recording not found in Lumen Recorder.", @"error",
                nil];
        }
        BOOL truncated = NO;
        NSString *transcript = [rec mcpBoundedTranscriptWithMaxBytes:65536 truncated:&truncated];
        NSMutableArray *segList = [NSMutableArray array];
        NSUInteger used = 0;
        for (LRTranscriptSegment *seg in [rec segments]) {
            NSDictionary *sd = [seg dictionaryRepresentation];
            used += [[[seg formattedMCPText] dataUsingEncoding:NSUTF8StringEncoding] length] + 1;
            if (used > 65536) break;
            [segList addObject:sd];
        }
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ok",
            [rec recordingId], @"recording_id",
            [rec title], @"title",
            [rec formattedDuration], @"formatted_duration",
            [NSNumber numberWithDouble:[rec durationSeconds]], @"duration_seconds",
            LRCaptureSourceKey([rec source]), @"source",
            LRCaptureSourceDisplayLabel([rec source]), @"source_label",
            [NSNumber numberWithBool:truncated], @"truncated",
            transcript, @"transcript",
            segList, @"segments",
            nil];
    }

    if ([op isEqualToString:@"open_recording"]) {
        NSString *rid = [[safeArgs objectForKey:@"recording_id"] isKindOfClass:[NSString class]]
            ? [safeArgs objectForKey:@"recording_id"] : @"";
        NSString *q = [[safeArgs objectForKey:@"query"] isKindOfClass:[NSString class]]
            ? [safeArgs objectForKey:@"query"] : @"";
        LRRecording *rec = [rid length] ? [store recordingForId:rid] : nil;
        if (!rec && ([rid length] || [q length])) {
            rec = [store resolveRecordingByIdOrQuery:([rid length] ? rid : q)];
        }
        if (!rec) rec = [self selectedRecording];
        if (!rec) {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                @"No matching recording found to open.", @"error",
                nil];
        }
        if (!headlessTestMode) {
            [self showWindow];
        }
        [self selectRecording:rec moveToDetail:YES];

        id rawSeek = [safeArgs objectForKey:@"seek_seconds"] ?: [safeArgs objectForKey:@"position_seconds"];
        if ([rawSeek respondsToSelector:@selector(doubleValue)]) {
            [player seekToSeconds:[rawSeek doubleValue]];
            [transcriptListView setActiveSegmentId:[self activeSegmentIdForCurrentPosition] scrollVisible:YES];
            [self refreshControlsState];
        }
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ok",
            [rec recordingId], @"recording_id",
            [rec title], @"title",
            [NSNumber numberWithDouble:[player positionSeconds]], @"position_seconds",
            [rec mcpSummaryDictionary], @"recording",
            nil];
    }

    if ([op isEqualToString:@"seek"]) {
        if ([capture isActive]) {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                @"Cannot seek while an audio recording is active.", @"error",
                nil];
        }
        LRRecording *sel = [self selectedRecording];
        if (!sel) {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                @"No recording selected for seeking.", @"error",
                nil];
        }
        id rawSec = [safeArgs objectForKey:@"seek_seconds"]
                 ?: ([safeArgs objectForKey:@"position_seconds"] ?: [safeArgs objectForKey:@"seconds"]);
        if (![rawSec respondsToSelector:@selector(doubleValue)]) {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                @"seek_seconds is required.", @"error",
                nil];
        }
        [player seekToSeconds:[rawSec doubleValue]];
        if ([[safeArgs objectForKey:@"play"] respondsToSelector:@selector(boolValue)] &&
            [[safeArgs objectForKey:@"play"] boolValue] && ![player isPlaying]) {
            [player play];
        }
        [transcriptListView setActiveSegmentId:[self activeSegmentIdForCurrentPosition] scrollVisible:YES];
        [self refreshControlsState];
        return [self lumenMCPContext];
    }

    if ([op isEqualToString:@"play_pause"]) {
        if ([capture isActive]) {
            [self pauseOrResumeRecording:nil];
            return [self lumenMCPContext];
        }
        NSString *act = [[safeArgs objectForKey:@"action"] isKindOfClass:[NSString class]]
            ? [[safeArgs objectForKey:@"action"] lowercaseString] : @"toggle";
        if ([act isEqualToString:@"play"]) {
            if (![player isPlaying]) [self togglePlayPause:nil];
        } else if ([act isEqualToString:@"pause"]) {
            if ([player isPlaying]) [self togglePlayPause:nil];
        } else if ([act isEqualToString:@"stop"]) {
            [self stopPlayback:nil];
        } else {
            [self togglePlayPause:nil];
        }
        return [self lumenMCPContext];
    }

    if ([op isEqualToString:@"start_recording"]) {
        if ([capture isActive]) {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:YES], @"ok",
                [NSNumber numberWithBool:YES], @"already_recording",
                ([capture recordingId] ?: @""), @"recording_id",
                LRCaptureSourceKey([capture source]), @"source",
                nil];
        }
        if ([[safeArgs objectForKey:@"source"] isKindOfClass:[NSString class]]) {
            [self setCaptureSource:LRCaptureSourceFromString([safeArgs objectForKey:@"source"])];
        }
        [self startNewRecording:nil];
        BOOL started = [capture isActive];
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:started], @"ok",
            [NSNumber numberWithBool:started], @"is_recording",
            ([capture recordingId] ?: @""), @"recording_id",
            LRCaptureSourceKey(selectedSource), @"source",
            LRCaptureSourceDisplayLabel(selectedSource), @"source_label",
            [NSNumber numberWithBool:LRMicPrivacyLeaseExists()], @"mic_privacy_lease_active",
            nil];
    }

    if ([op isEqualToString:@"stop_recording"]) {
        if (![capture isActive]) {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                @"No active recording to stop.", @"error",
                nil];
        }
        NSString *customTitle = [[safeArgs objectForKey:@"title"] isKindOfClass:[NSString class]]
            ? [safeArgs objectForKey:@"title"] : nil;
        [self stopRecording:nil];
        LRRecording *saved = [self selectedRecording];
        if (saved && [customTitle length]) {
            [store renameRecordingWithId:[saved recordingId] title:customTitle];
            [self reloadRecordingsAndPreserveSelection];
        }
        NSMutableDictionary *res = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:(saved != nil)], @"ok",
            [NSNumber numberWithBool:NO], @"is_recording",
            nil];
        if (saved) {
            [res setObject:[saved recordingId] forKey:@"recording_id"];
            [res setObject:[saved title] forKey:@"title"];
            [res setObject:[saved mcpSummaryDictionary] forKey:@"recording"];
            [res setObject:[saved transcriptionStatus] forKey:@"transcription_status"];
        }
        return res;
    }

    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:NO], @"ok",
        [NSString stringWithFormat:@"Unknown Recorder MCP operation: %@", op ?: @""], @"error",
        nil];
}

@end
