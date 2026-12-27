// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <Foundation/Foundation.h>

// The rules for a new account, so that every flow that makes one accepts the
// same names and the same passwords: the installer, and the first start of a
// computer set up for someone else. Needs Foundation only. Import
// LumenAccount.inc once per program.

// The shortest password, in characters, the longest sign-in name and the
// longest name for a computer.
enum { LMAccountPasswordMinimum = 8, LMAccountLoginMaximum = 31, LMAccountComputerMaximum = 63 };

// The name as the account record can hold it: single spaces, and none of the
// characters that divide the record's fields. "" for nil.
NSString *LMAccountPlainName(NSString *name);
// A sign-in name people can type on any keyboard: a-z and 0-9, starting with
// a letter, no longer than LMAccountLoginMaximum and not one of taken.
BOOL LMAccountLoginIsValid(NSString *login, NSSet *taken);
// The sign-in name to propose for a name: its first word in plain letters, so
// "Zoë Müller" signs in as "zoe". A name in another script, or one that is
// taken, becomes "user", and "owner" when that is taken too.
NSString *LMAccountLoginFromName(NSString *name, NSSet *taken);
// The names a new account cannot have: every account and group in the
// system's tables (the text of /etc/passwd and /etc/group), and "root" even
// when neither could be read.
NSSet *LMAccountLoginsTaken(NSString *passwd, NSString *group);
// "maya-laptop": a name for the computer from who uses it and what kind it
// is. chassis is the text of /sys/class/dmi/id/chassis_type, or nil.
NSString *LMAccountComputerName(NSString *login, NSString *chassis);
// A name a computer can go by on any network: a-z, 0-9 and hyphens, with a
// letter or digit first and last, no longer than LMAccountComputerMaximum
// and not "localhost", which is every computer's name for itself.
BOOL LMAccountComputerNameIsValid(NSString *name);
// What someone typed as a computer's name, as it would be kept: without the
// spaces around it and in small letters. It may still not be a valid name.
NSString *LMAccountComputerNameFromTyped(NSString *typed);
// At least LMAccountPasswordMinimum characters, on one line.
BOOL LMAccountPasswordIsValid(NSString *password);
