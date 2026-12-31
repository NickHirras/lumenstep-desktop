# First-Party Telemetry Backend (`telemetry.lumenstep.org`)

`telemetry/` contains the zero-dependency Cloudflare Worker and Cloudflare D1 schema backing LumenStep's two opt-in first-party reports:

1. **Weekly usage summary (`POST /v1/pulse`)** — controlled in **System Settings → Privacy → Diagnostics & Crash Reports → Weekly usage summary** (`desktop/usage_pulse.py`, off by default).
2. **Hardware report (`POST /v1/hardware`)** — offered once in **Welcome** and on demand in **System Settings → About → Hardware report** (`welcome/send-report`).
3. **Public aggregated summary (`GET /v1/summary.json`)** — read-only aggregated counts cached for one hour (`Cache-Control: public, max-age=3600`) for `https://lumenstep.org/telemetry/`.

## Privacy by construction

- **Zero IP or header logging:** `worker.js` never reads, logs, or stores `CF-Connecting-IP`, `X-Forwarded-For`, cookies, or `User-Agent`, and `wrangler.toml` keeps `[observability] enabled = false`.
- **Day-only timestamps:** Both D1 tables store only `received_day` (`YYYY-MM-DD` UTC), never wall-clock timestamps.
- **No persistent machine ID:** `usage_pulses` deduplicates on `(week_bucket, week_token)`, where `week_token` is a random 128-bit hex token tied solely to that ISO week (`YYYY-Www`) and discarded when the week changes.
- **Strict allowlists & PII rejection:** `POST /v1/pulse` rejects payloads larger than `16 KiB`, unknown top-level keys, any string containing `/home/`, `@`, or control characters, any app or feature key outside the bundled first-party allowlist, and any `unhandled_mimes` key that is not a standard lowercase `type/subtype` MIME string.

## Deploy & migrate D1

Run from the repository root with Wrangler authenticated to the LumenStep Cloudflare account:

```bash
# 1. Create the D1 database once and copy its database_id into telemetry/wrangler.toml:
npx wrangler d1 create lumenstep-telemetry

# 2. Apply the schema locally (for local previews) and remotely:
npx wrangler d1 execute lumenstep-telemetry --local --config telemetry/wrangler.toml --file=telemetry/schema.sql
npx wrangler d1 execute lumenstep-telemetry --remote --config telemetry/wrangler.toml --file=telemetry/schema.sql

# 3. (Optional) Create and bind an R2 bucket for daily NDJSON pulse archives:
npx wrangler r2 bucket create lumenstep-telemetry-archive
# Then uncomment [[r2_buckets]] in telemetry/wrangler.toml.

# 4. Deploy the Worker and attach the custom domain telemetry.lumenstep.org:
npx wrangler deploy --config telemetry/wrangler.toml
```

## Cutover for Welcome hardware reports

Live installations currently read `welcome/report-form.json` (posting form-urlencoded fields to the Google Form), while `welcome/send-report` already supports both `"fields"` form-urlencoded targets and `"format": "json"` Cloudflare targets.

Once `telemetry.lumenstep.org` is live and verified:

1. Test `https://telemetry.lumenstep.org/v1/summary.json` and verify a sample hardware report submission in a disposable VM with `LUMEN_WELCOME_FORM=welcome/report-cloudflare.json`.
2. Copy `welcome/report-cloudflare.json` over `welcome/report-form.json` (keeping `welcome/report-cloudflare.json` identical or retiring the staging copy in the cutover commit) and update the destination sentence in Welcome's catalog and `docs/welcome.md`.
3. `POST /v1/hardware` accepts both `application/json` and `application/x-www-form-urlencoded`, so neither transport depends on synchronized client updates.

## Automated tests

```bash
python3 -B -m unittest telemetry/test_worker.py
```

`telemetry/test_worker.py` verifies SQLite schema constraints directly in Python and runs `telemetry/worker.js` in Node.js against an in-memory D1 database (`node:sqlite`) and R2 bucket stand-in. No network requests are made.
