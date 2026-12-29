// SPDX-License-Identifier: LGPL-2.1-or-later
// Where a link in untrusted text leads, what is refused and what is said about it first.
#import "LumenLink.inc"
#include <assert.h>
#include <stdio.h>

static NSString *const FOLDER = @"/work/notes";

static LMLink *link(NSString *written) { return [LMLink linkTo:written from:FOLDER]; }

static void leads(NSString *written, LMLinkKind kind, NSString *address)
{
    LMLink *l = link(written);
    if ([l kind] == kind && [[l address] isEqual:address]) return;
    fprintf(stderr, "%s: kind %d, %s, %s\n", [written UTF8String], [l kind], [[l address] UTF8String], [[l reason] UTF8String]);
    assert(NO);
}

static void refused(NSString *written)
{
    LMLink *l = link(written);
    if ([l kind] == LMLinkRefused && [[l reason] length] && ![l openAddress]) return;
    fprintf(stderr, "%s was not refused\n", [written UTF8String]);
    assert(NO);
}

static void warned(NSString *text, NSString *written, BOOL expected)
{
    NSString *said = [link(written) warningForText:text];
    if ((said != nil) == expected) return;
    fprintf(stderr, "[%s](%s): %s\n", [text UTF8String], [written UTF8String], [said UTF8String] ?: "no warning");
    assert(NO);
}

static void place(NSString *text, NSString *path, NSInteger line)
{
    LMLink *l = [LMLink placeNamed:text from:FOLDER];
    if (path ? [[l path] isEqual:path] && [l line] == line : l == nil) return;
    fprintf(stderr, "%s: %s line %ld\n", [text UTF8String], [[l path] UTF8String] ?: "no place", (long)[l line]);
    assert(NO);
}

int main(void)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    leads(@"https://lumenstep.org/hig", LMLinkWeb, @"https://lumenstep.org/hig");
    leads(@" HTTP://Example.org:8080/a b?q=\"é\"#x ", LMLinkWeb, @"HTTP://Example.org:8080/a%20b?q=%22%C3%A9%22#x");
    assert([[link(@"HTTPS://WWW.Example.org:80/") host] isEqual:@"www.example.org"]);
    leads(@"www.example.org/a", LMLinkWeb, @"https://www.example.org/a");
    leads(@"http://[::1]:80/", LMLinkWeb, @"http://[::1]:80/");
    leads(@"mailto:jo@example.org?subject=Hi", LMLinkMail, @"mailto:jo@example.org?subject=Hi");
    assert([[link(@"mailto:jo@example.org?subject=Hi") destination] isEqual:@"New message to jo@example.org"]);

    leads(@"src/sidebar.py:42", LMLinkFile, @"/work/notes/src/sidebar.py:42");
    leads(@"sidebar.py:42", LMLinkFile, @"/work/notes/sidebar.py:42");
    leads(@"Makefile:7", LMLinkFile, @"/work/notes/Makefile:7");
    leads(@"src/sidebar.py:42:7", LMLinkFile, @"/work/notes/src/sidebar.py:42");
    leads(@"src/sidebar.py:42-50", LMLinkFile, @"/work/notes/src/sidebar.py:42");
    leads(@"src/sidebar.py#L42", LMLinkFile, @"/work/notes/src/sidebar.py:42");
    leads(@"src/sidebar.py#L42-L50", LMLinkFile, @"/work/notes/src/sidebar.py:42");
    leads(@"src/sidebar.py#L42C3-L50C1", LMLinkFile, @"/work/notes/src/sidebar.py:42");
    leads(@"README.md#install-it", LMLinkFile, @"/work/notes/README.md");
    leads(@"./src/../a%20b.txt", LMLinkFile, @"/work/notes/a b.txt");
    leads(@"../../../../etc/hosts", LMLinkFile, @"/etc/hosts");
    leads(@"file:///srv/a%2520b.png", LMLinkFile, @"/srv/a%20b.png");
    leads(@"file://localhost/srv/a", LMLinkFile, @"/srv/a");
    leads(@"file:/srv/a", LMLinkFile, @"/srv/a");
    leads(@"~/a.txt", LMLinkFile, [NSHomeDirectory() stringByAppendingPathComponent:@"a.txt"]);
    assert([[link(@"src/sidebar.py:42") destination] isEqual:@"src/sidebar.py, line 42"]);
    assert([[link(@"/srv/x.py") destination] isEqual:@"/srv/x.py"]);
    assert([[link([NSHomeDirectory() stringByAppendingPathComponent:@"x"]) destination] isEqual:@"~/x"]);
    assert([[LMLink linkTo:@"a.txt" from:nil] kind] == LMLinkRefused);

    for (NSString *bad in [NSArray arrayWithObjects:@"", @"#top", @"javascript:alert(1)", @"JavaScript:alert(1)", @"data:text/html,x",
            @"ssh://host/x", @"vbscript:x", @"smb://host/x", @"tel:555", @"lumen:quit", @"file://server/share/x", @"file:////server/x",
            @"https://", @"https:///x", @"https://a@/x", @"https://good.example\\@evil.example/", @"mailto:", @"mailto:?cc=a@b.c",
            @"https://exa\u200bmple.org", @"https://example.org/\u202egnp.exe", @"src/\u202egnp.py", @"a%00b", @"a%0Ab", @"https://a.org/\n b",
            [@"https://example.org/" stringByPaddingToLength:5000 withString:@"a" startingAtIndex:0], nil]) refused(bad);

    // The text shows another address than the one it leads to.
    warned(@"LumenStep HIG", @"https://lumenstep.org/hig", NO);
    warned(@"https://lumenstep.org/hig", @"https://lumenstep.org/hig/", NO);
    warned(@"lumenstep.org", @"https://www.lumenstep.org/hig", NO);
    warned(@"https://lumenstep.org/h…", @"https://lumenstep.org/hig", NO);
    warned(@"README.md", @"https://github.com/x/y/README.md", NO);
    warned(@"src/app.py:4", @"https://github.com/x/y/app.py#L4", NO);
    warned(@"version 2.10.4", @"https://example.org/notes", NO);
    warned(@"github.com", @"https://evil.example/", YES);
    warned(@"See https://github.com/lumen for more", @"https://evil.example/", YES);
    warned(@"github.com/lumen", @"https://github.com.evil.example/lumen", YES);
    warned(@"www.bank.py", @"https://evil.example/", YES);
    warned(@"https://github.com/good/repo", @"https://github.com/evil/repo", YES);
    warned(@"the site", @"https://github.com@evil.example/", YES);
    warned(@"the site", @"https://g\u0456thub.com/", YES);
    warned(@"the site", @"https://xn--gthub-n4a.com/", YES);
    warned(@"jo@example.org", @"mailto:jo@example.org?subject=x", NO);
    warned(@"jo@example.org", @"mailto:jo@evil.example", YES);
    warned(@"jo@example.org", @"https://evil.example/", YES);
    warned(@"https://example.org", @"/srv/x.html", YES);
    warned(@"sidebar.py", @"src/sidebar.py:42", NO);
    warned(@"Node.js", @"https://nodejs.org/", NO);
    assert([[link(@"https://evil.example/") warningForText:@"github.com"]
            isEqual:@"The link says “github.com”, but it leads to evil.example."]);

    // A path in running text.
    place(@"src/sidebar.py:42", @"/work/notes/src/sidebar.py", 42);
    place(@"sidebar.json", @"/work/notes/sidebar.json", 0);
    place(@"/srv/a%20b", @"/srv/a%20b", 0);
    place(@"~/x", [NSHomeDirectory() stringByAppendingPathComponent:@"x"], 0);
    place(@"origin/main", @"/work/notes/origin/main", 0);   // Only the disk can tell.
    for (NSString *word in [NSArray arrayWithObjects:@"main", @"width", @"3710a103", @"/", @"//x", @"a/*.py", @"https://a.org/x",
            @"--flag=a/b", @"foo(a/b)", @"rm -rf build/x", @"${HOME}/x", @"a\nb/c", nil]) place(word, nil, 0);
    puts("Links: destinations, refusals and disguises passed");
    [pool drain];
    return 0;
}
