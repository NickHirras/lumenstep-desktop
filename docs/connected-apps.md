# Connected apps in LumenStep

## Product direction

A person should be able to add an account once, leave Settings and get on with their work in any open application. A returning user should be able to find a message from ten years ago before a new laptop finishes indexing. The interface must distinguish a genuinely empty view from one that is loading, partially cached, disconnected or missing permission.

Keep the familiar LumenStep window controls, global menus, natural keyboard navigation, typography and theme. Each app should use its own vocabulary. A person belongs in an address book, an appointment on a calendar and a document in a folder. The account matters most when choosing a destination or resolving a problem. Show it there. Preserve selection and scroll position when results change.

## Build sequence

1. **System Settings and the account service.** Move account controls into the existing Objective-C Settings window. Delegate browser authorization and credential storage to the provider and keyring. Bind each source to the provider identity, account and source identifier. Let applications discover changes after launch. Keep installed and disposable sessions separate.
2. **Contacts and Calendar.** Reuse AddressManager’s local address book and SimpleAgenda’s local events and alarms. Keep search, lists, photos, vCard, month, week, day and reminder controls. Bring remote data into the same native views without copying it into the local stores. Support Google and discover compatible CalDAV and CardDAV sources through Evolution.
3. **Mail.** Replace the installed reader and composer with an Objective-C application. Keep a path to local mail. Load mailbox headers in pages, fetch bodies and attachments only as needed and search the server before a local index exists. Preserve drafts. Support Gmail and independent IMAP, POP and SMTP servers. POP downloads must leave originals intact.
4. **Files.** Retain GWorkspace and the LumenStep browser, preview and file operations. Use a separate rclone mount and write cache for each verified Google identity. Keep the account visible in Files and treat provider-native documents as browser shortcuts. Expose the limitations of duplicate filenames and cloud write-back.
5. **Verification and publication.** Run isolated provider, application and packaging tests. Review the actual windows at normal, compact and maximized sizes, in light and dark. Refresh the tour, screenshots and setup guidance after the interactions settle. Push verified work to main. Hold public package releases for the maintainer’s live walkthrough and follow-up fixes.

## Acceptance scenarios

These are targets, not benchmark results. Record the build, machine, network conditions, median and 95th percentile for any timing claim. Compare the same workload against the previous release. Distinguish cached results from network time.

- With 100,000 messages, the first list request must fetch at most one bounded page of headers. It must not request all bodies or wait for a full-folder download. Search for a unique subject at the far end of the mailbox. Disconnect halfway through a send and check that restart cannot send it again.
- Search 10,000 contacts including accents and duplicate names. Find the last entry and edit a copy in a disposable book. Check the untouched fields, other books and local data. Revoke access while a card is open.
- Navigate back ten years and forward a year. Overlay busy calendars with simultaneous appointments, all-day spans, daylight-saving transitions and repeating meetings. Check that navigating quickly never paints results for the wrong interval. Preserve exceptions and organizer data.
- Navigate a deep Drive tree with duplicate names and a directory of 10,000 entries. Check folder search, interrupted transfers, permissions, read-only documents and account removal. Resolve duplicate names in the provider before testing mutations. Check that edits in one mount never touch another account.
- Inject ten seconds of latency into each service separately. No other app should stall. Aim for local visual feedback in 100 ms and useful cached content in 500 ms at the 95th percentile on the reference laptop. Measure memory as history grows by 10×. No per-row view allocation for the full history.
- Test clean and upgraded Debian 13 and Sid sessions. Run the offline demo with no network and no user account. Inspect logs for secrets. Confirm drafts survive termination, uncertain mutations never replay automatically, and local edits survive upgrade and rollback.

## Maintainer walkthrough before release

Use the signed-in desktop only during a user-directed walkthrough. Start with reading and searching. Compare known items with the provider, including the primary and shared calendars. Open an app before connecting and another afterwards. Test reconnecting and logging in again. Use disposable records and a self-addressed message only after explicit approval. Verify every mutation from another client and resolve any uncertain operation before retrying. Never include live user data in published screenshots, logs or videos.

## Repeat the isolated checks

Build both Debian suites with `./lumen packages both`, then run `bash google/check` to create the disposable account test image. The latter runs the protocol servers on loopback and exercises a temporary Evolution database inside a container. Running the Evolution tests directly on a workstation could modify personal data.

```sh
LUMEN_TEST_IMAGE=localhost/lumen-goa-test bash google/build-test
bash google/connected-test
bash google/review-test
for mode in light dark; do
    export LUMEN_TEST_APPEARANCE="$mode"
    bash desktop/accounts-ui-test
    LUMEN_CALENDAR_OUT="$PWD/build/calendar-online/$mode" bash calendar/online-test
    bash contacts/online-test
    bash gnumail/online-test
    bash files/drive-ui-test
done
```

The connected test captures the packaged windows on a private Wayland seat at their default size, tiled to 760 × 495 and maximized. It also opens the packaged review dialog and cancels without approving. Compare the captures in `build/connected/` with the individual dialog and failure-state tests. The provider data is fictional. For a separate filesystem check, `bash google/mount-test` uses unprivileged FUSE and two temporary local rclone backends. It needs rclone and fusermount3 on the test system. It does not open personal remotes.
