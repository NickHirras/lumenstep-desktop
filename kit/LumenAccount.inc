// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import "LumenAccount.h"

NSString *LMAccountPlainName(NSString *name) {
    // The name becomes one field of a record that colons and commas divide.
    NSArray *words = [(name ?: @"") componentsSeparatedByCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:@":,\n\r\t "]];
    NSMutableArray *kept = [NSMutableArray array];
    for (NSString *word in words) if ([word length]) [kept addObject:word];
    return [kept componentsJoinedByString:@" "];
}

BOOL LMAccountLoginIsValid(NSString *login, NSSet *taken) {
    NSUInteger length = [login length];
    if (!length || length > LMAccountLoginMaximum || [taken containsObject:login]) return NO;
    for (NSUInteger i = 0; i < length; i++) {
        unichar c = [login characterAtIndex:i];
        BOOL letter = c >= 'a' && c <= 'z', digit = c >= '0' && c <= '9';
        if (!(letter || (i && digit))) return NO;
    }
    return YES;
}

NSString *LMAccountLoginFromName(NSString *name, NSSet *taken) {
    NSString *trimmed = [(name ?: @"") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *first = [[trimmed componentsSeparatedByCharactersInSet:
        [NSCharacterSet whitespaceCharacterSet]] objectAtIndex:0];
    NSString *plain = [[first decomposedStringWithCanonicalMapping] lowercaseString];
    NSMutableString *login = [NSMutableString string];
    for (NSUInteger i = 0; i < [plain length] && [login length] < 24; i++) {
        unichar c = [plain characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || ([login length] && c >= '0' && c <= '9'))
            [login appendFormat:@"%c", (char)c];
    }
    if (LMAccountLoginIsValid(login, taken)) return login;
    // A name in another script, or one the system already uses.
    return LMAccountLoginIsValid(@"user", taken) ? @"user" : @"owner";
}

NSSet *LMAccountLoginsTaken(NSString *passwd, NSString *group) {
    NSMutableSet *taken = [NSMutableSet setWithObject:@"root"];
    for (NSString *table in [NSArray arrayWithObjects:passwd ?: @"", group ?: @"", nil]) {
        for (NSString *line in [table componentsSeparatedByString:@"\n"]) {
            NSString *entry = [[line componentsSeparatedByString:@":"] objectAtIndex:0];
            if ([entry length]) [taken addObject:entry];
        }
    }
    return taken;
}

NSString *LMAccountComputerName(NSString *login, NSString *chassis) {
    // SMBIOS chassis types: portables are 8-10, 14, 30-32. Desktops are 3-7, 13, 15, 35.
    NSInteger type = [chassis integerValue];
    NSString *kind = @"computer";
    if ((type >= 8 && type <= 10) || type == 14 || (type >= 30 && type <= 32)) kind = @"laptop";
    else if ((type >= 3 && type <= 7) || type == 13 || type == 15 || type == 35) kind = @"desktop";
    return [NSString stringWithFormat:@"%@-%@", [login length] ? login : @"lumenstep", kind];
}

BOOL LMAccountComputerNameIsValid(NSString *name) {
    NSUInteger length = [name length];
    if (!length || length > LMAccountComputerMaximum || [name isEqual:@"localhost"]) return NO;
    for (NSUInteger i = 0; i < length; i++) {
        unichar c = [name characterAtIndex:i];
        BOOL plain = (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9');
        if (!plain && !(c == '-' && i && i < length - 1)) return NO;
    }
    return YES;
}

NSString *LMAccountComputerNameFromTyped(NSString *typed) {
    return [[(typed ?: @"") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        lowercaseString];
}

BOOL LMAccountPasswordIsValid(NSString *password) {
    return [password length] >= LMAccountPasswordMinimum && [password rangeOfString:@"\n"].location == NSNotFound
        && [password rangeOfString:@"\r"].location == NSNotFound;
}
