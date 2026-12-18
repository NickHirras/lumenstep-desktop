// SPDX-License-Identifier: GPL-2.0-or-later
// Safe scientific expression parser, evaluator, memory, and history for Lumen Calculator.
#pragma once
#import <Foundation/Foundation.h>
#import "EMResponder.h"
#import "../kit/LumenCheckpoint.h"
enum { LMCalcExpressionLimit = 1024 };

@interface LMCalcHistoryItem : NSObject {
    NSString *expression;
    NSString *formattedResult;
    double value;
    AngleType angleType;
}
+ (id)itemWithExpression:(NSString *)expr result:(NSString *)res value:(double)val angleType:(AngleType)angle;
- (NSString *)expression;
- (NSString *)formattedResult;
- (double)value;
- (AngleType)angleType;
- (NSDictionary *)dictionaryRepresentation;
+ (id)itemFromDictionary:(NSDictionary *)dict;
@end

@interface LMCalcEngine : NSObject {
    EMResponder *responder;
    double lastAnswer;
    BOOL hasAnswer;
    double memoryValue;
    BOOL hasMemory;
    NSMutableArray *history;
    NSString *statePath;
    NSDictionary *sessionState;
    LMCheckpoint *checkpoint;
    BOOL managedSession;
    NSRange errorRange;
}

- (id)init;
- (id)initWithStatePath:(NSString *)path;

- (EMResponder *)responder;
- (AngleType)angleType;
- (void)setAngleType:(AngleType)type;
- (NSString *)angleLabel;

- (double)lastAnswer;
- (BOOL)hasAnswer;

// Safe expression evaluation (no shell/eval; bounded length and recursion depth).
- (BOOL)evaluateExpression:(NSString *)expr
                    result:(double *)outValue
                 formatted:(NSString **)outFormatted
                     error:(NSString **)outError
             recordHistory:(BOOL)record;

// UTF-16 range in the original input, zero-width at EOF, NSNotFound on success.
- (NSRange)errorRange;

// Convenience helper for live preview (never mutates history or lastAnswer).
- (NSString *)previewForExpression:(NSString *)expr;

// Returns the entire trimmed fragment or an empty string on rejection.
+ (NSString *)sanitizePastedText:(NSString *)raw;

// Format double cleanly without floating-point tail artifacts.
+ (NSString *)formatNumber:(double)value;
// Lossless numeric literal for continuing a calculation.
+ (NSString *)roundTripNumber:(double)value;
+ (NSString *)prettyExpression:(NSString *)expr;

// Memory operations
- (double)memoryValue;
- (BOOL)hasMemory;
- (void)memoryClear;
- (void)memoryAdd:(double)val;
- (void)memorySubtract:(double)val;
- (void)memoryStore:(double)val;

// History
- (NSArray *)history;
- (void)clearHistory;
- (BOOL)removeHistoryAtIndex:(NSUInteger)i;
// In-process undo retains the immutable tape entries, including evicted rows.
- (NSDictionary *)snapshot;
- (void)restoreSnapshot:(NSDictionary *)state;
// Controller-owned property list. Staging it does not save or affect undo.
- (NSDictionary *)sessionState;
- (void)setSessionState:(NSDictionary *)state;
- (NSString *)saveError;
- (LMCheckpoint *)checkpoint;
- (void)setManagedSession:(BOOL)managed;
- (void)enqueueSave;
- (void)saveState;
- (void)loadState;

@end
