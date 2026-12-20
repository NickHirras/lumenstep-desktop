// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenKit.h"

// Keep pop-up selection in the owning Wayland surface. A transient menu
// window cannot assume a global screen position or grab the pointer.
@interface LMChoiceMenu : NSView {
    NSPopUpButton *button;
    NSInteger first, highlight, count;
    NSRect box;
}
- (void)open:(NSPopUpButton *)sender;
@end

@interface LMChoice : NSPopUpButton
@end

@implementation LMChoice
- (void)mouseDown:(NSEvent *)event {
    if (![self isEnabled] || ![self numberOfItems]) return;
    LMChoiceMenu *menu=[LMChoiceMenu new];
    [menu open:self]; [menu release];
}
- (void)keyDown:(NSEvent *)event { [self mouseDown:event]; }
@end

@implementation LMChoiceMenu
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)lumenBlocksScrollMomentum { return YES; }
- (void)open:(NSPopUpButton *)sender {
    button=[sender retain];
    NSView *root=[[sender window] contentView];
    [self setFrame:[root bounds]];
    [root addSubview:self];
    NSRect r=[self convertRect:[sender bounds] fromView:sender];
    // Keep the field visible, including in short appointment editors.
    CGFloat below=NSHeight([self bounds])-NSMaxY(r)-9, above=NSMinY(r)-9;
    BOOL up=below<MIN(11,[sender numberOfItems])*31+8 && above>below;
    NSInteger capacity=MAX(1,(NSInteger)(((up?above:below)-8)/31));
    count=MIN(MIN(11,capacity),[sender numberOfItems]);
    highlight=MAX(0,[sender indexOfSelectedItem]);
    first=MAX(0,MIN(highlight-count/2,[sender numberOfItems]-count));
    CGFloat height=count*31+8;
    CGFloat width=MIN(MAX(NSWidth(r),88),NSWidth([self bounds])-16);
    CGFloat x=MAX(8,MIN(NSMinX(r),NSWidth([self bounds])-width-8));
    CGFloat y=up?NSMinY(r)-height-1:NSMaxY(r)+1;
    box=NSMakeRect(x,MAX(8,MIN(y,NSHeight([self bounds])-height-8)),width,height);
    [[self window] makeFirstResponder:self];
}
- (void)dealloc { [button release]; [super dealloc]; }
- (void)drawRect:(NSRect)dirty {
    LMFill(NSInsetRect(box,-1,-1),0xc2ccdb,8);
    LMFill(box,0xffffff,7);
    for (NSInteger i=0;i<count;i++) {
        CGFloat top=NSMinY(box)+4+i*31;
        NSInteger index=first+i;
        if (index==highlight) LMFill(NSMakeRect(box.origin.x+4,top,box.size.width-8,31),0xdceafd,5);
        if (index==[button indexOfSelectedItem]) LMFill(NSMakeRect(box.origin.x+11,top+12,7,7),0x1766d8,3);
        LMLabel([button itemTitleAtIndex:index],box.origin.x+25,top+7,box.size.width-43,13,
                index==highlight,index==highlight ? 0x175da4 : 0x27364d);
    }
    if ([button numberOfItems]>count) {
        CGFloat h=box.size.height*count/[button numberOfItems];
        LMFill(NSMakeRect(NSMaxX(box)-8,box.origin.y+first*box.size.height/[button numberOfItems],4,h),0x93a4be,2);
    }
}
- (void)finish:(BOOL)apply {
    [self retain];
    [[self window] makeFirstResponder:button];
    [self removeFromSuperview];
    if (apply) {
        [button selectItemAtIndex:highlight];
        [button sendAction:[button action] to:[button target]];
    }
    [self autorelease];
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
    if (!NSPointInRect(p,NSInsetRect(box,0,4))) { [self finish:NO]; return; }
    highlight=first+(NSInteger)((p.y-box.origin.y-4)/31);
    [self finish:YES];
}
- (void)scrollWheel:(NSEvent *)event {
    first=MAX(0,MIN(first+([event deltaY]>0 ? -1 : 1),[button numberOfItems]-count));
    highlight=MAX(first,MIN(first+count-1,highlight));
    [self setNeedsDisplay:YES];
}
- (void)keyDown:(NSEvent *)event {
    NSString *s=[event charactersIgnoringModifiers];
    if (![s length]) return;
    switch ([s characterAtIndex:0]) {
        case 27: [self finish:NO]; return;
        case '\r': case '\n': [self finish:YES]; return;
        case NSUpArrowFunctionKey: highlight--; break;
        case NSDownArrowFunctionKey: highlight++; break;
        case NSHomeFunctionKey: highlight=0; break;
        case NSEndFunctionKey: highlight=[button numberOfItems]-1; break;
        default:
            for (NSInteger i=1;i<=[button numberOfItems];i++) {
                NSInteger index=(highlight+i)%[button numberOfItems];
                if ([[[button itemTitleAtIndex:index] lowercaseString] hasPrefix:[s lowercaseString]]) {
                    highlight=index; break;
                }
            }
    }
    highlight=MAX(0,MIN(highlight,[button numberOfItems]-1));
    first=MAX(highlight-count+1,MIN(first,highlight));
    [self setNeedsDisplay:YES];
}
@end
