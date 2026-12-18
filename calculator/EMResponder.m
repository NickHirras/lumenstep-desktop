// SPDX-License-Identifier: GPL-2.0-or-later
//
//  EMResponder.m
//  EdenMath — adapted for Lumen Calculator
//
//  Original code:
//  Created by admin on Thu Feb 21 2002.
//  Copyright (c) 2002-2004 Edenwaith. All rights reserved.
//  Copyright (c) 2004 Rob Burns.
//
//  Modernizations and safety fixes for LumenStep (2026):
//  - Safe division/modulo/root/log/trig domain checks with explicit error text.
//  - Exact iterative integer factorial + tgamma fallback, bounded at 170.
//  - Overflow-resistant nPr and nCr combinatorics.
//  - Accurate negative cube roots using cbrt().

#import "EMResponder.h"
#include <math.h>
#include <stdlib.h>
#include <time.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif
#ifndef M_E
#define M_E 2.71828182845904523536
#endif

// Snap exact axis angles only. A small nonzero angle must keep its
// magnitude so it can participate in a later calculation.
static double halfTurn(AngleType type) {
    return type == DEGREE ? 180.0 : type == GRADIENT ? 200.0 : M_PI;
}

static BOOL checkFinite(double v, double *out, NSString **err) {
    if (isnan(v)) {
        if (err) *err = @"Undefined result";
        return NO;
    }
    if (isinf(v)) {
        if (err) *err = @"Result overflow";
        return NO;
    }
    if (out) *out = (v == 0.0) ? 0.0 : v;
    return YES;
}

@implementation EMResponder

- (id)init {
    self = [super init];
    if (!self) return nil;
    static BOOL seeded = NO;
    if (!seeded) {
        srand((unsigned int)time(NULL));
        seeded = YES;
    }
    current_value   = 0.0;
    previous_value  = 0.0;
    op_type         = NO_OP;
    angle_type      = DEGREE;
    e_value         = M_E;
    trailing_digits = 0;
    isNewDigit      = YES;
    last_error      = nil;
    return self;
}

- (void)dealloc {
    [last_error release];
    [super dealloc];
}

- (void)setErrorMessage:(NSString *)msg {
    if (last_error != msg) {
        [last_error release];
        last_error = [msg copy];
    }
}

- (NSString *)lastError {
    return last_error;
}

- (void)clearError {
    [self setErrorMessage:nil];
}

- (double)getCurrentValue {
    return current_value;
}

- (int)getTrailingDigits {
    if (trailing_digits < 0) trailing_digits = 0;
    else if (trailing_digits > 10) trailing_digits = 10;
    return trailing_digits;
}

- (void)setCurrentValue:(double)num {
    if (isnan(num) || isinf(num)) {
        [self setErrorMessage:@"Invalid number"];
        return;
    }
    [self clearError];
    current_value = (num == 0.0) ? 0.0 : num;
}

- (void)setState:(NSDictionary *)stateDictionary {
    current_value   = [[stateDictionary objectForKey:@"current_value"] doubleValue];
    previous_value  = [[stateDictionary objectForKey:@"previous_value"] doubleValue];
    op_type         = (OpType)[[stateDictionary objectForKey:@"op_type"] intValue];
    trailing_digits = [[stateDictionary objectForKey:@"trailing_digits"] intValue];
    isNewDigit      = [[stateDictionary objectForKey:@"isNewDigit"] boolValue];
    if ([stateDictionary objectForKey:@"angle_type"]) {
        angle_type = (AngleType)[[stateDictionary objectForKey:@"angle_type"] intValue];
    }
    [self clearError];
}

- (NSDictionary *)state {
    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithDouble:current_value], @"current_value",
        [NSNumber numberWithDouble:previous_value], @"previous_value",
        [NSNumber numberWithInt:(int)op_type], @"op_type",
        [NSNumber numberWithInt:(int)angle_type], @"angle_type",
        [NSNumber numberWithInt:trailing_digits], @"trailing_digits",
        [NSNumber numberWithBool:isNewDigit], @"isNewDigit",
        nil];
}

- (void)newDigit:(int)digit {
    if (digit < 0 || digit > 9) return;
    [self clearError];
    if (isNewDigit) {
        previous_value = current_value;
        isNewDigit = NO;
        current_value = digit;
    } else {
        BOOL negative = (current_value < 0.0);
        double mag = fabs(current_value);
        if (trailing_digits == 0) {
            mag = mag * 10.0 + digit;
        } else {
            mag = mag + (digit / pow(10.0, trailing_digits));
            trailing_digits++;
        }
        current_value = negative ? -mag : mag;
    }
}

- (void)period {
    [self clearError];
    if (isNewDigit) {
        current_value = 0.0;
        isNewDigit = NO;
    }
    if (trailing_digits == 0) {
        trailing_digits = 1;
    }
}

- (void)pi {
    [self clearError];
    current_value   = M_PI;
    trailing_digits = 0;
    isNewDigit      = YES;
}

- (void)trig_constant:(double)trig_const {
    [self clearError];
    current_value   = trig_const;
    trailing_digits = 0;
    isNewDigit      = YES;
}

- (void)e {
    [self clearError];
    current_value   = e_value;
    trailing_digits = 0;
    isNewDigit      = YES;
}

- (void)clear {
    current_value   = 0.0;
    previous_value  = 0.0;
    op_type         = NO_OP;
    trailing_digits = 0;
    isNewDigit      = YES;
    [self clearError];
}

- (void)operation:(OpType)new_op_type {
    if (op_type != NO_OP) {
        [self enter];
        if (last_error) return;
    }
    previous_value  = current_value;
    isNewDigit      = YES;
    op_type         = new_op_type;
    trailing_digits = 0;
}

- (void)enter {
    [self clearError];
    double res = current_value;
    NSString *err = nil;
    BOOL ok = YES;

    switch (op_type) {
        case NO_OP:
            break;
        case ADD_OP:
            ok = checkFinite(previous_value + current_value, &res, &err);
            break;
        case SUBTRACT_OP:
            ok = checkFinite(previous_value - current_value, &res, &err);
            break;
        case MULTIPLY_OP:
            ok = checkFinite(previous_value * current_value, &res, &err);
            break;
        case DIVIDE_OP:
            if (current_value == 0.0) {
                err = @"Division by zero";
                ok = NO;
            } else {
                ok = checkFinite(previous_value / current_value, &res, &err);
            }
            break;
        case EXPONENT_OP:
            if (previous_value < 0.0 && floor(current_value) != current_value) {
                err = @"Domain error: negative base with fractional exponent";
                ok = NO;
            } else {
                ok = checkFinite(pow(previous_value, current_value), &res, &err);
            }
            break;
        case XROOT_OP:
            ok = [EMResponder safeXRoot:previous_value degree:current_value result:&res error:&err];
            break;
        case MOD_OP:
            if (current_value == 0.0) {
                err = @"Modulo by zero";
                ok = NO;
            } else {
                ok = checkFinite(fmod(previous_value, current_value), &res, &err);
            }
            break;
        case EE_OP:
            ok = checkFinite(previous_value * pow(10.0, current_value), &res, &err);
            break;
        case NPR_OP:
            ok = [EMResponder safePermutation:previous_value r:current_value result:&res error:&err];
            break;
        case NCR_OP:
            ok = [EMResponder safeCombination:previous_value r:current_value result:&res error:&err];
            break;
    }

    if (ok) {
        current_value = res;
    } else {
        [self setErrorMessage:err ?: @"Calculation error"];
    }
    previous_value  = 0.0;
    op_type         = NO_OP;
    trailing_digits = 0;
    isNewDigit      = YES;
}

// ============================================================================
// Algebraic functions
// ============================================================================

- (void)reverse_sign {
    [self clearError];
    current_value = (current_value == 0.0) ? 0.0 : -current_value;
}

- (void)percentage {
    [self clearError];
    current_value = current_value * 0.01;
    isNewDigit = YES;
    trailing_digits = 0;
}

- (void)squared {
    [self clearError];
    double res = 0.0;
    NSString *err = nil;
    if (checkFinite(current_value * current_value, &res, &err)) current_value = res;
    else [self setErrorMessage:err];
    isNewDigit = YES;
}

- (void)cubed {
    [self clearError];
    double res = 0.0;
    NSString *err = nil;
    if (checkFinite(current_value * current_value * current_value, &res, &err)) current_value = res;
    else [self setErrorMessage:err];
    isNewDigit = YES;
}

- (void)square_root {
    [self clearError];
    if (current_value < 0.0) {
        [self setErrorMessage:@"Domain error: square root of negative number"];
    } else {
        current_value = sqrt(current_value);
    }
    isNewDigit = YES;
}

- (void)cubed_root {
    [self clearError];
    current_value = cbrt(current_value);
    isNewDigit = YES;
}

- (void)ln {
    [self clearError];
    if (current_value <= 0.0) {
        [self setErrorMessage:@"Domain error: ln requires positive input"];
    } else {
        current_value = log(current_value);
    }
    isNewDigit = YES;
}

- (void)logarithm {
    [self clearError];
    if (current_value <= 0.0) {
        [self setErrorMessage:@"Domain error: log requires positive input"];
    } else {
        current_value = log10(current_value);
    }
    isNewDigit = YES;
}

- (void)factorial {
    [self clearError];
    double res = 0.0;
    NSString *err = nil;
    if ([EMResponder safeFactorial:current_value result:&res error:&err]) {
        current_value = res;
    } else {
        [self setErrorMessage:err];
    }
    trailing_digits = 0;
    isNewDigit = YES;
}

- (double)factorial:(double)n {
    double res = 0.0;
    if ([EMResponder safeFactorial:n result:&res error:NULL]) return res;
    return NAN;
}

- (void)powerE {
    [self clearError];
    double res = 0.0;
    NSString *err = nil;
    if (checkFinite(exp(current_value), &res, &err)) current_value = res;
    else [self setErrorMessage:err];
    isNewDigit = YES;
}

- (void)power10 {
    [self clearError];
    double res = 0.0;
    NSString *err = nil;
    if (checkFinite(pow(10.0, current_value), &res, &err)) current_value = res;
    else [self setErrorMessage:err];
    isNewDigit = YES;
}

- (void)inverse {
    [self clearError];
    if (current_value == 0.0) {
        [self setErrorMessage:@"Division by zero"];
    } else {
        double res = 0.0;
        NSString *err = nil;
        if (checkFinite(1.0 / current_value, &res, &err)) current_value = res;
        else [self setErrorMessage:err];
    }
    isNewDigit = YES;
}

// ============================================================================
// Trigonometric functions
// ============================================================================

- (AngleType)angleType {
    return angle_type;
}

- (void)setAngleType:(AngleType)aType {
    angle_type = aType;
}

- (double)deg_to_rad:(double)degrees {
    return (degrees * M_PI) / 180.0;
}

- (double)rad_to_deg:(double)radians {
    return (radians * 180.0) / M_PI;
}

- (double)grad_to_rad:(double)gradients {
    return (gradients * M_PI) / 200.0;
}

- (double)rad_to_grad:(double)radians {
    return (radians * 200.0) / M_PI;
}

- (double)angleToRadians:(double)angle {
    if (angle_type == DEGREE) return [self deg_to_rad:angle];
    if (angle_type == GRADIENT) return [self grad_to_rad:angle];
    return angle;
}

- (double)radiansToAngle:(double)radians {
    if (angle_type == DEGREE) return [self rad_to_deg:radians];
    if (angle_type == GRADIENT) return [self rad_to_grad:radians];
    return radians;
}

- (void)sine {
    [self clearError];
    double res = 0.0;
    NSString *err = nil;
    if ([EMResponder safeSine:current_value angleType:angle_type result:&res error:&err]) current_value = res;
    else [self setErrorMessage:err];
    isNewDigit = YES;
}

- (void)cosine {
    [self clearError];
    double res = 0.0;
    NSString *err = nil;
    if ([EMResponder safeCosine:current_value angleType:angle_type result:&res error:&err]) current_value = res;
    else [self setErrorMessage:err];
    isNewDigit = YES;
}

- (void)tangent {
    [self clearError];
    double res = 0.0;
    NSString *err = nil;
    if ([EMResponder safeTangent:current_value angleType:angle_type result:&res error:&err]) current_value = res;
    else [self setErrorMessage:err];
    isNewDigit = YES;
}

- (void)arcsine {
    [self clearError];
    double res = 0.0;
    NSString *err = nil;
    if ([EMResponder safeArcsine:current_value angleType:angle_type result:&res error:&err]) current_value = res;
    else [self setErrorMessage:err];
    isNewDigit = YES;
}

- (void)arccosine {
    [self clearError];
    double res = 0.0;
    NSString *err = nil;
    if ([EMResponder safeArccosine:current_value angleType:angle_type result:&res error:&err]) current_value = res;
    else [self setErrorMessage:err];
    isNewDigit = YES;
}

- (void)arctangent {
    [self clearError];
    double res = 0.0;
    NSString *err = nil;
    if ([EMResponder safeArctangent:current_value angleType:angle_type result:&res error:&err]) current_value = res;
    else [self setErrorMessage:err];
    isNewDigit = YES;
}

// ============================================================================
// Probability & safe static helpers
// ============================================================================

- (double)generate_random_num {
    return (double)rand() / ((double)RAND_MAX + 1.0);
}

- (void)random_num {
    [self clearError];
    current_value = [self generate_random_num];
    isNewDigit = YES;
}

+ (BOOL)safeFactorial:(double)n result:(double *)outVal error:(NSString **)err {
    if (isnan(n) || isinf(n)) {
        if (err) *err = @"Invalid factorial argument";
        return NO;
    }
    if (n > 170.0) {
        if (err) *err = @"Factorial overflow (max 170!)";
        return NO;
    }
    if (n < 0.0 && fabs(n - round(n)) < 1e-12) {
        if (err) *err = @"Domain error: factorial of negative integer";
        return NO;
    }
    if (n >= 0.0 && fabs(n - round(n)) < 1e-12) {
        int k = (int)llround(n);
        double acc = 1.0;
        for (int i = 2; i <= k; i++) {
            acc *= (double)i;
        }
        return checkFinite(acc, outVal, err);
    }
    return checkFinite(tgamma(n + 1.0), outVal, err);
}

+ (BOOL)safePermutation:(double)n r:(double)r result:(double *)outVal error:(NSString **)err {
    if (isnan(n) || isnan(r) || n < 0.0 || r < 0.0 || r > n ||
        fabs(n - round(n)) > 1e-12 || fabs(r - round(r)) > 1e-12) {
        if (err) *err = @"Domain error: nPr requires integers 0 ≤ r ≤ n";
        return NO;
    }
    if (n > 1000000.0) {
        if (err) *err = @"Result overflow";
        return NO;
    }
    long long ni = llround(n);
    long long ri = llround(r);
    double acc = 1.0;
    for (long long i = 0; i < ri; i++) {
        acc *= (double)(ni - i);
        if (isinf(acc)) {
            if (err) *err = @"Result overflow";
            return NO;
        }
    }
    return checkFinite(acc, outVal, err);
}

+ (BOOL)safeCombination:(double)n r:(double)r result:(double *)outVal error:(NSString **)err {
    if (isnan(n) || isnan(r) || n < 0.0 || r < 0.0 || r > n ||
        fabs(n - round(n)) > 1e-12 || fabs(r - round(r)) > 1e-12) {
        if (err) *err = @"Domain error: nCr requires integers 0 ≤ r ≤ n";
        return NO;
    }
    if (n > 1000000.0) {
        if (err) *err = @"Result overflow";
        return NO;
    }
    long long ni = llround(n);
    long long ri = llround(r);
    if (ri > ni - ri) ri = ni - ri;
    double acc = 1.0;
    for (long long i = 1; i <= ri; i++) {
        acc = (acc * (double)(ni - ri + i)) / (double)i;
        if (isinf(acc)) {
            if (err) *err = @"Result overflow";
            return NO;
        }
    }
    return checkFinite(acc, outVal, err);
}

+ (BOOL)safeXRoot:(double)x degree:(double)y result:(double *)outVal error:(NSString **)err {
    if (y == 0.0) {
        if (err) *err = @"Domain error: zeroth root is undefined";
        return NO;
    }
    if (x < 0.0) {
        if (fabs(y - round(y)) < 1e-12 && (llabs(llround(y)) % 2 == 1)) {
            return checkFinite(-pow(-x, 1.0 / y), outVal, err);
        }
        if (err) *err = @"Domain error: even root of negative number";
        return NO;
    }
    return checkFinite(pow(x, 1.0 / y), outVal, err);
}

+ (double)toRadians:(double)x angleType:(AngleType)aType {
    if (aType == DEGREE) return (x * M_PI) / 180.0;
    if (aType == GRADIENT) return (x * M_PI) / 200.0;
    return x;
}

+ (double)fromRadians:(double)r angleType:(AngleType)aType {
    if (aType == DEGREE) return (r * 180.0) / M_PI;
    if (aType == GRADIENT) return (r * 200.0) / M_PI;
    return r;
}

+ (BOOL)safeSine:(double)x angleType:(AngleType)aType result:(double *)outVal error:(NSString **)err {
    double r = [self toRadians:x angleType:aType];
    return checkFinite(fmod(x,halfTurn(aType)) == 0 ? 0 : sin(r), outVal, err);
}

+ (BOOL)safeCosine:(double)x angleType:(AngleType)aType result:(double *)outVal error:(NSString **)err {
    double r = [self toRadians:x angleType:aType];
    return checkFinite(fabs(remainder(x,halfTurn(aType))) == halfTurn(aType)/2 ? 0 : cos(r), outVal, err);
}

+ (BOOL)safeTangent:(double)x angleType:(AngleType)aType result:(double *)outVal error:(NSString **)err {
    double r = [self toRadians:x angleType:aType];
    double c = cos(r);
    if (fabs(remainder(x,halfTurn(aType))) == halfTurn(aType)/2 || c == 0) {
        if (err) *err = @"Domain error: tangent undefined";
        return NO;
    }
    return checkFinite(fmod(x,halfTurn(aType)) == 0 ? 0 : sin(r)/c, outVal, err);
}

+ (BOOL)safeArcsine:(double)x angleType:(AngleType)aType result:(double *)outVal error:(NSString **)err {
    if (x < -1.0 || x > 1.0) {
        if (err) *err = @"Domain error: asin input must be in [-1, 1]";
        return NO;
    }
    return checkFinite([self fromRadians:asin(x) angleType:aType], outVal, err);
}

+ (BOOL)safeArccosine:(double)x angleType:(AngleType)aType result:(double *)outVal error:(NSString **)err {
    if (x < -1.0 || x > 1.0) {
        if (err) *err = @"Domain error: acos input must be in [-1, 1]";
        return NO;
    }
    return checkFinite([self fromRadians:acos(x) angleType:aType], outVal, err);
}

+ (BOOL)safeArctangent:(double)x angleType:(AngleType)aType result:(double *)outVal error:(NSString **)err {
    return checkFinite([self fromRadians:atan(x) angleType:aType], outVal, err);
}

@end
