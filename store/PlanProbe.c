// SPDX-License-Identifier: GPL-2.0-or-later
// Exercise only the read-only comparison. No privileged entry point is called.
#define main unused_helper_entry
#include "lumen-store-helper.c"
#undef main
#include <assert.h>

static void digest_of(const char *text, char out[65]) {
    struct store_sha256 sum;
    store_sha256_init(&sum);
    store_sha256_update(&sum, text, strlen(text));
    store_sha256_hex(&sum, out);
}

int main(void) {
    // SHA-256 against the vectors of FIPS 180-4: empty, one block, two blocks, a million letters.
    char hex[65], again[65];
    digest_of("", hex);
    assert(!strcmp(hex, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"));
    digest_of("abc", hex);
    assert(!strcmp(hex, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"));
    digest_of("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq", hex);
    assert(!strcmp(hex, "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"));
    struct store_sha256 sum;
    store_sha256_init(&sum);
    for (int i = 0; i < 100000; i++) store_sha256_update(&sum, "aaaaaaaaaa", 10);
    store_sha256_hex(&sum, hex);
    assert(!strcmp(hex, "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0"));

    // A plan's digest is that of its records alone, each ended by one newline:
    // notices do not count, and neither does a last line without its newline.
    const char *records = "Remv old [1]\nInst app [1] (2 Debian [amd64])\nConf app (2 Debian [amd64])\n";
    const char *output = "Notice\nRemv old [1]\nReading\nInst app [1] (2 Debian [amd64])\nConf app (2 Debian [amd64])";
    digest_of(records, hex);
    store_plan_digest(output, strlen(output), again);
    assert(!strcmp(hex, again));
    store_plan_digest(records, strlen(records) - 1, again);
    assert(!strcmp(hex, again));
    store_plan_digest(records, strlen(records) - 2, again);
    assert(strcmp(hex, again));
    const char *other = "Remv old [1]\nInst app [1] (3 Debian [amd64])\nConf app (2 Debian [amd64])\n";
    store_plan_digest(other, strlen(other), again);
    assert(strcmp(hex, again));
    assert(valid_digest(hex) && !valid_digest("") && !valid_digest(NULL) && !valid_digest(records));
    assert(!valid_digest("E3B0C44298FC1C149AFBF4C8996FB92427AE41E4649B934CA495991B7852B855"));
    assert(!valid_digest("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b85"));
    assert(!valid_digest("--no-remove44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b78"));

    // The helper's own simulation: the same digest, and what the records say.
    char *fixture[] = { "/usr/bin/printf", "%s", (char *)output, NULL };
    struct plan_facts facts;
    assert(simulate(fixture, (char *[]){ "app", NULL }, false, &facts) && reviewed(&facts, hex));
    assert(facts.installs && facts.removals && facts.targets[0].hits == 1 && !strcmp(facts.targets[0].version, "2"));
    assert(simulate(fixture, (char *[]){ "old", NULL }, true, &facts) && facts.targets[0].hits == 1);
    assert(simulate(fixture, (char *[]){ "ap", NULL }, false, &facts) && !facts.targets[0].hits);
    assert(simulate(fixture, (char *[]){ "app", NULL }, true, &facts) && !facts.targets[0].hits);
    char *failing[] = { "/usr/bin/false", NULL };
    assert(!simulate(failing, NULL, false, &facts));
    char *version[] = { "/usr/bin/printf", "%s", "Inst app [1] (2:1.0~rc1-3+b1 Debian [amd64])\n", NULL };
    assert(simulate(version, (char *[]){ "app", NULL }, false, &facts) && !strcmp(facts.targets[0].version, "2:1.0~rc1-3+b1"));
    assert(batch_facts(&facts));
    char *slash[] = { "/usr/bin/printf", "%s", "Inst app (2/suite Debian [amd64])\n", NULL };
    assert(!simulate(slash, (char *[]){ "app", NULL }, false, &facts));
    char *twice[] = { "/usr/bin/printf", "%s", "Inst app (2 Debian [amd64])\nInst app (2 Debian [i386])\n", NULL };
    assert(simulate(twice, (char *[]){ "app", NULL }, false, &facts) && facts.targets[0].hits == 2);

    // Every target must be accounted for separately, including non-leading
    // package names. The helper validates the entire list before taking locks.
    char *multi[] = { "/usr/bin/printf", "%s", "Inst artist (2 Debian [amd64])\nInst art (3 Debian [amd64])\n", NULL };
    char *targets[] = { "art", "artist", "absent", NULL };
    assert(simulate(multi, targets, false, &facts));
    assert(facts.targets[0].hits == 1 && !strcmp(facts.targets[0].version, "3"));
    assert(facts.targets[1].hits == 1 && !strcmp(facts.targets[1].version, "2"));
    assert(facts.targets[2].hits == 0);
    char *call[] = { "helper", "packages", "install-pkg", "app", "extra", hex, NULL };
    assert(command_in_class(6, call));
    call[4] = "app";
    assert(!command_in_class(6, call));
    call[4] = "--allow-unauthenticated";
    assert(!command_in_class(6, call));
    call[4] = "extra";
    call[1] = "catalog";
    assert(!command_in_class(6, call));

    char names[STORE_BATCH_LIMIT + 1][12];
    char *many[STORE_BATCH_LIMIT + 6] = { "helper", "packages", "remove-pkg" };
    for (int i = 0; i <= STORE_BATCH_LIMIT; i++) {
        snprintf(names[i], sizeof(names[i]), "app-%d", i);
        many[i + 3] = names[i];
    }
    many[STORE_BATCH_LIMIT + 4] = hex;
    assert(!command_in_class(STORE_BATCH_LIMIT + 5, many));
    many[STORE_BATCH_LIMIT + 3] = hex;
    assert(command_in_class(STORE_BATCH_LIMIT + 4, many));

    // Update All takes installs and their configuration, and nothing else.
    char *removing[] = { "/usr/bin/printf", "%s", "Inst app [1] (2 Debian [amd64])\nRemv old [1]\n", NULL };
    assert(simulate(removing, NULL, false, &facts) && !batch_facts(&facts));
    char *purging[] = { "/usr/bin/printf", "%s", "Purg old [1]\nInst app [1] (2 Debian [amd64])\n", NULL };
    assert(simulate(purging, NULL, false, &facts) && !batch_facts(&facts));
    char *idle[] = { "/usr/bin/printf", "%s", "Conf app (2 Debian [amd64])\n", NULL };
    assert(simulate(idle, NULL, false, &facts) && !batch_facts(&facts));

    // The command that is simulated and then applied.
    char *argv[PLAN_ARGV];
    package_command(argv, "upgrade-pkg", true, false, (char *[]){ "app=2:1.0~rc1-3+b1", NULL });
    assert(!strcmp(argv[1], "-s") && !strcmp(argv[9], "--no-remove") && !strcmp(argv[10], "--only-upgrade"));
    assert(!strcmp(argv[11], "install") && !strcmp(argv[12], "--") && !strcmp(argv[13], "app=2:1.0~rc1-3+b1") && !argv[14]);
    package_command(argv, "install-pkg", false, false, (char *[]){ "app=2", NULL });
    assert(!strcmp(argv[9], "install") && !strcmp(argv[11], "app=2") && !argv[12]);
    package_command(argv, "install-deb", true, true, (char *[]){ "/tmp/app.deb", NULL });
    assert(!strcmp(argv[9], "--no-remove") && !strcmp(argv[10], "--reinstall") && !strcmp(argv[13], "/tmp/app.deb") && !argv[14]);
    package_command(argv, "remove-pkg", false, false, (char *[]){ "app", NULL });
    assert(!strcmp(argv[9], "remove") && !strcmp(argv[11], "app") && !argv[12]);

    package_command(argv, "install-pkg", true, false, (char *[]){ "artist=2", "art=3", NULL });
    assert(!strcmp(argv[12], "artist=2") && !strcmp(argv[13], "art=3") && !argv[14]);

    // Names from dpkg's database go to APT as they are, so only what a
    // package can be called passes.
    assert(valid_installed_name("libc6:amd64") && valid_installed_name("g++-14") && !valid_installed_name("-o"));
    assert(!valid_installed_name("a") && !valid_installed_name("lib c6") && !valid_installed_name("Libc6"));
    assert(!valid_installed_name("libc6=2.41") && !valid_installed_name("libc6/stable"));

    // A helper with no pipe as standard input has nobody to cancel it.
    assert(!cancel_requested());
    int line[2];
    assert(pipe(line) == 0);
    cancel_fd = line[0];
    assert(!cancel_requested());
    close(line[1]);
    assert(cancel_requested() && !begin_changes() && cancel_fd == line[0]);
    cancel_fd = -1;
    assert(begin_changes());
    // A line that can only report an error is a request as well: the writing
    // end of a pipe nobody reads, or a descriptor that is not open.
    int broken[2];
    assert(pipe(broken) == 0);
    close(broken[0]);
    cancel_fd = broken[1];
    assert(cancel_requested() && !begin_changes());
    close(broken[1]);
    assert(cancel_requested() && wait_for_package_managers() == STORE_CANCELLED);
    cancel_fd = -1;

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
