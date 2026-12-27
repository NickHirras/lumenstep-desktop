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
          [path rangeOfString:@"\0"].location != NSNotFound) return nil;
      [paths addObject:path];
    }
  return [paths count] ? paths : nil;
}

// Only the size of the whole list is limited, by whoever carries it. A folder
// of photos can hold thousands, and Select All takes every one.
static inline NSData *listFromPaths(NSArray *paths)
{
  if (![paths isKindOfClass:[NSArray class]] || ![paths count]) return nil;
  NSMutableString *list = [NSMutableString string];
  for (NSString *path in paths)
    {
      if (![path isKindOfClass:[NSString class]] || ![path hasPrefix:@"/"]) return nil;
      [list appendFormat:@"%@\r\n", [[NSURL fileURLWithPath:path] absoluteString]];
    }
  return [list dataUsingEncoding:NSUTF8StringEncoding];
}
