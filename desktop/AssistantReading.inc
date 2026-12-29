// SPDX-License-Identifier: GPL-2.0-or-later
// Links and pictures in what an agent wrote. One AssistantReading belongs to each conversation view.
//
// A reply is text from a model. Nothing in it is followed or shown because it says so:
//  - A link says where it leads before it is followed, on hover and on focus. One that shows an address
//    and leads to another is asked about first, and anything but the web, mail and files is refused.
//  - A path in code or in a sentence is a link only once the broker has found it. The broker opens files
//    and refuses the places where keys are kept. See assistant_links.py.
//  - A picture is read only after the broker has called it one, on a thread of its own, and is kept at the
//    size it is shown. Nothing is fetched. A picture from the web is a link.

#include <malloc.h>

static const NSTimeInterval AssistantLookAgain = 1.5;      // a path is asked about again after this, when the feed is laid out
static const NSTimeInterval AssistantStillWritten = 10;    // a picture that changed this recently may be half there
static const CGFloat AssistantReadingLane = 680;           // the widest a reply is set
static const off_t AssistantPictureFile = 64 * 1024 * 1024;

static CGFloat assistantReadingScale(void) {
    return MAX(1, MIN(2, [[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]));
}

@protocol AssistantReadingOwner
- (CGFloat)headerInset;
- (NSDictionary *)currentThread;
- (void)rebuildFeedFromThread:(NSDictionary *)t;
- (void)returnToComposer;
- (NSRect)coveredPartOf:(NSView *)feed;   // by the button that leads to the latest words
@end

// Where a link leads, or why it was not followed, beside the link itself.
@interface AssistantLinkNote : NSView {
@public
    LumenMarkdownFlow *flow;
    BOOL warns;
}
- (void)say:(NSString *)text warning:(BOOL)warning near:(NSRect)link in:(NSView *)feed clearOf:(NSRect)covered;
@end
@implementation AssistantLinkNote
- (void)dealloc { [flow release]; [super dealloc]; }
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point { (void)point; return nil; }
- (void)say:(NSString *)text warning:(BOOL)warning near:(NSRect)link in:(NSView *)feed clearOf:(NSRect)covered {
    warns = warning;
    CGFloat scale = assistantReadingScale(), lead = warns ? LMSizeIcon + LMSpace2 : 0;
    NSRect seen = [feed visibleRect];
    CGFloat most = MIN(LMSizeToast * scale, NSWidth(seen) - 2 * LMSpace2) - 2 * LMSpace3 - lead;
    if ([text length] > 400) text = [[text substringToIndex:400] stringByAppendingString:@"…"];
    [flow release];
    flow = [[LumenMarkdownFlow alloc] initWithText:[[[NSAttributedString alloc] initWithString:markdownBreakable(text, 24)
        attributes:[NSDictionary dictionaryWithObjectsAndKeys:LMFont(LMTypeCaptionSize * scale, NO), NSFontAttributeName,
            LMColorInk(), NSForegroundColorAttributeName, nil]] autorelease] width:MAX(60, most)];
    NSSize size = [flow size];
    size.width = size.width + lead + 2 * LMSpace3;
    size.height = MAX(size.height, warns ? LMSizeIcon : 0) + 2 * LMSpace2;
    NSRect place = { { NSMinX(link), NSMaxY(link) + LMSpace1 }, size };
    place.origin.x = MAX(NSMinX(seen) + LMSpace2, MIN(NSMinX(place), NSMaxX(seen) - LMSpace2 - size.width));
    if (NSMaxY(place) > NSMaxY(seen) || NSIntersectsRect(place, covered)) {
        // Above the link when there is no room below it, and over a picture that fills the view.
        CGFloat above = NSMinY(link) - LMSpace1 - size.height, end = NSMaxY(seen) - LMSpace1;
        if (NSMaxX(place) > NSMinX(covered) && NSHeight(covered) > 0) end = NSMinY(covered) - LMSpace1;
        place.origin.y = above >= NSMinY(seen) ? above : MAX(NSMinY(seen), end - size.height);
    }
    if ([self superview]) [[self superview] setNeedsDisplayInRect:[self frame]];
    [self setFrame:NSIntegralRect(place)];
    [feed addSubview:self positioned:NSWindowAbove relativeTo:nil];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect([self bounds], 0.5, 0.5)
        xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [LMRawColor(p.controlBg) setFill];
    [plate fill];
    [LMRawColor(warns ? p.warning : p.borderStrong) setStroke];
    [plate stroke];
    if (warns) LMDrawIcon(LMIconWarning, NSMakeRect(LMSpace3, LMSpace2, LMSizeIcon, LMSizeIcon), LMRawColor(p.warning), NO);
    [flow drawAtPoint:NSMakePoint(LMSpace3 + (warns ? LMSizeIcon + LMSpace2 : 0), LMSpace2) links:NO];
}
@end

// One link or picture, over the words that show it. The pointer belongs to the conversation, which selects text
// through it. This is where the keyboard and a screen reader find it.
@interface AssistantLinkView : NSView {
@public
    AssistantReading *reading;   // not retained, its owner
    LumenMarkdownSpot *spot;
    LMLink *link;
    NSString *key;
}
- (NSRect)firstRect;   // in the conversation
@end

@interface AssistantReading : NSObject <LumenMarkdownPictures> {
@public
    AssistantFeedView *feed;     // not retained, its owner
    NSString *folder, *threadID;
    NSMutableDictionary *facts;      // path to what the broker found there, and when it was asked
    NSMutableSet *wanted;            // paths to ask about after this layout
    NSMutableDictionary *asked;      // paths on their way to when they were asked
    NSMutableDictionary *pictures;   // path to { mark, size, image, problem, tries }
    NSMutableSet *used;              // pictures in this layout
    NSMutableArray *cells;           // their cells
    NSMutableArray *unread;          // pictures no thread has taken yet
    NSUInteger readers;
    NSMutableDictionary *views;      // key to AssistantLinkView
    NSArray *order;                  // the same, as they are read
    AssistantLinkView *hovered, *pressed, *noted;
    AssistantLinkNote *note;
    BOOL noteStays, relayout;
    NSInteger opening;               // the request that waits for an app
    LMLink *reviewed;
}
- (id)initWithFeed:(AssistantFeedView *)view;
- (void)beginThread:(NSDictionary *)thread;      // before the feed is laid out
- (NSAttributedString *)textFor:(NSString *)raw;
- (void)placeLinks;                              // after it
- (BOOL)reply:(NSDictionary *)reply;
- (AssistantLinkView *)viewAt:(NSPoint)point;
- (void)follow:(AssistantLinkView *)view;
- (void)copyLink:(AssistantLinkView *)view;
- (void)showDestinationOf:(AssistantLinkView *)view;
- (void)hideNote;
- (NSString *)destinationOf:(AssistantLinkView *)view warning:(BOOL *)warning;
- (void)trackPointer:(NSEvent *)event;
- (AssistantLinkView *)focused;                  // the link that has the keyboard, or nil
- (void)goOnFrom:(NSPoint)point back:(BOOL)back;  // Tab in the conversation's text
- (void)placeNote;                               // again, after a scroll or a layout
- (void)layOutAgain;
- (void)show:(NSDictionary *)made in:(LumenMarkdownPictureCell *)cell;
- (void)readNext;
- (void)open:(LMLink *)link at:(AssistantLinkView *)view;
- (void)opened:(NSDictionary *)reply;
@end

static AssistantReading *assistantReader;   // the conversation that is being laid out

static NSAttributedString *assistantReplyText(NSString *raw) {
    return assistantReader ? [assistantReader textFor:raw] : renderMarkdownAs(raw, assistantReadingScale(), nil);
}

static NSString *assistantFileName(NSString *path) {
    return [[path lastPathComponent] length] ? [path lastPathComponent] : path;
}

@implementation AssistantLinkView
- (void)dealloc { [spot release]; [link release]; [key release]; [super dealloc]; }
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point { (void)point; return nil; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)canBecomeKeyView { return ![self isHiddenOrHasHiddenAncestor]; }
- (BOOL)becomeFirstResponder {
    [self setNeedsDisplay:YES];
    [reading showDestinationOf:self];
    return YES;
}
- (BOOL)resignFirstResponder {
    [self setNeedsDisplay:YES];
    if (reading->noted == self) [reading hideNote];
    return YES;
}
- (NSRect)firstRect { return [[spot->rects objectAtIndex:0] rectValue]; }
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    if ([[self window] firstResponder] != self || ![[self window] isKeyWindow]) return;
    [LMRawColor(LMPaletteCurrent().accentFocus) setStroke];
    for (NSValue *each in spot->rects) {
        NSRect r = NSOffsetRect([each rectValue], -NSMinX([self frame]), -NSMinY([self frame]));
        CGFloat out = LMStrokeFocusGap + LMStrokeFocus / 2.0;
        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, -out, -out + 1)
            xRadius:LMRadiusSelection yRadius:LMRadiusSelection];
        [ring setLineWidth:LMStrokeFocus];
        [ring stroke];
    }
}
- (void)keyDown:(NSEvent *)event {
    NSString *typed = [event charactersIgnoringModifiers];
    unichar c = [typed length] ? [typed characterAtIndex:0] : 0;
    BOOL plain = !([event modifierFlags] & (NSControlKeyMask | NSCommandKeyMask | NSAlternateKeyMask));
    if (plain && (c == '\r' || c == '\n' || c == NSEnterCharacter || c == ' ')) {
        if (![event isARepeat]) [reading follow:self];
    } else if (plain && c == 27) [(id<AssistantReadingOwner>)[[self window] delegate] returnToComposer];
    else if (!plain && (c == 'c' || c == 'C') && ![reading->feed->selection length]) [reading copyLink:self];
    else if (plain && (c == '\t' || c == NSBackTabCharacter)) {
        if (c == NSBackTabCharacter || ([event modifierFlags] & NSShiftKeyMask)) [[self window] selectPreviousKeyView:self];
        else [[self window] selectNextKeyView:self];
    } else [super keyDown:event];   // Page Up and Page Down scroll the conversation.
}
- (void)openLink:(id)sender { (void)sender; [reading follow:self]; }
- (void)copyLink:(id)sender { (void)sender; [reading copyLink:self]; }
- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event {
    (void)event;
    return [reading->feed menuForLink:self];
}
- (NSRect)lumenContextMenuAnchor { return NSOffsetRect([self firstRect], -NSMinX([self frame]), -NSMinY([self frame])); }
- (NSString *)accessibilityLabel {
    if (spot->picture) return [spot->picture name];
    return [spot->link->text length] ? spot->link->text : [link address];
}
- (NSString *)accessibilityHelp { return [reading destinationOf:self warning:NULL]; }
- (NSString *)accessibilityRole { return spot->picture ? NSAccessibilityImageRole : NSAccessibilityLinkRole; }
- (BOOL)accessibilityPerformPress { [reading follow:self]; return YES; }
@end

@implementation AssistantReading
- (id)initWithFeed:(AssistantFeedView *)view {
    if (!(self = [super init])) return nil;
    feed = view;
    facts = [NSMutableDictionary new];
    wanted = [NSMutableSet new];
    asked = [NSMutableDictionary new];
    pictures = [NSMutableDictionary new];
    used = [NSMutableSet new];
    cells = [NSMutableArray new];
    unread = [NSMutableArray new];
    views = [NSMutableDictionary new];
    note = [[AssistantLinkNote alloc] initWithFrame:NSZeroRect];
    // A whole picture's memory goes back to the system once it has been made smaller. The heap of each
    // reading thread would keep it, many times what is shown.
    mallopt(M_MMAP_THRESHOLD, 1024 * 1024);
    return self;
}
- (void)dealloc {
    if (assistantReader == self) assistantReader = nil;
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [folder release]; [threadID release]; [facts release]; [wanted release]; [asked release]; [pictures release];
    [used release]; [cells release]; [unread release]; [views release]; [order release]; [note release]; [reviewed release];
    [super dealloc];
}
- (AssistantLinkView *)focused {
    id focus = [[feed window] firstResponder];
    return [focus isKindOfClass:[AssistantLinkView class]] && [focus superview] == feed ? focus : nil;
}
- (id<AssistantReadingOwner>)owner { return (id<AssistantReadingOwner>)[[feed window] delegate]; }

// --- What the text names ---

- (void)beginThread:(NSDictionary *)thread {
    assistantReader = self;
    NSString *tid = dictStr(thread, @"id");
    if (![tid isEqual:threadID]) {
        [threadID release]; threadID = [tid copy];
        [self hideNote];
        opening = 0;
    }
    NSString *cwd = dictStr(thread, @"cwd");
    if (![cwd length]) cwd = [[dictArr(thread, @"attached_folders") firstObject] description];
    [folder release]; folder = [cwd length] ? [cwd copy] : nil;
    [used removeAllObjects];
    [cells removeAllObjects];
}
// What is at a path, or nil until the broker has said. Asks again when the last answer is not new.
- (NSDictionary *)factAt:(NSString *)path {
    NSDictionary *fact = [facts objectForKey:path];
    double now = [NSDate timeIntervalSinceReferenceDate];
    if (!fact || now - [[fact objectForKey:@"asked"] doubleValue] > AssistantLookAgain) [wanted addObject:path];
    return fact;
}
- (void)askAboutPlaces {
    double now = [NSDate timeIntervalSinceReferenceDate];
    // Relayouts during a stream want the same paths each time. One question at a time is enough for each.
    for (NSString *path in [wanted allObjects]) {
        NSNumber *when = [asked objectForKey:path];
        if (when && now - [when doubleValue] < 30) [wanted removeObject:path];
        else [asked setObject:[NSNumber numberWithDouble:now] forKey:path];
    }
    if ([wanted count] && [threadID length])
        [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:@"look_at_links", @"op",
            threadID, @"thread_id", [wanted allObjects], @"paths", nil]];
    [wanted removeAllObjects];
}
// Paths in code and in sentences that name something that is there.
- (void)markPlacesIn:(NSMutableAttributedString *)text {
    static NSCharacterSet *space, *around;
    if (!space) {
        space = [[NSCharacterSet whitespaceAndNewlineCharacterSet] retain];
        around = [[NSCharacterSet characterSetWithCharactersInString:@"\"'“”‘’()[]{},;!?*"] retain];
    }
    NSString *string = [text string];
    NSRange all = NSMakeRange(0, [string length]), run;
    for (NSUInteger i = 0; i < all.length; i = NSMaxRange(run)) {
        id chip = [text attribute:LumenMDChip atIndex:i longestEffectiveRange:&run inRange:all];
        for (NSUInteger start = run.location, j = start; j <= NSMaxRange(run); j++) {
            BOOL end = j == NSMaxRange(run);
            if (!end && (chip || ![space characterIsMember:[string characterAtIndex:j]])) continue;
            NSRange word = NSMakeRange(start, j - start);
            start = j + 1;
            if (!chip) {
                while (word.length && [around characterIsMember:[string characterAtIndex:word.location]]) { word.location++; word.length--; }
                while (word.length && ([around characterIsMember:[string characterAtIndex:NSMaxRange(word) - 1]] ||
                    strchr(".:", MIN(127, [string characterAtIndex:NSMaxRange(word) - 1])))) word.length--;
            }
            if (word.length < 3 || word.length > 1024) continue;
            if ([text attribute:LumenMDLink atIndex:word.location effectiveRange:NULL] ||
                [text attribute:LumenMDCode atIndex:word.location effectiveRange:NULL]) continue;
            NSString *said = markdownWithoutBreaks([string substringWithRange:word]);
            BOOL dot = [said rangeOfString:@"."].location != NSNotFound, colon = [said rangeOfString:@":"].location != NSNotFound;
            if ([said rangeOfString:@"/"].location == NSNotFound && !(dot && (chip || colon))) continue;
            LMLink *place = [LMLink placeNamed:said from:folder];
            if (!place) continue;
            NSString *kind = [[self factAt:[place path]] objectForKey:@"kind"];
            if (![[NSArray arrayWithObjects:@"file", @"folder", @"picture", nil] containsObject:kind ?: @""]) continue;
            [text addAttribute:LumenMDLink value:markdownLink(said, said) range:word];
            [text addAttribute:NSForegroundColorAttributeName value:LMColorAccentText() range:word];
        }
    }
}
- (NSAttributedString *)textFor:(NSString *)raw {
    NSMutableAttributedString *text = [[renderMarkdownAs(raw, assistantReadingScale(), self) mutableCopy] autorelease];
    [self markPlacesIn:text];
    NSRange all = NSMakeRange(0, [text length]), run;
    for (NSUInteger i = 0; i < all.length; i = NSMaxRange(run)) {
        id cell = [[text attribute:NSAttachmentAttributeName atIndex:i longestEffectiveRange:&run inRange:all] attachmentCell];
        if ([cell isKindOfClass:[LumenMarkdownTableCell class]])
            for (NSArray *row in ((LumenMarkdownTableCell *)cell)->rows)
                for (NSMutableAttributedString *words in row) [self markPlacesIn:words];
    }
    return text;
}
- (BOOL)reply:(NSDictionary *)reply {
    NSString *op = dictStr(reply, @"op");
    if ([op isEqual:@"open_link"]) {
        if (opening && dictInt(reply, @"request") == opening) [self opened:reply];
        return YES;
    }
    if (![op isEqual:@"look_at_links"]) return NO;
    if (![dictStr(reply, @"thread_id") isEqual:threadID]) return YES;
    if (!dictBool(reply, @"ok")) { [asked removeAllObjects]; return YES; }
    NSDictionary *found = dictSub(reply, @"found");
    BOOL changed = NO;
    for (NSString *path in found) {
        NSMutableDictionary *fact = [[dictSub(found, path) mutableCopy] autorelease];
        if (!fact || ![asked objectForKey:path]) continue;
        [asked removeObjectForKey:path];
        NSDictionary *old = [facts objectForKey:path];
        for (NSString *part in [NSArray arrayWithObjects:@"kind", @"path", @"mark", nil])
            if (![[old objectForKey:part] ?: @"" isEqual:[fact objectForKey:part] ?: @""]) changed = YES;
        [fact setObject:[NSNumber numberWithDouble:[NSDate timeIntervalSinceReferenceDate]] forKey:@"asked"];
        [facts setObject:fact forKey:path];
    }
    if (changed) [self layOutAgain];
    return YES;
}
- (void)layOutAgain {
    if (relayout) return;
    relayout = YES;
    [self performSelector:@selector(layOutNow) withObject:nil afterDelay:0
                  inModes:[NSArray arrayWithObjects:NSDefaultRunLoopMode, NSModalPanelRunLoopMode, nil]];
}
- (void)layOutNow {
    relayout = NO;
    // Not under a drag, which counts in the characters of the layout it began in.
    if (feed->trackingSelection) { [self performSelector:@selector(layOutAgain) withObject:nil afterDelay:0.2]; return; }
    [[self owner] rebuildFeedFromThread:[[self owner] currentThread]];
}

// --- Pictures ---

- (BOOL)fillPicture:(LumenMarkdownPictureCell *)cell {
    LMLink *link = [LMLink linkTo:cell->link->address from:folder];
    if ([link kind] != LMLinkFile) return NO;
    NSString *path = [link path], *name = assistantFileName(path), *kind = nil, *problem = nil;
    NSDictionary *fact = [self factAt:path];
    kind = [fact objectForKey:@"kind"];
    [cells addObject:cell];
    [used addObject:path];
    if ([kind isEqual:@"missing"]) problem = [NSString stringWithFormat:@"There is no picture at %@.", [link destination]];
    else if ([kind isEqual:@"private"]) problem = [NSString stringWithFormat:@"%@ is kept with sign-ins and keys, so it is not shown.", [link destination]];
    else if ([kind isEqual:@"closed"]) problem = [NSString stringWithFormat:@"You don’t have permission to open %@.", name];
    else if (kind && ![kind isEqual:@"picture"]) problem = [NSString stringWithFormat:@"%@ is not a PNG, JPEG, GIF or WebP picture.", name];
    if (problem) {
        cell->state = LumenPictureProblem;
        cell->problem = [problem copy];
        return YES;
    }
    if (!kind) return YES;
    NSMutableDictionary *made = [pictures objectForKey:path];
    if (![[made objectForKey:@"mark"] isEqual:[fact objectForKey:@"mark"]]) {
        // What was there before stays until the new one has been read.
        if (!made) [pictures setObject:(made = [NSMutableDictionary dictionary]) forKey:path];
        [made setObject:[fact objectForKey:@"mark"] forKey:@"mark"];
        [unread addObject:[NSDictionary dictionaryWithObjectsAndKeys:path, @"path", [fact objectForKey:@"path"], @"real",
            [fact objectForKey:@"mark"], @"mark", nil]];
        [self readNext];
    }
    [self show:made in:cell];
    return YES;
}
- (void)show:(NSDictionary *)made in:(LumenMarkdownPictureCell *)cell {
    NSString *problem = [made objectForKey:@"problem"];
    NSValue *size = [made objectForKey:@"size"];
    if (problem) { cell->state = LumenPictureProblem; [cell->problem release]; cell->problem = [problem copy]; return; }
    if (!size) return;
    cell->state = LumenPictureShown;
    cell->natural = [size sizeValue];
    [cell->image release];
    cell->image = [[made objectForKey:@"image"] retain];
}
// Two at a time: each takes the memory of the whole picture while it is made smaller.
- (void)readNext {
    while (readers < 2 && [unread count]) {
        NSDictionary *next = [[[unread objectAtIndex:0] retain] autorelease];
        [unread removeObjectAtIndex:0];
        readers++;
        [NSThread detachNewThreadSelector:@selector(readPicture:) toTarget:self withObject:next];
    }
}
static BOOL assistantPictureIsWhole(NSData *data) {
    const unsigned char *p = [data bytes];
    size_t n = [data length], end = MIN(n, 64);
    if (n < 26) return NO;
    if (p[0] == 0x89) return memmem(p + n - end, end, "IEND", 4) != NULL;
    if (p[0] == 0xff) return memmem(p + n - end, end, "\xff\xd9", 2) != NULL;
    if (p[0] == 'G') return memchr(p + n - end, 0x3b, end) != NULL;
    return n >= (size_t)lmPhotoNumber(p + 4, 4, YES) + 8;
}
- (void)readPicture:(NSDictionary *)request {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSMutableDictionary *made = [NSMutableDictionary dictionaryWithDictionary:request];
    const char *real = [[request objectForKey:@"real"] fileSystemRepresentation];
    NSData *data = nil;
    off_t length = 0;
    // The very file the broker looked at, and not a link that has taken its place.
    char itself[32], where[PATH_MAX];
    int fd = open(real, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd >= 0) {
        struct stat info;
        snprintf(itself, sizeof itself, "/proc/self/fd/%d", fd);
        ssize_t n = readlink(itself, where, sizeof where - 1);
        if (n > 0 && (where[n] = 0, !strcmp(where, real)) && !fstat(fd, &info) && S_ISREG(info.st_mode)) {
            length = info.st_size;
            if (length <= AssistantPictureFile)
                data = [[[[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:NO] autorelease] readDataToEndOfFile];
        }
        close(fd);
    }
    LMPhotoFacts said = { 0, 0, 1, YES };
    NSImage *image = nil;
    if (LMPhotoIsPlain(data)) {
        said = LMPhotoLook(data);
        if (!said.broken && !LMPhotoTooLarge(said) && said.wide > 0 && said.high > 0) {
            [made setObject:[NSValue valueWithSize:NSMakeSize(said.wide, said.high)] forKey:@"size"];
            [self performSelectorOnMainThread:@selector(pictureMeasured:) withObject:[[made copy] autorelease] waitUntilDone:NO];
            // Twice the size it is shown at, for a dense display.
            double fit = MIN(1, MIN(AssistantReadingLane / (double)said.wide, LMSizeReplyPicture / (double)said.high));
            image = LMPhotoMake(data, MAX(1, lround(2 * fit * MAX(said.wide, said.high))), NULL);
        }
    }
    if (image) [made setObject:image forKey:@"image"];
    if (!assistantPictureIsWhole(data)) [made setObject:[NSNumber numberWithBool:YES] forKey:@"cut"];
    if (length > AssistantPictureFile || (!said.broken && LMPhotoTooLarge(said)))
        [made setObject:said.wide > 0 ? [NSString stringWithFormat:@"%ld × %ld pixels is", said.wide, said.high] : @"This file is" forKey:@"large"];
    [self performSelectorOnMainThread:@selector(pictureRead:) withObject:made waitUntilDone:NO];
    [pool drain];
}
// The entry this answer is for, or nil when the file has changed or left the conversation since.
- (NSMutableDictionary *)entryFor:(NSDictionary *)answer {
    NSMutableDictionary *made = [pictures objectForKey:[answer objectForKey:@"path"]];
    return [[made objectForKey:@"mark"] isEqual:[answer objectForKey:@"mark"]] ? made : nil;
}
- (void)pictureMeasured:(NSDictionary *)answer {
    NSMutableDictionary *made = [self entryFor:answer];
    if (!made || ([made objectForKey:@"size"] && [[made objectForKey:@"size"] isEqual:[answer objectForKey:@"size"]])) return;
    [made setObject:[answer objectForKey:@"size"] forKey:@"size"];
    [made removeObjectForKey:@"problem"];
    [self layOutAgain];
}
- (void)pictureRead:(NSDictionary *)answer {
    readers--;
    [self readNext];
    NSMutableDictionary *made = [self entryFor:answer];
    if (!made) return;
    NSString *path = [answer objectForKey:@"path"];
    NSImage *image = [answer objectForKey:@"image"];
    double age = [[NSDate date] timeIntervalSince1970] - [[[facts objectForKey:path] objectForKey:@"changed"] doubleValue];
    if ([answer objectForKey:@"cut"] && age < AssistantStillWritten && [[made objectForKey:@"tries"] intValue] < 60) {
        // Still being written. Look again until it is whole, or has stopped growing.
        [made setObject:[NSNumber numberWithInt:[[made objectForKey:@"tries"] intValue] + 1] forKey:@"tries"];
        [self performSelector:@selector(lookAgainAt:) withObject:path afterDelay:1];
        if (!image) return;
    }
    if (image) {
        [made setObject:image forKey:@"image"];
        for (LumenMarkdownPictureCell *cell in cells)
            if ([[[LMLink linkTo:cell->link->address from:folder] path] isEqual:path]) [self show:made in:cell];
        [feed setNeedsDisplay:YES];
        return;
    }
    NSString *name = assistantFileName(path), *large = [answer objectForKey:@"large"];
    [made removeObjectForKey:@"image"];
    [made removeObjectForKey:@"size"];
    [made setObject:large ? [NSString stringWithFormat:@"%@ is too large to show here. %@ more than fits in a reply.", name, large]
        : [NSString stringWithFormat:@"%@ is damaged and cannot be shown.", name] forKey:@"problem"];
    [self layOutAgain];
}
- (void)lookAgainAt:(NSString *)path {
    if (![pictures objectForKey:path]) return;
    if ([[[pictures objectForKey:path] objectForKey:@"mark"] length] && ![[pictures objectForKey:path] objectForKey:@"image"])
        [[pictures objectForKey:path] setObject:@"" forKey:@"mark"];   // Read it again even when it has not grown.
    [facts removeObjectForKey:path];
    [wanted addObject:path];
    [self askAboutPlaces];
}

// --- Where they are ---

- (void)placeLinks {
    NSMutableDictionary *now = [NSMutableDictionary dictionary];
    NSMutableArray *inOrder = [NSMutableArray array];
    NSUInteger n = 0;
    for (AssistantFeedCard *card in feed->cards) {
        n++;
        if (!card->selectableBody || !card->bodyLayout || card->isApproval || card->isQuestion || card->isOnboarding) continue;
        NSMutableDictionary *seen = [NSMutableDictionary dictionary];
        for (LumenMarkdownSpot *spot in LumenMarkdownSpots(card->bodyLayout, card->bodyRect.origin)) {
            NSString *address = spot->link->address ?: @"";
            NSNumber *times = [NSNumber numberWithInt:[[seen objectForKey:address] intValue] + 1];
            [seen setObject:times forKey:address];
            NSString *key = [NSString stringWithFormat:@"%lu %@ %@", (unsigned long)n, times, address];
            AssistantLinkView *view = [views objectForKey:key];
            if (!view) {
                view = [[[AssistantLinkView alloc] initWithFrame:NSZeroRect] autorelease];
                view->reading = self;
                view->key = [key copy];
            }
            [view->spot release]; view->spot = [spot retain];
            [view->link release]; view->link = [[LMLink linkTo:address from:folder] retain];
            if ([view->link kind] == LMLinkFile) [self factAt:[view->link path]];
            NSRect whole = NSZeroRect;
            for (NSValue *rect in spot->rects) whole = NSIsEmptyRect(whole) ? [rect rectValue] : NSUnionRect(whole, [rect rectValue]);
            [view setFrame:NSIntegralRect(NSInsetRect(whole, -2 * LMSpace1, -2 * LMSpace1))];
            if ([view superview] != feed) [feed addSubview:view];
            [now setObject:view forKey:key];
            [inOrder addObject:view];
        }
    }
    AssistantLinkView *focused = [self focused];
    for (NSString *key in views) {
        AssistantLinkView *old = [views objectForKey:key];
        if ([now objectForKey:key]) continue;
        if (old == focused) [[self owner] returnToComposer];
        if (old == hovered) hovered = nil;
        if (old == pressed) pressed = nil;
        if (old == noted) [self hideNote];
        [old removeFromSuperview];
    }
    [views setDictionary:now];
    [order release]; order = [inOrder copy];
    [self placeNote];

    for (NSString *path in [pictures allKeys]) if (![used containsObject:path]) [pictures removeObjectForKey:path];
    [self askAboutPlaces];
    if (assistantReader == self) assistantReader = nil;
}
- (AssistantLinkView *)viewAt:(NSPoint)point {
    for (AssistantLinkView *view in order)
        for (NSValue *rect in view->spot->rects)
            if (NSPointInRect(point, [rect rectValue])) return view;
    return nil;
}
- (void)trackPointer:(NSEvent *)event {
    NSPoint p = [feed convertPoint:[event locationInWindow] fromView:nil];
    AssistantLinkView *over = NSPointInRect(p, [feed visibleRect]) && ![feed isHiddenOrHasHiddenAncestor] &&
        ![LMReview activeIn:[feed window]] ? [self viewAt:p] : nil;
    if (over) [[NSCursor pointingHandCursor] set];
    if (over == hovered) return;
    hovered = over;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showHovered) object:nil];
    if (noted && noted != over && !noteStays && [[feed window] firstResponder] != noted) [self hideNote];
    if (over) [self performSelector:@selector(showHovered) withObject:nil afterDelay:LMTimeActivityDelay / 1000.0];
    else {
        [[feed window] invalidateCursorRectsForView:feed];
        if ([self focused] && !noted) [self showDestinationOf:[self focused]];
    }
}
// The next control after the place that was clicked, as on a page in a browser.
- (void)goOnFrom:(NSPoint)point back:(BOOL)back {
    NSView *best = nil;
    NSPoint at = NSZeroPoint;
    for (NSView *view in [feed subviews]) {
        if (![view acceptsFirstResponder] || [view isHidden] || ([view isKindOfClass:[NSControl class]] && ![(NSControl *)view isEnabled])) continue;
        NSRect r = [view isKindOfClass:[AssistantLinkView class]] ? [(AssistantLinkView *)view firstRect] : [view frame];
        BOOL after = NSMinY(r) > point.y || (NSMaxY(r) > point.y && NSMinX(r) > point.x);
        if (after == back) continue;
        BOOL sooner = NSMinY(r) < at.y || (NSMinY(r) == at.y && NSMinX(r) < at.x);
        if (best && sooner == back) continue;
        best = view;
        at = r.origin;
    }
    if (best) {
        [[feed window] makeFirstResponder:best];
        [best scrollRectToVisible:NSInsetRect([best bounds], 0, -LMSpace2)];
        [self placeNote];
    } else if (back) [[feed window] selectPreviousKeyView:feed];
    else [[self owner] returnToComposer];
}
- (void)showHovered { if (hovered && !(noted == hovered && noteStays)) [self showDestinationOf:hovered]; }

// --- Saying where, and going there ---

- (NSString *)destinationOf:(AssistantLinkView *)view warning:(BOOL *)warning {
    LMLink *link = view->link;
    NSString *kind = [link path] ? [[facts objectForKey:[link path]] objectForKey:@"kind"] : nil;
    LumenMarkdownPictureCell *picture = view->spot->picture;
    if (warning) *warning = YES;
    if ([link kind] == LMLinkRefused) return [NSString stringWithFormat:@"%@\n%@", [link reason], [link address]];
    if (picture && picture->state == LumenPictureProblem) return picture->problem;
    if ([kind isEqual:@"missing"]) return [NSString stringWithFormat:@"“%@” is no longer here.\n%@", assistantFileName([link path]), [link destination]];
    if ([kind isEqual:@"private"]) return [NSString stringWithFormat:@"“%@” is kept with sign-ins and keys, so it is not opened from here.", assistantFileName([link path])];
    NSString *mislead = [link warningForText:view->spot->link->text];
    if (mislead) return [NSString stringWithFormat:@"%@\n%@", mislead, [link destination]];
    if (warning) *warning = NO;
    if (picture) return [NSString stringWithFormat:@"Open in Preview · %@", [link destination]];
    if ([kind isEqual:@"folder"]) return [NSString stringWithFormat:@"Open in Files · %@", [link destination]];
    return [link destination];
}
- (void)say:(NSString *)text warning:(BOOL)warning at:(AssistantLinkView *)view stays:(BOOL)stays {
    noted = view;
    noteStays = stays;
    [note say:text warning:warning near:[view firstRect] in:feed clearOf:[[self owner] coveredPartOf:feed]];
    if (stays) LMAnnounce(view, text);
}
- (void)showDestinationOf:(AssistantLinkView *)view {
    BOOL warning = NO;
    NSString *text = [self destinationOf:view warning:&warning];
    [self say:text warning:warning at:view stays:NO];
}
- (void)placeNote {
    if (noted) [note say:markdownWithoutBreaks([note->flow->storage string]) warning:note->warns near:[noted firstRect]
                      in:feed clearOf:[[self owner] coveredPartOf:feed]];
}
- (void)hideNote {
    noted = nil;
    noteStays = NO;
    [note removeFromSuperview];
}
- (void)copyLink:(AssistantLinkView *)view {
    LMCopyPlainText([view->link address], feed, [view firstRect]);
}
- (void)follow:(AssistantLinkView *)view {
    [[view retain] autorelease];
    [[feed window] makeFirstResponder:view];
    LMLink *link = view->link;
    NSString *mislead = [link warningForText:view->spot->link->text];
    if ([link kind] == LMLinkRefused) {
        [self say:[self destinationOf:view warning:NULL] warning:YES at:view stays:YES];
    } else if (mislead && !reviewed) {
        reviewed = [link retain];
        [self hideNote];
        LMReview *sheet = [LMReview presentIn:[feed window] header:[[self owner] headerInset] title:@"Open this link?"
            explanation:mislead confirm:@"Open" target:self action:@selector(linkReviewed:)];
        [sheet setConstructive:YES];
        [sheet setDocument:[link kind] == LMLinkMail ? [link destination] : [link address]];
        [sheet setTextScale:assistantReadingScale() touch:NO rightToLeft:NO];
    } else [self open:link at:view];
}
- (void)linkReviewed:(LMReview *)sheet {
    LMLink *link = [reviewed autorelease];
    reviewed = nil;
    if (![sheet confirmed]) return;
    AssistantLinkView *view = [self focused];
    if (view && ![[view->link address] isEqual:[link address]]) view = nil;
    [self open:link at:view];
}
- (void)open:(LMLink *)link at:(AssistantLinkView *)view {
    if ([link kind] != LMLinkFile) {
        if (![link openAddress] && view) [self say:@"Nothing on this computer took this address. Copy Link keeps it." warning:YES at:view stays:YES];
        return;
    }
    static NSInteger serial;
    opening = ++serial;
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:@"open_link", @"op", threadID, @"thread_id",
        [link path], @"path", [NSNumber numberWithInteger:[link line]], @"line", [NSNumber numberWithInteger:opening], @"request", nil]];
    [self performSelector:@selector(stillOpening:) withObject:[NSNumber numberWithInteger:opening] afterDelay:LMTimeActivityDelay / 1000.0];
}
- (void)stillOpening:(NSNumber *)request {
    AssistantLinkView *view = [self focused];
    if ([request integerValue] != opening || !view) return;
    [self say:[NSString stringWithFormat:@"Opening “%@”…", assistantFileName([view->link path] ?: @"")] warning:NO at:view stays:YES];
}
- (void)opened:(NSDictionary *)reply {
    opening = 0;
    AssistantLinkView *view = [self focused];
    if (!view) return;
    if (dictBool(reply, @"ok")) { if (noteStays) [self showDestinationOf:view]; return; }
    [self say:dictStr(reply, @"error") warning:YES at:view stays:YES];
    if ([view->link path]) { [facts removeObjectForKey:[view->link path]]; [wanted addObject:[view->link path]]; [self askAboutPlaces]; }
}
@end
