// SPDX-License-Identifier: GPL-2.0-or-later
// A short-lived shell window. The query and previews die with this process.
#import "../kit/LumenUtility.inc"
#import "../kit/LumenForm.inc"
#import "../kit/LumenBar.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#import "../kit/LumenMenu.h"
#import "../kit/LumenPhoto.h"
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

// Mirrors struct row and the row flags in clipboard-seat.c.
struct row { uint64_t id, format, bytes; uint32_t flags, seconds, text, unused; };
enum { ROW_PINNED = 1, ROW_SECRET = 2, ROW_SCANNING = 4, ROW_JSON = 8, ROW_SHOWS_SECRET = 16 };
enum { RowText = 65536, RowWords = 4096 };

@interface Clip : NSObject {
@public
    NSString *text;         // A secret arrives as a masked label.
    NSString *revealed, *detail, *words, *flatWords;
    NSImage *thumbnail;
    uint32_t flags;
    NSTimeInterval expires;
}
- (BOOL)matches:(NSString *)query;
- (NSString *)excerptFor:(NSString *)query;
- (NSString *)badge;
- (void)setWords:(NSString *)value;
@end

@interface ClipList : LMRowList {
@public
    NSMutableArray *keys;
    NSMutableDictionary *clips;
    NSString *query;
    NSUInteger current;
}
- (Clip *)currentClip;
- (NSUInteger)place;
- (void)step:(NSInteger)by;
@end

@interface Picker : NSView <NSTextFieldDelegate> {
    ClipList *list;
    LMScrollView *scroll;
    LMBarField *search;
    NSTextField *heading, *hint, *empty, *countLabel;
    NSString *beforeSearch;
    BOOL turningOff, hintError;
    NSMutableArray *facts;      // Before history is on: a title and a sentence for each fact.
    CGFloat factsTop, factsBottom;
    LMBarButton *remove, *clear, *disable, *copyButton, *primary;
    LMBarButton *pin, *plain, *ask;     // Pin becomes Reveal on a secret.
    char mode;
    uint64_t newest;
}
- (void)selected;
- (void)layoutPicker;
- (CGFloat)height:(NSTextField *)field width:(CGFloat)width;
- (void)invoke:(id)sender;
- (void)commit:(id)sender;
- (BOOL)key:(NSEvent *)event;
- (void)refreshAppearance:(NSNotification *)note;
- (void)refresh;
- (void)explain:(char)result;
@end

@interface PickerWindow : LMUtilityWindow
@end
@implementation PickerWindow
- (void)sendEvent:(NSEvent *)event {
    if ([event type]==NSKeyDown && ![LMReview activeIn:self] &&
        [(Picker *)[self contentView] key:event]) return;
    [super sendEvent:event];
}
// Edit → Copy would otherwise take Ctrl+Shift+C.
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if ([event type]==NSKeyDown && ![LMReview activeIn:self] &&
        [event modifierFlags]&(NSControlKeyMask|NSCommandKeyMask) &&
        [(Picker *)[self contentView] key:event]) return YES;
    return [super performKeyEquivalent:event];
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

@implementation Clip
- (void)dealloc {
    [text release]; [revealed release]; [detail release]; [words release]; [flatWords release];
    [thumbnail release];
    [super dealloc];
}
- (void)setWords:(NSString *)value {
    if (![value length]) return;
    [words release]; [flatWords release];
    words=[value copy];
    flatWords=[[[words componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]
        componentsJoinedByString:@" "] copy];
}
- (BOOL)matches:(NSString *)query {
    NSString *s=text;
    if (thumbnail) s=[NSString stringWithFormat:@"%@ %@ photo screenshot %@ %@",text,detail,
        [text hasPrefix:@"JPEG"] ? @"jpg" : @"",flatWords ?: @""];
    else if (flags&ROW_SECRET) s=[NSString stringWithFormat:@"Secret %@",text];
    return [s rangeOfString:query options:NSCaseInsensitiveSearch].location!=NSNotFound;
}
- (NSString *)excerptFor:(NSString *)query {
    NSArray *lines=[words componentsSeparatedByString:@"\n"];
    if ([query length]) for (NSString *line in lines) {
        NSUInteger at=[line rangeOfString:query options:NSCaseInsensitiveSearch].location;
        if (at==NSNotFound) continue;
        if (at<=20) return line;
        // Keep a late match in view.
        return [@"…" stringByAppendingString:[line substringFromIndex:
            [line rangeOfComposedCharacterSequenceAtIndex:at-12].location]];
    }
    return [lines count] ? [lines objectAtIndex:0] : nil;
}
- (NSString *)badge {
    int minutes=MAX(1,(int)ceil((expires-[[NSProcessInfo processInfo] systemUptime])/60.0));
    return [NSString stringWithFormat:@"Secret · %dm · RAM only",minutes];
}
@end

@implementation ClipList
- (void)dealloc {
    [keys release]; [clips release]; [query release];
    [super dealloc];
}
- (Clip *)currentClip { return current<[keys count] ? [clips objectForKey:[keys objectAtIndex:current]] : nil; }
- (NSString *)accessibilityLabel { return @"Clipboard items"; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i>=[keys count]) return nil;
    Clip *clip=[clips objectForKey:[keys objectAtIndex:i]];
    NSString *s=clip->text;
    unsigned color;
    if (clip->flags&ROW_SECRET) s=[NSString stringWithFormat:@"%@, %@",[clip badge],clip->revealed ?: s];
    else if (!clip->thumbnail)
        s=[NSString stringWithFormat:@"%@, %@",summary(s,&color),[preview(s) componentsJoinedByString:@" "]];
    else {
        s=[NSString stringWithFormat:@"%@, %@",s,clip->detail];
        if (clip->words) s=[NSString stringWithFormat:@"%@, Text in image: %@",s,[clip excerptFor:query]];
        else if (clip->flags&ROW_SHOWS_SECRET) s=[s stringByAppendingString:@", Shows a key or password"];
    }
    return clip->flags&ROW_PINNED ? [@"Pinned, " stringByAppendingString:s] : s;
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
// With nothing selected, the arrows start at the item beside the one that went.
- (NSUInteger)place {
    if (current!=NSNotFound) return current;
    return [rowSelection focusIndex]==NSNotFound ? 0 : [rowSelection focusIndex];
}
- (void)step:(NSInteger)by { [self selectRow:current==NSNotFound ? [self place] : current+by]; }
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
        Clip *clip=[clips objectForKey:[keys objectAtIndex:i]];
        NSString *s=clip->revealed ?: clip->text;
        NSImage *image=clip->thumbnail;
        BOOL secret=(clip->flags&ROW_SECRET)!=0;
        NSArray *lines=image ? [NSArray arrayWithObject:s] : preview(s);
        unsigned color=0;
        NSString *detail=image ? clip->detail : summary(s,&color);
        if (clip->words) {
            NSString *size=[[detail componentsSeparatedByString:@"   ·   "] objectAtIndex:0];
            lines=[NSArray arrayWithObjects:[NSString stringWithFormat:@"%@   ·   %@",s,size],
                [clip excerptFor:query],nil];
            detail=@"Text in image";
            if (NSWidth(row)<360) {     // Keep the words, not their caption.
                detail=[lines lastObject];
                lines=[NSArray arrayWithObject:[lines objectAtIndex:0]];
            }
        } else if (clip->flags&ROW_SHOWS_SECRET) {
            lines=[NSArray arrayWithObjects:s,@"Shows a key or password",nil];
        }
        CGFloat x=LMSpace4, y=NSMinY(row)+LMSpace3;
        CGFloat width=NSWidth(row)-2*x;
        if (clip->flags&ROW_PINNED) {
            LMDrawIcon(LMIconPin,NSMakeRect(NSMaxX(row)-x-LMSizeIcon,y+2,LMSizeIcon,LMSizeIcon),
                LMRawColor(p.accentText),NO);
            width-=LMSizeIcon+LMSpace2;
        }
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
            width-=NSMaxX(tile)+LMSpace3-x; x=NSMaxX(tile)+LMSpace3;
        } else if ([detail isEqual:@"Color"]) {
            NSRect chip=NSMakeRect(x,y,LMSpace8,LMSpace8);
            NSBezierPath *shape=[NSBezierPath bezierPathWithRoundedRect:chip xRadius:LMRadiusControl yRadius:LMRadiusControl];
            [LMRawColor(color) setFill]; [shape fill];
            [LMRawColor(p.border) setStroke]; [shape setLineWidth:LMStrokeRule]; [shape stroke];
            x+=LMSpace9; width-=LMSpace9;
        }
        LMDrawLabel([lines firstObject],NSMakeRect(x,y,width,LMTypeBodySize+6),LMFont(LMTypeBodySize,NO),LMRawColor(p.ink));
        if (secret) {
            // Color alone never marks a secret. The words are the badge.
            NSFont *font=LMFont(LMTypeCaptionSize,NO);
            NSString *badge=[clip badge];
            CGFloat w=ceil([badge sizeWithAttributes:[NSDictionary dictionaryWithObject:font
                forKey:NSFontAttributeName]].width);
            NSRect pill=NSMakeRect(x,y+LMTypeBodyHeight,MIN(width,w+2*LMSpace2),LMTypeLabelHeight);
            NSBezierPath *shape=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(pill,0.5,0.5)
                xRadius:LMRadiusControl yRadius:LMRadiusControl];
            [LMRawColor(p.surfaceAltBg) setFill]; [shape fill];
            [LMRawColor(p.border) setStroke]; [shape setLineWidth:LMStrokeRule]; [shape stroke];
            LMDrawLabel(badge,NSMakeRect(x+LMSpace2,NSMinY(pill)+2,NSWidth(pill)-2*LMSpace2+2,LMTypeCaptionSize+6),
                font,LMRawColor(p.ink));
            CGFloat after=NSMaxX(pill)+LMSpace2;
            if (clip->revealed && [lines count]>1) LMDrawLabel([lines lastObject],
                NSMakeRect(after,NSMinY(pill),x+width-after,LMTypeLabelSize+6),LMFont(LMTypeLabelSize,NO),LMRawColor(p.muted));
            continue;
        }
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
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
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
        if (facts) {
            // Room for the mark, then text on one shared edge.
            CGFloat textX=colX+LMSizeTarget+LMSpace3, textW=colRight-textX, y=inset;
            [heading setFrame:NSMakeRect(textX,y,textW,LMTypeHeadingHeight)];
            CGFloat hintH=[self height:hint width:textW];
            [hint setFrame:NSMakeRect(textX,y+LMTypeHeadingHeight,textW,hintH)];
            y+=MAX(LMSizeTarget,LMTypeHeadingHeight+hintH)+LMSpace4;
            factsTop=y;
            for (NSUInteger i=0;i<[facts count];i+=2) {
                NSTextField *title=[facts objectAtIndex:i], *detail=[facts objectAtIndex:i+1];
                CGFloat detailH=[self height:detail width:textW-LMSpace3];
                y+=LMSpace2;
                [title setFrame:NSMakeRect(textX,y,textW-LMSpace3,LMTypeLabelHeight)];
                [detail setFrame:NSMakeRect(textX,y+LMTypeLabelHeight,textW-LMSpace3,detailH)];
                y+=LMTypeLabelHeight+detailH+LMSpace2;
            }
            factsBottom=y;
            [primary setFrame:NSMakeRect(colRight-btnW,y+LMSpace4,btnW,LMSizeRow)];
            [self setNeedsDisplay:YES];
            return;
        }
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
    CGFloat extraRowY=h-128.0;
    BOOL narrow=colW<400.0;
    CGFloat hintH=narrow && h>=400.0 ? 2*LMTypeLabelHeight : LMTypeLabelHeight;   // Room to wrap
    CGFloat hintY=extraRowY-LMSpace1-hintH;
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
    [hint setFrame:NSMakeRect(colX,hintY,colW,hintH)];
    BOOL image=[list currentClip] && [list currentClip]->thumbnail;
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
    // Fixed edges, so nothing moves as the selection changes between kinds.
    CGFloat pinW=narrow ? floor((colW-2*copyGap)*0.24) : 80.0;
    CGFloat askW=narrow ? floor((colW-2*copyGap)*0.42) : 136.0;
    CGFloat plainW=narrow ? colW-2*copyGap-pinW-askW : image ? 168.0 : 112.0;
    [pin setFrame:NSMakeRect(colX,extraRowY,pinW,LMSizeRow)];
    [ask setFrame:NSMakeRect(colRight-askW,extraRowY,askW,LMSizeRow)];
    [plain setFrame:NSMakeRect(colRight-askW-copyGap-plainW,extraRowY,plainW,LMSizeRow)];
    [clear setFrame:NSMakeRect(colX,bottomRowY,clearW,LMSizeRow)];
    [disable setFrame:NSMakeRect(colRight-disableW,bottomRowY,disableW,LMSizeRow)];
    [self setNeedsDisplay:YES];
}
- (CGFloat)height:(NSTextField *)field width:(CGFloat)width {
    return LMTextHeight([field stringValue],[field font],width);
}
- (CGFloat)firstUseHeight { return NSMaxY([primary frame])+LMSpace4; }
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    [LMRawColor(p.windowBg) setFill];
    NSRectFill([self bounds]);
    if (facts) {
        CGFloat x=NSMinX([heading frame])-LMSizeTarget-LMSpace3, right=NSMaxX([heading frame]);
        LMFill(NSMakeRect(x,LMSpace4,LMSizeTarget,LMSizeTarget),p.accentSoft,LMRadiusPlate);
        LMDrawIcon(LMIconCopy,NSInsetRect(NSMakeRect(x,LMSpace4,LMSizeTarget,LMSizeTarget),6,6),
            LMRawColor(p.accentText),NO);
        NSRect card=NSInsetRect(NSMakeRect(x,factsTop,right-x,factsBottom-factsTop),
            LMStrokeRule/2.0,LMStrokeRule/2.0);
        NSBezierPath *path=[NSBezierPath bezierPathWithRoundedRect:card
            xRadius:LMRadiusPlate yRadius:LMRadiusPlate];
        [LMRawColor(p.controlBg) setFill]; [path fill];
        [LMRawColor(p.border) setStroke]; [path setLineWidth:LMStrokeRule]; [path stroke];
        LMIcon icons[]={LMIconHistory,LMIconPerson,LMIconLock};
        for (NSUInteger i=0;i*2<[facts count];i++) {
            NSRect title=[[facts objectAtIndex:i*2] frame];
            [LMRawColor(p.border) setFill];
            if (i) NSRectFill(NSMakeRect(NSMinX(title),NSMinY(title)-LMSpace2,right-NSMinX(title)-LMSpace3,LMStrokeRule));
            LMDrawIcon(icons[i],NSMakeRect(x+(LMSizeTarget-20)/2.0,NSMinY(title),20,20),LMRawColor(p.muted),NO);
        }
    }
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
    for (NSUInteger i=0;i<[facts count];i++)
        [[facts objectAtIndex:i] setTextColor:LMRawColor(i%2 ? p.muted : p.ink)];
    if (empty) [empty setTextColor:LMRawColor(p.muted)];
    if (search) {
        [search setDrawsBackground:YES];
        [search setTextColor:LMRawColor(p.ink)];
        [search setBackgroundColor:LMRawColor(p.controlBg)];
        [search setNeedsDisplay:YES];
    }
    LMBarButton *buttons[]={remove,clear,disable,copyButton,primary,pin,plain,ask};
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
- (void)retitle:(LMBarButton *)button as:(NSString *)title {
    [button configure:title label:title selected:NO palette:LMPaletteCurrent()];
}
- (void)selected {
    LMPalette p=LMPaletteCurrent();
    NSUInteger count=[list->keys count];
    BOOL any=count>0;
    [countLabel setStringValue:[NSString stringWithFormat:@"%lu %@",(unsigned long)count,
        count==1 ? @"item" : @"items"]];
    Clip *clip=[list currentClip];
    BOOL image=clip && clip->thumbnail, secret=clip && clip->flags&ROW_SECRET;
    [self retitle:primary as:image ? @"Copy Image" : mode=='P' ? @"Paste" : @"Copy"];
    [self retitle:pin as:secret ? (clip->revealed ? @"Hide" : @"Reveal") :
        clip && clip->flags&ROW_PINNED ? @"Unpin" : @"Pin"];
    [self retitle:plain as:image ? (NSWidth([self bounds])<432 ? @"Copy Text" : @"Copy Extracted Text") :
        clip && clip->flags&ROW_JSON ? @"Format JSON" : mode=='P' ? @"Paste Plain" : @"Copy Plain"];
    [copyButton setHidden:image];
    [plain setHidden:image && !clip->words];
    [self layoutPicker];
    [primary setNextKeyView:image ? pin : (copyButton ?: pin)];
    [pin setNextKeyView:[plain isHidden] ? ask : plain];
    hintError=NO;
    [hint setTextColor:LMRawColor(p.muted)];
    [hint setStringValue:secret ? @"Forgotten after 5 minutes or when the screen locks. Never saved." :
        image ? @"Copy, then paste in an app that accepts images." :
        mode=='P' ? @"Paste once without changing the clipboard." : @"Paste in the app with its usual shortcut."];
    [remove setEnabled:clip!=nil]; [primary setEnabled:clip!=nil]; [copyButton setEnabled:clip!=nil];
    [pin setEnabled:clip!=nil]; [plain setEnabled:clip!=nil];
    [ask setEnabled:clip && !(clip->flags&(ROW_SECRET|ROW_SHOWS_SECRET))];
    [clear setEnabled:[list->clips count]>0];
    [empty setHidden:any];
    [empty setStringValue:[list->clips count] ? @"No matches. Try another word." :
        @"Copy something, then press Super+V to find it here."];
}
static NSComparisonResult pinnedThenNewest(id a, id b, void *clips) {
    Clip *first=[(NSDictionary *)clips objectForKey:a], *second=[(NSDictionary *)clips objectForKey:b];
    int order=(int)(second->flags&ROW_PINNED)-(int)(first->flags&ROW_PINNED);
    return order ? (order<0 ? NSOrderedAscending : NSOrderedDescending) : [b compare:a];
}
- (void)filter:(NSUInteger)index {
    NSString *query=[search stringValue];
    if ([query length] && !beforeSearch && [list currentClip])
        beforeSearch=[[list->keys objectAtIndex:list->current] copy];
    [list->query release]; list->query=[query copy];
    [list->keys removeAllObjects];
    for (NSString *key in [[list->clips allKeys] sortedArrayUsingFunction:pinnedThenNewest context:list->clips])
        if (![query length] || [(Clip *)[list->clips objectForKey:key] matches:query]) [list->keys addObject:key];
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
// Rebuild the rows around the same selection. When it is gone, nothing takes
// its place: Return would paste an item nobody chose.
- (void)filterKeeping:(NSString *)key {
    [key retain];
    BOOL listed=[list->keys count]>0;
    [self filter:[list place]];
    NSUInteger i=key ? [list->keys indexOfObject:key] : NSNotFound;
    if (i==NSNotFound && listed && [list->keys count]) {
        list->current=NSNotFound;
        [list publishRows:list->keys selected:@""];
        [self selected];
    } else if (i!=NSNotFound && i!=list->current) [list selectRow:i];
    [key release];
}
- (void)refreshAfter {
    NSTimeInterval now=[[NSProcessInfo processInfo] systemUptime], delay=0;
    for (Clip *clip in [list->clips allValues]) {
        NSTimeInterval next=clip->flags&ROW_SCANNING ? 0.4 :
            clip->flags&ROW_SECRET ? fmod(MAX(0,clip->expires-now),60)+0.05 : 0;
        if (next>0 && (!delay || next<delay)) delay=next;
    }
    if (delay) [self performSelector:@selector(refresh) withObject:nil afterDelay:delay];
}
// Text appears in a screenshot while the picker is open, and secrets run out.
- (void)refresh {
    BOOL changed=NO;
    NSTimeInterval now=[[NSProcessInfo processInfo] systemUptime];
    NSString *selected=[list currentClip] ? [list->keys objectAtIndex:list->current] : nil;
    for (NSString *key in [list->clips allKeys]) {
        Clip *clip=[list->clips objectForKey:key];
        if (clip->flags&ROW_SECRET && clip->expires<=now) {
            [list->clips removeObjectForKey:key];
            changed=YES;
        } else if (clip->flags&ROW_SCANNING) {
            char reply[RowWords+1];
            ssize_t n=exchange('T',[key longLongValue],reply,sizeof(reply));
            if (*reply=='W') continue;
            clip->flags&=~ROW_SCANNING;
            if (*reply=='H') clip->flags|=ROW_SHOWS_SECRET;
            else if (*reply=='K') [clip setWords:[[[NSString alloc] initWithBytes:reply+1 length:n-1
                encoding:NSUTF8StringEncoding] autorelease]];
            changed=YES;
        }
    }
    if (changed) {
        BOOL gone=selected && ![list->clips objectForKey:selected];
        [self filterKeeping:selected];
        if (gone && [list->keys count]) [hint setStringValue:@"That secret was forgotten. Choose another item."];
    }
    [list setNeedsDisplay:YES];
    [self refreshAfter];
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
- (void)reveal {
    Clip *clip=[list currentClip];
    if (clip->revealed) { [clip->revealed release]; clip->revealed=nil; }
    else {
        char reply[RowText+1];
        ssize_t n=exchange('R',[[list->keys objectAtIndex:list->current] longLongValue],reply,sizeof(reply));
        if (*reply!='K') { [self explain:*reply]; return; }
        clip->revealed=[[NSString alloc] initWithBytes:reply+1 length:n-1 encoding:NSUTF8StringEncoding];
    }
    [list setNeedsDisplay:YES];
    LMAccessibilityCollectionDidChange(list);
    [self selected];
}
- (void)togglePin:(id)sender {
    Clip *clip=[list currentClip];
    if (clip && clip->flags&ROW_SECRET) [self explain:'N'];
    else if (clip) [self invoke:pin];
}
- (void)toggleReveal:(id)sender {
    Clip *clip=[list currentClip];
    if (clip && clip->flags&ROW_SECRET) [self reveal];
}
- (void)pastePlain:(id)sender { if ([plain isEnabled] && ![plain isHidden]) [self invoke:plain]; }
- (void)copyExtractedText:(id)sender { Clip *clip=[list currentClip]; if (clip && clip->words) [self invoke:plain]; }
- (void)askAssistant:(id)sender { if ([ask isEnabled]) [self invoke:ask]; }
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    SEL action=[item action];
    Clip *clip=[list currentClip];
    BOOL secret=clip && clip->flags&ROW_SECRET;
    if (sel_isEqual(action, @selector(togglePin:))) {
        [item setTitle:clip && clip->flags&ROW_PINNED ? @"Unpin" : @"Pin"];
        return clip && !secret;
    }
    if (sel_isEqual(action, @selector(toggleReveal:))) {
        [item setTitle:secret && clip->revealed ? @"Hide Secret" : @"Reveal Secret"];
        return secret;
    }
    if (sel_isEqual(action, @selector(pastePlain:))) {
        [item setTitle:plain ? [plain title] : @"Paste Plain"];
        return [plain isEnabled] && ![plain isHidden];
    }
    if (sel_isEqual(action, @selector(askAssistant:))) return [ask isEnabled];
    return list!=nil;
}
- (BOOL)onlyPins {
    for (Clip *clip in [list->clips allValues]) if (!(clip->flags&ROW_PINNED)) return NO;
    return YES;
}
- (void)invoke:(id)sender {
    if (sender && (sender==clear || sender==disable) && [list->clips count]) {
        turningOff=sender==disable;
        BOOL pins=NO;
        for (Clip *clip in [list->clips allValues]) if (clip->flags&ROW_PINNED) pins=YES;
        [LMReview presentIn:[self window] header:0
            title:turningOff ? @"Turn off Clipboard History?" : @"Clear Clipboard History?"
            explanation:turningOff ? @"This clears the list and stops remembering new copies. You can still paste what’s on the clipboard." :
                !pins ? @"This removes all items from the list, including those outside your search. You can still paste what’s on the clipboard." :
                [self onlyPins] ? @"Only pinned items are left. This removes them too. You can still paste what’s on the clipboard." :
                @"This removes every item that isn’t pinned, including those outside your search. You can still paste what’s on the clipboard."
            confirm:turningOff ? @"Turn Off" : @"Clear History" target:self action:@selector(reviewed:)];
        return;
    }
    [self commit:sender];
}
- (void)explain:(char)result {
    hintError=YES;
    [hint setTextColor:LMRawColor(LMPaletteCurrent().critical)];
    [hint setStringValue:
        result=='!' ? @"Couldn’t save this setting. Check your home folder permissions." :
        result=='N' ? @"Secrets are never saved, so they can’t be pinned." :
        result=='F' ? @"No room for another pin. Unpin an item first." :
        result=='U' ? @"Assistant isn’t running. Open it, then try again." :
        result=='B' ? @"Nothing is left to paste without its formatting." :
        @"That item is no longer available. Reopen history to refresh."];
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
        Clip *clip=[list currentClip];
        if (!clip) return;
        if (sender && sender==pin && clip->flags&ROW_SECRET) { [self reveal]; return; }
        selected=[list->keys objectAtIndex:list->current];
        key=[selected longLongValue];
        BOOL image=clip->thumbnail!=nil;
        action=!sender ? (image ? 'C' : mode) : sender==remove ? 'D' : sender==pin ? 'B' : sender==ask ? 'G' :
            sender==plain ? (image ? 'E' : mode=='P' ? 'N' : 'M') : sender==copyButton || image ? 'C' : mode;
    }
    char result=0;
    exchange(action,key,&result,1);
    if (result!='K') {
        if (result=='!' && list) { [self close]; return; }
        [self explain:result];
        return;
    }
    if (action=='B') {
        ((Clip *)[list->clips objectForKey:selected])->flags^=ROW_PINNED;
        [self filterKeeping:selected];
    } else if (action=='D' || action=='A') {
        BOOL all=[self onlyPins];
        if (action=='D') [list->clips removeObjectForKey:selected];
        else for (NSString *each in [list->clips allKeys])
            if (all || !(((Clip *)[list->clips objectForKey:each])->flags&ROW_PINNED)) [list->clips removeObjectForKey:each];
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
    BOOL shift=([event modifierFlags]&NSShiftKeyMask)!=0;
    if (list && shift && (c=='\r' || c==3) && ![focus isKindOfClass:[LMBarButton class]] &&
        [list currentClip] && ![list currentClip]->thumbnail) {
        if (![event isARepeat]) [self invoke:plain];
        return YES;
    }
    if (c=='\r' || c==3) {
        if ([focus isKindOfClass:[LMBarButton class]] || focus==list) return NO;
        if (![event isARepeat]) [self invoke:nil];
        return YES;
    }
    if (!list) return NO;
    if ([event modifierFlags]&(NSCommandKeyMask|NSControlKeyMask) && ![LMReview activeIn:[self window]]) {
        unichar letter=c<128 ? tolower(c) : c;
        if (letter=='f') { [self find:nil]; return YES; }
        if (letter=='p' && !shift) { if (![event isARepeat]) [self togglePin:nil]; return YES; }
        if (letter=='r' && !shift) { if (![event isARepeat]) [self toggleReveal:nil]; return YES; }
        if (letter=='c' && shift) { if (![event isARepeat]) [self copyExtractedText:nil]; return YES; }
        if (letter=='a' && shift) { if (![event isARepeat]) [self askAssistant:nil]; return YES; }
    }
    if (c==NSDeleteFunctionKey && ![LMReview activeIn:[self window]]) {
        if (![event isARepeat]) [self invoke:remove];
        return YES;
    }
    if (focus!=list && (c==NSDownArrowFunctionKey || c==NSUpArrowFunctionKey)) {
        [list step:c==NSUpArrowFunctionKey ? -1 : 1];
        return YES;
    }
    return NO;
}
- (void)fact:(NSString *)title detail:(NSString *)detail {
    NSTextField *name=[self label:title frame:NSZeroRect heading:NO];
    [name setFont:LMFont(LMTypeLabelSize,YES)];
    [facts addObject:name];
    NSTextField *text=[self label:detail frame:NSZeroRect heading:NO];
    [text setFont:LMFont(LMTypeMetadataSize,NO)];
    [facts addObject:text];
}
- (void)build:(char)state clearOnLock:(BOOL)clearOnLock persist:(BOOL)persist {
    mode=state=='T' ? '0' : state;
    if (mode=='0' || mode=='X') {
        heading=[self label:mode=='0' ? @"Reuse what you copy" : @"History is unavailable"
            frame:NSZeroRect heading:YES];
        hint=[self label:mode=='0' ? @"Press Super+V to find something you copied earlier and paste it again."
            : @"This desktop can’t read the clipboard. You can still use Copy and Paste in your apps."
            frame:NSZeroRect heading:NO];
        if (mode=='0') {
            facts=[NSMutableArray new];
            [self fact:state=='T' ? @"Your last 20 text copies" : @"Your last 20 text and image copies"
                detail:@"It starts with the next thing you copy."];
            [self fact:persist ? @"Saved privately in your account" : @"Kept in memory only"
                detail:persist ? (clearOnLock ? @"The list stays when you log out. It’s cleared when the screen locks."
                                              : @"The list is still there after you log out or restart.")
                    : (clearOnLock ? @"The list is cleared when you lock the screen or log out."
                                   : @"The list is cleared when you log out.")];
            [self fact:@"Passwords can end up in the list"
                detail:persist ? @"Recognized keys and tokens are forgotten after 5 minutes and never saved. Other passwords can be."
                    : @"Recognized keys and tokens are forgotten after 5 minutes. Other passwords can stay."];
        }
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
    list->keys=[NSMutableArray new]; list->clips=[NSMutableDictionary new];
    [scroll setDocumentView:list]; [self addSubview:scroll];
    empty=[self label:@"" frame:NSZeroRect heading:NO];
    for (NSUInteger i=0;i<LMClipboardHistoryEntries;i++) {
        struct { struct row row; unsigned char data[RowText+RowWords]; } packet;
        ssize_t n=exchange('L',i,&packet,sizeof(packet));
        n-=offsetof(__typeof__(packet),data)+(n>=(ssize_t)sizeof(packet.row) ? packet.row.text : 0);
        if (n<=0) break;
        NSString *key=[NSString stringWithFormat:@"%020llu",(unsigned long long)packet.row.id];
        Clip *clip=[[Clip new] autorelease];
        clip->flags=packet.row.flags;
        clip->expires=[[NSProcessInfo processInfo] systemUptime]+packet.row.seconds;
        if (packet.row.format) {
            uint32_t dimensions[2];
            if (n<=sizeof(dimensions)) continue;
            memcpy(dimensions,packet.data,sizeof(dimensions));
            NSData *data=[NSData dataWithBytes:packet.data+sizeof(dimensions) length:n-sizeof(dimensions)];
            NSImage *thumb=LMPhotoMake(data,144,NULL);      // as small as clipboard-preview makes it
            if (!thumb) continue;
            uint64_t bytes=packet.row.bytes;
            NSString *size=bytes>=1048576 ? [NSString stringWithFormat:@"%.1f MiB",bytes/1048576.] :
                [NSString stringWithFormat:@"%.0f KiB",ceil(bytes/1024.)];
            clip->text=[packet.row.format==1 ? @"PNG image" : @"JPEG image" retain];
            clip->detail=[[NSString alloc] initWithFormat:@"%u × %u   ·   %@",dimensions[0],dimensions[1],size];
            clip->thumbnail=[thumb retain];
            [clip setWords:[[[NSString alloc] initWithBytes:packet.data+n length:packet.row.text
                encoding:NSUTF8StringEncoding] autorelease]];
        } else clip->text=[[NSString alloc] initWithBytes:packet.data length:n encoding:NSUTF8StringEncoding];
        if (clip->text) [list->clips setObject:clip forKey:key];
        newest=MAX(newest,packet.row.id);
    }
    hint=[self label:@"" frame:NSZeroRect heading:NO];
    // Forgets the entry at once, with no way back: the destructive alternative to the primary.
    remove=[self button:@"Delete" x:0 y:0 width:80 main:NO destructive:YES];
    if (mode=='P') copyButton=[self button:@"Copy" x:0 y:0 width:80 main:NO destructive:NO];
    primary=[self button:mode=='P' ? @"Paste" : @"Copy" x:0 y:0 width:96 main:YES destructive:NO];
    // Both ask first while anything is listed, so neither is red.
    clear=[self button:@"Clear History" x:0 y:0 width:128 main:NO destructive:NO];
    disable=[self button:@"Turn Off" x:0 y:0 width:100 main:NO destructive:NO];
    pin=[self button:@"Pin" x:0 y:0 width:80 main:NO destructive:NO];
    plain=[self button:@"Paste Plain" x:0 y:0 width:112 main:NO destructive:NO];
    ask=[self button:@"Ask Assistant…" x:0 y:0 width:136 main:NO destructive:NO];
    [self layoutPicker];
    [search setNextKeyView:list]; [list setNextKeyView:primary];
    [copyButton setNextKeyView:pin]; [plain setNextKeyView:ask]; [ask setNextKeyView:remove];
    [remove setNextKeyView:clear]; [clear setNextKeyView:disable]; [disable setNextKeyView:search];
    // Pins sit above the list. Return still acts on the newest copy.
    NSUInteger pins=0;
    for (Clip *clip in [list->clips allValues]) pins+=clip->flags&ROW_PINNED;
    [self filter:pins<[list->clips count] ? pins : 0];
    [[self window] makeFirstResponder:search];
    [self refreshAppearance:nil];
    [self refreshAfter];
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
        state=='0'||state=='T'||state=='X' ? 268 : MAX(300,MIN(540,h)));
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
    [menu addItem:[NSMenuItem separatorItem]];
    [[menu addItemWithTitle:@"Pin" action:@selector(togglePin:) keyEquivalent:@"p"] setTarget:picker];
    [[menu addItemWithTitle:@"Reveal Secret" action:@selector(toggleReveal:) keyEquivalent:@"r"] setTarget:picker];
    [[menu addItemWithTitle:@"Paste Plain" action:@selector(pastePlain:) keyEquivalent:@""] setTarget:picker];
    [[menu addItemWithTitle:@"Ask Assistant…" action:@selector(askAssistant:) keyEquivalent:@"A"] setTarget:picker];
    [[[NSApp mainMenu] itemAtIndex:0] setTitle:@"Clipboard History"];
    [picker build:state clearOnLock:(info[3]&1)!=0 persist:(info[3]&2)!=0];
    if (state=='0' || state=='T') {
        // As tall as its words need.
        r.size.height=[picker firstUseHeight];
        [window setContentMinSize:r.size]; [window setContentMaxSize:r.size];
        [window setContentSize:r.size];
    }
    [window center]; [window makeKeyAndOrderFront:nil];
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
