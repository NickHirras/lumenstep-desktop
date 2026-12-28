// SPDX-License-Identifier: GPL-2.0-or-later
// Why something does not play, in words for the person watching. What GStreamer said goes to the session log.

NSString *LWProblemTitle(LWProblem problem, BOOL channel, NSString *name)
{
    NSString *what = [name length] ? name : (channel ? @"This channel" : @"This video");
    switch (problem) {
        case LWProblemOffline:
            return @"You’re not connected to the internet";
        case LWProblemNotAllowed:
            return [NSString stringWithFormat:@"%@ isn’t available here", what];
        case LWProblemSlow:
            return [NSString stringWithFormat:@"%@ isn’t answering", what];
        case LWProblemMissingFile:
            return [NSString stringWithFormat:@"%@ can’t be found", what];
        case LWProblemNotThere:
            return [NSString stringWithFormat:channel ? @"%@ is off the air" : @"%@ isn’t there any more", what];
        default:
            return [NSString stringWithFormat:@"%@ can’t be played", what];
    }
}

NSString *LWProblemAdvice(LWProblem problem, BOOL channel)
{
    switch (problem) {
        case LWProblemNone:
            return nil;
        case LWProblemOffline:
            return @"Check your Wi-Fi or network cable, then try again.";
        case LWProblemNotThere:
            return channel ? @"It may be back later. Try again, or watch another channel."
                           : @"The website no longer has it.";
        case LWProblemNotAllowed:
            return channel ? @"Some channels only work in certain countries or for subscribers."
                           : @"The website doesn’t allow it to be watched from here.";
        case LWProblemSlow:
            return channel ? @"It may be busy or off the air. Try again, or watch another channel."
                           : @"The connection may be slow. Try again in a moment.";
        case LWProblemFormat:
            return channel ? @"It uses a kind of video Watch doesn’t know. Try another channel."
                           : @"It’s a kind of video Watch doesn’t know.";
        case LWProblemProtected:
            return @"It’s copy-protected, so it only plays in the app or on the website it came from.";
        case LWProblemDamaged:
            return channel ? @"The picture arrives damaged. Try again, or watch another channel."
                           : @"The file is damaged or didn’t finish downloading.";
        case LWProblemMissingFile:
            return @"It may have been moved, renamed or deleted.";
        case LWProblemNoPermission:
            return @"You don’t have permission to open this file.";
        case LWProblemWatch:
            return @"Something went wrong in Watch. Close it, open it again and try once more.";
    }
    return nil;
}

// Every address Watch opens over a network. Anything else with a scheme is not a stream it can play.
static BOOL lwIsNetworkURI(NSString *uri)
{
    NSString *lower = [uri lowercaseString];
    for (NSString *scheme in [NSArray arrayWithObjects:@"http://", @"https://", @"rtsp://", @"rtsps://",
                                                       @"rtp://", @"udp://", nil]) {
        if ([lower hasPrefix:scheme]) return YES;
    }
    return NO;
}

static BOOL lwIsLoopbackURI(NSString *uri)
{
    NSString *host = [[NSURL URLWithString:uri] host];
    return [host hasPrefix:@"127."] || [host isEqualToString:@"localhost"] || [host isEqualToString:@"::1"];
}

// Whether the kernel has a way out at all: a default route over IPv4 or IPv6. Never asks a service, so never waits.
BOOL LWHasNetworkRoute(void)
{
    char line[512];
    BOOL found = NO;
    FILE *f = fopen("/proc/net/route", "re");
    if (!f) return YES; // Unknown: never claim that the computer is offline.
    while (!found && fgets(line, sizeof(line), f)) {
        char iface[64];
        unsigned long dest = 1, gateway = 0, flags = 0;
        if (sscanf(line, "%63s %lx %lx %lx", iface, &dest, &gateway, &flags) == 4) {
            found = (dest == 0 && (flags & 1) && strcmp(iface, "lo") != 0);
        }
    }
    fclose(f);
    if (found || !(f = fopen("/proc/net/ipv6_route", "re"))) return found;
    while (!found && fgets(line, sizeof(line), f)) {
        char dest[40], prefix[4], iface[64];
        if (sscanf(line, "%39s %3s %*s %*s %*s %*s %*s %*s %*s %63s", dest, prefix, iface) == 3) {
            found = (strcmp(prefix, "00") == 0 && strspn(dest, "0") == strlen(dest) && strcmp(iface, "lo") != 0);
        }
    }
    fclose(f);
    return found;
}

static LWProblem lwProblemForMessage(GstMessage *msg, const GError *err, const char *debug, BOOL network)
{
    if (!err) return network ? LWProblemNotThere : LWProblemDamaged;

    if (network) {
        const GstStructure *details = NULL;
        guint status = 0;
        gst_message_parse_error_details(msg, &details);
        if (details) gst_structure_get_uint(details, "http-status-code", &status);
        if (status == 401 || status == 402 || status == 403 || status == 407 || status == 451) return LWProblemNotAllowed;
        if (status == 408 || status == 504) return LWProblemSlow;
        if (status >= 400) return LWProblemNotThere;
        // A website that has dropped a channel usually answers with a page about it.
        if (debug && strstr(debug, "text/html")) return LWProblemNotThere;
        // Nothing got as far as the decoders: the connection failed, not the picture.
        if (err->domain == GST_STREAM_ERROR && err->code == GST_STREAM_ERROR_FAILED) {
            return LWHasNetworkRoute() ? LWProblemNotThere : LWProblemOffline;
        }
    }

    if (err->domain == GST_CORE_ERROR) {
        return (err->code == GST_CORE_ERROR_MISSING_PLUGIN) ? LWProblemFormat : LWProblemWatch;
    }
    if (err->domain == GST_STREAM_ERROR) {
        switch (err->code) {
            case GST_STREAM_ERROR_DECRYPT:
            case GST_STREAM_ERROR_DECRYPT_NOKEY:
                return LWProblemProtected;
            case GST_STREAM_ERROR_TYPE_NOT_FOUND:
            case GST_STREAM_ERROR_WRONG_TYPE:
                return network ? LWProblemNotThere : LWProblemFormat;
            case GST_STREAM_ERROR_CODEC_NOT_FOUND:
            case GST_STREAM_ERROR_NOT_IMPLEMENTED:
                return LWProblemFormat;
            default:
                return LWProblemDamaged;
        }
    }
    if (err->domain == GST_RESOURCE_ERROR) {
        if (err->code == GST_RESOURCE_ERROR_NOT_AUTHORIZED) return network ? LWProblemNotAllowed : LWProblemNoPermission;
        if (!network) {
            if (err->code == GST_RESOURCE_ERROR_NOT_FOUND) return LWProblemMissingFile;
            if (err->code == GST_RESOURCE_ERROR_OPEN_READ) return LWProblemNoPermission;
            return LWProblemDamaged;
        }
        return LWHasNetworkRoute() ? LWProblemNotThere : LWProblemOffline;
    }
    return network ? LWProblemNotThere : LWProblemDamaged;
}

// What ffmpeg said last about a recording, for the person who finds it stopped.
static NSString *lwRecordingProblem(NSString *said)
{
    NSString *lower = [said lowercaseString];
    if ([lower containsString:@"no space left"]) return @"This computer ran out of room.";
    if ([lower containsString:@"401 "] || [lower containsString:@"403 "] || [lower containsString:@"4xx"]) {
        return @"This channel doesn’t allow recording from here.";
    }
    if ([lower containsString:@"permission denied"]) return @"Watch isn’t allowed to save in the Recordings folder.";
    if (!LWHasNetworkRoute()) return @"The internet connection was lost.";
    return @"The channel stopped sending.";
}
