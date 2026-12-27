// SPDX-License-Identifier: GPL-2.0-or-later
// One connection per window. The mount itself belongs to the session.
- (LMChoice *)serverChoice:(NSArray *)titles
{
    LMChoice *choice = [[[LMChoice alloc] initWithFrame:NSMakeRect(0,0,260,LMSizeControl)] autorelease];
    [choice addItemsWithTitles:titles];
    [choice selectItemAtIndex:0];
    return choice;
}

- (NSString *)serverScheme
{
    LMChoice *choice = (LMChoice *)[serverSheet controlForKey:@"type"];
    return [serverSchemes() objectAtIndex:[choice indexOfSelectedItem]];
}

- (NSString *)serverAddressError:(NSString *)text
{
    NSString *error = nil;
    serverAddress(text, [self serverScheme], &error);
    return error;
}

- (void)syncServerType:(NSNotification *)note
{
    NSString *text = [[[serverSheet fieldForKey:@"address"] currentEditor] string] ?: [serverSheet stringForKey:@"address"];
    if (!serverLocation(text)) return;
    NSString *scheme = [text containsString:@"://"] ? [[[text componentsSeparatedByString:@"://"] firstObject] lowercaseString] : @"smb";
    NSInteger index = [serverSchemes() indexOfObject:[scheme isEqual:@"ssh"] ? @"sftp" : scheme];
    if (index != NSNotFound) [(LMChoice *)[serverSheet controlForKey:@"type"] selectItemAtIndex:index];
}

- (void)changeServerType:(LMChoice *)choice
{
    NSString *text = [serverSheet stringForKey:@"address"];
    NSRange sep = [text rangeOfString:@"://"];
    if (sep.location != NSNotFound)
        [serverSheet setString:[[self serverScheme] stringByAppendingString:[text substringFromIndex:sep.location]]
            forKey:@"address"];
    else if (serverLocation(text)) [self syncServerType:nil];
    if ([text length]) [serverSheet revalidateKey:@"address"];
}

- (void)chooseSavedServer:(LMChoice *)choice
{
    if ([choice indexOfSelectedItem] < 1) return;
    NSString *address = [choice titleOfSelectedItem];
    [serverSheet setString:address forKey:@"address"];
    [self syncServerType:nil];
    [serverSheet focusFieldForKey:@"address" selectingRange:NSMakeRange([address length], 0)];
}

- (void)showServerForm:(NSString *)initial error:(NSString *)error
{
    if (!installedSession() || connecting || closingWindow || LMWindowHasActiveSheet([self window])) return;
    [self endPathEditAndFocusSelf:YES];
    [self endRenameAndFocusSelf:YES];
    serverSheet = [LMFormSheet presentFormIn:[self window] header:[self reviewHeaderHeight]
        title:@"Connect to Server" explanation:error ?: @"Enter a computer name to find shared folders, or paste the address you were given."
        confirm:@"Connect" target:self action:@selector(serverAddressEntered:)];
    [serverSheet addField:@"address" label:@"Server address" required:YES value:initial ?: @""
        help:@"Try office/Shared, \\\\office\\Shared or sftp://alex@studio."
        remedy:@"Enter a server name and shared folder."];
    LMChoice *type = [self serverChoice:[NSArray arrayWithObjects:@"Windows or NAS (SMB)", @"Secure Shell (SFTP)",
        @"FTP over TLS (FTPS)", @"FTP", @"Secure WebDAV (DAVS)", @"WebDAV (DAV)", nil]];
    [type setTarget:self]; [type setAction:@selector(changeServerType:)];
    [serverSheet addControl:@"type" label:@"Connection type" control:type
        help:@"A full address chooses its own type. You can include a user name, port and folder."];
    NSArray *saved = [[NSUserDefaults standardUserDefaults] stringArrayForKey:@"FilesSavedServers"];
    if ([saved count]) {
        LMChoice *choice = [self serverChoice:[[NSArray arrayWithObject:@"Choose a saved address…"] arrayByAddingObjectsFromArray:saved]];
        [choice setTarget:self]; [choice setAction:@selector(chooseSavedServer:)];
        [serverSheet addControl:@"saved" label:@"Saved servers" control:choice help:nil];
        [serverSheet offerAlternative:@"Forget…"];
    }
    NSButton *save = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [save setButtonType:NSSwitchButton];
    [save setTitle:@"Save this address for next time"];
    [serverSheet addControl:@"save" label:nil control:save help:nil];
    [serverSheet setValidator:self];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(syncServerType:)
        name:NSControlTextDidChangeNotification object:[serverSheet fieldForKey:@"address"]];
    [self syncServerType:nil];
    [serverSheet focusFieldForKey:@"address" selectingRange:NSMakeRange(0, [initial length])];
}

- (void)connectServer:(id)sender
{
    [self showServerForm:nil error:nil];
}

- (void)stopServer:(id)sender
{
    if (!connecting) return;
    [connecting stop];
    [connecting release]; connecting = nil;
    if (!closingWindow) {
        [self readFolderPhase];
        [self layoutControls];
        [self showStatus:@"Connection canceled"];
    }
}

- (void)startServer:(FilesServer *)server
{
    connecting = [server retain];
    connecting->tab = [[self activeTab] retain];
    connecting->origin = [[self currentPath] copy];
    [connecting start:self];
    [self readFolderPhase];
    [self layoutControls];
    [self setNeedsDisplay:YES];
    LMAnnounce(self, [NSString stringWithFormat:@"Connecting to %@…", server->host]);
}

- (void)confirmUnencrypted:(LMReview *)review
{
    FilesServer *server = [pendingServer autorelease];
    pendingServer = nil;
    if ([review confirmed]) [self startServer:server];
}

- (void)connectAddress:(NSString *)address remember:(BOOL)remember
{
    FilesServer *server = [[[FilesServer alloc] init] autorelease];
    server->address = [address copy];
    server->remember = remember;
    GUri *uri = g_uri_parse([address UTF8String], G_URI_FLAGS_NONE, NULL);
    server->host = [[NSString alloc] initWithUTF8String:g_uri_get_host(uri)];
    server->browse = [address hasPrefix:@"smb:"] && strlen(g_uri_get_path(uri)) <= 1;
    g_uri_unref(uri);
    if ([address hasPrefix:@"ftp:"] || [address hasPrefix:@"dav:"]) {
        pendingServer = [server retain];
        LMReview *review = [LMReview presentIn:[self window] header:[self reviewHeaderHeight]
            title:[NSString stringWithFormat:@"Connect to %@ without encryption?", server->host]
            explanation:@"People on the network could read your password and files. Use SFTP, FTPS or secure WebDAV if available."
            confirm:@"Connect Anyway" target:self action:@selector(confirmUnencrypted:)];
        [review setConstructive:YES];
    } else [self startServer:server];
}

- (void)forgetServer:(LMFormSheet *)sheet
{
    if ([sheet confirmed]) {
        NSUserDefaults *prefs = [NSUserDefaults standardUserDefaults];
        NSMutableArray *saved = [NSMutableArray arrayWithArray:[prefs stringArrayForKey:@"FilesSavedServers"]];
        [saved removeObject:[(LMChoice *)[sheet controlForKey:@"server"] titleOfSelectedItem]];
        [prefs setObject:saved forKey:@"FilesSavedServers"];
        filesSaveSettings();
    }
    if (!closingWindow) [self showServerForm:nil error:nil];
}

- (void)serverAddressEntered:(LMFormSheet *)sheet
{
    [[NSNotificationCenter defaultCenter] removeObserver:self name:NSControlTextDidChangeNotification
        object:[sheet fieldForKey:@"address"]];
    NSString *scheme = [self serverScheme];
    serverSheet = nil;
    if ([sheet choseAlternative]) {
        NSArray *saved = [[NSUserDefaults standardUserDefaults] stringArrayForKey:@"FilesSavedServers"];
        if (![saved count]) return;
        LMFormSheet *forget = [LMFormSheet presentFormIn:[self window] header:[self reviewHeaderHeight]
            title:@"Forget a Saved Server" explanation:@"This removes the address from Files. It leaves open connections and saved passwords alone."
            confirm:@"Forget" target:self action:@selector(forgetServer:)];
        LMChoice *choice = [self serverChoice:saved];
        if ([saved containsObject:[sheet stringForKey:@"address"]]) [choice selectItemWithTitle:[sheet stringForKey:@"address"]];
        [forget addControl:@"server" label:@"Saved server" control:choice help:nil];
        [forget requireExplicitConfirmation];
    } else if ([sheet confirmed]) {
        NSString *error = nil;
        NSString *address = serverAddress([sheet stringForKey:@"address"], scheme, &error);
        if (address) [self connectAddress:address remember:[(NSButton *)[sheet controlForKey:@"save"] state] == NSOnState];
    }
}

- (void)openServerAddress:(NSString *)text
{
    if (connecting || LMWindowHasActiveSheet([self window])) return;
    NSString *error = nil;
    NSString *address = serverAddress(text, @"smb", &error);
    if (address) [self connectAddress:address remember:NO];
    else [self showServerForm:nil error:error];
}

- (void)serverPrompt:(FilesServer *)server
{
    if (server != connecting) return;
    if (closingWindow || server->tab != [self activeTab] || ![server->origin isEqual:[self currentPath]] ||
        pathEditing || renamingPath || LMWindowHasActiveSheet([self window])) { [self stopServer:nil]; return; }
    if ([server->choices count] == 2 && [server->address hasPrefix:@"sftp:"]) {
        // The SFTP backend offers Log In Anyway followed by Cancel Login.
        LMReview *review = [LMReview presentIn:[self window] header:[self reviewHeaderHeight]
            title:[NSString stringWithFormat:@"Verify %@", server->host] explanation:server->message
            confirm:[server->choices firstObject] target:self action:@selector(verifyServer:)];
        [review setConstructive:YES];
        return;
    }
    if (server->choices) {
        // GVfs supplies the question, including the fingerprint and the exact
        // order of the answers. Aborting is always the initial keyboard action.
        LMFormSheet *review = [LMFormSheet presentFormIn:[self window] header:[self reviewHeaderHeight]
            title:[NSString stringWithFormat:@"Verify %@", server->host] explanation:server->message
            confirm:@"Continue" target:self action:@selector(serverDecision:)];
        LMChoice *choice = [self serverChoice:server->choices];
        [choice selectItemAtIndex:[server->choices count]-1];
        [review addControl:@"answer" label:@"Response" control:choice help:nil];
        [review requireExplicitConfirmation];
        return;
    }
    GAskPasswordFlags flags = server->flags;
    NSString *title = [NSString stringWithFormat:@"Sign in to %@", server->host];
    NSString *detail = [[server->message componentsSeparatedByString:@"\n"] lastObject];
    LMFormSheet *sheet = [LMFormSheet presentFormIn:[self window] header:[self reviewHeaderHeight]
        title:title explanation:server->retry ? @"Sign-in failed. Check your details and try again." : detail
        confirm:@"Sign In" target:self action:@selector(serverSignIn:)];
    if (flags & G_ASK_PASSWORD_NEED_USERNAME)
        [sheet addField:@"user" label:@"User name" required:YES value:server->user help:nil remedy:@"Enter your user name."];
    if (flags & G_ASK_PASSWORD_NEED_PASSWORD)
        [sheet addSecureField:@"password" label:@"Password" help:nil remedy:@"Enter your password."];
    if (flags & G_ASK_PASSWORD_SAVING_SUPPORTED)
        [sheet addControl:@"save" label:@"Remember password" control:[self serverChoice:
            [NSArray arrayWithObjects:@"Never", @"Until I sign out", @"Always", nil]] help:nil];
    if (flags & G_ASK_PASSWORD_NEED_DOMAIN) {
        [sheet addDetailsDisclosure:@"Workplace domain"];
        [sheet addField:@"domain" label:@"Domain" required:NO value:server->domain help:nil remedy:@"Check the domain."];
    }
    if (flags & G_ASK_PASSWORD_ANONYMOUS_SUPPORTED) [sheet offerAlternative:@"Guest"];
    [[self window] makeFirstResponder:nil];
    [sheet focusFieldForKey:flags & G_ASK_PASSWORD_NEED_USERNAME ? @"user" : @"password"
        selectingRange:NSMakeRange(0, [server->user length])];
}

- (void)verifyServer:(LMReview *)review
{
    if (![review confirmed]) { [self stopServer:nil]; return; }
    g_mount_operation_set_choice(connecting->operation, 0);
    [connecting answer:YES];
}

- (void)serverDecision:(LMFormSheet *)sheet
{
    if (![sheet confirmed]) { [self stopServer:nil]; return; }
    g_mount_operation_set_choice(connecting->operation, [(LMChoice *)[sheet controlForKey:@"answer"] indexOfSelectedItem]);
    [connecting answer:YES];
}

- (void)serverSignIn:(LMFormSheet *)sheet
{
    if (![sheet confirmed] && ![sheet choseAlternative]) { [self stopServer:nil]; return; }
    GMountOperation *op = connecting->operation;
    GAskPasswordFlags flags = connecting->flags;
    g_mount_operation_set_anonymous(op, [sheet choseAlternative]);
    if ([sheet confirmed]) {
        if (flags & G_ASK_PASSWORD_NEED_USERNAME) g_mount_operation_set_username(op, [[sheet stringForKey:@"user"] UTF8String]);
        if (flags & G_ASK_PASSWORD_NEED_DOMAIN) g_mount_operation_set_domain(op, [[sheet stringForKey:@"domain"] UTF8String]);
        if (flags & G_ASK_PASSWORD_NEED_PASSWORD) {
            g_mount_operation_set_password(op, [[sheet stringForKey:@"password"] UTF8String]);
            [sheet setString:@"" forKey:@"password"];
        }
        if (flags & G_ASK_PASSWORD_SAVING_SUPPORTED)
            g_mount_operation_set_password_save(op, [(LMChoice *)[sheet controlForKey:@"save"] indexOfSelectedItem]);
    }
    [connecting answer:YES];
}

- (void)shareChosen:(LMFormSheet *)sheet
{
    FilesServer *server = [pendingServer autorelease];
    pendingServer = nil;
    if (![sheet confirmed]) return;
    NSString *name = [(LMChoice *)[sheet controlForKey:@"share"] titleOfSelectedItem];
    gchar *escaped = g_uri_escape_string([name UTF8String], NULL, FALSE);
    NSString *address = [NSString stringWithFormat:@"%@%@%s", server->address,
        [server->address hasSuffix:@"/"] ? @"" : @"/", escaped];
    g_free(escaped);
    FilesServer *share = [[[FilesServer alloc] init] autorelease];
    share->address = [address copy];
    share->host = [server->host copy];
    share->remember = server->remember;
    if (g_mount_operation_get_password(server->operation)) {
        share->operation = g_object_ref(server->operation);
        share->useServerLogin = YES;
    }
    [self startServer:share];
}

- (void)serverFinished:(FilesServer *)server
{
    if (server != connecting) return;
    [connecting autorelease]; connecting = nil;
    [self readFolderPhase];
    [self layoutControls];
    [self setNeedsDisplay:YES];
    if (closingWindow) return;
    // A late answer never takes over another tab, edit or sheet.
    BOOL here = server->tab == [self activeTab] && [server->origin isEqual:[self currentPath]] &&
        !pathEditing && !renamingPath && !LMWindowHasActiveSheet([self window]);
    if (server->failure) {
        if (here) [self showServerForm:server->address error:server->failure];
        else [self showStatus:server->failure];
        return;
    }
    if (server->shares) {
        if (!here) return;
        pendingServer = [server retain];
        LMFormSheet *sheet = [LMFormSheet presentFormIn:[self window] header:[self reviewHeaderHeight]
            title:[NSString stringWithFormat:@"Shared Folders on %@", server->host]
            explanation:@"Choose a folder to open in Files." confirm:@"Connect" target:self action:@selector(shareChosen:)];
        [sheet addControl:@"share" label:@"Shared folder" control:[self serverChoice:server->shares] help:nil];
        return;
    }
    if (server->remember) {
        NSUserDefaults *prefs = [NSUserDefaults standardUserDefaults];
        NSMutableArray *saved = [NSMutableArray arrayWithArray:[prefs stringArrayForKey:@"FilesSavedServers"]];
        [saved removeObject:server->address];
        [saved insertObject:server->address atIndex:0];
        if ([saved count] > 20) [saved removeLastObject];
        [prefs setObject:saved forKey:@"FilesSavedServers"];
        filesSaveSettings();
    }
    [self checkDrives:nil];
    if (!networkRoot(server->path)) [self performSelector:@selector(checkDrives:) withObject:nil afterDelay:0.2];
    if (here) [self navigate:server->path record:YES];
    else [self showStatus:[NSString stringWithFormat:@"%@ is connected", server->host]];
}
