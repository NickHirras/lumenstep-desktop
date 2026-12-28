// SPDX-License-Identifier: GPL-2.0-or-later
#import <Foundation/Foundation.h>

// Why a save was refused, in words for the status row.
extern NSString *const LEChangedOnDisk, *const LEMissingOnDisk;

// AppKit offsets are UTF-16 code units. The buffer always uses LF internally.
// Each piece indexes its own line breaks, so edits only rescan touched pieces.
@interface LEBuffer : NSMutableString
{
    NSMutableArray *_pieces;
    NSMutableData *_index;
    NSString *_encoding, *_eol, *_fingerprint;
}
@property(copy) NSString *encoding, *eol, *fingerprint;
// The file as it is on the disk now, in the form of -fingerprint. nil when it is not there.
+ (NSString *)fingerprintOfPath:(NSString *)path;
+ (NSArray *)encodings;
+ (instancetype)openPath:(NSString *)path error:(NSString **)error;
+ (instancetype)openPath:(NSString *)path encoding:(NSString *)name error:(NSString **)error;
- (BOOL)canEncode:(NSString *)name;
// Set fingerprint to nil only for an explicit Save As with replacement confirmed.
// An empty fingerprint requires a new destination, even after a save panel.
- (BOOL)savePath:(NSString *)path error:(NSString **)error;
- (BOOL)writeDraft:(NSString *)path error:(NSString **)error;
// Zero based. startOfLine: returns length for lines past EOF.
- (NSUInteger)lineAt:(NSUInteger)offset;
- (NSUInteger)startOfLine:(NSUInteger)line;
- (NSUInteger)lineCount;
@end
