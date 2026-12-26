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

    // Update All takes a plan of installs and their configuration, and nothing else.
    assert(batch_plan("Inst app [1] (2 Debian [amd64])\nInst new (2 Debian [amd64])\nConf app (2 Debian [amd64])\n"));
    assert(!batch_plan("Inst app [1] (2 Debian [amd64])\nRemv old [1]\n"));
    assert(!batch_plan("Purg old [1]\nInst app [1] (2 Debian [amd64])\n"));
    assert(!batch_plan("Conf app (2 Debian [amd64])\n"));
    assert(!batch_plan("Inst app [1] (2 Debian [amd64])"));
    assert(!batch_plan("Inst app [1] (2 Debian [amd64])\n--allow-remove-essential\n"));
    assert(!batch_plan("") && !batch_plan(NULL));

    // Firmware validator and JSON/plan matching checks (read-only).
    assert(valid_fwupd_device_id("2e5dfda6e06db5951d9defd894a45dc737a76da7"));
    assert(valid_fwupd_device_id("b7787ed5-7008-4da9-8475-b8779d835882"));
    assert(!valid_fwupd_device_id("short"));
    assert(!valid_fwupd_device_id("--force-1234567890abcdef"));
    assert(!valid_fwupd_device_id("2E5DFDA6E06DB5951D9DEFD894A45DC737A76DA7"));
    assert(!valid_fwupd_device_id("2e5dfda6e06db595;id123456"));
    assert(!valid_fwupd_device_id("2e5dfda6--06db5951d9defd89"));
    assert(!valid_fwupd_device_id("2e5dfda6e06db5951d9defd-"));
    assert(valid_fwupd_version("0.1.72"));
    assert(valid_fwupd_version("2.0.1-rc1+deb13u1"));
    assert(!valid_fwupd_version(""));
    assert(!valid_fwupd_version("-y"));
    assert(!valid_fwupd_version("--allow-older"));
    assert(!valid_fwupd_version("1..2"));
    assert(!valid_fwupd_version("1.0;id"));

    const char *fw_json =
        "{\"Devices\":["
        "{\"Name\":\"System Firmware\",\"DeviceId\":\"2e5dfda6e06db5951d9defd894a45dc737a76da7\","
        "\"Flags\":[\"internal\",\"require-ac\",\"needs-reboot\"],\"Version\":\"0.1.70\","
        "\"Releases\":[{\"Version\":\"0.1.72\",\"Size\":12345,\"Summary\":\"Fix\"},{\"Version\":\"0.1.71\"}]},"
        "{\"Name\":\"Thunderbolt\",\"DeviceId\":\"b7787ed5-7008-4da9-8475-b8779d835882\","
        "\"Version\":\"31.00\",\"Releases\":[{\"Version\":\"33.00\"}]}"
        "]}";
    struct fwupd_update_item live[8], plan[8];
    size_t live_n = 0, plan_n = 0;
    assert(fwupd_parse_updates_json(fw_json, live, 8, &live_n) && live_n == 2);
    assert(!strcmp(live[0].device_id, "2e5dfda6e06db5951d9defd894a45dc737a76da7"));
    assert(!strcmp(live[0].current_version, "0.1.70"));
    assert(!strcmp(live[0].target_version, "0.1.72"));
    assert(!strcmp(live[1].device_id, "b7787ed5-7008-4da9-8475-b8779d835882"));
    assert(!strcmp(live[1].target_version, "33.00"));
    struct fwupd_update_item bad_items[4];
    size_t bad_n = 0;
    assert(!fwupd_parse_updates_json("{\"Devices\":[broken", bad_items, 4, &bad_n));

    const char *good_plan =
        "Fwupd 2e5dfda6e06db5951d9defd894a45dc737a76da7 0.1.70 0.1.72\n"
        "Fwupd b7787ed5-7008-4da9-8475-b8779d835882 31.00 33.00\n";
    assert(parse_fwupd_plan(good_plan, plan, 8, &plan_n) && plan_n == 2);
    assert(fwupd_plan_matches_updates(live, live_n, plan, plan_n, true));
    assert(fwupd_plan_matches_updates(live, live_n, &plan[0], 1, false));
    assert(!fwupd_plan_matches_updates(live, live_n, &plan[0], 1, true));
    strcpy(plan[0].target_version, "0.1.73");
    assert(!fwupd_plan_matches_updates(live, live_n, plan, plan_n, true));
    assert(!parse_fwupd_plan("Fwupd 2e5dfda6e06db5951d9defd894a45dc737a76da7 0.1.70 0.1.72\n"
                             "Fwupd 2e5dfda6e06db5951d9defd894a45dc737a76da7 0.1.70 0.1.72\n", plan, 8, &plan_n));
    assert(!parse_fwupd_plan("Inst 2e5dfda6e06db5951d9defd894a45dc737a76da7 0.1.70 0.1.72\n", plan, 8, &plan_n));
    return 0;
}
