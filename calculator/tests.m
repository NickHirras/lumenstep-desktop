// SPDX-License-Identifier: GPL-2.0-or-later
#import <Foundation/Foundation.h>
#import "EMResponder.h"
#import "LMCalcViews.h"
#import "LMCalcEngine.h"
#include <float.h>
#include <math.h>
#include <sys/stat.h>
#include <stdio.h>
#include <stdlib.h>

static int gPass = 0;
static int gFail = 0;

static void checkBool(BOOL cond, const char *desc) {
    if (cond) {
        gPass++;
    } else {
        gFail++;
        fprintf(stderr, "FAIL: %s\n", desc);
    }
}

static void checkNear(double got, double want, double eps, const char *desc) {
    if (!isnan(got) && !isinf(got) && fabs(got - want) <= eps) {
        gPass++;
    } else {
        gFail++;
        fprintf(stderr, "FAIL: %s (got %.12g, want %.12g)\n", desc, got, want);
    }
}

static void checkEval(LMCalcEngine *eng, NSString *expr, double want, double eps, const char *desc) {
    double val = 0.0;
    NSString *fmt = nil;
    NSString *err = nil;
    BOOL ok = [eng evaluateExpression:expr result:&val formatted:&fmt error:&err recordHistory:YES];
    if (!ok) {
        gFail++;
        fprintf(stderr, "FAIL: %s (expr='%s' error='%s')\n", desc, [expr UTF8String], err ? [err UTF8String] : "none");
        return;
    }
    checkNear(val, want, eps, desc);
}

static void checkFail(LMCalcEngine *eng, NSString *expr, const char *desc) {
    double val = 0.0;
    NSString *fmt = nil;
    NSString *err = nil;
    BOOL ok = [eng evaluateExpression:expr result:&val formatted:&fmt error:&err recordHistory:NO];
    if (!ok && [err length] > 0) {
        gPass++;
    } else {
        gFail++;
        fprintf(stderr, "FAIL: %s (expected error for '%s', got ok=%d val=%.12g)\n",
                desc, [expr UTF8String], ok, val);
    }
}

static void checkFault(LMCalcEngine *eng, NSString *expr, NSUInteger location, NSUInteger length) {
    NSString *error = nil;
    BOOL ok = [eng evaluateExpression:expr result:NULL formatted:NULL error:&error recordHistory:NO];
    checkBool(!ok && [error length] && NSEqualRanges([eng errorRange], NSMakeRange(location, length)),
              [[NSString stringWithFormat:@"error range in '%@'", expr] UTF8String]);
}

static void testEngineInput(void) {
    LMCalcEngine *eng = [[[LMCalcEngine alloc] initWithStatePath:nil] autorelease];
    checkEval(eng, @"1e-16", 1e-16, 0, "tiny literal survives");
    checkBool([[LMCalcEngine formatNumber:[eng lastAnswer]] isEqual:@"1e-16"], "tiny display");
    checkEval(eng, @"ans * 1e16", 1, 0, "tiny answer survives chaining");
    checkEval(eng, @"1 / 1e-16", 1e16, 0, "tiny denominator is nonzero");
    checkEval(eng, @"(1e-8 * 1e-8) * 1e16", 1, 1e-15, "tiny intermediate survives");
    [eng setAngleType:RADIAN];
    checkEval(eng, @"sin(1e-16)*1e16", 1, 1e-15, "preserve tiny radian sine");
    checkEval(eng, @"asin(1e-16)*1e16", 1, 1e-15, "preserve tiny arcsine");
    [eng setAngleType:DEGREE];
    checkEval(eng, @"cos(90)", 0, 0, "exact axis cosine");
    checkEval(eng, @"sin(180)", 0, 0, "exact axis sine");
    double samples[] = { 1.0 / 3, -M_PI, 1.0000000000000002, DBL_MAX, DBL_MIN, DBL_TRUE_MIN };
    for (NSUInteger i = 0; i < sizeof(samples) / sizeof(samples[0]); i++)
        checkEval(eng, [LMCalcEngine roundTripNumber:samples[i]], samples[i], 0, "lossless numeric literal");

    checkFault(eng, @"  π × √(4) + * 2", 13, 1);
    checkFault(eng, @"π + bad(2)", 4, 3);
    checkFault(eng, @"1 + √(-1)", 4, 1);
    checkFault(eng, @"π ÷ (1-1)", 2, 1);
    checkFault(eng, @"2² + 1e309", 5, 5);
    checkFault(eng, @"2 + ", 4, 0);
    checkFault(eng, @"1+😀", 2, 2);
    checkEval(eng, @"2+2", 4, 0, "valid after syntax error");
    checkBool([eng errorRange].location == NSNotFound, "success resets error location");

    NSString *longText = [@"1" stringByPaddingToLength:1025 withString:@"2" startingAtIndex:0];
    NSString *expanded = [@"π" stringByPaddingToLength:513 withString:@"π" startingAtIndex:0];
    NSArray *invalid = [NSArray arrayWithObjects:@"2²", @"12:34", @"12\n34", @"1\t2", @"2;3",
        @"1😀2", @"1\u200B2", longText, expanded, nil];
    for (NSString *text in invalid)
        checkBool(![[LMCalcEngine sanitizePastedText:text] length], "reject whole invalid paste");
    checkBool([[LMCalcEngine sanitizePastedText:@"  nCr(10,3) × π ÷ √(4)\n"]
        isEqual:@"nCr(10,3) × π ÷ √(4)"], "preserve valid paste including argument comma");
}

static void testCheckpoint(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [[NSProcessInfo processInfo] globallyUniqueString]];
    NSString *path = [dir stringByAppendingPathComponent:@"calculator.plist"];
    LMCalcEngine *eng = [[[LMCalcEngine alloc] initWithStatePath:path] autorelease];
    [eng setAngleType:RADIAN];
    checkEval(eng, @"1/3", 1.0/3, 0, "first tape entry");
    [eng setAngleType:GRADIENT];
    checkEval(eng, @"1e-16", 1e-16, 0, "second tape entry");
    NSDictionary *before = [eng snapshot];
    NSDictionary *ui = [NSDictionary dictionaryWithObject:@"π + 5" forKey:@"expression"];
    [eng setSessionState:ui];
    LMCalcEngine *prior = [[[LMCalcEngine alloc] initWithStatePath:path] autorelease];
    checkBool(![prior sessionState] && [[eng snapshot] isEqual:before], "session staging skips disk and undo");
    checkBool(![eng removeHistoryAtIndex:2] && [eng removeHistoryAtIndex:0], "remove only valid row");
    LMCalcEngine *after = [[[LMCalcEngine alloc] initWithStatePath:path] autorelease];
    LMCalcHistoryItem *row = [[after history] firstObject];
    checkBool([[after history] count] == 1 && [row angleType] == RADIAN && [row value] == 1.0/3 &&
              [after lastAnswer] == 1e-16 && [after angleType] == GRADIENT, "removal preserves Ans and angles");
    [eng restoreSnapshot:before];
    checkBool([[eng history] count] == 2 && [[eng sessionState] isEqual:ui], "undo leaves session alone");

    struct stat st;
    checkBool(!stat([path fileSystemRepresentation], &st) && (st.st_mode & 0777) == 0600, "private checkpoint");
    NSData *old = [NSData dataWithContentsOfFile:path];
    checkBool(!chmod([dir fileSystemRepresentation], 0500), "make checkpoint directory read-only");
    [eng memoryStore:1.0/3];
    checkBool([[eng saveError] length] && [eng hasMemory] &&
              [old isEqual:[NSData dataWithContentsOfFile:path]], "write failure keeps edits and prior file");
    chmod([dir fileSystemRepresentation], 0700);
    [eng saveState];
    LMCalcEngine *retry = [[[LMCalcEngine alloc] initWithStatePath:path] autorelease];
    checkBool(![eng saveError] && [retry memoryValue] == 1.0/3 && [[retry sessionState] isEqual:ui] &&
              [[retry history] count] == 2, "retry commits session and exact memory");

    NSMutableDictionary *bad = [NSMutableDictionary dictionaryWithDictionary:[eng snapshot]];
    [bad setObject:[NSArray array] forKey:@"hasAnswer"];
    [bad setObject:@"oops" forKey:@"memoryValue"];
    [bad setObject:[NSNumber numberWithInt:99] forKey:@"angleType"];
    [bad setObject:@"invalid" forKey:@"sessionState"];
    NSMutableDictionary *badRow = [NSMutableDictionary dictionaryWithDictionary:[row dictionaryRepresentation]];
    [badRow setObject:[NSArray array] forKey:@"value"];
    [bad setObject:[NSArray arrayWithObjects:@"wrong", badRow, [row dictionaryRepresentation], nil]
            forKey:@"history"];
    checkBool([bad writeToFile:path atomically:YES], "write legacy checkpoint with malformed fields");
    LMCalcEngine *partial = [[[LMCalcEngine alloc] initWithStatePath:path] autorelease];
    checkBool(![partial hasMemory] && ![partial hasAnswer] && [partial angleType] == DEGREE &&
              ![partial sessionState] && [[partial history] count] == 1, "keep only valid legacy data");
    [@"{ history = (" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    LMCalcEngine *broken = [[[LMCalcEngine alloc] initWithStatePath:path] autorelease];
    checkBool(![broken hasAnswer] && ![[broken history] count], "truncated plist loads safely");
    [fm removeItemAtPath:dir error:NULL];
}

int main(void) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];

    // 1. Upstream EdenMath EMResponder tests + safety fixes
    EMResponder *em = [[[EMResponder alloc] init] autorelease];
    [em newDigit:1];
    [em newDigit:2];
    [em operation:ADD_OP];
    [em newDigit:3];
    [em newDigit:0];
    [em enter];
    checkNear([em getCurrentValue], 42.0, 1e-12, "EMResponder 12 + 30 = 42");

    [em setCurrentValue:-8.0];
    [em cubed_root];
    checkNear([em getCurrentValue], -2.0, 1e-12, "EMResponder cbrt(-8) = -2");

    [em setCurrentValue:5.0];
    [em factorial];
    checkNear([em getCurrentValue], 120.0, 1e-12, "EMResponder 5! = 120");

    [em setCurrentValue:10.0];
    [em operation:DIVIDE_OP];
    [em setCurrentValue:0.0];
    [em enter];
    checkBool([em lastError] != nil, "EMResponder division by zero reports error");

    [em setCurrentValue:10.0];
    [em operation:MOD_OP];
    [em setCurrentValue:0.0];
    [em enter];
    checkBool([em lastError] != nil, "EMResponder modulo by zero reports error");

    [em setAngleType:DEGREE];
    [em setCurrentValue:30.0];
    [em sine];
    checkNear([em getCurrentValue], 0.5, 1e-12, "EMResponder sin(30 deg) = 0.5");

    // 2. LMCalcEngine safe expression parser tests
    NSString *tmpState = @"/tmp/lumen-calc-test-state.plist";
    [[NSFileManager defaultManager] removeItemAtPath:tmpState error:NULL];
    LMCalcEngine *eng = [[[LMCalcEngine alloc] initWithStatePath:tmpState] autorelease];

    checkEval(eng, @"2 + 3 * 4", 14.0, 1e-12, "precedence 2 + 3 * 4 = 14");
    checkEval(eng, @"(2 + 3) * 4", 20.0, 1e-12, "parentheses (2 + 3) * 4 = 20");
    checkEval(eng, @"2^3^2", 512.0, 1e-12, "right-associative power 2^3^2 = 512");
    checkEval(eng, @"-3^2", -9.0, 1e-12, "unary minus vs power -3^2 = -9");
    checkEval(eng, @"(-3)^2", 9.0, 1e-12, "parenthesized negative power (-3)^2 = 9");
    checkEval(eng, @"2pi", 2.0 * M_PI, 1e-12, "implicit multiplication 2pi");
    checkEval(eng, @"3(4+5)", 27.0, 1e-12, "implicit multiplication 3(4+5) = 27");
    checkEval(eng, @"sin(30) + sqrt(16) × 3", 12.5, 1e-12, "unicode mul + trig + sqrt");
    checkEval(eng, @"ans * 2", 25.0, 1e-12, "ans reference = 25");
    checkEval(eng, @"5! + 10%", 132, 1e-12, "postfix factorial and percent");
    // A percentage that is added or taken away is a part of what is there.
    checkEval(eng, @"200+10%", 220, 0, "a tenth more");
    checkEval(eng, @"80-25%", 60, 0, "a quarter less");
    checkEval(eng, @"100+10%+10%", 121, 1e-12, "percentages follow each other");
    checkEval(eng, @"200*10%", 20, 0, "ten percent of 200");
    checkEval(eng, @"50+10%*2", 50.2, 1e-12, "a percentage in a product stays a number");
    checkEval(eng, @"50+(10%)", 50.1, 1e-12, "a percentage in brackets stays a number");
    checkEval(eng, @"10%+5", 5.1, 1e-12, "a percentage first");
    checkEval(eng, @"7%", 0.07, 0, "a percentage alone is exact");
    // The rounding of the parts must not show in the result.
    checkEval(eng, @"0.1+0.2-0.3", 0, 0, "nothing is left of tenths");
    checkEval(eng, @"1-0.9-0.1", 0, 0, "nothing is left of one");
    checkEval(eng, @"0.3 mod 0.1", 0, 0, "no rest among tenths");
    checkEval(eng, @"1e-20+1e-21", 1.1e-20, 1e-30, "tiny sums stay");
    checkBool([[LMCalcEngine formatNumber:123456789000001.0] isEqual:@"123456789000001"], "large whole numbers keep their digits");
    checkBool([[LMCalcEngine formatNumber:1e15] isEqual:@"1e+15"], "very large numbers use powers of ten");
    checkEval(eng, @"nCr(10, 3)", 120.0, 1e-12, "nCr(10, 3) = 120");
    checkEval(eng, @"nPr(6, 3)", 120.0, 1e-12, "nPr(6, 3) = 120");
    checkEval(eng, @"xroot(-27, 3)", -3.0, 1e-12, "odd xroot(-27, 3) = -3");
    checkEval(eng, @"17 mod 5", 2.0, 1e-12, "17 mod 5 = 2");
    checkEval(eng, @"log(1000) + ln(e^2)", 5.0, 1e-12, "log10(1000) + ln(e^2) = 5");
    checkEval(eng, @"1.5e3 + 250", 1750.0, 1e-12, "scientific notation 1.5e3 + 250");

    // Angle modes
    [eng setAngleType:RADIAN];
    checkEval(eng, @"cos(pi)", -1.0, 1e-12, "cos(pi rad) = -1");
    [eng setAngleType:GRADIENT];
    checkEval(eng, @"sin(100)", 1.0, 1e-12, "sin(100 grad) = 1");
    [eng setAngleType:DEGREE];
    checkEval(eng, @"asin(0.5)", 30.0, 1e-12, "asin(0.5) = 30 deg");

    // Safety / domain / malformed expression checks
    checkFail(eng, @"1/0", "division by zero rejected");
    checkFail(eng, @"10 mod 0", "modulo by zero rejected");
    checkFail(eng, @"sqrt(-4)", "sqrt(-4) rejected");
    checkFail(eng, @"ln(0)", "ln(0) rejected");
    checkFail(eng, @"log(-5)", "log(-5) rejected");
    checkFail(eng, @"asin(2)", "asin(2) out of domain rejected");
    checkFail(eng, @"tan(90)", "tan(90 deg) singularity rejected");
    checkFail(eng, @"171!", "171! overflow rejected");
    checkFail(eng, @"(-3)!", "(-3)! domain rejected");
    checkFail(eng, @"nCr(5, 8)", "nCr(5, 8) invalid rejected");
    checkFail(eng, @"(2 + 3", "unbalanced paren rejected");
    checkFail(eng, @"2 + * 3", "syntax error rejected");
    checkFail(eng, @"system(1)", "unknown function rejected");
    checkFail(eng, @"1e309", "literal overflow rejected");

    // Deep nesting guard
    NSMutableString *deep = [NSMutableString string];
    for (int i = 0; i < 90; i++) [deep appendString:@"("];
    [deep appendString:@"1"];
    for (int i = 0; i < 90; i++) [deep appendString:@")"];
    checkFail(eng, deep, "deep nesting > 64 rejected safely");

    // Memory + persistence
    [eng memoryClear];
    [eng memoryAdd:15.5];
    [eng memorySubtract:5.5];
    checkNear([eng memoryValue], 10.0, 1e-12, "memory M+ / M- = 10");
    checkBool([[eng history] count] >= 15, "history recorded calculations");

    LMCalcEngine *reloaded = [[[LMCalcEngine alloc] initWithStatePath:tmpState] autorelease];
    checkNear([reloaded memoryValue], 10.0, 1e-12, "memory persisted across reload");
    checkBool([[reloaded history] count] == [[eng history] count], "history persisted across reload");

    testEngineInput();
    testCheckpoint();

    // Controller intentions, including the parts that survive process exit.
    NSString *session = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [[NSProcessInfo processInfo] globallyUniqueString]];
    setenv("LUMEN_CALC_STATE", [session fileSystemRepresentation], 1);
    LMCalcController *calc = [[[LMCalcController alloc] init] autorelease];
    LMCalcEngine *model = [calc engine];
    [calc insertToken:@"3"];
    [calc insertToken:@"2"];
    [calc undo:nil];
    checkBool(![[calc expression] length] && ![calc canUndo], "group typing");
    [calc redo:nil];
    [calc evaluate:nil];
    [calc memoryAdd:nil];
    [calc memoryClear:nil];
    [calc undo:nil];
    checkBool([model hasMemory] && [model memoryValue] == 32, "undo memory clear");
    [calc setAngleRadians:nil];
    [calc switchToStandard:nil];
    [calc undo:nil];
    checkBool([model angleType] == DEGREE && [calc mode] == LMCalcModeStandard,
              "view change preserves angle undo");
    [calc insertFunction:@"rand"];
    [calc evaluate:nil];
    double randomAnswer = [model lastAnswer];
    [calc undo:nil];
    checkBool([model lastAnswer] == 32 && [[model history] count] == 1 &&
              [[calc expression] isEqual:@"rand()"], "undo calculation, tape and Ans together");
    [calc redo:nil];
    checkBool([model lastAnswer] == randomAnswer, "redo uses recorded random result");
    [calc clearHistory:nil];
    checkBool(![[model history] count] && [[calc undoTitle] containsString:@"2"],
              "clear tape is a named batch");
    [calc undo:nil];
    LMCalcEngine *restored = [[[LMCalcEngine alloc] init] autorelease];
    checkBool([[restored history] count] == 2 && [restored memoryValue] == 32,
              "restored history and memory persist");
    [calc clearAll:nil];
    [calc insertToken:@"1/0"];
    [calc evaluate:nil];
    checkBool([[calc errorText] length] && [[calc expression] isEqual:@"1/0"],
              "invalid calculation retains input");
    [calc undo:nil];
    [calc insertToken:@"5"];
    [calc redo:nil];
    checkBool([[calc expression] isEqual:@"5"], "new edit invalidates redo");

    [calc clearAll:nil];
    [calc insertToken:@"1e-16"];
    [calc evaluate:nil];
    [calc insertToken:@"×"];
    [calc insertToken:@"1e16"];
    [calc evaluate:nil];
    checkBool([model lastAnswer] == 1, "tiny results chain without rounding to zero");
    [calc insertToken:@"1/3"];
    [calc evaluate:nil];
    [calc insertToken:@"×"];
    [calc insertToken:@"3"];
    [calc evaluate:nil];
    checkBool([model lastAnswer] == 1, "chaining keeps the underlying answer");
    [calc insertToken:@"2-5"];
    [calc evaluate:nil];
    [calc insertToken:@"^2"];
    [calc evaluate:nil];
    checkBool([model lastAnswer] == 9, "power applies to whole negative answer");
    [calc insertToken:@"sin(30)"];
    [calc evaluate:nil];
    [calc setAngleRadians:nil];
    [calc recallHistoryAtIndex:0 loadExpression:YES];
    checkBool([model angleType] == DEGREE && [[calc livePreview] isEqual:@"0.5"], "recall restores degrees");
    [calc undo:nil];
    checkBool([model angleType] == RADIAN, "recall undo restores angle");
    [calc stepHistory:1];
    checkBool([model angleType] == DEGREE, "keyboard recall restores degrees");
    NSUInteger count = [[model history] count];
    [calc deleteHistoryAtIndex:1];
    checkBool([[model history] count] == count-1, "delete one row");
    [calc undo:nil];
    checkBool([[model history] count] == count, "recover deleted row");
    [calc replaceRange:NSMakeRange(4,2) withText:@"90"];
    checkBool([[calc expression] isEqual:@"sin(90)"] && [calc editRange].location == 6, "replace selection");
    [calc insertToken:@"+"];
    checkBool([[calc expression] isEqual:@"sin(90+)"], "keypad inserts at caret");
    [calc saveSession:nil];
    LMCalcController *next = [[[LMCalcController alloc] init] autorelease];
    checkBool([[next expression] isEqual:@"sin(90+)"] && [next editRange].location == 7 &&
              [next mode] == LMCalcModeStandard && ![next canUndo], "restore unfinished work, caret and mode");
    [next clearAll:nil];
    [next insertToken:@"π÷0"];
    [next evaluate:nil];
    checkBool(NSEqualRanges([next problemRange], NSMakeRange(1,1)), "display UTF-16 evaluation fault");
    [next backspace:nil];
    checkBool([next problemRange].location == NSNotFound, "editing clears error marker");

    if (getenv("DISPLAY")) {
        [NSApplication sharedApplication];
        for (NSString *key in [NSArray arrayWithObjects:@"⌫",@"xʸ",@"ʸ√x",@"∛x",@"eˣ",@"10ˣ",@"π",@"τ",@"2 × π − 1",nil])
            for (int bold = 0; bold < 2; bold++) {
                NSCharacterSet *drawn = [LMMathFont(key, 20, bold) coveredCharacterSet];
                BOOL whole = drawn != nil;
                for (NSUInteger i = 0; i < [key length]; i++) if (![drawn characterIsMember:[key characterAtIndex:i]]) whole = NO;
                checkBool(whole, [[key stringByAppendingString:@" is drawn and not a question mark"] UTF8String]);
            }
        checkBool([[LMMathFont(@"7", 20, NO) fontName] isEqual:[LMFont(20, NO) fontName]], "digits keep the interface face");
    }

    [[NSFileManager defaultManager] removeItemAtPath:tmpState error:NULL];
    [[NSFileManager defaultManager] removeItemAtPath:session error:NULL];
    [pool drain];

    printf("Calculator unit tests: %d passed, %d failed\n", gPass, gFail);
    return gFail == 0 ? 0 : 1;
}
