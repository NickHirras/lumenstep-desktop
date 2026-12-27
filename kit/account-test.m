// SPDX-License-Identifier: LGPL-2.1-or-later
// The rules for a new account, as every flow that makes one applies them.
#import <LumenStep/LumenAccount.inc>

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSSet *taken = LMAccountLoginsTaken(@"root:x:0:0:root:/root:/bin/bash\ndaemon:x:1:1::/:/usr/sbin/nologin\n"
                                        @"maya:x:1000:1000:Maya Lin,,,:/home/maya:/bin/bash\n",
                                        @"sudo:x:27:maya\nusers:x:100:\n");
    NSSet *expected = [NSSet setWithObjects:@"root", @"daemon", @"maya", @"sudo", @"users", nil];
    NSCAssert([taken isEqual:expected], @"every account and group is taken, and nothing else: %@", taken);
    NSCAssert([LMAccountLoginsTaken(nil, nil) isEqual:[NSSet setWithObject:@"root"]],
              @"root is taken even when the tables cannot be read");

    // The proposal is the first word in plain letters.
    NSCAssert([LMAccountLoginFromName(@"Noor Haddad", taken) isEqual:@"noor"], @"first word");
    NSCAssert([LMAccountLoginFromName(@"  Zoë Müller ", taken) isEqual:@"zoe"], @"accents fold");
    NSCAssert([LMAccountLoginFromName(@"R2-D2", taken) isEqual:@"r2d2"], @"punctuation drops");
    NSCAssert([LMAccountLoginFromName(@"3PO", taken) isEqual:@"po"], @"starts with a letter");
    NSCAssert([LMAccountLoginFromName(@"李雷", taken) isEqual:@"user"], @"another script");
    NSCAssert([LMAccountLoginFromName(@"Maya Lin", taken) isEqual:@"user"], @"a name that is taken");
    NSCAssert([LMAccountLoginFromName(@"", taken) isEqual:@"user"], @"no name yet");
    NSCAssert([LMAccountLoginFromName(nil, taken) isEqual:@"user"], @"no name at all");
    NSCAssert([LMAccountLoginFromName(@"Users", [taken setByAddingObject:@"user"]) isEqual:@"owner"],
              @"user is taken too");
    NSString *longest = @"abcdefghijklmnopqrstuvwxyz01234";
    NSCAssert([longest length] == LMAccountLoginMaximum, @"the longest sign-in name");
    NSString *proposed = LMAccountLoginFromName([longest stringByAppendingString:@"56789 Lin"], taken);
    NSCAssert([longest hasPrefix:proposed] && [proposed length] == 24, @"a long first word is cut short: %@", proposed);
    // Every proposal is one the rule accepts.
    for (NSString *name in [NSArray arrayWithObjects:@"Noor Haddad", @"Zoë", @"R2-D2", @"3PO", @"李雷", @"", @"Root", nil])
        NSCAssert(LMAccountLoginIsValid(LMAccountLoginFromName(name, taken), taken), @"proposal for %@", name);

    NSCAssert(LMAccountLoginIsValid(@"noor", taken) && LMAccountLoginIsValid(@"a1", taken), @"plain names");
    NSCAssert(LMAccountLoginIsValid(longest, taken), @"31 characters fit");
    NSCAssert(!LMAccountLoginIsValid([longest stringByAppendingString:@"5"], taken), @"32 do not");
    for (NSString *bad in [NSArray arrayWithObjects:@"Noor", @"1abc", @"no-or", @"no or", @"no_or", @"", @"root",
                                                    @"sudo", @"maya", @"zoë", nil])
        NSCAssert(!LMAccountLoginIsValid(bad, taken), @"%@ is not a sign-in name", bad);
    NSCAssert(!LMAccountLoginIsValid(nil, taken), @"nil is not a sign-in name");

    // The record's fields are divided by colons and commas, and hold one line.
    NSCAssert([LMAccountPlainName(@"  Lin,  Maya: the\tfirst\n") isEqual:@"Lin Maya the first"], @"plain name");
    NSCAssert([LMAccountPlainName(@"Zoë Müller") isEqual:@"Zoë Müller"], @"letters of any script stay");
    NSCAssert([LMAccountPlainName(nil) isEqual:@""] && [LMAccountPlainName(@" \n") isEqual:@""], @"no name");

    NSCAssert([LMAccountComputerName(@"noor", @"10") isEqual:@"noor-laptop"], @"a notebook");
    NSCAssert([LMAccountComputerName(@"noor", @"31\n") isEqual:@"noor-laptop"], @"a convertible");
    NSCAssert([LMAccountComputerName(@"noor", @"3\n") isEqual:@"noor-desktop"], @"a desktop");
    NSCAssert([LMAccountComputerName(@"noor", @"1") isEqual:@"noor-computer"], @"anything else");
    NSCAssert([LMAccountComputerName(@"noor", nil) isEqual:@"noor-computer"], @"an unknown kind");
    NSCAssert([LMAccountComputerName(@"", nil) isEqual:@"lumenstep-computer"], @"nobody yet");

    // The same rule installer/engine/finish and desktop/computer_name.py hold a name to.
    for (NSString *name in [NSArray arrayWithObjects:@"z16", @"noor-laptop", @"a", @"7", @"x-1-y",
            [@"" stringByPaddingToLength:63 withString:@"a" startingAtIndex:0], nil])
        NSCAssert(LMAccountComputerNameIsValid(name), @"%@ is a name a computer can have", name);
    for (NSString *name in [NSArray arrayWithObjects:@"", @"Z16", @"noor laptop", @"-laptop", @"laptop-", @"-",
            @"noor_laptop", @"noor.local", @"localhost", @"büro", @"x\ny",
            [@"" stringByPaddingToLength:64 withString:@"a" startingAtIndex:0], nil])
        NSCAssert(!LMAccountComputerNameIsValid(name), @"%@ is not a name a computer can have", name);
    NSCAssert(!LMAccountComputerNameIsValid(nil), @"no name");
    NSCAssert([LMAccountComputerNameFromTyped(@"  Z16 \n") isEqual:@"z16"], @"typed with spaces and capitals");
    NSCAssert([LMAccountComputerNameFromTyped(@"Noor Laptop") isEqual:@"noor laptop"], @"a space inside is kept to be refused");
    NSCAssert([LMAccountComputerNameFromTyped(nil) isEqual:@""], @"nothing typed");

    NSCAssert(LMAccountPasswordMinimum == 8, @"the shortest password");
    NSCAssert(LMAccountPasswordIsValid(@"12345678") && LMAccountPasswordIsValid(@"correct horse"), @"long enough");
    NSCAssert(LMAccountPasswordIsValid(@"pässwörd"), @"characters count, not bytes");
    NSCAssert(!LMAccountPasswordIsValid(@"1234567") && !LMAccountPasswordIsValid(@""), @"too short");
    NSCAssert(!LMAccountPasswordIsValid(@"line\nbreak here") && !LMAccountPasswordIsValid(@"line\rbreak here"),
              @"one line");
    NSCAssert(!LMAccountPasswordIsValid(nil), @"no password");

    puts("LumenKit account names, sign-in names, computer names and passwords passed");
    [pool drain];
    return 0;
}
