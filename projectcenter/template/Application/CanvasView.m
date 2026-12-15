#import "CanvasView.h"
#import <LumenStep/LumenKit.h>

@implementation CanvasView

- (BOOL)isFlipped { return YES; }

- (void)drawRect:(NSRect)dirty
{
    NSRect card = NSInsetRect([self bounds], 40, 60);
    LMFill([self bounds], 0xf3f6fa, 0);
    LMFill(card, 0xffffff, 14);
    LMLabel(@"Hello, PROJECTNAME", NSMinX(card) + 32, NSMinY(card) + 40, 400, 22, YES, 0x242c39);
    LMLabel([NSString stringWithFormat:@"Clicked %ld times", (long)count],
        NSMinX(card) + 32, NSMinY(card) + 80, 400, 14, NO, 0x697488);
}

- (void)mouseDown:(NSEvent *)event
{
    count++;
    [self setNeedsDisplay:YES];
}

@end
