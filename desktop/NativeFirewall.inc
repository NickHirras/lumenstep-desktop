// SPDX-License-Identifier: GPL-2.0-or-later
// Included in SettingsView. The Settings bridge owns authorization and effective state.
static NSString *const firewallPeerRemedy=@"Enter an IPv4 or IPv6 address, such as 192.0.2.12.";
static NSString *const firewallRangeRemedy=@"Enter an IP address, a range such as 192.0.2.0/24, or leave the field empty.";
static NSString *const firewallPortRemedy=@"Enter a port number from 1 to 65535.";

static NSString *firewallTrim(NSString *value) {
    return [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
}

static BOOL firewallNumber(NSString *value, int minimum, int maximum) {
    if (![value length] || [value length]>5) return NO;
    for (NSUInteger i=0;i<[value length];i++) {
        unichar digit=[value characterAtIndex:i];
        if (digit<'0' || digit>'9') return NO;
    }
    int parsed=[value intValue];
    return parsed>=minimum && parsed<=maximum;
}

static BOOL firewallAddress(NSString *value, BOOL range) {
    NSArray *parts=[value componentsSeparatedByString:@"/"];
    if ([parts count]>(range ? 2 : 1)) return NO;
    const char *address=[[parts firstObject] UTF8String];
    unsigned char bytes[16];
    int bits=address && inet_pton(AF_INET,address,bytes)==1 ? 32 :
        address && inet_pton(AF_INET6,address,bytes)==1 ? 128 : 0;
    return bits && ([parts count]==1 || firewallNumber([parts lastObject],0,bits));
}

static NSArray *firewallProfiles(void) { return words(@"public|home|work"); }
static NSArray *firewallProfileNames(void) { return words(@"Public|Home|Work"); }
static NSArray *firewallDirections(void) { return words(@"in|out|forward"); }
static NSArray *firewallDirectionNames(void) { return words(@"Incoming|Outgoing|Forwarded"); }

static NSString *firewallDirectionName(NSString *direction) {
    NSUInteger index=[firewallDirections() indexOfObject:direction];
    return [firewallDirectionNames() objectAtIndex:index==NSNotFound ? 0 : index];
}

static const struct { NSString *name; int port; } firewallServices[]={
    {@"Website Preview",3000}, {@"File Sharing",445}, {@"Remote Login",22}, {@"Web Server",80},
};
static NSArray *firewallServiceNames(void) {
    NSMutableArray *names=[NSMutableArray array];
    for (NSUInteger i=0;i<sizeof(firewallServices)/sizeof(*firewallServices);i++)
        [names addObject:firewallServices[i].name];
    return names;
}
static NSArray *firewallScopes(void) { return words(@"network|home|work|all"); }

static NSString *firewallScopeName(NSString *scope) {
    if ([scope isEqual:@"network"]) return @"One network";
    if ([scope isEqual:@"home"]) return @"Home networks";
    if ([scope isEqual:@"work"]) return @"Work networks";
    return @"All networks";
}

static NSInteger firewallPick(LMFormSheet *sheet, NSString *key) {
    return MAX(0,[(NSPopUpButton *)[sheet controlForKey:key] indexOfSelectedItem]);
}

static BOOL firewallAvailable(NSDictionary *info) {
    NSString *mode=text(info,@"mode");
    return field(info,@"enabled") && ![mode isEqual:@"external"] && ![mode isEqual:@"unavailable"];
}

static NSDictionary *firewallFindApp(NSDictionary *info, NSString *appID) {
    for (NSDictionary *app in field(info,@"apps"))
        if ([text(app,@"id") isEqual:appID]) return app;
    return nil;
}

static NSString *firewallAppKind(NSDictionary *app) {
    NSString *kind=text(app,@"kind");
    return [kind length] ? kind : @"flatpak";
}

static NSString *firewallAppKindName(NSString *kind) {
    if ([kind isEqual:@"flatpak"]) return @"Flatpak";
    if ([kind isEqual:@"snap"]) return @"Snap";
    if ([kind isEqual:@"native"]) return @"Native app";
    return @"";
}

static BOOL firewallAppEditable(NSDictionary *app) {
    return [firewallAppKindName(firewallAppKind(app)) length] && field(app,@"allowed") &&
        (!field(app,@"editable") || number(app,@"editable"));
}

- (BOOL)firewallCanChange {
    NSDictionary *info=field(state,@"firewall");
    return firewallAvailable(info) && !number(info,@"busy") && !number(info,@"pending");
}

- (void)firewallButtonRow:(NSString *)name detail:(NSString *)words
                   button:(NSString *)title key:(NSString *)key enabled:(BOOL)enabled {
    NSButton *button=[self button:title key:key];
    [button setEnabled:enabled];
    LMPreferenceRow *row=[form addRow:name controls:[NSArray arrayWithObject:button]];
    [row setDetail:words]; row->hugControls=YES; row->gap=LMSpace4;
}

- (void)firewallRuleRow:(NSDictionary *)rule sharing:(BOOL)sharing {
    NSString *rid=text(rule,@"id"), *name=text(rule,@"label"), *peer=text(rule,@"peer");
    if (![rid length]) return;
    if (![name length]) name=[NSString stringWithFormat:@"%@ port %d",[text(rule,@"proto") uppercaseString],number(rule,@"port")];
    NSString *access=[text(rule,@"action") isEqual:@"block"] ? @"Block" : @"Allow";
    NSString *direction=[firewallDirectionName(text(rule,@"direction")) lowercaseString];
    NSString *scope=firewallScopeName(text(rule,@"scope"));
    NSDictionary *info=field(state,@"firewall");
    if ([text(rule,@"scope") isEqual:@"network"] && [text(rule,@"uuid") isEqual:text(info,@"uuid")] &&
        [text(info,@"network") length]) scope=text(info,@"network");
    BOOL forwarded=[text(rule,@"direction") isEqual:@"forward"];
    BOOL any=![peer length] || [peer isEqual:@"any"];
    NSString *address=any ? @"Any device" : peer;
    if (forwarded) address=[@"To " stringByAppendingString:any ? @"any destination" : peer];
    NSTimeInterval expires=[field(rule,@"expires") doubleValue];
    NSDate *end=expires>0 ? [NSDate dateWithTimeIntervalSince1970:expires] : nil;
    NSString *duration=end ? [NSString stringWithFormat:@"Ends %@",LMFormatDateTime(end,nil,LMDateFigures)] : @"Until removed";
    BOOL inactive=field(rule,@"active") && !number(rule,@"active");
    NSString *stateText=inactive ? @" · Inactive" : @"";
    NSString *details=sharing ? [NSString stringWithFormat:@"%@ · %@ · %@%@",address,scope,duration,stateText] :
        [NSString stringWithFormat:@"%@ %@ · %@ %d · %@ · %@ · %@%@",access,direction,[text(rule,@"proto") uppercaseString],
            number(rule,@"port"),address,scope,duration,stateText];
    BOOL stop=sharing && end!=nil;
    NSString *title=stop ? @"Stop Sharing" : @"Remove…";
    NSString *whole=[NSString stringWithFormat:stop ? @"Stop sharing %@" :
        sharing ? @"Remove sharing for %@" : @"Remove rule for %@",name];
    NSString *prefix=stop ? @"firewall.stop." : sharing ? @"firewall.removeShare." : @"firewall.remove.";
    NSString *key=[prefix stringByAppendingString:rid];
    NSButton *button=[self button:title about:whole key:key];
    [button setEnabled:stop ? firewallAvailable(info) && !number(info,@"busy") : [self firewallCanChange]];
    LMPreferenceRow *row=[form addRow:name controls:[NSArray arrayWithObject:button]];
    [row setDetail:details]; row->hugControls=YES; row->gap=LMSpace4;
}

- (void)firewallAppRows:(NSDictionary *)info {
    NSArray *apps=field(info,@"apps");
    NSString *summary=text(info,@"appsNote");
    if (![summary length]) summary=!apps ? @"Check network access for installed apps." :
        [apps count] ? @"" : @"No apps found.";
    [self heading:@"App Network Access"];
    [self firewallButtonRow:@"Installed apps" detail:summary button:apps ? @"Refresh Apps" : @"Check Apps"
        key:@"firewall.apps" enabled:!number(info,@"busy")];
    if (![apps count]) return;

    NSString *query=text(draft,@"firewall.appsQuery");
    NSTextField *filter=[self input:query key:@"firewall.appsFilter"];
    [(LMLabeledField *)filter setSearchMode:YES];
    [[filter cell] setPlaceholderString:@"Search by name or app type"];
    [form addRow:@"Filter apps" controls:[NSArray arrayWithObject:filter]];
    NSArray *terms=[firewallTrim(query) componentsSeparatedByCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSCountedSet *names=[NSCountedSet set];
    NSMutableArray *matches=[NSMutableArray array];
    for (NSDictionary *app in apps) {
        NSString *name=text(app,@"name"), *identifier=text(app,@"identifier"), *appID=text(app,@"id");
        if (![appID length]) continue;
        if ([name length]) [names addObject:name];
        if (![identifier length] && !field(app,@"kind")) identifier=appID;
        NSString *keywords=[NSString stringWithFormat:@"%@ %@",firewallAppKindName(firewallAppKind(app)),identifier];
        if (matchesSearch(terms,name,keywords)) [matches addObject:app];
    }
    NSUInteger matched=[matches count], shown=MIN(matched,40+firewallAppsExtra);
    if (!matched) [self help:@"No matching apps."];
    if (matched>shown) {
        [self firewallButtonRow:[NSString stringWithFormat:@"Showing %lu of %lu apps",
            (unsigned long)shown,(unsigned long)matched] detail:nil
            button:@"Show More Apps" key:@"firewall.appsMore" enabled:YES];
    }
    for (NSUInteger index=0; index<shown; index++) {
        NSDictionary *app=[matches objectAtIndex:index];
        NSString *appID=text(app,@"id"), *name=text(app,@"name"), *identifier=text(app,@"identifier");
        NSString *kind=firewallAppKind(app), *kindName=firewallAppKindName(kind);
        if (![identifier length] && !field(app,@"kind")) identifier=appID;
        if (![name length]) name=[identifier length] ? identifier : @"Unnamed app";
        if ([names countForObject:name]>1 && [identifier length] && ![name isEqual:identifier])
            name=[NSString stringWithFormat:@"%@ (%@)",name,identifier];

        BOOL allowed=number(app,@"allowed"), native=[kind isEqual:@"native"], snap=[kind isEqual:@"snap"];
        NSString *reason=text(app,@"reason");
        if (![reason length]) {
            if (native) reason=allowed ? @"Run Offline is off for new LumenStep launches." :
                @"Run Offline is on for new LumenStep launches.";
            else if (snap) reason=allowed ? @"Network access on for everyone." : @"Network access blocked for everyone.";
            else reason=allowed ? @"Using Flatpak permissions." : @"Network access blocked.";
        }
        NSString *label=native ? [name stringByAppendingString:@" · Run Offline"] : name;
        NSString *details=[kindName length] ? [NSString stringWithFormat:@"%@ · %@",kindName,reason] : reason;
        if (!firewallAppEditable(app)) {
            LMPreferenceRow *row=[form addRow:label controls:nil];
            [row setDetail:details]; row->gap=LMSpace4;
        } else {
            NSSwitch *control=[self check:label detail:details
                key:[@"firewall.app." stringByAppendingString:appID] on:native ? !allowed : allowed];
            [control setToolTip:[NSString stringWithFormat:native ? @"Run Offline for %@" : @"Network access for %@",name]];
            [control setEnabled:!number(info,@"busy")];
        }
    }
}

- (void)firewallPage {
    NSDictionary *info=field(state,@"firewall");
    BOOL on=number(info,@"enabled"), busy=number(info,@"busy");
    BOOL external=[text(info,@"mode") isEqual:@"external"], hasError=[text(info,@"error") length]>0;
    BOOL available=firewallAvailable(info), writable=[self firewallCanChange];
    BOOL conflict=[text(info,@"mode") isEqual:@"conflict"];
    NSString *network=text(info,@"network");
    BOOL connected=[text(info,@"uuid") length]>0;
    NSUInteger profileIndex=[firewallProfiles() indexOfObject:text(info,@"profile")];
    NSString *protection=external ? @"Managed by another firewall." : !available ?
        (hasError ? @"Unavailable" : @"Checking protection…") :
        conflict ? @"On · Another firewall is also filtering traffic." :
        on ? @"On · Unrequested incoming connections are blocked." : @"Off · Incoming connections can reach this computer.";
    NSArray *rules=field(info,@"rules");
    NSButton *statusButton=[self button:@"Refresh Status" key:@"firewall.status"];
    [statusButton setEnabled:!busy];
    NSMutableArray *actions=[NSMutableArray arrayWithObject:statusButton];
    if (available) {
        NSButton *power=[self button:on ? @"Turn Off…" : @"Turn On" key:@"firewall.power"];
        [power setEnabled:writable]; [actions addObject:power];
    }
    LMPreferenceRow *statusRow=[form addRow:@"Protection" controls:actions];
    [statusRow setDetail:protection]; statusRow->hugControls=YES; statusRow->gap=LMSpace4;

    if (number(info,@"pending")) {
        NSString *token=text(info,@"pendingId");
        NSButton *undo=[self button:@"Undo" key:[@"firewall.undo." stringByAppendingString:token]];
        NSButton *keep=[self button:@"Keep Changes" key:[@"firewall.keep." stringByAppendingString:token]];
        [undo setEnabled:!busy && [token length]]; [keep setEnabled:!busy && [token length]];
        LMPreferenceRow *row=[form addRow:@"Review the change" controls:[NSArray arrayWithObjects:undo,keep,nil]];
        NSTimeInterval deadline=[field(info,@"pendingUntil") doubleValue];
        [row setDetail:deadline>0 ? [NSString stringWithFormat:@"To keep this change, confirm by %@.",
            LMFormatTime([NSDate dateWithTimeIntervalSince1970:deadline],nil,YES)] :
            @"If you leave this change unconfirmed, it will be undone."];
        row->hugControls=YES; row->gap=LMSpace4;
    }

    if (available) {
        NSString *current=[network length] ? network : connected ? @"Connected" : @"Not connected";
        if (connected && profileIndex!=NSNotFound)
            current=[NSString stringWithFormat:@"%@ · %@",current,[firewallProfileNames() objectAtIndex:profileIndex]];
        [self row:@"Current network" detail:current];

        [self heading:@"Sharing"];
        if (on && connected)
            [self firewallButtonRow:@"Share a service" detail:@"Choose who can connect and for how long."
                button:@"Share a Service…" key:@"firewall.share" enabled:writable];
        else [self help:on ? @"Connect to a network to share a service." : @"Turn on the firewall to manage sharing."];
        NSArray *serviceNames=firewallServiceNames();
        for (NSDictionary *rule in rules) {
            BOOL share=([field(rule,@"expires") doubleValue]>0 || [serviceNames containsObject:text(rule,@"label")]) &&
                [text(rule,@"action") isEqual:@"allow"] && [text(rule,@"direction") isEqual:@"in"];
            if (share) [self firewallRuleRow:rule sharing:YES];
        }
    }

    if ([text(info,@"mode") length] || field(info,@"apps")) [self firewallAppRows:info];

    if (available) {
        [self heading:@"Advanced"];
        [self firewallButtonRow:@"Rules" detail:nil
            button:firewallAdvanced ? @"Hide Rules" : @"Show Rules" key:@"firewall.advanced" enabled:YES];
        if (firewallAdvanced) {
            if (connected) {
                NSPopUpButton *profile=[self choice:@"Network profile"
                    detail:@"The profile follows the saved connection. A wired connection may use the same profile in different places."
                    key:@"firewall.profile" items:firewallProfileNames() index:profileIndex==NSNotFound ? 0 : (int)profileIndex];
                [profile setEnabled:writable];
            }
            [self firewallButtonRow:@"Custom rules" detail:[rules count] ? nil : @"No custom rules."
                button:@"Add Rule…" key:@"firewall.add" enabled:writable];
            for (NSDictionary *rule in rules) [self firewallRuleRow:rule sharing:NO];
        }

        [self firewallButtonRow:@"Diagnostics" detail:nil
            button:firewallDiagnostics ? @"Hide Diagnostics" : @"Show Diagnostics" key:@"firewall.diagnostics" enabled:YES];
        if (firewallDiagnostics) {
            NSArray *events=field(info,@"events"), *connections=field(info,@"connections");
            [self heading:@"Recent firewall activity"];
            if (![events count]) [self help:@"No recent activity to show."];
            for (NSString *event in events) [self help:event];
            NSString *summary=connections && ![connections count] ? @"No open IP connections." :
                @"See what this computer is listening for and what it is connected to.";
            [self firewallButtonRow:@"Open connections" detail:summary
                button:@"Check Connections" key:@"firewall.connections" enabled:!busy];
            for (NSString *connection in connections) [self help:connection];
        }
    }
}

- (void)firewallChoice:(NSString *)key label:(NSString *)label items:(NSArray *)items
                 index:(NSInteger)index help:(NSString *)help {
    LMChoice *choice=[[[LMPreferenceChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
    [choice setToolTip:label]; [choice addItemsWithTitles:items]; [choice selectItemAtIndex:index];
    [firewallForm addControl:key label:label control:choice help:help];
    if ([key isEqual:@"recipient"]) {
        [choice setTarget:self]; [choice setAction:@selector(firewallRecipientChanged:)];
    } else if ([key isEqual:@"service"]) {
        [choice setTarget:self]; [choice setAction:@selector(firewallServiceChanged:)];
    } else if ([key isEqual:@"direction"]) {
        [choice setTarget:self]; [choice setAction:@selector(firewallDirectionChanged:)];
    }
}

- (void)firewallDirectionChanged:(NSControl *)sender {
    BOOL forwarded=[(NSPopUpButton *)sender indexOfSelectedItem]==2;
    [firewallForm setHelp:forwarded ?
        @"Traffic passing through this computer. The rule matches the destination address and port after translation. An allow rule can make an exception to a block." : nil
        forKey:@"direction"];
}

- (void)firewallServiceChanged:(NSControl *)sender {
    NSInteger index=[(NSPopUpButton *)sender indexOfSelectedItem];
    [firewallForm setHelp:[NSString stringWithFormat:@"TCP port %d.",firewallServices[index].port] forKey:@"service"];
}

- (void)firewallRecipientChanged:(NSControl *)sender {
    BOOL one=firewallPick(firewallForm,@"recipient")==0;
    [firewallForm setHelp:one ? @"Use the address shown in the other device’s network settings." :
        @"Any device that can reach this computer through this network can connect." forKey:@"recipient"];
    if (!one) [firewallForm setString:@"" forKey:@"peer"];
    [[firewallForm fieldForKey:@"peer"] setEnabled:one];
    (void)sender;
}

- (void)firewallOpenForm:(BOOL)advanced {
    NSDictionary *info=field(state,@"firewall");
    NSString *uuid=text(info,@"uuid"), *name=text(info,@"network");
    if (![self firewallCanChange] || (!advanced && (![uuid length] || !number(info,@"enabled"))) ||
        decision || sheet || pairingSheet || [LMReview activeIn:[self window]]) return;
    NSString *intro=advanced ? @"Choose the traffic this rule applies to." :
        [NSString stringWithFormat:@"Allow connections to a service on %@. The service must already be running.",
            [name length] ? name : @"this network"];
    firewallForm=[LMFormSheet presentFormIn:[self window] header:0 title:advanced ? @"Add Firewall Rule" : @"Share a Service"
        explanation:intro confirm:advanced ? @"Add Rule" : @"Share" target:self action:@selector(firewallFormAnswered:)];
    if (!firewallForm) return;
    decision=[[NSArray alloc] initWithObjects:@"firewall",nil];
    firewallFormNetwork=[uuid copy];
    [firewallForm setValidator:self];
    [firewallForm setTextScale:scale touch:[self byTouch] rightToLeft:rtl];
    if (advanced) {
        [self firewallChoice:@"action" label:@"Action" items:words(@"Allow|Block") index:0 help:nil];
        [self firewallChoice:@"direction" label:@"Direction" items:firewallDirectionNames() index:0 help:nil];
        [self firewallChoice:@"proto" label:@"Protocol" items:words(@"TCP|UDP") index:0 help:nil];
        [firewallForm addField:@"port" label:@"Port" required:YES value:@"" help:nil remedy:firewallPortRemedy];
        [self firewallChoice:@"scope" label:@"Applies on" items:words(@"This Network|Home Networks|Work Networks|All Networks")
            index:[uuid length] ? 0 : 1 help:@"For this network only, stay connected until the rule is added."];
        [firewallForm addField:@"peer" label:@"Device address or range" required:NO value:@""
            help:@"Leave empty to match any device." remedy:firewallRangeRemedy];
        [firewallForm addField:@"label" label:@"Rule name" required:NO value:@""
            help:nil remedy:@"Enter a name up to 80 characters."];
    } else {
        NSString *portHelp=[NSString stringWithFormat:@"TCP port %d.",firewallServices[0].port];
        [self firewallChoice:@"service" label:@"Service" items:firewallServiceNames() index:0 help:portHelp];
        [self firewallChoice:@"recipient" label:@"Share with" items:words(@"One Device|Devices on This Network")
            index:0 help:@"Use the address shown in the other device’s network settings."];
        [firewallForm addField:@"peer" label:@"Device IP address" required:NO value:@"" help:nil remedy:firewallPeerRemedy];
    }
    [self firewallChoice:@"duration" label:@"Duration" items:words(@"15 Minutes|1 Hour|Until Removed") index:0 help:nil];
}

- (BOOL)firewallAccepts:(NSString *)value key:(NSString *)key {
    NSString *trimmed=firewallTrim(value);
    if ([key isEqual:@"port"]) return firewallNumber(trimmed,1,65535);
    if ([key isEqual:@"label"]) return [trimmed length]<=80;
    if ([key isEqual:@"peer"]) return firewallAddress(trimmed,[firewallForm controlForKey:@"scope"]!=nil);
    return YES;
}

- (BOOL)firewallFormMayClose {
    BOOL advanced=[firewallForm controlForKey:@"scope"]!=nil;
    BOOL local=!advanced || firewallPick(firewallForm,@"scope")==0;
    NSDictionary *info=field(state,@"firewall");
    if (local && (![firewallFormNetwork length] || ![firewallFormNetwork isEqual:text(info,@"uuid")])) {
        [firewallForm answerProblem:@"The network changed. Close this form and open it again on the network you want." forKey:nil];
        return NO;
    }
    if (page!=FirewallPage || ![self firewallCanChange] || (!advanced && !number(info,@"enabled"))) {
        [firewallForm answerProblem:@"Firewall settings changed. Close this form and check protection before trying again." forKey:nil];
        return NO;
    }
    if (!advanced && firewallPick(firewallForm,@"recipient")==0 && ![firewallTrim([firewallForm stringForKey:@"peer"]) length]) {
        [firewallForm answerProblem:firewallPeerRemedy forKey:@"peer"];
        return NO;
    }
    return YES;
}

- (void)firewallFormAnswered:(LMFormSheet *)formSheet {
    [decision release]; decision=nil;
    BOOL advanced=[formSheet controlForKey:@"scope"]!=nil;
    NSString *source=advanced ? @"firewall.add" : @"firewall.share";
    if ([formSheet confirmed]) {
        NSInteger duration=firewallPick(formSheet,@"duration");
        int minutes=duration==0 ? 15 : duration==1 ? 60 : 0;
        NSString *label=firewallTrim([formSheet stringForKey:@"label"]), *peer=firewallTrim([formSheet stringForKey:@"peer"]);
        NSString *action=advanced && firewallPick(formSheet,@"action")==1 ? @"block" : @"allow";
        NSString *direction=[firewallDirections() objectAtIndex:firewallPick(formSheet,@"direction")];
        NSString *proto=advanced && firewallPick(formSheet,@"proto")==1 ? @"udp" : @"tcp";
        NSString *scope=advanced ? [firewallScopes() objectAtIndex:firewallPick(formSheet,@"scope")] : @"network";
        int port=[firewallTrim([formSheet stringForKey:@"port"]) intValue];
        if (!advanced) {
            NSInteger option=firewallPick(formSheet,@"service");
            port=firewallServices[option].port;
            label=firewallServices[option].name;
        }
        NSMutableDictionary *request=[NSMutableDictionary dictionaryWithObjectsAndKeys:@"add",@"op",action,@"action",
            direction,@"direction",proto,@"proto",[NSNumber numberWithInt:port],@"port",
            [peer length] ? peer : @"any",@"peer",scope,@"scope",[NSNumber numberWithInt:minutes],@"minutes",label,@"label",nil];
        if ([scope isEqual:@"network"]) [request setObject:firewallFormNetwork forKey:@"uuid"];
        if (!minutes) {
            NSString *reason;
            if (advanced) {
                BOOL forwarded=[direction isEqual:@"forward"];
                NSString *address=[peer length] ? peer : forwarded ? @"any destination" : @"any device";
                reason=[NSString stringWithFormat:@"%@ %@ %@ %d %@ %@ on %@. This rule stays in effect until you remove it.",
                    [action capitalizedString],[firewallDirectionName(direction) lowercaseString],[proto uppercaseString],port,
                    forwarded ? @"to" : @"for",address,firewallScopeName(scope)];
            } else {
                NSString *network=text(field(state,@"firewall"),@"network");
                reason=[NSString stringWithFormat:@"%@ can connect to %@ (TCP %d) on %@ until you stop sharing.",
                    [peer length] ? peer : @"Any device",label,port,[network length] ? network : @"this network"];
            }
            [self firewallReview:advanced ? @"Add a Permanent Rule?" : @"Share Until Removed?"
                reason:reason confirm:advanced ? @"Add Rule" : @"Share" request:request from:source];
        } else [self send:@"firewall" value:request from:source];
    }
    firewallForm=nil;
    [firewallFormNetwork release]; firewallFormNetwork=nil;
}

- (void)firewallReview:(NSString *)title reason:(NSString *)reason confirm:(NSString *)verb
               request:(NSDictionary *)request from:(NSString *)source {
    if (decision || sheet || pairingSheet || [LMReview activeIn:[self window]]) return;
    LMReview *review=[LMReview presentIn:[self window] header:0 title:title explanation:reason confirm:verb
        target:self action:@selector(firewallReviewAnswered:)];
    if (!review) return;
    decision=[[NSArray alloc] initWithObjects:@"firewall",nil];
    NSString *op=text(request,@"op");
    NSDictionary *app=[op isEqual:@"app"] ? firewallFindApp(field(state,@"firewall"),text(request,@"id")) : nil;
    firewallReviewRequest=[[NSDictionary alloc] initWithObjectsAndKeys:request,@"request",source,@"source",app,@"app",nil];
    [review setConstructive:[op isEqual:@"profile"] || [op isEqual:@"app"]];
    [review setTextScale:scale touch:[self byTouch] rightToLeft:rtl];
}

- (void)firewallReviewAnswered:(LMReview *)review {
    [decision release]; decision=nil;
    NSDictionary *request=field(firewallReviewRequest,@"request");
    NSString *source=text(firewallReviewRequest,@"source");
    if ([review confirmed]) {
        NSDictionary *info=field(state,@"firewall");
        NSString *problem=nil;
        if ([text(request,@"op") isEqual:@"app"]) {
            NSDictionary *app=firewallFindApp(info,text(request,@"id"));
            NSDictionary *original=field(firewallReviewRequest,@"app");
            if (page!=FirewallPage || number(info,@"busy") || !firewallAppEditable(app) ||
                ![firewallAppKind(app) isEqual:firewallAppKind(original)] ||
                ![text(app,@"identifier") isEqual:text(original,@"identifier")] ||
                number(app,@"allowed")==number(request,@"allowed"))
                problem=@"The app’s settings changed. Refresh the app list and try again.";
        } else if (page!=FirewallPage || ![self firewallCanChange] || ([text(request,@"uuid") length] &&
            ![text(request,@"uuid") isEqual:text(info,@"uuid")])) {
            problem=@"Firewall settings changed. Check the current network and try again.";
        }
        if (problem) {
            [asker autorelease]; asker=[source copy];
            [self answer:problem error:YES];
        } else [self send:@"firewall" value:request from:source];
    }
    [firewallReviewRequest release]; firewallReviewRequest=nil;
}

- (void)firewallAppAction:(NSString *)key sender:(NSSwitch *)sender {
    NSDictionary *info=field(state,@"firewall");
    NSString *appID=[key substringFromIndex:[@"firewall.app." length]];
    NSDictionary *app=firewallFindApp(info,appID);
    NSString *kind=firewallAppKind(app);
    BOOL native=[kind isEqual:@"native"], snap=[kind isEqual:@"snap"];
    BOOL previous=number(app,@"allowed"), on=[sender state]==NSOnState, allowed=native ? !on : on;
    [sender setState:(native ? !previous : previous) ? NSOnState : NSOffState];
    if (!firewallAppEditable(app) || number(info,@"busy") || allowed==previous) return;
    NSString *name=text(app,@"name"), *identifier=text(app,@"identifier");
    if (![name length]) name=[identifier length] ? identifier : @"This app";
    else if ([identifier length] && ![identifier isEqual:name])
        name=[NSString stringWithFormat:@"%@ (%@)",name,identifier];
    NSString *title, *verb, *explanation;
    if (native) {
        title=allowed ? @"Turn Off Run Offline?" : @"Run App Offline?";
        verb=allowed ? @"Turn Off" : @"Run Offline";
        explanation=allowed ?
            @"New LumenStep launches of %@ will use its usual network access. Running instances, Terminal launches, and services keep their current access." :
            @"New LumenStep launches of %@ will run without network access, sound, or some desktop services. Running instances, Terminal launches, and services keep their current access.";
    } else if (snap) {
        title=allowed ? @"Restore Snap Network Access?" : @"Block Snap Network Access?";
        verb=allowed ? @"Restore Access" : @"Block Access";
        explanation=allowed ?
            @"Restore the previously connected network permissions for %@. This applies to everyone on this computer and requires an administrator." :
            @"Block %@ from the network, including local devices. Restart the app and its services to apply the change. This affects everyone on this computer and requires an administrator.";
    } else {
        title=allowed ? @"Restore Flatpak Network Permissions?" : @"Block App Network Access?";
        verb=allowed ? @"Restore Permissions" : @"Block Access";
        explanation=allowed ?
            @"%@ will use its Flatpak network permissions again. Quit and reopen the app to apply the change." :
            @"%@ will lose access to the network, including devices on your local network. Quit and reopen the app to apply the change.";
    }
    [self firewallReview:title reason:[NSString stringWithFormat:explanation,name] confirm:verb
        request:[NSDictionary dictionaryWithObjectsAndKeys:@"app",@"op",appID,@"id",
            [NSNumber numberWithBool:allowed],@"allowed",nil] from:key];
}

- (void)firewallAction:(NSString *)key sender:(NSControl *)sender {
    NSDictionary *info=field(state,@"firewall");
    if ([key isEqual:@"firewall.link"]) {
        [self rememberLocation];
        [search setStringValue:@""]; filtering=NO; page=FirewallPage; detail=YES;
        [self filterForSearchChange:YES];
        [self focusControl:[controls objectForKey:@"firewall.status"]];
        return;
    }
    if ([key isEqual:@"firewall.status"] || [key isEqual:@"firewall.connections"] || [key isEqual:@"firewall.apps"]) {
        if (!number(info,@"busy")) {
            NSString *op=[key substringFromIndex:[@"firewall." length]];
            [self send:@"firewall" value:[NSDictionary dictionaryWithObject:op forKey:@"op"]];
        }
        return;
    }
    if ([key isEqual:@"firewall.appsMore"]) {
        firewallAppsExtra+=40;
        [self render];
        return;
    }
    if ([key hasPrefix:@"firewall.app."]) {
        [self firewallAppAction:key sender:(NSSwitch *)sender];
        return;
    }
    if ([key isEqual:@"firewall.advanced"] || [key isEqual:@"firewall.diagnostics"]) {
        if ([key isEqual:@"firewall.advanced"]) firewallAdvanced=!firewallAdvanced;
        else firewallDiagnostics=!firewallDiagnostics;
        [self render];
        return;
    }
    if ([key hasPrefix:@"firewall.keep."] || [key hasPrefix:@"firewall.undo."]) {
        NSString *token=[key substringFromIndex:[@"firewall.keep." length]];
        if (number(info,@"pending") && !number(info,@"busy") && [token length] && [token isEqual:text(info,@"pendingId")]) {
            NSString *op=[key hasPrefix:@"firewall.keep."] ? @"confirm" : @"undo";
            [self send:@"firewall" value:[NSDictionary dictionaryWithObjectsAndKeys:op,@"op",token,@"id",nil]];
        }
        return;
    }
    BOOL stopping=[key hasPrefix:@"firewall.stop."];
    if (![self firewallCanChange] && !(stopping && firewallAvailable(info) && !number(info,@"busy"))) return;
    if ([key isEqual:@"firewall.power"]) {
        BOOL on=number(info,@"enabled");
        NSDictionary *request=[NSDictionary dictionaryWithObject:on ? @"disable" : @"enable" forKey:@"op"];
        if (!on) [self send:@"firewall" value:request];
        else [self firewallReview:@"Turn Off the Firewall?"
            reason:@"Incoming connections will no longer be filtered by the LumenStep firewall."
            confirm:@"Turn Off" request:request from:key];
    } else if ([key isEqual:@"firewall.share"] || [key isEqual:@"firewall.add"]) {
        [self firewallOpenForm:[key isEqual:@"firewall.add"]];
    } else if ([key isEqual:@"firewall.profile"]) {
        NSArray *profiles=firewallProfiles();
        NSUInteger old=[profiles indexOfObject:text(info,@"profile")];
        NSInteger next=[(NSPopUpButton *)sender indexOfSelectedItem];
        [(NSPopUpButton *)sender selectItemAtIndex:old==NSNotFound ? 0 : (NSInteger)old];
        if (next<0 || next>=(NSInteger)[profiles count] || (NSUInteger)next==old || ![text(info,@"uuid") length]) return;
        NSString *newProfileName=[firewallProfileNames() objectAtIndex:next];
        NSString *reason=[NSString stringWithFormat:@"Rules for %@ networks will apply on %@.",
            newProfileName,[text(info,@"network") length] ? text(info,@"network") : @"this network"];
        [self firewallReview:@"Change Network Profile?" reason:reason confirm:@"Change Profile"
            request:[NSDictionary dictionaryWithObjectsAndKeys:@"profile",@"op",[profiles objectAtIndex:next],@"profile",
                text(info,@"uuid"),@"uuid",nil] from:key];
    } else if ([key hasPrefix:@"firewall.remove."] || [key hasPrefix:@"firewall.removeShare."] || stopping) {
        BOOL permanentShare=[key hasPrefix:@"firewall.removeShare."];
        NSString *prefix=stopping ? @"firewall.stop." : permanentShare ? @"firewall.removeShare." : @"firewall.remove.";
        NSString *rid=[key substringFromIndex:[prefix length]];
        for (NSDictionary *rule in field(info,@"rules")) {
            if (![text(rule,@"id") isEqual:rid]) continue;
            NSDictionary *request=[NSDictionary dictionaryWithObjectsAndKeys:@"remove",@"op",rid,@"id",nil];
            if (stopping && [field(rule,@"expires") doubleValue]>0 && [text(rule,@"action") isEqual:@"allow"])
                [self send:@"firewall" value:request];
            else {
                BOOL blocking=[text(rule,@"action") isEqual:@"block"];
                [self firewallReview:@"Remove Firewall Rule?" reason:blocking ?
                    @"The firewall will stop blocking traffic that matched this rule." :
                    @"Traffic allowed by this rule may stop. If a review appears, choose Keep Changes to finish removing the rule."
                    confirm:@"Remove Rule" request:request from:key];
            }
            break;
        }
    }
}

- (void)firewallPlaceNotes:(NSMutableSet *)now {
    NSDictionary *info=field(state,@"firewall");
    NSString *key=[askedBy objectForKey:@"firewall"] ?: @"firewall.status";
    [self say:text(info,@"error") error:YES under:key now:now];
    if (number(info,@"busy")) [self say:@"Waiting for the firewall…" error:NO under:key now:now];
}
