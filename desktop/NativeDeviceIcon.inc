// SPDX-License-Identifier: GPL-2.0-or-later
// The picture beside a Bluetooth, cast or nearby device and what a cast device is called, in System Settings and in the shell.
// Flipped views only.

static void drawBluetoothRune(CGFloat cx, CGFloat cy, CGFloat s, NSColor *color) {
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:MAX(1.2, 1.5 * s)];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
    [p moveToPoint:NSMakePoint(cx - 3.6 * s, cy - 3.0 * s)];
    [p lineToPoint:NSMakePoint(cx + 3.6 * s, cy + 3.0 * s)];
    [p lineToPoint:NSMakePoint(cx, cy + 6.0 * s)];
    [p lineToPoint:NSMakePoint(cx, cy - 6.0 * s)];
    [p lineToPoint:NSMakePoint(cx + 3.6 * s, cy - 3.0 * s)];
    [p lineToPoint:NSMakePoint(cx - 3.6 * s, cy + 3.0 * s)];
    [color setStroke];
    [p stroke];
}

static void drawDeviceIcon(NSString *kind, CGFloat cx, CGFloat cy, CGFloat size, NSColor *color) {
    CGFloat s = size / 16.0;
    [NSGraphicsContext saveGraphicsState];
    [color setStroke];
    [color setFill];
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p setLineWidth:MAX(1.2, 1.5 * s)];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
    if ([kind isEqual:@"headphones"]) {
        [p appendBezierPathWithArcWithCenter:NSMakePoint(cx, cy - 0.5 * s) radius:5.0 * s startAngle:180 endAngle:360];
        [p stroke];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cx - 6.1 * s, cy - 0.5 * s, 2.7 * s, 5.6 * s) xRadius:1.2 * s yRadius:1.2 * s] fill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cx + 3.4 * s, cy - 0.5 * s, 2.7 * s, 5.6 * s) xRadius:1.2 * s yRadius:1.2 * s] fill];
    } else if ([kind isEqual:@"speaker"]) {
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cx - 4.6 * s, cy - 6.0 * s, 9.2 * s, 12.0 * s) xRadius:1.8 * s yRadius:1.8 * s] stroke];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 1.3 * s, cy - 3.8 * s, 2.6 * s, 2.6 * s)] fill];
        [p appendBezierPathWithOvalInRect:NSMakeRect(cx - 2.5 * s, cy - 0.2 * s, 5.0 * s, 5.0 * s)];
        [p stroke];
    } else if ([kind isEqual:@"keyboard"]) {
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cx - 6.4 * s, cy - 4.0 * s, 12.8 * s, 8.0 * s) xRadius:1.5 * s yRadius:1.5 * s] stroke];
        CGFloat kxs[] = {-3.8, -1.3, 1.3, 3.8};
        for (int i = 0; i < 4; i++)
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx + kxs[i] * s - 0.7 * s, cy - 2.0 * s, 1.4 * s, 1.4 * s)] fill];
        [p moveToPoint:NSMakePoint(cx - 3.4 * s, cy + 1.8 * s)];
        [p lineToPoint:NSMakePoint(cx + 3.4 * s, cy + 1.8 * s)];
        [p stroke];
    } else if ([kind isEqual:@"mouse"] || [kind isEqual:@"touchpad"]) {
        if ([kind isEqual:@"touchpad"]) {
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cx - 5.8 * s, cy - 4.4 * s, 11.6 * s, 8.8 * s) xRadius:1.6 * s yRadius:1.6 * s] stroke];
            [p moveToPoint:NSMakePoint(cx - 5.4 * s, cy + 1.8 * s)];
            [p lineToPoint:NSMakePoint(cx + 5.4 * s, cy + 1.8 * s)];
            [p moveToPoint:NSMakePoint(cx, cy + 1.8 * s)];
            [p lineToPoint:NSMakePoint(cx, cy + 4.2 * s)];
            [p stroke];
        } else {
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cx - 3.9 * s, cy - 5.8 * s, 7.8 * s, 11.6 * s) xRadius:3.9 * s yRadius:3.9 * s] stroke];
            [p moveToPoint:NSMakePoint(cx, cy - 3.5 * s)];
            [p lineToPoint:NSMakePoint(cx, cy - 0.8 * s)];
            [p stroke];
        }
    } else if ([kind isEqual:@"stylus"]) {
        // Angled pen barrel with collar seam and nib tip.
        [p moveToPoint:NSMakePoint(cx - 5.2 * s, cy + 5.2 * s)];
        [p lineToPoint:NSMakePoint(cx - 4.5 * s, cy + 1.8 * s)];
        [p lineToPoint:NSMakePoint(cx + 2.5 * s, cy - 5.2 * s)];
        [p lineToPoint:NSMakePoint(cx + 5.2 * s, cy - 2.5 * s)];
        [p lineToPoint:NSMakePoint(cx - 1.8 * s, cy + 4.5 * s)];
        [p closePath];
        [p stroke];
        NSBezierPath *collar = [NSBezierPath bezierPath];
        [collar setLineWidth:MAX(1.1, 1.35 * s)];
        [collar moveToPoint:NSMakePoint(cx + 0.7 * s, cy - 3.4 * s)];
        [collar lineToPoint:NSMakePoint(cx + 3.4 * s, cy - 0.7 * s)];
        [collar stroke];
    } else if ([kind isEqual:@"controller"]) {
        // Wide body with two grips, a pad on the left and two buttons on the right.
        [p moveToPoint:NSMakePoint(cx - 3.2 * s, cy - 3.8 * s)];
        [p lineToPoint:NSMakePoint(cx + 3.2 * s, cy - 3.8 * s)];
        [p curveToPoint:NSMakePoint(cx + 5.0 * s, cy + 4.4 * s)
          controlPoint1:NSMakePoint(cx + 6.2 * s, cy - 3.8 * s) controlPoint2:NSMakePoint(cx + 7.8 * s, cy + 4.4 * s)];
        [p curveToPoint:NSMakePoint(cx + 2.2 * s, cy + 2.0 * s)
          controlPoint1:NSMakePoint(cx + 3.8 * s, cy + 4.4 * s) controlPoint2:NSMakePoint(cx + 3.2 * s, cy + 2.0 * s)];
        [p lineToPoint:NSMakePoint(cx - 2.2 * s, cy + 2.0 * s)];
        [p curveToPoint:NSMakePoint(cx - 5.0 * s, cy + 4.4 * s)
          controlPoint1:NSMakePoint(cx - 3.2 * s, cy + 2.0 * s) controlPoint2:NSMakePoint(cx - 3.8 * s, cy + 4.4 * s)];
        [p curveToPoint:NSMakePoint(cx - 3.2 * s, cy - 3.8 * s)
          controlPoint1:NSMakePoint(cx - 7.8 * s, cy + 4.4 * s) controlPoint2:NSMakePoint(cx - 6.2 * s, cy - 3.8 * s)];
        [p closePath];
        [p moveToPoint:NSMakePoint(cx - 4.4 * s, cy - 0.9 * s)];
        [p lineToPoint:NSMakePoint(cx - 2.0 * s, cy - 0.9 * s)];
        [p moveToPoint:NSMakePoint(cx - 3.2 * s, cy - 2.1 * s)];
        [p lineToPoint:NSMakePoint(cx - 3.2 * s, cy + 0.3 * s)];
        [p stroke];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx + 1.7 * s, cy - 0.7 * s, 1.5 * s, 1.5 * s)] fill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx + 3.4 * s, cy - 2.3 * s, 1.5 * s, 1.5 * s)] fill];
    } else if ([kind isEqual:@"phone"]) {
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cx - 3.7 * s, cy - 6.0 * s, 7.4 * s, 12.0 * s) xRadius:1.4 * s yRadius:1.4 * s] stroke];
        [p moveToPoint:NSMakePoint(cx - 1.2 * s, cy + 3.7 * s)];
        [p lineToPoint:NSMakePoint(cx + 1.2 * s, cy + 3.7 * s)];
        [p stroke];
    } else if ([kind isEqual:@"computer"]) {
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cx - 5.8 * s, cy - 4.6 * s, 11.6 * s, 7.4 * s) xRadius:1.3 * s yRadius:1.3 * s] stroke];
        [p moveToPoint:NSMakePoint(cx - 6.8 * s, cy + 4.6 * s)];
        [p lineToPoint:NSMakePoint(cx + 6.8 * s, cy + 4.6 * s)];
        [p stroke];
    } else if ([kind isEqual:@"tv"]) {
        // Wide and on two feet, so it is not taken for a computer.
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cx - 6.8 * s, cy - 5.4 * s, 13.6 * s, 8.8 * s) xRadius:1.3 * s yRadius:1.3 * s] stroke];
        [p moveToPoint:NSMakePoint(cx - 3.2 * s, cy + 3.4 * s)];
        [p lineToPoint:NSMakePoint(cx - 4.4 * s, cy + 5.8 * s)];
        [p moveToPoint:NSMakePoint(cx + 3.2 * s, cy + 3.4 * s)];
        [p lineToPoint:NSMakePoint(cx + 4.4 * s, cy + 5.8 * s)];
        [p stroke];
    } else {
        drawBluetoothRune(cx, cy, s, color);
    }
    [NSGraphicsContext restoreGraphicsState];
}

// What a cast device is to the person choosing it. How it is reached is said only when another entry has
// the same name and kind: many TVs take both Google Cast and AirPlay.
static NSString *castDeviceKind(NSDictionary *device) {
    NSString *kind = [device objectForKey:@"kind"];
    return [kind isEqual:@"speaker"] ? @"Speaker" : [kind isEqual:@"computer"] ? @"Mac" : @"TV";
}
static NSString *castDeviceWords(NSDictionary *device, NSArray *devices) {
    NSString *kind = castDeviceKind(device), *name = [device objectForKey:@"name"], *how = [device objectForKey:@"protocolLabel"];
    for (NSDictionary *other in devices)
        if (other != device && [name length] && [how length] && [castDeviceKind(other) isEqual:kind]
            && [[other objectForKey:@"name"] caseInsensitiveCompare:name] == NSOrderedSame
            && ![[other objectForKey:@"protocolLabel"] isEqual:how])
            return [NSString stringWithFormat:@"%@ · %@", kind, how];
    return kind;
}
