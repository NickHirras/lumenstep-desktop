// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMCalcEngine.h"
#import "../kit/LumenCheckpoint.inc"
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <float.h>
#include <math.h>
#include <sys/stat.h>
#include <unistd.h>
#include <stdlib.h>
#include <string.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif
#ifndef M_E
#define M_E 2.71828182845904523536
#endif

enum { kMaxStateBytes = 1024 * 1024 };
static const int    kMaxDepth     = 64;
static const NSUInteger kMaxHistory = 100;

static BOOL validNumber(id value) {
    return [value isKindOfClass:[NSNumber class]] && isfinite([value doubleValue]);
}

static BOOL validAngle(id angle) {
    return validNumber(angle) && ([angle doubleValue] == DEGREE ||
           [angle doubleValue] == RADIAN || [angle doubleValue] == GRADIENT);
}

@implementation LMCalcHistoryItem

+ (id)itemWithExpression:(NSString *)expr result:(NSString *)res value:(double)val angleType:(AngleType)angle {
    LMCalcHistoryItem *item = [[[self alloc] init] autorelease];
    item->expression = [expr copy];
    item->formattedResult = [res copy];
    item->value = val;
    item->angleType = angle;
    return item;
}

- (void)dealloc {
    [expression release];
    [formattedResult release];
    [super dealloc];
}

- (NSString *)expression { return expression; }
- (NSString *)formattedResult { return formattedResult; }
- (double)value { return value; }
- (AngleType)angleType { return angleType; }

- (NSDictionary *)dictionaryRepresentation {
    return [NSDictionary dictionaryWithObjectsAndKeys:
        expression ?: @"", @"expression",
        formattedResult ?: @"", @"result",
        [NSNumber numberWithDouble:value], @"value",
        [NSNumber numberWithInt:(int)angleType], @"angle",
        nil];
}

+ (id)itemFromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    NSString *expr = [dict objectForKey:@"expression"];
    NSString *res = [dict objectForKey:@"result"];
    NSNumber *val = [dict objectForKey:@"value"];
    NSNumber *ang = [dict objectForKey:@"angle"];
    if (![expr isKindOfClass:[NSString class]] || ![expr length] || [expr length] > LMCalcExpressionLimit ||
        ![res isKindOfClass:[NSString class]] || ![res length] || [res length] > 64 ||
        !validNumber(val) || (ang && !validAngle(ang))) return nil;
    return [self itemWithExpression:expr
                             result:res
                              value:[val doubleValue]
                          angleType:ang ? (AngleType)[ang intValue] : DEGREE];
}

@end

// ============================================================================
// Recursive-Descent Safe Expression Parser
// ============================================================================

typedef struct {
    const char *src;
    size_t pos;
    size_t len;
    int depth;
    AngleType angleType;
    double lastAnswer;
    BOOL hasAnswer;
    EMResponder *responder;
    BOOL percent; // the last term was a plain percentage, as in 200 + 10%
    NSString *error;
    NSRange fault;
} CalcParser;

static void parserSkipWS(CalcParser *p) {
    p->fault = NSMakeRange(NSNotFound, 0);
    while (p->pos < p->len && isspace((unsigned char)p->src[p->pos])) {
        p->pos++;
    }
}

static BOOL parserSetError(CalcParser *p, NSString *msg) {
    if (!p->error) {
        p->error = msg;
    }
    return NO;
}

static BOOL parserCheckFinite(CalcParser *p, double v, double *out) {
    if (isnan(v)) return parserSetError(p, @"This has no result");
    if (isinf(v)) return parserSetError(p, @"The result is too large");
    *out = (v == 0.0) ? 0.0 : v;
    return YES;
}

static BOOL parseExpr(CalcParser *p, double *out);
static BOOL parseTerm(CalcParser *p, double *out);
static BOOL parseUnary(CalcParser *p, double *out);
static BOOL parsePower(CalcParser *p, double *out);
static BOOL parsePostfix(CalcParser *p, double *out);
static BOOL parsePrimary(CalcParser *p, double *out);

static BOOL startsImplicitFactor(CalcParser *p) {
    parserSkipWS(p);
    if (p->pos >= p->len) return NO;
    unsigned char c = (unsigned char)p->src[p->pos];
    if (c == '(') return YES;
    if (isalpha(c)) {
        // Don't treat "mod" keyword as implicit multiplication.
        if (p->pos + 3 <= p->len &&
            strncasecmp(p->src + p->pos, "mod", 3) == 0 &&
            (p->pos + 3 == p->len || !isalnum((unsigned char)p->src[p->pos + 3]))) {
            return NO;
        }
        return YES;
    }
    return NO;
}

static BOOL parseExpr(CalcParser *p, double *out) {
    if (++p->depth > kMaxDepth) return parserSetError(p, @"Expression nested too deeply");
    double lhs = 0.0;
    if (!parseTerm(p, &lhs)) { p->depth--; return NO; }

    for (;;) {
        parserSkipWS(p);
        if (p->pos >= p->len) break;
        char c = p->src[p->pos];
        if (c == '+' || c == '-') {
            size_t op = p->pos++;
            double rhs = 0.0;
            if (!parseTerm(p, &rhs)) { p->depth--; return NO; }
            p->fault = NSMakeRange(op, 1);
            // 200 + 10% adds a tenth of the 200, as on every pocket calculator.
            if (p->percent) rhs *= lhs;
            double v = (c == '+') ? (lhs + rhs) : (lhs - rhs);
            // What is left of 0.1 + 0.2 − 0.3 is only the rounding of its parts.
            if (fabs(v) <= 4 * DBL_EPSILON * MAX(fabs(lhs), fabs(rhs))) v = 0;
            if (!parserCheckFinite(p, v, &lhs)) { p->depth--; return NO; }
        } else {
            break;
        }
    }
    p->depth--;
    p->percent = NO;
    *out = lhs;
    return YES;
}

// The rest of 0.3 ÷ 0.1 is nothing, though neither has an exact binary form.
static double restOf(double x, double y) {
    double rest = fmod(x, y), slack = 4 * DBL_EPSILON * MAX(fabs(x), fabs(y));
    return fabs(rest) <= slack || fabs(y) - fabs(rest) <= slack ? 0 : rest;
}

static BOOL parseTerm(CalcParser *p, double *out) {
    double lhs = 0.0;
    if (!parseUnary(p, &lhs)) return NO;

    for (;;) {
        parserSkipWS(p);
        if (p->pos >= p->len) break;
        char c = p->src[p->pos];
        BOOL percent = p->percent;
        p->percent = NO;
        if (c == '*') {
            size_t op = p->pos++;
            double rhs = 0.0;
            if (!parseUnary(p, &rhs)) return NO;
            p->fault = NSMakeRange(op, 1);
            if (!parserCheckFinite(p, lhs * rhs, &lhs)) return NO;
        } else if (c == '/') {
            size_t op = p->pos++;
            double rhs = 0.0;
            if (!parseUnary(p, &rhs)) return NO;
            p->fault = NSMakeRange(op, 1);
            if (rhs == 0.0) return parserSetError(p, @"Can’t divide by zero");
            if (!parserCheckFinite(p, lhs / rhs, &lhs)) return NO;
        } else if (p->pos + 3 <= p->len &&
                   strncasecmp(p->src + p->pos, "mod", 3) == 0 &&
                   (p->pos + 3 == p->len || !isalnum((unsigned char)p->src[p->pos + 3]))) {
            size_t op = p->pos;
            p->pos += 3;
            double rhs = 0.0;
            if (!parseUnary(p, &rhs)) return NO;
            p->fault = NSMakeRange(op, 3);
            if (rhs == 0.0) return parserSetError(p, @"Can’t divide by zero");
            if (!parserCheckFinite(p, restOf(lhs, rhs), &lhs)) return NO;
        } else if (startsImplicitFactor(p)) {
            double rhs = 0.0;
            if (!parsePower(p, &rhs)) return NO;
            if (!parserCheckFinite(p, lhs * rhs, &lhs)) return NO;
        } else {
            p->percent = percent;
            break;
        }
        p->percent = NO;
    }
    *out = lhs;
    return YES;
}

static BOOL parseUnary(CalcParser *p, double *out) {
    parserSkipWS(p);
    if (p->pos < p->len) {
        if (p->src[p->pos] == '+') {
            p->pos++;
            return parseUnary(p, out);
        }
        if (p->src[p->pos] == '-') {
            p->pos++;
            double v = 0.0;
            if (!parseUnary(p, &v)) return NO;
            *out = (v == 0.0) ? 0.0 : -v;
            return YES;
        }
    }
    return parsePower(p, out);
}

static BOOL parsePower(CalcParser *p, double *out) {
    double base = 0.0;
    if (!parsePostfix(p, &base)) return NO;
    parserSkipWS(p);
    if (p->pos < p->len && p->src[p->pos] == '^') {
        size_t op = p->pos++;
        double expVal = 0.0;
        if (!parseUnary(p, &expVal)) return NO;
        p->fault = NSMakeRange(op, 1);
        if (base < 0.0 && floor(expVal) != expVal) {
            return parserSetError(p, @"A negative number has no such power");
        }
        double res = pow(base, expVal);
        p->percent = NO;
        return parserCheckFinite(p, res, out);
    }
    *out = base;
    return YES;
}

static BOOL parsePostfix(CalcParser *p, double *out) {
    double v = 0.0;
    if (!parsePrimary(p, &v)) return NO;
    p->percent = NO;

    for (;;) {
        parserSkipWS(p);
        if (p->pos >= p->len) break;
        if (p->src[p->pos] == '!') {
            p->pos++;
            p->fault = NSMakeRange(p->pos - 1, 1);
            NSString *err = nil;
            double res = 0.0;
            if (![EMResponder safeFactorial:v result:&res error:&err]) {
                return parserSetError(p, err ?: @"Factorial error");
            }
            v = res;
            p->percent = NO;
        } else if (p->src[p->pos] == '%') {
            p->pos++;
            if (!parserCheckFinite(p, v / 100, &v)) return NO;
            p->percent = YES;
        } else {
            break;
        }
    }
    *out = v;
    return YES;
}

static BOOL parseFuncCall(CalcParser *p, const char *name, NSRange nameRange, double *out) {
    parserSkipWS(p);
    if (p->pos >= p->len || p->src[p->pos] != '(') {
        return parserSetError(p, [NSString stringWithFormat:@"Put a bracket after %s", name]);
    }
    p->pos++; // consume '('
    double args[2] = {0.0, 0.0};
    int argc = 0;

    parserSkipWS(p);
    if (p->pos < p->len && p->src[p->pos] == ')') {
        p->pos++;
    } else {
        for (;;) {
            if (argc >= 2) {
                return parserSetError(p, [NSString stringWithFormat:@"%s takes fewer numbers", name]);
            }
            if (!parseExpr(p, &args[argc])) return NO;
            argc++;
            parserSkipWS(p);
            if (p->pos < p->len && p->src[p->pos] == ',') {
                p->pos++;
                continue;
            }
            if (p->pos < p->len && p->src[p->pos] == ')') {
                p->pos++;
                break;
            }
            return parserSetError(p, @"A bracket is missing");
        }
    }

    NSString *err = nil;
    double res = 0.0;

    p->fault = nameRange;
    if (strcasecmp(name, "rand") == 0) {
        if (argc != 0) return parserSetError(p, @"rand() takes no number");
        *out = [p->responder generate_random_num];
        return YES;
    }

    // Two-argument functions
    if (strcasecmp(name, "npr") == 0) {
        if (argc != 2) return parserSetError(p, @"nPr needs two numbers, as in nPr(5, 2)");
        if (![EMResponder safePermutation:args[0] r:args[1] result:&res error:&err])
            return parserSetError(p, err);
        *out = res;
        return YES;
    }
    if (strcasecmp(name, "ncr") == 0) {
        if (argc != 2) return parserSetError(p, @"nCr needs two numbers, as in nCr(5, 2)");
        if (![EMResponder safeCombination:args[0] r:args[1] result:&res error:&err])
            return parserSetError(p, err);
        *out = res;
        return YES;
    }
    if (strcasecmp(name, "xroot") == 0) {
        if (argc != 2) return parserSetError(p, @"xroot needs two numbers, as in xroot(8, 3)");
        if (![EMResponder safeXRoot:args[0] degree:args[1] result:&res error:&err])
            return parserSetError(p, err);
        *out = res;
        return YES;
    }
    if (strcasecmp(name, "pow") == 0) {
        if (argc != 2) return parserSetError(p, @"pow needs two numbers, as in pow(2, 3)");
        if (args[0] < 0.0 && floor(args[1]) != args[1])
            return parserSetError(p, @"A negative number has no such power");
        return parserCheckFinite(p, pow(args[0], args[1]), out);
    }
    if (strcasecmp(name, "mod") == 0) {
        if (argc != 2) return parserSetError(p, @"mod needs two numbers, as in mod(7, 3)");
        if (args[1] == 0.0) return parserSetError(p, @"Can’t divide by zero");
        return parserCheckFinite(p, restOf(args[0], args[1]), out);
    }

    // One-argument functions
    if (argc != 1) {
        return parserSetError(p, [NSString stringWithFormat:@"%s needs one number", name]);
    }
    double x = args[0];

    if (strcasecmp(name, "sin") == 0) {
        if (![EMResponder safeSine:x angleType:p->angleType result:&res error:&err]) return parserSetError(p, err);
        *out = res; return YES;
    }
    if (strcasecmp(name, "cos") == 0) {
        if (![EMResponder safeCosine:x angleType:p->angleType result:&res error:&err]) return parserSetError(p, err);
        *out = res; return YES;
    }
    if (strcasecmp(name, "tan") == 0) {
        if (![EMResponder safeTangent:x angleType:p->angleType result:&res error:&err]) return parserSetError(p, err);
        *out = res; return YES;
    }
    if (strcasecmp(name, "asin") == 0) {
        if (![EMResponder safeArcsine:x angleType:p->angleType result:&res error:&err]) return parserSetError(p, err);
        *out = res; return YES;
    }
    if (strcasecmp(name, "acos") == 0) {
        if (![EMResponder safeArccosine:x angleType:p->angleType result:&res error:&err]) return parserSetError(p, err);
        *out = res; return YES;
    }
    if (strcasecmp(name, "atan") == 0) {
        if (![EMResponder safeArctangent:x angleType:p->angleType result:&res error:&err]) return parserSetError(p, err);
        *out = res; return YES;
    }
    if (strcasecmp(name, "sinh") == 0) return parserCheckFinite(p, sinh(x), out);
    if (strcasecmp(name, "cosh") == 0) return parserCheckFinite(p, cosh(x), out);
    if (strcasecmp(name, "tanh") == 0) return parserCheckFinite(p, tanh(x), out);
    if (strcasecmp(name, "ln") == 0) {
        if (x <= 0.0) return parserSetError(p, @"ln needs a number above 0");
        return parserCheckFinite(p, log(x), out);
    }
    if (strcasecmp(name, "log") == 0 || strcasecmp(name, "log10") == 0) {
        if (x <= 0.0) return parserSetError(p, @"log needs a number above 0");
        return parserCheckFinite(p, log10(x), out);
    }
    if (strcasecmp(name, "log2") == 0) {
        if (x <= 0.0) return parserSetError(p, @"log2 needs a number above 0");
        return parserCheckFinite(p, log2(x), out);
    }
    if (strcasecmp(name, "exp") == 0) return parserCheckFinite(p, exp(x), out);
    if (strcasecmp(name, "pow10") == 0) return parserCheckFinite(p, pow(10.0, x), out);
    if (strcasecmp(name, "sqrt") == 0) {
        if (x < 0.0) return parserSetError(p, @"A negative number has no square root");
        return parserCheckFinite(p, sqrt(x), out);
    }
    if (strcasecmp(name, "cbrt") == 0) return parserCheckFinite(p, cbrt(x), out);
    if (strcasecmp(name, "abs") == 0) return parserCheckFinite(p, fabs(x), out);
    if (strcasecmp(name, "sq") == 0) return parserCheckFinite(p, x * x, out);
    if (strcasecmp(name, "cube") == 0) return parserCheckFinite(p, x * x * x, out);
    if (strcasecmp(name, "inv") == 0) {
        if (x == 0.0) return parserSetError(p, @"Can’t divide by zero");
        return parserCheckFinite(p, 1.0 / x, out);
    }
    if (strcasecmp(name, "fact") == 0) {
        if (![EMResponder safeFactorial:x result:&res error:&err]) return parserSetError(p, err);
        *out = res; return YES;
    }
    if (strcasecmp(name, "floor") == 0) return parserCheckFinite(p, floor(x), out);
    if (strcasecmp(name, "ceil") == 0) return parserCheckFinite(p, ceil(x), out);
    if (strcasecmp(name, "round") == 0) return parserCheckFinite(p, round(x), out);

    return parserSetError(p, [NSString stringWithFormat:@"Calculator does not know “%s”", name]);
}

static BOOL parsePrimary(CalcParser *p, double *out) {
    parserSkipWS(p);
    if (p->pos >= p->len) return parserSetError(p, @"Something is missing at the end");

    unsigned char c = (unsigned char)p->src[p->pos];

    // Parenthesized sub-expression
    if (c == '(') {
        p->pos++;
        double v = 0.0;
        if (!parseExpr(p, &v)) return NO;
        parserSkipWS(p);
        if (p->pos >= p->len || p->src[p->pos] != ')') {
            return parserSetError(p, @"A bracket is missing");
        }
        p->pos++;
        *out = v;
        return YES;
    }

    // Number literal (including scientific notation like 1.5e-3)
    if (isdigit(c) || c == '.') {
        const char *start = p->src + p->pos;
        char *end = NULL;
        double v = strtod(start, &end);
        if (end == start) return parserSetError(p, @"This is not a number");
        p->fault = NSMakeRange(p->pos, end - start);
        p->pos = (size_t)(end - p->src);
        return parserCheckFinite(p, v, out);
    }

    // Identifier: constant or function
    if (isalpha(c)) {
        size_t start = p->pos;
        while (p->pos < p->len && (isalnum((unsigned char)p->src[p->pos]) || p->src[p->pos] == '_')) {
            p->pos++;
        }
        size_t nlen = p->pos - start;
        if (nlen >= 32) {
            p->fault = NSMakeRange(start, nlen);
            return parserSetError(p, @"Calculator does not know this word");
        }
        char ident[32];
        memcpy(ident, p->src + start, nlen);
        ident[nlen] = '\0';

        parserSkipWS(p);
        p->fault = NSMakeRange(start, nlen);
        if (p->pos < p->len && p->src[p->pos] == '(') {
            return parseFuncCall(p, ident, p->fault, out);
        }

        if (strcasecmp(ident, "pi") == 0) { *out = M_PI; return YES; }
        if (strcasecmp(ident, "e") == 0)  { *out = M_E; return YES; }
        if (strcasecmp(ident, "tau") == 0) { *out = 2.0 * M_PI; return YES; }
        if (strcasecmp(ident, "ans") == 0) {
            *out = p->hasAnswer ? p->lastAnswer : 0.0;
            return YES;
        }
        return parserSetError(p, [NSString stringWithFormat:@"Calculator does not know “%s”", ident]);
    }

    return parserSetError(p, [NSString stringWithFormat:@"“%c” does not fit here", c]);
}

// ============================================================================
// LMCalcEngine implementation
// ============================================================================

@interface LMCalcEngine ()
- (void)saveStandalone;
- (void)applyState:(NSDictionary *)state;
@end

@implementation LMCalcEngine

+ (NSString *)defaultStatePath {
    const char *override = getenv("LUMEN_CALC_STATE");
    if (override && override[0]) {
        return [NSString stringWithUTF8String:override];
    }
    const char *xdg = getenv("XDG_CONFIG_HOME");
    NSString *base = (xdg && xdg[0])
        ? [NSString stringWithUTF8String:xdg]
        : [NSHomeDirectory() stringByAppendingPathComponent:@".config"];
    return [[base stringByAppendingPathComponent:@"lumenstep"]
            stringByAppendingPathComponent:@"calculator.plist"];
}

- (id)init {
    return [self initWithStatePath:[LMCalcEngine defaultStatePath]];
}

- (id)initWithStatePath:(NSString *)path {
    self = [super init];
    if (!self) return nil;
    responder = [[EMResponder alloc] init];
    history = [[NSMutableArray alloc] init];
    statePath = [path copy];
    lastAnswer = 0.0;
    hasAnswer = NO;
    memoryValue = 0.0;
    hasMemory = NO;
    errorRange = NSMakeRange(NSNotFound, 0);
    if ([statePath length]) checkpoint = [[LMCheckpoint alloc] initWithPath:statePath byteLimit:kMaxStateBytes];
    [self loadState];
    return self;
}

- (void)dealloc {
    [responder release];
    [history release];
    [statePath release];
    [sessionState release];
    [checkpoint release];
    [super dealloc];
}

- (EMResponder *)responder { return responder; }

- (AngleType)angleType { return [responder angleType]; }
- (void)setAngleType:(AngleType)type {
    [responder setAngleType:type];
    [self saveStandalone];
}

- (NSString *)angleLabel {
    switch ([responder angleType]) {
        case DEGREE: return @"DEG";
        case RADIAN: return @"RAD";
        case GRADIENT: return @"GRAD";
    }
    return @"DEG";
}

- (NSRange)errorRange { return errorRange; }
- (double)lastAnswer { return lastAnswer; }
- (BOOL)hasAnswer { return hasAnswer; }

// Keep a source offset for each ASCII byte, including expansions like π → pi.
// A clipboard fragment must survive intact, so reject ambiguous superscripts
// there (for example, 2²3 must never become 2^23) and any interior controls.
typedef struct {
    char bytes[LMCalcExpressionLimit + 1];
    NSUInteger offsets[LMCalcExpressionLimit + 1];
    size_t length;
} CalcInput;

static NSString *prepareInput(NSString *expr, BOOL paste, CalcInput *input, NSRange *fault) {
    input->length = 0;
    for (NSUInteger i = 0; i < [expr length]; i++) {
        unichar ch = [expr characterAtIndex:i];
        char literal[2] = { (char)ch, 0 };
        const char *token = NULL;
        switch (ch) {
            case 0x00D7: case 0x00B7: token = "*"; break;
            case 0x00F7: token = "/"; break;
            case 0x2212: case 0x2013: token = "-"; break;
            case 0x03C0: token = "pi"; break;
            case 0x221A: case 0x221B:
                if (i + 1 < [expr length] && [expr characterAtIndex:i + 1] == '(')
                    token = ch == 0x221A ? "sqrt" : "cbrt";
                else if (!paste && ch == 0x221A) token = "sqrt(";
                break;
            case 0x00B2: case 0x00B3:
                if (!paste) token = ch == 0x00B2 ? "^2" : "^3";
                break;
            default:
                if (ch > 0 && ch < 128 && (isalnum(ch) || strchr(".+-*/^()!%, ", ch) ||
                    (!paste && (isspace(ch) || ch == '_')))) token = literal;
        }
        if (!token) {
            if (fault) *fault = [expr rangeOfComposedCharacterSequenceAtIndex:i];
            return @"Calculator can’t use this character";
        }
        while (*token) {
            if (input->length == LMCalcExpressionLimit) {
                if (fault) *fault = NSMakeRange(i, [expr length] - i);
                return @"This calculation is too long";
            }
            input->offsets[input->length] = i;
            input->bytes[input->length++] = *token++;
        }
    }
    input->offsets[input->length] = [expr length];
    input->bytes[input->length] = 0;
    return nil;
}

+ (NSString *)prettyExpression:(NSString *)expr {
    if (!expr) return @"";
    NSMutableString *s = [NSMutableString stringWithString:expr];
    [s replaceOccurrencesOfString:@"*" withString:@"×" options:0 range:NSMakeRange(0, [s length])];
    [s replaceOccurrencesOfString:@"/" withString:@"÷" options:0 range:NSMakeRange(0, [s length])];
    return s;
}

+ (NSString *)formatNumber:(double)value {
    if (isnan(value)) return @"Error";
    if (isinf(value)) return @"Overflow";
    if (value == 0.0) return @"0";

    double mag = fabs(value);
    char buf[64];
    if (mag >= 1e12 && mag < 1e15 && value == round(value)) {
        snprintf(buf, sizeof(buf), "%.0f", value); // every digit is known
    } else if (mag >= 1e12 || mag < 1e-7) {
        snprintf(buf, sizeof(buf), "%.10g", value);
    } else {
        // Snap near-integers within 1e-12 to clean integers (e.g., sin(30)*2 = 1)
        double rounded = round(value);
        if (fabs(value - rounded) < 1e-12 * MAX(1.0, mag)) {
            snprintf(buf, sizeof(buf), "%.0f", rounded);
        } else {
            snprintf(buf, sizeof(buf), "%.12g", value);
        }
    }
    return [NSString stringWithUTF8String:buf];
}

+ (NSString *)roundTripNumber:(double)value {
    if (!isfinite(value) || value == 0.0) return [self formatNumber:value];
    // Keep the familiar display spelling whenever it already round-trips.
    NSString *display = [self formatNumber:value];
    if (strtod([display UTF8String], NULL) == value) return display;
    char buf[64];
    for (int digits = 1; digits <= DBL_DECIMAL_DIG; digits++) {
        snprintf(buf, sizeof(buf), "%.*g", digits, value);
        if (strtod(buf, NULL) == value) break;
    }
    return [NSString stringWithUTF8String:buf];
}

+ (NSString *)sanitizePastedText:(NSString *)raw {
    if (![raw length] || [raw length] > LMCalcExpressionLimit) return @"";
    NSString *trimmed = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    CalcInput input;
    return prepareInput(trimmed, YES, &input, NULL) ? @"" : trimmed;
}

- (BOOL)evaluateExpression:(NSString *)expr
                    result:(double *)outValue
                 formatted:(NSString **)outFormatted
                     error:(NSString **)outError
             recordHistory:(BOOL)record {
    errorRange = NSMakeRange(NSNotFound, 0);
    CalcInput input;
    NSString *problem = prepareInput(expr, NO, &input, &errorRange);
    if (problem) {
        if (outError) *outError = problem;
        return NO;
    }
    NSString *trimmed = [expr stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![trimmed length]) {
        errorRange = NSMakeRange([expr length], 0);
        if (outError) *outError = @"Enter a calculation";
        return NO;
    }

    CalcParser p = {0};
    p.src = input.bytes;
    p.len = input.length;
    p.angleType = [responder angleType];
    p.lastAnswer = lastAnswer;
    p.hasAnswer = hasAnswer;
    p.responder = responder;

    double val = 0.0;
    if (!parseExpr(&p, &val)) {
        if (!p.error) parserSetError(&p, @"Calculator does not understand this");
    } else {
        parserSkipWS(&p);
        if (p.pos < p.len)
            parserSetError(&p, [NSString stringWithFormat:@"This does not fit here: %s", p.src + p.pos]);
    }
    if (p.error) {
        NSRange span = p.fault;
        if (span.location == NSNotFound) span = NSMakeRange(p.pos, p.pos < p.len ? 1 : 0);
        NSUInteger start = input.offsets[span.location];
        NSUInteger end = span.length ? input.offsets[NSMaxRange(span) - 1] + 1 : start;
        errorRange = NSMakeRange(start, end - start);
        if (outError) *outError = p.error;
        return NO;
    }

    NSString *fmt = [LMCalcEngine formatNumber:val];
    if (outValue) *outValue = val;
    if (outFormatted) *outFormatted = fmt;
    if (outError) *outError = nil;

    if (record) {
        lastAnswer = val;
        hasAnswer = YES;
        [responder setCurrentValue:val];
        LMCalcHistoryItem *item = [LMCalcHistoryItem itemWithExpression:[LMCalcEngine prettyExpression:trimmed]
                                                                 result:fmt
                                                                  value:val
                                                              angleType:[responder angleType]];
        [history insertObject:item atIndex:0];
        while ([history count] > kMaxHistory) {
            [history removeLastObject];
        }
        [self saveStandalone];
    }
    return YES;
}

- (NSString *)previewForExpression:(NSString *)expr {
    NSString *trimmed = [expr stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![trimmed length]) return nil;
    // Try evaluating as-is, or with auto-closed parentheses for smooth live preview
    NSString *candidate = trimmed;
    int openCount = 0;
    for (NSUInteger i = 0; i < [candidate length]; i++) {
        unichar ch = [candidate characterAtIndex:i];
        if (ch == '(') openCount++;
        else if (ch == ')') openCount--;
    }
    if (openCount > 0 && openCount <= 8) {
        NSMutableString *closed = [NSMutableString stringWithString:candidate];
        for (int i = 0; i < openCount; i++) [closed appendString:@")"];
        candidate = closed;
    }
    double val = 0.0;
    NSString *fmt = nil;
    if ([self evaluateExpression:candidate result:&val formatted:&fmt error:NULL recordHistory:NO]) {
        if ([fmt isEqualToString:trimmed]) return nil;
        return fmt;
    }
    return nil;
}

- (double)memoryValue { return memoryValue; }
- (BOOL)hasMemory { return hasMemory; }

- (void)memoryClear {
    memoryValue = 0.0;
    hasMemory = NO;
    [self saveStandalone];
}

- (void)memoryStore:(double)val {
    if (isnan(val) || isinf(val)) return;
    memoryValue = val;
    hasMemory = YES;
    [self saveStandalone];
}

- (void)memoryAdd:(double)val {
    [self memoryStore:memoryValue + val];
}

- (void)memorySubtract:(double)val {
    [self memoryStore:memoryValue - val];
}

- (NSArray *)history { return history; }

- (BOOL)removeHistoryAtIndex:(NSUInteger)i {
    if (i >= [history count]) return NO;
    [history removeObjectAtIndex:i];
    [self saveStandalone];
    return YES;
}

- (void)clearHistory {
    [history removeAllObjects];
    [self saveStandalone];
}

- (NSDictionary *)snapshot {
    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithInt:(int)[responder angleType]], @"angleType",
        [NSNumber numberWithDouble:memoryValue], @"memoryValue",
        [NSNumber numberWithBool:hasMemory], @"hasMemory",
        [NSNumber numberWithDouble:lastAnswer], @"lastAnswer",
        [NSNumber numberWithBool:hasAnswer], @"hasAnswer",
        [NSArray arrayWithArray:history], @"history",
        nil];
}

- (void)restoreSnapshot:(NSDictionary *)state {
    if ([[self snapshot] isEqual:state]) return;
    [self applyState:state];
    [self saveStandalone];
}

- (NSDictionary *)sessionState { return sessionState; }

- (void)setSessionState:(NSDictionary *)state {
    NSDictionary *copy = [state isKindOfClass:[NSDictionary class]] ? [state copy] : nil;
    [sessionState release];
    sessionState = copy;
}

- (LMCheckpoint *)checkpoint { return checkpoint; }
- (NSString *)saveError {
    return [checkpoint failed] ? @"Couldn’t save Calculator state. Check available space and permissions." : nil;
}
- (NSDictionary *)checkpointSnapshot {
    NSMutableDictionary *root = [NSMutableDictionary dictionaryWithDictionary:[self snapshot]];
    [root setObject:[history valueForKey:@"dictionaryRepresentation"] forKey:@"history"];
    if (sessionState) [root setObject:sessionState forKey:@"sessionState"];
    return [NSDictionary dictionaryWithDictionary:root];
}
- (void)saveState { [checkpoint flush:[self checkpointSnapshot]]; }
// A window checkpoints the complete command, including its updated editor.
// Standalone clients without a UI keep synchronous engine persistence.
- (void)setManagedSession:(BOOL)managed { managedSession = managed; }
- (void)saveStandalone { if (!managedSession) [self saveState]; }
- (void)enqueueSave { [checkpoint enqueue:[self checkpointSnapshot]]; }

static BOOL storedFlag(id flag) {
    return validNumber(flag) && [flag doubleValue] == 1.0;
}

- (void)applyState:(NSDictionary *)root {
    NSNumber *angle = [root objectForKey:@"angleType"];
    [responder setAngleType:validAngle(angle) ? (AngleType)[angle intValue] : DEGREE];
    NSNumber *mem = [root objectForKey:@"memoryValue"];
    hasMemory = validNumber(mem) && storedFlag([root objectForKey:@"hasMemory"]);
    memoryValue = hasMemory ? [mem doubleValue] : 0;
    NSNumber *ans = [root objectForKey:@"lastAnswer"];
    hasAnswer = validNumber(ans) && storedFlag([root objectForKey:@"hasAnswer"]);
    lastAnswer = hasAnswer ? [ans doubleValue] : 0;
    [responder setCurrentValue:lastAnswer];
    [history removeAllObjects];
    NSArray *rows = [root objectForKey:@"history"];
    if (![rows isKindOfClass:[NSArray class]]) return;
    for (id row in rows) {
        // Undo holds immutable objects. A checkpoint contains their dictionaries.
        LMCalcHistoryItem *item = [row isKindOfClass:[LMCalcHistoryItem class]]
            ? row : [LMCalcHistoryItem itemFromDictionary:row];
        if (item) [history addObject:item];
        if ([history count] >= kMaxHistory) break;
    }
}

- (void)loadState {
    if (![statePath length]) return;
    int fd = open([statePath fileSystemRepresentation], O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return;
    struct stat st;
    NSData *data = nil;
    if (!fstat(fd, &st) && S_ISREG(st.st_mode) && st.st_size > 0 && st.st_size <= kMaxStateBytes) {
        NSFileHandle *file = [[[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:NO] autorelease];
        @try {
            data = [file readDataOfLength:st.st_size];
        } @catch (NSException *exception) {
            data = nil;
        }
    }
    close(fd);
    if (!data || [data length] != st.st_size) return;

    NSDictionary *root = nil;
    @try {
        root = [NSPropertyListSerialization propertyListWithData:data
            options:NSPropertyListImmutable format:NULL error:NULL];
    } @catch (NSException *exception) {
        return;
    }
    if (![root isKindOfClass:[NSDictionary class]]) return;
    [self setSessionState:[root objectForKey:@"sessionState"]];
    [self applyState:root];
}

@end
