// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNAgent.h"
#import "LNLibrary.h"
#import "LNDiagram.h"
#import "LNStencils.h"
#import "LNPages.h"
#import "LNLayerModel.h"

// The bridge advertises the schema. Validate again in the owner, including
// for direct clients. Only the owner supplies the note and selected IDs.
static NSString *parameters(NSString *action) {
    if (![action isKindOfClass:[NSString class]]) return nil;
    if ([action isEqual:@"selection"]) return @"";
    if ([action isEqual:@"inspect"]) return @"id";
    if ([action isEqual:@"render"]) return @"id revision";
    if ([action isEqual:@"compare"]) return @"id source_revision";
    if ([action isEqual:@"patch"]) return @"id revision updates objects";
    if ([action isEqual:@"wireframe"]) return @"title controls";
    if ([action isEqual:@"table"]) return @"title columns rows";
    if ([action isEqual:@"annotate"]) return @"id revision annotations";
    if ([action isEqual:@"review"]) return @"id revision findings";
    return nil;
}

BOOL LNAgentAction(NSString *action) { return parameters(action)!=nil; }

static BOOL fields(id row, NSString *names) {
    if (![row isKindOfClass:[NSDictionary class]]) return NO;
    NSArray *keys=[names componentsSeparatedByString:@" "];
    for (id k in row) if (![keys containsObject:k]) return NO;
    return YES;
}

static BOOL list(id array, NSUInteger limit) {
    return [array isKindOfClass:[NSArray class]] && [array count] && [array count]<=limit;
}

static BOOL words(id text, NSUInteger limit) {
    return [text isKindOfClass:[NSString class]] && [text length]<=limit &&
        [[text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] length] &&
        [text rangeOfString:[NSString stringWithFormat:@"%C",(unichar)0]].location==NSNotFound;
}

static BOOL commitID(id value) {
    if (![value isKindOfClass:[NSString class]] || ([value length]!=40 && [value length]!=64)) return NO;
    NSCharacterSet *hex=[NSCharacterSet characterSetWithCharactersInString:@"0123456789ABCDEFabcdef"];
    return [value rangeOfCharacterFromSet:[hex invertedSet]].location==NSNotFound;
}

static BOOL editable(NSDictionary *o) {
    if ([[o objectForKey:@"locked"] boolValue]) return NO;
    return LNShape(o) || LNConnector(o) || [LNKind(o) isEqual:@"text"] || [LNKind(o) isEqual:@"check"];
}

static NSDictionary *proposal(NSArray *additions, NSArray *replacements) {
    if (![additions count] && ![replacements count]) return LNError(@"Check the proposed changes.");
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithBool:YES],@"ok",
        additions ?: [NSArray array],@"additions",replacements ?: [NSArray array],@"replacements",nil];
}

static NSDictionary *patch(NSDictionary *request, NSArray *objects) {
    NSArray *updates=[request objectForKey:@"updates"], *entries=[request objectForKey:@"objects"];
    if ((updates && !list(updates,64)) || (entries && !list(entries,64)) || [updates count]+[entries count]>64)
        return LNError(@"Propose up to 64 changes at once.");
    NSMutableDictionary *byID=[NSMutableDictionary dictionary];
    for (NSDictionary *o in objects) [byID setObject:o forKey:LNKey(o)];
    NSMutableArray *changes=[NSMutableArray array];
    NSMutableSet *seen=[NSMutableSet set];
    for (NSDictionary *row in updates) {
        if (![row isKindOfClass:[NSDictionary class]] || !words(LNKey(row),128) ||
            [seen containsObject:LNKey(row)]) return LNError(@"Specify one update per item.");
        NSDictionary *next=LNPatchedObject([byID objectForKey:LNKey(row)],row);
        if (!next) return LNError(@"Check the changed fields and choose an editable item.");
        [changes addObject:next];
        [byID setObject:next forKey:LNKey(row)];
        [seen addObject:LNKey(row)];
    }
    NSArray *added=entries ? LNLinkedAdditions(entries,byID) : nil;
    if (entries && !added) return LNError(@"Check the proposed additions and connector endpoints.");
    return proposal(added,changes);
}

// Use ordinary stencil parts. There is no new file format, view class or
// executable control in a wireframe, and every cell remains editable.
static NSArray *wireframe(NSArray *controls) {
    if (!list(controls,24)) return nil;
    LNStencilPage page={ [NSMutableArray array], NSMakePoint(LMSpace8,LMSpace8) };
    CGFloat width=6*LMSpace10, y=LMSpace6;
    for (NSDictionary *control in controls) {
        if (!fields(control,@"kind label")) return nil;
        NSString *kind=[control objectForKey:@"kind"], *label=[control objectForKey:@"label"];
        if (!LNDiagramLabel(label,80)) return nil;
        BOOL heading=[kind isEqual:@"heading"], field=[kind isEqual:@"field"], button=[kind isEqual:@"button"];
        BOOL check=[kind isEqual:@"check"];
        if (!heading && !field && !button && !check && ![kind isEqual:@"text"]) return nil;
        CGFloat lines=ceil([label length]*LMTypeBodySize/(width-2*LMSpace4));
        CGFloat height=MAX(LMSizeTarget,lines*LMTypeBodyHeight+2*LMSpace2);
        if (field || button) {
            LNStencilPart(page,@"rect",NSMakeRect(LMSpace6,y,width,height),button ? 2 : 1,
                          button ? LMAccentSeed : LMPaletteLightOutline,label);
        } else {
            LNStencilPart(page,check ? @"check" : @"text",NSMakeRect(LMSpace6,y,width,height),
                          0,heading ? LMAccentSeed : 0,label);
        }
        y+=height+LMSpace3;
    }
    LNStencilPart(page,@"rect",NSMakeRect(0,0,width+2*LMSpace6,y+LMSpace3),2,0,nil);
    // Put the outer frame behind the controls for hit testing.
    NSArray *parts=page.items;
    return [[NSArray arrayWithObject:[parts lastObject]] arrayByAddingObjectsFromArray:
        [parts subarrayWithRange:NSMakeRange(0,[parts count]-1)]];
}

static NSArray *table(NSArray *columns, NSArray *rows) {
    if (!list(columns,8) || !list(rows,31) || [columns count]*([rows count]+1)>64) return nil;
    NSArray *grid=[[NSArray arrayWithObject:columns] arrayByAddingObjectsFromArray:rows];
    for (NSArray *row in grid) {
        if (!list(row,8) || [row count]!=[columns count]) return nil;
        for (NSString *label in row) if (!LNDiagramLabel(label,80)) return nil;
    }
    return LNTableCells(grid,NO);
}

// Keep observations tied to the actual object, even for an imported page.
// A finding is an ordinary check the reader can mark done after acceptance.
static NSArray *observations(NSArray *rows, NSDictionary *note, BOOL review) {
    if (!list(rows,32)) return nil;
    NSArray *objects=[note objectForKey:@"objects"];
    BOOL book=LNNotebook([note objectForKey:@"paper"]);
    CGFloat width=6*LMSpace10, x=0;
    if (!book) for (NSDictionary *o in objects) x=MAX(x,NSMaxX(LNFrame(o))+LMSpace6);
    NSMutableArray *added=[NSMutableArray array];
    for (NSDictionary *row in rows) {
        if (!fields(row,review ? @"target text action" : @"target text")) return nil;
        NSString *key=[row objectForKey:@"target"], *text=[row objectForKey:@"text"];
        NSString *action=[row objectForKey:@"action"];
        if (!words(key,128) || !words(text,512) || (review && !words(action,512))) return nil;
        NSDictionary *target=LNFind(objects,key);
        if (!target || LNArtworkOpacity(note,target)<=0) return nil;
        if (review) text=[NSString stringWithFormat:@"%@\n%@",text,action];
        CGFloat y=NSMinY(LNFrame(target));
        CGFloat height=0;
        for (NSString *line in [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]])
            height+=MAX(1,ceil([line length]*LMTypeBodySize/(width-LMSpace8)))*LMTypeBodyHeight;
        if (book) x=LNPageWidth-LNPageMargin-width;
        NSRect box=NSMakeRect(x,y,width,height+LMSpace2);
        for (NSDictionary *previous in added) {
            if (NSIntersectsRect(box,LNFrame(previous))) box.origin.y=NSMaxY(LNFrame(previous))+LMSpace3;
        }
        NSMutableDictionary *item=[NSMutableDictionary dictionaryWithObjectsAndKeys:
            LNID(),@"id",key,@"anchor",review ? @"check" : @"text",@"type",text,@"text",nil];
        LNSetFrame(item,box);
        [added addObject:item];
    }
    return added;
}

NSDictionary *LNAgentRequest(NSDictionary *request, NSDictionary *note, NSArray *selectedIDs) {
    if (![request isKindOfClass:[NSDictionary class]]) return LNError(@"Check the Notes request.");
    NSString *action=[request objectForKey:@"action"], *keys=parameters(action);
    id agent=[request objectForKey:@"agent"];
    if (!keys || !fields(request,[keys length] ? [@"action agent " stringByAppendingString:keys] : @"action agent") ||
        (agent && (![agent isKindOfClass:[NSNumber class]] || strcmp([agent objCType],@encode(BOOL)))))
        return LNError(@"Check the Notes request.");
    if ([action isEqual:@"wireframe"] || [action isEqual:@"table"]) {
        if (!words([request objectForKey:@"title"],200)) return LNError(@"Give the new note a title.");
        return proposal([action isEqual:@"table"] ?
            table([request objectForKey:@"columns"],[request objectForKey:@"rows"]) :
            wireframe([request objectForKey:@"controls"]),nil);
    }
    BOOL selection=[action isEqual:@"selection"], render=[action isEqual:@"render"];
    if (![[note objectForKey:@"shared"] boolValue] || [note objectForKey:@"trash"] ||
        (!selection && ![LNKey(note) isEqual:LNKey(request)])) return LNError(@"That note is unavailable.");
    NSString *revision=[note objectForKey:@"revision"];
    if (!selection && ![action isEqual:@"compare"] && ![action isEqual:@"inspect"] &&
        ![revision isEqual:[request objectForKey:@"revision"]]) return LNError(@"Read the latest note and try again.");
    NSArray *objects=LNVisibleArtwork(note);
    if ([action isEqual:@"patch"]) {
        NSDictionary *plan=patch(request,objects);
        for (NSDictionary *o in [plan objectForKey:@"replacements"])
            if (LNArtworkLocked(note,o)) return LNError(@"Unlock the layer before changing its artwork.");
        return plan;
    }
    if ([action isEqual:@"annotate"]) return proposal(observations([request objectForKey:@"annotations"],note,NO),nil);
    if ([action isEqual:@"review"]) return proposal(observations([request objectForKey:@"findings"],note,YES),nil);

    NSMutableDictionary *result=[NSMutableDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:YES],@"ok",LNKey(note),@"id",revision,@"revision",nil];
    if (selection || render) {
        if (!list(selectedIDs,64)) return LNError(@"Select up to 64 items in a shared note.");
        NSSet *selected=[NSSet setWithArray:selectedIDs];
        NSMutableArray *items=[NSMutableArray array];
        for (NSDictionary *o in objects) if ([selected containsObject:LNKey(o)]) {
            if (render && !editable(o)) return LNError(@"Select only text, checklists, shapes and connectors.");
            [items addObject:o];
        }
        if ([items count]!=[selectedIDs count]) return LNError(@"The selection changed. Select the items again.");
        [result setObject:LNSharedObjects(items) forKey:@"objects"];
    } else if ([action isEqual:@"inspect"]) {
        NSMutableArray *diagram=[NSMutableArray array], *nodes=[NSMutableArray array], *edges=[NSMutableArray array];
        for (NSDictionary *o in objects) if (LNShape(o) || LNConnector(o)) [diagram addObject:o];
        for (NSDictionary *o in LNSharedObjects(diagram)) [(LNShape(o) ? nodes : edges) addObject:o];
        [result setObject:nodes forKey:@"nodes"];
        [result setObject:edges forKey:@"edges"];
    } else if ([action isEqual:@"compare"]) {
        NSString *given=[request objectForKey:@"source_revision"];
        if (!commitID(given)) return LNError(@"Supply a full Git commit ID.");
        NSString *source=[[note objectForKey:@"capture"] objectForKey:@"revision"];
        if (!commitID(source)) return LNError(@"This note has no recorded source revision.");
        [result setObject:[NSNumber numberWithBool:[source caseInsensitiveCompare:given]==NSOrderedSame] forKey:@"matches"];
    }
    return result;
}
