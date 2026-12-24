// SPDX-License-Identifier: GPL-2.0-or-later

@interface LWMovieView : NSView {
@public
    LWVideoStageView *stage;
    LWTransportBarView *transport;
    NSView *header;
    NSTimeInterval lastInteraction;
    BOOL keyboardControls;
}
- (id)initWithFrame:(NSRect)frame controller:(LWWatchController *)controller;
- (void)layoutViews;
- (void)revealControls;
- (void)refreshState;
- (void)updateControlVisibility;
@end

@interface LWMovieWindow : LMDocumentWindow {
@public
    LWMovieView *movieView; // Owned by the window.
}
- (id)initWithController:(LWWatchController *)controller;
- (void)focusPlaybackControls;
@end

@implementation LWMovieView

- (BOOL)isFlipped { return YES; }

- (id)initWithFrame:(NSRect)frame controller:(LWWatchController *)controller {
    if ((self = [super initWithFrame:frame])) {
        stage = [[[LWVideoStageView alloc] initWithFrame:NSZeroRect] autorelease];
        stage->movieSurface = YES;
        [stage setController:controller];
        [self addSubview:stage];

        transport = [[[LWTransportBarView alloc] initWithFrame:NSZeroRect
                                                    controller:controller mini:NO movie:YES] autorelease];
        [self addSubview:transport];
        [transport->showWatchBtn setNextKeyView:stage];
        [stage->retryBtn setNextKeyView:transport->playBtn];
    }
    return self;
}

- (void)layoutViews {
    NSRect bounds = [self bounds];
    BOOL fullScreen = LMWindowIsFullScreen([self window]);
    [header setHidden:fullScreen];
    CGFloat headerHeight = header && !fullScreen ? LMSizeHeader : 0;
    [header setFrame:NSMakeRect(0, 0, NSWidth(bounds), LMSizeHeader)];
    [stage setFrame:NSMakeRect(0, headerHeight, NSWidth(bounds), MAX(0, NSHeight(bounds) - headerHeight))];

    CGFloat width = MAX(0, MIN(520.0, NSWidth(bounds) - 2 * LMSpace2));
    CGFloat height = 2 * (LMSizeTarget + LMSpace1) + LMSpace1;
    [transport setFrame:NSMakeRect(round(NSMidX(bounds) - width * 0.5),
                                    NSMaxY(bounds) - LMSpace3 - height, width, height)];
    stage->subtitleInset = [transport isHidden] ? LMSpace4 : height + 2 * LMSpace3;
    [stage setNeedsDisplay:YES];
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    [super resizeSubviewsWithOldSize:oldSize];
    [self layoutViews];
}

- (void)revealControls {
    lastInteraction = LMMotionNow();
    if ([transport isHidden]) {
        [transport setHidden:NO];
        [self layoutViews];
    }
}

- (void)refreshState {
    [stage syncControls];
    [stage setNextKeyView:[stage->retryBtn isHidden] ? transport->playBtn : stage->retryBtn];
    [transport refreshState];
    [self updateControlVisibility];
}

- (void)updateControlVisibility {
    NSWindow *window = [self window];
    BOOL keepVisible = ![stage->controller->engine isPlaying];
    if ([window isKeyWindow] && ![transport isHidden]) {
        NSPoint point = [self convertPoint:[window mouseLocationOutsideOfEventStream] fromView:nil];
        NSResponder *focus = [window firstResponder];
        BOOL focusInControls = [focus isKindOfClass:[NSView class]] &&
            [(NSView *)focus isDescendantOf:transport];
        keepVisible = keepVisible || NSPointInRect(point, [transport frame]) ||
            (keyboardControls && focusInControls) || [transport->timeSlider isTrackingTime] ||
            [transport->audioBtn isMenuOpen] || [transport->ccBtn isMenuOpen] ||
            [transport->volSlider isEditingLevel];
    }
    BOOL hide = !keepVisible && LMMotionNow() - lastInteraction >= LMMediaControlsIdleMs / 1000.0;
    if ([transport isHidden] == hide) return;
    if (hide && [[window firstResponder] isKindOfClass:[NSView class]] &&
        [(NSView *)[window firstResponder] isDescendantOf:transport]) {
        [window makeFirstResponder:stage];
    }
    [transport setHidden:hide];
    [self layoutViews];
}

@end

@implementation LWMovieWindow

- (id)initWithController:(LWWatchController *)controller {
    NSRect frame = NSMakeRect(0, 0, 880, 495 + (LMHeaderClass() ? LMSizeHeader : 0));
    if ((self = [super initWithContentRect:frame
                                styleMask:NSTitledWindowMask | NSClosableWindowMask |
                                          NSMiniaturizableWindowMask | NSResizableWindowMask
                                  backing:NSBackingStoreBuffered defer:NO])) {
        [self setReleasedWhenClosed:NO];
        [self setContentMinSize:NSMakeSize(LMLayoutCompactMin, 232)];
        [self setAcceptsMouseMovedEvents:YES];
        [self setDelegate:controller];

        movieView = [[[LWMovieView alloc] initWithFrame:frame controller:controller] autorelease];
        [self setContentView:movieView];
        if (LMHeaderClass()) {
            [LMHeaderClass() attachTo:movieView title:@"Watch"];
            for (NSView *view in [movieView subviews]) {
                if ([view isKindOfClass:LMHeaderClass()]) {
                    movieView->header = view;
                    break;
                }
            }
        }
        [movieView layoutViews];
        [self setInitialFirstResponder:movieView->stage];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(toplevelChanged:)
            name:@"LumenToplevelStateDidChange" object:self];
        [self center];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [super dealloc];
}

- (NSString *)lumenDocumentTitle {
    return [(LWWatchController *)[self delegate] playingMovieName];
}

- (void)toplevelChanged:(NSNotification *)note {
    (void)note;
    [movieView layoutViews];
    [movieView refreshState];
}

- (void)focusPlaybackControls {
    movieView->keyboardControls = YES;
    [movieView revealControls];
    [self makeFirstResponder:movieView->transport->playBtn];
}

- (void)sendEvent:(NSEvent *)event {
    LWWatchController *controller = (LWWatchController *)[self delegate];
    if ([event type] == NSMouseMoved) {
        movieView->keyboardControls = NO;
        [movieView revealControls];
    }
    if ([event type] == NSLeftMouseDown) {
        movieView->keyboardControls = NO;
        [super sendEvent:event];
        [movieView revealControls];
        return;
    }
    if ([event type] == NSKeyDown && ![self attachedSheet] && ![NSApp modalWindow]) {
        [movieView revealControls];
        NSString *characters = [event charactersIgnoringModifiers];
        unichar key = [characters length] ? [characters characterAtIndex:0] : 0;
        NSUInteger modifiers = [event modifierFlags];
        BOOL command = (modifiers & (NSCommandKeyMask | NSControlKeyMask)) != 0;
        BOOL alternate = (modifiers & NSAlternateKeyMask) != 0;
        if (command && !alternate && (key == 'w' || key == 'W')) {
            [self performClose:self];
            return;
        }
        if (key == '\t' || key == NSBackTabCharacter) {
            movieView->keyboardControls = YES;
            if ((modifiers & NSShiftKeyMask) || key == NSBackTabCharacter) [self selectPreviousKeyView:nil];
            else [self selectNextKeyView:nil];
            return;
        }
        if (!command && !alternate) {
            if (key == 27 && ![movieView->transport->timeSlider isTrackingTime] && LMWindowIsFullScreen(self)) {
                [controller toggleFullScreen:self];
                return;
            }
            if ((key == 'f' || key == 'F') && ![event isARepeat]) {
                [controller toggleFullScreen:self];
                return;
            }
            if ([self firstResponder] == movieView->stage) {
                if (key == ' ') {
                    if (![event isARepeat]) [controller togglePlayPause:self];
                    return;
                }
                if (key == NSLeftArrowFunctionKey) {
                    [controller seekBackward:self];
                    return;
                }
                if (key == NSRightArrowFunctionKey) {
                    [controller seekForward:self];
                    return;
                }
            }
        }
    }
    [super sendEvent:event];
}

- (void)resignKeyWindow {
    [movieView->transport->timeSlider cancelTrackingTime];
    [movieView->transport->volSlider cancelLevel];
    [super resignKeyWindow];
}

- (void)displayIfNeeded {
    if ([movieView->stage needsDisplay] && ![movieView->transport isHidden]) {
        [movieView->transport setNeedsDisplay:YES];
    }
    [super displayIfNeeded];
}

@end
