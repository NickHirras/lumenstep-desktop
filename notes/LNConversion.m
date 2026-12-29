// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNConversion.h"
#import "LNArrange.h"
#import "LNDiagram.h"
#import "LNGestures.h"
#import "LNLibrary.h"
#import "LNRecognition.h"
#import "LNStencils.h"

NSString *LNConversionHint(NSString *kind) {
    if ([kind isEqual:@"checklist"]) return @"Enter one task per line. Mark finished tasks with [x].";
    if ([kind isEqual:@"table"]) return @"Start with headings. Leave wide spaces between cells or use |, tabs or commas.";
    if ([kind isEqual:@"math"]) return @"Use x^2, a_1, pi or sqrt(x) for editable math symbols.";
    if ([kind isEqual:@"diagram"]) return @"Leave blank for shapes, label one per line in drawing order or enter Start → End.";
    return @"Check the words to add as editable text.";
}

static NSArray *fail(NSString **error, NSString *message) {
    if (error) *error = message;
    return nil;
}

static NSString *trim(NSString *s) {
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSArray *lines(NSString *text) {
    NSMutableArray *rows = [NSMutableArray array];
    for (NSString *line in [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *value = trim(line);
        if ([value length]) [rows addObject:value];
    }
    return rows;
}

static NSMutableDictionary *part(NSString *type, NSString *text, NSRect frame) {
    NSMutableDictionary *o = [NSMutableDictionary dictionaryWithObjectsAndKeys:LNID(),@"id",type,@"type",nil];
    if ([text length]) [o setObject:[NSString stringWithString:text] forKey:@"text"];
    LNSetFrame(o,frame);
    return o;
}

// Only substitute whole tokens. Leave unfamiliar notation intact and
// never evaluate an expression supplied by recognition or by the writer.
static NSString *mathText(NSString *text) {
    NSDictionary *symbols = [NSDictionary dictionaryWithObjectsAndKeys:
        @"π",@"pi",@"√",@"sqrt",@"∞",@"infinity",@"≤",@"<=",@"≥",@">=",@"≠",@"!=",
        @"≈",@"~=",@"±",@"+/-",@"×",@"*",@"−",@"-",@"→",@"->",nil];
    NSRegularExpression *tokens = [NSRegularExpression regularExpressionWithPattern:
        @"\\b(pi|sqrt|infinity)\\b|<=|>=|!=|~=|\\+/-|->|[-*]|[\\^_][+-]?[0-9]+(?![0-9]|\\.[0-9])"
        options:0 error:NULL];
    NSMutableString *out = [NSMutableString stringWithString:text];
    NSArray *matches = [tokens matchesInString:text options:0 range:NSMakeRange(0,[text length])];
    for (NSTextCheckingResult *match in [matches reverseObjectEnumerator]) {
        NSString *token = [text substringWithRange:[match range]];
        NSString *replacement = [symbols objectForKey:token];
        if (!replacement) {
            NSString *digits = [token hasPrefix:@"^"] ? @"⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻" : @"₀₁₂₃₄₅₆₇₈₉₊₋";
            NSMutableString *script = [NSMutableString string];
            for (NSUInteger i=1; i<[token length]; ++i) {
                unichar c = [token characterAtIndex:i];
                [script appendFormat:@"%C",[digits characterAtIndex:c=='+' ? 10 : c=='-' ? 11 : c-'0']];
            }
            replacement = script;
        }
        [out replaceCharactersInRange:[match range] withString:replacement];
    }
    return [NSString stringWithString:out];
}

// Reserve room between rows before the canvas measures actual glyphs.
static CGFloat textHeight(NSString *text, CGFloat width) {
    CGFloat height = 0;
    for (NSString *line in [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        CGFloat count = ceil([line length]*LMTypeBodySize/width);
        height += MAX(1,count)*LMTypeBodyHeight;
    }
    return height;
}

static NSArray *writing(NSString *text, BOOL checklist, NSString **error) {
    CGFloat width = 400, y = 0;
    if (!checklist) return [NSArray arrayWithObject:part(@"text",text,NSMakeRect(0,0,width,textHeight(text,width)))];
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *row in lines(text)) {
        NSString *task = row;
        if ([task hasPrefix:@"- "] || [task hasPrefix:@"* "] || [task hasPrefix:@"• "])
            task = trim([task substringFromIndex:2]);
        BOOL done = [task hasPrefix:@"[x]"] || [task hasPrefix:@"[X]"] || [task hasPrefix:@"☑"] || [task hasPrefix:@"✓"];
        if (done || [task hasPrefix:@"[ ]"] || [task hasPrefix:@"☐"])
            task = trim([task substringFromIndex:[task hasPrefix:@"["] ? 3 : 1]);
        if (![task length]) return fail(error,@"Write a task after each checkbox.");
        if ([out count]>=64) return fail(error,@"Convert up to 64 tasks at a time.");
        CGFloat h = textHeight(task,width-LMSizeChoiceMark-LMSpace2);
        NSMutableDictionary *o = part(@"check",task,NSMakeRect(0,y,width,h));
        [o setObject:[NSNumber numberWithBool:done] forKey:@"checked"];
        [out addObject:o];
        y += MAX(LMSizeTouchTarget,h+LMSpace2);
    }
    return out;
}

static NSArray *table(NSString *text, BOOL book, NSString **error) {
    NSMutableArray *rows = [NSMutableArray array];
    // Table OCR preserves wide gaps. Treat them as column boundaries when
    // the writer has not chosen a delimiter. Keep spaces inside names.
    if ([text rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"\t|,"]].location==NSNotFound) {
        NSMutableArray *lines = [NSMutableArray array];
        for (NSString *line in [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
            NSString *row=trim(line);
            [lines addObject:[row stringByReplacingOccurrencesOfString:@" {2,}" withString:@"\t"
                options:NSRegularExpressionSearch range:NSMakeRange(0,[row length])]];
        }
        text=[lines componentsJoinedByString:@"\n"];
    }
    NSString *separator = [text containsString:@"\t"] ? @"\t" : [text containsString:@"|"] ? @"|" : @",";
    NSUInteger columns = 0;
    for (NSString *line in [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        if (![trim(line) length]) continue;
        NSString *row = [separator isEqual:@"\t"] ? line : trim(line);
        if ([separator isEqual:@"|"] && [row hasPrefix:@"|"] && [row hasSuffix:@"|"] && [row length]>1)
            row = [row substringWithRange:NSMakeRange(1,[row length]-2)];
        NSArray *cells = [row componentsSeparatedByString:separator];
        if (!columns) {
            columns = [cells count];
            if (columns<2 || columns>8) return fail(error,@"Use 2 to 8 columns. Separate cells with |, tabs or commas.");
        }
        if ([cells count]!=columns) return fail(error,@"Give every row the same number of cells.");
        if (([rows count]+1)*columns>64) return fail(error,@"Convert up to 64 cells at a time.");
        NSMutableArray *values = [NSMutableArray array];
        for (NSString *cell in cells) {
            NSString *value = trim(cell);
            if ([value length] && !LNDiagramLabel(value,80)) return fail(error,@"Use up to 80 characters per cell.");
            [values addObject:value];
        }
        [rows addObject:values];
    }
    return LNTableCells(rows,book);
}

// Repeated labels join branches. Keep request keys local, even when a
// label happens to look like the identifier of an existing canvas object.
static NSArray *flow(NSString *text, NSString **error) {
    NSMutableArray *nodes = [NSMutableArray array], *edges = [NSMutableArray array];
    NSMutableDictionary *keys = [NSMutableDictionary dictionary];
    for (NSString *row in lines(text)) {
        NSString *previous = nil;
        for (NSString *name in [row componentsSeparatedByString:@"→"]) {
            NSString *label = trim(name), *key = [keys objectForKey:label];
            if (!LNDiagramLabel(label,80)) return fail(error,@"Use a label of 1 to 80 characters on each side of an arrow.");
            if (!key) {
                key = [NSString stringWithFormat:@"node%lu",(unsigned long)[nodes count]];
                [keys setObject:key forKey:label];
                NSString *kind = [label hasSuffix:@"?"] ? @"decision" : @"process";
                [nodes addObject:[NSDictionary dictionaryWithObjectsAndKeys:key,@"key",label,@"label",kind,@"kind",nil]];
            }
            if (previous) {
                NSDictionary *edge = [NSDictionary dictionaryWithObjectsAndKeys:previous,@"from",key,@"to",nil];
                if (![edges containsObject:edge]) [edges addObject:edge];
            }
            previous = key;
        }
    }
    return LNLayoutDiagram(nodes,edges) ?: fail(error,@"Use up to 24 shapes and 40 arrows. Each arrow must join different shapes.");
}

static NSDictionary *nearest(NSArray *nodes, NSPoint p) {
    NSDictionary *best = nil;
    CGFloat distance = INFINITY;
    for (NSDictionary *node in nodes) {
        CGFloat d = LNGDistance(LNCenter(LNFrame(node)),p);
        if (d<distance && LNDiagramHit(node,p,LMSpace4)) {
            best = node;
            distance = d;
        }
    }
    return best;
}

static NSArray *drawing(NSArray *ink, NSString *reading, NSString **error) {
    NSString *text = [reading stringByReplacingOccurrencesOfString:@"->" withString:@"→"];
    if ([text containsString:@"→"]) return flow(text,error);
    NSArray *labels = lines(text);
    NSMutableArray *nodes = [NSMutableArray array], *wires = [NSMutableArray array];
    NSUInteger remaining = 200000;
    for (NSDictionary *stroke in ink) {
        NSUInteger count = [[stroke objectForKey:@"points"] count];
        if (count>remaining) return fail(error,@"Select a smaller sketch to convert.");
        remaining -= count;
        NSDictionary *shape = LNRecognizedShape(stroke,1);
        if (!shape) continue;
        NSMutableDictionary *item = [NSMutableDictionary dictionaryWithDictionary:shape];
        [item setObject:LNID() forKey:@"id"];
        [(LNShape(item) ? nodes : wires) addObject:item];
        if ([nodes count]+[wires count]>64) return fail(error,@"Convert up to 64 shapes and lines at a time.");
    }
    if (![nodes count]) return fail(error,@"Select a drawn box, oval or diamond, or join labels with →.");
    if ([labels count]>[nodes count]) return fail(error,@"Enter at most one label per drawn shape, in drawing order.");
    CGFloat scale = 1;
    for (NSUInteger i=0; i<[labels count]; ++i) {
        NSString *label = [labels objectAtIndex:i];
        if (!LNDiagramLabel(label,80)) return fail(error,@"Use up to 80 characters per label.");
        NSMutableDictionary *node = [nodes objectAtIndex:i];
        [node setObject:label forKey:@"text"];
        // Grow the whole sketch together, preserving space between nodes.
        // Measure inside the diamond or oval, never across its corners.
        NSRect box = LNDiagramLabelRect(node);
        while (textHeight(label,NSWidth(box)*scale)>NSHeight(box)*scale) {
            scale *= 1.2;
            if (scale>8) return fail(error,@"Use shorter labels or join them with → for an automatic layout.");
        }
    }
    NSMutableArray *result = [NSMutableArray arrayWithArray:nodes];
    for (NSDictionary *wire in wires) {
        NSDictionary *a = nearest(nodes,LNStart(wire)), *b = nearest(nodes,LNEnd(wire));
        if (a!=b) [result addObject:LNAttach(wire,a,b)];
    }
    if (scale==1) return result;
    NSMutableArray *larger = [NSMutableArray array];
    NSPoint anchor = LNStart([nodes firstObject]);
    for (NSDictionary *o in result)
        [larger addObject:LNTransformItem(o,anchor,NSZeroPoint,NSMakeSize(scale,scale))];
    return larger;
}

// Try the space beside the selection before growing the drawing. On paper
// the entire group must fit within one page so export never clips a cell.
static NSArray *place(NSArray *items, NSDictionary *note, NSRect ink, NSString **error) {
    NSArray *existing = [note objectForKey:@"objects"];
    BOOL book = LNNotebook([note objectForKey:@"paper"]);
    NSRect page = LNPageContentRect(LNPageAtY(NSMaxY(ink))), group = NSZeroRect;
    for (NSDictionary *item in items) group = NSUnionRect(group,LNFrame(item));
    CGFloat w = NSWidth(group), h = NSHeight(group);
    if (book && (w>NSWidth(page) || h>NSHeight(page)))
        return fail(error,@"This won’t fit on one page. Convert a smaller selection.");
    CGFloat gap = LMSpace6;
    NSRect choices[] = {
        NSMakeRect(NSMinX(ink),NSMaxY(ink)+gap,w,h),
        NSMakeRect(NSMaxX(ink)+gap,NSMinY(ink),w,h),
        NSMakeRect(NSMinX(ink),NSMinY(ink)-gap-h,w,h),
        NSMakeRect(NSMinX(ink)-gap-w,NSMinY(ink),w,h)
    };
    CGFloat bottom = NSMaxY(ink);
    for (NSDictionary *obj in existing) bottom = MAX(bottom,NSMaxY(LNFrame(obj)));
    NSPoint origin = book ? LNPageContentRect(1+LNPageAtY(bottom)).origin : NSMakePoint(NSMinX(ink),bottom+gap);
    for (NSUInteger i=0; i<sizeof(choices)/sizeof(*choices); ++i) {
        NSRect rect = choices[i];
        if (book) {
            rect.origin.x = MAX(NSMinX(page),MIN(NSMaxX(page)-w,rect.origin.x));
            if (!NSContainsRect(page,rect)) continue;
        }
        BOOL clear = YES;
        for (NSDictionary *item in existing) {
            if ([[item objectForKey:@"locked"] boolValue]) continue;
            if (NSIntersectsRect(NSInsetRect(rect,-LMSpace2,-LMSpace2),LNFrame(item))) { clear = NO; break; }
        }
        if (clear) { origin = rect.origin; break; }
    }
    NSPoint shift = LNOffset(origin,-NSMinX(group),-NSMinY(group));
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *item in items)
        [out addObject:[NSDictionary dictionaryWithDictionary:LNTransformItem(item,NSZeroPoint,shift,NSMakeSize(1,1))]];
    return LNReconnect(out);
}

NSArray *LNConvertInk(NSDictionary *note, NSArray *ids, NSString *kind, NSString *reading, NSString **error) {
    if (error) *error = nil;
    if (![ids count]) return fail(error,@"Select handwriting first.");
    NSSet *wanted = [NSSet setWithArray:ids];
    NSMutableArray *ink = [NSMutableArray array];
    NSRect bounds = NSZeroRect;
    for (NSDictionary *o in [note objectForKey:@"objects"]) {
        if (![wanted containsObject:LNKey(o)] || !LNIsHandwritingStroke(o) || [[o objectForKey:@"locked"] boolValue]) continue;
        [ink addObject:o];
        bounds = NSUnionRect(bounds,LNFrame(o));
    }
    if (![ink count] || [ink count]!=[ids count] || [note objectForKey:@"trash"])
        return fail(error,@"Select the handwriting again.");
    if (!reading && [kind isEqual:@"diagram"]) reading = @"";
    if (![reading isKindOfClass:[NSString class]] || [reading length]>LNInkTextLimit ||
        [reading rangeOfString:[NSString stringWithFormat:@"%C",(unichar)0]].length)
        return fail(error,@"Use up to 4,096 characters of plain text.");
    NSString *text = trim(reading);
    NSArray *items;
    if ([kind isEqual:@"diagram"]) items = drawing(ink,text,error);
    else if (![text length]) return fail(error,@"Enter the words to convert.");
    else if ([kind isEqual:@"table"]) items = table(reading,LNNotebook([note objectForKey:@"paper"]),error);
    else if ([kind isEqual:@"checklist"]) items = writing(text,YES,error);
    else if ([kind isEqual:@"math"]) items = writing(mathText(text),NO,error);
    else if ([kind isEqual:@"text"]) items = writing(text,NO,error);
    else return fail(error,@"Choose a conversion.");
    return [items count] ? place(items,note,bounds,error) : nil;
}
