// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "LNPages.h"
#import "../kit/LumenFormats.h"

// Render the same marks in AppKit and in the headless exporter. A line goes
// from the origin of its box to its far corner. Labels start at the origin.
typedef enum { LNMinorRule, LNMajorRule, LNMarginRule, LNGuideDot, LNGuideTitle } LNGuide;
typedef void (*LNPageSink)(void *, LNGuide, NSRect, NSString *);

static inline CGFloat LNGuideOpacity(LNGuide style) {
    switch (style) {
        case LNMinorRule: return .21;
        case LNMajorRule: return .44;
        case LNMarginRule: return .54;
        case LNGuideDot: return .36;
        default: return 1;
    }
}
static inline CGFloat LNGuideWidth(LNGuide style, CGFloat zoom) {
    CGFloat width = style==LNGuideDot ? LMStrokeIcon : style==LNMinorRule ? .7 : LMStrokeRule;
    return width/MAX(.5,zoom);
}
static inline void LNPageGuides(NSString *paper, NSUInteger page, CGFloat zoom,
                                void *ctx, LNPageSink emit) {
    NSRect r = LNPageContentRect(page);
    CGFloat x = NSMinX(r), y = NSMinY(r), w = NSWidth(r), h = NSHeight(r);
    CGFloat line = LMSpace6;
    if (zoom < .15) return;
    if ([paper isEqual:@"notebook:cornell"]) {
        CGFloat column = w/4, top = y+3*line, summary = NSMaxY(r)-5*line;
        emit(ctx,LNGuideTitle,NSMakeRect(x,y,column,LMTypeLabelHeight),@"Topic");
        emit(ctx,LNGuideTitle,NSMakeRect(x+w-column,y,column,LMTypeLabelHeight),@"Date");
        emit(ctx,LNMarginRule,NSMakeRect(x,top,w,0),nil);
        emit(ctx,LNMarginRule,NSMakeRect(x+column,top,0,summary-top),nil);
        emit(ctx,LNGuideTitle,NSMakeRect(x,top+LMSpace2,column,LMTypeLabelHeight),@"Cues");
        emit(ctx,LNGuideTitle,NSMakeRect(x+column+LMSpace3,top+LMSpace2,w-column,LMTypeLabelHeight),@"Notes");
        for (CGFloat row=top+2*line; row<summary; row+=line)
            emit(ctx,LNMinorRule,NSMakeRect(x+column,row,w-column,0),nil);
        emit(ctx,LNMarginRule,NSMakeRect(x,summary,w,0),nil);
        emit(ctx,LNGuideTitle,NSMakeRect(x,summary+LMSpace2,w,LMTypeLabelHeight),@"Summary");
        for (CGFloat row=summary+2*line; row<=y+h; row+=line)
            emit(ctx,LNMinorRule,NSMakeRect(x,row,w,0),nil);
    } else if ([paper isEqual:@"notebook:music"]) {
        // Ten staves with space between systems for lyrics and ledger lines.
        CGFloat system = h/10, pitch = LMSpace2;
        for (NSUInteger i=0; i<10; ++i) {
            CGFloat first = y+system*(i+.5)-2*pitch;
            for (NSUInteger j=0; j<5; ++j)
                emit(ctx,LNMajorRule,NSMakeRect(x,first+j*pitch,w,0),nil);
        }
    } else if ([paper isEqual:@"notebook:storyboard"]) {
        CGFloat width = (w-LMSpace6)/2, height = width*9/16;
        for (NSUInteger i=0; i<6; ++i) {
            CGFloat left = x+(width+LMSpace6)*(i%2), top = y+(h/3)*(i/2);
            emit(ctx,LNGuideTitle,NSMakeRect(left,top,width,LMTypeLabelHeight),
                [@"Frame " stringByAppendingString:LMFormatInteger(i+1)]);
            top += line;
            for (NSUInteger edge=0; edge<2; ++edge) {
                emit(ctx,LNMajorRule,NSMakeRect(left,top+edge*height,width,0),nil);
                emit(ctx,LNMajorRule,NSMakeRect(left+edge*width,top,0,height),nil);
                emit(ctx,LNMinorRule,NSMakeRect(left,top+height+(1+edge)*line,width,0),nil);
            }
        }
    } else if ([paper isEqual:@"notebook:engineering"]) {
        // Five subdivisions to each major square. Drop the fine mesh first.
        CGFloat pitch = LMSpace3/2.;
        for (NSUInteger i=0; i*pitch<=h; ++i) {
            LNGuide rule = i%5==0 ? LNMajorRule : LNMinorRule;
            if (rule==LNMinorRule && pitch*zoom<LMSpace1) continue;
            emit(ctx,rule,NSMakeRect(x,y+i*pitch,w,0),nil);
            if (i*pitch<=w) emit(ctx,rule,NSMakeRect(x+i*pitch,y,0,h),nil);
        }
    } else if ([paper isEqual:@"notebook:dots"] || [paper isEqual:@"notebook:grid"] ||
               [paper isEqual:@"notebook:ruled"]) {
        while (line*zoom<LMSpace3) line *= 2;
        for (CGFloat row=y; row<=y+h; row+=line) {
            if ([paper isEqual:@"notebook:dots"]) {
                for (CGFloat col=x; col<=x+w; col+=line)
                    emit(ctx,LNGuideDot,NSMakeRect(col,row,.01,0),nil);
            } else emit(ctx,LNMinorRule,NSMakeRect(x,row,w,0),nil);
        }
        if ([paper isEqual:@"notebook:grid"])
            for (CGFloat col=x; col<=x+w; col+=line)
                emit(ctx,LNMinorRule,NSMakeRect(col,y,0,h),nil);
        if ([paper isEqual:@"notebook:ruled"])
            emit(ctx,LNMarginRule,NSMakeRect(x+2*LMSpace6,y,0,h),nil);
    }
}
