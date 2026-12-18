// SPDX-License-Identifier: LGPL-2.1-or-later
#pragma once
#import <Foundation/Foundation.h>

static NSArray *pathsFromList(NSString *list)
{
  NSMutableArray *paths = [NSMutableArray array];
  for (NSString *line in [list componentsSeparatedByString:@"\n"])
    {
      if ([line hasSuffix:@"\r"]) line = [line substringToIndex:[line length]-1];
      if (![line length] || [line hasPrefix:@"#"]) continue;
      // Parse the authority before unescaping. A remote URL is never a local file.
      if (![line hasPrefix:@"file:/"] || [line rangeOfString:@"?"].location != NSNotFound ||
          [line rangeOfString:@"#"].location != NSNotFound) return nil;
      NSString *path = [line substringFromIndex:5];
      if ([path hasPrefix:@"//localhost/"]) path = [path substringFromIndex:11];
      else if ([path hasPrefix:@"///"]) path = [path substringFromIndex:2];
      else if ([path hasPrefix:@"//"]) return nil;
      // GNUstep can truncate a decoded NUL before the post-decode check.
      if ([path rangeOfString:@"%00"].location != NSNotFound) return nil;
      path = [path stringByRemovingPercentEncoding];
      if (![path hasPrefix:@"/"] || [path hasPrefix:@"//"] ||
          [path rangeOfString:@"\0"].location != NSNotFound || [paths count] >= 1024) return nil;
      [paths addObject:path];
    }
  return [paths count] ? paths : nil;
}
