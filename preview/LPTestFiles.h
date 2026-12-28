// SPDX-License-Identifier: GPL-2.0-or-later
// Damaged PDFs for the tests.
#import <Foundation/Foundation.h>

static NSData *pdfOf(NSArray *objects) {
    NSMutableString *body = [NSMutableString stringWithString:@"%PDF-1.7\n"], *table = [NSMutableString string];
    for (NSUInteger i = 0; i < [objects count]; i++) {
        [table appendFormat:@"%010lu 00000 n \n", (unsigned long)[body length]];
        [body appendFormat:@"%lu 0 obj\n%@\nendobj\n", (unsigned long)i + 1, [objects objectAtIndex:i]];
    }
    [body appendFormat:@"xref\n0 %lu\n0000000000 65535 f \n%@trailer<</Size %lu/Root 1 0 R>>\nstartxref\n%lu\n%%%%EOF\n",
        (unsigned long)[objects count] + 1, table, (unsigned long)[objects count] + 1, (unsigned long)[body length]];
    return [body dataUsingEncoding:NSASCIIStringEncoding];
}

// The first page would take years to draw or read. The second says Harbor.
static NSData *endlessPDF(void) {
    NSMutableArray *bomb = [NSMutableArray arrayWithObjects:@"<</Type/Catalog/Pages 2 0 R>>",
        @"<</Type/Pages/Kids[3 0 R 18 0 R]/Count 2>>",
        @"<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 200]/Contents 4 0 R/Resources<</XObject<</F 5 0 R>>>>>>",
        @"<</Length 12>>stream\n/F Do /F Do \nendstream", nil];
    for (int i = 5; i < 17; i++)
        [bomb addObject:[NSString stringWithFormat:@"<</Type/XObject/Subtype/Form/BBox[0 0 200 200]/Resources<</XObject<</F %d 0 R>>>>"
            "/Length 48>>stream\n/F Do /F Do /F Do /F Do /F Do /F Do /F Do /F Do \nendstream", i + 1]];
    [bomb addObject:@"<</Type/XObject/Subtype/Form/BBox[0 0 200 200]/Length 12>>stream\n0 0 9 9 re f\nendstream"];
    [bomb addObject:@"<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 200]/Contents 19 0 R/Resources<</Font<</A 20 0 R>>>>>>"];
    [bomb addObject:@"<</Length 37>>stream\nBT /A 12 Tf 20 100 Td (Harbor) Tj ET \nendstream"];
    [bomb addObject:@"<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>"];
    return pdfOf(bomb);
}
