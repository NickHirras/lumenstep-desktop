// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNDiagram.h"
#import "LNGeometry.h"
#import "LNLibrary.h"

// Bounded graphs can be laid out in the display-free command process as
// well as in Notes. Array order is the tie-breaker throughout. Never use
// dictionary enumeration or randomly generated IDs to decide positions.
enum { MaxNodes = 24, MaxEdges = 40 };
typedef struct {
    int count;
    BOOL edge[MaxNodes][MaxNodes], back[MaxNodes][MaxNodes];
    int state[MaxNodes], rank[MaxNodes];
    int rowCount[MaxNodes], rows[MaxNodes][MaxNodes];
    CGFloat caption[MaxNodes];
    NSRect box[MaxNodes];
} Diagram;

BOOL LNDiagramKey(id key) {
    if (![key isKindOfClass:[NSString class]] || ![key length] || [key length]>64) return NO;
    NSCharacterSet *letters = [NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._:-"];
    return [key rangeOfCharacterFromSet:[letters invertedSet]].location == NSNotFound;
}

BOOL LNDiagramLabel(id value, NSUInteger limit) {
    return [value isKindOfClass:[NSString class]] && [value length]<=limit &&
        [[value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] length] &&
        [value rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location==NSNotFound &&
        [value rangeOfCharacterFromSet:[NSCharacterSet newlineCharacterSet]].location==NSNotFound;
}

// Cut only ancestor edges while ranking. These are actual retry paths and
// reappear as arrows around the page instead of constraining the row order.
static void visit(Diagram *d, int i) {
    d->state[i] = 1;
    for (int j=0; j<d->count; j++) if (d->edge[i][j]) {
        if (d->state[j] == 1) d->back[i][j] = YES;
        else if (!d->state[j]) visit(d,j);
    }
    d->state[i] = 2;
}

static int layer(Diagram *d, int i) {
    if (d->rank[i] >= 0) return d->rank[i];
    int row = 0;
    for (int j=0; j<d->count; j++) if (d->edge[j][i] && !d->back[j][i]) {
        int parent = layer(d,j);
        row = MAX(row,parent+1);
    }
    return d->rank[i] = row;
}

// Keep siblings near their parents and branches converging on the same
// destination near one another. Stable ties preserve the author's order.
static void order(Diagram *d, int row, int step) {
    int *nodes = d->rows[row], *peers = d->rows[row+step];
    int n = d->rowCount[row], m = d->rowCount[row+step];
    CGFloat center[MaxNodes];
    for (int i=0; i<n; i++) {
        int total = 0, count = 0;
        for (int j=0; j<m; j++) {
            int a = step<0 ? peers[j] : nodes[i], b = step<0 ? nodes[i] : peers[j];
            if (d->edge[a][b]) { total += j; count++; }
        }
        center[nodes[i]] = count ? (CGFloat)total/count : ((i+.5)*m/n)-.5;
    }
    for (int i=1; i<n; i++) {
        int node = nodes[i], j = i;
        while (j && center[nodes[j-1]]>center[node]) { nodes[j]=nodes[j-1]; j--; }
        nodes[j] = node;
    }
}

// Leave a whole extra line for word wrapping when the label spans multiple
// lines. This estimate avoids requiring a font server during a cold request.
static NSSize nodeSize(NSString *kind, NSString *label) {
    CGFloat measure = 0;
    for (NSUInteger i=0; i<[label length]; i++) {
        unichar c = [label characterAtIndex:i];
        measure += LMTypeBodySize*(c>=0x2e80 ? 1.0 : (c>='A' && c<='Z') ? .78 : .56);
    }
    BOOL decision = [kind isEqual:@"decision"], rect = [kind isEqual:@"process"];
    CGFloat inner = MIN(240,MAX(144,ceil(measure/LMSpace4)*LMSpace4));
    CGFloat width = rect ? inner+2*LMSpace4 : ceil(inner/(decision ? .60 : .75));
    CGFloat lines = ceil(measure/inner);
    CGFloat height = (lines+(lines>1 ? 1 : 0))*LMTypeBodyHeight;
    if (rect) height += 2*LMSpace4;
    else if (decision) height = MAX(104,ceil(height/.4));
    else height = MAX(LMSpace10,ceil(height/.6));
    return NSMakeSize(width,height);
}

static int arrange(Diagram *d, NSArray *nodes) {
    for (int i=0; i<d->count; i++) if (!d->state[i] && [[[nodes objectAtIndex:i] objectForKey:@"kind"] isEqual:@"start"])
        visit(d,i);
    for (int i=0; i<d->count; i++) {
        BOOL root = YES;
        for (int j=0; j<d->count; j++) if (d->edge[j][i]) root = NO;
        if (root && !d->state[i]) visit(d,i);
        d->rank[i] = -1;
    }
    for (int i=0; i<d->count; i++) if (!d->state[i]) visit(d,i);
    int last = 0;
    for (int i=0; i<d->count; i++) {
        int row = layer(d,i);
        d->rows[row][d->rowCount[row]++] = i;
        last = MAX(last,row);
    }
    for (int row=1; row<=last; row++) order(d,row,-1);
    for (int row=last-1; row>=0; row--) order(d,row,1);
    for (int row=1; row<=last; row++) order(d,row,-1);

    CGFloat y = LMSpace8, widest = 0;
    for (int row=0; row<=last; row++) {
        CGFloat w = 0, h = 0;
        for (int j=0; j<d->rowCount[row]; j++) {
            int i = d->rows[row][j];
            NSDictionary *node = [nodes objectAtIndex:i];
            NSSize size = nodeSize([node objectForKey:@"kind"],[node objectForKey:@"label"]);
            // Captions meet halfway along converging and diverging arrows.
            // Leave their combined width between adjacent node centers.
            if (j) {
                int previous = d->rows[row][j-1];
                CGFloat space = d->caption[previous]+d->caption[i]+2*LMSpace4;
                w = MAX(w,NSMidX(d->box[previous])+space-size.width/2);
            }
            d->box[i] = NSMakeRect(w,y,size.width,size.height);
            w += size.width+LMSpace10;
            h = MAX(h,size.height);
        }
        w -= LMSpace10;
        for (int j=0; j<d->rowCount[row]; j++) {
            NSRect *r = &d->box[d->rows[row][j]];
            r->origin.x -= w/2;
            r->size.height = h;
        }
        widest = MAX(widest,w);
        y += h+2*LMSpace8;
    }
    for (int i=0; i<d->count; i++) d->box[i].origin.x += LMSpace8+widest/2;
    // When one branch ends early, the continuing path reads straight down.
    // Keep joins centered between branches, even for unequal node widths.
    CGFloat left = LMSpace8;
    for (int row=1; row<=last; row++) if (d->rowCount[row]==1) {
        int node = d->rows[row][0], count = 0;
        CGFloat center = 0;
        for (int j=0; j<d->rowCount[row-1]; j++) {
            int parent = d->rows[row-1][j];
            if (d->edge[parent][node]) { center += NSMidX(d->box[parent]); count++; }
        }
        if (count) d->box[node].origin.x = center/count-NSWidth(d->box[node])/2;
        left = MIN(left,NSMinX(d->box[node]));
    }
    for (int i=0; i<d->count; i++) d->box[i].origin.x += LMSpace8-left;
    return last;
}

// A skipped row or a return path needs a clear lane. Use the nearer side
// of the occupied rows and only leave via the top/bottom when a sibling
// blocks the side port. Otherwise use an attached elbow for a simple split.
static void route(Diagram *d, int a, int b, NSMutableDictionary *wire, CGFloat *left, CGFloat *right) {
    int first = d->rank[a], last = d->rank[b];
    NSRect from = d->box[a], to = d->box[b];
    CGFloat dx = NSMidX(to)-NSMidX(from);
    if (last == first+1) {
        if (d->rowCount[first]==1 && d->rowCount[last]>2 && !d->edge[b][a] &&
            fabs(dx)>NSWidth(from)/2+LMSpace2)
            [wire setObject:@"elbow" forKey:@"route"];
        return;
    }
    NSRect area = NSUnionRect(from,to);
    for (int i=0; i<d->count; i++)
        if (d->rank[i]>=MIN(first,last) && d->rank[i]<=MAX(first,last)) area=NSUnionRect(area,d->box[i]);
    BOOL west = NSMidX(from)+NSMidX(to) <= 2*NSMidX(area);
    BOOL blocked = NO;
    for (int n=0; n<2; n++) {
        int row = n ? last : first;
        int outer = d->rows[row][west ? 0 : d->rowCount[row]-1];
        if (outer != (n ? b : a)) blocked = YES;
    }
    if (blocked) [wire setObject:@"elbow" forKey:@"route"];
    CGFloat pad = MAX(LMSpace9,NSWidth(LNDiagramLabelRect(wire))/2+LMSpace4);
    CGFloat x = west ? MIN(*left,NSMinX(area))-pad : MAX(*right,NSMaxX(area))+pad;
    if (west) *left = x-pad; else *right = x+pad;
    CGFloat start = west ? MIN(NSMinX(from),NSMinX(to)) : MAX(NSMaxX(from),NSMaxX(to));
    if (blocked) start = west ? MIN(NSMidX(from),NSMidX(to)) : MAX(NSMidX(from),NSMidX(to));
    [wire setObject:[NSNumber numberWithDouble:x-start] forKey:@"track"];
}

NSArray *LNLayoutDiagram(NSArray *nodes, NSArray *edges) {
    if (![nodes isKindOfClass:[NSArray class]] || ![nodes count] || [nodes count]>MaxNodes ||
        ![edges isKindOfClass:[NSArray class]] || [edges count]>MaxEdges) return nil;
    Diagram d = {.count = (int)[nodes count]};
    NSMutableDictionary *indices = [NSMutableDictionary dictionary];
    NSArray *kinds = [NSArray arrayWithObjects:@"start",@"process",@"decision",@"end",nil];
    int i = 0;
    for (NSDictionary *node in nodes) {
        if (![node isKindOfClass:[NSDictionary class]] || [node count]!=3) return nil;
        NSString *key = [node objectForKey:@"key"];
        if (!LNDiagramKey(key) || [indices objectForKey:key] || ![kinds containsObject:[node objectForKey:@"kind"]] ||
            !LNDiagramLabel([node objectForKey:@"label"],80)) return nil;
        [indices setObject:[NSNumber numberWithInt:i++] forKey:key];
    }
    for (NSDictionary *edge in edges) {
        if (![edge isKindOfClass:[NSDictionary class]]) return nil;
        id from = [edge objectForKey:@"from"], to = [edge objectForKey:@"to"], label = [edge objectForKey:@"label"];
        if ([edge count]!=(label ? 3 : 2) || !LNDiagramKey(from) || !LNDiagramKey(to) ||
            (label && !LNDiagramLabel(label,32))) return nil;
        NSNumber *a = [indices objectForKey:from], *b = [indices objectForKey:to];
        if (!a || !b || [a isEqual:b] || d.edge[[a intValue]][[b intValue]]) return nil;
        d.edge[[a intValue]][[b intValue]] = YES;
        CGFloat width = LNCaptionSize(label).width;
        d.caption[[a intValue]] = MAX(d.caption[[a intValue]],width);
        d.caption[[b intValue]] = MAX(d.caption[[b intValue]],width);
    }
    int last = arrange(&d,nodes);
    NSMutableArray *objects = [NSMutableArray array];
    NSMutableDictionary *byName = [NSMutableDictionary dictionary];
    NSString *accent = [NSString stringWithFormat:@"#%06X",LMAccentSeed];
    for (int row=0; row<=last; row++) for (int j=0; j<d.rowCount[row]; j++) {
        int index = d.rows[row][j];
        NSDictionary *node = [nodes objectAtIndex:index];
        NSString *kind = [node objectForKey:@"kind"];
        NSString *type = [kind isEqual:@"process"] ? @"rect" : [kind isEqual:@"decision"] ? @"diamond" : @"ellipse";
        NSMutableDictionary *item = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            LNID(),@"id",type,@"type",[node objectForKey:@"label"],@"text",[NSNumber numberWithInt:2],@"width",nil];
        if ([type isEqual:@"diamond"]) [item setObject:accent forKey:@"color"];
        LNSetFrame(item,d.box[index]);
        [byName setObject:item forKey:[node objectForKey:@"key"]];
        [objects addObject:item];
    }
    CGFloat left = CGFLOAT_MAX, right = -CGFLOAT_MAX;
    for (NSDictionary *edge in edges) {
        NSString *a = [edge objectForKey:@"from"], *b = [edge objectForKey:@"to"];
        NSMutableDictionary *wire = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            LNID(),@"id",@"arrow",@"type",[NSNumber numberWithInt:2],@"width",nil];
        if ([edge objectForKey:@"label"]) [wire setObject:[edge objectForKey:@"label"] forKey:@"text"];
        route(&d,[[indices objectForKey:a] intValue],[[indices objectForKey:b] intValue],wire,&left,&right);
        [objects addObject:LNAttach(wire,[byName objectForKey:a],[byName objectForKey:b])];
    }
    return objects;
}
