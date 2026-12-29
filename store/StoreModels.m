// SPDX-License-Identifier: GPL-2.0-or-later
#import "StoreModels.h"
#include <ctype.h>
#include <string.h>

#define SET_COPY(ivar, val) do { NSString *_c = [(val) copy]; [(ivar) release]; (ivar) = _c; } while (0)
#define SET_RETAIN(ivar, val) do { id _r = [(val) retain]; [(ivar) release]; (ivar) = _r; } while (0)

@implementation StorePackage
// A provider key is deliberately outside the APT name grammar. Do not use
// display names, translated titles or the package name as a transaction ID.
+ (StorePackage *)edition:(NSDictionary *)data provider:(NSString *)provider {
    if (![[data objectForKey:@"id"] length] || ![[data objectForKey:@"name"] length]) return nil;
    StorePackage *pkg = [[[self alloc] init] autorelease];
    NSMutableDictionary *item = [NSMutableDictionary dictionaryWithDictionary:data];
    [item setObject:provider forKey:@"provider"];
    pkg->edition = [item copy];
    [pkg setName:[NSString stringWithFormat:@"%@:%@", provider, [data objectForKey:@"id"]]];
    [pkg setDisplayName:[data objectForKey:@"title"] ?: [data objectForKey:@"name"]];
    [pkg setSummary:[data objectForKey:@"summary"]];
    [pkg setFullDescription:[data objectForKey:@"description"]];
    [pkg setVersion:[data objectForKey:@"version"]];
    [pkg setInstalledVersion:[data objectForKey:@"installedVersion"]];
    [pkg setInstalled:[[data objectForKey:@"installed"] boolValue]];
    [pkg setUpgradable:[[data objectForKey:@"upgradable"] boolValue]];
    [pkg setMaintainer:[data objectForKey:@"publisher"]];
    NSString *group = [data objectForKey:@"category"] ?: @"";
    [pkg setSection:group];
    if ([group isEqual:@"Create"] || [group isEqual:@"Graphics"]) [pkg setCategory:StoreCategoryCreate];
    else if ([group isEqual:@"Developer"] || [group isEqual:@"Development"]) [pkg setCategory:StoreCategoryDeveloper];
    else if ([group isEqual:@"Internet"] || [group isEqual:@"Network"] || [group hasPrefix:@"Audio"] || [group isEqual:@"Video"]) [pkg setCategory:StoreCategoryInternet];
    else if ([group hasPrefix:@"Game"]) [pkg setCategory:StoreCategoryGames];
    else if ([group isEqual:@"Science"] || [group isEqual:@"Education"]) [pkg setCategory:StoreCategoryScience];
    else if ([group isEqual:@"System"] || [group isEqual:@"Settings"]) [pkg setCategory:StoreCategorySystem];
    else [pkg setCategory:StoreCategoryProductivity];
    return pkg;
}
- (NSDictionary *)edition { return edition; }
- (NSString *)packageID { return [edition objectForKey:@"name"] ?: name; }
- (NSString *)provider { return [edition objectForKey:@"provider"] ?: @"apt"; }
- (NSString *)sourceTitle {
    if (!edition) return [self installsSnap] ? @"System software from the Snap Store" : @"System software";
    if ([[self provider] isEqual:@"snap"]) return @"Snap Store";
    return [NSString stringWithFormat:@"%@ · Flatpak", [edition objectForKey:@"origin"] ?: @"Local"];
}
// Ubuntu uses both "Installs Firefox snap ..." and "Transitional package
// - chromium-browser -> chromium snap". Language packs use the latter too,
// but depend on the browser. Snap support alone is also inconclusive.
- (BOOL)requiresSnapd { return requiresSnapd; }
- (void)setRequiresSnapd:(BOOL)value { requiresSnapd = value; }
- (BOOL)installsSnap {
    if (edition || !requiresSnapd) return NO;
    NSString *text = [[self summary] lowercaseString];
    return ([text hasPrefix:@"installs "] && ([text hasSuffix:@" snap"] ||
        [text rangeOfString:@" snap and "].location != NSNotFound)) ||
        ([text hasPrefix:@"transitional package "] && [text hasSuffix:@" snap"] &&
         [text rangeOfString:@" -> "].location != NSNotFound);
}
- (BOOL)isPackageGroup {
    if (edition) return NO;
    NSString *text = [[self summary] lowercaseString];
    return [self installsSnap] || [text hasSuffix:@"(metapackage)"] ||
        [text rangeOfString:@"transitional package"].location != NSNotFound;
}
- (NSString *)cardSummary {
    if ([self installsSnap]) return @"For everyone on this computer";
    NSString *text = [self summary];
    if (!edition && [text hasSuffix:@")"]) {
        NSRange start = [text rangeOfString:@" (" options:NSBackwardsSearch];
        if (start.location != NSNotFound) {
            NSString *suffix = [[text substringFromIndex:start.location] lowercaseString];
            if ([suffix isEqual:@" (transitional package)"] || [suffix isEqual:@" (metapackage)"])
                return [text substringToIndex:start.location];
        }
    }
    return text;
}
- (NSString *)cardState {
    NSString *state = nil;
    if (upgradable) state = @"Update available";
    else if (installed) state = @"Installed";
    NSString *source = edition ? [self sourceTitle] : [self installsSnap] ? @"From the Snap Store" :
        component ? @"System component" : nil;
    if (state) return source ? [NSString stringWithFormat:@"%@ · %@", source, state] : state;
    if (source) return edition || component ? source : [NSString stringWithFormat:@"%@ · %@", source, [self categoryTitle]];
    if ([self isPackageGroup] || !installedSizeKB) return [self categoryTitle];
    return [NSString stringWithFormat:@"%@   ·   %@", [self categoryTitle], [self formattedInstalledSize]];
}
- (NSImage *)artwork { return artwork; }
- (void)setArtwork:(NSImage *)image { SET_RETAIN(artwork, image); }
- (void)dealloc {
    [name release]; [displayName release]; [summary release]; [fullDescription release];
    [version release]; [installedVersion release]; [section release]; [architecture release];
    [maintainer release]; [homepage release]; [depends release]; [localDebPath release];
    [debContents release]; [edition release]; [artwork release]; [appName release];
    [super dealloc];
}
- (NSString *)name { return name ?: @""; }
- (void)setName:(NSString *)v { SET_COPY(name, v); }
- (NSString *)displayName {
    NSString *own = __atomic_load_n(&appName, __ATOMIC_ACQUIRE);
    return own ?: displayName ?: [self name];
}
- (void)adoptAppName:(NSString *)v {
    if (!appName && [v length]) __atomic_store_n(&appName, [v copy], __ATOMIC_RELEASE);
}
- (BOOL)isComponent { return component; }
- (void)setComponent:(BOOL)v { component = v; }
- (void)setDisplayName:(NSString *)v { SET_COPY(displayName, v); }
- (NSString *)summary { return summary ?: @""; }
- (void)setSummary:(NSString *)v { SET_COPY(summary, v); }
- (NSString *)fullDescription { return fullDescription ?: [self summary]; }
- (void)setFullDescription:(NSString *)v { SET_COPY(fullDescription, v); }
- (NSString *)version { return version ?: @""; }
- (void)setVersion:(NSString *)v { SET_COPY(version, v); }
- (NSString *)installedVersion { return installedVersion ?: @""; }
- (void)setInstalledVersion:(NSString *)v { SET_COPY(installedVersion, v); }
- (NSString *)section { return section ?: @"misc"; }
- (void)setSection:(NSString *)v { SET_COPY(section, v); }
- (NSString *)architecture { return architecture ?: @"amd64"; }
- (void)setArchitecture:(NSString *)v { SET_COPY(architecture, v); }
- (NSString *)maintainer { return maintainer ?: @""; }
- (void)setMaintainer:(NSString *)v { SET_COPY(maintainer, v); }
- (NSString *)homepage { return homepage ?: @""; }
- (void)setHomepage:(NSString *)v { SET_COPY(homepage, v); }
- (NSString *)depends { return depends ?: @""; }
- (void)setDepends:(NSString *)v { SET_COPY(depends, v); }
- (NSString *)localDebPath { return localDebPath; }
- (void)setLocalDebPath:(NSString *)v { SET_COPY(localDebPath, v); }
- (NSString *)debContents { return debContents ?: @""; }
- (void)setDebContents:(NSString *)v { SET_COPY(debContents, v); }
- (long long)installedSizeKB { return installedSizeKB; }
- (void)setInstalledSizeKB:(long long)v { installedSizeKB = v; }
- (long long)downloadSizeBytes { return downloadSizeBytes; }
- (void)setDownloadSizeBytes:(long long)v { downloadSizeBytes = v; }
- (BOOL)isInstalled { return installed; }
- (void)setInstalled:(BOOL)v { installed = v; }
- (BOOL)isUpgradable { return upgradable; }
- (void)setUpgradable:(BOOL)v { upgradable = v; }
- (BOOL)isHeldBack { return heldBack; }
- (void)setHeldBack:(BOOL)v { heldBack = v; }
- (BOOL)isFeatured { return featured; }
- (void)setFeatured:(BOOL)v { featured = v; }
- (BOOL)detailsLoaded { return detailsLoaded; }
- (void)setDetailsLoaded:(BOOL)v { detailsLoaded = v; }
- (StoreCategory)category { return category; }
- (void)setCategory:(StoreCategory)v { category = v; }

- (NSString *)formattedInstalledSize {
    if (installedSizeKB <= 0) return @"--";
    if (installedSizeKB >= 1024 * 1024) {
        return [NSString stringWithFormat:@"%.1f GB", (double)installedSizeKB / (1024.0 * 1024.0)];
    }
    if (installedSizeKB >= 1024) {
        return [NSString stringWithFormat:@"%.1f MB", (double)installedSizeKB / 1024.0];
    }
    return [NSString stringWithFormat:@"%lld KB", installedSizeKB];
}

- (NSString *)categoryTitle {
    return [StoreValidators titleForCategory:category];
}

- (NSString *)monogram {
    NSString *d = [self displayName];
    if (![d length]) return @"PK";
    NSArray *parts = [d componentsSeparatedByCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:@" .-_/"]];
    NSMutableString *out = [NSMutableString string];
    for (NSString *p in parts) {
        if ([p length] && [out length] < 2) {
            [out appendString:[[p substringToIndex:1] uppercaseString]];
        }
    }
    if ([out length] < 2 && [d length] >= 2) {
        return [[d substringToIndex:2] uppercaseString];
    }
    return [out length] ? (NSString *)out : @"PK";
}

@end

// "archive.ubuntu.com/ubuntu" for each address APT prints about that source.
static NSString *placeOf(NSString *address) {
    NSRange scheme = [address rangeOfString:@":/"];
    if (scheme.location == NSNotFound) return nil;
    NSString *place = [address substringFromIndex:scheme.location + 1];
    NSRange lists = [place rangeOfString:@"/dists/"];
    if (lists.location == NSNotFound) lists = [place rangeOfString:@"/./"];
    if (lists.location != NSNotFound) place = [place substringToIndex:lists.location];
    if ([address hasPrefix:@"file:"]) {
        while ([place hasPrefix:@"//"]) place = [place substringFromIndex:1];
    } else while ([place hasPrefix:@"/"]) place = [place substringFromIndex:1];
    while ([place length] > 1 && [place hasSuffix:@"/"]) place = [place substringToIndex:[place length] - 1];
    return place;
}

@implementation StoreRepository
- (void)dealloc {
    [repoId release]; [filePath release]; [format release]; [uris release];
    [suites release]; [components release]; [signedBy release];
    [super dealloc];
}
- (NSString *)repoId { return repoId ?: @""; }
- (void)setRepoId:(NSString *)v { SET_COPY(repoId, v); }
- (NSString *)filePath { return filePath ?: @""; }
- (void)setFilePath:(NSString *)v { SET_COPY(filePath, v); }
- (NSString *)format { return format ?: @"APT"; }
- (void)setFormat:(NSString *)v { SET_COPY(format, v); }
- (NSString *)uris { return uris ?: @""; }
- (void)setUris:(NSString *)v { SET_COPY(uris, v); }
- (NSString *)suites { return suites ?: @""; }
- (void)setSuites:(NSString *)v { SET_COPY(suites, v); }
- (NSString *)components { return components ?: @""; }
- (void)setComponents:(NSString *)v { SET_COPY(components, v); }
- (NSString *)signedBy { return signedBy ?: @""; }
- (void)setSignedBy:(NSString *)v { SET_COPY(signedBy, v); }
- (BOOL)isEnabled { return enabled; }
- (void)setEnabled:(BOOL)v { enabled = v; }
- (BOOL)isManagedByStore { return managedByStore; }
- (void)setManagedByStore:(BOOL)v { managedByStore = v; }
- (BOOL)isSourceCode { return sourceCode; }
- (void)setSourceCode:(BOOL)v { sourceCode = v; }

- (NSArray *)addresses {
    NSMutableArray *found = [NSMutableArray array];
    for (NSString *word in [uris componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]])
        if ([word length]) [found addObject:word];
    return found;
}
- (NSString *)host {
    return [[NSURL URLWithString:[[self addresses] firstObject] ?: @""] host];
}
// Only Ubuntu's own computers, or a copy that is checked with Ubuntu's key, may go by its name.
- (BOOL)isFromUbuntu {
    return [[self host] hasSuffix:@".ubuntu.com"] ||
        [signedBy isEqual:@"/usr/share/keyrings/ubuntu-archive-keyring.gpg"];
}
// "resolute-security" is the security updates of the release resolute.
- (NSSet *)ubuntuParts {
    NSMutableSet *parts = [NSMutableSet set];
    for (NSString *suite in [suites componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]) {
        if (![suite length]) continue;
        NSRange dash = [suite rangeOfString:@"-" options:NSBackwardsSearch];
        [parts addObject:dash.location == NSNotFound ? @"" : [suite substringFromIndex:NSMaxRange(dash)]];
    }
    return parts;
}
- (NSString *)displayName {
    if ([[self repoId] length]) return repoId;
    if ([[filePath lastPathComponent] isEqual:@"lumenstep.sources"]) return @"LumenStep";
    if ([self isFromUbuntu]) {
        if (sourceCode) return @"Ubuntu program code";
        if ([[self host] isEqual:@"esm.ubuntu.com"]) return @"Ubuntu Pro security updates";
        NSSet *parts = [self ubuntuParts];
        NSString *only = [parts count] == 1 ? [parts anyObject] : nil;
        return [only isEqual:@"security"] ? @"Ubuntu security updates" :
            [only isEqual:@"updates"] ? @"Ubuntu recommended updates" :
            [only isEqual:@"backports"] ? @"Newer versions from Ubuntu" :
            [only isEqual:@"proposed"] ? @"Ubuntu updates still being tested" : @"Ubuntu";
    }
    NSArray *path = [[[NSURL URLWithString:[[self addresses] firstObject] ?: @""] path] pathComponents];
    // https://ppa.launchpadcontent.net/OWNER/NAME/ubuntu
    if ([[self host] hasPrefix:@"ppa.launchpad"] && [path count] > 2)
        return [NSString stringWithFormat:@"%@ by %@", [path objectAtIndex:2], [path objectAtIndex:1]];
    return [self host] ?: @"A folder on this computer";
}
- (NSString *)purpose {
    if (sourceCode) return @"What programs are made from. Only people who write software need it.";
    if ([[filePath lastPathComponent] isEqual:@"lumenstep.sources"]) return @"The desktop and its apps, and their updates.";
    if (![self isFromUbuntu]) return nil;
    NSSet *parts = [self ubuntuParts];
    NSMutableArray *brings = [NSMutableArray array];
    if ([parts containsObject:@""]) [brings addObject:@"apps and system software"];
    if ([parts containsObject:@"security"]) [brings addObject:@"fixes that keep this computer safe"];
    if ([parts containsObject:@"updates"]) [brings addObject:@"recommended updates"];
    if ([parts containsObject:@"backports"]) [brings addObject:@"newer versions of some apps"];
    if ([parts containsObject:@"proposed"]) [brings addObject:@"updates that are still being tested"];
    if (![brings count]) return nil;
    NSString *last = [brings lastObject], *text = last;
    if ([brings count] > 1) {
        [brings removeLastObject];
        text = [NSString stringWithFormat:@"%@ and %@", [brings componentsJoinedByString:@", "], last];
    }
    return [NSString stringWithFormat:@"%@%@.", [[text substringToIndex:1] uppercaseString], [text substringFromIndex:1]];
}
- (BOOL)isAtPlace:(NSString *)place {
    if ([place isEqual:[self filePath]]) return YES;
    for (NSString *address in [self addresses])
        if ([placeOf(address) isEqual:place]) return YES;
    return NO;
}
@end

@implementation StoreScreenshot
- (void)dealloc {
    [version release]; [smallURL release]; [fullURL release];
    [smallImage release]; [fullImage release];
    [super dealloc];
}
- (NSString *)version { return version ?: @""; }
- (void)setVersion:(NSString *)v { SET_COPY(version, v); }
- (NSString *)smallURL { return smallURL ?: @""; }
- (void)setSmallURL:(NSString *)v { SET_COPY(smallURL, v); }
- (NSString *)fullURL { return fullURL ?: @""; }
- (void)setFullURL:(NSString *)v { SET_COPY(fullURL, v); }
- (NSImage *)smallImage { return smallImage; }
- (void)setSmallImage:(NSImage *)v { SET_RETAIN(smallImage, v); }
- (NSImage *)fullImage { return fullImage; }
- (void)setFullImage:(NSImage *)v { SET_RETAIN(fullImage, v); }
@end

@implementation StoreFirmwareDevice
- (void)dealloc {
    [deviceId release]; [name release]; [vendor release]; [summary release];
    [plugin release]; [protocol release]; [currentVersion release];
    [updateVersion release]; [updateSummary release]; [updateUrgency release];
    [updateRemote release]; [updateChecksum release]; [problems release];
    [super dealloc];
}
- (NSString *)deviceId { return deviceId ?: @""; }
- (void)setDeviceId:(NSString *)v { SET_COPY(deviceId, v); }
- (NSString *)name { return name ?: @""; }
- (void)setName:(NSString *)v { SET_COPY(name, v); }
- (NSString *)vendor { return vendor ?: @""; }
- (void)setVendor:(NSString *)v { SET_COPY(vendor, v); }
- (NSString *)summary { return summary ?: @""; }
- (void)setSummary:(NSString *)v { SET_COPY(summary, v); }
- (NSString *)plugin { return plugin ?: @""; }
- (void)setPlugin:(NSString *)v { SET_COPY(plugin, v); }
- (NSString *)protocol { return protocol ?: @""; }
- (void)setProtocol:(NSString *)v { SET_COPY(protocol, v); }
- (NSString *)currentVersion { return currentVersion ?: @""; }
- (void)setCurrentVersion:(NSString *)v { SET_COPY(currentVersion, v); }
- (NSString *)updateVersion { return updateVersion ?: @""; }
- (void)setUpdateVersion:(NSString *)v { SET_COPY(updateVersion, v); }
- (NSString *)updateSummary { return updateSummary ?: @""; }
- (void)setUpdateSummary:(NSString *)v { SET_COPY(updateSummary, v); }
- (NSString *)updateUrgency { return updateUrgency ?: @""; }
- (void)setUpdateUrgency:(NSString *)v { SET_COPY(updateUrgency, v); }
- (NSString *)updateRemote { return updateRemote ?: @""; }
- (void)setUpdateRemote:(NSString *)v { SET_COPY(updateRemote, v); }
- (NSString *)updateChecksum { return updateChecksum ?: @""; }
- (void)setUpdateChecksum:(NSString *)v { SET_COPY(updateChecksum, v); }
- (NSArray *)problems { return problems ?: [NSArray array]; }
- (void)setProblems:(NSArray *)v { SET_RETAIN(problems, v); }
- (long long)updateSizeBytes { return updateSizeBytes; }
- (void)setUpdateSizeBytes:(long long)v { updateSizeBytes = v; }
- (BOOL)needsReboot { return needsReboot; }
- (void)setNeedsReboot:(BOOL)v { needsReboot = v; }
- (BOOL)needsShutdown { return needsShutdown; }
- (void)setNeedsShutdown:(BOOL)v { needsShutdown = v; }
- (BOOL)requiresAC { return requiresAC; }
- (void)setRequiresAC:(BOOL)v { requiresAC = v; }
- (BOOL)isACPowerMissing { return acPowerMissing; }
- (void)setACPowerMissing:(BOOL)v { acPowerMissing = v; }
- (BOOL)isUpdatable { return updatable; }
- (void)setUpdatable:(BOOL)v { updatable = v; }
- (BOOL)hasUpdate { return [[self updateVersion] length] > 0; }
- (NSString *)formattedUpdateSize {
    if (updateSizeBytes <= 0) return @"";
    if (updateSizeBytes >= 1024LL * 1024LL) {
        return [NSString stringWithFormat:@"%.1f MB", (double)updateSizeBytes / (1024.0 * 1024.0)];
    }
    if (updateSizeBytes >= 1024LL) {
        return [NSString stringWithFormat:@"%.0f KB", (double)updateSizeBytes / 1024.0];
    }
    return [NSString stringWithFormat:@"%lld B", updateSizeBytes];
}
@end

@implementation StoreTransactionPreview
@synthesize plan, digest, planDigest, batch, batchTargets;
- (void)dealloc {
    [plan release]; [digest release]; [planDigest release]; [batch release]; [batchTargets release];
    [action release]; [title release]; [targetName release]; [targetPath release];
    [toInstall release]; [toUpgrade release]; [toRemove release];
    [downloadSummary release]; [diskSummary release]; [rawOutput release];
    [repoId release]; [repoURI release]; [repoSuite release]; [repoComponents release];
    [repoKeyringPath release]; [keySummary release];
    [firmwareDeviceId release]; [firmwareVendor release]; [firmwareCurrentVersion release];
    [firmwareTargetVersion release]; [firmwareUpdateSummary release]; [firmwareRemote release];
    [firmwarePlanItems release]; [errorMessage release];
    [super dealloc];
}
- (NSString *)action { return action ?: @""; }
- (void)setAction:(NSString *)v { SET_COPY(action, v); }
- (NSString *)title { return title ?: @""; }
- (void)setTitle:(NSString *)v { SET_COPY(title, v); }
- (NSString *)targetName { return targetName ?: @""; }
- (void)setTargetName:(NSString *)v { SET_COPY(targetName, v); }
- (NSString *)targetPath { return targetPath ?: @""; }
- (void)setTargetPath:(NSString *)v { SET_COPY(targetPath, v); }
- (NSArray *)toInstall { return toInstall ?: [NSArray array]; }
- (void)setToInstall:(NSArray *)v { SET_RETAIN(toInstall, v); }
- (NSArray *)toUpgrade { return toUpgrade ?: [NSArray array]; }
- (void)setToUpgrade:(NSArray *)v { SET_RETAIN(toUpgrade, v); }
- (NSArray *)toRemove { return toRemove ?: [NSArray array]; }
- (void)setToRemove:(NSArray *)v { SET_RETAIN(toRemove, v); }
- (NSString *)downloadSummary { return downloadSummary ?: @""; }
- (void)setDownloadSummary:(NSString *)v { SET_COPY(downloadSummary, v); }
- (NSString *)diskSummary { return diskSummary ?: @""; }
- (void)setDiskSummary:(NSString *)v { SET_COPY(diskSummary, v); }
- (NSString *)rawOutput { return rawOutput ?: @""; }
- (void)setRawOutput:(NSString *)v { SET_COPY(rawOutput, v); }
- (NSString *)repoId { return repoId ?: @""; }
- (void)setRepoId:(NSString *)v { SET_COPY(repoId, v); }
- (NSString *)repoURI { return repoURI ?: @""; }
- (void)setRepoURI:(NSString *)v { SET_COPY(repoURI, v); }
- (NSString *)repoSuite { return repoSuite ?: @""; }
- (void)setRepoSuite:(NSString *)v { SET_COPY(repoSuite, v); }
- (NSString *)repoComponents { return repoComponents ?: @""; }
- (void)setRepoComponents:(NSString *)v { SET_COPY(repoComponents, v); }
- (NSString *)repoKeyringPath { return repoKeyringPath ?: @""; }
- (void)setRepoKeyringPath:(NSString *)v { SET_COPY(repoKeyringPath, v); }
- (NSString *)keySummary { return keySummary ?: @""; }
- (void)setKeySummary:(NSString *)v { SET_COPY(keySummary, v); }
- (NSString *)firmwareDeviceId { return firmwareDeviceId ?: @""; }
- (void)setFirmwareDeviceId:(NSString *)v { SET_COPY(firmwareDeviceId, v); }
- (NSString *)firmwareVendor { return firmwareVendor ?: @""; }
- (void)setFirmwareVendor:(NSString *)v { SET_COPY(firmwareVendor, v); }
- (NSString *)firmwareCurrentVersion { return firmwareCurrentVersion ?: @""; }
- (void)setFirmwareCurrentVersion:(NSString *)v { SET_COPY(firmwareCurrentVersion, v); }
- (NSString *)firmwareTargetVersion { return firmwareTargetVersion ?: @""; }
- (void)setFirmwareTargetVersion:(NSString *)v { SET_COPY(firmwareTargetVersion, v); }
- (NSString *)firmwareUpdateSummary { return firmwareUpdateSummary ?: @""; }
- (void)setFirmwareUpdateSummary:(NSString *)v { SET_COPY(firmwareUpdateSummary, v); }
- (NSString *)firmwareRemote { return firmwareRemote ?: @""; }
- (void)setFirmwareRemote:(NSString *)v { SET_COPY(firmwareRemote, v); }
- (NSArray *)firmwarePlanItems { return firmwarePlanItems ?: [NSArray array]; }
- (void)setFirmwarePlanItems:(NSArray *)v { SET_RETAIN(firmwarePlanItems, v); }
- (NSUInteger)firmwareUpdateCount { return firmwareUpdateCount; }
- (void)setFirmwareUpdateCount:(NSUInteger)v { firmwareUpdateCount = v; }
- (BOOL)firmwareNeedsReboot { return firmwareNeedsReboot; }
- (void)setFirmwareNeedsReboot:(BOOL)v { firmwareNeedsReboot = v; }
- (BOOL)firmwareNeedsShutdown { return firmwareNeedsShutdown; }
- (void)setFirmwareNeedsShutdown:(BOOL)v { firmwareNeedsShutdown = v; }
- (BOOL)firmwareRequiresAC { return firmwareRequiresAC; }
- (void)setFirmwareRequiresAC:(BOOL)v { firmwareRequiresAC = v; }
- (BOOL)firmwareACMissing { return firmwareACMissing; }
- (void)setFirmwareACMissing:(BOOL)v { firmwareACMissing = v; }
- (BOOL)isOk { return ok; }
- (void)setOk:(BOOL)v { ok = v; }
- (NSString *)errorMessage { return errorMessage ?: @""; }
- (void)setErrorMessage:(NSString *)v { SET_COPY(errorMessage, v); }
@end

@implementation StoreValidators

+ (BOOL)isValidPackageName:(NSString *)name {
    if (![name isKindOfClass:[NSString class]]) return NO;
    const char *s = [name UTF8String];
    if (!s) return NO;
    size_t len = strlen(s);
    if (len < 2 || len > 128) return NO;
    if (!(islower((unsigned char)s[0]) || isdigit((unsigned char)s[0]))) return NO;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)s[i];
        if (!(islower(c) || isdigit(c) || c == '+' || c == '.' || c == '-')) return NO;
    }
    return YES;
}

+ (BOOL)isValidRepoId:(NSString *)repoId {
    if (![repoId isKindOfClass:[NSString class]]) return NO;
    const char *s = [repoId UTF8String];
    if (!s) return NO;
    size_t len = strlen(s);
    if (len < 2 || len > 48) return NO;
    if (!(islower((unsigned char)s[0]) || isdigit((unsigned char)s[0]))) return NO;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)s[i];
        if (!(islower(c) || isdigit(c) || c == '-')) return NO;
    }
    return YES;
}

+ (BOOL)isValidRepoURI:(NSString *)uri allowFile:(BOOL)allowFile {
    if (![uri isKindOfClass:[NSString class]]) return NO;
    const char *s = [uri UTF8String];
    if (!s) return NO;
    size_t len = strlen(s);
    if (len < 10 || len > 512) return NO;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)s[i];
        if (c <= 0x20 || c >= 0x7f || c == '"' || c == '\'' || c == '\\' ||
            c == '#' || c == '[' || c == ']' || c == '<' || c == '>' || c == '`') {
            return NO;
        }
    }
    if (strncmp(s, "https://", 8) == 0) {
        const char *host = s + 8;
        if (!isalnum((unsigned char)host[0])) return NO;
        const char *slash = strchr(host, '/');
        size_t hlen = slash ? (size_t)(slash - host) : strlen(host);
        if (hlen < 1 || hlen > 253) return NO;
        if (strchr(host, '@') && (!slash || strchr(host, '@') < slash)) return NO;
        return YES;
    }
    if (allowFile && strncmp(s, "file:///", 8) == 0) {
        if (strstr(s + 7, "/../") != NULL || strcmp(s + len - 3, "/..") == 0) return NO;
        return YES;
    }
    return NO;
}

+ (BOOL)isValidSuite:(NSString *)suite {
    if (![suite isKindOfClass:[NSString class]]) return NO;
    const char *s = [suite UTF8String];
    if (!s) return NO;
    size_t len = strlen(s);
    if (len < 1 || len > 64) return NO;
    if (!isalnum((unsigned char)s[0]) || s[len - 1] == '/') return NO;
    if (strstr(s, "..") != NULL) return NO;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)s[i];
        if (!(isalnum(c) || c == '.' || c == '_' || c == '-' || c == '/')) return NO;
    }
    return YES;
}

+ (BOOL)isValidComponents:(NSString *)components normalizedCSV:(NSString **)outCSV {
    if (![components isKindOfClass:[NSString class]]) return NO;
    NSArray *parts = [components componentsSeparatedByCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:@", \t"]];
    NSMutableArray *clean = [NSMutableArray array];
    for (NSString *raw in parts) {
        if (![raw length]) continue;
        const char *s = [raw UTF8String];
        if (!s) return NO;
        size_t len = strlen(s);
        if (len < 1 || len > 32 || !isalnum((unsigned char)s[0])) return NO;
        for (size_t i = 0; i < len; i++) {
            unsigned char c = (unsigned char)s[i];
            if (!(isalnum(c) || c == '.' || c == '_' || c == '-')) return NO;
        }
        [clean addObject:raw];
        if ([clean count] > 8) return NO;
    }
    if (![clean count]) return NO;
    if (outCSV) *outCSV = [clean componentsJoinedByString:@","];
    return YES;
}

+ (BOOL)isValidScreenshotURL:(NSString *)urlString {
    if (![urlString isKindOfClass:[NSString class]]) return NO;
    if (![urlString hasPrefix:@"https://screenshots.debian.net/"]) return NO;
    if ([urlString length] > 512) return NO;
    NSCharacterSet *bad = [NSCharacterSet characterSetWithCharactersInString:@" \t\r\n\"'<>\\"];
    if ([urlString rangeOfCharacterFromSet:bad].location != NSNotFound) return NO;
    return YES;
}

+ (BOOL)isValidFirmwareDeviceId:(NSString *)deviceId {
    if (![deviceId isKindOfClass:[NSString class]]) return NO;
    const char *s = [deviceId UTF8String];
    if (!s) return NO;
    size_t len = strlen(s);
    if (len < 16 || len > 64) return NO;
    if (!isxdigit((unsigned char)s[0]) || isupper((unsigned char)s[0])) return NO;
    if (s[len - 1] == '-') return NO;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)s[i];
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || c == '-')) return NO;
        if (c == '-' && i > 0 && s[i - 1] == '-') return NO;
    }
    return YES;
}

+ (BOOL)isValidFirmwareVersion:(NSString *)version {
    if (![version isKindOfClass:[NSString class]]) return NO;
    const char *s = [version UTF8String];
    if (!s) return NO;
    size_t len = strlen(s);
    if (len < 1 || len > 64) return NO;
    if (!isalnum((unsigned char)s[0])) return NO;
    if (strstr(s, "..") != NULL) return NO;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)s[i];
        if (!(isalnum(c) || c == '.' || c == '_' || c == '-' || c == '+' || c == ':')) return NO;
    }
    return YES;
}

+ (StoreCategory)categoryForSection:(NSString *)section packageName:(NSString *)name {
    NSString *sec = [[section ?: @"" lowercaseString] lastPathComponent];
    if ([sec isEqual:@"graphics"] || [sec isEqual:@"sound"] || [sec isEqual:@"video"])
        return StoreCategoryCreate;
    if ([sec isEqual:@"editors"] || [sec isEqual:@"text"] || [sec isEqual:@"tex"] ||
        [sec isEqual:@"mail"] || [sec isEqual:@"doc"])
        return StoreCategoryProductivity;
    if ([sec isEqual:@"devel"] || [sec isEqual:@"vcs"] || [sec isEqual:@"interpreters"] ||
        [sec isEqual:@"python"] || [sec isEqual:@"rust"] || [sec isEqual:@"golang"] ||
        [sec isEqual:@"gnustep"] || [sec isEqual:@"perl"] || [sec isEqual:@"ruby"] ||
        [sec isEqual:@"java"] || [sec isEqual:@"ocaml"] || [sec isEqual:@"lisp"] ||
        [sec isEqual:@"debug"])
        return StoreCategoryDeveloper;
    if ([sec isEqual:@"net"] || [sec isEqual:@"web"] || [sec isEqual:@"comm"] ||
        [sec isEqual:@"news"] || [sec isEqual:@"httpd"])
        return StoreCategoryInternet;
    if ([sec isEqual:@"games"])
        return StoreCategoryGames;
    if ([sec isEqual:@"science"] || [sec isEqual:@"math"] || [sec isEqual:@"education"] ||
        [sec isEqual:@"electronics"] || [sec isEqual:@"hamradio"])
        return StoreCategoryScience;
    return StoreCategorySystem;
}

+ (NSString *)titleForCategory:(StoreCategory)cat {
    switch (cat) {
        case StoreCategoryDiscover: return @"Discover";
        case StoreCategoryCreate: return @"Create & Design";
        case StoreCategoryProductivity: return @"Productivity";
        case StoreCategoryDeveloper: return @"Developer Tools";
        case StoreCategoryInternet: return @"Internet & Media";
        case StoreCategoryGames: return @"Games";
        case StoreCategoryScience: return @"Science & Math";
        case StoreCategorySystem: return @"System & Utilities";
        case StoreCategoryInstalled: return @"Installed";
        case StoreCategoryUpdates: return @"Updates";
        case StoreCategoryRepositories: return @"App Sources";
        case StoreCategoryLocalDeb: return @"Open a File";
        case StoreCategoryAPT: return @"System Software";
        case StoreCategorySnap: return @"Snap Store";
        case StoreCategoryFlatpak: return @"Flatpak";
        case StoreCategoryFirmware: return @"Devices";
        case StoreCategoryOpens: return @"Apps for a File";
    }
    return @"Discover";
}

+ (NSString *)nameForCategory:(StoreCategory)cat {
    switch (cat) {
        case StoreCategoryRepositories: return @"Repositories";
        case StoreCategoryLocalDeb: return @"Local Package";
        case StoreCategoryAPT: return @"System Packages";
        case StoreCategoryFirmware: return @"Firmware";
        default: return [self titleForCategory:cat];
    }
}

+ (NSString *)plainReason:(NSString *)output {
    static NSString *const reasons[][2] = {
        { @"No space left on device", @"There isn’t enough free space on this computer. Free up some space, then try again." },
        { @"enough free space", @"There isn’t enough free space on this computer. Free up some space, then try again." },
        { @"dpkg was interrupted", @"An earlier installation didn’t finish. Open Updates and choose Finish Installing first." },
        { @"Could not get lock", @"Another program is installing software right now. Wait for it to finish, then try again." },
        { @"Unable to lock", @"Another program is installing software right now. Wait for it to finish, then try again." },
        { @"Unable to acquire the dpkg", @"Another program is installing software right now. Wait for it to finish, then try again." },
        { @"does not match system", @"It was made for a different kind of computer." },
        { @"Hash Sum mismatch", @"What was downloaded isn’t what the source promised, so it was not used. Check for updates, then try again." },
        { @"NO_PUBKEY", @"The source couldn’t prove who it is, so it was not used." },
        { @"is not signed", @"The source couldn’t prove who it is, so it was not used." },
        { @"Conflicting values set for option", @"Another source already uses this address with a different key. Remove that one first." },
        { @"does not have a Release file", @"There is nothing Store can use at this address. Check the address and the release with the publisher." },
        { @"Temporary failure resolving", @"The download didn’t work. Check your internet connection, then try again." },
        { @"Could not resolve", @"The download didn’t work. Check your internet connection, then try again." },
        { @"Could not connect", @"The download didn’t work. Check your internet connection, then try again." },
        { @"Unable to connect", @"The download didn’t work. Check your internet connection, then try again." },
        { @"Network is unreachable", @"The download didn’t work. Check your internet connection, then try again." },
        { @"Connection timed out", @"The download didn’t work. Check your internet connection, then try again." },
        { @"Failed to fetch", @"The download didn’t work. Check your internet connection, then try again." },
        { @"nmet dependencies", @"It needs other software that none of your app sources has." },
        { @"held broken packages", @"It needs other software that none of your app sources has." },
        { @"dependency problems", @"It needs other software that isn’t on this computer." },
        { @"Unable to locate package", @"None of your app sources has it any more. Check for updates, then try again." },
        { @"has no installation candidate", @"None of your app sources has it any more. Check for updates, then try again." },
        { @"error processing", @"One of its own setup steps failed." },
    };
    if (![output length]) return nil;
    for (NSUInteger i = 0; i < sizeof(reasons) / sizeof(*reasons); i++)
        if ([output rangeOfString:reasons[i][0]].location != NSNotFound) return reasons[i][1];
    return nil;
}

// How many letters are wrong, left out, added or swapped with the next one,
// or "limit" + 1 when there are more than that.
static int misspelled(const char *a, int m, const char *b, int n, int limit) {
    int rows[3][34];
    if (m > 32 || n > 32 || abs(m - n) > limit) return limit + 1;
    for (int j = 0; j <= n; j++) rows[0][j] = j;
    for (int i = 1; i <= m; i++) {
        int *row = rows[i % 3], *up = rows[(i - 1) % 3], *before = rows[(i + 1) % 3], best = row[0] = i;
        for (int j = 1; j <= n; j++) {
            row[j] = MIN(MIN(up[j], row[j - 1]) + 1, up[j - 1] + (a[i - 1] != b[j - 1]));
            if (i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1]) row[j] = MIN(row[j], before[j - 2] + 1);
            best = MIN(best, row[j]);
        }
        if (best > limit) return limit + 1;
    }
    return MIN(rows[m % 3][n], limit + 1);
}

// Everything a package may be found by.
static NSString *searchText(StorePackage *pkg) {
    return [[NSString stringWithFormat:@"%@ %@ %@ %@", [pkg name], [pkg displayName] ?: @"",
        [pkg summary] ?: @"", [pkg section] ?: @""] lowercaseString];
}

// Packages which have every one of these words, and those whose name has one first.
static NSArray *havingWords(NSArray *packages, NSArray *words, NSOperation *operation) {
    NSMutableArray *named = [NSMutableArray array], *rest = [NSMutableArray array];
    NSUInteger index = 0;
    NSAutoreleasePool *batch = [NSAutoreleasePool new];
    for (StorePackage *pkg in packages) {
        if (++index % 1024 == 0) {
            [batch drain]; batch = [NSAutoreleasePool new];
            if ([operation isCancelled]) break;
        }
        NSString *text = searchText(pkg), *name = [[pkg displayName] lowercaseString];
        BOOL all = YES, inName = NO;
        for (NSString *word in words) {
            // "photos" also finds a photo editor.
            NSString *root = [word length] > 4 && [word hasSuffix:@"s"] ? [word substringToIndex:[word length] - 1] : word;
            if (!(all = [text rangeOfString:root].location != NSNotFound)) break;
            inName |= [name rangeOfString:root].location != NSNotFound;
        }
        if (all) [inName ? named : rest addObject:pkg];
    }
    [batch drain];
    [named addObjectsFromArray:rest];
    return named;
}

// The word in use that is closest to this one. Words of apps count for more
// than those of the parts behind them.
static NSString *closestWord(NSArray *packages, NSString *typed, NSOperation *operation) {
    const char *want = [typed UTF8String];
    int length = (int)strlen(want), limit = length < 4 ? 0 : length < 8 ? 1 : 2, best = limit + 1;
    if (!limit || length > 32) return nil;
    NSCountedSet *found = [NSCountedSet set];
    NSUInteger index = 0;
    NSAutoreleasePool *batch = [NSAutoreleasePool new];
    for (StorePackage *pkg in packages) {
        if (++index % 1024 == 0) {
            [batch drain]; batch = [NSAutoreleasePool new];
            if ([operation isCancelled]) break;
        }
        const char *c = [searchText(pkg) UTF8String];
        while (*c) {
            while (*c && !isalnum((unsigned char)*c) && !(*c & 0x80)) c++;
            const char *start = c;
            while (*c && (isalnum((unsigned char)*c) || (*c & 0x80))) c++;
            int wrong = misspelled(want, length, start, (int)(c - start), limit);
            // The first letter is nearly always right, or swapped with the second.
            if (wrong > best || wrong > limit || (*start != *want && start[1] != *want)) continue;
            if (wrong < best) { best = wrong; [found removeAllObjects]; }
            NSString *word = [[[NSString alloc] initWithBytes:start length:c - start encoding:NSUTF8StringEncoding] autorelease];
            for (int i = [pkg isComponent] ? 1 : 20; word && i; i--) [found addObject:word];
        }
    }
    [batch drain];
    NSString *closest = nil;
    for (NSString *word in found) {
        NSUInteger count = [found countForObject:word], most = closest ? [found countForObject:closest] : 0;
        if (count > most || (count == most && [word compare:closest] == NSOrderedAscending)) closest = word;
    }
    return closest;
}

+ (NSArray *)packages:(NSArray *)packages matching:(NSString *)query meant:(NSString **)meant during:(NSOperation *)operation {
    NSMutableArray *exact = [NSMutableArray array], *prefix = [NSMutableArray array], *rest = [NSMutableArray array];
    NSUInteger index = 0;
    NSAutoreleasePool *batch = [NSAutoreleasePool new];
    for (StorePackage *pkg in packages) {
        if (++index % 1024 == 0) {
            [batch drain]; batch = [NSAutoreleasePool new];
            if ([operation isCancelled]) break;
        }
        NSString *name = [pkg name], *display = [[pkg displayName] lowercaseString];
        if ([name isEqual:query] || [display isEqual:query]) [exact addObject:pkg];
        else if ([name hasPrefix:query] || [display hasPrefix:query]) [prefix addObject:pkg];
        else if ([name rangeOfString:query].location != NSNotFound ||
            [[pkg summary] rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound ||
            [[pkg section] rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound) [rest addObject:pkg];
    }
    [batch drain];
    [exact addObjectsFromArray:prefix]; [exact addObjectsFromArray:rest];
    if ([exact count] || [operation isCancelled]) return exact;

    NSMutableArray *words = [NSMutableArray array];
    for (NSString *word in [query componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]])
        if ([word length] && [words count] < 8) [words addObject:word];
    NSArray *rows = [words count] > 1 ? havingWords(packages, words, operation) : exact;
    if ([rows count] || [operation isCancelled]) return rows;
    BOOL changed = NO;
    for (NSUInteger i = 0; i < [words count] && ![operation isCancelled]; i++) {
        NSString *word = [words objectAtIndex:i];
        if ([words count] > 1 && [havingWords(packages, [NSArray arrayWithObject:word], operation) count]) continue;
        NSString *closest = closestWord(packages, word, operation);
        if (!closest) return exact;
        [words replaceObjectAtIndex:i withObject:closest];
        changed = YES;
    }
    if (!changed || [operation isCancelled]) return exact;
    NSString *better = [words componentsJoinedByString:@" "];
    // It has words in use now, so this ends here.
    rows = [words count] > 1 ? havingWords(packages, words, operation)
                             : [self packages:packages matching:better meant:NULL during:operation];
    if ([rows count] && meant) *meant = better;
    return rows;
}

+ (NSString *)plainVersion:(NSString *)version {
    NSRange epoch = [version rangeOfString:@":"], revision = [version rangeOfString:@"-" options:NSBackwardsSearch];
    NSString *plain = version;
    if (revision.location != NSNotFound) plain = [plain substringToIndex:revision.location];
    if (epoch.location != NSNotFound && epoch.location < [plain length]) plain = [plain substringFromIndex:NSMaxRange(epoch)];
    // What a distribution did to the source: +dfsg, +ds, ~rc stays.
    NSRange repacked = [plain rangeOfString:@"+d"];
    if (repacked.location != NSNotFound) plain = [plain substringToIndex:repacked.location];
    return [plain length] ? plain : version;
}

+ (NSArray *)sourceProblems:(NSString *)output {
    NSMutableArray *problems = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    NSCharacterSet *quotes = [NSCharacterSet characterSetWithCharactersInString:@"'"];
    for (NSString *line in [output componentsSeparatedByString:@"\n"]) {
        if (![line hasPrefix:@"Err:"] && ![line hasPrefix:@"E: "] &&
            !([line hasPrefix:@"W: "] && [line rangeOfString:@"GPG error"].location != NSNotFound)) continue;
        NSString *place = nil;
        NSRange file = [line rangeOfString:@" in list file "];
        if (file.location == NSNotFound) file = [line rangeOfString:@" in sources file "];
        BOOL unreadable = file.location != NSNotFound || [line hasPrefix:@"E: Conflicting values"];
        if (file.location != NSNotFound) {
            place = [[[line substringFromIndex:NSMaxRange(file)] componentsSeparatedByString:@" "] objectAtIndex:0];
        } else for (NSString *word in [line componentsSeparatedByString:@" "]) {
            NSString *address = [word stringByTrimmingCharactersInSet:quotes];
            if ([address rangeOfString:@"://"].location == NSNotFound && ![address hasPrefix:@"file:/"]) continue;
            place = placeOf(address);
            break;
        }
        if (![place length]) continue;
        BOOL unproven = NO;
        for (NSString *sign in [NSArray arrayWithObjects:@"is not signed", @"NO_PUBKEY", @"KEYSIG", @"GPG error", @"signature", nil])
            unproven |= [line rangeOfString:sign].location != NSNotFound;
        NSString *reason = unreadable ? @"Its settings make no sense, so Store can’t use any source until it is put right." :
            unproven ? @"It couldn’t prove who it is, so nothing is taken from it." : @"It couldn’t be reached.";
        // APT names a source several times, and says why only once.
        if ([seen containsObject:place]) {
            if (unproven) for (NSMutableDictionary *known in problems)
                if ([[known objectForKey:@"place"] isEqual:place]) {
                    [known setObject:reason forKey:@"reason"];
                    [known removeObjectForKey:@"unreachable"];
                }
            continue;
        }
        [seen addObject:place];
        NSString *name = [place hasPrefix:@"/"] ? [place lastPathComponent] : [[place componentsSeparatedByString:@"/"] objectAtIndex:0];
        NSMutableDictionary *problem = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            place, @"place", name, @"name", reason, @"reason", nil];
        if (!unreadable && !unproven) [problem setObject:@"yes" forKey:@"unreachable"];
        [problems addObject:problem];
    }
    return problems;
}

+ (NSString *)humanDisplayNameForPackage:(NSString *)name {
    static NSDictionary *pretty = nil;
    if (!pretty) {
        pretty = [[NSDictionary alloc] initWithObjectsAndKeys:
            @"GIMP", @"gimp",
            @"Inkscape", @"inkscape",
            @"Blender", @"blender",
            @"Krita", @"krita",
            @"Darktable", @"darktable",
            @"Audacity", @"audacity",
            @"VLC Media Player", @"vlc",
            @"MPV Player", @"mpv",
            @"LibreOffice", @"libreoffice",
            @"FeatherPad", @"featherpad",
            @"Mousepad", @"mousepad",
            @"GWorkspace", @"gworkspace.app",
            @"SimpleAgenda", @"agenda.app",
            @"AddressManager", @"addressmanager.app",
            @"GNUMail", @"gnumail.app",
            @"EdenMath", @"edenmath.app",
            @"KeePassXC", @"keepassxc",
            @"Firefox", @"firefox",
            @"Chromium", @"chromium-browser",
            @"Firefox ESR", @"firefox-esr",
            @"Thunderbird", @"thunderbird",
            @"Neovim", @"neovim",
            @"Git", @"git",
            @"htop", @"htop",
            @"Stellarium", @"stellarium",
            @"SuperTuxKart", @"supertuxkart",
            @"0 A.D.", @"0ad",
            @"Minetest", @"minetest",
            @"Geany", @"geany",
            @"Rhythmbox", @"rhythmbox",
            @"Ghostwriter", @"ghostwriter",
            @"OBS Studio", @"obs-studio",
            @"Shotcut", @"shotcut",
            @"GParted", @"gparted",
            @"Wireshark", @"wireshark",
            @"FileZilla", @"filezilla",
            @"GNU Octave", @"octave",
            nil];
    }
    NSString *mapped = [pretty objectForKey:name];
    if (mapped) return mapped;
    NSString *clean = name ?: @"";
    if ([clean hasSuffix:@".app"]) {
        clean = [clean substringToIndex:[clean length] - 4];
    }
    return clean;
}

+ (NSArray *)featuredPackageNames {
    static NSArray *list = nil;
    if (!list) {
        list = [[NSArray alloc] initWithObjects:
            @"gimp",
            @"inkscape",
            @"blender",
            @"vlc",
            @"audacity",
            @"krita",
            @"libreoffice",
            @"keepassxc",
            @"stellarium",
            @"neovim",
            @"gworkspace.app",
            @"agenda.app",
            @"gnumail.app",
            @"featherpad",
            @"supertuxkart",
            @"darktable",
            @"mpv",
            nil];
    }
    return list;
}

+ (BOOL)hasSystemRestore {
    const char *override = getenv("LUMEN_STORE_HAS_RESTORE");
    if (override && override[0] != '\0') {
        return strcmp(override, "1") == 0;
    }
    return [[NSFileManager defaultManager] fileExistsAtPath:@"/usr/lib/lumenstep/restore/restore"];
}

+ (BOOL)isUpdateTransactionAction:(NSString *)action {
    return [action isEqual:@"upgrade-all"] || [action isEqual:@"upgrade-pkg"] || [action isEqual:@"update"];
}

+ (NSArray *)systemRestoreLaunchArguments {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray *scripts = [NSArray arrayWithObjects:
        @"/usr/lib/lumenstep/work/restore/start-installed",
        @"/usr/lib/lumenstep/restore/start",
        @"/work/restore/start",
        nil];
    for (NSString *script in scripts) {
        if ([fm isExecutableFileAtPath:script]) {
            return [NSArray arrayWithObjects:@"/bin/bash", script, nil];
        }
    }
    NSArray *bins = [NSArray arrayWithObjects:
        @"/usr/lib/lumenstep/opt/LumenRestore.app/LumenRestore",
        @"/opt/LumenRestore.app/LumenRestore",
        nil];
    for (NSString *bin in bins) {
        if ([fm isExecutableFileAtPath:bin]) {
            return [NSArray arrayWithObject:bin];
        }
    }
    return [NSArray array];
}

@end
