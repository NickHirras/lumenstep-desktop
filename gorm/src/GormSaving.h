// SPDX-License-Identifier: GPL-2.0-or-later
// Writes an interface so that a full disk, a pulled drive or another app never costs the
// person the version that was there.
#import <AppKit/AppKit.h>

@interface GormSaving : NSObject
// Changes whenever a file of the interface does. nil when there is none.
+ (NSString *)stampOfPath:(NSString *)path;
// Every file is written whole beside the one it replaces before the first is replaced.
+ (BOOL)write:(NSFileWrapper *)wrapper toPath:(NSString *)path error:(NSError **)error;
// Another app changed the interface after it was opened. YES once its version has been
// kept under another name.
+ (BOOL)keepOtherVersionOf:(NSString *)path error:(NSError **)error;
+ (NSError *)error:(NSString *)title because:(NSString *)reason;
@end
