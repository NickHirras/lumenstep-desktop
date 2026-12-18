// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMViews.h"
#import <GNUstepGUI/GSTheme.h>
#include <math.h>
#include <stdlib.h>
#import "../kit/LumenBar.inc"
#import "../kit/LumenTransport.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#import "../kit/LumenLayout.h"
#import "../kit/LumenScroll.inc"
#import "../kit/LumenUtility.inc"
#import "../kit/LumenCheckpoint.inc"
#import "LMMediaSession.inc"

static void label(NSString *text, NSRect box, CGFloat size, BOOL bold, unsigned ink) {
    if (![text length] || box.size.width<=0) return;
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:LMFont(size,bold),NSFontAttributeName,
        LMRawColor(ink),NSForegroundColorAttributeName,nil];
    NSString *line = LMFit(text,box.size.width,attrs);
    [line drawAtPoint:NSMakePoint(box.origin.x,round(NSMidY(box)-[line sizeWithAttributes:attrs].height/2))
        withAttributes:attrs];
}

static LMBarButton *button(NSView *host, id owner, SEL action, NSString *name) {
    LMBarButton *b = [[[LMBarButton alloc] initWithFrame:NSZeroRect] autorelease];
    [b configure:name label:name selected:NO palette:LMPaletteCurrent()];
    [b setTarget:owner]; [b setAction:action]; [host addSubview:b];
    return b;
}
static void place(NSView *v, NSRect frame) {
    [v setHidden:NSIsEmptyRect(frame)];
    if (!NSIsEmptyRect(frame)) [v setFrame:frame];
}

static NSArray *sections(void) {
    return [NSArray arrayWithObjects:@"All Songs",@"Albums",@"Artists",@"Up Next",nil];
}
static void strokePath(NSBezierPath *p, int hex, CGFloat width) {
    [p setLineWidth:width];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
    [LMRawColor(hex) setStroke];
    [p stroke];
}
static void drawAlbumArtwork(NSRect r, NSString *albumKey, CGFloat radius) {
    static const int palettes[6][3] = {
        { 0x1e3a8a, 0x3b82f6, 0x93c5fd }, // Deep Nordic Blue
        { 0x0f766e, 0x14b8a6, 0x99f6e4 }, // Coastal Teal
        { 0x4338ca, 0x6366f1, 0xc7d2fe }, // Dusk Indigo
        { 0x9a3412, 0xea580c, 0xfed7aa }, // Warm Amber
        { 0x166534, 0x22c55e, 0xbbf7d0 }, // Forest Cedar
        { 0x701a75, 0xc026d3, 0xf5d0fe }  // Twilight Plum
    };
    NSUInteger hash = 5381;
    NSString *key = albumKey ?: @"Lumen";
    for (NSUInteger i = 0; i < [key length]; i++) {
        hash = ((hash << 5) + hash) + [key characterAtIndex:i];
    }
    const int *pal = palettes[hash % 6];

    [NSGraphicsContext saveGraphicsState];
    NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius];
    [clip addClip];

    // Artwork is authored content. Keep the same sleeve under both appearances.
    CGFloat w=NSWidth(r), h=NSHeight(r), x=r.origin.x, y=r.origin.y;
    NSGradient *sky=[[[NSGradient alloc] initWithStartingColor:LMRawColor(pal[0])
        endingColor:LMRawColor(pal[2])] autorelease];
    [sky drawInRect:r angle:90];
    BOOL city=hash%6==0;
    CGFloat cx=x+w*(city?.70:.32), cy=y+h*(city?.42:.34);
    CGFloat sun=w*(city?.22:.16);
    [[NSColor colorWithCalibratedWhite:1 alpha:.85] set];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx-sun,cy-sun,2*sun,2*sun)] fill];
    if (city) {
        for (int i=0;i<6;i++) {
            [LMRawColor(pal[1]) set];
            NSRectFill(NSMakeRect(x,cy+i*h*.04,w,h*(.005+i*.002)));
        }
    }
    for (int layer=0;layer<3;layer++) {
        NSBezierPath *ridge=[NSBezierPath bezierPath];
        [ridge moveToPoint:NSMakePoint(x,y+h)];
        NSUInteger seed=hash+layer;
        int steps=city?24:40;
        for (int j=0;j<=steps;j++) {
            seed=1664525*seed+1013904223;
            double u=(double)j/steps, noise=((seed>>16)%100)/100.;
            double v=city ? .62+layer*.18-noise*.32 :
                .50+layer*.17+.13*sin(5*u+layer*3+hash%5)+.04*sin(14*u+layer)+noise*.045;
            [ridge lineToPoint:NSMakePoint(x+w*u,y+h*v)];
            if (city) [ridge lineToPoint:NSMakePoint(x+w*(j+1)/steps,y+h*v)];
        }
        [ridge lineToPoint:NSMakePoint(x+w,y+h)]; [ridge closePath];
        [LMRawColor(LMMixHex(pal[1],pal[0],layer*.48)) set]; [ridge fill];
    }
    if (city) {
        [[LMRawColor(pal[2]) colorWithAlphaComponent:.8] set];
        for (int j=1;j<18;j++) {
            double u=j/18.;
            NSRectFill(NSMakeRect(x+w*u,y+h*(.82+.09*sin(u*3)),w*.026,h*.012));
        }
    }
    [NSGraphicsContext restoreGraphicsState];
}

// ============================================================================
// Crisp Vector Glyphs
// ============================================================================

typedef enum {
    MGNote = 0,
    MGAlbums,
    MGArtist,
    MGQueue,
    MGPlaylist,
    MGPlay,
} MusicGlyph;

static void drawGlyph(MusicGlyph g, NSRect r, int hex) {
    CGFloat cx = NSMidX(r), cy = NSMidY(r);
    CGFloat s = MIN(NSWidth(r), NSHeight(r));
    NSBezierPath *p = [NSBezierPath bezierPath];

    switch (g) {
        case MGPlay: {
            [p moveToPoint:NSMakePoint(cx - s * 0.26, cy - s * 0.34)];
            [p lineToPoint:NSMakePoint(cx + s * 0.36, cy)];
            [p lineToPoint:NSMakePoint(cx - s * 0.26, cy + s * 0.34)];
            [p closePath];
            [LMRawColor(hex) setFill];
            [p fill];
            return;
        }
        case MGNote: {
            [p moveToPoint:NSMakePoint(cx - 2, cy + 4)];
            [p lineToPoint:NSMakePoint(cx - 2, cy - 5)];
            [p lineToPoint:NSMakePoint(cx + 5, cy - 6.5)];
            [p lineToPoint:NSMakePoint(cx + 5, cy + 2.5)];
            strokePath(p, hex, 1.6);
            [LMRawColor(hex) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 6, cy + 2, 4.5, 3.6)] fill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx + 1, cy + 0.5, 4.5, 3.6)] fill];
            return;
        }
        case MGAlbums: {
            NSBezierPath *o = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 6, cy - 6, 12, 12)];
            strokePath(o, hex, 1.5);
            [LMRawColor(hex) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 2, cy - 2, 4, 4)] fill];
            return;
        }
        case MGArtist: {
            NSBezierPath *head = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 3, cy - 6, 6, 6)];
            strokePath(head, hex, 1.5);
            [p moveToPoint:NSMakePoint(cx - 6, cy + 6)];
            [p curveToPoint:NSMakePoint(cx + 6, cy + 6)
              controlPoint1:NSMakePoint(cx - 4, cy + 1)
              controlPoint2:NSMakePoint(cx + 4, cy + 1)];
            strokePath(p, hex, 1.5);
            return;
        }
        case MGQueue:
        case MGPlaylist: {
            for (int i = -1; i <= 1; i++) {
                LMLine(cx - 6, cy + i * 4.0, cx + 6, cy + i * 4.0, hex, 1.6);
            }
            return;
        }
    }
}

@interface MusicList : LMRowList {
@public
    LMMusicController *c;
    BOOL side, albums, artists;
    NSArray *items;
    LMCollectionLayout grid;
}
- (void)fit:(NSSize)size;
- (NSString *)selected;
@end

@implementation MusicList
- (void)dealloc { [items release]; [super dealloc]; }
- (NSString *)selected {
    NSUInteger i = [[rowSelection indexes] firstIndex];
    return i<[items count] ? [[rowSelection keys] objectAtIndex:i] : nil;
}
- (void)fit:(NSSize)size {
    CGFloat gap = side ? LMSpace2 : LMPageInset(size.width);
    CGFloat w = MAX(1,size.width-gap*2), s = c->scale;
    NSUInteger cols = albums ? MAX(1,floor((w+gap)/(LMLayoutNavigationMin*s+gap))) : 1;
    CGFloat cell = floor((w+gap)/cols)-gap;
    CGFloat height = albums ? cell+ceil(LMSpace10*s) : ceil((side?LMSizeRow:LMSpace9+LMSpace2)*s);
    grid = (LMCollectionLayout){{gap,side?LMSpace8:LMSpace2},{cell+gap,height},{cell,height},cols,[items count]};
    [self setFrameSize:NSMakeSize(size.width,MAX(size.height,grid.origin.y+
        ((grid.count+cols-1)/cols)*height + (side?LMSpace9:LMSpace2)))];
}
- (NSRect)rectForRow:(NSUInteger)i {
    NSRect r = LMCollectionRect(grid,i);
    if (side && i>=4) r.origin.y += LMSpace9;
    return r;
}
- (BOOL)lumenAccessibilityIsGrid { return albums; }
- (NSString *)accessibilityLabel { return side ? @"Library" : c->sectionName; }
- (BOOL)current:(NSUInteger)i {
    if (side || albums || artists || ![c->engine isPlaying]) return NO;
    if (c->activeSection==LMViewQueue)
        return c->queueIndex>=0 && [[c->visibleIDs objectAtIndex:i] isEqual:[c->queueIDs objectAtIndex:c->queueIndex]];
    return [items objectAtIndex:i]==[c->engine currentTrack];
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    id item = [items objectAtIndex:i];
    if (side) return item;
    if (albums) return [NSString stringWithFormat:@"%@, %@",[item album],[item artist]];
    if (artists) return [item artist];
    return [NSString stringWithFormat:@"%lu. %@, %@, %@, %@%@%@",(unsigned long)i+1,
        [item title],[item artist],[item album],[item formattedDuration],
        [item isFavorite]?@", Favorite":@"",[self current:i]?@", Playing":@""];
}
- (BOOL)selectRow:(NSUInteger)i {
    if (i==NSNotFound) {
        [self publishRows:[rowSelection keys] selected:nil];
        if (!side) [c selectTrack:nil];
        return YES;
    }
    if (i>=[items count]) return NO;
    if (side) {
        BOOL keepHere=c->navigation;
        if (i<4) [c selectSection:i];
        else [c selectPlaylist:[[c->library playlists] objectAtIndex:i-4]];
        if (keepHere) { c->navigation=YES; [c layoutViews]; }
    } else {
        [self publishRows:[rowSelection keys] selected:[[rowSelection keys] objectAtIndex:i]];
        [c selectTrack:(albums||artists) ? nil : [items objectAtIndex:i]];
    }
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i {
    if (![self selectRow:i]) return NO;
    if (side) {
        c->navigation = NO; [c layoutViews]; [[self window] makeFirstResponder:c->stageView];
    } else if (albums) [c openAlbum:[[items objectAtIndex:i] album]];
    else if (artists) [c openArtist:[[items objectAtIndex:i] artist]];
    else [c playTrack:[items objectAtIndex:i] inContext:c->tracks];
    return YES;
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    for (NSUInteger i=0;i<grid.count;i++) {
        if (!NSPointInRect(p,[self rectForRow:i])) continue;
        [self lumenAccessibilityFocusAtIndex:i];
        if (side || [event clickCount]==2) [self activateRow:i];
        else [self selectRow:i];
        return;
    }
}
- (void)keyDown:(NSEvent *)event {
    NSString *chars = [event charactersIgnoringModifiers];
    unichar k = [chars length] ? [chars characterAtIndex:0] : 0;
    if (k==' ' && !side && !albums && !artists) {
        if (![event isARepeat]) [c togglePlayPause:self];
        return;
    }
    if (!side && c->activeSection==LMViewQueue) {
        if (k==NSDeleteCharacter || k==NSDeleteFunctionKey) { [c removeEntry:self]; return; }
        if ([event modifierFlags]&NSAlternateKeyMask) {
            if (k==NSUpArrowFunctionKey) { [c moveUp:self]; return; }
            if (k==NSDownArrowFunctionKey) { [c moveDown:self]; return; }
        }
    }
    if (albums && k>=NSUpArrowFunctionKey && k<=NSRightArrowFunctionKey) {
        NSUInteger n = LMCollectionMove(grid,[rowSelection focusIndex],k);
        if ([self lumenAccessibilityFocusAtIndex:n]) [self selectRow:n];
        return;
    }
    [super keyDown:event];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p = LMPaletteCurrent();
    CGFloat s = c->scale, body = LMTypeLabelSize*s, small = LMTypeCaptionSize*s;
    [LMRawColor(side?p.sidebarBg:p.canvas) set]; NSRectFill(dirty);
    if (side) {
        label(@"Library",NSMakeRect(20,4,180,32),body,YES,p.mutedStrong);
        label(@"Playlists",NSMakeRect(20,grid.origin.y+4*grid.stride.height+12,180,32),body,YES,p.mutedStrong);
    } else if (![items count]) {
        label([c->searchQuery length]?@"No matches · Esc to clear":@"No songs here",
            NSInsetRect([self visibleRect],LMSpace4,0),body,NO,p.mutedStrong);
    }
    if (side && [c->engine currentTrack]) {
        CGFloat width=MIN(192,NSWidth([self bounds])-2*LMSpace4);
        CGFloat y=NSMaxY([self bounds])-width-LMSpace4;
        if (y>grid.origin.y+grid.count*grid.stride.height+LMSpace10) {
            NSRect cover=NSMakeRect(round((NSWidth([self bounds])-width)/2),y,width,width);
            drawAlbumArtwork(cover,[[c->engine currentTrack] album],LMRadiusWindow);
        }
    }
    for (NSUInteger i=0;i<[items count];i++) {
        NSRect r = [self rectForRow:i];
        if (!NSIntersectsRect(dirty,r)) continue;
        [self drawSelectionForRow:i inRect:NSInsetRect(r,0,2)];
        id item = [items objectAtIndex:i];
        CGFloat x=NSMinX(r)+LMSpace3, y=NSMidY(r), right=NSMaxX(r)-LMSpace3;
        BOOL selected = [[rowSelection indexes] containsIndex:i];
        unsigned ink = selected?p.accentText:p.ink;
        if (side) {
            drawGlyph(MIN(i,4),NSMakeRect(x,y-10,20,20),ink);
            label(item,NSMakeRect(x+28,r.origin.y,right-x-28,r.size.height),body,selected,ink);
        } else if (albums) {
            CGFloat a=NSWidth(r)-16;
            drawAlbumArtwork(NSMakeRect(x-4,r.origin.y+8,a,a),[item album],LMRadiusControl);
            label([item album],NSMakeRect(x,r.origin.y+a+14,right-x,24*s),body,YES,ink);
            label([item artist],NSMakeRect(x,r.origin.y+a+14+24*s,right-x,20*s),small,NO,p.mutedStrong);
        } else if (artists) {
            drawAlbumArtwork(NSMakeRect(x,y-20,40,40),[item artist],20);
            label([item artist],NSMakeRect(x+52,y-22*s,right-x-52,24*s),body,YES,ink);
            label([NSString stringWithFormat:@"%lu songs",(unsigned long)[[item tracks] count]],
                NSMakeRect(x+52,y+2*s,right-x-52,20*s),small,NO,p.mutedStrong);
        } else {
            LMTrack *t = item;
            if ([self current:i]) drawGlyph(MGPlay,NSMakeRect(x-4,y-10,20,20),p.accentText);
            else label([NSString stringWithFormat:@"%lu",(unsigned long)i+1],NSMakeRect(x,y-12,28,24),small,NO,p.mutedStrong);
            x+=28;
            if (r.size.width>400*s) {
                drawAlbumArtwork(NSMakeRect(x,y-18,36,36),[t album],LMRadiusSelection); x+=48;
            }
            CGFloat end = right-56*s;
            label([t formattedDuration],NSMakeRect(end,y-12*s,56*s,24*s),small,NO,p.mutedStrong);
            if (end-x>500*s) {
                label([t format],NSMakeRect(end-72*s,y-12*s,64*s,24*s),small,NO,p.mutedStrong);
                end-=72*s;
            }
            if (end-x>362*s) {
                CGFloat a = round(x+(end-x)*.58);
                label([t album],NSMakeRect(a,y-12*s,end-a-12,24*s),body,NO,p.mutedStrong);
                end=a;
            }
            NSString *title = [t isFavorite] ? [@"♥  " stringByAppendingString:[t title]] : [t title];
            label(title,NSMakeRect(x,y-21*s,end-x-8,22*s),body,YES,ink);
            label([t artist],NSMakeRect(x,y+s,end-x-8,20*s),small,NO,p.mutedStrong);
        }
    }
}
@end

@interface PlayerBar : NSView {
@public
    LMMusicController *c;
    LMTransportButton *play, *prev, *next;
    LMBarButton *shuffle, *repeat, *mute, *show;
    LMPlaybackTime *time;
    NSSlider *volume;
    LMBarField *percent;
    BOOL narrow, small;
    LMSpring level;
    NSTimeInterval requested;
}
- (id)initWithOwner:(LMMusicController *)owner;
- (void)refresh;
@end

@implementation PlayerBar
- (BOOL)isFlipped { return YES; }
- (id)initWithOwner:(LMMusicController *)owner {
    if (!(self=[super initWithFrame:NSZeroRect])) return nil;
    c=owner;
    LMTransportButton **buttons[] = { &prev,&play,&next };
    SEL commands[] = {@selector(previousTrack:),@selector(togglePlayPause:),@selector(nextTrack:)};
    for (int i=0;i<3;i++) {
        LMTransportButton *b = [[[LMTransportButton alloc] initWithFrame:NSZeroRect] autorelease];
        *buttons[i]=b;
        [b setTarget:c]; [b setAction:commands[i]]; [self addSubview:b];
    }
    shuffle=button(self,c,@selector(toggleShuffle:),@"Shuffle");
    repeat=button(self,c,@selector(cycleRepeatMode:),@"Repeat");
    mute=button(self,c,@selector(toggleMute:),@"Mute");
    show=button(self,c,@selector(raisePlayer:),@"Library");
    time=[[[LMPlaybackTime alloc] initWithFrame:NSMakeRect(0,0,200,32)] autorelease];
    [time setToggleAction:@selector(togglePlayPause:)];
    [time setTarget:self]; [time setAction:@selector(seek:)]; [self addSubview:time];
    volume=[[[LMTransportSlider alloc] initWithFrame:NSMakeRect(0,0,100,32)] autorelease];
    [volume setMaxValue:100]; [volume setContinuous:YES]; [volume setToolTip:@"Volume (%)"];
    [volume setTarget:self]; [volume setAction:@selector(changeVolume:)]; [self addSubview:volume];
    percent=[[[LMBarField alloc] initWithFrame:NSZeroRect] autorelease];
    [percent setTarget:self]; [percent setAction:@selector(changeVolume:)];
    [percent setToolTip:@"Volume (0–100%)"]; [self addSubview:percent];
    return self;
}
- (void)changeVolume:(id)sender {
    [c setVolumeLevel:MAX(0,MIN(100,[sender intValue]))/100.f];
    if (sender==percent) [[self window] makeFirstResponder:time];
    [self refresh];
}
- (void)seek:(id)sender {
    if ([c->engine seekToSeconds:[time doubleValue]]) [c showToast:[time accessibilityValue]];
}
- (void)refresh {
    BOOL playing=[c->engine isPlaying];
    [prev setSymbol:LMTransportPrevious name:@"Previous track (Ctrl+[)"];
    [next setSymbol:LMTransportNext name:@"Next track (Ctrl+])"];
    [play setSymbol:playing?LMTransportPause:LMTransportPlay name:playing?@"Pause (Ctrl+P)":@"Resume (Ctrl+P)"];
    [prev setEnabled:[c->playbackQueue count]>0]; [next setEnabled:[c canNext]];
    [play setEnabled:[c allowed:@selector(togglePlayPause:)]];
    LMPalette p = LMPaletteCurrent();
    [shuffle configure:@"Shuffle" label:c->shuffleEnabled?@"✓ Shuffle":@"Shuffle" selected:c->shuffleEnabled palette:p];
    NSString *mode=c->repeatMode==LMRepeatOne?@"Repeat 1":c->repeatMode==LMRepeatAll?@"Repeat all":@"Repeat";
    [repeat configure:mode label:mode selected:c->repeatMode!=LMRepeatOff palette:p];
    NSString *sound=[c->engine isMuted]?@"Unmute":@"Mute";
    [mute configure:sound label:sound selected:[c->engine isMuted] palette:p];
    int v=round([c->engine volume]*100);
    [volume setIntValue:v]; if (![percent currentEditor]) [percent setIntValue:v];
    [time displaySeconds:[c->engine positionSeconds] duration:[c->engine durationSeconds]
        identity:[NSNumber numberWithUnsignedInteger:c->generation]];
    [self setNeedsDisplay:YES];
}
- (void)setFrame:(NSRect)frame {
    [super setFrame:frame];
    CGFloat w=frame.size.width, mid=round(w/2);
    narrow=w<960; small=w<600;
    CGFloat y=narrow?48:4, left=narrow?12:round(w*.27), right=w-left;
    place(play,NSMakeRect(mid-22,y,44,44));
    place(prev,NSMakeRect(mid-62,y+6,32,32)); place(next,NSMakeRect(mid+30,y+6,32,32));
    place(shuffle,NSMakeRect(mid-156,y+6,86,32)); place(repeat,NSMakeRect(mid+70,y+6,86,32));
    place(time,NSMakeRect(left+60,y+44,right-left-120,32));
    place(mute,small?NSZeroRect:NSMakeRect(w-242,12,72,32));
    place(volume,small?NSZeroRect:NSMakeRect(w-162,12,88,32));
    place(percent,small?NSZeroRect:NSMakeRect(w-66,12,46,32));
    place(show,[self window]==c->mini && c->mini?NSMakeRect(w-90,8,80,32):NSZeroRect);
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    [LMRawColor(p.controlBg) set]; NSRectFill(dirty);
    [LMColorBorder() set]; NSRectFill(NSMakeRect(0,0,NSWidth([self bounds]),1));
    LMTrack *t=[c->engine currentTrack];
    CGFloat w=NSWidth([self bounds]), a=narrow?32:56, y=narrow?8:16;
    if (t) drawAlbumArtwork(NSMakeRect(16,y,a,a),[t album],LMRadiusControl);
    CGFloat x=16+a+12, end=narrow?w-(small?100:256):NSMinX([time frame])-72;
    label([t title]?:@"Music",NSMakeRect(x,y,end-x,narrow?18:24),LMTypeLabelSize,YES,p.ink);
    label([t artist]?:@"Choose a song",NSMakeRect(x,y+(narrow?18:24),end-x,18),LMTypeCaptionSize,NO,p.mutedStrong);
    NSRect r=[time frame];
    label(LMPlaybackClock([time doubleValue]),NSMakeRect(NSMinX(r)-54,r.origin.y,52,32),12,NO,p.mutedStrong);
    label(LMPlaybackClock([time maxValue]),NSMakeRect(NSMaxX(r)+8,r.origin.y,52,32),12,NO,p.mutedStrong);
    if (!small) label(@"%",NSMakeRect(w-18,12,18,32),12,NO,p.mutedStrong);
    if (!narrow) {
        label(c->error?@"Output unavailable":[c->engine activeDriverName],NSMakeRect(w-232,48,142,24),12,NO,p.mutedStrong);
        if ([c->engine isPlaying] && !LMReducedMotion() && [[self window] isKeyWindow]) {
            // A single peak meter follows the actual scaled PCM.
            LMSpringTarget(&level,MIN(1,[c->engine peakLevel]*2.5),LMMotionNow(),NO);
            for (int i=0;i<12;i++) {
                [LMRawColor(i<level.value*12?p.accentFill:p.track) set];
                NSRectFill(NSMakeRect(w-80+i*5,56,3,8));
            }
            if (level.end) LMRequestFrame(self,&requested);
        }
    }
}
@end

@interface MusicSurface : NSView {
@public LMMusicController *c;
    BOOL inspector;
}
@end
static NSString *fieldName(int i) {
    NSString *names[] = {@"Title",@"Artist",@"Album",@"Genre",@"Year",@"Track number"};
    return names[i];
}
@implementation MusicSurface
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    CGFloat w=NSWidth([self bounds]);
    [LMRawColor(inspector?p.windowBg:p.canvas) set]; NSRectFill(dirty);
    if (inspector) {
        label(@"Track tags",NSMakeRect(16,12,w-32,32),LMTypeHeadingSize,YES,p.ink);
        for (int i=0;i<6;i++)
            label(fieldName(i),NSMakeRect(16,48+i*60,w-32,20),LMTypeLabelSize,NO,p.mutedStrong);
        LMTrack *t=c->editing;
        if (t) label([NSString stringWithFormat:@"%@ · %ld Hz · %@",[t format],(long)[t sampleRate],
            [t formattedFileSize]],NSMakeRect(16,456,w-32,32),12,NO,p.mutedStrong);
        return;
    }
    if (![c->stageScroll isHidden]) {
        NSRect r=[c->stageScroll frame];
        CGFloat x=r.origin.x+LMPageInset(r.size.width)+([c->back isHidden]?0:72);
        CGFloat y=r.origin.y-([c->actions[0] isHidden]?60:104);
        label(c->sectionName,NSMakeRect(x,y,NSMaxX(r)-x-16,36),LMTypeTitleSize,YES,p.ink);
        double total=0;
        for (LMTrack *t in c->tracks) total+=[t duration];
        NSString *count=[NSString stringWithFormat:@"%lu %@  ·  %@",(unsigned long)[c->tracks count],
            [c->tracks count]==1?@"song":@"songs",LMFormatDuration(total)];
        label(count,NSMakeRect(x,y+34,NSMaxX(r)-x-16,22),LMTypeLabelSize,NO,p.mutedStrong);
    }
}
@end

@interface MusicStatus : NSTextField
@end
@implementation MusicStatus
- (BOOL)lumenAccessibilityStatus { return YES; }
- (NSString *)accessibilityLabel { return [self stringValue]; }
@end

@interface MusicWindow : LMDocumentWindow
@end
@implementation MusicWindow
- (void)sendEvent:(NSEvent *)event {
    LMMusicController *c=(id)[self delegate];
    if ([event type]==NSKeyDown && ![self attachedSheet] && ![NSApp modalWindow]) {
        NSString *chars=[event charactersIgnoringModifiers];
        unichar k=[chars length]?[chars characterAtIndex:0]:0;
        NSUInteger mods=[event modifierFlags];
        if (k==NSF6FunctionKey) { [c focusRegion:!!(mods&NSShiftKeyMask)]; return; }
        if (k==27) { [c escape]; return; }
        if ((mods & (NSCommandKeyMask|NSControlKeyMask)) &&
            [[chars lowercaseString] isEqual:@"z"] && ![[self firstResponder] isKindOfClass:[NSText class]]) {
            if (mods&NSShiftKeyMask) [c redoQueue:self]; else [c undoQueue:self];
            return;
        }
        if (k==NSLeftArrowFunctionKey && (mods&NSAlternateKeyMask) &&
            ![[self firstResponder] isKindOfClass:[NSText class]]) { [c clearDrilldown]; return; }
        if ((mods&(NSCommandKeyMask|NSControlKeyMask)) && [[chars lowercaseString] isEqual:@"w"]) {
            [self performClose:self]; return;
        }
        if (k=='\t' || k==NSBackTabCharacter) {
            if ((mods&NSShiftKeyMask) || k==NSBackTabCharacter) [self selectPreviousKeyView:nil];
            else [self selectNextKeyView:nil];
            return;
        }
    }
    [super sendEvent:event];
}
- (void)resignKeyWindow {
    LMMusicController *c=(id)[self delegate];
    if (c && c->bar) [c->bar->time cancelTrackingTime];
    [super resignKeyWindow];
}
@end

static LMScrollView *pane(NSView *host,NSView *document) {
    LMScrollView *scroll=[[[LMScrollView alloc] initWithFrame:NSMakeRect(0,0,320,200)] autorelease];
    [scroll setBorderType:NSNoBorder]; [scroll setHasVerticalScroller:YES];
    [scroll setDrawsBackground:NO]; [scroll setDocumentView:document]; [host addSubview:scroll];
    return scroll;
}
static LMBarField *input(NSView *host, NSString *name, id owner) {
    LMBarField *v=[[[LMBarField alloc] initWithFrame:NSZeroRect] autorelease];
    [v setToolTip:name]; [v setFont:LMFont(LMTypeLabelSize,NO)];
    [[v cell] setPlaceholderString:name]; [host addSubview:v];
    [[NSNotificationCenter defaultCenter] addObserver:owner selector:@selector(fieldChanged:)
        name:NSControlTextDidChangeNotification object:v];
    return v;
}
static NSString *newID(void) { return [[NSUUID UUID] UUIDString]; }

@implementation LMMusicController
- (id)init {
    self = [super init];
    if (!self) return nil;
    NSString *dataDir = nil;
    const char *envData = getenv("LUMEN_MUSIC_DATA_DIR");
    if (envData && envData[0]) {
        dataDir = [NSString stringWithUTF8String:envData];
    } else {
        dataDir = [NSHomeDirectory() stringByAppendingPathComponent:@".local/share/lumen-music"];
    }
    library = [[LMLibraryStore alloc] initWithDataDirectory:dataDir];
    engine = [[LMAudioEngine alloc] init];
    [engine setDelegate:self];
    playbackQueue = [[NSMutableArray alloc] init];
    queueIndex = -1;
    searchQuery = [@"" copy];
    queueIDs=[NSMutableArray new]; history=[NSMutableArray new]; future=[NSMutableArray new];
    checkpoint=[[LMCheckpoint alloc] initWithPath:[dataDir stringByAppendingPathComponent:@"player.plist"]
        byteLimit:16*1024*1024];
    scale=MIN(2,MAX(1,[[NSUserDefaults standardUserDefaults] doubleForKey:@"LumenTextScale"]));
    return self;
}
- (void)shutdown {
    if (!uiTimer) return;
    [uiTimer invalidate]; [uiTimer release]; uiTimer=nil;
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    endSession(bus); bus=NULL;
    [engine shutdown]; [activity finish]; activity=nil;
}
- (void)dealloc {
    [self shutdown];
    [library release]; [engine release]; [playbackQueue release]; [queueIDs release];
    [history release]; [future release]; [checkpoint release]; [activePlaylist release];
    [selectedAlbumFilter release]; [selectedArtistFilter release]; [searchQuery release];
    [editing release]; [tagRevision release]; [statusToast release]; [sectionName release]; [returnKey release]; [searchKey release]; [error release];
    [tracks release]; [visibleIDs release]; [bar release];
    [window setDelegate:nil]; [mini setDelegate:nil]; [mini release]; [window release]; [super dealloc];
}
- (void)startApplication {
    restoring=YES;
    NSRect frame=NSMakeRect(0,0,1120,808);
    window=[[MusicWindow alloc] initWithContentRect:frame styleMask:NSTitledWindowMask|NSClosableWindowMask|
        NSMiniaturizableWindowMask|NSResizableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"Music"]; [window setReleasedWhenClosed:NO];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin,540)];
    surface=[[[MusicSurface alloc] initWithFrame:frame] autorelease];
    ((MusicSurface *)surface)->c=self;
    [window setContentView:surface];
    sidebarView=[[[MusicList alloc] initWithFrame:NSZeroRect] autorelease];
    sidebarView->c=self; sidebarView->side=YES;
    stageView=[[[MusicList alloc] initWithFrame:NSZeroRect] autorelease]; stageView->c=self;
    sideScroll=pane(surface,sidebarView); stageScroll=pane(surface,stageView);
    searchField=input(surface,@"Search music",self);
    [searchField setTarget:self]; [searchField setAction:@selector(searchSubmitted:)];
    browse=button(surface,self,@selector(browse:),@"Library");
    tags=button(surface,self,@selector(toggleInspector:),@"Tags");
    newButton=button(surface,self,@selector(showNewPlaylistPrompt:),@"New Playlist");
    addFolder=button(surface,self,@selector(importFolderPanel:),@"Add Folder");
    back=button(surface,self,@selector(clearDrilldown),@"Back");
    newPlaylistField=input(surface,@"Playlist name",self);
    [newPlaylistField setTarget:self]; [newPlaylistField setAction:@selector(confirmNewPlaylist:)];
    create=button(surface,self,@selector(confirmNewPlaylist:),@"Create");
    [create setPrimary:YES];
    cancel=button(surface,self,@selector(cancelNewPlaylist:),@"Cancel");
    for (int i=0;i<6;i++) actions[i]=button(surface,self,NULL,@"");
    inspectorView=[[[MusicSurface alloc] initWithFrame:NSMakeRect(0,0,260,500)] autorelease];
    ((MusicSurface *)inspectorView)->c=self; ((MusicSurface *)inspectorView)->inspector=YES;
    tagScroll=pane(surface,inspectorView);
    for (int i=0;i<6;i++) {
        fields[i]=input(inspectorView,fieldName(i),self);
        [fields[i] setFrame:NSMakeRect(16,70+i*60,228,32)];
        [fields[i] setAutoresizingMask:NSViewWidthSizable];
    }
    [button(inspectorView,self,@selector(saveInspectorMetadata:),@"Save Tags") setFrame:NSMakeRect(16,416,104,32)];
    [(LMBarButton *)[[inspectorView subviews] lastObject] setPrimary:YES];
    [button(inspectorView,self,@selector(revertTags:),@"Revert") setFrame:NSMakeRect(128,416,88,32)];
    status=[[[MusicStatus alloc] initWithFrame:NSZeroRect] autorelease];
    [status setEditable:NO]; [status setSelectable:NO]; [status setBezeled:NO]; [status setDrawsBackground:NO];
    [status setFont:LMFont(LMTypeLabelSize,NO)]; [surface addSubview:status];
    bar=[[PlayerBar alloc] initWithOwner:self]; [surface addSubview:bar];
    if (LMHeaderClass()) [LMHeaderClass() attachTo:surface title:@"Music" menuX:0];
    [window setDelegate:self];
    [self loadStartupLibrary];
    restoring=NO;
    [self reloadUI];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appearance:)
        name:LMAppearanceDidChangeNotification object:nil];
    [window center]; [window makeKeyAndOrderFront:nil]; [window makeFirstResponder:stageView];
    [NSApp activateIgnoringOtherApps:YES];
    [[LMLifetime shared] handleTerminationOnMainThread];
    bus=startSession(self);
    uiTimer=[[NSTimer scheduledTimerWithTimeInterval:.08 target:self selector:@selector(tick:) userInfo:nil repeats:YES] retain];
    NSLog(@"LumenMusic: ready tracks=%lu playlists=%lu",(unsigned long)[[library allTracks] count],
          (unsigned long)[[library playlists] count]);
}
- (void)appearance:(id)note {
    [self layoutViews]; [bar refresh];
}
- (void)checkpointSoon {
    if (!restoring && !checkpointPending) {
        checkpointPending=YES;
        [self performSelector:@selector(writeCheckpoint) withObject:nil afterDelay:LMTimeCheckpoint/1000.];
    }
}
- (void)writeCheckpoint {
    checkpointPending=NO;
    if (uiTimer) [checkpoint enqueue:[self snapshot]];
}
- (void)tick:(id)sender {
    pumpSession(bus);
    if ([engine isPlaying] && [[bar window] isVisible] && ![[bar window] isMiniaturized]) {
        [bar->time displaySeconds:[engine positionSeconds] duration:[engine durationSeconds]
            identity:[NSNumber numberWithUnsignedInteger:generation]];
        [bar setNeedsDisplay:YES];
    }
}
- (void)updateStatus {
    NSString *text=error?:statusToast;
    if (![text length] && dirtyTags) text=[NSString stringWithFormat:@"Editing tags for %@",[editing title]];
    if (![text length] && [engine currentTrack])
        text=[NSString stringWithFormat:@"%@ · %@",[engine isPlaying]?@"Playing":@"Paused",[[engine currentTrack] title]];
    [status setStringValue:text?:@"Add a folder to start your library"];
    [status setToolTip:[status stringValue]];
    [status setTextColor:LMRawColor(error?LMPaletteCurrent().critical:LMPaletteCurrent().mutedStrong)];
}
- (void)clearToast { [statusToast release]; statusToast=nil; [self updateStatus]; }
- (void)showToast:(NSString *)msg {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(clearToast) object:nil];
    [statusToast release]; statusToast=[msg copy]; [self updateStatus];
    [self performSelector:@selector(clearToast) withObject:nil afterDelay:LMTimeToast/1000.];
}
- (void)layoutViews {
    NSRect b=[surface bounds];
    CGFloat w=b.size.width,h=b.size.height, bottom=h-(w<960?132:88);
    LMPalette p=LMPaletteCurrent();
    BOOL strip=w<700;
    CGFloat y=strip?LMSizeHeader+8:8;
    BOOL adding=newPlaylistBarVisible;
    place(browse,!adding&&w<700?NSMakeRect(8,y,76,32):NSZeroRect);
    place(tags,!adding?NSMakeRect(w-(strip?68:124),y,60,32):NSZeroRect);
    [tags configure:@"Track tags (Ctrl+I)" label:@"Tags" selected:inspectorVisible palette:p];
    place(addFolder,!adding&&w>=860?NSMakeRect(w-356,y,104,32):NSZeroRect);
    place(newButton,!adding&&w>=860?NSMakeRect(w-244,y,112,32):NSZeroRect);
    CGFloat end=w-(strip?76:w>=860?364:132);
    CGFloat start=strip?92:MAX(w<700?290:224,end-300);
    place(searchField,adding?NSZeroRect:NSMakeRect(start,y,end-start,32));
    CGFloat last=w-(strip?8:64);
    CGFloat fieldX=MAX(strip?8:210,last-440);
    place(newPlaylistField,adding?NSMakeRect(fieldX,y,last-fieldX-168,32):NSZeroRect);
    place(create,adding?NSMakeRect(last-160,y,76,32):NSZeroRect);
    place(cancel,adding?NSMakeRect(last-76,y,76,32):NSZeroRect);
    CGFloat top=strip?96:LMSizeHeader;
    NSRect work=NSMakeRect(0,top,w,bottom-top-32);
    LMColumnOptions o={.hasNavigation=YES,.page=navigation?LMNavigation:LMDetail,
        .navigationMin=LMLayoutNavigationMin*scale,.detailMin=LMLayoutDetailMin*scale,
        .inspector=inspectorVisible};
    LMLayout l=LMColumns(work,o);
    compact=NSIsEmptyRect(l.navigation)||NSIsEmptyRect(l.detail);
    if (l.inspectorMode==LMInspectorOverlay) {
        l.inspector=work; l.detail=l.navigation=NSZeroRect;
    }
    if (compact && !adding && w>=700 && !inspectorVisible) {
        place(browse,NSMakeRect(208,y,76,32));
        if (start<292) place(searchField,NSMakeRect(292,y,end-292,32));
    }
    place(sideScroll,l.navigation); place(tagScroll,l.inspector);
    if (![tagScroll isHidden]) [inspectorView setFrameSize:NSMakeSize([tagScroll contentSize].width,MAX(500,[tagScroll contentSize].height))];
    NSRect r=l.detail;
    BOOL queue=activeSection==LMViewQueue;
    BOOL drill=selectedAlbumFilter || selectedArtistFilter;
    CGFloat x=r.origin.x+LMPageInset(r.size.width);
    place(back,drill&&!NSIsEmptyRect(r)?NSMakeRect(x,r.origin.y+16,64,32):NSZeroRect);
    NSString *sortNames[]={@"By album",@"By title",@"By artist",@"By time"};
    NSString *normal[]={@"Play All",@"Play Next",@"Queue", [selectedTrack isFavorite]?@"Unfavorite":@"Favorite",sortNames[sortMode],@"Add to Playlist…"};
    SEL normalActions[]={@selector(playAllVisible:),@selector(playNext:),@selector(enqueue:),@selector(favorite:),@selector(cycleSortMode:),@selector(addToPlaylist:)};
    NSString *queueNames[]={@"Move Up",@"Move Down",@"Remove",@"Play Next",@"Play All",@"Add to Playlist…"};
    SEL queueActions[]={@selector(moveUp:),@selector(moveDown:),@selector(removeEntry:),@selector(playNext:),@selector(playAllVisible:),@selector(addToPlaylist:)};
    for (int i=0;i<6;i++) {
        NSString *name=queue?queueNames[i]:normal[i];
        SEL action=queue?queueActions[i]:normalActions[i];
        CGFloat width=ceil([name sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(14,YES)
            forKey:NSFontAttributeName]].width)+24;
        if ((stageView->albums || stageView->artists) && i>0) {
            action=i==1?@selector(shuffleAllVisible:):@selector(cycleSortMode:);
            name=i==1?@"Shuffle":sortNames[sortMode];
            if (i>2) { place(actions[i],NSZeroRect); continue; }
        }
        if (sel_isEqual(action,@selector(cycleSortMode:))) width=108;
        if (sel_isEqual(action,@selector(favorite:))) width=108;
        [actions[i] configure:name label:name selected:NO palette:p];
        [actions[i] setPrimary:sel_isEqual(action,@selector(playAllVisible:))];
        [actions[i] setAction:action];
        [actions[i] setEnabled:[self allowed:action]];
        place(actions[i],x+width<=NSMaxX(r)-8?NSMakeRect(x,r.origin.y+76,width,32):NSZeroRect);
        x+=width+8;
    }
    if (!NSIsEmptyRect(r)) {
        r.origin.y+=120; r.size.height-=120;
    }
    place(stageScroll,r);
    if (![sideScroll isHidden]) [sidebarView fit:[sideScroll contentSize]];
    if (![stageScroll isHidden]) [stageView fit:[stageScroll contentSize]];
    [status setFrame:NSMakeRect(16,bottom-26,w-32,24)];
    if ([bar superview]==surface) [bar setFrame:NSMakeRect(0,bottom,w,h-bottom)];
    for (LMBarButton *v in [inspectorView subviews]) if ([v isKindOfClass:[LMBarButton class]])
        [v configure:[v command] label:[v title] selected:NO palette:p];
    for (NSView *v in [surface subviews]) {
        if ([v isKindOfClass:[LMBarButton class]] && v!=tags && ![(LMBarButton *)v accessibilitySelected])
            [(LMBarButton *)v configure:[(LMBarButton *)v command] label:[(LMBarButton *)v title] selected:NO palette:p];
        [v setNeedsDisplay:YES];
    }
    [self updateStatus];
    [surface setNeedsDisplay:YES];
    NSView *order[]={browse,searchField,newPlaylistField,create,cancel,addFolder,newButton,tags,sidebarView,
        back,actions[0],actions[1],actions[2],actions[3],actions[4],actions[5],stageView,fields[0],fields[1],fields[2],fields[3],
        fields[4],fields[5],[[inspectorView subviews] objectAtIndex:6],[[inspectorView subviews] objectAtIndex:7],
        bar->shuffle,bar->prev,bar->play,bar->next,bar->repeat,bar->time,bar->mute,bar->volume,bar->percent};
    NSView *first=nil,*prior=nil;
    for (NSUInteger i=0;i<sizeof(order)/sizeof(*order);i++) {
        NSView *v=order[i];
        if ([v window]!=window || [v isHiddenOrHasHiddenAncestor]) continue;
        if (!first) first=v;
        [prior setNextKeyView:v]; prior=v;
    }
    [prior setNextKeyView:first];
}
- (void)windowDidResize:(NSNotification *)note { if (!restoring) [self layoutViews]; }
- (void)focusRegion:(BOOL)reverse {
    if ([mini isKeyWindow]) { [mini makeFirstResponder:bar->time]; return; }
    NSView *regions[]={sidebarView,stageView,fields[0],bar->time,searchField};
    NSInteger current=0;
    for (int i=0;i<5;i++) if ([window firstResponder]==regions[i] ||
        ([regions[i] isKindOfClass:[NSTextField class]] && [(NSTextField *)regions[i] currentEditor])) current=i;
    for (int i=1;i<=5;i++) {
        NSView *v=regions[(current+5+(reverse?-i:i))%5];
        if (![v isHiddenOrHasHiddenAncestor] && [window makeFirstResponder:v]) return;
    }
}
- (void)browse:(id)sender {
    inspectorVisible=NO; navigation=!navigation;
    [self layoutViews]; [window makeFirstResponder:navigation?sidebarView:stageView];
}
- (void)escape {
    if ([bar->time isTrackingTime]) { [bar->time cancelTrackingTime]; return; }
    if (newPlaylistBarVisible) { [self cancelNewPlaylist:nil]; return; }
    if ([searchField currentEditor] || [searchQuery length]) {
        [window makeFirstResponder:stageView]; [searchField setStringValue:@""];
        [self fieldChanged:nil]; return;
    }
    if (inspectorVisible) { [self toggleInspector:nil]; return; }
    if (navigation) { [self browse:nil]; return; }
    [self clearDrilldown];
}
- (void)selectSection:(LMViewSection)section {
    if (compact) { navigation=NO; inspectorVisible=NO; }
    activeSection=section;
    [activePlaylist release]; activePlaylist=nil;
    [selectedAlbumFilter release]; selectedAlbumFilter=nil;
    [selectedArtistFilter release]; selectedArtistFilter=nil;
    [returnKey release]; returnKey=nil;
    [self reloadUI];
    if (section==LMViewQueue && queueIndex>=0) [self revealKey:[queueIDs objectAtIndex:queueIndex]];
    if ([window firstResponder]!=sidebarView && ![stageScroll isHidden]) [window makeFirstResponder:stageView];
}
- (void)selectPlaylist:(LMPlaylist *)playlist {
    [playlist retain]; [activePlaylist release]; activePlaylist=playlist;
    activeSection=LMViewPlaylist;
    [selectedAlbumFilter release]; selectedAlbumFilter=nil;
    [selectedArtistFilter release]; selectedArtistFilter=nil;
    [self reloadUI];
}
- (void)openAlbum:(NSString *)album {
    [returnKey release]; returnKey=[[stageView selected] copy];
    selectedAlbumFilter=[album copy];
    NSUInteger i=[visibleIDs indexOfObject:returnKey];
    if (i<[stageView->items count]) selectedArtistFilter=[[[stageView->items objectAtIndex:i] artist] copy];
    [self reloadUI];
}
- (void)openArtist:(NSString *)artist {
    [returnKey release]; returnKey=[[stageView selected] copy];
    selectedArtistFilter=[artist copy]; [self reloadUI];
}
- (void)revealKey:(NSString *)key {
    NSUInteger i=key?[visibleIDs indexOfObject:key]:NSNotFound;
    if (i==NSNotFound) return;
    [stageView selectRow:i];
    [stageView scrollRectToVisible:[stageView rectForRow:i]];
}
- (void)clearDrilldown {
    [selectedAlbumFilter release]; selectedAlbumFilter=nil;
    [selectedArtistFilter release]; selectedArtistFilter=nil;
    [self reloadUI]; [self revealKey:returnKey];
    [returnKey release]; returnKey=nil;
    [window makeFirstResponder:stageView];
}
- (void)cycleSortMode:(id)sender {
    if (activeSection==LMViewQueue) return;
    sortMode=(sortMode+1)%4;
    NSString *key=[[[stageView selected] retain] autorelease];
    [self reloadUI]; [self revealKey:key];
}
- (void)focusSearch:(id)sender { [window makeFirstResponder:searchField]; [searchField selectText:nil]; }
- (void)searchSubmitted:(id)sender { [window makeFirstResponder:stageView]; }
- (void)fieldChanged:(NSNotification *)note {
    if (note && [note object]!=searchField) {
        if ([note object]!=newPlaylistField) {
            dirtyTags=YES; [window setDocumentEdited:YES]; [self updateStatus];
            [self checkpointSoon];
        }
        return;
    }
    if (![searchQuery length]) {
        [searchKey release]; searchKey=[[stageView selected] copy];
        searchOffset=NSMinY([stageView visibleRect]);
    }
    [searchQuery release]; searchQuery=[[searchField stringValue] copy];
    [self reloadUI];
    if (![searchQuery length]) [self revealKey:searchKey];
    [stageView scrollPoint:NSMakePoint(0,[searchQuery length]?0:searchOffset)];
}
- (NSArray *)visibleTracks {
    NSArray *source = [library allTracks];
    if (activeSection == LMViewQueue) {
        source = playbackQueue;
    } else if (activeSection == LMViewPlaylist && activePlaylist) {
        source = [activePlaylist tracks];
    }
    NSArray *list = [library tracksMatchingQuery:searchQuery source:source sortMode:activeSection==LMViewQueue?LMSortOriginal:sortMode];
    if ([selectedAlbumFilter length]) {
        NSMutableArray *filtered = [NSMutableArray array];
        for (LMTrack *t in list) {
            if ([[t album] isEqualToString:selectedAlbumFilter] && (!selectedArtistFilter || [[t artist] isEqual:selectedArtistFilter])) [filtered addObject:t];
        }
        return filtered;
    }
    if ([selectedArtistFilter length]) {
        NSMutableArray *filtered = [NSMutableArray array];
        for (LMTrack *t in list) {
            if ([[t artist] isEqualToString:selectedArtistFilter]) [filtered addObject:t];
        }
        return filtered;
    }
    return list;
}
- (void)reloadUI {
    NSString *prior=[[[stageView selected] retain] autorelease];
    NSString *name=selectedAlbumFilter?:selectedArtistFilter?:[activePlaylist name];
    if (!name) name=[sections() objectAtIndex:activeSection];
    [sectionName release]; sectionName=[name copy];
    NSMutableArray *names=[NSMutableArray arrayWithArray:sections()];
    NSMutableArray *keys=[NSMutableArray arrayWithArray:names];
    for (LMPlaylist *pl in [library playlists]) {
        [names addObject:[pl name]]; [keys addObject:[pl playlistId]];
    }
    [sidebarView->items release]; sidebarView->items=[names copy];
    [sidebarView publishRows:keys selected:activePlaylist?[activePlaylist playlistId]:[keys objectAtIndex:activeSection]];
    [tracks release]; tracks=[[self visibleTracks] copy];
    BOOL albums=activeSection==LMViewAlbums&&!selectedAlbumFilter;
    BOOL artists=activeSection==LMViewArtists&&!selectedArtistFilter;
    stageView->albums=albums; stageView->artists=artists;
    NSArray *list=albums?[library albumGroupsFromTracks:tracks]:artists?[library artistGroupsFromTracks:tracks]:tracks;
    [stageView->items release]; stageView->items=[list copy];
    NSMutableArray *ids=[NSMutableArray array];
    NSUInteger q=0;
    NSMutableDictionary *counts=[NSMutableDictionary dictionary];
    for (id item in list) {
        NSString *key;
        if (albums) key=[NSString stringWithFormat:@"%lu/%@%@",(unsigned long)[[item album] length],[item album],[item artist]];
        else if (artists) key=[item artist];
        else if (activeSection==LMViewQueue) {
            while ([playbackQueue objectAtIndex:q]!=item) q++;
            key=[queueIDs objectAtIndex:q++];
        } else {
            NSInteger n=[[counts objectForKey:[item path]] integerValue]+1;
            [counts setObject:[NSNumber numberWithInteger:n] forKey:[item path]];
            key=[NSString stringWithFormat:@"%ld/%@",(long)n,[item path]];
        }
        [ids addObject:key];
    }
    [visibleIDs release]; visibleIDs=[ids copy];
    NSString *key=prior && [ids containsObject:prior]?prior:[ids firstObject];
    [stageView publishRows:ids selected:key];
    [self checkpointSoon];
    [self selectTrack:!albums&&!artists&&key?[list objectAtIndex:[ids indexOfObject:key]]:nil];
    [[searchField cell] setPlaceholderString:[NSString stringWithFormat:@"Search %@",sectionName]];
    [bar refresh];
}
- (void)populateInspectorFields {
    [selectedTrack retain]; [editing release]; editing=selectedTrack;
    [tagRevision release]; tagRevision=[[editing fileRevision] copy];
    NSArray *values=[NSArray arrayWithObjects:[editing title]?:@"",[editing artist]?:@"",[editing album]?:@"",
        [editing genre]?:@"",[editing year]?[NSString stringWithFormat:@"%ld",(long)[editing year]]:@"",
        [editing trackNumber]?[NSString stringWithFormat:@"%ld",(long)[editing trackNumber]]:@"",nil];
    for (int i=0;i<6;i++) {
        [fields[i] setStringValue:[values objectAtIndex:i]]; [fields[i] setEnabled:editing!=nil];
    }
    [inspectorView setNeedsDisplay:YES];
}
- (void)selectTrack:(LMTrack *)track {
    selectedTrack=track;
    if (!dirtyTags && (editing!=track || !editing)) [self populateInspectorFields];
    [self layoutViews];
}
- (void)toggleInspector:(id)sender {
    if (inspectorVisible) [window makeFirstResponder:stageView];
    inspectorVisible=!inspectorVisible; navigation=NO;
    [self layoutViews];
    if (inspectorVisible && editing) [window makeFirstResponder:fields[0]];
}
- (void)revertTags:(id)sender {
    [editing reloadMetadata];
    dirtyTags=NO; [window setDocumentEdited:NO];
    [self populateInspectorFields]; [self updateStatus]; [self checkpointSoon];
}
- (void)saveInspectorMetadata:(id)sender {
    if (!editing || !dirtyTags) return;
    [window makeFirstResponder:nil];
    for (int i=4;i<6;i++) {
        NSString *n=[fields[i] stringValue];
        if ([n length]>6 || [n rangeOfCharacterFromSet:[[NSCharacterSet decimalDigitCharacterSet] invertedSet]].location!=NSNotFound) {
            [self showToast:[NSString stringWithFormat:@"%@ needs a whole number",fieldName(i)]];
            [window makeFirstResponder:fields[i]]; return;
        }
    }
    LMTrack *copy=[LMTrack trackFromFile:[editing path]];
    if (copy && ![[copy fileRevision] isEqual:tagRevision]) {
        [self showToast:@"File changed · Revert to load the current tags"]; return;
    }
    [copy setTitle:[fields[0] stringValue]]; [copy setArtist:[fields[1] stringValue]];
    [copy setAlbum:[fields[2] stringValue]]; [copy setGenre:[fields[3] stringValue]];
    [copy setYear:[fields[4] integerValue]]; [copy setTrackNumber:[fields[5] integerValue]];
    NSString *reason=nil;
    if (![copy saveMetadataError:&reason]) {
        [self showToast:reason?:@"File unavailable · Restore it and retry Save Tags"]; return;
    }
    [self revertTags:nil]; [self reloadUI]; [self showToast:@"Tags saved"];
}
- (NSInteger)chosen {
    NSString *key=[stageView selected];
    if (!key || activeSection!=LMViewQueue) return -1;
    NSUInteger n=[queueIDs indexOfObject:key];
    return n==NSNotFound?-1:(NSInteger)n;
}
- (BOOL)canNext {
    return queueIndex>=0 && (queueIndex+1<(NSInteger)[queueIDs count] ||
        repeatMode==LMRepeatAll || (shuffleEnabled && [queueIDs count]>1));
}
- (BOOL)allowed:(SEL)a {
    NSInteger i=[self chosen];
    if (sel_isEqual(a,@selector(nextTrack:))) return [self canNext];
    if (sel_isEqual(a,@selector(previousTrack:)) || sel_isEqual(a,@selector(stopPlayback:)) ||
        sel_isEqual(a,@selector(seekForward:)) || sel_isEqual(a,@selector(seekBackward:))) return [engine currentTrack]!=nil;
    if (sel_isEqual(a,@selector(togglePlayPause:))) return [engine currentTrack] || queueIndex>=0 || [tracks count];
    if (sel_isEqual(a,@selector(moveUp:))) return i>=0 && ![[visibleIDs firstObject] isEqual:[stageView selected]];
    if (sel_isEqual(a,@selector(moveDown:))) return i>=0 && ![[visibleIDs lastObject] isEqual:[stageView selected]];
    if (sel_isEqual(a,@selector(removeEntry:))) return i>=0;
    if (sel_isEqual(a,@selector(undoQueue:))) return [history count]>0;
    if (sel_isEqual(a,@selector(redoQueue:))) return [future count]>0;
    if (sel_isEqual(a,@selector(saveInspectorMetadata:))) return dirtyTags;
    if (sel_isEqual(a,@selector(cycleSortMode:))) return activeSection!=LMViewQueue;
    if (sel_isEqual(a,@selector(playAllVisible:)) || sel_isEqual(a,@selector(shuffleAllVisible:))) return [tracks count]>0;
    if (sel_isEqual(a,@selector(enqueue:)) || sel_isEqual(a,@selector(playNext:)) ||
        sel_isEqual(a,@selector(favorite:)) || sel_isEqual(a,@selector(addToPlaylist:))) return selectedTrack!=nil;
    return YES;
}
- (BOOL)validateMenuItem:(id)item { return [self allowed:[item action]]; }
- (NSArray *)queueSnapshot {
    return [NSArray arrayWithObjects:[NSArray arrayWithArray:playbackQueue],[NSArray arrayWithArray:queueIDs],
        [stageView selected]?:@"",nil];
}
- (void)remember {
    [future removeAllObjects]; [history addObject:[self queueSnapshot]];
    if ([history count]>50) [history removeObjectAtIndex:0];
}
- (void)restoreFrom:(NSMutableArray *)source into:(NSMutableArray *)destination {
    NSArray *snapshot=[source lastObject];
    if (!snapshot) return;
    NSString *playing=queueIndex>=0?[queueIDs objectAtIndex:queueIndex]:nil;
    NSArray *keys=[snapshot objectAtIndex:1];
    if (playing && ![keys containsObject:playing]) { [self showToast:@"Pause and choose another song before undoing"]; return; }
    [destination addObject:[self queueSnapshot]];
    queueIndex=playing?(NSInteger)[keys indexOfObject:playing]:-1;
    [playbackQueue setArray:[snapshot objectAtIndex:0]]; [queueIDs setArray:keys];
    [self reloadUI]; [self revealKey:[snapshot lastObject]]; [source removeLastObject];
    [self showToast:source==history?@"Queue change undone":@"Queue change redone"];
}
- (void)undoQueue:(id)sender { [self restoreFrom:history into:future]; }
- (void)redoQueue:(id)sender { [self restoreFrom:future into:history]; }
- (void)insertAt:(NSUInteger)i {
    if (!selectedTrack) return;
    [self remember];
    [playbackQueue insertObject:selectedTrack atIndex:i]; [queueIDs insertObject:newID() atIndex:i];
    [self reloadUI]; [self showToast:[NSString stringWithFormat:@"Queued %@",[selectedTrack title]]];
}
- (void)enqueue:(id)sender { [self insertAt:[playbackQueue count]]; }
- (void)playNext:(id)sender { [self insertAt:queueIndex+1]; }
- (void)move:(NSInteger)delta {
    NSInteger i=[self chosen];
    if (i<0) return;
    NSInteger target=(NSInteger)[visibleIDs indexOfObject:[stageView selected]]+delta;
    if (target<0 || target>=(NSInteger)[visibleIDs count]) return;
    NSInteger j=[queueIDs indexOfObject:[visibleIDs objectAtIndex:target]];
    [self remember];
    [playbackQueue exchangeObjectAtIndex:i withObjectAtIndex:j];
    [queueIDs exchangeObjectAtIndex:i withObjectAtIndex:j];
    if (queueIndex==i) queueIndex=j;
    else if (queueIndex==j) queueIndex=i;
    [self reloadUI]; [self revealKey:[queueIDs objectAtIndex:j]];
    [self showToast:[NSString stringWithFormat:@"Moved to position %ld",(long)j+1]];
}
- (void)moveUp:(id)sender { [self move:-1]; }
- (void)moveDown:(id)sender { [self move:1]; }
- (void)removeEntry:(id)sender {
    NSInteger i=[self chosen];
    if (i<0) return;
    BOOL current=i==queueIndex;
    NSUInteger selection=[visibleIDs indexOfObject:[stageView selected]];
    [self remember];
    [playbackQueue removeObjectAtIndex:i]; [queueIDs removeObjectAtIndex:i];
    if (current) {
        queueIndex=-1;
        pendingPosition=0;
        generation++;
        [engine unload];
        if ([queueIDs count]) [self loadIndex:MIN(i,(NSInteger)[queueIDs count]-1) context:nil play:NO];
    } else if (queueIndex>i) queueIndex--;
    [self reloadUI];
    if ([visibleIDs count]) [self revealKey:[visibleIDs objectAtIndex:MIN(selection,[visibleIDs count]-1)]];
    [self showToast:@"Removed from queue · Ctrl+Z to undo"];
}
- (void)loadIndex:(NSInteger)i context:(NSArray *)context play:(BOOL)play {
    NSArray *list=context?:playbackQueue;
    if (i<0 || i>=(NSInteger)[list count]) return;
    restoring=YES;
    LMTrack *target=[list objectAtIndex:i];
    if (![target fileRevision]) [target reloadMetadata];
    BOOL retry=!context && i==queueIndex && ![engine currentTrack];
    BOOL ok=[engine loadTrack:target autoPlay:play&&!retry error:NULL];
    if (ok && retry) {
        [engine seekToSeconds:pendingPosition];
        if (play) [engine play];
    }
    restoring=NO;
    if (!ok) { [self updatePlayer]; return; }
    if (context) {
        [history removeAllObjects]; [future removeAllObjects];
        [playbackQueue setArray:list]; [queueIDs removeAllObjects];
        for (NSUInteger j=0;j<[list count];j++) [queueIDs addObject:newID()];
    }
    queueIndex=i; generation++; pendingPosition=0;
    [error release]; error=nil; [self clearToast];
    [self updatePlayer]; [self reloadUI];
}
- (void)playTrack:(LMTrack *)track inContext:(NSArray *)list {
    BOOL visible=list==tracks;
    if (visible && activeSection==LMViewQueue) { [self loadIndex:[self chosen] context:nil play:YES]; return; }
    NSUInteger i=visible?[visibleIDs indexOfObject:[stageView selected]]:[list indexOfObject:track];
    if (i<[list count]) [self loadIndex:i context:list play:YES];
}
- (void)playAllVisible:(id)sender { [self loadIndex:0 context:tracks play:YES]; }
- (void)shuffleAllVisible:(id)sender {
    if (![tracks count]) return;
    shuffleEnabled=YES;
    [self loadIndex:arc4random_uniform([tracks count]) context:tracks play:YES];
}
- (void)togglePlayPause:(id)sender {
    [error release]; error=nil;
    if (![engine currentTrack] && queueIndex>=0) [self loadIndex:queueIndex context:nil play:YES];
    else if (![engine currentTrack]) [self playAllVisible:sender];
    else [engine togglePlayPause];
}
- (void)stopPlayback:(id)sender { [engine stop]; }
- (void)previousTrack:(id)sender {
    if ([engine positionSeconds]>3) { [engine seekToSeconds:0]; return; }
    [self loadIndex:queueIndex>0?queueIndex-1:(NSInteger)[queueIDs count]-1 context:nil play:[engine isPlaying]];
}
- (void)advance:(BOOL)play {
    if (![self canNext]) return;
    NSUInteger n=[queueIDs count];
    NSUInteger step=shuffleEnabled && n>1?1+arc4random_uniform(n-1):1;
    [self loadIndex:(queueIndex+step)%n context:nil play:play];
}
- (void)nextTrack:(id)sender { [self advance:[engine isPlaying]]; }
- (void)seekForward:(id)sender { [engine seekByDelta:LMMediaSeekStepMs/1000.]; [bar refresh]; }
- (void)seekBackward:(id)sender { [engine seekByDelta:-LMMediaSeekStepMs/1000.]; [bar refresh]; }
- (void)toggleShuffle:(id)sender { shuffleEnabled=!shuffleEnabled; [bar refresh]; }
- (void)cycleRepeatMode:(id)sender { repeatMode=(repeatMode+1)%3; [bar refresh]; }
- (void)setVolumeLevel:(float)v { [engine setVolume:v]; [engine setMuted:NO]; [bar refresh]; }
- (void)volumeUp:(id)sender { [self setVolumeLevel:[engine volume]+.1]; }
- (void)volumeDown:(id)sender { [self setVolumeLevel:[engine volume]-.1]; }
- (void)toggleMute:(id)sender { [engine setMuted:![engine isMuted]]; [bar refresh]; }
- (void)audioEngineDidChangeState:(LMAudioEngine *)eng {
    if (!restoring) { [self clearToast]; [self updatePlayer]; }
}
- (void)audioEngineDidFinishTrack:(LMAudioEngine *)eng {
    if (repeatMode==LMRepeatOne) [self loadIndex:queueIndex context:nil play:YES];
    else if ([self canNext]) [self advance:YES];
    else [self updatePlayer];
}
- (void)audioEngine:(LMAudioEngine *)eng didEncounterError:(NSString *)message {
    [error release]; error=[message copy]; [self updateStatus];
}
- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename {
    NSString *ext = [[filename pathExtension] lowercaseString];
    if ([ext isEqualToString:@"m3u"] || [ext isEqualToString:@"m3u8"] || [ext isEqualToString:@"pls"]) {
        LMPlaylist *pl = [library importPlaylistFile:filename];
        if (pl) {
            [self selectPlaylist:pl];
            [self showToast:[NSString stringWithFormat:@"Imported playlist \"%@\"", [pl name]]];
            return YES;
        }
        return NO;
    }
    LMTrack *t = [library importSingleFile:filename];
    if (t) {
        [self playTrack:t inContext:[library allTracks]];
        return YES;
    }
    return NO;
}

- (void)importFolderPanel:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseFiles:NO];
    [panel setCanChooseDirectories:YES];
    [panel setAllowsMultipleSelection:NO];
    [panel setTitle:@"Import Music Folder"];
    if ([panel runModal] == NSOKButton) {
        NSString *dir = [panel filename];
        NSUInteger added = [library scanDirectory:dir];
        [self showToast:[NSString stringWithFormat:@"Imported %lu tracks from %@",
            (unsigned long)added, [dir lastPathComponent]]];
        [self reloadUI];
    }
}

- (void)openAudioFilePanel:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseFiles:YES];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:YES];
    [panel setTitle:@"Open Audio Files"];
    NSArray *types = [NSArray arrayWithObjects:@"flac", @"ogg", @"oga", @"opus", @"mp3", @"wav", @"aif", @"aiff", nil];
    if ([panel runModalForTypes:types] == NSOKButton) {
        LMTrack *first = nil;
        for (NSString *f in [panel filenames]) {
            LMTrack *t = [library importSingleFile:f];
            if (t && !first) first = t;
        }
        if (first) [self playTrack:first inContext:[library allTracks]];
        [self reloadUI];
    }
}

- (void)importPlaylistPanel:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseFiles:YES];
    [panel setCanChooseDirectories:NO];
    [panel setTitle:@"Import Playlist (M3U / PLS)"];
    NSArray *types = [NSArray arrayWithObjects:@"m3u", @"m3u8", @"pls", nil];
    if ([panel runModalForTypes:types] == NSOKButton) {
        LMPlaylist *pl = [library importPlaylistFile:[panel filename]];
        if (pl) {
            [self selectPlaylist:pl];
            [self showToast:[NSString stringWithFormat:@"Imported \"%@\" (%lu tracks)",
                [pl name], (unsigned long)[[pl tracks] count]]];
        }
    }
}

- (void)exportPlaylistFormatPLS:(BOOL)isPLS {
    LMPlaylist *pl = activePlaylist;
    if (!pl) {
        pl = [[[LMPlaylist alloc] initWithName:@"Lumen Queue" filePath:nil] autorelease];
        for (LMTrack *t in [self visibleTracks]) [pl addTrack:t];
    }
    NSSavePanel *panel = [NSSavePanel savePanel];
    [panel setRequiredFileType:isPLS ? @"pls" : @"m3u"];
    [panel setTitle:isPLS ? @"Export PLS Playlist" : @"Export M3U Playlist"];
    if ([panel runModalForDirectory:NSHomeDirectory()
                               file:[[pl name] stringByAppendingPathExtension:isPLS ? @"pls" : @"m3u"]] == NSOKButton) {
        BOOL ok = isPLS
            ? [LMPlaylistArchiver savePlaylist:pl toPLSFile:[panel filename] relativeToBase:NO]
            : [LMPlaylistArchiver savePlaylist:pl toM3UFile:[panel filename] relativeToBase:NO];
        [self showToast:ok ? @"Playlist exported" : @"Export failed"];
    }
}

- (void)exportActivePlaylistM3U:(id)sender { [self exportPlaylistFormatPLS:NO]; }
- (void)exportActivePlaylistPLS:(id)sender { [self exportPlaylistFormatPLS:YES]; }
- (void)showNewPlaylistPrompt:(id)sender {
    newPlaylistBarVisible=YES; [self layoutViews]; [window makeFirstResponder:newPlaylistField];
}
- (void)cancelNewPlaylist:(id)sender {
    [window makeFirstResponder:stageView]; newPlaylistBarVisible=NO; [self layoutViews];
}
- (void)confirmNewPlaylist:(id)sender {
    if (!newPlaylistBarVisible) return;
    NSString *name=[[newPlaylistField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![name length] || [name hasPrefix:@"."] || [name containsString:@"/"]) {
        [self showToast:@"Choose a playlist name without a leading dot or slash"]; return;
    }
    LMPlaylist *pl=[library createPlaylistNamed:name];
    if (!pl) { [self showToast:@"Name taken or folder unavailable · Try another name"]; return; }
    if (selectedTrack) [pl addTrack:selectedTrack];
    if (![library persistPlaylist:pl]) {
        [library deletePlaylist:pl]; [self showToast:@"Could not write playlist · Check permissions"]; return;
    }
    [self cancelNewPlaylist:nil]; [newPlaylistField setStringValue:@""];
    navigation=NO;
    [self selectPlaylist:pl]; [self showToast:@"Playlist created"];
}
- (void)addToPlaylist:(id)sender {
    if (!selectedTrack) return;
    LMPlaylist *target=nil;
    if ([sender isKindOfClass:[NSMenuItem class]] && [sender representedObject]) target=[sender representedObject];
    if (!target) {
        NSMenu *menu=[[[NSMenu alloc] initWithTitle:@"Add to Playlist"] autorelease];
        for (LMPlaylist *pl in [library playlists]) {
            BOOL local=[[[pl filePath] stringByDeletingLastPathComponent] isEqual:
                [[library dataDirectory] stringByAppendingPathComponent:@"playlists"]];
            NSString *label=local?[pl name]:[[pl name] stringByAppendingString:@" (make copy)"];
            NSMenuItem *item=[menu addItemWithTitle:label action:@selector(addToPlaylist:) keyEquivalent:@""];
            [item setTarget:self]; [item setRepresentedObject:pl];
        }
        [[menu addItemWithTitle:@"New Playlist…" action:@selector(showNewPlaylistPrompt:) keyEquivalent:@""] setTarget:self];
        [actions[0] showMenu:menu];
        return;
    }
    // Imported lists may contain comments, streams, missing files or unsupported
    // entries. Keep their source intact and edit a private copy instead.
    NSString *folder=[[library dataDirectory] stringByAppendingPathComponent:@"playlists"];
    if (![[[target filePath] stringByDeletingLastPathComponent] isEqual:folder]) {
        LMPlaylist *local=[library createPlaylistNamed:[[target name] stringByAppendingString:@" Copy"]];
        if (!local) { [self showToast:@"Select the existing copy or create a playlist"]; return; }
        [[local tracks] addObjectsFromArray:[target tracks]];
        target=local;
    }
    [target addTrack:selectedTrack];
    if (![library persistPlaylist:target]) {
        [[target tracks] removeLastObject]; [self showToast:@"Playlist unavailable · Check permissions"]; return;
    }
    [self reloadUI]; [self showToast:[NSString stringWithFormat:@"Added to %@",[target name]]];
}
- (void)favorite:(id)sender {
    [selectedTrack setFavorite:![selectedTrack isFavorite]]; [self reloadUI];
}
- (void)rescanLibrary:(id)sender {
    NSUInteger added = 0;
    NSArray *roots = [[[library libraryRoots] copy] autorelease];
    for (NSString *root in roots) {
        added += [library scanDirectory:root];
    }
    [self showToast:[NSString stringWithFormat:@"Library rescanned (%lu new)", (unsigned long)added]];
    [self reloadUI];
}
- (NSDictionary *)snapshot {
    NSMutableArray *paths=[NSMutableArray array], *favorites=[NSMutableArray array], *draft=[NSMutableArray array];
    for (LMTrack *t in playbackQueue) [paths addObject:[t path]];
    for (LMTrack *t in [library allTracks]) if ([t isFavorite]) [favorites addObject:[t path]];
    if (dirtyTags && editing) {
        [draft addObject:[editing path]];
        for (int i=0;i<6;i++) [draft addObject:[fields[i] currentEditor]?[[fields[i] currentEditor] string]:[fields[i] stringValue]];
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:paths,@"queue",[NSNumber numberWithInteger:queueIndex],@"index",
        [NSNumber numberWithDouble:[engine currentTrack]?[engine positionSeconds]:pendingPosition],@"time",[NSNumber numberWithFloat:[engine volume]],@"volume",
        [NSNumber numberWithBool:[engine isMuted]],@"mute",favorites,@"favorites",draft,@"tags",
        tagRevision?:@"",@"tagRevision",
        [NSArray arrayWithArray:[library libraryRoots]],@"roots",error?:@"",@"outputError",
        [[library playlists] valueForKey:@"filePath"],@"playlists",
        [(LMWindow *)window utilityGeometry],@"geometry",nil];
}
- (BOOL)saveState {
    if ([checkpoint flush:[self snapshot]]) return YES;
    [self showToast:@"Could not save queue · Check storage and retry Close"];
    return NO;
}
- (void)loadStartupLibrary {
    NSUserDefaults *defaults=[NSUserDefaults standardUserDefaults];
    NSString *path=[[library dataDirectory] stringByAppendingPathComponent:@"player.plist"];
    id state=[NSPropertyListSerialization propertyListWithData:[NSData dataWithContentsOfFile:path]
        options:NSPropertyListImmutable format:NULL error:NULL];
    if (![state isKindOfClass:[NSDictionary class]]) state=nil;
    for (NSString *key in [NSArray arrayWithObjects:@"queue",@"tags",@"roots",@"favorites",@"playlists",nil]) {
        id array=[state objectForKey:key];
        if (array && ![array isKindOfClass:[NSArray class]]) { state=nil; break; }
        for (id value in array) if (![value isKindOfClass:[NSString class]]) { state=nil; break; }
    }
    for (NSString *key in [NSArray arrayWithObjects:@"volume",@"mute",@"time",@"index",nil]) {
        id value=[state objectForKey:key];
        if (value && (![value isKindOfClass:[NSNumber class]] || !isfinite([value doubleValue]))) state=nil;
    }
    id message=[state objectForKey:@"outputError"];
    if (message && ![message isKindOfClass:[NSString class]]) state=nil;
    NSString *root=[defaults stringForKey:@"LibraryPath"]?:
        [[[NSProcessInfo processInfo] environment] objectForKey:@"LUMEN_MUSIC_LIBRARY"]?:
        [NSHomeDirectory() stringByAppendingPathComponent:@"Music"];
    [library scanDirectory:root];
    for (NSString *dir in [state objectForKey:@"roots"]) if ([dir isKindOfClass:[NSString class]]) [library scanDirectory:dir];
    for (NSString *list in [state objectForKey:@"playlists"])
        if ([[NSFileManager defaultManager] fileExistsAtPath:list]) [library importPlaylistFile:list];
    NSArray *saved=[state objectForKey:@"queue"];
    NSInteger wanted=[[state objectForKey:@"index"] integerValue];
    NSUInteger index=0;
    for (NSString *file in saved) {
        LMTrack *t=[library importSingleFile:file];
        if (!t && [file isAbsolutePath] && [LMTrack isSupportedAudioPath:file]) t=[LMTrack unavailableTrack:file];
        if (t) {
            if (index==wanted) queueIndex=[playbackQueue count];
            [playbackQueue addObject:t];
        }
        index++;
    }
    BOOL resume=queueIndex>=0;
    if (!saved) [playbackQueue setArray:[library allTracks]];
    for (NSUInteger j=0;j<[playbackQueue count];j++) [queueIDs addObject:newID()];
    for (NSString *file in [state objectForKey:@"favorites"]) [[library trackForPath:file] setFavorite:YES];
    if (state) {
        if ([state objectForKey:@"volume"]) [engine setVolume:[[state objectForKey:@"volume"] floatValue]];
        [engine setMuted:[[state objectForKey:@"mute"] boolValue]];
        if ([[state objectForKey:@"outputError"] length]) error=[[state objectForKey:@"outputError"] copy];
        [(LMWindow *)window restoreUtilityGeometry:[state objectForKey:@"geometry"]];
    }
    if ([playbackQueue count]) {
        if (!resume) queueIndex=0;
        pendingPosition=resume?[[state objectForKey:@"time"] doubleValue]:0;
        if ([engine loadTrack:[playbackQueue objectAtIndex:queueIndex] autoPlay:NO error:NULL]) {
            if (resume) [engine seekToSeconds:pendingPosition];
            pendingPosition=0;
        }
    }
    NSString *view=[defaults stringForKey:@"StartView"];
    if ([view isEqual:@"albums"]) activeSection=LMViewAlbums;
    if ([view isEqual:@"artists"]) activeSection=LMViewArtists;
    if ([view isEqual:@"queue"]) activeSection=LMViewQueue;
    if ([view isEqual:@"inspector"]) inspectorVisible=YES;
    if ([view isEqual:@"playlist"] && [[library playlists] count]) [self selectPlaylist:[[library playlists] firstObject]];
    NSArray *draft=[state objectForKey:@"tags"];
    if ([draft count]==7) {
        [editing release];
        editing=[([library importSingleFile:[draft firstObject]]?:[LMTrack unavailableTrack:[draft firstObject]]) retain];
        [tagRevision release]; tagRevision=nil;
        id revision=[state objectForKey:@"tagRevision"];
        if ([revision isKindOfClass:[NSString class]]) tagRevision=[revision copy];
        dirtyTags=inspectorVisible=YES;
        [window setDocumentEdited:YES];
        for (int i=0;i<6;i++) [fields[i] setStringValue:[draft objectAtIndex:i+1]];
    }
}
- (void)updatePlayer {
    [bar refresh]; [self updateStatus];
    [self checkpointSoon];
    [sidebarView setNeedsDisplay:YES];
    [stageView setNeedsDisplay:YES]; LMAccessibilityCollectionDidChange(stageView);
    publishSession(bus,self);
    if ([engine isPlaying]) {
        if (!activity) activity=[LMActivity begin:@"Music playback" owner:self show:@selector(raisePlayer:) stop:@selector(stopPlayback:)];
    } else if (activity) {
        if (![self saveState]) { [self raisePlayer:nil]; }
        if ([mini isVisible]) [mini close];
        [activity finish]; activity=nil;
    }
}
- (void)raisePlayer:(id)sender {
    if ([bar superview]!=surface) {
        [bar removeFromSuperview]; [surface addSubview:bar];
    }
    [window makeKeyAndOrderFront:nil]; [self layoutViews]; [window makeFirstResponder:stageView];
    if ([mini isVisible]) [mini close];
}
- (void)closePlayer:(id)sender { [[NSApp keyWindow] performClose:sender]; }
- (BOOL)windowShouldClose:(id)owner {
    if (![self saveState]) return NO;
    if (owner==mini && [engine isPlaying]) { [self performSelector:@selector(raisePlayer:) withObject:nil afterDelay:0]; return NO; }
    return YES;
}
- (void)windowWillClose:(NSNotification *)note {
    if ([note object]!=window || !activity) return;
    // Until the shell exports live jobs, leave a modeless controller reachable.
    if (!mini) {
        mini=[[MusicWindow alloc] initWithContentRect:NSMakeRect(0,0,420,132)
            styleMask:NSTitledWindowMask|NSClosableWindowMask backing:NSBackingStoreBuffered defer:NO];
        [mini setReleasedWhenClosed:NO]; [mini setTitle:@"Music Activity"];
        [mini setDelegate:self]; [mini center];
    }
    [window makeFirstResponder:nil];
    [bar removeFromSuperview]; [[mini contentView] addSubview:bar];
    [bar setFrame:[[mini contentView] bounds]];
    [bar->prev setNextKeyView:bar->play]; [bar->play setNextKeyView:bar->next];
    [bar->next setNextKeyView:bar->repeat]; [bar->repeat setNextKeyView:bar->time];
    [bar->time setNextKeyView:bar->show]; [bar->show setNextKeyView:bar->shuffle];
    [bar->shuffle setNextKeyView:bar->prev];
    [mini makeKeyAndOrderFront:nil]; [mini makeFirstResponder:bar->time];
}
@end
