// SPDX-License-Identifier: GPL-2.0-or-later
// Expressive native LumenKit views for LumenAppHost:
// - Per-app mood/accent/scale helpers
// - LMAppCardGridView (responsive visual card grid & flip-card deck)
// - LMAppCelebrateOverlay (display-paced 1.6s confetti/stars/sparkles, 0 idle wakeups)
// - LMAppPDFPrintSource & LMAppHTMLView (offline bwrap WeasyPrint + Poppler + LMPrint)

#include <cairo.h>
#include <poppler.h>

static CGFloat lmEffectiveTextScale(CGFloat requested) {
    CGFloat sysScale = [[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"];
    if (sysScale < 1.0 || sysScale > 2.0) sysScale = 1.0;
    CGFloat appScale = (requested >= 1.0 && requested <= 2.0) ? requested : 1.0;
    return MAX(sysScale, appScale);
}

static NSString *lmResolveAccentHex(NSString *raw) {
    if (![raw isKindOfClass:[NSString class]]) return nil;
    NSString *s = [[raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    if (![s length]) return nil;
    static const struct { const char *name; const char *hex; } moods[] = {
        {"cobalt",    "#4263EB"},
        {"botanical", "#2F9E44"},
        {"rose",      "#D63384"},
        {"violet",    "#7950F2"},
        {"amber",     "#D97706"},
        {"ocean",     "#0B7285"},
        {"coral",     "#E8590C"},
        {"mint",      "#12B886"},
    };
    const char *cs = [s UTF8String];
    for (size_t i = 0; i < sizeof(moods) / sizeof(moods[0]); i++) {
        if (strcmp(cs, moods[i].name) == 0) return [NSString stringWithUTF8String:moods[i].hex];
    }
    NSString *hex = [s hasPrefix:@"#"] ? [s substringFromIndex:1] : s;
    if ([hex length] != 6) return nil;
    for (NSUInteger i = 0; i < 6; i++) {
        unichar c = [hex characterAtIndex:i];
        if (c >= 128 || lmHexVal((unsigned char)c) < 0) return nil;
    }
    return [@"#" stringByAppendingString:[hex uppercaseString]];
}

static BOOL lmParseHexColor24(NSString *raw, unsigned int *outHex) {
    NSString *norm = lmResolveAccentHex(raw);
    if (!norm || [norm length] != 7) return NO;
    unsigned int val = 0;
    for (NSUInteger i = 1; i < 7; i++) {
        int v = lmHexVal((unsigned char)[norm characterAtIndex:i]);
        if (v < 0) return NO;
        val = (val << 4) | (unsigned int)v;
    }
    if (outHex) *outHex = val;
    return YES;
}

static NSString *lmResolveAppAssetPath(NSString *appDir, NSString *src) {
    if (![src length] || ![appDir length]) return nil;
    if ([src hasPrefix:@"/"] || [src rangeOfString:@".."].location != NSNotFound) return nil;
    char rootReal[PATH_MAX];
    if (!realpath([appDir UTF8String], rootReal)) return nil;
    NSString *rootStr = [NSString stringWithUTF8String:rootReal];
    NSString *rootPrefix = [rootStr hasSuffix:@"/"] ? rootStr : [rootStr stringByAppendingString:@"/"];
    NSArray *cands = [NSArray arrayWithObjects:
        [[appDir stringByAppendingPathComponent:@"data"] stringByAppendingPathComponent:src],
        [[appDir stringByAppendingPathComponent:@"assets"] stringByAppendingPathComponent:src],
        [appDir stringByAppendingPathComponent:src],
        nil];
    for (NSString *cand in cands) {
        char candReal[PATH_MAX];
        if (!realpath([cand UTF8String], candReal)) continue;
        NSString *res = [NSString stringWithUTF8String:candReal];
        if (![res hasPrefix:rootPrefix]) continue;
        if (LMPlaceIsPrivate(res)) continue;
        return res;
    }
    return nil;
}

static NSImage *lmLoadAppImageCached(NSString *appDir, NSString *src, NSMutableDictionary *cache) {
    if (![src length]) return nil;
    if ([src hasPrefix:@"data:image/"]) {
        NSImage *cached = [cache objectForKey:src];
        if (cached) return cached;
        NSRange comma = [src rangeOfString:@","];
        if (comma.location == NSNotFound) return nil;
        NSString *b64 = [src substringFromIndex:comma.location + 1];
        NSData *raw = [[[NSData alloc] initWithBase64EncodedString:b64 options:NSDataBase64DecodingIgnoreUnknownCharacters] autorelease];
        NSImage *img = raw ? [[[NSImage alloc] initWithData:raw] autorelease] : nil;
        if (img) {
            if ([cache count] > 48) [cache removeAllObjects];
            [cache setObject:img forKey:src];
        }
        return img;
    }
    NSString *resolved = lmResolveAppAssetPath(appDir, src);
    if (!resolved) return nil;
    struct stat st;
    time_t mt = (stat([resolved UTF8String], &st) == 0) ? st.st_mtime : 0;
    NSString *ckey = [NSString stringWithFormat:@"%@#%lld", resolved, (long long)mt];
    NSImage *cached = [cache objectForKey:ckey];
    if (cached) return cached;
    NSImage *img = [[[NSImage alloc] initWithContentsOfFile:resolved] autorelease];
    if (img) {
        if ([cache count] > 48) [cache removeAllObjects];
        [cache setObject:img forKey:ckey];
    }
    return img;
}

static NSImage *lmRenderPopplerPageToImage(PopplerPage *page, CGFloat targetWidthPx, CGFloat targetHeightPx, BOOL whitePaper) {
    if (!page || targetWidthPx < 2 || targetHeightPx < 2) return nil;
    int pw = MAX(2, MIN(3200, (int)ceil(targetWidthPx)));
    int ph = MAX(2, MIN(4096, (int)ceil(targetHeightPx)));
    double docW = 0, docH = 0;
    poppler_page_get_size(page, &docW, &docH);
    if (docW < 1.0 || docH < 1.0) return nil;

    cairo_surface_t *surf = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, pw, ph);
    if (cairo_surface_status(surf) != CAIRO_STATUS_SUCCESS) {
        cairo_surface_destroy(surf);
        return nil;
    }
    cairo_t *cr = cairo_create(surf);
    if (whitePaper) {
        cairo_set_source_rgb(cr, 1.0, 1.0, 1.0);
        cairo_paint(cr);
    }
    cairo_scale(cr, (double)pw / docW, (double)ph / docH);
    poppler_page_render(page, cr);
    cairo_destroy(cr);
    cairo_surface_flush(surf);

    const unsigned char *src = cairo_image_surface_get_data(surf);
    int stride = cairo_image_surface_get_stride(surf);
    NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL
                      pixelsWide:pw
                      pixelsHigh:ph
                   bitsPerSample:8
                 samplesPerPixel:4
                        hasAlpha:YES
                        isPlanar:NO
                  colorSpaceName:NSCalibratedRGBColorSpace
                     bytesPerRow:pw * 4
                    bitsPerPixel:32] autorelease];
    unsigned char *dst = [rep bitmapData];
    if (dst && src) {
        for (int y = 0; y < ph; y++) {
            const uint32_t *srow = (const uint32_t *)(src + (size_t)y * (size_t)stride);
            unsigned char *drow = dst + (size_t)y * (size_t)(pw * 4);
            for (int x = 0; x < pw; x++) {
                uint32_t px = srow[x];
                unsigned char a = (unsigned char)((px >> 24) & 0xff);
                unsigned char r = (unsigned char)((px >> 16) & 0xff);
                unsigned char g = (unsigned char)((px >> 8) & 0xff);
                unsigned char b = (unsigned char)(px & 0xff);
                if (a > 0 && a < 255) {
                    r = (unsigned char)MIN(255, ((unsigned)r * 255u) / a);
                    g = (unsigned char)MIN(255, ((unsigned)g * 255u) / a);
                    b = (unsigned char)MIN(255, ((unsigned)b * 255u) / a);
                }
                drow[x * 4 + 0] = r;
                drow[x * 4 + 1] = g;
                drow[x * 4 + 2] = b;
                drow[x * 4 + 3] = a;
            }
        }
    }
    cairo_surface_destroy(surf);
    NSImage *img = [[[NSImage alloc] initWithSize:NSMakeSize(pw, ph)] autorelease];
    [img addRepresentation:rep];
    return img;
}

// ============================================================================
// LMAppCardGridView: Responsive Visual Card Grid & Flip-Card Deck
// ============================================================================

@interface LMAppCardGridView : NSView {
    NSMutableArray *items;
    NSString *selectedKey;
    NSString *gridLabel;
    NSString *layoutMode; // @"grid" or @"deck"
    NSInteger explicitColumns;
    NSString *clickAction;
    NSString *selectAction;
    NSString *flipAction;
    NSString *selectedBindKey;
    NSString *appDir;
    NSString *nodeID;
    id appOwner;
    NSMutableDictionary *imageCache;
    NSMutableDictionary *localFlipped;
    NSMutableDictionary *flipAnimStart;
    NSInteger hoveredIndex;
    NSTimer *flipFallbackTimer;
}
@property (nonatomic, assign) id appOwner;
@property (nonatomic, copy) NSString *appDir;
@property (nonatomic, copy) NSString *gridLabel;
@property (nonatomic, copy) NSString *layoutMode;
@property (nonatomic, assign) NSInteger explicitColumns;
@property (nonatomic, copy) NSString *clickAction;
@property (nonatomic, copy) NSString *selectAction;
@property (nonatomic, copy) NSString *flipAction;
@property (nonatomic, copy) NSString *selectedBindKey;
@property (nonatomic, copy) NSString *nodeID;
- (void)updateItems:(NSArray *)newItems selected:(NSString *)sel;
- (CGFloat)preferredHeightForWidth:(CGFloat)w;
@end

@implementation LMAppCardGridView
@synthesize appOwner, appDir, gridLabel, layoutMode, explicitColumns;
@synthesize clickAction, selectAction, flipAction, selectedBindKey, nodeID;

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        items = [NSMutableArray new];
        imageCache = [NSMutableDictionary new];
        localFlipped = [NSMutableDictionary new];
        flipAnimStart = [NSMutableDictionary new];
        hoveredIndex = -1;
        layoutMode = [@"grid" copy];
    }
    return self;
}

- (void)dealloc {
    [flipFallbackTimer invalidate]; flipFallbackTimer = nil;
    [items release]; [selectedKey release]; [gridLabel release]; [layoutMode release];
    [clickAction release]; [selectAction release]; [flipAction release];
    [selectedBindKey release]; [appDir release]; [nodeID release];
    [imageCache release]; [localFlipped release]; [flipAnimStart release];
    [super dealloc];
}

- (BOOL)isDeckMode {
    return [layoutMode isEqualToString:@"deck"];
}

- (NSUInteger)deckIndex {
    if (![items count]) return 0;
    for (NSUInteger i = 0; i < [items count]; i++) {
        if ([rowKeyForEntry([items objectAtIndex:i], i) isEqualToString:selectedKey ?: @""]) return i;
    }
    return 0;
}

- (NSInteger)columnCountForWidth:(CGFloat)w {
    if ([self isDeckMode]) return 1;
    NSInteger cols = explicitColumns;
    if (cols <= 0) {
        if (w < 410.0) cols = 1;
        else if (w < 680.0) cols = 2;
        else if (w < 980.0) cols = 3;
        else cols = 4;
    }
    while (cols > 1 && ((w - 12.0 * (cols - 1)) / (CGFloat)cols) < 164.0) cols--;
    return MAX(1, cols);
}

- (CGFloat)cardHeightForWidth:(CGFloat)cardW {
    if ([self isDeckMode]) return MAX(280.0, MIN(440.0, floor(cardW * 0.66) + 56.0 * gAppTextScale));
    return floor(168.0 + 48.0 * gAppTextScale);
}

- (CGFloat)preferredHeightForWidth:(CGFloat)w {
    CGFloat headerH = [gridLabel length] ? ceil(22.0 * gAppTextScale) : 0.0;
    if ([self isDeckMode]) {
        CGFloat cardW = MIN(540.0, MAX(220.0, w - 16.0));
        return headerH + [self cardHeightForWidth:cardW] + 58.0;
    }
    NSUInteger count = [items count];
    if (!count) return headerH + 120.0;
    NSInteger cols = [self columnCountForWidth:w];
    CGFloat gap = 12.0;
    CGFloat cardW = MAX(140.0, floor((w - gap * (cols - 1)) / (CGFloat)cols));
    CGFloat cardH = [self cardHeightForWidth:cardW];
    NSUInteger rows = (count + (NSUInteger)cols - 1) / (NSUInteger)cols;
    return headerH + (CGFloat)rows * cardH + (CGFloat)(rows > 0 ? rows - 1 : 0) * gap + 8.0;
}

- (NSRect)rectForCardAtIndex:(NSUInteger)idx inWidth:(CGFloat)w {
    CGFloat headerH = [gridLabel length] ? ceil(22.0 * gAppTextScale) : 0.0;
    if ([self isDeckMode]) {
        CGFloat cardW = MIN(540.0, MAX(220.0, w - 16.0));
        CGFloat cardH = [self cardHeightForWidth:cardW];
        CGFloat x = floor((w - cardW) * 0.5);
        return NSMakeRect(x, headerH + 4.0, cardW, cardH);
    }
    NSInteger cols = [self columnCountForWidth:w];
    CGFloat gap = 12.0;
    CGFloat cardW = MAX(140.0, floor((w - gap * (cols - 1)) / (CGFloat)cols));
    CGFloat cardH = [self cardHeightForWidth:cardW];
    NSUInteger r = idx / (NSUInteger)cols;
    NSUInteger c = idx % (NSUInteger)cols;
    return NSMakeRect((CGFloat)c * (cardW + gap), headerH + (CGFloat)r * (cardH + gap), cardW, cardH);
}

- (void)scheduleFlipFrame {
    if (![flipAnimStart count]) {
        [flipFallbackTimer invalidate]; flipFallbackTimer = nil;
        return;
    }
    NSWindow *w = [self window];
    GSDisplayServer *srv = GSCurrentServer();
    if (w && [w windowNumber] > 0 && [srv respondsToSelector:@selector(lumenRedraw:atFrameOfWindow:)] &&
        [srv lumenRedraw:self atFrameOfWindow:(int)[w windowNumber]]) {
        return;
    }
    if (!flipFallbackTimer) {
        flipFallbackTimer = [NSTimer scheduledTimerWithTimeInterval:0.016
                                                             target:self
                                                           selector:@selector(flipTimerTick:)
                                                           userInfo:nil
                                                            repeats:YES];
    }
}

- (void)flipTimerTick:(NSTimer *)t {
    (void)t;
    if (![flipAnimStart count]) {
        [flipFallbackTimer invalidate]; flipFallbackTimer = nil;
        return;
    }
    [self setNeedsDisplay:YES];
}

- (void)triggerFlipAnimationForKey:(NSString *)k {
    if (![k length] || LMReducedMotion()) return;
    [flipAnimStart setObject:[NSNumber numberWithDouble:LMMotionNow()] forKey:k];
    [self setNeedsDisplay:YES];
    [self scheduleFlipFrame];
}

- (BOOL)isFlippedForItem:(NSDictionary *)it key:(NSString *)k {
    if ([it objectForKey:@"flipped"] != nil) return jBool(it, @"flipped", NO);
    return [[localFlipped objectForKey:k] boolValue];
}

- (BOOL)hasBackForItem:(NSDictionary *)it {
    return [jStr(it, @"back_title") length] > 0 || [jStr(it, @"back_body") length] > 0;
}

- (void)updateItems:(NSArray *)newItems selected:(NSString *)sel {
    // Detect state-driven flip transitions so animations trigger smoothly.
    NSMutableDictionary *prevFlips = [NSMutableDictionary dictionary];
    for (NSUInteger i = 0; i < [items count]; i++) {
        id old = [items objectAtIndex:i];
        if ([old isKindOfClass:[NSDictionary class]]) {
            NSString *ok = rowKeyForEntry(old, i);
            [prevFlips setObject:[NSNumber numberWithBool:[self isFlippedForItem:old key:ok]] forKey:ok];
        }
    }
    [items removeAllObjects];
    for (id it in (newItems ?: [NSArray array])) {
        if ([it isKindOfClass:[NSDictionary class]]) [items addObject:it];
        else [items addObject:[NSDictionary dictionaryWithObject:[it description] ?: @"" forKey:@"title"]];
    }
    [selectedKey release];
    selectedKey = [(sel ?: @"") copy];
    if (![selectedKey length] && [items count] && [self isDeckMode]) {
        [selectedKey release];
        selectedKey = [rowKeyForEntry([items objectAtIndex:0], 0) copy];
    }
    for (NSUInteger i = 0; i < [items count]; i++) {
        NSDictionary *it = [items objectAtIndex:i];
        NSString *k = rowKeyForEntry(it, i);
        NSNumber *prev = [prevFlips objectForKey:k];
        if (prev && [prev boolValue] != [self isFlippedForItem:it key:k]) {
            [self triggerFlipAnimationForKey:k];
        }
    }
    NSScrollView *sv = [self enclosingScrollView];
    CGFloat w = sv ? MAX(160.0, [sv contentSize].width) : NSWidth([self bounds]);
    CGFloat h = MAX(sv ? [sv contentSize].height : 120.0, [self preferredHeightForWidth:w]);
    if (fabs(NSHeight([self frame]) - h) > 1.0 || fabs(NSWidth([self frame]) - w) > 1.0) {
        [self setFrameSize:NSMakeSize(w, h)];
    }
    [self setNeedsDisplay:YES];
}

- (NSString *)accessibilityLabel {
    if ([self isDeckMode] && [items count]) {
        NSUInteger idx = [self deckIndex];
        NSDictionary *it = [items objectAtIndex:idx];
        NSString *k = rowKeyForEntry(it, idx);
        BOOL fl = [self isFlippedForItem:it key:k];
        NSString *t = fl && [jStr(it, @"back_title") length] ? jStr(it, @"back_title") : rowTitleForDict(it);
        return [NSString stringWithFormat:@"%@, card %lu of %lu: %@",
            gridLabel ?: @"Card deck", (unsigned long)(idx + 1), (unsigned long)[items count], t];
    }
    return [NSString stringWithFormat:@"%@ (%lu cards)", gridLabel ?: @"Cards", (unsigned long)[items count]];
}

- (void)activateIndex:(NSUInteger)idx toggleFlip:(BOOL)wantsFlip {
    if (idx >= [items count]) return;
    NSDictionary *it = [items objectAtIndex:idx];
    NSString *k = rowKeyForEntry(it, idx);
    [selectedKey release]; selectedKey = [k copy];
    if (appOwner && [selectedBindKey length]) {
        [appOwner performSelector:@selector(setStateKey:value:) withObject:selectedBindKey withObject:k];
    }
    BOOL hasBack = [self hasBackForItem:it];
    if (wantsFlip && hasBack) {
        BOOL nextFlip = ![self isFlippedForItem:it key:k];
        if ([it objectForKey:@"flipped"] == nil) {
            [localFlipped setObject:[NSNumber numberWithBool:nextFlip] forKey:k];
            [self triggerFlipAnimationForKey:k];
        }
        if (appOwner && [flipAction length]) {
            NSDictionary *args = [NSDictionary dictionaryWithObjectsAndKeys:
                k, @"key", k, @"id",
                [NSNumber numberWithBool:nextFlip], @"flipped",
                nodeID ?: @"", @"source_id", nil];
            [appOwner performSelector:@selector(dispatchActionNamed:args:) withObject:flipAction withObject:args];
            [self setNeedsDisplay:YES];
            return;
        }
    }
    NSString *act = [clickAction length] ? clickAction : selectAction;
    if (appOwner && [act length]) {
        NSDictionary *args = [NSDictionary dictionaryWithObjectsAndKeys:
            k, @"key", k, @"id",
            [NSNumber numberWithUnsignedInteger:idx], @"index",
            nodeID ?: @"", @"source_id", nil];
        [appOwner performSelector:@selector(dispatchActionNamed:args:) withObject:act withObject:args];
    }
    [self setNeedsDisplay:YES];
}

- (void)stepDeckBy:(NSInteger)delta {
    if (![items count]) return;
    NSInteger cur = (NSInteger)[self deckIndex];
    NSInteger n = (NSInteger)[items count];
    NSInteger nxt = (cur + delta + n) % n;
    [self activateIndex:(NSUInteger)nxt toggleFlip:NO];
}

- (void)deckButtonRectsIn:(NSRect)cardR prev:(NSRect *)prevR flip:(NSRect *)flipR next:(NSRect *)nextR {
    CGFloat btnY = NSMaxY(cardR) + 12.0;
    CGFloat btnH = MAX(36.0, ceil(30.0 * gAppTextScale));
    CGFloat prevW = 96.0, nextW = 96.0, flipW = 112.0;
    CGFloat midX = NSMidX(cardR);
    if (prevR) *prevR = NSMakeRect(NSMinX(cardR), btnY, prevW, btnH);
    if (flipR) *flipR = NSMakeRect(floor(midX - flipW * 0.5), btnY, flipW, btnH);
    if (nextR) *nextR = NSMakeRect(NSMaxX(cardR) - nextW, btnY, nextW, btnH);
}

- (void)mouseDown:(NSEvent *)event {
    [[self window] makeFirstResponder:self];
    NSPoint pt = [self convertPoint:[event locationInWindow] fromView:nil];
    CGFloat w = NSWidth([self bounds]);
    if ([self isDeckMode]) {
        if (![items count]) return;
        NSUInteger idx = [self deckIndex];
        NSRect cardR = [self rectForCardAtIndex:idx inWidth:w];
        NSRect prevR, flipR, nextR;
        [self deckButtonRectsIn:cardR prev:&prevR flip:&flipR next:&nextR];
        if ([items count] > 1 && NSPointInRect(pt, prevR)) { [self stepDeckBy:-1]; return; }
        if ([items count] > 1 && NSPointInRect(pt, nextR)) { [self stepDeckBy:1]; return; }
        NSDictionary *it = [items objectAtIndex:idx];
        if ([self hasBackForItem:it] && (NSPointInRect(pt, flipR) || NSPointInRect(pt, cardR))) {
            [self activateIndex:idx toggleFlip:YES];
            return;
        }
        if (NSPointInRect(pt, cardR)) {
            [self activateIndex:idx toggleFlip:NO];
        }
        return;
    }
    for (NSUInteger i = 0; i < [items count]; i++) {
        if (NSPointInRect(pt, [self rectForCardAtIndex:i inWidth:w])) {
            BOOL hasBack = [self hasBackForItem:[items objectAtIndex:i]];
            [self activateIndex:i toggleFlip:hasBack];
            return;
        }
    }
}

- (void)keyDown:(NSEvent *)event {
    if (![items count]) { [super keyDown:event]; return; }
    NSString *chars = [event charactersIgnoringModifiers];
    unichar ch = [chars length] ? [chars characterAtIndex:0] : 0;
    NSUInteger idx = [self deckIndex];
    if (ch == NSLeftArrowFunctionKey) { [self stepDeckBy:-1]; return; }
    if (ch == NSRightArrowFunctionKey) { [self stepDeckBy:1]; return; }
    if (ch == NSUpArrowFunctionKey && ![self isDeckMode]) {
        NSInteger cols = [self columnCountForWidth:NSWidth([self bounds])];
        [self stepDeckBy:-cols];
        return;
    }
    if (ch == NSDownArrowFunctionKey && ![self isDeckMode]) {
        NSInteger cols = [self columnCountForWidth:NSWidth([self bounds])];
        [self stepDeckBy:cols];
        return;
    }
    if (ch == ' ' || ch == '\r' || ch == '\n') {
        BOOL hasBack = [self hasBackForItem:[items objectAtIndex:idx]];
        [self activateIndex:idx toggleFlip:hasBack];
        return;
    }
    [super keyDown:event];
}

- (void)drawCardItem:(NSDictionary *)it index:(NSUInteger)idx inRect:(NSRect)origR palette:(LMPalette)p {
    NSString *k = rowKeyForEntry(it, idx);
    BOOL isSel = [k isEqualToString:selectedKey ?: @""];
    BOOL flipped = [self isFlippedForItem:it key:k];
    BOOL hasBack = [self hasBackForItem:it];

    // Optional smooth flip compression along horizontal center.
    NSRect r = origR;
    NSNumber *animT0 = [flipAnimStart objectForKey:k];
    if (animT0) {
        double dt = LMMotionNow() - [animT0 doubleValue];
        double dur = 0.24;
        if (dt >= dur) {
            [flipAnimStart removeObjectForKey:k];
        } else {
            double u = dt / dur;
            double sx = fabs(cos(u * M_PI));
            CGFloat nw = MAX(8.0, NSWidth(origR) * (CGFloat)sx);
            r = NSMakeRect(NSMidX(origR) - nw * 0.5, NSMinY(origR), nw, NSHeight(origR));
            if (u < 0.5) flipped = !flipped; // Show prior face during first half of flip
        }
    }

    NSRect b = NSInsetRect(r, 0.5, 0.5);
    NSBezierPath *card = [NSBezierPath bezierPathWithRoundedRect:b xRadius:LMRadiusPlate yRadius:LMRadiusPlate];

    unsigned int customHex = 0;
    BOOL hasCustomColor = lmParseHexColor24(jStr(it, @"color"), &customHex);
    NSString *tone = jStr(it, @"tone");
    BOOL hasTone = ([tone isEqualToString:@"danger"] || [tone isEqualToString:@"warning"] ||
                    [tone isEqualToString:@"success"] || [tone isEqualToString:@"accent"]);
    unsigned int accentHex = hasCustomColor ? customHex : (hasTone ? ([tone isEqualToString:@"danger"] ? p.critical :
                                                                     [tone isEqualToString:@"warning"] ? p.warning :
                                                                     [tone isEqualToString:@"success"] ? p.success : p.accentFill)
                                                                  : p.accentFill);

    [LMRawColor(p.controlBg) setFill];
    [card fill];

    // Subtle tinted backdrop when flipped or when card has a mood color.
    if (flipped) {
        [[LMRawColor(accentHex) colorWithAlphaComponent:p.dark ? 0.22 : 0.12] setFill];
        [card fill];
    } else if (hasCustomColor || hasTone) {
        [[LMRawColor(accentHex) colorWithAlphaComponent:p.dark ? 0.10 : 0.05] setFill];
        [card fill];
    }

    [LMRawColor(isSel ? p.accentFocus : p.border) setStroke];
    [card setLineWidth:isSel ? LMStrokeFocus : LMStrokeRule];
    [card stroke];

    BOOL deck = [self isDeckMode];
    CGFloat pad = deck ? 20.0 : 12.0;

    if (flipped && hasBack) {
        // Back face: clean reveal card
        NSString *bt = [jStr(it, @"back_title") length] ? jStr(it, @"back_title") : rowTitleForDict(it);
        NSString *bb = jStr(it, @"back_body");
        NSDictionary *ta = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight((deck ? 24.0 : 16.0) * gAppTextScale, 600), NSFontAttributeName,
            LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
        NSDictionary *ba = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight((deck ? 17.0 : 13.5) * gAppTextScale, 400), NSFontAttributeName,
            LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
        CGFloat titleH = ceil((deck ? 32.0 : 22.0) * gAppTextScale);
        [bt drawInRect:NSMakeRect(NSMinX(b) + pad, NSMinY(b) + pad, MAX(0, NSWidth(b) - pad * 2), titleH * 2) withAttributes:ta];
        [bb drawInRect:NSMakeRect(NSMinX(b) + pad, NSMinY(b) + pad + titleH + 10.0, MAX(0, NSWidth(b) - pad * 2), MAX(0, NSHeight(b) - pad * 2 - titleH - 30.0)) withAttributes:ba];
        NSDictionary *ha = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(11.5 * gAppTextScale, 500), NSFontAttributeName,
            LMRawColor(p.accentText), NSForegroundColorAttributeName, nil];
        [@"Tap to flip back" drawInRect:NSMakeRect(NSMinX(b) + pad, NSMaxY(b) - 24.0 * gAppTextScale, MAX(0, NSWidth(b) - pad * 2), 18.0 * gAppTextScale) withAttributes:ha];
        return;
    }

    // Front face: cover photo OR expressive tinted emoji hero header
    CGFloat heroH = floor(NSHeight(b) * (deck ? 0.50 : 0.48));
    NSRect heroR = NSMakeRect(NSMinX(b) + 1.0, NSMinY(b) + 1.0, MAX(0, NSWidth(b) - 2.0), MAX(44.0, heroH));
    NSImage *img = lmLoadAppImageCached(appDir, jStr(it, @"image"), imageCache);

    [NSGraphicsContext saveGraphicsState];
    [[NSBezierPath bezierPathWithRoundedRect:b xRadius:LMRadiusPlate yRadius:LMRadiusPlate] addClip];
    NSRectClip(heroR);
    if (img && [img size].width > 0 && [img size].height > 0) {
        // Aspect-fill cover crop
        NSSize isz = [img size];
        CGFloat sc = MAX(NSWidth(heroR) / isz.width, NSHeight(heroR) / isz.height);
        CGFloat dw = isz.width * sc, dh = isz.height * sc;
        NSRect dest = NSMakeRect(NSMidX(heroR) - dw * 0.5, NSMidY(heroR) - dh * 0.5, dw, dh);
        [img drawInRect:dest fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1.0 respectFlipped:YES hints:nil];
    } else {
        unsigned int heroBg = LMMixHex(p.controlBg, accentHex, p.dark ? 0.30 : 0.16);
        [LMRawColor(heroBg) setFill];
        NSRectFill(heroR);
        NSString *emoji = jStr(it, @"emoji");
        if (![emoji length]) emoji = @"✦";
        NSDictionary *ea = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(deck ? 54.0 : 34.0, 400), NSFontAttributeName,
            LMRawColor(LMEnsureContrast(accentHex, heroBg, p.dark, 3.0)), NSForegroundColorAttributeName, nil];
        NSSize es = [emoji sizeWithAttributes:ea];
        [emoji drawAtPoint:NSMakePoint(floor(NSMidX(heroR) - es.width * 0.5), floor(NSMidY(heroR) - es.height * 0.5)) withAttributes:ea];
    }
    [NSGraphicsContext restoreGraphicsState];

    // Badge pill in top-right corner (contrast-checked opaque plate)
    NSString *badge = jStr(it, @"badge");
    if ([badge length]) {
        unsigned int pillBg = LMAccentForWhiteText(accentHex);
        NSDictionary *bga = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(11.5 * gAppTextScale, 600), NSFontAttributeName,
            LMRawColor(0xffffff), NSForegroundColorAttributeName, nil];
        NSSize bs = [badge sizeWithAttributes:bga];
        CGFloat pw = MIN(NSWidth(b) - 20.0, ceil(bs.width) + 16.0);
        CGFloat ph = ceil(bs.height) + 6.0;
        NSRect pr = NSMakeRect(NSMaxX(b) - pw - 10.0, NSMinY(b) + 10.0, pw, ph);
        [LMRawColor(pillBg) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:pr xRadius:ph * 0.5 yRadius:ph * 0.5] fill];
        [badge drawInRect:NSMakeRect(NSMinX(pr) + 8.0, NSMinY(pr) + 3.0, pw - 16.0, ph - 4.0) withAttributes:bga];
    }

    // Front text body
    CGFloat ty = NSMaxY(heroR) + (deck ? 14.0 : 10.0);
    NSString *title = rowTitleForDict(it);
    NSString *sub = rowDetailForDict(it);
    NSDictionary *ta = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight((deck ? 22.0 : 15.0) * gAppTextScale, 600), NSFontAttributeName,
        LMRawColor(p.ink), NSForegroundColorAttributeName, nil];
    NSDictionary *sa = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight((deck ? 15.0 : 12.5) * gAppTextScale, 400), NSFontAttributeName,
        LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
    CGFloat th = ceil((deck ? 28.0 : 20.0) * gAppTextScale);
    [title drawInRect:NSMakeRect(NSMinX(b) + pad, ty, MAX(0, NSWidth(b) - pad * 2), th * 1.4) withAttributes:ta];
    if ([sub length]) {
        [sub drawInRect:NSMakeRect(NSMinX(b) + pad, ty + th + 4.0, MAX(0, NSWidth(b) - pad * 2), MAX(0, NSMaxY(b) - (ty + th + 10.0))) withAttributes:sa];
    }
    if (hasBack) {
        NSDictionary *ha = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(11.0 * gAppTextScale, 500), NSFontAttributeName,
            LMRawColor(p.accentText), NSForegroundColorAttributeName, nil];
        [@"Tap to flip" drawInRect:NSMakeRect(NSMinX(b) + pad, NSMaxY(b) - 20.0 * gAppTextScale, MAX(0, NSWidth(b) - pad * 2), 16.0 * gAppTextScale) withAttributes:ha];
    }
}

- (void)drawPillButton:(NSString *)title inRect:(NSRect)r primary:(BOOL)prim palette:(LMPalette)p {
    NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 0.5, 0.5) xRadius:NSHeight(r) * 0.5 yRadius:NSHeight(r) * 0.5];
    [LMRawColor(prim ? p.accentFill : p.buttonBg) setFill];
    [bp fill];
    [LMRawColor(prim ? p.accentFill : p.buttonBorder) setStroke];
    [bp setLineWidth:LMStrokeRule];
    [bp stroke];
    NSDictionary *a = [NSDictionary dictionaryWithObjectsAndKeys:
        LMFontWeight(13.5 * gAppTextScale, 600), NSFontAttributeName,
        LMRawColor(prim ? p.onAccent : p.ink), NSForegroundColorAttributeName, nil];
    NSSize ts = [title sizeWithAttributes:a];
    [title drawAtPoint:NSMakePoint(floor(NSMidX(r) - ts.width * 0.5), floor(NSMidY(r) - ts.height * 0.5)) withAttributes:a];
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    CGFloat w = NSWidth([self bounds]);
    if ([gridLabel length]) {
        NSDictionary *ha = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(12.5 * gAppTextScale, 600), NSFontAttributeName,
            LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
        NSString *hdr = [self isDeckMode] && [items count]
            ? [NSString stringWithFormat:@"%@  ·  %lu of %lu", gridLabel, (unsigned long)([self deckIndex] + 1), (unsigned long)[items count]]
            : gridLabel;
        [hdr drawInRect:NSMakeRect(2, 2, MAX(0, w - 4), ceil(20.0 * gAppTextScale)) withAttributes:ha];
    }
    if (![items count]) {
        NSDictionary *ea = [NSDictionary dictionaryWithObjectsAndKeys:
            LMFontWeight(14.0 * gAppTextScale, 400), NSFontAttributeName,
            LMRawColor(p.muted), NSForegroundColorAttributeName, nil];
        [@"No cards yet" drawAtPoint:NSMakePoint(12, 34) withAttributes:ea];
        return;
    }
    if ([self isDeckMode]) {
        NSUInteger idx = [self deckIndex];
        NSRect cardR = [self rectForCardAtIndex:idx inWidth:w];
        NSDictionary *it = [items objectAtIndex:idx];
        [self drawCardItem:it index:idx inRect:cardR palette:p];
        NSRect prevR, flipR, nextR;
        [self deckButtonRectsIn:cardR prev:&prevR flip:&flipR next:&nextR];
        if ([items count] > 1) {
            [self drawPillButton:@"‹ Prev" inRect:prevR primary:NO palette:p];
            [self drawPillButton:@"Next ›" inRect:nextR primary:NO palette:p];
        }
        if ([self hasBackForItem:it]) {
            [self drawPillButton:@"Flip Card" inRect:flipR primary:YES palette:p];
        }
    } else {
        for (NSUInteger i = 0; i < [items count]; i++) {
            NSRect r = [self rectForCardAtIndex:i inWidth:w];
            if (!NSIntersectsRect(r, dirty)) continue;
            [self drawCardItem:[items objectAtIndex:i] index:i inRect:r palette:p];
        }
    }
    if ([flipAnimStart count]) [self scheduleFlipFrame];
}
@end

// ============================================================================
// LMAppCelebrateOverlay: Bounded Display-Paced Confetti / Stars / Sparkles
// ============================================================================

typedef struct {
    CGFloat x, y, vx, vy, size, angle, vrot;
    unsigned int hex;
} LMParticle;

enum { LMMaxParticles = 48 };

@interface LMAppCelebrateOverlay : NSView {
    LMParticle particles[LMMaxParticles];
    NSString *style;
    NSTimeInterval startTime;
    NSTimeInterval lastTick;
    BOOL running;
    NSTimer *fallbackTimer;
}
- (void)triggerStyle:(NSString *)st;
- (void)stopNow;
@end

@implementation LMAppCelebrateOverlay
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point { (void)point; return nil; }

- (void)dealloc {
    [self stopNow];
    [style release];
    [super dealloc];
}

- (void)stopNow {
    running = NO;
    [fallbackTimer invalidate]; fallbackTimer = nil;
    [self setHidden:YES];
}

- (void)scheduleNextFrame {
    if (!running) return;
    NSWindow *w = [self window];
    GSDisplayServer *srv = GSCurrentServer();
    if (w && [w windowNumber] > 0 && [srv respondsToSelector:@selector(lumenRedraw:atFrameOfWindow:)] &&
        [srv lumenRedraw:self atFrameOfWindow:(int)[w windowNumber]]) {
        return;
    }
    if (!fallbackTimer) {
        fallbackTimer = [NSTimer scheduledTimerWithTimeInterval:0.016
                                                         target:self
                                                       selector:@selector(tickTimer:)
                                                       userInfo:nil
                                                        repeats:YES];
    }
}

- (void)tickTimer:(NSTimer *)t {
    (void)t;
    if (!running) { [self stopNow]; return; }
    [self setNeedsDisplay:YES];
}

- (void)triggerStyle:(NSString *)st {
    if (LMReducedMotion()) { [self stopNow]; return; }
    [style release];
    style = [([st length] ? st : @"confetti") copy];
    NSRect b = [self bounds];
    CGFloat cx = NSWidth(b) * 0.5;
    CGFloat cy = MAX(60.0, NSHeight(b) * 0.28);
    static const unsigned int colors[] = {
        0xD63384, 0x7950F2, 0x4263EB, 0x12B886, 0xF59F00, 0xFA5252, 0x22B8CF
    };
    unsigned int seed = (unsigned int)(LMMotionNow() * 100000.0);
    for (int i = 0; i < LMMaxParticles; i++) {
        seed = seed * 1103515245u + 12345u;
        double ang = ((double)(seed % 3600) / 3600.0) * 2.0 * M_PI;
        seed = seed * 1103515245u + 12345u;
        double spd = 140.0 + (double)(seed % 260);
        particles[i].x = cx + (CGFloat)((int)(seed % 80) - 40);
        particles[i].y = cy + (CGFloat)((int)((seed >> 4) % 40) - 20);
        particles[i].vx = (CGFloat)(cos(ang) * spd);
        particles[i].vy = (CGFloat)(sin(ang) * spd - 150.0);
        particles[i].size = (CGFloat)(7.0 + (seed % 7));
        particles[i].angle = (CGFloat)(ang);
        particles[i].vrot = (CGFloat)(((int)(seed % 14) - 7) * 0.9);
        particles[i].hex = colors[(size_t)i % (sizeof(colors) / sizeof(colors[0]))];
    }
    startTime = LMMotionNow();
    lastTick = startTime;
    running = YES;
    [self setHidden:NO];
    [self setNeedsDisplay:YES];
    [self scheduleNextFrame];
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    if (!running) return;
    NSTimeInterval now = LMMotionNow();
    double elapsed = now - startTime;
    double dur = 1.65;
    if (elapsed >= dur) {
        [self stopNow];
        return;
    }
    double dt = MIN(0.05, MAX(0.0, now - lastTick));
    lastTick = now;
    CGFloat alpha = (elapsed > dur * 0.65) ? (CGFloat)MAX(0.0, 1.0 - (elapsed - dur * 0.65) / (dur * 0.35)) : 1.0;

    for (int i = 0; i < LMMaxParticles; i++) {
        LMParticle *pt = &particles[i];
        pt->x += pt->vx * (CGFloat)dt;
        pt->y += pt->vy * (CGFloat)dt;
        pt->vy += 420.0 * (CGFloat)dt;
        pt->vx *= (CGFloat)pow(0.985, dt * 60.0);
        pt->angle += pt->vrot * (CGFloat)dt;

        [[LMRawColor(pt->hex) colorWithAlphaComponent:alpha] setFill];
        [NSGraphicsContext saveGraphicsState];
        NSAffineTransform *xf = [NSAffineTransform transform];
        [xf translateXBy:pt->x yBy:pt->y];
        [xf rotateByRadians:pt->angle];
        [xf concat];
        CGFloat s = pt->size;
        if ([style isEqualToString:@"sparkles"]) {
            NSBezierPath *sp = [NSBezierPath bezierPath];
            [sp moveToPoint:NSMakePoint(0, -s)];
            [sp curveToPoint:NSMakePoint(s, 0) controlPoint1:NSMakePoint(s * 0.15, -s * 0.15) controlPoint2:NSMakePoint(s * 0.15, -s * 0.15)];
            [sp curveToPoint:NSMakePoint(0, s) controlPoint1:NSMakePoint(s * 0.15, s * 0.15) controlPoint2:NSMakePoint(s * 0.15, s * 0.15)];
            [sp curveToPoint:NSMakePoint(-s, 0) controlPoint1:NSMakePoint(-s * 0.15, s * 0.15) controlPoint2:NSMakePoint(-s * 0.15, s * 0.15)];
            [sp curveToPoint:NSMakePoint(0, -s) controlPoint1:NSMakePoint(-s * 0.15, -s * 0.15) controlPoint2:NSMakePoint(-s * 0.15, -s * 0.15)];
            [sp fill];
        } else if ([style isEqualToString:@"stars"]) {
            NSBezierPath *st = [NSBezierPath bezierPath];
            for (int k = 0; k < 10; k++) {
                double rad = (k % 2 == 0) ? s : s * 0.45;
                double a = (double)k * M_PI / 5.0 - M_PI * 0.5;
                NSPoint v = NSMakePoint((CGFloat)(cos(a) * rad), (CGFloat)(sin(a) * rad));
                if (k == 0) [st moveToPoint:v]; else [st lineToPoint:v];
            }
            [st closePath];
            [st fill];
        } else {
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(-s * 0.6, -s * 0.35, s * 1.2, s * 0.7) xRadius:2 yRadius:2] fill];
        }
        [NSGraphicsContext restoreGraphicsState];
    }
    [self scheduleNextFrame];
}
@end

// ============================================================================
// LMAppPDFPrintSource & LMAppHTMLView (Offline WeasyPrint + Poppler + LMPrint)
// ============================================================================

@interface LMAppPDFPrintSource : NSObject <LMPrintSource> {
    NSData *pdfData;
    NSString *jobTitle;
    PopplerDocument *doc;
}
- (id)initWithPDFData:(NSData *)data title:(NSString *)title;
@end

@implementation LMAppPDFPrintSource
- (id)initWithPDFData:(NSData *)data title:(NSString *)title {
    if ((self = [super init])) {
        pdfData = [data copy];
        jobTitle = [([title length] ? title : @"Document") copy];
        if ([pdfData length]) {
            GBytes *gb = g_bytes_new([pdfData bytes], [pdfData length]);
            doc = poppler_document_new_from_bytes(gb, NULL, NULL);
            g_bytes_unref(gb);
        }
    }
    return self;
}
- (void)dealloc {
    if (doc) g_object_unref(doc);
    [pdfData release];
    [jobTitle release];
    [super dealloc];
}
- (NSString *)printJobTitle { return jobTitle; }
- (NSUInteger)printPageCountForSettings:(LMPrintSettings *)settings {
    (void)settings;
    if (!doc) return 0;
    int n = poppler_document_get_n_pages(doc);
    return n > 0 ? (NSUInteger)n : 0;
}
- (void)drawPrintPage:(NSUInteger)oneBasedPage inRect:(NSRect)paperRect settings:(LMPrintSettings *)settings {
    (void)settings;
    if (!doc || oneBasedPage == 0) return;
    int idx = (int)(oneBasedPage - 1);
    if (idx >= poppler_document_get_n_pages(doc)) return;
    PopplerPage *page = poppler_document_get_page(doc, idx);
    if (!page) return;
    double pw = 0, ph = 0;
    poppler_page_get_size(page, &pw, &ph);
    if (pw > 1.0 && ph > 1.0) {
        CGFloat sx = NSWidth(paperRect) / (CGFloat)pw;
        CGFloat sy = NSHeight(paperRect) / (CGFloat)ph;
        CGFloat sc = MIN(sx, sy);
        CGFloat dw = floor((CGFloat)pw * sc);
        CGFloat dh = floor((CGFloat)ph * sc);
        NSRect dest = NSMakeRect(floor(NSMinX(paperRect) + (NSWidth(paperRect) - dw) * 0.5),
                                 floor(NSMinY(paperRect) + (NSHeight(paperRect) - dh) * 0.5),
                                 dw, dh);
        NSImage *img = lmRenderPopplerPageToImage(page, dw * 2.0, dh * 2.0, YES);
        if (img) {
            [img drawInRect:dest fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1.0 respectFlipped:YES hints:nil];
        }
    }
    g_object_unref(page);
}
@end

static NSData *lmRunWeasyPrintPDF(NSString *html, NSString *appDir, int width, BOOL printMode, BOOL dark) {
    if (![html length]) return nil;
    NSString *script = [resolveDesktopSDKDir() stringByAppendingPathComponent:@"lumen_app_html.py"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:script]) return nil;
    NSTask *task = [[[NSTask alloc] init] autorelease];
    [task setLaunchPath:@"/usr/bin/python3"];
    [task setArguments:[NSArray arrayWithObjects:
        @"-B", script, @"--render",
        appDir ?: @"",
        [NSString stringWithFormat:@"%d", MAX(240, width)],
        printMode ? @"print" : @"preview",
        dark ? @"1" : @"0",
        nil]];
    NSPipe *inP = [NSPipe pipe];
    NSPipe *outP = [NSPipe pipe];
    NSPipe *errP = [NSPipe pipe];
    [task setStandardInput:inP];
    [task setStandardOutput:outP];
    [task setStandardError:errP];
    @try {
        [task launch];
        [[inP fileHandleForWriting] writeData:[html dataUsingEncoding:NSUTF8StringEncoding]];
        [[inP fileHandleForWriting] closeFile];
        NSData *out = [[outP fileHandleForReading] readDataToEndOfFile];
        LMTaskEnded(task);
        if ([task terminationStatus] == 0 && [out length] > 8) {
            const char *bytes = [out bytes];
            if (memcmp(bytes, "%PDF-", 5) == 0) return out;
        }
    } @catch (NSException *ex) {
        (void)ex;
    }
    return nil;
}

@interface LMAppHTMLPageView : NSView {
    NSImage *pageImage;
}
- (void)setPageImage:(NSImage *)img;
@end
@implementation LMAppHTMLPageView
- (BOOL)isFlipped { return YES; }
- (void)dealloc { [pageImage release]; [super dealloc]; }
- (void)setPageImage:(NSImage *)img {
    if (pageImage == img) return;
    [pageImage release];
    pageImage = [img retain];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    LMPalette p = LMPaletteCurrent();
    [LMRawColor(p.canvas) setFill];
    NSRectFill([self bounds]);
    if (pageImage) {
        NSSize sz = [pageImage size];
        CGFloat scale = ([[self window] backingScaleFactor] > 1.0) ? 2.0 : 1.0;
        CGFloat lw = sz.width / scale;
        CGFloat lh = sz.height / scale;
        [pageImage drawInRect:NSMakeRect(0, 0, lw, lh)
                     fromRect:NSZeroRect
                    operation:NSCompositeSourceOver
                     fraction:1.0
               respectFlipped:YES
                        hints:nil];
    }
}
@end

@interface LMAppHTMLView : LMScrollView {
    NSString *appDir;
    NSString *lastHTML;
    NSString *lastURL;
    int lastWidth;
    BOOL lastDark;
    NSUInteger renderGen;
    LMAppHTMLPageView *pageView;
    NSTextView *fallbackTextView;
    NSData *renderedPDF;
}
@property (nonatomic, copy) NSString *appDir;
- (void)setHTML:(NSString *)html previewURL:(NSString *)url;
- (void)kickRenderForWidth:(int)w;
- (NSString *)currentHTML;
- (NSData *)renderedPDFData;
@end

@implementation LMAppHTMLView
@synthesize appDir;

- (id)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        [self setHasVerticalScroller:YES];
        pageView = [[LMAppHTMLPageView alloc] initWithFrame:NSMakeRect(0, 0, MAX(120, NSWidth(frame)), MAX(120, NSHeight(frame)))];
        fallbackTextView = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, MAX(120, NSWidth(frame)), MAX(120, NSHeight(frame)))];
        [fallbackTextView setEditable:NO];
        [fallbackTextView setSelectable:YES];
        [fallbackTextView setAutoresizingMask:NSViewWidthSizable];
        [self setDocumentView:fallbackTextView];
    }
    return self;
}

- (void)dealloc {
    [appDir release]; [lastHTML release]; [lastURL release];
    [pageView release]; [fallbackTextView release]; [renderedPDF release];
    [super dealloc];
}

- (NSString *)currentHTML { return lastHTML ?: @""; }
- (NSData *)renderedPDFData { return renderedPDF; }

- (void)setFrame:(NSRect)frame {
    [super setFrame:frame];
    int w = (int)MAX(280.0, floor([self contentSize].width));
    if ([lastHTML length] && abs(w - lastWidth) >= 24) {
        [self kickRenderForWidth:w];
    }
}

- (void)setHTML:(NSString *)html previewURL:(NSString *)url {
    NSString *ch = html ?: @"";
    NSString *cu = url ?: @"";
    BOOL dark = LMIsDark();
    int w = (int)MAX(320.0, floor([self contentSize].width));
    if ([ch isEqualToString:lastHTML ?: @""] && [cu isEqualToString:lastURL ?: @""] && dark == lastDark && abs(w - lastWidth) < 24) {
        return;
    }
    [lastHTML release]; lastHTML = [ch copy];
    [lastURL release]; lastURL = [cu copy];
    lastDark = dark;
    // Always populate fallback immediately so first frame is never blank.
    [[fallbackTextView textStorage] setAttributedString:renderBasicHTML(ch, cu)];
    if (![ch length]) {
        [renderedPDF release]; renderedPDF = nil;
        [self setDocumentView:fallbackTextView];
        return;
    }
    [self kickRenderForWidth:w];
}

- (void)kickRenderForWidth:(int)w {
    lastWidth = w;
    renderGen++;
    NSUInteger gen = renderGen;
    BOOL dark = LMIsDark();
    CGFloat density = ([[self window] backingScaleFactor] > 1.0) ? 2.0 : 1.0;
    NSDictionary *job = [NSDictionary dictionaryWithObjectsAndKeys:
        lastHTML ?: @"", @"html",
        appDir ?: @"", @"app_dir",
        [NSNumber numberWithInt:w], @"width",
        [NSNumber numberWithBool:dark], @"dark",
        [NSNumber numberWithDouble:density], @"density",
        [NSNumber numberWithUnsignedInteger:gen], @"gen",
        nil];
    [NSThread detachNewThreadSelector:@selector(renderThread:) toTarget:self withObject:job];
}

- (void)renderThread:(NSDictionary *)job {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *html = [job objectForKey:@"html"];
    NSString *dir = [job objectForKey:@"app_dir"];
    int w = [[job objectForKey:@"width"] intValue];
    BOOL dark = [[job objectForKey:@"dark"] boolValue];
    CGFloat density = [[job objectForKey:@"density"] doubleValue];
    NSNumber *gen = [job objectForKey:@"gen"];
    NSData *pdf = lmRunWeasyPrintPDF(html, dir, w, NO, dark);
    NSImage *img = nil;
    CGFloat docW = (CGFloat)w, docH = 240.0;
    if (pdf && [pdf length]) {
        GBytes *gb = g_bytes_new([pdf bytes], [pdf length]);
        PopplerDocument *doc = poppler_document_new_from_bytes(gb, NULL, NULL);
        g_bytes_unref(gb);
        if (doc && poppler_document_get_n_pages(doc) > 0) {
            PopplerPage *page = poppler_document_get_page(doc, 0);
            if (page) {
                double pw = 0, ph = 0;
                poppler_page_get_size(page, &pw, &ph);
                if (pw > 1.0 && ph > 1.0) {
                    CGFloat sc = (CGFloat)w / (CGFloat)pw;
                    docW = (CGFloat)w;
                    docH = ceil((CGFloat)ph * sc);
                    img = lmRenderPopplerPageToImage(page, docW * density, docH * density, NO);
                }
                g_object_unref(page);
            }
            g_object_unref(doc);
        }
    }
    NSMutableDictionary *res = [NSMutableDictionary dictionaryWithObject:gen forKey:@"gen"];
    if (pdf) [res setObject:pdf forKey:@"pdf"];
    if (img) {
        [res setObject:img forKey:@"image"];
        [res setObject:[NSNumber numberWithDouble:docW] forKey:@"w"];
        [res setObject:[NSNumber numberWithDouble:docH] forKey:@"h"];
    }
    [self performSelectorOnMainThread:@selector(applyRenderResult:) withObject:res waitUntilDone:NO];
    [pool drain];
}

- (void)applyRenderResult:(NSDictionary *)res {
    if ([[res objectForKey:@"gen"] unsignedIntegerValue] != renderGen) return;
    NSImage *img = [res objectForKey:@"image"];
    NSData *pdf = [res objectForKey:@"pdf"];
    if (img) {
        [renderedPDF release]; renderedPDF = [pdf copy];
        CGFloat docW = MAX(120.0, [[res objectForKey:@"w"] doubleValue]);
        CGFloat docH = MAX(120.0, [[res objectForKey:@"h"] doubleValue]);
        [pageView setFrame:NSMakeRect(0, 0, docW, docH)];
        [pageView setPageImage:img];
        if ([self documentView] != pageView) [self setDocumentView:pageView];
    } else {
        [renderedPDF release]; renderedPDF = nil;
        if ([self documentView] != fallbackTextView) [self setDocumentView:fallbackTextView];
    }
}
@end
