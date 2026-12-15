// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenKit.h"
#import <GNUstepGUI/GSDisplayServer.h>
#include <X11/Xlib.h>
#include <X11/Xatom.h>

@interface GSDisplayServer (LumenHeaders)
- (void)moveToplevel:(int)win;
- (void)toggleMaximizeToplevel:(int)win;
- (void)showWindowMenu:(int)win atPoint:(NSPoint)point;
@end

// Keep the app's own controls above this drag surface. Custom-drawn controls
// can also reserve hit regions without knowing how the window is moved.
@interface NSView (LMHeaderHitTesting)
- (BOOL)ownsHeaderPoint:(NSPoint)point;
@end

@interface LumenHeader : NSView {
    BOOL hover;
    NSInteger pressed;
    NSMenu *commands;
    NSString *title;
    CGFloat menuX, caretX;
}
@end

@implementation LumenHeader
+ (void)attachTo:(NSView *)surface title:(NSString *)name menuX:(CGFloat)x {
    NSWindow *window=[surface window];
    Display *display=[GSCurrentServer() respondsToSelector:@selector(moveToplevel:)] ? NULL : XOpenDisplay(NULL);
    if (display) {
        const char role[]="lumen-unified";
        XChangeProperty(display,(Window)[window windowRef],XInternAtom(display,"WM_WINDOW_ROLE",False),
            XA_STRING,8,PropModeReplace,(const unsigned char *)role,sizeof(role)-1);
        XCloseDisplay(display);
    }
    LumenHeader *bar=[[[self alloc] initWithFrame:NSMakeRect(0,0,NSWidth([surface bounds]),59)] autorelease];
    [bar setAutoresizingMask:NSViewWidthSizable|NSViewMinYMargin];
    bar->title=[name copy];
    bar->menuX=x;
    bar->caretX=96+ceil([name sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(13,YES)
        forKey:NSFontAttributeName]].width);
    if ([NSApp mainMenu] && ![GSCurrentServer() respondsToSelector:@selector(moveToplevel:)]) {
        bar->commands=[[NSApp mainMenu] retain];
        [window setMenu:nil];
    }
    [surface addSubview:bar positioned:NSWindowBelow relativeTo:nil];
    [bar addTrackingRect:NSMakeRect(9,18,72,24) owner:bar userData:NULL assumeInside:NO];
    NSNotificationCenter *center=[NSNotificationCenter defaultCenter];
    [center addObserver:bar selector:@selector(focus:) name:NSWindowDidBecomeKeyNotification object:window];
    [center addObserver:bar selector:@selector(focus:) name:NSWindowDidResignKeyNotification object:window];
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [title release];
    [commands release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (NSView *)hitTest:(NSPoint)p {
    NSView *parent=[self superview];
    if ([parent respondsToSelector:@selector(ownsHeaderPoint:)] && [parent ownsHeaderPoint:p]) return nil;
    return [super hitTest:p];
}
- (void)focus:(NSNotification *)note {
    if (![[self window] isKeyWindow]) hover=NO;
    [self setNeedsDisplay:YES];
}
- (void)mouseEntered:(NSEvent *)event { hover=YES; [self setNeedsDisplay:YES]; }
- (void)mouseExited:(NSEvent *)event { hover=NO; [self setNeedsDisplay:YES]; }
- (void)drawRect:(NSRect)dirty {
    static NSString *names[]={@"close",@"iconify",@"max",@"menu"};
    BOOL key=[[self window] isKeyWindow];
    for (int i=0;i<4;i++) {
        NSString *name=names[i];
        if (i==2 && NSWidth([[self window] frame])>=NSWidth([[[self window] screen] frame])-2) name=@"max_toggled";
        NSString *path=[NSString stringWithFormat:@"%@/.local/share/themes/LumenStep/labwc/%@%@-%@.png",
            NSHomeDirectory(),name,hover && i<3?@"_hover":@"",key?@"active":@"inactive"];
        NSImage *image=[NSImage imageNamed:path];
        if (!image) {
            image=[[[NSImage alloc] initWithContentsOfFile:path] autorelease];
            [image setName:path];
        }
        [image drawInRect:NSMakeRect(i==3?menuX-12:9+24*i,18,24,24) fromRect:NSZeroRect
            operation:NSCompositeSourceOver fraction:1 respectFlipped:YES hints:nil];
    }
    LMLabel(title,91,21,menuX-99,13,YES,key?0x303c50:0x768294);
    if (commands) {
        CGFloat dy=[[self window] menu] ? -1.5 : 1.5;
        LMLine(caretX,30-dy,caretX+3,30+dy,0x637287,1.4);
        LMLine(caretX+3,30+dy,caretX+6,30-dy,0x637287,1.4);
    }
}

- (void)requestMove:(BOOL)move {
    GSDisplayServer *server=GSCurrentServer();
    if ([server respondsToSelector:@selector(moveToplevel:)]) {
        int win=(int)[[self window] windowNumber];
        if (move) [server moveToplevel:win];
        else [server toggleMaximizeToplevel:win];
        return;
    }
    Display *display=XOpenDisplay(NULL);
    if (!display) return;
    Window root=DefaultRootWindow(display);
    XEvent e={0};
    e.xclient.type=ClientMessage;
    e.xclient.window=(Window)[[self window] windowRef];
    e.xclient.format=32;
    e.xclient.message_type=XInternAtom(display,move?"_NET_WM_MOVERESIZE":"_NET_WM_STATE",False);
    long *data=e.xclient.data.l;
    if (move) {
        NSPoint p=[NSEvent mouseLocation];
        data[0]=p.x; data[1]=DisplayHeight(display,DefaultScreen(display))-p.y;
        data[2]=8; data[3]=1; data[4]=1;
    } else {
        data[0]=2;
        data[1]=XInternAtom(display,"_NET_WM_STATE_MAXIMIZED_HORZ",False);
        data[2]=XInternAtom(display,"_NET_WM_STATE_MAXIMIZED_VERT",False);
        data[3]=1;
    }
    XSendEvent(display,root,False,SubstructureRedirectMask|SubstructureNotifyMask,&e);
    XCloseDisplay(display);
}
- (NSInteger)button:(NSEvent *)event {
    NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
    if (p.y<17 || p.y>43) return 0;
    if (p.x>=9 && p.x<81) return 1+(int)(p.x-9)/24;
    if (fabs(p.x-menuX)<12) return 4;
    return commands && p.x>=86 && p.x<=caretX+10 ? 5 : 0;
}
- (void)mouseDown:(NSEvent *)event {
    pressed=[self button:event];
    if (pressed==4 && [GSCurrentServer() respondsToSelector:@selector(showWindowMenu:atPoint:)]) {
        pressed=-1;
        [GSCurrentServer() showWindowMenu:(int)[[self window] windowNumber] atPoint:[event locationInWindow]];
    }
    if (!pressed && [event clickCount]==2) [self requestMove:NO];
}
- (void)mouseDragged:(NSEvent *)event {
    if (!pressed) { pressed=-1; [self requestMove:YES]; }
}
- (void)mouseUp:(NSEvent *)event {
    if (pressed!=[self button:event]) return;
    // A geometry change can move the tracking rectangle away from a stationary pointer.
    if (pressed==2 || pressed==3) { hover=NO; [self setNeedsDisplay:YES]; }
    if (pressed==5) {
        NSWindow *window=[self window];
        [window setMenu:[window menu] ? nil : commands];
        [self setNeedsDisplay:YES];
        return;
    }
    switch (pressed) {
        case 1: [[self window] performClose:self]; break;
        case 2:
            // Let the compositor keep the live surface for dock restoration.
            if ([GSCurrentServer() respondsToSelector:@selector(moveToplevel:)])
                [GSCurrentServer() miniwindow:(int)[[self window] windowNumber]];
            else [[self window] miniaturize:self];
            break;
        case 3: [self requestMove:NO]; break;
        case 4: [NSTask launchedTaskWithLaunchPath:@"/usr/bin/wtype"
            arguments:[NSArray arrayWithObjects:@"-k",@"F13",nil]]; break;
    }
}
@end
