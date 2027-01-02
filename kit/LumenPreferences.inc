// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenLayout.h"
#import "LumenField.inc"
#import "LumenChoice.h"
#import <AppKit/NSSwitch.h>

// A mixed preference form. The owner supplies ordered rows and stable controls.
// Reflow changes frames only, including while the field editor owns the caret.
@interface LMPreferenceChoice : LMChoice
@end
@implementation LMPreferenceChoice
- (NSString *)accessibilityLabel {
    return [NSString stringWithFormat:@"%@, %@",[self toolTip],[self titleOfSelectedItem] ?: @""];
}
@end

@interface LMPreferenceLabel : NSTextField {
    NSSwitch *toggle; // sibling, retained by its row
}
- (void)activateSwitch:(NSSwitch *)control;
@end
@implementation LMPreferenceLabel
- (id)initWithFrame:(NSRect)frame {
    if (!(self=[super initWithFrame:frame])) return nil;
    [self setEditable:NO]; [self setSelectable:NO]; [self setBordered:NO];
    [self setBezeled:NO]; [self setDrawsBackground:NO]; [[self cell] setWraps:YES];
    return self;
}
- (void)activateSwitch:(NSSwitch *)control { toggle=control; }
- (void)mouseDown:(NSEvent *)event {
    if (toggle && [toggle isEnabled]) {
        [[self window] makeFirstResponder:toggle];
        [toggle accessibilityPerformPress];
    }
}
@end

// The mark that goes with the words of an error under a row.
@interface LMPreferenceMark : NSView
@end
@implementation LMPreferenceMark
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    CGFloat side=MIN(NSWidth([self bounds]),NSHeight([self bounds])), stroke=MAX(LMStrokeRule,side/9);
    NSColor *danger=LMRawColor(p.dark ? LMPaletteDarkDanger : LMPaletteLightDanger);
    NSBezierPath *ring=[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(NSMakeRect(0,0,side,side),stroke,stroke)];
    [danger setStroke]; [ring setLineWidth:stroke]; [ring stroke];
    [danger setFill];
    NSRectFill(NSMakeRect((side-stroke)/2,side*.26,stroke,side*.3));
    NSRectFill(NSMakeRect((side-stroke)/2,side*.64,stroke,stroke));
}
@end

@interface LMPreferenceRow : NSObject {
@public
    LMPreferenceLabel *label, *detail, *note;
    LMPreferenceMark *mark;
    NSArray *noteRoom;
    NSString *noteKey;
    BOOL noteError;
    NSArray *controls;
    CGFloat size, minimum, height, gap, topGap, indent;
    BOOL bold, muted, stacked, separated, sample, hugControls, ungrouped;
    BOOL groupHeader; // A text row that starts a new plate, even after another plate.
    BOOL noteInside; // the one control draws a card, and the note is written at its foot
    NSRect frame, plateRect;
}
- (void)setDetail:(NSString *)text;
@end
@implementation LMPreferenceRow
- (void)setDetail:(NSString *)text {
    if (![text length]) {
        [detail removeFromSuperview];
        [detail release]; detail=nil;
        return;
    }
    if (!detail) detail=[[LMPreferenceLabel alloc] initWithFrame:NSZeroRect];
    [detail setStringValue:text];
    id first=[controls firstObject];
    if ([first isKindOfClass:[NSSwitch class]]) [detail activateSwitch:first];
    if ([label superview] && [detail superview]!=[label superview])
        [[label superview] addSubview:detail];
}
- (void)dealloc {
    [label release]; [detail release]; [note release]; [mark release]; [noteRoom release]; [noteKey release]; [controls release];
    [super dealloc];
}
@end

static CGFloat lmPrefButtonWidth(NSButton *button, NSFont *font, CGFloat scale) {
    NSString *title=[button title] ?: @"";
    CGFloat pt=[font pointSize]>0 ? [font pointSize] : LMTypeLabelSize*scale;
    CGFloat textW=[title length] ? LMStableTextWidth(title,pt,LMTypeMediumWeight) : 0;
    CGFloat imgW=[button image] && [button imagePosition]!=NSNoImage ? [[button image] size].width+LMSpace2 : 0;
    return MAX(round(88*scale),ceil(textW+imgW+2*LMSpace4));
}

// The room its longest words need.
static CGFloat lmPrefChoiceNeed(NSPopUpButton *popup, NSFont *font, CGFloat scale) {
    CGFloat pt=[font pointSize]>0 ? [font pointSize] : LMTypeLabelSize*scale;
    CGFloat widest=0;
    for (NSString *item in [popup itemTitles]) {
        CGFloat iw=LMStableTextWidth(item,pt,LMTypeMediumWeight);
        if (iw>widest) widest=iw;
    }
    return ceil(widest+52*scale);
}

static CGFloat lmPrefChoiceWidth(NSPopUpButton *popup, NSFont *font, CGFloat scale, CGFloat available) {
    return MIN(available,MAX(round(204*scale),lmPrefChoiceNeed(popup,font,scale)));
}

@interface LMPreferences : NSView {
    NSMutableArray *entries;
    NSMutableDictionary *said, *saying, *room;
    NSMutableSet *present;
    LMPreferenceRow *spoke;
    BOOL grouped;
}
// What one row has to say about itself now: what it does, that it is waiting, what it needs or
// that it failed. The words sit under the row, across its width, and belong to it: an error is
// in the danger role with a mark, anything else is muted. Give every row that can speak its
// note at each update, empty when it has nothing to say, under a key of its own. New words
// under a row that was already on the page are announced once. What a row says when it first
// shows, as when the page opens, is read with the page and is not announced. The control may
// be the row's own or a view inside it. The answer is NO when the control is in no row.
// A note opens room under its row, and the row keeps the room of the tallest thing it has said
// until -forgetNotes, so shorter words, or none, move nothing. A row that says something in
// every state has its room from the start.
- (BOOL)setNote:(NSString *)text error:(BOOL)error under:(NSView *)control key:(NSString *)key;
// Leaving the page: rows give back the room their notes opened.
- (void)forgetNotes;
// The last row whose note changed in the last update, to bring wholly into view, or an empty rectangle.
- (NSRect)rowWithNewNote;
// The label with what the row of this control says now, or nil when it says nothing.
- (NSTextField *)noteUnder:(NSView *)control error:(BOOL *)error;
- (void)setGrouped:(BOOL)flag;
- (BOOL)isGrouped;
- (void)beginUpdates;
- (void)endUpdates;
- (LMPreferenceRow *)addRow:(NSString *)title controls:(NSArray *)views;
- (LMPreferenceRow *)entryWith:(NSView *)view;
- (void)fitWidth:(CGFloat)width minimumHeight:(CGFloat)height scale:(CGFloat)scale rtl:(BOOL)rtl;
- (NSRect)rowForView:(NSView *)view;
@end

static BOOL lmRowIsPlated(LMPreferenceRow *row, BOOL grouped) {
    return grouped && row && (row->groupHeader || [row->controls count]>0) && !row->ungrouped && !row->sample;
}

@implementation LMPreferences
- (id)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) {
        entries=[NSMutableArray new]; [self setAutoresizesSubviews:NO];
        said=[NSMutableDictionary new]; saying=[NSMutableDictionary new]; room=[NSMutableDictionary new];
        present=[NSMutableSet new];
    }
    return self;
}
- (void)setGrouped:(BOOL)flag {
    if (grouped==flag) return;
    grouped=flag;
    [self setNeedsDisplay:YES];
}
- (BOOL)isGrouped { return grouped; }
- (void)dealloc { [entries release]; [said release]; [saying release]; [room release]; [present release]; [super dealloc]; }
- (BOOL)isFlipped { return YES; }
- (void)beginUpdates { [entries removeAllObjects]; [saying removeAllObjects]; spoke=nil; }
- (LMPreferenceRow *)entryWith:(NSView *)view {
    for (LMPreferenceRow *row in entries)
        for (NSView *control in row->controls)
            if (view==control || [view isDescendantOf:control]) return row;
    return nil;
}
- (BOOL)setNote:(NSString *)text error:(BOOL)error under:(NSView *)control key:(NSString *)key {
    LMPreferenceRow *row=[self entryWith:control];
    if (!row || ![key length]) return NO;
    text=text ?: @"";
    // Everything this row has said on this visit: it keeps room for the tallest at any width.
    NSMutableArray *words=[room objectForKey:key];
    if ([text length] && ![words containsObject:text]) {
        if (!words) [room setObject:(words=[NSMutableArray array]) forKey:key];
        [words addObject:text];
    }
    [row->noteRoom release]; row->noteRoom=[words copy];
    [row->noteKey release]; row->noteKey=[key copy];
    [saying setObject:text forKey:key];
    if (![words count]) return YES;
    if (!row->note) row->note=[[LMPreferenceLabel alloc] initWithFrame:NSZeroRect];
    [row->note setStringValue:text]; [row->note setToolTip:[text length] ? text : nil];
    row->noteError=error && [text length];
    if (row->noteError && !row->mark) row->mark=[[LMPreferenceMark alloc] initWithFrame:NSZeroRect];
    return YES;
}
- (void)forgetNotes { [room removeAllObjects]; [said removeAllObjects]; [present removeAllObjects]; }
- (NSTextField *)noteUnder:(NSView *)control error:(BOOL *)error {
    LMPreferenceRow *row=[self entryWith:control];
    if (!row || ![[row->note stringValue] length]) return nil;
    if (error) *error=row->noteError;
    return row->note;
}
- (NSRect)rowWithNewNote { return spoke ? spoke->frame : NSZeroRect; }
- (void)endUpdates {
    NSMutableSet *live=[NSMutableSet set];
    for (LMPreferenceRow *row in entries) {
        if (row->label) [live addObject:row->label];
        if (row->detail) {
            if ([row->detail superview]!=self) [self addSubview:row->detail];
            [live addObject:row->detail];
        }
        if (row->note) { [self addSubview:row->note]; [live addObject:row->note]; }
        if (row->noteError) { [self addSubview:row->mark]; [live addObject:row->mark]; }
        [live addObjectsFromArray:row->controls];
    }
    // Say new words once, in the order of the rows, for a row that was here before they were.
    NSMutableSet *here=[NSMutableSet set];
    for (LMPreferenceRow *row in entries) {
        BOOL known=NO;
        for (NSView *control in row->controls) {
            NSValue *one=[NSValue valueWithNonretainedObject:control];
            known=known || [present containsObject:one];
            [here addObject:one];
        }
        NSString *text=row->note ? [row->note stringValue] : @"";
        if (![text length] || !known || [[said objectForKey:row->noteKey] isEqual:text]) continue;
        spoke=row;
        NSAccessibilityPostNotificationWithUserInfo(row->note,NSAccessibilityAnnouncementRequestedNotification,
            [NSDictionary dictionaryWithObject:text forKey:NSAccessibilityAnnouncementKey]);
    }
    [said setDictionary:saying]; [present setSet:here];
    NSWindow *win=[self window];
    id responder=[win firstResponder];
    NSText *editor=win ? [win fieldEditor:NO forObject:nil] : nil;
    for (NSView *v in [[[self subviews] copy] autorelease]) {
        if (![live containsObject:v]) {
            if (win && [responder isKindOfClass:[NSView class]] && [(NSView *)responder isDescendantOf:v]) {
                [win makeFirstResponder:nil];
                responder=nil;
            }
            if (editor && ([editor delegate]==(id)v || ([editor superview] && [editor isDescendantOf:v]))) {
                [win endEditingFor:v];
                if ([editor delegate]==(id)v) [editor setDelegate:nil];
            }
            [v removeFromSuperview];
        }
    }
    [self setNeedsDisplay:YES];
}
- (LMPreferenceRow *)addRow:(NSString *)title controls:(NSArray *)views {
    LMPreferenceRow *row=[[[LMPreferenceRow alloc] init] autorelease];
    [entries addObject:row];
    row->controls=[views copy]; row->size=LMTypeLabelSize;
    row->minimum=LMSizeTarget; row->gap=LMSpace2;
    if ([title length]) {
        row->label=[[LMPreferenceLabel alloc] initWithFrame:NSZeroRect];
        [row->label setStringValue:title]; [self addSubview:row->label];
        id first=[views firstObject];
        if ([first isKindOfClass:[NSSwitch class]]) [row->label activateSwitch:first];
        if ([first isKindOfClass:[LMLabeledField class]]) [first setFieldLabel:row->label];
        if (first && ![first toolTip]) [first setToolTip:title];
    }
    for (NSView *v in views) if ([v superview]!=self) [self addSubview:v];
    return row;
}
- (NSRect)rowForView:(NSView *)view {
    LMPreferenceRow *row=[self entryWith:view];
    return row ? row->frame : NSZeroRect;
}
- (void)fitWidth:(CGFloat)width minimumHeight:(CGFloat)height scale:(CGFloat)scale rtl:(BOOL)rtl {
    CGFloat w=LMFormWidth(width,LMPageInset(width)), x=floor((width-w)/2);
    CGFloat y=LMLayoutPageInset;
    LMPalette p=LMPaletteCurrent();
    NSFont *font=LMFont(LMTypeLabelSize*scale,NO);
    NSFont *detailFont=LMFont(LMTypeCaptionSize*scale,NO);
    NSUInteger totalEntries=[entries count];
    for (NSUInteger rowIdx=0; rowIdx<totalEntries; rowIdx++) {
        LMPreferenceRow *row=[entries objectAtIndex:rowIdx];
        BOOL plated=lmRowIsPlated(row,grouped);
        BOOL prevPlated=!row->groupHeader && rowIdx>0 && lmRowIsPlated([entries objectAtIndex:rowIdx-1],grouped);
        LMPreferenceRow *next=rowIdx+1<totalEntries ? [entries objectAtIndex:rowIdx+1] : nil;
        BOOL nextPlated=lmRowIsPlated(next,grouped) && !next->groupHeader;
        if (row->topGap>0 && y>LMLayoutPageInset && !prevPlated) y+=row->topGap;
        CGFloat top=y;
        CGFloat padX=plated ? MIN(LMSpace4,floor(w*0.05)) : 0;
        CGFloat baseRx=x+padX, baseRw=MAX(80,w-2*padX);
        CGFloat ind=row->indent>0 ? MIN(floor(baseRw*0.24),row->indent) : 0;
        CGFloat rx=rtl ? baseRx : baseRx+ind, rw=MAX(80,baseRw-ind);
        if (plated) y+=round((prevPlated ? 10 : 12)*scale);
        NSUInteger count=[row->controls count];
        NSFont *labelFont=LMFontWeight(row->size*scale, row->bold ? LMTypeSemiBoldWeight :
            (count && !row->muted ? LMTypeMediumWeight : LMTypeRegularWeight));
        CGFloat target=row->height ?: MAX(LMSizeControl,ceil([font defaultLineHeightForFont])+LMSpace3);
        CGFloat minWidth=row->minimum;
        BOOL toggle=NO, allPlainButtons=(count>0);
        for (id v in row->controls) {
            if ([v isKindOfClass:[NSSwitch class]]) toggle=YES;
            if (!([v isKindOfClass:[NSButton class]] && ![v isKindOfClass:[NSPopUpButton class]] &&
                  ![v isKindOfClass:[NSSwitch class]])) allPlainButtons=NO;
            else if (!row->hugControls)
                minWidth=MAX(minWidth,ceil([font widthOfString:[v title]])+LMSpace7);
            if ([v isKindOfClass:[NSControl class]] && ![v isKindOfClass:[NSSwitch class]] && !row->sample) [v setFont:font];
            // GNUstep clips a multi-line button title even when the cell wraps.
            // After moving it to its own line, fit only the oversized command.
            if ([v isMemberOfClass:[NSButton class]]) {
                CGFloat size=[font pointSize];
                while (size>LMTypeLabelSize && [[v font] widthOfString:[v title]]+LMSpace7>rw)
                    [v setFont:LMFont(--size,NO)];
            }
            if ([v isKindOfClass:[NSTextField class]]) {
                if (![(NSTextField *)v currentEditor]) {
                    [v setTextColor:LMColorInk()];
                    if ([v isEditable]) {
                        NSColor *bg=LMRawColor(plated ? p.windowBg : p.controlBg);
                        if (![[v backgroundColor] isEqual:bg]) [v setBackgroundColor:bg];
                    }
                }
            }
        }
        CGFloat hugRowWidth=0;
        if (row->hugControls && allPlainButtons) {
            for (NSButton *b in row->controls) hugRowWidth+=lmPrefButtonWidth(b,font,scale);
            if (count>1) hugRowWidth+=(count-1)*LMSpace2;
        }
        CGFloat available=rw;
        if (row->label) {
            CGFloat labelWidth=ceil([labelFont widthOfString:[row->label stringValue]])+LMSpace2;
            CGFloat column=toggle ? rw-LMSizeSwitchWidth-LMSpace3 :
                (row->hugControls && allPlainButtons && hugRowWidth>0 && hugRowWidth<=rw*0.52) ? (rw-hugRowWidth-LMSpace3) :
                (row->detail ? floor(rw*0.46) : floor(rw*0.38));
            CGFloat neededRight=(row->hugControls && allPlainButtons) ? hugRowWidth : count*(minWidth+LMSpace2)-LMSpace2;
            // A menu whose longest words would be cut beside its label gets a line of its own.
            if (count==1 && [[row->controls firstObject] isKindOfClass:[NSPopUpButton class]])
                neededRight=MAX(neededRight,MIN(rw,lmPrefChoiceNeed([row->controls firstObject],font,scale)));
            BOOL stack=row->stacked || (!toggle && (labelWidth>column-LMSpace2 || column+neededRight>rw));
            CGFloat lw=count && !stack ? column-LMSpace2 : rw;
            [row->label setFont:labelFont];
            [row->label setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
            [row->label setTextColor:LMRawColor(row->muted ? p.muted : p.ink)];
            CGFloat lh=ceil([[row->label stringValue] boundingRectWithSize:NSMakeSize(MAX(1,lw-LMSpace1),CGFLOAT_MAX)
                options:NSStringDrawingUsesLineFragmentOrigin attributes:[NSDictionary dictionaryWithObject:labelFont
                forKey:NSFontAttributeName]].size.height)+LMSpace1;
            CGFloat dh=0;
            if (row->detail) {
                [row->detail setFont:detailFont];
                [row->detail setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
                [row->detail setTextColor:LMRawColor(p.muted)];
                dh=ceil([[row->detail stringValue] boundingRectWithSize:NSMakeSize(MAX(1,lw-LMSpace1),CGFLOAT_MAX)
                    options:NSStringDrawingUsesLineFragmentOrigin attributes:[NSDictionary dictionaryWithObject:detailFont
                    forKey:NSFontAttributeName]].size.height)+2;
            }
            CGFloat totalLabelH=lh+(dh>0 ? 2+dh : 0);
            if (count && !stack) {
                available=rw-column;
                target=MAX(target,totalLabelH);
            }
            CGFloat ly=y+(count && !stack ? floor((target-totalLabelH)/2) : 0);
            CGFloat lx=rtl ? rx+rw-lw : rx;
            [row->label setFrame:NSMakeRect(lx,ly,lw,lh)];
            if (row->detail) [row->detail setFrame:NSMakeRect(lx,ly+lh+2,lw,dh)];
            if (!count || stack) y+=totalLabelH+(count ? LMSpace1 : 0);
        }
        if (count) {
            CGFloat areaX=rx+(rtl ? 0 : rw-available);
            CGFloat controlH=row->height ?: MAX(LMSizeControl,ceil([font defaultLineHeightForFont])+LMSpace3);
            CGFloat centerOffset=floor((target-controlH)/2);
            id firstCtrl=[row->controls firstObject];
            BOOL singleInlineChoice=(count==1 && row->label && !row->stacked && available<rw &&
                [firstCtrl isKindOfClass:[NSPopUpButton class]]);
            BOOL labelAndTrailingBtn=(count==2 && [firstCtrl isKindOfClass:[LMPreferenceLabel class]] &&
                [[row->controls objectAtIndex:1] isKindOfClass:[NSButton class]] &&
                ![[row->controls objectAtIndex:1] isKindOfClass:[NSPopUpButton class]]);
            BOOL fieldAndButtons=(count>=2 && [firstCtrl isKindOfClass:[NSTextField class]] &&
                ![firstCtrl isKindOfClass:[LMPreferenceLabel class]]);
            if (fieldAndButtons) {
                for (NSUInteger k=1;k<count;k++) {
                    id c=[row->controls objectAtIndex:k];
                    if (!([c isKindOfClass:[NSButton class]] && ![c isKindOfClass:[NSPopUpButton class]] &&
                          ![c isKindOfClass:[NSSwitch class]])) { fieldAndButtons=NO; break; }
                }
            }
            if (row->hugControls && allPlainButtons) {
                BOOL trailingAlign=(row->label && !row->stacked && available<rw && hugRowWidth<=available);
                CGFloat cx=trailingAlign ? (areaX+available-hugRowWidth) : areaX;
                CGFloat cy=y+(trailingAlign ? MAX(0,centerOffset) : 0);
                CGFloat lineMaxY=cy+controlH;
                for (NSButton *b in row->controls) {
                    CGFloat bw=MIN(available,lmPrefButtonWidth(b,font,scale));
                    if (!trailingAlign && cx>areaX && cx+bw>areaX+available) {
                        cx=areaX;
                        cy=lineMaxY+LMSpace2;
                    }
                    NSRect cell=NSMakeRect(cx,cy,bw,controlH);
                    if (rtl) cell.origin.x=(areaX+available)-NSMaxX(cell)+areaX;
                    [b setFrame:cell];
                    cx+=bw+LMSpace2;
                    lineMaxY=MAX(lineMaxY,cy+controlH);
                }
                y=MAX(y+target,lineMaxY);
            } else if (singleInlineChoice) {
                NSPopUpButton *pop=(NSPopUpButton *)firstCtrl;
                CGFloat cw=MIN(available,MAX(minWidth,lmPrefChoiceWidth(pop,font,scale,available)));
                NSRect cell=NSMakeRect(areaX+available-cw,y+MAX(0,centerOffset),cw,controlH);
                if (rtl) cell.origin.x=(areaX+available)-NSMaxX(cell)+areaX;
                [pop setFrame:cell];
                y+=target;
            } else if (labelAndTrailingBtn) {
                LMPreferenceLabel *valLbl=(LMPreferenceLabel *)firstCtrl;
                NSButton *actBtn=(NSButton *)[row->controls objectAtIndex:1];
                CGFloat bw=MIN(available*0.5,lmPrefButtonWidth(actBtn,font,scale));
                CGFloat lw2=MAX(40,available-bw-LMSpace2);
                CGFloat lh2=ceil([[valLbl stringValue] boundingRectWithSize:NSMakeSize(MAX(1,lw2-LMSpace1),CGFLOAT_MAX)
                    options:NSStringDrawingUsesLineFragmentOrigin attributes:[NSDictionary dictionaryWithObject:[valLbl font]
                    forKey:NSFontAttributeName]].size.height)+LMSpace1;
                CGFloat rowH=MAX(target,MAX(controlH,lh2));
                NSRect c0=NSMakeRect(areaX,y+floor((rowH-lh2)/2),lw2,lh2);
                NSRect c1=NSMakeRect(areaX+available-bw,y+floor((rowH-controlH)/2),bw,controlH);
                if (rtl) {
                    c0.origin.x=(areaX+available)-NSMaxX(c0)+areaX;
                    c1.origin.x=(areaX+available)-NSMaxX(c1)+areaX;
                }
                [valLbl setFrame:c0];
                [actBtn setFrame:c1];
                y+=rowH;
            } else if (fieldAndButtons) {
                CGFloat btnsW=0;
                for (NSUInteger k=1;k<count;k++)
                    btnsW+=lmPrefButtonWidth((NSButton *)[row->controls objectAtIndex:k],font,scale)+LMSpace2;
                if (available>=round(140*scale)+btnsW) {
                    CGFloat fw2=available-btnsW;
                    NSRect fCell=NSMakeRect(areaX,y+MAX(0,centerOffset),fw2,controlH);
                    if (rtl) fCell.origin.x=(areaX+available)-NSMaxX(fCell)+areaX;
                    [firstCtrl setFrame:fCell];
                    CGFloat bx=areaX+fw2+LMSpace2;
                    for (NSUInteger k=1;k<count;k++) {
                        NSButton *b=(NSButton *)[row->controls objectAtIndex:k];
                        CGFloat bw=lmPrefButtonWidth(b,font,scale);
                        NSRect bCell=NSMakeRect(bx,y+MAX(0,centerOffset),bw,controlH);
                        if (rtl) bCell.origin.x=(areaX+available)-NSMaxX(bCell)+areaX;
                        [b setFrame:bCell];
                        bx+=bw+LMSpace2;
                    }
                    y+=target;
                } else {
                    NSRect fCell=NSMakeRect(areaX,y,available,controlH);
                    [firstCtrl setFrame:fCell];
                    CGFloat cy=y+controlH+LMSpace2, cx=areaX, lineMaxY=cy+controlH;
                    for (NSUInteger k=1;k<count;k++) {
                        NSButton *b=(NSButton *)[row->controls objectAtIndex:k];
                        CGFloat bw=MIN(available,lmPrefButtonWidth(b,font,scale));
                        if (cx>areaX && cx+bw>areaX+available) { cx=areaX; cy=lineMaxY+LMSpace2; }
                        NSRect bCell=NSMakeRect(cx,cy,bw,controlH);
                        if (rtl) bCell.origin.x=(areaX+available)-NSMaxX(bCell)+areaX;
                        [b setFrame:bCell];
                        cx+=bw+LMSpace2;
                        lineMaxY=MAX(lineMaxY,cy+controlH);
                    }
                    y=MAX(y+target,lineMaxY); // the words beside may be taller
                }
            } else if (row->sample && count==1) {
                NSView *sampleView=[row->controls firstObject];
                if ([sampleView isKindOfClass:[NSTextField class]]) // all of the sample, on as many lines as it takes
                    target=MAX(target,ceil([[(NSTextField *)sampleView stringValue]
                        boundingRectWithSize:NSMakeSize(MAX(1,available-2*LMSpace3-LMSpace1),CGFLOAT_MAX)
                        options:NSStringDrawingUsesLineFragmentOrigin attributes:[NSDictionary dictionaryWithObject:[(NSTextField *)sampleView font]
                        forKey:NSFontAttributeName]].size.height)+LMSpace1+2*LMSpace2);
                NSRect plate=NSMakeRect(areaX,y,available,target);
                [sampleView setFrame:NSInsetRect(plate,LMSpace3,LMSpace2)];
                y=NSMaxY(plate);
            } else {
                NSUInteger cols=MIN(count,MAX(1,(NSInteger)floor((available+LMSpace2)/(minWidth+LMSpace2))));
                NSUInteger lines=(count+cols-1)/cols;
                NSRect area=NSMakeRect(areaX,y,available,lines*(target+LMSpace2)-LMSpace2);
                BOOL numeric=count==2 && [firstCtrl isKindOfClass:[NSSlider class]];
                CGFloat numberWidth=MIN(available*.4,ceil([font widthOfString:@"00000"])+LMSpace6);
                NSUInteger i=0;
                for (NSView *v in row->controls) {
                    NSRect cell=LMGridCell(area,cols,lines,i++,LMSpace2);
                    if (numeric && cols==2) {
                        if (i==1) cell.size.width=available-numberWidth-LMSpace2;
                        else { cell.origin.x=NSMaxX(area)-numberWidth; cell.size.width=numberWidth; }
                    } else if (toggle && count==1) {
                        cell=NSMakeRect(NSMaxX(area)-LMSizeSwitchWidth,y+floor((target-LMSizeSwitchHeight)/2),
                            LMSizeSwitchWidth,LMSizeSwitchHeight);
                    }
                    if ([v isKindOfClass:[LMPreferenceLabel class]]) {
                        CGFloat lh=ceil([[(NSTextField *)v stringValue] boundingRectWithSize:NSMakeSize(MAX(1,cell.size.width-LMSpace1),CGFLOAT_MAX)
                            options:NSStringDrawingUsesLineFragmentOrigin attributes:[NSDictionary dictionaryWithObject:[(NSTextField *)v font]
                            forKey:NSFontAttributeName]].size.height)+LMSpace1;
                        cell.origin.y+=MAX(0,floor((cell.size.height-lh)/2));
                        cell.size.height=lh;
                        area.size.height=MAX(area.size.height,lh);
                    }
                    if (rtl) cell.origin.x=NSMaxX(area)-NSMaxX(cell)+NSMinX(area);
                    // Room for the ring around a switch, which draws itself in the middle.
                    [v setFrame:[v isKindOfClass:[NSSwitch class]] ? NSInsetRect(cell,-LMSpace1,-LMSpace1) : cell];
                }
                y=NSMaxY(area);
            }
        }
        if (row->note) {
            // Under the label and the control, which stay where they were without it.
            BOOL inside=row->noteInside && count==1;
            if (inside) { rx+=LMSpace3; rw=MAX(1,rw-2*LMSpace3); y-=LMSpace3; }
            CGFloat side=round(LMTypeCaptionSize*scale)+2, lead=side+LMSpace1, nw=MAX(1,rw-lead);
            NSDictionary *face=[NSDictionary dictionaryWithObject:detailFont forKey:NSFontAttributeName];
            CGFloat nh=0;
            for (NSString *words in row->noteRoom)
                nh=MAX(nh,ceil([words boundingRectWithSize:NSMakeSize(MAX(1,nw-LMSpace1),CGFLOAT_MAX)
                    options:NSStringDrawingUsesLineFragmentOrigin attributes:face].size.height)+2);
            y+=LMSpace1;
            CGFloat inset=row->noteError ? lead : 0;
            [row->note setFont:detailFont];
            [row->note setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
            [row->note setTextColor:LMRawColor(row->noteError ? (p.dark ? LMPaletteDarkDanger : LMPaletteLightDanger) : p.muted)];
            [row->note setFrame:NSMakeRect(rtl ? rx : rx+inset,y,rw-inset,nh)];
            if (row->noteError) {
                CGFloat line=ceil([detailFont defaultLineHeightForFont]);
                [row->mark setFrame:NSMakeRect(rtl ? rx+rw-side : rx,y+floor((line-side)/2)+1,side,side)];
                [row->mark setNeedsDisplay:YES];
            }
            y+=nh;
            if (inside) {
                y+=LMSpace3;
                NSView *card=[row->controls firstObject];
                NSRect grown=[card frame];
                grown.size.height=y-NSMinY(grown);
                [card setFrame:grown];
            }
        }
        if (plated) {
            y+=round((nextPlated ? 10 : 12)*scale);
            row->plateRect=NSMakeRect(x,top,w,y-top);
            row->frame=row->plateRect;
            if (!nextPlated) y+=MAX(LMSpace4,row->gap);
        } else {
            row->plateRect=NSZeroRect;
            row->frame=NSMakeRect(x,top,w,y-top);
            y+=row->gap;
        }
    }
    [self setFrameSize:NSMakeSize(width,MAX(height,y+LMLayoutPageInset))];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    [LMColorWindowBg() setFill]; NSRectFill(dirty);
    NSUInteger count=[entries count], idx=0;
    while (idx<count) {
        LMPreferenceRow *row=[entries objectAtIndex:idx];
        if (!lmRowIsPlated(row,grouped)) { idx++; continue; }
        NSUInteger end=idx;
        while (end+1<count) {
            LMPreferenceRow *next=[entries objectAtIndex:end+1];
            if (!lmRowIsPlated(next,grouped) || next->groupHeader) break;
            end++;
        }
        NSRect plate=NSUnionRect(row->plateRect,((LMPreferenceRow *)[entries objectAtIndex:end])->plateRect);
        if (NSIntersectsRect(plate,dirty)) {
            BOOL rtl=LMViewIsRTL(self);
            NSRect box=NSInsetRect(plate,0.5,0.5);
            NSBezierPath *card=[NSBezierPath bezierPathWithRoundedRect:box xRadius:LMRadiusPlate yRadius:LMRadiusPlate];
            [LMRawColor(p.controlBg) setFill]; [card fill];
            CGFloat inset=MIN(LMSpace4,floor(NSWidth(plate)*0.05));
            CGFloat innerW=MAX(80,NSWidth(plate)-2*inset);
            [[LMRawColor(p.border) colorWithAlphaComponent:0.65] setFill];
            for (NSUInteger k=idx; k<end; k++) {
                LMPreferenceRow *r0=[entries objectAtIndex:k], *r1=[entries objectAtIndex:k+1];
                NSRect band=r0->plateRect;
                CGFloat subInd=r1->indent>0 ? MIN(floor(innerW*0.24),r1->indent) : 0;
                CGFloat hx=NSMinX(plate)+inset+(rtl ? 0 : subInd);
                NSRectFillUsingOperation(NSMakeRect(hx,floor(NSMaxY(band)),
                    MAX(0,innerW-subInd),LMStrokeRule),NSCompositeSourceOver);
            }
            [LMRawColor(p.border) setStroke]; [card setLineWidth:LMStrokeRule]; [card stroke];
        }
        idx=end+1;
    }
    for (LMPreferenceRow *row in entries) {
        if (row->sample && [row->controls count]==1) {
            NSRect box=NSInsetRect(row->frame,0.5,0.5);
            NSBezierPath *plate=[NSBezierPath bezierPathWithRoundedRect:box xRadius:LMRadiusControl yRadius:LMRadiusControl];
            [LMRawColor(p.controlBg) setFill]; [plate fill];
            [LMRawColor(p.border) setStroke]; [plate setLineWidth:LMStrokeRule]; [plate stroke];
        }
        if (!lmRowIsPlated(row,grouped) && row->separated && row->gap>=LMSpace4) {
            [LMColorBorder() setFill];
            NSRectFill(NSMakeRect(NSMinX(row->frame),NSMaxY(row->frame)+floor(row->gap/2),NSWidth(row->frame),LMStrokeRule));
        }
    }
}
@end
