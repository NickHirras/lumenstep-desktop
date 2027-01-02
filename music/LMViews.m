// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMViews.h"
#import <GNUstepGUI/GSTheme.h>
#include <math.h>
#include <stdlib.h>
#import "../kit/LumenBar.inc"
#import "../kit/LumenSegments.inc"
#import "../kit/LumenTransport.inc"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenRowList.inc"
#define LM_SIDEBAR_CUSTOM_MENU 1
#import "../kit/LumenSidebar.inc"
#import "../kit/LumenFormats.h"
#import "../kit/LumenScroll.inc"
#import "../kit/LumenUtility.inc"
#import "../kit/LumenCheckpoint.inc"
#import "../kit/LumenLoad.inc"
#import "../kit/LumenNavigation.h"
#import "../kit/LumenSend.inc"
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
    [b setOutlined:YES];
    [b configure:name label:name selected:NO palette:LMPaletteCurrent()];
    [b setTarget:owner]; [b setAction:action]; [host addSubview:b];
    return b;
}
static void drawCenteredText(NSString *text, NSRect box, CGFloat size, BOOL bold, unsigned ink) {
    if (![text length] || box.size.width<=0) return;
    NSDictionary *attrs = [NSDictionary dictionaryWithObjectsAndKeys:LMFont(size,bold),NSFontAttributeName,
        LMRawColor(ink),NSForegroundColorAttributeName,nil];
    NSString *line = LMFit(text,MAX(0,box.size.width-8),attrs);
    NSSize sz = [line sizeWithAttributes:attrs];
    [line drawAtPoint:NSMakePoint(round(NSMidX(box)-sz.width/2),round(NSMidY(box)-sz.height/2)) withAttributes:attrs];
}
static NSString *programTimeText(LMTrack *t) {
    BOOL live=[t isLiveProgram];
    NSTimeZone *tz=[NSTimeZone localTimeZone];
    NSDate *start=[NSDate dateWithTimeIntervalSince1970:[[[t source] objectForKey:@"start"] doubleValue]];
    NSDate *end=[NSDate dateWithTimeIntervalSince1970:[[[t source] objectForKey:@"end"] doubleValue]];
    if (live) return [@"Live until " stringByAppendingString:LMFormatTime(end,tz,NO)];
    NSString *today=[[NSDate date] descriptionWithCalendarFormat:@"%Y-%m-%d" timeZone:tz locale:nil];
    NSString *day=[[start descriptionWithCalendarFormat:@"%Y-%m-%d" timeZone:tz locale:nil] isEqual:today]?@"Today":
        [start descriptionWithCalendarFormat:@"%a" timeZone:tz locale:nil];
    return [NSString stringWithFormat:@"%@ · %@–%@",day,LMFormatTime(start,tz,NO),LMFormatTime(end,tz,NO)];
}

@interface MusicSegments : LMSegments {
@public
    BOOL allowReselect;
}
@end
@implementation MusicSegments
- (void)choose:(NSButton *)sender {
    if ([sender tag] == selected && !allowReselect) return;
    [self setSelectedIndex:[sender tag]];
    if (command) [NSApp sendAction:command to:receiver from:self];
}
@end
static void place(NSView *v, NSRect frame) {
    [v setHidden:NSIsEmptyRect(frame)];
    if (!NSIsEmptyRect(frame)) [v setFrame:frame];
}

// Tab through the visible controls of one window, in this order.
static void linkKeyViews(NSView **order, NSUInteger count, NSView *content) {
    NSView *first=nil, *prior=nil;
    for (NSUInteger i=0;i<count;i++) {
        NSView *v=order[i];
        if (!v || ![v isDescendantOf:content] || [v isHiddenOrHasHiddenAncestor]) continue;
        if (!first) first=v;
        [prior setNextKeyView:v]; prior=v;
    }
    [prior setNextKeyView:first];
}
// Below this width the transport moves to its own row of the player bar.
static BOOL narrowBar(CGFloat width) { return width<1020; }

static NSArray *sections(void) {
    return [NSArray arrayWithObjects:@"Listen Now",@"Podcasts",@"Radio",@"Downloads",@"Audiobooks",@"Services",@"All Songs",@"Albums",@"Artists",@"Up Next",nil];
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
    MGPlay, MGHome, MGPodcast, MGRadio, MGDownload, MGBook, MGServices,
} MusicGlyph;

static void drawGlyph(MusicGlyph g, NSRect r, int hex) {
    CGFloat cx = NSMidX(r), cy = NSMidY(r);
    CGFloat s = MIN(NSWidth(r), NSHeight(r));
    NSBezierPath *p = [NSBezierPath bezierPath];

    switch (g) {
        case MGServices:
            for (int i=-1;i<=1;i+=2) {
                [p appendBezierPathWithOvalInRect:NSMakeRect(cx-5+3*i,cy-5,10,10)];
            }
            strokePath(p,hex,1.5);
            return;
        case MGBook:
            for (int i=-1;i<=1;i+=2) {
                LMLine(cx,cy+6,cx+7*i,cy+4,hex,1.6);
                LMLine(cx+7*i,cy+4,cx+7*i,cy-6,hex,1.6);
                LMLine(cx+7*i,cy-6,cx,cy-4,hex,1.6);
            }
            LMLine(cx,cy-4,cx,cy+6,hex,1.6);
            return;
        case MGHome:
            for (int i=-2;i<=2;i++) {
                CGFloat h=3+(i==0?4:i==-1?2:0);
                LMLine(cx+i*3,cy-h,cx+i*3,cy+h,hex,1.8);
            }
            return;
        case MGPodcast:
        case MGRadio:
            for (int i=0;i<2;i++) {
                CGFloat a=i?7:4;
                NSBezierPath *arc=[NSBezierPath bezierPath];
                [arc appendBezierPathWithArcWithCenter:NSMakePoint(cx,cy) radius:a
                    startAngle:g==MGPodcast?135:300 endAngle:g==MGPodcast?405:420];
                strokePath(arc,hex,1.5);
                if (g==MGRadio) {
                    arc=[NSBezierPath bezierPath];
                    [arc appendBezierPathWithArcWithCenter:NSMakePoint(cx,cy) radius:a startAngle:120 endAngle:240];
                    strokePath(arc,hex,1.5);
                }
            }
            LMLine(cx,cy-1,cx,cy+(g==MGPodcast?7:1),hex,2.5);
            return;
        case MGDownload:
            LMLine(cx,cy-7,cx,cy+3,hex,1.6);
            LMLine(cx-4,cy-1,cx,cy+3,hex,1.6); LMLine(cx+4,cy-1,cx,cy+3,hex,1.6);
            LMLine(cx-6,cy+6,cx+6,cy+6,hex,1.6);
            return;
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

// Station dials and podcast waveforms distinguish sources without remote artwork.
static void sleeve(NSRect rect, LMTrack *t, CGFloat radius) {
    if ([t isBook]) {
        drawAlbumArtwork(rect,[t title],radius);
        CGFloat spine=NSMinX(rect)+NSWidth(rect)*.1;
        [[NSColor colorWithCalibratedWhite:0 alpha:.32] set];
        NSRectFill(NSMakeRect(spine,NSMinY(rect),2,NSHeight(rect)));
        [[NSColor colorWithCalibratedWhite:1 alpha:.6] set];
        NSRectFill(NSMakeRect(spine+2,NSMinY(rect),1,NSHeight(rect)));
        return;
    }
    if ([[[t source] objectForKey:@"kind"] isEqual:@"portal"]) {
        LMPalette palette=LMPaletteCurrent();
        NSBezierPath *tile=[NSBezierPath bezierPathWithRoundedRect:rect xRadius:LMRadiusControl yRadius:LMRadiusControl];
        [[LMRawColor(palette.accentText) colorWithAlphaComponent:LMOpacityPressed] set]; [tile fill];
        for (int i=-1;i<=1;i+=2) {
            CGFloat x=NSMidX(rect)-10,y=NSMidY(rect)+5*i;
            [LMRawColor(palette.accentText) set];
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x,y-4,20,8) xRadius:2 yRadius:2] stroke];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x+3,y-1.5,3,3)] fill];
        }
        return;
    }
    if (![t source] || ([t isNavigation] && ![t isProgram]) || [[t source] objectForKey:@"server"]) { drawAlbumArtwork(rect,[t album],radius); return; }
    // Keep the same identity in the home grid, detail list and transport.
    unsigned seed=0;
    for (NSUInteger i=0;i<[[t album] length];i++) seed=seed*31+[[t album] characterAtIndex:i];
    unsigned bases[]={0x133b6c,0x952754,0x412790,0x176855,0x843122,0x225781};
    unsigned ends[]={0x319ab6,0xed784e,0x9a61d5,0x49ac88,0xe69530,0x7753ae};
    NSUInteger choice=(seed>>3)%6;
    NSGradient *sky=[[[NSGradient alloc] initWithStartingColor:LMRawColor(bases[choice])
        endingColor:LMRawColor(ends[choice])] autorelease];
    NSBezierPath *clip=[NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius];
    [NSGraphicsContext saveGraphicsState];
    [clip addClip]; [sky drawInRect:rect angle:26];
    CGFloat width=NSWidth(rect);
    for (int j=0;j<8;j++) {
        CGFloat r=width*(.24+j*.062);
        NSRect ring=NSMakeRect(NSMinX(rect)+width*(.15+(seed%5)*.17)-r,NSMaxY(rect)-r,2*r,2*r);
        strokePath([NSBezierPath bezierPathWithOvalInRect:ring],
            LMMixHex(ends[choice],bases[choice],.4),r*.019);
    }
    [NSGraphicsContext restoreGraphicsState];
    CGFloat a=MIN(NSWidth(rect),NSHeight(rect)), x=NSMidX(rect), y=NSMidY(rect);
    [[NSColor colorWithCalibratedWhite:0 alpha:.1] set];
    [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius] fill];
    if ([t isStation] || [t isProgram]) {
        for (int j=1;j<=3;j++) {
            CGFloat r=a*.114*j;
            strokePath([NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x-r,y-r,r*2,r*2)],0xffffff,MAX(1,a*.016));
        }
        LMLine(x,y,x+a*.23,y-a*.23,0xffffff,MAX(1.5,a*.038));
    } else {
        for (int j=-5;j<=5;j++) {
            CGFloat h=a*(.055+.19*fabs(cos(j*.74))*(1-fabs(j)/7));
            LMLine(x+a*.067*j,y-h,x+a*.067*j,y+h,0xffffff,MAX(1,a*.029));
        }
    }
}

@interface MusicList : LMRowList {
@public
    LMMusicController *c;
    BOOL side, albums, artists, home, welcome;
    NSArray *items;
    LMCollectionLayout grid;
}
- (void)fit:(NSSize)size;
- (NSString *)selected;
@end

@implementation MusicList
- (void)dealloc { [items release]; [super dealloc]; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (NSString *)selected {
    NSUInteger i = [[rowSelection indexes] firstIndex];
    return i<[items count] ? [[rowSelection keys] objectAtIndex:i] : nil;
}
- (void)fit:(NSSize)size {
    CGFloat gap = side ? LMSpace2 : LMPageInset(size.width);
    CGFloat w = MAX(1,size.width-gap*2), s = c->scale;
    NSUInteger cols = home?MAX(1,MIN(3,floor(w/(222*s)))):albums ? MAX(1,floor((w+gap)/(LMLayoutNavigationMin*s+gap))) : 1;
    CGFloat cell = floor((w+gap)/cols)-gap;
    CGFloat height = home?MIN(158,cell*.52)+ceil(88*s):albums ? cell+ceil(LMSpace10*s) : ceil((side?LMSizeRow:LMSpace9+LMSpace2)*s);
    if (!side && c->activeSection==LMViewBooks) height=ceil((c->openBook?56:100)*s);
    grid = (LMCollectionLayout){{gap,side?LMSpace8:LMSpace2},{cell+gap,height},{cell,height},cols,[items count]};
    [self setFrameSize:NSMakeSize(size.width,MAX(size.height,grid.origin.y+
        ((grid.count+cols-1)/cols)*height + (side?LMSpace9*2:LMSpace2)))];
}
- (NSRect)rectForRow:(NSUInteger)i {
    NSRect r = LMCollectionRect(grid,i);
    if (side && i>=LMViewAllSongs) r.origin.y += LMSpace9;
    if (side && i>=LMViewPlaylist) r.origin.y += LMSpace9;
    return r;
}
- (BOOL)lumenAccessibilityIsGrid { return albums || home; }
- (NSString *)accessibilityLabel {
    if (side) return @"Library";
    if ([items count] || c->worker) return c->sectionName;
    NSString *detail=nil, *title=[c emptyTitle:&detail];
    return [NSString stringWithFormat:@"%@, %@. %@",c->sectionName,title,detail];
}
- (BOOL)current:(NSUInteger)i {
    if (side || welcome || albums || artists || ![c->engine isPlaying]) return NO;
    if (c->openBook) return !c->viewingMarks && [[c->openBook path] isEqual:[[c->engine currentTrack] path]] &&
        [items objectAtIndex:i]==[c->openBook chapterAt:[c->engine positionSeconds]];
    if (c->guideOpen) {
        LMTrack *program=[items objectAtIndex:i];
        return [program isLiveProgram] && [[[program source] objectForKey:@"station"] isEqual:[[c->engine currentTrack] path]];
    }
    if (c->activeSection==LMViewQueue)
        return c->queueIndex>=0 && [[c->visibleIDs objectAtIndex:i] isEqual:[c->queueIDs objectAtIndex:c->queueIndex]];
    return [[[items objectAtIndex:i] path] isEqual:[[c->engine currentTrack] path]];
}
- (NSString *)findTitleForRow:(NSUInteger)i {
    if (i>=[items count]) return nil;
    id item = [items objectAtIndex:i];
    if (side || welcome) return item;
    if (c->openBook) return [item objectForKey:@"title"];
    return albums ? [item album] : artists ? [item artist] : [item title];
}
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    id item = [items objectAtIndex:i];
    if (side || welcome) return item;
    if (c->openBook) return [NSString stringWithFormat:@"%@ %@, %@%@",
        c->viewingMarks?@"Bookmark":@"Chapter",[item objectForKey:@"title"],
        LMPlaybackClock([[item objectForKey:@"start"] doubleValue]),[self current:i]?@", Playing":@""];
    if (albums) return [NSString stringWithFormat:@"%@, %@",[item album],[item artist]];
    if (artists) return [item artist];
    if (home || [item source]) return [NSString stringWithFormat:@"%@, %@, %@%@",
        [item title],[item byline],[c->listen detail:item],[self current:i]?@", Playing":@""];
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
        if (i<LMViewPlaylist) [c selectSection:i];
        else [c selectPlaylist:[[c->library playlists] objectAtIndex:i-LMViewPlaylist]];
        if (keepHere) { c->navigation=YES; [c layoutViews]; }
    } else {
        [self publishRows:[rowSelection keys] selected:[[rowSelection keys] objectAtIndex:i]];
        c->pickedAt=c->generation;
        [c selectTrack:c->openBook?:((albums||artists||welcome) ? nil : [items objectAtIndex:i])];
    }
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i {
    if (![self selectRow:i]) return NO;
    if (side) {
        c->navigation = NO; [c layoutViews]; [[self window] makeFirstResponder:c->stageView];
    } else if (welcome) {
        if (i==0) [c goShows:nil];
        else if (i==1) [c goRadio:nil];
        else [c importFolderPanel:nil];
    } else if (albums) [c openAlbum:[[items objectAtIndex:i] album]];
    else if (artists) [c openArtist:[[items objectAtIndex:i] artist]];
    else if (c->activeSection<LMViewAllSongs) [c openSelection:self];
    else [c playTrack:[items objectAtIndex:i] inContext:c->tracks];
    return YES;
}
- (BOOL)hasStarForTrack:(LMTrack *)t {
    return ([t isStation] || [t isProgram] || [t isShow]) && ![[t source] objectForKey:@"server"];
}
- (BOOL)isStarredTrack:(LMTrack *)t {
    if ([t isProgram]) return [c->listen->following containsObject:[[t source] objectForKey:@"series"]?:@""];
    if ([t isStation]) return [c->listen->favorites containsObject:[t path]?:@""];
    if ([t isShow]) return [c->listen->subscriptions containsObject:[t path]?:@""];
    return NO;
}
- (NSRect)starRectForRow:(NSUInteger)i {
    if (side || home || albums || artists || welcome || c->openBook || i>=[items count]) return NSZeroRect;
    LMTrack *t = [items objectAtIndex:i];
    if (![t isKindOfClass:[LMTrack class]] || ![self hasStarForTrack:t]) return NSZeroRect;
    NSRect r = [self rectForRow:i];
    CGFloat s = c->scale;
    if (NSWidth(r)-2*LMSpace3-50 <= 340*s) return NSZeroRect;
    return NSMakeRect(NSMaxX(r)-LMSpace3-30*s, round(NSMidY(r)-15*s), 30*s, 30*s);
}
- (NSString *)actionTitleForRow:(NSUInteger)i {
    if (side || home || albums || artists || welcome || c->openBook || i>=[items count]) return nil;
    LMTrack *t = [items objectAtIndex:i];
    if (![t isKindOfClass:[LMTrack class]] || ![t source]) return nil;
    NSString *kind = [[t source] objectForKey:@"kind"];
    if ([kind isEqual:@"portal"]) return @"Connect…";
    if ([self current:i]) return @"Playing";
    BOOL active = (i == lmHoverRow) || [[rowSelection indexes] containsIndex:i];
    if (!active) return nil;
    if ([t isProgram]) return [t isLiveProgram] ? @"Listen" : @"Details";
    if ([t isStation] || [t isEpisode] || [kind isEqual:@"song"]) return @"Play";
    if ([t isShow]) return @"Episodes";
    if ([kind isEqual:@"shelf"]) return @"Browse";
    if ([kind isEqual:@"volume"]) return @"Chapters";
    return nil;
}
- (NSRect)actionRectForRow:(NSUInteger)i title:(NSString *)act {
    if (![act length] || i>=[items count]) return NSZeroRect;
    NSRect r = [self rectForRow:i];
    CGFloat s = c->scale;
    if (NSWidth(r)-2*LMSpace3-50 <= 340*s) return NSZeroRect;
    LMTrack *t = [items objectAtIndex:i];
    CGFloat end = [self hasStarForTrack:t] ? (NSMaxX(r)-LMSpace3-36*s) : (NSMaxX(r)-LMSpace3);
    CGFloat w = ([act isEqual:@"Connect…"] || [act isEqual:@"Playing"] ? 90 : 78) * s;
    CGFloat h = 26 * s;
    return NSMakeRect(end-w, round(NSMidY(r)-h/2), w, h);
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    for (NSUInteger i=0;i<grid.count;i++) {
        NSRect r = [self rectForRow:i];
        if (!NSPointInRect(p,r)) continue;
        [self lumenAccessibilityFocusAtIndex:i];
        NSRect star = [self starRectForRow:i];
        if (!NSIsEmptyRect(star) && NSPointInRect(p,star)) {
            [self selectRow:i];
            [c toggleRowSaved:[items objectAtIndex:i]];
            return;
        }
        NSString *act = [self actionTitleForRow:i];
        NSRect pill = [self actionRectForRow:i title:act];
        if (!NSIsEmptyRect(pill) && NSPointInRect(p,pill)) {
            if ([self current:i]) { [self selectRow:i]; [c togglePlayPause:self]; }
            else [self activateRow:i];
            return;
        }
        if (side || [event clickCount]==2) [self activateRow:i];
        else [self selectRow:i];
        return;
    }
}
- (void)keyDown:(NSEvent *)event {
    if ([self findByTyping:event]) return;
    NSString *chars = [event charactersIgnoringModifiers];
    unichar k = [chars length] ? [chars characterAtIndex:0] : 0;
    if (k==' ' && !side && !albums && !artists) {
        if (![event isARepeat]) [c togglePlayPause:self];
        return;
    }
    if (!side && c->viewingMarks && (k==NSDeleteCharacter || k==NSDeleteFunctionKey)) {
        [c deleteBookmark:self]; return;
    }
    if (!side && c->activeSection==LMViewQueue) {
        if (k==NSDeleteCharacter || k==NSDeleteFunctionKey) { [c removeEntry:self]; return; }
        if ([event modifierFlags]&NSAlternateKeyMask) {
            if (k==NSUpArrowFunctionKey) { [c moveUp:self]; return; }
            if (k==NSDownArrowFunctionKey) { [c moveDown:self]; return; }
        }
    }
    if ((albums || home) && k>=NSUpArrowFunctionKey && k<=NSRightArrowFunctionKey) {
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
        label(@"Browse",NSMakeRect(20,4,180,32),body,YES,p.mutedStrong);
        label(@"Music",NSMakeRect(20,grid.origin.y+LMViewAllSongs*grid.stride.height+4,180,32),body,YES,p.mutedStrong);
        if ([items count]>LMViewPlaylist) label(@"Playlists",NSMakeRect(20,grid.origin.y+LMViewPlaylist*grid.stride.height+LMSpace9+4,180,32),body,YES,p.mutedStrong);
    } else if (![items count]) {
        if (c->worker) {
            NSRect vr = [self visibleRect];
            label(c->taskTitle ?: @"Loading…",
                NSMakeRect(NSMinX(vr)+LMSpace4, round(NSMidY(vr)+LMSizeLoadingContainer/2+6), MAX(0,NSWidth(vr)-2*LMSpace4), 26*s),
                body, NO, p.mutedStrong);
        } else {
            NSString *detail=nil, *title=[c emptyTitle:&detail];
            NSRect vr=NSInsetRect([self visibleRect],LMSpace4,0);
            NSMutableParagraphStyle *middle=[[[NSMutableParagraphStyle alloc] init] autorelease];
            [middle setAlignment:NSCenterTextAlignment];
            NSDictionary *words=[NSDictionary dictionaryWithObjectsAndKeys:LMFont(body,NO),NSFontAttributeName,
                LMRawColor(p.mutedStrong),NSForegroundColorAttributeName,middle,NSParagraphStyleAttributeName,nil];
            CGFloat wide=MIN(NSWidth(vr),420*s), y=round(NSMinY(vr)+MAX(LMSpace4,NSHeight(vr)*.36));
            drawCenteredText(title,NSMakeRect(NSMinX(vr),y,NSWidth(vr),28*s),LMTypeHeadingSize*s,YES,p.ink);
            [detail drawInRect:NSMakeRect(round(NSMidX(vr)-wide/2),y+32*s,wide,66*s) withAttributes:words];
        }
    }
    if (side && [c->engine currentTrack]) {
        CGFloat width=MIN(192,NSWidth([self bounds])-2*LMSpace4);
        CGFloat y=NSMaxY([self bounds])-width-LMSpace4;
        if (y>grid.origin.y+grid.count*grid.stride.height+LMSpace10+LMSpace9) {
            NSRect cover=NSMakeRect(round((NSWidth([self bounds])-width)/2),y,width,width);
            sleeve(cover,[c->engine currentTrack],LMRadiusWindow);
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
            MusicGlyph glyphs[]={MGHome,MGPodcast,MGRadio,MGDownload,MGBook,MGServices,MGNote,MGAlbums,MGArtist,MGQueue,MGPlaylist};
            drawGlyph(glyphs[MIN(i,LMViewPlaylist)],NSMakeRect(x,y-10,20,20),ink);
            label(item,NSMakeRect(x+28,r.origin.y,right-x-28,r.size.height),body,selected,ink);
        } else if (c->openBook) {
            double start=[[item objectForKey:@"start"] doubleValue];
            if ([self current:i]) drawGlyph(MGPlay,NSMakeRect(x,y-10,20,20),p.accentText);
            else if (c->viewingMarks) drawGlyph(MGBook,NSMakeRect(x,y-10,20,20),ink);
            else label([NSString stringWithFormat:@"%lu",(unsigned long)[[[c->openBook source] objectForKey:@"chapters"] indexOfObject:item]+1],
                NSMakeRect(x,y-12*s,40*s,24*s),small,YES,p.mutedStrong);
            x+=44*s;
            if (!c->viewingMarks && right-x>400*s) {
                label(LMFormatDuration([[item objectForKey:@"end"] doubleValue]-start),
                    NSMakeRect(right-72*s,y-12*s,72*s,24*s),small,NO,p.mutedStrong);
                right-=92*s;
            }
            label(LMPlaybackClock(start),NSMakeRect(x,y-12*s,76*s,24*s),small,YES,p.accentText);
            label([item objectForKey:@"title"],NSMakeRect(x+80*s,y-14*s,right-x-80*s,28*s),body,YES,ink);
        } else if (home) {
            CGFloat h=MIN(158,NSWidth(r)*.52), top=NSMinY(r)+8;
            NSRect art=NSMakeRect(x-4,top,right-x+8,h);
            if (welcome) {
                drawAlbumArtwork(art,i==0?@"Northern Lights":i==1?@"Analog Transit":@"Field Recordings",LMRadiusControl);
                NSString *hint[]={@"Find a show to follow",@"Listen to live stations",@"Add music from this computer"};
                label(item,NSMakeRect(x,top+h+8,right-x,22*s),body,YES,ink);
                label(hint[i],NSMakeRect(x,top+h+8+23*s,right-x,22*s),small,NO,p.mutedStrong);
                continue;
            }
            sleeve(art,item,LMRadiusControl);
            top+=h+4;
            NSString *detail=[self current:i]?@"Now playing":[c->listen detail:item];
            label(detail,NSMakeRect(x,top,right-x,20*s),small,YES,p.accentText);
            label([item title],NSMakeRect(x,top+20*s,right-x,23*s),body,YES,ink);
            label([item artist],NSMakeRect(x,top+43*s,right-x,20*s),small,NO,p.mutedStrong);
        } else if (c->activeSection==LMViewBooks) {
            sleeve(NSMakeRect(x,y-39*s,58*s,78*s),item,LMRadiusSelection);
            x+=76*s;
            label([item title],NSMakeRect(x,y-40*s,right-x,24*s),body,YES,ink);
            label([item byline],NSMakeRect(x,y-16*s,right-x,22*s),small,NO,p.mutedStrong);
            NSString *progress=[c->listen detail:item];
            CGFloat width=MIN(220*s,right-x-160*s);
            if (width>48*s) {
                double time=[c bookTime:item];
                if ([progress isEqual:@"Finished"]) time=[item duration];
                NSRect line=NSMakeRect(x,y+22*s,width,4*s);
                [LMColorBorder() set]; NSRectFill(line);
                line.size.width*=MIN(1,time/MAX(1,[item duration]));
                [LMRawColor(p.accentText) set]; NSRectFill(line);
                x+=width+12*s;
            }
            label(progress,NSMakeRect(x,y+12*s,right-x,24*s),small,YES,p.accentText);
        } else if (!albums && !artists && [item source]) {
            NSString *detail=[self current:i]?@"Playing":[c->listen detail:item];
            sleeve(NSMakeRect(x,y-19,38,38),item,LMRadiusSelection);
            x+=50;
            BOOL wide=right-x>340*s;
            if (wide) {
                NSRect star=[self starRectForRow:i];
                if (!NSIsEmptyRect(star)) {
                    CGFloat st=18*s;
                    NSRect glyph=NSMakeRect(round(NSMidX(star)-st/2),round(NSMidY(star)-st/2),st,st);
                    LMDrawStar(glyph,[self isStarredTrack:item],p,p.canvas);
                    right=NSMinX(star)-8*s;
                }
                NSString *act=[self actionTitleForRow:i];
                NSRect pill=[self actionRectForRow:i title:act];
                if (!NSIsEmptyRect(pill)) {
                    BOOL livePill=[act isEqual:@"Playing"];
                    BOOL primaryPill=[act isEqual:@"Connect…"] || [act isEqual:@"Play"] || [act isEqual:@"Listen"];
                    NSBezierPath *bp=[NSBezierPath bezierPathWithRoundedRect:pill xRadius:LMRadiusControl yRadius:LMRadiusControl];
                    [LMRawColor(livePill?p.accentSoft:p.controlBg) setFill]; [bp fill];
                    [LMRawColor((livePill || selected)?p.accentBorder:p.outline) setStroke];
                    [bp setLineWidth:LMStrokeRule]; [bp stroke];
                    drawCenteredText(act,pill,small,YES,(livePill || primaryPill)?p.accentText:p.ink);
                    right=NSMinX(pill)-10*s;
                }
                if ([item isProgram]) {
                    BOOL liveProg=[item isLiveProgram];
                    NSString *when=programTimeText(item);
                    CGFloat tw=146*s;
                    if (right-x>tw+120*s) {
                        label(when,NSMakeRect(right-tw,y-12*s,tw,24*s),small,liveProg,liveProg?p.accentText:p.mutedStrong);
                        right-=tw+8*s;
                    }
                } else if ([item isEpisode] || [[[item source] objectForKey:@"kind"] isEqual:@"song"]) {
                    NSString *meta=[c->listen detail:item];
                    CGFloat mw=142*s;
                    if (right-x>mw+120*s) {
                        label(meta,NSMakeRect(right-mw,y-12*s,mw,24*s),small,NO,p.mutedStrong);
                        right-=mw+8*s;
                    }
                } else if ([item isShow] && [self isStarredTrack:item] && NSIsEmptyRect(pill)) {
                    CGFloat sw=84*s;
                    if (right-x>sw+120*s) {
                        label(@"Subscribed",NSMakeRect(right-sw,y-12*s,sw,24*s),small,NO,p.mutedStrong);
                        right-=sw+8*s;
                    }
                }
            } else if (![[[item source] objectForKey:@"kind"] isEqual:@"portal"]) {
                if ([item isProgram]) detail=[NSString stringWithFormat:@"%@ · %@",programTimeText(item),[item artist]];
                else if ([item isStation]) detail=[[item artist] length]?[item artist]:detail;
                else detail=[NSString stringWithFormat:@"%@ · %@",detail,[item artist]];
            }
            NSString *sub = wide ? ([item isStation] && ![[item artist] length] ? @"Live radio stream" : [item artist]) : detail;
            label([item title],NSMakeRect(x,y-21*s,MAX(0,right-x),22*s),body,YES,ink);
            label(sub,NSMakeRect(x,y+s,MAX(0,right-x),20*s),small,NO,p.mutedStrong);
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
            CGFloat mark=[t isFavorite]?22*s:0;
            if (mark) LMDrawStar(NSMakeRect(x,y-18*s,16*s,16*s),YES,p,p.canvas);
            label([t title],NSMakeRect(x+mark,y-21*s,end-x-mark-8,22*s),body,YES,ink);
            label([t artist],NSMakeRect(x,y+s,end-x-8,20*s),small,NO,p.mutedStrong);
        }
    }
}
@end

@interface PlayerBar : NSView {
@public
    LMMusicController *c;
    LMTransportButton *play, *prev, *next;
    LMBarButton *shuffle, *repeat, *mute, *show, *transcript, *castButton;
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
    transcript=button(self,c,@selector(toggleTranscript:),@"Transcript");
    castButton=button(self,c,@selector(showCastMenu:),@"");
    [castButton setIcon:LMIconCast];
    [castButton setToolTip:@"Cast Audio to Device\u2026"];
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
    if ([c seekTo:[time doubleValue]]) [c showToast:[time accessibilityValue]];
}
- (void)refresh {
    BOOL playing=[c->engine isPlaying];
    [prev setSymbol:LMTransportPrevious name:@"Previous track (Ctrl+[)"];
    [next setSymbol:LMTransportNext name:@"Next track (Ctrl+])"];
    [play setSymbol:playing?LMTransportPause:LMTransportPlay name:playing?@"Pause (Ctrl+P)":@"Resume (Ctrl+P)"];
    [prev setEnabled:[c->playbackQueue count]>0]; [next setEnabled:[c canNext]];
    [play setEnabled:[c allowed:@selector(togglePlayPause:)]];
    LMPalette p = LMPaletteCurrent();
    [shuffle configure:@"Shuffle" label:c->shuffleEnabled?@"Shuffle on":@"Shuffle" selected:c->shuffleEnabled palette:p];
    NSString *mode=c->repeatMode==LMRepeatOne?@"Repeat 1":c->repeatMode==LMRepeatAll?@"Repeat all":@"Repeat";
    [repeat configure:mode label:mode selected:c->repeatMode!=LMRepeatOff palette:p];
    LMTrack *track=[c->engine currentTrack];
    BOOL remote=[track isSpoken] || [track isStation];
    [shuffle setAction:remote?@selector(changeSpeed:):@selector(toggleShuffle:)];
    [shuffle setEnabled:![track isStation]];
    [repeat setAction:remote?@selector(sleepTimer:):@selector(cycleRepeatMode:)];
    [prev setAction:[track isEpisode]?@selector(skipBack:):@selector(previousTrack:)];
    [next setAction:[track isEpisode]?@selector(skipAhead:):@selector(nextTrack:)];
    if (remote) {
        NSString *rate=[track isStation]?@"Live":[NSString stringWithFormat:@"%g×",[track isBook]?c->listen->bookSpeed:c->listen->speed];
        [shuffle configure:[track isStation]?@"Live radio":[([track isBook]?@"Book speed ":@"Podcast speed ") stringByAppendingString:rate] label:rate selected:NO palette:p];
        BOOL sleeping=[c->engine hasPauseBoundary] || c->sleepUntil;
        [repeat configure:[c->engine hasPauseBoundary]?@"Cancel sleep at chapter end":@"Sleep timer"
            label:sleeping?@"Cancel":@"Sleep 30m" selected:sleeping palette:p];
        [prev setEnabled:[track isEpisode]]; [next setEnabled:[track isEpisode]];
        if ([track isBook]) {
            [prev setSymbol:LMTransportPrevious name:@"Previous chapter (Ctrl+[)"];
            [next setSymbol:LMTransportNext name:@"Next chapter (Ctrl+])"];
            [prev setEnabled:YES]; [next setEnabled:[c canNext]];
        } else if ([track isEpisode]) {
            [prev setSymbol:LMTransportPrevious name:@"Back 15 seconds"];
            [next setSymbol:LMTransportNext name:@"Forward 30 seconds"];
        }
    }
    [time setHidden:[track isStation] || ([track isEpisode] && ![track duration])];
    [c configureTranscriptButton:transcript label:@"Transcript"];
    BOOL casting=[c isCastingActive];
    NSString *castTip=casting
        ? [NSString stringWithFormat:@"Casting to %@", c->castTargetName ?: @"Device"]
        : @"Cast Audio to Device\u2026";
    [castButton setToolTip:castTip];
    [castButton setEnabled:(LMCastRuntimeDir()!=nil) || casting];
    [castButton configure:castTip label:@"" selected:casting palette:p];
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
    narrow=narrowBar(w); small=w<600;
    CGFloat y=narrow?48:4, left=narrow?12:round(w*.27), right=w-left;
    place(play,NSMakeRect(mid-22,y,44,44));
    place(prev,NSMakeRect(mid-62,y+6,32,32)); place(next,NSMakeRect(mid+30,y+6,32,32));
    place(shuffle,NSMakeRect(mid-156,y+6,86,32)); place(repeat,NSMakeRect(mid+70,y+6,86,32));
    [time setFrame:NSMakeRect(left+60,y+44,right-left-120,32)];
    place(mute,small?NSZeroRect:NSMakeRect(w-242,12,72,32));
    place(volume,small?NSZeroRect:NSMakeRect(w-162,12,88,32));
    place(percent,small?NSZeroRect:NSMakeRect(w-66,12,46,32));
    BOOL mini=[self window]==c->mini && c->mini;
    place(show,mini?NSMakeRect(w-90,8,80,32):NSZeroRect);
    place(transcript,mini?NSZeroRect:small?NSMakeRect(w-96,8,88,32):NSMakeRect(mid+164,y+6,88,32));
    place(castButton,mini?NSZeroRect:small?NSMakeRect(w-138,8,36,32):NSMakeRect(w-286,12,36,32));
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    [LMRawColor(p.controlBg) set]; NSRectFill(dirty);
    [LMColorBorder() set]; NSRectFill(NSMakeRect(0,0,NSWidth([self bounds]),1));
    LMTrack *t=[c->engine currentTrack];
    CGFloat w=NSWidth([self bounds]), a=narrow?32:56, y=narrow?8:16;
    if (t) sleeve(NSMakeRect(16,y,a,a),t,LMRadiusControl);
    CGFloat x=16+a+12, end=narrow?w-(small?100:256):NSMinX([time frame])-72;
    label([t title]?:@"Listen",NSMakeRect(x,y,end-x,narrow?18:24),LMTypeLabelSize,YES,p.ink);
    NSString *chapter=[[t chapterAt:[c->engine positionSeconds]] objectForKey:@"title"];
    label(chapter?:[c->engine liveTitle]?:[t artist]?:@"Select something to play",NSMakeRect(x,y+(narrow?18:24),end-x,18),LMTypeCaptionSize,NO,p.mutedStrong);
    NSRect r=[time frame];
    if ([time isHidden]) label([t isStation]?([c->engine isPlaying]?@"Live radio":@"Live radio · Play to reconnect"):LMPlaybackClock([c->engine positionSeconds]),
        r,12,NO,p.mutedStrong);
    else {
    label(LMPlaybackClock([time doubleValue]),NSMakeRect(NSMinX(r)-54,r.origin.y,52,32),12,NO,p.mutedStrong);
    label(LMPlaybackClock([time maxValue]),NSMakeRect(NSMaxX(r)+8,r.origin.y,52,32),12,NO,p.mutedStrong);
    }
    if (!small) label(@"%",NSMakeRect(w-18,12,18,32),12,NO,p.mutedStrong);
    if (!narrow) {
        label(c->error?@"Paused":[c->engine activeDriverName],NSMakeRect(w-232,48,142,24),12,NO,p.mutedStrong);
        if ([c->engine isPlaying] && !LMReducedMotion() && [[self window] isKeyWindow]) {
            // A single peak meter follows the actual scaled PCM.
            LMSpringTargetSpec(&level,MIN(1,[c->engine peakLevel]*2.5),LMMotionNow(),LMSpringSpatialFast,NO);
            for (int i=0;i<12;i++) {
                [LMRawColor(i<level.value*12?p.accentFill:p.track) set];
                [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(w-80+i*5,56,3,8) xRadius:1.5 yRadius:1.5] fill];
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
        CGFloat x=r.origin.x+LMPageInset(r.size.width)+([c->back isHidden]?0:74+LMSpace3);
        CGFloat y=r.origin.y-104;
        label(c->sectionName,NSMakeRect(x,y,NSMaxX(r)-x-16,36),LMTypeTitleSize,YES,p.ink);
        double total=0;
        for (LMTrack *t in c->tracks) total+=[t duration];
        NSString *count=[NSString stringWithFormat:@"%lu %@  ·  %@",(unsigned long)[c->tracks count],
            [c->tracks count]==1?@"song":@"songs",LMFormatDuration(total)];
        if (c->activeSection<LMViewAllSongs) count=[c sourceSummary];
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
            if (mods&NSShiftKeyMask) [c redoChange:self]; else [c undoChange:self];
            return;
        }
        if (k==NSLeftArrowFunctionKey && (mods&NSAlternateKeyMask) &&
            c->guideOpen &&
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

static BOOL isFolder(NSString *file) {
    BOOL folder=NO;
    return [file length] && [[NSFileManager defaultManager] fileExistsAtPath:file isDirectory:&folder] && folder;
}
static BOOL isBookPath(NSString *file) {
    NSString *ext=[[file pathExtension] lowercaseString];
    return [ext isEqual:@"m4b"] || [ext isEqual:@"m4a"] || isFolder(file);
}

@interface LMMusicController (FilePlayback)
- (BOOL)loadIndex:(NSInteger)i context:(NSArray *)context play:(BOOL)play external:(BOOL)external;
- (void)showFilePlayer;
- (void)readFolders:(NSArray *)folders then:(SEL)then;
- (void)favoritesArrived;
@end

#import "../kit/LumenProgress.inc"
#import "LMTranscriptView.inc"
#import "LMFilePlayer.inc"
#import "LMTranscription.inc"
#import "LMOnline.inc"
#import "LMBooks.inc"
#import "LMServices.inc"

static NSString *LMDecodeLocalPath(NSString *entry) {
    if (![entry isKindOfClass:[NSString class]] || ![entry length]) return nil;
    if ([entry rangeOfString:@"file://" options:NSCaseInsensitiveSearch | NSAnchoredSearch].location != NSNotFound) {
        NSURL *url = [NSURL URLWithString:entry];
        if ([url isFileURL]) {
            NSString *host = [url host];
            if ([host length] && [host caseInsensitiveCompare:@"localhost"] != NSOrderedSame) return nil;
            NSString *path = [url path];
            return [path isAbsolutePath] ? path : nil;
        }
        NSString *rest = [entry substringFromIndex:7];
        if ([rest rangeOfString:@"localhost/" options:NSCaseInsensitiveSearch | NSAnchoredSearch].location != NSNotFound) {
            rest = [rest substringFromIndex:9];
        } else if (![rest hasPrefix:@"/"]) {
            return nil;
        }
        NSString *decoded = [rest stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
        return [decoded isAbsolutePath] ? decoded : nil;
    }
    if ([entry rangeOfString:@"://"].location != NSNotFound) return nil;
    if (![entry isAbsolutePath]) {
        NSString *caller = [[[NSProcessInfo processInfo] environment] objectForKey:@"LUMEN_CALLER_PWD"];
        NSString *base = [caller isAbsolutePath] ? caller : [[NSFileManager defaultManager] currentDirectoryPath];
        return [[base stringByAppendingPathComponent:entry] stringByStandardizingPath];
    }
    return entry;
}

@interface LMSuspendedQueue : NSObject {
@public
    NSArray *tracks, *ids, *history, *future;
    NSString *outputError;
    NSInteger index;
    double position, bookResumeTime;
    BOOL shuffle;
    LMRepeatMode repeat;
}
- (id)initWithOwner:(LMMusicController *)owner;
@end

@implementation LMSuspendedQueue
- (id)initWithOwner:(LMMusicController *)owner {
    if (!(self=[super init])) return nil;
    tracks=[owner->playbackQueue copy]; ids=[owner->queueIDs copy];
    history=[owner->history copy]; future=[owner->future copy];
    index=owner->queueIndex;
    position=[owner->engine currentTrack]?[owner->engine positionSeconds]:owner->pendingPosition;
    bookResumeTime=owner->resumeTime;
    outputError=[owner->error copy];
    shuffle=owner->shuffleEnabled; repeat=owner->repeatMode;
    return self;
}
- (void)dealloc {
    [tracks release]; [ids release]; [history release]; [future release]; [outputError release];
    [super dealloc];
}
@end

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
    listen=[[LMListening alloc] initWithDirectory:dataDir];
    engine = [[LMAudioEngine alloc] init];
    [engine setDelegate:self];
    playbackQueue = [[NSMutableArray alloc] init];
    addedFiles=[NSMutableArray new]; awayFavorites=[NSMutableArray new]; awayPlaylists=[NSMutableArray new];
    queueIndex = -1; requestedSeek = -1; pickedAt = NSNotFound;
    searchQuery = [@"" copy];
    queueIDs=[NSMutableArray new]; history=[NSMutableArray new]; future=[NSMutableArray new];
    detailBack=[NSMutableArray new]; detailForward=[NSMutableArray new];
    radioBuckets=[NSMutableDictionary new]; showBuckets=[NSMutableDictionary new];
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
    [self finishSource];
    // The worker removes its private audio when it is told to stop.
    [transcriber abandon:YES]; [transcriber release]; transcriber=nil;
    [stager abandon:NO]; [stager release]; stager=nil;
    [transcribing finish]; transcribing=nil;
    [filePlayer clearArtwork];
    if (castTargetId) {
        [LMSend cast:LMCastStopCommand() target:nil then:NULL];
        [castTargetId release]; castTargetId=nil;
        [castTargetName release]; castTargetName=nil;
        castPaused=NO;
    }
    [engine shutdown]; [activity finish]; activity=nil;
}
- (void)dealloc {
    [self shutdown];
    [serverWindow setDelegate:nil]; [serverWindow release]; [serverType release]; [serverAccount removeAllObjects];
    [serverAccount release]; [serverRows release]; [serverShelf release]; [serverKey release]; [serverTerm release];
    [openBook release]; [bookmarkTarget release]; [lastChapter release];
    [programs release]; [notesID release]; [listen release]; [transferWindow release]; [notesWindow release]; [sleepUntil release]; [sourceError release]; [taskPlace release]; [unreached release];
    [radioBuckets release]; [showBuckets release]; [radioSearchTerm release]; [showSearchTerm release]; [taskBucket release];
    [radioModeSegments release]; [radioScopeSegments release]; [guideScopeSegments release]; [showScopeSegments release];
    [library release]; [engine release]; [playbackQueue release]; [queueIDs release];
    [suspendedQueue release]; [addedFiles release]; [awayFavorites release]; [awayPlaylists release];
    [history release]; [future release]; [checkpoint release]; [activePlaylist release];
    [forwardGroupKey release];
    [detailBack release]; [detailForward release];
    [selectedAlbumFilter release]; [selectedArtistFilter release]; [searchQuery release];
    [editing release]; [tagRevision release]; [statusToast release]; [sectionName release]; [returnKey release]; [searchKey release]; [error release];
    [transcript release]; [phrases release]; [transcriptNote release]; [stagerReport release]; [drawer release];
    [castTargetId release]; [castTargetName release];
    [tracks release]; [visibleIDs release]; [bar release];
    [window setDelegate:nil]; [mini setDelegate:nil]; [fileWindow setDelegate:nil];
    [fileWindow release]; [mini release]; [window release]; [super dealloc];
}
- (void)startApplicationWithFiles:(NSArray *)files {
    restoring=YES;
    NSRect frame=NSMakeRect(0,0,1120,808);
    window=[[MusicWindow alloc] initWithContentRect:frame styleMask:NSTitledWindowMask|NSClosableWindowMask|
        NSMiniaturizableWindowMask|NSResizableWindowMask backing:NSBackingStoreBuffered defer:NO];
    [window setTitle:@"Listen"]; [window setReleasedWhenClosed:NO];
    [window setAcceptsMouseMovedEvents:YES];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin,540)];
    surface=[[[MusicSurface alloc] initWithFrame:frame] autorelease];
    ((MusicSurface *)surface)->c=self;
    [window setContentView:surface];
    sidebarView=[[[MusicList alloc] initWithFrame:NSZeroRect] autorelease];
    sidebarView->c=self; sidebarView->side=YES;
    [sidebarView setTracksHoveredRow:YES];
    stageView=[[[MusicList alloc] initWithFrame:NSZeroRect] autorelease]; stageView->c=self;
    [stageView setTracksHoveredRow:YES];
    sideScroll=pane(surface,sidebarView); stageScroll=pane(surface,stageView);
    searchField=input(surface,@"Search music",self);
    [searchField setSearchMode:YES];
    [searchField setTarget:self]; [searchField setAction:@selector(searchSubmitted:)];
    browse=button(surface,self,@selector(toggleSidebar:),@"Toggle Sidebar");
    tags=button(surface,self,@selector(toggleInspector:),@"Tags");
    newButton=button(surface,self,@selector(showNewPlaylistPrompt:),@"New Playlist");
    addFolder=button(surface,self,@selector(importFolderPanel:),@"Add Folder");
    back=button(surface,self,@selector(clearDrilldown),@"Back");
    [back setIcon:LMIconBack];
    radioModeSegments=[[MusicSegments alloc] initWithFrame:NSMakeRect(0,0,248,32)
        labels:[NSArray arrayWithObjects:@"Stations",@"Program Guide",nil] target:self action:@selector(changeRadioMode:)];
    [surface addSubview:radioModeSegments];
    radioScopeSegments=[[MusicSegments alloc] initWithFrame:NSMakeRect(0,0,272,32)
        labels:[NSArray arrayWithObjects:@"Saved",@"Popular",@"AM",@"FM",nil] target:self action:@selector(changeRadioScope:)];
    ((MusicSegments *)radioScopeSegments)->allowReselect=YES;
    [surface addSubview:radioScopeSegments];
    guideScopeSegments=[[MusicSegments alloc] initWithFrame:NSMakeRect(0,0,252,32)
        labels:[NSArray arrayWithObjects:@"All",@"On Now",@"Following",nil] target:self action:@selector(changeGuideScope:)];
    [surface addSubview:guideScopeSegments];
    showScopeSegments=[[MusicSegments alloc] initWithFrame:NSMakeRect(0,0,384,32)
        labels:[NSArray arrayWithObjects:@"Subscribed",@"Science",@"History",@"Comedy",nil] target:self action:@selector(changeShowScope:)];
    ((MusicSegments *)showScopeSegments)->allowReselect=YES;
    [surface addSubview:showScopeSegments];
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
    cancelJob=button(surface,self,@selector(cancelSource:),@"Cancel");
    status=[[[MusicStatus alloc] initWithFrame:NSZeroRect] autorelease];
    [status setEditable:NO]; [status setSelectable:NO]; [status setBezeled:NO]; [status setDrawsBackground:NO];
    [status setFont:LMFont(LMTypeLabelSize,NO)]; [surface addSubview:status];
    stageProgress=[[[LMLoadingIndicator alloc] initWithFrame:NSMakeRect(0,0,LMSizeLoading,LMSizeLoading)] autorelease];
    [stageProgress setActive:NO]; [surface addSubview:stageProgress];
    centerLoader=[[[LMLoadingIndicator alloc] initWithFrame:NSMakeRect(0,0,LMSizeLoadingContainer,LMSizeLoadingContainer)] autorelease];
    [centerLoader setContained:YES]; [centerLoader setActive:NO]; [surface addSubview:centerLoader];
    bar=[[PlayerBar alloc] initWithOwner:self]; [surface addSubview:bar];
    if (LMHeaderClass()) [LMHeaderClass() attachTo:surface title:@"Listen"];
    [window setDelegate:self];
    [self loadStartupLibrary];
    restoring=NO;
    [self reloadUI];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appearance:)
        name:LMAppearanceDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(appearance:)
        name:GSThemeDidActivateNotification object:nil];
    [window center];
    [[LMLifetime shared] handleTerminationOnMainThread];
    bus=startSession(self);
    uiTimer=[[NSTimer scheduledTimerWithTimeInterval:.08 target:self selector:@selector(tick:) userInfo:nil repeats:YES] retain];
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSArray *args = [[NSProcessInfo processInfo] arguments];
    NSMutableArray *urls=[NSMutableArray array];
    BOOL literal = NO;
    for (NSUInteger i = 1; i < [args count]; i++) {
        NSString *arg = [args objectAtIndex:i];
        if (!literal && [arg isEqual:@"--"]) { literal = YES; continue; }
        if (!literal && [arg isEqual:@"-SeekSeconds"] && i + 1 < [args count]) {
            NSScanner *scan=[NSScanner scannerWithString:[args objectAtIndex:++i]];
            double seconds=-1;
            if ([scan scanDouble:&seconds] && [scan isAtEnd] && isfinite(seconds) && seconds>=0) requestedSeek=seconds;
            continue;
        }
        if (!literal && [arg hasPrefix:@"-"]) {
            if (([arg hasPrefix:@"-GS"] || [arg hasPrefix:@"-NS"] || [arg hasPrefix:@"-Lumen"] ||
                 [arg isEqual:@"-LibraryPath"] || [arg isEqual:@"-StartView"]) &&
                i + 1 < [args count]) i++;
            continue;
        }
        [urls addObject:arg];
    }
    NSArray *requestedFiles=[urls count]?urls:files;
    if ([requestedFiles count]==1 && requestedSeek>=0 &&
        !isFolder(LMDecodeLocalPath([requestedFiles lastObject]))) {
        NSDictionary *result=[self seekFile:LMDecodeLocalPath([requestedFiles lastObject]) to:requestedSeek play:YES];
        if (![[result objectForKey:@"ok"] boolValue]) { requestedSeek=-1; [self showToast:[result objectForKey:@"error"]]; }
    } else if ([requestedFiles count]) [self openURLs:requestedFiles at:requestedSeek];
    else if (![[defaults stringForKey:@"GSFilePath"] length]) [self applyRequestedSeek];
    if (!presentingFilePlayer && ![window isVisible]) [self showLibrary:nil];
    [NSApp activateIgnoringOtherApps:YES];
    if (!worker) [self startSources];
    NSLog(@"LumenListen: ready tracks=%lu playlists=%lu",(unsigned long)[[library allTracks] count],
          (unsigned long)[[library playlists] count]);
}
- (void)appearance:(id)note {
    if (notesText) {
        LMPalette p = LMPaletteCurrent();
        [notesText setBackgroundColor:LMRawColor(p.controlBg)];
        [notesText setTextColor:LMRawColor(p.ink)];
        LMConfigureTextViewLinks(notesText, p);
    }
    [self layoutViews]; [bar refresh];
    if (presentingFilePlayer && [fileWindow isVisible]) [filePlayer refresh];
    [self refreshTranscript];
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
// Follow what plays and what a job answers closely. Otherwise only the guide and the sleep timer wait for the clock.
- (void)setPace {
    BOOL busy=worker || [engine isPlaying] || (transcriptOpen && [engine state]!=LMPlaybackStopped);
    NSTimeInterval pace=busy ? .08 : 1;
    if (!uiTimer || [uiTimer timeInterval]==pace) return;
    [uiTimer invalidate]; [uiTimer release];
    uiTimer=[[NSTimer scheduledTimerWithTimeInterval:pace target:self selector:@selector(tick:) userInfo:nil repeats:YES] retain];
}
- (void)tick:(id)sender {
    [self setPace];
    pumpSession();
    [self pollSource];
    [self followTranscript];
    if (guideOpen && [[NSDate date] timeIntervalSince1970]>=nextGuideChange) [self reloadUI];
    if ([engine pollLiveTitle]) { [self updateStatus]; publishSession(bus,self); }
    if (sleepUntil && [sleepUntil timeIntervalSinceNow]<=0) {
        [sleepUntil release]; sleepUntil=nil;
        if ([engine isPlaying]) [engine pause];
        [bar refresh]; [self showToast:@"Sleep timer finished"];
    }
    if ([engine isPlaying] && [[engine currentTrack] source] && [engine framesRendered] &&
        [[engine activeDriverName] length] && ![[listen->recent firstObject] isEqual:[[engine currentTrack] path]]) {
        [listen played:[engine currentTrack]];
        [self checkpointSoon];
    }
    LMTrack *current=[engine currentTrack];
    if ([current isBook]) {
        NSString *chapter=[[current chapterAt:[engine positionSeconds]] objectForKey:@"id"];
        if (![chapter isEqual:lastChapter]) {
            [lastChapter release]; lastChapter=[chapter copy];
            [self updatePlayer];
        }
    }
    if ([engine isPlaying] && [current isBook] && ![[bar window] isMiniaturized] &&
        (openBook || activeSection==LMViewBooks) && (NSInteger)[engine positionSeconds]!=displayedSecond) {
        displayedSecond=[engine positionSeconds];
        [self rememberProgress]; [surface setNeedsDisplay:YES];
        if (!openBook) [stageView setNeedsDisplay:YES];
    }
    if ([engine isPlaying] && [current isSpoken] &&
        [NSDate timeIntervalSinceReferenceDate]-lastProgress>10) {
        lastProgress=[NSDate timeIntervalSinceReferenceDate]; [self rememberProgress]; [self checkpointSoon];
        if ([current isBook]) { [stageView setNeedsDisplay:YES]; [surface setNeedsDisplay:YES]; }
    }
    if ([engine isPlaying] && [[bar window] isVisible] && ![[bar window] isMiniaturized]) {
        [bar->time displaySeconds:[engine positionSeconds] duration:[engine durationSeconds]
            identity:[NSNumber numberWithUnsignedInteger:generation]];
        [bar setNeedsDisplay:YES];
    }
    if ([engine isPlaying] && [fileWindow isVisible] && ![fileWindow isMiniaturized]) [filePlayer refreshClock];
}
- (void)updateStatus {
    if (castTargetId) {
        NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
        if (now - lastCastCheckTime >= 1.0) {
            lastCastCheckTime = now;
            NSDictionary *active = LMCastActiveSession();
            if (!active || ![[active objectForKey:@"targetId"] isEqual:castTargetId]) {
                [castTargetId release]; castTargetId=nil;
                [castTargetName release]; castTargetName=nil;
                castPaused=NO;
                [engine setMuted:castSavedMuted];
            } else {
                castPaused = [[active objectForKey:@"paused"] boolValue];
            }
        }
    }
    NSString *text=taskTitle?:error?:sourceError?:statusToast;
    if (![text length] && castTargetName)
        text=[NSString stringWithFormat:@"Casting to %@",castTargetName];
    if (![text length] && dirtyTags) text=[NSString stringWithFormat:@"Editing tags for %@",[editing title]];
    if (![text length] && [engine isPlaying] && [engine liveTitle])
        text=[NSString stringWithFormat:@"%@ · %@",[[engine currentTrack] title],[engine liveTitle]];
    if (![text length] && [engine currentTrack])
        text=[NSString stringWithFormat:@"%@ · %@",[engine isPlaying]?@"Playing":@"Paused",[[engine currentTrack] title]];
    if ([engine hasPauseBoundary] && !error && !sourceError && !taskTitle && !statusToast)
        text=[text stringByAppendingString:@" · Sleep at chapter end"];
    [status setStringValue:text?:@"Ready"];
    [status setToolTip:[status stringValue]];
    LMAccessibilityCollectionDidChange(stageView);
    [status setTextColor:LMRawColor((error||sourceError)?LMPaletteCurrent().critical:LMPaletteCurrent().mutedStrong)];
    if (presentingFilePlayer) [filePlayer refreshFeedback];
}
- (void)clearToast { [statusToast release]; statusToast=nil; [self updateStatus]; }
- (void)showToast:(NSString *)msg {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(clearToast) object:nil];
    [statusToast release]; statusToast=[msg copy]; [self updateStatus];
    [self performSelector:@selector(clearToast) withObject:nil afterDelay:LMTimeToast/1000.];
}
- (void)layoutViews {
    NSRect b=[surface bounds];
    CGFloat w=b.size.width,h=b.size.height, bottom=h-(narrowBar(w)?132:88);
    LMPalette p=LMPaletteCurrent();
    BOOL strip=w<700;
    CGFloat y=strip?LMSizeHeader+8:8;
    CGFloat trail=strip||!LMHeaderClass()?LMSpace2:LMHeaderControlsInset()+LMSpace2;
    BOOL online=activeSection<LMViewAllSongs;
    BOOL adding=newPlaylistBarVisible;
    place(tags,!adding&&!online?NSMakeRect(w-(strip?68:trail+60),y,60,32):NSZeroRect);
    [tags configure:@"Track tags (Ctrl+I)" label:@"Tags" selected:inspectorVisible palette:p];
    place(addFolder,!adding&&!online&&w>=920?NSMakeRect(w-(trail+292),y,104,32):NSZeroRect);
    place(newButton,!adding&&!online&&w>=920?NSMakeRect(w-(trail+180),y,112,32):NSZeroRect);
    CGFloat end=w-(strip?76:w>=920?trail+300:trail+68);
    if (online) end=w-(strip?8:trail);
    CGFloat start=strip?92:MAX(208+LMSizeTarget+LMSpace2,end-300);
    place(searchField,adding?NSZeroRect:NSMakeRect(start,y,end-start,32));
    CGFloat last=w-(strip?8:trail);
    CGFloat fieldX=MAX(strip?8:210,last-440);
    place(newPlaylistField,adding?NSMakeRect(fieldX,y,last-fieldX-168,32):NSZeroRect);
    place(create,adding?NSMakeRect(last-160,y,76,32):NSZeroRect);
    place(cancel,adding?NSMakeRect(last-76,y,76,32):NSZeroRect);
    CGFloat top=strip?96:LMSizeHeader;
    BOOL words=transcriptOpen && [drawer superview]==surface, side=inspectorVisible || words;
    NSRect work=NSMakeRect(0,top,w,bottom-top-32);
    NSResponder *before=[window firstResponder];
    LMColumnOptions o={.hasNavigation=YES,.page=navigation?LMNavigation:LMDetail,.rtl=LMViewIsRTL(surface),
        .navigationMin=LMLayoutNavigationMin*scale,.detailMin=LMLayoutDetailMin*scale,
        .inspector=side};
    LMLayout l=LMSidebarColumns(surface,self,@selector(layoutViews),work,o);
    // A full-page inspector owns the work area until dismissed. Never cover it
    // with the library grip, or change the preference while editing tags.
    BOOL inspectorPage=side && (l.inspectorMode!=LMInspectorDocked || h>w);
    if (inspectorPage) {
        LMSidebarSuspend(surface);
        l.inspector=work; l.detail=l.navigation=NSZeroRect;
    }
    compact=NSIsEmptyRect(l.navigation)||NSIsEmptyRect(l.detail);
    BOOL libraryOnly=!inspectorPage && NSIsEmptyRect(l.detail);
    [browse setIcon:strip ? -1 : LMIconSidebarLeading];
    [browse configure:libraryOnly ? @"Back to collection" : @"Toggle Sidebar"
        label:strip ? (libraryOnly ? @"Back" : @"Library") : @""
        selected:!NSIsEmptyRect(l.navigation) palette:p];
    place(browse,adding||inspectorPage ? NSZeroRect :
        NSMakeRect(strip?LMSpace2:208,y,strip?76:LMSizeTarget,LMSizeTarget));
    place(sideScroll,l.navigation); place(tagScroll,words?NSZeroRect:l.inspector);
    if (words) place(drawer,l.inspector);
    if (![tagScroll isHidden]) [inspectorView setFrameSize:NSMakeSize([tagScroll contentSize].width,MAX(500,[tagScroll contentSize].height))];
    NSRect r=l.detail;
    BOOL queue=activeSection==LMViewQueue;
    BOOL drill=(selectedAlbumFilter || selectedArtistFilter || listen->show || openBook) && !guideOpen;
    CGFloat x=r.origin.x+LMPageInset(r.size.width);
    place(back,drill&&!NSIsEmptyRect(r)?NSMakeRect(x,r.origin.y+16,74,32):NSZeroRect);
    BOOL showRadioMode=!NSIsEmptyRect(r) && activeSection==LMViewRadio;
    BOOL showRadioScope=showRadioMode && !guideOpen && getenv("LUMEN_PERSONAL");
    BOOL showGuideScope=showRadioMode && guideOpen;
    BOOL showPodScope=!NSIsEmptyRect(r) && activeSection==LMViewShows && !listen->show && getenv("LUMEN_PERSONAL");
    NSFont *segFont=LMFont(LMTypeActionSize,NO);
    [radioModeSegments setSegmentFont:segFont]; [radioScopeSegments setSegmentFont:segFont];
    [guideScopeSegments setSegmentFont:segFont]; [showScopeSegments setSegmentFont:segFont];
    [radioModeSegments setSelectedIndex:guideOpen?1:0];
    [radioScopeSegments setSelectedIndex:radioScope];
    [guideScopeSegments setSelectedIndex:guideScope];
    [showScopeSegments setSelectedIndex:showScope];
    CGFloat maxX=NSMaxX(r)-8;
    if (showRadioMode) {
        CGFloat mw=MIN(248*scale, MAX(140, maxX-x));
        place(radioModeSegments, mw>=140?NSMakeRect(x,r.origin.y+76,mw,32):NSZeroRect);
        if (mw>=140) x+=mw+8;
    } else place(radioModeSegments, NSZeroRect);
    if (showRadioScope && x+200<=maxX) {
        CGFloat sw=MIN(272*scale, maxX-x);
        place(radioScopeSegments, NSMakeRect(x,r.origin.y+76,sw,32));
        x+=sw+8;
    } else place(radioScopeSegments, NSZeroRect);
    if (showGuideScope && x+180<=maxX) {
        CGFloat gw=MIN(252*scale, maxX-x);
        place(guideScopeSegments, NSMakeRect(x,r.origin.y+76,gw,32));
        x+=gw+8;
    } else place(guideScopeSegments, NSZeroRect);
    if (showPodScope) {
        CGFloat pw=MIN(384*scale, MAX(200, maxX-x));
        place(showScopeSegments, x+200<=maxX?NSMakeRect(x,r.origin.y+76,pw,32):NSZeroRect);
        if (x+200<=maxX) x+=pw+8;
    } else place(showScopeSegments, NSZeroRect);

    NSString *sortNames[]={@"By album",@"By title",@"By artist",@"By time"};
    NSString *normal[]={@"Play All",@"Play Next",@"Queue", [selectedTrack isFavorite]?@"Unfavorite":@"Favorite",sortNames[sortMode],@"Add to Playlist…"};
    SEL normalActions[]={@selector(playAllVisible:),@selector(playNext:),@selector(enqueue:),@selector(favorite:),@selector(cycleSortMode:),@selector(addToPlaylist:)};
    NSString *queueNames[]={@"Move Up",@"Move Down",@"Remove",@"Play Next",@"Play All",@"Add to Playlist…"};
    SEL queueActions[]={@selector(moveUp:),@selector(moveDown:),@selector(removeEntry:),@selector(playNext:),@selector(playAllVisible:),@selector(addToPlaylist:)};
    if (online) {
        memset(normal,0,sizeof(normal));
        [self sourceButtons:normal commands:normalActions];
    }
    for (int i=0;i<6;i++) {
        if (online && !normal[i]) { place(actions[i],NSZeroRect); continue; }
        NSString *name=queue?queueNames[i]:normal[i];
        SEL action=queue?queueActions[i]:normalActions[i];
        NSInteger icon=-1;
        if (sel_isEqual(action,@selector(refreshGuide:)) || sel_isEqual(action,@selector(refreshDirectory:)) ||
            sel_isEqual(action,@selector(refreshShow:))) icon=LMIconRefresh;
        else if (sel_isEqual(action,@selector(findSources:))) icon=LMIconSearch;
        else if (sel_isEqual(action,@selector(clearDirectorySearch:))) icon=LMIconClose;
        [actions[i] setIcon:icon];
        CGFloat width=ceil([name sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(14,YES)
            forKey:NSFontAttributeName]].width)+24+(icon>=0?LMSizeIcon+LMSpace2:0);
        if ((stageView->albums || stageView->artists) && i>0) {
            action=i==1?@selector(shuffleAllVisible:):@selector(cycleSortMode:);
            name=i==1?@"Shuffle":sortNames[sortMode];
            if (i>2) { place(actions[i],NSZeroRect); continue; }
        }
        if (sel_isEqual(action,@selector(cycleSortMode:))) width=108;
        if (sel_isEqual(action,@selector(favorite:))) width=108;
        BOOL isPrimary=sel_isEqual(action,@selector(playAllVisible:)) ||
            sel_isEqual(action,@selector(playPoint:)) ||
            sel_isEqual(action,@selector(findSources:)) ||
            (activeSection==LMViewServices && i==0) ||
            (activeSection==LMViewHome && i==0 && selectedTrack!=nil);
        [actions[i] configure:name label:name selected:NO palette:p];
        [actions[i] setPrimary:isPrimary];
        [actions[i] setOutlined:!isPrimary];
        [actions[i] setAction:action];
        [actions[i] setEnabled:sel_isEqual(action,@selector(transcribe:))?
            transcriber || [self transcriptTarget:actions[i]]:[self allowed:action]];
        place(actions[i],x+width<=maxX?NSMakeRect(x,r.origin.y+76,width,32):NSZeroRect);
        x+=width+8;
    }
    if (!NSIsEmptyRect(r)) {
        r.origin.y+=120; r.size.height-=120;
    }
    place(stageScroll,r);
    if (![sideScroll isHidden]) [sidebarView fit:[sideScroll contentSize]];
    if (![stageScroll isHidden]) [stageView fit:[stageScroll contentSize]];
    BOOL emptyStageLoading = worker && !NSIsEmptyRect(r) && ![stageView->items count];
    if (emptyStageLoading) {
        [centerLoader setLabel:taskTitle ?: @"Loading…"];
        [centerLoader setFrame:NSMakeRect(round(NSMidX(r)-LMSizeLoadingContainer/2),
            round(NSMidY(r)-LMSizeLoadingContainer/2-12),LMSizeLoadingContainer,LMSizeLoadingContainer)];
        [centerLoader setHidden:NO];
        [centerLoader setWorkingDelayed:YES];
    } else {
        [centerLoader setWorkingDelayed:NO];
        [centerLoader setHidden:YES];
    }
    place(cancelJob,worker?NSMakeRect(w-96,bottom-32,88,32):NSZeroRect);
    [cancelJob setEnabled:!stopping];
    CGFloat statusX=16;
    if (worker) {
        [stageProgress setLabel:taskTitle ?: @"Loading…"];
        [stageProgress setWorkingDelayed:YES];
        [stageProgress setFrame:NSMakeRect(statusX,bottom-14-LMSizeLoading/2,LMSizeLoading,LMSizeLoading)];
        statusX+=LMSizeLoading+LMSpace2;
    } else {
        [stageProgress setWorkingDelayed:NO];
    }
    [status setFrame:NSMakeRect(statusX,bottom-26,MAX(0,w-statusX-(worker?104:16)),24)];
    if ([bar superview]==surface) [bar setFrame:NSMakeRect(0,bottom,w,h-bottom)];
    for (LMBarButton *v in [inspectorView subviews]) if ([v isKindOfClass:[LMBarButton class]])
        [v configure:[v command] label:[v title] selected:NO palette:p];
    for (NSView *v in [surface subviews]) {
        if ([v isKindOfClass:[LMBarButton class]] && v!=tags && ![(LMBarButton *)v accessibilitySelected])
            [(LMBarButton *)v configure:[(LMBarButton *)v command] label:[(LMBarButton *)v title] selected:NO palette:p];
        [v setNeedsDisplay:YES];
    }
    [self updateStatus];
    LMAccessibilityCollectionDidChange(stageView);
    [surface setNeedsDisplay:YES];
    NSView *order[]={browse,searchField,newPlaylistField,create,cancel,addFolder,newButton,tags,sidebarView,
        back,[radioModeSegments selectedButton],[radioScopeSegments selectedButton],
        [guideScopeSegments selectedButton],[showScopeSegments selectedButton],
        actions[0],actions[1],actions[2],actions[3],actions[4],actions[5],cancelJob,stageView,
        words?drawer->search:nil,words?drawer->list:nil,words?drawer->stop:nil,words?drawer->quote:nil,
        words?drawer->summary:nil,words?drawer->close:nil,fields[0],fields[1],fields[2],fields[3],
        fields[4],fields[5],[[inspectorView subviews] objectAtIndex:6],[[inspectorView subviews] objectAtIndex:7],
        bar->shuffle,bar->prev,bar->play,bar->next,bar->repeat,bar->transcript,bar->castButton,bar->time,bar->mute,bar->volume,bar->percent};
    linkKeyViews(order,sizeof(order)/sizeof(*order),surface);
    if ((before==sidebarView && [sideScroll isHidden]) || (before==stageView && [stageScroll isHidden])) {
        if (inspectorPage && words) [drawer focusContent];
        else [window makeFirstResponder:inspectorPage ? (NSView *)fields[0] : libraryOnly ? sidebarView : stageView];
    }
}
- (void)windowDidResize:(NSNotification *)note {
    if (restoring || [note object]!=window) return;
    if ([window firstResponder]==sidebarView) navigation=YES;
    else if ([window firstResponder]==stageView || [searchField currentEditor]) navigation=NO;
    [self layoutViews];
}
- (void)focusRegion:(BOOL)reverse {
    NSView *transport=[bar->time isHidden]?(NSView *)bar->play:(NSView *)bar->time;
    if ([mini isKeyWindow]) { [mini makeFirstResponder:transport]; return; }
    BOOL words=transcriptOpen && [drawer superview]==surface;
    NSView *regions[]={sidebarView,stageView,words?(NSView *)drawer->list:(NSView *)fields[0],transport,searchField};
    NSInteger current=0;
    for (int i=0;i<5;i++) if ([window firstResponder]==regions[i] ||
        ([regions[i] isKindOfClass:[NSTextField class]] && [(NSTextField *)regions[i] currentEditor])) current=i;
    for (int i=1;i<=5;i++) {
        NSView *v=regions[(current+5+(reverse?-i:i))%5];
        if (![v isHiddenOrHasHiddenAncestor] && [window makeFirstResponder:v]) return;
    }
}
- (void)sidebarShowPage:(LMPane)pane { navigation=pane==LMNavigation; }
- (void)resetSidebar:(id)sender { [LMSidebarFor(surface,NO) reset]; }
- (void)toggleSidebar:(id)sender {
    if (![browse isHidden]) LMSidebarToggle(surface);
}
- (void)escape {
    if ([bar->time isTrackingTime]) { [bar->time cancelTrackingTime]; return; }
    if (newPlaylistBarVisible) { [self cancelNewPlaylist:nil]; return; }
    if ([self transcriptEscape]) return;
    if ([searchField currentEditor] || [searchQuery length] ||
        (!guideOpen && ((activeSection==LMViewRadio && [radioSearchTerm length]) ||
                        (activeSection==LMViewShows && !listen->show && [showSearchTerm length])))) {
        [window makeFirstResponder:stageView];
        if (activeSection==LMViewRadio && !guideOpen) { [radioSearchTerm release]; radioSearchTerm=nil; }
        if (activeSection==LMViewShows && !listen->show) { [showSearchTerm release]; showSearchTerm=nil; }
        [searchField setStringValue:@""];
        [self fieldChanged:nil]; return;
    }
    if (guideOpen) { [self goRadio:nil]; return; }
    if (inspectorVisible) { [self toggleInspector:nil]; return; }
    if (navigation && [stageScroll isHidden]) {
        navigation=NO; [self layoutViews]; [window makeFirstResponder:stageView]; return;
    }
    [self clearDrilldown];
}
- (void)selectSection:(LMViewSection)section {
    [detailBack removeAllObjects]; [detailForward removeAllObjects];
    [forwardGroupKey release]; forwardGroupKey=nil;
    if ([fileWindow isKeyWindow]) [self showLibrary:nil];
    navigation=NO;
    if (compact) { inspectorVisible=NO; [self hideTranscript:nil]; }
    [self closeShow]; [self sourceMessage:nil];
    [stageView scrollPoint:NSZeroPoint];
    if (section<LMViewAllSongs || activeSection<LMViewAllSongs) {
        [radioSearchTerm release]; radioSearchTerm=nil;
        [showSearchTerm release]; showSearchTerm=nil;
        [self clearSourceSearch];
    }
    if (section<LMViewAllSongs) inspectorVisible=NO;
    guideOpen=NO;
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
    [detailBack removeAllObjects]; [detailForward removeAllObjects];
    [forwardGroupKey release]; forwardGroupKey=nil;
    [playlist retain]; [activePlaylist release]; activePlaylist=playlist;
    [self closeShow]; [self clearSourceSearch];
    guideOpen=NO;
    activeSection=LMViewPlaylist;
    [selectedAlbumFilter release]; selectedAlbumFilter=nil;
    [selectedArtistFilter release]; selectedArtistFilter=nil;
    [self reloadUI];
}
- (void)openAlbum:(NSString *)album {
    [forwardGroupKey release]; forwardGroupKey=nil;
    [returnKey release]; returnKey=[[stageView selected] copy];
    selectedAlbumFilter=[album copy];
    NSUInteger i=[visibleIDs indexOfObject:returnKey];
    if (i<[stageView->items count]) selectedArtistFilter=[[[stageView->items objectAtIndex:i] artist] copy];
    [self reloadUI];
}
- (void)openArtist:(NSString *)artist {
    [forwardGroupKey release]; forwardGroupKey=nil;
    [returnKey release]; returnKey=[[stageView selected] copy];
    selectedArtistFilter=[artist copy]; [self reloadUI];
}
- (void)revealKey:(NSString *)key {
    NSUInteger i=key?[visibleIDs indexOfObject:key]:NSNotFound;
    if (i==NSNotFound) return;
    [stageView selectRow:i];
    [stageView scrollRectToVisible:[stageView rectForRow:i]];
}
- (NSDictionary *)detailVisit {
    return [NSDictionary dictionaryWithObjectsAndKeys:
        [openBook path]?:@"", @"book", listen->show?:@"", @"show",
        [NSNumber numberWithBool:viewingMarks], @"marks",
        [NSNumber numberWithBool:showOpenedFromList], @"listedShow",
        [stageView selected]?:@"", @"selection",
        [NSNumber numberWithDouble:NSMinY([stageView visibleRect])], @"offset",
        searchQuery?:@"", @"query", searchKey?:@"", @"searchKey",
        [NSNumber numberWithDouble:searchOffset], @"searchOffset",
        showSearchTerm?:@"", @"showSearch", nil];
}
- (void)recordDetailVisit {
    LMNavigationPush(detailBack,[self detailVisit]);
    [detailForward removeAllObjects];
    [searchKey release]; searchKey=nil; searchOffset=0;
}
- (BOOL)canRestoreDetail:(NSDictionary *)visit {
    if (!visit) return NO;
    NSString *book=[visit objectForKey:@"book"], *show=[visit objectForKey:@"show"];
    if ([book length])
        return [listen->books containsObject:book] && [[listen->catalog objectForKey:book] isBook];
    return [show length] && [[listen->catalog objectForKey:show] isShow];
}
- (void)pruneDetailForward {
    NSDictionary *visit=[detailForward lastObject];
    if (!visit) return;
    if ([self canRestoreDetail:visit]) {
        NSString *show=[visit objectForKey:@"show"];
        if (![[visit objectForKey:@"listedShow"] boolValue] || [visibleIDs containsObject:show]) return;
        // A local filter can hide a show that still belongs to this collection.
        for (LMTrack *track in [self sourceRows])
            if ([[track path] isEqual:show]) return;
    }
    [detailForward removeAllObjects];
}
- (void)restoreDetail:(NSDictionary *)visit {
    [window makeFirstResponder:stageView];
    NSString *book=[visit objectForKey:@"book"], *show=[visit objectForKey:@"show"];
    LMTrack *track=[listen->catalog objectForKey:book];
    if (!track && [book isEqual:[openBook path]]) track=openBook;
    [track retain];
    [self closeShow];
    openBook=track;
    viewingMarks=[[visit objectForKey:@"marks"] boolValue];
    if ([show length]) listen->show=[show copy];
    showOpenedFromList=[[visit objectForKey:@"listedShow"] boolValue];
    [searchQuery release]; searchQuery=[[visit objectForKey:@"query"] copy];
    [searchKey release]; searchKey=[[visit objectForKey:@"searchKey"] copy];
    searchOffset=[[visit objectForKey:@"searchOffset"] doubleValue];
    [showSearchTerm release]; showSearchTerm=[[visit objectForKey:@"showSearch"] copy];
    [searchField setStringValue:searchQuery];
    [self reloadUI];
    NSUInteger row=[visibleIDs indexOfObject:[visit objectForKey:@"selection"]];
    if (row!=NSNotFound) [stageView selectRow:row];
    [stageView scrollPoint:NSMakePoint(0,[[visit objectForKey:@"offset"] doubleValue])];
    if (!openBook && !listen->show && row!=NSNotFound)
        [stageView scrollRectToVisible:[stageView rectForRow:row]];
}
- (void)moveDetail:(NSInteger)direction {
    NSMutableArray *source=direction==LMNavigateBack?detailBack:detailForward;
    NSMutableArray *target=direction==LMNavigateBack?detailForward:detailBack;
    NSDictionary *visit=LMNavigationPop(source);
    if (!visit) return;
    LMNavigationPush(target,[self detailVisit]);
    [self restoreDetail:visit];
}
- (id)lumenNavigationIdentity {
    return [NSArray arrayWithObjects:[NSNumber numberWithInteger:activeSection],
        [openBook path]?:listen->show?:selectedAlbumFilter?:selectedArtistFilter?:@"",
        [NSNumber numberWithBool:viewingMarks],
        [detailForward lastObject]?:forwardGroupKey?:@"", nil];
}
- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point {
    if ([NSApp keyWindow]!=window || [stageScroll isHidden] ||
        guideOpen || newPlaylistBarVisible || dirtyTags || [bar->time isTrackingTime]) return nil;
    if (direction==LMNavigateBack && (openBook || listen->show) && ![back isHidden] && [detailBack count])
        return viewingMarks ? @"Chapters" : openBook ? @"Audiobooks" : @"Podcasts";
    if (direction==LMNavigateForward && [self canRestoreDetail:[detailForward lastObject]]) {
        NSDictionary *visit=[detailForward lastObject];
        NSString *show=[visit objectForKey:@"show"];
        return [show length] ? [[listen->catalog objectForKey:show] title] :
            [[visit objectForKey:@"marks"] boolValue] ? @"Bookmarks" : @"Chapters";
    }
    if (openBook || listen->show) return nil;
    if (direction<0)
        return ![back isHidden] && (selectedAlbumFilter || selectedArtistFilter) ? @"Collection" : nil;
    if (direction>0 && !selectedAlbumFilter && !selectedArtistFilter && forwardGroupKey &&
        [visibleIDs containsObject:forwardGroupKey])
        return activeSection==LMViewAlbums ? @"Album" : @"Artist";
    return nil;
}
- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point {
    if (![self lumenNavigationTitle:direction at:point]) return;
    if (direction<0) [self clearDrilldown];
    else if ([detailForward count]) [self moveDetail:direction];
    else {
        NSUInteger index=[visibleIDs indexOfObject:forwardGroupKey];
        LMTrack *group=[stageView->items objectAtIndex:index];
        [self revealKey:forwardGroupKey];
        if (activeSection==LMViewAlbums) [self openAlbum:[group album]];
        else [self openArtist:[group artist]];
        [window makeFirstResponder:stageView];
    }
}
- (void)clearDrilldown {
    if (guideOpen) { [self goRadio:nil]; return; }
    if (openBook || listen->show) {
        if (!newPlaylistBarVisible && !dirtyTags && ![bar->time isTrackingTime])
            [self moveDetail:LMNavigateBack];
        return;
    }
    [selectedAlbumFilter release]; selectedAlbumFilter=nil;
    [selectedArtistFilter release]; selectedArtistFilter=nil;
    if (returnKey) {
        [forwardGroupKey release];
        forwardGroupKey=[returnKey copy];
    }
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
// Find searches the transcript while it has the keyboard, and always in the compact player.
- (BOOL)searchesTranscript {
    return transcriptOpen && [phrases count] && !transcriber && (presentingFilePlayer || [drawer holdsFocus]);
}
- (void)focusSearch:(id)sender {
    NSTextField *field=[self searchesTranscript]?(NSTextField *)drawer->search:searchField;
    if (field==searchField && navigation) { navigation=NO; [self layoutViews]; }
    [[field window] makeFirstResponder:field]; [field selectText:nil];
}
- (void)searchSubmitted:(id)sender {
    if (activeSection==LMViewServices && serverAccount && (serverShelf || ![[serverAccount objectForKey:@"service"] isEqual:@"Audiobookshelf"])) [self searchServer:sender];
    if (!guideOpen && (activeSection==LMViewRadio || (activeSection==LMViewShows && !listen->show))) [self findSources:sender];
    [window makeFirstResponder:stageView];
}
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
    if (activeSection==LMViewServices && serverAccount &&
        (serverShelf || ![[serverAccount objectForKey:@"service"] isEqual:@"Audiobookshelf"])) return serverRows;
    if (activeSection==LMViewRadio && !guideOpen && [radioSearchTerm length] && [searchQuery isEqualToString:radioSearchTerm])
        return [self sourceRows];
    if (activeSection==LMViewShows && !listen->show && [showSearchTerm length] && [searchQuery isEqualToString:showSearchTerm])
        return [self sourceRows];
    if (activeSection<LMViewAllSongs) return [library tracksMatchingQuery:searchQuery source:[self sourceRows] sortMode:LMSortOriginal];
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
    if (openBook) name=[openBook title];
    if (listen->show) name=[[listen->catalog objectForKey:listen->show] title];
    if (activeSection==LMViewServices && serverAccount) name=[serverShelf title]?:[serverAccount objectForKey:@"service"];
    if (guideOpen) name=@"Program Guide";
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
    stageView->home=activeSection==LMViewHome;
    stageView->albums=albums; stageView->artists=artists;
    NSArray *list=albums?[library albumGroupsFromTracks:tracks]:artists?[library artistGroupsFromTracks:tracks]:tracks;
    if (openBook) list=[self bookRows];
    stageView->welcome=stageView->home && ![list count] && ![searchQuery length];
    if (stageView->welcome) list=[NSArray arrayWithObjects:@"Podcasts",@"Radio",@"Add Folder",nil];
    [stageView->items release]; stageView->items=[list copy];
    NSMutableArray *ids=[NSMutableArray array];
    NSUInteger q=0;
    NSMutableDictionary *counts=[NSMutableDictionary dictionary];
    for (id item in list) {
        NSString *key;
        if (openBook) key=[item objectForKey:@"id"];
        else if (stageView->welcome) key=item;
        else if (activeSection<LMViewAllSongs) key=[item path];
        else if (albums) key=[NSString stringWithFormat:@"%lu/%@%@",(unsigned long)[[item album] length],[item album],[item artist]];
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
    [self pruneDetailForward];
    NSString *key=prior && [ids containsObject:prior]?prior:[ids firstObject];
    if (key!=prior) pickedAt=NSNotFound;
    [stageView publishRows:ids selected:key];
    [self checkpointSoon];
    [self selectTrack:openBook?:(!albums&&!artists&&!stageView->welcome&&key?[list objectAtIndex:[ids indexOfObject:key]]:nil)];
    [[searchField cell] setPlaceholderString:[NSString stringWithFormat:@"Search %@",sectionName]];
    if (openBook) [[searchField cell] setPlaceholderString:viewingMarks?@"Search bookmarks":@"Search chapters"];
    if (activeSection==LMViewServices && serverAccount &&
        (serverShelf || ![[serverAccount objectForKey:@"service"] isEqual:@"Audiobookshelf"]))
        [[searchField cell] setPlaceholderString:@"Search this library, then press Return"];
    if (activeSection==LMViewRadio) [[searchField cell] setPlaceholderString:guideOpen?@"Search shows, stations or cities":@"Find stations or paste an address"];
    if (activeSection==LMViewShows && !listen->show) [[searchField cell] setPlaceholderString:@"Find podcasts or paste an address"];
    [searchField setToolTip:[[searchField cell] placeholderString]];
    [bar refresh];
    LMAccessibilityCollectionDidChange(stageView);
}
- (void)populateInspectorFields {
    BOOL transientSelection=suspendedQueue && activeSection==LMViewQueue;
    LMTrack *local=([selectedTrack source] || transientSelection)?nil:selectedTrack;
    [local retain]; [editing release]; editing=local;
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
    if (suspendedQueue && activeSection==LMViewQueue && !dirtyTags && !inspectorVisible) return;
    if ([selectedTrack source] && !dirtyTags && !inspectorVisible) return;
    if (inspectorVisible) [window makeFirstResponder:stageView];
    else [self hideTranscript:nil];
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
    LMTrack *book=[engine currentTrack];
    if ([book isBook] && [book chapterAt:[engine positionSeconds]]!=[[[book source] objectForKey:@"chapters"] lastObject]) return YES;
    return queueIndex>=0 && (queueIndex+1<(NSInteger)[queueIDs count] ||
        ([[engine currentTrack] isSong] && (repeatMode==LMRepeatAll || (shuffleEnabled && [queueIDs count]>1))));
}
- (BOOL)allowed:(SEL)a {
    if (sel_isEqual(a,@selector(toggleSidebar:)) || sel_isEqual(a,@selector(resetSidebar:)))
        return [window isKeyWindow] && ![browse isHidden];
    if (sel_isEqual(a,@selector(addCurrentFileToLibrary:))) {
        LMTrack *track=[engine currentTrack];
        return suspendedQueue && track && ![library trackForPath:[track path]];
    }
    if (sel_isEqual(a,@selector(resumeLibraryQueue:))) return suspendedQueue!=nil;
    if ([fileWindow isKeyWindow]) {
        SEL available[]={@selector(openAudioFilePanel:),@selector(showLibrary:),@selector(closePlayer:),
            @selector(nowPlaying:),@selector(togglePlayPause:),@selector(stopPlayback:),@selector(previousTrack:),
            @selector(nextTrack:),@selector(seekForward:),@selector(seekBackward:),@selector(volumeUp:),
            @selector(volumeDown:),@selector(toggleMute:),@selector(showTransfer:),@selector(sleepTimer:),
            @selector(transcribe:),@selector(saveQuote:),@selector(summarizeTranscript:)};
        BOOL found=sel_isEqual(a,@selector(focusSearch:)) && [self searchesTranscript];
        for (NSUInteger j=0;j<sizeof(available)/sizeof(available[0]);j++) if (sel_isEqual(available[j],a)) found=YES;
        if (!found) return NO;
    }
    if (sel_isEqual(a,@selector(transcribe:))) return transcriber || [self transcriptTarget:nil];
    if (sel_isEqual(a,@selector(saveQuote:))) return [self quotedPhrases]!=nil;
    if (sel_isEqual(a,@selector(summarizeTranscript:))) return transcriptOpen && [phrases count] && !transcriber && !stager;
    if (suspendedQueue && (sel_isEqual(a,@selector(toggleShuffle:)) || sel_isEqual(a,@selector(cycleRepeatMode:)) ||
        sel_isEqual(a,@selector(enqueue:)) || sel_isEqual(a,@selector(playNext:)) ||
        sel_isEqual(a,@selector(moveUp:)) || sel_isEqual(a,@selector(moveDown:)) || sel_isEqual(a,@selector(removeEntry:)))) return NO;
    if (suspendedQueue && activeSection==LMViewQueue && (sel_isEqual(a,@selector(favorite:)) ||
        sel_isEqual(a,@selector(addToPlaylist:)) || sel_isEqual(a,@selector(showNewPlaylistPrompt:)) ||
        sel_isEqual(a,@selector(playAllVisible:)) || sel_isEqual(a,@selector(shuffleAllVisible:)) ||
        (sel_isEqual(a,@selector(toggleInspector:)) && !dirtyTags && !inspectorVisible))) return NO;
    NSInteger i=[self chosen];
    BOOL lookupCancelable = !worker || [task isEqual:@"radio"] || [task isEqual:@"shows"] || [task isEqual:@"guide"];
    if (sel_isEqual(a,@selector(goGuide:))) return lookupCancelable;
    if (sel_isEqual(a,@selector(refreshGuide:))) return guideOpen && lookupCancelable;
    if (sel_isEqual(a,@selector(refreshDirectory:))) return getenv("LUMEN_PERSONAL") && lookupCancelable;
    if (sel_isEqual(a,@selector(clearDirectorySearch:))) return [radioSearchTerm length]>0 || [showSearchTerm length]>0;
    if (sel_isEqual(a,@selector(toggleFollowing:)) || sel_isEqual(a,@selector(toggleLive:))) return guideOpen;
    if (sel_isEqual(a,@selector(followProgram:))) return guideOpen && [selectedTrack isProgram];
    if (sel_isEqual(a,@selector(disconnectServer:))) return serverAccount && !worker;
    if (sel_isEqual(a,@selector(libraries:))) return activeSection==LMViewServices && serverShelf && !worker;
    if (sel_isEqual(a,@selector(searchServer:))) return activeSection==LMViewServices && serverAccount && !worker;
    if (sel_isEqual(a,@selector(previousPage:)) || sel_isEqual(a,@selector(nextPage:))) {
        BOOL books=[[serverAccount objectForKey:@"service"] isEqual:@"Audiobookshelf"];
        return activeSection==LMViewServices && serverAccount && !worker && (!books || serverShelf) &&
            (sel_isEqual(a,@selector(previousPage:))?serverPage>0:[serverRows count]>=100 && !(books && [serverTerm length]));
    }
    if (sel_isEqual(a,@selector(removeBook:))) return activeSection==LMViewBooks && !openBook && selectedTrack;
    if (sel_isEqual(a,@selector(addBook:)) || sel_isEqual(a,@selector(addBookFolder:))) return !worker;
    if (sel_isEqual(a,@selector(showChapters:)) || sel_isEqual(a,@selector(showBookmarks:)))
        return [selectedTrack isBook] || [[engine currentTrack] isBook];
    if (sel_isEqual(a,@selector(resumeBook:))) return [selectedTrack isBook] &&
        (![[selectedTrack path] isEqual:[[engine currentTrack] path]] || ![engine isPlaying]);
    if (sel_isEqual(a,@selector(deleteBookmark:))) return viewingMarks && [self selectedPoint];
    if (sel_isEqual(a,@selector(playPoint:))) return [self selectedPoint]!=nil;
    if (sel_isEqual(a,@selector(addBookmark:)) || sel_isEqual(a,@selector(endChapter:)))
        return [[engine currentTrack] isBook] && !newPlaylistBarVisible &&
            (!openBook || [[openBook path] isEqual:[[engine currentTrack] path]]);
    if (sel_isEqual(a,@selector(changeSpeed:))) return [[engine currentTrack] isSpoken];
    if (sel_isEqual(a,@selector(openSelection:))) return selectedTrack && (!worker || (![selectedTrack isShow] && ![selectedTrack isNavigation]));
    if (sel_isEqual(a,@selector(findSources:))) return !guideOpen && lookupCancelable && (activeSection==LMViewRadio || (activeSection==LMViewShows && !listen->show));
    if (sel_isEqual(a,@selector(toggleSaved:))) return [selectedTrack isProgram] || listen->show || [selectedTrack isStation] || (!worker && [selectedTrack isShow]);
    if (sel_isEqual(a,@selector(saveEpisode:))) return !worker && [selectedTrack isEpisode];
    if (sel_isEqual(a,@selector(episodeNotes:))) return [selectedTrack isEpisode];
    if (sel_isEqual(a,@selector(refreshShow:))) return !worker && listen->show && getenv("LUMEN_PERSONAL");
    if (sel_isEqual(a,@selector(toggleAutomatic:))) return listen->show && [listen->subscriptions containsObject:listen->show] && getenv("LUMEN_PERSONAL");
    if (sel_isEqual(a,@selector(showTransfer:))) return worker!=NULL || transferWindow!=nil;
    if (sel_isEqual(a,@selector(cancelSource:))) return worker!=NULL && !stopping;
    if (sel_isEqual(a,@selector(importShows:))) return !worker && getenv("LUMEN_PERSONAL");
    if (sel_isEqual(a,@selector(toggleInspector:))) return dirtyTags || inspectorVisible || (selectedTrack && ![selectedTrack source]);
    if (sel_isEqual(a,@selector(skipBack:)) || sel_isEqual(a,@selector(skipAhead:))) return [[engine currentTrack] isSpoken];
    if (sel_isEqual(a,@selector(addToPlaylist:))) return selectedTrack && ![selectedTrack source];
    if (sel_isEqual(a,@selector(favorite:))) return selectedTrack && (![selectedTrack source] || [selectedTrack isStation]);
    if (sel_isEqual(a,@selector(toggleShuffle:)) || sel_isEqual(a,@selector(cycleRepeatMode:))) return ![engine currentTrack] || [[engine currentTrack] isSong];
    if ((sel_isEqual(a,@selector(seekForward:)) || sel_isEqual(a,@selector(seekBackward:)) ||
        sel_isEqual(a,@selector(previousTrack:))) && [[engine currentTrack] isStation]) return NO;
    if (sel_isEqual(a,@selector(nextTrack:))) return [self canNext];
    if (sel_isEqual(a,@selector(previousTrack:)) || sel_isEqual(a,@selector(stopPlayback:)) ||
        sel_isEqual(a,@selector(seekForward:)) || sel_isEqual(a,@selector(seekBackward:))) return [engine currentTrack]!=nil;
    if (sel_isEqual(a,@selector(togglePlayPause:))) return [engine currentTrack] || queueIndex>=0 || ([tracks count] && ![selectedTrack isNavigation] && ![selectedTrack isShow]);
    if (sel_isEqual(a,@selector(moveUp:))) return i>=0 && ![[visibleIDs firstObject] isEqual:[stageView selected]];
    if (sel_isEqual(a,@selector(moveDown:))) return i>=0 && ![[visibleIDs lastObject] isEqual:[stageView selected]];
    if (sel_isEqual(a,@selector(removeEntry:))) return i>=0;
    if (sel_isEqual(a,@selector(undoChange:))) return viewingMarks?[[listen historyForBook:[openBook path]] canUndo]:[history count]>0;
    if (sel_isEqual(a,@selector(redoChange:))) return viewingMarks?[[listen historyForBook:[openBook path]] canRedo]:[future count]>0;
    if (sel_isEqual(a,@selector(saveInspectorMetadata:))) return dirtyTags;
    if (sel_isEqual(a,@selector(cycleSortMode:))) return activeSection>=LMViewAllSongs && activeSection!=LMViewQueue;
    if (sel_isEqual(a,@selector(playAllVisible:)) || sel_isEqual(a,@selector(shuffleAllVisible:))) return activeSection>=LMViewAllSongs && [tracks count]>0;
    if (sel_isEqual(a,@selector(enqueue:)) || sel_isEqual(a,@selector(playNext:))) return selectedTrack && ![selectedTrack isNavigation] && ![selectedTrack isShow];
    return YES;
}
- (BOOL)validateMenuItem:(id)item {
    SEL command=[item action];
    if (sel_isEqual(command,@selector(undoChange:))) [item setTitle:viewingMarks?@"Undo Bookmark Change":@"Undo Queue Change"];
    if (sel_isEqual(command,@selector(redoChange:))) [item setTitle:viewingMarks?@"Redo Bookmark Change":@"Redo Queue Change"];
    if (sel_isEqual(command,@selector(toggleCleanup:))) [item setState:listen->removeFinished?NSOnState:NSOffState];
    if (sel_isEqual(command,@selector(toggleAutomatic:))) [item setState:listen->show && [listen->automatic containsObject:listen->show]?NSOnState:NSOffState];
    if (sel_isEqual(command,@selector(transcribe:))) [item setTitle:[self transcriptCommandFor:item]];
    if (sel_isEqual(command,@selector(endChapter:))) [item setState:[engine hasPauseBoundary]?NSOnState:NSOffState];
    if (sel_isEqual(command,@selector(sleepTimer:))) [item setState:sleepUntil?NSOnState:NSOffState];
    return [self allowed:command];
}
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
- (void)undoChange:(id)sender {
    if (viewingMarks) [self changeBookmarkHistory:NO]; else [self restoreFrom:history into:future];
}
- (void)redoChange:(id)sender {
    if (viewingMarks) [self changeBookmarkHistory:YES]; else [self restoreFrom:future into:history];
}
- (void)insertAt:(NSUInteger)i {
    if (suspendedQueue || !selectedTrack || [selectedTrack isNavigation] || [selectedTrack isShow]) return;
    [self remember];
    [playbackQueue insertObject:selectedTrack atIndex:i]; [queueIDs insertObject:newID() atIndex:i];
    [self reloadUI]; [self showToast:[NSString stringWithFormat:@"Queued %@",[selectedTrack title]]];
}
- (void)enqueue:(id)sender { [self insertAt:[playbackQueue count]]; }
- (void)playNext:(id)sender { [self insertAt:queueIndex+1]; }
- (void)move:(NSInteger)delta {
    if (suspendedQueue) return;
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
    if (suspendedQueue) return;
    NSInteger i=[self chosen];
    if (i<0) return;
    BOOL current=i==queueIndex;
    NSUInteger selection=[visibleIDs indexOfObject:[stageView selected]];
    [self remember];
    [playbackQueue removeObjectAtIndex:i]; [queueIDs removeObjectAtIndex:i];
    if (current) {
        [self rememberProgress];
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
    [self loadIndex:i context:context play:play external:NO];
}
- (BOOL)loadIndex:(NSInteger)i context:(NSArray *)context play:(BOOL)play external:(BOOL)external {
    NSArray *list=context?:playbackQueue;
    if (i<0 || i>=(NSInteger)[list count]) return NO;
    LMTrack *target=[list objectAtIndex:i];
    if ([target isNavigation]) return NO;
    if ([[target source] objectForKey:@"server"]) {
        if (![[[target source] objectForKey:@"server"] isEqual:serverKey]) {
            [self showToast:@"Connect to this library in Services first"]; return NO;
        }
        [target setAccount:serverAccount];
    }
    LMSuspendedQueue *before=external && !suspendedQueue?[[LMSuspendedQueue alloc] initWithOwner:self]:nil;
    restoring=YES;
    [self rememberProgress];
    if (![target source] && ![target fileRevision]) [target reloadMetadata];
    BOOL retry=!context && i==queueIndex && ![engine currentTrack];
    BOOL ok=[engine loadTrack:target autoPlay:play&&!retry&&![target isSpoken] error:NULL];
    if (ok) resumeTime=0;
    if (ok && [target isSpoken]) [engine setSpokenSpeed:[target isBook]?listen->bookSpeed:listen->speed];
    if (ok && !retry && [target isSpoken]) {
        NSNumber *mark=[listen->positions objectForKey:[target path]];
        double where=mark?[mark doubleValue]:0;
        if ([target isBook] && where>0 && where<[target duration]) {
            if (play) where=MAX(where-5,[[[target chapterAt:where] objectForKey:@"start"] doubleValue]);
            else resumeTime=where;
        }
        if (where>0 && (![target isBook] || where<[target duration])) [engine seekToSeconds:where];
        if (play) [engine play];
    }
    if (ok && retry) {
        if (pendingPosition>0) [engine seekToSeconds:pendingPosition];
        if (play) [engine play];
    }
    restoring=NO;
    if (!ok) { [before release]; [self updatePlayer]; return NO; }
    if (context) {
        if (external) {
            if (before) suspendedQueue=before;
            presentingFilePlayer=YES;
            shuffleEnabled=NO; repeatMode=LMRepeatOff;
            [sleepUntil release]; sleepUntil=nil;
        } else if (suspendedQueue) {
            shuffleEnabled=suspendedQueue->shuffle; repeatMode=suspendedQueue->repeat;
            [suspendedQueue release]; suspendedQueue=nil;
            presentingFilePlayer=NO;
        }
        [history removeAllObjects]; [future removeAllObjects];
        [playbackQueue setArray:list]; [queueIDs removeAllObjects];
        for (NSUInteger j=0;j<[list count];j++) [queueIDs addObject:newID()];
    }
    queueIndex=i; generation++; pendingPosition=0;
    [error release]; error=nil; [self clearToast];
    [self updatePlayer]; [self reloadUI];
    return YES;
}
- (void)playTrack:(LMTrack *)track inContext:(NSArray *)list {
    BOOL visible=list==tracks;
    if (visible && activeSection==LMViewQueue) { [self loadIndex:[self chosen] context:nil play:YES]; return; }
    NSUInteger i=visible?[visibleIDs indexOfObject:[stageView selected]]:[list indexOfObject:track];
    if (i<[list count]) [self loadIndex:i context:list play:YES];
}
- (void)playAllVisible:(id)sender {
    if (activeSection==LMViewQueue && suspendedQueue) [self loadIndex:0 context:nil play:YES];
    else [self loadIndex:0 context:tracks play:YES];
}
- (void)shuffleAllVisible:(id)sender {
    if (![tracks count] || (activeSection==LMViewQueue && suspendedQueue)) return;
    if ([self loadIndex:arc4random_uniform([tracks count]) context:tracks play:YES external:NO]) {
        shuffleEnabled=YES; [bar refresh];
    }
}
- (void)togglePlayPause:(id)sender {
    [error release]; error=nil;
    if (castTargetId) {
        [[LMSend cast:LMCastPlaybackCommand(@"toggle",0.0) target:self then:@selector(castToggled:)]
            setContext:[NSNumber numberWithUnsignedInteger:castAsked]];
        return;
    }
    if (![engine currentTrack] && queueIndex>=0) [self loadIndex:queueIndex context:nil play:YES];
    else if (![engine currentTrack] && activeSection<LMViewAllSongs) { if (![selectedTrack isNavigation] && ![selectedTrack isShow]) [self openSelection:sender]; }
    else if (![engine currentTrack]) [self playAllVisible:sender];
    else {
        LMTrack *book=[engine currentTrack];
        if ([book isBook] && ![engine isPlaying] && resumeTime>0 && resumeTime<[book duration] &&
            fabs([engine positionSeconds]-resumeTime)<.0001)
            [engine seekToSeconds:MAX(resumeTime-5,[[[book chapterAt:resumeTime] objectForKey:@"start"] doubleValue])];
        resumeTime=0;
        [engine togglePlayPause];
    }
}
- (void)stopPlayback:(id)sender {
    if (castTargetId) [self stopCasting:sender];
    [self rememberProgress]; [engine stop];
}
- (void)previousTrack:(id)sender {
    LMTrack *book=[engine currentTrack];
    if ([book isBook]) {
        NSDictionary *chapter=[book chapterAt:[engine positionSeconds]];
        double start=[[chapter objectForKey:@"start"] doubleValue];
        if ([engine positionSeconds]-start<3 && start>0)
            start=[[[book chapterAt:start-.001] objectForKey:@"start"] doubleValue];
        generation++; [engine seekToSeconds:start]; [self updatePlayer]; return;
    }
    if ([engine positionSeconds]>3 || (suspendedQueue && queueIndex==0)) { [self seekTo:0]; return; }
    [self loadIndex:queueIndex>0?queueIndex-1:(NSInteger)[queueIDs count]-1 context:nil play:[engine isPlaying]];
}
- (void)advance:(BOOL)play {
    if (![self canNext]) return;
    NSUInteger n=[queueIDs count];
    NSUInteger step=shuffleEnabled && [[engine currentTrack] isSong] && n>1?1+arc4random_uniform(n-1):1;
    [self loadIndex:(queueIndex+step)%n context:nil play:play];
}
- (void)nextTrack:(id)sender {
    LMTrack *book=[engine currentTrack];
    if ([book isBook]) {
        double time=[[[book chapterAt:[engine positionSeconds]] objectForKey:@"end"] doubleValue];
        if (time<[book duration]-.0001) { generation++; [engine seekToSeconds:time]; [self updatePlayer]; return; }
    }
    [self advance:[engine isPlaying]];
}
- (void)seekForward:(id)sender {
    if (castTargetId) { [LMSend cast:LMCastPlaybackCommand(@"seek",MAX(0.0,[engine positionSeconds]+LMMediaSeekStepMs/1000.)) target:nil then:NULL]; return; }
    [engine seekByDelta:LMMediaSeekStepMs/1000.]; [bar refresh]; [filePlayer refreshClock];
}
- (void)seekBackward:(id)sender {
    if (castTargetId) { [LMSend cast:LMCastPlaybackCommand(@"seek",MAX(0.0,[engine positionSeconds]-LMMediaSeekStepMs/1000.)) target:nil then:NULL]; return; }
    [engine seekByDelta:-LMMediaSeekStepMs/1000.]; [bar refresh]; [filePlayer refreshClock];
}
static NSString *LMAudioCastContentType(NSString *pathOrURL) {
    NSString *ext = [[pathOrURL lowercaseString] pathExtension];
    if ([ext isEqual:@"flac"]) return @"audio/flac";
    if ([ext isEqual:@"m4a"] || [ext isEqual:@"m4b"]) return @"audio/mp4";
    if ([ext isEqual:@"wav"]) return @"audio/wav";
    if ([ext isEqual:@"ogg"] || [ext isEqual:@"oga"]) return @"audio/ogg";
    if ([ext isEqual:@"opus"]) return @"audio/opus";
    if ([ext isEqual:@"m3u8"]) return @"application/vnd.apple.mpegurl";
    return @"audio/mpeg";
}
- (BOOL)isCastingActive { return [castTargetId length] > 0; }
- (void)showCastMenu:(id)sender {
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:@"Cast Audio to Device"] autorelease];
    LMCastPopulateMenu(menu, NO, self,
                       @selector(castToDeviceItem:),
                       @selector(stopCasting:),
                       @selector(openCastingSettings:));
    if ([sender isKindOfClass:[LMBarButton class]] && ![sender isHidden]) {
        [(LMBarButton *)sender showMenu:menu];
    } else if ([NSApp currentEvent] && [NSApp keyWindow]) {
        [NSMenu popUpContextMenu:menu withEvent:[NSApp currentEvent] forView:[[NSApp keyWindow] contentView]];
    }
}
- (void)castToDeviceItem:(NSMenuItem *)sender {
    NSDictionary *dev = [sender representedObject];
    if (![dev isKindOfClass:[NSDictionary class]]) return;
    LMTrack *track = [engine currentTrack] ?: selectedTrack;
    if (!track) { [self showToast:@"Select a song, podcast, audiobook or station to cast"]; return; }
    NSString *source = ([track downloaded] && [[track downloadPath] length]) ? [track downloadPath] : [track path];
    if (![source length]) { [self showToast:@"This cannot be cast"]; return; }
    NSString *tid = [dev objectForKey:@"id"];
    NSString *tName = [dev objectForKey:@"name"] ?: @"Device";
    double startSec = [track isStation] ? 0.0 : [engine positionSeconds];
    // A television may take a while to answer: say so, and keep playing here until it has.
    castAsked++;
    [self showToast:[NSString stringWithFormat:@"Connecting to %@\u2026", tName]];
    [[LMSend cast:LMCastMediaCommand(tid, source, LMAudioCastContentType(source), [track title] ?: @"Listen",
                                     [track artist] ?: @"", [track isStation], startSec)
           target:self then:@selector(castStarted:)]
        setContext:[NSArray arrayWithObjects:tid, tName, [NSNumber numberWithUnsignedInteger:castAsked], nil]];
}
- (void)castStarted:(LMSend *)sent {
    NSArray *asked=[sent context];
    if ([[asked objectAtIndex:2] unsignedIntegerValue]!=castAsked) return;   // stopped, or cast elsewhere since
    NSString *tName=[asked objectAtIndex:1];
    if (![sent ok]) { [self showToast:[NSString stringWithFormat:@"Could not cast to %@", tName]]; return; }
    if (!castTargetId) castSavedMuted=[engine isMuted];
    [castTargetId release]; castTargetId=[[asked objectAtIndex:0] copy];
    [castTargetName release]; castTargetName=[tName copy];
    castPaused=NO;
    [engine setMuted:YES];
    if ([engine isPlaying]) [engine pause];
    [bar refresh];
    [self showToast:[NSString stringWithFormat:@"Casting to %@", tName]];
}
- (void)castToggled:(LMSend *)sent {
    if (![sent ok] || !castTargetId || [[sent context] unsignedIntegerValue]!=castAsked) return;
    castPaused=!castPaused;
    [self showToast:castPaused
        ? [NSString stringWithFormat:@"Paused on %@", castTargetName ?: @"Device"]
        : [NSString stringWithFormat:@"Casting to %@", castTargetName ?: @"Device"]];
}
- (void)stopCasting:(id)sender {
    (void)sender;
    castAsked++;                    // a cast on its way is not taken up when it answers
    [LMSend cast:LMCastStopCommand() target:nil then:NULL];
    if (castTargetId) {
        [castTargetId release]; castTargetId=nil;
        [castTargetName release]; castTargetName=nil;
        castPaused=NO;
        [engine setMuted:castSavedMuted];
        [bar refresh];
        [self showToast:@"Stopped casting"];
    }
}
- (void)openCastingSettings:(id)sender {
    (void)sender;
    [LMSend openCastSettings];
}
- (void)menuNeedsUpdate:(NSMenu *)menu {
    if ([[menu title] isEqual:@"Cast Audio to Device"]) {
        LMCastPopulateMenu(menu, NO, self,
                           @selector(castToDeviceItem:),
                           @selector(stopCasting:),
                           @selector(openCastingSettings:));
    }
}
- (void)toggleShuffle:(id)sender { if (!suspendedQueue) { shuffleEnabled=!shuffleEnabled; [bar refresh]; } }
- (void)cycleRepeatMode:(id)sender { if (!suspendedQueue) { repeatMode=(repeatMode+1)%3; [bar refresh]; } }
- (void)setVolumeLevel:(float)v {
    [engine setVolume:v]; [engine setMuted:NO]; [bar refresh];
    if ([fileWindow isVisible]) [filePlayer refresh];
    [self checkpointSoon];
}
- (void)volumeUp:(id)sender { [self setVolumeLevel:[engine volume]+.1]; }
- (void)volumeDown:(id)sender { [self setVolumeLevel:[engine volume]-.1]; }
- (void)toggleMute:(id)sender {
    [engine setMuted:![engine isMuted]]; [bar refresh];
    if ([fileWindow isVisible]) [filePlayer refresh];
    [self checkpointSoon];
}
- (void)audioEngineDidChangeState:(LMAudioEngine *)eng {
    [self setPace];
    if (!restoring) {
        if ([[eng currentTrack] isBook] && [eng isPaused]) resumeTime=[eng positionSeconds];
        [self rememberProgress]; [self clearToast]; [self updatePlayer];
    }
}
- (void)audioEngineDidFinishTrack:(LMAudioEngine *)eng {
    LMTrack *t=[eng currentTrack];
    if ([t isSpoken]) {
        [listen->positions setObject:[NSNumber numberWithInt:-1] forKey:[t path]];
        if (listen->removeFinished && [t downloaded])
            [[NSFileManager defaultManager] removeItemAtPath:[t downloadPath] error:NULL];
        [self reloadUI];
    }
    if (repeatMode==LMRepeatOne && [t isSong]) [self loadIndex:queueIndex context:nil play:YES];
    else if ([self canNext]) [self advance:YES];
    else [self updatePlayer];
}
- (void)audioEngine:(LMAudioEngine *)eng didEncounterError:(NSString *)message {
    [error release]; error=[message copy]; [self updateStatus];
}
- (BOOL)application:(NSApplication *)app openFile:(NSString *)filename {
    return [filename length] && [self openURLs:[NSArray arrayWithObject:filename] at:requestedSeek];
}

// The tags of each chosen file, on a reader thread: the files may be on a
// drive that answers late or never. context: the paths.
static id LMReadTracks(NSString *first, id context, LMDiskAsk *ask) {
    (void)first;
    NSMutableArray *read=[NSMutableArray array];
    NSString *invalid=nil;
    for (NSString *file in context) {
        if ([ask isCancelled]) return nil;
        LMTrack *track=[LMTrack isSupportedAudioPath:file]?[LMTrack trackFromFile:file]:nil;
        if (track) [read addObject:track];
        else if (!invalid) invalid=file;
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:read,@"tracks",invalid,@"invalid",nil];
}

- (void)tracksRead:(LMLoad *)load {
    if ([load isStopped]) return;
    NSDictionary *read=[load result];
    NSArray *files=[read objectForKey:@"tracks"];
    NSString *invalid=read?[read objectForKey:@"invalid"]:[load path];
    double seconds=[[load context] count]==1?requestedSeek:-1;
    if (!invalid && [files count] && [self loadIndex:0 context:files play:seconds<0 external:YES]) {
        [self showFilePlayer];
        if (seconds>=0) { [self applyRequestedSeek]; [engine play]; }
        return;
    }
    [self raisePlayer:nil];
    if (invalid) [self showToast:[NSString stringWithFormat:@"Could not open %@ · Check the audio file and try again",[invalid lastPathComponent]]];
}

- (BOOL)openURLs:(NSArray *)urls { return [self openURLs:urls at:-1]; }
- (BOOL)openURLs:(NSArray *)urls at:(double)seconds {
    requestedSeek=seconds;
    if (![urls count]) { [self raisePlayer:nil]; return YES; }
    BOOL opened = NO;
    NSMutableArray *files=[NSMutableArray array];
    for (NSString *entry in urls) {
        NSString *path = LMDecodeLocalPath(entry);
        if (![path length]) continue;
        NSString *extension=[[path pathExtension] lowercaseString];
        if (isBookPath(path)) {
            [self showLibrary:nil];
            [self importBook:path];
            opened=opened || [task isEqual:@"book"];
        } else if ([extension isEqual:@"m3u"] || [extension isEqual:@"m3u8"] || [extension isEqual:@"pls"]) {
            [self showLibrary:nil];
            LMPlaylist *pl=[library importPlaylistFile:path];
            if (pl) {
                [self selectPlaylist:pl];
                [self showToast:[NSString stringWithFormat:@"Imported playlist “%@”",[pl name]]];
                opened=YES;
            }
        } else [files addObject:path];
    }
    if ([files count]) {
        // Reading a file's tags waits for its disk, so a reader thread does it.
        // The notice goes in whichever window the person is looking at. With
        // none on screen yet, the player the file will be shown in comes first.
        if (![fileWindow isVisible] && ![mini isVisible] && ![window isVisible]) [self showFilePlayer];
        NSWindow *shown=[fileWindow isVisible]?fileWindow:[mini isVisible]?mini:window;
        [LMLoad open:[files objectAtIndex:0] work:LMReadTracks context:files in:shown target:self action:@selector(tracksRead:)];
        return YES;
    }
    return opened;
}

- (void)importFolderPanel:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseFiles:NO];
    [panel setCanChooseDirectories:YES];
    [panel setAllowsMultipleSelection:NO];
    [panel setTitle:@"Import Music Folder"];
    if ([panel runModal] == NSOKButton) {
        [self readFolders:[NSArray arrayWithObject:[panel filename]] then:@selector(folderImported:)];
    }
}

// A large library, or one on a slow drive, takes a while: a reader thread reads it.
static id LMReadFolders(NSString *first, id context, LMDiskAsk *ask) {
    (void)first;
    NSMutableArray *read=[NSMutableArray array];
    for (NSString *folder in [context objectForKey:@"folders"]) {
        NSDictionary *one=[LMLibraryStore readDirectory:folder except:[context objectForKey:@"known"] ask:ask];
        if ([ask isCancelled]) return nil;
        if (one) [read addObject:one];
    }
    return read;
}
static id LMReadSongs(NSString *first, id context, LMDiskAsk *ask) {
    (void)first;
    return [LMLibraryStore readFiles:context ask:ask];
}
- (void)readFolders:(NSArray *)folders then:(SEL)then {
    if (![folders count]) return;
    NSSet *known=[NSSet setWithArray:[[library allTracks] valueForKey:@"path"]];
    [LMLoad open:[folders objectAtIndex:0] work:LMReadFolders
         context:[NSDictionary dictionaryWithObjectsAndKeys:folders,@"folders",known,@"known",nil]
              in:window target:self action:then];
}
- (NSUInteger)includeFolders:(LMLoad *)load {
    NSUInteger added=0;
    for (NSDictionary *one in [load result]) added+=[library includeRead:one];
    [self favoritesArrived];
    return added;
}
- (void)folderImported:(LMLoad *)load {
    if ([load isStopped]) return;
    NSString *name=[[load path] lastPathComponent];
    if (![[load result] count]) {
        [self showToast:[NSString stringWithFormat:@"Couldn’t open %@ · Check that its drive is plugged in",name]]; return;
    }
    NSUInteger added=[self includeFolders:load];
    [self showToast:added?[NSString stringWithFormat:added==1?@"Added %@ song from %@":@"Added %@ songs from %@",LMFormatInteger(added),name]:
        [NSString stringWithFormat:@"No new songs in %@",name]];
    [self reloadUI]; [self checkpointSoon];
}
// Favorites kept aside for songs that were not there take effect when they are.
- (void)favoritesArrived {
    for (NSString *path in [[awayFavorites copy] autorelease]) {
        LMTrack *track=[library trackForPath:path];
        if (track) { [track setFavorite:YES]; [awayFavorites removeObject:path]; }
    }
}
- (void)librarySongsRead:(LMLoad *)load {
    if ([load isStopped]) return;
    NSArray *read=[load result];
    [library includeRead:[NSDictionary dictionaryWithObject:read?:[NSArray array] forKey:@"tracks"]];
    [self favoritesArrived];
    // Nothing was queued before, and nothing has been since: the library is the queue.
    if (queueIsLibrary && !suspendedQueue && ![engine isPlaying] && ![history count]) {
        LMTrack *now=[engine currentTrack];
        [playbackQueue setArray:[library allTracks]]; [queueIDs removeAllObjects];
        for (NSUInteger j=0;j<[playbackQueue count];j++) [queueIDs addObject:newID()];
        NSUInteger at=now?[playbackQueue indexOfObjectIdenticalTo:now]:NSNotFound;
        queueIndex=at!=NSNotFound?(NSInteger)at:[playbackQueue count]?0:-1;
        if (!now && queueIndex==0) [engine loadTrack:[playbackQueue objectAtIndex:0] autoPlay:NO error:NULL];
    }
    [self reloadUI]; [self updatePlayer];
}

- (void)openAudioFilePanel:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseFiles:YES];
    [panel setCanChooseDirectories:NO];
    [panel setAllowsMultipleSelection:YES];
    [panel setTitle:@"Open Audio Files"];
    NSArray *types = [NSArray arrayWithObjects:@"flac", @"ogg", @"oga", @"opus", @"mp3", @"wav", @"aif", @"aiff", @"au", nil];
    if ([panel runModalForTypes:types] == NSOKButton) [self openURLs:[panel filenames]];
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
    if (suspendedQueue && activeSection==LMViewQueue) return;
    newPlaylistBarVisible=YES; [self layoutViews]; [window makeFirstResponder:newPlaylistField];
}
- (void)cancelNewPlaylist:(id)sender {
    [window makeFirstResponder:stageView];
    if (bookmarkTarget) {
        [bookmarkTarget release]; bookmarkTarget=nil;
        [newPlaylistField setStringValue:@""]; [newPlaylistField setToolTip:@"Playlist name"];
        [[newPlaylistField cell] setPlaceholderString:@"Playlist name"];
    }
    newPlaylistBarVisible=NO; [self layoutViews];
}
- (void)confirmNewPlaylist:(id)sender {
    if (!newPlaylistBarVisible) return;
    NSString *name=[[newPlaylistField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (bookmarkTarget) { [self saveBookmark:name]; return; }
    if (![name length] || [name hasPrefix:@"."] || [name containsString:@"/"]) {
        [self showToast:@"Choose a playlist name without a leading dot or slash"]; return;
    }
    LMPlaylist *pl=[library createPlaylistNamed:name];
    if (!pl) { [self showToast:@"Name taken or folder unavailable · Try another name"]; return; }
    if (selectedTrack && ![selectedTrack source] && !(suspendedQueue && activeSection==LMViewQueue)) [pl addTrack:selectedTrack];
    if (![library persistPlaylist:pl]) {
        [library deletePlaylist:pl]; [self showToast:@"Could not write playlist · Check permissions"]; return;
    }
    [self cancelNewPlaylist:nil]; [newPlaylistField setStringValue:@""];
    navigation=NO;
    [self selectPlaylist:pl]; [self showToast:@"Playlist created"];
}
- (void)addToPlaylist:(id)sender {
    if (![self allowed:@selector(addToPlaylist:)]) return;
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
    if (![self allowed:@selector(favorite:)]) return;
    if ([selectedTrack source]) { [self toggleSaved:sender]; return; }
    [selectedTrack setFavorite:![selectedTrack isFavorite]]; [self reloadUI];
}
- (void)rescanLibrary:(id)sender {
    [self readFolders:[[[library libraryRoots] copy] autorelease] then:@selector(libraryRescanned:)];
}
- (void)libraryRescanned:(LMLoad *)load {
    if ([load isStopped]) return;
    NSUInteger added=[self includeFolders:load];
    for (NSString *file in addedFiles) {
        if (![library trackForPath:file] && [library importSingleFile:file]) added++;
    }
    [self showToast:![[load result] count]?@"Couldn’t find your music · Check that its drive is plugged in":
        added?[NSString stringWithFormat:added==1?@"Found %@ new song":@"Found %@ new songs",LMFormatInteger(added)]:@"No new songs"];
    [self reloadUI]; [self checkpointSoon];
}
- (void)addCurrentFileToLibrary:(id)sender {
    if (![self allowed:@selector(addCurrentFileToLibrary:)]) return;
    NSString *path=[[engine currentTrack] path];
    LMTrack *track=[LMTrack trackFromFile:path];
    if (!track) { [self showToast:@"File unavailable · Restore it and try Add to Library again"]; return; }
    BOOL newPath=![addedFiles containsObject:path];
    if (newPath) [addedFiles addObject:path];
    if (![checkpoint flush:[self snapshot]]) {
        if (newPath) [addedFiles removeLastObject];
        [self showToast:@"Could not add to library · Check storage and try again"];
        return;
    }
    [library includeTrack:track];
    [self showToast:@"Added to Library"];
    if ([fileWindow isVisible]) [filePlayer refresh];
    [self reloadUI];
}
- (NSDictionary *)snapshot {
    [self rememberProgress];
    NSMutableArray *paths=[NSMutableArray array], *favorites=[NSMutableArray array], *draft=[NSMutableArray array];
    NSArray *savedQueue=suspendedQueue?suspendedQueue->tracks:playbackQueue;
    NSInteger savedIndex=suspendedQueue?suspendedQueue->index:queueIndex;
    double savedPosition=suspendedQueue?suspendedQueue->position:([engine currentTrack]?[engine positionSeconds]:pendingPosition);
    NSString *savedError=suspendedQueue?suspendedQueue->outputError:error;
    for (LMTrack *t in savedQueue) [paths addObject:[t path]];
    for (LMTrack *t in [library allTracks]) if ([t isFavorite]) [favorites addObject:[t path]];
    [favorites addObjectsFromArray:awayFavorites];
    if (dirtyTags && editing) {
        [draft addObject:[editing path]];
        for (int i=0;i<6;i++) [draft addObject:[fields[i] currentEditor]?[[fields[i] currentEditor] string]:[fields[i] stringValue]];
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:paths,@"queue",[listen snapshotIncluding:savedQueue],@"listen",[NSNumber numberWithInteger:savedIndex],@"index",
        [NSNumber numberWithDouble:savedPosition],@"time",[NSNumber numberWithFloat:[engine volume]],@"volume",
        [NSNumber numberWithBool:[engine isMuted]],@"mute",favorites,@"favorites",draft,@"tags",
        tagRevision?:@"",@"tagRevision",
        [NSArray arrayWithArray:[library libraryRoots]],@"roots",savedError?:@"",@"outputError",
        [NSArray arrayWithArray:addedFiles],@"addedFiles",
        [[[library playlists] valueForKey:@"filePath"] arrayByAddingObjectsFromArray:awayPlaylists],@"playlists",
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
    for (NSString *key in [NSArray arrayWithObjects:@"queue",@"tags",@"roots",@"favorites",@"playlists",@"addedFiles",nil]) {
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
    [library scanAtLaunch:root];
    for (NSString *dir in [state objectForKey:@"roots"]) [library scanAtLaunch:dir];
    for (NSString *file in [state objectForKey:@"addedFiles"]) {
        if (![file isAbsolutePath] || ![LMTrack isSupportedAudioPath:file] || [addedFiles containsObject:file]) continue;
        [addedFiles addObject:file];
        [library importSingleFile:file];
    }
    for (NSString *list in [state objectForKey:@"playlists"])
        if ([[NSFileManager defaultManager] fileExistsAtPath:list]) [library importPlaylistFile:list];
        else if (![awayPlaylists containsObject:list]) [awayPlaylists addObject:list];
    [listen restore:[state objectForKey:@"listen"]];
    NSArray *saved=[state objectForKey:@"queue"];
    NSInteger wanted=[[state objectForKey:@"index"] integerValue];
    NSUInteger index=0;
    for (NSString *file in saved) {
        LMTrack *t=[listen->catalog objectForKey:file]?:[library importSingleFile:file];
        if (!t && [file isAbsolutePath] && [LMTrack isSupportedAudioPath:file]) t=[LMTrack unavailableTrack:file];
        if (t) {
            if (index==wanted) queueIndex=[playbackQueue count];
            [playbackQueue addObject:t];
        }
        index++;
    }
    BOOL resume=queueIndex>=0;
    if (!saved) { [playbackQueue setArray:[library allTracks]]; queueIsLibrary=YES; }
    for (NSUInteger j=0;j<[playbackQueue count];j++) [queueIDs addObject:newID()];
    [awayFavorites setArray:[state objectForKey:@"favorites"]?:[NSArray array]];
    [self favoritesArrived];
    if ([[library unreadFiles] count])
        [LMLoad open:root work:LMReadSongs context:[[[library unreadFiles] copy] autorelease] in:window
              target:self action:@selector(librarySongsRead:)];
    if (state) {
        if ([state objectForKey:@"volume"]) [engine setVolume:[[state objectForKey:@"volume"] floatValue]];
        [engine setMuted:[[state objectForKey:@"mute"] boolValue]];
        if ([[state objectForKey:@"outputError"] length]) error=[[state objectForKey:@"outputError"] copy];
        [(LMWindow *)window restoreUtilityGeometry:[state objectForKey:@"geometry"]];
    }
    if ([playbackQueue count]) {
        if (!resume) queueIndex=0;
        pendingPosition=resume?[[state objectForKey:@"time"] doubleValue]:0;
        LMTrack *queued=[playbackQueue objectAtIndex:queueIndex];
        if ([[queued source] objectForKey:@"server"]) {
            [self showToast:@"Reconnect in Services to resume this queue"];
        } else if ([engine loadTrack:queued autoPlay:NO error:NULL]) {
            BOOL book=[[engine currentTrack] isBook];
            [engine setSpokenSpeed:book?listen->bookSpeed:listen->speed];
            if (resume && pendingPosition>0) [engine seekToSeconds:pendingPosition];
            if (book) resumeTime=pendingPosition;
            pendingPosition=0;
        }
    }
    NSString *view=[defaults stringForKey:@"StartView"];
    if ([view isEqual:@"songs"] || [view isEqual:@"inspector"]) activeSection=LMViewAllSongs;
    if ([view isEqual:@"services"]) activeSection=LMViewServices;
    if ([view isEqual:@"books"]) activeSection=LMViewBooks;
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
    if (activeSection==LMViewBooks) [self layoutViews];
    [bar refresh]; [self updateStatus];
    if ([fileWindow isVisible]) [filePlayer refresh];
    [self checkpointSoon];
    [sidebarView setNeedsDisplay:YES];
    [stageView setNeedsDisplay:YES]; LMAccessibilityCollectionDidChange(stageView);
    publishSession(bus,self);
    if ([engine isPlaying]) {
        if (!suspendedQueue && ![[engine currentTrack] source]) [listen played:[engine currentTrack]];
        if (!activity) {
            activity=[LMActivity begin:@"Listen playback" owner:self show:@selector(raisePlayer:) stop:@selector(pauseActivity:)];
            [activity setActivityKind:@"playback"];
            [activity setAppIdentifier:@"org.lumenstep.music"];
        }
    } else if (activity) {
        if (![self saveState]) { [self raisePlayer:nil]; }
        if ([mini isVisible]) [mini close];
        [activity finish]; activity=nil;
    }
}
- (void)pauseActivity:(id)sender { [engine pause]; }
- (void)resumeLibraryQueue:(id)sender {
    if (!suspendedQueue) return;
    LMSuspendedQueue *saved=suspendedQueue;
    suspendedQueue=nil;
    restoring=YES;
    [engine unload];
    [playbackQueue setArray:saved->tracks]; [queueIDs setArray:saved->ids];
    [history setArray:saved->history]; [future setArray:saved->future];
    queueIndex=saved->index; pendingPosition=saved->position; resumeTime=saved->bookResumeTime;
    shuffleEnabled=saved->shuffle; repeatMode=saved->repeat;
    [sleepUntil release]; sleepUntil=nil;
    [error release]; error=[saved->outputError copy];
    [saved release];
    [self clearToast];
    if (queueIndex>=0) {
        LMTrack *target=[playbackQueue objectAtIndex:queueIndex];
        NSString *remote=[[target source] objectForKey:@"server"];
        if (remote && ![remote isEqualToString:serverKey]) {
            [self showToast:@"Reconnect in Services to resume this queue"];
        } else {
            if (remote) [target setAccount:serverAccount];
            if ([engine loadTrack:target autoPlay:NO error:NULL]) {
                if ([target isSpoken]) [engine setSpokenSpeed:[target isBook]?listen->bookSpeed:listen->speed];
                if (pendingPosition>0) [engine seekToSeconds:pendingPosition];
                pendingPosition=0;
            }
        }
    }
    restoring=NO; generation++;
    [self showLibrary:nil];
    [self reloadUI]; [self updatePlayer];
}
- (void)raisePlayer:(id)sender {
    if (presentingFilePlayer) [self showFilePlayer];
    else [self showLibrary:sender];
}
- (void)showFilePlayer {
    BOOL visible=[fileWindow isVisible];
    if (!fileWindow) {
        filePlayer=[[[LMFilePlayer alloc] initWithOwner:self] autorelease];
        [filePlayer refresh];
        NSSize size=[filePlayer layout];
        NSRect frame=NSMakeRect(0,0,size.width,size.height);
        fileWindow=[[LMFilePlayerWindow alloc] initWithContentRect:frame
            styleMask:NSTitledWindowMask|NSClosableWindowMask|NSMiniaturizableWindowMask
            backing:NSBackingStoreBuffered defer:NO];
        [fileWindow setTitle:@"Listen"]; [fileWindow setReleasedWhenClosed:NO];
        [fileWindow setAcceptsMouseMovedEvents:YES]; [fileWindow setContentView:filePlayer];
        if (LMHeaderClass()) [LMHeaderClass() attachTo:filePlayer title:@"Listen"];
        [fileWindow setDelegate:self]; [fileWindow center];
    }
    [self hostTranscript]; [self sizeFilePlayer];
    [filePlayer refresh]; [self refreshTranscript];
    if ([fileWindow isMiniaturized]) [fileWindow deminiaturize:nil];
    [fileWindow makeKeyAndOrderFront:nil];
    if (!visible) [filePlayer focusPlayback];
    [window orderOut:nil];
    [[LMLifetime shared] retireWindow:window];
    if ([mini isVisible]) [mini close];
}
- (void)showLibrary:(id)sender {
    presentingFilePlayer=NO;
    if ([bar superview]!=surface) {
        [bar removeFromSuperview]; [surface addSubview:bar];
    }
    [self hostTranscript];
    if ([window isMiniaturized]) [window deminiaturize:nil];
    [window makeKeyAndOrderFront:nil]; [self layoutViews]; [window makeFirstResponder:stageView];
    [self refreshTranscript];
    if ([mini isVisible]) [mini close];
    if ([fileWindow isVisible] || [fileWindow isMiniaturized]) [fileWindow close];
}
- (void)closePlayer:(id)sender { [[NSApp keyWindow] performClose:sender]; }
- (BOOL)windowShouldClose:(id)owner {
    if (owner==serverWindow) return YES;
    if (![self saveState]) return NO;
    if (owner==window && worker && !transfer) [self cancelSource:nil];
    if (owner==fileWindow && worker && !transfer) [self cancelSource:nil];
    if (owner==mini && [engine isPlaying]) { [self performSelector:@selector(raisePlayer:) withObject:nil afterDelay:0]; return NO; }
    return YES;
}
- (void)windowWillClose:(NSNotification *)note {
    if ([note object]==fileWindow) { [filePlayer clearArtwork]; return; }
    if ([note object]==serverWindow) {
        [[serverForm fieldForKey:@"secret"] setStringValue:@""];
        return;
    }
    if ([note object]!=window) return;
    [serverWindow close];
    if (transfer) [self showTransfer:nil];
    if (suspendedQueue) { presentingFilePlayer=YES; return; }
    if (!activity) return;
    // Until the shell exports live jobs, leave a modeless controller reachable.
    if (!mini) {
        mini=[[MusicWindow alloc] initWithContentRect:NSMakeRect(0,0,420,132)
            styleMask:NSTitledWindowMask|NSClosableWindowMask backing:NSBackingStoreBuffered defer:NO];
        [mini setReleasedWhenClosed:NO]; [mini setTitle:@"Listen Activity"];
        [mini setDelegate:self]; [mini center];
    }
    [window makeFirstResponder:nil];
    [bar removeFromSuperview]; [[mini contentView] addSubview:bar];
    [bar setFrame:[[mini contentView] bounds]];
    [bar->prev setNextKeyView:bar->play]; [bar->play setNextKeyView:bar->next];
    [bar->next setNextKeyView:bar->repeat]; [bar->repeat setNextKeyView:bar->time];
    [bar->time setNextKeyView:bar->show]; [bar->show setNextKeyView:bar->shuffle];
    [bar->shuffle setNextKeyView:bar->prev];
    [mini makeKeyAndOrderFront:nil]; [mini makeFirstResponder:[bar->time isHidden]?(NSView *)bar->play:(NSView *)bar->time];
}
@end
