// SPDX-License-Identifier: GPL-2.0-or-later
#import "ChartView.h"
#import <LumenStep/LumenKit.h>

static const CGFloat Left = 52, Right = 20, Top = 26, Bottom = 34;
static const double Ceiling = 6;

static NSString *clockTime(double hour)
{
    int minutes = (int)round(hour * 60) % 1440;
    return [NSString stringWithFormat:@"%02d:%02d", minutes / 60, minutes % 60];
}

@implementation ChartView

- (id)initWithFrame:(NSRect)frame
{
    if ((self = [super initWithFrame:frame])) probe = 9.5;
    return self;
}

- (void)dealloc
{
    [station release];
    [super dealloc];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

- (void)setStation:(TideStation *)value day:(NSInteger)number
{
    [value retain];
    [station release];
    station = value;
    day = number;
    [self setNeedsDisplay:YES];
}

- (NSPoint)pointForHour:(double)hour level:(double)level
{
    NSSize size = [self bounds].size;
    return NSMakePoint(Left + (size.width - Left - Right) * hour / 24,
        Top + (size.height - Top - Bottom) * (1 - level / Ceiling));
}

- (void)drawGrid
{
    CGFloat width = NSWidth([self bounds]);
    for (int metres = 0; metres <= Ceiling; metres += 2) {
        CGFloat y = [self pointForHour:0 level:metres].y;
        LMFill(NSMakeRect(Left, y, width - Left - Right, 1), 0xe2e9f1, 0);
        LMLabel([NSString stringWithFormat:@"%d m", metres], 16, y - 8, 34, 11, NO, 0x697488);
    }
    for (int hour = 0; hour <= 24; hour += 6) {
        CGFloat x = [self pointForHour:hour level:0].x;
        LMLabel([NSString stringWithFormat:@"%02d:00", hour], MIN(x - 16, width - 44),
            NSHeight([self bounds]) - 25, 40, 11, NO, 0x697488);
    }
}

- (void)drawRect:(NSRect)dirty
{
    LMFill([self bounds], 0xffffff, 12);
    [self drawGrid];

    NSBezierPath *curve = [NSBezierPath bezierPath];
    NSBezierPath *water = [NSBezierPath bezierPath];
    [water moveToPoint:[self pointForHour:0 level:0]];
    for (double hour = 0; hour <= 24; hour += .2) {
        NSPoint p = [self pointForHour:hour level:[station levelAtHour:hour day:day]];
        if (hour == 0) [curve moveToPoint:p];
        else [curve lineToPoint:p];
        [water lineToPoint:p];
    }
    [water lineToPoint:[self pointForHour:24 level:0]];
    [water closePath];
    [[LMColor(0x2d9cdb) colorWithAlphaComponent:.16] setFill];
    [water fill];
    [curve setLineWidth:2.5];
    [LMColor(0x1272ce) setStroke];
    [curve stroke];

    for (NSDictionary *turn in [station turnsForDay:day]) {
        double hour = [[turn objectForKey:@"Hour"] doubleValue];
        double level = [[turn objectForKey:@"Level"] doubleValue];
        NSPoint p = [self pointForHour:hour level:level];
        LMFill(NSMakeRect(p.x - 4, p.y - 4, 8, 8), 0x1272ce, 4);
        LMLabel(clockTime(hour), p.x - 16,
            [[turn objectForKey:@"High"] boolValue] ? p.y - 23 : p.y + 8, 44, 11, YES, 0x2c3b52);
    }

    double level = [station levelAtHour:probe day:day];
    NSPoint p = [self pointForHour:probe level:level];
    LMFill(NSMakeRect(p.x, Top, 1, NSHeight([self bounds]) - Top - Bottom), 0xf08a4b, 0);
    LMFill(NSMakeRect(p.x - 5, p.y - 5, 10, 10), 0xf08a4b, 5);
    NSRect tag = NSMakeRect(MIN(p.x + 10, NSWidth([self bounds]) - 118), Top - 14, 104, 24);
    LMFill(tag, 0x2c3b52, 7);
    LMLabel([NSString stringWithFormat:@"%@  %.2f m", clockTime(probe), level],
        NSMinX(tag) + 10, NSMinY(tag) + 4, 92, 11, YES, 0xffffff);
}

- (void)readEvent:(NSEvent *)event
{
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    double hour = (p.x - Left) / (NSWidth([self bounds]) - Left - Right) * 24;
    probe = MAX(0, MIN(24, hour));
    [self setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent *)event { [self readEvent:event]; }
- (void)mouseDragged:(NSEvent *)event { [self readEvent:event]; }

@end
