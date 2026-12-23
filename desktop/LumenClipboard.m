// SPDX-License-Identifier: GPL-2.0-or-later
// A short-lived shell window. The query and previews die with this process.
#import "../kit/LumenUtility.inc"
#import "../kit/LumenForm.inc"
#import "../kit/LumenBar.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#import "../kit/LumenMenu.h"
#include <signal.h>
#include <sys/prctl.h>
#include <sys/socket.h>

static ssize_t exchange(char action, uint64_t key, void *reply, size_t size) {
    char request[32];
    int length=snprintf(request,sizeof(request),"%c%llu",action,(unsigned long long)key);
    if (send(0,request,length,MSG_NOSIGNAL)!=length) _exit(0);
    ssize_t n=recv(0,reply,size,0);
    if (n<=0) _exit(0);
    return n;
}

@interface ClipList : LMRowList {
@public
    NSMutableArray *keys;
    NSMutableDictionary *texts, *thumbnails, *details;
    NSUInteger current;
}
@end

@interface Picker : NSView <NSTextFieldDelegate> {
    ClipList *list;
    LMScrollView *scroll;
    LMBarField *search;
    NSTextField *heading, *hint, *empty, *countLabel;
    NSString *beforeSearch;
    BOOL turningOff, hintError;
    LMBarButton *remove, *clear, *disable, *copyButton, *primary;
    char mode;
    uint64_t newest;
}
- (void)selected;
- (void)layoutPicker;
- (void)invoke:(id)sender;
- (void)commit:(id)sender;
- (BOOL)key:(NSEvent *)event;
- (void)refreshAppearance:(NSNotification *)note;
@end

@interface PickerWindow : LMUtilityWindow
@end
@implementation PickerWindow
- (void)sendEvent:(NSEvent *)event {
    if ([event type]==NSKeyDown && ![LMReview activeIn:self] &&
        [(Picker *)[self contentView] key:event]) return;
    [super sendEvent:event];
}
@end

// Bounded local previews. Never open links, interpret markup or retrieve icons.
static NSString *summary(NSString *value, unsigned *color) {
    NSString *s=[value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([s length]==7 && [s hasPrefix:@"#"] &&
        [[s substringFromIndex:1] rangeOfCharacterFromSet:[[NSCharacterSet
            characterSetWithCharactersInString:@"0123456789abcdefABCDEF"] invertedSet]].location==NSNotFound) {
        *color=strtoul([s UTF8String]+1,NULL,16);
        return @"Color";
    }
    if ([s hasPrefix:@"https://"] || [s hasPrefix:@"http://"]) return @"Link";
    NSUInteger lines=0;
    for (NSUInteger i=0; i<[value length]; ++lines)
        i=NSMaxRange([value lineRangeForRange:NSMakeRange(i,0)]);
    if (lines>1) return [NSString stringWithFormat:@"%lu lines",(unsigned long)lines];
    return [NSString stringWithFormat:@"%lu %@",(unsigned long)[value length],
        [value length]==1 ? @"character" : @"characters"];
}

static NSArray *preview(NSString *s) {
    if ([s length]>240) s=[[s substringToIndex:NSMaxRange([s rangeOfComposedCharacterSequenceAtIndex:239])]
                                stringByAppendingString:@"…"];
    NSMutableArray *lines=[NSMutableArray array];
    for (NSString *line in [s componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *part=[line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if ([part length]) [lines addObject:part];
        if ([lines count]==2) break;
    }
    if (![lines count]) [lines addObject:@"Blank text"];
    return lines;
}

@implementation ClipList
- (void)dealloc {
    [keys release]; [texts release]; [thumbnails release]; [details release];
    [super dealloc];
}
- (NSString *)accessibilityLabel { return @"Clipboard items"; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i>=[keys count]) return nil;
    NSString *s=[texts objectForKey:[keys objectAtIndex:i]];
    NSString *detail=[details objectForKey:[keys objectAtIndex:i]];
    if (detail) return [NSString stringWithFormat:@"%@, %@",s,detail];
    unsigned color;
    return [NSString stringWithFormat:@"%@, %@",summary(s,&color),[preview(s) componentsJoinedByString:@" "]];
}
- (NSRect)rectForRow:(NSUInteger)i {
    return NSMakeRect(0,i*LMSpace10,NSWidth([self bounds]),LMSpace10);
}
- (BOOL)selectRow:(NSUInteger)i {
    if (i>=[keys count]) return NO;
    current=i;
    [self publishRows:keys selected:[keys objectAtIndex:i]];
    [self scrollRectToVisible:[self rectForRow:i]];
    [(Picker *)[[self window] contentView] selected];
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i {
    if (![self selectRow:i]) return NO;
    [(Picker *)[[self window] contentView] invoke:nil];
    return YES;
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
    if (p.y<0) return;
    NSUInteger i=p.y/LMSpace10;
    if ([event clickCount]==2) [self activateRow:i];
    else [self selectRow:i];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    for (NSUInteger i=0;i<[keys count];i++) {
        NSRect row=[self rectForRow:i];
        if (!NSIntersectsRect(row,dirty)) continue;
        [self drawSelectionForRow:i inRect:NSInsetRect(row,LMSpace1,1)];
        NSString *s=[texts objectForKey:[keys objectAtIndex:i]];
        NSString *key=[keys objectAtIndex:i];
        NSImage *image=[thumbnails objectForKey:key];
        NSArray *lines=image ? [NSArray arrayWithObject:s] : preview(s);
        unsigned color=0;
        NSString *detail=image ? [details objectForKey:key] : summary(s,&color);
        CGFloat x=LMSpace4, y=NSMinY(row)+LMSpace3;
        CGFloat width=NSWidth(row)-2*x;
        if (image) {
            NSRect tile=NSMakeRect(x,NSMinY(row)+LMSpace2,LMSpace9+LMSpace6,LMSpace9);
            NSSize size=[image size];
            CGFloat scale=MIN(NSWidth(tile)/size.width,NSHeight(tile)/size.height);
            NSRect dest=NSMakeRect(round(NSMidX(tile)-size.width*scale/2),
                round(NSMidY(tile)-size.height*scale/2),MAX(1,round(size.width*scale)),MAX(1,round(size.height*scale)));
            NSBezierPath *tilePath=[NSBezierPath bezierPathWithRoundedRect:tile xRadius:LMRadiusControl yRadius:LMRadiusControl];
            [LMRawColor(p.surfaceAltBg) setFill]; [tilePath fill];
            [NSGraphicsContext saveGraphicsState];
            [tilePath addClip];
            [image drawInRect:dest fromRect:NSZeroRect operation:NSCompositeSourceOver
                fraction:1 respectFlipped:YES hints:nil];
            [NSGraphicsContext restoreGraphicsState];
            NSBezierPath *tileEdge=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(tile,0.5,0.5)
                xRadius:LMRadiusControl yRadius:LMRadiusControl];
            [LMRawColor(p.border) setStroke]; [tileEdge setLineWidth:LMStrokeRule]; [tileEdge stroke];
            x=NSMaxX(tile)+LMSpace3; width=NSWidth(row)-x-LMSpace4;
        } else if ([detail isEqual:@"Color"]) {
            NSRect chip=NSMakeRect(x,y,LMSpace8,LMSpace8);
            NSBezierPath *shape=[NSBezierPath bezierPathWithRoundedRect:chip xRadius:LMRadiusControl yRadius:LMRadiusControl];
            [LMRawColor(color) setFill]; [shape fill];
            [LMRawColor(p.border) setStroke]; [shape setLineWidth:LMStrokeRule]; [shape stroke];
            x+=LMSpace9; width-=LMSpace9;
        }
        LMDrawLabel([lines firstObject],NSMakeRect(x,y,width,LMTypeBodySize+6),LMFont(LMTypeBodySize,NO),LMRawColor(p.ink));
        NSString *second=[lines count]>1 ? [NSString stringWithFormat:@"%@   ·   %@",detail,[lines lastObject]] : detail;
        LMDrawLabel(second,NSMakeRect(x,y+LMTypeBodyHeight,width,LMTypeLabelSize+6),LMFont(LMTypeLabelSize,NO),LMRawColor(p.muted));
    }
}
@end

@implementation Picker
- (id)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) {
        NSNotificationCenter *nc=[NSNotificationCenter defaultCenter];
        [nc addObserver:self selector:@selector(refreshAppearance:)
            name:LMAppearanceDidChangeNotification object:nil];
        [nc addObserver:self selector:@selector(refreshAppearance:)
            name:GSThemeDidActivateNotification object:nil];
    }
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [list release]; [beforeSearch release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [super resizeSubviewsWithOldSize:old];
    [self layoutPicker];
}
- (void)layoutPicker {
    CGFloat w=NSWidth([self bounds]), h=NSHeight([self bounds]), inset=LMSpace4;
    CGFloat colW=MIN(520.0,MAX(220.0,w-2*inset));
    CGFloat colX=floor((w-colW)/2.0);
    CGFloat colRight=colX+colW;
    if (mode=='0' || mode=='X') {
        if (!heading) return;
        CGFloat btnW=MIN(224.0,colW);
        CGFloat headingH=LMSizeTarget;
        CGFloat hintH=120.0;
        CGFloat btnGap=LMSpace3;
        CGFloat totalH=headingH+LMSpace2+hintH+btnGap+LMSizeRow;
        CGFloat topY=(h>300.0) ? floor((h-totalH)/2.0) : inset;
        CGFloat hintTop=(h>300.0) ? (topY+headingH+LMSpace2) : LMSpace9;
        CGFloat btnY=(h>300.0) ? (hintTop+hintH+btnGap) : (h-LMSpace9);
        CGFloat actualHintH=(h>300.0) ? hintH : MAX(48.0,h-LMSpace9-LMSpace10);
        [heading setFrame:NSMakeRect(colX,topY,colW,headingH)];
        [hint setFrame:NSMakeRect(colX,hintTop,colW,actualHintH)];
        [primary setFrame:NSMakeRect(colRight-btnW,btnY,btnW,LMSizeRow)];
        [self setNeedsDisplay:YES];
        return;
    }
    if (!scroll) return;
    CGFloat countW=MIN(90.0,MAX(56.0,floor(colW*0.25)));
    [heading setFrame:NSMakeRect(colX,LMSpace3,MAX(80.0,colW-countW),LMTypeBodyHeight)];
    [countLabel setFrame:NSMakeRect(colRight-countW,inset,countW,LMTypeLabelHeight)];
    [search setFrame:NSMakeRect(colX,LMSpace8,colW,LMSizeRow)];
    CGFloat scrollTop=LMSpace10+LMSpace6;
    CGFloat hintY=h-124.0;
    CGFloat actionRowY=h-88.0;
    CGFloat bottomRowY=h-48.0;
    CGFloat scrollH=MAX(72.0,(hintY-LMSpace3)-scrollTop);
    NSRect scrollFrame=NSMakeRect(colX,scrollTop,colW,scrollH);
    [scroll setFrame:scrollFrame];
    [empty setFrame:NSInsetRect(scrollFrame,inset,inset)];
    if (list) {
        NSSize contentSize=[scroll contentSize];
        CGFloat contentH=MAX([list->keys count]*LMSpace10,contentSize.height);
        if (fabs(NSWidth([list frame])-contentSize.width)>0.5 ||
            fabs(NSHeight([list frame])-contentH)>0.5) {
            [list setFrameSize:NSMakeSize(contentSize.width,contentH)];
        }
    }
    [hint setFrame:NSMakeRect(colX,hintY,colW,LMSizeTouchTarget)];
    BOOL image=list && [list->keys count]>0 &&
        [list->thumbnails objectForKey:[list->keys objectAtIndex:list->current]]!=nil;
    CGFloat primaryW=image ? 128.0 : 96.0;
    CGFloat removeW=80.0;
    CGFloat copyW=80.0;
    CGFloat clearW=128.0;
    CGFloat disableW=100.0;
    CGFloat copyGap=4.0;
    if (colW<340.0) {
        CGFloat gap=LMSpace2;
        copyGap=gap;
        if (mode=='P' && !image) {
            CGFloat avail=MAX(180.0,colW-2*gap);
            removeW=floor(avail*0.28);
            copyW=floor(avail*0.30);
            primaryW=avail-removeW-copyW;
        } else {
            CGFloat avail=MAX(140.0,colW-gap);
            removeW=MIN(80.0,floor(avail*0.38));
            primaryW=MIN(image ? 128.0 : 96.0,avail-removeW);
        }
        CGFloat bottomAvail=MAX(140.0,colW-gap);
        clearW=MIN(128.0,floor(bottomAvail*0.56));
        disableW=MIN(100.0,bottomAvail-clearW);
    }
    [remove setFrame:NSMakeRect(colX,actionRowY,removeW,LMSizeRow)];
    [primary setFrame:NSMakeRect(colRight-primaryW,actionRowY,primaryW,LMSizeRow)];
    if (copyButton) {
        [copyButton setFrame:NSMakeRect(colRight-primaryW-copyGap-copyW,actionRowY,copyW,LMSizeRow)];
    }
    [clear setFrame:NSMakeRect(colX,bottomRowY,clearW,LMSizeRow)];
    [disable setFrame:NSMakeRect(colRight-disableW,bottomRowY,disableW,LMSizeRow)];
    [self setNeedsDisplay:YES];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    [LMRawColor(p.windowBg) setFill];
    NSRectFill([self bounds]);
    if (scroll) {
        NSRect card=NSInsetRect([scroll frame],-LMStrokeRule/2.0,-LMStrokeRule/2.0);
        NSBezierPath *path=[NSBezierPath bezierPathWithRoundedRect:card
            xRadius:LMRadiusControl yRadius:LMRadiusControl];
        [LMRawColor(p.controlBg) setFill]; [path fill];
        [LMRawColor(p.border) setStroke]; [path setLineWidth:LMStrokeRule]; [path stroke];
    }
}
- (void)refreshAppearance:(NSNotification *)note {
    LMAppearanceRefresh();
    LMPalette p=LMPaletteCurrent();
    if ([self window]) [[self window] setBackgroundColor:LMRawColor(p.windowBg)];
    if (heading) [heading setTextColor:LMRawColor(p.ink)];
    if (countLabel) [countLabel setTextColor:LMRawColor(p.muted)];
    if (hint) [hint setTextColor:LMRawColor(hintError ? p.critical : p.muted)];
    if (empty) [empty setTextColor:LMRawColor(p.muted)];
    if (search) {
        [search setDrawsBackground:YES];
        [search setTextColor:LMRawColor(p.ink)];
        [search setBackgroundColor:LMRawColor(p.controlBg)];
        [search setNeedsDisplay:YES];
    }
    LMBarButton *buttons[]={remove,clear,disable,copyButton,primary};
    for (size_t i=0;i<sizeof(buttons)/sizeof(buttons[0]);i++) {
        if (buttons[i]) [buttons[i] configure:[buttons[i] title] label:[buttons[i] title] selected:NO palette:p];
    }
    if (scroll) {
        [scroll setNeedsDisplay:YES];
        [[scroll verticalScroller] setNeedsDisplay:YES];
    }
    [list setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
}
- (NSTextField *)label:(NSString *)text frame:(NSRect)frame heading:(BOOL)title {
    LMPalette p=LMPaletteCurrent();
    NSTextField *label=[[[NSTextField alloc] initWithFrame:frame] autorelease];
    [label setEditable:NO]; [label setSelectable:NO]; [label setBezeled:NO]; [label setDrawsBackground:NO];
    [label setFont:LMFont(title ? LMTypeHeadingSize : LMTypeLabelSize,title)];
    [label setTextColor:LMRawColor(title ? p.ink : p.muted)];
    [label setStringValue:text]; [[label cell] setWraps:YES];
    [self addSubview:label];
    return label;
}
- (LMBarButton *)button:(NSString *)title x:(CGFloat)x y:(CGFloat)y width:(CGFloat)width
                   main:(BOOL)main destructive:(BOOL)danger {
    LMBarButton *b=[[[LMBarButton alloc] initWithFrame:NSMakeRect(x,y,width,LMSizeRow)] autorelease];
    [b setPrimary:main];
    [b setOutlined:!main];
    [b setDestructive:danger];
    [b configure:title label:title selected:NO palette:LMPaletteCurrent()];
    [b setTarget:self]; [b setAction:@selector(invoke:)];
    [self addSubview:b];
    return b;
}
- (void)selected {
    LMPalette p=LMPaletteCurrent();
    NSUInteger count=[list->keys count];
    BOOL any=count>0;
    [countLabel setStringValue:[NSString stringWithFormat:@"%lu %@",(unsigned long)count,
        count==1 ? @"item" : @"items"]];
    BOOL image=any && [list->thumbnails objectForKey:[list->keys objectAtIndex:list->current]];
    NSString *title=image ? @"Copy Image" : mode=='P' ? @"Paste" : @"Copy";
    [primary configure:title label:title selected:NO palette:p];
    [copyButton setHidden:image];
    [self layoutPicker];
    [primary setNextKeyView:image ? remove : (copyButton ?: remove)];
    hintError=NO;
    [hint setTextColor:LMRawColor(p.muted)];
    [hint setStringValue:image ? @"Copy, then paste in an app that accepts images." :
        mode=='P' ? @"Paste once without changing the clipboard." : @"Paste in the app with its usual shortcut."];
    [remove setEnabled:any]; [primary setEnabled:any]; [copyButton setEnabled:any];
    [clear setEnabled:[list->texts count]>0];
    [empty setHidden:any];
    [empty setStringValue:[list->texts count] ? @"No matches. Try another word." :
        @"Copy something, then press Super+V to find it here."];
}
- (void)filter:(NSUInteger)index {
    NSString *query=[search stringValue];
    if ([query length] && !beforeSearch && [list->keys count])
        beforeSearch=[[list->keys objectAtIndex:list->current] copy];
    [list->keys removeAllObjects];
    NSArray *ordered=[[list->texts allKeys] sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *key in [ordered reverseObjectEnumerator]) {
        NSString *s=[list->texts objectForKey:key];
        NSString *detail=[list->details objectForKey:key];
        if (detail) s=[NSString stringWithFormat:@"%@ %@ photo screenshot %@",s,detail,
            [s hasPrefix:@"JPEG"] ? @"jpg" : @""];
        if (![query length] || [s rangeOfString:query options:NSCaseInsensitiveSearch].location!=NSNotFound)
            [list->keys addObject:key];
    }
    NSUInteger count=[list->keys count];
    if (![query length] && beforeSearch) {
        NSUInteger old=[list->keys indexOfObject:beforeSearch];
        if (old!=NSNotFound) index=old;
        [beforeSearch release]; beforeSearch=nil;
    }
    [list setFrameSize:NSMakeSize([scroll contentSize].width,MAX(count*LMSpace10,[scroll contentSize].height))];
    if (!count) [list publishRows:list->keys selected:nil];
    else [list selectRow:MIN(index,count-1)];
    [self selected];
}
- (void)controlTextDidChange:(NSNotification *)note { [self filter:0]; }
- (void)find:(id)sender {
    if (search) { [[self window] makeFirstResponder:search]; [search selectText:nil]; }
}
- (void)close { [[self window] close]; }
- (void)windowDidResignKey:(NSNotification *)note { [self close]; }
- (void)reviewed:(LMReview *)review {
    if ([review confirmed]) [self commit:turningOff ? disable : clear];
}
- (void)invoke:(id)sender {
    if (sender && (sender==clear || sender==disable) && [list->texts count]) {
        turningOff=sender==disable;
        [LMReview presentIn:[self window] header:0
            title:turningOff ? @"Turn off Clipboard History?" : @"Clear Clipboard History?"
            explanation:turningOff ? @"This clears the list and stops remembering new copies. You can still paste what’s on the clipboard." :
                @"This removes all items from the list, including those outside your search. You can still paste what’s on the clipboard."
            confirm:turningOff ? @"Turn Off" : @"Clear History" target:self action:@selector(reviewed:)];
        return;
    }
    [self commit:sender];
}
- (void)commit:(id)sender {
    char action='?';
    uint64_t key=0;
    NSString *selected=nil;
    if (mode=='0') action='1';
    else if (mode=='X') { [self close]; return; }
    else if (sender && sender==disable) action='0';
    else if (sender && sender==clear) { action='A'; key=newest; }
    else {
        if (![list->keys count]) return;
        selected=[list->keys objectAtIndex:list->current];
        key=[selected longLongValue];
        action=sender && sender==remove ? 'D' :
            ((sender && sender==copyButton) || [list->thumbnails objectForKey:selected]) ? 'C' : mode;
    }
    char result=0;
    exchange(action,key,&result,1);
    if (result!='K') {
        hintError=YES;
        [hint setTextColor:LMRawColor(LMPaletteCurrent().critical)];
        if (result=='!') {
            if (list) { [self close]; return; }
            [hint setStringValue:@"Couldn’t save this setting. Check your home folder permissions."];
            return;
        }
        [hint setStringValue:@"That item is no longer available. Reopen history to refresh."];
        return;
    }
    if (action=='D' || action=='A') {
        for (NSMutableDictionary *map in [NSArray arrayWithObjects:list->texts,list->details,list->thumbnails,nil]) {
            if (action=='D') [map removeObjectForKey:selected];
            else [map removeAllObjects];
        }
        [self filter:list->current];
        [[self window] makeFirstResponder:search];
    } else [self close];
}
- (BOOL)key:(NSEvent *)event {
    if ([[[self window] firstResponder] isKindOfClass:[NSTextView class]] &&
        [(NSTextView *)[[self window] firstResponder] hasMarkedText]) return NO;
    NSString *s=[event charactersIgnoringModifiers];
    if ([s length]!=1) return NO;
    unichar c=[s characterAtIndex:0];
    if (c==27) { [self close]; return YES; }
    id focus=[[self window] firstResponder];
    if (c=='\r' || c==3) {
        if ([focus isKindOfClass:[LMBarButton class]] || focus==list) return NO;
        if (![event isARepeat]) [self invoke:nil];
        return YES;
    }
    if (!list) return NO;
    if (c=='f' && [event modifierFlags]&(NSCommandKeyMask|NSControlKeyMask)) {
        [self find:nil]; return YES;
    }
    if (c==NSDeleteFunctionKey && ![LMReview activeIn:[self window]]) {
        if (![event isARepeat]) [self invoke:remove];
        return YES;
    }
    if (focus!=list && (c==NSDownArrowFunctionKey || c==NSUpArrowFunctionKey)) {
        [list selectRow:c==NSUpArrowFunctionKey ? list->current-1 : list->current+1];
        return YES;
    }
    return NO;
}
- (void)build:(char)state clearOnLock:(BOOL)clearOnLock persist:(BOOL)persist {
    mode=state=='T' ? '0' : state;
    if (mode=='0' || mode=='X') {
        heading=[self label:mode=='0' ? @"Reuse what you copy" : @"History is unavailable"
            frame:NSZeroRect heading:YES];
        NSString *kinds=state=='T' ? @"text copies" : @"text and image copies";
        NSString *offHint=persist
            ? [NSString stringWithFormat:@"Remember up to 20 %@ across logins%@. Change this in Settings → Clipboard.\n\nCopies are saved privately in your account and can include passwords and other unmarked secrets.",
                kinds, clearOnLock ? @", clearing on screen lock" : @""]
            : [NSString stringWithFormat:@"Remember up to 20 %@ in memory %@. Change this in Settings → Clipboard.\n\nCopies can include passwords and other unmarked secrets.",
                kinds, clearOnLock ? @"until you lock or log out" : @"until you log out"];
        hint=[self label:mode=='0' ? offHint
            : @"This desktop can’t read the clipboard. You can still use Copy and Paste in your apps."
            frame:NSZeroRect heading:NO];
        primary=[self button:mode=='0' ? @"Enable Clipboard History" : @"Close"
             x:0 y:0 width:224 main:YES destructive:NO];
        [self layoutPicker];
        [[self window] makeFirstResponder:primary];
        [self refreshAppearance:nil];
        return;
    }
    heading=[self label:@"Search clipboard" frame:NSZeroRect heading:YES];
    countLabel=[self label:@"" frame:NSZeroRect heading:NO];
    [countLabel setAlignment:NSRightTextAlignment];
    search=[[[LMBarField alloc] initWithFrame:NSZeroRect] autorelease];
    [search setFont:LMFont(LMTypeBodySize,NO)]; [search setToolTip:@"Search clipboard"];
    [[search cell] setPlaceholderString:@"Search clipboard"];
    [search setDelegate:self]; [self addSubview:search];
    scroll=[[[LMScrollView alloc] initWithFrame:NSZeroRect] autorelease];
    [scroll setBorderType:NSNoBorder]; [scroll setHasVerticalScroller:YES]; [scroll setDrawsBackground:NO];
    [scroll setVerticalLineScroll:LMSpace10];
    list=[[ClipList alloc] initWithFrame:NSZeroRect];
    [list setTracksHoveredRow:YES];
    list->keys=[NSMutableArray new]; list->texts=[NSMutableDictionary new];
    list->thumbnails=[NSMutableDictionary new]; list->details=[NSMutableDictionary new];
    [scroll setDocumentView:list]; [self addSubview:scroll];
    empty=[self label:@"" frame:NSZeroRect heading:NO];
    for (NSUInteger i=0;i<LMClipboardHistoryEntries;i++) {
        struct { uint64_t id, format, bytes; unsigned char data[65536]; } packet;
        ssize_t n=exchange('L',i,&packet,sizeof(packet));
        n-=offsetof(__typeof__(packet),data);
        if (n<=0) break;
        NSString *key=[NSString stringWithFormat:@"%020llu",(unsigned long long)packet.id];
        if (packet.format) {
            uint32_t dimensions[2];
            if (n<=sizeof(dimensions)) continue;
            memcpy(dimensions,packet.data,sizeof(dimensions));
            NSData *data=[NSData dataWithBytes:packet.data+sizeof(dimensions) length:n-sizeof(dimensions)];
            NSImage *thumb=[[[NSImage alloc] initWithData:data] autorelease];
            if (!thumb || ![thumb isValid] || [thumb size].width<=0 || [thumb size].height<=0) continue;
            NSString *size=packet.bytes>=1048576 ? [NSString stringWithFormat:@"%.1f MiB",packet.bytes/1048576.] :
                [NSString stringWithFormat:@"%.0f KiB",ceil(packet.bytes/1024.)];
            [list->texts setObject:packet.format==1 ? @"PNG image" : @"JPEG image" forKey:key];
            [list->details setObject:[NSString stringWithFormat:@"%u × %u   ·   %@",dimensions[0],dimensions[1],size] forKey:key];
            [list->thumbnails setObject:thumb forKey:key];
        } else {
            NSString *value=[[[NSString alloc] initWithBytes:packet.data length:n encoding:NSUTF8StringEncoding] autorelease];
            if (value) [list->texts setObject:value forKey:key];
        }
        newest=MAX(newest,packet.id);
    }
    hint=[self label:@"" frame:NSZeroRect heading:NO];
    remove=[self button:@"Delete" x:0 y:0 width:80 main:NO destructive:YES];
    if (mode=='P') copyButton=[self button:@"Copy" x:0 y:0 width:80 main:NO destructive:NO];
    primary=[self button:mode=='P' ? @"Paste" : @"Copy" x:0 y:0 width:96 main:YES destructive:NO];
    clear=[self button:@"Clear History" x:0 y:0 width:128 main:NO destructive:YES];
    disable=[self button:@"Turn Off" x:0 y:0 width:100 main:NO destructive:YES];
    [self layoutPicker];
    [search setNextKeyView:list]; [list setNextKeyView:primary];
    [primary setNextKeyView:copyButton ?: remove]; [copyButton setNextKeyView:remove];
    [remove setNextKeyView:clear]; [clear setNextKeyView:disable]; [disable setNextKeyView:search];
    [self filter:0];
    [[self window] makeFirstResponder:search];
    [self refreshAppearance:nil];
}
@end

@interface ClipboardApp : NSObject
@end
@implementation ClipboardApp
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    uint32_t info[4];
    if (exchange('?',0,info,sizeof(info))!=sizeof(info)) _exit(0);
    char state=info[0];
    // The shell knows the active output in logical units even when the
    // AppKit display server exposes physical pixels on a scaled output.
    NSRect screen=[[NSScreen mainScreen] visibleFrame];
    CGFloat w=info[1] ?: NSWidth(screen), h=info[2] ?: NSHeight(screen);
    h-=LMSizePanel+LMSizeHeader+LMSizeDockSlot+2*LMSizeDockMargin;
    NSRect r=NSMakeRect(0,0,MIN(LMLayoutListMax,w-LMSpace4),
        state=='0'||state=='T'||state=='X' ? 268 : MAX(286,MIN(540,h)));
    PickerWindow *window=[[PickerWindow alloc] initWithContentRect:r
        styleMask:NSTitledWindowMask|NSClosableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setContentMinSize:r.size];
    [window setContentMaxSize:r.size];
    [window setTitle:@"Clipboard History"];
    [window setAcceptsMouseMovedEvents:YES];
    Picker *picker=[[Picker alloc] initWithFrame:r];
    [window setContentView:picker]; [window setDelegate:picker];
    NSMenu *menu=LMUtilityMenu([[NSProcessInfo processInfo] processName],@"History",YES);
    [[menu addItemWithTitle:@"Search Clipboard" action:@selector(find:) keyEquivalent:@"f"] setTarget:picker];
    [[[NSApp mainMenu] itemAtIndex:0] setTitle:@"Clipboard History"];
    [window center]; [window makeKeyAndOrderFront:nil];
    [picker build:state clearOnLock:(info[3]&1)!=0 persist:(info[3]&2)!=0];
}
@end

int main(void) {
    prctl(PR_SET_PDEATHSIG,SIGKILL);
    struct timeval timeout={2,0};
    setsockopt(0,SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof(timeout));
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    [NSApplication sharedApplication];
    [NSApp setDelegate:[ClipboardApp new]];
    [NSApp run];
    [pool drain];
    return 0;
}
