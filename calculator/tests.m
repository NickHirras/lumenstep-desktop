// SPDX-License-Identifier: GPL-2.0-or-later
#import <Foundation/Foundation.h>
#import "EMResponder.h"
#import "LMCalcViews.h"
#import "LMCalcEngine.h"
#include <math.h>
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
    checkEval(eng, @"5! + 10%", 120.1, 1e-12, "postfix factorial and percent");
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

    // Clipboard sanitizer
    NSString *san = [LMCalcEngine sanitizePastedText:@"  2 * (3 + 4); rm -rf /\n"];
    checkBool([san rangeOfString:@";"].location == NSNotFound &&
              [san rangeOfString:@"\n"].location == NSNotFound,
              "clipboard sanitizer strips control/shell metacharacters");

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

    [[NSFileManager defaultManager] removeItemAtPath:tmpState error:NULL];
    [[NSFileManager defaultManager] removeItemAtPath:session error:NULL];
    [pool drain];

    printf("Calculator unit tests: %d passed, %d failed\n", gPass, gFail);
    return gFail == 0 ? 0 : 1;
}
