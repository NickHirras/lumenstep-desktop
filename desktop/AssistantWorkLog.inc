// SPDX-License-Identifier: GPL-2.0-or-later
// A reply and the log of the work behind it: what the agent wrote and did, in order.
//
// The broker sends a reply's steps with every update, up to a dozen times a second. Rows, notes and opened
// actions are therefore views that stay, found by the step's id, so focus, scrolling and what a person opened
// survive every update. What the agent wrote is laid out once for each width and appearance and kept.
//
// Closed, a reply is its answer under one line. The rules are in docs/hig/assistant.md, "Finished
// conversations and the work log".
#import "../kit/LumenFormats.h"

static NSString *const AssistantLeftScreens = @"LumenWindowDidLeaveScreens";
static NSString *const AssistantKeyboardMoved = @"LumenKeyboardFocus";
static const NSTimeInterval AssistantWorthTiming = 5;  // a finished action's time is said from here on
static const NSTimeInterval AssistantPatience = 10;    // for the details of an action, as Files waits for a folder
static const NSTimeInterval AssistantLongestTurn = 30 * 86400;  // more than this, and one of the times is wrong
static const NSTimeInterval AssistantSightAgain = 2;    // whether a window that was out of sight is back
static const NSTimeInterval AssistantFrameOutOfSight = 0.2;  // from one frame to the next, a little under what the backend waits
static const NSUInteger AssistantNewestShown = 8;      // of a run of actions that is still growing
static const NSUInteger AssistantShownAtOnce = 100;    // of a longer run, and of its earlier actions each time

// ---------------------------------------------------------------------------------------------------------
// Words
// ---------------------------------------------------------------------------------------------------------

// 42 s, 6 min 47 s, 1 hr 12 min.
static NSString *assistantElapsed(NSTimeInterval seconds, BOOL spoken) {
    long n = seconds > 0 ? (long)seconds : 0;
    long high = n >= 3600 ? n / 3600 : n / 60, low = n >= 3600 ? n % 3600 / 60 : n % 60;
    if (!spoken) {
        if (n < 60) return [NSString stringWithFormat:@"%ld s", n];
        return [NSString stringWithFormat:n >= 3600 ? @"%ld hr %ld min" : @"%ld min %ld s", high, low];
    }
    NSString *big = n >= 3600 ? @"hour" : @"minute", *small = n >= 3600 ? @"minute" : @"second";
    NSString *rest = [NSString stringWithFormat:@"%ld %@%@", low, small, low == 1 ? @"" : @"s"];
    return n < 60 ? rest : [NSString stringWithFormat:@"%ld %@%@ %@", high, big, high == 1 ? @"" : @"s", rest];
}

// How long something took, or -1 when that is not known: a time is missing, or the two cannot both be right.
static NSTimeInterval assistantSpan(NSTimeInterval began, NSTimeInterval ended) {
    if (began <= 0 || ended <= 0 || ended < began - 1 || ended - began > AssistantLongestTurn) return -1;
    return MAX(0, ended - began);
}

typedef struct {
    NSString *tool, *once, *often, *start, *going, *one, *many, *now, *spoken;
    LMIcon icon;
} AssistantToolWords;

// What each kind of action is called: a finished group, a group at work, a part of a mixed one, and now.
static const AssistantToolWords *assistantToolWords(NSString *tool) {
    static const AssistantToolWords words[] = {
        {@"command", @"Ran 1 command", @"Ran %@ commands", @"Running 1 command", @"Running %@ commands", @"1 command", @"%@ commands", @"Running", @"Command", LMIconTerminal},
        {@"read", @"Read 1 file", @"Read %@ files", @"Reading 1 file", @"Reading %@ files", @"1 read", @"%@ reads", @"Reading", @"Read", LMIconDocument},
        {@"edit", @"Edited 1 file", @"Edited %@ files", @"Editing 1 file", @"Editing %@ files", @"1 edit", @"%@ edits", @"Editing", @"Edit", LMIconEdit},
        {@"search", @"Searched once", @"Searched %@ times", @"Running 1 search", @"Running %@ searches", @"1 search", @"%@ searches", @"Searching for", @"Search", LMIconSearch},
        {@"fetch", @"Opened 1 page", @"Opened %@ pages", @"Opening 1 page", @"Opening %@ pages", @"1 page", @"%@ pages", @"Opening", @"Page", LMIconGlobe},
        {@"app", @"Used an app once", @"Used apps %@ times", @"1 app action at work", @"%@ app actions at work", @"1 app action", @"%@ app actions", @"Using", @"App", LMIconGrid},
        {@"agent", @"Asked 1 helper agent", @"Asked %@ helper agents", @"1 helper agent at work", @"%@ helper agents at work", @"1 helper agent", @"%@ helper agents", @"Helper agent at work:", @"Helper agent", LMIconChip},
        {@"plan", @"Updated the plan", @"Updated the plan %@ times", @"Updating the plan", @"Updating the plan", @"1 plan update", @"%@ plan updates", @"Updating the plan", @"Plan", LMIconList},
        {@"other", @"1 other action", @"%@ other actions", @"1 action at work", @"%@ actions at work", @"1 other", @"%@ others", @"Using", @"Tool", LMIconSliders},
    };
    size_t count = sizeof words / sizeof *words;
    for (size_t i = 0; i < count; i++) if ([words[i].tool isEqual:tool]) return &words[i];
    return &words[count - 1];
}
static BOOL assistantStepIs(NSDictionary *step, NSString *kind) { return [dictStr(step, @"kind") isEqual:kind]; }
static BOOL assistantStepFailed(NSDictionary *step) { return [dictStr(step, @"state") isEqual:@"error"]; }
static BOOL assistantStepRuns(NSDictionary *step) { return [dictStr(step, @"state") isEqual:@"running"]; }

// Where an action stands. It is over when its state or its end says so. Anything else is still to come while the
// turn goes on, and was cut off with the turn when it does not.
typedef enum { AssistantStepOver, AssistantStepAtWork, AssistantStepWaits, AssistantStepCutOff } AssistantStepPhase;
static AssistantStepPhase assistantStepPhase(NSDictionary *step, BOOL live, BOOL waits) {
    NSString *state = dictStr(step, @"state");
    if ([state isEqual:@"done"] || [state isEqual:@"error"]) return AssistantStepOver;
    if ([state isEqual:@"cancelled"]) return AssistantStepCutOff;
    if (![state isEqual:@"running"] && dictNum(step, @"ended") > 0) return AssistantStepOver;
    return !live ? AssistantStepCutOff : waits ? AssistantStepWaits : AssistantStepAtWork;
}
static NSString *assistantStepText(NSDictionary *step) {
    return [dictStr(step, @"text") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}
static NSString *assistantCount(NSUInteger n, NSString *one, NSString *many) {
    return n == 1 ? one : [NSString stringWithFormat:many, LMFormatInteger(n)];
}
static NSString *assistantActionCount(NSUInteger n) { return assistantCount(n, @"1 action", @"%@ actions"); }
// A row has one line. What came with several becomes one.
static NSString *assistantOneLine(NSString *text) {
    if ([text rangeOfCharacterFromSet:[NSCharacterSet newlineCharacterSet]].location == NSNotFound) return text;
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *part in [text componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]])
        if ([part length]) [parts addObject:part];
    return [parts componentsJoinedByString:@" "];
}

// The steps of a reply as the log can use them: each a dictionary with an id of its own. A step whose id is missing
// or taken gets one from its place. The broker knows none by that name, so nobody asks for the details of it.
static NSArray *assistantSteps(NSDictionary *m, BOOL known) {
    NSArray *steps = dictArr(m, @"steps");
    NSMutableSet *seen = [NSMutableSet setWithCapacity:[steps count]];
    NSMutableArray *fit = nil;
    for (NSUInteger i = 0; i < [steps count]; i++) {
        NSDictionary *step = [steps objectAtIndex:i];
        BOOL usable = [step isKindOfClass:[NSDictionary class]];
        NSString *name = dictStr(step, @"id");
        BOOL taken = ![name length] || [seen containsObject:name];
        if (!fit && (!usable || taken || !known)) fit = [NSMutableArray arrayWithArray:[steps subarrayWithRange:NSMakeRange(0, i)]];
        if (!usable) continue;
        if (taken || !known) {
            while (taken && (![name length] || [seen containsObject:name])) name = [name stringByAppendingFormat:@"~%lu", (unsigned long)i];
            NSMutableDictionary *own = [NSMutableDictionary dictionaryWithDictionary:step];
            [own setObject:name forKey:@"id"];
            [own removeObjectForKey:@"detail"];
            step = own;
        }
        [seen addObject:name];
        [fit addObject:step];
    }
    return fit ?: steps;
}

// Actions with nothing said between them are one run, and the thoughts between two of them are in it.
static NSUInteger assistantRunEnd(NSArray *steps, NSUInteger first) {
    NSUInteger end = first + 1;
    if (!assistantStepIs([steps objectAtIndex:first], @"tool")) return end;
    for (NSUInteger i = end; i < [steps count]; i++) {
        NSDictionary *step = [steps objectAtIndex:i];
        if (assistantStepIs(step, @"text") && [assistantStepText(step) length]) break;
        if (assistantStepIs(step, @"tool")) end = i + 1;
    }
    return end;
}

// "NativeDock.inc:12–80" is a part of NativeDock.inc. Any other colon belongs to the name.
static NSString *assistantFileInTitle(NSString *title) {
    NSUInteger colon = [title rangeOfString:@":" options:NSBackwardsSearch].location, dash = NSNotFound;
    if (colon == NSNotFound || !colon) return title;
    for (NSUInteger i = colon + 1; i < [title length]; i++) {
        unichar c = [title characterAtIndex:i];
        if ((c == 0x2013 || c == '-') && dash == NSNotFound && i > colon + 1) dash = i;
        else if (c < '0' || c > '9') return title;
    }
    return dash == NSNotFound ? title : [title substringToIndex:colon];
}

// A path as a person knows it: from the conversation's folder, or from home.
static NSString *assistantShortPath(NSString *path, NSDictionary *thread) {
    NSArray *folders = dictArr(thread, @"attached_folders");
    NSString *folder = dictStr(thread, @"cwd");
    if (![folder length] && [folders count]) folder = [[folders objectAtIndex:0] description];
    if ([folder length] > 1 && [path hasPrefix:[folder stringByAppendingString:@"/"]])
        return [path substringFromIndex:[folder length] + 1];
    NSString *home = [NSHomeDirectory() stringByAppendingString:@"/"];
    return [path hasPrefix:home] ? [@"~/" stringByAppendingString:[path substringFromIndex:[home length]]] : path;
}
// An action that named a protected file keeps its kind and that file's name, as in "Command · .env".
static BOOL assistantStepIsWithheld(NSDictionary *step) {
    NSString *tool = assistantToolWords(dictStr(step, @"tool"))->tool, *title = dictStr(step, @"title");
    NSString *kind = [tool isEqual:@"other"] ? @"Tool" : [tool capitalizedString];  // the broker's words
    return !dictBool(step, @"detail") && [title hasPrefix:[kind stringByAppendingString:@" · "]];
}
static BOOL assistantStepIsCode(NSDictionary *step) {
    return !assistantStepIsWithheld(step) && [[NSArray arrayWithObjects:@"command", @"read", @"edit", @"search", nil] containsObject:dictStr(step, @"tool")]
        && [dictStr(step, @"title") length];
}
// What an action was about, in one line. Its label is the name of a tool or a word for its kind, and is only said:
// for a tool of no known kind, and where there is no title, as in a branch.
static NSString *assistantStepTitle(NSDictionary *step, NSDictionary *thread) {
    NSString *tool = assistantToolWords(dictStr(step, @"tool"))->tool, *title = assistantOneLine(dictStr(step, @"title"));
    NSString *label = toolChipWords(assistantOneLine(dictStr(step, @"label")));
    if (assistantStepIsWithheld(step)) return title;
    if ([tool isEqual:@"read"] || [tool isEqual:@"edit"]) title = assistantShortPath(title, thread);
    if ([tool isEqual:@"plan"]) return [title length] ? title : @"Updated the plan";
    if (![tool isEqual:@"other"] && [title length]) return title;
    if (![label length]) label = assistantToolWords(tool)->spoken;
    return [title length] && ![title isEqual:label] ? [NSString stringWithFormat:@"%@: %@", label, title] : label;
}

// "Ran 5 commands", "Edited 2 files", or a count and its makeup. It names what has finished and only counts the
// rest: "Ran 5 commands · 1 running". With nothing finished it names what comes first: "Running 2 commands".
static NSString *assistantGroupTitle(NSArray *tools, BOOL live, BOOL waits) {
    static NSString *const after[] = {@"", @" running", @" waiting", @" stopped"};
    NSUInteger counts[4] = {0};
    for (NSDictionary *step in tools) counts[assistantStepPhase(step, live, waits)]++;
    int named = 0;
    while (named < 3 && !counts[named]) named++;
    NSUInteger n = counts[named];
    NSMutableArray *kinds = [NSMutableArray array];
    NSCountedSet *each = [NSCountedSet set];
    NSMutableSet *files = [NSMutableSet set];
    BOOL unnamed = NO;
    for (NSDictionary *step in tools) {
        if ((int)assistantStepPhase(step, live, waits) != named) continue;
        NSString *kind = assistantToolWords(dictStr(step, @"tool"))->tool;
        if (![each containsObject:kind]) [kinds addObject:kind];
        [each addObject:kind];
        NSString *file = assistantFileInTitle(dictStr(step, @"title"));
        [files addObject:file];
        // One change of several files is named "a.c, b.c and 3 more" or "a.c → b.c".
        if (![file length] || [file rangeOfString:@", "].length || [file rangeOfString:@" → "].length) unnamed = YES;
    }
    NSString *title;
    if ([kinds count] == 1) {
        const AssistantToolWords *words = assistantToolWords([kinds objectAtIndex:0]);
        // Files are counted once, however often they were read. Where a name is not that of one file, count the actions.
        BOOL filed = [words->tool isEqual:@"read"] || [words->tool isEqual:@"edit"];
        unnamed = filed && unnamed;
        if (filed && !unnamed) n = [files count];
        if (named == AssistantStepOver && !unnamed) title = assistantCount(n, words->once, words->often);
        else if (named == AssistantStepAtWork && !unnamed) title = assistantCount(n, words->start, words->going);
        else title = [assistantCount(n, words->one, words->many) stringByAppendingString:after[named]];
    } else {
        title = [assistantActionCount(n) stringByAppendingString:after[named]];
        if (named == AssistantStepOver) {
            NSMutableArray *parts = [NSMutableArray array];
            for (NSString *kind in kinds) {
                const AssistantToolWords *words = assistantToolWords(kind);
                [parts addObject:assistantCount([each countForObject:kind], words->one, words->many)];
            }
            title = [NSString stringWithFormat:@"%@: %@", title, [parts componentsJoinedByString:@", "]];
        }
    }
    for (int phase = named + 1; phase < 4; phase++)
        if (counts[phase]) title = [title stringByAppendingFormat:@" · %@%@", LMFormatInteger(counts[phase]), after[phase]];
    return title;
}
// What is separated by a dot on screen is separated by a pause when it is spoken.
static NSString *assistantSpoken(NSString *words) { return [words stringByReplacingOccurrencesOfString:@" · " withString:@", "]; }

// A reply from before steps were kept has only the names of its actions: "64 actions: Bash 40, Read 24".
static NSString *assistantToolsLine(NSArray *tools) {
    NSMutableArray *names = [NSMutableArray array];
    NSCountedSet *counts = [NSCountedSet set];
    NSUInteger failed = 0;
    for (NSDictionary *tool in tools) {
        NSString *name = toolChipWords(dictStr(tool, @"label"));
        if (![name length]) name = @"Other";
        if (![counts containsObject:name]) [names addObject:name];
        [counts addObject:name];
        failed += [[NSArray arrayWithObjects:@"error", @"failed", nil] containsObject:dictStr(tool, @"state")];
    }
    NSMutableArray *parts = [NSMutableArray array];
    while ([names count]) {  // the most used first, and the first used among equals
        NSString *most = [names objectAtIndex:0];
        for (NSString *name in names) if ([counts countForObject:name] > [counts countForObject:most]) most = name;
        NSUInteger n = [counts countForObject:most];
        [parts addObject:n > 1 ? [NSString stringWithFormat:@"%@ %@", most, LMFormatInteger(n)] : most];
        [names removeObject:most];
    }
    NSString *line = [NSString stringWithFormat:@"%@: %@", assistantActionCount([tools count]), [parts componentsJoinedByString:@", "]];
    return failed ? [line stringByAppendingFormat:@" · %@ failed", LMFormatInteger(failed)] : line;
}

// Output meant for a terminal, without its colors and its returns.
static NSString *assistantPlainOutput(NSString *text) {
    if ([text rangeOfString:@"\r"].location != NSNotFound)
        text = [text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    NSUInteger length = [text length];
    if ([text rangeOfString:@"\033"].location == NSNotFound) return text;
    NSMutableString *plain = [NSMutableString stringWithCapacity:length];
    NSCharacterSet *final = [NSCharacterSet characterSetWithRange:NSMakeRange('@', '~' - '@' + 1)];
    NSScanner *scanner = [NSScanner scannerWithString:text];
    [scanner setCharactersToBeSkipped:nil];
    while (![scanner isAtEnd]) {
        NSString *part = nil;
        if ([scanner scanUpToString:@"\033" intoString:&part]) [plain appendString:part];
        if ([scanner isAtEnd]) break;
        [scanner setScanLocation:[scanner scanLocation] + 1];
        if (![scanner scanString:@"[" intoString:NULL]) continue;
        [scanner scanUpToCharactersFromSet:final intoString:NULL];
        if (![scanner isAtEnd]) [scanner setScanLocation:[scanner scanLocation] + 1];
    }
    return plain;
}

// ---------------------------------------------------------------------------------------------------------
// Text
// ---------------------------------------------------------------------------------------------------------

// Drawn text in the current colors stays valid for as long as this does.
static unsigned assistantInkStamp(void) {
    LMPalette p = LMPaletteCurrent();
    return p.ink * 31u ^ p.accentText * 17u ^ p.canvas * 7u ^ p.mutedStrong ^ (p.dark ? 1u << 31 : 0);
}

// Narration is written in the quiet ink, so that nothing moves when an answer turns out to be one.
static NSAttributedString *assistantQuietText(NSAttributedString *source);

// A table of its own. The one it is made from belongs to the reader, who uses it again.
static NSTextAttachment *assistantQuietTable(LumenMarkdownTableCell *table) {
    LumenMarkdownTableCell *own = [[LumenMarkdownTableCell new] autorelease];
    own->indent = table->indent;
    own->scale = table->scale;
    own->links = table->links;
    for (NSArray *row in table->rows) {
        NSMutableArray *cells = [NSMutableArray array];
        for (NSAttributedString *cell in row) [cells addObject:assistantQuietText(cell)];
        [own->rows addObject:cells];
    }
    NSTextAttachment *attachment = [[[NSTextAttachment alloc] initWithFileWrapper:nil] autorelease];
    [attachment setAttachmentCell:own];
    return attachment;
}
static NSAttributedString *assistantQuietText(NSAttributedString *source) {
    NSMutableAttributedString *text = [[source mutableCopy] autorelease];
    NSColor *ink = LMColorInk(), *soft = LMRawColor(LMPaletteCurrent().mutedStrong);
    NSRange run;
    for (NSUInteger i = 0; i < [source length]; i = NSMaxRange(run)) {
        NSDictionary *was = [source attributesAtIndex:i effectiveRange:&run];
        id attached = [[was objectForKey:NSAttachmentAttributeName] attachmentCell];
        if ([[was objectForKey:NSForegroundColorAttributeName] isEqual:ink])
            [text addAttribute:NSForegroundColorAttributeName value:soft range:run];
        if ([attached isKindOfClass:[LumenMarkdownTableCell class]])
            [text addAttribute:NSAttachmentAttributeName value:assistantQuietTable(attached) range:run];
    }
    return text;
}
// Prose keeps to a readable measure, while code, tables and pictures use the whole lane.
static NSAttributedString *assistantMeasuredText(NSAttributedString *source, CGFloat measure) {
    NSMutableAttributedString *text = [[source mutableCopy] autorelease];
    NSRange run;
    for (NSUInteger i = 0; i < [source length]; i = NSMaxRange(run)) {
        NSDictionary *was = [source attributesAtIndex:i effectiveRange:&run];
        NSParagraphStyle *style = [was objectForKey:NSParagraphStyleAttributeName];
        if (!style || [was objectForKey:LumenMDCode] || [was objectForKey:NSAttachmentAttributeName]) continue;
        NSMutableParagraphStyle *fit = [[style mutableCopy] autorelease];
        [fit setTailIndent:measure];
        [text addAttribute:NSParagraphStyleAttributeName value:fit range:run];
    }
    return text;
}

// A piece of a reply that is laid out again only when something about it changed.
@interface AssistantTextCard : AssistantFeedCard {
@public
    NSAttributedString *made;  // by the reader, who makes another when it finds out about a link or a picture in it
    CGFloat laidWidth;
    BOOL laidQuiet;
    NSSize laidSize;
}
- (NSSize)layOut:(NSString *)text width:(CGFloat)width quiet:(BOOL)quiet;
@end
@implementation AssistantTextCard
- (void)dealloc { [made release]; [super dealloc]; }
- (NSSize)layOut:(NSString *)text width:(CGFloat)width quiet:(BOOL)quiet {
    NSAttributedString *now = assistantReplyText(text);  // each time: the reader keeps what is asked for
    if (bodyStorage && made == now && laidWidth == width && laidQuiet == quiet) return laidSize;
    [body autorelease]; body = [text copy];
    [made autorelease]; made = [now retain];
    laidWidth = width;
    laidQuiet = quiet;
    if (![now length]) return laidSize = [self layoutBody:text width:width markdown:NO caption:NO];
    now = assistantMeasuredText(now, assistantProseWidth(width, textScale));
    return laidSize = [self layoutText:quiet ? assistantQuietText(now) : now width:width];
}
@end

// ---------------------------------------------------------------------------------------------------------
// What a window keeps between updates
// ---------------------------------------------------------------------------------------------------------

// What a person opened or closed in one reply. It lasts as long as the reply and the window do.
@interface AssistantWorkLog : NSObject {
@public
    NSString *thread;              // the conversation it belongs to
    NSString *look;                // all that a line depends on besides its own action
    NSMutableDictionary *choices;  // key → open, chosen by hand
    NSMutableDictionary *starts;   // key of a long group that is open → where in it the lines begin
    NSMutableSet *shown;           // keys that are open by themselves
    BOOL live;
}
- (BOOL)isOpen:(NSString *)key byDefault:(BOOL)open following:(BOOL)following;
@end
@implementation AssistantWorkLog
- (id)init {
    if ((self = [super init])) {
        choices = [NSMutableDictionary new];
        starts = [NSMutableDictionary new];
        shown = [NSMutableSet new];
    }
    return self;
}
- (void)dealloc { [thread release]; [look release]; [choices release]; [starts release]; [shown release]; [super dealloc]; }
- (BOOL)isOpen:(NSString *)key byDefault:(BOOL)open following:(BOOL)following {
    NSNumber *chosen = [choices objectForKey:key];
    if (chosen) return [chosen boolValue];
    // Nothing folds under somebody who is reading. Once the turn is over, it is theirs to close.
    if (!open && !following && [shown containsObject:key]) {
        open = YES;
        if (!live) [choices setObject:[NSNumber numberWithBool:YES] forKey:key];
    }
    if (open) [shown addObject:key];
    else [shown removeObject:key];
    return open;
}
@end

@interface AssistantWorkRow : LMDisclosureRow {
@public
    NSString *key, *opens;  // what it is, and what it opens
    NSString *group;        // of the line for earlier actions: the group that they are in
    AssistantWorkLog *log;
    NSDictionary *step;     // the action it says, and the look it said it in
    NSString *look;
}
@end
@implementation AssistantWorkRow
- (void)dealloc { [key release]; [opens release]; [group release]; [log release]; [step release]; [look release]; [super dealloc]; }
// A line that opens nothing says so: it has no chevron, and neither the keyboard nor a press does anything with it.
- (void)setOpens:(NSString *)what {
    [opens autorelease];
    opens = [what copy];
    [self setEnabled:what != nil];
}
// A right click on a line is one on the reply it stands in.
- (NSMenu *)lumenContextMenuForEvent:(NSEvent *)event {
    id feed = [self superview];
    return [feed isKindOfClass:[AssistantFeedView class]] ? [feed lumenContextMenuForEvent:event] : nil;
}
- (NSString *)accessibilityLabel {
    NSString *name = [super accessibilityLabel];
    return opens ? [name stringByAppendingString:expanded ? @", open" : @", closed"] : name;
}
@end

// Words of the conversation that are no control. A pointer goes through them.
@interface AssistantQuietLine : NSTextField
@end
@implementation AssistantQuietLine
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        [self setEditable:NO];
        [self setSelectable:NO];
        [self setBezeled:NO];
        [self setDrawsBackground:NO];
        [[self cell] setWraps:YES];
    }
    return self;
}
- (NSView *)hitTest:(NSPoint)point { return nil; }
@end

// Nothing says that a window which was covered or put away is in sight again, unless it gets the keyboard too. The
// compositor shows two frames of a window in sight one after the other. Out of sight the backend stands in for it, a
// few times a second. So the time between two frames tells, and nothing is drawn for them.
@interface AssistantSight : NSView {
@public
    id target;
    SEL action;  // sent when the window is seen
    NSInteger window;
    int frames;  // still to come
    NSTimeInterval last;
}
@end
@implementation AssistantSight
- (void)look {
    GSDisplayServer *server = GSCurrentServer();
    if (![server respondsToSelector:@selector(lumenRedraw:atFrameOfWindow:)] || ![server lumenRedraw:self atFrameOfWindow:(int)window]) frames = 0;
}
- (void)lookAt:(NSInteger)number {
    window = number;
    frames = 2;
    [self look];
}
// What the backend says to a view at the frame that it asked for.
- (void)setNeedsDisplay:(BOOL)flag {
    if (!flag || !frames) return;
    NSTimeInterval now = LMMotionNow(), since = now - last;
    last = now;
    if (--frames) [self look];
    else if (since < AssistantFrameOutOfSight) [target performSelector:action withObject:nil afterDelay:0];
}
@end

@interface AssistantWork : NSObject {
@public
    NSMutableDictionary *logs, *views, *texts;
    NSMutableDictionary *parents, *before;  // which line opened what, in this layout and in the last one
    NSMutableSet *placed, *replies;
    NSArray *anchors, *selection;  // places to come back to, while the conversation is laid out
    NSString *held;                // the row a person just used
    BOOL reading, following;
    BOOL outOfSight;               // the window
    AssistantSight *sight;
    CGFloat scrolledTo;
    NSString *thread;              // the conversation on show
    NSString *replyKey;            // the reply being laid out
    NSString *newest;              // the group at its end that is still growing, when it is on show
    // The reply at work, and the line that says what is happening now.
    NSArray *steps;
    BOOL waits;                    // for an answer of the person
    NSDictionary *nowStep;
    NSAttributedString *nowWords;
    NSTimeInterval nowSince, turnSince;
    BOOL nowNarrow;
    NSTimer *clock;
}
@end
@implementation AssistantWork
- (id)init {
    if ((self = [super init])) {
        logs = [NSMutableDictionary new];
        views = [NSMutableDictionary new];
        texts = [NSMutableDictionary new];
        parents = [NSMutableDictionary new];
        before = [NSMutableDictionary new];
        placed = [NSMutableSet new];
        replies = [NSMutableSet new];
    }
    return self;
}
- (void)dealloc {
    [clock invalidate];
    [clock release];
    [sight release];
    [thread release];
    [logs release];
    [views release];
    [texts release];
    [parents release];
    [before release];
    [placed release];
    [replies release];
    [replyKey release];
    [newest release];
    [steps release];
    [anchors release];
    [selection release];
    [held release];
    [nowStep release];
    [nowWords release];
    [super dealloc];
}
@end

// ---------------------------------------------------------------------------------------------------------
// One opened action
// ---------------------------------------------------------------------------------------------------------

// Text in a well of its own height. The keyboard reaches it only when there is something to scroll.
@interface AssistantLogText : AssistantDiffView {
@public
    BOOL overflows;
}
@end

// What an action was given and what came of it. The broker is asked when somebody opens it, and once more when an
// action that was opened at work has ended. Nothing else asks, but the person who presses Try Again.
//
// Wells and buttons stay through a new result, found by what they are for, and so do their focus, their selection
// and their place.
@interface AssistantStepDetail : AssistantFlippedView {
@public
    NSString *threadID, *messageID;
    NSDictionary *step, *thread;
    NSDictionary *result;          // the newest that came. What was printed so far stays until the rest is here
    NSString *trouble;             // why there is not more of it
    AssistantFeedCard *words;      // what copying the reply takes from here
    NSMutableDictionary *parts;
    NSMutableSet *wanted;
    NSMutableArray *wells;
    LMLoadingIndicator *busy;
    AssistantQuietLine *busyText;
    AssistantFeedView *feed;       // non-owning, as are the next two
    AssistantWorkRow *row;
    id owner;
    NSInteger request;             // the newest. An older one may be answered after it
    AssistantStepPhase phase;
    BOOL waiting, late, askedAtWork, askedAfter;
    BOOL waitHasRoom, waitIsSaid;  // the line for a wait. One for the rest of what is there takes no room at first
    CGFloat laidWidth, laidScale, laidRoom;
    unsigned stamp;
}
- (CGFloat)showStep:(NSDictionary *)info phase:(AssistantStepPhase)now thread:(NSDictionary *)t message:(NSString *)mid
              width:(CGFloat)width scale:(CGFloat)scale room:(CGFloat)room;
- (BOOL)takeReply:(NSDictionary *)reply;
- (void)stopWaiting;
- (void)ask;
- (void)layOut;
@end
@interface NSObject (AssistantStepDetailOwner)
- (void)detailChanged:(AssistantStepDetail *)detail;
- (void)detailIsRead:(AssistantStepDetail *)detail;
@end
@implementation AssistantLogText
// The keyboard, or a press, in an output is reading as much as opening it was.
- (void)isRead {
    id detail = [[self enclosingScrollView] superview];
    if ([detail isKindOfClass:[AssistantStepDetail class]]) [((AssistantStepDetail *)detail)->owner detailIsRead:detail];
}
- (BOOL)canBecomeKeyView { return overflows && ![self isHiddenOrHasHiddenAncestor]; }
- (BOOL)becomeFirstResponder {
    BOOL done = [super becomeFirstResponder];
    [[[self enclosingScrollView] superview] setNeedsDisplay:YES];
    [self isRead];
    return done;
}
- (BOOL)resignFirstResponder {
    BOOL done = [super resignFirstResponder];
    [[[self enclosingScrollView] superview] setNeedsDisplay:YES];
    return done;
}
- (void)scrollBy:(CGFloat)distance {
    NSScrollView *scroll = [self enclosingScrollView];
    NSPoint to = [[scroll contentView] bounds].origin;
    to.y = MAX(0, MIN(to.y + distance, NSHeight([self frame]) - [scroll contentSize].height));
    [[scroll contentView] scrollToPoint:to];
    [scroll reflectScrolledClipView:[scroll contentView]];
}
- (void)insertTab:(id)sender { [[self window] selectNextKeyView:self]; }
- (void)insertBacktab:(id)sender { [[self window] selectPreviousKeyView:self]; }
- (void)keyDown:(NSEvent *)event {
    NSString *typed = [event charactersIgnoringModifiers];
    unichar key = [typed length] ? [typed characterAtIndex:0] : 0;
    BOOL chosen = ([event modifierFlags] & (NSShiftKeyMask | NSControlKeyMask | NSCommandKeyMask | NSAlternateKeyMask)) != 0;
    CGFloat page = [[self enclosingScrollView] contentSize].height, line = [[self font] defaultLineHeightForFont];
    if (key == NSUpArrowFunctionKey && !chosen) [self scrollBy:-2 * line];
    else if (key == NSDownArrowFunctionKey && !chosen) [self scrollBy:2 * line];
    else if (key == NSPageUpFunctionKey) [self scrollBy:-page * 0.88];
    else if (key == NSPageDownFunctionKey) [self scrollBy:page * 0.88];
    else if (key == NSHomeFunctionKey) [self scrollBy:-NSHeight([self frame])];
    else if (key == NSEndFunctionKey) [self scrollBy:NSHeight([self frame])];
    else [super keyDown:event];
}
@end

// At either end of its text the wheel goes on to the conversation, so a long output never holds a reader up.
@interface AssistantLogWell : NSScrollView
@end
@implementation AssistantLogWell
- (void)scrollWheel:(NSEvent *)event {
    CGFloat up = [event deltaY];
    if ([event respondsToSelector:@selector(lumenIsMouseWheel)])
        up = [event lumenIsMouseWheel] ? [event lumenDetentsY] : [event lumenSurfaceDeltaY];
    NSRect seen = [[self contentView] documentVisibleRect];
    BOOL ends = up > 0 ? NSMinY(seen) <= 0 : up < 0 && NSMaxY(seen) >= NSHeight([[self documentView] frame]);
    if (!ends) [super scrollWheel:event];
    else if (![event respondsToSelector:@selector(lumenIsMomentum)] || ![event lumenIsMomentum])
        [[self nextResponder] scrollWheel:event];
}
@end

static NSInteger assistantViewOrder(id a, id b, void *context) {
    BOOL over = [a isKindOfClass:[AssistantLinkNote class]];  // where a link leads is said over everything
    if (over != [b isKindOfClass:[AssistantLinkNote class]]) return over ? NSOrderedDescending : NSOrderedAscending;
    NSRect one = [a frame], other = [b frame];
    if (NSMinY(one) != NSMinY(other)) return NSMinY(one) < NSMinY(other) ? NSOrderedAscending : NSOrderedDescending;
    return NSMinX(one) < NSMinX(other) ? NSOrderedAscending : NSMinX(one) > NSMinX(other) ? NSOrderedDescending : NSOrderedSame;
}
// Assistive technology and Tab read a view's parts in the order they have in it.
static void assistantSortViews(NSView *view) {
    NSArray *views = [view subviews];
    for (NSUInteger i = 1; i < [views count]; i++)
        if (assistantViewOrder([views objectAtIndex:i - 1], [views objectAtIndex:i], NULL) == NSOrderedDescending) {
            [view sortSubviewsUsingFunction:assistantViewOrder context:NULL];
            return;
        }
}
@implementation AssistantStepDetail
- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        [self setAutoresizesSubviews:NO];
        parts = [NSMutableDictionary new];
        wanted = [NSMutableSet new];
        wells = [NSMutableArray new];
        words = [AssistantFeedCard new];
        words->selectableBody = YES;
    }
    return self;
}
- (void)dealloc {
    [busy setWorkingDelayed:NO];
    [threadID release];
    [messageID release];
    [step release];
    [thread release];
    [result release];
    [trouble release];
    [words release];
    [parts release];
    [wanted release];
    [wells release];
    [super dealloc];
}
// Beside its parts it is a piece of the conversation: a drag selects there, and a right click finds the reply.
- (NSView *)hitTest:(NSPoint)point {
    NSView *hit = [super hitTest:point];
    return hit == self ? nil : hit;
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    NSRange chosen = feed ? NSIntersectionRange(feed->selRange, words->transcriptRange) : NSMakeRange(0, 0);
    BOOL whole = words->transcriptRange.length && chosen.length == words->transcriptRange.length;
    NSBezierPath *box = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect([self bounds], 0.5, 0.5)
                                                        xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [LMRawColor(whole ? p.accentSoft : p.surfaceAltBg) setFill];
    [box fill];
    [LMRawColor(whole ? p.accentBorder : p.border) setStroke];
    [box setLineWidth:LMStrokeRule];
    [box stroke];
    for (NSScrollView *well in wells) {
        BOOL focus = [[self window] isKeyWindow] && [[self window] firstResponder] == [well documentView];
        NSRect r = NSInsetRect([well frame], focus ? -1 : -0.5, focus ? -1 : -0.5);
        NSBezierPath *edge = [NSBezierPath bezierPathWithRoundedRect:r xRadius:LMRadiusSelection yRadius:LMRadiusSelection];
        [LMRawColor(p.canvas) setFill];
        [edge fill];
        [LMRawColor(focus ? p.accentText : p.border) setStroke];
        [edge setLineWidth:focus ? LMStrokeFocus : LMStrokeRule];
        [edge stroke];
    }
}

- (id)part:(NSString *)role class:(Class)kind {
    NSView *view = [parts objectForKey:role];
    if (!view) {
        view = [[[kind alloc] initWithFrame:NSZeroRect] autorelease];
        [parts setObject:view forKey:role];
        [self addSubview:view];
    }
    [wanted addObject:role];
    return view;
}
- (AssistantQuietLine *)addLabel:(NSString *)text font:(NSFont *)font hex:(unsigned)hex frame:(NSRect)frame {
    AssistantQuietLine *label = [[[AssistantQuietLine alloc] initWithFrame:frame] autorelease];
    [label setFont:font];
    [label setTextColor:LMRawColor(hex)];
    [label setStringValue:text];
    [self addSubview:label];
    return label;
}
// Each says one thing and is there once. The role names the button, and begins with what it does.
- (AssistantPayloadButton *)addButton:(NSString *)label role:(NSString *)role spoken:(NSString *)spoken text:(NSString *)text {
    AssistantPayloadButton *b = [self part:role class:[AssistantPayloadButton class]];
    BOOL copies = [role hasPrefix:@"copy"];
    [b->payload autorelease];
    b->payload = [[NSDictionary alloc] initWithObjectsAndKeys:role, @"role", text ?: @"", @"text", nil];
    [b setTarget:self];
    [b setAction:@selector(pressed:)];
    [b setFont:LMFont(LMTypeActionSize * laidScale, NO)];
    if (copies) [b setIcon:LMIconCopy];
    else [b setOutlined:YES];
    [b configure:spoken label:label selected:NO palette:LMPaletteCurrent()];
    [b setEnabled:[text length] > 0];
    return b;
}
- (void)pressed:(AssistantPayloadButton *)sender {
    NSString *text = dictStr(sender->payload, @"text"), *role = dictStr(sender->payload, @"role");
    if ([role isEqual:@"again"]) {
        [self ask];
        waitHasRoom = YES;  // that of what it takes the place of
        [self layOut];
        [owner detailChanged:self];
        return;
    }
    if ([role hasPrefix:@"copy"]) {
        LMCopyPlainText(text, sender, [sender bounds]);
        [sender pulseSymbol];
        return;
    }
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:@"open_outcome", @"op",
        threadID, @"thread_id", [NSDictionary dictionaryWithObjectsAndKeys:@"open_editor", @"action", @"Editor", @"app",
            text, @"path", [NSString stringWithFormat:@"Open %@ in Editor", [text lastPathComponent]], @"label", nil], @"outcome", nil]];
}

- (CGFloat)rowHeight { return MAX(LMSizeTarget, ceil(LMTypeActionHeight * laidScale) + LMSpace3); }
// A heading with its buttons at the far edge.
- (CGFloat)addHeading:(NSString *)title code:(BOOL)code buttons:(NSArray *)side at:(CGFloat)y {
    LMPalette p = LMPaletteCurrent();
    BOOL rtl = LMViewIsRTL(self);
    CGFloat right = laidWidth - LMSpace3, height = [self rowHeight];
    for (LMBarButton *b in [side reverseObjectEnumerator]) {
        CGFloat w = ceil([b fittingSize].width);
        right -= w;
        [b setFrame:LMLogicalRect([self bounds], NSMakeRect(right, y, w, height), rtl)];
        right -= LMSpace1;
    }
    NSFont *font = code ? LMCodeFont(LMTypeCaptionSize * laidScale, NO) : LMFont(LMTypeCaptionSize * laidScale, YES);
    CGFloat room = MAX(20, right - LMSpace3 - LMSpace1), line = ceil([font defaultLineHeightForFont]) + 2;
    NSDictionary *attributes = [NSDictionary dictionaryWithObject:font forKey:NSFontAttributeName];
    NSAttributedString *whole = [[[NSAttributedString alloc] initWithString:title attributes:attributes] autorelease];
    AssistantQuietLine *label = [self addLabel:[lmRowTextCut(whole, room - 4, YES) string] font:font hex:p.ink
        frame:LMLogicalRect([self bounds], NSMakeRect(LMSpace3, y + floor((height - line) / 2), room, line), rtl)];
    [label setToolTip:title];
    return y + height;
}
- (CGFloat)addSentence:(NSString *)text at:(CGFloat)y {
    NSFont *font = LMFont(LMTypeCaptionSize * laidScale, NO);
    CGFloat inner = laidWidth - 2 * LMSpace3, h = LMTextHeight(text, font, inner) + LMSpace1;
    [self addLabel:text font:font hex:LMPaletteCurrent().mutedStrong frame:NSMakeRect(LMSpace3, y, inner, h)];
    return y + h + LMSpace1;
}
- (CGFloat)addWell:(NSAttributedString *)text role:(NSString *)role spoken:(NSString *)spoken rows:(CGFloat)rows toEnd:(BOOL)end at:(CGFloat)y {
    CGFloat inner = laidWidth - 2 * LMSpace3, most = MIN(LMSizeRow * rows * laidScale, laidRoom);
    AssistantLogWell *well = [self part:role class:[AssistantLogWell class]];
    AssistantLogText *view = [well documentView];
    BOOL first = !view;
    LMTextAnchor read = {0};
    if (!first) LMTextCapture(view, &read);
    if (first) {
        view = [[[AssistantLogText alloc] initWithFrame:NSMakeRect(0, 0, inner, 20)] autorelease];
        [view setEditable:NO];
        [view setDrawsBackground:NO];
        [view setVerticallyResizable:NO];
        [view setHorizontallyResizable:NO];
        [view setTextContainerInset:NSMakeSize(LMSpace2, LMSpace2)];
        [[view textContainer] setLineFragmentPadding:0];
        [well setBorderType:NSNoBorder];
        [well setDrawsBackground:NO];
        [well setHasHorizontalScroller:NO];
        [well setDocumentView:view];
    }
    [view->spoken autorelease];
    view->spoken = [spoken copy];
    if (![[view textStorage] isEqualToAttributedString:text]) {
        NSRange chosen = [view selectedRange];
        [[view textStorage] setAttributedString:text];
        chosen.location = MIN(chosen.location, [text length]);
        chosen.length = MIN(chosen.length, [text length] - chosen.location);
        if (!first) [view setSelectedRange:chosen];
    }
    [well setHasVerticalScroller:NO];
    [well setFrame:NSMakeRect(LMSpace3, y, inner, most)];
    CGFloat width = inner, height = 0;
    for (int pass = 0; pass < 2; pass++) {
        [view setFrameSize:NSMakeSize(width, 20)];
        [[view textContainer] setContainerSize:NSMakeSize(MAX(40, width - 2 * LMSpace2), 1e7)];
        (void)[[view layoutManager] glyphRangeForTextContainer:[view textContainer]];
        height = ceil(NSHeight([[view layoutManager] usedRectForTextContainer:[view textContainer]])) + 2 * LMSpace2;
        view->overflows = height > most;
        if (!view->overflows || pass) break;
        [well setHasVerticalScroller:YES];
        width = [well contentSize].width;
    }
    [view setFrame:NSMakeRect(0, 0, width, height)];
    [well setFrameSize:NSMakeSize(inner, MIN(height, most))];
    [wells addObject:well];
    if (first && end) [view scrollBy:height];
    else LMTextRestore(view, &read);
    return y + NSHeight([well frame]) + LMSpace2;
}
- (NSAttributedString *)code:(NSString *)text {
    NSMutableParagraphStyle *style = [[NSMutableParagraphStyle new] autorelease];
    [style setLineBreakMode:NSLineBreakByCharWrapping];
    return [[[NSAttributedString alloc] initWithString:text attributes:[NSDictionary dictionaryWithObjectsAndKeys:
        LMCodeFont(LMTypeCaptionSize * laidScale, NO), NSFontAttributeName, style, NSParagraphStyleAttributeName,
        LMRawColor(LMPaletteCurrent().ink), NSForegroundColorAttributeName, nil]] autorelease];
}

- (void)layOut {
    for (NSView *view in [[[self subviews] copy] autorelease])
        if ([view isKindOfClass:[AssistantQuietLine class]] && view != busyText) [view removeFromSuperview];
    [wanted removeAllObjects];
    [wells removeAllObjects];
    [self setFrameSize:NSMakeSize(laidWidth, NSHeight([self frame]))];

    NSString *tool = dictStr(step, @"tool"), *title = assistantOneLine(dictStr(step, @"title")), *note = dictStr(step, @"note");
    BOOL ok = result != nil, failed = assistantStepFailed(step);
    BOOL reads = [tool isEqual:@"read"], edits = [tool isEqual:@"edit"], runs = [tool isEqual:@"command"];
    NSString *input = dictStr(result, @"input"), *path = dictStr(result, @"path");
    NSString *output = assistantPlainOutput(dictStr(result, @"output")), *diff = dictStr(result, @"diff");
    if (![input length]) input = dictStr(step, @"title");
    NSMutableString *copied = [NSMutableString string];
    CGFloat y = LMSpace2;
    if ([note length] && ![note isEqual:title]) y = [self addSentence:note at:y];

    if (reads || edits) {
        NSString *name = assistantShortPath([path length] ? path : title, thread);
        NSString *file = [assistantFileInTitle(name) lastPathComponent];
        NSMutableArray *side = [NSMutableArray arrayWithObject:[self addButton:laidWidth < 420 * laidScale ? @"Open" : @"Open in Editor"
            role:@"open" spoken:[NSString stringWithFormat:@"Open %@ in Editor", [file length] ? file : @"this file"] text:path]];
        if ([diff length]) [side insertObject:[self addButton:@"Copy" role:@"copy diff" spoken:@"Copy changes" text:diff] atIndex:0];
        y = [self addHeading:[name length] ? name : @"File" code:[name length] > 0 buttons:side at:y] + LMSpace1;
        [copied appendString:[name length] ? [NSString stringWithFormat:@"%@ %@", edits ? @"Edited" : @"Read", name] : assistantStepTitle(step, thread)];
        NSAttributedString *text = [diff length] ? assistantDiffText(diff, laidScale) : nil;
        if ([text length]) {
            y = [self addWell:text role:@"diff" spoken:[@"Changes in " stringByAppendingString:name]
                rows:9 toEnd:NO at:y];
            [copied appendFormat:@"\n%@", diff];
            if (dictInt(result, @"omitted") > 0) {  // a cut output says so itself
                NSString *cut = @"The rest of these changes was too long to keep.";
                y = [self addSentence:cut at:y];
                [copied appendFormat:@"\n%@", cut];
            }
        } else if (failed && [output length]) {
            y = [self addWell:[self code:output] role:@"output" spoken:@"What went wrong" rows:4 toEnd:NO at:y];
            [copied appendFormat:@"\n%@", output];
        } else if (ok && edits) y = [self addSentence:@"The changes themselves were not kept." at:y];
    } else {
        NSString *asked = runs ? @"Command" : @"Request", *came = runs ? @"Output" : @"Result";
        [copied appendString:!runs || ![input length] ? ([input length] ? input : assistantStepTitle(step, thread)) : [@"$ " stringByAppendingString:input]];
        if ([input length]) {  // the name of a tool is no command to copy
            y = [self addHeading:asked code:NO buttons:[NSArray arrayWithObject:[self addButton:@"Copy" role:@"copy input"
                spoken:runs ? @"Copy command" : @"Copy request" text:input]] at:y];
            y = [self addWell:[self code:input] role:@"input" spoken:asked rows:3 toEnd:NO at:y];
        }
        if ([output length]) {
            NSInteger code = dictInt(step, @"exit");
            y = [self addHeading:runs && code ? [came stringByAppendingFormat:@" · exit code %ld", (long)code] : came code:NO
                buttons:[NSArray arrayWithObject:[self addButton:@"Copy" role:@"copy output"
                    spoken:runs ? @"Copy output" : @"Copy result" text:output]] at:y];
            // What went wrong is at the end of a command that failed.
            y = [self addWell:[self code:output] role:@"output" spoken:came rows:7 toEnd:failed at:y];
            [copied appendFormat:@"\n%@", output];
        } else if (ok) y = [self addSentence:phase == AssistantStepAtWork ? @"No output yet." : runs ? @"It printed nothing." : @"It returned nothing." at:y];
    }

    // Why there is not more, or that it is on its way. What was there while it ran stays above that.
    if (waiting && waitHasRoom) {
        CGFloat line = ceil(LMTypeCaptionHeight * laidScale);
        if (!busy) {
            busy = [[[LMLoadingIndicator alloc] initWithFrame:NSMakeRect(0, 0, LMSizeLoading, LMSizeLoading)] autorelease];
            [busy setLabel:@"Getting the details"];
            [busy setWorking:NO];
            [busy setActive:NO];
            [self addSubview:busy];
            busyText = [self addLabel:@"Getting the details…" font:LMFont(LMTypeCaptionSize, NO) hex:0 frame:NSZeroRect];
            if (waitIsSaid) {
                [busy setActive:YES];
                [busy setWorking:YES];
            } else [busy setWorkingDelayed:YES];
        }
        [busyText setHidden:!waitIsSaid];
        [busyText setFont:LMFont(LMTypeCaptionSize * laidScale, NO)];
        [busyText setTextColor:LMRawColor(LMPaletteCurrent().mutedStrong)];
        [busy setFrameOrigin:NSMakePoint(LMSpace3, y)];
        [busyText setFrame:NSMakeRect(LMSpace3 + LMSizeLoading + LMSpace2, y + 1, laidWidth - 2 * LMSpace3 - LMSizeLoading - LMSpace2, line + 2)];
        y += MAX(LMSizeLoading, line) + LMSpace2;
    } else {
        [busy setWorkingDelayed:NO];
        [busy removeFromSuperview];
        [busyText removeFromSuperview];
        busy = nil;
        busyText = nil;
        NSString *why = late ? @"The details did not arrive." : trouble;
        if ([why length]) y = [self addSentence:result ? [@"This is what there was while it ran. " stringByAppendingString:why] : why at:y];
        if ([why length]) {
            AssistantPayloadButton *again = [self addButton:@"Try Again" role:@"again" spoken:@"Try Again" text:@"again"];
            CGFloat w = ceil([again fittingSize].width);
            [again setFrame:LMLogicalRect([self bounds], NSMakeRect(LMSpace3, y, w, [self rowHeight]), LMViewIsRTL(self))];
            y += [self rowHeight] + LMSpace1;
        }
    }
    [self setFrameSize:NSMakeSize(laidWidth, y + LMSpace1)];
    [words->bodyStorage autorelease];
    words->bodyStorage = [[NSTextStorage alloc] initWithString:copied];

    id focus = [[self window] firstResponder];
    for (NSString *role in [parts allKeys]) {
        if ([wanted containsObject:role]) continue;
        NSView *view = [parts objectForKey:role];
        // What held the keyboard is not there any more. The line that opened all this is.
        if ([focus isKindOfClass:[NSView class]] && [focus isDescendantOf:view]) [[self window] makeFirstResponder:row];
        [view removeFromSuperview];
        [parts removeObjectForKey:role];
    }
    assistantSortViews(self);
    [self setNeedsDisplay:YES];
}
- (void)sayBusy {
    waitIsSaid = YES;
    [busyText setHidden:NO];
    if (!waitHasRoom) {
        waitHasRoom = YES;
        [self layOut];
        [owner detailChanged:self];
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:LMAccessibilityCollectionChangedNotification object:self];
}
- (void)viewWillMoveToWindow:(NSWindow *)next {
    if (!next) [self stopWaiting];
    [super viewWillMoveToWindow:next];
}
- (void)stopWaiting { [NSObject cancelPreviousPerformRequestsWithTarget:self]; }

- (void)ask {
    static NSInteger last;
    if (phase == AssistantStepAtWork || phase == AssistantStepWaits) askedAtWork = YES;
    else askedAfter = YES;
    if (!waiting) {
        waitIsSaid = NO;
        waitHasRoom = !result;
        [self performSelector:@selector(sayBusy) withObject:nil afterDelay:LMTimeActivityDelay / 1000.0];
    }
    waiting = YES;
    late = NO;
    [trouble autorelease];
    trouble = nil;
    request = ++last;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(waitedEnough) object:nil];
    [self performSelector:@selector(waitedEnough) withObject:nil afterDelay:AssistantPatience];
    [[AssistantBrokerClient shared] sendOp:[NSDictionary dictionaryWithObjectsAndKeys:@"get_step_detail", @"op",
        threadID, @"thread_id", messageID, @"message_id", dictStr(step, @"id"), @"step_id",
        [NSNumber numberWithInteger:request], @"request", nil]];
}
- (void)waitedEnough {
    waiting = NO;
    late = YES;
    [self layOut];
    [owner detailChanged:self];
}
- (CGFloat)showStep:(NSDictionary *)info phase:(AssistantStepPhase)now thread:(NSDictionary *)t message:(NSString *)mid
              width:(CGFloat)width scale:(CGFloat)scale room:(CGFloat)room {
    [thread autorelease]; thread = [t retain];
    BOOL same = step && [step isEqual:info] && phase == now && laidWidth == width && laidScale == scale && laidRoom == room &&
        stamp == assistantInkStamp();
    if (same) return NSHeight([self frame]);
    if (!threadID) { threadID = [dictStr(t, @"id") copy]; messageID = [mid copy]; }
    [step autorelease]; step = [info retain];
    phase = now;
    BOOL works = now == AssistantStepAtWork || now == AssistantStepWaits;
    if (!askedAfter && !(works && askedAtWork)) [self ask];
    laidWidth = width;
    laidScale = scale;
    laidRoom = room;
    stamp = assistantInkStamp();
    [self layOut];
    return NSHeight([self frame]);
}
// An answer to an older request says less than the newest will. A broker that does not number its answers gives
// them in the order it was asked.
- (BOOL)takeReply:(NSDictionary *)reply {
    NSInteger number = dictInt(reply, @"request");
    if (!request || (number && number != request)) return NO;
    [self stopWaiting];
    waiting = late = NO;
    NSDictionary *news = dictSub(reply, @"result");
    [trouble autorelease];
    trouble = nil;
    if (dictBool(news, @"ok")) {
        [result autorelease];
        result = [news retain];
    } else {
        NSString *why = dictStr(news, @"error");
        trouble = [([why length] ? why : @"The details of this action are no longer kept.") copy];
    }
    [self layOut];
    return YES;
}
@end

// ---------------------------------------------------------------------------------------------------------
// The conversation
// ---------------------------------------------------------------------------------------------------------

@interface AssistantWindowController (WorkLog)
- (AssistantWork *)work;
- (void)beginWork;
- (void)endWork;
- (void)leaveWork;
- (void)takeBackReply;
- (void)keepPlace;
- (CGFloat)placeReply:(NSDictionary *)m number:(NSUInteger)number of:(NSUInteger)count thread:(NSDictionary *)t lane:(NSRect)lane;
- (CGFloat)placeNowLine:(NSDictionary *)t lane:(NSRect)lane;
- (BOOL)stepDetailReply:(NSDictionary *)reply;
- (void)refreshNowLine;
- (void)forgetReplyText;
- (NSAttributedString *)lines:(NSInteger)added removed:(NSInteger)removed;
- (void)revealOpened:(NSString *)key;
- (void)detailChanged:(AssistantStepDetail *)detail reveal:(NSString *)key;
@end

static NSString *assistantReplyKey(NSString *thread, NSString *message) {
    return [NSString stringWithFormat:@"%@/%@", thread, message];
}

static NSInteger assistantPlaceOrder(id a, id b, void *context) {
    return [[a objectAtIndex:1] compare:[b objectAtIndex:1]];
}

@implementation AssistantWindowController (WorkLog)
- (AssistantWork *)work {
    if (!work) {
        work = [AssistantWork new];
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        for (NSString *name in [NSArray arrayWithObjects:AssistantLeftScreens, NSWindowDidMiniaturizeNotification,
                NSWindowDidDeminiaturizeNotification, NSWindowDidBecomeKeyNotification, nil])
            [center addObserver:self selector:@selector(sightChanged:) name:name object:window];
        [center addObserver:self selector:@selector(sightChanged:) name:AssistantKeyboardMoved object:nil];
    }
    return work;
}
// Whoever changes how a reply's text is made calls this, and then builds the conversation again.
- (void)forgetReplyText { [work->texts removeAllObjects]; }

// --- Keeping a reader's place ---

// Where a character of the conversation is: its card, and how far into it.
- (NSArray *)placeOfCharacter:(NSUInteger)index {
    for (AssistantFeedCard *card in feedDoc->cards)
        if (card->key && card->transcriptRange.length && index >= card->transcriptRange.location && index <= NSMaxRange(card->transcriptRange))
            return [NSArray arrayWithObjects:card->key, [NSNumber numberWithUnsignedInteger:index - card->transcriptRange.location], nil];
    return nil;
}
- (NSUInteger)characterAtPlace:(NSArray *)place {
    for (AssistantFeedCard *card in feedDoc->cards)
        if ([place count] && [card->key isEqual:[place objectAtIndex:0]] && card->transcriptRange.length)
            return card->transcriptRange.location + MIN([[place objectAtIndex:1] unsignedIntegerValue], card->transcriptRange.length);
    return NSNotFound;
}
- (NSRect)frameForKey:(NSString *)key {
    NSView *view = [work->placed containsObject:key] ? [work->views objectForKey:key] : nil;
    if (view) return [view frame];
    for (AssistantFeedCard *card in feedDoc->cards) if ([card->key isEqual:key]) return card->frame;
    return NSZeroRect;
}
- (void)beginWork {
    NSString *thread = dictStr([self currentThread], @"id");
    BOOL another = ![self work]->thread || ![work->thread isEqual:thread];
    if (another) {  // nobody has read in it yet, wherever they were in the last one
        [work->thread release]; work->thread = [thread copy];
        stickToBottom = YES;
    }
    if (stickToBottom) work->reading = NO;
    work->following = stickToBottom && (another || (!feedDoc->trackingSelection && !feedDoc->selRange.length));
    if (!work->anchors) {  // a layout that starts over keeps the first one's places
        NSRect seen = [[feedScroll contentView] documentVisibleRect];
        NSMutableArray *places = [NSMutableArray array];
        NSRect held = work->held ? [self frameForKey:work->held] : NSZeroRect;
        if (!NSIsEmptyRect(held))
            [places addObject:[NSArray arrayWithObjects:work->held, [NSNumber numberWithDouble:NSMinY(held) - NSMinY(seen)], nil]];
        else {
            for (AssistantFeedCard *card in feedDoc->cards)
                if (card->key && NSMaxY(card->frame) > NSMinY(seen) && NSMinY(card->frame) < NSMaxY(seen))
                    [places addObject:[NSArray arrayWithObjects:card->key, [NSNumber numberWithDouble:NSMinY(card->frame) - NSMinY(seen)], nil]];
            for (NSString *key in work->placed) {
                NSView *view = [work->views objectForKey:key];
                if (!view) continue;  // text, which is one of the cards above
                NSRect r = [view frame];
                if (NSMaxY(r) > NSMinY(seen) && NSMinY(r) < NSMaxY(seen))
                    [places addObject:[NSArray arrayWithObjects:key, [NSNumber numberWithDouble:NSMinY(r) - NSMinY(seen)], nil]];
            }
            [places sortUsingFunction:assistantPlaceOrder context:NULL];
        }
        work->anchors = [places copy];
        if (feedDoc->selRange.length || feedDoc->trackingSelection) {
            NSMutableArray *marks = [NSMutableArray array];
            NSUInteger at[] = {feedDoc->selRange.location, NSMaxRange(feedDoc->selRange),
                               feedDoc->anchorRange.location, NSMaxRange(feedDoc->anchorRange)};
            for (int i = 0; i < 4; i++) {
                NSArray *place = [self placeOfCharacter:at[i]];
                if (place) [marks addObject:place];
            }
            if ([marks count] == 4) work->selection = [marks copy];
        }
    }
    [work->placed removeAllObjects];
    [work->replies removeAllObjects];
    // Where the keyboard goes when a line is gone is known only from the layout that still had it.
    NSMutableDictionary *last = work->before;
    work->before = work->parents;
    work->parents = last;
    [work->parents removeAllObjects];
    [work->steps release]; work->steps = nil;
    [work->nowStep release]; work->nowStep = nil;
    [work->newest release]; work->newest = nil;
}
// What a person opened is kept for as long as there is a reply to open it in.
- (void)forgetGoneReplies {
    NSString *shown = dictStr([self currentThread], @"id");
    NSMutableSet *threads = nil;
    for (NSString *reply in [work->logs allKeys]) {
        if ([work->replies containsObject:reply]) continue;
        NSString *thread = ((AssistantWorkLog *)[work->logs objectForKey:reply])->thread;
        if (!threads) {
            threads = [NSMutableSet set];
            for (NSDictionary *t in dictArr([AssistantBrokerClient shared]->state, @"threads")) [threads addObject:dictStr(t, @"id")];
        }
        if ([thread isEqual:shown] || ![threads containsObject:thread]) [work->logs removeObjectForKey:reply];
    }
}
- (BOOL)takesKeyboard:(NSString *)key {
    return [work->placed containsObject:key] && [[work->views objectForKey:key] acceptsFirstResponder];
}
// The keyboard was in a line that is gone, or that does nothing any more. The nearest line that opened it and still
// does something gets it.
- (void)handOnKeyboardFrom:(NSString *)key {
    do key = [work->parents objectForKey:key] ?: [work->before objectForKey:key];
    while (key && ![self takesKeyboard:key]);
    [window makeFirstResponder:key ? [work->views objectForKey:key] : (id)composerText];
}
// Views nothing asked for are gone: their group was closed, or their conversation is not on show.
- (void)endWork {
    id focus = [window firstResponder];
    for (NSString *key in [work->views allKeys]) {
        NSView *view = [work->views objectForKey:key];
        BOOL here = [work->placed containsObject:key];
        if (here ? focus == view && ![view acceptsFirstResponder] : [focus isKindOfClass:[NSView class]] && [focus isDescendantOf:view])
            [self handOnKeyboardFrom:key];
        if (here) continue;
        [view removeFromSuperview];
        [work->views removeObjectForKey:key];
    }
    AssistantLinkView *link = [feedDoc->reading focused];
    for (NSString *key in [work->texts allKeys]) {
        if ([work->placed containsObject:key]) continue;
        AssistantTextCard *card = [work->texts objectForKey:key];
        if (link && NSIntersectsRect([link firstRect], card->bodyRect)) [self handOnKeyboardFrom:key];
        [work->texts removeObjectForKey:key];
    }
    [self forgetGoneReplies];
}
// A reply that could not be shown leaves none of its lines behind.
- (void)takeBackReply {
    NSString *prefix = [work->replyKey stringByAppendingString:@"#"];
    if (!prefix) return;
    for (NSString *key in [work->placed allObjects]) if ([key hasPrefix:prefix]) [work->placed removeObject:key];
}
// The window closes. Nothing may come back for it, or keep it until then.
- (void)leaveWork {
    [work->clock invalidate];
    [work->clock release]; work->clock = nil;
    [work->nowWords release]; work->nowWords = nil;
    if (work->sight) {
        work->sight->frames = 0;
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(isSeen) object:nil];
    }
    for (id view in [work->views allValues]) if ([view isKindOfClass:[AssistantStepDetail class]]) [view stopWaiting];
}
- (void)keepPlace {
    if (work->selection) {
        NSUInteger at[4];
        BOOL whole = YES;
        for (int i = 0; i < 4; i++) whole = (at[i] = [self characterAtPlace:[work->selection objectAtIndex:i]]) != NSNotFound && whole;
        if (whole) {
            [feedDoc setSelectionRange:NSMakeRange(at[0], at[1] - at[0])];
            feedDoc->anchorRange = NSMakeRange(at[2], at[3] - at[2]);
        } else [feedDoc clearSelection];
    }
    assistantSortViews(feedDoc);  // the reader has put its links in their places
    [[NSNotificationCenter defaultCenter] postNotificationName:LMAccessibilityCollectionChangedNotification object:feedDoc];
    NSClipView *clip = [feedScroll contentView];
    if (!readingZoomAnchor && !stickToBottom) for (NSArray *place in work->anchors) {
        NSRect now = [self frameForKey:[place objectAtIndex:0]];
        if (NSIsEmptyRect(now)) continue;
        CGFloat most = MAX(0, NSHeight([feedDoc frame]) - NSHeight([clip bounds]));
        CGFloat to = MAX(0, MIN(NSMinY(now) - [[place objectAtIndex:1] doubleValue], most));
        if (fabs(to - NSMinY([clip bounds])) > 0.01) {
            [clip scrollToPoint:NSMakePoint(0, to)];
            [feedScroll reflectScrolledClipView:clip];
        }
        break;
    }
    [work->anchors release]; work->anchors = nil;
    [work->selection release]; work->selection = nil;
}

// --- The pieces of a reply ---

- (id)viewForKey:(NSString *)key class:(Class)kind parent:(NSString *)parent {
    NSView *view = [work->views objectForKey:key];
    if (!view) {
        view = [[[kind alloc] initWithFrame:NSZeroRect] autorelease];
        [work->views setObject:view forKey:key];
        [feedDoc addSubview:view];
    }
    [work->placed addObject:key];
    if (parent) [work->parents setObject:parent forKey:key];
    return view;
}
static void assistantPutView(NSView *view, NSRect frame) {
    if (!NSEqualRects([view frame], frame)) [view setFrame:frame];
}

- (CGFloat)placeText:(NSString *)text key:(NSString *)key quiet:(BOOL)quiet lane:(NSRect)lane {
    AssistantTextCard *card = [work->texts objectForKey:key];
    if (!card) {
        card = [[AssistantTextCard new] autorelease];
        card->key = [key copy];
        card->messageID = [key copy];  // its links are found again by that
        card->selectableBody = YES;
        [work->texts setObject:card forKey:key];
    }
    [work->placed addObject:key];
    card->textScale = [feedDoc readingScale];
    card->ruleAbove = 0;
    NSSize size = [card layOut:text width:NSWidth(lane) quiet:quiet];
    CGFloat top = card->bodyTopCodePad, height = MAX(18.0, size.height);
    card->bodyRect = NSMakeRect(NSMinX(lane), NSMinY(lane) + top, NSWidth(lane), height);
    card->frame = NSMakeRect(NSMinX(lane), NSMinY(lane), NSWidth(lane), top + height + card->bodyBottomCodePad);
    [feedDoc->cards addObject:card];
    return NSMaxY(card->frame);
}

- (NSAttributedString *)words:(NSString *)text size:(CGFloat)size code:(BOOL)code hex:(unsigned)hex {
    CGFloat scale = [feedDoc readingScale];
    return [[[NSAttributedString alloc] initWithString:text attributes:[NSDictionary dictionaryWithObjectsAndKeys:
        code ? LMCodeFont(size * scale, NO) : LMFont(size * scale, NO), NSFontAttributeName,
        LMRawColor(hex), NSForegroundColorAttributeName, nil]] autorelease];
}
- (AssistantWorkRow *)rowForKey:(NSString *)key log:(AssistantWorkLog *)log parent:(NSString *)parent {
    AssistantWorkRow *row = [self viewForKey:key class:[AssistantWorkRow class] parent:parent];
    if (!row->key) {
        row->key = [key copy];
        row->opens = [key copy];
        row->log = [log retain];
        [row setTarget:self];
        [row setAction:@selector(toggleWork:)];
    }
    [row setTextScale:[feedDoc readingScale]];
    return row;
}
// A row reaches a little past the lane on both sides, so its text stands on the lane's edge.
- (NSRect)rowFrame:(LMDisclosureRow *)row level:(int)level lane:(NSRect)lane {
    CGFloat in = level * (LMSpace1 + LMSizeIcon * [feedDoc readingScale]);
    NSRect r = NSMakeRect(in, NSMinY(lane), NSWidth(lane) + 2 * LMSpace2 - in, [row rowHeight]);
    r = LMLogicalRect(NSMakeRect(0, 0, NSWidth(lane) + 2 * LMSpace2, 0), r, LMViewIsRTL(row));
    r.origin.x += NSMinX(lane) - LMSpace2;
    return r;
}

// One quiet line: a notice of the runtime, or what the agent was thinking. A longer thought opens.
- (CGFloat)placeAside:(NSDictionary *)step base:(NSString *)base log:(AssistantWorkLog *)log level:(int)level
               parent:(NSString *)parent lane:(NSRect)lane {
    NSString *text = assistantStepText(step);
    if (![text length]) return NSMinY(lane);
    LMPalette p = LMPaletteCurrent();
    CGFloat scale = [feedDoc readingScale];
    BOOL alone = level < 0;  // in a reply without a log
    level = MAX(0, level);
    NSString *key = [NSString stringWithFormat:@"%@#a:%@", base, dictStr(step, @"id")], *line = assistantOneLine(text);
    if (assistantStepIs(step, @"thinking"))
        line = [@"Thought: " stringByAppendingString:[line stringByReplacingOccurrencesOfString:@"**" withString:@""]];
    NSAttributedString *words = [self words:line size:LMTypeMetadataSize code:NO hex:p.mutedStrong];
    // It stands under the titles beside it: a group's, or those of the actions in one.
    CGFloat column = LMSpace1 + LMSizeIcon * scale, inset = alone ? 0 : column + LMSpace1 - LMSpace2 + (level ? 2 * column + LMSpace1 : 0);
    CGFloat room = NSWidth(lane) - inset;
    if (ceil([words size].width) + 4 <= room) {
        AssistantQuietLine *label = [self viewForKey:[key stringByAppendingString:@"!"] class:[AssistantQuietLine class] parent:parent];
        if (![[label attributedStringValue] isEqual:words]) [label setAttributedStringValue:words];
        CGFloat h = ceil(LMTypeMetadataHeight * scale) + 2;
        NSRect r = LMLogicalRect(NSMakeRect(0, 0, NSWidth(lane), 0), NSMakeRect(inset, NSMinY(lane) + LMSpace1, room, h), LMViewIsRTL(label));
        assistantPutView(label, NSOffsetRect(r, NSMinX(lane), 0));
        return NSMinY(lane) + h + 2 * LMSpace1;
    }
    AssistantWorkRow *row = [self rowForKey:key log:log parent:parent];
    BOOL open = [log isOpen:key byDefault:NO following:work->following];
    if (level) [row setSymbol:LMIconEllipsis ink:nil];
    [row setLabel:words suffix:nil trailing:nil];
    [row setSpoken:[line length] > 120 ? [[line substringToIndex:[line rangeOfComposedCharacterSequenceAtIndex:120].location]
        stringByAppendingString:@"…"] : line help:nil];
    [row setExpanded:open];
    assistantPutView(row, [self rowFrame:row level:level lane:lane]);
    CGFloat y = NSMaxY([row frame]);
    if (open) {
        NSString *whole = [key stringByAppendingString:@"/text"];
        y = [self placeText:text key:whole quiet:YES lane:NSMakeRect(NSMinX(lane) + inset, y + LMSpace1, room, 0)] + LMSpace2;
        [work->parents setObject:key forKey:whole];
    }
    return y;
}

- (CGFloat)placeAction:(NSDictionary *)step base:(NSString *)base message:(NSDictionary *)m thread:(NSDictionary *)t
                   log:(AssistantWorkLog *)log level:(int)level parent:(NSString *)parent lane:(NSRect)lane {
    LMPalette p = LMPaletteCurrent();
    NSString *key = [NSString stringWithFormat:@"%@#s:%@", base, dictStr(step, @"id")];
    AssistantWorkRow *row = [self rowForKey:key log:log parent:parent];
    BOOL kept = dictBool(step, @"detail"), open = kept && [log isOpen:key byDefault:NO following:work->following];
    // Of hundreds of lines one or two change with an update. The others only need their place.
    if (!open && row->look == log->look && [row->step isEqual:step]) {
        assistantPutView(row, [self rowFrame:row level:level lane:lane]);
        return NSMaxY([row frame]);
    }
    [row->step autorelease]; row->step = [step retain];
    [row->look autorelease]; row->look = open ? nil : [log->look retain];
    [row setOpens:kept ? key : nil];
    [row setShowsChevron:kept];
    const AssistantToolWords *kind = assistantToolWords(dictStr(step, @"tool"));
    NSString *title = assistantStepTitle(step, t), *note = dictStr(step, @"note");
    AssistantStepPhase phase = assistantStepPhase(step, log->live, work->waits);
    BOOL failed = assistantStepFailed(step);
    BOOL code = assistantStepIsCode(step), path = [kind->tool isEqual:@"read"] || [kind->tool isEqual:@"edit"];
    unsigned critical = LMEnsureContrast(p.critical, p.canvas, p.dark, 4.5);

    // How it went, only when that is worth saying. A narrow window has room for the word, and the rest is inside.
    BOOL narrow = NSWidth(lane) < LMLayoutDetailMin * [feedDoc readingScale];
    NSMutableArray *said = [NSMutableArray array], *spoken = [NSMutableArray array];
    NSMutableAttributedString *end = [[NSMutableAttributedString new] autorelease];
    if (failed) [said addObject:@"Failed"];
    else if (phase != AssistantStepOver)
        [said addObject:phase == AssistantStepCutOff ? @"Stopped" : phase == AssistantStepWaits ? @"Waiting" : @"Running"];
    NSInteger status = dictInt(step, @"exit");
    if (status) [said addObject:[NSString stringWithFormat:@"exit code %ld", (long)status]];
    [spoken addObjectsFromArray:said];
    if ([said count])
        [end appendAttributedString:[self words:narrow ? [said objectAtIndex:0] : [said componentsJoinedByString:@" · "] size:LMTypeCaptionSize code:NO
                                            hex:failed ? critical : p.mutedStrong]];
    NSInteger added = MAX(0, dictInt(step, @"added")), removed = MAX(0, dictInt(step, @"removed"));
    if (added || removed) {
        if ([end length]) [end appendAttributedString:[self words:@" · " size:LMTypeCaptionSize code:NO hex:p.mutedStrong]];
        [end appendAttributedString:[self lines:added removed:removed]];
        [spoken addObject:[NSString stringWithFormat:@"%ld %@ added, %ld removed", (long)added, added == 1 ? @"line" : @"lines", (long)removed]];
    }
    NSTimeInterval took = assistantSpan(dictNum(step, @"started"), dictNum(step, @"ended"));
    if (took >= AssistantWorthTiming) {
        if (!narrow || ![end length]) [end appendAttributedString:[self words:[NSString stringWithFormat:@"%@%@", [end length] ? @" · " : @"", assistantElapsed(took, NO)]
                                           size:LMTypeCaptionSize code:NO hex:p.mutedStrong]];
        [spoken addObject:assistantElapsed(took, YES)];
    }
    [row setSymbol:failed ? LMIconWarning : kind->icon ink:failed ? LMRawColor(critical) : nil];
    [row setCutsStart:path];
    [row setLabel:[self words:title size:code ? LMTypeCaptionSize : LMTypeMetadataSize code:code hex:open ? p.ink : p.mutedStrong]
           suffix:nil trailing:[end length] ? end : nil];
    BOOL complete = [title isEqual:kind->spoken] || [title hasPrefix:[kind->spoken stringByAppendingString:@": "]] || [kind->tool isEqual:@"plan"] || assistantStepIsWithheld(step);
    [spoken insertObject:assistantSpoken(complete ? title : [NSString stringWithFormat:@"%@ %@", kind->spoken, title]) atIndex:0];
    [row setSpoken:[spoken componentsJoinedByString:@", "] help:[note length] && ![note isEqual:title]
        ? [NSString stringWithFormat:@"%@\n%@", note, title] : title];
    [row setExpanded:open];
    assistantPutView(row, [self rowFrame:row level:level lane:lane]);
    CGFloat y = NSMaxY([row frame]);
    if (!open) return y;

    AssistantStepDetail *detail = [self viewForKey:[key stringByAppendingString:@"/detail"] class:[AssistantStepDetail class] parent:key];
    CGFloat scale = [feedDoc readingScale], inset = (level + 1) * (LMSpace1 + LMSizeIcon * scale) - LMSpace1;
    if (NSWidth(lane) < LMLayoutDetailMin * scale) inset = 0;  // a narrow window needs the room more
    detail->feed = feedDoc;
    detail->owner = self;
    detail->row = row;
    CGFloat height = [detail showStep:step phase:phase thread:t message:dictStr(m, @"id") width:NSWidth(lane) - inset scale:scale
        room:MAX(LMSizeRow * 2, floor([feedScroll contentSize].height * 0.6))];
    NSRect r = LMLogicalRect(NSMakeRect(0, 0, NSWidth(lane), 0), NSMakeRect(inset, y + 2, NSWidth(lane) - inset, height), LMViewIsRTL(detail));
    assistantPutView(detail, NSOffsetRect(r, NSMinX(lane), 0));
    // An opened action is part of the reply when it is copied.
    if (!detail->words->key) detail->words->key = [[key stringByAppendingString:@"/words"] copy];
    detail->words->frame = detail->words->bodyRect = [detail frame];
    [feedDoc->cards addObject:detail->words];
    return NSMaxY([detail frame]) + LMSpace2;
}
- (NSAttributedString *)lines:(NSInteger)added removed:(NSInteger)removed {
    LMPalette p = LMPaletteCurrent();
    NSMutableAttributedString *text = [[NSMutableAttributedString new] autorelease];
    if (added) [text appendAttributedString:[self words:[@"+" stringByAppendingString:LMFormatInteger(added)] size:LMTypeCaptionSize
        code:NO hex:LMEnsureContrast(p.success, p.canvas, p.dark, 4.5)]];
    if (added && removed) [text appendAttributedString:[self words:@" " size:LMTypeCaptionSize code:NO hex:p.mutedStrong]];
    if (removed) [text appendAttributedString:[self words:[@"−" stringByAppendingString:LMFormatInteger(removed)] size:LMTypeCaptionSize
        code:NO hex:LMEnsureContrast(p.critical, p.canvas, p.dark, 4.5)]];
    return text;
}

// Whether the last line of the conversation says this action already, and nobody opened it.
- (BOOL)saysNow:(NSDictionary *)step base:(NSString *)base log:(AssistantWorkLog *)log {
    return step == work->nowStep && !(dictBool(step, @"detail") && [log isOpen:[NSString stringWithFormat:@"%@#s:%@", base, dictStr(step, @"id")]
                                                                    byDefault:NO following:YES]);
}

// Whether the line for earlier actions may stand for this one. It does not for an action that is at work, that waits
// or failed, or that a person opened. Nothing that is on show folds under somebody who is reading either.
- (BOOL)folds:(NSDictionary *)step base:(NSString *)base log:(AssistantWorkLog *)log {
    BOOL tool = assistantStepIs(step, @"tool");
    if (tool) {
        AssistantStepPhase phase = assistantStepPhase(step, log->live, work->waits);
        if (phase == AssistantStepAtWork || phase == AssistantStepWaits || assistantStepFailed(step)) return NO;
    }
    if (work->following && ![log->choices count]) return YES;
    NSString *key = [base stringByAppendingFormat:tool ? @"#s:%@" : @"#a:%@", dictStr(step, @"id")];
    if ([log->choices objectForKey:key]) return NO;
    return work->following || !([work->views objectForKey:key] || (!tool && [work->views objectForKey:[key stringByAppendingString:@"!"]]));
}

// What an open group leaves out. A run that is growing shows its newest actions and any other long one a hundred,
// under a line that counts the actions before them. It moves on with the work only for a reader who follows it.
- (NSIndexSet *)foldedIn:(NSArray *)run key:(NSString *)key newest:(BOOL)newest asked:(BOOL)asked base:(NSString *)base
                     log:(AssistantWorkLog *)log actions:(NSUInteger *)actions {
    NSNumber *kept = [log->starts objectForKey:key];
    NSUInteger count = [run count], most = newest ? AssistantNewestShown : AssistantShownAtOnce, start = count > most ? count - most : 0;
    if (kept && (asked || !newest || !work->following)) start = MIN([kept unsignedIntegerValue], count);
    NSMutableIndexSet *folded = [NSMutableIndexSet indexSet];
    *actions = 0;
    for (NSUInteger i = 0; i < start; i++) {
        NSDictionary *step = [run objectAtIndex:i];
        if (![self folds:step base:base log:log]) continue;
        [folded addIndex:i];
        *actions += assistantStepIs(step, @"tool");
    }
    if (!*actions || [folded count] < 2) {  // a line that says one is there takes the room of that one
        [folded removeAllIndexes];
        *actions = start = 0;
    }
    [log->starts setObject:[NSNumber numberWithUnsignedInteger:start] forKey:key];
    return folded;
}

// Actions with nothing said between them fold into one line. The newest stay open while the agent works.
- (CGFloat)placeRun:(NSArray *)run newest:(BOOL)newest base:(NSString *)base message:(NSDictionary *)m thread:(NSDictionary *)t
                log:(AssistantWorkLog *)log parent:(NSString *)parent lane:(NSRect)lane {
    NSMutableArray *tools = [NSMutableArray array];
    for (NSDictionary *step in run)
        if (assistantStepIs(step, @"tool") && ![self saysNow:step base:base log:log]) [tools addObject:step];
    if (![tools count]) {
        for (NSDictionary *step in run)
            if (!assistantStepIs(step, @"tool")) lane.origin.y = [self placeAside:step base:base log:log level:0 parent:parent lane:lane];
        return NSMinY(lane);
    }
    if ([tools count] == 1 && !newest)
        return [self placeAction:[tools objectAtIndex:0] base:base message:m thread:t log:log level:0 parent:parent lane:lane];
    LMPalette p = LMPaletteCurrent();
    NSString *first = dictStr([run objectAtIndex:0], @"id"), *key = [NSString stringWithFormat:@"%@#g:%@", base, first];
    AssistantWorkRow *row = [self rowForKey:key log:log parent:parent];
    BOOL open = [log isOpen:key byDefault:newest following:work->following];
    NSUInteger failed = 0;
    NSInteger added = 0, removed = 0;
    for (NSDictionary *step in tools) {
        failed += assistantStepFailed(step);
        added += MAX(0, dictInt(step, @"added"));
        removed += MAX(0, dictInt(step, @"removed"));
    }
    NSString *title = assistantGroupTitle(tools, log->live, work->waits);
    NSString *bad = failed ? [LMFormatInteger(failed) stringByAppendingString:@" failed"] : nil;
    NSAttributedString *worse = bad ? [self words:[@" · " stringByAppendingString:bad] size:LMTypeMetadataSize code:NO
                                             hex:LMEnsureContrast(p.critical, p.canvas, p.dark, 4.5)] : nil;
    [row setLabel:[self words:title size:LMTypeMetadataSize code:NO hex:open ? p.ink : p.mutedStrong]
           suffix:worse trailing:added || removed ? [self lines:added removed:removed] : nil];
    [row setSpoken:assistantSpoken(bad ? [NSString stringWithFormat:@"%@, %@", title, bad] : title) help:nil];
    [row setExpanded:open];
    assistantPutView(row, [self rowFrame:row level:0 lane:lane]);
    lane.origin.y = NSMaxY([row frame]);
    if (newest) { [work->newest release]; work->newest = [key copy]; }
    if (!open) {
        [log->starts removeObjectForKey:key];
        return NSMinY(lane);
    }

    NSString *earlier = [NSString stringWithFormat:@"%@#e:%@", base, first];
    NSUInteger actions = 0;
    NSIndexSet *folded = [self foldedIn:run key:key newest:newest asked:[log->choices objectForKey:earlier] != nil base:base log:log actions:&actions];
    if (actions) {
        AssistantWorkRow *more = [self rowForKey:earlier log:log parent:key];
        if (!more->group) more->group = [key copy];
        NSString *count = assistantCount(actions, @"1 earlier action", @"%@ earlier actions");
        [more setLabel:[self words:count size:LMTypeMetadataSize code:NO hex:p.mutedStrong] suffix:nil trailing:nil];
        [more setSpoken:count help:nil];
        assistantPutView(more, [self rowFrame:more level:1 lane:lane]);
        lane.origin.y = NSMaxY([more frame]);
    }
    for (NSUInteger i = 0; i < [run count]; i++) {
        if ([folded containsIndex:i]) continue;
        NSDictionary *step = [run objectAtIndex:i];
        if (!assistantStepIs(step, @"tool")) lane.origin.y = [self placeAside:step base:base log:log level:1 parent:key lane:lane];
        else if (![self saysNow:step base:base log:log])
            lane.origin.y = [self placeAction:step base:base message:m thread:t log:log level:1 parent:key lane:lane];
    }
    return NSMinY(lane);
}

- (CGFloat)placeSteps:(NSArray *)steps message:(NSDictionary *)m thread:(NSDictionary *)t base:(NSString *)base
                  log:(AssistantWorkLog *)log lane:(NSRect)lane {
    BOOL live = log->live;
    NSUInteger n = [steps count], lastAction = NSNotFound, lastText = NSNotFound, actions = 0, failed = 0;
    for (NSUInteger i = 0; i < n; i++) {
        NSDictionary *step = [steps objectAtIndex:i];
        if (assistantStepIs(step, @"tool")) {
            lastAction = i;
            actions++;
            failed += assistantStepFailed(step);
        } else if (assistantStepIs(step, @"text") && [assistantStepText(step) length]) lastText = i;
    }
    // The answer is what the agent wrote after its last action. A turn that ended on an action still has last words.
    BOOL answered = lastText != NSNotFound && (!actions || lastText > lastAction), open = NO, ruled = NO;
    NSString *head = [base stringByAppendingString:@"#log"];
    if (actions) {
        LMPalette p = LMPaletteCurrent();
        NSTimeInterval took = assistantSpan(dictNum(m, @"started"), dictNum(m, @"ended"));
        NSMutableArray *parts = [NSMutableArray array], *spoken = [NSMutableArray array];
        if (!live && took >= 1) {
            NSString *verb = dictBool(m, @"stopped") ? @"Stopped after" : @"Worked for";
            [parts addObject:[NSString stringWithFormat:@"%@ %@", verb, assistantElapsed(took, NO)]];
            [spoken addObject:[NSString stringWithFormat:@"%@ %@", verb, assistantElapsed(took, YES)]];
        } else if (!live && dictBool(m, @"stopped")) {
            [parts addObject:@"Stopped"];
            [spoken addObject:@"Stopped"];
        }
        NSString *count = assistantActionCount(actions);
        if (live) count = [count stringByAppendingString:@" so far"];
        [parts addObject:count];
        [spoken addObject:count];
        AssistantWorkRow *row = [self rowForKey:head log:log parent:nil];
        open = [log isOpen:head byDefault:live || [log->choices count] following:work->following];
        if (!open) {  // what stood open in it while the agent worked is folded with it
            [log->shown removeAllObjects];
            [log->starts removeAllObjects];
        }
        NSString *bad = failed ? [LMFormatInteger(failed) stringByAppendingString:@" failed"] : nil;
        if (bad) [spoken addObject:bad];
        [row setLabel:[self words:[parts componentsJoinedByString:@" · "] size:LMTypeMetadataSize code:NO hex:p.mutedStrong]
               suffix:bad ? [self words:[@" · " stringByAppendingString:bad] size:LMTypeMetadataSize code:NO
                                    hex:LMEnsureContrast(p.critical, p.canvas, p.dark, 4.5)] : nil trailing:nil];
        [row setSpoken:[spoken componentsJoinedByString:@", "] help:nil];
        [row setExpanded:open];
        assistantPutView(row, [self rowFrame:row level:0 lane:lane]);
        lane.origin.y = NSMaxY([row frame]);
    }
    BOOL afterText = NO;
    for (NSUInteger i = 0; i < n;) {
        NSDictionary *step = [steps objectAtIndex:i];
        if (assistantStepIs(step, @"text")) {
            NSString *text = assistantStepText(step);
            BOOL answers = answered ? !actions || i > lastAction : !live && !open && i == lastText;
            if ([text length] && (answers || open)) {
                BOOL rule = open && answers && !live && !ruled;
                ruled = ruled || rule;
                lane.origin.y += rule ? LMSpace5 : actions ? LMSpace2 : LMSpace1;
                NSString *key = [NSString stringWithFormat:@"%@#x:%@", base, dictStr(step, @"id")];
                CGFloat y = [self placeText:text key:key quiet:!answers lane:lane];
                if (actions) [work->parents setObject:head forKey:key];
                if (rule) ((AssistantFeedCard *)[feedDoc->cards lastObject])->ruleAbove = LMSpace3;
                lane.origin.y = y + LMSpace1;
                afterText = YES;
            }
            i++;
            continue;
        }
        NSUInteger end = assistantRunEnd(steps, i);
        // A turn without actions has no log to open. What it was told, that its context was compacted, stands in the
        // reply itself then. What it thought does not.
        if (open || (!actions && assistantStepIs(step, @"note"))) {
            if (afterText) lane.origin.y += LMSpace1;
            afterText = NO;
            NSArray *run = [steps subarrayWithRange:NSMakeRange(i, end - i)];
            lane.origin.y = assistantStepIs(step, @"tool")
                ? [self placeRun:run newest:live && lastAction < end && lastAction >= i base:base message:m thread:t log:log parent:head lane:lane]
                : [self placeAside:step base:base log:log level:actions ? 0 : -1 parent:head lane:lane];
        }
        i = end;
    }
    return NSMinY(lane);
}

// The one action that is running, when there is one and nothing waits for an answer.
- (NSDictionary *)runningStep {
    NSDictionary *only = nil;
    if (work->waits) return nil;
    for (NSDictionary *step in work->steps) {
        if (!assistantStepIs(step, @"tool") || !assistantStepRuns(step)) continue;
        if (only) return nil;
        only = step;
    }
    return only;
}

- (CGFloat)placeReply:(NSDictionary *)m number:(NSUInteger)number of:(NSUInteger)count thread:(NSDictionary *)t lane:(NSRect)lane {
    LMPalette p = LMPaletteCurrent();
    CGFloat scale = [feedDoc readingScale], top = NSMinY(lane), x = NSMinX(lane), w = NSWidth(lane);
    NSString *base = assistantReplyKey(dictStr(t, @"id"), dictStr(m, @"id"));
    BOOL known = [dictStr(m, @"id") length] && ![work->replies containsObject:base];
    if (!known) base = [base stringByAppendingFormat:@"~%lu", (unsigned long)number];
    [work->replies addObject:base];
    [work->replyKey release]; work->replyKey = [base copy];
    NSString *text = dictStr(m, @"text"), *error = dictStr(m, @"error");
    NSArray *steps = assistantSteps(m, known), *tools = dictArr(m, @"tools");
    BOOL last = number + 1 == count, live = dictBool(t, @"running") && last && dictNum(m, @"ended") <= 0;
    AssistantWorkLog *log = [work->logs objectForKey:base];
    if (!log) {
        log = [[AssistantWorkLog new] autorelease];
        log->thread = [dictStr(t, @"id") copy];
        [work->logs setObject:log forKey:base];
    }
    BOOL ends = log->live && !live;
    log->live = live;
    work->waits = dictSub(t, @"pending_approval") || dictSub(t, @"pending_question");
    if (last) {
        [work->steps release]; work->steps = [steps retain];
        [work->nowStep release]; work->nowStep = live ? [[self runningStep] retain] : nil;
    }
    NSArray *folders = dictArr(t, @"attached_folders");
    NSString *look = [NSString stringWithFormat:@"%d %d %g %g %u %@ %@", live, work->waits, w, scale, assistantInkStamp(),
        dictStr(t, @"cwd"), [folders count] ? [folders objectAtIndex:0] : nil];
    if (![log->look isEqual:look]) { [log->look release]; log->look = [look copy]; }
    NSUInteger firstCard = [feedDoc->cards count];

    // Who answers, with which model and level.
    NSString *name = dictStr([self providerForID:dictStr(m, @"provider")], @"name");
    if (![name length]) name = dictStr([self providerForID:dictStr(t, @"provider")], @"name");
    NSString *model = dictStr(m, @"model_label"), *level = dictStr(m, @"effort_label");
    if (![model length]) model = dictStr(m, @"model");
    if (![level length]) level = [dictStr(m, @"effort") capitalizedString];
    AssistantFeedCard *card = [[AssistantFeedCard new] autorelease];
    card->key = [[base stringByAppendingString:@"#head"] copy];
    card->title = [([name length] ? name : @"Assistant") copy];
    if ([model length] && ![model isEqual:@"Agent Default"])
        card->badge = [([level length] ? [NSString stringWithFormat:@"%@ · %@", model, level] : model) copy];
    card->textScale = scale;
    CGFloat heading = MAX(24.0, ceil(24.0 * scale));
    card->captionHeight = [self placeProvenance:m at:NSMakePoint(x, top + heading - 2.0) width:w];
    card->frame = NSMakeRect(x, top, w, heading + card->captionHeight);
    [feedDoc->cards addObject:card];
    if ([text length]) {
        AssistantPayloadButton *copy = [[[AssistantPayloadButton alloc] initWithFrame:NSZeroRect] autorelease];
        copy->payload = [[NSDictionary alloc] initWithObjectsAndKeys:base, @"reply", nil];
        [copy setIcon:LMIconCopy];
        [copy setTarget:self];
        [copy setAction:@selector(copyReply:)];
        [copy configure:@"Copy this reply" label:@"Copy" selected:NO palette:p];
        CGFloat cw = [copy fittingSize].width;
        [copy setFrame:NSMakeRect(x + w - cw, top, cw, 24.0)];
        [feedDoc addSubview:copy];
        [feedButtons addObject:copy];
        card->headerReserve = cw;
        if (!last || !dictBool(t, @"running")) {
            LMBarButton *branch = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
            [branch setTag:(NSInteger)number];
            [branch setTarget:self];
            [branch setAction:@selector(branchFromReply:)];
            [branch configure:@"Branch conversation from this reply" label:@"Branch" selected:NO palette:p];
            CGFloat bw = [branch fittingSize].width;
            [branch setFrame:NSMakeRect(x + w - cw - 4.0 - bw, top, bw, 24.0)];
            [feedDoc addSubview:branch];
            [feedButtons addObject:branch];
            [branchButtons addObject:branch];
            card->headerReserve += 4.0 + bw;
        }
    }

    lane.origin.y = NSMaxY(card->frame);
    if ([steps count]) lane.origin.y = [self placeSteps:steps message:m thread:t base:base log:log lane:lane];
    else {
        if ([tools count]) {
            AssistantQuietLine *line = [self viewForKey:[base stringByAppendingString:@"#tools"] class:[AssistantQuietLine class] parent:nil];
            NSAttributedString *words = [self words:assistantToolsLine(tools) size:LMTypeMetadataSize code:NO hex:p.mutedStrong];
            if (![[line attributedStringValue] isEqual:words]) [line setAttributedStringValue:words];
            CGFloat h = LMTextHeight([words string], LMFont(LMTypeMetadataSize * scale, NO), w) + 2;
            assistantPutView(line, NSMakeRect(x, NSMinY(lane) + LMSpace1, w, h));
            lane.origin.y += h + LMSpace2;
        }
        if ([text length]) {
            lane.origin.y = [self placeText:text key:[base stringByAppendingString:@"#x"] quiet:NO
                lane:NSOffsetRect(lane, 0, LMSpace1)] + LMSpace1;
        }
    }
    NSString *limit = [self usageErrorOf:m agent:name];
    if (limit) error = limit;
    if ([error length]) {
        AssistantFeedCard *wrong = [[AssistantFeedCard new] autorelease];
        wrong->key = [[base stringByAppendingString:@"#error"] copy];
        wrong->errorText = [error copy];
        wrong->textScale = scale;
        wrong->errorHeight = assistantTextHeight(error, LMFont(LMTypeCaptionSize * scale, YES), w);
        wrong->frame = NSMakeRect(x, NSMinY(lane) + LMSpace2, w, wrong->errorHeight + LMSpace3);
        [feedDoc->cards addObject:wrong];
        lane.origin.y = NSMaxY(wrong->frame);
        if ([dictStr(m, @"error_kind") isEqual:@"limit"]) {
            LMBarButton *usage = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
            [usage setOutlined:YES];
            [usage setTarget:self];
            [usage setAction:@selector(showUsage:)];
            [usage configure:@"Show what is left of each agent’s limits" label:@"Usage…" selected:NO palette:p];
            [usage setFrame:NSMakeRect(x, NSMinY(lane) + LMSpace1, [usage fittingSize].width, LMSizeTarget)];
            [feedDoc addSubview:usage];
            [feedButtons addObject:usage];
            lane.origin.y = NSMaxY([usage frame]) + LMSpace1;
        }
    }
    if (ends) {
        AssistantWorkRow *row = [work->views objectForKey:[base stringByAppendingString:@"#log"]];
        if (row && [window isKeyWindow]) LMAnnounce(row, [row accessibilityLabel]);
    }
    CGFloat end = MAX(NSMinY(lane), top + 30.0);
    for (NSUInteger i = firstCard; i < [feedDoc->cards count]; i++) {
        AssistantFeedCard *part = [feedDoc->cards objectAtIndex:i];
        if (!part->reply) part->reply = [base copy];
    }
    card->replyText = [text copy];
    card->replyHeight = end - top;
    return end;
}

- (void)copyReply:(AssistantPayloadButton *)sender {
    NSString *text = [feedDoc textOfReply:dictStr(sender->payload, @"reply")];
    if (![text length]) return;
    LMCopyPlainText(text, sender, [sender bounds]);
    [sender pulseSymbol];
}

// --- Opening and closing ---

// Bring what was opened into view, as far as its own line can stay.
- (void)revealOpened:(NSString *)key {
    NSRect seen = [[feedScroll contentView] documentVisibleRect], at = [self frameForKey:key];
    if (NSIsEmptyRect(at)) return;
    CGFloat end = NSMaxY(at);
    if ([key hasSuffix:@"#log"]) end += NSHeight(seen) * 0.4;  // a whole log is longer than that. Show how it begins
    else for (NSString *child in work->parents)
        if ([[work->parents objectForKey:child] isEqual:key]) end = MAX(end, NSMaxY([self frameForKey:child]));
    // Latest floats over the last lines, until the end of the conversation is in view.
    end = MIN(end + NSHeight([jumpLatestBtn frame]) + 2 * LMSpace3, NSHeight([feedDoc frame]));
    CGFloat top = MAX(0, NSMinY(at) - LMSpace2), to = MIN(top, end - NSHeight(seen));
    if (NSMinY(at) < NSMinY(seen)) to = top;  // the live line opens what may stand far above it
    else if (to <= NSMinY(seen)) return;
    BOOL was = buildingFeed;
    buildingFeed = YES;  // nobody scrolled
    [[feedScroll contentView] scrollToPoint:NSMakePoint(0, to)];
    [feedScroll reflectScrolledClipView:[feedScroll contentView]];
    buildingFeed = was;
}

// The live line opens an action that may stand in a closed log, or in a group that folded long ago. Both open too.
- (void)openAroundNow:(AssistantWorkLog *)log {
    NSUInteger at = [work->steps indexOfObjectIdenticalTo:work->nowStep], i = 0;
    if (!work->nowStep || at == NSNotFound) return;
    while (assistantRunEnd(work->steps, i) <= at) i = assistantRunEnd(work->steps, i);
    NSString *group = [work->replyKey stringByAppendingFormat:@"#g:%@", dictStr([work->steps objectAtIndex:i], @"id")];
    for (NSString *key in [NSArray arrayWithObjects:[work->replyKey stringByAppendingString:@"#log"], group, nil])
        [log->choices setObject:[NSNumber numberWithBool:YES] forKey:key];
}

- (void)toggleWork:(AssistantWorkRow *)row {
    if (!row->opens || !row->log) return;
    BOOL open = ![row isExpanded];
    NSString *key = [[row->opens retain] autorelease];
    [[row retain] autorelease];
    if (row->group) {  // a hundred more of the earlier actions
        NSUInteger start = [[row->log->starts objectForKey:row->group] unsignedIntegerValue];
        [row->log->starts setObject:[NSNumber numberWithUnsignedInteger:start > AssistantShownAtOnce ? start - AssistantShownAtOnce : 0]
                             forKey:row->group];
    }
    [row->log->choices setObject:[NSNumber numberWithBool:open] forKey:key];
    if (open && ![row->key isEqual:key]) [self openAroundNow:row->log];
    // The line a person used stays where it is, and a reply that is still arriving does not carry it off.
    stickToBottom = NO;
    work->reading = open;
    work->held = [row->key copy];
    [self rebuildFeedFromThread:[self currentThread]];
    [work->held release];
    work->held = nil;
    if (open) [self revealOpened:key];
    [self feedClipBoundsChanged:nil];
}

- (BOOL)stepDetailReply:(NSDictionary *)reply {
    if (![dictStr(reply, @"op") isEqual:@"get_step_detail"]) return NO;
    NSString *key = [NSString stringWithFormat:@"%@#s:%@", assistantReplyKey(dictStr(reply, @"thread_id"), dictStr(reply, @"message_id")),
        dictStr(reply, @"step_id")];
    AssistantStepDetail *detail = [work->views objectForKey:[key stringByAppendingString:@"/detail"]];
    if (!detail) return YES;  // closed again before the answer came
    BOOL first = !detail->result;
    if ([detail takeReply:reply]) [self detailChanged:detail reveal:first ? key : nil];
    return YES;
}
- (void)detailChanged:(AssistantStepDetail *)detail { [self detailChanged:detail reveal:nil]; }
- (void)detailIsRead:(AssistantStepDetail *)detail {
    work->reading = YES;
    [self feedClipBoundsChanged:nil];
}
// Something in an opened action has another height. The first that it shows is brought into view.
- (void)detailChanged:(AssistantStepDetail *)detail reveal:(NSString *)key {
    if (!work->reading) key = nil;
    work->held = [key copy];
    [self rebuildFeedFromThread:[self currentThread]];
    [work->held release];
    work->held = nil;
    if (key && NSIntersectsRect([self frameForKey:key], [[feedScroll contentView] documentVisibleRect])) [self revealOpened:key];
    [self feedClipBoundsChanged:nil];
}

// --- What is happening now ---

- (CGFloat)placeNowLine:(NSDictionary *)t lane:(NSRect)lane {
    NSDictionary *m = [dictArr(t, @"messages") lastObject];
    [work->nowWords autorelease];
    work->nowWords = nil;
    if (!dictBool(t, @"running") || dictSub(t, @"pending_approval") || dictSub(t, @"pending_question")) {
        [loadingIndicator setActive:NO];
        [self refreshNowLine];
        return NSMinY(lane);
    }
    LMPalette p = LMPaletteCurrent();
    NSString *base = assistantReplyKey(dictStr(t, @"id"), dictStr(m, @"id"));
    NSArray *steps = work->steps;
    NSDictionary *step = work->nowStep;
    AssistantWorkLog *log = [work->logs objectForKey:base];
    NSMutableAttributedString *words = [[NSMutableAttributedString new] autorelease];
    NSString *say = nil;
    NSTimeInterval since = 0;
    if (step) {
        const AssistantToolWords *kind = assistantToolWords(dictStr(step, @"tool"));
        NSString *title = assistantStepTitle(step, t);
        BOOL plain = [kind->tool isEqual:@"plan"] || assistantStepIsWithheld(step);
        say = plain ? ([kind->tool isEqual:@"plan"] ? kind->now : title) : [NSString stringWithFormat:@"%@ %@", kind->now, title];
        [words appendAttributedString:[self words:plain ? say : [kind->now stringByAppendingString:@" "]
            size:LMTypeMetadataSize code:NO hex:p.ink]];
        if (!plain) [words appendAttributedString:[self words:title size:assistantStepIsCode(step) ? LMTypeCaptionSize : LMTypeMetadataSize
            code:assistantStepIsCode(step) hex:p.ink]];
        since = dictNum(step, @"started");
    } else {
        NSMutableArray *atWork = [NSMutableArray array];
        for (NSDictionary *each in steps) if (assistantStepIs(each, @"tool") && assistantStepRuns(each)) [atWork addObject:each];
        NSString *status = dictStr(t, @"status");
        if ([atWork count] > 1) {
            say = assistantGroupTitle(atWork, YES, NO);
            for (NSDictionary *each in atWork) {
                NSTimeInterval began = dictNum(each, @"started");
                if (began > 0 && (!since || began < since)) since = began;
            }
        } else if ([steps count] && [status isEqual:@"Responding…"]) say = @"Writing…";
        // Between two actions the broker's status still names the last one.
        else if ([steps count] && (![status hasSuffix:@"…"] || [status isEqual:@"Working…"])) say = @"Thinking…";
        else say = [status length] ? status : @"Working…";
        [words appendAttributedString:[self words:say size:LMTypeMetadataSize code:NO hex:p.ink]];
    }
    AssistantWorkRow *row = [self rowForKey:@"#now" log:nil parent:work->newest ?: [base stringByAppendingString:@"#log"]];
    [row setOpens:dictBool(step, @"detail") ? [NSString stringWithFormat:@"%@#s:%@", base, dictStr(step, @"id")] : nil];
    [row->log autorelease];
    row->log = [log retain];
    [row setShowsChevron:NO];
    [row setExpanded:row->opens && [work->placed containsObject:[row->opens stringByAppendingString:@"/detail"]]];
    [row setSpoken:say
              help:step && [dictStr(step, @"note") length] ? [NSString stringWithFormat:@"%@\n%@", dictStr(step, @"note"), say] : say];
    work->nowWords = [words copy];
    work->nowSince = since;
    work->turnSince = dictNum(m, @"started");
    work->nowNarrow = NSWidth(lane) < LMLayoutDetailMin * [feedDoc readingScale];
    // It ends the log, which is closer than two messages are.
    lane.origin.y += [steps count] ? LMSpace1 - LMSpace3 : LMSpace1;
    assistantPutView(row, [self rowFrame:row level:0 lane:lane]);
    [loadingIndicator setLabel:@"Working"];
    [loadingIndicator setActive:YES];
    [loadingIndicator setWorking:YES];
    NSRect mark = NSMakeRect(LMSpace1 + floor((LMSizeIcon * [feedDoc readingScale] - LMSizeLoading) / 2), floor((NSHeight([row frame]) - LMSizeLoading) / 2), LMSizeLoading, LMSizeLoading);
    mark = LMLogicalRect([row bounds], mark, LMViewIsRTL(row));
    [loadingIndicator setFrame:NSOffsetRect(mark, NSMinX([row frame]), NSMinY([row frame]))];
    [self refreshNowLine];
    return NSMaxY([row frame]) + LMSpace1;
}

- (void)sightChanged:(NSNotification *)note {
    NSString *name = [note name];
    if ([name isEqual:AssistantKeyboardMoved]) {
        if ([[note object] integerValue] != [window windowNumber]) return;  // elsewhere, but still in sight
        work->outOfSight = NO;
    } else work->outOfSight = [name isEqual:AssistantLeftScreens] || [name isEqual:NSWindowDidMiniaturizeNotification];
    [self refreshNowLine];
}
- (void)lookAtTimesAfter:(NSTimeInterval)wait {
    [work->clock invalidate];
    [work->clock release];
    work->clock = [[NSTimer scheduledTimerWithTimeInterval:wait target:self selector:@selector(nowTicked:) userInfo:nil repeats:NO] retain];
}
- (void)nowTicked:(NSTimer *)timer {
    if (!work->outOfSight) {
        [self refreshNowLine];
        return;
    }
    if (!work->sight) {
        work->sight = [[AssistantSight alloc] initWithFrame:NSZeroRect];
        work->sight->target = self;
        work->sight->action = @selector(isSeen);
    }
    [work->sight lookAt:[window windowNumber]];
    [self lookAtTimesAfter:AssistantSightAgain];
}
- (void)isSeen {
    if (!work->outOfSight) return;
    work->outOfSight = NO;
    [self refreshNowLine];
}
// Say the running times, and come back when one of them changes.
- (void)refreshNowLine {
    [work->clock invalidate];
    [work->clock release];
    work->clock = nil;
    AssistantWorkRow *row = [work->views objectForKey:@"#now"];
    if (!work->nowWords || !row) return;
    unsigned soft = LMPaletteCurrent().mutedStrong;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSTimeInterval step = assistantSpan(work->nowSince, now), turn = assistantSpan(work->turnSince, now);
    // An action that has just begun is not worth a number yet.
    NSAttributedString *suffix = step >= 2 ? [self words:[@" · " stringByAppendingString:assistantElapsed(step, NO)]
        size:LMTypeMetadataSize code:NO hex:soft] : nil;
    NSAttributedString *trailing = turn >= 1 ? [self words:[NSString stringWithFormat:work->nowNarrow ? @"%@" : @"Working for %@",
        assistantElapsed(turn, NO)] size:LMTypeCaptionSize code:NO hex:soft] : nil;
    [row setLabel:work->nowWords suffix:suffix trailing:trailing];
    if ((step < 0 && turn < 0) || ![window isVisible] || [window isMiniaturized] || [feedScroll isHidden]) return;
    NSTimeInterval lead = turn >= 0 ? turn : step;
    BOOL minutes = (step < 0 || step >= 3600) && (turn < 0 || turn >= 3600);
    [self lookAtTimesAfter:work->outOfSight ? AssistantSightAgain : (minutes ? 60 - fmod(lead, 60) : 1 - fmod(lead, 1)) + 0.01];
}
@end
