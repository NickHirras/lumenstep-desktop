// SPDX-License-Identifier: GPL-2.0-or-later
// Parsing never constructs a GFile. Even looking up a backend can start a
// service, and nothing should leave this window until the address is valid.
static NSArray *serverSchemes(void)
{
    return [NSArray arrayWithObjects:@"smb", @"sftp", @"ftps", @"ftp", @"davs", @"dav", nil];
}

static BOOL serverLocation(NSString *text)
{
    if ([text hasPrefix:@"\\\\"] || ([text hasPrefix:@"//"] && ![text hasPrefix:@"///"])) return YES;
    NSRange sep = [text rangeOfString:@"://"];
    return sep.location != NSNotFound && [[serverSchemes() arrayByAddingObject:@"ssh"]
        containsObject:[[text substringToIndex:sep.location] lowercaseString]];
}

static NSString *serverAddress(NSString *input, NSString *scheme, NSString **error)
{
    NSString *text = [input stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    *error = @"Enter a server name or address, such as office/Shared.";
    if (![text length] || [text length] > 2048 ||
        [text rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location != NSNotFound) return nil;
    BOOL unc = [text hasPrefix:@"\\\\"] || [text hasPrefix:@"//"];
    if (unc) {
        scheme = @"smb";
        text = [[text substringFromIndex:2] stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
    } else {
        NSRange sep = [text rangeOfString:@"://"];
        if (sep.location != NSNotFound) {
            scheme = [[text substringToIndex:sep.location] lowercaseString];
            if ([scheme isEqual:@"ssh"]) scheme = @"sftp";
            text = [text substringFromIndex:NSMaxRange(sep)];
        }
    }
    if (![serverSchemes() containsObject:scheme]) {
        *error = @"Use SMB, SFTP, FTP, FTPS, DAV or DAVS.";
        return nil;
    }
    if ([text containsString:@"\\"]) return nil;
    // Windows share and folder names are literal, including # and %.
    if (unc) {
        NSRange slash = [text rangeOfString:@"/"];
        if (slash.location != NSNotFound) {
            gchar *path = g_uri_escape_string([[text substringFromIndex:slash.location] UTF8String], "/", FALSE);
            text = [[text substringToIndex:slash.location] stringByAppendingString:[NSString stringWithUTF8String:path]];
            g_free(path);
        }
    }
    NSString *address = [NSString stringWithFormat:@"%@://%@", scheme, text];
    GUri *uri = g_uri_parse([address UTF8String], G_URI_FLAGS_HAS_PASSWORD, NULL);
    if (!uri) return nil;
    NSString *host = [NSString stringWithUTF8String:g_uri_get_host(uri) ?: ""];
    NSString *user = [NSString stringWithUTF8String:g_uri_get_user(uri) ?: ""];
    NSString *path = [NSString stringWithUTF8String:g_uri_get_path(uri)];
    NSString *result = nil;
    if (g_uri_get_password(uri) || [user containsString:@":"]) {
        *error = @"Leave out the password. Files will ask when you connect.";
    } else if (![host length] || [host hasPrefix:@"-"] || g_uri_get_port(uri) == 0 ||
               [host rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@" /@?#\\"]].location != NSNotFound ||
               [host rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location != NSNotFound ||
               [user rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location != NSNotFound ||
               [path rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location != NSNotFound ||
               g_uri_get_query(uri) || g_uri_get_fragment(uri)) {
        *error = @"Check the server name, port and folder. Leave out web links and search terms.";
    } else {
        gchar *value = g_uri_to_string(uri);
        result = [NSString stringWithUTF8String:value];
        g_free(value);
        *error = nil;
    }
    g_uri_unref(uri);
    return result;
}
