// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#include <math.h>
#include "LumenTokens.h"

// Closed-form Android/Chromium SplineOverScroller + FlingBooster physics in
// 1x logical surface units (96 PPI). Because distance D(v0), duration T(v0)
// and normalized cubic Bezier progress y(t / T) are evaluated analytically
// from monotonic elapsed seconds, 60 Hz and 120+ Hz displays travel the exact
// same distance and settle smoothly to zero velocity at t = T.

static inline double LMScrollDecelerationRate(void) {
    return log(0.78) / log(0.9);
}

static inline double LMScrollPhysicalCoeff(void) {
    return LMScrollFlingFriction * (9.80665 * 39.37 * LMScrollLogicalPpi * 0.84);
}

static inline double LMScrollClampLaunch(double v0) {
    if (!isfinite(v0) || fabs(v0) < LMScrollLaunchMin) return 0.0;
    if (v0 > LMScrollLaunchMax) return LMScrollLaunchMax;
    if (v0 < -LMScrollLaunchMax) return -LMScrollLaunchMax;
    return v0;
}

static inline double LMScrollFlingBoost(double releaseVelocity, double carryVelocity) {
    double v = LMScrollClampLaunch(releaseVelocity);
    if (v == 0.0 || !isfinite(carryVelocity) || fabs(carryVelocity) < LMScrollFlywheelMin)
        return v;
    if ((v > 0.0 && carryVelocity > 0.0) || (v < 0.0 && carryVelocity < 0.0)) {
        v += carryVelocity;
        if (v > LMScrollBoostMax) v = LMScrollBoostMax;
        else if (v < -LMScrollBoostMax) v = -LMScrollBoostMax;
    }
    return v;
}

static inline double LMScrollFlingDistance(double v0) {
    if (!isfinite(v0) || fabs(v0) < LMScrollLaunchMin) return 0.0;
    double f = LMScrollPhysicalCoeff();
    double decel = LMScrollDecelerationRate();
    double l = log(LMScrollInflexion * fabs(v0) / f);
    double d = f * exp((decel / (decel - 1.0)) * l);
    return v0 < 0.0 ? -d : d;
}

static inline double LMScrollFlingDuration(double v0) {
    if (!isfinite(v0) || fabs(v0) < LMScrollLaunchMin) return 0.0;
    double f = LMScrollPhysicalCoeff();
    double decel = LMScrollDecelerationRate();
    double l = log(LMScrollInflexion * fabs(v0) / f);
    return exp(l / (decel - 1.0));
}

static inline void LMScrollSplineSample(double tau, double *outPosFrac, double *outVelCoef) {
    const double p1 = LMScrollStartTension * LMScrollInflexion;
    const double p2 = 1.0 - LMScrollEndTension * (1.0 - LMScrollInflexion);
    // D/T = inflexion × launch speed. The initial slope q1/p1 must
    // undo that factor so the coast starts at exactly the release speed.
    const double q1 = LMScrollStartTension;
    if (!isfinite(tau) || tau <= 0.0) {
        if (outPosFrac) *outPosFrac = 0.0;
        if (outVelCoef) *outVelCoef = p1 > 0.0 ? (q1 / p1) : 1.0;
        return;
    }
    if (tau >= 1.0) {
        if (outPosFrac) *outPosFrac = 1.0;
        if (outVelCoef) *outVelCoef = 0.0;
        return;
    }
    double lo = 0.0, hi = 1.0, u = tau;
    int iter;
    for (iter = 0; iter < 12; iter++) {
        double om = 1.0 - u;
        double x = 3.0 * om * om * u * p1 + 3.0 * om * u * u * p2 + u * u * u;
        double err = x - tau;
        if (fabs(err) < 1e-12) break;
        if (err < 0.0) lo = u;
        else hi = u;
        double dx = 3.0 * om * om * p1 + 6.0 * om * u * (p2 - p1) + 3.0 * u * u * (1.0 - p2);
        if (dx > 1e-9) {
            double next = u - err / dx;
            u = (next > lo && next < hi) ? next : 0.5 * (lo + hi);
        } else {
            u = 0.5 * (lo + hi);
        }
    }
    double om = 1.0 - u;
    if (outPosFrac)
        *outPosFrac = 3.0 * om * om * u * q1 + 3.0 * om * u * u + u * u * u;
    if (outVelCoef) {
        double dx = 3.0 * om * om * p1 + 6.0 * om * u * (p2 - p1) + 3.0 * u * u * (1.0 - p2);
        double dy = 3.0 * om * om * q1 + 6.0 * om * u * (1.0 - q1);
        *outVelCoef = dx > 1e-9 ? (dy / dx) : 0.0;
    }
}

static inline int LMScrollFlingEvaluate(double distance, double duration, double elapsed,
                                        double *outTravelled, double *outVelocity) {
    if (!isfinite(distance) || !isfinite(duration) || distance == 0.0 || duration <= 0.0) {
        if (outTravelled) *outTravelled = 0.0;
        if (outVelocity) *outVelocity = 0.0;
        return 0;
    }
    if (!isfinite(elapsed) || elapsed <= 0.0) {
        double velCoef = 0.0;
        LMScrollSplineSample(0.0, NULL, &velCoef);
        if (outTravelled) *outTravelled = 0.0;
        if (outVelocity) *outVelocity = (distance / duration) * velCoef;
        return 1;
    }
    if (elapsed >= duration) {
        if (outTravelled) *outTravelled = distance;
        if (outVelocity) *outVelocity = 0.0;
        return 0;
    }
    double posFrac = 0.0, velCoef = 0.0;
    LMScrollSplineSample(elapsed / duration, &posFrac, &velCoef);
    if (outTravelled) *outTravelled = distance * posFrac;
    if (outVelocity) *outVelocity = (distance / duration) * velCoef;
    return 1;
}
