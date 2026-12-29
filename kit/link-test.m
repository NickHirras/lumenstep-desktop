// SPDX-License-Identifier: LGPL-2.1-or-later
// Where a link in untrusted text leads, what is refused and what is said about it first.
#import "LumenLink.inc"
#include <assert.h>
#include <stdio.h>

static BOOL failed;
static NSString *const FOLDER = @"/work/notes";

static LMLink *link(NSString *written) { return [LMLink linkTo:written from:FOLDER]; }

static void leads(NSString *written, LMLinkKind kind, NSString *address)
{
    LMLink *l = link(written);
    if ([l kind] == kind && [[l address] isEqual:address]) return;
    fprintf(stderr, "%s: kind %d, %s, %s\n", [written UTF8String], [l kind], [[l address] UTF8String], [[l reason] UTF8String]);
    failed = YES;
}

static void refused(NSString *written)
{
    LMLink *l = link(written);
    if ([l kind] == LMLinkRefused && [[l reason] length] && ![l openAddress]) return;
    fprintf(stderr, "%s was not refused\n", [written UTF8String]);
    failed = YES;
}

static void warned(NSString *text, NSString *written, BOOL expected)
{
    NSString *said = [link(written) warningForText:text];
    if ((said != nil) == expected) return;
    fprintf(stderr, "[%s](%s): %s\n", [text UTF8String], [written UTF8String], [said UTF8String] ?: "no warning");
    failed = YES;
}

static void place(NSString *text, NSString *path, NSInteger line)
{
    LMLink *l = [LMLink placeNamed:text from:FOLDER];
    if (path ? [[l path] isEqual:path] && [l line] == line : l == nil) return;
    fprintf(stderr, "%s: %s line %ld\n", [text UTF8String], [[l path] UTF8String] ?: "no place", (long)[l line]);
    failed = YES;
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
    assert([[link(@"mailto:jo@example.org") destination] isEqual:@"New message to jo@example.org"]);
    assert([[link(@"mailto:jo@example.org?subject=Hi") destination] isEqual:@"To: jo@example.org\nThe subject is already written."]);
    assert([[link(@"mailto:jo@example.org,al@example.org?CC=b%40example.net&%62cc=o@example.net&body=x%0Ay&subject=&from=me@x.org") destination]
        isEqual:@"To: jo@example.org,al@example.org\nCc: b@example.net\nBcc: o@example.net\nThe message is already written.\nIt also sets: from"]);

    leads(@"mailto:a@b.c?body=x%0D%0Ay%0a", LMLinkMail, @"mailto:a@b.c?body=x%0D%0Ay%0a");   // Only a message has lines.
    leads(@"mailto:a@b.c?subject=caf%C3%A9%20100%25", LMLinkMail, @"mailto:a@b.c?subject=caf%C3%A9%20100%25");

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
            @"mailto:a@b.c?attach=/etc/passwd", @"mailto:a@b.c?bcc=x%0Ay@z.org", @"mailto:a%0D@b.c",
            // Whatever is filled in stays in its line.
            @"mailto:a@b.c?subject=x%0ABcc:y@z.org", @"mailto:a@b.c?subject=x%0d%0ay", @"mailto:a@b.c?subject=x%00", @"mailto:a@b.c?subject=x%7F",
            @"mailto:a@b.c?subject=x%0Ay%FF", @"mailto:a@b.c?SUBJECT=x%C2%85y", @"mailto:a@b.c?in-reply-to=x%0Ay", @"mailto:a@b.c?cc=x%0Ay@z.org",
            @"mailto:a@b.c?to=x%09y@z.org", @"mailto:a@b.c?%0Asubject=x", @"mailto:a@b.c?x%0Ay", @"mailto:a@b.c?body=x%00y", @"mailto:a@b.c?body=x%1By",
            @"mailto:a@b.c?body=x%09y", @"mailto:a@b.c?body=x&subject=a%0Ab",
            @"https://", @"https:///x", @"https://a@/x", @"https://good.example\\@evil.example/", @"mailto:", @"mailto:?cc=a@b.c",
            @"https://exa\u200bmple.org", @"https://example.org/\u202egnp.exe", @"src/\u202egnp.py", @"a%00b", @"a%0Ab", @"https://a.org/\n b",
            [@"https://example.org/" stringByPaddingToLength:5000 withString:@"a" startingAtIndex:0], nil]) refused(bad);

    // Words that read as an address or a path name the very place, or are asked about.
    static const struct { const char *text, *written; } same[] = {
        { "LumenStep HIG", "https://lumenstep.org/hig" },
        { "https://lumenstep.org/hig", "https://lumenstep.org/hig" },
        { "HTTPS://LumenStep.org:443/a/../hig?q=%41%2f#part", "https://lumenstep.org/hig?q=A%2F" },
        { "https://example.org/a_(b)", "https://example.org/a_(b)" },
        { "(see https://example.org/a).", "https://example.org/a" },
        { "https://example.org", "https://example.org/" },
        { "https://example.org/a b", "https://example.org/a" },
        { "example.org/account", "https://example.org/account" },
        { "http://example.org:8080/x", "http://example.org:8080/x" },
        { "www.example.org/a", "https://www.example.org/a" },
        { "version 2.10.4", "https://example.org/notes" }, { "v1.2-rc1", "https://example.org/notes" }, { "a 3.5mm gap", "notes.md" },
        { "Friday, 10 a.m.", "https://example.org/notes" }, { "e.g. this one", "https://example.org/notes" },
        { "TCP/IP and/or 24/7", "https://example.org/notes" },
        { "torvalds/linux", "https://github.com/torvalds/linux" }, { "TCP/IP", "https://example.org/notes" },
        { "react@18", "https://example.org/react" }, { "the client/server model", "https://example.org/notes" },
        { "report.pdf", "https://example.org/files/report.pdf?download=1" }, { "data.parquet", "out/data.parquet" },
        { "jo@example.org", "mailto:jo@example.org" },
        { "Jo", "mailto:jo@example.org" },
        { "src/safe.py", "src/safe.py" }, { "src/safe.py:4", "/work/notes/src/safe.py#L4" }, { "src/safe.py", "src/safe.py:9" }, { "./src/../src/safe.py", "src/safe.py" },
        { "the notes", "/srv/private.txt" }, { "/srv/a b/", "/srv/a%20b" }, { "~/a.txt", "~/a.txt" },
        { "file:///srv/a.txt", "/srv/a.txt" }, { "Thread.run()", "src/thread.py:40" }, { "Makefile:4", "Makefile:4" }, { ".env.example", "app/.env.example" }, { "a%20b.txt", "a%20b.txt" },
        // The shorter names that are enough.
        { "sidebar.py", "src/sidebar.py:42" }, { "sidebar.py:42", "src/sidebar.py:42" }, { "src/", "desktop/src/" },
        { "README.md", "https://github.com/x/y/README.md" }, { "example.org", "https://example.org/" },
        { "localhost:3000", "http://localhost:3000/" }, { "127.0.0.1:3000/x", "http://127.0.0.1:3000/x" },
    }, other[] = {
        { "src/safe.py", "src/different.py" }, { "/tmp/report.txt", "/home/person/Documents/private.txt" },
        { "https://example.org/account", "https://example.org/account-delete" }, { "https://example.org", "http://example.org:8080/" },
        { "https://example.org/account", "https://example.org/account/delete" }, { "https://example.org/a", "https://example.org/a/" },
        { "https://example.org/account", "https://example.org/account?delete=1" }, { "https://example.org/a?x=1", "https://example.org/a?x=2" },
        { "https://example.org/a", "http://example.org/a" }, { "http://example.org/a", "https://example.org/a" },
        { "https://example.org:8443/a", "https://example.org/a" }, { "https://example.org/a", "https://example.org/A" },
        { "https://example.org/a%2Fb", "https://example.org/a/b" }, { "https://lumenstep.org/h…", "https://lumenstep.org/hig" },
        { "example.org", "https://example.org/account" }, { "example.org", "http://example.org/" }, { "example.org", "https://www.example.org/" },
        { "example.org", "https://example.org:8443/" }, { "localhost:3000", "http://localhost:4000/" }, { "localhost:3000", "https://evil.example/" },
        { "127.0.0.1:80/", "https://evil.example/" }, { "github.com", "https://evil.example/" },
        { "See https://github.com/lumen for more", "https://evil.example/" }, { "github.com/lumen", "https://github.com.evil.example/lumen" },
        { "www.bank.py", "https://evil.example/" }, { "setup.py", "https://evil.example/" }, { "setup.py", "https://example.org/install.py" },
        { "page.html", "https://example.org/other.html" },
        { "https://github.com/good/repo", "https://github.com/evil/repo" }, { "https://a@example.org/", "https://example.org/" },
        { "the site", "https://github.com@evil.example/" }, { "the site", "https://g\u0456thub.com/" }, { "the site", "https://xn--gthub-n4a.com/" },
        { "src/app.py:4", "https://github.com/x/y/app.py#L4" }, { "/srv/x", "https://example.org/srv/x" },
        { "https://example.org", "/srv/x.html" }, { "example.org", "notes.md" }, { "www.example.org/a.txt", "src/a.txt" },
        { "safe.py", "src/different.py" }, { "src/safe", "src/different" }, { "~/a.txt", "~/b/a.txt" }, { "/srv/a.txt", "/srv/a.txt.sh" },
        { "src/", "src/deep/" }, { "file:///srv/a", "/srv/b" }, { "the file /srv/a.txt", "/srv/b.txt" }, { "jo@example.org", "/srv/b.txt" },
        // A name with any ending, a host and a path, where nothing says that the link leads there.
        { "report.pdf", "https://example.org/" }, { "report.pdf", "https://evil.example/report" }, { "report.pdf", "mailto:jo@example.org" },
        { "Open report.pdf now", "https://evil.example/" }, { "report.pdf:3", "https://evil.example/" }, { "data.parquet", "https://evil.example/" },
        { "invoice.xyz", "src/safe.py" }, { "main.c", "https://evil.example/" }, { "ls.1", "https://evil.example/" }, { ".env.example", "https://evil.example/" },
        { "Node.js", "https://nodejs.org/" }, { "Thread.run", "src/thread.py:40" }, { "report.pdf()", "https://evil.example/" },
        { "src/safe", "https://evil.example/" }, { "src/data.xyz", "https://evil.example/" }, { "torvalds/linux", "https://evil.example/" },
        { "C:\\Users\\jo", "https://evil.example/" }, { "localhost", "https://evil.example/" }, { "192.168.0.1", "https://evil.example/" },
        { "[::1]", "https://evil.example/" }, { "root@server", "https://evil.example/" }, { "bank.example", "src/safe.py" }, { "example.org", "https://evil.example/example.org" },
        // The same file at another line.
        { "src/safe.py:4", "/work/notes/src/safe.py#L9" }, { "safe.py:4", "src/safe.py:9" }, { "src/safe.py:4", "src/safe.py" },
        { "Makefile:4", "Makefile:9" }, { "src/safe.py#L4", "src/safe.py:9" },
        // A message to more than one address, or with more in it.
        { "jo@example.org", "mailto:jo@example.org?bcc=other@example.net" }, { "Write", "mailto:jo@example.org,al@example.org" },
        { "Write", "mailto:jo@example.org%2Cal@example.org" }, { "Write", "mailto:jo@example.org?subject=x" },
        { "Write", "mailto:jo@example.org?body=x" }, { "Write", "mailto:jo@example.org?to=al@example.org" },
        { "Write", "mailto:jo@example.org%3Fbcc=al@example.org" }, { "jo@example.org", "mailto:jo@evil.example" }, { "jo@example.org", "https://evil.example/" },
    };
    for (size_t i = 0; i < sizeof same / sizeof *same; i++)
        warned([NSString stringWithUTF8String:same[i].text], [NSString stringWithUTF8String:same[i].written], NO);
    for (size_t i = 0; i < sizeof other / sizeof *other; i++)
        warned([NSString stringWithUTF8String:other[i].text], [NSString stringWithUTF8String:other[i].written], YES);
    static const struct { const char *text, *written, *said; } sentences[] = {
        { "github.com", "https://evil.example/", "The link says “github.com”, but it leads to evil.example." },
        { "https://example.org/account", "https://example.org/account-delete", "The link says “https://example.org/account”, but it leads to another page of example.org." },
        { "https://example.org", "http://example.org:8080/", "The link says “https://example.org”, but it leads to http://example.org:8080." },
        { "src/safe.py", "src/different.py", "The link says “src/safe.py”, but it leads to src/different.py." },
        { "src/safe.py:4", "src/safe.py:9", "The link says “src/safe.py:4”, but it leads to src/safe.py, line 9." },
        { "report.pdf", "https://example.org/", "The link says “report.pdf”, but it leads to example.org." },
        { "jo@example.org", "mailto:jo@example.org?bcc=o@example.net", "This link fills in more than an address." },
    };
    for (size_t i = 0; i < sizeof sentences / sizeof *sentences; i++) {
        NSString *said = [link([NSString stringWithUTF8String:sentences[i].written]) warningForText:[NSString stringWithUTF8String:sentences[i].text]];
        if (![said isEqual:[NSString stringWithUTF8String:sentences[i].said]]) { fprintf(stderr, "%s\n", [said UTF8String]); failed = YES; }
    }

    // A path in running text.
    place(@"src/sidebar.py:42", @"/work/notes/src/sidebar.py", 42);
    place(@"sidebar.json", @"/work/notes/sidebar.json", 0);
    place(@"/srv/a%20b", @"/srv/a%20b", 0);
    place(@"~/x", [NSHomeDirectory() stringByAppendingPathComponent:@"x"], 0);
    place(@"origin/main", @"/work/notes/origin/main", 0);   // Only the disk can tell.
    for (NSString *word in [NSArray arrayWithObjects:@"main", @"width", @"3710a103", @"/", @"//x", @"a/*.py", @"https://a.org/x",
            @"--flag=a/b", @"foo(a/b)", @"rm -rf build/x", @"${HOME}/x", @"a\nb/c", nil]) place(word, nil, 0);
    if (failed) return 1;
    puts("Links: destinations, refusals and disguises passed");
    [pool drain];
    return 0;
}
