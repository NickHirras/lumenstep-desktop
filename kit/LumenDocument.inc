// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenDocument.h"
@implementation LMDocumentViewState
- (id)init {
    if ((self = [super init])) viewID = [[[NSUUID UUID] UUIDString] copy];
    return self;
}
- (void)dealloc {
    [viewID release];
    [windowID release];
    [geometry release];
    [super dealloc];
}
- (void)applyEdit:(NSRange)range replacementLength:(NSUInteger)length {
    selection = LMSelectionAfterEdit(selection,range,length);
    if (base) base = LMOffsetAfterEdit(base,range,length,YES);
    if (anchored) viewportAnchor = LMOffsetAfterEdit(viewportAnchor,range,length,YES);
}
- (void)placeInWindow:(NSString *)identifier index:(NSUInteger)index
             selected:(BOOL)selected geometry:(NSDictionary *)frame {
    if (identifier != windowID) { [windowID release]; windowID = [identifier copy]; }
    if (frame != geometry) { [geometry release]; geometry = [frame copy]; }
    tabIndex = index;
    selectedInWindow = selected;
}
- (NSDictionary *)viewState {
    NSMutableDictionary *state = [NSMutableDictionary dictionary];
    [state setObject:viewID forKey:@"viewID"];
    [state setValue:windowID forKey:@"windowID"];
    [state setValue:geometry forKey:@"geometry"];
    [state setObject:[NSNumber numberWithUnsignedInteger:tabIndex] forKey:@"tabIndex"];
    [state setObject:[NSNumber numberWithBool:selectedInWindow] forKey:@"selected"];
    [state setObject:NSStringFromRange(selection) forKey:@"selection"];
    [state setObject:NSStringFromPoint(scroll) forKey:@"scroll"];
    [state setObject:[NSNumber numberWithUnsignedInteger:base] forKey:@"base"];
    if (anchored) {
        [state setObject:[NSNumber numberWithUnsignedInteger:viewportAnchor] forKey:@"anchor"];
        [state setObject:[NSNumber numberWithDouble:viewportInset] forKey:@"inset"];
    }
    return state;
}
- (void)restoreViewState:(NSDictionary *)state length:(NSUInteger)length {
    NSString *identifier = [state objectForKey:@"viewID"];
    if ([identifier isKindOfClass:[NSString class]] && [identifier length] == 36) {
        identifier = [identifier copy];
        [viewID release];
        viewID = identifier;
    }
    id group = [state objectForKey:@"windowID"], frame = [state objectForKey:@"geometry"];
    [self placeInWindow:[group isKindOfClass:[NSString class]] ? group : nil
                  index:[[state objectForKey:@"tabIndex"] unsignedIntegerValue]
               selected:[[state objectForKey:@"selected"] boolValue]
               geometry:[frame isKindOfClass:[NSDictionary class]] ? frame : nil];
    selection = NSRangeFromString([state objectForKey:@"selection"] ?: @"{0, 0}");
    selection.location = MIN(selection.location,length);
    selection.length = MIN(selection.length,length-selection.location);
    scroll = NSPointFromString([state objectForKey:@"scroll"] ?: @"{0, 0}");
    base = MIN([[state objectForKey:@"base"] unsignedIntegerValue],length);
    anchored = [state objectForKey:@"anchor"] != nil;
    viewportAnchor = MIN([[state objectForKey:@"anchor"] unsignedIntegerValue],length);
    viewportInset = [[state objectForKey:@"inset"] doubleValue];
}
@end
