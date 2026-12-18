// SPDX-License-Identifier: GPL-2.0-or-later
// Exercise only the read-only comparison. No privileged entry point is called.
#define main unused_helper_entry
#include "lumen-store-helper.c"
#undef main
#include <assert.h>

int main(void) {
    char *fixture[] = { "/usr/bin/printf", "%s",
        "Notice\nRemv old [1]\nInst app [1] (2 Debian [amd64])\nConf app (2 Debian [amd64])\n", NULL };
    assert(matches_review(fixture, "Remv old [1]\nInst app [1] (2 Debian [amd64])\nConf app (2 Debian [amd64])\n", false));
    assert(!matches_review(fixture, "Inst app [1] (2 Debian [amd64])\nConf app (2 Debian [amd64])\n", false));
    assert(!matches_review(fixture, "Remv old [1]\nInst app [1] (3 Debian [amd64])\nConf app (2 Debian [amd64])\n", false));
    assert(!matches_review(fixture, "Remv old [1]\nInst app [1] (2 Debian [amd64])\n", false));
    assert(!matches_review(fixture, "", false));
    struct package_args args;
    assert(package_arguments(&args, "upgrade-pkg", "app",
        "Inst app [1] (2:1.0~rc1-3+b1 Debian [amd64])\n"));
    assert(!strcmp(args.argv[9], "--no-remove") && !strcmp(args.argv[10], "--only-upgrade"));
    assert(!strcmp(args.argv[13], "app=2:1.0~rc1-3+b1"));
    assert(package_arguments(&args, "install-pkg", "app", "Inst app (2 Debian [amd64])\n"));
    assert(!strcmp(args.argv[9], "--no-remove") && !strcmp(args.argv[12], "app=2"));
    assert(package_arguments(&args, "install-deb", "/tmp/app.deb", "Inst app (2 local-deb [all])\n"));
    assert(!strcmp(args.argv[9], "--no-remove") && !strcmp(args.argv[12], "/tmp/app.deb"));
    assert(package_arguments(&args, "install-pkg", "app", "Inst app (2 Debian [amd64])\nPurg old [1]\n"));
    assert(!strcmp(args.argv[9], "install"));
    assert(package_arguments(&args, "remove-pkg", "app", "Remv app [2]\n"));
    assert(!strcmp(args.argv[9], "remove"));
    assert(!package_arguments(&args, "install-pkg", "app", "Inst apple (2 Debian [amd64])\n"));
    assert(!package_arguments(&args, "install-pkg", "app", "Inst app (2/suite Debian [amd64])\n"));
    return 0;
}
