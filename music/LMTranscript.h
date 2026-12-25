// SPDX-License-Identifier: GPL-2.0-or-later
// Which local audio a transcript covers, its phrases, and saved quotes.
#pragma once
#import "LMModels.h"

// One local file, or one chapter of it. A book can span several files, so times
// in the file and on the player's clock differ by `partStart`.
@interface LMTranscriptScope : NSObject {
@public
    LMTrack *track;
    NSString *file, *chapter;
    double start, length;   // The slice of the file. A zero length reads to its end.
    double partStart;
}
// The track, or the chapter of a book at this position. Nil for live radio and
// for anything that is not stored on this computer.
+ (LMTranscriptScope *)scopeForTrack:(LMTrack *)track at:(double)seconds;
- (BOOL)covers:(LMTranscriptScope *)other;
- (NSString *)title;        // "Harbor Dawn", or "The Lightkeeper · The crossing"
- (NSString *)byline;
- (NSString *)kind;         // Track, Episode or Chapter
- (NSArray *)helperArguments;
// Phrases on the player's clock: `start` and `end` in seconds, and `text`.
- (NSArray *)phrasesFromReport:(NSDictionary *)report;
- (NSData *)helperInputForPhrases:(NSArray *)phrases;
@end

// The file that plays at this position, or nil when the audio is remote.
NSString *LMLocalAudioPath(LMTrack *track, double seconds);
// Where this file starts on the track's clock, or -1 when it is not part of it.
double LMStartOfFileInTrack(NSString *file, LMTrack *track);

NSString *LMTranscriptClock(double seconds);
NSUInteger LMPhraseAt(NSArray *phrases, double seconds);
NSIndexSet *LMPhrasesMatching(NSArray *phrases, NSString *query);
// Text that is safe to share: without addresses, tokens or passwords.
NSString *LMShareableText(NSString *text);

NSString *LMQuoteMarkdown(LMTranscriptScope *scope, NSArray *phrases);
// Writes a new private file and returns its path.
NSString *LMSaveQuote(LMTranscriptScope *scope, NSArray *phrases);
