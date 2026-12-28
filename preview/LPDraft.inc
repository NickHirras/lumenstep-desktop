// SPDX-License-Identifier: GPL-2.0-or-later
// A draft contains editing instructions only. Imported annotations and pixels
// are always read from the exact source generation.
- (NSString *)draftName {
    gchar *digest = g_compute_checksum_for_string(G_CHECKSUM_SHA256,[filePath UTF8String],-1);
    NSString *name = [NSString stringWithFormat:@"%s.plist",digest];
    g_free(digest);
    return name;
}

- (NSDictionary *)draft {
    if (!dirty || isEncrypted) return [NSDictionary dictionary];
    NSMutableArray *pages = [NSMutableArray array];
    NSUInteger index = 0;
    for (LPPageState *page in pageStates) {
        NSMutableArray *marks = [NSMutableArray array];
        for (LPAnnotation *a in page->annotations) {
            if (a->fromSourcePDF) continue;
            NSMutableArray *points = [NSMutableArray array];
            for (NSValue *point in a->points) [points addObject:NSStringFromPoint([point pointValue])];
            [marks addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithInteger:a->tool], @"tool", NSStringFromRect(a->rect), @"rect",
                NSStringFromPoint(a->startPoint), @"start", NSStringFromPoint(a->endPoint), @"end",
                points, @"points", a->text ?: @"", @"text", [NSNumber numberWithInt:a->colorHex], @"ink",
                [NSNumber numberWithDouble:a->strokeWidth], @"width", [NSNumber numberWithDouble:a->opacity], @"opacity",
                a->pressures, @"pressure", nil]];
        }
        if ([marks count] || page->rotationDegrees || page->hasCrop || page->flipVertical || page->flipHorizontal)
            [pages addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithUnsignedInteger:index], @"index",
                [NSNumber numberWithInteger:page->rotationDegrees], @"rotation",
                [NSNumber numberWithBool:page->flipVertical], @"vertical",
                [NSNumber numberWithBool:page->flipHorizontal], @"horizontal",
                NSStringFromRect(page->hasCrop ? page->cropRect : NSZeroRect), @"crop", marks, @"annotations", nil]];
        index++;
    }
    return [NSDictionary dictionaryWithObjectsAndKeys:@"1", @"format", sourceVersion, @"source",
        pages, @"pages", [NSNumber numberWithFloat:adjustments.brightness], @"brightness",
        [NSNumber numberWithFloat:adjustments.contrast], @"contrast",
        [NSNumber numberWithFloat:adjustments.saturation], @"saturation",
        [NSNumber numberWithBool:adjustments.grayscale], @"gray",
        [NSNumber numberWithBool:adjustments.invert], @"invert", nil];
}

- (BOOL)restoreDraft:(NSDictionary *)draft {
    if (dirty || isEncrypted || ![draft isKindOfClass:[NSDictionary class]] ||
        ![[draft objectForKey:@"format"] isEqual:@"1"] ||
        ![[draft objectForKey:@"source"] isEqual:sourceVersion] ||
        ![[draft objectForKey:@"pages"] isKindOfClass:[NSArray class]]) return NO;
    NSMutableArray *restored = [[[NSMutableArray alloc] initWithArray:pageStates copyItems:YES] autorelease];
    LPImageAdjustments adj = LPDefaultAdjustments();
    @try {
        adj.brightness = [[draft objectForKey:@"brightness"] floatValue];
        adj.contrast = [[draft objectForKey:@"contrast"] floatValue];
        adj.saturation = [[draft objectForKey:@"saturation"] floatValue];
        adj.grayscale = [[draft objectForKey:@"gray"] boolValue];
        adj.invert = [[draft objectForKey:@"invert"] boolValue];
        if (!(fabs(adj.brightness)<=1 && fabs(adj.contrast)<=1 && fabs(adj.saturation)<=1)) return NO;
        for (NSDictionary *entry in [draft objectForKey:@"pages"]) {
            NSUInteger i = [[entry objectForKey:@"index"] unsignedIntegerValue];
            if (i >= pageCount) return NO;
            LPPageState *state = [restored objectAtIndex:i];
            state->rotationDegrees = [[entry objectForKey:@"rotation"] integerValue];
            if (state->rotationDegrees%90 || state->rotationDegrees<0 || state->rotationDegrees>270) return NO;
            state->flipHorizontal = [[entry objectForKey:@"horizontal"] boolValue];
            state->flipVertical = [[entry objectForKey:@"vertical"] boolValue];
            state->cropRect = NSRectFromString([entry objectForKey:@"crop"]);
            state->hasCrop = !NSIsEmptyRect(state->cropRect);
            NSSize size = [self sourceSizeForPage:i];
            if (state->hasCrop && !NSContainsRect(NSMakeRect(0,0,size.width,size.height),state->cropRect)) return NO;
            for (NSDictionary *mark in [entry objectForKey:@"annotations"]) {
                NSInteger t = [[mark objectForKey:@"tool"] integerValue];
                if (t<LPToolHighlight || t>LPToolFreehand) return NO;
                LPAnnotation *a = [LPAnnotation annotationWithTool:t page:i];
                a->uid = ++nextAnnotationUID;
                a->rect = NSRectFromString([mark objectForKey:@"rect"]);
                a->startPoint = NSPointFromString([mark objectForKey:@"start"]);
                a->endPoint = NSPointFromString([mark objectForKey:@"end"]);
                for (NSString *point in [mark objectForKey:@"points"])
                    [a->points addObject:[NSValue valueWithPoint:NSPointFromString(point)]];
                NSArray *pressure = [mark objectForKey:@"pressure"];
                if (pressure) {
                    if (t != LPToolFreehand || ![pressure isKindOfClass:[NSArray class]]
                        || ![pressure count] || [pressure count] != [a->points count]) return NO;
                    for (NSNumber *value in pressure)
                        if (![value isKindOfClass:[NSNumber class]] || !isfinite([value doubleValue])
                            || [value doubleValue] < 0 || [value doubleValue] > 1) return NO;
                    a->pressures = [pressure mutableCopy];
                }
                if (![[mark objectForKey:@"text"] isKindOfClass:[NSString class]]) return NO;
                [a->text release];
                a->text = [[mark objectForKey:@"text"] copy];
                a->colorHex = [[mark objectForKey:@"ink"] intValue];
                a->strokeWidth = [[mark objectForKey:@"width"] doubleValue];
                a->opacity = [[mark objectForKey:@"opacity"] doubleValue];
                [state->annotations addObject:a];
            }
        }
    } @catch (NSException *exception) { return NO; }
    [pageStates setArray:restored];
    adjustments = adj;
    dirty = YES;
    revision = ++nextRevision;
    [self invalidateAllCaches];
    return YES;
}
