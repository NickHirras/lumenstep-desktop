// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenScene.h"
#import "LumenKit.h"
#import "LumenChart.h"
#import <GNUstepGUI/GSFontInfo.h>

enum { LMSceneTextItem = 1, LMSceneParagraphItem, LMSceneFillItem, LMSceneRoundItem, LMSceneOvalItem,
       LMSceneArcItem, LMSceneChartItem, LMSceneCustomItem };
// Past this many changed places the view is redrawn whole.
#define LM_SCENE_PARTS 256
// How far a thing that was inserted or left out is looked for.
#define LM_SCENE_AHEAD 48

struct LMSceneItem {
    NSRect box;       // All it can touch.
    NSRect rect;
    CGFloat a, b, c;  // Radius and alpha; arc; text size.
    double maximum;
    uint64_t state;
    NSInteger tag;
    NSUInteger numbers, count, capacity;
    NSString *text;   // Retained.
    unsigned color;
    int kind;
    BOOL flag;
};

// MARK: Text that was measured before

typedef struct {
    NSString *text, *fitted;
    CGFloat width, size;
    NSSize dimensions;
    NSSize *advances;       // With the glyphs behind them, for plain text.
    NSGlyph *glyphs;
    BOOL bold;
} LMSceneMeasure;
#define LM_SCENE_MEASURES 2048
// In place of a width: what widthOfString: counts, and the glyphs of a line.
enum { LMSceneFontWidth = -1, LMSceneGlyphs = -2 };

typedef struct { CGFloat size, baseline, height; NSFont *font; } LMSceneFace;
static LMSceneFace *lmSceneFace(CGFloat size, BOOL bold) {
    static LMSceneFace known[16];
    static unsigned next;
    for (int i = bold; i < 16; i += 2)
        if (known[i].font && known[i].size == size) return &known[i];
    LMSceneFace *face = &known[(next++ % 8)*2+(bold ? 1 : 0)];
    [face->font release];
    face->font = [LMFont(size,bold) retain];
    face->size = size;
    // Where the layout puts a line of it.
    NSTextStorage *line = [[NSTextStorage alloc] initWithString:@"0"
        attributes:[NSDictionary dictionaryWithObject:face->font forKey:NSFontAttributeName]];
    NSLayoutManager *layout = [[NSLayoutManager alloc] init];
    NSTextContainer *room = [[NSTextContainer alloc] initWithContainerSize:NSMakeSize(1e6,1e6)];
    [room setLineFragmentPadding:0];
    [layout addTextContainer:room];
    [line addLayoutManager:layout];
    [layout glyphRangeForTextContainer:room];
    NSRect box = [layout lineFragmentRectForGlyphAtIndex:0 effectiveRange:NULL];
    face->baseline = NSMinY(box)+[layout locationForGlyphAtIndex:0].y;
    face->height = [@"0" sizeWithAttributes:[NSDictionary dictionaryWithObject:face->font forKey:NSFontAttributeName]].height;
    [room release]; [layout release]; [line release];
    return face;
}
NSFont *LMSceneFont(CGFloat size, BOOL bold) { return lmSceneFace(size,bold)->font; }
NSColor *LMSceneColor(unsigned color) {
    static struct { unsigned color; NSColor *made; } known[64];
    unsigned slot = (color ^ color >> 7 ^ color >> 15) & 63;
    if (!known[slot].made || known[slot].color != color) {
        [known[slot].made release];
        known[slot].made = [LMRawColor(color) retain];
        known[slot].color = color;
    }
    return known[slot].made;
}
// AppKit lays out a line of text again to measure it and again to draw it. Of
// printable ASCII each letter is one glyph at its own advance, which can be
// kept, but for ff, fi and fl: the fonts join those. NO for any other text.
static BOOL lmSceneGlyphs(LMSceneMeasure *m) {
    unichar letters[96];
    NSUInteger count = [m->text length];
    if (!count || count > 96) return NO;
    [m->text getCharacters:letters];
    for (NSUInteger i = 0; i < count; i++) {
        if (letters[i] < 32 || letters[i] > 126) return NO;
        if (i && letters[i-1] == 'f' && (letters[i] == 'f' || letters[i] == 'i' || letters[i] == 'l')) return NO;
    }
    LMSceneFace *face = lmSceneFace(m->size,m->bold);
    GSFontInfo *info = [face->font fontInfo];
    NSSize *advances = malloc(count*(sizeof(NSSize)+sizeof(NSGlyph)));
    NSGlyph *glyphs = (NSGlyph *)(advances+count);
    m->dimensions = NSMakeSize(0,face->height);
    for (NSUInteger i = 0; i < count; i++) {
        glyphs[i] = [info glyphForCharacter:letters[i]];
        if (!glyphs[i] || glyphs[i] == NSNullGlyph) { free(advances); return NO; }
        advances[i] = [face->font advancementForGlyph:glyphs[i]];
        m->dimensions.width += advances[i].width;
    }
    m->advances = advances; m->glyphs = glyphs;
    return YES;
}
static LMSceneMeasure *lmSceneMeasure(NSString *text, CGFloat width, CGFloat size, BOOL bold) {
    static LMSceneMeasure *known[LM_SCENE_MEASURES];
    // An endless width is one number here like any other.
    width = MIN(width,1e6);
    NSUInteger slot = ([text hash]*31+(NSUInteger)(NSInteger)(width*8)*131+(NSUInteger)(size*4)*7+bold) % LM_SCENE_MEASURES;
    LMSceneMeasure *m = known[slot];
    if (m && m->width == width && m->size == size && m->bold == bold && [m->text isEqualToString:text]) return m;
    LMSceneMeasure new = {.text = [text copy], .width = width, .size = size, .bold = bold};
    if (width == LMSceneFontWidth) new.dimensions.width = [LMSceneFont(size,bold) widthOfString:text];
    else if (width == LMSceneGlyphs) lmSceneGlyphs(&new);
    else {
        LMSceneMeasure *line = lmSceneMeasure(text,LMSceneGlyphs,size,bold);
        NSDictionary *attributes = line->glyphs && line->dimensions.width <= width ? nil :
            [NSDictionary dictionaryWithObject:LMSceneFont(size,bold) forKey:NSFontAttributeName];
        new.dimensions = line->glyphs ? line->dimensions : [text sizeWithAttributes:attributes];
        new.fitted = text;
        if (new.dimensions.width > width) {
            new.fitted = LMFit(text,width,attributes);
            new.dimensions = [new.fitted sizeWithAttributes:attributes];
        }
        new.fitted = [new.fitted copy];
    }
    // Measuring this text may have put another in its place.
    m = known[slot];
    if (!m) m = known[slot] = malloc(sizeof(*m));
    else { [m->text release]; [m->fitted release]; free(m->advances); }
    *m = new;
    return m;
}
CGFloat LMSceneTextWidth(NSString *text, CGFloat size, BOOL bold) {
    return [text length] ? lmSceneMeasure(text,LMSceneFontWidth,size,bold)->dimensions.width : 0;
}
NSString *LMSceneFit(NSString *text, CGFloat width, CGFloat size, BOOL bold, NSSize *dimensions) {
    LMSceneMeasure *m = lmSceneMeasure(text,MAX(0,width),size,bold);
    if (dimensions) *dimensions = m->dimensions;
    return m->fitted;
}
void LMSceneDrawText(NSString *text, NSPoint at, CGFloat size, BOOL bold, unsigned ink) {
    LMSceneMeasure *line = lmSceneMeasure(text,LMSceneGlyphs,size,bold);
    if (line->glyphs && [[NSView focusView] isFlipped]) {
        LMSceneFace *face = lmSceneFace(size,bold);
        NSGraphicsContext *context = [NSGraphicsContext currentContext];
        [face->font set];
        [LMSceneColor(ink) set];
        DPSmoveto(context,at.x,at.y+face->baseline);
        [context GSShowGlyphsWithAdvances:line->glyphs :line->advances :[text length]];
        return;
    }
    [text drawAtPoint:at withAttributes:[NSDictionary dictionaryWithObjectsAndKeys:
        LMSceneFont(size,bold),NSFontAttributeName,LMSceneColor(ink),NSForegroundColorAttributeName,nil]];
}

// MARK: The list

static void lmSceneEmpty(LMSceneList *list) {
    for (NSUInteger i = 0; i < list->count; i++) [list->items[i].text release];
    list->count = list->used = 0;
}
static BOOL lmSceneSame(const LMSceneList *la, const LMSceneItem *a, const LMSceneList *lb, const LMSceneItem *b) {
    return a->kind == b->kind && a->color == b->color && a->flag == b->flag && a->tag == b->tag && a->state == b->state &&
        NSEqualRects(a->rect,b->rect) && a->a == b->a && a->b == b->b && a->c == b->c && a->maximum == b->maximum &&
        a->capacity == b->capacity && a->count == b->count &&
        (a->text == b->text || [a->text isEqualToString:b->text]) &&
        // Bit for bit: a gap in a chart is not a number, and equals nothing.
        (!a->count || !memcmp(la->numbers+a->numbers,lb->numbers+b->numbers,a->count*sizeof(double)));
}

@implementation LMScene
static LMScene *lmSceneComposing;
+ (LMScene *)composing { return lmSceneComposing; }
- (id)initWithView:(NSView<LMSceneView> *)owner {
    if ((self = [super init])) {
        view = owner;
        parts = malloc(LM_SCENE_PARTS*sizeof(NSRect));
    }
    return self;
}
- (void)dealloc {
    lmSceneEmpty(&now); lmSceneEmpty(&before);
    free(now.items); free(now.numbers); free(before.items); free(before.numbers); free(parts);
    [super dealloc];
}
- (void)forgetView { view = nil; }
- (void)setBackground:(unsigned)color { background = color; }
- (LMSceneItem *)add:(int)kind rect:(NSRect)rect box:(NSRect)box color:(unsigned)color {
    if (now.count == now.room) {
        now.room = now.room ? 2*now.room : 128;
        now.items = realloc(now.items,now.room*sizeof(LMSceneItem));
    }
    LMSceneItem *item = &now.items[now.count++];
    memset(item,0,sizeof(*item));
    item->kind = kind; item->rect = rect; item->color = color;
    item->box = box;
    return item;
}
- (void)addText:(NSString *)text rect:(NSRect)rect size:(CGFloat)size bold:(BOOL)bold
            ink:(unsigned)ink alignment:(NSTextAlignment)alignment {
    if (![text length] || NSIsEmptyRect(rect)) return;
    NSSize drawn;
    NSString *fitted = LMSceneFit(text,NSWidth(rect),size,bold,&drawn);
    if (![fitted length]) return;
    CGFloat x = alignment == NSRightTextAlignment ? NSMaxX(rect)-drawn.width :
        alignment == NSCenterTextAlignment ? NSMidX(rect)-drawn.width/2 : NSMinX(rect);
    NSRect at = {{round(x),round(NSMidY(rect)-drawn.height/2)},drawn};
    // A letter can lean a little out of its line.
    LMSceneItem *item = [self add:LMSceneTextItem rect:at box:NSInsetRect(at,-LMStrokeFocus,-LMStrokeRule) color:ink];
    item->text = [fitted retain];
    item->c = size; item->flag = bold;
}
- (void)addParagraph:(NSString *)text rect:(NSRect)rect size:(CGFloat)size ink:(unsigned)ink byWord:(BOOL)words {
    if (![text length] || NSIsEmptyRect(rect)) return;
    LMSceneItem *item = [self add:LMSceneParagraphItem rect:rect
        box:NSInsetRect(rect,-LMStrokeFocus,-LMStrokeRule) color:ink];
    item->text = [text copy];
    item->c = size; item->flag = words;
}
- (void)addFill:(NSRect)rect color:(unsigned)color {
    if (!NSIsEmptyRect(rect)) [self add:LMSceneFillItem rect:rect box:rect color:color];
}
- (void)addRound:(NSRect)rect radius:(CGFloat)radius color:(unsigned)color alpha:(CGFloat)alpha {
    if (NSIsEmptyRect(rect)) return;
    LMSceneItem *item = [self add:LMSceneRoundItem rect:rect box:rect color:color];
    item->a = radius; item->b = alpha;
}
- (void)addOval:(NSRect)rect color:(unsigned)color filled:(BOOL)filled {
    if (NSIsEmptyRect(rect)) return;
    [self add:LMSceneOvalItem rect:rect box:NSInsetRect(rect,-LMStrokeFocus,-LMStrokeFocus) color:color]->flag = filled;
}
- (void)addArc:(NSPoint)center radius:(CGFloat)radius width:(CGFloat)width
          from:(CGFloat)start to:(CGFloat)end color:(unsigned)color {
    CGFloat reach = radius+width/2+LMStrokeRule;
    LMSceneItem *item = [self add:LMSceneArcItem rect:NSMakeRect(center.x,center.y,radius,width)
        box:NSMakeRect(center.x-reach,center.y-reach,2*reach,2*reach) color:color];
    item->a = start; item->b = end;
}
- (void)addChart:(NSRect)plot values:(const double *)values count:(NSUInteger)count
        capacity:(NSUInteger)capacity maximum:(double)maximum color:(unsigned)color filled:(BOOL)filled {
    if (!values || !count || !capacity || !(maximum > 0) || NSIsEmptyRect(plot)) return;
    if (count > capacity) { values += count-capacity; count = capacity; }
    LMSceneItem *item = [self add:LMSceneChartItem rect:plot
        box:NSInsetRect(plot,-LMStrokeFocus-LMStrokeRule,-LMStrokeFocus-LMStrokeRule) color:color];
    if (now.used+count > now.space) {
        now.space = MAX(2*now.space,now.used+count+256);
        now.numbers = realloc(now.numbers,now.space*sizeof(double));
    }
    memcpy(now.numbers+now.used,values,count*sizeof(double));
    item->numbers = now.used; item->count = count; item->capacity = capacity;
    item->maximum = maximum; item->flag = filled;
    now.used += count;
}
- (void)addCustom:(NSInteger)tag rect:(NSRect)rect state:(uint64_t)state {
    LMSceneItem *item = [self add:LMSceneCustomItem rect:rect box:rect color:0];
    item->tag = tag; item->state = state;
}

// MARK: What changed

- (void)compose {
    LMSceneList list = before;
    before = now; now = list;
    lmSceneEmpty(&now);
    LMScene *outer = lmSceneComposing;
    lmSceneComposing = self;
    composing = YES;
    covered = [view visibleRect];
    [view composeScene:self inRect:covered];
    composing = NO;
    lmSceneComposing = outer;
    composed = YES;
}
- (void)addPart:(NSRect)rect {
    // Two that touch are one, and that one may touch a third.
    for (NSUInteger i = 0; i < partCount; i++) {
        if (NSContainsRect(parts[i],rect)) return;
        if (!NSIntersectsRect(parts[i],rect)) continue;
        rect = NSUnionRect(parts[i],rect);
        parts[i] = parts[--partCount];
        i = -1;
    }
    if (partCount == LM_SCENE_PARTS) {
        for (NSUInteger i = 0; i < partCount; i++) rect = NSUnionRect(parts[i],rect);
        partCount = 0;
    }
    parts[partCount++] = rect;
}
- (void)mark:(const LMSceneItem *)item {
    // The view is redrawn where it is scrolled into sight.
    NSRect rect = NSIntersectionRect(item->box,covered);
    if (NSIsEmptyRect(rect)) return;
    [self addPart:rect];
    marked = NSIsEmptyRect(marked) ? rect : NSUnionRect(marked,rect);
}
// The two lists in step. A thing only one of them has is marked. Those both
// have are in the same order, so nothing but the marked places can differ.
- (void)compare {
    NSUInteger i = 0, j = 0;
    marked = NSZeroRect;
    while (i < now.count) {
        LMSceneItem *item = &now.items[i];
        NSUInteger found = j, end = MIN(before.count,j+LM_SCENE_AHEAD);
        while (found < end && !lmSceneSame(&now,item,&before,&before.items[found])) found++;
        if (found < end) {
            while (j < found) [self mark:&before.items[j++]];
            j++;
        } else [self mark:item];
        i++;
    }
    while (j < before.count) [self mark:&before.items[j++]];
    marking = YES;
    [view setNeedsDisplayInRect:marked];
    marking = NO;
}
- (void)update {
    if (composing) return;
    if (![view window] || [view isHiddenOrHasHiddenAncestor]) { composed = NO; return; }
    if (!composed) { [view setNeedsDisplay:YES]; return; }
    unsigned was = background;
    [self compose];
    if (was != background) [view setNeedsDisplay:YES];
    else [self compare];
}
- (NSWindow *)window { return [view window]; }
- (void)setNeedsDisplay:(BOOL)flag { if (flag) [self update]; }

// MARK: Drawing

- (void)invalidate:(NSRect)rect {
    if (marking) return;
    composed = NO;
    rect = NSIntersectionRect(rect,[view bounds]);
    if (!NSIsEmptyRect(rect)) [self addPart:rect];
}
- (void)setOwnDisplay:(BOOL)flag { own = flag; }
- (void)drawItem:(const LMSceneItem *)item {
    switch (item->kind) {
        case LMSceneTextItem:
            LMSceneDrawText(item->text,item->rect.origin,item->c,item->flag,item->color);
            return;
        case LMSceneParagraphItem: {
            NSMutableParagraphStyle *style = [[[NSMutableParagraphStyle alloc] init] autorelease];
            [style setLineBreakMode:item->flag ? NSLineBreakByWordWrapping : NSLineBreakByCharWrapping];
            [item->text drawInRect:item->rect withAttributes:[NSDictionary dictionaryWithObjectsAndKeys:
                LMSceneFont(item->c,NO),NSFontAttributeName,LMSceneColor(item->color),NSForegroundColorAttributeName,
                style,NSParagraphStyleAttributeName,nil]];
            return;
        }
        case LMSceneChartItem:
            LMChartDraw(item->rect,now.numbers+item->numbers,item->count,item->capacity,item->maximum,
                LMSceneColor(item->color),item->flag);
            return;
        case LMSceneCustomItem:
            [view drawSceneItem:item->tag inRect:item->rect];
            return;
        default: break;
    }
    NSColor *color = LMSceneColor(item->color);
    [(item->kind == LMSceneRoundItem && item->b < 1 ? [color colorWithAlphaComponent:item->b] : color) set];
    if (item->kind == LMSceneFillItem) NSRectFill(item->rect);
    else if (item->kind == LMSceneRoundItem)
        [[NSBezierPath bezierPathWithRoundedRect:item->rect xRadius:item->a yRadius:item->a] fill];
    else if (item->kind == LMSceneOvalItem) {
        NSBezierPath *oval = [NSBezierPath bezierPathWithOvalInRect:item->rect];
        if (item->flag) [oval fill]; else [oval stroke];
    } else {
        NSBezierPath *arc = [NSBezierPath bezierPath];
        [arc appendBezierPathWithArcWithCenter:item->rect.origin radius:NSWidth(item->rect)
            startAngle:item->a endAngle:item->b clockwise:NO];
        [arc setLineWidth:NSHeight(item->rect)];
        [arc stroke];
    }
}
- (void)drawPart:(NSRect)part {
    // Most parts are one figure that lies inside of it and needs no clip.
    BOOL clip = NO;
    for (NSUInteger i = 0; i < now.count && !clip; i++)
        clip = NSIntersectsRect(now.items[i].box,part) && !NSContainsRect(part,now.items[i].box);
    if (clip) {
        [NSGraphicsContext saveGraphicsState];
        NSRectClip(part);
    }
    [LMSceneColor(background) set];
    NSRectFill(part);
    for (NSUInteger i = 0; i < now.count; i++)
        if (NSIntersectsRect(now.items[i].box,part)) [self drawItem:&now.items[i]];
    if (clip) [NSGraphicsContext restoreGraphicsState];
}
- (void)drawRect:(NSRect)dirty {
    NSRect visible = [view visibleRect];
    if (!composed || !NSContainsRect(covered,NSIntersectionRect(dirty,visible))) [self compose];
    // Asked by the view above it, or on paper: all of the rectangle.
    if (!own) [self drawPart:dirty];
    // A part that is not drawn now lies outside of dirty, and stays.
    NSUInteger kept = 0;
    for (NSUInteger i = 0; i < partCount; i++) {
        // Whole pixels, or the edge of a part would show.
        NSRect part = [view convertRect:NSIntegralRect([view convertRect:parts[i] toView:nil]) fromView:nil];
        part = NSIntersectionRect(part,visible);
        NSRect drawn = NSIntersectionRect(part,dirty);
        if (own && !NSIsEmptyRect(drawn)) [self drawPart:drawn];
        if (!NSIsEmptyRect(part) && !NSContainsRect(dirty,part)) parts[kept++] = parts[i];
    }
    partCount = kept;
}
@end
