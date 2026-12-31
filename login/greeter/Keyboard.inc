// SPDX-License-Identifier: GPL-2.0-or-later
// Included by LoginView. Keep editing inside the current field editor. Never
// assemble a second copy of the answer or send keys to the desktop.
- (NSRect)keyboardFrame {
    if (!keys.open) return NSZeroRect;
    NSRect bounds = [self bounds];
    CGFloat width = MIN(SignInWidth, NSWidth(bounds) - 2 * LMSpace2);
    CGFloat available = NSHeight(bounds) - LMSizePanel - [self targetCardHeight] - 6 * LMSpace3;
    int rows = sign_in_rows(keys, entry == secret);
    CGFloat height = MIN(sign_in_height(rows, LMSizeOskKeyHeight),
                         MAX(sign_in_height(rows, LMSizeTarget), available));
    return NSMakeRect(floor((NSWidth(bounds) - width) / 2), NSHeight(bounds) - height - LMSpace2, width, height);
}

- (void)arrangeKeyboard {
    [keyboard configure:keys.open ? @"Hide On-Screen Keyboard" : @"Show On-Screen Keyboard"
                  label:@"" selected:keys.open palette:greeterCardPalette()];
    [keyPanel setHidden:!keys.open];
    if (!keys.open) return;
    NSRect frame = [self keyboardFrame];
    [keyPanel setFrame:frame];
    struct sign_in_key layoutKeys[SignInCapacity];
    int count = sign_in_layout(keys, entry == secret, NSWidth(frame), NSHeight(frame),
                               phase == Choose ? "Continue" : "Sign in", layoutKeys);
    for (int i = 0; i < SignInCapacity; i++) {
        LMBarButton *button = keyButtons[i];
        [button setHidden:i >= count];
        if (i >= count) continue;
        struct sign_in_key k = layoutKeys[i];
        NSString *title = [NSString stringWithUTF8String:k.title];
        [button setFrame:NSMakeRect(round(k.x), round(k.y), floor(k.w), floor(k.h))];
        [button setTag:k.code];
        [button setFont:LMFont(k.title[1] ? 14 : 18, NO)];
        [button setPrimary:k.code == SignInEnter];
        [button configure:title label:title selected:k.code == SignInShift && keys.shift palette:greeterCardPalette()];
        [button setToolTip:nil];
    }
}

- (void)typeKey:(LMBarButton *)sender {
    if (powerTask || (phase != Choose && phase != Prompt) || ![keyboard isEnabled]) return;
    int code = sender == keyboard ? (keys.open ? SignInHide : SignInShow) : (int)[sender tag];
    if (!keys.open && code != SignInShow) return;
    [self focusEntry];
    if (!sign_in_action(&keys, code)) {
        if (code == SignInEnter) { [self next:nil]; return; }
        NSText *editor = [(entry ?: user) currentEditor];
        if (code == SignInDelete) [editor deleteBackward:nil];
        else [editor insertText:[NSString stringWithFormat:@"%c", code]];
    }
    if (code == SignInShow || code == SignInHide || code == SignInPage) [self arrange];
    else [self arrangeKeyboard];
    [self setNeedsDisplay:YES];
}

- (BOOL)wantsKeyboardAt:(NSPoint)point {
    if (keys.open || ![keyboard isEnabled] || (phase != Choose && phase != Prompt)) return NO;
    NSPoint p = [self convertPoint:point fromView:nil];
    return NSPointInRect(p, [(entry ?: user) frame]) &&
        (phase != Choose || [accounts isHidden] || !NSPointInRect([accounts convertPoint:point fromView:nil], [accounts bounds]));
}

- (void)openKeyboard { if (!keys.open) [self typeKey:keyboard]; }
