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
- (BOOL)accessibilityPerformPress {
    if (![self isEnabled]) return NO;
    [self mouseDown:nil]; return YES;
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

@interface LMPreferenceRow : NSObject {
@public
    LMPreferenceLabel *label;
    NSArray *controls;
    CGFloat size, minimum, height, gap;
    BOOL bold, muted, stacked, separated, sample;
    NSRect frame;
}
@end
@implementation LMPreferenceRow
- (void)dealloc { [label release]; [controls release]; [super dealloc]; }
@end

@interface LMPreferences : NSView {
    NSMutableArray *entries;
}
- (void)beginUpdates;
- (void)endUpdates;
- (LMPreferenceRow *)addRow:(NSString *)title controls:(NSArray *)views;
- (void)fitWidth:(CGFloat)width minimumHeight:(CGFloat)height scale:(CGFloat)scale rtl:(BOOL)rtl;
- (NSRect)rowForView:(NSView *)view;
@end

@implementation LMPreferences
- (id)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) {
        entries=[NSMutableArray new]; [self setAutoresizesSubviews:NO];
    }
    return self;
}
- (void)dealloc { [entries release]; [super dealloc]; }
- (BOOL)isFlipped { return YES; }
- (void)beginUpdates { [entries removeAllObjects]; }
- (void)endUpdates {
    NSMutableSet *live=[NSMutableSet set];
    for (LMPreferenceRow *row in entries) {
        if (row->label) [live addObject:row->label];
        [live addObjectsFromArray:row->controls];
    }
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
    for (LMPreferenceRow *row in entries)
        if ([row->controls containsObject:view]) return row->frame;
    return NSZeroRect;
}
- (void)fitWidth:(CGFloat)width minimumHeight:(CGFloat)height scale:(CGFloat)scale rtl:(BOOL)rtl {
    CGFloat w=LMFormWidth(width,LMPageInset(width)), x=floor((width-w)/2);
    CGFloat y=LMLayoutPageInset;
    LMPalette p=LMPaletteCurrent();
    NSFont *font=LMFont(LMTypeLabelSize*scale,NO);
    for (LMPreferenceRow *row in entries) {
        CGFloat top=y;
        NSUInteger count=[row->controls count];
        NSFont *labelFont=LMFont(row->size*scale,row->bold);
        CGFloat target=row->height ?: MAX(LMSizeControl,ceil([font defaultLineHeightForFont])+LMSpace3);
        CGFloat minWidth=row->minimum;
        BOOL toggle=NO;
        for (id v in row->controls) {
            if ([v isKindOfClass:[NSSwitch class]]) toggle=YES;
            else if ([v isKindOfClass:[NSButton class]] && ![v isKindOfClass:[NSPopUpButton class]])
                minWidth=MAX(minWidth,ceil([font widthOfString:[v title]])+LMSpace7);
            if ([v isKindOfClass:[NSControl class]] && ![v isKindOfClass:[NSSwitch class]] && !row->sample) [v setFont:font];
            // GNUstep clips a multi-line button title even when the cell wraps.
            // After moving it to its own line, fit only the oversized command.
            if ([v isMemberOfClass:[NSButton class]]) {
                CGFloat size=[font pointSize];
                while (size>LMTypeLabelSize && [[v font] widthOfString:[v title]]+LMSpace7>w)
                    [v setFont:LMFont(--size,NO)];
            }
            if ([v isKindOfClass:[NSTextField class]]) {
                [v setTextColor:LMColorInk()];
                if ([v isEditable]) [v setBackgroundColor:LMRawColor(p.controlBg)];
            }
        }
        CGFloat available=w;
        if (row->label) {
            CGFloat labelWidth=ceil([labelFont widthOfString:[row->label stringValue]])+LMSpace2;
            CGFloat column=toggle ? w-LMSizeSwitchWidth : floor(w*.36);
            BOOL stack=row->stacked || (!toggle && (labelWidth>column-LMSpace2 ||
                column+count*(minWidth+LMSpace2)-LMSpace2>w));
            CGFloat lw=count && !stack ? column-LMSpace2 : w;
            [row->label setFont:labelFont];
            [row->label setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
            [row->label setTextColor:LMRawColor(row->muted ? p.muted : p.ink)];
            CGFloat lh=ceil([[row->label stringValue] boundingRectWithSize:NSMakeSize(MAX(1,lw-LMSpace2),CGFLOAT_MAX)
                options:NSStringDrawingUsesLineFragmentOrigin attributes:[NSDictionary dictionaryWithObject:labelFont
                forKey:NSFontAttributeName]].size.height)+LMSpace1;
            if (count && !stack) {
                available=w-column;
                target=MAX(target,lh);
            }

            [row->label setFrame:NSMakeRect(rtl ? x+w-lw : x,y+(count && !stack ? floor((target-lh)/2) : 0),lw,lh)];
            if (!count || stack) y+=lh+(count ? LMSpace1 : 0);
        }
        if (count) {
            NSUInteger cols=MIN(count,MAX(1,(NSInteger)floor((available+LMSpace2)/(minWidth+LMSpace2))));
            NSUInteger lines=(count+cols-1)/cols;
            NSRect area=NSMakeRect(x+(rtl ? 0 : w-available),y,available,lines*(target+LMSpace2)-LMSpace2);
            BOOL numeric=count==2 && [[row->controls firstObject] isKindOfClass:[NSSlider class]];
            CGFloat numberWidth=MIN(available*.4,ceil([font widthOfString:@"00000"])+LMSpace6);
            NSUInteger i=0;
            for (NSView *v in row->controls) {
                NSRect cell=LMGridCell(area,cols,lines,i++,LMSpace2);
                if (numeric && cols==2) {
                    if (i==1) cell.size.width=available-numberWidth-LMSpace2;
                    else { cell.origin.x=NSMaxX(area)-numberWidth; cell.size.width=numberWidth; }
                }
                if ([v isKindOfClass:[LMPreferenceLabel class]]) {
                    CGFloat lh=ceil([[(NSTextField *)v stringValue] boundingRectWithSize:NSMakeSize(MAX(1,cell.size.width-LMSpace2),CGFLOAT_MAX)
                        options:NSStringDrawingUsesLineFragmentOrigin attributes:[NSDictionary dictionaryWithObject:[(NSTextField *)v font]
                        forKey:NSFontAttributeName]].size.height)+LMSpace1;
                    cell.origin.y+=MAX(0,floor((cell.size.height-lh)/2));
                    cell.size.height=lh;
                    area.size.height=MAX(area.size.height,lh);
                }
                if (rtl) cell.origin.x=NSMaxX(area)-NSMaxX(cell)+NSMinX(area);
                [v setFrame:cell];
            }
            y=NSMaxY(area);
        }
        row->frame=NSMakeRect(x,top,w,y-top);
        y+=row->gap;
    }
    [self setFrameSize:NSMakeSize(width,MAX(height,y+LMLayoutPageInset))];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    [LMColorWindowBg() setFill]; NSRectFill(dirty);
    [LMColorBorder() setFill];
    for (LMPreferenceRow *row in entries) if (row->separated && row->gap>=LMSpace4)
        NSRectFill(NSMakeRect(NSMinX(row->frame),NSMaxY(row->frame)+LMSpace2,NSWidth(row->frame),LMStrokeRule));
}
@end
