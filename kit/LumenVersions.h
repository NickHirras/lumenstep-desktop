// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <Foundation/Foundation.h>

// Use a dedicated private directory per profile and account. Calls are
// synchronous and serialized per object, including across processes.
@interface LMVersions : NSObject {
    NSString *_directory;
}
- (instancetype)initAt:(NSString *)directory;

// Newest first. Rows contain id (NSString), date (NSDate) and reason
// (NSString). An empty array means no versions. nil means unavailable.
- (NSArray *)versionsFor:(NSString *)key error:(NSString **)error;
- (NSDictionary *)contentsFor:(NSString *)key version:(NSString *)identifier error:(NSString **)error;

// Unified timeline combining app-captured versions with read-only local
// File History snapshots of the same canonical path ($LUMEN_HISTORY_DIR,
// defaulting to ~/.history; mapped against $LUMEN_HISTORY_SOURCE or Home).
// Symlinks, missing files and consecutive identical snapshots are skipped.
// Passing nil or a path outside Home returns app versions (or an empty array).
- (NSArray *)versionsFor:(NSString *)key filePath:(NSString *)path error:(NSString **)error;
- (NSData *)dataFor:(NSString *)key version:(NSString *)identifier filePath:(NSString *)path error:(NSString **)error;
- (NSDictionary *)contentsFor:(NSString *)key version:(NSString *)identifier filePath:(NSString *)path error:(NSString **)error;

// Submit the previous durable contents before a changed save. YES includes
// duplicates and coalesced automatic saves. On NO keep both copies intact.
- (BOOL)preserve:(NSDictionary *)propertyList forKey:(NSString *)key reason:(NSString *)reason
       automatic:(BOOL)automatic error:(NSString **)error;
- (BOOL)clear:(NSString *)key error:(NSString **)error;
- (BOOL)clear:(NSString *)key matching:(NSArray *)reviewedMetadata error:(NSString **)error;

// Prefer a stable model ID. For files, resolve the key with the original
// fingerprint, then bind that key to the new fingerprint after replacement.
// Use the same canonical absolute path and a revision including file identity.
- (NSString *)keyForPath:(NSString *)path fingerprint:(NSString *)stamp error:(NSString **)error;
- (BOOL)bindKey:(NSString *)key toPath:(NSString *)path fingerprint:(NSString *)stamp error:(NSString **)error;
@end
