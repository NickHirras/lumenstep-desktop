// SPDX-License-Identifier: LGPL-2.1-or-later
// Emoji and supplementary characters in the text system, without a Markdown view.
#import <AppKit/AppKit.h>

#define CHECK(test) do { if (!(test)) { \
    NSLog(@"glyphs-test.m:%d: %s", __LINE__, #test); exit(1); } } while (0)

static NSTextStorage *storage;
static NSLayoutManager *layout;
static NSTextContainer *container;

static NSFont *font(NSString *name, CGFloat size)
{
    NSFont *font = [NSFont fontWithName:name size:size];
    CHECK(font); // a nil font would raise and wait in an alert panel
    return font;
}

static NSUInteger drawnGlyphs(NSString *text)
{
    [storage beginEditing];
    [storage replaceCharactersInRange:NSMakeRange(0,[storage length]) withString:text];
    [storage setAttributes:[NSDictionary dictionaryWithObject:font(@"GoogleSansFlex-Regular",16)
        forKey:NSFontAttributeName] range:NSMakeRange(0,[storage length])];
    [storage endEditing];
    return [layout numberOfGlyphs];
}

static CGFloat width(void)
{
    [layout glyphRangeForTextContainer:container];
    return NSWidth([layout usedRectForTextContainer:container]);
}

// Inked or colored pixels. Text is black on white, so a "?" or an outline has no color.
static NSBitmapImageRep *drawn(NSString *text, NSString *face, CGFloat alpha)
{
    NSRect bounds = NSMakeRect(0,0,80,40);
    NSImage *image = [[[NSImage alloc] initWithSize:bounds.size] autorelease];
    [image lockFocus];
    [[NSColor whiteColor] setFill];
    NSRectFill(bounds);
    [text drawAtPoint:NSMakePoint(4,4) withAttributes:[NSDictionary dictionaryWithObjectsAndKeys:
        font(face,20), NSFontAttributeName,
        [NSColor colorWithCalibratedWhite:0 alpha:alpha], NSForegroundColorAttributeName, nil]];
    [image unlockFocus];
    return [NSBitmapImageRep imageRepWithData:[image TIFFRepresentation]];
}

static NSUInteger pixels(NSString *text, CGFloat alpha, BOOL colored)
{
    NSBitmapImageRep *bitmap = drawn(text,@"GoogleSansFlex-Regular",alpha);
    NSUInteger found = 0;
    for (NSInteger y = 0; y < [bitmap pixelsHigh]; y++) for (NSInteger x = 0; x < [bitmap pixelsWide]; x++) {
        NSColor *c = [[bitmap colorAtX:x y:y] colorUsingColorSpaceName:NSDeviceRGBColorSpace];
        CGFloat r = [c redComponent], g = [c greenComponent], b = [c blueComponent];
        CGFloat low = MIN(r,MIN(g,b));
        if (colored ? MAX(r,MAX(g,b)) - low > .3 : low < .9) found++;
    }
    return found;
}

// Whether two texts look the same in a face, as every missing character did when it was drawn as "?".
static BOOL alike(NSString *one, NSString *other, NSString *face)
{
    return [[drawn(one,face,1) TIFFRepresentation] isEqual:[drawn(other,face,1) TIFFRepresentation]];
}

// The last inked column of text drawn at two pixels to a unit, as a window on a dense display draws it.
static NSInteger lastInk(NSString *text, CGFloat x, NSFont *face)
{
    NSImage *image = [[[NSImage alloc] initWithSize:NSMakeSize(900,40)] autorelease];
    [image lockFocus];
    [[NSColor whiteColor] setFill];
    NSRectFill(NSMakeRect(0,0,900,40));
    NSAffineTransform *twice = [NSAffineTransform transform];
    [twice scaleBy:2];
    [twice concat];
    [text drawAtPoint:NSMakePoint(x,2) withAttributes:[NSDictionary dictionaryWithObjectsAndKeys:
        face, NSFontAttributeName, [NSColor blackColor], NSForegroundColorAttributeName, nil]];
    [image unlockFocus];
    NSBitmapImageRep *bitmap = [NSBitmapImageRep imageRepWithData:[image TIFFRepresentation]];
    for (NSInteger column = [bitmap pixelsWide] - 1; column >= 0; column--)
        for (NSInteger row = 0; row < [bitmap pixelsHigh]; row++)
            if ([[[bitmap colorAtX:column y:row] colorUsingColorSpaceName:NSDeviceRGBColorSpace] redComponent] < .5)
                return column;
    return -1;
}

int main(int argc, char **argv)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    [NSApplication sharedApplication];
    storage = [NSTextStorage new];
    layout = [NSLayoutManager new];
    container = [[NSTextContainer alloc] initWithContainerSize:NSMakeSize(4000,4000)];
    [storage addLayoutManager:layout];
    [layout addTextContainer:container];

    // Write the sample first, so a failed check leaves a picture behind.
    if (argc > 1 && argv[1][0] == '/') {
        NSString *sample = @"LumenStep Wave 5 is out 🚀\n\n🎙️ Push-to-talk voice prompts\n📎 Type @ to hand over files\n"
            @"📋 Super+V clipboard\n📖 Super+/ offline word lookup\n🛠️ JSON → real .gorm UI files\n"
            @"👍🏽 👩‍💻 👨‍👩‍👧‍👦 🇯🇵 1️⃣ ❤️ ✅ ⚠️ ✓ © 𝒳 𠮷";
        NSImage *image = [[NSImage alloc] initWithSize:NSMakeSize(760,420)];
        [image lockFocus];
        [[NSColor colorWithCalibratedWhite:.18 alpha:1] setFill];
        NSRectFill(NSMakeRect(0,0,760,420));
        NSString *fonts[] = { @"GoogleSansFlex-Regular", @"GeistMono-Regular" };
        for (int i = 0; i < 2; i++)
            [sample drawInRect:NSMakeRect(12+375*i,10,370,400) withAttributes:[NSDictionary dictionaryWithObjectsAndKeys:
                font(fonts[i], i ? 15 : 18), NSFontAttributeName,
                [NSColor whiteColor], NSForegroundColorAttributeName, nil]];
        [image unlockFocus];
        NSBitmapImageRep *bitmap = [NSBitmapImageRep imageRepWithData:[image TIFFRepresentation]];
        [[bitmap representationUsingType:NSPNGFileType properties:nil]
            writeToFile:[NSString stringWithUTF8String:argv[1]] atomically:NO];
    }

    CHECK(drawnGlyphs(@"a🚀b") == 3);
    CHECK([layout characterIndexForGlyphAtIndex:2] == 3);
    CHECK(pixels(@"🚀",1,YES) > 60 && pixels(@"✅",1,YES) > 60 && pixels(@"?",1,YES) == 0);
    CHECK(pixels(@"🚀",.2,YES) < pixels(@"🚀",1,YES) / 2);

    // One glyph each: selector, skin tone, joiners, flag, keycap, tag sequence.
    NSString *single[] = { @"🎙️", @"❤️", @"👍🏽", @"👩‍💻", @"👨‍👩‍👧‍👦", @"🇯🇵", @"1️⃣", @"🏳️‍🌈", @"🤷‍♂️", @"👩‍❤️‍👨", @"❤️‍🔥",
                           @"🏴󠁧󠁢󠁳󠁣󠁴󠁿" };
    drawnGlyphs(@"🚀");
    CGFloat one = width();
    CHECK(one > 16 && one < 24);
    for (size_t i = 0; i < sizeof(single)/sizeof(single[0]); i++) {
        drawnGlyphs(single[i]);
        if (width() != one) { NSLog(@"%@ is %g wide, not %g",single[i],width(),one); return 1; }
        CHECK(pixels(single[i],1,NO) > 100); // some are gray, such as the family
    }

    // Text stays text, and ligatures still come from GNUstep.
    CHECK(pixels(@"✓ © 1",1,YES) == 0);
    CHECK(pixels(@"❤︎",1,YES) == 0);
    NSUInteger plain = drawnGlyphs(@"office → 12");
    CHECK(drawnGlyphs(@"🚀office → 12") == plain + 1);

    // Symbols the interface and code fonts lack come from another font, in any order. A character that no
    // font has still shows a mark, and never "?".
    NSString *faces[] = { @"GoogleSansFlex-Regular", @"GoogleSansFlex-Bold", @"GeistMono-Regular" };
    NSMutableArray *unknown = [NSMutableArray array];
    for (size_t f = 0; f < sizeof(faces)/sizeof(faces[0]); f++) {
        CHECK(alike(@"?",@"?",faces[f]) && !alike(@"?",@"a",faces[f]));
        for (NSString *mark in [@"✓ ✔ ✗ ● ○ ▸ ▾ ▲ ▼ ◀ ▶ ← → ↑ ↓ ⌘ ⌥ ⌫ ⋯ ☐ ☑ ★ ☆ ■ □ ♥ π ∞ � א ก"
                componentsSeparatedByString:@" "])
            if (alike(mark,@"?",faces[f])) [unknown addObject:[NSString stringWithFormat:@"%@ in %@",mark,faces[f]]];
        unichar none = 0xf8fe;
        NSString *nowhere = [NSString stringWithCharacters:&none length:1];
        if (alike(nowhere,@"?",faces[f])) [unknown addObject:[@"U+F8FE in " stringByAppendingString:faces[f]]];
        CHECK(!alike(nowhere,@"",faces[f]));
    }
    if ([unknown count]) { NSLog(@"Drawn as “?”: %@",[unknown componentsJoinedByString:@", "]); return 1; }
    CHECK(drawnGlyphs(@"a✓b") == 3 && [layout characterIndexForGlyphAtIndex:2] == 2);

    // A color change inside a cluster must not split it.
    drawnGlyphs(@"x👩‍💻y");
    CGFloat whole = width();
    [storage addAttribute:NSForegroundColorAttributeName value:[NSColor redColor] range:NSMakeRange(3,2)];
    CHECK(width() == whole);

    // Edits beside a cluster reshape it, forward and back.
    drawnGlyphs(@"a👍");
    CGFloat thumb = width();
    [storage replaceCharactersInRange:NSMakeRange(3,0) withString:@"🏽"];
    CHECK(width() == thumb && [layout glyphAtIndex:1] != NSNullGlyph);
    NSGlyph toned = [layout glyphAtIndex:1];
    [storage deleteCharactersInRange:NSMakeRange(3,2)];
    CHECK(width() == thumb && [layout glyphAtIndex:1] != toned);
    drawnGlyphs(@"🇯🇵🇫🇷 end");
    CGFloat flags = width();
    [storage deleteCharactersInRange:NSMakeRange(0,4)];
    CHECK(fabs(width() - (flags - one)) < 1.5);

    // Text keeps its layout at twice the scale. The layout counts advances in whole pixels at one to a unit.
    // Drawn larger the font is hinted again, and a letter that followed its neighbors' new advances would
    // drift from where it was laid out: the fortieth is where it would be alone.
    NSString *bars = [@"" stringByPaddingToLength:40 withString:@"|" startingAtIndex:0];
    NSString *spaced[] = { @"GeistMono-Regular", @"GoogleSansFlex-Regular" };
    for (int f = 0; f < 2; f++) for (CGFloat size = 12; size <= 15; size++) {
        NSFont *face = font(spaced[f],size);
        NSInteger together = lastInk(bars,4,face), alone = lastInk(@"|",4 + 39 * [face advancementForGlyph:'|'].width,face);
        if (together < 0 || together != alone) {
            NSLog(@"%@ %g: the fortieth letter ends at %ld, not %ld",spaced[f],size,(long)together,(long)alone);
            return 1;
        }
    }

    // Long runs are generated in pieces.
    NSMutableString *many = [NSMutableString string];
    for (int i = 0; i < 3000; i++) [many appendString:@"👩‍💻"];
    drawnGlyphs(many);
    [layout glyphRangeForTextContainer:container];
    CHECK(NSHeight([layout usedRectForTextContainer:container]) < 500);

    [pool drain];
    puts("Verified color emoji, joined clusters, edits and text fallback.");
    return 0;
}
