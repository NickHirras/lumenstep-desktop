// SPDX-License-Identifier: GPL-2.0-or-later
// The kit's rules for a new account, where the root helper can ask them.
//
// The first-start pages check a name, a sign-in name and a password with
// LumenAccount as someone types. The helper that makes the account must check
// them again, and must not grow rules of its own that could come to differ.
// So this is the same source, built as a program: one request on standard
// input, {"name": …, "login": …, "password": …}, and one answer,
// {"problem": "", "name": "the name as the account record holds it"}.
// "problem" names the first answer the rules turn down: "name", "login",
// "taken" (an account or group already has that sign-in name) or "password".
// The helper runs it as nobody. Nothing is printed but the answer.
#import <LumenStep/LumenAccount.inc>

static NSString *text(id request, NSString *key) {
    id value = [request isKindOfClass:[NSDictionary class]] ? [request objectForKey:key] : nil;
    return [value isKindOfClass:[NSString class]] ? value : nil;
}

static NSString *table(NSString *path) {
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL]
        ?: [NSString stringWithContentsOfFile:path encoding:NSISOLatin1StringEncoding error:NULL];
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    NSData *input = [[NSFileHandle fileHandleWithStandardInput] readDataToEndOfFile];
    id request = [input length] ? [NSJSONSerialization JSONObjectWithData:input options:0 error:NULL] : nil;
    NSString *name = text(request, @"name"), *login = text(request, @"login"), *password = text(request, @"password");
    if (!name || !login || !password) return 2;

    NSString *plain = LMAccountPlainName(name), *problem = @"";
    if (![plain length]) problem = @"name";
    else if (!LMAccountLoginIsValid(login, [NSSet set])) problem = @"login";
    else if (!LMAccountLoginIsValid(login, LMAccountLoginsTaken(table(@"/etc/passwd"), table(@"/etc/group"))))
        problem = @"taken";
    else if (!LMAccountPasswordIsValid(password)) problem = @"password";

    NSDictionary *answer = [NSDictionary dictionaryWithObjectsAndKeys:problem, @"problem", plain, @"name", nil];
    NSData *output = [NSJSONSerialization dataWithJSONObject:answer options:0 error:NULL];
    if (!output) return 2;
    [[NSFileHandle fileHandleWithStandardOutput] writeData:output];
    [[NSFileHandle fileHandleWithStandardOutput] writeData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding]];
    [pool release];
    return 0;
}
