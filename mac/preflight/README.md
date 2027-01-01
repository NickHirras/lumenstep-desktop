# Mac hardware check

Run `/bin/bash mac/preflight/check` from the checkout in internal macOS 12 or
later. Connect only the PNY RP60 directly to the Mac. No administrator access
or additional software is required.

This read-only inventory checks the 16-inch M1 Pro MacBook Pro model, reports
the macOS version and available space on its data volume, and looks for one
external physical PNY RP60 2 TB drive using USB. A zero exit status means the
reported hardware matches this prototype. A nonzero status means the check
stopped. No serial numbers, disk identifiers, or volume names are printed.

Available space can exceed what APFS can release. USB identification cannot
establish whether Linux can start or resume from the drive. A drive with no
visible partitions can still contain data. This check neither selects a target
for installation nor authorizes any changes. Back up both drives separately.

Run `python3 -B mac/preflight/test_check.py` to check the inventory logic with
synthetic disk reports on Linux or macOS.
