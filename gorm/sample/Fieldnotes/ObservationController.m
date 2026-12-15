// SPDX-License-Identifier: GPL-2.0-or-later
#import "ObservationController.h"

@implementation ObservationController

static NSString *quoted(NSString *value) {
    value = [value stringByReplacingOccurrencesOfString:@"\"" withString:@"\"\""];
    return [NSString stringWithFormat:@"\"%@\"", value];
}

// Each observation becomes one line of ~/Documents/Observations.csv.
- (IBAction)saveObservation:(id)sender
{
    NSString *folder = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"];
    NSString *path = [folder stringByAppendingPathComponent:@"Observations.csv"];
    NSString *log = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];

    if ([[speciesField stringValue] length] == 0) {
        [statusLabel setStringValue:@"Enter a species first."];
        return;
    }
    if (log == nil && [[NSFileManager defaultManager] fileExistsAtPath:path]) {
        [statusLabel setStringValue:@"Cannot read Observations.csv. No changes saved."];
        return;
    }
    if (log == nil) log = @"Species,Location,Observer,Count,Habitat,Review,Notes\n";
    NSArray *values = [NSArray arrayWithObjects:
        quoted([speciesField stringValue]), quoted([locationField stringValue]),
        quoted([observerField stringValue]), [NSString stringWithFormat:@"%d", [countField intValue]],
        quoted([habitatMenu titleOfSelectedItem]), [reviewBox state] == NSOnState ? @"yes" : @"no",
        quoted([notesView string]), nil];
    log = [log stringByAppendingFormat:@"%@\n", [values componentsJoinedByString:@","]];

    [[NSFileManager defaultManager] createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
    if ([log writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL])
        [statusLabel setStringValue:[NSString stringWithFormat:@"Saved %@.", [speciesField stringValue]]];
    else
        [statusLabel setStringValue:@"The observation could not be saved."];
}

- (IBAction)clearForm:(id)sender
{
    [speciesField setStringValue:@""];
    [locationField setStringValue:@""];
    [countField setStringValue:@"1"];
    [notesView setString:@""];
    [reviewBox setState:NSOffState];
    [habitatMenu selectItemAtIndex:0];
    [statusLabel setStringValue:@""];
    [[speciesField window] makeFirstResponder:speciesField];
}
@end
