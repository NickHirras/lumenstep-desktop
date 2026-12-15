// SPDX-License-Identifier: GPL-2.0-or-later
// Lumen Chess — Original vector Staunton chess piece renderer (AppKit NSBezierPath).
#pragma once
#import <AppKit/AppKit.h>
#import "LCChessEngine.h"

// Draws an original vector Staunton piece centered inside rect (flipped coordinates).
// Set shadow=YES for board pieces, shadow=NO for compact icons/badges.
void LCDrawChessPiece(LCPieceType type, LCColor color, NSRect rect, BOOL shadow, CGFloat alpha);
