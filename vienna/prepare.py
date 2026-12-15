# SPDX-License-Identifier: GPL-2.0-or-later
"""Prepare a build-only copy for Debian's GNU Objective-C runtime."""
import shutil
import sys
from pathlib import Path

upstream, output = map(Path, sys.argv[1:])
output.mkdir(parents=True, exist_ok=True)
sources = upstream / "Vienna/Sources"
for name in ("Feed.h", "FeedItem.h", "XMLFeed.h", "XMLFeed.m",
             "XMLFeedParser.h", "XMLFeedParser.m", "RSSFeed.h", "RSSFeed.m",
             "AtomFeed.h", "AtomFeed.m"):
    shutil.copyfile(sources / "Parsing" / name, output / name)
for name in ("StringExtensions.h", "StringExtensions.m"):
    shutil.copyfile(sources / "Shared" / name, output / name)


def update(name, old, new):
    path = output / name
    text = path.read_text()
    if old not in text:
        raise ValueError(f"Expected source text missing from {name}: {old}")
    path.write_text(text.replace(old, new, 1))


for path in output.glob("*.h"):
    update(path.name, "@import Foundation;", "#import <Foundation/Foundation.h>")
update("XMLFeedParser.m", "NSException * __unused", "NSException *exception")
update("XMLFeed.m", "    static dispatch_once_t onceToken;\n    dispatch_once(&onceToken, ^{",
       "    @synchronized ([VNAXMLFeed class]) {\n      if (dateFormatters == nil) {")
update("XMLFeed.m", "    });", "      }\n    }")
update("StringExtensions.m", '#import "HelperFunctions.h"', '#import "Compatibility.h"')

# The GCC Objective-C runtime needs explicit ivars and property synthesis.
for name, properties in {
    "XMLFeed": {
        "title": "NSString *", "feedDescription": "NSString *",
        "homePageURL": "NSString *", "modificationDate": "NSDate *",
        "items": "NSArray *", "rdfPrefix": "NSString *",
        "mediaPrefix": "NSString *", "encPrefix": "NSString *",
    },
    "RSSFeed": {
        "orderArray": "NSMutableArray *", "rssPrefix": "NSString *",
        "dcPrefix": "NSString *", "contentPrefix": "NSString *",
    },
    "AtomFeed": {"atomPrefix": "NSString *"},
}.items():
    base = "NSObject <VNAFeed>" if name == "XMLFeed" else "VNAXMLFeed"
    interface = f"@interface VNA{name} : {base}"
    ivars = "\n".join(f"    {kind}_{prop};" for prop, kind in properties.items())
    update(name + ".h", interface, f"{interface} {{\n{ivars}\n}}")
    implementation = f"@implementation VNA{name}"
    synthesize = ", ".join(f"{prop} = _{prop}" for prop in properties)
    update(name + ".m", implementation, f"{implementation}\n\n@synthesize {synthesize};")

for name in ("RSSFeed.m", "AtomFeed.m"):
    update(name, "([itemChildElement elementsForName:descriptionString].firstObject).stringValue",
           "[[itemChildElement elementsForName:descriptionString].firstObject stringValue]")
for tag in ("name", "email"):
    expression = f'[itemChildElement elementsForName:@"{tag}"].firstObject'
    update("AtomFeed.m", f"({expression}).stringValue", f"[{expression} stringValue]")
update("StringExtensions.m", "entityMap[entityString]", "[entityMap objectForKey:entityString]")
for name, pattern in (("Feed.h", "(nullable, nonatomic) NSDate"),
                     ("FeedItem.h", "(nullable, nonatomic) NSDate"),
                     ("FeedItem.h", "(nullable, nonatomic) NSDate"),
                     ("XMLFeed.h", "(nonatomic) NSDate")):
    update(name, pattern, pattern.replace("nonatomic", "retain, nonatomic"))
update("RSSFeed.m", "(nonatomic) NSMutableArray", "(retain, nonatomic) NSMutableArray")
