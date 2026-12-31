-- SPDX-License-Identifier: GPL-2.0-or-later
-- Cloudflare D1 SQLite schema for LumenStep opt-in telemetry (telemetry.lumenstep.org).
--
-- Privacy invariant by schema construction:
--   * No IP addresses, User-Agent strings, hostnames, account names, or persistent machine UUIDs.
--   * Timestamps are coarse UTC calendar days only (YYYY-MM-DD).
--   * Weekly usage summaries deduplicate on (week_bucket, week_token), where week_token is an
--     ephemeral 128-bit random hex token discarded and regenerated each ISO week.

CREATE TABLE IF NOT EXISTS usage_pulses (
    week_bucket TEXT NOT NULL,
    week_token TEXT NOT NULL,
    schema_version INTEGER NOT NULL DEFAULT 1,
    received_day TEXT NOT NULL CHECK (length(received_day) = 10),
    lumenstep_version TEXT NOT NULL,
    arch TEXT NOT NULL,
    install_age_bucket TEXT NOT NULL CHECK (install_age_bucket IN ('week_1', 'month_1', 'month_3+')),
    display_scale TEXT NOT NULL,
    display_count_bucket TEXT NOT NULL CHECK (display_count_bucket IN ('1', '2', '3+')),
    dark_mode INTEGER NOT NULL CHECK (dark_mode IN (0, 1)),
    reduce_motion INTEGER NOT NULL CHECK (reduce_motion IN (0, 1)),
    xwayland_installed INTEGER NOT NULL CHECK (xwayland_installed IN (0, 1)),
    app_launches TEXT NOT NULL DEFAULT '{}',
    features TEXT NOT NULL DEFAULT '{}',
    input_kinds TEXT NOT NULL DEFAULT '{}',
    unhandled_mimes TEXT NOT NULL DEFAULT '{}',
    PRIMARY KEY (week_bucket, week_token)
) WITHOUT ROWID;

CREATE INDEX IF NOT EXISTS idx_usage_pulses_received_day
    ON usage_pulses (received_day);

CREATE INDEX IF NOT EXISTS idx_usage_pulses_version
    ON usage_pulses (lumenstep_version);

CREATE INDEX IF NOT EXISTS idx_usage_pulses_arch
    ON usage_pulses (arch);

CREATE TABLE IF NOT EXISTS hardware_reports (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    received_day TEXT NOT NULL CHECK (length(received_day) = 10),
    computer TEXT NOT NULL DEFAULT '',
    lumenstep_version TEXT NOT NULL DEFAULT '',
    report_text TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_hardware_reports_received_day
    ON hardware_reports (received_day);

CREATE INDEX IF NOT EXISTS idx_hardware_reports_computer
    ON hardware_reports (computer);

CREATE INDEX IF NOT EXISTS idx_hardware_reports_version
    ON hardware_reports (lumenstep_version);
