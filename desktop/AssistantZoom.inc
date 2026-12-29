// SPDX-License-Identifier: GPL-2.0-or-later
// Reflow a conversation around a character identified by its card and local offset.
@interface AssistantZoomAnchor : NSObject {
@public
    NSString *key, *thread;
    NSView *view;
    AssistantLogText *output;
    AssistantDiffView *diff;
    LMTextAnchor outputAnchor;
    NSUInteger character;
    CGFloat displacement, scrollY;
}
@end

@implementation AssistantZoomAnchor
- (void)dealloc {
    [key release];
    [thread release];
    [view release];
    [output release];
    [diff release];
    [super dealloc];
}
@end

static NSRect assistantDiffLine(AssistantDiffView *diff, NSUInteger character) {
    NSLayoutManager *layout = [diff layoutManager];
    NSUInteger length = [[diff string] length];
    if (!length) return NSZeroRect;
    NSRange glyphs = [layout glyphRangeForCharacterRange:NSMakeRange(MIN(character, length - 1), 1)
                                   actualCharacterRange:NULL];
    if (!glyphs.length) return NSZeroRect;
    NSPoint origin = [diff textContainerOrigin];
    return NSOffsetRect([layout lineFragmentRectForGlyphAtIndex:glyphs.location effectiveRange:NULL], origin.x, origin.y);
}

static CGFloat assistantCharacterTop(AssistantFeedCard *card, NSUInteger index) {
    if (index >= [card->bodyStorage length]) return NSMinY(card->frame);
    NSRange glyphs = [card->bodyLayout glyphRangeForCharacterRange:NSMakeRange(index, 1) actualCharacterRange:NULL];
    if (!glyphs.length) return NSMinY(card->bodyRect);
    return NSMinY(card->bodyRect) +
        NSMinY([card->bodyLayout lineFragmentRectForGlyphAtIndex:glyphs.location effectiveRange:NULL]);
}

@interface AssistantWindowController (ReadingZoom)
- (BOOL)canZoomReading;
- (void)stepReadingZoom:(NSInteger)steps;
- (void)zoomReadingIn:(id)sender;
- (void)zoomReadingOut:(id)sender;
- (void)resetReadingZoom:(id)sender;
- (CGFloat)placeReadingZoomButtonBefore:(CGFloat)right palette:(LMPalette)palette;
- (void)zoomReadingTo:(CGFloat)scale point:(NSPoint)point phase:(NSInteger)phase;
@end

@implementation AssistantFeedView (ReadingZoom)
- (CGFloat)lumenZoomScale {
    AssistantWindowController *owner = (AssistantWindowController *)[[self window] delegate];
    return [owner canZoomReading] ? readingZoom : 0;
}

- (void)lumenSetZoom:(CGFloat)scale at:(NSPoint)point phase:(NSInteger)phase {
    AssistantWindowController *owner = (AssistantWindowController *)[[self window] delegate];
    [owner zoomReadingTo:scale point:point phase:phase];
}
@end

@implementation AssistantWindowController (ReadingZoom)
- (BOOL)canZoomReading {
    return ![feedDoc isHiddenOrHasHiddenAncestor] && ![window attachedSheet] && !LMWindowHasActiveSheet(window);
}

- (AssistantZoomAnchor *)readingAnchorAt:(NSPoint)point {
    AssistantZoomAnchor *anchor = [[[AssistantZoomAnchor alloc] init] autorelease];
    anchor->thread = [dictStr([self currentThread], @"id") copy];
    anchor->character = NSNotFound;
    NSRect visible = [[feedScroll contentView] documentVisibleRect];
    anchor->scrollY = NSMinY(visible);
    CGFloat top = point.y;
    AssistantFeedCard *nearest = nil;
    CGFloat distance = INFINITY;
    for (AssistantFeedCard *card in feedDoc->cards) {
        if (!card->key) continue;
        CGFloat gap = MAX(NSMinY(card->frame) - point.y, point.y - NSMaxY(card->frame));
        if (gap < distance) { nearest = card; distance = gap; }
        if (distance <= 0) break;
    }
    if (distance > 0) {
        for (NSString *key in work->placed) {
            NSView *view = [work->views objectForKey:key];
            if (!view) continue;
            NSRect row = [view frame];
            if (point.y < NSMinY(row) || point.y >= NSMaxY(row)) continue;
            anchor->key = [key copy];
            top = NSMinY(row);
            break;
        }
        for (AssistantCheckpointCard *card in [checkpointCards allValues]) {
            if (!NSPointInRect(point, [card frame])) continue;
            anchor->view = [card retain];
            top = NSMinY([card frame]);
            break;
        }
    }
    if (!anchor->key && !anchor->view && nearest) {
        AssistantFeedCard *card = nearest;
        anchor->key = [card->key copy];
        top = NSMinY(card->frame);
        if (point.y >= NSMinY(card->bodyRect) && point.y < NSMaxY(card->bodyRect) &&
            [card->bodyLayout numberOfGlyphs]) {
            NSPoint local = NSMakePoint(MAX(0, point.x - NSMinX(card->bodyRect)), point.y - NSMinY(card->bodyRect));
            NSUInteger glyph = [card->bodyLayout glyphIndexForPoint:local inTextContainer:card->bodyContainer];
            glyph = MIN(glyph, [card->bodyLayout numberOfGlyphs] - 1);
            anchor->character = [card->bodyLayout characterIndexForGlyphAtIndex:glyph];
            top = assistantCharacterTop(card, anchor->character);
        }
    }
    NSView *hit = [feedDoc hitTest:[feedDoc convertPoint:point toView:[feedDoc superview]]];
    if ([hit isKindOfClass:[AssistantLogText class]]) {
        anchor->output = [(AssistantLogText *)hit retain];
        anchor->outputAnchor = LMTextAnchorAtPoint(anchor->output, [hit convertPoint:point fromView:feedDoc]);
        NSScrollView *well = [hit enclosingScrollView];
        top = NSMinY([feedDoc convertRect:[well bounds] fromView:well]);
    } else if ([hit isKindOfClass:[AssistantDiffView class]]) {
        anchor->diff = [(AssistantDiffView *)hit retain];
        NSPoint local = [hit convertPoint:point fromView:feedDoc];
        NSPoint origin = [anchor->diff textContainerOrigin];
        NSLayoutManager *layout = [anchor->diff layoutManager];
        NSUInteger glyph = [layout glyphIndexForPoint:NSMakePoint(MAX(0, local.x - origin.x), MAX(0, local.y - origin.y))
                                       inTextContainer:[anchor->diff textContainer]];
        if (glyph < [layout numberOfGlyphs]) {
            anchor->character = [layout characterIndexForGlyphAtIndex:glyph];
            top = NSMinY([feedDoc convertRect:assistantDiffLine(anchor->diff, anchor->character) fromView:hit]);
        }
    }
    anchor->displacement = top - anchor->scrollY;
    return anchor;
}

- (NSPoint)readingZoomPoint {
    NSRect visible = [[feedScroll contentView] documentVisibleRect];
    if (feedDoc->selRange.length) {
        NSUInteger index = NSMaxRange(feedDoc->selRange) - 1;
        for (AssistantFeedCard *card in feedDoc->cards) {
            if (!NSLocationInRange(index, card->transcriptRange)) continue;
            NSUInteger character = index - card->transcriptRange.location;
            CGFloat y = assistantCharacterTop(card, character);
            if (y >= NSMinY(visible) && y < NSMaxY(visible)) {
                NSRange glyphs = [card->bodyLayout glyphRangeForCharacterRange:NSMakeRange(character, 1) actualCharacterRange:NULL];
                if (glyphs.length) {
                    NSRect rect = [card->bodyLayout boundingRectForGlyphRange:glyphs inTextContainer:card->bodyContainer];
                    return NSMakePoint(NSMidX(rect) + NSMinX(card->bodyRect), NSMidY(rect) + NSMinY(card->bodyRect));
                }
            }
            break;
        }
    }
    return NSMakePoint(NSMidX(visible), NSMidY(visible));
}

- (void)restoreReadingAnchor:(AssistantZoomAnchor *)anchor {
    if (![anchor->thread isEqual:dictStr([self currentThread], @"id")]) return;
    CGFloat y = anchor->scrollY;
    if ([anchor->view superview] == feedDoc)
        y = NSMinY([anchor->view frame]) - anchor->displacement;
    if (anchor->diff && anchor->character != NSNotFound && [anchor->diff isDescendantOf:feedDoc]) {
        y = NSMinY([feedDoc convertRect:assistantDiffLine(anchor->diff, anchor->character) fromView:anchor->diff])
            - anchor->displacement;
    } else if ([anchor->output isDescendantOf:feedDoc]) {
        LMTextRestore(anchor->output, &anchor->outputAnchor);
        NSScrollView *well = [anchor->output enclosingScrollView];
        y = NSMinY([feedDoc convertRect:[well bounds] fromView:well]) - anchor->displacement;
    } else if (anchor->key) {
        NSRect frame = [self frameForKey:anchor->key];
        if (!NSIsEmptyRect(frame)) y = NSMinY(frame) - anchor->displacement;
        if (anchor->character != NSNotFound) {
            for (AssistantFeedCard *card in feedDoc->cards) {
                if (![card->key isEqual:anchor->key]) continue;
                y = assistantCharacterTop(card, anchor->character) - anchor->displacement;
                break;
            }
        }
    }
    NSClipView *clip = [feedScroll contentView];
    CGFloat end = MAX(0, NSHeight([feedDoc frame]) - NSHeight([clip bounds]));
    [clip scrollToPoint:NSMakePoint(0, MAX(0, MIN(end, y)))];
    [feedScroll reflectScrolledClipView:clip];
}

- (void)applyReadingZoom:(CGFloat)scale anchor:(AssistantZoomAnchor *)anchor {
    if (fabs(scale - 1) < 1e-9) scale = 1;
    if (scale == feedDoc->readingZoom) return;
    feedDoc->readingZoom = scale;
    if ([feedDoc isHiddenOrHasHiddenAncestor]) return;
    readingZoomAnchor = [anchor retain];
    [self layoutInterface];
    [self rebuildFeedFromThread:[self currentThread]];
    [self restoreReadingAnchor:readingZoomAnchor];
    [readingZoomAnchor release]; readingZoomAnchor = nil;
    [self feedClipBoundsChanged:nil];
    [feedDoc->reading placeNote];
}

- (void)commitReadingZoom {
    CGFloat scale = feedDoc->readingZoom;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults doubleForKey:AssistantReadingZoomKey] != scale)
        [defaults setDouble:scale forKey:AssistantReadingZoomKey];
    AssistantAppDelegate *app = (AssistantAppDelegate *)[NSApp delegate];
    for (AssistantWindowController *other in [[app->controllers copy] autorelease]) {
        if (other == self || other->feedDoc->readingZoom == scale) continue;
        [other applyReadingZoom:scale anchor:[other readingAnchorAt:[other readingZoomPoint]]];
    }
}

- (void)zoomReadingTo:(CGFloat)scale point:(NSPoint)point phase:(NSInteger)phase {
    BOOL available = [self canZoomReading];
    if (phase == LMZoomBegin && available) {
        [pinchZoomAnchor release];
        pinchZoomAnchor = [[self readingAnchorAt:point] retain];
        pinchStartScale = feedDoc->readingZoom;
    } else if (phase == LMZoomStep && available && !pinchZoomAnchor) {
        [self applyReadingZoom:LMZoomTextScale(scale) anchor:[self readingAnchorAt:point]];
        [self commitReadingZoom];
    } else if (pinchZoomAnchor && phase != LMZoomBegin && phase != LMZoomStep) {
        BOOL sameThread = [pinchZoomAnchor->thread isEqual:dictStr([self currentThread], @"id")];
        BOOL cancelled = phase == LMZoomCancel || !available || !sameThread;
        [self applyReadingZoom:cancelled ? pinchStartScale : LMZoomTextScale(scale)
                        anchor:sameThread ? pinchZoomAnchor : [self readingAnchorAt:[self readingZoomPoint]]];
        if (cancelled || phase == LMZoomEnd) {
            [pinchZoomAnchor release]; pinchZoomAnchor = nil;
            if (!cancelled) [self commitReadingZoom];
        }
    }
}

- (void)stepReadingZoom:(NSInteger)steps {
    if (![self canZoomReading]) return;
    CGFloat scale = steps ? LMZoomBySteps(feedDoc->readingZoom, steps) : 1;
    [self zoomReadingTo:scale point:[self readingZoomPoint] phase:LMZoomStep];
}

- (void)zoomReadingIn:(id)sender { [self stepReadingZoom:1]; }
- (void)zoomReadingOut:(id)sender { [self stepReadingZoom:-1]; }
- (void)resetReadingZoom:(id)sender { [self stepReadingZoom:0]; }

- (CGFloat)placeReadingZoomButtonBefore:(CGFloat)right palette:(LMPalette)palette {
    BOOL shown = ![feedDoc isHiddenOrHasHiddenAncestor] && feedDoc->readingZoom != 1;
    if (!shown && [window firstResponder] == readingZoomButton)
        [window makeFirstResponder:[feedDoc isHiddenOrHasHiddenAncestor] ? nil : feedDoc];
    [readingZoomButton setHidden:!shown];
    if (!shown) return right;
    NSString *percent = LMZoomLabel(feedDoc->readingZoom);
    NSString *label = [NSString stringWithFormat:@"Reset reading zoom, currently %@", percent];
    [readingZoomButton configure:label label:percent selected:NO palette:palette];
    [readingZoomButton setToolTip:label];
    CGFloat width = MAX(LMSizeTarget, LMStableTextWidth(@"888%", LMTypeActionSize, LMTypeSemiBoldWeight) + 2 * LMSpace3);
    right -= width + LMSpace2;
    [readingZoomButton setFrame:NSMakeRect(right, 5, width, LMSizeTarget)];
    return right;
}
@end
