// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <Foundation/Foundation.h>

// Only a private Recorder capture can own moments. The selected objects
// themselves may be pasted, shared or linked into another note.
NSString *LNAudioURI(NSDictionary *note);
double LNAudioMoment(NSDictionary *note, NSArray *ids); // earliest, or -1
NSArray *LNLinkAudio(NSArray *library, NSString *key, NSArray *ids, double seconds);

// Main thread. The owner receives -jobMessage: and must call -stop before
// switching notes or closing. Recorder owns the actual transport and audio.
@interface LNAudio : NSObject {
    id owner;
    NSString *uri;
    NSOperationQueue *queue;
    NSUInteger generation;
    double position, duration, sampled;
    BOOL playing, starting;
}
- (id)initWithOwner:(id)target;
- (void)playURI:(NSString *)source at:(double)seconds; // -1 resumes
- (void)pause;
- (void)skip:(double)seconds; // relative, preserving paused state
- (void)stop;
- (BOOL)isPlaying;
- (double)positionForURI:(NSString *)source; // -1 until confirmed
@end
