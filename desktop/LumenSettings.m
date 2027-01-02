// SPDX-License-Identifier: GPL-2.0-or-later
#import "../kit/LumenPreferences.inc"
#import "../kit/LumenValue.inc"
#import "../kit/LumenUtility.inc"
#import "../kit/LumenSidebar.inc"
#import "../kit/LumenNavigation.h"
#import "../kit/LumenForm.inc"
#import "../kit/LumenMenu.h"
#import "../kit/LumenSelection.inc"
#import "../kit/LumenSegments.inc"
#import "../kit/LumenPeople.h"
#import "../kit/LumenRowList.inc"
#import "../kit/LumenProgress.inc"
#import "../kit/LumenMeter.inc"
#import "../kit/LumenBar.inc"
#import "../kit/LumenDisclosureRow.inc"
#import "../kit/LumenTransport.inc"
#include "NativeLevel.inc"
#include "NativeDeviceIcon.inc"
#import "../kit/LumenClipboard.h"
#import "../kit/LumenOptionSheet.inc"
#import "../kit/LumenPhotoSheet.inc"
#import "../kit/LumenPlaces.inc"
#import "../kit/LumenPlaceOptions.inc"
#import "../kit/LumenAccount.inc"
#import "../kit/LumenHelper.inc"
#import "../kit/LumenPhoto.h"
#import "../kit/LumenLoad.inc"
#import "AssistantUsageCards.inc"
#include <sys/socket.h>
#include <errno.h>
#include <fcntl.h>
#include <arpa/inet.h>

static int settingsSocketFd = 0;

static NSArray *words(NSString *s) { return [s componentsSeparatedByString:@"|"]; }
static id field(NSDictionary *d, NSString *key) {
    id value=[d objectForKey:key];
    return value==[NSNull null] ? nil : value;
}
static int number(NSDictionary *d, NSString *key) { return [field(d,key) intValue]; }
static NSString *text(NSDictionary *d, NSString *key) { return field(d,key) ?: @""; }
// The camera a photo is taken with, or nothing on a computer that has none.
static NSString *cameraPath(NSDictionary *state) {
    NSString *path=field(field(field(state,@"webcam"),@"selected"),@"device");
    return [path isKindOfClass:[NSString class]] && [path hasPrefix:@"/dev/"] ? path : @"";
}
// A photo on its way to the account: 1 once sent, 2 while the service is busy with it.
static int photoSent;
static NSString *pct(int value) { return [NSString stringWithFormat:@"%d%%",value]; }
// On a reader thread: the first of these files that is a picture, no larger in memory than the edge
// asked for. A damaged one is refused, because GNUstep would crash on it.
static id readPicture(NSString *path, id context, LMDiskAsk *ask) {
    for (NSString *file in [context objectForKey:@"files"]) {
        NSData *data=[NSData dataWithContentsOfFile:file];
        NSImage *image=[data length] ? LMPhotoMake(data,[[context objectForKey:@"edge"] intValue],NULL) : nil;
        if (image) return image;
        if ([ask isCancelled]) break;
    }
    [ask fail:EINVAL reason:@"Not a picture"];
    return nil;
}
static NSDictionary *pictureIn(NSArray *files, int edge) {
    return [NSDictionary dictionaryWithObjectsAndKeys:files,@"files",[NSNumber numberWithInt:edge],@"edge",nil];
}
// Every half hour of the day, and the saved time when it is another one, as the shell stores them.
static NSArray *startTimes(NSString *saved) {
    NSMutableArray *times=[NSMutableArray array];
    for (int minute=0;minute<24*60;minute+=30)
        [times addObject:[NSString stringWithFormat:@"%02d:%02d",minute/60,minute%60]];
    if ([saved length]==5 && ![times containsObject:saved]) {
        [times addObject:saved]; [times sortUsingSelector:@selector(compare:)];
    }
    return times;
}
static NSArray *powerRules(void) { return words(@"ruleProfile|displayOff|lockDelay|sleepDelay|lidAction"); }
static NSString *wallpaperName(NSString *value) {
    return [value hasPrefix:@"/"] ? [value lastPathComponent] : (value ?: @"");
}
static NSString *wallpaperDisplayTitle(NSString *value) {
    NSString *leaf=[wallpaperName(value) stringByDeletingPathExtension];
    if (![leaf length]) return @"Default Wallpaper";
    NSString *spaced=[[leaf stringByReplacingOccurrencesOfString:@"_" withString:@" "]
        stringByReplacingOccurrencesOfString:@"-" withString:@" "];
    return [spaced capitalizedString];
}

// Display order is independent of the page IDs used by settings.py and shell shortcuts.
typedef enum { Hardware, Personalization, System, Accounts } SettingsGroup;
enum { FirewallPage = 23 };
typedef struct {
    int page;
    SettingsGroup group;
    NSString *title, *hint, *keywords;
} SettingsPage;

static const SettingsPage settingsPages[] = {
    {0, Hardware, @"Network", @"Connections and internet access",
     @"wireless wifi wi-fi enable scan for nearby saved networks manage connections join forget ipv4 address gateway internet ethernet vpn wireguard"},
    {FirewallPage, Hardware, @"Firewall", @"Manage incoming connections and share services on your network",
     @"internet security network protection inbound outbound port allow block filter packet nftables flatpak snap forwarding"},
    {15, Hardware, @"Bluetooth", @"Pair and manage Bluetooth devices",
     @"bluetooth headphones earbuds mouse keyboard pair connect battery speaker wireless audio adapter discoverable"},
    {16, Hardware, @"Continuity", @"Connect your phone and send files to it",
     @"continuity phone tablet android iphone kde connect send files share pair unpair code nearby browse storage photos battery hotspot"},
    {20, Hardware, @"Casting", @"Show your screen or play sound on a TV or speaker nearby",
     @"cast casting chromecast google tv sony bravia airplay airplay 2 apple tv miracast wireless display screen mirroring wifi direct mice raop speaker tv"},
    {1, Hardware, @"Sound", @"Speakers, microphone and camera",
     @"audio media volume mute unmute speakers input output device level microphone mic headphones webcam camera video"},
    {3, Hardware, @"Displays", @"",
     @"monitors resolution and refresh rate scale scaling rotation rotate orientation arrangement layout identify screen portrait landscape move selected enable"},
    {10, Hardware, @"Input Devices", @"Keyboard, mouse, touchpad and typing by voice",
     @"keyboard mouse touchpad pointing stick trackpoint dictation voice speech whisper microphone rambler typing stylus pen digitizer tablet pressure barrel button palm rejection battery"},
    {18, Hardware, @"Printers", @"Add printers and manage print queues",
     @"printer printing print queue jobs documents ink toner supplies paper default test page add remove pause resume cancel airprint ipp usb network driverless cups"},

    {4, Personalization, @"Appearance", @"Choose your wallpaper, theme and accent color",
     @"theme & colors wallpaper backgrounds pictures browse collection gallery add folder light dark mode automatic schedule set start times accent custom hex colours apply tint window surfaces restore defaults"},
    {5, Personalization, @"Fonts & Text Size", @"Fonts and sizes for the desktop and Terminal",
     @"typography typeface family desktop system terminal monospace nerd larger smaller bigger restore defaults"},
    {7, Personalization, @"Desktop & Dock", @"Arrange your Dock and manage desktop widgets",
     @"icons size small medium large position left right side bottom vertical visibility hide auto-hide autohide dodge windows always visible fullscreen widgets"},
    {8, Personalization, @"Default Apps", @"Choose which app opens your files and links",
     @"applications associations open with terminal console emulator xdg-terminal-exec folders directories file manager plain text markdown pdf jpeg jpg png webp svg images video streams iptv watch audio music listen feeds rss opml reader fonts archives zip web links protocols uri schemes email mailto browser files calendar ics contacts vcard packages deb store"},

    {17, System, @"Actions & AI", @"Press Super+A anywhere, click Assistant in the Dock, or press Shift+Enter in Actions (Super+/)",
     @"actions services super slash providers assistant ai agent mcp lumen-mcp external servers stdio json import github sqlite claude codex antigravity grok copilot github copilot acp install sign in subscription full access unsupervised yolo external cli terminal ide usage limits quota plan left remaining reset"},
    {13, System, @"Clipboard", @"Find and reuse copied text and images", @"copy paste history memory super v"},
    {12, System, @"Notifications", @"Choose how apps reach you on the panel and in history", @"alerts do not disturb bell silent"},
    {21, System, @"Clock & Region", @"Set your time zone, regional formats and place",
     @"clock time format 12-hour 24-hour 12h 24h am/pm military time zone timezone date travel location weather"},
    {19, System, @"Privacy", @"Manage file history, crash reports and what to show in recordings",
     @"privacy recent files history remember retention exclude private folders clear forget demo recording crash reports diagnostics telemetry sentry stack trace weekly usage summary"},
    {6, System, @"Power", @"Battery, brightness, power mode and when to suspend",
     @"battery suspend brightness lid sleep backlight energy saver performance balanced low stay awake caffeine health charge limit keyboard display off timers"},
    {2, System, @"Sign-In & Lock Screen", @"Choose how your session starts, locks and resumes",
     @"login startup restore previous session crash recovery logout security password idle automatic delay timeout lock after now never"},
    {14, System, @"About", @"Hardware, firmware, storage and system details",
     @"about this computer mac pc device specs specifications hardware system cpu processor gpu graphics ram memory storage disk ssd nvme bios uefi efi firmware secure boot tpm serial model sku motherboard board manufacturer brand lenovo thinkpad dell hp framework apple kernel os debian lumenstep uptime hostname copy"},
    {22, System, @"Backups & Restore", @"File History on this computer, Backup Drive and system restore",
     @"backup backups restore history time machine recovery snapshots earlier versions excluded folders free up space drive health milestone encrypted off-computer"},

    {9, Accounts, @"Online Accounts", @"Connect accounts and choose which apps can use them",
     @"google gmail contacts calendar drive disconnect imap pop email webdav caldav carddav files sign in sync add remove incoming outgoing server protocol"},
    {11, Accounts, @"Users", @"Manage your local account on this computer",
     @"profile choose picture photo avatar full name email change password local account login administrator"}
};

static BOOL matchesSearch(NSArray *terms, NSString *title, NSString *keywords) {
    NSString *index=keywords ? [NSString stringWithFormat:@"%@ %@",title,keywords] : title;
    for (NSString *word in terms) {
        if ([word length] && [index rangeOfString:word options:NSCaseInsensitiveSearch].location==NSNotFound) return NO;
    }
    return YES;
}

static NSArray *actionsTabTitles(void) { return words(@"Assistant|Permissions|On This Device|Actions & Recall|Connections|Usage"); }
enum { ActionsUsageTab = 5 };

// Each match names its destination. Never route a search by translated text or row index.
typedef struct { int page; NSString *key, *name, *aliases; int tab; } Destination;
static const Destination destinations[]={
    {0,@"wireless",@"Wi-Fi",@"enable turn on wifi wireless"},
    {0,@"scan",@"Search for networks",@"scan for wi-fi nearby wifi join password"},
    {0,@"saved",@"Saved networks",@"connect forget"},
    {0,@"editor",@"Manage connections",@"ethernet profiles"},
    {FirewallPage,@"firewall.status",@"Firewall status",@"firewall protection enabled on off"},
    {FirewallPage,@"firewall.share",@"Share a service",@"temporary sharing open port file sharing website preview remote login ssh smb local device"},
    {FirewallPage,@"firewall.apps",@"App Network Access",@"flatpak snap native app permissions offline block internet"},
    {FirewallPage,@"firewall.advanced",@"Advanced rules",@"port protocol inbound outbound forwarded forwarding router allow block custom permanent rule public home work network profile"},
    {FirewallPage,@"firewall.diagnostics",@"Firewall diagnostics",@"blocked connections events troubleshoot log"},
    {15,@"bluetooth.power",@"Bluetooth",@"enable bluetooth turn on power radio adapter wireless"},
    {15,@"bluetooth.myDevices",@"Paired devices",@"bluetooth headphones earbuds mouse keyboard speaker connected battery forget disconnect"},
    {15,@"bluetooth.scan",@"Search for Bluetooth devices",@"scan for bluetooth devices pair nearby discover add"},
    {16,@"continuity.enabled",@"Connect a phone",@"enable continuity phone tablet kde connect send files share"},
    {16,@"continuity.paired",@"Paired phones",@"continuity phone storage browse files android unpair battery"},
    {16,@"continuity.nearby",@"Nearby phones",@"continuity pair look nearby code kde connect"},
    {20,@"casting.defaultSource",@"What to cast first",@"default cast source cast casting screen window audio mirror google tv sony airplay miracast"},
    {20,@"casting.includeAudio",@"Include computer audio",@"cast casting audio sound tv speaker airplay chromecast"},
    {20,@"casting.quality",@"Picture quality when casting",@"stream quality video cast casting 1080p 720p 60fps 30fps vaapi encoder"},
    {20,@"casting.scan",@"Search for TVs",@"scan for tvs cast casting discover find google tv sony airplay 2 apple tv miracast"},
    {20,@"casting.addAddress",@"Add TV by address",@"cast casting ip address host chromecast airplay miracast manual"},
    {1,@"sink.device",@"Output device",@"audio speakers headphones"},
    {1,@"sink.volume",@"Volume",@"output level"},
    {1,@"sink.mute",@"Mute sound",@"speakers output"},
    {1,@"sink.test",@"Test speakers",@"test sound output speakers left right surround jingle audio"},
    {1,@"source.device",@"Input device",@"microphone mic"},
    {1,@"source.volume",@"Input gain",@"input level gain boost microphone mic volume"},
    {1,@"source.mute",@"Mute microphone",@"mic input"},
    {1,@"source.test",@"Test microphone",@"test microphone mic signal meter level"},
    {1,@"source.autoLevel",@"Adjust microphone for me",@"auto-level auto level calibrate microphone mic gain boost"},
    {1,@"webcam.device",@"Webcam",@"camera video"},
    {3,@"display.select",@"Display arrangement",@"monitor screen arrange"},
    {3,@"display.mode",@"Resolution",@"picture sharp"},
    {3,@"display.rate",@"Refresh rate",@"refresh rate hz smooth"},
    {3,@"display.scale",@"Scale",@"scaling zoom"},
    {3,@"display.transform",@"Orientation",@"rotation rotate portrait landscape"},
    {3,@"autoDisplayBrightness",@"Automatic brightness",@"adaptive display brightness ambient light sensor dim screen"},
    {3,@"autorotate.enabled",@"Automatic screen rotation",@"auto rotate portrait landscape sensor tablet convertible orientation"},
    {10,@"input.layout",@"Primary layout",@"keyboard"},
    {10,@"input.second",@"Second layout",@"keyboard switch"},
    {10,@"input.compose",@"Compose key",@"keyboard"},
    {10,@"input.menus",@"Menu shortcuts",@"keyboard global menu bar panel status controls actions commands Super+M Super+/"},
    {10,@"input.shortcuts",@"Keyboard Shortcuts",@"customize change keys record shortcuts summon lumen console terminal dock"},
    {10,@"input.summonHeight",@"Lumen height",@"console terminal"},
    {10,@"input.repeatRate",@"Repeat rate",@"keyboard typing"},
    {10,@"input.repeatDelay",@"Repeat delay",@"keyboard typing"},
    {10,@"input.mouse.speed",@"Mouse speed",@"pointer",1},
    {10,@"input.mouse.accelProfile",@"Mouse acceleration",@"pointer",1},
    {10,@"input.mouse.leftHanded",@"Mouse primary button",@"left right handed",1},
    {10,@"input.mouse.naturalScroll",@"Mouse scroll direction",@"natural traditional",1},
    {10,@"input.pad.speed",@"Touchpad speed",@"trackpad pointer",2},
    {10,@"input.pad.leftHanded",@"Touchpad primary button",@"left right handed",2},
    {10,@"input.pad.naturalScroll",@"Touchpad scroll direction",@"natural traditional",2},
    {10,@"input.pad.swipeUp",@"Swipe up with three fingers",@"touchpad gestures overview all apps",2},
    {10,@"input.pad.swipeDown",@"Swipe down with three fingers",@"touchpad gestures show desktop",2},
    {10,@"input.pad.spreadDesktop",@"Spread to show desktop",@"touchpad gestures thumb and three fingers four fingers",2},
    {10,@"input.pad.pinchApps",@"Pinch for All Apps",@"touchpad gestures thumb and three fingers four fingers restore windows",2},
    {10,@"input.pad.workspaces",@"Swipe to switch workspaces",@"touchpad gestures four fingers",2},
    {10,@"input.pad.navigation",@"Swipe to go Back and Forward",@"touchpad trackpad gesture two fingers navigation history",2},
    {10,@"input.pad.scrollMethod",@"Touchpad scroll method",@"two fingers edge",2},
    {10,@"input.pad.clickMethod",@"Secondary click",@"touchpad corner two fingers",2},
    {10,@"input.pad.tap",@"Tap to click",@"trackpad touchpad",2},
    {10,@"input.pad.disableWhileTyping",@"Ignore touchpad while typing",@"disable while typing palm",2},
    {10,@"input.pad.sendEventsMode",@"Ignore touchpad when a mouse is connected",@"disable with mouse",2},
    {10,@"input.stick.speed",@"Pointing stick speed",@"trackpoint pointer",3},
    {10,@"input.stick.accelProfile",@"Stick acceleration",@"trackpoint pointing pointer",3},
    {10,@"dictation.enabled",@"Voice dictation",@"dictation voice speech whisper microphone rambler typing",4},
    {10,@"dictation.cleanSpeech",@"Clean up speech",@"dictation voice speech rambler filler stutter self correction prose punctuation",4},
    {10,@"dictation.engine",@"Speech engine",@"dictation voice speech whisper vulkan faster-whisper offline model",4},
    {10,@"osk.activation",@"On-screen keyboard",@"virtual keyboard touch keyboard tablet convertible swipe glide show hide automatically",0},
    {10,@"osk.panelButton",@"Keyboard button in top panel",@"on-screen keyboard toolbar panel touch",0},
    {10,@"osk.swipe",@"Glide typing",@"swipe typing on-screen keyboard gesture",0},
    {10,@"osk.predictions",@"Word suggestions",@"autocorrect prediction on-screen keyboard",0},
    {10,@"osk.adaptLayout",@"Adapt keyboard to input field",@"on-screen keyboard layout number email",0},
    {10,@"osk.autoCaps",@"Capitalize sentences automatically",@"on-screen keyboard capitalization",0},
    {10,@"osk.doubleSpace",@"Double-space inserts a period",@"on-screen keyboard punctuation",0},
    {10,@"osk.modifierRow",@"Extra keys",@"linux modifier row super ctrl alt esc arrows terminal on-screen keyboard",0},
    {10,@"input.touch.enabled",@"Touchscreen",@"touch screen enable disable tablet convertible finger",5},
    {10,@"osk.backBoth",@"Go Back from either screen edge",@"tablet touch swipe gestures navigation forward",5},
    {10,@"input.touch.output",@"Touch display",@"touchscreen monitor mapping calibration rotate",5},
    {10,@"input.touch.longPress",@"Press and hold for secondary click",@"touchscreen context menu right click long press drag drop scroll",5},
    {10,@"input.stylus.output",@"Stylus & pen display",@"stylus pen digitizer tablet monitor mapping battery charge level power usi wacom aes precision pen pencil",6},
    {10,@"input.stylus.pressure",@"Pen tip feel",@"stylus pen pressure sensitivity soft firm tip ink drawing notes",6},
    {10,@"input.stylus.palmRejection",@"Ignore touch while using pen",@"palm rejection hand resting touch stylus pen digitizer",6},
    {10,@"stylus.trial",@"Try your pen",@"stylus pen test area try out scribble write draw signature ink pressure feel barrel buttons check",6},
    {10,@"input.stylus.button1",@"Stylus barrel buttons",@"stylus pen side barrel button erase right secondary middle click disable",6},
    {18,@"printers.default",@"Default printer",@"printing choose"},
    {18,@"printers.list",@"Manage printers",@"printing pause resume remove test page ink toner paper supplies status"},
    {18,@"printers.queue",@"Print queue",@"printing jobs documents cancel waiting"},
    {18,@"printers.search",@"Search for printers",@"printing add find nearby network usb airprint ipp discover"},
    {18,@"printers.address",@"Add printer by address",@"printing ip host name ipp uri network"},
    {19,@"demo.history",@"Notification history",@"demo mode alerts messages recording"},
    {19,@"demo.banners",@"Incoming notification banners",@"demo mode alerts previews recording"},
    {19,@"demo.dashboards",@"Lumen dashboards",@"demo mode system details recording"},
    {19,@"demo.titles",@"Window titles",@"demo mode document names recording"},
    {19,@"demo.assistant",@"Assistant conversations",@"demo mode chats drafts recording"},
    {19,@"demo.widgets",@"Personal widgets",@"demo mode desktop cards recording"},
    {19,@"recent.enabled",@"Remember recently used files",@"recent files history recording disable"},
    {19,@"recent.days",@"Keep history for",@"recent files history retention days forever"},
    {19,@"recent.add",@"Add Excluded Folder…",@"recent files history private folders exclusion ignore"},
    {19,@"recent.clear",@"Clear Recent Files…",@"recent files history erase forget delete"},
    {19,@"crashReports.enabled",@"Automatic crash reports",@"crash reports diagnostics telemetry errors sentry bug stack trace performance tracing"},
    {19,@"crashReports.review",@"Review What Is Sent…",@"crash reports diagnostics telemetry preview example inspect sentry"},
    {19,@"usagePulse.enabled",@"Weekly usage summary",@"weekly usage summary diagnostics telemetry app counts display settings privacy"},
    {19,@"usagePulse.review",@"Review Weekly Summary…",@"weekly usage summary diagnostics telemetry what weekly summaries include preview inspect"},
    {4,@"mode.1",@"Dark mode",@"light automatic appearance"},
    {4,@"light",@"Light and dark start times",@"automatic schedule sunrise sunset night 24-hour"},
    {4,@"custom",@"Accent color",@"custom hex colour wheel picker eyedropper sample"},
    {4,@"tint",@"Tint window surfaces",@"tinted accent"},
    {4,@"motion",@"Reduce motion",@"reduced animation animations accessibility movement"},
    {5,@"family",@"Font family",@"typeface typography"},
    {5,@"fontSize",@"Text size",@"font larger smaller bigger system desktop"},
    {4,@"terminalColors",@"Terminal colors",@"folio palette light dark classic follow"},
    {5,@"terminalFont",@"Terminal font",@"monospace nerd"},
    {5,@"terminalSize",@"Terminal size",@"font text"},
    {4,@"folio.create",@"Folio",@"theme pack themes install share customize create from picture studio palette transitions reveal"},
    {4,@"browse",@"Wallpaper",@"desktop picture pictures backgrounds gallery browse dusk dawn aurora dunes fjord canopy prism obsidian"},
    {7,@"widgets.enabled",@"Show widgets on desktop",@"desktop widgets"},
    {7,@"widgets.browse",@"Browse Widgets…",@"gallery add desktop widgets"},
    {7,@"widgets.create",@"Create My Widget…",@"make desktop widgets"},
    {7,@"size",@"Dock icons",@"size small medium large"},
    {7,@"position",@"Dock position",@"left right side bottom vertical horizontal edge move"},
    {7,@"tabletDock",@"Tablet Dock",@"tablet folded swipe handle always visible same as desktop"},
    {7,@"dodge",@"Dock visibility",@"dodge windows always visible hide auto-hide autohide"},
    {21,@"clock.format",@"Clock format",@"time format clock 12-hour 24-hour 12h 24h hour am/pm am pm military locale"},
    {21,@"timeZone.change",@"Time zone",@"timezone time zone clock date travel moving daylight saving region town city"},
    {21,@"formats.change",@"Formats",@"formats region country date time number decimal week monday sunday paper a4 letter units celsius fahrenheit locale"},
    {21,@"place.name",@"My place",@"location town city where i am home region weather widgets local"},
    {2,@"startup",@"When I log in",@"startup login open restore previous session reopen windows crash recovery empty desktop"},
    {2,@"session.terminalWarning",@"Show running Terminal commands when leaving",@"terminal running commands processes restart shutdown reboot log out leave warning confirmation"},
    {8,@"Terminal",@"Terminal",@"console shell emulator alacritty xterm btop"},
    {8,@"Web links",@"Web links",@"browser http https html"},
    {8,@"Email",@"Email",@"mail mailto"},
    {8,@"Folders",@"Folders",@"files directory file manager"},
    {8,@"Plain text",@"Plain text",@"editor txt"},
    {8,@"Markdown",@"Markdown",@"md notes editor"},
    {8,@"PDF",@"PDF",@"documents preview"},
    {8,@"Images",@"Images",@"jpeg jpg png webp tiff gif photos preview"},
    {8,@"Audio",@"Audio",@"music listen mp3 flac wav"},
    {8,@"Video & streams",@"Video & streams",@"mp4 mkv webm iptv m3u hls watch video"},
    {8,@"Feeds",@"Feeds",@"rss atom opml reader news"},
    {8,@"Calendar",@"Calendar",@"events ics"},
    {8,@"Contacts",@"Contacts",@"address book vcard vcf"},
    {8,@"Font files",@"Font files",@"ttf otf typefaces"},
    {8,@"Archives",@"Archives",@"zip tar gz 7z xz"},
    {8,@"Packages",@"Packages",@"deb store software"},
    {8,@"defaults.filter",@"File Types",@"mime extension protocol scheme open with"},
    {6,@"deviceBatteries",@"Device Batteries",@"battery mouse keyboard trackpad stylus pen headphones charge"},
    {6,@"powerProfile",@"Power mode",@"tlp performance balanced power saver profile energy"},
    {6,@"stayAwake",@"Stay awake",@"keep awake unlocked caffeine prevent sleep presentation agent"},
    {6,@"agentKeepAwake",@"Keep awake while AI agents work",@"assistant jobs mcp claude codex copilot t3 live activity background"},
    {6,@"sshKeepAwake",@"Keep awake for remote sign-ins",@"remote ssh ac power terminal server plugged in"},
    {6,@"chargeLimit",@"Limit battery charge to 80%",@"battery health lifespan threshold 80 optimize charging"},
    {6,@"batterySaver",@"Battery Saver",@"low power mode energy dim"},
    {6,@"autoSaverLevel",@"Battery Saver turns on",@"automatic battery saver low dim power saving 15 20 30"},
    {6,@"criticalAction",@"At 5% battery",@"critical suspend hybrid sleep hibernate 5 empty"},
    {6,@"hibernateAfter",@"Hibernate after",@"suspend then hibernate sleep disk lid battery drain power off"},
    {6,@"brightness",@"Brightness",@"backlight"},
    {6,@"autoKeyboardBrightness",@"Automatic keyboard backlight",@"adaptive keyboard brightness ambient light sensor dim keys"},
    {6,@"kbdBrightness",@"Keyboard backlight",@"keys illumination led brightness"},
    {6,@"displayOff",@"Turn display off after",@"screen blank dpms monitor power save"},
    {6,@"sleepDelay",@"Suspend after",@"put computer to sleep after automatic idle battery plugged in"},
    {6,@"lidAction",@"When laptop lid closes",@"suspend sleep clamshell docked cover external monitor"},
    {2,@"idle",@"Lock after",@"idle timeout delay automatic never manual"},
    {17,@"ambient.enabled",@"On-Device Assistance",@"ambient semantic recall natural language launcher organization classification indexing pause resume",3},
    {17,@"ambient.sources",@"Recall Sources",@"recall sources turn all on off documents pdfs recorder transcripts reader articles calendar contacts mail shared notes",3},
    {17,@"ambient.notifications",@"Summarize visible notifications",@"notification summaries digest super n notifications",3},
    {17,@"launcher.webSuggestions",@"Web search suggestions in All Apps",@"launcher super web search autocomplete google duckduckgo browser suggestions online",3},
    {17,@"ambient.clear",@"Clear Recall Index…",@"delete local search data",3},
    {17,@"actions.open.apps",@"App Handoffs & Lookups",@"selection services super slash new event calendar compose mail find contact dictionary look up add save notes editor",3},
    {17,@"actions.open.format",@"Text Formatting",@"selection services super slash format title case uppercase lowercase bullet numbered list markdown table join wrapped sort lines trim trailing whitespace",3},
    {17,@"actions.open.localAI",@"On-Device Writing & Transcripts",@"selection services super slash suggest writing improvements summarize meeting transcripts local model",3},
    {17,@"actions.open.aiTransforms",@"AI Writing Transforms",@"selection services super slash online proofread grammar tighten clarify formal summarize translate extract table draft caret",3},
    {17,@"actions.open.assistant",@"Ask Assistant Handoffs",@"selection services super slash ask assistant about selection explain error",3},
    {17,@"assistant.models",@"Local Models",@"on device download offline local qwen gemma smolvlm pictures vision ai inference llama gguf unload gpu npu openvino ryzen xdna fastflowlm qualcomm snapdragon hexagon adreno opencl",2},
    {17,@"assistant.huggingface",@"Browse Hugging Face",@"hugging face huggingface hf search find browse custom import gguf model",2},
    {17,@"localPerformance",@"Local Model Performance",@"on device model automatic best performance balanced battery gpu calibration processor",2},
    {17,@"assistant.defaultModel",@"Default Local Model",@"on device model offline writing tools console",2},
    {17,@"assistant.services",@"Other Model Services",@"ollama snap gemma qwen local services connect",4},
    {17,@"assistant.defaultProvider",@"Default Assistant",@"assistant ai agent claude codex antigravity grok copilot github copilot acp subscription model effort"},
    {17,@"assistant.open",@"Open Assistant",@"assistant super a chat threads"},
    {17,@"mcp.enabled",@"Work with open apps & windows",@"mcp lumen-mcp desktop tools server assistant access",1},
    {17,@"mcp.tierRead",@"Read open windows, notes & screen text",@"mcp read inspect ocr windows files calendar mail contacts",1},
    {17,@"mcp.tierDraft",@"Create drafts & arrange windows",@"mcp draft tile arrange workspaces notifications",1},
    {17,@"mcp.tierWrite",@"Save items, change settings & move to Trash",@"mcp write approval trash settings ask never allow",1},
    {17,@"assistant.defaultFolderMode",@"New conversations can access",@"assistant folder scratch home workspace sandbox",1},
    {17,@"mcp.allowExternalCLIs",@"External Terminal & IDE Agents (MCP)",@"external cli terminal ide mcp config copy",4},
    {17,@"assistant.externalMcp",@"External Tool Servers (MCP)",@"external tool mcp servers stdio json import clipboard github sqlite workspace tools",4},
    {17,@"assistant.fullAccessDefault",@"New conversations start in",@"yolo full access unsupervised safe mode danger skip permissions ask",1},
    {17,@"usage.check",@"Usage",@"assistant agent plan limits quota allowance remaining left used up reset session week month requests subscription extra billing check again claude codex antigravity copilot grok",ActionsUsageTab},
    {17,@"usage.reset",@"Use Early Reset…",@"assistant agent limit usage reset now sooner credit codex",ActionsUsageTab},
    {13,@"clipboard",@"Clipboard History",@"copy paste remember text super v"},
    {13,@"clipboard.images",@"Remember Images",@"screenshot photo picture png jpeg"},
    {13,@"clipboard.panel",@"Show in top panel",@"indicator icon status bar tray"},
    {13,@"clipboard.persist",@"Keep history across logins",@"persist save disk reboot logout crash restart history"},
    {13,@"clipboard.lock",@"Clear when screen locks",@"lock sleep lid erase privacy"},
    {12,@"chime",@"Play a chime",@"sound alerts reminders"},
    {12,@"delivery",@"App delivery",@"panel history only quiet off"},
    {12,@"topic:promotions",@"Promotions",@"notification organizer quiet topics offers"},
    {12,@"topic:news",@"News",@"quiet topics headlines"},
    {12,@"topic:social",@"Social",@"quiet topics"},
    {12,@"topic:suggested",@"Suggested",@"quiet topics recommendations"},
    {9,@"accounts.consent",@"Add Google or DAV",@"drive cloud calendar contacts webdav caldav carddav"},
    {9,@"accounts.mail",@"Add Mail Account",@"email imap pop smtp incoming outgoing"},
    {11,@"user.photo",@"Choose picture",@"avatar profile photo"},
    {11,@"user.camera",@"Take a photo",@"avatar profile picture camera webcam"},
    {11,@"name",@"Full name",@"profile"},
    {11,@"email",@"Email address",@"profile"},
    {11,@"user.password",@"Change password",@"local login sign in unlock security passphrase"},
    {14,@"about.copy",@"Copy System Info",@"about specs hardware cpu gpu ram memory storage bios uefi efi firmware model motherboard kernel os"},
    {14,@"about.refresh",@"Refresh System Info",@"about uptime storage hardware"},
    {14,@"about.serial",@"Serial Number",@"serial dmi hardware identifier"},
    {14,@"computerName.change",@"Computer name",@"hostname host name rename device network identity"},
    {14,@"about.report",@"Hardware Report",@"send share report compatibility recognized parts help improve lumenstep project"},
    {14,@"about.problem",@"Report a Problem…",@"bug report feedback issue broken help lumenstep problem"},
    {22,@"backups.enabled",@"Keep file history on this computer",@"backup history time machine snapshots earlier versions hourly daily milestone"},
    {22,@"backups.drive",@"Backup drive",@"backup external removable drive encrypted password off computer forget"},
    {22,@"backups.excluded",@"Excluded folders",@"backup exclude ignore caches trash models virtual machines"},
    {22,@"backups.freeSpace",@"Free up space",@"backup history reclaimable thin storage clean snapshots"},
    {22,@"backups.openRestore",@"Restore system copy",@"restore lumenstep rollback system update recovery"},
    {22,@"backups.health",@"Drive health",@"backup drive integrity check health verified errors"}
};

enum { PageCount=sizeof(settingsPages)/sizeof(*settingsPages), MatchCount=sizeof(destinations)/sizeof(*destinations) };
typedef struct {
    const SettingsPage *item;
    const Destination *destination;
    NSRect rect;
    BOOL divider;
} SidebarRow;
// Small outline symbols share the sidebar label color in both appearances.
// Callers pass palette-resolved RGB values, so paint directly without re-mapping.
static void drawCategoryFill(NSRect r, NSColor *ink, CGFloat radius) {
    if (NSIsEmptyRect(r)) return;
    [ink setFill];
    if (radius <= 0) NSRectFill(r);
    else [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] fill];
}

static void drawCategoryLine(CGFloat x, CGFloat y, CGFloat x2, CGFloat y2, NSColor *ink, CGFloat width) {
    NSBezierPath *line=[NSBezierPath bezierPath];
    [line moveToPoint:NSMakePoint(x,y)];
    [line lineToPoint:NSMakePoint(x2,y2)];
    [line setLineWidth:width];
    [line setLineCapStyle:NSRoundLineCapStyle];
    [ink setStroke];
    [line stroke];
}

static void drawCategory(int page, CGFloat x, CGFloat y, int color) {
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *offset=[NSAffineTransform transform];
    [offset translateXBy:x yBy:y]; [offset concat];
    NSColor *ink=LMRawColor((unsigned int)color);
    [ink setStroke];
    NSBezierPath *path=[NSBezierPath bezierPath];
    [path setLineWidth:1.6]; [path setLineCapStyle:NSRoundLineCapStyle];
    switch (page) {
        case 0:
            for (int r=4;r<=12;r+=4) {
                [path appendBezierPathWithArcWithCenter:NSMakePoint(10,16) radius:r startAngle:228 endAngle:312];
                [path stroke]; [path removeAllPoints];
            }
            drawCategoryFill(NSMakeRect(8.5,14.5,3,3),ink,1.5);
            break;
        case 1: {
            NSPoint points[]={{2,7},{6,7},{11,3},{11,17},{6,13},{2,13}};
            [path appendBezierPathWithPoints:points count:6]; [path closePath];
            [path moveToPoint:NSMakePoint(15,6)];
            [path curveToPoint:NSMakePoint(15,14) controlPoint1:NSMakePoint(18,8) controlPoint2:NSMakePoint(18,12)];
            break;
        }
        case 2:
            [path appendBezierPathWithRoundedRect:NSMakeRect(3,8,14,10) xRadius:2 yRadius:2];
            [path moveToPoint:NSMakePoint(6,8)];
            [path curveToPoint:NSMakePoint(14,8) controlPoint1:NSMakePoint(6,0) controlPoint2:NSMakePoint(14,0)];
            drawCategoryLine(10,12,10,14,ink,1.6); break;
        case 3:
            [path appendBezierPathWithRoundedRect:NSMakeRect(1,3,18,12) xRadius:2 yRadius:2];
            drawCategoryLine(10,15,10,18,ink,1.6); drawCategoryLine(6,18,14,18,ink,1.6); break;
        case 4:
            [path appendBezierPathWithOvalInRect:NSMakeRect(2,2,16,16)];
            [NSGraphicsContext saveGraphicsState]; [path addClip];
            drawCategoryFill(NSMakeRect(2,2,8,16),ink,0); [NSGraphicsContext restoreGraphicsState]; break;
        case 5: {
            NSDictionary *attrs=[NSDictionary dictionaryWithObjectsAndKeys:
                LMFont(15,YES), NSFontAttributeName,
                ink, NSForegroundColorAttributeName, nil];
            [LMFit(@"Aa",21,attrs) drawInRect:NSMakeRect(0,1,21,21) withAttributes:attrs];
            break;
        }
        case 6:
            [path appendBezierPathWithRoundedRect:NSMakeRect(1,5,16,10) xRadius:2 yRadius:2];
            drawCategoryLine(19,9,19,11,ink,1.6); drawCategoryFill(NSMakeRect(4,8,8,4),ink,1); break;
        case 7:
            [path appendBezierPathWithRoundedRect:NSMakeRect(1,3,18,14) xRadius:2 yRadius:2];
            drawCategoryLine(5,13,15,13,ink,2.5); break;
        case 8:
            for (int i=0;i<4;i++) [path appendBezierPathWithRoundedRect:NSMakeRect(2+9*(i%2),2+9*(i/2),7,7) xRadius:2 yRadius:2];
            break;
        case 13:
            [path appendBezierPathWithRoundedRect:NSMakeRect(3,3,14,16) xRadius:2 yRadius:2];
            drawCategoryFill(NSMakeRect(6,1,8,5),ink,2);
            drawCategoryLine(6,10,14,10,ink,1.6); drawCategoryLine(6,14,11,14,ink,1.6); break;
        case 12:
            [path moveToPoint:NSMakePoint(3,14)];
            [path curveToPoint:NSMakePoint(10,3) controlPoint1:NSMakePoint(6,11) controlPoint2:NSMakePoint(2,3)];
            [path curveToPoint:NSMakePoint(17,14) controlPoint1:NSMakePoint(18,3) controlPoint2:NSMakePoint(14,11)];
            [path closePath]; drawCategoryLine(9,17,11,17,ink,2); break;
        case 11:
            [path appendBezierPathWithOvalInRect:NSMakeRect(6,2,8,8)];
            [path moveToPoint:NSMakePoint(2,18)];
            [path curveToPoint:NSMakePoint(18,18) controlPoint1:NSMakePoint(3,10) controlPoint2:NSMakePoint(17,10)];
            break;
        case 9:
            // Connected accounts globe with meridian and equator lines.
            [path appendBezierPathWithOvalInRect:NSMakeRect(2.2,2.2,15.6,15.6)];
            [path appendBezierPathWithOvalInRect:NSMakeRect(6.2,2.2,7.6,15.6)];
            drawCategoryLine(2.6,10.0,17.4,10.0,ink,1.4);
            break;
        case 10:
            [path appendBezierPathWithRoundedRect:NSMakeRect(1,4,18,12) xRadius:2 yRadius:2];
            for (int i=4;i<18;i+=4) drawCategoryLine(i,8,i,8.5,ink,1.6);
            drawCategoryLine(6,12,14,12,ink,1.6); break;
        case 14:
            [path appendBezierPathWithOvalInRect:NSMakeRect(2,2,16,16)];
            drawCategoryFill(NSMakeRect(9,5.5,2,2),ink,1);
            drawCategoryLine(10,10,10,14.5,ink,1.8); break;
        case 15:
            [path setLineJoinStyle:NSRoundLineJoinStyle];
            [path moveToPoint:NSMakePoint(4.5,6.2)];
            [path lineToPoint:NSMakePoint(15.5,13.8)];
            [path lineToPoint:NSMakePoint(10.0,18.0)];
            [path lineToPoint:NSMakePoint(10.0,2.0)];
            [path lineToPoint:NSMakePoint(15.5,6.2)];
            [path lineToPoint:NSMakePoint(4.5,13.8)];
            break;
        case 16:
            // Overlapping laptop and phone glyph representing cross-device continuity.
            [path appendBezierPathWithRoundedRect:NSMakeRect(1.5,3.5,11.5,9.0) xRadius:1.6 yRadius:1.6];
            drawCategoryLine(0.8,14.5,11.0,14.5,ink,1.6);
            [path appendBezierPathWithRoundedRect:NSMakeRect(11.5,7.0,7.0,11.0) xRadius:1.4 yRadius:1.4];
            drawCategoryLine(14.0,16.0,16.0,16.0,ink,1.5);
            break;
        case 17: {
            // Actions & On-Device AI: command frame with 4-point Lumen intelligence star.
            [path appendBezierPathWithRoundedRect:NSMakeRect(2.0,3.0,16.0,14.0) xRadius:2.4 yRadius:2.4];
            [path stroke]; [path removeAllPoints];
            [path setLineJoinStyle:NSRoundLineJoinStyle];
            [path moveToPoint:NSMakePoint(10.0,5.2)];
            [path curveToPoint:NSMakePoint(14.8,10.0) controlPoint1:NSMakePoint(10.4,8.6) controlPoint2:NSMakePoint(11.4,9.6)];
            [path curveToPoint:NSMakePoint(10.0,14.8) controlPoint1:NSMakePoint(11.4,10.4) controlPoint2:NSMakePoint(10.4,11.4)];
            [path curveToPoint:NSMakePoint(5.2,10.0) controlPoint1:NSMakePoint(9.6,11.4) controlPoint2:NSMakePoint(8.6,10.4)];
            [path curveToPoint:NSMakePoint(10.0,5.2) controlPoint1:NSMakePoint(8.6,9.6) controlPoint2:NSMakePoint(9.6,8.6)];
            [path closePath];
            break;
        }
        case 18:
            // Paper feeding through a printer body, with a printed sheet in front.
            [path setLineJoinStyle:NSRoundLineJoinStyle];
            [path moveToPoint:NSMakePoint(5.5,7)]; [path lineToPoint:NSMakePoint(5.5,2.5)];
            [path lineToPoint:NSMakePoint(14.5,2.5)]; [path lineToPoint:NSMakePoint(14.5,7)];
            [path moveToPoint:NSMakePoint(5.5,14.5)]; [path lineToPoint:NSMakePoint(4,14.5)];
            [path curveToPoint:NSMakePoint(2,12.5) controlPoint1:NSMakePoint(2.9,14.5) controlPoint2:NSMakePoint(2,13.6)];
            [path lineToPoint:NSMakePoint(2,9)];
            [path curveToPoint:NSMakePoint(4,7) controlPoint1:NSMakePoint(2,7.9) controlPoint2:NSMakePoint(2.9,7)];
            [path lineToPoint:NSMakePoint(16,7)];
            [path curveToPoint:NSMakePoint(18,9) controlPoint1:NSMakePoint(17.1,7) controlPoint2:NSMakePoint(18,7.9)];
            [path lineToPoint:NSMakePoint(18,12.5)];
            [path curveToPoint:NSMakePoint(16,14.5) controlPoint1:NSMakePoint(18,13.6) controlPoint2:NSMakePoint(17.1,14.5)];
            [path lineToPoint:NSMakePoint(14.5,14.5)];
            [path appendBezierPathWithRect:NSMakeRect(5.5,11.5,9,6)];
            break;
        case 19:
            [path setLineJoinStyle:NSRoundLineJoinStyle];
            [path moveToPoint:NSMakePoint(10,2)];
            [path lineToPoint:NSMakePoint(17,5)];
            [path curveToPoint:NSMakePoint(10,18) controlPoint1:NSMakePoint(17,12) controlPoint2:NSMakePoint(15,15)];
            [path curveToPoint:NSMakePoint(3,5) controlPoint1:NSMakePoint(5,15) controlPoint2:NSMakePoint(3,12)];
            [path closePath];
            break;
        case 21:
            [path appendBezierPathWithOvalInRect:NSMakeRect(2,2,16,16)];
            [path moveToPoint:NSMakePoint(10,5)];
            [path lineToPoint:NSMakePoint(10,10)];
            [path lineToPoint:NSMakePoint(14,12)];
            break;
        case 20:
            [path setLineJoinStyle:NSRoundLineJoinStyle];
            [path moveToPoint:NSMakePoint(2.5,6.0)]; [path lineToPoint:NSMakePoint(2.5,5.0)];
            [path curveToPoint:NSMakePoint(4.0,3.5) controlPoint1:NSMakePoint(2.5,4.17) controlPoint2:NSMakePoint(3.17,3.5)];
            [path lineToPoint:NSMakePoint(16.0,3.5)];
            [path curveToPoint:NSMakePoint(17.5,5.0) controlPoint1:NSMakePoint(16.83,3.5) controlPoint2:NSMakePoint(17.5,4.17)];
            [path lineToPoint:NSMakePoint(17.5,14.5)];
            [path curveToPoint:NSMakePoint(16.0,16.0) controlPoint1:NSMakePoint(17.5,15.33) controlPoint2:NSMakePoint(16.83,16.0)];
            [path lineToPoint:NSMakePoint(13.0,16.0)];
            [path moveToPoint:NSMakePoint(3.0,7.9)];
            [path appendBezierPathWithArcWithCenter:NSMakePoint(3.0,15.5) radius:7.6 startAngle:270 endAngle:360 clockwise:NO];
            [path moveToPoint:NSMakePoint(3.0,11.3)];
            [path appendBezierPathWithArcWithCenter:NSMakePoint(3.0,15.5) radius:4.2 startAngle:270 endAngle:360 clockwise:NO];
            [path appendBezierPathWithOvalInRect:NSMakeRect(2.5,14.5,1.4,1.4)];
            break;
        case 22:
            // Clock with counter-clockwise return arrow for File History & Backups.
            [path appendBezierPathWithArcWithCenter:NSMakePoint(10,10) radius:7 startAngle:210 endAngle:145 clockwise:NO];
            [path moveToPoint:NSMakePoint(2.6,6.3)];
            [path lineToPoint:NSMakePoint(3.2,9.7)];
            [path lineToPoint:NSMakePoint(6.4,8.6)];
            [path moveToPoint:NSMakePoint(10,6.2)];
            [path lineToPoint:NSMakePoint(10,10.2)];
            [path lineToPoint:NSMakePoint(13,12)];
            break;
        case FirewallPage:
            LMDrawIcon(LMIconLock,NSMakeRect(0,0,20,20),ink,NO);
            break;
    }
    [path stroke]; [NSGraphicsContext restoreGraphicsState];
}

@class SettingsView;
@interface SettingsList : LMRowList {
@public
    NSInteger hoveredRow, pressedRow;
    LMControlMotion rowMotion;
    NSTrackingRectTag tracking;
}
- (void)releaseRowPress;
- (void)drawRowBackground:(NSUInteger)i inRect:(NSRect)r selected:(BOOL)isSelected;
- (CGFloat)iconScaleForRow:(NSUInteger)i;
@end
@interface SettingsOption : NSButton {
@public
    NSString *swatch;
    int mode;
    LMControlMotion motion;
    NSTrackingRectTag tracking;
    BOOL hovered, pressed;
}
@end
@implementation SettingsOption
- (BOOL)isFlipped { return YES; }
- (void)dealloc {
    if (tracking) { [self removeTrackingRect:tracking]; tracking=0; }
    [super dealloc];
}
- (void)viewWillMoveToWindow:(NSWindow *)win {
    if (tracking) { [self removeTrackingRect:tracking]; tracking=0; }
    hovered=NO;
    [super viewWillMoveToWindow:win];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    if (tracking) [self removeTrackingRect:tracking];
    NSPoint winPt=[[self window] mouseLocationOutsideOfEventStream];
    NSPoint p=[self convertPoint:winPt fromView:nil];
    BOOL inside=[self window] && !LMWindowHasActiveSheet([self window]) &&
        LMViewAcceptsPointerAtWindowPoint(self,winPt) && NSPointInRect(p,[self bounds]);
    tracking=[self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:inside];
}
- (void)mouseEntered:(NSEvent *)event {
    if (LMWindowHasActiveSheet([self window]) || !LMViewAcceptsPointerAtWindowPoint(self,[event locationInWindow])) return;
    hovered=YES; [self setNeedsDisplay:YES];
}
- (void)mouseExited:(NSEvent *)event { hovered=NO; [self setNeedsDisplay:YES]; }
- (void)mouseDown:(NSEvent *)event {
    if (![self isEnabled]) return;
    [[self window] makeFirstResponder:self];
    pressed=YES; hovered=YES;
    [self setNeedsDisplay:YES];
    BOOL inside=YES;
    while (YES) {
        event=[[self window] nextEventMatchingMask:NSLeftMouseDraggedMask|NSLeftMouseUpMask|NSMouseExitedMask|NSMouseEnteredMask
            untilDate:[NSDate distantFuture] inMode:NSEventTrackingRunLoopMode dequeue:YES];
        if (!event) { inside=NO; break; }
        NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
        inside=NSPointInRect(p,[self bounds]);
        if (pressed!=inside) { pressed=inside; hovered=inside; [self setNeedsDisplay:YES]; }
        if ([event type]==NSLeftMouseUp) break;
    }
    pressed=NO;
    [self setNeedsDisplay:YES];
    if (inside) [self sendAction:[self action] to:[self target]];
}
- (void)performClick:(id)sender {
    if ([self isEnabled]) LMControlActivate(&motion, self);
    [super performClick:sender];
}
- (BOOL)accessibilityPerformPress {
    if (![self isEnabled]) return NO;
    LMControlActivate(&motion, self);
    [self sendAction:[self action] to:[self target]];
    return YES;
}
- (NSString *)accessibilityLabel {
    return [NSString stringWithFormat:@"%@%@",swatch ? [self toolTip] : [self title],[self state] ? @", selected" : @""];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    LMControlUpdate(&motion,self,[self isEnabled],hovered,pressed,[self state]);
    double press=MAX(0.0,motion.press.value);
    double wash=MIN(LMOpacityPressed,MAX(0.0,motion.wash.value));
    NSRect b=[self bounds];
    BOOL selected=[self state], focus=[[self window] firstResponder]==self;
    CGFloat restR=selected ? LMRadiusControlSelected : LMRadiusControl;
    CGFloat pressR=selected ? LMRadiusControl : LMRadiusControlPressed;
    CGFloat radius=LMInterpolateRadius(restR,pressR,press);
    NSRect box=NSInsetRect(b,2,2);
    NSBezierPath *path=[NSBezierPath bezierPathWithRoundedRect:box xRadius:radius yRadius:radius];
    unsigned int baseHex=selected ? p.accentSoft : p.controlBg;
    [LMRawColor(wash>0.001 ? LMMixHex(baseHex,p.ink,wash) : baseHex) setFill]; [path fill];
    [LMRawColor(selected ? p.accentText : p.border) setStroke];
    [path setLineWidth:selected ? LMStrokeFocus : LMStrokeRule]; [path stroke];
    if (focus) {
        [LMColorInk() setStroke];
        NSBezierPath *ring=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b,5,5) xRadius:MAX(2,radius-2) yRadius:MAX(2,radius-2)];
        [ring setLineWidth:LMStrokeFocus]; [ring stroke];
    }
    if (swatch) {
        CGFloat dotScale=MAX(0.84,1.0-0.09*press);
        CGFloat dot=20.0*dotScale, ringD=24.0*dotScale;
        [LMRawColor(strtol([swatch UTF8String],NULL,16)) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMidX(b)-dot/2,NSMidY(b)-dot/2,dot,dot)] fill];
        if (selected) {
            [LMColorInk() setStroke];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMidX(b)-ringD/2,NSMidY(b)-ringD/2,ringD,ringD)] stroke];
        }
        return;
    }
    NSRect preview=NSInsetRect(b,LMSpace3,LMSpace3);
    preview.size.height=NSHeight(b)-[self font].pointSize-LMSpace7;
    if (press>0.001) {
        CGFloat s=MAX(0.92,1.0-0.03*press);
        CGFloat pw=NSWidth(preview)*s, ph=NSHeight(preview)*s;
        preview=NSMakeRect(NSMidX(preview)-pw/2,NSMidY(preview)-ph/2,pw,ph);
    }
    [NSGraphicsContext saveGraphicsState];
    [[NSBezierPath bezierPathWithRoundedRect:preview xRadius:LMRadiusSelection yRadius:LMRadiusSelection] addClip];
    for (int i=0;i<2;i++) {
        BOOL night=mode==1 || (mode==2 && i);
        CGFloat w=ceil(NSWidth(preview)/2), x=NSMinX(preview)+i*w;
        [LMRawColor(LMMixHex(night ? LMPaletteDarkCanvas : LMPaletteLightCanvas,p.accentFill,.45)) setFill];
        NSRectFill(NSMakeRect(x,NSMinY(preview),w,NSHeight(preview)));
        [LMRawColor(night ? LMPaletteDarkCanvas : LMPaletteLightCanvas) setFill];
        NSRectFill(NSMakeRect(x+(i ? 0 : w*.3),NSMinY(preview)+LMSpace2,w*.7,NSHeight(preview)));
    }
    [NSGraphicsContext restoreGraphicsState];
    NSRect titleArea=NSInsetRect(b,LMSpace3,LMSpace3);
    titleArea.size.height=NSHeight(b)-[self font].pointSize-LMSpace7;
    // Drawn, because the typeface has no check mark.
    CGFloat size=[self font].pointSize, mark=selected ? size+LMSpace1 : 0;
    if (selected) LMDrawIcon(LMIconCheck,NSMakeRect(LMSpace3,NSMaxY(titleArea)+LMSpace1+round(size*.2),size,size),LMRawColor(p.ink),NO);
    LMLabel([self title],LMSpace3+mark,NSMaxY(titleArea)+LMSpace1,NSWidth(titleArea)-mark,size,selected,p.ink);
}
@end

// GNUstep draws a divider beside the vertical scroller even with NSNoBorder.
// The clip view and scroller draw their own contents.
@interface GalleryScrollView : LMScrollView
@end
@implementation GalleryScrollView
- (void)drawRect:(NSRect)dirty {
    [LMColorWindowBg() setFill];
    NSRectFill(dirty);
}
@end

@interface WallpaperGrid : LMRowList {
    SettingsView *owner;
    NSMutableDictionary *tiles;
    int columns, total, generation, cursor, hoveredTile;
    CGFloat tileWidth, rowHeight;
    BOOL waiting;
    NSTrackingRectTag tracking;
}
- (NSRect)tile:(int)i;
- (void)configure:(NSDictionary *)gallery owner:(SettingsView *)view;
- (void)receive:(NSDictionary *)batch;
- (void)requestPreviews;
- (void)fit;
@end

// Numbers match Identify, including gaps for displays that are off. The shell owns the geometry.
// A drag uses one fixed transform and commits a connector and logical origin on release.
@interface DisplayArrangement : NSView {
    SettingsView *owner;
    NSArray *positions, *names;
    int selected, dragging, activeCount;
    NSRect landing;
    NSPoint dragOrigin;
    BOOL editable;
    CGFloat textScale;
}
- (void)configure:(NSDictionary *)screens owner:(SettingsView *)view scale:(CGFloat)scale;
- (NSString *)caption;
- (CGFloat)preferredHeightForWidth:(CGFloat)width;
@end

// Brand-aware hero banner and visual storage gauge for System Settings -> About.
static unsigned int aboutBrandHex(NSDictionary *brand, const LMPalette *p) {
    NSString *brandId=text(brand,@"id");
    NSString *accent=text(brand,@"accent");
    if ([brandId isEqual:@"apple"]) return p->dark ? 0xA1A1A6u : 0x6E6E73u;
    if ([accent length]==6) return (unsigned int)strtol([accent UTF8String],NULL,16);
    return p->accentFill;
}

static CGFloat aboutTextHeight(NSString *s, NSFont *font, CGFloat width) {
    if (![s length] || width<1) return 0;
    return ceil([s boundingRectWithSize:NSMakeSize(width,CGFLOAT_MAX)
        options:NSStringDrawingUsesLineFragmentOrigin
        attributes:[NSDictionary dictionaryWithObject:font forKey:NSFontAttributeName]].size.height);
}

static void aboutDrawWrapped(NSString *s, NSRect rect, NSFont *font, NSColor *color, NSTextAlignment align) {
    if (![s length] || NSWidth(rect)<1 || NSHeight(rect)<1) return;
    NSMutableParagraphStyle *para=[[[NSMutableParagraphStyle alloc] init] autorelease];
    [para setAlignment:align];
    [para setLineBreakMode:NSLineBreakByWordWrapping];
    NSDictionary *attrs=[NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName,
        color, NSForegroundColorAttributeName,
        para, NSParagraphStyleAttributeName, nil];
    [s drawInRect:rect withAttributes:attrs];
}

// Draw a 56x56 logical vector brand emblem scaled cleanly into `rect`.
static void drawBrandEmblem(NSString *brandId, NSString *chassisKind, unsigned int brandHex, const LMPalette *p, NSRect rect) {
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *xf=[NSAffineTransform transform];
    [xf translateXBy:NSMinX(rect) yBy:NSMinY(rect)];
    [xf scaleBy:NSWidth(rect)/56.0];
    [xf concat];

    BOOL isThinkPad=[brandId isEqual:@"lenovo-thinkpad"];
    BOOL isApple=[brandId isEqual:@"apple"];
    unsigned int plateBg=isThinkPad ? (p->dark ? 0x13161Cu : 0x1B1F27u) :
        isApple ? (p->dark ? 0xE6EAF0u : 0x262930u) :
        LMAccentForWhiteText(brandHex);
    unsigned int fgHex=isApple ? (p->dark ? 0x1B1E24u : 0xFFFFFFu) : 0xFFFFFFu;
    NSColor *fg=LMRawColor(fgHex);
    NSBezierPath *plate=[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0,0,56,56) xRadius:13 yRadius:13];
    [LMRawColor(plateBg) setFill];
    [plate fill];
    if (isThinkPad) {
        [[LMRawColor(0xE2231Au) colorWithAlphaComponent:0.55] setStroke];
        [plate setLineWidth:1.25];
        [plate stroke];
    } else if (isApple) {
        [[LMRawColor(p->dark ? 0xFFFFFFu : 0x3D4350u) colorWithAlphaComponent:0.45] setStroke];
        [plate setLineWidth:1.0];
        [plate stroke];
    }

    if (isThinkPad) {
        // Minimalist matte-carbon ThinkPad emblem with textured red TrackPoint dome & lid LED dot.
        NSBezierPath *frame=[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(12,11,32,26) xRadius:6 yRadius:6];
        [[fg colorWithAlphaComponent:0.32] setStroke];
        [frame setLineWidth:1.5];
        [frame stroke];
        // Subtle glowing crimson lid dot in top-right corner.
        [LMRawColor(0xFF3B30u) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(42,8.5,4.2,4.2)] fill];
        // Textured TrackPoint dome.
        NSBezierPath *dome=[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(19,15,18,18)];
        [LMRawColor(0xE2231Au) setFill];
        [dome fill];
        [LMRawColor(0xA6140Eu) setStroke];
        [dome setLineWidth:1.1];
        [dome stroke];
        [[fg colorWithAlphaComponent:0.78] setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(27.0,23.0,2.0,2.0)] fill];
        for (int i=0;i<6;i++) {
            double a=i*M_PI/3.0;
            CGFloat dx=28.0+4.3*cos(a), dy=24.0+4.3*sin(a);
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(dx-0.95,dy-0.95,1.9,1.9)] fill];
        }
        // Signature ThinkPad crimson accent bar below.
        [LMRawColor(0xE2231Au) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(13,43.5,30,3.2) xRadius:1.6 yRadius:1.6] fill];
    } else if ([brandId isEqual:@"lenovo"]) {
        NSMutableParagraphStyle *para=[[[NSMutableParagraphStyle alloc] init] autorelease];
        [para setAlignment:NSCenterTextAlignment];
        NSDictionary *attrs=[NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(12.5,YES), NSFontAttributeName, fg, NSForegroundColorAttributeName, para, NSParagraphStyleAttributeName, nil];
        [@"Lenovo" drawInRect:NSMakeRect(2,19,52,18) withAttributes:attrs];
        [[fg colorWithAlphaComponent:0.55] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(12,38,32,2.2) xRadius:1.1 yRadius:1.1] fill];
    } else if ([brandId isEqual:@"dell"]) {
        // Circular Dell medallion with geometric DELL and iconic tilted E.
        [fg setStroke];
        NSBezierPath *ring=[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(6.5,6.5,43,43)];
        [ring setLineWidth:2.1];
        [ring stroke];
        NSBezierPath *d=[NSBezierPath bezierPath];
        [d setLineWidth:2.2]; [d setLineCapStyle:NSRoundLineCapStyle]; [d setLineJoinStyle:NSRoundLineJoinStyle];
        // D
        [d moveToPoint:NSMakePoint(12.5,22)]; [d lineToPoint:NSMakePoint(12.5,34)];
        [d lineToPoint:NSMakePoint(16.2,34)];
        [d curveToPoint:NSMakePoint(16.2,22) controlPoint1:NSMakePoint(20.5,34) controlPoint2:NSMakePoint(20.5,22)];
        [d closePath];
        // L
        [d moveToPoint:NSMakePoint(32.5,22)]; [d lineToPoint:NSMakePoint(32.5,34)]; [d lineToPoint:NSMakePoint(37.2,34)];
        // L
        [d moveToPoint:NSMakePoint(39.2,22)]; [d lineToPoint:NSMakePoint(39.2,34)]; [d lineToPoint:NSMakePoint(43.8,34)];
        [d stroke];
        // Signature tilted E
        [NSGraphicsContext saveGraphicsState];
        NSAffineTransform *tilt=[NSAffineTransform transform];
        [tilt translateXBy:25.8 yBy:28.0];
        [tilt rotateByDegrees:-28.0];
        [tilt concat];
        NSBezierPath *e=[NSBezierPath bezierPath];
        [e setLineWidth:2.2]; [e setLineCapStyle:NSRoundLineCapStyle]; [e setLineJoinStyle:NSRoundLineJoinStyle];
        [e moveToPoint:NSMakePoint(3.0,-5.2)]; [e lineToPoint:NSMakePoint(-2.8,-5.2)];
        [e lineToPoint:NSMakePoint(-2.8,5.2)]; [e lineToPoint:NSMakePoint(3.0,5.2)];
        [e moveToPoint:NSMakePoint(-2.8,0.0)]; [e lineToPoint:NSMakePoint(2.2,0.0)];
        [e stroke];
        [NSGraphicsContext restoreGraphicsState];
    } else if ([brandId isEqual:@"hp"]) {
        // Circular HP medallion with sleek slanted geometric 'hp' strokes.
        [fg setStroke];
        NSBezierPath *ring=[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(7,7,42,42)];
        [ring setLineWidth:2.1];
        [ring stroke];
        NSBezierPath *hp=[NSBezierPath bezierPath];
        [hp setLineWidth:3.0]; [hp setLineCapStyle:NSRoundLineCapStyle]; [hp setLineJoinStyle:NSRoundLineJoinStyle];
        // h stem & arch
        [hp moveToPoint:NSMakePoint(22.5,12.5)]; [hp lineToPoint:NSMakePoint(15.5,35.5)];
        [hp moveToPoint:NSMakePoint(18.6,25.0)]; [hp lineToPoint:NSMakePoint(25.8,25.0)]; [hp lineToPoint:NSMakePoint(22.6,35.5)];
        // p stem & loop
        [hp moveToPoint:NSMakePoint(31.2,25.0)]; [hp lineToPoint:NSMakePoint(25.4,44.0)];
        [hp moveToPoint:NSMakePoint(31.2,25.0)]; [hp lineToPoint:NSMakePoint(38.6,25.0)];
        [hp lineToPoint:NSMakePoint(35.6,35.0)]; [hp lineToPoint:NSMakePoint(28.2,35.0)];
        [hp stroke];
    } else if ([brandId isEqual:@"framework"]) {
        // Iconic Framework 8-tooth modular cog/gear mark.
        NSBezierPath *gear=[NSBezierPath bezierPath];
        const int teeth=8;
        const double rOut=18.2, rIn=13.2, halfTooth=0.20, halfRoot=0.14;
        for (int i=0;i<teeth;i++) {
            double base=i*(2.0*M_PI/teeth);
            double angles[4]={ base-halfTooth, base+halfTooth,
                base+(M_PI/teeth)-halfRoot, base+(M_PI/teeth)+halfRoot };
            double radii[4]={ rOut, rOut, rIn, rIn };
            for (int k=0;k<4;k++) {
                NSPoint pt=NSMakePoint(28.0+radii[k]*cos(angles[k]),28.0+radii[k]*sin(angles[k]));
                if (i==0 && k==0) [gear moveToPoint:pt];
                else [gear lineToPoint:pt];
            }
        }
        [gear closePath];
        [fg setFill];
        [gear fill];
        [LMRawColor(plateBg) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(20.5,20.5,15,15)] fill];
        [fg setStroke];
        NSBezierPath *inner=[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(23.5,23.5,9,9)];
        [inner setLineWidth:1.6];
        [inner stroke];
    } else if (isApple) {
        // Minimalist bitten-apple silhouette with leaf.
        [fg setFill];
        NSBezierPath *body=[NSBezierPath bezierPath];
        [body moveToPoint:NSMakePoint(28.0,21.5)];
        [body curveToPoint:NSMakePoint(16.2,27.5) controlPoint1:NSMakePoint(23.2,18.2) controlPoint2:NSMakePoint(16.5,20.6)];
        [body curveToPoint:NSMakePoint(22.4,43.2) controlPoint1:NSMakePoint(15.9,34.8) controlPoint2:NSMakePoint(19.2,43.2)];
        [body curveToPoint:NSMakePoint(28.0,41.6) controlPoint1:NSMakePoint(24.8,43.2) controlPoint2:NSMakePoint(26.1,41.6)];
        [body curveToPoint:NSMakePoint(33.6,43.2) controlPoint1:NSMakePoint(29.9,41.6) controlPoint2:NSMakePoint(31.2,43.2)];
        [body curveToPoint:NSMakePoint(39.8,27.5) controlPoint1:NSMakePoint(36.8,43.2) controlPoint2:NSMakePoint(40.1,34.8)];
        [body curveToPoint:NSMakePoint(28.0,21.5) controlPoint1:NSMakePoint(39.5,20.6) controlPoint2:NSMakePoint(32.8,18.2)];
        [body closePath];
        [body fill];
        // Clean bite cutout
        [LMRawColor(plateBg) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(34.5,23.6,12.2,12.2)] fill];
        // Leaf
        [fg setFill];
        NSBezierPath *leaf=[NSBezierPath bezierPath];
        [leaf moveToPoint:NSMakePoint(28.2,18.8)];
        [leaf curveToPoint:NSMakePoint(34.4,11.2) controlPoint1:NSMakePoint(27.8,14.2) controlPoint2:NSMakePoint(31.2,11.0)];
        [leaf curveToPoint:NSMakePoint(28.2,18.8) controlPoint1:NSMakePoint(34.8,15.6) controlPoint2:NSMakePoint(31.8,19.0)];
        [leaf closePath];
        [leaf fill];
    } else if ([brandId isEqual:@"microsoft"]) {
        [fg setFill];
        NSRectFill(NSMakeRect(15,15,11.5,11.5));
        NSRectFill(NSMakeRect(29.5,15,11.5,11.5));
        NSRectFill(NSMakeRect(15,29.5,11.5,11.5));
        NSRectFill(NSMakeRect(29.5,29.5,11.5,11.5));
    } else if ([brandId isEqual:@"system76"] || [brandId isEqual:@"acer"]) {
        NSString *word=[brandId isEqual:@"system76"] ? @"76" : @"acer";
        NSMutableParagraphStyle *para=[[[NSMutableParagraphStyle alloc] init] autorelease];
        [para setAlignment:NSCenterTextAlignment];
        NSDictionary *attrs=[NSDictionary dictionaryWithObjectsAndKeys:
            LMFont([brandId isEqual:@"system76"] ? 21.0 : 15.0,YES), NSFontAttributeName,
            fg, NSForegroundColorAttributeName, para, NSParagraphStyleAttributeName, nil];
        [word drawInRect:NSMakeRect(2,[brandId isEqual:@"system76"] ? 15 : 18,52,24) withAttributes:attrs];
    } else if ([brandId isEqual:@"asus"]) {
        [fg setStroke];
        NSBezierPath *a=[NSBezierPath bezierPath];
        [a setLineWidth:3.0]; [a setLineCapStyle:NSRoundLineCapStyle]; [a setLineJoinStyle:NSRoundLineJoinStyle];
        [a moveToPoint:NSMakePoint(14,39)]; [a lineToPoint:NSMakePoint(28,15)]; [a lineToPoint:NSMakePoint(42,39)];
        [a moveToPoint:NSMakePoint(20,31)]; [a lineToPoint:NSMakePoint(36,31)];
        [a stroke];
    } else if ([brandId isEqual:@"vm"]) {
        // Isometric cube emblem for virtual machines.
        [fg setStroke];
        NSBezierPath *cube=[NSBezierPath bezierPath];
        [cube setLineWidth:2.1]; [cube setLineCapStyle:NSRoundLineCapStyle]; [cube setLineJoinStyle:NSRoundLineJoinStyle];
        [cube moveToPoint:NSMakePoint(28,12)]; [cube lineToPoint:NSMakePoint(42,20)];
        [cube lineToPoint:NSMakePoint(42,36)]; [cube lineToPoint:NSMakePoint(28,44)];
        [cube lineToPoint:NSMakePoint(14,36)]; [cube lineToPoint:NSMakePoint(14,20)];
        [cube closePath];
        [cube moveToPoint:NSMakePoint(14,20)]; [cube lineToPoint:NSMakePoint(28,28)]; [cube lineToPoint:NSMakePoint(42,20)];
        [cube moveToPoint:NSMakePoint(28,28)]; [cube lineToPoint:NSMakePoint(28,44)];
        [cube stroke];
    } else {
        // LumenStep chassis-aware hardware icon with 4-point Lumen star.
        [fg setStroke];
        NSBezierPath *dev=[NSBezierPath bezierPath];
        [dev setLineWidth:2.2]; [dev setLineCapStyle:NSRoundLineCapStyle]; [dev setLineJoinStyle:NSRoundLineJoinStyle];
        if ([chassisKind isEqual:@"laptop"]) {
            [dev appendBezierPathWithRoundedRect:NSMakeRect(13,14,30,21) xRadius:3 yRadius:3];
            [dev moveToPoint:NSMakePoint(8,39)]; [dev lineToPoint:NSMakePoint(48,39)];
        } else {
            [dev appendBezierPathWithRoundedRect:NSMakeRect(12,13,32,22) xRadius:3.5 yRadius:3.5];
            [dev moveToPoint:NSMakePoint(28,35)]; [dev lineToPoint:NSMakePoint(28,42)];
            [dev moveToPoint:NSMakePoint(19,42)]; [dev lineToPoint:NSMakePoint(37,42)];
        }
        [dev stroke];
        // 4-point LumenStep star centered on screen.
        NSBezierPath *star=[NSBezierPath bezierPath];
        CGFloat cx=28, cy=[chassisKind isEqual:@"laptop"] ? 24.5 : 24.0;
        [star moveToPoint:NSMakePoint(cx,cy-6.2)];
        [star curveToPoint:NSMakePoint(cx+6.2,cy) controlPoint1:NSMakePoint(cx+0.8,cy-1.4) controlPoint2:NSMakePoint(cx+1.4,cy-0.8)];
        [star curveToPoint:NSMakePoint(cx,cy+6.2) controlPoint1:NSMakePoint(cx+1.4,cy+0.8) controlPoint2:NSMakePoint(cx+0.8,cy+1.4)];
        [star curveToPoint:NSMakePoint(cx-6.2,cy) controlPoint1:NSMakePoint(cx-0.8,cy+1.4) controlPoint2:NSMakePoint(cx-1.4,cy+0.8)];
        [star curveToPoint:NSMakePoint(cx,cy-6.2) controlPoint1:NSMakePoint(cx-1.4,cy-0.8) controlPoint2:NSMakePoint(cx-0.8,cy-1.4)];
        [star closePath];
        [fg setFill];
        [star fill];
    }
    [NSGraphicsContext restoreGraphicsState];
}

@interface SystemAboutHero : NSView {
    NSDictionary *info;
    CGFloat textScale;
    BOOL rtl;
}
- (void)configure:(NSDictionary *)about scale:(CGFloat)s rtl:(BOOL)rightToLeft;
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s;
@end

@implementation SystemAboutHero
- (BOOL)isFlipped { return YES; }
- (void)dealloc { [info release]; [super dealloc]; }
- (void)configure:(NSDictionary *)about scale:(CGFloat)s rtl:(BOOL)rightToLeft {
    [info release]; info=[about retain];
    textScale=MAX(1.0,s);
    rtl=rightToLeft;
    [self setNeedsDisplay:YES];
}
- (NSString *)accessibilityLabel {
    NSString *model=text(info,@"model");
    NSString *sub=text(info,@"heroSubtitle");
    NSString *specs=text(info,@"heroSpecs");
    NSString *hist=text(info,@"historySummary");
    if ([hist length]) return [NSString stringWithFormat:@"%@. %@. %@. %@",model,sub,specs,hist];
    return [NSString stringWithFormat:@"%@. %@. %@",model,sub,specs];
}
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s {
    CGFloat sc=MAX(1.0,s);
    BOOL narrow=width<420;
    CGFloat pad=narrow ? LMSpace4 : LMSpace5;
    CGFloat side=narrow ? 44.0 : round(54.0+4.0*MIN(sc,1.4));
    CGFloat badgeH=ceil(LMTypeCaptionHeight*sc)+4;
    NSFont *titleFont=LMFont(round((narrow ? 19.0 : 22.0)*sc),YES);
    NSFont *subFont=LMFont(LMTypeLabelSize*sc,NO);
    NSFont *specFont=LMFont(LMTypeCaptionSize*sc,YES);
    NSFont *osFont=LMFont(LMTypeCaptionSize*sc,NO);
    NSString *model=text(info,@"model");
    NSString *sub=text(info,@"heroSubtitle");
    NSString *specs=text(info,@"heroSpecs");
    NSString *osLine=text(info,@"heroOs");
    NSString *histLine=text(info,@"historySummary");
    if (narrow) {
        CGFloat topW=MAX(60,width-pad*2-side-LMSpace3-4);
        CGFloat fullW=MAX(80,width-pad*2-4);
        CGFloat topTextH=badgeH+LMSpace1+aboutTextHeight(model,titleFont,topW);
        CGFloat y=pad+MAX(side,topTextH);
        if ([sub length]) y+=LMSpace2+aboutTextHeight(sub,subFont,fullW);
        if ([specs length]) y+=LMSpace2+aboutTextHeight(specs,specFont,fullW);
        if ([osLine length]) y+=LMSpace1+aboutTextHeight(osLine,osFont,fullW);
        if ([histLine length]) y+=LMSpace2+aboutTextHeight(histLine,specFont,fullW)+LMSpace1;
        return ceil(y+pad);
    }
    CGFloat textW=MAX(120,width-pad*2-side-LMSpace4-6);
    CGFloat y=pad+badgeH+LMSpace1+aboutTextHeight(model,titleFont,textW);
    if ([sub length]) y+=LMSpace1+aboutTextHeight(sub,subFont,textW);
    if ([specs length]) y+=LMSpace2+aboutTextHeight(specs,specFont,textW);
    if ([osLine length]) y+=LMSpace1+aboutTextHeight(osLine,osFont,textW);
    if ([histLine length]) y+=LMSpace2+aboutTextHeight(histLine,specFont,textW)+LMSpace1;
    return ceil(MAX(pad*2+side,y+pad));
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    NSRect b=[self bounds];
    NSDictionary *brand=field(info,@"brand");
    NSString *brandId=text(brand,@"id");
    NSString *badge=text(brand,@"badge");
    unsigned int brandHex=aboutBrandHex(brand,&p);
    unsigned int cardBg=p.controlBg;
    unsigned int cardBorder=p.border;
    unsigned int badgeBg=LMMixHex(cardBg,brandHex,p.dark ? 0.24 : 0.12);
    unsigned int badgeInk=LMEnsureContrast(brandHex,badgeBg,p.dark,4.5);

    NSRect card=NSInsetRect(b,1,1);
    NSBezierPath *path=[NSBezierPath bezierPathWithRoundedRect:card xRadius:LMRadiusWindow yRadius:LMRadiusWindow];
    [LMRawColor(cardBg) setFill];
    [path fill];
    [LMRawColor(cardBorder) setStroke];
    [path setLineWidth:LMStrokeRule];
    [path stroke];

    CGFloat w=NSWidth(b);
    BOOL narrow=w<420;
    CGFloat pad=narrow ? LMSpace4 : LMSpace5;
    CGFloat lead=pad;
    CGFloat side=narrow ? 44.0 : round(54.0+4.0*MIN(textScale,1.4));
    NSRect emblem=LMLogicalRect(b,NSMakeRect(lead,pad,side,side),rtl);
    drawBrandEmblem(brandId,text(info,@"chassisKind"),brandHex,&p,emblem);

    NSTextAlignment align=rtl ? NSRightTextAlignment : NSLeftTextAlignment;
    NSFont *badgeFont=LMFont(round(11.0*textScale),YES);
    NSFont *titleFont=LMFont(round((narrow ? 19.0 : 22.0)*textScale),YES);
    NSFont *subFont=LMFont(LMTypeLabelSize*textScale,NO);
    NSFont *specFont=LMFont(LMTypeCaptionSize*textScale,YES);
    NSFont *osFont=LMFont(LMTypeCaptionSize*textScale,NO);

    CGFloat tx=lead+side+(narrow ? LMSpace3 : LMSpace4);
    CGFloat tw=MAX(60,w-tx-pad);
    CGFloat y=pad;
    if ([badge length]) {
        CGFloat bw=MIN(tw,ceil([badgeFont widthOfString:badge])+LMSpace4+2);
        CGFloat bh=ceil(LMTypeCaptionHeight*textScale)+4;
        CGFloat textH=ceil([badgeFont defaultLineHeightForFont]);
        NSRect pill=LMLogicalRect(b,NSMakeRect(tx,y,bw,bh),rtl);
        [LMRawColor(badgeBg) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:bh/2 yRadius:bh/2] fill];
        aboutDrawWrapped(badge,NSMakeRect(NSMinX(pill)+LMSpace1,NSMinY(pill)+floor((bh-textH)/2),
            MAX(1,NSWidth(pill)-2*LMSpace1),textH+2),
            badgeFont,LMRawColor(badgeInk),NSCenterTextAlignment);
        y+=bh+LMSpace1;
    }
    NSString *model=text(info,@"model");
    CGFloat mh=aboutTextHeight(model,titleFont,tw);
    aboutDrawWrapped(model,LMLogicalRect(b,NSMakeRect(tx,y,tw,mh+2),rtl),titleFont,LMRawColor(p.ink),align);
    y+=mh;

    CGFloat bodyX=narrow ? lead : tx;
    CGFloat bodyW=narrow ? MAX(80,w-lead-pad) : tw;
    if (narrow) y=MAX(y,pad+side)+LMSpace1;

    NSString *sub=text(info,@"heroSubtitle");
    if ([sub length]) {
        y+=LMSpace1;
        CGFloat sh=aboutTextHeight(sub,subFont,bodyW);
        aboutDrawWrapped(sub,LMLogicalRect(b,NSMakeRect(bodyX,y,bodyW,sh+2),rtl),subFont,LMRawColor(p.muted),align);
        y+=sh;
    }
    NSString *specs=text(info,@"heroSpecs");
    if ([specs length]) {
        y+=LMSpace2;
        CGFloat kh=aboutTextHeight(specs,specFont,bodyW);
        aboutDrawWrapped(specs,LMLogicalRect(b,NSMakeRect(bodyX,y,bodyW,kh+2),rtl),specFont,LMRawColor(p.ink),align);
        y+=kh;
    }
    NSString *osLine=text(info,@"heroOs");
    if ([osLine length]) {
        y+=LMSpace1;
        CGFloat oh=aboutTextHeight(osLine,osFont,bodyW);
        aboutDrawWrapped(osLine,LMLogicalRect(b,NSMakeRect(bodyX,y,bodyW,oh+2),rtl),osFont,LMRawColor(p.muted),align);
        y+=oh;
    }
    NSString *histLine=text(info,@"historySummary");
    if ([histLine length]) {
        y+=LMSpace2;
        CGFloat hh=aboutTextHeight(histLine,specFont,bodyW);
        unsigned int segBg=LMMixHex(cardBg,p.warning,p.dark ? 0.22 : 0.12);
        unsigned int segInk=LMEnsureContrast(p.warning,segBg,p.dark,4.5);
        CGFloat pillW=MIN(bodyW,ceil([specFont widthOfString:histLine])+LMSpace4);
        NSRect pill=LMLogicalRect(b,NSMakeRect(bodyX,y,pillW,hh+LMSpace1),rtl);
        [LMRawColor(segBg) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:4 yRadius:4] fill];
        aboutDrawWrapped(histLine,LMLogicalRect(pill,NSMakeRect(NSMinX(pill)+LMSpace2,NSMinY(pill)+2,MAX(1,NSWidth(pill)-LMSpace4),hh+2),rtl),
            specFont,LMRawColor(segInk),align);
    }
}
@end

@interface SystemStorageBar : NSView {
    NSString *summary;
    NSString *historySummary;
    int percent;
    long long totalBytes;
    long long historyBytes;
    // Room that deleted files take while a program still has them open. No folder shows it.
    NSString *heldSummary;
    long long heldBytes;
    // With more than one holder the line about them opens in place: a row of the kit's, and under it each
    // app with what quitting it alone frees. See "Deleted files still open" in docs/hig/backups.md.
    LMDisclosureRow *heldRow; // a subview
    NSArray *heldApps;
    BOOL heldOpen;
    NSDictionary *brand;
    CGFloat textScale;
    BOOL rtl;
}
- (void)configure:(NSDictionary *)storage brand:(NSDictionary *)brandInfo scale:(CGFloat)s rtl:(BOOL)rightToLeft;
// The line about deleted files becomes this row, which opens the list of apps. Call after configure, with
// nil for plain words. The owner turns the row's action into toggleHeld and lays the page out again.
- (void)setHeldRow:(LMDisclosureRow *)row;
- (void)toggleHeld;
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s;
- (BOOL)showsHistory;
- (BOOL)showsHeld;
- (void)placeHeldRow;
- (void)dressHeldRow:(CGFloat)width;
- (CGFloat)legendHeight:(NSString *)words width:(CGFloat)innerW scale:(CGFloat)sc;
@end

@implementation SystemStorageBar
- (BOOL)isFlipped { return YES; }
- (void)dealloc { [summary release]; [historySummary release]; [heldSummary release]; [heldApps release]; [brand release]; [super dealloc]; }
- (void)configure:(NSDictionary *)storage brand:(NSDictionary *)brandInfo scale:(CGFloat)s rtl:(BOOL)rightToLeft {
    [summary release]; summary=[text(storage,@"summary") copy];
    [historySummary release]; historySummary=[text(storage,@"historySummary") copy];
    id tot=field(storage,@"totalBytes");
    totalBytes=[tot respondsToSelector:@selector(longLongValue)] ? MAX(0LL,[tot longLongValue]) : 0LL;
    id hist=field(storage,@"historyBytes");
    historyBytes=[hist respondsToSelector:@selector(longLongValue)] ? MAX(0LL,[hist longLongValue]) : 0LL;
    [heldSummary release]; heldSummary=[text(storage,@"heldSummary") copy];
    id held=field(storage,@"heldBytes");
    heldBytes=[held respondsToSelector:@selector(longLongValue)] ? MAX(0LL,[held longLongValue]) : 0LL;
    NSArray *apps=field(storage,@"heldApps");
    [heldApps release]; heldApps=[([apps isKindOfClass:[NSArray class]] && [apps count]>1 ? apps : nil) copy];
    percent=MAX(0,MIN(100,number(storage,@"percent")));
    [brand release]; brand=[brandInfo retain];
    textScale=MAX(1.0,s);
    rtl=rightToLeft;
    [self setNeedsDisplay:YES];
}
- (NSFont *)legendFont:(CGFloat)sc bold:(BOOL)bold { return LMFont(LMTypeCaptionSize*sc,bold); }
- (void)setHeldRow:(LMDisclosureRow *)row {
    if (heldRow!=row) {
        if ([heldRow superview]==self) [heldRow removeFromSuperview];
        heldRow=row;
        if (row) [self addSubview:row];
    }
    if (!row) heldOpen=NO;
    [self placeHeldRow];
    [self setNeedsDisplay:YES];
}
// The row's own words in `width`: what it is, when it comes back and, at the far edge, how much. When they
// do not all fit, the words about when give way, and the tooltip keeps the whole sentence.
- (void)dressHeldRow:(CGFloat)width {
    LMPalette p=LMPaletteCurrent();
    NSArray *parts=[heldSummary componentsSeparatedByString:@" · "];
    NSString *what=[parts objectAtIndex:0], *rest=[parts count]>1 ? [parts objectAtIndex:1] : @"";
    NSRange comma=[rest rangeOfString:@", "];
    NSString *amount=comma.length ? [rest substringToIndex:comma.location] : rest;
    NSString *when=comma.length ? [@"  " stringByAppendingString:[rest substringFromIndex:NSMaxRange(comma)]] : @"";
    NSDictionary *bold=[NSDictionary dictionaryWithObjectsAndKeys:[self legendFont:textScale bold:YES],NSFontAttributeName,
        LMRawColor(p.ink),NSForegroundColorAttributeName,nil];
    NSDictionary *quiet=[NSDictionary dictionaryWithObjectsAndKeys:[self legendFont:textScale bold:NO],NSFontAttributeName,
        LMRawColor(p.muted),NSForegroundColorAttributeName,nil];
    [heldRow setTextScale:textScale];
    [heldRow setSymbol:-1 ink:nil];
    CGFloat needed=[heldRow labelInset]+ceil([what sizeWithAttributes:bold].width)+ceil([when sizeWithAttributes:quiet].width)
        +LMSpace3+ceil([amount sizeWithAttributes:bold].width)+LMSpace3;
    [heldRow setLabel:[[[NSAttributedString alloc] initWithString:what attributes:bold] autorelease]
        suffix:[when length] && needed<=width ? [[[NSAttributedString alloc] initWithString:when attributes:quiet] autorelease] : nil
        trailing:[[[NSAttributedString alloc] initWithString:amount attributes:bold] autorelease]];
    [heldRow setSpoken:[heldSummary stringByReplacingOccurrencesOfString:@" · " withString:@", "] help:heldSummary];
    [heldRow setExpanded:heldOpen];
}
- (void)toggleHeld {
    heldOpen=!heldOpen && heldRow!=nil;
    [heldRow setExpanded:heldOpen];
    [self setNeedsDisplay:YES];
}
// Where the line about deleted files starts: under the summary and the line about saved history.
- (CGFloat)heldTop:(CGFloat)innerW scale:(CGFloat)sc {
    CGFloat y=LMSpace3+ceil(LMTypeLabelHeight*sc)+LMSpace2+8+LMSpace2
        +aboutTextHeight(summary,[self legendFont:sc bold:NO],innerW)+LMSpace1;
    if ([self showsHistory]) y+=[self legendHeight:historySummary width:innerW scale:sc]+LMSpace1;
    return y;
}
// The width of the column of amounts, and the height of the opened list under the row.
- (CGFloat)amountWidth:(CGFloat)sc {
    NSDictionary *attrs=[NSDictionary dictionaryWithObject:[self legendFont:sc bold:NO] forKey:NSFontAttributeName];
    CGFloat w=0;
    for (NSDictionary *app in heldApps) w=MAX(w,ceil(LMMeasureTabularString(text(app,@"size"),attrs).width));
    return w;
}
- (CGFloat)namesWidth:(CGFloat)innerW scale:(CGFloat)sc {
    return MAX(40,innerW-8.0-LMSpace2-[heldRow labelInset]-LMSpace3-[self amountWidth:sc]-LMSpace2);
}
- (CGFloat)heldListHeight:(CGFloat)innerW scale:(CGFloat)sc {
    if (!heldOpen || !heldRow) return 0;
    CGFloat h=0, namesW=[self namesWidth:innerW scale:sc];
    for (NSDictionary *app in heldApps) h+=aboutTextHeight(text(app,@"name"),[self legendFont:sc bold:NO],namesW)+LMSpace1;
    return h;
}
- (void)placeHeldRow {
    if (!heldRow || ![self showsHeld]) return;
    NSRect b=[self bounds];
    CGFloat pad=LMSpace3, innerW=MAX(40,NSWidth(b)-pad*2);
    CGFloat width=MAX(40,innerW-8.0-LMSpace2);
    [self dressHeldRow:width];
    [heldRow setFrame:LMLogicalRect(b,NSMakeRect(pad+8.0+LMSpace2,[self heldTop:innerW scale:textScale],
        width,[heldRow rowHeight]),rtl)];
}
- (void)setFrameSize:(NSSize)size { [super setFrameSize:size]; [self placeHeldRow]; }
- (NSString *)accessibilityLabel {
    NSMutableString *label=[NSMutableString stringWithFormat:@"Root volume storage: %@, %d percent used",summary ?: @"",percent];
    if ([self showsHistory]) [label appendFormat:@". %@",historySummary];
    if ([self showsHeld]) [label appendFormat:@". %@",heldSummary];
    if (heldOpen) for (NSDictionary *app in heldApps) [label appendFormat:@". %@, %@",text(app,@"name"),text(app,@"size")];
    return label;
}
- (BOOL)showsHistory { return historyBytes>0 && [historySummary length]; }
- (BOOL)showsHeld { return heldBytes>0 && [heldSummary length]; }
// One line under the bar that says what a part of it is: a dot in the part's colour, then the words.
- (CGFloat)legendHeight:(NSString *)words width:(CGFloat)innerW scale:(CGFloat)sc {
    return aboutTextHeight(words,LMFont(LMTypeCaptionSize*sc,YES),MAX(40,innerW-8.0-LMSpace2));
}
- (CGFloat)drawLegend:(NSString *)words color:(unsigned int)hex at:(CGFloat)y pad:(CGFloat)pad width:(CGFloat)innerW {
    LMPalette p=LMPaletteCurrent();
    NSRect b=[self bounds];
    CGFloat dotS=8.0;
    CGFloat textW=MAX(40,innerW-dotS-LMSpace2);
    CGFloat h=[self legendHeight:words width:innerW scale:textScale];
    NSRect dot=LMLogicalRect(b,NSMakeRect(pad,y+floor(MAX(0,MIN(h,ceil(LMTypeCaptionHeight*textScale))-dotS)/2.0),dotS,dotS),rtl);
    [LMRawColor(hex) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:dot xRadius:2 yRadius:2] fill];
    NSRect place=LMLogicalRect(b,NSMakeRect(pad+dotS+LMSpace2,y,textW,h+2),rtl);
    aboutDrawWrapped(words,place,LMFont(LMTypeCaptionSize*textScale,YES),LMRawColor(p.ink),
        rtl ? NSRightTextAlignment : NSLeftTextAlignment);
    return h;
}
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s {
    CGFloat sc=MAX(1.0,s);
    CGFloat headH=ceil(LMTypeLabelHeight*sc);
    CGFloat innerW=MAX(60,width-LMSpace6);
    CGFloat subH=aboutTextHeight(summary,LMFont(LMTypeCaptionSize*sc,NO),innerW);
    CGFloat histH=[self showsHistory] ? LMSpace1+[self legendHeight:historySummary width:innerW scale:sc] : 0;
    CGFloat heldH=![self showsHeld] ? 0 : heldRow ? LMSpace1+[heldRow rowHeight]+[self heldListHeight:innerW scale:sc]
        : LMSpace1+[self legendHeight:heldSummary width:innerW scale:sc];
    return ceil(LMSpace3+headH+LMSpace2+8+LMSpace2+subH+histH+heldH+LMSpace3);
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    NSRect b=[self bounds];
    NSRect box=NSInsetRect(b,1,1);
    NSBezierPath *card=[NSBezierPath bezierPathWithRoundedRect:box xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [LMRawColor(p.controlBg) setFill];
    [card fill];
    [LMRawColor(p.border) setStroke];
    [card setLineWidth:LMStrokeRule];
    [card stroke];

    CGFloat pad=LMSpace3;
    CGFloat innerW=MAX(40,NSWidth(b)-pad*2);
    NSFont *titleFont=LMFont(LMTypeLabelSize*textScale,YES);
    NSFont *pctFont=LMFont(LMTypeCaptionSize*textScale,YES);
    NSFont *capFont=LMFont(LMTypeCaptionSize*textScale,NO);
    CGFloat headH=ceil(LMTypeLabelHeight*textScale);
    NSString *pctStr=[NSString stringWithFormat:@"%d%% used",percent];
    CGFloat pctW=ceil([pctFont widthOfString:pctStr])+LMSpace2;
    aboutDrawWrapped(@"Root Volume (/)",LMLogicalRect(b,NSMakeRect(pad,pad,MAX(20,innerW-pctW),headH+2),rtl),
        titleFont,LMRawColor(p.ink),rtl ? NSRightTextAlignment : NSLeftTextAlignment);
    aboutDrawWrapped(pctStr,LMLogicalRect(b,NSMakeRect(pad+innerW-pctW,pad+1,pctW,headH),rtl),
        pctFont,LMRawColor(p.muted),rtl ? NSLeftTextAlignment : NSRightTextAlignment);

    CGFloat barY=pad+headH+LMSpace2;
    NSRect track=NSMakeRect(pad,barY,innerW,8);
    NSBezierPath *trackPath=[NSBezierPath bezierPathWithRoundedRect:track xRadius:4 yRadius:4];
    [LMRawColor(p.track) setFill];
    [trackPath fill];

    unsigned int fillHex=percent>=95 ? p.critical : percent>=85 ? p.warning : p.accentFill;
    unsigned int histHex=fillHex==p.warning ? p.accentFill : p.warning;
    unsigned int heldHex=p.muted;
    CGFloat fillW=percent>0 ? MAX(8,round(innerW*(percent/100.0))) : 0;
    if (fillW>0) {
        [NSGraphicsContext saveGraphicsState];
        [trackPath addClip];
        NSRect filled=LMLogicalRect(track,NSMakeRect(NSMinX(track),NSMinY(track),MIN(innerW,fillW),NSHeight(track)),rtl);
        [LMRawColor(fillHex) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:filled xRadius:4 yRadius:4] fill];
        // The parts that come back without deleting anything end the fill: saved history last, held room before it.
        CGFloat end=fillW;
        long long parts[2]={historyBytes,heldBytes};
        unsigned int hexes[2]={histHex,heldHex};
        for (int i=0;i<2 && totalBytes>0;i++) {
            if (parts[i]<=0 || end<=0) continue;
            CGFloat w=MIN(end,MAX(6,round(innerW*((double)parts[i]/(double)totalBytes))));
            NSRect seg=LMLogicalRect(track,NSMakeRect(NSMinX(track)+end-w,NSMinY(track),w,NSHeight(track)),rtl);
            [LMRawColor(hexes[i]) setFill];
            NSRectFill(seg);
            end-=w;
        }
        [NSGraphicsContext restoreGraphicsState];
    }

    CGFloat subY=barY+8+LMSpace2;
    CGFloat subH=aboutTextHeight(summary,capFont,innerW);
    NSRect subYRect=NSMakeRect(pad,subY,innerW,subH+2);
    aboutDrawWrapped(summary,subYRect,capFont,LMRawColor(p.muted),
        rtl ? NSRightTextAlignment : NSLeftTextAlignment);
    CGFloat legY=subY+subH+LMSpace1;
    if ([self showsHistory]) legY+=[self drawLegend:historySummary color:histHex at:legY pad:pad width:innerW]+LMSpace1;
    if ([self showsHeld] && !heldRow) [self drawLegend:heldSummary color:heldHex at:legY pad:pad width:innerW];
    else if ([self showsHeld]) {
        // The row draws its own words. Before it the dot of its part of the bar, under it the opened list:
        // names from where the row's label starts, amounts in a column at the far edge.
        CGFloat rowH=[heldRow rowHeight], dotS=8.0;
        [LMRawColor(heldHex) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:LMLogicalRect(b,NSMakeRect(pad,legY+floor((rowH-dotS)/2.0),dotS,dotS),rtl)
            xRadius:2 yRadius:2] fill];
        if (heldOpen) {
            NSFont *font=[self legendFont:textScale bold:NO];
            NSDictionary *figures=[NSDictionary dictionaryWithObjectsAndKeys:font,NSFontAttributeName,
                LMRawColor(p.ink),NSForegroundColorAttributeName,nil];
            CGFloat x=pad+dotS+LMSpace2+[heldRow labelInset];
            CGFloat namesW=[self namesWidth:innerW scale:textScale], y=legY+rowH, right=pad+innerW-LMSpace2;
            for (NSDictionary *app in heldApps) {
                // What no single app frees is said more quietly than the apps.
                BOOL quiet=[text(app,@"name") isEqual:@"Held by more than one app"] || [text(app,@"name") isEqual:@"Other apps"];
                CGFloat h=aboutTextHeight(text(app,@"name"),font,namesW);
                aboutDrawWrapped(text(app,@"name"),LMLogicalRect(b,NSMakeRect(x,y,namesW,h+2),rtl),font,
                    LMRawColor(quiet ? p.muted : p.ink),rtl ? NSRightTextAlignment : NSLeftTextAlignment);
                CGFloat w=ceil(LMMeasureTabularString(text(app,@"size"),figures).width);
                NSRect at=LMLogicalRect(b,NSMakeRect(right-w,y,w,h),rtl);
                LMDrawTabularString(text(app,@"size"),at.origin,figures);
                y+=h+LMSpace1;
            }
        }
    }
}
@end

// A card for a device or an account: a small picture, a name, what is said about it and perhaps a badge.
// The controls stand beside the words while those have room, and below them otherwise, so words wrap at a
// large text size and are never cut. Frames are logical (leading = left).
typedef struct {
    CGFloat height, controlsY, controlHeight; // the card, and where its controls start or are centered
    BOOL below;
    NSRect name, detail, badge;
    CGFloat pictureY; // the middle of the words
} CardRow;
static CardRow arrangeCard(CGFloat w, CGFloat lead, CGFloat controlsWidth, NSString *name, NSString *detail, NSSize badge, CGFloat scale) {
    CardRow c;
    CGFloat pad=LMSpace3, badgeW=badge.width>0 ? badge.width+LMSpace2 : 0;
    NSFont *bold=LMFont(LMTypeLabelSize*scale,YES), *caption=LMFont(LMTypeCaptionSize*scale,NO);
    c.controlHeight=MAX(LMSizeControl,round(30.0*scale));
    CGFloat beside=w-lead-pad-badgeW-(controlsWidth>0 ? controlsWidth+LMSpace2 : 0);
    c.below=controlsWidth>0 && beside<170*scale;
    CGFloat tw=MAX(40,c.below ? w-lead-pad-badgeW : beside);
    CGFloat nameH=MAX(ceil([bold defaultLineHeightForFont]),aboutTextHeight(name,bold,tw-LMSpace1));
    CGFloat detailH=aboutTextHeight(detail,caption,tw-LMSpace1);
    CGFloat words=nameH+(detailH ? detailH+2 : 0);
    CGFloat inner=MAX(words,MAX(LMSizeRow,badge.height));
    if (!c.below) inner=MAX(inner,controlsWidth>0 ? c.controlHeight : 0);
    CGFloat y=pad+floor((inner-words)/2);
    c.name=NSMakeRect(lead,y,tw,nameH+2);
    c.detail=NSMakeRect(lead,y+nameH+2,tw,detailH+2);
    c.pictureY=pad+inner/2;
    c.badge=NSMakeRect(lead+tw+LMSpace2,floor(c.pictureY-badge.height/2),badge.width,badge.height);
    c.controlsY=c.below ? pad+inner+LMSpace2 : floor(c.pictureY-c.controlHeight/2);
    c.height=c.below ? c.controlsY+c.controlHeight+pad : inner+2*pad;
    return c;
}
static CGFloat cardButtonWidth(NSButton *button, CGFloat minimum, CGFloat scale) {
    if (!button) return 0;
    NSFont *font=LMFont(LMTypeLabelSize*scale,NO);
    if (![[button font] isEqual:font]) [button setFont:font]; // asked while drawing too
    return MAX(minimum,ceil([font widthOfString:[button title]])+LMSpace6);
}
static BOOL cardButtonsStack(CGFloat first, CGFloat second, CGFloat room) { return second>0 && MAX(first,second)>floor((room-LMSpace2)/2); }
static CGFloat cardButtonsExtra(CardRow c, CGFloat w, CGFloat first, CGFloat second) {
    return c.below && cardButtonsStack(first,second,w-2*LMSpace3) ? c.controlHeight+LMSpace2 : 0;
}
static void placeCardButtons(CardRow c, NSRect b, NSButton *first, CGFloat firstW, NSButton *second, CGFloat secondW, BOOL rtl) {
    CGFloat w=NSWidth(b), pad=LMSpace3, h=c.controlHeight, y=c.controlsY, room=w-2*pad;
    if (!c.below) {
        [second setFrame:LMLogicalRect(b,NSMakeRect(w-pad-secondW,y,secondW,h),rtl)];
        [first setFrame:LMLogicalRect(b,NSMakeRect(w-pad-firstW-(second ? secondW+LMSpace2 : 0),y,firstW,h),rtl)];
    } else if (cardButtonsStack(firstW,secondW,room)) {
        [first setFrame:LMLogicalRect(b,NSMakeRect(pad,y,room,h),rtl)];
        [second setFrame:LMLogicalRect(b,NSMakeRect(pad,y+h+LMSpace2,room,h),rtl)];
    } else {
        CGFloat half=second ? floor((room-LMSpace2)/2) : room;
        [first setFrame:LMLogicalRect(b,NSMakeRect(pad,y,half,h),rtl)];
        [second setFrame:LMLogicalRect(b,NSMakeRect(pad+half+LMSpace2,y,room-half-LMSpace2,h),rtl)];
    }
}
static void drawCardWords(CardRow c, NSRect b, NSString *name, NSString *detail, unsigned ink, CGFloat scale, BOOL rtl) {
    NSTextAlignment align=rtl ? NSRightTextAlignment : NSLeftTextAlignment;
    aboutDrawWrapped(name,LMLogicalRect(b,c.name,rtl),LMFont(LMTypeLabelSize*scale,YES),LMRawColor(LMPaletteCurrent().ink),align);
    aboutDrawWrapped(detail,LMLogicalRect(b,c.detail,rtl),LMFont(LMTypeCaptionSize*scale,NO),LMRawColor(ink),align);
}

static NSSize cardBadgeSize(NSString *badge, CGFloat scale) {
    if (![badge length]) return NSZeroSize;
    NSFont *font=LMFont(LMTypeCaptionSize*scale,YES);
    return NSMakeSize(ceil([font widthOfString:badge])+4,ceil([font defaultLineHeightForFont])+2);
}
static void drawCardWithDot(CardRow c, NSRect b, unsigned dot, NSString *badge, unsigned badgeInk, CGFloat scale, BOOL rtl) {
    LMPalette p=LMPaletteCurrent();
    NSBezierPath *card=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b,0.5,0.5) xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [LMRawColor(p.controlBg) setFill]; [card fill];
    [LMRawColor(p.border) setStroke]; [card setLineWidth:LMStrokeRule]; [card stroke];
    CGFloat line=ceil([LMFont(LMTypeLabelSize*scale,YES) defaultLineHeightForFont]);
    [LMRawColor(dot) setFill];
    [[NSBezierPath bezierPathWithOvalInRect:LMLogicalRect(b,NSMakeRect(LMSpace3+2,NSMinY(c.name)+floor((line-9)/2)+1,9,9),rtl)] fill];
    aboutDrawWrapped(badge,LMLogicalRect(b,c.badge,rtl),LMFont(LMTypeCaptionSize*scale,YES),LMRawColor(badgeInk),
        rtl ? NSLeftTextAlignment : NSRightTextAlignment);
}

static NSColor *batteryWarningInk(NSDictionary *info);

@interface BluetoothDeviceRow : NSView {
    NSDictionary *device;
    NSButton *primaryBtn, *secondaryBtn;
    LMLoadingIndicator *spinner;
    CGFloat textScale;
    BOOL rtl, isNearby;
}
- (void)configure:(NSDictionary *)dev primary:(NSButton *)pBtn secondary:(NSButton *)sBtn
           nearby:(BOOL)nearby scale:(CGFloat)s rtl:(BOOL)rightToLeft;
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s;
- (void)layoutControls;
- (NSString *)connectionDetail;
- (NSColor *)batteryWarning;
@end

@implementation BluetoothDeviceRow
- (BOOL)isFlipped { return YES; }
- (id)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) {
        spinner=[[LMLoadingIndicator alloc] initWithFrame:NSMakeRect(0,0,LMSizeLoading,LMSizeLoading)];
        [spinner setActive:NO];
        [self addSubview:spinner];
    }
    return self;
}
- (void)dealloc {
    [spinner release];
    [device release];
    [super dealloc];
}
- (void)configure:(NSDictionary *)dev primary:(NSButton *)pBtn secondary:(NSButton *)sBtn
           nearby:(BOOL)nearby scale:(CGFloat)s rtl:(BOOL)rightToLeft {
    [device release]; device=[dev retain];
    primaryBtn=pBtn; secondaryBtn=sBtn;
    isNearby=nearby; textScale=MAX(1.0,s); rtl=rightToLeft;
    if (primaryBtn && [primaryBtn superview]!=self) [self addSubview:primaryBtn];
    if (secondaryBtn && [secondaryBtn superview]!=self) [self addSubview:secondaryBtn];
    for (NSView *sub in [[[self subviews] copy] autorelease]) {
        if (sub!=spinner && sub!=primaryBtn && sub!=secondaryBtn) [sub removeFromSuperview];
    }
    BOOL connecting=number(dev,@"connecting");
    if (connecting) {
        [spinner setLabel:text(dev,@"name")];
        [spinner setWorkingDelayed:YES];
    } else {
        [spinner setWorkingDelayed:NO];
    }
    [self layoutControls];
    [self setNeedsDisplay:YES];
}
- (NSString *)detail {
    NSString *said=[self connectionDetail];
    // The one reading of the device's battery says when it charges.
    return [text(field(device,@"power"),@"words") isEqual:@"Charging"] && [said rangeOfString:@"Charging"].location==NSNotFound
        ? [said stringByAppendingString:@" · Charging"] : said;
}
- (NSString *)connectionDetail {
    NSString *own=text(device,@"subtitle"), *kind=text(device,@"categoryLabel"), *op=text(device,@"operation");
    if ([own length]) return own;
    if (number(device,@"connecting"))
        return [op isEqual:@"disconnect"] ? @"Disconnecting…" : [op isEqual:@"pair"] ? @"Pairing…" : @"Connecting…";
    if (number(device,@"connected")) return @"Connected";
    if (!isNearby) return @"Not connected";
    return [kind length] ? [kind stringByAppendingString:@" · Ready to pair"] : @"Ready to pair";
}
- (NSString *)battery {
    NSDictionary *power=field(device,@"power");
    if (power) return [text(power,@"figure") length] ? text(power,@"figure") : nil;
    id level=field(device,@"battery");
    return level ? [NSString stringWithFormat:@"%d%%",MAX(0,MIN(100,[level intValue]))] : nil;
}
- (NSString *)accessibilityLabel {
    NSString *said=[NSString stringWithFormat:@"%@, %@",text(device,@"name"),[self detail]];
    return [self battery] ? [said stringByAppendingFormat:@", battery %@",[self battery]] : said;
}
- (NSDictionary *)batteryAttributes {
    LMPalette p=LMPaletteCurrent();
    return [NSDictionary dictionaryWithObjectsAndKeys:LMFont(LMTypeCaptionSize*textScale,YES),NSFontAttributeName,
        [self batteryWarning] ?: LMRawColor(p.muted),NSForegroundColorAttributeName,nil];
}
- (NSColor *)batteryWarning {
    NSDictionary *power=field(device,@"power");
    if (power) return batteryWarningInk(power);
    return number(device,@"battery")<=20 ? LMRawColor(LMPaletteCurrent().warning) : nil;
}
- (CardRow)arrangeForWidth:(CGFloat)w {
    CGFloat first=cardButtonWidth(primaryBtn,78,textScale), second=cardButtonWidth(secondaryBtn,72,textScale);
    CGFloat side=first+(second ? second+LMSpace2 : 0)+(number(device,@"connecting") ? LMSizeLoading+LMSpace2 : 0);
    NSSize pill=NSZeroSize;
    if ([self battery]) {
        pill=LMMeasureTabularString([self battery],[self batteryAttributes]);
        pill=NSMakeSize(ceil(pill.width)+14,ceil(pill.height)+4);
    }
    CardRow c=arrangeCard(w,LMSpace3+LMSizeRow+LMSpace3,side,text(device,@"name"),[self detail],pill,textScale);
    c.height+=cardButtonsExtra(c,w,first,second);
    return c;
}
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s { return [self arrangeForWidth:width].height; }
- (void)layoutControls {
    // The frame may be taller: a message about this device is written inside the card, under all this.
    NSRect b=[self bounds];
    CGFloat w=NSWidth(b);
    if (w<10) return;
    CardRow c=[self arrangeForWidth:w];
    CGFloat first=cardButtonWidth(primaryBtn,78,textScale), second=cardButtonWidth(secondaryBtn,72,textScale);
    placeCardButtons(c,b,primaryBtn,first,secondaryBtn,second,rtl);
    // The button that started this gives its place to the indicator.
    CGFloat x=c.below ? LMSpace3 : w-LMSpace3-(second ? second+LMSpace2 : 0)-LMSizeLoading;
    [spinner setFrame:LMLogicalRect(b,NSMakeRect(x,c.controlsY+floor((c.controlHeight-LMSizeLoading)/2),LMSizeLoading,LMSizeLoading),rtl)];
    [primaryBtn setHidden:number(device,@"connecting")];
}
- (void)setFrame:(NSRect)frame {
    [super setFrame:frame];
    [self layoutControls];
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [super resizeSubviewsWithOldSize:old];
    [self layoutControls];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    NSRect b=[self bounds];
    CardRow c=[self arrangeForWidth:NSWidth(b)];
    BOOL connected=number(device,@"connected"), connecting=number(device,@"connecting");
    NSBezierPath *bg=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b,0.5,0.5) xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [LMRawColor(connected ? LMMixHex(p.controlBg,p.accentFill,p.dark ? 0.12 : 0.05) : p.controlBg) setFill];
    [bg fill];
    [LMRawColor(connected ? p.accentBorder : p.border) setStroke];
    [bg setLineWidth:LMStrokeRule];
    [bg stroke];

    NSRect chip=LMLogicalRect(b,NSMakeRect(LMSpace3,floor(c.pictureY-LMSizeRow/2),LMSizeRow,LMSizeRow),rtl);
    [LMRawColor(connected ? p.accentSoft : p.surfaceAltBg) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:chip xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
    drawDeviceIcon(text(device,@"category"),NSMidX(chip),NSMidY(chip),20,LMRawColor(connected ? p.accentText : p.muted));

    if ([self battery]) {
        NSRect pill=LMLogicalRect(b,c.badge,rtl);
        NSDictionary *power=field(device,@"power");
        BOOL critical=power && !number(power,@"held") && number(power,@"critical");
        [LMRawColor([self batteryWarning] ? LMMixHex(p.controlBg,critical ? p.critical : p.warning,p.dark ? 0.22 : 0.14) : p.surfaceAltBg) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:NSHeight(pill)/2 yRadius:NSHeight(pill)/2] fill];
        LMDrawTabularString([self battery],NSMakePoint(NSMinX(pill)+7,NSMinY(pill)+2),[self batteryAttributes]);
    }
    drawCardWords(c,b,text(device,@"name"),[self detail],connected || connecting ? p.accentText : p.muted,textScale,rtl);
}
@end

// One device's battery, as a card on its own tab and as a row of Power's list (HIG: Device batteries).
// `info` is the shell's entry: the words, figure, tone and spoken sentence are its own. Logical frames.
typedef struct {
    CGFloat height, pictureY;
    NSRect words, figure, track, chevron;
    CGFloat nameHeight;
} BatteryLine;
static NSString *batteryWords(NSDictionary *info, BOOL card) {
    NSMutableArray *parts=[NSMutableArray array];
    NSString *said=text(info,@"words"), *estimate=text(info,@"estimate");
    if ([said length]) [parts addObject:said];
    if ([estimate length] && ![estimate isEqual:said]) [parts addObject:estimate];
    // Only the card explains a device that has steps and no percentage.
    if (card && [text(info,@"note") length]) [parts addObject:text(info,@"note")];
    return [parts componentsJoinedByString:@" · "];
}
static NSString *batterySpoken(NSDictionary *info) {
    NSString *said=text(info,@"spoken"), *estimate=text(info,@"estimate");
    if (![said length]) said=text(info,@"name");
    if ([estimate length] && [said rangeOfString:estimate options:NSCaseInsensitiveSearch].location==NSNotFound)
        said=[NSString stringWithFormat:@"%@, %@",said,estimate];
    return said;
}
// Nil keeps the plain ink: an old reading says nothing about now.
static NSColor *batteryWarningInk(NSDictionary *info) {
    LMPalette p=LMPaletteCurrent();
    if (number(info,@"held")) return nil;
    return number(info,@"critical") ? LMRawColor(p.critical) : number(info,@"low") ? LMRawColor(p.warning) : nil;
}
static NSDictionary *batteryFigureAttributes(NSDictionary *info, CGFloat scale) {
    return [NSDictionary dictionaryWithObjectsAndKeys:LMFont(LMTypeLabelSize*scale,YES),NSFontAttributeName,
        batteryWarningInk(info) ?: LMRawColor(LMPaletteCurrent().ink),NSForegroundColorAttributeName,nil];
}
// The figures of a list share one column, so its meters start and end in the same place.
static CGFloat batteryFigureWidth(NSArray *devices, CGFloat scale) {
    CGFloat widest=0;
    for (NSDictionary *info in devices)
        widest=MAX(widest,ceil(LMMeasureTabularString(text(info,@"figure"),batteryFigureAttributes(info,scale)).width));
    return widest;
}
static BatteryLine arrangeBattery(CGFloat w, NSDictionary *info, BOOL card, CGFloat figureWidth, CGFloat scale) {
    BatteryLine c;
    CGFloat pad=LMSpace3, lead=pad+LMSizeRow+pad, chevron=card ? 0 : round(LMSizeIcon*scale);
    CGFloat end=w-pad-(chevron ? chevron+LMSpace2 : 0);
    CGFloat meter=floor(w/4), meterH=round(LMSizeMeterTrack*scale);
    NSFont *bold=LMFont(LMTypeLabelSize*scale,YES), *caption=LMFont(LMTypeCaptionSize*scale,NO);
    CGFloat inlineWords=end-lead-figureWidth-meter-2*LMSpace3;
    BOOL below=inlineWords<140*scale;
    CGFloat wordsWidth=MAX(40,below ? end-lead : inlineWords);
    c.nameHeight=MAX(ceil([bold defaultLineHeightForFont]),aboutTextHeight(text(info,@"name"),bold,wordsWidth-LMSpace1));
    CGFloat detail=aboutTextHeight(batteryWords(info,card),caption,wordsWidth-LMSpace1);
    CGFloat words=c.nameHeight+(detail ? detail+2 : 0);
    CGFloat line=ceil([bold defaultLineHeightForFont]);
    CGFloat extra=below && [text(info,@"figure") length] ? LMSpace1+line : 0;
    CGFloat inner=MAX(words+extra,LMSizeRow);
    CGFloat y=pad+floor((inner-words-extra)/2);
    c.height=MAX(LMSizeTouchTarget,inner+2*pad);
    c.pictureY=pad+inner/2;
    c.words=NSMakeRect(lead,y,wordsWidth,words+2);
    CGFloat figureY=below ? y+words+LMSpace1 : floor(c.pictureY-line/2);
    c.figure=NSMakeRect(end-figureWidth,figureY,figureWidth,line);
    CGFloat trackWidth=below ? MAX(0,end-lead-figureWidth-LMSpace3) : meter;
    c.track=NSMakeRect(below ? lead : end-figureWidth-LMSpace3-meter,floor(NSMidY(c.figure)-meterH/2.0),trackWidth,meterH);
    c.chevron=NSMakeRect(w-pad-chevron,floor(c.pictureY-chevron/2),chevron,chevron);
    return c;
}
static void drawBatteryCard(NSRect b) {
    LMPalette p=LMPaletteCurrent();
    NSBezierPath *card=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b,0.5,0.5) xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [LMRawColor(p.controlBg) setFill]; [card fill];
    [LMRawColor(p.border) setStroke]; [card setLineWidth:LMStrokeRule]; [card stroke];
}
static void drawBattery(NSRect b, NSDictionary *info, BOOL card, CGFloat figureWidth, CGFloat scale, BOOL rtl) {
    LMPalette p=LMPaletteCurrent();
    BatteryLine c=arrangeBattery(NSWidth(b),info,card,figureWidth,scale);
    NSRect chip=LMLogicalRect(b,NSMakeRect(LMSpace3,floor(c.pictureY-LMSizeRow/2),LMSizeRow,LMSizeRow),rtl);
    [LMRawColor(p.accentSoft) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:chip xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
    drawDeviceIcon(text(info,@"category"),NSMidX(chip),NSMidY(chip),20,LMRawColor(p.accentText));

    NSTextAlignment align=rtl ? NSRightTextAlignment : NSLeftTextAlignment;
    NSRect name=c.words, detail=c.words;
    name.size.height=c.nameHeight+2;
    detail.origin.y+=c.nameHeight+2; detail.size.height-=c.nameHeight;
    aboutDrawWrapped(text(info,@"name"),LMLogicalRect(b,name,rtl),LMFont(LMTypeLabelSize*scale,YES),LMRawColor(p.ink),align);
    aboutDrawWrapped(batteryWords(info,card),LMLogicalRect(b,detail,rtl),LMFont(LMTypeCaptionSize*scale,NO),
        LMRawColor([text(info,@"tone") isEqual:@"filling"] ? p.success : p.muted),align);

    NSString *figure=text(info,@"figure");
    if ([figure length]) {
        NSDictionary *attributes=batteryFigureAttributes(info,scale);
        NSRect slot=LMLogicalRect(b,c.figure,rtl);
        CGFloat wide=ceil(LMMeasureTabularString(figure,attributes).width);
        LMDrawTabularString(figure,NSMakePoint(rtl ? NSMinX(slot) : NSMaxX(slot)-wide,NSMinY(slot)),attributes);
    }
    LMMeterTone tone;
    id level=field(info,@"capacity");
    if (level && NSWidth(c.track)>0 && LMMeterToneNamed(text(info,@"tone"),&tone))
        LMDrawMeter(LMLogicalRect(b,c.track,rtl),MAX(0,MIN(100,[level intValue])),tone,rtl);
    if (!card) LMDrawIcon(LMIconChevron,LMLogicalRect(b,c.chevron,rtl),LMRawColor(p.mutedStrong),rtl);
}

@interface InputBatteryCard : NSView {
    NSDictionary *info;
    CGFloat figureWidth, textScale;
    BOOL rtl;
}
- (void)configure:(NSDictionary *)dev figureWidth:(CGFloat)wide scale:(CGFloat)s rtl:(BOOL)rightToLeft;
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s;
@end

@implementation InputBatteryCard
- (BOOL)isFlipped { return YES; }
- (void)dealloc { [info release]; [super dealloc]; }
- (void)configure:(NSDictionary *)dev figureWidth:(CGFloat)wide scale:(CGFloat)s rtl:(BOOL)rightToLeft {
    [info release]; info=[dev retain];
    figureWidth=wide; textScale=MAX(1.0,s); rtl=rightToLeft;
    [self setNeedsDisplay:YES];
}
- (NSString *)accessibilityRole { return NSAccessibilityGroupRole; }
- (NSString *)accessibilityLabel { return batterySpoken(info); }
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s {
    return arrangeBattery(width,info,YES,figureWidth,MAX(1.0,s)).height;
}
- (void)drawRect:(NSRect)dirty {
    drawBatteryCard([self bounds]);
    drawBattery([self bounds],info,YES,figureWidth,textScale,rtl);
}
@end

// The whole row is one button, which opens the device's own settings.
@interface DeviceBatteryLink : LMBarButton {
    NSDictionary *info;
    CGFloat figureWidth, textScale;
}
- (void)configure:(NSDictionary *)dev figureWidth:(CGFloat)wide scale:(CGFloat)s;
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s;
- (NSString *)opens;
@end

@implementation DeviceBatteryLink
- (id)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) {
        textScale=1;
        [self setTitle:@""];
        [self setDrawsSelectedBackground:NO];
    }
    return self;
}
- (void)dealloc { [info release]; [super dealloc]; }
- (void)configure:(NSDictionary *)dev figureWidth:(CGFloat)wide scale:(CGFloat)s {
    [info release]; info=[dev retain];
    figureWidth=wide; textScale=MAX(1.0,s);
    [self setNeedsDisplay:YES];
}
- (NSString *)opens { return text(info,@"opens"); }
- (NSString *)accessibilityLabel { return batterySpoken(info); }
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s {
    return arrangeBattery(width,info,NO,figureWidth,MAX(1.0,s)).height;
}
- (void)lmCornerRadiiTopLeft:(CGFloat *)tl topRight:(CGFloat *)tr bottomRight:(CGFloat *)br bottomLeft:(CGFloat *)bl {
    *tl=*tr=*br=*bl=LMRadiusControl;
}
- (void)drawRect:(NSRect)area {
    palette=LMPaletteCurrent();
    drawBatteryCard([self bounds]);
    [super drawRect:area];  // the wash, the press and the focus ring. The title is empty
    drawBattery([self bounds],info,NO,figureWidth,textScale,LMViewIsRTL(self));
}
@end

@interface AssistantAccountRow : NSView {
    NSDictionary *provider;
    NSButton *primaryBtn, *secondaryBtn;
    CGFloat textScale;
    BOOL rtl;
}
- (void)configure:(NSDictionary *)prov primary:(NSButton *)pBtn secondary:(NSButton *)sBtn
            scale:(CGFloat)s rtl:(BOOL)rightToLeft;
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s;
- (void)layoutControls;
@end

@implementation AssistantAccountRow
- (BOOL)isFlipped { return YES; }
- (void)dealloc {
    [provider release];
    [super dealloc];
}
- (void)configure:(NSDictionary *)prov primary:(NSButton *)pBtn secondary:(NSButton *)sBtn
            scale:(CGFloat)s rtl:(BOOL)rightToLeft {
    [provider release]; provider=[prov retain];
    primaryBtn=pBtn; secondaryBtn=sBtn;
    textScale=MAX(1.0,s); rtl=rightToLeft;
    if (primaryBtn && [primaryBtn superview]!=self) [self addSubview:primaryBtn];
    if (secondaryBtn && [secondaryBtn superview]!=self) [self addSubview:secondaryBtn];
    for (NSView *sub in [[[self subviews] copy] autorelease]) {
        if (sub!=primaryBtn && sub!=secondaryBtn) [sub removeFromSuperview];
    }
    [self layoutControls];
    [self setNeedsDisplay:YES];
}
- (NSString *)accessibilityLabel {
    NSString *name=text(provider,@"name");
    NSString *statusLbl=text(provider,@"statusLabel");
    NSString *sub=text(provider,@"summarySubtitle");
    return [statusLbl length] ? [NSString stringWithFormat:@"%@, %@, %@",name,statusLbl,sub]
        : [NSString stringWithFormat:@"%@, %@",name,sub];
}
- (BOOL)isConnected {
    return number(provider,@"ready") || (number(provider,@"installed") && [text(provider,@"authState") isEqual:@"signed_in"]);
}
- (NSString *)detail {
    NSString *own=text(provider,@"summarySubtitle");
    if ([own length]) return own;
    return [self isConnected] ? @"Connected" : number(provider,@"installed") ? @"Installed · sign in once with your browser"
        : @"Not installed on this computer";
}
- (NSString *)badge { return field(provider,@"badge") ?: [self isConnected] ? @"Connected" : @""; }
- (CardRow)arrangeForWidth:(CGFloat)w {
    CGFloat first=cardButtonWidth(primaryBtn,88,textScale), second=cardButtonWidth(secondaryBtn,76,textScale);
    CardRow c=arrangeCard(w,LMSpace3+9+LMSpace3,first+(second ? second+LMSpace2 : 0),text(provider,@"name"),[self detail],
        cardBadgeSize([self badge],textScale),textScale);
    c.height+=cardButtonsExtra(c,w,first,second);
    return c;
}
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s { return [self arrangeForWidth:width].height; }
- (void)layoutControls {
    NSRect b=[self bounds];
    if (NSWidth(b)<10) return;
    placeCardButtons([self arrangeForWidth:NSWidth(b)],b,primaryBtn,cardButtonWidth(primaryBtn,88,textScale),
        secondaryBtn,cardButtonWidth(secondaryBtn,76,textScale),rtl);
}
- (void)setFrame:(NSRect)frame {
    [super setFrame:frame];
    [self layoutControls];
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [super resizeSubviewsWithOldSize:old];
    [self layoutControls];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    BOOL connected=[self isConnected];
    CardRow c=[self arrangeForWidth:NSWidth([self bounds])];
    drawCardWithDot(c,[self bounds],connected ? p.success : number(provider,@"installed") ? p.warning : p.outline,
        [self badge],connected ? p.success : p.accentText,textScale,rtl);
    drawCardWords(c,[self bounds],text(provider,@"name"),[self detail],p.muted,textScale,rtl);
}
@end

@interface ExternalMCPRow : NSView {
    NSDictionary *server;
    NSSwitch *toggleSwitch;
    NSButton *removeBtn;
    CGFloat textScale;
    BOOL rtl;
}
- (void)configure:(NSDictionary *)srv toggle:(NSSwitch *)sw remove:(NSButton *)rBtn
            scale:(CGFloat)s rtl:(BOOL)rightToLeft;
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s;
- (void)layoutControls;
@end

@implementation ExternalMCPRow
- (BOOL)isFlipped { return YES; }
- (void)dealloc {
    [server release];
    [super dealloc];
}
- (void)configure:(NSDictionary *)srv toggle:(NSSwitch *)sw remove:(NSButton *)rBtn
            scale:(CGFloat)s rtl:(BOOL)rightToLeft {
    [server release]; server=[srv retain];
    toggleSwitch=sw; removeBtn=rBtn;
    textScale=MAX(1.0,s); rtl=rightToLeft;
    if (toggleSwitch && [toggleSwitch superview]!=self) [self addSubview:toggleSwitch];
    if (removeBtn && [removeBtn superview]!=self) [self addSubview:removeBtn];
    for (NSView *sub in [[[self subviews] copy] autorelease]) {
        if (sub!=toggleSwitch && sub!=removeBtn) [sub removeFromSuperview];
    }
    [self layoutControls];
    [self setNeedsDisplay:YES];
}
- (NSString *)accessibilityLabel {
    NSString *name=text(server,@"name");
    BOOL enabled=number(server,@"enabled");
    BOOL avail=number(server,@"available");
    NSString *st=avail ? @"Ready" : @"Not found";
    NSString *cmd=text(server,@"commandSummary");
    return [NSString stringWithFormat:@"%@, %@, %@, %@",name ?: @"",st,enabled ? @"On" : @"Off",cmd ?: @""];
}
- (NSString *)detail { return [text(server,@"commandSummary") length] ? text(server,@"commandSummary") : text(server,@"command"); }
- (NSString *)badge { return number(server,@"available") ? @"Ready" : @"Not found"; }
- (CardRow)arrangeForWidth:(CGFloat)w {
    CGFloat remove=cardButtonWidth(removeBtn,76,textScale);
    return arrangeCard(w,LMSpace3+9+LMSpace3,LMSizeSwitchWidth+(remove ? remove+LMSpace3 : 0),text(server,@"name"),[self detail],
        cardBadgeSize([self badge],textScale),textScale);
}
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s { return [self arrangeForWidth:width].height; }
- (void)layoutControls {
    NSRect b=[self bounds];
    CGFloat w=NSWidth(b), remove=cardButtonWidth(removeBtn,76,textScale);
    if (w<10) return;
    CardRow c=[self arrangeForWidth:w];
    [removeBtn setFrame:LMLogicalRect(b,NSMakeRect(w-LMSpace3-remove,c.controlsY,remove,c.controlHeight),rtl)];
    CGFloat x=c.below ? LMSpace3 : w-LMSpace3-(remove ? remove+LMSpace3 : 0)-LMSizeSwitchWidth;
    [toggleSwitch setFrame:LMLogicalRect(b,NSMakeRect(x,c.controlsY+floor((c.controlHeight-LMSizeSwitchHeight)/2),
        LMSizeSwitchWidth,LMSizeSwitchHeight),rtl)];
}
- (void)setFrame:(NSRect)frame {
    [super setFrame:frame];
    [self layoutControls];
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [super resizeSubviewsWithOldSize:old];
    [self layoutControls];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    unsigned state=!number(server,@"enabled") ? p.outline : number(server,@"available") ? p.success : p.warning;
    CardRow c=[self arrangeForWidth:NSWidth([self bounds])];
    drawCardWithDot(c,[self bounds],state,[self badge],number(server,@"enabled") ? state : p.muted,textScale,rtl);
    drawCardWords(c,[self bounds],text(server,@"name"),[self detail],p.muted,textScale,rtl);
}
@end

// Repeated verbs such as Add and Cancel name their object to assistive technology.
@interface SettingsObjectButton : NSButton
@end
@implementation SettingsObjectButton
- (NSString *)accessibilityLabel { return [self toolTip] ?: [self title]; }
@end

// Disclosure header inside a grouped preference plate, paired with a trailing group switch.
@interface SelectionDisclosureButton : LMBarButton {
    NSString *groupTitle, *groupDetail;
    CGFloat textScale;
    BOOL expanded;
}
- (void)configureTitle:(NSString *)title detail:(NSString *)sub expanded:(BOOL)open scale:(CGFloat)sc;
- (CGFloat)preferredHeightForWidth:(CGFloat)width;
@end

@implementation SelectionDisclosureButton
- (id)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) {
        textScale=1.0;
        [self setTitle:@""];
        [self setDrawsSelectedBackground:NO];
    }
    return self;
}
- (void)dealloc { [groupTitle release]; [groupDetail release]; [super dealloc]; }
- (void)configureTitle:(NSString *)title detail:(NSString *)sub expanded:(BOOL)open scale:(CGFloat)sc {
    if (![groupTitle isEqual:title]) { [groupTitle release]; groupTitle=[title copy]; }
    if (![groupDetail isEqual:sub]) { [groupDetail release]; groupDetail=[sub copy]; }
    expanded=marked=open;
    textScale=MAX(1.0,sc);
    [self setToolTip:[sub length] ? [NSString stringWithFormat:@"%@ — %@",title ?: @"",sub] : title];
    [self setNeedsDisplay:YES];
}
- (void)lmCornerRadiiTopLeft:(CGFloat *)tl topRight:(CGFloat *)tr bottomRight:(CGFloat *)br bottomLeft:(CGFloat *)bl {
    *tl=*tr=*br=*bl=LMRadiusControl;
}
- (CGFloat)preferredHeightForWidth:(CGFloat)width {
    CGFloat indent=round(24*textScale), textW=MAX(40,width-indent-LMSpace2);
    NSFont *tf=LMFontWeight(LMTypeLabelSize*textScale,LMTypeMediumWeight);
    NSFont *df=LMFont(LMTypeCaptionSize*textScale,NO);
    CGFloat th=ceil([(groupTitle ?: @"") boundingRectWithSize:NSMakeSize(textW,CGFLOAT_MAX)
        options:NSStringDrawingUsesLineFragmentOrigin attributes:[NSDictionary dictionaryWithObject:tf forKey:NSFontAttributeName]].size.height)+LMSpace1;
    CGFloat dh=[groupDetail length] ? ceil([groupDetail boundingRectWithSize:NSMakeSize(textW,CGFLOAT_MAX)
        options:NSStringDrawingUsesLineFragmentOrigin attributes:[NSDictionary dictionaryWithObject:df forKey:NSFontAttributeName]].size.height)+2 : 0;
    return MAX(round(36*textScale),th+(dh>0 ? 2+dh : 0));
}
- (void)drawRect:(NSRect)area {
    LMPalette p=palette=LMPaletteCurrent();
    [super drawRect:area];
    BOOL rtl=LMViewIsRTL(self);
    NSRect b=[self bounds];
    CGFloat side=round(18*textScale), indent=round(24*textScale), textW=MAX(40,NSWidth(b)-indent-LMSpace2);
    NSFont *tf=LMFontWeight(LMTypeLabelSize*textScale,LMTypeMediumWeight);
    NSFont *df=LMFont(LMTypeCaptionSize*textScale,NO);
    NSMutableParagraphStyle *para=[[[NSParagraphStyle defaultParagraphStyle] mutableCopy] autorelease];
    [para setAlignment:rtl ? NSRightTextAlignment : NSLeftTextAlignment];
    [para setLineBreakMode:NSLineBreakByWordWrapping];
    NSDictionary *ta=[NSDictionary dictionaryWithObjectsAndKeys:tf,NSFontAttributeName,
        LMRawColor(p.ink),NSForegroundColorAttributeName,para,NSParagraphStyleAttributeName,nil];
    NSDictionary *da=[NSDictionary dictionaryWithObjectsAndKeys:df,NSFontAttributeName,
        LMRawColor(p.muted),NSForegroundColorAttributeName,para,NSParagraphStyleAttributeName,nil];
    CGFloat th=ceil([(groupTitle ?: @"") boundingRectWithSize:NSMakeSize(textW,CGFLOAT_MAX)
        options:NSStringDrawingUsesLineFragmentOrigin attributes:ta].size.height)+LMSpace1;
    CGFloat dh=[groupDetail length] ? ceil([groupDetail boundingRectWithSize:NSMakeSize(textW,CGFLOAT_MAX)
        options:NSStringDrawingUsesLineFragmentOrigin attributes:da].size.height)+2 : 0;
    CGFloat totalH=th+(dh>0 ? 2+dh : 0), topY=MAX(0,floor((NSHeight(b)-totalH)/2));
    NSRect chevBox=LMLogicalRect(b,NSMakeRect(0,topY+floor((th-side)/2),side,side),rtl);
    NSBezierPath *chev=[NSBezierPath bezierPath];
    [chev moveToPoint:NSMakePoint(7.5,5)];
    [chev lineToPoint:NSMakePoint(12.5,10)];
    [chev lineToPoint:NSMakePoint(7.5,15)];
    [chev transformUsingAffineTransform:lmIconTransform(chevBox,rtl,[self symbolProgress]*M_PI_2)];
    [chev setLineWidth:LMStrokeIcon*textScale];
    [chev setLineCapStyle:NSRoundLineCapStyle];
    [chev setLineJoinStyle:NSRoundLineJoinStyle];
    [LMRawColor(p.mutedStrong) setStroke];
    [chev stroke];
    [(groupTitle ?: @"") drawInRect:LMLogicalRect(b,NSMakeRect(indent,topY,textW,th),rtl) withAttributes:ta];
    if (dh>0) [groupDetail drawInRect:LMLogicalRect(b,NSMakeRect(indent,topY+th+2,textW,dh),rtl) withAttributes:da];
}
- (NSString *)accessibilityLabel {
    return [groupDetail length] ? [NSString stringWithFormat:@"%@, %@",groupTitle ?: @"",groupDetail] : (groupTitle ?: @"");
}
- (BOOL)accessibilityExpanded { return expanded; }
- (BOOL)accessibilitySelected { return NO; }
@end

@interface SelectionGroupRow : NSView {
    SelectionDisclosureButton *disclosure;
    NSSwitch *toggleSwitch;
    CGFloat textScale;
    BOOL rtl;
}
- (void)configureDisclosure:(SelectionDisclosureButton *)disc toggle:(NSSwitch *)sw scale:(CGFloat)sc rtl:(BOOL)rightToLeft;
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)sc;
- (void)layoutControls;
@end

@implementation SelectionGroupRow
- (BOOL)isFlipped { return YES; }
- (void)configureDisclosure:(SelectionDisclosureButton *)disc toggle:(NSSwitch *)sw scale:(CGFloat)sc rtl:(BOOL)rightToLeft {
    disclosure=disc; toggleSwitch=sw;
    textScale=MAX(1.0,sc); rtl=rightToLeft;
    if (disclosure && [disclosure superview]!=self) [self addSubview:disclosure];
    if (toggleSwitch && [toggleSwitch superview]!=self) [self addSubview:toggleSwitch];
    for (NSView *sub in [[[self subviews] copy] autorelease])
        if (sub!=disclosure && sub!=toggleSwitch) [sub removeFromSuperview];
    [self layoutControls];
    [self setNeedsDisplay:YES];
}
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)sc {
    CGFloat discW=MAX(60,width-LMSizeSwitchWidth-LMSpace3);
    return MAX(LMSizeControl,[disclosure preferredHeightForWidth:discW]);
}
- (void)layoutControls {
    NSRect b=[self bounds];
    CGFloat w=NSWidth(b), h=NSHeight(b);
    if (w<40) return;
    CGFloat discW=MAX(40,w-LMSizeSwitchWidth-LMSpace3);
    [disclosure setFrame:LMLogicalRect(b,NSMakeRect(0,0,discW,h),rtl)];
    NSRect swCell=LMLogicalRect(b,NSMakeRect(w-LMSizeSwitchWidth,floor((h-LMSizeSwitchHeight)/2),
        LMSizeSwitchWidth,LMSizeSwitchHeight),rtl);
    [toggleSwitch setFrame:NSInsetRect(swCell,-LMSpace1,-LMSpace1)];
}
- (void)setFrame:(NSRect)frame { [super setFrame:frame]; [self layoutControls]; }
- (void)resizeSubviewsWithOldSize:(NSSize)old { [super resizeSubviewsWithOldSize:old]; [self layoutControls]; }
@end

// One card for a printer, a waiting document or a discovered printer. `info` holds
// name, pill, status, severity, meta, supplies, document and busy (a spoken phrase).
enum { PrinterRowCompact = 440 };
@interface PrinterRow : NSView {
    NSDictionary *info;
    NSView *action; // subview
    LMLoadingIndicator *spinner;
    CGFloat textScale;
    BOOL rtl;
    NSRect actionRect, spinnerRect;
}
- (void)configure:(NSDictionary *)entry action:(NSView *)control scale:(CGFloat)s rtl:(BOOL)rightToLeft;
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s;
@end

@implementation PrinterRow
- (BOOL)isFlipped { return YES; }
- (id)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) {
        textScale=1;
        spinner=[[[LMLoadingIndicator alloc] initWithFrame:NSMakeRect(0,0,LMSizeLoading,LMSizeLoading)] autorelease];
        [spinner setActive:NO];
        [self addSubview:spinner];
    }
    return self;
}
- (void)dealloc { [info release]; [super dealloc]; }
- (NSString *)supplyLevel:(NSDictionary *)supply {
    return [pct(number(supply,@"level")) stringByAppendingString:number(supply,@"low") ? @" · Low" : @""];
}
- (NSString *)accessibilityLabel {
    NSMutableArray *parts=[NSMutableArray array];
    for (NSString *key in words(@"name|pill|status|busy|meta"))
        if ([text(info,key) length]) [parts addObject:text(info,key)];
    for (NSDictionary *supply in field(info,@"supplies"))
        [parts addObject:[NSString stringWithFormat:@"%@ %@",text(supply,@"name"),[self supplyLevel:supply]]];
    return [parts componentsJoinedByString:@", "];
}
- (void)drawText:(NSString *)s in:(NSRect)r font:(NSFont *)font color:(unsigned)color trailing:(BOOL)trailing {
    // Leave slack so a label that measured exactly to fit never wraps.
    if (!trailing) r.size.width+=LMSpace1;
    else { r.origin.x-=LMSpace1; r.size.width+=LMSpace1; }
    aboutDrawWrapped(s,LMLogicalRect([self bounds],r,rtl),font,LMRawColor(color),
        rtl!=trailing ? NSRightTextAlignment : NSLeftTextAlignment);
}
// Measure, place and paint with the same numbers. Frames are logical (leading = left).
- (CGFloat)arrange:(CGFloat)w paint:(BOOL)paint {
    LMPalette p=LMPaletteCurrent();
    NSRect b=NSMakeRect(0,0,w,1);
    NSFont *bold=LMFont(LMTypeLabelSize*textScale,YES), *caption=LMFont(LMTypeCaptionSize*textScale,NO);
    NSDictionary *boldAttrs=[NSDictionary dictionaryWithObject:bold forKey:NSFontAttributeName];
    NSDictionary *captionAttrs=[NSDictionary dictionaryWithObject:caption forKey:NSFontAttributeName];
    CGFloat line=ceil(LMTypeLabelHeight*textScale), small=ceil(LMTypeCaptionHeight*textScale);
    CGFloat pad=LMSpace3, x=pad+LMSizeRow+LMSpace3, right=w-pad;
    BOOL compact=w<PrinterRowCompact*textScale;
    NSSize control=NSMakeSize(0,MAX(LMSizeControl,line+LMSpace3));
    if ([action isKindOfClass:[LMSplitButton class]]) control.width=[(LMSplitButton *)action fittingSize].width;
    else if (action) control.width=ceil([[(NSButton *)action font] widthOfString:[(NSButton *)action title]])+LMSpace7;
    if (action && !compact) right-=control.width+LMSpace3;
    CGFloat tw=MAX(LMSizeTarget,right-x), y=pad;

    if (paint) {
        NSRect chip=LMLogicalRect(b,NSMakeRect(pad,y,LMSizeRow,LMSizeRow),rtl);
        [LMRawColor(p.surfaceAltBg) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:chip xRadius:LMRadiusControl yRadius:LMRadiusControl] fill];
        NSRect icon=NSInsetRect(chip,(LMSizeRow-LMSizeIcon)/2,(LMSizeRow-LMSizeIcon)/2);
        if (number(info,@"document")) LMDrawIcon(LMIconDocument,icon,LMRawColor(p.muted),rtl);
        else drawCategory(18,NSMinX(icon),NSMinY(icon),p.muted);
    }

    // Name, pill and pending indicator share one line, so none of them changes the height.
    NSString *pill=text(info,@"pill");
    CGFloat pillW=[pill length] ? ceil([caption widthOfString:pill])+LMSpace4 : 0;
    CGFloat nameW=tw-(pillW ? pillW+LMSpace2 : 0)-([text(info,@"busy") length] ? LMSizeLoading+LMSpace2 : 0);
    NSString *full=text(info,@"name"), *name=LMFit(full,nameW,boldAttrs);
    CGFloat nameEnd=x+ceil([name sizeWithAttributes:boldAttrs].width);
    spinnerRect=NSMakeRect(right-LMSizeLoading,y+floor((line-LMSizeLoading)/2),LMSizeLoading,LMSizeLoading);
    if (paint) {
        [self drawText:name in:NSMakeRect(x,y,nameEnd-x,line) font:bold color:p.ink trailing:NO];
        if (pillW) {
            NSRect r=NSMakeRect(nameEnd+LMSpace2,y,pillW,small+LMStrokeFocus);
            [LMRawColor(p.accentSoft) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:LMLogicalRect(b,r,rtl) xRadius:NSHeight(r)/2 yRadius:NSHeight(r)/2] fill];
            [self drawText:pill in:NSMakeRect(NSMinX(r)+LMSpace2,y+LMStrokeRule,pillW-LMSpace4,small) font:caption color:p.accentText trailing:NO];
        }
    } else [self setToolTip:[name isEqual:full] ? nil : full];
    y+=line;

    NSString *status=text(info,@"status"), *severity=text(info,@"severity"), *meta=text(info,@"meta");
    if ([status length]) {
        CGFloat mark=[severity length] ? small : 0;
        unsigned ink=[severity isEqual:@"error"] ? p.critical : mark ? p.warning : p.muted;
        CGFloat h=MAX(small,aboutTextHeight(status,caption,tw-mark));
        if (paint) {
            if (mark) {
                NSRect r=LMLogicalRect(b,NSMakeRect(x,y,small-LMSpace1,small-LMSpace1),rtl);
                NSBezierPath *sign=[NSBezierPath bezierPath];
                [sign moveToPoint:NSMakePoint(NSMidX(r),NSMinY(r)+LMStrokeRule)];
                [sign lineToPoint:NSMakePoint(NSMaxX(r)-LMStrokeRule,NSMaxY(r)-LMStrokeRule)];
                [sign lineToPoint:NSMakePoint(NSMinX(r)+LMStrokeRule,NSMaxY(r)-LMStrokeRule)];
                [sign closePath]; [sign setLineJoinStyle:NSRoundLineJoinStyle];
                [LMRawColor(ink) set]; [sign fill]; [sign stroke];
                drawCategoryLine(NSMidX(r),NSMinY(r)+NSHeight(r)*.4,NSMidX(r),NSMinY(r)+NSHeight(r)*.65,LMRawColor(p.controlBg),LMStrokeRule);
                drawCategoryLine(NSMidX(r),NSMinY(r)+NSHeight(r)*.85,NSMidX(r),NSMinY(r)+NSHeight(r)*.86,LMRawColor(p.controlBg),LMStrokeRule);
            }
            [self drawText:status in:NSMakeRect(x+mark,y,tw-mark,h+LMSpace1) font:caption color:ink trailing:NO];
        }
        y+=h;
    }
    if ([meta length]) {
        if (paint) [self drawText:LMFit(meta,tw,captionAttrs) in:NSMakeRect(x,y,tw,small) font:caption color:p.muted trailing:NO];
        y+=small;
    }
    y=MAX(y,pad+LMSizeRow);
    if (action && !compact) {
        y=MAX(y,pad+control.height);
        actionRect=NSMakeRect(w-pad-control.width,floor((y+pad-control.height)/2),control.width,control.height);
    }

    NSArray *supplies=field(info,@"supplies");
    if ([supplies count]) {
        CGFloat cell=0, lead=compact ? pad : x, space=w-pad-lead;
        for (NSDictionary *supply in supplies)
            cell=MAX(cell,ceil([caption widthOfString:text(supply,@"name")]+[caption widthOfString:[self supplyLevel:supply]])+LMSpace3);
        NSUInteger count=[supplies count], cols=MAX(1,MIN(count,(NSUInteger)floor((space+LMSpace4)/(cell+LMSpace4))));
        CGFloat width=MIN(LMLayoutNavigationMin*textScale,floor((space-(cols-1)*LMSpace4)/cols));
        CGFloat height=small+LMSpace1+LMSpace2;
        y+=LMSpace3;
        for (NSUInteger i=0;i<count && paint;i++) {
            NSDictionary *supply=[supplies objectAtIndex:i];
            CGFloat cx=lead+(i%cols)*(width+LMSpace4), cy=y+(i/cols)*(height+LMSpace3);
            NSString *level=[self supplyLevel:supply];
            CGFloat levelW=ceil([caption widthOfString:level]);
            [self drawText:LMFit(text(supply,@"name"),width-levelW-LMSpace2,captionAttrs) in:NSMakeRect(cx,cy,width-levelW-LMSpace2,small)
                font:caption color:p.muted trailing:NO];
            [self drawText:level in:NSMakeRect(cx+width-levelW,cy,levelW,small) font:caption
                color:number(supply,@"low") ? p.warning : p.ink trailing:YES];
            NSRect bar=NSMakeRect(cx,cy+small+LMSpace1,width,LMSpace2);
            [LMRawColor(p.track) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:LMLogicalRect(b,bar,rtl) xRadius:LMSpace1 yRadius:LMSpace1] fill];
            CGFloat fraction=MAX(0,MIN(100,number(supply,@"level")))/100.;
            if (fraction<=0) continue;
            unsigned color=p.muted;
            sscanf([text(supply,@"color") UTF8String],"#%6x",&color);
            bar.size.width=MAX(LMSpace2,round(width*fraction));
            // The outline keeps white on Light and black on Dark visible.
            NSBezierPath *fill=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(LMLogicalRect(b,bar,rtl),.5,.5) xRadius:LMSpace1 yRadius:LMSpace1];
            [LMRawColor(color) setFill]; [fill fill];
            [LMRawColor(LMEnsureContrast(color,p.track,p.dark,3)) setStroke];
            [fill setLineWidth:LMStrokeRule]; [fill stroke];
        }
        y+=((count+cols-1)/cols)*(height+LMSpace3)-LMSpace3;
    }
    if (action && compact) {
        y+=LMSpace3;
        actionRect=NSMakeRect(pad,y,w-2*pad,control.height);
        y+=control.height;
    }
    return y+pad;
}
- (void)layoutControls {
    if (NSWidth([self bounds])<LMSizeTarget) return;
    [self arrange:NSWidth([self bounds]) paint:NO];
    [action setFrame:LMLogicalRect([self bounds],actionRect,rtl)];
    [spinner setFrame:LMLogicalRect([self bounds],spinnerRect,rtl)];
    [self setNeedsDisplay:YES];
}
- (void)configure:(NSDictionary *)entry action:(NSView *)control scale:(CGFloat)s rtl:(BOOL)rightToLeft {
    [info release]; info=[entry retain];
    textScale=MAX(1.0,s); rtl=rightToLeft;
    if (action!=control) { [action removeFromSuperview]; action=control; }
    if (action && [action superview]!=self) [self addSubview:action];
    [(NSButton *)action setFont:LMFont(LMTypeLabelSize*textScale,NO)];
    NSString *busy=text(info,@"busy");
    if ([busy length]) [spinner setLabel:[NSString stringWithFormat:@"%@, %@",text(info,@"name"),busy]];
    [spinner setWorkingDelayed:[busy length]>0];
    [self layoutControls];
}
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s { return [self arrange:width paint:NO]; }
- (void)setFrame:(NSRect)frame { [super setFrame:frame]; [self layoutControls]; }
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    NSBezierPath *card=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect([self bounds],.5,.5) xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [LMRawColor(p.controlBg) setFill]; [card fill];
    [LMRawColor(p.border) setStroke]; [card setLineWidth:LMStrokeRule]; [card stroke];
    [self arrange:NSWidth([self bounds]) paint:YES];
}
@end

@class DisplaySheet;

typedef enum {
    InputVisualMouseLeft,
    InputVisualMouseRight,
    InputVisualPadLeft,
    InputVisualPadRight,
    InputVisualClickTwoFinger,
    InputVisualClickCorner,
    InputVisualScrollTwoFinger,
    InputVisualScrollEdge,
    InputVisualScrollTraditional,
    InputVisualScrollNatural,
    InputVisualSwipeUp, InputVisualSwipeDown,
    InputVisualSpread, InputVisualPinch,
    InputVisualWorkspaces, InputVisualHistory
} InputVisualKind;

@interface InputDeviceSegments : LMSegments {
    int layoutMode;
    CGFloat cachedScale;
}
- (id)initWithTarget:(id)target action:(SEL)action;
- (CGFloat)configureForWidth:(CGFloat)width scale:(CGFloat)s selected:(int)sel;
- (BOOL)isIconOnly;
@end

@interface InputVisualCard : NSButton {
@public
    InputVisualKind kind;
    BOOL touchpadMode;
    NSString *settingKey, *captionText;
    int optionValue;
    InputVisualCard *peerCard;
    LMControlMotion motion;
    NSTrackingRectTag tracking;
    BOOL hovered, pressed, animating;
    NSTimeInterval animStart, frameRequested;
    CGFloat textScale;
}
- (void)configureKind:(InputVisualKind)k title:(NSString *)t caption:(NSString *)cap
                  key:(NSString *)key value:(int)val selected:(BOOL)sel
             touchpad:(BOOL)isPad scale:(CGFloat)s;
- (void)startDemo;
@end

@interface PointingStickHeroView : NSView {
    CGFloat textScale;
    BOOL rtl;
}
- (void)configureScale:(CGFloat)s rtl:(BOOL)rightToLeft;
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s;
@end

@interface UserProfileHero : NSView {
    NSDictionary *profile;
    NSImage *avatarImage;
    NSImage *scaledAvatar;
    int cachedAvatarSide, cachedAvatarRadius;
    NSString *cachedPhotoB64;
    CGFloat textScale;
    BOOL rtl;
}
- (void)configure:(NSDictionary *)info scale:(CGFloat)s rtl:(BOOL)rightToLeft;
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s;
@end

@interface UsersAvatarGallery : LMRowList {
    SettingsView *owner;
    NSArray *items;
    NSMutableDictionary *thumbCache;
    NSString *selectedPath;
    int columns, cursor, hoveredIndex;
    CGFloat tileSide, tileHeight, pad;
    CGFloat textScale;
    BOOL enabled;
    NSTrackingRectTag tracking;
}
- (void)configureOwner:(SettingsView *)view enabled:(BOOL)en hasPhoto:(BOOL)hasPhoto scale:(CGFloat)s;
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s;
- (void)clearSelection;
@end

@interface WallpaperHeroRow : NSView {
    NSString *wallpaperPath;
    NSImage *previewImage;
    NSString *cachedPreviewKey;
    NSButton *browseBtn;
    CGFloat textScale;
    BOOL rtl;
}
- (void)configure:(NSString *)wall button:(NSButton *)btn scale:(CGFloat)s rtl:(BOOL)rightToLeft;
- (void)readPreview;
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s;
@end

// Why a change that needs an administrator did not happen. It follows what was not changed and what it still is.
static NSString *refusalReason(NSString *result, NSString *unavailable) {
    return [result isEqual:@"denied"] ? @" Changing it needs an administrator’s password." :
        [result isEqual:@"no-agent"] ? @" This session has no way to ask for an administrator’s password." :
        [result isEqual:@"unavailable"] ? unavailable : @" Try again.";
}

#include "NativePassword.inc"
#include "SettingsPenTrial.inc"
#include "NativePairing.inc"

@class BackupDriveCard;
@class BackupHealthView;

@interface SettingsView : NSView <NSTextFieldDelegate, LMSplitButtonMenuProvider, LMFormSheetValidator, PasswordChangeOwner, PairingPromptOwner> {
    NSDictionary *state;
    NSArray *colors;
    SidebarRow visible[PageCount+MatchCount];
    int visibleCount, selected, sidebarHeight, originalPage, originalTab, originalActionsTab;
    CGFloat scale;
    BOOL compact, detail, filtering, rtl, originalBrowsing, originalBrowsingHF;
    NSPoint savedScroll, savedList;
    LMPreferences *form;
    SettingsList *list;
    LMPreferenceLabel *status, *caption;
    NSButton *back;
    LMBarButton *historyBackButton, *historyForwardButton;
    NSMutableArray *historyBack, *historyForward;
    NSString *renderedQuery;
    NSDictionary *restoringLocation;
    BOOL editingNavigationQuery;
    NSMutableDictionary *controls, *nextControls;
    NSMutableArray *order;
    NSString *accountID;
    // What rows say (HIG: What a row says). A sentence that answers one control goes under that control's row.
    NSString *acting, *asker;       // the control whose action is running, and the last one that ran
    NSMutableDictionary *askedBy;   // request → the control that sent it last
    NSArray *answered;              // control, words, error: what Settings itself answered the last action with
    NSMutableSet *spoken, *placed;  // rows that spoke on this visit, and the sentences under rows now
    NSColorPanel *accentPanel;
    BOOL syncingAccent;
    NSArray *decision;
    PasswordChange *passwordChange;

    NSMutableDictionary *draft;
    NSString *formError;
    int formProtocol, lastAdded;
    BOOL adding;
    NSMutableData *pending;
    NSTextField *profileName, *profileEmail, *search, *password, *defaultsFilter;
    NSTextField *acpNameField, *acpCmdField, *acpArgsField, *assistantCustomFolderField;
    NSTextField *mcpSrvNameField, *mcpSrvCmdField, *mcpSrvArgsField;
    NSTextField *hfSearchField;
    BOOL showAllFileTypes, addingCustomAgent, browsingHF, lastBrowsingHF, showMoreStarters;
    NSString *hfFilter;
    NSMutableSet *openModelDetails;
    NSMutableDictionary *hfSelectedQuant;
    LMSegments *hfFilterTabs;
    LMLabeledField *custom;
    NSString *joining;      // the network whose password is being asked for
    BOOL sawNetworks;       // this visit to Network has looked for them
    BOOL firewallAdvanced, firewallDiagnostics, firewallPageSeen;
    NSUInteger firewallAppsExtra;
    LMFormSheet *firewallForm;
    NSDictionary *firewallReviewRequest;
    NSString *firewallFormNetwork;
    LMScrollView *sidebar, *content, *feedback;
    LMLoadingIndicator *busyIndicator;
    int page, tab, actionsTab, lastPage, lastTab;   // tab is Input Devices' own, actionsTab Actions & AI's
    // The power source whose rules are shown. -1 follows the one in use.
    int ruleSource;
    BOOL browsing, lastBrowsing, waitingForMenu, opened;
    NSScrollView *galleryScroll;
    WallpaperGrid *grid;
    DisplayArrangement *arrangement;
    NSString *displayFocus;
    NSButton *undoLayout;
    SystemAboutHero *aboutHero;
    SystemStorageBar *aboutStorageBar;
    InputDeviceSegments *deviceTabs;
    LMSegments *actionsTabs;
    BOOL actionsTabsAsMenu;
    AgentUsageClock *usageClock;
    NSMutableSet *usageOpen;            // agents whose every limit is shown
    NSDictionary *usage;                // what is left of each agent's limits, held to what can be shown (usageClean)
    NSDictionary *usageOffer;           // the agent whose early reset is being confirmed, as the question showed it
    PointingStickHeroView *stickHero;
    UserProfileHero *userHero;
    UsersAvatarGallery *userGallery;
    NSString *folioChoice, *folioImport;
    NSMutableDictionary *folioEdit;
    NSWindow *folioTryPanel;
    NSTextField *folioTryMessage;
    NSMutableArray *versions;
    NSMutableSet *studioLocks;
    NSArray *studioIdeas;
    NSString *studioPrompt, *lastEdit;
    NSInteger studioMode, studioModel, studioRevision, versionIndex;
    BOOL studioConsent, studioImages, studioKeeping, studioUsed;
    int folioRevision, folioPage;
    LMSegments *folioTabs;
    BOOL folioMenu;
    NSString *folioPicker;
    BOOL folioDark, folioRequested, folioSharing, folioPermission;
    WallpaperHeroRow *wallpaperHero;
    LMPeakMeter *sourceMeter;
    LMPreferenceRow *aboutHeroRow, *aboutStorageRow, *backupsHealthRow;
    BackupDriveCard *backupsCard;
    BackupHealthView *backupsHealth;
    LMFormSheet *backupsSetupForm;
    NSDictionary *backupsPendingSetup;
    LMPreferenceRow *deviceTabsRow, *stickHeroRow, *userHeroRow, *userGalleryRow, *wallpaperHeroRow, *arrangementRow;
    NSMutableArray *cardRows, *platedGroupRows;
    NSMutableSet *openActionGroups;
    NSSet *addressKnown;
    BOOL addressBusy;
    BOOL editingPlace;
    NSString *placeSeen;    // My place as last drawn, so a typed town is kept until it is found
    LMPlaces *places;               // The table of towns, read when a time zone is first asked for
    LMPlaceOptions *zoneOptions;    // What the time zone sheet lists
    LMPreferenceLabel *zoneValue;   // The time zone row's value, while the page shows it
    NSDictionary *formatRows;       // A locale for each kind of format by country: the installer's table
    LMPreferenceLabel *formatsValue;    // The formats row's value, while the page shows it
    NSArray *formatOptions;         // What the formats sheet lists while nothing is typed
    LMPreferenceLabel *reportValue; // The hardware report row's value, while the page shows one
    LMFormSheet *problemForm;       // The problem report form sheet while it is open
    BOOL waitingForProblemDraft;    // Waiting for the scrubbed problem report draft to review
    LMPreferenceLabel *computerValue;   // The computer name row's value, while the page shows it
    NSTimer *minute;                // Turns that row's clock, and the sheet's
    DisplaySheet *sheet;
    PairingPrompt *pairingSheet;
    BOOL pairingAnswered;
    int lastPairingId;
    NSString *lastPairingSource;
    NSMutableDictionary *shortcutEdit;
    NSString *firstShortcut;
    BOOL recording;

}
- (BOOL)usageIsSame:(NSDictionary *)next reading:(NSDictionary *)fresh;
- (BOOL)captureShortcut:(NSEvent *)event;
- (void)closeShortcutEdit;
- (void)returnToShortcuts;
- (void)shortcutAction:(NSString *)key;
- (void)shortcutPage;
- (void)focusControl:(NSView *)control;
- (NSDictionary *)shortcutMap;
- (NSButton *)button:(NSString *)name about:(NSString *)whole key:(NSString *)key;
- (NSArray *)providersForActionGroup:(NSString *)gid;
- (void)writeTestSnapshot;
- (void)watchUsage;
- (void)answer:(NSString *)words error:(BOOL)error;
- (void)leaveUsage;
- (NSString *)message;
- (void)send:(NSString *)key value:(id)value;
- (void)send:(NSString *)key value:(id)value from:(NSString *)control;
- (void)act:(NSControl *)sender key:(NSString *)key;
- (void)sample:(NSString *)sample face:(NSString *)face size:(int)size;
- (BOOL)folioTryIsActive;
- (void)raiseFolioTry;
- (void)syncFolioTry;
- (BOOL)studioCommand:(NSString *)key sender:(NSControl *)sender;
- (BOOL)editingStudio;
- (void)folioAction:(NSString *)key control:(NSControl *)sender;
- (void)editFolioDark:(BOOL)dark focus:(NSPoint)point;
- (void)folioUpdate:(NSString *)key value:(id)value;
- (void)placeNotes;
- (NSString *)wallpaper;
- (void)drawPane:(NSView *)pane;
- (NSRect)rectForRow:(NSUInteger)i;
- (NSString *)rowName:(NSUInteger)i;
- (BOOL)select:(NSUInteger)i open:(BOOL)open;
- (void)goBack:(id)sender;
- (void)applyUpdates;
- (void)openWindow;
- (DisplaySheet *)displaySheet;
- (void)search;
- (NSString *)historyTitle:(NSInteger)direction;
- (BOOL)handleSearchKey:(NSEvent *)event;
- (BOOL)canReverse:(NSString *)key;
- (void)buildPage;
- (void)rememberLocation;
- (void)filterForSearchChange:(BOOL)changed;
- (NSString *)ruleSourceKey;
- (void)render;
- (BOOL)byTouch;
- (int *)tabRef;
- (void)submitAccount;
- (void)accountAction:(NSString *)key sender:(NSControl *)sender;
- (NSRect)rowRect:(NSView *)view;
- (void)printerAction:(NSString *)key sender:(NSControl *)sender;
- (void)settleAddress;
- (NSString *)timeZoneNote;
- (void)timeZoneRow;
- (NSString *)formatsNote;
- (NSString *)formatsSummary;
- (void)formatsRow;
- (void)changeFormats;
- (NSArray *)formatOptionsFor:(NSString *)typed;
- (void)formatsChosen:(LMOptionSheet *)asked;
- (void)turnMinute;
- (void)connectionDetails;
- (void)deviceBatteryList:(BOOL)live;
- (void)openDeviceSettings:(NSString *)opens;
- (void)wifiAction:(NSString *)action;
- (void)firewallPage;
- (void)firewallAction:(NSString *)key sender:(NSControl *)sender;
- (BOOL)firewallAccepts:(NSString *)value key:(NSString *)key;
- (BOOL)firewallFormMayClose;
- (void)firewallPlaceNotes:(NSMutableSet *)now;
- (void)firewallReview:(NSString *)title reason:(NSString *)reason confirm:(NSString *)verb
               request:(NSDictionary *)request from:(NSString *)source;
- (void)changeTimeZone;
- (void)hardwareReportRows;
- (void)reviewHardwareReport;
- (void)reportProblem:(id)sender;
- (void)presentProblemDraft;
- (void)reviewCrashReports;
- (void)reviewUsagePulse:(id)sender;
- (NSString *)computerNameNote;
- (void)computerNameRow;
- (void)changeComputerName;
- (void)changePassword;
- (void)zoneChosen:(LMOptionSheet *)asked;
- (void)takePhoto;
- (void)cropChosenPhoto:(NSString *)chosenPath;
- (void)flushPendingProfileEdits;
@end

static void drawInputDeviceGlyphInRect(int idx, NSRect rect, NSColor *ink) {
    if (NSIsEmptyRect(rect)) return;
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *xf=[NSAffineTransform transform];
    [xf translateXBy:NSMinX(rect) yBy:NSMinY(rect)];
    [xf scaleXBy:NSWidth(rect)/18.0 yBy:NSHeight(rect)/18.0];
    [xf concat];
    [ink setStroke];
    [ink setFill];
    NSBezierPath *p=[NSBezierPath bezierPath];
    [p setLineWidth:1.45];
    [p setLineCapStyle:NSRoundLineCapStyle];
    [p setLineJoinStyle:NSRoundLineJoinStyle];
    switch (idx) {
        case 0: { // Keyboard
            [p appendBezierPathWithRoundedRect:NSMakeRect(1.5,3.8,15.0,10.4) xRadius:2.0 yRadius:2.0];
            [p stroke];
            CGFloat xs[]={4.2,7.4,10.6,13.8};
            for (int i=0;i<4;i++) {
                [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(xs[i]-0.75,6.3,1.5,1.5)] fill];
                [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(xs[i]-0.7,8.7,1.4,1.4)] fill];
            }
            NSBezierPath *bar=[NSBezierPath bezierPath];
            [bar setLineWidth:1.45]; [bar setLineCapStyle:NSRoundLineCapStyle];
            [bar moveToPoint:NSMakePoint(5.4,11.6)];
            [bar lineToPoint:NSMakePoint(12.6,11.6)];
            [bar stroke];
            break;
        }
        case 1: { // Mouse
            [p appendBezierPathWithRoundedRect:NSMakeRect(4.3,1.8,9.4,14.4) xRadius:4.7 yRadius:4.7];
            [p moveToPoint:NSMakePoint(9.0,2.2)];
            [p lineToPoint:NSMakePoint(9.0,7.2)];
            [p moveToPoint:NSMakePoint(4.6,7.4)];
            [p lineToPoint:NSMakePoint(13.4,7.4)];
            [p stroke];
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(8.2,4.0,1.6,2.4) xRadius:0.8 yRadius:0.8] fill];
            break;
        }
        case 2: { // Touchpad
            [p appendBezierPathWithRoundedRect:NSMakeRect(1.8,3.2,14.4,11.6) xRadius:2.2 yRadius:2.2];
            [p moveToPoint:NSMakePoint(2.2,11.2)];
            [p lineToPoint:NSMakePoint(15.8,11.2)];
            [p moveToPoint:NSMakePoint(9.0,11.2)];
            [p lineToPoint:NSMakePoint(9.0,14.5)];
            [p stroke];
            break;
        }
        case 3: { // Pointing Stick (TrackPoint dome + 3 top buttons)
            [p appendBezierPathWithOvalInRect:NSMakeRect(5.2,3.0,7.6,7.6)];
            [p stroke];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(8.1,5.9,1.8,1.8)] fill];
            CGFloat d=2.1;
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(9.0-0.55,6.8-d-0.55,1.1,1.1)] fill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(9.0-0.55,6.8+d-0.55,1.1,1.1)] fill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(9.0-d-0.55,6.8-0.55,1.1,1.1)] fill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(9.0+d-0.55,6.8-0.55,1.1,1.1)] fill];
            NSBezierPath *btns=[NSBezierPath bezierPath];
            [btns setLineWidth:1.35]; [btns setLineCapStyle:NSRoundLineCapStyle];
            [btns appendBezierPathWithRoundedRect:NSMakeRect(2.2,12.4,13.6,3.2) xRadius:1.2 yRadius:1.2];
            [btns moveToPoint:NSMakePoint(6.7,12.5)]; [btns lineToPoint:NSMakePoint(6.7,15.5)];
            [btns moveToPoint:NSMakePoint(11.3,12.5)]; [btns lineToPoint:NSMakePoint(11.3,15.5)];
            [btns stroke];
            break;
        }
        case 4: { // Dictation microphone
            [p appendBezierPathWithRoundedRect:NSMakeRect(6.6,2.0,4.8,8.0) xRadius:2.4 yRadius:2.4];
            [p appendBezierPathWithArcWithCenter:NSMakePoint(9.0,7.6) radius:4.6 startAngle:0 endAngle:180 clockwise:NO];
            [p moveToPoint:NSMakePoint(9.0,12.2)]; [p lineToPoint:NSMakePoint(9.0,15.6)];
            [p moveToPoint:NSMakePoint(6.2,15.6)]; [p lineToPoint:NSMakePoint(11.8,15.6)];
            [p stroke];
            break;
        }
        case 5: { // Touchscreen (display frame + touch ripple + finger tap)
            [p appendBezierPathWithRoundedRect:NSMakeRect(2.0,2.4,14.0,10.2) xRadius:1.8 yRadius:1.8];
            [p appendBezierPathWithArcWithCenter:NSMakePoint(9.0,7.8) radius:2.6 startAngle:20 endAngle:160 clockwise:NO];
            [p moveToPoint:NSMakePoint(9.0,7.8)]; [p lineToPoint:NSMakePoint(9.0,15.8)];
            [p moveToPoint:NSMakePoint(6.8,15.8)]; [p lineToPoint:NSMakePoint(11.2,15.8)];
            [p stroke];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(7.9,6.7,2.2,2.2)] fill];
            break;
        }
        default: { // Stylus (angled active pen with collar & precision nib)
            [p moveToPoint:NSMakePoint(3.0,15.0)];
            [p lineToPoint:NSMakePoint(3.8,11.2)];
            [p lineToPoint:NSMakePoint(11.8,3.2)];
            [p lineToPoint:NSMakePoint(14.8,6.2)];
            [p lineToPoint:NSMakePoint(6.8,14.2)];
            [p closePath];
            [p stroke];
            NSBezierPath *collar=[NSBezierPath bezierPath];
            [collar setLineWidth:1.3];
            [collar moveToPoint:NSMakePoint(9.8,5.2)];
            [collar lineToPoint:NSMakePoint(12.8,8.2)];
            [collar stroke];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(2.4,14.2,1.4,1.4)] fill];
            break;
        }
    }
    [NSGraphicsContext restoreGraphicsState];
}

@implementation InputDeviceSegments
- (id)initWithTarget:(id)target action:(SEL)action {
    NSArray *labels=words(@"Keyboard|Mouse|Touchpad|Pointing Stick|Dictation|Touchscreen|Stylus");
    if ((self=[super initWithFrame:NSZeroRect labels:labels target:target action:action])) {
        layoutMode=-1;
        [self setEqualWidths:NO];
        [self setSymbolSize:17.0 aboveTitle:NO];
    }
    return self;
}
- (BOOL)isIconOnly { return layoutMode==2; }
- (void)drawSymbolAtIndex:(NSInteger)index inRect:(NSRect)rect color:(NSColor *)color {
    drawInputDeviceGlyphInRect((int)index,rect,color);
}
- (void)setSelectedIndex:(NSInteger)index {
    [super setSelectedIndex:index];
    NSArray *fullTitles=words(@"Keyboard|Mouse|Touchpad|Pointing Stick|Dictation|Touchscreen|Stylus");
    NSArray *shortTitles=words(@"Keyboard|Mouse|Touchpad|Stick|Dictation|Touch|Stylus");
    LMPalette pal=LMPaletteCurrent();
    for (NSInteger i=0;i<7 && i<(NSInteger)[[self subviews] count];i++) {
        LMSegmentButton *btn=(LMSegmentButton *)[self buttonAtIndex:i];
        NSString *shown=layoutMode==0 ? [fullTitles objectAtIndex:(NSUInteger)i]
            : (layoutMode==1 ? [shortTitles objectAtIndex:(NSUInteger)i] : @"");
        [btn configure:[fullTitles objectAtIndex:(NSUInteger)i] label:shown selected:(i==selected) palette:pal];
    }
}
- (CGFloat)configureForWidth:(CGFloat)width scale:(CGFloat)s selected:(int)sel {
    CGFloat sc=MAX(1.0,s);
    CGFloat share=[self visibleCount]/5.0; // Fewer devices keep their full names in a narrower window.
    CGFloat singleLineMin=[self visibleCount]>=7 ? 790.0 : ([self visibleCount]>=6 ? 700.0 : 512.0*share);
    int nextMode=(width>=round(singleLineMin*sc)) ? 0 : (width>=round(356*share*sc) ? 1 : 2);
    NSArray *fullTitles=words(@"Keyboard|Mouse|Touchpad|Pointing Stick|Dictation|Touchscreen|Stylus");
    NSArray *shortTitles=words(@"Keyboard|Mouse|Touchpad|Stick|Dictation|Touch|Stylus");
    if (nextMode!=layoutMode || fabs(sc-cachedScale)>0.01) {
        layoutMode=nextMode;
        cachedScale=sc;
        [self setEqualWidths:(layoutMode==2)];
        CGFloat iconSide=round((layoutMode==2 ? 19.0 : 17.0)*MIN(sc,1.35));
        [self setSymbolSize:iconSide aboveTitle:(layoutMode==1)];
        NSFont *segFont=LMFont((layoutMode==1 ? LMTypeCaptionSize : LMTypeLabelSize)*sc,NO);
        LMPalette pal=LMPaletteCurrent();
        for (NSInteger i=0;i<7 && i<(NSInteger)[[self subviews] count];i++) {
            LMSegmentButton *btn=(LMSegmentButton *)[self buttonAtIndex:i];
            NSString *shown=layoutMode==0 ? [fullTitles objectAtIndex:(NSUInteger)i]
                : (layoutMode==1 ? [shortTitles objectAtIndex:(NSUInteger)i] : @"");
            [btn setFont:segFont];
            [btn configure:[fullTitles objectAtIndex:(NSUInteger)i] label:shown selected:(i==sel) palette:pal];
        }
        [self resizeSubviewsWithOldSize:[self bounds].size];
    }
    [self setSelectedIndex:MAX(0,MIN(6,sel))];
    if (layoutMode==1) return MAX(54.0,round(54.0*sc));
    if (layoutMode==2) return MAX(LMSizeTouchTarget,round(44.0*sc));
    return MAX(38.0,round(38.0*sc));
}
@end

static void drawSmallArrow(CGFloat x, CGFloat y, BOOL up, NSColor *color, CGFloat scale) {
    [color setStroke];
    NSBezierPath *a=[NSBezierPath bezierPath];
    [a setLineWidth:1.7*scale];
    [a setLineCapStyle:NSRoundLineCapStyle];
    [a setLineJoinStyle:NSRoundLineJoinStyle];
    CGFloat h=6.5*scale, w=3.4*scale;
    if (up) {
        [a moveToPoint:NSMakePoint(x,y+h)];
        [a lineToPoint:NSMakePoint(x,y-h)];
        [a moveToPoint:NSMakePoint(x-w,y-h+w)];
        [a lineToPoint:NSMakePoint(x,y-h)];
        [a lineToPoint:NSMakePoint(x+w,y-h+w)];
    } else {
        [a moveToPoint:NSMakePoint(x,y-h)];
        [a lineToPoint:NSMakePoint(x,y+h)];
        [a moveToPoint:NSMakePoint(x-w,y+h-w)];
        [a lineToPoint:NSMakePoint(x,y+h)];
        [a lineToPoint:NSMakePoint(x+w,y+h-w)];
    }
    [a stroke];
}

static void drawFingerPill(CGFloat cx, CGFloat topY, CGFloat height, NSColor *fill, NSColor *stroke) {
    NSRect r=NSMakeRect(cx-5.0,topY,10.0,height);
    NSBezierPath *f=[NSBezierPath bezierPathWithRoundedRect:r xRadius:5.0 yRadius:5.0];
    [fill setFill]; [f fill];
    [stroke setStroke]; [f setLineWidth:1.2]; [f stroke];
    // Subtle fingernail arc
    [[stroke colorWithAlphaComponent:0.45] setStroke];
    NSBezierPath *nail=[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cx-2.8,topY+2.2,5.6,4.2) xRadius:2.2 yRadius:2.2];
    [nail setLineWidth:0.9];
    [nail stroke];
}

@implementation InputVisualCard
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return [self isEnabled]; }
- (BOOL)becomeFirstResponder {
    [self startDemo];
    [self setNeedsDisplay:YES];
    return YES;
}
- (BOOL)resignFirstResponder {
    [self setNeedsDisplay:YES];
    return YES;
}
- (void)dealloc {
    if (tracking) { [self removeTrackingRect:tracking]; tracking=0; }
    [settingKey release];
    [captionText release];
    [super dealloc];
}
- (void)viewWillMoveToWindow:(NSWindow *)win {
    if (tracking) { [self removeTrackingRect:tracking]; tracking=0; }
    hovered=NO;
    if (!win) { animating=NO; frameRequested=0; }
    [super viewWillMoveToWindow:win];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    if (tracking) [self removeTrackingRect:tracking];
    NSPoint winPt=[[self window] mouseLocationOutsideOfEventStream];
    NSPoint p=[self convertPoint:winPt fromView:nil];
    BOOL inside=[self window] && !LMWindowHasActiveSheet([self window]) &&
        LMViewAcceptsPointerAtWindowPoint(self,winPt) && NSPointInRect(p,[self bounds]);
    tracking=[self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:inside];
}
- (void)configureKind:(InputVisualKind)k title:(NSString *)t caption:(NSString *)cap
                  key:(NSString *)key value:(int)val selected:(BOOL)sel
             touchpad:(BOOL)isPad scale:(CGFloat)s {
    BOOL wasSelected=[self state]==NSOnState;
    BOOL kindChanged=(kind!=k || touchpadMode!=isPad);
    kind=k; touchpadMode=isPad; optionValue=val; textScale=MAX(1.0,s);
    [self setTitle:t ?: @""];
    [settingKey autorelease]; settingKey=[key copy];
    [captionText autorelease]; captionText=[cap copy];
    [self setState:sel ? NSOnState : NSOffState];
    if (sel && (!wasSelected || kindChanged) && (kind<InputVisualSwipeUp || [self window])) [self startDemo];
    [self setNeedsDisplay:YES];
}
- (BOOL)isAnimatedKind {
    return kind>=InputVisualScrollTraditional;
}
- (void)startDemo {
    if (![self isAnimatedKind] || LMReducedMotion()) {
        animating=NO;
        return;
    }
    animStart=LMMotionNow();
    animating=YES;
    [self setNeedsDisplay:YES];
}
- (void)mouseEntered:(NSEvent *)event {
    hovered=YES;
    [self startDemo];
    [self setNeedsDisplay:YES];
}
- (void)mouseExited:(NSEvent *)event { hovered=NO; [self setNeedsDisplay:YES]; }
- (void)mouseDown:(NSEvent *)event {
    if (![self isEnabled]) return;
    [[self window] makeFirstResponder:self];
    pressed=YES; hovered=YES;
    [self setNeedsDisplay:YES];
    BOOL inside=YES;
    while (YES) {
        event=[[self window] nextEventMatchingMask:NSLeftMouseDraggedMask|NSLeftMouseUpMask|NSMouseExitedMask|NSMouseEnteredMask
            untilDate:[NSDate distantFuture] inMode:NSEventTrackingRunLoopMode dequeue:YES];
        if (!event) { inside=NO; break; }
        NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
        inside=NSPointInRect(p,[self bounds]);
        if (pressed!=inside) { pressed=inside; hovered=inside; [self setNeedsDisplay:YES]; }
        if ([event type]==NSLeftMouseUp) break;
    }
    pressed=NO;
    [self setNeedsDisplay:YES];
    if (inside) {
        LMControlActivate(&motion,self);
        [self startDemo];
        [self sendAction:[self action] to:[self target]];
    }
}
- (void)performClick:(id)sender {
    if (![self isEnabled]) return;
    LMControlActivate(&motion,self);
    [self startDemo];
    [self sendAction:[self action] to:[self target]];
}
- (BOOL)accessibilityPerformPress {
    if (![self isEnabled]) return NO;
    [self performClick:nil];
    return YES;
}
- (void)keyDown:(NSEvent *)event {
    NSString *chars=[event charactersIgnoringModifiers];
    unichar ch=[chars length] ? [chars characterAtIndex:0] : 0;
    if (ch==NSLeftArrowFunctionKey || ch==NSRightArrowFunctionKey ||
        ch==NSUpArrowFunctionKey || ch==NSDownArrowFunctionKey) {
        if (peerCard && [peerCard isEnabled]) {
            [[self window] makeFirstResponder:peerCard];
            [peerCard performClick:nil];
        }
        return;
    }
    if (ch==' ' || ch=='\r' || ch=='\n' || ch==NSEnterCharacter) {
        if (![event isARepeat]) [self performClick:nil];
        return;
    }
    [super keyDown:event];
}
- (NSString *)accessibilityLabel {
    NSString *base=[captionText length] ? [NSString stringWithFormat:@"%@, %@",[self title],captionText] : [self title];
    if (kind>=InputVisualSwipeUp) {
        NSString *fingers=kind<=InputVisualSwipeDown ? @"Three fingers, " :
            kind<=InputVisualPinch ? @"Thumb and three fingers, " : @"";
        return [NSString stringWithFormat:@"%@%@, %@",fingers,base,[self state] ? @"on" : @"off"];
    }
    return [NSString stringWithFormat:@"%@%@",base,[self state] ? @", selected" : @""];
}
- (void)drawIllustrationInRect:(NSRect)stage stroke:(double)stroke selected:(BOOL)selected palette:(const LMPalette *)p {
    CGFloat cx=NSMidX(stage), cy=NSMidY(stage);
    NSColor *accentFill=LMRawColor(p->accentFill);
    NSColor *accentText=LMRawColor(p->accentText);
    NSColor *accentSoft=LMRawColor(p->accentSoft);
    NSColor *deviceBg=LMRawColor(p->windowBg);
    NSColor *deviceBorder=LMRawColor(selected ? p->accentBorder : p->borderStrong);
    NSColor *fingerFill=LMRawColor(p->dark ? 0xD8E2F2u : 0xF8FAFCu);
    NSColor *fingerStroke=LMRawColor(selected ? p->accentText : p->mutedStrong);

    if (kind>=InputVisualSwipeUp) {
        NSRect pad=NSMakeRect(cx-50,cy-26,100,52);
        NSBezierPath *body=[NSBezierPath bezierPathWithRoundedRect:pad xRadius:LMRadiusControl yRadius:LMRadiusControl];
        [deviceBg setFill]; [body fill];
        [deviceBorder setStroke]; [body stroke];
        BOOL pinch=kind==InputVisualSpread || kind==InputVisualPinch;
        BOOL sideways=kind==InputVisualHistory || kind==InputVisualWorkspaces;
        if (pinch) {
            BOOL spread=kind==InputVisualSpread;
            CGFloat travel=spread ? stroke : 1-stroke;
            // Three upright fingertips and a wider, angled thumb below them.
            for (int i=-1; i<=1; i++) {
                CGFloat x=cx+4+i*(13+7*travel);
                CGFloat top=cy-15-5*travel-(i==0 ? 3 : 0);
                drawFingerPill(x,top,16,fingerFill,fingerStroke);
            }
            [NSGraphicsContext saveGraphicsState];
            NSAffineTransform *thumb=[NSAffineTransform transform];
            [thumb translateXBy:cx-4-14*travel yBy:cy+10+3*travel];
            [thumb rotateByDegrees:50];
            [thumb scaleXBy:1.35 yBy:1];
            [thumb concat];
            drawFingerPill(0,-10,20,fingerFill,fingerStroke);
            [NSGraphicsContext restoreGraphicsState];
            drawSmallArrow(cx+37,cy-9,spread,accentText,.9);
            drawSmallArrow(cx+37,cy+9,!spread,accentText,.9);
            return;
        }
        int count=sideways ? (kind==InputVisualHistory ? 2 : 4) : 3;
        CGFloat shift=(stroke-.5)*18;
        CGFloat x=cx, y=cy;
        if (sideways) {
            x+=shift;
            LMDrawIcon(LMIconArrowBack,NSMakeRect(cx-48,cy-7,14,14),accentText,NO);
            LMDrawIcon(LMIconArrowForward,NSMakeRect(cx+34,cy-7,14,14),accentText,NO);
        } else {
            BOOL up=kind==InputVisualSwipeUp;
            y+=up ? -shift : shift;
            drawSmallArrow(cx+32,cy,up,accentText,1);
        }
        for (int i=0; i<count; i++) {
            CGFloat fx=x+(i-(count-1)*.5)*14;
            NSBezierPath *tip=[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(fx-5,y-5,10,10)];
            [accentSoft setFill]; [tip fill];
            [accentText setStroke]; [tip setLineWidth:LMStrokeFocus]; [tip stroke];
        }
        return;
    }

    if (kind==InputVisualMouseLeft || kind==InputVisualMouseRight) {
        BOOL left=(kind==InputVisualMouseLeft);
        NSRect m=NSMakeRect(cx-21,cy-28,42,56);
        NSBezierPath *body=[NSBezierPath bezierPathWithRoundedRect:m xRadius:20 yRadius:20];
        [deviceBg setFill]; [body fill];
        [NSGraphicsContext saveGraphicsState];
        [body addClip];
        NSRect activeHalf=left ? NSMakeRect(NSMinX(m),NSMinY(m),21,25) : NSMakeRect(NSMidX(m),NSMinY(m),21,25);
        [(selected ? accentFill : [accentFill colorWithAlphaComponent:0.65]) setFill];
        NSRectFillUsingOperation(activeHalf,NSCompositeSourceOver);
        [NSGraphicsContext restoreGraphicsState];
        [deviceBorder setStroke]; [body setLineWidth:1.6]; [body stroke];
        NSBezierPath *div=[NSBezierPath bezierPath];
        [div setLineWidth:1.2];
        [div moveToPoint:NSMakePoint(NSMinX(m)+2,NSMinY(m)+25)];
        [div lineToPoint:NSMakePoint(NSMaxX(m)-2,NSMinY(m)+25)];
        [div moveToPoint:NSMakePoint(cx,NSMinY(m)+2)];
        [div lineToPoint:NSMakePoint(cx,NSMinY(m)+25)];
        [deviceBorder setStroke]; [div stroke];
        NSRect wheel=NSMakeRect(cx-2.5,NSMinY(m)+9,5,9);
        [LMRawColor(p->controlBg) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:wheel xRadius:2.5 yRadius:2.5] fill];
        [deviceBorder setStroke];
        [[NSBezierPath bezierPathWithRoundedRect:wheel xRadius:2.5 yRadius:2.5] stroke];
        // Subtle click arc over active button
        CGFloat arcX=left ? (cx-11) : (cx+11);
        NSBezierPath *arc=[NSBezierPath bezierPath];
        [arc setLineWidth:1.5]; [arc setLineCapStyle:NSRoundLineCapStyle];
        [arc appendBezierPathWithArcWithCenter:NSMakePoint(arcX,NSMinY(m)+2) radius:7 startAngle:205 endAngle:335];
        [accentText setStroke]; [arc stroke];
        return;
    }

    if (kind==InputVisualPadLeft || kind==InputVisualPadRight) {
        BOOL left=(kind==InputVisualPadLeft);
        NSRect pad=NSMakeRect(cx-40,cy-24,80,48);
        NSBezierPath *body=[NSBezierPath bezierPathWithRoundedRect:pad xRadius:7 yRadius:7];
        [deviceBg setFill]; [body fill];
        [NSGraphicsContext saveGraphicsState];
        [body addClip];
        NSRect zone=left ? NSMakeRect(NSMinX(pad),NSMaxY(pad)-15,40,15) : NSMakeRect(NSMidX(pad),NSMaxY(pad)-15,40,15);
        [(selected ? accentFill : [accentFill colorWithAlphaComponent:0.65]) setFill];
        NSRectFillUsingOperation(zone,NSCompositeSourceOver);
        [NSGraphicsContext restoreGraphicsState];
        [deviceBorder setStroke]; [body setLineWidth:1.5]; [body stroke];
        NSBezierPath *div=[NSBezierPath bezierPath];
        [div setLineWidth:1.15];
        [div moveToPoint:NSMakePoint(NSMinX(pad)+2,NSMaxY(pad)-15)];
        [div lineToPoint:NSMakePoint(NSMaxX(pad)-2,NSMaxY(pad)-15)];
        [div moveToPoint:NSMakePoint(cx,NSMaxY(pad)-15)];
        [div lineToPoint:NSMakePoint(cx,NSMaxY(pad)-1)];
        [deviceBorder setStroke]; [div stroke];
        return;
    }

    if (kind==InputVisualClickTwoFinger || kind==InputVisualClickCorner) {
        NSRect pad=NSMakeRect(cx-40,cy-26,80,46);
        NSBezierPath *body=[NSBezierPath bezierPathWithRoundedRect:pad xRadius:7 yRadius:7];
        [deviceBg setFill]; [body fill];
        if (kind==InputVisualClickCorner) {
            [NSGraphicsContext saveGraphicsState];
            [body addClip];
            NSRect corner=NSMakeRect(NSMaxX(pad)-26,NSMaxY(pad)-17,26,17);
            [accentSoft setFill]; NSRectFill(corner);
            [accentFill setStroke];
            NSBezierPath *cb=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(corner,1,1) xRadius:4 yRadius:4];
            [cb setLineWidth:1.4]; [cb stroke];
            [NSGraphicsContext restoreGraphicsState];
        }
        [deviceBorder setStroke]; [body setLineWidth:1.5]; [body stroke];
        if (kind==InputVisualClickTwoFinger) {
            for (int i=0;i<2;i++) {
                CGFloat fx=cx+(i==0 ? -8.0 : 8.0), fy=cy-4.0;
                [[accentFill colorWithAlphaComponent:0.22] setFill];
                [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(fx-7.5,fy-7.5,15,15)] fill];
                [accentText setStroke];
                NSBezierPath *ring=[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(fx-6.5,fy-6.5,13,13)];
                [ring setLineWidth:1.2]; [ring stroke];
                drawFingerPill(fx,fy-1.0,27.0,fingerFill,fingerStroke);
            }
        } else {
            CGFloat fx=NSMaxX(pad)-13.0, fy=NSMaxY(pad)-8.5;
            [[accentFill colorWithAlphaComponent:0.28] setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(fx-7.5,fy-7.5,15,15)] fill];
            drawFingerPill(fx,fy-1.5,24.0,fingerFill,fingerStroke);
        }
        return;
    }

    if (kind==InputVisualScrollTwoFinger || kind==InputVisualScrollEdge) {
        NSRect pad=NSMakeRect(cx-40,cy-25,80,48);
        NSBezierPath *body=[NSBezierPath bezierPathWithRoundedRect:pad xRadius:7 yRadius:7];
        [deviceBg setFill]; [body fill];
        if (kind==InputVisualScrollEdge) {
            [NSGraphicsContext saveGraphicsState];
            [body addClip];
            NSRect strip=NSMakeRect(NSMaxX(pad)-13,NSMinY(pad),13,NSHeight(pad));
            [accentSoft setFill]; NSRectFill(strip);
            [NSGraphicsContext restoreGraphicsState];
        }
        [deviceBorder setStroke]; [body setLineWidth:1.5]; [body stroke];
        if (kind==InputVisualScrollTwoFinger) {
            drawSmallArrow(cx-19,cy-2,YES,accentText,0.85);
            drawSmallArrow(cx-19,cy+10,NO,[accentText colorWithAlphaComponent:0.6],0.75);
            drawFingerPill(cx-3.0,cy-7.0,28.0,fingerFill,fingerStroke);
            drawFingerPill(cx+11.0,cy-7.0,28.0,fingerFill,fingerStroke);
        } else {
            CGFloat fx=NSMaxX(pad)-6.5;
            drawSmallArrow(fx-14,cy-2,YES,accentText,0.85);
            drawFingerPill(fx,cy-6.0,27.0,fingerFill,fingerStroke);
        }
        return;
    }

    // Animated Scroll Direction: mini document viewport + input gesture!
    BOOL natural=(kind==InputVisualScrollNatural);
    CGFloat gestureShift=(CGFloat)(-stroke*8.5); // fingers / wheel push UP
    CGFloat docShift=(CGFloat)((natural ? -1.0 : 1.0)*stroke*10.5); // page follows (UP) or opposes (DOWN)

    // Left: Mini document card with scrolling lines
    NSRect doc=NSMakeRect(cx-58,cy-25,52,50);
    NSBezierPath *docPath=[NSBezierPath bezierPathWithRoundedRect:doc xRadius:6 yRadius:6];
    [deviceBg setFill]; [docPath fill];
    [NSGraphicsContext saveGraphicsState];
    [docPath addClip];
    // Document top bar
    [LMRawColor(p->surfaceAltBg) setFill];
    NSRectFill(NSMakeRect(NSMinX(doc),NSMinY(doc),NSWidth(doc),10));
    // Scrolling lines inside document body
    NSBezierPath *contentClip=[NSBezierPath bezierPathWithRect:NSMakeRect(NSMinX(doc)+2,NSMinY(doc)+11,NSWidth(doc)-4,NSHeight(doc)-13)];
    [contentClip addClip];
    for (int row=-2; row<=6; row++) {
        CGFloat ly=NSMinY(doc)+16.0+row*8.0+docShift;
        BOOL highlight=(row==2);
        CGFloat lw=(row%2==0) ? 34.0 : 26.0;
        NSRect bar=NSMakeRect(NSMinX(doc)+7,ly,highlight ? 38.0 : lw,highlight ? 4.2 : 2.8);
        [(highlight ? accentFill : [LMRawColor(p->muted) colorWithAlphaComponent:0.42]) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:bar xRadius:1.5 yRadius:1.5] fill];
    }
    [NSGraphicsContext restoreGraphicsState];
    [deviceBorder setStroke]; [docPath setLineWidth:1.4]; [docPath stroke];

    // Middle: Page motion arrow (UP for Natural, DOWN for Traditional)
    drawSmallArrow(cx+3,cy,natural,accentText,1.0);

    // Right: Touchpad fingers or Mouse scroll wheel pushing UP
    if (touchpadMode) {
        NSRect miniPad=NSMakeRect(cx+16,cy-23,44,46);
        NSBezierPath *mp=[NSBezierPath bezierPathWithRoundedRect:miniPad xRadius:6 yRadius:6];
        [deviceBg setFill]; [mp fill];
        [deviceBorder setStroke]; [mp setLineWidth:1.35]; [mp stroke];
        drawFingerPill(NSMinX(miniPad)+15,cy-3+gestureShift,24.0,fingerFill,fingerStroke);
        drawFingerPill(NSMinX(miniPad)+28,cy-3+gestureShift,24.0,fingerFill,fingerStroke);
        drawSmallArrow(NSMaxX(miniPad)+7,cy-2,YES,accentText,0.82);
    } else {
        NSRect miniMouse=NSMakeRect(cx+20,cy-24,32,48);
        NSBezierPath *mm=[NSBezierPath bezierPathWithRoundedRect:miniMouse xRadius:15 yRadius:15];
        [deviceBg setFill]; [mm fill];
        [deviceBorder setStroke]; [mm setLineWidth:1.4]; [mm stroke];
        NSRect wheelWell=NSMakeRect(NSMidX(miniMouse)-3.2,NSMinY(miniMouse)+7,6.4,15);
        [accentSoft setFill];
        [[NSBezierPath bezierPathWithRoundedRect:wheelWell xRadius:3.2 yRadius:3.2] fill];
        CGFloat wy=NSMinY(wheelWell)+7.0+gestureShift*0.45;
        [accentFill setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMidX(miniMouse)-2.2,wy,4.4,4.4)] fill];
        drawSmallArrow(NSMaxX(miniMouse)+8,cy-2,YES,accentText,0.85);
    }
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    BOOL selected=[self state]==NSOnState;
    BOOL focus=[[self window] firstResponder]==self;
    LMControlUpdate(&motion,self,[self isEnabled],hovered,pressed,selected);
    double press=MAX(0.0,motion.press.value);
    double wash=MIN(LMOpacityPressed,MAX(0.0,motion.wash.value));

    double stroke=0.0;
    if (animating) {
        if (LMReducedMotion() || ![self window] || [self isHiddenOrHasHiddenAncestor]) {
            animating=NO;
        } else {
            double elapsed=LMMotionNow()-animStart;
            if (elapsed>=2.10) {
                animating=NO;
            } else {
                double cyc=fmod(MAX(0.0,elapsed),1.05);
                if (cyc<0.42) stroke=0.5-0.5*cos(M_PI*(cyc/0.42));
                else if (cyc<0.58) stroke=1.0;
                else if (cyc<0.92) stroke=0.5+0.5*cos(M_PI*((cyc-0.58)/0.34));
                else stroke=0.0;
                LMRequestFrame(self,&frameRequested);
            }
        }
    }

    NSRect b=[self bounds];
    CGFloat restR=selected ? LMRadiusControlSelected : LMRadiusWindow;
    CGFloat pressR=selected ? LMRadiusControl : LMRadiusControlPressed;
    CGFloat radius=LMInterpolateRadius(restR,pressR,press);
    NSRect card=NSInsetRect(b,1.5,1.5);
    NSBezierPath *path=[NSBezierPath bezierPathWithRoundedRect:card xRadius:radius yRadius:radius];
    unsigned int baseHex=selected ? LMMixHex(p.controlBg,p.accentSoft,p.dark ? 0.55 : 0.70) : p.controlBg;
    [LMRawColor(wash>0.001 ? LMMixHex(baseHex,p.ink,wash) : baseHex) setFill];
    [path fill];
    [LMRawColor(selected ? p.accentFill : (hovered ? p.borderStrong : p.border)) setStroke];
    [path setLineWidth:selected ? LMStrokeFocus : LMStrokeRule];
    [path stroke];
    if (focus) {
        [LMColorInk() setStroke];
        NSBezierPath *ring=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b,4.5,4.5)
            xRadius:MAX(3,radius-2.5) yRadius:MAX(3,radius-2.5)];
        [ring setLineWidth:LMStrokeFocus];
        [ring stroke];
    }

    CGFloat sc=MAX(1.0,textScale);
    CGFloat footerH=round(52.0*sc);
    NSRect stage=NSMakeRect(NSMinX(card)+LMSpace2,NSMinY(card)+LMSpace2,
        MAX(40,NSWidth(card)-2*LMSpace2),MAX(48,NSHeight(card)-footerH-LMSpace2));
    NSBezierPath *well=[NSBezierPath bezierPathWithRoundedRect:stage xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [LMRawColor(selected ? LMMixHex(p.surfaceAltBg,p.accentSoft,0.45) : p.surfaceAltBg) setFill];
    [well fill];
    [NSGraphicsContext saveGraphicsState];
    [well addClip];
    [self drawIllustrationInRect:stage stroke:stroke selected:selected palette:&p];
    [NSGraphicsContext restoreGraphicsState];

    // Radio indicator + option title + short subtitle
    BOOL isRtl=[self userInterfaceLayoutDirection]==NSUserInterfaceLayoutDirectionRightToLeft;
    CGFloat footY=NSMaxY(stage)+LMSpace2;
    CGFloat radioSide=round(16.0*MIN(sc,1.25));
    NSRect radioLog=NSMakeRect(NSMinX(card)+LMSpace3,footY+2,radioSide,radioSide);
    NSRect radio=LMLogicalRect(b,radioLog,isRtl);
    BOOL toggle=kind>=InputVisualSwipeUp;
    NSBezierPath *rCircle=toggle ? [NSBezierPath bezierPathWithRoundedRect:radio xRadius:4 yRadius:4]
                                : [NSBezierPath bezierPathWithOvalInRect:radio];
    if (selected) {
        [LMRawColor(p.accentFill) setFill]; [rCircle fill];
        if (toggle) LMDrawIcon(LMIconCheck,radio,LMRawColor(p.onAccent),NO);
        else {
            CGFloat dot=round(radioSide*0.42);
            [LMRawColor(p.onAccent) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMidX(radio)-dot/2,NSMidY(radio)-dot/2,dot,dot)] fill];
        }
    } else {
        [LMRawColor(p.windowBg) setFill]; [rCircle fill];
        [LMRawColor(p.checkboxBorder) setStroke]; [rCircle setLineWidth:1.4]; [rCircle stroke];
    }

    CGFloat tx=NSMinX(card)+LMSpace3+radioSide+LMSpace2;
    CGFloat tw=MAX(40,NSWidth(card)-LMSpace3*2-radioSide-LMSpace2);
    NSFont *titleFont=LMFontWeight(round(13.5*sc),selected ? LMTypeSemiBoldWeight : LMTypeMediumWeight);
    NSFont *capFont=LMFont(round(11.5*sc),NO);
    CGFloat th=ceil([titleFont defaultLineHeightForFont]);
    NSRect tRect=LMLogicalRect(b,NSMakeRect(tx,footY,tw,th+2),isRtl);
    LMDrawLabel([self title],tRect,titleFont,LMRawColor(p.ink));
    if ([captionText length]) {
        CGFloat ch=ceil([capFont defaultLineHeightForFont]);
        NSRect cRect=LMLogicalRect(b,NSMakeRect(tx,footY+th+1,tw,ch+2),isRtl);
        LMDrawLabel(captionText,cRect,capFont,LMRawColor(p.muted));
    }
}
@end

@implementation PointingStickHeroView
- (BOOL)isFlipped { return YES; }
- (void)configureScale:(CGFloat)s rtl:(BOOL)rightToLeft {
    textScale=MAX(1.0,s); rtl=rightToLeft;
    [self setNeedsDisplay:YES];
}
- (NSString *)accessibilityLabel {
    return @"Pointing Stick and top buttons. Hold the middle button and push the stick to scroll in any direction.";
}
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s {
    CGFloat sc=MAX(1.0,s);
    BOOL narrow=width<400;
    if (narrow) return round(164*sc);
    NSFont *subFont=LMFont(LMTypeCaptionSize*sc,NO);
    CGFloat tw=MAX(100,width-158-LMSpace5*2);
    CGFloat sh=aboutTextHeight(@"Hold the middle button and push the stick to scroll smoothly in any direction.",subFont,tw);
    return MAX(round(108*sc),LMSpace4*2+ceil(LMTypeLabelHeight*sc)+LMSpace2+sh);
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    NSRect b=[self bounds];
    NSRect card=NSInsetRect(b,0.5,0.5);
    NSBezierPath *plate=[NSBezierPath bezierPathWithRoundedRect:card xRadius:LMRadiusWindow yRadius:LMRadiusWindow];
    [LMRawColor(p.controlBg) setFill]; [plate fill];
    [LMRawColor(p.border) setStroke]; [plate setLineWidth:LMStrokeRule]; [plate stroke];

    BOOL narrow=NSWidth(b)<400;
    NSRect artLog=narrow ? NSMakeRect(floor((NSWidth(b)-138)/2),LMSpace3,138,76)
                         : NSMakeRect(LMSpace4,floor((NSHeight(b)-78)/2),138,78);
    NSRect art=narrow ? artLog : LMLogicalRect(b,artLog,rtl);
    NSBezierPath *well=[NSBezierPath bezierPathWithRoundedRect:art xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [LMRawColor(p.surfaceAltBg) setFill]; [well fill];

    CGFloat ax=NSMidX(art), ay=NSMinY(art)+8;
    // Keycaps G, H, B around the TrackPoint dome
    NSRect keys[3]={
        NSMakeRect(ax-45,ay,26,22),
        NSMakeRect(ax+19,ay,26,22),
        NSMakeRect(ax-13,ay+24,26,18)
    };
    NSString *letters[3]={@"G",@"H",@"B"};
    for (int i=0;i<3;i++) {
        NSBezierPath *kp=[NSBezierPath bezierPathWithRoundedRect:keys[i] xRadius:4 yRadius:4];
        [LMRawColor(p.windowBg) setFill]; [kp fill];
        [LMRawColor(p.borderStrong) setStroke]; [kp setLineWidth:1.0]; [kp stroke];
        LMDrawLabel(letters[i],NSMakeRect(NSMinX(keys[i])+5,NSMinY(keys[i])+3,16,15),
            LMFont(10,YES),LMRawColor(p.muted));
    }
    // Textured crimson/accent pointing stick dome in the center
    NSRect dome=NSMakeRect(ax-8.5,ay+12,17,17);
    [LMRawColor(0xE2231Au) setFill];
    [[NSBezierPath bezierPathWithOvalInRect:dome] fill];
    [LMRawColor(0x9E140Eu) setStroke];
    [[NSBezierPath bezierPathWithOvalInRect:dome] stroke];
    [[NSColor colorWithCalibratedWhite:1.0 alpha:0.82] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(ax-1.1,ay+19.4,2.2,2.2)] fill];
    for (int i=0;i<4;i++) {
        double ang=i*M_PI_2;
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(ax+3.8*cos(ang)-0.9,ay+20.5+3.8*sin(ang)-0.9,1.8,1.8)] fill];
    }
    // Three physical top buttons below (Left | Middle Scroll | Right)
    NSRect btnStrip=NSMakeRect(ax-48,ay+46,96,17);
    NSBezierPath *bs=[NSBezierPath bezierPathWithRoundedRect:btnStrip xRadius:4 yRadius:4];
    [LMRawColor(p.windowBg) setFill]; [bs fill];
    NSRect midBtn=NSMakeRect(ax-15,ay+46,30,17);
    [LMRawColor(p.accentSoft) setFill];
    NSRectFill(NSInsetRect(midBtn,1,1));
    [LMRawColor(p.accentFill) setFill];
    for (int d=-1;d<=1;d++)
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(ax+d*5-1.1,ay+53.4,2.2,2.2)] fill];
    [LMRawColor(p.borderStrong) setStroke]; [bs setLineWidth:1.1]; [bs stroke];
    NSBezierPath *divs=[NSBezierPath bezierPath];
    [divs moveToPoint:NSMakePoint(ax-15,NSMinY(btnStrip))]; [divs lineToPoint:NSMakePoint(ax-15,NSMaxY(btnStrip))];
    [divs moveToPoint:NSMakePoint(ax+15,NSMinY(btnStrip))]; [divs lineToPoint:NSMakePoint(ax+15,NSMaxY(btnStrip))];
    [divs stroke];

    NSTextAlignment align=narrow ? NSCenterTextAlignment : (rtl ? NSRightTextAlignment : NSLeftTextAlignment);
    NSFont *tFont=LMFontWeight(LMTypeLabelSize*textScale,LMTypeSemiBoldWeight);
    NSFont *sFont=LMFont(LMTypeCaptionSize*textScale,NO);
    NSString *title=@"Pointing Stick & Top Buttons";
    NSString *body=@"Hold the middle button and push the stick to scroll smoothly in any direction.";
    if (narrow) {
        CGFloat tw=MAX(80,NSWidth(b)-2*LMSpace4);
        CGFloat ty=NSMaxY(art)+LMSpace2;
        CGFloat th=aboutTextHeight(title,tFont,tw);
        aboutDrawWrapped(title,NSMakeRect(LMSpace4,ty,tw,th+2),tFont,LMRawColor(p.ink),align);
        CGFloat sh=aboutTextHeight(body,sFont,tw);
        aboutDrawWrapped(body,NSMakeRect(LMSpace4,ty+th+4,tw,sh+2),sFont,LMRawColor(p.muted),align);
    } else {
        CGFloat tx=LMSpace4+138+LMSpace4;
        CGFloat tw=MAX(80,NSWidth(b)-tx-LMSpace4);
        CGFloat th=aboutTextHeight(title,tFont,tw);
        CGFloat sh=aboutTextHeight(body,sFont,tw);
        CGFloat ty=floor((NSHeight(b)-(th+4+sh))/2);
        aboutDrawWrapped(title,LMLogicalRect(b,NSMakeRect(tx,ty,tw,th+2),rtl),tFont,LMRawColor(p.ink),align);
        aboutDrawWrapped(body,LMLogicalRect(b,NSMakeRect(tx,ty+th+4,tw,sh+2),rtl),sFont,LMRawColor(p.muted),align);
    }
}
@end

// Pre-downscale and pre-clip square 512x512 avatar artwork once into a ready-to-blit
// rounded squircle surface so scrolling never resamples or allocates Cairo clip masks.
static NSImage *lmPreclippedAvatarThumb(NSImage *src, int sidePx, int radiusPx) {
    if (!src || sidePx<=4) return nil;
    NSSize imgSz=[src size];
    if (imgSz.width<=0 || imgSz.height<=0) return nil;
    NSImage *thumb=[[[NSImage alloc] initWithSize:NSMakeSize(sidePx,sidePx)] autorelease];
    [thumb lockFocus];
    [[NSColor clearColor] set];
    NSRectFillUsingOperation(NSMakeRect(0,0,sidePx,sidePx),NSCompositeCopy);
    NSBezierPath *clip=[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0,0,sidePx,sidePx)
        xRadius:MAX(0,radiusPx) yRadius:MAX(0,radiusPx)];
    [clip addClip];
    CGFloat cropSide=MIN(imgSz.width,imgSz.height);
    NSRect crop=NSMakeRect((imgSz.width-cropSide)/2,(imgSz.height-cropSide)/2,cropSide,cropSide);
    [src drawInRect:NSMakeRect(0,0,sidePx,sidePx) fromRect:crop
        operation:NSCompositeSourceOver fraction:1.0];
    [thumb unlockFocus];
    return thumb;
}

@implementation UserProfileHero
- (BOOL)isFlipped { return YES; }
- (void)dealloc {
    [profile release];
    [avatarImage release];
    [scaledAvatar release];
    [cachedPhotoB64 release];
    [super dealloc];
}
- (void)configure:(NSDictionary *)info scale:(CGFloat)s rtl:(BOOL)rightToLeft {
    [profile release]; profile=[info retain];
    textScale=MAX(1.0,s); rtl=rightToLeft;
    NSString *b64=text(info,@"photo");
    if (![b64 isEqual:cachedPhotoB64 ?: @""]) {
        [cachedPhotoB64 release]; cachedPhotoB64=[b64 copy];
        [avatarImage release]; avatarImage=nil;
        [scaledAvatar release]; scaledAvatar=nil;
        cachedAvatarSide=cachedAvatarRadius=0;
        if ([b64 length]) {
            NSData *raw=[[[NSData alloc] initWithBase64EncodedString:b64 options:0] autorelease];
            avatarImage=[LMPhotoMake(raw,512,NULL) retain];
        }
    }
    [self setNeedsDisplay:YES];
}
- (NSString *)accessibilityLabel {
    NSString *login=text(profile,@"login");
    NSString *name=[text(profile,@"name") length] ? text(profile,@"name") : login;
    NSString *role=number(profile,@"admin") ? @"Administrator" : @"Standard user";
    return [NSString stringWithFormat:@"%@, %@, @%@",name,role,login];
}
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s {
    CGFloat sc=MAX(1.0,s);
    BOOL narrow=width<380;
    CGFloat pad=narrow ? LMSpace3 : LMSpace5;
    CGFloat side=narrow ? round(64*sc) : round(88*sc);
    return MAX(pad*2+side, round((narrow ? 104 : 128)*sc));
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    NSRect b=[self bounds];
    NSRect card=NSInsetRect(b,0.5,0.5);
    NSBezierPath *plate=[NSBezierPath bezierPathWithRoundedRect:card xRadius:LMRadiusWindow yRadius:LMRadiusWindow];
    unsigned int heroBg=LMMixHex(p.controlBg,p.accentSoft,p.dark ? 0.16 : 0.28);
    [LMRawColor(heroBg) setFill]; [plate fill];
    [LMRawColor(p.border) setStroke]; [plate setLineWidth:LMStrokeRule]; [plate stroke];

    CGFloat w=NSWidth(b);
    BOOL narrow=w<380;
    CGFloat pad=narrow ? LMSpace3 : LMSpace5;
    CGFloat side=narrow ? round(64*MIN(textScale,1.25)) : round(88*MIN(textScale,1.25));
    CGFloat radius=round(side*0.30); // Official sign-in 30% squircle shape
    NSRect avLog=NSMakeRect(pad,floor((NSHeight(b)-side)/2),side,side);
    NSRect av=LMLogicalRect(b,avLog,rtl);
    NSBezierPath *sq=[NSBezierPath bezierPathWithRoundedRect:av xRadius:radius yRadius:radius];

    NSString *login=text(profile,@"login");
    NSString *displayName=[text(profile,@"name") length] ? text(profile,@"name") : login;
    NSSize imgSz=avatarImage ? [avatarImage size] : NSZeroSize;
    if (avatarImage && imgSz.width>0 && imgSz.height>0) {
        int wantSide=(int)round(side), wantRad=(int)round(radius);
        if (!scaledAvatar || cachedAvatarSide!=wantSide || cachedAvatarRadius!=wantRad) {
            [scaledAvatar release];
            scaledAvatar=[lmPreclippedAvatarThumb(avatarImage,wantSide,wantRad) retain];
            cachedAvatarSide=wantSide;
            cachedAvatarRadius=wantRad;
        }
        if (scaledAvatar) {
            [scaledAvatar drawInRect:av fromRect:NSZeroRect
                operation:NSCompositeSourceOver fraction:1.0 respectFlipped:YES hints:nil];
        }
    } else {
        [LMRawColor(p.accentSoft) setFill]; [sq fill];
        NSString *initials=LMPersonInitials(displayName);
        CGFloat pt=round(side*0.36);
        NSFont *iFont=LMFontWeight(pt,LMTypeSemiBoldWeight);
        NSDictionary *attrs=[NSDictionary dictionaryWithObjectsAndKeys:
            iFont, NSFontAttributeName, LMRawColor(p.accentText), NSForegroundColorAttributeName, nil];
        NSSize ts=[initials sizeWithAttributes:attrs];
        [initials drawAtPoint:NSMakePoint(NSMidX(av)-ts.width/2,NSMidY(av)-ts.height/2) withAttributes:attrs];
    }
    [LMRawColor(avatarImage ? p.borderStrong : p.accentBorder) setStroke];
    [sq setLineWidth:1.25];
    [sq stroke];

    CGFloat tx=pad+side+(narrow ? LMSpace3 : LMSpace4);
    CGFloat tw=MAX(60,w-tx-pad);
    BOOL isAdmin=number(profile,@"admin");
    NSString *role=isAdmin ? @"Administrator" : @"Standard User";
    NSFont *badgeFont=LMFontWeight(round(11.0*textScale),LMTypeSemiBoldWeight);
    NSFont *nameFont=LMFontWeight(round((narrow ? 18.0 : 22.0)*textScale),LMTypeSemiBoldWeight);
    NSFont *metaFont=LMFont(LMTypeCaptionSize*textScale,NO);

    CGFloat bh=ceil(LMTypeCaptionHeight*textScale)+4;
    CGFloat bw=MIN(tw,ceil([badgeFont widthOfString:role])+LMSpace4);
    CGFloat nh=ceil([nameFont defaultLineHeightForFont]);
    CGFloat mh=ceil([metaFont defaultLineHeightForFont]);
    CGFloat totalH=bh+LMSpace1+nh+2+mh;
    CGFloat y=MAX(LMSpace2,floor((NSHeight(b)-totalH)/2));

    NSRect pill=LMLogicalRect(b,NSMakeRect(tx,y,bw,bh),rtl);
    [LMRawColor(isAdmin ? p.accentSoft : p.surfaceAltBg) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:bh/2 yRadius:bh/2] fill];
    CGFloat bth=ceil([badgeFont defaultLineHeightForFont]);
    aboutDrawWrapped(role,NSMakeRect(NSMinX(pill)+LMSpace2,NSMinY(pill)+floor((bh-bth)/2),
        MAX(1,NSWidth(pill)-LMSpace4),bth+1),badgeFont,
        LMRawColor(isAdmin ? p.accentText : p.mutedStrong),NSCenterTextAlignment);
    y+=bh+LMSpace1;

    NSRect nameRect=LMLogicalRect(b,NSMakeRect(tx,y,tw,nh+2),rtl);
    LMDrawLabel(displayName,nameRect,nameFont,LMRawColor(p.ink));
    y+=nh+2;

    NSString *email=text(profile,@"email");
    NSString *handle=[email length] ? [NSString stringWithFormat:@"@%@  ·  %@",login,email]
        : [NSString stringWithFormat:@"@%@  ·  Shown on sign-in and lock screens",login];
    NSRect metaRect=LMLogicalRect(b,NSMakeRect(tx,y,tw,mh+2),rtl);
    LMDrawLabel(handle,metaRect,metaFont,LMRawColor(p.muted));
}
@end

static NSArray *bundledProfileAvatars(void) {
    static NSArray *cached=nil;
    if (cached) return cached;
    static NSString *const ids[]={
        @"lantern",@"moth",@"cat",@"fox",@"owl",
        @"hare",@"heron",@"koi",@"firefly",@"beetle",
        @"fern",@"lighthouse",@"moon",@"sun",@"tea"
    };
    static NSString *const names[]={
        @"Paper lantern",@"Luna moth",@"Night cat",@"Dusk fox",@"Barn owl",
        @"Tawny hare",@"Night heron",@"Copper koi",@"Firefly",@"Stag beetle",
        @"Moon fern",@"Lighthouse",@"Crescent moon",@"Dusk sun",@"Tea bowl"
    };
    NSArray *dirs=[NSArray arrayWithObjects:
        [[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent:@"Pictures"] ?: @"",
        @"/opt/LumenWelcome.app/Resources/Pictures",
        @"/usr/lib/GNUstep/Applications/LumenWelcome.app/Resources/Pictures",
        @"welcome/pictures",
        @"/source/welcome/pictures",
        nil];
    NSFileManager *fm=[NSFileManager defaultManager];
    NSMutableArray *found=[NSMutableArray arrayWithCapacity:15];
    for (int i=0;i<15;i++) {
        NSString *hit=nil;
        for (NSString *dir in dirs) {
            if (![dir length]) continue;
            NSString *cand=[dir stringByAppendingPathComponent:[ids[i] stringByAppendingString:@".png"]];
            if ([fm isReadableFileAtPath:cand]) { hit=cand; break; }
        }
        if (!hit) continue;
        NSImage *img=[[[NSImage alloc] initWithContentsOfFile:hit] autorelease];
        if (!img || [img size].width<=0) continue;
        [found addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            ids[i],@"id", names[i],@"name", hit,@"path", img,@"image", nil]];
    }
    cached=[found copy];
    return cached;
}

@implementation UsersAvatarGallery
- (BOOL)isFlipped { return YES; }
- (id)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) {
        hoveredIndex=-1; cursor=0; enabled=YES; textScale=1.0;
        thumbCache=[NSMutableDictionary new];
    }
    return self;
}
- (void)dealloc {
    if (tracking) { [self removeTrackingRect:tracking]; tracking=0; }
    [items release];
    [thumbCache release];
    [selectedPath release];
    [super dealloc];
}
- (void)viewWillMoveToWindow:(NSWindow *)win {
    if (tracking) { [self removeTrackingRect:tracking]; tracking=0; }
    hoveredIndex=-1;
    [super viewWillMoveToWindow:win];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    if (tracking) [self removeTrackingRect:tracking];
    tracking=[self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
}
- (void)clearSelection {
    [selectedPath release]; selectedPath=nil;
    [self setNeedsDisplay:YES];
}
- (void)configureOwner:(SettingsView *)view enabled:(BOOL)en hasPhoto:(BOOL)hasPhoto scale:(CGFloat)s {
    owner=view; enabled=en; textScale=MAX(1.0,s);
    if (!hasPhoto) { [selectedPath release]; selectedPath=nil; }
    if (!items) items=[bundledProfileAvatars() retain];
    NSMutableArray *ids=[NSMutableArray arrayWithCapacity:[items count]];
    NSString *selID=nil;
    for (NSDictionary *entry in items) {
        NSString *eid=text(entry,@"id");
        [ids addObject:eid];
        if (selectedPath && [text(entry,@"path") isEqual:selectedPath]) selID=eid;
    }
    if (cursor>=(int)[items count]) cursor=0;
    [self publishRows:ids selected:selID];
    [self setNeedsDisplay:YES];
}
- (void)computeGridForWidth:(CGFloat)width {
    pad=LMSpace3;
    CGFloat inner=MAX(120,width-2*pad);
    columns=inner>=440 ? 5 : (inner>=300 ? 4 : 3);
    CGFloat gap=LMSpace2;
    tileSide=floor((inner-(columns-1)*gap)/columns);
    tileHeight=tileSide;
}
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s {
    if (!items) items=[bundledProfileAvatars() retain];
    if (![items count]) return 0;
    [self computeGridForWidth:width];
    int rows=((int)[items count]+columns-1)/columns;
    return 2*pad+rows*tileHeight+MAX(0,rows-1)*LMSpace2;
}
- (NSRect)tileRect:(NSUInteger)i {
    if (!columns || i>=[items count]) return NSZeroRect;
    [self computeGridForWidth:NSWidth([self bounds])];
    BOOL isRtl=[self userInterfaceLayoutDirection]==NSUserInterfaceLayoutDirectionRightToLeft;
    int col=(int)(i%columns), row=(int)(i/columns);
    CGFloat lx=pad+col*(tileSide+LMSpace2);
    CGFloat ly=pad+row*(tileHeight+LMSpace2);
    NSRect logical=NSMakeRect(lx,ly,tileSide,tileHeight);
    return LMLogicalRect([self bounds],logical,isRtl);
}
- (NSInteger)indexAtPoint:(NSPoint)p {
    for (NSUInteger i=0;i<[items count];i++)
        if (NSPointInRect(p,[self tileRect:i])) return (NSInteger)i;
    return -1;
}
- (void)mouseMoved:(NSEvent *)event {
    if (LMWindowHasActiveSheet([self window]) ||
        !LMViewAcceptsPointerAtWindowPoint(self,[event locationInWindow])) {
        if (hoveredIndex!=-1) {
            int prev=hoveredIndex;
            hoveredIndex=-1;
            [self setNeedsDisplayInRect:NSInsetRect([self tileRect:(NSUInteger)prev],-2,-2)];
        }
        return;
    }
    NSInteger next=[self indexAtPoint:[self convertPoint:[event locationInWindow] fromView:nil]];
    if (next!=hoveredIndex) {
        int prev=hoveredIndex;
        hoveredIndex=(int)next;
        if (prev>=0) [self setNeedsDisplayInRect:NSInsetRect([self tileRect:(NSUInteger)prev],-2,-2)];
        if (hoveredIndex>=0) [self setNeedsDisplayInRect:NSInsetRect([self tileRect:(NSUInteger)hoveredIndex],-2,-2)];
    }
}
- (void)mouseExited:(NSEvent *)event {
    if (hoveredIndex!=-1) {
        int prev=hoveredIndex;
        hoveredIndex=-1;
        [self setNeedsDisplayInRect:NSInsetRect([self tileRect:(NSUInteger)prev],-2,-2)];
    }
}
- (BOOL)acceptsFirstResponder { return enabled && [items count]>0; }
- (BOOL)lumenAccessibilityIsGrid { return YES; }
- (NSString *)accessibilityLabel { return @"Profile illustrations"; }
- (NSRect)rectForRow:(NSUInteger)i { return [self tileRect:i]; }
- (NSString *)findTitleForRow:(NSUInteger)i { return i<[items count] ? text([items objectAtIndex:i],@"name") : nil; }
// Choosing a picture applies it, so the keyboard only moves to it.
- (void)goToFoundRow:(NSUInteger)i { [self lumenAccessibilityFocusAtIndex:i]; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    if (i>=[items count]) return @"";
    NSDictionary *entry=[items objectAtIndex:i];
    BOOL sel=selectedPath && [text(entry,@"path") isEqual:selectedPath];
    return [NSString stringWithFormat:@"%@%@",text(entry,@"name"),sel ? @", selected" : @""];
}
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)i {
    if (i>=[items count]) return NO;
    cursor=(int)i;
    return [super lumenAccessibilityFocusAtIndex:i];
}
- (BOOL)selectRow:(NSUInteger)i {
    if (!enabled || i>=[items count] || ![self lumenAccessibilityFocusAtIndex:i]) return NO;
    NSDictionary *entry=[items objectAtIndex:i];
    NSString *p=text(entry,@"path");
    if (![p length]) return NO;
    [selectedPath autorelease]; selectedPath=[p copy];
    [self setNeedsDisplay:YES];
    [owner send:@"user.photo" value:p from:@"user.gallery"];
    return YES;
}
- (BOOL)activateRow:(NSUInteger)i { return [self selectRow:i]; }
- (void)mouseDown:(NSEvent *)event {
    if (!enabled) return;
    NSInteger i=[self indexAtPoint:[self convertPoint:[event locationInWindow] fromView:nil]];
    if (i>=0) {
        [[self window] makeFirstResponder:self];
        [self selectRow:(NSUInteger)i];
    }
}
- (void)keyDown:(NSEvent *)event {
    if (!enabled || ![items count]) { [super keyDown:event]; return; }
    if ([self findByTyping:event]) return;
    NSString *keys=[event charactersIgnoringModifiers];
    if (![keys length]) return;
    unichar key=[keys characterAtIndex:0];
    if (key==' ' || key=='\r' || key=='\n' || key==NSEnterCharacter) {
        if (![event isARepeat]) [self selectRow:(NSUInteger)cursor];
        return;
    }
    NSUInteger next=LMCollectionMove((LMCollectionLayout){.columns=MAX(1,columns),.count=[items count]},cursor,key);
    if ((int)next!=cursor) {
        [self lumenAccessibilityFocusAtIndex:next];
        [self setNeedsDisplay:YES];
    }
}
- (void)drawRect:(NSRect)dirty {
    if (![items count]) return;
    LMPalette p=LMPaletteCurrent();
    NSRect b=[self bounds];
    [self computeGridForWidth:NSWidth(b)];
    NSBezierPath *plate=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b,0.5,0.5)
        xRadius:LMRadiusWindow yRadius:LMRadiusWindow];
    [LMRawColor(p.controlBg) setFill]; [plate fill];
    [LMRawColor(p.border) setStroke]; [plate setLineWidth:LMStrokeRule]; [plate stroke];

    BOOL viewFocused=[[self window] firstResponder]==self;
    for (NSUInteger i=0;i<[items count];i++) {
        NSRect cell=[self tileRect:i];
        if (!NSIntersectsRect(cell,dirty)) continue;
        NSDictionary *entry=[items objectAtIndex:i];
        BOOL sel=selectedPath && [text(entry,@"path") isEqual:selectedPath];
        BOOL hov=!sel && hoveredIndex==(int)i && enabled;
        BOOL foc=viewFocused && cursor==(int)i;
        CGFloat cellR=round(MIN(NSWidth(cell),NSHeight(cell))*0.28);
        NSRect outer=NSInsetRect(cell,1,1);
        NSBezierPath *tileBg=[NSBezierPath bezierPathWithRoundedRect:outer xRadius:cellR yRadius:cellR];
        [LMRawColor(sel ? p.accentSoft : (hov ? LMMixHex(p.surfaceAltBg,p.ink,LMOpacityHover) : p.surfaceAltBg)) setFill];
        [tileBg fill];

        NSRect artRect=NSInsetRect(outer,5,5);
        int artSide=(int)round(MIN(NSWidth(artRect),NSHeight(artRect)));
        int artRad=MAX(6,(int)round(artSide*0.28));
        NSString *cacheKey=[NSString stringWithFormat:@"%@@%dx%d",text(entry,@"id"),artSide,artRad];
        NSImage *thumb=[thumbCache objectForKey:cacheKey];
        if (!thumb) {
            if ([thumbCache count]>60) [thumbCache removeAllObjects];
            thumb=lmPreclippedAvatarThumb([entry objectForKey:@"image"],artSide,artRad);
            if (thumb) [thumbCache setObject:thumb forKey:cacheKey];
        }
        if (thumb) {
            [thumb drawInRect:artRect fromRect:NSZeroRect operation:NSCompositeSourceOver
                fraction:enabled ? 1.0 : 0.55 respectFlipped:YES hints:nil];
        }

        [LMRawColor(sel ? p.accentFill : (hov ? p.borderStrong : p.border)) setStroke];
        [tileBg setLineWidth:sel ? LMStrokeFocus : LMStrokeRule];
        [tileBg stroke];

        if (foc) {
            [LMColorInk() setStroke];
            NSBezierPath *ring=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(outer,2.5,2.5)
                xRadius:MAX(4,cellR-2) yRadius:MAX(4,cellR-2)];
            [ring setLineWidth:LMStrokeFocus];
            [ring stroke];
        }
        if (sel) {
            CGFloat badge=18.0;
            NSRect br=NSMakeRect(NSMaxX(outer)-badge-3,NSMinY(outer)+3,badge,badge);
            [LMRawColor(p.accentFill) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:br] fill];
            [LMRawColor(p.onAccent) setStroke];
            NSBezierPath *chk=[NSBezierPath bezierPath];
            [chk setLineWidth:1.8]; [chk setLineCapStyle:NSRoundLineCapStyle]; [chk setLineJoinStyle:NSRoundLineJoinStyle];
            [chk moveToPoint:NSMakePoint(NSMinX(br)+5.0,NSMidY(br)+0.5)];
            [chk lineToPoint:NSMakePoint(NSMinX(br)+8.0,NSMidY(br)+3.5)];
            [chk lineToPoint:NSMakePoint(NSMaxX(br)-4.5,NSMidY(br)-3.0)];
            [chk stroke];
        }
    }
}
@end

@implementation WallpaperHeroRow
- (BOOL)isFlipped { return YES; }
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [wallpaperPath release];
    [previewImage release];
    [cachedPreviewKey release];
    [super dealloc];
}
- (void)layoutControls {
    NSRect b=[self bounds];
    if (NSWidth(b)<80 || !browseBtn) return;
    NSFont *font=LMFont(LMTypeLabelSize*textScale,NO);
    [browseBtn setFont:font];
    CGFloat bw=lmPrefButtonWidth(browseBtn,font,textScale);
    CGFloat bh=MAX(LMSizeControl,ceil([font defaultLineHeightForFont])+LMSpace3);
    BOOL narrow=NSWidth(b)<360;
    NSRect btnLog=narrow
        ? NSMakeRect(LMSpace3,NSHeight(b)-LMSpace3-bh,MIN(NSWidth(b)-2*LMSpace3,bw),bh)
        : NSMakeRect(NSWidth(b)-LMSpace4-bw,floor((NSHeight(b)-bh)/2),bw,bh);
    [browseBtn setFrame:LMLogicalRect(b,btnLog,rtl)];
}
- (void)setFrame:(NSRect)frame {
    [super setFrame:frame];
    [self layoutControls];
}
- (void)configure:(NSString *)wall button:(NSButton *)btn scale:(CGFloat)s rtl:(BOOL)rightToLeft {
    [wallpaperPath autorelease]; wallpaperPath=[wall copy];
    textScale=MAX(1.0,s); rtl=rightToLeft;
    if (browseBtn!=btn) { [browseBtn removeFromSuperview]; browseBtn=btn; }
    if (browseBtn && [browseBtn superview]!=self) [self addSubview:browseBtn];
    NSString *key=wall ?: @"";
    if (![key isEqual:cachedPreviewKey ?: @""]) {
        [cachedPreviewKey release]; cachedPreviewKey=[key copy];
        [previewImage release]; previewImage=nil;
        [self readPreview];
    }
    [self layoutControls];
    [self setNeedsDisplay:YES];
}
// The picture can be on a drive that answers late, so the row shows without it until it comes.
- (void)readPreview {
    NSString *leaf=wallpaperName(cachedPreviewKey);
    if (![leaf length]) return;
    NSMutableArray *files=[NSMutableArray arrayWithObjects:
        [@"/usr/share/backgrounds/lumenstep" stringByAppendingPathComponent:leaf],
        [@"backgrounds" stringByAppendingPathComponent:leaf],
        [@"/source/backgrounds" stringByAppendingPathComponent:leaf],nil];
    if ([cachedPreviewKey hasPrefix:@"/"]) [files insertObject:cachedPreviewKey atIndex:0];
    LMDiskAsk *ask=[[LMDisk shared] ask:@"wallpaper" path:[files objectAtIndex:0] context:pictureIn(files,448) work:readPicture];
    if ([ask answer]) { [previewImage autorelease]; previewImage=[[ask answer] retain]; [self setNeedsDisplay:YES]; }
}
- (void)diskAnswered:(NSNotification *)note {
    LMDiskAsk *ask=[note object];
    if (!previewImage && [ask answer] && [[ask kind] isEqual:@"wallpaper"]) [self readPreview];
}
- (id)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame]))
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(diskAnswered:)
                                                     name:LMDiskDidAnswerNotification object:nil];
    return self;
}
// Where the picture's name and what it is for go, wrapped, beside the picture.
- (NSRect)wordsForWidth:(CGFloat)width scale:(CGFloat)sc {
    BOOL narrow=width<360;
    CGFloat x=(narrow ? LMSpace3+92 : LMSpace4+112)+LMSpace3;
    CGFloat reserve=narrow || !browseBtn ? 0 : lmPrefButtonWidth(browseBtn,LMFont(LMTypeLabelSize*sc,NO),sc)+LMSpace3;
    CGFloat w=MAX(50,width-x-(narrow ? LMSpace3 : LMSpace4)-reserve);
    return NSMakeRect(x,0,w,aboutTextHeight(wallpaperDisplayTitle(wallpaperPath),LMFontWeight(LMTypeLabelSize*sc,LMTypeSemiBoldWeight),w)+2
        +aboutTextHeight(@"Desktop & sign-in background",LMFont(LMTypeCaptionSize*sc,NO),w)+2);
}
- (CGFloat)preferredHeightForWidth:(CGFloat)width scale:(CGFloat)s {
    CGFloat sc=MAX(1.0,s);
    CGFloat words=[self wordsForWidth:width scale:sc].size.height;
    if (width<360) return LMSpace3+MAX(58,words)+LMSpace3+
        MAX(LMSizeControl,ceil([LMFont(LMTypeLabelSize*sc,NO) defaultLineHeightForFont])+LMSpace3)+LMSpace3;
    return MAX(96,words+2*LMSpace3);
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    NSRect b=[self bounds];
    NSBezierPath *plate=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b,0.5,0.5)
        xRadius:LMRadiusWindow yRadius:LMRadiusWindow];
    [LMRawColor(p.controlBg) setFill]; [plate fill];
    [LMRawColor(p.border) setStroke]; [plate setLineWidth:LMStrokeRule]; [plate stroke];

    BOOL narrow=NSWidth(b)<360;
    CGFloat thumbW=narrow ? 92 : 112, thumbH=narrow ? 58 : 70;
    NSRect thumbLog=NSMakeRect(narrow ? LMSpace3 : LMSpace4,
        narrow ? LMSpace3 : floor((NSHeight(b)-thumbH)/2),thumbW,thumbH);
    NSRect thumb=LMLogicalRect(b,thumbLog,rtl);
    NSBezierPath *tClip=[NSBezierPath bezierPathWithRoundedRect:thumb xRadius:LMRadiusControl yRadius:LMRadiusControl];
    [NSGraphicsContext saveGraphicsState];
    [tClip addClip];
    if (previewImage && [previewImage size].width>0 && [previewImage size].height>0) {
        NSSize sz=[previewImage size];
        CGFloat targetAspect=NSWidth(thumb)/NSHeight(thumb), srcAspect=sz.width/sz.height;
        NSRect src=srcAspect>targetAspect
            ? NSMakeRect((sz.width-sz.height*targetAspect)/2,0,sz.height*targetAspect,sz.height)
            : NSMakeRect(0,(sz.height-sz.width/targetAspect)/2,sz.width,sz.width/targetAspect);
        [previewImage drawInRect:thumb fromRect:src operation:NSCompositeSourceOver fraction:1 respectFlipped:YES hints:nil];
    } else {
        // Stylized Dusk twilight landscape fallback when running without system backgrounds mounted.
        for (int band=0;band<16;band++) {
            double t=band/15.0;
            unsigned int sky=LMMixHex(0x1E2952u,0xD96B43u,t);
            [LMRawColor(sky) setFill];
            CGFloat bh=ceil(NSHeight(thumb)/16.0)+1;
            NSRectFill(NSMakeRect(NSMinX(thumb),NSMinY(thumb)+floor(t*NSHeight(thumb)),NSWidth(thumb),bh));
        }
        NSBezierPath *ridge=[NSBezierPath bezierPath];
        [ridge moveToPoint:NSMakePoint(NSMinX(thumb),NSMaxY(thumb))];
        [ridge lineToPoint:NSMakePoint(NSMinX(thumb),NSMaxY(thumb)-18)];
        [ridge curveToPoint:NSMakePoint(NSMaxX(thumb),NSMaxY(thumb)-14)
              controlPoint1:NSMakePoint(NSMinX(thumb)+thumbW*0.35,NSMaxY(thumb)-28)
              controlPoint2:NSMakePoint(NSMinX(thumb)+thumbW*0.70,NSMaxY(thumb)-10)];
        [ridge lineToPoint:NSMakePoint(NSMaxX(thumb),NSMaxY(thumb))];
        [ridge closePath];
        [LMRawColor(0x141B33u) setFill];
        [ridge fill];
    }
    [NSGraphicsContext restoreGraphicsState];
    [LMRawColor(p.borderStrong) setStroke];
    [tClip setLineWidth:1.0];
    [tClip stroke];

    NSRect words=[self wordsForWidth:NSWidth(b) scale:textScale];
    CGFloat ty=narrow ? LMSpace3+MAX(0,floor((thumbH-NSHeight(words))/2)) : floor((NSHeight(b)-NSHeight(words))/2);
    NSFont *titleFont=LMFontWeight(LMTypeLabelSize*textScale,LMTypeSemiBoldWeight);
    NSString *friendly=wallpaperDisplayTitle(wallpaperPath);
    CGFloat th=aboutTextHeight(friendly,titleFont,NSWidth(words))+2;
    NSTextAlignment side=rtl ? NSRightTextAlignment : NSLeftTextAlignment;
    aboutDrawWrapped(friendly,LMLogicalRect(b,NSMakeRect(NSMinX(words),ty,NSWidth(words),th),rtl),titleFont,LMRawColor(p.ink),side);
    aboutDrawWrapped(@"Desktop & sign-in background",LMLogicalRect(b,NSMakeRect(NSMinX(words),ty+th,NSWidth(words),NSHeight(words)-th),rtl),
        LMFont(LMTypeCaptionSize*textScale,NO),LMRawColor(p.muted),side);
}
@end

@implementation WallpaperGrid
- (BOOL)isFlipped { return YES; }
- (id)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) hoveredTile=-1;
    return self;
}
- (void)dealloc {
    if (tracking) { [self removeTrackingRect:tracking]; tracking=0; }
    [tiles release]; [super dealloc];
}
- (void)viewWillMoveToWindow:(NSWindow *)win {
    if (tracking) { [self removeTrackingRect:tracking]; tracking=0; }
    hoveredTile=-1;
    [super viewWillMoveToWindow:win];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    if (tracking) [self removeTrackingRect:tracking];
    tracking=[self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
}
- (void)mouseMoved:(NSEvent *)event {
    if (!columns) return;
    if (LMWindowHasActiveSheet([self window]) ||
        !LMViewAcceptsPointerAtWindowPoint(self,[event locationInWindow])) {
        if (hoveredTile!=-1) { hoveredTile=-1; [self setNeedsDisplay:YES]; }
        return;
    }
    NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
    int i=floor(p.y/rowHeight)*columns+floor(p.x/(tileWidth+10));
    int next=(i>=0 && i<total && NSPointInRect(p,[self tile:i])) ? i : -1;
    if (next!=hoveredTile) { hoveredTile=next; [self setNeedsDisplay:YES]; }
}
- (void)mouseExited:(NSEvent *)event {
    if (hoveredTile!=-1) { hoveredTile=-1; [self setNeedsDisplay:YES]; }
}
- (NSRect)tile:(int)i {
    return NSMakeRect(floor((i%columns)*(tileWidth+10)),(i/columns)*rowHeight,
                      floor(tileWidth),rowHeight-10);
}
- (void)fit {
    NSScrollView *scroll=[self enclosingScrollView];
    if (!scroll) return;
    CGFloat width=MAX(1,[scroll contentSize].width);
    int anchor=columns ? floor(NSMinY([self visibleRect])/rowHeight)*columns : 0;
    // Auto-hiding the scroller changes the available tile width.
    for (int pass=0;pass<2;pass++) {
        columns=MAX(1,floor((width+10)/178));
        tileWidth=(width+10)/columns-10;
        rowHeight=round((tileWidth-6)*9/16)+42;
        [self setFrameSize:NSMakeSize(width,MAX([scroll contentSize].height,
            ((total+columns-1)/columns)*rowHeight))];
        [scroll tile];
        if (width==[scroll contentSize].width) break;
        width=MAX(1,[scroll contentSize].width);
    }
    [self scrollPoint:NSMakePoint(0,NSMinY([self tile:anchor]))];
    [self setNeedsDisplay:YES];
}
- (void)configure:(NSDictionary *)gallery owner:(SettingsView *)view {
    owner=view;
    if (!tiles) tiles=[NSMutableDictionary new];
    int index=number(gallery,@"selected");
    if (generation==number(gallery,@"generation")) {
        NSArray *ids=[self lumenAccessibilityItemIDs];
        [self publishRows:ids selected:index>=0 && index<[ids count] ? [ids objectAtIndex:index] : nil];
        return;
    }
    generation=number(gallery,@"generation");
    total=number(gallery,@"total");
    waiting=NO; [tiles removeAllObjects];
    [self fit];
    NSMutableArray *ids=[NSMutableArray arrayWithCapacity:total];
    for (int i=0;i<total;i++) [ids addObject:[NSString stringWithFormat:@"%d/%d",generation,i]];
    [self publishRows:ids selected:index>=0 && index<total ? [ids objectAtIndex:index] : nil];
    // All backgrounds starts with LumenStep, even when a personal photo is active.
    cursor=number(gallery,@"index") ? MAX(0,index) : 0;
    [self scrollPoint:NSZeroPoint];
    if (cursor && cursor<total) [self scrollRectToVisible:[self tile:cursor]];
}
- (void)receive:(NSDictionary *)batch {
    if (number(batch,@"generation")!=generation) return;
    waiting=NO;
    int i=number(batch,@"start");
    for (NSDictionary *item in field(batch,@"items")) {
        if ([tiles objectForKey:[NSNumber numberWithInt:i]]) { i++; continue; }
        NSData *data=[[[NSData alloc] initWithBase64EncodedString:text(item,@"preview") options:0] autorelease];
        NSImage *image=[data length] ? [[[NSImage alloc] initWithData:data] autorelease] : nil;
        [self setNeedsDisplayInRect:[self tile:i]];
        [tiles setObject:[NSArray arrayWithObjects:text(item,@"name"),image,nil]
                  forKey:[NSNumber numberWithInt:i++]];
    }
    LMAccessibilityCollectionDidChange(self);
    [self requestPreviews];
}
- (BOOL)lumenAccessibilityIsGrid { return YES; }
- (NSString *)accessibilityLabel { return @"Wallpapers"; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i {
    NSArray *item=[tiles objectForKey:[NSNumber numberWithUnsignedInteger:i]];
    if (!item) return [NSString stringWithFormat:@"Wallpaper %lu, loading",(unsigned long)i+1];
    NSString *name=[item firstObject];
    return [NSString stringWithFormat:@"%@%@",wallpaperName(name),[name isEqual:[owner wallpaper]] ? @", selected" : @""];
}
- (NSRect)rectForRow:(NSUInteger)i { return i<total && columns ? [self tile:i] : NSZeroRect; }
- (BOOL)lumenAccessibilityFocusAtIndex:(NSUInteger)i {
    if (i>=total) return NO;
    cursor=i; return [super lumenAccessibilityFocusAtIndex:i];
}
- (BOOL)selectRow:(NSUInteger)i {
    if (i>=total || ![self lumenAccessibilityFocusAtIndex:i]) return NO;
    NSArray *item=[tiles objectForKey:[NSNumber numberWithUnsignedInteger:i]];
    if ([item count]<2) return NO;
    [owner send:@"gallery.pick" value:[item firstObject]]; return YES;
}
- (void)keyDown:(NSEvent *)event {
    NSString *keys=[event charactersIgnoringModifiers];
    if (![keys length]) return;
    unichar key=[keys characterAtIndex:0];
    if (key==' ' || key=='\r') { if (![event isARepeat]) [self activateRow:cursor]; return; }
    NSUInteger next=LMCollectionMove((LMCollectionLayout){.columns=columns,.count=total},cursor,key);
    if (next!=cursor) [self lumenAccessibilityFocusAtIndex:next];
}
- (void)requestPreviews {
    if (waiting || !total || !columns || ![self window]) return;
    NSRect viewport=[self visibleRect];
    if (NSIsEmptyRect(viewport)) return;
    int start=MAX(0,(int)floor(NSMinY(viewport)/rowHeight)*columns);
    // Fill the viewport first, then a screen on either side. Re-evaluate
    // on each reply so a jump skips the intervening originals.
    int end=MIN(total,(int)ceil(NSMaxY(viewport)/rowHeight)*columns);
    // Keep the lookahead distance constant as a partial row enters or leaves.
    int screen=((int)ceil(NSHeight(viewport)/rowHeight)+1)*columns;
    int next=-1;
    for (int i=start;i<MIN(total,end+screen);i++)
        if (![tiles objectForKey:[NSNumber numberWithInt:i]]) { next=i; break; }
    if (next<0)
        for (int i=MAX(0,start-screen);i<start;i++)
            if (![tiles objectForKey:[NSNumber numberWithInt:i]]) { next=i; break; }
    if (next<0) return;
    waiting=YES;
    [owner send:@"gallery.previews" value:[NSArray arrayWithObjects:
        [NSNumber numberWithInt:generation],[NSNumber numberWithInt:next],nil]];
}
- (void)drawRect:(NSRect)dirty {
    [LMColorWindowBg() set]; NSRectFill(dirty);
    if (!total || !columns) return;
    [self requestPreviews];
    NSRect viewport=[self visibleRect];
    int start=MAX(0,(int)floor(NSMinY(viewport)/rowHeight)*columns);
    int end=MIN(total,(int)ceil(NSMaxY(viewport)/rowHeight)*columns);
    // Retain nearby decoded images (168 × 94) across scroll reversals.
    int span=MAX(48,end-start+columns);
    if ([tiles count]>span)
        for (NSNumber *key in [tiles allKeys])
            if ([key intValue]<start-span || [key intValue]>=end+span)
                [tiles removeObjectForKey:key];
    for (int i=start;i<end;i++) {
        NSArray *item=[tiles objectForKey:[NSNumber numberWithInt:i]];
        NSRect cell=[self tile:i];
        if (!NSIntersectsRect(cell,dirty)) continue;
        NSString *name=[item firstObject];
        BOOL selected=[name isEqual:[owner wallpaper]];
        BOOL hovered=!selected && hoveredTile==i;
        BOOL focused=cursor==i && [[self window] firstResponder]==self;
        LMPalette pal=LMPaletteCurrent();
        CGFloat tileR=selected ? LMRadiusControlSelected : LMRadiusControl;
        CGFloat imgR=MAX(LMRadiusGroupInner,tileR-4);
        NSRect cardBox=NSInsetRect(cell,1,1);
        NSBezierPath *card=[NSBezierPath bezierPathWithRoundedRect:cardBox xRadius:tileR yRadius:tileR];
        [LMRawColor(selected ? pal.accentSoft : hovered ? LMMixHex(pal.controlBg,pal.ink,LMOpacityHover) : pal.controlBg) setFill];
        [card fill];
        [LMRawColor(selected ? pal.accentFill : hovered ? pal.borderStrong : pal.border) setStroke];
        [card setLineWidth:selected ? LMStrokeFocus : LMStrokeRule];
        [card stroke];
        NSRect r=NSMakeRect(cell.origin.x+4,cell.origin.y+4,cell.size.width-8,cell.size.height-32);
        NSBezierPath *imgPath=[NSBezierPath bezierPathWithRoundedRect:r xRadius:imgR yRadius:imgR];
        if ([item count]>1) {
            [NSGraphicsContext saveGraphicsState];
            [imgPath addClip];
            [(NSImage *)[item objectAtIndex:1] drawInRect:r fromRect:NSZeroRect operation:NSCompositeSourceOver
                fraction:1 respectFlipped:YES hints:nil];
            [NSGraphicsContext restoreGraphicsState];
        } else {
            [LMRawColor(pal.surfaceAltBg) setFill];
            [imgPath fill];
        }
        [[LMRawColor(selected ? pal.accentBorder : pal.border) colorWithAlphaComponent:0.45] setStroke];
        [imgPath setLineWidth:LMStrokeRule];
        [imgPath stroke];
        if (focused) {
            [LMRawColor(selected ? pal.ink : pal.accentFocus) setStroke];
            NSBezierPath *ring=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(cardBox,3,3)
                xRadius:MAX(LMRadiusGroupInner,tileR-2) yRadius:MAX(LMRadiusGroupInner,tileR-2)];
            [ring setLineWidth:LMStrokeFocus];
            [ring stroke];
        }
        NSString *caption=item ? ([item count]>1 ? wallpaperName(name) : @"Unavailable") : @"Loading…";
        LMDrawLabel(caption,NSMakeRect(cell.origin.x+9,NSMaxY(cell)-24,cell.size.width-18,LMTypeCaptionHeight),
                    LMFont(LMTypeCaptionSize,selected),LMRawColor(selected ? pal.accentText : pal.ink));
    }
}
- (void)mouseDown:(NSEvent *)event {
    if (!columns) return;
    NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
    int i=floor(p.y/rowHeight)*columns+floor(p.x/(tileWidth+10));
    NSArray *item=[tiles objectForKey:[NSNumber numberWithInt:i]];
    if ([item count]>1 && NSPointInRect(p,[self tile:i])) [self selectRow:i];
}
@end

@implementation DisplayArrangement
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (NSString *)accessibilityLabel {
    return [NSString stringWithFormat:@"Display arrangement, %d, %@ selected. %@",selected+1,
        [names objectAtIndex:selected],[self caption]];
}
- (BOOL)acceptsFirstResponder { return editable; }
- (BOOL)becomeFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (BOOL)resignFirstResponder { [self setNeedsDisplay:YES]; return YES; }
- (void)dealloc { [positions release]; [names release]; [super dealloc]; }
// What to do with the displays, on as many lines as it takes, under them.
- (NSString *)caption {
    return dragging>=0 ? @"Release to place the display. Press Esc to cancel." :
        activeCount<2 ? @"Select a display or press its number to change its settings." :
        @"Drag to arrange. Press a number to select a display, then use the arrow keys to move it.";
}
- (CGFloat)captionHeightForWidth:(CGFloat)width {
    return aboutTextHeight([self caption],
        LMFont(LMTypeCaptionSize*MAX(1,textScale),NO),MAX(80,width-2*LMSpace4))+2;
}
- (CGFloat)preferredHeightForWidth:(CGFloat)width {
    return LMSizeMessageRow*2+[self captionHeightForWidth:width]+LMSpace2;
}
- (void)configure:(NSDictionary *)screens owner:(SettingsView *)view scale:(CGFloat)scale {
    owner=view; textScale=scale;
    [names release]; names=[field(screens,@"names") retain];
    // Off displays stay selectable, but are never snap targets or part of a drag.
    NSMutableArray *tiles=[NSMutableArray arrayWithArray:field(screens,@"positions")];
    activeCount=[tiles count];
    NSMutableIndexSet *active=[NSMutableIndexSet indexSet];
    int right=0;
    for (NSArray *tile in tiles) {
        [active addIndex:[[tile objectAtIndex:5] intValue]];
        right=MAX(right,[[tile objectAtIndex:1] intValue]+[[tile objectAtIndex:3] intValue]);
    }
    for (int i=0;i<(int)[names count];i++) if (![active containsIndex:i]) {
        [tiles addObject:[NSArray arrayWithObjects:@"Off",[NSNumber numberWithInt:right],
            [NSNumber numberWithInt:0],[NSNumber numberWithInt:1280],[NSNumber numberWithInt:800],
            [NSNumber numberWithInt:i],nil]];
        right+=1280;
    }
    [positions release]; positions=[tiles copy];
    selected=number(screens,@"selected");
    editable=!number(screens,@"seconds") && !number(screens,@"busy");
    dragging=-1;
    [self setNeedsDisplay:YES];
}
// Tiles are ordered by activity. Their numbers follow the connected displays.
- (int)output:(int)i {
    return [[[positions objectAtIndex:i] objectAtIndex:5] intValue];
}
- (NSRect)monitor:(int)i {
    NSArray *o=[positions objectAtIndex:i];
    return NSMakeRect([[o objectAtIndex:1] intValue],[[o objectAtIndex:2] intValue],
                      [[o objectAtIndex:3] intValue],[[o objectAtIndex:4] intValue]);
}
- (NSRect)boundsExcept:(int)skip {
    NSRect all=NSZeroRect;
    for (int i=0;i<(int)[positions count];i++)
        if (i!=skip) all=NSUnionRect(all,[self monitor:i]);
    return all;
}
- (NSRect)place:(NSRect)r in:(NSRect)all {
    CGFloat room=NSHeight([self bounds])-[self captionHeightForWidth:NSWidth([self bounds])]-LMSpace2;
    CGFloat scale=MIN((NSWidth([self bounds])-36)/MAX(1,NSWidth(all)),(room-2*LMSpace3)/MAX(1,NSHeight(all)));
    return NSMakeRect(NSMidX([self bounds])+(NSMinX(r)-NSMidX(all))*scale,
                      room/2+(NSMinY(r)-NSMidY(all))*scale,
                      NSWidth(r)*scale,NSHeight(r)*scale);
}
// Snap to the closest exposed edge, preserving offsets along that edge.
- (NSRect)landingNear:(NSPoint)point {
    NSRect moving=[self monitor:dragging], best=moving;
    CGFloat distance=CGFLOAT_MAX, w=NSWidth(moving), h=NSHeight(moving);
    for (int i=0;i<activeCount;i++) {
        if (i==dragging) continue;
        NSRect other=[self monitor:i];
        CGFloat dx=MIN(64,MIN(w,NSWidth(other))), dy=MIN(64,MIN(h,NSHeight(other)));
        CGFloat x=MAX(NSMinX(other)-w+dx,MIN(point.x,NSMaxX(other)-dx));
        CGFloat y=MAX(NSMinY(other)-h+dy,MIN(point.y,NSMaxY(other)-dy));
        CGFloat xs[]={NSMinX(other),NSMidX(other)-w/2,NSMaxX(other)-w};
        CGFloat ys[]={NSMinY(other),NSMidY(other)-h/2,NSMaxY(other)-h};
        for (int k=0;k<3;k++) {
            if (fabs(xs[k]-x)<MIN(w,NSWidth(other))*0.08) x=xs[k];
            if (fabs(ys[k]-y)<MIN(h,NSHeight(other))*0.08) y=ys[k];
        }
        NSPoint edges[]={{NSMaxX(other),y},{NSMinX(other)-w,y},{x,NSMaxY(other)},{x,NSMinY(other)-h}};
        for (int k=0;k<4;k++) {
            moving.origin=edges[k];
            CGFloat d=hypot(point.x-moving.origin.x,point.y-moving.origin.y);
            if (d>=distance) continue;
            BOOL clear=YES;
            for (int j=0;j<activeCount;j++)
                if (j!=dragging && NSIntersectsRect(moving,[self monitor:j])) { clear=NO; break; }
            if (clear) { distance=d; best=moving; }
        }
    }
    return best;
}
- (void)center:(NSString *)s in:(NSRect)r top:(CGFloat)top size:(CGFloat)size bold:(BOOL)bold color:(int)color {
    CGFloat width=[s sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(size,bold)
        forKey:NSFontAttributeName]].width+3;
    width=MIN(width,MAX(1,NSWidth(r)-6));
    LMLabel(s,NSMidX(r)-width/2,top,width,size,bold,color);
}
- (void)drawMonitor:(int)i in:(NSRect)r {
    LMPalette p=LMPaletteCurrent();
    int output=[self output:i];
    BOOL on=dragging>=0 ? i==dragging : output==selected;
    int color=on ? p.onAccent : p.ink;
    if (NSWidth(r)<6 || NSHeight(r)<6) return;
    r=NSInsetRect(r,2,2);
    NSBezierPath *shape=[NSBezierPath bezierPathWithRoundedRect:r xRadius:7 yRadius:7];
    [LMRawColor(on ? p.accentFill : p.surfaceAltBg) setFill]; [shape fill];
    [LMRawColor(on ? p.accentFill : p.borderStrong) setStroke]; [shape setLineWidth:1]; [shape stroke];
    NSString *title=[names objectAtIndex:output];
    NSString *label=[NSString stringWithFormat:i<activeCount ? @"%d" : @"%d · Off",output+1];
    BOOL roomy=NSHeight(r)>=64 && NSWidth(r)>=70;
    // The number says which one it is. The name grows with the text until the display is full.
    CGFloat size=roomy ? 25 : MAX(9,MIN(18,NSHeight(r)-10)), words=LMTypeCaptionSize*MAX(1,textScale);
    if (i>=activeCount) size=MIN(size,MAX(9,NSWidth(r)/4));
    if (roomy) {
        CGFloat wide=[title sizeWithAttributes:[NSDictionary dictionaryWithObject:LMFont(words,YES) forKey:NSFontAttributeName]].width;
        words=MAX(11,MIN(words,floor(words*(NSWidth(r)-12)/MAX(1,wide))));
    }
    CGFloat line=ceil(words*1.45);
    CGFloat height=size+6+(roomy ? line : 0);
    CGFloat top=NSMidY(r)-height/2;
    [self center:label in:r top:top size:size bold:YES color:color];
    if (roomy) [self center:title in:r top:top+size+7 size:words bold:YES color:color];
}
- (void)drawRect:(NSRect)dirty {
    LMPalette p=LMPaletteCurrent();
    [LMColorWindowBg() set]; NSRectFill([self bounds]);
    BOOL focused=[[self window] firstResponder]==self;
    NSBezierPath *canvas=[NSBezierPath bezierPathWithRoundedRect:NSInsetRect([self bounds],1,1) xRadius:10 yRadius:10];
    [LMColorSurfaceBg() setFill]; [canvas fill];
    [(focused ? LMColorAccentText() : LMColorBorder()) setStroke];
    [canvas setLineWidth:focused ? 2 : 1]; [canvas stroke];
    [NSGraphicsContext saveGraphicsState]; [canvas addClip];
    NSRect all=[self boundsExcept:-1];
    for (int i=0;i<(int)[positions count];i++)
        if (i!=dragging) [self drawMonitor:i in:[self place:[self monitor:i] in:all]];
    if (dragging>=0) {
        NSRect target=NSInsetRect([self place:landing in:all],3,3);
        NSBezierPath *ghost=[NSBezierPath bezierPathWithRoundedRect:target xRadius:7 yRadius:7];
        CGFloat dash[]={5,4};
        [LMColorAccentSoft() setFill]; [ghost fill];
        [ghost setLineDash:dash count:2 phase:0]; [ghost setLineWidth:2];
        [LMColorAccentText() setStroke]; [ghost stroke];
        NSRect moving=[self place:[self monitor:dragging] in:[self boundsExcept:-1]];
        moving.origin=dragOrigin;
        [self drawMonitor:dragging in:moving];
    }
    [NSGraphicsContext restoreGraphicsState];
    CGFloat caption=[self captionHeightForWidth:NSWidth([self bounds])];
    aboutDrawWrapped([self caption],NSMakeRect(LMSpace4,NSHeight([self bounds])-caption-LMSpace2,NSWidth([self bounds])-2*LMSpace4,caption),
        LMFont(LMTypeCaptionSize*MAX(1,textScale),NO),LMRawColor(p.muted),NSCenterTextAlignment);
}
- (void)mouseDown:(NSEvent *)event {
    if (!editable) return;
    [[self window] makeFirstResponder:self];
    NSPoint start=[self convertPoint:[event locationInWindow] fromView:nil];
    NSRect all=[self boundsExcept:-1], from=NSZeroRect;
    int hit=-1;
    for (int i=0;i<(int)[positions count] && hit<0;i++) {
        from=[self place:[self monitor:i] in:all];
        if (NSPointInRect(start,from)) hit=i;
    }
    int output=hit<0 ? -1 : [self output:hit];
    if (output<0) return;
    NSRect original=[self monitor:hit];
    CGFloat scale=NSWidth(from)/MAX(1,NSWidth(original));
    BOOL canceled=NO;
    // The event-tracking mode leaves socket updates queued until the drop,
    // so a refresh can't rebuild the page under the pointer.
    while (YES) {
        event=[[self window] nextEventMatchingMask:NSLeftMouseDraggedMask|NSLeftMouseUpMask|NSKeyDownMask
            untilDate:[NSDate distantFuture] inMode:NSEventTrackingRunLoopMode dequeue:YES];
        if (!event) { canceled=YES; break; }
        if ([event type]==NSKeyDown) {
            if ([[event characters] isEqual:@"\033"]) { canceled=YES; break; }
            continue;
        }
        NSPoint p=[self convertPoint:[event locationInWindow] fromView:nil];
        CGFloat dx=p.x-start.x, dy=p.y-start.y;
        if (dragging>=0 || (hypot(dx,dy)>=5 && activeCount>1 && hit<activeCount)) {
            dragging=hit;
            dragOrigin=NSMakePoint(
                MAX(2,MIN(NSWidth([self bounds])-NSWidth(from)-2,NSMinX(from)+dx)),
                MAX(2,MIN(NSHeight([self bounds])-NSHeight(from)-2,NSMinY(from)+dy)));
            landing=[self landingNear:NSMakePoint(NSMinX(original)+dx/scale,NSMinY(original)+dy/scale)];
        }
        if ([event type]==NSLeftMouseUp) break;
        [self display]; [[self window] flushWindow];
    }
    BOOL move=!canceled && dragging>=0 && !NSEqualRects(landing,original);
    dragging=-1;
    [self setNeedsDisplay:YES];
    if (canceled) return;
    if (move) [owner send:@"display.place" value:[NSArray arrayWithObjects:
        [[positions objectAtIndex:hit] objectAtIndex:0],
        [NSNumber numberWithInt:round(NSMinX(landing))], [NSNumber numberWithInt:round(NSMinY(landing))],nil]];
    else if (output!=selected) [owner send:@"display.select" value:[NSNumber numberWithInt:output]];
}
- (void)keyDown:(NSEvent *)event {
    NSString *keys=[event charactersIgnoringModifiers];
    unichar key=[keys length] ? [keys characterAtIndex:0] : 0;
    if (key=='\t' && !([event modifierFlags] & NSShiftKeyMask)) { [[self window] selectNextKeyView:self]; return; }
    if (key=='\t' || key==NSBackTabCharacter) { [[self window] selectPreviousKeyView:self]; return; }
    NSString *direction=key==NSLeftArrowFunctionKey ? @"left" : key==NSRightArrowFunctionKey ? @"right" :
        key==NSUpArrowFunctionKey ? @"above" : key==NSDownArrowFunctionKey ? @"below" : nil;
    if (editable && direction) {
        if (![event isARepeat] && activeCount>1) [owner send:@"display.move" value:direction];
        return;
    }
    if (editable && (key==NSPageUpFunctionKey || key==NSPageDownFunctionKey)) {
        int count=[names count], step=key==NSPageUpFunctionKey ? -1 : 1;
        [owner send:@"display.select" value:[NSNumber numberWithInt:(selected+count+step)%count]];
        return;
    }
    if (editable && key>='1' && key<='9' && key-'1'<(int)[names count]) {
        [owner send:@"display.select" value:[NSNumber numberWithInt:key-'1']]; return;
    }
    [super keyDown:event];
}
@end

@implementation SettingsList
- (id)initWithFrame:(NSRect)frame {
    if ((self=[super initWithFrame:frame])) { hoveredRow=pressedRow=-1; }
    return self;
}
- (void)dealloc {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    if (tracking) { [self removeTrackingRect:tracking]; tracking=0; }
    [super dealloc];
}
- (void)viewWillMoveToWindow:(NSWindow *)win {
    if (tracking) { [self removeTrackingRect:tracking]; tracking=0; }
    hoveredRow=-1;
    [super viewWillMoveToWindow:win];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    if (tracking) [self removeTrackingRect:tracking];
    tracking=[self addTrackingRect:[self bounds] owner:self userData:NULL assumeInside:NO];
}
- (NSInteger)rowIndexAtPoint:(NSPoint)p {
    for (NSUInteger i=0;i<[[self lumenAccessibilityItemIDs] count];i++)
        if (NSPointInRect(p,[self rectForRow:i])) return (NSInteger)i;
    return -1;
}
- (void)mouseMoved:(NSEvent *)event {
    if (LMWindowHasActiveSheet([self window]) ||
        !LMViewAcceptsPointerAtWindowPoint(self,[event locationInWindow])) {
        if (hoveredRow!=-1) { hoveredRow=-1; [self setNeedsDisplay:YES]; }
        return;
    }
    NSInteger next=[self rowIndexAtPoint:[self convertPoint:[event locationInWindow] fromView:nil]];
    if (next!=hoveredRow) { hoveredRow=next; [self setNeedsDisplay:YES]; }
}
- (void)mouseExited:(NSEvent *)event {
    if (hoveredRow!=-1) { hoveredRow=-1; [self setNeedsDisplay:YES]; }
}
- (void)releaseRowPress {
    pressedRow=-1;
    [self setNeedsDisplay:YES];
}
- (void)drawRowBackground:(NSUInteger)i inRect:(NSRect)r selected:(BOOL)isSelected {
    LMPalette p=LMPaletteCurrent();
    BOOL isHovered=(NSInteger)i==hoveredRow;
    BOOL isPressed=(NSInteger)i==pressedRow;
    double press=isPressed ? MAX(0.0,rowMotion.press.value) : 0.0;
    if (!isSelected && (isHovered || isPressed)) {
        double wash=isPressed ? MAX(LMOpacityHover,rowMotion.wash.value) : LMOpacityHover;
        CGFloat radius=LMInterpolateRadius(LMRadiusSelection,LMRadiusControlPressed,press);
        NSBezierPath *path=[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius];
        [LMRawColor(LMMixHex(p.sidebarBg,p.ink,MIN(LMOpacityPressed,wash))) setFill];
        [path fill];
    }
}
- (CGFloat)iconScaleForRow:(NSUInteger)i {
    if ((NSInteger)i!=pressedRow) return 1.0;
    return MAX(0.90,1.0-0.06*MAX(0.0,rowMotion.press.value));
}
- (SettingsView *)owner { return (SettingsView *)[[self enclosingScrollView] superview]; }
- (NSString *)accessibilityLabel { return @"Settings categories and results"; }
- (NSRect)rectForRow:(NSUInteger)i { return [[self owner] rectForRow:i]; }
- (NSString *)findTitleForRow:(NSUInteger)i { return [[self owner] rowName:i]; }
- (NSString *)lumenAccessibilityLabelAtIndex:(NSUInteger)i { return [[self owner] rowName:i]; }
- (BOOL)selectRow:(NSUInteger)i { return [[self owner] select:i open:NO]; }
- (BOOL)activateRow:(NSUInteger)i { return [[self owner] select:i open:YES]; }
- (void)drawRect:(NSRect)dirty {
    LMControlUpdate(&rowMotion,self,YES,hoveredRow!=-1,pressedRow!=-1,NO);
    [[self owner] drawPane:self];
}
- (void)mouseDown:(NSEvent *)event {
    NSInteger i=[self rowIndexAtPoint:[self convertPoint:[event locationInWindow] fromView:nil]];
    if (i>=0) {
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(releaseRowPress) object:nil];
        pressedRow=i;
        LMControlActivate(&rowMotion,self);
        [self performSelector:@selector(releaseRowPress) withObject:nil afterDelay:0.08];
        [[self window] makeFirstResponder:self];
        [self activateRow:(NSUInteger)i];
    }
}
@end
// Keep the confirmation on the owning Wayland surface even during a modeset.
// The service owns the deadline. The animation only changes presentation.
@interface DisplaySheet : NSView {
    SettingsView *owner;
    NSButton *revert, *keep;
    NSString *change;
    int seconds;
    CGFloat offset;
    LMSpring travel, scrim;
    NSTimeInterval requested;
    BOOL resolved, keyboard, keepSelected;
}
- (void)present:(SettingsView *)view seconds:(int)value change:(NSString *)summary;
- (void)update:(int)value;
@end

@implementation DisplaySheet
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (NSString *)accessibilityRole { return NSAccessibilitySheetRole; }
- (NSString *)accessibilityLabel {
    return [NSString stringWithFormat:@"Keep display changes? %@ Previous settings return in %d seconds.",change,seconds];
}
- (BOOL)lumenBlocksScrollMomentum { return YES; }
- (void)dealloc {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [change release]; [super dealloc];
}
- (void)removeFromSuperview {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [super removeFromSuperview];
}
- (void)positionButtons {
    CGFloat x=floor(NSMidX([self bounds]));
    [revert setFrame:NSMakeRect(x-138,91+offset+([change length] ? LMSpace6 : 0),116,34)];
    [keep setFrame:NSMakeRect(x-12,91+offset+([change length] ? LMSpace6 : 0),150,34)];
}
- (void)layoutButtons {
    [self positionButtons];
    [self setNeedsDisplay:YES];
}
- (void)resizeSubviewsWithOldSize:(NSSize)old { [self layoutButtons]; }
- (void)present:(SettingsView *)view seconds:(int)value change:(NSString *)summary {
    owner=view; seconds=value; change=[summary copy];
    NSView *root=[[view window] contentView];
    [self setFrame:[root bounds]];
    [self setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    [root addSubview:self];
    LMWindowRefreshOccludedTracking([view window]);
    revert=[[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    keep=[[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [revert setTitle:@"Revert"]; [revert setKeyEquivalent:@"\r"];
    [keep setTitle:@"Keep Changes"];
    for (NSButton *b in [NSArray arrayWithObjects:revert,keep,nil]) {
        [b setTarget:self]; [b setAction:@selector(resolve:)];
        [self addSubview:b];
    }
    [[self window] makeFirstResponder:self];
    NSTimeInterval now=LMMotionNow();
    BOOL reduced=LMReducedMotion();
    travel=(LMSpring){.value=-164,.destination=-164};
    scrim=(LMSpring){.value=0,.destination=0};
    LMSpringTargetSpatial(&travel,0,now,LMSpringSpatialDefault,0.25,reduced);
    LMSpringTargetSpec(&scrim,1,now,LMSpringEffectsDefault,reduced);
    offset=travel.value;
    [self layoutButtons];
    NSAccessibilityPostNotificationWithUserInfo(self,NSAccessibilityAnnouncementRequestedNotification,
        [NSDictionary dictionaryWithObject:[self accessibilityLabel] forKey:NSAccessibilityAnnouncementKey]);
}
- (void)update:(int)value {
    if (seconds!=value) { seconds=value; [self setNeedsDisplay:YES]; }
}
- (void)resolve:(id)sender {
    if (resolved) return;
    resolved=YES;
    [owner send:sender==keep ? @"display.keep" : @"display.revert" value:nil];
}
- (void)keyDown:(NSEvent *)event {
    NSString *key=[event charactersIgnoringModifiers];
    if ([key isEqual:@"\033"]) [self resolve:revert];
    else if ([key isEqual:@"\t"] || [key isEqual:@"\031"])
    {
        keepSelected=keyboard && !keepSelected; keyboard=YES;
        [self setNeedsDisplay:YES];
    }
    else if ([key isEqual:@" "] || [key isEqual:@"\r"])
        [self resolve:keepSelected ? keep : revert];
}
- (void)scrollWheel:(NSEvent *)event { (void)event; }
- (void)mouseDown:(NSEvent *)event { (void)event; }
- (void)rightMouseDown:(NSEvent *)event { (void)event; }
- (void)otherMouseDown:(NSEvent *)event { (void)event; }
- (void)mouseMoved:(NSEvent *)event { (void)event; }
- (void)drawRect:(NSRect)dirty {
    NSTimeInterval now=LMMotionNow();
    BOOL moving=LMSpringAdvance(&travel,now);
    moving|=LMSpringAdvance(&scrim,now);
    if (offset!=travel.value) { offset=travel.value; [self positionButtons]; }
    if (moving) LMRequestFrame(self,&requested);
    LMPalette p=LMPaletteCurrent();
    CGFloat alpha=(p.dark ? LMOpacityScrimDark : LMOpacityScrimLight)*MAX(0.0,MIN(1.0,scrim.value));
    [[NSColor colorWithCalibratedWhite:0 alpha:alpha] setFill];
    NSRectFillUsingOperation([self bounds],NSCompositeSourceOver);
    CGFloat width=MIN(LMSizeSheet,NSWidth([self bounds])-2*LMSpace4);
    CGFloat x=floor((NSWidth([self bounds])-width)/2);
    CGFloat extra=[change length] ? LMSpace6 : 0;
    NSRect box=NSMakeRect(x,offset-24,width,170+extra);
    [NSGraphicsContext saveGraphicsState];
    NSShadow *shadow=[[[NSShadow alloc] init] autorelease];
    [shadow setShadowOffset:NSMakeSize(0,-4)]; [shadow setShadowBlurRadius:12]; [shadow set];
    [LMColorSurfaceBg() setFill];
    [[NSBezierPath bezierPathWithRoundedRect:box xRadius:LMRadiusWindow yRadius:LMRadiusWindow] fill];
    [NSGraphicsContext restoreGraphicsState];
    if (keyboard) {
        [LMColorAccent() setStroke];
        NSBezierPath *ring=[NSBezierPath bezierPathWithRoundedRect:
            NSInsetRect([(keepSelected ? keep : revert) frame],-2,-2) xRadius:9 yRadius:9];
        [ring setLineWidth:2]; [ring stroke];
    }
    drawCategory(3,x+23,offset+20,p.accentText);
    LMLabel(@"Keep display changes?",x+56,offset+17,width-62,16,YES,p.ink);
    NSString *line=[NSString stringWithFormat:@"Previous settings return in %d second%@.",seconds,seconds==1 ? @"" : @"s"];
    if (extra) LMLabel(change,x+24,offset+46,width-48,LMTypeLabelSize,NO,p.ink);
    LMLabel(line,x+24,offset+46+extra,width-48,12,NO,p.muted);
    LMFill(NSMakeRect(x+24,offset+73+extra,(width-48),4),p.border,2);
    LMFill(NSMakeRect(x+24,offset+73+extra,(width-48)*MIN(1,seconds/15.0),4),p.accentFill,2);
}
@end

// A message with the whole state, not a picture, a sound level or the countdown for a display.
static BOOL wholeState(id message) {
    return [message isKindOfClass:[NSDictionary class]] && ![message objectForKey:@"previews"]
        && ![message objectForKey:@"micPeak"] && !number(field(message,@"screens"),@"seconds");
}

// Intercept recording before the app's own menu equivalents or text editor.
@interface SettingsApplication : NSApplication @end
@implementation SettingsApplication
- (void)sendEvent:(NSEvent *)event {
    id view=[[self keyWindow] contentView];
    if ([view isKindOfClass:[SettingsView class]] && [view captureShortcut:event]) return;
    [super sendEvent:event];
}
@end

@interface SettingsWindow : LMUtilityWindow
@end
@implementation SettingsWindow
- (BOOL)validateMenuItem:(id<NSMenuItem>)item {
    SettingsView *view=(id)[self contentView];
    if (sel_isEqual([item action],@selector(undo:))) return [view canReverse:@"canUndo"];
    if (sel_isEqual([item action],@selector(redo:))) return [view canReverse:@"canRedo"];
    return [super validateMenuItem:item];
}
- (void)undo:(id)sender {
    SettingsView *view=(id)[self contentView];
    if ([view editingStudio]) { [view studioCommand:@"folio.earlier" sender:nil]; return; }
    if ([view canReverse:@"canUndo"]) [view send:@"undo" value:nil];
}
- (void)redo:(id)sender {
    SettingsView *view=(id)[self contentView];
    if ([view editingStudio]) { [view studioCommand:@"folio.later" sender:nil]; return; }
    if ([view canReverse:@"canRedo"]) [view send:@"redo" value:nil];
}
- (BOOL)preferenceShortcut:(NSEvent *)event {
    if (!([event modifierFlags]&(NSControlKeyMask|NSCommandKeyMask)) ||
        ![[[event charactersIgnoringModifiers] lowercaseString] isEqual:@"z"] ||
        [[self firstResponder] isKindOfClass:[NSText class]]) return NO;
    if ([event modifierFlags]&NSShiftKeyMask) [self redo:nil]; else [self undo:nil];
    return YES;
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    // Wayland dispatches command equivalents before the key-down event.
    return [self preferenceShortcut:event] || [super performKeyEquivalent:event];
}
- (void)sendEvent:(NSEvent *)event {
    if ([event type]==NSKeyDown) {
        for (NSView *sub in [[[self contentView] subviews] reverseObjectEnumerator]) {
            if ([sub isHidden]) continue;
            if ([sub isKindOfClass:[LMReview class]]) {
                LMReview *review=(LMReview *)sub;
                if ([review performKeyEquivalent:event]) return;
                if ([event modifierFlags] & (NSCommandKeyMask|NSControlKeyMask)) {
                    if ([[event charactersIgnoringModifiers] isEqual:@"w"]) [review cancel:self];
                    return;
                }
                [super sendEvent:event]; return;
            }
            if ([sub isKindOfClass:[LMChoiceMenu class]]) { [super sendEvent:event]; return; }
            if ([sub isKindOfClass:[DisplaySheet class]]) {
                [(DisplaySheet *)sub keyDown:event]; return;
            }
        }
        if ([[self firstResponder] isKindOfClass:[LMChoiceMenu class]]) { [super sendEvent:event]; return; }
    }
    if ([event type]==NSKeyDown && ([event modifierFlags] & (NSControlKeyMask|NSCommandKeyMask))) {
        NSString *key=[[event charactersIgnoringModifiers] lowercaseString];
        if ([self preferenceShortcut:event]) return;
        if ([key isEqual:@"f"]) { [(SettingsView *)[self contentView] search]; return; }
        if ([key isEqual:@"a"] && [[self firstResponder] isKindOfClass:[NSText class]]) {
            [(NSText *)[self firstResponder] selectAll:nil]; return;
        }
    }
    if ([event type]==NSKeyDown && [(SettingsView *)[self contentView] handleSearchKey:event]) return;
    [super sendEvent:event];
}
@end

@interface SettingsView (BackupsRestore)
- (void)backupsPage;
- (void)backupsPlaceNotes:(NSMutableSet *)now;
- (void)backupsAction:(NSString *)key sender:(NSControl *)sender;
@end

static NSDictionary *backupsSheetTestInfo(NSWindow *window);

// Keep the spoken name stable while the tooltip names the next destination.
@interface SettingsArrow : LMBarButton @end
@implementation SettingsArrow
- (NSString *)accessibilityLabel { return [self command]; }
@end

#include "NativeFolioPreview.inc"
#include "NativeFolioGallery.inc"

#include "NativeFolioTryPanel.inc"
@implementation SettingsView
- (BOOL)editingStudio { return page==4 && folioEdit && !folioImport && !sheet && !decision && ![self folioTryIsActive]; }
- (BOOL)canReverse:(NSString *)key {
    if ([self editingStudio]) return [key isEqual:@"canUndo"] ? versionIndex>0 : versionIndex+1<[versions count];
    return !sheet && !pairingSheet && !decision && number(state,key); }
- (DisplaySheet *)displaySheet { return sheet; }
- (NSString *)wallpaper { return text(state,@"wallpaper"); }
- (BOOL)isFlipped { return YES; }
- (LMScrollView *)pane:(NSView *)document {
    LMScrollView *scroll=[[[LMScrollView alloc] initWithFrame:[self bounds]] autorelease];
    [scroll setBorderType:NSNoBorder]; [scroll setDrawsBackground:NO];
    [scroll setHasVerticalScroller:YES]; [scroll setAutohidesScrollers:YES];
    [scroll setDocumentView:document]; [self addSubview:scroll];
    return scroll;
}
- (NSRect)rectForRow:(NSUInteger)i { return i<visibleCount ? visible[i].rect : NSZeroRect; }
- (NSString *)rowName:(NSUInteger)i {
    if (i>=visibleCount) return nil;
    SidebarRow r=visible[i];
    return r.destination ? [NSString stringWithFormat:@"%@, %@",r.destination->name,r.item->title] : r.item->title;
}
- (void)sidebarShowPage:(LMPane)destination { detail=destination==LMDetail; }
- (void)layoutPanes {
    if (!sidebar || !content) return;
    NSRect bounds=[self bounds];
    CGFloat h=NSHeight(bounds);
    CGFloat line=ceil(LMTypeLabelHeight*scale);
    CGFloat target=MAX(LMSizeTarget,line+LMSpace3);
    rtl=[self userInterfaceLayoutDirection]==NSUserInterfaceLayoutDirectionRightToLeft;
    CGFloat widestCat=0;
    for (int i=0;i<PageCount;i++) {
        CGFloat tw=LMStableTextWidth(settingsPages[i].title,LMTypeLabelSize*scale,LMTypeSemiBoldWeight);
        if (tw>widestCat) widestCat=tw;
    }
    CGFloat nav=MAX(LMLayoutNavigationInitial,ceil(widestCat)+LMSizeIcon+LMSpace2*5+[NSScroller scrollerWidth]+LMSpace2);
    LMLayout layout=LMSidebarColumns(self,self,@selector(layoutPanes),
        bounds,(LMColumnOptions){.hasNavigation=YES,.rtl=rtl,
        .navigationMin=nav,.navigationWidth=nav,.detailMin=LMLayoutSettingsWidth-LMLayoutNavigationMin,
        .page=detail ? LMDetail : LMNavigation});
    compact=NSIsEmptyRect(layout.navigation)||NSIsEmptyRect(layout.detail);
    BOOL hideNav=NSIsEmptyRect(layout.navigation);
    [search setHidden:hideNav]; [caption setHidden:hideNav]; [sidebar setHidden:hideNav];
    [back setHidden:!compact || !detail]; [content setHidden:NSIsEmptyRect(layout.detail)];
    BOOL showFeedback=![content isHidden] && visibleCount;
    [feedback setHidden:!showFeedback || ![[status stringValue] length]];
    BOOL firewallVisible=state && visibleCount && page==FirewallPage && ![content isHidden];
    if (firewallVisible!=firewallPageSeen) {
        firewallPageSeen=firewallVisible;
        [self send:@"firewall.pageActive" value:[NSNumber numberWithBool:firewallVisible] from:nil];
    }
    [undoLayout setHidden:!showFeedback || page!=3 || !number(state,@"canUndoLayout")];
    [undoLayout setEnabled:!number(field(state,@"screens"),@"busy")];
    [undoLayout setTarget:[self window]];
    id responder=[[self window] firstResponder];
    if (!decision && !sheet && [responder isKindOfClass:[NSView class]] && [responder isHiddenOrHasHiddenAncestor])
        [[self window] makeFirstResponder:detail ? (NSView *)back : list];
    NSString *backTitle=[self historyTitle:LMNavigateBack];
    NSString *forwardTitle=[self historyTitle:LMNavigateForward];
    [historyBackButton configure:@"Back" label:@"" selected:NO palette:LMPaletteCurrent()];
    [historyForwardButton configure:@"Forward" label:@"" selected:NO palette:LMPaletteCurrent()];
    [historyBackButton setEnabled:backTitle!=nil];
    [historyForwardButton setEnabled:forwardTitle!=nil];
    [historyBackButton setToolTip:backTitle ? [NSString stringWithFormat:@"Back to %@ (Alt+Left)",backTitle] : @"Back (Alt+Left)"];
    [historyForwardButton setToolTip:forwardTitle ? [NSString stringWithFormat:@"Forward to %@ (Alt+Right)",forwardTitle] : @"Forward (Alt+Right)"];
    NSRect header=hideNav ? bounds : layout.navigation;
    CGFloat arrows=2*LMSizeTarget+LMSpace1;
    CGFloat left=NSMinX(header)+LMSpace3, w=NSWidth(header)-LMSpace6;
    NSFont *labelFont=LMFont(LMTypeCaptionSize*scale,YES);
    CGFloat labelWidth=w-arrows-LMSpace2;
    [back setFont:LMFont(LMTypeLabelSize*scale,NO)];
    CGFloat needed=hideNav ? lmPrefButtonWidth(back,[back font],scale) : ceil([labelFont widthOfString:[caption stringValue]]);
    BOOL beside=needed<=labelWidth;
    CGFloat rowHeight=beside ? MAX(LMSizeTarget,hideNav ? target : line) : LMSizeTarget;
    CGFloat buttonX=left+w-arrows, buttonY=LMSpace1+floor((rowHeight-LMSizeTarget)/2);
    [historyBackButton setFrame:LMLogicalRect(header,NSMakeRect(buttonX,buttonY,LMSizeTarget,LMSizeTarget),rtl)];
    [historyForwardButton setFrame:LMLogicalRect(header,NSMakeRect(buttonX+LMSizeTarget+LMSpace1,buttonY,LMSizeTarget,LMSizeTarget),rtl)];
    CGFloat labelY=LMSpace1+(beside ? floor((rowHeight-(hideNav ? target : line))/2) : rowHeight+LMSpace1);
    CGFloat top=0;
    if (hideNav) {
        [back setFrame:LMLogicalRect(header,NSMakeRect(left,labelY,MIN(needed,w),target),rtl)];
        top=NSMaxY([back frame]);
    } else {
        NSRect n=layout.navigation;
        [caption setFrame:LMLogicalRect(n,NSMakeRect(left,labelY,beside ? labelWidth : w,line),rtl)];
        [caption setFont:labelFont];
        [caption setTextColor:LMColorInk()];
        CGFloat searchY=MAX(NSMaxY([caption frame]),NSMaxY([historyBackButton frame]))+LMSpace1;
        [search setFrame:NSMakeRect(left,searchY,w,target)];
        [search setFont:LMFont(LMTypeLabelSize*scale,NO)];
        CGFloat start=NSMaxY([search frame])+LMSpace2;
        [sidebar setFrame:NSMakeRect(NSMinX(n),start,NSWidth(n),MAX(1,h-start))];
        CGFloat rowH=MAX(LMSizeRow,line+LMSpace4);
        for (int pass=0;pass<2;pass++) {
            sidebarHeight=LMSpace1;
            for (int i=0;i<visibleCount;i++) {
                SidebarRow *r=visible+i;
                if (r->divider) sidebarHeight+=LMSpace4;
                r->rect=NSMakeRect(LMSpace2,sidebarHeight,[sidebar contentSize].width-LMSpace4,
                    rowH+(r->destination ? ceil(LMTypeCaptionHeight*scale) : 0));
                sidebarHeight+=NSHeight(r->rect);
            }
            [list setFrameSize:NSMakeSize([sidebar contentSize].width,MAX(sidebarHeight+LMSpace2,[sidebar contentSize].height))];
            [sidebar tile];
        }
        [list setNeedsDisplay:YES];
    }
    if (![content isHidden]) {
        NSRect d=layout.detail;
        CGFloat x=NSMinX(d), w=NSWidth(d);
        BOOL pageBusy=(page==0 && number(state,@"networkBusy")) ||
            (page==15 && (number(field(state,@"bluetooth"),@"busy") || number(field(state,@"bluetooth"),@"discovering"))) ||
            (page==16 && (number(field(state,@"continuity"),@"scanning"))) ||
            (page==18 && (number(field(state,@"printers"),@"busy") || number(field(state,@"printers"),@"searching"))) ||
            (page==9 && (number(field(state,@"online"),@"busy") || !number(field(state,@"online"),@"loaded"))) ||
            (page==11 && number(field(state,@"profile"),@"busy")) ||
            (page==21 && number(field(state,@"timeZone"),@"busy")) ||
            (page==3 && number(field(state,@"screens"),@"busy")) ||
            (page==14 && (number(field(state,@"about"),@"busy") || number(field(state,@"computerName"),@"busy")));
        if (pageBusy) {
            [busyIndicator setLabel:page==0 ? @"Updating Wi-Fi" : page==15 ? @"Searching for Bluetooth devices" :
                page==16 ? @"Looking for phones" :
                page==18 ? (number(field(state,@"printers"),@"searching") ? @"Searching for printers" : @"Updating printers") :
                page==9 ? @"Updating accounts" :
                page==3 ? @"Changing the display" :
                page==14 ? (number(field(state,@"computerName"),@"busy") ?
                    @"Waiting for permission to change the computer name" : @"Loading system information") :
                page==21 ? @"Waiting for permission to change the time zone" : @"Saving profile"];
            [busyIndicator setWorkingDelayed:YES];
        } else {
            [busyIndicator setWorkingDelayed:NO];
        }
        // The indicator shows itself a moment after the work starts. Its place is kept from the start,
        // so it never appears wherever it was last.
        BOOL showBusy=pageBusy;
        CGFloat footer=([feedback isHidden] && [undoLayout isHidden] && !showBusy) ? 0 : 2*line+LMSpace4;
        CGFloat measure=LMFormWidth(w,LMPageInset(w));
        if (footer>0) {
            CGFloat fx=x+floor((w-measure)/2);
            CGFloat side=showBusy ? round(LMSizeLoading*scale) : 0;
            if (showBusy) {
                NSRect band=NSMakeRect(fx,h-footer+LMSpace2,measure,MAX(side,footer-LMSpace2));
                [busyIndicator setFrame:LMLogicalRect(band,NSMakeRect(fx,h-footer+LMSpace2,side,side),rtl)];
            }
            CGFloat textLead=showBusy ? (side+LMSpace2) : 0;
            CGFloat tail=0;
            if (![undoLayout isHidden]) {
                [undoLayout setFont:LMFont(LMTypeLabelSize*scale,NO)];
                CGFloat bw=lmPrefButtonWidth(undoLayout,[undoLayout font],scale);
                tail=bw+LMSpace2;
                [undoLayout setFrame:NSMakeRect(rtl ? fx : fx+measure-bw,h-footer+LMSpace1,bw,target)];
            }
            [feedback setFrame:NSMakeRect(fx+(rtl ? tail : textLead),h-footer+LMSpace2,
                MAX(1,measure-textLead-tail),MAX(0,footer-LMSpace2))];
            [feedback setScrollTextScale:scale];
            [status setFont:LMFont(LMTypeCaptionSize*scale,NO)];
            [status setTextColor:LMRawColor(LMPaletteCurrent().muted)];
            for (int pass=0;pass<2;pass++) {
                NSSize size=[feedback contentSize];
                CGFloat textHeight=ceil([[status stringValue] boundingRectWithSize:NSMakeSize(MAX(1,size.width-LMSpace2),CGFLOAT_MAX)
                    options:NSStringDrawingUsesLineFragmentOrigin attributes:[NSDictionary dictionaryWithObject:[status font]
                    forKey:NSFontAttributeName]].size.height)+LMSpace1;
                [status setFrameSize:NSMakeSize(size.width,MAX(size.height,textHeight))];
                [feedback tile];
            }
        }
        [content setFrame:NSMakeRect(x,top,w,MAX(1,h-top-footer))];
        // Joined segments keep every label on one line, or the whole set becomes a choice menu. Measure as if
        // the page scrolled, so that a tab long enough to scroll cannot change the answer.
        CGFloat narrowest=w-[NSScroller scrollerWidth];
        BOOL asMenu=LMFormWidth(narrowest,LMPageInset(narrowest))<[actionsTabs minimumSingleLineWidth];
        if (page==4 && folioEdit && folioTabs && !folioImport && visibleCount) {
            BOOL menu=LMFormWidth(narrowest,LMPageInset(narrowest))<[folioTabs minimumSingleLineWidth];
            if (menu!=folioMenu) { folioMenu=menu; [self performSelector:@selector(render) withObject:nil afterDelay:0]; }
        }
        if (page==17 && visibleCount && asMenu!=actionsTabsAsMenu) {
            actionsTabsAsMenu=asMenu;
            [self performSelector:@selector(render) withObject:nil afterDelay:0];
        }
        for (int pass=0;pass<2;pass++) {
            CGFloat cw=[content contentSize].width;
            CGFloat fw=LMFormWidth(cw,LMPageInset(cw));
            if (aboutHeroRow) aboutHeroRow->height=[aboutHero preferredHeightForWidth:fw scale:scale];
            if (aboutStorageRow) aboutStorageRow->height=[aboutStorageBar preferredHeightForWidth:fw scale:scale];
            if (backupsHealthRow) backupsHealthRow->height=[(BluetoothDeviceRow *)backupsHealth preferredHeightForWidth:fw scale:scale];
            if (deviceTabsRow) deviceTabsRow->height=[deviceTabs configureForWidth:fw scale:scale selected:tab];
            if (stickHeroRow) stickHeroRow->height=[stickHero preferredHeightForWidth:fw scale:scale];
            if (userHeroRow) userHeroRow->height=[userHero preferredHeightForWidth:fw scale:scale];
            if (userGalleryRow) userGalleryRow->height=[userGallery preferredHeightForWidth:fw scale:scale];
            if (wallpaperHeroRow) wallpaperHeroRow->height=[wallpaperHero preferredHeightForWidth:fw scale:scale];
            if (arrangementRow) arrangementRow->height=[arrangement preferredHeightForWidth:fw];
            for (LMPreferenceRow *row in cardRows) {
                row->noteInside=YES;
                row->height=[(BluetoothDeviceRow *)[row->controls firstObject] preferredHeightForWidth:fw scale:scale];
            }
            CGFloat platedInnerW=MAX(80,fw-2*MIN(LMSpace4,floor(fw*0.05)));
            for (LMPreferenceRow *row in platedGroupRows)
                row->height=[(SelectionGroupRow *)[row->controls firstObject] preferredHeightForWidth:platedInnerW scale:scale];
            [form fitWidth:cw minimumHeight:[content contentSize].height scale:scale rtl:rtl];
            [content tile];
        }
        if ([galleryScroll superview]) {
            [grid fit]; [grid configure:field(state,@"gallery") owner:self];
        }
    }
    [self watchUsage];
    [self writeTestSnapshot];
}
- (void)writeTestSnapshot {
    if (getenv("LUMEN_SESSION_TEST") && [self window]) {
        CGFloat h=NSHeight([self bounds]);
        // For a test: where each control is, what the strip says and what each row says under itself.
        NSMutableDictionary *frames=[NSMutableDictionary dictionary], *rows=[NSMutableDictionary dictionary];
        CGFloat winH=NSHeight([[[self window] contentView] bounds]);
        for (NSString *k in controls) {
            id obj=[controls objectForKey:k];
            if (![obj isKindOfClass:[NSView class]]) continue;
            NSView *v=(NSView *)obj;
            if (![v window] || [v isHiddenOrHasHiddenAncestor]) continue;
            NSRect wr=[v convertRect:[v bounds] toView:nil];
            BOOL wrong=NO;
            NSTextField *says=[form noteUnder:v error:&wrong];
            if (says) {
                NSRect nr=[says convertRect:[says bounds] toView:nil];
                BOOL card=[v isKindOfClass:[BluetoothDeviceRow class]] || [v isKindOfClass:[InputBatteryCard class]]
                    || [v isKindOfClass:[DeviceBatteryLink class]] || [v isKindOfClass:[PrinterRow class]]
                    || [v isKindOfClass:[AssistantAccountRow class]] || [v isKindOfClass:[ExternalMCPRow class]]
                    || [v isKindOfClass:[AgentUsageCard class]] || [v isKindOfClass:NSClassFromString(@"BackupDriveCard")];
                [rows setObject:[NSDictionary dictionaryWithObjectsAndKeys:[says stringValue],@"words",
                    [NSNumber numberWithBool:wrong],@"error",[NSNumber numberWithBool:card],@"card",
                    [NSNumber numberWithInt:(int)llround(winH-NSMaxY(nr))],@"top",
                    [NSNumber numberWithInt:(int)llround(NSHeight(nr))],@"height",nil] forKey:k];
            }
            [frames setObject:[NSArray arrayWithObjects:
                [NSNumber numberWithInt:(int)llround(NSMidX(wr))],
                [NSNumber numberWithInt:(int)llround(winH-NSMidY(wr))],
                [NSNumber numberWithInt:(int)llround(NSWidth(wr))],
                [NSNumber numberWithInt:(int)llround(NSHeight(wr))],nil] forKey:k];
        }
        NSData *json=[NSJSONSerialization dataWithJSONObject:frames options:0 error:NULL];
        if (json) {
            NSString *fpath=[NSString stringWithFormat:@"%s/settings-frames.json",getenv("LUMEN_OUT") ?: "/out"];
            [json writeToFile:fpath atomically:YES];
        }
        // Written only when it changes, so a layout pass that changes nothing costs a test nothing.
        static NSData *written;
        NSMutableDictionary *noteDump=[NSMutableDictionary dictionaryWithObjectsAndKeys:
            [status stringValue] ?: @"",@"strip",rows,@"rows",
            [NSNumber numberWithDouble:h-NSMaxY([content frame])],@"footerHeight",nil];
        NSDictionary *sheetInfo=backupsSheetTestInfo([self window]);
        if (sheetInfo) [noteDump setObject:sheetInfo forKey:@"sheet"];
        json=[NSJSONSerialization dataWithJSONObject:noteDump options:0 error:NULL];
        if (json && ![json isEqual:written]) {
            [written release]; written=[json retain];
            [json writeToFile:[NSString stringWithFormat:@"%s/settings-notes.json",getenv("LUMEN_OUT") ?: "/out"] atomically:YES];
        }
    }
    [self setNeedsDisplay:YES];
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {
    [super resizeSubviewsWithOldSize:old];
    NSView *focus=(id)[[self window] firstResponder];
    if ([focus isKindOfClass:[NSText class]]) focus=(id)[(NSText *)focus delegate];
    if ([order containsObject:focus]) detail=YES;
    [self layoutPanes];
    if (decision || sheet) return;
    if ([focus isKindOfClass:[NSView class]] && [focus isHiddenOrHasHiddenAncestor])
        [[self window] makeFirstResponder:detail ? (NSView *)back : list];
    else if ([order containsObject:focus]) [form scrollRectToVisible:[self rowRect:focus]];
}
- (void)refreshColors:(NSNotification *)note { [self layoutPanes]; }
- (id)initWithFrame:(NSRect)frame {
    if (!(self=[super initWithFrame:frame])) return nil;
    colors=[words(@"1766D8|4F46E5|0D9488|16A34A|D97706|E11D48|7C3AED|475569") retain];
    galleryScroll=[[GalleryScrollView alloc] initWithFrame:frame];
    [galleryScroll setBorderType:NSNoBorder];
    [galleryScroll setHasVerticalScroller:YES];
    [galleryScroll setDrawsBackground:NO];
    [galleryScroll setAutohidesScrollers:YES];
    [galleryScroll setVerticalLineScroll:42];
    grid=[WallpaperGrid new];
    [galleryScroll setDocumentView:grid];
    arrangement=[DisplayArrangement new];
    aboutHero=[SystemAboutHero new];
    aboutStorageBar=[SystemStorageBar new];
    deviceTabs=[[InputDeviceSegments alloc] initWithTarget:self action:@selector(action:)];
    actionsTabs=[[LMSegments alloc] initWithFrame:NSZeroRect labels:actionsTabTitles() target:self action:@selector(action:)];
    [actionsTabs setEqualWidths:NO];
    [actionsTabs setSegmentPadding:LMSpace2];  // six names on one line in the window as it opens
    stickHero=[PointingStickHeroView new];
    userHero=[UserProfileHero new];
    userGallery=[UsersAvatarGallery new];
    wallpaperHero=[WallpaperHeroRow new];
    sourceMeter=[[LMPeakMeter alloc] initWithFrame:NSZeroRect];
    [sourceMeter setToolTip:@"Microphone signal"];
    cardRows=[NSMutableArray new];
    platedGroupRows=[NSMutableArray new];
    openActionGroups=[NSMutableSet new];
    openModelDetails=[NSMutableSet new];
    hfSelectedQuant=[NSMutableDictionary new];
    hfFilter=[@"fit" retain];
    hfFilterTabs=[[LMSegments alloc] initWithFrame:NSZeroRect labels:words(@"Fits This Computer|Vision|Tools|All Compatible") target:self action:@selector(action:)];
    [hfFilterTabs setEqualWidths:NO];
    [hfFilterTabs setSegmentPadding:LMSpace2];
    usageClock=[[AgentUsageClock alloc] initWithOwner:self aged:@selector(usageAged) seen:@selector(usageSeen)];
    usageOpen=[NSMutableSet new];
    ruleSource=-1;
    askedBy=[NSMutableDictionary new]; spoken=[NSMutableSet new]; placed=[NSMutableSet new];
    scale=1; lastPage=-1; draft=[NSMutableDictionary new];
    controls=[NSMutableDictionary new]; order=[NSMutableArray new];
    list=[[[SettingsList alloc] initWithFrame:NSZeroRect] autorelease];
    form=[[[LMPreferences alloc] initWithFrame:NSZeroRect] autorelease];
    sidebar=[self pane:list]; content=[self pane:form];
    caption=[[[LMPreferenceLabel alloc] initWithFrame:NSZeroRect] autorelease];
    [caption setStringValue:@"Search settings"]; [self addSubview:caption];
    search=[[[LMLabeledField alloc] initWithFrame:NSZeroRect] autorelease];
    [(LMLabeledField *)search setFieldLabel:caption];
    [(LMLabeledField *)search setSearchMode:YES];
    [[search cell] setPlaceholderString:@"Ctrl+F"];
    [self addSubview:search];
    status=[[[LMPreferenceLabel alloc] initWithFrame:NSZeroRect] autorelease];
    feedback=[self pane:status];
    undoLayout=[[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [undoLayout setTitle:@"Undo"]; [undoLayout setAction:@selector(undo:)];
    [undoLayout setHidden:YES]; [self addSubview:undoLayout];
    busyIndicator=[[[LMLoadingIndicator alloc] initWithFrame:NSMakeRect(0,0,LMSizeLoading,LMSizeLoading)] autorelease];
    [busyIndicator setActive:NO];
    [self addSubview:busyIndicator];
    back=[[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [back setTitle:@"‹ All Settings"]; [back setTarget:self]; [back setAction:@selector(goBack:)]; [self addSubview:back];
    historyBack=[NSMutableArray new]; historyForward=[NSMutableArray new];
    historyBackButton=[[[SettingsArrow alloc] initWithFrame:NSZeroRect] autorelease];
    historyForwardButton=[[[SettingsArrow alloc] initWithFrame:NSZeroRect] autorelease];
    [historyBackButton setIcon:LMIconArrowBack]; [historyBackButton setTarget:self];
    [historyBackButton setAction:@selector(historyBack:)];
    [historyForwardButton setIcon:LMIconArrowForward]; [historyForwardButton setTarget:self];
    [historyForwardButton setAction:@selector(historyForward:)];
    [self addSubview:historyBackButton]; [self addSubview:historyForwardButton];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(refreshColors:) name:LMAppearanceDidChangeNotification object:nil];
    [self layoutPanes];
    [search setDelegate:self];
    [search setToolTip:@"Search settings (Ctrl+F). Use ↑ and ↓ to browse results."];
    pending=[NSMutableData new];
    [NSThread detachNewThreadSelector:@selector(readSocket) toTarget:self withObject:nil];
    // The service reconciles accounts itself. The page only reloads what it shows.
    [NSTimer scheduledTimerWithTimeInterval:6 target:self selector:@selector(pollAccounts:) userInfo:nil repeats:YES];
    return self;
}
- (void)pollAccounts:(NSTimer *)timer {
    if (![[self window] isVisible] || [[self window] isMiniaturized]) return;
    if (page==9 && number(state,@"accounts")) [self send:@"accounts.refresh" value:nil];
    else if (page==17) [self send:@"assistant.refresh" value:nil];
}
- (void)search {
    if (page==10 && tab==7 && detail && [controls objectForKey:@"keys.filter"]) {
        [self focusControl:[controls objectForKey:@"keys.filter"]]; return;
    }
    if (sheet || pairingSheet || decision) return;
    if (compact && detail) [self rememberLocation];
    detail=NO;
    editingNavigationQuery=NO;
    [self layoutPanes];
    [[self window] makeFirstResponder:search]; [search selectText:nil];
}
- (void)revealSelection {
    if (visibleCount && ![sidebar isHidden]) [list scrollRectToVisible:visible[selected].rect];
}
// A card holds its own buttons, so look up the row by the card.
- (NSRect)rowRect:(NSView *)view {
    NSView *control=view;
    while ([view superview] && [view superview]!=form) view=[view superview];
    NSRect row=[form rowForView:view];
    // A long row or card can be taller than the viewport. Bring the focused control itself into view.
    return NSHeight(row)>NSHeight([form visibleRect])
        ? NSInsetRect([form convertRect:[control bounds] fromView:control],0,-LMSpace2) : row;
}
- (void)focusControl:(NSView *)control {
    if (!control || [control isHiddenOrHasHiddenAncestor]) return;
    [[self window] makeFirstResponder:control];
    [form scrollRectToVisible:NSInsetRect([self rowRect:control==grid ? (NSView *)galleryScroll : control],0,-LMSpace2)];
    [self writeTestSnapshot];
}
- (NSView *)destinationControl {
    const Destination *d=visibleCount ? visible[selected].destination : NULL;
    NSView *v=d ? [controls objectForKey:d->key] : nil;
    // A report that was sent has no button, and neither has a name this session cannot change.
    // The row is still what was looked for.
    if (!v && d && [d->key isEqual:@"place.name"]) return [controls objectForKey:@"place.change"];
    if (!v && d && ([d->key isEqual:@"ambient.sources"] || [d->key isEqual:@"actions.open.localAI"]))
        return [controls objectForKey:@"ambient.enabled"];
    if (!v && d && [d->key isEqual:@"about.report"]) return reportValue;
    if (!v && d && [d->key isEqual:@"deviceBatteries"]) {
        NSDictionary *first=[field(field(state,@"peripheralBatteries"),@"devices") firstObject];
        if (first) return [controls objectForKey:[@"battery.open." stringByAppendingString:text(first,@"id")]];
    }
    if (!v && d && [d->key isEqual:@"computerName.change"]) return computerValue;
    if (!v && d && [d->key isEqual:@"delivery"]) {
        NSDictionary *first=[field(field(state,@"notifications"),@"apps") firstObject];
        if (first) return [controls objectForKey:[@"delivery." stringByAppendingString:text(first,@"id")]];
    }
    if (!v && d && [d->key isEqual:@"bluetooth.myDevices"]) {
        NSDictionary *first=[field(field(state,@"bluetooth"),@"myDevices") firstObject];
        if (first) {
            NSString *p=text(first,@"path");
            v=[controls objectForKey:[@"bluetooth.disconnect." stringByAppendingString:p]]
                ?: [controls objectForKey:[@"bluetooth.connect." stringByAppendingString:p]];
        }
        if (!v) v=[controls objectForKey:@"bluetooth.power"];
    }
    if (!v && d && [d->key isEqual:@"continuity.paired"]) {
        NSDictionary *first=[field(field(state,@"continuity"),@"pairedDevices") firstObject];
        if (first) {
            NSString *pid=text(first,@"id");
            v=[controls objectForKey:[@"continuity.storage." stringByAppendingString:pid]]
                ?: [controls objectForKey:[@"continuity.unpair." stringByAppendingString:pid]];
        }
        if (!v) v=[controls objectForKey:@"continuity.enabled"];
    }
    if (!v && d && [d->key isEqual:@"continuity.nearby"]) {
        v=[controls objectForKey:@"continuity.scan"] ?: [controls objectForKey:@"continuity.enabled"];
    }
    if (!v && d && ([d->key isEqual:@"assistant.models"] || [d->key isEqual:@"assistant.defaultModel"] || [d->key isEqual:@"localPerformance"] ||
            [d->key isEqual:@"assistant.services"] || [d->key isEqual:@"assistant.huggingface"])) {
        BOOL services=[d->key isEqual:@"assistant.services"];
        BOOL hf=[d->key isEqual:@"assistant.huggingface"];
        NSDictionary *info=field(state,@"localModels");
        if (hf) v=[controls objectForKey:@"model.browseHF"] ?: [controls objectForKey:@"model.runtime"];
        else if (!services) v=[controls objectForKey:@"model.runtime"];
        if (!v) for (NSDictionary *item in field(info,services ? @"services" : @"models")) {
            NSButton *button=[controls objectForKey:[@"model." stringByAppendingString:text(item,@"id")]];
            if (![button isEnabled]) continue;
            if (!v) v=button;
            if (!services && (number(item,@"recommended") || [text(item,@"id") isEqual:text(info,@"active")])) {
                v=button;
                if ([text(item,@"id") isEqual:text(info,@"active")]) break;
            }
        }
    }
    if (!v && d && [d->key isEqual:@"usage.reset"]) {
        for (NSDictionary *agent in usageAgents(usage))
            if (!v) v=[controls objectForKey:[@"usage.reset." stringByAppendingString:text(agent,@"id")]];
    }
    if (!v && d && [d->key hasPrefix:@"usage."]) v=[controls objectForKey:@"usage.check"] ?: [controls objectForKey:@"usage.accounts"];
    if (!v && d && [d->key isEqual:@"assistant.externalMcp"]) {
        v=[controls objectForKey:@"assistant.mcpSrvName"]
            ?: ([controls objectForKey:@"assistant.mcpImportClipboard"] ?: [controls objectForKey:@"assistant.open"]);
    }
    if (!v && d && [d->key isEqual:@"printers.queue"]) {
        for (NSDictionary *job in field(field(state,@"printers"),@"jobs"))
            if (!v) v=[controls objectForKey:[@"printers.job.cancel." stringByAppendingString:[field(job,@"id") description]]];
        if (!v) v=[controls objectForKey:@"printers.search"];
    }
    if (!v && d && [d->key isEqual:@"backups.excluded"]) {
        v=[controls objectForKey:@"backups.addExcluded"];
    }
    if (!v && d && [d->key isEqual:@"backups.drive"]) {
        v=[controls objectForKey:@"backups.setupDrive"] ?: [controls objectForKey:@"backups.runNow"];
    }
    if (!v && d && [d->key isEqual:@"printers.list"]) {
        NSDictionary *first=[field(field(state,@"printers"),@"printers") firstObject];
        v=[controls objectForKey:first ? [@"printers.primary." stringByAppendingString:text(first,@"id")] : @"printers.search"];
    }
    // The start times show with Automatic, which is where they are turned on.
    if (!v && d && [d->key isEqual:@"light"]) v=[controls objectForKey:@"mode.2"];
    if (!v && d && [d->key isEqual:@"dictation.engine"]) {
        v=[controls objectForKey:@"dictation.model"]
            ?: ([controls objectForKey:@"dictation.prepare"] ?: [controls objectForKey:@"dictation.enabled"]);
    }
    if (!v && d && ([d->key isEqual:@"source.test"] || [d->key isEqual:@"source.autoLevel"])) {
        v=[controls objectForKey:@"source.volume"] ?: [controls objectForKey:@"source.device"];
    }
    return v;
}
// Input Devices and Actions & AI each remember the tab they were left on.
- (int *)tabRef { return page==17 ? &actionsTab : &tab; }
// Store stable result keys and scroll offsets. View objects are rebuilt as services report changes.
- (NSDictionary *)navigationLocation {
    const Destination *match=visibleCount ? visible[selected].destination : NULL;
    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithInt:page],@"page", [NSNumber numberWithInt:tab],@"tab",
        [NSNumber numberWithInt:actionsTab],@"actionsTab",
        [NSNumber numberWithBool:detail],@"detail", [NSNumber numberWithBool:browsing],@"browsing",
        [NSNumber numberWithBool:browsingHF],@"browsingHF",
        renderedQuery ?: @"",@"query", match ? match->key : @"",@"match",
        [NSValue valueWithPoint:[form visibleRect].origin],@"scroll",
        [NSValue valueWithPoint:[list visibleRect].origin],@"list",
        [NSValue valueWithPoint:[grid visibleRect].origin],@"gallery",
        [NSNumber numberWithInt:originalPage],@"originalPage",
        [NSNumber numberWithInt:originalTab],@"originalTab",
        [NSNumber numberWithInt:originalActionsTab],@"originalActionsTab",
        [NSNumber numberWithBool:originalBrowsing],@"originalBrowsing",
        [NSNumber numberWithBool:originalBrowsingHF],@"originalBrowsingHF",
        [NSValue valueWithPoint:savedScroll],@"savedScroll", [NSValue valueWithPoint:savedList],@"savedList",nil];
}
- (void)rememberLocation {
    if (!state || restoringLocation) return;
    LMNavigationPush(historyBack,[self navigationLocation]);
    [historyForward removeAllObjects];
}
- (BOOL)canNavigate {
    NSWindow *window=[self window];
    id focus=[window firstResponder];
    if (sheet || pairingSheet || decision || passwordChange || joining || [accentPanel isVisible] ||
        [window attachedSheet] || [NSApp modalWindow] || [LMReview activeIn:window] ||
        waitingForMenu || [focus isKindOfClass:[LMChoiceMenu class]] ||
        ([focus isKindOfClass:[LMBarButton class]] && [focus isMenuOpen])) return NO;
    for (id control in [controls objectEnumerator])
        if ([control isKindOfClass:[LiveSlider class]] && [control isHeld]) return NO;
    return YES;
}
- (NSString *)historyTitle:(NSInteger)direction {
    if (direction!=LMNavigateBack && direction!=LMNavigateForward) return nil;
    NSDictionary *location=[(direction==LMNavigateBack ? historyBack : historyForward) lastObject];
    if (!location) return nil;
    if ([text(location,@"query") length] && !number(location,@"detail")) return @"Search results";
    if (compact && !number(location,@"detail")) return @"All Settings";
    if (number(location,@"browsing")) return @"Wallpaper";
    if (number(location,@"browsingHF")) return @"Browse Hugging Face";
    for (int i=0;i<PageCount;i++)
        if (settingsPages[i].page==number(location,@"page")) return settingsPages[i].title;
    return @"All Settings";
}
- (NSString *)lumenNavigationTitle:(NSInteger)direction at:(NSPoint)point {
    return [self canNavigate] ? [self historyTitle:direction] : nil;
}
- (void)lumenNavigate:(NSInteger)direction at:(NSPoint)point {
    if (![self lumenNavigationTitle:direction at:point]) return;
    NSMutableArray *source=direction<0 ? historyBack : historyForward;
    NSMutableArray *target=direction<0 ? historyForward : historyBack;
    if (page==11) [self flushPendingProfileEdits];
    if (![[self window] makeFirstResponder:nil]) return;
    LMNavigationPush(target,[self navigationLocation]);
    restoringLocation=LMNavigationPop(source);
    page=number(restoringLocation,@"page");
    tab=number(restoringLocation,@"tab");
    actionsTab=number(restoringLocation,@"actionsTab");
    detail=number(restoringLocation,@"detail");
    browsing=number(restoringLocation,@"browsing");
    browsingHF=number(restoringLocation,@"browsingHF");
    originalPage=number(restoringLocation,@"originalPage");
    originalTab=number(restoringLocation,@"originalTab");
    originalActionsTab=number(restoringLocation,@"originalActionsTab");
    originalBrowsing=number(restoringLocation,@"originalBrowsing");
    originalBrowsingHF=number(restoringLocation,@"originalBrowsingHF");
    savedScroll=[field(restoringLocation,@"savedScroll") pointValue];
    savedList=[field(restoringLocation,@"savedList") pointValue];
    [search setStringValue:text(restoringLocation,@"query")];
    filtering=[[search stringValue] length]>0;
    [self filterForSearchChange:NO];
    [form scrollPoint:[field(restoringLocation,@"scroll") pointValue]];
    [list scrollPoint:[field(restoringLocation,@"list") pointValue]];
    if (browsing && [galleryScroll superview]) [grid scrollPoint:[field(restoringLocation,@"gallery") pointValue]];
    restoringLocation=nil;
    // Keep keyboard focus in the visible pane so another history shortcut can follow.
    NSButton *next=direction<0 ? historyBackButton : historyForwardButton;
    if ([next isEnabled]) [[self window] makeFirstResponder:next];
    else if (![sidebar isHidden] && visibleCount) [[self window] makeFirstResponder:list];
    else [[self window] makeFirstResponder:[back isHidden] ? (NSView *)self : back];
}
- (void)historyBack:(id)sender { [self lumenNavigate:-1 at:NSMakePoint(-1,-1)]; }
- (void)historyForward:(id)sender { [self lumenNavigate:1 at:NSMakePoint(-1,-1)]; }
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    SEL action=[item action];
    if (sel_isEqual(action,@selector(historyBack:))) return [self lumenNavigationTitle:-1 at:NSZeroPoint]!=nil;
    if (sel_isEqual(action,@selector(historyForward:))) return [self lumenNavigationTitle:1 at:NSZeroPoint]!=nil;
    return YES;
}
- (BOOL)select:(NSUInteger)i open:(BOOL)open {
    if (i>=visibleCount) return NO;
    if ((open || (!compact && !filtering)) && (i!=selected || browsing || ((compact || filtering) && open!=detail)))
        [self rememberLocation];
    if (open) editingNavigationQuery=NO;
    if (page==11 && visible[i].item->page!=11) [self flushPendingProfileEdits];
    selected=i; page=visible[i].item->page; browsing=NO; browsingHF=NO;
    if (visible[i].destination) *[self tabRef]=visible[i].destination->tab;
    detail=open;
    [self render]; [self revealSelection];
    NSView *v=[self destinationControl];
    if (open) {
        // A row that only says something, such as a report already sent, has nothing to focus.
        // It is shown, and the keyboard stays where it was looked for.
        // Neither has the paper to try a pen on, which no key writes on.
        BOOL says=[v isKindOfClass:[LMPreferenceLabel class]] || [v isKindOfClass:[PenTrialView class]];
        if (!says && (!v || ![v acceptsFirstResponder])) {
            v=nil;
            for (NSView *control in order) if ([control acceptsFirstResponder]) { v=control; break; }
        }
        if (v && !says) [self focusControl:v];
        else [[self window] makeFirstResponder:compact ? (NSView *)back : list];
        if (says) [form scrollRectToVisible:NSInsetRect([self rowRect:v],0,-LMSpace2)];
    } else if (v) [form scrollRectToVisible:[self rowRect:v]];
    return YES;
}
- (void)filterForSearchChange:(BOOL)changed {
    NSString *query=[[search stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [renderedQuery release]; renderedQuery=[query copy];
    NSArray *terms=[query componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    BOOL restore=filtering && ![query length];
    if (!filtering && [query length]) {
        originalPage=page; originalTab=tab; originalActionsTab=actionsTab; originalBrowsing=browsing; originalBrowsingHF=browsingHF;
        savedScroll=[form visibleRect].origin; savedList=[list visibleRect].origin;
    }
    if (restore) { page=originalPage; tab=originalTab; actionsTab=originalActionsTab; browsing=originalBrowsing; browsingHF=originalBrowsingHF; }
    const Destination *prior=visibleCount ? visible[selected].destination : NULL;
    filtering=[query length]>0;
    if (filtering && changed) { browsing=NO; browsingHF=NO; }
    visibleCount=selected=0;
    // Prefer exact controls over a partial category name, then show keyword matches.
    for (int pass=0;pass<(filtering ? 3 : 1);pass++) for (int i=0;i<PageCount;i++) {
        const SettingsPage *item=settingsPages+i;
        if (item->page==9 && !number(state,@"accounts")) continue;
        if (item->page==10 && ![field(state,@"inputs") count] && ![field(state,@"dictation") count]) continue;
        BOOL title=matchesSearch(terms,item->title,nil);
        if (pass==1) {
            for (int j=0;j<MatchCount;j++) {
                const Destination *d=destinations+j;
                if (item->page!=d->page) continue;
                if (item->page==10 && ![field(state,@"inputs") count] && d->tab!=4) continue;
                if (([d->key isEqual:@"autoDisplayBrightness"] || [d->key isEqual:@"autoKeyboardBrightness"])
                    && !field(field(state,@"adaptiveBrightness"),d->key)) continue;
                if ([d->key isEqual:@"about.report"] && ![field(state,@"hardwareReport") count]) continue;
                if ([d->key isEqual:@"deviceBatteries"] && ![field(field(state,@"peripheralBatteries"),@"devices") count]) continue;
                // A category match such as “clock” can also name specific controls.
                NSString *name=title ? d->name : [NSString stringWithFormat:@"%@ %@",d->name,item->title];
                if (!matchesSearch(terms,name,d->aliases)) continue;
                if (!changed && !restoringLocation && prior==d) selected=visibleCount;
                visible[visibleCount++]=(SidebarRow){.item=item,.destination=d};
            }
            continue;
        }
        if (pass==0 && !title) continue;
        if (pass==2) {
            if (title || !matchesSearch(terms,item->title,item->keywords)) continue;
            BOOL found=NO;
            for (int j=0;j<visibleCount;j++) if (visible[j].item==item) found=YES;
            if (found) continue;
        }
        BOOL divider=!filtering && visibleCount && visible[visibleCount-1].item->group!=item->group;
        if (item->page==page && (!filtering || (!changed && (!prior || restoringLocation)))) selected=visibleCount;
        visible[visibleCount++]=(SidebarRow){.item=item,.divider=divider};
    }
    if (filtering && changed && !restoringLocation) for (int i=0;i<visibleCount;i++) {
        if (visible[i].destination && [query caseInsensitiveCompare:visible[i].destination->name]==NSOrderedSame) {
            selected=i; break;
        }
    }
    if (restoringLocation) for (int i=0;i<visibleCount;i++) {
        NSString *key=visible[i].destination ? visible[i].destination->key : @"";
        if (visible[i].item->page==page && [key isEqual:text(restoringLocation,@"match")]) {
            selected=i; break;
        }
    }
    if (visibleCount) {
        page=visible[selected].item->page;
        if (changed && visible[selected].destination) *[self tabRef]=visible[selected].destination->tab;
    }
    [self render];
    if (restore) { [form scrollPoint:savedScroll]; [list scrollPoint:savedList]; }
    else if (changed) {
        [self revealSelection];
        NSView *v=[self destinationControl];
        if (v) [form scrollRectToVisible:[self rowRect:v]];
    }
}
- (void)clearSearch:(id)sender {
    if (!filtering) return;
    [self rememberLocation];
    [[self window] makeFirstResponder:nil]; [search setStringValue:@""];
    detail=NO;
    [self filterForSearchChange:YES]; [self search];
}
- (void)goBack:(id)sender {
    if (shortcutEdit) { [self returnToShortcuts]; return; }
    if (page==10 && tab==7) { [self shortcutAction:@"keys.back"]; return; }
    if (sheet || pairingSheet || decision) return;
    if (browsing) { [self rememberLocation]; browsing=NO; [self render]; [self focusControl:[controls objectForKey:@"browse"]]; return; }
    if (compact && detail) [self rememberLocation];
    detail=NO; [self layoutPanes]; [self revealSelection];
    if (filtering || !visibleCount) [self search];
    else [[self window] makeFirstResponder:list];
}
- (BOOL)handleSearchKey:(NSEvent *)event {
    NSString *keys=[event charactersIgnoringModifiers];
    if (![keys length]) return NO;
    unichar key=[keys characterAtIndex:0];
    id focus=[[self window] firstResponder];
    BOOL inSearch=[search currentEditor] && [search currentEditor]==focus;
    NSTextField *appFilter=[controls objectForKey:@"firewall.appsFilter"];
    if (key==27 && appFilter && [appFilter currentEditor]==focus && [text(draft,@"firewall.appsQuery") length]) {
        [draft removeObjectForKey:@"firewall.appsQuery"];
        [appFilter setStringValue:@""];
        firewallAppsExtra=0;
        [self render];
        return YES;
    }
    if ([controls objectForKey:@"keys.filter"] && focus==[[controls objectForKey:@"keys.filter"] currentEditor]) {
        if (key==27 && [text(draft,@"keys.query") length]) {
            [draft removeObjectForKey:@"keys.query"]; [draft removeObjectForKey:@"keys.exact"];
            [[controls objectForKey:@"keys.filter"] setStringValue:@""]; [self render]; return YES;
        }
        if (key=='\r' || key==NSDownArrowFunctionKey) {
            if (firstShortcut) [self focusControl:[controls objectForKey:firstShortcut]];
            return YES;
        }
    }
    BOOL inDefaultsFilter=page==8 && defaultsFilter && [defaultsFilter currentEditor] && [defaultsFilter currentEditor]==focus;
    if (key==27 && inDefaultsFilter && [[defaultsFilter stringValue] length]) {
        [defaultsFilter setStringValue:@""]; [defaultsFilter setTag:0]; [self render]; return YES;
    }
    if (key==27 && !inSearch && [controls objectForKey:@"place.cancel"] && !number(state,@"placeBusy")) {
        [[controls objectForKey:@"place.cancel"] performClick:nil]; return YES;
    }
    if (key==27 && shortcutEdit) { [self returnToShortcuts]; return YES; }
    if (key==27 && inSearch && filtering) { [self clearSearch:nil]; return YES; }
    if (key==NSF6FunctionKey) {
        if (inSearch || focus==list) [self select:selected open:YES];
        else [self goBack:nil];
        return YES;
    }
    if (key==27 && !inSearch) { [self goBack:nil]; return YES; }
    if ([focus isKindOfClass:[FolioTile class]] && [(FolioGrid *)[focus superview] move:focus key:key]) return YES;
    if (LMNavigationKey(event)) return NO;
    if (key=='\t' || key==25) {
        NSMutableArray *chain=[NSMutableArray array];
        if ([historyBackButton isEnabled]) [chain addObject:historyBackButton];
        if ([historyForwardButton isEnabled]) [chain addObject:historyForwardButton];
        if (![search isHidden]) { [chain addObject:search]; if (visibleCount) [chain addObject:list]; }
        if (![back isHidden]) [chain addObject:back];
        // GNUstep reports NO from acceptsFirstResponder while a field is being edited.
        // A control that was disabled while its change is pending keeps its place.
        if (![content isHidden]) for (NSView *v in order) if ((v==focus || [v acceptsFirstResponder] ||
            ([v isKindOfClass:[NSTextField class]] && [(NSTextField *)v isEnabled])) && ![v isHiddenOrHasHiddenAncestor])
            [chain addObject:v];
        if (![undoLayout isHidden] && [undoLayout isEnabled]) [chain addObject:undoLayout];
        if (![chain count]) return YES;
        if ([focus isKindOfClass:[NSText class]]) focus=[focus delegate];
        NSInteger i=[chain indexOfObject:focus], n=[chain count];
        if (i==NSNotFound) i=-1;
        NSView *v=[chain objectAtIndex:(i+n+((key==25 || ([event modifierFlags]&NSShiftKeyMask)) ? -1 : 1))%n];
        if ([order containsObject:v]) [self focusControl:v];
        else { [[self window] makeFirstResponder:v]; if (v==list) [self revealSelection]; }
        return YES;
    }
    if (inSearch) {
        if (key=='\r' || key=='\n') { [self select:selected open:YES]; return YES; }
        if (key==NSUpArrowFunctionKey || key==NSDownArrowFunctionKey) {
            [self select:selected+(key==NSUpArrowFunctionKey ? -1 : 1) open:NO]; return YES;
        }
    }
    if ([focus isKindOfClass:[LMValueSlider class]]) return [focus adjustForKey:key];
    if ((key=='\r'||key==' ') && [focus isKindOfClass:[NSButton class]]) {
        if (![event isARepeat]) {
            if ([focus isKindOfClass:[LMChoice class]]) [focus keyDown:event];
            else [focus performClick:nil];
        }
        return YES;
    }
    return NO;
}
- (NSArray *)formKeys { return words(@"email|username|host|port|smtp_host|smtp_port|password"); }
- (void)showAccent:(NSColor *)color onButton:(NSButton *)button {
    if (!color) return;
    CGFloat size=LMSizeIcon;
    NSImage *image=[[[NSImage alloc] initWithSize:NSMakeSize(size,size)] autorelease];
    [image lockFocus];
    NSBezierPath *dot=[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(1,1,size-2,size-2)];
    [color setFill]; [dot fill];
    [LMColorBorder() setStroke]; [dot stroke];
    [image unlockFocus];
    [button setImage:image]; [button setImagePosition:NSImageLeft];
    [button setToolTip:[NSString stringWithFormat:@"Choose a custom accent color (%@)",LMHexFromColor(color)]];
    if (accentPanel && !folioPicker && ![LMHexFromColor([accentPanel color]) isEqual:LMHexFromColor(color)]) {
        syncingAccent=YES;
        [accentPanel setColor:color];
        syncingAccent=NO;
    }
}
- (void)accentChanged:(NSNotification *)note {
    if (syncingAccent || !accentPanel) return;
    NSColor *color=[accentPanel color];
    NSString *hex=LMHexFromColor(color);
    if (!hex) return;
    if (folioPicker) {
        if (folioEdit) {
            [field(controls,[@"folio.field." stringByAppendingString:folioPicker]) setStringValue:hex];
            [self folioUpdate:folioPicker value:hex];
        }
        return;
    }
    [custom setStringValue:hex]; [custom setTag:1];
    [self showAccent:color onButton:[controls objectForKey:@"picker"]];
}
- (void)accentClosed:(NSNotification *)note {
    NSNotificationCenter *center=[NSNotificationCenter defaultCenter];
    [center removeObserver:self name:NSColorPanelColorDidChangeNotification object:accentPanel];
    [center removeObserver:self name:NSWindowWillCloseNotification object:accentPanel];
    accentPanel=nil; [folioPicker release]; folioPicker=nil;
}
- (void)chooseAccent {
    NSString *button=folioPicker ? [@"folio.well." stringByAppendingString:folioPicker] : @"picker";
    [[self window] makeFirstResponder:[controls objectForKey:button]];
    if (!accentPanel) {
        accentPanel=[NSColorPanel sharedColorPanel];
        [accentPanel setShowsAlpha:NO];
        [accentPanel setMode:NSWheelModeColorPanel];
        NSTextField *source=folioPicker ? field(controls,[@"folio.field." stringByAppendingString:folioPicker]) : custom;
        [accentPanel setColor:LMColorFromHex([source stringValue]) ?: LMColorFromHex(text(state,@"accent")) ?: LMColorAccent()];
        NSNotificationCenter *center=[NSNotificationCenter defaultCenter];
        [center addObserver:self selector:@selector(accentChanged:) name:NSColorPanelColorDidChangeNotification object:accentPanel];
        [center addObserver:self selector:@selector(accentClosed:) name:NSWindowWillCloseNotification object:accentPanel];
    }
    [accentPanel makeKeyAndOrderFront:nil];
}
- (void)controlTextDidChange:(NSNotification *)note {
    NSTextField *edited=[note object];
    if (folioEdit) {
        NSString *key=[[controls allKeysForObject:edited] firstObject];
        if ([key isEqual:@"folio.prompt"]) {
            NSText *editor=[[note userInfo] objectForKey:@"NSFieldEditor"];
            [studioPrompt release]; studioPrompt=[([editor string] ?: [edited stringValue]) copy];
            return;
        }
        if ([key hasPrefix:@"folio.field."]) {
            NSText *editor=[[note userInfo] objectForKey:@"NSFieldEditor"];
            [self folioUpdate:[key pathExtension] value:[editor string] ?: [edited stringValue]];
            return;
        }
    }
    if ([edited isKindOfClass:[NSTextField class]] && [edited tag]>=1000 && [edited tag]<1007) {
        [draft setObject:[edited stringValue] forKey:[[self formKeys] objectAtIndex:[edited tag]-1000]];
        return;
    }
    if (edited==[controls objectForKey:@"firewall.appsFilter"]) {
        NSText *editor=[[note userInfo] objectForKey:@"NSFieldEditor"];
        [draft setObject:[[[editor string] copy] autorelease] ?: [edited stringValue] forKey:@"firewall.appsQuery"];
        firewallAppsExtra=0;
        [self render];
        return;
    }
    if (edited==[controls objectForKey:@"keys.filter"]) {
        NSText *editor=[[note userInfo] objectForKey:@"NSFieldEditor"];
        [draft setObject:[editor string] ?: [edited stringValue] forKey:@"keys.query"];
        [draft removeObjectForKey:@"keys.exact"];
        [self render]; return;
    }
    if (edited==acpNameField) { [draft setObject:[edited stringValue] ?: @"" forKey:@"acpName"]; return; }
    if (edited==acpCmdField) { [draft setObject:[edited stringValue] ?: @"" forKey:@"acpCmd"]; return; }
    if (edited==acpArgsField) { [draft setObject:[edited stringValue] ?: @"" forKey:@"acpArgs"]; return; }
    if (edited==mcpSrvNameField) { [draft setObject:[edited stringValue] ?: @"" forKey:@"mcpSrvName"]; return; }
    if (edited==mcpSrvCmdField) { [draft setObject:[edited stringValue] ?: @"" forKey:@"mcpSrvCmd"]; return; }
    if (edited==mcpSrvArgsField) { [draft setObject:[edited stringValue] ?: @"" forKey:@"mcpSrvArgs"]; return; }
    if (edited==assistantCustomFolderField) { [draft setObject:[edited stringValue] ?: @"" forKey:@"assistantCustomFolder"]; return; }
    if (edited==hfSearchField) { [draft setObject:[edited stringValue] ?: @"" forKey:@"hfQuery"]; return; }
    if (edited==[controls objectForKey:@"printers.address"]) { [draft setObject:[edited stringValue] ?: @"" forKey:@"printerAddress"]; return; }
    if (edited==[controls objectForKey:@"casting.address"]) {
        NSText *editor=[[note userInfo] objectForKey:@"NSFieldEditor"];
        [draft setObject:[[[editor string] copy] autorelease] ?: [edited stringValue] ?: @"" forKey:@"castAddress"];
        return;
    }
    if (edited==[controls objectForKey:@"place.name"]) {
        // The field keeps its old value until editing ends, so read what is being typed from its editor.
        NSText *editor=[[note userInfo] objectForKey:@"NSFieldEditor"];
        [draft setObject:[[[editor string] copy] autorelease] ?: [edited stringValue] ?: @"" forKey:@"placeName"];
        return;
    }
    if ([note object]==search && !restoringLocation) {
        NSString *query=[[search stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (![query isEqual:renderedQuery]) {
            if (!editingNavigationQuery || (filtering && ![query length])) [self rememberLocation];
            editingNavigationQuery=YES;
            detail=NO;
        }
        [self filterForSearchChange:YES];
    }
    else if ([note object]==defaultsFilter) [self render];
    else if (edited==profileName || edited==profileEmail) {
        [edited setTag:1];
        NSString *pk=(edited==profileName) ? @"name" : @"email";
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(autoSaveProfileField:) object:pk];
        [self performSelector:@selector(autoSaveProfileField:) withObject:pk afterDelay:0.85];
    } else {
        [edited setTag:1];
        if (edited==custom)
            [self showAccent:LMColorFromHex([custom currentValue]) onButton:[controls objectForKey:@"picker"]];
    }
}
- (BOOL)isValidAutoSaveProfileValue:(NSString *)trimmed forKey:(NSString *)k {
    if (!trimmed || [trimmed length]>100) return NO;
    if ([trimmed rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@":,"]].location!=NSNotFound)
        return NO;
    if ([k isEqual:@"name"]) return [trimmed length]>0;
    if (![trimmed length]) return YES;
    if ([trimmed rangeOfString:@" "].location!=NSNotFound) return NO;
    NSArray *parts=[trimmed componentsSeparatedByString:@"@"];
    if ([parts count]!=2) return NO;
    NSString *local=[parts objectAtIndex:0], *dom=[parts objectAtIndex:1];
    if (![local length] || [dom length]<3) return NO;
    NSRange dot=[dom rangeOfString:@"."];
    return dot.location!=NSNotFound && dot.location>0 && dot.location+1<[dom length];
}
- (void)commitProfileField:(NSString *)k onlyIfValid:(BOOL)requireValid force:(BOOL)force {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(autoSaveProfileField:) object:k];
    NSTextField *f=[k isEqual:@"name"] ? profileName : profileEmail;
    if (!f) return;
    NSString *raw=[f isKindOfClass:[LMLabeledField class]] ? [(LMLabeledField *)f currentValue] : [f stringValue];
    NSString *trimmed=[(raw ?: @"") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *savedVal=[text(field(state,@"profile"),k) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!force && [trimmed isEqualToString:(savedVal ?: @"")]) {
        [f setTag:0];
        return;
    }
    if (requireValid && ![self isValidAutoSaveProfileValue:trimmed forKey:k]) return;
    if (number(field(state,@"profile"),@"busy")) {
        [self performSelector:@selector(autoSaveProfileField:) withObject:k afterDelay:0.35];
        return;
    }
    [f setTag:0];
    [self send:[@"user." stringByAppendingString:k] value:trimmed];
}
- (void)autoSaveProfileField:(NSString *)k {
    if (page==11) [self commitProfileField:k onlyIfValid:YES force:NO];
}
- (void)flushPendingProfileEdits {
    [self commitProfileField:@"name" onlyIfValid:NO force:NO];
    [self commitProfileField:@"email" onlyIfValid:NO force:NO];
}
- (void)controlTextDidEndEditing:(NSNotification *)note {
    NSTextField *edited=[note object];
    if (edited==search) editingNavigationQuery=NO;
    else if (edited==profileName) [self commitProfileField:@"name" onlyIfValid:NO force:NO];
    else if (edited==profileEmail) [self commitProfileField:@"email" onlyIfValid:NO force:NO];
}
- (void)windowDidResignKey:(NSNotification *)note {
    (void)note;
    if (recording) [self returnToShortcuts];
    if (page==11) [self flushPendingProfileEdits];
}
- (void)readSocket {
    char buf[16384];
    for (;;) {
        ssize_t n=read(settingsSocketFd,buf,sizeof(buf));
        if (n<0 && errno==EINTR) continue;
        NSAutoreleasePool *pool=[NSAutoreleasePool new];
        NSData *chunk=n>0 ? [NSData dataWithBytes:buf length:(NSUInteger)n] : [NSData data];
        [self performSelectorOnMainThread:@selector(receivedData:) withObject:chunk waitUntilDone:NO];
        [pool drain];
        if (n<=0) return;
    }
}
- (void)receivedData:(NSData *)data {
    if (![data length]) { [NSApp terminate:nil]; return; }
    [pending appendData:data];
    if (!waitingForMenu) [self applyUpdates];
}
- (void)syncPairingSheet:(NSDictionary *)next {
    NSDictionary *btReq=field(field(next,@"bluetooth"),@"pairingRequest");
    NSDictionary *contReq=field(field(next,@"continuity"),@"pairingRequest");
    NSDictionary *castReq=field(field(next,@"casting"),@"pairingRequest");
    NSDictionary *activeReq=(castReq && [castReq count]) ? castReq
        : ((contReq && [contReq count]) ? contReq : ((btReq && [btReq count]) ? btReq : nil));
    NSString *activeSource=(castReq && [castReq count]) ? @"casting"
        : ((contReq && [contReq count]) ? @"continuity" : @"bluetooth");
    int rid=number(activeReq,@"id");
    BOOL same=activeReq && rid==lastPairingId && [activeSource isEqual:lastPairingSource];
    if (same && (pairingSheet || pairingAnswered)) return;
    [pairingSheet withdraw]; pairingSheet=nil;
    pairingAnswered=NO;
    lastPairingId=0;
    [lastPairingSource release]; lastPairingSource=nil;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(askToPair) object:nil];
    if (!activeReq) return;
    if (sheet || decision || [LMReview activeIn:[self window]]) {
        // One question at a time. This one waits for the answer to the other.
        [self performSelector:@selector(askToPair) withObject:nil afterDelay:.5];
        return;
    }
    pairingSheet=[PairingPrompt promptIn:[self window] owner:self request:activeReq source:activeSource
        scale:scale touch:[self byTouch] rightToLeft:rtl];
    lastPairingId=rid;
    lastPairingSource=[activeSource copy];
}
// Fingers want larger buttons than a pointer does.
- (BOOL)byTouch { return number(field(state,@"osk"),@"touch"); }
- (void)askToPair { [self syncPairingSheet:state]; }
- (void)pairing:(PairingPrompt *)prompt accepted:(BOOL)accepted secret:(NSString *)secret {
    pairingSheet=nil;
    pairingAnswered=YES;        // until the shell takes the question back
    NSMutableArray *answer=[NSMutableArray arrayWithObjects:[NSNumber numberWithInt:lastPairingId],[NSNumber numberWithBool:accepted],nil];
    if (![lastPairingSource isEqual:@"continuity"]) [answer addObject:secret ?: @""];
    [self send:[lastPairingSource stringByAppendingString:@".pairing.reply"] value:answer];
}
- (void)applyUpdates {
    // Don't replace the choice's target or action while its menu is open, or the slider a pointer holds.
    // Keep draining the socket until then.
    id owner=[[self window] firstResponder];
    BOOL dragging=NO;
    for (id control in [controls objectEnumerator])
        dragging=dragging || ([control isKindOfClass:[LiveSlider class]] && [control isHeld]);
    if (dragging || [owner isKindOfClass:[LMChoiceMenu class]] || ([owner isKindOfClass:[LMBarButton class]] && [owner isMenuOpen])) {
        waitingForMenu=YES;
        [self performSelector:@selector(applyUpdates) withObject:nil afterDelay:0.1];
        return;
    }
    waitingForMenu=NO;
    NSMutableArray *read=[NSMutableArray array];
    while ([pending length]) {
        const char *p=[pending bytes], *end=memchr(p,'\n',[pending length]);
        if (!end) break;
        NSUInteger n=end-p;
        NSDictionary *next=[NSJSONSerialization JSONObjectWithData:[pending subdataWithRange:NSMakeRange(0,n)] options:0 error:NULL];
        [pending replaceBytesInRange:NSMakeRange(0,n+1) withBytes:NULL length:0];
        [read addObject:next ?: (id)[NSNull null]];
    }
    for (NSUInteger i=0;i<[read count];i++) {
        NSDictionary *next=[read objectAtIndex:i];
        if (![next isKindOfClass:[NSDictionary class]]) continue;
        // Each state says everything, so only the last of several waiting ones is worth drawing.
        if (i+1<[read count] && !photoSent && wholeState(next) && !field(next,@"page") && wholeState([read objectAtIndex:i+1])) continue;
        if (field(next,@"previews")) { [grid receive:field(next,@"previews")]; continue; }
        if ([next objectForKey:@"micPeak"] != nil) {
            [sourceMeter observePeak:[[next objectForKey:@"micPeak"] doubleValue] at:LMMotionNow()];
            continue;
        }
        int seconds=number(field(next,@"screens"),@"seconds");
        if (seconds) {
            if (!sheet) {
                [busyIndicator setWorkingDelayed:NO];
                sheet=[[[DisplaySheet alloc] initWithFrame:NSZeroRect] autorelease];
                [sheet present:self seconds:seconds change:text(field(next,@"screens"),@"change")];
            } else [sheet update:seconds];
            continue;
        }
        if (sheet) {
            [[self window] makeFirstResponder:nil];
            [sheet removeFromSuperview]; sheet=nil;
        }
        // The fallback window can already have a query when the service first answers.
        BOOL earlySearch=!state && [search currentEditor] && [[search stringValue] length];
        BOOL select=field(next,@"page")!=nil && !earlySearch;
        if (select) {
            if (state && (filtering || browsing || page!=number(next,@"page") ||
                (compact && detail!=(number(next,@"page")!=0)) ||
                (field(next,@"tab") && *[self tabRef]!=number(next,@"tab")))) [self rememberLocation];
            if ([search currentEditor]) [[self window] makeFirstResponder:nil];
            filtering=browsing=NO; page=number(next,@"page"); detail=page!=0;
            if (field(next,@"tab")) *[self tabRef]=number(next,@"tab");
            [search setStringValue:@""];
            if ([text(next,@"focusKey") hasPrefix:@"keys.set."]) {
                [self closeShortcutEdit];
                [draft removeObjectsForKeys:[NSArray arrayWithObjects:@"keys.exact",@"keys.query",@"keys.custom",nil]];
            }
        }
        id assistant=field(next,@"assistant");
        NSDictionary *fresh=[assistant isKindOfClass:[NSDictionary class]] ? usageClean([assistant objectForKey:@"usage"]) : nil;
        NSDictionary *oldProfile=field(state,@"profile"), *newProfile=field(next,@"profile");
        // Plugging a camera in or out adds or removes Take a Photo.
        BOOL unchanged=!select && ((page==11 && [oldProfile isEqual:newProfile] &&
                [cameraPath(state) isEqual:cameraPath(next)]) ||
            (page==9 && number(state,@"accounts")==number(next,@"accounts") &&
             [field(state,@"online") isEqual:field(next,@"online")]) || [self usageIsSame:next reading:fresh]);
        // A photo change or saving one field must not discard the other draft or an active caret.
        NSString *draftName=nil, *draftEmail=nil;
        BOOL nameEditing=(page==11 && lastPage==11 && profileName && [profileName currentEditor]!=nil);
        BOOL emailEditing=(page==11 && lastPage==11 && profileEmail && [profileEmail currentEditor]!=nil);
        NSRange nameSel=nameEditing ? [[profileName currentEditor] selectedRange] : NSMakeRange(0,0);
        NSRange emailSel=emailEditing ? [[profileEmail currentEditor] selectedRange] : NSMakeRange(0,0);
        if (!unchanged && page==11 && lastPage==11 && profileName) {
            if (nameEditing || [profileName tag] || [text(oldProfile,@"name") isEqual:text(newProfile,@"name")])
                draftName=[[[(LMLabeledField *)profileName currentValue] copy] autorelease];
            if (emailEditing || [profileEmail tag] || [text(oldProfile,@"email") isEqual:text(newProfile,@"email")])
                draftEmail=[[[(LMLabeledField *)profileEmail currentValue] copy] autorelease];
        }
        // Looking up the same town again also finishes editing, even though the label stays the same.
        if (editingPlace && number(state,@"placeBusy") && !number(next,@"placeBusy")
            && [text(next,@"noteFor") isEqual:@"place.set"] && !number(next,@"noteError")) {
            editingPlace=NO;
            [draft removeObjectForKey:@"placeName"];
        }
        [state release]; state=[next retain];
        [usage release]; usage=[fresh retain];
        // The service has read a photo once it has been busy with it and no longer is.
        BOOL saving=number(newProfile,@"busy");
        if (photoSent==1 && saving) photoSent=2;
        else if (photoSent==2 && !saving) { photoSent=0; LMCameraForgetPhotos(); }
        // A new account closes the form. A failed attempt leaves it open for another try.
        int added=number(field(state,@"online"),@"added");
        if (added!=lastAdded) { lastAdded=added; adding=NO; [draft removeAllObjects]; [formError release]; formError=nil; }
        [self settleAddress];
        if (unchanged) { [self syncPairingSheet:next]; continue; }
        [self filterForSearchChange:select || earlySearch];
        if (displayFocus && !number(field(state,@"screens"),@"busy")) {
            if (page==3 && !select) {
                NSView *control=[controls objectForKey:displayFocus];
                if (![control acceptsFirstResponder]) control=[controls objectForKey:@"display.select"];
                if (control) [self focusControl:control];
            }
            [displayFocus release]; displayFocus=nil;
        }
        if (draftName) [profileName setStringValue:draftName];
        if (draftEmail) [profileEmail setStringValue:draftEmail];
        if (nameEditing && profileName) {
            if (![profileName currentEditor]) [[self window] makeFirstResponder:profileName];
            NSText *ed=[profileName currentEditor];
            if (ed) {
                NSUInteger len=[[ed string] length];
                [ed setSelectedRange:NSMakeRange(MIN(nameSel.location,len),MIN(nameSel.length,len-MIN(nameSel.location,len)))];
            }
        } else if (emailEditing && profileEmail) {
            if (![profileEmail currentEditor]) [[self window] makeFirstResponder:profileEmail];
            NSText *ed=[profileEmail currentEditor];
            if (ed) {
                NSUInteger len=[[ed string] length];
                [ed setSelectedRange:NSMakeRange(MIN(emailSel.location,len),MIN(emailSel.length,len-MIN(emailSel.location,len)))];
            }
        }
        if (!opened) [self openWindow];
        else if (select && [self folioTryIsActive]) [self raiseFolioTry];
        else if (select) [[self window] makeKeyAndOrderFront:nil];
        if (select && [text(next,@"focusKey") length]) {
            NSString *key=text(next,@"focusKey");
            if ([key isEqual:@"place.name"] && ![controls objectForKey:key]) key=@"place.change";
            [self focusControl:[controls objectForKey:key]];
            if (page==10 && tab==7 && [key hasPrefix:@"keys.set."] && [controls objectForKey:key])
                [self shortcutAction:key];
        } else if (select && page==19) [self focusControl:[controls objectForKey:@"demo.history"]];
        else if (select && detail) {
            NSView *tabs=[controls objectForKey:@"tab"];
            if ([tabs isKindOfClass:[LMSegments class]]) tabs=[(LMSegments *)tabs selectedButton];
            if ([tabs acceptsFirstResponder]) [self focusControl:tabs];
            else if ([[self window] firstResponder]==[self window])
                [[self window] makeFirstResponder:compact ? (NSView *)back : list];
        } else if (select && ![search currentEditor] && ![search isHidden]) {
            [[self window] makeFirstResponder:search];
        }
        [self syncPairingSheet:next];
    }
}
- (void)openWindow {
    if (opened) return;
    opened=YES;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(openWindow) object:nil];
    [[self window] makeKeyAndOrderFront:nil];
    if (!detail && ![search isHidden] && ![text(state,@"focusKey") length])
        [[self window] makeFirstResponder:search];
}
- (void)send:(NSString *)key value:(id)value { [self send:key value:value from:acting]; }
// The answer to a request goes under the row of the control that sent it. A request nobody on the page
// sent, such as Undo from the menu, is answered in the strip.
- (void)send:(NSString *)key value:(id)value from:(NSString *)control {
    if ([key isEqual:@"display.enable"] || [key isEqual:@"display.mode"] ||
        [key isEqual:@"display.rate"] || [key isEqual:@"display.transform"]) {
        [displayFocus release]; displayFocus=[key copy];
    }
    NSNumber *revision=field(field(state,@"screens"),@"revision");
    if (revision && value && [key hasPrefix:@"display."] && ![key isEqual:@"display.identify"])
        value=[NSDictionary dictionaryWithObjectsAndKeys:revision,@"revision",value,@"value",nil];
    if (control) [askedBy setObject:control forKey:key]; else [askedBy removeObjectForKey:key];
    NSMutableData *data=[NSMutableData dataWithData:[NSJSONSerialization dataWithJSONObject:
        [NSArray arrayWithObjects:key,value ?: @"",nil] options:0 error:NULL]];
    [data appendBytes:"\n" length:1];
    NSUInteger offset=0;
    while (offset<[data length]) {
        ssize_t n=send(settingsSocketFd,(const char *)[data bytes]+offset,[data length]-offset,MSG_NOSIGNAL);
        if (n<0 && errno==EINTR) continue;
        if (n<=0) { [NSApp terminate:nil]; return; }
        offset+=n;
    }
}
- (BOOL)windowShouldClose:(id)sender {
    if (sheet) {
        [sheet keyDown:[NSEvent keyEventWithType:NSKeyDown location:NSZeroPoint modifierFlags:0
            timestamp:0 windowNumber:[[self window] windowNumber] context:nil characters:@"\033"
            charactersIgnoringModifiers:@"\033" isARepeat:NO keyCode:0]];
        return NO;
    }
    LMReview *review=[LMReview activeIn:[self window]];
    if (review) { [review cancel:self]; return NO; }
    if (page==11) [self flushPendingProfileEdits];
    [accentPanel close];
    return YES;
}
- (void)review:(LMReview *)review {
    NSString *key=[decision firstObject];
    id value=[decision lastObject];
    NSString *refused=nil;
    if ([review confirmed]) {
        acting=asker;       // the control that opened the sheet asked for what it confirms
        if ([key isEqual:@"accounts.remove"]) {
            for (NSDictionary *account in field(field(state,@"online"),@"accounts"))
                if ([field(account,@"id") isEqual:value]) { [self send:key value:value]; break; }
        } else if ([key isEqual:@"forget"]) {
            [self send:key value:value];
        } else if ([key isEqual:@"bluetooth.forget"] || [key isEqual:@"printers.remove"]) {
            [self send:key value:value];
        } else if ([key isEqual:@"continuity.unpair"] || [key isEqual:@"casting.forget"]) {
            [self send:key value:value];
        } else if ([key isEqual:@"assistant.fullAccessDefault"] || [key isEqual:@"assistant.removeCustom"] || [key isEqual:@"assistant.model"] || [key isEqual:@"assistant.hfInstall"]) {
            [self send:key value:value];
        } else if ([key isEqual:@"assistant.usage.early_reset"]) {
            // Only what the question said is used.
            refused=usageOfferRefused(usageOffer,usage,[[NSDate date] timeIntervalSince1970]);
            if (!refused) [self send:key value:value];
        } else [self send:key value:nil];
        acting=nil;
    }
    [decision release]; decision=nil;
    [usageOffer release]; usageOffer=nil;
    if (refused) [self answer:refused error:YES];
}
- (void)review:(NSString *)title reason:(NSString *)reason confirm:(NSString *)label request:(NSArray *)request {
    if (decision || sheet || pairingSheet) return;
    LMReview *review=[LMReview presentIn:[self window] header:0 title:title explanation:reason confirm:label
        target:self action:@selector(review:)];
    if (review) {
        decision=[request copy];
        // Granting consent loses nothing. Every other request here forgets or removes something.
        NSString *key=[request objectAtIndex:0];
        [review setConstructive:[key isEqual:@"assistant.fullAccessDefault"] || [key isEqual:@"assistant.usage.early_reset"]
            || [key isEqual:@"assistant.hfInstall"]
            || ([key isEqual:@"assistant.model"] && [[[request lastObject] firstObject] isEqual:@"install"])];
        [review setTextScale:scale touch:[self byTouch] rightToLeft:rtl];
    }
}
// The number beside a slider follows it, unless somebody is typing there.
- (void)sliderSettled:(LiveSlider *)slider {
    NSString *key=[[controls allKeysForObject:slider] firstObject];
    NSTextField *exact=[controls objectForKey:[@"exact." stringByAppendingString:key ?: @""]];
    if (![exact currentEditor]) { [exact setIntValue:[slider intValue]]; [exact setTag:0]; }
}
- (void)action:(NSControl *)sender {
    NSString *key=[[controls allKeysForObject:sender] firstObject];
    [asker autorelease]; asker=[key copy];
    [answered release]; answered=nil;
    acting=asker; [self act:sender key:key]; acting=nil;
}
// What Settings itself has to say to the control that was just used.
- (void)answer:(NSString *)words error:(BOOL)error {
    [answered release];
    answered=asker ? [[NSArray alloc] initWithObjects:asker,words,[NSNumber numberWithBool:error],nil] : nil;
    [self render];
}
- (void)act:(NSControl *)sender key:(NSString *)key {
    if (!key || [key isEqual:@"typing"]) return;
    if ([key hasPrefix:@"folio."]) { [self folioAction:key control:sender]; return; }
    if ([key hasPrefix:@"firewall."]) { [self firewallAction:key sender:sender]; return; }
    if ([key hasPrefix:@"keys."] || [key isEqual:@"input.shortcuts"]) {
        [self shortcutAction:key]; return;
    }
    if ([key isEqual:@"password"]) key=@"join";
    if ([key hasPrefix:@"battery.open."]) { [self openDeviceSettings:[(DeviceBatteryLink *)sender opens]]; return; }
    if ([key isEqual:@"place.change"] || [key isEqual:@"place.cancel"]) {
        editingPlace=[key isEqual:@"place.change"];
        [draft removeObjectForKey:@"placeName"];
        [askedBy removeObjectForKey:@"place.set"];
        [self render];
        [self focusControl:[controls objectForKey:editingPlace ? @"place.name" : @"place.change"]];
        return;
    }
    if ([key isEqual:@"place.name"] || [key isEqual:@"place.set"]) {
        NSString *typed=[[controls objectForKey:@"place.name"] stringValue];
        if (![typed length]) typed=text(draft,@"placeName");
        typed=[typed stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (![typed length]) [self focusControl:[controls objectForKey:@"place.name"]];
        if (!number(state,@"placeBusy")) [self send:@"place.set" value:typed];
        return;
    }
    if ([key isEqual:@"place.clear"]) { [self send:key value:[NSNull null]]; return; }
    if ([key isEqual:@"timeZone.change"]) { [self changeTimeZone]; return; }
    if ([key isEqual:@"computerName.change"]) { [self changeComputerName]; return; }
    if ([key isEqual:@"formats.change"]) { [self changeFormats]; return; }
    if ([key isEqual:@"crashReports.review"]) { [self reviewCrashReports]; return; }
    if ([key isEqual:@"user.camera"]) { [self takePhoto]; return; }
    if ([key isEqual:@"user.password"]) { [self changePassword]; return; }
    if ([key isEqual:@"recent.days"]) {
        NSInteger index=[(NSPopUpButton *)sender indexOfSelectedItem];
        NSArray *retention=field(field(state,@"recent"),@"retention");
        if (index>=0 && (NSUInteger)index<[retention count]) [self send:key value:[retention objectAtIndex:index]];
        return;
    }
    if ([key isEqual:@"recent.add"]) {
        NSOpenPanel *panel=[NSOpenPanel openPanel];
        [panel setTitle:@"Exclude Folder from Recent Files"];
        [panel setCanChooseDirectories:YES];
        [panel setCanChooseFiles:NO];
        [panel setAllowsMultipleSelection:NO];
        [panel setNameFieldStringValue:@""];
        [panel setNameFieldLabel:@"Name:"];
        [(NSButton *)[[panel contentView] viewWithTag:NSFileHandlingPanelOKButton] setTitle:@"Exclude Folder"];
        NSInteger result=[panel runModalForDirectory:NSHomeDirectory() file:nil types:nil relativeToWindow:[self window]];
        if (result==NSOKButton && [[panel filenames] count]) [self send:key value:[[panel filenames] firstObject]];
        return;
    }
    if ([key hasPrefix:@"recent.remove."]) {
        [self send:@"recent.remove" value:[key substringFromIndex:[@"recent.remove." length]]];
        return;
    }
    if ([key isEqual:@"ambient.clear"]) {
        [self review:@"Clear the Recall index?"
            reason:@"Remove cached text and categories from this computer and pause assistance. Your original files and app records stay intact."
            confirm:@"Clear Index" request:[NSArray arrayWithObject:key]];
        return;
    }
    if ([key isEqual:@"recent.clear"]) {
        [self review:@"Clear Recent Files?"
            reason:@"This clears recent file history in Files, Editor and the Dock. Your files and third-party histories stay intact. You can’t undo this."
            confirm:@"Clear Recent Files" request:[NSArray arrayWithObject:key]];
        return;
    }
    if ([key hasPrefix:@"wifi."]) { [self wifiAction:[key substringFromIndex:5]]; return; }
    if ([key hasPrefix:@"backups."]) { [self backupsAction:key sender:sender]; return; }
    if ([key isEqual:@"motion"]) {
        BOOL on=[(NSSwitch *)sender state]==NSOnState;
        NSUserDefaults *defaults=[NSUserDefaults standardUserDefaults];
        [defaults synchronize];
        NSDictionary *old=[defaults persistentDomainForName:NSGlobalDomain] ?: [NSDictionary dictionary];
        NSMutableDictionary *global=[NSMutableDictionary dictionaryWithDictionary:old];
        [global setObject:[NSNumber numberWithBool:on] forKey:@"LumenReducedMotion"];
        [defaults setPersistentDomain:global forName:NSGlobalDomain];
        if (![defaults synchronize]) {
            [defaults setPersistentDomain:old forName:NSGlobalDomain];
            [self answer:@"Could not save Reduce motion. Check your home folder permissions." error:YES];
            return;
        }
        // The shell service tells the compositor and the shell (desktop/motion.py).
        [self send:@"motion" value:[NSNumber numberWithBool:on]];
        [self render]; return;
    }
    if ([key hasPrefix:@"mode."]) { [self send:@"mode" value:[NSNumber numberWithInt:[[key pathExtension] intValue]]]; return; }
    if ([key isEqual:@"picker"]) { [self chooseAccent]; return; }
    if ([key isEqual:@"resetTheme"] || [key hasPrefix:@"swatch."]) {
        if ([custom currentEditor]) [[self window] makeFirstResponder:sender];
        [custom setTag:0];
    }
    if ([key hasPrefix:@"swatch."]) { [self send:@"accent" value:[key pathExtension]]; return; }
    if ([key hasPrefix:@"delivery."]) {
        NSString *mode=[words(@"panel|history|off") objectAtIndex:[(NSPopUpButton *)sender indexOfSelectedItem]];
        [self send:@"notifications" value:[NSArray arrayWithObjects:[key substringFromIndex:9],mode,nil]]; return;
    }
    if ([key isEqual:@"chime"] || [key hasPrefix:@"topic:"] || [key hasPrefix:@"organize:"]) {
        [self send:@"notifications" value:[NSArray arrayWithObjects:key,[NSNumber numberWithBool:[(NSSwitch *)sender state]],nil]]; return;
    }
    if ([key isEqual:@"custom"]) key=@"accent";
    if ([key isEqual:@"light"] || [key isEqual:@"dark"]) {
        NSString *from=text(state,@"light_time"), *until=text(state,@"dark_time");
        NSInteger index=[(NSPopUpButton *)sender indexOfSelectedItem];
        BOOL day=[key isEqual:@"light"];
        NSArray *times=startTimes(day ? from : until);
        if (index<0 || index>=(NSInteger)[times count]) return;
        NSString *time=[times objectAtIndex:index];
        [self send:@"schedule" value:[NSArray arrayWithObjects:day ? time : from,day ? until : time,nil]];
        return;
    }
    if ([key isEqual:@"name"] || [key isEqual:@"email"]) key=[@"user." stringByAppendingString:key];
    if ([key hasPrefix:@"exact."]) {
        key=[key substringFromIndex:6];
        NSSlider *slider=[controls objectForKey:key];
        NSScanner *scanner=[NSScanner scannerWithString:[sender stringValue]];
        int value;
        if (![scanner scanInt:&value] || ![scanner isAtEnd] || value<[slider minValue] || value>[slider maxValue]) {
            [self answer:[NSString stringWithFormat:@"Enter a whole number from %d to %d.",(int)[slider minValue],(int)[slider maxValue]] error:YES];
            [self focusControl:sender]; return;
        }
        [sender setTag:0];
        if ([key hasPrefix:@"folio."]) {
            [slider setIntValue:value]; [self folioAction:key control:slider]; return;
        }
        [self send:key value:[NSNumber numberWithInt:value]]; return;
    }
    if ([key isEqual:@"accountPicker"]) {
        NSArray *accounts=field(field(state,@"online"),@"accounts");
        NSInteger index=[(NSPopUpButton *)sender indexOfSelectedItem];
        if (index>=0 && index<[accounts count]) {
            [accountID release]; accountID=[text([accounts objectAtIndex:index],@"id") copy]; [self render];
        }
        return;
    }
    if ([key isEqual:@"accounts.cancel"] || [key hasPrefix:@"accounts."]) { [self accountAction:key sender:sender]; return; }
    if ([key isEqual:@"about.copy"]) {
        NSString *report=text(field(state,@"about"),@"copyText");
        BOOL copied=[report length] && LMCopyPlainText(report,sender,[sender bounds]);
        [self answer:copied ? @"System information copied to the clipboard." : @"Could not copy system information." error:!copied];
        return;
    }
    if ([key isEqual:@"about.report"]) { [self reviewHardwareReport]; return; }
    if ([key isEqual:@"about.held"]) { [aboutStorageBar toggleHeld]; [self render]; return; }
    if ([key isEqual:@"about.refresh"] || [key isEqual:@"about.serial"]) { [self send:key value:nil]; return; }
    if ([key isEqual:@"bluetooth.scan"]) {
        BOOL scanning=number(field(state,@"bluetooth"),@"discovering");
        [self send:@"bluetooth.scan" value:[NSNumber numberWithBool:!scanning]];
        return;
    }
    if ([key hasPrefix:@"bluetooth.connect."]) {
        [self send:@"bluetooth.connect" value:[key substringFromIndex:18]];
        return;
    }
    if ([key hasPrefix:@"bluetooth.disconnect."]) {
        [self send:@"bluetooth.disconnect" value:[key substringFromIndex:21]];
        return;
    }
    if ([key hasPrefix:@"bluetooth.pair."]) {
        [self send:@"bluetooth.pair" value:[key substringFromIndex:15]];
        return;
    }
    if ([key hasPrefix:@"bluetooth.forget."]) {
        NSString *devPath=[key substringFromIndex:17];
        NSString *devName=@"this device";
        for (NSDictionary *dev in field(field(state,@"bluetooth"),@"myDevices"))
            if ([text(dev,@"path") isEqual:devPath]) { devName=text(dev,@"name"); break; }
        [self review:@"Forget Bluetooth device?"
              reason:[NSString stringWithFormat:@"Remove “%@” from your paired devices? You will need to pair it again to reconnect.",devName]
             confirm:@"Forget"
             request:[NSArray arrayWithObjects:@"bluetooth.forget",devPath,nil]];
        return;
    }
    if ([key hasPrefix:@"printers."]) { [self printerAction:key sender:sender]; return; }
    if ([key isEqual:@"casting.scan"]) { [self send:@"casting.scan" value:[NSNumber numberWithBool:YES]]; return; }
    if ([key hasPrefix:@"casting.stop"]) { [self send:@"casting.stop" value:nil]; return; }
    if ([key isEqual:@"casting.playPause"]) { [self send:@"casting.playPause" value:nil]; return; }
    if ([key isEqual:@"casting.address"] || [key isEqual:@"casting.addAddress"]) {
        NSString *typed=text(draft,@"castAddress");
        if (![[typed stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] length]) {
            [self answer:@"Enter a TV IP address or hostname." error:YES];
        } else {
            [self send:@"casting.addAddress" value:typed];
        }
        return;
    }
    if ([key hasPrefix:@"casting.cast."]) {
        [self send:@"casting.cast" value:[key substringFromIndex:13]];
        return;
    }
    if ([key hasPrefix:@"casting.pair."]) {
        [self send:@"casting.pair" value:[key substringFromIndex:13]];
        return;
    }
    if ([key hasPrefix:@"casting.forget."]) {
        NSString *tid=[key substringFromIndex:15];
        NSDictionary *found=nil;
        for (NSDictionary *dev in field(field(state,@"casting"),@"devices"))
            if ([text(dev,@"id") isEqual:tid]) { found=dev; break; }
        NSMutableArray *again=[NSMutableArray array];
        if (number(found,@"manual")) [again addObject:@"enter its address"];
        if (number(found,@"paired")) [again addObject:@"type its code or password"];
        [self review:[NSString stringWithFormat:@"Forget “%@”?",found ? text(found,@"name") : @"This TV"]
              reason:[again count] ? [NSString stringWithFormat:@"To cast to it again, you will have to %@.",
                                                                [again componentsJoinedByString:@" and "]]
                                   : @"It leaves this list until it is found again."
             confirm:@"Forget"
             request:[NSArray arrayWithObjects:@"casting.forget",tid,nil]];
        return;
    }
    if ([key isEqual:@"continuity.scan"]) {
        [self send:key value:[NSNumber numberWithBool:YES]];
        return;
    }
    if ([key isEqual:@"continuity.install"] || [key isEqual:@"continuity.stopKDEConnect"]) {
        [self send:key value:nil];
        return;
    }
    if ([key hasPrefix:@"continuity.pair.cancel."]) {
        [self send:@"continuity.pair.cancel" value:[key substringFromIndex:23]];
        return;
    }
    if ([key hasPrefix:@"continuity.pair."]) {
        [self send:@"continuity.pair" value:[key substringFromIndex:16]];
        return;
    }
    if ([key hasPrefix:@"continuity.storage."]) {
        NSString *devId=[key substringFromIndex:19];
        BOOL mounted=NO;
        for (NSDictionary *dev in field(field(state,@"continuity"),@"pairedDevices"))
            if ([text(dev,@"id") isEqual:devId]) { mounted=number(dev,@"storageMounted"); break; }
        [self send:@"continuity.storage" value:[NSArray arrayWithObjects:devId,[NSNumber numberWithBool:!mounted],nil]];
        return;
    }
    if ([key hasPrefix:@"continuity.unpair."]) {
        NSString *devId=[key substringFromIndex:18];
        NSString *devName=@"this phone";
        for (NSDictionary *dev in field(field(state,@"continuity"),@"pairedDevices"))
            if ([text(dev,@"id") isEqual:devId]) { devName=text(dev,@"name"); break; }
        [self review:@"Unpair phone?"
              reason:[NSString stringWithFormat:@"Unpair “%@”? Its files close here, and it can no longer send files to this computer until you pair it again.",devName]
             confirm:@"Unpair"
             request:[NSArray arrayWithObjects:@"continuity.unpair",devId,nil]];
        return;
    }
    if ([key hasPrefix:@"continuity.drop.intake."]) {
        NSString *tail=[key substringFromIndex:23];
        NSRange sep=[tail rangeOfString:@"|" options:NSBackwardsSearch];
        if (sep.location!=NSNotFound) {
            NSString *oid=[tail substringToIndex:sep.location];
            NSString *act=[tail substringFromIndex:sep.location+1];
            [self send:@"continuity.drop.intake" value:[NSArray arrayWithObjects:oid,act,nil]];
        }
        return;
    }
    if ([key hasPrefix:@"model."] || [key hasPrefix:@"modelAlt."]) {
        NSDictionary *info=field(state,@"localModels");
        if (!number(info,@"allowed")) return;
        NSString *itemID=[key substringFromIndex:[key rangeOfString:@"."].location+1];
        BOOL secondary=[key hasPrefix:@"modelAlt."];
        if ([itemID isEqual:@"browseHF"]) {
            [self rememberLocation];
            browsingHF=YES;
            [self render];
            NSDictionary *hf=field(state,@"hfBrowser");
            if (!number(hf,@"searched") && !number(hf,@"busy"))
                [self send:@"assistant.hfSearch" value:@""];
            if (hfSearchField) [[self window] makeFirstResponder:hfSearchField];
            return;
        }
        if ([itemID isEqual:@"importGGUF"]) {
            NSOpenPanel *panel=[NSOpenPanel openPanel];
            [panel setTitle:@"Import GGUF Model"];
            [panel setCanChooseDirectories:NO];
            [panel setCanChooseFiles:YES];
            [panel setAllowsMultipleSelection:NO];
            [panel setAllowedFileTypes:[NSArray arrayWithObject:@"gguf"]];
            [panel setDirectory:NSHomeDirectory()];
            if ([panel runModal]==NSOKButton && [[panel filenames] count])
                [self send:@"assistant.importModel" value:[[panel filenames] firstObject]];
            return;
        }
        if ([itemID isEqual:@"openConnections"]) {
            if (actionsTab!=4) [self rememberLocation];
            browsingHF=NO;
            actionsTab=4;
            [self render];
            return;
        }
        if ([itemID isEqual:@"moreStarters"]) {
            showMoreStarters=!showMoreStarters;
            [self render];
            return;
        }
        if ([itemID hasPrefix:@"details."]) {
            NSString *mid=[itemID substringFromIndex:8];
            if ([openModelDetails containsObject:mid]) [openModelDetails removeObject:mid];
            else [openModelDetails addObject:mid];
            [self render];
            return;
        }
        if ([itemID hasPrefix:@"reoptimize."]) {
            NSString *mid=[itemID substringFromIndex:11];
            [self send:@"assistant.model" value:[NSArray arrayWithObjects:@"optimize",mid,nil]];
            return;
        }
        if ([itemID isEqual:@"unload"] || [itemID isEqual:@"terms"] || [itemID isEqual:@"runtime"]) {
            NSString *instance=[itemID isEqual:@"unload"] ? text(info,@"instance") : @"";
            [self send:@"assistant.model" value:[NSArray arrayWithObjects:itemID,instance,nil]];
            return;
        }
        for (NSDictionary *service in field(info,@"services")) {
            if (![text(service,@"id") isEqual:itemID]) continue;
            NSString *command=number(service,@"connected") && !secondary ? @"disconnect" : @"connect";
            [self send:@"assistant.model" value:[NSArray arrayWithObjects:command,itemID,nil]];
            return;
        }
        for (NSDictionary *model in field(info,@"models")) {
            if (![text(model,@"id") isEqual:itemID]) continue;
            BOOL active=[itemID isEqual:text(info,@"active")];
            BOOL queued=number(model,@"queued");
            BOOL companion=number(model,@"companion");
            BOOL measured=[field(model,@"benchmarks") isKindOfClass:[NSArray class]] && [field(model,@"benchmarks") count]>0;
            NSString *command=(active || queued) ? @"cancel" : (secondary || (companion && number(model,@"installed"))) ? @"remove"
                : number(model,@"installed") ? (measured ? @"open" : @"optimize") : @"install";
            NSArray *args=[NSArray arrayWithObjects:command,itemID,nil];
            if ([command isEqual:@"remove"]) {
                [self review:[NSString stringWithFormat:@"Remove %@?",text(model,@"name")]
                      reason:companion ? @"Delete the extra NPU files from this account. The original model and your conversations will stay on this computer."
                                       : @"Delete the downloaded model data from this account. Your conversations will stay on this computer."
                     confirm:@"Remove" request:[NSArray arrayWithObjects:@"assistant.model",args,nil]];
            } else if ([command isEqual:@"install"] && [text(model,@"terms") length]) {
                [self review:[NSString stringWithFormat:@"Download %@?",text(model,@"name")]
                      reason:[NSString stringWithFormat:@"Use of this model is subject to the Gemma Terms of Use. To review them, cancel and choose Read Gemma Terms of Use.\n\n%@",text(model,@"terms")]
                     confirm:@"Agree and Download" request:[NSArray arrayWithObjects:@"assistant.model",args,nil]];
            } else [self send:@"assistant.model" value:args];
            return;
        }
        return;
    }
    if ([key hasPrefix:@"hf."]) {
        if ([key isEqual:@"hf.back"]) {
            if ([historyBack count] && number([historyBack lastObject],@"page")==17 && !number([historyBack lastObject],@"browsingHF"))
                [self historyBack:nil];
            else {
                [self rememberLocation];
                browsingHF=NO;
                [self render];
            }
            return;
        }
        if ([key isEqual:@"hf.query"] || [key isEqual:@"hf.search"]) {
            NSString *raw=hfSearchField ? [hfSearchField stringValue] : ([draft objectForKey:@"hfQuery"] ?: @"");
            NSString *q=[raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
            [draft setObject:q forKey:@"hfQuery"];
            [self send:@"assistant.hfSearch" value:q];
            return;
        }
        if ([key isEqual:@"hf.filter"]) {
            NSArray *modes=words(@"fit|vision|tools|all");
            NSInteger idx=[hfFilterTabs selectedIndex];
            if (idx>=0 && (NSUInteger)idx<[modes count]) {
                [hfFilter release];
                hfFilter=[[modes objectAtIndex:(NSUInteger)idx] retain];
                [self render];
            }
            return;
        }
        if ([key hasPrefix:@"hf.quant."]) {
            NSString *repoId=[key substringFromIndex:9];
            NSString *qid=[[(NSPopUpButton *)sender selectedItem] representedObject];
            if ([repoId length] && [qid isKindOfClass:[NSString class]] && [qid length]) {
                [hfSelectedQuant setObject:qid forKey:repoId];
                [self render];
            }
            return;
        }
        if ([key hasPrefix:@"hf.dl."]) {
            NSString *repoId=[key substringFromIndex:6];
            NSDictionary *repo=nil;
            for (NSDictionary *item in field(field(state,@"hfBrowser"),@"results"))
                if ([text(item,@"repoId") isEqual:repoId]) { repo=item; break; }
            if (!repo || !number(repo,@"compatible")) return;
            NSArray *quants=field(repo,@"quants");
            NSString *chosenID=[hfSelectedQuant objectForKey:repoId] ?: text(repo,@"defaultQuant");
            NSDictionary *quant=nil;
            for (NSDictionary *q in quants)
                if ([text(q,@"id") isEqual:chosenID]) { quant=q; break; }
            if (!quant) quant=[quants firstObject];
            if (!quant) return;
            NSString *modelId=text(quant,@"modelId");
            NSDictionary *localInfo=field(state,@"localModels");
            for (NSDictionary *m in field(localInfo,@"models")) {
                if (![text(m,@"id") isEqual:modelId]) continue;
                BOOL mActive=[modelId isEqual:text(localInfo,@"active")];
                if (mActive || number(m,@"queued")) {
                    [self send:@"assistant.model" value:[NSArray arrayWithObjects:@"cancel",modelId,nil]];
                    return;
                }
                if (number(m,@"installed")) {
                    BOOL measured=[field(m,@"benchmarks") isKindOfClass:[NSArray class]] && [field(m,@"benchmarks") count]>0;
                    [self send:@"assistant.model" value:[NSArray arrayWithObjects:measured ? @"open" : @"optimize",modelId,nil]];
                    return;
                }
                break;
            }
            NSString *qid=text(quant,@"id");
            NSArray *reqArgs=[NSArray arrayWithObjects:repoId,qid,nil];
            if (number(repo,@"licenseReview")) {
                NSString *sha=text(repo,@"sha");
                NSString *shortSha=[sha length]>8 ? [sha substringToIndex:8] : sha;
                NSString *licLink=text(repo,@"licenseLink");
                NSString *reason=[NSString stringWithFormat:@"From %@ (%@ · revision %@).\nDownload size: %@.\nLicense: %@.%@\n\nDownloaded weights run offline inside LumenStep’s sandbox.",
                    text(repo,@"repoId"),text(repo,@"owner"),[shortSha length] ? shortSha : @"pinned",
                    text(quant,@"sizeText"),text(repo,@"license"),
                    [licLink length] ? [@"\n" stringByAppendingString:licLink] : @""];
                [self review:[NSString stringWithFormat:@"Download %@?",text(repo,@"name")]
                      reason:reason
                     confirm:@"Agree and Download"
                     request:[NSArray arrayWithObjects:@"assistant.hfInstall",reqArgs,nil]];
            } else {
                [self send:@"assistant.hfInstall" value:reqArgs];
            }
            return;
        }
        return;
    }
    if ([key hasPrefix:@"assistant.mcpToggle."]) {
        NSString *sid=[key substringFromIndex:20];
        BOOL on=[(NSSwitch *)sender state]==NSOnState;
        [self send:@"assistant.mcpToggle" value:[NSArray arrayWithObjects:sid,[NSNumber numberWithBool:on],nil]];
        return;
    }
    if ([key hasPrefix:@"assistant.mcpRemove."]) {
        [self send:@"assistant.mcpRemove" value:[key substringFromIndex:20]];
        return;
    }
    if ([key isEqual:@"assistant.mcpAdd"]) {
        NSString *nm=[[mcpSrvNameField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        NSString *cmd=[[mcpSrvCmdField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        NSString *args=[[mcpSrvArgsField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        if (![nm length] || ![cmd length]) {
            [self answer:@"Enter both a server name and a stdio executable command." error:YES];
            return;
        }
        [draft removeObjectForKey:@"mcpSrvName"];
        [draft removeObjectForKey:@"mcpSrvCmd"];
        [draft removeObjectForKey:@"mcpSrvArgs"];
        [self send:@"assistant.mcpAdd" value:[NSArray arrayWithObjects:nm,cmd,args,nil]];
        return;
    }
    if ([key isEqual:@"assistant.mcpImportClipboard"]) {
        NSString *clip=[[NSPasteboard generalPasteboard] stringForType:NSStringPboardType] ?: @"";
        [self send:@"assistant.mcpImportClipboard" value:clip];
        return;
    }
    if ([key isEqual:@"dictation.prepare"] || [key isEqual:@"dictation.cancelPrepare"] ||
        [key isEqual:@"osk.toggle"] || [key isEqual:@"osk.clearWords"] ||
        [key isEqual:@"stylus.openNotes"] || [key isEqual:@"stylus.captureRegion"] ||
        [key isEqual:@"assistant.open"] || [key isEqual:@"assistant.refresh"] || [key isEqual:@"mcp.copyConfig"]) {
        [self send:key value:nil];
        return;
    }
    if ([key hasPrefix:@"usage."]) {
        NSString *aid=nil;
        for (NSString *kind in words(@"usage.more.|usage.page.|usage.reset."))
            if ([key hasPrefix:kind]) aid=[key substringFromIndex:[kind length]];
        NSDictionary *agent=usageAgentNamed(usage,aid);
        NSTimeInterval now=[[NSDate date] timeIntervalSince1970];
        if ([key isEqual:@"usage.check"]) {
            if (usageNumber(usage,@"checking")) return;       // it is under way
            [(AgentUsageHeader *)[controls objectForKey:@"usage.summary"] personAsked];
            [self send:@"assistant.usage.check" value:nil];
        } else if ([key isEqual:@"usage.accounts"]) {
            if (actionsTab!=0) [self rememberLocation];
            actionsTab=0;
            [self render];
        } else if ([key hasPrefix:@"usage.more."]) {
            if ([usageOpen containsObject:aid]) [usageOpen removeObject:aid]; else [usageOpen addObject:aid];
            [self render];
        } else if ([key hasPrefix:@"usage.page."]) {
            if (![usagePage(agent) openAddress]) [self answer:@"The page couldn’t be opened. Check the default browser in Default Apps." error:YES];
        } else if (agent) {
            agent=usageAt(agent,now);
            [self review:usageResetTitle(agent) reason:usageResetReason(agent,now) confirm:@"Use Reset"
                request:[NSArray arrayWithObjects:@"assistant.usage.early_reset",aid,nil]];
            if (decision && !usageOffer) usageOffer=[agent retain];
        }
        return;
    }
    if ([key hasPrefix:@"assistant.login."]) {
        [self send:@"assistant.login" value:[key substringFromIndex:16]];
        return;
    }
    if ([key hasPrefix:@"assistant.install."]) {
        [self send:@"assistant.install" value:[key substringFromIndex:18]];
        return;
    }
    if ([key hasPrefix:@"assistant.guide."]) {
        NSString *pid=[key substringFromIndex:16];
        NSString *pName=@"Agent CLI", *hint=@"Install the official CLI on your PATH, then click Refresh.";
        for (NSDictionary *pr in field(field(state,@"assistant"),@"providers")) {
            if ([text(pr,@"id") isEqual:pid]) {
                pName=text(pr,@"name");
                if ([text(pr,@"installHint") length]) hint=text(pr,@"installHint");
                break;
            }
        }
        LMReview *guide=[LMReview presentIn:[self window] header:0
            title:[NSString stringWithFormat:@"Install %@",pName]
            explanation:[NSString stringWithFormat:@"Install the official %@ CLI in Terminal (LumenStep never bundles proprietary agent binaries or asks for API keys):\n\n%@",pName,hint]
            confirm:nil target:nil action:NULL];
        if (guide) [guide setTextScale:scale touch:[self byTouch] rightToLeft:rtl];
        return;
    }
    if ([key hasPrefix:@"assistant.remove."]) {
        NSString *pid=[key substringFromIndex:17];
        NSString *pName=@"this custom agent";
        for (NSDictionary *pr in field(field(state,@"assistant"),@"providers"))
            if ([text(pr,@"id") isEqual:pid]) { pName=text(pr,@"name"); break; }
        [self review:@"Remove custom ACP agent?"
              reason:[NSString stringWithFormat:@"Remove “%@” from Assistant?",pName]
             confirm:@"Remove Agent"
             request:[NSArray arrayWithObjects:@"assistant.removeCustom",pid,nil]];
        return;
    }
    if ([key isEqual:@"assistant.toggleAddCustom"]) {
        addingCustomAgent=!addingCustomAgent;
        [self render];
        return;
    }
    if ([key isEqual:@"assistant.saveCustom"]) {
        NSString *nm=[[acpNameField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        NSString *cmd=[[acpCmdField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        NSString *args=[[acpArgsField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        if (![nm length] || ![cmd length]) {
            [self answer:@"Enter both an agent name and an ACP executable command." error:YES];
            return;
        }
        addingCustomAgent=NO;
        [draft removeObjectForKey:@"acpName"];
        [draft removeObjectForKey:@"acpCmd"];
        [draft removeObjectForKey:@"acpArgs"];
        [self send:@"assistant.addCustom" value:[NSArray arrayWithObjects:nm,cmd,args,nil]];
        return;
    }
    if ([key isEqual:@"assistant.saveCustomFolder"]) {
        NSString *folder=[[assistantCustomFolderField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        [draft removeObjectForKey:@"assistantCustomFolder"];
        [self send:@"assistant.customFolder" value:folder];
        return;
    }
    if ([key isEqual:@"assistant.browseCustomFolder"]) {
        NSOpenPanel *panel=[NSOpenPanel openPanel];
        [panel setTitle:@"Choose Default Assistant Folder"];
        [panel setCanChooseDirectories:YES];
        [panel setCanChooseFiles:NO];
        [panel setAllowsMultipleSelection:NO];
        [panel setDirectory:NSHomeDirectory()];
        if ([panel runModal]==NSOKButton && [[panel filenames] count]) {
            [draft removeObjectForKey:@"assistantCustomFolder"];
            [self send:@"assistant.customFolder" value:[[panel filenames] firstObject]];
        }
        return;
    }
    if ([key isEqual:@"assistant.fullAccessDefault"]) {
        // The choice stays on Safe Mode until the sheet is confirmed.
        if ([(NSPopUpButton *)sender indexOfSelectedItem]==1) {
            [(NSPopUpButton *)sender selectItemAtIndex:0];
            [self review:@"Enable Full Access (Unsupervised Mode)?"
                  reason:@"New Assistant threads and Desktop MCP sessions will gain full read and write access to your Home folder (~/) and run terminal commands and desktop app actions (including sending mail and moving files) without confirmation prompts."
                 confirm:@"Enable Full Access"
                 request:[NSArray arrayWithObjects:@"assistant.fullAccessDefault",[NSNumber numberWithBool:YES],nil]];
        } else {
            [self send:@"assistant.fullAccessDefault" value:[NSNumber numberWithBool:NO]];
        }
        return;
    }
    if ([key isEqual:@"ambient.sources"]) {
        NSDictionary *info=field(state,@"ambient");
        BOOL allOn=YES;
        for (NSString *k in words(@"documents|recording|article|event|contact|mail|notes"))
            if (!number(info,k)) { allOn=NO; break; }
        [self send:@"ambient.sources" value:[NSNumber numberWithBool:!allOn]];
        return;
    }
    if ([key isEqual:@"ambient.pause"]) {
        BOOL paused=number(field(state,@"ambient"),@"paused");
        [self send:@"ambient.paused" value:[NSNumber numberWithBool:!paused]];
        return;
    }
    if ([key hasPrefix:@"actions.open."]) {
        NSString *gid=[key substringFromIndex:[@"actions.open." length]];
        if ([openActionGroups containsObject:gid]) [openActionGroups removeObject:gid];
        else [openActionGroups addObject:gid];
        [self render];
        return;
    }
    if ([key hasPrefix:@"actions.group."]) {
        NSString *gid=[key substringFromIndex:[@"actions.group." length]];
        BOOL on=[(NSSwitch *)sender state]==NSOnState;
        if ([gid isEqual:@"localAI"]) {
            [self send:@"ambient.local_tools" value:[NSNumber numberWithBool:on]];
            return;
        }
        NSArray *items=[self providersForActionGroup:gid];
        if ([items count]) {
            NSMutableArray *updates=[NSMutableArray arrayWithCapacity:[items count]];
            for (NSDictionary *prov in items)
                [updates addObject:[NSArray arrayWithObjects:text(prov,@"id"),[NSNumber numberWithBool:on],nil]];
            [self send:@"actions.providers" value:updates];
        }
        return;
    }
    if ([key hasPrefix:@"actions.provider."]) {
        NSString *pid=[key substringFromIndex:17];
        BOOL on=[(NSSwitch *)sender state]==NSOnState;
        [self send:@"actions.provider" value:[NSArray arrayWithObjects:pid,[NSNumber numberWithBool:on],nil]];
        return;
    }
    if ([key isEqual:@"back"]) { [self goBack:nil]; return; }
    if ([key isEqual:@"wallpaper.link"]) {
        if (page!=4 || filtering || (compact && !detail)) [self rememberLocation];
        [search setStringValue:@""];
        filtering=NO; page=4; detail=YES;
        [self filterForSearchChange:YES];
        [self focusControl:[controls objectForKey:@"browse"]];
        return;
    }
    if ([key isEqual:@"browse"]) {
        if (!browsing) [self rememberLocation];
        browsing=detail=YES; [self send:@"gallery.open" value:@""];
        [self render]; [self focusControl:[controls objectForKey:@"back"]];
        return;
    }
    if ([key isEqual:@"user.name"] || [key isEqual:@"user.email"]) {
        [self commitProfileField:[key substringFromIndex:5] onlyIfValid:NO force:YES];
        return;
    }
    if ([key hasPrefix:@"display.move."]) {
        // Keep keyboard focus nearby when the next state rebuilds the buttons.
        [[self window] makeFirstResponder:arrangement];
        [self send:@"display.move" value:[key pathExtension]];
        return;
    }
    BOOL photo=[key isEqual:@"user.photo"];
    if ([key isEqual:@"user.remove"]) [userGallery clearSelection];
    if ([sender isKindOfClass:[InputVisualCard class]]) {
        InputVisualCard *card=(InputVisualCard *)sender;
        if ([card->settingKey length])
            [self send:card->settingKey value:[NSNumber numberWithInt:card->optionValue]];
        return;
    }
    if (photo || [key isEqual:@"addFiles"] || [key isEqual:@"addFolder"]) {
        BOOL folder=[key isEqual:@"addFolder"];
        NSOpenPanel *panel=[NSOpenPanel openPanel];
        [panel setTitle:photo ? @"Choose Profile Picture" : folder ? @"Add a Background Folder" : @"Add Backgrounds"];
        [panel setCanChooseDirectories:folder];
        [panel setCanChooseFiles:!folder];
        [panel setAllowsMultipleSelection:!folder && !photo];
        NSString *pictures=[NSHomeDirectory() stringByAppendingPathComponent:@"Pictures"];
        [panel setDirectory:[[NSFileManager defaultManager] fileExistsAtPath:pictures] ? pictures : NSHomeDirectory()];
        [panel setNameFieldStringValue:@""];
        // GNUstep's setPrompt: changes the filename label.
        [panel setNameFieldLabel:@"Name:"];
        [(NSButton *)[[panel contentView] viewWithTag:NSFileHandlingPanelOKButton]
            setTitle:photo ? @"Choose" : folder ? @"Add Folder" : @"Add"];
        [panel setAllowedFileTypes:photo ? words(@"jpg|jpeg|png") : folder ? nil : words(@"jpg|jpeg|png|webp|bmp|tiff|tif|svg|jxl|avif")];
        if ([panel runModal]==NSOKButton && [[panel filenames] count]) {
            if (photo) {
                [userGallery clearSelection];
                [self cropChosenPhoto:[[panel filenames] firstObject]];
            } else {
                [self send:@"gallery.add" value:[panel filenames]];
            }
        }
        return;
    }
    if ([key isEqual:@"defaults.toggleAll"]) {
        showAllFileTypes=!showAllFileTypes; [self render];
        [self focusControl:[controls objectForKey:@"defaults.toggleAll"]]; return;
    }
    if ([key isEqual:@"defaults.filter"]) return;
    if ([key isEqual:@"ruleSource"]) { ruleSource=[(NSPopUpButton *)sender indexOfSelectedItem]; [self render]; return; }
    if ([powerRules() containsObject:key]) {
        NSInteger i=[(NSPopUpButton *)sender indexOfSelectedItem];
        if (i>=0) [self send:key value:[NSArray arrayWithObjects:[self ruleSourceKey],[NSNumber numberWithInteger:i],nil]];
        return;
    }
    if ([key isEqual:@"tab"]) {
        id oldFocus=[[self window] firstResponder];
        LMSegments *segments=[sender isKindOfClass:[LMSegments class]] ? (LMSegments *)sender : nil;
        BOOL wasInTabs=segments && [oldFocus isKindOfClass:[NSView class]] && [(NSView *)oldFocus isDescendantOf:segments];
        int nextTab=segments ? (int)[segments selectedIndex] : (int)[(NSPopUpButton *)sender indexOfSelectedItem];
        if (*[self tabRef]!=nextTab) [self rememberLocation];
        *[self tabRef]=nextTab;
        if (page==17) browsingHF=NO;
        [self render];
        if (wasInTabs && [segments selectedButton])
            [[self window] makeFirstResponder:[segments selectedButton]];
        return;
    }
    id value=@"";
    if ([key isEqual:@"accent"]) {
        NSString *hex=LMHexFromColor(LMColorFromHex([custom currentValue]));
        if (!hex) {
            [self answer:@"Enter a hex color such as #1766D8." error:YES];
            [self focusControl:custom]; return;
        }
        [[self window] makeFirstResponder:[controls objectForKey:@"accent"]];
        [custom setStringValue:hex]; [custom setTag:0];
        [self send:key value:hex]; return;
    }
    if ([key isEqual:@"join"]) {
        NSString *typed=[[controls objectForKey:@"password"] stringValue];
        if (!joining || number(state,@"networkBusy")) return;
        if (![typed length]) {
            [self answer:@"Type the password of this network first." error:YES];
            [self focusControl:[controls objectForKey:@"password"]]; return;
        }
        value=[NSArray arrayWithObjects:joining,typed,nil];
        [[controls objectForKey:@"password"] setStringValue:@""];
    } else if ([sender isKindOfClass:[NSPopUpButton class]]) {
        NSInteger i=[(NSPopUpButton *)sender indexOfSelectedItem];
        if (i<0) return;
        if (page==8) {
            NSDictionary *entry=field(field(state,@"defaults"),key);
            if (i>=(NSInteger)[field(entry,@"names") count]) return;
        }
        if ([key isEqual:@"assistant.defaultProvider"] || [key isEqual:@"assistant.defaultModel"] || [key isEqual:@"localPerformance"]) {
            value=[[(NSPopUpButton *)sender selectedItem] representedObject];
            if (![value length]) return;
        } else if ([key hasSuffix:@".device"]) {
            NSDictionary *group=field(state,[[key componentsSeparatedByString:@"."] objectAtIndex:0]);
            value=field([field(group,@"devices") objectAtIndex:i],@"id");
        } else value=[NSNumber numberWithInteger:i];
    } else if ([sender isKindOfClass:[NSSlider class]]) {
        value=[NSNumber numberWithInt:[sender intValue]];
        [self sliderSettled:(LiveSlider *)sender];
    }
    else if ([sender isKindOfClass:[NSSwitch class]]) value=[NSNumber numberWithInteger:[(NSSwitch *)sender state]];
    else if ([sender isKindOfClass:[NSButton class]]) value=[NSNumber numberWithInteger:[(NSButton *)sender state]];
    [self send:key value:value];
}
- (NSString *)networkNamed:(NSString *)networkID {
    for (NSString *known in words(@"networks|saved"))
        for (NSDictionary *network in field(state,known))
            if ([text(network,@"id") isEqual:networkID]) return text(network,@"name");
    return nil;
}
- (void)wifiAction:(NSString *)action {
    NSRange dot=[action rangeOfString:@"."];
    NSString *verb=dot.length ? [action substringToIndex:dot.location] : action;
    NSString *networkID=dot.length ? [action substringFromIndex:dot.location+1] : @"";
    if ([verb isEqual:@"cancel"]) {
        NSString *from=[[joining retain] autorelease];
        [joining release]; joining=nil;
        [[controls objectForKey:@"password"] setStringValue:@""];
        [self render];
        [self focusControl:[controls objectForKey:[@"wifi.join." stringByAppendingString:from ?: @""]]];
        return;
    }
    NSString *name=[self networkNamed:networkID];
    if (!name || number(state,@"networkBusy")) return;
    if ([verb isEqual:@"connect"]) [self send:@"connect" value:networkID];
    else if ([verb hasPrefix:@"forget"])
        [self review:[NSString stringWithFormat:@"Forget %@?",name]
            reason:@"This computer will no longer join it on its own. You need its password to join again."
            confirm:@"Forget" request:[NSArray arrayWithObjects:@"forget",networkID,nil]];
    else if ([verb isEqual:@"join"]) {
        for (NSDictionary *network in field(state,@"networks"))
            if ([text(network,@"id") isEqual:networkID] && [text(network,@"state") isEqual:@"open"]) {
                [self send:@"join" value:[NSArray arrayWithObjects:networkID,@"",nil]]; return;
            }
        [[controls objectForKey:@"password"] setStringValue:@""];
        [joining release]; joining=[networkID copy];
        [self render];
        [self focusControl:[controls objectForKey:@"password"]];
    }
}
- (NSDictionary *)printer:(NSString *)printerID {
    for (NSDictionary *printer in field(field(state,@"printers"),@"printers"))
        if ([text(printer,@"id") isEqual:printerID]) return printer;
    return nil;
}
- (void)printer:(NSString *)printerID command:(NSString *)verb {
    NSDictionary *printer=[self printer:printerID];
    if (!printer || [text(printer,@"operation") length]) return;
    if ([verb isEqual:@"remove"]) {
        [self review:@"Remove printer?"
              reason:[NSString stringWithFormat:@"Remove “%@” from this computer? Documents waiting to print on it will be canceled.",text(printer,@"name")]
             confirm:@"Remove"
             request:[NSArray arrayWithObjects:@"printers.remove",printerID,nil]];
        return;
    }
    [self send:[@"printers." stringByAppendingString:verb] value:printerID];
}
- (NSString *)printerVerb:(NSDictionary *)printer {
    return [text(printer,@"state") isEqual:@"paused"] ? @"resume" : @"test";
}
- (void)printerMenu:(NSMenuItem *)item {
    NSArray *request=[item representedObject];
    [self printer:[request objectAtIndex:1] command:[request objectAtIndex:0]];
}
- (NSMenu *)menuForSplitButton:(LMSplitButton *)split {
    NSString *printerID=[[[controls allKeysForObject:split] firstObject] substringFromIndex:[@"printers.split." length]];
    NSDictionary *printer=[self printer:printerID];
    if (!printer) return nil;
    BOOL paused=[text(printer,@"state") isEqual:@"paused"];
    NSMenu *menu=[[[NSMenu alloc] initWithTitle:[split menuLabel]] autorelease];
    NSArray *items=[NSArray arrayWithObjects:paused ? @"Print Test Page" : @"Pause",paused ? @"test" : @"pause",@"Remove…",@"remove",nil];
    for (NSUInteger i=0;i<[items count];i+=2) {
        if (i) [menu addItem:[NSMenuItem separatorItem]];
        NSMenuItem *item=[menu addItemWithTitle:[items objectAtIndex:i] action:@selector(printerMenu:) keyEquivalent:@""];
        [item setTarget:self];
        [item setRepresentedObject:[NSArray arrayWithObjects:[items objectAtIndex:i+1],printerID,nil]];
    }
    return menu;
}
- (void)printerAction:(NSString *)key sender:(NSControl *)sender {
    NSDictionary *info=field(state,@"printers");
    if ([key isEqual:@"printers.default"]) {
        NSArray *printers=field(info,@"printers");
        // "None" leads the menu until a default exists.
        NSInteger index=[(NSPopUpButton *)sender indexOfSelectedItem]-([(NSPopUpButton *)sender numberOfItems]-(NSInteger)[printers count]);
        if (index>=0 && index<(NSInteger)[printers count]) {
            NSString *chosen=text([printers objectAtIndex:index],@"id");
            if (![chosen isEqual:text(info,@"default")]) [self send:key value:chosen];
        }
    } else if ([key hasPrefix:@"printers.primary."]) {
        NSString *printerID=[key substringFromIndex:[@"printers.primary." length]];
        [self printer:printerID command:[self printerVerb:[self printer:printerID]]];
    } else if ([key hasPrefix:@"printers.job.cancel."])
        [self send:@"printers.job.cancel" value:[NSNumber numberWithInt:[[key substringFromIndex:[@"printers.job.cancel." length]] intValue]]];
    else if ([key hasPrefix:@"printers.add."])
        [self send:@"printers.add" value:[key substringFromIndex:[@"printers.add." length]]];
    else if ([key isEqual:@"printers.search"])
        [self send:key value:[NSNumber numberWithBool:!number(info,@"searching")]];
    else if ([key isEqual:@"printers.address"] || [key isEqual:@"printers.addAddress"]) {
        NSString *typed=text(draft,@"printerAddress");
        if (![[typed stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] length]) {
            [self answer:@"Enter the printer’s host name, IP address or ipp:// address." error:YES];
            [self focusControl:[controls objectForKey:@"printers.address"]];
        } else if (!number(info,@"busy")) {
            [addressKnown release];
            addressKnown=[[NSSet setWithArray:[field(info,@"printers") valueForKey:@"id"] ?: [NSArray array]] retain];
            addressBusy=NO;
            [self send:@"printers.addAddress" value:typed];
        }
    } else [self send:key value:[NSNull null]]; // refresh and advanced
}
// Keep a submitted address until its printer appears, so a typo can be corrected.
- (void)settleAddress {
    if (!addressKnown) return;
    NSDictionary *info=field(state,@"printers");
    BOOL added=NO;
    for (NSDictionary *printer in field(info,@"printers")) if (![addressKnown containsObject:text(printer,@"id")]) added=YES;
    if (number(info,@"busy")) addressBusy=YES;
    if (added) {
        [draft removeObjectForKey:@"printerAddress"];
        [[controls objectForKey:@"printers.address"] setStringValue:@""];
    }
    if (added || (addressBusy && !number(info,@"busy"))) { [addressKnown release]; addressKnown=nil; }
}
- (id)control:(Class)type key:(NSString *)key {
    id v=[controls objectForKey:key];
    if (![v isKindOfClass:type]) v=[[[type alloc] initWithFrame:NSZeroRect] autorelease];
    [nextControls setObject:v forKey:key]; [order addObject:v];
    [v setTarget:self]; [v setAction:@selector(action:)];
    [v setEnabled:YES];
    return v;
}
- (LMPreferenceRow *)heading:(NSString *)title {
    LMPreferenceRow *r=[form addRow:title controls:nil];
    r->size=LMTypeHeadingSize; r->bold=YES;
    r->topGap=LMSpace3; r->gap=LMSpace2;
    return r;
}
- (void)help:(NSString *)message {
    if (![message length]) return;
    LMPreferenceRow *r=[form addRow:message controls:nil];
    r->muted=YES; r->gap=LMSpace3;
}
- (LMPreferenceLabel *)row:(NSString *)name detail:(NSString *)info {
    LMPreferenceLabel *value=[[[LMPreferenceLabel alloc] initWithFrame:NSZeroRect] autorelease];
    [value setStringValue:info ?: @""]; [value setTextColor:LMColorInk()];
    [value setToolTip:info];
    LMPreferenceRow *r=[form addRow:name controls:[NSArray arrayWithObject:value]];
    r->minimum=LMLayoutNavigationMin; r->gap=LMSpace4;
    return value;
}
- (NSButton *)button:(NSString *)name key:(NSString *)key {
    NSButton *b=[self control:[NSButton class] key:key]; [b setTitle:name]; return b;
}
- (void)buttons:(NSArray *)buttons {
    LMPreferenceRow *r=[form addRow:nil controls:buttons];
    r->hugControls=YES; r->ungrouped=YES; r->gap=LMSpace4;
}
- (NSSwitch *)check:(NSString *)name detail:(NSString *)sub key:(NSString *)key on:(BOOL)on {
    NSSwitch *b=[self control:[NSSwitch class] key:key];
    [b setState:on ? NSOnState : NSOffState]; [b setToolTip:name];
    LMPreferenceRow *row=[form addRow:name controls:[NSArray arrayWithObject:b]];
    row->gap=LMSpace4;
    if ([sub length]) [row setDetail:sub];
    return b;
}
- (NSSwitch *)check:(NSString *)name key:(NSString *)key on:(BOOL)on {
    return [self check:name detail:nil key:key on:on];
}
- (NSPopUpButton *)choice:(NSString *)name detail:(NSString *)sub key:(NSString *)key items:(NSArray *)items index:(int)index {
    LMPreferenceChoice *b=[self control:[LMPreferenceChoice class] key:key];
    [b setToolTip:name];
    if (![[b itemTitles] isEqual:items]) {
        [b removeAllItems];
        for (NSString *item in items) {
            NSString *title=item; int i=2;
            while ([b indexOfItemWithTitle:title]>=0) title=[NSString stringWithFormat:@"%@ (%d)",item,i++];
            [b addItemWithTitle:title];
        }
    }
    [b selectItemAtIndex:index]; [b setEnabled:[items count]>0];
    LMPreferenceRow *row=[form addRow:name controls:[NSArray arrayWithObject:b]];
    row->minimum=LMLayoutNavigationMin; row->gap=LMSpace4;
    if ([sub length]) [row setDetail:sub];
    return b;
}
- (NSPopUpButton *)choice:(NSString *)name key:(NSString *)key items:(NSArray *)items index:(int)index {
    return [self choice:name detail:nil key:key items:items index:index];
}
- (InputVisualCard *)gesture:(InputVisualKind)kind inputs:(NSDictionary *)inputs key:(NSString *)name
                       title:(NSString *)title detail:(NSString *)gestureDetail {
    NSString *key=[@"input." stringByAppendingString:name];
    InputVisualCard *card=[self control:[InputVisualCard class] key:key];
    BOOL on=!field(inputs,name) || number(inputs,name);
    [card configureKind:kind title:title caption:gestureDetail key:key value:!on selected:on touchpad:YES scale:scale];
    return card;
}
- (void)visualRow:(NSString *)label first:(InputVisualCard *)card0 second:(InputVisualCard *)card1 {
    LMPreferenceRow *row=[form addRow:label controls:[NSArray arrayWithObjects:card0,card1,nil]];
    row->stacked=YES;
    row->ungrouped=YES;
    row->minimum=round(168*scale);
    row->height=round(140*scale);
    row->gap=LMSpace4;
}
- (void)gesturePair:(NSString *)label inputs:(NSDictionary *)inputs
              first:(InputVisualKind)a key:(NSString *)keyA title:(NSString *)titleA detail:(NSString *)detailA
             second:(InputVisualKind)b key:(NSString *)keyB title:(NSString *)titleB detail:(NSString *)detailB {
    InputVisualCard *left=[self gesture:a inputs:inputs key:keyA title:titleA detail:detailA];
    InputVisualCard *right=[self gesture:b inputs:inputs key:keyB title:titleB detail:detailB];
    [self visualRow:label first:left second:right];
}
- (void)visualChoice:(NSString *)label key:(NSString *)key selected:(int)sel touchpad:(BOOL)isPad
               kind0:(InputVisualKind)k0 title0:(NSString *)t0 caption0:(NSString *)c0
               kind1:(InputVisualKind)k1 title1:(NSString *)t1 caption1:(NSString *)c1 {
    NSString *key0=[key stringByAppendingString:@".0"];
    NSString *key1=[key stringByAppendingString:@".1"];
    InputVisualCard *card0=[controls objectForKey:key0];
    if (![card0 isKindOfClass:[InputVisualCard class]])
        card0=[[[InputVisualCard alloc] initWithFrame:NSZeroRect] autorelease];
    InputVisualCard *card1=[controls objectForKey:key1];
    if (![card1 isKindOfClass:[InputVisualCard class]])
        card1=[[[InputVisualCard alloc] initWithFrame:NSZeroRect] autorelease];
    int active=(sel==1) ? 1 : 0;
    [card0 configureKind:k0 title:t0 caption:c0 key:key value:0 selected:(active==0) touchpad:isPad scale:scale];
    [card1 configureKind:k1 title:t1 caption:c1 key:key value:1 selected:(active==1) touchpad:isPad scale:scale];
    [card0 setTarget:self]; [card0 setAction:@selector(action:)];
    [card1 setTarget:self]; [card1 setAction:@selector(action:)];
    card0->peerCard=card1;
    card1->peerCard=card0;
    [nextControls setObject:card0 forKey:key0];
    [nextControls setObject:card1 forKey:key1];
    InputVisualCard *focusCard=(active==1) ? card1 : card0;
    [nextControls setObject:focusCard forKey:key];
    [order addObject:focusCard];
    [self visualRow:label first:card0 second:card1];
}
- (NSTextField *)input:(NSString *)value key:(NSString *)key {
    BOOL existing=[controls objectForKey:key]!=nil;
    LMLabeledField *t=[self control:[LMLabeledField class] key:key];
    if (!existing || (![t currentEditor] && ![t tag])) [t setStringValue:value];
    [t setDelegate:self]; return t;
}
- (void)slider:(NSString *)name key:(NSString *)key min:(int)min max:(int)max value:(int)value {
    LiveSlider *s=[self control:[LiveSlider class] key:key];
    // The screen, the keys and the sound follow the drag. The rest is applied where it ends.
    [s setWritesOnRelease:!([key isEqual:@"brightness"] || [key isEqual:@"kbdBrightness"] || [key hasSuffix:@".volume"])];
    [s setMinValue:min]; [s setMaxValue:max]; [s showLevel:value]; value=[s intValue];
    NSString *unit=(max==100 || max==150 || [key isEqual:@"input.summonHeight"]) ? @"%" :
        max==60 ? @"/s" : max==1200 ? @"ms" : @"pt";
    NSString *title=[NSString stringWithFormat:@"%@ (%@)",name,unit];
    [s setToolTip:[NSString stringWithFormat:@"%@, %d, %d to %d",title,value,min,max]];
    NSTextField *exact=[self input:[NSString stringWithFormat:@"%d",value] key:[@"exact." stringByAppendingString:key]];
    [exact setToolTip:[s toolTip]];
    [form addRow:title controls:[NSArray arrayWithObjects:s,exact,nil]]->gap=LMSpace4;
}
- (NSString *)ruleSourceKey {
    if (!number(state,@"batteryPresent")) return @"ac";
    if (ruleSource<0) return text(field(state,@"power"),@"source");
    return ruleSource ? @"ac" : @"battery";
}
- (void)powerRulesFor:(NSDictionary *)power live:(BOOL)live {
    BOOL laptop=number(state,@"batteryPresent");
    [self heading:@"When you step away"];
    NSString *source=[self ruleSourceKey];
    if (laptop) {
        BOOL onBattery=[text(power,@"source") isEqual:@"battery"];
        [self choice:@"Settings for" key:@"ruleSource" items:[NSArray arrayWithObjects:
            onBattery ? @"On battery (now)" : @"On battery",
            onBattery ? @"Plugged in" : @"Plugged in (now)",nil] index:[source isEqual:@"battery"] ? 0 : 1];
    }
    NSDictionary *rule=field(field(power,@"sources"),source);
    NSArray *modes=field(state,@"powerProfiles");
    if (laptop && [modes count]>=2)
        [[self choice:@"Start in power mode" key:@"ruleProfile" items:modes index:number(rule,@"ruleProfile")] setEnabled:live];
    [[self choice:@"Turn display off after" key:@"displayOff" items:field(power,@"displayOffChoices")
        index:number(rule,@"displayOff")] setEnabled:live];
    [[self choice:@"Lock screen after" key:@"lockDelay" items:field(power,@"lockDelayChoices")
        index:number(rule,@"lockDelay")] setEnabled:live];
    [[self choice:@"Suspend after" key:@"sleepDelay" items:field(power,@"sleepDelayChoices")
        index:number(rule,@"sleepDelay")] setEnabled:live];
    if (laptop && number(power,@"lidPresent"))
        [[self choice:@"When laptop lid closes" key:@"lidAction" items:field(rule,@"lidActions")
            index:number(rule,@"lidAction")] setEnabled:live];
    if (laptop) [self help:@"On battery and plugged in each keep their own choices. Battery Saver can shorten these times."];
}
- (void)powerPage:(BOOL)live {
    NSDictionary *power=field(state,@"power");
    BOOL laptop=number(state,@"batteryPresent");
    if (laptop) {
        [self heading:@"Battery"];
        [self row:@"Status" detail:text(power,@"battery")];
        [[self check:@"Battery Saver"
              detail:@"Makes a charge last longer. Dims the display and turns it off sooner."
                 key:@"batterySaver" on:number(power,@"batterySaver")] setEnabled:live];
        [[self choice:@"Battery Saver turns on" key:@"autoSaverLevel" items:field(power,@"autoSaverLevels")
            index:number(power,@"autoSaverLevel")] setEnabled:live];
        [[self choice:@"At 5% battery" key:@"criticalAction" items:words(@"Suspend|Suspend and keep a copy on disk")
            index:number(power,@"criticalAction")] setEnabled:live];
        if (number(power,@"hibernateSupported"))
            [[self choice:@"Hibernate after"
                   detail:@"Once suspended this long on battery, keeps your work on disk and turns off. May ask for an administrator password."
                      key:@"hibernateAfter" items:field(power,@"hibernateChoices") index:number(power,@"hibernateAfter")]
                setEnabled:live && !number(power,@"hibernatePending")];
        if ([text(power,@"health") length]) [self row:@"Battery health" detail:text(power,@"health")];
        if (number(power,@"chargeLimitSupported")) {
            [[self check:@"Limit charge to 80%"
                  detail:@"Stops charging at 80% to slow battery aging. May ask for an administrator password."
                     key:@"chargeLimit" on:number(power,@"chargeLimited")]
                setEnabled:live && !number(power,@"chargeLimitPending")];
        }
    } else [self row:@"Power source" detail:@"Plugged in"];
    [self deviceBatteryList:live];

    NSArray *modes=field(state,@"powerProfiles");
    // A desktop computer with one power mode and an outside monitor has none of these.
    if (number(power,@"tlpActive") || [modes count]>=2 || field(state,@"brightness") || field(power,@"kbdBrightness"))
        [self heading:@"Brightness and power mode"];
    NSInteger mode=number(state,@"powerProfileIndex");
    if (number(power,@"tlpActive")) [self row:@"Power mode"
        detail:@"TLP, a battery program installed on this computer, sets this for you. Change it in TLP’s own settings."];
    else if ([modes count]>=2) {
        if (live) [self choice:@"Power mode" key:@"powerProfile" items:modes index:(int)mode];
        else [self row:@"Power mode" detail:text(state,@"powerProfileLabel")];
    }
    if (field(state,@"brightness")) {
        if (live) [self slider:@"Brightness" key:@"brightness" min:1 max:100 value:number(state,@"brightness")];
        else [self row:@"Brightness" detail:pct(number(state,@"brightness"))];
    }
    if (field(power,@"kbdBrightness")) {
        if (live) [self slider:@"Keyboard backlight" key:@"kbdBrightness" min:0 max:100 value:number(power,@"kbdBrightness")];
        else [self row:@"Keyboard backlight" detail:pct(number(power,@"kbdBrightness"))];
    }

    NSDictionary *adaptive=field(state,@"adaptiveBrightness");
    if (live && field(adaptive,@"autoKeyboardBrightness"))
        [self check:@"Automatic keyboard backlight" detail:@"Lights the keys in dim rooms."
                 key:@"autoKeyboardBrightness" on:number(adaptive,@"autoKeyboardBrightness")];

    [self powerRulesFor:power live:live];

    // A choice for now ends by itself. The switches below it hold every time, until they are turned off.
    [self heading:@"Stay awake for now"];
    BOOL awake=number(power,@"stayAwake")>0;
    [[self choice:@"Stay awake" detail:@"Just this once. Your usual times come back when it ends." key:@"stayAwake"
        items:words(@"Off|Keep awake|Keep awake and unlocked")
        index:number(power,@"stayAwake")] setEnabled:live];
    if (awake) [[self choice:@"For how long" key:@"stayAwakeDuration" items:field(power,@"stayAwakeDurations")
        index:number(power,@"stayAwakeDuration")] setEnabled:live];
    if ([text(power,@"inhibitors") length]) [self row:@"Keeping this computer awake" detail:text(power,@"inhibitors")];
    [self heading:@"Stay awake automatically"];
    [[self check:@"Keep awake while AI agents work"
          detail:laptop ? @"Every time they work. The screen still locks. Stops at 10% battery."
                        : @"Every time they work. The screen still locks."
             key:@"agentKeepAwake" on:number(power,@"agentKeepAwake")] setEnabled:live];
    [[self check:@"Keep awake for remote sign-ins"
          detail:@"While plugged in and someone is using this computer from another one (SSH)."
             key:@"sshKeepAwake" on:number(power,@"sshKeepAwake")] setEnabled:live];
}
- (void)users {
    NSDictionary *p=field(state,@"profile");
    BOOL enabled=!number(p,@"busy");
    if (![text(p,@"login") length]) {
        if ([p count]) [self buttons:[NSArray arrayWithObject:[self button:@"Reload profile" key:@"user.read"]]];
        else [self help:@"Sign in to the installed desktop to manage your local profile."];
        return;
    }
    BOOL hasPhoto=[text(p,@"photo") length]>0;
    [userHero configure:p scale:scale rtl:rtl];
    userHeroRow=[form addRow:nil controls:[NSArray arrayWithObject:userHero]];
    userHeroRow->ungrouped=YES;
    userHeroRow->gap=LMSpace3;

    NSButton *choose=[self button:@"Choose Picture…" key:@"user.photo"], *remove=[self button:@"Remove Picture" key:@"user.remove"];
    [choose setEnabled:enabled]; [remove setEnabled:enabled && number(p,@"removable")];
    NSMutableArray *pictures=[NSMutableArray arrayWithObject:choose];
    // Left out, not shown disabled, on a computer with no camera.
    if ([cameraPath(state) length]) {
        NSButton *take=[self button:@"Take a Photo…" key:@"user.camera"];
        [take setEnabled:enabled]; [pictures addObject:take];
    }
    [pictures addObject:remove];
    [self buttons:pictures];

    if ([bundledProfileAvatars() count]) {
        [self heading:@"Profile Illustrations"];
        [userGallery configureOwner:self enabled:enabled hasPhoto:hasPhoto scale:scale];
        [nextControls setObject:userGallery forKey:@"user.gallery"];
        [order addObject:userGallery];
        userGalleryRow=[form addRow:nil controls:[NSArray arrayWithObject:userGallery]];
        userGalleryRow->ungrouped=YES;
        userGalleryRow->gap=LMSpace4;
    }

    [self heading:@"Account Details"];
    for (NSString *k in words(@"name|email")) {
        LMLabeledField *t=(LMLabeledField *)[self input:text(p,k) key:k];
        [t setLeadingIcon:[k isEqual:@"name"] ? LMIconPerson : LMIconMail];
        [t setEnabled:enabled || [t currentEditor]!=nil];
        if ([k isEqual:@"name"]) profileName=t; else profileEmail=t;
        NSString *name=[k isEqual:@"name"] ? @"Full name" : @"Email";
        LMPreferenceRow *r=[form addRow:name controls:[NSArray arrayWithObject:t]];
        r->gap=LMSpace4;
    }
    NSButton *b=[self control:[SettingsObjectButton class] key:@"user.password"];
    [b setTitle:@"Change…"]; [b setToolTip:@"Change password"];
    [b setEnabled:enabled];
    LMPreferenceRow *pwRow=[form addRow:@"Password" controls:[NSArray arrayWithObject:b]];
    [pwRow setDetail:@"For signing in and unlocking the screen"];
    pwRow->hugControls=YES;
    pwRow->gap=LMSpace4;
}
- (void)changePassword {
    if (decision || sheet || pairingSheet) return;
    passwordChange=[[PasswordChange changeIn:[self window] owner:self
        withoutPassword:number(field(state,@"profile"),@"passwordless") scale:scale touch:[self byTouch] rightToLeft:rtl] retain];
    if (passwordChange) decision=[[NSArray alloc] initWithObjects:@"user.password",nil];
}
- (void)passwordChange:(PasswordChange *)change ended:(NSString *)words error:(BOOL)error {
    [passwordChange autorelease]; passwordChange=nil;
    [decision release]; decision=nil;
    if (words) [self answer:words error:error];
}
- (void)dictationTab {
    NSDictionary *dict=field(state,@"dictation");
    BOOL enabled=number(dict,@"enabled");
    BOOL clean=dict ? ([dict objectForKey:@"cleanSpeech"] ? number(dict,@"cleanSpeech") : YES) : YES;
    [self check:@"Voice Dictation"
         detail:@"Audio stays on this computer while listening and is deleted as soon as you finish, cancel or lock the screen."
            key:@"dictation.enabled" on:enabled];
    [self check:@"Clean up filler words and corrections"
         detail:@"Leaves out “um” and “uh”, follows “scratch that” and writes spoken punctuation as signs."
            key:@"dictation.cleanSpeech" on:clean];
    NSString *shortcut=field(dict,@"shortcut") ?: @"Alt+D / Super+D";
    [self row:@"Shortcut" detail:[shortcut length] ? shortcut : @"Off"];

    [self heading:@"Speech Recognition"];
    NSString *engineLabel=text(dict,@"engineLabel");
    [self row:@"Status" detail:[engineLabel length] && ![engineLabel isEqual:@"Model required"] ? engineLabel : @"Needs a speech model. Choose one and download it once."];
    NSArray *modelNames=[field(dict,@"modelNames") count] ? field(dict,@"modelNames") : words(@"Small English (Fast · 252 MB)|Large v3 Turbo (Accurate · 547 MB)|Medium English (Detailed · 785 MB)");
    int modelIdx=number(dict,@"modelIndex");
    if (modelIdx<0 || modelIdx>=(int)[modelNames count]) modelIdx=0;
    [self choice:@"Speech model" key:@"dictation.model" items:modelNames index:modelIdx];
    BOOL downloading=number(dict,@"downloading");
    BOOL ready=number(dict,@"modelReady");
    BOOL selectedReady=[dict objectForKey:@"selectedModelReady"] ? number(dict,@"selectedModelReady") : ready;
    BOOL canPrepare=number(dict,@"canPrepare");
    if (downloading) {
        [self buttons:[NSArray arrayWithObject:[self button:@"Cancel Model Download" key:@"dictation.cancelPrepare"]]];
    } else {
        NSButton *prep=[self button:@"Download Speech Model…" key:@"dictation.prepare"];
        [prep setEnabled:!selectedReady && canPrepare];
        [prep setToolTip:selectedReady ? @"This speech model is already on this computer" : (canPrepare ? @"Download what this computer needs to understand speech. Nothing you say leaves it." : @"Available only in online personal sessions")];
        [self buttons:[NSArray arrayWithObject:prep]];
    }
    NSString *modelStatus=text(dict,@"modelStatus");
    NSString *dictErr=text(dict,@"error");
    if ([modelStatus length] && ![modelStatus isEqualToString:dictErr]) [self help:modelStatus];
    else if (!ready && !canPrepare && ![dictErr length]) [self help:@"Offline and preview sessions cannot download speech models."];
}
// When the keyboard comes by itself: the same row on Keyboard and on Touchscreen.
- (void)oskActivation:(NSDictionary *)osk {
    NSArray *actNames=field(osk,@"activationNames");
    if ([actNames count])
        [self choice:@"Show on-screen keyboard"
              detail:@"Automatically means at a text field, while the keyboard is folded away or there is none."
                 key:@"osk.activation" items:actNames index:number(osk,@"activation")];
}
- (void)oskSection {
    NSDictionary *osk=field(state,@"osk");
    if (![osk count]) return;
    [self heading:@"On-Screen Keyboard"];
    [self oskActivation:osk];
    [self check:@"Show keyboard button in top panel" detail:@"With a touchscreen, the button is always there."
            key:@"osk.panelButton" on:number(osk,@"panelButton")];
    [self check:@"Glide typing (swipe across letters)" key:@"osk.swipe" on:number(osk,@"swipe")];
    [self check:@"Word suggestions and auto-correction" key:@"osk.predictions" on:number(osk,@"predictions")];
    [self check:@"Adapt keyboard to input field" key:@"osk.adaptLayout" on:number(osk,@"adaptLayout")];
    [self check:@"Capitalize sentences automatically" key:@"osk.autoCaps" on:number(osk,@"autoCaps")];
    [self check:@"Double-space inserts a period" key:@"osk.doubleSpace" on:number(osk,@"doubleSpace")];
    NSArray *modNames=field(osk,@"modifierRowNames");
    if ([modNames count])
        [self choice:@"Extra keys" detail:@"A row with Super, Ctrl, Alt, Esc and arrows." key:@"osk.modifierRow"
               items:modNames index:number(osk,@"modifierRow")];
    NSString *toggleTitle=number(osk,@"visible") ? @"Hide On-Screen Keyboard" : @"Show On-Screen Keyboard";
    [self buttons:[NSArray arrayWithObjects:
        [self button:toggleTitle key:@"osk.toggle"],
        [self button:@"Clear Learned Words" key:@"osk.clearWords"],nil]];
}
- (void)touchscreenTab {
    NSDictionary *d=field(state,@"inputs");
    NSDictionary *ar=field(state,@"autorotate");
    NSDictionary *osk=field(state,@"osk");
    [self heading:@"Touchscreen"];
    [self check:@"Touchscreen" key:@"input.touch.enabled" on:number(d,@"touch.enabled")];
    NSArray *outNames=field(d,@"touch.outputNames");
    if ([outNames count])
        [self choice:@"Touch display" key:@"input.touch.output" items:outNames index:number(d,@"touch.outputIndex")];
    [self check:@"Press and hold for secondary click"
         detail:@"Hold an item and lift to open its menu. Hold and move to drag it. Swipe to scroll."
            key:@"input.touch.longPress" on:number(d,@"touch.longPress")];
    if ([osk count])
        [self check:@"Go Back from either screen edge"
             detail:@"In tablet mode, swipe inward from the left to go Back. By default, the right edge goes Forward."
                key:@"osk.backBoth" on:number(osk,@"backBoth")];
    if ([ar count] && (number(ar,@"available") || number(ar,@"enabled"))) {
        NSSwitch *rot=[self check:@"Automatic screen rotation"
                           detail:@"The picture stays upright as you turn the device."
                              key:@"autorotate.enabled" on:number(ar,@"enabled")];
        [rot setEnabled:number(ar,@"available")];
    }
    if ([osk count]) {
        [self heading:@"On-Screen Keyboard"];
        [self oskActivation:osk];
        NSString *toggleTitle=number(osk,@"visible") ? @"Hide On-Screen Keyboard" : @"Show On-Screen Keyboard";
        [self buttons:[NSArray arrayWithObject:[self button:toggleTitle key:@"osk.toggle"]]];
    }
}
- (void)addInputBatteryCard:(NSDictionary *)dev figureWidth:(CGFloat)wide key:(NSString *)rowKey {
    InputBatteryCard *card=[controls objectForKey:rowKey];
    if (![card isKindOfClass:[InputBatteryCard class]])
        card=[[[InputBatteryCard alloc] initWithFrame:NSZeroRect] autorelease];
    [nextControls setObject:card forKey:rowKey];
    [card configure:dev figureWidth:wide scale:scale rtl:rtl];
    LMPreferenceRow *row=[form addRow:nil controls:[NSArray arrayWithObject:card]];
    row->ungrouped=YES;
    row->gap=LMSpace3;
    [cardRows addObject:row];
}
- (NSArray *)batteriesForCategory:(NSString *)cat {
    return field(field(field(state,@"peripheralBatteries"),@"byCategory"),cat);
}
- (void)deviceBatterySectionForCategory:(NSString *)cat {
    NSArray *devs=[self batteriesForCategory:cat];
    if (![devs count]) return;
    [self heading:@"Battery"];
    CGFloat wide=batteryFigureWidth(devs,scale);
    for (NSDictionary *dev in devs)
        [self addInputBatteryCard:dev figureWidth:wide key:[NSString stringWithFormat:@"bat.%@.%@",cat,text(dev,@"id")]];
}
// Power's list of every device that reports a battery, the lowest first as the shell orders them.
- (void)deviceBatteryList:(BOOL)live {
    NSArray *devs=field(field(state,@"peripheralBatteries"),@"devices");
    if (![devs count]) return;
    [self heading:@"Device Batteries"];
    CGFloat wide=batteryFigureWidth(devs,scale);
    for (NSDictionary *dev in devs) {
        NSString *rowKey=[@"battery.open." stringByAppendingString:text(dev,@"id")];
        DeviceBatteryLink *link=[self control:[DeviceBatteryLink class] key:rowKey];
        [link configure:dev figureWidth:wide scale:scale];
        LMPreferenceRow *row=[form addRow:nil controls:[NSArray arrayWithObject:link]];
        row->ungrouped=YES;
        row->gap=LMSpace2;
        [cardRows addObject:row];
    }
    id notices=field(field(state,@"power"),@"deviceBatteryNotices");
    [[self check:@"Tell me when a device runs low" key:@"deviceBatteryNotices" on:notices ? [notices boolValue] : YES]
        setEnabled:live];
}
- (void)openDeviceSettings:(NSString *)opens {
    NSUInteger at=[words(@"keyboard|mouse|touchpad|stylus") indexOfObject:opens];
    [self rememberLocation];
    [[self window] makeFirstResponder:nil];
    [search setStringValue:@""];
    filtering=browsing=NO;
    page=at==NSNotFound ? 15 : 10;
    if (page==10) { const int tabs[]={0,1,2,6}; tab=tabs[at]; }
    detail=YES;
    [self filterForSearchChange:NO];
    [self revealSelection];
    for (NSView *control in order) if ([control acceptsFirstResponder]) { [self focusControl:control]; break; }
}
- (void)stylusTab {
    NSDictionary *d=field(state,@"inputs");
    NSDictionary *periph=field(state,@"peripheralBatteries");
    NSDictionary *stylusBat=field(periph,@"stylus");

    if ([[self batteriesForCategory:@"stylus"] count]) [self deviceBatterySectionForCategory:@"stylus"];
    else if (number(d,@"stylus.present") || number(stylusBat,@"present")) {
        // A digitizer that has reported nothing yet says what to do, in the shell's words.
        [self heading:@"Battery"];
        NSString *said=text(stylusBat,@"status");
        [self row:[text(d,@"stylus.deviceName") length] ? text(d,@"stylus.deviceName") : @"Stylus"
           detail:[said length] ? said : @"Pen digitizer ready"];
    }

    [self heading:@"Pen & Display"];
    NSArray *outNames=[field(d,@"stylus.outputNames") count] ? field(d,@"stylus.outputNames")
        : words(@"Automatic (Built-in display)|All displays");
    [self choice:@"Pen display"
          detail:@"Matches your pen to the built-in screen by default, or spans all monitors for an external drawing tablet."
             key:@"input.stylus.output" items:outNames index:number(d,@"stylus.outputIndex")];
    NSArray *pressureNames=[field(d,@"stylus.pressureNames") count] ? field(d,@"stylus.pressureNames")
        : words(@"Soft (Light touch)|Normal|Firm (Controlled)");
    int pIdx=[d objectForKey:@"stylus.pressure"] ? number(d,@"stylus.pressure") : 1;
    [self choice:@"Tip feel"
          detail:@"Adjusts how firmly you press to reach full ink weight."
             key:@"input.stylus.pressure" items:pressureNames index:MAX(0,MIN((int)[pressureNames count]-1,pIdx))];
    BOOL palm=[d objectForKey:@"stylus.palmRejection"] ? number(d,@"stylus.palmRejection") : YES;
    [self check:@"Ignore touch while using pen"
         detail:@"Lets you rest your hand on the screen without stray taps or scrolling while the pen is near."
            key:@"input.stylus.palmRejection" on:palm];

    NSArray *b1Names=[field(d,@"stylus.button1Names") count] ? field(d,@"stylus.button1Names")
        : words(@"Secondary click (Select in Notes)|Erase (Middle click elsewhere)|Middle click|Disabled");
    NSArray *b2Names=[field(d,@"stylus.button2Names") count] ? field(d,@"stylus.button2Names")
        : words(@"Erase (Middle click elsewhere)|Secondary click (Select in Notes)|Middle click|Disabled");
    int b1=MAX(0,MIN((int)[b1Names count]-1,number(d,@"stylus.button1")));
    int b2=MAX(0,MIN((int)[b2Names count]-1,number(d,@"stylus.button2")));

    // Between the tip's settings and the buttons', so each is in sight of the paper it is tried on.
    [self heading:@"Try Your Pen"];
    PenTrialView *trial=[controls objectForKey:@"stylus.trial"];
    if (![trial isKindOfClass:[PenTrialView class]]) trial=[[[PenTrialView alloc] initWithFrame:NSZeroRect] autorelease];
    [nextControls setObject:trial forKey:@"stylus.trial"];
    [trial configureLower:[b1Names objectAtIndex:b1] upper:[b2Names objectAtIndex:b2] scale:scale rtl:rtl];
    LMPreferenceRow *trialRow=[form addRow:nil controls:[NSArray arrayWithObject:trial]];
    trialRow->ungrouped=YES;
    trialRow->gap=LMSpace3;
    [cardRows addObject:trialRow];

    [self heading:@"Barrel Buttons"];
    [self choice:@"Lower button"
          detail:@"The side button closest to the pen tip."
             key:@"input.stylus.button1" items:b1Names index:b1];
    [self choice:@"Upper button"
          detail:@"The second side button, on pens that have two."
             key:@"input.stylus.button2" items:b2Names index:b2];

    [self heading:@"Pen Tools"];
    [self buttons:[NSArray arrayWithObjects:
        [self button:@"Open Notes" key:@"stylus.openNotes"],
        [self button:@"Capture Screen" key:@"stylus.captureRegion"],nil]];
}
#include "NativeShortcuts.inc"
- (void)inputDevices {
    NSDictionary *d=field(state,@"inputs");
    BOOL hasInputs=[field(d,@"layoutNames") count]>0;
    if (!hasInputs) {
        [self dictationTab];
        return;
    }
    if (tab==7 && field(d,@"shortcutCommands")) { [self shortcutPage]; return; }
    if (tab<0 || tab>6) tab=0;
    BOOL stylusShown=number(d,@"stylus.shown") || number(field(field(state,@"peripheralBatteries"),@"stylus"),@"present");
    BOOL stylusPresent=number(d,@"stylus.present") || number(field(field(state,@"peripheralBatteries"),@"stylus"),@"present");
    // A touchpad, stick, touchscreen or stylus this computer never had has no tab, unless search or a command asked for it.
    [deviceTabs setSegment:2 hidden:tab!=2 && field(d,@"pad.shown") && !number(d,@"pad.shown")
        && ![[self batteriesForCategory:@"touchpad"] count]];
    [deviceTabs setSegment:3 hidden:tab!=3 && field(d,@"stick.shown") && !number(d,@"stick.shown")];
    [deviceTabs setSegment:5 hidden:tab!=5 && !number(d,@"touch.shown")];
    [deviceTabs setSegment:6 hidden:tab!=6 && !stylusShown];
    [deviceTabs configureForWidth:560 scale:scale selected:tab];
    [nextControls setObject:deviceTabs forKey:@"tab"];
    if ([deviceTabs selectedButton]) [order addObject:[deviceTabs selectedButton]];
    deviceTabsRow=[form addRow:nil controls:[NSArray arrayWithObject:deviceTabs]];
    deviceTabsRow->ungrouped=YES;
    deviceTabsRow->gap=LMSpace4;

    NSArray *tabTitles=words(@"Keyboard|Mouse|Touchpad|Pointing Stick|Dictation|Touchscreen|Stylus");
    if (compact || NSWidth([self bounds])<440)
        [self heading:[tabTitles objectAtIndex:tab]];
    if (tab==2 && field(d,@"pad.present") && !number(d,@"pad.present"))
        [self help:@"No touchpad is connected. These settings apply when you connect one."];
    if (tab==3 && field(d,@"stick.present") && !number(d,@"stick.present"))
        [self help:@"No pointing stick is connected. These settings apply when you connect one."];
    if (tab==5 && !number(d,@"touch.present"))
        [self help:@"No touchscreen is connected. These settings apply when you connect one."];
    if (tab==6 && !stylusPresent)
        [self help:@"No stylus or pen digitizer is connected. These settings apply when you connect one."];

    if (tab==4) {
        [self dictationTab];
        return;
    }
    if (tab==5) {
        [self touchscreenTab];
        return;
    }
    if (tab==6) {
        [self stylusTab];
        return;
    }
    if (!tab) {
        [self deviceBatterySectionForCategory:@"keyboard"];
        [self heading:@"Layouts"];
        [self choice:@"Primary layout" key:@"input.layout" items:field(d,@"layoutNames") index:number(d,@"layout")];
        [self choice:@"Second layout" key:@"input.second" items:field(d,@"secondNames") index:number(d,@"second")];
        [self choice:@"Compose key" detail:@"Hold or press to type accents and symbols"
                 key:@"input.compose" items:field(d,@"composeNames") index:number(d,@"compose")];
        [self row:@"Switch layouts" detail:@"Super + Space after signing in again"];

        [self heading:@"Typing & Key Repeat"];
        [self slider:@"Repeat rate" key:@"input.repeatRate" min:1 max:60 value:number(d,@"repeatRate")];
        [self slider:@"Repeat delay" key:@"input.repeatDelay" min:200 max:1200 value:number(d,@"repeatDelay")];
        NSTextField *testField=[self input:@"" key:@"typing"];
        [(LMLabeledField *)testField setLeadingIcon:LMIconKeyboard];
        [[testField cell] setPlaceholderString:@"Hold a key to test repeat speed…"];
        [form addRow:@"Try typing here" controls:[NSArray arrayWithObject:testField]];

        [self heading:@"Keyboard Shortcuts"];
        NSDictionary *map=[self shortcutMap];
        NSString *menu=map ? [[map objectForKey:@"menu"] firstObject] : @"Super+M";
        NSString *actions=map ? [[map objectForKey:@"actions"] firstObject] : @"Super+/";
        NSMutableString *hint=[NSMutableString string];
        if (menu) [hint appendFormat:@"Press %@ to focus the menu bar. Tab moves to the status controls. ",menu];
        if (actions) [hint appendFormat:@"Press %@ to search for a command in Actions.",actions];
        if (![hint length]) [hint appendString:@"Menu bar and Actions shortcuts are off."];
        [nextControls setObject:[self row:nil detail:hint] forKey:@"input.menus"];
        if (map) [self buttons:[NSArray arrayWithObject:[self button:@"Keyboard Shortcuts…" key:@"input.shortcuts"]]];
        if (field(d,@"summonHeight")) {
            [self heading:@"Drop-Down Console"];
            [self slider:@"Lumen height" key:@"input.summonHeight" min:30 max:90 value:number(d,@"summonHeight")];
        }
        [self oskSection];
        return;
    }
    NSString *prefix=[words(@"|mouse.|pad.|stick.") objectAtIndex:tab];
    NSString *speed=[prefix stringByAppendingString:@"speed"];
    NSString *accel=[prefix stringByAppendingString:@"accelProfile"];

    if (tab==3) {
        [stickHero configureScale:scale rtl:rtl];
        stickHeroRow=[form addRow:nil controls:[NSArray arrayWithObject:stickHero]];
        stickHeroRow->ungrouped=YES;
        stickHeroRow->gap=LMSpace4;
        [self slider:@"Pointer speed" key:[@"input." stringByAppendingString:speed] min:0 max:100 value:number(d,speed)];
        [self check:@"Pointer acceleration"
             detail:@"Move further when pushing the stick quickly, and stay precise for small adjustments."
                key:[@"input." stringByAppendingString:accel] on:number(d,accel)];
        return;
    }

    if (tab==1) [self deviceBatterySectionForCategory:@"mouse"];
    else if (tab==2) [self deviceBatterySectionForCategory:@"touchpad"];
    [self slider:@"Pointer speed" key:[@"input." stringByAppendingString:speed] min:0 max:100 value:number(d,speed)];
    if (tab==1) {
        [self check:@"Pointer acceleration"
             detail:@"The pointer goes farther when you move the mouse quickly."
                key:[@"input." stringByAppendingString:accel] on:number(d,accel)];
    } else if (tab==2) {
        [self check:@"Tap to click" detail:@"Lightly tap the touchpad with one finger to click"
                key:@"input.pad.tap" on:number(d,@"pad.tap")];
        [self check:@"Ignore touchpad while typing" detail:@"Your palm cannot move the pointer as you type."
                key:@"input.pad.disableWhileTyping" on:number(d,@"pad.disableWhileTyping")];
        [self check:@"Ignore touchpad when a mouse is connected"
                key:@"input.pad.sendEventsMode" on:number(d,@"pad.sendEventsMode")];
    }

    NSString *left=[prefix stringByAppendingString:@"leftHanded"];
    NSString *scroll=[prefix stringByAppendingString:@"naturalScroll"];
    BOOL isPad=(tab==2);
    if (isPad) {
        [self visualChoice:@"Secondary click" key:@"input.pad.clickMethod"
                  selected:number(d,@"pad.clickMethod") touchpad:YES
                     kind0:InputVisualClickTwoFinger title0:@"Two-finger push" caption0:@"Press anywhere with two fingers"
                     kind1:InputVisualClickCorner title1:@"Corner push" caption1:@"Press the bottom-right corner"];
        [self visualChoice:@"Scrolling" key:@"input.pad.scrollMethod"
                  selected:number(d,@"pad.scrollMethod") touchpad:YES
                     kind0:InputVisualScrollTwoFinger title0:@"Two fingers" caption0:@"Glide two fingers anywhere"
                     kind1:InputVisualScrollEdge title1:@"Along the edge" caption1:@"Slide along the right edge"];
    }
    [self visualChoice:@"Scroll direction" key:[@"input." stringByAppendingString:scroll]
              selected:number(d,scroll) touchpad:isPad
                 kind0:InputVisualScrollTraditional title0:@"Traditional" caption0:@"Content moves like a scrollbar"
                 kind1:InputVisualScrollNatural title1:@"Natural" caption1:@"Content follows your fingers"];
    [self visualChoice:@"Primary button" key:[@"input." stringByAppendingString:left]
              selected:number(d,left) touchpad:isPad
                 kind0:isPad ? InputVisualPadLeft : InputVisualMouseLeft title0:@"Left" caption0:@"Standard primary click"
                 kind1:isPad ? InputVisualPadRight : InputVisualMouseRight title1:@"Right" caption1:@"Swapped for left-handed use"];
    if (isPad) {
        [self heading:@"Gestures"];
        [self help:@"Swipe up to see your windows in Overview, then up again for All Apps. Swipe down to go back."];
        [self gesturePair:@"Three fingers" inputs:d
            first:InputVisualSwipeUp key:@"pad.swipeUp" title:@"Swipe up" detail:@"Window Overview"
            second:InputVisualSwipeDown key:@"pad.swipeDown" title:@"Swipe down" detail:@"Show Desktop"];
        [self gesturePair:@"Thumb + 3 fingers" inputs:d
            first:InputVisualSpread key:@"pad.spreadDesktop" title:@"Spread apart" detail:@"Show Desktop"
            second:InputVisualPinch key:@"pad.pinchApps" title:@"Pinch together" detail:@"Windows or All Apps"];
        [self help:@"Start with your thumb and three fingers together near the center of the touchpad. Spread to show the desktop. Pinch to restore your windows. With windows visible, pinch to open All Apps."];
        [self gesturePair:@"Swipe sideways" inputs:d
            first:InputVisualWorkspaces key:@"pad.workspaces" title:@"Four fingers" detail:@"Switch workspaces"
            second:InputVisualHistory key:@"pad.navigation" title:@"Two fingers" detail:@"Go Back and Forward"];
    }
}
// The networks in reach, each with what a person can do about it. Only its signal and its state are told apart.
// A button beside others that say the same: a screen reader and the tooltip hear what it is about.
- (NSButton *)button:(NSString *)name about:(NSString *)whole key:(NSString *)key {
    NSButton *b=[self control:[SettingsObjectButton class] key:key];
    [b setTitle:name]; [b setToolTip:whole]; return b;
}
- (void)wifiRow:(NSDictionary *)network ready:(BOOL)ready {
    NSString *name=text(network,@"name"), *kind=text(network,@"state"), *networkID=text(network,@"id");
    NSString *strength=[words(@"Very weak signal|Weak signal|Fair signal|Good signal|Strong signal")
        objectAtIndex:MAX(0,MIN(4,number(network,@"bars")))];
    BOOL connected=[kind isEqual:@"connected"], known=connected || [kind isEqual:@"saved"], open=[kind isEqual:@"open"];
    BOOL other=!known && !open && ![kind isEqual:@"password"], editor=number(state,@"editor");
    NSString *about=connected ? @"Connected" : known ? @"Saved" : open ? @"No password. Others nearby may see what you do" :
        other ? (editor ? @"Needs a work or school sign-in" : @"Needs a work or school sign-in. To join, install Advanced Network Configuration from Store") : nil;
    NSMutableArray *buttons=[NSMutableArray array];
    if (known && [networkID length]) {
        NSButton *forget=[self button:@"Forget…" about:[NSString stringWithFormat:@"Forget %@",name]
            key:[@"wifi.forget." stringByAppendingString:networkID]];
        [forget setEnabled:ready];
        [buttons addObject:forget];
    }
    if (!connected) {
        NSString *verb=other && !editor ? @"wifi.other" : other ? @"editor" : known ? [@"wifi.connect." stringByAppendingString:networkID] :
            [@"wifi.join." stringByAppendingString:networkID];
        NSButton *join=[self button:other && editor ? @"Set Up…" : known ? @"Connect" : open ? @"Join" : @"Join…"
            about:[NSString stringWithFormat:@"%@ %@",known ? @"Connect to" : other && editor ? @"Set up" : @"Join",name] key:verb];
        [join setEnabled:ready && (!other || editor)];
        [buttons addObject:join];
    }
    LMPreferenceRow *row=[form addRow:name controls:buttons];
    [row setDetail:!about ? strength : other && !editor ? about : [NSString stringWithFormat:@"%@ · %@",about,strength]];
    row->hugControls=YES; row->gap=LMSpace4;
    if (![joining isEqual:networkID] || ![kind isEqual:@"password"]) return;
    password=[self control:[NSSecureTextField class] key:@"password"];
    [password setToolTip:[NSString stringWithFormat:@"Password for %@",name]];
    NSButton *go=[self button:@"Join" key:@"join"], *cancel=[self button:@"Cancel" key:@"wifi.cancel"];
    [go setEnabled:ready];
    [form addRow:[password toolTip] controls:[NSArray arrayWithObjects:password,cancel,go,nil]]->gap=LMSpace4;
}
- (void)network {
    NSString *internet=text(state,@"internet");
    NSString *through=[text(state,@"connection") length] ? text(state,@"connection") : text(state,@"device");
    NSString *summary=[internet isEqual:@"Portal"] ? @"Sign-in required" : [internet isEqual:@"Full"] ? @"Connected" :
        [internet isEqual:@"None"] || ![through length] ? @"Not connected" :
        [internet isEqual:@"Limited"] ? @"Connected to the network, but the internet can’t be reached" : internet;
    [self row:@"Internet" detail:[through length] ? [NSString stringWithFormat:@"%@ · %@",summary,through] : summary];
    NSButton *firewall=[self button:@"Open Firewall" key:@"firewall.link"];
    LMPreferenceRow *protection=[form addRow:@"Firewall" controls:[NSArray arrayWithObject:firewall]];
    protection->hugControls=YES; protection->gap=LMSpace4;
    if (!number(state,@"manager")) {
        [self help:number(state,@"seat") ? @"Networks can’t be set up here right now. Restart the computer and try again." : @"Use the host computer to manage connections."];
        [self connectionDetails];
        return;
    }
    BOOL busy=number(state,@"networkBusy"), ready=number(state,@"canScan") && !busy;
    if (field(state,@"wireless")) {
        NSString *wifiSub=!number(state,@"wifiHardware") ? @"Wi-Fi is blocked. Check the hardware switch or airplane mode." :
            (!number(state,@"wifiAllowed") ? @"Your account isn’t allowed to turn Wi-Fi on or off. Ask an administrator of this computer." :
            (!number(state,@"wireless") ? @"Turn on Wi-Fi to see the networks around you." : nil));
        NSSwitch *radio=[self check:@"Wi-Fi" detail:wifiSub key:@"wireless" on:number(state,@"wireless")];
        [radio setEnabled:!busy && number(state,@"wifiHardware") && number(state,@"wifiAllowed")];
    } else [self row:@"Wi-Fi" detail:@"This computer has no Wi-Fi adapter"];

    NSMutableArray *actions=[NSMutableArray array];
    if (field(state,@"wireless")) {
        NSButton *scan=[self button:@"Search for networks" key:@"scan"], *profiles=[self button:@"Saved networks" key:@"saved"];
        [scan setEnabled:ready]; [profiles setEnabled:!busy];
        [actions addObject:scan]; [actions addObject:profiles];
    }
    if (number(state,@"editor")) [actions addObject:[self button:@"Manage connections…" key:@"editor"]];
    if ([actions count]) [self buttons:actions];

    NSArray *nearby=field(state,@"networks"), *profiles=field(state,@"saved");
    if ([nearby count] && number(state,@"wireless")) {
        [self heading:@"Networks"];
        for (NSDictionary *network in nearby) [self wifiRow:network ready:ready];
    }
    if ([profiles count]) {
        [self heading:@"Saved networks"];
        for (NSDictionary *profile in profiles) {
            NSString *profileID=text(profile,@"id"), *name=text(profile,@"name");
            NSButton *forget=[self button:@"Forget…" about:[NSString stringWithFormat:@"Forget the saved network %@",name]
                key:[@"wifi.forgetSaved." stringByAppendingString:profileID]];
            [forget setEnabled:!busy];
            LMPreferenceRow *row=[form addRow:name controls:[NSArray arrayWithObject:forget]];
            row->hugControls=YES; row->gap=LMSpace4;
        }
    }
    [self connectionDetails];
}
// For whoever has been asked for them. Everyone else can stop reading above.
- (void)connectionDetails {
    if (![text(state,@"ip") length] && ![text(state,@"gateway") length]) return;
    [self heading:@"Connection details"];
    if ([text(state,@"ip") length]) [self row:@"IP address" detail:text(state,@"ip")];
    if ([text(state,@"gateway") length]) [self row:@"Router address" detail:text(state,@"gateway")];
}
- (void)audio:(NSString *)kind {
    BOOL input=[kind isEqual:@"source"];
    [self heading:input ? @"Microphone" : @"Speakers"];
    NSDictionary *group=field(state,kind), *current=field(group,@"selected");
    NSMutableArray *names=[NSMutableArray array];
    int index=-1;
    for (NSDictionary *device in field(group,@"devices")) {
        if ([field(device,@"id") isEqual:field(current,@"id")]) index=[names count];
        [names addObject:text(device,@"label")];
    }
    NSString *title=input ? @"Input device" : @"Output device";
    if (![names count]) {
        [self row:title detail:input ? @"No microphone available" : @"No output available"];
        return;
    }
    NSPopUpButton *popup=[self choice:title key:[kind stringByAppendingString:@".device"] items:names index:index];
    [popup setAutoenablesItems:NO];
    [(LMChoice *)popup setShowsNotes:YES];
    NSInteger rowIdx=0;
    for (NSDictionary *device in field(group,@"devices")) {
        BOOL avail = ![device objectForKey:@"available"] || number(device,@"available");
        NSMenuItem *item = [popup itemAtIndex:rowIdx++];
        [item setEnabled:avail];
        [item setRepresentedObject:avail ? nil : @"Unplugged"];
    }
    if (!current) { [self row:@"Default device" detail:@"Select a device above"]; return; }
    [self slider:input ? @"Microphone volume" : @"Volume" key:[kind stringByAppendingString:@".volume"]
        min:0 max:input ? 150 : 100 value:number(current,@"volume")];
    [self check:input ? @"Mute microphone" : @"Mute sound" key:[kind stringByAppendingString:@".mute"]
        on:number(current,@"mute")];
    if (!input && number(group,@"can_test")) {
        BOOL testing=number(group,@"testing");
        NSString *stage=text(group,@"test_stage");
        NSString *btnTitle=!testing ? @"Test speakers" :
            ([stage length] ? [NSString stringWithFormat:@"Stop test · %@",stage] : @"Stop test");
        NSButton *testBtn=[self button:btnTitle key:@"sink.test"];
        [testBtn setEnabled:testing || (number(current,@"available") && !number(current,@"mute"))];
        [self buttons:[NSArray arrayWithObject:testBtn]];
    } else if (input && number(group,@"can_test")) {
        BOOL testing=number(group,@"testing");
        BOOL autoLeveling=testing && number(group,@"auto_leveling");
        BOOL canRun=number(current,@"available") && !number(current,@"mute");
        NSString *btnTitle=autoLeveling ? @"Stop · Speak…" : (testing ? @"Stop test" : @"Test microphone");
        NSButton *testBtn=[self button:btnTitle key:@"source.test"];
        [testBtn setEnabled:testing || canRun];
        if (!testing) {
            [sourceMeter reset];
            NSButton *autoBtn=[self button:@"Adjust for me" key:@"source.autoLevel"];
            [autoBtn setToolTip:@"Speak as you normally do, and the microphone is set to suit your voice."];
            [autoBtn setEnabled:canRun];
            [self buttons:[NSArray arrayWithObjects:testBtn,autoBtn,nil]];
        } else {
            LMPreferenceRow *meterRow=[form addRow:nil controls:[NSArray arrayWithObjects:testBtn,sourceMeter,nil]];
            meterRow->ungrouped=YES;
            meterRow->gap=LMSpace4;
        }
    }
}
- (void)webcam {
    [self heading:@"Camera"];
    NSDictionary *group=field(state,@"webcam"), *current=field(group,@"selected");
    NSMutableArray *names=[NSMutableArray array];
    int index=-1;
    for (NSDictionary *device in field(group,@"devices")) {
        if ([field(device,@"id") isEqual:field(current,@"id")]) index=[names count];
        [names addObject:text(device,@"label")];
    }
    if (![names count]) {
        [self row:@"Webcam" detail:@"No webcam detected"];
        return;
    }
    [self choice:@"Webcam" key:@"webcam.device" items:names index:index];
}
- (void)displays {
    NSDictionary *d=field(state,@"screens");
    NSArray *names=field(d,@"names"), *ports=field(d,@"connectors");
    if (![names count]) { [self row:@"Displays" detail:@"No displays available"]; return; }
    BOOL several=[names count]>1, live=!number(d,@"busy"), enabled=number(d,@"enabled");
    BOOL multipleActive=[field(d,@"positions") count]>1;
    if (several) {
        [arrangement configure:d owner:self scale:scale]; [order addObject:arrangement];
        [nextControls setObject:arrangement forKey:@"display.select"];
        arrangementRow=[form addRow:nil controls:[NSArray arrayWithObject:arrangement]];
        arrangementRow->ungrouped=YES;
        arrangementRow->gap=LMSpace3;
        if (multipleActive) {
            LMButtonGroup *moves=[controls objectForKey:@"display.moves"];
            if (!moves) {
                moves=[[[LMButtonGroup alloc] initWithFrame:NSZeroRect] autorelease];
                [moves setGroupLabel:@"Move selected display"];
                for (NSString *side in words(@"left|above|below|right"))
                    [moves addItemWithTitle:[side capitalizedString] icon:-1
                        command:[@"Move selected display " stringByAppendingString:side] target:self action:@selector(action:)];
            }
            [moves setEnabled:live && enabled];
            [moves setFont:LMFont(LMTypeLabelSize*scale,NO)];
            [nextControls setObject:moves forKey:@"display.moves"];
            for (LMBarButton *b in [moves buttons]) {
                [nextControls setObject:b forKey:[@"display.move." stringByAppendingString:[[b title] lowercaseString]]];
                [order addObject:b];
            }
            LMPreferenceRow *move=[form addRow:@"Move selected display" controls:[NSArray arrayWithObject:moves]];
            move->ungrouped=YES; move->minimum=[moves fittingSize].width;
        }
    }
    int index=number(d,@"selected");
    NSString *name=[names objectAtIndex:index];
    LMPreferenceRow *heading=[self heading:several ? [NSString stringWithFormat:@"%d · %@",index+1,name] : name];
    if (index<[ports count] && ![name isEqual:[ports objectAtIndex:index]]) [heading setDetail:[ports objectAtIndex:index]];
    if (several || !enabled) {
        BOOL last=enabled && !multipleActive;
        [[self check:@"Use this display" detail:last ? @"At least one display must stay on." : nil
            key:@"display.enable" on:enabled] setEnabled:live && !last];
    }
    if (enabled) {
        [[self choice:@"Scale" detail:text(d,@"workspace") key:@"display.scale" items:field(d,@"scale_labels")
            index:number(d,@"scale")] setEnabled:live && [field(d,@"scale_labels") count]>1];
        [[self choice:@"Resolution" key:@"display.mode" items:field(d,@"modes")
            index:number(d,@"mode")] setEnabled:live && [field(d,@"modes") count]>1];
        if ([field(d,@"rates") count]>1)
            [[self choice:@"Refresh rate" key:@"display.rate" items:field(d,@"rates") index:number(d,@"rate")] setEnabled:live];
        [[self choice:@"Orientation" key:@"display.transform" items:field(d,@"transforms") index:number(d,@"transform")] setEnabled:live];
    }
    NSDictionary *ar=field(state,@"autorotate");
    if (number(ar,@"available"))
        [self check:@"Automatic screen rotation" detail:@"The picture stays upright as you turn the device."
            key:@"autorotate.enabled" on:number(ar,@"enabled")];
    NSDictionary *adaptive=field(state,@"adaptiveBrightness");
    if (number(state,@"seat") && number(state,@"personal") && field(adaptive,@"autoDisplayBrightness")) {
        if (several) [self heading:@"Built-in display"];
        [self check:@"Automatic brightness" detail:@"Adjusts the built-in display to the light around you."
                 key:@"autoDisplayBrightness" on:number(adaptive,@"autoDisplayBrightness")];
    }
}
- (void)backgrounds {
    NSDictionary *gallery=field(state,@"gallery");
    NSMutableArray *topBtns=[NSMutableArray arrayWithObjects:[self button:@"‹ Appearance" key:@"back"],
        [self button:@"Add Files…" key:@"addFiles"],[self button:@"Add Folder…" key:@"addFolder"],
        [self button:@"Refresh" key:@"gallery.refresh"],nil];
    int index=number(gallery,@"index");
    if (number(gallery,@"removable")) {
        NSButton *remove=[self button:@"Remove source" key:@"gallery.remove"];
        [remove setToolTip:@"Original files stay on disk."];
        [topBtns addObject:remove];
    }
    [self buttons:topBtns];
    if (![gallery count]) { [self help:@"Loading backgrounds…"]; return; }
    [self choice:@"Collection" key:@"gallery.filter" items:field(gallery,@"sources") index:index];
    if (number(gallery,@"total")) {
        LMPreferenceRow *gRow=[form addRow:nil controls:[NSArray arrayWithObject:galleryScroll]];
        gRow->height=MAX(240,NSHeight([self bounds])-320);
        gRow->ungrouped=YES;
        [order addObject:grid];
    } else [self help:@"No backgrounds. Try another collection or add images."];
}
// Online Accounts. The shell owns every credential and service call. This page
// draws the list it publishes and sends small requests back over the private socket.
// The form's fields persist across page rebuilds. Replacing a field while it is
// being edited ends the edit, and GNUstep then stops delivering the socket's
// read notifications to this window.
- (void)mailForm {
    BOOL busy=number(field(state,@"online"),@"busy");
    [self heading:@"Mail account"];
    [self help:@"Enter your email address, both servers and password. Leave ports blank to use the defaults."];
    NSArray *labels=words(@"Email address|User name|Incoming server|Incoming port|Outgoing server|Outgoing port|Password");
    NSArray *hints=words(formProtocol ? @"name@example.com|Same as email address|pop.example.com|995|smtp.example.com|587|Account password" :
        @"name@example.com|Same as email address|imap.example.com|993|smtp.example.com|587|Account password");
    for (int i=0;i<7;i++) {
        if (i==2) [self choice:@"Protocol" key:@"accounts.protocol" items:words(@"IMAP|POP") index:formProtocol];
        NSString *key=[[self formKeys] objectAtIndex:i];
        NSTextField *t=[self control:i==6 ? [NSSecureTextField class] : [LMLabeledField class] key:[@"draft." stringByAppendingString:key]];
        [t setTag:1000+i]; [t setDelegate:self]; [t setEnabled:!busy];
        [t setAction:i==6 ? @selector(submitAccount) : NULL];
        NSString *value=[draft objectForKey:key] ?: @"";
        if (![[t stringValue] isEqual:value]) [t setStringValue:value];
        [[t cell] setPlaceholderString:[hints objectAtIndex:i]];
        LMPreferenceRow *r=[form addRow:[labels objectAtIndex:i] controls:[NSArray arrayWithObject:t]];
        r->minimum=LMLayoutNavigationMin; r->gap=LMSpace4;
    }
    NSButton *cancel=[self button:@"Cancel" key:@"accounts.cancel"], *add=[self button:busy ? @"Adding…" : @"Add Account" key:@"accounts.submit"];
    [cancel setEnabled:!busy]; [add setEnabled:!busy]; [self buttons:[NSArray arrayWithObjects:cancel,add,nil]];
    [self help:@"Only the account service keeps your password."];
}
// With the account menu, above what belongs to the chosen account, so it is in view however long that gets.
- (void)addAccountRow {
    NSDictionary *online=field(state,@"online");
    BOOL busy=number(online,@"busy");
    NSButton *external=[self button:@"Google or DAV…" key:@"accounts.consent"];
    NSButton *mail=[self button:@"Other Mail…" key:@"accounts.mail"];
    [external setEnabled:!number(online,@"consent") && !busy]; [mail setEnabled:!busy];
    [external setToolTip:@"Add a Google, CalDAV or CardDAV account"]; [mail setToolTip:@"Add an IMAP or POP mail account"];
    LMPreferenceRow *row=[form addRow:@"Add an account" controls:[NSArray arrayWithObjects:external,mail,nil]];
    row->hugControls=YES; row->gap=LMSpace4;
}
- (void)onlineAccounts {
    NSDictionary *online=field(state,@"online");
    NSArray *listings=field(online,@"accounts");
    BOOL busy=number(online,@"busy");
    if (adding) { [self mailForm]; return; }
    if (!number(online,@"loaded")) [self help:@"Loading accounts…"];
    else if (![listings count]) [self help:@"No accounts connected."];
    NSArray *services=words(@"mail|calendar|contacts|files"), *names=words(@"Mail|Calendar|Contacts|Drive");
    if ([listings count]) {
        NSMutableArray *namesByAccount=[NSMutableArray array];
        NSInteger index=0;
        for (NSDictionary *entry in listings) {
            if ([text(entry,@"id") isEqual:accountID]) index=[namesByAccount count];
            [namesByAccount addObject:text(entry,@"email")];
        }
        NSDictionary *account=[listings objectAtIndex:index];
        [accountID release]; accountID=[text(account,@"id") copy];
        NSArray *enabled=field(account,@"enabled"), *available=field(account,@"available");
        NSString *identity=text(account,@"id"), *email=text(account,@"email");
        NSDictionary *said=field(online,@"row"), *drive=field(account,@"drive");

        NSString *provider=text(account,@"provider"), *line=text(account,@"status");
        if ([line length]) provider=[NSString stringWithFormat:@"%@  ·  %@%@",provider,number(account,@"attention") ? @"Needs attention · " : @"",line];
        [self choice:@"Account" detail:provider key:@"accountPicker" items:namesByAccount index:index];
        [self addAccountRow];
        [self heading:@"Use this account for"];
        for (int j=0;j<4;j++) {
            NSString *service=[services objectAtIndex:j], *name=[names objectAtIndex:j];
            BOOL offered=[available containsObject:service];
            // Drive is there to be turned on, or to turn off one that is on. Where the account service
            // offers neither, the row is left out, not shown disabled.
            if (j==3 && !offered) continue;
            NSString *key=[NSString stringWithFormat:@"accounts.toggle.%@.%@",service,identity];
            BOOL on=offered && [enabled containsObject:service], wrong=NO;
            NSSwitch *b=[self check:name key:key on:on];
            // While a Drive sign-in is in the browser, its own switch stays usable: off stops the wait.
            [b setEnabled:offered && (!busy || (j==3 && [text(online,@"signIn") isEqual:identity]))];
            // What this switch says goes under it: what turning it on asked for or why that failed, then how Drive is.
            NSString *words=@"";
            if ([text(said,@"id") isEqual:identity] && [text(said,@"service") isEqual:service]) {
                words=text(said,@"text"); wrong=number(said,@"error");
            } else if (j==3 && on) {
                words=text(drive,@"status"); wrong=number(drive,@"attention");
            } else if (j==3) words=@"Turn on to see your Google Drive in Files.";
            if ([form setNote:words error:wrong under:b key:key] && [words length]) [placed addObject:words];
            [b setToolTip:[NSString stringWithFormat:@"%@ for %@%@",name,email,offered ? @"" : @", unavailable"]];
        }
        NSButton *remove=[self button:@"Disconnect…" key:[@"accounts.remove." stringByAppendingString:identity]];
        [remove setEnabled:!busy]; [remove setToolTip:[@"Disconnect " stringByAppendingString:email]];
        [self buttons:[NSArray arrayWithObject:remove]];
    } else [self addAccountRow];
}
- (void)submitAccount {
    if (!adding || number(field(state,@"online"),@"busy")) return;
    NSString *email=[[draft objectForKey:@"email"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if (![email length] || [email rangeOfString:@"@"].location==NSNotFound || ![[draft objectForKey:@"host"] length] ||
        ![[draft objectForKey:@"smtp_host"] length] || ![[draft objectForKey:@"password"] length]) {
        [formError release]; formError=[@"Enter your email address, both server names and your password." retain];
        [self render];
        for (NSString *key in words(@"email|host|smtp_host|password"))
            if (![[draft objectForKey:key] length] || ([key isEqual:@"email"] && [email rangeOfString:@"@"].location==NSNotFound)) {
                [self focusControl:[controls objectForKey:[@"draft." stringByAppendingString:key]]]; break;
            }
        return;
    }
    [formError release]; formError=nil;
    NSMutableDictionary *payload=[NSMutableDictionary dictionaryWithDictionary:draft];
    [payload setObject:formProtocol ? @"pop" : @"imap" forKey:@"protocol"];
    [self send:@"accounts.add" value:payload];
    // Don't keep the password after handing it over.
    [draft removeObjectForKey:@"password"];
    [payload removeAllObjects];
    [self render];
}
- (void)accountAction:(NSString *)key sender:(NSControl *)sender {
    NSArray *parts=[key componentsSeparatedByString:@"."];
    NSString *op=[parts objectAtIndex:1];
    NSDictionary *account=nil;
    for (NSDictionary *entry in field(field(state,@"online"),@"accounts")) {
        NSString *identity=text(entry,@"id");
        if ([key isEqual:[@"accounts.remove." stringByAppendingString:identity]] ||
            ([op isEqual:@"toggle"] && [parts count]>3 && [key isEqual:
             [NSString stringWithFormat:@"accounts.toggle.%@.%@",[parts objectAtIndex:2],identity]])) { account=entry; break; }
    }
    if ([op isEqual:@"toggle"] && account) {
        [self send:@"accounts.toggle" value:[NSArray arrayWithObjects:field(account,@"id"),[parts objectAtIndex:2],
            [NSNumber numberWithBool:[(NSSwitch *)sender state]==NSOnState],nil]];
    } else if ([op isEqual:@"remove"] && account) {
        [self review:@"Disconnect this account?" reason:[NSString stringWithFormat:
            @"%@ will disappear from LumenStep apps. Your account and data stay with the provider.",text(account,@"email")]
            confirm:@"Disconnect" request:[NSArray arrayWithObjects:@"accounts.remove",field(account,@"id"),nil]];
    } else if ([op isEqual:@"consent"]) [self send:@"accounts.consent" value:nil];
    else if ([op isEqual:@"mail"]) {
        adding=YES; [formError release]; formError=nil;
        [self render];
        [form scrollPoint:NSZeroPoint]; [self focusControl:[controls objectForKey:@"draft.email"]];
    } else if ([op isEqual:@"cancel"]) {
        adding=NO; [draft removeAllObjects]; [formError release]; formError=nil;
        [self render];
    } else if ([op isEqual:@"protocol"]) {
        formProtocol=(int)[(NSPopUpButton *)sender indexOfSelectedItem];
        [self render];
    } else if ([op isEqual:@"submit"]) [self submitAccount];
}
- (void)startTime:(NSString *)name key:(NSString *)key saved:(NSString *)saved {
    NSMutableArray *names=[NSMutableArray array];
    NSArray *times=startTimes(saved);
    for (NSString *time in times)
        [names addObject:LMFormatClock([time intValue],[[time substringFromIndex:3] intValue])];
    [self choice:name key:key items:names index:(int)[times indexOfObject:saved]];
}
- (LMPreferenceRow *)tiles:(NSArray *)options height:(CGFloat)height {
    LMPreferenceRow *row=[form addRow:nil controls:options];
    row->height=height; row->ungrouped=YES; row->gap=LMSpace4;
    return row;
}
#include "NativeFolioTry.inc"
#include "NativeFolioStudio.inc"
#include "NativeFolio.inc"
- (void)appearance {
    NSMutableArray *options=[NSMutableArray array];
    int i=0;
    for (NSString *title in words(@"Light|Dark|Automatic")) {
        SettingsOption *b=[self control:[SettingsOption class] key:[NSString stringWithFormat:@"mode.%d",i]];
        [b setTitle:title]; b->mode=i;
        [b setState:[text(state,@"mode") isEqual:[words(@"light|dark|auto") objectAtIndex:i++]]];
        [b setNeedsDisplay:YES]; [options addObject:b];
    }
    [self tiles:options height:LMSizeMessageRow+ceil(LMTypeLabelHeight*scale)];
    // The times matter only to Automatic.
    if ([text(state,@"mode") isEqual:@"auto"]) {
        NSString *light=text(state,@"light_time"), *dark=text(state,@"dark_time");
        [self startTime:@"Light from" key:@"light" saved:light];
        [self startTime:@"Dark from" key:@"dark" saved:dark];
        if ([light isEqual:dark]) [self help:@"Both start at the same time, so the screen stays light."];
    }
    [self heading:@"Wallpaper"];
    NSButton *browseBtn=[self button:@"Browse…" key:@"browse"];
    NSString *current=[self wallpaper];
    for (NSDictionary *pack in field(state,@"folios")) {
        for (NSString *mode in words(@"light|dark")) {
            NSDictionary *face=field(pack,mode);
            if ([current isEqual:field(face,@"wallpaper")] && field(face,@"preview"))
                current=field(face,@"preview");
        }
    }
    [wallpaperHero configure:current button:browseBtn scale:scale rtl:rtl];
    wallpaperHeroRow=[form addRow:nil controls:[NSArray arrayWithObject:wallpaperHero]];
    wallpaperHeroRow->ungrouped=YES;
    wallpaperHeroRow->gap=LMSpace4;
    [self heading:@"Accent color"];
    [options removeAllObjects]; i=0;
    for (NSString *hex in colors) {
        SettingsOption *b=[self control:[SettingsOption class] key:[@"swatch." stringByAppendingString:hex]];
        b->swatch=hex; [b setTitle:@""]; [b setToolTip:[words(@"Blue|Indigo|Teal|Green|Orange|Rose|Purple|Slate") objectAtIndex:i++]];
        [b setState:[hex isEqual:text(state,@"accent")]]; [b setNeedsDisplay:YES]; [options addObject:b];
    }
    [self tiles:options height:LMSpace8];
    NSButton *picker=[self button:@"Choose…" key:@"picker"];
    custom=(LMLabeledField *)[self input:[@"#" stringByAppendingString:text(state,@"accent")] key:@"custom"];
    [custom setToolTip:@"Enter a hex color such as #1766D8"];
    [self showAccent:LMColorFromHex([custom currentValue]) onButton:picker];
    LMPreferenceRow *row=[form addRow:@"Custom color" controls:[NSArray arrayWithObjects:
        picker,custom,[self button:@"Apply color" key:@"accent"],nil]];
    [custom setFieldLabel:row->label];
    row->gap=LMSpace4;
    [self check:@"Tint window surfaces" detail:@"Gives windows and panels a hint of the accent color."
            key:@"tint" on:number(state,@"tinted")];
    [self buttons:[NSArray arrayWithObject:[self button:@"Restore theme defaults" key:@"resetTheme"]]];

    [self heading:@"Terminal"];
    NSInteger terminalChoice=[words(@"follow|dark|light|classic") indexOfObject:text(state,@"terminalColors")];
    [self choice:@"Terminal colors" detail:@"Without a Folio, Terminal uses its classic colors."
        key:@"terminalColors" items:words(@"Follow Folio|Always Dark|Always Light|Classic Terminal")
        index:terminalChoice==NSNotFound ? 0 : terminalChoice];

    [self heading:@"Motion"];
    NSInteger reveal=[[self folioReveals] indexOfObject:text(state,@"folioReveal")];
    [self choice:@"Transition" detail:@"Reduce Motion skips transitions." key:@"folio.reveal"
        items:words(@"Surprise Me|First Light|Dissolve|Curtain|Drift|Iris|Horizon|Off") index:reveal==NSNotFound ? 0 : reveal];
    BOOL forced=[[[[NSProcessInfo processInfo] environment] objectForKey:@"LUMEN_REDUCED_MOTION"] boolValue];
    NSSwitch *motion=[self check:@"Reduce motion"
        detail:forced ? @"This session requires reduced motion." : @"Windows, menus and pages change without sliding or bouncing."
           key:@"motion" on:LMReducedMotion()];
    [motion setEnabled:!forced];
}
- (void)notifications {
    NSDictionary *delivery=field(state,@"notifications");
    if (!delivery) { [self help:@"The notification service is unavailable. Check again when it’s running."]; return; }
    [self check:@"Play a chime"
         detail:@"Reminders and urgent system alerts can play a sound. Use Do Not Disturb from the bell to silence them temporarily."
            key:@"chime" on:number(delivery,@"chime")];
    [self heading:@"App delivery"];
    [self help:@"History only puts new alerts in Quiet and keeps the bell dot. Off discards new notifications."];
    NSArray *apps=field(delivery,@"apps");
    if (![apps count]) [self help:@"Apps appear here after they send a notification."];
    for (NSDictionary *app in apps)
        [self choice:text(app,@"name") key:[@"delivery." stringByAppendingString:text(app,@"id")]
            items:words(@"Panel and history|History only|Off") index:[words(@"panel|history|off") indexOfObject:text(app,@"mode")]];
    NSDictionary *topics=field(delivery,@"topics");
    if (![topics count]) return;
    [self heading:@"Quiet topics"];
    [self help:@"Send these updates straight to Quiet without a bell dot. Apps supply the labels."];
    BOOL enabled=NO;
    for (NSString *topic in words(@"promotions|news|social|suggested")) {
        BOOL on=number(topics,topic);
        [self check:[topic capitalizedString] key:[@"topic:" stringByAppendingString:topic] on:on];
        enabled |= on;
    }
    if (enabled && [apps count]) {
        [self heading:@"Apply quiet topics to"];
        [self help:@"Turn off an app here to keep its usual delivery for every topic."];
        for (NSDictionary *app in apps)
            [self check:text(app,@"name") key:[@"organize:" stringByAppendingString:text(app,@"id")] on:number(app,@"organize")];
    }
}
- (void)sample:(NSString *)sample face:(NSString *)face size:(int)size {
    LMPreferenceLabel *label=[[[LMPreferenceLabel alloc] initWithFrame:NSZeroRect] autorelease];
    [label setStringValue:sample]; [label setTextColor:LMColorInk()];
    LMPreferenceRow *r=[form addRow:nil controls:[NSArray arrayWithObject:label]];
    r->sample=YES; r->height=MAX(LMSizeControl+8,size*2+10); r->gap=LMSpace4;
    // The desktop sends a family while Terminal sends a PostScript name.
    NSFont *font = [face isEqual:@"Google Sans Flex"] ? LMFont(size, NO) :
        [NSFont fontWithName:face size:size];
    if (!font && [face length])
        font = [[NSFontManager sharedFontManager] fontWithFamily:face traits:0 weight:5 size:size];
    [label setFont:font ?: LMFont(size, NO)];
}
- (void)aboutPage {
    NSDictionary *info=field(state,@"about");
    if (![info count] || ![text(info,@"model") length]) {
        [self help:number(info,@"busy") ? @"Reading hardware and system information…" : @"System information is unavailable."];
        [self buttons:[NSArray arrayWithObject:[self button:@"Refresh" key:@"about.refresh"]]];
        [self hardwareReportRows];
        return;
    }
    [aboutHero configure:info scale:scale rtl:rtl];
    aboutHeroRow=[form addRow:nil controls:[NSArray arrayWithObject:aboutHero]];
    aboutHeroRow->ungrouped=YES;
    aboutHeroRow->gap=LMSpace3;

    NSButton *copyBtn=[self button:@"Copy System Info" key:@"about.copy"];
    [copyBtn setEnabled:[text(info,@"copyText") length]>0];
    [copyBtn setToolTip:@"Copy a plain-text hardware and software summary to the clipboard"];
    NSButton *refreshBtn=[self button:@"Refresh" key:@"about.refresh"];
    [refreshBtn setEnabled:!number(info,@"busy")];
    [self buttons:[NSArray arrayWithObjects:copyBtn,refreshBtn,nil]];

    [self heading:@"Hardware"];
    if ([text(info,@"cpu") length]) [self row:@"Processor" detail:text(info,@"cpu")];
    if ([text(info,@"architecture") length]) [self row:@"Architecture" detail:text(info,@"architecture")];
    NSArray *gpus=field(info,@"gpus");
    if ([gpus count]==1) {
        [self row:@"Graphics" detail:[gpus objectAtIndex:0]];
    } else {
        for (NSUInteger i=0;i<[gpus count];i++)
            [self row:[NSString stringWithFormat:@"Graphics %lu",(unsigned long)(i+1)] detail:[gpus objectAtIndex:i]];
    }
    if ([text(info,@"memory") length]) [self row:@"Memory" detail:text(info,@"memory")];
    NSArray *displays=field(info,@"displays");
    if ([displays count]==1) {
        [self row:@"Display" detail:[displays objectAtIndex:0]];
    } else {
        for (NSUInteger i=0;i<[displays count];i++)
            [self row:[NSString stringWithFormat:@"Display %lu",(unsigned long)(i+1)] detail:[displays objectAtIndex:i]];
    }
    if ([text(info,@"battery") length]) [self row:@"Battery" detail:text(info,@"battery")];

    NSDictionary *storage=field(info,@"storage");
    NSArray *disks=field(info,@"disks");
    if ([storage count] || [disks count]) {
        [self heading:@"Storage"];
        if ([text(storage,@"summary") length]) {
            [aboutStorageBar configure:storage brand:field(info,@"brand") scale:scale rtl:rtl];
            // With more than one holder the line about them opens the list in place.
            LMDisclosureRow *held=nil;
            if ([text(storage,@"heldDetail") length] && [text(storage,@"heldSummary") length])
                held=[self control:[LMDisclosureRow class] key:@"about.held"];
            [aboutStorageBar setHeldRow:held];
            [nextControls setObject:aboutStorageBar forKey:@"about.storage"]; // where it is, for a test
            aboutStorageRow=[form addRow:nil controls:[NSArray arrayWithObject:aboutStorageBar]];
            aboutStorageRow->ungrouped=YES;
            aboutStorageRow->gap=LMSpace3;
        }
        if ([disks count]==1) {
            [self row:@"Drive" detail:[disks objectAtIndex:0]];
        } else {
            for (NSUInteger i=0;i<[disks count];i++)
                [self row:[NSString stringWithFormat:@"Drive %lu",(unsigned long)(i+1)] detail:[disks objectAtIndex:i]];
        }
    }

    [self heading:@"Device & Firmware"];
    if ([text(info,@"vendor") length]) [self row:@"Manufacturer" detail:text(info,@"vendor")];
    if ([text(info,@"model") length]) [self row:@"Model" detail:text(info,@"model")];
    if ([text(info,@"modelNumber") length]) [self row:@"Model number" detail:text(info,@"modelNumber")];
    if ([text(info,@"sku") length]) [self row:@"SKU" detail:text(info,@"sku")];
    if ([text(info,@"motherboard") length]) [self row:@"Motherboard" detail:text(info,@"motherboard")];
    if ([text(info,@"chassis") length]) [self row:@"Chassis" detail:text(info,@"chassis")];
    if ([text(info,@"serial") length]) {
        [self row:@"Serial number" detail:text(info,@"serial")];
    } else if (number(info,@"canRevealSerial")) {
        NSButton *reveal=[self button:@"Reveal…" key:@"about.serial"];
        [reveal setEnabled:!number(info,@"busy")];
        [reveal setToolTip:@"Show the hardware serial number. This may need an administrator’s password."];
        LMPreferenceRow *sr=[form addRow:@"Serial number" controls:[NSArray arrayWithObject:reveal]];
        sr->hugControls=YES;
        sr->gap=LMSpace4;
    } else if (number(info,@"serialProtected")) {
        [self row:@"Serial number" detail:@"Protected"];
    }
    if ([text(info,@"bios") length]) [self row:@"BIOS / UEFI" detail:text(info,@"bios")];
    if ([text(info,@"firmwareMode") length]) [self row:@"Firmware mode" detail:text(info,@"firmwareMode")];
    if ([text(info,@"firmwareDate") length]) [self row:@"Firmware date" detail:text(info,@"firmwareDate")];
    if ([text(info,@"ecFirmware") length]) [self row:@"EC firmware" detail:text(info,@"ecFirmware")];
    if ([text(info,@"manufactureDate") length]) [self row:@"Manufacture date" detail:text(info,@"manufactureDate")];
    if ([text(info,@"panelDate") length]) [self row:@"Built-in display date" detail:text(info,@"panelDate")];
    if ([text(info,@"tpm") length]) [self row:@"Security chip" detail:text(info,@"tpm")];

    [self heading:@"Software"];
    if ([text(info,@"desktop") length]) [self row:@"Desktop" detail:text(info,@"desktop")];
    if ([text(info,@"os") length]) [self row:@"Operating system" detail:text(info,@"os")];
    if ([text(info,@"kernel") length]) [self row:@"Kernel" detail:text(info,@"kernel")];
    if ([text(info,@"windowing") length]) [self row:@"Windowing system" detail:text(info,@"windowing")];
    if ([text(info,@"renderer") length]) [self row:@"Shell renderer" detail:text(info,@"renderer")];
    if ([text(info,@"uptime") length]) [self row:@"Uptime" detail:text(info,@"uptime")];
    [self computerNameRow];
    [self hardwareReportRows];
}
// The computer's name on the network. See "Computer name" in docs/hig/workflows.md.
// The shell reads the name and asks the system to change it (desktop/computer_name.py).
// A session that reads no name of its own, such as a preview, shows the summary's.
- (NSString *)computerName {
    NSString *name=text(field(state,@"computerName"),@"name");
    return [name length] ? name : text(field(state,@"about"),@"hostname");
}
#define COMPUTER_NAME_RULE @"Use up to 63 letters, digits and hyphens, with a letter or digit first and last."
// What became of the last request to rename the computer.
- (NSString *)computerNameNote {
    NSDictionary *info=field(state,@"computerName");
    if (number(info,@"busy")) return @"Waiting for permission to change the computer name…";
    NSString *result=text(info,@"result"), *name=[self computerName];
    if (![result length]) return @"";
    if ([result isEqual:@"changed"])
        return [name length] ? [NSString stringWithFormat:@"The computer name is now %@.",name] : @"The computer name was changed.";
    if ([result isEqual:@"invalid"]) return @"The computer name was not changed. " COMPUTER_NAME_RULE;
    NSString *still=[name length] ? [NSString stringWithFormat:@" It is still %@.",name] : @"";
    return [NSString stringWithFormat:@"The computer name was not changed.%@%@",still,
        refusalReason(result,@" The system did not answer. Try again.")];
}
- (void)computerNameRow {
    NSDictionary *info=field(state,@"computerName");
    NSString *name=[self computerName];
    if (![name length]) return;
    computerValue=[[[LMPreferenceLabel alloc] initWithFrame:NSZeroRect] autorelease];
    [computerValue setStringValue:name]; [computerValue setTextColor:LMColorInk()]; [computerValue setToolTip:name];
    NSMutableArray *views=[NSMutableArray arrayWithObject:computerValue];
    if (number(info,@"editable")) {
        NSButton *change=[self control:[SettingsObjectButton class] key:@"computerName.change"];
        [change setTitle:@"Change…"]; [change setToolTip:@"Change computer name"];
        [change setEnabled:!number(info,@"busy")];
        [views addObject:change];
    }
    LMPreferenceRow *row=[form addRow:@"Computer name" controls:views];
    row->minimum=LMLayoutNavigationMin; row->gap=LMSpace4;
    if (info && !number(info,@"editable")) [self help:@"Use the host computer to change the computer name."];
}
// One name to type, with the name in use in the field and selected.
- (void)changeComputerName {
    NSDictionary *info=field(state,@"computerName");
    if (decision || sheet || pairingSheet || !number(info,@"editable") || number(info,@"busy")) return;
    LMFormSheet *asked=[LMFormSheet presentFormIn:[self window] header:0 title:@"Change Computer Name"
        explanation:@"Other computers and devices on a network see this computer by this name. Changing it may need an administrator’s password."
        confirm:@"Change" target:self action:@selector(computerNameAnswered:)];
    if (!asked) return;
    decision=[[NSArray alloc] initWithObjects:@"computerName.set",nil];
    NSString *name=text(info,@"name");
    [asked setValidator:self];
    [asked addField:@"name" label:@"Computer name" required:YES value:name
        help:@"Letters, digits and hyphens. Capital letters become small ones." remedy:COMPUTER_NAME_RULE];
    [asked setTextScale:scale touch:[self byTouch] rightToLeft:rtl];
    [asked focusFieldForKey:@"name" selectingRange:NSMakeRange(0,[name length])];
}
- (BOOL)formSheet:(LMFormSheet *)asked acceptsValue:(NSString *)value forKey:(NSString *)key {
    if (asked==firewallForm) return [self firewallAccepts:value key:key];
    if (asked==problemForm) {
        if ([key isEqual:@"summary"]) {
            NSString *trimmed=[(value ?: @"") stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
            return [trimmed length]>0 && [trimmed length]<=200;
        }
        return YES;
    }
    if (asked==backupsSetupForm) {
        if ([key isEqual:@"name"]) {
            return [[(value ?: @"") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] length]>0;
        }
        if ([key isEqual:@"password"]) {
            BOOL encrypt=[(NSButton *)[asked controlForKey:@"encrypt"] state]==NSOnState;
            return !encrypt || [(value ?: @"") length]>0;
        }
        return YES;
    }
    return ![key isEqual:@"name"] || LMAccountComputerNameIsValid(LMAccountComputerNameFromTyped(value));
}
- (NSString *)formSheet:(LMFormSheet *)asked remedyForKey:(NSString *)key value:(NSString *)value {
    if (asked==problemForm && [key isEqual:@"summary"]) {
        NSString *trimmed=[(value ?: @"") stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([trimmed length]>200) return @"Keep the summary to 200 characters or fewer.";
    }
    return nil;
}
- (BOOL)formSheetMayClose:(LMFormSheet *)asked {
    if (asked==firewallForm) return [self firewallFormMayClose];
    if (asked==backupsSetupForm) {
        BOOL encrypt=[(NSButton *)[asked controlForKey:@"encrypt"] state]==NSOnState;
        if (encrypt && ![[asked stringForKey:@"password"] length]) {
            [asked answerProblem:@"Enter a password to lock this backup drive." forKey:@"password"];
            return NO;
        }
    }
    return YES;
}
- (void)computerNameAnswered:(LMFormSheet *)asked {
    NSString *name=[asked confirmed] ? LMAccountComputerNameFromTyped([asked stringForKey:@"name"]) : nil;
    [decision release]; decision=nil;
    // The name already in use is not a change, and asks nobody for a password.
    if ([name length] && ![name isEqual:text(field(state,@"computerName"),@"name")])
        [self send:@"computerName.set" value:name from:asker];
}
// The report Welcome offers at the first sign-in, for whoever left it for later.
// Welcome's helper collects and sends it, so the rows are here only where the
// shell found that helper. Copy System Info is another thing: it can hold the
// serial number and goes no further than the clipboard, and the words here keep
// the two apart.
- (void)hardwareReportRows {
    NSDictionary *report=field(state,@"hardwareReport");
    NSDictionary *problem=field(state,@"problemReport");
    BOOL hasHardware=[text(report,@"text") length]>0;
    BOOL hasProblem=number(problem,@"available")!=0;
    if (!hasHardware && !hasProblem) return;
    [self heading:@"Help LumenStep"];
    if (hasHardware) {
        NSString *sent=text(report,@"sent");
        BOOL busy=number(report,@"busy");
        // The words come first, so they are on show when search lands on the row under them.
        [self help:[sent length]
            ? @"Thank you. The report can be sent again after this computer or its LumenStep version changes."
            : @"A short list of this computer’s parts and which ones LumenStep recognized, for the LumenStep project. It has no names or serial numbers, and you read all of it before choosing whether to send it. Copy System Info is separate and sends nothing."];
        NSMutableArray *views=[NSMutableArray array];
        if ([sent length] || busy) {
            NSString *words=busy ? @"Sending…" : [NSString stringWithFormat:@"Sent on %@",sent];
            reportValue=[[[LMPreferenceLabel alloc] initWithFrame:NSZeroRect] autorelease];
            [reportValue setStringValue:words]; [reportValue setToolTip:words];
            [views addObject:reportValue];
        }
        if (![sent length]) {
            NSButton *review=[self control:[SettingsObjectButton class] key:@"about.report"];
            [review setTitle:@"Review…"]; [review setToolTip:@"Review hardware report"];
            [review setEnabled:!busy];
            [views addObject:review];
        }
        LMPreferenceRow *row=[form addRow:@"Hardware report" controls:views];
        row->minimum=LMLayoutNavigationMin; row->gap=LMSpace4;
    }
    if (hasProblem) {
        BOOL problemBusy=number(problem,@"busy")!=0;
        NSButton *problemBtn=[self button:@"Report a Problem…" key:@"about.problem"];
        [problemBtn setAction:@selector(reportProblem:)];
        [problemBtn setEnabled:!problemBusy];
        [askedBy setObject:@"about.problem" forKey:@"about.problem"];
        [askedBy setObject:@"about.problem" forKey:@"about.problem.prepare"];
        [askedBy setObject:@"about.problem" forKey:@"about.problem.send"];
        LMPreferenceRow *prow=[form addRow:@"Report a problem" controls:[NSArray arrayWithObject:problemBtn]];
        [prow setDetail:@"Describe something that didn’t work and review the whole report before sending it."];
        prow->hugControls=YES; prow->gap=LMSpace4;
        NSString *draftWords=text(state,@"problemDraft");
        if (waitingForProblemDraft) {
            if ([draftWords length]) {
                [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(presentProblemDraft) object:nil];
                [self performSelector:@selector(presentProblemDraft) withObject:nil afterDelay:0];
            } else if (!problemBusy) {
                waitingForProblemDraft=NO;
            }
        }
    }
}
// The same question Welcome asks, with the same safe answer: the whole report
// to read, and Don’t Send where Return and Escape land.
- (void)reviewHardwareReport {
    NSDictionary *report=field(state,@"hardwareReport");
    NSString *words=text(report,@"text");
    if (decision || sheet || pairingSheet || ![words length] || [text(report,@"sent") length] || number(report,@"busy")) return;
    LMReview *asked=[LMReview presentIn:[self window] header:0 title:@"Send this hardware report?"
        explanation:@"This is the whole report. It lists what this computer is made of and which parts LumenStep recognized, with no names or serial numbers. If you choose Send, it goes directly to the LumenStep project."
        confirm:@"Send" target:self action:@selector(hardwareReportAnswered:)];
    if (!asked) return;
    decision=[[NSArray alloc] initWithObjects:@"about.report.send",nil];
    [asked setConstructive:YES];
    [asked setDismissTitle:@"Don’t Send"];
    [asked setDocument:words];
    [asked setTextScale:scale touch:[self byTouch] rightToLeft:rtl];
}
- (void)hardwareReportAnswered:(LMReview *)asked {
    // What goes is what the sheet showed, whatever the page has learned since.
    NSString *words=[asked confirmed] ? [asked document] : nil;
    [decision release]; decision=nil;
    if ([words length]) [self send:@"about.report.send" value:words from:asker];
}
// Two steps so nothing leaves the computer unseen: collect the description in
// a form sheet, then show the scrubbed report in full before sending anything.
- (void)reportProblem:(id)sender {
    (void)sender;
    NSDictionary *problem=field(state,@"problemReport");
    if (decision || sheet || pairingSheet || [LMReview activeIn:[self window]] ||
        !number(problem,@"available") || number(problem,@"busy")) return;
    [asker autorelease]; asker=[@"about.problem" copy];
    [answered release]; answered=nil;
    LMFormSheet *asked=[LMFormSheet presentFormIn:[self window] header:0 title:@"Report a Problem"
        explanation:@"Nothing is sent yet. Next, you’ll read the whole report before choosing whether to send it."
        confirm:@"Review Report…" target:self action:@selector(problemFormAnswered:)];
    if (!asked) return;
    problemForm=asked;
    decision=[[NSArray alloc] initWithObjects:@"about.problem.prepare",nil];
    [asked setValidator:self];
    NSArray *areas=field(problem,@"categories");
    if (![areas count]) areas=[NSArray arrayWithObjects:
        @"Apps",@"Desktop & Windows",@"Hardware, Display or Wi-Fi",@"Updates & Store",@"Other",nil];
    LMChoice *area=[[[LMPreferenceChoice alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
    [area setToolTip:@"Area"];
    [area addItemsWithTitles:areas];
    [area selectItemAtIndex:0];
    [asked addControl:@"area" label:@"Area" control:area help:nil];
    [asked addField:@"summary" label:@"What went wrong" required:YES value:@""
        help:@"File paths and personal names are removed before you review the report."
        remedy:@"Describe what went wrong in a few words."];
    [asked addField:@"details" label:@"Steps or details (optional)" required:NO value:@""
        help:@"What you were doing when it happened, if that helps reproduce it."
        remedy:@"Enter any optional details."];
    NSTextField *contactField=[asked addField:@"contact" label:@"Email for follow-up (optional)" required:NO value:@""
        help:@"Leave blank to send anonymously."
        remedy:@"Enter an email address or leave this blank."];
    if ([contactField isKindOfClass:[LMLabeledField class]])
        [(LMLabeledField *)contactField setLeadingIcon:LMIconMail];
    BOOL canIncludeHardware=[text(field(state,@"hardwareReport"),@"text") length]>0 || number(problem,@"hasHardware");
    if (canIncludeHardware) {
        NSButton *hwCheck=[[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
        [hwCheck setButtonType:NSSwitchButton];
        [hwCheck setTitle:@"Include hardware summary"];
        [hwCheck setState:NSOffState];
        [asked addControl:@"includeHardware" label:@"Hardware" control:hwCheck help:nil];
    }
    NSButton *logsCheck=[[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [logsCheck setButtonType:NSSwitchButton];
    [logsCheck setTitle:@"Include scrubbed recent error lines"];
    [logsCheck setState:NSOffState];
    [asked addControl:@"includeLogs" label:@"Session logs" control:logsCheck help:nil];
    [asked setTextScale:scale touch:[self byTouch] rightToLeft:rtl];
    [asked focusFieldForKey:@"summary" selectingRange:NSMakeRange(0,0)];
}
- (void)problemFormAnswered:(LMFormSheet *)asked {
    BOOL confirmed=[asked confirmed];
    NSPopUpButton *areaMenu=(NSPopUpButton *)[asked controlForKey:@"area"];
    NSString *area=[areaMenu titleOfSelectedItem] ?: @"Apps";
    NSString *summary=[[asked stringForKey:@"summary"] stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    NSString *details=[[asked stringForKey:@"details"] stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    NSString *contact=[[asked stringForKey:@"contact"] stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    NSButton *hwCheck=(NSButton *)[asked controlForKey:@"includeHardware"];
    NSButton *logsCheck=(NSButton *)[asked controlForKey:@"includeLogs"];
    BOOL includeHw=hwCheck && [hwCheck state]==NSOnState;
    BOOL includeLogs=logsCheck && [logsCheck state]==NSOnState;
    problemForm=nil;
    [decision release]; decision=nil;
    if (!confirmed || ![summary length]) return;
    waitingForProblemDraft=YES;
    NSDictionary *payload=[NSDictionary dictionaryWithObjectsAndKeys:
        area,@"category",
        summary,@"summary",
        details,@"details",
        contact,@"contact",
        [NSNumber numberWithBool:includeHw],@"includeHardware",
        [NSNumber numberWithBool:includeLogs],@"includeLogs",nil];
    [self send:@"about.problem.prepare" value:payload from:@"about.problem"];
}
- (void)presentProblemDraft {
    if (!waitingForProblemDraft || page!=14) { waitingForProblemDraft=NO; return; }
    if (decision || sheet || pairingSheet || [LMReview activeIn:[self window]]) return;
    NSString *words=text(state,@"problemDraft");
    if (![words length]) return;
    waitingForProblemDraft=NO;
    LMReview *asked=[LMReview presentIn:[self window] header:0 title:@"Send this problem report?"
        explanation:@"This is the whole report. You can also select and copy it. If you choose Send Report, it goes to the LumenStep project through Sentry."
        confirm:@"Send Report" target:self action:@selector(problemReportAnswered:)];
    if (!asked) return;
    decision=[[NSArray alloc] initWithObjects:@"about.problem.send",nil];
    [asked setConstructive:YES];
    [asked setDismissTitle:@"Don’t Send"];
    [asked setDocument:words];
    [asked setTextScale:scale touch:[self byTouch] rightToLeft:rtl];
}
- (void)problemReportAnswered:(LMReview *)asked {
    NSString *words=[asked confirmed] ? [asked document] : nil;
    [decision release]; decision=nil;
    if ([words length]) [self send:@"about.problem.send" value:words from:@"about.problem"];
}
// A Bluetooth device with the entry the shell reads for it, so its row agrees with Power.
- (NSDictionary *)deviceWithPower:(NSDictionary *)dev {
    NSString *address=[text(dev,@"address") lowercaseString], *name=text(dev,@"name");
    NSArray *all=field(field(state,@"peripheralBatteries"),@"devices");
    NSDictionary *found=nil;
    for (NSDictionary *entry in all)
        if ([address length] && [[text(entry,@"id") lowercaseString] rangeOfString:address].location!=NSNotFound) { found=entry; break; }
    if (!found) for (NSDictionary *entry in all)
        if ([name length] && [text(entry,@"name") isEqual:name]) { found=entry; break; }
    if (!found) return dev;
    NSMutableDictionary *joined=[NSMutableDictionary dictionaryWithDictionary:dev];
    [joined setObject:found forKey:@"power"];
    return joined;
}
- (void)bluetoothPage {
    NSDictionary *bt=field(state,@"bluetooth");
    BOOL present=number(bt,@"present");
    BOOL powered=number(bt,@"powered");
    BOOL discovering=number(bt,@"discovering");
    if (!present) {
        [self help:@"No Bluetooth adapter detected on this computer."];
        return;
    }
    [self check:@"Bluetooth" key:@"bluetooth.power" on:powered];
    NSString *adapterName=[text(bt,@"name") length] ? text(bt,@"name") : @"Bluetooth";
    NSString *adapterDetail=powered ?
        (number(bt,@"discoverable") ? [adapterName stringByAppendingString:@" · Visible while this page is open"] :
         [adapterName stringByAppendingString:@" · On"]) :
        [adapterName stringByAppendingString:@" · Off"];
    [self row:@"This computer" detail:adapterDetail];
    if (!powered) {
        [self help:@"Turn on Bluetooth to connect to paired devices or pair nearby accessories."];
        return;
    }

    [self heading:@"My Devices"];
    NSArray *mine=field(bt,@"myDevices");
    if (![mine count]) {
        [self help:@"No paired devices yet. Search below to add headphones, speakers, a keyboard or a mouse."];
    } else {
        for (NSDictionary *dev in mine) {
            NSString *devPath=text(dev,@"path");
            BOOL isConn=number(dev,@"connected");
            NSString *pKey=[NSString stringWithFormat:@"bluetooth.%@.%@",isConn ? @"disconnect" : @"connect",devPath];
            NSString *fKey=[NSString stringWithFormat:@"bluetooth.forget.%@",devPath];
            NSButton *pBtn=[self button:isConn ? @"Disconnect" : @"Connect" key:pKey];
            NSButton *fBtn=[self button:@"Forget…" key:fKey];
            [pBtn setToolTip:[NSString stringWithFormat:@"%@ %@",isConn ? @"Disconnect" : @"Connect",text(dev,@"name")]];
            [fBtn setToolTip:[NSString stringWithFormat:@"Forget %@",text(dev,@"name")]];
            NSString *rowKey=[@"bt.row." stringByAppendingString:devPath];
            BluetoothDeviceRow *rowView=[controls objectForKey:rowKey];
            if (![rowView isKindOfClass:[BluetoothDeviceRow class]])
                rowView=[[[BluetoothDeviceRow alloc] initWithFrame:NSZeroRect] autorelease];
            [nextControls setObject:rowView forKey:rowKey];
            [rowView configure:isConn ? [self deviceWithPower:dev] : dev primary:pBtn secondary:fBtn nearby:NO scale:scale rtl:rtl];
            LMPreferenceRow *row=[form addRow:nil controls:[NSArray arrayWithObject:rowView]];
            row->ungrouped=YES;
            row->gap=LMSpace2;
            [cardRows addObject:row];
        }
    }

    [self heading:@"Nearby Devices"];
    NSButton *scanBtn=[self button:discovering ? @"Stop Searching" : @"Search for Devices" key:@"bluetooth.scan"];
    [self buttons:[NSArray arrayWithObject:scanBtn]];
    NSArray *nearby=field(bt,@"nearby");
    if (![nearby count]) {
        [self help:discovering ? @"Looking for nearby Bluetooth devices…" : @"Put your device in pairing mode, often by holding its Bluetooth button, then search for it."];
    } else {
        for (NSDictionary *dev in nearby) {
            NSString *devPath=text(dev,@"path");
            NSString *pKey=[NSString stringWithFormat:@"bluetooth.pair.%@",devPath];
            NSButton *pBtn=[self button:@"Pair" key:pKey];
            [pBtn setToolTip:[NSString stringWithFormat:@"Pair %@",text(dev,@"name")]];
            NSString *rowKey=[@"bt.nearby." stringByAppendingString:devPath];
            BluetoothDeviceRow *rowView=[controls objectForKey:rowKey];
            if (![rowView isKindOfClass:[BluetoothDeviceRow class]])
                rowView=[[[BluetoothDeviceRow alloc] initWithFrame:NSZeroRect] autorelease];
            [nextControls setObject:rowView forKey:rowKey];
            [rowView configure:dev primary:pBtn secondary:nil nearby:YES scale:scale rtl:rtl];
            LMPreferenceRow *row=[form addRow:nil controls:[NSArray arrayWithObject:rowView]];
            row->ungrouped=YES;
            row->gap=LMSpace2;
            [cardRows addObject:row];
        }
    }
}
- (SettingsObjectButton *)printerButton:(NSString *)name key:(NSString *)key object:(NSString *)object enabled:(BOOL)enabled {
    SettingsObjectButton *b=[self control:[SettingsObjectButton class] key:key];
    [b setTitle:name]; [b setToolTip:[NSString stringWithFormat:@"%@ %@",name,object]]; [b setEnabled:enabled];
    return b;
}
- (void)printerRow:(NSString *)key info:(NSDictionary *)info action:(NSView *)action {
    PrinterRow *view=[controls objectForKey:key];
    if (!view) view=[[[PrinterRow alloc] initWithFrame:NSZeroRect] autorelease];
    [nextControls setObject:view forKey:key];
    [view configure:info action:action scale:scale rtl:rtl];
    LMPreferenceRow *row=[form addRow:nil controls:[NSArray arrayWithObject:view]];
    row->ungrouped=YES;
    row->gap=LMSpace2;
    [cardRows addObject:row];
}
- (void)printersPage {
    NSDictionary *info=field(state,@"printers");
    if (!number(info,@"available")) {
        NSString *reason=text(info,@"reason");
        [self help:[reason isEqual:@"preview"] ? @"Use the host computer to manage printers." :
            [reason isEqual:@"missing"] ? @"Printing isn’t installed on this computer. To add printers, install cups and python3-cups from Store." :
            [reason isEqual:@"stopped"] ? @"The print service is not running." : @"Printers are not available right now."];
        if ([reason isEqual:@"stopped"])
            [form addRow:nil controls:[NSArray arrayWithObject:[self button:@"Try Again" key:@"printers.refresh"]]];
        return;
    }
    // Nothing is known before the service's first answer, so claim nothing.
    if (number(info,@"loading")) { [self help:@"Looking for your printers…"]; return; }
    NSArray *printers=field(info,@"printers"), *jobs=field(info,@"jobs"), *nearby=field(info,@"nearby");
    BOOL busy=number(info,@"busy"), searching=number(info,@"searching");
    // The pane only reports pending work. Status wording comes from the service.
    NSDictionary *phrases=[NSDictionary dictionaryWithObjectsAndKeys:@"pausing",@"pause",@"resuming",@"resume",
        @"printing a test page",@"test",@"removing",@"remove",@"setting as default",@"default",@"canceling",@"cancel",@"adding",@"add",nil];

    if ([printers count]) {
        NSMutableArray *names=[NSMutableArray array];
        int current=-1, pendingDefault=-1;
        for (NSDictionary *printer in printers) {
            if ([text(printer,@"id") isEqual:text(info,@"default")]) current=[names count];
            if ([text(printer,@"operation") isEqual:@"default"]) pendingDefault=[names count];
            [names addObject:text(printer,@"name")];
        }
        if (current<0) { [names insertObject:@"None" atIndex:0]; current=0; if (pendingDefault>=0) pendingDefault++; }
        [[self choice:@"Default printer" key:@"printers.default" items:names index:pendingDefault>=0 ? pendingDefault : current]
            setEnabled:pendingDefault<0];
    }

    [self heading:@"Printers"];
    if (![printers count]) [self help:@"No printers yet. Search below or enter an address to add one."];
    for (NSDictionary *printer in printers) {
        NSString *printerID=text(printer,@"id"), *name=text(printer,@"name"), *operation=text(printer,@"operation");
        LMSplitButton *split=[self control:[LMSplitButton class] key:[@"printers.split." stringByAppendingString:printerID]];
        [order removeLastObject]; // its two segments are the focus stops
        NSString *title=[[self printerVerb:printer] isEqual:@"resume"] ? @"Resume" : @"Print Test Page";
        [split setTitle:title];
        [split setPrimaryLabel:[NSString stringWithFormat:[title isEqual:@"Resume"] ? @"%@ %@" : @"%@ on %@",title,name]];
        [split setMenuLabel:[@"More actions for " stringByAppendingString:name]];
        [split setMenuProvider:self]; [split setEnabled:![operation length]];
        [nextControls setObject:[split primaryButton] forKey:[@"printers.primary." stringByAppendingString:printerID]];
        [order addObject:[split primaryButton]]; [order addObject:[split menuButton]];

        NSMutableArray *meta=[NSMutableArray array];
        for (NSString *key in words(@"model|location|connection")) if ([text(printer,key) length]) [meta addObject:text(printer,key)];
        NSString *line=text(printer,@"status");
        if ([text(printer,@"detail") length]) line=[NSString stringWithFormat:@"%@ · %@",line,text(printer,@"detail")];
        [self printerRow:[@"printers.row." stringByAppendingString:printerID] info:[NSDictionary dictionaryWithObjectsAndKeys:
            name,@"name",line,@"status",text(printer,@"severity"),@"severity",[meta componentsJoinedByString:@" · "],@"meta",
            [printerID isEqual:text(info,@"default")] ? @"Default" : @"",@"pill",
            text(phrases,operation),@"busy",field(printer,@"supplies") ?: [NSArray array],@"supplies",nil] action:split];
    }
    if ([printers count]) ((LMPreferenceRow *)[cardRows lastObject])->gap=LMSpace6;

    [self heading:@"Print Queue"];
    if (![jobs count]) [self help:@"No documents waiting."];
    for (NSDictionary *job in jobs) {
        NSString *jobID=[field(job,@"id") description], *title=text(job,@"title"), *operation=text(job,@"operation");
        NSString *meta=text(job,@"printerName");
        if (!number(job,@"mine") && [text(job,@"owner") length]) meta=[NSString stringWithFormat:@"%@ · %@",meta,text(job,@"owner")];
        SettingsObjectButton *cancel=nil;
        if (number(job,@"canCancel") || [operation length])
            cancel=[self printerButton:@"Cancel" key:[@"printers.job.cancel." stringByAppendingString:jobID]
                object:[NSString stringWithFormat:@"%@ on %@",title,text(job,@"printerName")] enabled:![operation length]];
        [self printerRow:[@"printers.jobrow." stringByAppendingString:jobID] info:[NSDictionary dictionaryWithObjectsAndKeys:
            title,@"name",text(job,@"status"),@"status",meta,@"meta",[NSNumber numberWithBool:YES],@"document",
            text(phrases,operation),@"busy",nil] action:cancel];
    }
    if ([jobs count]) ((LMPreferenceRow *)[cardRows lastObject])->gap=LMSpace6;

    [self heading:@"Add Printer"];
    [self buttons:[NSArray arrayWithObject:
        [self button:searching ? @"Stop Searching" : @"Search for Printers" key:@"printers.search"]]];
    if (![nearby count]) [self help:searching ? @"Looking for printers…" : @"Find printers on your network or connected by USB."];
    for (NSDictionary *found in nearby) {
        NSString *foundID=text(found,@"id"), *operation=text(found,@"operation");
        SettingsObjectButton *add=number(found,@"driverless") ? [self printerButton:@"Add" key:[@"printers.add." stringByAppendingString:foundID]
            object:text(found,@"name") enabled:![operation length]] : nil;
        [self printerRow:[@"printers.nearrow." stringByAppendingString:foundID] info:[NSDictionary dictionaryWithObjectsAndKeys:
            text(found,@"name"),@"name",text(found,@"detail"),@"status",text(phrases,operation),@"busy",nil] action:add];
    }
    if ([nearby count]) ((LMPreferenceRow *)[cardRows lastObject])->gap=LMSpace6;
    NSTextField *address=[self input:text(draft,@"printerAddress") key:@"printers.address"];
    [(LMLabeledField *)address setLeadingIcon:LMIconPrinter];
    [[address cell] setPlaceholderString:@"Such as 192.168.1.20"];
    LMPreferenceRow *row=[form addRow:@"Add by address" controls:[NSArray arrayWithObjects:address,
        [self printerButton:@"Add" key:@"printers.addAddress" object:@"printer by address" enabled:!busy],nil]];
    row->gap=LMSpace4;

    NSButton *advanced=[self button:@"Advanced…" key:@"printers.advanced"];
    [advanced setEnabled:number(info,@"canAdvanced")];
    [self buttons:[NSArray arrayWithObject:advanced]];
}
// The clock chosen in Clock format, as the panel shows it: 12 or 24 hours. The
// shell says what Automatic comes to. Without that, 0 leaves it to the locale.
- (int)clockHours {
    int format=number(state,@"clockFormat"), hours=number(state,@"clockHours");
    return format==1 ? 12 : format==2 ? 24 : (hours==12 || hours==24) ? hours : 0;
}
- (NSString *)zoneClock:(NSString *)zone {
    return [zone length] ? LMZoneClockIn(zone,[NSDate date],[[NSLocale currentLocale] localeIdentifier],[self clockHours]) : nil;
}
// "Central Time" for the zone in effect. A zone without an everyday name goes by its town.
- (NSString *)zoneName {
    NSString *zone=text(field(state,@"timeZone"),@"zone");
    if (![zone length]) return nil;
    return LMZoneName(zone,[[NSLocale currentLocale] localeIdentifier]) ?: LMZoneTown(zone);
}
// "Central Time · 10:05 AM": the zone in effect and the time there now.
- (NSString *)zoneSummary {
    NSString *name=[self zoneName], *clock=[self zoneClock:text(field(state,@"timeZone"),@"zone")];
    if (![name length]) return @"Unknown";
    return clock ? [NSString stringWithFormat:@"%@ · %@",name,clock] : name;
}
// What became of the last request to change the time zone.
- (NSString *)timeZoneNote {
    NSDictionary *info=field(state,@"timeZone");
    if (number(info,@"busy")) return @"Waiting for permission to change the time zone…";
    NSString *result=text(info,@"result"), *name=[self zoneName];
    if (![result length]) return @"";
    if ([result isEqual:@"changed"])
        return [name length] ? [NSString stringWithFormat:@"The time zone is now %@.",name] : @"The time zone was changed.";
    if ([result isEqual:@"invalid"]) return @"The time zone was not changed. This computer does not have that time zone.";
    NSString *still=[name length] ? [NSString stringWithFormat:@" It is still %@.",name] : @"";
    return [NSString stringWithFormat:@"The time zone was not changed.%@%@",still,
        refusalReason(result,@" The system’s time service did not answer. Try again.")];
}
- (void)timeZoneRow {
    NSDictionary *info=field(state,@"timeZone");
    if (!info) return;
    NSString *summary=[self zoneSummary];
    zoneValue=[[[LMPreferenceLabel alloc] initWithFrame:NSZeroRect] autorelease];
    [zoneValue setStringValue:summary]; [zoneValue setToolTip:summary];
    NSMutableArray *views=[NSMutableArray arrayWithObject:zoneValue];
    if (number(info,@"editable")) {
        NSButton *change=[self control:[SettingsObjectButton class] key:@"timeZone.change"];
        [change setTitle:@"Change…"]; [change setToolTip:@"Change time zone"];
        [change setEnabled:!number(info,@"busy")];
        [views addObject:change];
    }
    LMPreferenceRow *row=[form addRow:@"Time zone" controls:views];
    row->minimum=LMLayoutNavigationMin; row->gap=LMSpace4;
    if (!number(info,@"editable")) [self help:@"Use the host computer to change the time zone."];
    [self turnMinute];
}
// The row and the sheet show a clock, so they follow the minute while either is on show.
- (void)turnMinute {
    if (minute) return;
    NSTimeInterval now=[NSDate timeIntervalSinceReferenceDate];
    minute=[NSTimer scheduledTimerWithTimeInterval:60-fmod(now,60)+0.05 target:self
        selector:@selector(minuteTurned:) userInfo:nil repeats:NO];
}
- (void)minuteTurned:(NSTimer *)timer {
    minute=nil;
    LMReview *review=[LMReview activeIn:[self window]];
    BOOL asking=[review isKindOfClass:[LMOptionSheet class]];
    BOOL formats=asking && [[decision lastObject] isEqual:@"formats.set"];
    if (formats) [self formatsChosen:(LMOptionSheet *)review];
    else if (asking) [self zoneChosen:(LMOptionSheet *)review];
    if (formatsValue) {
        NSString *summary=[self formatsSummary];
        if (![[formatsValue stringValue] isEqual:summary]) {
            [formatsValue setStringValue:summary]; [formatsValue setToolTip:summary];
            [self layoutPanes];
        }
    }
    if (zoneValue) {
        NSString *summary=[self zoneSummary];
        if (![[zoneValue stringValue] isEqual:summary]) {
            [zoneValue setStringValue:summary]; [zoneValue setToolTip:summary];
            [self layoutPanes];
        }
    }
    if (zoneValue || formatsValue || asking) [self turnMinute];
    // A timer is not an input event. Tell the accessibility bridge the words changed.
    [[self window] update];
}
// The same question the installer asks: this country's zones first, then any town.
- (void)changeTimeZone {
    NSDictionary *info=field(state,@"timeZone");
    if (decision || sheet || pairingSheet || !number(info,@"editable") || number(info,@"busy")) return;
    NSString *zone=text(info,@"zone"), *locale=[[NSLocale currentLocale] localeIdentifier];
    if (!places) places=[[LMPlaces alloc] initWithTable:[NSString stringWithContentsOfFile:LMPlacesTable()
        encoding:NSUTF8StringEncoding error:NULL] ?: @"" locale:locale];
    NSString *country=[places countryOfZone:zone] ?: [[NSLocale currentLocale] objectForKey:NSLocaleCountryCode];
    LMOptionSheet *asked=[LMOptionSheet presentOptionsIn:[self window] header:0 title:@"Change Time Zone"
        explanation:@"Choose a time zone, or search for a town that keeps your time. Changing it may need an administrator’s password."
        name:@"Time zone" confirm:@"Change" target:self action:@selector(zoneAnswered:)];
    if (!asked) return;
    decision=[[NSArray alloc] initWithObjects:@"timeZone.set",nil];
    // The last sheet's picker may still be leaving the window. Its list goes with it.
    [zoneOptions release];
    zoneOptions=[[LMPlaceOptions alloc] initWithPlaces:places near:country];
    [asked setChoiceAction:@selector(zoneChosen:)];
    [[asked picker] setPlaceholder:@"Search for a town or city"
        empty:@"No towns match. Check the spelling, or try a larger town nearby that keeps the same time."];
    [zoneOptions supply:[asked picker] hint:@"Type the name of a town or city to find it."];
    [asked setCurrent:[zoneOptions optionForZone:zone]];
    [asked setTextScale:scale touch:[self byTouch] rightToLeft:rtl];
    [self zoneChosen:asked];
    [self turnMinute];
}
// Under the list: the zone a choice keeps and the time there. A town in the
// zone already in use changes nothing, and the line says so.
- (void)zoneChosen:(LMOptionSheet *)asked {
    LMOption *option=[asked selectedOption];
    NSString *zone=option ? LMPlaceZone(option->key) : nil, *clock=[self zoneClock:zone];
    if (!clock) { [asked setCaption:@""]; return; }
    BOOL same=[zone isEqual:text(field(state,@"timeZone"),@"zone")];
    [asked setChangesNothing:same];
    [asked setCaption:[NSString stringWithFormat:same ? @"%@ is the time zone in use. It’s %@ there now." :
        @"%@. It’s %@ there now.",option->terms,clock]];
}
- (void)zoneAnswered:(LMOptionSheet *)asked {
    NSString *zone=[asked confirmed] ? LMPlaceZone([asked selectedKey]) : nil;
    [decision release]; decision=nil;
    if ([zone length]) [self send:@"timeZone.set" value:zone from:asker];
}
// Formats: the country whose dates, times and numbers the account has. One
// decision and no password. See "Formats" in docs/hig/workflows.md. The shell
// keeps the choice (desktop/account_formats.py). The examples here are written
// by the kit from the table the installer reads, as every app writes them.
- (NSArray *)formatsOf:(NSString *)country {
    if (!formatRows) {
        NSString *path=[[LMPlacesTable() stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"formats.tsv"];
        NSString *table=[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
        NSMutableDictionary *rows=[NSMutableDictionary dictionary];
        for (NSString *line in [table componentsSeparatedByString:@"\n"]) {
            NSArray *fields=[line componentsSeparatedByString:@"\t"];
            if (![line hasPrefix:@"#"] && [fields count]==7) [rows setObject:fields forKey:[fields objectAtIndex:0]];
        }
        formatRows=[rows copy];
    }
    return [country length] ? [formatRows objectForKey:country] : nil;
}
- (NSDictionary *)countryNames {
    if (!places) places=[[LMPlaces alloc] initWithTable:[NSString stringWithContentsOfFile:LMPlacesTable()
        encoding:NSUTF8StringEncoding error:NULL] ?: @"" locale:[[NSLocale currentLocale] localeIdentifier]];
    return [places countryNames];
}
// "25/12/2026 · 14:05" for a row, and for the sheet the whole of what a country
// changes. A country the table does not have is written as the account is now.
- (NSString *)formatsExample:(NSString *)country whole:(BOOL)whole {
    NSArray *row=[self formatsOf:country];
    NSDictionary *info=field(state,@"formats");
    NSString *language=text(info,@"language");
    if (row) {
        // A column the table leaves to the language, and a language that writes its own dates and numbers.
        NSString *names[5];
        for (NSUInteger column=1; column<5; column++) {
            NSString *name=[row objectAtIndex:column];
            names[column]=[name isEqual:@"-"] || (column<3 && number(info,@"words")) ? language : name;
        }
        LMFormatsPreview(names[1],names[2],names[3],names[4]);
    }
    NSDate *now=[NSDate date];
    // The clock chosen in the row above, as the panel has it. Automatic is the country's own.
    int chosen=number(state,@"clockFormat");
    NSCalendarDate *day=LMFormatsDay(now,nil);
    NSString *clock=LMFormatClockOf(chosen==1 ? 12 : chosen==2 ? 24 : LMFormatsFor("LC_TIME")->hours,
        [day hourOfDay],[day minuteOfHour],-1);
    NSString *example;
    if (whole) {
        static NSString *const days[]={@"Sunday",@"Monday",@"Tuesday",@"Wednesday",@"Thursday",@"Friday",@"Saturday"};
        // Two lines, which is the room a sheet keeps under its list, also at 320 units.
        example=[NSString stringWithFormat:@"%@ · %@ · %@\nWeek starts %@ · %@ paper",LMFormatDateFigures(now,nil),clock,
            LMFormatNumber(1234.56,2),days[LMWeekStart()],LMPaperLetter() ? @"Letter" : @"A4"];
    } else example=[NSString stringWithFormat:@"%@ · %@",LMFormatDateFigures(now,nil),clock];
    if (row) LMFormatsEndPreview();
    return example;
}
// "United Kingdom · 25/12/2026 · 14:05": whose formats the account has, and what they look like now.
- (NSString *)formatsSummary {
    NSString *country=text(field(state,@"formats"),@"country"), *name=[[self countryNames] objectForKey:country];
    NSString *example=[self formatsExample:country whole:NO];
    return [name length] ? [NSString stringWithFormat:@"%@ · %@",name,example] : example;
}
// What the row says under itself: what it is for, then what became of the last change.
// See "What a row says" in docs/hig/controls.md. Only a change that did not happen is an error.
- (NSString *)formatsNote {
    NSDictionary *info=field(state,@"formats");
    if (number(info,@"busy")) return @"Getting other apps ready for the new formats…";
    NSString *result=text(info,@"result");
    if (![result length]) return @"How dates, times and numbers are written for you. The language stays the same.";
    if ([result isEqual:@"changed"])
        return @"Changed. Other apps, such as Firefox, follow the next time you open them.";
    if ([result isEqual:@"kept"])
        return @"Changed for the desktop and LumenStep’s apps. Other apps, such as Firefox, keep the formats they "
            @"had, because this computer could not get them ready.";
    return @"The formats were not changed. Try again.";
}
- (void)formatsRow {
    NSDictionary *info=field(state,@"formats");
    if (!info) return;
    NSString *summary=[self formatsSummary];
    formatsValue=[[[LMPreferenceLabel alloc] initWithFrame:NSZeroRect] autorelease];
    [formatsValue setStringValue:summary]; [formatsValue setToolTip:summary];
    NSButton *change=[self control:[SettingsObjectButton class] key:@"formats.change"];
    [change setTitle:@"Change…"]; [change setToolTip:@"Change formats"];
    [change setEnabled:!number(info,@"busy")];
    LMPreferenceRow *row=[form addRow:@"Formats" controls:[NSArray arrayWithObjects:formatsValue,change,nil]];
    row->minimum=LMLayoutNavigationMin; row->gap=LMSpace4;
    NSString *result=text(info,@"result");
    NSString *words=[self formatsNote];
    if ([form setNote:words error:[result length] && ![result isEqual:@"changed"] && ![result isEqual:@"kept"]
        && !number(info,@"busy") under:change key:@"formats.change"]) [placed addObject:words];
    [self turnMinute];
}
// One question: the country. The likely answers come first, the country in use and the one the
// clock is in, and then every country the installer knows, by name.
- (void)changeFormats {
    NSDictionary *info=field(state,@"formats");
    if (decision || sheet || pairingSheet || !info || number(info,@"busy")) return;
    NSDictionary *names=[self countryNames];
    NSString *inUse=text(info,@"country"), *here=[places countryOfZone:text(field(state,@"timeZone"),@"zone")];
    NSMutableArray *codes=[NSMutableArray array];
    if ([inUse length]) [codes addObject:inUse];
    if ([here length] && ![codes containsObject:here]) [codes addObject:here];
    for (NSString *code in [names keysSortedByValueUsingSelector:@selector(localizedCaseInsensitiveCompare:)])
        if (![codes containsObject:code]) [codes addObject:code];
    NSMutableArray *options=[NSMutableArray array];
    LMOption *current=nil;
    NSString *country=text(info,@"country");
    for (NSString *code in codes) {
        if (![self formatsOf:code] || ![names objectForKey:code]) continue;
        LMOption *option=[LMOption optionWithKey:code title:[names objectForKey:code] detail:nil];
        if ([code isEqual:country]) current=option;
        [options addObject:option];
    }
    LMOptionSheet *asked=[LMOptionSheet presentOptionsIn:[self window] header:0 title:@"Change Formats"
        explanation:@"Choose the country or region whose dates, times and numbers you are used to. The language stays "
            @"the same. Other apps, such as Firefox, follow the next time you open them."
        name:@"Country or region" confirm:@"Change" target:self action:@selector(formatsAnswered:)];
    if (!asked) return;
    decision=[[NSArray alloc] initWithObjects:@"formats.set",nil];
    // The last sheet's picker may still be leaving the window. Its list goes with it.
    [formatOptions release];
    formatOptions=[options copy];
    [asked setChoiceAction:@selector(formatsChosen:)];
    [[asked picker] setPlaceholder:@"Search for a country or region"
        empty:@"No countries match. Check the spelling, or choose a country nearby that writes dates the same way."];
    [[asked picker] setSource:self options:@selector(formatOptionsFor:) hint:nil];
    if (current) [asked setCurrent:current];
    [asked setTextScale:scale touch:[self byTouch] rightToLeft:rtl];
    [self formatsChosen:asked];
    [self turnMinute];
}
// What the sheet lists for what was typed, best first: "ja" is Jamaica and Japan before Azerbaijan,
// and "india" is India before the British Indian Ocean Territory. A name that begins with it, then
// one with a word that does, then one that has it anywhere. Nothing typed lists every country.
- (NSArray *)formatOptionsFor:(NSString *)typed {
    NSString *query=LMPlaceFold([typed stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]);
    if (![query length]) return formatOptions;
    NSString *inside=[@" " stringByAppendingString:query];
    NSMutableArray *begins=[NSMutableArray array], *words=[NSMutableArray array], *anywhere=[NSMutableArray array];
    for (LMOption *option in formatOptions) {
        NSString *name=LMPlaceFold(option->title);
        NSUInteger at=[name rangeOfString:query].location;
        if (at==NSNotFound) continue;
        [at==0 ? begins : [name rangeOfString:inside].location!=NSNotFound ? words : anywhere addObject:option];
    }
    [begins addObjectsFromArray:words];
    [begins addObjectsFromArray:anywhere];
    return begins;
}
// Under the list: what the highlighted country's dates, times and numbers look like now.
- (void)formatsChosen:(LMOptionSheet *)asked {
    LMOption *option=[asked selectedOption];
    [asked setCaption:option ? [self formatsExample:option->key whole:YES] : @""];
}
- (void)formatsAnswered:(LMOptionSheet *)asked {
    NSString *country=[asked confirmed] ? [asked selectedKey] : nil;
    [decision release]; decision=nil;
    if ([country length]) [self send:@"formats.set" value:country from:asker];
}
// A photo for the account, taken here. See "Take a photo" in docs/hig/workflows.md.
// The camera is open only while the sheet shows the live picture.
- (void)takePhoto {
    NSString *camera=cameraPath(state);
    if (decision || sheet || pairingSheet || ![camera length] || number(field(state,@"profile"),@"busy")) return;
    LMPhotoSheet *asked=[LMPhotoSheet presentPhotoIn:[self window] header:0 device:camera title:@"Take a Photo"
        explanation:@"Look at the camera. The picture shows you as a mirror would."
        take:@"Take Photo" use:@"Use Photo" retake:@"Retake"
        unsaved:@"The photo could not be saved. Take it again."
        target:self action:@selector(photoAnswered:)];
    if (!asked) return;
    decision=[[NSArray alloc] initWithObjects:@"user.photo",nil];
    [[asked cameraView] setName:@"Camera" starting:@"Starting the camera…" live:@"The camera is on"
        silent:@"No picture is arriving from the camera. If another app is using it, close that app."
        still:@"The photo you took"];
    [asked setPausedSentence:@"The camera is off. It turns off when this window can’t be seen or hasn’t been used for a few minutes."
        turnOn:@"Turn On Camera"];
    [asked setTextScale:scale touch:[self byTouch] rightToLeft:rtl];
    [asked start];
}
// The photo goes the way a chosen file does, and its file goes once the account has it.
- (void)photoAnswered:(LMPhotoSheet *)asked {
    NSString *photo=[asked photoPath];
    [decision release]; decision=nil;
    if ([photo length]) {
        [userGallery clearSelection];
        photoSent=1;
        [self send:@"user.photo" value:photo from:asker];
    }
    [self focusControl:[controls objectForKey:@"user.camera"] ?: [controls objectForKey:@"user.photo"]];
}
- (void)cropChosenPhoto:(NSString *)chosenPath {
    if (![chosenPath length]) return;
    [LMLoad open:chosenPath work:readPicture context:pictureIn([NSArray arrayWithObject:chosenPath],2048)
              in:[self window] target:self action:@selector(photoRead:)];
}
- (void)photoRead:(LMLoad *)load {
    if ([load isStopped]) return;
    NSImage *img=[load result];
    if (!decision && !sheet && !pairingSheet && img && [img size].width>0 && [img size].height>0) {
        LMPhotoSheet *asked=[LMPhotoSheet presentCropIn:[self window] header:0 image:img
            title:@"Adjust Profile Picture"
            explanation:@"Drag to reposition, or scroll to zoom."
            use:@"Use Picture" target:self action:@selector(photoAnswered:)];
        if (asked) {
            decision=[[NSArray alloc] initWithObjects:@"user.photo",nil];
            [asked setTextScale:scale touch:[self byTouch] rightToLeft:rtl];
            return;
        }
    }
    // Not one that can be framed here. The answer to this says why.
    [self send:@"user.photo" value:[load path] from:@"user.photo"];
}
- (void)placeRows {
    NSString *place=text(state,@"placeLabel");
    BOOL busy=number(state,@"placeBusy");
    if (placeSeen && ![placeSeen isEqual:place]) {
        editingPlace=NO;
        [draft removeObjectForKey:@"placeName"];
        [[controls objectForKey:@"place.name"] setStringValue:@""];
    }
    [placeSeen autorelease]; placeSeen=[place copy];
    [self heading:@"My Place"];
    if ([place length] && !editingPlace) {
        NSButton *change=[self control:[SettingsObjectButton class] key:@"place.change"];
        [change setTitle:@"Change…"];
        [change setToolTip:@"Change My place"];
        LMPreferenceRow *row=[form addRow:place controls:[NSArray arrayWithObject:change]];
        row->hugControls=YES;
        [row setDetail:@"Used by Weather and other widgets you allow."];
        [self buttons:[NSArray arrayWithObject:[self button:@"Remove My Place" key:@"place.clear"]]];
        return;
    }
    NSTextField *town=[self input:text(draft,@"placeName") key:@"place.name"];
    [(LMLabeledField *)town setLeadingIcon:LMIconGlobe];
    [[town cell] setPlaceholderString:@"Such as Springfield, IL"];
    [town setToolTip:@"Town or city for My place"];
    NSButton *set=[self button:busy ? @"Looking Up…" : [place length] ? @"Change" : @"Set" key:@"place.set"];
    [set setToolTip:[place length] ? @"Change My place" : @"Set My place"];
    [set setEnabled:!busy];
    LMPreferenceRow *row=[form addRow:[place length] ? @"Change to" : @"Town or city" controls:[NSArray arrayWithObjects:town,set,nil]];
    [row setDetail:@"For local weather. Open-Meteo looks it up, and only the rough area is kept."];
    row->gap=LMSpace4;
    if ([place length]) {
        NSButton *cancel=[self button:@"Cancel" key:@"place.cancel"];
        [cancel setEnabled:!busy];
        [self buttons:[NSArray arrayWithObject:cancel]];
    }
}
- (void)privacyPage {
    NSDictionary *recent=field(state,@"recent");
    if (recent) {
        [self heading:@"Recent Files"];
        [self check:@"Remember recently used files"
             detail:@"Turning this off clears recent file history in Files, Editor and the Dock."
                key:@"recent.enabled" on:number(recent,@"enabled")];

        NSArray *retention=field(recent,@"retention");
        NSMutableArray *choices=[NSMutableArray arrayWithCapacity:[retention count]];
        for (NSNumber *days in retention) {
            int count=[days intValue];
            [choices addObject:count==0 ? @"Forever" : count==1 ? @"1 day" :
                [NSString stringWithFormat:@"%d days",count]];
        }
        NSUInteger index=[retention indexOfObject:field(recent,@"days")];
        [self choice:@"Keep history for"
              detail:[NSString stringWithFormat:@"Keeps up to %d files in history. Shortening removes older entries.",number(recent,@"limit")]
                 key:@"recent.days" items:choices index:index==NSNotFound ? -1 : (int)index];
        [self buttons:[NSArray arrayWithObject:[self button:@"Clear Recent Files…" key:@"recent.clear"]]];

        [self heading:@"Excluded Folders"];
        [self help:@"Files in excluded folders and their subfolders stay out of history and the search index."];
        [self buttons:[NSArray arrayWithObject:[self button:@"Add Excluded Folder…" key:@"recent.add"]]];
        for (NSString *path in field(recent,@"excluded")) {
            NSString *key=[@"recent.remove." stringByAppendingString:path];
            SettingsObjectButton *remove=[self control:[SettingsObjectButton class] key:key];
            [remove setTitle:@"Remove"];
            [remove setToolTip:[NSString stringWithFormat:@"Remove %@ from excluded folders",path]];
            LMPreferenceRow *er=[form addRow:[path stringByAbbreviatingWithTildeInPath] controls:[NSArray arrayWithObject:remove]];
            er->hugControls=YES;
            er->gap=LMSpace4;
        }
    } else {
        [self help:@"Recent file history is unavailable."];
    }

    NSArray *demo=field(state,@"demo");
    [self heading:@"Screen Recordings (Demo Mode)"];
    [self help:@"Choose what can appear when you turn on Demo Mode for a recording."];
    [self check:@"Notification history" detail:@"Senders, subjects and message previews in the notification list"
            key:@"demo.history" on:[demo containsObject:@"history"]];
    [self check:@"Incoming notification banners" detail:@"Incoming alert banners and app names in the top panel"
            key:@"demo.banners" on:[demo containsObject:@"banners"]];
    [self check:@"Lumen dashboards" detail:@"Live system, app and device details in the Lumen console"
            key:@"demo.dashboards" on:[demo containsObject:@"dashboards"]];
    [self check:@"Window titles" detail:@"File and web page titles in the window switcher"
            key:@"demo.titles" on:[demo containsObject:@"titles"]];
    [self check:@"Assistant conversations" detail:@"Threads, messages, drafts and attachments in Assistant"
            key:@"demo.assistant" on:[demo containsObject:@"assistant"]];
    [self check:@"Personal widgets" detail:@"Notes, calendar events and personal cards on the desktop"
            key:@"demo.widgets" on:[demo containsObject:@"widgets"]];

    NSDictionary *crashes=field(state,@"crashReports");
    NSDictionary *pulse=field(state,@"usagePulse");
    if (crashes || pulse) {
        [self heading:@"Diagnostics & Crash Reports"];
        if (crashes) {
            [self check:@"Automatic crash reports"
                 detail:@"Sends crash stack traces and a 10% sample of desktop timing to the LumenStep project through Sentry. File paths, document names and account details are removed first."
                    key:@"crashReports.enabled" on:number(crashes,@"enabled")];
            if ([text(crashes,@"preview") length]) {
                [self buttons:[NSArray arrayWithObject:[self button:@"Review What Is Sent…" key:@"crashReports.review"]]];
            }
        }
        if (pulse) {
            [self check:@"Weekly usage summary"
                 detail:@"Sends weekly bundled app counts and display settings to the LumenStep project. Includes no persistent ID, filenames or personal data."
                    key:@"usagePulse.enabled" on:number(pulse,@"enabled")];
            if ([text(pulse,@"preview") length]) {
                NSButton *reviewBtn=[self button:@"Review Weekly Summary…" key:@"usagePulse.review"];
                [reviewBtn setAction:@selector(reviewUsagePulse:)];
                [self buttons:[NSArray arrayWithObject:reviewBtn]];
            }
        }
    }
}
- (void)reviewCrashReports {
    NSString *words=text(field(state,@"crashReports"),@"preview");
    if (decision || sheet || pairingSheet || ![words length]) return;
    LMReview *asked=[LMReview presentIn:[self window] header:0 title:@"What Crash Reports Include"
        explanation:@"When automatic crash reports are on, LumenStep sends only technical crash traces and occasional timing samples like this one through Sentry. Your files, account name and computer name are never included."
        confirm:nil target:self action:@selector(crashReportsPreviewClosed:)];
    if (!asked) return;
    decision=[[NSArray alloc] initWithObjects:@"crashReports.review",nil];
    [asked setDocument:words];
    [asked setTextScale:scale touch:[self byTouch] rightToLeft:rtl];
}
- (void)reviewUsagePulse:(id)sender {
    (void)sender;
    [asker autorelease]; asker=[@"usagePulse.review" copy];
    [answered release]; answered=nil;
    NSString *words=text(field(state,@"usagePulse"),@"preview");
    if (decision || sheet || pairingSheet || ![words length]) return;
    LMReview *asked=[LMReview presentIn:[self window] header:0 title:@"What Weekly Summaries Include"
        explanation:@"When weekly usage summaries are on, LumenStep sends one weekly summary like this to the LumenStep project. No persistent ID, filenames, account name or computer name are ever included."
        confirm:nil target:self action:@selector(crashReportsPreviewClosed:)];
    if (!asked) return;
    decision=[[NSArray alloc] initWithObjects:@"usagePulse.review",nil];
    [asked setDocument:words];
    [asked setTextScale:scale touch:[self byTouch] rightToLeft:rtl];
}
- (void)crashReportsPreviewClosed:(LMReview *)asked {
    (void)asked;
    [decision release]; decision=nil;
}
- (void)castingPage {
    NSDictionary *info=field(state,@"casting");
    BOOL enabled=number(info,@"enabled");
    BOOL isolated=number(info,@"isolated");
    BOOL scanning=number(info,@"scanning");
    if (isolated) {
        [self help:@"Preview and demo sessions keep Casting offline and isolated from your local network."];
    }

    NSDictionary *sess=field(info,@"session");
    NSString *sState=text(sess,@"state");
    if ([sState isEqual:@"connecting"] || [sState isEqual:@"pairing"] || [sState isEqual:@"casting"]) {
        [self heading:[sState isEqual:@"casting"] ? @"Now Casting" : @"Connecting"];
        NSString *sLabel=[NSString stringWithFormat:@"%@ · %@",text(sess,@"targetName"),
            [text(sess,@"status") length] ? text(sess,@"status") : @"Casting"];
        NSMutableArray *btns=[NSMutableArray array];
        if ([text(sess,@"sourceMode") isEqual:@"media"]) {
            [btns addObject:[self button:number(sess,@"paused") ? @"Play" : @"Pause" key:@"casting.playPause"]];
        }
        [btns addObject:[self button:[sState isEqual:@"casting"] ? @"Stop Casting" : @"Cancel" key:@"casting.stop"]];
        LMPreferenceRow *sr=[form addRow:sLabel controls:btns];
        sr->gap=LMSpace4; sr->hugControls=YES;
    }

    [self heading:@"TVs and Speakers"];
    NSButton *scanBtn=[self button:scanning ? @"Searching…" : @"Search for TVs" key:@"casting.scan"];
    [scanBtn setEnabled:enabled && !scanning];
    [self buttons:[NSArray arrayWithObject:scanBtn]];
    NSArray *devs=field(info,@"devices");
    if (![devs count]) {
        [self help:scanning ? @"Looking for TVs and speakers…" : @"Turn on your TV and connect it to the same Wi-Fi as this computer. It needs Google Cast, AirPlay 2 or Miracast built in."];
    } else {
        for (NSDictionary *dev in devs) {
            NSString *tid=text(dev,@"id");
            BOOL online=number(dev,@"online");
            BOOL active=number(dev,@"active");
            BOOL paired=number(dev,@"paired");
            BOOL pairing=number(dev,@"pairing");
            BOOL isAirPlay=[text(dev,@"protocol") isEqual:@"airplay2"];
            NSString *sub=castDeviceWords(dev,devs);
            if (active) sub=[NSString stringWithFormat:@"%@ · %@",sub,[text(sess,@"status") length] ? text(sess,@"status") : @"Casting"];
            else if (pairing) sub=[NSString stringWithFormat:@"%@ · Pairing…",sub];
            else if (!online) sub=[NSString stringWithFormat:@"%@ · Offline",sub];
            else if (paired) sub=[NSString stringWithFormat:@"%@ · Paired",sub];
            NSMutableDictionary *rowDict=[NSMutableDictionary dictionaryWithDictionary:dev];
            [rowDict setObject:[NSNumber numberWithBool:active] forKey:@"connected"];
            [rowDict setObject:[NSNumber numberWithBool:pairing] forKey:@"connecting"];
            [rowDict setObject:sub forKey:@"subtitle"];
            [rowDict setObject:[text(dev,@"kind") length] ? text(dev,@"kind") : @"tv" forKey:@"category"];
            NSButton *pBtn=active
                ? [self button:[sState isEqual:@"casting"] ? @"Stop" : @"Cancel" key:@"casting.stop.device"]
                : [self button:@"Cast" key:[@"casting.cast." stringByAppendingString:tid]];
            [pBtn setEnabled:enabled && (active || online)];
            NSButton *sBtn=nil;
            if (pairing) {
                sBtn=[self button:@"Cancel" key:@"casting.pairCancel"];
            } else if (paired || number(dev,@"manual")) {
                sBtn=[self button:@"Forget…" key:[@"casting.forget." stringByAppendingString:tid]];
            } else if (isAirPlay && online && !active && number(dev,@"requiresPin")) {
                sBtn=[self button:@"Pair" key:[@"casting.pair." stringByAppendingString:tid]];
            }
            NSString *rowKey=[@"cast.row." stringByAppendingString:tid];
            BluetoothDeviceRow *rowView=[controls objectForKey:rowKey];
            if (![rowView isKindOfClass:[BluetoothDeviceRow class]])
                rowView=[[[BluetoothDeviceRow alloc] initWithFrame:NSZeroRect] autorelease];
            [nextControls setObject:rowView forKey:rowKey];
            [rowView configure:rowDict primary:pBtn secondary:sBtn nearby:NO scale:scale rtl:rtl];
            LMPreferenceRow *row=[form addRow:nil controls:[NSArray arrayWithObject:rowView]];
            row->ungrouped=YES;
            row->gap=LMSpace2;
            [cardRows addObject:row];
        }
    }

    [self heading:@"When You Cast"];
    [self choice:@"Start with" key:@"casting.defaultSource"
           items:words(@"Screen|Window|Audio") index:number(info,@"defaultSourceIndex")];
    [self check:@"Include computer audio" detail:@"What you hear on this computer plays on the TV too."
            key:@"casting.includeAudio" on:number(info,@"includeAudio")];
    [self check:@"Mute this computer while casting" key:@"casting.muteLocal" on:number(info,@"muteLocal")];
    [self choice:@"Picture quality" detail:@"Choose a lower one if the picture stutters." key:@"casting.quality"
           items:words(@"Smoothest (1080p, 60 fps)|Standard (1080p, 30 fps)|For slower Wi-Fi (720p, 30 fps)") index:number(info,@"qualityIndex")];

    [self heading:@"TV Not Listed?"];
    NSTextField *addrField=[self input:text(draft,@"castAddress") key:@"casting.address"];
    [(LMLabeledField *)addrField setLeadingIcon:LMIconCast];
    [[addrField cell] setPlaceholderString:@"192.168.1.45"];
    NSButton *addBtn=[self button:@"Add" key:@"casting.addAddress"];
    [addBtn setEnabled:enabled];
    LMPreferenceRow *arow=[form addRow:@"TV address" controls:[NSArray arrayWithObjects:addrField,addBtn,nil]];
    [arow setDetail:@"The IP address in the TV’s own network settings."];
    arow->gap=LMSpace4;
}
- (void)continuityPage {
    NSDictionary *cont=field(state,@"continuity");
    BOOL enabled=number(cont,@"enabled");
    BOOL scanning=number(cont,@"scanning");
    [self check:@"Connect a phone"
         detail:number(cont,@"isolated") ? @"Preview and demo sessions keep Continuity away from personal devices."
                         : @"Send files to an Android phone or tablet, browse the files on it and see its battery. Uses KDE Connect on both."
            key:@"continuity.enabled" on:enabled];
    NSString *service=text(cont,@"service");
    if (!enabled && !number(cont,@"isolated") && [service isEqual:@"kept"]) {
        [self help:@"KDE Connect is still running because another app or desktop started it. Paired phones can still share the clipboard and control music here."];
        [self buttons:[NSArray arrayWithObject:[self button:@"Stop KDE Connect" key:@"continuity.stopKDEConnect"]]];
    }
    if (!enabled || number(cont,@"isolated")) return;

    if ([service isEqual:@"missing"]) {
        [self help:@"KDE Connect isn’t installed on this computer. Install it from Store, and the KDE Connect app on your phone."];
        [self buttons:[NSArray arrayWithObject:[self button:@"Open in Store" key:@"continuity.install"]]];
        return;
    }
    if ([service isEqual:@"silent"]) {
        [self help:@"KDE Connect isn’t answering. Try again, or sign out and back in."];
        [self buttons:[NSArray arrayWithObject:[self button:scanning ? @"Trying…" : @"Try Again" key:@"continuity.scan"]]];
        return;
    }

    NSDictionary *latestDrop=field(cont,@"latestDrop");
    NSArray *intakeActions=field(latestDrop,@"intake_actions");
    if ([latestDrop count] && [intakeActions count]) {
        [self heading:@"Last Received"];
        NSString *oid=text(latestDrop,@"offer_id");
        NSString *label=[NSString stringWithFormat:@"%@ · From %@ (%@)",
            text(latestDrop,@"filename"),text(latestDrop,@"source_name"),text(latestDrop,@"sizeLabel")];
        NSMutableArray *intakeBtns=[NSMutableArray array];
        for (NSDictionary *act in intakeActions) {
            NSString *aid=text(act,@"action");
            NSString *alabel=text(act,@"label");
            if (![aid length] || ![alabel length]) continue;
            NSString *bKey=[NSString stringWithFormat:@"continuity.drop.intake.%@|%@",oid,aid];
            [intakeBtns addObject:[self button:alabel key:bKey]];
        }
        if ([intakeBtns count]) {
            LMPreferenceRow *r=[form addRow:label controls:intakeBtns];
            r->gap=LMSpace4; r->stacked=YES; r->hugControls=YES;
        }
    }

    [self heading:@"Paired Phones"];
    NSArray *paired=field(cont,@"pairedDevices");
    if (![paired count]) {
        [self help:@"No phone is paired yet. Open KDE Connect on your phone, on the same network, then choose Pair below."];
    } else {
        for (NSDictionary *dev in paired) {
            NSString *devId=text(dev,@"id");
            BOOL online=number(dev,@"online");
            BOOL mounted=number(dev,@"storageMounted"), opening=number(dev,@"storageBusy");
            NSString *netType=text(dev,@"networkType");
            NSString *subText=online ?
                (mounted ? ([netType length] ? [NSString stringWithFormat:@"Nearby · %@ · In Files",netType] : @"Nearby · In Files")
                         : ([netType length] ? [NSString stringWithFormat:@"Nearby · %@",netType] : @"Nearby"))
                : @"Away. Unlock it and join the same network.";
            NSMutableDictionary *rowDict=[NSMutableDictionary dictionaryWithDictionary:dev];
            [rowDict setObject:[NSNumber numberWithBool:online] forKey:@"connected"];
            [rowDict setObject:[NSNumber numberWithBool:opening] forKey:@"connecting"];
            [rowDict setObject:subText forKey:@"subtitle"];
            NSString *sKey=[@"continuity.storage." stringByAppendingString:devId];
            NSString *uKey=[@"continuity.unpair." stringByAppendingString:devId];
            NSButton *sBtn=[self button:mounted ? @"Close Files" : @"Open Files" key:sKey];
            [sBtn setEnabled:!opening && (online || mounted)];
            NSButton *uBtn=[self button:@"Unpair…" key:uKey];
            [sBtn setToolTip:[NSString stringWithFormat:mounted ? @"Close the files on %@" : @"Show the files on %@ in Files",text(dev,@"name")]];
            [uBtn setToolTip:[NSString stringWithFormat:@"Unpair %@",text(dev,@"name")]];
            NSString *rowKey=[@"cont.row." stringByAppendingString:devId];
            BluetoothDeviceRow *rowView=[controls objectForKey:rowKey];
            if (![rowView isKindOfClass:[BluetoothDeviceRow class]])
                rowView=[[[BluetoothDeviceRow alloc] initWithFrame:NSZeroRect] autorelease];
            [nextControls setObject:rowView forKey:rowKey];
            [rowView configure:rowDict primary:sBtn secondary:uBtn nearby:NO scale:scale rtl:rtl];
            LMPreferenceRow *row=[form addRow:nil controls:[NSArray arrayWithObject:rowView]];
            row->ungrouped=YES;
            row->gap=LMSpace2;
            [cardRows addObject:row];
        }
    }

    [self heading:@"Nearby Phones"];
    NSButton *scanBtn=[self button:scanning ? @"Looking…" : @"Look Again" key:@"continuity.scan"];
    [scanBtn setEnabled:!scanning];
    [self buttons:[NSArray arrayWithObject:scanBtn]];
    NSArray *nearby=field(cont,@"nearbyDevices");
    if (![nearby count])
        [self help:scanning ? @"Looking for phones with KDE Connect open…"
                            : [paired count] ? @"No other phone is nearby. Open KDE Connect on the phone and join the same network."
                                             : @"No phone is nearby. Open KDE Connect on the phone and join the same network."];
    for (NSDictionary *dev in nearby) {
        NSString *devId=text(dev,@"id"), *code=text(dev,@"code");
        BOOL waiting=number(dev,@"waiting");
        NSButton *pBtn=[self button:waiting ? @"Cancel" : @"Pair"
            key:[waiting ? @"continuity.pair.cancel." : @"continuity.pair." stringByAppendingString:devId]];
        [pBtn setToolTip:[NSString stringWithFormat:waiting ? @"Stop pairing with %@" : @"Pair with %@",text(dev,@"name")]];
        NSString *rowKey=[@"cont.nearby." stringByAppendingString:devId];
        BluetoothDeviceRow *rowView=[controls objectForKey:rowKey];
        if (![rowView isKindOfClass:[BluetoothDeviceRow class]])
            rowView=[[[BluetoothDeviceRow alloc] initWithFrame:NSZeroRect] autorelease];
        [nextControls setObject:rowView forKey:rowKey];
        NSMutableDictionary *rowDict=[NSMutableDictionary dictionaryWithDictionary:dev];
        if (waiting) [rowDict setObject:[code length] ? [NSString stringWithFormat:@"Accept on the phone if it shows %@",code]
                                                      : @"Asking the phone…" forKey:@"subtitle"];
        [rowView configure:rowDict primary:pBtn secondary:nil nearby:YES scale:scale rtl:rtl];
        LMPreferenceRow *row=[form addRow:nil controls:[NSArray arrayWithObject:rowView]];
        row->ungrouped=YES;
        row->gap=LMSpace2;
        [cardRows addObject:row];
    }
}
- (void)assistantRow:(NSDictionary *)pr primary:(NSButton *)pBtn secondary:(NSButton *)sBtn {
    NSString *rowKey=[@"assistant.row." stringByAppendingString:text(pr,@"id")];
    AssistantAccountRow *rowView=[controls objectForKey:rowKey];
    if (![rowView isKindOfClass:[AssistantAccountRow class]])
        rowView=[[[AssistantAccountRow alloc] initWithFrame:NSZeroRect] autorelease];
    [nextControls setObject:rowView forKey:rowKey];
    [rowView configure:pr primary:pBtn secondary:sBtn scale:scale rtl:rtl];
    LMPreferenceRow *row=[form addRow:nil controls:[NSArray arrayWithObject:rowView]];
    row->ungrouped=YES;
    row->gap=LMSpace2;
    [cardRows addObject:row];
}

- (NSButton *)modelButton:(NSString *)title item:(NSDictionary *)item secondary:(BOOL)secondary {
    NSString *key=[(secondary ? @"modelAlt." : @"model.") stringByAppendingString:text(item,@"id")];
    NSButton *button=[self control:[SettingsObjectButton class] key:key];
    [button setTitle:title];
    [button setToolTip:[NSString stringWithFormat:@"%@ %@",[title stringByReplacingOccurrencesOfString:@"…" withString:@""],text(item,@"name")]];
    return button;
}
- (void)modelRow:(NSDictionary *)item detail:(NSString *)subtitle badge:(NSString *)badge ready:(BOOL)ready
         primary:(NSButton *)main secondary:(NSButton *)other {
    NSDictionary *row=[NSDictionary dictionaryWithObjectsAndKeys:text(item,@"id"),@"id",text(item,@"name"),@"name",
        subtitle,@"summarySubtitle",badge,@"badge",badge,@"statusLabel",[NSNumber numberWithBool:ready],@"ready",nil];
    [self assistantRow:row primary:main secondary:other];
}
- (LMDisclosureRow *)disclosureRow:(NSString *)title trailing:(NSString *)trailing
                               key:(NSString *)key expanded:(BOOL)open {
    LMPalette p=LMPaletteCurrent();
    LMDisclosureRow *disc=[self control:[LMDisclosureRow class] key:key];
    [disc setTextScale:scale];
    [disc setSymbol:-1 ink:nil];
    [disc setExpanded:open];
    [disc setSpoken:title help:title];
    NSDictionary *labelAttrs=[NSDictionary dictionaryWithObjectsAndKeys:
        LMFont(LMTypeCaptionSize*scale,YES),NSFontAttributeName,
        LMRawColor(p.ink),NSForegroundColorAttributeName,nil];
    NSAttributedString *labelStr=[[[NSAttributedString alloc] initWithString:title attributes:labelAttrs] autorelease];
    NSAttributedString *trailStr=nil;
    if ([trailing length]) {
        NSDictionary *trailAttrs=[NSDictionary dictionaryWithObjectsAndKeys:
            LMFont(LMTypeCaptionSize*scale,NO),NSFontAttributeName,
            LMRawColor(p.muted),NSForegroundColorAttributeName,nil];
        trailStr=[[[NSAttributedString alloc] initWithString:trailing attributes:trailAttrs] autorelease];
    }
    [disc setLabel:labelStr suffix:nil trailing:trailStr];
    LMPreferenceRow *row=[form addRow:nil controls:[NSArray arrayWithObject:disc]];
    row->ungrouped=YES;
    row->height=[disc rowHeight];
    row->gap=LMSpace2;
    return disc;
}
- (void)localModelRow:(NSDictionary *)model info:(NSDictionary *)info {
    BOOL available=number(info,@"available"), busy=number(info,@"busy"), companion=number(model,@"companion");
    NSString *modelId=text(model,@"id");
    NSString *active=text(info,@"active");
    BOOL installed=number(model,@"installed"), partial=number(model,@"partial");
    BOOL working=[modelId isEqual:active], queued=number(model,@"queued"), terms=[text(model,@"terms") length]>0;
    NSArray *benchmarks=field(model,@"benchmarks");
    BOOL measured=[benchmarks isKindOfClass:[NSArray class]] && [benchmarks count]>0;
    NSString *label=(working || queued) ? @"Cancel"
        : installed ? (companion ? @"Remove…" : (measured ? @"Open in Assistant" : @"Optimize"))
        : partial ? (terms ? @"Resume…" : @"Resume")
        : terms ? @"Download…" : @"Download";
    NSButton *main=[self modelButton:label item:model secondary:NO];
    BOOL canDownload=available && !number(model,@"unavailable");
    BOOL canAct=(working || queued)
        || (installed ? (companion ? (!busy && ![active length])
                         : (measured ? available : (canDownload && !busy && ![active length])))
            : canDownload);
    [main setEnabled:canAct];
    NSButton *remove=nil;
    if (((installed && !companion) || partial) && !working && !queued) {
        remove=[self modelButton:@"Remove…" item:model secondary:YES];
        [remove setEnabled:!busy && ![active length]];
    }
    NSString *subtitle=[NSString stringWithFormat:@"%@ · %@",text(model,@"size"),text(model,@"detail")];
    NSUInteger progress=MIN(100,MAX(0,floor([field(info,@"progress") doubleValue]*100)));
    NSString *badge=installed ? ([modelId isEqual:text(info,@"defaultModel")] ? @"Installed · Default" : @"Installed")
        : queued ? @"Queued"
        : partial ? @"Paused"
        : number(model,@"recommended") ? @"Recommended" : @"";
    if (working) badge=installed && !companion ? @"Optimizing…" : pct(progress);
    [self modelRow:model detail:subtitle badge:badge ready:installed primary:main secondary:remove];
    if (!companion) {
        NSString *fit=text(model,@"fit"), *guidance=text(model,@"guidance");
        NSString *topSpeed=text(model,@"topSpeed"), *caps=text(model,@"capabilities");
        NSInteger ctxTokens=number(model,@"contextTokens");
        NSString *ctxText=ctxTokens>4096 ? [NSString stringWithFormat:@"%ldK context",(long)(ctxTokens/1024)] : @"";
        if (installed && [topSpeed length] && ![fit isEqual:@"Demanding"]) {
            NSMutableArray *parts=[NSMutableArray array];
            if ([fit length]) [parts addObject:fit];
            [parts addObject:topSpeed];
            if ([caps length]) [parts addObject:caps];
            if ([ctxText length]) [parts addObject:ctxText];
            [self help:[parts componentsJoinedByString:@" · "]];
        } else {
            NSMutableArray *parts=[NSMutableArray array];
            if ([fit length]) [parts addObject:fit];
            if (![fit isEqual:@"Demanding"]) {
                if ([caps length]) [parts addObject:caps];
                if ([ctxText length]) [parts addObject:ctxText];
            }
            if ([guidance length]) [parts addObject:guidance];
            if ([parts count]) [self help:[parts componentsJoinedByString:@" · "]];
        }
        if (measured) {
            BOOL open=[openModelDetails containsObject:modelId];
            NSString *detKey=[@"model.details." stringByAppendingString:modelId];
            [self disclosureRow:@"Processor details" trailing:[topSpeed length] ? topSpeed : nil key:detKey expanded:open];
            if (open) {
                for (id result in benchmarks)
                    if ([result isKindOfClass:[NSString class]] && [result length]) [self help:result];
                NSButton *reopt=[self button:@"Optimize Again" key:[@"model.reoptimize." stringByAppendingString:modelId]];
                [reopt setEnabled:available && !busy && ![active length]];
                [reopt setToolTip:[NSString stringWithFormat:@"Compare processors again for %@",text(model,@"name")]];
                [self buttons:[NSArray arrayWithObject:reopt]];
            }
        }
    }
    if (working) {
        LMProgress *bar=[controls objectForKey:@"modelProgress"];
        if (!bar) bar=[[[LMProgress alloc] initWithFrame:NSZeroRect] autorelease];
        [nextControls setObject:bar forKey:@"modelProgress"];
        [bar setCompleted:progress total:100 label:text(model,@"name")];
        [form addRow:nil controls:[NSArray arrayWithObject:bar]]->height=LMSizeProgressHeight;
    }
}
- (void)localPerformanceRow:(NSDictionary *)info {
    NSArray *performanceIDs=words(@"automatic|performance|balanced|battery|gpu-free");
    NSArray *performanceNames=words(@"Automatic|Best Performance|Balanced|Best Battery Life|Keep GPU Free");
    NSUInteger performanceIndex=[performanceIDs indexOfObject:text(info,@"performance")];
    NSArray *guides=words(@"Adapts to power, memory and graphics use.|Favors faster replies once loaded. Battery Saver still favors the CPU.|Favors lower graphics memory use when response times are close.|Favors the CPU to avoid waking graphics hardware.|Uses only the CPU for local requests.");
    NSPopUpButton *performance=[self choice:@"Local Model Performance"
        detail:[guides objectAtIndex:performanceIndex==NSNotFound ? 0 : performanceIndex]
           key:@"localPerformance"
         items:performanceNames index:performanceIndex==NSNotFound ? 0 : (int)performanceIndex];
    for (NSUInteger i=0;i<[performanceIDs count];i++) [[performance itemAtIndex:i] setRepresentedObject:[performanceIDs objectAtIndex:i]];
}
- (void)hfBrowserPage:(NSDictionary *)localInfo {
    NSDictionary *hf=field(state,@"hfBrowser");
    BOOL busy=number(hf,@"busy");
    NSString *err=text(hf,@"error");
    NSString *active=text(localInfo,@"active");
    [self buttons:[NSArray arrayWithObject:[self button:@"‹ On-Device Models" key:@"hf.back"]]];
    [self heading:@"Browse Hugging Face"];
    [self help:@"Search conversational GGUF models or paste a Hugging Face repository link. Downloaded models run offline in LumenStep’s sandbox."];

    NSString *queryVal=[draft objectForKey:@"hfQuery"] ?: text(hf,@"query");
    hfSearchField=[self input:queryVal key:@"hf.query"];
    [[hfSearchField cell] setPlaceholderString:@"Search models or paste owner/repo"];
    NSButton *searchBtn=[self button:@"Search" key:@"hf.search"];
    [searchBtn setEnabled:!busy];
    LMPreferenceRow *sRow=[form addRow:nil controls:[NSArray arrayWithObjects:hfSearchField,searchBtn,nil]];
    sRow->ungrouped=YES; sRow->gap=LMSpace2;

    NSArray *modes=words(@"fit|vision|tools|all");
    NSUInteger modeIdx=[modes indexOfObject:hfFilter ?: @"fit"];
    if (modeIdx==NSNotFound) modeIdx=0;
    [hfFilterTabs setSegmentFont:LMFont(LMTypeLabelSize*scale,NO)];
    [hfFilterTabs setSelectedIndex:(NSInteger)modeIdx];
    [nextControls setObject:hfFilterTabs forKey:@"hf.filter"];
    if ([hfFilterTabs selectedButton]) [order addObject:[hfFilterTabs selectedButton]];
    LMPreferenceRow *fRow=[form addRow:nil controls:[NSArray arrayWithObject:hfFilterTabs]];
    fRow->ungrouped=YES; fRow->height=MAX(36.0,round(36.0*scale)); fRow->gap=LMSpace3;

    if (busy) {
        [self help:@"Searching Hugging Face…"];
        return;
    }
    if ([err length]) {
        [self help:err];
        return;
    }
    NSArray *allResults=field(hf,@"results");
    BOOL singleDirect=[allResults count]==1;
    NSMutableArray *shown=[NSMutableArray array];
    for (NSDictionary *repo in allResults) {
        BOOL compat=number(repo,@"compatible");
        NSArray *quants=field(repo,@"quants");
        NSString *chosenID=[hfSelectedQuant objectForKey:text(repo,@"repoId")] ?: text(repo,@"defaultQuant");
        NSDictionary *quant=nil;
        for (NSDictionary *q in quants)
            if ([text(q,@"id") isEqual:chosenID]) { quant=q; break; }
        if (!quant) quant=[quants firstObject];
        if ([hfFilter isEqual:@"fit"]) {
            if (!(singleDirect && !compat) && !(compat && quant && number(quant,@"fits"))) continue;
        } else if ([hfFilter isEqual:@"vision"]) {
            if (!(compat && number(repo,@"vision"))) continue;
        } else if ([hfFilter isEqual:@"tools"]) {
            if (!(compat && number(repo,@"tools"))) continue;
        }
        [shown addObject:[NSDictionary dictionaryWithObjectsAndKeys:repo,@"repo",quant ?: [NSDictionary dictionary],@"quant",nil]];
    }
    if (![shown count]) {
        [self help:number(hf,@"searched")
            ? @"No matching compatible GGUF models found. Try another search term or switch to All Compatible."
            : @"Enter a search term or paste a Hugging Face repository address, then choose Search."];
        return;
    }
    for (NSDictionary *entry in shown) {
        NSDictionary *repo=[entry objectForKey:@"repo"];
        NSDictionary *quant=[entry objectForKey:@"quant"];
        NSString *repoId=text(repo,@"repoId");
        BOOL compat=number(repo,@"compatible");
        NSString *modelId=text(quant,@"modelId");
        BOOL isInstalled=NO, isMeasured=NO, isActive=NO, isQueued=NO;
        if ([modelId length]) {
            for (NSDictionary *m in field(localInfo,@"models")) {
                if (![text(m,@"id") isEqual:modelId]) continue;
                isInstalled=number(m,@"installed");
                isMeasured=[field(m,@"benchmarks") isKindOfClass:[NSArray class]] && [field(m,@"benchmarks") count]>0;
                isActive=[modelId isEqual:active];
                isQueued=number(m,@"queued");
                break;
            }
        }
        NSString *btnTitle=(isActive || isQueued) ? @"Cancel"
            : isInstalled ? (isMeasured ? @"Open in Assistant" : @"Optimize")
            : number(repo,@"licenseReview") ? @"Download…" : @"Download";
        NSString *dlKey=[@"hf.dl." stringByAppendingString:repoId];
        NSButton *dlBtn=[self control:[SettingsObjectButton class] key:dlKey];
        [dlBtn setTitle:btnTitle];
        [dlBtn setToolTip:[NSString stringWithFormat:@"%@ %@",[btnTitle stringByReplacingOccurrencesOfString:@"…" withString:@""],text(repo,@"name")]];
        [dlBtn setEnabled:compat && ([quant count]>0)];

        NSMutableArray *capParts=[NSMutableArray array];
        if (number(repo,@"vision")) [capParts addObject:@"Vision"];
        if (number(repo,@"tools")) [capParts addObject:@"Tools"];
        NSString *caps=[capParts count] ? [capParts componentsJoinedByString:@" & "] : @"Chat";
        NSString *sub=compat && [quant count]
            ? [NSString stringWithFormat:@"%@ · %@ · %@ · %@",text(quant,@"sizeText"),text(repo,@"license"),caps,repoId]
            : [NSString stringWithFormat:@"%@ · %@",text(repo,@"license"),repoId];
        NSString *badge=isInstalled ? @"Installed"
            : isActive ? @"Downloading"
            : isQueued ? @"Queued"
            : !compat ? @"Unsupported"
            : text(quant,@"fitLabel");
        NSDictionary *rowDict=[NSDictionary dictionaryWithObjectsAndKeys:
            [@"hf." stringByAppendingString:repoId],@"id",
            text(repo,@"name"),@"name",
            sub,@"summarySubtitle",
            badge,@"badge",badge,@"statusLabel",
            [NSNumber numberWithBool:isInstalled],@"ready",nil];
        [self assistantRow:rowDict primary:dlBtn secondary:nil];
        if (!compat) {
            if ([text(repo,@"reason") length]) [self help:text(repo,@"reason")];
            continue;
        }
        NSArray *quants=field(repo,@"quants");
        if ([quants count]>1) {
            NSMutableArray *qTitles=[NSMutableArray array];
            NSUInteger selIdx=0;
            NSString *chosenID=text(quant,@"id");
            for (NSUInteger i=0;i<[quants count];i++) {
                NSDictionary *q=[quants objectAtIndex:i];
                if ([text(q,@"id") isEqual:chosenID]) selIdx=i;
                NSString *t=number(q,@"recommended")
                    ? [NSString stringWithFormat:@"%@ · %@ (Recommended)",text(q,@"label"),text(q,@"sizeText")]
                    : [NSString stringWithFormat:@"%@ · %@ · %@",text(q,@"label"),text(q,@"sizeText"),text(q,@"fitLabel")];
                [qTitles addObject:t];
            }
            NSString *qKey=[@"hf.quant." stringByAppendingString:repoId];
            NSPopUpButton *qMenu=[self choice:@"Quantization" detail:nil key:qKey items:qTitles index:(int)selIdx];
            for (NSUInteger i=0;i<[quants count];i++)
                [[qMenu itemAtIndex:i] setRepresentedObject:text([quants objectAtIndex:i],@"id")];
        }
        NSString *fitDetail=text(quant,@"fitDetail");
        if ([fitDetail length]) [self help:fitDetail];
    }
}
- (void)localModelsPage:(NSDictionary *)info {
    if (!info) return;
    if (browsingHF && number(info,@"allowed") && number(info,@"available")) {
        [self hfBrowserPage:info];
        return;
    }
    [self heading:@"On-Device Models"];
    if (!number(info,@"allowed")) {
        [self help:@"Sign in to your personal desktop to download models or connect other services."];
        return;
    }
    BOOL available=number(info,@"available"), busy=number(info,@"busy"), hasTerms=NO;
    NSString *loaded=text(info,@"loaded"), *active=text(info,@"active");
    if (!available) {
        [self help:@"A model can answer on this computer, without an online service. The software that runs models isn’t installed yet. Install it from Store, then come back here to download a model."];
        [self buttons:[NSArray arrayWithObject:[self button:@"Open in Store" key:@"model.runtime"]]];
    } else {
        [self help:@"Download models to run offline in LumenStep’s sandbox, then choose On This Device in Assistant."];
        [self localPerformanceRow:info];
        [self buttons:[NSArray arrayWithObjects:
            [self button:@"Browse Hugging Face…" key:@"model.browseHF"],
            [self button:@"Import GGUF File…" key:@"model.importGGUF"], nil]];
    }
    NSMutableArray *installedOnly=[NSMutableArray array];
    NSMutableArray *installedGroup=[NSMutableArray array];
    NSMutableArray *frontStarters=[NSMutableArray array];
    NSMutableArray *moreStarters=[NSMutableArray array];
    NSMutableArray *companions=[NSMutableArray array];
    for (NSDictionary *item in field(info,@"models")) {
        if (number(item,@"companion")) {
            [companions addObject:item];
            continue;
        }
        BOOL inst=number(item,@"installed"), part=number(item,@"partial");
        BOOL working=[text(item,@"id") isEqual:active], queued=number(item,@"queued");
        if (inst) [installedOnly addObject:item];
        // Without the runtime, only downloaded or partial items can be removed.
        if (!available && !inst && !part) continue;
        if (inst || part || working || queued) [installedGroup addObject:item];
        else if (number(item,@"extraStarter")) [moreStarters addObject:item];
        else [frontStarters addObject:item];
    }
    if ([installedOnly count]>1) {
        NSArray *ids=[installedOnly valueForKey:@"id"];
        NSUInteger preferred=[ids indexOfObject:text(info,@"defaultModel")];
        NSPopUpButton *choice=[self choice:@"Default Local Model"
            detail:@"Used for new on-device conversations, writing tools and console plans."
               key:@"assistant.defaultModel"
             items:[installedOnly valueForKey:@"name"] index:preferred==NSNotFound ? 0 : (int)preferred];
        for (NSUInteger i=0;i<[ids count];i++) [[choice itemAtIndex:i] setRepresentedObject:[ids objectAtIndex:i]];
    }
    if ([loaded length]) {
        NSString *summary=[NSString stringWithFormat:@"%@ · %@",loaded,text(info,@"device")];
        NSButton *unload=[self button:@"Unload Now" key:@"model.unload"];
        [unload setEnabled:!busy];
        LMPreferenceRow *ur=[form addRow:summary controls:[NSArray arrayWithObject:unload]];
        ur->hugControls=YES;
    }
    BOOL hasStarters=([frontStarters count] || [moreStarters count]);
    if ([installedGroup count]) {
        if (hasStarters) [self heading:@"Installed"];
        for (NSDictionary *model in installedGroup) {
            hasTerms|=[text(model,@"terms") length]>0;
            [self localModelRow:model info:info];
        }
    }
    if (hasStarters) {
        if ([installedGroup count]) [self heading:@"Starter Models"];
        for (NSDictionary *model in frontStarters) {
            hasTerms|=[text(model,@"terms") length]>0;
            [self localModelRow:model info:info];
        }
        if ([moreStarters count]) {
            BOOL searchHitsMore=NO;
            if (filtering && [renderedQuery length]) {
                NSArray *qTerms=[renderedQuery componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                for (NSDictionary *m in moreStarters) {
                    if (matchesSearch(qTerms,text(m,@"name"),text(m,@"detail"))) { searchHitsMore=YES; break; }
                }
            }
            BOOL expandMore=showMoreStarters || searchHitsMore;
            NSString *moreTitle=[NSString stringWithFormat:@"More starter models (%lu)",(unsigned long)[moreStarters count]];
            [self disclosureRow:moreTitle trailing:nil key:@"model.moreStarters" expanded:expandMore];
            if (expandMore) {
                for (NSDictionary *model in moreStarters) {
                    hasTerms|=[text(model,@"terms") length]>0;
                    [self localModelRow:model info:info];
                }
            }
        }
    }
    if ([installedOnly count] && available)
        [self help:@"Models unload automatically when idle. New downloads test your processors automatically so replies start on the fastest one."];
    if (hasTerms)
        [self buttons:[NSArray arrayWithObject:[self button:@"Read Gemma Terms of Use…" key:@"model.terms"]]];

    if ([companions count]) {
        [self heading:@"Ryzen AI Acceleration"];
        [self help:@"Download extra files from Hugging Face for this account. Then choose Optimize on the original model above to compare the NPU, GPU and CPU."];
        for (NSDictionary *model in companions) [self localModelRow:model info:info];
    }
    if ([field(info,@"services") count]) {
        [self buttons:[NSArray arrayWithObject:[self button:@"Connect Ollama or Other Local Services…" key:@"model.openConnections"]]];
    }
}

- (void)ambientPage:(NSDictionary *)info {
    if (![info count]) return;
    BOOL enabled=number(info,@"enabled"), paused=number(info,@"paused");
    [self heading:@"Launcher & Notifications"];
    [self check:@"Web search suggestions in All Apps"
         detail:@"Fetch live autocomplete suggestions over HTTPS as you type in All Apps."
            key:@"launcher.webSuggestions" on:number(state,@"webSuggestions")];
    NSSwitch *notifSw=[self check:@"Summarize visible notifications"
         detail:enabled
            ? @"Available in Notifications (Super+N) when two or more items are waiting."
            : @"Turn on On-device assistance below to group notification counts and subjects locally."
            key:@"ambient.notifications" on:enabled && number(info,@"notifications")];
    [notifSw setEnabled:enabled];

    [self heading:@"On-Device Assistance"];
    NSString *assistSub=!enabled
        ? (number(info,@"managed")
            ? @"Recall and suggestions are off. Turn on assistance to search your local sources."
            : @"Enables topic search across your local sources and local notification or writing tools.")
        : (paused
            ? @"Paused — topic search and local suggestions are temporarily stopped without clearing your index."
            : @"Searches your chosen local sources by topic in Super and Actions.");
    [self check:@"On-device assistance" detail:assistSub key:@"ambient.enabled" on:enabled];
    if (enabled) {
        NSArray *keys=words(@"documents|recording|article|event|contact|mail");
        NSArray *names=words(@"Notes and PDFs in Documents|Recorder transcripts|Saved Reader articles|Calendar events|Contacts|Mail and drafts");
        NSUInteger sourcesOn=number(info,@"notes") ? 1 : 0;
        for (NSString *k in keys) if (number(info,k)) sourcesOn++;
        BOOL allOn=(sourcesOn==[keys count]+1);
        NSButton *bulk=[self button:allOn ? @"Turn All Off" : @"Turn All On"
                              about:allOn ? @"Turn off all Recall sources" : @"Turn on all Recall sources"
                                key:@"ambient.sources"];
        LMPreferenceRow *srcHead=[form addRow:@"Recall Sources" controls:[NSArray arrayWithObject:bulk]];
        srcHead->size=LMTypeHeadingSize;
        srcHead->ungrouped=srcHead->hugControls=srcHead->bold=YES;
        srcHead->topGap=LMSpace3;
        srcHead->gap=LMSpace2;
        [self help:@"Choose what Recall can search locally. Manage excluded folders in Privacy."];
        for (NSUInteger i=0;i<[keys count];i++) {
            NSString *key=[keys objectAtIndex:i];
            [self check:[names objectAtIndex:i] key:[@"ambient." stringByAppendingString:key] on:number(info,key)];
        }
        [self check:@"Shared notes in Notes"
             detail:@"Actions searches notes you share with agents. Recall keeps no copy."
                key:@"ambient.notes" on:number(info,@"notes")];

        [self heading:@"Indexing"];
        [self check:@"Update index in the background"
             detail:@"Runs on AC power and pauses during Battery Saver."
                key:@"ambient.background" on:number(info,@"background")];
    }
    if ([text(info,@"status") length]) [self help:text(info,@"status")];
    if (enabled) {
        NSButton *pauseBtn=[self button:paused ? @"Resume" : @"Pause"
                                  about:paused ? @"Resume Recall searches and suggestions"
                                               : @"Pause Recall searches and suggestions without clearing your index"
                                    key:@"ambient.pause"];
        [self buttons:[NSArray arrayWithObjects:pauseBtn,[self button:@"Clear Recall Index…" key:@"ambient.clear"],nil]];
    } else {
        [self buttons:[NSArray arrayWithObject:[self button:@"Clear Recall Index…" key:@"ambient.clear"]]];
    }
}

- (void)assistantAccountsTab {
    NSDictionary *asst=field(state,@"assistant");

    NSButton *openBtn=[self button:[self shortcutHint:@"Open Assistant" command:@"assistant" fallback:@"Super+A"] key:@"assistant.open"];
    [openBtn setToolTip:[openBtn title]];
    [self buttons:[NSArray arrayWithObject:openBtn]];

    NSArray *provNames=[field(asst,@"providerNames") count]
        ? field(asst,@"providerNames")
        : words(@"Claude Code|OpenAI Codex|Google Antigravity|Grok Build|GitHub Copilot");
    int defProvIdx=number(asst,@"defaultProviderIndex");
    if (defProvIdx<0 || defProvIdx>=(int)[provNames count]) defProvIdx=0;
    NSPopUpButton *defaults=[self choice:@"Default Assistant" key:@"assistant.defaultProvider" items:provNames index:defProvIdx];
    NSArray *provList=field(asst,@"providers");
    for (NSUInteger i=0;i<MIN([provList count],[provNames count]);i++)
        [[defaults itemAtIndex:i] setRepresentedObject:text([provList objectAtIndex:i],@"id")];

    [self heading:@"AI Accounts"];
    [self help:@"Detected automatically · uses your existing subscription through official browser sign-in, with no API keys required. Install runs the agent’s own installer in Terminal for your account only."];

    for (NSDictionary *pr in provList) {
        if ([text(pr,@"protocol") isEqual:@"inference"]) continue;
        NSString *pid=text(pr,@"id");
        NSString *pName=text(pr,@"name");
        NSString *auth=text(pr,@"authState");
        BOOL installed=number(pr,@"installed");
        BOOL connected=(installed && [auth isEqual:@"signed_in"]);
        BOOL isCustom=[pid hasPrefix:@"custom:"];

        NSButton *pBtn=nil;
        if (installed) {
            pBtn=[self button:connected ? @"Switch Account…" : @"Sign In…"
                          key:[@"assistant.login." stringByAppendingString:pid]];
            [pBtn setToolTip:[NSString stringWithFormat:@"Open official %@ browser login in Terminal",pName]];
        } else if ([text(pr,@"installCommand") length]) {
            pBtn=[self button:@"Install…" key:[@"assistant.install." stringByAppendingString:pid]];
            [pBtn setToolTip:[NSString stringWithFormat:@"Run the official %@ installer in Terminal: %@",pName,text(pr,@"installCommand")]];
        } else {
            pBtn=[self button:@"Install Guide…" key:[@"assistant.guide." stringByAppendingString:pid]];
            [pBtn setToolTip:[NSString stringWithFormat:@"Show installation instructions for %@",pName]];
        }
        NSButton *sBtn=isCustom
            ? [self button:@"Remove…" key:[@"assistant.remove." stringByAppendingString:pid]]
            : nil;

        [self assistantRow:pr primary:pBtn secondary:sBtn];
    }

    if (!addingCustomAgent) {
        [self buttons:[NSArray arrayWithObject:[self button:@"Add Custom Agent…" key:@"assistant.toggleAddCustom"]]];
    } else {
        acpNameField=[self input:[draft objectForKey:@"acpName"] ?: @"" key:@"assistant.acpName"];
        [[acpNameField cell] setPlaceholderString:@"Display name (for example, My Agent)"];
        [form addRow:@"Agent name" controls:[NSArray arrayWithObject:acpNameField]];

        acpCmdField=[self input:[draft objectForKey:@"acpCmd"] ?: @"" key:@"assistant.acpCmd"];
        [[acpCmdField cell] setPlaceholderString:@"Executable name or path (for example, my-agent)"];
        [form addRow:@"ACP executable" controls:[NSArray arrayWithObject:acpCmdField]];

        acpArgsField=[self input:[draft objectForKey:@"acpArgs"] ?: @"" key:@"assistant.acpArgs"];
        [[acpArgsField cell] setPlaceholderString:@"acp --stdio"];
        [form addRow:@"Arguments" controls:[NSArray arrayWithObject:acpArgsField]];

        [self buttons:[NSArray arrayWithObjects:
            [self button:@"Add Agent" key:@"assistant.saveCustom"],
            [self button:@"Cancel" key:@"assistant.toggleAddCustom"], nil]];
    }
}
- (void)assistantPermissionsTab {
    NSDictionary *asst=field(state,@"assistant");
    NSDictionary *mcp=field(state,@"mcp");
    BOOL mcpEnabled=number(mcp,@"enabled");
    BOOL tierRead=mcp ? ([mcp objectForKey:@"tierRead"] ? number(mcp,@"tierRead") : YES) : YES;
    BOOL tierDraft=mcp ? ([mcp objectForKey:@"tierDraft"] ? number(mcp,@"tierDraft") : YES) : YES;
    int tierWriteIdx=[text(mcp,@"tierWrite") isEqual:@"off"] ? 1 : 0;
    BOOL fullAccess=number(asst,@"fullAccessDefault");

    [self check:@"Work with open apps & windows"
         detail:@"Turns on the first time you message Assistant. Once you turn it off here, it stays off. Pauses while your screen is locked."
            key:@"mcp.enabled" on:mcpEnabled];

    // Unsupervised Mode skips every choice under In Safe Mode, so it is read first and they are headed by where they hold.
    [self choice:@"New conversations start in"
          detail:fullAccess
            ? @"Assistant changes your Home folder and apps without asking. The choices below hold only in a conversation locked back to Safe Mode."
            : @"Safe Mode follows the choices below. Unsupervised Mode skips them and never asks."
             key:@"assistant.fullAccessDefault"
           items:words(@"Safe Mode|Unsupervised Mode (Full Access)") index:fullAccess ? 1 : 0];

    [self heading:@"In Safe Mode"];
    [[self check:@"Read open windows, notes & screen text"
          detail:@"Shows the green top-panel Privacy Pill whenever screen text is inspected."
             key:@"mcp.tierRead" on:tierRead] setEnabled:mcpEnabled];

    [[self check:@"Create drafts & arrange windows"
          detail:@"Pre-fills Calendar, Mail & Contacts drafts for review, arranges windows and edits notes with Ctrl+Z Undo."
             key:@"mcp.tierDraft" on:tierDraft] setEnabled:mcpEnabled];

    [[self choice:@"Save items, change settings & move to Trash"
           detail:@"Assistant asks before each of these, or never does them. Sending email and permanent deletion always wait for your own click."
              key:@"mcp.tierWrite"
            items:words(@"Ask Every Time|Never") index:tierWriteIdx] setEnabled:mcpEnabled];

    NSArray *folderModes=[field(asst,@"folderModeNames") count]
        ? field(asst,@"folderModeNames")
        : words(@"Private Folder (Recommended)|Home Folder (~/)|Custom Folder…");
    int folderIdx=number(asst,@"defaultFolderModeIndex");
    if (folderIdx<0 || folderIdx>=(int)[folderModes count]) folderIdx=0;
    [self choice:@"New conversations can access"
          detail:@"Attach any project folder per conversation. SSH and GPG keys and your saved passwords stay hidden in Safe Mode."
             key:@"assistant.defaultFolderMode" items:folderModes index:folderIdx];
    if (folderIdx==2) {
        NSString *curFolder=[draft objectForKey:@"assistantCustomFolder"] ?: text(asst,@"customDefaultFolder");
        assistantCustomFolderField=[self input:curFolder key:@"assistant.customFolderInput"];
        [[assistantCustomFolderField cell] setPlaceholderString:@"~/Projects"];
        [form addRow:@"Custom folder" controls:[NSArray arrayWithObjects:
            assistantCustomFolderField,
            [self button:@"Save" key:@"assistant.saveCustomFolder"],
            [self button:@"Browse…" key:@"assistant.browseCustomFolder"], nil]];
    } else {
        assistantCustomFolderField=nil;
    }
}
- (void)assistantConnectionsTab {
    NSDictionary *asst=field(state,@"assistant");
    NSDictionary *mcp=field(state,@"mcp");
    BOOL mcpEnabled=number(mcp,@"enabled"), extCLIs=number(mcp,@"allowExternalCLIs");
    [[self check:@"External Terminal & IDE Agents (MCP)"
          detail:@"Allow standalone CLI or editor agents outside Assistant to use LumenStep desktop tools."
             key:@"mcp.allowExternalCLIs" on:extCLIs] setEnabled:mcpEnabled];
    [self buttons:[NSArray arrayWithObject:[self button:@"Copy MCP Config JSON" key:@"mcp.copyConfig"]]];

    [self heading:@"External Tool Servers (MCP)"];
    [self help:number(state,@"personal")
        ? @"Configure local tool servers once and share them across Assistant, coding agents and Terminal /chat."
        : @"Preview sessions keep external tool servers paused so demo turns stay isolated."];
    NSArray *extServers=field(asst,@"externalMcpServers");
    for (NSDictionary *srv in extServers) {
        NSString *sid=text(srv,@"id");
        if (![sid length]) continue;
        NSString *sName=text(srv,@"name");
        BOOL srvOn=number(srv,@"enabled");
        NSString *tKey=[@"assistant.mcpToggle." stringByAppendingString:sid];
        NSSwitch *sw=[self control:[NSSwitch class] key:tKey];
        [sw setState:srvOn ? NSOnState : NSOffState];
        [sw setToolTip:[NSString stringWithFormat:@"Enable %@ MCP server",sName]];

        NSString *rKey=[@"assistant.mcpRemove." stringByAppendingString:sid];
        NSButton *rBtn=[self control:[SettingsObjectButton class] key:rKey];
        [rBtn setTitle:@"Remove"];
        [rBtn setToolTip:[NSString stringWithFormat:@"Remove %@ MCP server",sName]];

        NSString *rowKey=[@"assistant.mcpRow." stringByAppendingString:sid];
        ExternalMCPRow *rowView=[controls objectForKey:rowKey];
        if (![rowView isKindOfClass:[ExternalMCPRow class]])
            rowView=[[[ExternalMCPRow alloc] initWithFrame:NSZeroRect] autorelease];
        [nextControls setObject:rowView forKey:rowKey];
        [rowView configure:srv toggle:sw remove:rBtn scale:scale rtl:rtl];
        LMPreferenceRow *row=[form addRow:nil controls:[NSArray arrayWithObject:rowView]];
        row->ungrouped=YES;
        row->gap=LMSpace2;
        [cardRows addObject:row];
    }

    mcpSrvNameField=[self input:[draft objectForKey:@"mcpSrvName"] ?: @"" key:@"assistant.mcpSrvName"];
    [[mcpSrvNameField cell] setPlaceholderString:@"GitHub, SQLite, Local Docs…"];
    [form addRow:@"Name" controls:[NSArray arrayWithObject:mcpSrvNameField]];

    mcpSrvCmdField=[self input:[draft objectForKey:@"mcpSrvCmd"] ?: @"" key:@"assistant.mcpSrvCmd"];
    [[mcpSrvCmdField cell] setPlaceholderString:@"Such as npx or uvx"];
    [form addRow:@"Command" controls:[NSArray arrayWithObject:mcpSrvCmdField]];

    mcpSrvArgsField=[self input:[draft objectForKey:@"mcpSrvArgs"] ?: @"" key:@"assistant.mcpSrvArgs"];
    [[mcpSrvArgsField cell] setPlaceholderString:@"-y @modelcontextprotocol/server-github"];
    [form addRow:@"Arguments" controls:[NSArray arrayWithObject:mcpSrvArgsField]];

    [self buttons:[NSArray arrayWithObjects:
        [self button:@"Add Server" key:@"assistant.mcpAdd"],
        [self button:@"Import JSON from Clipboard" key:@"assistant.mcpImportClipboard"], nil]];

    NSDictionary *localInfo=field(state,@"localModels");
    if (number(localInfo,@"allowed") && [field(localInfo,@"services") count]) {
        [self heading:@"Other Model Services"];
        [self help:@"Connect a service already running on this computer. It may send messages online and has no desktop tools or folders. Disconnecting leaves the service running."];
        for (NSDictionary *service in field(localInfo,@"services")) {
            BOOL connected=number(service,@"connected");
            NSButton *main=[self modelButton:connected ? @"Disconnect" : @"Connect" item:service secondary:NO];
            NSButton *refresh=connected ? [self modelButton:@"Refresh" item:service secondary:YES] : nil;
            [self modelRow:service detail:text(service,@"detail") badge:connected ? @"Connected" : @""
                     ready:connected primary:main secondary:refresh];
        }
    }
}
- (NSString *)actionGroupForProvider:(NSDictionary *)prov {
    NSString *pid=text(prov,@"id");
    if ([pid hasPrefix:@"org.lumenstep.format:"]) return @"format";
    if ([pid hasPrefix:@"org.lumenstep.ai:"]) return @"aiTransforms";
    if ([pid hasPrefix:@"org.lumenstep.assistant:"]) return @"assistant";
    if ([pid hasPrefix:@"org.lumenstep."]) return @"apps";
    return @"other";
}
- (NSArray *)providersForActionGroup:(NSString *)gid {
    NSMutableArray *items=[NSMutableArray array];
    for (NSDictionary *prov in field(state,@"actionsProviders")) {
        if (![text(prov,@"id") length]) continue;
        if ([[self actionGroupForProvider:prov] isEqual:gid]) [items addObject:prov];
    }
    return items;
}
- (NSString *)selectionCountText:(NSUInteger)onCount total:(NSUInteger)total {
    if (!onCount) return @"Off";
    if (onCount==total) return [NSString stringWithFormat:@"%lu on",(unsigned long)total];
    return [NSString stringWithFormat:@"%lu of %lu on",(unsigned long)onCount,(unsigned long)total];
}
- (void)addSelectionGroup:(NSString *)gid title:(NSString *)title summary:(NSString *)summary
                  onCount:(NSUInteger)onCount total:(NSUInteger)total enabled:(BOOL)groupEnabled {
    BOOL open=[openActionGroups containsObject:gid];
    NSString *sub=groupEnabled
        ? [NSString stringWithFormat:@"%@ · %@",summary,[self selectionCountText:onCount total:total]]
        : summary;
    SelectionDisclosureButton *disc=[self control:[SelectionDisclosureButton class]
                                              key:[@"actions.open." stringByAppendingString:gid]];
    [disc configureTitle:title detail:sub expanded:open scale:scale];
    NSSwitch *sw=[self control:[NSSwitch class] key:[@"actions.group." stringByAppendingString:gid]];
    [sw setState:(groupEnabled && onCount>0) ? NSOnState : NSOffState];
    [sw setEnabled:groupEnabled];
    [sw setToolTip:[NSString stringWithFormat:@"Enable all %@",title]];

    NSString *rowKey=[@"actions.groupRow." stringByAppendingString:gid];
    SelectionGroupRow *rowView=[controls objectForKey:rowKey];
    if (![rowView isKindOfClass:[SelectionGroupRow class]])
        rowView=[[[SelectionGroupRow alloc] initWithFrame:NSZeroRect] autorelease];
    [nextControls setObject:rowView forKey:rowKey];
    [rowView configureDisclosure:disc toggle:sw scale:scale rtl:rtl];
    LMPreferenceRow *row=[form addRow:nil controls:[NSArray arrayWithObject:rowView]];
    row->gap=LMSpace4;
    [platedGroupRows addObject:row];
}
- (void)addIndentedSelectionCheck:(NSString *)label detail:(NSString *)sub key:(NSString *)key
                               on:(BOOL)on enabled:(BOOL)en {
    NSSwitch *sw=[self check:label detail:sub key:key on:on];
    [sw setEnabled:en];
    LMPreferenceRow *row=[form entryWith:sw];
    if (row) row->indent=round(24*scale);
}
- (void)selectionServices {
    NSArray *providers=field(state,@"actionsProviders");
    NSDictionary *ambient=field(state,@"ambient");
    BOOL hasAmbient=[ambient count]>0;
    if (![providers count] && !hasAmbient) return;

    [self heading:[self shortcutHint:@"Selection Services" command:@"actions" fallback:@"Super+/"]];
    [self help:@"Choose which typed selection services appear in Actions. Expand a group to customize individual actions. Online providers always review exact text and destination before anything leaves this computer."];

    NSArray *groupOrder=words(@"apps|format|localAI|aiTransforms|assistant|other");
    for (NSString *gid in groupOrder) {
        if ([gid isEqual:@"localAI"]) {
            if (!hasAmbient) continue;
            BOOL assistOn=number(ambient,@"enabled");
            BOOL wOn=assistOn && number(ambient,@"writing");
            BOOL mOn=assistOn && number(ambient,@"meetings");
            NSUInteger onCount=(wOn ? 1 : 0)+(mOn ? 1 : 0);
            NSString *summary=assistOn
                ? @"On this device · Local model writing and meeting summaries"
                : @"On this device · Turn on On-device assistance above to use local model tools";
            [self addSelectionGroup:gid title:@"On-Device Writing & Transcripts"
                            summary:summary onCount:onCount total:2 enabled:assistOn];
            if ([openActionGroups containsObject:gid]) {
                [self addIndentedSelectionCheck:@"Suggest writing improvements"
                                         detail:@"Select text and open Actions (requires a local model)"
                                            key:@"ambient.writing" on:wOn enabled:assistOn];
                [self addIndentedSelectionCheck:@"Summarize meeting transcripts"
                                         detail:@"Select transcript text and open Actions (requires a local model)"
                                            key:@"ambient.meetings" on:mOn enabled:assistOn];
            }
            continue;
        }
        NSArray *items=[self providersForActionGroup:gid];
        if (![items count]) continue;
        NSUInteger onCount=0;
        for (NSDictionary *prov in items) if (number(prov,@"enabled")) onCount++;
        NSString *title=@"Other Services", *summary=@"Installed selection service providers";
        if ([gid isEqual:@"apps"]) {
            title=@"App Handoffs & Lookups";
            summary=@"On this device · Calendar, Mail, Contacts, Dictionary, Notes & Editor";
        } else if ([gid isEqual:@"format"]) {
            title=@"Text Formatting";
            summary=@"On this device · Case, lists, tables and line cleanup";
        } else if ([gid isEqual:@"aiTransforms"]) {
            title=@"AI Writing Transforms";
            NSDictionary *first=[items firstObject];
            NSString *provName=text(first,@"provider");
            BOOL online=[text(first,@"location") isEqual:@"online"];
            summary=online
                ? [NSString stringWithFormat:@"%@ (Online) · Always reviews exact text before sending",
                    [provName length] ? provName : @"Assistant"]
                : [NSString stringWithFormat:@"%@ (On this device) · Reviews result before replacing",
                    [provName length] ? provName : @"On This Device"];
        } else if ([gid isEqual:@"assistant"]) {
            title=@"Ask Assistant Handoffs";
            summary=@"On this device · Pre-fills Assistant without sending";
        }
        [self addSelectionGroup:gid title:title summary:summary onCount:onCount total:[items count] enabled:YES];
        if ([openActionGroups containsObject:gid]) {
            for (NSDictionary *prov in items) {
                NSString *pid=text(prov,@"id"), *lbl=text(prov,@"label"), *pName=text(prov,@"provider");
                BOOL provOn=number(prov,@"enabled");
                NSString *childLabel=lbl;
                if ([gid isEqual:@"apps"] && [pName length]
                    && [lbl rangeOfString:pName options:NSCaseInsensitiveSearch].location==NSNotFound) {
                    childLabel=[NSString stringWithFormat:@"%@ (%@)",lbl,pName];
                } else if ([gid isEqual:@"other"]) {
                    childLabel=[NSString stringWithFormat:@"%@ (%@ · %@)",lbl,pName,
                        [text(prov,@"location") isEqual:@"online"] ? @"Online" : @"On this device"];
                }
                [self addIndentedSelectionCheck:childLabel detail:nil
                                            key:[@"actions.provider." stringByAppendingString:pid]
                                             on:provOn enabled:YES];
            }
        }
    }
}
// How much of each agent's limits is left. The words and the cards are in AssistantUsageCards.inc.
- (void)usageTab {
    NSTimeInterval now=[[NSDate date] timeIntervalSince1970];
    BOOL checking=usageNumber(usage,@"checking")!=0, nobody=usage && ![usageAgents(usage) count];
    AgentUsageHeader *head=[controls objectForKey:@"usage.summary"];
    if (![head isKindOfClass:[AgentUsageHeader class]]) head=[[[AgentUsageHeader alloc] initWithFrame:NSZeroRect] autorelease];
    [nextControls setObject:head forKey:@"usage.summary"];
    [head configure:usageSummary(usage,now) checking:checking button:nobody ? nil : [self button:@"Check Again" key:@"usage.check"] scale:scale rtl:rtl];
    LMPreferenceRow *row=[form addRow:nil controls:[NSArray arrayWithObject:head]];
    row->ungrouped=YES; row->gap=LMSpace4;
    [cardRows addObject:row];
    if (nobody) [self buttons:[NSArray arrayWithObject:[self button:@"Show AI Accounts" key:@"usage.accounts"]]];
    NSMutableArray *cards=[NSMutableArray array];
    for (NSDictionary *agent in usageAgents(usage)) {
        NSString *aid=usageText(agent,@"id"), *key=[@"usage.card." stringByAppendingString:aid];
        BOOL all=[usageOpen containsObject:aid];
        AgentUsageCard *card=[controls objectForKey:key];
        if (![card isKindOfClass:[AgentUsageCard class]]) card=[[[AgentUsageCard alloc] initWithFrame:NSZeroRect] autorelease];
        [nextControls setObject:card forKey:key];
        NSDictionary *current=usageAt(agent,now);
        NSButton *more=nil, *web=nil, *early=nil;
        if (usageMoreLimits(current)) {
            more=[self button:usageMoreTitle(current,all) key:[@"usage.more." stringByAppendingString:aid]];
            [more setToolTip:[NSString stringWithFormat:@"%@ for %@",[more title],usageName(current)]];
        }
        if (usagePage(current)) {
            web=[self button:@"Open Usage Page" key:[@"usage.page." stringByAppendingString:aid]];
            [web setToolTip:[NSString stringWithFormat:@"Open %@’s usage page in the browser",usageName(current)]];
        }
        if (usageOffersReset(current)) {
            early=[self button:@"Use Early Reset…" key:[@"usage.reset." stringByAppendingString:aid]];
            [early setToolTip:[NSString stringWithFormat:@"Use an early reset for %@",usageName(current)]];
        }
        [card configure:agent at:now checking:checking all:all scale:scale rtl:rtl];
        [card setReset:early page:web more:more];
        row=[form addRow:nil controls:[NSArray arrayWithObject:card]];
        row->ungrouped=YES; row->gap=LMSpace3;
        [cardRows addObject:row];
        [cards addObject:card];
    }
    [AgentUsageCard align:cards];
}
// Whether the tab is what stands in the window. In a narrow window the list of pages takes its place.
- (BOOL)usageShows { return visibleCount && page==17 && actionsTab==ActionsUsageTab && ![content isHidden]; }
- (void)watchUsage {
    BOOL on=[self usageShows];
    [usageClock setAgents:on ? usageAgents(usage) : nil ages:on until:0];
    [usageClock follow:on ? [self window] : nil];
}
- (void)leaveUsage {
    [usageClock follow:nil];        // says that nobody looks any more
    [usageClock stop]; [usageClock release]; usageClock=nil;
    [usageOpen release]; usageOpen=nil;
    [usageOffer release]; usageOffer=nil;
    [usage release]; usage=nil;
}
// A limit that reset, at that moment, and ages, at most once a minute. Only while somebody can see them.
- (void)usageAged {
    if (![self usageShows] || ![usageClock isSeen]) return;
    // An open menu keeps its page, as it does when news arrives.
    if (waitingForMenu || [[[self window] firstResponder] isKindOfClass:[LMChoiceMenu class]])
        [self performSelector:@selector(usageAged) withObject:nil afterDelay:0.2];
    else [self render];
}
// The broker reads the agents while this tab is in view, and rests otherwise.
- (void)usageSeen { [self send:@"assistant.usage.watch" value:[NSNumber numberWithBool:[usageClock isSeen]] from:nil]; }
// Nothing this tab shows differs, so the page is left exactly as it is, with its focus and its scroll.
- (BOOL)usageIsSame:(NSDictionary *)next reading:(NSDictionary *)fresh {
    if (page!=17 || lastPage!=17 || actionsTab!=ActionsUsageTab || lastTab!=ActionsUsageTab) return NO;
    for (NSString *key in words(@"font_size|note|noteFor|noteError|notePage|message|personal|seat")) {
        id a=field(state,key), b=field(next,key);
        if (a!=b && ![a isEqual:b]) return NO;
    }
    return fresh && [fresh isEqual:usage];
}
- (void)actionsAndAIPage {
    if (actionsTab<0 || actionsTab>ActionsUsageTab) actionsTab=0;
    NSArray *titles=actionsTabTitles();
    // The names are measured at this text size even while the menu stands in for them, or they could never return.
    [actionsTabs setSegmentFont:LMFont(LMTypeLabelSize*scale,NO)];
    LMPreferenceRow *row;
    if (actionsTabsAsMenu) {
        LMPreferenceChoice *menu=[self control:[LMPreferenceChoice class] key:@"tab"];
        [menu setToolTip:@"Section"];
        if (![[menu itemTitles] isEqual:titles]) { [menu removeAllItems]; [menu addItemsWithTitles:titles]; }
        [menu selectItemAtIndex:actionsTab];
        row=[form addRow:nil controls:[NSArray arrayWithObject:menu]];
    } else {
        [actionsTabs setSelectedIndex:actionsTab];
        [nextControls setObject:actionsTabs forKey:@"tab"];
        if ([actionsTabs selectedButton]) [order addObject:[actionsTabs selectedButton]];
        row=[form addRow:nil controls:[NSArray arrayWithObject:actionsTabs]];
        row->height=MAX(38.0,round(38.0*scale));
    }
    row->ungrouped=YES;
    row->gap=LMSpace4;
    switch (actionsTab) {
        case 0: [self assistantAccountsTab]; break;
        case 1: [self assistantPermissionsTab]; break;
        case 2: [self localModelsPage:field(state,@"localModels")]; break;
        case 3: [self ambientPage:field(state,@"ambient")]; [self selectionServices]; break;
        case 4: [self assistantConnectionsTab]; break;
        case ActionsUsageTab: [self usageTab]; break;
    }
}
- (void)render {
    if (!state) return;
    if (shortcutEdit && (page!=10 || tab!=7 || !visibleCount || ![field(shortcutEdit,@"original") isEqual:[self shortcutMap]]))
        [self closeShortcutEdit];
    scale=MAX(1,number(state,@"font_size")/(CGFloat)LMTypeLabelSize);
    [sidebar setScrollTextScale:scale]; [content setScrollTextScale:scale];
    NSMutableArray *ids=[NSMutableArray array];
    for (int i=0;i<visibleCount;i++)
        [ids addObject:[NSString stringWithFormat:@"%d/%@",visible[i].item->page,
            visible[i].destination ? visible[i].destination->key : @""]];
    [list publishRows:ids selected:visibleCount ? [ids objectAtIndex:selected] : nil];
    [back setTitle:filtering ? @"‹ Search results" : @"‹ All Settings"];
    if (page!=4 || !visibleCount) browsing=NO;
    if (page!=17 || actionsTab!=2 || !visibleCount) browsingHF=NO;
    if (page!=4 || browsing || !visibleCount) { [accentPanel close]; custom=nil; }
    aboutHeroRow=nil; aboutStorageRow=nil; backupsHealthRow=nil; zoneValue=nil; formatsValue=nil; reportValue=nil; computerValue=nil;
    deviceTabsRow=nil; stickHeroRow=nil; userHeroRow=nil; userGalleryRow=nil; wallpaperHeroRow=nil; arrangementRow=nil;
    // A field belongs to one tab of Actions & AI and is gone while another tab shows.
    acpNameField=acpCmdField=acpArgsField=mcpSrvNameField=mcpSrvCmdField=mcpSrvArgsField=assistantCustomFolderField=hfSearchField=nil;
    [form setGrouped:YES];
    [cardRows removeAllObjects];
    [platedGroupRows removeAllObjects];
    BOOL changed=page!=lastPage || *[self tabRef]!=lastTab || browsing!=lastBrowsing || browsingHF!=lastBrowsingHF;
    NSPoint priorScroll=[form visibleRect].origin;
    id focus=[[[[self window] firstResponder] retain] autorelease];
    if ([focus isKindOfClass:[NSText class]]) focus=[[[(NSText *)focus delegate] retain] autorelease];
    BOOL inForm=focus!=nil && [order containsObject:focus];

    if (!visibleCount || page!=9 || !adding) {
        [draft removeObjectForKey:@"password"];
        [[controls objectForKey:@"draft.password"] setStringValue:@""];
    }
    if (changed) { [form forgetNotes]; [spoken removeAllObjects]; [answered release]; answered=nil; }
    [placed removeAllObjects];
    [form beginUpdates]; [order removeAllObjects];
    nextControls=[NSMutableDictionary new];
    const SettingsPage *item=visibleCount ? visible[selected].item : NULL;
    BOOL showingKeys=item && page==10 && tab==7 && [self shortcutMap];
    NSString *title=showingKeys ? @"Keyboard Shortcuts" : item ? item->title : @"";
    if (getenv("LUMEN_SESSION_TEST")) {
        NSString *path=[NSString stringWithFormat:@"%s/settings-page",getenv("LUMEN_OUT") ?: "/out"];
        [title writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    }
    LMPreferenceRow *titleRow;
    if (item && page==3 && [field(field(state,@"screens"),@"names") count]>1) {
        NSButton *identify=[self button:@"Identify" key:@"display.identify"];
        titleRow=[form addRow:title controls:[NSArray arrayWithObject:identify]];
        titleRow->ungrouped=titleRow->hugControls=titleRow->bold=YES;
    } else titleRow=[self heading:!item ? @"No matching settings" : browsing ? @"Wallpaper" : title];
    titleRow->size=LMTypeTitleSize;
    titleRow->topGap=0;
    if (!item) {
        [self help:@"Try a shorter search or press Escape to show all settings."];
        NSButton *clear=[self button:@"Clear search" key:@"clear"];
        [clear setAction:@selector(clearSearch:)];
        [self buttons:[NSArray arrayWithObject:clear]];
    } else {
        if (showingKeys) {
            if (!shortcutEdit) [self help:@"Choose a shortcut to change it or add an alternate. To add an app command, choose Change Shortcut in Actions."];
        } else if (page==17 && [self shortcutMap]) {
            NSString *combo=[[[self shortcutMap] objectForKey:@"assistant"] firstObject];
            NSString *actions=[self shortcutHint:@"Actions" command:@"actions" fallback:@"Super+/"];
            [self help:[NSString stringWithFormat:@"%@ Assistant in the Dock, or press Shift+Enter in %@",
                combo ? [NSString stringWithFormat:@"Press %@ anywhere, click",combo] : @"Click",actions]];
        } else [self help:browsing ? wallpaperName([self wallpaper]) : item->hint];
        [self buildPage];
        [self placeNotes];
    }
    BOOL lostFocus=inForm && ![order containsObject:focus];
    NSString *lostKey=lostFocus ? [[[[controls allKeysForObject:focus] lastObject] retain] autorelease] : nil;
    if (lostFocus) [[self window] makeFirstResponder:nil];
    [form endUpdates]; [controls release]; controls=nextControls;
    NSString *message=[self message];
    if (![[status stringValue] isEqual:message]) {
        [status setStringValue:message]; [status setToolTip:message];
        [status scrollPoint:NSZeroPoint];
        if ([message length]) NSAccessibilityPostNotificationWithUserInfo(status,
            NSAccessibilityAnnouncementRequestedNotification,[NSDictionary dictionaryWithObject:message forKey:NSAccessibilityAnnouncementKey]);
    }
    [self layoutPanes];
    if (changed) [form scrollPoint:NSZeroPoint];
    else [form scrollPoint:priorScroll];
    // A row at the edge of the view shows all of what it has just said. A row out of view moves nothing.
    NSRect spoke=[form rowWithNewNote];
    if (NSIntersectsRect(spoke,[form visibleRect])) [form scrollRectToVisible:spoke];
    [self writeTestSnapshot];
    if (lostFocus && ![self displaySheet]) {
        NSView *add=[controls objectForKey:@"recent.add"], *next=nil;
        // A Drive that was turned off where Drive is not offered: its row has gone, and focus goes on to
        // what followed it for that account.
        NSString *drive=@"accounts.toggle.files.";
        if ([lostKey hasPrefix:drive])
            next=[controls objectForKey:[@"accounts.remove." stringByAppendingString:[lostKey substringFromIndex:[drive length]]]];
        if ([lostKey hasPrefix:@"folio."])
            next=field(controls,[@"folio.tile." stringByAppendingString:text([self selectedFolio],@"id")]) ?: field(controls,@"folio.create") ?: field(controls,@"folio.field.name") ?: field(controls,@"folio.cancel");
        if ([lostKey hasPrefix:@"place."])
            next=[controls objectForKey:@"place.change"] ?: [controls objectForKey:@"place.name"];
        // An early reset that was used takes its button away.
        if ([lostKey hasPrefix:@"usage."] && !changed) next=[controls objectForKey:@"usage.check"] ?: [controls objectForKey:@"usage.accounts"];
        if ([lostKey hasPrefix:@"firewall.stop."] || [lostKey hasPrefix:@"firewall.removeShare."]) {
            NSButton *share=[controls objectForKey:@"firewall.share"];
            next=[share isEnabled] ? share : [controls objectForKey:@"firewall.status"];
        }
        if ([lostKey hasPrefix:@"firewall.remove."]) next=[controls objectForKey:@"firewall.add"] ?: [controls objectForKey:@"firewall.status"];
        if ([lostKey hasPrefix:@"firewall.app."] || [lostKey isEqual:@"firewall.appsMore"])
            next=[controls objectForKey:@"firewall.appsFilter"] ?: [controls objectForKey:@"firewall.apps"] ?:
                [controls objectForKey:@"firewall.status"];
        if ([lostKey hasPrefix:@"firewall.keep."] || [lostKey hasPrefix:@"firewall.undo."]) next=[controls objectForKey:@"firewall.status"];
        if ([lostKey hasPrefix:@"ambient."]) next=[controls objectForKey:@"ambient.enabled"];
        if ([lostKey hasPrefix:@"actions.provider."])
            next=[controls objectForKey:@"actions.open.apps"] ?: [controls objectForKey:@"actions.open.other"];
        if (page==19 && !changed && add) [self focusControl:add];
        else if (!changed && next) [self focusControl:next];
        else [[self window] makeFirstResponder:([sidebar isHidden] ? (NSView *)back : list)];
    }
    if (visibleCount && page==9 && lastPage!=9 && number(state,@"accounts")) [self send:@"accounts.refresh" value:nil];
    if (visibleCount && page==14 && lastPage!=14 && !number(field(state,@"about"),@"busy")) [self send:@"about.refresh" value:nil];
    if (visibleCount && page==15 && lastPage!=15) [self send:@"bluetooth.pageActive" value:[NSNumber numberWithBool:YES]];
    else if (lastPage==15 && page!=15) [self send:@"bluetooth.pageActive" value:[NSNumber numberWithBool:NO]];
    if (visibleCount && page==17 && lastPage!=17) [self send:@"assistant.refresh" value:nil];
    // Look around as soon as somebody comes to choose a network, and again when Wi-Fi was turned on.
    if (!visibleCount || page!=0 || !number(state,@"canScan")) sawNetworks=NO;
    else if (!sawNetworks && !number(state,@"networkBusy")) {
        sawNetworks=YES;
        [self send:@"scan" value:nil from:@"scan"];
    }
    BOOL printing=visibleCount && page==18;
    if (printing!=(lastPage==18)) [self send:@"printers.pageActive" value:[NSNumber numberWithBool:printing]];
    [self watchUsage];
    BOOL castingPageOn=visibleCount && page==20;
    if (castingPageOn!=(lastPage==20)) [self send:@"casting.pageActive" value:[NSNumber numberWithBool:castingPageOn]];
    BOOL backupsPageOn=visibleCount && page==22;
    if (backupsPageOn!=(lastPage==22)) [self send:@"backups.pageActive" value:[NSNumber numberWithBool:backupsPageOn]];
    [self syncFolioTry];
    lastPage=visibleCount ? page : -1; lastTab=*[self tabRef]; lastBrowsing=browsing; lastBrowsingHF=browsingHF;
    // State arrives without an input event. Tell the accessibility bridge the controls changed.
    [[self window] update];
}
- (void)buildPage {
    BOOL personal=number(state,@"personal"), seat=number(state,@"seat");
    switch (page) {
        case 0: [self network]; break;
        case 1:
            [self audio:@"sink"];  [self audio:@"source"];  [self webcam]; break;
        case 2: {
            if (personal) {
                [self heading:@"Sign-In"];
                NSMutableArray *choices=[NSMutableArray arrayWithArray:field(state,@"startups")];
                NSUInteger none=[choices indexOfObject:@"None"];
                if (none!=NSNotFound) [choices replaceObjectAtIndex:none withObject:@"Start with an empty desktop"];
                int seconds=number(state,@"checkpointSeconds");
                NSString *recovery=seconds ? [NSString stringWithFormat:@"For crash recovery, open apps are saved every %d seconds.",seconds] : nil;
                [self choice:@"When I log in" detail:recovery key:@"startup" items:choices index:number(state,@"startup")];
            }
            [self heading:@"Lock Screen"];
            NSString *powerNote=(personal && seat && number(state,@"batteryPresent"))
                ? ([text(field(state,@"power"),@"source") isEqual:@"battery"]
                    ? @"Applies on battery. Set the plugged-in delay in Power."
                    : @"Applies when plugged in. Set the battery delay in Power.")
                : nil;
            if (personal && seat)
                [self choice:@"Lock after" detail:powerNote key:@"idle"
                       items:words(@"1 minute|5 minutes|10 minutes|15 minutes|30 minutes|Never")
                       index:number(state,@"idle")];
            if (personal && number(state,@"idle")==5) [self row:@"Idle lock is off" detail:@"The screen locks when you lock it or suspend."];
            if (seat) {
                [self row:@"Lock right away" detail:@"Press Super+L, or click the star in the top panel and choose Lock Screen."];
            } else {
                [self row:@"Session locking" detail:@"Lock the host computer to secure this session."];
            }
            if (number(state,@"idleFailed")) [self row:@"Automatic lock" detail:@"Unavailable"];
            if (personal) {
                [self heading:@"Signing Out"];
                [self check:@"Show running Terminal commands when leaving"
                     detail:@"Lists active commands in the Restart, Shut Down and Log Out confirmation without blocking."
                        key:@"session.terminalWarning"
                         on:field(state,@"terminalExitWarning") ? number(state,@"terminalExitWarning") : YES];
            }
            break;
        }
        case 3:
            [self displays];
            [self buttons:[NSArray arrayWithObject:[self button:@"Change Wallpaper…" key:@"wallpaper.link"]]];
            break;
        case 4: {
            if (browsing) { [self backgrounds]; break; }
            [self syncFolio];
            [self folios];
            if (folioEdit || folioSharing) break;
            [self heading:@"Appearance mode"];
            [self appearance];
            break;
        }
        case 5:
            [self heading:@"Desktop"];
            [self choice:@"Font family" key:@"family" items:field(state,@"fonts") index:[field(state,@"fonts") indexOfObject:text(state,@"font_family")]];
            [self slider:@"Text size" key:@"fontSize" min:10 max:22 value:number(state,@"font_size")];
            [self sample:@"The quick brown fox jumps over the lazy dog." face:text(state,@"font_family") size:number(state,@"font_size")];
            [self heading:@"Terminal"];
            [self choice:@"Terminal font" key:@"terminalFont" items:field(state,@"terminalFonts") index:number(state,@"terminalIndex")];
            [self slider:@"Terminal size" key:@"terminalSize" min:9 max:28 value:number(state,@"terminalSize")];
            [self sample:@"~/src  git:main  $  0O 1il  {} []" face:text(state,@"terminalFace") size:number(state,@"terminalSize")];
            [self buttons:[NSArray arrayWithObject:[self button:@"Restore font defaults" key:@"resetFont"]]]; break;
        case 6: [self powerPage:seat && personal]; break;
        case 7: {
            [self heading:@"Dock"];
            [self choice:@"Dock icons" key:@"size" items:words(@"Small|Medium|Large") index:number(state,@"size")];
            if (field(state,@"position"))
                [self choice:@"Dock position" key:@"position" items:words(@"Bottom|Left|Right") index:number(state,@"position")];
            if (field(state,@"dodge"))
                [self choice:@"Dock visibility" key:@"dodge" items:words(@"Always visible|Dodge windows") index:number(state,@"dodge")];
            if (field(state,@"tabletDock"))
                [self choice:@"Tablet Dock" detail:@"Automatic keeps the Dock at the bottom of the built-in display in tablet mode."
                    key:@"tabletDock" items:words(@"Automatic|Always visible at preferred edge|Same as desktop")
                    index:number(state,@"tabletDock")];

            [self heading:@"Desktop Widgets"];
            [self check:@"Show widgets on desktop" key:@"widgets.enabled" on:field(state,@"widgetsEnabled") ? number(state,@"widgetsEnabled") : YES];
            [self row:@"Placed widgets" detail:number(state,@"widgetsCount") ? [NSString stringWithFormat:@"%ld on desktop", (long)number(state,@"widgetsCount")] : @"None placed"];
            [self buttons:[NSArray arrayWithObjects:[self button:@"Browse Widgets…" key:@"widgets.browse"], [self button:@"Create My Widget…" key:@"widgets.create"], nil]];
            break;
        }
        case 21: {
            [self heading:@"Clock"];
            // The first choice follows the country of the Formats row below, and is named after that row.
            if (field(state,@"clockFormat"))
                [self choice:@"Clock format" key:@"clock.format" items:words(@"Same as Formats|12-Hour (AM/PM)|24-Hour") index:number(state,@"clockFormat")];
            [self timeZoneRow];
            if (field(state,@"formats")) [self heading:@"Region"];
            [self formatsRow];

            [self placeRows];
            break;
        }
        case 8: {
            NSDictionary *defs=field(state,@"defaults");
            NSDictionary *sections=field(state,@"defaultSections");
            NSArray *common=field(sections,@"common");
            if (![common count]) {
                NSMutableArray *fallback=[NSMutableArray array];
                for (NSString *k in words(@"Terminal|Web links|Email|Folders|Plain text|Markdown|PDF|Images|JPEG|PNG|Audio|Video & streams|Feeds|Calendar|Contacts|Font files|Archives|Packages"))
                    if (field(defs,k)) [fallback addObject:[NSDictionary dictionaryWithObjectsAndKeys:k,@"key",k,@"label",nil]];
                common=fallback;
            }
            for (NSDictionary *row in common) {
                NSString *key=text(row,@"key"), *label=text(row,@"label");
                NSDictionary *d=field(defs,key);
                if (!d) continue;
                NSMutableArray *names=[NSMutableArray array];
                for (id name in field(d,@"names"))
                    [names addObject:[name isKindOfClass:[NSString class]] && [name length] ? name : @"Not set"];
                NSInteger index=number(d,@"index");
                if (index<0 || index>=(NSInteger)[names count]) {
                    // Append the placeholder so application indices stay unchanged.
                    index=[names count];
                    [names addObject:@"Not set"];
                }
                [self choice:[label length] ? label : key key:key items:names index:(int)index];
            }
            NSArray *protocols=field(sections,@"protocols");
            if ([protocols count]) {
                [self heading:@"Other Links"];
                [self help:@"Link types handled by installed applications."];
                for (NSDictionary *row in protocols) {
                    NSString *key=text(row,@"key"), *label=text(row,@"label");
                    NSDictionary *d=field(defs,key);
                    if (!d) continue;
                    NSMutableArray *names=[NSMutableArray array];
                    for (id name in field(d,@"names"))
                        [names addObject:[name isKindOfClass:[NSString class]] && [name length] ? name : @"Not set"];
                    NSInteger index=number(d,@"index");
                    if (index<0 || index>=(NSInteger)[names count]) {
                        index=[names count];
                        [names addObject:@"Not set"];
                    }
                    [self choice:[label length] ? label : key key:key items:names index:(int)index];
                }
            }
            NSArray *types=field(sections,@"types");
            if ([types count]) {
                [self heading:@"File Types"];
                defaultsFilter=[self input:@"" key:@"defaults.filter"];
                [(LMLabeledField *)defaultsFilter setSearchMode:YES];
                [[defaultsFilter cell] setPlaceholderString:@"Search by file type or extension"];
                [form addRow:@"Filter file types" controls:[NSArray arrayWithObject:defaultsFilter]];
                NSString *q=[[defaultsFilter stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                NSArray *qTerms=[q length] ? [q componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : nil;
                NSMutableArray *matched=[NSMutableArray array];
                NSUInteger multiCount=0;
                for (NSDictionary *row in types) {
                    if (number(row,@"multi")) multiCount++;
                    if ([qTerms count]) {
                        if (matchesSearch(qTerms,text(row,@"label"),text(row,@"search")))
                            [matched addObject:row];
                    } else if (showAllFileTypes || number(row,@"multi")) {
                        [matched addObject:row];
                    }
                }
                NSUInteger limit=[qTerms count] ? 60 : (showAllFileTypes ? 200 : 40);
                NSUInteger count=MIN([matched count],limit);
                for (NSUInteger idx=0; idx<count; idx++) {
                    NSDictionary *row=[matched objectAtIndex:idx];
                    NSString *key=text(row,@"key"), *label=text(row,@"label");
                    NSDictionary *d=field(defs,key);
                    if (!d) continue;
                    NSMutableArray *names=[NSMutableArray array];
                    for (id name in field(d,@"names"))
                        [names addObject:[name isKindOfClass:[NSString class]] && [name length] ? name : @"Not set"];
                    NSInteger index=number(d,@"index");
                    if (index<0 || index>=(NSInteger)[names count]) {
                        index=[names count];
                        [names addObject:@"Not set"];
                    }
                    [self choice:[label length] ? label : key key:key items:names index:(int)index];
                }
                if ([qTerms count] && ![matched count]) {
                    [self help:@"No matching file types."];
                } else if ([matched count]>limit) {
                    [self help:[NSString stringWithFormat:@"Showing %lu of %lu matching file types. Refine the filter to narrow the list.",
                        (unsigned long)limit,(unsigned long)[matched count]]];
                } else if (![qTerms count] && !multiCount && !showAllFileTypes) {
                    [self help:@"Type a format or extension above, or browse all registered MIME types."];
                }
                if (![qTerms count] && ([types count]>multiCount || showAllFileTypes)) {
                    NSString *toggleTitle=showAllFileTypes
                        ? @"Show fewer file types"
                        : [NSString stringWithFormat:@"Show all %lu file types",(unsigned long)[types count]];
                    [self buttons:[NSArray arrayWithObject:[self button:toggleTitle key:@"defaults.toggleAll"]]];
                }
            } else {
                defaultsFilter=nil;
            }
            if (![order count]) {
                [self row:@"File associations" detail:@"No registered applications"];
            } else {
                NSButton *reset=[self button:@"Restore Default Apps" key:@"defaults.reset"];
                [reset setEnabled:sections ? (BOOL)number(sections,@"hasCustom") : YES];
                [self buttons:[NSArray arrayWithObject:reset]];
            }
            break;
        }
        case 13: {
            NSDictionary *history=field(state,@"clipboard");
            BOOL available=number(history,@"available");
            BOOL enabled=number(history,@"enabled");
            BOOL persist=[history objectForKey:@"persist"] ? number(history,@"persist") : YES;
            NSSwitch *toggle=[self check:@"Clipboard History"
                detail:[self shortcutHint:@"Keep up to 20 recent copies for quick recall" command:@"clipboard" fallback:@"Super+V"]
                   key:@"clipboard" on:enabled];
            [toggle setEnabled:available || enabled];
            NSSwitch *images=[self check:@"Remember Images"
                detail:@"Include copied screenshots and pictures in history."
                   key:@"clipboard.images" on:number(history,@"images")];
            [images setEnabled:available];
            NSSwitch *panelToggle=[self check:@"Show in top panel"
                detail:@"Display a quick-access clipboard icon on the top bar."
                   key:@"clipboard.panel"
                    on:[history objectForKey:@"panel"] ? number(history,@"panel") : YES];
            [panelToggle setEnabled:available];
            NSSwitch *persistToggle=[self check:@"Keep history across logins"
                detail:@"Save history privately in your account across sign-out and restart."
                   key:@"clipboard.persist" on:persist];
            [persistToggle setEnabled:available];
            NSSwitch *lockToggle=[self check:@"Clear when screen locks"
                detail:@"Erase history on screen lock. Passwords can appear if an app doesn’t mark them private."
                   key:@"clipboard.lock" on:number(history,@"clearOnLock")];
            [lockToggle setEnabled:available];
            if (!available) [self help:@"Clipboard access is unavailable. Open history to try again."];
            if ([text(history,@"error") length]) [self help:text(history,@"error")];
            [self buttons:[NSArray arrayWithObject:[self button:@"Open Clipboard History…" key:@"clipboard.show"]]];
            break;
        }
        case 14: [self aboutPage]; break;
        case 15: [self bluetoothPage]; break;
        case 16: [self continuityPage]; break;
        case 17: [self actionsAndAIPage]; break;
        case 18: [self printersPage]; break;
        case 19: [self privacyPage]; break;
        case 20: [self castingPage]; break;
        case 22: [self backupsPage]; break;
        case FirewallPage: [self firewallPage]; break;
        case 12: [self notifications]; break;
        case 11: [self users]; break;
        case 10: [self inputDevices]; break;
        case 9: [self onlineAccounts]; break;
    }
}
- (void)drawRect:(NSRect)dirty {
    [LMColorWindowBg() set]; NSRectFill([self bounds]);
    if (![sidebar isHidden]) {
        NSRect r=[sidebar frame]; r.origin.y=0; r.size.height=NSHeight([self bounds]);
        [LMColorSidebarBg() set]; NSRectFill(r);
        [LMColorBorder() set]; NSRectFill(NSMakeRect(rtl ? NSMinX(r) : NSMaxX(r)-1,0,1,NSHeight(r)));
    }
}
- (void)drawPane:(NSView *)pane {
    [LMColorSidebarBg() set]; NSRectFill([pane bounds]);
    LMPalette p=LMPaletteCurrent();
    if (!visibleCount) {
        LMLabel(@"No matches",LMSpace4,LMSpace4,NSWidth([pane bounds])-LMSpace7,LMTypeLabelSize,YES,p.ink);
        if (compact) LMLabel(@"Press Escape to clear the search.",LMSpace4,LMSpace9,NSWidth([pane bounds])-LMSpace7,LMTypeLabelSize,NO,p.muted);
    }
    for (int i=0;i<visibleCount;i++) {
        SidebarRow row=visible[i];
        NSRect r=row.rect;
        if (row.divider) {
            [LMColorBorder() setFill];
            NSRectFill(NSMakeRect(NSMinX(r)+LMSpace2,NSMinY(r)-LMSpace2,NSWidth(r)-LMSpace4,LMStrokeRule));
        }
        [list drawRowBackground:i inRect:NSInsetRect(r,0,1) selected:i==selected];
    }
    for (int i=0;i<visibleCount;i++) {
        [list drawSelectionForRow:i inRect:NSInsetRect(visible[i].rect,0,1)];
    }
    for (int i=0;i<visibleCount;i++) {
        SidebarRow row=visible[i];
        NSRect r=row.rect;
        CGFloat x=NSMinX(r)+LMSpace2, y=NSMinY(r)+LMSpace2;
        CGFloat ix=rtl ? NSMaxX(r)-LMSpace7 : x, iy=NSMidY(r)-LMSizeIcon/2;
        CGFloat iconScale=[list iconScaleForRow:i];
        if (iconScale<0.999) {
            [NSGraphicsContext saveGraphicsState];
            NSAffineTransform *xf=[NSAffineTransform transform];
            [xf translateXBy:ix+LMSizeIcon/2 yBy:iy+LMSizeIcon/2];
            [xf scaleBy:iconScale];
            [xf translateXBy:-(ix+LMSizeIcon/2) yBy:-(iy+LMSizeIcon/2)];
            [xf concat];
            drawCategory(row.item->page,ix,iy,selected==i ? p.accentText : p.muted);
            [NSGraphicsContext restoreGraphicsState];
        } else {
            drawCategory(row.item->page,ix,iy,selected==i ? p.accentText : p.muted);
        }
        if (!rtl) x+=LMSizeIcon+LMSpace2;
        CGFloat width=NSWidth(r)-(LMSizeIcon+LMSpace2*3);
        LMLabel(row.destination ? row.destination->name : row.item->title,x,y,width,LMTypeLabelSize*scale,i==selected,p.ink);
        if (row.destination) LMLabel(row.item->title,x,y+LMTypeLabelHeight*scale,width,LMTypeCaptionSize*scale,NO,p.muted);
    }
}
- (NSString *)dodgeHint {
    NSArray *edges=words(@"bottom|left|right");
    return [NSString stringWithFormat:@"Move the pointer to the %@ edge to reveal the dock.",
        [edges objectAtIndex:MIN((NSUInteger)number(state,@"position"),[edges count]-1)]];
}
// Puts words under the row of a control that is on the page, and says whether it did. A row says one thing.
- (BOOL)say:(NSString *)words error:(BOOL)error under:(NSString *)key now:(NSMutableSet *)now {
    NSView *control=key ? [nextControls objectForKey:key] : nil;
    if (![words length] || ![control isKindOfClass:[NSView class]] || [now containsObject:key]) return NO;
    if (![form setNote:words error:error under:control key:key]) return NO;
    [now addObject:key]; [spoken addObject:key]; [placed addObject:words];
    return YES;
}
// Every sentence that answers one control goes under that control's row. -message has what is left:
// what is about the whole page, and what nobody on the page asked for.
- (void)placeNotes {
    NSMutableSet *now=[NSMutableSet set];
    if (answered) [self say:[answered objectAtIndex:1] error:[[answered objectAtIndex:2] boolValue] under:[answered objectAtIndex:0] now:now];
    if (number(state,@"notePage")==page) {
        NSString *request=text(state,@"noteFor"), *key=[askedBy objectForKey:request];
        // Remove My Place goes when the place does, so what it did is said where a place is set.
        if ([request isEqual:@"place.clear"] && ![nextControls objectForKey:key]) key=@"place.name";
        if ([request isEqual:@"place.set"] && (!key || ![nextControls objectForKey:@"place.name"])) {
            [placed addObject:text(state,@"note")];
            key=nil;
        }
        [self say:text(state,@"note") error:number(state,@"noteError") under:key now:now];
    }
    if (page==21) {
        NSDictionary *zone=field(state,@"timeZone");
        NSString *result=text(zone,@"result");
        [self say:[self timeZoneNote] error:!number(zone,@"busy") && [result length] && ![result isEqual:@"changed"]
            under:@"timeZone.change" now:now];
    } else if (page==7) {
        if (number(state,@"dodge")) [self say:[self dodgeHint] error:NO under:@"dodge" now:now];
    } else if (page==14) {
        NSDictionary *computer=field(state,@"computerName");
        NSString *result=text(computer,@"result");
        [self say:[self computerNameNote] error:!number(computer,@"busy") && [result length] && ![result isEqual:@"changed"]
            under:@"computerName.change" now:now];
    } else if (page==9) {
        NSDictionary *said=field(field(state,@"online"),@"row");
        NSString *service=text(said,@"service");
        [self say:formError error:YES under:@"accounts.submit" now:now];
        // This row always says something, so nothing below it moves when a sign-in starts, ends or fails.
        BOOL replied=[service isEqual:@"consent"] && [text(said,@"text") length];
        [self say:replied ? text(said,@"text") : number(field(state,@"online"),@"consent") ?
            @"Finish in the sign-in window. This page updates when you’re done." :
            @"Google, CalDAV and CardDAV use a secure sign-in window."
            error:replied && number(said,@"error") under:@"accounts.consent" now:now];
        [self say:text(said,@"text") error:number(said,@"error") under:[service isEqual:@"add"] ? @"accounts.submit" :
            [service isEqual:@"remove"] ? [@"accounts.remove." stringByAppendingString:text(said,@"id")] : nil now:now];
    } else if (page==20) {
        // What pairing with a device or casting to it asks for, or why it failed, under that device.
        NSDictionary *casting=field(state,@"casting");
        NSString *device=text(casting,@"errorTarget");
        if ([device length]) [self say:text(casting,@"error") error:YES
            under:[@"cast.row." stringByAppendingString:device] now:now];
        device=text(casting,@"noteTarget");
        if ([device length]) [self say:text(casting,@"note") error:NO
            under:[@"cast.row." stringByAppendingString:device] now:now];
    } else if (page==11) {
        NSDictionary *profile=field(state,@"profile");
        [self say:text(profile,@"status") error:number(profile,@"statusError")
            under:[askedBy objectForKey:text(profile,@"statusFor")] now:now];
    } else if (page==22) {
        [self backupsPlaceNotes:now];
    } else if (page==FirewallPage) {
        [self firewallPlaceNotes:now];
    }
    // A row that has spoken keeps its room while the page is open, so nothing moves when it falls silent.
    for (NSString *key in spoken) {
        NSView *control=[nextControls objectForKey:key];
        if (![now containsObject:key] && [control isKindOfClass:[NSView class]]) [form setNote:@"" error:NO under:control key:key];
    }
}
// Whether the strip still has to say this: it is not already under a row.
- (BOOL)strip:(NSString *)words { return [words length] && ![placed containsObject:words]; }
- (NSString *)message {
    if (!visibleCount) return @"";
    if (answered && [self strip:[answered objectAtIndex:1]]) return [answered objectAtIndex:1];
    NSString *said=nil;
#define SAID(words) if ([self strip:(said=(words))]) return said
    if (page==15) SAID(text(field(state,@"bluetooth"),@"error"));
    if (page==18) SAID(text(field(state,@"printers"),@"error"));
    if (page==10) {
        SAID(text(field(state,@"dictation"),@"error"));
        SAID(text(field(state,@"dictation"),@"note"));
    }
    if (page==16) {
        SAID(text(field(state,@"continuity"),@"error"));
        SAID(text(field(state,@"continuity"),@"note"));
    }
    if (page==20) {
        SAID(text(field(state,@"casting"),@"error"));
        SAID(text(field(state,@"casting"),@"note"));
    }
    if (page==22) {
        SAID(text(field(state,@"backups"),@"error"));
        SAID(text(field(state,@"backups"),@"note"));
    }
    if (page==17) {
        SAID(text(field(state,@"assistant"),@"error"));
        SAID(text(field(state,@"mcp"),@"error"));
        if (number(state,@"notePage")==17) SAID(text(state,@"note"));
        SAID(text(field(state,@"localModels"),@"status"));
        SAID(text(field(state,@"assistant"),@"note"));
        SAID(text(field(state,@"mcp"),@"note"));
    }
    if (page==9) {
        NSDictionary *online=field(state,@"online");
        SAID(formError);
        SAID(text(online,@"error"));
        // What a control says is under it. Here only when that control is not on the page.
        SAID(text(field(online,@"row"),@"text"));
        SAID(text(online,@"note"));
    }
    if (page==11) SAID(text(field(state,@"profile"),@"status"));
    if (page==21) SAID([self timeZoneNote]);
    if (page==14) SAID([self computerNameNote]);
    if (page==FirewallPage) SAID(text(field(state,@"firewall"),@"error"));
    if (number(state,@"notePage")==page) SAID(text(state,@"note"));
    if (page==7 && number(state,@"dodge")) SAID([self dodgeHint]);
    if (page==3) SAID(text(field(state,@"screens"),@"message"));
#undef SAID
    return number(state,@"personal") ? @"" : @"Preview changes last for this session.";
}
#include "NativeFirewall.inc"
@end

@interface SettingsApp : NSObject {
    SettingsView *settings;     // in its window, which stays
}
@end

#include "NativeBackupsControls.inc"

@implementation SettingsApp
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSRect r=NSMakeRect(0,0,872,640);
    NSWindow *window=[[SettingsWindow alloc] initWithContentRect:r
        styleMask:NSTitledWindowMask|NSClosableWindowMask|NSMiniaturizableWindowMask|NSResizableWindowMask
        backing:NSBackingStoreBuffered defer:NO];
    [window setContentMinSize:NSMakeSize(LMLayoutCompactMin,300)];
    [window setAcceptsMouseMovedEvents:YES];
    [window setTitle:@"System Settings"];
    settings=[[[SettingsView alloc] initWithFrame:r] autorelease];
    [settings registerForDraggedTypes:[NSArray arrayWithObject:NSFilenamesPboardType]];
    [window setContentView:settings]; [window setDelegate:settings];
    // GNUstep inserts a second application menu if the first title differs from the process name.
    NSMenu *menu=LMUtilityMenu([[NSProcessInfo processInfo] processName],@"View",YES);
    [[[NSApp mainMenu] itemAtIndex:0] setTitle:@"System Settings"];
    [[menu addItemWithTitle:@"Search Settings" action:@selector(search) keyEquivalent:@"f"] setTarget:settings];
    [[menu addItemWithTitle:@"Back" action:@selector(historyBack:) keyEquivalent:@""] setTarget:settings];
    [[menu addItemWithTitle:@"Forward" action:@selector(historyForward:) keyEquivalent:@""] setTarget:settings];
    // Asked to stop while it draws, Settings quits after the event, not inside the signal.
    [[LMLifetime shared] handleTerminationOnMainThread];
    [window center];
    // The window opens with its first state, not empty before it. A service that takes its time does not hide it.
    [settings performSelector:@selector(openWindow) withObject:nil afterDelay:1];
}
// A photo nobody is waiting for is not left behind.
- (void)applicationWillTerminate:(NSNotification *)note {
    if (!photoSent) LMCameraForgetPhotos();
    [settings leaveUsage];
}
@end

int main(void) {
    int dupFd=dup(0);
    if (dupFd>=0) {
        fcntl(dupFd,F_SETFD,FD_CLOEXEC);
        settingsSocketFd=dupFd;
        int devNull=open("/dev/null",O_RDONLY);
        if (devNull>=0) { dup2(devNull,0); close(devNull); }
    } else {
        fcntl(0,F_SETFD,FD_CLOEXEC);
    }
    // The paper on the Stylus tab hears the pen itself: its pressure and its side buttons.
    setenv("LUMEN_PEN","1",1);
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    [SettingsApplication sharedApplication];
    SettingsApp *delegate=[SettingsApp new];
    [NSApp setDelegate:delegate]; [NSApp run];
    [delegate release]; [pool drain]; return 0;
}
