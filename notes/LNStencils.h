// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "LNPages.h"

// Only the individual parts enter the note. Text and uncolored strokes
// follow the paper appearance. Fixed pigments are document colors.
typedef struct {
    NSMutableArray *items;
    NSPoint origin;
} LNStencilPage;

static inline NSDictionary *LNStencilPart(LNStencilPage page, NSString *type, NSRect frame,
                                          CGFloat width, unsigned pigment, NSString *text) {
    NSMutableDictionary *part = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        [[NSUUID UUID] UUIDString],@"id",type,@"type",nil];
    LNSetFrame(part,NSOffsetRect(frame,page.origin.x,page.origin.y));
    if (width) [part setObject:[NSNumber numberWithDouble:width] forKey:@"width"];
    if (pigment) [part setObject:[NSString stringWithFormat:@"#%06X",pigment] forKey:@"color"];
    if (text) [part setObject:text forKey:@"text"];
    NSDictionary *item = [NSDictionary dictionaryWithDictionary:part];
    [page.items addObject:item];
    return item;
}

static inline void LNStencilLabel(LNStencilPage page, CGFloat x, CGFloat y, CGFloat width, NSString *text) {
    LNStencilPart(page,@"text",NSMakeRect(x,y,width,LMTypeBodyHeight),0,0,text);
}

// Each cell is one editable shape. Both ink and agent proposals supply
// validated rectangular rows, including the header. Reserve enough space
// for full-width characters without needing a font server in the agent.
static inline NSArray *LNTableCells(NSArray *rows, BOOL book) {
    NSUInteger columns = [[rows firstObject] count];
    if (!columns || columns>8 || [rows count]>64/columns) return nil;
    CGFloat width = 3*LMSpace10;
    if (book) width = MIN(width,floor(NSWidth(LNPageContentRect(1))/columns));
    LNStencilPage page = { [NSMutableArray array], NSZeroPoint };
    for (NSArray *row in rows) {
        if ([row count]!=columns) return nil;
        CGFloat height = LMSizeTouchTarget;
        for (NSString *label in row) {
            CGFloat lines = ceil([label length]*LMTypeBodySize/(width-2*LMSpace4));
            height = MAX(height,lines*LMTypeBodyHeight+2*LMSpace3);
        }
        BOOL header = ![page.items count];
        CGFloat x = 0;
        for (NSString *label in row) {
            LNStencilPart(page,@"rect",NSMakeRect(x,0,width,height),header ? 2 : LMStrokeRule,
                          header ? LMAccentSeed : 0,[label length] ? label : nil);
            x += width;
        }
        page.origin.y += height;
    }
    return page.items;
}

static inline void LNStencilWire(LNStencilPage page, NSDictionary *from, NSDictionary *to) {
    NSDictionary *wire = [NSDictionary dictionaryWithObjectsAndKeys:[[NSUUID UUID] UUIDString],@"id",
        @"arrow",@"type",@"elbow",@"route",[NSNumber numberWithInt:2],@"width",nil];
    [page.items addObject:LNAttach(wire,from,to)];
}

// An editable landscape in the image well. Even the ridgelines are ordinary
// signed line objects and can be rearranged or replaced with a pasted photo.
static inline void LNStencilPicture(LNStencilPage page, CGFloat x, CGFloat y) {
    unsigned outline = LMPaletteLightOutline;
    LNStencilPart(page,@"rect",NSMakeRect(x,y,144,104),1.5,outline,nil);
    LNStencilPart(page,@"ellipse",NSMakeRect(x+96,y+16,20,20),2,LMAccentSeed,nil);
    LNStencilPart(page,@"line",NSMakeRect(x+16,y+84,42,-52),2,LMAccentSeed,nil);
    LNStencilPart(page,@"line",NSMakeRect(x+58,y+32,42,52),2,LMAccentSeed,nil);
    LNStencilPart(page,@"line",NSMakeRect(x+82,y+62,14,-14),2,outline,nil);
    LNStencilPart(page,@"line",NSMakeRect(x+96,y+48,32,36),2,outline,nil);
}

static inline NSArray *LNStencil(NSString *name, NSPoint center) {
    LNStencilPage page = { [NSMutableArray array], center };
    unsigned outline = LMPaletteLightOutline;
    if ([name isEqual:@"phone"]) {
        page.origin = LNOffset(center,-112,-196);
        LNStencilPart(page,@"rect",NSMakeRect(0,0,224,392),2,0,nil);
        LNStencilPart(page,@"line",NSMakeRect(92,16,40,0),4,0,nil);
        LNStencilLabel(page,20,44,184,@"Trip checklist");
        LNStencilPart(page,@"line",NSMakeRect(20,80,184,0),1,outline,nil);
        LNStencilPart(page,@"check",NSMakeRect(20,104,184,LMTypeBodyHeight),0,0,@"Water bottle");
        LNStencilPart(page,@"check",NSMakeRect(20,148,184,LMTypeBodyHeight),0,0,@"Snacks");
        LNStencilPart(page,@"check",NSMakeRect(20,192,184,LMTypeBodyHeight),0,0,@"Sunscreen");
        LNStencilPart(page,@"check",NSMakeRect(20,236,184,LMTypeBodyHeight),0,0,@"Trail map");
        LNStencilPart(page,@"rect",NSMakeRect(20,296,184,44),2,LMAccentSeed,nil);
        LNStencilLabel(page,77,306,112,@"Add item");
        LNStencilPart(page,@"line",NSMakeRect(80,376,64,0),4,0,nil);
    } else if ([name isEqual:@"browser"]) {
        page.origin = LNOffset(center,-192,-112);
        LNStencilPart(page,@"rect",NSMakeRect(0,0,384,224),2,0,nil);
        for (int i=0; i<3; ++i)
            LNStencilPart(page,@"ellipse",NSMakeRect(16+18*i,23,10,10),1.5,outline,nil);
        LNStencilPart(page,@"rect",NSMakeRect(80,12,288,32),1,outline,nil);
        LNStencilLabel(page,80+LMSizeFieldPad,16,256,@"example.com");
        LNStencilPart(page,@"line",NSMakeRect(0,56,384,0),1,outline,nil);
        LNStencilLabel(page,24,92,176,@"Find your next hike");
        LNStencilPart(page,@"rect",NSMakeRect(24,140,132,44),2,LMAccentSeed,nil);
        LNStencilLabel(page,60,150,88,@"Explore");
        LNStencilPicture(page,216,88);
    } else if ([name isEqual:@"button"]) {
        page.origin = LNOffset(center,-72,-22);
        LNStencilPart(page,@"rect",NSMakeRect(0,0,144,44),2,LMAccentSeed,nil);
        LNStencilLabel(page,36,10,100,@"Continue");
    } else if ([name isEqual:@"field"]) {
        page.origin = LNOffset(center,-128,-38);
        LNStencilLabel(page,0,0,256,@"Email address");
        LNStencilPart(page,@"rect",NSMakeRect(0,32,256,44),1.5,outline,nil);
        LNStencilLabel(page,LMSizeFieldPad,42,256-2*LMSizeFieldPad,@"name@example.com");
    } else if ([name isEqual:@"card"]) {
        page.origin = LNOffset(center,-92,-108);
        LNStencilPart(page,@"rect",NSMakeRect(0,0,184,216),1.5,0,nil);
        LNStencilPicture(page,20,20);
        LNStencilLabel(page,20,144,144,@"Lake trail");
        LNStencilLabel(page,20,172,144,@"Easy · 3 km");
    } else if ([name isEqual:@"flow"]) {
        page.origin = LNOffset(center,-180,-148);
        NSDictionary *draft = LNStencilPart(page,@"ellipse",NSMakeRect(120,0,120,48),2,0,nil);
        NSDictionary *ready = LNStencilPart(page,@"diamond",NSMakeRect(100,88,160,104),2,LMAccentSeed,nil);
        NSDictionary *revise = LNStencilPart(page,@"rect",NSMakeRect(0,248,112,48),2,0,nil);
        NSDictionary *publish = LNStencilPart(page,@"rect",NSMakeRect(248,248,112,48),2,0,nil);
        LNStencilWire(page,draft,ready);
        LNStencilWire(page,ready,revise);
        LNStencilWire(page,ready,publish);
        LNStencilLabel(page,160,12,64,@"Draft");
        LNStencilLabel(page,152,128,80,@"Ready?");
        LNStencilLabel(page,30,260,72,@"Revise");
        LNStencilLabel(page,276,260,72,@"Publish");
        LNStencilLabel(page,68,168,40,@"No");
        LNStencilLabel(page,264,168,40,@"Yes");
    }
    return [NSArray arrayWithArray:page.items];
}
