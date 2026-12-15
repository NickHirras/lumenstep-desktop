// SPDX-License-Identifier: GPL-2.0-or-later
//
//  EMResponder.h
//  EdenMath — adapted for Lumen Calculator
//
//  Original code:
//  Created by admin on Thu Feb 21 2002.
//  Copyright (c) 2002-2004 Edenwaith. All rights reserved.
//  Copyright (c) 2004 Rob Burns.
//
//  Modernizations and safety fixes for LumenStep (2026).

#pragma once
#import <Foundation/Foundation.h>

typedef enum Op_Type {
    NO_OP       = 0,
    ADD_OP      = 1,
    SUBTRACT_OP = 2,
    MULTIPLY_OP = 3,
    DIVIDE_OP   = 4,
    EXPONENT_OP = 5,
    XROOT_OP    = 6,
    MOD_OP      = 7,
    EE_OP       = 8,
    NPR_OP      = 9,
    NCR_OP      = 10
} OpType;

typedef enum Angle_Type {
    DEGREE   = 0,
    RADIAN   = 1,
    GRADIENT = 2
} AngleType;

@interface EMResponder : NSObject {
    double current_value;
    double previous_value;
    double e_value;
    OpType op_type;
    AngleType angle_type;
    int trailing_digits;
    BOOL isNewDigit;
    NSString *last_error;
}

- (double)getCurrentValue;
- (int)getTrailingDigits;
- (void)setCurrentValue:(double)num;
- (NSString *)lastError;
- (void)clearError;
- (void)setState:(NSDictionary *)stateDictionary;
- (NSDictionary *)state;

- (void)newDigit:(int)digit;
- (void)period;
- (void)pi;
- (void)trig_constant:(double)trig_const;
- (void)e;

- (void)clear;
- (void)operation:(OpType)new_op_type;
- (void)enter;

// Algebraic functions
- (void)reverse_sign;
- (void)percentage;
- (void)squared;
- (void)cubed;
- (void)square_root;
- (void)cubed_root;
- (void)ln;
- (void)logarithm;
- (void)factorial;
- (double)factorial:(double)n;
- (void)powerE;
- (void)power10;
- (void)inverse;

// Trigonometric functions
- (AngleType)angleType;
- (void)setAngleType:(AngleType)aType;
- (double)deg_to_rad:(double)degrees;
- (double)rad_to_deg:(double)radians;
- (double)grad_to_rad:(double)gradients;
- (double)rad_to_grad:(double)radians;
- (double)angleToRadians:(double)angle;
- (double)radiansToAngle:(double)radians;
- (void)sine;
- (void)cosine;
- (void)tangent;
- (void)arcsine;
- (void)arccosine;
- (void)arctangent;

// Probability & combinatorics
- (double)generate_random_num;
- (void)random_num;

// Safe static scientific helpers shared with expression evaluation
+ (BOOL)safeFactorial:(double)n result:(double *)outVal error:(NSString **)err;
+ (BOOL)safePermutation:(double)n r:(double)r result:(double *)outVal error:(NSString **)err;
+ (BOOL)safeCombination:(double)n r:(double)r result:(double *)outVal error:(NSString **)err;
+ (BOOL)safeXRoot:(double)x degree:(double)y result:(double *)outVal error:(NSString **)err;
+ (BOOL)safeSine:(double)x angleType:(AngleType)aType result:(double *)outVal error:(NSString **)err;
+ (BOOL)safeCosine:(double)x angleType:(AngleType)aType result:(double *)outVal error:(NSString **)err;
+ (BOOL)safeTangent:(double)x angleType:(AngleType)aType result:(double *)outVal error:(NSString **)err;
+ (BOOL)safeArcsine:(double)x angleType:(AngleType)aType result:(double *)outVal error:(NSString **)err;
+ (BOOL)safeArccosine:(double)x angleType:(AngleType)aType result:(double *)outVal error:(NSString **)err;
+ (BOOL)safeArctangent:(double)x angleType:(AngleType)aType result:(double *)outVal error:(NSString **)err;

@end
