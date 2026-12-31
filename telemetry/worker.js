// SPDX-License-Identifier: GPL-2.0-or-later
/**
 * First-party Cloudflare Worker for LumenStep opt-in telemetry (telemetry.lumenstep.org).
 *
 * Endpoints:
 *   POST /v1/pulse        — Opt-in weekly usage summary (strictly validated JSON <= 16 KiB)
 *   POST /v1/hardware     — Opt-in Welcome / About hardware report (JSON or form-urlencoded <= 16 KiB)
 *   GET  /v1/summary.json — Public aggregated counts for https://lumenstep.org/telemetry/
 *
 * Privacy guarantees:
 *   - Never reads, forwards, logs, or stores client IP headers or User-Agent strings.
 *   - Stores only coarse UTC calendar dates (YYYY-MM-DD).
 *   - Rejects unknown keys, home-directory paths, @ characters in pulse payloads, control
 *     characters, non-allowlisted app/feature/input keys, and non-standard MIME strings.
 */

export const MAX_PAYLOAD_BYTES = 16 * 1024;
export const HARDWARE_HEADING = 'LumenStep hardware report ';

export const ALLOWLISTED_APPS = Object.freeze([
  'Activity Monitor',
  'App Builder',
  'Assistant',
  'Calculator',
  'Calendar',
  'Camera',
  'Chess',
  'Contacts',
  'Controls',
  'Dictionary',
  'Editor',
  'Files',
  'Fonts',
  'Install LumenStep',
  'Interface Builder',
  'Listen',
  'Lumen',
  'Mail',
  'Notes',
  'PikoPixel',
  'Preview',
  'ProjectCenter',
  'Reader',
  'Recorder',
  'Restore LumenStep',
  'Store',
  'System Settings',
  'Terminal',
  'Vienna',
  'Virtual Machines',
  'Watch',
  'Welcome',
]);

export const ALLOWLISTED_FEATURES = Object.freeze([
  'actions',
  'assistant',
  'backups',
  'casting',
  'clipboard_history',
  'continuity',
  'demo_mode',
  'dictation',
  'file_history',
  'firewall',
  'focus_session',
  'live_captions',
  'local_models',
  'on_screen_keyboard',
  'personal_apps',
  'quick_insert',
  'recall',
  'screen_recording',
  'screenshot',
  'summon_console',
  'widgets',
  'workspaces',
]);

export const ALLOWLISTED_INPUT_KINDS = Object.freeze([
  'keyboard',
  'mouse',
  'on_screen_keyboard',
  'pointing_stick',
  'stylus',
  'touchpad',
  'touchscreen',
  'voice_dictation',
]);

export const ALLOWLISTED_ARCHES = Object.freeze([
  'aarch64',
  'amd64',
  'arm64',
  'unknown',
  'x86_64',
]);

export const ALLOWLISTED_INSTALL_AGES = Object.freeze([
  'week_1',
  'month_1',
  'month_3+',
]);

export const ALLOWLISTED_DISPLAY_COUNTS = Object.freeze([
  '1',
  '2',
  '3+',
]);

const APP_SET = new Set(ALLOWLISTED_APPS);
const FEATURE_SET = new Set(ALLOWLISTED_FEATURES);
const INPUT_KIND_SET = new Set(ALLOWLISTED_INPUT_KINDS);
const ARCH_SET = new Set(ALLOWLISTED_ARCHES);
const INSTALL_AGE_SET = new Set(ALLOWLISTED_INSTALL_AGES);
const DISPLAY_COUNT_SET = new Set(ALLOWLISTED_DISPLAY_COUNTS);

const PULSE_KEYS = new Set([
  'schema_version',
  'week_bucket',
  'week_token',
  'lumenstep_version',
  'arch',
  'install_age_bucket',
  'display_scale',
  'display_count_bucket',
  'dark_mode',
  'reduce_motion',
  'xwayland_installed',
  'app_launches',
  'features',
  'input_kinds',
  'unhandled_mimes',
]);

const HARDWARE_KEYS = new Set(['computer', 'version', 'report']);

const WEEK_BUCKET_RE = /^\d{4}-W(?:0[1-9]|[1-4]\d|5[0-3])$/;
const WEEK_TOKEN_RE = /^[0-9a-f]{32}$/;
const VERSION_RE = /^[A-Za-z0-9._+-]{1,64}$/;
const SCALE_STRING_RE = /^(\d{2,3})%$/;
const STANDARD_MIME_RE = /^(?:application|audio|chemical|font|image|inode|message|model|multipart|text|video)\/[a-z0-9][a-z0-9.+-]{0,63}$/;
const PULSE_CONTROL_RE = /[\x00-\x1f\x7f]/;
const HARDWARE_UNSAFE_CONTROL_RE = /[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/;
const HOME_PATH_RE = /\/(?:home|Users)\/|\/run\/user\//i;
const EMAIL_RE = /\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b/;

const CORS_HEADERS = Object.freeze({
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
  'Access-Control-Allow-Headers': 'Content-Type',
});

function utcDayString(now = new Date()) {
  return now.toISOString().slice(0, 10);
}

function jsonResponse(body, status = 200, extraHeaders = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      'Content-Type': 'application/json; charset=utf-8',
      'X-Content-Type-Options': 'nosniff',
      ...CORS_HEADERS,
      ...extraHeaders,
    },
  });
}

function sanitizeInboundHeaders(request) {
  // Construct a minimal view with only Content-Type and Content-Length so client IP
  // and User-Agent headers are never inspected anywhere in the handler pipeline.
  return {
    contentType: (request.headers.get('content-type') || '').toLowerCase(),
    contentLength: request.headers.get('content-length'),
  };
}

async function readBoundedBody(request, meta) {
  if (meta.contentLength !== null) {
    const declared = Number(meta.contentLength);
    if (!Number.isFinite(declared) || declared < 0) {
      return { error: 'invalid content-length', status: 400 };
    }
    if (declared > MAX_PAYLOAD_BYTES) {
      return { error: 'payload exceeds 16 KiB limit', status: 413 };
    }
  }
  const buffer = await request.arrayBuffer();
  if (buffer.byteLength === 0) {
    return { error: 'empty request body', status: 400 };
  }
  if (buffer.byteLength > MAX_PAYLOAD_BYTES) {
    return { error: 'payload exceeds 16 KiB limit', status: 413 };
  }
  let text;
  try {
    text = new TextDecoder('utf-8', { fatal: true }).decode(buffer);
  } catch {
    return { error: 'body must be valid UTF-8', status: 400 };
  }
  return { text };
}

function isPlainObject(value) {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) {
    return false;
  }
  const proto = Object.getPrototypeOf(value);
  return proto === Object.prototype || proto === null;
}

function hasForbiddenPulseString(value, depth = 0) {
  if (depth > 6) {
    return true;
  }
  if (typeof value === 'string') {
    return (
      HOME_PATH_RE.test(value) ||
      value.includes('@') ||
      PULSE_CONTROL_RE.test(value)
    );
  }
  if (Array.isArray(value)) {
    return value.some((item) => hasForbiddenPulseString(item, depth + 1));
  }
  if (value && typeof value === 'object') {
    for (const [k, v] of Object.entries(value)) {
      if (hasForbiddenPulseString(k, depth + 1) || hasForbiddenPulseString(v, depth + 1)) {
        return true;
      }
    }
  }
  return false;
}

function normalizeDisplayScale(raw) {
  if (typeof raw === 'string') {
    const match = SCALE_STRING_RE.exec(raw);
    if (!match) {
      return null;
    }
    const pct = Number(match[1]);
    if (pct < 25 || pct > 400) {
      return null;
    }
    return `${pct}%`;
  }
  if (typeof raw === 'number' && Number.isFinite(raw)) {
    const pct = raw <= 4.0 ? Math.round(raw * 100) : Math.round(raw);
    if (pct < 25 || pct > 400) {
      return null;
    }
    return `${pct}%`;
  }
  return null;
}

function normalizeBoolBit(raw) {
  if (typeof raw === 'boolean') {
    return raw ? 1 : 0;
  }
  if (raw === 0 || raw === 1) {
    return raw;
  }
  return null;
}

function validateCountMap(raw, keyValidator, label, maxEntries = 64) {
  if (raw === undefined) {
    return { value: {} };
  }
  if (!isPlainObject(raw)) {
    return { error: `${label} must be a JSON object` };
  }
  const entries = Object.entries(raw);
  if (entries.length > maxEntries) {
    return { error: `${label} has too many entries` };
  }
  const cleaned = {};
  for (const [key, count] of entries) {
    if (!keyValidator(key)) {
      return { error: `disallowed key in ${label}` };
    }
    if (!Number.isInteger(count) || count < 1 || count > 100000) {
      return { error: `counts in ${label} must be integers between 1 and 100000` };
    }
    cleaned[key] = count;
  }
  return { value: cleaned };
}

export function validatePulsePayload(payload) {
  if (!isPlainObject(payload)) {
    return { error: 'pulse payload must be a JSON object' };
  }
  for (const key of Object.keys(payload)) {
    if (!PULSE_KEYS.has(key)) {
      return { error: `unknown top-level key: ${key}` };
    }
  }
  if (hasForbiddenPulseString(payload)) {
    return { error: 'payload contains forbidden path, @, or control characters' };
  }
  if (payload.schema_version !== 1) {
    return { error: 'unsupported schema_version' };
  }
  if (typeof payload.week_bucket !== 'string' || !WEEK_BUCKET_RE.test(payload.week_bucket)) {
    return { error: 'invalid week_bucket' };
  }
  if (typeof payload.week_token !== 'string' || !WEEK_TOKEN_RE.test(payload.week_token)) {
    return { error: 'invalid week_token' };
  }
  if (typeof payload.lumenstep_version !== 'string' || !VERSION_RE.test(payload.lumenstep_version)) {
    return { error: 'invalid lumenstep_version' };
  }
  if (typeof payload.arch !== 'string' || !ARCH_SET.has(payload.arch)) {
    return { error: 'invalid arch' };
  }
  if (typeof payload.install_age_bucket !== 'string' || !INSTALL_AGE_SET.has(payload.install_age_bucket)) {
    return { error: 'invalid install_age_bucket' };
  }
  const displayScale = normalizeDisplayScale(payload.display_scale);
  if (displayScale === null) {
    return { error: 'invalid display_scale' };
  }
  if (
    typeof payload.display_count_bucket !== 'string' ||
    !DISPLAY_COUNT_SET.has(payload.display_count_bucket)
  ) {
    return { error: 'invalid display_count_bucket' };
  }
  const darkMode = normalizeBoolBit(payload.dark_mode);
  const reduceMotion = normalizeBoolBit(payload.reduce_motion);
  const xwaylandInstalled = normalizeBoolBit(payload.xwayland_installed);
  if (darkMode === null || reduceMotion === null || xwaylandInstalled === null) {
    return { error: 'boolean flags must be true/false or 0/1' };
  }

  const appLaunches = validateCountMap(payload.app_launches, (k) => APP_SET.has(k), 'app_launches');
  if (appLaunches.error) {
    return { error: appLaunches.error };
  }
  const features = validateCountMap(payload.features, (k) => FEATURE_SET.has(k), 'features');
  if (features.error) {
    return { error: features.error };
  }
  const inputKinds = validateCountMap(
    payload.input_kinds,
    (k) => INPUT_KIND_SET.has(k),
    'input_kinds',
    16,
  );
  if (inputKinds.error) {
    return { error: inputKinds.error };
  }
  const unhandledMimes = validateCountMap(
    payload.unhandled_mimes,
    (k) => keyIsStandardMime(k),
    'unhandled_mimes',
  );
  if (unhandledMimes.error) {
    return { error: unhandledMimes.error };
  }

  return {
    record: {
      schema_version: 1,
      week_bucket: payload.week_bucket,
      week_token: payload.week_token,
      lumenstep_version: payload.lumenstep_version,
      arch: payload.arch,
      install_age_bucket: payload.install_age_bucket,
      display_scale: displayScale,
      display_count_bucket: payload.display_count_bucket,
      dark_mode: darkMode,
      reduce_motion: reduceMotion,
      xwayland_installed: xwaylandInstalled,
      app_launches: appLaunches.value,
      features: features.value,
      input_kinds: inputKinds.value,
      unhandled_mimes: unhandledMimes.value,
    },
  };
}

function keyIsStandardMime(key) {
  return typeof key === 'string' && key.length <= 96 && STANDARD_MIME_RE.test(key);
}

function extractReportLine(reportText, label) {
  const prefix = `${label}: `;
  for (const line of reportText.split(/\r?\n/)) {
    if (line.startsWith(prefix)) {
      return line.slice(prefix.length).trim();
    }
  }
  return '';
}

export function validateHardwarePayload(fields) {
  if (!isPlainObject(fields)) {
    return { error: 'invalid hardware report payload' };
  }
  for (const key of Object.keys(fields)) {
    if (!HARDWARE_KEYS.has(key)) {
      return { error: `unknown hardware report field: ${key}` };
    }
  }
  const report = fields.report;
  const computerRaw = fields.computer ?? '';
  const versionRaw = fields.version ?? '';
  if (
    typeof report !== 'string' ||
    typeof computerRaw !== 'string' ||
    typeof versionRaw !== 'string'
  ) {
    return { error: 'computer, version, and report must be strings' };
  }
  if (!report.startsWith(HARDWARE_HEADING)) {
    return { error: 'missing LumenStep hardware report heading' };
  }
  for (const text of [report, computerRaw, versionRaw]) {
    if (
      HARDWARE_UNSAFE_CONTROL_RE.test(text) ||
      HOME_PATH_RE.test(text) ||
      EMAIL_RE.test(text)
    ) {
      return { error: 'hardware report contains disallowed characters or personal paths' };
    }
  }
  if (PULSE_CONTROL_RE.test(computerRaw) || PULSE_CONTROL_RE.test(versionRaw)) {
    return { error: 'computer and version must be single-line strings' };
  }
  const computer = (computerRaw.trim() || extractReportLine(report, 'Computer')).slice(0, 200);
  const lumenstepVersion = (versionRaw.trim() || extractReportLine(report, 'LumenStep')).slice(0, 64);
  return {
    record: {
      computer,
      lumenstep_version: lumenstepVersion,
      report_text: report,
    },
  };
}

async function archivePulseNdjson(bucket, receivedDay, record) {
  if (!bucket || typeof bucket.put !== 'function') {
    return;
  }
  const objectKey = `pulses/${receivedDay}.ndjson`;
  const entry = { received_day: receivedDay, ...record };
  const lines = [];
  if (typeof bucket.get === 'function') {
    const existing = await bucket.get(objectKey);
    if (existing) {
      const priorText = await existing.text();
      for (const rawLine of priorText.split('\n')) {
        const trimmed = rawLine.trim();
        if (!trimmed) {
          continue;
        }
        try {
          const parsed = JSON.parse(trimmed);
          if (
            parsed &&
            parsed.week_bucket === record.week_bucket &&
            parsed.week_token === record.week_token
          ) {
            continue;
          }
        } catch {
          // Keep unparseable historical lines untouched rather than dropping archive data.
        }
        lines.push(trimmed);
      }
    }
  }
  lines.push(JSON.stringify(entry));
  await bucket.put(objectKey, `${lines.join('\n')}\n`, {
    httpMetadata: { contentType: 'application/x-ndjson; charset=utf-8' },
  });
}

async function handlePulsePost(request, env, now) {
  if (!env || !env.DB) {
    return jsonResponse({ ok: false, error: 'telemetry store unavailable' }, 503);
  }
  const meta = sanitizeInboundHeaders(request);
  if (!meta.contentType.startsWith('application/json')) {
    return jsonResponse({ ok: false, error: 'Content-Type must be application/json' }, 415);
  }
  const body = await readBoundedBody(request, meta);
  if (body.error) {
    return jsonResponse({ ok: false, error: body.error }, body.status);
  }
  let parsed;
  try {
    parsed = JSON.parse(body.text);
  } catch {
    return jsonResponse({ ok: false, error: 'malformed JSON' }, 400);
  }
  const checked = validatePulsePayload(parsed);
  if (checked.error) {
    return jsonResponse({ ok: false, error: checked.error }, 400);
  }
  const rec = checked.record;
  const receivedDay = utcDayString(now);

  await env.DB.prepare(
    `INSERT INTO usage_pulses (
        week_bucket, week_token, schema_version, received_day,
        lumenstep_version, arch, install_age_bucket,
        display_scale, display_count_bucket,
        dark_mode, reduce_motion, xwayland_installed,
        app_launches, features, input_kinds, unhandled_mimes
     ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT(week_bucket, week_token) DO UPDATE SET
        schema_version = excluded.schema_version,
        received_day = excluded.received_day,
        lumenstep_version = excluded.lumenstep_version,
        arch = excluded.arch,
        install_age_bucket = excluded.install_age_bucket,
        display_scale = excluded.display_scale,
        display_count_bucket = excluded.display_count_bucket,
        dark_mode = excluded.dark_mode,
        reduce_motion = excluded.reduce_motion,
        xwayland_installed = excluded.xwayland_installed,
        app_launches = excluded.app_launches,
        features = excluded.features,
        input_kinds = excluded.input_kinds,
        unhandled_mimes = excluded.unhandled_mimes`,
  )
    .bind(
      rec.week_bucket,
      rec.week_token,
      rec.schema_version,
      receivedDay,
      rec.lumenstep_version,
      rec.arch,
      rec.install_age_bucket,
      rec.display_scale,
      rec.display_count_bucket,
      rec.dark_mode,
      rec.reduce_motion,
      rec.xwayland_installed,
      JSON.stringify(rec.app_launches),
      JSON.stringify(rec.features),
      JSON.stringify(rec.input_kinds),
      JSON.stringify(rec.unhandled_mimes),
    )
    .run();

  if (env.ARCHIVE_BUCKET) {
    await archivePulseNdjson(env.ARCHIVE_BUCKET, receivedDay, rec);
  }

  return jsonResponse({ ok: true, received_day: receivedDay }, 200);
}

async function handleHardwarePost(request, env, now) {
  if (!env || !env.DB) {
    return jsonResponse({ ok: false, error: 'telemetry store unavailable' }, 503);
  }
  const meta = sanitizeInboundHeaders(request);
  const isJson = meta.contentType.startsWith('application/json');
  const isForm = meta.contentType.startsWith('application/x-www-form-urlencoded');
  if (!isJson && !isForm) {
    return jsonResponse(
      { ok: false, error: 'Content-Type must be application/json or application/x-www-form-urlencoded' },
      415,
    );
  }
  const body = await readBoundedBody(request, meta);
  if (body.error) {
    return jsonResponse({ ok: false, error: body.error }, body.status);
  }

  let fields;
  if (isJson) {
    try {
      fields = JSON.parse(body.text);
    } catch {
      return jsonResponse({ ok: false, error: 'malformed JSON' }, 400);
    }
  } else {
    const params = new URLSearchParams(body.text);
    fields = {};
    for (const [key, value] of params.entries()) {
      if (Object.prototype.hasOwnProperty.call(fields, key)) {
        return jsonResponse({ ok: false, error: `duplicate form field: ${key}` }, 400);
      }
      fields[key] = value;
    }
  }

  const checked = validateHardwarePayload(fields);
  if (checked.error) {
    return jsonResponse({ ok: false, error: checked.error }, 400);
  }
  const rec = checked.record;
  const receivedDay = utcDayString(now);

  await env.DB.prepare(
    `INSERT INTO hardware_reports (received_day, computer, lumenstep_version, report_text)
     VALUES (?, ?, ?, ?)`,
  )
    .bind(receivedDay, rec.computer, rec.lumenstep_version, rec.report_text)
    .run();

  return jsonResponse({ ok: true, received_day: receivedDay }, 200);
}

function rowsToCountObject(rows) {
  const out = {};
  for (const row of rows || []) {
    if (row && typeof row.key === 'string' && row.key.length > 0) {
      out[row.key] = Number(row.count) || 0;
    }
  }
  return out;
}

async function handleSummaryGet(env, now) {
  if (!env || !env.DB) {
    return jsonResponse({ ok: false, error: 'telemetry store unavailable' }, 503);
  }
  const [pulseTotalRes, hwTotalRes, versionsRes, archRes, scaleRes, computersRes, launchesRes] =
    await Promise.all([
      env.DB.prepare('SELECT COUNT(*) AS total FROM usage_pulses').all(),
      env.DB.prepare('SELECT COUNT(*) AS total FROM hardware_reports').all(),
      env.DB.prepare(
        `SELECT lumenstep_version AS key, COUNT(*) AS count
         FROM usage_pulses
         GROUP BY lumenstep_version
         ORDER BY count DESC, key ASC`,
      ).all(),
      env.DB.prepare(
        `SELECT arch AS key, COUNT(*) AS count
         FROM usage_pulses
         GROUP BY arch
         ORDER BY count DESC, key ASC`,
      ).all(),
      env.DB.prepare(
        `SELECT display_scale AS key, COUNT(*) AS count
         FROM usage_pulses
         GROUP BY display_scale
         ORDER BY count DESC, key ASC`,
      ).all(),
      env.DB.prepare(
        `SELECT computer AS key, COUNT(*) AS count
         FROM hardware_reports
         WHERE computer != ''
         GROUP BY computer
         ORDER BY count DESC, key ASC
         LIMIT 100`,
      ).all(),
      env.DB.prepare("SELECT app_launches FROM usage_pulses WHERE app_launches != '{}'").all(),
    ]);

  const appTotals = new Map();
  for (const row of launchesRes.results || []) {
    if (!row || typeof row.app_launches !== 'string') {
      continue;
    }
    let parsed;
    try {
      parsed = JSON.parse(row.app_launches);
    } catch {
      continue;
    }
    if (!isPlainObject(parsed)) {
      continue;
    }
    for (const [app, count] of Object.entries(parsed)) {
      if (APP_SET.has(app) && Number.isInteger(count) && count > 0) {
        appTotals.set(app, (appTotals.get(app) || 0) + count);
      }
    }
  }
  const sortedApps = [...appTotals.entries()].sort(
    (a, b) => b[1] - a[1] || a[0].localeCompare(b[0]),
  );
  const appLaunchesSummary = {};
  for (const [app, total] of sortedApps) {
    appLaunchesSummary[app] = total;
  }

  const weeklyPulses = Number((pulseTotalRes.results || [])[0]?.total) || 0;
  const hardwareReports = Number((hwTotalRes.results || [])[0]?.total) || 0;

  return jsonResponse(
    {
      schema_version: 1,
      generated_day: utcDayString(now),
      totals: {
        weekly_pulses: weeklyPulses,
        hardware_reports: hardwareReports,
      },
      lumenstep_version: rowsToCountObject(versionsRes.results),
      arch: rowsToCountObject(archRes.results),
      display_scale: rowsToCountObject(scaleRes.results),
      computer: rowsToCountObject(computersRes.results),
      app_launches: appLaunchesSummary,
    },
    200,
    {
      'Cache-Control': 'public, max-age=3600',
    },
  );
}

export default {
  async fetch(request, env, _ctx) {
    if (request.method === 'OPTIONS') {
      return new Response(null, { status: 204, headers: CORS_HEADERS });
    }
    let pathname;
    try {
      pathname = new URL(request.url).pathname;
    } catch {
      return jsonResponse({ ok: false, error: 'invalid request URL' }, 400);
    }

    const now = new Date();
    if (request.method === 'POST' && pathname === '/v1/pulse') {
      return handlePulsePost(request, env, now);
    }
    if (request.method === 'POST' && pathname === '/v1/hardware') {
      return handleHardwarePost(request, env, now);
    }
    if (request.method === 'GET' && pathname === '/v1/summary.json') {
      return handleSummaryGet(env, now);
    }
    if (
      pathname === '/v1/pulse' ||
      pathname === '/v1/hardware' ||
      pathname === '/v1/summary.json'
    ) {
      return jsonResponse({ ok: false, error: 'method not allowed' }, 405);
    }
    return jsonResponse({ ok: false, error: 'not found' }, 404);
  },
};
