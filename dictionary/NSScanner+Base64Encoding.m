/*  -*-objc-*-
 *  SPDX-License-Identifier: GPL-2.0-only
 *
 *  Dictionary Reader - A Dict client for GNUstep
 *  Copyright (C) 2006 Guenther Noack
 *
 *  Adapted for Lumen Dictionary (LumenStep, 2026):
 *  - Added fast C-string DICT Base64 decoder reusing the upstream indexInB64
 *    mapping for large offline Debian .index files (WordNet / GCIDE).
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

#import "NSScanner+Base64Encoding.h"

static NSString *b64 =
    @"ABCDEFGHIJKLMNOPQRSTUVWXYZ"
    @"abcdefghijklmnopqrstuvwxyz"
    @"0123456789+/";

int indexInB64(unichar unicharacter) {
    char character = (char)(unicharacter & 0xff);

    if (character >= 'A' && character <= 'Z') {
        return character - 'A';
    } else if (character >= 'a' && character <= 'z') {
        return character - 'a' + 26;
    } else if (character >= '0' && character <= '9') {
        return character - '0' + 52;
    } else if (character == '+') {
        return 62;
    } else if (character == '/') {
        return 63;
    } else {
        return -1;
    }
}

uint64_t lmDictDecodeBase64Bytes(const char *str, size_t len, BOOL *validOut) {
    if (!str || len == 0) {
        if (validOut) *validOut = NO;
        return 0;
    }
    uint64_t acc = 0;
    for (size_t i = 0; i < len; i++) {
        int v = indexInB64((unsigned char)str[i]);
        if (v < 0 || acc > (UINT64_MAX >> 6)) {
            if (validOut) *validOut = NO;
            return 0;
        }
        acc = (acc << 6) | (uint64_t)v;
    }
    if (validOut) *validOut = YES;
    return acc;
}

@implementation NSScanner (Base64Encoding)

- (BOOL)scanBase64Int:(int *)outputInteger {
    static NSCharacterSet *b64chars = nil;

    if (b64chars == nil) {
        b64chars = [[NSCharacterSet characterSetWithCharactersInString:b64] retain];
    }

    NSString *scanned = nil;
    if ([self scanCharactersFromSet:b64chars intoString:&scanned] == NO) {
        if (outputInteger) *outputInteger = 0;
        return NO;
    }

    int value = 0;
    for (NSUInteger i = 0; i < [scanned length]; i++) {
        int digit = indexInB64([scanned characterAtIndex:i]);
        if (digit < 0) return NO;
        value = value * 64 + digit;
    }
    if (outputInteger) *outputInteger = value;
    return YES;
}

@end
