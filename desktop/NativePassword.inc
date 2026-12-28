// SPDX-License-Identifier: GPL-2.0-or-later
// Settings → Users → Password. See "Password" in docs/hig/workflows.md.
//
// The sheet asks, and change-password, a small program beside Settings that runs
// as the same account, answers the system's own passwd. What is typed goes from
// the fields through one locked buffer into that program's standard input and
// nowhere else: not to the shell service, not into an argument, a variable, a
// note, a log or a saved state.
#include <sys/mman.h>
#include <sys/prctl.h>
#include <string.h>

enum { PasswordLongest=511 };   // bytes, what the system takes for one answer
// Longer than change-password itself ever waits, so it is heard from first.
static const NSTimeInterval PasswordPatience=65;

@class PasswordChange;
@protocol PasswordChangeOwner
// words is nil when nothing was changed and there is nothing to say.
- (void)passwordChange:(PasswordChange *)change ended:(NSString *)words error:(BOOL)error;
@end

@interface PasswordChange : NSObject <LMFormSheetValidator, LMHelperDelegate> {
    id<PasswordChangeOwner> owner;
    LMFormSheet *sheet;
    LMHelper *helper;
    NSTimer *patience;
    NSDictionary *result;
    NSString *words;
    BOOL final, failed;
}
+ (instancetype)changeIn:(NSWindow *)window owner:(id<PasswordChangeOwner>)owner withoutPassword:(BOOL)none
    scale:(CGFloat)scale touch:(BOOL)touch rightToLeft:(BOOL)rtl;
@end

#define PASSWORD_KEPT @"Your password is the same as before."

@interface PasswordChange ()
- (void)settle;
@end
@implementation PasswordChange
+ (instancetype)changeIn:(NSWindow *)window owner:(id<PasswordChangeOwner>)asker withoutPassword:(BOOL)none
    scale:(CGFloat)scale touch:(BOOL)touch rightToLeft:(BOOL)rtl {
    PasswordChange *change=[[self new] autorelease];
    LMFormSheet *sheet=[LMFormSheet presentFormIn:window header:0 title:@"Change Password"
        explanation:@"You use this password to sign in and to unlock the screen."
        confirm:@"Change" target:change action:@selector(ended:)];
    if (!sheet) return nil;
    // What has been typed stays in this program's memory longer than anyone can
    // promise, so from here on a crash leaves no picture of that memory behind
    // and no other program of the account can read it.
    prctl(PR_SET_DUMPABLE,0);
    change->owner=asker; change->sheet=sheet;
    [sheet setValidator:change];
    NSTextField *current=[sheet addSecureField:@"current" label:@"Current password"
        help:none ? @"Leave this empty if you sign in without one." : @"" remedy:@"Enter the password you sign in with now."];
    if (none) ((LMFormInput *)current)->required=NO;
    [sheet addSecureField:@"new" label:@"New password" help:@"At least 8 characters." remedy:@"Use at least 8 characters."];
    [sheet addSecureField:@"again" label:@"New password again" help:@"" remedy:@"Type the new password again."];
    [sheet offerReveal:@"Show passwords"];
    [sheet setTextScale:scale touch:touch rightToLeft:rtl];
    [sheet focusFieldForKey:@"current" selectingRange:NSMakeRange(0,0)];
    return change;
}
- (void)dealloc {
    [patience invalidate];
    [helper abandon:NO];
    [helper release]; [result release]; [words release];
    [super dealloc];
}

- (NSString *)typed:(NSString *)key { return [sheet stringForKey:key] ?: @""; }
- (NSString *)formSheet:(LMFormSheet *)asked remedyForKey:(NSString *)key value:(NSString *)value {
    if ([key isEqual:@"again"]) return [value length] ? @"This is not the same as the new password. Type it again." : nil;
    if (![value length]) return nil;
    if ([value rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location!=NSNotFound)
        return @"Leave out tabs and line breaks.";
    if ([value lengthOfBytesUsingEncoding:NSUTF8StringEncoding]>PasswordLongest) return @"This is too long. Use a shorter one.";
    return nil;
}
- (BOOL)formSheet:(LMFormSheet *)asked acceptsValue:(NSString *)value forKey:(NSString *)key {
    if ([key isEqual:@"again"]) return [value isEqual:[self typed:@"new"]];
    if ([[self formSheet:asked remedyForKey:key value:value] length]) return NO;
    return ![key isEqual:@"new"] || LMAccountPasswordIsValid(value);
}

// Both passwords, each ended by a zero byte, on the program's standard input.
- (BOOL)launch {
    static char typed[2*(PasswordLongest+1)];
    mlock(typed,sizeof typed);
    BOOL fits=[[self typed:@"current"] getCString:typed maxLength:PasswordLongest+1 encoding:NSUTF8StringEncoding];
    size_t length=fits ? strlen(typed)+1 : 0;
    fits=fits && [[self typed:@"new"] getCString:typed+length maxLength:PasswordLongest+1 encoding:NSUTF8StringEncoding];
    if (fits) length+=strlen(typed+length)+1;
    NSString *program=[[[NSBundle mainBundle] bundlePath] stringByAppendingPathComponent:@"change-password"];
    helper=[[LMHelper alloc] initWithName:@"password" delegate:self];
    BOOL started=fits && [helper launch:[NSArray arrayWithObject:program]
        input:[NSData dataWithBytesNoCopy:typed length:length freeWhenDone:NO]];
    explicit_bzero(typed,sizeof typed);
    if (!started) { [helper release]; helper=nil; }
    return started;
}
- (BOOL)formSheetMayClose:(LMFormSheet *)asked {
    final=NO;
    [result release]; result=nil;
    if (![self launch]) {
        [sheet answerProblem:@"Settings couldn’t start the change. " PASSWORD_KEPT @" Restart this computer and try again." forKey:nil];
        return NO;
    }
    patience=[NSTimer scheduledTimerWithTimeInterval:PasswordPatience target:self selector:@selector(silent:)
        userInfo:nil repeats:NO];
    [sheet setWorking:@"Changing your password…"];
    return NO;
}
- (void)formSheetStopWork:(LMFormSheet *)asked {
    [sheet setWorking:@"Stopping…"];
    [helper requestCancellation];
}

- (void)task:(LMHelper *)task report:(NSDictionary *)report {
    if ([text(report,@"stage") isEqual:@"final"]) {
        final=YES;
        [sheet setCancelable:NO];
        return;
    }
    [result release]; result=[report retain];
    // It may stay behind to let the system finish. There is nothing more to hear.
    if ([text(report,@"why") isEqual:@"unsure"]) [self settle];
}
- (void)task:(LMHelper *)task finished:(int)status { [self settle]; }
- (void)silent:(NSTimer *)timer { patience=nil; [helper requestCancellation]; [self settle]; }

- (void)turnDown:(NSString *)why for:(NSString *)key {
    [sheet clearSecret:key];
    if ([key isEqual:@"new"]) [sheet clearSecret:@"again"];
    [sheet answerProblem:why forKey:key];
}
- (void)settle {
    if (!helper) return;
    [patience invalidate]; patience=nil;
    [helper abandon:NO]; [helper autorelease]; helper=nil;
    NSString *what=text(result,@"result"), *why=text(result,@"why"), *said=text(result,@"said");
    if ([what isEqual:@"changed"]) {
        words=[@"Your password was changed. Use the new one the next time you sign in or unlock the screen." copy];
        [sheet finishWork];
    } else if ([what isEqual:@"canceled"]) {
        [sheet setWorking:nil];
        [sheet cancel:self];
    } else if ([what isEqual:@"refused"] && [text(result,@"field") isEqual:@"current"]) {
        [self turnDown:@"That isn’t your current password. Check Caps Lock." for:@"current"];
    } else if ([what isEqual:@"refused"]) {
        NSDictionary *reasons=[NSDictionary dictionaryWithObjectsAndKeys:
            @"This is too short. Choose a longer one.",@"short",
            @"Too easy to guess. Try three or four unrelated words.",@"simple",
            @"This is the password you have now. Choose a different one.",@"same",
            @"Too much like the password you have now. Change it more.",@"similar",
            @"You have used this password before. Choose a new one.",@"used",nil];
        [self turnDown:[reasons objectForKey:why] ?: [said length]
            ? [NSString stringWithFormat:@"This computer doesn’t allow this password: “%@”. Choose another one.",said]
            : @"This computer doesn’t allow this password. Choose another one." for:@"new"];
    } else if ([why isEqual:@"unsure"] || final || !result) {
        // It may or may not have changed, so asking for the current password again could mislead.
        failed=YES;
        words=[@"Settings can’t tell whether your password changed. Before you sign out, lock the screen and try the new password, then the old one." copy];
        [sheet setWorking:nil];
        [sheet cancel:self];
    } else {
        NSDictionary *reasons=[NSDictionary dictionaryWithObjectsAndKeys:
            @"This is taking too long, so Settings stopped. " PASSWORD_KEPT @" Try again in a minute.",@"silent",
            @"Something else is changing the accounts on this computer. " PASSWORD_KEPT @" Try again in a minute.",@"busy",
            @"It is too soon to change your password again. " PASSWORD_KEPT @" Ask whoever looks after this computer when you can.",@"wait",
            @"Settings couldn’t start the change. " PASSWORD_KEPT @" Restart this computer and try again.",@"missing",nil];
        [sheet answerProblem:[reasons objectForKey:why]
            ?: @"The password couldn’t be changed. " PASSWORD_KEPT @" Ask whoever looks after this computer for help." forKey:nil];
    }
}
// The sheet is gone, whichever way.
- (void)ended:(LMFormSheet *)asked {
    [[self retain] autorelease];
    [patience invalidate]; patience=nil;
    // The window closed while the change ran. The change is left to its end.
    [helper abandon:NO]; [helper autorelease]; helper=nil;
    sheet=nil;
    [owner passwordChange:self ended:words error:failed];
}
@end
