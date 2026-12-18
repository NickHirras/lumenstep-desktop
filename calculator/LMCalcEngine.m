// SPDX-License-Identifier: GPL-2.0-or-later
#import "LMCalcEngine.h"
#include <ctype.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif
#ifndef M_E
#define M_E 2.71828182845904523536
#endif

static const size_t kMaxExprBytes = 1024;
static const int    kMaxDepth     = 64;
static const NSUInteger kMaxHistory = 100;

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
    if (![expr isKindOfClass:[NSString class]] || ![res isKindOfClass:[NSString class]]) return nil;
    return [self itemWithExpression:expr
                             result:res
                              value:val ? [val doubleValue] : 0.0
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
    NSString *error;
} CalcParser;

static void parserSkipWS(CalcParser *p) {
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
    if (isnan(v)) return parserSetError(p, @"Undefined result");
    if (isinf(v)) return parserSetError(p, @"Result overflow");
    if (fabs(v) < 1e-15 && v != 0.0) v = 0.0;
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
            p->pos++;
            double rhs = 0.0;
            if (!parseTerm(p, &rhs)) { p->depth--; return NO; }
            double v = (c == '+') ? (lhs + rhs) : (lhs - rhs);
            if (!parserCheckFinite(p, v, &lhs)) { p->depth--; return NO; }
        } else {
            break;
        }
    }
    p->depth--;
    *out = lhs;
    return YES;
}

static BOOL parseTerm(CalcParser *p, double *out) {
    double lhs = 0.0;
    if (!parseUnary(p, &lhs)) return NO;

    for (;;) {
        parserSkipWS(p);
        if (p->pos >= p->len) break;
        char c = p->src[p->pos];
        if (c == '*') {
            p->pos++;
            double rhs = 0.0;
            if (!parseUnary(p, &rhs)) return NO;
            if (!parserCheckFinite(p, lhs * rhs, &lhs)) return NO;
        } else if (c == '/') {
            p->pos++;
            double rhs = 0.0;
            if (!parseUnary(p, &rhs)) return NO;
            if (rhs == 0.0) return parserSetError(p, @"Division by zero");
            if (!parserCheckFinite(p, lhs / rhs, &lhs)) return NO;
        } else if (p->pos + 3 <= p->len &&
                   strncasecmp(p->src + p->pos, "mod", 3) == 0 &&
                   (p->pos + 3 == p->len || !isalnum((unsigned char)p->src[p->pos + 3]))) {
            p->pos += 3;
            double rhs = 0.0;
            if (!parseUnary(p, &rhs)) return NO;
            if (rhs == 0.0) return parserSetError(p, @"Modulo by zero");
            if (!parserCheckFinite(p, fmod(lhs, rhs), &lhs)) return NO;
        } else if (startsImplicitFactor(p)) {
            double rhs = 0.0;
            if (!parsePower(p, &rhs)) return NO;
            if (!parserCheckFinite(p, lhs * rhs, &lhs)) return NO;
        } else {
            break;
        }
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
        p->pos++;
        double expVal = 0.0;
        if (!parseUnary(p, &expVal)) return NO;
        if (base < 0.0 && floor(expVal) != expVal) {
            return parserSetError(p, @"Domain error: negative base with fractional exponent");
        }
        double res = pow(base, expVal);
        return parserCheckFinite(p, res, out);
    }
    *out = base;
    return YES;
}

static BOOL parsePostfix(CalcParser *p, double *out) {
    double v = 0.0;
    if (!parsePrimary(p, &v)) return NO;

    for (;;) {
        parserSkipWS(p);
        if (p->pos >= p->len) break;
        if (p->src[p->pos] == '!') {
            p->pos++;
            NSString *err = nil;
            double res = 0.0;
            if (![EMResponder safeFactorial:v result:&res error:&err]) {
                return parserSetError(p, err ?: @"Factorial error");
            }
            v = res;
        } else if (p->src[p->pos] == '%') {
            p->pos++;
            if (!parserCheckFinite(p, v * 0.01, &v)) return NO;
        } else {
            break;
        }
    }
    *out = v;
    return YES;
}

static BOOL parseFuncCall(CalcParser *p, const char *name, double *out) {
    parserSkipWS(p);
    if (p->pos >= p->len || p->src[p->pos] != '(') {
        return parserSetError(p, [NSString stringWithFormat:@"Expected '(' after %s", name]);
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
                return parserSetError(p, [NSString stringWithFormat:@"Too many arguments to %s()", name]);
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
            return parserSetError(p, @"Mismatched parentheses");
        }
    }

    NSString *err = nil;
    double res = 0.0;

    if (strcasecmp(name, "rand") == 0) {
        if (argc != 0) return parserSetError(p, @"rand() takes no arguments");
        *out = [p->responder generate_random_num];
        return YES;
    }

    // Two-argument functions
    if (strcasecmp(name, "npr") == 0) {
        if (argc != 2) return parserSetError(p, @"nPr(n, r) requires 2 arguments");
        if (![EMResponder safePermutation:args[0] r:args[1] result:&res error:&err])
            return parserSetError(p, err);
        *out = res;
        return YES;
    }
    if (strcasecmp(name, "ncr") == 0) {
        if (argc != 2) return parserSetError(p, @"nCr(n, r) requires 2 arguments");
        if (![EMResponder safeCombination:args[0] r:args[1] result:&res error:&err])
            return parserSetError(p, err);
        *out = res;
        return YES;
    }
    if (strcasecmp(name, "xroot") == 0) {
        if (argc != 2) return parserSetError(p, @"xroot(x, y) requires 2 arguments");
        if (![EMResponder safeXRoot:args[0] degree:args[1] result:&res error:&err])
            return parserSetError(p, err);
        *out = res;
        return YES;
    }
    if (strcasecmp(name, "pow") == 0) {
        if (argc != 2) return parserSetError(p, @"pow(x, y) requires 2 arguments");
        if (args[0] < 0.0 && floor(args[1]) != args[1])
            return parserSetError(p, @"Domain error: negative base with fractional exponent");
        return parserCheckFinite(p, pow(args[0], args[1]), out);
    }
    if (strcasecmp(name, "mod") == 0) {
        if (argc != 2) return parserSetError(p, @"mod(x, y) requires 2 arguments");
        if (args[1] == 0.0) return parserSetError(p, @"Modulo by zero");
        return parserCheckFinite(p, fmod(args[0], args[1]), out);
    }

    // One-argument functions
    if (argc != 1) {
        return parserSetError(p, [NSString stringWithFormat:@"%s() requires 1 argument", name]);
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
        if (x <= 0.0) return parserSetError(p, @"Domain error: ln requires positive input");
        return parserCheckFinite(p, log(x), out);
    }
    if (strcasecmp(name, "log") == 0 || strcasecmp(name, "log10") == 0) {
        if (x <= 0.0) return parserSetError(p, @"Domain error: log requires positive input");
        return parserCheckFinite(p, log10(x), out);
    }
    if (strcasecmp(name, "log2") == 0) {
        if (x <= 0.0) return parserSetError(p, @"Domain error: log2 requires positive input");
        return parserCheckFinite(p, log2(x), out);
    }
    if (strcasecmp(name, "exp") == 0) return parserCheckFinite(p, exp(x), out);
    if (strcasecmp(name, "pow10") == 0) return parserCheckFinite(p, pow(10.0, x), out);
    if (strcasecmp(name, "sqrt") == 0) {
        if (x < 0.0) return parserSetError(p, @"Domain error: square root of negative number");
        return parserCheckFinite(p, sqrt(x), out);
    }
    if (strcasecmp(name, "cbrt") == 0) return parserCheckFinite(p, cbrt(x), out);
    if (strcasecmp(name, "abs") == 0) return parserCheckFinite(p, fabs(x), out);
    if (strcasecmp(name, "sq") == 0) return parserCheckFinite(p, x * x, out);
    if (strcasecmp(name, "cube") == 0) return parserCheckFinite(p, x * x * x, out);
    if (strcasecmp(name, "inv") == 0) {
        if (x == 0.0) return parserSetError(p, @"Division by zero");
        return parserCheckFinite(p, 1.0 / x, out);
    }
    if (strcasecmp(name, "fact") == 0) {
        if (![EMResponder safeFactorial:x result:&res error:&err]) return parserSetError(p, err);
        *out = res; return YES;
    }
    if (strcasecmp(name, "floor") == 0) return parserCheckFinite(p, floor(x), out);
    if (strcasecmp(name, "ceil") == 0) return parserCheckFinite(p, ceil(x), out);
    if (strcasecmp(name, "round") == 0) return parserCheckFinite(p, round(x), out);

    return parserSetError(p, [NSString stringWithFormat:@"Unknown function '%s'", name]);
}

static BOOL parsePrimary(CalcParser *p, double *out) {
    parserSkipWS(p);
    if (p->pos >= p->len) return parserSetError(p, @"Unexpected end of expression");

    unsigned char c = (unsigned char)p->src[p->pos];

    // Parenthesized sub-expression
    if (c == '(') {
        p->pos++;
        double v = 0.0;
        if (!parseExpr(p, &v)) return NO;
        parserSkipWS(p);
        if (p->pos >= p->len || p->src[p->pos] != ')') {
            return parserSetError(p, @"Mismatched parentheses");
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
        if (end == start) return parserSetError(p, @"Invalid number");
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
        if (nlen >= 32) return parserSetError(p, @"Identifier too long");
        char ident[32];
        memcpy(ident, p->src + start, nlen);
        ident[nlen] = '\0';

        parserSkipWS(p);
        if (p->pos < p->len && p->src[p->pos] == '(') {
            return parseFuncCall(p, ident, out);
        }

        if (strcasecmp(ident, "pi") == 0) { *out = M_PI; return YES; }
        if (strcasecmp(ident, "e") == 0)  { *out = M_E; return YES; }
        if (strcasecmp(ident, "tau") == 0) { *out = 2.0 * M_PI; return YES; }
        if (strcasecmp(ident, "ans") == 0) {
            *out = p->hasAnswer ? p->lastAnswer : 0.0;
            return YES;
        }
        return parserSetError(p, [NSString stringWithFormat:@"Unknown symbol '%s'", ident]);
    }

    return parserSetError(p, [NSString stringWithFormat:@"Unexpected character '%c'", c]);
}

// ============================================================================
// LMCalcEngine implementation
// ============================================================================

@interface LMCalcEngine ()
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
    [self loadState];
    return self;
}

- (void)dealloc {
    [responder release];
    [history release];
    [statePath release];
    [super dealloc];
}

- (EMResponder *)responder { return responder; }

- (AngleType)angleType { return [responder angleType]; }
- (void)setAngleType:(AngleType)type {
    [responder setAngleType:type];
    [self saveState];
}

- (NSString *)angleLabel {
    switch ([responder angleType]) {
        case DEGREE: return @"DEG";
        case RADIAN: return @"RAD";
        case GRADIENT: return @"GRAD";
    }
    return @"DEG";
}

- (double)lastAnswer { return lastAnswer; }
- (BOOL)hasAnswer { return hasAnswer; }

+ (NSString *)normalizeForParser:(NSString *)expr {
    if (!expr) return @"";
    NSMutableString *s = [NSMutableString stringWithString:expr];
    [s replaceOccurrencesOfString:@"×" withString:@"*" options:0 range:NSMakeRange(0, [s length])];
    [s replaceOccurrencesOfString:@"·" withString:@"*" options:0 range:NSMakeRange(0, [s length])];
    [s replaceOccurrencesOfString:@"÷" withString:@"/" options:0 range:NSMakeRange(0, [s length])];
    [s replaceOccurrencesOfString:@"−" withString:@"-" options:0 range:NSMakeRange(0, [s length])];
    [s replaceOccurrencesOfString:@"–" withString:@"-" options:0 range:NSMakeRange(0, [s length])];
    [s replaceOccurrencesOfString:@"π" withString:@"pi" options:0 range:NSMakeRange(0, [s length])];
    [s replaceOccurrencesOfString:@"√(" withString:@"sqrt(" options:0 range:NSMakeRange(0, [s length])];
    [s replaceOccurrencesOfString:@"√" withString:@"sqrt(" options:0 range:NSMakeRange(0, [s length])];
    [s replaceOccurrencesOfString:@"∛(" withString:@"cbrt(" options:0 range:NSMakeRange(0, [s length])];
    [s replaceOccurrencesOfString:@"²" withString:@"^2" options:0 range:NSMakeRange(0, [s length])];
    [s replaceOccurrencesOfString:@"³" withString:@"^3" options:0 range:NSMakeRange(0, [s length])];
    return s;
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
    if (fabs(value) < 1e-15) value = 0.0;
    if (value == 0.0) return @"0";

    double mag = fabs(value);
    char buf[64];
    if (mag >= 1e12 || mag < 1e-7) {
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

+ (NSString *)sanitizePastedText:(NSString *)raw {
    if (!raw || ![raw length]) return @"";
    NSString *trimmed = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    // Strip thousands commas only when surrounded by digits (preserve function arg commas like nCr(10, 3))
    NSMutableString *out = [NSMutableString stringWithCapacity:[trimmed length]];
    NSUInteger n = [trimmed length];
    for (NSUInteger i = 0; i < n && [out length] < kMaxExprBytes; i++) {
        unichar ch = [trimmed characterAtIndex:i];
        if (ch < 32 || ch == 127) continue;
        if ((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') ||
            ch == '.' || ch == '+' || ch == '-' || ch == '*' || ch == '/' ||
            ch == '^' || ch == '(' || ch == ')' || ch == '!' || ch == '%' ||
            ch == ',' || ch == ' ' || ch == 0x00D7 || ch == 0x00F7 ||
            ch == 0x2212 || ch == 0x03C0 || ch == 0x221A) {
            [out appendFormat:@"%C", ch];
        }
    }
    return out;
}

- (BOOL)evaluateExpression:(NSString *)expr
                    result:(double *)outValue
                 formatted:(NSString **)outFormatted
                     error:(NSString **)outError
             recordHistory:(BOOL)record {
    NSString *trimmed = [expr stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![trimmed length]) {
        if (outError) *outError = @"Enter an expression";
        return NO;
    }

    NSString *norm = [LMCalcEngine normalizeForParser:trimmed];
    const char *utf8 = [norm UTF8String];
    if (!utf8) {
        if (outError) *outError = @"Invalid input encoding";
        return NO;
    }
    size_t len = strlen(utf8);
    if (len > kMaxExprBytes) {
        if (outError) *outError = @"Expression too long";
        return NO;
    }

    // Auto-close unmatched trailing parentheses only for preview? No, strict for explicit eval,
    // so syntax errors are caught reliably.
    CalcParser p;
    memset(&p, 0, sizeof(p));
    p.src = utf8;
    p.pos = 0;
    p.len = len;
    p.depth = 0;
    p.angleType = [responder angleType];
    p.lastAnswer = lastAnswer;
    p.hasAnswer = hasAnswer;
    p.responder = responder;
    p.error = nil;

    double val = 0.0;
    if (!parseExpr(&p, &val)) {
        if (outError) *outError = p.error ?: @"Invalid expression";
        return NO;
    }
    parserSkipWS(&p);
    if (p.pos < p.len) {
        if (outError) *outError = [NSString stringWithFormat:@"Unexpected token near '%s'", p.src + p.pos];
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
        [self saveState];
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
    [self saveState];
}

- (void)memoryStore:(double)val {
    if (isnan(val) || isinf(val)) return;
    memoryValue = val;
    hasMemory = YES;
    [self saveState];
}

- (void)memoryAdd:(double)val {
    [self memoryStore:memoryValue + val];
}

- (void)memorySubtract:(double)val {
    [self memoryStore:memoryValue - val];
}

- (NSArray *)history { return history; }

- (void)clearHistory {
    [history removeAllObjects];
    [self saveState];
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
    [self saveState];
}

- (void)saveState {
    if (![statePath length]) return;
    NSString *dir = [statePath stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES attributes:nil error:NULL];
    NSMutableDictionary *root = [NSMutableDictionary dictionaryWithDictionary:[self snapshot]];
    [root setObject:[history valueForKey:@"dictionaryRepresentation"] forKey:@"history"];
    [root writeToFile:statePath atomically:YES];
}

- (void)applyState:(NSDictionary *)root {
    NSNumber *ang = [root objectForKey:@"angleType"];
    if (ang) [responder setAngleType:(AngleType)[ang intValue]];
    NSNumber *mem = [root objectForKey:@"memoryValue"];
    NSNumber *hasM = [root objectForKey:@"hasMemory"];
    if (mem) memoryValue = [mem doubleValue];
    if (hasM) hasMemory = [hasM boolValue];
    NSNumber *ans = [root objectForKey:@"lastAnswer"];
    NSNumber *hasA = [root objectForKey:@"hasAnswer"];
    if (ans) lastAnswer = [ans doubleValue];
    if (hasA) hasAnswer = [hasA boolValue];
    [responder setCurrentValue:lastAnswer];
    [history setArray:[root objectForKey:@"history"] ?: [NSArray array]];
}

- (void)loadState {
    if (![statePath length]) return;
    NSMutableDictionary *root = [NSMutableDictionary dictionaryWithContentsOfFile:statePath];
    if (![root isKindOfClass:[NSMutableDictionary class]]) return;
    NSMutableArray *items = [NSMutableArray array];
    NSArray *histDicts = [root objectForKey:@"history"];
    if ([histDicts isKindOfClass:[NSArray class]]) {
        for (NSDictionary *d in histDicts) {
            LMCalcHistoryItem *item = [LMCalcHistoryItem itemFromDictionary:d];
            if (item) [items addObject:item];
            if ([items count] >= kMaxHistory) break;
        }
    }
    [root setObject:items forKey:@"history"];
    [self applyState:root];
}

@end
