// SPDX-License-Identifier: GPL-2.0-or-later
// The question a device asks while it is being paired: Bluetooth, a phone or a TV. Some want a password instead of a code.
// See "A code from another device" in docs/hig/workflows.md.

@class PairingPrompt;
@protocol PairingPromptOwner
- (void)pairing:(PairingPrompt *)prompt accepted:(BOOL)accepted secret:(NSString *)secret;
@end

@interface PairingPrompt : NSObject <LMFormSheetValidator> {
    id<PairingPromptOwner> owner;
    LMReview *sheet;
    NSUInteger digits;
    BOOL password;
}
// nil while another sheet is open in the window. Ask again when it is gone.
+ (instancetype)promptIn:(NSWindow *)window owner:(id<PairingPromptOwner>)owner request:(NSDictionary *)request
    source:(NSString *)source scale:(CGFloat)scale touch:(BOOL)touch rightToLeft:(BOOL)rtl;
// The device stopped waiting, so there is nothing left to answer.
- (void)withdraw;
@end

@implementation PairingPrompt
+ (instancetype)promptIn:(NSWindow *)window owner:(id<PairingPromptOwner>)asker request:(NSDictionary *)request
    source:(NSString *)source scale:(CGFloat)scale touch:(BOOL)touch rightToLeft:(BOOL)rtl {
    if ([LMReview activeIn:window]) return nil;
    NSString *name=text(request,@"deviceName"), *kind=text(request,@"kind"), *code=text(request,@"displayCode");
    NSString *title=[NSString stringWithFormat:@"Pair with “%@”?",name];
    BOOL casting=[source isEqual:@"casting"], passkey=[kind isEqual:@"passkey"];
    PairingPrompt *prompt=[[self new] autorelease];
    prompt->owner=asker;
    if ([kind isEqual:@"display"]) {
        // The other way around: the code is typed on the device, such as a keyboard.
        prompt->sheet=[LMReview presentIn:window header:0 title:[NSString stringWithFormat:@"Type this code on “%@”",name]
            explanation:@"Then press Enter there." confirm:nil target:prompt action:@selector(answered:)];
    } else if ([kind isEqual:@"password"]) {
        LMFormSheet *form=[LMFormSheet presentFormIn:window header:0
            title:[NSString stringWithFormat:@"“%@” asks for a password",name]
            explanation:@"Type its AirPlay password. This computer won’t ask again unless it changes."
            confirm:@"Connect" target:prompt action:@selector(answered:)];
        prompt->sheet=form;
        prompt->password=YES;
        [form addSecureField:@"code" label:@"Password" help:@"" remedy:@"Type its password first."];
        [form offerReveal:@"Show password"];
    } else {
        BOOL typed=casting || passkey || [kind isEqual:@"pin"];
        NSString *words=casting ? @"It is showing 4 digits. Type them here."
            : passkey ? @"It is showing a code. Type it here."
            : typed ? @"Type the code it shows. If it has no screen, look in its manual or try 0000."
            : ![code length] ? @"It is asking to connect to this computer. Choose Pair only if you expected this."
            : @"Choose Pair only if it shows the same code.";
        LMFormSheet *form=[LMFormSheet presentFormIn:window header:0 title:title explanation:words confirm:@"Pair"
            target:prompt action:@selector(answered:)];
        prompt->sheet=form;
        if (typed) {
            prompt->digits=casting ? 4 : passkey ? 6 : 0;
            [form setValidator:prompt];
            [form addCodeField:@"code" label:@"Code" digits:prompt->digits help:@""
                remedy:casting ? @"Type all 4 digits." : @"Type the code first."];
        } else [form requireExplicitConfirmation];
    }
    if (!prompt->sheet) return nil;
    [prompt->sheet setCode:code];
    [prompt->sheet setTextScale:scale touch:touch rightToLeft:rtl];
    if ([prompt->sheet isKindOfClass:[LMFormSheet class]])
        [(LMFormSheet *)prompt->sheet focusFieldForKey:@"code" selectingRange:NSMakeRange(0,0)];
    if (prompt->password && number(request,@"wrong"))
        [(LMFormSheet *)prompt->sheet answerProblem:@"That is not its password. Check it, then type it again." forKey:@"code"];
    return prompt;
}
- (BOOL)formSheet:(LMFormSheet *)form acceptsValue:(NSString *)value forKey:(NSString *)key {
    // A passkey may be typed without the zeros in front. A PIN is what the device takes: 16 characters.
    return digits==4 ? [value length]==4 : [value length]<=16;
}
- (NSString *)formSheet:(LMFormSheet *)form remedyForKey:(NSString *)key value:(NSString *)value {
    return digits || [value length]<=16 ? nil : @"This is too long for a code. Check it and type it again.";
}
- (void)withdraw {
    [[self retain] autorelease];
    LMReview *over=sheet; sheet=nil; owner=nil;
    [over withdraw];
}
- (void)answered:(LMReview *)asked {
    [[self retain] autorelease];
    NSString *typed=[asked isKindOfClass:[LMFormSheet class]] ? [(LMFormSheet *)asked stringForKey:@"code"] : nil;
    sheet=nil;
    [owner pairing:self accepted:[asked confirmed] secret:[asked confirmed] ? typed : nil];
}
@end
