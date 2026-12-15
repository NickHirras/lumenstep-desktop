/*  -*-objc-*-
 *  SPDX-License-Identifier: GPL-2.0-only
 *
 *  Dictionary Reader - A Dict client for GNUstep
 *  Copyright (C) 2006 Guenther Noack
 *
 *  Adapted for Lumen Dictionary (LumenStep, 2026).
 *
 *  This program is free software; you can redistribute it and/or modify
 *  it under the terms of the GNU General Public License version 2 as
 *  published by the Free Software Foundation.
 *
 *  This program is distributed in the hope that it will be useful,
 *  but WITHOUT ANY WARRANTY; without even the implied warranty of
 *  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 *  GNU General Public License for more details.
 *
 *  You should have received a copy of the GNU General Public License
 *  along with this program; if not, write to the Free Software
 *  Foundation, Inc., 59 Temple Place, Suite 330, Boston, MA  02111-1307  USA
 */

#pragma once
#import <Foundation/Foundation.h>
#include <stdint.h>

int indexInB64(unichar unicharacter);
uint64_t lmDictDecodeBase64Bytes(const char *str, size_t len, BOOL *validOut);

@interface NSScanner (Base64Encoding)
- (BOOL)scanBase64Int:(int *)outputInteger;
@end
